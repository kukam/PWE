package Services::Session::Session;

=head1 NAME

Services::Session::Session - DB session uzivatele (tabulka session): nacteni v newSession, ulozeni ve flush

=cut

use strict;
our ($AUTOLOAD);

my($CONF,$LOG,$VALIDATE,$DBI,$ENTITIES,$USER,$WEB);

=head2 B<[Public] new($conf,$log,$validate,$dbi,$entities,$user,$web)>

    Sluzba DB session (tabulka session pres entitu Session). Drzi data session aktualniho
    requestu v $self->{'session'}; na konci requestu je flush() zapise do DB. Vyzaduje databazi -
    pro weby bez DB se nepouziva (opts se ukladaji do souboru pres Libs::User).

=cut

sub new {
    my ($class,$conf,$log,$validate,$dbi,$entities,$user,$web) = @_;

    $DBI  = $dbi;
    $LOG  = $log;
    $WEB  = $web;
    $CONF = $conf;
    $USER = $user;
    $VALIDATE = $validate;
    $ENTITIES = $entities;
    
    my $self = {
        'session' => {
            # Via Entities::Session
        },
        'new_count' => 0,    # pocet novych session zalozenych timto procesem (cleanupExpired)
        # dalsi klice jen behem requestu: dao (entita session), loaded (otisk hodnot z DB pro flush),
        # row_sid (sid, pod kterym uz v tomto requestu radek existuje)
    };
        
    bless $self,$class;
    return $self;
}

=head2 B<[Public] newSession()>

    Nacte (nebo zalozi) session podle sid z cookie; expirovanou session smaze a zalozi novou.
    Ve striktnim rezimu (conf pwe.session_strict = 1) se session pro sid z cookie, ktere v tabulce
    radek nema (server ho nevydal, nebo uz expirovalo), zalozi pod novym sid ($USER->regenerateSid)
    - bez dotazu navic, radek se hleda tak jako tak.
    Pro sid vygenerovane az v tomto requestu ($USER->isNewSid) radek nehleda (existovat nemuze)
    a rovnou zaklada novy. Pri zalozeni nove session prilezitostne uklidi expirovane radky cele
    tabulky (cleanupExpired) a nastavi ji vychozi jazyk webu (http.languages[0]), ne vychozi hodnotu
    sloupce. Pouzivane session posouva expiraci: kdyz zbyva min nez polovina doby platnosti
    (http.cookie_expire_guest dni), nastavi ji znovu na celou dobu - stejne jako se pri kazde
    odpovedi obnovuje platnost cookie.
    Aktualizuje IP a User-Agent (ocistene a zkracene na delku sloupce - cleanUserAgent, cleanIP),
    nastavi jazyk uzivatele z DB ($USER->setLanguage) a vrati hash dat session.
    Vola Services::UserAccount::newRequest.
    Pri behu bez ukladane session ($USER->isSessionless, uloha z prikazove radky) do databaze
    nesaha: vrati data session, ktera plati jen do konce requestu.

=cut

