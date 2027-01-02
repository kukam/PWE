# Změny enginu PWE

Verze je v `VERSION`; weby ji vyžadují přes `pwe.require_core` v `conf/web.conf`.
Semver: oprava = patch, nová metoda/služba = minor, změna kontraktu stránky/Site nebo
sdílených šablon = major.

Záznamy starších verzí popisují tehdejší uspořádání: do verze 3.2.0 ležel engine v podadresáři `PWE/`
repozitáře (ve verzích 1.0.0–2.1.0 `core/`), vedle něj byl vývojový stack, `Makefile`, nástroje `tools/` a weby
v `webapps/`.

## 4.1.0 — 2027-01-01

Přihlášení účtem, který návštěvník už má jinde. **Minor**: web, který nové moduly nezapne, se nemění.

**Přihlášení přes jinou službu** ([11](docs/11-uzivatele-a-prava.md#přihlášení-přes-jinou-službu)):

- Nová služba, stránka a entita `Identity` (`identity`): Google, Seznam, Facebook, Microsoft, mojeID a LinkedIn přes
  OAuth 2.0 / OpenID Connect. Účet se hledá podle neměnného id uživatele u služby; s účtem stejného e-mailu se propojí,
  jen když je e-mail ověřený službou nebo kódem ze zprávy. Účet se skupinou se sám nepropojí.
- `$IDENTITY->addProvider(…)` přidá další službu, například firemní server OpenID Connect.
- Stránka `account` ukáže u přihlášení a registrace tlačítka služeb a přihlášenému seznam propojení. Účtu bez hesla
  nabídne místo změny hesla jeho nastavení (nový text `rb.account.link_password_new`).
- Tabulka `account_identity` a sloupec `session.login_flow`; kroky migrace, konfigurace i cesty jsou ve čtvrté variantě
  [kostry webu](docs/23-kostra-webu.md#4-web-s-přihlášením-přes-jinou-službu).

**Služba `Accounts`:**

- `signIn($uid)` přihlásí bez hesla účet, který kód webu ověřil jinak, a `claimEmail(email => …, name => …)` najde nebo
  založí účet návštěvníka s ověřeným e-mailem. Nepotvrzený účet při tom přijde o heslo, propojené služby i přihlášené
  session. `fillName($uid, $jmeno)` doplní jméno účtu, který žádné nemá.

**Opravy:**

- Ovladač PostgreSQL označil každý sloupec složeného omezení `UNIQUE (a, b)` jako unikátní sám o sobě a DAO pak odmítlo
  i platný řádek („invalid unique data“). Jako unikátní se označí jen sloupec s vlastním omezením `UNIQUE`.

## 4.0.0 — 2026-12-30

Engine je samostatná knihovna, kterou si web připojí jako git submodul. **Major** kvůli uspořádání repozitáře
a vydávání image; API stránek, služeb, vzhledů a entit se nemění. Postup pro existující web:
[17 — Přechod webu na verzi 4.0.0](docs/17-nasazeni.md#přechod-webu-na-verzi-400).

**Uspořádání repozitáře:**

- Engine leží přímo v kořeni repozitáře (`pwe.fcgi`, `Libs/`, …), podadresář `PWE/` a `webapps/` zanikly. Web má
  vlastní repozitář a engine v něm je submodul `PWE/`.
- Repozitář obsahuje jen engine, dokumentaci, testy a definici závislostních image. Odstraněno: `Makefile`,
  `docker-compose.yml`, `docker-compose/`, `kubernetes/`, `tools/` (generátory webu a modulů, kontrola webu,
  spouštění stacku, nasazení do Kubernetes).
- V kontejnerech je engine dál v `/PWE`, web je ve `/web`.

**Dokumentace místo nástrojů:**

- Nová kapitola [23 — Kostra webu](docs/23-kostra-webu.md): úplné soubory webu bez databáze, s databází a s účty.
- Nová kapitola [24 — Prostředí webu](docs/24-prostredi-webu.md): `Makefile`, vývojový stack, `Dockerfile`,
  hodnoty pro Kubernetes a workflow, které vydá image webu.
- [21 — Nový web podle zadání](docs/21-novy-web-podle-zadani.md) je postup, podle kterého web založí AI asistent
  z jednoho zadání.
- Kapitola 16 je jen o ladění ([16](docs/16-ladeni.md)), kapitola 17 o image enginu a provozu webu
  ([17](docs/17-nasazeni.md)).

**Image a workflow:**

- Novou verzi vydá workflow `ci.yml`, jakmile se změna `VERSION` dostane do hlavní větve: po testech publikuje pět
  závislostních image (`pwe-base`, `pwe-mariadb`, `pwe-mysql`, `pwe-postgres`, `pwe-debugger`), vytvoří tag a release
  s textem z commit message. Ostatní větve a commity se jen testují. Kód enginu v image není. Proměnná repozitáře
  `PUBLISH_BRANCHES` se nepoužívá.
- Tagy gitu mají tvar `v4.0.0`, tagy image a soubor `VERSION` zůstávají `4.0.0`.
- Image webu si sestavuje web ze svého kořene; verzi enginu v něm určuje submodul.

**Testy:**

- Sadu spouští `t/run.sh` (dočasná databáze `PWE_TEST_DB=mariadb|mysql|postgres`). Weby z dokumentace včetně
  kostry se sestavují bez generátoru, bezpečné výchozí hodnoty kostry hlídá `t/29-web-defaults.t`.

## 3.2.0 — 2026-12-27

Funkce, které potřebuje většina webů a dosud si je každý web psal sám, a několik oprav. Je to
**minor** — stávající web se nezmění, dokud nové atributy, služby a klíče nezačne používat; výjimkou
jsou opravy pravidla `is_zipcode` a fronty e-mailů (oddíly „Opravy“), které mění chování bez zásahu
webu. Repozitář enginu zároveň přestal obsahovat vzorové weby a jejich image (oddíly „Repozitář bez
hotového webu“ a „Sestavení image, pipeline a Kubernetes“).

**JSON API a CORS:**

- Nový atribut stránky `$self->{'json'}->{<akce>} = 1`: akce přijímá tělo `application/json` (POST, PUT,
  PATCH). Jiný `Content-Type` končí kódem **415**, tělo nad `pwe.json_max` (65 536 bajtů) **413**, prázdné
  nebo neplatné **400**. Klíče objektu se skalární hodnotou nebo polem skalárů se stanou parametry requestu —
  platí pro ně `defined`, `rules`, `validate` i `by => 'param:…'` limitu pokusů. Kontrola běží po tokenu proti
  CSRF a před limitem pokusů.
- Chybové odpovědi akce `json` jsou JSON `{ "error": { "status", "message", "reason", "fields", "retry_after" } }`
  místo chybové stránky; chyba validace bez atributu `error` končí kódem 400 s chybami podle parametru.
- `$USER->getJsonBody()` a `getJsonError()` — tělo requestu jako data Perlu (řetězce v bajtech UTF-8, nejvýš
  32 úrovní vnoření); fungují i v akci bez atributu.
- `$WEB->printJson($data, status => …, headers => …)` — hlavička `application/json` a data v UTF-8; číslo bez
  uvozovek z početní operace, `\1`/`\0` = `true`/`false`. Nový modul `Libs::Json`.
- `$USER->getFieldErrors()`, `getFieldErrors($parametr)` a `addFieldError($parametr, $klic)` — chyby validace
  podle parametru (plní je vrstvy `defined`, `validate` a `rules`).
- Nový atribut stránky `$self->{'cors'}->{<akce>}` a sekce `http.cors` (`origins`, `credentials`, `methods`,
  `headers`, `expose`, `max_age`): akce posílá `Access-Control-Allow-Origin` jen vyjmenovanému původu, na
  předběžný dotaz `OPTIONS` odpovídá engine. `'*'` se s `credentials` nepoužije; každá odpověď nese `Vary: Origin`.
- `$WEB->addResponseHeader($nazev, $hodnota)` — hlavička pro všechny odpovědi requestu včetně chybové.
- `PWE::ToolEnv::run_cgi` má volby `type` (Content-Type těla) a `method`.

**Soubory a podmíněné requesty:**

- `$WEB->sendFile($cesta, name => …, type => …, inline => …, cache => …)` a `$WEB->sendData($bajty, …)`:
  odpověď s `Content-Length`, `Last-Modified` a `ETag`, **304** na podmíněný request, **206** na jeden rozsah
  `Range` (416 na nesplnitelný), `HEAD` bez těla, tělo po blocích 64 kB. Chybějící soubor je 404 před prvním
  výstupem. `inline` platí jen pro obrázky, PDF, text, zvuk a video — HTML a SVG jdou vždy jako příloha.
- Soubor musí po rozvinutí symbolických odkazů ležet v adresáři z nového klíče `pwe.sendfile_roots` (bez klíče
  v `pwe.upload_dir`), jinak 404 a `[E]` v logu.
- Nový klíč `pwe.accel_prefix`: `sendFile` pošle jen hlavičku `X-Accel-Redirect` a soubor vydá nginx.
- `$WEB->notModified(etag => …, last_modified => …)` a volby `etag`, `last_modified` a `cache => 'private'`
  metody `printHttpHeader` — podmíněný request pro vlastní stránky.

**Formátování, stránkování a texty:**

- **Čísla, měna a datum podle jazyka requestu.** Filtry šablon `number(mist)`, `money(mena, mist)`
  a `date(format)` a metody `$WEB->formatNumber`, `formatMoney`, `formatDate` (volba `lang` pro jiný
  jazyk než má request). Vestavěné zvyklosti pro češtinu, slovenštinu, angličtinu a němčinu, ostatní
  a vlastní vzory v `http.locale`; výchozí měna `http.currency`. Zaokrouhluje se od poloviny nahoru
  v desítkové soustavě bez převodu na plovoucí čárku; hodnota, kterou převést nejde, se vypíše jako
  prázdný řetězec. Modul `Libs::Format`.
- **Množné číslo:** `pwe.plural(pocet, rb.kosik.polozky)` a `$WEB->plural` vyberou tvar z pole
  v resource bundlu podle počtu a jazyka (čeština a slovenština tři tvary, polština, ostatní dva)
  a dosadí číslo za `%d`. Soubor `rb*.tmpl` s polem textů zůstává statický — cache resource bundlů
  ho vyhodnotí jednou za proces jako soubor s prostými texty.
- **Stránkování libovolného seznamu:** `$WEB->paginate(total => …, per_page => …, page => …)` vrací
  `offset`, `limit`, seznam stran a texty ovládacích prvků; vykreslí ho `templates/pagination.html`
  (Bootstrap 5, odkazy přes `pwe.url`). Hodnota strany smí přijít přímo z requestu.
- **Texty resource bundlu v Perlu:** `$WEB->rb('msg.ok_saved', nazev => $n)` a v šablonách
  `pwe.rb(…)`, pojmenovaná místa `%{nazev}` v textu. Chybějící klíč vrací `[klic]` a ve vývojovém
  režimu zapíše varování do logu.
- **Jazyk podle prohlížeče:** `http.detect_language => 1` vybere návštěvníkovi bez zvoleného jazyka
  jazyk podle hlavičky `Accept-Language`; volba návštěvníka má přednost a pamatuje se (i výchozí
  jazyk). Nové `$USER->isLanguageSet()`, `$USER->setDetectedLanguage()` a `$WEB->detectLanguage()`.
  Výchozí hodnota enginu je `0`.

**Cache dat (služba `Cache`):**

- Nová služba `Services::Cache` (`'Cache'` v `pwe.core_services`): `fetch($klic, $ttl, sub { … })`, `set`,
  `get`, `delete` a `clear($prefix)` — cache dat společná pro procesy enginu jednoho kontejneru. Bez hooku
  requestu: dokud ji nikdo nevolá, nestojí nic.
- Dvě vrstvy: soubory v `ramdisk/cache/` (zápis přes dočasný soubor a `rename`, práva 0600 a 0700, název
  z otisku SHA-256 klíče) a paměť procesu, kterou každé čtení ověří proti souboru (`stat`) — hodnotu
  přepsanou nebo smazanou jiným procesem nevrátí. `cache.storage => "memory"` nechá jen paměť procesu.
- Ukládají se jen data (skalár, pole, hash), `get` a `fetch` vracejí kopie. Hodnota s objektem, odkazem na
  funkci nebo globem se neuloží (`[W]` se začátkem klíče a místem volání, bez hodnoty); neúspěšný `set`
  smaže i předchozí hodnotu klíče.
- Limity v sekci `cache`: `ttl` (300 s, nejvýš 30 dní), `max_bytes` (1 MiB), `max_items` (1000 položek
  v paměti procesu), `max_files` (10000 souborů), `cleanup_every` (200).
- Výpadek úložiště: jedna chyba v logu, služba dál pracuje v paměti procesu a zápis zkouší znovu po minutě;
  žádná metoda kvůli úložišti nekončí výjimkou.

**Klient HTTP (služba `Http`):**

- Nová služba `Services::Http` (`'Http'` v `pwe.core_services`): `get`, `post`, `postJson` a `request`
  (`GET`, `HEAD`, `POST`, `PUT`, `PATCH`, `DELETE`) nad `HTTP::Tiny` a `IO::Socket::SSL`. Každé volání vrací
  hash `ok`, `status`, `reason`, `headers`, `content`, `data`, `url`, `error`; síťová chyba ani chybový kód
  nejsou výjimka. Bez hooku requestu: dokud ji nikdo nevolá, nestojí nic.
- Bezpečné výchozí hodnoty v sekci `http_client`: `timeout` 10 s jako rozpočet celého volání (i pro server,
  který posílá data po bajtech), `max_size` 5 MiB hlídaný při čtení, `max_redirect` 5, ověření certifikátu
  (`verify_ssl`, vypnout jde jen konfigurací, vlastní autorita v `ssl_ca_file`). Proxy z proměnných prostředí
  se nepoužívá.
- Jen `http` a `https`; jméno a heslo v adrese, mezera a řídicí znak v adrese i v hodnotě hlavičky se odmítnou
  bez spojení (`bad_url`, `bad_header`). Přesměrování sleduje služba sama: každý cíl ověří, na jiný server
  neposílá tělo ani hlavičky volajícího (`Authorization`, `Cookie`) a z `https` na `http` nepřejde.
- `public_only => 1` (volba volání nebo `http_client.public_only`) je ochrana proti SSRF: odmítne loopback,
  privátní, link-local a vyhrazené adresy včetně IPv4 vložené v IPv6 a spojení naváže přímo na ověřenou
  adresu, takže změna DNS mezi ověřením a spojením nic nezmění. Metoda `addressClass($ip)`.
- JSON v bajtech UTF-8 oběma směry (`data`, `postJson`; `true`/`false` jako 1/0, nejvýš 64 úrovní); log má
  jeden záznam na volání bez query stringu, těl, hodnot hlaviček a přihlašovacích údajů.
- Test `t/43-http-client.t` (místní servery HTTP a HTTPS, bez přístupu na Internet).

**Miniatury obrázků:**

- Nová služba `Images` (`'Images'` v `pwe.core_services`): `$IMAGES->thumbnail($src, w => …, h => …, fit =>
  'contain' | 'cover', quality => …, format => 'jpeg' | 'png' | 'webp')` vyrobí zmenšenou kopii obrázku modulem
  `Image::Magick` (žádný externí příkaz) a vrátí její cestu od adresáře webu. Obrázek otočí podle EXIF, převede
  do sRGB, odstraní metadata a průhledný zdroj ukládaný jako `jpeg` podloží bílou.
- Miniatury leží v `images.dir` (výchozí `uploadfile/thumbs/`) jako `<aa>/<otisk zdroje a voleb>.<přípona>`;
  hotová se při dalším volání jen najde podle názvu, bez dekódování zdroje. `purge($src)` smaže miniatury
  jednoho zdroje, `cleanup($dny)` ty, které nikdo nepoužil (`images.cleanup_days`, výchozí 30), `info($file)`
  vrátí rozměry a formát z hlavičky souboru.
- Zpracují se jen JPEG, PNG, GIF (první snímek) a WebP podle **obsahu** souboru; název souboru ani jeho obsah
  nevybere jiný dekodér ImageMagicku (SVG, MSL, MVG, PostScript, PDF). Zdroj musí po vyhodnocení symbolických
  odkazů ležet v adresáři webu nebo v `images.roots`.
- Limity před dekódováním: `images.max_bytes` (20 MB), `images.max_pixels` (40 Mpx), největší miniatura
  `images.max_size` (4000 px); knihovna má omezenou paměť, disk a čas a běží v jednom vlákně (platí pro celý
  proces).
- Žádná metoda neskončí výjimkou kvůli obrázku nebo úložišti: vrací `undef` a `$IMAGES->error()` dá důvod
  (`not_found`, `outside`, `not_image`, `too_large`, `bad_option`, `failed`). Test `t/44-images.t`.

**Údržba, úlohy z příkazové řádky, limit doby akce, konfigurace z prostředí:**

- **Režim údržby**: `pwe.maintenance => 1` nebo soubor příznaku `ramdisk/maintenance`
  (`pwe.maintenance_file`; engine se na něj ptá při každém requestu, restart není potřeba) — každá stránka
  odpoví 503 s `Retry-After` (`pwe.maintenance_retry`, nebo počet sekund v souboru) a šablonou
  `templates/Maintenance.html`, akce s atributem `json` dostane JSON s `reason: maintenance`. Odpověď
  vzniká bez session, služeb a databáze; statické soubory a `/healthz` fungují dál. Adresy a sítě
  z `pwe.maintenance_allow` (IPv4 i IPv6) web vidí normálně. Nástroj `make maintenance WEB=<web>
  ARGS=on|off|status` (`tools/maintenance.sh`).
- **Atribut stránky `cli`** (`$self->{'cli'}->{<akce>} = 1`): akci jde volat jen z příkazové řádky, přes
  webserver odpoví 404. Úloha cronu tak nepotřebuje tajný klíč v adrese.
- **`pwe.fcgi --cli page=… func=… název=hodnota …`**: jeden request z příkazové řádky — na standardní
  výstup jde jen tělo odpovědi, návratový kód 0 (2xx/3xx), 4 (4xx) nebo 5 (5xx); `FCGI_SOCKET_PATH`
  z prostředí se nepoužije, takže příkaz funguje i v kontejneru běžícího webu. Prostředí s proměnnými
  webserveru (`GATEWAY_INTERFACE`, `SERVER_SOFTWARE`, `SERVER_PROTOCOL`, `SERVER_PORT`, `REMOTE_PORT`)
  argument ignoruje.
- **Limit doby akce**: `pwe.request_timeout` (sekundy, výchozí enginu 0 = bez limitu) a atribut stránky
  `$self->{'timeout'}->{<akce>}`. Po vypršení engine akci ukončí výjimkou `Request timeout: …`, zapíše
  `[E]`, stránku zpracuje jako spadlou a klient dostane 503; proces obslouží další request. Akce `cli`
  limit z konfigurace nemají. Výjimka přijde až mezi dvěma operacemi Perlu — čekání uvnitř ovladače
  databáze nepřeruší.
- **Konfigurace z prostředí**: `PWE_CONF_<sekce>_<klic>` nastaví i klíč s **polem** (položky oddělené
  čárkou), klíč s hashem se nepřepisuje (`[W]` při startu). Proměnná s příponou **`_FILE`** dá klíči obsah
  souboru (Docker secrets, svazek `Secret`); nečitelný soubor ukončí start chybou. `pwe.require_conf`
  vyjmenuje klíče, bez kterých engine nenastartuje.
- `$CONF->getBool`, `getList`, `requireValue`; `Libs::Pages::isCliFunc`, `isCli`, `getTimeout`; důvod
  odmítnutí `cli` v `getRejectReason()`.

**Formuláře, zprávy a log:**

- **Pole formuláře `templates/form_field.html`**: popisek, prvek (`input`, `textarea`, `select`,
  `checkbox`), vrácená odeslaná hodnota, text chyby validace pod polem (`is-invalid`, `aria-invalid`,
  `aria-describedby`) a nápověda jedním `INCLUDE` s hashem `field`. Heslo se nevrací, všechny hodnoty se
  escapují ([docs/06](docs/06-sablony-a-i18n.md#pole-formuláře-templatesform_fieldhtml)).
- Proměnná šablony `field_errors` a pomůcka **`pwe.field(nazev, hodnota)`** (`$WEB->fieldState`): stav pole
  `{ sent, value, has, errors, form_sent }` čtený v Perlu — název parametru se nesplete s vestavěnou metodou
  Template Toolkitu (`size`, `keys`, `item`).
- **`$WEB->addMessage(level => …, key => … | text => …, vars => {…}, title => …)`**: víc zpráv s úrovní
  (`success`, `info`, `warning`, `danger`) v jednom requestu; přidává k čekajícím, přežije přesměrování,
  hodnoty z `vars` a `text` převádí pro HTML. Vzhled `templates/message.html`. `printHtmlLayout`
  a `printAjaxLayout` zprávy připojí i za zprávu, kterou dodal vzhled webu; služba `Session` nezobrazenou
  zprávu na konci requestu přesune do session ([docs/06](docs/06-sablony-a-i18n.md#zprávy-s-úrovní-addmessage)).
- **Záznam requestu se stavem a dobou**: `Page printed : … method:GET status:200 time:0.012s` — `status` je
  stavový kód, který odpověď skutečně nesla (`$WEB->responseStatus()`), `time` doba od přijetí requestu.
  Začátek řádku se nezměnil.
- **Auditní záznamy `$LOG->audit($udalost, %pole)`**: řádek `[A] … audit event:order.delete uid:5 id:17`
  při každé úrovni logu kromě 0, bez ohledu na filtry balíčků; `uid` přihlášeného uživatele doplní log
  sám (`$LOG->setUser`, volá ho `$USER->setUid`), tajné hodnoty maskuje. Vypíná `log.audit => 0`
  ([docs/16](docs/16-ladeni.md#auditní-záznamy)).
- **Log ve formátu JSON** (`log.format => "json"`): každý záznam je objekt na jednom řádku (`ts`, `level`,
  `pid`, `rid`, `ip`, `uid`, `src`, `msg`; záznam requestu navíc `status`, `duration_ms`, `page`, `func`, …;
  auditní `event` a `fields`) — pro sběrače logů ([docs/16](docs/16-ladeni.md#log-ve-formátu-json)).
- **Hlavička odpovědi `X-Request-Id`** s `http.request_id_header => 1` (engine 0, generátor 1): id requestu
  z logu ve všech odpovědích včetně chybových stránek, přesměrování a odpovědí bez layoutu.

**Souhlas s cookies:**

- Sekce konfigurace **`consent`** (`categories`, `cookie`, `days`, `version`); bez ní se web na souhlas
  neptá a nic se nemění ([docs/03](docs/03-struktura-webu.md#sekce-consent--souhlas-s-cookies)).
- **`$WEB->consent()`, `$WEB->hasConsent($kategorie)`** a proměnná šablon **`consent`**
  (`[% IF consent.analytics %]`): skript třetí strany se do stránky vloží až se souhlasem. Cookie s volbou
  (`v<verze>:<kategorie>.<kategorie>`) se čte přísně — jiná verze, jiný tvar nebo neznámá kategorie souhlas
  nedávají.
- Lišta **`templates/cookie_consent.html`** (Bootstrap 5, texty česky a anglicky, přepis klíči
  `rb.consent.*`): „Povolit vše“, „Jen nezbytné“, výběr po kategoriích; bez inline skriptu a stylu.
- **`pweConsent`** v `pwe.js`: `get()`, `has()`, `set()`, `open()`, událost `pwe:consent` a spuštění
  odložených skriptů `<script type="text/plain" data-pwe-consent="…">`
  ([docs/06](docs/06-sablony-a-i18n.md#souhlas-s-cookies-templatescookie_consenthtml)).

**Hezké adresy:**

- Tabulka **`http.routes`** (`{ path => "/clanek/:slug", page => "clanek", func => "detail" }`): cesta
  s pevnými, pojmenovanými a jednou nepovinnou poslední částí určí stránku, akci a parametry requestu.
  Soubor na disku má přednost, platí první odpovídající záznam, neplatný záznam se přeskočí se záznamem
  `[E]` ([docs/04](docs/04-stranky.md#hezké-adresy-httproutes)).
- **`$WEB->url()`** a `pwe.url()` s tabulkou cest vracejí hezkou adresu od kořene serveru, pro stránku bez
  cesty `/pwe.fcgi?page=…`; nové **`$WEB->routeUrl()`** (hezká adresa nebo `undef`) a `$WEB->matchRoute()`.
  `absUrl` a stránkování je používají samy. **Bez `http.routes` se nic nemění** (relativní
  `pwe.fcgi?page=…`).
- Proměnná šablon **`web_root`** (kořen webu s lomítky) pro odkazy na soubory, které platí i z vnořené
  adresy; `script_name` je s tabulkou cest od kořene serveru.
- **`http.routes_redirect => 1`**: `GET`/`HEAD` na adresu `?page=…`, kterou pokrývá cesta, dostane 301 na
  hezkou adresu.
- `make check`: neplatný zápis cesty a cesta na neexistující stránku (`FAIL`), dvě cesty stejného tvaru
  a relativní odkaz na soubor v layoutu (`WARN`).

**`sitemap.xml` a `robots.txt`:**

- Služba **`Sitemap`** a stránka **`sitemap`** (akce `xml`, `robots`): adresy ze `sitemap.pages` a ze
  zdrojů, které si služby webu přihlásí v injektoru `Service_Sitemap` (`addSource`); `lastmod`,
  `changefreq`, `priority`, bez duplicit, limit `sitemap.max_urls`. Odpovědi mají veřejnou cache
  (`sitemap.cache`), `ETag` a neposílají cookie session
  ([docs/08](docs/08-sluzby.md#sitemap--sitemapxml-a-robotstxt)).
- `robots.txt` podle `sitemap.disallow`; `sitemap.disallow_all => 1` zakáže celý web (zkušební prostředí).
- Adresy `/sitemap.xml` a `/robots.txt` přiřadí stránce `http.routes`.

**E-mail ze šablony a fronta bez databáze (služba `Email`):**

- Nová metoda `$EMAIL->sendTemplate(to => …, template => …, subject => …)`: vyrenderuje e-mail ze šablony
  Template Toolkitu a zařadí ho do fronty jedním voláním (šablona nedostává token proti CSRF ani id session). Volba `lang` určuje jazyk textů, předmětu
  i filtrů `number`, `money` a `date`; jazyk requestu se po volání nezmění. Předmět je klíč textu
  (`subject`, místa `%{název}` plní `subject_vars`) nebo hotový text (`subject_text`) a je vždy jeden
  řádek. Tělo je `multipart/alternative` — HTML a textová část ze šablony `*.txt.tmpl`, nebo odvozená
  z HTML. Každá adresa se ověřuje; hodnota s koncem řádku e-mail nezařadí. Vrací 1 / `undef`, výjimkou
  neskončí.
- Fronta e-mailů v souborech: sekce `email` (`storage`, `dir`, `max_bytes`, `max_files`, `claim_timeout`,
  `failed_days`, `from`, `replyto`). `storage => "file"` ukládá každou zprávu do souboru v `sessions/mailqueue/`
  (atomický zápis, práva 0600 a 0700); `sendAllEmail` si zprávu před odesláním přivlastní přejmenováním,
  takže ji ze souběžných procesů i kontejnerů nad společným adresářem odešle právě jeden. Bez klíče
  `storage` platí `db` pro web s databází a `file` pro web bez ní — stávající web se nemění a web bez
  databáze může službu `Email` používat.
- `updateSendResult` pracuje i nad frontou v souborech (id zprávy z hlášení správci).

**Opravy (služba `Email`):**

- `addEmailToQueue` na webu bez entity `MailQueue` končila výjimkou `Can't call method "mailfrom" on an
  undefined value` a request kódem 500. Zpráva se teď nezařadí, metoda vrátí `undef` a v logu je důvod.
- `sendAllEmail` vyřadila zprávu s přílohou (stav `E` a hlášení správci), když přílohy nešlo rozbalit kvůli
  prostředí — plný disk, žádný zapisovatelný dočasný adresář. Taková zpráva teď zůstává ve frontě; hned
  se vyřadí jen zpráva s poškozeným archivem příloh.
- `sendAllEmail(limit => N)` nad frontou v databázi brala při každém běhu stejných N nejstarších zpráv:
  N zpráv, které se nedařilo odeslat, zdrželo všechny novější až do vyřazení po 3 dnech. Fronta se teď
  čte v pořadí posledního pokusu (`ORDER BY COALESCE(updated, started), mid`) a neúspěšný pokus se
  zapisuje do sloupce `updated` — schéma tabulky `mailqueue` se nemění.
- **Zprávu, kterou SMTP server odmítl natrvalo, fronta zkoušela 3 dny** jako dočasnou chybu, protože
  `Libs::Send` kód odpovědi serveru nevracela. Odpověď 5xx na odesílatele, příjemce nebo obsah teď
  zprávu vyřadí hned (při víc serverech až po odmítnutí každým z nich) a hlášení správci uvádí důvod.
  Kódy 530–539 a rozšířený kód `5.7.x` (přihlášení, politika serveru) zůstávají dočasnou chybou;
  `email.soft_bounce => 1` vrací dřívější chování. `Libs::Send` má nové metody `errorStep()`,
  `errorCode()` a `isPermanentError()` a text chyby obsahuje kód odpovědi.
- Hlášení správci o vyřazených zprávách, které samo nešlo doručit, zakládalo po vyřazení další hlášení.
  Teď se jen zapíše do logu.

**Účty uživatelů:**

- Nová entita `Account` (tabulka `account`), služba `Accounts` a stránka `account`: přihlášení e-mailem
  a heslem, odhlášení, registrace s potvrzením e-mailu, zapomenuté heslo, změna hesla a pozvánka. Web je
  zapne názvy `"account"` v `pwe.core_pages`, `"Email"` a `"Accounts"` v `pwe.core_services`, `"MailQueue"`
  a `"Account"` v `pwe.core_entities` a kroky migrace (tabulky `mailqueue`, `account`, sloupec `session.uid`).
  Účty potřebují databázi ([11 — Účty](docs/11-uzivatele-a-prava.md#účty)).
- `Services::Accounts`: `login`, `logout`, `current`, `register`, `confirm`, `requestReset`, `checkToken`,
  `resetPassword`, `changePassword`, `create`, `lastError`, `retryAfter`, `conf`. Heslo jen jako hash,
  ověření i pro neznámý účet, nový hash po přihlášení, nové id session po přihlášení, zrušení session při
  odhlášení, ukončení ostatních session po změně a obnově hesla, limity pokusů službou `Throttle`
  (přihlášení na dvojici e-mail + adresa a na adresu, žádosti o odkaz na heslo na e-mail, registrace na adresu).
- Odkazy z e-mailu: 32 náhodných bajtů, v databázi jen otisk SHA-256, jednorázové (spotřebuje je jeden
  příkaz `UPDATE` s podmínkou na otisk), s platností `accounts.reset_minutes` (60 minut)
  a `accounts.verify_hours` (48 hodin); adresa odkazu se skládá z `http.base_url`, nikdy z hlavičky `Host`.
  E-mail z registrace se potvrzuje odkazem a heslem z téže registrace; jméno zadané při registraci
  v e-mailu s potvrzením není.
- Sekce `accounts` v `conf/web.conf` (`registration`, `verify_email`, `reset_minutes`, `verify_hours`,
  limity, `group`, `page`, `home`, `email_from`); registrace návštěvníkem je ve výchozím stavu vypnutá.
- Stránka `account`: akce měnící data jen POST s tokenem proti CSRF a limitem počtu volání; šablony bez
  vloženého skriptu, stylu a obsluhy událostí; web přepíše kteroukoli šablonu nebo soubor textů
  stejnojmenným souborem ve svém `Pages/account/`.
- Generátor: volba `--accounts` (jen s `--db`) založí web s účty — seznamy `pwe.core_*`, sekce `accounts`,
  fronta e-mailů v databázi, kroky migrace (MariaDB a MySQL 3–5, PostgreSQL 4–8), služba `UserAccount`
  napojená na přihlášený účet, položka menu a oddíl v `README.md`. Web bez volby se nemění.
- `make check` u webu se službou `Accounts`: chyba bez databáze, bez služeb `Session`, `Throttle`, `Email`
  a bez entit `Account`, `Session`; varování na migraci bez tabulky `account` nebo sloupce `session.uid`,
  na prázdné `http.base_url` a na chybějící stránku z `accounts.page`.

**Opravy (validace):**

- **Pravidlo `is_zipcode` v `rules` propustilo každou neprázdnou hodnotu**: hodnota parametru se četla
  jako příznak „prázdná hodnota povolena“ a PSČ se nekontrolovalo. `is_zipcode($v)` s jedním argumentem
  teď ověřuje 5 číslic; volání z entit se dvěma argumenty `is_zipcode($null, $v)` se nemění.

**Politika CSP bez `'unsafe-inline'`:**

- **Generátor nastavuje `http.csp` s `script-src 'self'; style-src 'self'`**: skript ani styl napsaný
  přímo ve stránce prohlížeč nepoužije, takže skript vložený hodnotou vytištěnou bez `| html` se nespustí.
  Existující web se nemění, dokud si politiku nezpřísní
  ([docs/11](docs/11-uzivatele-a-prava.md#stránka-bez-vloženého-skriptu-a-stylu)).
- **Atributy `data-pwe-*`** v `pwe.js` místo skriptu ve stránce: `data-pwe-ajax="json | html"`
  (s `data-pwe-href`, `data-pwe-src`, `data-pwe-dst`), `data-pwe-ajaxform`, `data-pwe-confirm`,
  `data-pwe-autosubmit`; událost `pwe:content` po vložení odpovědi AJAXu
  ([docs/10](docs/10-ajax.md#atributy-data-pwe-)).
- **`$WEB->cspStrict($druh)`** a proměnné šablon `csp_strict`, `csp_strict_style`: nedovoluje politika
  webu skript, resp. styl ve stránce. `templates/href.tmpl` podle ní dává atributy `data-pwe-*`
  (selektory CSS v `src`/`dst`; výraz `$('#cil')` převede), `templates/niceprice.tmpl` třídu
  `pwe-currency`; na webu bez takové politiky je výstup obou šablon stejný jako ve verzi 3.1.0.
- Šablony a skripty enginu jsou bez vloženého skriptu a stylu (`formExamples`, `responsive`,
  `systemPage`, `DumpData.tmpl`, `ajaxprogress.js`); `AjaxFormAppender` pozná i odeslání tlačítkem
  `<button type="submit" name=…>`.
- **`make check`** vypíše místa šablon webu, která politika webu nespustí (`WARN skript vlozeny do
  stranky: …`, `WARN styl vlozeny do stranky: …`).

**Opravy a doplnění po ověření dokumentace (web postavený jen podle `docs/`):**

- **Varování při startu o akci bez atributu `error` mělo nepravdivý text**: `… pri chybe validace se akce
  presto zavola` se vypisovalo i s `pwe.strict_validation => 1`, kdy engine odpoví 400 a akci nezavolá.
  Text teď odpovídá nastavení (`… engine odpovi kodem 400 bez textu chyby (pwe.strict_validation)`)
  a varování se nevypisuje pro akci `json` (odpoví 400 s chybami podle parametru) a s přísným režimem ani
  pro akci `cli` (běh skončí kódem 4).
- **`$USER->saveUploadFile` zapisovala chyby návštěvníka jako `[E]`**: formulář odeslaný bez souboru je
  teď `[I]`, nepovolený typ, velikost, počet a existující název jdou úrovní `log.validation_level`
  (výchozí `[W]`) jako chyby validace; `[E]` zůstává chybě aplikace (zápis na disk, název z vlastní
  funkce `rename`).
- **Chybová odpověď akce `json` neznala názvy většiny stavů**: `return 409;` dávalo `"message": "Error"`.
  Engine zná názvy stavů 400–431, 451 a 500–507 (`Conflict`, `Gone`, `Unprocessable Content`, …).
- **`sitemap.xml` a `robots.txt` s `http.base_url` bez schématu** nesly schéma a host z hlavičky `Host`
  requestu a šly s `Cache-Control: public` — do sdílené cache se mohla dostat cizí adresa. Taková odpověď
  jde teď s `Cache-Control: private`; nová metoda `$SITEMAP->fixedBase()` říká, zda je adresa pevná.
  `make check` u webu se službou `Sitemap` na `http.base_url` bez schématu upozorní a generátor to píše
  do komentáře `conf/web.conf` i do `README.md` webu.
- **Odkaz v e-mailu účtu měl s `http.routes` a `http.base_url` bez schématu dvojité lomítko**
  (`https://www.example.cz//pwe.fcgi?…`): adresa od kořene serveru se teď připojuje přímo za host.
- **Běh `pwe.fcgi --cli` zakládal při každém spuštění řádek v tabulce `session`** (soubor opts u webu bez
  databáze), na který už nikdo nenavázal. Běh z příkazové řádky session neukládá: `Services::Session`
  drží hodnoty jen do konce requestu, opts se nenačítají ani neukládají a cookie se neposílá. Nové metody
  `$USER->setSessionless($on)` a `isSessionless()`.
- **Služba `Http`**: server s veřejnou adresou nesmí volání přesměrovat na jiný server s neveřejnou
  adresou ani bez volby `public_only` (`error => 'denied'`); spojení na cíl přesměrování se váže na
  ověřené adresy.
- **`pweConsent`** (`pwe.js`) uděluje souhlas jen kategorii, kterou web nabízí v sekci `consent`, a jen
  s hodnotou `true` ve stavu — jiný klíč cookie ani zděděná vlastnost objektu odložený skript nespustí.
- **Stránka `account`**: pole současného hesla se jmenuje `password_old` (dříve `old`) — název, který log
  maskuje, takže se hodnota při chybě validace nezapíše do logu. Web s vlastní šablonou
  `Pages/account/password.html` pole přejmenuje.
- **`make check`**: varování `pole hesla s nazvem, ktery log nemaskuje` pro `<input type="password">`
  a pole `templates/form_field.html` typu heslo, jehož název neodpovídá maskování logu (`log.mask_params`);
  úvodní část kontrol se při běhu z hostitele nevypisuje dvakrát.
- **`make cgi`** (`tools/pwe-cgi.sh`) čte proměnné `PWE_CONF_*` ze souboru `conf/local.env` webu jako
  vývojový stack a má volbu `--cli` (běh `pwe.fcgi --cli`: jen tělo odpovědi, návratový kód 0/4/5);
  `--loglevel` bez hodnoty z příkazové řádky nepřepisuje úroveň z `conf/local.env`.
- **`make module`**: volba `--site none` založí stránku bez vzhledu (bez `Site_*`, `main.html`
  a `msg.html`); služba `UserAccount` z `--services` se stránce injektuje do `$USER`, jak to popisuje
  dokumentace a jak ji má úvodní stránka z `make new`.
- **`make maintenance … ARGS=status`** přes `make` končí kódem 0 i při vypnuté údržbě (skript sám vrací
  dál 0 = zapnuto, 1 = vypnuto).
- **Výkon**: `pwe.fcgi` načítá `CGI.pm` bez importu funkcí (`use CGI ();`) — `CGI::Fast` je před každým
  requestem znovu nerozepisuje.
- **Request na neznámou stránku zapisoval do logu třikrát `[E] Unknown page …`** (dotazy na atributy
  `json`, `cors` a `throttle` stránky, která neexistuje). Dotazy na atributy teď do logu nepíšou;
  odpověď 404 a jeden řádek o requestu zůstávají.
- **Akce `--cli`, která spadla nebo vrátila chybový kód až po vytištění hlaviček, končila návratovým
  kódem 0** — plánovač úlohy selhání nepoznal. Návratový kód procesu teď určuje výsledek akce
  (5 při pádu, 4 při vráceném kódu 4xx), i když odpověď už nesla stav 200.
- **Dokumentace** opravená podle ověření: počty kroků migrace nového webu, `make logs` (sleduje log),
  příklad zdroje adres služby `Sitemap`, tvary a návratová hodnota `is_date`, návrat `$DBI->delete`,
  názvy sloupců kolidující s metodami DAO, parametry akcí stránky `account`, založení účtu správce,
  nepovinný nahraný soubor, `http.base_url` se schématem a produkční checklist (fronta e-mailů, svazek
  `uploadfile/`). Nový oddíl [Provozní stack (docker compose)](docs/17-nasazeni.md#provozní-stack-docker-compose):
  úplný ověřený příklad image webu + nginx + databáze + úloha cronu. Proměnná šablon `start_time` bez
  `APACHE_START_TIME` je čas startu procesu enginu, ne prázdná hodnota.

**Repozitář bez hotového webu, příklady v dokumentaci jako test:**

- **Vzorové weby `example.web` a `example-db.web` mají vlastní repozitář.** Repozitář enginu žádný hotový
  web neobsahuje a nástroje, testy, vývojový stack ani dokumentace žádný nepředpokládají. Cíle `make`, které
  pracují s webem (`new`, `module`, `check`, `cgi`, `smtp-test`, `maintenance`, `run`, `restart`, `logs`,
  `down`), vyžadují `WEB=<web>` — výchozí web není (`Zadej web: make <cíl> WEB=<nazev>.web`);
  `docker-compose.yml` vyžaduje `PWE_WEBAPP`.
- **Generátor `make new` nemá volbu `--examples`** a zakládá jen čistý web (z enginu stránky `css`,
  `errorPage` a `systemPage`, upload vypnutý). Zdroj stránek dokumentace `tools/templates/examples/`
  odešel se vzorovými weby. Ukázkové stránky enginu (`ajaxExamples`, `formExamples`, `responsive`, vzhled
  `Responsive`) zůstávají a zapínají se doplněním do `pwe.core_pages` a `pwe.core_sites`.
- **Nové kapitoly [`docs/ukazky/`](docs/ukazky/README.md)**: šestnáct kapitol s úplným kódem dvou webů —
  `ukazky.web` bez databáze (akce a parametry, validace, šablony a texty, formátování a stránkování,
  formuláře, AJAX, zprávy, vzhled, služby, hesla a limit pokusů) a `ukazky-db.web` s databází (DAO, entity,
  stránkovaná tabulka, session v databázi). Každá kapitola má tabulku ověření: request, stav odpovědi
  a text, který odpověď obsahuje a neobsahuje. Stejné značky má tutoriál `docs/12` (web `ukoly.web`).
- **`make docs-web [WEB=<web>]`** (`tools/docs-web.pl`, modul `PWE::DocsWeb`) sestaví web z bloků
  dokumentace označených komentářem `<!-- pwe-web: <web> | … -->` — příkazy `make new` a `make module`,
  celé soubory a úpravy vygenerovaných souborů — a projde tabulky ověření enginem v režimu CGI. Bez `WEB`
  vypíše weby, které dokumentace obsahuje.
- **`make test-db [DB=mariadb|mysql|postgres]`** pustí testy s dočasnou databází (kontejner a síť, které
  po běhu smaže; proměnná `PWE_TEST_DB` skriptu `run-tests.sh`): weby s databází sestavené z dokumentace
  proti ní běží doopravdy.

**Sestavení image, pipeline a Kubernetes:**

- **Publikuje se jen pět závislostních image** — `pwe-base`, `pwe-mariadb`, `pwe-mysql`, `pwe-postgres`
  a `pwe-debugger`, každý s tagy `<verze>` (obsah `VERSION`) a `latest`. Image vzorových webů
  `pwe-example-*` už nevznikají: `docker-bake.hcl` má pět cílů, `make images` a `make images-check` cíl
  `example-*` odmítnou hláškou `… byl zrusen …`. Co udělat s nasazením, které je používalo:
  kapitola 17 té verze.
- **`make images-check`** ověřuje šablonu `Dockerfile` webu sestavením: nad `pwe-base` a `pwe-mariadb`
  založí generátorem web, sestaví jeho image, zkontroluje ho (řádky `web-static` a `web-mariadb`) a web
  i image po sobě smaže. Nová volba `--no-web` (jen závislostní image) a proměnná `PWE_SMOKE_BUILDER`.
- **Vstupní skript image** (`docker/entrypoint.sh`) už nevypisuje varování o vzorovém webu.
- **Pipeline**: vstupem image už nejsou vzorové weby ani `LICENSE`. Oba workflow pouštějí weby s databází
  sestavené z dokumentace proti dočasné databázi (krok *Docs webs with a database* v `pwe-mariadb`);
  workflow Tests se nově spouští i při změně `docs/**` a `AGENTS.md` a staví vedle `pwe-base` i `pwe-mariadb`.
- **Kubernetes**: místo vzorových nasazení `example-*` jsou v `kubernetes/` vzory hodnot
  `values-template-<profil>.yml` a vzory hesel `secrets-template-<profil>.example.yml` — nasazuje se vždy
  image vlastního webu (`make k8s-image`). S názvem `template-*` jde jen `make k8s-template`; `K8S_REGISTRY`
  je povinný a výchozí tag image webu je `latest`. Názvy `pwe`, `pwe-static` a `pwe-example-*` jsou jako
  `generic.pweImage` vyhrazené (`kubernetes/README.md` té verze).
- **`docker-compose.yml`** vyžaduje `PWE_WEBAPP` (výchozí web není); `make run` ji nastavuje z `WEB`.
- `.dockerignore` vynechává z kontextu sestavení adresáře `.claude` (pomocná data nástrojů v pracovní
  kopii) v kterémkoli adresáři — do image enginu ani webu se nedostanou.

**Testy:** nové `t/39-json.t`, `t/40-files.t`, `t/41-format.t`, `t/42-cache.t`, `t/43-http-client.t`, `t/44-images.t`, `t/45-runtime.t`, `t/46-forms-log.t`, `t/47-consent.t`, `t/48-email.t`, `t/49-sitemap.t`, `t/50-routes.t`, `t/51-accounts.t` (s `PWE_TEST_ACCOUNTS_DB=<profil>:<host>` i nad skutečnou databází), `t/52-csp.t`, `t/53-accounts-generator.t`, `t/54-docs-web.t` (weby sestavené z dokumentace: nástroj, konvence kódu v kapitolách a každý řádek tabulek ověření jako test); `t/11-smoke-web.t` (web z generátoru přes skutečný engine) nahrazuje `11-smoke-example.t` a `33-example-docs.t` odešel se vzorovými weby; pomocný modul `t/lib/PWE/TestWeb.pm` (dočasný web testu).

**Ověřeno ve skutečném prohlížeči** (headless Chromium 160, Playwright 1.66) s politikou bez
`'unsafe-inline'`: vzorové weby `example.web` (26 stránek, 95 kontrol) a `example-db.web` s MariaDB
(31 stránek, 129 kontrol), web z tutoriálu `docs/12` (47 kontrol, přihlášení, AJAX formulář, řazení
a stránkování tabulky) a web s účty z generátoru (`--db mariadb --accounts`: registrace, přihlášení,
zapomenuté heslo, změna hesla, lišta souhlasu s cookies; 35 + 30 kontrol) — žádné porušení CSP, chyba
JavaScriptu ani skript či styl ve stránce; atributy `data-pwe-confirm` a `data-pwe-autosubmit` fungují.
Stránky s tokenem z e-mailu (potvrzení adresy, nové heslo) ověřují jen testy `51-accounts.t` na úrovni
HTTP; skutečné doručení e-mailu přes SMTP ověřeno nebylo.

## 3.1.0 — 2026-12-27

Dvě funkce, které potřebuje většina webů s přihlášením nebo formulářem: **hash hesla** a **limit počtu
pokusů**. Je to **minor** — jen nové API. Stávající web se nezmění, dokud si službu `Throttle` nezapne
(`pwe.core_services`); metody hesel fungují hned. Postup pro stávající web: `docs/17-nasazeni.md`, oddíl
„Přechod na verzi 3.1.0“.

**Hash hesla:**

- `$USER->hashPassword($heslo)` vrací hash bcrypt (`$2b$<cena>$…`, náhodná sůl), `$USER->verifyPassword($heslo,
  $hash)` ho ověří v konstantním čase (zná i `$2a$`, `$2y$`, `$6$`, `$5$`; pro chybějící hash počítá naprázdno,
  aby doba odpovědi neprozradila, že účet neexistuje; volba `legacy` ověří vlastní starý formát webu)
  a `$USER->passwordNeedsRehash($hash)` řekne, že hash neodpovídá dnešnímu nastavení. Hash počítá `crypt()`
  systému (nový modul `Libs::Password`) — image nepotřebují žádný balíček navíc.
- Validátor `$VALIDATE->is_password($v, $min)` pro nové heslo: nejméně `pwe.password_min` znaků (10), nejvýš
  72 bajtů, bez řídicích znaků.
- Nové klíče `pwe.password_cost` (12) a `pwe.password_min` (10); generátor je zapisuje.
- Nástroj `make passwd` (`tools/passwd.pl`): hash hesla do konfigurace; heslo čte bez výpisu nebo ze
  standardního vstupu, nikdy z argumentu. Kde `crypt()` systému bcrypt neumí (macOS), počítá v kontejneru.

**Limit počtu pokusů:**

- Nová služba `Services::Throttle`: `hit`, `peek`, `reset` a `key` počítají pokusy za časové okno pro dvojici
  přihrádka + klíč (IP adresa — IPv6 po prefixu /64 —, session, uživatel, hodnota parametru).
- Nový atribut stránky `$self->{'throttle'}->{<akce>} = {limit => N, window => S, by => …, bucket => …}`:
  engine volání nad limit odmítne kódem **429** s hlavičkou `Retry-After` a akci nezavolá. Vyhodnocuje se po
  kontrole metody, práv a tokenu proti CSRF a před validací; volání enginem (`internal`) se nepočítá. Atribut
  bez služby `Throttle` nebo špatného tvaru končí kódem 500, nikdy „bez limitu“.
- Úložiště (`throttle.storage`): `file` = soubory v `ramdisk/throttle/` se zámkem (počítadlo jednoho
  kontejneru), `db` = tabulka `throttle` společná všem kontejnerům webu (jeden příkaz `INSERT … ON DUPLICATE
  KEY UPDATE` / `ON CONFLICT DO UPDATE`). V úložišti je jen otisk SHA-256 přihrádky a klíče. Výpadek úložiště
  je v logu jako chyba; pokus pak podle `throttle.fail_open` projde (1, výchozí), nebo se odmítne (0; atribut
  odpoví 503).
- Počítadlo v databázi zápis hned potvrzuje na sdíleném spojení; po nepotvrzeném zápisu stránky proto `hit`
  a `reset` skončí výjimkou, aby cizí zápis nepotvrdily ani nezahodily. K tomu nová metoda
  `$DBI->inTransaction($dbid)` (stav transakce sdíleného spojení).
- `Libs::Pages`: `getRejectReason()` vrací nově i `throttle` a `throttle_error`, nová metoda `getRetryAfter()`.

**Generátor, vzorové weby, nástroje:**

- `make new` zapisuje službu `Throttle` do `pwe.core_services`, sekci `throttle` (`storage => "db"` u webu
  s databází, jinak `"file"`) a krok migrace s tabulkou `throttle` (MariaDB a MySQL krok 2, PostgreSQL kroky
  2–3). Kroky stránek dokumentace z `--examples` jsou tím o jeden, resp. dva dál (3–5, resp. 4–7).
- Vzorové weby: `conf/web.conf` z generátoru, `example-db.web` má tabulku `throttle` jako poslední krok
  migrace (MariaDB a MySQL 10, PostgreSQL 23–24).
- Nová stránka dokumentace `docLogin` (volba `--examples`, oba vzorové weby): atribut `throttle`, hash hesla
  a přihlášení, které počítá neúspěšné pokusy.
- `make check`: `FAIL` na stránku s atributem `throttle` bez služby `Throttle`, na `throttle.storage => "db"`
  ve webu bez databáze a na neznámé úložiště; `WARN` na `conf/<driver>.dbversion` bez tabulky `throttle`.
- Tutoriál (`docs/12`) ukládá heslo správce jako hash (`web.admin_password_hash`) a přihlášení má limit.

**Testy:** nové `37-password.t` a `38-throttle.t` (ten s `PWE_TEST_THROTTLE_DB=<profil>:<host>` i proti
skutečné databázi); `33-example-docs.t` pokrývá stránku `docLogin`. Celá sada má 38 souborů.

**Známá omezení:** okno je pevné (kolem hranice dvou oken může krátce projít až dvojnásobek limitu);
počítadlo v souborech platí pro jeden kontejner; limit podle IP předpokládá, že webserver předává adresu
klienta (za proxy `real_ip`); registrace, obnova hesla a ověření e-mailu zůstávají na webu.

## 3.0.0 — 2026-12-06

Bezpečnostní vydání: opravy nálezů auditu enginu 2.2.2 (části kódu enginu, sdílené moduly, generátor,
vzorové weby, vývojový stack a nasazení) a funkce, které weby potřebují k bezpečnému provozu (ochrana proti
CSRF, atributy session cookie, přesměrování, stavy 403/405, sonda, id requestu). Je to **major**: stránka má
nové atributy (`method`, `csrf`, `internal`), před akcí proběhne víc kontrol, změnily se návratové kódy,
zmizely sdílené šablony `HttpHeader*.tmpl` a stránka `pweCreator` a řada výchozích hodnot je přísnější.
`pwe.require_core => ">=2.2"` starších webů vyhovuje dál, **web psaný pro 2.x ale projdi podle oddílu
„Změny chování — co zkontrolovat při přechodu z 2.x“ níže**; co se týká nasazení, shrnuje
`docs/17-nasazeni.md`, oddíl „Přechod na verzi 3.0.0“. Proměnná `PWE_CONF_<sekce>_<klíč>` přepíše jen klíč,
který v konfiguraci webu je — nové klíče si proto starší web musí do `conf/web.conf` doplnit.

**Opravy zabezpečení — vysoká závažnost:**

- **Chybová stránka (`Pages/errorPage`)**: akce `cgi_error` už není volatelná z URL (atribut `internal`,
  odpověď 404), text chyby bere jen z objektu CGI aktuálního requestu (nikdy z parametru) a vypisuje ho
  escapovaný; stavový kód musí být číslo 400–599. Hodnota z requestu se tak nedostane do HTML stránky ani
  do hlaviček odpovědi.
- **Hlavičky odpovědi (`Libs::Web::printHttpHeader`)**: hlavičky sestavuje engine sám z tabulky typů
  odpovědí, hodnoty od volajícího (cíl přesměrování, název souboru, typ obsahu, vlastní hlavičky) zbavuje
  řídicích znaků a název souboru v `Content-Disposition` kóduje. Do odpovědi tak nejde vložit další hlavička.
- **Session id** vzniká z `/dev/urandom` (dřív z času a `rand()` Perlu). Cookie musí mít přesný tvar
  (`C0`/`C1` + 32 šestnáctkových znaků), jinak se zahodí; `$USER->regenerateSid()` a nové
  `Services::Session::regenerateSid()` vymění sid po přihlášení, `destroySession()` po odhlášení.
- **Deklarativní validace** (`rules`, `replace`, `validate`, `exist`, `unique`) se uplatní na **každou**
  hodnotu parametru, i když je první hodnota prázdná nebo parametr přijde vícekrát; dřív se v takovém
  případě pravidla přeskočila.
- **`Libs::Pics`** spouští `identify` a `convert` bez shellu, kontroluje hodnoty voleb a přijme jen soubor,
  který je podle obsahu obrázek povoleného typu; zdroje ImageMagicku mají meze.
- **`Libs::Send`**: soubor přílohy se otevírá jen pro čtení jako soubor (ne jako příkaz); hodnoty hlaviček
  e-mailu (předmět, adresy, jména) se kódují a zbavují konců řádků, takže předmět z formuláře nepřidá
  další hlavičku ani příjemce.
- **Jeden request už neshodí proces enginu**: výjimka kdekoli při obsluze requestu (kontrola práv,
  validace, služby, vzhled) i při jeho čtení (`CGI::Fast->new`; v logu
  `[E] Request se nepodarilo nacist: …`) končí odpovědí 500 a proces běží dál.
- **Stav databázového spojení nepřetéká mezi requesty**: na konci každého requestu engine zavolá
  `$DBI->endRequest()` — otevřenou transakci uzavře, **nepotvrzený zápis zahodí** (`rollback`) a zapíše
  `[E] … Uncommitted write rolled back at the end of request (missing commit) dbid:… dbidpool:…`. Spojení
  PostgreSQL tak nezůstane ve stavu přerušené transakce pro další request a zápis jednoho návštěvníka
  nepotvrdí `commit` jiného.
- **Ukázka `formExamples`**: soubory smí nahrávat jen přihlášený uživatel (ve vývojovém režimu kdokoli),
  jen neškodné typy s omezenou velikostí a počtem, pod náhodným jménem a bez přepisu existujícího souboru.
- **Stránka `pweCreator` je odstraněna** (viz „Odstraněno“).
- **Nový web z `make new` už nestartuje ve vývojovém režimu** (`pwe.development => 0`; v něm vygenerovaná
  služba `UserAccount` dává skupinu `admin` každému návštěvníkovi). `Libs::Config::isDevelopment()` čte
  hodnotu přísně: zapíná jen `1`, `true`, `yes`, `on`.

**Opravy zabezpečení — střední závažnost:**

- **Session cookie** má atributy `HttpOnly`, `SameSite=Lax` a při HTTPS `Secure`, bez atributu `Domain`
  (platí jen pro přesný host) a neposílá se s odpověďmi, které smí uložit cache (CSS, JavaScript, fonty,
  obrázky, statické soubory). Klíče `http.cookie_httponly`, `cookie_samesite`, `cookie_secure`,
  `cookie_domain`, `cookie_legacy_cleanup`.
- **Ochrana proti CSRF**: token svázaný se session (`$USER->csrfToken()`, v šablonách `csrf_token`
  a `templates/csrf.html`), kontrola u každého requestu jinou metodou než GET/HEAD/OPTIONS
  (`http.csrf_check`, atribut stránky `csrf`), omezení akce na metodu HTTP (atribut `method`).
- **Nahrané soubory**: `saveUploadFile` čistí jméno od klienta, odmítá soubory začínající tečkou a se
  spustitelnou příponou a umí omezit typ, velikost, počet a jméno; `systemPage` posílá soubory aktivních
  typů (HTML, SVG, XML, JavaScript) z adresářů s obsahem od uživatelů jen jako přílohu, s
  `X-Content-Type-Options: nosniff`; výpis adresáře escapuje názvy; skryté soubory (`.htaccess`, `.git`, …)
  engine neservíruje. Stejně se chová `location /uploadfile/` vývojového stacku a vzorových nasazení.
- **Souborové session (opts)**: soubor vzniká, až když má session co uložit (ne za každý request bez
  cookie), expiruje (`pwe.expire_opts_time`) a expirované soubory se uklízejí (`pwe.opts_cleanup_every`);
  parametry posledního requestu (včetně hesel z formulářů) se do něj už neukládají
  (`pwe.opts_save_last`).
- **Sdílená instance entity** nenese chybový stav do dalšího requestu: `flush` entity s neplatnou hodnotou
  nezapíše nic a entitu vrátí do stavu po konstrukci.
- **Pád metody služby nebo vzhledu** už nevytváří novou instanci, kterou by stránky a ostatní služby
  neznaly — instance zůstává (stránky ji drží z injektoru), chyba se zaloguje a ohlásí; znovu se po pádu
  načítá jen stránka.
- **E-mail s hlášením chyby** obsahuje jen popis requestu; cookie, autorizační hlavičky a ostatní proměnné
  prostředí (hesla k databázi a SMTP) jsou nahrazené `[skryto, N znaku]` (`log.error_report_env_allow`
  vyjmenuje výjimky).
- **`Services::DBTable`**: sloupec řazení z requestu musí být identifikátor (volba `ordercolumns` ho omezí na
  seznam), počet řádků na stránku, číslo strany i počet odkazů mají meze (`http.dbtable_maxrow_max`).
- **`Services::DBTable` si nic neukládá.** Dřív zapisovala nastavení každé tabulky do databáze (tabulka
  `dbtable`, řádek pro každou dvojici session a tabulka — tabulka rostla s počtem návštěvníků) a pro další
  requesty brala dotaz i vázané hodnoty z tohoto řádku, ne od stránky: stránka, která mezitím dotaz změnila
  (jiný filtr, jiná práva), dostala výsledek starého dotazu. Nově platí vždy dotaz, který stránka právě
  předala, a stav tabulky (strana, řazení, počet řádků) nese adresa requestu — odkazy šablon služby ho
  posílají celý. Entita `DBTable`, tabulka `dbtable` a její úklid zmizely.
- **Entity (DAO): řetězec není klíčové slovo SQL.** Hodnoty `NULL`, `NOW()`, `CURRENT_TIMESTAMP`
  a `current_timestamp()` se dřív zapsaly jako klíčové slovo v každém sloupci, takže hodnota z formuláře
  uložila do textového sloupce NULL (a obešla povinný parametr) nebo aktuální čas. Nově se řetězec vždy váže
  jako hodnota; klíčové slovo zapíše jen kód odkazem na skalár (`$E->sloupec(\'NULL')`, `\'NOW()'`).
- **Číselné validátory** přijmou jen desetinný zápis (ne nekonečno, NaN ani exponent); kontroly data
  ověřují kalendář (den podle měsíce a přestupného roku); `is_email` má vlastní ukotvený vzor a mez
  254 znaků; celočíselné typy `UNSIGNED` přijmou nulu (dřív ji odmítaly).
- **Vzorový web s databází** escapuje hodnoty z databáze ve všech šablonách; zápisy jdou jen přes POST
  s tokenem.
- **Nasazení**: vývojový compose stack zveřejňuje porty (web, databáze, Mailpit) jen na `127.0.0.1`
  (`PWE_BIND_ADDR`); `.htaccess` nového webu povoluje jen veřejné cesty (dřív seznam zakázaných přípon);
  největší tělo requestu je u nového webu 1 MB (dřív 100 MB), ve vývojovém stacku a vzorových nasazeních
  Kubernetes 10 MB (`PWE_MAX_BODY`, `client_max_body_size`).
- **SMTP**: certifikát serveru se ověřuje (`ssl_verify`), přihlášení bez TLS jde odmítnout
  (`auth_require_tls`), fronta e-mailů se posílá pod zámkem (dva souběžné běhy neodešlou tutéž zprávu).

**Opravy zabezpečení — nízká závažnost (zpevnění):**

- **Log**: záznam je vždy jeden řádek (konce řádků a řídicí znaky z requestu se escapují), hodnoty
  citlivých parametrů (`pass`, `pwd`, `heslo`, `secret`, `token`, `csrf`, …; `log.mask_params`) se nahrazují
  `***`, session id se zkracuje, vázané hodnoty SQL jsou v úrovních error a info jen s `log.sql_values => 1`,
  délku záznamu omezuje `log.max_line_length`. Totéž platí pro záznam o změně dat v DAO
  (`INSERT DATA table:…`, úroveň info): sloupec `sid` se zkracuje na prvních 8 znaků a sloupce pojmenované
  jako heslo nebo token (`pass`, `pwd`, `heslo`, `secret`, `token`, `log.mask_params`) se píšou jako `***` —
  dřív byl v logu celý identifikátor session i otisk hesla (`Libs::MyDBI::DAO::logColumn`).
- Po `FCGI_DAEMONIZE` engine nenechává `umask 0` (soubory logu a session už nevznikají zapisovatelné všem).
- Parametr requestu `opt` už ukládání session neřídí.
- `pwe.assets_dir` se porovnává po celých adresářích (ne jako předpona řetězce) a cesta se před
  porovnáním normalizuje; `pwe.static_deny_status => 404` sjednotí odpověď na zakázanou cestu s neexistujícím
  souborem (výchozí zůstává 401).
- `$VALIDATE->escape_jsinjection` (a pravidlo `replace`, které ji používá) escapuje i uvozovky a apostrof;
  vzory vestavěných validátorů jsou ukotvené `\A…\z` (nepřijmou koncový nový řádek).
- Trasování DBI je vypnuté i v konfiguracích vzorového webu (`loglevel => 0`; generátor ho vypíná od 2.2.0).
- Název entity předaný `Libs::Entities` musí být identifikátor; přílohy fronty e-mailů se rozbalují do
  soukromého dočasného adresáře (práva 0700) mimo adresáře servírované webem.
- Inline šablony (`$WEB->genTmpl` s textem místo souboru) jdou zbavit bloků `[% PERL %]`
  (`tmpl.evalperl_inline => 0`); `templates/DumpData.tmpl` mimo vývojový režim nevypíše nic.
- Dočasné soubory uploadu jdou do soukromého adresáře webu (`pwe.cgi_tmpdirectory`, podadresář `cgitemp/`
  s právy 0700); hodnota, která leží v cestě servírované webem nebo obsahuje `..`, se odmítne.

**Odstraněno:**

- **Entita `Entities::DBTable`, tabulka `dbtable`** a klíče `http.dbtable_cleanup_every`
  a `http.dbtable_expire_days` — služba `Services::DBTable` si nic neukládá (viz „Změny chování“). Ze služby
  zmizely metody `cleanupExpired` a `decodeConditions`.
- **Stránka `pweCreator`** (generátor kódu v prohlížeči) včetně testu `t/18-pwecreator.t`, zmínek
  v dokumentaci a výchozí hodnoty `pwe.core_pages`. Kostry modulů vytváří `make module`
  (`tools/new-module.pl`) z kanonických šablon `tools/templates/{page,service,site,entity}.tmpl`
  (dřív `Pages/pweCreator/*.tmpl`); úplné kostry pro ruční založení jsou v `docs/04`, `07`, `08` a `09`
  a jejich shodu se šablonami hlídá `t/29-tools-security.t`. Web, který má `pweCreator`
  v `pwe.core_pages`, položku smaže (`make check` na ni upozorní; stránka vrací 404).
- **Šablony `templates/HttpHeader*.tmpl`** — hlavičky sestavuje `Libs::Web::printHttpHeader`. Vlastní
  `templates/HttpHeader<Typ>.tmpl` webu platí dál (určuje stav, typ obsahu a cache); session cookie
  s novými atributy a bezpečnostní hlavičky doplní engine sám a řádek `Set-Cookie` session ze šablony
  nahradí.
- **Moose** (`libmoose-perl`) z image `pwe-base` — engine ho nepoužívá. Web, který ho potřebuje, si ho
  přidá ve svém `Dockerfile`.
- **Parametr requestu `opt`** (vypnutí ukládání session pro jeden request).
- `pwe.cgi_maxopentries` nemá účinek (klíč zůstává jen kvůli starším konfiguracím).

**Nové funkce — stránky a request:**

- **Atributy stránky**: `$self->{'method'}->{<akce>} = ['POST']` (jiná metoda → 405 s hlavičkou `Allow`),
  `$self->{'csrf'}->{<akce>} = 0|1` (výjimka z kontroly tokenu, nebo její vynucení),
  `$self->{'internal'}->{<akce>} = 1` (akce jen pro vnitřní volání, z URL 404). Pořadí kontrol před akcí:
  `internal` (404) → metoda (405) → práva (host 401, přihlášený bez práva 403) → CSRF (403) → validace.
  Popis v `docs/04-stranky.md`.
- **Metody HTTP**: `http.allowed_methods` (jiná metoda → 405), `HEAD` vrací hlavičky bez těla, `OPTIONS`
  odpoví 204 s hlavičkou `Allow`.
- **Chybové stavy**: `errorPage::status` pro libovolný kód 400–599 s texty pro 400, 401, 403, 404, 405, 429,
  500 a 503 a volitelnými hlavičkami (`Allow`, `Retry-After`); akce smí vrátit kterýkoli kód 400–599.
- **`pwe.strict_validation`**: chyba deklarativní validace u akce bez atributu `error` končí kódem 400
  (bez klíče se akce zavolá s polem chyb jako dřív). **`pwe.utf8_check`**: request s neplatným UTF-8
  v názvu nebo hodnotě parametru končí kódem 400.
- **Sonda `/healthz`** (`pwe.health_path`): `200 ok`, při nedostupné databázi `503 unavailable` (ověřuje
  každé spojení poolu); bez session, cookie a záznamu v logu, funguje i pro `HEAD`.
- **Id requestu** v každém záznamu logu (`[pid:id]`); engine převezme hlavičku `X-Request-Id` od webserveru
  (`fastcgi_param HTTP_X_REQUEST_ID $request_id;`), jinak si id vytvoří (`$LOG->getRequestId()`).
- **Lehký režim statických souborů** (`pwe.static_session => 0`): statický soubor, zakázanou cestu a 404
  mimo stránky engine obslouží bez session, služeb a vzhledu a bez `Set-Cookie`.

**Nové funkce — API:**

- **`$WEB`**: `redirect($url, %opt)` (jen místní adresa nebo host webu, `external => 1` pro cizí cíl; po
  requestu jinou metodou než GET/HEAD stav 303), `isLocalUrl`, `url(%parametry)`, `absUrl`, `setMeta` /
  `getMeta` a šablona `templates/meta.html` (title, description, canonical, robots, Open Graph),
  `getMessenger`, `setSessionCookie($on)`, `isOutputStarted()`, `isDevelopment()`; bezpečnostní hlavičky
  každé odpovědi (`http.security_headers`); typ odpovědi AJAX jde změnit (`http.ajax_content_type`).
- **Šablony**: `templates/csrf.html` (skryté pole s tokenem), proměnné `csrf_token` a `lang_code`
  (`http.lang_codes`), filtry `js`, `json`, `attr` a `niceprice`.
- **`$USER`**: `csrfToken`, `checkCsrfToken`, `genToken`, `genTokenUrl` (náhodné tokeny z `/dev/urandom`),
  `isHttps`, `isNewSid`, `destroySession`, `maskSid`, `markMessenger` / `isStaleMessenger`;
  `saveUploadFile` má pátý argument `{ ext, max_size, max_files, rename }` a chyby `error_file_type`,
  `error_file_size`, `error_file_count`.
- **`$VALIDATE`**: `secure_compare` (porovnání v konstantním čase), `is_same`, `is_local_url`, `is_utf8`,
  `escape_html`, `escape_js`.
- **`$DBI`**: `sessionLock($dbid, $name, $wait)` / `sessionUnlock` (zámek vázaný na databázové spojení, pro
  úlohy z cronu), `endRequest()`; volitelný zápis vázaných hodnot do logu (`log.sql_values`).
- **`$LOG`**: `setRequestId`, `getRequestId`, `mask($nazev, $hodnota)`.
- **Služby**: `Services::Session::regenerateSid` a `destroySession`, úklid expirovaných řádků tabulky
  `session` (`http.session_cleanup_every`); `Services::Email::sendAllEmail(limit => N)`, stav `E` hned pro
  zprávu, kterou odeslat nejde nikdy; `Libs::Send` — `ssl_verify`, `ssl_ca_file`, `auth_require_tls`,
  `splitAddressList`; `Libs::Pics::new(%opt)` (`types`, `limits`, cesty k nástrojům); entita `MailQueue` má
  i anglické texty (`rb_EN.tmpl`).
- **`pwe.js`**: `pweCsrfToken()`, `pweAjaxHeaders()`, `pweAjaxUrl()`, `pweIsLocalUrl()`; AJAX požadavky a
  `AjaxFormAppender` posílají token samy (hlavička `X-CSRF-Token`, pole `csrf_token`), a to jen na adresu
  vlastního webu.

**Výkon:**

- soubor opts se zapisuje, jen když se data změnila; nové sid soubor ani řádek session nehledá;
- resource bundle se v jednom renderu vyhodnotí jednou; inline šablony se kompilují jednou na proces;
- **cache resource bundlů**: soubory `rb*.tmpl` jen se statickými texty (`[% SET rb.klic = "text" %]` bez
  proměnných) se vyhodnotí jednou za proces a rendery dostávají kopii — dřív se u každé HTML stránky
  zpracovávaly dvakrát (hlavička a tělo). Seznam, ve kterém některý soubor používá proměnné renderu
  (`"Chyba $status"`), podmínky nebo jiné direktivy, se vyhodnocuje při každém renderu jako dřív, takže se
  výstup šablon nemění; změnu souboru engine pozná sám. Vypnutí: `pwe.rb_cache => 0`. Šablona
  `templates/resource_bundle.tmpl` volá `pwe.rb_load(rb, rb_list)`; web s vlastní starší kopií šablony cache
  nepoužívá, dokud si ji neupraví;
- **spojení poolu se otevírají až při použití**: při startu se otevře jen sdílené spojení (pool 0), dalších
  nejvýš `db_pool` spojení až ve chvíli, kdy je entity potřebují, a pak zůstávají otevřená do konce procesu.
  Proces, který entity nepoužívá, drží jedno spojení místo `db_pool + 1` (generátor dává `db_pool => 3`,
  tedy 4 spojení na proces). Viz „Změny chování“; všechna spojení při startu vrací `db_pool_lazy => 0`;
- upload se kopíruje po 64 kB (dřív po 1 kB); statické soubory bez session (`pwe.static_session => 0`).

**Zjednodušení — společný základ loaderů** (2026-12-13; API enginu ani kontrakt stránek, služeb, vzhledů
a entit se nemění, popis v `docs/19-engine-internals.md`, oddíl „Loadery“):

- **`Libs::Loader`** (`Libs/Loader.pm`) je společný předek `Libs::Pages`, `Libs::Sites`, `Libs::Services`
  a `Libs::Entities`. Drží to, co měly čtyři loadery ve čtyřech kopiích: hledání modulů ve dvou kořenech
  (`findModules`), kontrolu názvu, načtení souboru a konstruktor (`loadModule`), předání závislostí
  `Service_X` / `Site_X` (`injectModules`), `autostart`, volání metody s odchycením pádu
  (`callModuleMethod`), odregistrování a dotazy na registr. Potomek dodává popis typu, argumenty
  konstruktoru a to, čím se typ liší (stránka se po pádu načítá znovu, entita vzniká přes
  `createEntityObject` a pro neznámý název vrací `{}`).
- **Všechny dosavadní metody loaderů zůstaly** pod stejným jménem, se stejnou signaturou a návratovou
  hodnotou (`loadPage`, `callServiceMethod`, `isExistSite`, `getEntityObject`, …) — jsou to obálky nad
  obecnými metodami. Texty, úrovně i **balíček** záznamů v logu se nemění (`Libs::Pages:<řádek> :: …`, ne
  `Libs::Loader`), takže filtry `log.filter_list` a `log.exclude_list` platí jako dřív; liší se jen čísla
  řádků. Při běžném requestu se dál nic nenačítá ani neprochází.
- **`Libs::Pages`: společná kostra kontrol `exist`, `validate` a `unique`** — rozklad zápisu parametru
  a výběr neprázdných hodnot (`filledParam`), zápis chyby a záznam do logu (`invalidParam`), validace
  metodou sloupce entity (`validateByEntity`) a průchod vnořenými hashi (`checkNested`, i pro `defined`).
  Klíče chyb, texty logu ani volání entit se nemění.
- **Čtyři drobné rozdíly proti dřívějšímu chování** (žádný nemění kontrakt):
  - vzhled dostává závislosti `Service_X` a `Site_X` **v abecedním pořadí** názvů metod (dřív v pořadí
    hashe, tedy při každém startu jinak; stránky a služby je abecedně dostávaly už dřív);
  - vnořené hashe atributů `defined`, `exist`, `validate` a `unique` se procházejí **v abecedním pořadí
    klíčů** (dřív v pořadí hashe) — pořadí klíčů chyb předaných chybové metodě je tak při více vnořených
    hashích stálé;
  - vnitřní metody `registerService` a `registerSite` loaderů vracejí 1/0 podle toho, zda modul zůstal
    načtený (dřív při úspěchu neurčenou hodnotu);
  - text chyby Perlu při nepodařeném `require` nebo konstruktoru modulu jmenuje soubor `Libs/Loader.pm`
    (dřív soubor konkrétního loaderu); následující řádek `… failed to load <modul>`, resp.
    `… failed construction of <modul> [ FAILED ]` je beze změny.
- Cena: obsluha requestu je v měřené části loaderů (hooky pěti služeb a dvou vzhledů, dispatch
  s validací) o zhruba 5 µs pomalejší (65 proti 60 µs) — záznam měření času jde přes metodu potomka,
  aby nesl jeho balíček.

**Oprava — stránka `css` a SCSS s diakritikou** (2026-12-13; nalezeno při zkoušce se skutečnou binárkou
`sass`, do té doby testovanou jen s náhradním skriptem):

- **Zdroj SCSS s diakritikou (stačil komentář) nešel přeložit.** Proces enginu nemá nastavené locale —
  image ho nenastavuje a request FastCGI žádné nenese — a Ruby Sass pak čte zdroj jako US-ASCII: překlad
  končil chybou `Invalid US-ASCII character`, stránka `css` vracela 500, nebo (existoval-li starší výstup)
  dál posílala neaktuální CSS a změna zdroje se neprojevila; v logu jen `[E] … css: scss compiler failed`.
  Překladač teď dostává `LC_ALL=C.UTF-8`, když proces locale nemá nebo má `C`/`POSIX`; locale s jinou
  znakovou sadou se nemění. Platí pro každý příkaz v `css.scss_bin`, `conf/web.conf` se měnit nemusí.
  Regresní test v `31-web-security.t` pouští i skutečný `/usr/bin/sass` (import, mixin, text s diakritikou).

**Zpevnění — id session, hlavičky CSP a HSTS, uživatel procesu v image** (2026-12-13; všechno se zapíná
konfigurací nebo novou šablonou — web, který klíče nemá a `Dockerfile` nemění, se chová jako dosud):

- **Přísný režim session `pwe.session_strict`** (engine 0, generátor 1). Engine přijme id session
  z cookie jen tehdy, když k němu má uložený stav: u webu bez databáze soubor opts, u `Services::Session`
  řádek tabulky `session`. Id správného tvaru, které nikdy nevydal, nahradí novým — útočník oběti
  nevnutí vymyšlené id a vymyšlená id nezakládají session. Web bez databáze kvůli tomu zapisuje soubor
  opts už při odeslání cookie novému návštěvníkovi (`Libs::User::registerSid`, volá ho
  `printHttpHeader`; odpověď bez cookie soubor nezakládá) — nech zapnuté `pwe.expire_opts_time`.
  U DB session nepřibyl žádný dotaz. **Po zapnutí na běžícím webu** dostane návštěvník, který nemá
  uložený stav, jednou nové id; výměnu id po přihlášení (`regenerate`) režim nenahrazuje. Nové metody
  `Libs::User::strictSession()` a `registerSid()`.
- **Hlavičky `Content-Security-Policy` a `Strict-Transport-Security` z konfigurace:** `http.csp`,
  `http.csp_report_only` (politika jen hlásí, hlavička `-Report-Only`) a `http.hsts` (posílá se jen
  v odpovědi přes HTTPS). Výchozí hodnota enginu je neposílat nic. Generátor zapisuje HSTS na rok
  a politiku jen pro zdroje z vlastního webu (`'unsafe-inline'` u skriptů a stylů kvůli AJAX odkazům
  a `AjaxFormAppender`) — **web, který bere skript, styl, písmo, obrázek nebo rámec odjinud, zdroj do
  politiky doplní** ([`docs/11`](docs/11-uzivatele-a-prava.md#content-security-policy-a-hsts)).
  Hlavičku, kterou už nese `http.security_headers` nebo volba `headers`, engine nezdvojuje; jedna akce
  smí politiku přepsat nebo vypnout (`headers => { 'Content-Security-Policy' => … | undef }`).
- **Proces image webu neběží jako root.** Šablona `Dockerfile` webu končí instrukcí `USER 10001:10001`
  a při sestavení tomuto uživateli předá jen `ramdisk`, `sessions`, `uploadfile` a `log`; kód enginu,
  kód webu ani `conf/` proces přepsat nemůže. Platí i pro image vzorových webů `pwe-example-*`;
  závislostní image (`pwe-base`, `pwe-<profil>`, `pwe-debugger`) běží dál jako root kvůli vývojovému
  stacku a nástrojům nad pracovní kopií. **Co zkontrolovat při převzetí nové šablony:** svazek založený
  dřívějším image patří rootovi (jednou `chown -R 10001:10001`), `tmpfs` přes pracovní adresář potřebuje
  `uid=10001,gid=10001`, profil už nejde přepnout za běhu (`-e PWE_PROFILE=…` — `conf/` procesu nepatří)
  a stránka `css` v režimu `scss` neuloží výstup do `static/`
  ([`docs/17`](docs/17-nasazeni.md#uživatel-procesu-v-image)). `Dockerfile` ze starší šablony funguje
  dál jako root a `make check` na to upozorní (`WARN image webu bezi jako root: …`). Vzorové hodnoty
  Kubernetes mají u kontejnerů z image PWE `runAsNonRoot: true` (image bez `USER` kubelet nespustí).
- `make images-check`: image vzorového webu musí běžet pod `10001:10001` a nesmět zapsat do kódu enginu,
  webu ani `conf/`; závislostní image musí běžet jako root; běh s `--read-only` dostává `tmpfs`
  s vlastníkem `uid=10001,gid=10001`.
- Testy: nový `36-hardening.t` (přísný režim session se soubory i s DB session, hlavičky CSP a HSTS),
  rozšířené `14-tools.t` (šablona `Dockerfile`, varování `make check`), `21-image-tools.t` (kouřové
  kontroly uživatele), `22-k8s-tool.t` (`runAsNonRoot` ve vzorových hodnotách) a `29-tools-security.t`
  (nové klíče generátoru).
- **Ověřeno ve skutečném prohlížeči** (headless Chromium 160, Playwright 1.66): vzorové weby `example.web`
  a `example-db.web` a web z tutoriálu s politikou generátoru — stránky, AJAX odkazy a formuláře
  `pwe.js` (token v hlavičce i v těle, chybové stavy v messengeru, `AjaxRedirect`), řazení a stránkování
  tabulek `DBTable` bez načtení stránky, formulář v obsahu vyměněném AJAXem, rámec stránky `responsive`;
  žádné porušení CSP ani chyba JavaScriptu. Ověřen i úklid staré cookie s atributem `domain`
  (`http.cookie_legacy_cleanup`) a odmítnutí cizího id session.

**Dokumentace — tutoriál `docs/12`** (2026-12-13): web Úkolníček byl podle textu znovu postaven nad
enginem 3.0.0 a prošel kroky z kapitoly 9 proti běžícímu stacku s MariaDB i PostgreSQL (75 kontrol,
v logu žádné `[E]`). Opraveno: akce `default`, `add`, `toggle` a `error` stránky `ukoly` a akce `default`
úvodní stránky končí příkazem `return` (zlaté pravidlo 10; dosud vracely hodnotu posledního příkazu),
sekce `web` odpovídá výstupu generátoru (`email_admin` s adresou, která projde `is_email`). V `docs/18`
opravena poznámka o úrovni validačních chyb v logu (`[W]`, ne `[E]`).

**Nástroje, generátor, vzorové weby, nasazení:**

- **`make new`** zakládá web s bezpečnými výchozími hodnotami: `pwe.development => 0`, upload vypnutý
  (`cgi_disableupload => 1`, tělo requestu 1 MB), `http.csrf_check => 1`, `pwe.strict_validation => 1`,
  `pwe.utf8_check => 1`, `pwe.static_session => 0`, `http.allowed_methods` jen `GET HEAD POST OPTIONS`,
  atributy cookie a bezpečnostní hlavičky vypsané v `conf/web.conf`, `tmpl.evalperl_inline => 0`, SMTP
  s `auth_require_tls => 1`, `pwe.require_core => ">=3.0"`, vlastní `.gitignore`, `.htaccess` jen s veřejnými cestami; šablony vzhledu
  escapují výstup a vkládají `templates/meta.html` (z ní bere token `pwe.js`). Nový web
  s databází má v `conf/<profil>.dbversion` jediný krok (tabulka `session`); tabulka `dbtable` se nezakládá
  a z entit enginu si bere jen `Session` (`pwe.core_entities`). `--examples` zapne ukázkové stránky, upload a výpis `uploadfile/`.
- **Stránky dokumentace pro vývojáře** (`make new … --examples`, ve vzorových webech položka menu
  „Dokumentace“): rozcestník `docs` a témata `docPage`, `docValidation`, `docTemplates`, `docForms`, `docAjax`,
  `docMessages`, `docSite`, `docServices`, ve webu s databází navíc `docDao`, `docEntity`, `docDBTable`
  a `docSession`. Každá stránka ukazuje zdrojový kód vedle živého výsledku: služba `Services::DocSource`
  čte úseky mezi značkami `# doc:begin nazev` a `# doc:end nazev` (v šabloně `[% # doc:begin nazev %]`)
  ze skutečných souborů webu (jen `Pages|Services|Sites|Entities/<Modul>/<soubor>.pm|html|tmpl`, cesty
  nikdy z requestu) a šablony `Services/DocSource/source.html` a `example.html` je tisknou. Web s databází
  dostane i službu `Services/DocNotes`, entitu `Entities/DocNote` a kroky migrace s tabulkami `doc_peaks`
  (14 řádků ukázkových dat) a `doc_notes` (nový web: MariaDB a MySQL kroky 3–5, PostgreSQL 4–7). Zdroj
  stránek je `tools/templates/examples/{common,db}`; generátor soubory kopíruje beze změny (texty
  `rb*.tmpl` podle `--lang`). Do vlastního webu stránky nepatří — před provozem smaž `Pages/docs`,
  `Pages/doc*`, `Services/Doc*`, `Entities/DocNote`, položku menu a `rb.menu_docs` (generátor to vypíše).
- **`make module`**: kostry z `tools/templates/`, názvy ve volbách smějí být jen identifikátory.
- **`make check`** navíc hlásí vypnutý nebo chybějící `http.csrf_check`, vypnutý `http.cookie_httponly`,
  formulář `method="post"` bez tokenu (soubor a řádek), zapnutý `pwe.development` a ukázkovou stránku
  `formExamples`; informuje o vzhledu bez `templates/meta.html`.
- **`make cgi`** s metodou POST potřebuje cookie session a `csrf_token` (popis v záhlaví
  `tools/pwe-cgi.sh`); `tools/smtp-test.pl` vypisuje nastavení TLS a varuje na přihlášení bez TLS
  a na vypnuté ověření certifikátu.
- **Vývojový stack**: porty jen na `127.0.0.1` (`PWE_BIND_ADDR`), `PWE_MAX_BODY` (výchozí `10m`), nginx
  nabízí soubory z `/uploadfile/` kromě obrázků ke stažení; společné proměnné stacku už nepřepisují
  nastavení webu (`pwe.assets_dir`, `upload_dir`, `assets_browse_dir`, `opts_dir`, `save_opt_to`) — platí
  `conf/web.conf`.
- **Kubernetes** (vzorová `kubernetes/values-example-*.yml`): nginx má `client_max_body_size 10m`, sondy
  `httpGet /healthz` (odpovídá na ně sám nginx), předává enginu `HTTPS` podle `X-Forwarded-Proto` a soubory
  z `/uploadfile/` kromě obrázků nabízí ke stažení.
- **Vzorové weby** (`example.web`, `example-db.web`) odpovídají výstupu nového generátoru: CSRF zapnuté,
  zápisy `dbTableExamples` (`create`, `toggle`) jen přes POST a s přesměrováním 303, upload v ukázce jen pro
  přihlášeného (ve vývojovém režimu pro kohokoli). `example-db.web` má nové kroky migrace (MariaDB a MySQL
  4–5, PostgreSQL 16–17; pro stránky dokumentace 6–8, resp. 18–21). Oba weby mají stránky dokumentace
  shodné se zdrojem v `tools/templates/examples/` (hlídá `t/33-example-docs.t`).
- Bloky `KOMODO` sdílených modulů enginu odkazují na existující třídu `Libs::MyDBI` (dřív `Libs::DBI`).

**Změny chování — co zkontrolovat při přechodu z 2.x:**

Kde jde původní chování vrátit konfigurací, je klíč uveden; „nelze“ znamená, že jde o opravu bez přepínače.

- **Zápis bez `commit` se na konci requestu zahodí** (dřív zůstal v otevřené transakci a potvrdil ho
  nejbližší `commit` na témže spojení). Po nasazení hledej v logu `Uncommitted write rolled back`; do akcí
  doplň `$DBI->commit`. Nelze vrátit.
- **Session cookie**: nově `HttpOnly`, `SameSite=Lax`, při HTTPS `Secure`, bez `Domain`. Vrátit lze po
  částech: `http.cookie_httponly => 0`, `http.cookie_samesite => ""`, `http.cookie_secure => 0`,
  `http.cookie_domain => "host"` (doména z hlavičky `Host` jako dřív). Web za proxy, která ukončuje TLS,
  musí enginu předat `HTTPS` (`fastcgi_param HTTPS on;`), jinak cookie `Secure` nedostane a absolutní odkazy
  mají schéma `http`. Web na více subdoménách potřebuje `http.cookie_domain`. Starou cookie s doménou
  engine při přechodu jednou smaže (`http.cookie_legacy_cleanup`). Odpovědi typů CSS, JavaScript, font,
  obrázek a statický soubor cookie neposílají vůbec.
- **Přihlášený uživatel bez práva na akci dostane 403** (dřív 401); host dál 401. Vlastní `errorPage` webu
  bez metody `status` vykreslí 403 metodou `e401` a ostatní nové kódy (405, 429, 503, …) metodou `e500`;
  stav odpovědi a hlavičky (`Allow`) doplní engine.
- **Metody HTTP**: jiná metoda než z `http.allowed_methods` → 405 (bez klíče engine přijímá
  `GET HEAD POST PUT PATCH DELETE OPTIONS`); `HEAD` vrací jen hlavičky, `OPTIONS` 204.
- **Přesměrování** `printHttpHeader('type' => 'redirect', …)` má výchozí stav 302 (šablona
  `HttpHeaderRedirect.tmpl` posílala 301); trvalé přesměrování vyžaduje výslovný stav (`status => 301`).
  Hodnoty hlaviček se čistí — konec řádku v cíli přesměrování nebo názvu souboru už neprojde.
- **Deklarativní validace platí pro všechny hodnoty parametru** — request, který dřív prošel jen díky
  prázdné první hodnotě, teď skončí chybou validace. Nelze vrátit.
- **`escape_jsinjection` a pravidlo `replace`** escapují i `"` a `'`: hodnota uložená takto do databáze
  a tištěná znovu přes `| html` se escapuje dvakrát. Nelze vrátit — escapuj až na výstupu.
- **Přísnější validátory**: čísla jen v desetinném zápisu (ne `1e5`, `inf`, `nan`), data musí existovat
  v kalendáři (`2023-02-29` neprojde), e-mail nejvýš 254 znaků, vzory ukotvené `\A…\z` (hodnota s koncovým
  novým řádkem neprojde). Naopak nula je nově platná hodnota celočíselných typů `UNSIGNED`.
- **Chyba po zahájení výstupu**: vrátí-li akce kód 4xx/5xx nebo spadne až po `$WEB->print*`, chybová stránka
  se k odpovědi **nepřipojí** (klient dostane zkrácenou odpověď, v logu
  `[E] … Response already started …`). Chybový kód vracej před prvním výstupem. Chybová stránka také
  nezobrazí ani nespotřebuje messenger, který zbyl z dřívějšího requestu.
- **`errorPage::cgi_error` a jiné akce s atributem `internal`** nejdou zavolat z URL (404).
- **Pád metody služby nebo vzhledu** nevymění instanci (stav uložený v objektu služby zůstává); znovu se
  načítá jen stránka.
- **Opts (souborové session)**: parametr `opt` engine nečte; soubor vzniká až s prvními daty;
  `$USER->getLastParam` vrací výchozí hodnotu, dokud web nemá `pwe.opts_save_last => 1`;
  `pwe.expire_opts_time` se nově **dodržuje** — starší generátor zapisoval `48`, soubory starší 48 hodin se
  tedy smažou (`0` nebo chybějící klíč = bez expirace); úklid řídí `pwe.opts_cleanup_every` (`0` = vypnuto).
- **Session id** z prohlížeče se přijme jen v přesném tvaru; cookie jiného tvaru se zahodí a návštěvník
  dostane novou session.
- **Log**: řádek má nově tvar `[čas] ip [pid:id requestu] [úroveň] Balíček:řádek :: text` (přibylo
  `[pid:id]`), text je vždy jeden řádek s escapovanými řídicími znaky a maskovanými hodnotami — uprav
  případné parsery logu. Vázané hodnoty SQL v úrovních error a info vrátí `log.sql_values => 1`, proměnné
  prostředí v e-mailu s hlášením chyby `log.error_report_env_allow`.
- **`saveUploadFile`** mění jméno souboru (očištění) a odmítá spustitelné přípony a skryté soubory
  (`error_file_type`); další zakázané přípony určuje `pwe.upload_deny_ext`, povolit je smí jen volající
  volbou `ext`. Ukládej jméno, které metoda vrátila, ne jméno od klienta.
- **`systemPage`**: skryté soubory → 404; HTML, SVG, XML a JavaScript z `pwe.upload_dir` (nebo z adresářů
  v `pwe.assets_untrusted_dir`) se posílají jako příloha. Prázdná hodnota `pwe.assets_untrusted_dir => ""`
  kontrolu vypne — jen pro web, kam smí nahrávat pouze důvěryhodní uživatelé.
- **`Libs::Pics`** odmítne soubor, který není podle obsahu `jpeg png gif webp bmp tiff` (dřív cokoli, co
  ImageMagick přečte — i SVG a PDF); jiné typy povolí `Libs::Pics->new(types => […])`, `types => undef`
  kontrolu vypne. Volby `convert` se kontrolují (neplatná hodnota = chyba, ne příkaz).
- **`Libs::Send`**: certifikát SMTP serveru se ověřuje — server s vlastním certifikátem potřebuje
  `ssl_ca_file`, testovací `ssl_verify => 0`; s `auth_require_tls => 1` (zapisuje generátor, výchozí
  enginu 0) se přihlášení bez `ssl`/`starttls` odmítne. Fronta e-mailů: souběžný běh `sendAllEmail` se
  přeskočí, neodeslatelná zpráva dostane stav `E` hned.
- **`Services::DBTable`**: neplatný sloupec řazení se ignoruje (použije se výchozí), počet řádků na stránku
  z requestu je nejvýš `http.dbtable_maxrow_max` (výchozí 200).
- **`Services::DBTable` bez ukládání — web, který službu používá, zkontroluj celý.** Nelze vrátit.
  - **Id tabulky** (`$table->{id}`, parametr `tableid`) už není číslo řádku: je to název tabulky z volby
    `name` (jen znaky `A-Z a-z 0-9 _ . -`, jinak `t` a 16 znaků otisku názvu; bez názvu `table`). Pravidlo
    stránky pro `tableid` proto změň z čísla na název (`qr/\Atasks-list\z/`) a více tabulkám na jedné
    stránce dej různé názvy.
  - **Filtr stránky** (parametry, ze kterých stránka skládá `query` a `conditions`) si služba nepamatuje:
    předej ho volbou `appendurl` (`appendurl => "min=$min"`), aby ho odkazy řazení a stránkování nesly dál,
    a při každém volání ho čti z requestu. Podmíněné `reset => 1` „přišel nový filtr“ odstraň — s filtrem
    v odkazech by každá strana skončila na první.
  - **Vlastní odkazy a šablony** musí nést celý stav: místo `tableid=[% table.id %]` vlož
    `[% table.pagestate %]` (odkazy stránkování; obsahuje `tableid`, řazení a počet řádků) nebo
    `[% table.orderstate %]` (odkazy řazení; `tableid` a počet řádků). Odkaz jen s `tableid` a `gopage`
    funguje, ale vrátí výchozí řazení. Šablony služby (`pagination.html`, `pager.html`, `orderby.html`) to
    dělají samy; vlastní kopie ve webu uprav podle nich.
  - **Cíl odkazů**: bez voleb `page` a `func` vedou odkazy tabulky na akci aktuálního requestu (dřív na
    akci, která tabulku zobrazila poprvé). Když tabulku vykresluje i jiná akce (zpracování formuláře, AJAX),
    předej `page` a `func` výslovně — jinak by řazení a stránkování volalo tu druhou akci.
  - **Mezi requesty nic nezůstává**: adresa bez parametrů tabulky znamená výchozí nastavení stránky (dřív
    se tabulka otevřela tam, kde ji návštěvník opustil). `genTableOptions` vrací obyčejný objekt
    `Services::DBTable::Options` (hodnoty mají stejnojmenné metody; `conditions` je pole, ne JSON; žádné
    `flush`/`commit`, `sid`, `created`, `updated`). `resetTableOptions` nedělá nic a vrací 0,
    `existTableOptions` říká, jestli request nese stav tabulky, `getTableOptions` vrací prázdný objekt.
  - **Schéma a konfigurace**: tabulku `dbtable` zruš krokem migrace `DROP TABLE IF EXISTS dbtable;` —
    až ve chvíli, kdy nad databází neběží žádný proces se starší verzí enginu (ten do ní zapisuje). Klíče
    `http.dbtable_cleanup_every` a `http.dbtable_expire_days` smaž (engine je nečte), `DBTable` v
    `pwe.core_entities` je bez účinku (entita v enginu není; `make check` na položku upozorní varováním). Vzorový web `example-db.web` má krok se
    zrušením tabulky jako poslední (MariaDB/MySQL 9, PostgreSQL 22).
- **Spojení poolu až při použití** (`dbi.<dbid>.db_pool_lazy`, výchozí 1). Start otevírá jen spojení 0;
  nedostupná databáze se tedy při startu pozná stejně jako dřív, ale vyčerpaný limit spojení serveru
  (`max_connections`) se projeví až za provozu: entita dostane sdílené spojení 0 (v logu chyba připojení
  a varování `MyDBI pool connection is not available`, další pokus nejdřív za 10 s). `getDbIdPoolList`
  a sonda `/healthz` pracují jen s otevřenými spojeními. Dřívější chování (všech `db_pool + 1` spojení při
  startu, start skončí chybou, když se některé neotevře) vrací `db_pool_lazy => 0` v `conf/<profil>.conf`.
- **Chyby vstupu návštěvníka v logu úrovní `[W]`** (`Not-defined input parameter`, `Invalid rule`,
  `Invalid input parameter`) místo `[E]` — nejsou to chyby aplikace. Hlídání logu, které tyto řádky podle
  `[E]` počítalo nebo filtrovalo, uprav; s `log.loglevel => 1` se už nezapisují. Dřívější úroveň vrací
  `log.validation_level => "error"`.
- **Fronta e-mailů** bere zprávy se `started <= NOW()` (dřív `<`): zpráva zařazená v téže sekundě, kdy
  fronta běží, odejde hned, ne až dalším během (MySQL/MariaDB mají čas s rozlišením 1 s).
- **Entity (DAO)**: `flush` s chybou validace nezapíše nic a entitu vrátí do stavu po konstrukci.
- **Entity (DAO): `'NULL'` a `'NOW()'` jsou obyčejné hodnoty.** Kód, který klíčové slovo zapisoval řetězcem,
  uprav: `$E->sloupec('NULL')` → `$E->sloupec(\'NULL')` (nebo `undef`; odkaz je nutný u sloupce
  s výchozí hodnotou, kde `undef` znamená výchozí hodnotu), `'NOW()'` → `\'NOW()'`, stejně
  `\'CURRENT_TIMESTAMP'`. Bez úpravy setter řetězec `'NULL'` u číselného sloupce odmítne (chyba validace,
  `flush` nezapíše nic) a do textového sloupce uloží text `NULL`. Kvůli kompatibilitě zůstává jediná
  výjimka: u sloupců typu datum a čas se řetězce `'NOW()'`, `'CURRENT_TIMESTAMP'` a `'current_timestamp()'`
  dál zapisují jako výraz SQL (text tam daty být nemůže). `\'NULL'` do sloupce `NOT NULL` a odkaz na cokoli
  jiného než čtyři uvedená slova setter odmítne. Automatická časová razítka `created`/`updated` a fronta
  e-mailů fungují beze změny. Nelze vrátit.
- **`pwe.development`** zapíná jen `1`/`true`/`yes`/`on`; `templates/DumpData.tmpl` mimo vývojový režim
  nic nevypíše.
- **Inline šablony**: `tmpl.evalperl_inline` má výchozí hodnotu `tmpl.evalperl` (beze změny); nový web má 0.
- **`pwe.cgi_tmpdirectory`** nově určuje, kam jdou dočasné soubory uploadu (`<web>/ramdisk/cgitemp/`);
  adresář musí být zapisovatelný a nesmí ležet v cestě servírované webem (jinak `[E]` v logu a systémový
  dočasný adresář).
- **Výchozí `pwe.core_pages`** už neobsahuje `pweCreator`; šablony `templates/HttpHeader*.tmpl`
  v enginu nejsou (viz „Odstraněno“).
- **Image**: `pwe-base` bez Moose. **Vývojový stack**: porty jen na `127.0.0.1` (`PWE_BIND_ADDR=0.0.0.0`
  vrátí původní chování), tělo requestu nejvýš 10 MB (`PWE_MAX_BODY`), nastavení webu se bere z
  `conf/web.conf` (dřív `pwe.assets_dir`, `upload_dir`, `assets_browse_dir`, `opts_dir` a `save_opt_to`
  přepisovaly proměnné stacku; web, který na ně spoléhal, si hodnoty zapíše do `conf/web.conf` nebo
  `conf/local.env`). **Kubernetes**: vzorové values
  mají `client_max_body_size 10m` (dřív 100m).
- **Nový web z generátoru** se od webu z 2.x liší výchozími hodnotami výše (`development 0`, upload
  vypnutý, 1 MB, CSRF, `strict_validation`, `utf8_check`, `static_session 0`, čtyři metody HTTP). Existující
  web tyto klíče nemá a chová se podle výchozích hodnot enginu, dokud si je nedoplní.

**Nové klíče konfigurace** (výchozí hodnota enginu → hodnota, kterou zapisuje generátor; úplný popis
v `docs/03-struktura-webu.md`):

- `pwe`: `strict_validation` (0 → 1), `utf8_check` (0 → 1), `health_path` (`/healthz` → `/healthz`),
  `static_session` (1 → 0), `static_deny_status` (401 → nezapisuje), `opts_cleanup_every` (20 → 20),
  `opts_save_last` (0 → 0), `upload_deny_ext` (`[]` → `html htm xhtml svg xml js mjs`),
  `assets_untrusted_dir` (hodnota `upload_dir` → nezapisuje), `rb_cache` (1 → 1). Nově se dodržují `expire_opts_time`
  a `cgi_tmpdirectory`.
- `http`: `csrf_check` (0 → 1), `allowed_methods` (`GET HEAD POST PUT PATCH DELETE OPTIONS` →
  `GET HEAD POST OPTIONS`), `cookie_httponly` (1 → 1), `cookie_samesite` (`Lax` → `Lax`), `cookie_secure`
  (`auto` → `auto`), `cookie_domain` (žádná → `""`), `cookie_legacy_cleanup` (1 → nezapisuje),
  `security_headers` (`X-Content-Type-Options: nosniff`, `X-Frame-Options: SAMEORIGIN`,
  `Referrer-Policy: strict-origin-when-cross-origin`; vlastní hash sadu nahrazuje celou, z prostředí přepsat
  nejde), `lang_codes` (vestavěná tabulka → nezapisuje), `ajax_content_type` (`text/xml; charset=UTF-8` →
  nezapisuje), `base_scheme` (`https` → `https`), `session_cleanup_every` (20 → nezapisuje),
  `dbtable_maxrow_max` (200 → totéž u webu s DB).
- `log`: `mask_params` (`[]`), `max_line_length` (16384), `sql_values` (0), `error_report_env_allow` (`[]`),
  `validation_level` (`warning` → `warning`).
- `dbi.<dbid>` (`conf/<profil>.conf`): `db_pool_lazy` (1 → 1).
- `tmpl`: `evalperl_inline` (hodnota `evalperl` → 0).
- `smtp_<název>`: `auth_require_tls` (0 → 1), `ssl_verify` (1 → 1), `ssl_ca_file` (žádný → `""`).

**Testy:** nové soubory `t/26-user-security.t`, `27-infra-security.t`, `28-db-security.t`,
`29-tools-security.t`, `30-dispatch-security.t`, `31-web-security.t` a `32-engine-followup.t` (regresní testy
oprav výše, včetně běhu přes skutečný FastCGI socket) a `33-example-docs.t` (stránky dokumentace: shoda
zdroj = generátor = vzorové weby, konvence, běh stránek; volitelně proti skutečné databázi s
`PWE_TEST_DOCS_DB=<profil>:<host>`) a `34-resource-bundle-cache.t` (cache resource bundlů);
`t/18-pwecreator.t` zrušen. Společný základ loaderů hlídá `35-loader.t` (dědičnost, nezměněný seznam metod
a signatur, hledání modulů, záznamy v logu, chování po pádu, kostra kontrol `exist` / `validate` / `unique`),
zpevnění z 2026-12-13 `36-hardening.t` (přísný režim session, hlavičky CSP a HSTS). Celá sada má 36 souborů.

**Co zůstává** (podrobně `docs/20-faq.md`, „Známá omezení“): engine nemá omezení počtu pokusů (rate
limiting) a hlavičku `X-Request-Id` do odpovědi nevrací. `Content-Security-Policy` a
`Strict-Transport-Security` posílá jen s klíči `http.csp` a `http.hsts`, cizí id session odmítá jen
s `pwe.session_strict => 1` a pod neprivilegovaným uživatelem běží jen image webu s `Dockerfile` z nové
šablony (oddíl „Zpevnění“ výše, 2026-12-13) — web ze starší verze generátoru tyto klíče ani instrukci
`USER` nemá, dokud si je nedoplní; po přihlášení dál vždy volej `regenerateSid`. Závislostní image
(`pwe-base`, `pwe-<profil>`, `pwe-debugger`) běží jako root.

## 2.2.2 — 2026-11-16

Úpravy sestavení image, pipeline a nasazení do Kubernetes po vydání 2.2.1. Engine (`Libs`, `pwe.fcgi`)
se nemění; `pwe.require_core => ">=2.2"` vyhovuje dál.

- Nástroje pro vývojáře (`tools`) už nejsou součástí image webu (engine je za běhu nepotřebuje) a spolu
  s testy (`t`) přestaly být vstupem image: změna skriptu nebo testu spouští jen workflow Tests, image se
  kvůli ní nesestavují ani nepublikují (výjimkou jsou kouřové kontroly `smoke-images.sh` a `lib/images.sh`,
  brána před publikací). `make k8s-delete` odmítne název dalšího releasu v `ARGS` (obešel by
  pojistku hesel).

- Kubernetes: vzorová nasazení se jmenují podle image (`example-static`, `example-mariadb`, nově i
  `example-mysql` a `example-postgres`; soubory `kubernetes/values-example-*.yml`), takže release i adresa webu
  jsou `pwe-example-<varianta>`. Každé nasazení má vlastní namespace pojmenovaný jako release (dřív společný
  `pwe`); `K8S_NAMESPACE` ho přepíše.
- Kubernetes: nová hodnota `generic.pweMirror` — společná předpona registru pro image třetích stran (nginx,
  databáze). Cluster, který tahá Docker Hub přes proxy cache, ji nastaví jednou pro všechna nasazení
  (`K8S_HELM_ARGS=--set-string generic.pweMirror=<registr>/`); image PWE se berou z `ghcr.io/kukam`.
- `make images` s registrem na Docker Hubu (`PWE_IMAGE_REGISTRY=docker.io/<účet>`): image vzorových webů se
  staví nad právě sestaveným základem (dřív nad tím, co bylo v registru).
- `make check` upozorní i na `Dockerfile` webu, který ještě kopíruje `tools`; `make k8s-logs` snese
  slepené tvary přepínače `-c`.
- `.dockerignore`: do image webu se nedostanou ani úložiště klíčů (`*.jks`, `*.keystore`), soukromé klíče SSH
  (`id_rsa`, `id_dsa`, `id_ecdsa`, `id_ed25519`) a `*.P12`, `*.PFX`.
- Vzorový web `example-db.web`: klíče `dbversion_session_lock` a `dbversion_legacy_lock_wait` v `conf/*.conf`
  (jdou tak přepsat proměnnou prostředí).

## 2.2.1 — 2026-11-16

Opravy jádra enginu (ukončování procesu, FastCGI socket, zámek migrace schématu) a nové uspořádání image.
Kontrakt stránek, API pro weby ani konfigurace webu se nemění — `pwe.require_core => ">=2.2"` vyhovuje dál.
Co má zkontrolovat provozovatel, shrnuje `docs/17-nasazeni.md`, oddíl „Přechod na verzi 2.2.1“.

**Ukončování procesu a FastCGI socket** (`pwe.fcgi`; popis v `docs/17-nasazeni.md`, „Běh procesu enginu“):

- **Oprava: pořádané ukončení na `SIGTERM`.** Handler dřív jen odpojil databázi — i pod rozpracovaným
  requestem — a proces po requestu (nebo po signálu těsně po odeslání odpovědi) neskončil, takže na něj
  orchestrátor čekal až do `SIGKILL`; signál během startu končil chybou
  `Can't call method "getDbidList" on an undefined value`. Nově: nečinný proces skončí hned, rozpracovaný
  request doběhne s funkční databází a klient dostane celou odpověď, naslouchající socket se zavře hned po
  signálu a proces končí kódem 0. Během startu se engine přeruší na bezpečném místě (mezi pokusy o připojení
  k databázi, mezi kroky migrace) a skončí, aniž otevře socket. `SIGUSR1` má stejný účinek jako `SIGTERM`.
  Na Linuxu engine čeká na spojení sám (neblokující socket, probuzení nejpozději po 1 s), takže se signál
  neztratí a nezdrží ho prázdná spojení (TCP sondy). Do logu: `PWE server ukoncen signalem TERM`, při startu
  `Start PWE serveru prerusen signalem TERM`.
- Skutečná chyba čekání na request ukončí engine s kódem 1 a hláškou
  `PWE server konci: cekani na request FastCGI selhalo (…)` (dřív tichý konec s kódem 0).
- **Oprava: `FCGI_SOCKET_PATH` ve tvaru `host:port`** (`127.0.0.1:7779`, `*:7779`). Dřív start skončil chybou
  `Couldn't chmod(127.0.0.1:7779)`; fungovalo jen `:7779` a cesta k unix socketu. Engine za webserverem na
  stejném stroji nebo ve stejném podu tak může poslouchat jen na loopbacku.
- **Oprava a změna chování: práva unix socketu.** Socket měl mít práva 0770, hodnota se ale četla desítkově
  a socket vznikal s právy **1402** — připojit se směli „ostatní“, vlastník a skupina ne. Nově má skutečných
  0770. **Nasazení, kde webserver běží pod jiným uživatelem než engine a není ve skupině jeho procesu, se po
  aktualizaci k socketu nepřipojí** (nginx: `connect() … failed (13: Permission denied)`, 502): dej webserver
  a engine do společné skupiny, nastav `FCGI_SOCKET_PERM` (např. `0666`), nebo přejdi na
  `FCGI_SOCKET_PATH=127.0.0.1:7779`.
- **Změna: `FCGI_SOCKET_PERM` se čte osmičkově** (`0660`, `660`, `0777`), výchozí 0770; jiná hodnota než tři
  až čtyři osmičkové číslice ukončí start chybou. U adresy TCP se nepoužívá. Dřív proměnnou četla knihovna
  `CGI::Fast` jako desítkové číslo — **hodnotu zapsanou desítkově přepiš** (`432` → `0660`, `438` → `0666`,
  `511` → `0777`); `432` a `511` jsou platný osmičkový zápis a daly by jiná práva. Úspěšné otevření socketu
  engine loguje včetně skutečných práv (`FastCGI socket :7779: adresa TCP`, `… unix socket s pravy 0770`).
- Omezení daná knihovnou FastCGI (nemění se): signál ve chvíli, kdy knihovna čte hlavičku právě přijatého
  requestu nebo čeká na další request na spojení drženém webserverem (`fastcgi_keep_conn on`), tento request
  neobslouží. `fastcgi_keep_conn` s enginem nepoužívat — jeden proces obsluhuje jedno spojení.

**Zámek migrace schématu** (`Libs::MyDBI`, `Libs::MyDBI::DRIVER::MySQL`, `Libs::MyDBI::DRIVER::Postgre`; popis
v `docs/03-struktura-webu.md`, „Zámek migrace“, a `docs/17-nasazeni.md`, „Migrace schématu při startu“):

- **Oprava: zámek migrace, který zůstal po pádu procesu.** Když proces skončil uprostřed migrace (`SIGKILL`,
  OOM, výměna podu), zůstal v tabulce `dbversion` nastavený `lockid` a každý další start čekal donekonečna
  (`Dbversion is locked by lockid:N`). Migraci nově chrání **zámek vázaný na databázové spojení**
  (MySQL/MariaDB `GET_LOCK('pwe.dbversion.<databáze>')`, PostgreSQL poradní zámek úrovně session), který
  server uvolní sám, jakmile spojení zanikne. Další start se zotaví bez zásahu: opuštěný `lockid` převezme,
  migraci dokončí a zapíše to do logu (`[E] Dbversion: zamek lockid:N … je opusteny … Prebiram ho`).
- **Oprava: souběžný start.** Tabulku `dbversion` zakládá proces až pod zámkem spojení — dva současně
  startující procesy ji už nezaloží dvakrát a každý krok proběhne právě jednou. Řádek do nové tabulky vkládá
  až po kontrolním čtení o sekundu později (první start nad čistou databází je o tu sekundu delší), aby při
  souběhu se starší verzí enginu nezůstaly v tabulce dva řádky. Proces, který nemá co
  migrovat, na cizí migraci nečeká (leda že si strukturu tabulek čte z databáze — pak počká, aby nenačetl
  rozpracované schéma, a to i na migraci procesu bez zámku spojení) a do sloupce `lockid` vůbec nezapisuje.
- Sloupec `dbversion.lockid` se zapisuje dál kvůli procesům bez zámku spojení: proces se zámkem spojení
  zapisuje číslo záporné, proces bez něj (i starší verze enginu) kladné. Na kladný cizí `lockid` proces čeká,
  dokud migrace postupuje, a převezme ho až po `dbversion_legacy_lock_wait` sekundách beze změny — postupná
  výměna starší verze enginu za novou tak kroky migrace nespustí dvakrát, pokud žádný krok netrvá déle než
  tato doba.
- **Nové klíče v `conf/<profil>.conf`** (sekce `dbi`): `dbversion_session_lock` (výchozí zapnuto i bez klíče;
  `0` = chování starších verzí, nutné za poolerem v režimu transaction pooling a v clusteru s více zapisovacími
  uzly) a `dbversion_legacy_lock_wait` (výchozí 300 s, `0` = cizí zámek nikdy nepřebírat). Generátor webu je
  zapisuje; do staršího webu je potřeba je doplnit, aby šly přepsat přes `PWE_CONF_dbi_db1_*`.
- **Přerušení startu:** nové funkce `Libs::MyDBI::requestStop()` a `stopRequested()`; konstruktor kontroluje
  příznak před každým pokusem o připojení, migrace při čekání na zámek a před každým krokem. Rozběhnutý krok
  se vždy dokončí a zapíše, start pak končí výjimkou `Startup interrupted by termination request`
  (`pwe.fcgi` ji po `SIGTERM` převede na kód 0).
- **Chyby místo tichého pokračování nebo nekonečné smyčky:** selhání zápisu verze po provedeném kroku,
  nečitelná tabulka `dbversion`, soubor migrací, který nejde načíst (`Dbversion: <soubor>: <důvod>`), a zámek
  `lockid`, který se nepodaří získat ani na 20 pokusů, ukončí start chybou. Tabulce bez řádku (pád mezi
  `CREATE TABLE` a `INSERT`) engine pod zámkem spojení řádek doplní. Po převzetí opuštěného zámku chyba
  prvního kroku upozorní, že krok mohl být už dřív částečně proveden (DDL v MySQL/MariaDB není transakční).
- Hláška `Dbversion is locked by lockid:N` (jen bez zámku spojení) se loguje poprvé a pak po 30 s místo každou
  sekundu a radí, jak zámek uvolnit ručně; čekání na zámek spojení se loguje poprvé jako info, opakovaně jako
  error.
- Ovladače: nové metody `sessionLock($name,$timeout)` a `sessionUnlock($name)`. MySQL po dobu držení zámku
  vypíná tichý reconnect ovladače (`mysql_auto_reconnect` — spojení obnovené bez zámku by migrovalo dál
  nechráněné). PostgreSQL pozná serverové spojení sdílené poolerem v režimu transaction pooling (PgBouncer
  `pool_mode = transaction`) a zámek nevezme — start pak chrání jen sloupec `lockid`; je to pojistka, za
  takovým poolerem nastav `dbversion_session_lock => 0` u všech procesů.
- PostgreSQL: tabulku `dbversion`, která leží v jiném schématu, než kde ji hledá kontrola existence (conf
  `schema` neodpovídá `search_path`), engine použije a zapíše `[E]` do logu (start kvůli tomu nespadne). Po
  získání zámku spojení se při vypnutém autocommitu ukončí transakce, ve které se o zámek žádalo — čtení pod
  zámkem vidí aktuální stav i při izolaci REPEATABLE READ.
- Známé omezení z 2.2.0 („zámek migrace zůstane nastavený … handler SIGTERM odpojí databázi i pod
  rozpracovaným požadavkem“) tím přestává platit.

**Nové uspořádání image** (API enginu beze změny; popis v `docs/17-nasazeni.md`, oddíl „Image“):

- **Devět image dvou druhů místo sedmi.** *Závislostní image* `pwe-base` (běhové knihovny), `pwe-mariadb`,
  `pwe-mysql`, `pwe-postgres` (základ + DB ovladač) a `pwe-debugger` (všechny ovladače + ladicí nástroje)
  nesou jen závislosti — kód enginu ani web v nich není; balíčky v nich se proti 2.2.0 nemění. Nové *image
  vzorových webů* `pwe-example-static` (`pwe-base` + engine + `webapps/example.web`) a `pwe-example-mariadb`,
  `pwe-example-mysql`, `pwe-example-postgres` (`pwe-<profil>` + engine + `webapps/example-db.web`) jsou samy
  spustitelné; staví je přímo `Dockerfile` vzorového webu (`make images` i pipeline) a publikují se. Jsou to
  **ukázky, nejsou určené pro veřejný provoz** — každý návštěvník vzorového webu je ve skupině `admin`
  včetně generátoru kódu `pweCreator`.
- **Zrušené image `pwe` a `pwe-static`.** Image `pwe` (základ + kód enginu, zdroj pro `COPY --from`
  v `Dockerfile` webu) už není potřeba — engine se do image webu kopíruje z repozitáře; web bez databáze
  (profil `static`) běží nad `pwe-base`. Zanikly i stage a cíle `pwe` a `static` a kontrola při sestavení
  `PWE_VERSION=… neodpovida VERSION=…` (shodu verze hlídají kouřové kontroly). Nástroje zrušené názvy
  odmítají s vysvětlením (`image pwe-static byl zrusen: web bez databaze bezi nad pwe-base, …`). Balíčky
  zrušených image v registru nic nemaže — smazat ručně.
- **`Dockerfile` webu = závislostní image + engine z repozitáře + web.** Jediný `FROM` `pwe-<profil>:<tag>`
  (web bez databáze `pwe-base:<tag>`; výchozí `PWE_IMAGE_TAG=latest`), engine `COPY --link` z kontextu
  sestavení (položky `PWE/` kromě `t`, `docker` a `tools`) do `/PWE`, jediný `RUN` (pracovní adresáře
  a `conf/database.conf`); popisek `version` vyprazdňuje. Sestavuje se **vždy z kořene repozitáře**; verzi
  enginu v image určuje pracovní kopie, `PWE_IMAGE_TAG` vybírá jen závislostní image. Argument
  `PWE_ENGINE_TAG`, druhý `FROM` s image `pwe` a `COPY --from=engine` zanikly. Šablona je jen
  v `tools/new-webapp.pl` (`gen_dockerfile`); nová položka přímo v `PWE/` znamená doplnit ji do šablony
  a `Dockerfile` vzorových webů vygenerovat znovu. **Existující web:** `Dockerfile` vygenerovat znovu
  (`tools/new-webapp.pl <web> [--db <profil>] --dir <dočasný adresář>` a převzít z výsledku `Dockerfile`)
  a image webu sestavit z kořene repozitáře.
- **`make check` varuje na `Dockerfile` webu ze staré šablony** (`check-webapp.pl`:
  `WARN Dockerfile je ze stare sablony (<znaky>): … Vygeneruj novy: …`) — image `pwe` jako zdroj enginu,
  `PWE_ENGINE_TAG`, `COPY --from=engine`, základ `pwe-static`, chybějící `COPY` položek enginu, výchozí tag
  podle větve, vlastní `ENTRYPOINT`. Varuje i na `Dockerfile` webu bez databáze u webu s `conf/<profil>.conf`
  a na `FROM` odlišný od šablony. Kontrolu neshodí.
- **Tagy: každý image má právě `<verze>` (obsah `VERSION`) a `latest`.** Tagy podle větve gitu zanikly
  (žádné `master`, `pwe.ai`, `pr-N`); oba tagy se přepisují každým sestavením a publikací. Staré tagy podle
  větve v registru nic nemaže — smazat ručně.
- **Nástroje berou tag z `VERSION`**, ne z větve gitu: výchozí `PWE_IMAGE_TAG` je verze enginu, výchozí
  image nástrojů `pwe-debugger:<verze>`. Nové funkce `pwe_image_version`, `pwe_image_names`
  a `pwe_profile_image` (`PWE::ToolEnv`: `image_version()`, `image_names()`, `profile_image()`,
  `dockerfile_base()`, `engine_image_entries()`), zrušené `pwe_image_branch` a `pwe_image_tag_sanitize`
  (`image_tag_sanitize()`). Rada při chybějícím image jmenuje cíl sestavení (`make images ARGS=<cíl>`). Po
  zvýšení `VERSION` je potřeba `make images` (nebo dočasně `PWE_IMAGE_TAG=latest`).
  `PWE_IMAGE_TAG=master` už neexistuje.
- `make images` (`build-images.sh`) staví devět cílů — `base`, `mariadb`, `mysql`, `postgres`, `debugger`,
  `example-static`, `example-mariadb`, `example-mysql`, `example-postgres` — s tagy `<verze>` a `latest`;
  `PWE_IMAGE_TAG` se při sestavení nepoužívá a pojistky kolem větve a tagu tvaru verze zanikly (zůstává
  `--push` jen z čisté pracovní kopie nebo s `--allow-dirty`). Vzorový cíl si základ sestaví sám z téhož
  volání (`contexts` v `docker-bake.hcl`), do místního Dockeru nebo registru se ale základ uloží jen tehdy,
  je-li také mezi cíli — skript na to upozorní. `docker-bake.hcl`: proměnná `TAG` zanikla, `VERSION` je
  povinná.
- `docker-compose.yml`: výchozí tag služeb `fcgi` a `debugger` je `latest` (dřív `master`); `make run` nastavuje
  verzi z `VERSION`. Nová proměnná `PWE_FCGI_IMAGE` (image služby `fcgi`, výchozí
  `pwe-<COMPOSE_PROFILES>`): profil `static` běží nad `pwe-base`. `make run` ji nastavuje sám; **přímé
  `COMPOSE_PROFILES=static docker compose up` potřebuje `PWE_FCGI_IMAGE=pwe-base`**.
- Kouřové kontroly (`smoke-images.sh`) pro devět image: závislostní image nesmějí obsahovat engine ani web,
  image vzorových webů musejí vycházet ze závislostního image téhož tagu a jejich výchozí příkaz musí vrátit
  stránku (databázové profily dojít k pokusu o připojení). **Srovnání s pracovní kopií porovnává i obsah
  souborů** enginu, vzorového webu a vstupního skriptu (dřív jen seznam souborů enginu): po změně v `PWE/`
  nebo ve vzorovém webu je `FAIL`, dokud neproběhne `make images`. Nové volby `--tree` / `--no-tree`
  a řádky `SKIP`; bez voleb se srovnává jen místní image s tagem = verze.
- `entrypoint.sh`: nová varování — image nemá ovladač databáze profilu
  (`[entrypoint] VAROVANI: PWE_PROFILE=…, ale image nema ovladac databaze …`) a jako server běží vzorový web
  zapečený v image (`[entrypoint] VAROVANI: bezi vzorovy web … - neni urcen pro verejny provoz …`).
- `.dockerignore`: testy enginu (`t`) se nedostanou do žádného image.
- `run-tests.sh`: v kontejneru odstraňuje i `PWE_PROFILE`; zbylou značku přebírání zámku smaže sám, opuštěný
  zámek v adresáři bez práva zápisu běh nezablokuje.
- **Pipeline:** `.github/workflows/images.yml` staví, kontroluje a publikuje všech devět image; publikuje jen
  `push` a ruční spuštění nad výchozí větví repozitáře a nad větvemi z proměnné repozitáře `PUBLISH_BRANCHES`
  (přesné názvy oddělené mezerou nebo čárkou). Ostatní větve a pull requesty image jen sestaví a otestují
  (job nemá podmínku `if` — pull request z větve téhož repozitáře se sestaví vedle běhu `push`). Vstupem image
  jsou nově i vzorové weby (`webapps/example.web/**`, `webapps/example-db.web/**`), které proto přestal
  sledovat workflow Tests. Kontrola před sestavením ověřuje cíle i tagy (cíl `<cíl>` = právě
  `pwe-<cíl>:<verze>` a `pwe-<cíl>:latest`), základní image Ubuntu se v běhu připíná na digest (krok *Base
  image digest*), sestavení `linux/arm64` dostává stejné proměnné pro bake jako publikace. Kouřové kontroly
  běží s `--tree` a **mají časový limit** (`linux/amd64` 15 minut, `linux/arm64` 30 minut), aby zaseknutý
  proces nevisel až do limitu jobu. Ruční spuštění nad gitovým tagem už nekončí chybou (jen sestaví
  a otestuje).
- **Kubernetes** (`tools/k8s.sh`, `kubernetes/values-*.yml`): vzorová nasazení `static` a `generic` berou
  hotové image `ghcr.io/kukam/pwe-example-static` a `pwe-example-mariadb` — nic se nestaví (ve 2.2.0 si image
  `pwe-example-static` / `pwe-example-generic` stavěla sama). `make k8s-image` je jen pro vlastní web a staví
  jeho `Dockerfile` nad `pwe-<profil>`, bez databáze nad `pwe-base`. Engine v podu poslouchá jen na
  `127.0.0.1:7779`. Opravy a pojistky skriptu:
  - **oprava:** `deploy` nezaloží nová hesla, když chybí `kubernetes/secrets-<název>.yml` a stav releasu nebo
    jeho svazků v clusteru **nejde zjistit** (nedostupný cluster, chybějící `kubectl`) — skončí chybou
    `stav releasu … v clusteru nelze zjistit (…) - nova hesla nezakladam`. Dřív se nezjistitelný stav bral jako
    „release neexistuje“ a nová hesla by nesouhlasila s existující databází. Výslovně `K8S_NEW_SECRETS=1`;
  - `delete` odmítne odinstalovat release s hesly, když soubor s hesly na stroji chybí (pojistka; obejití
    `K8S_DELETE_WITHOUT_SECRETS=1`);
  - **vyhrazené názvy image:** `generic.pweImage` vlastního webu nesmí být závislostní image, název
    `pwe-example-*` ani zrušené `pwe` a `pwe-static` (ani s cestou); vzorové nasazení je právě jeden ze čtyř
    názvů `pwe-example-*` a `pweWeb` i `pweProfile` mu musí odpovídat; nové kontroly znaků v `pweImage`
    a hodnoty `pweProfile`;
  - odmítané přepínače: vedle přepínačů clusteru a přihlášení (`--kube-context`, `--kubeconfig`, `--context`,
    `--server`, …) nově i namespace (`--namespace`, `-n`) a krátké slepené tvary; proměnné `HELM_KUBE*`,
    `HELM_NAMESPACE` a `KUBERNETES_MASTER`, kterými by `helm` nebo `kubectl` vybraly cluster či namespace mimo
    `KUBE_CONTEXT` a `K8S_NAMESPACE`, skript před spuštěním ruší a oznámí to. Neznámá hodnota `--dry-run` se
    odmítne;
  - `make k8s-image` odmítne `Dockerfile` webu ze starší šablony ještě před sestavením.

**Testy:** nové `t/23-dbversion-lock.t` (zámek migrace nad falešnou databází), `t/24-shutdown.t` (ukončování
a socket nad skutečným FastCGI serverem) a `t/25-pipeline.t` (pravidla workflow: devět image, kdo publikuje,
kroky s bake přehrané s falešným `docker`); pomocné moduly
`t/lib/PWE/TestServer.pm` a `t/lib/PWE/ShutdownHooks.pm`, akce `slow` a `plen` fixture stránky `tPage2`;
rozšířené `t/10-drivers.t` (zámek spojení ovladačů), `t/14-tools.t`, `t/21-image-tools.t` a `t/22-k8s-tool.t`
(nové uspořádání image — závislostní image, image vzorových webů, šablona `Dockerfile` webu a její kontrola
v `make check` —, tagy, Makefile, kouřové kontroly, vyhrazené názvy image a ochrana hesel v `k8s.sh`);
`t/20-debug-entry.t` používá `PWE::TestServer`.

## 2.2.0 — 2026-11-08

**Přejmenování adresáře enginu `core/` → `PWE/`** (2026-11-15; mění se jen cesty — API enginu, kontrakt
stránek ani konfigurační klíče se nemění):

- Adresář enginu v kořeni repozitáře se jmenuje **`PWE/`** (dřív `core/`), aby bylo hned jasné, že jde o engine.
  V kontejnerech je repozitář v `/PWE`, engine je tedy v **`/PWE`** (dřív `/PWE/core`).
  Nástroje jsou `tools/*`, testy `t/`, image se staví z `docker/Dockerfile`; cíle `make`
  (`make test`, `make new`, `make check`, `make run`, …) se nemění.
- **Co musí udělat existující web a nasazení** (weby mají vlastní git, přejmenování se v nich neprojeví samo;
  stejný postup je v `docs/17-nasazeni.md`, oddíl „Přechod z rozložení s adresářem `core/`“):
  - `Dockerfile` webu: engine v `/PWE` a `CMD ["perl", "/PWE/pwe.fcgi"]` — nejlépe rovnou nová šablona
    z oddílu „Nové uspořádání image a CI“ níže;
  - soubor `vars` webu: `export PERL5LIB="$(pwd):/PWE"` a `export PWE_CONF_pwe_core=/PWE/`
    (stejně tak příkaz `perl /PWE/pwe.fcgi` v komentářích, v README webu a v cron úlohách);
  - nginx: `root` pro assety enginu je `/PWE` (v `docker-compose/docker-compose_nginx.conf` location `@core_assets`);
    vlastní compose a Kubernetes manifesty: `command`, `PWE_CONF_pwe_core`, `PERL5LIB` a mount statiky
    enginu `assets` → `/PWE/assets`;
  - skripty a CI, které volaly `core/tools/*` nebo `core/t`, přepsat na `tools/*` a `t`
    (nebo použít `make`);
  - **image webu znovu sestavit** — historické image `kukam/pwe-*` z Docker Hubu mají engine v `/PWE/core`
    a zapečené `PWE_CONF_pwe_core=/PWE/core`, takže web s novými cestami nad starým základem (ani naopak)
    nenastartuje. Image se od této verze jmenují a staví jinak — viz „Nové uspořádání image a CI“ níže.
- **Nemění se:** konfigurační klíče `pwe.core`, `pwe.core_pages`, `pwe.core_sites`, `pwe.core_services`,
  `pwe.core_entities`, `pwe.require_core` a název proměnné prostředí `PWE_CONF_pwe_core` (mění se jen její
  hodnota); stejně tak metody `Libs::Config::getCore()`, `coreVersion()`, `checkCoreVersion()`. Slovo „core“
  v nich znamená „kořen enginu“, ne název adresáře — `conf/web.conf` webu se proto upravovat nemusí.

**Přejmenování adresáře `LXC/` → `docker-compose/` a `kubernetes/`** (2026-11-15; soubory vývojového stacku
mění jen cestu):

- Soubory vývojového stacku — `docker-compose_nginx.conf` a `docker-compose_<profil>.env`, `docker-compose_common.env` —
  jsou v adresáři **`docker-compose/`** (dřív `LXC/`); `docker-compose.yml` v kořeni na ně odkazuje novou cestou.
- Historické manifesty Kubernetes (`kubernetes.yml`, `helmfile-*-values.yml`, dřív také v `LXC/`) a kořenový
  `helmfile.yaml` mířily na starý chart a historický image `kukam/pwe:latest`; nahradil je adresář
  **`kubernetes/`** s novým nasazením (viz „Nasazení do Kubernetes“ níže) a z repozitáře jsou smazané.
- Vlastní skripty, compose soubory a dokumentace webů, které odkazovaly na `LXC/…`, je potřeba přepsat na nové cesty
  (soubory `docker-compose_*` → `docker-compose/`); nasazení postavená na historických manifestech převést na
  `kubernetes/values-<název>.yml` a `make k8s-*`.

**Nové uspořádání image a CI** (2026-11-15; API enginu ani kontrakt stránek se nemění — mění se image, jejich
názvy a tagy, `Dockerfile` webu a výchozí image nástrojů; popis je v `docs/17-nasazeni.md`, oddíl „Image“):

- **Sedm image v registru `ghcr.io/kukam`** (GitHub Container Registry) místo dosavadních `kukam/pwe-base`
  a `kukam/pwe-<profil>` s tagem `latest` na Docker Hubu. Všechny vycházejí z `pwe-base`:
  - `pwe-base` — `ubuntu:26.04` (dřív plovoucí `ubuntu:latest`) a **jen běhové knihovny enginu**. Kód enginu
    v něm už **není** (dřív byl v `/PWE`), stejně tak DB ovladače a ladicí a build nástroje.
  - `pwe` — nový image, „nosič“ kódu enginu: základ + `/PWE` (bez `t/` a `docker/`) a `/PWE/LICENSE`.
  - `pwe-static`, `pwe-mariadb`, `pwe-mysql`, `pwe-postgres` — běhové profily: základ + DB ovladač (`static`
    žádný, `mariadb` nově i `DBD::MariaDB`). Kód enginu ani vzorový web už neobsahují (dřív to byly image
    vzorových webů se zapečeným `PWE_CONF_pwe_home`).
  - `pwe-debugger` — nový image pro ladění: základ + všechny tři DB ovladače, `Perl::LanguageServer`
    (z balíčku Ubuntu `libperl-languageserver-perl`, sestavení hlídá verzi ≥ 2.6.2), `Perl::Critic`,
    `Perl::Tidy`, `cpanminus`, `build-essential`, `perl-doc`, klienti MariaDB a PostgreSQL, síťové nástroje,
    `cgi-fcgi`. Běží z něj služba `debugger` v compose a je to výchozí image nástrojů.
- **Tagy:** všechny image mají tag podle větve gitu (`master`, `pwe.ai`; znaky mimo `A–Z a–z 0–9 _ . -` → `-`),
  **jen `pwe` má navíc tag verze** z `VERSION` (`ghcr.io/kukam/pwe:2.2.0`). Tag `latest` se nepublikuje.
  Tagy se přepisují — i tag verze, který publikuje běh pipeline z kterékoli větve; jednoznačně kód určuje jen
  digest nebo popisek `org.opencontainers.image.revision` image `pwe` (`docs/17-nasazeni.md`, „Registr a tagy“).
- **Sestavení:** jeden vícestupňový `docker/Dockerfile` (stage `base`, `pwe`, `static`, `mariadb`, `mysql`,
  `postgres`, `debugger`), cíle a tagy v `docker-bake.hcl`, lokálně `make images [ARGS='pwe debugger']`
  (`tools/build-images.sh [--push] [--platform P] [--load] [--no-cache] [--print] [--set K=V] [cíl…]`).
  Každý stage si obsah při sestavení ověří (programy volané pevnou cestou, načtení modulů a ovladačů, verze
  jazykového serveru, shoda `PWE_VERSION` s `VERSION`). Popisky `org.opencontainers.image.*` mají všechny
  image; čas sestavení (`created`), commit (`revision`) a verzi nese **jen `pwe`** (proměnné `CREATED`
  a `REVISION` v `docker-bake.hcl`) — ostatní image kód enginu neobsahují a s každým commitem se nemění.
- **Vstupní skript** je jeden pro všechny image — `docker/entrypoint.sh`; stage `base` ho instaluje do
  `/usr/local/bin/entrypoint.sh` a dědí ho všechny image **včetně image webu**. Web vlastní kopii nemá
  (generátor ji nevytváří, `Dockerfile` webu `ENTRYPOINT` nenastavuje; dřív byla v každém webu a `ADD`
  ji kopíroval do image). Oproti dřívějším kopiím ve webech pracuje jen v adresáři s `conf/web.conf`, symlink
  `conf/database.conf` vyměňuje atomicky (repliky nad stejným adresářem nikdy nevidí stav bez konfigurace),
  běžný soubor `conf/database.conf` nepřepíše, s `PWE_PROFILE=static` nebo bez profilu symlink nemění a chyba
  zápisu (souborový systém jen pro čtení) start neshodí. Když `PWE_PROFILE` neodpovídá webu (neznámá hodnota,
  databázový profil bez `conf/<profil>.conf`, symlink nejde nastavit, `static` se zbylým symlinkem), vypíše
  jednořádkové varování `[entrypoint] VAROVANI: …` na stderr; start se nikdy nepřeruší.
- **CI:** nová pipeline GitHub Actions `.github/workflows/images.yml` běží při `push` do libovolné větve, který
  mění `PWE/**`, `docker-bake.hcl`, `.dockerignore`, `LICENSE` nebo workflow (a ručně): sestaví všech sedm image,
  v čerstvém `pwe-base` spustí testy enginu (`run-tests.sh`, `perl-compile.sh`) a kouřové kontroly image
  a teprve potom je publikuje pro `linux/amd64` a `linux/arm64` do `ghcr.io/<vlastník repozitáře>`
  (přihlášení vestavěným `GITHUB_TOKEN`). U pull requestu jen sestaví a otestuje, nepublikuje. Větev, jejíž
  název by dal stejný tag jako `master` nebo výchozí větev, pipeline odmítne. Volitelně image
  zrcadlí na Docker Hub (proměnná repozitáře `DOCKERHUB_NAMESPACE`, tajemství `DOCKERHUB_USERNAME`
  a `DOCKERHUB_TOKEN`). Nové balíčky v `ghcr.io` jsou soukromé, dokud jim vlastník nenastaví viditelnost
  (ručně u každého ze sedmi); pro soukromé je potřeba `docker login ghcr.io`.
  - Krok *Meta* odmítá i větev, jejíž tag má tvar verze `X.Y.Z` (zaměnil by se s `pwe:<verze>`), a větev,
    která dává stejný tag jako jiná větev repozitáře (`feature/kosik` a `feature-kosik`).
  - Publikující běh se už neruší novým pushem (ruší se jen běhy pull requestů); publikuje jen běh, jehož
    commit je stále hlavou větve (*Re-run* starého běhu image nepřepíše).
  - `linux/arm64` se sestaví v emulaci a projde kouřovými kontrolami **před** publikací; krok publikace nic
    nestaví (obě platformy z mezipaměti builderu) a index doplní anotacemi OCI `source`, `licenses`
    a `description`. Kouřové kontroly jsou samostatný skript `tools/smoke-images.sh` (lokálně
    `make images-check`), mezipaměť má obory `images-<cíl>-amd64` a `images-<cíl>-arm64`, souhrn běhu vznikne
    i po chybě.
  - Nový lehký workflow `.github/workflows/tests.yml` pouští testy enginu pro změny vzorových webů,
    `docker-compose.yml`, `docker-compose/`, `kubernetes/` a `Makefile` (nic nepublikuje).
  - Akce jsou připnuté na SHA commitu; nové verze navrhuje Dependabot (`.github/dependabot.yml`, týdně),
    push do větví `dependabot/**` workflow nespouští.
- **Nástroje:** výchozí image pro `make test`, `compile`, `check`, `cgi`, `module` a `smtp-test` je
  `ghcr.io/kukam/pwe-debugger:<větev>` (dřív `kukam/pwe-mariadb:latest`). Registr a tag určují nové proměnné
  `PWE_IMAGE_REGISTRY` (výchozí `ghcr.io/kukam`) a `PWE_IMAGE_TAG` (výchozí aktuální větev gitu, bez gitu
  `master`); `PWE_TEST_IMAGE` zůstává jako úplné přepsání. Pravidla jsou na jednom místě: shell funkce
  v `tools/lib/images.sh` (jde načíst z bash i zsh, nebo spustit `bash tools/lib/images.sh <funkce>`)
  a `PWE::ToolEnv::image_registry()`, `image_tag()`, `image_tag_sanitize()`, `image_tag_valid()`, `docker_image()`;
  jejich shodu hlídají `t/14-tools.t` a `t/21-image-tools.t`. Nástroje použitý image vypisují (`[run-tests] image …`, `[run-webapp] … registr=… tag=…`)
  a když v místním Dockeru není, poradí (`make images` a tagy téhož image, které v místním Dockeru jsou).
  Neplatný `PWE_IMAGE_TAG` (nepřevedený název větve) nástroje odmítnou. `docker-compose.yml` bere
  stejné proměnné (`fcgi` = `pwe-<profil>`, `debugger` = `pwe-debugger`; bez `PWE_IMAGE_TAG` tag `master`),
  `make run` je nastavuje; služba `debugger` má `init: true` (zastavení stacku nečeká na vypršení limitu).
- **Pojistky nástrojů:** `make images ARGS=--push` skončí chybou bez určitelného tagu (odpojený `HEAD`, kopie
  bez gitu) a z pracovní kopie s necommitnutými změnami (obejití `--allow-dirty`), bez `--platform` publikuje
  `linux/amd64,linux/arm64`; tag tvaru `X.Y.Z` odmítá vždy. `make test` drží zámek pracovní kopie
  `t/.run-tests.lock` (souběžný běh čeká nejvýš `PWE_TEST_LOCK_WAIT` s, výchozí 600). `make cgi` se
  připojí k síti a databázi jen stacku téhož webu (u stacku jiného webu skončí web s databází kódem 2).
  `make run` odmítne neznámý profil nebo příkaz a varuje, když profil neodpovídá `conf/` webu. `make new`
  a `make module` vyžadují `WEB` zadaný výslovně. Nový test `t/21-image-tools.t` (shellové nástroje kolem
  image s falešným `git` a `docker`).
- **`Dockerfile` webu** (šablona generátoru i vzorové weby): profil je do image zapečený
  (`ENV PWE_CONF_pwe_home=… PWE_PROFILE=<profil>`), takže `entrypoint.sh` připraví `conf/database.conf`
  i bez `-e PWE_PROFILE`. Šablona kopíruje web přes `COPY` (místo `ADD`), nemá `ADD … entrypoint.sh`
  ani `ENTRYPOINT`, znovu deklaruje `ARG PWE_IMAGE_REGISTRY`, `PWE_IMAGE_TAG` a `PWE_PROFILE`, nastavuje
  vlastní popisky (`LABEL` title, description, `base.name`; `source` a `licenses` prázdné k doplnění)
  a už při sestavení (`RUN`) zakládá pracovní adresáře a symlink `conf/database.conf` — image webu tak
  běží i s kořenovým souborovým systémem jen pro čtení. Záhlaví obsahuje příkazy sestavení (z image aktuální
  větve, větve `master` a s enginem připnutým na `$(cat VERSION)`). Kořenový `.dockerignore` nově
  vynechává i `**/.git` (weby mají vlastní git), `webapps/*/conf/local.env` a `webapps/*/conf/database.conf`
  — image webu nezávisí na stavu pracovní kopie
  (profil, se kterým web naposledy běžel přes `make run`, ani lokální hesla se do něj nedostanou).
- **Soukromé klíče se do image webu nezapékají:** `.dockerignore` vynechává i `webapps/*/conf/**/*.pem`, `*.key`,
  `*.p12` a `*.pfx` (veřejné klíče `*.pub` zůstávají) a lokální nastavení vývojáře `webapps/*/.env`
  a `webapps/*/.vscode`. Dřív se privátní klíč uložený na dokumentovaném místě (`conf/csob/private.pem` e-shopu)
  dostal do image a s ním do registru. **Nasazení, které na klíč v image spoléhalo, ho musí kontejneru dodat za
  běhu** — mountem nebo secretem, cestu přes `PWE_CONF_*` (např. `PWE_CONF_csob_private_key=/run/secrets/…`);
  bez něj platba v režimu `test`/`production` končí chybou `error_payment_keys` (`docs/17-nasazeni.md`, „Image
  vlastního webu“; `docs/22-platebni-brana-csob.md`, §10).
- **Oprava (nginx ve vývojovém stacku):** `docker-compose/docker-compose_nginx.conf` má upstreamy `pwe_balancer`
  a `pwe_balancer_debug` s parametrem `resolve` (sdílená zóna + `resolver 127.0.0.11`), takže nginx sleduje
  změny adres kontejnerů. Dřív si je přeložil jen při svém startu: po znovuvytvoření kontejnerů `fcgi` nebo
  `debugger` (např. `make run` po `make images`) posílal requesty na staré adresy a `/debug.cgi` mohlo skončit
  u běžného procesu `fcgi` místo u debuggeru.
- **`Libs::Pics`:** programy ImageMagick `/usr/bin/identify` a `/usr/bin/convert`, které modul volá, v dosavadním
  image **chyběly** (byl v něm jen Perl modul `Image::Magick`), takže `getInfo` a `convert` v kontejneru
  nefungovaly. `pwe-base` nově obsahuje balíček `imagemagick`.
- **Obsah základu:** závislosti jsou vyjmenované výslovně a instalují se bez doporučených balíčků; sestavení
  samo ověří, že `/usr/bin/sass`, `/usr/bin/identify` a `/usr/bin/convert` existují a moduly enginu jdou načíst.
  Ze základu zmizely `node-less` (engine `lessc` nepoužívá), `IO::AIO` (potřebuje ho jen `Perl::LanguageServer`
  → je v `pwe-debugger`), DB ovladače (→ profilové image) a celý ladicí blok (→ `pwe-debugger`). `Cz::Cstocs`
  a `Class::MOP` jsou z balíčků Ubuntu (`cstocs`, `libmoose-perl`) a `Perl::LanguageServer` v `pwe-debugger`
  z balíčku `libperl-languageserver-perl` — `cpanm` se při sestavení žádného image nespouští (sestavení nezávisí
  na CPAN a projde i v emulaci `linux/arm64`). Image jsou díky tomu výrazně menší (základ zhruba 410 MB místo
  1,4 GB).
- **Složení základu zúžené na to, co se používá:** z `pwe-base` odešly `libwww-perl` (`LWP::UserAgent`),
  `liblwp-protocol-https-perl`, `libdata-uuid-perl`, `libdata-guid-perl`, `libcrypt-openssl-x509-perl` a `curl`
  (`curl` je nově v `pwe-debugger`); HTTPS klient kódu webu je `HTTP::Tiny` + `IO::Socket::SSL`, `LWP::MediaTypes`
  zůstává ze samostatného balíčku. Přibyl `tzdata` — image dál běží v UTC, ale pásmo jde nastavit:
  pro requesty přes `fastcgi_param TZ` webserveru nebo `/etc/localtime` kontejneru (samotná proměnná `TZ`
  kontejneru platí jen při startu enginu, FastCGI ji v requestu nahradí prostředím od webserveru). Sestavení navíc ověří `/usr/bin/openssl`, pásmo `Europe/Prague`
  a načtení `Crypt::OpenSSL::RSA`, `URI`, `HTML::Parser`. `cpanm` v `pwe-debugger` stahuje z CPAN jen přes
  HTTPS (`PERL_CPANM_OPT`). **Web, který odebrané knihovny používá, si je musí přidat ve svém `Dockerfile`**
  (`docs/17-nasazeni.md`, „Přidání knihovny“).
- **Co musí udělat existující web a nasazení** (`docs/17-nasazeni.md`, „Přechod ze starého uspořádání image“):
  - **nový `Dockerfile`** — místo `FROM kukam/pwe-base:latest` šablona se dvěma image: běh z
    `ghcr.io/kukam/pwe-<profil>:<větev>`, engine zkopírovaný z `ghcr.io/kukam/pwe:<větev nebo verze>`
    (`COPY --from=engine /PWE /PWE`); argumenty sestavení `PWE_IMAGE_REGISTRY`, `PWE_IMAGE_TAG`,
    `PWE_ENGINE_TAG` (připnutí enginu na verzi, např. `2.2.0`) a `PWE_PROFILE` (zapečený i jako proměnná
    prostředí image). Řádek `ENV PWE_CONF_pwe_core=/PWE` v něm už není (má ho `pwe-base`). Sestavení:
    `docker build --build-arg PWE_IMAGE_TAG=<větev> -t <image> -f webapps/<web>/Dockerfile .`
    (image enginu z místního Dockeru — `make images` —, jinak z registru; prostý `docker build` místní image
    vidí, jen `docker buildx build` s vybraným builderem typu `docker-container` ne — pak
    `--builder <builder s ovladačem docker> --load`, název ukáže `docker buildx ls`).
    Starý `Dockerfile` nad novým základem nenastartuje — základ engine nenese;
  - `entrypoint.sh` webu **smazat** a `Dockerfile` nahradit výstupem generátoru (image webu vstupní skript dědí
    z `pwe-<profil>`); web se starou šablonou funguje dál, ale s vlastní starou kopií skriptu bez varování;
  - knihovnu, která byla ve starém základu a v novém není (`lessc`, `IO::AIO`, překladač, `cpanm`, `curl`,
    `LWP::UserAgent`, `Data::UUID`, `Data::GUID`, `Crypt::OpenSSL::X509`, DB ovladač jiného profilu), přidat
    do `Dockerfile` webu; časové pásmo nastavit přes `fastcgi_param TZ` webserveru nebo `/etc/localtime`;
  - skripty a CI s `PWE_TEST_IMAGE=kukam/pwe-…:latest`: proměnnou odebrat (výchozí image nástrojů se odvodí
    z větve), nebo nahradit `PWE_IMAGE_TAG` / `PWE_IMAGE_REGISTRY`;
  - vlastní compose a Kubernetes manifesty: `kukam/pwe-<profil>:latest` → `ghcr.io/kukam/pwe-<profil>:<větev>`;
    VS Code v režimu `run`: image `ghcr.io/kukam/pwe-debugger:<větev>`.

**Nasazení do Kubernetes** (2026-11-15; engine beze změny):

- Nové nasazení webu jako **image webu** obecným chartem `oci://registry.nixys.ru/nuc/nxs-universal-chart`
  verze 3.2.2: `kubernetes/values-example-static.yml` (`webapps/example.web`, bez databáze) a
  `kubernetes/values-example-mariadb.yml` (`webapps/example-db.web` + MariaDB), vzory `kubernetes/secrets-example-mariadb.example.yml`
  a `kubernetes/local.env.example`, návod `kubernetes/README.md`. Pod = nginx (statika) + engine, HTTPS na ingressu
  s certifikátem z cert-manageru, nasazení podle digestu image.
- Cíle `make k8s-image | k8s-template | k8s-deploy | k8s-status | k8s-test | k8s-logs | k8s-delete K8S=<název>`
  (skript `tools/k8s.sh`, release `pwe-<název>`). Cílový cluster jen přes povinný `KUBE_CONTEXT` —
  skript nikdy nepoužije aktuální kontext `kubectl` a každému příkazu `helm` i `kubectl` ho předává výslovně.
- Pojistky skriptu: argumenty měnící cluster nebo kontext (i v `K8S_HELM_ARGS`) se odmítají, `make k8s-template`
  bez `KUBE_CONTEXT` běží s prázdným kubeconfigem, `make k8s-image` odmítne místní image enginu pro jinou
  platformu, `make k8s-deploy` bez zjištěného digestu image skončí chybou (`K8S_ALLOW_TAG=1`) a nevygeneruje nová
  hesla, když release nebo svazek databáze už existuje (`K8S_NEW_SECRETS=1`); soubor s hesly vzniká s právy 0600.
  Test `t/22-k8s-tool.t` (falešné helm, kubectl, docker a curl) hlídá i to, že `.gitignore` a `.dockerignore`
  nepustí `kubernetes/local.env` a `kubernetes/secrets-*.yml` do gitu ani do image.
- Values: `startupProbe` (engine otevře socket až po připojení k databázi a migracích; liveness ho nezabije
  uprostřed migrace), `preStop` 5 s, pody bez tokenu service accountu a bez linuxových oprávnění, `NetworkPolicy`
  (do podů webu jen port 80, databáze jen od podů webu), vypnuté trasování DBI, `generic.pweHost` pro vlastní adresu,
  časové pásmo pro requesty přes `fastcgi_param TZ` v nginx podu.
- Smazané: historický `kubernetes/kubernetes.yml`, `kubernetes/helmfile-*-values.yml` a kořenový `helmfile.yaml`
  (starý chart, image `kukam/pwe:latest`, vložený self-signed certifikát s klíčem).
- Generátor webu zakládá `conf/<profil>.conf` s `loglevel => 0` (dřív 1 = trasování každého SQL včetně vázaných
  hodnot do `log/<ovladač>`). Existující weby si hodnotu upraví samy.
- Známé omezení enginu ve verzi 2.2.0 (**opraveno ve 2.2.1**, viz výše): zámek migrace schématu
  (`dbversion.lockid`) zůstane nastavený, když proces skončí uprostřed migrace, a další starty pak čekají
  donekonečna; handler SIGTERM v `pwe.fcgi` odpojí databázi i pod rozpracovaným požadavkem. `startupProbe`
  a `preStop` riziko v Kubernetes zmenšují, neodstraňují.

**Vývojové profily `mysql` a `postgres`** (2026-11-15; oba profily s aktuálními image `mysql:latest` (MySQL 26.10)
a `postgres:latest` (PostgreSQL 18) nenastartovaly — chyba nesouvisí s novým uspořádáním image, starý
`kukam/pwe-mariadb:latest` selhal stejně):

- **Oprava (`Libs::MyDBI::DRIVER::MySQL`, MySQL 8+):** engine se nepřipojil k serveru, jehož účet používá výchozí
  plugin `caching_sha2_password`. `DBD::mysql` se připojuje nešifrovaně a server plné ověření hesla po nešifrovaném
  spojení odmítne — chyba klienta 2061 `Authentication plugin 'caching_sha2_password' reported error:
  Authentication requires secure connection.`; procesy `fcgi` se jen restartovaly. Ovladač nově po chybě 2061
  pokus zopakuje s volbou DSN `mysql_ssl=1` (TLS bez ověření certifikátu serveru). První pokus je stejný jako
  dřív, takže MariaDB a MySQL s `mysql_native_password` se připojují beze změny (ověřeno: MariaDB 13.0,
  MySQL 8.0 s oběma pluginy, MySQL 26.10). Výměnu veřejného klíče serveru (`mysql_get_server_pubkey`) použít
  nešlo — sestavení `DBD::mysql` 4.053 z Ubuntu 26.04 tu volbu nezná a tiše ji ignoruje.
- **Nový volitelný klíč `dsn_options`** v `conf/<profil>.conf` (sekce `dbi`, oba ovladače): doplňkové volby DSN
  oddělené středníkem, které se připojí za `dbi:mysql:dbname=…;host=…;port=…` (resp. `dbi:Pg:…`) — např.
  `"mysql_ssl=1"`, `"mysql_connect_timeout=5"`, `"sslmode=require"`. Výchozí hodnota je prázdná = DSN stejný jako
  dřív. Obsahují-li volby `mysql_ssl=…`, řídí šifrování jen ony a záložní pokus se nedělá (`mysql_ssl=0` ho vypne).
  Popis: `docs/03-struktura-webu.md` a `docs/09-databaze-a-entity.md`.
- **Diagnostika připojení:** ovladače ukládají chybu neúspěšného `connect()` (`getError()`, `error()`)
  a `Libs::MyDBI::createConnection` ji píše do logu: `Connect to mysql dbid:db1 connect_status:0 error:2003
  Can't connect to MySQL server on 'mysql:3306' (111)` (dřív jen `connect_status:0`). Heslo ani DSN v hlášce nejsou.
- **`Libs::MyDBI::DRIVER::MySQL::connect`:** nepodaří-li se čtecí spojení, zapisovací se už nezkouší; podaří-li se
  jen čtecí, zase se odpojí (dřív zůstalo otevřené do konce procesu).
- **Oprava (`docker-compose.yml`, PostgreSQL 18+):** volume služby `postgres` se mountuje na `/var/lib/postgresql`
  (dřív `/var/lib/postgresql/data`). Image `postgres` od verze 18 ukládá data do `/var/lib/postgresql/<major>/docker`
  a mount na původní cestě odmítne (`Error: in 18+, these Docker images are configured to store database data
  in a format which is compatible with "pg_ctlcluster"…`), kontejner se jen restartoval. Volume `pwe_postgres_<web>`
  založený starším image (PostgreSQL ≤ 17) nový image nepřevezme — vývojovou databázi je potřeba založit znovu
  (`make down WEB=<web> PROFILE=postgres ARGS=-v`), nebo data převést (`pg_upgrade`, dump a obnova).
- **Testy:** `t/10-drivers.t` — složení DSN, `dsn_options`, záložní pokus přes TLS, chyba připojení v `getError()`
  a v logu (29 → 85 testů).

Infrastruktura a nástroje (API enginu beze změny):

- Základní image (`docker/Dockerfile`, dnes `pwe-base`) nově obsahuje `IO::Socket::SSL`, `Net::SSLeay`,
  `LWP::UserAgent` s `LWP::Protocol::https`, `Crypt::OpenSSL::RSA`, `Crypt::OpenSSL::X509`, `curl` a `ca-certificates`
  — weby mohou volat HTTPS API a podepisovat RSA (platební brány). (15. 11. 2026 z `pwe-base` opět odešly
  `LWP::UserAgent`, `LWP::Protocol::https`, `Crypt::OpenSSL::X509` a `curl` — viz „Nové uspořádání image a CI“;
  HTTPS klient je `HTTP::Tiny` + `IO::Socket::SSL`.) Kořenový `.dockerignore` vynechává
  `webapps-example`, `.git` a dočasná data webů z build kontextu.
- `docker-compose.yml`: volumes databází, uploadů a session jsou pojmenované podle webu (`pwe_mariadb_<web>`, …),
  takže weby si při `make run WEB=…` nesdílejí databázi (dřív druhý web přeskočil své migrace, protože tabulka
  `dbversion` už byla na vyšší verzi); nginx servíruje i `/uploadfile/` (volume s nahranými soubory je namountovaný
  do `webproxy`); nová služba `mailpit` (SMTP sink s UI na http://127.0.0.1:8025) pro e-maily z `Services::Email`.
- **Bezpečnostní oprava:** `templates/DumpData.tmpl` (vývojový výpis proměnných) mazal z živého stashe Template
  Toolkitu klíč `_PARENT`, čímž rozbil lokalizaci proměnných. Od 2.1.0 engine drží objekt `Template` v cache,
  takže proměnné jednoho renderu (včetně dat jiného uživatele, např. statistik administrace) zůstávaly ve sdíleném
  stashi a objevovaly se v dalších requestech téhož procesu. Šablona teď dumpuje mělkou kopii a
  `Libs::Web::genTmpl` po každém renderu obnoví kořenový stash (`resetTemplateStash`) — ani šablona s chybným
  `[% PERL %]` blokem už nemůže data propustit dál. Regresní testy v `t/17-performance.t`.
- `pwe.fcgi`: při POST bez `page`/`func` v těle se cíl vezme z query stringu (`CGI::url_param`) — callbacky
  platebních bran a webhooky s cizím tělem mohou mít stránku v URL; `page`/`func` v těle mají přednost (regresní
  test `t/13-regressions.t`).
- `templates/messenger.html`: titulek chybové zprávy padá na `rb.messanger_error_title` z vzhledu (dřív chyběl
  fallback a úspěšná větev testovala špatný klíč); regresní test `t/16-ui-templates.t`.
- `tools/new-webapp.pl`: úvodní stránka s Bootstrap 5 markupem (dřív třída `jumbotron` z Bootstrapu 3);
  odkazy generovaných README na novou dokumentaci.
- Dokumentace přepsána do 22 kapitol (`docs/`), viz `docs/README.md`; historie oprav je v příloze tohoto souboru.

Bezpečnost a nové metody (z revize e-shopu nad enginem; API zpětně kompatibilní):

- **Session fixation:** `Libs::User::newRequest` přijme jen cookie přesného tvaru `C0`/`C1` + 32 hex
  znaků (dřív `is_md5hex` pustilo libovolně dlouhý hex, např. `C0ABC`, a engine pro něj založil
  session). Nová `Libs::User::regenerateSid()` vygeneruje nové sid (C0/C1 podle HTTPS + md5) a
  `Services::Session::regenerate()` k tomu smaže starý řádek `session`, založí nový se stejnými daty
  (včetně vlastních sloupců webu) a drží ho pro `flush`; novou cookie pošle nejbližší
  `printHttpHeader()` sám. Služba účtu webu má `regenerate()` volat po každém přihlášení
  (`docs/11`). Testy `t/04-user.t`, `t/19-session.t`.
- `Services::Session::newSession` při založení nové session příležitostně (první a pak každá
  `http.session_cleanup_every`-tá, výchozí 20.; `0` = vypnuto) smaže expirované řádky
  (`DELETE FROM session WHERE expire < <unix čas>`); dřív se expirovaný řádek mazal jen při návratu
  stejného sid, takže requesty bez cookie (cron přes `curl`, roboti) plnily tabulku navždy.
  Test `t/19-session.t`.
- `Pages::pweCreator`: akce zapisující soubory (`cpage`, `cservice`, `csite`, `centity`) vrací 401,
  když `pwe.development` není pravdivé; názvy (`pagename`, `servicename`, `sitename`, `entityname`,
  `dbtable`, `default_site`, `default_service`) mají `rules` na identifikátor (písmeno, pak
  písmena/číslice/podtržítko, max. 64 znaků) s chybovými klíči v `rb.tmpl`/`rb_EN.tmpl`. Dřív mohl
  každý se skupinou `admin` (u e-shopu správce objednávek) zapisovat kód a skládat cesty
  z parametru. Test `t/18-pwecreator.t`; `PWE::TestEnv->boot(conf => {...})` umí přepsat conf.
- Nový vstupní bod `debug.cgi` v adresáři enginu pro ladění ve VS Code (`"program": "${workspaceFolder}/debug.cgi"`,
  nginx `location /debug.cgi` → kontejner `pwe-debugger-1`): načte `pwe.fcgi` (`require` s absolutní cestou) pod
  jménem `debug.cgi`, takže engine požadavky na `/debug.cgi` obslouží jako stránky a odkazy vedou zpět do laděného
  procesu. Od rozdělení na engine a weby (1.0.0) tento vstup chyběl a postup z dokumentace (`program` = `pwe.fcgi`)
  končil chybou — engine bere request jako stránku jen při shodě `SCRIPT_FILENAME` s názvem skriptu. Pod debuggerem
  (`perl -d`) navíc `debug.cgi` po přerušení signálem INT zopakuje čekání na další request: VS Code posílá INT při
  každé změně breakpointu a při Pause, což dřív čekající FastCGI server ukončilo. Bez debuggeru se INT/Ctrl-C chová
  beze změny. `PWE::ToolEnv::run_cgi` má volbu `entry => 'debug.cgi'`; regresní testy `t/20-debug-entry.t`
  (nad fixture `app2`: relativní spuštění, přenos chyby startu, INT pod debuggerem přes skutečný FastCGI request)
  a `t/11-smoke-example.t` (zdroják `debug.cgi`/`pwe.fcgi` se jako statický soubor neservíruje); `t/00-compile.t`
  a `make compile` kompilují i `debug.cgi`. Postup a nastavení rozšíření (jazykový server v kontejneru,
  `perl.pathMap`, `reloadModules: false`) jsou v `docs/16-nastroje.md`.
- `docker-compose.yml`: bind mounty jsou relativní k souboru (`.:/PWE` místo `${PWD}:/PWE`), takže `docker compose`
  funguje i z podadresáře repozitáře (dřív by se z adresáře enginu namountoval špatný kořen); služba `debugger`
  načítá stejný volitelný `webapps/<web>/conf/local.env` jako `fcgi`. `conf/local.env` je nově v `.gitignore`
  i `.dockerignore` (tajné údaje se nedostanou do gitu ani do image webu).
- `Libs::Config`: přepis z prostředí `PWE_CONF_<sekce>_<klíč>` funguje i pro sekce s podtržítkem
  v názvu (`PWE_CONF_smtp_primary_authpw` → `smtp_primary.authpw`); dřív se jméno dělilo na prvním
  podtržítku a SMTP heslo tak z prostředí nastavit nešlo. Test `t/01-config.t`.
- Nový nástroj `tools/smtp-test.pl` (`make smtp-test WEB=… ARGS='--to …'`): odešle testovací
  e-mail přes SMTP z konfigurace webu (včetně `PWE_CONF_*` a `conf/local.env`), `--dry-run` vypíše
  výsledné nastavení s maskovaným heslem. `docker-compose.yml` načítá volitelný
  `webapps/<web>/conf/local.env` (SMTP účet a hesla mimo git). Test `t/14-tools.t`.
- `tools/new-module.pl`: kontrola existence vzhledu (`--site`, `--parent`) a služeb (`--services`)
  počítá i s moduly enginu povolenými v `pwe.core_sites` / `pwe.core_services` (dřív hlásil
  „vzhled Responsive ve webappu neexistuje“, i když ho web z enginu používal). Test `t/14-tools.t`.
- `assets/javascript/pwe.js`: `AjaxFormAppender` po úspěchu už neroluje nepodmíněně na
  `#messenger` — rolování řídí success handler podle odpovědi (položka `messenger` bez
  `disable_scrolltomessenger`); formulář se dál vynuluje. „Do košíku“ u karty dole na stránce
  tak uživatele neodhodí nahoru. Test `t/16-ui-templates.t`.

## 2.1.0 — 2026-11-08

Výkon a robustnost (bez změny API stránek; viz `docs/19-engine-internals.md`):

- `Libs::Web::genTemplateObject` drží jeden objekt `Template` na sadu voleb po celou dobu života
  procesu (dřív nový objekt při každém renderu): render stránky ve fixture 1,63 ms → 0,21 ms.
- `Pages::systemPage::file`: Content-Type podle přípony (`%MIME`: obrázky, fonty, pdf, json, …),
  soubor inline bez session cookie přes novou `templates/HttpHeaderStatic.tmpl`, čtení po 64 kB
  blocích; dřív šlo vše kromě js/css/svg/woff2 jako `application/octet-stream` + `attachment`
  (obrázky a favicon se stahovaly místo zobrazení). `HttpHeaderOctetStream.tmpl` bez středníku v typu.
- nginx v compose servíruje `/assets/` a `/static/` přímo z disku (web, pak `assets`),
  engine je jen záloha (`docker-compose/docker-compose_nginx.conf`, volumes a `PWE_WEBAPP` u služby `webproxy`).
- `Libs::MyDBI::testConnection` pinguje spojení nejvýše jednou za `pwe.db_ping_interval` s
  (výchozí 60; 0 = každý request jako dřív); MySQL driver pinguje přes `DBI->ping` místo dvou
  `SELECT 1`. Vzorový web `db_pool => 3` (dřív 5).
- `Services::Session`: entita načtená v `newSession` se použije i ve `flush` (dřív druhý SELECT
  téhož řádku); UPDATE a commit jen při změně hodnoty; `flush` bez dat nic nedělá. Vedlejší
  oprava: dřív druhý SELECT + zápis zrcadlených dat posílal při každém requestu UPDATE sloupce
  `created` na text `current_timestamp()` (výchozí hodnota z metadat místo načtené hodnoty).
- `Libs::MyDBI::DAO::commit` vyprázdní seznam změn (`getChangeList`), takže entitu lze držet
  přes celý request a další `flush` na ní nezapíše znovu už potvrzené sloupce (`flush` sám seznam
  nemaže, aby po něm šel zavolat `logit`).
- `Libs::User::writeFile`: opts soubor se zapisuje atomicky (`.tmp` + `rename`), souběžné
  requesty nečtou rozepsaný soubor; chyba zápisu se loguje místo pádu.
- `Libs::Log::sendErrorReport`: stejná chyba (`název:kdo:metoda`) se e-mailem hlásí nejvýše jednou
  za `log.error_report_interval` s (výchozí 300, 0 = vždy), potlačené se počítají do dalšího
  reportu; vrací 1/0. `write` drží otevřený handle logu (autoflush, znovuotevření po rotaci).
- Volání metod stránek/služeb/vzhledů/entit/validátorů přes blokový `eval { }` s
  `local $SIG{__DIE__}` místo řetězcového `eval "..."` (žádná kompilace při každém volání,
  `$SIG{__DIE__}` se už nepřepisuje globálně); `require`/`new` modulů zůstávají řetězcové s `local`.
- Drivery MySQL/Postgre: `prepare_cached` pro SELECT/INSERT/UPDATE/DELETE; `Libs::MyDBI` přidává
  komentář s místem volání do SQL jen při `log.loglevel >= 3` (jinak každé místo = jiný text
  dotazu a cache nefunguje).
- Nové konfigurační klíče (generátor je zapisuje): `pwe.db_ping_interval`, `log.error_report_interval`.

## 2.0.0 — 2026-11-08

**Breaking:** výchozí UI knihovny enginu jsou Bootstrap **5.3.8** a jQuery **4.0.0**
(`assets/css/bootstrap-5.3.8/`, `assets/javascript/bootstrap-5.3.8/`,
`assets/javascript/jquery-4.0.0/`). Bootstrap 3.x/5.2.3 a jQuery 1.x/2.x/3.x byly
z `assets` i z adresáře archivů `sources/` (tehdy `core/sources`, dnes neexistuje) odstraněny;
sdílené šablony používají Bootstrap 5 markup (`data-bs-*`, `btn-close`, `.accordion`,
`.pagination .page-item`, `form-select`, …):

- `templates/messenger.html`, `templates/LayoutErrorHeader.html`, `LayoutErrorBody.html`
- `Pages/formExamples`, `Pages/pweCreator`, `Pages/ajaxExamples` (`badge text-bg-*` místo `label label-*`)
- `Services/DBTable/pagination.html`, `pager.html` (Bootstrap 5 nemá `.pager`), `orderby.html`
  (ikony Font Awesome místo glyphicons)
- `assets/javascript/pwe.js`: `form.on("submit")` místo zastaralého `form.submit(fn)`;
  šablony používají `$(function(){...})` místo `$(window).load(...)` (odstraněno už v jQuery 3);
  všechny funkce `pwe.js` a `ajaxprogress.js` mají popis (co dělají, parametry, použití ze šablon);
  oprava: po JSON odpovědi s messengerem se stránka odroluje na `#messenger`, pokud šablona
  neobsahuje `#disablescrolltomessenger` (dřív se díky chybné podmínce neodrolovala nikdy);
  `scrollToMessenger()` nespadne na stránce bez `#messenger`; `ajaxprogress.js` pozná češtinu
  podle `lang="cs"` i `cs_CZ`
- odstraněna stránka a vzhled `NewBootstrap523` (nedokončený pokus, nahrazen výchozím Bootstrapem 5)
- `Pages/css`: výchozí cesty `static/css/site.css` / `static/scss/site.scss`

**Odstraněno (úklid nepoužívaného kódu):**

- moduly `Libs/GoogleGraph.pm` (Google Chart API je ukončené; jediný uživatel byl historický web `lz`),
  `Libs/jQuery/File/Upload.pm` (nikdo nepoužíval) a prázdný driver `Libs/MyDBI/DRIVER/Oracle.pm`
  (hodnota `dbdriver => "oracle"` teď skončí chybou "Unknown database driver")
- metody bez jediného použití: `Libs::Sites::validate` (pravidla `rules` se na vzhledy nikdy neposílala),
  `Libs::Pages::getPagesDir`, `Libs::Sites::getSitesDir`, `Libs::Services::getServicesDir`,
  `Libs::Entities::getEntitiesDir` (nahrazeno `Libs::Config::getModuleRoots`), `Libs::MyDBI::DAO::existsError`,
  `Libs::User::getLastParams`, `Libs::Validate::must_be_defined`, `isnot_equal_to`, `validate_numeric_vat`,
  `Services::UserAccount::getSessionValue`, `getGroupValue`
- šablony `templates/HttpHeader550.tmpl` a `HttpHeaderPDF.tmpl` (`printHttpHeader` je nikdy nevydával)
- z adresáře enginu (tehdy `core/`) zmizely `lib/Libs` (symlink pro Komodo debugger) a `sources/*` (archivy
  knihoven třetích stran — odkud je stáhnout, je v `PWE/README.md`), dále nepoužívané varianty Font Awesome
  (`assets/javascript/fontawesome-*`, `assets/images/fontawesome-*`, `assets/scss/fontawesome-*`; layouty
  potřebují jen `assets/css` a `assets/fonts`)

Web postavený na Bootstrapu 3 (např. historické weby ve `webapps-example/`) musí při přechodu
na tuto verzi buď přejít na Bootstrap 5, nebo si přebít sdílené šablony vlastními
(`templates/messenger.html`, `Services/DBTable/*.html` ve webu mají přednost) a nést si
vlastní kopii Bootstrapu 3 ve `static/`.

## 1.0.0 — 2026-11-08

- Engine přesunut z kořene repozitáře do samostatného adresáře enginu (tehdy `core/`, od 2.2.0 `PWE/`),
  weby ve `webapps/<web>` bez symlinků.
- Dva kořeny: `pwe.home` (web) + `pwe.core` (engine), `Libs::Config::getRoots/getModuleRoots/
  resolveFile/checkCoreVersion`; web vyjmenuje moduly enginu v `pwe.core_pages/core_sites/
  core_services/core_entities`, `pwe.require_core` hlídá verzi.
- Opravy chyb jádra a POD ke všem metodám — viz příloha na konci tohoto souboru.

## Příloha: opravy enginu před verzí 1.0.0 (2026-11-08)

Přehled chyb jádra nalezených a opravených při revizi enginu (původně v docs/12-testy-a-kvalita.md).

### Provedené opravy enginu (2026-11-08)

Všechny opravy jsou kryty testy v `t/` (viz `docs/18-testy.md`). Cesty k nástrojům a testům jsou níže
psané podle dnešního názvu adresáře enginu `PWE/`; v době ověření to byl `core/` (`core/tools/…`, `core/t/`).

Ověřeno 2026-11-08 (2. kolo): `tools/perl-compile.sh` bez chyb (vč. `tools/*.pl`), `tools/run-tests.sh`
15 souborů / 724 testů zelených; web vygenerovaný `tools/new-webapp.pl --db mariadb --examples` spuštěný přes
`tools/run-webapp.sh` s MariaDB: migrace `dbversion` 1–2, stránky default/kontakt (z `new-module.pl`)/formExamples/
NewBootstrap523/pweCreator 200, 404 pro neznámou stránku, `static/css/site.css` i `assets/javascript/pwe.js`
servírovány, `conf/web.conf` 401, `tools/pwe-cgi.sh` přes síť compose. První kolo (12 souborů / 547 testů) ověřilo
integrační běh `COMPOSE_PROFILES=mariadb docker compose up` (generic webapp,
MariaDB, nginx): migrace `dbversion` 1–3, stránky default/dbTableExamples/NewBootstrap523/
pweCreator 200, AJAX INSERT a toggle, validační chyba s textem z rb, upload s názvem
`../../evil.txt` uložen jen do upload adresáře, 404 pro neznámou stránku, CSS přes `systemPage`.

| Soubor | Oprava |
|--------|--------|
| `Libs/Log.pm` | Překlep `$self-- > info(...)` v `sendErrorReport` — při selhání odeslání reportu metoda spadla. |
| `Libs/Config.pm` | `getValue` vracelo default i pro hodnoty `0` a `''` (nešlo vypnout např. `tmpl.evalperl`). Nyní jen `undef` = nenastaveno. |
| `Libs/Pages.pm` | `registerResourceBundle`: `my @paths = []` vkládalo prázdnou referenci jako první cestu; `close(DIR)` místo `closedir`; neošetřený `opendir`. |
| `Libs/Pages.pm` | `getPnameCname` testovalo `$_` místo `$value` (fungovalo jen náhodou). |
| `Libs/Pages.pm` | Po pádu metody se stránka znovu načetla, ale bez injektáže `Site_*`/`Service_*` a bez resource bundlů → ztráta i18n textů. Přidáno `reloadPage`. |
| `Libs/Pages.pm` | `checkExist` dotazoval natvrdo `db1`; nyní přes DAO entity (její spojení/dbid). |
| `Libs/Pages.pm` | Reset iterátoru `each()` nad sdílenými hashi `replace`/`rules` (hash je atribut stránky a přežívá requesty). |
| `Libs/Pages.pm` | POD `callPageFunc` popisoval návratové kódy 0–4, skutečnost je 200/404/401/500/400. |
| `Libs/MyDBI.pm` | `createDAO`: `next` mimo smyčku při neznámém typu tabulky → `return undef`. `getDAO` s hashem bez `where` už nevolá `refreshTABLE` s prázdnou podmínkou. |
| `Libs/MyDBI/DAO.pm` | `existsInternalMethodName` kontrolovalo neexistující paket `Libs::DAO` — ochrana proti sloupci pojmenovanému jako interní metoda nikdy nefungovala. |
| `Libs/MyDBI/DAO.pm` | TINYINT sloupce: volalo se `$VALIDATE->is_tinyint($dbdriver, …)`, takže se validoval řetězec „mysql“ → TINYINT nešel nikdy zapsat. Nové `is_sql_tinyint`. |
| `Libs/MyDBI/DAO.pm` | `refreshTABLE`: větev „řádek nenalezen“ byla mrtvá (`ref({}) eq "HASH"`). |
| `Libs/MyDBI/DRIVER/MySQL.pm`, `Postgre.pm` | `setError()` bez statementu nemazal předchozí chybu (po `command`/`commit` „visela“ až do dalšího selectu). `DESTROY` na nepřipojeném objektu. Cesta k `logfile` relativně k `pwe.home` sjednocena. |
| `Libs/Validate.pm` | `is_email` odmítal TLD delší než 4 znaky a znak `+`; `is_sql_*` pro neznámý driver vracely `''` místo `undef`; `is_sql_boolen` pro MySQL vracel vždy chybu (TODO); přidán alias `is_sql_boolean` a `is_sql_tinyint`. |
| `Libs/Send.pm` | `hello` bral hodnotu z klíče `host`; volba `starttls` se ignorovala; `_validEmail` stejné TLD omezení; dvojí volání `_findInvalidEmail`. |
| `Libs/User.pm` | `flush`: `mkdir` nebyl rekurzivní → bez existujícího `opts_dir` se opts tiše neukládaly. `exportUserData`: `Storable` padal na GLOB (upload) → po každém uploadu spadl celý request (`exportParameters`). `saveUploadFile`: jméno souboru od klienta ořezáno na `basename` (ochrana proti `../`), kontrola `open`, `binmode`. `newRequest`: ošetřeno `undef` sid/HTTPS. |
| `Libs/Web.pm` | Expirace cookie byla vždy 100 dní (`http.cookie_expire_day` v konfiguracích není); nyní fallback na `http.cookie_expire_guest`. `convertToRewrite` odstraní i úvodní `_`. |
| `Entities/MailQueue/MailQueue.pm` | Getter `attachment` dekódoval `undef`. |
| `Libs/GoogleGraph.pm` | Překlepy `defcolorline`/`schorten`, volba `maxc` vs `maxv`. (Modul byl později odstraněn, viz 5. kolo.) |
| `Libs/jQuery/File/Upload.pm` | `Net::SSH2` se načítá až při použití scp. (Modul byl později odstraněn, nikdo ho nepoužíval.) |
| `Services/Email/Email.pm` | `addEmailToQueue` ignoroval klíč `textalt` (alternativní tělo se nikdy neuložilo); report administrátorovi obsahoval SQL s neexistující tabulkou `mail_queue` (správně `mailqueue`). |
| `Services/DBTable/DBTable.pm` | Návrat na stranu 1 při změně řazení/počtu řádků porovnával `existParam` (0/1) s uloženou hodnotou → podmínka platila vždy; nyní se porovnává hodnota parametru s uloženou. |
| `Libs/MyDBI.pm` | `reconnect`: `die` před `ping` → o jeden pokus víc než `trayconnect` a poslední pokus bez ověření, při nenastaveném `trayconnect` `die` hned bez pingu. `createDAO`: při plném poolu dostal nesdílený DAO spojení 0 a při zániku ho **odemkl** (sdílené spojení pak mohl dostat další DAO) — nyní se DAO označí jako sdílený. |
| `Libs/MyDBI/DRIVER/MySQL.pm`, `Postgre.pm` | `commit`/`rollback` vracely stav ze `setError()` (SQLSTATE) místo výsledku DBI; log `Commit … result:` tak tiskl nesmysl. |
| `Libs/Pages.pm` | `checkExist`/`checkParameters`/`checkUnique` vracely při chybějícím `entity`/`primary` **řetězec** místo pole chyb → metoda `error` stránky spadla na `@{$error}` (500). |
| `Libs/User.pm` | `getValue` bez podklíče vracelo `undef` místo defaultu pro existující, ale nenastavený atribut (`getActivePage()` → `undef` místo `default`); mrtvý kód v `delOpts`. |
| `Libs/GoogleGraph.pm` | `GetMaxCount` porovnával referenci na pole místo počtu prvků. (Modul odstraněn.) |
| `assets/javascript/pwe.js` | Po AJAX JSON odpovědi s messengerem se nikdy neodrolovalo na `#messenger` (`.find(...)` je vždy pravdivé, chyběl `.length`); `scrollToMessenger` padal bez `#messenger`. Doplněny popisy všech funkcí (`getAjaxAppender` mělo „TODO: dopsat popis“). |
| POD (kontrola autorových popisků) | Všech 167 původních `=head2` bloků autora enginu zkontrolováno proti aktuálnímu kódu a přepsáno (zastaralé signatury — `sendErrorReport`, `genTableData`, `addResourceBundlePagePath`, `setMessenger`, `command`, `lastInsertID`…, chybné příklady, překlepy, slovosled, MySQL-ismy v Postgres driveru). `registerResourceBundle` označeno `[Private]`, driverové metody dostaly `[Public]`/`[Private]`. |
| POD | Chybné názvy hlaviček (`readOpts`→`readFile`, `importOpts`, `exportOpts`, `writeOpts`, `ConvertToRewrite`, `GetDAO`, `SetLink`→`SetLine`), neplatné direktivy `=DB`/`=README`/`=DESCRIPTIONS`. Doplněny `=head2` popisky ke **všem** metodám a `=head1 NAME` ke všem modulům. |
