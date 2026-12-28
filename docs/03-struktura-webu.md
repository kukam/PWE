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
přidané v novějších verzích enginu (`http.csrf_check`, `pwe.strict_validation`, `pwe.maintenance`, …):
web založený starším generátorem je v `conf/web.conf` nemá, takže je proměnná prostředí nenastaví,
dokud je do souboru nedoplníš (stačí s výchozí hodnotou enginu z tabulek níže).

| Klíč v `conf/web.conf` | Hodnota z prostředí |
| --- | --- |
| řetězec, číslo | řetězec tak, jak je v proměnné |
| přepínač 0/1 | piš `0` nebo `1` — řetězec `false` je v Perlu pravdivý. Přísně (`1`, `true`, `yes`, `on` = zapnuto, cokoli jiného vypnuto) čte engine `pwe.development`, `pwe.maintenance` a klíče, které kód webu čte přes `$CONF->getBool` |
| pole (`http.languages`, `pwe.maintenance_allow`, `pwe.core_services`) | položky oddělené čárkou, mezery kolem položek se oříznou: `PWE_CONF_http_languages=CZE,EN`; prázdná hodnota = prázdné pole |
| hash (`http.cors`, `http.lang_codes`) | nepřepisuje se; engine to při startu zapíše do logu (`[W] Konfigurace z prostredi: …`) |

**Tajná hodnota ze souboru.** Proměnná s příponou `_FILE` dá klíči obsah souboru (bez jednoho
koncového řádku) — tak předávají hesla Docker secrets a svazky typu `Secret` v Kubernetes:
`PWE_CONF_dbi_db1_password_FILE=/run/secrets/db_password`. Soubor, který nejde přečíst, je prázdná
cesta nebo má víc než 64 kB, ukončí start enginu chybou (heslo se nesmí tiše nahradit hodnotou ze
souboru v gitu). Je-li nastavená proměnná s příponou i bez ní, platí ta bez přípony.

**Povinné klíče.** `pwe.require_conf` vyjmenuje klíče, bez kterých web nesmí nastartovat
(`["web.api_key", "dbi.db1.password", "smtp_default.password"]`): chybí-li některý nebo je prázdný,
engine skončí při startu s `[E] Konfigurace: chybi povinne klice (pwe.require_conf): …` a kontejner
se nespustí — chyba nasazení se ukáže hned, ne až prvním requestem, který hodnotu potřebuje. Jednu
hodnotu si kód webu vyžádá sám: `$CONF->requireValue('web', 'api_key')` vrátí hodnotu, nebo skončí
výjimkou s názvem klíče i proměnné.

### Sekce `pwe` — engine

