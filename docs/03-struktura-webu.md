# 03 — Struktura webu a konfigurace

Web je adresář `webapps/<nazev>/`. Obsahuje **jen** vlastní kód a konfiguraci; engine (adresář
`PWE/` v kořeni repozitáře) je mimo něj a web ho dostane přes proměnné prostředí
`PWE_CONF_pwe_home` (kořen webu) a `PWE_CONF_pwe_core` (kořen enginu, tedy cesta k adresáři `PWE/`).
Tato kapitola popisuje každý soubor webu a kompletní referenci konfigurace.

## Anatomie webu

Tak vypadá web vytvořený `make new WEB=<nazev> ARGS='--db mariadb --lang CZE,EN'`:

```text
webapps/<nazev>/
├── conf/
│   ├── web.conf                   hlavní konfigurace (Perl hash) — viz reference níže
│   ├── database.conf              -> symlink na <driver>.conf (vytvoří generátor; v kontejneru ho podle PWE_PROFILE nastavuje entrypoint image; v .gitignore)
│   ├── mariadb.conf  mysql.conf  postgres.conf     připojení k DB pro jednotlivé drivery
│   └── mariadb.dbversion  mysql.dbversion  postgres.dbversion   migrace schématu (tabulka session a tabulky webu)
├── Pages/
│   └── default/                   úvodní stránka: default.pm, main.html, msg.html, rb.tmpl, rb_EN.tmpl
├── Sites/
│   └── Default/                   vzhled: Default.pm, layout_header.html, layout_body.html, layout_footer.html, rb*.tmpl
├── Services/
│   └── UserAccount/               účet a skupiny uživatele (UserAccount.pm, rb*.tmpl)
├── Entities/                      vlastní entity (tabulky webu); prázdné u webu bez DB
├── static/
│   ├── css/site.css               vlastní styly (Bootstrap, jQuery, Font Awesome a pwe.js jsou v enginu)
│   └── images/                    vlastní obrázky
├── ramdisk/  sessions/  uploadfile/  log/     dočasná data (v .gitignore webu i enginu; zakládá generátor, run-webapp.sh, sestavení image webu i entrypoint image)
├── Dockerfile                     image webu: závislostní image (pwe-<profil>, bez databáze pwe-base) + engine z repozitáře + tento web
├── .htaccess                      Apache: veřejné jsou jen assets/, static/, uploadfile/, favicon.ico a robots.txt
├── .gitignore                     co nepatří do repozitáře webu (dočasná data, conf/local.env, soukromé klíče)
├── robots.txt                     servírován z kořene (pwe.assets_file)
├── vars                           proměnné pro ruční běh v CGI režimu (. vars)
└── README.md                      popis webu
```

Pravidla, která z toho plynou:

- **Konvence názvů je striktní.** Modul `X` je `Pages/X/X.pm` s balíčkem `Pages::X::X`
  (stejně `Sites::`, `Services::`, `Entities::`) a `X` je identifikátor Perlu (písmena, číslice,
  podtržítko; začíná písmenem). Adresář, ve kterém soubor `X.pm` není, loader přeskočí **bez záznamu
  v logu**; modul se špatným řádkem `package` se nenačte a v logu je `[E] … failed construction`.
- Ke každému modulu patří `rb.tmpl` (výchozí jazyk = první v `http.languages`) a
  `rb_<LANG>.tmpl` pro každý další jazyk. Soubory **musí končit prázdným řádkem**.
- Šablony stránky leží vedle modulu (`Pages/X/main.html`, `msg.html`, další `.html`) a
  v kódu se adresují relativně ke kořeni: `"Pages/X/main.html"`.
- Vlastní statika je ve `static/`; v HTML se odkazuje `static/css/site.css`, engine ji
  servíruje přes `pwe.assets_dir` (v produkci ji může servírovat přímo webserver).
- Modul stejného jména ve webu **přebije** modul enginu (např. vlastní `Pages/errorPage`).
  Stejně tak šablona `templates/messenger.html` ve webu přebije šablonu enginu.

## `conf/web.conf`

Soubor je Perl hash (`{ sekce => { klic => hodnota } }`), načítá ho `Libs::Config` při startu.
V kódu se čte `$CONF->getValue("sekce", "klic", $default)`. Klíč s hodnotou `undef` se
považuje za nenastavený (vrátí se default), hodnoty `0` a `''` se vrací tak, jak jsou.

Soubor je **kód Perlu**: engine ho při startu vyhodnotí (`do`), stejně jako nástroje `make check`
a `make module` (ty i na hostiteli). Cizí web proto nespouštěj ani nekontroluj, dokud jeho
`conf/web.conf` nevěříš.

Každý klíč lze **přepsat proměnnou prostředí** `PWE_CONF_<sekce>_<klic>` (např.
`PWE_CONF_log_loglevel=4`, `PWE_CONF_pwe_development=0`) a klíče databáze
`PWE_CONF_dbi_<dbid>_<klic>` (`PWE_CONF_dbi_db1_password=…`). **Přepíše se jen klíč, který
v konfiguraci existuje** — hesla tak nepatří do souborů, ale do prostředí. Platí to i pro klíče
přidané ve verzi 3.0.0 (`http.csrf_check`, `pwe.strict_validation`, `http.cookie_secure`, …): web
založený starším generátorem je v `conf/web.conf` nemá, takže je proměnná prostředí nenastaví, dokud
je do souboru nedoplníš (stačí s výchozí hodnotou enginu z tabulek níže). Hodnota z prostředí je vždy
**řetězec**: pole (např. `http.languages`, `pwe.smtp_servers`) takto přepsat nejde (výjimkou jsou
`pwe.core_*`, které berou i názvy oddělené čárkou) a u přepínačů 0/1 piš `0` nebo `1` — řetězec
`false` je v Perlu pravdivý. Jen `pwe.development` čte engine přísně (`1`, `true`, `yes`, `on` =
zapnuto, cokoli jiného vypnuto).

### Sekce `pwe` — engine

