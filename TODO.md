# TODO — audit enginu: stav po opravách (2026-12-06)

> Body z auditu (části 2–7 původního seznamu) jsou zapracované ve verzi enginu **3.0.0**. Tento soubor
> už nepopisuje neopravené zranitelnosti vysoké ani střední závažnosti; zbývají otevřená rozhodnutí
> a zpevnění z části 2 a jeden bod zjednodušení v části 4 níže. Podrobné nálezy auditu (scénáře zneužití) zůstávají v adresáři `audit/`,
> který se gitem ignoruje sám (`audit/.gitignore`). **Nic z této práce není commitnuté** — commit a push
> dělá vlastník.

Zadání: projít všechny metody enginu a zkontrolovat zranitelnosti, navrhnout zjednodušení a zrychlení,
odstranit creator, ověřit, že v jádru nechybí funkce potřebné pro každý web, a do vzorových webů doplnit
HTML dokumentaci pro vývojáře s ukázkami kódu i výsledku.

## 1. Co je hotové

| Část původního seznamu | Stav |
|---|---|
| 2. Zranitelnosti (11 vysokých, střední, nízké) | opraveno, každá oprava má regresní test (`PWE/t/26`–`t/32`); výjimky v části 2 níže |
| 3. Odstranit `pweCreator` | hotovo všude (engine, vzorové weby, generátor, testy, dokumentace, image bez Moose); kostry modulů jsou v `PWE/tools/templates/` |
| 4. Dokumentace pro ruční zakládání modulů | hotovo; úplné kostry v `docs/04`, `07`, `08`, `09` kompiluje a porovnává s generátorem `PWE/t/29` |
| 5. Chybějící funkce — skupina „každý web“ | hotovo (CSRF, omezení na metodu, atributy cookie, bezpečné tokeny, bezpečnostní hlavičky, escapování, `redirect`/`url`, stránky 403/405/429/503, HEAD/OPTIONS, validace uploadu, expirace session, id requestu, `/healthz`, SEO metadata, UTF-8) |
| 5. Skupina „většina webů“ | neděláno — návrh API je rozhodnutí vlastníka (část 3 níže) |
| 6. Zrychlení a zjednodušení | hotovo kromě jednoho bodu: líné otevírání spojení poolu, cache resource bundlů, úroveň logu validačních chyb a fronta e-mailů jsou hotové; **společný základ loaderů zůstává** (část 4 níže) |
| 7. HTML dokumentace ve vzorových webech | hotovo: menu „Dokumentace“, 8 stránek v `example.web`, 12 v `example-db.web`, kód vedle živého výsledku, texty CZE + EN |
| DAO: `NULL` a `NOW()` z requestu | opraveno: řetězec je vždy vázaná hodnota; klíčové slovo SQL zapíše jen kód odkazem (`\'NULL'`, `\'NOW()'`) — viz níže |
| `DBTable`: uložený dotaz | opraveno přepsáním: služba si nic neukládá, entita `DBTable` a tabulka `dbtable` zmizely, stav tabulky nese adresa — viz níže |

Přehled změn včetně seznamu „co zkontrolovat při přechodu z 2.x“ je v `PWE/CHANGELOG.md`, oddíl 3.0.0;
tabulka přechodu také v `docs/17-nasazeni.md`.

### Ověření

- Celá sada: **34 souborů, 8461 testů, PASS** — v image `pwe-base:3.0.0` (jako pipeline).
  Výchozí stav před opravami byl 26 souborů a 4986 testů.
- `perl -c` všech 40 modulů a skriptů bez chyby; `make check` obou vzorových webů bez chyb (jediné varování
  je záměrné, ukázková stránka `formExamples`).
- Všech 9 image sestaveno lokálně s tagem `3.0.0` (a `latest`). Image `pwe-example-static` obslouží request
  i s kořenovým souborovým systémem jen pro čtení.
- Celý vývojový stack (nginx → FastCGI → engine) prošel scénářem se 60–68 kontrolami pro profily
  `static`, `mariadb`, `postgres` a `mysql` (po přepsání `DBTable` znovu jen `mariadb` a `postgres`,
  76 kontrol; `mysql` znovu spuštěn nebyl): hlavičky a cookie, CSRF (403), metody (405, HEAD, OPTIONS),
  `/healthz`, statika, zakázané cesty, všechny stránky v obou jazycích, uložené XSS, 60 requestů přes
  tři procesy. Skript: `audit/dk/stack-scenario.sh`.
- Fronta e-mailů s přílohou a textem s diakritikou prošla naživo na PostgreSQL i MySQL včetně odeslání do
  Mailpitu (`audit/dk/live-mailqueue.pl`). Dřívější pád „Wide character“ na PostgreSQL je pryč.

