package Libs::User;

=head1 NAME

Libs::User - stav requestu a uzivatele: session cookie, parametry, skupiny, opts, messenger, upload

=cut

use strict;
use Storable;
use Encode ();
use Errno qw(EEXIST);
use Fcntl qw(O_WRONLY O_CREAT O_EXCL O_TRUNC);
use Time::HiRes ();
use File::Path qw(make_path);
use Digest::SHA qw(hmac_sha256_hex);
use MIME::Base64 qw(encode_base64);
use Unicode::Normalize ();
use Libs::Password ();
use Libs::Json ();

=head1 DESCRIPTION

    Trida drzi stav aktualniho requestu (page, func, sid, env, parametry, skupiny) a pokud je
    zapnuta volba pwe.enable_opt, uchovava uzivatelska data mezi requesty v souboru opts
    (pwe.save_opt_to = file) nebo je necha ulozit aplikaci (db, typicky Services::Session).

    Pri requestu se ulozena data nactou a vlozi do atributu:

      language       = jazyk uzivatele
      options        = univerzalni odkladaci misto pro vsechny stranky a sluzby (setOpts/getOpts)

    Soubor session (opts) vznikne az ve chvili, kdy je co ulozit (nejaka hodnota v options nebo
    jiny nez vychozi jazyk), a prepisuje se jen pri zmene stavu. Navstevnik bez stavu (robot,
    monitoring) zadny soubor nezanecha. Soubor starsi nez pwe.expire_opts_time hodin (cas posledni
    aktivity) se nenacte a smaze; stare soubory prubezne uklizi cleanupOpts().

    Data predchoziho requestu (lastpage, lastfunc, lastenv, lastparameters) se ukladaji jen
    s pwe.opts_save_last = 1 (vychozi 0) - bez hesel, tokenu a hlavicek Cookie/Authorization.
    Soubor se pak pise pri kazdem requestu jako drive.

    Trida ke svemu fungovani nepotrebuje databazi. Pokud opts vypnete, musi perzistenci
    techto hodnot zajistit aplikace jinym zpusobem.

=cut

my ($CONF, $LOG, $VALIDATE, $DBI);

# Zdroj nahodnych bajtu pro genToken() a session id. Zadna nahrada generatorem rand() neexistuje.
our $RANDOM_DEVICE = '/dev/urandom';

# Pripony, ktere saveUploadFile() neulozi nikdy, pokud je volajici vyslovne nepovoli volbou ext:
# soubory, ktere muze webserver spustit nebo ktere meni jeho nastaveni. Dalsi pripony (html, svg, js...)
# pridava konfigurace pwe.upload_deny_ext.
our @UPLOAD_DENY_EXT = qw(php php3 php4 php5 php7 php8 phtml phar pht phps pl pm cgi fcgi py rb sh bash
    jsp jspx asp aspx cfm shtml tmpl tt htaccess htpasswd);

# Promenne prostredi ukladane do lastenv (jen s pwe.opts_save_last = 1).
my @LASTENV_KEYS = qw(REMOTE_ADDR HTTP_USER_AGENT HTTP_HOST HTTP_REFERER REQUEST_METHOD REQUEST_URI SCRIPT_FILENAME SERVER_NAME HTTPS);

# Parametry requestu, ktere se do lastparameters neukladaji nikdy (hesla, tokeny, platebni udaje).
my $SENSITIVE_PARAM = qr/pass|pwd|heslo|token|secret|csrf|card|cvv|cvc/i;

=head2 B<[Public] new($conf,$log,$validate,$dbi)>

    Konstruktor objektu uzivatele/requestu. Objekt je singleton - stav se plni v newRequest()
    a nuluje ve flush(). Drzi: sid (session cookie), page/func, uid, skupiny (group), env,
    vstupni parametry (parameters), data z minuleho requestu (lastpage, lastfunc, lastenv,
    lastparameters - jen s pwe.opts_save_last = 1), jazyk a univerzalni uloziste options (opts).

=cut

sub new {
    my ($class, $conf, $log, $validate, $dbi) = @_;

    $CONF     = $conf;
    $DBI      = $dbi;
    $LOG      = $log;
    $VALIDATE = $validate;

    my $self = {
        'sid'            => undef,
        'page'           => undef,
        'func'           => undef,
        'uid'            => undef,
        'opt'            => $CONF->getValue("pwe", "enable_opt", 1),
        'language'       => @{$CONF->getValue("http", "languages", ["CZE"])}[0],
        'group'          => {},
        'env'            => {},
        'parameters'     => {},
        'lastpage'       => undef,
        'lastfunc'       => undef,
        'lastenv'        => {},
        'lastparameters' => {},
        'options'        => {},
        'CGI'            => {},                                                    # CGI object
        'sid_new'        => 0,                                                     # sid vzniklo v tomto requestu
        'opt_loaded'     => 0,                                                     # stav nacten ze souboru opts
        'opt_image'      => undef,                                                 # otisk nacteneho stavu (zapis jen pri zmene)
        'old_sids'       => [],                                                    # sid zrusena v tomto requestu (soubory smaze flush)
        'opt_new_count'  => 0,                                                     # nove soubory opts tohoto procesu (cleanupOpts)
        'csrf'           => undef,                                                 # [sid, token] aktualniho requestu
        'messenger_old'  => 0,                                                     # zprava (messenger) cekala uz na zacatku requestu
        'messenger_new'  => 0,                                                     # zprava vznikla v tomto requestu
    };

    bless $self, $class;
    return $self;
}

=head2 B<[Public] newRequest($page,$func,$sid,$opt,$env,$cgi)>

    Zacatek requestu (vola pwe.fcgi). Overi session cookie: musi mit presne tvar prefix C0 (HTTP)
    nebo C1 (HTTPS) + 32 hexadecimalnich znaku (bez koncoveho noveho radku; mala pismena se prevedou
    na velka). Jiny tvar nebo "prehozena" cookie (C0 pres HTTPS a naopak) se zahodi a vygeneruje se
    nove sid (generateSid, nahodne bajty z /dev/urandom). Kontrola tvaru je jen hygiena vstupu:
    sid, ktere ma spravny tvar, se bez pwe.session_strict prijme, i kdyz ho server nikdy nevydal -
    ochranou proti session fixation je vymena sid po prihlaseni (regenerateSid /
    Services::Session::regenerate).

    Striktni rezim (conf pwe.session_strict = 1): sid z cookie se prijme jen tehdy, kdyz k nemu
    engine ma ulozeny stav - jinak ho server nevydal (nebo uz expirovalo) a request pokracuje pod
    novym sid. Pri save_opt_to = file to rozhoduje soubor opts (zadny, expirovany nebo necitelny =
    nove sid) a soubor se pro kazde nove sid zaklada jeste pred odeslanim cookie (registerSid);
    pri save_opt_to = db rozhoduje radek tabulky session (Services::Session::newSession). Bez
    uloziste (pwe.enable_opt = 0) nema striktni rezim ucinek.

    $opt zapina nacteni a ulozeni opts pro tento request; plati jen spolecne s pwe.enable_opt
    (hodnota z requestu tedy session vypnute v konfiguraci nezapne). Nastavi IP do logu, vychozi
    skupinu 'guest' a pri pwe.save_opt_to = file nacte data uzivatele ze souboru
    pwe.home/pwe.opts_dir/<prvni 3 znaky sid>/<sid>.bin (loadOpts).

=cut

sub newRequest {
    my ($self, $page, $func, $sid, $opt, $env, $cgi) = @_;

    # Ochrana proti podstrceni jineho tvaru cookie nez je povoleno, NEMAZAT!!!
    # Presne C0/C1 + 32 hex znaku; volnejsi kontrola (jen "hex") pustila i cookie typu C0ABC
    # a vzor s $ misto \z i hodnotu s koncovym novym radkem.
    $sid = ((defined($sid) and !ref($sid) and $sid =~ /\AC[01][0-9A-Fa-f]{32}\z/) ? uc($sid) : undef);

    $self->{'page'} = $page;
    $self->{'func'} = $func;
    $self->{'CGI'}  = $cgi;
    $self->{'env'}  = $env;

    # HTTPS/HTTP (C1/C0)
    # Bezpecnostni pojistka, aby lidi nemohli chodit po webu (http) a
    # pak se prihlasili (https) a meli stejnou cookis!
    my $https = $self->isHttps();
    $sid = undef if (defined($sid) and ((substr($sid, 1, 1) eq '1') xor $https));

    # opts jen kdyz je povoli konfigurace; hodnota z requestu je muze pro request jen vypnout
    $opt = (($opt and $CONF->getValue("pwe", "enable_opt", 0)) ? 1 : 0);

    $self->{'opt'}        = $opt;
    $self->{'sid_new'}    = 0;
    $self->{'opt_loaded'} = 0;
    $self->{'opt_image'}  = undef;
    $self->{'old_sids'}   = [];
    $self->{'csrf'}       = undef;
    $self->{'json'}       = undef;

    $self->{'field_errors'}  = {};
    $self->{'messenger_old'} = 0;
    $self->{'messenger_new'} = 0;

    $LOG->setIP($self->getIP);
    $LOG->setUser(undef);

    unless ($sid) {
        $sid = $self->generateSid($https);
        $self->{'sid_new'} = 1;
        $LOG->debug("Generated new cookie_id:" . $self->maskSid($sid));
    }
    $self->{'sid'} = $sid;

    # SET DEFAULT GROUP
    $self->addGroup('guest');

    # READ OPTIONS (jen soubory; nove sid soubor mit nemuze, pri save_opt_to = db se soubor necte)
    if ($opt and !$self->{'sid_new'} and $CONF->getValue("pwe", "save_opt_to", "file") eq "file") {
        my $loaded = $self->loadOpts($sid);

        # pwe.session_strict: sid z cookie, ke kteremu neni ulozeny stav, server nevydal (nebo uz
        # expirovalo) - request pokracuje pod novym sid
        if (!$loaded and $self->strictSession()) {
            $sid = $self->generateSid($https);
            $self->{'sid'}     = $sid;
            $self->{'sid_new'} = 1;
            $LOG->debug("Unknown cookie_id replaced (pwe.session_strict), new cookie_id:" . $self->maskSid($sid));
        }
    }

    # zprava nactena ze session ceka z drivejsiho requestu (viz isStaleMessenger)
    $self->{'messenger_old'} = 1 if ($self->existMessenger());
}

