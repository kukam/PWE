package Services::Accounts::Accounts;

=head1 NAME

Services::Accounts::Accounts - ucty uzivatelu: prihlaseni, registrace, potvrzeni e-mailu, obnova a zmena hesla

=cut

use strict;
use Digest::SHA qw(sha256_hex);
use MIME::QuotedPrint qw(encode_qp);
use Time::Local qw(timegm);

=head1 DESCRIPTION

    Sluzba nad tabulkou account (entita Account) a sloupcem uid tabulky session. Potrebuje sluzby
    Session, Throttle a Email (pwe.core_services) a entity Account, Session a MailQueue
    (pwe.core_entities). Prihlaseny ucet nese radek session ve sloupci uid; current() podle nej
    nacte ucet a nastavi $USER->setUid a skupiny.

    my $account = $ACCOUNTS->login($email, $heslo);      # hash uctu | undef (duvod: lastError)
    my $account = $ACCOUNTS->current();                  # prihlaseny ucet | undef
    $ACCOUNTS->logout();

    Hash uctu: uid, email, name, groups (pole), lang, active, email_verified, last_login,
    has_password. Hash hesla ani otisk odkazu v nem nejsou.

    Zaruky:

    - heslo se uklada jen jako hash ($USER->hashPassword), overuje $USER->verifyPassword - i pro
      neznamy, vypnuty a bezheslovy ucet (stejna doba odpovedi); starsi hash se po prihlaseni prepise
    - prihlaseni vymeni id session, odhlaseni session zrusi, zmena a obnova hesla ukonci ostatni
      session uctu
    - odkaz z e-mailu je 32 nahodnych bajtu; v databazi je jen jeho otisk SHA-256, plati jednou
      a jen po dobu accounts.reset_minutes (obnova) nebo accounts.verify_hours (potvrzeni, pozvanka);
      ucet ma nejvys jeden platny odkaz
    - limity (Services::Throttle): neuspesna prihlaseni na dvojici e-mail + adresa a na adresu,
      zadosti o odkaz na heslo a e-maily z opakovane registrace na e-mail, registrace na adresu,
      spatna hesla pri zmene hesla a potvrzeni e-mailu na ucet
    - requestReset odpovida stejne pro znamou i neznamou adresu; register se zapnutym
      accounts.verify_email take (majitel existujiciho uctu dostane upozorneni)
    - e-mail z registrace potvrdi jen ten, kdo ma odkaz ze schranky a zna heslo z teze registrace
      (confirm); nova registrace nepotvrzene adresy heslo i odkaz predchozi registrace rusi
    - odkazy v e-mailech se skladaji z http.base_url, nikdy z hlavicky Host

    Konfigurace (sekce accounts, vsechny klice nepovinne):

      registration    => 0       1 = navstevnik si smi zalozit ucet (register)
      verify_email    => 1       1 = ucet z registrace se prihlasi az po potvrzeni e-mailu
      reset_minutes   => 60      platnost odkazu na obnovu hesla
      verify_hours    => 48      platnost odkazu na potvrzeni e-mailu a pozvanky
      login_limit     => 5       neuspesna prihlaseni na dvojici e-mail + adresa za login_window s
      login_window    => 900
      login_ip_limit  => 20      neuspesna prihlaseni z jedne adresy za login_ip_window s
      login_ip_window => 900
      reset_limit     => 3       zadosti o odkaz na heslo pro jednu adresu za reset_window s (okno
                                 nejvys reset_minutes); stejny limit maji e-maily z opakovane registrace
      reset_window    => 3600
      register_limit  => 5       registrace z jedne adresy za register_window s
      register_window => 3600
      group           => "user"  skupina kazdeho prihlaseneho uctu ("" = zadna)
      page            => "account"   stranka, na kterou vedou odkazy v e-mailech
      home            => "default"   stranka, na kterou Pages::account presmeruje po prihlaseni
      email_from      => ""      odesilatel e-mailu ("" = email.from, web.email_from, web.company_email,
                                 web.email_admin)

    Texty e-mailu jsou v Services/Accounts/rb.tmpl (vychozi jazyk) a rb_<LANG>.tmpl; e-mail se
    pise v jazyce uctu (sloupec lang), ne v jazyce requestu.

=cut

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $SESSION, $THROTTLE, $EMAIL);

# Vychozi hodnoty sekce accounts.
my %DEFAULT = (
    'registration'    => 0,
    'verify_email'    => 1,
    'reset_minutes'   => 60,
    'verify_hours'    => 48,
    'login_limit'     => 5,
    'login_window'    => 900,
    'login_ip_limit'  => 20,
    'login_ip_window' => 900,
    'reset_limit'     => 3,
    'reset_window'    => 3600,
    'register_limit'  => 5,
    'register_window' => 3600,
    'group'           => 'user',
    'page'            => 'account',
    'home'            => 'default',
    'email_from'      => '',
);

# Klice s hodnotou 1/0, klice s nazvem (identifikator) a sloupce, podle kterych se ucet hleda.
my %IS_FLAG   = map { $_ => 1 } qw(registration verify_email);
my %IS_NAME   = map { $_ => 1 } qw(group page home);
my %IS_LOOKUP = map { $_ => 1 } qw(uid email token_hash);

# Druh e-mailu => formular stranky, na ktery vede jeho odkaz.
my %MAIL_FORM = ('verify' => 'confirm', 'reset' => 'reset', 'invite' => 'reset', 'exists' => 'forgot');

=head2 B<[Public] new($conf,$log,$validate,$dbi,$entities,$user,$web)>

    Konstruktor sluzby (vola ho loader pri startu enginu).

=cut