### DAO a DBTable (doplněno 2026-12-06)

- **DAO.** Řetězec předaný setteru entity je vždy vázaná hodnota, i když zní `NULL` nebo `NOW()`. Klíčové
  slovo SQL (`NULL`, `NOW()`, `CURRENT_TIMESTAMP`, `current_timestamp()`) zapíše jen kód odkazem na skalár
  (`$E->sloupec(\'NULL')`, `\'NOW()'`) nebo výchozí hodnota sloupce ze schématu. Kvůli stávajícím webům
  zůstala jediná výjimka: prostý řetězec `NOW()` / `CURRENT_TIMESTAMP` ve sloupci typu datum nebo čas se
  dál zapíše jako klíčové slovo (do takového sloupce jiný text stejně neprojde validací). Prostý řetězec
  `NULL` klíčovým slovem není nikdy.
- **DBTable.** Služba dřív nezakládala tabulku na každou session, ale **řádek** v jediné tabulce `dbtable`
  na každou dvojici session a tabulka; ta rostla s počtem návštěvníků a dotaz se pro další requesty bral
  z ní. Teď si služba neukládá nic: dotaz a podmínky jsou vždy z aktuálního volání `genTable`, stranu,
  řazení a počet řádků nese adresa (`tableid`, `gopage`, `ordercolumn`, `orderby`, `maxrow`, `nlimit`).
  Entita `Entities::DBTable`, tabulka `dbtable` a klíče úklidu zmizely; nový web má v migraci jediný krok
  (`session`), `example-db.web` dostal poslední krok `DROP TABLE IF EXISTS dbtable`.
- **Co to znamená pro stávající web** (podrobně CHANGELOG 3.0.0, „Změny chování“, a tabulka přechodu
  v `docs/17-nasazeni.md`): id tabulky je její název (pravidlo pro `tableid` změnit z čísla na název),
  filtr stránky předávat volbou `appendurl`, vlastní odkazy stavět z `table.pagestate` / `table.orderstate`,
  při vykreslení tabulky z jiné akce uvést `page` a `func`, tabulku `dbtable` zrušit krokem migrace,
  v kódu psát `\'NULL'` místo `'NULL'`. `make check` na `DBTable` v `pwe.core_entities` upozorní varováním.
- Ověřeno naživo na MariaDB a PostgreSQL: scénář 76/76, `PWE/t/33` proti běžící databázi (1152 testů),
  po migraci v databázi tabulka `dbtable` není, hodnoty `NULL`, `NOW()` a `CURRENT_TIMESTAMP` z formuláře
  se uložily jako text (`audit/dk/live-dao-keywords.sh`, 8/8 na PostgreSQL).

### Zrychlení a zjednodušení (doplněno 2026-12-06 večer)

- **Spojení poolu až při použití.** Start otevírá jen sdílené spojení (pool 0); dalších nejvýš `db_pool`
  spojení vzniká, až je entity potřebují, a zůstávají otevřená do konce procesu. Neúspěšné otevření =
  entita dostane spojení 0, chyba v logu, další pokus nejdřív za 10 s. Návrat k dřívějšímu chování:
  `db_pool_lazy => 0` v `conf/<profil>.conf` (klíč zapisuje generátor, vzorové weby ho mají).
  Naživo na MariaDB (3 kontejnery `fcgi` + `debugger`, po scénáři 76/76): 14 spojení na serveru; při
  otevírání všeho při startu je to 8 na proces (4 spojení × 2 handly ovladače MySQL).
- **Cache resource bundlů.** Soubory `rb*.tmpl` jen se statickými texty se vyhodnotí jednou za proces
  (`Libs::Web::resourceBundleLoad`, šablona `templates/resource_bundle.tmpl` volá `pwe.rb_load`); seznam se
  souborem, který používá proměnné renderu (v enginu jen `Pages/errorPage/rb*.tmpl`), se vyhodnocuje při
  každém renderu jako dřív. Vypnutí: `pwe.rb_cache => 0`. Test porovnává hash `rb` z cache s vyhodnocením
  šablonou pro všechny bundly enginu (`PWE/t/34-resource-bundle-cache.t`).
- **Chyby vstupu návštěvníka v logu úrovní `[W]`** místo `[E]` (`Invalid rule`, `Not-defined input
  parameter`, `Invalid input parameter`); úroveň určuje `log.validation_level` (`error` = jako dřív).
- **Fronta e-mailů** bere zprávy se `started <= NOW()` — zpráva zařazená v téže sekundě odejde hned.
- Vše je v `PWE/CHANGELOG.md` (3.0.0: „Výkon“, „Změny chování“, „Nové klíče konfigurace“), v tabulce
  přechodu v `docs/17-nasazeni.md` a v kapitolách `docs/03`, `05`, `06`, `09`, `19`, `20`.