=head2 B<[Public] isHttps()>

    Vraci 1, kdyz request prisel pres HTTPS (promenna prostredi HTTPS = "on" nebo "1", bez ohledu
    na velikost pismen), jinak 0. Podle toho se voli prefix session id (C1/C0).

=cut

sub isHttps {
    my $self  = shift;
    my $https = (ref($self->{'env'}) eq 'HASH' ? $self->{'env'}->{'HTTPS'} : undef);
    return ((defined($https) and !ref($https) and $https =~ /\A(?:on|1)\z/i) ? 1 : 0);
}

=head2 B<[Public] isNewSid()>

    Vraci 1, kdyz session id vzniklo az v tomto requestu (klient neposlal platnou cookie, nebo
    probehlo regenerateSid / destroySession), jinak 0. Services::Session podle toho vynecha
    hledani radku, ktery jeste existovat nemuze.

=cut

sub isNewSid {
    my $self = shift;
    return ($self->{'sid_new'} ? 1 : 0);
}

=head2 B<[Public] setSessionless($on)>

    Zapne (1) nebo vypne (0) beh bez ukladane session: request neprisel od prohlizece, na jeho
    session id uz nikdo nenavaze (pwe.fcgi --cli, uloha cronu). Nastavuje pwe.fcgi pri startu.

=cut

sub setSessionless {
    my ($self, $on) = @_;
    $self->{'sessionless'} = ($on ? 1 : 0);
    return $self->{'sessionless'};
}

=head2 B<[Public] isSessionless()>

    Vraci 1, kdyz se session tohoto requestu nema ukladat (viz setSessionless): Services::Session
    pak radek v tabulce session nezaklada a hodnoty drzi jen do konce requestu.

=cut

sub isSessionless {
    my $self = shift;
    return ($self->{'sessionless'} ? 1 : 0);
}

=head2 B<[Public] getPage()>

    Metoda vraci nazev stranky aktualniho requestu (parametr page).

=cut

sub getPage {
    my $self = shift;
    return $self->{'page'};
}

=head2 B<[Public] getFunc()>

    Metoda vraci nazev funkce aktualniho requestu (parametr func).

=cut

sub getFunc {
    my $self = shift;
    return $self->{'func'};
}

=head2 B<[Public] addGroup($name)>

    Prida uzivateli skupinu (roli), napr. 'admin'. Skupiny se pouzivaji v Libs::Pages::accessFunc
    pro kontrolu prav k funkcim stranek. Typicky vola Services::UserAccount::newRequest.

=cut

sub addGroup {
    my ($self, $name) = @_;
    $self->{'group'}->{$name} = 1;
}

=head2 B<[Public] getCGI()>

    Vraci CGI objekt aktualniho requestu (potreba napr. pro upload souboru - $CGI->upload()).

=cut

sub getCGI {
    my $self = shift;
    return $self->{'CGI'};
}

=head2 B<[Public] getSid()>

    Vraci session id (hodnotu cookie) aktualniho requestu, napr. "C0A1B2...".

=cut

sub getSid {
    my $self = shift;
    return $self->{'sid'};
}

=head2 B<[Public] regenerateSid()>

    Vygeneruje nove session id (stejne jako newRequest: C0/C1 podle HTTPS + nahodne bajty), ulozi
    ho do objektu a vrati. Dalsi printHttpHeader() posle nove sid v Set-Cookie automaticky
    (cookie_id se bere z getSid pri kazdem volani). Stav (opts, jazyk) se ve flush() ulozi pod nove
    sid a soubor stareho sid se smaze - stare sid tedy po requestu neplati. S novym sid se meni
    i CSRF token (csrfToken).
    Ochrana proti session fixation: volat po prihlaseni uzivatele, aby utocnikem podstrcena cookie
    po prihlaseni neplatila. Web s DB session vola misto toho Services::Session::regenerate(), ktera
    zaroven presune radek tabulky session pod nove sid.

=cut

sub regenerateSid {
    my $self = shift;
    my $old  = $self->{'sid'};
    my $sid  = $self->generateSid($self->isHttps());
    $LOG->debug("Regenerated cookie_id:" . $self->maskSid($sid) . " (old:" . (defined($old) ? $self->maskSid($old) : '') . ")");
    push(@{$self->{'old_sids'}}, $old) if (defined($old) and length($old));
    $self->{'sid'}        = $sid;
    $self->{'sid_new'}    = 1;
    $self->{'opt_loaded'} = 0;
    $self->{'opt_image'}  = undef;
    $self->{'csrf'}       = undef;
    return $sid;
}

=head2 B<[Public] destroySession()>

    Zrusi session (odhlaseni): vymaze opts a data predchoziho requestu, vrati vychozi jazyk, zrusi
    uid a vyda nove session id, ktere vrati. Soubor puvodniho sid smaze flush() na konci requestu;
    hodnoty nastavene po volani (napr. zprava "byl jste odhlasen") uz patri nove session. Skupiny
    uzivatele nemeni - ty v kazdem requestu nastavuje sluzba uctu. Novou cookie posle
    printHttpHeader() sam. Web s DB session vola Services::Session::destroySession(), ktera navic
    smaze radek tabulky session.

=cut

sub destroySession {
    my $self = shift;
    my $old  = $self->{'sid'};
    my $sid  = $self->generateSid($self->isHttps());
    $LOG->debug("Session destroyed, new cookie_id:" . $self->maskSid($sid) . " (old:" . (defined($old) ? $self->maskSid($old) : '') . ")");
    push(@{$self->{'old_sids'}}, $old) if (defined($old) and length($old));
    $self->{'sid'}            = $sid;
    $self->{'sid_new'}        = 1;
    $self->{'opt_loaded'}     = 0;
    $self->{'opt_image'}      = undef;
    $self->{'csrf'}           = undef;
    $self->{'uid'}            = undef;
    $LOG->setUser(undef);
    $self->{'language'}       = @{$CONF->getValue("http", "languages", ["CZE"])}[0];
    $self->{'language_set'}      = 0;
    $self->{'language_detected'} = 0;
    $self->{'lastpage'}       = undef;
    $self->{'lastfunc'}       = undef;
    $self->{'lastenv'}        = {};
    $self->{'lastparameters'} = {};
    $self->{'options'}        = {};
    $self->{'messenger_old'}  = 0;
    $self->{'messenger_new'}  = 0;
    return $sid;
}

=head2 B<[Public] strictSession()>

    Vraci 1, kdyz je zapnuty striktni rezim session (conf pwe.session_strict): sid z cookie plati
    jen tehdy, kdyz k nemu engine ma ulozeny stav (viz newRequest). Vychozi 0.

=cut

sub strictSession {
    my $self = shift;
    return ($CONF->getValue("pwe", "session_strict", 0) ? 1 : 0);
}

=head2 B<[Public] registerSid()>

    Striktni rezim session se soubory opts (pwe.session_strict = 1, save_opt_to = file): zapise
    soubor opts session, ktera vznikla v tomto requestu, driv nez klient dostane jeji cookie - i kdyz
    session jeste zadny stav nema. Dalsi request s timto sid tak najde ulozeny stav a sid se prijme.
    Vola Libs::Web pri sestaveni hlavicky Set-Cookie; odpovedi bez session cookie (css, obrazky,
    staticke soubory) proto zadny soubor nezakladaji. Chyba zapisu se jen zaloguje.
    Bez striktniho rezimu, pri save_opt_to = db (radek session zaklada Services::Session), s vypnutymi
    opts a pro session nactenou ze souboru nedela nic. Vraci 1, kdyz soubor zapsala, jinak 0.

=cut

sub registerSid {
    my $self = shift;

    return 0 unless ($self->{'sid_new'} and !$self->{'opt_loaded'});
    return 0 unless ($self->getValue("opt", undef, 1) and $self->strictSession());
    return 0 unless ($CONF->getValue("pwe", "save_opt_to", "file") eq "file");

    my $sid = $self->getSid();
    return 0 unless (defined($sid) and length($sid));

    my $written = 0;
    unless (eval { local $SIG{__DIE__} = 'DEFAULT'; $written = $self->storeOpts($self->optsFile($sid), $self->exportUserData()); 1 }) {
        my $err = $@;
        chomp($err);
        $LOG->error("Registering session FAILED: " . $self->maskSid("$err"));
        return 0;
    }
    return 0 unless ($written);

    # od teto chvile je session "nactena": flush() soubor prepise jen pri zmene stavu
    $self->{'opt_loaded'} = 1;
    $self->{'opt_image'}  = ($CONF->getValue("pwe", "opts_save_last", 0) ? undef : $self->freezeUserData());
    return 1;
}

=head2 B<[Private] generateSid($https)>

    Vrati nove session id: "C0" (HTTP) nebo "C1" (HTTPS) + 32 hexadecimalnich znaku velkymi pismeny
    ze 16 nahodnych bajtu (genToken). Pouziva newRequest, regenerateSid a destroySession.

=cut

sub generateSid {
    my ($self, $https) = @_;
    return ($https ? "C1" : "C0") . uc($self->genToken(16));
}

=head2 B<[Private] randomBytes($count)>

    Vrati $count nahodnych bajtu z jadra systemu ($RANDOM_DEVICE = /dev/urandom). Kdyz zarizeni
    nejde otevrit nebo neda dost bajtu, skonci vyjimkou (die) - generator rand() se nepouzije nikdy.

=cut

sub randomBytes {
    my ($self, $count) = @_;
    my $device = $RANDOM_DEVICE;
    open(my $fh, '<:raw', $device) or die "Libs::User: cannot open random device $device: $!\n";
    my $bytes = '';
    while (length($bytes) < $count) {
        my $read = sysread($fh, $bytes, $count - length($bytes), length($bytes));
        unless ($read) {
            close($fh);
            die "Libs::User: short read from random device $device\n";
        }
    }
    close($fh);
    return $bytes;
}

=head2 B<[Public] genToken($bytes)>

    Vrati nahodny token: $bytes nahodnych bajtu (vychozi 16, nejvys 1024) z /dev/urandom zapsanych
    hexadecimalne malymi pismeny, tj. retezec dlouhy 2 * $bytes znaku. Pro odkazy na obnovu hesla,
    potvrzeni e-mailu, API klice, nazvy souboru apod. Pri chybe zdroje nahody konci vyjimkou.

    my $token = $USER->genToken();      # 32 znaku
    my $key   = $USER->genToken(32);    # 64 znaku

