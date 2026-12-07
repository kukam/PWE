# PWE example-db.web

> **Vzorový web enginu — jen ke čtení.** Základ vznikl generátorem
> (`make new WEB=example-db.web ARGS='--db mariadb --examples'`); navíc má stránku `dbTableExamples`
> (formulář + stránkovaná tabulka nad `Services::DBTable`), službu `Accounts` a entitu `User`
> (tabulka `users` a další kroky migrace v `conf/<profil>.dbversion`). Ukázkové stránky včetně
> zakládání uživatelů jsou dostupné komukoli (soubory v ukázce formuláře smí nahrávat jen přihlášený
> uživatel, bez přihlášení jen ve vývojovém režimu) — web není určen pro veřejný provoz. Vlastní web
> zakládej generátorem, ne kopií tohoto adresáře.

Web postavený nad enginem [PWE](../../docs/README.md), varianta s databází (`conf/mariadb.conf`, migrace `conf/mariadb.dbversion`, session v DB přes `Services::Session`).
Jazyky: CZE, EN. Vygenerováno skriptem `PWE/tools/new-webapp.pl`.

## Spuštění

```bash
make run WEB=example-db.web PROFILE=mariadb         # docker compose, web na http://127.0.0.1:7778/
make cgi WEB=example-db.web Q='page=default&func=default'   # jeden request bez serveru (CGI režim)
make check WEB=example-db.web                           # kontrola konvencí, perl -c, smoke test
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
| `Pages/dbTableExamples/` | ukázka práce s databází: založení uživatele a přepnutí stavu (jen POST — atribut `method`, token proti CSRF z `templates/csrf.html`, validace vstupu, po zápisu přesměrování) a stránkovaná tabulka `Services::DBTable` (řadit lze jen podle sloupců z `ordercolumns`); hodnoty z databáze se tisknou přes `| html` |
| `Services/Accounts/`, `Entities/User/` | služba nad entitou `User` (tabulka `users`) |
| `Services/UserAccount/` | účet a skupiny uživatele; přihlášení doplň do `newRequest` (jen ve vývojovém režimu `pwe.development = 1` má každý návštěvník skupinu `admin`) |
| `Pages/docs/`, `Pages/doc*/` | stránky dokumentace pro vývojáře (`--examples`): rozcestník `?page=docs` a jedno téma na stránku, zdrojový kód vedle živého výsledku |
| `Services/DocSource/` | služba stránek dokumentace: seznam témat a úseky zdrojového kódu čtené ze souborů webu (značky `doc:begin` / `doc:end`) |
| `Services/DocNotes/`, `Entities/DocNote/` | služba a entita stránky `docEntity` (tabulka `doc_notes`); tabulku `doc_peaks` s ukázkovými daty čtou stránky `docDao` a `docDBTable` |
| `static/css/site.css` | vlastní styly a obrázky (Bootstrap, jQuery a `pwe.js` se servírují z enginu, `PWE/assets`) |
| `conf/web.conf` | konfigurace webu včetně toho, co se bere z enginu |
| `Dockerfile` | image webu = závislostní image + engine + web: `FROM ghcr.io/kukam/pwe-mariadb:<tag>` (jen knihovny enginu a ovladač databáze, bez kódu enginu; tag = verze enginu nebo `latest`, argument `PWE_IMAGE_TAG`), engine se kopíruje z adresáře `PWE/` repozitáře do `/PWE/PWE` a web do `/PWE/webapps/example-db.web`; `CMD perl /PWE/PWE/pwe.fcgi`. Sestavuje se z kořene repozitáře: `docker build -f webapps/example-db.web/Dockerfile .` (podrobnosti v záhlaví souboru). Vstupní skript (entrypoint) se dědí ze základního image — podle `PWE_PROFILE` nasměruje `conf/database.conf` a založí dočasné adresáře; web vlastní `entrypoint.sh` nemá |

## Vývojový režim a provoz

Web se generuje s bezpečnými výchozími hodnotami (`conf/web.conf`): `pwe.development => 0`, nahrávání souborů zapnuté jen kvůli ukázce `formExamples` (`pwe.cgi_disableupload => 0`, tělo requestu nejvýše 10 MB — bez ukázek vrať `1` a 1 MB),
ochrana proti CSRF zapnutá (`http.csrf_check => 1`), cookie session `HttpOnly`, `SameSite=Lax` a při HTTPS
`Secure` (`http.cookie_*`), bezpečnostní hlavičky odpovědí (`http.security_headers`), přísná validace vstupu
(`pwe.strict_validation`, `pwe.utf8_check`) a jen metody `GET`, `HEAD`, `POST`, `OPTIONS` (`http.allowed_methods`).

- **Formuláře a zápis**: formulář s `method="POST"` musí obsahovat `[% INCLUDE templates/csrf.html %]`
  (skryté pole `csrf_token`), jinak engine odpoví 403. AJAX z `pwe.js` posílá token sám — bere ho z hlavičky
  dokumentu (`[% INCLUDE templates/meta.html %]` v `Sites/Default/layout_header.html`). Akci, která mění data,
  omez na POST: `$self->{'method'}->{'<akce>'} = ['POST'];` (jiná metoda = 405). Hodnoty z requestu, databáze
  a konfigurace tiskni v šablonách přes `| html`.
- **Sondy**: `GET /healthz` (`pwe.health_path`) odpoví `ok` bez session; ověří i spojení s databází (při výpadku 503).
- **Vývojový režim** (výpis dat šablon `DataDump`, skupina `admin` pro každého návštěvníka) zapni jen
  na svém stroji: řádek `PWE_CONF_pwe_development=1` v souboru `conf/local.env` (čte ho `make run`,
  do gitu ani do image se nedostane). Image z `Dockerfile` má zapečené `PWE_CONF_pwe_development=0`.
- **Nahrávání souborů**: `pwe.cgi_disableupload => 0`, limit `pwe.cgi_maxfilesize` podle potřeby
  (stejný limit nastav ve webserveru) a u `$USER->saveUploadFile` vždy omez typ souboru.
- **Vlastní repozitář webu** má připravený `.gitignore` (dočasná data, `conf/local.env`, soukromé klíče).
- Před nasazením projdi [produkční checklist](../../docs/17-nasazeni.md#produkční-checklist).

## Stránky dokumentace

Položka menu **Dokumentace** (`?page=docs&func=default`) vede na rozcestník stránek, které vysvětlují
vždy jedno téma a ukazují zdrojový kód vedle živého výsledku:

| Stránka | Téma |
|---------|------|
| `docPage` | stránka a akce (`func`), registrace akcí, návratové kódy, skupiny |
| `docValidation` | validace vstupu: `defined`, `rules`, `error`, texty chyb |
| `docTemplates` | šablony a texty: Template Toolkit, `rb.tmpl`, jazyky, escapování (filtry `html`, `uri`, `attr`, `js`, `json`) |
| `docForms` | formuláře: POST, atribut `method`, token proti CSRF, přesměrování po zápisu |
| `docAjax` | AJAX: `pwe.js`, `printAjaxLayout`, fragment HTML, formulář odeslaný AJAXem |
| `docMessages` | zprávy uživateli: `setMessenger`, zpráva po přesměrování, zpráva v odpovědi AJAX |
| `docSite` | vzhled: modul `Sites/Default`, soubory `layout_*.html`, `setMeta`, jiný layout pro jednu akci |
| `docServices` | služby: injektor `Service_X`, vlastní služba, `newRequest`, validátor ve službě |
| `docDao` | databáze: `$DBI->select` s vázanými hodnotami, `getDAO` |
| `docEntity` | entity: založení, změna a smazání řádku přes `$ENTITIES`, zápis jen POST |
| `docDBTable` | stránkovaná tabulka `Services::DBTable`: `ordercolumns`, stránkování, filtr |
| `docSession` | session v databázi: `Services::Session`, nové ID session, odhlášení |

Kód na stránce není opsaný do šablony: služba `Services/DocSource` ho čte ze skutečných souborů webu —
úsek mezi řádky se značkami `# doc:begin nazev` a `# doc:end nazev` (v šabloně `[% # doc:begin nazev %]`)
— a šablona ho tiskne přes `| html` (`[% INCLUDE Services/DocSource/source.html src=doc.source.nazev %]`).
Co stránka ukazuje, je tedy kód, který na ní právě běží. Cesty k souborům jsou pevné řetězce v kódu stránky,
nikdy hodnota z requestu.