### Neověřeno

- `pwe.js` v prohlížeči (AJAX formuláře, token, přesměrování, stránkování tabulky přes AJAX) — testované
  jsou jen odpovědi serveru.
- Kód tutoriálu v `docs/12` po úpravě pro `DBTable` (volby `page`/`func`, skrytá pole stavu tabulky) —
  upravený podle nového kontraktu, jako celý web znovu nespuštěný.
- Změny z večera 2026-12-06 (pool, cache bundlů, log validace) naživo jen na MariaDB; PostgreSQL a MySQL
  po nich znovu spuštěné nebyly. Lokální image `pwe-example-*` jsou sestavené **před** těmito změnami —
  před `make images-check` nebo nasazením je sestav znovu (`make images`).
- `make images-check` a `make k8s-template`: v sandboxu asistenta nejdou spustit (skript se nedostane na
  Docker, `helm` chybí). Konfigurace nginx z `kubernetes/values-example-*.yml` prošla `nginx -t`.
- Nasazení verze 3.0.0 do Kubernetes. V clusteru `princip-stage` dál běží čtyři vzorová nasazení z image
  2.2.2; image 3.0.0 v registru nejsou, dokud se změny nepushnou a nedoběhne pipeline.
- Skutečná binárka `sass` (stránka `css`), úklid staré cookie s doménou v reálném prohlížeči.

## 2. Zranitelnosti: co zůstává otevřené

Vědomě neopraveno, protože oprava mění chování, o kterém má rozhodnout vlastník:

- **Engine přijme id session správného tvaru, i když ho nevydal.** Ochranou je `regenerateSid()` po
  přihlášení (dokumentováno); odmítání neznámých id by znamenalo dotaz do úložiště při každém requestu.
- **Proces enginu v image běží jako root.** Přepnutí na neprivilegovaného uživatele rozbije stávající
  nasazení (vlastnictví svazků, `runAsUser` v Kubernetes, vstupní skript); důvody a postup jsou
  v `docs/17-nasazeni.md`.
- **Engine neposílá `Content-Security-Policy` ani `Strict-Transport-Security`** a nemá omezení počtu
  pokusů. CSP závisí na webu; obojí jde doplnit přes `http.security_headers` nebo ve webserveru.
- `pwe.cgi_maxopentries` nemá s použitou verzí CGI.pm účinek (zdokumentováno); pořadí argumentů
  `is_zipcode` v `rules` zůstalo kvůli kompatibilitě.

## 3. Rozhodnutí pro vlastníka

1. **Číslo verze.** Zvoleno 3.0.0 podle pravidla v CHANGELOG (změna kontraktu stránek a sdílených šablon
   = major). Jiné číslo znamená změnit `PWE/VERSION` a vzorové weby vygenerovat znovu (`require_core`).
2. **Výchozí hodnoty, které mění chování stávajících webů** (všechny jdou vrátit klíčem, viz CHANGELOG):
   `pwe.opts_save_last = 0` (`getLastParam`, `getLastEnv`, `lastpage` vypnuté), zahození nepotvrzeného
   zápisu do DB na konci requestu, cookie bez atributu `domain`, `X-Frame-Options: SAMEORIGIN`,
   přesměrování 302 místo 301, spojení poolu až při použití (`db_pool_lazy`), chyby vstupu v logu úrovní
   `[W]` (`log.validation_level`), cache resource bundlů (`pwe.rb_cache`).
3. **Skupina „většina webů“ z části 5** (návrh API): hashování hesel; přihlášení, registrace a obnova
   hesla; omezení pokusů; stažení souboru; cache; stránkování bez DB; hezké URL; formátování data, čísel
   a měny; množná čísla v i18n; JSON těla requestů; režim údržby; souhlas s cookies.
4. **`TODO.md` v gitu.** Původní zákaz commitu platil kvůli neopraveným zranitelnostem; teď soubor
   popisuje jen otevřené body z části 2. Jestli má být ve veřejném repozitáři, je na vlastníkovi.

## 4. Zrychlení a zjednodušení: co zůstává

Jediný otevřený bod:

- **Jedna základní třída loaderu místo čtyř kopií** (`Libs::Pages`, `Libs::Sites`, `Libs::Services`,
  `Libs::Entities`) **a společná kostra `checkExist` / `checkParameters` / `checkUnique`** v
  `PWE/Libs/Pages.pm`. Práce byla zadaná pomocnému agentovi a **zastavená dřív, než cokoli zapsal** —
  v pracovní kopii z ní není nic (žádný `PWE/Libs/Loader.pm`, loadery jsou beze změny).

  Zadání pro pokračování:
  - nový `PWE/Libs/Loader.pm` (`Libs::Loader`) se společnou logikou: hledání modulů ve dvou kořenech
    s whitelistem `pwe.core_*`, kontrola názvu, načtení (`eval require` + konstruktor + log), registrace
    injektorů `Service_X` / `Site_Y`, autostart, volání metody s odchycením pádu a `sendErrorReport`,
    unload, metody `getLoad…List` / `get…Object` / `isExist…`; rozdíly (texty logu, argumenty
    konstruktoru, reload jen u stránek, entity vznikají při každém volání) přes malé přepisovatelné metody;
  - čtyři loadery jako potomci, **všechny veřejné metody a jejich signatury zůstávají**;
  - **žádná změna chování**: stejné texty a úrovně logu, návratové hodnoty, pořadí načítání, klíče chyb —
    testy na nich závisejí; volání `$self->logInputError(...)` v `Pages.pm` zachovat;
  - nic navíc na cestě requestu (žádné procházení adresářů ani `Class::Inspector` při requestu);
  - nový test (např. `PWE/t/35-loader.t`): loadery jsou potomky `Libs::Loader`, seznam veřejných metod se
    nezměnil, společné hledání modulů, aspoň jeden rozlišující případ pro každou ze tří kontrol;
  - po dokončení: celá sada, `make compile` (41 modulů), `podchecker`, doplnit `docs/19`, `docs/18`
    a CHANGELOG.

Hotovo z této části (viz část 1): líné otevírání spojení poolu, cache resource bundlů, úroveň logu
validačních chyb, fronta e-mailů ve stejné sekundě.

## 5. Kde co je

| Soubor | Obsah |
|---|---|
| `PWE/CHANGELOG.md` (3.0.0) | opravy, nové funkce, změny chování s klíčem pro návrat, nové klíče konfigurace |
| `docs/` | aktualizované kapitoly; `docs/16` popisuje stránky dokumentace z `--examples`, `docs/18` testy |
| `PWE/tools/templates/examples/{common,db}` | zdroj stránek dokumentace; generátor je kopíruje při `--examples`, shodu se vzorovými weby hlídá `PWE/t/33` |
| `audit/<část>.md`, `audit/audit.json` | původní nálezy auditu (mimo git) |
| `audit/PLAN.md` | koordinační plán oprav a předávací poznámky jednotlivých kroků (mimo git) |
| `audit/dk/*.sh`, `*.pl` | pomocné skripty pro testy v sandboxu (níže) |

## 6. Jak pokračovat (prostředí)

- Na vlastním terminálu: `make test`, `make compile`, `make check WEB=…`, `make images`,
  `make images-check`, `make run WEB=example-db.web PROFILE=mariadb`.
- V sandboxu asistenta `make test/compile/check/cgi` nefunguje (skripty se nedostanou na socket
  Dockeru). Funguje jen přímý příkaz `docker …` bez `cd`, rour a `$()`:

```bash
# testy (bez argumentu celá sada; jinak argumenty prove); tq.sh vypíše jen souhrn, celý výstup je v audit/last-test.log
docker run --rm --init --entrypoint bash -v pwe-test-lock:/lock -v /Users/kukam/Workspace/kukamovo/PWE:/PWE -v /Users/kukam/Workspace/kukamovo/PWE/audit/dk:/dk:ro -w /PWE/PWE ghcr.io/kukam/pwe-debugger:3.0.0 /dk/tq.sh
# stejně: /dk/t.sh (plný výstup) | /dk/compile.sh | /dk/check.sh example.web | /dk/cgi.sh example.web page=default^func=default --head 20

# všech 9 image (obdoba make images); vars.hcl obsahuje: variable "VERSION" { default = "3.0.0" }
docker buildx bake -f docker-bake.hcl -f <cesta>/vars.hcl --load

# stack a scénář proti němu (soubor s proměnnými: PWE_WEBAPP, COMPOSE_PROFILES, PWE_IMAGE_TAG, PWE_FCGI_IMAGE, PWE_START_TIME, PWE_MAX_BODY)
docker compose --env-file <cesta>/stack.env up -d
docker run --rm --network pwe_default --entrypoint bash -v /Users/kukam/Workspace/kukamovo/PWE/audit/dk:/dk:ro ghcr.io/kukam/pwe-debugger:3.0.0 /dk/stack-scenario.sh
docker exec pwe-fcgi-1 perl /PWE/audit/dk/live-mailqueue.pl postgres
```

- V `cgi.sh` se místo `&` píše `^`. Lokální image mají tag `3.0.0`; dokud nejsou v registru, cizí stroj
  je musí sestavit (`make images`).