=cut

sub genToken {
    my ($self, $bytes) = @_;
    $bytes = 16   unless (defined($bytes) and !ref($bytes) and $bytes =~ /\A[0-9]+\z/ and $bytes > 0);
    $bytes = 1024 if ($bytes > 1024);
    return unpack('H*', $self->randomBytes($bytes));
}

=head2 B<[Public] genTokenUrl($bytes)>

    Jako genToken(), ale token je zapsany v base64url (znaky A-Z a-z 0-9 - _) bez vyplne "=" -
    kratsi zapis vhodny do URL (16 bajtu = 22 znaku).

=cut

sub genTokenUrl {
    my ($self, $bytes) = @_;
    $bytes = 16   unless (defined($bytes) and !ref($bytes) and $bytes =~ /\A[0-9]+\z/ and $bytes > 0);
    $bytes = 1024 if ($bytes > 1024);
    my $token = encode_base64($self->randomBytes($bytes), '');
    $token =~ tr{+/}{-_};
    $token =~ s/=+\z//;
    return $token;
}

=head2 B<[Public] hashPassword($heslo)>

    Vrati hash hesla pro ulozeni do databaze nebo konfigurace (sloupec varchar(255)): bcrypt
    '$2b$<cena>$...' (60 znaku) s nahodnou soli, cena z conf pwe.password_cost (vychozi 12; vyssi
    cena = pomalejsi vypocet i hadani, kazdy krok dvojnasobek). Hash pocita crypt() systemu
    (Libs::Password); kde bcrypt neumi, pouzije sha512crypt. Otevrene heslo se neuklada nikde.

    Vraci undef (a zapise chybu do logu), kdyz hash vytvorit nejde: prazdne heslo, heslo delsi
    nez 72 bajtu nebo s nulovym bajtem (bcrypt by ho potichu zkratil - delku hlida validator
    is_password), nebo system bez podporovaneho schematu.

    my $hash = $USER->hashPassword($USER->getParam('password', 0, undef)) or return 500;
    $U->password_hash($hash);

=cut

sub hashPassword {
    my ($self, $password) = @_;
    my $hash = Libs::Password::hash($password, 'cost' => $self->passwordCost());
    $LOG->error("Hash hesla nevznikl (" . $Libs::Password::ERROR . ") - metoda hashPassword") unless (defined($hash));
    return $hash;
}

=head2 B<[Public] verifyPassword($heslo,$hash, legacy => sub { ... })>

    Overi heslo proti ulozenemu hashi, porovnani v konstantnim case. Vraci 1 / 0. Rozpozna hashe
    $2b$, $2a$, $2y$ (bcrypt; $2y$ vytvari PHP password_hash - ucty prevzate z jineho systemu se
    prihlasi bez zmeny hesla), $6$ a $5$.

    Chybejici hash (neznamy ucet, ucet bez hesla) a neznamy format znamenaji 0, hash se ale
    spocita naprazdno, aby odpoved trvala stejne dlouho jako u existujiciho uctu - volej ji
    proto i tehdy, kdyz ucet nenajdes:

    my $U  = $ENTITIES->createEntityObject('Account', {where => "email = ?", conds => [$email]});
    my $ok = $USER->verifyPassword($password, ($U->uid ? $U->password_hash : undef));

    Vlastni stary format webu overi funkce z volby legacy (dostane heslo a hash, vraci pravdu
    pri shode); zavola se jen pro hash, ktery engine nezna. Po uspechu hash nahrad novym
    (passwordNeedsRehash). Neznamy format bez volby legacy se zapise do logu jako chyba.

=cut

sub verifyPassword {
    my ($self, $password, $hash, %opt) = @_;

    unless (defined($hash) and !ref($hash) and length($hash)) {
        Libs::Password::dummy($password, 'cost' => $self->passwordCost());
        return 0;
    }

    my $result = Libs::Password::verify($password, $hash);
    return $result if (defined($result));

    if (ref($opt{'legacy'}) eq 'CODE') {
        my $ok = eval { local $SIG{__DIE__} = 'DEFAULT'; $opt{'legacy'}->($password, $hash) };
        if ($@) {
            my $error = $@;
            chomp($error);
            $LOG->error("Overeni hesla (metoda verifyPassword) - funkce legacy skoncila chybou: $error");
            return 0;
        }
        return ($ok ? 1 : 0);
    }

    $LOG->error("Neznamy format ulozeneho hashe hesla (delka " . length($hash) . ") - heslo nejde overit (metoda verifyPassword)");
    Libs::Password::dummy($password, 'cost' => $self->passwordCost());
    return 0;
}

=head2 B<[Public] passwordNeedsRehash($hash)>

    Vraci 1, kdyz ulozeny hash neodpovida dnesnimu nastaveni (jine schema nez $2b$, jina cena
    nez pwe.password_cost, stary format webu), jinak 0. Po uspesnem prihlaseni, kdy je otevrene
    heslo naposledy k dispozici, takovy hash prepis:

    if ($USER->verifyPassword($password, $U->password_hash)) {
        $U->password_hash($USER->hashPassword($password)) if ($USER->passwordNeedsRehash($U->password_hash));
        ...
    }

=cut

sub passwordNeedsRehash {
    my ($self, $hash) = @_;
    return Libs::Password::needs_rehash($hash, 'cost' => $self->passwordCost());
}

=head2 B<[Private] passwordCost()>

    Vraci cenu bcrypt z conf pwe.password_cost (4-31), pri chybejici nebo neplatne hodnote 12.

=cut

sub passwordCost {
    my $self = shift;
    my $cost = Libs::Password::valid_cost($CONF->getValue("pwe", "password_cost", undef));
    return (defined($cost) ? $cost : $Libs::Password::DEFAULT_COST);
}

=head2 B<[Public] csrfToken()>

    Vrati CSRF token aktualni session (32 hexadecimalnich znaku) pro skryte pole formulare
    (parametr csrf_token) nebo hlavicku AJAX requestu. Token je odvozen ze session id
    (HMAC-SHA256, klicem je sid), takze se nikam neuklada: nezaklada soubor ani radek session,
    funguje stejne pri save_opt_to = file i db a plati, dokud plati sid. Po regenerateSid(),
    destroySession() nebo pro jine sid je token jiny. Ze znalosti tokenu nejde sid zjistit.

=cut

sub csrfToken {
    my $self = shift;
    my $sid  = $self->{'sid'};
    return '' unless (defined($sid) and length($sid));
    unless (ref($self->{'csrf'}) eq 'ARRAY' and $self->{'csrf'}->[0] eq $sid) {
        $self->{'csrf'} = [$sid, substr(hmac_sha256_hex('pwe-csrf-token-v1', $sid), 0, 32)];
    }
    return $self->{'csrf'}->[1];
}

=head2 B<[Public] checkCsrfToken($value)>

    Porovna hodnotu z requestu s CSRF tokenem aktualni session (csrfToken) v konstantnim case.
    Vraci 1 pri shode, jinak 0; prazdna hodnota, undef nebo reference je vzdy 0.

=cut

sub checkCsrfToken {
    my ($self, $value) = @_;
    return 0 unless (defined($value) and !ref($value) and length($value));
    my $token = $self->csrfToken();
    return 0 unless (length($token) and length($value) == length($token));
    my $diff = 0;
    foreach my $i (0 .. length($token) - 1) {
        $diff |= ord(substr($value, $i, 1)) ^ ord(substr($token, $i, 1));
    }
    return ($diff == 0 ? 1 : 0);
}

=head2 B<[Public] maskSid($text)>

    Vrati $text, ve kterem je kazde session id (C0/C1 + 32 hex) zkracene na prvnich 8 znaku a "...".
    Pro zapis do logu: cele sid je prihlasovaci udaj a do logu nepatri.

=cut

sub maskSid {
    my ($self, $text) = @_;
    return '' unless (defined($text));
    $text =~ s/(C[01][0-9A-Fa-f]{6})[0-9A-Fa-f]{26}/$1.../g;
    return $text;
}

=head2 B<[Public] getUid()>

    Vraci id prihlaseneho uzivatele nastavene pres setUid (engine sam ho nenastavuje,
    dela to aplikacni sluzba uctu).

=cut

sub getUid {
    my $self = shift;
    return $self->{'uid'};
}

=head2 B<[Public] getIP()>

    Vraci IP klienta (env REMOTE_ADDR, jinak 127.0.0.1).

=cut

sub getIP {
    my $self = shift;
    return $self->getValue("env", "REMOTE_ADDR", "127.0.0.1");
}

=head2 B<[Public] getUserAgent()>

    Vraci hlavicku User-Agent klienta (env HTTP_USER_AGENT, jinak "UNKNOWN").

=cut

sub getUserAgent {
    my $self = shift;
    return $self->getValue("env", "HTTP_USER_AGENT", "UNKNOWN");
}

=head2 B<[Private] getEnv($key,$def)>

    Metoda vraci hodnotu promenne prostredi $key aktualniho requestu (atribut env,
    napr. 'SCRIPT_FILENAME'). Pokud promenna neexistuje nebo ma prazdnou (nepravdivou)
    hodnotu, vraci $def.

=cut

sub getEnv {
    my ($self, $key, $def) = @_;
    return $def unless (exists($self->{'env'}->{$key}));
    return $def unless ($self->{'env'}->{$key});
    return $self->{'env'}->{$key};
}

=head2 B<[Public] getGroup()>

    Vraci hash vsech skupin uzivatele { 'guest' => 1, 'admin' => 1, ... }.

=cut

sub getGroup {
    my $self = shift;
    return $self->{'group'};
}

=head2 B<[Public] getActivePage()>

    Vraci nazev prave zpracovavane stranky (nebo "default"). Pouziva Libs::Web pro vyber
    resource bundlu.

=cut

sub getActivePage {
    my $self = shift;
    return $self->getValue("page", undef, "default");
}

=head2 B<[Public] getValue($key,$value,$def)>

    Metoda vraci hodnotu atributu objektu $key (napr. 'page', 'language', 'env', 'group'),
    pripadne jeho podklice $value, pokud je atribut hash (napr. getValue('env', 'HTTP_HOST', $def)).
    Pokud atribut neexistuje, vraci $def. U podklice vraci $def i tehdy, kdyz atribut neni hash,
    podklic neexistuje nebo ma prazdnou (nepravdivou) hodnotu. Bez podklice vraci $def, pokud
    atribut neexistuje nebo je undef; jinak hodnotu tak, jak je (vcetne 0 a prazdneho retezce).