sub new {
    my ($class, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI      = $dbi;
    $LOG      = $log;
    $WEB      = $web;
    $CONF     = $conf;
    $USER     = $user;
    $VALIDATE = $validate;
    $ENTITIES = $entities;

    my $self = {
        'identity'    => undef,    # sluzba Identity, kdyz ji web pouziva
        'request'     => undef,    # ucet nacteny v tomto requestu: { sid, uid, account, groups }
        'error'       => undef,    # duvod posledniho neuspesneho login()
        'retry_after' => 0,
    };

    bless $self, $class;
    return $self;
}

=head2 B<[Private] Service_Session($service)>

    Injektaz sluzby Session (vola loader): radek session nese uid prihlaseneho uctu.

=cut

sub Service_Session {
    my ($self, $input) = @_;
    $SESSION = $input;
}

=head2 B<[Private] Service_Throttle($service)>

    Injektaz sluzby Throttle (vola loader): pocitadla pokusu.

=cut

sub Service_Throttle {
    my ($self, $input) = @_;
    $THROTTLE = $input;
}

=head2 B<[Private] Service_Email($service)>

    Injektaz sluzby Email (vola loader): fronta odchozich e-mailu.

=cut

sub Service_Email {
    my ($self, $input) = @_;
    $EMAIL = $input;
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
    require Libs::Validate;
    require Libs::MyDBI;
    require Libs::Entities;
    require Libs::User;
    require Libs::Web;
    require Services::Session::Session;
    require Services::Throttle::Throttle;
    require Services::Email::Email;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Libs::Web;
    $SESSION  = new Services::Session::Session;
    $THROTTLE = new Services::Throttle::Throttle;
    $EMAIL    = new Services::Email::Email;
}

=head2 B<[Public] flush()>

    Konec requestu (vola Libs::Services): zapomene ucet nacteny v tomto requestu a duvod
    posledniho neuspesneho prihlaseni.

=cut

sub flush {
    my $self = shift;
    $self->{'request'}     = undef;
    $self->{'error'}       = undef;
    $self->{'retry_after'} = 0;
}

=head2 B<[Public] setIdentity($sluzba)>

    Prihlasi sluzbu Identity (prihlaseni pres ucet u jine sluzby). Vola ji sama ve svem injektoru
    Service_Accounts, takze web bez ni nic nenastavuje.

=cut

sub setIdentity {
    my ($self, $service) = @_;
    $self->{'identity'} = $service;
}

=head2 B<[Public] identity()>

    Sluzba Identity, kdyz ji web pouziva, jinak undef.

=cut

sub identity {
    my $self = shift;
    return $self->{'identity'};
}

=head2 B<[Public] conf($klic)>

    Vraci hodnotu klice sekce accounts (seznam klicu a vychozich hodnot viz DESCRIPTION).
    Prepinace (registration, verify_email) vraci jako 1/0, u ciselnych klicu nahradi neplatnou
    hodnotu (jinou nez cele cislo 1 - 9999999) vychozi. Neznamy klic vraci undef.

=cut

sub conf {
    my ($self, $key) = @_;

    return undef unless (defined($key) and exists($DEFAULT{$key}));

    my $def   = $DEFAULT{$key};
    my $value = $CONF->getValue('accounts', $key, $def);
    $value = $def unless (defined($value) and !ref($value));

    if ($IS_FLAG{$key}) {
        return (($value =~ /\A(?:1|true|yes|on)\z/i) ? 1 : 0);
    }
    if ($IS_NAME{$key}) {
        return '' if ($key eq 'group' and $value eq '');
        return (($value =~ /\A[A-Za-z][A-Za-z0-9_]{0,63}\z/) ? $value : $def);
    }
    return $value if ($key eq 'email_from');

    return (($value =~ /\A[0-9]{1,7}\z/ and $value > 0) ? ($value + 0) : $def);
}

=head2 B<[Public] lastError()>

    Duvod, proc posledni login() v tomto requestu vratil undef: 'invalid' (spatny e-mail nebo
    heslo, vypnuty ucet, ucet bez hesla), 'locked' (vycerpany limit pokusu, viz retryAfter),
    'unverified' (heslo souhlasi, e-mail jeste neni potvrzeny), 'error' (chyba uloziste nebo
    tabulka session bez sloupce uid). Po uspechu undef.

=cut

sub lastError {
    my $self = shift;
    return $self->{'error'};
}

=head2 B<[Public] retryAfter()>

    Po login() s duvodem 'locked' pocet sekund do konce okna limitu, jinak 0.

=cut

sub retryAfter {
    my $self = shift;
    return ($self->{'retry_after'} || 0);
}

=head2 B<[Public] login($email,$heslo)>

    Prihlasi ucet. Vraci hash uctu, pri neuspechu undef (duvod lastError). Po uspechu vymeni id
    session ($SESSION->regenerate), zapise do ni uid, nastavi $USER->setUid a skupiny, ulozi cas
    prihlaseni a vynuluje pocitadlo neuspesnych pokusu dvojice e-mail + adresa. Hash hesla, ktery
    neodpovida dnesnimu nastaveni (passwordNeedsRehash), prepise novym.

    Neuspesny pokus se zapocita dvojici e-mail + adresa (accounts.login_limit) i adrese
    (accounts.login_ip_limit); zamceny klic heslo neoveruje. Heslo se overuje i pro neznamy,
    vypnuty a bezheslovy ucet, aby odpoved trvala stejne dlouho.

=cut

sub login {
    my ($self, $email, $password) = @_;

    $self->{'error'}       = undef;
    $self->{'retry_after'} = 0;

    $password = '' unless (defined($password) and !ref($password));

    my %pair     = ('limit' => $self->conf('login_limit'),    'window' => $self->conf('login_window'));
    my %address  = ('limit' => $self->conf('login_ip_limit'), 'window' => $self->conf('login_ip_window'));
    my $ip_key   = $THROTTLE->key('ip');
    my $pair_key = $self->pairKey($email);

    foreach my $check (['accounts:login', $pair_key, \%pair], ['accounts:login-ip', $ip_key, \%address]) {
        my $state = $THROTTLE->peek($check->[0], $check->[1], %{$check->[2]});
        return $self->fail('locked', $state->{'retry_after'}) unless ($state->{'allowed'});
    }

    $email = $self->normEmail($email);

    my $row    = (length($email) ? $self->row('email', $email) : undef);
    my $usable = (($row and $row->{'active'} and defined($row->{'password_hash'}) and length($row->{'password_hash'})) ? 1 : 0);

    # bez pouzitelneho uctu se hash pocita naprazdno (stejna doba odpovedi)
    my $match = $USER->verifyPassword($password, ($usable ? $row->{'password_hash'} : undef));

    unless ($usable and $match) {
        $THROTTLE->hit('accounts:login',    $pair_key, %pair);
        $THROTTLE->hit('accounts:login-ip', $ip_key,   %address);
        $LOG->info("Accounts: neuspesne prihlaseni");
        return $self->fail('invalid');
    }

    if ($self->conf('verify_email') and !$self->filled($row->{'email_verified'})) {
        $LOG->info("Accounts: prihlaseni uctu uid:$row->{'uid'} odmitnuto - e-mail neni potvrzeny");
        return $self->fail('unverified');
    }

    return $self->fail('error') unless ($self->sessionReady());

    # novy hash jen na miste toho, proti kteremu se heslo overilo (soubezna zmena hesla zustava)
    if ($USER->passwordNeedsRehash($row->{'password_hash'})) {
        my $hash = $USER->hashPassword($password);
        $self->updateWhere('password_hash = ?', 'uid = ? AND password_hash = ?', [$hash, $row->{'uid'}, $row->{'password_hash'}]) if (defined($hash));
    }

    $THROTTLE->reset('accounts:login', $pair_key);

    return $self->enter($row);
}

=head2 B<[Public] signIn($uid)>

    Prihlasi ucet bez hesla - vola ji kod, ktery navstevnika overil jinak (Services::Identity).
    Session, skupiny a cas prihlaseni nastavi stejne jako login(). Vraci hash uctu, pri neuspechu
    undef (duvod lastError): 'invalid' (ucet neexistuje nebo je vypnuty), 'unverified', 'error'.

=cut

sub signIn {
    my ($self, $uid) = @_;

    $self->{'error'}       = undef;
    $self->{'retry_after'} = 0;

    my $row = $self->row('uid', $uid);
    return $self->fail('invalid')    unless ($row and $row->{'active'});
    return $self->fail('unverified') if ($self->conf('verify_email') and !$self->filled($row->{'email_verified'}));
    return $self->fail('error')      unless ($self->sessionReady());

    return $self->enter($row);
}

=head2 B<[Private] sessionReady()>

    Nacte session, i kdyz to v tomto requestu jeste nikdo neudelal. Vraci 1, bez sloupce uid
    v tabulce session 0.

=cut

sub sessionReady {
    my $self = shift;

    $SESSION->newSession() unless ($SESSION->existKey('sid'));
    return 1 if ($SESSION->existKey('uid'));

    $LOG->error("Accounts: tabulka session nema sloupec uid - prihlaseni nejde ulozit (krok migrace uctu)");
    return 0;
}

=head2 B<[Private] enter($radek)>

    Prihlasi overeny ucet: ulozi cas prihlaseni (a jazyk, kdyz ho ucet nema), vymeni id session,
    zapise do ni uid a nastavi $USER uid a skupiny. Vraci hash uctu.

=cut

sub enter {
    my ($self, $row) = @_;

    my %change = ('last_login' => $self->stamp(time()));
    my $lang = $USER->getValue('language', undef, undef);
    $change{'lang'} = $lang if (!$self->filled($row->{'lang'}) and defined($VALIDATE->is_language($lang)));
    $self->save($row->{'uid'}, \%change);
    $row->{$_} = $change{$_} foreach (keys %change);

    # nove id session: cookie podstrcena pred prihlasenim prestava platit
    $SESSION->regenerate();
    $SESSION->setValue('uid', $row->{'uid'});

    my $account = $self->account($row);
    $self->remember($account);
    $LOG->info("Accounts: prihlasen ucet uid:$row->{'uid'}");

    return $account;
}

=head2 B<[Public] logout()>

    Odhlasi uzivatele: zrusi session ($SESSION->destroySession - novy prazdny radek pod novym id),
    odebere $USER uid a skupiny uctu a vrati skupinu guest. Jazyk navstevnika zustava. Vraci 1.

=cut

sub logout {
    my $self = shift;

    my $lang = $USER->getValue('language', undef, undef);

    $self->forget();
    $SESSION->destroySession();

    if (defined($VALIDATE->is_language($lang))) {
        $SESSION->setValue('lang', $lang) if ($SESSION->existKey('lang'));
        $USER->setLanguage($lang);
    }

    return 1;
}

=head2 B<[Public] current()>

    Vraci hash uctu prihlaseneho v teto session, jinak undef. Ucet nacte podle sloupce uid session
    (jednou za request), nastavi $USER->setUid, odebere skupinu guest a prida skupinu
    accounts.group a skupiny uctu. Kdyz ucet mezitim zanikl nebo je vypnuty, prihlaseni session
    zrusi (uid = NULL) a vraci undef.

    Typicky se vola z newRequest sluzby UserAccount hned po $SESSION->newSession(). Session,
    kterou v requestu jeste nikdo nenacetl, si nacte sama.

=cut

sub current {
    my $self = shift;

    $SESSION->newSession() unless ($SESSION->existKey('sid'));

    my $uid = $SESSION->getValue('uid', undef);
    return undef unless (defined($uid) and !ref($uid) and $uid =~ /\A[1-9][0-9]{0,17}\z/);

    my $sid  = $USER->getSid();
    my $seen = $self->{'request'};
    return $seen->{'account'} if ($seen and defined($sid) and $seen->{'sid'} eq $sid and $seen->{'uid'} eq $uid);

    my $row = $self->row('uid', $uid);
    unless ($row and $row->{'active'}) {
        $LOG->info("Accounts: ucet uid:$uid neexistuje nebo je vypnuty - prihlaseni session zruseno");
        $self->forget();
        $SESSION->setValue('uid', undef);
        return undef;
    }

    my $account = $self->account($row);
    $self->remember($account);

    return $account;
}

=head2 B<[Public] register(email => $email, password => $heslo, name => $jmeno, lang => $jazyk)>

    Registrace navstevnikem. Vraci { ok => 1, verify => 1|0 } nebo { error => $duvod }:

      disabled   registrace je vypnuta (accounts.registration => 0)
      email      neplatna adresa
      password   heslo neprojde pravidlem is_password
      name       jmeno delsi nez 120 znaku nebo s ridicim znakem
      locked     vycerpany limit registraci z adresy (retry_after => sekundy)
      exists     adresa uz ucet ma - jen s accounts.verify_email => 0
      error      chyba uloziste

    S accounts.verify_email => 1 ucet ceka na potvrzeni: na adresu jde e-mail s odkazem
    (confirm) a prihlaseni je do te doby odmitnuto. Pro adresu, ktera uz ucet ma, je odpoved
    stejna: majitel dostane upozorneni a ucet se nemeni; registraci, ktera na potvrzeni teprve
    ceka, nahradi tato (heslo, jmeno, jazyk, novy odkaz - predchozi prestava platit). Jazyk uctu
    je lang, jinak jazyk requestu.

=cut

sub register {
    my ($self, %opt) = @_;

    return {'error' => 'disabled'} unless ($self->conf('registration'));

    my $email = $self->normEmail($opt{'email'});
    return {'error' => 'email'} unless (length($email));

    my $password = $opt{'password'};
    return {'error' => 'password'} unless (defined($password) and !ref($password) and defined($VALIDATE->is_password($password)));

    my $name = $self->cleanName($opt{'name'});
    return {'error' => 'name'} unless (defined($name));

    my $state = $THROTTLE->hit('accounts:register', $THROTTLE->key('ip'), 'limit' => $self->conf('register_limit'), 'window' => $self->conf('register_window'));
    return {'error' => 'locked', 'retry_after' => $state->{'retry_after'}} unless ($state->{'allowed'});

    my $verify = $self->conf('verify_email');

    # hash se pocita i pro adresu, ktera uz ucet ma (stejna doba odpovedi)
    my $hash = $USER->hashPassword($password);
    return {'error' => 'error'} unless (defined($hash));

    my $lang = $self->mailLang(defined($opt{'lang'}) ? $opt{'lang'} : $USER->getValue('language', undef, undef));
    my %new  = ('password_hash' => $hash, 'name' => $name, 'lang' => $lang);

    my $exists = $self->row('email', $email);
    return $self->registerExisting($exists, $verify, \%new) if ($exists);

    my $uid = $self->insert({'email' => $email, %new});

    unless ($uid) {

        # soubezna registrace stejne adresy: druhy zapis odmitl unikatni klic
        $exists = $self->row('email', $email);
        return ($exists ? $self->registerExisting($exists, $verify, \%new) : {'error' => 'error'});
    }

    $LOG->info("Accounts: registrovan ucet uid:$uid");

    return {'ok' => 1, 'verify' => 0} unless ($verify);

    my $token = $self->issueToken($uid, 'verify', $self->conf('verify_hours') * 3600);
    $self->sendMail('verify', {'uid' => $uid, 'email' => $email, 'name' => $name, 'lang' => $lang}, 'token' => $token) if (defined($token));

    return {'ok' => 1, 'verify' => 1};
}

=head2 B<[Private] registerExisting($radek,$verify,$nova)>

    Registrace na adresu, ktera uz ucet ma. Bez potvrzovani e-mailem vraci { error => 'exists' }.
    S potvrzovanim vraci stejnou odpoved jako u noveho uctu. Registraci, ktera na potvrzeni
    teprve ceka, nahradi $nova = { password_hash, name, lang } a na adresu jde novy odkaz
    (replacePending); jinemu uctu (potvrzeny, pozvany, zalozeny z kodu) jde upozorneni a ucet se
    nemeni. Tyto e-maily na jednu adresu omezuje accounts.reset_limit; nad limit se nedeje nic.

=cut

sub registerExisting {
    my ($self, $row, $verify, $new) = @_;

    return {'error' => 'exists'} unless ($verify);

    if ($row->{'active'} and $self->mailAllowed($row->{'email'})) {
        my $token = $self->replacePending($row, $new);
        if (defined($token)) {
            $self->sendMail('verify', {%{$row}, 'name' => $new->{'name'}, 'lang' => $new->{'lang'}}, 'token' => $token);
        } else {
            $self->sendMail('exists', $row);
        }
    }

    return {'ok' => 1, 'verify' => 1};
}

=head2 B<[Private] replacePending($radek,$nova)>

    Nahradi registraci, ktera ceka na potvrzeni (e-mail nepotvrzeny, odkaz typu verify - i
    vyprsely), novou: heslo, jmeno, jazyk a novy odkaz zapise jednim prikazem UPDATE s podminkou
    na stav uctu. Heslo z drivejsi registrace tak nikdy neprezije s novym odkazem a mezitim
    potvrzeny ucet se nezmeni. Vraci novy token, pro jiny ucet nebo pri chybe undef.

=cut

sub replacePending {
    my ($self, $row, $new) = @_;

    return undef if ($self->filled($row->{'email_verified'}));
    return undef unless (defined($row->{'token_type'}) and $row->{'token_type'} eq 'verify');
    return undef unless (ref($new) eq 'HASH' and $self->filled($new->{'password_hash'}));

    my $token = $USER->genToken(32);
    my $name  = ($self->filled($new->{'name'}) ? $new->{'name'} : undef);
    my $count = $self->updateWhere(
        'password_hash = ?, name = ?, lang = ?, token_hash = ?, token_type = ?, token_expire = ?',
        'uid = ? AND token_type = ? AND email_verified IS NULL',
        [$new->{'password_hash'}, $name, $new->{'lang'}, sha256_hex($token), 'verify', $self->stamp(time() + $self->conf('verify_hours') * 3600), $row->{'uid'}, 'verify'],
    );

    return (($count == 1) ? $token : undef);
}

=head2 B<[Public] confirm($token,$heslo)>

    Potvrdi e-mail uctu odkazem z registrace a heslem, ktere bylo pri teto registraci zadano -
    samotny odkaz nestaci, takze ucet zalozeny nekym jinym majitel schranky potvrdit nemuze.
    Vraci { ok => 1, email => $email } nebo { error => $duvod }:

      token     neplatny, vyprsely, pouzity nebo jinemu ucelu vydany odkaz
      invalid   heslo nesouhlasi (odkaz plati dal)
      locked    prilis mnoho spatnych hesel (retry_after => sekundy)

    Odkaz plati jednou. Kdo heslo nezna, nastavi si nove pres requestReset - i to e-mail potvrdi.

=cut

sub confirm {
    my ($self, $token, $password) = @_;

    my ($row, $hash) = $self->tokenRow($token, 'verify');
    return {'error' => 'token'} unless ($row);

    $password = '' unless (defined($password) and !ref($password));

    my $uid   = $row->{'uid'};
    my %limit = ('limit' => $self->conf('login_limit'), 'window' => $self->conf('login_window'));
    my $state = $THROTTLE->peek('accounts:password', "uid=$uid", %limit);
    return {'error' => 'locked', 'retry_after' => $state->{'retry_after'}} unless ($state->{'allowed'});

    my $usable = $self->filled($row->{'password_hash'});
    unless ($USER->verifyPassword($password, ($usable ? $row->{'password_hash'} : undef)) and $usable) {
        $THROTTLE->hit('accounts:password', "uid=$uid", %limit);
        return {'error' => 'invalid'};
    }

    # podminka na otisk odkazu: nova registrace mezitim vymenila heslo i odkaz, potvrzeni neprojde
    return {'error' => 'token'} unless ($self->claimToken($uid, $hash, {'email_verified' => $self->stamp(time())}));

    $THROTTLE->reset('accounts:password', "uid=$uid");

    $LOG->info("Accounts: e-mail uctu uid:$uid potvrzen");
    return {'ok' => 1, 'email' => $row->{'email'}};
}

=head2 B<[Public] requestReset($email)>

    Posle na adresu odkaz na nastaveni noveho hesla (plati accounts.reset_minutes minut a nahradi
    predchozi odkaz uctu). Vraci { ok => 1 } bez ohledu na to, jestli adresa ucet ma - neznama
    adresa a vypnuty ucet e-mail nedostanou. Nad limit accounts.reset_limit zadosti na adresu vraci
    { error => 'locked', retry_after => sekundy } - take stejne pro znamou i neznamou adresu;
    posledni rozeslany odkaz v te dobe jeste plati.

=cut

sub requestReset {
    my ($self, $email) = @_;

    $email = $self->normEmail($email);
    return {'ok' => 1} unless (length($email));

    my $state = $self->mailState($email, 'reset');
    return {'error' => 'locked', 'retry_after' => $state->{'retry_after'}} unless ($state->{'allowed'});

    my $row = $self->row('email', $email);
    if ($row and $row->{'active'}) {
        my $minutes = $self->conf('reset_minutes');
        my $token   = $self->issueToken($row->{'uid'}, 'reset', $minutes * 60);
        $self->sendMail('reset', $row, 'token' => $token, 'minutes' => $minutes) if (defined($token));
    }

    return {'ok' => 1};
}

=head2 B<[Public] checkToken($token,$typ)>

    Vraci 1, kdyz je $token platny odkaz typu 'verify' (potvrzeni e-mailu) nebo 'reset' (nove
    heslo, pozvanka), jinak 0. Odkaz nespotrebuje - slouzi k zobrazeni formulare.

=cut

sub checkToken {
    my ($self, $token, $type) = @_;
    my ($row) = $self->tokenRow($token, $type);
    return ($row ? 1 : 0);
}

=head2 B<[Public] resetPassword($token,$nove)>

    Nastavi nove heslo odkazem z e-mailu (obnova hesla, pozvanka). Vraci { ok => 1, email => ... }
    nebo { error => 'password' } (heslo neprojde is_password), { error => 'token' } (neplatny,
    vyprsely, pouzity nebo jinemu ucelu vydany odkaz), { error => 'error' }. Odkaz plati jednou;
    uspech ukonci ostatni session uctu a potvrdi jeho e-mail (odkaz prisel do schranky).

=cut

sub resetPassword {
    my ($self, $token, $password) = @_;

    return {'error' => 'password'} unless (defined($password) and !ref($password) and defined($VALIDATE->is_password($password)));

    my ($row, $hash) = $self->tokenRow($token, 'reset');
    return {'error' => 'token'} unless ($row);

    my $new = $USER->hashPassword($password);
    return {'error' => 'error'} unless (defined($new));

    my %set = ('password_hash' => $new);
    unless ($self->filled($row->{'email_verified'})) {

        # nepotvrzeny ucet mohl se svou sluzbou propojit nekdo cizi
        return {'error' => 'error'} unless ($self->dropLinks($row->{'uid'}));
        $set{'email_verified'} = $self->stamp(time());
    }
    return {'error' => 'token'} unless ($self->claimToken($row->{'uid'}, $hash, \%set));

    $self->endSessions($row->{'uid'}, $USER->getSid());
    $THROTTLE->reset('accounts:login', $self->pairKey($row->{'email'}));

    $LOG->info("Accounts: heslo uctu uid:$row->{'uid'} nastaveno odkazem z e-mailu");
    return {'ok' => 1, 'email' => $row->{'email'}};
}

=head2 B<[Public] changePassword($stare,$nove)>

    Zmeni heslo prihlaseneho uctu. Vraci { ok => 1 } nebo { error => $duvod }: 'login' (nikdo neni
    prihlasen), 'password' (nove heslo neprojde is_password), 'invalid' (stare heslo nesouhlasi),
    'locked' (prilis mnoho spatnych starych hesel, retry_after => sekundy), 'error'. Uspech zrusi
    platny odkaz z e-mailu, ukonci ostatni session uctu a vymeni id teto session.

=cut

sub changePassword {
    my ($self, $old, $password) = @_;

    my $account = $self->current();
    return {'error' => 'login'} unless ($account);
    return {'error' => 'password'} unless (defined($password) and !ref($password) and defined($VALIDATE->is_password($password)));

    $old = '' unless (defined($old) and !ref($old));

    my $uid   = $account->{'uid'};
    my %limit = ('limit' => $self->conf('login_limit'), 'window' => $self->conf('login_window'));
    my $state = $THROTTLE->peek('accounts:password', "uid=$uid", %limit);
    return {'error' => 'locked', 'retry_after' => $state->{'retry_after'}} unless ($state->{'allowed'});

    my $row = $self->row('uid', $uid);
    unless ($USER->verifyPassword($old, ($row ? $row->{'password_hash'} : undef)) and $row) {
        $THROTTLE->hit('accounts:password', "uid=$uid", %limit);
        return {'error' => 'invalid'};
    }

    my $new = $USER->hashPassword($password);
    return {'error' => 'error'} unless (defined($new));
    return {'error' => 'error'} unless ($self->save($uid, {'password_hash' => $new, 'token_hash' => undef, 'token_type' => undef, 'token_expire' => undef}));

    $THROTTLE->reset('accounts:password', "uid=$uid");

    $self->endSessions($uid, $USER->getSid());
    $SESSION->regenerate();
    $self->{'request'}->{'sid'} = $USER->getSid() if ($self->{'request'});

    $LOG->info("Accounts: heslo uctu uid:$uid zmeneno");
    return {'ok' => 1};
}

=head2 B<[Public] create(email => $email, password => $heslo, name => $jmeno, groups => [...], lang => $jazyk, invite => 1, active => 1, verified => 1)>

    Zalozi ucet z kodu webu (administrace, prikazova radka) - plati i s vypnutou registraci a bez
    limitu. Vraci { ok => 1, uid => $uid } nebo { error => 'email' | 'password' | 'name' | 'groups' |
    'exists' | 'error' }.

      password   nepovinne; bez hesla se ucet neprihlasi, dokud si ho majitel nenastavi odkazem
      groups     pole nebo seznam oddeleny carkou (pismena, cislice, podtrzitko)
      invite     1 = poslat na adresu pozvanku s odkazem na nastaveni hesla (plati
                 accounts.verify_hours hodin); pouziti odkazu potvrdi e-mail
      active     0 = ucet zalozit vypnuty
      verified   e-mail povazovat za potvrzeny; vychozi 1 u uctu s heslem bez pozvanky, jinak 0

=cut

sub create {
    my ($self, %opt) = @_;

    my $email = $self->normEmail($opt{'email'});
    return {'error' => 'email'} unless (length($email));

    my $hash = undef;
    if (defined($opt{'password'}) and !ref($opt{'password'}) and length($opt{'password'})) {
        return {'error' => 'password'} unless (defined($VALIDATE->is_password($opt{'password'})));
        $hash = $USER->hashPassword($opt{'password'});
        return {'error' => 'error'} unless (defined($hash));
    }

    my $name = $self->cleanName($opt{'name'});
    return {'error' => 'name'} unless (defined($name));

    my $groups = $self->groupList($opt{'groups'});
    return {'error' => 'groups'} unless (defined($groups));

    return {'error' => 'exists'} if ($self->row('email', $email));

    my $invite   = ($opt{'invite'} ? 1 : 0);
    my $verified = (exists($opt{'verified'}) ? ($opt{'verified'} ? 1 : 0) : ((defined($hash) and !$invite) ? 1 : 0));
    my $lang     = $self->mailLang(defined($opt{'lang'}) ? $opt{'lang'} : $USER->getValue('language', undef, undef));

    my %row = ('email' => $email, 'password_hash' => $hash, 'name' => $name, 'groups' => $groups, 'lang' => $lang);
    $row{'email_verified'} = $self->stamp(time()) if ($verified);
    $row{'active'}         = 0 if (exists($opt{'active'}) and !$opt{'active'});

    my $uid = $self->insert(\%row);
    return {'error' => ($self->row('email', $email) ? 'exists' : 'error')} unless ($uid);

    $LOG->info("Accounts: zalozen ucet uid:$uid");

    if ($invite) {
        my $hours = $self->conf('verify_hours');
        my $token = $self->issueToken($uid, 'reset', $hours * 3600);
        $self->sendMail('invite', {%row, 'uid' => $uid}, 'token' => $token, 'hours' => $hours) if (defined($token));
    }

    return {'ok' => 1, 'uid' => $uid};
}

=head2 B<[Public] claimEmail(email => $email, name => $jmeno)>

    Najde nebo zalozi ucet navstevnika, ktery prokazal, ze mu $email patri. Neprihlasuje. Vraci
    { ok => 1, uid => $uid } nebo { error => $duvod }:

      email         neplatna adresa
      registration  ucet neexistuje a registrace je vypnuta
      inactive      ucet je vypnuty
      protected     ucet ma skupinu (spravce) - samotny e-mail k nemu nestaci
      error         chyba uloziste

    Ucet, jehoz e-mail dosud nikdo nepotvrdil, mohl zalozit nekdo cizi: prijde o heslo, odkaz
    z e-mailu, propojene sluzby i prihlasene session a jmeno prevezme z $jmeno.

=cut

sub claimEmail {
    my ($self, %opt) = @_;

    my $email = $self->normEmail($opt{'email'});
    return {'error' => 'email'} unless (length($email));

    my $row = $self->row('email', $email);
    unless ($row) {
        return {'error' => 'registration'} unless ($self->conf('registration'));

        my $new = $self->create('email' => $email, 'name' => $opt{'name'}, 'verified' => 1);
        return $new if ($new->{'ok'});

        # soubezna registrace stejne adresy
        $row = $self->row('email', $email);
        return {'error' => 'error'} unless ($row);
    }

    return {'error' => 'inactive'}  unless ($row->{'active'});
    return {'error' => 'protected'} if ($self->filled($row->{'groups'}));
    return {'ok' => 1, 'uid' => $row->{'uid'}} if ($self->filled($row->{'email_verified'}));

    my $name = $self->cleanName($opt{'name'});
    return {'error' => 'error'} unless ($self->dropLinks($row->{'uid'}));

    my $count = $self->updateWhere(
        'email_verified = ?, name = ?, password_hash = NULL, token_hash = NULL, token_type = NULL, token_expire = NULL',
        'uid = ? AND email_verified IS NULL',
        [$self->stamp(time()), ($self->filled($name) ? $name : undef), $row->{'uid'}],
    );
    return {'error' => 'error'} unless ($count == 1);

    $self->endSessions($row->{'uid'}, undef);
    $LOG->info("Accounts: nepotvrzeny ucet uid:$row->{'uid'} prevzal majitel e-mailu");
    return {'ok' => 1, 'uid' => $row->{'uid'}};
}

=head2 B<[Public] fillName($uid,$jmeno)>

    Doplni jmeno uctu, ktery zadne nema; vyplnene jmeno nemeni. Vraci 1, kdyz ho ulozil, jinak 0.

=cut

sub fillName {
    my ($self, $uid, $value) = @_;

    my $name = $self->cleanName($value);
    return 0 unless ($self->filled($name));

    my $row = $self->row('uid', $uid);
    return 0 if (!$row or $self->filled($row->{'name'}));
    return ($self->updateWhere('name = ?', 'uid = ?', [$name, $uid]) ? 1 : 0);
}

=head2 B<[Private] dropLinks($uid)>

    Zrusi propojeni uctu s prihlasovacimi sluzbami. Vraci 1 (i bez sluzby Identity), pri chybe 0.

=cut

sub dropLinks {
    my ($self, $uid) = @_;
    return 1 unless ($self->{'identity'});
    return ($self->{'identity'}->removeAll($uid) ? 1 : 0);
}

=head2 B<[Private] fail($duvod,$retry_after)>

    Ulozi duvod neuspesneho prihlaseni (lastError, retryAfter) a vrati undef.

=cut

sub fail {
    my ($self, $code, $retry) = @_;
    $self->{'error'}       = $code;
    $self->{'retry_after'} = ($retry || 0);
    return undef;
}

=head2 B<[Private] filled($hodnota)>

    Vraci 1, kdyz je hodnota sloupce vyplnena (ne NULL ani prazdny retezec), jinak 0.

=cut

sub filled {
    my ($self, $value) = @_;
    return ((defined($value) and !ref($value) and length($value)) ? 1 : 0);
}

=head2 B<[Private] normEmail($email)>

    Vrati adresu bez okrajovych mezer malymi pismeny; neplatnou adresu jako prazdny retezec.

=cut

sub normEmail {
    my ($self, $email) = @_;

    return '' unless (defined($email) and !ref($email));
    $email =~ s/\A\s+//;
    $email =~ s/\s+\z//;
    $email = lc($email);

    return (defined($VALIDATE->is_email($email)) ? $email : '');
}

=head2 B<[Private] cleanName($jmeno)>

    Vrati jmeno bez okrajovych mezer ('' pro nezadane); undef, kdyz ma vic nez 120 znaku nebo
    obsahuje ridici znak.

=cut

sub cleanName {
    my ($self, $name) = @_;

    return '' unless (defined($name));
    return undef if (ref($name));
    $name =~ s/\A\s+//;
    $name =~ s/\s+\z//;
    return undef if ($name =~ /[\x00-\x1f\x7f]/);

    # delka ve znacich: hodnota z requestu je retezec bajtu UTF-8
    my $chars = $name;
    utf8::decode($chars) unless (utf8::is_utf8($chars));
    return undef if (length($chars) > 120);

    return $name;
}

=head2 B<[Private] groupList($skupiny)>

    Prevede skupiny (pole nebo seznam oddeleny carkou) na seznam oddeleny carkou bez opakovani;
    undef pri neplatnem nazvu skupiny nebo seznamu delsim nez 255 znaku.

=cut

sub groupList {
    my ($self, $groups) = @_;

    my @names = ((ref($groups) eq 'ARRAY') ? @{$groups} : split(/,/, ((defined($groups) and !ref($groups)) ? $groups : '')));
    return undef if (ref($groups) and ref($groups) ne 'ARRAY');

    my (@list, %seen);
    foreach my $name (@names) {
        return undef unless (defined($name) and !ref($name));
        $name =~ s/\A\s+//;
        $name =~ s/\s+\z//;
        next unless (length($name));
        return undef unless ($name =~ /\A[A-Za-z0-9_]{1,64}\z/);
        push(@list, $name) unless ($seen{$name}++);
    }

    my $text = join(',', @list);
    return ((length($text) <= 255) ? $text : undef);
}

=head2 B<[Private] pairKey($email)>

    Klic pocitadla neuspesnych prihlaseni: adresa klienta + zadany e-mail (bez okrajovych mezer,
    malymi pismeny - i kdyz adresou neni).

=cut

sub pairKey {
    my ($self, $email) = @_;

    $email = '' unless (defined($email) and !ref($email));
    $email =~ s/\A\s+//;
    $email =~ s/\s+\z//;

    return join("\x1f", $THROTTLE->key('ip'), 'email=' . lc($email));
}

=head2 B<[Private] mailState($email,$druh)>

    Zapocita e-mail pro adresu $email (accounts.reset_limit za accounts.reset_window s) a vrati
    vysledek $THROTTLE->hit. $druh 'reset' = odkaz na nove heslo, 'notice' = e-mail vyvolany
    registraci adresy, ktera uz ucet ma. Kazdy druh ma vlastni pocitadlo - registrace cizi adresy
    zadosti o heslo nevycerpa. Okno pocitadla odkazu na heslo neni delsi nez platnost odkazu:
    kdyz je dalsi zadost odmitnuta, posledni rozeslany odkaz jeste plati.

=cut

sub mailState {
    my ($self, $email, $kind) = @_;

    my $reset  = ((defined($kind) and $kind eq 'reset') ? 1 : 0);
    my $window = $self->conf('reset_window');
    my $valid  = $self->conf('reset_minutes') * 60;
    $window = $valid if ($reset and $valid < $window);

    return $THROTTLE->hit(($reset ? 'accounts:mail' : 'accounts:notice'), "email=$email", 'limit' => $self->conf('reset_limit'), 'window' => $window);
}

=head2 B<[Private] mailAllowed($email)>

    Zapocita e-mail vyvolany registraci adresy $email, ktera uz ucet ma, a vrati 1, kdyz je jeste
    v limitu, jinak 0.

=cut

sub mailAllowed {
    my ($self, $email) = @_;
    return ($self->mailState($email, 'notice')->{'allowed'} ? 1 : 0);
}

=head2 B<[Private] stamp($epocha)>

    Prevede cas (sekundy od 1. 1. 1970) na zapis do databaze v UTC: YYYY-MM-DD HH:MM:SS.

=cut

sub stamp {
    my ($self, $epoch) = @_;
    my @t = gmtime($epoch);
    return sprintf('%04d-%02d-%02d %02d:%02d:%02d', $t[5] + 1900, $t[4] + 1, $t[3], $t[2], $t[1], $t[0]);
}

=head2 B<[Private] epoch($zapis)>

    Prevede zapis casu z databaze (UTC, YYYY-MM-DD HH:MM:SS) na sekundy od 1. 1. 1970; undef pro
    prazdnou nebo neplatnou hodnotu.

=cut

sub epoch {
    my ($self, $stamp) = @_;

    return undef unless (defined($stamp) and !ref($stamp) and $stamp =~ /\A(\d{4})-(\d\d)-(\d\d)[ T](\d\d):(\d\d):(\d\d)/);
    my @part = ($6, $5, $4, $3, $2 - 1, $1);

    return eval { local $SIG{__DIE__} = 'DEFAULT'; timegm(@part) };
}

=head2 B<[Private] row($sloupec,$hodnota)>

    Nacte radek tabulky account podle sloupce uid, email nebo token_hash. Vraci hash vsech sloupcu,
    nebo undef (radek neni, chyba uloziste).

=cut

sub row {
    my ($self, $column, $value) = @_;

    return undef unless ($IS_LOOKUP{$column} and defined($value) and !ref($value) and length($value));

    my $A = $ENTITIES->createEntityObject('Account', {'where' => "$column = ?", 'conds' => [$value]});
    return undef unless ($A and $A->hasPrimaryValue());

    return $A->getMirroredData();
}

=head2 B<[Private] insert($sloupce)>

    Zalozi radek tabulky account ze sloupcu s definovanou hodnotou a potvrdi ho. Vraci uid,
    pri chybe (i duplicitni adrese) undef.

=cut

sub insert {
    my ($self, $columns) = @_;

    my $A = $ENTITIES->createEntityObject('Account', {});
    return undef unless ($A);

    foreach my $column (sort keys %{$columns}) {
        next unless (defined($columns->{$column}));
        $A->$column($columns->{$column});
    }

    my $uid = $A->flush;
    $A->logit;

    if ($A->error() or !$uid) {
        $A->rollback;
        return undef;
    }
    $A->commit;

    return $uid;
}

=head2 B<[Private] save($uid,$sloupce)>

    Zapise sloupce uctu $uid (undef = NULL) a zmenu potvrdi. Vraci 1, pri chybe nebo neznamem
    uctu 0.

=cut

sub save {
    my ($self, $uid, $columns) = @_;

    my $A = $ENTITIES->createEntityObject('Account', {'where' => "uid = ?", 'conds' => [$uid]});
    return 0 unless ($A and $A->hasPrimaryValue());

    foreach my $column (sort keys %{$columns}) {
        $A->$column($columns->{$column});
    }

    $A->flush;
    $A->logit;

    if ($A->error()) {
        $A->rollback;
        return 0;
    }
    $A->commit;

    return 1;
}

=head2 B<[Private] account($radek)>

    Z radku tabulky account sestavi hash uctu pro volajiciho (bez hashe hesla a otisku odkazu).

=cut

sub account {
    my ($self, $row) = @_;

    my @groups = grep { length($_) } split(/\s*,\s*/, (defined($row->{'groups'}) ? $row->{'groups'} : ''));

    return {
        'uid'            => $row->{'uid'},
        'email'          => $row->{'email'},
        'name'           => (defined($row->{'name'}) ? $row->{'name'} : ''),
        'groups'         => \@groups,
        'lang'           => $row->{'lang'},
        'active'         => ($row->{'active'} ? 1 : 0),
        'email_verified' => ($self->filled($row->{'email_verified'}) ? $row->{'email_verified'} : undef),
        'last_login'     => ($self->filled($row->{'last_login'}) ? $row->{'last_login'} : undef),
        'has_password'   => $self->filled($row->{'password_hash'}),
    };
}

=head2 B<[Private] remember($ucet)>

    Nastavi $USER uid a skupiny uctu (bez skupiny guest) a ulozi ucet pro dalsi volani current()
    v tomto requestu.

=cut

sub remember {
    my ($self, $account) = @_;

    $self->forget();

    my $implicit = $self->conf('group');
    my @groups   = ((length($implicit) ? ($implicit) : ()), @{$account->{'groups'}});

    $USER->setUid($account->{'uid'});
    $USER->deleteGroup('guest');
    $USER->addGroup($_) foreach (@groups);

    $self->{'request'} = {'sid' => $USER->getSid(), 'uid' => $account->{'uid'}, 'account' => $account, 'groups' => \@groups};
}

=head2 B<[Private] forget()>

    Odebere $USER uid a skupiny, ktere mu sluzba v tomto requestu pridala, a vrati skupinu guest.

=cut

sub forget {
    my $self = shift;

    my $seen = delete $self->{'request'};
    return unless ($seen);

    $USER->deleteGroup($_) foreach (@{$seen->{'groups'}});
    $USER->setUid(undef);
    $USER->addGroup('guest');
}

=head2 B<[Private] issueToken($uid,$typ,$sekund)>

    Vyda uctu novy odkaz typu 'verify' nebo 'reset' s platnosti $sekund: do tabulky zapise otisk
    SHA-256, typ a konec platnosti (predchozi odkaz uctu tim zanika). Vraci token (64 hex znaku),
    pri chybe undef.

=cut

sub issueToken {
    my ($self, $uid, $type, $ttl) = @_;

    my $token = $USER->genToken(32);
    my $saved = $self->save($uid, {'token_hash' => sha256_hex($token), 'token_type' => $type, 'token_expire' => $self->stamp(time() + $ttl)});

    return ($saved ? $token : undef);
}

=head2 B<[Private] tokenRow($token,$typ)>

    Najde ucet podle odkazu: token musi mit 64 hex znaku, jeho otisk se hleda v tabulce, typ musi
    souhlasit, platnost nesmi byt prekrocena a ucet musi byt aktivni. Vraci (radek, otisk),
    jinak prazdny seznam.

=cut

sub tokenRow {
    my ($self, $token, $type) = @_;

    return () unless (defined($token) and !ref($token) and $token =~ /\A[0-9a-f]{64}\z/);
    return () unless (defined($type) and ($type eq 'verify' or $type eq 'reset'));

    my $hash = sha256_hex($token);
    my $row  = $self->row('token_hash', $hash);

    return () unless ($row and $row->{'active'});
    return () unless ($VALIDATE->secure_compare($row->{'token_hash'}, $hash));
    return () unless (defined($row->{'token_type'}) and $row->{'token_type'} eq $type);

    my $expire = $self->epoch($row->{'token_expire'});
    return () unless (defined($expire) and $expire > time());

    return ($row, $hash);
}

=head2 B<[Private] claimToken($uid,$otisk,$sloupce)>

    Spotrebuje odkaz uctu jednim prikazem UPDATE s podminkou na otisk: smaze otisk, typ a platnost
    a zaroven zapise $sloupce (email_verified, password_hash). Ze soubeznych pouziti tehoz odkazu
    tak uspeje prave jedno. Vraci 1, kdyz prikaz zmenil jeden radek, jinak 0.

=cut

sub claimToken {
    my ($self, $uid, $hash, $columns) = @_;

    my (@set, @bind);
    foreach my $column (sort keys %{$columns || {}}) {
        die "Accounts: claimToken nezna sloupec '$column'\n" unless ($column eq 'email_verified' or $column eq 'password_hash');
        push(@set,  ", $column = ?");
        push(@bind, $columns->{$column});
    }

    my $count = $self->updateWhere('token_hash = NULL, token_type = NULL, token_expire = NULL' . join('', @set), 'uid = ? AND token_hash = ?', [@bind, $uid, $hash]);

    return (($count == 1) ? 1 : 0);
}

=head2 B<[Private] updateWhere($zapis,$podminka,$hodnoty)>

    Jeden prikaz UPDATE tabulky account: "SET $zapis, updated = CURRENT_TIMESTAMP WHERE
    $podminka" s hodnotami $hodnoty, hned potvrzeny. Zmena vazana na stav radku (otisk odkazu,
    puvodni hash) je tak nedelitelna. Vraci pocet zmenenych radku, pri chybe 0.

