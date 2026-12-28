#!/usr/bin/env perl

=head1 NAME

PWE/tools/new-webapp.pl - vytvori kostru noveho webu (webappu) nad enginem PWE

=head1 POUZITI

    Spousti se z korene repozitare (PWE/ je adresar enginu):

    PWE/tools/new-webapp.pl <nazev> [volby]                  (make new WEB=<nazev> ARGS='...')

    PWE/tools/new-webapp.pl mujweb.web                       # web bez databaze (opts v souborech)
    PWE/tools/new-webapp.pl eshop.web --db mariadb           # web s databazi (Session, DBTable z enginu)
    PWE/tools/new-webapp.pl mujweb.web --title "Muj web" --lang CZE,EN,DE

    Volby:
      --db none|mariadb|mysql|postgres   varianta s databazi (vychozi none). Vytvori conf/<driver>.conf
                                         a conf/<driver>.dbversion pro vsechny tri drivery, symlink
                                         conf/database.conf na zvoleny a povoli sluzby Session a DBTable
                                         a entitu Session z enginu (pwe.core_services, pwe.core_entities)
      --title "Nazev webu"               titulek webu (http.title/name), vychozi = nazev webappu
      --lang CZE,EN                      jazyky (http.languages), prvni je vychozi (rb.tmpl)
      --accounts                         ucty uzivatelu z enginu (jen s --db): stranka account (prihlaseni,
                                         registrace s potvrzenim e-mailu, zapomenute heslo, zmena hesla),
                                         sluzby Accounts a Email a entity Account a MailQueue v pwe.core_*,
                                         sekce accounts v conf/web.conf, kroky migrace s tabulkami
                                         mailqueue a account a se sloupcem session.uid, sluzba UserAccount
                                         napojena na prihlaseny ucet a polozka menu Ucet
      --dir <cesta>                      vytvorit webapp v teto ceste misto webapps/<nazev> (cesta
                                         k adresari; relativni se bere od aktualniho adresare)
      --force                            existujici adresar nevadi, generovane soubory se prepisou
      --help

    Skript pouziva jen jadro Perlu, bezi na hostiteli i v kontejneru. Vysledek je adresar
    webapps/<nazev>/ BEZ symlinku na engine: obsahuje jen vlastni moduly (Pages/default,
    Sites/Default, Services/UserAccount), conf/, static/ a Dockerfile. Vse ostatni (Libs,
    templates, assets, sdilene stranky css/errorPage/systemPage, sluzby Session/
    DBTable, ...) bere engine ze sveho adresare PWE/ (koren enginu = pwe.core) podle seznamu
    pwe.core_* v conf/web.conf. Dalsi kroky vypise na konci.

    Vychozi hodnoty jsou bezpecne pro provoz - co potrebuje vyvoj, se zapina vyslovne:
      - pwe.development => 0 (zadny vypis dat sablon, nikdo nedostava skupinu admin). Pro vyvoj:
        PWE_CONF_pwe_development=1 v conf/local.env (cte ho vyvojovy stack), nebo zmena v conf/web.conf;
        Dockerfile webu ma zapecene PWE_CONF_pwe_development=0, takze image je vzdy v provoznim rezimu,
      - nahravani souboru vypnute (pwe.cgi_disableupload => 1) a telo requestu nejvyse 1 MB
        (pwe.cgi_maxfilesize); adresar uploadfile/ engine neserviruje ani nevypisuje,
      - ochrana proti CSRF (http.csrf_check => 1: formular s method="POST" potrebuje
        [% INCLUDE templates/csrf.html %], AJAX z pwe.js bere token z templates/meta.html v hlavicce
        layoutu), cookie session HttpOnly + SameSite=Lax + Secure pri HTTPS (http.cookie_*),
        bezpecnostni hlavicky (http.security_headers), jen metody GET/HEAD/POST/OPTIONS
        (http.allowed_methods), prisna validace (pwe.strict_validation, pwe.utf8_check), staticke
        soubory bez session (pwe.static_session => 0), health endpoint /healthz (pwe.health_path),
        opts soubory s expiraci a uklidem a bez parametru requestu (pwe.opts_save_last => 0).
        Promenna prostredi PWE_CONF_<sekce>_<klic> prepise jen klic, ktery v conf/web.conf je -
        proto sablona tyto klice uvadi vsechny,
      - .htaccess (Apache) povoluje jen assets/, static/, uploadfile/, favicon.ico a robots.txt,
      - .gitignore pro vlastni repozitar webu (docasna data, conf/local.env, soukrome klice).

    Dockerfile webu ma pro vsechny weby stejnou sablonu (lisi se nazvem webu, profilem PWE_PROFILE
    a zakladem: --db mariadb|mysql|postgres, bez databaze static). Image webu = zavislostni image
    + engine + web:
      - FROM ghcr.io/kukam/pwe-base (web bez databaze) nebo ghcr.io/kukam/pwe-<profil> (web
        s databazi) - jen knihovny, ovladac databaze a entrypoint; kod enginu v nich neni,
      - engine se kopiruje z kontextu sestaveni (adresar PWE/ repozitare bez PWE/t, PWE/docker a PWE/tools)
        do /PWE/PWE,
      - web z webapps/<web> do /PWE/webapps/<web>.
    Sestavuje se proto vzdy z korene repozitare enginu:
      docker build -f webapps/<web>/Dockerfile [--build-arg PWE_IMAGE_TAG=<verze>] -t <nazev> .
    Vlastni entrypoint.sh web nema: image webu dedi ENTRYPOINT ze zakladniho image (zdroj
    PWE/docker/entrypoint.sh).

    Existujici web s Dockerfile ze starsi sablony (engine ze zruseneho image pwe nebo ze zakladniho
    image pwe-<profil>, zruseny zaklad pwe-static): PWE/tools/check-webapp.pl (make check) na nej upozorni. Novy
    Dockerfile ziskas tak, ze web vygenerujes znovu jinam (--dir <docasny adresar>, stejny nazev
    a --db) a prevezmes z vysledku jen Dockerfile; vlastni upravy prenes rucne.

=cut

use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/lib";
use Getopt::Long qw(GetOptions);
use File::Path qw(make_path);
use File::Spec;
use PWE::ToolEnv qw(core_root repo_root resolve_webapp webapp_name write_file symlink_rel profile_image dockerfile_base);

my %opt = ('db' => 'none', 'lang' => 'CZE,EN');
GetOptions(\%opt, 'db=s', 'title=s', 'lang=s', 'accounts', 'dir=s', 'force', 'help|h') or usage(1);
usage(0) if ($opt{'help'});

my $name = shift(@ARGV);
usage(1) unless (defined($name));
die "Nazev webappu smi obsahovat jen pismena, cislice, tecku, pomlcku a podtrzitko: '$name'\n" unless ($name =~ /^[A-Za-z0-9][A-Za-z0-9._-]*$/);
die "Neznamy driver --db '$opt{'db'}' (none|mariadb|mysql|postgres)\n" unless ($opt{'db'} =~ /^(none|mariadb|mysql|postgres)$/);

my $ROOT  = core_root();                                                  # koren enginu (adresar PWE/ v repozitari)
my $REPO  = repo_root();                                                  # koren repozitare (webapps/, docker-compose.yml)
my $APP   = ((defined($opt{'dir'}) and length($opt{'dir'})) ? File::Spec->rel2abs($opt{'dir'}) : "$REPO/webapps/$name");    # --dir je vzdy cesta, ne nazev webu
$APP =~ s{/+$}{};
my $DB    = ($opt{'db'} eq 'none' ? undef : $opt{'db'});
die "Volba --accounts potrebuje databazi (--db mariadb|mysql|postgres): ucty jsou v tabulce account\n" if ($opt{'accounts'} and !$DB);
my $TITLE = (defined($opt{'title'}) and length($opt{'title'})) ? $opt{'title'} : $name;
# Jazyky se zapisuji do conf/web.conf (retezce Perlu) a do nazvu souboru rb_<LANG>.tmpl: jen velka pismena,
# cislice a podtrzitko (napr. CZE, EN, PT_BR) - nic, co by Perl v retezci interpoloval nebo co by zmenilo cestu.
(my $lang_opt = $opt{'lang'}) =~ s/^\s+|\s+$//g;
my @LANGS = grep { length } map { uc } split(/\s*,\s*/, $lang_opt);
@LANGS = ('CZE') unless (@LANGS);
foreach my $l (@LANGS) {
    die "Neplatny jazyk --lang '$l' (jen pismena, cislice a podtrzitko, 2-8 znaku, napr. CZE,EN)\n" unless ($l =~ /\A[A-Z][A-Z0-9_]{1,7}\z/);
}

if (-e $APP and !$opt{'force'}) {
    die "Adresar $APP uz existuje (pouzij --force pro prepsani generovanych souboru).\n";
}

my @created;

# ---------------------------------------------------------------------------------------------
# CO SI WEB BERE Z ENGINU (zapisuje se do conf/web.conf jako pwe.core_*; zadne symlinky)
# ---------------------------------------------------------------------------------------------
make_path($APP) unless (-d $APP);

my @core_pages    = qw(css errorPage systemPage);               # infrastrukturni stranky enginu
my @core_sites    = ();                                         # Default je vlastni
my @core_services = $DB ? qw(DBTable Session Throttle) : qw(Throttle);    # UserAccount je vlastni (nize); Throttle = limit poctu pokusu
my @core_entities = $DB ? qw(Session) : ();                    # sluzba DBTable entitu nema (nic si neuklada)
if ($opt{'accounts'}) {
    # ucty z enginu: stranka account, sluzby Accounts a Email (fronta e-mailu v tabulce mailqueue), entity Account a MailQueue
    push(@core_pages,    'account');
    push(@core_services, qw(Email Accounts));
    push(@core_entities, qw(MailQueue Account));
}
# vlastni sluzba uctu (bez DB stub nad Libs::User, s DB nad Services::Session z enginu)
put('Services/UserAccount/UserAccount.pm', ($DB ? gen_useraccount_db() : gen_useraccount_file()));
put_rb('Services/UserAccount', sub { "" });
put('Entities/.gitkeep', '');

# ---------------------------------------------------------------------------------------------
# VLASTNI MODULY WEBU
# ---------------------------------------------------------------------------------------------
put('Pages/default/default.pm', gen_default_page());
put('Pages/default/main.html',  gen_default_main());
put('Pages/default/msg.html',   gen_msg_html());
put_rb('Pages/default', \&gen_rb_default);

put('Sites/Default/Default.pm',          gen_site());
put('Sites/Default/layout_header.html',  gen_layout_header());
put('Sites/Default/layout_body.html',    gen_layout_body());
put('Sites/Default/layout_footer.html',  gen_layout_footer());
put_rb('Sites/Default', \&gen_rb_site);

put('static/css/site.css',      gen_site_css());
put('static/images/.gitkeep',   '');

# ---------------------------------------------------------------------------------------------
# KONFIGURACE A PROVOZ
# ---------------------------------------------------------------------------------------------
put('conf/web.conf', gen_web_conf());
if ($DB) {
    foreach my $drv (qw(mariadb mysql postgres)) {
        put("conf/$drv.conf",      gen_db_conf($drv));
        put("conf/$drv.dbversion", gen_dbversion($drv));
    }
    symlink_rel("$APP/conf/$DB.conf", "$APP/conf/database.conf");
    push(@created, "conf/database.conf -> $DB.conf (symlink, v .gitignore; v kontejneru ho podle PWE_PROFILE nastavuje entrypoint image)");
}

put('Dockerfile', gen_dockerfile());
put('.htaccess',  gen_htaccess());
put('.gitignore', gen_gitignore());
put('robots.txt', "User-agent: *\nDisallow:\n");
put('vars',       gen_vars());
put('README.md',  gen_readme());

# docasne adresare (jsou v .gitignore webu i repozitare enginu: ramdisk, sessions, uploadfile, log)
make_path("$APP/$_") foreach (qw(ramdisk/templates sessions uploadfile log));

# ---------------------------------------------------------------------------------------------
# SHRNUTI
# ---------------------------------------------------------------------------------------------
my $rel = $APP;
$rel =~ s{^\Q$REPO\E/}{};
print "Vytvoren webapp $rel (" . ($DB ? "databaze: $DB" : "bez databaze") . ", jazyky: @LANGS)\n";
print "  $_\n" foreach (@created);
print "\nDalsi kroky (z korene repozitare):\n";
print "  PWE/tools/check-webapp.pl $name" . ($opt{'dir'} ? " (pouzij cestu $APP)" : "") . "      # kontrola struktury, perl -c, smoke request\n";
print "  PWE/tools/new-module.pl page $name mojeStranka  # nova stranka (kostra z PWE/tools/templates)\n";
print "  PWE/tools/run-webapp.sh $name" . ($DB ? " $DB" : " static") . "          # spusteni pres docker compose -> http://127.0.0.1:7778/\n";
print "  Vzhled: $rel/Sites/Default/layout_*.html, styly: $rel/static/css/site.css\n";
print "  Co si web bere z enginu, je v $rel/conf/web.conf (pwe.core_pages/core_sites/core_services/core_entities).\n";
print "  Vyvojovy rezim (vypis dat sablon, skupina admin pro vsechny) je VYPNUTY: zapni ho jen pro vyvoj radkem\n";
print "  PWE_CONF_pwe_development=1 v $rel/conf/local.env. Nahravani souboru je vypnute (pwe.cgi_disableupload).\n";
print "  Ucty (--accounts): stranka ?page=account; pred provozem nastav http.base_url, pwe.smtp_servers a odesilatele\n  (email.from), registraci navstevniku zapina accounts.registration - viz $rel/README.md.\n" if ($opt{'accounts'});
exit 0;

# =============================================================================================
# POMOCNE FUNKCE
# =============================================================================================

sub usage {
    my ($code) = @_;
    print STDERR <<"USAGE";
Pouziti: PWE/tools/new-webapp.pl <nazev> [--db none|mariadb|mysql|postgres] [--title "Nazev"] [--lang CZE,EN]
                                  [--accounts] [--dir <cesta>] [--force]
Vytvori kostru noveho webu ve webapps/<nazev>/ (detaily: perldoc PWE/tools/new-webapp.pl, docs/21-novy-web-podle-zadani.md).
USAGE
    exit($code);
}

