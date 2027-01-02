# 21 — Nový web podle zadání (postup pro AI asistenta i vývojáře)

Jak se dostat od zadání („založ mi web pro …“) v prázdném repozitáři k běžícímu webu nad enginem PWE. Závazná
pravidla pro AI asistenty jsou v [`../AGENTS.md`](../AGENTS.md); tato kapitola je pracovní postup
s kontrolními seznamy. Kompletní příklad výsledku je [12 — Tutoriál](12-tutorial-ukolnicek.md).

## Jak zadat web AI asistentovi

V repozitáři webu připoj engine jako submodul do adresáře `PWE/` ([02 — Rychlý start](02-rychly-start.md))
a asistentovi napiš, co má vzniknout. Zadání má říct název, jazyky, databázi, přihlašování a stránky:

```text
Založ mi web „rezervace“ nad enginem PWE, který je v adresáři PWE/. Řiď se souborem PWE/AGENTS.md
a postupem v PWE/docs/21-novy-web-podle-zadani.md.
Název webu je „Rezervace sálu“, jazyky čeština a angličtina, databáze MariaDB, uživatelé se registrují.
Stránky: kalendář rezervací, moje rezervace, správa sálů jen pro správce.
Založ i vývojový stack v Docker Compose, Makefile, Dockerfile, hodnoty pro Kubernetes a workflow, které vydá image.
```

Zbytek kapitoly je postup, podle kterého asistent (nebo vývojář) web založí.

## 0. Zásady

- **Engine se nemění.** Submodul `PWE/` zůstává beze změny; chyba enginu se opravuje v jeho repozitáři
  (s regresním testem), ne obcházením ve webu. Modul enginu, který nevyhovuje, web přebije vlastním modulem
  stejného jména.
- **Soubory webu patří do kořene repozitáře**, vedle adresáře `PWE/`. Engine nemá generátor ani skripty pro
  web — vše potřebné vzniká z kapitol [23](23-kostra-webu.md) a [24](24-prostredi-webu.md).
- **Kostru opisuj přesně, nevymýšlej ji.** Bloky v kapitolách 23 a 24 jsou úplné soubory ověřené testem
  enginu. Mění se jen texty z tabulek „Co nahradit“ a to, co vyžaduje zadání.
