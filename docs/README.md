# Dokumentace PWE (Perl Web Engine)

PWE je odlehčený **FastCGI webový engine v Perlu**: routing na stránky a akce, šablony
(Template Toolkit), vícejazyčné texty, deklarativní validace vstupů, databázová vrstva
(MySQL/MariaDB/PostgreSQL s entitami nad tabulkami), stránkované tabulky, AJAX a životní
cyklus modulů s izolací pádů. Konkrétní web se píše **nad enginem** ve vlastním repozitáři: obsahuje
vlastní stránky, vzhled, služby, entity, konfiguraci a statiku a engine má jako git submodul v adresáři
`PWE/`.

Tato dokumentace je psána tak, aby podle ní **vývojář i AI asistent napsali web od nuly**,
bez nahlížení do jiných webů. Každá kapitola stojí sama o sobě a odkazuje na související.

**Hotový web repozitář enginu neobsahuje — úplné weby jsou v dokumentaci.** [Kostra webu](23-kostra-webu.md),
weby ukázek
([Ukázky](ukazky/README.md): jedna stránka na kapitolu, bez databáze i s databází) a web tutoriálu
([12 — Tutoriál: Úkolníček](12-tutorial-ukolnicek.md): databáze, formuláře, AJAX, přihlášení, dva jazyky)
jsou v ní zapsané soubor po souboru. Test enginu z ní weby sestavuje a ověřuje, že odpovídají tak, jak
kapitoly uvádějí.

## Jak číst

