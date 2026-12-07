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
make new WEB=<web> ARGS='--db mariadb|mysql|postgres --title "..." --lang CZE,EN --examples --dir <cesta> --force'
make module TYPE=page|service|site|entity WEB=<web> NAME=<Nazev> ARGS='...'
make check WEB=<web> [ARGS='--request "page=X&func=Y" --static --verbose']
make cgi WEB=<web> Q='page=X&func=Y' [ARGS='--post DATA --cookie C --script /assets/... --loglevel 4']
make smtp-test WEB=<web> [ARGS='--to vas@email.cz --dry-run --debug']
make run WEB=<web> [PROFILE=static|mariadb|mysql|postgres] [ARGS='-d']
make restart|logs|down WEB=<web> [PROFILE=...] [ARGS='-v']
make test [ARGS='-v t/06-pages.t']
make compile
make images [ARGS='base debugger']
make images-check [ARGS='pwe-base pwe-example-static']
make k8s-image|k8s-template|k8s-deploy|k8s-status|k8s-test|k8s-logs|k8s-delete K8S=<název> [ARGS='...']
```

Proměnné: `WEB` (název adresáře ve `webapps/`, výchozí `example-db.web`), `PROFILE` (databáze; bez
něj se odvodí z `conf/`), `TYPE` (výchozí `page`), `NAME`, `Q` (query string, výchozí
`page=default&func=default`), `ARGS` (další argumenty skriptu), `K8S` (název nasazení do Kubernetes).
**`make new` a `make module` vyžadují `WEB` zadaný výslovně** — na příkazové řádce nebo jako proměnnou
prostředí; jinak skončí ještě před spuštěním nástroje chybou `Zadej web vyslovne: make new
WEB=<nazev>.web (vychozi example-db.web je vzorovy web jen ke cteni)` (zapisují do webu a výchozí
`example-db.web` je vzorový web jen ke čtení). Znak dolaru se v `ARGS` a `Q` píše zdvojeně, jinak ho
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
| `pwe_image_version` | `image_version()` | verze enginu = obsah `PWE/VERSION` bez bílých znaků (např. `2.2.1`); musí mít tvar `X.Y.Z`, jinak hláška na stderr, nic na stdout, kód 2 (Perl: `die` se stejnou hláškou). Git ani větev se nepoužívají |
| `pwe_image_tag` | `image_tag()` | tag (`PWE_IMAGE_TAG` beze změny, jinak `pwe_image_version`). Neplatný `PWE_IMAGE_TAG`: hláška na stderr, nic na stdout, kód 2 (Perl: `die` se stejnou hláškou) |
| `pwe_image_tag_valid <tag>` | `image_tag_valid($tag)` | nic; návratový kód 0 = platný tag image (`^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$`) |
| `pwe_image_git_repo` | — | nic; kód 0 = je k dispozici git a kořen repozitáře je kořenem pracovní kopie (slouží jen `build-images.sh` pro popisek `revision` a kontrolu necommitnutých změn; tag na gitu nezávisí) |
| `pwe_image <název>` | — | celý název, např. `pwe_image pwe-mariadb` → `ghcr.io/kukam/pwe-mariadb:<verze>` |
| `pwe_image_names [deps\|examples\|all]` | `image_names($skupina)` | názvy image PWE bez registru a tagu, jeden na řádek: `deps` = pět závislostních, `examples` = čtyři image vzorových webů, `all` (výchozí) = všech devět v pořadí, v jakém se staví a kontrolují. Cíl sestavení = název bez předpony `pwe-` |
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

Nástroje vypisují, který image použily (`[run-tests] image ghcr.io/kukam/pwe-debugger:2.2.1`,
`[run-webapp] web=… profil=… registr=… tag=… image=…`), a když v místním Dockeru není, poradí:

```text
[run-tests] image ghcr.io/kukam/pwe-debugger:2.3.0 neni v lokalnim Dockeru, docker ho zkusi stahnout z registru.
[run-tests]   sestaveni: make images ARGS=debugger (PWE/tools/build-images.sh debugger)
[run-tests]   mistne dostupne tagy ghcr.io/kukam/pwe-debugger: 2.2.1 latest (pouziti: PWE_IMAGE_TAG=<tag>)
```

(bez místních tagů `v lokalnim Dockeru neni zadny image <repozitář>`; u `PWE_TEST_IMAGE` rada
`PWE_TEST_IMAGE=<repozitář>:<tag>`; u image mimo PWE jen `sestaveni: make images`). U zrušeného image
druhý řádek místo rady k sestavení říká, co ho nahrazuje: `image pwe-static byl zrusen: web bez databaze
bezi nad pwe-base, vzorovy web bez databaze je image pwe-example-static`, resp. `image pwe byl zrusen:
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

