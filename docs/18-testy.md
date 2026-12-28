# 18 — Testy

Engine má sadu automatických testů v `PWE/t/` (přes 30 souborů, tisíce testů), které se spouštějí
v kontejneru. Web se ověřuje nástroji `check-webapp.pl`, CGI požadavky a integračně přes
compose; vlastní testy webu lze psát stejným způsobem jako testy enginu.

`PWE/` je zde vždy adresář enginu v kořeni repozitáře (`PWE/t/`, `PWE/tools/`); v kontejneru, kde je
repozitář namountovaný do `/PWE`, je to `/PWE/PWE`.

## Testy enginu

```bash
make test                                   # celá sada: prove -r t v /PWE/PWE (kontejner z image pwe-debugger)
make test ARGS='-v t/06-pages.t'            # jeden soubor, podrobně (cesta relativně k adresáři enginu PWE/)
make compile                                # perl -c všech modulů enginu, pwe.fcgi, debug.cgi a skriptů v PWE/tools
PWE_IMAGE_TAG=latest make test              # image s tagem latest místo image verze pracovní kopie
PWE_TEST_IMAGE=ghcr.io/kukam/pwe-base:latest PWE/tools/run-tests.sh   # jiný image (takto testuje CI)
PWE_TEST_LOCK_WAIT=0 make test              # nečekat na jiný běžící běh testů (hned kód 2)
make test-db                                # weby z dokumentace proti dočasné MariaDB (t/54-docs-web.t)
make test-db DB=postgres                    # … proti PostgreSQL (DB=mariadb|mysql|postgres)
```

`prove` běží v kontejneru s pracovním adresářem `/PWE/PWE` (adresář enginu), proto se soubor testu
zadává jako `t/06-pages.t` — ne `PWE/t/06-pages.t` (takovou cestu by `prove` hledal až uvnitř adresáře
enginu, kde žádný podadresář `PWE/` není).