=cut

sub updateWhere {
    my ($self, $set, $where, $bind) = @_;

    my $A = $ENTITIES->createEntityObject('Account', {});
    return 0 unless ($A);

    my $table = $A->getTableName();
    my $count = $A->update("$table SET $set, updated = CURRENT_TIMESTAMP WHERE $where", $bind);

    if ($A->error()) {
        $A->rollback;
        return 0;
    }
    $A->commit;

    return ((defined($count) and $count =~ /\A[0-9]+\z/) ? $count : 0);
}

=head2 B<[Private] endSessions($uid,$ponechat)>

    Smaze radky tabulky session prihlasene na ucet $uid krome session s id $ponechat (undef =
    vsechny). Vraci 1, pri chybe nebo bez sloupce uid 0.

=cut

sub endSessions {
    my ($self, $uid, $keep) = @_;

    my $S = $ENTITIES->createEntityObject('Session', {});
    return 0 unless ($S and $S->existsPublicMethodName('uid'));

    my $table = $S->getTableName();
    if (defined($keep) and !ref($keep) and length($keep)) {
        $S->delete("FROM $table WHERE uid = ? AND sid <> ?", [$uid, $keep]);
    } else {
        $S->delete("FROM $table WHERE uid = ?", [$uid]);
    }

    if ($S->error()) {
        $S->rollback;
        return 0;
    }
    $S->commit;

    return 1;
}