Sestaví image PWE přes `docker buildx bake -f docker-bake.hcl`: závislostní image z `PWE/docker/Dockerfile`
(cíle `base`, `mariadb`, `mysql`, `postgres`, `debugger`) a image vzorových webů z `Dockerfile` vzorového
webu (cíle `example-static`, `example-mariadb`, `example-mysql`, `example-postgres`). Cíl `<cíl>` dává
image `pwe-<cíl>` a lze ho psát i celým názvem (`pwe-base`, `pwe-example-static`); bez cíle všech devět.
Registr bere z `PWE_IMAGE_REGISTRY`, verzi z `PWE/VERSION`; každý image dostane tagy `<verze>`
a `latest`. `PWE_IMAGE_TAG` se při sestavení nepoužívá. Zrušené cíle `pwe` a `static` skript odmítne
(kód 2) a řekne, co je nahrazuje.

```bash
make images                                   # všech 9 image → ghcr.io/kukam/<image>:<verze> a :latest
make images ARGS='base debugger'              # jen základ a ladicí image
make images ARGS='mariadb example-mariadb'    # image vzorového webu i se základem, ze kterého vychází
PWE/tools/build-images.sh --print             # vypíše cíle a tagy, nic nestaví
PWE/tools/build-images.sh --no-cache base     # základ znovu bez mezipaměti (nové verze balíčků)
PWE/tools/build-images.sh --platform linux/amd64 base example-static  # zkušební sestavení pro jinou platformu (nenačte se)
PWE/tools/build-images.sh --push              # publikace ručně, linux/amd64 i linux/arm64 (jinak ji dělá pipeline)
make images ARGS=--help                       # nápověda: cíle, volby, proměnné
```

