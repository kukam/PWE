# 21 — Nový web podle zadání (postup pro AI asistenta i vývojáře)

Jak se dostat od zadání („udělej web pro …“) k běžícímu webu nad enginem PWE. Závazná
pravidla pro AI asistenty jsou v [`../AGENTS.md`](../AGENTS.md); tato kapitola je pracovní
postup s kontrolními seznamy. Kompletní příklad výsledku je [12 — Tutoriál](12-tutorial-ukolnicek.md).

## 0. Zásady

- **Engine se nemění.** Adresář enginu `PWE/` (v kořeni repozitáře) zůstává beze změny; chyba
  enginu se opravuje zvlášť (s regresním testem), ne obcházením ve webu. Modul enginu, který
  nevyhovuje, web přebije vlastním modulem stejného jména.
- **Pracuje se jen ve `webapps/<nazev>/`.** Nástroje generují kostru, ručně se píše obsah.
- **Engine běží v kontejneru** (`make …`). Na hostiteli je potřeba Docker s `docker compose`, `make`
  a libovolný Perl 5 (stačí jádro, bez závislostí enginu) — spouštějí se jím jen skripty
  `PWE/tools/*.pl`, které si zbytek odbaví v kontejneru; závislosti enginu se na hostitele neinstalují.
- **Image mají tag verze enginu** — obsah `PWE/VERSION` (stack běží v závislostním image
  `ghcr.io/kukam/pwe-<profil>:<verze>`, web bez databáze v `pwe-base`, nástroje
  v `ghcr.io/kukam/pwe-debugger:<verze>`; druhý tag každého image je `latest`, tagy podle větve gitu
  neexistují). Tyto image nesou jen závislosti — engine i web dostávají mountem repozitáře. Když Docker hlásí `pull access denied`,
  `manifest unknown`, u `ghcr.io` také `denied` nebo `403 Forbidden`, image této verze
  v registru nejsou: jednou spusť `make images` (sestaví je lokálně; po každém zvýšení `PWE/VERSION`
  znovu), nebo pracuj s naposledy publikovanými image (`PWE_IMAGE_TAG=latest make …`).
  Image se kvůli webu neupravují — knihovna navíc (např. `LWP::UserAgent` = `libwww-perl`; HTTPS
  klient v image je `HTTP::Tiny`, cizí API volej službou `Http`) patří do `Dockerfile` webu
  ([17 — Nasazení](17-nasazeni.md#přidání-knihovny)). `Dockerfile` webu vytváří generátor (jediný
  `FROM` závislostního image — `pwe-<profil>`, bez databáze `pwe-base` —, engine a web se do image
  kopírují z repozitáře, sestavuje se z jeho kořene) a ručně se nepíše; vlastní `entrypoint.sh` web
  nemá (dědí ho z image), `WEB` je u `make new` a `make module` povinný.
- **Necommituje se**, pokud o to uživatel výslovně nepožádá.

## 1. Rozbor zadání

Než se něco vygeneruje, rozhodni (a do odpovědi uživateli napiš):

| Otázka | Vede k |
| --- | --- |
| Ukládají se data (záznamy, objednávky, uživatelé, přihlášení)? | **ano** → `--db mariadb` (nebo mysql/postgres); **ne** → web bez DB (`save_opt_to = file`) |
| Jaké stránky (obrazovky) web má? | seznam `Pages/<nazev>` a akce (`func`) každé stránky |
| Jaké jazyky? | `--lang CZE,EN` → `rb.tmpl` + `rb_EN.tmpl` všude |
| Je potřeba přihlášení / role? | účty více uživatelů (registrace, zapomenuté heslo) → `--accounts` u `make new` (jen s `--db`): stránka `account`, služba `Accounts`, entita `Account`; jediný správce → `Services/UserAccount` s `login`/`logout` (vzor v tutoriálu). Akce s `['user']`, `['admin']` |
| Posílají se e-maily? | `Email` + `MailQueue` z enginu, tabulka `mailqueue`, `pwe.smtp_servers`, cron akce |
| Jaký vzhled? | `Sites/Default/layout_*.html` + `static/css/site.css` (Bootstrap 5.3.8 z enginu) |
| Co má být veřejné a co jen pro správce? | `func` → skupiny, `[% IF group.admin %]` v šablonách |

Název webu: krátký, bez diakritiky, s příponou `.web` (`rezervace.web`).

## 2. Kostra

```bash
make new WEB=rezervace.web ARGS='--title "Rezervace sálu" --lang CZE,EN --db mariadb'
```

Vznikne úvodní stránka, vzhled, služba účtu, konfigurace, migrace (tabulky `session` a `throttle`),
`Dockerfile` (image webu: závislostní image `pwe-<profil>`, bez databáze `pwe-base`, + engine
z repozitáře + web), `README.md`
([03 — Struktura webu](03-struktura-webu.md)). Bez `--db` web bez databáze.
Hotové stránky k okopírování jsou v dokumentaci: [Ukázky](ukazky/README.md) (web bez databáze i s databází,
jedna stránka na kapitolu, úplné soubory) a [12 — Tutoriál](12-tutorial-ukolnicek.md) (celý web od zadání).
Chceš-li je vidět běžet, sestav je: `make docs-web WEB=ukazky.web` a `make run WEB=ukazky.web PROFILE=static`.

Web vzniká s **bezpečnými výchozími hodnotami**: vývojový režim vypnutý (`pwe.development => 0`,
v `Dockerfile` navíc zapečené `PWE_CONF_pwe_development=0`), nahrávání souborů vypnuté, tělo requestu
nejvýš 1 MB, `.gitignore` pro vlastní repozitář webu. Nic z toho před nasazením „nepřepínej zpět“ —
naopak: co web potřebuje navíc (upload, větší limit), zapni vědomě v `conf/web.conf`.

## 3. Konfigurace

V `conf/web.conf` zkontroluj `http.name/title/keywords/description`, `http.cookie_name` (unikátní),
`http.languages`, `web.email_admin`, `pwe.smtp_servers`. `pwe.development` nech na **0**; pro vývoj
ho zapni jen lokálně řádkem `PWE_CONF_pwe_development=1` v `conf/local.env` (soubor není v gitu ani
v image). Web s uploadem: `pwe.cgi_disableupload => 0` a `pwe.cgi_maxfilesize` podle potřeby.
Vlastní klíče aplikace patří do sekce `web`. Hesla ne do souborů — `PWE_CONF_*`.

## 4. Databáze

Každá tabulka = nová položka v `conf/<driver>.dbversion` (pro každý podporovaný driver; generátor
zakládá tabulky `session` a `throttle`, vlastní kroky začínají číslem 3, u PostgreSQL číslem 4 — web
založený s `--accounts` má za nimi ještě kroky účtů a vlastní kroky začínají číslem 6, u PostgreSQL
číslem 9; první volné číslo uvádí komentář na začátku souboru), entita
`make module TYPE=entity WEB=<web> NAME=<Entita> ARGS='--table <tabulka>'`, logika ve službě
`make module TYPE=service WEB=<web> NAME=<Sluzba>`. Sloupce `created`/`updated` v tutoriálovém
tvaru plní entita sama. Vlastní validace sloupce = přepsaný setter v entitě
([09 — Databáze a entity](09-databaze-a-entity.md)).

## 5. Vzhled

`Sites/Default/layout_body.html` — menu (položka pro každou stránku, aktivní podle `idp`),
`<div id="messenger">`, `[% INCLUDE $html_main %]`; `layout_header.html` — title, meta, CSS/JS;
`rb*.tmpl` — texty menu; `static/css/site.css` — styly. Data pro každou stránku (přihlášený
uživatel, košík) do `Sites/Default/Default.pm::getDefaultTemplateValues` ([07](07-vzhled-site.md)).

## 6. Stránky

```bash
make module TYPE=page WEB=rezervace.web NAME=rezervace ARGS='--site Default --services UserAccount,DBTable,Rezervace'
```

Pak v modulu: akce a práva v `func`, validace deklarativně (`defined`, `validate`, `rules`,
`error`), render přes `$WEB`, AJAX podle potřeby; HTML do `main.html` (+ fragmenty), texty do
`rb*.tmpl` pro všechny jazyky ([04](04-stranky.md), [05](05-validace.md), [10](10-ajax.md)).
Služba `UserAccount` z `--services` se stránce injektuje do `$USER` (`$USER->getAccount()`), ostatní
služby do vlastní proměnné (`$DBTABLE`, `$REZERVACE`). Stránku bez vzhledu — JSON API, úlohu cronu,
adresu pro cizí systém — založ s `--site none`: nemá injektor `Site_*` ani šablony `main.html`
a `msg.html` ([04](04-stranky.md#stránka-bez-vzhledu-api-cron-callbacky)).

Seznam přes `genTable`: služba `DBTable` si nic neukládá — stranu a řazení nese adresa. Tabulce dej
`name` (z něj je `tableid`; pravidlo `qr/\A<název>\z/`), volbu `ordercolumns`, `page` a `func`
výslovně (odkazy pak vedou na akci seznamu, i když tabulku vykresluje akce formuláře) a filtr stránky
předej ve volbě `appendurl`
([09](09-databaze-a-entity.md#stránkované-tabulky-servicesdbtable)).

## 7. Přihlášení

Vygenerovaná `Services/UserAccount` má vývojovou zkratku: **jen ve vývojovém režimu**
(`PWE_CONF_pwe_development=1` v `conf/local.env`) dá každému návštěvníkovi skupinu `admin`; v provozním
režimu, který je výchozí, je každý host. Účty více uživatelů
(přihlášení e-mailem a heslem, registrace s potvrzením e-mailu, zapomenuté heslo, změna hesla)
nepiš znovu: web založ s volbou `--accounts` a použij stránku `account` a službu `Accounts` z enginu
([11 — Účty](11-uzivatele-a-prava.md#účty)); vzhled formulářů a texty změní stejnojmenné soubory
v `Pages/account/` webu. Pro jediného správce stačí vzor z tutoriálu (`login`/`logout` nad DB session,
sloupec `admin`; stránka `prihlaseni`).

## 8. Ověření

```bash
make check WEB=rezervace.web                           # VYSLEDEK: bez chyb
make run   WEB=rezervace.web PROFILE=mariadb ARGS=-d   # http://127.0.0.1:7778/
PWE/tools/run-webapp.sh rezervace.web mariadb logs --no-color fcgi | grep '\[E\]'   # chyby v logu (nic = v pořádku)
curl -s 'http://127.0.0.1:7778/?page=rezervace&func=default' | head
```

Po změně `.pm` → `make restart`. Šablony a `rb*.tmpl` se načítají při requestu. `make logs` log
sleduje (`logs -f`) a sám neskončí — hodí se do druhého terminálu, ne do roury s `grep`.

## 9. Předání

Do `webapps/<nazev>/README.md` doplň, co web dělá, jaké má stránky, jak se spouští a co zbývá.
Uživateli shrň rozhodnutí z kroku 1, seznam stránek, co je hotové a otevřené body (SMTP,
produkční `development => 0`, skutečné účty, `http.base_url` se schématem, úloha odesílající frontu
e-mailů).

Provoz webu popisuje [17 — Nasazení](17-nasazeni.md): image webu se staví z jeho `Dockerfile`
([Image vlastního webu](17-nasazeni.md#image-vlastního-webu)), úplné sestavení pro jeden stroj —
nginx, procesy enginu, databáze a úloha cronu — je v oddílu
[Provozní stack](17-nasazeni.md#provozní-stack-docker-compose) a před spuštěním se prochází
[produkční checklist](17-nasazeni.md#produkční-checklist).

## Mapování požadavků na konstrukce PWE

| Požadavek | Jak v PWE | Kde |
| --- | --- | --- |
| několik statických stránek | web bez DB; `Pages/<x>` s `main.html`; menu v `layout_body.html` | [02](02-rychly-start.md), [07](07-vzhled-site.md) |
| formulář (kontakt, poptávka) | akce s `defined`/`rules`/`error`, messenger; odeslání přes `Email` | [05](05-validace.md), [13 §1, §8](13-cookbook.md) |
| evidence záznamů (seznam, přidání, úprava, smazání) | `--db`; entita + migrace; služba s CRUD; seznam přes `genTable`; AJAX akce | [12](12-tutorial-ukolnicek.md), [09](09-databaze-a-entity.md) |
| přihlášení, role, administrace | služba `Accounts` a stránka `account` (`--accounts`), skupiny, `func => ['user']` / `['admin']`, DB session; jediný správce `UserAccount::login` | [11](11-uzivatele-a-prava.md#účty) |
| upload souborů / obrázků | `saveUploadFile`, `pwe.upload_dir`, `Libs::Pics` | [13 §2](13-cookbook.md) |
| vícejazyčný web | `http.languages`, `rb_<LANG>.tmpl`, akce `setlanguage` | [06](06-sablony-a-i18n.md) |
| interaktivita bez reloadu | `ajax_request`, `printAjaxLayout`, `href.tmpl`, atributy `data-pwe-ajaxform`, `data-pwe-confirm`, `data-pwe-autosubmit` | [10](10-ajax.md) |
| e-mailové notifikace | `Email` + `MailQueue` + cron akce `sendAllEmail` | [08](08-sluzby.md), [13 §8–9](13-cookbook.md) |
| plánované úlohy | stránka volaná z CLI v CGI režimu | [13 §9](13-cookbook.md) |
| export dat | `type => 'csvdown'`, `file` | [13 §13](13-cookbook.md) |
| více vzhledů / sekcí | další `Sites/<X>` s `--parent`, injektor `Site_X` | [07](07-vzhled-site.md) |
| vlastní chybové stránky | vlastní `Pages/errorPage` nebo `http.layout_error_*` | [13 §10](13-cookbook.md) |
| `sitemap.xml` a `robots.txt` | služba `Sitemap` + stránka `sitemap`, zdroje adres ve službách webu | [08](08-sluzby.md#sitemap--sitemapxml-a-robotstxt), [13 §35](13-cookbook.md) |
| čitelné adresy (`/clanek/jak-na-to`) | tabulka `http.routes`, odkazy přes `pwe.url`, soubory přes `web_root` | [04](04-stranky.md#hezké-adresy-httproutes), [13 §34](13-cookbook.md) |
| stav bez databáze (košík) | `setOpts/getOpts` | [11](11-uzivatele-a-prava.md), [13 §11](13-cookbook.md) |

## Kontrolní seznam generovaného kódu

- Adresář = název `.pm` = poslední část balíčku a název je identifikátor Perlu (bez pomlčky
  a tečky); `rb.tmpl` + `rb_<LANG>.tmpl` pro každý jazyk, končí prázdným řádkem; klíče, které šablony
  používají, existují.
- Modul psaný ručně (bez `make module`) vychází z úplné kostry v dokumentaci —
  [stránka](04-stranky.md#kostra), [vzhled](07-vzhled-site.md#modul-vzhledu),
  [služba](08-sluzby.md#kontrakt), [entita](09-databaze-a-entity.md#definice): přesné pořadí
  argumentů konstruktoru, proměnná každé injektované služby v seznamu `my (…)`, blok `KOMODO`, POD.
- Akce končí `return;` (číselná návratová hodnota 400–599 by připojila chybovou stránku; chybový kód
  se vrací před prvním výstupem); atributy
  mají tvar `$self->{'error'}->{<akce>}`, `$self->{'func'}->{<akce>} = []`.
- Web má vzhled `Default` a stránky `errorPage` a `systemPage` (vlastní, nebo v `pwe.core_*`).
- Akce, která mění data, přijímá jen POST (`$self->{'method'}->{<akce>} = ['POST'];` — jiná metoda
  = 405) a změna se odesílá formulářem, ne odkazem; formulář vkládá `[% INCLUDE templates/csrf.html %]`
  (`make check` na formulář bez tokenu upozorní). Po zápisu `$DBI->commit` a přesměrování
  `$WEB->redirect($WEB->url(…))`.
- Žádné `use Libs::…` mimo blok `KOMODO`; závislosti přes konstruktor a `Site_X`/`Service_X`;
  každý injektovaný modul existuje (web nebo `core_*`).
- Validace deklarativně + metoda `error` u **každé** akce s validací (web z generátoru má
  `pwe.strict_validation => 1`: bez ní chyba validace končí 400); validuje se každá hodnota, kterou
  akce čte; parametry přes `$USER->getParam("x", 0, $default)`.
- POST formuláře mají `page`/`func` ve skrytých polích; AJAX formuláře `id` a atribut `data-pwe-ajaxform`.
- Šablony nemají skript ani styl napsaný přímo ve stránce (`<script>` bez `src`, `onclick`, `style="…"`) —
  politika `http.csp` z generátoru je nedovoluje; vlastní kód je v `static/js/`, styly v `static/css/site.css`.
- Výstup uživatelských dat přes `| html` (v adrese `| uri`, v JavaScriptu `| js`/`| json`); hlavička
  vzhledu vkládá `templates/meta.html`.
- Přihlášení: po úspěchu `regenerate()` / `regenerateSid()`, odhlášení `destroySession()` formulářem
  POST; hesla a tokeny se porovnávají `secure_compare`.
- Bootstrap 5 markup (`data-bs-*`, `btn-close`, `row/col`, `text-bg-*`), Font Awesome 6 ikony,
  `$(function(){…})`; žádné třídy Bootstrapu 3.
- Komentáře a POD v `.pm` česky bez diakritiky; texty pro uživatele jen v `rb*.tmpl`.
- Před předáním: `pwe.development` je 0 (`make check` vypíše `OK   pwe.development vypnuty`),
  žádné ukázkové stránky enginu v `pwe.core_pages` (`ajaxExamples`, `formExamples`, `responsive`), unikátní
  `http.cookie_name`, `web.email_admin`;
  repozitář webu má `.gitignore` (generátor ho vytváří) dřív, než proběhne první `git add`.
- Image z `Dockerfile` webu běží vždy v provozním režimu (`ENV PWE_CONF_pwe_development=0`); starší
  `Dockerfile` bez tohoto řádku `make check` ohlásí.

## Definition of Done

1. `make check WEB=<web>` končí `VYSLEDEK: bez chyb` (varování vyřešena nebo vysvětlena).
2. Každá stránka odpoví 200 na `?page=<x>&func=default`, neznámá stránka 404, chráněné akce 401
   pro nepřihlášené (403 pro přihlášeného bez potřebné skupiny), akce měnící data 405 na GET a 403
   na POST bez tokenu.
3. V logu nejsou `[E]` z běžného procházení (kromě validačních chyb vstupu).
4. Formuláře: validační chyba zobrazí text z `rb` (ne `[msg.…]`), úspěch flash zprávu.
5. Všechny jazyky mají kompletní texty.
6. `make test` a `make compile` stále procházejí (pokud se sahalo do enginu).
7. `README.md` webu popisuje účel, stránky, spuštění a otevřené body.

## Nástroje

Přehled `make` cílů a skriptů enginu `PWE/tools/*` s volbami: [16 — Nástroje a ladění](16-nastroje.md).
Kostry modulů zakládá `make module`; engine žádný generátor kódu v prohlížeči nemá.
