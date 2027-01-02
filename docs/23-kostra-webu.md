# 23 — Kostra webu

Všechny soubory, ze kterých se skládá nový web nad PWE, v úplném znění. Nový web vzniká zkopírováním
těchto souborů do kořene repozitáře webu; engine je v něm jako git submodul v adresáři `PWE/`. Soubory
prostředí (Docker, Makefile, Kubernetes, vydání image) jsou v [kapitole 24](24-prostredi-webu.md),
postup od zadání po hotový web v [kapitole 21](21-novy-web-podle-zadani.md).

Kostra má čtyři varianty, každá další vychází z předchozí:

| Varianta | Co obsahuje | Oddíl |
| --- | --- | --- |
| `mujweb` | web bez databáze: úvodní stránka, vzhled s menu, dva jazyky; stav návštěvníka v souborech `sessions/` | [1](#1-web-bez-databáze) |
| `mujweb-db` | totéž s databází: migrace schématu, session a počítadla pokusů v databázi | [2](#2-web-s-databází) |
| `mujweb-ucty` | web s databází a účty: přihlášení, registrace, obnova hesla | [3](#3-web-s-účty-uživatelů) |
| `mujweb-identita` | web s účty a přihlášením přes Google, Seznam, Facebook, Microsoft, mojeID a LinkedIn | [4](#4-web-s-přihlášením-přes-jinou-službu) |

Bloky `diff` jsou změny souboru z předchozí varianty: řádek s `+` přidej, řádek s `-` odeber, ostatní
řádky ukazují místo v souboru, `@@` odděluje další místo. Z těchto bloků test enginu weby sestavuje
a ověřuje jejich odpovědi, kostra tedy odpovídá verzi enginu, ve které je napsaná.

## Co nahradit

| Text | Kde | Čím |
| --- | --- | --- |
| `Můj web` | `conf/web.conf` (`http.name`, `http.title`, `web.email_subtitle`), `rb*.tmpl` vzhledu a úvodní stránky | název webu |
| `mujweb` | `conf/web.conf` (`smtp_primary.hello`, `http.base_url`) | doména webu |
| `PWE-MUJWEB` | `conf/web.conf` (`http.cookie_name`) | název cookie (písmena, číslice, pomlčka), jiný pro každý web |
| `admin@example.com` | `conf/web.conf` (`web.email_admin`) | adresa správce, na kterou chodí hlášení chyb |
| `["CZE", "EN"]` | `conf/web.conf` (`http.languages`) | jazyky webu; první je výchozí a má texty v `rb.tmpl`, každý další v `rb_<JAZYK>.tmpl` |

Výchozí hodnoty kostry jsou bezpečné, nevracej je zpět: vývojový režim je vypnutý (`pwe.development`),
nahrávání souborů také (`pwe.cgi_disableupload`), zapnutá je ochrana proti CSRF (`http.csrf_check`), přísná
validace (`pwe.strict_validation`), přísný režim session (`pwe.session_strict`) a politika
`Content-Security-Policy` jen pro zdroje z vlastního webu (`http.csp`). Zapínej jen to, co zadání potřebuje.

## 1. Web bez databáze

```text
conf/web.conf                      konfigurace webu
Pages/default/                     úvodní stránka a přepnutí jazyka
Sites/Default/                     vzhled: hlavička, menu, patička, texty
Services/UserAccount/              účet a skupiny návštěvníka
static/css/site.css                vlastní styly (static/js/ pro vlastní skripty, static/images/ pro obrázky)
robots.txt, .htaccess              soubory pro roboty a pro webserver Apache
```

Adresáře `ramdisk/`, `sessions/`, `uploadfile/` a `log/` si engine a vstupní skript image zakládají
samy a do gitu nepatří ([`.gitignore`](24-prostredi-webu.md#gitignore)).

### Konfigurace

Popis všech klíčů je v [kapitole 3](03-struktura-webu.md#confwebconf). Klíč, který v souboru není, má
výchozí hodnotu enginu. Proměnná prostředí `PWE_CONF_<sekce>_<klíč>` přepíše jen klíč, který v souboru
existuje — proto jsou v něm i klíče s výchozí hodnotou.

<!-- pwe-web: mujweb | soubor conf/web.conf -->
```perl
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
        save_opt_to       => "file",                                   # file = bez databaze, db = Services::Session
        session_strict    => 1,                                       # 1 = sid z cookie plati jen tehdy, kdyz k nemu engine ma ulozeny stav (soubor opts / radek tabulky
                                                                      # session) - sid, ktere server nevydal, nahradi novym; 0 = prijmout kazde sid spravneho tvaru
        cgi_script_name   => undef,                                   # doplni engine
        cgi_disableupload => 1,                                       # 1 = nahravani souboru vypnute (0 zapni, jen kdyz web upload ma)
        cgi_maxfilesize   => 1048576,                                 # nejvetsi telo requestu v bajtech: 1 MB; s uploadem zvys (napr. 10 * 1048576) a stejny limit nastav ve webserveru
        cgi_maxopentries  => 1000,
        cgi_tmpdirectory  => "ramdisk/",
        assets_file       => "/favicon.ico, robots.txt",              # soubory servirovane z korene webappu
        assets_dir        => "assets/, static/",                      # adresare servirovane pres Pages/systemPage: assets = assets enginu, static = vlastni; adresar s nahranymi soubory sem pridej jen s kontrolou typu souboru
        assets_browse_dir => "",                                      # adresare, jejichz obsah smi kdokoli vypsat (prazdne = zadny)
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
        maintenance_file  => "ramdisk/maintenance",                   # soubor priznaku: existuje = udrzba bez restartu enginu; "" = nesledovat
        maintenance_retry => 300,                                     # sekundy v hlavicce Retry-After odpovedi 503
        maintenance_allow => [],                                      # adresy a site, ktere web behem udrzby vidi normalne (napr. ["10.0.0.0/8"])
        require_conf      => [],                                      # klice, bez jejichz hodnoty engine nenastartuje (napr. ["dbi.db1.password", "web.api_key"])

        # Engine je submodul PWE/ (v kontejneru /PWE); "core" v nazvech klicu znamena engine.
        # Web si z nej bere jen to, co tu vyjmenuje; stejny nazev modulu ve webu ma prednost.
        require_core      => ">=4.1",                                  # nejnizsi verze enginu (PWE/VERSION)
        core_pages        => ["css", "errorPage", "systemPage"],
        core_sites        => [],
        core_services     => ["Throttle"],
        core_entities     => [],
    },

    # SMTP server (Libs::Send, Services::Email). Skutecny ucet nastavte promennymi prostredi, ne editaci souboru:
    # PWE_CONF_smtp_primary_host/_port/_ssl/_starttls/_authid/_authpw (napr. v conf/local.env, ktery cte docker compose).
    # Priklady: Gmail smtp.gmail.com 587 starttls=1 (heslo aplikace), Seznam smtp.seznam.cz 465 ssl=1.
    smtp_primary => {
        host     => "localhost",
        port     => 25,
        hello    => 'mujweb',                                       # jmeno, kterym se web predstavi SMTP serveru (HELO/EHLO) - domena webu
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
        storage       => "file",                                       # db = tabulka mailqueue (spolecna pro vsechny kontejnery webu), file = soubory v adresari dir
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

    # Limit poctu pokusu (Services::Throttle): atribut stranky $self->{'throttle'}->{<akce>} = { limit => 5, window => 600 }
    # (nad limitem 429 s hlavickou Retry-After) nebo sluzba v kodu ($THROTTLE->hit / peek / reset).
    throttle => {
        storage       => "file",                                       # db = tabulka throttle (spolecna pro vsechny kontejnery webu), file = soubory v adresari dir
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
        languages           => ["CZE", "EN"],                            # prvni jazyk = vychozi (rb.tmpl), dalsi = rb_<LANG>.tmpl
        detect_language     => 1,                                     # 1 = navstevnik bez zvoleneho jazyka dostane jazyk podle hlavicky Accept-Language
        # currency          => "CZK",                                 # vychozi mena filtru money a $WEB->formatMoney
        # locale            => { CZE => { decimal => ",", thousands => " " } },    # zvyklosti formatovani podle jazyka (doplnuji vestavene cs, sk, en, de)
        name                => 'Můj web',
        title               => 'Můj web',
        keywords            => '',
        description         => '',
        cookie_name         => 'PWE-MUJWEB',
        cookie_expire_guest => 3,                                     # dny
        cookie_expire_user  => 30,                                    # dny
        cookie_httponly     => 1,                                     # 1 = cookie session neni dostupna JavaScriptu
        cookie_samesite     => "Lax",                                 # Lax | Strict | None (None vynuti Secure); "" = bez atributu
        cookie_secure       => "auto",                                # auto = atribut Secure pri HTTPS, 1 = vzdy, 0 = nikdy
        cookie_domain       => "",                                    # "" = cookie jen pro aktualni host; "host" nebo napr. "example.cz" = i pro subdomeny
        csrf_check          => 1,                                     # 1 = request jinou metodou nez GET/HEAD/OPTIONS musi nest token session: pole csrf_token
                                                                      # (INCLUDE templates/csrf.html ve formulari) nebo hlavicku X-CSRF-Token (pwe.js); vyjimka
                                                                      # pro webhook: $self->{'csrf'}->{<akce>} = 0
        allowed_methods     => ["GET", "HEAD", "POST", "OPTIONS"],     # metody HTTP, ktere web prijima (jina = 405); pro REST API pridej "PUT", "PATCH", "DELETE"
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
        base_url            => 'mujweb',                            # adresa webu pro absolutni odkazy ($WEB->absUrl, e-maily, sitemap) a povoleny cil presmerovani. V provozu
                                                                      # ji nastav se schematem ("https://www.example.cz"): jen tak je zavazna i behem requestu - s holym hostem
                                                                      # se schema a host absolutnich odkazu v requestu berou z hlavicky Host
        base_scheme         => "https",                               # schema absolutnich odkazu mimo request, kdyz base_url schema nema
    },

    web => {
        email_admin    => 'admin@example.com',                        # prijemce reportu enginu a e-mailu webu (musi projit is_email, ne @localhost)
        email_subtitle => 'Můj web',
    },

    tmpl => {
        croot => "ramdisk/templates/",                                # cache prelozenych sablon
        cache => 1,
        evalperl_inline => 0,                                         # 0 = inline sablony ($WEB->genTmpl s textem misto souboru) nesmi obsahovat bloky [% PERL %]
    },

    log => {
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
```

### Úvodní stránka

Modul stránky popisuje [kapitola 4](04-stranky.md).

<!-- pwe-web: mujweb | soubor Pages/default/default.pm -->
```perl
package Pages::default::default;

=head1 NAME

Pages::default::default - uvodni stranka webu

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
```

<!-- pwe-web: mujweb | soubor Pages/default/main.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]
<div class="p-5 mb-4 bg-body-tertiary rounded-3">
  <h1 class="display-6">[% rb.home_title %]</h1>
  <p class="lead mb-0">[% rb.home_intro %]</p>
</div>
```

Šablona zpráv o chybách validace (messenger):

<!-- pwe-web: mujweb | soubor Pages/default/msg.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]

[% INCLUDE templates/messenger.html %]
```

Soubor `rb*.tmpl` musí končit prázdným řádkem, jinak parser poslední text vynechá.

<!-- pwe-web: mujweb | soubor Pages/default/rb.tmpl -->
```html
[% # RESOURCE BUNDLE (CZE) %]

[% SET rb.home_title = "Můj web" %]
[% SET rb.home_intro = "Nový web vytvořený nad enginem PWE. Obsah této stránky je v Pages/default/main.html, vzhled v Sites/Default/layout_*.html, texty v rb.tmpl." %]

[% SET rb.msg.error_language = "Neznámý jazyk." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

<!-- pwe-web: mujweb | soubor Pages/default/rb_EN.tmpl -->
```html
[% # RESOURCE BUNDLE (EN) %]

[% SET rb.home_title = "Můj web" %]
[% SET rb.home_intro = "A new web built on the PWE engine. Edit Pages/default/main.html for content, Sites/Default/layout_*.html for the look and rb.tmpl for texts." %]

[% SET rb.msg.error_language = "Unknown language." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

### Vzhled

Modul vzhledu popisuje [kapitola 7](07-vzhled-site.md). Bootstrap, jQuery, Font Awesome a `pwe.js` se
načítají z enginu (`assets/`), web je nekopíruje.

<!-- pwe-web: mujweb | soubor Sites/Default/Default.pm -->
```perl
package Sites::Default::Default;

=head1 NAME

Sites::Default::Default - vzhled webu (layout, menu, messenger), fasada nad Libs::Web

=cut

use strict;

our ($AUTOLOAD);

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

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

    $WEB->printAjaxLayout(%tmpl);
}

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
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $ENTITIES = new Libs::Entities;
    $DBI      = new Libs::MyDBI;
    $WEB      = new Libs::Web;
    $USER     = new Libs::User;
}

1;
```

<!-- pwe-web: mujweb | soubor Sites/Default/layout_header.html -->
```html
<!DOCTYPE html>
<html lang="[% lang_code | html %]" data-bs-theme="light">
  <head>
    [% PROCESS templates/resource_bundle.tmpl %]
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>[% IF title || meta.title %][% title || meta.title | html %] | [% END %][% conf_title | html %]</title>
    [% # popis, klicova slova, robots a canonical ($WEB->setMeta, jinak conf http.description / http.keywords) a token csrf-token pro pwe.js %]
    [% INCLUDE templates/meta.html %]
    [% # Bootstrap 5.3, Font Awesome 6, jQuery 4 a pwe.js se serviruji z enginu (assets) %]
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
```

<!-- pwe-web: mujweb | soubor Sites/Default/layout_body.html -->
```html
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
        [% IF languages.size > 1 %][% FOREACH l IN languages %]<li class="nav-item"><a class="nav-link[% IF use_language == l %] active fw-bold[% END %]" href="[% script_name | html %]?page=default&amp;func=setlanguage&amp;lang=[% l | uri | html %]">[% l | html %]</a></li>[% END %][% END %]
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
```

<!-- pwe-web: mujweb | soubor Sites/Default/layout_footer.html -->
```html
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
```

<!-- pwe-web: mujweb | soubor Sites/Default/rb.tmpl -->
```html
[% # RESOURCE BUNDLE (CZE) %]

[% SET rb.site_brand = "Můj web" %]
[% SET rb.menu_home = "Domů" %]
[% SET rb.footer_text = "Postaveno na PWE (Perl Web Engine)." %]

[% # titulky flash zprav (templates/messenger.html) %]
[% SET rb.messanger_allright_title = "Hotovo" %]
[% SET rb.messanger_error_title = "Chyba" %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

<!-- pwe-web: mujweb | soubor Sites/Default/rb_EN.tmpl -->
```html
[% # RESOURCE BUNDLE (EN) %]

[% SET rb.site_brand = "Můj web" %]
[% SET rb.menu_home = "Home" %]
[% SET rb.footer_text = "Powered by PWE (Perl Web Engine)." %]

[% # titulky flash zprav (templates/messenger.html) %]
[% SET rb.messanger_allright_title = "Done" %]
[% SET rb.messanger_error_title = "Error" %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

<!-- pwe-web: mujweb | soubor static/css/site.css -->
```css
/* Vlastni styly webu. Bootstrap 5.3.8, Font Awesome 6.4.2, jQuery 4.0.0 a pwe.js
   se serviruji z enginu (assets) - sem patri jen to, co je specificke pro tento web. */

body { padding-bottom: 2rem; }

#messenger .alert { margin-top: 1rem; }

/* mena za cenou z templates/niceprice.tmpl si drzi velikost pismen i v nadpisu s text-transform */
.pwe-currency { text-transform: none !important; }

.pwe-footer { font-size: 90%; }
```

### Účet návštěvníka

Služba `UserAccount` se do stránek injektuje místo `$USER` a přidává k němu účet a skupiny.

<!-- pwe-web: mujweb | soubor Services/UserAccount/UserAccount.pm -->
```perl
package Services::UserAccount::UserAccount;

=head1 NAME

Services::UserAccount::UserAccount - ucet a skupiny uzivatele webu (varianta bez databaze)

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
```

### Soubory v kořeni webu

<!-- pwe-web: mujweb | soubor robots.txt -->
```text
User-agent: *
Disallow:
```

Soubor `.htaccess` potřebuje jen web za webserverem Apache; za nginx se nečte.

<!-- pwe-web: mujweb | soubor .htaccess -->
```apache
# Apache: ochrana pro pripad, ze je adresar webu dostupny primo (DocumentRoot / Alias). Verejne jsou JEN
# assets/, static/, uploadfile/, favicon.ico, robots.txt a .well-known/ (ACME) - vse ostatni (conf/, Pages/,
# log/, sessions/, .git, Dockerfile, ...) Apache odmitne (403) a patri enginu (FastCGI). Je to seznam povolenych cest,
# ne zakazanych pripon: novy soubor ve webu je neverejny, dokud ho sem nekdo neprida.
# Vyzaduje mod_rewrite a AllowOverride FileInfo; bez mod_rewrite Apache odpovi 500 (nic nevyda).
RewriteEngine On
# soubory a adresare zacinajici teckou (.git, .htaccess, .env) - krome .well-known (ACME)
RewriteRule (^|/)\.(?!well-known/) - [F,L]
# cokoli mimo povolene cesty (prazdna cesta = koren webu, pwe.fcgi = vstup enginu)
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
```

### Ověření

<!-- pwe-web: mujweb | overeni -->
| Request | Stav | Odpověď obsahuje | Odpověď neobsahuje |
| --- | --- | --- | --- |
| `page=default&func=default` | 200 | `<html lang="cs"` `<title>Můj web</title>` `Domů` `assets/javascript/pwe.js` | `DataDump` |
| `page=default&func=setlanguage&lang=EN` | 200 | `<html lang="en"` `Home` | `Domů` |
| `page=default&func=setlanguage&lang=XX` | 200 | `Unknown language.` | |
| `page=neexistuje` | 404 | | |

## 2. Web s databází

Kostra z oddílu 1 a k ní připojení k databázi, migrace schématu a session v databázi. Uvedené jsou
soubory pro MariaDB, MySQL i PostgreSQL; web potřebuje jen soubory té databáze, nad kterou běží.
Soubor `conf/database.conf` je symlink na konfiguraci zvolené databáze. V kontejneru ho podle proměnné
`PWE_PROFILE` (`mariadb`, `mysql`, `postgres`) zakládá vstupní skript image, mimo kontejner
`ln -s mariadb.conf conf/database.conf`; do gitu nepatří.

<!-- pwe-web: mujweb-db | zaklad mujweb -->

### Konfigurace

<!-- pwe-web: mujweb-db | uprava conf/web.conf -->
```diff
         enable_opt        => 1,
-        save_opt_to       => "file",                                   # file = bez databaze, db = Services::Session
+        save_opt_to       => "db",                                   # file = bez databaze, db = Services::Session
         session_strict    => 1,                                       # 1 = sid z cookie plati jen tehdy, kdyz k nemu engine ma ulozeny stav (soubor opts / radek tabulky
@@
         core_sites        => [],
-        core_services     => ["Throttle"],
-        core_entities     => [],
+        core_services     => ["DBTable", "Session", "Throttle"],
+        core_entities     => ["Session"],
     },
@@
     email => {
-        storage       => "file",                                       # db = tabulka mailqueue (spolecna pro vsechny kontejnery webu), file = soubory v adresari dir
+        storage       => "db",                                       # db = tabulka mailqueue (spolecna pro vsechny kontejnery webu), file = soubory v adresari dir
         dir           => "sessions/mailqueue/",                       # adresar fronty (storage = file); musi ho videt web i uloha, ktera frontu odesila,
@@
     throttle => {
-        storage       => "file",                                       # db = tabulka throttle (spolecna pro vsechny kontejnery webu), file = soubory v adresari dir
+        storage       => "db",                                       # db = tabulka throttle (spolecna pro vsechny kontejnery webu), file = soubory v adresari dir
                                                                       # (spolecne jen pro procesy jednoho kontejneru - ve vice kontejnerech se limit nasobi jejich poctem)
@@
         base_scheme         => "https",                               # schema absolutnich odkazu mimo request, kdyz base_url schema nema
+        dbtable_maxrow_max  => 200,                                   # Services::DBTable: nejvyssi pocet radku na stranku, ktery si navstevnik muze vyzadat (parametr maxrow)
     },
@@
         evalperl_inline => 0,                                         # 0 = inline sablony ($WEB->genTmpl s textem misto souboru) nesmi obsahovat bloky [% PERL %]
+    },
+
+    dbi => {
+        # Naplni se z conf/database.conf (symlink na mariadb.conf / mysql.conf / postgres.conf,
+        # v kontejneru ho podle PWE_PROFILE nastavuje entrypoint image). Hesla prepisujte pres PWE_CONF_dbi_db1_*.
     },
```

### Připojení a migrace schématu

Migraci popisuje [kapitola 3](03-struktura-webu.md#migrace-schématu-confdriverdbversion). Heslo `pwe` je
jen pro vývojovou databázi; v provozu se přepisuje proměnnou `PWE_CONF_dbi_db1_password`.

MariaDB:

<!-- pwe-web: mujweb-db | soubor conf/mariadb.conf -->
```perl
{
    'db1' => {
        dbdriver       => "mariadb",
        login          => "pwe",                      # prepis: PWE_CONF_dbi_db1_login
        password       => "pwe",                      # prepis: PWE_CONF_dbi_db1_password
        database       => "pwe",                      # prepis: PWE_CONF_dbi_db1_database
        host           => "mariadb",                  # nazev sluzby v docker-compose.yml
        port           => 3306,
        logfile        => "log/mariadb",
        loglevel       => 0,                          # DBI trace: 1 = kazde SQL vcetne vazanych hodnot do logfile (jen ladeni: PWE_CONF_dbi_db1_loglevel=1 v conf/local.env)
        dao            => 1,                          # zapne DAO/Entity vrstvu
        db_pool        => 3,                          # nejvyse tolik spojeni navic pro DAO objekty (k jednomu sdilenemu)
        db_pool_lazy   => 1,                          # 1 = spojeni navic se otevira az pri pouziti, 0 = vsechna uz pri startu; prepis: PWE_CONF_dbi_db1_db_pool_lazy
        trayconnect    => 10,
        daomap_file    => "conf/mariadb_daomap.dump",
        dbversion_file => "conf/mariadb.dbversion",
        dbversion_session_lock     => 1,              # zamek migrace vazany na spojeni, server ho po padu procesu uvolni sam (0 = vypnout); prepis: PWE_CONF_dbi_db1_dbversion_session_lock
        dbversion_legacy_lock_wait => 300,            # po kolika s beze zmeny prevzit zamek dbversion.lockid po procesu bez zamku spojeni (0 = nikdy); prepis: PWE_CONF_dbi_db1_dbversion_legacy_lock_wait
    }
};
```

<!-- pwe-web: mujweb-db | soubor conf/mariadb.dbversion -->
```perl
{
    # Migrace schematu: engine aplikuje klice vetsi nez aktualni verze (tabulka dbversion), kazdy klic = jeden
    # prikaz SQL. Hotove kroky uz nemente - dalsi zmeny pridavejte jako 3 => "CREATE TABLE ...", 4 => "ALTER TABLE ...".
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
    2 => "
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
};
```

MySQL:

<!-- pwe-web: mujweb-db | soubor conf/mysql.conf -->
```perl
{
    'db1' => {
        dbdriver       => "mysql",
        login          => "pwe",                      # prepis: PWE_CONF_dbi_db1_login
        password       => "pwe",                      # prepis: PWE_CONF_dbi_db1_password
        database       => "pwe",                      # prepis: PWE_CONF_dbi_db1_database
        host           => "mysql",                  # nazev sluzby v docker-compose.yml
        port           => 3306,
        logfile        => "log/mysql",
        loglevel       => 0,                          # DBI trace: 1 = kazde SQL vcetne vazanych hodnot do logfile (jen ladeni: PWE_CONF_dbi_db1_loglevel=1 v conf/local.env)
        dao            => 1,                          # zapne DAO/Entity vrstvu
        db_pool        => 3,                          # nejvyse tolik spojeni navic pro DAO objekty (k jednomu sdilenemu)
        db_pool_lazy   => 1,                          # 1 = spojeni navic se otevira az pri pouziti, 0 = vsechna uz pri startu; prepis: PWE_CONF_dbi_db1_db_pool_lazy
        trayconnect    => 10,
        daomap_file    => "conf/mysql_daomap.dump",
        dbversion_file => "conf/mysql.dbversion",
        dbversion_session_lock     => 1,              # zamek migrace vazany na spojeni, server ho po padu procesu uvolni sam (0 = vypnout); prepis: PWE_CONF_dbi_db1_dbversion_session_lock
        dbversion_legacy_lock_wait => 300,            # po kolika s beze zmeny prevzit zamek dbversion.lockid po procesu bez zamku spojeni (0 = nikdy); prepis: PWE_CONF_dbi_db1_dbversion_legacy_lock_wait
    }
};
```

<!-- pwe-web: mujweb-db | soubor conf/mysql.dbversion -->
```perl
{
    # Migrace schematu: engine aplikuje klice vetsi nez aktualni verze (tabulka dbversion), kazdy klic = jeden
    # prikaz SQL. Hotove kroky uz nemente - dalsi zmeny pridavejte jako 3 => "CREATE TABLE ...", 4 => "ALTER TABLE ...".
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
    2 => "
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
};
```

PostgreSQL:

<!-- pwe-web: mujweb-db | soubor conf/postgres.conf -->
```perl
{
    'db1' => {
        dbdriver       => "postgres",
        login          => "pwe",                      # prepis: PWE_CONF_dbi_db1_login
        password       => "pwe",                      # prepis: PWE_CONF_dbi_db1_password
        database       => "pwe",                      # prepis: PWE_CONF_dbi_db1_database
        host           => "postgres",                  # nazev sluzby v docker-compose.yml
        port           => 5432,
        schema         => "public",
        logfile        => "log/postgres",
        loglevel       => 0,                          # DBI trace: 1 = kazde SQL vcetne vazanych hodnot do logfile (jen ladeni: PWE_CONF_dbi_db1_loglevel=1 v conf/local.env)
        dao            => 1,                          # zapne DAO/Entity vrstvu
        db_pool        => 3,                          # nejvyse tolik spojeni navic pro DAO objekty (k jednomu sdilenemu)
        db_pool_lazy   => 1,                          # 1 = spojeni navic se otevira az pri pouziti, 0 = vsechna uz pri startu; prepis: PWE_CONF_dbi_db1_db_pool_lazy
        trayconnect    => 10,
        daomap_file    => "conf/postgres_daomap.dump",
        dbversion_file => "conf/postgres.dbversion",
        dbversion_session_lock     => 1,              # zamek migrace vazany na spojeni, server ho po padu procesu uvolni sam (0 = vypnout); prepis: PWE_CONF_dbi_db1_dbversion_session_lock
        dbversion_legacy_lock_wait => 300,            # po kolika s beze zmeny prevzit zamek dbversion.lockid po procesu bez zamku spojeni (0 = nikdy); prepis: PWE_CONF_dbi_db1_dbversion_legacy_lock_wait
    }
};
```

<!-- pwe-web: mujweb-db | soubor conf/postgres.dbversion -->
```perl
{
    # Migrace schematu: engine aplikuje klice vetsi nez aktualni verze (tabulka dbversion), kazdy klic = jeden
    # prikaz SQL. Hotove kroky uz nemente - dalsi zmeny pridavejte jako 4 => "CREATE TABLE ...", 5 => "ALTER TABLE ...".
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
    2 => "
        CREATE TABLE throttle (
            keyhash      CHAR(64)     NOT NULL PRIMARY KEY,
            bucket       VARCHAR(64)  NOT NULL,
            window_start BIGINT       NOT NULL,
            expire       BIGINT       NOT NULL,
            hits         INTEGER      NOT NULL DEFAULT 0
        );
    ",
    3 => "CREATE INDEX throttle_expire ON throttle (expire);",
};
```

### Session v databázi

Účet návštěvníka i zprávy uživateli jdou přes službu `Session` z enginu:

<!-- pwe-web: mujweb-db | uprava Services/UserAccount/UserAccount.pm -->
```diff

-Services::UserAccount::UserAccount - ucet a skupiny uzivatele webu (varianta bez databaze)
+Services::UserAccount::UserAccount - ucet a skupiny uzivatele webu nad Services::Session

@@

-my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);
+my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $SESSION);

 =head2 B<[Public] new($conf,$log,$validate,$dbi,$entities,$user,$web)>

-    Sluzba uzivatelskeho uctu. Web bez databaze nema session v DB, stav uzivatele drzi
-    Libs::User (opts soubor). Do stranek se injektuje metodou Service_UserAccount a nahrazuje
-    $USER (nezname metody deleguje na Libs::User).
+    Sluzba uzivatelskeho uctu nad Services::Session (tabulka session v DB). V kazdem requestu
+    nacte session, ucet a skupiny uzivatele. Do stranek se injektuje metodou
+    Service_UserAccount a nahrazuje $USER (nezname metody deleguje na Session -> Libs::User).

@@

-    my $self = {'account' => {}, 'group' => {}};
+    my $self = {'session' => {}, 'account' => {}, 'group' => {}};

@@

+=head2 B<[Private] Service_Session($service)>
+
+    Injektaz sluzby Session (vola loader).
+
+=cut
+
+sub Service_Session {
+    my ($self, $input) = @_;
+    $SESSION = $input;
+}
+
 =head2 B<[Public] newRequest()>

-    Zacatek requestu (vola Libs::Services). Nastavi skupiny uzivatele: jen ve vyvojovem rezimu
-    (pwe.development = 1) admin, jinak zustava vychozi guest.
+    Zacatek requestu (vola Libs::Services): nacte/zalozi session (Services::Session::newSession),
+    vynuluje ucet a nastavi skupiny - jen ve vyvojovem rezimu (pwe.development = 1) admin,
+    jinak zustava guest.

@@

+    $self->{'session'} = $SESSION->newSession();
     $self->{'account'} = {};
     $self->{'group'}   = {};

-    # TODO prihlaseni: podle opts ($USER->getOpts) nacist ucet a skupiny uzivatele ($USER->addGroup).
+    # TODO prihlaseni: podle hodnoty v session (napr. $SESSION->getValue('uid')) nacist ucet
+    #      z vlastni entity a nastavit skupiny ($USER->addGroup('user')).
     #      Akce prihlaseni: jen POST ($self->{'method'}->{'login'} = ['POST']), formular s tokenem
     #      (INCLUDE templates/csrf.html) a po overeni hesla $USER->regenerateSid() - nove session id.
-    #      Akce odhlaseni: take jen POST a v ni $USER->destroySession() (zahodi stav session i jeji id).
+    #      Akce odhlaseni: take jen POST a v ni $USER->destroySession() (zahodi radek session i jeji id).

@@
     }
+}
+
+=head2 B<[Public] setLanguage($lang)>
+
+    Nastavi jazyk uzivatele do session (perzistentne) i do Libs::User pro aktualni request.
+
+=cut
+
+sub setLanguage {
+    my ($self, $lang) = @_;
+    $SESSION->setValue('lang', $lang);
+    $USER->setLanguage($lang);
+}
+
+=head2 B<[Public] getSession()>
+
+    Vraci hash dat session (sid, ipaddres, useragent, lang, expire, ...).
+
+=cut
+
+sub getSession {
+    my $self = shift;
+    return $self->{'session'};
 }
@@

-    Konec requestu: vynuluje ucet a skupiny v objektu.
+    Konec requestu: vynuluje session, ucet a skupiny v objektu (zapis session do DB dela
+    Services::Session::flush).

@@
     my $self = shift;
+    $self->{'session'} = {};
     $self->{'account'} = {};
@@

-    Nezname metody deleguje na Libs::User (getParam, getSid, setLanguage, ...).
+    Nezname metody deleguje na Services::Session (a ta dale na Libs::User).

@@
     return if ($name =~ /^DESTROY$/);
-    return $USER->$name(@_);
+    return $SESSION->$name(@_);
 }
@@
     require Libs::Web;
+    require Services::Session::Session;
     $CONF     = new Libs::Config;
@@
     $WEB      = new Libs::Web;
+    $SESSION  = new Services::Session::Session;
 }
```

<!-- pwe-web: mujweb-db | uprava Sites/Default/Default.pm -->
```diff

-my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);
+my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $SESSION);

@@
     return $self;
+}
+
+=head2 B<[Private] Service_Session($service)>
+
+    Injektaz sluzby Session (vola loader) - messenger se uklada do DB session, ne do opts souboru.
+
+=cut
+
+sub Service_Session {
+    my ($self, $input) = @_;
+    $SESSION = $input;
 }
@@

+    $tmpl{'messenger'} = $self->getMessenger() if ($self->existMessenger());
+
     $WEB->printHtmlLayout(%tmpl);
@@

+    $self->setAjax('messenger', $self->getMessenger()) if ($self->existMessenger());
+
     $WEB->printAjaxLayout(%tmpl);
@@

-    Flash zprava - deleguje na Libs::Web (uklada se do opts souboru uzivatele). Do stranky ji
-    pri pristim printHtmlLayout/printAjaxLayout doplni Libs::Web sam.
+    Ulozi flash zpravu (vyrenderovanou sablonu $tmpl) do DB session (Services::Session),
+    zobrazi se pri pristim printHtmlLayout/printAjaxLayout.

 =cut

-sub setMessenger { my $self = shift; return $WEB->setMessenger(@_); }
+sub setMessenger {
+    my ($self, $msg, %tmpl) = @_;
+    $SESSION->setValue('messenger', $WEB->genTmpl($msg, %tmpl));
+}

 =head2 B<[Public] getMessenger()>

-    Vrati flash zpravu uzivatele a smaze ji (Libs::User; Libs::Web tuto metodu nema).
+    Vrati flash zpravu ze session a smaze ji (zobrazi se jen jednou).

 =cut

-sub getMessenger { my $self = shift; return $USER->getMessenger(@_); }
+sub getMessenger {
+    my $self = shift;
+    my $msg = $SESSION->getValue('messenger');
+    $SESSION->setValue('messenger', undef);
+    return $msg;
+}

 =head2 B<[Public] existMessenger()>

-    Vraci pravdu, kdyz ma uzivatel ulozenou flash zpravu.
+    Vraci 1/undef podle toho, zda je v session ulozena flash zprava.

 =cut

-sub existMessenger { my $self = shift; return $WEB->existMessenger(@_); }
+sub existMessenger {
+    my $self = shift;
+    return $SESSION->existKeyValue('messenger');
+}

@@
     require Libs::User;
+    require Services::Session::Session;
     $CONF     = new Libs::Config;
@@
     $USER     = new Libs::User;
+    $SESSION  = new Services::Session::Session;
 }
```

### Ověření

<!-- pwe-web: mujweb-db | overeni -->
| Request | Stav | Odpověď obsahuje | Odpověď neobsahuje |
| --- | --- | --- | --- |
| `page=default&func=default` | 200 | `<html lang="cs"` `Domů` | |
| `page=default&func=setlanguage&lang=EN` | 200 | `<html lang="en"` `Home` | `Domů` |
| `page=default&func=default` | 200 | `<html lang="en"` | |
| `page=default&func=setlanguage&lang=XX` | 200 | `Unknown language.` | |

## 3. Web s účty uživatelů

Kostra z oddílu 2 a k ní stránka `account` a služby `Accounts` a `Email` z enginu: přihlášení e-mailem
a heslem, registrace s potvrzením e-mailu, zapomenuté heslo a změna hesla. Jak se s účty pracuje, jak
založit první účet a co nastavit před provozem, popisuje [kapitola 11](11-uzivatele-a-prava.md#účty).

<!-- pwe-web: mujweb-ucty | zaklad mujweb-db -->

### Konfigurace

<!-- pwe-web: mujweb-ucty | uprava conf/web.conf -->
```diff
         require_core      => ">=4.1",                                  # nejnizsi verze enginu (PWE/VERSION)
-        core_pages        => ["css", "errorPage", "systemPage"],
+        core_pages        => ["css", "errorPage", "systemPage", "account"],
         core_sites        => [],
-        core_services     => ["DBTable", "Session", "Throttle"],
-        core_entities     => ["Session"],
+        core_services     => ["DBTable", "Session", "Throttle", "Email", "Accounts"],
+        core_entities     => ["Session", "MailQueue", "Account"],
     },
@@
                                                                       # (ladeni nastaveni SMTP serveru); 0 = vyradit ji hned a poslat hlaseni na web.email_admin
+    },
+
+    # Ucty (Services::Accounts, stranka account a entita Account z enginu): prihlaseni e-mailem a heslem, registrace
+    # s potvrzenim e-mailu, zapomenute heslo, zmena hesla. Odkazy v e-mailech se skladaji z http.base_url.
+    accounts => {
+        registration    => 0,                                         # 1 = navstevnik si smi zalozit ucet sam (?page=account&form=register); 0 = ucty zaklada jen kod webu ($ACCOUNTS->create)
+        verify_email    => 1,                                         # 1 = ucet z registrace se prihlasi az po potvrzeni e-mailu (odkaz z e-mailu + heslo z registrace)
+        reset_minutes   => 60,                                        # platnost odkazu na nastaveni noveho hesla v minutach
+        verify_hours    => 48,                                        # platnost odkazu na potvrzeni e-mailu a pozvanky v hodinach
+        login_limit     => 5,                                         # neuspesna prihlaseni na dvojici e-mail + adresa klienta za login_window sekund, pak 429
+        login_window    => 900,
+        login_ip_limit  => 20,                                        # neuspesna prihlaseni z jedne adresy klienta pres vsechny ucty za login_ip_window sekund
+        login_ip_window => 900,
+        reset_limit     => 3,                                         # zadosti o odkaz na nove heslo pro jednu adresu za reset_window sekund (okno nejvys reset_minutes; odmitnuti je stejne pro znamou i neznamou adresu)
+        reset_window    => 3600,
+        register_limit  => 5,                                         # registrace z jedne adresy klienta za register_window sekund
+        register_window => 3600,
+        group           => "user",                                    # skupina kazdeho prihlaseneho uctu ($self->{'func'}->{<akce>} = ['user']); "" = zadna
+        page            => "account",                                 # stranka, na kterou vedou odkazy v e-mailech
+        home            => "default",                                 # stranka, na kterou stranka account presmeruje po prihlaseni
+        email_from      => "",                                        # odesilatel e-mailu uctu ("" = email.from, web.email_from, web.company_email, web.email_admin)
     },
```

### Migrace schématu

Kroky přidávají frontu e-mailů, účty a sloupec s přihlášeným účtem v tabulce `session`. Web, který už má
vlastní kroky migrace, je přidá s vyššími čísly.

<!-- pwe-web: mujweb-ucty | uprava conf/mariadb.dbversion -->
```diff
     # Migrace schematu: engine aplikuje klice vetsi nez aktualni verze (tabulka dbversion), kazdy klic = jeden
-    # prikaz SQL. Hotove kroky uz nemente - dalsi zmeny pridavejte jako 3 => "CREATE TABLE ...", 4 => "ALTER TABLE ...".
+    # prikaz SQL. Hotove kroky uz nemente - dalsi zmeny pridavejte jako 6 => "CREATE TABLE ...", 7 => "ALTER TABLE ...".
     1 => "
@@
     ",
+    # Ucty: fronta e-mailu (mailqueue), ucty (account) a prihlaseny ucet v radku session (sloupec uid).
+    3 => "
+        CREATE TABLE `mailqueue` (
+          `mid` int unsigned NOT NULL AUTO_INCREMENT,
+          `mailfrom` varchar(256) NOT NULL,
+          `mailto` text NOT NULL,
+          `cc` text DEFAULT NULL,
+          `bcc` text DEFAULT NULL,
+          `replyto` text DEFAULT NULL,
+          `returnpath` varchar(256) DEFAULT NULL,
+          `errorto` varchar(256) DEFAULT NULL,
+          `subject` text NOT NULL,
+          `text` mediumtext NOT NULL,
+          `textalt` mediumtext DEFAULT NULL,
+          `attachment` mediumblob DEFAULT NULL,
+          `sendstatus` enum ('Y', 'N', 'E') NOT NULL DEFAULT 'N',
+          `started` datetime NOT NULL DEFAULT CURRENT_TIMESTAMP,
+          `updated` timestamp NULL DEFAULT NULL ON UPDATE CURRENT_TIMESTAMP,
+          `created` timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP,
+          PRIMARY KEY (`mid`),
+          KEY `sendstatus` (`sendstatus`)
+        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb3 COLLATE=utf8mb3_czech_ci;
+    ",
+    4 => "
+        CREATE TABLE `account` (
+          `uid` int unsigned NOT NULL AUTO_INCREMENT,
+          `email` varchar(254) NOT NULL,
+          `password_hash` varchar(255) DEFAULT NULL,
+          `name` varchar(120) DEFAULT NULL,
+          `groups` varchar(255) DEFAULT NULL,
+          `active` tinyint(1) NOT NULL DEFAULT 1,
+          `email_verified` datetime DEFAULT NULL,
+          `token_hash` char(64) DEFAULT NULL,
+          `token_type` varchar(16) DEFAULT NULL,
+          `token_expire` datetime DEFAULT NULL,
+          `lang` varchar(32) DEFAULT NULL,
+          `last_login` datetime DEFAULT NULL,
+          `updated` timestamp NULL DEFAULT NULL ON UPDATE CURRENT_TIMESTAMP,
+          `created` timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP,
+          PRIMARY KEY (`uid`),
+          UNIQUE KEY `email` (`email`),
+          KEY `token_hash` (`token_hash`)
+        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb3 COLLATE=utf8mb3_czech_ci;
+    ",
+    5 => "ALTER TABLE `session` ADD COLUMN `uid` int unsigned DEFAULT NULL, ADD KEY `uid` (`uid`);",
 };
```

<!-- pwe-web: mujweb-ucty | uprava conf/mysql.dbversion -->
```diff
     # Migrace schematu: engine aplikuje klice vetsi nez aktualni verze (tabulka dbversion), kazdy klic = jeden
-    # prikaz SQL. Hotove kroky uz nemente - dalsi zmeny pridavejte jako 3 => "CREATE TABLE ...", 4 => "ALTER TABLE ...".
+    # prikaz SQL. Hotove kroky uz nemente - dalsi zmeny pridavejte jako 6 => "CREATE TABLE ...", 7 => "ALTER TABLE ...".
     1 => "
@@
     ",
+    # Ucty: fronta e-mailu (mailqueue), ucty (account) a prihlaseny ucet v radku session (sloupec uid).
+    3 => "
+        CREATE TABLE `mailqueue` (
+          `mid` int unsigned NOT NULL AUTO_INCREMENT,
+          `mailfrom` varchar(256) NOT NULL,
+          `mailto` text NOT NULL,
+          `cc` text DEFAULT NULL,
+          `bcc` text DEFAULT NULL,
+          `replyto` text DEFAULT NULL,
+          `returnpath` varchar(256) DEFAULT NULL,
+          `errorto` varchar(256) DEFAULT NULL,
+          `subject` text NOT NULL,
+          `text` mediumtext NOT NULL,
+          `textalt` mediumtext DEFAULT NULL,
+          `attachment` mediumblob DEFAULT NULL,
+          `sendstatus` enum ('Y', 'N', 'E') NOT NULL DEFAULT 'N',
+          `started` datetime NOT NULL DEFAULT CURRENT_TIMESTAMP,
+          `updated` timestamp NULL DEFAULT NULL ON UPDATE CURRENT_TIMESTAMP,
+          `created` timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP,
+          PRIMARY KEY (`mid`),
+          KEY `sendstatus` (`sendstatus`)
+        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb3 COLLATE=utf8mb3_czech_ci;
+    ",
+    4 => "
+        CREATE TABLE `account` (
+          `uid` int unsigned NOT NULL AUTO_INCREMENT,
+          `email` varchar(254) NOT NULL,
+          `password_hash` varchar(255) DEFAULT NULL,
+          `name` varchar(120) DEFAULT NULL,
+          `groups` varchar(255) DEFAULT NULL,
+          `active` tinyint(1) NOT NULL DEFAULT 1,
+          `email_verified` datetime DEFAULT NULL,
+          `token_hash` char(64) DEFAULT NULL,
+          `token_type` varchar(16) DEFAULT NULL,
+          `token_expire` datetime DEFAULT NULL,
+          `lang` varchar(32) DEFAULT NULL,
+          `last_login` datetime DEFAULT NULL,
+          `updated` timestamp NULL DEFAULT NULL ON UPDATE CURRENT_TIMESTAMP,
+          `created` timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP,
+          PRIMARY KEY (`uid`),
+          UNIQUE KEY `email` (`email`),
+          KEY `token_hash` (`token_hash`)
+        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb3 COLLATE=utf8mb3_czech_ci;
+    ",
+    5 => "ALTER TABLE `session` ADD COLUMN `uid` int unsigned DEFAULT NULL, ADD KEY `uid` (`uid`);",
 };
```

<!-- pwe-web: mujweb-ucty | uprava conf/postgres.dbversion -->
```diff
     # Migrace schematu: engine aplikuje klice vetsi nez aktualni verze (tabulka dbversion), kazdy klic = jeden
-    # prikaz SQL. Hotove kroky uz nemente - dalsi zmeny pridavejte jako 4 => "CREATE TABLE ...", 5 => "ALTER TABLE ...".
+    # prikaz SQL. Hotove kroky uz nemente - dalsi zmeny pridavejte jako 9 => "CREATE TABLE ...", 10 => "ALTER TABLE ...".
     1 => "
@@
     3 => "CREATE INDEX throttle_expire ON throttle (expire);",
+    # Ucty: fronta e-mailu (mailqueue), ucty (account) a prihlaseny ucet v radku session (sloupec uid).
+    4 => "
+        CREATE TABLE mailqueue (
+            mid         SERIAL        NOT NULL PRIMARY KEY,
+            mailfrom    VARCHAR(256)  NOT NULL,
+            mailto      TEXT          NOT NULL,
+            cc          TEXT          NULL,
+            bcc         TEXT          NULL,
+            replyto     VARCHAR(256)  NULL,
+            returnpath  VARCHAR(256)  NULL,
+            errorto     VARCHAR(256)  NULL,
+            subject     TEXT          NOT NULL,
+            text        TEXT          NOT NULL,
+            textalt     TEXT          NULL,
+            attachment  BYTEA         NULL,
+            sendstatus  VARCHAR(1)    NOT NULL DEFAULT 'N',
+            started     TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
+            updated     TIMESTAMP WITH TIME ZONE NULL,
+            created     TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW()
+        );
+    ",
+    5 => "
+        CREATE TABLE account (
+            uid             SERIAL        NOT NULL PRIMARY KEY,
+            email           VARCHAR(254)  NOT NULL,
+            password_hash   VARCHAR(255)  NULL,
+            name            VARCHAR(120)  NULL,
+            groups          VARCHAR(255)  NULL,
+            active          BOOLEAN       NOT NULL DEFAULT TRUE,
+            email_verified  TIMESTAMP     NULL,
+            token_hash      CHAR(64)      NULL,
+            token_type      VARCHAR(16)   NULL,
+            token_expire    TIMESTAMP     NULL,
+            lang            VARCHAR(32)   NULL,
+            last_login      TIMESTAMP     NULL,
+            updated         TIMESTAMP WITH TIME ZONE NULL,
+            created         TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
+            CONSTRAINT account_email_key UNIQUE (email)
+        );
+    ",
+    6 => "CREATE INDEX account_token_hash_idx ON account (token_hash);",
+    7 => "ALTER TABLE session ADD COLUMN uid INT NULL;",
+    8 => "CREATE INDEX session_uid_idx ON session (uid);",
 };
```

### Přihlášený účet

<!-- pwe-web: mujweb-ucty | uprava Services/UserAccount/UserAccount.pm -->
```diff

-my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $SESSION);
+my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $SESSION, $ACCOUNTS);

 =head2 B<[Public] new($conf,$log,$validate,$dbi,$entities,$user,$web)>

-    Sluzba uzivatelskeho uctu nad Services::Session (tabulka session v DB). V kazdem requestu
-    nacte session, ucet a skupiny uzivatele. Do stranek se injektuje metodou
-    Service_UserAccount a nahrazuje $USER (nezname metody deleguje na Session -> Libs::User).
+    Sluzba uzivatelskeho uctu nad Services::Session (tabulka session v DB) a Services::Accounts
+    (tabulka account). V kazdem requestu nacte session, prihlaseny ucet a jeho skupiny. Do stranek
+    se injektuje metodou Service_UserAccount a nahrazuje $USER (nezname metody deleguje na
+    Session -> Libs::User).

     POZOR: ve vyvojovem rezimu (conf pwe.development = 1, vychozi 0) dostane KAZDY navstevnik
-    skupinu 'admin' - zkratka pro vyvoj stranek s pravy, nez web dostane prihlaseni. V provozu
-    musi byt pwe.development 0 (image webu ho ma zapecene). Skutecne prihlaseni doplnte do
-    newRequest a zkratku pak odstrante.
+    skupinu 'admin'. V provozu musi byt pwe.development 0 (image webu ho ma zapecene).

@@

+=head2 B<[Private] Service_Accounts($service)>
+
+    Injektaz sluzby Accounts (vola loader): prihlaseny ucet.
+
+=cut
+
+sub Service_Accounts {
+    my ($self, $input) = @_;
+    $ACCOUNTS = $input;
+}
+
 =head2 B<[Public] newRequest()>

     Zacatek requestu (vola Libs::Services): nacte/zalozi session (Services::Session::newSession),
-    vynuluje ucet a nastavi skupiny - jen ve vyvojovem rezimu (pwe.development = 1) admin,
-    jinak zustava guest.
+    prevezme prihlaseny ucet a jeho skupiny ze sluzby Accounts; ve vyvojovem rezimu
+    (pwe.development = 1) navic skupina admin.

@@

-    # TODO prihlaseni: podle hodnoty v session (napr. $SESSION->getValue('uid')) nacist ucet
-    #      z vlastni entity a nastavit skupiny ($USER->addGroup('user')).
-    #      Akce prihlaseni: jen POST ($self->{'method'}->{'login'} = ['POST']), formular s tokenem
-    #      (INCLUDE templates/csrf.html) a po overeni hesla $USER->regenerateSid() - nove session id.
-    #      Akce odhlaseni: take jen POST a v ni $USER->destroySession() (zahodi radek session i jeji id).
+    # prihlaseny ucet: Services::Accounts ho nacte podle sloupce uid session a nastavi $USER uid a skupiny
+    my $account = $ACCOUNTS->current();
+    if ($account) {
+        $self->{'account'} = $account;
+        $self->{'group'}->{$_} = 1 foreach (grep { length($_) } ($ACCOUNTS->conf('group'), @{$account->{'groups'}}));
+    }

@@

-    Vraci hash dat uctu prihlaseneho uzivatele (prazdny, dokud neni implementovano prihlaseni).
+    Vraci hash uctu prihlaseneho uzivatele (uid, email, name, groups, ...), prazdny hash, kdyz
+    nikdo prihlasen neni.

@@
     require Services::Session::Session;
+    require Services::Accounts::Accounts;
     $CONF     = new Libs::Config;
@@
     $SESSION  = new Services::Session::Session;
+    $ACCOUNTS = new Services::Accounts::Accounts;
 }
```

### Položka menu

<!-- pwe-web: mujweb-ucty | uprava Sites/Default/layout_body.html -->
```diff
       <ul class="navbar-nav ms-auto">
+        <li class="nav-item"><a class="nav-link[% IF idp == "account" %] active[% END %]" href="[% pwe.url(page='account') | html %]">[% rb.menu_account %]</a></li>
         [% IF languages.size > 1 %][% FOREACH l IN languages %]<li class="nav-item"><a class="nav-link[% IF use_language == l %] active fw-bold[% END %]" href="[% script_name | html %]?page=default&amp;func=setlanguage&amp;lang=[% l | uri | html %]">[% l | html %]</a></li>[% END %][% END %]
```

<!-- pwe-web: mujweb-ucty | uprava Sites/Default/rb.tmpl -->
```diff
 [% SET rb.menu_home = "Domů" %]
+[% SET rb.menu_account = "Účet" %]
 [% SET rb.footer_text = "Postaveno na PWE (Perl Web Engine)." %]
```

<!-- pwe-web: mujweb-ucty | uprava Sites/Default/rb_EN.tmpl -->
```diff
 [% SET rb.menu_home = "Home" %]
+[% SET rb.menu_account = "Account" %]
 [% SET rb.footer_text = "Powered by PWE (Perl Web Engine)." %]
```

### Ověření

<!-- pwe-web: mujweb-ucty | overeni -->
| Request | Stav | Odpověď obsahuje | Odpověď neobsahuje |
| --- | --- | --- | --- |
| `page=default&func=default` | 200 | `Účet` | |
| `page=account` | 200 | `type="password"` `name="csrf_token"` | |
| `POST page=account&func=login&email=nikdo@example.com&password=spatneheslo1` | 200 | | `[E]` |

## 4. Web s přihlášením přes jinou službu

Kostra z oddílu 3 a k ní stránka a služba `identity` z enginu: přihlášení účtem Google, Seznam, Facebook,
Microsoft, mojeID a LinkedIn. Jak se aplikace u služeb registruje a jak se účty propojují, popisuje
[kapitola 11](11-uzivatele-a-prava.md#přihlášení-přes-jinou-službu).

<!-- pwe-web: mujweb-identita | zaklad mujweb-ucty -->

### Konfigurace

<!-- pwe-web: mujweb-identita | uprava conf/web.conf -->
```diff
-        core_pages        => ["css", "errorPage", "systemPage", "account"],
+        core_pages        => ["css", "errorPage", "systemPage", "account", "identity"],
         core_sites        => [],
-        core_services     => ["DBTable", "Session", "Throttle", "Email", "Accounts"],
-        core_entities     => ["Session", "MailQueue", "Account"],
+        core_services     => ["DBTable", "Session", "Throttle", "Email", "Accounts", "Http", "Identity"],
+        core_entities     => ["Session", "MailQueue", "Account", "Identity"],
@@
         email_from      => "",                                        # odesilatel e-mailu uctu ("" = email.from, web.email_from, web.company_email, web.email_admin)
     },
+
+    # Prihlaseni pres jinou sluzbu (Services::Identity a stranka identity z enginu). Sluzba se nabidne, kdyz ma id i secret
+    # aplikace, kterou jste u ni zaregistrovali; secret jen promennou PWE_CONF_identity_<sluzba>_secret, nikdy do gitu.
+    identity => {
+        google_id        => "",
+        google_secret    => "",
+        seznam_id        => "",
+        seznam_secret    => "",
+        facebook_id      => "",
+        facebook_secret  => "",
+        microsoft_id     => "",
+        microsoft_secret => "",
+        mojeid_id        => "",
+        mojeid_secret    => "",
+        linkedin_id      => "",
+        linkedin_secret  => "",
+        page             => "",                                      # stranka, na ktere prihlaseny propojeni spravuje ("" = accounts.page)
+    },
@@
-        routes              => [],                                    # hezke adresy: { path => "/clanek/:slug", page => "clanek", func => "detail" }
+        routes              => [                                      # hezke adresy: { path => "/clanek/:slug", page => "clanek", func => "detail" }
+            { path => "/login/verify",             page => "identity" },
+            { path => "/login/:provider/callback", page => "identity", func => "callback" },
+        ],
@@
-        csp                 => "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; font-src 'self'; object-src 'none'; base-uri 'self'; form-action 'self'; frame-ancestors 'self'",
+        csp                 => "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; font-src 'self'; object-src 'none'; base-uri 'self'; form-action 'self' https://accounts.google.com https://login.seznam.cz https://*.facebook.com https://login.microsoftonline.com https://login.live.com https://mojeid.cz https://www.linkedin.com; frame-ancestors 'self'",
@@
-        mask_params          => [],                                   # dalsi casti nazvu parametru (regularni vyrazy), jejichz hodnoty se v logu nahrazuji ***
+        mask_params          => ['\Acode\z', '\Astate\z'],                # dalsi casti nazvu parametru (regularni vyrazy), jejichz hodnoty se v logu nahrazuji ***
```

### Migrace schématu

<!-- pwe-web: mujweb-identita | uprava conf/mariadb.dbversion -->
```diff
-    # prikaz SQL. Hotove kroky uz nemente - dalsi zmeny pridavejte jako 6 => "CREATE TABLE ...", 7 => "ALTER TABLE ...".
+    # prikaz SQL. Hotove kroky uz nemente - dalsi zmeny pridavejte jako 8 => "CREATE TABLE ...", 9 => "ALTER TABLE ...".
@@
     5 => "ALTER TABLE `session` ADD COLUMN `uid` int unsigned DEFAULT NULL, ADD KEY `uid` (`uid`);",
+    # Prihlaseni pres jinou sluzbu: propojeni uctu (subject = id uzivatele u sluzby) a rozpracovane prihlaseni (JSON).
+    6 => "
+        CREATE TABLE `account_identity` (
+          `id` int unsigned NOT NULL AUTO_INCREMENT,
+          `uid` int unsigned NOT NULL,
+          `provider` varchar(32) NOT NULL,
+          `subject` varchar(255) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
+          `last_login` datetime DEFAULT NULL,
+          `updated` timestamp NULL DEFAULT NULL ON UPDATE CURRENT_TIMESTAMP,
+          `created` timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP,
+          PRIMARY KEY (`id`),
+          UNIQUE KEY `provider_subject` (`provider`,`subject`),
+          UNIQUE KEY `uid_provider` (`uid`,`provider`),
+          CONSTRAINT `account_identity_uid` FOREIGN KEY (`uid`) REFERENCES `account` (`uid`) ON DELETE CASCADE
+        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb3 COLLATE=utf8mb3_czech_ci;
+    ",
+    7 => "ALTER TABLE `session` ADD COLUMN `login_flow` text DEFAULT NULL;",
```

<!-- pwe-web: mujweb-identita | uprava conf/mysql.dbversion -->
```diff
-    # prikaz SQL. Hotove kroky uz nemente - dalsi zmeny pridavejte jako 6 => "CREATE TABLE ...", 7 => "ALTER TABLE ...".
+    # prikaz SQL. Hotove kroky uz nemente - dalsi zmeny pridavejte jako 8 => "CREATE TABLE ...", 9 => "ALTER TABLE ...".
@@
     5 => "ALTER TABLE `session` ADD COLUMN `uid` int unsigned DEFAULT NULL, ADD KEY `uid` (`uid`);",
+    # Prihlaseni pres jinou sluzbu: propojeni uctu (subject = id uzivatele u sluzby) a rozpracovane prihlaseni (JSON).
+    6 => "
+        CREATE TABLE `account_identity` (
+          `id` int unsigned NOT NULL AUTO_INCREMENT,
+          `uid` int unsigned NOT NULL,
+          `provider` varchar(32) NOT NULL,
+          `subject` varchar(255) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
+          `last_login` datetime DEFAULT NULL,
+          `updated` timestamp NULL DEFAULT NULL ON UPDATE CURRENT_TIMESTAMP,
+          `created` timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP,
+          PRIMARY KEY (`id`),
+          UNIQUE KEY `provider_subject` (`provider`,`subject`),
+          UNIQUE KEY `uid_provider` (`uid`,`provider`),
+          CONSTRAINT `account_identity_uid` FOREIGN KEY (`uid`) REFERENCES `account` (`uid`) ON DELETE CASCADE
+        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb3 COLLATE=utf8mb3_czech_ci;
+    ",
+    7 => "ALTER TABLE `session` ADD COLUMN `login_flow` text DEFAULT NULL;",
```

<!-- pwe-web: mujweb-identita | uprava conf/postgres.dbversion -->
```diff
-    # prikaz SQL. Hotove kroky uz nemente - dalsi zmeny pridavejte jako 9 => "CREATE TABLE ...", 10 => "ALTER TABLE ...".
+    # prikaz SQL. Hotove kroky uz nemente - dalsi zmeny pridavejte jako 11 => "CREATE TABLE ...", 12 => "ALTER TABLE ...".
@@
     8 => "CREATE INDEX session_uid_idx ON session (uid);",
+    # Prihlaseni pres jinou sluzbu: propojeni uctu (subject = id uzivatele u sluzby) a rozpracovane prihlaseni (JSON).
+    9 => "
+        CREATE TABLE account_identity (
+            id              SERIAL        NOT NULL PRIMARY KEY,
+            uid             INT           NOT NULL REFERENCES account (uid) ON DELETE CASCADE,
+            provider        VARCHAR(32)   NOT NULL,
+            subject         VARCHAR(255)  NOT NULL,
+            last_login      TIMESTAMP     NULL,
+            updated         TIMESTAMP WITH TIME ZONE NULL,
+            created         TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
+            CONSTRAINT account_identity_subject_key UNIQUE (provider, subject),
+            CONSTRAINT account_identity_uid_key UNIQUE (uid, provider)
+        );
+    ",
+    10 => "ALTER TABLE session ADD COLUMN login_flow TEXT NULL;",
```

### Ověření

Tlačítko služby se ukáže, až má web vyplněné `google_id` a `google_secret`; ověření běží s oběma.

<!-- pwe-web: mujweb-identita | overeni -->
| Request | Stav | Odpověď obsahuje | Odpověď neobsahuje |
| --- | --- | --- | --- |
| `page=account` | 200 | `type="password"` `value="google"` | `value="facebook"` |
| `POST page=identity&func=start&provider=google` | 303 | `Location: https://accounts.google.com/o/oauth2/v2/auth?response_type=code` `%2Flogin%2Fgoogle%2Fcallback` | |
| `POST page=identity&func=start&provider=facebook` | 404 | | |
| `page=identity&func=callback&provider=google&state=podvrzeny&code=x` | 302 | `page=account` | |
| `page=account` | 200 | `Přihlášení vypršelo` | |

## Stránka, služba, vzhled a entita

Kostra dalších modulů je v kapitolách, které je popisují: [stránka](04-stranky.md#kostra),
[vzhled](07-vzhled-site.md#modul-vzhledu), [služba](08-sluzby.md#kontrakt)
a [entita](09-databaze-a-entity.md#definice). Úplné příklady s ověřenými odpověďmi jsou
v [ukázkách](ukazky/README.md).