Bez voleb se image sestaví pro platformu stroje a načtou do místního Dockeru — to stačí pro
`make run` i ostatní nástroje; skript na konci vypíše místní image s tagy `<verze>` a `latest`. Každé
sestavení oba tagy přepíše; po zvýšení `PWE/VERSION` je potřeba `make images` znovu. S `--platform`
bez `--push` jde jen o ověření, že sestavení projde (výsledek se nenačte, aby nenahradil image pro
platformu stroje; vynutit lze `--load`). `--push` vyžaduje `docker login`, nejde kombinovat
s `--load` a bez `--platform` publikuje `linux/amd64,linux/arm64`. Image vzorových webů dostanou
popisek s časem sestavení a — jen z čisté pracovní kopie — s commitem. Obsahují engine a vzorový web
z pracovní kopie; po změně v `PWE/`, ve vzorovém webu nebo ve vstupním skriptu je proto sestav znovu
(jinak `make images-check` ohlásí rozdíl obsahu). Vzorový cíl si svůj základ sestaví sám, do místního
Dockeru se ale základ uloží jen tehdy, když je také mezi cíli — skript na to upozorní
(`[build-images] cil example-static: zaklad pwe-base se sestavi z pracovni kopie, ale neulozi se …`).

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
PWE/tools/smoke-images.sh [--platform P] [--pull never|always] [--tree|--no-tree] [image...]      (make images-check [ARGS='...'])
```

Ověří, že každý image obsahuje to, co má (moduly a programy základu, ovladače profilu, ladicí nástroje
v `pwe-debugger`; v image vzorových webů engine a vzorový web), a nic, co mít nemá (kód enginu a web
v závislostních image, DB ovladače v `pwe-base`, ovladače jiného profilu). U image vzorových webů
navíc ověří, že vycházejí ze závislostního image téhož tagu, a spustí je jejich výchozím příkazem:
`pwe-example-static` musí vrátit stránku vzorového webu, databázové profily musí dojít až k pokusu
o připojení k databázi. Bez jmen kontroluje všech devět image (vždy ve stejném pořadí, závislostní před
vzorovými); jména lze psát i zkráceně (`base`, `mariadb`, `example-static`), zrušené `pwe`, `static`
a `pwe-static` skript odmítne (kód 2). Registr a tag bere z `PWE_IMAGE_REGISTRY` a `PWE_IMAGE_TAG` (výchozí verze z `PWE/VERSION`).
Tentýž skript pouští pipeline před publikací pro obě platformy.

```bash
make images && make images-check                          # po sestavení: všech 9 image z místního Dockeru
make images-check ARGS='base example-static'              # jen vybrané
PWE/tools/smoke-images.sh --platform linux/arm64          # image jiné platformy (v emulaci QEMU)
PWE_IMAGE_TAG=latest PWE/tools/smoke-images.sh --pull always   # publikovaný image (nahradí místní pod stejným tagem)
```

Výchozí `--pull never` nikdy nic nestahuje — chybějící image je `FAIL`. Srovnání image s pracovní
kopií (`PWE/VERSION`, soubory enginu a vzorového webu — **seznam i obsah** —, vstupní skript) se dělá
jen u místního image s tagem
rovným verzi v `PWE/VERSION`; u jiného tagu (`latest`, jiná verze) a u `--pull always` se vypíše
`SKIP <image>: srovnani s pracovni kopii …` a ověří se jen vnitřní soulad image. `--tree` srovnání
vynutí (`make images-check ARGS=--tree`), `--no-tree` vypne. Výstup: řádky `OK   <image>: <popis>` /
`FAIL <image>: <popis>` s odsazeným důvodem / `SKIP <image>: <popis>`, na konci
`[smoke-images] OK: N kontrol (preskoceno: M)`; kód 0 = vše prošlo, 1 = něco selhalo, 2 = špatné
použití (`SKIP` kód nemění). Kontroly souborů selžou, když je místní image starší než poslední změna
v `PWE/` (i v `PWE/README.md` a `PWE/CHANGELOG.md`), ve vzorovém webu nebo ve vstupním skriptu
(`… v image maji jiny obsah nez v pracovni kopii`), a kontrola `vychazi z image <základ> tehoz tagu`,
když byl vzorový image sestaven bez svého základu mezi cíli (náprava: `make images`). Seznam kontrol:
[17 — Nasazení](17-nasazeni.md#kouřové-kontroly-image).

## `PWE/tools/new-webapp.pl` — kostra webu

```
PWE/tools/new-webapp.pl <nazev> [--db none|mariadb|mysql|postgres] [--title "Nazev"] [--lang CZE,EN] [--examples] [--dir <cesta>] [--force]
```

Vytvoří `webapps/<nazev>/` (viz [03 — Struktura webu](03-struktura-webu.md)): `Pages/default`
(úvodní stránka + `setlanguage`), `Sites/Default` (layouty s Bootstrapem 5.3.8, menu, messenger,
`<html lang="[% lang_code | html %]">` a `templates/meta.html` s metadaty a tokenem `csrf-token`),
`Services/UserAccount` (účet a skupiny nad `Session`), `conf/web.conf` s `require_core` a
`core_*`, DB konfigurace a migrace (jediný krok: tabulka `session`) při `--db` (a symlink `conf/database.conf`
na zvolený profil), `static/css/site.css`, `Dockerfile`, `.htaccess`, `.gitignore`, `robots.txt`, `vars`,
`README.md`, dočasné adresáře.

**Výchozí hodnoty jsou bezpečné pro provoz**; co potřebuje vývoj, se zapíná výslovně:

| Co | Výchozí | Jak změnit |
| --- | --- | --- |
| vývojový režim (`pwe.development`: výpis dat šablon, skupina `admin` pro každého návštěvníka) | `0`; `Dockerfile` zapéká `PWE_CONF_pwe_development=0` | pro vývoj `PWE_CONF_pwe_development=1` v `conf/local.env` |
| stránky enginu (`pwe.core_pages`) | `css`, `errorPage`, `systemPage` | `--examples` přidá ukázky `ajaxExamples`, `formExamples`, `responsive` a do webu zkopíruje [stránky dokumentace](#stránky-dokumentace---examples) (jen pro vývoj) |
| nahrávání souborů | vypnuté (`cgi_disableupload => 1`), tělo requestu nejvýš 1 MB | `conf/web.conf`; s `--examples` zapnuté s limitem 10 MB |
| servírování `uploadfile/` enginem a výpis adresáře | vypnuté (`assets_dir` bez `uploadfile/`, `assets_browse_dir => ""`) | `conf/web.conf`; s `--examples` zapnuté |
| `.htaccess` (Apache) | veřejné jen `assets/`, `static/`, `uploadfile/`, `favicon.ico`, `robots.txt` | — |
| ochrana proti CSRF | zapnutá (`http.csrf_check => 1`) | formuláře POST potřebují `[% INCLUDE templates/csrf.html %]`; výjimka pro akci: `$self->{'csrf'}->{<akce>} = 0` |
| metody HTTP | `http.allowed_methods => ["GET","HEAD","POST","OPTIONS"]`, ostatní 405 | `conf/web.conf` (web s REST API přidá `PUT`, `PATCH`, `DELETE`) |
| cookie session | `HttpOnly`, `SameSite=Lax`, `Secure` podle requestu (`cookie_secure => "auto"`), bez `Domain` | `http.cookie_*` |
| bezpečnostní hlavičky | `X-Content-Type-Options`, `X-Frame-Options: SAMEORIGIN`, `Referrer-Policy` (`http.security_headers`) | `conf/web.conf` (hash nejde přepsat proměnnou prostředí) |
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
do šablony a `Dockerfile` vzorových webů vygenerovat znovu. Vlastní `entrypoint.sh` web nemá —
image webu ho dědí ze základního image ([17 — Nasazení](17-nasazeni.md#image-vlastního-webu)).
`Dockerfile` existujícího webu obnovíš tak, že web stejného názvu a profilu vygeneruješ jinam
(`PWE/tools/new-webapp.pl <nazev> [--db <profil>] --dir <dočasný adresář>`) a převezmeš z výsledku jen
`Dockerfile`.
Potřebuje jen základní Perl (běží i na hostiteli). Přes `make new` je `WEB` povinný (viz výše).

### Stránky dokumentace (`--examples`)

Volba `--examples` kromě ukázek enginu (`ajaxExamples`, `formExamples`, `responsive`) zkopíruje do
webu **stránky dokumentace pro vývojáře**: položka menu **Dokumentace** (`?page=docs&func=default`)
vede na rozcestník stránek, z nichž každá vysvětluje jedno téma a ukazuje **zdrojový kód vedle živého
výsledku**. Stránky jsou vlastní moduly webu (ne `pwe.core_pages`) a fungují v provozním režimu i pro
nepřihlášeného návštěvníka.

| Kde | Moduly |
| --- | --- |
| každý web | `Pages/docs` (rozcestník) a témata `docPage` (stránka, akce, návratové kódy), `docValidation` (validace vstupu), `docTemplates` (šablony, texty, escapování), `docForms` (POST, atribut `method`, token proti CSRF, přesměrování po zápisu), `docAjax`, `docMessages` (messenger), `docSite` (vzhled, `setMeta`), `docServices` (injektor, vlastní služba); služba `Services/DocSource` |
| jen web s databází | `Pages/docDao` (`$DBI->select`, `getDAO`), `docEntity` (zápis přes `$ENTITIES`), `docDBTable` (`Services::DBTable`), `docSession` (`Services::Session`); služba `Services/DocNotes`, entita `Entities/DocNote` a kroky migrace s tabulkami `doc_peaks` (14 řádků ukázkových dat, jen ke čtení) a `doc_notes` (poznámky návštěvníků stránky `docEntity`: každý vidí a mění jen své, nejvýš 5 na návštěvníka a 500 celkem, starší než den se mažou) |

Kroky migrace stránek dokumentace jsou v `conf/<profil>.dbversion` nového webu hned za krokem enginu
(1 = tabulka `session`): MariaDB a MySQL **2–4**, PostgreSQL **2–5** — vlastní kroky webu pak začínají
číslem 5, resp. 6 (bez `--examples` číslem 2). Vzorový web `example-db.web` má z historie čísla jiná
(stránky dokumentace 6–8, resp. 18–21) a jako poslední krok maže tabulku `dbtable`, kterou služba
`DBTable` od verze 3.0.0 nepoužívá (MariaDB a MySQL krok 9, PostgreSQL 22).

**Kód na stránce není opsaný do šablony.** Služba `Services::DocSource` ho čte ze skutečných souborů
webu, takže stránka ukazuje kód, který na ní právě běží:

- úsek kódu ohraničují řádky se značkami `# doc:begin nazev` a `# doc:end nazev` (v šabloně
  `[% # doc:begin nazev %]` a `[% # doc:end nazev %]`); úseky se smějí překrývat i vnořovat a celý
  soubor je navíc dostupný pod názvem souboru bez přípony;