**Image pro testy.** Výchozí je `ghcr.io/kukam/pwe-debugger:<verze>` (registr `PWE_IMAGE_REGISTRY`,
tag `PWE_IMAGE_TAG`, jinak verze enginu z `PWE/VERSION` — na gitu ani větvi nezávisí);
`PWE_TEST_IMAGE` přepíše celý název (tag se pak nezjišťuje). `pwe-debugger`, `pwe-base` ani ostatní
závislostní image kód enginu neobsahují a i tam, kde v image je (image webu), ho
překryje pracovní kopie namountovaná do `/PWE` — testy běží vždy nad ní. Když image této verze neexistuje (typicky po zvýšení `PWE/VERSION`),
`make images` ho sestaví lokálně ([16 — Nástroje](16-nastroje.md#výběr-image)). Skript na začátku
vypíše, který image použil (`[run-tests] image ghcr.io/kukam/pwe-debugger:3.2.0`, u `make compile`
`[perl-compile] image …`), a když v místním Dockeru není, přidá radu, jak ho získat. Sada musí projít
i v holém `pwe-base` (bez DB ovladačů a ladicích nástrojů) — tak ji pouští pipeline, viz [CI](#ci).

Skripty před spuštěním odstraní proměnné prostředí zapečené v image: všechny `PWE_CONF_*`
(`PWE_CONF_pwe_core=/PWE/PWE` má `pwe-base` a všechny image z něj, image webu
navíc `PWE_CONF_pwe_home`) a `PWE_PROFILE`, jinak by engine v testech četl cizí konfiguraci.
Odstraní i `FCGI_SOCKET_PATH` — v image zapečená není, ale mají ji kontejnery
compose stacku (`docker-compose/docker-compose_common.env`) a engine by s ní místo jednoho CGI requestu začal
poslouchat na socketu. `make test` běží **bez databáze** (DB vrstva nad mock objekty); se skutečnou
databází pracuje `make test-db`, který ověřuje weby sestavené z dokumentace ([Weby z dokumentace](#weby-z-dokumentace)).

### Souběžné běhy (zámek pracovní kopie)

Testy sdílejí dočasná data (`PWE/t/fixtures/app*/ramdisk`, `webapps/example*.web/ramdisk`), takže
dva souběžné běhy nad **toutéž pracovní kopií** by si je navzájem přepisovaly a oba by selhaly.
`run-tests.sh` (`make test`) si proto po dobu běhu založí zámek — adresář `PWE/t/.run-tests.lock`
(v `.gitignore`) se souborem `pid` — a na konci ho smaže, i po `Ctrl+C` nebo `kill` (pak skončí kódem
130, resp. 143). Zámek platí pro každý běh, i pro jediný test; `make compile` ho nepoužívá.

- Drží-li zámek jiný běžící běh, skript jednou ohlásí
  `[run-tests] nad touto pracovni kopii bezi jiny beh testu (PID <pid>, zamek …) - cekam, az skonci (nejvys 600 s; PWE_TEST_LOCK_WAIT=0 = necekat)`
  a čeká nejvýš `PWE_TEST_LOCK_WAIT` sekund (výchozí 600); pak skončí kódem 2. `PWE_TEST_LOCK_WAIT=0`
  = nečekat, hned kód 2; jiná než celočíselná hodnota = kód 2.
- **Opuštěný zámek převezme sám** (`[run-tests] prevzat opusteny zamek …`): když proces ze souboru
  `pid` už neběží, když jeho číslo mezitím dostal jiný program (po pádu nebo restartu stroje), nebo
  když zámek zůstal déle než 5 s bez souboru `pid`. Zbylou značku `PWE/t/.run-tests.lock/takeover`
  (běh zabitý uprostřed přebírání) po zhruba 2 s smaže sám (`[run-tests] smazana znacka prebirani …`)
  a zámek převezme.
- Když opuštěný zámek převzít nejde z jiného důvodu, běh to zkouší po dobu `PWE_TEST_LOCK_WAIT`
  (`[run-tests] zamek … je opusteny (…), ale nejde prevzit - zkousim to dal …`) a pak skončí kódem 2
  s radou `… koncim. Smaz ho: rm -rf <cesta k zámku>`. Hláška `jiny beh testu (PID …) neskoncil ani
  po … s` tak znamená opravdu běžící běh.
- Když zámek založit nejde, nebo opuštěný zámek nejde převzít, protože se do adresáře nedá zapisovat
  (souborový systém jen pro čtení, práva), běh pokračuje bez zámku s varováním
  `POZOR: zamek … nejde zalozit … pokracuji bez zamku`, resp.
  `POZOR: opusteny zamek … nejde prevzit - do adresare se neda zapisovat … pokracuji bez zamku`.

Návratový kód `run-tests.sh` je návratový kód `prove`.

| Soubor | Oblast |
| --- | --- |
| `00-compile.t` | `perl -c` všech modulů, `pwe.fcgi`, `debug.cgi`, nástrojů |
| `01-config.t` | `Libs::Config`: načtení, `getValue`, přepis z `PWE_CONF_*` |
| `02-log.t` | úrovně, filtry, `delay`, soubor, `sendErrorReport`, otevřený handle |
| `03-validate.t` | validátory včetně `is_sql_*`, `validate([...])`, AUTOLOAD |
| `04-user.t` | session cookie, parametry, skupiny, opts, messenger, upload |
| `05-web.t` | `genTmpl` a automatické proměnné, rb, HTTP hlavičky, layouty, AJAX JSON |
| `06-pages.t` | loadery, injektáž, autostart, routing, práva, validace, pád a reload |
| `07-dao.t` | DAO nad mock spojením: validace sloupců, UNIQUE, INSERT/UPDATE/DELETE, pool; klíčová slova SQL jen z kódu (odkaz `\'NULL'`, `\'NOW()'`) — řetězec z requestu se váže jako hodnota |
| `08-send.t` | `Libs::Send` |
| `09-dbtable-service.t` | služba `DBTable`: pomocné metody bez databáze (seznam čísel stran) |
| `10-drivers.t` | drivery MySQL/Postgre: chyby, pool lock, `prepare_cached`, ping, složení DSN a `dsn_options`; **zámek spojení** `sessionLock`/`sessionUnlock` (MySQL `GET_LOCK` se jménem `pwe.<jméno>.<databáze>`, PostgreSQL poradní zámek úrovně session, čekání, chyby, uvolnění ve zrušené transakci) |
| `11-smoke-web.t` | end-to-end nový web z generátoru bez DB v CGI režimu: úvodní stránka a hlavičky, cookie session, Bootstrap 5 a jQuery 4, vstup `debug.cgi`, ukázková stránka enginu zapnutá v `pwe.core_pages` (a 404 pro nezapnutou), statické soubory, stránka `css`, 404, `templates/` a `conf/` se neservírují |
| `12-email-service.t` | `Services::Email` nad mock entitou |
| `13-regressions.t` | drobné regrese (`reconnect`) |
| `14-tools.t` | `new-webapp.pl`, `new-module.pl`, `check-webapp.pl`, `smtp-test.pl --dry-run`: vygenerovaný web se zkompiluje a obslouží requesty, `conf/<profil>.conf` má klíče `dbversion_session_lock` a `dbversion_legacy_lock_wait`; **názvy image** (`PWE::ToolEnv` proti shell funkcím `tools/lib/images.sh`: výchozí tag = verze z `VERSION` bez gitu, nástroje nemají název image napevno); **`Dockerfile` webu** (kontroly nad instrukcemi šablony: jediný `FROM` — `pwe-<profil>` u webu s databází, `pwe-base` u webu bez databáze —, žádný image `pwe`, `COPY --from` ani `PWE_ENGINE_TAG`, `COPY --link` pro **každou** položku adresáře `PWE/` kromě `t`, `docker` a `tools`, právě jeden `RUN` a žádné mazání, žádné `ENTRYPOINT`, `ADD`, `USER` ani `entrypoint.sh`, znovu deklarované `ARG`, `LABEL`, zapečený `PWE_PROFILE`, pořadí instrukcí; příkaz `RUN` s `mkdir` spuštěný přes `/bin/sh`; web ani výpis generátoru `entrypoint.sh` nemají); **čistý web z generátoru** (jen stránky `css`, `errorPage` a `systemPage`, volbu `--examples` generátor nezná; ukázkové stránky enginu se zapínají doplněním do `pwe.core_pages` a `pwe.core_sites`); **`check-webapp.pl` nad `Dockerfile` ze starších šablon** (varování se znaky staré šablony a radou k přegenerování, `Dockerfile` webu bez databáze u webu s `conf/<profil>.conf`); **vstupní skript `docker/entrypoint.sh`** (symlink `conf/database.conf` podle `PWE_PROFILE`, dočasné adresáře, běh mimo adresář webu, varování na stderr včetně chybějícího ovladače databáze — s falešným `perl` v `PATH`, aby výsledek nezávisel na ovladačích testovacího image —, běh bez práv roota nad adresářem jen pro čtení); **`Dockerfile` závislostních image** (pět stage `base`, `mariadb`, `mysql`, `postgres`, `debugger`, jediná instrukce `COPY` = vstupní skript — žádný kód enginu ani web —, přesný seznam balíčků stage `base`, `curl` jen v `debugger`, `PERL_CPANM_OPT`, `ENTRYPOINT` jen v `base`); **`.dockerignore`** (soukromé klíče a lokální soubory webu se do image nedostanou, veřejné `*.pub` ano; dočasná data a `conf/database.conf` webů ani testy enginu `PWE/t` se nedostanou do žádného image); **`docker-compose.yml`** (služba `fcgi` bere image z `PWE_FCGI_IMAGE` s výchozím `pwe-<profil>`, služby `fcgi` a `debugger` berou registr a tag z proměnných s výchozím `latest` a entrypoint nepřepisují, `debugger` má `init: true`, web určuje jen povinná proměnná `PWE_WEBAPP`); nástroje a šablony nezmiňují zrušené image `pwe` a `pwe-static` jinde než při jejich odmítnutí; **repozitář bez hotového webu** (nástroje, `Dockerfile`, bake, compose, pipeline ani `Makefile` neodkazují na žádný web, na image webu ani na volbu `--examples`). Čte skutečný adresář `PWE/`: zapomenutý soubor přímo v něm (záloha editoru, `nytprof.out`) shodí kontrolu úplnosti `COPY`. `new-module.pl`: stránka bez vzhledu (`--site none`, `--site ''`) a služba `UserAccount` injektovaná stránce do `$USER` |
| `15-two-roots.t` | dva kořeny: fixture web `t/fixtures/app2` mimo engine, `core_*`, přebití modulu, statika, verze |
| `16-ui-templates.t` | sdílené šablony Bootstrap 5, přítomnost assetů |
| `17-performance.t` | cache `Template`, MIME statiky, ping interval, session bez druhého SELECTu, atomický zápis opts, limit reportů |
| `19-session.t` | `Services::Session::regenerate` (nové sid, přenos dat) a `cleanupExpired` (úklid expirovaných řádků) nad mock DAO |
| `20-debug-entry.t` | ladicí vstup `debug.cgi` nad fixture `app2`: CGI režim (shoda `SCRIPT_FILENAME` s názvem skriptu), spuštění relativní cestou, návratový kód při chybě startu, FastCGI server pod debuggerem (`perl -d`) a signál INT (server a klient FastCGI z `PWE::TestServer`) |
| `21-image-tools.t` | shellové nástroje kolem image (`tools/lib/images.sh`, `build-images.sh`, `run-tests.sh`, `perl-compile.sh`, `pwe-cgi.sh`, `run-webapp.sh`, `smoke-images.sh`), `Makefile` a pravidla `docker-bake.hcl` a `.github/workflows/images.yml`: tag = verze z `PWE/VERSION` bez gitu a bez ohledu na větev (`pwe_image_version`, shoda s `PWE::ToolEnv`), názvy image a závislostní image profilu (`pwe_image_names`, `pwe_profile_image`), kontrola `PWE_IMAGE_TAG`, rada při chybějícím image (cíl sestavení, zrušené image `pwe` a `pwe-static`), `build-images.sh` s pěti cíli, tagy `<verze>` a `latest`, pojistkou `--push` a odmítnutím zrušených cílů (`pwe`, `static`, `example-*`), hodnoty voleb, dočasná databáze testů (`PWE_TEST_DB`: kontejner a síť podle čísla procesu, prázdné databáze, úklid i při chybě), zámek pracovní kopie (i zbylá značka přebírání a opuštěný zámek, který nejde převzít), připojení `make cgi` jen ke stacku téhož webu, neznámý profil, varování a `PWE_FCGI_IMAGE` v `run-webapp.sh` (`static` → `pwe-base`), kouřové kontroly (závislostní image bez enginu a webu, image webu založeného generátorem nad kontrolovaným image — `web-static`, `web-mariadb`, úklid dočasného webu a image, `--no-web` —, srovnání vstupního skriptu s pracovní kopií, `--tree`/`--no-tree`, `SKIP`), recepty cílů `Makefile` (text vždy, `make -n` jen když je v image `make`, tedy ne v `pwe-base`), základ image připnutý na digest ve všech voláních bake, každý z 5 cílů bake s tagy `<verze>` a `latest`. Git a docker nahrazují falešné programy na začátku `PATH`; nástroje běží z kopie v dočasném stromu (s vlastním zámkem a vlastním `PWE/VERSION`, ne se zámkem vnějšího běhu). Jen moduly jádra Perlu. Změna receptu v `Makefile`, nový cíl nebo delší hlavička `make help` znamená upravit tabulky v testu. `pwe-cgi.sh`: proměnné z `conf/local.env`, volba `--cli` a její návratový kód; `make maintenance … ARGS=status` končí 0 |
| `22-k8s-tool.t` | `tools/k8s.sh` (cíle `make k8s-*`): bez `KUBE_CONTEXT` se ke clusteru nic nepřipojí, každý `helm`/`kubectl` dostane kontext výslovně, přepínače měnící cluster se odmítnou; nasazení podle digestu; **vzory hodnot** `template-*` (jde s nimi jen `template`, ostatní příkazy končí radou, jak vzor zkopírovat), **vyhrazené názvy** image PWE (závislostní image a zrušené `pwe`, `pwe-static`, `pwe-example-*`, i s cestou; názvy jen podobné projdou), neplatný název image a neznámý profil, a **vlastní web** (`K8S_REGISTRY`, výchozí tag `latest`, argumenty `docker buildx build` bez `PWE_ENGINE_TAG`, závislostní image podle profilu — `static` → `pwe-base` — a kontrola jeho platformy, odmítnutí `Dockerfile` ze starší šablony); ochrana hesel (chybějící soubor s hesly při nezjistitelném stavu clusteru, pojistka `delete`), hesla ze vzoru `secrets-<název>.example.yml`, `kubernetes/local.env`, kontrakt values souborů (`ghcr.io/kukam`, `latest`, `FCGI_SOCKET_PATH` `127.0.0.1:7779`, žádný `containerPort` 7779), `.gitignore`/`.dockerignore` pro místní nastavení a hesla. `helm`, `kubectl`, `docker`, `curl` a `openssl` nahrazují falešné programy — ke clusteru ani registru se test nepřipojuje; skript běží z kopie v dočasném stromu s vlastním `PWE/VERSION`; bez adresáře `kubernetes/` se přeskočí. Křížové kontroly: `Dockerfile` z generátoru (`new-webapp.pl --dir`) je pro skript přijatelný, stage v `PWE/docker/Dockerfile` a `pwe_image_names` z `images.sh` |
| `23-dbversion-lock.t` | zámek migrace `Libs::MyDBI::checkDbversion` nad falešnou databází v paměti (bez skutečné DB): pořadí operací nad čistou databází, nic k migraci = žádný zápis, převzetí opuštěného zámku `lockid` (záporný hned, kladný až po `dbversion_legacy_lock_wait` beze změny), čekání na zámek spojení, režimy bez zámku spojení, dva současně startující procesy, tabulka bez řádku, chyba kroku a selhání zápisu verze, uvolnění zámků na všech cestách ven, `requestStop` při čekání, před migrací a mezi kroky, opakování připojení v `new()`. Každý scénář má hlídač času (`alarm`), takže návrat původní chyby sadu nezablokuje |
| `24-shutdown.t` | ukončování a socket `pwe.fcgi` nad **skutečným FastCGI serverem** (fixture `app2`): jednorázové CGI, `TERM` v nečinnosti, uprostřed requestu (odpověď celá, databáze připojená do konce requestu, socket zavřený hned, kód 0), těsně před čekáním na request a během startu (i přerušení `Libs::MyDBI` čekající na nedostupnou databázi — jen s `DBD::mysql`, v `pwe-base` se přeskočí), `USR1`, jiný signál, spojení držené webserverem, pomalý odesílatel, prázdná spojení; `FCGI_SOCKET_PATH=127.0.0.1:<port>`, unix socket s právy 0770, `FCGI_SOCKET_PERM`, neplatná hodnota, obsazený port. Čeká jen na události (`wait_for`), nikdy pevnou dobu |
| `25-pipeline.t` | workflow GitHub Actions: skripty kroků se vyjmou z YAML a spustí v `bash` s prostředím, jaké jim dává GitHub — krok *Meta* (kdo publikuje: výchozí větev, proměnná `PUBLISH_BRANCHES`, pull request, gitový tag; verze z `PWE/VERSION`), krok *Branch head* (s falešným `git`) a tři kroky s bake z `images.yml` i sestavení v `tests.yml` (s falešným `docker` a `jq`: všech 5 cílů, platforma, mezipaměť, připnutý základ, místní jména `arm64`, anotace každého image, stejné proměnné pro bake ve všech voláních, porušení pravidla cílů a tagů = nic se nestaví); přesný seznam 5 cílů v `BAKE_TARGETS` a jeho shoda se skupinou `default` v `docker-bake.hcl`, zákaz `pwe-static`, samostatného image `pwe` a image webu; podmínky přihlašovacích a publikačních kroků vyhodnocené pro `pull_request`, `push` i `workflow_dispatch`; job nemá `if`, pořadí kroků, akce připnuté na SHA, časové limity; bake dostává jen `REGISTRIES`, `VERSION`, `SOURCE` (žádný tag podle větve), cesty `on.push.paths` = `on.pull_request.paths` = `IMAGE_PATHS` (žádný web z repozitáře mezi nimi není), seznamy cest Images a Tests se nepřekrývají. Nic nestaví a k registru se nepřipojuje; bez `.github/workflows` se přeskočí |
| `26-user-security.t` | bezpečnost `Libs::User`, `Services::Session` a `Services::UserAccount`: náhodné tokeny a session id z `/dev/urandom`, token proti CSRF (`csrfToken`, `checkCsrfToken`), souborové session (zápis jen při změně, expirace, úklid, žádné parametry requestu na disku, práva souboru), `destroySession`, bezpečný upload (`saveUploadFile`: přípony, velikost, počet, jména, úrovně logu chyb návštěvníka), DB session (délka User-Agent, expirace, jazyk nové session, žádný zbytečný dotaz, běh bez ukládané session — `setSessionless`) |
| `27-infra-security.t` | `Libs::Pics` (spouštění bez shellu, kontrola typu a voleb), `Libs::Send` (přílohy, hlavičky na jednom řádku, RFC 2047, náhodné hodnoty, TLS a `auth_require_tls`), `Libs::Log` (jednořádkový zápis, id requestu, maskování, obsah reportu), `Services::Email` a `Entities::MailQueue` (přílohy mimo veřejný adresář, seznam adres, souběžné odesílání pod zámkem) |
| `28-db-security.t` | databázová vrstva bez skutečné databáze: stav spojení mezi requesty (`Libs::MyDBI::endRequest` — rollback nepotvrzeného zápisu, ovladače, DAO), validace přes entity (`Libs::Entities`), služba `DBTable` — stav tabulky jen z adresy requestu (`tableid`, `gopage`, `ordercolumn`, `orderby`, `maxrow`, `nlimit`), nic se neukládá a mezi requesty nepamatuje, dotaz vždy od stránky, id tabulky z názvu, `pagestate`/`orderstate`, meze hodnot z requestu, šablony `pagination.html`, `pager.html` a `orderby.html` |
| `29-tools-security.t` | bezpečné výchozí hodnoty nástrojů, nového webu a vývojového stacku: `Libs::Config::isDevelopment` a přísné čtení `pwe.development` (`false`/`off`/`no` režim nezapnou), výchozí `pwe.core_pages` bez generátoru kódu; nový web z `new-webapp.pl` (vývojový režim vypnutý, nikdo není `admin`, upload vypnutý, limit těla requestu, `.htaccess` jako seznam povolených cest, `.gitignore`, `PWE_CONF_pwe_development=0` v `Dockerfile`, odmítnutí neplatného `--lang`, `--dir` jako cesta); `new-module.pl` (šablony v `PWE/tools/templates`, POD v kostrách, odmítnutí neplatných názvů ve volbách, výchozí adresáře modulů, odvozený vzhled bez proxy hooků); varování `check-webapp.pl` k provozu; `docker-compose.yml` (porty jen na `127.0.0.1`) a šablona nginx (nahrané soubory: `nosniff`, příloha, žádný aktivní typ; rozbalení šablony bashem); nový web bez databáze i s databází (`make check` bez chyb a varování, escapování výstupu šablon, formuláře POST s tokenem, DBI trace vypnutý, běh úvodní stránky, `/healthz` a chybové stránky); **kostry v dokumentaci** (`docs/04`, `07`, `08`, `09`, `AGENTS.md`) se shodují s výstupem generátoru a zkompilují se; varování `make check` na pole hesla s názvem, který log nemaskuje, a na službu `Sitemap` s `http.base_url` bez schématu |
| `30-dispatch-security.t` | dispatch: `Libs::Validate` (nové a zpřísněné validátory), `Libs::Pages` (validace a `pwe.strict_validation`, atributy `method`, `csrf`, `internal`, práva 401/403), `Libs::Services`, `Libs::Sites` a smyčka requestu v `pwe.fcgi` (výjimky mimo akci, `HEAD`/`OPTIONS`/405, sonda `/healthz`, id requestu), text varování při startu o akci s validací bez atributu `error` (podle `pwe.strict_validation`, ne pro akce `json` a `cli`). Web si zakládá sám v dočasném adresáři |
| `31-web-security.t` | render vrstva (`Libs::Web`), šablony a stránky enginu, `pwe.js`: vložení HTTP hlaviček, XSS chybové stránky, atributy session cookie, bezpečnostní hlavičky, servírování nahraných souborů, upload v ukázce `formExamples`, filtry šablon, token proti CSRF, `redirect`, `url`/`absUrl`, metadata stránky, stránka `css` (statický soubor, překlad SCSS bez shellu, locale překladače — se skutečným `/usr/bin/sass`, je-li v prostředí). Web si staví sám v dočasném adresáři |
| `32-engine-followup.t` | zpráva (messenger) z dřívějšího requestu na chybové stránce, `templates/DumpData.tmpl` jen ve vývojovém režimu, adresář dočasných souborů uploadu (`pwe.cgi_tmpdirectory`), sonda nad databází včetně odpovědi 503, rozepsaná odpověď při pádu akce, vypnutí session cookie pro request; nad jednorázovým CGI i skutečným FastCGI serverem, databázi nahrazuje ovladač podstrčený dočasným webem |
| `34-resource-bundle-cache.t` | cache resource bundlů (`Libs::Web::resourceBundleLoad`): statické soubory `rb*.tmpl` se vyhodnotí jednou za proces a výstup šablon se nemění, soubor s proměnnou se nekešuje, render cache nezmění, změna souboru, starší kopie `templates/resource_bundle.tmpl`, klasifikace souborů (texty, pole textů pro množné číslo), všechny bundly enginu z cache = vyhodnocené šablonou |
| `35-loader.t` | společný základ loaderů `Libs::Loader` a jeho potomci `Libs::Pages`, `Libs::Sites`, `Libs::Services`, `Libs::Entities`: dědičnost, **nezměněný seznam metod a jejich signatur** (každá metoda z verze před společnou třídou je definovaná přímo v balíčku potomka a má stejnou hlavičku POD), které obecné metody potomek přepisuje; zdrojový kód (společná třída nemá stav a nevolá `$LOG`, adresáře prochází jen `findModules` a `registerResourceBundle`, `Class::Inspector` jen `loadModule`); hledání modulů ve dvou kořenech (seznam povolených z `pwe.core_<typ>`, přebití modulu webem, přeskočené adresáře); texty, úrovně a **balíček** záznamů v logu při startu a po pádu (žádný záznam nenese `Libs::Loader`, filtry `log.filter_list` a `log.exclude_list` platí i pro záznamy společné třídy); abecední pořadí injektáže; pád stránky = nová instance, pád služby a vzhledu = tatáž instance, obsah hlášení chyby; při běžném requestu se nic nenačítá, neprochází ani nezkoumá; společná kostra kontrol `exist` / `validate` / `unique` — stejné zadání a stejný request pro všechny tři, liší se jen klíč chyby a práce s instancí entity (prefix, `parametr#sloupec`, vnořené hashe v abecedním pořadí, prázdné hodnoty, primární klíč z requestu předaný beze změny včetně `%s`). Web si zakládá sám v dočasném adresáři, databázi nahrazuje entita v něm |
| `36-hardening.t` | zpevnění zapínaná konfigurací: **přísný režim session** (`pwe.session_strict`) se soubory opts (cizí id nahrazeno, soubor vzniká při odeslání cookie s právy 0600 a nepřepisuje se, vydané id přijato, odpověď bez cookie soubor nezakládá, expirovaný a poškozený soubor, `regenerateSid`/`destroySession`, selhání zápisu, web bez úložiště) i s DB session (`Services::Session` nad napodobeným DAO: jediný `SELECT`, řádek jen pod novým id); hlavičky **`http.hsts`, `http.csp`, `http.csp_report_only`** (výchozí stav bez hlaviček, HSTS jen přes HTTPS, všechny typy odpovědí, přepsání a vypnutí pro jednu odpověď, žádné zdvojení s `http.security_headers`, vložení CR/LF) |
| `37-password.t` | hash hesla: `Libs::Password` (bcrypt přes `crypt()`, známé vektory PHP `$2y$` a Openwall `$2a$`, odmítnutí prázdného hesla, hesla nad 72 bajtů a nulového bajtu, náhradní schéma bez bcryptu), metody `$USER->hashPassword` / `verifyPassword` (stejný počet výpočtů pro existující i chybějící hash, volba `legacy`, heslo ani hash v logu) / `passwordNeedsRehash`, validátor `is_password` a nástroj `passwd.pl` |
| `38-throttle.t` | limit počtu pokusů: služba `Services::Throttle` nad soubory (okno, klíče, tvar a práva úložiště, strop počtu klíčů, souběh 8 procesů bez ztráty pokusu, výpadek úložiště s `fail_open` 1 i 0), klíč z requestu (IPv4, IPv6 /64, parametr), atribut stránky `throttle` (429 s `Retry-After`, pořadí kontrol — 405/401/403 se nepočítají, atribut špatného tvaru = 500), úložiště v databázi nad maketou (příkazy SQL obou ovladačů, pořadí zápis → commit → čtení, úklid, **odmítnutí po nepotvrzeném zápisu stránky**) a celý engine přes `pwe.fcgi`. S proměnnou `PWE_TEST_THROTTLE_DB=<profil>:<host>` navíc proti skutečné databázi (web z generátoru, souběh 6 procesů) — `run-tests.sh` ji do kontejneru nepředává, test se pak pouští přímým `docker run` v síti databáze |
| `39-json.t` | JSON API: `Libs::Json` (převod oběma směry, hloubka, neplatný vstup, čísla a řetězce), `$USER->getJsonBody` a `getJsonError` (typ obsahu, limit `pwe.json_max`), atribut stránky `json` (415, 413, 400, chyby ve formátu JSON včetně polí validace, klíče těla jako parametry), `$WEB->printJson`, chyby podle parametru (`getFieldErrors`), názvy stavů v chybové odpovědi (`409` = `Conflict`), atribut `cors` a `http.cors` (preflight, povolené adresy, `Vary`), CSRF u JSON requestu přes `pwe.fcgi`. Web si zakládá sám v dočasném adresáři |
| `40-files.t` | soubory a podmíněné requesty: `$WEB->sendFile` a `sendData` (typ podle přípony, `Content-Disposition`, kořeny `pwe.sendfile_roots`, symbolické odkazy a cesta mimo kořen, `Range` 206/416, `HEAD`, 304, `X-Accel-Redirect` s `pwe.accel_prefix`), `$WEB->notModified` a volby `etag`, `last_modified` u `printHttpHeader`. Pomocný modul `PWE/t/lib/PWE/TestWeb.pm` (dočasný web testu) |
| `41-format.t` | formátování a texty: `Libs::Format` (čísla, zaokrouhlení, měna, datum, množné číslo cs/sk/pl/ostatní, stránkování), metody `$WEB->formatNumber`, `formatMoney`, `formatDate`, `plural`, `paginate` podle jazyka requestu a `http.locale`, filtry šablon `number`, `money`, `date`, `pwe.plural`, šablona `templates/pagination.html` (odkazy, escapování), `$WEB->rb` a `pwe.rb`, jazyk podle `Accept-Language` (`detectLanguage`, `http.detect_language`, volba návštěvníka má přednost) i přes `pwe.fcgi` |
| `42-cache.t` | cache dat: služba `Services::Cache` — `set`/`get`/`delete`/`clear` s prefixem, platnost (čas řídí `$Services::Cache::Cache::NOW`, test nečeká), kopie hodnot, odmítnutí objektů a odkazů na funkce, `fetch` (zásah, výpočet, výjimka, `undef`), limity `max_bytes`, `max_items`, `max_files`, `cleanup_every`, **více procesů** (`fork`: přepis, smazání a `clear` z jiného procesu, otisk souboru při dvou zápisech v jednom okamžiku, čtenář při souběhu čtyř zapisovatelů vždy dostane celou hodnotu), úložiště `memory`, výpadek úložiště (soubor na místě adresáře, adresář na místě souboru, adresář bez práva zápisu — jen mimo roota) a poškozené soubory, klíče (cesta v klíči, nulový bajt, délka), práva souborů a adresářů, celý engine přes `pwe.fcgi`. Web si zakládá sám v dočasném adresáři |
| `43-http-client.t` | klient HTTP: služba `Services::Http` nad místními servery HTTP a HTTPS (potomci testu na 127.0.0.1, certifikát vlastní autority) — metody a co server dostal, JSON v bajtech UTF-8, chyby `http`/`timeout`/`too_large`/`connect`/`tls`, rozpočet času, přesměrování (limit, metoda, tělo a hlavičky na jiný server), neplatné adresy a hlavičky, `public_only` (tabulka `addressClass`, podstrčený resolver, spojení na ověřenou adresu), přesměrování z veřejné adresy na neveřejnou bez `public_only`, obsah logu, jeden request celým enginem |
| `44-images.t` | miniatury obrázků: služba `Services::Images` — `info` z hlavičky souboru, geometrie `contain`/`cover`, formáty, průhlednost, EXIF, sRGB, odstranění metadat, meze voleb, cache (název, práva, zásah bez dekódování, změna zdroje), `purge`, `cleanup`, bezpečnost cesty a názvů s předponou dekodéru, obsah, který není obrázek, limity, výpadek úložiště a knihovny, `images.roots`, celý engine přes `pwe.fcgi` a samostatný proces (jedno vlákno, `fork`). Obrázky si test vyrábí sám; bez WebP v knihovně se části s WebP přeskočí |
| `45-runtime.t` | běh enginu: konfigurace z prostředí (`PWE_CONF_*` pro pole, přípona `_FILE`, hash se nepřepisuje, `getBool`, `getList`, `requireValue`, `pwe.require_conf` při startu), režim údržby (soubor příznaku, `pwe.maintenance`, `Retry-After`, `/healthz`, statické soubory, JSON, jazyk, `pwe.maintenance_allow` s IPv4 i IPv6, vlastní šablona), atribut `cli` a `pwe.fcgi --cli` (tělo bez hlaviček, návratové kódy 0/4/5, proměnné webserveru argument vypínají), limit doby akce (`pwe.request_timeout`, atribut `timeout`, spolknutá výjimka, rozepsaná odpověď) a skutečný FastCGI server (údržba bez restartu, akce `cli` přes server 404, request po vypršení limitu, `TERM`); běh `--cli` neukládá session; `pwe.fcgi` načítá `CGI.pm` bez importu funkcí |
| `46-forms-log.t` | formuláře, zprávy a log: `Libs::Log` (auditní záznam — názvy, maskování, `uid`, úrovně, `log.audit`; záznam requestu; formát JSON — platnost každého řádku, UTF-8, čísla, zkrácení, měření času), celý engine (stav a doba v záznamu requestu, vlastní stav akce, hlavička `X-Request-Id` ve všech druzích odpovědí a její očištění, log enginu v JSON), `$WEB->addMessage` (úrovně, escapování, seznam, spojení se `setMessenger`, přesměrování, AJAX, vlastní šablona, předání do session databáze), `templates/form_field.html` (typy polí, vrácená hodnota, heslo, chyby deklarativní i z `addFieldError`, skupina zaškrtávacích polí, názvy shodné s metodami Template Toolkitu, escapování, proměnné okolní šablony) |
| `49-sitemap.t` | služba `Sitemap` a stránka `sitemap`: obsah `sitemap.xml` (stránky z konfigurace, zdroje služeb webu, `lastmod`, `changefreq`, `priority`, escapování, duplicity, neplatné položky, spadlý zdroj, limit `sitemap.max_urls`), hlavičky (typ, veřejná cache, `ETag` a 304, bez cookie), `robots.txt` (`disallow`, `disallow_all`, řádek `Sitemap`), adresy `/sitemap.xml` a `/robots.txt` přes `http.routes`, přednost souboru na disku, host adres (`http.base_url` bez schématu = odpověď jen pro prohlížeč, `Cache-Control: private`), web bez služby |
| `50-routes.t` | hezké adresy (`http.routes`): `$WEB->matchRoute` (pevné, pojmenované a nepovinné části, pořadí, koncové lomítko, `.`/`..`, délka), neplatné záznamy v logu, celý engine (parametry z cesty a jejich přednost, validace, UTF-8, přednost souboru, metody, `OPTIONS`, `HEAD`, práva, CSRF, údržba, cesta z `REQUEST_URI`, web v podadresáři), `$WEB->url`, `routeUrl`, `absUrl`, proměnné `script_name` a `web_root`, stránkování, přesměrování, `http.routes_redirect`, web bez tabulky beze změny, kontroly `make check` |
| `51-accounts.t` | účty: entita `Account`, služba `Services::Accounts` a stránka `account` nad webem z generátoru s volbou `--accounts` (kroky migrace a napojení služby `UserAccount` shodné s dokumentací) — založení účtu, přihlášení (výměna id session, skupiny, špatné heslo, vypnutý účet, účet bez hesla, ověření hesla i bez účtu, nový hash), odhlášení, limity (dvojice e-mail + adresa, adresa, uplynutí okna, nulování po úspěchu), registrace (vypnutá, potvrzení odkazem a heslem z registrace, vypršelý, použitý a cizí odkaz, stejná odpověď pro adresu s účtem, účet založený někým jiným na cizí adresu), obnova a změna hesla (stejná odpověď pro neznámou adresu, ukončení ostatních session), pozvánka, obsah a jazyk e-mailů, odkazy jen z `http.base_url`, stránka přes `callPageFunc` i celý engine s cookie a tokenem proti CSRF (405, 403, 429 s `Retry-After`, 404 s vypnutou registrací, escapování), jméno z registrace mimo e-mail s potvrzením, šablona a texty přepsané stejnojmenným souborem webu, souběh osmi procesů nad jedním odkazem a jednou adresou, šablony bez vloženého skriptu, stylu a obsluhy událostí, shodné klíče textů v obou jazycích. Odkaz v e-mailu s `http.routes` (adresa od kořene webu s jedním lomítkem), pole současného hesla `password_old`. Bez databáze běží nad maketou základní třídy entit v souborech; s `PWE_TEST_ACCOUNTS_DB=<profil>:<host>` tytéž scénáře nad skutečnou databází (MariaDB, MySQL, PostgreSQL) |
| `52-csp.t` | politika CSP bez `'unsafe-inline'`: `$WEB->cspStrict` (direktivy, `default-src`, `nonce`, hash, `'strict-dynamic'`, web bez politiky) a proměnné `csp_strict`, `csp_strict_style`; `templates/href.tmpl` v obou režimech (atributy `data-pwe-*`, převod výrazu jQuery na selektor, escapování, web bez přísné politiky beze změny) a `templates/niceprice.tmpl`; šablony enginu a stránek dokumentace bez bloku `<script>`, atributů `on…`, adresy `javascript:` a stylu ve stránce; `pwe.js` a `ajaxprogress.js` (obsluha atributů, žádné HTML z řetězce, žádný `eval`); stránky `formExamples`, `ajaxExamples` a `responsive` s přísnou politikou; varování `make check` |
| `53-accounts-generator.t` | generátor webu s účty (`new-webapp.pl --accounts`): odmítnutí bez databáze, seznamy `pwe.core_*`, sekce `accounts` shodná s výchozími hodnotami služby, kroky migrace tří databází (jeden příkaz na krok, čísla bez mezer), služba `UserAccount` (`perl -c`, POD, chování nad maketami služeb), položka menu, texty, `README.md`, web bez volby beze změny; chyby a varování `make check` ke službě `Accounts`; POD skriptů `new-webapp.pl` a `check-webapp.pl` |
| `54-docs-web.t` | **weby sestavené z dokumentace** (`ukazky.web`, `ukazky-db.web`, `ukoly.web`): knihovna `PWE::DocsWeb` (čtení značek `pwe-web`, bloky `uprava`, chybně zapsané bloky a příkazy), značky v celé dokumentaci (jednotný zápis, každá kapitola ukázek má tabulku ověření a odkaz z rozcestníku), sestavení každého webu nástroji `new-webapp.pl` a `new-module.pl`, `check-webapp.pl` bez varování, konvence souborů z dokumentace (POD nad každou metodou, `KOMODO`, žádné `use Libs::…`, texty ve všech jazycích webu a jen řádky `SET rb.…`, texty použité v šablonách existují, výrazy s `\A` a `\z`, SQL jen z pevných řetězců, akce končí `return`, žádné třídy Bootstrapu 3, žádný skript ani styl ve stránce, výstup šablon přes filtr, formuláře POST s tokenem proti CSRF) a **každý řádek tabulek ověření jako request** (stav, obsah odpovědi, žádné `[E]` v logu; requesty nezapisují mimo `ramdisk`, `sessions`, `log` a `uploadfile`); weby s databází za běhu jen s `PWE_TEST_DOCS_DB` (`make test-db`); nástroj `docs-web.pl` |
| `47-consent.t` | souhlas s cookies: `$WEB->consent` a `hasConsent` (bez sekce, bez cookie, platné a neplatné hodnoty cookie, verze, vlastní název cookie, neplatné a vyhrazené názvy kategorií, cookie mezi jinými, přepis z prostředí), šablona `templates/cookie_consent.html` (lišta, atributy `data-*`, vestavěné texty česky a anglicky, přepis z `rb`, kategorie bez textu, žádný inline kód, vlastní proměnná `consent` stránky), `pweConsent` v `pwe.js` (tvar cookie shodný se serverem, `SameSite`, `Secure`, událost, odložené skripty jen pro nabízenou kategorii, bez funkcí odstraněných z jQuery 4) |
| `48-email.t` | e-maily: služba `Services::Email` — `sendTemplate` (jazyk requestu a jiný jazyk, jazyk i stránka requestu po volání beze změny, texty stránky šablony a volba `page`, předmět z klíče textu i z textu, pokusy o vložení hlaviček v každé hodnotě, neplatné adresy, více příjemců, HTML a textová část, text odvozený z HTML, UTF-8, chyby šablony, odesílatel z konfigurace, šablona bez tokenu CSRF a id session), fronta v souborech (atomický zápis, práva, pořadí, `limit`, čas `started`, počet pokusů, vyřazení po lhůtě a trvalá chyba, hlášení správci, `updateSendResult`, limity `max_bytes` a `max_files`, selhání úložiště — plný disk, selhání přejmenování, adresář bez práva zápisu, veřejný adresář, cesta s `..`), **více procesů** (`fork`: dva souběžní odesílatelé neodešlou žádnou zprávu dvakrát, zpráva opuštěná odesílatelem se po `claim_timeout` vrátí do fronty; čas řídí `$Services::Email::Email::NOW`, test nečeká), doručení na místní testovací SMTP server s kontrolou přesných bajtů zprávy, celý engine nad webem bez databáze (akce stránky přes `pwe.fcgi` zařadí e-mail, akce `cli` přes `pwe.fcgi --cli` frontu odešle), fronta v databázi nad mock entitou a tělo zprávy mimo log. Web si zakládá sám v dočasném adresáři; na skutečný server se nic neposílá; trvalé odmítnutí serverem (odpověď 5xx vyřadí zprávu hned, kódy 530–539 a `5.7.x` ne, víc serverů, `email.soft_bounce`, důvod v hlášení správci, nedoručitelné hlášení další nezakládá) a `Libs::Send::errorStep`/`errorCode`/`isPermanentError` proti skutečnému `Net::SMTP` |

Fixture weby: `PWE/t/fixtures/app/` (web uvnitř enginu, jeden kořen) a `PWE/t/fixtures/app2/`
(web mimo engine, dva kořeny). Dočasná data jdou do `PWE/t/fixtures/app*/ramdisk/`. Stránka
`tPage2` webu `app2` má jen pro testy ukončování akce `slow` (pomalý request řízený značkami
v `ramdisk/`) a `plen` (délka přijatého těla).

> `14-tools.t`, `21-image-tools.t`, `22-k8s-tool.t`, `25-pipeline.t` a `54-docs-web.t` čtou i soubory mimo
> adresář enginu (`.dockerignore`, `docker-compose.yml`, `docker-bake.hcl`, `Makefile`, `kubernetes/`,
> `.github/workflows/`, `docs/`); kde chybějí, příslušné kontroly přeskočí. Žádný test nepotřebuje hotový
> web ve `webapps/` — weby si testy zakládají generátorem nebo sestavují z dokumentace do
> `PWE/t/fixtures/app/ramdisk/`.

## Weby z dokumentace

Dokumentace obsahuje tři úplné weby — `ukazky.web` a `ukazky-db.web` ([Ukázky](ukazky/README.md))
a `ukoly.web` ([12 — Tutoriál](12-tutorial-ukolnicek.md)). `PWE/t/54-docs-web.t` je z ní při každém běhu
sestaví a ověří, takže příklad, který přestane odpovídat enginu, shodí test:

| Co | `make test` | `make test-db` |
| --- | --- | --- |
| značky v dokumentaci, sestavení všech tří webů, `check-webapp.pl`, konvence souborů | ano | ano |
| requesty z tabulek ověření — web bez databáze (`ukazky.web`) | ano | ano |
| requesty z tabulek ověření — weby s databází (`ukazky-db.web`, `ukoly.web`) | přeskočí se | ano |

`make test-db` (`PWE_TEST_DB=mariadb|mysql|postgres PWE/tools/run-tests.sh t/54-docs-web.t`) spustí na
dobu běhu dočasnou databázi zvoleného ovladače a po doběhnutí ji odstraní; každý web dostane vlastní
prázdnou databázi a sestaví se pro zvolený ovladač (`DB=postgres` tedy ověří i kroky migrace pro
PostgreSQL). Jiný image databáze určí `PWE_TEST_DB_IMAGE` (výchozí `<ovladač>:latest`), jiné testy `ARGS`
([16 — Nástroje](16-nastroje.md#pwetoolsrun-testssh-perl-compilesh)).

Po změně enginu, která mění odpověď některé stránky ukázek, uprav kapitolu (soubor i tabulku ověření),
ne test. Web k ruční kontrole sestaví `make docs-web WEB=<web>`
([16 — Nástroje](16-nastroje.md#pwetoolsdocs-webpl--web-sestavený-z-dokumentace)).

## Pomocný modul `PWE::TestEnv`

`PWE/t/lib/PWE/TestEnv.pm` postaví engine stejně jako `pwe.fcgi` a umožní simulovat request:

```perl
use lib "$FindBin::Bin/lib";
use PWE::TestEnv;

my $E = PWE::TestEnv->boot(app => PWE::TestEnv::app2(), core => PWE::TestEnv::root());   # web + engine (dva kořeny); root() = adresář enginu PWE/
# volitelně conf => { sekce => { klíč => hodnota } } přepíše hodnoty web.conf jen pro tento test (např. pwe.core_pages)
my $out = PWE::TestEnv::capture(sub {
    PWE::TestEnv::request($E, page => 'tPage2', func => 'default', params => {x => 1}, sid => $sid);
    $E->{'PAGES'}->callPageFunc('tPage2', 'default');
});
like($out, qr/<html/, 'stranka se vykreslila');
PWE::TestEnv::finish($E);                       # flush všech vrstev
```

`$E` obsahuje singletony (`CONF`, `LOG`, `USER`, `WEB`, `PAGES`, …). Pro CGI běh celého enginu
slouží `PWE::ToolEnv::run_cgi($app, query => '…', post => '…', cookie => '…', script => '…')` a
`parse_response($out)` (`status`, `headers`, `body`) — používá je `check-webapp.pl` i smoke test.

Test, který potřebuje **běžící server**, použije `PWE/t/lib/PWE/TestServer.pm`: spustí vstupní skript
enginu (`pwe.fcgi`, `debug.cgi`) jako samostatný proces se socketem z `FCGI_SOCKET_PATH` a posílá mu
requesty protokolem FastCGI stejně jako nginx (TCP i unix socket):

```perl
use PWE::TestServer qw(free_port port_open wait_for start_server alive exit_status fcgi_get);

my $port = free_port();
my $pid  = start_server(script => "$ROOT/pwe.fcgi", cwd => $APP2, err => "$TMP/server.err",
    env => { %ENV_BASE, 'FCGI_SOCKET_PATH' => ":$port" });
wait_for(sub { port_open($port) }, 20) or die "server nenastartoval";
my ($done, $out) = fcgi_get($port, 'page=tPage2&func=default');
kill('TERM', $pid);
wait_for(sub { !alive($pid) }, 10);
my $st = exit_status($pid);                     # { code => 0, signal => 0 }
```

Používají ho `20-debug-entry.t` a `24-shutdown.t`. `PWE/t/lib/PWE/ShutdownHooks.pm` je modul jen pro
`24-shutdown.t`: načítá se do serveru volbou `perl -MPWE::ShutdownHooks` a podle proměnných
`PWE_TEST_*` zdrží start, napodobí přerušení `Libs::MyDBI`, přidá falešné databázové spojení nebo
pošle `TERM` v přesně daném okamžiku.

## Jak psát test enginu

1. Nová fixture stránka/služba patří do `PWE/t/fixtures/app/` nebo `app2/` (stejné konvence
   jako reálný modul; `rb.tmpl` končí prázdným řádkem).
2. Engine postav přes `PWE::TestEnv->boot`, request simuluj `request(...)`, výstup zachyť
   `capture`, request ukonči `finish`.
3. Úspěšný výsledek `callPageFunc` je `undef`/`''` **nebo `200`** (metoda končí `print`).
4. Každá oprava chyby má regresní test (v názvu „regrese“).
5. Test se skutečným serverem (`PWE::TestServer`) nikdy nečeká pevnou dobu — na událost (port
   poslouchá, proces skončil, soubor vznikl) čeká přes `wait_for`. Unix sockety zakládá v dočasném
   adresáři (`File::Temp`, tedy `/tmp`), ne v mountovaném repozitáři.
6. Test nesmí záviset na čísle verze enginu ani na větvi gitu; testy nástrojů si proto do dočasného
   stromu dávají vlastní `PWE/VERSION`. Sada musí projít i v `pwe-base` — co potřebuje DB ovladač
   nebo `make`, se tam přeskakuje (`skip`).
7. Před dokončením musí projít `make test` i `make compile`; změna kontraktu = zvýšit
   `PWE/VERSION` a zapsat do `PWE/CHANGELOG.md`.

## Test vlastního webu

### Statická kontrola a smoke

```bash
make check WEB=<web>                                           # struktura, konvence, rb, perl -c, smoke (bez DB)
make check WEB=<web> ARGS='--request "page=kontakt&func=default"'
make cgi WEB=<web> Q='page=kontakt&func=default' | head -20    # hlavičky + HTML, log na STDERR
```

### Jednotkový test webu v Perlu

Web může mít vlastní `t/` a používat `PWE::TestEnv` z enginu (web bez DB jde takto otestovat
celý):

```perl
#!/usr/bin/env perl
use strict; use warnings; use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../../PWE/t/lib", "$FindBin::Bin/../../../PWE/tools/lib";
use PWE::TestEnv;
use PWE::ToolEnv qw(run_cgi parse_response);

my $app = "$FindBin::Bin/..";
my ($out, $err) = run_cgi($app, query => 'page=default&func=default');
my $r = parse_response($out);
is($r->{'status'}, 200, 'uvodni stranka 200');
like($r->{'body'}, qr/Můj web/, 'titulek');
unlike($err, qr/\[E\]/, 'bez chyb v logu');
done_testing();
```

Spuštění v kontejneru: `docker run --rm -v "$PWD":/PWE -e PWE_CONF_pwe_home= -e FCGI_SOCKET_PATH= -w /PWE ghcr.io/kukam/pwe-debugger:latest prove -I/PWE/PWE webapps/<web>/t`
(nebo tag verze, jejíž image máš místně — [16 — Nástroje](16-nastroje.md#výběr-image)).

### Integrační test webu přes compose

Web s databází se testuje proti běžícímu stacku. Vzor nad webem tutoriálu `ukoly.web` (sestaví ho
`make docs-web WEB=ukoly.web ARGS=--no-verify`; přihlášení `admin` / `tajneheslo`) — celý
průchod vlastního webu je stejný skript s `curl`, cookie jar a kontrolami textu a návratových kódů
(přihlášení, formuláře a AJAX se testují stejně: POST s `page`/`func` v těle, u AJAXu `ajax_request=1`):

```bash
make run WEB=ukoly.web PROFILE=mariadb ARGS=-d
BASE=http://127.0.0.1:7778/; JAR=$(mktemp)
curl -s -c $JAR -b $JAR "$BASE?page=default&func=default" | grep -q '</html>'                 && echo OK uvodni stranka
curl -s -o /dev/null -w '%{http_code}\n' -b $JAR -c $JAR "$BASE?page=ukoly&func=default"             # 200: stránka nad databází
curl -s -o /dev/null -w '%{http_code}\n' -b $JAR -c $JAR "$BASE?page=neexistuje"                     # 404
curl -s -o /dev/null -w '%{http_code}\n' "${BASE}healthz"                                            # 200: sonda (bez cookie)
# POST: token proti CSRF patří k session – vezmi ho ze stránky načtené se stejným cookie jar
token() { curl -s -b $JAR -c $JAR "$BASE?page=ukoly&func=default" | sed -n 's/.*name="csrf-token" content="\([^"]*\)".*/\1/p' | head -1; }
curl -s -o /dev/null -w '%{http_code}\n' -b $JAR -c $JAR -d "page=prihlaseni&func=login&login=admin&password=tajneheslo&csrf_token=$(token)" "$BASE"   # 303: přihlášeno
curl -s -o /dev/null -w '%{http_code}\n' -b $JAR -c $JAR -d "page=ukoly&func=add&title=Koupit+mleko&csrf_token=$(token)" "$BASE"   # 200: úkol zapsán
curl -s -o /dev/null -w '%{http_code}\n' -b $JAR -c $JAR -d "page=ukoly&func=add&title=Koupit+mleko" "$BASE"                       # 403: bez tokenu
curl -s -o /dev/null -w '%{http_code}\n' -b $JAR -c $JAR "$BASE?page=ukoly&func=remove&id=1"                                       # 405: zápis jen metodou POST
docker compose -p pwe logs --no-log-prefix fcgi | grep '\[E\]' | grep -v 'connect_status:0'   # musí být prázdné (chyby vstupu návštěvníka jsou úrovně [W])
make down WEB=ukoly.web PROFILE=mariadb ARGS=-v
```

Tytéž requesty má tutoriál zapsané jako tabulku ověření; `make test-db` je provádí bez stacku
([Weby z dokumentace](#weby-z-dokumentace)).

Poznámky: řádky `[E] … connect_status:0 … Can't connect` hned po startu jsou čekání enginu na databázi,
která se při prvním spuštění teprve zakládá (proto je výpis vynechává); cookie platí jen pro host z adresy (bez atributu `Domain`); POST posílá `page`/`func` v těle
a s `http.csrf_check => 1` i `csrf_token` (jinak 403; token je v `<meta name="csrf-token">`, kterou
do hlavičky vkládá `templates/meta.html`, a ve skrytém poli formulářů); AJAX requesty mají
`ajax_request=1` a vrací JSON; validační chyby i odmítnutý token jsou v logu jako `[W]` z `Libs::Pages`
(úroveň validačních chyb určuje `log.validation_level`), ostatní `[E]` znamenají problém.

## CI

Testy enginu běží ve dvou workflow GitHub Actions
([17 — Nasazení](17-nasazeni.md#pipeline-github-actions)):

- **`.github/workflows/images.yml`** staví a publikuje image. Spouští se při `push` do libovolné
  větve (kromě `dependabot/**`) a u pull requestů, pokud mění vstupy image — `PWE/**` kromě `PWE/t/**`
  a `PWE/tools/**` (testy a nástroje v image nejsou; jejich změna spouští jen workflow Tests — kromě
  kouřových kontrol a toho, co spouštějí: `PWE/tools/smoke-images.sh`, `PWE/tools/lib/images.sh`, generátor
  `PWE/tools/new-webapp.pl` a `PWE/tools/lib/PWE/ToolEnv.pm`), `docker-bake.hcl`, `.dockerignore` nebo
  samotný workflow —, a ručně (*Run workflow*). Sestaví všech pět image pro `linux/amd64`, v čerstvém
  **`pwe-base`** (engine v něm není, nástroje montují checkout do `/PWE`) spustí testy a kompilaci,
  v **`pwe-mariadb`** weby s databází sestavené z dokumentace proti dočasné databázi a pak kouřové
  kontroly všech image a image webu založeného generátorem (`PWE/tools/smoke-images.sh --tree`).
  **Publikuje jen běh nad výchozí větví repozitáře a nad větvemi z proměnné repozitáře
  `PUBLISH_BRANCHES`** (před publikací ještě sestaví a zkontroluje `linux/arm64`); ostatní větve a pull
  requesty po kontrolách končí.
- **`.github/workflows/tests.yml`** pouští tytéž testy pro změny, které sada čte, ale image z nich
  nevznikají: `PWE/t/**`, `PWE/tools/**`, **`docs/**` a `AGENTS.md`** (příklady v dokumentaci jsou testem —
  [Weby z dokumentace](#weby-z-dokumentace)), `docker-compose.yml`, `docker-compose/**`, `kubernetes/**`,
  `.gitignore` a `Makefile`. Sestaví jen `pwe-base` a `pwe-mariadb` (jen na runneru) a nic nepublikuje.
  Seznamy cest obou workflow se nepřekrývají.

V obou případech:

```bash
PWE_TEST_IMAGE=<registr>/pwe-base:<tag> PWE/tools/run-tests.sh
PWE_TEST_IMAGE=<registr>/pwe-base:<tag> PWE/tools/perl-compile.sh
PWE_TEST_IMAGE=<registr>/pwe-mariadb:<tag> PWE_TEST_DB=mariadb PWE/tools/run-tests.sh t/54-docs-web.t
```

(`<tag>` je v Images verze z `PWE/VERSION`, v Tests `latest`.)

Testy v `pwe-base` (ne v `pwe-debugger`) hlídají dvě věci najednou: že engine funguje a že základ
obsahuje všechny knihovny, které engine k běhu potřebuje — test, který by vyžadoval DB ovladač nebo
ladicí nástroj, tam neprojde (nebo se musí přeskočit: část `24-shutdown.t` potřebuje `DBD::mysql`,
`make -n` v `21-image-tools.t` program `make`, requesty webů s databází v `54-docs-web.t` databázi —
ty proto běží zvlášť v `pwe-mariadb`). Při chybě se image nepublikují. Stejnou kontrolu lze
pustit lokálně: `make images ARGS='base mariadb'`,
`PWE_TEST_IMAGE="$(bash PWE/tools/lib/images.sh pwe_image pwe-base)" make test`
a `PWE_TEST_IMAGE="$(bash PWE/tools/lib/images.sh pwe_image pwe-mariadb)" make test-db`, kouřové kontroly
po `make images` přes `make images-check`. Nový test, který čte soubor mimo vstupy image a mimo cesty
workflow Tests, znamená doplnit cestu do `.github/workflows/tests.yml`; pravidla obou workflow
(kdo publikuje, pět image a jejich cíle, cesty, proměnné pro bake, krok s databází) hlídá `25-pipeline.t`.

Pro vlastní web (má vlastní repozitář a CI) je doporučený job `PWE/tools/check-webapp.pl <web>`
a případně compose stack s `curl` průchodem. Engine nad skutečnou databází ověřují weby sestavené
z dokumentace (`make test-db`, všechny tři databáze) a `51-accounts.t` s `PWE_TEST_ACCOUNTS_DB`; ostatní
testy DAO běží nad mockem (image nemá `DBD::SQLite`).