| Chci… | Začni tady |
| --- | --- |
| založit a rozběhnout první web | [02 — Rychlý start](02-rychly-start.md) |
| pochopit, jak engine funguje | [01 — Úvod a koncepty](01-uvod.md), pak [04 — Stránky](04-stranky.md) |
| napsat celý web krok za krokem | [12 — Tutoriál: Úkolníček](12-tutorial-ukolnicek.md) |
| vidět hotovou stránku k danému tématu (úplné soubory, ověřené requesty) | [Ukázky](ukazky/README.md) |
| najít přesnou signaturu metody | [14 — API reference](14-api-reference.md) |
| napsat web podle zadání (AI asistent) | [21 — Nový web podle zadání](21-novy-web-podle-zadani.md) a [`../AGENTS.md`](../AGENTS.md) |
| nasadit web do provozu | [17 — Nasazení](17-nasazeni.md) |
| vyřešit chybu | [20 — Časté problémy](20-faq.md) |
| zkopírovat soubory nového webu | [23 — Kostra webu](23-kostra-webu.md) a [24 — Prostředí webu](24-prostredi-webu.md) |
| povýšit engine ve webu | [17 — Aktualizace enginu](17-nasazeni.md#aktualizace-enginu), změny verzí v [`CHANGELOG.md`](../CHANGELOG.md) |

## Kapitoly

| # | Kapitola | Obsah |
| --- | --- | --- |
| 01 | [Úvod a koncepty](01-uvod.md) | co je PWE, pojmy, životní cyklus requestu, dva kořeny (web + engine), mapa repozitářů |
| 02 | [Rychlý start](02-rychly-start.md) | submodul s enginem, zadání pro AI asistenta, spuštění, první stránka, kontrola |
| 03 | [Struktura webu a konfigurace](03-struktura-webu.md) | anatomie repozitáře webu, kompletní reference `conf/web.conf`, `database.conf`, migrace `dbversion` a jejich zámek |
| 04 | [Stránky (Pages)](04-stranky.md) | kontrakt stránky: konstruktor, akce a práva, metody HTTP (`method`), token proti CSRF, injektáž, render, přesměrování, návratové kódy, čtení vstupů |
| 05 | [Validace vstupů](05-validace.md) | `defined`, `validate`, `unique`, `exist`, `rules`, `replace`, vestavěné validátory, vlastní validátory |
| 06 | [Šablony a texty (i18n)](06-sablony-a-i18n.md) | Template Toolkit, layout pipeline, automatické proměnné, filtry (`html`, `uri`, `js`, `json`, `attr`), token ve formuláři, metadata stránky, resource bundle, messenger, odkazy `href.tmpl` |
| 07 | [Vzhled (Sites)](07-vzhled-site.md) | layouty, vlastní Site, výchozí proměnné, CSS/SCSS, statika, více vzhledů |
| 08 | [Služby (Services)](08-sluzby.md) | kontrakt služby, lifecycle hooky, injektáž, validační metody, vestavěné služby Session, UserAccount, DBTable, Email, Throttle, Cache, Http, Images, Sitemap |
| 09 | [Databáze a entity](09-databaze-a-entity.md) | konfigurace DB, šifrované spojení a volby DSN (`dsn_options`), migrace, nízkoúrovňové API, DAO, entity, transakce, stránkované tabulky `genTable` |
| 10 | [AJAX](10-ajax.md) | serverová odpověď (HTML/JSON/redirect), klient `pwe.js`, AJAX formuláře, token proti CSRF, chyby, typy HTTP hlaviček |
| 11 | [Uživatelé, session a práva](11-uzivatele-a-prava.md) | skupiny a `access`, session cookie a její atributy, CSRF, opts bez DB, DB session, hash hesla a limit pokusů, hotový vzor přihlášení a odhlášení |
| 12 | [Tutoriál: Úkolníček](12-tutorial-ukolnicek.md) | kompletní web s databází krok za krokem, všechny soubory v plném znění |
| 13 | [Cookbook](13-cookbook.md) | hotové recepty: formulář, upload, tabulka, redirect, jazyk, e-mail, cron, vlastní chybové stránky, CSRF, bezpečné přesměrování, odhlášení, SEO… |
| 14 | [API reference](14-api-reference.md) | metody `$CONF`, `$LOG`, `$USER`, `$WEB`, `$DBI`, `$ENTITIES`, `$VALIDATE`, entit/DAO a vestavěných služeb |
| 15 | [Vestavěné moduly enginu](15-vestavene-moduly.md) | co engine obsahuje: stránky, vzhledy, služby, entity, šablony, assets; co a jak přebít |
| 16 | [Ladění](16-ladeni.md) | jeden request bez serveru, log a auditní záznamy, log ve formátu JSON, DataDump, měření času, debugger ve VS Code, konvence kódu |
| 17 | [Nasazení](17-nasazeni.md) | závislostní image a jejich vydání, přidání knihovny, časové pásmo, nginx a Apache, proměnné prostředí, běh procesu (FastCGI socket, sondy, údržba, cron, `SIGTERM`, migrace při startu), provozní stack v docker compose, Kubernetes, produkční checklist, aktualizace enginu |
| 18 | [Testy](18-testy.md) | testy enginu (`t/run.sh`), weby z dokumentace, psaní testů, test vlastního webu, CI |
| 19 | [Vnitřní fungování enginu](19-engine-internals.md) | pro údržbáře enginu: vstupní bod, socket a ukončování, loadery, samoléčení, opts, pooling, dbversion a zámek migrace, bezpečnostní pojistky |
| 20 | [Časté problémy a známá omezení](20-faq.md) | diagnostika podle projevu, známá omezení enginu |
| 21 | [Nový web podle zadání](21-novy-web-podle-zadani.md) | postup pro AI asistenta i vývojáře: zadání, založení souborů, od kostry k běžícímu webu, mapování požadavků, Definition of Done |
| 22 | [Platební brána ČSOB](22-platebni-brana-csob.md) | napojení ČSOB eAPI v1.9 v PWE: režimy simulator/test/production, klíče, konfigurace `csob.*`, průběh init → process → return → status, stavy, cron, simulátor, přechod do produkce, bezpečnost |
| 23 | [Kostra webu](23-kostra-webu.md) | všechny soubory nového webu v úplném znění: bez databáze, s databází, s účty uživatelů |
| 24 | [Prostředí webu](24-prostredi-webu.md) | `Makefile`, vývojový stack v Docker Compose, `Dockerfile`, vydání image, hodnoty pro Kubernetes, `.gitignore`, pokyny a popis webu |
| — | [Ukázky](ukazky/README.md) | weby `ukazky.web` (bez databáze) a `ukazky-db.web` (s databází) sestavené z dokumentace: 16 kapitol, každá jedna stránka — akce, validace, šablony, formátování, formuláře, AJAX, zprávy, vzhled, služby, hesla a limit pokusů, DAO, entity, stránkovaná tabulka, session |

## Rychlý start (zkráceně)

Na počítači stačí Docker, `make` a `git`.

```bash
mkdir mujweb && cd mujweb && git init -b main
git submodule add https://github.com/kukam/PWE.git PWE
git -C PWE checkout v4.1.0
```

AI asistentovi v kořeni webu napiš: *„Založ mi web mujweb nad enginem v adresáři PWE/ podle
PWE/docs/21-novy-web-podle-zadani.md“* a doplň název, jazyky, databázi a stránky. Vzniklý web spustí `make run`
na <http://127.0.0.1:7778/>. Podrobně v [02 — Rychlý start](02-rychly-start.md).

## Slovníček

- **Engine** — tento repozitář, ve webu submodul `PWE/` (v kontejnerech `/PWE`): `pwe.fcgi`, knihovny
  `Libs/`, globální šablony, statika (Bootstrap 5.3.8, jQuery 4.0.0, Font Awesome 6.4.2, `pwe.js`) a sdílené
  moduly.
- **core** — není adresář, ale pojem „kořen enginu“ v názvech konfiguračních klíčů a proměnných:
  `pwe.core` / `PWE_CONF_pwe_core` (cesta k enginu), `pwe.core_pages`, `core_sites`,
  `core_services`, `core_entities` (co si web z enginu bere) a `pwe.require_core` (požadovaná verze
  enginu). Tyto názvy jsou součást kontraktu a píší se přesně takto.
- **Web** — repozitář s vlastním kódem webu (v kontejnerech `/web`); engine ho najde přes `PWE_CONF_pwe_home`.
- **Kostra webu** — soubory, kterými nový web začíná ([23](23-kostra-webu.md)).
- **Závislostní image** — `ghcr.io/kukam/pwe-*`: Perl, knihovny a ovladač databáze bez kódu enginu a webu.
- **Dva kořeny** — `pwe.home` (web) a `pwe.core` (engine).
  Vše se hledá nejdřív ve webu, pak v enginu.
- **Page (stránka)** — controller `Pages/<X>/<X>.pm`; volá se `?page=<X>&func=<akce>`.
- **Func (akce)** — metoda stránky registrovaná v `$self->{'func'}`; jen ty jsou volatelné z URL.
- **Site (vzhled)** — `Sites/<X>/<X>.pm`, fasáda nad render vrstvou `Libs::Web`; drží layouty a menu.
- **Service (služba)** — `Services/<X>/<X>.pm`, singleton s business logikou; injektuje se do stránek.
- **Entity** — `Entities/<X>/<X>.pm`, objekt nad jednou DB tabulkou (nad DAO).
- **DAO** — `Libs::MyDBI::DAO`, řádek tabulky s dynamickými gettery/settery podle sloupců.
- **Injektáž** — metoda `Site_<X>` / `Service_<X>` ve stránce; engine do ní předá objekt při startu.
- **Resource bundle (rb)** — texty `rb.tmpl` (výchozí jazyk) a `rb_<LANG>.tmpl` v adresáři modulu.
- **Messenger** — flash zpráva (úspěch/chyba), zobrazí se při dalším vykreslení.
- **opts** — perzistentní data uživatele mezi requesty (soubor, nebo DB session).

## Konvence dokumentace

Texty jsou česky. Názvy souborů, metod a konfiguračních klíčů jsou vždy uvedeny přesně tak,
jak jsou v kódu. Ukázky kódu jsou převzaty z webů sestavených z dokumentace nebo z enginu.

V kapitolách o webu jsou cesty relativní ke kořeni webu (`conf/web.conf`, `Pages/<X>/<X>.pm`), engine je v něm
v adresáři `PWE/`. Kapitoly 18 a 19 popisují engine a jejich cesty jsou relativní ke kořeni enginu (`t/`,
`Libs/`). V kontejnerech je engine v `/PWE` a web ve `/web`. Příkazy `make …` jsou z
[`Makefile` webu](24-prostredi-webu.md#makefile).

Kód enginu je pod licencí Apache 2.0 ([`../LICENSE`](../LICENSE)).