- `$DOC->getDoc(@soubory)` vrací data pro šablonu (`topics` pro menu, `source` = úseky kódu z
  `getSource(@soubory)` ve tvaru `{ nazev => { file, code } }`); `getTopics()` a `hasPage($page)`
  zjistí, které stránky web má, `is_topic` je validátor pro `rules`;
- služba čte jen soubory modulů webu `Pages|Services|Sites|Entities/<Modul>/<soubor>.pm|html|tmpl`
  (žádné `..`, konfigurace ani absolutní cesty) a cesty jsou pevné řetězce v kódu stránky, nikdy
  hodnota z requestu;
- šablona `Services/DocSource/source.html` tiskne úsek přes `| html`, `Services/DocSource/example.html`
  je `WRAPPER` jedné ukázky — vlevo kód, vpravo výsledek (obsah bloku):

```html
[% WRAPPER Services/DocSource/example.html title=rb.ex_title code=[doc.source.action, doc.source.template] %]
  …živý výsledek…
[% END %]
```

**Do vlastního webu stránky nepatří.** Před provozem smaž `Pages/docs`, `Pages/doc*`,
`Services/DocSource` (u webu s databází i `Services/DocNotes` a `Entities/DocNote`), položku menu
v `Sites/Default/layout_body.html` a text `rb.menu_docs` v `Sites/Default/rb*.tmpl`; generátor to po
vytvoření webu vypíše a popisuje to i `README.md` webu. Tabulky `doc_peaks` a `doc_notes` pak nikdo
nepoužívá.