sub newSession {
    my $self = shift;

    my $sid    = $USER->getSid;
    my $ip     = $self->cleanIP($USER->getIP);
    my $who    = $self->cleanUserAgent($USER->getValue("env", "HTTP_USER_AGENT", "UNKNOWN"));
    my $life   = ((3600 * 24) * $CONF->getValue("http", "cookie_expire_guest", 100));
    my $expire = (time() + $life);
    my $tries  = 0;

    if ($USER->isSessionless()) {
        $self->{'session'}   = {'sid' => $sid, 'ipaddres' => $ip, 'useragent' => $who, 'expire' => $expire};
        $self->{'ephemeral'} = 1;
        return $self->{'session'};
    }

    while (1) {

        # sid vygenerovane v tomto requestu radek mit nemuze - SELECT podle sid by byl zbytecny
        # (ledaze ho pod timto sid uz zalozilo drivejsi volani v tomtez requestu)
        my $norow   = (($USER->isNewSid() and !(defined($self->{'row_sid'}) and $self->{'row_sid'} eq $sid)) ? 1 : 0);
        my $SESSION = $ENTITIES->createEntityObject('Session', ($norow ? {} : {'where' => "sid = ?", 'conds' => [$sid]}));

        if (!$SESSION->expire()) {
            # pwe.session_strict: sid z cookie bez radku session server nevydal (nebo uz expirovalo
            # a radek je pryc) - session se zalozi pod novym sid
            $sid = $USER->regenerateSid() if (!$norow and !$USER->isNewSid() and $USER->strictSession());

            # NEW SESSION (nejdrive prilezitostny uklid expirovanych radku, drive je nikdo nemazal)
            $self->cleanupExpired($SESSION);
            $SESSION->sid($sid);
            $SESSION->expire($expire);
            # jazyk nove session je vychozi jazyk webu, ne vychozi hodnota sloupce (DEFAULT 'CZE')
            my $lang = $USER->getValue("language", undef, undef);
            $SESSION->lang($lang) if (defined($lang) and length($lang) and exists($SESSION->getMirroredData()->{'lang'}));
        } elsif ($SESSION->expire() < time()) {
            # OLD SESSION
            $SESSION->DELETE_ROW;
            $SESSION->logit;
            my $failed = ($SESSION->error() ? 1 : 0);
            if ($failed) {
                $SESSION->rollback;
            } else {
                $SESSION->commit;
            }
            # Kdyz expirovany radek nejde smazat (databaze jen pro cteni, chybi pravo DELETE) nebo je
            # tu i po smazani, pod timto sid session nezalozime - smycka by se tocila donekonecna.
            # Pokracujeme pod novym sid.
            $sid = $USER->regenerateSid() if ($failed or ++$tries > 1);
            next;
        } elsif (($SESSION->expire() - time()) < ($life / 2)) {
            # pouzivana session: posun expirace (nejvys jeden UPDATE za polovinu doby platnosti)
            $SESSION->expire($expire);
        }

        $SESSION->ipaddres($ip);
        $SESSION->useragent($who);
        $SESSION->flush;
        $SESSION->logit;

        if ($SESSION->error()) {
            $SESSION->rollback;
        } else {
            # SET VALUE FROM DB
            $self->{'session'} = $SESSION->getMirroredData();
            $SESSION->commit;
            $self->{'row_sid'} = $sid;
        }

        # entitu si nechame do konce requestu - flush() ji pouzije misto noveho SELECTu
        $self->{'dao'} = $SESSION;

        last;
    }

    # otisk hodnot z DB: flush() zapisuje jen to, co se proti nemu zmenilo
    $self->{'loaded'} = {((ref($self->{'session'}) eq 'HASH') ? %{$self->{'session'}} : ())};

    # SET NEW VALUE FROM BROWSER
    $self->setValue('ipaddres',$ip);
    $self->setValue('useragent',$who);

    # SET LANG TO USER OBJECT
    my $lang = $self->getValue('lang');
    $USER->setLanguage($lang) if (defined($lang));

    # zprava (messenger) nactena z DB ceka z drivejsiho requestu (viz Libs::User::isStaleMessenger)
    my $messenger = $self->{'loaded'}->{'messenger'};
    $USER->markMessenger('old') if (defined($messenger) and length($messenger));

    return $self->{'session'};
}

=head2 B<[Private] cleanUserAgent($useragent)>

    Upravi hlavicku User-Agent pro ulozeni do sloupce session.useragent: znaky mimo tisknutelne
    ASCII nahradi otaznikem, zkrati ji na 255 znaku (delsi hodnotu DAO odmitne a session by nesla
    zalozit) a retezce, ktere DAO chape jako SQL (NULL, NOW(), CURRENT_TIMESTAMP), da do zavorek.

=cut

sub cleanUserAgent {
    my ($self, $who) = @_;
    $who = "UNKNOWN" unless (defined($who) and !ref($who) and length($who));
    $who =~ s/[^\x20-\x7e]/?/g;
    $who = substr($who, 0, 255) if (length($who) > 255);
    $who = "($who)" if ($who =~ /\A(?:NULL|NOW\(\)|CURRENT_TIMESTAMP(?:\(\))?)\z/i);
    return $who;
}

=head2 B<[Private] cleanIP($ip)>

    Vrati adresu klienta pro sloupec session.ipaddres: jen hodnotu slozenou ze znaku IPv4/IPv6
    adresy (nejvys 64 znaku), jinak "0.0.0.0".