- **Engine běží v kontejneru.** Na hostiteli je potřeba jen Docker s `docker compose`, `make` a `git`.
- **Image závislostí se kvůli webu neupravují.** Knihovna navíc patří do `Dockerfile` webu
  ([17 — Přidání knihovny](17-nasazeni.md#přidání-knihovny)); HTTPS klient je služba `Http` enginu.
- **Necommituje se**, pokud o to uživatel výslovně nepožádá.

## 1. Rozbor zadání

Než něco vznikne, rozhodni (a do odpovědi uživateli napiš):

| Otázka | Vede k |
| --- | --- |
| Ukládají se data (záznamy, objednávky, uživatelé)? | **ano** → varianta `mujweb-db`; **ne** → `mujweb` |
| Je potřeba přihlášení / role? | účty více uživatelů (registrace, zapomenuté heslo) → varianta `mujweb-ucty`, s přihlášením přes Google, Seznam apod. `mujweb-identita`; jediný správce → `Services/UserAccount` s `login`/`logout` (vzor v [tutoriálu](12-tutorial-ukolnicek.md)). Akce s `['user']`, `['admin']` |
| Která databáze? | MariaDB je v kapitole 24 v plném znění, MySQL a PostgreSQL mají [tabulku rozdílů](24-prostredi-webu.md#mysql-a-postgresql) |
| Jaké stránky (obrazovky) web má? | seznam `Pages/<nazev>` a akce (`func`) každé stránky |
| Jaké jazyky? | `http.languages` → `rb.tmpl` + `rb_<JAZYK>.tmpl` všude |
| Posílají se e-maily? | služba `Email` a entita `MailQueue` z enginu, tabulka `mailqueue`, `pwe.smtp_servers`, akce cronu |
| Jaký vzhled? | `Sites/Default/layout_*.html` + `static/css/site.css` (Bootstrap 5.3.8 z enginu) |
| Co má být veřejné a co jen pro správce? | `func` → skupiny, `[% IF group.admin %]` v šablonách |
| Kde web poběží? | image a workflow vždy; `kubernetes/` nebo [provozní stack](17-nasazeni.md#provozní-stack-docker-compose) |

Název webu: malá písmena, číslice a pomlčka, bez diakritiky (`rezervace`). Používá se jako název stacku,
image `pwe-rezervace` i releasu v Kubernetes.

## 2. Založení souborů

1. Zkontroluj, že je v `PWE/` engine (`PWE/VERSION`) a že submodul stojí na tagu verze
   (`git -C PWE describe --tags --exact-match`). Závislostní image mají tag verze enginu, mimo tag se image
   webu nevydá.
2. Vyber variantu v [kapitole 23](23-kostra-webu.md) a založ její soubory. Varianty na sebe navazují: web
   s databází = soubory oddílu 1 a změny oddílu 2, web s účty navíc oddíl 3.
3. Založ soubory prostředí z [kapitoly 24](24-prostredi-webu.md): `.gitignore` (před prvním `git add`),
   `Makefile`, `docker-compose.yml`, `docker/nginx.conf.template`, `Dockerfile`, `.dockerignore`, `VERSION`,
   `.github/workflows/image.yml`, `kubernetes/`, `AGENTS.md`, `CLAUDE.md` a `README.md`. Web bez databáze má
   rozdíly v oddílu [Web bez databáze](24-prostredi-webu.md#web-bez-databáze).
4. Nahraď texty z obou tabulek „Co nahradit“ a ověř, že nezůstaly:
   `grep -rniE 'mujweb|muj-ucet|Můj web' . --exclude-dir=PWE --exclude-dir=.git`.
5. Spusť `make check` a `make run`. Teprve nad běžící kostrou piš stránky.

Obsah kopíruj ze souborů kapitol beze změny odsazení; bloky `diff` proveď ručně (`+` přidat, `-` odebrat).
Soubory `rb*.tmpl` končí prázdným řádkem.

## 3. Konfigurace

V `conf/web.conf` zkontroluj `http.name/title/keywords/description`, `http.cookie_name` (unikátní),
`http.languages`, `web.email_admin`, `pwe.smtp_servers`. `pwe.development` nech na **0**; pro vývoj
ho zapni jen lokálně řádkem `PWE_CONF_pwe_development=1` v `conf/local.env` (soubor není v gitu ani
v image). Web s uploadem: `pwe.cgi_disableupload => 0` a `pwe.cgi_maxfilesize` podle potřeby.
Vlastní klíče aplikace patří do sekce `web`. Hesla ne do souborů v gitu — `PWE_CONF_*`.

## 4. Databáze

Každá tabulka = nová položka v `conf/<driver>.dbversion` (pro každý podporovaný driver), číslovaná za kroky
kostry — první volné číslo uvádí komentář na začátku souboru. K tabulce patří
[entita](09-databaze-a-entity.md#definice) a logika ve [službě](08-sluzby.md#kontrakt). Sloupce
`created`/`updated` v tutoriálovém tvaru plní entita sama. Vlastní validace sloupce = přepsaný setter v entitě
([09 — Databáze a entity](09-databaze-a-entity.md)).

## 5. Vzhled

`Sites/Default/layout_body.html` — menu (položka pro každou stránku, aktivní podle `idp`),
`<div id="messenger">`, `[% INCLUDE $html_main %]`; `layout_header.html` — title, meta, CSS/JS;
`rb*.tmpl` — texty menu; `static/css/site.css` — styly. Data pro každou stránku (přihlášený
uživatel, košík) do `Sites/Default/Default.pm::getDefaultTemplateValues` ([07](07-vzhled-site.md)).

## 6. Stránky

Stránka = adresář `Pages/<nazev>/` s modulem podle [kostry](04-stranky.md#kostra), `main.html`, `msg.html`
a texty pro každý jazyk. V modulu: akce a práva v `func`, validace deklarativně (`defined`, `validate`,
`rules`, `error`), render přes `$WEB`, AJAX podle potřeby ([04](04-stranky.md), [05](05-validace.md),
[10](10-ajax.md)). Službu `UserAccount` stránka injektuje do `$USER` (`$USER->getAccount()`), ostatní služby
do vlastní proměnné (`$DBTABLE`, `$REZERVACE`). JSON API, úloha cronu nebo adresa pro cizí systém je
[stránka bez vzhledu](04-stranky.md#stránka-bez-vzhledu-api-cron-callbacky). Hotové stránky k okopírování
jsou v [ukázkách](ukazky/README.md).

Seznam přes `genTable`: služba `DBTable` si nic neukládá — stranu a řazení nese adresa. Tabulce dej
`name` (z něj je `tableid`; pravidlo `qr/\A<název>\z/`), volbu `ordercolumns`, `page` a `func`
výslovně (odkazy pak vedou na akci seznamu, i když tabulku vykresluje akce formuláře) a filtr stránky
předej ve volbě `appendurl`
([09](09-databaze-a-entity.md#stránkované-tabulky-servicesdbtable)).

## 7. Přihlášení

`Services/UserAccount` z kostry má vývojovou zkratku: **jen ve vývojovém režimu**
(`PWE_CONF_pwe_development=1` v `conf/local.env`) dá každému návštěvníkovi skupinu `admin`; v provozním
režimu, který je výchozí, je každý host. Účty více uživatelů (přihlášení e-mailem a heslem, registrace
s potvrzením e-mailu, zapomenuté heslo, změna hesla) nepiš znovu: použij
[variantu s účty](23-kostra-webu.md#3-web-s-účty-uživatelů), tedy stránku `account` a službu `Accounts`
z enginu ([11 — Účty](11-uzivatele-a-prava.md#účty)); vzhled formulářů a texty změní stejnojmenné soubory
v `Pages/account/` webu. Pro jediného správce stačí vzor z tutoriálu (`login`/`logout` nad DB session,
sloupec `admin`; stránka `prihlaseni`).

## 8. Ověření

```bash
make check                                                       # kompilace modulů, OK uvodni stranka
make run                                                         # http://127.0.0.1:7778/
docker compose logs --no-log-prefix fcgi | grep '\[E\]'          # chyby v logu (nic = v pořádku)
curl -s 'http://127.0.0.1:7778/?page=rezervace&func=default' | head
docker compose config -q && make image                           # stack i image webu jdou sestavit
make k8s-template > /dev/null                                    # hodnoty chartu jsou platné (potřebuje helm)
```

Po změně `.pm` → `make restart`. Šablony a `rb*.tmpl` se načítají při requestu. `make logs` log
sleduje a sám neskončí — hodí se do druhého terminálu, ne do roury s `grep`. Průchod formulářů skriptem:
[18 — Test vlastního webu](18-testy.md#test-vlastního-webu).

## 9. Předání

Do `README.md` webu doplň, co web dělá, jaké má stránky, jak se spouští a co zbývá. Uživateli shrň rozhodnutí
z kroku 1, seznam stránek, co je hotové, a otevřené body: SMTP, skutečné účty, `http.base_url` se schématem,
úloha odesílající frontu e-mailů, registr image a doména v `kubernetes/values.yml`.

Jak se vydá image, popisuje [24 — Verze a vydání image](24-prostredi-webu.md#verze-a-vydání-image), provoz
[17 — Nasazení](17-nasazeni.md); před spuštěním se prochází
[produkční checklist](17-nasazeni.md#produkční-checklist).

## Mapování požadavků na konstrukce PWE

| Požadavek | Jak v PWE | Kde |
| --- | --- | --- |
| několik statických stránek | varianta bez databáze; `Pages/<x>` s `main.html`; menu v `layout_body.html` | [02](02-rychly-start.md), [07](07-vzhled-site.md) |
| formulář (kontakt, poptávka) | akce s `defined`/`rules`/`error`, messenger; odeslání přes `Email` | [05](05-validace.md), [13 §1, §8](13-cookbook.md) |
| evidence záznamů (seznam, přidání, úprava, smazání) | varianta s databází; entita + migrace; služba s CRUD; seznam přes `genTable`; AJAX akce | [12](12-tutorial-ukolnicek.md), [09](09-databaze-a-entity.md) |
| přihlášení, role, administrace | služba `Accounts` a stránka `account` (varianta s účty), skupiny, `func => ['user']` / `['admin']`, DB session; jediný správce `UserAccount::login` | [11](11-uzivatele-a-prava.md#účty) |
| upload souborů / obrázků | `saveUploadFile`, `pwe.upload_dir`, `Libs::Pics` | [13 §2](13-cookbook.md) |
| vícejazyčný web | `http.languages`, `rb_<LANG>.tmpl`, akce `setlanguage` | [06](06-sablony-a-i18n.md) |
| interaktivita bez reloadu | `ajax_request`, `printAjaxLayout`, `href.tmpl`, atributy `data-pwe-ajaxform`, `data-pwe-confirm`, `data-pwe-autosubmit` | [10](10-ajax.md) |
| e-mailové notifikace | `Email` + `MailQueue` + cron akce `sendAllEmail` | [08](08-sluzby.md), [13 §8–9](13-cookbook.md) |
| plánované úlohy | akce s atributem `cli`, spouští ji `pwe.fcgi --cli` | [13 §9](13-cookbook.md) |
| export dat | `type => 'csvdown'`, `file` | [13 §13](13-cookbook.md) |
| více vzhledů / sekcí | další `Sites/<X>` odvozený od `Default`, injektor `Site_X` | [07](07-vzhled-site.md) |
| vlastní chybové stránky | vlastní `Pages/errorPage` nebo `http.layout_error_*` | [13 §10](13-cookbook.md) |
| `sitemap.xml` a `robots.txt` | služba `Sitemap` + stránka `sitemap`, zdroje adres ve službách webu | [08](08-sluzby.md#sitemap--sitemapxml-a-robotstxt), [13 §35](13-cookbook.md) |
| čitelné adresy (`/clanek/jak-na-to`) | tabulka `http.routes`, odkazy přes `pwe.url`, soubory přes `web_root` | [04](04-stranky.md#hezké-adresy-httproutes), [13 §34](13-cookbook.md) |
| stav bez databáze (košík) | `setOpts/getOpts` | [11](11-uzivatele-a-prava.md), [13 §11](13-cookbook.md) |

## Kontrolní seznam kódu webu

- Adresář = název `.pm` = poslední část balíčku a název je identifikátor Perlu (bez pomlčky
  a tečky); `rb.tmpl` + `rb_<LANG>.tmpl` pro každý jazyk, končí prázdným řádkem; klíče, které šablony
  používají, existují.
- Modul vychází z úplné kostry v dokumentaci —
  [stránka](04-stranky.md#kostra), [vzhled](07-vzhled-site.md#modul-vzhledu),
  [služba](08-sluzby.md#kontrakt), [entita](09-databaze-a-entity.md#definice): přesné pořadí
  argumentů konstruktoru, proměnná každé injektované služby v seznamu `my (…)`, blok `KOMODO`, POD.
- Akce končí `return;` (číselná návratová hodnota 400–599 by připojila chybovou stránku; chybový kód
  se vrací před prvním výstupem); atributy
  mají tvar `$self->{'error'}->{<akce>}`, `$self->{'func'}->{<akce>} = []`.
- Web má vzhled `Default` a stránky `errorPage` a `systemPage` (vlastní, nebo v `pwe.core_*`).
- Akce, která mění data, přijímá jen POST (`$self->{'method'}->{<akce>} = ['POST'];` — jiná metoda
  = 405) a změna se odesílá formulářem, ne odkazem; formulář vkládá `[% INCLUDE templates/csrf.html %]`.
  Po zápisu `$DBI->commit` a přesměrování `$WEB->redirect($WEB->url(…))`.
- Žádné `use Libs::…` mimo blok `KOMODO`; závislosti přes konstruktor a `Site_X`/`Service_X`;
  každý injektovaný modul existuje (web nebo `core_*`).
- Validace deklarativně + metoda `error` u **každé** akce s validací (kostra má
  `pwe.strict_validation => 1`: bez ní chyba validace končí 400); validuje se každá hodnota, kterou
  akce čte; parametry přes `$USER->getParam("x", 0, $default)`.
- POST formuláře mají `page`/`func` ve skrytých polích; AJAX formuláře `id` a atribut `data-pwe-ajaxform`.
- Šablony nemají skript ani styl napsaný přímo ve stránce (`<script>` bez `src`, `onclick`, `style="…"`) —
  politika `http.csp` kostry je nedovoluje; vlastní kód je v `static/js/`, styly v `static/css/site.css`.
- Výstup uživatelských dat přes `| html` (v adrese `| uri`, v JavaScriptu `| js`/`| json`); hlavička
  vzhledu vkládá `templates/meta.html`.
- Pole hesla má v názvu `password` nebo `heslo`, aby ho log maskoval (jiný název doplň do `log.mask_params`).
- Přihlášení: po úspěchu `regenerate()` / `regenerateSid()`, odhlášení `destroySession()` formulářem
  POST; hesla a tokeny se porovnávají `secure_compare`.
- Bootstrap 5 markup (`data-bs-*`, `btn-close`, `row/col`, `text-bg-*`), Font Awesome 6 ikony,
  `$(function(){…})`; žádné třídy Bootstrapu 3.
- Komentáře a POD v `.pm` česky bez diakritiky; texty pro uživatele jen v `rb*.tmpl`.
- Před předáním: `pwe.development` je 0, žádné ukázkové stránky enginu v `pwe.core_pages` (`ajaxExamples`,
  `formExamples`, `responsive`), unikátní `http.cookie_name`, vyplněný `web.email_admin`, hesla mimo git.

## Definition of Done

1. `make check` projde a `make run` ukáže úvodní stránku.
2. Každá stránka odpoví 200 na `?page=<x>&func=default`, neznámá stránka 404, chráněné akce 401
   pro nepřihlášené (403 pro přihlášeného bez potřebné skupiny), akce měnící data 405 na GET a 403
   na POST bez tokenu.
3. V logu nejsou `[E]` z běžného procházení (kromě validačních chyb vstupu).
4. Formuláře: validační chyba zobrazí text z `rb` (ne `[msg.…]`), úspěch flash zprávu.
5. Všechny jazyky mají kompletní texty.
6. `make image` sestaví image webu a z kostry nezůstaly texty k nahrazení.
7. `README.md` webu popisuje účel, stránky, spuštění a otevřené body.