=cut

sub getValue {
    my ($self, $key, $value, $def) = @_;

    return $def unless (exists($self->{$key}));

    if ($value) {
        return $def if (ref($self->{$key}) ne "HASH");
        return $def unless (exists($self->{$key}->{$value}));
        return $def unless ($self->{$key}->{$value});
        return $self->{$key}->{$value};
    } else {
        return $def unless (defined($self->{$key}));
        return $self->{$key};
    }
}

=head2 B<[Private] optsFile($sid)>

    Vrati cestu k souboru opts daneho sid: pwe.home/pwe.opts_dir/<prvni 3 znaky sid>/<sid>.bin.

=cut

sub optsFile {
    my ($self, $sid) = @_;
    return $CONF->getValue("pwe", "home", "") . $CONF->getValue("pwe", "opts_dir", "") . substr($sid, 0, 3) . "/" . $sid . ".bin";
}

=head2 B<[Private] optsExpire()>

    Vrati dobu platnosti souboru opts v sekundach podle pwe.expire_opts_time (hodiny, i desetinne).
    0, chybejici nebo neciselna hodnota = soubory neexpiruji.

=cut

sub optsExpire {
    my $self  = shift;
    my $hours = $CONF->getValue("pwe", "expire_opts_time", 0);
    return 0 unless (defined($hours) and !ref($hours) and $hours =~ /\A[0-9]+(?:\.[0-9]+)?\z/ and $hours > 0);
    return int($hours * 3600);
}

=head2 B<[Private] loadOpts($sid)>

    Nacte stav session ze souboru opts (vola newRequest pri save_opt_to = file). Soubor, od jehoz
    posledni zmeny uplynulo vic nez pwe.expire_opts_time hodin, nenacte a smaze (session expirovala).
    Po nacteni si zapamatuje otisk stavu, aby flush() zapisoval jen pri zmene; soubor ve starem
    formatu (s parametry minuleho requestu) se pri flush prepise vzdy. Aktivni session cas souboru
    obcas obnovi (utime), jinak by pri zapisu jen pri zmene expirovala i pri pouzivani.
    Vraci 1, kdyz byl stav nacten, jinak 0.

=cut

sub loadOpts {
    my ($self, $sid) = @_;

    my $file = $self->optsFile($sid);
    my @stat = stat($file);
    return 0 unless (@stat and -f _);

    my $expire = $self->optsExpire();
    my $age    = time() - $stat[9];
    if ($expire and $age > $expire) {
        unlink($file);
        $LOG->debug("Opts of " . $self->maskSid($sid) . " expired (pwe.expire_opts_time), file removed");
        return 0;
    }

    my $data = $self->readFile($file);
    return 0 unless (ref($data) eq "HASH");

    $self->importUserData($data);
    $self->{'opt_loaded'} = 1;

    my $last   = ($CONF->getValue("pwe", "opts_save_last", 0) ? 1 : 0);
    my $legacy = ((exists($data->{'lastenv'}) or exists($data->{'lastparameters'}) or exists($data->{'lastpage'})) ? 1 : 0);
    $self->{'opt_image'} = (($last or $legacy) ? undef : $self->freezeUserData());

    utime(undef, undef, $file) if ($expire and $age > $expire / 8);
    return 1;
}

=head2 B<[Private] readFile($file)>

    Metoda nacte (Storable::retrieve) serializovana uzivatelska data (opts) ze souboru
    a vrati je jako hash. Pokud soubor neexistuje, vraci undef. Pokud je soubor poskozeny
    a nejde nacist, zaloguje chybu, soubor smaze a vrati undef.
    Vola se z loadOpts(), kdyz je zapnute enable_opt a save_opt_to = "file".

=cut

sub readFile {
    my ($self, $file) = @_;

    my $result = undef;

    return undef unless (-f $file);

    $LOG->delay("read_file");

    eval { local $SIG{__DIE__} = 'DEFAULT'; $result = retrieve($file); };
    if ($@) {
        chomp($@);
        $LOG->error($self->maskSid("$@"));
        $LOG->error("REMOVE OPTS FILE: " . $self->maskSid($file) . " [ FAILED ]");
        unlink($file);
        return undef;
    }

    $LOG->delay("read_file", "Reading opts file " . $self->maskSid($file));
    return $result;
}

=head2 B<[Private] importUserData($data)>

    Metoda prevezme hash nacteny z opts (viz readFile) a prepise z nej atributy language a options;
    s pwe.opts_save_last = 1 take lastpage, lastfunc, lastenv a lastparameters. Ostatni klice
    ignoruje. Hodnoty neocekavaneho typu preskoci a jazyk prevezme jen tehdy, kdyz je stale
    v http.languages (jinak zustava vychozi jazyk).

=cut

sub importUserData {
    my ($self, $data) = @_;

    return unless (ref($data) eq "HASH");

    $self->{'options'} = $data->{'options'} if (ref($data->{'options'}) eq "HASH");

    my $lang = $data->{'language'};
    if (defined($lang) and !ref($lang) and defined($VALIDATE->is_language($lang))) {
        my $default = @{$CONF->getValue("http", "languages", ["CZE"])}[0];
        $self->{'language'}          = $lang;
        $self->{'language_detected'} = 0;
        $self->{'language_set'}      = 1 if ($data->{'language_set'} or !defined($default) or $lang ne $default);
    }

    return unless ($CONF->getValue("pwe", "opts_save_last", 0));

    foreach my $key ('lastpage', 'lastfunc') {
        $self->{$key} = $data->{$key} if (defined($data->{$key}) and !ref($data->{$key}));
    }
    $self->{'lastenv'} = $data->{'lastenv'} if (ref($data->{'lastenv'}) eq "HASH");
    if (ref($data->{'lastparameters'}) eq "HASH") {
        my $last = $data->{'lastparameters'};
        $self->{'lastparameters'} = {map { $_ => $last->{$_} } grep { ref($last->{$_}) eq "ARRAY" } keys %{$last}};
    }
}

=head2 B<[Public] getOpts($key,$value,$def)>

    Metoda vraci hodnotu ulozenou v uzivatelskem nastaveni (options) pres setOpts() pod klicem
    $key, pripadne pod podklicem $value. Pokud zaznam neexistuje, vraci $def. $def vraci i tehdy,
    kdyz je klic pouzit jinak, nez byl ulozen (bez podklice nad klicem s podklici a naopak).

    my $basket = $USER->getOpts("eshop", "basket", []);

=cut

sub getOpts {
    my ($self, $key, $value, $def) = @_;

    return $def unless ($self->existOpts($key, $value));

    my $item = $self->{'options'}->{$key};
    if (defined($value) and length($value)) {
        return $def unless (ref($item) eq "HASH");
        $item = $item->{$value};
    }
    return $def unless (ref($item) eq "ARRAY");
    return $item->[0];
}

=head2 B<[Public] getParam($key,$value,$def)>

    Metoda vraci hodnotu vstupniho parametru $key. Parametr muze mit vice hodnot (pole),
    proto $value urcuje, co se vrati:
      cislo (0, 1, ...) = hodnota na dane pozici v poli
      'all'             = reference na cele pole hodnot
      undef nebo ''     = prvni hodnota
    Pokud parametr nebo pozice neexistuje, vraci $def.

    my $email = $USER->getParam("email", 0, "");
    my $ids   = $USER->getParam("id", "all", []);

=cut

sub getParam {
    my ($self, $key, $value, $def) = @_;

    return $def unless ($self->existParam($key));

    if ($value eq "all") {
        return $self->{'parameters'}->{$key};
    } elsif ($value =~ /\A[0-9]+\z/) {
        return $def if (@{$self->{'parameters'}->{$key}} < ($value + 1));
        return @{$self->{'parameters'}->{$key}}[$value];
    } else {
        return $def if (@{$self->{'parameters'}->{$key}} < 1);
        return @{$self->{'parameters'}->{$key}}[0];
    }
}

=head2 B<[Public] getJsonBody()>

    Vraci telo requestu poslane jako JSON (Content-Type application/json nebo application/...+json,
    metody POST, PUT a PATCH) prevedene na data Perlu: hash nebo pole; retezce a klice jsou bajty
    UTF-8 jako ostatni hodnoty requestu, true/false 1/0, null undef. Vraci undef, kdyz request JSON
    telo nema nebo ho nejde pouzit - duvod rekne getJsonError(). Telo se prevadi jednou za request.

    Limity: velikost conf pwe.json_max (vychozi 65536 bajtu; vetsi telo odmitne uz cteni requestu
    pri pwe.cgi_maxfilesize), vnoreni nejvys 32 urovni.

    my $data = $USER->getJsonBody() or return 400;
    foreach my $polozka (@{$data->{'polozky'} || []}) { ... }

=cut