=head2 B<[Private] mailLang($jazyk)>

    Vraci $jazyk, kdyz je v conf http.languages, jinak vychozi jazyk webu.

=cut

sub mailLang {
    my ($self, $lang) = @_;
    return $lang if (defined($lang) and !ref($lang) and defined($VALIDATE->is_language($lang)));
    return @{$CONF->getValue('http', 'languages', ['CZE'])}[0];
}

=head2 B<[Private] texts($jazyk)>

    Vraci hash textu sluzby (rb.accounts.*) v jazyce $jazyk: Services/Accounts/rb.tmpl a pres nej
    rb_<JAZYK>.tmpl, pokud existuje. Soubory se hledaji nejdrive ve webu, pak v enginu.

=cut

sub texts {
    my ($self, $lang) = @_;

    my $dir   = $CONF->getValue('pwe', 'services_dir', 'Services/') . 'Accounts/';
    my @files = ($dir . 'rb.tmpl');
    my $file  = $dir . 'rb_' . $lang . '.tmpl';
    push(@files, $file) if (defined($CONF->resolveFile($file)));

    my %rb;
    $WEB->genTmpl(\'[% FOREACH file IN files; PROCESS $file FILTER null; END %]', 'rb' => \%rb, 'files' => \@files);

    return ((ref($rb{'accounts'}) eq 'HASH') ? $rb{'accounts'} : {});
}