=cut

sub cleanIP {
    my ($self, $ip) = @_;
    return "0.0.0.0" unless (defined($ip) and !ref($ip) and $ip =~ /\A[0-9A-Fa-f:.]{1,64}\z/);
    return $ip;
}

=head2 B<[Public] getValue($key,$defvalue)>

    Vrati hodnotu atributu $key z dat session aktualniho requestu (sid, ipaddres, useragent,
    lang, messenger, expire, ...). Pokud atribut neexistuje, vrati $defvalue.

=cut

sub getValue {
    my ($self,$key,$def) = @_;
    return $def unless(exists($self->{'session'}->{$key}));
    return $self->{'session'}->{$key};
}

=head2 B<[Public] setValue($key,$value)>

    Nastavi hodnotu atributu $key v datech session. Do databaze (tabulka session) se hodnoty
    zapisou az na konci requestu v metode flush(); $key proto musi byt sloupec teto tabulky
    (jiny klic skonci pri flushi chybou v logu).

    Zapis zpravy (klic 'messenger' s neprazdnou hodnotou) se ohlasi Libs::User
    (markMessenger('new')), aby chybova stranka poznala zpravu vzniklou v tomto requestu od
    zpravy, ktera v session zustala z drivejsiho (tu ohlasi newSession jako 'old').

=cut

sub setValue {
    my ($self,$key,$value) = @_;
    $self->{'session'}->{$key} = $value;
    $USER->markMessenger('new') if ($key eq 'messenger' and defined($value) and length($value));
}

=head2 B<[Public] existKey($key)>

    Vrati 1, pokud atribut $key v datech session existuje (i s hodnotou undef), jinak undef.

=cut

sub existKey {
    my ($self,$key) = @_;
    return undef unless(exists($self->{'session'}->{$key}));
    return 1;
}

=head2 B<[Public] existKeyValue($key)>

    Vrati 1, pokud atribut $key v datech session existuje a zaroven ma definovanou hodnotu
    (neni undef), jinak undef.

=cut

sub existKeyValue {
    my ($self,$key) = @_;
    return undef unless($self->existKey($key));
    return undef unless(defined($self->{'session'}->{$key}));
    return 1;
}

=head2 B<[Public] flush()>

    Konec requestu (vola Libs::Services): zapise zmenene hodnoty session do DB. Pouzije entitu
    nactenou v newSession (zadny dalsi SELECT) a do entity posle jen hodnoty, ktere se lisi od
    stavu nacteneho z DB (i kdyz je nekdo zmenil primo v hashi vracenem z newSession); UPDATE
    a commit se provede jen tehdy, kdyz se nejaka hodnota zmenila. Bez newSession a bez dat nedela
    nic. Data session v objektu vymaze. Session, ktera se neuklada ($USER->isSessionless),
    jen zahodi.

=cut

sub flush {
    my $self = shift;

    my $SESSION = delete $self->{'dao'};
    my $loaded  = delete $self->{'loaded'};
    delete $self->{'row_sid'};

    if (delete $self->{'ephemeral'}) {
        delete $self->{'session'};
        return;
    }

    # Zprava, ktera ceka jen v pameti requestu ($WEB->addMessage) a nezobrazila se (presmerovani),
    # se pripoji ke zprave session, aby ji ukazal dalsi request.
    if ($USER->existMessenger()) {
        my $pending = $USER->getMessenger();
        if (defined($pending) and !ref($pending) and length($pending)) {
            my $stored = $self->getValue('messenger');
            $self->{'session'}->{'messenger'} = ((defined($stored) and !ref($stored)) ? $stored : '') . $pending;
        }
    }

    # bez newSession a bez dat neni co ukladat
    unless ($SESSION or (ref($self->{'session'}) eq 'HASH' and %{$self->{'session'}})) {
        delete $self->{'session'};
        return;
    }

    # bez newSession (nebo po jejim padu) si entitu nacteme ted
    my $fresh = 0;
    unless ($SESSION) {
        my $sid = $USER->getSid();
        $SESSION = $ENTITIES->createEntityObject('Session', {'where' => "sid = ?", 'conds' => [$sid]});
        $fresh  = 1;
        $loaded = undef;
    }

    # Save to db: jen hodnoty zmenene proti stavu nactenemu v newSession (zadne zbytecne volani
    # validujicich setteru entity); bez otisku vsechny (DAO si pamatuje jen skutecne zmenene sloupce)
    foreach my $key (keys %{$self->{'session'}}) {
        my $value = $self->getValue($key);
        if (ref($loaded) eq 'HASH' and exists($loaded->{$key})) {
            my $old = $loaded->{$key};
            next if (!defined($old) and !defined($value));
            next if (defined($old) and defined($value) and !ref($old) and !ref($value) and $old eq $value);
        }
        $SESSION->$key($value);
    }

    if (@{$SESSION->getChangeList()}) {
        $SESSION->logit;
        $SESSION->flush;
        if ($SESSION->error()) {
            $SESSION->rollback;
        } else {
            $SESSION->commit;
        }
    } elsif ($fresh) {
        # SELECT bez commitu by na Postgres s vypnutym autocommitem nechal otevrenou transakci
        $SESSION->commit;
    }

    # CLEAR OBJ.DATA
    delete $self->{'session'};
}