**Údržba.** Zdroj stránek jsou obyčejné soubory v `PWE/tools/templates/examples/common` (každý web)
a `PWE/tools/templates/examples/db` (jen web s databází). Generátor je kopíruje beze změny (funkce
`put_examples`); jen texty rozdělí podle `--lang` — první jazyk dostane `rb.tmpl`, další
`rb_<LANG>.tmpl`, čeština ze zdrojového `rb.tmpl`, každý jiný jazyk z `rb_EN.tmpl`. Stejné soubory mají
vzorové weby `webapps/example.web` a `webapps/example-db.web`: **po změně zdroje je přenes do obou
vzorových webů** (a obráceně). Shodu zdroj = výstup generátoru = vzorové weby, konvence stránek i jejich
běh hlídá `PWE/t/33-example-docs.t` ([18 — Testy](18-testy.md)).

## `PWE/tools/new-module.pl` — kostra modulu

```
PWE/tools/new-module.pl page    <web> <Nazev> [--site Default] [--services A,B]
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
| provoz | jen **varování** na nastavení, která do provozu nepatří: `WARN pwe.development je zapnuty v conf/web.conf …` (vývojový režim), `WARN vyvojovy rezim v image: Dockerfile nenastavuje ENV PWE_CONF_pwe_development=0 …` (Dockerfile ze starší šablony), `WARN pwe.core_pages povoluje ukazkovou stranku enginu formExamples - ukazka formulare s nahravanim souboru (nahravat smi prihlaseny uzivatel, ve vyvojovem rezimu kdokoli) …`, `WARN pwe.cgi_maxfilesize = N MB …` (nad 20 MB), `WARN http.csrf_check je vypnuty …` nebo `… v conf/web.conf chybi (vychozi hodnota enginu je 0) …` (web není chráněný proti CSRF), `WARN http.cookie_httponly je vypnuty …`. Web v pořádku má řádky `OK   pwe.development vypnuty (provozni rezim)` a `OK   http.csrf_check zapnuty (…)` |
| šablony | `WARN` na každý formulář s `method="post"` bez tokenu proti CSRF (`<soubor>:<řádek>`; token = `[% INCLUDE templates/csrf.html %]` nebo pole `csrf_token`) — se zapnutým `http.csrf_check` engine jeho odeslání odmítne (403). Hlavička vzhledu (soubor se značkou `<head>`) bez `templates/meta.html` je jen informační řádek, ne chyba |
| moduly | `<Dir>/<X>/<X>.pm`, správný `package`, blok `KOMODO`, registrace `func`, injektory `Site_*`/`Service_*` ukazují na existující moduly (web nebo `core_*`), žádné `use Libs::…` |
| rb soubory | `rb.tmpl` + `rb_<LANG>.tmpl` pro každý jazyk, koncový prázdný řádek |
| `Dockerfile` | odpovídá šabloně generátoru: `FROM` závislostního image (`pwe-base` u webu bez databáze, `pwe-<profil>` u webu s databází) a `COPY` každé položky enginu z `PWE/` (kromě `t`, `docker` a `tools`). Jinak jen **varování** — `WARN Dockerfile je ze stare sablony (<znaky>): … Vygeneruj novy: PWE/tools/new-webapp.pl <web> [--db <profil>] --dir <docasny adresar> a prevezmi z nej Dockerfile (vlastni upravy prenes rucne)`; znaky jsou např. `2x FROM - image pwe jako zdroj enginu`, `ARG PWE_ENGINE_TAG`, `COPY --from=engine`, `zaklad pwe-static - image byl zrusen`, `engine se nekopiruje z kontextu sestaveni (zadne COPY PWE/...)`, `chybi COPY polozek enginu: PWE/…`, `vychozi PWE_IMAGE_TAG=master`, `vlastni ENTRYPOINT / entrypoint.sh`. Dále `WARN Dockerfile je pro web bez databaze (PWE_PROFILE=static, zaklad pwe-base nema ovladace databaze), ale web ma conf/…` (web dostal databázi až po založení) a `WARN Dockerfile: radek FROM vysledneho image (…) se lisi od sablony generatoru (…)` (i u záměrně přepsaného `FROM` — registr a tag patří do `--build-arg`). V pořádku: `OK Dockerfile: FROM a kopie enginu podle sablony generatoru` |
| `perl -c` | všechny vlastní moduly (přeskočí `--static`) |
| smoke | výchozí stránka 200 + HTML, neznámá stránka 404, každá vlastní stránka s akcí `default` nesmí vrátit 500 (přeskočí `--static`; u webu s DB se přeskakuje — použij běžící stack) |

Výpis `OK`/`WARN`/`FAIL`, návratový kód 1 při jakémkoli `FAIL`. `--request` přidá vlastní smoke
request.

## `PWE/tools/pwe-cgi.sh` — jeden request bez serveru

```
PWE/tools/pwe-cgi.sh <web> ['page=X&func=Y'] [--post DATA] [--cookie C] [--script S] [--loglevel N]
```

Spustí engine v **CGI režimu** (bez FastCGI socketu obslouží jeden request z prostředí a skončí)
v kontejneru; vypíše HTTP hlavičky a tělo, log enginu jde na STDERR. Když běží compose stack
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
PWE/tools/pwe-cgi.sh example-db.web 'page=default&func=default' --loglevel 4
PWE/tools/pwe-cgi.sh mujweb.web --post 'page=kontakt&func=form&email=a@b.cz'                   # POST: page/func v těle
PWE/tools/pwe-cgi.sh example.web --script /assets/javascript/pwe.js                          # statický soubor
PWE/tools/pwe-cgi.sh example-db.web 'page=default' --cookie 'PWE-EXAMPLE-DB-WEB=C0...'         # s existující session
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
Odesílatel: `--from`, jinak `web.email_from`, `web.company_email`, `web.email_admin`;
příjemce `--to`, jinak `web.email_admin`. Návratový kód 1 při chybě (spojení, TLS, AUTH, odmítnutí).
Mimo kontejner se spustí v image nástrojů (`pwe-debugger`), takže SMTP server musí být dosažitelný z Dockeru; vývojový
`mailpit` z compose sítě odtud dostupný není — pro něj použijte variantu `docker compose exec`.

## `PWE/tools/run-webapp.sh` — spuštění přes docker compose

```
PWE/tools/run-webapp.sh <web> [static|mariadb|mysql|postgres] [compose příkaz a argumenty]
```

Nastaví `PWE_WEBAPP`, `COMPOSE_PROFILES`, `PWE_IMAGE_REGISTRY`, `PWE_IMAGE_TAG` (výchozí tag = verze
z `PWE/VERSION`, viz [Výběr image](#výběr-image)) a `PWE_FCGI_IMAGE` (závislostní image služby `fcgi`:
`pwe-<profil>`, u profilu `static` `pwe-base`) a spustí `docker compose` (výchozí
`up --remove-orphans`). Co spouští, vypíše na standardní chybový výstup:

```text
[run-webapp] web=mujweb.web profil=mariadb registr=ghcr.io/kukam tag=2.2.1 image=pwe-mariadb -> docker compose up --remove-orphans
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
(`PWE_WEBAPP=example.web COMPOSE_PROFILES=static PWE_FCGI_IMAGE=pwe-base docker compose up`), jinak
hledá neexistující image `pwe-static`.
Web běží na <http://127.0.0.1:7778/> (nginx → 3× fcgi ze závislostního image profilu). Repozitář je
namountovaný do `/PWE`, takže běží pracovní kopie enginu i webu — image sám engine ani web neobsahuje —
a který web běží, určuje `working_dir` a `PWE_CONF_pwe_home` služby v `docker-compose.yml`. Databáze, uploady a session mají
volume pojmenované podle webu (`pwe_mariadb_<web>`), weby si tedy data nesdílejí.