# Oddil README o uctech (--accounts): co web z enginu pouziva a co nastavit pred provozem.
sub gen_readme_accounts {
    return tpl(<<'MD', NAME => $name, DB => $DB);
## Účty uživatelů

Přihlášení, registraci, potvrzení e-mailu, zapomenuté heslo, změnu hesla a odhlášení obstarává engine:
stránka `account` (`?page=account`), služba `Accounts`, entita `Account` (tabulka `account`) a fronta
e-mailů služby `Email` (tabulka `mailqueue`). Tabulky zakládají kroky migrace v `conf/{{DB}}.dbversion`.
Popis: [docs/11-uzivatele-a-prava.md](../../docs/11-uzivatele-a-prava.md#účty).

- **Stránka jen pro přihlášené**: `$self->{'func'}->{'<akce>'} = ['user'];` — skupinu `user` má každý
  přihlášený účet (`accounts.group`), další skupiny jsou ve sloupci `groups` účtu. Přihlášený účet vrací
  `$USER->getAccount()` (stránka s `Service_UserAccount`).
- **První účet**: registrace návštěvníků je vypnutá (`accounts.registration => 0`). Účet založí kód webu
  voláním `$ACCOUNTS->create(email => …, groups => ['admin'], invite => 1)` — uživatel dostane e-mail
  s odkazem na nastavení hesla —, nebo řádek v tabulce `account` s hashem hesla z `make passwd`.
- **Před provozem nastav** v `conf/web.conf`: `http.base_url` na skutečnou adresu webu včetně schématu
  (`https://www.example.cz` — skládají se z ní odkazy v e-mailech), `pwe.smtp_servers` a odesílatele
  (`email.from` nebo `web.email_admin`). Při vývoji vedou odkazy v e-mailech na adresu z `http.base_url`;
  aby mířily na vývojový stack, dej do `conf/local.env` řádek `PWE_CONF_http_base_url=http://127.0.0.1:7778`.
- **Odesílání fronty e-mailů**: e-maily čekají v tabulce `mailqueue`, dokud je neodešle
  `$EMAIL->sendAllEmail()` — typicky akce stránky s atributem `cli` spouštěná z cronu
  ([docs/08-sluzby.md](../../docs/08-sluzby.md#email--fronta-e-mailů)).
- **Vlastní vzhled a texty**: šablonu nebo soubor textů stránky přepíše stejnojmenný soubor
  v `Pages/account/` webu; texty e-mailů stejně v `Services/Accounts/`.

MD
}

# zapis souboru do webappu
sub put {
    my ($file, $content, %o) = @_;
    write_file("$APP/$file", $content, %o);
    push(@created, $file);
}

# rb.tmpl (prvni jazyk) + rb_<LANG>.tmpl pro ostatni jazyky; $body->($lang) vraci radky SET
sub put_rb {
    my ($dir, $body) = @_;
    foreach my $lang (@LANGS) {
        my $file = ($lang eq $LANGS[0]) ? "rb.tmpl" : "rb_$lang.tmpl";
        my $text = "[% # RESOURCE BUNDLE ($lang) %]\n\n" . $body->($lang) . "\n[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]\n\n";
        put("$dir/$file", $text);
    }
}

# nahrada {{PROMENNA}} v sablone
sub tpl {
    my ($text, %v) = @_;
    $text =~ s/\{\{(\w+)\}\}/exists($v{$1}) ? $v{$1} : die("new-webapp.pl: neznama promenna sablony $1\n")/ge;
    return $text;
}

# texty podle jazyka (CZE, EN; ostatni jazyky dostanou anglictinu k prekladu)
sub txt {
    my ($lang, $key) = @_;
    my %t = (
        'CZE' => {
            'menu_home'       => 'Domů',
            'menu_account'    => 'Účet',
            'footer'          => 'Postaveno na PWE (Perl Web Engine).',
            'ok_title'        => 'Hotovo',
            'error_title'     => 'Chyba',
            'home_intro'      => 'Nový web vytvořený nad enginem PWE. Obsah této stránky je v Pages/default/main.html, vzhled v Sites/Default/layout_*.html, texty v rb.tmpl.',
            'error_language'  => 'Neznámý jazyk.',
        },
        'EN' => {
            'menu_home'       => 'Home',
            'menu_account'    => 'Account',
            'footer'          => 'Powered by PWE (Perl Web Engine).',
            'ok_title'        => 'Done',
            'error_title'     => 'Error',
            'home_intro'      => 'A new web built on the PWE engine. Edit Pages/default/main.html for content, Sites/Default/layout_*.html for the look and rb.tmpl for texts.',
            'error_language'  => 'Unknown language.',
        },
    );
    my $set = $t{$lang} || $t{'EN'};
    return $set->{$key};
}

sub cookie_name {
    my $c = uc($name);
    $c =~ s/[^A-Z0-9]+/-/g;
    $c =~ s/^-|-$//g;
    return "PWE-$c";
}

# ---------------------------------------------------------------------------------------------
# conf/web.conf
# ---------------------------------------------------------------------------------------------
sub gen_web_conf {
    my $langs = perl_list(@LANGS);
    my $dbi = $DB
        ? "    dbi => {\n        # Naplni se z conf/database.conf (symlink na mariadb.conf / mysql.conf / postgres.conf,\n        # v kontejneru ho podle PWE_PROFILE nastavuje entrypoint image). Hesla prepisujte pres PWE_CONF_dbi_db1_*.\n    },\n\n"
        : "";
    # sluzba DBTable z enginu (jen web s databazi): mez strankovani
    my $dbtable = $DB ? join("\n",
        http_line('dbtable_maxrow_max', '200', 'Services::DBTable: nejvyssi pocet radku na stranku, ktery si navstevnik muze vyzadat (parametr maxrow)')) . "\n" : "";
    my %v = (
        TITLE         => perl_str($TITLE),
        COOKIE        => cookie_name(),
        NAME          => $name,
        LANGS         => $langs,
        SAVE_OPT_TO   => ($DB ? 'db' : 'file'),
        THROTTLE      => ($DB ? 'db' : 'file'),
        EMAIL         => ($DB ? 'db' : 'file'),
        ACCOUNTS      => ($opt{'accounts'} ? gen_accounts_conf() : ''),
        DBI           => $dbi,
        REQUIRE_CORE  => core_version(),
        METHODS       => perl_list(qw(GET HEAD POST OPTIONS)),
        DBTABLE       => $dbtable,
        CORE_PAGES    => perl_list(@core_pages),
        CORE_SITES    => perl_list(@core_sites),
        CORE_SERVICES => perl_list(@core_services),
        CORE_ENTITIES => perl_list(@core_entities),
        # radky "klic => hodnota,   # komentar" zarovnane jako zbytek souboru
        UPLOAD        => join("\n",
            conf_line('cgi_disableupload', '1', '1 = nahravani souboru vypnute (0 zapni, jen kdyz web upload ma)'),
            conf_line('cgi_maxfilesize', '1048576', 'nejvetsi telo requestu v bajtech: 1 MB; s uploadem zvys (napr. 10 * 1048576) a stejny limit nastav ve webserveru')),
        ASSETS        => join("\n",
            conf_line('assets_dir', '"assets/, static/"', 'adresare servirovane pres Pages/systemPage: assets = PWE/assets enginu, static = vlastni; adresar s nahranymi soubory sem pridej jen s kontrolou typu souboru'),
            conf_line('assets_browse_dir', '""', 'adresare, jejichz obsah smi kdokoli vypsat (prazdne = zadny)')),
    );
    return tpl(<<'CONF', %v);
{
    pwe => {
        home              => undef,                                   # doplni engine (PWE_CONF_pwe_home / adresar pwe.fcgi)
        upload_dir        => "uploadfile/",                           # cil $USER->saveUploadFile
        upload_deny_ext   => ["html", "htm", "xhtml", "svg", "xml", "js", "mjs"],    # pripony, ktere saveUploadFile neulozi, dokud je volajici vyslovne nepovoli (volba ext);
                                                                      # spustitelne soubory (php, cgi, pl, ...) odmita engine vzdy
        opts_dir          => "sessions/",                             # opts soubory uzivatelu (save_opt_to = file)
        expire_opts_time  => 48,                                      # hodiny od posledni zmeny, pak se opts soubor nenacte a smaze (0 = bez expirace)
        opts_cleanup_every => 20,                                     # uklid expirovanych opts souboru pri kazdem N-tem nove zalozenem souboru (0 = vypnuto)
        opts_save_last    => 0,                                       # 1 = ukladat do opts i posledni stranku, prostredi a parametry requestu (lastparameters); 0 = neukladat
        default_tmpl      => "templates/",
        pages_dir         => "Pages/",
        sites_dir         => "Sites/",
        services_dir      => "Services/",
        entities_dir      => "Entities/",
        smtp_servers      => [],                                      # napr. ["smtp_primary"] (sekce nize), pouziva Services::Email
        enable_opt        => 1,
        save_opt_to       => "{{SAVE_OPT_TO}}",                                   # file = bez databaze, db = Services::Session
        session_strict    => 1,                                       # 1 = sid z cookie plati jen tehdy, kdyz k nemu engine ma ulozeny stav (soubor opts / radek tabulky
                                                                      # session) - sid, ktere server nevydal, nahradi novym; 0 = prijmout kazde sid spravneho tvaru
        cgi_script_name   => undef,                                   # doplni engine
{{UPLOAD}}
        cgi_maxopentries  => 1000,
        cgi_tmpdirectory  => "ramdisk/",
        assets_file       => "/favicon.ico, robots.txt",              # soubory servirovane z korene webappu
{{ASSETS}}
        default_page      => "default",
        default_func      => "default",
        health_path       => "/healthz",                              # adresa pro sondy (200 ok, 503 pri nedostupne databazi); bez session a cookie, "" = vypnuto
        strict_validation => 1,                                       # 1 = chyba validace u akce bez atributu 'error' konci kodem 400 (0 = akce se presto zavola)
        utf8_check        => 1,                                       # 1 = parametr requestu, ktery neni platne UTF-8, konci kodem 400
        static_session    => 0,                                       # 0 = staticke soubory a 404 mimo stranky se obslouzi bez session, sluzeb a vzhledu (1 = se session)
        development       => 0,                                       # 1 = vyvojovy rezim (vypis dat sablon, skupina admin pro VSECHNY navstevniky) - jen pro vyvoj:
                                                                      # PWE_CONF_pwe_development=1 v conf/local.env; v provozu vzdy 0 (image webu ho ma zapecene)
        db_ping_interval  => 60,                                      # jak casto (s) overovat DB spojeni pingem; 0 = kazdy request
        rb_cache          => 1,                                       # 1 = soubory rb*.tmpl jen se statickymi texty se vyhodnoti jednou za proces (0 = pri kazdem renderu)
        password_cost     => 12,                                      # cena hashe hesla ($USER->hashPassword, bcrypt): kazdy krok zdvojnasobi dobu vypoctu i hadani (12 = desetiny sekundy)
        password_min      => 10,                                      # nejmensi delka noveho hesla ve znacich (validator is_password)
        json_max          => 65536,                                   # nejvetsi telo JSON v bajtech ($USER->getJsonBody, atribut stranky json); vetsi = 413
        sendfile_roots    => [],                                      # adresare, ze kterych smi $WEB->sendFile posilat soubory ([] = zadny; napr. ["uploadfile/faktury/"])
        # accel_prefix    => "/chranene/",                            # vnitrni location nginx: $WEB->sendFile posle jen hlavicku X-Accel-Redirect a soubor vyda webserver
        request_timeout   => 60,                                      # nejdelsi doba behu akce stranky v sekundach, pak 503 (0 = bez limitu); jednu akci meni atribut timeout
        maintenance       => 0,                                       # 1 = udrzba: stranky odpovidaji 503 sablonou templates/Maintenance.html (cte se pri startu enginu)
        maintenance_file  => "ramdisk/maintenance",                   # soubor priznaku: existuje = udrzba bez restartu (make maintenance); "" = nesledovat
        maintenance_retry => 300,                                     # sekundy v hlavicce Retry-After odpovedi 503
        maintenance_allow => [],                                      # adresy a site, ktere web behem udrzby vidi normalne (napr. ["10.0.0.0/8"])
        require_conf      => [],                                      # klice, bez jejichz hodnoty engine nenastartuje (napr. ["dbi.db1.password", "web.api_key"])

        # Engine = adresar PWE/ v koreni repozitare (v kontejneru /PWE/PWE); "core" v nazvech klicu znamena engine.
        # Web si z nej bere jen to, co tu vyjmenuje; stejny nazev modulu ve webu ma prednost.
        require_core      => ">={{REQUIRE_CORE}}",                              # minimalni verze enginu (PWE/VERSION)
        core_pages        => [{{CORE_PAGES}}],
        core_sites        => [{{CORE_SITES}}],
        core_services     => [{{CORE_SERVICES}}],
        core_entities     => [{{CORE_ENTITIES}}],
    },

    # SMTP server (Libs::Send, Services::Email). Skutecny ucet nastavte promennymi prostredi, ne editaci souboru:
    # PWE_CONF_smtp_primary_host/_port/_ssl/_starttls/_authid/_authpw (napr. v conf/local.env, ktery cte docker compose).
    # Priklady: Gmail smtp.gmail.com 587 starttls=1 (heslo aplikace), Seznam smtp.seznam.cz 465 ssl=1. Test: make smtp-test WEB=...
    smtp_primary => {
        host     => "localhost",
        port     => 25,
        hello    => '{{NAME}}',                                       # jmeno, kterym se web predstavi SMTP serveru (HELO/EHLO) - domena webu
        timeout  => 5,
        debug    => 0,                                                # 1 = SMTP dialog v logu (obsahuje AUTH, jen pri ladeni)
        ssl      => 0,                                                # 1 = SMTPS (implicitni TLS, port 465)
        starttls => 0,                                                # 1 = STARTTLS po pripojeni (port 587)
        authid   => "",                                               # prihlasovaci jmeno k SMTP (prazdne = bez autentizace)
        authpw   => "",                                               # heslo - nikdy do gitu, jen PWE_CONF_smtp_primary_authpw
        auth_require_tls => 1,                                        # 1 = prihlaseni (AUTH) jen pres ssl/starttls, jinak se odeslani odmitne (vyjimka: localhost)
        ssl_verify       => 1,                                        # 1 = overovat certifikat SMTP serveru (0 jen pro testovaci server)
        ssl_ca_file      => "",                                       # soubor s vlastni certifikacni autoritou serveru ("" = systemove autority)
    },

    # E-maily (Services::Email): $EMAIL->sendTemplate(to => ..., template => "Pages/x/email.html", subject => 'x.email_subject')
    # zaradi e-mail do fronty; frontu odesila $EMAIL->sendAllEmail() z akce cli (cron) pres servery z pwe.smtp_servers.
    # Sluzbu zapina "Email" v pwe.core_services; fronta v databazi potrebuje i "MailQueue" v pwe.core_entities a tabulku mailqueue.
    email => {
        storage       => "{{EMAIL}}",                                       # db = tabulka mailqueue (spolecna pro vsechny kontejnery webu), file = soubory v adresari dir
        dir           => "sessions/mailqueue/",                       # adresar fronty (storage = file); musi ho videt web i uloha, ktera frontu odesila,
                                                                      # a nesmi lezet v adresari, ktery web zverejnuje (assets, uploadfile)
        from          => "",                                          # odesilatel pro sendTemplate ("" = web.email_from, web.company_email, web.email_admin)
        replyto       => "",                                          # adresa pro odpoved pro sendTemplate ("" = zadna)
        max_bytes     => 10485760,                                    # storage = file: nejvetsi zprava vcetne priloh v bajtech
        max_files     => 10000,                                       # storage = file: nejvyssi pocet cekajicich zprav
        claim_timeout => 900,                                         # storage = file: po kolika sekundach se zprava, kterou odesilatel nedokoncil, vrati do fronty
        failed_days   => 30,                                          # storage = file: kolik dni zustavaji vyrazene zpravy v <dir>/failed/ (0 = nemazat)
        soft_bounce   => 0,                                           # 1 = zpravu, kterou server odmitl natrvalo (odpoved 5xx), zkouset dal jako pri docasne chybe
                                                                      # (ladeni nastaveni SMTP serveru); 0 = vyradit ji hned a poslat hlaseni na web.email_admin
    },
{{ACCOUNTS}}
    # Limit poctu pokusu (Services::Throttle): atribut stranky $self->{'throttle'}->{<akce>} = { limit => 5, window => 600 }
    # (nad limitem 429 s hlavickou Retry-After) nebo sluzba v kodu ($THROTTLE->hit / peek / reset).
    throttle => {
        storage       => "{{THROTTLE}}",                                       # db = tabulka throttle (spolecna pro vsechny kontejnery webu), file = soubory v adresari dir
                                                                      # (spolecne jen pro procesy jednoho kontejneru - ve vice kontejnerech se limit nasobi jejich poctem)
        dir           => "ramdisk/throttle/",                         # adresar souboru pocitadla (storage = file)
        dbid          => "db1",                                       # databaze s tabulkou throttle (storage = db)
        cleanup_every => 100,                                         # storage = db: vyprsele radky smazat pri kazdem N-tem zapocitanem pokusu procesu (0 = nikdy)
        max_keys      => 100000,                                      # storage = file: nejvyssi pocet soucasne sledovanych klicu (pri prekroceni se zahodi ty s nejblizsim koncem okna)
        fail_open     => 1,                                           # 1 = pri selhani uloziste pokus projde (v logu [E]); 0 = odmitne se (atribut stranky odpovi 503)
    },

    # Cache dat (Services::Cache): $CACHE->fetch($klic, $ttl, sub { ... }). Sluzbu zapina "Cache" v pwe.core_services.
    cache => {
        storage       => "file",                                      # file = soubory v dir a pamet procesu (spolecne pro procesy jednoho kontejneru), memory = jen pamet procesu
        dir           => "ramdisk/cache/",                            # adresar souboru cache
        ttl           => 300,                                         # vychozi platnost polozky v sekundach
        max_bytes     => 1048576,                                     # nejvetsi ulozena hodnota v bajtech
        max_items     => 1000,                                        # nejvyssi pocet polozek v pameti jednoho procesu
        max_files     => 10000,                                       # storage = file: nejvyssi pocet souboru
        cleanup_every => 200,                                         # uklid vyprselych polozek pri kazdem N-tem ulozeni procesu (0 = nikdy)
    },

    # Klient HTTP pro cizi API (Services::Http): $HTTP->get / post / postJson. Sluzbu zapina "Http" v pwe.core_services.
    http_client => {
        timeout      => 10,                                           # nejdelsi doba celeho volani v sekundach (vcetne presmerovani)
        max_size     => 5242880,                                      # nejvetsi telo odpovedi v bajtech
        max_redirect => 5,                                            # nejvyssi pocet presmerovani jednoho volani (0 = nesledovat)
        agent        => "PWE",                                        # hlavicka User-Agent
        public_only  => 0,                                            # 1 = volani jen na verejne adresy (adresu, kterou zadava navstevnik, volej vzdy s public_only)
        verify_ssl   => 1,                                            # 1 = overovat certifikat serveru (0 jen pro testovaci server)
        ssl_ca_file  => "",                                           # soubor s vlastni certifikacni autoritou ("" = systemove autority)
    },

    # Miniatury obrazku (Services::Images): $IMAGES->thumbnail($soubor, w => 300, h => 200). Sluzbu zapina "Images" v pwe.core_services.
    images => {
        dir          => "uploadfile/thumbs/",                         # adresar miniatur (musi ho vydavat webserver)
        roots        => [],                                           # dalsi adresare, ze kterych smi byt zdroj obrazku (mimo adresar webu)
        max_bytes    => 20971520,                                     # nejvetsi zdrojovy soubor v bajtech
        max_pixels   => 40000000,                                     # nejvetsi zdroj v pixelech (sirka x vyska)
        max_size     => 4000,                                         # nejvetsi sirka a vyska miniatury v pixelech
        quality      => 85,                                           # vychozi kvalita jpeg a webp (1 az 100)
        cleanup_days => 30,                                           # $IMAGES->cleanup() maze miniatury nepouzite dele nez tolik dni
    },

    # Souhlas s cookies (lista templates/cookie_consent.html v paticce vzhledu, $WEB->hasConsent, promenna sablon consent).
    consent => {
        categories => [],                                             # kategorie, ke kterym web potrebuje souhlas (napr. ["analytics", "marketing"]); [] = web se nepta
        cookie     => "pwe_consent",                                  # nazev cookie s volbou navstevnika
        days       => 180,                                            # platnost volby ve dnech
        version    => 1,                                              # po zvyseni se web zepta kazdeho navstevnika znovu (nova kategorie, zmena zpracovatele)
    },

    # sitemap.xml a robots.txt (Services::Sitemap + stranka sitemap z enginu: "Sitemap" v pwe.core_services, "sitemap" v pwe.core_pages,
    # adresy /sitemap.xml a /robots.txt v http.routes; soubor robots.txt v koreni webu pak smaz - ma pred cestou prednost).
    # Adresy v sitemap.xml se skladaji z http.base_url: nastav ho se schematem ("https://www.example.cz").
    sitemap => {
        pages        => ["default"],                                  # stranky bez parametru: nazev, nebo { page => "cenik", priority => 0.8 }; adresy z dat dodavaji sluzby webu
        max_urls     => 50000,                                        # nejvyssi pocet adres v souboru (limit protokolu)
        cache        => 3600,                                         # kolik sekund smi prohlizec a proxy odpoved drzet (0 = neukladat)
        disallow     => [],                                           # cesty, ktere robots.txt zakazuje vsem robotum (napr. ["/pwe.fcgi?page=kosik"])
        disallow_all => 0,                                            # 1 = robots.txt zakaze cely web (zkusebni prostredi: PWE_CONF_sitemap_disallow_all=1)
    },

    css => {
        src_css    => "static",                                       # static = soubor static_css, scss = preklad scss_src (jen po zmene zdroje)
        scss_src   => "/static/scss/site.scss",
        scss_out   => "/static/css/site.css",
        scss_bin   => "/usr/bin/sass -C --scss --style=compressed",
        static_css => "/static/css/site.css",
    },

    http => {
        http_host_path      => "/",                                   # path pro cookie
        layout_error_header => "templates/LayoutErrorHeader.html",
        layout_error_body   => "templates/LayoutErrorBody.html",
        languages           => [{{LANGS}}],                            # prvni jazyk = vychozi (rb.tmpl), dalsi = rb_<LANG>.tmpl
        detect_language     => 1,                                     # 1 = navstevnik bez zvoleneho jazyka dostane jazyk podle hlavicky Accept-Language
        # currency          => "CZK",                                 # vychozi mena filtru money a $WEB->formatMoney
        # locale            => { CZE => { decimal => ",", thousands => " " } },    # zvyklosti formatovani podle jazyka (doplnuji vestavene cs, sk, en, de)
        name                => {{TITLE}},
        title               => {{TITLE}},
        keywords            => '',
        description         => '',
        cookie_name         => '{{COOKIE}}',
        cookie_expire_guest => 3,                                     # dny
        cookie_expire_user  => 30,                                    # dny
        cookie_httponly     => 1,                                     # 1 = cookie session neni dostupna JavaScriptu
        cookie_samesite     => "Lax",                                 # Lax | Strict | None (None vynuti Secure); "" = bez atributu
        cookie_secure       => "auto",                                # auto = atribut Secure pri HTTPS, 1 = vzdy, 0 = nikdy
        cookie_domain       => "",                                    # "" = cookie jen pro aktualni host; "host" nebo napr. "example.cz" = i pro subdomeny
        csrf_check          => 1,                                     # 1 = request jinou metodou nez GET/HEAD/OPTIONS musi nest token session: pole csrf_token
                                                                      # (INCLUDE templates/csrf.html ve formulari) nebo hlavicku X-CSRF-Token (pwe.js); vyjimka
                                                                      # pro webhook: $self->{'csrf'}->{<akce>} = 0
        allowed_methods     => [{{METHODS}}],     # metody HTTP, ktere web prijima (jina = 405); pro REST API pridej "PUT", "PATCH", "DELETE"
        # cors              => { origins => ["https://app.example.cz"] },         # vychozi nastaveni atributu stranky cors (odpoved pro skript z jine adresy)
        request_id_header   => 1,                                     # 1 = kazda odpoved nese hlavicku X-Request-Id s id requestu z logu
        routes              => [],                                    # hezke adresy: { path => "/clanek/:slug", page => "clanek", func => "detail" }
        routes_redirect     => 0,                                     # 1 = adresa ?page=..&func=.., kterou pokryva hezka adresa, se presmeruje na ni (301)
        security_headers    => {                                      # hlavicky kazde odpovedi (hash nahrazuje vychozi sadu enginu, {} = zadne; z prostredi prepsat nejde)
            'X-Content-Type-Options' => 'nosniff',
            'X-Frame-Options'        => 'SAMEORIGIN',
            'Referrer-Policy'        => 'strict-origin-when-cross-origin',
        },
        hsts                => "max-age=31536000",                    # Strict-Transport-Security; posila se jen v odpovedi pres HTTPS ("" = neposilat). Prohlizec pak
                                                                      # na tento host rok nepujde pres HTTP; "; includeSubDomains" pridej, jen kdyz HTTPS umi i vsechny subdomeny
        csp                 => "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; font-src 'self'; object-src 'none'; base-uri 'self'; form-action 'self'; frame-ancestors 'self'",
                                                                      # Content-Security-Policy ("" = neposilat): vse jen z vlastniho hostu; skripty a styly z cizi adresy (CDN,
                                                                      # mapy, analytika) sem dopis (script-src ... https://cdn.example.com). Skript a styl napsany primo
                                                                      # v sablone (<script> bez src, onclick, style="") prohlizec nespusti: chovani zapinej atributy data-pwe-*
                                                                      # (pwe.js), vlastni kod dej do static/js/ a static/css/. Jedna stranka muze politiku zmenit volbou headers
                                                                      # v printHttpHeader
        csp_report_only     => 0,                                     # 1 = politiku jen hlasit do konzole prohlizece (Content-Security-Policy-Report-Only), nic neblokovat
        base_url            => '{{NAME}}',                            # adresa webu pro absolutni odkazy ($WEB->absUrl, e-maily, sitemap) a povoleny cil presmerovani. V provozu
                                                                      # ji nastav se schematem ("https://www.example.cz"): jen tak je zavazna i behem requestu - s holym hostem
                                                                      # se schema a host absolutnich odkazu v requestu berou z hlavicky Host
        base_scheme         => "https",                               # schema absolutnich odkazu mimo request, kdyz base_url schema nema
{{DBTABLE}}    },

    web => {
        email_admin    => 'admin@example.com',                        # prijemce reportu enginu a e-mailu webu (musi projit is_email, ne @localhost)
        email_subtitle => {{TITLE}},
    },

    tmpl => {
        croot => "ramdisk/templates/",                                # cache prelozenych sablon
        cache => 1,
        evalperl_inline => 0,                                         # 0 = inline sablony ($WEB->genTmpl s textem misto souboru) nesmi obsahovat bloky [% PERL %]
    },

{{DBI}}    log => {
        loglevel             => 1,                                    # 0=DISABLE, 1=ERROR, 2=WARNING, 3=INFO, 4=DEBUG
        filter_list          => [],
        error_filter_list    => [],
        warning_filter_list  => [],
        info_filter_list     => [],
        debug_filter_list    => [],
        print_filter_list    => [],
        delay_filter_list    => [],
        exclude_list         => [],
        error_exclude_list   => [],
        warning_exclude_list => [],
        info_exclude_list    => [],
        debug_exclude_list   => [],
        print_exclude_list   => [],
        delay_exclude_list   => [],
        logout               => "STDERR",                             # STDERR, STDOUT (vystup procesu, nikdy odpoved requestu), soubor (log/pwe.log), undef = nikam
        log_delay            => 0,                                    # 1 = merit casy (profilovani)
        log_delay_minimum    => "0.001",
        error_report_interval => 300,                                # stejnou chybu hlasit e-mailem nejvyse jednou za N s (0 = vzdy)
        error_report_env_allow => [],                                 # promenne prostredi, ktere smi hlaseni chyby obsahovat navic v plnem zneni (ostatni jsou skryte)
        mask_params          => [],                                   # dalsi casti nazvu parametru (regularni vyrazy), jejichz hodnoty se v logu nahrazuji ***
                                                                      # (vzdy: pass, pwd, heslo, secret, token, csrf, authpw, api_key, cookie, authorization)
        max_line_length      => 16384,                                # nejdelsi zaznam logu ve znacich (0 = bez omezeni)
        sql_values           => 0,                                    # 1 = zaznamy o SQL obsahuji i vazane hodnoty (jen ladeni; 0 = jen jejich pocet)
        validation_level     => "warning",                            # uroven zaznamu o chybe vstupu navstevnika (validace): warning | error | info | debug
        format               => "text",                               # text = radek "[cas] ip [pid:id] [E] ...", json = objekt JSON na radek (sber logu)
        audit                => 1,                                    # 1 = $LOG->audit(...) zapisuje auditni zaznamy [A] pri kazde urovni logu krome 0
    },
};
CONF
}

# sekce accounts konfigurace webu (jen s volbou --accounts): text za sekci email, zacina prazdnym radkem
sub gen_accounts_conf {
    return <<'CONF';

    # Ucty (Services::Accounts, stranka account a entita Account z enginu): prihlaseni e-mailem a heslem, registrace
    # s potvrzenim e-mailu, zapomenute heslo, zmena hesla. Odkazy v e-mailech se skladaji z http.base_url.
    accounts => {
        registration    => 0,                                         # 1 = navstevnik si smi zalozit ucet sam (?page=account&form=register); 0 = ucty zaklada jen kod webu ($ACCOUNTS->create)
        verify_email    => 1,                                         # 1 = ucet z registrace se prihlasi az po potvrzeni e-mailu (odkaz z e-mailu + heslo z registrace)
        reset_minutes   => 60,                                        # platnost odkazu na nastaveni noveho hesla v minutach
        verify_hours    => 48,                                        # platnost odkazu na potvrzeni e-mailu a pozvanky v hodinach
        login_limit     => 5,                                         # neuspesna prihlaseni na dvojici e-mail + adresa klienta za login_window sekund, pak 429
        login_window    => 900,
        login_ip_limit  => 20,                                        # neuspesna prihlaseni z jedne adresy klienta pres vsechny ucty za login_ip_window sekund
        login_ip_window => 900,
        reset_limit     => 3,                                         # zadosti o odkaz na nove heslo pro jednu adresu za reset_window sekund (okno nejvys reset_minutes; odmitnuti je stejne pro znamou i neznamou adresu)
        reset_window    => 3600,
        register_limit  => 5,                                         # registrace z jedne adresy klienta za register_window sekund
        register_window => 3600,
        group           => "user",                                    # skupina kazdeho prihlaseneho uctu ($self->{'func'}->{<akce>} = ['user']); "" = zadna
        page            => "account",                                 # stranka, na kterou vedou odkazy v e-mailech
        home            => "default",                                 # stranka, na kterou stranka account presmeruje po prihlaseni
        email_from      => "",                                        # odesilatel e-mailu uctu ("" = email.from, web.email_from, web.company_email, web.email_admin)
    },
CONF
}

# radek sekce pwe v conf/web.conf: "        klic              => hodnota,   # komentar" (komentar ve sloupci 70)
sub conf_line {
    my ($key, $value, $comment) = @_;
    return sprintf("        %-17s => %-40s # %s", $key, "$value,", $comment);
}

# radek sekce http v conf/web.conf: "        klic                => hodnota,   # komentar" (komentar ve sloupci 70)
sub http_line {
    my ($key, $value, $comment) = @_;
    return sprintf("        %-19s => %-38s # %s", $key, "$value,", $comment);
}

# seznam retezcu pro Perl pole: "a", "b"
sub perl_list {
    return join(", ", map { "\"$_\"" } @_);
}

# verze enginu (PWE/VERSION) bez patch cisla, pro pwe.require_core
sub core_version {
    my $v = '1.0';
    if (open(my $fh, '<', "$ROOT/VERSION")) {
        my $line = <$fh>;
        close($fh);
        if (defined($line) and $line =~ /^\s*(\d+)\.(\d+)/) { $v = "$1.$2"; }
    }
    return $v;
}

# Perl retezcovy literal (jednoduche uvozovky)
sub perl_str {
    my ($s) = @_;
    $s =~ s/\\/\\\\/g;
    $s =~ s/'/\\'/g;
    return "'$s'";
}

sub gen_db_conf {
    my ($drv) = @_;
    my %port   = ('mariadb' => 3306, 'mysql' => 3306, 'postgres' => 5432);
    my $schema = ($drv eq 'postgres') ? "        schema         => \"public\",\n" : "";
    return tpl(<<'CONF', DRV => $drv, PORT => $port{$drv}, SCHEMA => $schema);
{
    'db1' => {
        dbdriver       => "{{DRV}}",
        login          => "pwe",                      # prepis: PWE_CONF_dbi_db1_login
        password       => "pwe",                      # prepis: PWE_CONF_dbi_db1_password
        database       => "pwe",                      # prepis: PWE_CONF_dbi_db1_database
        host           => "{{DRV}}",                  # nazev sluzby v docker-compose.yml
        port           => {{PORT}},
{{SCHEMA}}        logfile        => "log/{{DRV}}",
        loglevel       => 0,                          # DBI trace: 1 = kazde SQL vcetne vazanych hodnot do logfile (jen ladeni: PWE_CONF_dbi_db1_loglevel=1 v conf/local.env)
        dao            => 1,                          # zapne DAO/Entity vrstvu
        db_pool        => 3,                          # nejvyse tolik spojeni navic pro DAO objekty (k jednomu sdilenemu)
        db_pool_lazy   => 1,                          # 1 = spojeni navic se otevira az pri pouziti, 0 = vsechna uz pri startu; prepis: PWE_CONF_dbi_db1_db_pool_lazy
        trayconnect    => 10,
        daomap_file    => "conf/{{DRV}}_daomap.dump",
        dbversion_file => "conf/{{DRV}}.dbversion",
        dbversion_session_lock     => 1,              # zamek migrace vazany na spojeni, server ho po padu procesu uvolni sam (0 = vypnout); prepis: PWE_CONF_dbi_db1_dbversion_session_lock
        dbversion_legacy_lock_wait => 300,            # po kolika s beze zmeny prevzit zamek dbversion.lockid po procesu bez zamku spojeni (0 = nikdy); prepis: PWE_CONF_dbi_db1_dbversion_legacy_lock_wait
    }
};
CONF
}

sub gen_dbversion {
    my ($drv) = @_;

    # Tabulky enginu: session (krok 1) a throttle - pocitadlo sluzby Throttle (PostgreSQL kroky 2 a 3, MySQL
    # a MariaDB krok 2; text kroku vraci throttle_db_steps), s volbou --accounts za nimi kroky uctu
    # (accounts_db_steps). Sluzba DBTable si nic neuklada, tabulka dbtable se nezaklada.
    my @throttle = throttle_db_steps($drv);
    my @accounts = ($opt{'accounts'} ? accounts_db_steps($drv) : ());
    my $first    = 2 + scalar(@throttle) + scalar(@accounts);    # prvni volne cislo kroku za tabulkami enginu
    my $throttle = join('', map { "    " . (2 + $_) . " => \"" . $throttle[$_] . "\",\n" } (0 .. $#throttle));
    my $accounts = '';
    if (@accounts) {
        $accounts = "    # Ucty (--accounts): fronta e-mailu (mailqueue), ucty (account) a prihlaseny ucet v radku session (sloupec uid).\n"
            . join('', map { "    " . (2 + scalar(@throttle) + $_) . " => \"" . $accounts[$_] . "\",\n" } (0 .. $#accounts));
    }
    if ($drv eq 'postgres') {
        return tpl(<<'SQL', NEXT => $first, NEXT2 => $first + 1, THROTTLE => $throttle, ACCOUNTS => $accounts);
{
    # Migrace schematu: engine aplikuje klice vetsi nez aktualni verze (tabulka dbversion), kazdy klic = jeden
    # prikaz SQL. Hotove kroky uz nemente - dalsi zmeny pridavejte jako {{NEXT}} => "CREATE TABLE ...", {{NEXT2}} => "ALTER TABLE ...".
    1 => "
        CREATE TABLE session (
            sid         VARCHAR(256)  NOT NULL PRIMARY KEY,
            useragent   VARCHAR(256)  NOT NULL,
            ipaddres    VARCHAR(128)  NOT NULL,
            admin       BOOLEAN       NOT NULL DEFAULT FALSE,
            messenger   TEXT          NULL,
            lang        VARCHAR(32)   DEFAULT 'CZE',
            expire      INT           NOT NULL,
            updated     TIMESTAMP WITH TIME ZONE NULL,
            created     TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW()
        );
    ",
{{THROTTLE}}{{ACCOUNTS}}};
SQL
    }
    return tpl(<<'SQL', NEXT => $first, NEXT2 => $first + 1, THROTTLE => $throttle, ACCOUNTS => $accounts);
{
    # Migrace schematu: engine aplikuje klice vetsi nez aktualni verze (tabulka dbversion), kazdy klic = jeden
    # prikaz SQL. Hotove kroky uz nemente - dalsi zmeny pridavejte jako {{NEXT}} => "CREATE TABLE ...", {{NEXT2}} => "ALTER TABLE ...".
    1 => "
        CREATE TABLE `session` (
          `sid` varchar(255) NOT NULL,
          `useragent` varchar(255) NOT NULL,
          `ipaddres` varchar(128) NOT NULL,
          `admin` enum ('t', 'f') NOT NULL DEFAULT 'f',
          `messenger` text DEFAULT NULL,
          `lang` varchar(32) NOT NULL DEFAULT 'CZE',
          `expire` int(12) NOT NULL,
          `updated` timestamp NULL DEFAULT NULL ON UPDATE CURRENT_TIMESTAMP,
          `created` timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP,
          PRIMARY KEY (`sid`)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb3 COLLATE=utf8mb3_czech_ci;
    ",
{{THROTTLE}}{{ACCOUNTS}}};
SQL
}

# Prikazy SQL kroku migrace uctu (volba --accounts) pro ovladac $drv - text mezi uvozovkami hodnoty kroku: fronta
# e-mailu (tabulka mailqueue, Services::Email), ucty (tabulka account, Services::Accounts) a sloupec uid tabulky
# session (prihlaseny ucet).
sub accounts_db_steps {
    my ($drv) = @_;
    if ($drv eq 'postgres') {
        return (
            "
        CREATE TABLE mailqueue (
            mid         SERIAL        NOT NULL PRIMARY KEY,
            mailfrom    VARCHAR(256)  NOT NULL,
            mailto      TEXT          NOT NULL,
            cc          TEXT          NULL,
            bcc         TEXT          NULL,
            replyto     VARCHAR(256)  NULL,
            returnpath  VARCHAR(256)  NULL,
            errorto     VARCHAR(256)  NULL,
            subject     TEXT          NOT NULL,
            text        TEXT          NOT NULL,
            textalt     TEXT          NULL,
            attachment  BYTEA         NULL,
            sendstatus  VARCHAR(1)    NOT NULL DEFAULT 'N',
            started     TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
            updated     TIMESTAMP WITH TIME ZONE NULL,
            created     TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW()
        );
    ",
            "
        CREATE TABLE account (
            uid             SERIAL        NOT NULL PRIMARY KEY,
            email           VARCHAR(254)  NOT NULL,
            password_hash   VARCHAR(255)  NULL,
            name            VARCHAR(120)  NULL,
            groups          VARCHAR(255)  NULL,
            active          BOOLEAN       NOT NULL DEFAULT TRUE,
            email_verified  TIMESTAMP     NULL,
            token_hash      CHAR(64)      NULL,
            token_type      VARCHAR(16)   NULL,
            token_expire    TIMESTAMP     NULL,
            lang            VARCHAR(32)   NULL,
            last_login      TIMESTAMP     NULL,
            updated         TIMESTAMP WITH TIME ZONE NULL,
            created         TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
            CONSTRAINT account_email_key UNIQUE (email)
        );
    ",
            "CREATE INDEX account_token_hash_idx ON account (token_hash);",
            "ALTER TABLE session ADD COLUMN uid INT NULL;",
            "CREATE INDEX session_uid_idx ON session (uid);",
        );
    }
    return (
        "
        CREATE TABLE `mailqueue` (
          `mid` int unsigned NOT NULL AUTO_INCREMENT,
          `mailfrom` varchar(256) NOT NULL,
          `mailto` text NOT NULL,
          `cc` text DEFAULT NULL,
          `bcc` text DEFAULT NULL,
          `replyto` text DEFAULT NULL,
          `returnpath` varchar(256) DEFAULT NULL,
          `errorto` varchar(256) DEFAULT NULL,
          `subject` text NOT NULL,
          `text` mediumtext NOT NULL,
          `textalt` mediumtext DEFAULT NULL,
          `attachment` mediumblob DEFAULT NULL,
          `sendstatus` enum ('Y', 'N', 'E') NOT NULL DEFAULT 'N',
          `started` datetime NOT NULL DEFAULT CURRENT_TIMESTAMP,
          `updated` timestamp NULL DEFAULT NULL ON UPDATE CURRENT_TIMESTAMP,
          `created` timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP,
          PRIMARY KEY (`mid`),
          KEY `sendstatus` (`sendstatus`)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb3 COLLATE=utf8mb3_czech_ci;
    ",
        "
        CREATE TABLE `account` (
          `uid` int unsigned NOT NULL AUTO_INCREMENT,
          `email` varchar(254) NOT NULL,
          `password_hash` varchar(255) DEFAULT NULL,
          `name` varchar(120) DEFAULT NULL,
          `groups` varchar(255) DEFAULT NULL,
          `active` tinyint(1) NOT NULL DEFAULT 1,
          `email_verified` datetime DEFAULT NULL,
          `token_hash` char(64) DEFAULT NULL,
          `token_type` varchar(16) DEFAULT NULL,
          `token_expire` datetime DEFAULT NULL,
          `lang` varchar(32) DEFAULT NULL,
          `last_login` datetime DEFAULT NULL,
          `updated` timestamp NULL DEFAULT NULL ON UPDATE CURRENT_TIMESTAMP,
          `created` timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP,
          PRIMARY KEY (`uid`),
          UNIQUE KEY `email` (`email`),
          KEY `token_hash` (`token_hash`)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb3 COLLATE=utf8mb3_czech_ci;
    ",
        "ALTER TABLE `session` ADD COLUMN `uid` int unsigned DEFAULT NULL, ADD KEY `uid` (`uid`);",
    );
}

# Prikazy SQL kroku migrace s tabulkou throttle (pocitadlo Services::Throttle pri throttle.storage = db) pro
# ovladac $drv - text mezi uvozovkami hodnoty kroku. V tabulce je jen otisk klice (SHA-256), ne IP ani e-mail.
sub throttle_db_steps {
    my ($drv) = @_;
    if ($drv eq 'postgres') {
        return (
            "
        CREATE TABLE throttle (
            keyhash      CHAR(64)     NOT NULL PRIMARY KEY,
            bucket       VARCHAR(64)  NOT NULL,
            window_start BIGINT       NOT NULL,
            expire       BIGINT       NOT NULL,
            hits         INTEGER      NOT NULL DEFAULT 0
        );
    ",
            "CREATE INDEX throttle_expire ON throttle (expire);",
        );
    }
    return (
        "
        CREATE TABLE `throttle` (
          `keyhash` char(64) NOT NULL,
          `bucket` varchar(64) NOT NULL,
          `window_start` bigint NOT NULL,
          `expire` bigint NOT NULL,
          `hits` int NOT NULL DEFAULT 0,
          PRIMARY KEY (`keyhash`),
          KEY `throttle_expire` (`expire`)
        ) ENGINE=InnoDB DEFAULT CHARSET=ascii COLLATE=ascii_bin;
    ",
    );
}

# ---------------------------------------------------------------------------------------------
# Pages/default
# ---------------------------------------------------------------------------------------------
sub gen_default_page {
    return tpl(<<'PERL', NAME => $name);
package Pages::default::default;

=head1 NAME

Pages::default::default - uvodni stranka webu {{NAME}}

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Uvodni stranka webu. Registrovane akce (?page=default&func=...):
      default     - vykresli Pages/default/main.html
      setlanguage - prepne jazyk podle parametru lang (pravidlo is_language), pri chybe vola error

=cut

sub new {
    my ($class, $self, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI      = $dbi;
    $LOG      = $log;
    $CONF     = $conf;
    $USER     = $user;
    $WEB      = $web;
    $VALIDATE = $validate;
    $ENTITIES = $entities;

    $self->{'func'}->{'default'}     = [];
    $self->{'func'}->{'setlanguage'} = [];

    $self->{'rules'}->{'setlanguage'}->{'lang'} = [['is_language', 'error_language', 'parameter']];
    $self->{'error'}->{'setlanguage'} = "error";

    bless $self, $class;
    return $self;
}

=head2 B<[Private] Site_Default($site)>

    Injektaz vzhledu Sites::Default (vola loader) - $WEB je od te chvile vzhled webu.

=cut

sub Site_Default {
    my ($self, $input) = @_;
    $WEB = $input;
}

=head2 B<[Private] Service_UserAccount($service)>

    Injektaz sluzby UserAccount - nahradi $USER objektem se stejnym API jako Libs::User,
    rozsirenym o ucet a skupiny uzivatele.

=cut

sub Service_UserAccount {
    my ($self, $input) = @_;
    $USER = $input;
}

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
    require Libs::Config;
    require Libs::Log;
    require Libs::Validate;
    require Libs::MyDBI;
    require Libs::Entities;
    require Services::UserAccount::UserAccount;
    require Sites::Default::Default;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Services::UserAccount::UserAccount;
    $WEB      = new Sites::Default::Default;
}

=head2 B<[Public] default()>

    Vykresli uvodni stranku (layout vzhledu + Pages/default/main.html).

=cut

sub default {
    my $self = shift;

    $WEB->setIDP("default");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(html_main => "Pages/default/main.html");
    return;
}

=head2 B<[Public] setlanguage()>

    Nastavi jazyk uzivatele podle parametru lang a znovu vykresli uvodni stranku.

=cut

sub setlanguage {
    my $self = shift;

    my $default = $CONF->getValue("http", "languages", ["CZE"])->[0];
    $USER->setLanguage($USER->getParam("lang", 0, $default));
    return $self->default();
}

=head2 B<[Public] error($error)>

    Chyby validace (pole klicu error_*): zobrazi je v messengeru; pri AJAX requestu vrati 400,
    jinak znovu vykresli stranku.

=cut

sub error {
    my ($self, $error) = @_;

    $WEB->setMessenger("Pages/default/msg.html", msg_error => $error);
    return 400 if ($USER->getParam("ajax_request", 0, undef));
    return $self->default();
}

1;
PERL
}

sub gen_default_main {
    return <<'HTML';
[% PROCESS templates/resource_bundle.tmpl %]
<div class="p-5 mb-4 bg-body-tertiary rounded-3">
  <h1 class="display-6">[% rb.home_title %]</h1>
  <p class="lead mb-0">[% rb.home_intro %]</p>
</div>
HTML
}

sub gen_msg_html {
    return "[% PROCESS templates/resource_bundle.tmpl %]\n\n[% INCLUDE templates/messenger.html %]\n";
}

sub gen_rb_default {
    my ($lang) = @_;
    return join("",
        "[% SET rb.home_title = " . tt_str($TITLE) . " %]\n",
        "[% SET rb.home_intro = " . tt_str(txt($lang, 'home_intro')) . " %]\n",
        "\n",
        "[% SET rb.msg.error_language = " . tt_str(txt($lang, 'error_language')) . " %]\n",
    );
}

# retezec pro Template Toolkit (dvojite uvozovky)
sub tt_str {
    my ($s) = @_;
    $s =~ s/\\/\\\\/g;
    $s =~ s/"/\\"/g;
    $s =~ s/\$/\\\$/g;
    return "\"$s\"";
}

# ---------------------------------------------------------------------------------------------
# Sites/Default
# ---------------------------------------------------------------------------------------------
sub gen_site {
    my $session_var    = $DB ? ', $SESSION' : '';
    my $session_inject = $DB ? <<'PERL' : '';

=head2 B<[Private] Service_Session($service)>

    Injektaz sluzby Session (vola loader) - messenger se uklada do DB session, ne do opts souboru.

=cut

sub Service_Session {
    my ($self, $input) = @_;
    $SESSION = $input;
}
PERL
    my $messenger_html = $DB ? "\n    \$tmpl{'messenger'} = \$self->getMessenger() if (\$self->existMessenger());\n" : "";
    my $messenger_ajax = $DB ? "\n    \$self->setAjax('messenger', \$self->getMessenger()) if (\$self->existMessenger());\n" : "";
    my $messenger_methods = $DB ? <<'PERL' : <<'PERL2';
=head2 B<[Public] setMessenger($tmpl,%tmpl)>

    Ulozi flash zpravu (vyrenderovanou sablonu $tmpl) do DB session (Services::Session),
    zobrazi se pri pristim printHtmlLayout/printAjaxLayout.

=cut

sub setMessenger {
    my ($self, $msg, %tmpl) = @_;
    $SESSION->setValue('messenger', $WEB->genTmpl($msg, %tmpl));
}

=head2 B<[Public] getMessenger()>

    Vrati flash zpravu ze session a smaze ji (zobrazi se jen jednou).

=cut

sub getMessenger {
    my $self = shift;
    my $msg = $SESSION->getValue('messenger');
    $SESSION->setValue('messenger', undef);
    return $msg;
}

=head2 B<[Public] existMessenger()>

    Vraci 1/undef podle toho, zda je v session ulozena flash zprava.

=cut

sub existMessenger {
    my $self = shift;
    return $SESSION->existKeyValue('messenger');
}
PERL
=head2 B<[Public] setMessenger($tmpl,%tmpl)>

    Flash zprava - deleguje na Libs::Web (uklada se do opts souboru uzivatele). Do stranky ji
    pri pristim printHtmlLayout/printAjaxLayout doplni Libs::Web sam.

=cut

sub setMessenger { my $self = shift; return $WEB->setMessenger(@_); }

=head2 B<[Public] getMessenger()>

    Vrati flash zpravu uzivatele a smaze ji (Libs::User; Libs::Web tuto metodu nema).

=cut

sub getMessenger { my $self = shift; return $USER->getMessenger(@_); }

=head2 B<[Public] existMessenger()>

    Vraci pravdu, kdyz ma uzivatel ulozenou flash zpravu.

=cut

sub existMessenger { my $self = shift; return $WEB->existMessenger(@_); }
PERL2
    my $komodo_session = $DB ? "    require Services::Session::Session;\n" : "";
    my $komodo_session2 = $DB ? "    \$SESSION  = new Services::Session::Session;\n" : "";

    return tpl(<<'PERL', NAME => $name, SESSION_VAR => $session_var, SESSION_INJECT => $session_inject, MESSENGER_HTML => $messenger_html, MESSENGER_AJAX => $messenger_ajax, MESSENGER_METHODS => $messenger_methods, KOMODO_SESSION => $komodo_session, KOMODO_SESSION2 => $komodo_session2);
package Sites::Default::Default;

=head1 NAME

Sites::Default::Default - vzhled webu {{NAME}} (layout, menu, messenger), fasada nad Libs::Web

=cut

use strict;

our ($AUTOLOAD);

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB{{SESSION_VAR}});

=head2 B<[Public] new($conf,$log,$validate,$dbi,$entities,$user,$web)>

    Vzhled webu: drzi cesty k layoutum (Sites/Default/layout_*.html) a doplnuje vychozi
    hodnoty do kazde sablony. Stranky ho dostavaji metodou Site_Default jako $WEB a volaji
    printHttpHeader / printHtmlHeader / printHtmlLayout / printAjaxLayout / setMessenger.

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
        'web_site'      => "default",
        'web_index'     => "/default",
        'layout_header' => "Sites/Default/layout_header.html",
        'layout_body'   => "Sites/Default/layout_body.html",
    };

    bless $self, $class;
    return $self;
}
{{SESSION_INJECT}}
=head2 B<[Public] getDefaultTemplateValues()>

    Vychozi promenne pro kazdou sablonu (web_site, web_index, layout_body). Sem patri data,
    ktera potrebuje layout na kazde strance (polozky menu, prihlaseny uzivatel, ...).

=cut

sub getDefaultTemplateValues {
    my $self = shift;

    return (
        'web_site'    => $self->{'web_site'},
        'web_index'   => $self->{'web_index'},
        'layout_body' => $self->{'layout_body'},
    );
}

=head2 B<[Public] printHtmlHeader(%tmpl)>

    Vytiskne <html><head> z layout_header.html (css = conf css.src_css).

=cut

sub printHtmlHeader {
    my ($self, %tmpl) = @_;

    $tmpl{'layout_header'} = $self->{'layout_header'} unless (exists($tmpl{'layout_header'}));
    $tmpl{'css'} = $CONF->getValue("css", "src_css", "static");

    $WEB->printHtmlHeader(%tmpl);
}

=head2 B<[Public] printHtmlLayout(%tmpl)>

    Vytiskne telo stranky: layout_body.html, ktery includuje html_main stranky. Doplni
    vychozi hodnoty (getDefaultTemplateValues) a messenger.

=cut

sub printHtmlLayout {
    my ($self, %tmpl) = @_;

    my %def = $self->getDefaultTemplateValues();
    foreach my $key (keys %def) {
        $tmpl{$key} = $def{$key} unless (exists($tmpl{$key}));
    }
{{MESSENGER_HTML}}
    $WEB->printHtmlLayout(%tmpl);
}

=head2 B<[Public] printAjaxLayout(%tmpl)>

    AJAX odpoved (JSON REPLACE): do kazdeho ajax_data doplni vychozi hodnoty a prida messenger.

=cut

sub printAjaxLayout {
    my ($self, %tmpl) = @_;

    if ((ref($tmpl{'ajax_tmpl'}) eq "ARRAY") and (ref($tmpl{'ajax_id'}) eq "ARRAY")) {

        my %defvalue = $self->getDefaultTemplateValues();

        if (ref($tmpl{'ajax_data'}) ne "ARRAY") {
            if (ref($tmpl{'ajax_data'}) eq "HASH") {
                $tmpl{'ajax_data'} = [$tmpl{'ajax_data'}];
            } else {
                $LOG->error("Invalid set AjaxLayout data !");
                $tmpl{'ajax_data'} = [{}];
            }
        }

        foreach my $hash (@{$tmpl{'ajax_data'}}) {
            foreach my $key (keys %defvalue) {
                $hash->{$key} = $defvalue{$key} unless (exists($hash->{$key}));
            }
        }
    }
{{MESSENGER_AJAX}}
    $WEB->printAjaxLayout(%tmpl);
}

{{MESSENGER_METHODS}}
# Ostatni metody deleguje na Libs::Web (explicitne ty nejpouzivanejsi, zbytek pres AUTOLOAD).
sub genTmpl               { my $self = shift; return $WEB->genTmpl(@_); }
sub printHttpHeader       { my $self = shift; return $WEB->printHttpHeader(@_); }
sub setIDP                { my $self = shift; return $WEB->setIDP(@_); }
sub getIDP                { my $self = shift; return $WEB->getIDP(@_); }
sub setAjax               { my $self = shift; return $WEB->setAjax(@_); }
sub renderReplaceJSON     { my $self = shift; return $WEB->renderReplaceJSON(@_); }
sub getScriptName         { my $self = shift; return $WEB->getScriptName(@_); }
sub getValue              { my $self = shift; return $WEB->getValue(@_); }
sub convertToRewrite      { my $self = shift; return $WEB->convertToRewrite(@_); }
sub getResourceBundleList { my $self = shift; return $WEB->getResourceBundleList(@_); }

=head2 B<[Private] AUTOLOAD(...)>

    Nezname metody deleguje na Libs::Web.

=cut

sub AUTOLOAD {
    my $self = shift;
    my $name = $AUTOLOAD;
    $name =~ s/.*://;
    return if ($name =~ /^DESTROY$/);
    return $WEB->$name(@_);
}

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
    require Libs::Config;
    require Libs::Log;
    require Libs::Validate;
    require Libs::MyDBI;
    require Libs::Web;
    require Libs::Entities;
    require Libs::User;
{{KOMODO_SESSION}}    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $ENTITIES = new Libs::Entities;
    $DBI      = new Libs::MyDBI;
    $WEB      = new Libs::Web;
    $USER     = new Libs::User;
{{KOMODO_SESSION2}}}

1;
PERL
}

# Hlavicka dokumentu. Atribut <html lang> plni promenna lang_code enginu (CZE -> cs, EN -> en, ...; conf
# http.lang_codes ji doplnuje), metadata a token csrf-token pro AJAX (pwe.js) vklada templates/meta.html.
# POZOR: soubor je doslova i v docs/07-vzhled-site.md (blok "kostra-web"), shodu hlida PWE/t/29-tools-security.t.
sub gen_layout_header {
    return <<'HTML';
<!DOCTYPE html>
<html lang="[% lang_code | html %]" data-bs-theme="light">
  <head>
    [% PROCESS templates/resource_bundle.tmpl %]
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>[% IF title || meta.title %][% title || meta.title | html %] | [% END %][% conf_title | html %]</title>
    [% # popis, klicova slova, robots a canonical ($WEB->setMeta, jinak conf http.description / http.keywords) a token csrf-token pro pwe.js %]
    [% INCLUDE templates/meta.html %]
    [% # Bootstrap 5.3, Font Awesome 6, jQuery 4 a pwe.js se serviruji z enginu (PWE/assets) %]
    [% # web_root = koren webu ("/"): odkazy na soubory plati i ze stranky s hezkou adresou (/clanek/abc) %]
    <link rel="stylesheet" href="[% web_root | html %]assets/css/bootstrap-5.3.8/bootstrap.min.css" />
    <link rel="stylesheet" href="[% web_root | html %]assets/css/fontawesome-free-6.4.2/all.min.css" />
    [% IF css == "static" %]
    <link rel="stylesheet" href="[% web_root | html %]static/css/site.css?v=[% start_time | uri | html %]" />
    [% ELSE %]
    <link rel="stylesheet" href="[% script_name | html %]?page=css&amp;func=default&amp;random=[% random_number | uri | html %]" />
    [% END %]
    <script src="[% web_root | html %]assets/javascript/jquery-4.0.0/jquery-4.0.0.min.js"></script>
    <script src="[% web_root | html %]assets/javascript/bootstrap-5.3.8/bootstrap.bundle.min.js"></script>
    <script src="[% web_root | html %]assets/javascript/ajaxprogress.js?v=[% start_time | uri | html %]"></script>
    <script src="[% web_root | html %]assets/javascript/pwe.js?v=[% start_time | uri | html %]"></script>
  </head>
HTML
}

sub gen_layout_body {
    # ucty (--accounts): stranka account - prihlaseni, pro prihlaseneho prehled uctu a odhlaseni
    my $account = $opt{'accounts'}
        ? "        <li class=\"nav-item\"><a class=\"nav-link[% IF idp == \"account\" %] active[% END %]\" href=\"[% pwe.url(page='account') | html %]\">[% rb.menu_account %]</a></li>\n"
        : '';
    return tpl(<<'HTML', MENU_ACCOUNT => $account);
<body>
[% PROCESS templates/resource_bundle.tmpl %]
<nav class="navbar navbar-expand-lg bg-body-tertiary border-bottom mb-4">
  <div class="container">
    <a class="navbar-brand" href="[% script_name | html %]">[% rb.site_brand %]</a>
    <button class="navbar-toggler" type="button" data-bs-toggle="collapse" data-bs-target="#pwe-navbar" aria-controls="pwe-navbar" aria-expanded="false" aria-label="Toggle navigation">
      <span class="navbar-toggler-icon"></span>
    </button>
    <div class="collapse navbar-collapse" id="pwe-navbar">
      <ul class="navbar-nav me-auto">
        <li class="nav-item"><a class="nav-link[% IF idp == "default" %] active[% END %]" href="[% script_name | html %]?page=default&amp;func=default">[% rb.menu_home %]</a></li>
      </ul>
      <ul class="navbar-nav ms-auto">
{{MENU_ACCOUNT}}        [% IF languages.size > 1 %][% FOREACH l IN languages %]<li class="nav-item"><a class="nav-link[% IF use_language == l %] active fw-bold[% END %]" href="[% script_name | html %]?page=default&amp;func=setlanguage&amp;lang=[% l | uri | html %]">[% l | html %]</a></li>[% END %][% END %]
        [% IF conf_development %]<li class="nav-item"><a class="nav-link" href="#" data-bs-toggle="modal" data-bs-target="#DumpData">DataDump</a></li>[% END %]
      </ul>
    </div>
  </div>
</nav>

<div class="container">
  <div id="messenger">[% messenger %]</div>
  [% IF html_main %][% INCLUDE $html_main %][% ELSIF print_main %][% print_main %][% END %]
</div>

[% INCLUDE Sites/Default/layout_footer.html %]
</body>
</html>
HTML
}

sub gen_layout_footer {
    return <<'HTML';
<footer class="container py-4 text-body-secondary small pwe-footer">
  <hr />
  <p class="mb-0">[% rb.footer_text %][% IF consent.enabled %] &middot; <a href="#" data-pwe-consent-action="open">[% rb.consent.open || consent.labels.open %]</a>[% END %]</p>
</footer>
[% # lista souhlasu s cookies; bez kategorii v sekci consent konfigurace nevypise nic %]
[% INCLUDE templates/cookie_consent.html %]
[% IF conf_development %]
<!-- Vypis dat sablony (jen pwe.development = 1) -->
<div class="modal fade" id="DumpData" tabindex="-1" aria-labelledby="DumpDataLabel" aria-hidden="true">
  <div class="modal-dialog modal-xl modal-dialog-scrollable">
    <div class="modal-content">
      <div class="modal-header">
        <h1 class="modal-title fs-5" id="DumpDataLabel">Dump template data</h1>
        <button type="button" class="btn-close" data-bs-dismiss="modal" aria-label="Close"></button>
      </div>
      <div class="modal-body">
        [% INCLUDE templates/DumpData.tmpl %]
      </div>
      <div class="modal-footer">
        <button type="button" class="btn btn-secondary" data-bs-dismiss="modal">Close</button>
      </div>
    </div>
  </div>
</div>
[% END %]
HTML
}

sub gen_rb_site {
    my ($lang) = @_;
    return join("",
        "[% SET rb.site_brand = " . tt_str($TITLE) . " %]\n",
        "[% SET rb.menu_home = " . tt_str(txt($lang, 'menu_home')) . " %]\n",
        ($opt{'accounts'} ? "[% SET rb.menu_account = " . tt_str(txt($lang, 'menu_account')) . " %]\n" : ()),
        "[% SET rb.footer_text = " . tt_str(txt($lang, 'footer')) . " %]\n",
        "\n",
        "[% # titulky flash zprav (templates/messenger.html) %]\n",
        "[% SET rb.messanger_allright_title = " . tt_str(txt($lang, 'ok_title')) . " %]\n",
        "[% SET rb.messanger_error_title = " . tt_str(txt($lang, 'error_title')) . " %]\n",
    );
}

sub gen_site_css {
    return tpl(<<'CSS', NAME => $name);
/* Vlastni styly webu {{NAME}}. Bootstrap 5.3.8, Font Awesome 6.4.2, jQuery 4.0.0 a pwe.js
   se serviruji z enginu (PWE/assets) - sem patri jen to, co je specificke pro tento web. */

body { padding-bottom: 2rem; }

#messenger .alert { margin-top: 1rem; }

/* mena za cenou z templates/niceprice.tmpl si drzi velikost pismen i v nadpisu s text-transform */
.pwe-currency { text-transform: none !important; }

.pwe-footer { font-size: 90%; }
CSS
}

# ---------------------------------------------------------------------------------------------
# Services/UserAccount
# ---------------------------------------------------------------------------------------------
sub gen_useraccount_file {
    return tpl(<<'PERL', NAME => $name);
package Services::UserAccount::UserAccount;

=head1 NAME

Services::UserAccount::UserAccount - ucet a skupiny uzivatele webu {{NAME}} (varianta bez databaze)

=cut

use strict;
our ($AUTOLOAD);

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

=head2 B<[Public] new($conf,$log,$validate,$dbi,$entities,$user,$web)>

    Sluzba uzivatelskeho uctu. Web bez databaze nema session v DB, stav uzivatele drzi
    Libs::User (opts soubor). Do stranek se injektuje metodou Service_UserAccount a nahrazuje
    $USER (nezname metody deleguje na Libs::User).

    POZOR: ve vyvojovem rezimu (conf pwe.development = 1, vychozi 0) dostane KAZDY navstevnik
    skupinu 'admin' - zkratka pro vyvoj stranek s pravy, nez web dostane prihlaseni. V provozu
    musi byt pwe.development 0 (image webu ho ma zapecene). Skutecne prihlaseni doplnte do
    newRequest a zkratku pak odstrante.

=cut

sub new {
    my ($class, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI      = $dbi;
    $LOG      = $log;
    $USER     = $user;
    $WEB      = $web;
    $CONF     = $conf;
    $VALIDATE = $validate;
    $ENTITIES = $entities;

    my $self = {'account' => {}, 'group' => {}};

    bless $self, $class;
    return $self;
}

=head2 B<[Public] newRequest()>

    Zacatek requestu (vola Libs::Services). Nastavi skupiny uzivatele: jen ve vyvojovem rezimu
    (pwe.development = 1) admin, jinak zustava vychozi guest.

=cut

sub newRequest {
    my $self = shift;

    $self->{'account'} = {};
    $self->{'group'}   = {};

    # TODO prihlaseni: podle opts ($USER->getOpts) nacist ucet a skupiny uzivatele ($USER->addGroup).
    #      Akce prihlaseni: jen POST ($self->{'method'}->{'login'} = ['POST']), formular s tokenem
    #      (INCLUDE templates/csrf.html) a po overeni hesla $USER->regenerateSid() - nove session id.
    #      Akce odhlaseni: take jen POST a v ni $USER->destroySession() (zahodi stav session i jeji id).

    # jen vyvojovy rezim: skupina admin pro vsechny (Libs::Config hodnotu cte prisne - 1/true/yes/on)
    if ($CONF->getValue("pwe", "development", 0)) {
        $self->{'group'}->{'admin'} = 1;
        $USER->deleteGroup('guest');
        $USER->addGroup('admin');
    }
}

=head2 B<[Public] getAccount()>

    Vraci hash dat uctu prihlaseneho uzivatele (prazdny, dokud neni implementovano prihlaseni).

=cut

sub getAccount {
    my $self = shift;
    return $self->{'account'};
}

=head2 B<[Public] getGroup()>

    Vraci hash skupin uzivatele podle teto sluzby (napr. { admin => 1 }).

=cut

sub getGroup {
    my $self = shift;
    return $self->{'group'};
}

=head2 B<[Public] flush()>

    Konec requestu: vynuluje ucet a skupiny v objektu.

=cut

sub flush {
    my $self = shift;
    $self->{'account'} = {};
    $self->{'group'}   = {};
}

=head2 B<[Private] AUTOLOAD(...)>

    Nezname metody deleguje na Libs::User (getParam, getSid, setLanguage, ...).

=cut

sub AUTOLOAD {
    my $self = shift;
    my $name = $AUTOLOAD;
    $name =~ s/.*://;
    return if ($name =~ /^DESTROY$/);
    return $USER->$name(@_);
}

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
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Libs::Web;
}

1;
PERL
}

sub gen_useraccount_db {
    my $acc = $opt{'accounts'};

    # texty, kterymi se sluzba s ucty (--accounts) lisi od sluzby, do ktere si web prihlaseni doplni sam
    my %v = (
        NAME       => $name,
        ACC_VAR    => ($acc ? ', $ACCOUNTS' : ''),
        ACC_KOMODO_REQUIRE => ($acc ? "    require Services::Accounts::Accounts;\n" : ''),
        ACC_KOMODO_NEW     => ($acc ? "    \$ACCOUNTS = new Services::Accounts::Accounts;\n" : ''),
    );
    $v{'POD_NEW'} = $acc ? <<'POD' : <<'POD';
    Sluzba uzivatelskeho uctu nad Services::Session (tabulka session v DB) a Services::Accounts
    (tabulka account). V kazdem requestu nacte session, prihlaseny ucet a jeho skupiny. Do stranek
    se injektuje metodou Service_UserAccount a nahrazuje $USER (nezname metody deleguje na
    Session -> Libs::User).

    POZOR: ve vyvojovem rezimu (conf pwe.development = 1, vychozi 0) dostane KAZDY navstevnik
    skupinu 'admin'. V provozu musi byt pwe.development 0 (image webu ho ma zapecene).
POD
    Sluzba uzivatelskeho uctu nad Services::Session (tabulka session v DB). V kazdem requestu
    nacte session, ucet a skupiny uzivatele. Do stranek se injektuje metodou
    Service_UserAccount a nahrazuje $USER (nezname metody deleguje na Session -> Libs::User).

    POZOR: ve vyvojovem rezimu (conf pwe.development = 1, vychozi 0) dostane KAZDY navstevnik
    skupinu 'admin' - zkratka pro vyvoj stranek s pravy, nez web dostane prihlaseni. V provozu
    musi byt pwe.development 0 (image webu ho ma zapecene). Skutecne prihlaseni doplnte do
    newRequest a zkratku pak odstrante.
POD
    $v{'ACC_INJECT'} = $acc ? <<'PERL' : '';

=head2 B<[Private] Service_Accounts($service)>

    Injektaz sluzby Accounts (vola loader): prihlaseny ucet.

=cut

sub Service_Accounts {
    my ($self, $input) = @_;
    $ACCOUNTS = $input;
}
PERL
    $v{'POD_NEWREQUEST'} = $acc ? <<'POD' : <<'POD';
    Zacatek requestu (vola Libs::Services): nacte/zalozi session (Services::Session::newSession),
    prevezme prihlaseny ucet a jeho skupiny ze sluzby Accounts; ve vyvojovem rezimu
    (pwe.development = 1) navic skupina admin.
POD
    Zacatek requestu (vola Libs::Services): nacte/zalozi session (Services::Session::newSession),
    vynuluje ucet a nastavi skupiny - jen ve vyvojovem rezimu (pwe.development = 1) admin,
    jinak zustava guest.
POD
    $v{'LOGIN'} = $acc ? <<'PERL' : <<'PERL';
    # prihlaseny ucet: Services::Accounts ho nacte podle sloupce uid session a nastavi $USER uid a skupiny
    my $account = $ACCOUNTS->current();
    if ($account) {
        $self->{'account'} = $account;
        $self->{'group'}->{$_} = 1 foreach (grep { length($_) } ($ACCOUNTS->conf('group'), @{$account->{'groups'}}));
    }
PERL
    # TODO prihlaseni: podle hodnoty v session (napr. $SESSION->getValue('uid')) nacist ucet
    #      z vlastni entity a nastavit skupiny ($USER->addGroup('user')).
    #      Akce prihlaseni: jen POST ($self->{'method'}->{'login'} = ['POST']), formular s tokenem
    #      (INCLUDE templates/csrf.html) a po overeni hesla $USER->regenerateSid() - nove session id.
    #      Akce odhlaseni: take jen POST a v ni $USER->destroySession() (zahodi radek session i jeji id).
PERL
    $v{'POD_GETACCOUNT'} = $acc
        ? "    Vraci hash uctu prihlaseneho uzivatele (uid, email, name, groups, ...), prazdny hash, kdyz\n    nikdo prihlasen neni.\n"
        : "    Vraci hash dat uctu prihlaseneho uzivatele (prazdny, dokud neni implementovano prihlaseni).\n";

    return tpl(<<'PERL', %v);
package Services::UserAccount::UserAccount;

=head1 NAME

Services::UserAccount::UserAccount - ucet a skupiny uzivatele webu {{NAME}} nad Services::Session

=cut

use strict;
our ($AUTOLOAD);

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $SESSION{{ACC_VAR}});

=head2 B<[Public] new($conf,$log,$validate,$dbi,$entities,$user,$web)>

{{POD_NEW}}
=cut

sub new {
    my ($class, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI      = $dbi;
    $LOG      = $log;
    $USER     = $user;
    $WEB      = $web;
    $CONF     = $conf;
    $VALIDATE = $validate;
    $ENTITIES = $entities;

    my $self = {'session' => {}, 'account' => {}, 'group' => {}};

    bless $self, $class;
    return $self;
}

=head2 B<[Private] Service_Session($service)>

    Injektaz sluzby Session (vola loader).

=cut

sub Service_Session {
    my ($self, $input) = @_;
    $SESSION = $input;
}
{{ACC_INJECT}}
=head2 B<[Public] newRequest()>

{{POD_NEWREQUEST}}
=cut

sub newRequest {
    my $self = shift;

    $self->{'session'} = $SESSION->newSession();
    $self->{'account'} = {};
    $self->{'group'}   = {};

{{LOGIN}}
    # jen vyvojovy rezim: skupina admin pro vsechny (Libs::Config hodnotu cte prisne - 1/true/yes/on)
    if ($CONF->getValue("pwe", "development", 0)) {
        $self->{'group'}->{'admin'} = 1;
        $USER->deleteGroup('guest');
        $USER->addGroup('admin');
    }
}

=head2 B<[Public] setLanguage($lang)>

    Nastavi jazyk uzivatele do session (perzistentne) i do Libs::User pro aktualni request.

=cut

sub setLanguage {
    my ($self, $lang) = @_;
    $SESSION->setValue('lang', $lang);
    $USER->setLanguage($lang);
}

=head2 B<[Public] getSession()>

    Vraci hash dat session (sid, ipaddres, useragent, lang, expire, ...).

=cut

sub getSession {
    my $self = shift;
    return $self->{'session'};
}

=head2 B<[Public] getAccount()>

{{POD_GETACCOUNT}}
=cut

sub getAccount {
    my $self = shift;
    return $self->{'account'};
}

=head2 B<[Public] getGroup()>

    Vraci hash skupin uzivatele podle teto sluzby (napr. { admin => 1 }).

=cut

sub getGroup {
    my $self = shift;
    return $self->{'group'};
}

=head2 B<[Public] flush()>

    Konec requestu: vynuluje session, ucet a skupiny v objektu (zapis session do DB dela
    Services::Session::flush).

=cut

sub flush {
    my $self = shift;
    $self->{'session'} = {};
    $self->{'account'} = {};
    $self->{'group'}   = {};
}

=head2 B<[Private] AUTOLOAD(...)>

    Nezname metody deleguje na Services::Session (a ta dale na Libs::User).

=cut

sub AUTOLOAD {
    my $self = shift;
    my $name = $AUTOLOAD;
    $name =~ s/.*://;
    return if ($name =~ /^DESTROY$/);
    return $SESSION->$name(@_);
}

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
{{ACC_KOMODO_REQUIRE}}    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Libs::Web;
    $SESSION  = new Services::Session::Session;
{{ACC_KOMODO_NEW}}}

1;
PERL
}

# ---------------------------------------------------------------------------------------------
# Docker / provoz
# ---------------------------------------------------------------------------------------------
# Dockerfile webu: jednotna sablona pro vsechny weby (lisi se nazvem webu, PWE_PROFILE a zakladem).
# Image webu = zavislostni image + engine + web:
#   - jediny FROM = zavislostni image BEZ kodu enginu: pwe-base pro web bez databaze, pwe-${PWE_PROFILE} pro
#     web s databazi (PWE::ToolEnv::dockerfile_base),
#   - engine se kopiruje z kontextu sestaveni (koren repozitare): LICENSE a vsechny polozky adresare PWE/
#     krome PWE::ToolEnv::engine_image_excludes() (t, docker, tools). Vycet COPY je zamerne vyslovny (zadne mazani
#     v image, zadny COPY --from jineho image); PWE/t/14-tools.t hlida, ze pokryva kazdou polozku PWE/ - nova
#     polozka enginu = doplnit ji sem,
#   - web z webapps/<web>.
# ENTRYPOINT sablona nenastavuje a web zadny entrypoint.sh nema: image webu ho dedi ze zakladniho image
# (zdroj PWE/docker/entrypoint.sh).
# POZOR pri uprave: prikaz RUN sablony spousti i PWE/t/14-tools.t (v kontejneru s repozitarem v /PWE), mimo
# docker build. Zadny RUN sablony proto nesmi nic mazat ani zapisovat mimo pracovni adresar webu.
# Radek FROM a vycet COPY sablony cte PWE/tools/check-webapp.pl (kontrola Dockerfile webu).
sub gen_dockerfile {
    my $profile = $DB ? $DB : 'static';
    my $image   = lc($name);                 # jmeno image v ukazkach buildu: mujweb.web -> mujweb-web
    $image =~ s/[^a-z0-9]+/-/g;
    $image =~ s/^-+|-+$//g;
    $image = 'web' unless (length($image));
    my $base      = dockerfile_base($profile);                 # pwe-base | pwe-${PWE_PROFILE}
    my $base_name = $DB ? 'pwe-<profil>' : $base;              # zaklad v komentarich
    my $base_what = $DB
        ? 'Perl, knihovny enginu, DB ovladac podle PWE_PROFILE a entrypoint'
        : 'Perl, knihovny enginu a entrypoint (bez DB ovladacu - web bez databaze)';
    my $profile_arg = $DB
        ? 'profil databaze: mariadb | mysql | postgres (urcuje zaklad pwe-<profil> a conf/database.conf)'
        : 'static = web bez databaze (zaklad pwe-base). Web s databazi ma jiny zaklad: vygeneruj Dockerfile s --db';
    return tpl(<<'DOCKER', NAME => $name, PROFILE => $profile, IMAGE => $image, BASE => $base, BASE_NAME => $base_name, BASE_WHAT => $base_what, PROFILE_ARG => $profile_arg);
# Image webu {{NAME}} = zavislostni image PWE + engine + tento web:
#   - zaklad {{BASE_NAME}}: {{BASE_WHAT}};
#     kod enginu ani zadny web v nem neni,
#   - engine z kontextu sestaveni (adresar PWE/ repozitare enginu bez PWE/t, PWE/docker a PWE/tools) do /PWE/PWE,
#   - tento web z webapps/{{NAME}} do /PWE/webapps/{{NAME}}.
#
# Sestaveni VZDY z korene repozitare enginu (kontext "."): engine i web se berou z pracovni kopie, verze enginu
# v image = PWE/VERSION v okamziku sestaveni (v image /PWE/PWE/VERSION). Co se do image nedostane, urcuje tamni
# .dockerignore: docasna data webu (ramdisk, log, sessions, uploadfile, temp), conf/local.env, conf/database.conf
# a soukrome klice a mistni promenne prostredi (*.pem, *.key, *.p12, *.pfx, *.env) - ty v CELEM adresari
# webu, ne jen pod conf/. Kontejner je dostava mountem nebo jako Secret.
#
#   # nad nejnovejsim zavislostnim image (vychozi PWE_IMAGE_TAG=latest; z registru nebo z lokalniho Dockeru po make images)
#   docker build -t {{IMAGE}} -f webapps/{{NAME}}/Dockerfile .
#
#   # zavislosti pripnute na verzi enginu: tag image {{BASE_NAME}} = obsah PWE/VERSION
#   docker build --build-arg PWE_IMAGE_TAG="$(cat PWE/VERSION)" -t {{IMAGE}}:1.0 -f webapps/{{NAME}}/Dockerfile .
#
# Prosty "docker build" stavi vychozim builderem Dockeru (ovladac docker): image z lokalniho Dockeru
# pouzije a do registru jde jen pro ty, ktere tam nejsou. "docker buildx build" (a prosty "docker build"
# s nastavenou promennou BUILDX_BUILDER) stavi vybranym builderem; je-li typu docker-container, lokalni
# image nevidi a hleda je v registru - pak pridej --builder <builder s ovladacem docker> --load
# (Docker Desktop: desktop-linux, Linux: default).
#
# Argumenty buildu:
#   PWE_IMAGE_REGISTRY   registr a jmenny prostor zavislostnich image PWE
#   PWE_IMAGE_TAG        tag image {{BASE_NAME}}: verze enginu (napr. 2.2.1), nebo latest
#   PWE_PROFILE          {{PROFILE_ARG}}
ARG PWE_IMAGE_REGISTRY=ghcr.io/kukam
ARG PWE_IMAGE_TAG=latest
ARG PWE_PROFILE={{PROFILE}}

FROM ${PWE_IMAGE_REGISTRY}/{{BASE}}:${PWE_IMAGE_TAG}
ARG PWE_IMAGE_REGISTRY
ARG PWE_IMAGE_TAG
ARG PWE_PROFILE

# Engine z kontextu sestaveni do /PWE/PWE: vsechny polozky adresare PWE/ krome testu (PWE/t), sestaveni
# zavislostnich image (PWE/docker) a nastroju pro vyvojare (PWE/tools). Vycet musi byt uplny - make check (PWE/tools/check-webapp.pl) upozorni,
# kdyz v nem nektera polozka enginu chybi (napr. po aktualizaci enginu: pak Dockerfile vygeneruj znovu).
# Poradi od nejmene po nejcasteji menene. COPY --link: vrstva nezavisi na vrstvach pod sebou - zmena zakladu
# ji nezneplatni a image webu nad stejnym enginem ji sdili.
COPY --link LICENSE /PWE/LICENSE
COPY --link PWE/assets /PWE/PWE/assets
COPY --link PWE/templates /PWE/PWE/templates
COPY --link PWE/Entities /PWE/PWE/Entities
COPY --link PWE/Services /PWE/PWE/Services
COPY --link PWE/Sites /PWE/PWE/Sites
COPY --link PWE/Pages /PWE/PWE/Pages
COPY --link PWE/Libs /PWE/PWE/Libs
COPY --link PWE/pwe.fcgi PWE/debug.cgi PWE/favicon.ico PWE/README.md PWE/CHANGELOG.md PWE/VERSION /PWE/PWE/

# Web (bez toho, co vynechava .dockerignore - viz zahlavi).
COPY --link webapps/{{NAME}} /PWE/webapps/{{NAME}}

# PWE_CONF_pwe_core=/PWE/PWE nastavuje uz zakladni image. PWE_PROFILE = profil, pro ktery je image sestaveny.
# Za behu ho lze prepsat (-e PWE_PROFILE=...) jen na profil, jehoz ovladac zakladni image obsahuje:
# pwe-mariadb a pwe-mysql umi mariadb i mysql (engine pro oba pouziva DBD::mysql), pwe-postgres jen
# postgres, pwe-base zadnou databazi. Entrypoint pak conf/database.conf presmeruje na novy profil.
# PWE_CONF_pwe_development=0: image je vzdy v provoznim rezimu, at ma conf/web.conf jakoukoli hodnotu
# (vyvojovy rezim dava skupinu admin vsem navstevnikum a vypisuje data sablon - do provozu nepatri).
ENV PWE_CONF_pwe_home=/PWE/webapps/{{NAME}} \
    PWE_PROFILE=${PWE_PROFILE} \
    PWE_CONF_pwe_development=0

# Popisky image webu. Jinak by se zdedily popisky zakladniho image (nazev, popis, repozitar a licence
# zavislostniho image PWE), ktere o image webu neplati. version, source a licenses jsou proto prazdne - dopln
# verzi, adresu repozitare a licenci webu; base.name = image, ze ktereho je image webu sestaveny (verzi
# enginu v image rika soubor /PWE/PWE/VERSION).
LABEL org.opencontainers.image.title="{{NAME}}" \
      org.opencontainers.image.description="Web {{NAME}} nad PWE (Perl Web Engine): engine v /PWE/PWE, web v /PWE/webapps/{{NAME}}" \
      org.opencontainers.image.version="" \
      org.opencontainers.image.source="" \
      org.opencontainers.image.licenses="" \
      org.opencontainers.image.base.name="${PWE_IMAGE_REGISTRY}/{{BASE}}:${PWE_IMAGE_TAG}"

WORKDIR /PWE/webapps/{{NAME}}

# Pracovni adresare a conf/database.conf (symlink na konfiguraci profilu, pokud ji web ma) vznikaji uz pri
# buildu. Image tak jde spustit i s korenovym souborovym systemem jen pro cteni (docker run --read-only,
# Kubernetes readOnlyRootFilesystem) - engine ale do ramdisk, sessions, uploadfile a log zapisuje, takze
# tyto ctyri adresare pak musi byt zapisovatelne (tmpfs nebo volume pres adresare z image); bez
# zapisovatelneho ramdisk neobslouzi ani jeden request. Entrypoint dela totez pri startu - kvuli prepsani
# PWE_PROFILE a mountum pres adresar webu.
# Ctyri pracovni adresare patri uzivateli, pod kterym engine bezi (viz USER nize) - nic jineho v image ne.
RUN set -eu; \
    mkdir -p ramdisk/templates sessions uploadfile log; \
    if [ -f "conf/${PWE_PROFILE}.conf" ] && { [ -L conf/database.conf ] || [ ! -e conf/database.conf ]; }; then \
        ln -sfn "${PWE_PROFILE}.conf" conf/database.conf; \
    fi; \
    chown -R 10001:10001 ramdisk sessions uploadfile log

# Engine nebezi jako root, ale pod neprivilegovanym uid 10001 (cislo, ne jmeno: Kubernetes s runAsNonRoot
# overuje cislo; ucet v /etc/passwd byt nemusi). Proces tak smi zapisovat jen do ramdisk, sessions,
# uploadfile a log - kod enginu, kod webu ani conf/ prepsat nemuze. Dusledky:
#   - svazek pripojeny pres pracovni adresar musi byt pro uid 10001 zapisovatelny (novy pojmenovany svazek
#     Dockeru prevezme vlastnika z image; existujici svazek z drivejsiho image patri rootovi: jednou
#     "chown -R 10001:10001"; tmpfs: --tmpfs <adresar>:uid=10001,gid=10001; Kubernetes: emptyDir nebo fsGroup 10001),
#   - PWE_PROFILE jde za behu prepsat jen na profil, na ktery conf/database.conf uz ukazuje (conf/ patri rootovi),
#   - stranka css v rezimu scss neulozi prelozeny styl do static/ (preklada pri kazdem requestu): nasmeruj
#     css.scss_out do ramdisk/, nebo styl preloz pri sestaveni.
USER 10001:10001

# ENTRYPOINT se dedi ze zakladniho image (/usr/local/bin/entrypoint.sh z pwe-base), web vlastni nema.
CMD ["perl", "/PWE/PWE/pwe.fcgi"]
DOCKER
}

sub gen_htaccess {
    return <<'HTACCESS';
# Apache: ochrana pro pripad, ze je adresar webu dostupny primo (DocumentRoot / Alias). Verejne jsou JEN
# assets/, static/, uploadfile/, favicon.ico, robots.txt a .well-known/ (ACME) - vse ostatni (conf/, Pages/,
# log/, sessions/, .git, vars, Dockerfile, ...) Apache odmitne (403) a patri enginu (FastCGI). Je to seznam povolenych cest,
# ne zakazanych pripon: novy soubor ve webu je neverejny, dokud ho sem nekdo neprida.
# Vyzaduje mod_rewrite a AllowOverride FileInfo; bez mod_rewrite Apache odpovi 500 (nic nevyda).
RewriteEngine On
# soubory a adresare zacinajici teckou (.git, .htaccess, .env) - krome .well-known (ACME)
RewriteRule (^|/)\.(?!well-known/) - [F,L]
# cokoli mimo povolene cesty (prazdna cesta = koren webu, pwe.fcgi = puvodni rezim se symlinkem na engine)
RewriteRule !^(?:(?:assets|static|uploadfile|\.well-known)/|favicon\.ico$|robots\.txt$|pwe\.fcgi$|$) - [F,L]

<IfModule mod_headers.c>
    # prohlizec nesmi hadat typ souboru podle obsahu (nahrane soubory)
    Header always set X-Content-Type-Options "nosniff"
    <FilesMatch "\.(jpg|jpeg|png|gif|webp|woff2)$">
        Header set Cache-Control "max-age=604800, public"
    </FilesMatch>
    <FilesMatch "\.(js|css)$">
        Header set Cache-Control "max-age=172800, proxy-revalidate"
    </FilesMatch>
</IfModule>
HTACCESS
}

# .gitignore webu: web ma vlastni repozitar (koren = adresar webu), .gitignore repozitare enginu v nem neplati.
sub gen_gitignore {
    return <<'GITIGNORE';
# Docasna data a mistni nastaveni webu - do repozitare nepatri.
/ramdisk/
/sessions/
/uploadfile/
/log/
/temp/
# mistni promenne prostredi (hesla k SMTP a databazi) a symlink na konfiguraci profilu
/conf/local.env
/conf/database.conf
/conf/*_daomap.dump
*.env
# soukrome klice a uloziste klicu
*.pem
*.key
*.p12
*.pfx
*.jks
*.keystore
.DS_Store
GITIGNORE
}

sub gen_vars {
    return <<'VARS';
# Ladeni z prikazove radky (v kontejneru s Perl zavislostmi, engine v /PWE/PWE):
#
#   . vars
#   QUERY_STRING='page=default&func=default' perl /PWE/PWE/pwe.fcgi
#
# Pohodlneji z hostitele (z korene repozitare): PWE/tools/pwe-cgi.sh <web> 'page=default&func=default'

export PERL5LIB="$(pwd):/PWE/PWE"
export PWE_CONF_pwe_home="$(pwd)/"
export PWE_CONF_pwe_core=/PWE/PWE/
export SCRIPT_FILENAME=/pwe.fcgi
export REQUEST_METHOD=GET
unset FCGI_SOCKET_PATH
VARS
}

sub gen_readme {
    my $dbtext = $DB
        ? "s databází (`conf/$DB.conf`, migrace `conf/$DB.dbversion`, session v DB přes `Services::Session`)"
        : "bez databáze (stav uživatele v souborech `sessions/`)";
    my $profile    = $DB ? $DB : 'static';
    my $drivertext = $DB ? ' a ovladač databáze' : '';
    my $baseimage  = profile_image($profile);    # pwe-base (bez databaze) | pwe-<profil>
    my $uploadtext = 'nahrávání souborů vypnuté (`pwe.cgi_disableupload => 1`), tělo requestu nejvýše 1 MB (`pwe.cgi_maxfilesize`)';
    my $healthtext = $DB ? '; ověří i spojení s databází (při výpadku 503)' : '';
    my $throttletext = $DB
        ? 'v tabulce `throttle`, společné všem kontejnerům webu'
        : 'v souborech `ramdisk/throttle/` — každý kontejner webu má vlastní';
    my $accountrow = $opt{'accounts'}
        ? 'účet a skupiny uživatele: přihlášený účet a jeho skupiny bere ze služby `Accounts` enginu (ve vývojovém režimu `pwe.development = 1` má navíc každý návštěvník skupinu `admin`)'
        : 'účet a skupiny uživatele; přihlášení doplň do `newRequest` (jen ve vývojovém režimu `pwe.development = 1` má každý návštěvník skupinu `admin`)';
    my $accounttext = $opt{'accounts'} ? gen_readme_accounts() : '';
    return tpl(<<'MD', ACCOUNTROW => $accountrow, ACCOUNTTEXT => $accounttext, NAME => $name, TITLE => $TITLE, DBTEXT => $dbtext, PROFILE => $profile, BASEIMAGE => $baseimage, DRIVERTEXT => $drivertext, LANGS => join(", ", @LANGS), UPLOADTEXT => $uploadtext, HEALTHTEXT => $healthtext, THROTTLETEXT => $throttletext);
# {{TITLE}}

Web postavený nad enginem [PWE](../../docs/README.md), varianta {{DBTEXT}}.
Jazyky: {{LANGS}}. Vygenerováno skriptem `PWE/tools/new-webapp.pl`.

## Spuštění

```bash
make run WEB={{NAME}} PROFILE={{PROFILE}}         # docker compose, web na http://127.0.0.1:7778/
make cgi WEB={{NAME}} Q='page=default&func=default'   # jeden request bez serveru (CGI režim)
make check WEB={{NAME}}                           # kontrola konvencí, perl -c, smoke test
```

(Totéž přímo: `PWE/tools/run-webapp.sh`, `PWE/tools/pwe-cgi.sh`, `PWE/tools/check-webapp.pl`.)
Příkazy se spouštějí z kořene repozitáře (o dvě úrovně výš než tento web); cesty `PWE/...`
jsou relativní k němu a `PWE/` je adresář enginu.

## Struktura

Web neobsahuje žádný kód enginu ani symlinky na něj. Engine (adresář `PWE/` v kořeni
repozitáře, v kontejneru `/PWE/PWE`) ho najde přes `PWE_CONF_pwe_home`; co si web z enginu
bere, říká `conf/web.conf` (`pwe.core_pages`, `core_sites`, `core_services`, `core_entities`),
`pwe.require_core` hlídá verzi enginu (`PWE/VERSION`).

| Cesta | Co to je |
|-------|----------|
| `Pages/default/` | úvodní stránka (`default.pm`, `main.html`, `msg.html`, `rb*.tmpl`) |
| `Sites/Default/` | vzhled webu: `Default.pm`, `layout_header.html`, `layout_body.html` (menu), `layout_footer.html` |
| `Services/UserAccount/` | {{ACCOUNTROW}} |
| `static/css/site.css` | vlastní styly a obrázky (Bootstrap, jQuery a `pwe.js` se servírují z enginu, `PWE/assets`) |
| `conf/web.conf` | konfigurace webu včetně toho, co se bere z enginu |
| `Dockerfile` | image webu = závislostní image + engine + web: `FROM ghcr.io/kukam/{{BASEIMAGE}}:<tag>` (jen knihovny enginu{{DRIVERTEXT}}, bez kódu enginu; tag = verze enginu nebo `latest`, argument `PWE_IMAGE_TAG`), engine se kopíruje z adresáře `PWE/` repozitáře do `/PWE/PWE` a web do `/PWE/webapps/{{NAME}}`; `CMD perl /PWE/PWE/pwe.fcgi`. Sestavuje se z kořene repozitáře: `docker build -f webapps/{{NAME}}/Dockerfile .` (podrobnosti v záhlaví souboru). Vstupní skript (entrypoint) se dědí ze základního image — podle `PWE_PROFILE` nasměruje `conf/database.conf` a založí dočasné adresáře; web vlastní `entrypoint.sh` nemá |

## Vývojový režim a provoz

Web se generuje s bezpečnými výchozími hodnotami (`conf/web.conf`): `pwe.development => 0`, {{UPLOADTEXT}},
ochrana proti CSRF zapnutá (`http.csrf_check => 1`), cookie session `HttpOnly`, `SameSite=Lax` a při HTTPS
`Secure` (`http.cookie_*`), bezpečnostní hlavičky odpovědí (`http.security_headers`), přísná validace vstupu
(`pwe.strict_validation`, `pwe.utf8_check`) a jen metody `GET`, `HEAD`, `POST`, `OPTIONS` (`http.allowed_methods`).

- **Formuláře a zápis**: formulář s `method="POST"` musí obsahovat `[% INCLUDE templates/csrf.html %]`
  (skryté pole `csrf_token`), jinak engine odpoví 403. AJAX z `pwe.js` posílá token sám — bere ho z hlavičky
  dokumentu (`[% INCLUDE templates/meta.html %]` v `Sites/Default/layout_header.html`). Akci, která mění data,
  omez na POST: `$self->{'method'}->{'<akce>'} = ['POST'];` (jiná metoda = 405). Hodnoty z requestu, databáze
  a konfigurace tiskni v šablonách přes `| html`.
- **Hesla a limit pokusů**: heslo ukládej jen jako `$USER->hashPassword($heslo)` a ověřuj
  `$USER->verifyPassword($heslo, $hash)`; hash pro konfiguraci vypíše `make passwd`. Akci, kterou jde zkoušet
  opakovaně (přihlášení, kontaktní formulář), dej limit `$self->{'throttle'}->{'<akce>'} = {limit => 10, window => 600};`
  (volání nad limit = 429). Počítadlo služby `Throttle` je {{THROTTLETEXT}} (`throttle.storage`).
- **Sondy**: `GET /healthz` (`pwe.health_path`) odpoví `ok` bez session{{HEALTHTEXT}}.
- **Vývojový režim** (výpis dat šablon `DataDump`, skupina `admin` pro každého návštěvníka) zapni jen
  na svém stroji: řádek `PWE_CONF_pwe_development=1` v souboru `conf/local.env` (čte ho `make run`,
  do gitu ani do image se nedostane). Image z `Dockerfile` má zapečené `PWE_CONF_pwe_development=0`.
- **Nahrávání souborů**: `pwe.cgi_disableupload => 0`, limit `pwe.cgi_maxfilesize` podle potřeby
  (stejný limit nastav ve webserveru) a u `$USER->saveUploadFile` vždy omez typ souboru.
- **Vlastní repozitář webu** má připravený `.gitignore` (dočasná data, `conf/local.env`, soukromé klíče).
- Před nasazením projdi [produkční checklist](../../docs/17-nasazeni.md#produkční-checklist).

{{ACCOUNTTEXT}}## Nová stránka

```bash
make module TYPE=page WEB={{NAME}} NAME=mojeStranka ARGS='--site Default --services UserAccount'
```

Postup a pravidla: [docs/21-novy-web-podle-zadani.md](../../docs/21-novy-web-podle-zadani.md),
kontrakt stránky: [docs/04-stranky.md](../../docs/04-stranky.md), kompletní příklad webu: [docs/12-tutorial-ukolnicek.md](../../docs/12-tutorial-ukolnicek.md).
MD
}