=head2 B<[Public] regenerate()>

    Vymeni session id (ochrana proti session fixation - volat po uspesnem prihlaseni): smaze
    stary radek tabulky session (DELETE_ROW + commit), necha Libs::User vygenerovat nove sid
    (regenerateSid) a zalozi pod nim novy radek se stejnymi daty aktualni session - vcetne
    vlastnich sloupcu webu (admin, uid, ...); sloupce created/updated doplni entita sama
    a expirace se nastavi znovu na celou dobu platnosti (http.cookie_expire_guest dni).
    Novou entitu drzi do konce requestu, takze dalsi setValue() ulozi flush() UPDATEm jako
    obvykle. Novou cookie posle automaticky printHttpHeader() (cookie_id bere z $USER->getSid
    pri kazdem volani). Bez predchoziho newSession() v tomto requestu ho zavola sama. S novym sid
    plati i novy CSRF token ($USER->csrfToken). Vraci nove sid.
    U session, ktera se neuklada ($USER->isSessionless), jen vymeni sid v datech requestu.

        sub login {
            ...
            $SESSION->regenerate();                 # nove sid - podstrcena cookie uz neplati
            $SESSION->setValue('admin', 't');
        }

=cut

sub regenerate {
    my $self = shift;

    if ($USER->isSessionless()) {
        $self->newSession() unless ($self->{'ephemeral'});
        my $sid = $USER->regenerateSid();
        $self->{'session'}->{'sid'} = $sid;
        return $sid;
    }

    # bez newSession v tomto requestu si session nejdrive nacteme (nebo zalozime)
    $self->newSession() unless ($self->{'dao'});

    my $oldsid = $USER->getSid();
    my $OLD    = delete $self->{'dao'};

    # smazat stary radek (existuje-li; po neuspesnem INSERTu v newSession uz entita data nema)
    if ($OLD and $OLD->expire()) {
        $OLD->DELETE_ROW;
        $OLD->logit;
        if ($OLD->error()) {
            $OLD->rollback;
        } else {
            $OLD->commit;
        }
    }

    # nove sid (do cookie se dostane pri printHttpHeader)
    my $sid = $USER->regenerateSid();

    # novy radek se stejnymi daty; created/updated nastavuje entita pri flush, expirace bezi znovu
    $self->{'session'} = {} unless (ref($self->{'session'}) eq 'HASH');
    my $data = $self->{'session'};
    $data->{'expire'} = (time() + ((3600 * 24) * $CONF->getValue("http", "cookie_expire_guest", 100)));
    my $NEW = $ENTITIES->createEntityObject('Session', {});
    foreach my $key (sort keys %{$data}) {
        next if ($key eq 'sid' or $key eq 'created' or $key eq 'updated');
        next unless (defined($data->{$key}));
        $NEW->$key($data->{$key});
    }
    $NEW->sid($sid);
    $NEW->flush;
    $NEW->logit;
    if ($NEW->error()) {
        $NEW->rollback;
    } else {
        $NEW->commit;
        $self->{'row_sid'} = $sid;
    }

    $self->{'session'}->{'sid'} = $sid;
    $self->{'dao'}    = $NEW;
    $self->{'loaded'} = {%{$self->{'session'}}};

    $LOG->info("Session regenerated: " . $USER->maskSid("$oldsid -> $sid"));
    return $sid;
}

