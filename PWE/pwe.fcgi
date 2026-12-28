#!/usr/bin/env perl

use strict;
use warnings;

=head1 NAME

pwe.fcgi - vstupni bod enginu PWE (FastCGI server)

=head1 POPIS

    Engine ma dva koreny: pwe.home (web, adresar s conf/web.conf; z PWE_CONF_pwe_home) a pwe.core
    (engine, adresar tohoto skriptu; PWE_CONF_pwe_core). Moduly, sablony, resource bundly i statika
    se hledaji nejdrive ve webu, pak v enginu; bez PWE_CONF_pwe_home jsou oba koreny stejne
    (puvodni rezim webu slozeneho symlinky).

    Adresar enginu se v repozitari jmenuje PWE/ (v kontejnerech kukam/pwe-* je to /PWE/PWE, skript
    tedy /PWE/PWE/pwe.fcgi); "core" v nazvu klice pwe.core znamena koren enginu, ne nazev adresare.

    Postavi singletony enginu v poradi Config -> Log -> Validate -> MyDBI -> User -> Web
    -> Entities -> Services -> Sites -> Pages a pak v nekonecne smycce CGI::Fast obsluhuje
    requesty (handle_request): precte page/func a session cookie, zavola $USER->newRequest,
    $SITES/$SERVICES->newRequest, zkopiruje CGI parametry do $USER a zavola
    $PAGES->callPageFunc. Ciselny vysledek 400-599 presmeruje na errorPage. Na konci flush
    vsech vrstev a $DBI->endRequest() (finish_request).

    Spusteni z prikazove radky (bez FastCGI socketu) funguje jako jednorazove CGI:
      SCRIPT_FILENAME=/pwe.fcgi REQUEST_METHOD=GET QUERY_STRING='page=default&func=default' perl pwe.fcgi
    Bez SCRIPT_FILENAME se vola pozadovana stranka (page/func), bez REMOTE_ADDR plati 127.0.0.1.

=head1 REQUEST

    Vyjimka v kterekoli fazi requestu (session, sluzby, prava, validace, vzhled, stranka,
    chybova stranka) proces neukonci: zaloguje se, klient dostane 500 a engine obsluhuje dal.
    Kdyz akce spadne (nebo vrati chybovy kod) az po odeslani hlavicek odpovedi pres
    $WEB->printHttpHeader, chybova stranka se za rozepsanou odpoved nepripojuje - odpoved skonci
    tam, kde je, a chyba je v logu (viz render_error).

    Id requestu: hlavicka X-Request-Id (jen znaky A-Z a-z 0-9 . _ -, nejvys 64), jinak
    nahodnych 12 hex znaku; je v kazdem radku logu requestu ($LOG->setRequestId).

    Metody HTTP: engine prijima metody z conf http.allowed_methods (vychozi GET HEAD POST PUT
    PATCH DELETE OPTIONS), jinou odmitne 405 s hlavickou Allow driv, nez zalozi session.
      HEAD     zpracuje se jako GET (jen akce dostupne pres GET), odpoved je bez tela
      OPTIONS  204 s hlavickou Allow, stranka se nevola a session se nezaklada; akci, ktera
               OPTIONS uvadi v atributu method, se request preda (CORS preflight)
    Akce omezena atributem method vraci pro jinou metodu 405 + Allow.

    Health endpoint: request na cestu z conf pwe.health_path (vychozi /healthz; prazdna hodnota
    = vypnuto) dostane "200 ok", kdyz projde ping vsech databazovych spojeni nebo web databazi
    nema, jinak 503. Bez cookie, session, sluzeb a stranek; do logu jen na urovni debug.

    Konfigurace (vse volitelne, vychozi hodnota zachovava drivejsi chovani):
      pwe.utf8_check          1 = parametr requestu, ktery neni platne UTF-8, znamena 400 (vychozi 0)
      pwe.static_deny_status  kod pro soubor mimo pwe.assets_* a cestu s ".." (vychozi 401;
                              404 = odpoved se nelisi od neexistujiciho souboru)
      pwe.static_session      0 = staticky soubor a 404 mimo stranky bez session, sluzeb a vzhledu
                              (newRequest/flush); jen kdyz systemPage::file nema omezeni skupin (vychozi 1).
                              Odpoved takoveho requestu (ani chybova stranka 404/401) neposila session
                              cookie ($WEB->setSessionCookie(0)).
      http.csrf_check         viz Libs::Pages (token csrf_token)

    Parametr requestu "opt" uz ukladani session neridi (jen conf pwe.enable_opt).

=head1 PRIKAZOVA RADKA

    Uloha cronu nebo jednorazova udrzba se spousti bez webserveru:

      perl /PWE/PWE/pwe.fcgi --cli page=cron func=minute limit=50

    Kazdy argument za --cli je jeden parametr requestu "nazev=hodnota" (hodnota se bere doslova,
    engine ji zakoduje sam). Engine obslouzi jeden request metodou GET (FCGI_SOCKET_PATH ani
    SCRIPT_FILENAME z prostredi nepouzije), na standardni vystup vypise jen TELO odpovedi a skonci
    s navratovym kodem podle stavu odpovedi:

      0   odpoved 2xx nebo 3xx
      4   odpoved 4xx (stranka nebo akce neexistuje, chybny parametr)
      5   odpoved 5xx (akce spadla, vyprsel limit doby, web je v udrzbe)

    Pri kodu 4 a 5 jde stav odpovedi na chybovy vystup a chybova stranka v HTML se nevypisuje.
    Start, ktery selze (konfigurace, databaze), konci jinym nenulovym kodem.

    Prikazova radka = jednorazovy request (bez socketu FastCGI), jehoz prostredi nema zadnou
    z promennych GATEWAY_INTERFACE, SERVER_SOFTWARE, SERVER_PROTOCOL, SERVER_PORT a REMOTE_PORT.
    Webserver, ktery engine spousti jako CGI, je nastavuje (nginx: include fastcgi_params) -
    argument --cli se pak ignoruje. Jen z prikazove radky jde volat akce s atributem stranky
    $self->{'cli'}->{<akce>} = 1; pres webserver odpovi 404 (Libs::Pages).

=head1 UDRZBA

    Rezim udrzby: kazdy request na stranku konci kodem 503 s hlavickou Retry-After a sablonou
    templates/Maintenance.html (akce s atributem json dostane JSON), bez session, sluzeb
    a databaze. Staticke soubory se vydavaji dal (bez session) a health endpoint odpovida 200.

      pwe.maintenance        1 = udrzba (plati po restartu; PWE_CONF_pwe_maintenance=1)
      pwe.maintenance_file   soubor priznaku, vychozi "ramdisk/maintenance" (od adresare webu,
                             nebo absolutni cesta); engine se na nej pta pri kazdem requestu,
                             restart neni potreba. Obsah souboru je volitelne pocet sekund pro
                             Retry-After. Prazdna hodnota soubor vypina.
      pwe.maintenance_retry  sekundy pro Retry-After (vychozi 300)
      pwe.maintenance_allow  adresy a site (IPv4 i IPv6, "10.0.0.0/8"), ktere web vidi normalne

=head1 LIMIT DOBY AKCE

    conf pwe.request_timeout (sekundy, 0 = bez limitu) a atribut stranky
    $self->{'timeout'}->{<akce>} omezuji dobu behu akce stranky (od kontroly prav po konec
    akce). Po vyprseni engine akci ukonci vyjimkou "Request timeout: ..." (signal ALRM), stranka
    se zpracuje jako spadla (log, report, nova instance) a klient dostane 503.

    Vyjimka prijde az mezi dvema operacemi perlu: cekani v knihovne psane v C (dotaz do databaze)
    neprerusi - skonci az s nim; dlouhe dotazy omez v databazi (max_statement_time,
    statement_timeout). Kod stranky, ktery vyjimku spolkne (eval kolem cele smycky), dostane
    dalsi kazde 2 sekundy, dokud akce neskonci. Akce, ktera sama vola alarm(), limit enginu zrusi.