Stránka `docEntity` zapisuje do tabulky `doc_notes`: každý návštěvník vidí a mění jen své poznámky (podle session),
nejvýš 5 na návštěvníka a 500 celkem, starší než den se mažou. Ostatní stránky do databáze nezapisují nic
kromě session, kterou si engine ukládá sám.

Stránky fungují v provozním režimu pro nepřihlášeného návštěvníka. Do vlastního webu nepatří: před provozem
smaž `Pages/docs`, `Pages/doc*`, `Services/DocSource`, `Services/DocNotes`, `Entities/DocNote`, položku menu
v `Sites/Default/layout_body.html` a text `rb.menu_docs` v `Sites/Default/rb*.tmpl` (tabulky `doc_peaks` a `doc_notes`
z `conf/<profil>.dbversion` pak nikdo nepoužívá).

## Nová stránka

```bash
make module TYPE=page WEB=example-db.web NAME=mojeStranka ARGS='--site Default --services UserAccount'
```

Postup a pravidla: [docs/21-novy-web-podle-zadani.md](../../docs/21-novy-web-podle-zadani.md),
kontrakt stránky: [docs/04-stranky.md](../../docs/04-stranky.md), kompletní příklad webu: [docs/12-tutorial-ukolnicek.md](../../docs/12-tutorial-ukolnicek.md).