| Klíč | Výchozí (generátor) | Význam |
| --- | --- | --- |
| `home` | doplní engine | kořen webu (z `PWE_CONF_pwe_home`); nenastavovat |
| `core` | doplní engine | kořen enginu = adresář `PWE/` (z `PWE_CONF_pwe_core`, jinak adresář skriptu `pwe.fcgi`; v kontejnerech `/PWE/PWE`); nenastavovat |
| `cgi_script_name` | doplní engine | název skriptu (`pwe.fcgi`); v šablonách `script_name` |
| `default_page`, `default_func` | `default`, `default` | stránka a akce bez parametrů `page`/`func` |
| `pages_dir`, `sites_dir`, `services_dir`, `entities_dir` | `Pages/`, `Sites/`, `Services/`, `Entities/` | adresáře modulů (relativně k oběma kořenům) |
| `require_core` | `">=<aktuální verze>"` | požadovaná verze enginu z `PWE/VERSION` (`>=1.2`, `=2.1` = řada 2.1.x, `>2.0`); při nesplnění engine nenastartuje |
| `core_pages` | `["css","errorPage","systemPage"]` | stránky enginu, které web používá; `errorPage` a `systemPage` potřebuje každý web (chybové stavy, statické soubory). S `--examples` navíc ukázky `ajaxExamples`, `formExamples`, `responsive` — jen pro vývoj (stránky dokumentace z `--examples` jsou vlastní moduly webu, do `core_pages` nepatří) |
| `core_sites` | `[]` | vzhledy enginu (web má vlastní `Sites/Default`); výchozí bez klíče `["Default"]` |
| `core_services` | `["DBTable","Session"]` s DB, `[]` bez DB | služby enginu (`Session`, `DBTable`, `Email`, `UserAccount`) |
| `core_entities` | `["Session"]` s DB | entity enginu (`Session`, `MailQueue`). Služba `DBTable` entitu od verze 3.0.0 nemá; starší `web.conf`, který `DBTable` v seznamu ještě uvádí, engine načte dál (seznam jen povoluje, co se smí načíst) — položku přesto odstraň |
| `enable_opt` | `1` | ukládat data uživatele mezi requesty (opts). Web bez tohoto klíče opts nenačítá ani neukládá. Parametr requestu `opt`, kterým šlo do verze 2.x ukládání pro jeden request vypnout, engine už nečte |
| `save_opt_to` | `db` s DB, `file` bez DB | `file` = soubor v `opts_dir` (`Libs::User`), `db` = ukládá aplikace přes `Services::Session` |
| `opts_dir` | `sessions/` | adresář opts souborů (`<3 znaky sid>/<sid>.bin`) při `save_opt_to = file` |
| `expire_opts_time` | `48` | po kolika hodinách od poslední změny soubor opts expiruje (engine ho nenačte a smaže); bez klíče nebo `0` = bez expirace |
| `upload_dir` | `uploadfile/` | cílový adresář `$USER->saveUploadFile` |
| `cgi_maxfilesize` | `1048576` (1 MB); s `--examples` `10 * 1048576` | největší tělo requestu v bajtech — platí pro **každou** stránku ještě před kontrolou práv (větší request → `errorPage/cgi_error`, 413). Nastav nejmenší hodnotu, kterou web potřebuje, a stejný limit ve webserveru (`client_max_body_size`) |
| `cgi_disableupload` | `1`; s `--examples` `0` | `1` = nahrávání souborů vypnuté. Zapni (`0`), jen když web upload má |
| `cgi_tmpdirectory` | `ramdisk/` | adresář dočasných souborů webu, relativně k `pwe.home`. Dočasné soubory nahrávaných souborů (upload) jdou do jeho podadresáře `cgitemp/` (např. `<web>/ramdisk/cgitemp/`), který engine založí při prvním uploadu s právy 0700; soubory mají práva 0600 a s koncem requestu zanikají. Bez klíče (výchozí hodnota enginu) nebo s prázdnou hodnotou rozhoduje systém (`TMPDIR`, jinak `/tmp`). Adresář nesmí ležet v cestě, kterou web servíruje (`assets_dir`, `assets_browse_dir`, `upload_dir`), ani obsahovat `..` — takovou hodnotu engine odmítne (`[E]` v logu při startu) a dočasné soubory nechá na systému; stejně když adresář nejde založit. Je to i záložní dočasný adresář služby `Email` (rozbalování příloh), když nejde psát do systémového |
| `cgi_maxopentries` | `1000` | **nemá účinek** (býval to počet pokusů o založení dočasného souboru ve starém CGI.pm); klíč zůstává jen kvůli starším konfiguracím |
| `assets_dir` | `"assets/, static/"`; s `--examples` i `uploadfile/` | adresáře, ze kterých smí engine servírovat soubory (`assets/` = engine, `static/` = web); čárkami oddělený řetězec. Adresář s nahranými soubory sem přidej, jen když u uploadu kontroluješ typ souboru. V compose statiku i `uploadfile/` servíruje nginx přímo a tento klíč nečte |
| `assets_file` | `"/favicon.ico, robots.txt"` | konkrétní soubory servírované z kořene |
| `assets_browse_dir` | `""`; s `--examples` `uploadfile/` | adresáře, jejichž obsah smí **kdokoli** vypsat (`systemPage/folder`); prázdné = žádný |
| `development` | `0` | vývojový režim: `1` = v šablonách `conf_development` (DataDump v patičce) a vygenerovaná služba `UserAccount` dá skupinu `admin` **každému návštěvníkovi**. Jen pro vývoj (`PWE_CONF_pwe_development=1` v `conf/local.env`); **v provozu vždy 0** — `Dockerfile` webu ho má zapečené (`ENV PWE_CONF_pwe_development=0`). Zapíná jen `1`/`true`/`yes`/`on` |
| `prettyhtml` | — | `1` = zjednodušit bílé znaky ve výstupu `printHtmlHeader`, `printHtmlLayout` i ve fragmentech `printAjaxLayout` (může změnit i vložené skripty) |
| `db_ping_interval` | `60` | jak často (s) ověřovat DB spojení pingem; `0` = každý request |
| `rb_cache` | `1` | `1` = soubory `rb*.tmpl`, které obsahují jen statické texty, se vyhodnotí jednou za proces a rendery dostávají kopii; `0` = vyhodnocovat při každém renderu jako do verze 2.x ([06](06-sablony-a-i18n.md#jak-se-texty-dostanou-do-šablony)) |
| `smtp_servers` | `[]` | seznam názvů sekcí SMTP (např. `["smtp_primary"]`) pro e-mailové reporty a `Services::Email` |
| `default_tmpl` | `templates/` | rezervované; engine ho nečte |

Klíče `core`, `core_*` a `require_core` se jmenují podle pojmu „kořen enginu“ (core), ne podle
adresáře — engine leží v adresáři `PWE/`. Názvy klíčů jsou součást kontraktu a nemění se.

**Klíče sekce `pwe` přidané ve verzi 3.0.0.** Sloupec *Engine* je hodnota, která platí, když klíč
v `conf/web.conf` chybí (tedy pro web založený starším generátorem — chování jako ve 2.x); sloupec
*Generátor* je hodnota, kterou do nového webu zapisuje `make new`.

| Klíč | Engine | Generátor | Význam |
| --- | --- | --- | --- |
| `strict_validation` | `0` | `1` | `1` = chyba deklarativní validace u akce bez atributu `error` končí kódem 400; `0` = akce se zavolá s polem chyb ([04](04-stranky.md#error--chybová-metoda-validace)) |
| `utf8_check` | `0` | `1` | `1` = request, jehož název nebo hodnota parametru není platné UTF-8, končí kódem 400 |
| `health_path` | `/healthz` | `/healthz` | adresa pro sondy: `200 ok`, při nedostupné databázi `503 unavailable`; bez session, cookie a záznamu v logu (jen úroveň debug). `""` = vypnuto ([17](17-nasazeni.md#sondy-healthz)) |
| `static_session` | `1` | `0` | `0` = statický soubor, zakázanou cestu a 404 mimo stránky engine obslouží bez session, služeb a vzhledu (rychlejší; odpověď včetně chybové stránky neposílá `Set-Cookie`); `1` = se session jako dřív. Platí jen, když `systemPage::file` nemá omezení skupin |
| `static_deny_status` | `401` | — | stav pro zakázanou statickou cestu (mimo `assets_dir`, s `..`); `404` = stejná odpověď jako pro neexistující soubor |
| `opts_cleanup_every` | `20` | `20` | úklid expirovaných opts souborů při každém N-tém nově založeném souboru (`0` = vypnuto); potřebuje `expire_opts_time` |
| `opts_save_last` | `0` | `0` | `1` = ukládat do opts i poslední stránku, akci, prostředí a parametry requestu (`$USER->getLastParam`); `0` = neukládat, `getLastParam` vrací výchozí hodnotu |
| `upload_deny_ext` | `[]` | `["html","htm","xhtml","svg","xml","js","mjs"]` | další přípony, které `saveUploadFile` neuloží, dokud je volající výslovně nepovolí volbou `ext` (pole, nebo řetězec oddělený čárkou či mezerou). Spustitelné přípony (`php`, `pl`, `cgi`, `py`, `sh`, `tmpl`, `htaccess`, …) odmítá engine vždy |
| `assets_untrusted_dir` | hodnota `upload_dir` | — | adresáře s obsahem od uživatelů (čárkami oddělený řetězec): soubory aktivních typů (HTML, SVG, XML, JavaScript) z nich `systemPage` posílá jen jako přílohu |

### Sekce `http` — HTTP a texty webu

| Klíč | Engine | Generátor | Význam |
| --- | --- | --- | --- |
| `languages` | `["CZE"]` | podle `--lang` | pole jazyků, první je výchozí (`rb.tmpl`), další mají `rb_<LANG>.tmpl`; validátor `is_language` |
| `lang_codes` | vestavěná tabulka | — | převod jazyka na kód pro `<html lang>` (proměnná `lang_code`), např. `{ CZE => 'cs', EN => 'en-GB' }`; doplňuje a přepisuje vestavěnou tabulku |
| `cookie_name` | — | podle názvu webu | název session cookie — **unikátní pro každý web** |
| `http_host_path` | — | `/` | `path` cookie a kořen webu pro `$WEB->absUrl` a pro náhradní cíl `$WEB->redirect` |
| `cookie_expire_guest`, `cookie_expire_day` | 100 dní | `3`, — | expirace cookie ve dnech (`cookie_expire_day` má přednost); `cookie_expire_guest` používá i DB session (`Services::Session`) |
| `cookie_expire_user` | — | `30` | rezervováno pro vlastní kód |
| `cookie_httponly` | `1` | `1` | atribut `HttpOnly` session cookie (JavaScript ji nepřečte) |
| `cookie_samesite` | `Lax` | `Lax` | atribut `SameSite`: `Lax`, `Strict`, `None` (vynutí `Secure`); `""` = bez atributu |
| `cookie_secure` | `auto` | `auto` | atribut `Secure`: `auto` = při HTTPS (webserver předal `HTTPS=on`), `1` = vždy, `0` = nikdy |
| `cookie_domain` | žádná | `""` | bez hodnoty platí cookie jen pro přesný host; `host` = doména z hlavičky `Host` (chování do 2.x), nebo pevná doména (`example.cz`) i pro subdomény |
| `cookie_legacy_cleanup` | `1` | — | při přechodu z 2.x jednou smaže starou cookie s doménou (když klient posílá dvě cookie stejného jména nebo dostává nové sid); `0` = vypnuto |
| `csrf_check` | `0` | `1` | `1` = request jinou metodou než GET/HEAD/OPTIONS musí nést token session (pole `csrf_token` nebo hlavička `X-CSRF-Token`), jinak 403 ([04](04-stranky.md#csrf--kontrola-tokenu-proti-csrf)) |
| `allowed_methods` | `GET HEAD POST PUT PATCH DELETE OPTIONS` | `["GET","HEAD","POST","OPTIONS"]` | metody HTTP, které web přijímá (pole, nebo řetězec oddělený čárkou či mezerou); jiná = 405. Pro REST API přidej `PUT`, `PATCH`, `DELETE` |
| `security_headers` | tři hlavičky (viz generátor) | `X-Content-Type-Options: nosniff`, `X-Frame-Options: SAMEORIGIN`, `Referrer-Policy: strict-origin-when-cross-origin` | hlavičky každé odpovědi z `printHttpHeader` (hash název → hodnota). Vlastní hash výchozí sadu **nahrazuje celou**, `{}` = žádné. Je to hash, z prostředí přepsat nejde |
| `ajax_content_type` | `text/xml; charset=UTF-8` | — | `Content-Type` odpovědi `printHttpHeader('type' => 'ajax')`; `application/json; charset=UTF-8` jen s aktuálním `pwe.js` |
| `name`, `title`, `keywords`, `description` | — | z `--title` | v šablonách `name_page`, `conf_title`, `conf_keywords`, `conf_description` |
| `base_url` | — | název webu | host webu pro odkazy mimo HTTP request (cron, e-maily) a povolený cíl `$WEB->redirect`; hodnota se schématem (`https://www.example.cz`) je pro absolutní odkazy (`$WEB->absUrl`) závazná i během requestu |
| `base_scheme` | `https` | `https` | schéma absolutních odkazů mimo request, když ho `base_url` nemá |
| `layout_error_header`, `layout_error_body` | — | `templates/LayoutError*.html` | layouty chybových stránek (`errorPage`) |
| `layout_error_msg` | `Pages/errorPage/msg.html` | — | šablona zprávy chybové stránky |
| `session_cleanup_every` | `20` | — | `Services::Session`: úklid expirovaných řádků tabulky `session` při každé N-té nové session (`0` = vypnuto) |
| `dbtable_maxrow_max` | `200` | `200` (jen web s DB) | `Services::DBTable`: nejvyšší počet řádků na stránku, který si návštěvník smí vyžádat parametrem `maxrow`. Klíče `dbtable_cleanup_every` a `dbtable_expire_days` z verze 2.x engine už nečte — služba si nic neukládá, není co uklízet |

### Sekce `web` — vlastní nastavení webu

| Klíč | Význam |
| --- | --- |
| `email_admin` | příjemce e-mailových reportů o pádech a o nedoručených e-mailech |
| `email_subtitle` | předmět reportů |
| `access_vat` | povolené sazby DPH pro `validate_decimal_vat` (např. `[21, 10]`) |
| *cokoli dalšího* | sekce je určena pro klíče aplikace (tutoriál zde má `admin_login`, `admin_password`); čtou se `$CONF->getValue("web", "klic", $default)` a přepisují `PWE_CONF_web_<klic>` |

### Sekce `css`

| Klíč | Význam |
| --- | --- |
| `src_css` | `static` = stránka `css` vrací soubor `static_css`; `scss` = přeloží `scss_src` příkazem `scss_bin` (výsledek uloží do `scss_out`) |
| `static_css` | `/static/css/site.css` |
| `scss_src`, `scss_out`, `scss_bin` | zdroj SCSS, výstup, příkaz (`/usr/bin/sass -C --scss --style=compressed`) |

Vzhled vkládá CSS buď přímo (`static/css/site.css`), nebo přes stránku enginu
`?page=css&func=default` — viz [07 — Vzhled](07-vzhled-site.md).

### Sekce `tmpl` — Template Toolkit

| Klíč | Výchozí | Význam |
| --- | --- | --- |
| `croot` | `ramdisk/templates/` | adresář kompilovaných šablon (relativně k `pwe.home`) |
| `cache` | `1` | zapne kompilační cache na disku (jen spolu s `croot`; přípona `.ttc` + čtyři číslice podle voleb šablony) |
| `evalperl` | 1 | povolit `[% PERL %]` bloky |
| `evalperl_inline` | hodnota `evalperl`; generátor `0` | `[% PERL %]` bloky v **inline** šablonách (text předaný `$WEB->genTmpl` místo souboru); `0` = zakázat |
| `postchomp`, `prechomp`, `trim` | 0 (pro `.html/.css/.js` šablony engine zapíná 1) | ořez bílých znaků |
| `recursion` | 1 | povolit rekurzivní `INCLUDE` |

### Sekce `log`

| Klíč | Význam |
| --- | --- |
| `loglevel` | `0` vypnuto, `1` error, `2` warning, `3` info, `4` debug (`[E]`, `[W]`, `[I]`, `[D]`; `[d]` = měření času) |
| `logout` | `STDERR`, `STDOUT`, cesta k souboru relativně k `pwe.home` (`log/pwe.log`), nebo `undef` = zahodit |
| `filter_list`, `<level>_filter_list` | whitelist balíčků (např. `["Pages::ukoly::ukoly"]`); prázdné = vše |
| `exclude_list`, `<level>_exclude_list` | blacklist balíčků |
| `log_delay`, `log_delay_minimum` | měření času `$LOG->delay()`; zapisuje se jen úsek ≥ minimum (s) |
| `error_report_interval` | stejnou chybu hlásit e-mailem nejvýše jednou za N s (výchozí 300, `0` = vždy) |
| `error_report_env_allow` | proměnné prostředí, které smí hlášení chyby obsahovat navíc v plném znění (výchozí `[]`); ostatní mimo popis requestu se v hlášení nahrazují `[skryto, N znaku]` |
| `mask_params` | další části názvů parametrů (regulární výrazy), jejichž hodnoty se v logu nahrazují `***` (výchozí `[]`). Vždy se maskují `pass`, `pwd`, `heslo`, `secret`, `token`, `csrf`, `authpw`, `api_key`, `cookie`, `authorization` |
| `max_line_length` | nejdelší záznam logu ve znacích (výchozí 16384, `0` = bez omezení) |
| `sql_values` | `1` = záznamy o SQL úrovně error a info obsahují i vázané hodnoty (jen ladění); výchozí `0` = jen jejich počet, hodnoty jsou až v úrovni debug |
| `validation_level` | úroveň záznamů o chybě vstupu návštěvníka (`Not-defined input parameter`, `Invalid rule`, `Invalid input parameter`): výchozí `warning` (`[W]`), dále `error` (chování do verze 2.x), `info`, `debug` |

Klíče `error_report_env_allow`, `mask_params`, `max_line_length`, `sql_values` a `validation_level` jsou nové ve verzi
3.0.0; generátor je zapisuje s výchozími hodnotami enginu. Tvar řádku logu a id requestu:
[16 — Nástroje a ladění](16-nastroje.md#log).

### Sekce `smtp_<nazev>`

Každý název ze `pwe.smtp_servers` je sekce s klíči pro `Libs::Send`:

| Klíč | Engine | Generátor | Význam |
| --- | --- | --- | --- |
| `host`, `port` | —, `25` | `localhost`, `25` | SMTP server |
| `timeout` | `30` | `5` | časový limit spojení (s) |
| `hello` | — | název webu | jméno, kterým se web představí serveru (HELO/EHLO) |
| `ssl`, `starttls` | `0`, `0` | `0`, `0` | `ssl` = SMTPS (port 465), `starttls` = STARTTLS po připojení (port 587) |
| `authid`, `authpw` | — | `""` | přihlášení k SMTP; heslo jen přes `PWE_CONF_smtp_<nazev>_authpw` |
| `auth_require_tls` | `0` | `1` | `1` = přihlášení (AUTH) jen přes `ssl`/`starttls`, jinak se odeslání odmítne (výjimka: `localhost`); `0` = jen varování |
| `ssl_verify` | `1` | `1` | ověřovat certifikát SMTP serveru (`0` jen pro testovací server) |
| `ssl_ca_file` | — | `""` | soubor s vlastní certifikační autoritou (`""` = systémové autority) |
| `debug` | `0` | `0` | `1` = SMTP dialog v logu (obsahuje i AUTH — jen při ladění) |

### Sekce `dbi`

Zůstává prázdná; naplní ji `conf/database.conf`.

## `conf/database.conf` a `<driver>.conf`

`database.conf` je symlink na `mariadb.conf`, `mysql.conf` nebo `postgres.conf` (v pracovní kopii ho
vytvoří generátor, v image webu sestavení; v kontejneru ho podle `PWE_PROFILE` nasměruje vstupní skript
image `entrypoint.sh`). Obsah je hash databází; klíč (`db1`) je `$dbid`,
kterým se databáze adresuje v kódu (`$DBI->select("db1", …)`, entity).

```perl
{
    'db1' => {
        dbdriver       => "mariadb",                  # mysql | mariadb | postgres
        login          => "pwe",                      # přepis: PWE_CONF_dbi_db1_login
        password       => "pwe",                      # přepis: PWE_CONF_dbi_db1_password
        database       => "pwe",                      # přepis: PWE_CONF_dbi_db1_database
        host           => "mariadb",                  # název služby v docker-compose.yml
        port           => 3306,
        logfile        => "log/mariadb",
        loglevel       => 0,                          # trasování DBI do logfile (1 = jen ladění, viz tabulka)
        dao            => 1,                          # zapne DAO/Entity vrstvu (mapa tabulek)
        db_pool        => 3,                          # nejvýš tolik spojení navíc k poolu 0 (MySQL driver má 2 handle na pool)
        db_pool_lazy   => 1,                          # 1 = spojení navíc se otevírá až při použití, 0 = všechna už při startu
        trayconnect    => 10,                         # počet pokusů o (re)připojení
        dsn_options    => "",                         # volitelné: doplňkové volby DSN ovladače, např. "mysql_ssl=1"
        daomap_file    => "conf/mariadb_daomap.dump", # volitelná cache mapy tabulek (pokud existuje, nečte se information_schema)
        dbversion_file => "conf/mariadb.dbversion",   # migrace schématu
        dbversion_session_lock     => 1,              # zámek migrace vázaný na spojení (0 = vypnout); přepis: PWE_CONF_dbi_db1_dbversion_session_lock
        dbversion_legacy_lock_wait => 300,            # po kolika s beze změny převzít zámek po procesu bez zámku spojení (0 = nikdy)
    }
};
```

| Klíč | Význam |
| --- | --- |
| `dbdriver` | `mysql`/`mariadb` → `Libs::MyDBI::DRIVER::MySQL` (dvě spojení: čtecí s autocommit, zapisovací transakční), `postgres` → `DRIVER::Postgre` |
| `login`, `password`, `database`, `host`, `port` | připojení; `schema` navíc pro Postgres (výchozí `public`) |
| `autocommit` | zapisovací spojení: výchozí vypnuto = transakce, po zápisu je nutný `commit` |
| `logfile`, `loglevel` | trasování DBI: `loglevel` 1 a víc zapisuje každé SQL včetně vázaných hodnot (e-maily, hashe hesel) do `logfile`, bez rotace — jen pro ladění (`PWE_CONF_dbi_db1_loglevel=1` v `conf/local.env`). Generátor od 2.2.0 zakládá `0`; starší weby mají `1` |
| `dao` | `1` = při startu načíst strukturu tabulek a zpřístupnit DAO/entity |
| `db_pool` | nejvyšší počet spojení navíc; pool 0 je sdílený pro nízkoúrovňové dotazy, ostatní si půjčují entity |
| `db_pool_lazy` | výchozí `1` = při startu se otevře jen spojení 0 a spojení navíc až ve chvíli, kdy je entity potřebují (pak zůstávají otevřená do konce procesu); `0` = všech `db_pool + 1` spojení už při startu jako do verze 2.x. Přepis: `PWE_CONF_dbi_db1_db_pool_lazy` |
| `trayconnect` | pokusy o připojení při startu a při výpadku (po 1 s), pak engine skončí |
| `stmt_cache_max` | nejvyšší počet připravených dotazů (`prepare_cached`), které si spojení drží; výchozí `500`, `0` = bez cache. Generátor klíč nezapisuje — doplň ho ručně, má-li jít přepsat z prostředí |
| `dsn_options` | volitelné doplňkové volby DSN ovladače oddělené středníkem; připojí se za `dbi:mysql:dbname=…;host=…;port=…` (resp. `dbi:Pg:…`), např. `"mysql_ssl=1"`, `"mysql_connect_timeout=5"`, `"sslmode=require"`. Výchozí prázdné = DSN jako ve starších verzích. Přepis přes `PWE_CONF_dbi_db1_dsn_options` funguje jen tehdy, když klíč v konfiguraci existuje (stačí prázdný). Podrobnosti: [09 — Šifrované spojení a volby DSN](09-databaze-a-entity.md#šifrované-spojení-a-volby-dsn-dsn_options) |
| `daomap_file` | pokud soubor existuje, mapa tabulek se čte z něj (rychlejší start, ale po změně schématu ho smaž) |
| `dbversion_file` | soubor migrací; bez něj se migrace nespouští |
| `dbversion_session_lock` | zámek migrace vázaný na databázové spojení (od 2.2.1): výchozí zapnuto i bez klíče, `0` = vypnout (chování starších verzí). Viz [Zámek migrace](#zámek-migrace) |
| `dbversion_legacy_lock_wait` | po kolika sekundách beze změny smí proces převzít zámek po procesu, který zámek spojení nemá (starší verze enginu); výchozí `300`, `0` = nikdy |

Generátor oba klíče `dbversion_*` zapisuje od verze 2.2.1. Do staršího webu je doplň ručně — přepis
přes `PWE_CONF_dbi_db1_dbversion_session_lock` (stejně jako u každého jiného klíče) funguje jen
tehdy, když klíč v konfiguraci existuje.

Více databází = více klíčů (`db1`, `db2`, …). Bez sekce `dbi` (web bez `database.conf`) běží
engine bez databáze; entity a služby závislé na DB se pak nenačtou.

## Migrace schématu: `conf/<driver>.dbversion`

Soubor je Perl hash `{ číslo => "SQL příkaz", … }`. Při startu engine (pro každé `dbid`
s `dbversion_file`):

1. vezme **zámek migrace** (souběžně startující procesy čekají, viz [níže](#zámek-migrace)),
2. založí tabulku `dbversion (dbversion int, lockid int)`, pokud neexistuje,
3. provede **vzestupně** všechny příkazy s číslem **větším** než uložená verze, po každém
   zapíše novou verzi a commitne,
4. při chybě SQL udělá rollback, uvolní zámek a skončí s chybou (proces se nespustí).

Když není co migrovat (uložená verze ≥ nejvyšší číslo v souboru), do tabulky se nic nezapisuje.

```perl
{
    1 => "CREATE TABLE `session` ( ... )",      # DB session (Services::Session) - jediny krok generatoru
    2 => "
        CREATE TABLE `tasks` (
          `id` int(8) unsigned NOT NULL AUTO_INCREMENT,
          `title` varchar(128) NOT NULL,
          `note` text DEFAULT NULL,
          `done` enum ('t', 'f') NOT NULL DEFAULT 'f',
          `updated` timestamp NULL DEFAULT NULL ON UPDATE CURRENT_TIMESTAMP,
          `created` timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP,
          PRIMARY KEY (`id`)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb3 COLLATE=utf8mb3_czech_ci;
    ",
    3 => "ALTER TABLE `tasks` ADD COLUMN `priority` tinyint NOT NULL DEFAULT 0",
};
```

Pravidla:

- Každá změna schématu = **nové číslo**; už aplikované příkazy nikdy neměň (neprovedou se znovu).
- Jeden příkaz na klíč (`command` volá `do()`); více příkazů = více klíčů.
- Udržuj soubor pro každý driver, který web podporuje (syntaxe SQL se liší).
- Sloupce `created TIMESTAMP DEFAULT CURRENT_TIMESTAMP` a `updated TIMESTAMP NULL` entity
  vyplňují automaticky ([09 — Databáze](09-databaze-a-entity.md)).
- Generátor zakládá jediný krok (1 = tabulka `session`), vlastní kroky webu proto začínají číslem 2.
  Web založený s `--examples` má za ním ještě kroky stránek dokumentace (tabulky `doc_peaks`
  a `doc_notes`: MariaDB a MySQL 2–4, PostgreSQL 2–5); vlastní kroky přidávej až za ně
  ([16 — Nástroje](16-nastroje.md#stránky-dokumentace---examples)).
- Tabulku `session` potřebuje služba `Session`; `mailqueue` služba `Email` (SQL je v POD
  `PWE/Entities/MailQueue/MailQueue.pm`). Služba `DBTable` vlastní tabulku nemá: od verze 3.0.0 si
  nic neukládá a tabulka `dbtable` se nezakládá. Web založený starší verzí ji smaže novým krokem
  `DROP TABLE IF EXISTS dbtable;` — až ve chvíli, kdy nad databází neběží žádný proces se starší
  verzí enginu ([17 — Přechod na verzi 3.0.0](17-nasazeni.md#přechod-na-verzi-300)).
- Vývojový stack má databázi pro každý web zvlášť (pojmenované volumes); `make down … ARGS=-v`
  ji smaže a migrace se při dalším startu spustí znovu.
- Každý krok piš tak, aby šel bezpečně dokončit: rozběhnutý krok engine nikdy nepřerušuje (ani při
  `SIGTERM`), a v MySQL/MariaDB není DDL transakční — krok přerušený zabitím procesu může zůstat
  napůl proveden.

### Zámek migrace

Web běží ve více procesech (tři `fcgi` ve vývojovém stacku, repliky a pody v produkci) a všechny
startují nad stejnou databází. Aby migraci provedl jen jeden, chrání ji engine dvěma zámky:

- **Zámek spojení** (od 2.2.1) — zámek databázového serveru vázaný na spojení: MySQL/MariaDB
  `GET_LOCK('pwe.dbversion.<databáze>')`, PostgreSQL poradní zámek úrovně session. Proces ho získá
  jako první, tabulku `dbversion` zakládá a kroky provádí až pod ním. Když proces skončí (i násilně —
  `SIGKILL`, OOM, výměna podu), spojení zanikne a server zámek uvolní sám. Další start se proto
  zotaví bez zásahu: opuštěný `lockid` převezme, migraci dokončí a zapíše to do logu jako `[E]`.
- **Sloupec `dbversion.lockid`** (náhodné číslo procesu, `0` = odemčeno) — původní zámek. Zapisuje se
  dál kvůli procesům, které zámek spojení nemají (starší verze enginu, `dbversion_session_lock => 0`),
  ale jen když je co migrovat. Proces se zámkem spojení zapisuje číslo záporné, proces bez něj kladné.

Co z toho plyne:

- dva současně startující procesy založí tabulku `dbversion` jednou a každý krok proběhne právě
  jednou; ostatní procesy na migraci počkají (bez časového limitu) a pak pokračují;
- proces, který nemá co migrovat, na cizí migraci nečeká — leda že si strukturu tabulek čte
  z databáze (`dao => 1` bez souboru `daomap_file`), pak počká, aby nenačetl rozpracované schéma
  (i na migraci procesu bez zámku spojení, tedy na jeho kladný `lockid`);
- `SIGTERM` během migrace: rozběhnutý krok se dokončí a zapíše, další se nespustí; příští start
  pokračuje následujícím krokem;
- bez zámku spojení (`dbversion_session_lock => 0`) platí chování starších verzí: čeká se na cizí
  `lockid` bez limitu a zámek, který zůstal po pádu procesu, je potřeba uvolnit ručně
  (`UPDATE dbversion SET lockid = 0`). Vypnout ho je nutné za poolerem v režimu transaction pooling
  (PgBouncer) a v clusteru s více zapisovacími uzly (Galera);
- na kladný cizí `lockid` (proces bez zámku spojení) čeká proces se zámkem spojení, dokud migrace
  postupuje, a převezme ho až po `dbversion_legacy_lock_wait` sekundách beze změny — doba proto má být
  delší než nejdelší krok migrace.

Hlášky v logu, postupná výměna starší verze enginu a kontrola zámku v databázi:
[17 — Migrace schématu při startu](17-nasazeni.md#migrace-schématu-při-startu).

## `Dockerfile`, `vars` a vstupní skript

`Dockerfile` (generátor ho vytvoří; všechny weby mají stejnou šablonu, liší se názvem webu a základním
image podle toho, jestli web má databázi). Začíná komentářem s popisem image a příkazy sestavení; za
ním následuje (zde pro web s MariaDB, `<nazev>` = název webu, přesně jako
`webapps/example-db.web/Dockerfile`):

```dockerfile
ARG PWE_IMAGE_REGISTRY=ghcr.io/kukam
ARG PWE_IMAGE_TAG=latest
ARG PWE_PROFILE=mariadb

FROM ${PWE_IMAGE_REGISTRY}/pwe-${PWE_PROFILE}:${PWE_IMAGE_TAG}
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
COPY --link webapps/<nazev> /PWE/webapps/<nazev>

# PWE_CONF_pwe_core=/PWE/PWE nastavuje uz zakladni image. PWE_PROFILE = profil, pro ktery je image sestaveny.
# Za behu ho lze prepsat (-e PWE_PROFILE=...) jen na profil, jehoz ovladac zakladni image obsahuje:
# pwe-mariadb a pwe-mysql umi mariadb i mysql (engine pro oba pouziva DBD::mysql), pwe-postgres jen
# postgres, pwe-base zadnou databazi. Entrypoint pak conf/database.conf presmeruje na novy profil.
# PWE_CONF_pwe_development=0: image je vzdy v provoznim rezimu, at ma conf/web.conf jakoukoli hodnotu
# (vyvojovy rezim dava skupinu admin vsem navstevnikum a vypisuje data sablon - do provozu nepatri).
ENV PWE_CONF_pwe_home=/PWE/webapps/<nazev> \
    PWE_PROFILE=${PWE_PROFILE} \
    PWE_CONF_pwe_development=0

# Popisky image webu. Jinak by se zdedily popisky zakladniho image (nazev, popis, repozitar a licence
# zavislostniho image PWE), ktere o image webu neplati. version, source a licenses jsou proto prazdne - dopln
# verzi, adresu repozitare a licenci webu; base.name = image, ze ktereho je image webu sestaveny (verzi
# enginu v image rika soubor /PWE/PWE/VERSION).
LABEL org.opencontainers.image.title="<nazev>" \
      org.opencontainers.image.description="Web <nazev> nad PWE (Perl Web Engine): engine v /PWE/PWE, web v /PWE/webapps/<nazev>" \
      org.opencontainers.image.version="" \
      org.opencontainers.image.source="" \
      org.opencontainers.image.licenses="" \
      org.opencontainers.image.base.name="${PWE_IMAGE_REGISTRY}/pwe-${PWE_PROFILE}:${PWE_IMAGE_TAG}"

WORKDIR /PWE/webapps/<nazev>

# Pracovni adresare a conf/database.conf (symlink na konfiguraci profilu, pokud ji web ma) vznikaji uz pri
# buildu. Image tak jde spustit i s korenovym souborovym systemem jen pro cteni (docker run --read-only,
# Kubernetes readOnlyRootFilesystem) - engine ale do ramdisk, sessions, uploadfile a log zapisuje, takze
# tyto ctyri adresare pak musi byt zapisovatelne (tmpfs nebo volume pres adresare z image); bez
# zapisovatelneho ramdisk neobslouzi ani jeden request. Entrypoint dela totez pri startu - kvuli prepsani
# PWE_PROFILE a mountum pres adresar webu.
RUN set -eu; \
    mkdir -p ramdisk/templates sessions uploadfile log; \
    if [ -f "conf/${PWE_PROFILE}.conf" ] && { [ -L conf/database.conf ] || [ ! -e conf/database.conf ]; }; then \
        ln -sfn "${PWE_PROFILE}.conf" conf/database.conf; \
    fi

# ENTRYPOINT se dedi ze zakladniho image (/usr/local/bin/entrypoint.sh z pwe-base), web vlastni nema.
CMD ["perl", "/PWE/PWE/pwe.fcgi"]
```

Image webu má tři části: **závislostní image** (jediný `FROM`), **engine** a **web**.

- Závislostní image je `pwe-<profil>` (`mariadb`, `mysql`, `postgres`) u webu s databází a `pwe-base`
  u webu bez databáze — ten má v `Dockerfile` `ARG PWE_PROFILE=static`,
  `FROM ${PWE_IMAGE_REGISTRY}/pwe-base:${PWE_IMAGE_TAG}` a stejný image v popisku `base.name`. Nese Perl
  a knihovny, DB ovladač a vstupní skript; **kód enginu ani žádný web v něm není**.
- Engine se kopíruje z kontextu sestavení — adresář `PWE/` repozitáře enginu bez `PWE/t`, `PWE/docker`
  a `PWE/tools` — do `/PWE/PWE`. Verzi enginu v image tedy určuje pracovní kopie v okamžiku sestavení (soubor
  `/PWE/PWE/VERSION`); `PWE_IMAGE_TAG` (výchozí `latest`, nebo verze jako `2.2.1`) vybírá jen závislostní
  image. Samostatný image s enginem, `COPY --from` ani argument `PWE_ENGINE_TAG` se nepoužívají.
- Web se kopíruje z `webapps/<nazev>` do `/PWE/webapps/<nazev>`.

Proměnnou `PWE_CONF_pwe_core=/PWE/PWE` má už základ `pwe-base`, proto v `Dockerfile` webu není.
`PWE_CONF_pwe_development=0` drží image webu v provozním režimu bez ohledu na `conf/web.conf`
(`make check` upozorní na `Dockerfile` ze starší šablony, který ho nenastavuje).
`PWE_PROFILE` je argument sestavení i proměnná prostředí hotového image (proto jsou `ARG` za
`FROM` deklarované znovu); kontejner ji předávat nemusí, za běhu ji lze přepsat (`-e PWE_PROFILE=…`)
na profil, jehož ovladač základní image obsahuje. `LABEL` dá image webu vlastní popisky (`version`,
`source` a `licenses` doplň podle webu a jeho repozitáře). `RUN` založí pracovní adresáře a symlink
`conf/database.conf` už při sestavení, takže image jde spustit i s kořenovým souborovým systémem jen pro
čtení — `ramdisk`, `sessions`, `uploadfile` a `log` pak ale musí být zapisovatelné (`tmpfs` nebo
svazek).

```bash
# VŽDY z kořene repozitáře enginu; nad nejnovějším závislostním image (výchozí PWE_IMAGE_TAG=latest; z registru nebo z místního Dockeru po make images)
docker build -t muj-web -f webapps/<nazev>/Dockerfile .
# závislosti připnuté na verzi enginu: tag image pwe-<profil> = obsah PWE/VERSION
docker build --build-arg PWE_IMAGE_TAG="$(cat PWE/VERSION)" -t muj-web:1.0 -f webapps/<nazev>/Dockerfile .
```

Staví se z kořene repozitáře, protože `COPY` kopíruje `LICENSE`, `PWE/…` i `webapps/<nazev>`; kořenový
`.dockerignore` přitom vynechá `conf/local.env`, `conf/database.conf`, soukromé klíče (`*.pem`, `*.key`,
`*.p12`, `*.pfx` — kontejner je dostává až za běhu mountem), dočasné adresáře a `.git` webu.
`docker build` bere závislostní image z místního Dockeru, a když tam není, z registru; `make images`
označuje místní image tagy `<verze>` i `latest`, takže fungují oba příkazy. Jen `docker buildx build`
staví vybraným builderem, který místní image vidět nemusí — pak
`--builder <builder s ovladačem docker> --load`. Pro produkci připínej závislosti na verzi (`latest` se
přepisuje s každou publikací) a stav z čistého checkoutu enginu. To, argumenty sestavení, přidání
vlastní knihovny a registr image: [17 — Nasazení](17-nasazeni.md#image-vlastního-webu).

Šablona vyjmenovává všechny položky adresáře `PWE/`. Po aktualizaci enginu, která do `PWE/` přidá soubor
nebo adresář, a u webu založeného starší verzí generátoru je potřeba `Dockerfile` vygenerovat znovu —
`make check WEB=<nazev>` na to upozorní řádkem `WARN Dockerfile je ze stare sablony (…)`:

```bash
PWE/tools/new-webapp.pl <nazev> --db <profil> --dir /tmp/<nazev>-novy   # web bez databáze: bez --db
cp /tmp/<nazev>-novy/Dockerfile webapps/<nazev>/Dockerfile              # vlastní úpravy přenes ručně
```

**Vstupní skript** web nemá. `ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]` dědí image webu ze
závislostního image; jediný zdroj je `PWE/docker/entrypoint.sh` a stejný skript mají všechny image
PWE i služby `fcgi` a `debugger` vývojového stacku (nový skript se do image webu dostane se
sestavením nad novým závislostním image). Spouští se v adresáři webu (`WORKDIR` image, `working_dir`
služby v compose) a před spuštěním příkazu:

1. podle `PWE_PROFILE` (`mariadb`, `mysql`, `postgres`) nasměruje symlink `conf/database.conf` na
   `<profil>.conf`, pokud tento soubor existuje. Existující symlink nahradí (atomicky), běžný soubor
   `conf/database.conf` — vlastní konfiguraci webu — nepřepíše. Bez `PWE_PROFILE` nebo s hodnotou
   `static` se `conf/database.conf` nemění (existující symlink zůstane);
2. založí `ramdisk/templates`, `sessions/`, `uploadfile/` a `log/`;
3. spustí příkaz (`exec "$@"`, výchozí `perl /PWE/PWE/pwe.fcgi`).

Chyby zápisu ignoruje (web namountovaný jen pro čtení start neshodí); mimo adresář webu, tedy bez
`conf/web.conf` v aktuálním adresáři, jen spustí příkaz. Start nikdy nepřeruší, ale když `PWE_PROFILE`
neodpovídá webu nebo image (neznámá hodnota, databázový profil u webu bez `conf/<profil>.conf`,
symlink nejde nastavit, profil `static` se zbylým symlinkem, image nemá ovladač databáze profilu),
vypíše jednořádkové varování `[entrypoint] VAROVANI: …`
([17 — Nasazení](17-nasazeni.md#co-je-v-pwe-base)); stejně tak upozorní, když jako server běží vzorový
web z image `pwe-example-*` (ukázka, ne veřejný provoz). Web vytvořený starší šablonou (vlastní kopie
`entrypoint.sh`, nebo `Dockerfile` se dvěma `FROM` a `PWE_ENGINE_TAG`): případný `entrypoint.sh` smaž
a `Dockerfile` nahraď výstupem generátoru (viz výše).

Soubor `vars` nastaví proměnné pro ruční běh enginu v CGI režimu uvnitř kontejneru
(`. vars; QUERY_STRING='page=default' perl /PWE/PWE/pwe.fcgi`).

Proměnné prostředí, které engine čte mimo `PWE_CONF_*`:

| Proměnná | Význam |
| --- | --- |
| `FCGI_SOCKET_PATH` | kde engine poslouchá: `:7779` = TCP port na všech rozhraních, `127.0.0.1:7779` = jen na daném rozhraní (od 2.2.1), nebo cesta k unix socketu; bez ní engine obslouží jeden request z prostředí a skončí |
| `FCGI_SOCKET_PERM` | práva unix socketu zapsaná osmičkově (`0660`), výchozí `0770` — připojit se smí vlastník a skupina procesu enginu (od 2.2.1; dřív socket vznikal kvůli chybě s právy 1402 a hodnota proměnné se četla desítkově) |
| `FCGI_LISTEN_QUEUE` | délka fronty čekajících spojení (výchozí 100) |
| `FCGI_DAEMONIZE` | odpojit od terminálu |
| `PWE_PROFILE` | jen pro vstupní skript |

Signál `SIGTERM` ukončí engine pořádaně: rozpracovaný request doběhne, pak proces skončí s kódem 0.
Podrobně [17 — Běh procesu enginu](17-nasazeni.md#běh-procesu-enginu). Image běží v UTC; proměnná `TZ`
platí jen při startu enginu, ne během požadavků (FastCGI při každém požadavku nahradí prostředí
parametry od webserveru) — viz [17 — Časové pásmo](17-nasazeni.md#časové-pásmo).

## Co je v gitu

Kořenový `.gitignore` ignoruje `webapps/*` (kromě `README.md`, `.htaccess` a vzorových webů
`example.web` a `example-db.web`) — **vlastní web má svůj git repozitář**, naklonovaný do
`webapps/<nazev>/`. Uvnitř webu patří do gitu vše kromě dočasných
dat (`ramdisk/`, `sessions/`, `uploadfile/`, `log/`, `conf/database.conf`, `conf/*_daomap.dump`)
a lokálních tajných údajů (`conf/local.env`, soukromé klíče). Kořenový `.gitignore` enginu v repozitáři
webu neplatí — generátor proto vytváří **`.gitignore` přímo ve webu**; u webu založeného starší verzí
generátoru ho před prvním `git add` doplň (jinak se do repozitáře dostanou hesla z `conf/local.env`
a soubory session). Dočasné adresáře, `conf/database.conf`,
`conf/local.env` a soukromé klíče pod `conf/` (`*.pem`, `*.key`, `*.p12`, `*.pfx`) vynechává i kořenový
`.dockerignore`, takže se nedostanou ani do image webu
([17 — Nasazení](17-nasazeni.md#image-vlastního-webu)).
Stejný adresář pak funguje dvěma způsoby: ve vývoji ho spouští kořenový `docker-compose.yml`
s enginem z pracovní kopie (adresář `PWE/` repozitáře, v kontejneru `/PWE/PWE`); v produkci má
vlastní `Dockerfile`, který nad závislostní image `ghcr.io/kukam/pwe-<profil>` (web bez databáze
`pwe-base`) zkopíruje engine (tamtéž, `/PWE/PWE`) i web.