=head2 B<[Private] fill($text,%hodnoty)>

    Nahradi v textu mista %{nazev} hodnotami; nezname misto necha, jak je.

=cut

sub fill {
    my ($self, $text, %vars) = @_;

    return '' unless (defined($text) and !ref($text));
    $text =~ s/%\{([A-Za-z0-9_]+)\}/((defined($vars{$1}) and !ref($vars{$1})) ? $vars{$1} : "%{$1}")/ge;

    return $text;
}

=head2 B<[Private] mailUrl(%parametry)>

    Absolutni adresa stranky pro e-mail. S http.base_url se schematem ji dava $WEB->absUrl; kdyz
    http.base_url schema nema, slozi se z http.base_scheme a http.base_url - hlavicka Host
    requestu se nepouzije nikdy. Bez http.base_url vraci undef.

=cut

sub mailUrl {
    my ($self, %args) = @_;

    my $base = $CONF->getValue('http', 'base_url', undef);
    return undef unless (defined($base) and !ref($base) and length($base));
    return $WEB->absUrl(%args) if ($base =~ m{\Ahttps?://[A-Za-z0-9._\[\]:-]+}i);
    return undef unless ($base =~ /\A[A-Za-z0-9._\[\]:-]+\z/);

    my $scheme = lc($CONF->getValue('http', 'base_scheme', 'https'));
    $scheme = 'https' unless ($scheme =~ /\Ahttps?\z/);

    # s hezkymi adresami (http.routes) vraci url() adresu od korene serveru, uz s cestou webu
    my $url = $WEB->url(%args);
    return "$scheme://$base$url" if ($url =~ m{\A/});

    my $path = $CONF->getValue('http', 'http_host_path', '/');
    $path = "/$path" unless ($path =~ m{\A/});
    $path .= '/' unless ($path =~ m{/\z});

    return "$scheme://$base$path$url";
}

=head2 B<[Private] mailFrom()>

    Vraci odesilatele e-mailu: conf accounts.email_from, jinak email.from, web.email_from,
    web.company_email, web.email_admin.

=cut

sub mailFrom {
    my $self = shift;

    my $from = $self->conf('email_from');
    return $from if (length($from));

    foreach my $where (['email', 'from'], ['web', 'email_from'], ['web', 'company_email'], ['web', 'email_admin']) {
        my $value = $CONF->getValue($where->[0], $where->[1], undef);
        return $value if (defined($value) and !ref($value) and length($value));
    }

    return 'root@localhost';
}

=head2 B<[Private] sendMail($druh,$radek,%hodnoty)>

    Zaradi do fronty e-mail uctu v jeho jazyce. $druh: 'verify' (potvrzeni registrace), 'reset'
    (obnova hesla), 'invite' (pozvanka), 'exists' (registrace na adresu s uctem). %hodnoty:
    token (odkaz), minutes, hours. Telo je prosty text v UTF-8 (quoted-printable) slozeny z textu
    rb.accounts.mail_*. Misto %{name} je jmeno uctu, bez jmena jeho adresa; v e-mailu 'verify' vzdy
    adresa - jmeno z registrace zadal navstevnik, ktery adresu jeste nepotvrdil, a do zpravy pro
    jejiho majitele nepatri. Vraci 1, pri chybe (zapise ji do logu) 0.

=cut

sub sendMail {
    my ($self, $kind, $row, %vars) = @_;

    my $form = $MAIL_FORM{$kind};
    die "Accounts: neznamy druh e-mailu '$kind'\n" unless ($form);

    my $page = $self->conf('page');
    my $link = (defined($vars{'token'}) ? $self->mailUrl('page' => $page, 'func' => 'default', 'form' => $form, 'token' => $vars{'token'}) : $self->mailUrl('page' => $page, 'func' => 'default', 'form' => $form));
    unless (defined($link)) {
        $LOG->error("Accounts: e-mail '$kind' nejde poslat - conf http.base_url neni nastaveno (odkaz se nesklada z hlavicky Host)");
        return 0;
    }

    my $text = $self->texts($self->mailLang($row->{'lang'}));
    my %fill = (
        'web'     => $CONF->getValue('http', 'name', ''),
        'email'   => $row->{'email'},
        'name'    => (($kind ne 'verify' and $self->filled($row->{'name'})) ? $row->{'name'} : $row->{'email'}),
        'minutes' => (defined($vars{'minutes'}) ? $vars{'minutes'} : $self->conf('reset_minutes')),
        'hours'   => (defined($vars{'hours'})   ? $vars{'hours'}   : $self->conf('verify_hours')),
    );

    my @parts = (
        $self->fill($text->{'mail_hello'},         %fill),
        $self->fill($text->{"mail_${kind}_intro"}, %fill),
        $link,
        $self->fill($text->{"mail_${kind}_note"},  %fill),
        $self->fill($text->{'mail_signature'},     %fill),
    );
    my $body = join("\n\n", grep { length($_) } @parts) . "\n";

    my $queued = $EMAIL->addEmailToQueue(
        'to'      => $row->{'email'},
        'from'    => $self->mailFrom(),
        'subject' => $self->fill($text->{"mail_${kind}_subject"}, %fill),
        'text'    => "Content-Type: text/plain; charset=UTF-8\nContent-Transfer-Encoding: quoted-printable\n\n" . encode_qp($body, "\n"),
    );

    unless ($queued) {
        $LOG->error("Accounts: e-mail '$kind' pro ucet uid:$row->{'uid'} se nepodarilo zaradit do fronty");
        return 0;
    }

    return 1;
}

1;