=head2 B<[Public] regenerateSid()>

    Totez co regenerate(). Stranka, ktera ma jako $USER injektovanou sluzbu uctu (ta neznama volani
    predava sem), tak muze volat $USER->regenerateSid() stejne jako web bez databaze - bez teto
    metody by se zmenilo jen sid v Libs::User a radek session by zustal pod starym sid.

=cut

sub regenerateSid {
    my $self = shift;
    return $self->regenerate();
}

=head2 B<[Public] destroySession()>

    Zrusi session (odhlaseni): smaze radek tabulky session aktualniho sid (DELETE_ROW + commit),
    necha Libs::User zrusit jeho stav a vydat nove sid ($USER->destroySession) a pod nim zalozi
    novou prazdnou session (newSession), takze hodnoty nastavene po volani (napr. zprava "byl jste
    odhlasen") uz patri nove session. Stare sid i jeho CSRF token prestavaji platit hned.
    Bez predchoziho newSession() v tomto requestu ho zavola sama. Vraci nove sid.

        sub logout {
            $SESSION->destroySession();
            ...
        }

=cut

sub destroySession {
    my $self = shift;

    # bez newSession v tomto requestu si session nejdrive nacteme (at je co smazat)
    $self->newSession() unless ($self->{'dao'});

    my $oldsid = $USER->getSid();
    my $OLD    = delete $self->{'dao'};

    if ($OLD and $OLD->expire()) {
        $OLD->DELETE_ROW;
        $OLD->logit;
        if ($OLD->error()) {
            $OLD->rollback;
        } else {
            $OLD->commit;
        }
    }

    delete $self->{'session'};
    delete $self->{'loaded'};

    # nove sid a prazdny stav uzivatele, pod nim nova prazdna session
    my $sid = $USER->destroySession();
    $self->newSession();

    $LOG->info("Session destroyed: " . $USER->maskSid("$oldsid -> $sid"));
    return $sid;
}

=head2 B<[Private] cleanupExpired($SESSION)>

    Prilezitostny uklid tabulky session: pri prvni nove session zalozene timto procesem a pak
    pri kazde http.session_cleanup_every-te (vychozi 20.; 0 = vypnuto) smaze vsechny radky
    s expire < ted a potvrdi commit (pocitadlo new_count je v objektu sluzby). Bez toho by radky
    navstevniku bez cookie (roboti, curl z cronu) zustavaly v tabulce navzdy - newSession maze
    expirovanou session jen tehdy, kdyz se stejne sid znovu ohlasi. Pouziva spojeni a nazev
    tabulky predane (zatim prazdne) entity $SESSION. Vraci 1, kdyz uklid probehl, jinak 0.

=cut

sub cleanupExpired {
    my ($self, $SESSION) = @_;

    my $every = $CONF->getValue('http', 'session_cleanup_every', 20);
    return 0 unless ($every and $every > 0);

    my $count = $self->{'new_count'}++;
    return 0 if ($count % $every);

    my $table = $SESSION->getTableName();
    my $now   = time();

    $SESSION->delete("FROM $table WHERE expire < ?", [$now]);
    if ($SESSION->error()) {
        $SESSION->rollback;
        return 0;
    }
    $SESSION->commit;

    $LOG->debug("Session cleanup: expired rows of $table deleted (expire < $now), new sessions in this process: " . ($count + 1));
    return 1;
}

=head2 B<[Private] AUTOLOAD(...)>

    Nezname metody deleguje na $USER (Libs::User), takze sluzba muze slouzit jako jeho nahrada.

=cut

sub AUTOLOAD {
    my $self = shift;
    my $name = $AUTOLOAD;
    $name =~ s/.*://;
    return if ($name =~ /^DESTROY$/);
    return $USER->$name(@_);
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
    
    $CONF       = new Libs::Config;
    $LOG        = new Libs::Log;
    $VALIDATE   = new Libs::Validate;
    $DBI        = new Libs::MyDBI;
    $ENTITIES   = new Libs::Entities;
    $USER       = new Libs::User;
    $WEB        = new Libs::Web;
}

1;