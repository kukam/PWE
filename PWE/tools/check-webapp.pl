#!/usr/bin/env perl

=head1 NAME

PWE/tools/check-webapp.pl - kontrola webappu: struktura, konvence nazvu, rb soubory, perl -c a smoke request

=head1 POUZITI

    Spousti se z korene repozitare (PWE/ je adresar enginu):

    PWE/tools/check-webapp.pl <web> [--static] [--request 'page=X&func=Y'] [--verbose]     (make check WEB=...)

    PWE/tools/check-webapp.pl mujweb.web
    PWE/tools/check-webapp.pl mujweb.web --request 'page=kontakt&func=default'

    Kontroly (vypis radku OK / WARN / FAIL, navratovy kod 1 pri jakemkoli FAIL):

      struktura   conf/web.conf, adresare Pages/Sites/Services/Entities, platnost pripadnych symlinku
                  (web nema obsahovat kod enginu - ten se bere z adresare enginu PWE/ podle pwe.core_*)
      Dockerfile  jen varovani (WARN), ma-li web Dockerfile. Sablona generatoru (PWE/tools/new-webapp.pl):
                  jediny FROM = zavislostni image bez enginu (pwe-base pro web bez databaze, pwe-<profil>
                  pro web s databazi), engine se kopiruje z kontextu sestaveni (COPY PWE/...). Hlasi se
                  zbytky starsich sablon - engine z image pwe (dalsi FROM, ARG PWE_ENGINE_TAG, COPY
                  --from=engine), engine ocekavany v zakladnim image (chybi COPY polozek enginu, RUN test -f
                  /PWE/PWE/pwe.fcgi, mazani vzoroveho webu), zruseny zaklad pwe-static, vychozi
                  PWE_IMAGE_TAG jiny nez latest nebo verze X.Y.Z, vlastni ENTRYPOINT / entrypoint.sh - a radek
                  FROM vysledneho image jiny nez v sablone, Dockerfile pro web bez databaze (zaklad pwe-base)
                  u webu s konfiguraci databaze. Rada: vygenerovat web znovu do docasneho adresare a prevzit
                  z nej Dockerfile.
      konfigurace nacitatelny web.conf, http.languages, pwe.default_page existuje, save_opt_to=db
                  jen s databazi a sluzbou Session; varovani (WARN) na nastaveni, ktera nepatri do
                  provozu: zapnuty pwe.development (vyvojovy rezim), ukazkova stranka formExamples
                  v pwe.core_pages, pwe.cgi_maxfilesize nad 20 MB, Dockerfile bez zapeceneho
                  PWE_CONF_pwe_development=0, Dockerfile bez instrukce USER (image webu by bezel
                  jako root), vypnuta nebo chybejici ochrana proti CSRF
                  (http.csrf_check), cookie session bez HttpOnly (http.cookie_httponly => 0)
      moduly      <Dir>/<X>/<X>.pm existuje, package = <Dir>::<X>::<X>, blok KOMODO, u stranek
                  registrace func, injektory Site_*/Service_* ukazuji na existujici moduly,
                  zadne "use Libs::..." ve vlastnich modulech; stranka s atributem throttle ma
                  dostupnou sluzbu Throttle; throttle.storage = db ma databazi a krok migrace
                  s tabulkou throttle (jinak WARN); sluzba Email s frontou v databazi ma databazi,
                  entitu MailQueue a krok migrace s tabulkou mailqueue, fronta v souborech nelezi
                  v adresari, ktery web zverejnuje, a pwe.smtp_servers neni prazdne; sluzba Accounts
                  ma databazi, sluzby Session, Throttle a Email, entity Account a Session, kroky
                  migrace s tabulkou account a sloupcem session.uid, vyplnene http.base_url
                  a stranku z accounts.page; sluzba Sitemap ma http.base_url se schematem
                  (jinak WARN - adresy v sitemap.xml by bral z hlavicky Host requestu)
      rb soubory  rb.tmpl pro vychozi jazyk a rb_<LANG>.tmpl pro ostatni, konci prazdnym radkem
      sablony     vlastni sablony webu (*.html, *.tmpl v adresarich modulu a v templates/): formular
                  s method="post" bez tokenu proti CSRF ([% INCLUDE templates/csrf.html %] nebo pole
                  csrf_token) je varovani - s http.csrf_check => 1 engine jeho odeslani odmitne (403).
                  Nehlasi se formular s metodou z promenne a s akci na cizi adresu (http://, https://).
                  Hlavicka vzhledu (soubor se znackou <head>) bez templates/meta.html je jen informace.
                  Pole typu heslo (<input type="password"> i templates/form_field.html) s nazvem,
                  ktery maskovani logu nezna (Libs::Log::mask: pass, pwd, heslo, secret, token, ...
                  a log.mask_params), je varovani - hodnota by se pri chybe validace zapsala do logu.
                  Kdyz politika http.csp nedovoluje skript nebo styl vlozeny do stranky (smernice
                  script-src / style-src bez 'unsafe-inline'), je varovani i skript ve strance
                  (<script> bez src, atribut on*=, adresa javascript:, vyraz JavaScriptu v src/dst
                  sablony templates/href.tmpl) a styl ve strance (<style>, atribut style)
      perl -c     vsechny vlastni (ne symlinkovane) moduly  [vynecha --static]
      smoke       default stranka (200, HTML), neznama stranka (404), kazda vlastni stranka
                  s akci default nesmi vracet 500  [vynecha --static; u webu s databazi se
                  preskakuje - pouzijte PWE/tools/run-webapp.sh a curl]

    Dynamicke kontroly potrebuji Perl zavislosti enginu; mimo kontejner se skript sam spusti
    znovu v kontejneru s image nastroju (docker; vychozi ghcr.io/kukam/pwe-debugger:<verze enginu>,
    zmena pres PWE_IMAGE_TAG / PWE_IMAGE_REGISTRY / PWE_TEST_IMAGE, viz PWE::ToolEnv::docker_image()).
    --static funguje vsude.

=cut

use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/lib";
use Getopt::Long qw(GetOptions);
use File::Basename qw(basename);
use File::Find ();
use PWE::ToolEnv qw(core_root resolve_webapp webapp_name ensure_modules read_conf conf_languages run_cgi parse_response shell_quote dockerfile_base engine_image_entries engine_image_excludes module_dirs core_allowed);

my %opt;
GetOptions(\%opt, 'static', 'request=s', 'verbose|v', 'help|h') or usage(1);
usage(0) if ($opt{'help'});
my $arg = shift(@ARGV) or usage(1);

my $ROOT = core_root();    # koren enginu (adresar PWE/ v repozitari)
my $APP  = resolve_webapp($arg);
my $NAME = webapp_name($APP);

my ($fails, $warns) = (0, 0);
sub ok_   { print "OK   $_[0]\n" if ($opt{'verbose'} or $_[1]); }
sub warn_ { print "WARN $_[0]\n"; $warns++; }
sub fail_ { print "FAIL $_[0]\n"; $fails++; }
sub info_ { print "---- $_[0]\n"; }

die "Webapp $APP neexistuje\n" unless (-d $APP);

# perl -c a smoke requesty potrebuji zavislosti enginu: bez nich se skript spusti znovu v kontejneru.
# Musi to byt driv, nez cokoli vypise - jinak by uvodni cast kontrol byla ve vystupu dvakrat.
ensure_modules('Template', 'CGI::Fast', 'Class::Inspector', 'JSON') unless ($opt{'static'});

info_("Kontrola webappu $NAME ($APP)");

# ---------------------------------------------------------------------------------------------
# 1. STRUKTURA
# ---------------------------------------------------------------------------------------------
if (-f "$APP/conf/web.conf") { ok_("existuje conf/web.conf", 1); } else { fail_("chybi conf/web.conf"); }
foreach my $d (qw(Pages Sites Services Entities)) {
    if (-d "$APP/$d") { ok_("adresar $d"); } else { fail_("chybi adresar $d/"); }
}
foreach my $f (qw(Libs templates pwe.fcgi debug.cgi devel.cgi favicon.ico assets)) {
    next unless (-l "$APP/$f");
    if (-e "$APP/$f") { info_("$f je symlink na engine (puvodni rezim) - nove weby ho nepotrebuji, engine se bere z adresare PWE/ (pwe.core)"); }
    else { fail_("$f je symlink na neexistujici cil: " . readlink("$APP/$f") . " (engine je v adresari PWE/ v koreni repozitare - symlink smaz, nove weby ho nepotrebuji)"); }
}
ok_("engine: $ROOT (verze " . (core_version() || '?') . ")", 1);
foreach my $d (qw(ramdisk sessions uploadfile log)) {
    warn_("chybi docasny adresar $d/ (vytvori: mkdir -p $d)") unless (-d "$APP/$d");
}
check_dockerfile();

# ---------------------------------------------------------------------------------------------
# 2. KONFIGURACE
# ---------------------------------------------------------------------------------------------
my $conf = eval { read_conf($APP) };
if (!$conf) {
    fail_("conf/web.conf nejde nacist: $@");
    finish();
}
ok_("conf/web.conf nacten", 1);

my @langs = conf_languages($conf);
if (ref($conf->{'http'}->{'languages'}) eq 'ARRAY' and @{$conf->{'http'}->{'languages'}}) { ok_("http.languages = @langs", 1); }
else { warn_("http.languages neni nastaveno (pouzije se CZE)"); }

my %dir = module_dirs($conf);    # vychozi adresare stejne jako v enginu: Pages, Sites, Services, Entities
my $default_page = $conf->{'pwe'}->{'default_page'} || 'default';
if (-f "$APP/$dir{'pages'}/$default_page/$default_page.pm") { ok_("pwe.default_page '$default_page' existuje", 1); }
else { fail_("pwe.default_page '$default_page' nema modul $dir{'pages'}/$default_page/$default_page.pm"); }

if (my $req = $conf->{'pwe'}->{'require_core'}) {
    my $ver = core_version();
    if (!defined($ver)) { warn_("pwe.require_core = $req, ale engine nema soubor VERSION"); }
    elsif ($req =~ /^\s*(>=|>|==|=)?\s*v?(\d+(?:\.\d+){0,2})\s*$/) {
        my ($op, $want) = (($1 || '>='), $2);
        my $cmp = cmp_version($ver, $want);
        my $ok = ($op eq '>') ? ($cmp > 0) : (($op eq '=' or $op eq '==') ? ($cmp == 0) : ($cmp >= 0));
        if ($ok) { ok_("pwe.require_core $req splnen (engine $ver)", 1); } else { fail_("pwe.require_core $req nesplnen - engine ma verzi $ver"); }
    } else { fail_("pwe.require_core '$req' ma neplatny format (napr. >=1.0)"); }
} else {
    warn_("pwe.require_core neni nastaveno - web nerika, jakou verzi enginu potrebuje");
}
my %core_allowed = map { $_ => core_allowed($conf, $_) } qw(pages sites services entities);    # undef = vse ("*")
my $has_db = (-e "$APP/conf/database.conf" or (ref($conf->{'dbi'}) eq 'HASH' and %{$conf->{'dbi'}})) ? 1 : 0;
my $save   = $conf->{'pwe'}->{'save_opt_to'} || 'file';
if ($save eq 'db') {
    fail_("pwe.save_opt_to = db, ale webapp nema conf/database.conf ani sekci dbi") unless ($has_db);
}
warn_("http.cookie_name neni nastaveno") unless ($conf->{'http'}->{'cookie_name'});

# vyvojovy rezim a dalsi nastaveni, ktera do provozu nepatri (jen varovani - pri vyvoji jsou v poradku)
my $dev = $conf->{'pwe'}->{'development'};
if (defined($dev) and !ref($dev) and $dev =~ /\A\s*(?:1|true|yes|on)\s*\z/i) {
    warn_("pwe.development je zapnuty v conf/web.conf: vyvojovy rezim (vypis dat sablon; vygenerovana sluzba UserAccount dava skupinu admin KAZDEMU navstevnikovi) - "
        . "v provozu musi byt 0. Pro vyvoj ho zapinej radeji jen lokalne: PWE_CONF_pwe_development=1 v conf/local.env");
} else {
    ok_("pwe.development vypnuty (provozni rezim)", 1);
}
if (!defined($core_allowed{'pages'}) or $core_allowed{'pages'}->{'formExamples'}) {
    warn_("pwe.core_pages povoluje ukazkovou stranku enginu formExamples - ukazka formulare s nahravanim souboru (nahravat smi prihlaseny uzivatel, ve vyvojovem rezimu kdokoli); je to ukazka pro vyvoj, pred provozem ji (i ajaxExamples a responsive) odeber");
}
# ochrana proti CSRF: engine ji ma kvuli starsim webum vychozi vypnutou, generator ji zapina
my $csrf = $conf->{'http'}->{'csrf_check'};
my $csrf_on = (defined($csrf) and !ref($csrf) and $csrf) ? 1 : 0;
if ($csrf_on) {
    ok_("http.csrf_check zapnuty (requesty jinou metodou nez GET/HEAD/OPTIONS musi nest token csrf_token)", 1);
} else {
    warn_("http.csrf_check " . (exists($conf->{'http'}->{'csrf_check'}) ? "je vypnuty" : "v conf/web.conf chybi (vychozi hodnota enginu je 0)")
        . ": formulare a akce, ktere meni data, nejsou chraneny proti CSRF. Nastav http.csrf_check => 1 a do kazdeho formulare s method=\"POST\" "
        . "vloz [% INCLUDE templates/csrf.html %] (AJAX z pwe.js posila token sam, bere ho z [% INCLUDE templates/meta.html %] v hlavicce vzhledu); "
        . "akci volanou cizim systemem (webhook) vyjmi: \$self->{'csrf'}->{<akce>} = 0");
}
my $httponly = $conf->{'http'}->{'cookie_httponly'};
if (defined($httponly) and !ref($httponly) and !$httponly) {
    warn_("http.cookie_httponly je vypnuty: cookie session muze cist JavaScript stranky (pri XSS ji utocnik odnese) - nastav 1");
}
my $maxsize = $conf->{'pwe'}->{'cgi_maxfilesize'};
if (defined($maxsize) and $maxsize =~ /^\d+$/ and $maxsize > 20 * 1048576) {
    warn_("pwe.cgi_maxfilesize = " . int($maxsize / 1048576) . " MB: tak velke telo requestu prijme engine na kazde strance jeste pred kontrolou prav - nastav nejmensi limit, ktery web potrebuje (bez uploadu staci 1 MB)");
}
check_routes($conf, \%dir, \%core_allowed);
ok_("pwe.save_opt_to = $save" . ($has_db ? " (databaze)" : " (bez databaze)"), 1);

# ---------------------------------------------------------------------------------------------
# 3. MODULY
# ---------------------------------------------------------------------------------------------
my %real;    # realne (vlastni) moduly: "Pages/default" => cesta k .pm
my %all;     # vsechny dostupne moduly (web + povolene z enginu): typ => { nazev => 'web'|'core' }, 'core' = z enginu (PWE/)
foreach my $type (qw(pages sites services entities)) {
    my $cdir = "$ROOT/$dir{$type}";
    if (opendir(my $ch, $cdir)) {
        foreach my $x (readdir($ch)) {
            next if ($x =~ /^\./ or !-f "$cdir/$x/$x.pm");
            next if (defined($core_allowed{$type}) and !$core_allowed{$type}->{$x});
            $all{$type}->{$x} = 'core';
        }
        closedir($ch);
    }
    foreach my $x (sort grep { !-f "$cdir/$_/$_.pm" } keys %{$core_allowed{$type} || {}}) {
        if ($type eq 'pages' and $x eq 'pweCreator') {
            # stranka pweCreator (generator kodu v prohlizeci) byla z enginu odstranena; engine polozku ignoruje
            warn_("pwe.core_pages uvadi 'pweCreator' - tato stranka byla z enginu odstranena. Polozku z conf/web.conf smaz; kostry modulu zaklada make module (PWE/tools/new-module.pl)");
            next;
        }
        if ($type eq 'entities' and $x eq 'DBTable') {
            warn_("pwe.core_entities uvadi 'DBTable' - tato entita byla z enginu odstranena (sluzba DBTable si nic neuklada, stav tabulky nese adresa). Polozku z conf/web.conf smaz; tabulku dbtable z databaze odstran krokem migrace DROP TABLE IF EXISTS dbtable");
            next;
        }
        fail_("pwe.core_$type uvadi '$x', ale engine takovy modul nema ($dir{$type}/$x/$x.pm)");
    }
}
foreach my $type (qw(pages sites services entities)) {
    my $d = "$APP/$dir{$type}";
    next unless (-d $d);
    my $Dir = $dir{$type};
    opendir(my $dh, $d) or next;
    foreach my $x (sort readdir($dh)) {
        next if ($x =~ /^\./);
        next if ($x eq 'Entity.pm' and $type eq 'entities');
        my $path = "$d/$x";
        if (-l $path and !-e $path) { fail_("$Dir/$x je symlink na neexistujici cil: " . readlink($path)); next; }
        unless (-d $path) { warn_("$Dir/$x neni adresar (loader ho ignoruje)"); next; }
        my $pm = "$path/$x.pm";
        unless (-f $pm) { fail_("$Dir/$x nema $x.pm (konvence <Dir>/<X>/<X>.pm, loader modul preskoci)"); next; }
        $all{$type}->{$x} = 'web';
        my $src = slurp($pm);
        my ($pkg) = $src =~ /^\s*package\s+([\w:]+)\s*;/m;
        my $expect = "${Dir}::${x}::${x}";
        if (!defined($pkg)) { fail_("$Dir/$x/$x.pm nema radek package"); }
        elsif ($pkg ne $expect) { fail_("$Dir/$x/$x.pm ma package $pkg, ocekavano $expect"); }
        else { ok_("$Dir/$x: package $pkg"); }
        next if (-l $path);    # sdilene moduly enginu dal nekontrolujeme
        $real{"$Dir/$x"} = $pm;
        warn_("$Dir/$x/$x.pm nema blok 'sub KOMODO' (pomucka pro IDE, konvence enginu)") unless ($src =~ /^\s*sub\s+KOMODO\b/m);
        if ($type eq 'pages' and $src !~ /\{\s*['"]?func['"]?\s*\}/) { warn_("$Dir/$x/$x.pm neregistruje zadnou akci (\$self->{'func'}->{...})"); }
        (my $code = $src) =~ s/^\s*sub\s+KOMODO\s*\{.*?\n\}//ms;    # blok KOMODO smi require Libs::* obsahovat
        foreach my $u ($code =~ /^\s*(?:use|require)\s+(Libs::[\w:]+)/mg) {
            next if ($type eq 'entities' and $u eq 'Libs::MyDBI::DAO');
            warn_("$Dir/$x/$x.pm pouziva '$u' primo - zavislosti enginu se predavaji konstruktorem a injektory (AGENTS.md, pravidlo 3)");
        }
        foreach my $s ($src =~ /^\s*sub\s+Service_(\w+)/mg) {
            next if (-f "$APP/$dir{'services'}/$s/$s.pm" or $all{'services'}->{$s});
            fail_("$Dir/$x injektuje Service_$s, ale sluzba neni ve webu ani v pwe.core_services - engine modul odregistruje");
        }
        foreach my $s ($src =~ /^\s*sub\s+Site_(\w+)/mg) {
            next if (-f "$APP/$dir{'sites'}/$s/$s.pm" or $all{'sites'}->{$s});
            fail_("$Dir/$x injektuje Site_$s, ale vzhled neni ve webu ani v pwe.core_sites - engine modul odregistruje");
        }
        if ($type eq 'pages' and $code =~ /\{\s*['"]?throttle['"]?\s*\}\s*->/ and !(-f "$APP/$dir{'services'}/Throttle/Throttle.pm" or $all{'services'}->{'Throttle'})) {
            fail_("$Dir/$x ma atribut throttle, ale sluzba Throttle neni ve webu ani v pwe.core_services - akce s limitem skonci kodem 500");
        }

        # resource bundle
        foreach my $lang (@langs) {
            my $rb = ($lang eq $langs[0]) ? 'rb.tmpl' : "rb_$lang.tmpl";
            unless (-f "$path/$rb") { warn_("$Dir/$x nema $rb (texty pro jazyk $lang)"); next; }
            my $txt = slurp("$path/$rb");
            if ($txt !~ /\n\z/) { warn_("$Dir/$x/$rb nekonci novym radkem - musi koncit prazdnym radkem (bug parseru rb)"); }
            elsif ($txt !~ /\n\n\z/ and $txt !~ /\[%\s*#[^%]*%\]\s*\n\z/) { warn_("$Dir/$x/$rb nekonci prazdnym radkem (bug parseru rb)"); }
            else { ok_("$Dir/$x/$rb"); }
        }
    }
    closedir($dh);
}
my $ncore = grep { $_ eq 'core' } map { values %{$_} } values %all;
ok_(scalar(keys %real) . " vlastnich modulu, $ncore z enginu (pwe.core_*)", 1);
unless (-f "$APP/$dir{'sites'}/Default/Default.pm" or $all{'sites'}->{'Default'}) { warn_("web nema vlastni $dir{'sites'}/Default/Default.pm ani Default v pwe.core_sites (vzhled)"); }
if ($has_db and ($conf->{'pwe'}->{'save_opt_to'} || '') eq 'db' and !$all{'services'}->{'Session'}) { warn_("web s databazi nema sluzbu Session (pridej 'Session' do pwe.core_services a do pwe.core_entities)"); }
if (($all{'services'}->{'Throttle'} || '') eq 'core') {
    my $thr     = ((ref($conf->{'throttle'}) eq 'HASH') ? $conf->{'throttle'} : {});
    my $storage = (defined($thr->{'storage'}) ? $thr->{'storage'} : 'file');
    my @dbv     = sort glob("$APP/conf/*.dbversion");
    if ($storage eq 'db') {
        fail_("throttle.storage = db, ale web nema databazi - pocitadlo pokusu by selhavalo; bez databaze nastav throttle.storage => \"file\"") unless ($has_db or @dbv);
        foreach my $f (@dbv) {
            next if (slurp($f) =~ /CREATE\s+TABLE\s+`?throttle`?\s*\(/i);
            (my $name = $f) =~ s{.*/}{};
            warn_("conf/$name nezaklada tabulku throttle, ale throttle.storage = db - pridej krok migrace (text: PWE/tools/new-webapp.pl, funkce throttle_db_steps)");
        }
    } elsif ($storage ne 'file') {
        fail_("throttle.storage = '$storage' engine nezna (file, db)");
    } else {
        ok_("pocitadlo pokusu (sluzba Throttle): soubory - ve vice kontejnerech ma kazdy vlastni pocitadlo");
    }
}
if (($all{'services'}->{'Email'} || '') eq 'core') {
    my $mail    = ((ref($conf->{'email'}) eq 'HASH') ? $conf->{'email'} : {});
    my @dbv     = sort glob("$APP/conf/*.dbversion");
    my $storage = ((defined($mail->{'storage'}) and !ref($mail->{'storage'}) and length($mail->{'storage'})) ? $mail->{'storage'} : (($has_db or @dbv) ? 'db' : 'file'));
    if ($storage eq 'db') {
        fail_("email.storage = db, ale web nema databazi - e-mail se do fronty nezaradi; bez databaze nastav email.storage => \"file\"") unless ($has_db or @dbv);
        fail_("email.storage = db, ale entita MailQueue neni ve webu ani v pwe.core_entities - e-mail se do fronty nezaradi (pridej \"MailQueue\" do pwe.core_entities, nebo nastav email.storage => \"file\")")
          unless ($all{'entities'}->{'MailQueue'});
        foreach my $f (@dbv) {
            next if (slurp($f) =~ /CREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?`?mailqueue`?\s*\(/i);
            (my $name = $f) =~ s{.*/}{};
            warn_("conf/$name nezaklada tabulku mailqueue, ale email.storage = db - pridej krok migrace (SQL: POD PWE/Entities/MailQueue/MailQueue.pm)");
        }
    } elsif ($storage ne 'file') {
        fail_("email.storage = '$storage' engine nezna (file, db)");
    } else {
        my $qdir = ((defined($mail->{'dir'}) and !ref($mail->{'dir'}) and length($mail->{'dir'})) ? $mail->{'dir'} : 'sessions/mailqueue/');
        (my $qrel = "$qdir/") =~ s{/{2,}}{/}g;
        (my $qabs = (($qdir =~ m{\A/}) ? $qdir : "$APP/$qdir") . '/') =~ s{/{2,}}{/}g;
        my @served;
        foreach my $key (qw(assets_dir assets_browse_dir upload_dir)) {
            my $value = $conf->{'pwe'}->{$key};
            foreach my $public (split(/\s*,\s*/, (defined($value) and !ref($value)) ? $value : '')) {
                $public =~ s/\A\s+//;
                $public =~ s/\s+\z//;
                next unless ($public =~ m{[^/]});
                (my $pabs = "$APP/$public/") =~ s{/{2,}}{/}g;    # cesty verejnych adresaru jsou od adresare webu (i s lomitkem na zacatku)
                push(@served, "pwe.$key '$public'") if (index($qabs, $pabs) == 0);
            }
        }
        if ($qrel =~ m{(?:\A|/)\.\.(?:/|\z)}) { fail_("email.dir '$qdir' obsahuje '..' - sluzba Email frontu odmitne a e-mail se nezaradi"); }
        elsif (@served) { fail_("email.dir '$qdir' lezi v adresari, ktery web zverejnuje ($served[0]) - sluzba Email frontu odmitne a e-mail se nezaradi"); }
        else { ok_("fronta e-mailu (sluzba Email): soubory v $qdir - web i uloha, ktera frontu odesila, musi videt stejny adresar"); }
    }
    my $servers = $conf->{'pwe'}->{'smtp_servers'};
    warn_("sluzba Email je zapnuta, ale pwe.smtp_servers je prazdne - fronta e-mailu se neodesila (napr. [\"smtp_primary\"])")
      unless ((ref($servers) eq 'ARRAY' and @{$servers}) or (defined($servers) and !ref($servers) and length($servers)));
}
if (($all{'services'}->{'Accounts'} || '') eq 'core') {
    my @dbv = sort glob("$APP/conf/*.dbversion");
    fail_("sluzba Accounts potrebuje databazi (tabulky account a session) - web ji nema") unless ($has_db or @dbv);
    foreach my $need (qw(Session Throttle Email)) {
        fail_("sluzba Accounts injektuje sluzbu $need, ale ta neni ve webu ani v pwe.core_services - engine sluzbu Accounts odregistruje (pridej \"$need\" do pwe.core_services)")
          unless ($all{'services'}->{$need});
    }
    foreach my $need (qw(Account Session)) {
        fail_("sluzba Accounts potrebuje entitu $need, ale ta neni ve webu ani v pwe.core_entities (pridej \"$need\" do pwe.core_entities)")
          unless ($all{'entities'}->{$need});
    }
    foreach my $f (@dbv) {
        my $sql = slurp($f);
        (my $name = $f) =~ s{.*/}{};
        warn_("conf/$name nezaklada tabulku account, ale sluzba Accounts je zapnuta - pridej kroky migrace uctu (text: PWE/tools/new-webapp.pl, funkce accounts_db_steps)")
          unless ($sql =~ /CREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?`?account`?\s*\(/i);
        warn_("conf/$name nepridava tabulce session sloupec uid - prihlaseni sluzbou Accounts nejde ulozit (text kroku: PWE/tools/new-webapp.pl, funkce accounts_db_steps)")
          unless ($sql =~ /ALTER\s+TABLE\s+`?session`?\s+ADD\s+(?:COLUMN\s+)?`?uid`?\b/i or $sql =~ /CREATE\s+TABLE\s+`?session`?\s*\((?:(?!\n\s*\)).)*?\n\s*`?uid`?\s/is);
    }
    my $base = $conf->{'http'}->{'base_url'};
    if (!defined($base) or ref($base) or !length($base)) {
        warn_("sluzba Accounts je zapnuta, ale http.base_url je prazdne - e-maily uctu (potvrzeni adresy, nove heslo, pozvanka) se neodeslou, odkaz v nich nejde slozit");
    } elsif ($base !~ m{\Ahttps?://[A-Za-z0-9._\[\]:-]+}i and $base !~ /\A[A-Za-z0-9._\[\]:-]+\z/) {
        warn_("sluzba Accounts: http.base_url '$base' neni host ani adresa se schematem http(s):// - odkaz v e-mailech uctu nejde slozit");
    }
    my $page = ((ref($conf->{'accounts'}) eq 'HASH' and defined($conf->{'accounts'}->{'page'}) and !ref($conf->{'accounts'}->{'page'}) and length($conf->{'accounts'}->{'page'})) ? $conf->{'accounts'}->{'page'} : 'account');
    warn_("sluzba Accounts: stranka '$page' (accounts.page), na kterou vedou odkazy v e-mailech, neni ve webu ani v pwe.core_pages")
      unless ($all{'pages'}->{$page});
}

# Sitemap: adresy v sitemap.xml a robots.txt nemaji zaviset na hlavicce Host requestu
if (($all{'services'}->{'Sitemap'} || '') eq 'core') {
    my $base = $conf->{'http'}->{'base_url'};
    my $have = ((defined($base) and !ref($base) and length($base)) ? "'$base' nema schema" : "je prazdne");
    warn_("sluzba Sitemap je zapnuta, ale http.base_url $have - adresy v sitemap.xml a robots.txt (i \$WEB->absUrl a kanonicke adresy) berou schema a host z requestu (hlavicka Host); pred provozem nastav adresu se schematem, napr. https://www.example.cz")
      unless (defined($base) and !ref($base) and $base =~ m{\Ahttps?://[A-Za-z0-9._\[\]:-]+}i);
}

# ---------------------------------------------------------------------------------------------
# 4. SABLONY: formulare s metodou POST bez tokenu proti CSRF, hlavicka vzhledu bez templates/meta.html
# ---------------------------------------------------------------------------------------------
check_templates();

# ---------------------------------------------------------------------------------------------
# 5. perl -c + SMOKE (vyzaduje zavislosti enginu)
# ---------------------------------------------------------------------------------------------
if ($opt{'static'}) {
    info_("--static: perl -c a smoke requesty preskoceny");
    finish();
}

foreach my $mod (sort keys %real) {
    my $out = qx{@{[join(' ', shell_quote($^X), '-I' . shell_quote($APP), '-I' . shell_quote($ROOT), '-c', shell_quote($real{$mod}))]} 2>&1};
    if ($out =~ /syntax OK/) { ok_("perl -c $mod" . (($out =~ /\S.*\n.*syntax OK/s) ? " (s varovanim)" : "")); }
    else { fail_("perl -c $mod:\n" . indent($out)); }
}
ok_("perl -c: " . scalar(keys %real) . " modulu", 1);

if ($has_db) {
    info_("smoke requesty preskoceny: web pouziva databazi (spust PWE/tools/run-webapp.sh $NAME a otestuj curl http://127.0.0.1:7778/)");
} else {
    my ($out, $err) = run_cgi($APP, query => "page=$default_page&func=default");
    my $r = parse_response($out);
    if ($r->{'status'} == 200 and ($r->{'headers'}->{'content-type'} || '') =~ m{text/html} and $r->{'body'} =~ m{</html>}i) { ok_("smoke: ?page=$default_page&func=default -> 200 text/html", 1); }
    else { fail_("smoke: default stranka -> status $r->{'status'}, content-type " . ($r->{'headers'}->{'content-type'} || '?') . "\n" . indent(tail($err))); }
    my @elog = grep { /\[E\]|error/i } split(/\n/, $err);
    warn_("smoke: engine zalogoval chyby:\n" . indent(join("\n", @elog[0 .. ($#elog > 9 ? 9 : $#elog)]))) if (@elog);

    ($out, $err) = run_cgi($APP, query => 'page=neexistujici_stranka_x&func=default');
    $r = parse_response($out);
    if ($r->{'status'} == 404) { ok_("smoke: neznama stranka -> 404", 1); } else { fail_("smoke: neznama stranka -> $r->{'status'} (ocekavano 404)"); }

    ($out, $err) = run_cgi($APP, script => '/assets/javascript/pwe.js');
    $r = parse_response($out);
    if ($r->{'status'} == 200 and ($r->{'headers'}->{'content-type'} || '') =~ /javascript/) { ok_("smoke: /assets/javascript/pwe.js servirovan (z enginu)", 1); }
    else { warn_("smoke: /assets/javascript/pwe.js -> $r->{'status'} " . ($r->{'headers'}->{'content-type'} || '') . " (zkontroluj pwe.assets_dir)"); }

    foreach my $mod (sort grep { m{^\Q$dir{'pages'}\E/} } keys %real) {
        my $page = basename($mod);
        next if ($page eq $default_page);
        my $src = slurp($real{$mod});
        next unless ($src =~ /\{\s*['"]?func['"]?\s*\}\s*->\s*\{\s*['"]default['"]\s*\}/);
        ($out, $err) = run_cgi($APP, query => "page=$page&func=default");
        $r = parse_response($out);
        if ($r->{'status'} == 500) { fail_("smoke: ?page=$page&func=default -> 500 (pad metody)\n" . indent(tail($err))); }
        else { ok_("smoke: ?page=$page&func=default -> $r->{'status'}", 1); }
    }

    if ($opt{'request'}) {
        ($out, $err) = run_cgi($APP, query => $opt{'request'}, loglevel => 3);
        info_("request '$opt{'request'}':");
        my $show = $out;
        $show = substr($show, 0, 3000) . "\n... (zkraceno)" if (length($show) > 3000);
        print indent($show), "\n";
        print indent("STDERR:\n" . tail($err, 30)), "\n" if (length($err));
    }
}

finish();

# ---------------------------------------------------------------------------------------------
sub finish {
    info_(($fails ? "VYSLEDEK: $fails chyb" : "VYSLEDEK: bez chyb") . ", $warns varovani");
    exit($fails ? 1 : 0);
}

sub usage {
    my ($code) = @_;
    print STDERR "Pouziti: PWE/tools/check-webapp.pl <web> [--static] [--request 'page=X&func=Y'] [--verbose]\n";
    exit($code);
}

# Instrukce Dockerfile: bez komentaru a prazdnych radku, pokracovaci radky (\ na konci) spojene do jednoho -
# co radek, to jedna instrukce. Kontroly se tak tykaji toho, co build provede: zminka o stare sablone
# v komentari varovani nevyvola.
sub dockerfile_instructions {
    my ($text) = @_;
    $text =~ s/\r\n/\n/g;
    $text =~ s/^[ \t]*#.*\n?//mg;
    $text =~ s/^[ \t]*\n//mg;
    $text =~ s/[ \t]*\\\n[ \t]*/ /g;
    return $text;
}

# Image z instrukci FROM v poradi stage: bez voleb (--platform=...) a bez "AS <jmeno>", promenne ve tvaru
# $JMENO (sablona pise ${JMENO}; oba zapisy znamenaji totez). Vraci seznam [image, jmeno stage nebo '',
# image tak, jak je zapsany].
sub dockerfile_from {
    my ($ins) = @_;
    my @from;
    foreach my $f ($ins =~ /^FROM[ \t]+(\S[^\n]*?)[ \t]*$/mig) {
        $f =~ s/^(?:--\S+[ \t]+)+//;
        my ($image, $as) = $f =~ /^(\S+)(?:[ \t]+AS[ \t]+(\S+))?/i;
        next unless (defined($image));
        (my $norm = $image) =~ s/\$\{(\w+)\}/\$$1/g;
        push(@from, [$norm, (defined($as) ? $as : ''), $image]);
    }
    return @from;
}

# Radek FROM sablony Dockerfile webu pro dany profil, jak ji pise generator (PWE/tools/new-webapp.pl, funkce
# gen_dockerfile). Cte se primo ze sablony vedle tohoto skriptu - jediny zdroj pravdy je generator; zaklad
# ({{BASE}}: pwe-base pro web bez databaze, pwe-${PWE_PROFILE} pro web s databazi) doplni stejna funkce jako
# v generatoru (PWE::ToolEnv::dockerfile_base). Vraci polozku jako dockerfile_from(); undef, kdyz generator
# neni k dispozici, profil neni znamy nebo sablona nema prave jeden FROM.
sub template_from {
    my ($profile) = @_;
    my $base = eval { dockerfile_base($profile) };
    return undef unless (defined($base));
    my $src = slurp("$FindBin::Bin/new-webapp.pl");
    my ($tpl) = $src =~ /^sub gen_dockerfile\b.*?<<'DOCKER'[^\n]*\n(.*?)^DOCKER$/ms;
    return undef unless (defined($tpl));
    $tpl =~ s/\{\{BASE\}\}/$base/g;
    my @from = dockerfile_from(dockerfile_instructions($tpl));
    return (@from == 1) ? $from[0] : undef;
}

# Polozky korene enginu (PWE/<polozka>), ktere Dockerfile kopiruje z kontextu sestaveni: zdroje instrukci
# COPY bez --from (zdroj PWE/<polozka>; zastupne znaky * a ? v nazvu polozky; zdroj PWE nebo PWE/ = cely
# adresar enginu). Dostane instrukce (dockerfile_instructions) a seznam polozek enginu, vraci hash
# { polozka => 1 } tech, ktere Dockerfile kopiruje.
sub dockerfile_engine_copies {
    my ($ins, @entries) = @_;
    my %copied;
    foreach my $copy ($ins =~ /^COPY[ \t]+([^\n]+)$/mig) {
        my @words = split(' ', $copy);
        next if (grep { /^--from=/i } @words);
        @words = grep { !/^--/ } @words;
        pop(@words);    # posledni slovo je cil
        foreach my $source (@words) {
            $source =~ s{^\./}{};
            if ($source =~ m{^PWE/?\.?$}) { $copied{$_} = 1 foreach (@entries); next; }
            next unless ($source =~ m{^PWE/([^/]+)/?$});
            my $glob = join('', map { $_ eq '*' ? '.*' : $_ eq '?' ? '.' : quotemeta($_) } split(/([*?])/, $1));
            foreach my $entry (@entries) { $copied{$entry} = 1 if ($entry =~ /\A$glob\z/); }
        }
    }
    return \%copied;
}

# Dockerfile webu (jen varovani, web ho mit nemusi). Sablona generatoru: jediny FROM = zavislostni image
# BEZ enginu (pwe-base pro web bez databaze, pwe-<profil> pro web s databazi; tagy jen <verze> a latest),
# engine se kopiruje z kontextu sestaveni (COPY PWE/<polozka> pro kazdou polozku korene enginu krome t,
# docker a tools), entrypoint se dedi ze zakladniho image. Varuje se na:
#   - zbytky prvniho usporadani image: image pwe (jen engine) jako dalsi FROM, ARG PWE_ENGINE_TAG,
#     COPY --from=engine,
#   - zbytky usporadani, kde engine obsahoval zakladni image pwe-<profil>: mazani vzoroveho webu (RUN rm -rf
#     /PWE/webapps/example...), kontrola enginu v zakladu (RUN test -f /PWE/PWE/pwe.fcgi - nad dnesnim
#     zakladem by sestaveni skoncilo chybou), zaklad pwe-static (image byl zrusen),
#   - polozku enginu, kterou Dockerfile nekopiruje (starsi sablona, nebo polozka pribyla s novou verzi
#     enginu) - image by ji neobsahoval,
#   - vychozi PWE_IMAGE_TAG jiny nez latest nebo verze X.Y.Z (tag podle vetve uz nikdo neaktualizuje),
#     vlastni ENTRYPOINT / entrypoint.sh (dedi se ze zakladniho image),
#   - radek FROM vysledneho image (posledni FROM), ktery se lisi od sablony generatoru,
#   - Dockerfile pro web bez databaze (PWE_PROFILE=static, zaklad pwe-base) u webu s konfiguraci databaze.
# Vlastni upravy Dockerfile (dalsi balicky, RUN, COPY) se nehlasi.
sub check_dockerfile {
    my $file = "$APP/Dockerfile";
    unless (-f $file) {
        ok_("web nema Dockerfile (image webu se nestavi)");
        return;
    }
    my $ins  = dockerfile_instructions(slurp($file));
    my @from = dockerfile_from($ins);

    # profil webu: z Dockerfile (vychozi hodnota ARG PWE_PROFILE), jinak ze symlinku conf/database.conf,
    # jinak podle konfiguraci databaze v conf/ (zadna = web bez databaze)
    my ($profile) = $ins =~ /^ARG[ \t]+PWE_PROFILE=["']?(\w+)/mi;
    if (!defined($profile) and -l "$APP/conf/database.conf") { ($profile) = (readlink("$APP/conf/database.conf") || '') =~ /^(\w+)\.conf$/; }
    my $guessed = 0;
    if (!defined($profile)) {
        my @db_confs = grep { -f "$APP/conf/$_.conf" } qw(mariadb mysql postgres);
        $profile = @db_confs ? $db_confs[0] : 'static';
        $guessed = scalar(@db_confs);
    }

    # jak web vygenerovat znovu
    my $db = '';
    if    ($guessed)                                   { $db = ' --db <mariadb|mysql|postgres>'; }
    elsif ($profile =~ /^(?:mariadb|mysql|postgres)$/) { $db = " --db $profile"; }
    my $regen = "PWE/tools/new-webapp.pl $NAME$db --dir <docasny adresar> a prevezmi z nej Dockerfile (vlastni upravy prenes rucne)";

    my @old;
    my $is_pwe = sub { return ($_[0] =~ m{(?:^|/)pwe(?:[:@]|$)}) ? 1 : 0; };
    my %engine_stage = map { $_->[1] => 1 } grep { length($_->[1]) and $is_pwe->($_->[0]) } @from;
    $engine_stage{'engine'} = 1 if (grep { lc($_->[1]) eq 'engine' } @from);
    if (grep { $is_pwe->($_->[0]) } @from) { push(@old, scalar(@from) . 'x FROM - image pwe jako zdroj enginu'); }
    push(@old, 'ARG PWE_ENGINE_TAG') if ($ins =~ /\bPWE_ENGINE_TAG\b/);
    if (grep { my $s = quotemeta($_); $ins =~ /^COPY[ \t]+(?:--\S+[ \t]+)*?--from=$s(?:[ \t]|$)/mi } keys %engine_stage) { push(@old, 'COPY --from=engine'); }
    elsif ($ins =~ m{^COPY[ \t]+(?:--\S+[ \t]+)*?--from=\S*/pwe[:@]}mi) { push(@old, 'COPY --from=<image pwe>'); }

    # zaklad vysledneho image s dosazenym vychozim profilem (FROM .../pwe-${PWE_PROFILE}:... s profilem static)
    my $removed_base = 0;
    if (@from) {
        (my $resolved = $from[-1]->[0]) =~ s/\$PWE_PROFILE\b/$profile/g;
        $removed_base = 1 if ($resolved =~ m{(?:^|/)pwe-static(?:[:@]|$)});    # zruseny image profilu static
    }
    push(@old, 'zaklad pwe-static - image byl zrusen') if ($removed_base);
    push(@old, 'RUN test -f /PWE/PWE/pwe.fcgi - kontrola enginu v zakladnim image') if ($ins =~ m{^RUN[ \t]+test[ \t]+-f[ \t]+/PWE/PWE/pwe\.fcgi\b}mi);
    push(@old, 'RUN rm vzoroveho webu ze zakladniho image') if ($ins =~ m{^RUN[ \t][^\n]*\brm[ \t][^\n]*/PWE/webapps/example(?:-db)?\.web\b}mi);

    # engine z kontextu sestaveni: kazda polozka korene enginu (krome t, docker a tools) musi mit svuj COPY
    my @entries = eval { engine_image_entries($ROOT) };
    my $copied  = dockerfile_engine_copies($ins, @entries);
    my @missing = grep { !$copied->{$_} } @entries;
    if (@entries and @missing == @entries) { push(@old, 'engine se nekopiruje z kontextu sestaveni (zadne COPY PWE/...)'); }
    elsif (@missing)                       { push(@old, 'chybi COPY polozek enginu: ' . join(', ', map { "PWE/$_" } @missing)); }

    # polozky enginu, ktere do image webu nepatri (t, docker, tools) - sablona z prvniho vydani 2.2.1 kopirovala PWE/tools
    my %not_in_image = map { $_ => 1 } engine_image_excludes();
    my %extra;
    foreach my $copy ($ins =~ /^COPY[ \t]+([^\n]+)$/mig) {
        my @words = split(' ', $copy);
        next if (grep { /^--from=/i } @words);
        @words = grep { !/^--/ } @words;
        pop(@words);
        foreach my $source (@words) { $source =~ s{^\./}{}; $extra{"PWE/$1"} = 1 if ($source =~ m{^PWE/([^/]+)(?:/|$)} and $not_in_image{$1}); }
    }
    push(@old, 'COPY polozek enginu, ktere do image webu nepatri: ' . join(', ', sort keys %extra)) if (%extra);

    my ($default_tag) = $ins =~ /^ARG[ \t]+PWE_IMAGE_TAG=["']?([^"'\s]+)/mi;
    if (defined($default_tag) and $default_tag !~ /^(?:latest|\d+\.\d+\.\d+)$/) { push(@old, "vychozi PWE_IMAGE_TAG=$default_tag"); }
    if ($ins =~ /^ENTRYPOINT\b/mi or $ins =~ /entrypoint\.sh/ or -e "$APP/entrypoint.sh") { push(@old, 'vlastni ENTRYPOINT / entrypoint.sh'); }
    if (@old) {
        warn_("Dockerfile je ze stare sablony (" . join('; ', @old) . "): image webu se stavi nad zavislostnim image BEZ enginu "
            . "(pwe-base pro web bez databaze, pwe-<profil> pro web s databazi; tagy jen <verze> a latest), engine kopiruje z kontextu sestaveni "
            . "(adresar PWE/ repozitare) a entrypoint dedi ze zakladniho image. Image tohoto Dockerfile by se nesestavil nebo by neobsahoval "
            . "aktualni engine. Vygeneruj novy: $regen");
    }

    # Dockerfile pro web bez databaze u webu, ktery konfiguraci databaze ma: zaklad pwe-base nema ovladace a
    # profil static databazi nezapina - image webu by bezel bez databaze (web s databazi ma jinou sablonu)
    my @db_confs = grep { -f "$APP/conf/$_.conf" } qw(mariadb mysql postgres);
    if ($profile eq 'static' and @db_confs) {
        warn_("Dockerfile je pro web bez databaze (PWE_PROFILE=static, zaklad pwe-base nema ovladace databaze), ale web ma " . join(', ', map { "conf/$_.conf" } @db_confs)
            . " - image webu pobezi bez databaze. Web s databazi: PWE/tools/new-webapp.pl $NAME --db <mariadb|mysql|postgres> --dir <docasny adresar> a prevezmi z nej Dockerfile (vlastni upravy prenes rucne)");
    }

    # image webu ma byt vzdy v provoznim rezimu: sablona zapeka PWE_CONF_pwe_development=0 (starsi sablony ne -
    # image pak bezi v rezimu z conf/web.conf, ktery byval 1 = skupina admin pro kazdeho navstevnika)
    if ($ins =~ /\bPWE_CONF_pwe_home=/ and $ins !~ /\bPWE_CONF_pwe_development=["']?0\b/) {
        warn_("vyvojovy rezim v image: Dockerfile nenastavuje ENV PWE_CONF_pwe_development=0 - image webu pobezi v rezimu z conf/web.conf "
            . "(pwe.development; vyvojovy rezim dava u vygenerovane sluzby UserAccount skupinu admin kazdemu navstevnikovi). "
            . "Dopln do instrukce ENV radek PWE_CONF_pwe_development=0, nebo prevezmi novy Dockerfile: $regen");
    }

    # image webu nema bezet jako root: sablona konci instrukci USER 10001:10001 (starsi sablony ji nemaji)
    if ($ins =~ /\bPWE_CONF_pwe_home=/) {
        my @users = ($ins =~ /^USER[ \t]+(\S+)/mig);
        my ($uid) = (@users ? split(/:/, $users[-1]) : ());
        if (!@users or $uid =~ /\A(?:0|root)\z/) {
            warn_("image webu bezi jako root: Dockerfile " . (@users ? "konci instrukci USER $users[-1]" : "nema instrukci USER") . " - proces enginu pak smi prepsat kod enginu i webu. "
                . "Sablona generatoru dava pracovni adresare (ramdisk, sessions, uploadfile, log) uid 10001 a konci instrukci USER 10001:10001; "
                . "prevezmi novy Dockerfile: $regen");
        }
    }

    my $want = template_from($profile);
    if (!@from) {
        warn_("Dockerfile nema instrukci FROM - image webu ma vychazet ze zavislostniho image (pwe-base pro web bez databaze, pwe-<profil> pro web s databazi). Sablona: $regen");
    }
    elsif ($removed_base) {
        # zruseny zaklad pwe-static uz hlasi varovani o stare sablone
    }
    elsif (defined($want) and $from[-1]->[0] ne $want->[0]) {
        warn_("Dockerfile: radek FROM vysledneho image (FROM $from[-1]->[2]) se lisi od sablony generatoru (FROM $want->[2]) - "
            . "image webu ma vychazet ze zavislostniho image: pwe-base pro web bez databaze, pwe-<profil> pro web s databazi. Sablona: $regen");
    }
    elsif (!@old) {
        ok_("Dockerfile: FROM a kopie enginu podle sablony generatoru" . (defined($want) ? '' : ' (sablona neni k dispozici, radek FROM se nesrovnava)'), 1);
    }
    return;
}

# Vlastni sablony webu (*.html, *.tmpl): adresare modulu (Pages, Sites, Services, Entities) a vlastni templates/.
# Symlinky (sdilene moduly enginu v puvodnim rezimu) se neprochazeji. Vraci serazene cesty relativni k webu.
sub own_templates {
    my @found;
    my %seen;
    foreach my $d ((map { $dir{$_} } qw(pages sites services entities)), 'templates') {
        (my $rel = $d) =~ s{/+$}{};
        next if ($seen{$rel}++ or !-d "$APP/$rel" or -l "$APP/$rel");
        File::Find::find({no_chdir => 1, wanted => sub {
            if (-l $_) { $File::Find::prune = 1 if (-d $_); return; }
            push(@found, substr($_, length($APP) + 1)) if (-f $_ and $_ =~ /\.(?:html|tmpl)\z/ and $_ !~ m{/rb(?:_\w+)?\.tmpl\z});
        }}, "$APP/$rel");
    }
    return sort @found;
}

# Formulare <form ... method="post"> v textu sablony, ktere nenesou token proti CSRF. Formular = od znacky
# <form> po </form> (nebo konec souboru); token = vlozeni templates/csrf.html nebo pole / promenna csrf_token.
# Nehlasi se: metoda z promenne (method="[% ... %]" - nelze urcit) a akce na cizi adresu (http://, https://, //).
# Direktivy Template Toolkit uvnitr znacky (podminene atributy) nevadi.
# Vraci cisla radku.
sub forms_without_csrf {
    my ($text) = @_;
    my @lines;
    while ($text =~ /<form\b((?:\[%.*?%\]|[^>])*)>/gis) {
        my ($attr, $start, $end) = ($1, $-[0], $+[0]);
        next unless ($attr =~ /\bmethod\s*=\s*(["']?)\s*post\s*\1(?:\s|\z|\/)/i);
        next if ($attr =~ m{\baction\s*=\s*["']?\s*(?:https?:)?//}i);
        my $close = index(lc($text), '</form', $end);
        my $body  = ($close >= 0) ? substr($text, $end, $close - $end) : substr($text, $end);
        next if ($body =~ m{templates/csrf\.html|csrf_token});
        push(@lines, 1 + (substr($text, 0, $start) =~ tr/\n//));
    }
    return @lines;
}

# Casti nazvu parametru, ktere Libs::Log::mask v logu nahrazuje *** (shodne s @MASK_DEFAULT v Libs/Log.pm).
sub mask_default { return ('pass', 'pwd', 'heslo', 'secret', 'token', 'csrf', 'authpw', 'api_?key', 'cookie', 'authorization'); }

# Regularni vyraz nazvu parametru, jejichz hodnotu log maskuje: vychozi seznam + conf log.mask_params.
sub mask_pattern {
    my @parts = mask_default();
    my $extra = ((ref($conf->{'log'}) eq 'HASH') ? $conf->{'log'}->{'mask_params'} : undef);
    foreach my $part (ref($extra) eq 'ARRAY' ? @{$extra} : (defined($extra) ? split(/\s*,\s*/, $extra) : ())) {
        next unless (defined($part) and !ref($part) and length($part));
        push(@parts, $part) if (eval { qr/$part/; 1 });
    }
    my $alt = join('|', @parts);
    return qr/(?:$alt)/i;
}

# Pole typu heslo v textu sablony: znacka <input type="password" name="..."> a pole sablony
# templates/form_field.html (field={ name='...' type='password' }). Nazev slozeny direktivou se nehlasi.
# Vraci dvojice [cislo radku, nazev].
sub password_fields {
    my ($text) = @_;
    my @found;
    while ($text =~ /<input\b((?:\[%.*?%\]|[^>])*)>/gis) {
        my ($attr, $start) = ($1, $-[0]);
        next unless ($attr =~ /\btype\s*=\s*(["']?)password\1(?:\s|\z|\/)/i);
        next unless ($attr =~ /\bname\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))/i);
        my $name = (defined($1) ? $1 : (defined($2) ? $2 : $3));
        push(@found, [1 + (substr($text, 0, $start) =~ tr/\n//), $name]);
    }
    while ($text =~ /\bfield\s*=\s*\{([^{}]*)\}/gs) {
        my ($attr, $start) = ($1, $-[0]);
        next unless ($attr =~ /\btype\s*=\s*(["'])password\1/i);
        next unless ($attr =~ /\bname\s*=\s*(?:"([^"]*)"|'([^']*)')/);
        push(@found, [1 + (substr($text, 0, $start) =~ tr/\n//), (defined($1) ? $1 : $2)]);
    }
    return grep { $_->[1] =~ /\A[A-Za-z0-9_.\-\[\]]+\z/ } @found;
}

# Kontrola vlastnich sablon webu (staticka): formulare bez tokenu proti CSRF (varovani), pole hesla s nazvem,
# ktery log nemaskuje (varovani), a hlavicka vzhledu bez templates/meta.html (jen informace - pwe.js si token
# pro AJAX umi vzit i z pole csrf_token na strance).
sub check_templates {
    my @templates = own_templates();
    my (@forms, @heads, @secrets);
    my $mask = mask_pattern();
    foreach my $rel (@templates) {
        my $text = slurp("$APP/$rel");
        push(@forms, map { "$rel:$_" } forms_without_csrf($text));
        push(@secrets, map { "$rel:$_->[0] ($_->[1])" } grep { $_->[1] !~ $mask } password_fields($text));
        (my $plain = $text) =~ s/\[%\s*#.*?%\]//gs;    # komentare sablon
        push(@heads, $rel) if ($plain =~ /<head\b/i and $plain !~ m{templates/meta\.html|name\s*=\s*["']csrf-token["']});
    }
    if (@forms) {
        my @show = @forms[0 .. ($#forms > 9 ? 9 : $#forms)];
        warn_("formular s method=\"post\" bez tokenu proti CSRF: " . join(', ', @show) . (@forms > @show ? ' a dalsich ' . (@forms - @show) : '')
            . " - vloz do formulare [% INCLUDE templates/csrf.html %]; s http.csrf_check => 1 engine odeslani bez tokenu odmitne (403)");
    } else {
        ok_("sablony: " . scalar(@templates) . " souboru, zadny formular s method=\"post\" bez tokenu proti CSRF", 1);
    }
    if (@secrets) {
        my @show = @secrets[0 .. ($#secrets > 9 ? 9 : $#secrets)];
        warn_("pole hesla s nazvem, ktery log nemaskuje: " . join(', ', @show) . (@secrets > @show ? ' a dalsich ' . (@secrets - @show) : '')
            . " - pri chybe validace se jeho hodnota zapise do logu; pojmenuj pole tak, aby nazev obsahoval napr. 'password' nebo 'heslo', nebo nazev dopln do log.mask_params");
    }
    foreach my $rel (@heads) {
        info_("$rel: hlavicka dokumentu nevklada [% INCLUDE templates/meta.html %] (popis, canonical a token csrf-token, ktery pwe.js posila s AJAX requesty) - neni to chyba");
    }
    check_csp_inline(\@templates);
    return;
}

# Vraci 1, kdyz politika CSP $csp nedovoluje kod vlozeny do stranky: smernice <druh>-src (bez ni
# default-src) nema 'unsafe-inline', nebo ho rusi nonce, hash ci 'strict-dynamic'
# (stejne pravidlo jako Libs::Web::cspStrict). $druh je 'script' nebo 'style'.
sub csp_strict {
    my ($csp, $kind) = @_;
    my %directive;
    foreach my $part (split(/;/, ((defined($csp) and !ref($csp)) ? lc($csp) : ''))) {
        my ($name, @sources) = split(' ', $part);
        $directive{$name} = \@sources if (defined($name) and !exists($directive{$name}));
    }
    my $sources = ($directive{"$kind-src"} || $directive{'default-src'}) or return 0;
    return 1 unless (grep { $_ eq "'unsafe-inline'" } @{$sources});
    return (grep { /\A'(?:nonce-|sha(?:256|384|512)-|strict-dynamic'\z)/ } @{$sources}) ? 1 : 0;
}

# Radky sablony s kodem vlozenym do stranky: [ cislo radku, popis ]. $druh 'script': element script
# bez src (datovy blok application/json a odlozeny skript text/plain se nepocitaji), atribut on*=,
# adresa javascript: a vyraz JavaScriptu v src/dst sablony templates/href.tmpl, ktery nejde prevest
# na selektor; 'style': element style a atribut style.
sub inline_code {
    my ($text, $kind) = @_;
    $text =~ s/(\[%\s*#.*?%\])/my $c = $1; $c =~ s{[^\n]}{ }g; $c/ges;    # komentare sablon (radky zustavaji)
    my (@found, $line);
    foreach my $row (split(/\n/, $text)) {
        $line++;
        if ($kind eq 'style') {
            push(@found, [$line, 'element <style>'])  if ($row =~ /<style\b/i);
            push(@found, [$line, 'atribut style'])    if ($row =~ /\sstyle\s*=\s*["']/i);
            next;
        }
        while ($row =~ /<script\b([^>]*)>/gi) {
            my $attr = $1;
            next if ($attr =~ /\bsrc\s*=/i or $attr =~ m{\btype\s*=\s*["']?(?:application/(?:ld\+)?json|text/plain)}i);
            push(@found, [$line, 'element <script> bez src']);
        }
        push(@found, [$line, "atribut $1"])       if ($row =~ /\s(on[a-z]+)\s*=\s*["']/i);
        push(@found, [$line, 'adresa javascript:']) if ($row =~ /(?:href|src|action)\s*=\s*["']\s*javascript:/i);
        if ($row =~ m{templates/href\.tmpl}) {
            while ($row =~ /\b(?:src|dst)\s*=\s*(?:"((?:\\.|[^"\\])*)"|'((?:\\.|[^'\\])*)')/g) {
                my $value = defined($1) ? $1 : $2;
                $value =~ s/\\(.)/$1/g;
                next unless ($value =~ /\A\s*(?:\$|jQuery\b|this\b)/);
                next if ($value =~ /\A\s*(?:\$|jQuery)\s*\(\s*(?:"[^"]+"|'[^']+')\s*\)\s*\z/);
                push(@found, [$line, 'vyraz JavaScriptu v src/dst sablony href.tmpl']);
            }
        }
    }
    return @found;
}

# Kod vlozeny do stranky ve vlastnich sablonach webu, ktery politika http.csp nespusti (varovani).
sub check_csp_inline {
    my ($templates) = @_;

    my $csp = $conf->{'http'}->{'csp'};
    return unless (defined($csp) and !ref($csp) and length($csp));

    my %hint = (
        'script' => "politika http.csp skript ve strance nespusti. Pouzij atributy data-pwe-* (pwe.js), datovy blok "
            . "<script type=\"application/json\"> a skript v souboru (static/js/)",
        'style' => "politika http.csp styl ve strance nepouzije. Presun ho do tridy v souboru stylu (static/css/site.css)",
    );
    foreach my $kind ('script', 'style') {
        next unless (csp_strict($csp, $kind));
        my (@hits, $count);
        foreach my $rel (@{$templates}) {
            my @found = inline_code(slurp("$APP/$rel"), $kind) or next;
            $count += scalar(@found);
            push(@hits, "$rel:$found[0]->[0] ($found[0]->[1])");
        }
        if (@hits) {
            my @show = @hits[0 .. ($#hits > 9 ? 9 : $#hits)];
            warn_((($kind eq 'script') ? 'skript' : 'styl') . " vlozeny do stranky: " . join(', ', @show)
                . (@hits > @show ? ' a dalsich ' . (@hits - @show) . ' souboru' : '') . " - celkem $count mist; $hint{$kind}");
        } else {
            ok_("http.csp: zadny " . (($kind eq 'script') ? 'skript' : 'styl') . " vlozeny do stranky (" . scalar(@{$templates}) . " sablon)", 1);
        }
    }
    return;
}

# Hezke adresy (http.routes): zapis cesty, existujici stranka, dve cesty stejneho tvaru a layout
# s odkazy na soubory relativne k adrese stranky (ze zanorene cesty by vedly jinam).
sub check_routes {
    my ($conf, $dir, $core_allowed) = @_;

    return unless (exists($conf->{'http'}->{'routes'}));
    my $routes = $conf->{'http'}->{'routes'};
    if (ref($routes) ne 'ARRAY') {
        fail_("http.routes musi byt pole hashu { path => '/clanek/:slug', page => 'clanek', func => 'detail' }");
        return;
    }
    return unless (@{$routes});

    my (%shape, $number, $valid);
    foreach my $route (@{$routes}) {
        $number++;
        my ($path, $page, $func) = ((ref($route) eq 'HASH') ? @{$route}{qw(path page func)} : ());
        $func = ($conf->{'pwe'}->{'default_func'} || 'default') unless (defined($func) and !ref($func) and length($func));
        my $label = "http.routes c. $number" . ((defined($path) and !ref($path)) ? " ($path)" : '');

        my $error = route_error($path, $page, $func);
        if ($error) {
            fail_("$label: $error - engine zaznam preskoci");
            next;
        }
        $valid++;

        my $own  = (-f "$APP/$dir->{'pages'}/$page/$page.pm");
        my $core = (-f "$ROOT/Pages/$page/$page.pm" and (!defined($core_allowed->{'pages'}) or $core_allowed->{'pages'}->{$page}));
        fail_("$label: stranka '$page' neexistuje ($dir->{'pages'}/$page/$page.pm) ani neni v pwe.core_pages") unless ($own or $core);

        # tvar cesty: pevne casti doslova, pojmenovane jako ":"; nepovinna posledni cast dava dva tvary
        (my $full = $path) =~ s{/\z}{};
        my @shapes = ($full);
        push(@shapes, $1) if ($full =~ m{\A(.+)/:[A-Za-z0-9_]+\?\z});
        foreach my $shape (@shapes) {
            $shape =~ s{:[A-Za-z0-9_]+\??}{:}g;
            if (defined($shape{$shape})) { warn_("$label: adrese tohoto tvaru odpovida uz zaznam c. $shape{$shape} - plati prvni v poradi"); }
            else                         { $shape{$shape} = $number; }
        }
    }
    return unless ($valid);
    ok_("http.routes: $valid cest", 1);

    # layout: soubory odkazovane relativne k adrese stranky
    foreach my $file (sort glob("$APP/$dir->{'sites'}/*/*.html")) {
        my $text = slurp($file);
        next if ($text =~ /<base\s[^>]*href=/i);
        my $line = 0;
        foreach my $row (split(/\n/, $text)) {
            $line++;
            next unless ($row =~ /\b(?:href|src)="(?:assets|static|uploadfile)\//);
            (my $rel = $file) =~ s{\A\Q$APP\E/?}{};
            warn_("$rel:$line odkazuje soubor relativne k adrese stranky - z hezke adresy (/clanek/abc) povede jinam. "
                . "Pis odkazy od korene webu: href=\"[% web_root | html %]assets/...\"");
            last;
        }
    }
    return;
}

# Chyba zapisu jedne cesty z http.routes (stejna pravidla jako Libs::Web::routes), nebo undef.
sub route_error {
    my ($path, $page, $func) = @_;

    return "path musi zacinat lomitkem a mit aspon jednu cast" unless (defined($path) and !ref($path) and $path =~ m{\A/[^/]} and length($path) <= 255);
    return "page neni nazev stranky" unless (defined($page) and !ref($page) and $page =~ /\A[A-Za-z][A-Za-z0-9_]*\z/);
    return "func neni nazev akce"    unless ($func =~ /\A[A-Za-z][A-Za-z0-9_]*\z/);

    my @parts = split(m{/}, substr($path, 1), -1);
    pop(@parts) if (@parts > 1 and $parts[-1] eq '');
    my %seen;
    foreach my $i (0 .. $#parts) {
        my $part = $parts[$i];
        if ($part =~ /\A:([A-Za-z][A-Za-z0-9_]{0,31})(\?)?\z/) {
            my ($name, $opt) = ($1, $2);
            return "parametr se nesmi jmenovat $name"      if ($name eq 'page' or $name eq 'func');
            return "parametr $name je v ceste dvakrat"     if ($seen{$name}++);
            return "nepovinna smi byt jen posledni cast"   if ($opt and $i != $#parts);
        } elsif (!($part =~ /\A[^:?#%\\\s\x00-\x1f\x7f]+\z/ and $part ne '.' and $part ne '..')) {
            return "neplatna cast cesty '$part'";
        }
    }
    return undef;
}

sub core_version { open(my $fh, '<', "$ROOT/VERSION") or return undef; my $l = <$fh>; close($fh); return undef unless (defined($l)); $l =~ s/^\s+|\s+$//g; return (length($l) ? $l : undef); }
sub cmp_version { my ($have, $want) = @_; my @h = split(/\./, $have); my @w = split(/\./, $want); foreach my $i (0 .. $#w) { my $a = ($h[$i] || 0); my $b = ($w[$i] || 0); return ($a <=> $b) if ($a != $b); } return 0; }
sub slurp { my ($f) = @_; open(my $fh, '<', $f) or return ''; local $/; my $s = <$fh>; close($fh); return (defined($s) ? $s : ''); }
sub indent { my ($s) = @_; $s =~ s/^/      /mg; return $s; }
sub tail { my ($s, $n) = @_; $n ||= 15; my @l = split(/\n/, ($s || '')); @l = @l[-$n .. -1] if (@l > $n); return join("\n", @l); }
