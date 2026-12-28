# 16 — Nástroje a ladění

Vývoj běží z kořene repozitáře přes `make`, který volá skripty enginu v `PWE/tools/`. Vše, co
potřebuje Perl závislosti enginu, běží v kontejneru z image `ghcr.io/kukam/pwe-debugger:<verze>`
(tag = verze enginu z `PWE/VERSION`; skripty se do něj samy spustí znovu, když moduly na hostiteli
chybí; jak image vybrat nebo sestavit, je v oddílu [Výběr image](#výběr-image)).

Cesty `PWE/…` v této kapitole jsou relativní ke kořeni repozitáře: `PWE/` je adresář enginu
(pracovní kopie repozitáře se obvykle jmenuje také `PWE`, proto pozor na záměnu). V kontejneru
je repozitář namountovaný do `/PWE`, engine je tam tedy v `/PWE/PWE` a weby ve `/PWE/webapps/<web>`.

## `make`

```
make help
make new WEB=<web> ARGS='--db mariadb|mysql|postgres --title "..." --lang CZE,EN --accounts --dir <cesta> --force'
make module TYPE=page|service|site|entity WEB=<web> NAME=<Nazev> ARGS='...'
make check WEB=<web> [ARGS='--request "page=X&func=Y" --static --verbose']
make cgi WEB=<web> Q='page=X&func=Y' [ARGS='--post DATA --cookie C --script /assets/... --loglevel 4 | --cli']
make smtp-test WEB=<web> [ARGS='--to vas@email.cz --dry-run --debug']
make passwd [ARGS='--cost 12']
make maintenance WEB=<web> ARGS='on [sekundy]|off|status'
make run WEB=<web> [PROFILE=static|mariadb|mysql|postgres] [ARGS='-d']
make restart|logs|down WEB=<web> [PROFILE=...] [ARGS='-v']
make docs-web [WEB=<web>] [ARGS='--no-verify | --verify-only --db mariadb|mysql|postgres --db-host <host> --dir <cesta>']
make test [ARGS='-v t/06-pages.t']
make test-db [DB=mariadb|mysql|postgres] [ARGS='t/54-docs-web.t']
make compile
make images [ARGS='base debugger']
make images-check [ARGS='pwe-base pwe-debugger']
make k8s-image|k8s-template|k8s-deploy|k8s-status|k8s-test|k8s-logs|k8s-delete K8S=<název> [ARGS='...']
```

Proměnné: `WEB` (název adresáře ve `webapps/`), `PROFILE` (databáze; bez
něj se odvodí z `conf/`), `TYPE` (výchozí `page`), `NAME`, `Q` (query string, výchozí
`page=default&func=default`), `ARGS` (další argumenty skriptu), `K8S` (název nasazení do Kubernetes),
`DB` (databáze pro `make test-db`, výchozí `mariadb`).
**Každý cíl, který pracuje s webem, vyžaduje `WEB`** (`new`, `module`, `check`, `cgi`, `smtp-test`,
`maintenance`, `run`, `restart`, `logs`, `down`) — na příkazové řádce nebo jako proměnnou prostředí;
žádný web není výchozí a bez `WEB` cíl skončí ještě před spuštěním nástroje chybou
`Zadej web: make <cíl> WEB=<nazev>.web`. `make docs-web` bez `WEB` vypíše weby, které obsahuje
dokumentace. Znak dolaru se v `ARGS` a `Q` píše zdvojeně, jinak ho
`make` rozvine: `ARGS='--title "Cena $$5"'`, `Q='page=x&cena=$$5'`. `make test` spouští `prove`
v adresáři enginu, cesta k testu v `ARGS` je proto relativní k `PWE/` (`t/06-pages.t`, ne
`PWE/t/06-pages.t`). `make help` vypíše přehled cílů a na konci, ve kterých image nástroje a stack
běží a kterými proměnnými se to mění.

## Výběr image

Nástroje (`make test`, `compile`, `check`, `cgi`, `module`, `smtp-test`) běží ve výchozím
stavu v image **`pwe-debugger`** — má všechny tři DB ovladače, takže stejný image poslouží webu
s MariaDB, MySQL i PostgreSQL (`make new` kontejner nepotřebuje, generátor běží na hostiteli).
Stack (`make run`) používá pro službu `fcgi` závislostní image profilu (`pwe-<profil>`, u profilu
`static` `pwe-base`) a `pwe-debugger` pro službu `debugger`. Žádný z těchto image kód enginu ani web
neobsahuje — obojí dostává mountem repozitáře do `/PWE`. Každý image má právě dva tagy — `<verze>` (obsah `PWE/VERSION`) a `latest`;
tagy podle větve gitu neexistují. Celý název image se skládá ze dvou proměnných prostředí:

| Proměnná | Výchozí | Význam |
| --- | --- | --- |
| `PWE_IMAGE_REGISTRY` | `ghcr.io/kukam` | registr image |
| `PWE_IMAGE_TAG` | verze enginu z `PWE/VERSION` (na gitu ani na větvi nezávisí) | tag image, typicky `latest` nebo starší verze; musí to být platný tag (hodnotu s lomítkem nástroje odmítnou) |
| `PWE_TEST_IMAGE` | `<registr>/pwe-debugger:<tag>` | celý název image nástrojů — úplné přepsání (tag se pak nezjišťuje ani nekontroluje) |

```bash
make test                                                 # ghcr.io/kukam/pwe-debugger:<verze>
PWE_IMAGE_TAG=latest make check WEB=mujweb.web            # image s tagem latest
PWE_TEST_IMAGE=ghcr.io/kukam/pwe-base:latest make test    # libovolný jiný image
```

Výchozí tag sleduje `PWE/VERSION`: po zvýšení verze image s novým tagem neexistují, dokud je
nesestaví `make images` (nebo nepublikuje pipeline) — do té doby `PWE_IMAGE_TAG=latest` nebo
předchozí verze.

Funkce pro skládání názvu jsou v `PWE/tools/lib/images.sh` a používají je všechny shellové nástroje.
Perl nástroje mají totéž v `PWE::ToolEnv` (`PWE/tools/lib/PWE/ToolEnv.pm`); že obě implementace
dávají stejný výsledek, hlídají `PWE/t/14-tools.t` a `PWE/t/21-image-tools.t`:

| Funkce (shell) | `PWE::ToolEnv` | Vypíše |
| --- | --- | --- |
| `pwe_image_registry` | `image_registry()` | registr bez koncového lomítka (`PWE_IMAGE_REGISTRY`, jinak `ghcr.io/kukam`) |
| `pwe_image_version` | `image_version()` | verze enginu = obsah `PWE/VERSION` bez bílých znaků (např. `3.2.0`); musí mít tvar `X.Y.Z`, jinak hláška na stderr, nic na stdout, kód 2 (Perl: `die` se stejnou hláškou). Git ani větev se nepoužívají |
| `pwe_image_tag` | `image_tag()` | tag (`PWE_IMAGE_TAG` beze změny, jinak `pwe_image_version`). Neplatný `PWE_IMAGE_TAG`: hláška na stderr, nic na stdout, kód 2 (Perl: `die` se stejnou hláškou) |
| `pwe_image_tag_valid <tag>` | `image_tag_valid($tag)` | nic; návratový kód 0 = platný tag image (`^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$`) |
| `pwe_image_git_repo` | — | nic; kód 0 = je k dispozici git a kořen repozitáře je kořenem pracovní kopie (slouží jen `build-images.sh` pro popisek `revision` a kontrolu necommitnutých změn; tag na gitu nezávisí) |
| `pwe_image <název>` | — | celý název, např. `pwe_image pwe-mariadb` → `ghcr.io/kukam/pwe-mariadb:<verze>` |
| `pwe_image_names [deps\|all]` | `image_names($skupina)` | názvy image PWE bez registru a tagu, jeden na řádek, v pořadí, v jakém se staví a kontrolují: pět závislostních image (`deps` i výchozí `all` dávají tentýž seznam; jiná skupina = hláška a kód 2). Cíl sestavení = název bez předpony `pwe-` |
| `pwe_profile_image <profil>` | `profile_image($profil)` | závislostní image profilu: `static` → `pwe-base`, `mariadb`, `mysql`, `postgres` → `pwe-<profil>` (v něm běží služba `fcgi` stacku a vychází z něj image webu); neznámý profil = kód 2 |
| `pwe_tool_image` | `docker_image()` | image nástrojů (`PWE_TEST_IMAGE`, jinak `<registr>/pwe-debugger:<tag>`) |
| `pwe_image_missing_hint <image> [nástroj]` | — (interně `_image_missing_note()`) | když image v místním Dockeru není, třířádková rada na stderr (viz níže); vždy kód 0 |

`PWE::ToolEnv` má navíc `dockerfile_base($profil)` (řádek `FROM` šablony `Dockerfile` webu),
`engine_image_excludes()` (položky `PWE/`, které se do image webu nekopírují: `t`, `docker`, `tools`)
a `engine_image_entries([$kořen])` (položky enginu, které image webu obsahuje) — používají je generátor
webu a `make check`. Pro nástroje nad webem jsou tu `module_dirs($conf)` (adresáře modulů podle
`pwe.<typ>_dir`, výchozí jako v enginu `Pages`, `Sites`, `Services`, `Entities`), `core_allowed($conf, $typ)`
(co si web bere z enginu podle `pwe.core_<typ>`, stejná pravidla jako `Libs::Config`) a
`is_identifier($nazev)` (platný název modulu). Funkce `pwe_image_branch` a `pwe_image_tag_sanitize` (v `PWE::ToolEnv`
`image_tag_sanitize()`) z doby tagů podle větve zanikly.

```bash
bash PWE/tools/lib/images.sh pwe_image pwe-debugger                      # z příkazové řádky, Makefile, jiného jazyka
docker pull "$(bash PWE/tools/lib/images.sh pwe_image pwe-mariadb)"
. "$ROOT/PWE/tools/lib/images.sh"; IMAGE="$(pwe_tool_image)"             # uvnitř vlastního bash skriptu
```

Soubor jde načíst (`.`) z **bash i ze zsh** (výchozí shell macOS) — kořen repozitáře si v obou najde
podle vlastního umístění, takže funkce čtou správný `PWE/VERSION` odkudkoli. Spuštěný přímo
(`bash PWE/tools/lib/images.sh <funkce> [argument]`) zavolá jednu funkci; neznámý název vypíše
použití a skončí kódem 2. Tag na gitu nezávisí: na hostiteli i v kontejneru (kde git není) je to
verze ze souboru `PWE/VERSION`.

Nástroje vypisují, který image použily (`[run-tests] image ghcr.io/kukam/pwe-debugger:3.2.0`,
`[run-webapp] web=… profil=… registr=… tag=… image=…`), a když v místním Dockeru není, poradí:

```text
[run-tests] image ghcr.io/kukam/pwe-debugger:2.3.0 neni v lokalnim Dockeru, docker ho zkusi stahnout z registru.
[run-tests]   sestaveni: make images ARGS=debugger (PWE/tools/build-images.sh debugger)
[run-tests]   mistne dostupne tagy ghcr.io/kukam/pwe-debugger: 3.2.0 latest (pouziti: PWE_IMAGE_TAG=<tag>)
```

(bez místních tagů `v lokalnim Dockeru neni zadny image <repozitář>`; u `PWE_TEST_IMAGE` rada
`PWE_TEST_IMAGE=<repozitář>:<tag>`; u image mimo PWE jen `sestaveni: make images`). U zrušeného image
druhý řádek místo rady k sestavení říká, co ho nahrazuje: `image pwe-static byl zrusen: web bez databaze
bezi nad pwe-base`, resp. `image pwe byl zrusen:
engine se do image webu kopiruje z repozitare (webapps/<web>/Dockerfile), nastroje a vyvojovy stack ho
berou z mountu repozitare`. Když tedy image této verze v registru nejsou
(Docker hlásí `pull access denied`, `manifest unknown`, u `ghcr.io` také `denied` nebo
`403 Forbidden`), sestav je lokálně, použij tag, který místně máš, nebo `PWE_IMAGE_TAG=latest`,
jsou-li image publikované. Neplatný `PWE_IMAGE_TAG` (např. `feature/x`) nástroje odmítnou hláškou
`PWE_IMAGE_TAG='feature/x' neni platny tag image (…). Image PWE maji tagy <verze> (obsah PWE/VERSION) a latest.`;
`PWE/VERSION` bez verze tvaru `X.Y.Z` hláškou `Soubor …/PWE/VERSION neobsahuje verzi enginu tvaru X.Y.Z … zadej tag vyslovne: PWE_IMAGE_TAG=<tag> (napr. latest)`.
Co který image obsahuje: [17 — Nasazení](17-nasazeni.md#image).

## `PWE/tools/build-images.sh` — sestavení image

```
PWE/tools/build-images.sh [--push [--allow-dirty]] [--platform P] [--load] [--no-cache] [--print] [--set K=V] [cíl...]      (make images [ARGS='...'])
```

Sestaví image PWE přes `docker buildx bake -f docker-bake.hcl`: pět závislostních image z `PWE/docker/Dockerfile`
(cíle `base`, `mariadb`, `mysql`, `postgres`, `debugger`). Cíl `<cíl>` dává image `pwe-<cíl>` a lze ho
psát i celým názvem (`pwe-base`); bez cíle všech pět. Image webu skript nestaví — ten vzniká z `Dockerfile`
webu ([17 — Image vlastního webu](17-nasazeni.md#image-vlastního-webu)).
Registr bere z `PWE_IMAGE_REGISTRY`, verzi z `PWE/VERSION`; každý image dostane tagy `<verze>`
a `latest`. `PWE_IMAGE_TAG` se při sestavení nepoužívá. Zrušené cíle `pwe`, `static` a `example-*` skript
odmítne (kód 2) a řekne, co je nahrazuje.

```bash
make images                                   # všech 5 image → ghcr.io/kukam/<image>:<verze> a :latest
make images ARGS='base debugger'              # jen základ a ladicí image
PWE/tools/build-images.sh --print             # vypíše cíle a tagy, nic nestaví
PWE/tools/build-images.sh --no-cache base     # základ znovu bez mezipaměti (nové verze balíčků)
PWE/tools/build-images.sh --platform linux/amd64 base mariadb  # zkušební sestavení pro jinou platformu (nenačte se)
PWE/tools/build-images.sh --push              # publikace ručně, linux/amd64 i linux/arm64 (jinak ji dělá pipeline)
make images ARGS=--help                       # nápověda: cíle, volby, proměnné
```

Bez voleb se image sestaví pro platformu stroje a načtou do místního Dockeru — to stačí pro
`make run` i ostatní nástroje; skript na konci vypíše místní image s tagy `<verze>` a `latest`. Každé
sestavení oba tagy přepíše; po zvýšení `PWE/VERSION` je potřeba `make images` znovu. S `--platform`
bez `--push` jde jen o ověření, že sestavení projde (výsledek se nenačte, aby nenahradil image pro
platformu stroje; vynutit lze `--load`). `--push` vyžaduje `docker login`, nejde kombinovat
s `--load` a bez `--platform` publikuje `linux/amd64,linux/arm64`. Závislostní image kód enginu
neobsahují — po změně v `PWE/` se znovu sestavovat nemusejí, jen po změně `PWE/docker/` nebo
`docker-bake.hcl` (a po zvýšení `PWE/VERSION` kvůli tagu).

Pojistky (kód 2, nic se nestaví): `PWE/VERSION` bez verze tvaru `X.Y.Z`; `--push` z pracovní kopie
s necommitnutými změnami (obejití: `--allow-dirty`); `--platform` a `--set` bez hodnoty; neplatný
registr v `PWE_IMAGE_REGISTRY`/`PWE_IMAGE_REGISTRIES`; neznámý nebo zrušený cíl. S `--print` pojistky `--push` jen varují.
Pojistky kolem větve (odpojený `HEAD`, tag tvaru verze) zanikly spolu s tagy podle větve. Publikaci do
`ghcr.io/kukam` běžně dělá pipeline GitHub Actions (`.github/workflows/images.yml`) — jen z výchozí
větve a z větví v proměnné repozitáře `PUBLISH_BRANCHES`; ruční `--push` přepíše tagy `<verze>`
i `latest` v registru.
Tabulka voleb, proměnné `PWE_IMAGE_REGISTRIES` a `PWE_IMAGE_SOURCE`, popisky image a pipeline:
[17 — Nasazení](17-nasazeni.md#lokální-sestavení).

## `PWE/tools/smoke-images.sh` — kouřové kontroly image

```
PWE/tools/smoke-images.sh [--platform P] [--pull never|always] [--tree|--no-tree] [--no-web] [image...]      (make images-check [ARGS='...'])
```

Ověří, že každý závislostní image obsahuje to, co má (moduly a programy základu, ovladače profilu, ladicí
nástroje v `pwe-debugger`), a nic, co mít nemá (kód enginu a web, DB ovladače v `pwe-base`, ovladače jiného
profilu). Protože image webu repozitář nemá, ověřuje skript šablonu `Dockerfile` webu sestavením: po
kontrolách `pwe-base` založí generátorem web bez databáze, po kontrolách `pwe-mariadb` web s databází,
sestaví jejich image nad kontrolovaným image s enginem z pracovní kopie a zkontroluje je (řádky `web-static`
a `web-mariadb`: obsah enginu a webu v image, proces pod uid 10001, zapisovatelné jen pracovní adresáře;
`web-static` navíc vrátí stránku webu, i s kořenovým souborovým systémem jen pro čtení). Dočasný web
(`webapps/pwe-smoke-<pid>-<profil>.web`) i jeho image po sobě skript smaže; `--no-web` tuto část vynechá.
Bez jmen kontroluje všech pět image (vždy ve stejném pořadí); jména lze psát i zkráceně (`base`, `mariadb`),
zrušené `pwe`, `static`, `pwe-static` a `example-*` skript odmítne (kód 2). Registr a tag bere
z `PWE_IMAGE_REGISTRY` a `PWE_IMAGE_TAG` (výchozí verze z `PWE/VERSION`).
Tentýž skript pouští pipeline před publikací pro obě platformy.

```bash
make images && make images-check                          # po sestavení: všech 5 image z místního Dockeru + image webu z generátoru
make images-check ARGS='base mariadb'                     # jen vybrané
make images-check ARGS=--no-web                           # jen závislostní image, žádný web se nezakládá
PWE/tools/smoke-images.sh --platform linux/arm64          # image jiné platformy (v emulaci QEMU)
PWE_IMAGE_TAG=latest PWE/tools/smoke-images.sh --pull always   # publikovaný image (nahradí místní pod stejným tagem)
```

Výchozí `--pull never` nikdy nic nestahuje — chybějící image je `FAIL`. Srovnání vstupního skriptu
v image s pracovní kopií (`PWE/docker/entrypoint.sh`, obsah souboru) se dělá jen u místního image s tagem
rovným verzi v `PWE/VERSION`; u jiného tagu (`latest`, jiná verze) a u `--pull always` se vypíše
`SKIP <image>: srovnani s pracovni kopii …` a ověří se jen vnitřní soulad image. `--tree` srovnání
vynutí (`make images-check ARGS=--tree`), `--no-tree` vypne; image webu z generátoru se s pracovní kopií
srovnává vždy (seznam i obsah souborů enginu a webu). Výstup: řádky `OK   <image>: <popis>` /
`FAIL <image>: <popis>` s odsazeným důvodem / `SKIP <image>: <popis>`, na konci
`[smoke-images] OK: N kontrol (preskoceno: M)`; kód 0 = vše prošlo, 1 = něco selhalo, 2 = špatné
použití (`SKIP` kód nemění). Seznam kontrol:
[17 — Nasazení](17-nasazeni.md#kouřové-kontroly-image).

## `PWE/tools/new-webapp.pl` — kostra webu

```
PWE/tools/new-webapp.pl <nazev> [--db none|mariadb|mysql|postgres] [--title "Nazev"] [--lang CZE,EN] [--accounts] [--dir <cesta>] [--force]
```

Vytvoří `webapps/<nazev>/` (viz [03 — Struktura webu](03-struktura-webu.md)): `Pages/default`
(úvodní stránka + `setlanguage`), `Sites/Default` (layouty s Bootstrapem 5.3.8, menu, messenger,
`<html lang="[% lang_code | html %]">` a `templates/meta.html` s metadaty a tokenem `csrf-token`),
`Services/UserAccount` (účet a skupiny nad `Session`), `conf/web.conf` s `require_core` a
`core_*`, DB konfigurace a migrace při `--db` (tabulka `session` a tabulka `throttle` počítadla pokusů —
MariaDB a MySQL kroky 1–2, PostgreSQL 1–3; komentář na začátku `conf/<profil>.dbversion` říká, kterým
číslem začínají vlastní kroky webu) a symlink `conf/database.conf` na zvolený profil, `static/css/site.css`, `Dockerfile`, `.htaccess`, `.gitignore`, `robots.txt`, `vars`,
`README.md`, dočasné adresáře.

**Výchozí hodnoty jsou bezpečné pro provoz**; co potřebuje vývoj, se zapíná výslovně:

| Co | Výchozí | Jak změnit |
| --- | --- | --- |
| vývojový režim (`pwe.development`: výpis dat šablon, skupina `admin` pro každého návštěvníka) | `0`; `Dockerfile` zapéká `PWE_CONF_pwe_development=0` | pro vývoj `PWE_CONF_pwe_development=1` v `conf/local.env` |
| stránky enginu (`pwe.core_pages`) | `css`, `errorPage`, `systemPage` | `conf/web.conf`; ukázkové stránky enginu `ajaxExamples`, `formExamples` a `responsive` jen pro vývoj ([15](15-vestavene-moduly.md#stránky-pwepages)) |
| účty uživatelů | žádné — `Services/UserAccount` má jen místo, kam přihlášení doplnit | `--accounts` (jen s `--db`): [účty z enginu](#účty-uživatelů---accounts) |
| nahrávání souborů | vypnuté (`cgi_disableupload => 1`), tělo requestu nejvýš 1 MB | `conf/web.conf` |
| servírování `uploadfile/` enginem a výpis adresáře | vypnuté (`assets_dir` bez `uploadfile/`, `assets_browse_dir => ""`) | `conf/web.conf` |
| `.htaccess` (Apache) | veřejné jen `assets/`, `static/`, `uploadfile/`, `favicon.ico`, `robots.txt` | — |
| limit počtu pokusů | služba `Throttle` v `pwe.core_services`; počítadlo u webu s databází v tabulce `throttle` (`throttle.storage => "db"`, krok migrace 2), jinak v souborech | limit akci nastaví atribut `$self->{'throttle'}->{<akce>}` ([04](04-stranky.md#throttle--limit-počtu-volání)); sekce `throttle` v `conf/web.conf` |
| hesla | `pwe.password_cost => 12`, `pwe.password_min => 10` | `conf/web.conf` ([11](11-uzivatele-a-prava.md#hesla)) |
| ochrana proti CSRF | zapnutá (`http.csrf_check => 1`) | formuláře POST potřebují `[% INCLUDE templates/csrf.html %]`; výjimka pro akci: `$self->{'csrf'}->{<akce>} = 0` |
| metody HTTP | `http.allowed_methods => ["GET","HEAD","POST","OPTIONS"]`, ostatní 405 | `conf/web.conf` (web s REST API přidá `PUT`, `PATCH`, `DELETE`) |
| cookie session | `HttpOnly`, `SameSite=Lax`, `Secure` podle requestu (`cookie_secure => "auto"`), bez `Domain` | `http.cookie_*` |
| bezpečnostní hlavičky | `X-Content-Type-Options`, `X-Frame-Options: SAMEORIGIN`, `Referrer-Policy` (`http.security_headers`) | `conf/web.conf` (hash nejde přepsat proměnnou prostředí) |
| `Content-Security-Policy` a `Strict-Transport-Security` | politika jen pro zdroje z vlastního webu a bez skriptu a stylu napsaného přímo ve stránce (`http.csp`), HSTS na rok při HTTPS (`http.hsts`) | `conf/web.conf`; cizí zdroje (CDN, mapy, platební brána) doplň do politiky, zavádění přes `http.csp_report_only => 1` ([11](11-uzivatele-a-prava.md#content-security-policy-a-hsts)) |
| id session | přísný režim (`pwe.session_strict => 1`): engine přijme jen id, které sám vydal | `conf/web.conf` |
| uživatel procesu v image webu | `USER 10001:10001` v `Dockerfile`, zapisovatelné jen `ramdisk`, `sessions`, `uploadfile` a `log` | `Dockerfile` webu ([17](17-nasazeni.md#uživatel-procesu-v-image)) |
| validace vstupu | přísná (`pwe.strict_validation => 1`: akce s validací bez metody `error` vrátí při chybě 400), neplatné UTF-8 = 400 (`pwe.utf8_check => 1`) | `conf/web.conf` |
| stav session (opts) | soubor vzniká až se stavem, parametry minulého requestu se neukládají (`opts_save_last => 0`), expirace 48 h | `pwe.opts_*`, `pwe.expire_opts_time` |
| nahrané soubory | přípony `html htm xhtml svg xml js mjs` se odmítají navíc ke spustitelným (`pwe.upload_deny_ext`) | `conf/web.conf` |
| sonda | `pwe.health_path => "/healthz"` (odpověď `200 ok` bez session) | `conf/web.conf` |
| SMTP | přihlášení jen přes TLS (`auth_require_tls => 1`), certifikát se ověřuje (`ssl_verify => 1`) | sekce `smtp_primary` |
| log | hodnoty SQL dotazů se nelogují (`log.sql_values => 0`), řádek nejvýš 16384 znaků | sekce `log` |
| inline šablony | bloky `[% PERL %]` v inline šablonách vypnuté (`tmpl.evalperl_inline => 0`) | `conf/web.conf` |
| `.gitignore` webu | dočasná data, `conf/local.env`, soukromé klíče | — |

Generátor zapisuje do `conf/web.conf` i klíče s výchozí hodnotou, aby šly přepsat proměnnou
`PWE_CONF_<sekce>_<klic>` (ta mění jen klíč, který v souboru je). Záměrně **nezapisuje**
`pwe.static_deny_status`, `pwe.assets_untrusted_dir`, `http.cookie_legacy_cleanup`, `http.lang_codes`
a `http.ajax_content_type` — kdo je potřebuje, doplní je do `conf/web.conf` ručně. Všechny klíče
s výchozí hodnotou enginu i generátoru: [03 — Struktura webu](03-struktura-webu.md#confwebconf).
`require_core` nového webu je `">=3.0"`.

Volba `--dir <cesta>` je vždy **cesta k adresáři** (relativní se bere od aktuálního adresáře), ne název
webu ve `webapps/`; `--force` přepíše i upravené generované soubory (`Pages/default`, `Sites/Default`,
`conf/web.conf`, `README.md`). Jazyky v `--lang` smějí obsahovat jen písmena, číslice a podtržítko
(2–8 znaků), jinak generátor skončí chybou a nic nevytvoří. `conf/<profil>.conf` obsahuje i klíče zámku migrace
`dbversion_session_lock => 1` a `dbversion_legacy_lock_wait => 300`
([03 — Migrace schématu](03-struktura-webu.md#migrace-schématu-confdriverdbversion)), aby šly přepsat
proměnnou prostředí. `Dockerfile` má jediný `FROM` — závislostní image `pwe-<profil>`, u webu bez
databáze `pwe-base` (výchozí tag `latest`) — a engine (`PWE/`) i web kopíruje z kontextu sestavení;
staví se proto vždy z kořene repozitáře. Šablona `Dockerfile` je jen tady (funkce `gen_dockerfile`)
a vyjmenovává všechny položky `PWE/` kromě `t`, `docker` a `tools`: nová položka enginu znamená doplnit `COPY`
do šablony (hlídá to `PWE/t/14-tools.t`). Vlastní `entrypoint.sh` web nemá —
image webu ho dědí ze základního image ([17 — Nasazení](17-nasazeni.md#image-vlastního-webu)).
`Dockerfile` existujícího webu obnovíš tak, že web stejného názvu a profilu vygeneruješ jinam
(`PWE/tools/new-webapp.pl <nazev> [--db <profil>] --dir <dočasný adresář>`) a převezmeš z výsledku jen
`Dockerfile`.
Potřebuje jen základní Perl (běží i na hostiteli). Přes `make new` je `WEB` povinný (viz výše).

### Účty uživatelů (`--accounts`)

Volba `--accounts` založí web s hotovým přihlášením z enginu ([11 — Účty](11-uzivatele-a-prava.md#účty)).
Potřebuje databázi — bez `--db` ji generátor odmítne. Web z ní má:

| Co | Obsah |
| --- | --- |
| `conf/web.conf` | `"account"` v `pwe.core_pages`, `"Email"` a `"Accounts"` v `pwe.core_services`, `"MailQueue"` a `"Account"` v `pwe.core_entities`, sekci `accounts` (registrace návštěvníků vypnutá) a frontu e-mailů v databázi (`email.storage => "db"`) |
| `conf/<profil>.dbversion` | za kroky tabulky `throttle` kroky s tabulkami `mailqueue` a `account` a se sloupcem `session.uid`: MariaDB a MySQL 3–5, PostgreSQL 4–8 |
| `Services/UserAccount` | přihlášený účet a jeho skupiny bere ze služby `Accounts` (`$USER->getAccount()`, `getGroup()`) |
| `Sites/Default` | položka menu `rb.menu_account` („Účet“) s odkazem na `?page=account` |
| `README.md` | oddíl „Účty uživatelů“: první účet, co nastavit před provozem, odesílání fronty e-mailů |

Před provozem nastav `http.base_url` na skutečnou adresu webu (skládají se z ní odkazy v e-mailech),
`pwe.smtp_servers` a odesílatele (`email.from`); `make check` na prázdné `pwe.smtp_servers` upozorní.
Shodu výstupu generátoru s dokumentací a chování účtů nad ním hlídají `PWE/t/51-accounts.t`
a `PWE/t/53-accounts-generator.t`.

## `PWE/tools/new-module.pl` — kostra modulu

```
PWE/tools/new-module.pl page    <web> <Nazev> [--site Default|none] [--services A,B]
PWE/tools/new-module.pl service <web> <Nazev> [--services A,B]
PWE/tools/new-module.pl site    <web> <Nazev> [--parent Default] [--services A,B]
PWE/tools/new-module.pl entity  <web> <Nazev> --table <tabulka> [--dbid db1]
                                  [--force]
```

Renderuje šablony `PWE/tools/templates/{page,service,site,entity}.tmpl` — jediný zdroj koster modulů
(do image webu se adresář `PWE/tools` nekopíruje). Tytéž kostry jsou vypsané v dokumentaci pro ruční
založení modulu: [stránka](04-stranky.md#kostra), [vzhled](07-vzhled-site.md#modul-vzhledu),
[služba](08-sluzby.md#kontrakt), [entita](09-databaze-a-entity.md#definice); shodu dokumentace se
šablonami hlídá `PWE/t/29-tools-security.t`. Kostra má POD (`=head1 NAME`, blok u každé metody)
a blok `KOMODO`. Ke stránce vytvoří `main.html`, `msg.html` a `rb*.tmpl` pro
všechny jazyky z `http.languages`; k službě, vzhledu a entitě `rb*.tmpl`; vzhled dostane proxy metody na
rodičovský vzhled (`--parent`) nebo na `Libs::Web` — kromě hooků `newRequest`, `flush` a `autostart`,
které engine volá na každém vzhledu sám. Po vytvoření modulu je nutný restart enginu
(`make restart`).

| Volba stránky | Co kostra dostane |
| --- | --- |
| `--site <Vzhled>` (výchozí `Default`) | injektor `Site_<Vzhled>` (`$WEB` je vzhled webu), šablony `main.html` a `msg.html`, text `rb.<Nazev>_title`; akce `default` vykreslí `main.html` v layoutu, metoda `error` zobrazí chyby v messengeru |
| `--site none` (nebo `--site ''`) | **stránka bez vzhledu** pro JSON API, úlohu cronu a volání z cizího systému: žádný injektor `Site_*`, žádné `main.html` a `msg.html`, `rb*.tmpl` bez titulku; `$WEB` je `Libs::Web`, akce `default` odpoví prostým textem `OK`, metoda `error` vrací 400 ([04](04-stranky.md#stránka-bez-vzhledu-api-cron-callbacky)) |
| `--services A,B` | injektor `Service_<X>` pro každou službu a proměnná `$<X>` velkými písmeny (`DBTable` → `$DBTABLE`). **Služba `UserAccount` se stránce injektuje do `$USER`** (`$USER = $input;`, v bloku `KOMODO` `$USER = new Services::UserAccount::UserAccount;`), takže `$USER->getAccount()` funguje bez úprav |

U služby a vzhledu (`TYPE=service`, `TYPE=site`) dostane `UserAccount` z `--services` vlastní proměnnou
`$USERACCOUNT` — `$USER` v nich zůstává `Libs::User`.

Název modulu i hodnoty voleb `--site`, `--services`, `--parent` a `--table` se vkládají do kódu Perlu:
smí to být jen identifikátor (písmeno a dál písmena, číslice, podtržítko), `--dbid` má tvar `db<číslo>`.
Cokoli jiného skript odmítne a nic nevytvoří. Adresáře modulů bere z `pwe.<typ>_dir`; když klíč
v `conf/web.conf` chybí, platí výchozí hodnota enginu (`Pages`, `Sites`, `Services`, `Entities`).
Nástroj `conf/web.conf` webu **vyhodnocuje jako kód Perlu** (stejně jako engine a `make check`, i na
hostiteli) — nad cizím webem ho spouštěj, jen když jeho konfiguraci věříš.

## `PWE/tools/check-webapp.pl` — kontrola webu

```
PWE/tools/check-webapp.pl <web> [--static] [--request 'page=X&func=Y'] [--verbose]
```

| Kontrola | Co hlídá |
| --- | --- |
| struktura | `conf/web.conf`, adresáře modulů, žádné symlinky na engine |
| konfigurace | načtení `web.conf` (vyhodnotí se jako kód Perlu, i s `--static` a na hostiteli), `http.languages`, existence `pwe.default_page`, `require_core` vs `PWE/VERSION`, názvy v `core_*` existují v enginu, `save_opt_to = db` jen s DB a službou `Session` |
| provoz | jen **varování** na nastavení, která do provozu nepatří: `WARN pwe.development je zapnuty v conf/web.conf …` (vývojový režim), `WARN vyvojovy rezim v image: Dockerfile nenastavuje ENV PWE_CONF_pwe_development=0 …` (Dockerfile ze starší šablony), `WARN image webu bezi jako root: Dockerfile nema instrukci USER …` (Dockerfile ze starší šablony, nebo s `USER root`/`0` na konci), `WARN pwe.core_pages povoluje ukazkovou stranku enginu formExamples - ukazka formulare s nahravanim souboru (nahravat smi prihlaseny uzivatel, ve vyvojovem rezimu kdokoli) …`, `WARN pwe.cgi_maxfilesize = N MB …` (nad 20 MB), `WARN http.csrf_check je vypnuty …` nebo `… v conf/web.conf chybi (vychozi hodnota enginu je 0) …` (web není chráněný proti CSRF), `WARN http.cookie_httponly je vypnuty …`. Web v pořádku má řádky `OK   pwe.development vypnuty (provozni rezim)` a `OK   http.csrf_check zapnuty (…)` |
| šablony | `WARN` na každý formulář s `method="post"` bez tokenu proti CSRF (`<soubor>:<řádek>`; token = `[% INCLUDE templates/csrf.html %]` nebo pole `csrf_token`) — se zapnutým `http.csrf_check` engine jeho odeslání odmítne (403). `WARN pole hesla s nazvem, ktery log nemaskuje: <soubor>:<řádek> (<název>) …` pro pole typu heslo (`<input type="password">` i pole šablony `templates/form_field.html` s `type='password'`), jehož název neobsahuje žádné ze slov, která log maskuje (`pass`, `pwd`, `heslo`, `secret`, `token`, … a `log.mask_params`) — při chybě validace by se jeho hodnota zapsala do logu; pole přejmenuj (`password_old`, `heslo2`), nebo název doplň do `log.mask_params`. Hlavička vzhledu (soubor se značkou `<head>`) bez `templates/meta.html` je jen informační řádek, ne chyba |
| moduly | `<Dir>/<X>/<X>.pm`, správný `package`, blok `KOMODO`, registrace `func`, injektory `Site_*`/`Service_*` ukazují na existující moduly (web nebo `core_*`), žádné `use Libs::…`; stránka s atributem `throttle` má dostupnou službu `Throttle` (jinak `FAIL … ma atribut throttle, ale sluzba Throttle neni …`) |
| hezké adresy | s `http.routes`: `FAIL http.routes c. N (<cesta>): <důvod> - engine zaznam preskoci` (neplatný zápis cesty, stránky nebo akce), `FAIL … stranka '<x>' neexistuje …` (ani ve webu, ani v `pwe.core_pages`), `WARN … adrese tohoto tvaru odpovida uz zaznam c. M - plati prvni v poradi`, `WARN Sites/<vzhled>/<soubor>.html:<řádek> odkazuje soubor relativne k adrese stranky …` (odkaz `href`/`src` na `assets/`, `static/` nebo `uploadfile/` bez kořene webu; layout s `<base href>` se nehlásí), `OK http.routes: N cest` ([04](04-stranky.md#hezké-adresy-httproutes)) |
| skript a styl ve stránce | s politikou `http.csp`, která je nedovoluje (bez `'unsafe-inline'`): `WARN skript vlozeny do stranky: <soubor>:<řádek> (<co>), … - celkem N mist; …` pro blok `<script>` bez `src`, atribut `on…`, adresu `javascript:` a výraz JavaScriptu v `src`/`dst` šablony `href.tmpl`; `WARN styl vlozeny do stranky: …` pro `<style>` a atribut `style`; jinak `OK http.csp: zadny skript vlozeny do stranky (N sablon)`. Datový blok `<script type="application/json">` a odložený skript `type="text/plain"` se nehlásí ([11](11-uzivatele-a-prava.md#stránka-bez-vloženého-skriptu-a-stylu)) |
| účty | se službou `Accounts` v `pwe.core_services`: `FAIL sluzba Accounts potrebuje databazi …`, `FAIL sluzba Accounts injektuje sluzbu <Session\|Throttle\|Email>, ale ta neni ve webu ani v pwe.core_services …`, `FAIL sluzba Accounts potrebuje entitu <Account\|Session> …`, `WARN conf/<profil>.dbversion nezaklada tabulku account …`, `WARN conf/<profil>.dbversion nepridava tabulce session sloupec uid …`, `WARN sluzba Accounts je zapnuta, ale http.base_url je prazdne …` (nebo z něj odkaz nejde složit), `WARN sluzba Accounts: stranka '<stránka>' (accounts.page) … neni ve webu ani v pwe.core_pages` ([11](11-uzivatele-a-prava.md#účty)) |
| mapa webu | se službou `Sitemap` v `pwe.core_services`: `WARN sluzba Sitemap je zapnuta, ale http.base_url '<hodnota>' nema schema …` (nebo `… je prazdne …`) — adresy v `sitemap.xml` a `robots.txt`, `$WEB->absUrl` a kanonické adresy pak berou schéma a host z requestu (hlavička `Host`); před provozem nastav adresu se schématem, např. `https://www.example.cz` ([08](08-sluzby.md#sitemap--sitemapxml-a-robotstxt)) |
| fronta e-mailů | se službou `Email` v `pwe.core_services`: `FAIL email.storage = db, ale web nema databazi …`, `FAIL email.storage = db, ale entita MailQueue neni ve webu ani v pwe.core_entities …`, `WARN conf/<profil>.dbversion nezaklada tabulku mailqueue …`, `FAIL email.storage = '<x>' engine nezna (file, db)`, `FAIL email.dir '<adresář>' lezi v adresari, ktery web zverejnuje …` (nebo obsahuje `..`), `WARN sluzba Email je zapnuta, ale pwe.smtp_servers je prazdne …`; s volbou `--verbose` `OK fronta e-mailu (sluzba Email): soubory v <adresář> …` ([08](08-sluzby.md#úložiště-fronty)) |
| limit pokusů | se službou `Throttle` z enginu: `FAIL throttle.storage = db, ale web nema databazi …`, `FAIL throttle.storage = '<hodnota>' engine nezna …`, `WARN conf/<driver>.dbversion nezaklada tabulku throttle, ale throttle.storage = db …` (web, který službu přidal bez kroku migrace) |
| rb soubory | `rb.tmpl` + `rb_<LANG>.tmpl` pro každý jazyk, koncový prázdný řádek |
| `Dockerfile` | odpovídá šabloně generátoru: `FROM` závislostního image (`pwe-base` u webu bez databáze, `pwe-<profil>` u webu s databází) a `COPY` každé položky enginu z `PWE/` (kromě `t`, `docker` a `tools`). Jinak jen **varování** — `WARN Dockerfile je ze stare sablony (<znaky>): … Vygeneruj novy: PWE/tools/new-webapp.pl <web> [--db <profil>] --dir <docasny adresar> a prevezmi z nej Dockerfile (vlastni upravy prenes rucne)`; znaky jsou např. `2x FROM - image pwe jako zdroj enginu`, `ARG PWE_ENGINE_TAG`, `COPY --from=engine`, `zaklad pwe-static - image byl zrusen`, `engine se nekopiruje z kontextu sestaveni (zadne COPY PWE/...)`, `chybi COPY polozek enginu: PWE/…`, `vychozi PWE_IMAGE_TAG=master`, `vlastni ENTRYPOINT / entrypoint.sh`. Dále `WARN Dockerfile je pro web bez databaze (PWE_PROFILE=static, zaklad pwe-base nema ovladace databaze), ale web ma conf/…` (web dostal databázi až po založení) a `WARN Dockerfile: radek FROM vysledneho image (…) se lisi od sablony generatoru (…)` (i u záměrně přepsaného `FROM` — registr a tag patří do `--build-arg`). V pořádku: `OK Dockerfile: FROM a kopie enginu podle sablony generatoru` |
| `perl -c` | všechny vlastní moduly (přeskočí `--static`) |
| smoke | výchozí stránka 200 + HTML, neznámá stránka 404, každá vlastní stránka s akcí `default` nesmí vrátit 500 (přeskočí `--static`; u webu s DB se přeskakuje — použij běžící stack) |

Výpis `OK`/`WARN`/`FAIL`, návratový kód 1 při jakémkoli `FAIL`. `--request` přidá vlastní smoke
request. Když hostitelský Perl nemá závislosti enginu, spustí se skript bez volby `--static` celý
v kontejneru nástrojů ještě před prvním výpisem — každá kontrola je ve výstupu jednou.

## `PWE/tools/docs-web.pl` — web sestavený z dokumentace

```
PWE/tools/docs-web.pl --list                                                    (make docs-web)
PWE/tools/docs-web.pl <web> [--dir <cesta>] [--docs <soubory>] [--no-verify | --verify-only]
                            [--db mariadb|mysql|postgres] [--db-host <host>]    (make docs-web WEB=<web> ARGS='...')
```

Dokumentace obsahuje úplné weby: `ukazky.web` a `ukazky-db.web` ([Ukázky](ukazky/README.md)) a `ukoly.web`
([12 — Tutoriál](12-tutorial-ukolnicek.md)). Skript je z ní sestaví týmiž nástroji, jaké kapitoly uvádějí
(`new-webapp.pl`, `new-module.pl`), a ověří: každý řádek tabulek ověření pošle jako request enginu v režimu
CGI a porovná stav a obsah odpovědi.

```bash
make docs-web                                   # weby v dokumentaci a počty jejich kroků
make docs-web WEB=ukazky.web                    # sestaví webapps/ukazky.web a ověří ho
make docs-web WEB=ukazky.web ARGS=--verify-only # ověří už sestavený web (po vlastní úpravě)
make docs-web WEB=ukoly.web ARGS='--db postgres'   # web s databází pro PostgreSQL místo MariaDB
make run WEB=ukazky.web PROFILE=static          # sestavený web je obyčejný web
```

| Volba | Význam |
| --- | --- |
| `--list` | vypíše weby, které dokumentace obsahuje, s počtem kroků sestavení a ověřovaných requestů |
| `--dir <cesta>` | sestavit jinam než do `webapps/<web>`; adresář nesmí existovat (hotový web skript nepřepisuje) |
| `--docs a.md,b.md` | číst jen tyto soubory místo celého `docs/` — sestavení webu jen z části kapitol |
| `--no-verify` | jen sestavit |
| `--verify-only` | nic nesestavovat, ověřit existující adresář webu |
| `--db <ovladač>` | web s databází sestavit pro jiný ovladač, než uvádí kapitola (nahradí hodnotu `--db` příkazu `make new`) |
| `--db-host <host>` | adresa databáze pro ověření webu s databází (`PWE_CONF_dbi_db1_host`) |

Návratový kód: 0 = sestaveno a ověřeno, 1 = chyba sestavení nebo ověření (výpis `FAIL` s důvodem —
jiný stav, chybějící nebo zakázaný úsek odpovědi, chyba `[E]` v logu enginu), 2 = chybné použití.

**Web s databází** se bez `--db-host` jen sestaví; tabulky ověření potřebují běžící **prázdnou** databázi
(počítají s čísly řádků od 1 a s prázdným počítadlem pokusů), proto je pohodlnější nechat je testu:
`make test-db` si databázi na dobu běhu spustí sám ([18 — Testy](18-testy.md#weby-z-dokumentace)).

**Značky v dokumentaci.** Blok, který do webu patří, má nad sebou komentář HTML
`<!-- pwe-web: <web> | prikaz|soubor <cesta>|uprava <cesta>|overeni -->`; zápis bloků a tabulky ověření
popisuje [rozcestník ukázek](ukazky/README.md#jak-kapitoly-číst). Značka uvnitř bloku kódu se nečte
(ukázka zápisu). Chybně zapsaná značka, příkaz jiný než `make new` a `make module` nebo úprava, která
na soubor nesedí, sestavení zastaví s místem v dokumentaci (`DocsWeb: docs/…md:<řádek>: …`). Knihovna:
`PWE/tools/lib/PWE/DocsWeb.pm`.

## `PWE/tools/pwe-cgi.sh` — jeden request bez serveru

```
PWE/tools/pwe-cgi.sh <web> ['page=X&func=Y'] [--post DATA] [--cookie C] [--script S] [--loglevel N] [--cli]
```

Spustí engine v **CGI režimu** (bez FastCGI socketu obslouží jeden request z prostředí a skončí)
v kontejneru; vypíše HTTP hlavičky a tělo, log enginu jde na STDERR. Návratový kód je **0 i pro odpověď
4xx a 5xx** — stav je v hlavičce `Status`.

| Volba | Význam |
| --- | --- |
| `--post DATA` | tělo requestu `POST` (`application/x-www-form-urlencoded`); `page` a `func` patří do těla |
| `--cookie C` | hlavička `Cookie` (existující session) |
| `--script S` | `SCRIPT_FILENAME` (výchozí `/pwe.fcgi`; cesta `/assets/…` vrátí soubor) |
| `--loglevel N` | úroveň logu 0–4 (`PWE_CONF_log_loglevel`); bez volby 1, pokud ji neurčuje `conf/local.env` |
| `--cli` | **běh z příkazové řádky** (`pwe.fcgi --cli page=X func=Y …`) — spustí akci s atributem [`cli`](04-stranky.md#cli--akce-jen-pro-příkazovou-řádku), tedy úlohu cronu. Na výstup jde jen **tělo** odpovědi a návratový kód je kód enginu: `0` = v pořádku, `4` = odpověď 4xx, `5` = odpověď 5xx. Parametry z `Q` se berou doslova (bez dekódování `%XX`) a oddělují se znakem `&`. Nejde s `--post`, `--cookie` ani `--script` (kód 2) |

**Místní nastavení z `conf/local.env`.** Proměnné `PWE_CONF_<sekce>_<klic>` ze souboru
`webapps/<web>/conf/local.env` (SMTP účet, `PWE_CONF_http_base_url`, vývojový režim) platí i tady, stejně
jako ve vývojovém stacku: request z `make cgi` tak běží se stejnou konfigurací jako web v prohlížeči.
Hodnota se bere doslova, uvozovky kolem celé hodnoty se odstraní; proměnná ze souboru má přednost před
přihlášením k databázi stacku. `PWE_CONF_pwe_home`, `PWE_CONF_pwe_core` a `PWE_CONF_log_logout` určuje
nástroj sám.

Když běží compose stack
projektu `pwe` **téhož webu**, kontejner se připojí k jeho síti (`pwe_default`) a dostane přihlášení
k databázi (`DB_NAME`/`DB_USER`/`DB_USER_PASSWORD`, výchozí `pwe`/`pwe`/`pwe`), takže funguje i web
s databází. Který web stack spustil, pozná skript z pracovního adresáře služby `fcgi` (nebo
`debugger`). Běží-li stack **jiného** webu, k jeho síti ani databázi se nepřipojí — engine by do cizí
databáze zapsal migrace tohoto webu:

- web s `conf/database.conf` (používá databázi) skončí kódem 2:
  `[pwe-cgi] bezi stack webu <jiný>, ne <web> - k jeho siti a databazi se nepripojuji (…). Web <web> pouziva databazi (conf/database.conf), spust jeho stack: make run WEB=<web>`;
- web bez databáze proběhne bez sítě stacku s upozorněním `[pwe-cgi]`.

Když síť existuje, ale služba `fcgi` ani `debugger` neběží, request proběhne bez sítě s upozorněním.
Každá volba vyžaduje hodnotu (i prázdnou: `--post ''`); volba bez hodnoty skončí kódem 2
(`Volba --post vyzaduje hodnotu …`). Příklady:

```bash
PWE/tools/pwe-cgi.sh mujweb.web 'page=default&func=default' --loglevel 4
PWE/tools/pwe-cgi.sh mujweb.web --post 'page=kontakt&func=form&email=a@b.cz'                   # POST: page/func v těle
PWE/tools/pwe-cgi.sh mujweb.web --script /assets/javascript/pwe.js                           # statický soubor
PWE/tools/pwe-cgi.sh mujweb.web 'page=default' --cookie 'PWE-MUJWEB-WEB=C0...'                 # s existující session
PWE/tools/pwe-cgi.sh mujweb.web 'page=cron&func=minute&limit=50' --cli                         # úloha cronu: jen tělo, kód 0/4/5
make cgi WEB=mujweb.web Q='page=cron&func=minute' ARGS=--cli                                   # totéž přes make
```

**POST na web s ochranou proti CSRF** (`http.csrf_check => 1`, výchozí u webu z generátoru): bez tokenu
engine odpoví 403. Token patří k session — nejdřív načti stránku (GET), z odpovědi vezmi cookie
(`Set-Cookie`) a token (`<meta name="csrf-token" content="…">`) a pošli obojí:
`--cookie 'PWE-MUJWEB-WEB=C0…' --post '…&csrf_token=<token>'`.

Ručně uvnitř kontejneru (např. `docker compose exec fcgi bash`):

```bash
cd /PWE/webapps/<web> && . vars
QUERY_STRING='page=default&func=default' perl /PWE/PWE/pwe.fcgi
```

## `PWE/tools/smtp-test.pl` — testovací e-mail

```bash
make smtp-test WEB=mujweb.web ARGS='--to vas@email.cz'            # odešle jeden testovací e-mail
PWE/tools/smtp-test.pl mujweb.web --dry-run                       # jen vypíše výsledné SMTP nastavení
PWE/tools/smtp-test.pl mujweb.web --to x@y.cz --debug             # SMTP dialog na STDERR (obsahuje AUTH!)
docker compose exec fcgi perl /PWE/PWE/tools/smtp-test.pl /PWE/webapps/mujweb.web   # uvnitř stacku (dosáhne na mailpit)
```

Načte konfiguraci webu přesně jako engine (`Libs::Config` včetně `PWE_CONF_*`), navíc proměnné ze
souboru `--env-file` (výchozí `webapps/<web>/conf/local.env`, stejný soubor čte compose), vypíše
`host/port/ssl/starttls/authid` (heslo maskované), `auth_require_tls`, `ssl_verify` a `ssl_ca_file`,
odesílatele a příjemce a pošle krátký e-mail přes `Libs::Send`. Na přihlášení bez šifrování upozorní
(`POZOR: authid bez ssl/starttls …` — s `auth_require_tls = 1` `Libs::Send` odeslání odmítne), stejně
na vypnuté ověření certifikátu (`POZOR: ssl_verify = 0 …`).
Odesílatel: `--from`, jinak `email.from`, `web.email_from`, `web.company_email`, `web.email_admin`;
příjemce `--to`, jinak `web.email_admin`. Návratový kód 1 při chybě (spojení, TLS, AUTH, odmítnutí).
Mimo kontejner se spustí v image nástrojů (`pwe-debugger`), takže SMTP server musí být dosažitelný z Dockeru; vývojový
`mailpit` z compose sítě odtud dostupný není — pro něj použijte variantu `docker compose exec`.

## `PWE/tools/passwd.pl` — hash hesla

```
make passwd                           # zeptá se na heslo dvakrát (bez výpisu) a vypíše hash
printf '%s\n' "$HESLO" | make passwd   # heslo z prvního řádku standardního vstupu
make passwd ARGS='--cost 13'          # jiná cena (výchozí 12 = pwe.password_cost enginu)
PWE/tools/passwd.pl --verify '<hash>'  # ověří heslo proti hashi: kód 0 = souhlasí, 1 = nesouhlasí
                                      #   (přes make by se musel každý $ v hashi zdvojit)
```

Vypíše hash bcrypt (`$2b$12$…`, 60 znaků) pro `$USER->verifyPassword` — typicky heslo správce do
`conf/web.conf` nebo do proměnné `PWE_CONF_web_<klic>`. Heslo se nikdy nepředává jako argument (bylo
by vidět ve výpisu procesů a v historii shellu). Kde `crypt()` systému bcrypt neumí (macOS), spočítá
hash v kontejneru nástrojů — heslo do něj jde rourou. Hash obsahuje znak `$`: v `conf/web.conf` ho
piš do jednoduchých uvozovek, v `docker-compose.yml` a v `Makefile` každý `$` zdvoj, v shellu
jednoduché uvozovky. Kód ukončení 2 = chyba (prázdné heslo, hesla se neshodují, heslo delší než
72 bajtů).

## `PWE/tools/maintenance.sh` — režim údržby

```
make maintenance WEB=<web> ARGS=on            # zapnout (Retry-After z pwe.maintenance_retry)
make maintenance WEB=<web> ARGS='on 900'      # zapnout, Retry-After 900 s
make maintenance WEB=<web> ARGS=off           # vypnout
make maintenance WEB=<web> ARGS=status        # vypíše stav, končí kódem 0
PWE/tools/maintenance.sh <web> status         # kód 0 = údržba zapnutá, 1 = vypnutá (pro skripty)
```

Založí nebo smaže soubor příznaku `webapps/<web>/ramdisk/maintenance`; engine se na něj ptá při
každém requestu, restart není potřeba. Běží na hostiteli bez Dockeru a pracuje s pracovní kopií —
pro web namountovaný do kontejneru (vývojový stack). Web s jinou cestou v `pwe.maintenance_file`,
web v image a web ve více kontejnerech: [17 — Údržba webu](17-nasazeni.md#údržba-webu).

## `PWE/tools/run-webapp.sh` — spuštění přes docker compose

```
PWE/tools/run-webapp.sh <web> [static|mariadb|mysql|postgres] [compose příkaz a argumenty]
```

Nastaví `PWE_WEBAPP`, `COMPOSE_PROFILES`, `PWE_IMAGE_REGISTRY`, `PWE_IMAGE_TAG` (výchozí tag = verze
z `PWE/VERSION`, viz [Výběr image](#výběr-image)) a `PWE_FCGI_IMAGE` (závislostní image služby `fcgi`:
`pwe-<profil>`, u profilu `static` `pwe-base`) a spustí `docker compose` (výchozí
`up --remove-orphans`). Co spouští, vypíše na standardní chybový výstup:

```text
[run-webapp] web=mujweb.web profil=mariadb registr=ghcr.io/kukam tag=3.2.0 image=pwe-mariadb -> docker compose up --remove-orphans
```

První argument za webem musí být profil (`static`, `mariadb`, `mysql`, `postgres`), příkaz
`docker compose` (`up`, `down`, `logs`, `restart`, `ps`, `config`, `exec`, …) nebo globální volba
compose začínající pomlčkou; cokoli jiného — typicky překlep v profilu (`PROFILE=oracle`,
`PROFILE=Mariadb`) — skončí chybou `Neznamy profil nebo prikaz '<x>' (profily: static | mariadb |
mysql | postgres; …)`, kód 2, místo aby se předalo `docker compose` jako příkaz. Profil bez udání se
odvodí z `conf/database.conf` (symlink) nebo z existence `conf/<driver>.conf`, jinak `static`.

U příkazů, které vytvářejí kontejnery (`up`, `run`, `create`), navíc:

- upozorní, když závislostní image profilu nebo `pwe-debugger` v místním Dockeru není (třířádková rada
  z [Výběru image](#výběr-image));
- varuje, když profil neodpovídá webu:
  `[run-webapp] POZOR: web <web> ma conf/mariadb.conf, ale profil je static - pobezi bez databaze (image pwe-base nema databazove ovladace) …`,
  resp. `[run-webapp] POZOR: web <web> nema conf/<profil>.conf, ale profil je <profil> - databaze se spusti, web ji ale nepouzije …`.

Přímé `docker compose up` bez těchto proměnných bere tag `latest` a image `pwe-<COMPOSE_PROFILES>` —
s profilem `static` proto potřebuje `PWE_FCGI_IMAGE=pwe-base`
(`PWE_WEBAPP=mujweb.web COMPOSE_PROFILES=static PWE_FCGI_IMAGE=pwe-base docker compose up`), jinak
hledá neexistující image `pwe-static`. `PWE_WEBAPP` je povinná — bez ní compose skončí chybou
`zadej web - PWE_WEBAPP=<adresar ve webapps/>`.
Web běží na <http://127.0.0.1:7778/> (nginx → 3× fcgi ze závislostního image profilu). Repozitář je
namountovaný do `/PWE`, takže běží pracovní kopie enginu i webu — image sám engine ani web neobsahuje —
a který web běží, určuje `working_dir` a `PWE_CONF_pwe_home` služby v `docker-compose.yml`. Databáze, uploady a session mají
volume pojmenované podle webu (`pwe_mariadb_<web>`), weby si tedy data nesdílejí.

| Příkaz | Účel |
| --- | --- |
| `up -d` | start na pozadí |
| `restart fcgi` | po změně `.pm` (moduly se načítají při startu) |
| `logs -f fcgi` | log enginu (`[E]` = chyba); **sleduje** ho, dokud ho neukončíš (Ctrl+C) — totéž dělá `make logs` |
| `logs --no-color fcgi` | vypíše dosavadní log a skončí — pro kontrolu chyb: `PWE/tools/run-webapp.sh <web> <profil> logs --no-color fcgi \| grep '\[E\]'` |
| `exec fcgi bash` | shell v kontejneru enginu |
| `down`, `down -v` | zastavit; `-v` smaže i DB a uploady webu |

Po změně `conf/*.dbversion` stačí restart (migrace doběhnou při startu), po změně `web.conf`
také restart.

## `PWE/tools/run-tests.sh`, `perl-compile.sh`

Testy a kompilace enginu v kontejneru — [18 — Testy](18-testy.md). Výchozí image je
`pwe-debugger:<verze>`; `PWE_TEST_IMAGE` ho přepíše celý (pipeline tak pouští testy v `pwe-base`)
a testy projdou i v image webu — skript v kontejneru odstraní zapečené
`PWE_CONF_*` i `PWE_PROFILE` (závislostní image je zapečené nemají). `run-tests.sh` (`make test`)
drží po dobu běhu zámek pracovní kopie `PWE/t/.run-tests.lock`; druhý běh nad stejnou kopií počká
(nejvýš `PWE_TEST_LOCK_WAIT` sekund, výchozí 600), opuštěný zámek převezme sám — podrobně
[18 — Testy](18-testy.md#souběžné-běhy-zámek-pracovní-kopie). `perl-compile.sh` zámek nepoužívá.

S proměnnou `PWE_TEST_DB=mariadb|mysql|postgres` (`make test-db DB=…`) spustí `run-tests.sh` na dobu běhu
dočasnou databázi: kontejner `pwe-test-db-<pid>` z image `<ovladač>:latest` (jiný image:
`PWE_TEST_DB_IMAGE`) ve vlastní síti `pwe-test-<pid>`, data jen v paměti, pět prázdných databází
`pwe1`–`pwe5`. Testy ji dostanou v proměnné `PWE_TEST_DOCS_DB=<ovladač>:db` a ověří proti ní weby
s databází sestavené z dokumentace; kontejner i síť skript po doběhnutí odstraní (i po chybě a Ctrl+C).

## `PWE/tools/k8s.sh` — nasazení do Kubernetes

```
PWE/tools/k8s.sh image|template|deploy|status|test|logs|delete <název> [argumenty pro helm]      (make k8s-<příkaz> K8S=<název> [ARGS='...'])
```

Nasadí web chartem `nxs-universal-chart` podle `kubernetes/values-<název>.yml`. Cílový cluster určuje
**povinný `KUBE_CONTEXT`** — skript nikdy nepoužije aktuální kontext `kubectl` a každému příkazu ho
předává výslovně. Nastavení (`KUBE_CONTEXT`, `K8S_*`) bere z proměnných prostředí, jinak
z `kubernetes/local.env` (není v gitu).

Nasazuje se vždy **image vlastního webu** — knihovny, engine i web v jednom image
`<K8S_REGISTRY>/<generic.pweImage>`:

- **Hodnoty nasazení** vznikají kopií vzoru `kubernetes/values-template-<profil>.yml` (`static`, `mariadb`,
  `mysql`, `postgres`; u webu s databází i `secrets-template-<profil>.example.yml` jako
  `secrets-<název>.example.yml`). V kopii se nastaví `generic.pweWeb` (adresář webu) a `generic.pweImage`
  (název image webu). Názvy `template-*` jsou vzory, ne nasazení: jde s nimi jen `make k8s-template
  K8S=template-<profil>` (vypíše manifesty, digest se v registru nezjišťuje); ostatní příkazy skončí
  hláškou `… je vzor hodnot, ne nasazeni …` s radou, jak vzor zkopírovat.
- **Příkaz `image`** sestaví `webapps/<web>/Dockerfile` z kořene repozitáře
  pro platformu `K8S_PLATFORM` (výchozí `linux/amd64`) — závislostní image `pwe-<profil>:<PWE_IMAGE_TAG>`
  (profil `static`: `pwe-base`) + engine z pracovní kopie + web — a nahraje ho do `K8S_REGISTRY`
  (povinný) s tagem `K8S_IMAGE_TAG` (výchozí `latest`). Předává argumenty sestavení
  `PWE_IMAGE_REGISTRY`, `PWE_IMAGE_TAG` a `PWE_PROFILE`; `PWE_IMAGE_TAG` vybírá jen závislostní image,
  verzi enginu neurčuje. Místní závislostní image pro jinou platformu odmítne s radou, jak ho pro
  platformu clusteru sestavit (`docker build --platform … --target base|mariadb|mysql|postgres …
  -f PWE/docker/Dockerfile .`). `Dockerfile` ze starší šablony odmítne ještě před sestavením
  (`webapps/<web>/Dockerfile je z drivejsi sablony (…)`), stejně jako `Dockerfile` webu s databází
  nasazovaný s `pweProfile: static`.
- **Vyhrazené názvy** jako `pweImage` skript odmítne (`generic.pweImage '…' je vyhrazeny
  nazev image PWE (…)`), i s cestou: závislostní image `pwe-base`, `pwe-mariadb`, `pwe-mysql`,
  `pwe-postgres`, `pwe-debugger` (jen knihovny — nasadit je nejde) a zrušené `pwe`, `pwe-static`
  a `pwe-example-*`. Další
  kontroly values: `generic.pweImage '…' neni nazev image` (jen malá písmena, číslice a `. _ - /`)
  a `generic.pweProfile '…' neni profil PWE (static, mariadb, mysql, postgres)`.

`deploy` nasazuje podle digestu (zjistí ho v registru; když to nejde, skončí chybou
`digest image … nelze zjistit`, výjimka `K8S_ALLOW_TAG=1`). Když stav releasu nebo jeho svazků v clusteru
zjistit nejde a soubor s hesly `kubernetes/secrets-<název>.yml` chybí, `deploy` nová hesla nezaloží
a skončí chybou (`stav releasu … v clusteru nelze zjistit (…) - nova hesla nezakladam …`; výslovně
`K8S_NEW_SECRETS=1`); `delete` odmítne odinstalovat release s hesly, když soubor s hesly na stroji chybí
(obejití `K8S_DELETE_WITHOUT_SECRETS=1`). Přepínače, které by změnily cluster, přihlášení nebo
namespace (`--kube-context`, `--kubeconfig`, `--context`, `--server`, `--namespace`, …), skript odmítne
a proměnné `HELM_KUBE*`, `HELM_NAMESPACE` a `KUBERNETES_MASTER` před spuštěním zruší. Tag se vyhodnocuje jen u příkazů `image`,
`template` a `deploy`; `status`, `logs`, `test` a `delete` ho nepotřebují. Hodnoty `K8S_REGISTRY`,
`K8S_PULL_REGISTRY` a `K8S_IMAGE_TAG` z `kubernetes/local.env` platí pro všechna nasazení.
Přehled: [17 — Nasazení](17-nasazeni.md#kubernetes), postup a řešení potíží:
[`kubernetes/README.md`](../kubernetes/README.md).

## Ladění

### Log

`log.loglevel` 4 a `logout => "STDERR"` ve vývoji (compose nastavuje `PWE_CONF_log_loglevel=3`
v `docker-compose/docker-compose_common.env`); `make logs` nebo `docker compose logs fcgi`.

Každý záznam je **jeden řádek** tvaru

```
[čas] ip [pid:id requestu] [E|W|I|D|d|A] Balíček:řádek :: text
```

(`[d]` = měření času, `[A]` = [auditní záznam](#auditní-záznamy); s `log.format => "json"` je záznam
[objekt JSON](#log-ve-formátu-json).)

- **id requestu** spojuje všechny řádky jednoho requestu. Engine ho přebírá z hlavičky requestu
  `X-Request-Id` (znaky `A-Z a-z 0-9 . _ -`, nejvýš 64), jinak vygeneruje náhodné (12 hex znaků); mimo
  request je `-`. Aby šel request dohledat přes proxy i engine, nastav hlavičku na webserveru
  (nginx: `fastcgi_param HTTP_X_REQUEST_ID $request_id;`) — vzorové konfigurace compose a Kubernetes
  ji nenastavují. S `http.request_id_header => 1` engine id vrací v hlavičce odpovědi `X-Request-Id`
  (stránky, chybové stránky, přesměrování i odpovědi bez layoutu) — návštěvník nebo klient API ho může
  nahlásit a záznamy se podle něj najdou. V kódu je id k dispozici jako `$LOG->getRequestId()`.
- Znak nového řádku v textu se zapisuje jako `\n`, ostatní řídicí znaky jako `\xNN` — hodnotou
  z requestu nejde do logu podvrhnout řádek. Delší záznam než `log.max_line_length` (výchozí 16384
  znaků) se zkrátí.
- **Hodnoty parametrů se maskují**: parametr, jehož název obsahuje `pass`, `pwd`, `heslo`, `secret`,
  `token`, `csrf`, `authpw`, `api_key`, `cookie` nebo `authorization` (a názvy z `log.mask_params`), je
  v záznamech validace `***`; session id se zapisuje zkrácené. Ve vlastních záznamech použij
  `$LOG->mask($nazev, $hodnota)`.
- Hodnoty vázané na SQL dotazy se logují jen s `log.sql_values => 1` (výchozí 0 — v logu je dotaz
  se zástupnými znaky).
- E-mailový report chyby obsahuje z prostředí requestu jen bezpečné proměnné v plném znění, ostatní
  jako `[skryto, N znaku]` (výjimky `log.error_report_env_allow`).

Užitečné řádky:

| Řádek | Význam |
| --- | --- |
| `Page printed : PID:… page:… func:… result:'200, OK' script:'…' method:GET status:200 time:0.012s` | každý obsloužený request: `result` = výsledek akce, `status` = stavový kód, který odpověď skutečně nesla (akce, která sama vytiskla 404, má `result:'200, OK'` a `status:404`), `time` = doba od přijetí requestu do konce zpracování včetně uložení session |
| `[A] … audit event:order.delete uid:5 id:17` | auditní záznam z `$LOG->audit` ([Auditní záznamy](#auditní-záznamy)) |
| `[W] … Not-defined input parameter` / `Invalid rule` / `Invalid input parameter` | validační chyba vstupu (ne chyba enginu); úroveň určuje `log.validation_level` |
| `[E] … nema atribut 'error' a validace selhala (pwe.strict_validation) -> 400` | akce má validaci, ale ne metodu `error` — s `pwe.strict_validation => 1` se nezavolá ([04](04-stranky.md#atributy-stránky)) |
| `[W] … CSRF token missing or invalid page:…, func:…, method:…` | request jinou metodou než GET/HEAD/OPTIONS bez platného tokenu → 403 ([11 — CSRF](11-uzivatele-a-prava.md#csrf)) |
| `[E] … Response already started (page:… func:…): error page <kód> is not appended, the client got a truncated response` | akce spadla nebo vrátila chybový kód až po odeslání hlaviček |
| `[E] … Uncommitted write rolled back at the end of request (missing commit) dbid:… dbidpool:…` | akce zapsala do databáze a nezavolala `commit` — zápis se na konci requestu zahodil ([09](09-databaze-a-entity.md#transakce-a-pool-spojení)) |
| `[E] … redirect: target is not a local URL, redirected to the web root` | `$WEB->redirect()` dostal cizí adresu ([04 — Přesměrování](04-stranky.md#přesměrování)) |
| `REQUEST page:… func:… [ CRASHED ]` | výjimka mimo akci (hook služby či vzhledu, engine) → 500, proces běží dál |
| `[E] … Registred service object X not exist!` | stránka injektuje neexistující službu/vzhled → není načtena |
| `[E] … Unknown DAO MAP dbid:db1, table:x` | entita nad neexistující tabulkou (chybí migrace) |
| `PAGE : x [ CRASHED ]` + traceback | pád metody stránky (500); e-mail report |
| `Couldn't load any row (CREATE NEW EMPTY ROW)` | `[I]` při „načti nebo založ“ — normální |
| `/* DB:db1 Soubor line N */ SELECT …` | SQL s místem volání (loglevel ≥ 3) |
| `[I] … FastCGI socket :7779: adresa TCP` (nebo `… unix socket s pravy 0770`) | engine dostartoval a poslouchá ([17 — FastCGI socket](17-nasazeni.md#fastcgi-socket)) |
| `[I] … Dbversion update to id N`, `Dbversion: migraci databaze dbid:db1 provadi jiny proces, cekam na zamek spojeni (…)` | migrace schématu při startu; čekání na jiný proces je v pořádku ([17 — Migrace schématu při startu](17-nasazeni.md#migrace-schématu-při-startu)) |
| `[I] … PWE server ukoncen signalem TERM` | pořádané ukončení (`make down`, `make restart`); proces končí kódem 0 ([17 — Ukončení procesu](17-nasazeni.md#ukončení-procesu-sigterm)) |

### Auditní záznamy

Změnu, kterou je potřeba umět dohledat (přihlášení, změna práv, smazání záznamu, export dat), zapiš
do logu jako auditní záznam:

```perl
$LOG->audit('order.delete', id => $id, reason => $duvod);
```

```
[čas] 203.0.113.7 [41:3f9a1c0b7e21] [A] Pages::objednavky::objednavky:57 :: audit event:order.delete uid:5 id:17 reason:"na zadost zakaznika"
```

- Píše se **při každé úrovni logu kromě 0** a filtry podle balíčků (`filter_list`, `exclude_list`) se na
  něj nevztahují; `log.audit => 0` záznamy vypíná.
- Kdo: `uid` přihlášeného uživatele doplní log sám (bere ho z `$USER->setUid`), odkud: IP a id requestu
  jsou v každém řádku. Vlastní `uid` v polích má přednost.
- Název události a názvy polí smějí obsahovat jen `A-Z a-z 0-9 . _ : -` (jiný znak se nahradí
  podtržítkem, událost má nejvýš 64 znaků). Hodnoty jsou na jednom řádku, nejvýš 120 znaků, pole hodnot
  se spojí čárkou; hodnota pole s citlivým názvem (`password`, `token`, …, `log.mask_params`) je `***`.
- Je to řádek logu: dohledatelnost stojí na tom, kam log teče a jak dlouho se uchovává. Kde je potřeba
  záznam, který nejde ztratit ani přepsat (účetnictví, zákonná evidence), ukládej ho do databáze.

### Log ve formátu JSON

`log.format => "json"` (nebo `PWE_CONF_log_format=json`, je-li klíč v `conf/web.conf`) zapisuje každý
záznam jako objekt JSON na jednom řádku — pro sběrače logů (Loki, Elasticsearch, CloudWatch), které
pak záznamy filtrují podle polí místo regulárních výrazů:

```json
{"ts":"2026-12-27T10:15:02.118+01:00","level":"info","pid":41,"rid":"3f9a1c0b7e21","ip":"203.0.113.7","uid":"5","src":"main:1176","msg":"request","duration_ms":12,"func":"detail","method":"GET","page":"ukoly","result":"200, OK","script":"/pwe.fcgi","status":200}
{"ts":"2026-12-27T10:15:07.530+01:00","level":"audit","pid":41,"rid":"8c2e5a90d1f4","ip":"203.0.113.7","uid":"5","src":"Pages::objednavky::objednavky:57","msg":"audit","event":"order.delete","fields":{"id":"17","reason":"na zadost zakaznika","uid":"5"}}
```

| Pole | Obsah |
| --- | --- |
| `ts` | čas s milisekundami a posunem pásma (ISO 8601) |
| `level` | `error`, `warning`, `info`, `debug`, `delay`, `audit` |
| `pid`, `rid`, `ip` | proces, id requestu (`-` mimo request), adresa klienta |
| `uid` | id přihlášeného uživatele; nepřihlášený request pole nemá |
| `src` | balíček a řádek volajícího |
| `msg` | text záznamu (maskování tajných hodnot a `log.max_line_length` platí stejně jako u textu) |
| `status`, `duration_ms`, `method`, `page`, `func`, `result`, `script` | jen záznam requestu (`msg` = `request`); `status` a `duration_ms` jsou čísla |
| `event`, `fields` | jen auditní záznam; `fields` je objekt řetězců |
| `duration_ms` | také u měření času `$LOG->delay` (`level` = `delay`) |

Text záznamu je platné UTF-8 (neplatné bajty se nahradí znakem U+FFFD), řídicí znaky jsou zapsané jako
`\uXXXX`. Co engine vypíše **mimo** `Libs::Log` — hlášky Perlu na STDERR před načtením konfigurace nebo
vstupní skript image (`[entrypoint] …`) — zůstává prostý text; sběrač musí řádek, který není JSON,
přijmout jako text.

### DataDump

Ve vývojovém režimu (`pwe.development = 1`; výchozí 0, zapni ho lokálně řádkem
`PWE_CONF_pwe_development=1` v `conf/local.env`) má vygenerovaný layout v menu odkaz **DataDump**
— modal s výpisem všech proměnných šablony (`templates/DumpData.tmpl`). Šablona data vypíše jen ve
vývojovém režimu, i když ji layout vloží vždy. AJAX odpovědi `pwe.js`
zapisuje do téhož elementu `#DATA_DUMPER`.

### Měření času

`log.log_delay => 1`, `log_delay_minimum => 0.01`: engine loguje `[d]` řádky s dobou trvání
šablon, SQL dotazů a dalších úseků; vlastní měření `$LOG->delay("klic")` … `$LOG->delay("klic", "popis")`.

### Debugger ve VS Code

Rozšíření „Perl – Language Server and Debugger for Perl“ (Gerald Richter, `richterger.perl`) spouští
jazykový server i debugger **v kontejneru** `pwe-debugger-1` (služba `debugger` v compose, čeká na
`sleep infinity`). Kontejner běží z image **`pwe-debugger`** — jediného, který obsahuje
`Perl::LanguageServer` (z balíčku Ubuntu `libperl-languageserver-perl`, verze 2.6.2 — odpovídá
rozšíření 2.6.2; sestavení image hlídá, že neklesne níž), `perlcritic`, `perltidy`,
`perldoc`, `cpanm`, klienty databází (`mariadb`, `psql`), síťové nástroje a `cgi-fcgi`; image
`pwe-<profil>` a `pwe-base`, ve kterých běží procesy `fcgi`, ladicí nástroje nemají. Hostitelský Perl nemá
závislosti enginu ani modul `Perl::LanguageServer` — bez tohoto nastavení rozšíření končí chybou
`Can't locate Perl/LanguageServer.pm in @INC`.

```jsonc
// .vscode/settings.json  (složka .vscode není v gitu)
{
  "perl.containerCmd": "docker", "perl.containerMode": "exec", "perl.containerName": "pwe-debugger-1",
  // [cesta v kontejneru, lokální kořen repozitáře] – absolutní cesta navazuje na file:// (celkem tři lomítka)
  "perl.pathMap": [["file:///PWE", "file:///Users/ja/prace/PWE"]],
  "perl.perlInc": ["/usr/share/perl5", "/PWE/PWE"],                            // cesty v kontejneru
  "perl.fileFilter": [".pm", ".pl", ".cgi", ".fcgi", ".t"],                    // s tečkou, jinak „pl“ zabere i *.tmpl
  "perl.ignoreDirs": [".vscode", ".git", "webapps-example", "assets", "ramdisk", "sessions", "uploadfile", "log"]
}
// .vscode/launch.json — konfigurace
{
  "type": "perl", "request": "launch", "name": "PWE: ladit web ze spuštěného stacku (/debug.cgi)",
  "program": "${workspaceFolder}/PWE/debug.cgi",
  "stopOnEntry": false, "reloadModules": false,
  "env": { "FCGI_SOCKET_PATH": ":7779" },
  "pathMap": [["file:///PWE", "file:///Users/ja/prace/PWE"]]
}
```

Postup: `make run WEB=<web> PROFILE=<profil> ARGS=-d`, ve VS Code `F5`, v prohlížeči
<http://127.0.0.1:7778/debug.cgi?page=…&func=…>. Nginx směruje `/debug.cgi` do debugger kontejneru
(`upstream pwe_balancer_debug`, port 7779), ostatní URL dál obsluhují běžné procesy `fcgi`. Adresy
kontejnerů nginx sleduje průběžně (`resolve`), takže po jejich znovuvytvoření — třeba `make run` po
`make images` — míří `/debug.cgi` dál do debuggeru a `webproxy` není potřeba restartovat
([17 — Nasazení](17-nasazeni.md#nginx-docker-composedocker-compose_nginxconf)).

- **Laděný skript je `PWE/debug.cgi`, ne `pwe.fcgi`.** Engine bere request jako stránku jen tehdy, když se
  `SCRIPT_FILENAME` shoduje s názvem spuštěného skriptu; `pwe.fcgi` by na `/debug.cgi` hledal statický
  soubor a vrátil chybu. `debug.cgi` načte `pwe.fcgi` přes `require`, takže běží stejný kód, breakpointy
  nastavené v `PWE/pwe.fcgi` zabírají a odkazy na stránkách (`script_name`) vedou zpět na `debug.cgi` —
  celé procházení webu zůstává v laděném procesu.
- **Breakpointy lze přidávat a odebírat i za běhu** a funguje i Pause. Rozšíření při tom posílá laděnému
  procesu signál INT; `debug.cgi` proto pod debuggerem čekání na další request po přerušení zopakuje
  (engine do verze 2.2.0 by v tu chvíli skončil a `/debug.cgi` by vracelo chybu spojení; od 2.2.1
  čekání přerušené jiným signálem než `TERM` a `USR1` opakuje i sám `pwe.fcgi`).
- **`reloadModules` nech na `false`.** Moduly PWE drží závislosti v souborových proměnných (`$WEB`, `$USER`, …),
  které plní jen `new()` a injektory; kdyby debugger změněný modul sám znovu načetl, zůstaly by prázdné
  a stránka by skončila chybou 500. Změna `.pm` se projeví po restartu ladění (`Ctrl+Shift+F5`) —
  `make restart` k tomu není potřeba, `F5` spouští nový proces.
- **Ladí se web, se kterým stack běží.** Pracovní adresář, `PWE_CONF_pwe_home` i proměnné z
  `webapps/<web>/conf/local.env` má kontejner z `make run WEB=…`, proto konfigurace neobsahuje název webu
  ani `cwd` (hodnota `cwd` se na rozdíl od `program` přes `pathMap` nepřekládá — musela by to být cesta
  v kontejneru).
- `pathMap` mapuje kořen repozitáře v kontejneru (`/PWE`) na lokální kořen repozitáře, ne na adresář
  enginu: `/PWE/PWE/debug.cgi` odpovídá `<repozitář>/PWE/debug.cgi`.
- Bez běžícího stacku rozšíření ohlásí, že kontejner neexistuje; po `make run` stačí příkaz
  „Developer: Reload Window“. Kdo chce jen kontrolu syntaxe bez stacku, nastaví místo toho
  `"perl.containerMode": "run"` a `"perl.containerArgs": ["run", "--rm", "-i", "-v", "<repozitář>:/PWE", "ghcr.io/kukam/pwe-debugger:latest"]`
  (nebo tag verze, jejíž image máš místně; ladění přes `F5` pak nefunguje).
- Ladění ukončuj tlačítkem Stop, až potom zavírej nebo znovu načítej okno. Když jazykový server skončí
  dřív, laděný proces v kontejneru zůstane a další `F5` selže na obsazeném portu
  (`Address already in use`); uklidí ho `docker exec pwe-debugger-1 pkill -f debug.cgi`.
- Při `stopOnEntry: true` se běh zastaví hned na začátku `debug.cgi`.

Bloky `KOMODO` v modulech slouží IDE k napovídání typů globálních proměnných.

### Konvence kódu

- Komentáře a POD v `.pm` česky bez diakritiky (ASCII); `=head1 NAME` na začátku modulu,
  `=head2 B<[Public] nazev($arg)>` / `[Private]` nad každou metodou. Kontrola `podchecker`.
- Image `pwe-debugger` má `perlcritic`, `perltidy` a `perldoc`; ve spuštěném stacku
  `docker exec pwe-debugger-1 perlcritic --severity 5 Pages` (pracovní adresář je adresář webu),
  bez stacku `docker run --rm -v "$PWD":/PWE -w /PWE ghcr.io/kukam/pwe-debugger:latest perlcritic --severity 5 webapps/<web>/Pages`
  (nebo tag verze, jejíž image máš místně).
- Texty pro uživatele jen v `rb*.tmpl` (UTF-8 s diakritikou), nikdy v kódu.
- Žádné `use Libs::…` v modulech webu mimo blok `KOMODO`.
- Bootstrap 5 markup; žádný skript ani styl napsaný přímo ve stránce (atributy `data-pwe-*`, kód
  v `static/js/` spouštěný `$(function(){…})`).
