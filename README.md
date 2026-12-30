# PWE — Perl Web Engine

PWE je odlehčený **FastCGI webový engine v Perlu**: routing na stránky a akce, šablony
(Template Toolkit), vícejazyčné texty, deklarativní validace vstupů, databázová vrstva
(MySQL/MariaDB/PostgreSQL s entitami nad tabulkami a migracemi schématu), stránkované tabulky,
AJAX s klientskou knihovnou, účty uživatelů a životní cyklus modulů, který izoluje pády. Výchozí UI je
Bootstrap 5.3.8, jQuery 4.0.0 a Font Awesome 6.4.2.

Repozitář obsahuje **engine a jeho dokumentaci**. Web má vlastní repozitář a engine v něm je git submodul.
Vývojový stack, Makefile, `Dockerfile` ani hodnoty pro Kubernetes tu nejsou: patří webu a vznikají podle
dokumentace, která obsahuje jejich úplné znění.

> **English summary.** PWE is a lightweight Perl FastCGI web engine (routing, Template Toolkit, i18n,
> declarative input validation, DB layer with table entities and schema migrations, paginated tables, AJAX,
> user accounts, crash isolation). This repository holds only the engine and its documentation (Czech, in
> [`docs/`](docs/README.md)). To start a web application, add the engine as a git submodule in the `PWE/`
> directory of your own repository and ask an AI assistant to create the application according to
> [`docs/21-novy-web-podle-zadani.md`](docs/21-novy-web-podle-zadani.md): it writes the application skeleton,
> the Docker Compose stack, the Makefile, the Dockerfile, the Helm values and the release workflow.
> License: Apache 2.0.

## Jak založit web

1. V repozitáři svého webu přidej engine jako submodul do adresáře `PWE` a přepni ho na tag verze:

   ```bash
   mkdir mujweb && cd mujweb && git init -b main     # nebo naklonovaný prázdný repozitář
   git submodule add https://github.com/kukam/PWE.git PWE
   git -C PWE checkout v4.0.0
   ```

2. AI asistentovi (Claude Code, Cursor, Copilot, …) spuštěnému v kořeni webu napiš, co má vzniknout:

   ```text
   Založ mi web „mujweb“ nad enginem PWE, který je v adresáři PWE/. Řiď se souborem PWE/AGENTS.md
   a postupem v PWE/docs/21-novy-web-podle-zadani.md.
   Název webu je „Můj web“, jazyky čeština a angličtina, databáze MariaDB, bez účtů uživatelů.
   Založ i vývojový stack v Docker Compose, Makefile, Dockerfile, hodnoty pro Kubernetes a workflow, které vydá image.
   ```

3. Spusť web: `make run` a otevři <http://127.0.0.1:7778/>.

Asistent založí celou základní strukturu webu: úvodní stránku, vzhled s menu, konfiguraci, migrace databáze
a prostředí kolem. Stejné soubory jde zkopírovat i ručně z kapitol
[23 — Kostra webu](docs/23-kostra-webu.md) a [24 — Prostředí webu](docs/24-prostredi-webu.md). Na počítači stačí
Docker, `make` a `git`. Podrobně: [02 — Rychlý start](docs/02-rychly-start.md).

## Dokumentace

| Chci… | Kapitola |
| --- | --- |
| založit a rozjet web | [02 — Rychlý start](docs/02-rychly-start.md) · [21 — Nový web podle zadání](docs/21-novy-web-podle-zadani.md) |
| soubory webu a jeho prostředí v úplném znění | [23 — Kostra webu](docs/23-kostra-webu.md) · [24 — Prostředí webu](docs/24-prostredi-webu.md) |
| pochopit, jak engine funguje | [01 — Úvod a koncepty](docs/01-uvod.md) |
| znát konfiguraci | [03 — Struktura webu a konfigurace](docs/03-struktura-webu.md) |
| napsat stránku, validaci, šablony, vzhled, službu, entitu | [04](docs/04-stranky.md) · [05](docs/05-validace.md) · [06](docs/06-sablony-a-i18n.md) · [07](docs/07-vzhled-site.md) · [08](docs/08-sluzby.md) · [09](docs/09-databaze-a-entity.md) · [10 AJAX](docs/10-ajax.md) · [11 uživatelé a práva](docs/11-uzivatele-a-prava.md) |
| vidět celý web pohromadě | [12 — Tutoriál: Úkolníček](docs/12-tutorial-ukolnicek.md) |
| hotovou stránku k danému tématu | [Ukázky](docs/ukazky/README.md) — úplný kód a ověřené requesty |
| hotové recepty a přesné API | [13 — Cookbook](docs/13-cookbook.md) · [14 — API reference](docs/14-api-reference.md) · [15 — Vestavěné moduly](docs/15-vestavene-moduly.md) |
| ladit, nasadit, testovat | [16 — Ladění](docs/16-ladeni.md) · [17 — Nasazení](docs/17-nasazeni.md) · [18 — Testy](docs/18-testy.md) |
| vnitřnosti enginu, problémy | [19 — Vnitřní fungování](docs/19-engine-internals.md) · [20 — Časté problémy](docs/20-faq.md) |

Rozcestník všech kapitol: [`docs/README.md`](docs/README.md). Pravidla pro AI asistenty: [`AGENTS.md`](AGENTS.md).

## Struktura repozitáře

| Cesta | Co to je |
| --- | --- |
| `pwe.fcgi`, `debug.cgi` | vstupní bod enginu; `debug.cgi` je tentýž engine pro ladění ve VS Code |
| `Libs/`, `templates/`, `assets/` | jádro, šablony a statika enginu |
| `Pages/`, `Sites/`, `Services/`, `Entities/` | sdílené moduly, které si web zapíná v `conf/web.conf` |
| `docs/` | dokumentace včetně úplných souborů nového webu |
| `VERSION`, `CHANGELOG.md` | verze enginu a její změny |
| `docker/`, `.github/` | závislostní image (Perl, knihovny, ovladače databází) a jejich vydání |
| `t/` | testy enginu, spouští je `t/run.sh` |

Engine se neupravuje kvůli jednomu webu; opravy enginu mají regresní test v `t/` a záznam
v [`CHANGELOG.md`](CHANGELOG.md). Web požadovanou verzi uvádí v `pwe.require_core`. Slovo `core` v názvech
konfigurace a API (`pwe.core_pages`, `PWE_CONF_pwe_core`, `getCore()`) znamená kořen enginu.

## Image a vydání verze

V registru `ghcr.io/kukam` je pět **závislostních image** s tagem verze enginu a `latest`. Kód enginu ani web
v nich není:

| Image | Obsah |
| --- | --- |
| `pwe-base` | Perl a běhové knihovny enginu; základ image webu bez databáze |
| `pwe-mariadb`, `pwe-mysql`, `pwe-postgres` | `pwe-base` + ovladač databáze |
| `pwe-debugger` | `pwe-base` + všechny ovladače a ladicí nástroje |

Image webu si sestavuje web svým `Dockerfile`: závislostní image + engine ze submodulu + kód webu.

Nová verze enginu: zvyš `VERSION`, zapiš změny do `CHANGELOG.md` a dostaň obojí do hlavní větve jedním commitem
nebo pull requestem. Po úspěšných testech workflow publikuje všech pět image, vytvoří tag `v<verze>` a release
s textem z commit message ([17 — Vydání verze enginu](docs/17-nasazeni.md#vydání-verze-enginu)).

## Licence

Apache License 2.0 — viz [`LICENSE`](LICENSE).