sub getJsonBody {
    my $self = shift;

    return $self->{'json'}->{'data'} if (ref($self->{'json'}) eq 'HASH');

    my $state = $self->{'json'} = {'data' => undef, 'error' => 'type'};

    my $type = $self->getEnv("CONTENT_TYPE", "");
    return undef unless (defined($type) and !ref($type) and $type =~ m{\A\s*application/(?:[A-Za-z0-9.!\#\$&^_-]+\+)?json\s*(?:;|\z)}i);

    my $method = uc($self->getEnv("REQUEST_METHOD", "") || "");
    my $CGI    = $self->getCGI();
    my $raw;
    if ($method =~ /\A(?:POST|PUT|PATCH)\z/ and ref($CGI) and UNIVERSAL::can($CGI, 'param')) {
        $raw = eval { local $SIG{__DIE__} = 'DEFAULT'; scalar($CGI->param($method . 'DATA')) };
    }
    unless (defined($raw) and !ref($raw) and length($raw)) { $state->{'error'} = 'empty'; return undef; }

    my $max = $CONF->getValue("pwe", "json_max", 65536);
    $max = 65536 unless (defined($max) and !ref($max) and $max =~ /\A[0-9]+\z/ and $max > 0);
    if (length($raw) > $max) { $state->{'error'} = 'too_large'; return undef; }

    my $data = Libs::Json::decode($raw);
    unless (defined($data)) { $state->{'error'} = ($Libs::Json::ERROR eq 'empty' ? 'empty' : 'invalid'); return undef; }

    $state->{'error'} = '';
    $state->{'data'}  = $data;
    return $data;
}

=head2 B<[Public] getJsonError()>

    Vraci duvod, proc getJsonBody() v tomto requestu vratila undef: 'type' (request nema
    Content-Type JSON), 'empty' (zadne telo nebo metoda bez tela), 'too_large' (nad pwe.json_max),
    'invalid' (neni platny JSON, na nejvyssi urovni neni objekt ani pole, prilis hluboke vnoreni).
    Prazdny retezec = telo je v poradku.

=cut

sub getJsonError {
    my $self = shift;
    $self->getJsonBody() unless (ref($self->{'json'}) eq 'HASH');
    return $self->{'json'}->{'error'};
}

=head2 B<[Public] setFieldErrors($chyby)>

    Ulozi chyby validace tohoto requestu podle parametru: { parametr => [ klice chyb ] }. Vola
    engine (Libs::Pages) po deklarativni validaci; stranka muze doplnit vlastni chybu volanim
    addFieldError().

=cut

sub setFieldErrors {
    my ($self, $errors) = @_;
    $self->{'field_errors'} = ((ref($errors) eq 'HASH') ? $errors : {});
}

=head2 B<[Public] addFieldError($parametr,$klic)>

    Prida k parametru klic chyby (text rb.msg.<klic>) - pro kontroly, ktere dela az kod akce
    (spatne heslo u pole 'password'). Stejny klic se k parametru neprida dvakrat.

=cut

sub addFieldError {
    my ($self, $param, $key) = @_;
    return unless (defined($param) and !ref($param) and length($param) and defined($key) and !ref($key) and length($key));
    my $list = ($self->{'field_errors'}->{$param} ||= []);
    push(@{$list}, $key) unless (grep { $_ eq $key } @{$list});
}

=head2 B<[Public] getFieldErrors($parametr)>

    Bez argumentu vraci chyby validace tohoto requestu { parametr => [ klice chyb ] } (prazdny
    hash = zadne), s nazvem parametru pole jeho klicu chyb (prazdne pole = parametr je v poradku).

=cut

sub getFieldErrors {
    my ($self, $param) = @_;
    my $errors = ((ref($self->{'field_errors'}) eq 'HASH') ? $self->{'field_errors'} : {});
    return $errors unless (defined($param));
    return ($errors->{$param} || []);
}

=head2 B<[Public] getParams()>

    Metoda vraci hashref vsech vstupnich parametru requestu ve tvaru { nazev => [ hodnoty ] }.

=cut

sub getParams {
    my $self = shift;
    return $self->{'parameters'};
}

=head2 B<[Public] getParamsList()>

    Metoda vraci referenci na pole nazvu vsech vstupnich parametru requestu.

=cut

sub getParamsList {
    my $self       = shift;
    my $parameters = [];
    foreach my $p (keys %{$self->{'parameters'}}) { push(@{$parameters}, $p); }
    return $parameters;
}

=head2 B<[Public] getLastParam($key,$value,$def)>

    Metoda vraci hodnotu parametru $key z predchoziho requestu (nacteno z opts). Jinak funguje
    stejne jako getParam(): $value je pozice v poli, 'all' vraci cele pole, undef prvni hodnotu.
    Pokud parametr nebo pozice neexistuje, vraci $def.
    Parametry predchoziho requestu se ukladaji jen s pwe.opts_save_last = 1 (vychozi 0 - metoda
    pak vraci vzdy $def) a nikdy mezi nimi nejsou hesla a tokeny (viz exportParameters).

=cut

sub getLastParam {
    my ($self, $key, $value, $def) = @_;

    return $def unless ($self->existLastParam($key));

    if ($value eq "all") {
        return $self->{'lastparameters'}->{$key};
    } elsif ($value =~ /\A[0-9]+\z/) {
        return $def if (@{$self->{'lastparameters'}->{$key}} < ($value + 1));
        return @{$self->{'lastparameters'}->{$key}}[$value];
    } else {
        return $def if (@{$self->{'lastparameters'}->{$key}} < 1);
        return @{$self->{'lastparameters'}->{$key}}[0];
    }
}

=head2 B<[Private] getLastEnv($key,$def)>

    Metoda vraci hodnotu promenne prostredi $key z predchoziho requestu (atribut lastenv,
    nacteny z opts). Pokud promenna neexistuje nebo ma prazdnou (nepravdivou) hodnotu, vraci $def.
    Uklada se jen s pwe.opts_save_last = 1 a jen vybrane promenne (viz exportEnv).

=cut

sub getLastEnv {
    my ($self, $key, $def) = @_;
    return $def unless (exists($self->{'lastenv'}->{$key}));
    return $def unless ($self->{'lastenv'}->{$key});
    return $self->{'lastenv'}->{$key};
}

=head2 B<[Public] getRequestMethod()>

    Metoda vraci HTTP metodu requestu velkymi pismeny (GET/POST/...) z promenne prostredi
    REQUEST_METHOD. Pokud neni nastavena (napr. pri spusteni pwe.fcgi z prikazove radky),
    pouzije se vstupni parametr request_method, vychozi je GET:

    QUERY_STRING='page=myaccount&func=login&request_method=POST' perl pwe.fcgi

=cut

sub getRequestMethod {
    my $self = shift;

    my $request = $self->getValue("env", "REQUEST_METHOD", undef);
    $request = $self->getParam("request_method", undef, "GET") unless (defined($request));

    return uc($request);
}

=head2 B<[Public] setOpts($data,$key,$value)>

    Metoda ulozi hodnotu $data (skalar nebo reference) do uzivatelskeho nastaveni (options)
    pod klic $key, pripadne pod podklic $value (podklicem je kazda neprazdna hodnota vcetne 0).
    Uklada se hluboka kopie (Storable::dclone).
    Nastaveni se na konci requestu serializuje do opts souboru (flush) a je dostupne
    v dalsich requestech pres getOpts(). Klic pouzivejte bud vzdy s podklicem, nebo vzdy bez nej:
    zapis s podklicem nahradi hodnotu ulozenou bez podklice a naopak.

    $USER->setOpts(\@basket, "eshop", "basket");

=cut

sub setOpts {
    my ($self, $data, $key, $value) = @_;

    if (defined($value) and length($value)) {
        $self->{'options'}->{$key} = {} unless (ref($self->{'options'}->{$key}) eq "HASH");
        $self->{'options'}->{$key}->{$value} = Storable::dclone([$data]);
    } else {
        $self->{'options'}->{$key} = Storable::dclone([$data]);
    }
}

=head2 B<[Public] delOpts($key,$value)>

    Metoda smaze z uzivatelskeho nastaveni (options) zaznam pod klicem $key, pripadne jen
    jeho podklic $value.

=cut

sub delOpts {
    my ($self, $key, $value) = @_;
    if (defined($value) and length($value)) {
        delete $self->{'options'}->{$key}->{$value} if (ref($self->{'options'}->{$key}) eq "HASH");
    } else {
        delete $self->{'options'}->{$key};
    }
}

=head2 B<[Private] exportUserData()>

    Metoda vrati hash se stavem uzivatele pro ulozeni do opts: language a options (odkaz na ziva
    data, bez kopie - hash se hned serializuje). S pwe.opts_save_last = 1 navic lastpage/lastfunc
    (aktualni page/func), vybrane promenne prostredi (exportEnv) a parametry requestu bez
    citlivych hodnot (exportParameters). Vola se z flush().

=cut

sub exportUserData {
    my $self = shift;

    # jazyk odhadnuty z hlavicky Accept-Language se neuklada (kazdy request se odhadne znovu)
    my $data = {
        'language' => ($self->{'language_detected'} ? @{$CONF->getValue("http", "languages", ["CZE"])}[0] : $self->{'language'}),
        'options'  => (ref($self->{'options'}) eq "HASH" ? $self->{'options'} : {}),
    };
    $data->{'language_set'} = 1 if ($self->{'language_set'} and $CONF->getValue("http", "detect_language", 0));

    if ($CONF->getValue("pwe", "opts_save_last", 0)) {
        $data->{'lastpage'}       = $self->{'page'};
        $data->{'lastfunc'}       = $self->{'func'};
        $data->{'lastenv'}        = $self->exportEnv();
        $data->{'lastparameters'} = $self->exportParameters();
    }

    return $data;
}

=head2 B<[Private] freezeUserData()>

    Vrati otisk stavu uzivatele (exportUserData serializovany s razenim klicu), kterym flush()
    pozna, jestli se stav od nacteni zmenil. Kdyz stav nejde serializovat, vraci undef.

=cut

sub freezeUserData {
    my $self = shift;
    my $data = shift || $self->exportUserData();
    local $Storable::canonical = 1;
    return scalar(eval { local $SIG{__DIE__} = 'DEFAULT'; Storable::nfreeze($data) });
}

=head2 B<[Private] exportEnv()>

    Vraci kopii promennych prostredi requestu urcenou k ulozeni do opts (lastenv): jen adresu
    klienta, User-Agent, host, referer, metodu, URI, skript a HTTPS. Hlavicky Cookie a Authorization
    ani promenne PWE_CONF_* (hesla k databazi a SMTP) se neukladaji nikdy.

=cut

sub exportEnv {
    my $self = shift;
    my $env  = (ref($self->{'env'}) eq "HASH" ? $self->{'env'} : {});
    my $copy = {};
    foreach my $key (@LASTENV_KEYS) {
        $copy->{$key} = "$env->{$key}" if (defined($env->{$key}) and !ref($env->{$key}));
    }
    return $copy;
}

=head2 B<[Private] exportParameters()>

    Metoda vraci kopii vstupnich parametru vhodnou pro serializaci (Storable).
    Hodnoty uploadu (objekty CGI Fh - GLOB) nelze serializovat, uklada se jen
    jejich textova podoba (jmeno souboru). Bez teto upravy padal flush()
    s chybou "Can't store GLOB items" po kazdem requestu s uploadem.
    Parametry, jejichz nazev obsahuje pass, pwd, heslo, token, secret, csrf, card, cvv nebo cvc,
    se vynechaji - hesla a tokeny na disk nepatri.

=cut

sub exportParameters {
    my $self = shift;
    my $copy = {};
    foreach my $key (keys %{$self->{'parameters'}}) {
        next if ($key =~ $SENSITIVE_PARAM);
        my $values = $self->{'parameters'}->{$key};
        next unless (ref($values) eq "ARRAY");
        $copy->{$key} = [map { (ref($_) ? "$_" : $_) } @{$values}];
    }
    return $copy;
}

=head2 B<[Private] writeFile($data,$file)>

    Ulozi hash $data (Storable::store) do souboru $file atomicky: zapise do $file.<pid>.tmp a pak
    rename. Soubor ma prava 0600 bez ohledu na umask procesu. Vraci 1/0; chybu zaloguje a docasny
    soubor smaze (puvodni soubor zustava). Vola flush().

=cut

sub writeFile {
    my ($self, $data, $file) = @_;
    $LOG->delay("write_file");

    # Atomicky zapis: do docasneho souboru a rename. Soubezny request (3 FastCGI procesy nad jednim
    # adresarem sessions) tak nikdy necte rozepsany soubor; posledni zapis vyhrava.
    my $tmp   = "$file.$$.tmp";
    my $umask = umask(077);
    # store() pri chybe zapisu vraci undef (die jen pri vazne chybe) - oboji je neuspech
    my $ok = eval { local $SIG{__DIE__} = 'DEFAULT'; store($data, $tmp) };
    my $err = ($ok ? '' : ($@ || $! || 'store failed'));
    umask($umask);
    if ($ok and rename($tmp, $file)) {
        $LOG->delay("write_file", "Saving file " . $self->maskSid($file));
        return 1;
    }
    $err ||= $!;
    chomp($err);
    $LOG->error("Saving opts file " . $self->maskSid($file) . " FAILED: " . $self->maskSid("$err"));
    unlink($tmp);
    return 0;
}

=head2 B<[Public] setUid($uid)>

    Nastavi id prihlaseneho uzivatele pro aktualni request.

=cut

sub setUid {
    my ($self, $uid) = @_;
    $self->{'uid'} = $uid;
    $LOG->setUser($uid);
}

=head2 B<[Public] setParameter($parameter,$value,$position)>

    Metoda ulozi nebo prepise vstupni parametr. Ma dve podoby:

    $USER->setParameter("jmeno", ["hodnota1", "hodnota2", ...]);    # nahradi cele pole hodnot
    $USER->setParameter("jmeno", "hodnota", 0);                     # prepise hodnotu na pozici $position

    V druhe podobe musi byt $value definovana a $position cele cislo, jinak se nic neprovede.
    Pouziva ji napr. Libs::Pages::replaceInputParameters pro zapis upravenych hodnot.

=cut

sub setParameter {
    my ($self, $parameter, $value, $position) = @_;
    if (ref($value) eq "ARRAY") {
        $self->{'parameters'}->{$parameter} = $value;
    } elsif ((defined($value)) and (defined($position)) and ($position =~ /\A[0-9]+\z/)) {
        splice(@{$self->{'parameters'}->{$parameter}}, $position, 1, $value);
    }
}

=head2 B<[Public] setMessenger($html)>

    Metoda ulozi HTML zpravu (messenger) do uzivatelskeho nastaveni (opts). Zprava se zobrazi
    pri nejblizsim vykresleni stranky (getMessenger ji vrati a zaroven smaze), takze prezije
    i presmerovani. Stranky typicky pouzivaji $WEB->setMessenger(), ktery zpravu vyrenderuje
    ze sablony a pote zavola tuto metodu.

=cut

sub setMessenger {
    my ($self, $html) = @_;
    $self->setOpts($html, "messenger");
    $self->{'messenger_new'} = 1;
}

=head2 B<[Public] markMessenger($state)>

    Oznami, odkud je zprava (messenger) ulozena mimo opts - vola ji uloziste zprav, ktere neni
    v Libs::User (Services::Session uklada zpravu do sloupce tabulky session):

      'old' = zprava cekala v ulozisti uz na zacatku requestu (zustala z drivejsiho requestu)
      'new' = zprava vznikla v tomto requestu

    Zpravy v opts (setMessenger) si stav vedou samy. Podle stavu pozna chybova stranka zpravu,
    ktera na ni nepatri (isStaleMessenger). Jina hodnota nedela nic.

=cut

sub markMessenger {
    my ($self, $state) = @_;
    return unless (defined($state) and !ref($state));
    $self->{'messenger_old'} = 1 if ($state eq 'old');
    $self->{'messenger_new'} = 1 if ($state eq 'new');
}

=head2 B<[Public] isStaleMessenger()>

    Vraci 1, kdyz zprava (messenger), ktera ceka na zobrazeni, zustala z drivejsiho requestu
    a v tomto requestu zadna nova nevznikla; jinak 0 (i kdyz zadna zprava neni, nebo ji drzi
    uloziste, ktere stav nehlasi - viz markMessenger). Chybova stranka (Pages::errorPage) takovou
    zpravu nezobrazi misto textu chyby a necha ji pro dalsi beznou stranku.

=cut

sub isStaleMessenger {
    my $self = shift;
    return (($self->{'messenger_old'} and !$self->{'messenger_new'}) ? 1 : 0);
}

=head2 B<[Public] setLanguage($language)>

    Metoda nastavi uzivateli jazyk (napr. "CZE", "EN"). Prijme jen jazyk uvedeny v conf
    http.languages (Libs::Validate::is_language), jinou hodnotu tise ignoruje.
    Volba se uklada do opts a plati i pro dalsi requesty; ma prednost pred jazykem odhadnutym
    z hlavicky Accept-Language (conf http.detect_language).

=cut

sub setLanguage {
    my ($self, $lang) = @_;
    return unless (defined($VALIDATE->is_language($lang)));
    $self->{'language'}          = $lang;
    $self->{'language_set'}      = 1;
    $self->{'language_detected'} = 0;
}

=head2 B<[Public] setDetectedLanguage($language)>

    Nastavi jazyk odhadnuty z requestu (hlavicka Accept-Language) - jen pro tento request a jen
    kdyz uzivatel jazyk jeste nema zvoleny (setLanguage, ulozena volba v opts). Do opts se
    neuklada. Vola engine pri conf http.detect_language = 1. Vraci 1, kdyz jazyk nastavila.

=cut

sub setDetectedLanguage {
    my ($self, $lang) = @_;
    return 0 if ($self->{'language_set'});
    return 0 unless (defined($lang) and !ref($lang) and defined($VALIDATE->is_language($lang)));
    $self->{'language'}          = $lang;
    $self->{'language_detected'} = 1;
    return 1;
}

=head2 B<[Public] isLanguageSet()>

    Vraci 1, kdyz ma uzivatel jazyk zvoleny (setLanguage v tomto requestu nebo ulozena volba),
    jinak 0 (plati vychozi jazyk webu nebo jazyk odhadnuty z requestu).

=cut

sub isLanguageSet {
    my $self = shift;
    return ($self->{'language_set'} ? 1 : 0);
}

=head2 B<[Public] setPage($page)>

    Metoda nastavi nazev stranky aktualniho requestu (viz getPage).

=cut

sub setPage {
    my ($self, $page) = @_;
    $self->{'page'} = $page;
}

=head2 B<[Public] setFunc($func)>

    Metoda nastavi nazev funkce aktualniho requestu (viz getFunc).

=cut

sub setFunc {
    my ($self, $func) = @_;
    $self->{'func'} = $func;
}

=head2 B<[Private] logInputError($text)>

    Zaloguje chybu vstupu navstevnika (nahrany soubor nepovoleneho typu, velikosti apod.). Neni to
    chyba aplikace: uroven urcuje conf log.validation_level stejne jako u chyb validace -
    'warning' (vychozi), 'error', 'info' nebo 'debug'; jina hodnota znamena 'warning'.

=cut

sub logInputError {
    my ($self, $text) = @_;
    my $level = $CONF->getValue("log", "validation_level", "warning");
    $level = "warning" unless (defined($level) and !ref($level) and $level =~ /\A(?:error|warning|info|debug)\z/);

    # goto: metoda logu vidi jako volajiciho misto, kde chyba vznikla, ne tuto pomocnou metodu
    my $method = $LOG->can($level);
    @_ = ($LOG, $text);
    goto &{$method};
}

=head2 B<[Public] saveUploadFile($parameter_name,$home,$path,$rewrite_enable,$opts)>

    Metoda ulozi soubor(y) nahrane formularem v parametru $parameter_name do adresare
    $home.$path (adresar se vytvori i rekurzivne, pokud neexistuje).

    Nazev souboru od klienta se nikdy nepouzije primo: vezme se jen jmeno bez cesty (unix i windows),
    diakritika se prevede na ASCII a vsechny znaky mimo A-Z a-z 0-9 . _ - se nahradi podtrzitkem
    (cleanFileName). Soubor, jehoz jmeno zacina teckou (.htaccess), a soubor se spustitelnou
    priponou (@UPLOAD_DENY_EXT: php, pl, cgi, tmpl ...; dalsi pripony pridava konfigurace
    pwe.upload_deny_ext, napr. html, svg, js) se odmitne. Kontroluje se kazda cast jmena za teckou
    (x.php.jpg).

    Volitelny 5. argument je hash s omezenimi:
      ext       => ['jpg', 'png']   povolene pripony (bez ohledu na velikost pismen); soubor s jinou
                                    priponou nebo bez pripony se odmitne. Vyslovne povolena pripona
                                    ma prednost pred seznamem zakazanych.
      max_size  => 5 * 1048576      nejvetsi velikost jednoho souboru v bajtech
      max_files => 5                nejvyssi pocet souboru v parametru
      rename    => 'slug'           vychozi: ocistene jmeno od klienta
                   'random'         nahodny nazev (genToken) + puvodni pripona malymi pismeny
                   sub { ... }      vlastni nazev: sub dostane (ocistene jmeno, pripona, poradi od 0)
                                    a vrati nazev souboru, ktery se znovu ocisti a zkontroluje

    Vsechny soubory se nejdriv zkontroluji a teprve potom zapisuji - pri chybe typu, velikosti,
    poctu nebo existence se nezapise zadny.

    Metoda vraci seznam ($error, @filelist), kde $error je undef pri uspechu, nebo klic chyby:
      'error_parameter_is_empty' - v parametru neni nahrany soubor (ani kdyz prisel jako text)
      'error_file_type'          - nepovoleny nazev nebo pripona
      'error_file_size'          - soubor je vetsi nez max_size
      'error_file_count'         - souboru je vic nez max_files
      'error_file_is_exist'      - soubor jiz existuje a $rewrite_enable je vypnuty
      'error_file_write'         - soubor (nebo adresar) se nepodarilo zapsat
    @filelist obsahuje nazvy skutecne ulozenych souboru (tak, jak jsou na disku).

    Chybu, kterou zpusobil navstevnik (typ, velikost, pocet, existujici nazev), zapise do logu
    urovni z conf log.validation_level (vychozi warning), prazdny parametr urovni info;
    urovni error jen chybu aplikace (zapis na disk, nazev z vlastni funkce rename).

    my ($error, @files) = $USER->saveUploadFile("photo", $home, "upload/images/", 0,
        {ext => ['jpg', 'png'], max_size => 5 * 1048576, rename => 'random'});

=cut

sub saveUploadFile {
    my ($self, $parameter_name, $home, $path, $rewrite_enable, $opts) = @_;

    $opts = {} unless (ref($opts) eq "HASH");

    my @filelist;

    my $CGI   = $self->getCGI();
    my $param = $self->getParam($parameter_name, 0, undef);

    # Nahrany soubor prichazi jako objekt (CGI::File::Temp); textova hodnota upload neni.
    my @handles;
    if (ref($param) and ref($CGI) and UNIVERSAL::can($CGI, 'upload')) {
        @handles = grep { defined($_) } $CGI->upload($parameter_name);
    }
    unless (@handles) {
        $LOG->info("SaveUploadFile, parameter:$parameter_name is empty");
        return ("error_parameter_is_empty", @filelist);
    }

    my $max_files = $opts->{'max_files'};
    if (defined($max_files) and $max_files =~ /\A[0-9]+\z/ and @handles > $max_files) {
        $self->logInputError("SaveUploadFile, parameter:$parameter_name has " . scalar(@handles) . " files, max_files:$max_files");
        return ("error_file_count", @filelist);
    }

    my $dir      = $home . $path;
    my $max_size = $opts->{'max_size'};
    $max_size = undef unless (defined($max_size) and $max_size =~ /\A[0-9]+\z/);
    my $rename = $opts->{'rename'};

    # 1. kontrola vsech souboru (nic se zatim nezapisuje)
    my (@plan, %used);
    my $index = 0;
    foreach my $fh (@handles) {
        my $name = $self->cleanFileName("$fh");
        unless (defined($name) and $self->checkUploadType($name, $opts->{'ext'})) {
            $self->logInputError("SaveUploadFile, file name or type is not allowed (parameter:$parameter_name)");
            return ("error_file_type", @filelist);
        }

        my ($ext) = ($name =~ /\.([A-Za-z0-9]+)\z/);
        $ext = (defined($ext) ? lc($ext) : '');
        if (ref($rename) eq "CODE") {
            $name = $self->cleanFileName($rename->($name, $ext, $index));
            unless (defined($name) and $self->checkUploadType($name, $opts->{'ext'})) {
                $LOG->error("SaveUploadFile, renamed file name or type is not allowed (parameter:$parameter_name)");
                return ("error_file_type", @filelist);
            }
        } elsif (defined($rename) and !ref($rename) and $rename eq 'random') {
            $name = $self->genToken(16) . (length($ext) ? ".$ext" : '');
        }

        my $io_handle = $fh->handle;
        if (defined($max_size)) {
            my $size = -s $io_handle;
            if (defined($size) and $size > $max_size) {
                $self->logInputError("SaveUploadFile, file $path$name is too big: $size > max_size:$max_size");
                return ("error_file_size", @filelist);
            }
        }

        if (!$rewrite_enable and ($used{$name} or -e $dir . $name)) {
            $self->logInputError("SaveUploadFile, file exists: $path$name, rewrite_enable:" . ($rewrite_enable ? 1 : 0));
            return ("error_file_is_exist", @filelist);
        }
        $used{$name} = 1;

        push(@plan, [$io_handle, $name]);
        $index++;
    }

    # 2. zapis
    unless (-d $dir) {
        unless (eval { local $SIG{__DIE__} = 'DEFAULT'; make_path($dir); 1 }) {
            my $err = $@;
            chomp($err);
            $LOG->error("SaveUploadFile, cannot create directory $path: $err");
            return ("error_file_write", @filelist);
        }
    }

    foreach my $item (@plan) {
        my ($io_handle, $name) = @{$item};
        my $target = $dir . $name;

        $LOG->info("SaveUploadFile new file to: $path$name");
        $LOG->delay("SaveUploadFile");

        # bez prepisu O_EXCL: existenci hlida az otevreni souboru (zadne okno mezi kontrolou a zapisem)
        my $out;
        unless (sysopen($out, $target, O_WRONLY | O_CREAT | ($rewrite_enable ? O_TRUNC : O_EXCL), 0666)) {
            my $exists = (($! == EEXIST) ? 1 : 0);
            $LOG->error("SaveUploadFile, cannot write $path$name: $!");
            return (($exists ? "error_file_is_exist" : "error_file_write"), @filelist);
        }
        binmode($out);
        eval { $io_handle->seek(0, 0); };

        my ($ok, $total, $toobig) = (1, 0, 0);
        while (my $bytesread = $io_handle->read(my $buffer, 65536)) {
            $total += $bytesread;
            if (defined($max_size) and $total > $max_size) {
                ($ok, $toobig) = (0, 1);
                last;
            }
            unless (print {$out} $buffer) {
                $ok = 0;
                last;
            }
        }
        $ok = 0 unless (close($out));
        unless ($ok) {
            if   ($toobig) { $self->logInputError("SaveUploadFile, file $path$name is bigger than max_size:$max_size"); }
            else           { $LOG->error("SaveUploadFile, write of $path$name failed: $!"); }
            unlink($target);
            return (($toobig ? "error_file_size" : "error_file_write"), @filelist);
        }

        push(@filelist, $name);
        $LOG->delay("SaveUploadFile", "upload file to: $path$name");
    }
    return (undef, @filelist);
}

=head2 B<[Private] cleanFileName($name)>

    Z nazvu souboru od klienta udela bezpecny nazev: vezme jen cast za poslednim lomitkem (/ i \),
    diakritiku prevede na ASCII (UTF-8 -> NFKD bez kombinujicich znaku), kazdou skupinu znaku mimo
    A-Z a-z 0-9 . _ - nahradi jednim podtrzitkem, odstrani koncove tecky a zkrati nazev na 200 znaku
    (pripona zustava). Vraci undef pro prazdny nazev, nazev zacinajici teckou (skryte soubory,
    .htaccess) a nazev bez jedineho pismena nebo cislice.

=cut

sub cleanFileName {
    my ($self, $name) = @_;

    return undef unless (defined($name));
    $name = "$name";
    $name =~ s{\A.*[/\\]}{}s;

    my $chars = $name;
    unless (utf8::is_utf8($chars)) {
        $chars = eval { local $SIG{__DIE__} = 'DEFAULT'; Encode::decode('UTF-8', $name, Encode::FB_CROAK | Encode::LEAVE_SRC) };
    }
    if (defined($chars)) {
        $chars = Unicode::Normalize::NFKD($chars);
        $chars =~ s/\p{Mn}+//g;
        $name = $chars;
    }

    $name =~ s/[^A-Za-z0-9._-]+/_/g;
    $name =~ s/\.+\z//;

    return undef if ($name eq '' or $name =~ /\A\./ or $name !~ /[A-Za-z0-9]/);

    if (length($name) > 200) {
        my ($ext) = ($name =~ /(\.[A-Za-z0-9]{1,16})\z/);
        $ext = '' unless (defined($ext));
        $name = substr($name, 0, 200 - length($ext)) . $ext;
    }
    return $name;
}

=head2 B<[Private] checkUploadType($name,$allowed)>

    Rozhodne, jestli se soubor s (ocistenym) nazvem $name smi ulozit. $allowed je volitelny seznam
    povolenych pripon (volba ext metody saveUploadFile): je-li zadan, musi v nem byt posledni
    pripona souboru. Ostatni casti nazvu za teckou (a bez seznamu i posledni pripona) nesmi byt mezi
    zakazanymi priponami: @UPLOAD_DENY_EXT a konfigurace pwe.upload_deny_ext (pole, nebo retezec
    oddeleny carkami ci mezerami). Vraci 1/0.

=cut

sub checkUploadType {
    my ($self, $name, $allowed) = @_;

    my @parts = split(/\./, lc($name));
    shift(@parts);
    my $ext = (@parts ? $parts[-1] : '');

    my $conf = $CONF->getValue("pwe", "upload_deny_ext", []);
    my @conf = (ref($conf) eq "ARRAY" ? @{$conf} : (defined($conf) ? split(/[\s,]+/, $conf) : ()));
    my %deny = map { my $e = lc($_); $e =~ s/\A\.//; ($e => 1) } grep { defined($_) and length($_) } (@UPLOAD_DENY_EXT, @conf);

    if (ref($allowed) eq "ARRAY") {
        my %allow = map { my $e = lc($_); $e =~ s/\A\.//; ($e => 1) } grep { defined($_) and length($_) } @{$allowed};
        return 0 unless (length($ext) and $allow{$ext});
        pop(@parts);
        delete @deny{keys %allow};
    }

    foreach my $part (@parts) {
        return 0 if ($deny{$part});
    }
    return 1;
}

=head2 B<[Public] getMessenger()>

    Metoda vrati HTML zpravu (messenger) ulozenou pres setMessenger() a zaroven ji z opts smaze,
    takze se zobrazi jen jednou. Pokud zadna zprava neni, vraci undef.

=cut

sub getMessenger {
    my $self = shift;
    my $msg  = $self->getOpts("messenger");
    $self->delOpts("messenger");
    return $msg;
}

=head2 B<[Public] existMessenger()>

    Metoda vraci 1, pokud je nastavena zprava (messenger), jinak undef.

=cut

sub existMessenger {
    my $self = shift;
    return $self->existOpts("messenger");
}

=head2 B<[Private] existOpts($key,$value)>

    Metoda vraci 1, pokud v uzivatelskem nastaveni (options) existuje zaznam pod klicem $key,
    pripadne pod podklicem $value; jinak undef. S podklicem vraci undef i tehdy, kdyz je pod
    klicem ulozena hodnota bez podklicu.

=cut

sub existOpts {
    my ($self, $key, $value) = @_;

    my $options = $self->{'options'};
    return undef unless (defined($key) and ref($options) eq "HASH" and exists($options->{$key}));
    return 1 unless (defined($value) and length($value));
    return undef unless (ref($options->{$key}) eq "HASH" and exists($options->{$key}->{$value}));
    return 1;
}

=head2 B<[Public] existGroup($group)>

    Metoda vraci 1, pokud uzivatel patri do skupiny (role) $group, napr. 'admin'; jinak 0.

=cut

sub existGroup {
    my ($self, $group) = @_;
    return 0 if (!exists($self->{'group'}->{$group}));
    return 1;
}

=head2 B<[Public] existParam($parameter)>

    Metoda vraci 1, pokud byl v requestu poslan vstupni parametr $parameter (i s prazdnou
    hodnotou), jinak 0. Pro kontrolu neprazdne hodnoty viz isdefinedParam().

=cut

sub existParam {
    my ($self, $parameter) = @_;
    return 0 if (!exists($self->{'parameters'}->{$parameter}));
    return 1;
}

=head2 B<[Public] existLastParam($parameter)>

    Metoda vraci 1, pokud parametr $parameter existoval v predchozim requestu, jinak 0.

=cut

sub existLastParam {
    my ($self, $parameter) = @_;
    return 0 unless (ref($self->{'lastparameters'}) eq "HASH");
    return 0 if (!exists($self->{'lastparameters'}->{$parameter}));
    return 1;
}

=head2 B<[Public] existLastParams()>

    Metoda vraci 1, pokud v predchozim requestu existoval alespon jeden parametr, jinak 0.

=cut

sub existLastParams {
    my $self = shift;
    return ((ref($self->{'lastparameters'}) eq "HASH" and %{$self->{'lastparameters'}}) ? 1 : 0);
}

=head2 B<[Public] isdefinedParam($parameter)>

    Metoda vraci 1, pokud vstupni parametr $parameter existuje a jeho prvni hodnota neni prazdny
    retezec '' (ani undef); jinak 0. Hodnota tvorena jen novym radkem prazdna neni. Pouziva se
    v deklarativni validaci (Libs::Pages) pro kontrolu povinnych parametru.

=cut

sub isdefinedParam {
    my ($self, $parameter) = @_;
    return 0 if (!$self->existParam($parameter));
    my $value = @{$self->{'parameters'}->{$parameter}}[0];
    return 0 unless (defined($value));
    return 0 if ("$value" eq '');
    return 1;
}

=head2 B<[Public] deleteGroup($name)>

    Odebere uzivateli skupinu (napr. 'guest' po prihlaseni).

=cut

sub deleteGroup {
    my ($self, $name) = @_;
    delete $self->{'group'}->{$name};
}

=head2 B<[Public] flush()>

    Konec requestu (vola pwe.fcgi). Pokud je enable_opt zapnuty a pwe.save_opt_to = "file",
    ulozi stav uzivatele do opts souboru (saveOpts) - jen kdyz je co ulozit a stav se zmenil.
    Pak kompletne vynuluje stav requestu (sid, page, func, uid, skupiny, parametry, env, options,
    jazyk); to plati i tehdy, kdyz ulozeni selze (chyba se jen zaloguje, proces nespadne).
    Pri save_opt_to = "db" musi perzistenci zajistit aplikace (napr. Services::Session).

=cut

sub flush {
    my $self = shift;

    unless (eval { local $SIG{__DIE__} = 'DEFAULT'; $self->saveOpts(); 1 }) {
        my $err = $@;
        chomp($err);
        eval { $LOG->error("Saving opts FAILED: " . $self->maskSid("$err")); };
    }

    # CLEAR USER DATA
    $self->{'sid'}            = undef;
    $self->{'page'}           = undef;
    $self->{'func'}           = undef;
    $self->{'uid'}            = undef;
    $self->{'language'}       = @{$CONF->getValue("http", "languages", ["CZE"])}[0];
    $self->{'language_set'}      = 0;
    $self->{'language_detected'} = 0;
    $self->{'opt'}            = $CONF->getValue("pwe", "enable_opt", 1);
    $self->{'CGI'}            = {};
    $self->{'env'}            = {};
    $self->{'group'}          = {};
    $self->{'parameters'}     = {};
    $self->{'lastpage'}       = undef;
    $self->{'lastfunc'}       = undef;
    $self->{'lastenv'}        = {};
    $self->{'lastparameters'} = {};
    $self->{'options'}        = {};
    $self->{'sid_new'}        = 0;
    $self->{'opt_loaded'}     = 0;
    $self->{'opt_image'}      = undef;
    $self->{'old_sids'}       = [];
    $self->{'csrf'}           = undef;
    $self->{'json'}           = undef;
    $self->{'field_errors'}   = {};
    $self->{'messenger_old'}  = 0;
    $self->{'messenger_new'}  = 0;
}

=head2 B<[Private] saveOpts()>

    Ulozi stav session do souboru opts (vola flush pri save_opt_to = file):

      - nova session (bez nacteneho souboru) se zapise, jen kdyz ma stav: neco v options, jiny nez
        vychozi jazyk, nebo je zapnute pwe.opts_save_last (ve striktnim rezimu pwe.session_strict ji
        zalozil uz registerSid pri odeslani cookie a tady se prepise jen pri zmene);
      - nactena session se prepise jen pri zmene stavu proti otisku z loadOpts (pozna i zmenu dat
        vracenych getOpts bez volani setOpts);
      - nactena session, jejiz soubor mezitim zmizel (zrusil ji soubezny request), se neobnovuje.

    Nejdriv smaze soubory sid zrusenych v tomto requestu (regenerateSid, destroySession).
    Adresar se zaklada rekurzivne s pravy 0700, soubor ma 0600. Po zalozeni noveho souboru
    prilezitostne uklidi expirovane soubory (cleanupOpts). Vraci 1, kdyz zapsala, jinak 0.

=cut

sub saveOpts {
    my $self = shift;

    my $sid = $self->getSid();
    return 0 unless (defined($sid) and length($sid));
    return 0 unless ($CONF->getValue("pwe", "save_opt_to", "file") eq "file");

    # sid zrusena v tomto requestu uz neplati - jejich soubory pryc (stav se ulozi pod novym sid);
    # maze se jako prvni, aby stare sid neprezilo ani pripadnou chybu zapisu
    foreach my $old (@{$self->{'old_sids'}}) {
        next if ($old eq $sid);
        unlink($self->optsFile($old));
    }

    my $written = 0;

    if ($self->getValue("opt", undef, 1)) {
        my $file  = $self->optsFile($sid);
        my $exp   = $self->exportUserData();
        my $write = 0;

        if ($self->{'opt_loaded'}) {
            my $image = $self->freezeUserData($exp);
            $write = 1 unless (defined($image) and defined($self->{'opt_image'}) and $image eq $self->{'opt_image'});
            $write = 0 if ($write and !-f $file);
        } else {
            my $default = @{$CONF->getValue("http", "languages", ["CZE"])}[0];
            $write = 1 if (exists($exp->{'lastpage'}) or %{$exp->{'options'}});
            $write = 1 if (defined($exp->{'language'}) and defined($default) and $exp->{'language'} ne $default);
            $write = 1 if ($exp->{'language_set'});
        }

        $written = $self->storeOpts($file, $exp) if ($write);
    }

    return $written;
}

=head2 B<[Private] storeOpts($file,$data)>

    Zapise data session do souboru opts $file: chybejici adresar zalozi rekurzivne s pravy 0700
    (chyba = die), soubor zapise pres writeFile a po zalozeni noveho souboru prilezitostne uklidi
    expirovane soubory (cleanupOpts). Vraci 1, kdyz zapsala, jinak 0. Pouziva saveOpts a registerSid.

=cut

sub storeOpts {
    my ($self, $file, $data) = @_;

    my $new = (-e $file ? 0 : 1);
    my $dir = $file;
    $dir =~ s{[^/]+\z}{};
    unless (-d $dir) {
        my $umask = umask(077);
        my $ok    = eval { local $SIG{__DIE__} = 'DEFAULT'; make_path($dir); 1 };
        my $err   = $@;
        umask($umask);
        die $err unless ($ok);
    }
    my $written = $self->writeFile($data, $file);
    $self->cleanupOpts($dir) if ($written and $new);
    return $written;
}

=head2 B<[Private] cleanupOpts($dir)>

    Prilezitostny uklid adresare se soubory opts: pri prvnim novem souboru zalozenem timto procesem
    a pak pri kazdem pwe.opts_cleanup_every-tem (vychozi 20; 0 = vypnuto) projde adresar $dir (jeden
    z 16 podadresaru podle zacatku sid) a smaze soubory *.bin a *.tmp starsi nez
    pwe.expire_opts_time hodin. Bez expirace (0) nedela nic. Jeden pruchod trva nejvys asi 0,25 s -
    velmi plny adresar se uklidi postupne. Vraci pocet smazanych souboru.

=cut

sub cleanupOpts {
    my ($self, $dir) = @_;

    my $expire = $self->optsExpire();
    return 0 unless ($expire);

    my $every = $CONF->getValue("pwe", "opts_cleanup_every", 20);
    return 0 unless (defined($every) and !ref($every) and $every =~ /\A[0-9]+\z/ and $every > 0);

    my $count = $self->{'opt_new_count'}++;
    return 0 if ($count % $every);

    opendir(my $dh, $dir) or return 0;

    my $limit = time() - $expire;
    my $stop  = Time::HiRes::time() + 0.25;
    my ($seen, $removed) = (0, 0);
    while (defined(my $name = readdir($dh))) {
        last if (!(++$seen % 256) and Time::HiRes::time() > $stop);
        next unless ($name =~ /\.(?:bin|tmp)\z/);
        my @stat = lstat($dir . $name);
        next unless (@stat and -f _ and $stat[9] < $limit);
        $removed++ if (unlink($dir . $name));
    }
    closedir($dh);

    $LOG->debug("Opts cleanup: $removed expired files removed from " . $self->maskSid($dir)) if ($removed);
    return $removed;
}

=head2 B<[Private] KOMODO()>

    Mrtvy kod pro IDE (Komodo/VS Code), aby umelo doplnit typy globalnich promennych.
    Nikdy se nevola - prvni prikaz je return.

=cut

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
    require Libs::Config;
    require Libs::Log;
    require Libs::MyDBI;
    require Libs::Validate;
    $LOG      = new Libs::Log;
    $CONF     = new Libs::Config;
    $DBI      = new Libs::MyDBI;
    $VALIDATE = new Libs::Validate;
}

1;