=head1 UPLOAD

    Telo requestu cte modul CGI.pm (4.x) pri vzniku objektu CGI (CGI::Fast->new); kazdy nahrany
    soubor (multipart/form-data) uklada do docasneho souboru tridy File::Temp (prava 0600,
    nahodny nazev, smaze se se zanikem objektu CGI na konci requestu).

      pwe.cgi_disableupload  1 = nahrane soubory se zahazuji, docasne soubory nevznikaji
      pwe.cgi_maxfilesize    nejvetsi telo requestu v bajtech (vychozi 5 MB), vetsi = 413
      pwe.cgi_tmpdirectory   adresar docasnych souboru webu, relativne k pwe.home (weby
                             z generatoru: "ramdisk/"). Docasne soubory uploadu jdou do jeho
                             podadresare cgitemp/ (napr. <web>/ramdisk/cgitemp/), ktery engine
                             zalozi pri prvnim uploadu s pravy 0700. Bez klice (nebo s prazdnou
                             hodnotou) rozhoduje system: promenna prostredi TMPDIR, jinak /tmp.
      pwe.cgi_maxopentries   NEMA UCINEK: byval to pocet pokusu o zalozeni docasneho souboru
                             ve starem CGI.pm (CGITempFile); File::Temp si pokusy ridi sam.

    Jak to funguje: CGI.pm od verze 4 adresar nenastavuje ($CGITempFile::TMPDIRECTORY uz
    neexistuje) a File::Temp se ridi promennou TMPDIR. Engine ji proto pro requesty s telem
    multipart/* nastavi jen na dobu cteni requestu (upload_tmpdir): u FastCGI az po prijeti
    requestu (knihovna FastCGI pri nem cele prostredi nahradi prostredim requestu, hodnota
    nastavena pri startu by se ztratila), u jednorazoveho CGI pred nim. Kod stranek tak TMPDIR
    zmenenou nevidi. Adresar nesmi lezet v ceste, kterou web serviruje (pwe.assets_dir,
    pwe.assets_browse_dir, pwe.upload_dir), ani obsahovat ".." - takovou hodnotu engine odmitne
    (chyba v logu pri startu) a docasne soubory necha na systemu. Kdyz adresar nejde zalozit
    nebo neni zapisovatelny, plati totez (chyba v logu, upload funguje dal pres /tmp).

=head1 SOCKET

    FCGI_SOCKET_PATH urcuje, kde engine posloucha (socket otevira az po startu vsech singletonu,
    tedy az po pripojeni k databazi a migracich). Tvar hodnoty rozlisuje knihovna FastCGI:
    kdyz za PRVNI dvojteckou nasleduje nenulove cislo portu, jde o adresu TCP, jinak o cestu
    k unix socketu.

      :7779                 TCP port 7779 na vsech rozhranich
      127.0.0.1:7779        TCP port 7779 jen na danem rozhrani (cislo IPv4 nebo jmeno s jedinou
                            adresou); "*:7779" je totez co ":7779"
      /run/pwe/web.sock     unix socket (stary soubor na teze ceste se pred otevrenim smaze)

    Bez FCGI_SOCKET_PATH engine obslouzi jeden request z prostredi (CGI) a skonci; spusti-li ho
    webserver nebo spravce procesu FastCGI s naslouchajicim socketem na deskriptoru 0, obsluhuje
    requesty z nej.

    FCGI_SOCKET_PERM: prava unix socketu zapsana OSMICKOVE (0660, 660, 0777), vychozi 0770.
    Pripojit se k socketu smi ten, kdo do nej smi zapisovat - s 0770 tedy vlastnik a skupina
    procesu enginu. U adresy TCP se promenna nepouziva. Jina hodnota nez 3-4 osmickove cislice
    ukonci start chybou.

    FCGI_LISTEN_QUEUE: delka fronty cekajicich spojeni (vychozi 100).

=head1 UKONCENI

    Signal TERM ukonci engine poradane a s navratovym kodem 0:

      - necinny proces (ceka na request) skonci hned: odpoji databaze a skonci;
      - behem requestu: request dobehne s funkcni databazi a klient dostane celou odpoved, teprve
        pak se odpoji databaze a proces skonci. Plati to i pro signal, ktery prijde ve chvili,
        kdy engine cte telo requestu (POST) nebo odesila odpoved: po dobu requestu maji handlery
        TERM a USR1 priznak SA_RESTART (signal_restart), prerusene cteni a zapis se zopakuji.
        Naslouchajici socket se zavre hned po signalu (jakmile dobehne prave provadena operace
        perlu), takze dalsi spojeni uz engine neprijme (webserver dostane "connection refused"
        a muze request poslat jinemu procesu);
      - behem startu: handler nastavi priznak a zavola Libs::MyDBI::requestStop(). Start se bud
        prerusi na bezpecnem miste (mezi pokusy o pripojeni k databazi, mezi kroky migrace -
        Libs::MyDBI pak skonci vyjimkou "Startup interrupted by termination request"), nebo
        dobehne; v obou pripadech proces skonci, aniz otevre socket a prijme request;
      - dalsi TERM behem dobihani requestu nic nemeni.

    Do logu (uroven info) se pri tom zapise "PWE server ukoncen signalem TERM", pri ukonceni
    behem startu "Start PWE serveru prerusen signalem TERM".

    Signal USR1 ma stejny ucinek jako TERM (je to ukoncovaci signal knihovny FastCGI, posila ho
    mod_fastcgi); v hlaskach je pak USR1. Signal INT handler nema (Ctrl-C proces ukonci hned;
    pod debuggerem ho pouziva debug.cgi).

    Jak engine ceka na request (se socketem z FCGI_SOCKET_PATH, na Linuxu): naslouchajici socket
    je neblokujici, takze knihovna FastCGI v accept() nikdy nezustane viset - kdyz zadne spojeni
    neceka, vrati se a engine ceka sam (select, nejdele 1 s, pak znovu zkontroluje priznak
    ukonceni). Samotne preruseni accept() signalem nestaci: signal, ktery prijde tesne pred
    vstupem do accept() (typicky hned po odeslani odpovedi), cekani neprerusi, a knihovna se
    po prazdnem spojeni (TCP sonda) nebo po preruseni cteni vraci do accept() sama, aniz by
    handler dostal slovo. Na jinych systemech (prijate spojeni tam neblokujici rezim dedi)
    zustava socket blokujici a cekani ukoncuje jen preruseni accept() signalem. Socket zdedeny
    po webserveru (bez FCGI_SOCKET_PATH, deskriptor 0 pod spravcem procesu FastCGI) engine
    prebira stejnou cestou jako vlastni (use_socket), plati pro nej tedy totez.

    Omezeni dana knihovnou FastCGI: signal, ktery prijde ve chvili, kdy knihovna cte hlavicku
    prave prijateho requestu nebo ceka na dalsi request na spojeni drzenem webserverem
    (fastcgi_keep_conn on), cteni prerusi a spojeni zavre - engine skonci, tento request ale
    neobslouzi. Systemova volani, ktera signal prerusi vzdy (sleep, select), se v rozpracovanem
    requestu vrati driv.

    Knihovna FastCGI cteni a zapis prerusene signalem neopakuje - proud requestu zavre (stranka
    by dostala zkracene telo POST, klient jen cast odpovedi). Pred signaly TERM a USR1 request
    chrani priznak SA_RESTART jejich handleru; jiny signal s handlerem (handler webu, INT pod
    debuggerem) takovy request dal poskodi.

    Chyba cekani na request (jina nez "zadne spojeni neceka") ukonci engine s navratovym kodem
    1 a hlaskou "PWE server konci: cekani na request FastCGI selhalo (...)" v logu.

=cut

# use Cwd qw( abs_path realpath cwd );
use File::Basename qw( dirname basename );
use File::Spec;
use Cwd ();

my $dirname = ((dirname($0) =~ /^\//) ? dirname($0)."/" : ((dirname($0) =~ /^\./) ? dirname($0)."/" : "./".dirname($0)."/" ));
my $basename = basename($0);

# Absolutni cesta skriptu (webserver ji muze posilat v SCRIPT_FILENAME); zjistuje se pred pripadnym chdir.
my %SCRIPT_ABS = map { $_ => 1 } grep { defined($_) and length($_) } ( File::Spec->rel2abs($0), Cwd::abs_path($0) );

use lib dirname($0);

# Signal TERM/USR1, ktery prijde jeste pri kompilaci (nez se nize nastavi handler terminate). Handler se
# musi nastavit PRED nactenim FCGI: knihovna FastCGI si pri nacteni na SIGTERM a SIGUSR1 s vychozi akci
# povesi vlastni handler, ktery signal jen tise zapamatuje (engine by dostartoval a pak skoncil chybou).
my $EARLY_STOP;
BEGIN { $SIG{TERM} = sub { $EARLY_STOP ||= 'TERM' }; $SIG{USR1} = sub { $EARLY_STOP ||= 'USR1' }; }

# Spusteni s --cli (viz POD, oddil PRIKAZOVA RADKA): parametry requestu jsou argumenty za nim.
# Pod webserverem (CGI) se argument ignoruje - muze pochazet z query stringu bez rovnitka.
my $CLI_ARGS;    # argumenty za --cli; undef = engine tak spusten nebyl
BEGIN {
    if ( @ARGV and $ARGV[0] eq '--cli' and !grep { defined( $ENV{$_} ) } qw(GATEWAY_INTERFACE SERVER_SOFTWARE SERVER_PROTOCOL SERVER_PORT REMOTE_PORT) ) {
        shift(@ARGV);
        $CLI_ARGS = [@ARGV];
        @ARGV     = ();

        my @pair;
        foreach my $arg ( @{$CLI_ARGS} ) {
            my ( $name, $value ) = split( /=/, $arg, 2 );
            $value = '' unless ( defined($value) );
            s/([^A-Za-z0-9_.~\-])/sprintf('%%%02X', ord($1))/ge foreach ( $name, $value );
            push( @pair, "$name=$value" );
        }
        delete @ENV{qw(FCGI_SOCKET_PATH SCRIPT_FILENAME REQUEST_URI HTTP_COOKIE CONTENT_LENGTH CONTENT_TYPE)};
        $ENV{'QUERY_STRING'}   = join( '&', @pair );
        $ENV{'REQUEST_METHOD'} = 'GET';
    }
}
use CGI::Fast;
# Bez importu funkci CGI.pm (engine pracuje jen s objektem requestu): se seznamem importu by ho
# CGI::Fast pred kazdym requestem znovu rozepisoval.
use CGI ();
use FCGI;
use Libs::Config;
use Libs::MyDBI;
use Libs::Log;
use Libs::Validate;
use Libs::Entities;
use Libs::Web;
use Libs::User;
use Libs::Services;
use Libs::Sites;
use Libs::Pages;
use IO::Handle;
use Time::HiRes ();
use Socket ();
use Errno qw(EAGAIN EWOULDBLOCK EINTR);

use POSIX qw(setsid);

# require 'syscall.ph';

# Stav ukoncovani (viz POD, oddil UKONCENI). Handler signalu TERM jen nastavuje priznaky - request,
# ktery prave bezi, se nesmi prerusit ani prijit o databazi.
my $STOP     = 0;        # jmeno signalu (TERM, USR1), ktery prisel: engine skonci, jakmile dobehne rozpracovany request
my $STARTING = 1;        # 1 = engine jeste startuje (zadost o ukonceni se predava i Libs::MyDBI)
my $DBI;                 # databazova vrstva; pred jejim vznikem a po odpojeni nema end() co delat

# Naslouchajici socket z FCGI_SOCKET_PATH (viz POD, oddil SOCKET, a listen_socket).
my $LISTEN;              # cislo deskriptoru (undef = socket neni otevreny nebo uz je zavreny)
my $LISTEN_FH;           # tentyz deskriptor jako filehandle (jen v neblokujicim rezimu)
my $NONBLOCK = 0;        # 1 = socket je neblokujici a na spojeni ceka engine sam (wait_connection)
my $ACCEPT   = 0;        # vysledek posledniho Accept knihovny FastCGI: 0 = request, zaporny = -errno
my $IN_REQUEST = 0;      # 1 = request je prijaty a jeste nedokonceny: handlery TERM/USR1 maji SA_RESTART (signal_restart)

# Limit doby akce (viz POD, oddil LIMIT DOBY AKCE).
my $TIMER      = 0;      # limit prave bezici akce v sekundach (0 = zadny nebezi)
my $TIMED_OUT  = 0;      # 1 = akce tohoto requestu limit prekrocila
my $TIMER_INIT = 0;      # 1 = handler signalu ALRM uz je nastaveny

my $CLI_STATUS = 200;    # stav odpovedi requestu spusteneho s --cli (urcuje navratovy kod procesu)

# USR1 je ukoncovaci signal knihovny FastCGI (posila ho mod_fastcgi): jeji vlastni handler by jen
# trvale zakazal accept, coz smycka next_request nepozna - proto ma stejny handler jako TERM.
local $SIG{TERM} = \&terminate;
local $SIG{USR1} = \&terminate;
terminate($EARLY_STOP) if ($EARLY_STOP);

# Chybovy proud FastCGI se nepouziva (log enginu jde na STDERR procesu nebo do souboru), proto dostava
# vlastni handle misto STDERR.
my $FCGI_ERR = IO::Handle->new;
CGI::Fast->file_handles( { fcgi_error_file_handle => $FCGI_ERR } );

my $CONF = Libs::Config->new($dirname,$basename,'conf/web.conf','conf/database.conf');

# Web muze lezet mimo adresar enginu (pwe.home != pwe.core): jeho moduly musi byt v @INC pred enginem
# (i kdyz uz tam oba koreny jsou, napr. z PERL5LIB - zalezi na poradi).
foreach my $root ( reverse $CONF->getRoots() ) {
    ( my $inc = $root ) =~ s{/$}{};
    @INC = grep { $_ ne $inc } @INC;
    unshift( @INC, $inc );
}
my $LOG  = Libs::Log->new($CONF);
$LOG->info("Starting PWE server...");

if ( my $core_error = $CONF->checkCoreVersion() ) {
    $LOG->error($core_error);
    die "$core_error\n";
}

$LOG->warning("Konfigurace z prostredi: $_") foreach ( @{ $CONF->envNotes() } );
if ( my $conf_error = $CONF->checkRequired() ) {
    $LOG->error($conf_error);
    die "$conf_error\n";
}

$LOG->delay("create_object_validate");
my $VALIDATE = Libs::Validate->new( $CONF, $LOG );
$LOG->delay( "create_object_validate", "Created object VALIDATE" );

$LOG->delay("create_object_dbi");
# Pripojeni k databazi a migrace: po signalu TERM je Libs::MyDBI na bezpecnem miste prerusi vyjimkou.
$DBI = eval { Libs::MyDBI->new( $CONF, $LOG, $VALIDATE ) } or startup_failed( $@, $! + 0 );
$LOG->delay( "create_object_dbi", "Created object DBI" );

$LOG->delay("create_object_user");
my $USER = Libs::User->new( $CONF, $LOG, $VALIDATE, $DBI );
$LOG->delay( "create_object_user", "Created object USER" );

$LOG->delay("create_object_web");
my $WEB = Libs::Web->new( $CONF, $LOG, $VALIDATE, $DBI, $USER );
$LOG->delay( "create_object_web", "Created object WEB" );

$LOG->delay("create_object_entities");
my $ENTITIES = Libs::Entities->new( $CONF, $LOG, $VALIDATE, $DBI, $USER, $WEB );
$LOG->delay( "create_object_entities", "Created object ENTITIES" );

$LOG->delay("create_object_services");
my $SERVICES = Libs::Services->new( $CONF, $LOG, $VALIDATE, $DBI, $USER, $WEB, $ENTITIES );
$LOG->delay( "create_object_services", "Created object SERVICES" );

$LOG->delay("create_object_sites");
my $SITES = Libs::Sites->new( $CONF, $LOG, $VALIDATE, $DBI, $USER, $WEB, $ENTITIES, $SERVICES );
$LOG->delay( "create_object_sites", "Created object SITES" );

$LOG->delay("create_object_pages");
my $PAGES = Libs::Pages->new( $CONF, $LOG, $VALIDATE, $DBI, $USER, $WEB, $ENTITIES, $SERVICES, $SITES );
$LOG->delay( "create_object_pages", "Created object PAGES" );

# UPLOUD LIMIT : http://stackoverflow.com/questions/23288560/how-to-set-in-perl-and-fcgi-the-post-max-limit
# Pri prekoreceni limitu, dojde v apachi k "Broken pipe: AH02651"
no warnings 'once';
$CGI::DISABLE_UPLOADS = $CONF->getValue( "pwe", "cgi_disableupload", 0 );
$CGI::POST_MAX = $CONF->getValue( "pwe", "cgi_maxfilesize", ( 5 * 1_048_576 ) );
$CGI::LIST_CONTEXT_WARN = 0;
use warnings 'once';

# Docasne soubory uploadu (viz POD, oddil UPLOAD). Promenne $CGITempFile::TMPDIRECTORY a ::MAXTRIES, ktere se tu
# drive nastavovaly, CGI.pm od verze 4 necte - klic pwe.cgi_tmpdirectory nemel ucinek (soubory koncily v /tmp)
# a pwe.cgi_maxopentries ho nema ani ted.
my $UPLOAD_TMP    = upload_tmp_conf();    # adresar docasnych souboru uploadu, undef = nechat na systemu
my $UPLOAD_TMP_OK = 0;                    # 1 = adresar uz tento proces zalozil a zkontroloval
my $TMPDIR_SAVED;                         # [puvodni TMPDIR] po dobu, kdy je TMPDIR prepsana (upload_tmpdir)

# UNCOMENT FOR : stderr: CGI::param called in list context from package main line 89,
# this can lead to vulnerabilities. See the warning in "Fetching the value or values of a single named parameter"

#local $ENV{FCGI_SOCKET_PATH} = ":9999";
#local $ENV{FCGI_LISTEN_QUEUE} = 100;
#local $ENV{FCGI_DAEMONIZE} = 0;

# Konec startu. Signal TERM, ktery prisel behem nej a start neprerusil, ukonci engine jeste pred
# otevrenim socketu - zadny request se neprijme.
$STARTING = 0;
if ($STOP) {
    $LOG->info("Start PWE serveru prerusen signalem $STOP (start dobehl, socket se neotevira)");
    &end();
    exit(0);
}

if ( $ENV{FCGI_DAEMONIZE} ) { &daemonize; }

# Socket se otevira az tady (po startu a po odpojeni od terminalu). Bez FCGI_SOCKET_PATH engine prevezme
# socket zdedeny po webserveru (deskriptor 0 je naslouchajici socket = spravce procesu FastCGI), jinak si
# request zalozi CGI::Fast sam (jednorazove CGI).
if ( $ENV{FCGI_SOCKET_PATH} and !$STOP ) { listen_socket( $ENV{FCGI_SOCKET_PATH} ); }
elsif ( !$ENV{FCGI_SOCKET_PATH} and !$STOP and FCGI::Request()->IsFastCGI() ) { use_socket( 0, 'zdedeny socket (deskriptor 0)' ); }

=head2 B<[Private] daemonize()>

    Odpoji proces od terminalu (chdir /, fork, setsid). Masku prav procesu zachova a prida
    k ni 022: soubory, ktere engine zaklada (session, uploady, zkompilovane sablony, log),
    nikdy nejsou zapisovatelne pro skupinu a ostatni. Vola se jen kdyz je nastavena promenna
    prostredi FCGI_DAEMONIZE. V Dockeru/Kubernetes se nepouziva.

=cut

sub daemonize() {
    chdir '/'                 or die "Can't chdir to /: $!";
    defined( my $pid = fork ) or die "Can't fork: $!";
    exit if $pid;
    setsid or die "Can't start a new session: $!";
    umask( umask() | 022 );
}

# Jednorazove CGI: zadny socket FastCGI, engine obslouzi jeden request z prostredi procesu.
my $ONESHOT = defined($CGI::Fast::Ext_Request) ? 0 : 1;

# --cli plati jen pro jednorazovy request: server se zdedenym socketem FastCGI argument ignoruje.
$CLI_ARGS = undef unless ($ONESHOT);

# Prikazova radka = jednorazovy request bez promennych, ktere nastavuje webserver (akce s atributem cli).
$PAGES->setCli( ( $ONESHOT and !grep { defined( $ENV{$_} ) } qw(GATEWAY_INTERFACE SERVER_SOFTWARE SERVER_PROTOCOL SERVER_PORT REMOTE_PORT) ) ? 1 : 0 );

# Request z --cli nema prohlizec, ktery by na jeho session navazal: session se neuklada.
$USER->setSessionless( $CLI_ARGS ? 1 : 0 );

# Stav databazovych spojeni ze startu (migrace, autostart modulu) se do prvniho requestu neprenasi.
eval { $DBI->endRequest(); 1 } or $LOG->error("DBI endRequest pred prvnim requestem selhal: $@");

while ( my $CGI = next_request() ) {

    # Stav requestu pro finish_request (co se ma uklidit a co zapsat do logu).
    my $st = { 'page' => '-', 'func' => '-', 'script' => $basename, 'method' => '-', 'start' => Time::HiRes::time() };

    cli_filter_on($st) if ($CLI_ARGS);

    # Vyjimka v kterekoli fazi requestu proces neukonci: 500 + log, engine obsluhuje dal.
    unless ( eval { local $SIG{__DIE__} = 'DEFAULT'; handle_request( $CGI, $st ); 1 } ) {
        my $error = $@;
        request_timer(0);
        request_failed( $error, $st );
    }

    finish_request($st);
}

# Konec smycky: signal TERM, jednorazove CGI po svem jedinem requestu, nebo chyba cekani na request.
# Knihovna FastCGI dokoncuje request (posle zbytek odpovedi a zavre spojeni) az pri cekani na dalsi -
# po signalu TERM uz se neceka, proto se posledni request dokonci tady; klient tak dostane celou
# odpoved jeste pred odpojenim databaze. Bez rozpracovaneho requestu (i v rezimu CGI) Finish nic nedela.
$CGI::Fast::Ext_Request->Finish() if ( defined($CGI::Fast::Ext_Request) );

# Chyba cekani na request (ne signal TERM a ne konec rezimu CGI, kde $ACCEPT zustava 0): do logu
# a nenulovy navratovy kod, at je videt, ze engine neskoncil na pozadani.
my $accept_error = ( !$STOP and $ACCEPT < 0 ) ? do { local $! = -$ACCEPT; "$!" } : undef;

$LOG->info("PWE server ukoncen signalem $STOP") if ($STOP);
$LOG->error("PWE server konci: cekani na request FastCGI selhalo ($accept_error)") if ( defined($accept_error) );

&end();

exit(1) if ( defined($accept_error) );
exit( ( $CLI_STATUS >= 500 ) ? 5 : ( ( $CLI_STATUS >= 400 ) ? 4 : 0 ) ) if ($CLI_ARGS);

=head2 B<[Private] handle_request($CGI,$stav)>

    Obslouzi jeden request (viz POD, oddil REQUEST): id requestu, health endpoint, kontrola
    metody, OPTIONS, session a sluzby, parametry, routing podle SCRIPT_FILENAME (stranka,
    staticky soubor, vypis adresare) a chybova stranka pro vysledek 400-599. Do $stav zapisuje
    udaje pro finish_request. Vyjimku odchyti smycka requestu (request_failed).

=cut

sub handle_request {
    my ( $CGI, $st ) = @_;

    $LOG->delay("generate_page");

    # SET ENVS
    my $env = \%ENV;

    # jednorazove CGI spustene bez webserveru (cron, nastroje)
    $env->{'REMOTE_ADDR'} = '127.0.0.1'
      if ( $ONESHOT and !( defined( $env->{'REMOTE_ADDR'} ) and length( $env->{'REMOTE_ADDR'} ) ) );

    # ID REQUESTU
    my $rid = $env->{'HTTP_X_REQUEST_ID'};
    $rid = '' unless ( defined($rid) and !ref($rid) );
    $rid =~ s/[^A-Za-z0-9._\-]//g;
    $rid = substr( $rid, 0, 64 );
    $rid = ( eval { $USER->genToken(6) } || sprintf( "%08x%04x", time(), $$ & 0xffff ) ) unless ( length($rid) );
    $LOG->setRequestId($rid);
    $LOG->setIP( $env->{'REMOTE_ADDR'} ) if ( defined( $env->{'REMOTE_ADDR'} ) );
    $LOG->setUser(undef);

    my $method = uc( defined( $env->{'REQUEST_METHOD'} ) ? $env->{'REQUEST_METHOD'} : '' );
    $method = 'GET' unless ( length($method) );
    $st->{'method'} = $method;
    $st->{'script'} = $env->{'SCRIPT_FILENAME'} if ( defined( $env->{'SCRIPT_FILENAME'} ) and length( $env->{'SCRIPT_FILENAME'} ) );

    # HEAD: odpoved bez tela
    head_filter_on($st) if ( $method eq 'HEAD' );

    # HEALTH (pred session, bez cookie)
    if ( is_health_request($env) ) {
        $st->{'quiet'} = 1;
        health_response();
        return;
    }

    # NEZNAMA METODA
    unless ( $PAGES->isKnownMethod($method) ) {
        plain_response( 405, 'Method Not Allowed', "Method Not Allowed\n", 'Allow' => join( ', ', @{ $PAGES->getKnownMethods() } ) );
        $st->{'info'} = '405, Method not allowed';
        return;
    }

    # page a func: z parametru requestu; pri POST bez nich v tele jeste z query stringu (CGI.pm ho pri POST
    # v param() nema) - callbacky platebnich bran a webhooky tak mohou mit cil v URL a data v tele.
    my $page = $CGI->param('page');
    $page = $CGI->url_param('page') unless ( defined($page) and length($page) );
    $page = $CONF->getValue( "pwe", "default_page", 'default' ) unless ( defined($page) and length($page) );
    my $func = $CGI->param('func');
    $func = $CGI->url_param('func') unless ( defined($func) and length($func) );
    $func = $CONF->getValue( "pwe", "default_func", 'default' ) unless ( defined($func) and length($func) );
    ( $page, $func ) = ( "$page", "$func" );    # parametr poslany jako upload je objekt
    $st->{'page'} = $page;
    $st->{'func'} = $func;

    my $route = route( $env, $CGI );

    # HEZKA ADRESA (conf http.routes): cesta urci stranku, akci a parametry
    my $routed = ( $route eq 'notfound' or $route eq 'page' ) ? $WEB->matchRoute( route_path( $env, $route ) ) : undef;
    if ($routed) {
        ( $page, $func, $route ) = ( $routed->{'page'}, $routed->{'func'}, 'page' );
        ( $st->{'page'}, $st->{'func'} ) = ( $page, $func );
    }
    elsif ( $route eq 'page' and ( $method eq 'GET' or $method eq 'HEAD' ) and $CONF->getValue( "http", "routes_redirect", 0 ) ) {

        # adresa ?page=..&func=.., kterou pokryva hezka adresa: trvale presmerovani
        my $target = route_redirect($CGI);
        if ( defined($target) ) {
            plain_response( 301, 'Moved Permanently', undef, 'Location' => $target );
            $st->{'info'} = '301, Route redirect';
            return;
        }
    }

    # OPTIONS: odpovida engine, pokud si ji akce nevyzadala atributem method
    if ( $method eq 'OPTIONS' and !( $route eq 'page' and $PAGES->isMethodDeclared( $page, $func, 'OPTIONS' ) ) ) {
        my $allow = ( $route eq 'page' ) ? $PAGES->getAllowedMethods( $page, $func ) : [ 'GET', 'HEAD', 'OPTIONS' ];

        # predbezny dotaz CORS: hlavicky jen pro akci s atributem cors
        my $cors = ( $route eq 'page' ) ? $PAGES->corsHeaders( $page, $func, $env->{'HTTP_ORIGIN'}, 1 ) : undef;
        plain_response( 204, 'No Content', undef, 'Allow' => join( ', ', @{$allow} ), ( $cors ? %{$cors} : () ) );
        $st->{'info'} = '204, Options';
        return;
    }

    # UDRZBA: stranky 503 bez session, sluzeb a databaze; staticke soubory dal, ale bez session
    my $maintenance = maintenance_retry($env);
    if ( defined($maintenance) and ( $route eq 'page' or $route eq 'cgi_error' ) ) {
        maintenance_response( $CGI, $st, $page, $func, $env, $maintenance );
        return;
    }

    $DBI->testConnection() unless ( defined($maintenance) );

    # SET CHARSET
    $CGI->charset('UTF8');

    my $sid = $CGI->cookie( $CONF->getValue( "http", "cookie_name", "unknown_cookie_name" ) );

    # Staticky soubor a 404 mimo stranky lze obslouzit bez session, sluzeb a vzhledu (pwe.static_session = 0).
    my $light = defined($maintenance) ? 1 : static_is_light($route);
    my $opt = ( $light or $USER->isSessionless() ) ? 0 : $CONF->getValue( "pwe", "enable_opt", 0 );

    $st->{'user'} = 1;
    $USER->newRequest( $page, $func, $sid, $opt, $env, $CGI );

    # Request bez session: sid se nikam neuklada, cookie s nim by byla zbytecna (i na chybove strance).
    $WEB->setSessionCookie(0) if ( $light or $USER->isSessionless() );

    # jazyk podle hlavicky Accept-Language, dokud si ho navstevnik nezvolil sam
    if ( !$light and $CONF->getValue( "http", "detect_language", 0 ) and !$USER->isLanguageSet() ) {
        $USER->setDetectedLanguage( $WEB->detectLanguage() );
    }

    unless ($light) {
        $st->{'hooks'} = 1;
        $SITES->newRequest();
        $SERVICES->newRequest();
    }

    # PARAMETRY (pri pwe.utf8_check = 1 musi byt nazvy i hodnoty platne UTF-8)
    my $utf8_check = $CONF->getValue( "pwe", "utf8_check", 0 );
    my $bad_utf8;
    foreach my $p ( $CGI->param() ) {
        my @params;
        if ( exists(&CGI::multi_param) ) {
            @params = $CGI->multi_param($p);
        }
        else {
            @params = $CGI->param($p);
        }
        if ( $utf8_check and grep { !defined( $VALIDATE->is_utf8($_) ) } ( $p, @params ) ) {
            $bad_utf8 = $p;
            next;
        }
        $USER->setParameter( $p, \@params );
    }

    # casti hezke adresy jsou parametry requestu; maji prednost pred stejnojmennymi z query stringu
    if ($routed) {
        foreach my $name ( sort keys %{ $routed->{'params'} } ) {
            my $value = $routed->{'params'}->{$name};
            if ( $utf8_check and !defined( $VALIDATE->is_utf8($value) ) ) {
                $bad_utf8 = $name;
                next;
            }
            $USER->setParameter( $name, [$value] );
        }
        $USER->setParameter( 'page', [$page] );
        $USER->setParameter( 'func', [$func] );
    }

    my $deny = $CONF->getValue( "pwe", "static_deny_status", 401 );
    $deny = 401 unless ( defined($deny) and !ref($deny) and $deny =~ /\A[45][0-9][0-9]\z/ );

    my $result;

    if ( defined($bad_utf8) ) {
        $LOG->warning( "Request parameter is not valid UTF-8: " . $LOG->mask( undef, $bad_utf8 ) . " -> 400" );
        $result = 400;
    }
    elsif ( $route eq 'cgi_error' ) {
        my $error = $CGI->cgi_error();
        $st->{'info'} = $LOG->mask( undef, $error );
        $USER->setPage('errorPage');
        $USER->setFunc('cgi_error');
        $USER->setParameter( 'cgi_error', [$error] );
        $result = $PAGES->callPageFunc( 'errorPage', 'cgi_error', 1 );

        # chybova stranka chybu CGI nevykreslila: aspon stavovy kod z jejiho textu
        $result = ( ( $error =~ /\A([45][0-9][0-9])\b/ ) ? $1 : 400 ) if ( is_error_code($result) );
    }
    elsif ( $route eq 'page' ) {

        # CORS: akce s atributem cors dostane hlavicky do kazde odpovedi requestu (i chybove)
        if ( my $cors = $PAGES->corsHeaders( $page, $func, $env->{'HTTP_ORIGIN'}, 0 ) ) {
            $WEB->addResponseHeader( $_, $cors->{$_} ) foreach ( sort keys %{$cors} );
        }
        my $limit = $PAGES->getTimeout( $page, $func );
        request_timer($limit);
        $result = $PAGES->callPageFunc( $page, $func );
        request_timer(0);

        if ($TIMED_OUT) {
            $TIMED_OUT = 0;
            $LOG->error( "Request timeout: page:" . $LOG->mask( undef, $page ) . " func:" . $LOG->mask( undef, $func ) . " bezela dele nez $limit s (conf pwe.request_timeout, atribut stranky timeout)" );
            $result = 503 if ( is_error_code($result) or !response_started() );
        }
    }
    elsif ( $route eq 'file' or $route eq 'folder' ) {
        $USER->setPage('systemPage');
        $USER->setFunc($route);
        ( $st->{'page'}, $st->{'func'} ) = ( 'systemPage', $route );
        $result = $PAGES->callPageFunc( 'systemPage', $route, 1 );
        $result = $deny if ( defined($result) and !ref($result) and $result eq '401' );
    }
    elsif ( $route eq 'denied' ) {
        $result = $deny;
    }
    else {
        $result = 404;
    }

    if ( my $code = is_error_code($result) ) {
        my $reason = ( $route eq 'page' ) ? ( $PAGES->getRejectReason() || '' ) : '';

        my %opt;
        $opt{'headers'} = { 'Allow' => join( ', ', @{ $PAGES->getAllowedMethods( $page, $func ) } ) } if ( $code == 405 and $reason eq 'method' );
        $opt{'msg'} = 'error_csrf' if ( $code == 403 and $reason eq 'csrf' );
        $opt{'headers'} = { 'Retry-After' => $PAGES->getRetryAfter() } if ( $code == 429 and $reason eq 'throttle' and $PAGES->getRetryAfter() );

        if ( $route eq 'page' and $PAGES->isJsonFunc( $page, $func ) and !response_started() ) {
            json_error( $code, $reason, %opt );
        }
        else {
            render_error( $code, %opt );
        }
        $st->{'info'} = "$code, " . status_text($code);
    }
    elsif ( !defined( $st->{'info'} ) ) {
        $st->{'info'} = "200, OK";
    }

    return;
}

=head2 B<[Private] request_timer($sekundy)>

    Spusti limit doby akce (signal ALRM za $sekundy sekund), 0 = limit zrusi. Handler se
    nastavuje pri prvnim pouziti a ma priznak SA_RESTART, aby signal neprerusil odesilani
    odpovedi knihovnou FastCGI (viz signal_restart).

=cut

sub request_timer {
    my ($seconds) = @_;

    unless ($seconds) {
        alarm(0) if ($TIMER);
        $TIMER = 0;
        return;
    }

    unless ($TIMER_INIT) {
        my $act = POSIX::SigAction->new( \&request_timeout, POSIX::SigSet->new(), POSIX::SA_RESTART() );
        $act->safe(1);
        POSIX::sigaction( POSIX::SIGALRM(), $act ) or die "sigaction(ALRM) selhalo: $!\n";
        $TIMER_INIT = 1;
    }

    $TIMED_OUT = 0;
    $TIMER     = $seconds;
    alarm($seconds);
    return;
}

=head2 B<[Private] request_timeout()>

    Handler signalu ALRM: akce bezi dele, nez smi - ukonci ji vyjimkou. Vyjimku muze spolknout
    eval v kodu stranky, proto si objedna dalsi signal za 2 sekundy; limit rusi az konec akce
    (request_timer(0), Libs::Loader po padu akce). Mimo akci nedela nic.

=cut

sub request_timeout {
    return unless ($TIMER);
    $TIMED_OUT = 1;
    alarm(2);
    die Libs::Loader::TIMEOUT_ERROR() . "akce bezi dele nez $TIMER s\n";
}

=head2 B<[Private] maintenance_retry($env)>

    Vraci pocet sekund pro hlavicku Retry-After, kdyz je web v udrzbe a klient neni mezi
    povolenymi adresami (viz POD, oddil UDRZBA); jinak undef.

=cut

sub maintenance_retry {
    my ($env) = @_;

    my $retry = $CONF->getValue( "pwe", "maintenance_retry", 300 );
    $retry = 300 unless ( defined($retry) and !ref($retry) and $retry =~ /\A[0-9]{1,6}\z/ );

    unless ( $CONF->getBool( "pwe", "maintenance", 0 ) ) {
        my $file = $CONF->getValue( "pwe", "maintenance_file", "ramdisk/maintenance" );
        return undef unless ( defined($file) and !ref($file) and length($file) );
        $file = $CONF->getHome() . $file unless ( $file =~ m{\A/} );
        return undef unless ( -e $file );

        # obsah souboru: volitelne pocet sekund pro Retry-After
        if ( -f _ and -s _ and open( my $fh, '<', $file ) ) {
            my $line = '';
            read( $fh, $line, 32 );
            close($fh);
            $retry = $1 if ( $line =~ /\A\s*([0-9]{1,6})\s*\z/ );
        }
    }

    return undef if ( ip_in_list( $env->{'REMOTE_ADDR'}, $CONF->getList( "pwe", "maintenance_allow" ) ) );
    return $retry + 0;
}

=head2 B<[Private] ip_in_list($adresa,\@seznam)>

    Vraci 1, kdyz adresa (IPv4 nebo IPv6) patri do seznamu adres a siti ("203.0.113.5",
    "10.0.0.0/8", "2001:db8::/32"). Adresa IPv4 zapsana jako IPv6 (::ffff:10.0.0.1) se porovnava
    jako IPv4. Polozku, ktera neni adresa ani sit, preskoci.

=cut

sub ip_in_list {
    my ( $ip, $list ) = @_;

    return 0 unless ( defined($ip) and !ref($ip) and length($ip) and ref($list) eq 'ARRAY' and @{$list} );
    $ip =~ s/\A::ffff:(?=[0-9.]+\z)//i;

    foreach my $item ( @{$list} ) {
        next unless ( defined($item) and !ref($item) and $item =~ m{\A\s*([0-9A-Fa-f:.]+)(?:/([0-9]{1,3}))?\s*\z} );
        my ( $net, $bits ) = ( $1, $2 );

        my $family = ( $net =~ /:/ ) ? Socket::AF_INET6() : Socket::AF_INET();
        my $a      = eval { Socket::inet_pton( $family, $ip ) };
        my $n      = eval { Socket::inet_pton( $family, $net ) };
        next unless ( defined($a) and defined($n) );

        my $max = 8 * length($n);
        $bits = $max unless ( defined($bits) );
        next if ( $bits > $max );
        return 1 if ( substr( unpack( 'B*', $a ), 0, $bits ) eq substr( unpack( 'B*', $n ), 0, $bits ) );
    }
    return 0;
}

=head2 B<[Private] maintenance_response($CGI,$stav,$page,$func,$env,$sekundy)>

    Odpoved 503 v rezimu udrzby: sablona templates/Maintenance.html (akce s atributem json
    dostane JSON) s hlavickou Retry-After. Request bezi bez session - sid se neuklada a cookie
    se neposila; jazyk je vychozi, s http.detect_language podle hlavicky Accept-Language.

=cut

sub maintenance_response {
    my ( $CGI, $st, $page, $func, $env, $retry ) = @_;

    $st->{'info'} = '503, Maintenance';
    $st->{'user'} = 1;
    $CGI->charset('UTF8');
    $USER->newRequest( $page, $func, undef, 0, $env, $CGI );
    $WEB->setSessionCookie(0);
    $USER->setDetectedLanguage( $WEB->detectLanguage() ) if ( $CONF->getValue( "http", "detect_language", 0 ) );

    my %headers = ( 'Retry-After' => $retry );

    if ( $PAGES->isJsonFunc( $page, $func ) ) {
        json_error( 503, 'maintenance', 'headers' => \%headers );
        return;
    }

    my $html = $WEB->genTmpl( "templates/Maintenance.html", 'retry_after' => $retry, 'retry_minutes' => int( ( $retry + 59 ) / 60 ) );
    unless ( defined($html) and length($html) ) {
        plain_response( 503, 'Service Unavailable', "Service Unavailable\n", %headers );
        return;
    }

    $WEB->printHttpHeader( 'status' => 503, 'headers' => \%headers, 'cookie' => 0 );
    print $html;
    return;
}

=head2 B<[Private] route($env,$CGI)>

    Urci, co request chce, podle SCRIPT_FILENAME (poradi je zavazne): 'cgi_error' (chyba cteni
    requestu, napr. 413), 'page' (SCRIPT_FILENAME chybi, je to "/" nebo nazev ci cesta tohoto
    skriptu), 'denied' (cesta s ".."), 'file' / 'folder' (existujici soubor / adresar ve webu
    nebo v enginu - o povoleni rozhoduje systemPage podle pwe.assets_*), jinak 'notfound'.

=cut

sub route {
    my ( $env, $CGI ) = @_;

    return 'cgi_error' if ( $CGI->cgi_error() );

    my $script = $env->{'SCRIPT_FILENAME'};
    return 'page'   unless ( defined($script) and length($script) );
    return 'denied' if ( $script =~ /\.\./ );
    return 'page'   if ( is_script($script) );
    return 'file'   if ( defined( $CONF->resolveFile($script) ) );
    return 'folder' if ( defined( $CONF->resolveDir($script) ) );
    return 'notfound';
}

=head2 B<[Private] route_path($env,$typ)>

    Cesta requestu pro hledani v conf http.routes: u requestu, ktery neni strankou ani souborem
    ('notfound'), SCRIPT_FILENAME (nginx ho posila dekodovany); u requestu na tento skript cesta
    z REQUEST_URI dekodovana z procent - tak prijde adresa, kterou webserver na skript prepsal
    (Apache RewriteRule). Koren webu a adresa skriptu samotneho davaji undef.

=cut

sub route_path {
    my ( $env, $route ) = @_;

    my $script = $env->{'SCRIPT_FILENAME'};
    return $script if ( $route eq 'notfound' );

    my $uri = $env->{'REQUEST_URI'};
    return undef unless ( defined($script) and length($script) and defined($uri) and !ref($uri) );

    $uri =~ s/[?#].*\z//s;
    return undef if ( $uri !~ m{\A/[^/]} or $uri =~ m{(?:\A|/)\Q$basename\E\z} or $uri =~ /%(?![0-9A-Fa-f]{2})/ );
    $uri =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/ge;
    return $uri;
}

=head2 B<[Private] route_redirect($CGI)>

    Hezka adresa, na kterou patri request "?page=..&func=..&parametry" (conf http.routes_redirect),
    nebo undef: zadna cesta strance, akci a parametrum neodpovida, request je AJAX (ajax_request),
    nebo nektery parametr neni platny text.

=cut

sub route_redirect {
    my ($CGI) = @_;

    my $utf8_check = $CONF->getValue( "pwe", "utf8_check", 0 );
    my %args;
    foreach my $name ( $CGI->param() ) {
        my @values = exists(&CGI::multi_param) ? $CGI->multi_param($name) : $CGI->param($name);
        return undef if ( $name eq 'ajax_request' or grep { ref($_) } @values );
        return undef if ( $utf8_check and grep { !defined( $VALIDATE->is_utf8($_) ) } ( $name, @values ) );
        $args{$name} = ( @values > 1 ) ? [@values] : $values[0];
    }
    return undef unless ( defined( $args{'page'} ) );
    return $WEB->routeUrl(%args);
}

=head2 B<[Private] is_script($cesta)>

    Vraci 1, kdyz SCRIPT_FILENAME oznacuje tento skript: jeho nazev ("pwe.fcgi", "/pwe.fcgi",
    "./pwe.fcgi"), koren "/" nebo absolutni cestu skriptu (jak ji posila Apache nebo nginx
    s $document_root). Jiny nazev skriptu se jako stranka nebere (viz debug.cgi).

=cut

sub is_script {
    my ($script) = @_;
    return 1 if ( $script eq $basename or $script eq "/$basename" or $script eq "./$basename" or $script eq "/" );
    return 1 if ( $SCRIPT_ABS{$script} );
    return 0;
}

=head2 B<[Private] is_error_code($vysledek)>

    Vraci cislo, kdyz je navratova hodnota stranky chybovy kod HTTP (400-599), jinak 0.
    Jine hodnoty (undef, 200, 302, text) znamenaji, ze stranka odpoved vypsala sama.

=cut

sub is_error_code {
    my ($result) = @_;
    return 0 unless ( defined($result) and !ref($result) and $result =~ /\A[45][0-9][0-9]\z/ );
    return $result + 0;
}

=head2 B<[Private] status_text($kod)>

    Kratky popis kodu odpovedi pro radek logu "Page printed" (text v odpovedi urcuje errorPage).

=cut

sub status_text {
    my ($code) = @_;
    my %text = (
        400 => 'Bad parameter',
        401 => 'No access',
        403 => 'Forbidden',
        404 => 'Page not found',
        405 => 'Method not allowed',
        413 => 'Request too large',
        415 => 'Unsupported media type',
        429 => 'Too many requests',
        500 => 'Error page',
        503 => 'Service unavailable',
    );
    return $text{$code} || 'Error';
}

=head2 B<[Private] static_is_light($route)>

    Vraci 1, kdyz lze request obslouzit bez session, sluzeb a vzhledu: conf pwe.static_session
    = 0 a jde o neexistujici nebo zakazanou cestu (chybova stranka), nebo o staticky soubor
    a systemPage::file nema omezeni skupin (jinak by pravo nebylo z ceho urcit). Vypis adresare
    a stranky bezi vzdy se session.

=cut

sub static_is_light {
    my ($route) = @_;
    return 0 if ( $CONF->getValue( "pwe", "static_session", 1 ) );
    return 1 if ( $route eq 'notfound' or $route eq 'denied' );
    return 0 unless ( $route eq 'file' and $PAGES->isExistPage('systemPage') );
    my $OBJ = $PAGES->getPageObject('systemPage');
    foreach my $list ( $OBJ->{'access'}, ( ref( $OBJ->{'func'} ) eq 'HASH' ? $OBJ->{'func'}->{'file'} : undef ) ) {
        next unless ( defined($list) );
        return 0 unless ( ref($list) eq 'ARRAY' and @{$list} == 0 );
    }
    return 1;
}

=head2 B<[Private] is_health_request($env)>

    Vraci 1, kdyz request miri na health endpoint: SCRIPT_FILENAME je cesta z conf
    pwe.health_path (vychozi /healthz), nebo je SCRIPT_FILENAME tento skript a cesta
    v REQUEST_URI se s ni shoduje. Prazdna hodnota pwe.health_path endpoint vypina.

=cut

sub is_health_request {
    my ($env) = @_;
    my $path = $CONF->getValue( "pwe", "health_path", "/healthz" );
    return 0 unless ( defined($path) and !ref($path) and length($path) );
    my $script = $env->{'SCRIPT_FILENAME'};
    return 0 unless ( defined($script) and length($script) );
    return 1 if ( $script eq $path );
    my $uri = $env->{'REQUEST_URI'};
    return 0 unless ( defined($uri) and is_script($script) );
    $uri =~ s/[?#].*\z//s;
    return ( $uri eq $path ) ? 1 : 0;
}

=head2 B<[Private] health_response()>

    Odpoved health endpointu: "200 ok", kdyz projde ping vsech databazovych spojeni (nebo web
    databazi nema), jinak 503 a zaznam v logu. Nezaklada session a nevola sluzby ani stranky.

=cut

sub health_response {
    my $ok = eval {
        local $SIG{__DIE__} = 'DEFAULT';
        foreach my $dbid ( @{ $DBI->getDbidList() } ) {
            foreach my $pool ( @{ $DBI->getDbIdPoolList($dbid) } ) {
                die "database $dbid pool $pool is not connected\n" unless ( $DBI->ping( $dbid, $pool ) );
            }
        }
        1;
    };
    if ($ok) {
        plain_response( 200, 'OK', "ok\n" );
        $LOG->debug("Health check: 200");
    }
    else {
        my $error = $@;
        chomp($error);
        $LOG->error("Health check: 503 ($error)");
        plain_response( 503, 'Service Unavailable', "unavailable\n" );
    }
}

=head2 B<[Private] plain_response($kod,$text,$telo,%hlavicky)>

    Vypise jednoduchou odpoved bez sablon, cookie a session (health, OPTIONS, neznama metoda,
    nouzova odpoved, kdyz selze i chybova stranka). Bez $telo (undef) je odpoved bez tela.
    Z hodnot hlavicek odstrani CR/LF.

=cut

sub plain_response {
    my ( $code, $text, $body, %headers ) = @_;
    my $out = "Status: $code $text\n";
    foreach my $name ( sort keys %headers ) {
        my $value = defined( $headers{$name} ) ? $headers{$name} : '';
        $value =~ s/[\r\n\0]+/ /g;
        $out .= "$name: $value\n";
    }
    $out .= "Cache-Control: no-store\nX-Content-Type-Options: nosniff\n";
    $out .= "X-Request-Id: " . $LOG->getRequestId() . "\n"
      if ( $CONF->getValue( "http", "request_id_header", 0 ) and $LOG->getRequestId() ne '-' and !grep { lc($_) eq 'x-request-id' } keys %headers );
    if ( defined($body) ) {
        $out .= "Content-Type: text/plain; charset=utf-8\n\n$body";
    }
    else {
        $out .= "Content-Length: 0\n\n";
    }
    print $out;
}

=head2 B<[Private] render_error($kod, msg => $klic, headers => {...})>

    Vykresli chybovou stranku pres stranku errorPage (bez kontroly metody, prav a CSRF):
    400/401/404/500 metodami e400/e401/e404/e500, ostatni kody metodou status, pokud ji
    errorPage ma - dostane kod, nebo { status => $kod, msg => $klic, headers => {...} }, kdyz
    je co predat (msg = klic textu rb.msg.<klic>, napr. error_csrf; headers = dalsi hlavicky
    odpovedi, napr. Allow). ErrorPage bez metody status (vlastni stranka webu): 403 se vykresli
    jako e401, ostatni kody jako e500 a hlavicky vypise engine sam pred hlavickami stranky.
    Kdyz errorPage neexistuje nebo spadne, vypise nouzovou textovou odpoved.

    Rozepsana odpoved: kdyz uz v requestu render vrstva neco vytiskla ($WEB->isOutputStarted -
    akce spadla nebo vratila chybovy kod az po odeslani hlavicek), chybova stranka se NEPRIPOJUJE:
    druhe hlavicky (vcetne Set-Cookie) a dalsi dokument by skoncily v tele uz odeslane odpovedi
    (v exportu CSV, ve stahovanem souboru, uprostred stranky). Odpoved se jen ukonci tam, kde
    je, a do logu se zapise chyba. Vraci 0. Vystup, ktery stranka tiskla sama pres print
    (bez $WEB->printHttpHeader), engine nevidi - tam plati puvodni chovani.

=cut

sub render_error {
    my ( $code, %opt ) = @_;

    if ( response_started() ) {
        $LOG->error( "Response already started (page:" . $LOG->mask( undef, $USER->getPage() ) . " func:" . $LOG->mask( undef, $USER->getFunc() ) . "): error page $code is not appended, the client got a truncated response" );
        return 0;
    }

    my %func = ( 400 => 'e400', 401 => 'e401', 404 => 'e404', 500 => 'e500' );
    my $func = $func{$code};
    my $headers = ( ref( $opt{'headers'} ) eq 'HASH' ) ? $opt{'headers'} : {};
    my @args;
    unless ($func) {
        if ( $PAGES->isExistPageMethod( 'errorPage', 'status' ) ) {
            $func = 'status';
            my %arg = ( 'status' => $code );
            $arg{'msg'}     = $opt{'msg'} if ( defined( $opt{'msg'} ) );
            $arg{'headers'} = $headers    if ( keys %{$headers} );
            @args = ( ( keys(%arg) > 1 ) ? \%arg : $code );
        }
        else {
            $func = ( $code == 403 ) ? 'e401' : 'e500';
        }
    }

    $USER->setPage('errorPage');
    $USER->setFunc($func);

    # Hlavicky, ktere chybova stranka neumi predat sama: radky pred jejimi hlavickami (poradi je volne).
    if ( $func ne 'status' ) {
        foreach my $name ( sort keys %{$headers} ) {
            my $value = defined( $headers->{$name} ) ? $headers->{$name} : '';
            $value =~ s/[\r\n\0]+/ /g;
            print "$name: $value\n" if ( $name =~ /\A[A-Za-z][A-Za-z0-9\-]*\z/ );
        }
    }

    my $r = $PAGES->callPageMethod( 'errorPage', $func, @args );
    return 1 unless ( defined($r) and !ref($r) and ( $r eq '404' or $r eq '500' ) );

    if ( response_started() ) {
        $LOG->error("Error page errorPage::$func failed after it started the response (result $r), nothing more is sent");
        return 0;
    }

    $LOG->error("Error page errorPage::$func is not available (result $r), sending plain $code");
    plain_response( $code, status_text($code), status_text($code) . "\n", ( ( $func eq 'status' ) ? %{$headers} : () ) );
    return 0;
}

=head2 B<[Private] json_error($kod, $duvod, headers => {...})>

    Chybova odpoved akce s atributem json: misto chybove stranky JSON
    { "error": { "status": 400, "message": "Bad Request", "reason": "validation",
    "fields": { "email": ["error_email"] } } }. reason je duvod, proc engine akci nezavolal
    (getRejectReason), fields chyby validace podle parametru ($USER->getFieldErrors),
    retry_after sekundy u kodu 429. Kdyz JSON vytisknout nejde, posle nouzovou textovou odpoved.

=cut

sub json_error {
    my ( $code, $reason, %opt ) = @_;

    my $headers = ( ref( $opt{'headers'} ) eq 'HASH' ) ? $opt{'headers'} : {};
    my %phrase  = (
        400 => 'Bad Request',
        401 => 'Unauthorized',
        402 => 'Payment Required',
        403 => 'Forbidden',
        404 => 'Not Found',
        405 => 'Method Not Allowed',
        406 => 'Not Acceptable',
        408 => 'Request Timeout',
        409 => 'Conflict',
        410 => 'Gone',
        411 => 'Length Required',
        412 => 'Precondition Failed',
        413 => 'Content Too Large',
        414 => 'URI Too Long',
        415 => 'Unsupported Media Type',
        416 => 'Range Not Satisfiable',
        417 => 'Expectation Failed',
        421 => 'Misdirected Request',
        422 => 'Unprocessable Content',
        423 => 'Locked',
        424 => 'Failed Dependency',
        425 => 'Too Early',
        426 => 'Upgrade Required',
        428 => 'Precondition Required',
        429 => 'Too Many Requests',
        431 => 'Request Header Fields Too Large',
        451 => 'Unavailable For Legal Reasons',
        500 => 'Internal Server Error',
        501 => 'Not Implemented',
        502 => 'Bad Gateway',
        503 => 'Service Unavailable',
        504 => 'Gateway Timeout',
        507 => 'Insufficient Storage',
    );
    my %error = ( 'status' => 0 + $code, 'message' => ( $phrase{$code} || 'Error' ) );
    $error{'reason'} = $reason if ( defined($reason) and length($reason) );

    my $fields = eval { local $SIG{__DIE__} = 'DEFAULT'; $USER->getFieldErrors() };
    $error{'fields'} = $fields if ( ref($fields) eq 'HASH' and keys %{$fields} );
    $error{'retry_after'} = 0 + $headers->{'Retry-After'} if ( defined( $headers->{'Retry-After'} ) and $headers->{'Retry-After'} =~ /\A[0-9]+\z/ );

    my $r = eval { local $SIG{__DIE__} = 'DEFAULT'; $WEB->printJson( { 'error' => \%error }, 'status' => $code, 'headers' => $headers ) };
    return 1 unless ( $@ or defined($r) );

    return 0 if ( response_started() );
    $LOG->error("JSON error response failed, sending plain $code");
    plain_response( $code, status_text($code), status_text($code) . "\n", %{$headers} );
    return 0;
}

=head2 B<[Private] response_started()>

    Vraci 1, kdyz uz render vrstva v tomto requestu neco vytiskla ($WEB->isOutputStarted),
    jinak 0. Nikdy nekonci vyjimkou.

=cut

sub response_started {
    return ( eval { local $SIG{__DIE__} = 'DEFAULT'; $WEB->isOutputStarted() } ) ? 1 : 0;
}

=head2 B<[Private] request_failed($chyba,$stav)>

    Zpracuje vyjimku, ktera unikla z obsluhy requestu (handle_request): zaloguje ji, posle
    e-mail report (jeden klic pro vsechny requesty, aby ho omezeni poctu reportu neslo obejit)
    a klientovi odpovi 500 - chybovou strankou, a kdyz selze i ta, nouzovym textem.
    Sama vyjimkou nekonci.

=cut

sub request_failed {
    my ( $error, $st ) = @_;

    $error = 'unknown error' unless ( defined($error) and length($error) );
    chomp($error);

    eval { $LOG->error($error); $LOG->error( "REQUEST page:" . $LOG->mask( undef, $st->{'page'} ) . " func:" . $LOG->mask( undef, $st->{'func'} ) . " [ CRASHED ]" ); 1 };
    eval { local $SIG{__DIE__} = 'DEFAULT'; $LOG->sendErrorReport( "REQUEST", $basename, "handle_request", $error ); 1 };

    $st->{'info'} = "500, " . status_text(500);

    return if ( eval { local $SIG{__DIE__} = 'DEFAULT'; render_error(500); 1 } );

    my $second = $@;
    chomp($second);
    eval { $LOG->error("Error page failed too: $second"); 1 };
    return if ( response_started() );
    eval { plain_response( 500, 'Internal Server Error', "Internal Server Error\n" ); 1 };
}

=head2 B<[Private] finish_request($stav)>

    Konec requestu, vzdy (i po vyjimce): flush vzhledu, sluzeb, $WEB a $USER, pak
    $DBI->endRequest() (rozpracovana transakce se neprenasi do dalsiho requestu), radek logu
    "Page printed". Kazdy krok bezi ve vlastnim eval - selhani jednoho nesmi zabranit ostatnim
    (bez $USER->flush() by stav navstevnika presel do dalsiho requestu).

=cut

sub finish_request {
    my ($st) = @_;

    request_timer(0);
    head_filter_off($st);
    cli_filter_off($st);

    # stavovy kod, ktery odpoved skutecne nesla (render vrstva ho po flush zapomene)
    my $sent = eval { local $SIG{__DIE__} = 'DEFAULT'; $WEB->responseStatus() };

    if ( $st->{'hooks'} ) {
        eval { local $SIG{__DIE__} = 'DEFAULT'; $SITES->flush();    1 } or eval { $LOG->error("SITES flush failed: $@") };
        eval { local $SIG{__DIE__} = 'DEFAULT'; $SERVICES->flush(); 1 } or eval { $LOG->error("SERVICES flush failed: $@") };
    }
    eval { local $SIG{__DIE__} = 'DEFAULT'; $WEB->flush(); 1 } or eval { $LOG->error("WEB flush failed: $@") };
    if ( $st->{'user'} ) {
        eval { local $SIG{__DIE__} = 'DEFAULT'; $USER->flush(); 1 } or eval { $LOG->error("USER flush failed: $@") };
    }
    eval { local $SIG{__DIE__} = 'DEFAULT'; $DBI->endRequest(); 1 } or eval { $LOG->error("DBI endRequest failed: $@") };

    eval {
        my ( $page, $func ) = ( $LOG->mask( undef, $st->{'page'} ), $LOG->mask( undef, $st->{'func'} ) );
        unless ( $st->{'quiet'} ) {
            my $info = defined( $st->{'info'} ) ? $st->{'info'} : '200, OK';
            $sent = $1 if ( !defined($sent) and $info =~ /\A([1-5][0-9]{2})\b/ );
            $LOG->request(
                'page'   => $st->{'page'},
                'func'   => $st->{'func'},
                'result' => $info,
                'script' => $st->{'script'},
                'method' => $st->{'method'},
                'status' => $sent,
                'time'   => ( defined( $st->{'start'} ) ? Time::HiRes::time() - $st->{'start'} : 0 ),
            );
        }
        $LOG->debug("Fastcgi cycle ended");

        # CLEAR
        undef @CGI::QUERY_PARAM;

        $LOG->delay( "generate_page", "Generated page page:$page, func:$func" );
        1;
    };
}

=head2 B<[Private] head_filter_on($stav)>

    Request HEAD: presmeruje vychozi vystup (select) na filtr PWE::HeadFilter, ktery propusti
    jen hlavicky odpovedi a telo zahodi. Stranka se zpracuje jako pri GET.

=cut

sub head_filter_on {
    my ($st) = @_;
    no warnings 'once';
    my $old = select();
    tie( *PWE::HEADOUT, 'PWE::HeadFilter', $old );
    select(*PWE::HEADOUT);
    $st->{'head'} = $old;
}

=head2 B<[Private] head_filter_off($stav)>

    Vrati vychozi vystup po requestu HEAD (odesle hlavicky, pokud odpoved nemela telo ani
    prazdny radek za hlavickami). Bez zapnuteho filtru nedela nic.

=cut

sub head_filter_off {
    my ($st) = @_;
    my $old = delete $st->{'head'};
    return unless ( defined($old) );
    no warnings 'once';
    my $filter = tied(*PWE::HEADOUT);
    eval { $filter->finish() if ($filter); 1 };
    undef $filter;
    select($old);
    untie(*PWE::HEADOUT);
}

=head2 B<[Private] cli_filter_on($stav)>

    Request spusteny s --cli: presmeruje vychozi vystup na filtr PWE::CliFilter, ktery hlavicky
    odpovedi nevypisuje (jen z nich precte stav) a propusti telo.

=cut

sub cli_filter_on {
    my ($st) = @_;
    no warnings 'once';
    my $old = select();
    tie( *PWE::CLIOUT, 'PWE::CliFilter', $old );
    select(*PWE::CLIOUT);
    $st->{'cli'} = $old;
}

=head2 B<[Private] cli_filter_off($stav)>

    Vrati vychozi vystup po requestu spustenem s --cli a zapamatuje si stav odpovedi pro
    navratovy kod procesu; stav 400 a vyssi vypise na chybovy vystup. Akce, ktera spadla nebo
    vratila chybovy kod az po odeslani hlavicek, ma v odpovedi stav 200 - navratovy kod procesu
    pak urcuje vysledek akce ($stav->{'info'}), aby planovac ulohy selhani poznal. Bez zapnuteho filtru
    nedela nic.

=cut

sub cli_filter_off {
    my ($st) = @_;
    my $old = delete $st->{'cli'};
    return unless ( defined($old) );
    no warnings 'once';
    my $filter = tied(*PWE::CLIOUT);
    $CLI_STATUS = $filter->{'status'} if ($filter);
    undef $filter;
    select($old);
    untie(*PWE::CLIOUT);
    $CLI_STATUS = $1 if ( $CLI_STATUS < 400 and defined( $st->{'info'} ) and $st->{'info'} =~ /\A([45][0-9]{2})\b/ );
    print STDERR "$basename: odpoved $CLI_STATUS (" . status_text($CLI_STATUS) . ")\n" if ( $CLI_STATUS >= 400 );
}

=head2 B<[Private] terminate($signal)>

    Handler signalu TERM a USR1 (viz POD, oddil UKONCENI). Jen nastavi priznak $STOP (jmeno
    prvniho signalu, ktery prisel) a zajisti, ze engine uz neprijme dalsi request -
    rozpracovany request pobezi dal a hlavni smycka skonci az po nem. Behem startu preda zadost
    Libs::MyDBI::requestStop() (prerusi cekani na databazi a migrace na bezpecnem miste).
    Knihovne FastCGI zakaze dalsi accept (LastCall) a zavre naslouchajici socket: nova spojeni
    jsou odmitnuta hned a cekani na request, do ktereho engine vstoupi az po signalu (signal
    prisel mezi kontrolou $STOP v next_request a volanim knihovny), skonci okamzite.
    Je bezpecne volat ho opakovane a kdykoli, i pred vznikem $DBI.

=cut

sub terminate {
    $STOP ||= ( $_[0] || 'TERM' );
    Libs::MyDBI::requestStop() if ( $STARTING and Libs::MyDBI->can('requestStop') );
    $CGI::Fast::Ext_Request->LastCall() if ( defined($CGI::Fast::Ext_Request) );
    close_socket();
}

=head2 B<[Private] startup_failed($chyba,$errno)>

    Zpracuje vyjimku ze startu databazove vrstvy. Kdyz prisel signal TERM a Libs::MyDBI start
    prerusila (vyjimka "Startup interrupted by termination request"), zaloguje to a ukonci proces
    s kodem 0. Kazdou jinou chybu vyhodi znovu beze zmeny textu ($errno = hodnota $! v dobe chyby,
    aby se nezmenil ani navratovy kod procesu). Nevraci se.

=cut

sub startup_failed {
    my ( $error, $errno ) = @_;
    if ( $STOP and $error =~ /Startup interrupted by termination request/ ) {
        $LOG->info("Start PWE serveru prerusen signalem $STOP");
        exit(0);
    }
    $! = $errno;
    die $error;
}

=head2 B<[Private] socket_is_tcp($adresa)>

    Vraci 1, kdyz hodnotu FCGI_SOCKET_PATH knihovna FastCGI otevre jako adresu TCP, 0 = cesta
    k unix socketu. Pravidlo knihovny (OS_CreateLocalIpcFd): TCP = za PRVNI dvojteckou nasleduje
    nenulove cislo portu (prevedene pres atoi do 16 bitu) - ":7779", "127.0.0.1:7779", "*:7779".

=cut

sub socket_is_tcp {
    my ($path) = @_;
    return 0 unless ( $path =~ /^[^:]*:\s*([+-]?\d+)/ );
    return ( ( $1 % 65536 ) != 0 ) ? 1 : 0;
}

=head2 B<[Private] socket_perm($hodnota)>

    Prevede hodnotu FCGI_SOCKET_PERM (prava unix socketu zapsana osmickove, napr. "0660") na
    cislo pro chmod. Bez hodnoty vraci vychozi 0770. Neplatny zapis = die.

=cut

sub socket_perm {
    my ($perm) = @_;
    return 0770 unless ( defined($perm) and length($perm) );
    die "FCGI_SOCKET_PERM='$perm' neni osmickovy zapis prav unix socketu (napr. 0660 nebo 0777)\n"
      unless ( $perm =~ /^[0-7]{3,4}$/ );
    return oct($perm);
}

=head2 B<[Private] listen_socket($adresa)>

    Otevre naslouchajici socket podle FCGI_SOCKET_PATH (viz POD, oddil SOCKET) a zalozi nad nim
    request FastCGI, ktery pak pouziva CGI::Fast->new() - se stejnymi parametry, s jakymi by si
    ho CGI::Fast zalozil sam. Engine si socket otevira sam ze dvou duvodu:
      - prava: CGI::Fast bere FCGI_SOCKET_PERM i svuj parametr socket_perm jako desitkove cislo
        ("0770" = prava 1402) a chmod zkousi i u adresy host:port. Tady se prava nastavuji jen
        unix socketu a hodnota se cte osmickove; socket vznika s maskou 0177, takze do chmod
        neni pristupny nikomu dalsimu;
      - ukonceni: engine potrebuje deskriptor socketu, aby na spojeni mohl cekat sam
        (wait_connection) a aby ho handler signalu TERM mohl zavrit (close_socket).
    Na Linuxu socket prepne do neblokujiciho rezimu ($NONBLOCK, viz POD, oddil UKONCENI). Jinde
    ne: prijate spojeni tam rezim dedi a knihovna FastCGI by nedocetla request, ktery neprijde
    cely najednou.
    Kdyz adresu nejde otevrit (obsazeny port, neznamy host), knihovna FastCGI vypise duvod na
    STDERR a proces ukonci sama.

=cut

sub listen_socket {
    my ($path) = @_;
    my $tcp  = socket_is_tcp($path);
    my $perm = $tcp ? undef : socket_perm( $ENV{FCGI_SOCKET_PERM} );

    my $umask = umask(0177);
    my $fd    = FCGI::OpenSocket( $path, $ENV{FCGI_LISTEN_QUEUE} || 100 );
    umask($umask);
    die "FCGI_SOCKET_PATH='$path': socket se nepodarilo otevrit\n" unless ( defined($fd) and $fd >= 0 );

    unless ($tcp) {
        chmod( $perm, $path ) or die "FCGI_SOCKET_PATH='$path': chmod unix socketu selhal: $!\n";
    }

    use_socket( $fd, "$path: " . ( $tcp ? "adresa TCP" : sprintf( "unix socket s pravy %04o", $perm ) ) );
}

=head2 B<[Private] use_socket($fd,$popis)>

    Prevezme naslouchajici socket na deskriptoru $fd: na Linuxu ho prepne do neblokujiciho rezimu
    (na spojeni pak ceka engine sam, viz wait_connection) a zalozi nad nim request FastCGI tridy
    PWE::Request. $popis jde do logu a do chybove hlasky. Vola se z listen_socket (socket
    z FCGI_SOCKET_PATH) a pro socket zdedeny po webserveru (deskriptor 0).

=cut

sub use_socket {
    my ( $fd, $desc ) = @_;
    if ( $^O eq 'linux' ) {
        $LISTEN_FH = IO::Handle->new_from_fd( $fd, 'r' );
        die "FastCGI socket $desc: socket nejde prepnout do neblokujiciho rezimu: $!\n"
          unless ( $LISTEN_FH and defined( $LISTEN_FH->blocking(0) ) );
        $NONBLOCK = 1;
    }

    $LISTEN = $fd;
    $CGI::Fast::Ext_Request = bless(
        FCGI::Request( \*STDIN, \*STDOUT, $FCGI_ERR, \%ENV, $fd, FCGI::FAIL_ACCEPT_ON_INTR ),
        'PWE::Request'
    );
    $LOG->info("FastCGI socket $desc");
}

=head2 B<[Private] close_socket()>

    Zavre naslouchajici socket otevreny v listen_socket (jen jednou - cislo deskriptoru muze po
    zavreni dostat jiny soubor). Vola ho handler signalu TERM: nova spojeni jsou odmitnuta hned,
    ne az po dobehnuti rozpracovaneho requestu. Bez otevreneho socketu nedela nic.

=cut

sub close_socket {
    return unless ( defined($LISTEN) );
    my $fd = $LISTEN;
    $LISTEN = undef;
    if ( defined($LISTEN_FH) ) {
        close($LISTEN_FH);
        $LISTEN_FH = undef;
    }
    else {
        FCGI::CloseSocket($fd);
    }
}

=head2 B<[Private] wait_connection()>

    Ceka na spojeni na naslouchajicim socketu (neblokujici rezim), nejdele 1 sekundu. Signal
    cekani prerusi; casovy limit je pojistka pro signal, ktery prijde tesne pred vstupem do
    select() - volajici (next_request) pak priznak ukonceni zkontroluje nejpozdeji za sekundu.

=cut

sub wait_connection {
    my $fd = $LISTEN;
    return unless ( defined($fd) );
    my $rin = '';
    vec( $rin, $fd, 1 ) = 1;
    select( $rin, undef, undef, 1 );
}

=head2 B<[Private] read_failed($chyba)>

    Request se nepodarilo nacist (vyjimka z CGI::Fast->new(), viz next_request): chyba jde do
    logu a klient dostane textovou odpoved 500. Stranky, session ani sluzby se nevolaji - objekt
    requestu neexistuje. Sama vyjimkou nekonci.

=cut

sub read_failed {
    my ($error) = @_;

    $error = 'unknown error' unless ( defined($error) and length($error) );
    chomp($error);

    eval { $LOG->error("Request se nepodarilo nacist: $error"); 1 };
    eval { plain_response( 500, 'Internal Server Error', "Internal Server Error\n" ); 1 };
}

=head2 B<[Private] next_request()>

    Pocka na dalsi request a vrati jeho objekt CGI (CGI::Fast->new), nebo undef = konec smycky:
    po signalu TERM (na dalsi request se uz neceka), v rezimu jednorazoveho CGI po prvnim
    requestu a pri chybe cekani.

    Se socketem enginu (listen_socket) se CGI::Fast->new() vraci s undef i tehdy, kdyz konec
    neni na miste, a zkousi se to znovu:
      - EINTR: cekani prerusil jiny signal nez TERM a USR1 (ty nastavi $STOP);
      - EAGAIN (jen neblokujici rezim, $NONBLOCK): zadne spojeni neceka - nejdriv se na nej
        pocka (wait_connection).
    CGI::Fast->new() se vola pred cekanim, ne po nem: jen tak se obslouzi dalsi request na
    spojeni, ktere si webserver drzi (fastcgi_keep_conn on) - ten na naslouchajici socket
    neprijde.

    Vyjimka z CGI::Fast->new() (request je prijaty, ale jeho telo nejde precist - typicky nejde
    zalozit docasny soubor uploadu) proces neukonci: klient dostane 500 (read_failed) a engine
    ceka na dalsi request.

=cut

sub next_request {
    until ($STOP) {
        if ($IN_REQUEST) {
            # Predchozi request se dokonci (zbytek odpovedi odejde) jeste s SA_RESTART; cekani na dalsi
            # request uz signal prerusit musi.
            $CGI::Fast::Ext_Request->Finish();
            signal_restart(0);
            next;
        }
        # Jednorazove CGI: prostredi procesu uz je prostredi requestu (u FastCGI az v PWE::Request::Accept).
        upload_tmpdir(1) unless ( defined($CGI::Fast::Ext_Request) );
        # Vyjimka pri cteni requestu (napr. docasny soubor uploadu nejde zalozit) nesmi ukoncit proces.
        my $cgi = eval { local $SIG{__DIE__} = 'DEFAULT'; CGI::Fast->new() };
        my $error = $@;
        upload_tmpdir(0);
        return $cgi if ( defined($cgi) );
        if ( defined($error) and length($error) ) {
            read_failed($error);
            return undef unless ($IN_REQUEST);    # jednorazove CGI: dalsi request neni
            next;                                 # FastCGI: request se dokonci (Finish) a ceka se na dalsi
        }
        if ( $ACCEPT == -EINTR() ) {
            next;
        }
        elsif ( $NONBLOCK and ( $ACCEPT == -EAGAIN() or $ACCEPT == -EWOULDBLOCK() ) ) {
            wait_connection();
        }
        else {
            last;
        }
    }
    return undef;
}

=head2 B<[Private] signal_restart($zapnout)>

    Prepne handlery signalu TERM a USR1 (terminate). 1 = po dobu requestu: systemova volani
    prerusena signalem se zopakuji (SA_RESTART) - signal tak neprerusi cteni tela requestu ani
    odesilani odpovedi (knihovna FastCGI preruseni neopakuje, proud zavre a request by dobehl
    se zkracenym telem nebo klient dostal jen cast odpovedi). 0 = pri cekani na request: volani
    se prerusi, aby cekani skoncilo. Handler zustava odlozeny ("safe signals"), bezi tedy az po
    navratu z prave provadene operace perlu. Vola se jen nad socketem enginu (PWE::Request).

=cut

sub signal_restart {
    my ($on) = @_;
    foreach my $sig ( POSIX::SIGTERM(), POSIX::SIGUSR1() ) {
        my $act = POSIX::SigAction->new( \&terminate, POSIX::SigSet->new(), ( $on ? POSIX::SA_RESTART() : 0 ) );
        $act->safe(1);
        POSIX::sigaction( $sig, $act ) or die "sigaction($sig) selhalo: $!\n";
    }
    $IN_REQUEST = $on ? 1 : 0;
}

=head2 B<[Private] upload_tmp_conf()>

    Vraci adresar docasnych souboru uploadu podle conf pwe.cgi_tmpdirectory (viz POD, oddil
    UPLOAD): <pwe.home><pwe.cgi_tmpdirectory>cgitemp/. undef = nechat na systemu (TMPDIR, /tmp):
    klic chybi nebo je prazdny, uploady jsou vypnute (pwe.cgi_disableupload), nebo hodnota
    obsahuje ".." ci lezi v ceste, kterou web serviruje (pwe.assets_dir, pwe.assets_browse_dir,
    pwe.upload_dir) - to se zapise do logu jako chyba. Adresar nezaklada (az upload_tmpdir).

=cut

sub upload_tmp_conf {
    return undef if ( $CONF->getValue( "pwe", "cgi_disableupload", 0 ) );

    my $rel = $CONF->getValue( "pwe", "cgi_tmpdirectory", undef );
    return undef unless ( defined($rel) and !ref($rel) and length($rel) );

    my $norm = sub { my ($p) = @_; $p =~ s{\A\s+|\s+\z}{}g; $p =~ s{/+}{/}g; $p =~ s{\A(?:\./)+}{}; $p =~ s{\A/}{}; $p .= '/' if ( length($p) and $p !~ m{/\z} ); return $p; };

    my $dir = $norm->($rel) . 'cgitemp/';
    if ( $dir =~ m{(?:\A|/)\.\.(?:/|\z)} ) {
        $LOG->error("pwe.cgi_tmpdirectory '$rel' obsahuje '..' - docasne soubory uploadu zustavaji v systemovem adresari");
        return undef;
    }
    foreach my $key (qw(assets_dir assets_browse_dir upload_dir)) {
        my $list = $CONF->getValue( "pwe", $key, '' );
        next unless ( defined($list) and !ref($list) );
        foreach my $served ( map { $norm->($_) } split( /,/, $list ) ) {
            next unless ( length($served) and index( $dir, $served ) == 0 );
            $LOG->error("pwe.cgi_tmpdirectory '$rel' lezi v ceste, kterou web serviruje (pwe.$key '$served') - docasne soubory uploadu zustavaji v systemovem adresari");
            return undef;
        }
    }
    return $CONF->getValue( "pwe", "home", "" ) . $dir;
}

=head2 B<[Private] upload_tmpdir($zapnout)>

    1 = pred ctenim tela requestu: pro request s telem multipart/* (jen ten muze nest soubory)
    nastavi promennou prostredi TMPDIR na adresar z upload_tmp_conf, do ktereho pak CGI.pm
    (File::Temp) uklada docasne soubory uploadu. Adresar pri prvnim pouziti zalozi s pravy 0700
    (a pri kazdem dalsim overi, ze existuje); symbolicky odkaz, adresar pristupny skupine nebo
    ostatnim, ktery nejde zamknout, a adresar, do ktereho nejde psat, nepouzije - zapise chybu
    a necha TMPDIR byt. 0 = po precteni requestu: vrati puvodni hodnotu TMPDIR. Bez nastaveneho
    adresare nedela nic. Nikdy nekonci vyjimkou.

=cut

sub upload_tmpdir {
    my ($on) = @_;

    unless ($on) {
        return unless ($TMPDIR_SAVED);
        if   ( defined( $TMPDIR_SAVED->[0] ) ) { $ENV{'TMPDIR'} = $TMPDIR_SAVED->[0]; }
        else                                   { delete $ENV{'TMPDIR'}; }
        $TMPDIR_SAVED = undef;
        return;
    }

    return unless ( defined($UPLOAD_TMP) and !$TMPDIR_SAVED );
    return unless ( defined( $ENV{'CONTENT_TYPE'} ) and $ENV{'CONTENT_TYPE'} =~ m{\A\s*multipart/}i );

    ( my $dir = $UPLOAD_TMP ) =~ s{/+\z}{};
    unless ( $UPLOAD_TMP_OK and -d $dir ) {
        $UPLOAD_TMP_OK = 0;
        my $error;
        if ( -l $dir ) {
            $error = "je symbolicky odkaz";
        }
        else {
            unless ( -d $dir ) {
                require File::Path;
                eval { local $SIG{__DIE__} = 'DEFAULT'; File::Path::make_path( $dir, { 'mode' => 0700 } ); 1 } or do { $error = $@; chomp($error); };
            }
            unless ( defined($error) ) {
                my @stat = stat($dir);
                if    ( !@stat or !-d _ ) { $error = "adresar nejde zalozit: $!"; }
                elsif ( ( $stat[2] & 077 ) and !( chmod( 0700, $dir ) and !( ( stat($dir) )[2] & 077 ) ) ) { $error = "adresar je pristupny skupine nebo ostatnim a prava nejdou zmenit na 0700"; }
                elsif ( !-w $dir )        { $error = "do adresare nejde zapisovat"; }
            }
        }
        if ( defined($error) ) {
            eval { $LOG->error("Docasny adresar uploadu $dir se nepouzije ($error) - docasne soubory jdou do systemoveho adresare"); 1 };
            return;
        }
        $UPLOAD_TMP_OK = 1;
    }

    $TMPDIR_SAVED = [ $ENV{'TMPDIR'} ];
    $ENV{'TMPDIR'} = $dir;
    return;
}

=head2 B<[Private] end()>

    Ukonceni serveru: odpoji vsechna databazova spojeni (pro kazde dbid z $DBI->getDbidList).
    Vola se po skonceni FastCGI smycky a pri ukonceni behem startu. Je bezpecne volat ji
    opakovane i pred vznikem $DBI (pak nedela nic); chyba odpojeni se jen zaloguje, aby
    nezmenila navratovy kod ukoncovaneho procesu.

=cut

sub end {
    return unless ( defined($DBI) );
    my $dbi = $DBI;
    $DBI = undef;
    foreach my $dbid ( @{ $dbi->getDbidList() } ) {
        eval { $dbi->disconnect($dbid); 1 } or $LOG->error("Odpojeni databaze $dbid selhalo: $@");
    }
}

=head2 B<[Private] PWE::HeadFilter>

    Svazany filehandle pro odpoved na request HEAD: propusti vse az po prvni prazdny radek
    (hlavicky odpovedi) a zbytek (telo) zahodi. finish() odesle hlavicky, za kterymi prazdny
    radek neprisel.

=cut

{

    package PWE::HeadFilter;

    sub TIEHANDLE {
        my ( $class, $out ) = @_;
        return bless { 'out' => $out, 'buf' => '', 'done' => 0 }, $class;
    }

    sub emit {
        my ( $self, $text ) = @_;
        no strict 'refs';
        return print { $self->{'out'} } $text;
    }

    sub PRINT {
        my $self = shift;
        return 1 if ( $self->{'done'} );
        $self->{'buf'} .= join( '', map { defined($_) ? $_ : '' } @_ );
        if ( $self->{'buf'} =~ /\A(.*?\r?\n\r?\n)/s ) {
            my $head = $1;
            $self->{'done'} = 1;
            $self->{'buf'}  = '';
            return $self->emit($head);
        }
        return 1;
    }

    sub PRINTF {
        my $self = shift;
        my $fmt  = shift;
        return $self->PRINT( sprintf( $fmt, @_ ) );
    }

    sub WRITE {
        my ( $self, $buf, $len, $offset ) = @_;
        $offset = 0 unless ( defined($offset) );
        $len = length($buf) - $offset unless ( defined($len) );
        $self->PRINT( substr( $buf, $offset, $len ) );
        return $len;
    }

    sub finish {
        my $self = shift;
        return 1 if ( $self->{'done'} or !length( $self->{'buf'} ) );
        $self->{'done'} = 1;
        my $head = $self->{'buf'};
        $self->{'buf'} = '';
        $head =~ s/(?:\r?\n)*\z/\n\n/;
        return $self->emit($head);
    }

    sub BINMODE { return 1; }
    sub CLOSE   { return 1; }
    sub FILENO  { return -1; }
}

=head2 B<[Private] PWE::CliFilter>

    Svazany filehandle pro request spusteny s --cli: hlavicky odpovedi (vse po prvni prazdny
    radek) zadrzi a precte z nich stav (hlavicka Status, bez ni 200), telo propusti. Telo chybove
    odpovedi (stav 400 a vyssi) typu text/html zahodi - na prikazovou radku chybova stranka
    nepatri.

=cut

{

    package PWE::CliFilter;

    sub TIEHANDLE {
        my ( $class, $out ) = @_;
        return bless { 'out' => $out, 'buf' => '', 'head' => 0, 'drop' => 0, 'status' => 200 }, $class;
    }

    sub PRINT {
        my $self = shift;
        my $text = join( '', map { defined($_) ? $_ : '' } @_ );

        unless ( $self->{'head'} ) {
            $self->{'buf'} .= $text;
            return 1 unless ( $self->{'buf'} =~ s/\A(.*?\r?\n)\r?\n//s );
            my $head = $1;
            $self->{'head'}   = 1;
            $self->{'status'} = $1 + 0 if ( $head =~ /^Status:[ \t]*([0-9]{3})\b/mi );
            $self->{'drop'}   = 1      if ( $self->{'status'} >= 400 and $head =~ m{^Content-Type:[ \t]*text/html\b}mi );
            $text             = $self->{'buf'};
            $self->{'buf'}    = '';
        }

        return 1 if ( $self->{'drop'} or !length($text) );
        no strict 'refs';
        return print { $self->{'out'} } $text;
    }

    sub PRINTF {
        my $self = shift;
        my $fmt  = shift;
        return $self->PRINT( sprintf( $fmt, @_ ) );
    }

    sub WRITE {
        my ( $self, $buf, $len, $offset ) = @_;
        $offset = 0 unless ( defined($offset) );
        $len = length($buf) - $offset unless ( defined($len) );
        $self->PRINT( substr( $buf, $offset, $len ) );
        return $len;
    }

    sub BINMODE { return 1; }
    sub CLOSE   { return 1; }
    sub FILENO  { return -1; }
}

=head2 B<[Private] PWE::Request::Accept()>

    Request FastCGI nad socketem enginu (listen_socket) je objekt tridy PWE::Request, potomka
    tridy FCGI. Lisi se jen tim, ze si vysledek Accept knihovny FastCGI (0 = prijaty request,
    zaporne cislo = -errno) uklada do $ACCEPT. CGI::Fast->new() ho zahazuje a vraci jen undef,
    next_request ale potrebuje rozlisit "zadne spojeni neceka" (EAGAIN) od skutecne chyby.
    Po prijeti requestu zapne SA_RESTART (signal_restart) a pro request s uploadem nastavi
    adresar docasnych souboru (upload_tmpdir) - CGI::Fast cte telo requestu hned po navratu.

=cut

{

    package PWE::Request;
    use parent -norequire, 'FCGI';

    sub Accept {
        my $self = shift;
        $ACCEPT = $self->SUPER::Accept();
        if ( $ACCEPT >= 0 ) {
            main::signal_restart(1);
            main::upload_tmpdir(1);    # prostredi requestu uz je v %ENV, telo se bude cist hned po navratu
        }
        return $ACCEPT;
    }
}

1;