| Klíč | Výchozí (generátor) | Význam |
| --- | --- | --- |
| `home` | doplní engine | kořen webu (z `PWE_CONF_pwe_home`); nenastavovat |
| `core` | doplní engine | kořen enginu = adresář `PWE/` (z `PWE_CONF_pwe_core`, jinak adresář skriptu `pwe.fcgi`; v kontejnerech `/PWE/PWE`); nenastavovat |
| `cgi_script_name` | doplní engine | název skriptu (`pwe.fcgi`); v šablonách `script_name` |
| `default_page`, `default_func` | `default`, `default` | stránka a akce bez parametrů `page`/`func` |
| `pages_dir`, `sites_dir`, `services_dir`, `entities_dir` | `Pages/`, `Sites/`, `Services/`, `Entities/` | adresáře modulů (relativně k oběma kořenům) |
| `require_core` | `">=<aktuální verze>"` | požadovaná verze enginu z `PWE/VERSION` (`>=1.2`, `=2.1` = řada 2.1.x, `>2.0`); při nesplnění engine nenastartuje |
| `core_pages` | `["css","errorPage","systemPage"]` | stránky enginu, které web používá; `errorPage` a `systemPage` potřebuje každý web (chybové stavy, statické soubory). S `--accounts` navíc `account`. Ukázkové stránky enginu `ajaxExamples`, `formExamples` a `responsive` sem přidej jen při vývoji ([15](15-vestavene-moduly.md#stránky-pwepages)) |
| `core_sites` | `[]` | vzhledy enginu (web má vlastní `Sites/Default`); výchozí bez klíče `["Default"]` |
| `core_services` | `["DBTable","Session","Throttle"]` s DB, `["Throttle"]` bez DB | služby enginu (`Session`, `DBTable`, `Email`, `Throttle`, `Cache`, `Http`, `Images`, `Sitemap`, `Accounts`); generátor s `--accounts` přidává `Email` a `Accounts` |
| `core_entities` | `["Session"]` s DB | entity enginu (`Session`, `MailQueue`, `Account`; generátor s `--accounts` přidává `MailQueue` a `Account`). Služba `DBTable` entitu od verze 3.0.0 nemá; starší `web.conf`, který `DBTable` v seznamu ještě uvádí, engine načte dál (seznam jen povoluje, co se smí načíst) — položku přesto odstraň |
| `enable_opt` | `1` | ukládat data uživatele mezi requesty (opts). Web bez tohoto klíče opts nenačítá ani neukládá. Parametr requestu `opt`, kterým šlo do verze 2.x ukládání pro jeden request vypnout, engine už nečte |
| `save_opt_to` | `db` s DB, `file` bez DB | `file` = soubor v `opts_dir` (`Libs::User`), `db` = ukládá aplikace přes `Services::Session` |
| `opts_dir` | `sessions/` | adresář opts souborů (`<3 znaky sid>/<sid>.bin`) při `save_opt_to = file` |
| `expire_opts_time` | `48` | po kolika hodinách od poslední změny soubor opts expiruje (engine ho nenačte a smaže); bez klíče nebo `0` = bez expirace |
| `upload_dir` | `uploadfile/` | cílový adresář `$USER->saveUploadFile` |
| `sendfile_roots` | — (platí `upload_dir`) | adresáře, ze kterých smí `$WEB->sendFile` posílat soubory: pole, nebo řetězec oddělený čárkou; cesty od kořene webu nebo absolutní. Soubor odjinud (i přes symbolický odkaz) = 404 a `[E]` v logu; `[]` = nic |
| `accel_prefix` | — | cesta vnitřní `location` nginx (např. `"/chranene/"`): `$WEB->sendFile` pak pošle jen hlavičku `X-Accel-Redirect` a soubor vydá webserver ([17](17-nasazeni.md#soubory-přes-x-accel-redirect)) |
| `cgi_maxfilesize` | `1048576` (1 MB) | největší tělo requestu v bajtech — platí pro **každou** stránku ještě před kontrolou práv (větší request → `errorPage/cgi_error`, 413). Nastav nejmenší hodnotu, kterou web potřebuje, a stejný limit ve webserveru (`client_max_body_size`) |
| `json_max` | `65536` | největší tělo JSON v bajtech, které přijme `$USER->getJsonBody()` a akce s atributem `json` (větší = 413); nikdy víc než `cgi_maxfilesize` |
| `cgi_disableupload` | `1` | `1` = nahrávání souborů vypnuté. Zapni (`0`), jen když web upload má |
| `cgi_tmpdirectory` | `ramdisk/` | adresář dočasných souborů webu, relativně k `pwe.home`. Dočasné soubory nahrávaných souborů (upload) jdou do jeho podadresáře `cgitemp/` (např. `<web>/ramdisk/cgitemp/`), který engine založí při prvním uploadu s právy 0700; soubory mají práva 0600 a s koncem requestu zanikají. Bez klíče (výchozí hodnota enginu) nebo s prázdnou hodnotou rozhoduje systém (`TMPDIR`, jinak `/tmp`). Adresář nesmí ležet v cestě, kterou web servíruje (`assets_dir`, `assets_browse_dir`, `upload_dir`), ani obsahovat `..` — takovou hodnotu engine odmítne (`[E]` v logu při startu) a dočasné soubory nechá na systému; stejně když adresář nejde založit. Je to i záložní dočasný adresář služby `Email` (rozbalování příloh), když nejde psát do systémového |
| `cgi_maxopentries` | `1000` | **nemá účinek** (býval to počet pokusů o založení dočasného souboru ve starém CGI.pm); klíč zůstává jen kvůli starším konfiguracím |
| `assets_dir` | `"assets/, static/"` | adresáře, ze kterých smí engine servírovat soubory (`assets/` = engine, `static/` = web); čárkami oddělený řetězec. Adresář s nahranými soubory sem přidej, jen když u uploadu kontroluješ typ souboru. V compose statiku i `uploadfile/` servíruje nginx přímo a tento klíč nečte |
| `assets_file` | `"/favicon.ico, robots.txt"` | konkrétní soubory servírované z kořene |
| `assets_browse_dir` | `""` | adresáře, jejichž obsah smí **kdokoli** vypsat (`systemPage/folder`); prázdné = žádný |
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
| `session_strict` | `0` | `1` | `1` = id session z cookie engine přijme jen tehdy, když k němu má uložený stav (soubor opts při `save_opt_to = file`, řádek tabulky `session` u `Services::Session`); id, které nikdy nevydal, nahradí novým. Web bez databáze kvůli tomu zakládá soubor opts už při odeslání cookie novému návštěvníkovi — nech zapnuté `expire_opts_time`. Bez úložiště stavu (`enable_opt => 0`) nemá účinek ([11](11-uzivatele-a-prava.md#session-cookie)) |
| `upload_deny_ext` | `[]` | `["html","htm","xhtml","svg","xml","js","mjs"]` | další přípony, které `saveUploadFile` neuloží, dokud je volající výslovně nepovolí volbou `ext` (pole, nebo řetězec oddělený čárkou či mezerou). Spustitelné přípony (`php`, `pl`, `cgi`, `py`, `sh`, `tmpl`, `htaccess`, …) odmítá engine vždy |
| `assets_untrusted_dir` | hodnota `upload_dir` | — | adresáře s obsahem od uživatelů (čárkami oddělený řetězec): soubory aktivních typů (HTML, SVG, XML, JavaScript) z nich `systemPage` posílá jen jako přílohu |

**Údržba, limit doby akce a povinné klíče** (sloupce jako výše):

| Klíč | Engine | Generátor | Význam |
| --- | --- | --- | --- |
| `maintenance` | `0` | `0` | `1` = web je v údržbě: každá stránka odpoví 503 s `Retry-After` a šablonou `templates/Maintenance.html`, bez session, služeb a databáze; statické soubory a `/healthz` fungují dál. Čte se při startu (`PWE_CONF_pwe_maintenance=1`) — bez restartu se údržba zapíná souborem příznaku ([17](17-nasazeni.md#údržba-webu)) |
| `maintenance_file` | `ramdisk/maintenance` | `ramdisk/maintenance` | soubor příznaku údržby (od adresáře webu, nebo absolutní cesta): existuje = údržba; engine se na něj ptá při každém requestu. Obsah je volitelně počet sekund pro `Retry-After`. `""` = soubor se nesleduje |
| `maintenance_retry` | `300` | `300` | sekundy v hlavičce `Retry-After` odpovědi 503 |
| `maintenance_allow` | `[]` | `[]` | adresy a sítě (IPv4 i IPv6, `"10.0.0.0/8"`, `"2001:db8::/32"`), které web během údržby vidí normálně — rozhoduje `REMOTE_ADDR` requestu (za proxy adresa, kterou enginu předá webserver; request z příkazové řádky má `127.0.0.1`) |
| `request_timeout` | `0` | `60` | nejdelší doba běhu akce stránky v sekundách, `0` = bez limitu; po ní engine akci ukončí a odpoví 503. Jednu akci mění atribut stránky `timeout`, akce `cli` limit z konfigurace nemají ([04](04-stranky.md#timeout--nejdelší-doba-akce)) |
| `require_conf` | `[]` | `[]` | klíče `sekce.klic` (databáze `dbi.<dbid>.<klic>`), které musí mít neprázdnou hodnotu, jinak engine nenastartuje — viz [výše](#confwebconf) |

**Klíče přidané ve verzi 3.1.0** (hesla; sloupce jako výše):

| Klíč | Engine | Generátor | Význam |
| --- | --- | --- | --- |
| `password_cost` | `12` | `12` | cena hashe bcrypt pro `$USER->hashPassword` (4 až 31; každý krok zdvojnásobí dobu výpočtu). Hash s jinou cenou hlásí `passwordNeedsRehash` ([11](11-uzivatele-a-prava.md#hesla)) |
| `password_min` | `10` | `10` | nejmenší počet znaků nového hesla pro validátor `is_password` bez druhého argumentu |

### Sekce `throttle` — limit počtu pokusů

Čte ji služba `Throttle` ([08 — Služby](08-sluzby.md#throttle--limit-počtu-pokusů)); bez služby
v `pwe.core_services` nemá sekce žádný účinek.

| Klíč | Engine | Generátor | Význam |
| --- | --- | --- | --- |
| `storage` | `file` | `db` u webu s databází, jinak `file` | `file` = soubory v `dir` (počítadlo jednoho kontejneru), `db` = tabulka `throttle` (společná všem kontejnerům webu) |
| `dir` | `ramdisk/throttle/` | `ramdisk/throttle/` | adresář souborů počítadla; relativní cesta je od kořene webu |
| `max_keys` | `100000` | `100000` | `file`: nejvyšší počet současně sledovaných klíčů |
| `dbid` | `db1` | `db1` | `db`: databáze s tabulkou `throttle` |
| `cleanup_every` | `100` | `100` | `db`: úklid vypršelých řádků při každém N-tém započítaném pokusu procesu (`0` = nikdy) |
| `fail_open` | `1` | `1` | výpadek úložiště: `1` = pokus projde, `0` = pokus se odmítne (atribut stránky odpoví 503) |

### Sekce `email` — fronta e-mailů

Čte ji služba `Email` ([08 — Služby](08-sluzby.md#email--fronta-e-mailů)); bez služby
v `pwe.core_services` nemá sekce žádný účinek.

| Klíč | Engine | Generátor | Význam |
| --- | --- | --- | --- |
| `storage` | `db` u webu s databází `db1`, jinak `file` | `db` u webu s databází, jinak `file` | `db` = tabulka `mailqueue` (společná všem kontejnerům webu), `file` = soubory v `dir` |
| `dir` | `sessions/mailqueue/` | `sessions/mailqueue/` | `file`: adresář fronty; relativní cesta je od kořene webu. Nesmí ležet v `assets_dir`, `assets_browse_dir` ani `upload_dir` |
| `max_bytes` | `10485760` | `10485760` | `file`: největší zpráva včetně příloh |
| `max_files` | `10000` | `10000` | `file`: nejvyšší počet čekajících zpráv |
| `claim_timeout` | `900` | `900` | `file`: po kolika sekundách se nedokončená zpráva vrátí do fronty |
| `failed_days` | `30` | `30` | `file`: kolik dní zůstávají vyřazené zprávy v `<dir>/failed/` (`0` = nemazat) |
| `soft_bounce` | `0` | `0` | `0` = zprávu, kterou každý nastavený server odmítl natrvalo (odpověď 5xx), fronta hned vyřadí; `1` = zkouší ji dál jako při dočasné chybě — pro ladění nastavení SMTP serveru ([08](08-sluzby.md#email--fronta-e-mailů)) |
| `from` | — | `""` | odesílatel pro `sendTemplate`; prázdná hodnota = `web.email_from`, `web.company_email`, `web.email_admin` |
| `replyto` | — | `""` | adresa pro odpověď pro `sendTemplate` |

### Sekce `accounts` — účty uživatelů

Čte ji služba `Accounts` ([11 — Účty](11-uzivatele-a-prava.md#účty)); bez služby v `pwe.core_services`
nemá sekce žádný účinek. Generátor ji zapisuje jen s volbou `--accounts`, s hodnotami shodnými
s výchozími hodnotami enginu.

| Klíč | Výchozí | Význam |
| --- | --- | --- |
| `registration` | `0` | `1` = návštěvník si smí založit účet sám; `0` = účty zakládá jen kód webu |
| `verify_email` | `1` | `1` = účet z registrace se přihlásí až po potvrzení e-mailu |
| `reset_minutes` | `60` | platnost odkazu na nové heslo v minutách |
| `verify_hours` | `48` | platnost odkazu na potvrzení e-mailu a pozvánky v hodinách |
| `login_limit`, `login_window` | `5`, `900` | neúspěšná přihlášení na dvojici e-mail + adresa klienta za okno v sekundách |
| `login_ip_limit`, `login_ip_window` | `20`, `900` | neúspěšná přihlášení z jedné adresy klienta přes všechny účty |
| `reset_limit`, `reset_window` | `3`, `3600` | žádosti o odkaz na nové heslo pro jednu adresu (okno nejvýš `reset_minutes`) |
| `register_limit`, `register_window` | `5`, `3600` | registrace z jedné adresy klienta |
| `group` | `"user"` | skupina každého přihlášeného účtu (`""` = žádná) |
| `page` | `"account"` | stránka, na kterou vedou odkazy v e-mailech |
| `home` | `"default"` | stránka, na kterou stránka `account` přesměruje po přihlášení |
| `email_from` | `""` | odesílatel e-mailů účtů; prázdná hodnota = `email.from`, `web.email_from`, `web.company_email`, `web.email_admin` |

### Sekce `cache` — cache dat

Čte ji služba `Cache` ([08 — Služby](08-sluzby.md#cache--sdílená-cache-dat)); bez služby
v `pwe.core_services` nemá sekce žádný účinek.

| Klíč | Engine | Generátor | Význam |
| --- | --- | --- | --- |
| `storage` | `file` | `file` | `file` = soubory v `dir` a paměť procesu (cache jednoho kontejneru), `memory` = jen paměť procesu |
| `dir` | `ramdisk/cache/` | `ramdisk/cache/` | adresář souborů cache; relativní cesta je od kořene webu |
| `ttl` | `300` | `300` | výchozí platnost položky v sekundách (nejvýš 30 dní) |
| `max_bytes` | `1048576` | `1048576` | největší serializovaná hodnota |
| `max_items` | `1000` | `1000` | nejvyšší počet položek v paměti jednoho procesu |
| `max_files` | `10000` | `10000` | `file`: nejvyšší počet souborů |
| `cleanup_every` | `200` | `200` | úklid vypršelých položek při každém N-tém uložení procesu (`0` = nikdy) |

### Sekce `http_client` — klient HTTP

Čte ji služba `Http` ([08 — Služby](08-sluzby.md#http--klient-http)); bez služby v `pwe.core_services`
nemá sekce žádný účinek. Sloupce jako výše.

| Klíč | Engine | Generátor | Význam |
| --- | --- | --- | --- |
| `timeout` | `10` | `10` | nejdelší doba celého volání v sekundách včetně přesměrování (0.001 až 3600) |
| `max_size` | `5242880` | `5242880` | největší tělo odpovědi v bajtech; větší odpověď končí chybou `too_large` |
| `max_redirect` | `5` | `5` | nejvyšší počet přesměrování jednoho volání (`0` = nesledovat, nejvýš 20) |
| `agent` | `"PWE"` | `"PWE"` | hlavička `User-Agent` |
| `public_only` | `0` | `0` | `1` = všechna volání jen na veřejné adresy (ochrana proti SSRF); jedno volání to mění volbou `public_only` |
| `verify_ssl` | `1` | `1` | `1` = ověřovat certifikát serveru; vypíná jen `0`, `false`, `off`, `no` (jen pro testovací server) |
| `ssl_ca_file` | `""` | `""` | soubor s vlastní certifikační autoritou serveru (`""` = systémové autority); relativní cesta je od kořene webu |

### Sekce `images` — miniatury obrázků

Čte ji služba `Images` ([08 — Služby](08-sluzby.md#images--miniatury-obrázků)); bez služby
v `pwe.core_services` nemá sekce žádný účinek. Sloupce jako výše.

| Klíč | Engine | Generátor | Význam |
| --- | --- | --- | --- |
| `dir` | `uploadfile/thumbs/` | `uploadfile/thumbs/` | adresář miniatur od kořene webu (znaky `A-Z a-z 0-9 . _ - /`, bez `..`); musí ho vydávat webserver — cestu začínající tečkou dodané konfigurace nginx a `.htaccess` odmítají |
| `roots` | `[]` | `[]` | další adresáře, ze kterých smí být zdroj obrázku (mimo adresář webu): pole, nebo řetězec oddělený čárkami |
| `max_bytes` | `20971520` | `20971520` | největší zdrojový soubor v bajtech |
| `max_pixels` | `40000000` | `40000000` | největší zdroj v pixelech (šířka × výška), ověřuje se z hlavičky souboru před dekódováním |
| `max_size` | `4000` | `4000` | největší šířka a výška miniatury v pixelech |
| `quality` | `85` | `85` | výchozí kvalita `jpeg` a `webp` (1 až 100) |
| `cleanup_days` | `30` | `30` | `cleanup()` maže miniatury nepoužité déle než tolik dní |

### Sekce `consent` — souhlas s cookies

Čte ji engine (`$WEB->consent`, šablona `templates/cookie_consent.html`, `pweConsent` v `pwe.js` —
[06](06-sablony-a-i18n.md#souhlas-s-cookies-templatescookie_consenthtml)). Bez sekce, nebo s prázdným
seznamem kategorií, se web na souhlas neptá a `$WEB->hasConsent(…)` vrací 0.

| Klíč | Engine | Generátor | Význam |
| --- | --- | --- | --- |
| `categories` | `[]` | `[]` | kategorie cookies, ke kterým web potřebuje souhlas (`["analytics", "marketing"]`). Název: malé písmeno a nejvýš 31 dalších znaků `a-z 0-9 _`; nezbytné cookies (session) souhlas nepotřebují a kategorií nejsou |
| `cookie` | `pwe_consent` | `pwe_consent` | název cookie s volbou návštěvníka |
| `days` | `180` | `180` | platnost volby ve dnech (1 až 9999) |
| `version` | `1` | `1` | verze souhlasu; po zvýšení se web zeptá každého návštěvníka znovu (nová kategorie, změna zpracovatele) |

### Sekce `sitemap` — `sitemap.xml` a `robots.txt`

Čte ji služba enginu `Sitemap` a stránka `sitemap` ([08](08-sluzby.md#sitemap--sitemapxml-a-robotstxt)).

| Klíč | Engine | Význam |
| --- | --- | --- |
| `pages` | `[]` | stránky bez parametrů, které patří do `sitemap.xml`: název stránky, nebo hash `{ page => "cenik", func => "default", priority => 0.8, changefreq => "monthly" }`. Adresy z dat (články, produkty) dodávají služby webu jako zdroje |
| `max_urls` | `50000` | nejvyšší počet adres v souboru (1 až 50000 — limit protokolu); co je navíc, se vynechá se záznamem `[W]` |
| `cache` | `3600` | kolik sekund smí prohlížeč a proxy držet `sitemap.xml` a `robots.txt`; `0` = neukládat |
| `disallow` | `[]` | cesty od kořene serveru, které `robots.txt` zakazuje všem robotům (`["/pwe.fcgi?page=kosik", "/admin"]`); bez nich je povoleno vše |
| `disallow_all` | `0` | `1` = `robots.txt` zakáže celý web a adresu sitemap neuvede (zkušební prostředí: `PWE_CONF_sitemap_disallow_all=1`) |

### Sekce `http` — HTTP a texty webu

| Klíč | Engine | Generátor | Význam |
| --- | --- | --- | --- |
| `languages` | `["CZE"]` | podle `--lang` | pole jazyků, první je výchozí (`rb.tmpl`), další mají `rb_<LANG>.tmpl`; validátor `is_language` |
| `lang_codes` | vestavěná tabulka | — | převod jazyka na kód pro `<html lang>` (proměnná `lang_code`), např. `{ CZE => 'cs', EN => 'en-GB' }`; doplňuje a přepisuje vestavěnou tabulku. Kód určuje i zvyklosti formátování a pravidlo množného čísla |
| `detect_language` | `0` | `1` | `1` = návštěvník bez zvoleného jazyka dostane jazyk podle hlavičky `Accept-Language` ([06](06-sablony-a-i18n.md#jazyk-podle-prohlížeče)) |
| `currency` | — | — | výchozí měna filtru `money` a `$WEB->formatMoney` (`"CZK"`) |
| `locale` | vestavěné `cs`, `sk`, `en`, `de` | — | zvyklosti formátování podle jazyka: `{ CZE => { decimal, thousands, date, datetime, time, months, months_short, currency => { KÓD => "%s Kč" } } }` ([06](06-sablony-a-i18n.md#čísla-měna-a-datum-podle-jazyka)) |
| `cookie_name` | — | podle názvu webu | název session cookie — **unikátní pro každý web** |
| `http_host_path` | — | `/` | `path` cookie a kořen webu pro `$WEB->absUrl`, pro náhradní cíl `$WEB->redirect`, pro hezké adresy (`routes`) a proměnnou šablon `web_root` |
| `cookie_expire_guest`, `cookie_expire_day` | 100 dní | `3`, — | expirace cookie ve dnech (`cookie_expire_day` má přednost); `cookie_expire_guest` používá i DB session (`Services::Session`) |
| `cookie_expire_user` | — | `30` | rezervováno pro vlastní kód |
| `cookie_httponly` | `1` | `1` | atribut `HttpOnly` session cookie (JavaScript ji nepřečte) |
| `cookie_samesite` | `Lax` | `Lax` | atribut `SameSite`: `Lax`, `Strict`, `None` (vynutí `Secure`); `""` = bez atributu |
| `cookie_secure` | `auto` | `auto` | atribut `Secure`: `auto` = při HTTPS (webserver předal `HTTPS=on`), `1` = vždy, `0` = nikdy |
| `cookie_domain` | žádná | `""` | bez hodnoty platí cookie jen pro přesný host; `host` = doména z hlavičky `Host` (chování do 2.x), nebo pevná doména (`example.cz`) i pro subdomény |
| `cookie_legacy_cleanup` | `1` | — | při přechodu z 2.x jednou smaže starou cookie s doménou (když klient posílá dvě cookie stejného jména nebo dostává nové sid); `0` = vypnuto |
| `csrf_check` | `0` | `1` | `1` = request jinou metodou než GET/HEAD/OPTIONS musí nést token session (pole `csrf_token` nebo hlavička `X-CSRF-Token`), jinak 403 ([04](04-stranky.md#csrf--kontrola-tokenu-proti-csrf)) |
| `allowed_methods` | `GET HEAD POST PUT PATCH DELETE OPTIONS` | `["GET","HEAD","POST","OPTIONS"]` | metody HTTP, které web přijímá (pole, nebo řetězec oddělený čárkou či mezerou); jiná = 405. Pro REST API přidej `PUT`, `PATCH`, `DELETE` |
| `cors` | žádné | — | výchozí nastavení atributu stránky `cors`: `{ origins => ["https://app.example.cz"], credentials => 0, headers => "Content-Type, X-CSRF-Token", max_age => 600 }`. Bez klíče `origins` nepovolí akce s `cors => 1` žádný cizí původ ([04](04-stranky.md#cors--odpověď-pro-skript-z-jiné-adresy)) |
| `routes` | `[]` | `[]` | hezké adresy: pole záznamů `{ path => "/clanek/:slug", page => "clanek", func => "detail" }` — cesta určí stránku, akci a parametry a `$WEB->url` takové adresy sestavuje ([04](04-stranky.md#hezké-adresy-httproutes)). Je to pole hashů, z prostředí se nepřepisuje |
| `routes_redirect` | `0` | `0` | `1` = request `GET`/`HEAD` na adresu `?page=…&func=…`, kterou pokrývá některá cesta z `routes`, dostane trvalé přesměrování (301) na hezkou adresu |
| `request_id_header` | `0` | `1` | `1` = každá odpověď nese hlavičku `X-Request-Id` s id requestu z logu — návštěvník ho může nahlásit a záznamy se podle něj dohledají ([16](16-nastroje.md#log)) |
| `security_headers` | tři hlavičky (viz generátor) | `X-Content-Type-Options: nosniff`, `X-Frame-Options: SAMEORIGIN`, `Referrer-Policy: strict-origin-when-cross-origin` | hlavičky každé odpovědi z `printHttpHeader` (hash název → hodnota). Vlastní hash výchozí sadu **nahrazuje celou**, `{}` = žádné. Je to hash, z prostředí přepsat nejde |
| `hsts` | `""` | `"max-age=31536000"` | hodnota hlavičky `Strict-Transport-Security`; posílá se **jen v odpovědi přes HTTPS** (webserver předal `HTTPS=on`). `""` = neposílat ([11](11-uzivatele-a-prava.md#content-security-policy-a-hsts)) |
| `csp` | `""` | `default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; font-src 'self'; object-src 'none'; base-uri 'self'; form-action 'self'; frame-ancestors 'self'` | hodnota hlavičky `Content-Security-Policy` každé odpovědi z `printHttpHeader`; `""` = neposílat. Politika generátoru povoluje jen zdroje z vlastního webu — skript, styl, písmo, obrázek nebo rámec z jiné adresy (CDN, mapy, platební brána) do ní doplň — a **nedovoluje skript ani styl napsaný přímo ve stránce** (`<script>` bez `src`, `onclick`, `style="…"`): chování se zapíná atributy `data-pwe-*` ([11](11-uzivatele-a-prava.md#stránka-bez-vloženého-skriptu-a-stylu)) |
| `csp_report_only` | `0` | `0` | `1` = politika z `csp` se posílá jako `Content-Security-Policy-Report-Only`: prohlížeč porušení jen hlásí do konzole a nic neblokuje (zavádění politiky na existujícím webu) |
| `ajax_content_type` | `text/xml; charset=UTF-8` | — | `Content-Type` odpovědi `printHttpHeader('type' => 'ajax')`; `application/json; charset=UTF-8` jen s aktuálním `pwe.js` |
| `name`, `title`, `keywords`, `description` | — | z `--title` | v šablonách `name_page`, `conf_title`, `conf_keywords`, `conf_description` |
| `base_url` | — | název webu | adresa webu pro odkazy mimo HTTP request (cron, e-maily) a povolený cíl `$WEB->redirect`. **V provozu ji piš se schématem** (`https://www.example.cz`): jen taková je pro absolutní odkazy (`$WEB->absUrl`, kanonická adresa, `sitemap.xml`) závazná i během requestu; s holým hostem se schéma a host berou z hlavičky `Host`. Název webu z generátoru je zástupná hodnota; ve vývoji ji přepiš v `conf/local.env` (`PWE_CONF_http_base_url=http://127.0.0.1:7778`) |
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
| *cokoli dalšího* | sekce je určena pro klíče aplikace (tutoriál zde má `admin_login`, `admin_password_hash`); čtou se `$CONF->getValue("web", "klic", $default)` a přepisují `PWE_CONF_web_<klic>` |

### Sekce `css`

| Klíč | Význam |
| --- | --- |
| `src_css` | `static` = stránka `css` vrací soubor `static_css`; `scss` = přeloží `scss_src` příkazem `scss_bin` (výsledek uloží do `scss_out`) |
| `static_css` | `/static/css/site.css` |
| `scss_src`, `scss_out`, `scss_bin` | zdroj SCSS, výstup, příkaz (`/usr/bin/sass -C --scss --style=compressed`). Překládá se jen tehdy, když výstup chybí nebo je některý soubor `*.scss` v adresáři zdroje novější; zdroj se čte jako UTF-8 (překladač dostává `LC_ALL=C.UTF-8`, když proces enginu locale nemá nebo má `C`/`POSIX`) |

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
| `format` | tvar záznamu: `text` (výchozí) = řádek `[čas] ip [pid:id] [E] …`, `json` = objekt JSON na řádek pro sběr logů ([16](16-nastroje.md#log-ve-formátu-json)) |
| `audit` | `1` (výchozí) = `$LOG->audit(…)` zapisuje auditní záznamy `[A]` při každé úrovni logu kromě 0; `0` je vypíná |

Klíče `error_report_env_allow`, `mask_params`, `max_line_length`, `sql_values` a `validation_level` jsou nové ve verzi
3.0.0; generátor je zapisuje s výchozími hodnotami enginu. Klíče `format` a `audit` jsou nové ve verzi 3.2.0. Tvar řádku logu a id requestu:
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
    1 => "CREATE TABLE `session` ( ... )",      # DB session (Services::Session)
    2 => "CREATE TABLE `throttle` ( ... )",     # pocitadlo pokusu (Services::Throttle); kroky 1 a 2 zaklada generator
    3 => "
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
    4 => "ALTER TABLE `tasks` ADD COLUMN `priority` tinyint NOT NULL DEFAULT 0",
};
```

Pravidla:

- Každá změna schématu = **nové číslo**; už aplikované příkazy nikdy neměň (neprovedou se znovu).
- Jeden příkaz na klíč (`command` volá `do()`); více příkazů = více klíčů.
- Udržuj soubor pro každý driver, který web podporuje (syntaxe SQL se liší).
- Sloupce `created TIMESTAMP DEFAULT CURRENT_TIMESTAMP` a `updated TIMESTAMP NULL` entity
  vyplňují automaticky ([09 — Databáze](09-databaze-a-entity.md)).
- Generátor zakládá krok 1 (tabulka `session`) a tabulku počítadla pokusů `throttle` (MariaDB a MySQL
  krok 2, PostgreSQL kroky 2 a 3), vlastní kroky webu proto začínají číslem 3, u PostgreSQL číslem 4.
  Web založený s `--accounts` má za nimi kroky účtů (tabulky `mailqueue` a `account`, sloupec
  `session.uid`: MariaDB a MySQL 3–5, PostgreSQL 4–8) a vlastní kroky začínají číslem 6, u PostgreSQL
  číslem 9 ([16 — Nástroje](16-nastroje.md#účty-uživatelů---accounts)).
  První volné číslo uvádí komentář na začátku vygenerovaného souboru. Přidání vlastních kroků ukazuje
  [Ukázky 11 — Web s databází](ukazky/11-web-s-databazi.md#migrace-schématu).
- Tabulku `session` potřebuje služba `Session`; `mailqueue` služba `Email` s frontou v databázi
  (`email.storage => "db"`; SQL je v POD `PWE/Entities/MailQueue/MailQueue.pm`). Služba `DBTable` vlastní tabulku nemá: od verze 3.0.0 si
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
ním následuje (zde pro web s MariaDB, `<nazev>` = název webu):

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
  `/PWE/PWE/VERSION`); `PWE_IMAGE_TAG` (výchozí `latest`, nebo verze jako `3.2.0`) vybírá jen závislostní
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
([17 — Nasazení](17-nasazeni.md#co-je-v-pwe-base)). Web vytvořený starší šablonou (vlastní kopie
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

Kořenový `.gitignore` ignoruje `webapps/*` (kromě `README.md` a `.htaccess`) — **každý web má svůj git
repozitář**, naklonovaný do `webapps/<nazev>/`. Uvnitř webu patří do gitu vše kromě dočasných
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