| Příkaz | Účel |
| --- | --- |
| `up -d` | start na pozadí |
| `restart fcgi` | po změně `.pm` (moduly se načítají při startu) |
| `logs -f fcgi` | log enginu (`[E]` = chyba) |
| `exec fcgi bash` | shell v kontejneru enginu |
| `down`, `down -v` | zastavit; `-v` smaže i DB a uploady webu |

Po změně `conf/*.dbversion` stačí restart (migrace doběhnou při startu), po změně `web.conf`
také restart.

## `PWE/tools/run-tests.sh`, `perl-compile.sh`

Testy a kompilace enginu v kontejneru — [18 — Testy](18-testy.md). Výchozí image je
`pwe-debugger:<verze>`; `PWE_TEST_IMAGE` ho přepíše celý (pipeline tak pouští testy v `pwe-base`)
a testy projdou i v image webu včetně `pwe-example-*` — skript v kontejneru odstraní zapečené
`PWE_CONF_*` i `PWE_PROFILE` (závislostní image je zapečené nemají). `run-tests.sh` (`make test`)
drží po dobu běhu zámek pracovní kopie `PWE/t/.run-tests.lock`; druhý běh nad stejnou kopií počká
(nejvýš `PWE_TEST_LOCK_WAIT` sekund, výchozí 600), opuštěný zámek převezme sám — podrobně
[18 — Testy](18-testy.md#souběžné-běhy-zámek-pracovní-kopie). `perl-compile.sh` zámek nepoužívá.

## `PWE/tools/k8s.sh` — nasazení do Kubernetes

```
PWE/tools/k8s.sh image|template|deploy|status|test|logs|delete <název> [argumenty pro helm]      (make k8s-<příkaz> K8S=<název> [ARGS='...'])
```

Nasadí web chartem `nxs-universal-chart` podle `kubernetes/values-<název>.yml`. Cílový cluster určuje
**povinný `KUBE_CONTEXT`** — skript nikdy nepoužije aktuální kontext `kubectl` a každému příkazu ho
předává výslovně. Nastavení (`KUBE_CONTEXT`, `K8S_*`) bere z proměnných prostředí, jinak
z `kubernetes/local.env` (není v gitu).

Druh nasazení určuje `generic.pweImage` ve values:

- **`pwe-example-static`, `pwe-example-mariadb`, `pwe-example-mysql`, `pwe-example-postgres` = vzorové
  nasazení** (`example-static` → `pwe-example-static` s `example.web`, `example-mariadb` → `pwe-example-mariadb`
  s `example-db.web` + MariaDB): nasazuje se hotový image vzorového webu z registru image PWE
  (`K8S_REGISTRY`, výchozí `PWE_IMAGE_REGISTRY` = `ghcr.io/kukam`) s tagem `K8S_IMAGE_TAG` (výchozí
  `PWE_IMAGE_TAG`, jinak verze z `PWE/VERSION`). Příkaz `image` nic nestaví — vypíše
  `[k8s] nasazeni <název> je vzorove: pouziva hotovy image vzoroveho webu … (knihovny, engine i web …) - nic se nestavi`
  a skončí kódem 0. `pweWeb` a `pweProfile` musí názvu image odpovídat, jinak kód 2
  (`… je image vzoroveho webu …, ale generic.pweWeb je '…'`, `… s profilem …, ale generic.pweProfile je '…'`).
- **jiný název = vlastní web:** příkaz `image` sestaví `webapps/<web>/Dockerfile` z kořene repozitáře
  pro platformu `K8S_PLATFORM` (výchozí `linux/amd64`) — závislostní image `pwe-<profil>:<PWE_IMAGE_TAG>`
  (profil `static`: `pwe-base`) + engine z pracovní kopie + web — a nahraje ho do `K8S_REGISTRY`
  (povinný) s tagem `K8S_IMAGE_TAG` (výchozí `latest`). Předává argumenty sestavení
  `PWE_IMAGE_REGISTRY`, `PWE_IMAGE_TAG` a `PWE_PROFILE`; `PWE_IMAGE_TAG` vybírá jen závislostní image,
  verzi enginu neurčuje. Místní závislostní image pro jinou platformu odmítne s radou, jak ho pro
  platformu clusteru sestavit (`docker build --platform … --target base|mariadb|mysql|postgres …
  -f PWE/docker/Dockerfile .`). `Dockerfile` ze starší šablony odmítne ještě před sestavením
  (`webapps/<web>/Dockerfile je z drivejsi sablony (…)`), stejně jako `Dockerfile` webu s databází
  nasazovaný s `pweProfile: static`.
- **vyhrazené názvy** jako `pweImage` vlastního webu skript odmítne (`generic.pweImage '…' je vyhrazeny
  nazev image PWE (…)`), i s cestou: závislostní image `pwe-base`, `pwe-mariadb`, `pwe-mysql`,
  `pwe-postgres`, `pwe-debugger`, všechny názvy `pwe-example-*` a zrušené `pwe` a `pwe-static`. Další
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
`K8S_PULL_REGISTRY` a `K8S_IMAGE_TAG` z `kubernetes/local.env` platí pro všechna nasazení včetně
vzorových.
Přehled: [17 — Nasazení](17-nasazeni.md#kubernetes), postup a řešení potíží:
[`kubernetes/README.md`](../kubernetes/README.md).

## Ladění

### Log

`log.loglevel` 4 a `logout => "STDERR"` ve vývoji (compose nastavuje `PWE_CONF_log_loglevel=3`
v `docker-compose/docker-compose_common.env`); `make logs` nebo `docker compose logs fcgi`.

Každý záznam je **jeden řádek** tvaru

```
[čas] ip [pid:id requestu] [E|W|I|D|d] Balíček:řádek :: text
```

- **id requestu** spojuje všechny řádky jednoho requestu. Engine ho přebírá z hlavičky requestu
  `X-Request-Id` (znaky `A-Z a-z 0-9 . _ -`, nejvýš 64), jinak vygeneruje náhodné (12 hex znaků); mimo
  request je `-`. Aby šel request dohledat přes proxy i engine, nastav hlavičku na webserveru
  (nginx: `fastcgi_param HTTP_X_REQUEST_ID $request_id;`) — vzorové konfigurace compose a Kubernetes
  ji nenastavují a engine ji do odpovědi sám nepřidává. V kódu je id k dispozici jako
  `$LOG->getRequestId()`.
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
| `Page printed : PID:… page:… func:… result:'200, OK' script:'…' method:GET` | každý obsloužený request |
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
- Bootstrap 5 markup, `$(function(){…})` pro inline skripty.
