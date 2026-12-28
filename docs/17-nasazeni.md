# 17 — Nasazení

PWE běží jako FastCGI proces v kontejneru; před ním stojí webserver, který předává requesty
a servíruje statiku. Tato kapitola popisuje image (co obsahují, jak se staví a publikují
a jak z nich vzniká image webu), vývojový compose stack, nginx, Apache, proměnné prostředí, běh
procesu enginu (FastCGI socket, ukončení signálem, migrace při startu), úplný provozní stack
v docker compose, Kubernetes a produkční checklist.

Cesty: `PWE/…` znamená adresář enginu `PWE/` v kořeni repozitáře (na hostiteli, relativně ke kořeni
repozitáře). V image a v kontejnerech leží repozitář v `/PWE`, engine je tam proto v **`/PWE/PWE`**
a weby ve `/PWE/webapps/<web>`.

## Image

PWE se dodává jako **pět závislostních image**. Publikuje je pipeline GitHub Actions do registru
**`ghcr.io/kukam`** (GitHub Container Registry) a každý má právě dva tagy: **`<verze>`** (obsah
`PWE/VERSION`, dnes `3.2.0`) a **`latest`** — tagy podle větve gitu neexistují
([Registr a tagy](#registr-a-tagy)).

Závislostní image nesou jen závislosti: Perl, knihovny enginu, případně ovladač databáze a vstupní
skript. **Kód enginu ani žádný web v nich není** — `/PWE/PWE` neexistuje a `/PWE/webapps` je prázdný.
Staví se z jednoho vícestupňového `PWE/docker/Dockerfile` (jeden stage = jeden image), všechny
vycházejí z `pwe-base` a jejich cíle sestavení a tagy určuje `docker-bake.hcl` v kořeni repozitáře.

**Image webu** (závislostní image + engine + web) mezi nimi není: staví ho `Dockerfile` webu, který
zakládá generátor (`make new`), a patří do registru toho, kdo web provozuje
([Image vlastního webu](#image-vlastního-webu)).

| Image | Vychází z | Obsah | K čemu |
| --- | --- | --- | --- |
| `pwe-base` | `ubuntu:26.04` | běhové knihovny enginu a `entrypoint.sh`; bez DB ovladačů, bez ladicích a build nástrojů | společný základ ostatních image; základ image webu **bez databáze** a image služby `fcgi` vývojového stacku s profilem `static`; pipeline v něm pouští testy enginu |
| `pwe-mariadb` | `pwe-base` | + `DBD::mysql`, `DBD::MariaDB` | základ image webu s MariaDB; služba `fcgi` stacku s profilem `mariadb` |
| `pwe-mysql` | `pwe-base` | + `DBD::mysql` | totéž pro MySQL |
| `pwe-postgres` | `pwe-base` | + `DBD::Pg` | totéž pro PostgreSQL |
| `pwe-debugger` | `pwe-base` | + všechny tři DB ovladače + ladicí nástroje | služba `debugger` (VS Code) a výchozí image nástrojů (`make test`, `compile`, `check`, `cgi`, …) |

```text
ubuntu:26.04
└── pwe-base                  běhové knihovny enginu + entrypoint.sh
    ├── pwe-mariadb           + DBD::mysql, DBD::MariaDB
    ├── pwe-mysql             + DBD::mysql
    ├── pwe-postgres          + DBD::Pg
    └── pwe-debugger          + všechny DB ovladače + ladicí nástroje

image webu = pwe-base (bez databáze) | pwe-<profil>  +  engine (PWE/ z repozitáře)  +  webapps/<web>
```

Kde je kód enginu:

- **V žádném závislostním image.** Nástroje (`make test`, `check`, `cgi`, …), ladění i vývojový stack
  běží nad repozitářem namountovaným do `/PWE`, tedy nad pracovní kopií enginu.
- **V image webu.** `Dockerfile` webu kopíruje engine z kontextu sestavení
  (kořen repozitáře): `/PWE/LICENSE` a do `/PWE/PWE` soubory `pwe.fcgi`, `debug.cgi`, `VERSION`,
  `favicon.ico`, `README.md`, `CHANGELOG.md` a adresáře `Libs/`, `Pages/`, `Sites/`, `Services/`,
  `Entities/`, `templates/` a `assets/`. Testy (`PWE/t`), `PWE/docker` a nástroje (`PWE/tools`) se do
  image nekopírují.
  Verzi enginu v image proto určuje **pracovní kopie v okamžiku sestavení** (v image soubor
  `/PWE/PWE/VERSION`), ne tag základního image.

Image `pwe` (jen engine), `pwe-static` a `pwe-example-*` (engine se vzorovým webem) se **nestaví ani
nepublikují**: engine se do image webu kopíruje z repozitáře a web bez databáze běží nad `pwe-base`
([Přechod z tagů podle větve](#přechod-z-tagů-podle-větve),
[Přechod z image vzorových webů](#přechod-z-image-vzorových-webů)).

Kde se které image používají:

- **image webu** vychází ze závislostního image (`pwe-base`, nebo `pwe-<profil>`) a engine i web do něj
  kopíruje z repozitáře ([Image vlastního webu](#image-vlastního-webu));
- **vývojový stack** (`make run`) pouští službu `fcgi` v závislostním image profilu (`static` =
  `pwe-base`) a mountuje do něj kořen repozitáře do `/PWE`: běží pracovní kopie enginu i webu a který
  web běží, určuje `working_dir` a `PWE_CONF_pwe_home` služby v `docker-compose.yml`
  ([Vývojový stack](#vývojový-stack-docker-composeyml));
- **nástroje** (`make test`, `compile`, `check`, `cgi`, `module`, `smtp-test`) běží v `pwe-debugger`
  nad repozitářem namountovaným do `/PWE`;
- **nasazení v Kubernetes** nasazuje image webu, který staví `make k8s-image`
  ([Kubernetes](#kubernetes)).

Vrstvy image webu jdou v pořadí závislostní image → engine → web → pracovní adresáře. Engine i web se
kopírují přes `COPY --link` (vyžaduje BuildKit, tedy Docker Engine 23 a novější): vrstva nezávisí na
vrstvách pod sebou, takže ji změna základu nezneplatní a image webů nad stejným enginem ji sdílejí
(v registru je uložená jednou). Závislostní image se se změnou
kódu enginu ani webu nemění (z kontextu sestavení berou jen `PWE/docker/entrypoint.sh`); jejich digest
se mění jen se závislostmi.

`pwe-debugger` má navíc `Perl::LanguageServer` z balíčku Ubuntu `libperl-languageserver-perl` (dnes
verze 2.6.2; sestavení hlídá, že neklesne pod 2.6.2 — verzi rozšíření VS Code,
[16 — Nástroje](16-nastroje.md#debugger-ve-vs-code)) včetně jeho závislostí (`IO::AIO`, `Coro`,
`AnyEvent`, …), `perlcritic` (`Perl::Critic`), `perltidy` (`Perl::Tidy`), `perldoc` (`perl-doc`),
`cpanm` s překladačem (`build-essential`) pro doinstalování modulů z CPAN při ladění, klienty
`mariadb`/`mysql` a `psql`, `curl`, `ping`, `netstat`/`ifconfig`, `telnet`, `ps`/`pkill`, `less`
a FastCGI klienta `cgi-fcgi`. `curl` je jen tady — v běhových image není. `cpanm` stahuje index
i archivy z CPAN jen přes HTTPS (`ENV PERL_CPANM_OPT="--from https://www.cpan.org/"`; `cpanm`
z Ubuntu by jinak stahoval nešifrovaně z `http://www.cpan.org`). V tomto režimu nejde verzi modulu
připnout zápisem `cpanm Modul@1.50` (index zrcadla zná jen nejnovější verzi; skončí chybou
`doesn't satisfy == 1.50`) — určitou verzi nainstaluje úplná adresa archivu:
`cpanm https://cpan.metacpan.org/authors/id/A/AU/AUTOR/Dist-1.50.tar.gz`. Do produkce nepatří.

Závislostní image se staví **jen z balíčků Ubuntu** (`apt`) a `Dockerfile` webu k nim přidává jen
soubory z repozitáře: `cpanm` se při sestavení nespouští, takže sestavení nezávisí na dostupnosti
CPAN a projde i v emulaci jiné platformy (`linux/arm64` v pipeline).

### Co je v `pwe-base`

Základ obsahuje **jen to, co engine potřebuje k běhu**, databázi časových pásem a několik malých
knihoven, které používají weby nad enginem. Vše je z balíčků Ubuntu 26.04 (`apt`, bez doporučených
balíčků; Perl 5.40):

| Oblast | Balíčky |
| --- | --- |
| jádro enginu | `perl` (celý základní Perl včetně `prove` a `podchecker`), `libcgi-pm-perl`, `libcgi-fast-perl`, `libtemplate-perl`, `libclass-inspector-perl`, `libjson-perl`, `libjson-xs-perl`, `libdbi-perl` |
| e-maily, SMTP a HTTPS | `libmail-rfc822-address-perl`, `cstocs` (i modul `Cz::Cstocs`), `liblwp-mediatypes-perl` (typy příloh; samostatný balíček, `libwww-perl` v image není), `libio-socket-ssl-perl`, `libnet-ssleay-perl`, `libauthen-sasl-perl` (SMTP AUTH `PLAIN`/`LOGIN`), `ca-certificates` |
| programy volané pevnou cestou | `ruby-sass` (stránka `css`: `/usr/bin/sass`), `imagemagick` (`Libs::Pics`: `/usr/bin/identify`, `/usr/bin/convert`) |
| časová pásma | `tzdata` (`/usr/share/zoneinfo`; bez něj nemá proměnná `TZ` žádný účinek) |
| knihovny pro kód webu | `libimage-magick-perl`, `libcrypt-openssl-rsa-perl`, `openssl` (podpisy RSA platební brány), `liburi-perl`, `libhtml-parser-perl` |

Nastavení image: `ENV PWE_CONF_pwe_core=/PWE/PWE`, `WORKDIR /PWE/webapps`,
`ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]`, `CMD ["perl", "/PWE/PWE/pwe.fcgi"]`, proces běží jako `root`.
Všechny odvozené image to dědí — `pwe-mariadb`, `pwe-mysql`, `pwe-postgres`, `pwe-debugger` i image
webu; image webu k tomu přidává `PWE_CONF_pwe_home`, `PWE_PROFILE`, `WORKDIR`
svého webu a instrukci `USER 10001:10001` — **jako root běží jen závislostní image** (vývojový stack
a nástroje nad namountovanou pracovní kopií), proces image webu ne
([Uživatel procesu v image](#uživatel-procesu-v-image)).

#### Časové pásmo

Image běží v **UTC**. **Proměnná `TZ` kontejneru nestačí:** platí jen při startu enginu. FastCGI při
každém požadavku nahradí prostředí enginu parametry, které pošle webserver, takže během požadavku
(časy v logu, objednávky, e-maily, `localtime`) `TZ` chybí a engine počítá v UTC. Pásmo nastav jedním
z těchto způsobů (`tzdata` je ve všech image):

- **webserver předá `TZ` jako parametr FastCGI** — nginx: `fastcgi_param TZ Europe/Prague;`
  (tak to dělají vzory hodnot pro Kubernetes, hodnota z `generic.pweTimezone`,
  viz [`kubernetes/README.md`](../kubernetes/README.md#konfigurace-enginu));
- **soubor `/etc/localtime` kontejneru** — mount `/etc/localtime:/etc/localtime:ro` z hostitele (tak to
  dělá vývojový stack), nebo v `Dockerfile` webu
  `RUN ln -sf /usr/share/zoneinfo/Europe/Prague /etc/localtime`.

Proměnnou `TZ` kontejneru je dobré nastavit navíc, aby i řádky logu ze startu enginu měly stejné pásmo.

**Kontroly při sestavení.** Každý stage závislostních image si svůj obsah ověří sám — chybějící balíček
tak shodí už sestavení, ne až provoz:

| Stage | Co sestavení ověří |
| --- | --- |
| `base` | existují `/usr/bin/sass`, `/usr/bin/identify` a `/usr/bin/convert` (engine je volá pevnou cestou; v ImageMagick 7 jsou `identify` a `convert` jen alternativy k `magick`), `/usr/bin/openssl` a `/usr/share/zoneinfo/Europe/Prague` (databáze časových pásem) a jdou načíst `CGI::Fast`, `Template`, `Class::Inspector`, `JSON`, `JSON::XS`, `DBI`, `Mail::RFC822::Address`, `Cz::Cstocs`, `LWP::MediaTypes`, `IO::Socket::SSL`, `Authen::SASL`, `Image::Magick`, `Crypt::OpenSSL::RSA`, `URI` a `HTML::Parser` |
| `mariadb`, `mysql`, `postgres` | jde načíst ovladač profilu (`DBD::mysql` + `DBD::MariaDB`, `DBD::mysql`, `DBD::Pg`) |
| `debugger` | `Perl::LanguageServer` má aspoň verzi z argumentu `PERL_LANGUAGESERVER_MIN` (výchozí 2.6.2), jdou načíst `Perl::LanguageServer::DebuggerBridge`, všechny tři DB ovladače, `Perl::Critic` a `Perl::Tidy` a existuje `/usr/bin/curl` |

`Dockerfile` webu při sestavení nic neověřuje: zkopíruje engine a web a založí pracovní
adresáře a symlink `conf/database.conf` (jen když web má `conf/<profil>.conf`; běžný soubor
`conf/database.conf` nepřepíše). Že image sestavený šablonou `Dockerfile` webu obsahuje to, co má,
a že v něm engine odpoví na request, ověřují [kouřové kontroly](#kouřové-kontroly-image) nad webem
z generátoru — pipeline je pouští před publikací.

**Popisky závislostních image** (`org.opencontainers.image.*`; výpis: `docker image inspect --format '{{json .Config.Labels}}' <image>`):

| Popisek | Hodnota |
| --- | --- |
| `title` | název image (`pwe-base`, `pwe-mariadb`, …) |
| `description` | jednořádkový popis |
| `source` | adresa repozitáře (výchozí `https://github.com/kukam/PWE`; podle ní GitHub přiřadí balíček k repozitáři — u víceplatformního image z anotace indexu se stejnou hodnotou, viz [Pipeline](#pipeline-github-actions)) |
| `licenses` | `Apache-2.0` |
| `base.name` | základní image Ubuntu: `ubuntu:26.04` u místního sestavení, `ubuntu:26.04@sha256:<digest>` u image z pipeline (ta základ připíná na digest) |
| `version`, `created` | prázdné — popisky zděděné z image Ubuntu se vyprazdňují, aby o image PWE netvrdily nepravdu |
| `revision` | není |

Verzi enginu, čas sestavení ani commit závislostní image **záměrně nenesou**: engine neobsahují
a jejich digest se tak mění jen se závislostmi, `PWE/docker/Dockerfile` a `PWE/docker/entrypoint.sh`,
ne s každým commitem. Image webu si popisky nastavuje sám ([Image vlastního webu](#image-vlastního-webu));
verzi enginu v něm říká soubor `/PWE/PWE/VERSION`.

**Vstupní skript** `entrypoint.sh` má jediný zdroj, `PWE/docker/entrypoint.sh`: stage `base` ho
instaluje do `/usr/local/bin/entrypoint.sh` a všechny odvozené image ho dědí, **včetně image webu** —
`Dockerfile` webu `ENTRYPOINT` nenastavuje a web žádnou vlastní kopii skriptu nemá. Pracuje
v aktuálním adresáři a jen tehdy, když v něm je `conf/web.conf`, tedy v adresáři webu:

1. je-li `PWE_PROFILE` `mariadb`, `mysql` nebo `postgres` a existuje `conf/$PWE_PROFILE.conf`,
   nasměruje symlink `conf/database.conf` → `$PWE_PROFILE.conf`. Symlink, který už na správný profil
   ukazuje, nechá být; jiný nahradí **atomicky** (nový symlink pod dočasným jménem + přejmenování),
   takže ostatní repliky nad stejným adresářem nikdy nevidí stav bez konfigurace. Běžný soubor
   `conf/database.conf` (vlastní konfigurace webu) nepřepíše. S `PWE_PROFILE=static`, s neznámou
   hodnotou nebo bez profilu se `conf/database.conf` **nemění** — existující symlink zůstane, jak je;
2. založí `ramdisk/templates`, `sessions`, `uploadfile` a `log`;
3. spustí předaný příkaz (`exec "$@"`; jeho návratový kód se zachová).

Chyby zápisu v krocích 1 a 2 ignoruje — web namountovaný jen pro čtení start neshodí, chybějící
adresář ohlásí až engine. Mimo adresář webu (`docker run … pwe-base perl -v`) jen spustí příkaz.

Start se **nikdy nepřeruší**. Když ale `PWE_PROFILE` neodpovídá stavu webu nebo image, vypíše skript
na standardní chybový výstup jednořádkové varování (`<stav>` je `conf/database.conf ukazuje na <cíl>`,
`conf/database.conf je bezny soubor` nebo `conf/database.conf neexistuje`):

| Situace | Varování |
| --- | --- |
| neznámá hodnota (překlep, velká písmena) | `[entrypoint] VAROVANI: neznamy PWE_PROFILE='<hodnota>' (platne hodnoty: static, mariadb, mysql, postgres) - conf/database.conf se nenastavuje (<stav>)` |
| databázový profil, ale web nemá `conf/<profil>.conf` (typicky web bez databáze spuštěný s profilem `mariadb`) | `[entrypoint] VAROVANI: PWE_PROFILE=<profil>, ale conf/<profil>.conf neexistuje - conf/database.conf se nenastavuje (<stav>)` |
| symlink se nepodařilo nastavit a na profil neukazuje (`conf/` jen pro čtení) | `[entrypoint] VAROVANI: conf/database.conf se nepodarilo nasmerovat na <profil>.conf (PWE_PROFILE=<profil>; neni adresar conf/ jen pro cteni?) - <stav>` |
| profil `static`, ale v `conf/` zůstal symlink `database.conf` | `[entrypoint] VAROVANI: PWE_PROFILE=static, ale conf/database.conf ukazuje na <cíl> - symlink zustava a engine nacte databazovou konfiguraci jineho profilu` |
| `conf/database.conf` ukazuje na konfiguraci profilu, ale image nemá jeho ovladač databáze (např. `-e PWE_PROFILE=postgres` v image z `pwe-mariadb`, nebo databázový profil v image z `pwe-base`) | `[entrypoint] VAROVANI: PWE_PROFILE=<profil>, ale image nema ovladac databaze <ovladač> (maji ho <image>) - engine se k databazi nepripoji` |

Ovladač se ověřuje příkazem `perl -M<ovladač> -e 1`: profily `mariadb` a `mysql` potřebují `DBD::mysql`
(mají ho `pwe-mariadb`, `pwe-mysql` a `pwe-debugger`), profil `postgres` `DBD::Pg` (`pwe-postgres`
a `pwe-debugger`). Kontroluje se jen tehdy, když `conf/database.conf` je symlink na `<profil>.conf` —
u vlastní konfigurace webu (běžný soubor) ne.

Bez varování proběhne start s prázdným nebo chybějícím `PWE_PROFILE`, s běžným souborem
`conf/database.conf` (ten se nikdy nepřepisuje), se symlinkem, který už na profil ukazuje (a image
ovladač profilu má), a mimo adresář webu.

**V `pwe-base` není:** kód enginu, DB ovladače (`DBD::*` — jsou v `pwe-mariadb`, `pwe-mysql`,
`pwe-postgres` a `pwe-debugger`), ladicí a build
nástroje včetně `curl` (jsou v `pwe-debugger`), `node-less` (engine `lessc` nepoužívá), `IO::AIO`
(potřebuje ho jen `Perl::LanguageServer`) a knihovny, které engine ani weby v repozitáři nepoužívají:
`libwww-perl` (`LWP::UserAgent`), `liblwp-protocol-https-perl`, `libdata-uuid-perl`,
`libdata-guid-perl` a `libcrypt-openssl-x509-perl` (v základu byly do 15. 11. 2026). Web, který je
potřebuje, si je přidá ve svém `Dockerfile` ([Přidání knihovny](#přidání-knihovny)).

Na hostitele se závislosti enginu neinstalují vůbec: hostitelským Perlem (libovolný Perl 5, stačí
jádro) se jen spouštějí skripty `PWE/tools/*.pl`, které si zbytek odbaví v kontejneru.

### Moduly dostupné kódu webu

V každém image (tedy už v `pwe-base`), kromě modulů z jádra Perlu 5.40:

| Oblast | Moduly |
| --- | --- |
| web / šablony | `CGI`, `CGI::Fast`, `Template`, `Class::Inspector`, `JSON`, `JSON::XS` |
| databáze | `DBI`; **ovladače jen v závislostních image profilu**: `DBD::mysql` (`pwe-mariadb`, `pwe-mysql`), `DBD::MariaDB` (`pwe-mariadb`), `DBD::Pg` (`pwe-postgres`); `pwe-base` nemá žádný, `pwe-debugger` všechny tři |
| síť | `HTTP::Tiny` (jádro) + `IO::Socket::SSL`/`Net::SSLeay` = HTTPS klient, `URI`, `Net::SMTP` (+ `Authen::SASL` pro přihlášení k SMTP) |
| kryptografie | `Digest::SHA`, `Digest::MD5`, `MIME::Base64`, `Crypt::OpenSSL::RSA`, CLI `openssl` |
| e-mail, texty | `Mail::RFC822::Address`, `Cz::Cstocs` (+ CLI `cstocs`), `LWP::MediaTypes`, `Encode`, `HTML::Entities`, `URI::Escape` |
| soubory, obrázky | `Storable`, `Image::Magick`, CLI ImageMagick `/usr/bin/identify` a `/usr/bin/convert` (používá je `Libs::Pics`), CLI `sass` |
| čas, identifikátory | `Time::Piece`, `POSIX`, databáze časových pásem (`tzdata`, proměnná `TZ`) |

Engine se k MariaDB i MySQL připojuje přes `DBD::mysql` (`dbdriver => "mariadb"` i `"mysql"`);
`DBD::MariaDB` je v `pwe-mariadb` navíc pro kód webu. HTTPS API volá kód webu službou `Http`
(nad `HTTP::Tiny`, [08](08-sluzby.md#http--klient-http)); `LWP::UserAgent`, `Data::UUID`, `Data::GUID`, `Crypt::OpenSSL::X509`
ani program `curl` v běhových image nejsou.

### Přidání knihovny

Knihovnu, kterou potřebuje **jeden web** (`GD`, `Text::CSV`, `Crypt::Eksblowfish`, `LWP::UserAgent`,
`Data::UUID`, `lessc`, `IO::AIO`, …), přidej do **`Dockerfile` webu**, ne do `pwe-base` — základ má
zůstat malý a společný:

```dockerfile
FROM ${PWE_IMAGE_REGISTRY}/pwe-${PWE_PROFILE}:${PWE_IMAGE_TAG}
ARG PWE_IMAGE_REGISTRY
ARG PWE_IMAGE_TAG
ARG PWE_PROFILE

RUN apt-get update \
    && apt-get install -y --no-install-recommends libtext-csv-perl libwww-perl liblwp-protocol-https-perl \
    && rm -rf /var/lib/apt/lists/*
```

(řádek `RUN` patří za `FROM` a jeho řádky `ARG` v šabloně z oddílu
[Image vlastního webu](#image-vlastního-webu), před první `COPY --link` s enginem — vrstva s balíčky se
pak při změně enginu ani webu nestaví znovu; web bez databáze má na řádku `FROM` základ `pwe-base`).
Názvy balíčků Ubuntu: `LWP::UserAgent` = `libwww-perl`, HTTPS pro
něj `liblwp-protocol-https-perl`, `Data::UUID` = `libdata-uuid-perl`, `Data::GUID` =
`libdata-guid-perl`, `Crypt::OpenSSL::X509` = `libcrypt-openssl-x509-perl`, program `curl` = `curl`.
Ve vývojovém stacku web běží v závislostním image profilu (`pwe-<profil>`, u profilu `static` `pwe-base`)
a v `pwe-debugger`, ne v image webu; aby tam knihovna byla také, sestav si z nich odvozené image pod vlastním tagem a tag předej stacku:

```bash
for image in pwe-mariadb pwe-debugger; do
    printf 'FROM %s\nRUN apt-get update && apt-get install -y --no-install-recommends libtext-csv-perl && rm -rf /var/lib/apt/lists/*\n' \
        "$(bash PWE/tools/lib/images.sh pwe_image "$image")" \
        | docker build -t "$(bash PWE/tools/lib/images.sh pwe_image_registry)/$image:mujweb" -
done
PWE_IMAGE_TAG=mujweb make run WEB=mujweb.web PROFILE=mariadb
```

Základem (`FROM`) je závislostní image s tagem verze enginu v pracovní kopii — tentýž, který by použil `make run`
(`bash PWE/tools/lib/images.sh pwe_image pwe-mariadb` → `ghcr.io/kukam/pwe-mariadb:<verze>`): místní
z `make images`, jinak ho Docker stáhne z registru. Když image této verze nemáš místně ani v registru,
nastav před smyčkou `export PWE_IMAGE_TAG=latest` (a po ní `unset PWE_IMAGE_TAG`).
`PWE_IMAGE_TAG=mujweb` nastav až u `make run`, ne dřív — jinak by `FROM` ukazoval sám na sebe.
Prostý `docker build` místní image vidí;
kdo místo něj volá `docker buildx build` (nebo má nastavenou proměnnou `BUILDX_BUILDER` či alias
z `docker buildx install`), přidá `--builder <builder s ovladačem docker> --load`
([Image vlastního webu](#image-vlastního-webu)).

Do `pwe-base` (stage `base` v `PWE/docker/Dockerfile`) patří jen knihovna, bez které neběží **engine**;
ladicí nástroj patří do stage `debugger`, DB ovladač do stage profilu. Kód enginu ani web do
`PWE/docker/Dockerfile` nepatří. Po změně `make images` a `make images-check`.

### Registr a tagy

- **Registr:** `ghcr.io/kukam` — celé názvy jsou `ghcr.io/kukam/pwe-base`, `ghcr.io/kukam/pwe-mariadb`,
  `ghcr.io/kukam/pwe-mysql`, `ghcr.io/kukam/pwe-postgres` a `ghcr.io/kukam/pwe-debugger`.
- **Každý image má právě dva tagy:** `<verze>` = obsah `PWE/VERSION` (tvar `X.Y.Z`, dnes `3.2.0`)
  a `latest` — např. `ghcr.io/kukam/pwe-mariadb:3.2.0` a `ghcr.io/kukam/pwe-mariadb:latest`. V okamžiku
  publikace ukazují oba na tentýž image (index platforem `linux/amd64` a `linux/arm64`). Pravidlo je
  na jednom místě (funkce `image_tags` v `docker-bake.hcl`) a pipeline ho před sestavením ověřuje.
- **Tagy podle větve gitu neexistují** — žádné `master`, `pwe.ai` ani `pr-<číslo>`; název větve do
  jména image nevstupuje. Která větev smí publikovat, rozhoduje pipeline (výchozí větev repozitáře
  a větve z proměnné `PUBLISH_BRANCHES`, [Pipeline GitHub Actions](#pipeline-github-actions)), ne jméno
  tagu. Tagy podle větve z verze 2.2.0 (`…:pwe.ai`) a balíčky image `pwe`, `pwe-static`
  a `pwe-example-*`, které v registru zůstaly, už nic neaktualizuje a pipeline je nemaže — smaž je
  ručně v nastavení balíčků.
- **Oba tagy se přepisují.** `latest` ukazuje na naposledy publikované image, `<verze>` na naposledy
  publikované image s touto hodnotou `PWE/VERSION` — každá další publikace (i místní `make images`
  v místním Dockeru) ho přepíše, dokud se verze nezvýší. Všechny publikující větve píší **stejné**
  tagy: platí image z běhu, který publikoval naposled, bez ohledu na větev, a běh z větve s nižší
  `PWE/VERSION` vrátí `latest` na starší verzi. Tag verze tedy říká „image pro engine této verze“, ne
  „tento konkrétní kód“.
- **Jednoznačně obsah určuje jen digest.** Kdo potřebuje přesně jeden neměnný
  obsah, odkáže se na digest (`ghcr.io/kukam/pwe-mariadb@sha256:…`; vypisuje ho souhrn běhu pipeline,
  u staženého image `docker image inspect --format '{{index .RepoDigests 0}}' ghcr.io/kukam/pwe-mariadb:<tag>`).
  Popisek commitu (`org.opencontainers.image.revision`) závislostní image nemají — kód enginu
  neobsahují; z jakého kódu je engine v image webu, říká soubor `/PWE/PWE/VERSION` a popisky, které si
  image webu nastaví sám.
- **Který tag kde platí jako výchozí:** nástroje (`make test`, `check`, `cgi`, `run`, …) berou
  `<verze>` z pracovní kopie, přímé `docker compose up` a `Dockerfile` webu `latest`. Pro produkci
  připni závislostní image, nad kterým image webu stavíš, na verzi (`--build-arg PWE_IMAGE_TAG=<verze>`),
  případně na digest.
- **Nová verze = zvýšení `PWE/VERSION`.** Image s novým tagem pak v místním Dockeru nejsou, dokud
  neproběhne `make images`, a v registru, dokud je pipeline nepublikuje; do té doby poslouží
  `PWE_IMAGE_TAG=latest` nebo předchozí verze. `PWE/VERSION` musí mít tvar `X.Y.Z` (tři čísla) —
  příponu jako `2.3.0-rc1` nástroje, `make images`, `docker-bake.hcl` ani pipeline nepřijmou.

### Výběr image v nástrojích

Nástroje v `PWE/tools/` i compose skládají název image ze dvou proměnných prostředí (funkce
v `PWE/tools/lib/images.sh`):

| Proměnná | Výchozí | Význam |
| --- | --- | --- |
| `PWE_IMAGE_REGISTRY` | `ghcr.io/kukam` | registr (fork: `ghcr.io/<vlastník>`, zrcadlo: `docker.io/<jmenný prostor>`) |
| `PWE_IMAGE_TAG` | verze enginu z `PWE/VERSION` (na gitu ani na větvi nezávisí) | tag všech image, typicky `latest` nebo starší verze; musí to být platný tag image (znaky `A–Z a–z 0–9 _ . -`, nezačíná tečkou ani pomlčkou, nejvýše 128 znaků), jinak nástroje skončí chybou |
| `PWE_TEST_IMAGE` | `<registr>/pwe-debugger:<tag>` | úplné přepsání image nástrojů (`make test`, `compile`, `check`, `cgi`, `module`, `smtp-test`); tag se pak nezjišťuje ani nekontroluje; stack (`make run`) neovlivní |

```bash
make test                                                        # ghcr.io/kukam/pwe-debugger:<verze>
PWE_IMAGE_TAG=latest make test                                   # image s tagem latest (naposledy publikovaný nebo sestavený)
PWE_TEST_IMAGE=ghcr.io/kukam/pwe-base:latest make test           # testy v jiném image (CI je pouští v pwe-base)
PWE_IMAGE_REGISTRY=ghcr.io/nekdo PWE_IMAGE_TAG=latest make run WEB=mujweb.web
bash PWE/tools/lib/images.sh pwe_image pwe-mariadb               # vypíše celý název: ghcr.io/kukam/pwe-mariadb:<verze>
bash PWE/tools/lib/images.sh pwe_image_tag                       # jen tag
bash PWE/tools/lib/images.sh pwe_image_version                   # verze enginu z PWE/VERSION
bash PWE/tools/lib/images.sh pwe_image_names                     # názvy všech 5 image (jeden na řádek)
bash PWE/tools/lib/images.sh pwe_profile_image static            # závislostní image profilu: static → pwe-base, jinak pwe-<profil>
```

Nástroje na standardní chybový výstup hlásí, s jakým image pracují:

```text
make test (make compile: [perl-compile])
    [run-tests] image ghcr.io/kukam/pwe-debugger:3.2.0
make run
    [run-webapp] web=mujweb.web profil=mariadb registr=ghcr.io/kukam tag=3.2.0 image=pwe-mariadb -> docker compose up --remove-orphans
make module (stejně make check a make smtp-test, když moduly na hostiteli chybí)
    [tools] chybi moduly Template Class::Inspector -> spoustim v kontejneru ghcr.io/kukam/pwe-debugger:3.2.0
```

Když image v místním Dockeru není, přidá nástroj třířádkovou radu (Docker ho jinak mlčky zkusí
stáhnout a chyba registru sama neřekne, co s tím) — třetí řádek vyjmenuje tagy téhož image, které
v místním Dockeru jsou:

```text
[run-tests] image ghcr.io/kukam/pwe-debugger:2.3.0 neni v lokalnim Dockeru, docker ho zkusi stahnout z registru.
[run-tests]   sestaveni: make images ARGS=debugger (PWE/tools/build-images.sh debugger)
[run-tests]   mistne dostupne tagy ghcr.io/kukam/pwe-debugger: 3.2.0 latest (pouziti: PWE_IMAGE_TAG=<tag>)
```

Když v místním Dockeru není žádný tag, zní poslední řádek `v lokalnim Dockeru neni zadny image
<repozitář>`; u image zadaného přes `PWE_TEST_IMAGE` radí `PWE_TEST_IMAGE=<repozitář>:<tag>`.
Druhý řádek jmenuje cíl sestavení chybějícího image; u image, který k PWE nepatří, radí jen
`make images`, a u zrušeného image místo rady k sestavení řekne, co ho nahrazuje
(`image pwe-static byl zrusen: web bez databaze bezi nad pwe-base`, `image pwe byl zrusen: engine se
do image webu kopiruje z repozitare (webapps/<web>/Dockerfile), nastroje a vyvojovy stack ho berou
z mountu repozitare`).
Stejnou radu vypisují `make compile` (`[perl-compile]`), `make cgi` (`[pwe-cgi]` — jinak o image mlčí,
jeho výstupem je HTTP odpověď), Perl nástroje (`[tools]`) a `make run` (`[run-webapp]`, zvlášť pro
závislostní image profilu a `pwe-debugger`; jen u příkazů compose, které vytvářejí kontejnery — `up`, `run`,
`create`). Typicky se to stane po zvýšení `PWE/VERSION`: image s novým tagem ještě nikdo nesestavil.
Když tedy image této verze nejsou ani v registru (Docker hlásí `pull access denied`,
`manifest unknown`, u `ghcr.io` také `denied` nebo `403 Forbidden`), sestav si je lokálně
(`make images`), nebo použij tag, který místně máš, případně `PWE_IMAGE_TAG=latest`, jsou-li image
publikované (kdy vznikají, říká oddíl [Pipeline GitHub Actions](#pipeline-github-actions)).

`PWE_IMAGE_TAG` musí být platný tag — hodnotu s lomítkem (třeba název větve) nástroje odmítnou
(shellové skončí kódem 2, Perl nástroje chybou) s hláškou
`PWE_IMAGE_TAG='feature/x' neni platny tag image (…). Image PWE maji tagy <verze> (obsah PWE/VERSION) a latest.`
Když `PWE_IMAGE_TAG` zadaný není a `PWE/VERSION` neobsahuje verzi tvaru `X.Y.Z`, končí nástroje hláškou
`Soubor …/PWE/VERSION neobsahuje verzi enginu tvaru X.Y.Z (obsah: '…') - verzi image nelze urcit. Oprav PWE/VERSION, nebo zadej tag vyslovne: PWE_IMAGE_TAG=<tag> (napr. latest)`.
S `PWE_TEST_IMAGE` se tag nezjišťuje ani nekontroluje.

### Lokální sestavení

```bash
make images                                   # všech 5 image pro platformu tohoto stroje, tagy <verze> a latest
make images ARGS='base debugger'              # jen vybrané cíle: base mariadb mysql postgres debugger
PWE/tools/build-images.sh --print             # jen vypíše cíle a tagy, nic nestaví (totéž make images ARGS=--print)
PWE/tools/build-images.sh --no-cache base     # bez mezipaměti vrstev (nové verze balíčků)
PWE/tools/build-images.sh --platform linux/amd64 base mariadb  # zkušební sestavení pro jinou platformu (nenačte se)
PWE/tools/build-images.sh --push              # sestavit pro linux/amd64 i linux/arm64 a nahrát do registru (z commitnutého stavu)
PWE/tools/build-images.sh --help              # nápověda (totéž make images ARGS=--help)
make images-check                             # kouřové kontroly místních image (PWE/tools/smoke-images.sh)
```

`PWE/tools/build-images.sh [volby] [cíl…]` spustí `docker buildx bake -f docker-bake.hcl` (kontext =
kořen repozitáře) a předá mu registr z `PWE_IMAGE_REGISTRY` a verzi z `PWE/VERSION`. Každý image
dostane tagy `<verze>` a `latest` — s verzí `3.2.0` tedy vzniknou `ghcr.io/kukam/pwe-base:3.2.0`
a `:latest`, `ghcr.io/kukam/pwe-<profil>:3.2.0` a `:latest` a `ghcr.io/kukam/pwe-debugger:3.2.0`
a `:latest`. Na větvi gitu sestavení nezávisí
a **`PWE_IMAGE_TAG` se při něm nepoužívá** (vybírá image jen pro nástroje); je-li nastaven na něco
jiného než verzi nebo `latest`, skript na to upozorní (`[build-images] PWE_IMAGE_TAG=<x> se pri sestaveni
nepouziva: image dostanou tagy <verze> (PWE/VERSION) a latest`). Cíl `<cíl>` dává image `pwe-<cíl>`
a lze ho psát i celým názvem image (`pwe-base`, `pwe-debugger`). Cíle, které se nestaví (`pwe`, `static`
a `example-*`), skript odmítne (kód 2) a řekne, co použít místo nich (`Cil static (image pwe-static) byl
zrusen: web bez databaze bezi nad pwe-base (cil base). …`).

Všechny cíle se staví jedním voláním bake, společný stage `base` se tedy sestaví jen jednou a ostatní
na něj navazují. Na začátku skript vypíše, co dělá (`[build-images] registr=ghcr.io/kukam
tagy=3.2.0,latest platforma=stroje cile=vsechny -> nacteni do lokalniho Dockeru`), a po načtení seznam
místních image s oběma tagy (`[build-images] lokalni image s tagy 3.2.0 a latest:`).

Každé sestavení oba tagy v místním Dockeru přepíše. Po zvýšení `PWE/VERSION` proto spusť `make images`
znovu — nástroje berou image s tagem nové verze, který do té doby neexistuje. Kód enginu závislostní
image neobsahují: po změně v `PWE/Libs`, `PWE/Pages` a dalším kódu enginu se znovu nestaví; znovu je
sestav po změně `PWE/docker/` (balíčky, vstupní skript), jinak `make images-check` ohlásí rozdíl
vstupního skriptu.

| Volba | Význam |
| --- | --- |
| *(bez voleb)* | sestaví pro platformu stroje a načte image do místního Dockeru |
| `--push` | publikuje do registru (vyžaduje `docker login`); nejde kombinovat s `--load`. Bez `--platform` publikuje **`linux/amd64,linux/arm64`** (a vypíše to) — jen platforma stroje by přepsala vícearchitekturní tag z pipeline; více platforem najednou potřebuje builder s ovladačem `docker-container` nebo Docker s úložištěm image containerd. Ruční `--push` přepíše v registru tagy `<verze>` i `latest` tím, co je v pracovní kopii; běžně publikuje pipeline. Pojistky viz níže |
| `--allow-dirty` | povolí `--push` z pracovní kopie s necommitnutými změnami |
| `--platform P` | cílová platforma nebo seznam (`linux/amd64,linux/arm64`); bez `--push` jde jen o zkušební sestavení — výsledek zůstane v mezipaměti builderu a do Dockeru se nenačte, aby pod stejnými tagy nenahradil image pro platformu stroje |
| `--load` | načte výsledek do místního Dockeru i s `--platform` (více platforem najednou umí načíst jen Docker s úložištěm image containerd) |
| `--no-cache` | nepoužije mezipaměť sestavení |
| `--print` | vypíše výslednou konfiguraci (cíle, tagy, argumenty) a skončí; s `--push` pojistky jen varují („--push by skoncil chybou“) |
| `--set K=V` | předá nastavení přímo `docker buildx bake` (lze opakovat), např. `--set '*.cache-from=type=gha'` |
| `-h`, `--help` | nápověda |

Volby `--platform` a `--set` vyžadují hodnotu, která nezačíná pomlčkou (lze psát i `--platform=P`,
`--set=K=V`); `--platform --push` tedy skončí chybou, místo aby `--push` spolkl jako platformu.

**Pojistky.** Skript skončí kódem 2 a nic nestaví, když:

- `PWE/VERSION` neobsahuje verzi tvaru `X.Y.Z` — verze je tagem všech image (hláška
  `Soubor …/PWE/VERSION neobsahuje verzi enginu tvaru X.Y.Z …`);
- registr v `PWE_IMAGE_REGISTRY` / `PWE_IMAGE_REGISTRIES` není platný, nebo je seznam prázdný;
- `--push`: pracovní kopie má necommitnuté změny (`git status`) — publikoval by se obsah, který není
  v žádném commitu. Řešení: commit, nebo vědomě `--allow-dirty`;
- cíl je `pwe`, `static`, `pwe-static` nebo `example-*` (nestaví se), nebo jiný neznámý cíl.

Bez gitu se pojistka pracovní kopie neuplatní. Ruční `--push` **žádnou pojistku větve nemá**: z kterékoli
větve i z odpojeného `HEAD` přepíše v registru tagy `<verze>` i `latest` (co se chystá publikovat, ukáže
`--push --print`). Která větev smí publikovat, hlídá jen pipeline.

Kromě `PWE_IMAGE_REGISTRY` čte skript `PWE_IMAGE_REGISTRIES` (seznam registrů oddělený čárkou, když se
má publikovat do více najednou; má přednost před `PWE_IMAGE_REGISTRY`; mezery, prázdné položky
a koncová lomítka se odstraní, neplatný nebo prázdný seznam = kód 2, jmenný prostor malými písmeny)
a `PWE_IMAGE_SOURCE` (adresa repozitáře do popisku `source`, výchozí `https://github.com/kukam/PWE`).

#### Kouřové kontroly image

`make images-check [ARGS='…']` (`PWE/tools/smoke-images.sh [--platform P] [--pull never|always]
[--tree|--no-tree] [--no-web] [image…]`) ověří, že každý image obsahuje to, co má, a nic, co mít nemá,
a že šablona `Dockerfile` webu nad nimi dává spustitelný image webu — tentýž skript pouští pipeline
před publikací:

```bash
make images-check                                         # všech 5 image aktuálního registru a tagu (= verze) z místního Dockeru a image webu z generátoru
make images-check ARGS='pwe-base pwe-mariadb'             # jen vybrané (i krátce: base, mariadb, mysql, postgres, debugger)
make images-check ARGS=--no-web                           # jen závislostní image, image webu se nestaví
PWE/tools/smoke-images.sh --platform linux/arm64          # image jiné platformy (na stroji amd64 v emulaci QEMU)
PWE_IMAGE_TAG=latest PWE/tools/smoke-images.sh --pull always --platform linux/arm64   # publikovaný image z registru
```

| Image | Co se kontroluje (příkazy běží přes entrypoint image, bez sítě) |
| --- | --- |
| všech pět | kontejner se spustí (s `--platform` i na správné architektuře); jdou načíst `CGI::Fast`, `Template`, `Class::Inspector`, `JSON`, `JSON::XS`, `DBI`, `Mail::RFC822::Address`, `Cz::Cstocs`, `LWP::MediaTypes`, `IO::Socket::SSL`, `Net::SSLeay`, `Authen::SASL`, `Image::Magick`, `Crypt::OpenSSL::RSA`, `URI`, `HTML::Parser`; existují `sass`, `identify`, `convert`, `openssl` a pásmo `Europe/Prague`; v image **není** kód enginu (`/PWE/PWE` neexistuje) ani žádný web (`/PWE/webapps` je prázdný); `ENV PWE_CONF_pwe_core=/PWE/PWE` a žádné `PWE_CONF_pwe_home` ani `PWE_PROFILE`; popisek `title` = název image, popisek `version` je prázdný; proces běží jako `root` (uživatele nastavuje až image webu). U image, který odpovídá pracovní kopii (viz `--tree` níže), navíc vstupní skript v image = `PWE/docker/entrypoint.sh` pracovní kopie |
| `pwe-base` | `convert` a `identify` nad skutečným obrázkem, `sass` přeloží SCSS, funguje `openssl` a `TZ`; žádný DB ovladač |
| `pwe-mariadb`, `pwe-mysql`, `pwe-postgres` | ovladač profilu (`DBD::mysql` + `DBD::MariaDB`, `DBD::mysql`, `DBD::Pg`) a žádný ovladač jiného profilu |
| `pwe-debugger` | všechny tři ovladače, `Perl::LanguageServer` ≥ 2.6.2, `perlcritic`, `perltidy`, `curl` |
| image webu z generátoru: `web-static` (nad `pwe-base`), `web-mariadb` (nad `pwe-mariadb`) | generátor web založí a jeho `Dockerfile` se nad kontrolovaným image sestaví; **vrstvy základního image jsou začátkem vrstev image webu**; `perl -c pwe.fcgi`; v `/PWE` jen `LICENSE`, `PWE` a `webapps`, `/PWE/PWE` bez `t/`, `docker/` a `tools/`; `VERSION` v image = `PWE/VERSION`; **soubory enginu i webu v image = pracovní kopie a web z generátoru, seznam i obsah** (bez toho, co vynechává `.dockerignore`); popisky `title` = název webu a `base.name` = základní image; `ENV PWE_CONF_pwe_home`, `PWE_PROFILE` a `PWE_CONF_pwe_development=0`, pracovní adresář, prázdné pracovní adresáře, `conf/database.conf` → `<profil>.conf` (web bez databáze žádný), v `/PWE/webapps` nic dalšího; při startu serveru (`FCGI_SOCKET_PATH`) vstupní skript nic nevypíše; **proces neběží jako root** (uid a gid 10001; zapisovatelné jsou pro něj jen `ramdisk`, `sessions`, `uploadfile` a `log`, ne kód enginu, kód webu ani `conf/`) |
| `web-static` | výchozí příkaz image obslouží jeden request v režimu CGI a vrátí stránku webu (HTML, bez chyby v logu) — jednou běžně a jednou s kořenovým souborovým systémem jen pro čtení (`--read-only` a `tmpfs` s vlastníkem `uid=10001,gid=10001` přes `ramdisk`, `sessions`, `uploadfile` a `log`) |
| `web-mariadb` | bez databáze (kontroly běží bez sítě) výchozí příkaz image načte konfiguraci profilu a ovladač a skončí až na připojení k databázi (`Connect to mariadb dbid:db1 …` a `Unable connect to db1`) |

**Image webu z generátoru.** Závislostní image žádný web neobsahují, šablonu `Dockerfile` webu
(`PWE/tools/new-webapp.pl`) proto kontroly ověřují sestavením: po kontrolách `pwe-base` založí skript
generátorem web bez databáze, po kontrolách `pwe-mariadb` web s databází (`--db mariadb`), sestaví jeho
`Dockerfile` nad kontrolovaným image (stejný registr a tag) s enginem z pracovní kopie a výsledek
zkontroluje. Web vzniká v adresáři `webapps/pwe-smoke-<pid>-<profil>.web` (git ho ignoruje) a image jen
v místním Dockeru pod jménem `pwe-smoke-web:<pid>-<profil>`; obojí skript po sobě uklidí, i při chybě
nebo přerušení. Generátor běží na hostiteli (potřebuje `perl`, stačí jádro). Image se staví builderem
s ovladačem `docker` — jen ten vidí image z místního Dockeru; jmenuje se jako aktuální kontext Dockeru
(`default`, v Docker Desktop `desktop-linux`), jiný určí proměnná `PWE_SMOKE_BUILDER`. Když se
kontroluje jen část image, staví se jen image webu nad těmi, které mezi nimi jsou; `--no-web` image
webu vynechá úplně (skript pak nepotřebuje `perl` ani `docker buildx` a do pracovní kopie nic
nezapisuje).

Image se kontrolují vždy ve stejném pořadí, každý jednou, bez ohledu na pořadí argumentů. Názvy image,
které se nestaví (`pwe`, `static`, `pwe-static`, `pwe-example-*`), skript odmítne (kód 2)
s vysvětlením. Výchozí `--pull never` kontroluje jen místní image (chybějící =
`FAIL`, nikdy se potichu nestáhne starší image z registru); `--pull always` každý image nejdřív stáhne
a **nahradí** místní image pod stejným tagem.

**Srovnání s pracovní kopií** (vstupní skript závislostního image = `PWE/docker/entrypoint.sh`) má
smysl jen u image, který z ní pochází. Bez voleb se proto provádí jen pro místní
image (`--pull never`) s tagem rovným verzi v `PWE/VERSION` — starý image je pak `FAIL`. U jiného tagu
(`PWE_IMAGE_TAG=latest`, jiná verze) a u `--pull always` se místo něj vypíše
`SKIP <image>: srovnani s pracovni kopii (…)` s důvodem (jeden řádek na image). `--tree` srovnání vynutí
(pipeline ho používá vždy — image vznikly z checkoutu o pár kroků dřív), `--no-tree` ho vypne.
Srovnává se **obsah souboru** (kontrolní součet a velikost): image sestavený před
poslední změnou vstupního skriptu je `FAIL`, dokud neproběhne `make images`. Image webu z generátoru
se s pracovní kopií srovnává vždy — staví se z ní v tomto běhu.

Výstup je jeden řádek na kontrolu: `OK   <image>: <popis>`, `FAIL <image>: <popis>` s odsazeným
důvodem, nebo `SKIP <image>: <popis>` (kontrola se neprovádí, důvod pod ním; návratový kód nemění).
Úvodní řádek říká, co se kontroluje (`[smoke-images] registr=… tag=… verze=… platforma=… pull=…
srovnani-s-pracovni-kopii=ano|ne image=… image-webu=…`), závěrečný `[smoke-images] OK: N kontrol (preskoceno: M)`.
Návratový kód 0 = vše prošlo, 1 = něco selhalo, 2 = špatné použití, chybí `docker` nebo (pro image
webu z generátoru) `perl`.

Časté příčiny `FAIL`:

- vstupní skript v image má jiný obsah než `PWE/docker/entrypoint.sh`: místní image je starší než
  poslední změna v `PWE/docker/` — `make images`;
- v image webu chybí položka enginu: nový soubor nebo adresář přímo v `PWE/` není ve výčtu `COPY`
  šablony `Dockerfile` webu — doplň ho do `gen_dockerfile` v `PWE/tools/new-webapp.pl` (hlídá to
  i `PWE/t/14-tools.t`);
- `Dockerfile webu se sestavi nad <image> …` nebo `vrstvy image <základ> nejsou zacatkem vrstev image
  <web>`: builder nevidí image z místního Dockeru (sestavení základ nenašlo, nebo vzalo jiný image téhož
  jména z registru) — nastav `PWE_SMOKE_BUILDER` na builder s ovladačem `docker` (`docker buildx ls`).

Soubory sestavení:

| Soubor | Co určuje |
| --- | --- |
| `PWE/docker/Dockerfile` | závislostní image: stage `base`, `mariadb`, `mysql`, `postgres`, `debugger` (každý `FROM base`); z kontextu sestavení bere jen `PWE/docker/entrypoint.sh`. Argumenty `UBUNTU_IMAGE` (výchozí `ubuntu:26.04` — hodnota musí mít tvar `<image>:<tag>` bez digestu a bez uvozovek, pipeline ji čte a připíná na digest sama), `PWE_SOURCE` (popisek zdroje), `PERL_LANGUAGESERVER_MIN` (nejnižší přípustná verze jazykového serveru v `debugger`, výchozí 2.6.2) |
| `PWE/tools/new-webapp.pl` (funkce `gen_dockerfile`) | šablona `Dockerfile` webu — jediný zdroj; `make new` ji zapíše do `webapps/<web>/Dockerfile` ([Image vlastního webu](#image-vlastního-webu)) |
| `PWE/docker/entrypoint.sh` | vstupní skript všech image (viz výše) |
| `docker-bake.hcl` | cíle `base`, `mariadb`, `mysql`, `postgres`, `debugger` (skupina `default` = všech 5; cíl `<cíl>` = image `pwe-<cíl>`) a jejich tagy — funkce `image_tags` dává každému cíli `<registr>/<název>:<VERSION>` a `<registr>/<název>:latest`. Proměnné `REGISTRIES` (seznam oddělený čárkou, výchozí `ghcr.io/kukam`), `VERSION` (**povinná**, tvar `X.Y.Z`; bez ní nebo s jiným tvarem bake skončí chybou validace) a `SOURCE` (adresa repozitáře do popisku všech image). Čas sestavení ani commit do image nevstupují, stejné vstupy tak dávají stejný image. Soubor používá bloky `validation`, potřebuje tedy novější `docker buildx` (ověřeno s verzí 0.34) |
| `.dockerignore` | z kontextu sestavení vynechává `.git` i gity webů (`**/.git`), testy enginu (`PWE/t`), `webapps-example`, dočasná data webů (`ramdisk`, `log`, `sessions`, `uploadfile`, `temp`), `webapps/*/conf/local.env` (tajné údaje), `webapps/*/conf/database.conf` (v image ho vytvoří `RUN` podle zapečeného profilu, za běhu ho nasměruje `entrypoint.sh`), soukromé klíče, certifikáty a soubory `*.env` kdekoli v adresáři webu (`webapps/*/**/*.pem`, `*.key`, `*.p12`, `*.pfx`, `*.env`; veřejné klíče `*.pub` a vzory `*.env.example` zůstávají), lokální nastavení editoru (`webapps/*/.vscode`) a místní pracovní soubory mimo engine (`audit`, `TODO.md`). Image webu tak nezávisí na stavu pracovní kopie a nenese tajné údaje ([Image vlastního webu](#image-vlastního-webu)) |

Platformy se v `docker-bake.hcl` nenastavují: lokálně se staví pro platformu stroje, pipeline přidává
`linux/amd64` a `linux/arm64`. Přímé volání bez skriptu (z kořene repozitáře):

```bash
VERSION="$(cat PWE/VERSION)" docker buildx bake -f docker-bake.hcl --print               # jen vypíše, co by se stavělo
VERSION="$(cat PWE/VERSION)" docker buildx bake -f docker-bake.hcl --load base mariadb
docker build --target base -t pwe-base -f PWE/docker/Dockerfile .                        # jeden stage ručně, bez bake
```

### Pipeline GitHub Actions

V repozitáři jsou dva workflow GitHub Actions:

- **`.github/workflows/images.yml`** (název *Images*) sestaví všech pět závislostních image přes
  `docker-bake.hcl`, stejným příkazem `docker buildx bake`, jaký
  lokálně spouští `PWE/tools/build-images.sh` (cíl bake `<cíl>` = image `pwe-<cíl>`, seznam cílů je
  v proměnné `BAKE_TARGETS` jobu), otestuje je a z vybraných větví publikuje do `ghcr.io/<vlastník
  repozitáře malými písmeny>` (u tohoto repozitáře `ghcr.io/kukam`);
- **`.github/workflows/tests.yml`** (název *Tests*) je lehký: jen testy enginu pro změny, které testy
  čtou, ale image z nich nevznikají; nic nepublikuje ([Workflow Tests](#workflow-tests)).

**Kdo publikuje.** Image publikuje jen běh nad **výchozí větví repozitáře** (dnes `master`) a nad
větvemi vyjmenovanými v proměnné repozitáře **`PUBLISH_BRANCHES`** — při `push` i při ručním spuštění.
Všechno ostatní image jen sestaví a otestuje pro `linux/amd64`; nic se nepřihlašuje ani nepublikuje
a image existují jen v Dockeru runneru.

| Událost | Co se stane |
| --- | --- |
| `push` do **výchozí větve**, který mění vstupy image | sestavení, testy, kouřové kontroly obou platforem a **publikace** s tagy `<verze>` a `latest` — jen když je commit běhu stále hlavou větve |
| `push` do větve z `PUBLISH_BRANCHES`, který mění vstupy image | totéž, **publikace** |
| `push` do jiné větve (kromě `dependabot/**`), který mění vstupy image | jen sestavení `linux/amd64`, testy a kouřové kontroly; nic se nepublikuje |
| pull request, který mění vstupy image (i pull request Dependabota) | totéž; nepublikuje nikdy — ani když je jeho větev v `PUBLISH_BRANCHES`. Sestaví a otestuje se při každém pushi do své větve, i u větve téhož repozitáře, kde vedle něj běží i běh `push` (job nemá podmínku `if` — přeskočený job by se v kontrolách pull requestu počítal jako úspěšný) |
| ruční spuštění (*Actions → Images → Run workflow*) nad výchozí větví nebo větví z `PUBLISH_BRANCHES` | jako `push` do ní, **publikace**; volba `no_cache` sestaví bez mezipaměti pipeline (stáhne aktuální balíčky Ubuntu; z CPAN se při sestavení nic neinstaluje). Tlačítko je k dispozici až poté, co je workflow ve výchozí větvi repozitáře (viz [První zprovoznění](#první-zprovoznění)) |
| ruční spuštění nad jinou větví nebo nad gitovým tagem | jen sestavení a testy |

**Vstupy image** (cesty, jejichž změna workflow Images spouští): `PWE/**` kromě testů `PWE/t/**` a nástrojů
`PWE/tools/**` (v image nejsou — jejich změna image nemění, nic nesestaví ani nepublikuje a hlídá ji
workflow Tests), `docker-bake.hcl`, `.dockerignore` a samotný workflow. Z `PWE/tools/` jsou vstupem jen
kouřové kontroly a to, co spouštějí — `PWE/tools/smoke-images.sh`, `PWE/tools/lib/images.sh`, generátor
webu `PWE/tools/new-webapp.pl` (šablona `Dockerfile` webu) a jeho knihovna
`PWE/tools/lib/PWE/ToolEnv.pm`: jsou branou před publikací, jejich změna proto musí projít nad
skutečnými image. Žádný web z `webapps/` vstupem není. Změna jen v `docs/`, v `docker-compose.yml`,
`kubernetes/` nebo `Makefile` workflow Images nespouští (hlídá je workflow Tests — i `docs/`, protože
příklady v dokumentaci jsou testem); push gitového tagu také ne — tagy image určuje `PWE/VERSION`,
ne tagy gitu.

Kód enginu (`PWE/Libs`, `PWE/Pages`, …) v závislostních image není, jeho změna je tedy nezmění —
sestavení vezme vrstvy z mezipaměti a publikace nahraje tytéž digesty. Workflow se přesto spouští:
nad čerstvými image pouští testy enginu a kouřové kontroly ověřují image webu s enginem z checkoutu.

**Proměnná `PUBLISH_BRANCHES`** je proměnná repozitáře (ne tajemství): GitHub → repozitář →
*Settings → Secrets and variables → Actions* → karta *Variables* → *New repository variable*, nebo
z příkazové řádky `gh variable set PUBLISH_BRANCHES --body "pwe.ai"`. Hodnota jsou **přesné názvy
větví** oddělené mezerou nebo čárkou (i obojím, i konci řádků), např. `pwe.ai, release-2`. Rozlišuje
se velikost písmen a vzory (`release/*`) se nepodporují — běh na vzor jen upozorní varováním a vzor
ničemu neodpovídá. Prázdná nebo nenastavená proměnná znamená, že publikuje jen výchozí větev; ta se do
proměnné nepíše. Všechny publikující větve píší **stejné tagy** (`<verze>` a `latest`), platí tedy image
z běhu, který publikoval naposled — do `PUBLISH_BRANCHES` patří jen větev, ze které se image opravdu
mají brát (typicky jedna dlouhodobá vývojová větev vedle výchozí).

Běhy nad stejnou větví (stejným pull requestem) jdou po sobě. Nový push **zruší rozběhnutý běh jen
u pull requestu**; běh nad větví se neruší (publikující běh zrušený uprostřed nahrávání by v registru
nechal směs starých a nových image) — další push čeká ve frontě a GitHub v ní drží jen ten nejnovější
čekající běh. Běhy dvou různých publikujících větví se navzájem neřadí.

**Co dělá Images:**

1. *Meta.* Přečte verzi z `PWE/VERSION` (musí mít tvar `X.Y.Z`, jinak běh končí chybou dřív, než se
   cokoli staví), určí registr a adresu repozitáře pro popisek `source` a **rozhodne, jestli běh publikuje**: jen `push` nebo
   ruční spuštění nad větví, která je výchozí větví repozitáře nebo je v `PUBLISH_BRANCHES`. Důvod
   zapíše do logu kroku (řádky `udalost:`, `ref:`, `vychozi vetev:`, `PUBLISH_BRANCHES:`), do anotace
   běhu (*Publikace* / *Bez publikace*) a do souhrnu.
2. *Digest základního image* (*Base image digest*). Výchozí hodnota `ARG UBUNTU_IMAGE`
   z `PWE/docker/Dockerfile` se v registru vyhledá **jednou** a všechna tři volání bake (kroky 3, 7 a 9)
   stavějí nad `ubuntu:26.04@sha256:<digest>`. Tag základu se v registru posouvá — bez připnutí by
   publikace mohla sestavit a nahrát image nad jiným základem, než jaký prošel testy. Když digest
   zjistit nejde (tři pokusy), běh končí chybou a nic se nestaví.
3. *Sestavení `linux/amd64`.* Před sestavením zkontroluje pravidlo cílů a tagů (bake staví právě cíle
   z `BAKE_TARGETS` a cíl `<cíl>` má v každém registru právě tagy `pwe-<cíl>:<verze>`
   a `pwe-<cíl>:latest`), pak sestaví všech pět image pro platformu runneru, načte je do Dockeru
   runneru (`--load`) a ověří, že všechny tagy v Dockeru runneru opravdu jsou — testy nesmějí místo
   čerstvého sestavení potichu stáhnout starší image z registru.
4. *Testy a kompilace* v čerstvém `pwe-base` (`PWE_TEST_IMAGE=<registr>/pwe-base:<verze> PWE/tools/run-tests.sh`
   a `PWE/tools/perl-compile.sh`) — tím se zároveň hlídá, že základu nechybí žádná knihovna, kterou
   engine potřebuje. `pwe-base` engine neobsahuje; nástroje do něj montují checkout do `/PWE`.
   Potom v čerstvém `pwe-mariadb` proběhnou weby s databází sestavené z dokumentace proti dočasné
   databázi (krok *Docs webs with a database*: `PWE_TEST_DB=mariadb PWE/tools/run-tests.sh
   t/54-docs-web.t` — [18 — Weby z dokumentace](18-testy.md#weby-z-dokumentace)).
5. *Kouřové kontroly `linux/amd64`* všech pěti image a image webu z generátoru:
   `PWE/tools/smoke-images.sh --platform linux/amd64 --pull never --tree`
   ([Kouřové kontroly image](#kouřové-kontroly-image)). Nad `pwe-base` a `pwe-mariadb` kontroly
   založí generátorem web (`webapps/pwe-smoke-*`, jen na runneru), sestaví jeho `Dockerfile` s enginem
   z checkoutu a image zkontrolují včetně startu enginu — image webu staví builder s ovladačem `docker`
   (builder z kroku *Set up Buildx* image z Dockeru runneru nevidí). Krok má časový limit 15 minut:
   zaseknutý proces enginu by jinak visel až do limitu jobu.
   **Běh, který nepublikuje, končí tady.**
6. *Hlava větve* (*Branch head*). Publikuje jen běh, jehož commit je stále hlavou větve (`git ls-remote`),
   nebo se od hlavy liší jen mimo vstupy image. Běh nad starším commitem (ruční *Re-run* starého běhu,
   mezitím přišel novější push se změnou image) nebo nad zaniklou větví se sestaví a otestuje, ale
   publikaci přeskočí s poznámkou *Publikace preskocena* v logu — jinak by vrátil tagy `<verze>`
   a `latest` na starší kód. Když ověření technicky selže, publikuje se s varováním. Krok hlídá jen
   pořadí commitů **jedné** větve; která z více publikujících větví psala tagy naposled, neřeší.
7. *Sestavení `linux/arm64`* v emulaci (QEMU), načtené do Dockeru runneru pod jménem, které existuje
   jen na runneru (`localhost/pwe-arm64/pwe-<cíl>:<verze>` a `:latest`), aby nepřepsalo otestované image
   `linux/amd64`. Bake přitom dostává tytéž proměnné jako ostatní kroky a místní jméno je jen přepsaný
   tag (`--set <cíl>.tags=…`), image se tak od publikovaných liší jen jménem. První sestavení bez
   mezipaměti trvá desítky minut, další jednotky minut.
8. *Kouřové kontroly `linux/arm64`* — tentýž skript s `--platform linux/arm64` (limit 30 minut) včetně
   image webu z generátoru nad místním jménem; po kontrole se image `arm64` z Dockeru runneru smažou. Testy enginu běží jen nad `linux/amd64` (kód
   enginu je čistý Perl, na platformě závisí jen balíčky image).
9. *Publikace.* Přihlásí se k registru a každý image nahraje pro obě platformy s oběma tagy (`<verze>`
   a `latest`; ukazují na tentýž index). **Nic už nestaví:** vrstvy obou platforem se berou z mezipaměti
   builderu z kroků 3 a 7, publikuje se tedy přesně to, co prošlo testy a kouřovými kontrolami — do
   registru se nedostane ani `linux/arm64`, který kontrolami neprošel. Index obou platforem dostane
   anotace OCI `org.opencontainers.image.source`, `licenses` a `description` (hodnoty z popisků
   otestovaného image, tedy z `PWE/docker/Dockerfile`): podle anotací indexu GitHub u víceplatformního
   image zobrazuje popis balíčku a přiřazuje ho k repozitáři.
10. *Souhrn* vznikne vždy, i po chybě nebo zrušení běhu: publikované image, jejich tagy a digesty,
    jinak důvod, proč se nepublikovalo, rozhodnutí kroku *Meta* (`Krok Meta: beh **smi publikovat** - …`
    nebo `beh **nepublikuje** - …`), událost, větev, verzi a commit. Selže-li samotná publikace, souhrn
    upozorní, že část image už může být v registru (cíle se nahrávají samostatně) — běh pak spusť
    znovu (*Re-run*).

Při jakékoli chybě v krocích 1–8 běh končí a nepublikuje se nic. K registru se workflow přihlašuje
vestavěným `GITHUB_TOKEN` (oprávnění `packages: write`); žádné tajemství se pro `ghcr.io` nenastavuje.

Hlášky, podle kterých se v běhu orientovat:

| Kde | Hláška |
| --- | --- |
| anotace běhu | `Publikace: Po kontrolach se image publikuji s tagy <verze> a latest - <důvod>` nebo `Bez publikace: Image se jen sestavi a otestuji (linux/amd64) - <důvod>` |
| důvody | `vetev je vychozi vetvi repozitare`, `vetev je v promenne repozitare PUBLISH_BRANCHES`, `vetev neni vychozi vetvi repozitare ani neni v promenne repozitare PUBLISH_BRANCHES`, `pull request nepublikuje nikdy`, `workflow bezi nad gitovym tagem, ne nad vetvi` |
| varování | `Promenna repozitare PUBLISH_BRANCHES obsahuje vzor (…) - vzory se nepodporuji, vetev se uvadi presnym nazvem`; `Vychozi vetev repozitare neni znama … - publikuji jen vetve z PUBLISH_BRANCHES` |
| chyby | `PWE/VERSION nema tvar X.Y.Z - verze je tagem vsech image`; `Cile nebo tagy neodpovidaji pravidlu: bake stavi prave cile z BAKE_TARGETS a cil <cil> ma v kazdem registru prave tagy pwe-<cil>:<verze> a pwe-<cil>:latest`; `Digest zakladniho image … se nepodarilo zjistit - nic se nestavi`; `ARG UBUNTU_IMAGE nema vychozi hodnotu tvaru <image>:<tag> (bez digestu) - zakladni image nejde pripnout` |
| krok *Base image digest* | `Zakladni image vsech buildu: ubuntu:26.04@sha256:…` |

**Popisky, mezipaměť a akce.**

- Všechna volání bake dostávají stejné proměnné `REGISTRIES`, `VERSION` a `SOURCE`; žádná proměnná
  s tagem neexistuje — tagy `<verze>` a `latest` určuje `docker-bake.hcl` z `VERSION`. Čas sestavení ani
  commit do image nevstupují: image se s každým commitem nemění
  ([Popisky závislostních image](#co-je-v-pwe-base)). Popisek `base.name` publikovaných image nese
  i digest základu (`ubuntu:26.04@sha256:…`).
- Mezipaměť sestavení je v GitHub Actions (`type=gha`) a má pro každý cíl dva obory (scope) podle
  platformy (dohromady 10): `images-<cíl>-amd64` zapisuje sestavení `linux/amd64` (každý běh včetně pull requestu),
  `images-<cíl>-arm64` sestavení `linux/arm64` (jen běh, který publikuje). Běh, který skončí na
  testech, tak mezipaměť `arm64` nepřepíše. Publikace mezipaměť jen čte (pojistka pro případ, že
  builder část své mezipaměti mezitím uvolnil).
- `no_cache` při ručním spuštění: mezipaměť `type=gha` se nečte (všechny vrstvy včetně `apt-get`
  se staví znovu, `linux/arm64` celý v emulaci), jen se obnoví.
- Image se publikují bez atestací (`--provenance=false --sbom=false`): tag pak ukazuje na čistý
  index se dvěma platformami, který čtou všechny nástroje včetně `docker manifest inspect`.
- **Akce jsou připnuté na SHA commitu** s verzí v komentáři (`uses: actions/checkout@<sha> # v7.0.1`).
  Nové verze navrhuje jednou týdně **Dependabot** (`.github/dependabot.yml`, ekosystém
  `github-actions`) — v pull requestu změní SHA i komentář. Jeho pull request projde sestavením
  a testy jako každý jiný a nic nepublikuje; push do větví `dependabot/**` workflow nespouští (dělal by
  tutéž práci podruhé).

#### Workflow Tests

`.github/workflows/tests.yml` hlídá soubory, které sada `PWE/t` čte, ale workflow Images je
nesleduje: testy `PWE/t/**`, nástroje `PWE/tools/**` kromě těch, které jsou vstupem image (kouřové
kontroly, generátor webu a jeho knihovna — ty sleduje Images a testy enginu po jejich změně pouští
sám), dokumentaci `docs/**` a `AGENTS.md` (testy z ní sestavují weby a srovnávají kostry modulů —
[18 — Weby z dokumentace](18-testy.md#weby-z-dokumentace)), `docker-compose.yml` a `docker-compose/**`,
`kubernetes/**`, `.gitignore`, `Makefile` a sám sebe.
Seznamy cest obou workflow se nepřekrývají; push, který mění cesty z obou seznamů, spustí oba. Tests se spouští na
`push` (kromě větví `dependabot/**`) a pull request, které tyto cesty mění, a ručně. Sestaví jen cíle
`base` a `mariadb` (jako `localhost/pwe-tests/pwe-base:latest` a `…/pwe-mariadb:latest`, existují jen na
runneru; verzi pro bake bere z `PWE/VERSION`; engine dostávají image mountem checkoutu do `/PWE`), pustí
`PWE/tools/run-tests.sh` a `PWE/tools/perl-compile.sh` s `PWE_TEST_IMAGE` na `pwe-base`, v `pwe-mariadb`
weby s databází sestavené z dokumentace proti dočasné databázi (`PWE_TEST_DB=mariadb
PWE/tools/run-tests.sh t/54-docs-web.t`)
a nic nepublikuje: oprávnění má jen `contents: read`, do registru se nepřihlašuje
a mezipaměť `type=gha` nepoužívá. Nový push do stejné větve rozběhnutý běh zruší. Stejně jako u Images
nemá job podmínku `if`: push do větve s otevřeným pull requestem pustí testy dvakrát (běh `push`
a běh pull requestu). Na větvi nezáleží —
proměnná `PUBLISH_BRANCHES` se tohoto workflow netýká.

#### První zprovoznění

**Co musí být v gitu.** Workflow vidí jen to, co je commitnuté a nahrané na GitHub: adresář `PWE/`
(engine, `PWE/docker/`, `PWE/tools/`, testy `PWE/t/`), `docker-bake.hcl`, `.dockerignore`, `LICENSE`
(šablona `Dockerfile` webu ho kopíruje do image webu — potřebují ho kouřové kontroly),
`docker-compose.yml` a `kubernetes/` (s nimi pracují testy enginu; bez
nich se příslušné testy přeskočí) a samotné `.github/workflows/images.yml`,
`.github/workflows/tests.yml` a `.github/dependabot.yml`. `push` spouští běh ve větvi, která workflow
obsahuje.

**Co nastavit v repozitáři na GitHubu:**

1. **Actions musí být povolené** — ve forku jsou po založení vypnuté (viz *Fork* níže).
2. **Kdo publikuje:** výchozí větev publikuje sama. Mají-li image vznikat i z jiné větve (např.
   z dlouhodobé vývojové větve `pwe.ai`, dokud není začleněná do výchozí), nastav proměnnou repozitáře
   `PUBLISH_BRANCHES` ([Pipeline GitHub Actions](#pipeline-github-actions)) a pak do té větve pošli
   commit, který mění vstupy image, nebo běh spusť ručně.
3. **Ruční spuštění až z výchozí větve.** Tlačítko *Run workflow* GitHub nabídne až poté, co je
   workflow začleněný do **výchozí větve** repozitáře (`master`). Do té doby workflow spouští jen
   `push`; ruční běh — a s ním volba `no_cache` — není k dispozici. Po začlenění ho lze pustit nad
   kteroukoli větví, která soubor workflow obsahuje. Platí pro *Images* i *Tests*.
4. **Dependabot** čte `.github/dependabot.yml` jen z výchozí větve, začne tedy pracovat až po
   začlenění. Aktualizace verzí potřebují zapnutý *Dependency graph* (*Settings → Code security*) —
   u veřejného repozitáře je zapnutý, ve forku a v soukromém repozitáři ho zapni ručně.
5. **Viditelnost balíčků** v `ghcr.io` nastav po prvním publikujícím běhu (balíčky vzniknou soukromé)
   a zkontroluj přístup repozitáře k nim (*Manage Actions access*) — viz níže.
6. **Povinné kontroly větve** (*required status checks*): joby *Build, test, publish* (Images)
   a *Engine tests* (Tests) jako povinné nenastavuj — oba workflow mají filtr `paths`, takže pull
   request, který sledované cesty nemění, by na výsledek čekal navždy (*Pending*).
7. Volitelné zrcadlo na Docker Hub: proměnná `DOCKERHUB_NAMESPACE` a tajemství `DOCKERHUB_USERNAME`
   a `DOCKERHUB_TOKEN` (viz níže).

**Kdy vzniknou image v registru.** Tagy `<verze>` a `latest` publikuje pipeline jen při běhu nad
výchozí větví nebo nad větví z `PUBLISH_BRANCHES`: po `push`, který mění vstupy image, nebo při ručním
spuštění. Dokud takový běh neproběhl — typicky když se pracuje ve větvi, která není výchozí ani
v `PUBLISH_BRANCHES`, nebo hned po zvýšení `PWE/VERSION` —, image `ghcr.io/kukam/pwe-*:<verze>`
v registru nejsou: nástroje i `docker-compose.yml` pak fungují jen nad místními image z `make images`
a nasazení do Kubernetes skončí chybou `digest image … nelze zjistit`.

**Fork.** Fork repozitáře publikuje do `ghcr.io/<vlastník forku>`; nástrojům to řekni přes
`PWE_IMAGE_REGISTRY`. Ve forku jsou workflow po jeho založení vypnuté — nejdřív je povol (záložka
*Actions* → *I understand my workflows, go ahead and enable them*), jinak `push` žádný běh nespustí.

**Chyba `denied: permission_denied: write_package`** v kroku publikace znamená, že balíček
v `ghcr.io` už existuje a tento repozitář do něj nesmí zapisovat — typicky vznikl mimo workflow
(ruční `PWE/tools/build-images.sh --push` s osobním tokenem, jiný repozitář). U každého takového
balíčku otevři *Package settings → Manage Actions access → Add repository*, vyber repozitář
a nastav mu roli **Write**; pak běh zopakuj (*Re-run jobs*).

**Volitelné zrcadlo na Docker Hub.** Když má repozitář nastavenou proměnnou `DOCKERHUB_NAMESPACE`
(např. `kukam`) a tajemství `DOCKERHUB_USERNAME` a `DOCKERHUB_TOKEN` (GitHub → repozitář → *Settings →
Secrets and variables → Actions*; proměnná na kartě *Variables*, tajemství na kartě *Secrets*), nahrají
se tytéž image (všech pět) se stejnými tagy i do `docker.io/<DOCKERHUB_NAMESPACE>` — jen u běhu,
který publikuje.
Chybí-li cokoli z toho, publikuje se jen do `ghcr.io` (je-li nastavená jen proměnná bez tajemství, běh
na to upozorní varováním). `DOCKERHUB_USERNAME` je přihlašovací jméno účtu, který smí do jmenného
prostoru zapisovat, `DOCKERHUB_TOKEN` jeho přístupový token (Docker Hub → *Account settings → Personal
access tokens*) s oprávněním **Read & Write** — s tokenem jen pro čtení nahrání selže. Repozitáře
`pwe-base`, `pwe-mariadb`, `pwe-mysql`, `pwe-postgres` a `pwe-debugger` Docker Hub založí při prvním nahrání, s výchozí
viditelností nastavenou u účtu (*Default privacy*). Image ze zrcadla použiješ přes
`PWE_IMAGE_REGISTRY=docker.io/<jmenný prostor>`.

**Viditelnost balíčků v GHCR.** Nový balíček kontejneru je **soukromý**, dokud mu vlastník viditelnost
nezmění — do té doby ho bez přihlášení nestáhne nikdo (`make run`, `make test` ani `docker build`
image webu na jiném stroji). Aby šly
image stahovat bez přihlášení, nastav u každého z pěti balíčků (`pwe-base`, `pwe-mariadb`,
`pwe-mysql`, `pwe-postgres`, `pwe-debugger`) viditelnost *Public*: GitHub → profil
vlastníka → *Packages* → balíček → *Package settings* → *Change visibility*. Změna na veřejný je
nevratná. Balíčky jsou k repozitáři přiřazené přes `org.opencontainers.image.source` (u víceplatformního
image přes anotaci indexu, kterou pipeline nastavuje — [Co dělá Images](#pipeline-github-actions), krok 9),
takže je najdeš i na jeho stránce v sekci *Packages*. Balíčky image, které se už nepublikují (`pwe`,
`pwe-static`, `pwe-example-*`), pipeline nemaže — pokud v registru jsou, smaž je ručně.

**Přihlášení k soukromým balíčkům.** Dokud jsou balíčky soukromé, přihlas Docker osobním přístupovým
tokenem (classic) s oprávněním `read:packages` (pro `--push` z vlastního stroje `write:packages`):

```bash
echo "$GHCR_TOKEN" | docker login ghcr.io -u <github-login> --password-stdin
```

V Kubernetes se stejné údaje předávají jako `imagePullSecrets`.

### Image vlastního webu

Web má vlastní `Dockerfile` (vytváří ho `make new`; pro všechny weby stejná šablona — liší se jen
názvem webu a základním image podle toho, jestli web má databázi). Image webu má tři části:

1. **závislostní image** — `pwe-<profil>` u webu s databází, `pwe-base` u webu bez databáze: běhové
   knihovny, ovladač databáze a vstupní skript; kód enginu ani žádný web v něm není;
2. **engine** zkopírovaný z kontextu sestavení, tedy z adresáře `PWE/` repozitáře enginu (bez `PWE/t`,
   `PWE/docker` a `PWE/tools`), do `/PWE/PWE`;
3. **web** z `webapps/<web>` do `/PWE/webapps/<web>`.

Žádný další image se nepoužívá (jediný `FROM`, žádné `COPY --from`) a **sestavuje se vždy z kořene
repozitáře enginu**. Šablona je na jediném místě — funkce `gen_dockerfile` v `PWE/tools/new-webapp.pl`.
Šablona bez úvodního komentáře
(ten popisuje složení image a obsahuje příkazy sestavení níže); `<web>` je název webu, zde web
s databází a výchozím profilem `mariadb` (`make new WEB=<web> ARGS='--db mariadb'`):

```dockerfile
ARG PWE_IMAGE_REGISTRY=ghcr.io/kukam
ARG PWE_IMAGE_TAG=latest
ARG PWE_PROFILE=mariadb

FROM ${PWE_IMAGE_REGISTRY}/pwe-${PWE_PROFILE}:${PWE_IMAGE_TAG}
ARG PWE_IMAGE_REGISTRY
ARG PWE_IMAGE_TAG
ARG PWE_PROFILE

# Engine z kontextu sestaveni do /PWE/PWE: vsechny polozky adresare PWE/ krome testu (PWE/t), sestaveni
# zavislostnich image (PWE/docker) a nastroju pro vyvojare (PWE/tools). Vycet musi byt uplny - make check (PWE/tools/check-webapp.pl) upozorni,
# kdyz v nem nektera polozka enginu chybi (napr. po aktualizaci enginu: pak Dockerfile vygeneruj znovu).
# Poradi od nejmene po nejcasteji menene. COPY --link: vrstva nezavisi na vrstvach pod sebou - zmena zakladu
# ji nezneplatni a image webu nad stejnym enginem ji sdili.
COPY --link LICENSE /PWE/LICENSE
COPY --link PWE/assets /PWE/PWE/assets
COPY --link PWE/templates /PWE/PWE/templates
COPY --link PWE/Entities /PWE/PWE/Entities
COPY --link PWE/Services /PWE/PWE/Services
COPY --link PWE/Sites /PWE/PWE/Sites
COPY --link PWE/Pages /PWE/PWE/Pages
COPY --link PWE/Libs /PWE/PWE/Libs
COPY --link PWE/pwe.fcgi PWE/debug.cgi PWE/favicon.ico PWE/README.md PWE/CHANGELOG.md PWE/VERSION /PWE/PWE/

# Web (bez toho, co vynechava .dockerignore - viz zahlavi).
COPY --link webapps/<web> /PWE/webapps/<web>

# PWE_CONF_pwe_core=/PWE/PWE nastavuje uz zakladni image. PWE_PROFILE = profil, pro ktery je image sestaveny.
# Za behu ho lze prepsat (-e PWE_PROFILE=...) jen na profil, jehoz ovladac zakladni image obsahuje:
# pwe-mariadb a pwe-mysql umi mariadb i mysql (engine pro oba pouziva DBD::mysql), pwe-postgres jen
# postgres, pwe-base zadnou databazi. Entrypoint pak conf/database.conf presmeruje na novy profil.
# PWE_CONF_pwe_development=0: image je vzdy v provoznim rezimu, at ma conf/web.conf jakoukoli hodnotu
# (vyvojovy rezim dava skupinu admin vsem navstevnikum a vypisuje data sablon - do provozu nepatri).
ENV PWE_CONF_pwe_home=/PWE/webapps/<web> \
    PWE_PROFILE=${PWE_PROFILE} \
    PWE_CONF_pwe_development=0

# Popisky image webu. Jinak by se zdedily popisky zakladniho image (nazev, popis, repozitar a licence
# zavislostniho image PWE), ktere o image webu neplati. version, source a licenses jsou proto prazdne - dopln
# verzi, adresu repozitare a licenci webu; base.name = image, ze ktereho je image webu sestaveny (verzi
# enginu v image rika soubor /PWE/PWE/VERSION).
LABEL org.opencontainers.image.title="<web>" \
      org.opencontainers.image.description="Web <web> nad PWE (Perl Web Engine): engine v /PWE/PWE, web v /PWE/webapps/<web>" \
      org.opencontainers.image.version="" \
      org.opencontainers.image.source="" \
      org.opencontainers.image.licenses="" \
      org.opencontainers.image.base.name="${PWE_IMAGE_REGISTRY}/pwe-${PWE_PROFILE}:${PWE_IMAGE_TAG}"

WORKDIR /PWE/webapps/<web>

# Pracovni adresare a conf/database.conf (symlink na konfiguraci profilu, pokud ji web ma) vznikaji uz pri
# buildu. Image tak jde spustit i s korenovym souborovym systemem jen pro cteni (docker run --read-only,
# Kubernetes readOnlyRootFilesystem) - engine ale do ramdisk, sessions, uploadfile a log zapisuje, takze
# tyto ctyri adresare pak musi byt zapisovatelne (tmpfs nebo volume pres adresare z image); bez
# zapisovatelneho ramdisk neobslouzi ani jeden request. Entrypoint dela totez pri startu - kvuli prepsani
# PWE_PROFILE a mountum pres adresar webu.
# Ctyri pracovni adresare patri uzivateli, pod kterym engine bezi (viz USER nize) - nic jineho v image ne.
RUN set -eu; \
    mkdir -p ramdisk/templates sessions uploadfile log; \
    if [ -f "conf/${PWE_PROFILE}.conf" ] && { [ -L conf/database.conf ] || [ ! -e conf/database.conf ]; }; then \
        ln -sfn "${PWE_PROFILE}.conf" conf/database.conf; \
    fi; \
    chown -R 10001:10001 ramdisk sessions uploadfile log

# Engine nebezi jako root, ale pod neprivilegovanym uid 10001 (cislo, ne jmeno: Kubernetes s runAsNonRoot
# overuje cislo; ucet v /etc/passwd byt nemusi). Proces tak smi zapisovat jen do ramdisk, sessions,
# uploadfile a log - kod enginu, kod webu ani conf/ prepsat nemuze. Dusledky:
#   - svazek pripojeny pres pracovni adresar musi byt pro uid 10001 zapisovatelny (novy pojmenovany svazek
#     Dockeru prevezme vlastnika z image; existujici svazek z drivejsiho image patri rootovi: jednou
#     "chown -R 10001:10001"; tmpfs: --tmpfs <adresar>:uid=10001,gid=10001; Kubernetes: emptyDir nebo fsGroup 10001),
#   - PWE_PROFILE jde za behu prepsat jen na profil, na ktery conf/database.conf uz ukazuje (conf/ patri rootovi),
#   - stranka css v rezimu scss neulozi prelozeny styl do static/ (preklada pri kazdem requestu): nasmeruj
#     css.scss_out do ramdisk/, nebo styl preloz pri sestaveni.
USER 10001:10001

# ENTRYPOINT se dedi ze zakladniho image (/usr/local/bin/entrypoint.sh z pwe-base), web vlastni nema.
CMD ["perl", "/PWE/PWE/pwe.fcgi"]
```

Web **bez databáze** se liší jen na třech místech: `ARG PWE_PROFILE=static`,
`FROM ${PWE_IMAGE_REGISTRY}/pwe-base:${PWE_IMAGE_TAG}` a tentýž image v popisku `base.name`.

Co z šablony plyne:

- **Engine se bere z pracovní kopie, ne z image.** Do image webu se dostane adresář `PWE/` tak, jak
  v okamžiku sestavení leží vedle webu; verzi enginu v image říká soubor `/PWE/PWE/VERSION`.
  `PWE_IMAGE_TAG` vybírá **jen závislostní image** a verzi enginu neurčuje — starší tag závislostí
  s novějším enginem se sestaví bez varování. Nový engine do webu = aktualizovat repozitář enginu
  a image webu sestavit znovu. Samostatný image `pwe` s enginem, druhý `FROM`, `COPY --from=engine`
  a argument `PWE_ENGINE_TAG` z verze 2.2.0 zanikly.
- **Výčet `COPY` enginu musí být úplný.** Šablona vyjmenovává všechny položky adresáře `PWE/` kromě `t`,
  `docker` a `tools` (v image tedy není `/PWE/PWE/tools` — `make check`, `make cgi` ani generátory
  v kontejneru webu spustit nejdou). Přibude-li v enginu soubor nebo adresář přímo v `PWE/`, doplní se do šablony
  a `Dockerfile` webu je potřeba vygenerovat znovu; `make check` na chybějící položku upozorní
  (`chybi COPY polozek enginu: PWE/…`).
- **`COPY --link`** vyžaduje BuildKit (výchozí od Dockeru 23). Vrstva s enginem ani vrstva s webem
  nezávisí na vrstvách pod sebou: změna závislostního image je nezneplatní a image webů nad stejným
  enginem je sdílejí.
- **Ve `/PWE/webapps` je jen vlastní web.** Závislostní image žádný web neobsahuje, šablona proto nic
  nemaže (a má jediný `RUN`).
- **Žádný vlastní vstupní skript.** `Dockerfile` webu `ENTRYPOINT` nenastavuje a web `entrypoint.sh`
  nemá: image webu dědí `ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]` ze základního image
  (ten ho má z `pwe-base`, zdroj `PWE/docker/entrypoint.sh`) — oprava vstupního skriptu se tak do
  image webu dostane s novým závislostním image, bez zásahu do webu ([Co je v `pwe-base`](#co-je-v-pwe-base)).
- **Profil je do image zapečený.** `ARG PWE_IMAGE_REGISTRY`, `PWE_IMAGE_TAG` a `PWE_PROFILE` jsou za
  `FROM` deklarované znovu (argument z hlavičky platí jen pro řádek `FROM`), aby šly zapsat do
  `ENV` a `LABEL`. Kontejner z image webu tak `PWE_PROFILE` předávat nemusí. Za běhu ho lze přepsat
  (`-e PWE_PROFILE=…`) jen na profil, jehož ovladač základní image obsahuje: `pwe-mariadb` a `pwe-mysql`
  umí `mariadb` i `mysql` (engine pro oba používá `DBD::mysql`), `pwe-postgres` jen `postgres`,
  `pwe-base` žádnou databázi; entrypoint pak `conf/database.conf` přesměruje na nový profil
  a na chybějící ovladač upozorní varováním.
- **Web, který dostal databázi až později,** potřebuje `Dockerfile` vygenerovaný s `--db <profil>` —
  základ `pwe-base` ovladače databáze nemá. `make check` na to upozorní (`WARN Dockerfile je pro web bez
  databaze (PWE_PROFILE=static, zaklad pwe-base nema ovladace databaze), ale web ma conf/…`).
- **Pracovní adresáře a `conf/database.conf` vznikají už při sestavení** (`RUN`): `ramdisk/templates`,
  `sessions`, `uploadfile`, `log` a — má-li web `conf/<profil>.conf` — symlink `conf/database.conf` →
  `<profil>.conf` (běžný soubor `conf/database.conf` se nepřepisuje). Image tak jde spustit
  i s kořenovým souborovým systémem **jen pro čtení** (`docker run --read-only`, Kubernetes
  `readOnlyRootFilesystem`). Engine ale do `ramdisk`, `sessions`, `uploadfile` a `log` zapisuje — tyto
  čtyři adresáře pak musí být zapisovatelné pro uživatele image (`tmpfs` nebo svazek, v Kubernetes
  `emptyDir`), např.
  `--tmpfs /PWE/webapps/<web>/ramdisk:uid=10001,gid=10001 --tmpfs /PWE/webapps/<web>/sessions:uid=10001,gid=10001 --tmpfs /PWE/webapps/<web>/uploadfile:uid=10001,gid=10001 --tmpfs /PWE/webapps/<web>/log:uid=10001,gid=10001`;
  bez zapisovatelného `ramdisk` engine neobslouží ani jeden request. V `sessions/mailqueue/` leží fronta
  e-mailů webu bez databáze (`email.storage => "file"`): s `tmpfs` přes `sessions` je jen v paměti
  kontejneru a restart čekající zprávy smaže — připoj svazek. Úloha, která frontu odesílá
  (`pwe.fcgi --cli`), musí běžet nad stejným adresářem jako web: v témže kontejneru, nebo nad společným
  svazkem ([08](08-sluzby.md#úložiště-fronty)).
  Entrypoint totéž dělá při startu (kvůli mountům přes adresář webu); profil ale za běhu přepnout
  nejde — `conf/` procesu nepatří, symlink zůstane z doby sestavení a entrypoint vypíše varování
  (`[entrypoint] VAROVANI: conf/database.conf se nepodarilo nasmerovat na …`).
- **Proces neběží jako root.** `Dockerfile` končí instrukcí `USER 10001:10001` a tomuto uživateli
  při sestavení předá jen čtyři pracovní adresáře (`chown` v instrukci `RUN`); kód enginu, kód webu
  ani `conf/` proces přepsat nemůže. Co to znamená pro svazky, `tmpfs`, Kubernetes a starší
  nasazení: [Uživatel procesu v image](#uživatel-procesu-v-image). `Dockerfile` ze starší šablony
  instrukci `USER` nemá — `make check` to ohlásí (`WARN image webu bezi jako root: …`).
- **Provozní režim je zapečený.** `ENV PWE_CONF_pwe_development=0` drží image mimo vývojový režim, ať je
  v `conf/web.conf` cokoli (klíč `pwe.development` v konfiguraci musí existovat — generátor ho
  vytváří; přepis z prostředí platí jen pro existující klíče). Kdo vývojový režim v kontejneru
  opravdu chce, přepíše proměnnou při spuštění (`-e PWE_CONF_pwe_development=1`). `Dockerfile` ze
  starší šablony tento řádek nemá — `make check` to ohlásí (`WARN vyvojovy rezim v image: …`).
- **Vlastní popisky.** Bez `LABEL` by image webu zdědil popisky závislostního image (název, popis,
  repozitář a licenci). Šablona proto nastaví `title` = název webu, `description`,
  `base.name` = image, ze kterého je sestavený, a **prázdné `version`, `source` a `licenses`** — doplň
  verzi, adresu repozitáře a licenci webu (hlavně když image publikuješ do `ghcr.io`: GitHub podle
  `source` přiřazuje balíček k repozitáři). Verzi enginu v image webu říká soubor `/PWE/PWE/VERSION`.

| Argument sestavení | Výchozí | Význam |
| --- | --- | --- |
| `PWE_IMAGE_REGISTRY` | `ghcr.io/kukam` | registr a jmenný prostor závislostních image PWE |
| `PWE_IMAGE_TAG` | `latest` | tag závislostního image (`pwe-<profil>`, u webu bez databáze `pwe-base`): `latest`, nebo **verze** (obsah `PWE/VERSION`, např. `3.2.0`). Verzi enginu v image webu neurčuje — ta je dána pracovní kopií |
| `PWE_PROFILE` | web s databází: profil z `--db` (`mariadb`, `mysql`, `postgres`); web bez databáze: `static` | u webu s databází určuje základ `pwe-<profil>` a cíl symlinku `conf/database.conf`; v obou případech zapečená proměnná `PWE_PROFILE` |

Sestavení (**vždy z kořene repozitáře enginu** — `COPY` bere `LICENSE`, `PWE/…` i `webapps/<web>`; první
dva příkazy jsou i v záhlaví `Dockerfile` webu):

```bash
# nad nejnovějším závislostním image (výchozí PWE_IMAGE_TAG=latest; z registru nebo z místního Dockeru po make images)
docker build -t muj-web -f webapps/<web>/Dockerfile .

# závislosti připnuté na verzi enginu: tag image pwe-<profil> = obsah PWE/VERSION
docker build --build-arg PWE_IMAGE_TAG="$(cat PWE/VERSION)" -t registry/muj-web:1.0 -f webapps/<web>/Dockerfile .

# web s databází pro jiný profil, než je výchozí profil jeho Dockerfile
docker build --build-arg PWE_PROFILE=postgres -t registry/muj-web:1.0 -f webapps/<web>/Dockerfile .

# pro dvě platformy rovnou do registru (závislostní image musí být v registru, viz níže)
docker buildx build --push --platform linux/amd64,linux/arm64 --build-arg PWE_IMAGE_TAG=3.2.0 \
    -t registry/muj-web:1.0 -f webapps/<web>/Dockerfile .
```

Spuštění sestaveného image (nasazení k němu přidá webserver; úplný stack je v oddílu
[Provozní stack](#provozní-stack-docker-compose)):

```bash
# jeden request v režimu CGI: bez FCGI_SOCKET_PATH engine obslouží request z prostředí a skončí
docker run --rm -e REQUEST_METHOD=GET -e QUERY_STRING='page=default&func=default' -e SCRIPT_FILENAME=/pwe.fcgi muj-web

# FastCGI server na portu 7779
docker run --rm -e FCGI_SOCKET_PATH=:7779 muj-web
```

Web s databází ji podle `conf/<profil>.conf` z generátoru hledá na hostu jménem profilu (`mariadb`,
`mysql`, `postgres`), databáze, uživatel i heslo `pwe` — jinou adresu a přihlášení předej přes
`PWE_CONF_dbi_db1_host`, `_login`, `_password` a `_database`. Bez dostupné databáze engine po vyčerpání
pokusů skončí hláškou `Unable connect to db1, poolid 0 bye...`.

**Odkud se bere závislostní image.** `docker build` vezme image `pwe-<profil>` (nebo `pwe-base`)
z místního Dockeru, a když tam není, stáhne ho z registru (dokud jsou balíčky soukromé, musí být Docker
k `ghcr.io` přihlášený). `make images` označuje místní image oběma tagy (`<verze>` i `latest`), takže
nad nimi funguje výchozí `latest` i připnutá verze. Pozor na `latest`: Docker použije místní image
s tímto tagem a sám ho neaktualizuje — novější publikovaný image stáhne
`docker pull ghcr.io/kukam/pwe-<profil>:latest` nebo `docker build --pull …`.

**Kterým builderem se staví.** Místní image vidí jen builder s ovladačem `docker` (sloupec
`DRIVER/ENDPOINT` ve výpisu `docker buildx ls`). Builder typu `docker-container` běží ve vlastním
kontejneru, místní image **nevidí** a základní image vždy stahuje z registru. Který builder se použije:

- **prostý `docker build`** staví builderem aktuálního kontextu Dockeru, tedy s ovladačem `docker` —
  i tehdy, když je v `docker buildx ls` hvězdičkou označen jiný builder. Výjimky: volba `--builder`,
  nastavená proměnná `BUILDX_BUILDER` a alias z dříve spuštěného `docker buildx install` (s ním je
  `docker build` totéž co `docker buildx build`);
- **`docker buildx build`** a `docker buildx bake` staví builderem označeným hvězdičkou. Je-li typu
  `docker-container`, skončí sestavení nad místními image chybou stažení (u `ghcr.io`
  `failed to fetch anonymous token … 403 Forbidden`). Builder s ovladačem `docker` pak vyber
  výslovně; jmenuje se podle kontextu Dockeru — v Docker Desktopu `desktop-linux`, na Linuxu
  zpravidla `default`.

```bash
docker buildx ls                                                   # hvězdička = vybraný builder; ovladač ve sloupci DRIVER/ENDPOINT
docker buildx build --builder desktop-linux --load \
    --build-arg PWE_IMAGE_TAG="$(cat PWE/VERSION)" -t muj-web -f webapps/<web>/Dockerfile .
```

Vícearchitekturní sestavení s `--push` běží zpravidla v builderu `docker-container` (ovladač `docker`
staví více platforem najednou jen s úložištěm image containerd) — pro něj musí být závislostní image
v registru.

- **Připnutí závislostí na verzi.** `PWE_IMAGE_TAG=3.2.0` staví web nad `ghcr.io/kukam/pwe-<profil>:3.2.0`.
  Verzi enginu při startu hlídá `pwe.require_core` v `conf/web.conf`. Tag verze je přepisovatelný
  ([Registr a tagy](#registr-a-tagy)); úplně stejný základ při každém sestavení zaručí jen digest — pak
  v `Dockerfile` webu nahraď řádek `FROM` za `FROM ghcr.io/kukam/pwe-<profil>@sha256:…` (`make check`
  na `FROM` odlišný od šablony upozorní řádkem `WARN`, chyba to není). Výchozí `latest` se hodí pro
  vývoj, ne pro reprodukovatelné sestavení produkčního image.
- **Produkční image stav z čistého checkoutu.** Engine i web se kopírují tak, jak v pracovní kopii jsou —
  včetně necommitnutých změn. Kdo chce do image webu upravený engine, nemusí stavět žádný další image:
  stačí sestavit image webu z pracovní kopie s úpravou.
- **Do image se nedostanou dočasná data ani tajné údaje.** Kořenový `.dockerignore`
  z kontextu vynechává `webapps/*/conf/local.env` (tajné údaje), soukromé klíče, certifikáty a soubory
  `*.env` kdekoli v adresáři webu (`*.pem`, `*.key`, `*.p12`, `*.pfx`, `*.env`, úložiště klíčů `*.jks`
  a `*.keystore` a soukromé klíče SSH `id_rsa`, `id_dsa`, `id_ecdsa`, `id_ed25519`; soukromý klíč
  s jiným názvem by se do image dostal — pojmenuj ho některou z těchto přípon, nebo ho drž mimo adresář webu),
  `webapps/*/conf/database.conf` (symlink podle zapečeného profilu vytvoří `RUN` šablony při
  sestavení), dočasné adresáře webu (`ramdisk`, `log`, `sessions`, `uploadfile`, `temp`), git webu
  (`**/.git`), lokální nastavení editoru (`webapps/*/.vscode`) a testy enginu (`PWE/t`). Do image se tedy
  nedostane heslo z `conf/local.env`, privátní klíč (např. `conf/csob/private.pem` platební brány) ani
  profil, se kterým byl web naposledy spuštěn přes `make run`.
- **Soukromé klíče dostane kontejner až za běhu** — mountem nebo secretem — a cestu k nim přes
  `PWE_CONF_*`. Příklad e-shopu (privátní klíč platební brány,
  [22 — Platební brána ČSOB](22-platebni-brana-csob.md#10-přechod-do-produkce)):

  ```bash
  docker run … -v /srv/secrets/csob/private.pem:/run/secrets/csob_private.pem:ro \
      -e PWE_CONF_csob_private_key=/run/secrets/csob_private.pem registry/muj-web:1.0
  ```

  Bez klíče tam platba v režimu `test`/`production` skončí chybou `error_payment_keys`. Veřejné klíče
  (`*.pub`) v image zůstávají. Vzory rozhodují jen podle přípony — veřejný klíč nebo certifikát
  s příponou `.pem` se do image nedostane také.
- Image webu má zapečené `PWE_CONF_pwe_home` svého webu, `PWE_PROFILE` a z `pwe-base` zděděné
  `PWE_CONF_pwe_core=/PWE/PWE`; `FCGI_SOCKET_PATH` (např. `:7779`,
  [FastCGI socket](#fastcgi-socket)) a časové pásmo (image běží v UTC, viz
  [Časové pásmo](#časové-pásmo)) dodá až nasazení.

#### Dockerfile ze starší šablony

Web založený před verzí 2.2.1 má `Dockerfile` ze šablony, která s dnešními image nepočítá — image by se
buď nesestavil, nebo by neobsahoval engine:

| Šablona | Podle čeho se pozná | Co se stane nad dnešními image |
| --- | --- | --- |
| verze 2.2.0 | dva `FROM` (`FROM …/pwe:${PWE_ENGINE_TAG} AS engine`), `COPY --from=engine`, výchozí `PWE_IMAGE_TAG=master` | image `pwe` ani tag `master` už nevznikají: sestavení skončí chybou stažení, nebo — zůstal-li starý image `pwe` v registru či v místním Dockeru — vznikne image se starým enginem |
| starší (Docker Hub) | `FROM kukam/pwe-base:latest`, vlastní `entrypoint.sh` (`ADD … entrypoint.sh`, `ENTRYPOINT`) | image vznikne nad historickým základem ([Přechod ze starého uspořádání image](#přechod-ze-starého-uspořádání-image)); se základem zaměněným za dnešní `pwe-base` by v něm chyběl engine |

`make check WEB=<web>` na takový `Dockerfile` upozorní (jen varování, kontrolu neshodí) a vyjmenuje
znaky, podle kterých starou šablonu poznal:

```text
WARN Dockerfile je ze stare sablony (2x FROM - image pwe jako zdroj enginu; ARG PWE_ENGINE_TAG; COPY --from=engine; …): … Vygeneruj novy: PWE/tools/new-webapp.pl <web> --db <profil> --dir <docasny adresar> a prevezmi z nej Dockerfile (vlastni upravy prenes rucne)
```

Převod:

```bash
# web stejného názvu a profilu vygeneruj do dočasného adresáře (u webu bez databáze bez --db) …
PWE/tools/new-webapp.pl <web> --db <profil> --dir /tmp/<web>-novy
# … a převezmi z něj jen Dockerfile
cp /tmp/<web>-novy/Dockerfile webapps/<web>/Dockerfile
rm -rf /tmp/<web>-novy
```

Vlastní úpravy (`RUN` s knihovnami, popisky `version`/`source`/`licenses`) přenes ručně, případný
`webapps/<web>/entrypoint.sh` smaž a image webu sestav znovu z kořene repozitáře. `make k8s-image`
`Dockerfile` ze starší šablony odmítne ještě před sestavením (`webapps/<web>/Dockerfile je z drivejsi
sablony (…)`).

### Přechod ze starého uspořádání image

Do 15. 11. 2026 se používaly image z Docker Hubu `kukam/pwe-base:latest` (Ubuntu, všechny knihovny
včetně DB ovladačů a ladicích nástrojů **a engine** v `/PWE/PWE`) a `kukam/pwe-<profil>:latest`
(základ + vzorový web se zapečeným `PWE_CONF_pwe_home`). Toto uspořádání je historické; existující
web a nasazení je potřeba upravit:

| Co | Dřív | Nyní |
| --- | --- | --- |
| `Dockerfile` webu | `FROM kukam/pwe-base:latest` (engine byl v základu) | šablona z oddílu [Image vlastního webu](#image-vlastního-webu): `FROM ghcr.io/kukam/pwe-<profil>:<tag>` (web bez databáze `pwe-base`) + engine zkopírovaný z repozitáře; `ENV PWE_CONF_pwe_core` už v něm není (má ho `pwe-base`). `Dockerfile` vygeneruj znovu ([Dockerfile ze starší šablony](#dockerfile-ze-starší-šablony)) |
| `entrypoint.sh` webu | vlastní kopie (`ADD … entrypoint.sh` a `ENTRYPOINT` v `Dockerfile`) | smazat — image webu vstupní skript dědí ze závislostního image (zdroj `PWE/docker/entrypoint.sh`) |
| knihovna mimo nový základ (`lessc`, `IO::AIO`, překladač, `cpanm`, `curl`, `LWP::UserAgent`, `Data::UUID`, `Data::GUID`, `Crypt::OpenSSL::X509`, DB ovladač v jiném profilu) | byla v `kukam/pwe-base` | přidat do `Dockerfile` webu ([Přidání knihovny](#přidání-knihovny)) |
| image nástrojů | `kukam/pwe-mariadb:latest`, přepis `PWE_TEST_IMAGE=kukam/pwe-…:latest` | `ghcr.io/kukam/pwe-debugger:<verze>`; výběr přes `PWE_IMAGE_TAG` / `PWE_IMAGE_REGISTRY` |
| vlastní compose a CI nad repozitářem | `kukam/pwe-<profil>:latest` | `ghcr.io/kukam/pwe-<profil>:<verze>` nebo `latest` (web bez databáze `pwe-base`) s repozitářem namountovaným do `/PWE`, ladění `ghcr.io/kukam/pwe-debugger:<verze>` |
| nasazení (Kubernetes, produkční compose) | `kukam/pwe-<profil>:latest` nebo image webu nad `kukam/pwe-base` | image vlastního webu sestavený dnešní šablonou |
| VS Code v režimu `run` | `kukam/pwe-base:latest` v `perl.containerArgs` | `ghcr.io/kukam/pwe-debugger:latest` |

Nestačí ve starém `Dockerfile` jen zaměnit základ za `ghcr.io/kukam/pwe-base` nebo `pwe-<profil>`:
dnešní závislostní image engine nenesou a kontejner by skončil chybou
`Can't open perl script "/PWE/PWE/pwe.fcgi"`. Historické
`kukam/pwe-*:latest` na Docker Hubu zůstávají ve starém uspořádání, dokud je něco nepřepíše — pozor na
[zrcadlo](#pipeline-github-actions): je-li zapnuté se jmenným prostorem `kukam`, nahrává dnešní image
pod tagy `<verze>` **a `latest`**, takže historické `kukam/pwe-base:latest` a `kukam/pwe-<profil>:latest`
nahradí závislostní image bez enginu. Staré
místní image `kukam/pwe-*:latest` po přechodu nic nepoužívá a lze je smazat (`docker image rm`).

### Přechod z tagů podle větve

Mezi 15. a 16. 11. 2026 (engine 2.2.0) měly image tag podle větve gitu (`…:master`, `…:pwe.ai`; jen
`pwe` navíc tag verze), engine nesl samostatný image `pwe`, web bez databáze běžel v `pwe-static`
a `Dockerfile` webu měl dva `FROM`. Od verze 2.2.1 platí:

| Co | Dřív (2.2.0) | Nyní (od 2.2.1) |
| --- | --- | --- |
| tagy image | `<větev>`; `pwe` navíc `<verze>`; `latest` neexistoval | každý image právě `<verze>` a `latest`; tagy podle větve neexistují |
| výchozí tag nástrojů (`PWE_IMAGE_TAG` nezadán) | aktuální větev gitu, bez gitu `master` | verze z `PWE/VERSION`, bez závislosti na gitu |
| `PWE_IMAGE_TAG=master …` | image větve `master` | tag `master` už nevzniká → `PWE_IMAGE_TAG=latest …` |
| `docker compose up` bez `PWE_IMAGE_TAG` | tag `master` | tag `latest` |
| image `pwe` (základ + kód enginu) | zdroj enginu pro `Dockerfile` webu (`COPY --from`) | **zrušen** — engine se do image webu kopíruje z repozitáře; nástroje a vývojový stack ho berou z mountu repozitáře |
| image `pwe-static` (základ bez DB ovladače) | běh webu bez databáze | **zrušen** — web bez databáze běží nad `pwe-base`; `make run … PROFILE=static` ho vybere sám, přímé `docker compose` potřebuje `PWE_FCGI_IMAGE=pwe-base` ([Vývojový stack](#vývojový-stack-docker-composeyml)) |
| `pwe-base`, `pwe-mariadb`, `pwe-mysql`, `pwe-postgres`, `pwe-debugger` | závislosti, bez enginu a bez webu | totéž — závislostní image; popisek `version` je prázdný |
| `Dockerfile` webu | `FROM …/pwe:${PWE_ENGINE_TAG} AS engine`, `FROM …/pwe-<profil>:${PWE_IMAGE_TAG}`, `COPY --from=engine`; výchozí `PWE_IMAGE_TAG=master` | jediný `FROM …/pwe-<profil>:${PWE_IMAGE_TAG}` (web bez databáze `pwe-base`), výchozí `latest`, engine `COPY` z kontextu sestavení; `PWE_ENGINE_TAG` zanikl → `Dockerfile` vygeneruj znovu ([Dockerfile ze starší šablony](#dockerfile-ze-starší-šablony)) |
| `make images` | 7 image; tag z větve nebo z `PWE_IMAGE_TAG`; pojistky kolem větve a tagu tvaru verze | 5 závislostních image s tagy `<verze>` a `latest`; `PWE_IMAGE_TAG` se při sestavení nepoužívá; cíle `pwe` a `static` skript odmítne |
| `docker-bake.hcl` | proměnné `TAG` a nepovinná `VERSION` | proměnná `TAG` zanikla, `VERSION` je povinná |
| pipeline Images | publikoval `push` do kterékoli větve | publikuje jen výchozí větev a větve z proměnné repozitáře `PUBLISH_BRANCHES` |
| nasazení v Kubernetes | `make k8s-image` stavěl image `pwe-example-static` / `pwe-example-generic` a nahrával je do `K8S_REGISTRY` | nasazuje se jen image vlastního webu; názvy `pwe-example-*` jsou vyhrazené — `pweImage` ve vlastní kopii values přepiš na název image svého webu ([Kubernetes](#kubernetes)) |
| `pwe_image_branch`, `pwe_image_tag_sanitize` (`images.sh`), `image_tag_sanitize()` (`PWE::ToolEnv`) | převod názvu větve na tag | zrušené; nové `pwe_image_version`, `pwe_image_names`, `pwe_profile_image` (`image_version()`, `image_names()`, `profile_image()`) |

Co udělat s existujícím webem a prostředím:

- **`Dockerfile` webu vygeneruj znovu** — `PWE/tools/new-webapp.pl <web> [--db <profil>] --dir <dočasný
  adresář>` a převezmi z výsledku `Dockerfile`; `make check WEB=<web>` na starou šablonu upozorní
  ([Dockerfile ze starší šablony](#dockerfile-ze-starší-šablony));
- **názvy zrušených image** v prostředí, `.env`, vlastním compose a CI nahraď: `pwe-static` → `pwe-base`,
  `pwe` → `pwe-debugger` (image nástrojů, `PWE_TEST_IMAGE`). Nástroje na zrušený image upozorní samy
  (`image pwe-static byl zrusen: web bez databaze bezi nad pwe-base`);
- **přímé `docker compose` s profilem `static`** doplň o `PWE_FCGI_IMAGE=pwe-base`.

Místní image s tagy podle větve (`ghcr.io/kukam/pwe-*:pwe.ai`, `…:master`) a místní image `pwe`
a `pwe-static` už nic nepoužívá ani neaktualizuje — po `make images` je lze smazat (`docker image rm`).
Běžící vývojový stack je používá do příštího `make run`, který kontejnery vytvoří znovu z image
`<verze>`. Totéž platí pro registr: tagy podle větve ani balíčky `pwe` a `pwe-static` pipeline nemaže,
smaž je ručně v nastavení balíčků.

### Přechod z image vzorových webů

Před verzí 3.2.0 vznikaly vedle závislostních image čtyři image vzorových webů
(`pwe-example-static`, `pwe-example-mariadb`, `pwe-example-mysql`, `pwe-example-postgres` = závislostní
image + engine + vzorový web) a repozitář obsahoval vzorové weby `webapps/example.web`
a `webapps/example-db.web`. Vzorové weby mají vlastní repozitář a jejich image se z repozitáře enginu
nestaví ani nepublikují:

| Co | Dřív | Nyní |
| --- | --- | --- |
| image | 9: pět závislostních a čtyři `pwe-example-*` | 5 závislostních; image webu staví `Dockerfile` webu |
| `make images`, `docker-bake.hcl` | cíle `example-static`, `example-mariadb`, `example-mysql`, `example-postgres`; proměnné `REVISION` a `CREATED` | cíle `example-*` skript odmítne (`Cil … byl zrusen: image webu se stavi Dockerfilem webu …`); proměnné `REVISION` a `CREATED` zanikly |
| `make images-check` | kontroly image vzorových webů | kontroly image webu, který skript sám založí generátorem a sestaví (`web-static`, `web-mariadb`; `--no-web` je vynechá) |
| `pwe_image_names` (`images.sh`), `image_names()` (`PWE::ToolEnv`) | skupiny `deps`, `examples`, `all` | `deps` a `all` — obě vracejí pět závislostních image |
| vstupy pipeline Images | i `LICENSE` a `webapps/example*.web/**` | jen engine, `docker-bake.hcl`, `.dockerignore`, kouřové kontroly a generátor webu |
| vstupní skript image | při startu serveru varoval, že běží vzorový web | varování zaniklo |
| Kubernetes | vzorová nasazení `example-static`, `example-mariadb`, `example-mysql`, `example-postgres` nad hotovými image | jen nasazení vlastního webu; hodnoty vznikají kopií vzoru `kubernetes/values-template-<profil>.yml` ([`kubernetes/README.md`](../kubernetes/README.md#přechod-ze-vzorových-nasazení)) |

Co udělat s existujícím prostředím:

- **nasazení, compose a CI, které braly `ghcr.io/kukam/pwe-example-*`**, převeď na image vlastního webu
  ([Image vlastního webu](#image-vlastního-webu)); balíčky `pwe-example-*` v registru zůstávají
  s posledními publikovanými tagy, nic je už neaktualizuje a pipeline je nemaže;
- **release `pwe-example-*` v clusteru** odinstaluj přímo helmem — postup je v
  [`kubernetes/README.md`](../kubernetes/README.md#přechod-ze-vzorových-nasazení);
- **místní image `pwe-example-*`** už nic nepoužívá, lze je smazat (`docker image rm`).

## Vývojový stack (`docker-compose.yml`)

```bash
make run WEB=<web> PROFILE=mariadb [ARGS=-d]      # = PWE_WEBAPP=<web> COMPOSE_PROFILES=mariadb PWE_FCGI_IMAGE=pwe-mariadb PWE_IMAGE_TAG=<verze> docker compose up
make run WEB=<web> PROFILE=static                 # web bez databáze: služba fcgi běží v pwe-base (PWE_FCGI_IMAGE=pwe-base)
```

| Služba | Co dělá |
| --- | --- |
| `webproxy` (nginx) | port `7778` (jen na `127.0.0.1`); `/assets/` a `/static/` servíruje z disku (nejdřív `webapps/<web>`, pak `PWE/assets`), `/uploadfile/` z volume s nahranými soubory — jako obsah jen obrázky a PDF, ostatní jako přílohu; ostatní předává FastCGI na `pwe-fcgi-1..3:7779`, `/debug.cgi` na debugger. Tělo requestu nejvýš `PWE_MAX_BODY` (výchozí `10m`) |
| `fcgi` ×3 | závislostní image profilu: `pwe-<profil>`, u profilu `static` `pwe-base` (`PWE_FCGI_IMAGE`); engine `perl /PWE/PWE/pwe.fcgi` s `PWE_CONF_pwe_home=/PWE/webapps/<web>`, `PWE_CONF_pwe_core=/PWE/PWE`, `FCGI_SOCKET_PATH=:7779`; repozitář mountován do `/PWE` — image engine ani web neobsahuje, běží pracovní kopie |
| `mariadb` / `mysql` / `postgres` | databáze podle profilu (porty 7776 / 7777 / 7775, jen na `127.0.0.1`), přihlášení `pwe`/`pwe`, DB `pwe` (`docker-compose/docker-compose_<profil>.env`) |
| `debugger` | image `pwe-debugger` (všechny DB ovladače + ladicí nástroje, bez enginu a bez webu), `sleep infinity` — pro VS Code debugger a ruční příkazy; repozitář mountován do `/PWE`. Má `init: true`: `sleep infinity` jako proces č. 1 by na `SIGTERM` nereagoval a `docker compose down` by na kontejner čekal až do vypršení limitu |
| `webapps/<web>/conf/local.env` | volitelný soubor s proměnnými, který načítají služby `fcgi` i `debugger` (`env_file`, `required: false`): SMTP účet, hesla a další `PWE_CONF_*` přepisy mimo git (vzor `conf/local.env.example` v e-shopu); proměnné `PWE_CONF_*` z něj čte i `make cgi` |
| `mailpit` | vývojový SMTP server (port `1025` uvnitř sítě, UI <http://127.0.0.1:8025>): zachytí e-maily z fronty `Services::Email`, když má web `smtp_primary => { host => "mailpit", port => 1025 }` |

**Stack je určený pro vývoj na vlastním stroji.** Databáze i poštovní rozhraní mají známá výchozí
hesla, proto se všechny zveřejněné porty (web `7778`, databáze `7775`–`7777`, Mailpit `8025`) vážou jen
na `127.0.0.1`. Jinou adresu určuje proměnná `PWE_BIND_ADDR` — například `PWE_BIND_ADDR=0.0.0.0 make run …`
zpřístupní stack celé místní síti (zkoušení z telefonu); dělej to jen vědomě a na důvěryhodné síti.
Port FastCGI enginu (`7779`) se nezveřejňuje nikdy — FastCGI nemá autentizaci a kdo se k němu
připojí, může enginu podvrhnout adresu klienta i HTTPS.

Image služeb skládá compose z proměnných prostředí:

| Služba | Image |
| --- | --- |
| `fcgi` | `${PWE_IMAGE_REGISTRY:-ghcr.io/kukam}/${PWE_FCGI_IMAGE:-pwe-${COMPOSE_PROFILES:-mariadb}}:${PWE_IMAGE_TAG:-latest}` |
| `debugger` | `${PWE_IMAGE_REGISTRY:-ghcr.io/kukam}/pwe-debugger:${PWE_IMAGE_TAG:-latest}` |

`PWE_FCGI_IMAGE` je název závislostního image služby `fcgi` bez registru a tagu. Výchozí
`pwe-<COMPOSE_PROFILES>` platí pro databázové profily; **profil `static` vlastní image nemá a běží nad
`pwe-base`**, což compose z názvu profilu odvodit neumí. `make run` (`PWE/tools/run-webapp.sh`)
proměnnou nastavuje sám; **přímé volání `docker compose` s profilem `static` ji potřebuje výslovně** —
bez ní hledá neexistující image `pwe-static`:

```bash
PWE_WEBAPP=mujweb.web COMPOSE_PROFILES=mariadb docker compose up                          # web s databází (webapps/mujweb.web)
PWE_WEBAPP=mujweb.web COMPOSE_PROFILES=static PWE_FCGI_IMAGE=pwe-base docker compose up   # web bez databáze
```

`PWE_WEBAPP` (název adresáře webu ve `webapps/`) je povinná — výchozí web stack nemá a bez ní compose
skončí hláškou `zadej web - PWE_WEBAPP=<adresar ve webapps/>`.

`make run` nastaví sám i registr a tag — tag na verzi enginu z `PWE/VERSION`
([Výběr image v nástrojích](#výběr-image-v-nástrojích)) — a vše vypíše
(`[run-webapp] web=… profil=… registr=ghcr.io/kukam tag=3.2.0 image=pwe-mariadb -> docker compose up --remove-orphans`).
Přímé `docker compose up` bez těchto proměnných použije tag `latest`. Když image této verze nemáš
místně ani v registru (typicky po zvýšení `PWE/VERSION`), sestav je (`make images`) nebo spusť stack
s tagem, který místně máš (`PWE_IMAGE_TAG=<tag>`), případně s `PWE_IMAGE_TAG=latest`.

**Který web běží, určuje compose, ne image.** Závislostní image žádný web ani engine neobsahuje
a nemá zapečené `PWE_CONF_pwe_home` ani `PWE_PROFILE`; služba `fcgi` je nastavuje sama (`working_dir`,
`PWE_CONF_pwe_home=/PWE/webapps/${PWE_WEBAPP}`, `PWE_PROFILE=${COMPOSE_PROFILES}`) a engine i web
dostává mountem repozitáře do `/PWE`. Služby `fcgi` a `debugger`
vlastní `entrypoint` nemají: adresář webu připraví `entrypoint.sh` z image podle `PWE_PROFILE`, který
jim compose předává (symlink `conf/database.conf`, dočasné adresáře).

**Profil musí odpovídat webu.** `make run` odmítne neznámý profil nebo příkaz (`PROFILE=oracle`,
`PROFILE=Mariadb` → `Neznamy profil nebo prikaz '…'`, kód 2) a u příkazů, které vytvářejí kontejnery
(`up`, `run`, `create`), varuje `[run-webapp] POZOR: …`, když web s `conf/mariadb.conf`,
`conf/mysql.conf` nebo `conf/postgres.conf` spouštíš s profilem `static` (poběží bez databáze), nebo
web bez `conf/<profil>.conf` s databázovým profilem (databáze se spustí, web ji nepoužije). Při startu
pak varuje i vstupní skript kontejnerů `fcgi` a `debugger`
(`[entrypoint] VAROVANI: PWE_PROFILE=mariadb, ale conf/mariadb.conf neexistuje …`, resp. — má-li web
v pracovní kopii symlink `conf/database.conf` — `PWE_PROFILE=static, ale conf/database.conf ukazuje na …`);
start to nepřeruší. Web bez databáze spouštěj s `PROFILE=static`.

Po `make images` (nebo jiné změně image) stačí znovu `make run`: compose kontejnery `fcgi` a `debugger`
vytvoří znovu z nového image a nginx si jejich nové adresy zjistí sám
([nginx](#nginx-docker-composedocker-compose_nginxconf)). Zastavení (`make down`, `make restart`,
`Ctrl+C`) posílá procesům `fcgi` signál `SIGTERM`: rozpracovaný request doběhne a proces skončí
s kódem 0 ([Ukončení procesu](#ukončení-procesu-sigterm)).

Proměnné pro engine jsou v `docker-compose/docker-compose_common.env` (`FCGI_SOCKET_PATH`,
`PWE_CONF_log_loglevel=3`, …) a `docker-compose/docker-compose_<profil>.env` (přístup k DB přes
`PWE_CONF_dbi_db1_*`). **Nastavení webu stack nepřepisuje**: `pwe.assets_dir`, `pwe.assets_browse_dir`,
`pwe.upload_dir`, `pwe.opts_dir` i `pwe.save_opt_to` platí z `conf/web.conf`, stejně jako v image webu
a v `make cgi` (do verze 2.2.2 je `docker-compose_common.env` přepisoval). Vlastní přepisy patří do
`webapps/<web>/conf/local.env` — třeba `PWE_CONF_pwe_development=1` pro vývojový režim,
`PWE_CONF_http_base_url=http://127.0.0.1:7778` pro odkazy v e-mailech a nastavení SMTP pro Mailpit
([08](08-sluzby.md#úložiště-fronty)). Soubor se čte při vytvoření kontejneru (po změně znovu
`make run`, ne `make restart`) a proměnné `PWE_CONF_*` z něj bere i `make cgi`. Pojmenované
volumes se mountují na `uploadfile/` a `sessions/` webu; web, který má `pwe.upload_dir` nebo
`pwe.opts_dir` jinde, zapisuje do pracovní kopie. Volumes jsou pojmenované podle webu (`pwe_mariadb_<web>`,
`pwe_uploadfile_<web>`, `pwe_sessions_<web>`), takže přepnutí na jiný web nesdílí data;
`make down … ARGS=-v` je smaže.

**Profily `mysql` a `postgres`.** Databáze běží z plovoucích image `mysql:latest` a `postgres:latest`
(při ověření 2026-11-15 MySQL 26.10 a PostgreSQL 18.7; `mariadb:latest` = MariaDB 13.0).

- **MySQL:** účet `pwe` má výchozí plugin `caching_sha2_password`; engine se po odmítnutí nešifrovaného
  přihlášení připojí přes TLS sám ([09 — Šifrované spojení a volby DSN](09-databaze-a-entity.md#šifrované-spojení-a-volby-dsn-dsn_options)),
  v `conf/mysql.conf` není potřeba nic měnit.
- **PostgreSQL:** volume `pwe_postgres_<web>` je namountovaný na `/var/lib/postgresql` (image 18+ ukládá data do
  `/var/lib/postgresql/<major>/docker`). Až `postgres:latest` přejde na další hlavní verzi, kontejner se s daty
  starší verze nespustí (hláška `Error: in 18+, these Docker images are configured…` v `docker logs`) — vývojovou
  databázi založ znovu (`make down WEB=<web> PROFILE=postgres ARGS=-v`, schéma při dalším `make run` vytvoří
  migrace), nebo data převeď (`pg_upgrade`). Při připnutí na `postgres:17` a starší vrať mount na
  `/var/lib/postgresql/data`.
- **Pořadí startu:** compose na databázi nečeká (žádný `healthcheck` ani `depends_on`). Engine zkouší připojení
  `trayconnect`-krát po 1 s (`PWE_CONF_dbi_db1_trayconnect=10` v `docker-compose/docker-compose_common.env`);
  mezitím je v logu `[E] … Connect to <driver> dbid:db1 connect_status:0 error:… Can't connect to MySQL server…`
  (u PostgreSQL `… Connection refused`). Migraci schématu provede jen jeden ze tří procesů `fcgi`, ostatní na něj
  počkají — v logu `[I] … Dbversion: migraci databaze dbid:db1 provadi jiny proces, cekam na zamek spojeni (…)`
  ([Migrace schématu při startu](#migrace-schématu-při-startu)). Obojí je při startu v pořádku. První start MySQL
  (zakládání datového adresáře, zhruba 8 s) se do limitu vejde těsně; trvá-li déle, proces `fcgi` skončí
  (`Unable connect to db1, poolid 0 bye...`), Docker ho restartuje (`restart: unless-stopped`) a napodruhé se
  připojí. Další starty nad existujícím volume znamenají zpravidla jeden neúspěšný pokus.

## nginx (`docker-compose/docker-compose_nginx.conf`)

Konfigurace je šablona expandovaná bashem při startu kontejneru (`${PWE_WEBAPP}` doplní
název webu, `${PWE_MAX_BODY}` limit těla requestu a `${PWE_START_TIME}` čas startu nginx). Protože ji
bash rozbaluje uvnitř dvojitých uvozovek, píšou se proměnné nginx jako `\$uri` a **dvojité uvozovky
jako `\"`** — neescapovaná uvozovka konfiguraci poškodí (hlídá to `PWE/t/29-tools-security.t`).
Podstatné části:

```nginx
map \$uri \$pwe_upload_disposition {            # nahrané soubory: obrázky zobrazit, ostatní stáhnout
    default                                  attachment;
    ~*\.(?:png|jpe?g|gif|webp|avif)\$        '';
}

server {
  listen 80;
  server_tokens off;
  client_max_body_size ${PWE_MAX_BODY};         # stejné nebo větší než pwe.cgi_maxfilesize webu

  location ~ /\.(?!well-known/) { return 404; } # .git, .htaccess, .env se neservírují odnikud

  location ^~ /uploadfile/ {                    # nahrané soubory = cizí obsah na původu webu
      root /PWE/webapps/${PWE_WEBAPP};
      location ~ /\. { return 404; }
      types { image/png png; image/jpeg jpg jpeg; image/gif gif; image/webp webp; image/avif avif; application/pdf pdf; }
      default_type application/octet-stream;    # html, svg, xml, js... nikdy jako aktivní obsah
      add_header X-Content-Type-Options nosniff always;
      add_header Content-Security-Policy \"default-src 'none'; sandbox\" always;
      add_header Content-Disposition \$pwe_upload_disposition always;
      try_files \$uri =404;
      expires 7d;
  }

  location ~ ^/(assets|static)/ {               # statika přímo z disku: web, pak engine
      root /PWE/webapps/${PWE_WEBAPP};
      try_files \$uri @core_assets;
      add_header X-Content-Type-Options nosniff always;
      expires 7d;
  }
  location @core_assets { root /PWE/PWE; add_header X-Content-Type-Options nosniff always; expires 7d; }

  location /debug.cgi {                         # ladění ve VS Code: do kontejneru debugger
      fastcgi_pass pwe_balancer_debug;
      include fastcgi_params;
      fastcgi_param SCRIPT_FILENAME \$fastcgi_script_name;
      fastcgi_param APACHE_START_TIME ${PWE_START_TIME};
      fastcgi_param HTTP_PROXY '';
  }
  location / {                                  # vše ostatní do enginu
      fastcgi_pass pwe_balancer;
      include fastcgi_params;
      fastcgi_param SCRIPT_FILENAME \$fastcgi_script_name;
      fastcgi_param APACHE_START_TIME ${PWE_START_TIME};   # proměnná šablon start_time (site.css?v=…)
      fastcgi_param HTTP_PROXY '';              # hlavička Proxy: od klienta se enginu nepředává
  }
}

resolver 127.0.0.11 valid=5s ipv6=off;          # vestavěné DNS Dockeru
upstream pwe_balancer {
    zone pwe_balancer 64k;
    least_conn;                                 # jeden proces = jeden request: posílat volnému procesu
    server pwe-fcgi-1:7779 max_fails=0 resolve;
    server pwe-fcgi-2:7779 max_fails=0 resolve;
    server pwe-fcgi-3:7779 max_fails=0 resolve;
}
upstream pwe_balancer_debug {
    zone pwe_balancer_debug 64k;
    server pwe-debugger-1:7779 resolve;
}
```

**`SCRIPT_FILENAME` je cesta z URL**, ne cesta na disku (`/`, `/pwe.fcgi`, `/assets/…`): engine podle
ní rozhoduje, jestli jde o stránku, nebo o statický soubor.

**Nahrané soubory (`/uploadfile/`).** Soubor, který nahrál návštěvník, je cizí obsah servírovaný ze
stejného původu jako web. Kdyby ho webserver poslal jako `text/html` nebo `image/svg+xml`, spustil by
se v prohlížeči jeho skript s právy webu (uložené XSS) — do verze 2.2.2 to dodaná konfigurace
dělala. Proto má `/uploadfile/` vlastní lokaci: typ dostanou jen pasivní formáty (obrázky, PDF), vše
ostatní je `application/octet-stream` a stahuje se jako příloha (`Content-Disposition: attachment`),
prohlížeč typ nehádá (`nosniff`) a případný dokument nic nespustí (`Content-Security-Policy … sandbox`).
**Totéž nastav v každém webserveru, který nahrané soubory vydává** (produkční nginx, Ingress,
Apache); nginx ve vzorech hodnot pro Kubernetes (`kubernetes/values-template-*.yml`) má stejnou
lokaci. Vedle toho omez typy už při ukládání (`saveUploadFile` s volbou `ext`,
[13 — Cookbook](13-cookbook.md#2-upload-souboru)). Když nahrané soubory vydává engine sám
(`systemPage`, adresář v `pwe.assets_dir`), posílá soubory s aktivním obsahem (HTML, SVG, XML,
JavaScript) z adresáře `pwe.assets_untrusted_dir` (výchozí `pwe.upload_dir`) jen ke stažení
a s hlavičkou `nosniff`.

**Co šablona vývojového stacku nemá a produkce potřebuje:** `server_name` (a výchozí server, který
cizí `Host` odmítne: `server { listen 80 default_server; return 444; }`), `fastcgi_param HTTPS on` za
proxy ukončující TLS ([HTTPS za proxy](#https-za-proxy)), `fastcgi_param TZ`
([Časové pásmo](#časové-pásmo)) a `client_max_body_size`
rovný `pwe.cgi_maxfilesize` webu — ne větší, než web potřebuje: engine tělo requestu načte celé ještě
před kontrolou práv. Bezpečnostní hlavičky dynamických odpovědí (stránek) posílá engine
(`http.security_headers`), ne tato konfigurace; nginx je přidává jen k souborům, které vydává sám.
Hlavičky `Content-Security-Policy` (`http.csp`) a `Strict-Transport-Security` (`http.hsts`, jen přes
HTTPS) posílá engine k dynamickým odpovědím, když jsou klíče nastavené
([11](11-uzivatele-a-prava.md#content-security-policy-a-hsts)); k souborům, které nginx vydává sám, je
přidej v této konfiguraci. Chceš-li v logu enginu stejné id requestu jako
v logu webserveru, předej ho hlavičkou `X-Request-Id` (`fastcgi_param HTTP_X_REQUEST_ID $request_id;`
— v šabloně bashe `\$request_id`); bez ní si engine id vygeneruje sám
([16 — Log](16-nastroje.md#log)). S `http.request_id_header => 1` ho engine vrací v hlavičce odpovědi
`X-Request-Id`. Pro sběr logů (Loki, Elasticsearch) přepni `log.format` na `json` — jeden objekt na
řádek se stavem a dobou každého requestu ([16 — Log ve formátu JSON](16-nastroje.md#log-ve-formátu-json)).

`@core_assets` je jen název nginx location („statika z kořene enginu“); její `root /PWE/PWE` je adresář
enginu v kontejneru, takže `/assets/…` se čte z `PWE/assets/` repozitáře (compose ho do `webproxy`
mountuje jako `/PWE/PWE/assets`).

**Adresy kontejnerů sleduje nginx průběžně.** Bez parametru `resolve` si nginx názvy `pwe-fcgi-N`
a `pwe-debugger-1` přeloží na IP adresy jen jednou při svém startu. Když compose kontejnery `fcgi`
nebo `debugger` vytvoří znovu (`make run` po `make images`, změna image nebo konfigurace služby),
dostanou jiné adresy — nginx pak posílal requesty na staré a `/debug.cgi` mohlo skončit u běžného
procesu `fcgi` místo u debuggeru. Proto mají upstreamy `resolve` se sdílenou zónou (`zone`)
a konfigurace `resolver 127.0.0.11` (DNS Dockeru, platnost odpovědi 5 s): nginx změnu adresy zachytí
do několika sekund bez restartu. Parametr `resolve` vyžaduje `zone` a `resolver` a v open-source
nginx je od verze 1.27.3 (compose používá `nginx:latest`).

Engine bere IP klienta výhradně z `REMOTE_ADDR` (`Libs::User::getIP`; `X-Forwarded-For` se nečte, protože
ji může podvrhnout klient). Běží-li nginx za další proxy, load balancerem nebo CDN, nastav mu skutečnou
adresu klienta modulem real_ip, jinak mají všichni klienti IP proxy a logika postavená na IP (limit
počtu pokusů služby `Throttle`, zámek přihlášení, logy) se rozbije — limit by platil pro všechny
návštěvníky dohromady:

```nginx
set_real_ip_from 10.0.0.0/8;          # adresy důvěryhodné proxy / LB
real_ip_header   X-Forwarded-For;
real_ip_recursive on;
```

V produkci nahraď `pwe-fcgi-N:7779` adresami svých procesů (nebo `unix:/cesta/pwe.sock`
s `FCGI_SOCKET_PATH=/cesta/pwe.sock`) a `root` cestami k webu a enginu. S pevnými IP adresami nebo
unix socketem `resolve`, `zone` ani `resolver` potřeba nejsou (`127.0.0.11` existuje jen v sítích
Dockeru — jinde uveď vlastní DNS). Běží-li nginx na stejném stroji (nebo ve stejném podu) jako engine,
nech engine poslouchat jen na loopbacku (`FCGI_SOCKET_PATH=127.0.0.1:7779`); k unix socketu se nginx
připojí jen tehdy, když do něj smí zapisovat — výchozí práva jsou 0770, viz
[FastCGI socket](#fastcgi-socket).

**`fastcgi_keep_conn on` nezapínej** (v dodané konfiguraci je zakomentované). Jeden proces enginu
obsluhuje jedno spojení: spojení, které si drží jeden worker nginx, blokuje proces pro ostatní
workery a jejich requesty čekají až do vypršení limitu. Při ukončování procesu navíc knihovna FastCGI
request, na který čeká na drženém spojení, neobslouží ([Ukončení procesu](#ukončení-procesu-sigterm)).

S touto konfigurací nginx nikdy neservíruje `.pm`, `.conf`, `.tmpl` — ty leží mimo
`assets/`, `static/` a `uploadfile/` — ani soubory začínající tečkou. Bez ní servíruje statiku engine
(`systemPage`, pomalejší, ale funkční).

### Soubory přes `X-Accel-Redirect`

`$WEB->sendFile` čte soubor v procesu enginu — po dobu stahování je proces obsazený. S klíčem
`pwe.accel_prefix` engine jen zkontroluje práva a cestu a pošle hlavičku `X-Accel-Redirect`; soubor
(včetně rozsahů a podmíněných requestů) vydá nginx:

```perl
pwe => { accel_prefix => "/chranene/" },        # conf/web.conf
```

```nginx
location /chranene/ {
    internal;                                   # jen pro presmerovani z enginu, z internetu 404
    alias /PWE/webapps/mujweb.web/;             # koren webu - cesta v hlavicce je od nej
}
```

Hlavička nese cestu od kořene webu (`/chranene/uploadfile/faktury/7.pdf`), `Content-Type`,
`Content-Disposition` a `Cache-Control` zůstávají z odpovědi enginu. nginx musí soubory vidět na stejné
cestě — v kontejnerech jako společný svazek. Soubor z `pwe.sendfile_roots` mimo adresář webu posílá
engine dál sám. Klíč nenastavuj tam, kde před enginem nginx s touto `location` není (Apache, `make cgi`):
klient by dostal prázdnou odpověď.

## Apache

Apache s `mod_proxy_fcgi` předává requesty na socket enginu. **Doporučené nastavení zrcadlí nginx**:
ve virtuálním hostu zveřejni jen `/assets/`, `/static/` a `/uploadfile/` (a `favicon.ico`,
`robots.txt`) a vše ostatní předej enginu — adresář webu jako celek do prostoru URL nepatří. Enginu
musí přijít `SCRIPT_FILENAME` jako cesta z URL (`/`, `/pwe.fcgi`), ne cesta na disku.

Pro případ, že adresář webu přesto dostupný je (`DocumentRoot`, `Alias`), vytváří generátor ve webu
`.htaccess` jako **druhou linii ochrany**. Je to seznam povolených cest, ne zakázaných přípon — co
v něm není, Apache nevydá (dřívější seznam přípon propouštěl `conf/local.env`, `.git/`, `log/<ovladač>`,
soukromé klíče i `vars`):

```apache
RewriteEngine On
# soubory a adresare zacinajici teckou (.git, .htaccess, .env) - krome .well-known (ACME)
RewriteRule (^|/)\.(?!well-known/) - [F,L]
# cokoli mimo povolene cesty (prazdna cesta = koren webu, pwe.fcgi = puvodni rezim se symlinkem na engine)
RewriteRule !^(?:(?:assets|static|uploadfile|\.well-known)/|favicon\.ico$|robots\.txt$|pwe\.fcgi$|$) - [F,L]

<IfModule mod_headers.c>
    Header always set X-Content-Type-Options "nosniff"
    …
</IfModule>
```

Vyžaduje `mod_rewrite` a `AllowOverride FileInfo`; bez `mod_rewrite` Apache odpoví 500 (nic nevydá),
s `AllowOverride None` se ale soubor nepoužije vůbec — proto na něj nespoléhej jako na jedinou
ochranu. Nahrané soubory (`/uploadfile/`) nech i pod Apachem posílat jako přílohu s `nosniff`, viz
[nginx](#nginx-docker-composedocker-compose_nginxconf). Pravidla jsou ověřená testy jako regulární
výrazy (`PWE/t/29-tools-security.t`), **na běžícím Apachi ověřená nejsou**. Web založený starší verzí
generátoru má `.htaccess` se seznamem přípon — nahraď ho výstupem generátoru (stejný postup jako
u `Dockerfile`: `PWE/tools/new-webapp.pl <web> --dir <dočasný adresář>`).

Nadřazený `webapps/.htaccess` v repozitáři je `Deny from all`.

### Hezké adresy a webserver

[Hezké adresy](04-stranky.md#hezké-adresy-httproutes) (`http.routes`) potřebují, aby webserver předal
enginu i adresu, která není souborem ani `pwe.fcgi`:

- **nginx** z dodané konfigurace to dělá (`location /` → engine, `SCRIPT_FILENAME` = cesta z URL) —
  beze změny. Totéž platí pro nasazení v Kubernetes podle vzorů hodnot.
- **Apache s doporučeným nastavením** (vše mimo `/assets/`, `/static/`, `/uploadfile/` jde enginu
  a `SCRIPT_FILENAME` je cesta z URL) — beze změny.
- **Apache, který adresy přepisuje na skript** (`RewriteRule ^ /pwe.fcgi [L]`): engine cestu přečte
  z `REQUEST_URI`. Vygenerovaný `.htaccess` ale jiné cesty než povolené odmítá (403) — hezké adresy
  do něj doplň pravidlem před poslední `RewriteRule` (např.
  `RewriteRule ^(?:clanek|kategorie|kontakt)(?:/|$) pwe.fcgi [L]`). **Na běžícím Apachi ověřeno není.**

Soubor na disku má před cestou z `http.routes` přednost: `static/robots.txt` nebo `robots.txt` v kořeni
webu, který webserver vydává sám, cestu `/robots.txt` z tabulky zastíní.

## Proměnné prostředí

Proměnné kontejneru (čte je engine a `entrypoint.sh`):

| Proměnná | Význam |
| --- | --- |
| `PWE_CONF_pwe_home` | adresář webu (povinné, když web neleží v adresáři enginu); zapečenou ji má jen image webu, spolu s `PWE_PROFILE`; závislostní image ji nemají, ve vývojovém stacku ji nastavuje compose |
| `PWE_CONF_pwe_core` | kořen enginu (`pwe.core`) = adresář `PWE/` s `pwe.fcgi`; výchozí je adresář skriptu `pwe.fcgi`; `pwe-base` a všechny image z něj mají zapečeno `/PWE/PWE` |
| `PWE_CONF_<sekce>_<klic>` | přepis klíče `web.conf` (`PWE_CONF_pwe_development=0`, `PWE_CONF_log_loglevel=1`, `PWE_CONF_web_admin_password_hash=…`). Klíč s polem bere položky oddělené čárkou (`PWE_CONF_http_languages=CZE,EN`), klíč s hashem se nepřepisuje; u přepínačů piš `0`/`1` — řetězec `false` je v Perlu pravdivý (přísně čte engine jen `pwe.development` a `pwe.maintenance`). Podrobně [03](03-struktura-webu.md#confwebconf) |
| `PWE_CONF_<sekce>_<klic>_FILE` | cesta k souboru, jehož obsah (bez koncového řádku) se stane hodnotou klíče — pro Docker secrets a svazky `Secret` v Kubernetes (`PWE_CONF_dbi_db1_password_FILE=/run/secrets/db_password`). Nečitelný soubor ukončí start chybou; proměnná bez přípony má přednost |
| `PWE_CONF_dbi_<dbid>_<klic>` | přepis připojení k DB (`PWE_CONF_dbi_db1_host`, `_login`, `_password`, `_database`) a dalších klíčů databáze (`_trayconnect`, `_dbversion_session_lock`, …) |
| `FCGI_SOCKET_PATH` | kde engine poslouchá: `:7779` (TCP, všechna rozhraní), `127.0.0.1:7779` (TCP, jen dané rozhraní) nebo cesta k unix socketu; bez ní engine obslouží jeden request a skončí (CGI/cron režim); v žádném image zapečená není ([FastCGI socket](#fastcgi-socket)) |
| `FCGI_SOCKET_PERM` | práva unix socketu zapsaná **osmičkově** (`0660`, `660`, `0777`), výchozí `0770`; u adresy TCP se nepoužívá |
| `FCGI_LISTEN_QUEUE` | délka fronty čekajících spojení (výchozí 100) |
| `FCGI_DAEMONIZE` | odpojit od terminálu (mimo kontejnery) |
| `PWE_PROFILE` | pro `entrypoint.sh`: `mariadb`, `mysql` nebo `postgres` = který `conf/<profil>.conf` nalinkovat jako `conf/database.conf`; se `static` nebo bez ní se `conf/database.conf` nemění, neznámá hodnota vypíše varování ([Co je v `pwe-base`](#co-je-v-pwe-base)). Image webu ji má zapečenou (profil, pro který byl sestaven), službám `fcgi` a `debugger` ji předává compose |
| `TZ` | časové pásmo (např. `Europe/Prague`), ale jen pro start enginu — pro požadavky ho musí předat webserver (`fastcgi_param TZ`) nebo nastavit `/etc/localtime`, viz [Časové pásmo](#časové-pásmo). Databáze pásem (`tzdata`) je ve všech image |

Přepíše se jen klíč, který v konfiguraci existuje — tajné hodnoty (hesla DB, admin heslo, SMTP)
patří do prostředí/secretů, ne do souborů v gitu. Klíče, bez kterých web nesmí běžet, vyjmenuj
v `pwe.require_conf` (`["dbi.db1.password", "web.api_key"]`): když po nasazení chybí proměnná nebo
secret, engine skončí hned při startu s názvy klíčů i proměnných v logu a kontejner se nespustí —
místo webu, který běží a padá až na prvním requestu, který hodnotu potřebuje.

```yaml
# docker compose: heslo ze secretu, ne z proměnné
services:
  fcgi:
    environment:
      PWE_CONF_dbi_db1_password_FILE: /run/secrets/db_password
    secrets: [db_password]
secrets:
  db_password:
    file: ./secrets/db_password.txt
```

Proměnné hostitele (výběr image pro nástroje, compose a sestavení; podrobně
[Výběr image v nástrojích](#výběr-image-v-nástrojích)):

| Proměnná | Význam |
| --- | --- |
| `PWE_IMAGE_REGISTRY` | registr image, výchozí `ghcr.io/kukam` |
| `PWE_IMAGE_TAG` | tag image; nástroje bez ní berou verzi enginu z `PWE/VERSION`, compose `latest`; při `make images` se nepoužívá |
| `PWE_TEST_IMAGE` | celý název image pro nástroje (`make test`, `compile`, `check`, `cgi`, …); výchozí `<registr>/pwe-debugger:<tag>` |
| `PWE_IMAGE_REGISTRIES`, `PWE_IMAGE_SOURCE` | jen pro `make images`: seznam registrů pro publikaci do více najednou a adresa repozitáře do popisku `source` ([Lokální sestavení](#lokální-sestavení)) |
| `PWE_WEBAPP`, `COMPOSE_PROFILES` | web a profil pro `docker compose` (nastavuje `make run`) |
| `PWE_BIND_ADDR` | adresa hostitele, na kterou vývojový stack váže zveřejněné porty (web, databáze, Mailpit); výchozí `127.0.0.1`, `0.0.0.0` = všechna rozhraní ([Vývojový stack](#vývojový-stack-docker-composeyml)) |
| `PWE_MAX_BODY` | největší tělo requestu, které nginx vývojového stacku pustí k enginu (`client_max_body_size`), výchozí `10m`; vlastní limit webu je `pwe.cgi_maxfilesize` |
| `WEBSERVER_PUB_PORT`, `DATABASE_PUB_PORT`, `MAILPIT_PUB_PORT` | čísla zveřejněných portů vývojového stacku (výchozí `7778`, `7775`–`7777` podle profilu, `8025`) |
| `PWE_FCGI_IMAGE` | název závislostního image služby `fcgi` bez registru a tagu; výchozí `pwe-<COMPOSE_PROFILES>`, pro profil `static` musí být `pwe-base` (`make run` ho nastavuje sám, přímé `docker compose` ne — [Vývojový stack](#vývojový-stack-docker-composeyml)) |
| `PWE_TEST_LOCK_WAIT` | jak dlouho (sekundy, výchozí 600, `0` = vůbec) má `make test` čekat, když nad stejnou pracovní kopií už běží jiný běh testů ([18 — Testy](18-testy.md#testy-enginu)) |
| `KUBE_CONTEXT`, `K8S_*` | nasazení do Kubernetes (`make k8s-*`, [Kubernetes](#kubernetes)) |

## Běh procesu enginu

Jak proces `pwe.fcgi` naslouchá, jak startuje nad databází a jak se ukončuje. Popis platí pro engine
od verze 2.2.1; co se proti starším verzím změnilo a co má udělat provozovatel, shrnuje
[Přechod na verzi 2.2.1](#přechod-na-verzi-221).

### FastCGI socket

Kde engine poslouchá, určuje `FCGI_SOCKET_PATH`. Socket otevírá až **po startu** — po připojení
k databázi a po migracích schématu; do té doby jsou spojení odmítána (s tím počítá `startupProbe`
ve vzorech hodnot pro Kubernetes).

| Hodnota | Kde engine poslouchá |
| --- | --- |
| `:7779` | TCP port 7779 na všech rozhraních (`*:7779` je totéž) |
| `127.0.0.1:7779` | TCP port 7779 jen na daném rozhraní — číslo IPv4, nebo jméno s jedinou adresou |
| `/run/pwe/web.sock` | unix socket (starý soubor na téže cestě se před otevřením smaže) |
| *(nenastavena)* | žádný socket: engine obslouží jeden request z prostředí a skončí (režim CGI); spustí-li ho webserver nebo správce procesů FastCGI s naslouchajícím socketem na deskriptoru 0, obsluhuje requesty z něj |

- **Adresa `host:port`** funguje od verze 2.2.1. Starší engine uměl jen `:7779` a cestu k unix socketu
  — s `127.0.0.1:7779` skončil při startu chybou `Couldn't chmod(127.0.0.1:7779)`.
- Tvar hodnoty rozlišuje knihovna FastCGI: když za **první** dvojtečkou následuje nenulové číslo portu,
  jde o adresu TCP, jinak o cestu k unix socketu. Jméno hosta musí mít jedinou adresu — `localhost`
  v kontejneru zpravidla neprojde (`Cannot resolve host name …`), piš IP adresu. Obsazený port hlásí
  knihovna (`bind/listen: Address already in use`) a proces skončí.
- **Engine za webserverem na stejném stroji nebo ve stejném podu** nech poslouchat jen na loopbacku
  (`127.0.0.1:7779`): port pak není dostupný odjinud a nikdo nemůže obejít webserver a podvrhnout
  enginu adresu klienta nebo HTTPS. Tak to mají vzory hodnot pro Kubernetes. Ve vývojovém stacku
  běží nginx v jiném kontejneru, proto tam zůstává `:7779`.
- Úspěšné otevření zapíše do logu (úroveň info) `FastCGI socket :7779: adresa TCP`, resp.
  `FastCGI socket /run/pwe/web.sock: unix socket s pravy 0770`.

**Práva unix socketu.** K unix socketu se smí připojit ten, kdo do něj smí zapisovat. Výchozí práva
jsou **0770** — vlastník a skupina procesu enginu; jiná nastaví `FCGI_SOCKET_PERM` zapsaná osmičkově
(`0660`, `660`, `0777`). Jiná hodnota než tři až čtyři osmičkové číslice ukončí start chybou
`FCGI_SOCKET_PERM='…' neni osmickovy zapis prav unix socketu (napr. 0660 nebo 0777)`.

> **Proměnnou `FCGI_SOCKET_PERM` jsi nastavoval už dřív?** Do verze 2.2.0 ji četla knihovna
> `CGI::Fast` jako **desítkové** číslo, takže fungující hodnoty byly `432` (= 0660), `438` (= 0666)
> nebo `511` (= 0777). Od 2.2.1 se čte osmičkově: přepiš ji na `0660`, `0666`, `0777`. Hodnotu
> s číslicí 8 nebo 9 (`438`) engine při startu odmítne; `432` nebo `511` jsou ale platný osmičkový
> zápis a daly by jiná práva (0432, 0511) — skutečná práva socketu proto po aktualizaci zkontroluj
> v logu (`FastCGI socket …: unix socket s pravy …`).

> **Změna proti verzím do 2.2.0.** Engine měl dostat práva 0770, kvůli chybě se ale hodnota četla
> desítkově a socket vznikal s právy **1402**: vlastník směl jen číst, skupina nic a zapisovat — tedy
> připojit se — směli „ostatní“. Od 2.2.1 má socket skutečných 0770. **Nasazení, kde webserver běží
> pod jiným uživatelem než engine a není ve skupině jeho procesu** (typicky engine jako `root`
> a nginx jako `www-data` nebo `nginx`), se po aktualizaci k socketu nepřipojí — nginx hlásí
> `connect() to unix:… failed (13: Permission denied)` a vrací 502. Řešení (jedno z nich):
>
> - dej webserver a engine do společné skupiny (uživatele webserveru přidej do skupiny procesu
>   enginu, nebo engine spouštěj se skupinou webserveru — v `systemd` `Group=www-data`) a nech
>   výchozí 0770, případně `FCGI_SOCKET_PERM=0660`;
> - nastav `FCGI_SOCKET_PERM=0666` — připojit se pak smí kdokoli, kdo se dostane do adresáře
>   socketu; přístup omez právy toho adresáře;
> - přejdi na TCP na loopbacku: `FCGI_SOCKET_PATH=127.0.0.1:7779`.

### Sondy (`/healthz`)

Engine od verze 3.0.0 odpovídá na adrese z `pwe.health_path` (výchozí `/healthz`; prázdná hodnota
endpoint vypíná) krátkou textovou odpovědí bez session, bez cookie a bez volání služeb a stránek
(metodou `GET` i `HEAD` — ta je bez těla):

| Stav | Odpověď | Kdy |
| --- | --- | --- |
| v pořádku | `200`, tělo `ok` | proces obsluhuje requesty a projde ping **každého otevřeného** spojení poolu každé databáze — spojení 0 vždy, další až od chvíle, kdy je entity poprvé potřebovaly (web bez databáze: vždy) |
| nedostupné | `503`, tělo `unavailable` | některé databázové spojení neodpovídá; v logu `[E]` |

V režimu [údržby](#údržba-webu) sonda odpovídá stejně jako jindy (při běžící databázi 200).

Rozhoduje cesta v `SCRIPT_FILENAME` (tak ji předává dodaná konfigurace nginx: `/healthz` jde do
enginu jako každá jiná adresa), nebo cesta v `REQUEST_URI`, když je skriptem `pwe.fcgi`. Sonda tedy
ověřuje **webserver i engine i databázi** — hodí se pro load balancer a pro kontrolu po nasazení
(`curl -fsS http://127.0.0.1:7778/healthz`).

V nasazení podle vzorů hodnot pro Kubernetes odpovídá na `/healthz` **nginx podu sám**
(`location = /healthz { return 200 "ok\n"; }`) — je to sonda kontejneru `nginx`, k enginu se
nedostane; kontejner `fcgi` má sondy `exec` na port 7779 (viz [Kubernetes](#kubernetes)). Kdo chce
sondou podu ověřovat i engine a databázi, lokaci `/healthz` z konfigurace nginx vypustí. Počítej
s tím, že sonda obsadí proces enginu stejně jako každý jiný request (jeden proces = jeden request).

### Údržba webu

V režimu údržby odpoví engine na každou stránku **503** s hlavičkou `Retry-After` a šablonou
`templates/Maintenance.html` — bez session, služeb a databáze, takže web jde odstavit i tehdy, když
databáze neběží nebo se právě obnovuje ze zálohy. Statické soubory se vydávají dál (stránka údržby
má styly), akce s atributem `json` dostane `{"error":{"status":503,"reason":"maintenance",…}}`
a sonda `/healthz` odpovídá 200 (proces žije; orchestrátor ho kvůli údržbě nerestartuje a load
balancer ho nevyřadí — návštěvník má dostat stránku údržby, ne chybu proxy).

| Jak | Kdy se projeví | K čemu |
| --- | --- | --- |
| soubor příznaku `ramdisk/maintenance` (`pwe.maintenance_file`) | hned, engine se ptá při každém requestu | krátká odstávka běžícího webu: `make maintenance WEB=<web> ARGS=on`, v kontejneru `touch ramdisk/maintenance` |
| `pwe.maintenance => 1` / `PWE_CONF_pwe_maintenance=1` | po startu enginu | odstávka řízená nasazením (proměnná v compose, ve values pro Kubernetes) |

```bash
make maintenance WEB=mujweb.web ARGS=on          # zapnout
make maintenance WEB=mujweb.web ARGS='on 900'    # zapnout, Retry-After 900 s
make maintenance WEB=mujweb.web ARGS=status
make maintenance WEB=mujweb.web ARGS=off         # vypnout
```

Skript `PWE/tools/maintenance.sh` jen zakládá a maže soubor `webapps/<web>/ramdisk/maintenance`
v pracovní kopii — funguje tedy pro vývojový stack, kde je web namountovaný. V kontejneru z image
webu soubor založ přímo (`docker exec <kontejner> sh -c 'echo 900 > ramdisk/maintenance'`,
`kubectl --context <kontext> exec …`); obsah souboru je volitelně počet sekund pro `Retry-After`,
jinak platí `pwe.maintenance_retry` (300).

- **Soubor příznaku patří jednomu kontejneru.** `ramdisk/` není sdílený: web ve více kontejnerech
  nebo podech odstav proměnnou `PWE_CONF_pwe_maintenance=1` a novým nasazením, nebo dej
  `pwe.maintenance_file` na sdílený svazek (absolutní cesta). Restart kontejneru s `ramdisk` na
  `tmpfs` soubor smaže a údržbu tím ukončí.
- **Kdo web vidí i během údržby**, určuje `pwe.maintenance_allow` — adresy a sítě IPv4 i IPv6
  (`["10.0.0.0/8", "203.0.113.5"]`, z prostředí `PWE_CONF_pwe_maintenance_allow=10.0.0.0/8,203.0.113.5`).
  Rozhoduje `REMOTE_ADDR` requestu: za proxy musí webserver předávat adresu klienta (`real_ip`), jinak
  povolíš, nebo zakážeš všechny najednou. Request z příkazové řádky má adresu `127.0.0.1`.
- **Vlastní stránka údržby**: web si šablonu přebije souborem `templates/Maintenance.html` ve svém
  adresáři. Vykresluje se bez vzhledu webu a bez textů `rb` stránek; dostává `retry_after` (sekundy),
  `retry_minutes` a běžné proměnné šablon (`lang_code`, `name_page`, `http_host_path`). Nesmí
  potřebovat databázi ani přihlášení.
- Stránka údržby se neukládá do cache (`Cache-Control: no-store`) a vyhledávač díky kódu 503
  s `Retry-After` stránky z indexu nevyřadí.
- Běžící request údržba nepřeruší; platí pro requesty přijaté po jejím zapnutí.

### Úlohy z příkazové řádky (cron)

Pravidelné a jednorázové úlohy jsou akce stránek s atributem `cli`
([04](04-stranky.md#cli--akce-jen-pro-příkazovou-řádku)), které engine spustí jedním příkazem a skončí:

```bash
perl /PWE/PWE/pwe.fcgi --cli page=cron func=minute limit=50
```

Úloha potřebuje **stejný image a stejné prostředí jako web** (`PWE_CONF_*`, secrets, svazky
`uploadfile`), jen bez `FCGI_SOCKET_PATH` — s `--cli` ho engine ignoruje, takže příkaz funguje
i v kontejneru stacku, kde je proměnná nastavená:

```yaml
# docker compose: jednorázová služba, pouští ji cron hostitele (docker compose run --rm cron-minute)
services:
  cron-minute:
    image: registry/muj-web:1.0
    profiles: [cron]
    command: ["perl", "/PWE/PWE/pwe.fcgi", "--cli", "page=cron", "func=minute"]
    env_file: [web.env]
```

```yaml
# Kubernetes
apiVersion: batch/v1
kind: CronJob
metadata: { name: muj-web-minute }
spec:
  schedule: "* * * * *"
  concurrencyPolicy: Forbid            # další běh nezačne, dokud předchozí neskončil
  jobTemplate:
    spec:
      backoffLimit: 0
      template:
        spec:
          restartPolicy: Never
          containers:
            - name: cron
              image: registry/muj-web:1.0
              args: ["perl", "/PWE/PWE/pwe.fcgi", "--cli", "page=cron", "func=minute"]
              envFrom: [{ secretRef: { name: muj-web-env } }]
```

Příkaz nahrazuje jen výchozí příkaz image (v compose `command`, v Kubernetes `args`); vstupní skript
image proběhne jako u webu a příkaz spustí. Návratový kód `0` = odpověď 2xx/3xx, `4` = 4xx,
`5` = 5xx; jiný nenulový kód je start, který selhal (konfigurace, databáze). Migrace schématu
proběhnou i při startu úlohy — chrání je stejný zámek jako u webu
([Migrace schématu při startu](#migrace-schématu-při-startu)). Log jde tam, kam ho posílá
`log.logout` (v kontejnerech `STDERR`), standardní výstup nese jen tělo odpovědi. Běh s `--cli`
neukládá session — úloha spouštěná každou minutu v tabulce `session` (ani v souborech opts) nic
nenechává.

Web se službou `Email` nebo `Accounts` takovou úlohu **potřebuje**: e-maily (potvrzení registrace, odkaz
na nové heslo, zprávy z formulářů) čekají ve frontě, dokud ji neodešle akce volající
`$EMAIL->sendAllEmail()` ([13 — Cookbook, recept 9](13-cookbook.md#9-volání-stránky-z-příkazové-řádky-cron)).
Úlohu jako službu, která běží vedle webu a pouští akci každou minutu, ukazuje
[Provozní stack](#provozní-stack-docker-compose).

### HTTPS za proxy

Engine pozná HTTPS **jen** z proměnné prostředí requestu `HTTPS` (`on` nebo `1`; `$USER->isHttps()`).
Hlavičky `X-Forwarded-Proto` ani `Forwarded` nečte — může je poslat klient. Když TLS končí před
webserverem (load balancer, Ingress, CDN), musí ji enginu nastavit webserver:

```nginx
fastcgi_param HTTPS on;                         # webserver je dostupný jen přes proxy s TLS
# nebo podle hlavičky důvěryhodné proxy (tak to mají vzory hodnot pro Kubernetes):
map $http_x_forwarded_proto $pwe_https { default ""; https on; }
…
fastcgi_param HTTPS $pwe_https if_not_empty;
```

Podle `HTTPS` engine volí:

- atribut **`Secure`** session cookie — `http.cookie_secure => "auto"` (výchozí) ho přidá jen při
  HTTPS, `1` vždy, `0` nikdy. Bez předané proměnné tedy cookie za proxy s TLS `Secure` nemá;
  `http.cookie_samesite => "None"` si `Secure` vynutí;
- prefix session id (`C1` při HTTPS, `C0` jinak) — po změně schématu se session založí znovu;
- schéma absolutních adres (`$WEB->absUrl()`, `pwe.abs_url`, proměnná šablon `http_https`), když
  `http.base_url` schéma neobsahuje. Mimo request (cron, e-maily z fronty) platí `http.base_scheme`
  (výchozí `https`).

Stejně jako adresu klienta (`REMOTE_ADDR`) smí `HTTPS` určovat jen webserver, kterému věříš; port
FastCGI enginu proto nesmí být dostupný odjinud ([FastCGI socket](#fastcgi-socket)).

### Ukončení procesu (SIGTERM)

Signál `TERM` (`docker stop`, `docker compose down`, ukončení podu v Kubernetes, `systemctl stop`)
ukončí engine **pořádaně a s návratovým kódem 0**:

| Kdy signál přijde | Co engine udělá |
| --- | --- |
| proces čeká na request | skončí hned: odpojí databáze a skončí |
| běží request | request doběhne s funkční databází a klient dostane **celou odpověď**; teprve pak se odpojí databáze a proces skončí. Naslouchající socket se zavře hned po signálu — další spojení už engine nepřijme (webserver dostane „connection refused“ a může request poslat jinému procesu) |
| engine startuje | start se přeruší na bezpečném místě — mezi pokusy o připojení k databázi nebo mezi kroky migrace (rozběhnutý krok se vždy dokončí a zapíše) —, nebo doběhne; v obou případech proces skončí, aniž otevře socket a přijme request |
| druhý `TERM` během dobíhání requestu | nic nemění |

- Signál `USR1` má stejný účinek jako `TERM` (ukončovací signál knihovny FastCGI, posílá ho
  `mod_fastcgi`). `INT` handler nemá — `Ctrl+C` ukončí proces hned (pod debuggerem ho používá
  `debug.cgi`).
- Do logu (úroveň info) se zapíše `PWE server ukoncen signalem TERM`; při ukončení během startu
  `Start PWE serveru prerusen signalem TERM` (s dovětkem `(start dobehl, socket se neotevira)`, když
  start doběhl celý) a při přerušené migraci navíc
  `Dbversion: migrace dbid:<dbid> prerusena zadosti o ukonceni (dokoncene kroky: <n>), zamky uvolneny`.
- Na Linuxu čeká engine na spojení sám (neblokující socket, probuzení nejpozději po 1 s), takže se
  signál neztratí a nezdrží ho ani prázdná spojení (TCP sondy load balanceru nebo Kubernetes).
- Skutečná chyba čekání na request ukončí engine s kódem **1** a hláškou
  `[E] … PWE server konci: cekani na request FastCGI selhalo (<chyba>)` (dřív tichý konec s kódem 0).

Do verze 2.2.0 handler `TERM` jen odpojil databázi: rozpracovaný request pak doběhl bez ní a proces
po něm — stejně jako po signálu, který přišel těsně po odeslání odpovědi — neskončil, takže na něj
orchestrátor čekal až do `SIGKILL`. Signál během startu končil chybou
`Can't call method "getDbidList" on an undefined value`.

Co z toho plyne pro nasazení:

- limit na ukončení (`docker stop -t`, `terminationGracePeriodSeconds`) stačí o něco delší než
  nejdelší request — proces už na konci limitu nečeká;
- před ukončením proces nejdřív vyřaď z provozu (v Kubernetes `preStop` s krátkým čekáním, než
  ingress pod vyřadí; u vlastního nginx odebrání z `upstream`): spojení, která v okamžiku signálu
  čekala ve frontě socketu, dostanou reset a nginx request zopakuje na jiném procesu jen u metod,
  které opakovat smí;
- omezení daná knihovnou FastCGI: signál, který přijde ve chvíli, kdy knihovna čte hlavičku právě
  přijatého requestu nebo čeká na další request na spojení drženém webserverem
  (`fastcgi_keep_conn on`), tento request neobslouží — engine skončí. Volání, která signál přeruší
  vždy (`sleep`, `select`), se v rozpracovaném requestu vrátí dřív. Jiný signál s vlastním handlerem
  (handler webu) může rozpracovaný request poškodit dál — před `TERM` a `USR1` ho engine chrání.

### Migrace schématu při startu

Engine při startu provede migrace z `conf/<driver>.dbversion`
([03 — Migrace schématu](03-struktura-webu.md#migrace-schématu-confdriverdbversion)). Proti souběžné
migraci z více procesů (repliky, pody) se chrání **zámkem vázaným na databázové spojení**
(MySQL/MariaDB `GET_LOCK`, PostgreSQL poradní zámek úrovně session), který server uvolní sám, jakmile
spojení zanikne. Co to znamená v provozu:

- **Po pádu procesu uprostřed migrace** (`SIGKILL`, OOM, výměna podu) se další start zotaví sám:
  zámek spojení je volný, opuštěný zámek ve sloupci `dbversion.lockid` proces převezme, migraci dokončí
  a zapíše to do logu jako `[E]` (zkontroluj, že start doběhl). Do verze 2.2.0 zůstal `lockid`
  nastavený a všechny další starty čekaly donekonečna, dokud ho někdo ručně nevynuloval.
- **Současně startující procesy:** tabulku `dbversion` založí jen jeden a každý krok migrace proběhne
  právě jednou; ostatní na něj počkají. První start nad čistou databází trvá o zhruba sekundu déle:
  řádek do nové tabulky engine vloží až po kontrolním čtení, aby v ní při souběhu se starší verzí
  enginu nezůstaly dva. Čekání nemá časový limit — první hláška je na úrovni info,
  opakování po 30 s už na úrovni error, aby bylo vidět i při `log.loglevel => 1`. `startupProbe`
  v Kubernetes musí dlouhou migraci jiného podu unést.
- **Proces, který nemá co migrovat,** na cizí migraci nečeká — s výjimkou procesu, který si strukturu
  tabulek čte z databáze (`dao => 1` bez souboru `daomap_file`, což je výchozí stav webů
  z generátoru): ten počká, aby si nenačetl rozpracované schéma. Platí to i pro migraci procesu bez
  zámku spojení (starší verze enginu, kladný `lockid`): čeká, dokud migrace postupuje, a zámek, který
  se `dbversion_legacy_lock_wait` sekund nezměnil, převezme a hned uvolní.
- **`SIGTERM` během migrace:** rozběhnutý krok se dokončí a zapíše, další se nespustí, zámky se
  uvolní; další start pokračuje následujícím krokem.
- **Po `SIGKILL` server zámek neuvolní okamžitě**, ale až si všimne mrtvého spojení, tedy až dokončí
  nebo přeruší osiřelý příkaz (jednotky sekund, u dlouhého příkazu až do jeho konce); další start
  mezitím čeká. V MySQL a MariaDB není DDL transakční: osiřelý příkaz zůstane proveden, opakovaný krok
  pak selže a start skončí chybou s nápovědou — schéma je potřeba zkontrolovat ručně a hotový krok
  zapsat (`UPDATE dbversion SET dbversion = N`).

Nastavení v `conf/<profil>.conf` (sekce `dbi`, [03](03-struktura-webu.md#confdatabaseconf-a-driverconf)):

| Klíč | Výchozí | Význam |
| --- | --- | --- |
| `dbversion_session_lock` | zapnuto | `0` = bez zámku spojení: chování starších verzí (jen sloupec `lockid`; po pádu procesu uprostřed migrace je potřeba ruční `UPDATE dbversion SET lockid = 0`) |
| `dbversion_legacy_lock_wait` | `300` | po kolika sekundách **beze změny** převezme proces se zámkem spojení cizí `lockid` procesu bez něj (starší verze enginu); `0` = nikdy |

Hodnoty mají být **stejné u všech procesů jednoho webu**. Přepis proměnnou
(`PWE_CONF_dbi_db1_dbversion_session_lock=0`) funguje jen tehdy, když klíč v konfiguraci webu
existuje: generátor ho zapisuje od verze 2.2.1, do staršího webu ho doplň ručně.

Kdy zámek spojení **vypnout** (u všech procesů webu): PostgreSQL za poolerem v režimu transaction
pooling (PgBouncer `pool_mode = transaction` — serverová spojení se mezi transakcemi střídají, zámek
úrovně session tam držet nejde; ovladač takový stav pozná jen jako pojistku) a MySQL/MariaDB
v clusteru s více zapisovacími uzly (Galera — `GET_LOCK` platí jen na jednom uzlu). Galera ověřená
není. Za PgBouncerem (1.24 a 1.26, `pool_mode = transaction`) je ověřeno toto: se zapnutým zámkem
spojení se kroky migrace neopakují (ovladač pozná serverové spojení, na kterém zámek drží jiný klient,
a pokračuje jen se sloupcem `lockid`), ale zámek často zůstane viset na serverovém spojení poolu
a další start s čekající migrací na něj čeká, dokud pooler spojení nezavře — proto ho tam vypni.

**Postupná výměna starší verze enginu (≤ 2.2.0) za novou.** Starší engine zámek spojení nezná
a chrání se jen sloupcem `lockid`:

- starší proces na novější počká (vidí nenulový `lockid`);
- novější proces pozná zámek staršího podle znaménka — proces se zámkem spojení zapisuje `lockid`
  záporný, proces bez něj kladný. Na kladný cizí `lockid` čeká, dokud migrace postupuje (mění se
  verze nebo zámek), a převezme ho až po `dbversion_legacy_lock_wait` sekundách beze změny;
- krok migrace, který staršímu enginu trvá déle než tato doba, se od opuštěného zámku rozlišit nedá
  — nová verze by ho převzala a kroky by proběhly dvakrát. Má-li web takto dlouhé kroky, nastav
  dobu delší než nejdelší krok (nebo `0`), případně nenasazuj novou verzi ve chvíli, kdy proces
  starší verze právě migruje. Běžící starší procesy, které nemigrují, nevadí;
- první start nad **prázdnou** databází současně se starším enginem může v tabulce `dbversion`
  výjimečně nechat dva shodné řádky (na MySQL 1 z 1 288 zkušebních startů, na MariaDB a PostgreSQL
  žádný; když starší engine zakládá tabulku déle než sekundu, i častěji). Kroky migrace přitom proběhnou
  jednou a další starty i migrace fungují — oba řádky se mění společně. Náprava: jeden řádek smazat.

Kontrola zámku přímo v databázi: MySQL/MariaDB `SELECT IS_USED_LOCK('pwe.dbversion.<databáze>')`
(jméno delší než 64 znaků se nahrazuje `pwe.<md5>`), PostgreSQL
`SELECT * FROM pg_locks WHERE locktype = 'advisory'`; stav migrace `SELECT * FROM dbversion`.

Hlášky v logu:

| Hláška | Význam |
| --- | --- |
| `[I] Dbversion update to id <N>` | krok migrace `N` proběhl a je zapsaný |
| `Dbversion: migraci databaze dbid:<dbid> provadi jiny proces, cekam na zamek spojeni (<n> s)` | migruje jiný proces, tento čeká; poprvé `[I]`, pak každých 30 s `[E]`. V pořádku, dokud cizí migrace běží; dovětek `… cekam kvuli nacteni struktury tabulek (dao)` = sám nemá co migrovat. U PostgreSQL opakovaná hláška připomíná, že za poolerem v režimu transaction pooling mohl zámek zůstat na serverovém spojení poolu, i když nikdo nemigruje — pak zámek spojení vypni (`dbversion_session_lock => 0`); uvolní se, až pooler spojení zavře |
| `[E] Dbversion: zamek lockid:<N> v tabulce dbversion (dbid:<dbid>) je opusteny - proces, ktery ho nastavil, uz nebezi (zamek spojeni je volny). Prebiram ho; posledni krok migrace (po verzi <V>) mohl zustat nedokonceny.` | zotavení po pádu procesu uprostřed migrace; zkontroluj, že start doběhl |
| `[I] Dbversion: zamek lockid:<N> … nastavil proces bez zamku spojeni - migraci zrejme provadi starsi verze enginu … Cekam, dokud migrace postupuje (…); kdyz se verze ani zamek nezmeni, prevezmu ho za <n> s (…)` | migruje proces starší verze (nebo s vypnutým zámkem spojení), tento čeká |
| `[E] Dbversion: zamek lockid:<N> … se <n> s nezmenil (…) - proces bez zamku spojeni, ktery ho nastavil (zrejme starsi verze enginu), uz nejspis nebezi. Prebiram ho; …` | zámek procesu bez zámku spojení se po `dbversion_legacy_lock_wait` sekundách nezměnil a byl převzat |
| `[E] Dbversion is locked by lockid:<N> (dbid:<dbid>) - migraci provadi jiny proces, cekam (<n> s). Pokud zadny proces nemigruje (zamek zustal po padu procesu), uvolni ho rucne: UPDATE dbversion SET lockid = 0` | jen **bez zámku spojení** (vypnutý, nebo ho ovladač nedal): čekání bez limitu, hláška poprvé a pak každých 30 s. Když žádný proces nemigruje, uvolni zámek ručně |
| `[E] Dbversion: zamek spojeni neni k dispozici (dbid:<dbid>, …) - soubezne migraci brani jen sloupec dbversion.lockid` | ovladač zámek spojení nedal (chyba dotazu, pooler v režimu transaction pooling); proces pokračuje ve starém režimu |
| `[E] Dbversion: tabulka dbversion (dbid:<dbid>) nema zadny radek …` | pád mezi založením tabulky a prvním řádkem; se zámkem spojení engine řádek doplní sám (až když je tabulka bez řádku i po dalším čtení za cca 1 s — může ji právě zakládat starší verze enginu), bez něj čeká a radí ruční `INSERT INTO dbversion (dbversion,lockid) VALUES (0,0)` |
| `[E] Dbversion: tabulka dbversion (dbid:<dbid>) existuje, ale ne tam, kde ji hleda kontrola existence … - pouzivam ji; CREATE TABLE selhal: …` | PostgreSQL: tabulka leží v jiném schématu, než je klíč `schema` v konfiguraci (rozhoduje `search_path` účtu); engine ji použije. Srovnej `schema` s `search_path` |
| `[I] Dbversion: tabulku dbversion (dbid:<dbid>) mezitim zalozil jiny proces … - pouzivam ji; CREATE TABLE selhal: …` | souběžný první start nad čistou databází se starší verzí enginu: tabulku založila ona. V pořádku (chybu samotného `CREATE TABLE` engine i tak zapíše jako `[E]`; MySQL ji v tomto souběhu hlásí i jako `DB ERROR:1213, Deadlock found` — o uváznutí migrace nejde) |
| `[E] Dbversion: zamek spojeni (dbid:<dbid>) se nepodarilo uvolnit dotazem - spojeni pool 0 se zavira, zamek uvolni server` | úklid po migraci; engine spojení otevře znovu. U PostgreSQL hláška dodává, že za poolerem v režimu transaction pooling zámek zůstane na serverovém spojení poolu, dokud ho pooler nezavře (výchozí `server_idle_timeout` PgBounceru je 600 s), a další starty na něj čekají — zámek spojení tam vypni |

Start končí chybou (proces skončí a orchestrátor ho spustí znovu), když migrace selže:
`Dbversion fail id:<N> : <chyba> …` s textem SQL (po převzetí opuštěného zámku navíc s upozorněním,
že krok `N` mohl být už dřív částečně proveden), `Dbversion fail id:<N> : krok probehl, ale jeho verzi
se nepodarilo zapsat …`, `Dbversion: <soubor>: <důvod>` (soubor migrací nejde načíst) a
`Dbversion: tabulku dbversion nelze precist | nelze zalozit …`, `zamek lockid nelze nastavit …`,
`opusteny zamek migrace nelze prevzit …`, `zamek lockid se nepodarilo ziskat ani na 20 pokusu …`.
Dřív engine v části těchto situací tiše pokračoval nebo čekal donekonečna.

## Provozní stack (docker compose)

Úplný příklad provozu webu s databází na jednom stroji bez Kubernetes: **image webu, nginx, databáze
a úloha cronu**. Tvoří ho čtyři soubory v jednom adresáři — `compose.yml`, `nginx.conf`, `.env`
a `web.env`. Z repozitáře enginu ani webu se nic nemountuje, vše potřebné je v image webu
([Image vlastního webu](#image-vlastního-webu)). Příklad je pro web `mujweb.web` s profilem `mariadb`
a je ověřený s enginem 3.2.0, `nginx:1.31` a `mariadb:11.8`.

```yaml
# compose.yml
name: mujweb

x-web: &web                                  # společné pro engine a cron
  image: registry.example.cz/mujweb:${WEB_VERSION:?}
  env_file: [web.env]
  environment: &web-env
    TZ: Europe/Prague                        # platí při startu a pro --cli; requestům pásmo předává nginx
    PWE_CONF_dbi_db1_password: ${DB_PASSWORD:?}
  read_only: true                            # kód enginu a webu jen pro čtení
  tmpfs:
    - /PWE/webapps/mujweb.web/ramdisk:uid=10001,gid=10001
    - /PWE/webapps/mujweb.web/log:uid=10001,gid=10001
  volumes:
    - uploadfile:/PWE/webapps/mujweb.web/uploadfile
  cap_drop: [ALL]
  security_opt: ["no-new-privileges:true"]

services:
  mariadb:                                   # název = host v conf/mariadb.conf webu
    image: mariadb:11.8
    restart: unless-stopped
    environment:
      MARIADB_DATABASE: pwe
      MARIADB_USER: pwe
      MARIADB_PASSWORD: ${DB_PASSWORD:?}
      MARIADB_RANDOM_ROOT_PASSWORD: "1"
    volumes:
      - db:/var/lib/mysql
    healthcheck:
      test: ["CMD", "healthcheck.sh", "--connect", "--innodb_initialized"]
      interval: 5s
      retries: 30

  web:                                       # engine: jeden proces = jeden request, proto více replik
    <<: *web
    restart: unless-stopped
    deploy:
      replicas: 3
    depends_on:
      mariadb: { condition: service_healthy }
    environment:
      <<: *web-env
      FCGI_SOCKET_PATH: ":7779"              # port se nezveřejňuje (FastCGI nemá autentizaci)
    stop_grace_period: 70s                   # déle než pwe.request_timeout: rozpracovaný request doběhne
    healthcheck:
      test: ["CMD", "bash", "-c", "exec 3<>/dev/tcp/127.0.0.1/7779"]
      interval: 10s
      start_period: 120s                     # socket se otevře až po migracích schématu

  cron:                                      # fronta e-mailů a další minutové úlohy
    <<: *web
    restart: unless-stopped
    init: true                               # předá SIGTERM smyčce shellu
    depends_on:
      mariadb: { condition: service_healthy }
    command:
      - sh
      - -c
      - |
        while :; do
          perl /PWE/PWE/pwe.fcgi --cli page=cron func=minute || echo "cron minute: kod $$?" >&2
          sleep 60
        done

  static:                                    # jednorázově: statika z image do svazku pro nginx
    image: registry.example.cz/mujweb:${WEB_VERSION:?}
    restart: "no"
    user: "0:0"                              # do nového svazku smí zapisovat jen root
    network_mode: none
    read_only: true
    cap_drop: [ALL]
    volumes:
      - static:/srv
    entrypoint: ["/bin/sh", "-ceu"]
    command:
      - |
        rm -rf /srv/new && mkdir -p /srv/new/engine /srv/new/web
        cp -a /PWE/PWE/assets /srv/new/engine/
        for d in static assets; do [ ! -d "$$d" ] || cp -a "$$d" /srv/new/web/; done
        rm -rf /srv/old; [ ! -d /srv/live ] || mv /srv/live /srv/old; mv /srv/new /srv/live

  nginx:
    image: nginx:1.31
    restart: unless-stopped
    depends_on:
      static: { condition: service_completed_successfully }
      web: { condition: service_healthy }
    environment:
      WEB_VERSION: ${WEB_VERSION:?}          # do šablony konfigurace: proměnná šablon start_time
    ports:
      - "127.0.0.1:8080:80"               # TLS končí na proxy před tímto portem
    volumes:
      - ./nginx.conf:/etc/nginx/templates/default.conf.template:ro
      - static:/srv/static:ro
      - uploadfile:/srv/upload/uploadfile:ro

volumes:
  db:
  uploadfile:
  static:
```

```nginx
# nginx.conf
map $uri $pwe_upload_disposition {              # nahrané soubory: obrázky zobrazit, ostatní stáhnout
    default                              attachment;
    ~*\.(?:png|jpe?g|gif|webp|avif)$     '';
}

resolver 127.0.0.11 valid=5s ipv6=off;          # DNS Dockeru: adresy všech replik služby web
upstream pwe {
    zone pwe 64k;
    least_conn;                                 # jeden proces = jeden request: posílat volnému procesu
    server web:7779 max_fails=0 resolve;
}

server {                                        # cizí Host: zavřít spojení bez odpovědi
    listen 80 default_server;
    return 444;
}

server {
    listen 80;
    server_name www.example.cz;
    server_tokens off;
    client_max_body_size 6m;                    # = pwe.cgi_maxfilesize webu

    set_real_ip_from 172.16.0.0/12;             # proxy před nginx (zde hostitel přes síť Dockeru)
    real_ip_header   X-Forwarded-For;

    location ~ /\.(?!well-known/) { return 404; }

    location ^~ /uploadfile/ {                  # nahrané soubory = cizí obsah na původu webu
        root /srv/upload;
        location ~ /\. { return 404; }
        types { image/png png; image/jpeg jpg jpeg; image/gif gif; image/webp webp; image/avif avif; application/pdf pdf; }
        default_type application/octet-stream;
        add_header X-Content-Type-Options nosniff always;
        add_header Content-Security-Policy "default-src 'none'; sandbox" always;
        add_header Content-Disposition $pwe_upload_disposition always;
        try_files $uri =404;
        expires 7d;
    }

    location ~ ^/(assets|static)/ {             # statika ze svazku: nejdřív web, pak engine
        root /srv/static/live/web;
        try_files $uri @engine_assets;
        add_header X-Content-Type-Options nosniff always;
        expires 7d;
    }
    location @engine_assets {
        root /srv/static/live/engine;
        add_header X-Content-Type-Options nosniff always;
        expires 7d;
    }

    location / {                                # vše ostatní do enginu
        fastcgi_pass pwe;
        include fastcgi_params;
        fastcgi_param SCRIPT_FILENAME $fastcgi_script_name;
        fastcgi_param APACHE_START_TIME ${WEB_VERSION};   # start_time: mění se s verzí webu
        fastcgi_param HTTP_PROXY '';
        fastcgi_param HTTP_X_REQUEST_ID $request_id;      # stejné id requestu v logu nginx i enginu
        fastcgi_param HTTPS on;                           # TLS končí na proxy před nginx
        fastcgi_param TZ Europe/Prague;
        fastcgi_read_timeout 65s;                         # o něco víc než pwe.request_timeout
    }
}
```

```bash
# .env — čte ho docker compose (dosazuje ${…} v compose.yml); do gitu nepatří
WEB_VERSION=1.0
DB_PASSWORD=…
```

```bash
# web.env — nastavení webu: PWE_CONF_<sekce>_<klic> přepíše klíč, který conf/web.conf má; do gitu nepatří
PWE_CONF_http_base_url=https://www.example.cz
PWE_CONF_smtp_primary_host=smtp.example.cz
PWE_CONF_smtp_primary_port=587
PWE_CONF_smtp_primary_starttls=1
PWE_CONF_smtp_primary_authid=web@example.cz
PWE_CONF_smtp_primary_authpw=…
```

```bash
docker compose up -d                              # start; další spuštění nasadí změny
curl -fsS -H 'Host: www.example.cz' http://127.0.0.1:8080/healthz    # nginx + engine + databáze
docker compose logs -f web cron                   # log enginu (log.logout = STDERR)
docker compose up -d --scale web=6 --no-recreate  # víc procesů enginu hned; nginx je najde sám
                                                  # (trvale: deploy.replicas v compose.yml)
docker compose restart nginx                      # po změně nginx.conf
# denní úloha z cronu hostitele:
docker compose run --rm --no-deps cron perl /PWE/PWE/pwe.fcgi --cli page=cron func=day
```

Co která část dělá:

- **`web`** jsou procesy enginu z image webu. Jeden proces obsluhuje jeden request, souběžnost proto
  dává počet replik; když jsou všechny obsazené, další requesty čekají v nginx (nejdéle
  `fastcgi_read_timeout`). Proces vytíží nejvýš jedno jádro — počet replik proto drž pod počtem jader
  stroje, na kterém běží i databáze a nginx. Pro představu: na vývojářském notebooku obsloužil jeden
  proces za nginx kolem 880 úvodních stránek, 550 výpisů z databáze nebo 1 200 odpovědí JSON za sekundu
  a tři procesy 2,7× tolik.
- **nginx** najde repliky přes DNS Dockeru (`server web:7779 … resolve`, nginx 1.27.3 a novější):
  přidání, odebrání i restart repliky zachytí do několika sekund bez vlastního restartu a spojení,
  které replika odmítne, zopakuje na jiné — restart jedné repliky proto žádný request nezahodí.
  Soubor `nginx.conf` je šablona image nginx: při startu se v něm dosadí jen proměnné prostředí
  kontejneru zapsané jako `${NAZEV}` (zde `${WEB_VERSION}`), proměnné nginx (`$uri`) zůstávají.
  `server_name` nahraď adresou webu; request s jiným `Host` skončí zavřením spojení.
- **`start_time`** (`site.css?v=[% start_time %]`) je verze webu z `.env`: odkazy na statiku se změní
  právě s novou verzí. Bez `fastcgi_param APACHE_START_TIME` by každá replika vracela čas vlastního
  startu a prohlížeč by tentýž soubor stahoval pod několika adresami.
- **`static`** při každém `docker compose up` zkopíruje statiku webu (`static/`, `assets/`) a enginu
  (`PWE/assets`) z image do svazku, ze kterého ji vydává nginx. Kopie vzniká vedle a adresář se
  vymění přejmenováním, takže nginx nikdy nevidí rozpracovaný stav.
- **`uploadfile`** je trvalý svazek společný replikám enginu, úloze cronu a nginx (ten ho má jen pro
  čtení a soubory vydává jako cizí obsah, [nginx](#nginx-docker-composedocker-compose_nginxconf)).
  Nový svazek převezme vlastníka uid 10001 z image.
- **Souborový systém kontejnerů enginu je jen pro čtení**; zapisovat jde do `uploadfile` a do `ramdisk`
  a `log` v paměti (`tmpfs`). `ramdisk` má každý kontejner vlastní: přeložené šablony, cache služby
  `Cache` a soubor příznaku údržby proto platí jen pro jeden kontejner (odstávka všech replik:
  `PWE_CONF_pwe_maintenance=1` ve `web.env` a `docker compose up -d`, [Údržba webu](#údržba-webu)).
  Session, počítadlo pokusů a fronta e-mailů jsou u webu s databází v databázi, tedy společné.
- **`cron`** pouští každou minutu akci `cli` ([Úlohy z příkazové řádky](#úlohy-z-příkazové-řádky-cron))
  ve stejném image a se stejným prostředím jako web — bez ní neodejde žádný e-mail z fronty. Smyčka
  nahrazuje cron hostitele; úlohy s jiným rytmem pouští cron hostitele příkazem `docker compose run`.
- **Hesla** jsou jen v `.env` a `web.env` (práva `0600`); `PWE_CONF_dbi_db1_password` dostávají služby
  `web` a `cron` ze stejné proměnné jako databáze.
- **TLS** končí na proxy před portem 8080 (nginx hostitele, Caddy, load balancer), která předává
  `X-Forwarded-For`; `fastcgi_param HTTPS on` říká enginu, že request přišel přes HTTPS (cookie dostane
  `Secure`, posílá se `Strict-Transport-Security`), a `set_real_ip_from` mu vrací adresu klienta
  ([HTTPS za proxy](#https-za-proxy)). Port je zveřejněný jen na `127.0.0.1` — kdokoli, kdo by se
  k němu dostal přímo, by si adresu klienta i HTTPS určil sám.
- **Start**: repliky i úloha cronu startují současně; migrace schématu provede jedna z nich, ostatní
  počkají na zámek ([Migrace schématu při startu](#migrace-schématu-při-startu)). Socket se otevře až
  po migracích, do té doby drží `healthcheck` službu ve stavu `starting`.

**Nová verze webu**: sestav a publikuj image s novým tagem, změň `WEB_VERSION` v `.env` a spusť
`docker compose pull && docker compose up -d`. Compose vymění kontejnery `static`, `web`, `cron`
i `nginx` najednou — web je při tom několik sekund nedostupný (requesty končí chybou spojení nebo
502). Nasazení bez výpadku (postupnou výměnu replik) umí orchestrátor, viz [Kubernetes](#kubernetes).
Před nasazením zálohuj databázi (svazek `db`) a nahrané soubory (svazek `uploadfile`).

**Web bez databáze** (image nad `pwe-base`): vypusť službu `mariadb`, obě `depends_on` na ni
a `PWE_CONF_dbi_db1_password`. Session (`sessions/`, soubory opts) a fronta e-mailů
(`email.dir`) pak leží v souborech — adresář `sessions` připoj jako další svazek společný službám
`web` a `cron`. Počítadlo pokusů (`throttle.dir` v `ramdisk/`) má každá replika vlastní; limit
společný všem replikám dává jen úložiště v databázi.

## Kubernetes

Web se do Kubernetes nasazuje jako **jeden image se závislostmi, enginem i webem** obecným chartem
`oci://registry.nixys.ru/nuc/nxs-universal-chart` verze **3.2.2**. Co se nasadí, popisuje soubor
hodnot `kubernetes/values-<název>.yml`; release se jmenuje `pwe-<název>` a web běží na
`https://pwe-<název>.<doména>`. Image webu sestaví `make k8s-image`
z `webapps/<web>/Dockerfile` z kořene repozitáře — závislostní image `pwe-<profil>` (web bez databáze
`pwe-base`) + engine z pracovní kopie + web ([Image vlastního webu](#image-vlastního-webu)) —
a nahraje do registru `K8S_REGISTRY`. Který web a pod jakým názvem image se nasazuje, říkají
`generic.pweWeb`, `generic.pweProfile` a `generic.pweImage` ve values.

Názvy image PWE jsou **vyhrazené**: jako `pweImage` je skript odmítne
(`generic.pweImage '…' je vyhrazeny nazev image PWE (…)`), i s cestou (`ns/pwe-base`). Jsou to
závislostní image `pwe-base`, `pwe-mariadb`, `pwe-mysql`, `pwe-postgres` a `pwe-debugger` (web
neobsahují) a názvy image, které se už nestaví: `pwe`, `pwe-static` a všechny `pwe-example-*`.

Hodnoty nasazení vznikají **kopií vzoru** — v repozitáři je jeden pro každý profil:

| Vzor hodnot | Vzor hesel | Co se nasadí |
| --- | --- | --- |
| `kubernetes/values-template-static.yml` | — | Deployment s pody nginx + engine (`fcgi`), Service, Ingress s certifikátem z cert-manageru; web bez databáze |
| `kubernetes/values-template-mariadb.yml` | `kubernetes/secrets-template-mariadb.example.yml` | totéž + MariaDB (StatefulSet se svazkem) a Secret s hesly |
| `kubernetes/values-template-mysql.yml` | `kubernetes/secrets-template-mysql.example.yml` | totéž s MySQL 8.4 |
| `kubernetes/values-template-postgres.yml` | `kubernetes/secrets-template-postgres.example.yml` | totéž s PostgreSQL 18 |

Názvy `template-<profil>` jsou vzory, ne nasazení: jde s nimi jen `make k8s-template K8S=template-<profil>`
(vypíše manifesty se zástupným webem `mujweb.web` a image `mujweb`, do registru se neptá); ostatní
příkazy skončí hláškou `kubernetes/values-template-<profil>.yml je vzor hodnot, ne nasazeni …` s radou,
jak vzor zkopírovat.

Celý postup pro web `mujweb.web` s MariaDB (cíle `make` volají skript `PWE/tools/k8s.sh`):

```bash
make new WEB=mujweb.web ARGS='--title "Můj web" --db mariadb'     # web včetně Dockerfile
cp kubernetes/local.env.example kubernetes/local.env              # KUBE_CONTEXT, K8S_DOMAIN, K8S_ISSUER, K8S_REGISTRY
cp kubernetes/values-template-mariadb.yml kubernetes/values-mujweb.yml
cp kubernetes/secrets-template-mariadb.example.yml kubernetes/secrets-mujweb.example.yml
# ve values-mujweb.yml zkontroluj generic.pweWeb (mujweb.web) a generic.pweImage (mujweb)
make k8s-image    K8S=mujweb     # sestaví image webu pro platformu clusteru a nahraje ho do registru
make k8s-deploy   K8S=mujweb     # nasadí nebo aktualizuje release pwe-mujweb (helm upgrade --install)
make k8s-status   K8S=mujweb     # stav releasu
make k8s-test     K8S=mujweb     # ověří web přes HTTPS
make k8s-template K8S=mujweb     # vypíše manifesty, které by se nasadily (ke clusteru se nepřipojuje)
make k8s-logs     K8S=mujweb     # logy kontejnerů releasu
make k8s-delete   K8S=mujweb     # odinstaluje release (svazek databáze zůstává)
```

`make k8s-image` odmítne `Dockerfile` ze starší šablony ještě před sestavením
(`webapps/<web>/Dockerfile je z drivejsi sablony (…)`,
[Dockerfile ze starší šablony](#dockerfile-ze-starší-šablony)) a `Dockerfile` webu s databází
nasazovaný s `pweProfile: static`.

**Kontext clusteru je povinný a vždy výslovný.** Cílový cluster určuje `KUBE_CONTEXT` (v místním
souboru `kubernetes/local.env`, který není v gitu — vzor `kubernetes/local.env.example`, nebo jako
proměnná `make k8s-deploy K8S=mujweb KUBE_CONTEXT=<kontext>`). Nemá výchozí hodnotu: skript **nikdy
nepoužije aktuální kontext `kubectl`** a každému příkazu `helm` i `kubectl` ho předává výslovně;
bez něj nic nenasadí. Přepínače, které by cluster, přihlášení nebo namespace určily jinak
(`--kube-context`, `--kubeconfig`, `--context`, `--server`, `--namespace`, … v `ARGS`), skript odmítne;
proměnné prostředí se stejným účinkem (`HELM_KUBE*`, `HELM_NAMESPACE`, `KUBERNETES_MASTER`) před
spuštěním zruší a oznámí to. Stejně tak ruční příkazy: `kubectl` vždy s `--context <kontext>`, `helm`
vždy s `--kube-context <kontext>`.

**Který image se nasadí.** Nasazuje se podle digestu: `make k8s-deploy` si v registru zjistí digest
tagu a pody dostanou odkaz `<image>:<tag>@sha256:…` — oba tagy image se přepisují, takže jen tak
v clusteru běží přesně to, co bylo v registru v okamžiku nasazení.

| Proměnná | Význam |
| --- | --- |
| `K8S_REGISTRY` | **povinný:** registr, do kterého `make k8s-image` nahrává a ve kterém `make k8s-deploy` zjišťuje digest; výchozí hodnotu nemá |
| `K8S_PULL_REGISTRY` | odkud image tahá cluster; výchozí `K8S_REGISTRY` (jiný jen s proxy cache) |
| `K8S_IMAGE_TAG` | tag nasazovaného image; výchozí `latest` (na `PWE_IMAGE_TAG` nezávisí) |
| `PWE_IMAGE_REGISTRY`, `PWE_IMAGE_TAG` | závislostní image `pwe-<profil>` (web bez databáze `pwe-base`), nad kterým se image webu staví; verzi enginu neurčují — engine se bere z pracovní kopie |

Hodnoty `K8S_REGISTRY`, `K8S_PULL_REGISTRY` a `K8S_IMAGE_TAG` zapsané v `kubernetes/local.env` platí
pro **všechna** nasazení. Image webu musí být v registru dřív, než se nasazuje (`make k8s-image`); jinak
nasazení skončí chybou `digest image … nelze zjistit`.

**Engine v podu** poslouchá jen na `127.0.0.1:7779` (`FCGI_SOCKET_PATH`), tedy jen pro nginx téhož
podu; kontejner `fcgi` port 7779 nedeklaruje a z jiných podů dostupný není, ani v clusteru, kde se
`NetworkPolicy` neuplatní. Vyžaduje engine 2.2.1 nebo novější — starší skončí při startu chybou
`Couldn't chmod(127.0.0.1:7779)` (pak ve values `":7779"`). Sondy kontejneru `fcgi` jsou `exec` na
`127.0.0.1:7779`, sondy kontejneru `nginx` `httpGet` na `/healthz`, na které odpovídá nginx sám
([Sondy](#sondy-healthz)); nginx podu pouští k enginu tělo requestu nejvýš 10 MB
(`client_max_body_size 10m`; vlastní limit webu je `pwe.cgi_maxfilesize`, u webu z generátoru 1 MB), předává mu `HTTPS`
podle `X-Forwarded-Proto` ([HTTPS za proxy](#https-za-proxy)) a nahrané soubory vydává stejnou lokací
`/uploadfile/` jako vývojový stack.
`startupProbe` kryje připojení k databázi a migrace (engine otevře socket až po nich), `preStop`
dává ingressu čas pod vyřadit, než engine dostane `SIGTERM` a pořádaně skončí
([Běh procesu enginu](#běh-procesu-enginu)).

Požadavky na cluster (ingress controller, cert-manager, DNS, třída úložiště, přístup k registru),
všechny proměnné `K8S_*`, nasazení bez `make`, sestavení image webu pro jinou platformu, hesla,
škálování a řešení potíží popisuje [`kubernetes/README.md`](../kubernetes/README.md). Pro nasazení
v Kubernetes platí totéž co pro image webu jinde: konfigurace enginu přes `PWE_CONF_*` v `env` (přepíše
se jen klíč, který v konfiguraci webu existuje), časové pásmo přes `fastcgi_param TZ` v nginx podu,
tajné hodnoty a soukromé klíče ze Secretu, ne z image. `PWE_CONF_pwe_home` a `PWE_PROFILE` se
nenastavují — má je zapečené image webu.

## Běh bez Dockeru

Engine potřebuje Perl s moduly ze stage `base` v `PWE/docker/Dockerfile` a DB ovladač ze stage
profilu (seznam balíčků: [Co je v `pwe-base`](#co-je-v-pwe-base); přes CPAN `cpanm CGI::Fast
Class::Inspector Template JSON DBI DBD::mysql DBD::Pg Mail::RFC822::Address Cz::Cstocs …`), pro
`Libs::Pics` a stránku `css` navíc programy `identify`, `convert` a `sass`. Spuštění:

```bash
cd /srv/webapps/<web>
PWE_CONF_pwe_home=$PWD/ PWE_CONF_pwe_core=/srv/PWE/PWE/ FCGI_SOCKET_PATH=/run/pwe/<web>.sock perl /srv/PWE/PWE/pwe.fcgi
```

(pod `systemd` jako služba; socket pak do nginx `upstream`). `FCGI_DAEMONIZE=1` odpojí proces od
terminálu. V příkladu je `/srv/PWE` klon repozitáře a `/srv/PWE/PWE/` adresář enginu v něm; web může
ležet kdekoli (zde `/srv/webapps/<web>`), engine ho najde přes `PWE_CONF_pwe_home`.

Unix socket vzniká s právy 0770: webserver se k němu připojí, jen když běží pod stejným uživatelem
nebo ve stejné skupině jako engine (v `systemd` např. `User=pwe`, `Group=www-data`); jinak nastav
`FCGI_SOCKET_PERM` nebo použij `FCGI_SOCKET_PATH=127.0.0.1:7779` ([FastCGI socket](#fastcgi-socket)).
`systemctl stop` posílá `SIGTERM`, na který engine pořádaně skončí s kódem 0
([Ukončení procesu](#ukončení-procesu-sigterm)).

## Uživatel procesu v image

**Image webu** spouští engine pod neprivilegovaným uživatelem
s uid a gid **10001**: šablona `Dockerfile` webu končí instrukcí `USER 10001:10001` a při sestavení
tomuto uživateli předá jen čtyři pracovní adresáře (`ramdisk`, `sessions`, `uploadfile`, `log`).
Všechno ostatní v image patří rootovi a je pro proces jen ke čtení — chyba se zápisem souboru tak
nepřepíše kód enginu, kód webu ani `conf/`. Uživatel je číslo, ne jméno: Kubernetes s `runAsNonRoot`
ověřuje číselné uid a účet v `/etc/passwd` být nemusí (proces nemá jméno ani domovský adresář,
`HOME=/`; engine, `sass` ani ImageMagick je nepotřebují).

**Závislostní image** (`pwe-base`, `pwe-mariadb`, `pwe-mysql`, `pwe-postgres`, `pwe-debugger`) běží dál
jako `root`: vývojový stack a nástroje (`make run`, `make test`, `make check`, `make cgi`) v nich
pracují nad namountovanou pracovní kopií a zapisují do jejích adresářů `ramdisk/` a `log/` —
instrukce `USER` by to na Linuxu rozbila. Do provozu závislostní image nepatří (nemají engine ani
web).

Obojí hlídají kouřové kontroly (`make images-check`): image webu z generátoru musí běžet pod
`10001:10001` a nesmí smět zapsat do kódu, závislostní image musí běžet jako root.

Co z toho plyne pro nasazení:

| Situace | Co udělat |
| --- | --- |
| nový pojmenovaný svazek Dockeru přes pracovní adresář (`-v data:/PWE/webapps/<web>/uploadfile`) | nic — prázdný svazek převezme vlastníka z image (10001) |
| **svazek z dřívějšího image** (do 2026-12-13 patřil rootovi) nebo adresář hostitele (bind mount) | jednou změnit vlastníka: `docker run --rm -u 0 -v data:/data <image webu> chown -R 10001:10001 /data`; u adresáře hostitele `chown -R 10001:10001 <adresář>`. Bez toho engine do svazku nezapíše (`Permission denied`: web bez databáze neuloží session, upload končí chybou) |
| `tmpfs` přes pracovní adresář (`--read-only`) | `--tmpfs <adresář>:uid=10001,gid=10001` — `tmpfs` bez vlastníka patří rootovi (práva 755) a engine do něj nezapíše; v compose `tmpfs: ["<adresář>:uid=10001,gid=10001"]` |
| Kubernetes | `securityContext.runAsNonRoot: true` u kontejneru (vzory hodnot ho mají); `emptyDir` je zapisovatelný pro každého, trvalý svazek potřebuje `fsGroup: 10001` u podu ([kubernetes/README.md](../kubernetes/README.md#škálování-a-data)) |
| unix socket FastCGI (`FCGI_SOCKET_PATH=/cesta/pwe.sock`) | adresář socketu musí být pro uid 10001 zapisovatelný a webserver musí být ve skupině socketu nebo dostat práva přes `FCGI_SOCKET_PERM` ([FastCGI socket](#fastcgi-socket)); port TCP (`:7779`) se nemění |
| přepnutí profilu za běhu (`-e PWE_PROFILE=…`) | nejde: `conf/` procesu nepatří a symlink `conf/database.conf` zůstane z doby sestavení (entrypoint vypíše varování). Profil určuje sestavení (`ARG PWE_PROFILE` v `Dockerfile` webu) |
| stránka `css` s `css.src_css => "scss"` | přeložený styl se do `static/css/` neuloží: je-li uložený výstup v image novější než zdroje, použije se; jinak se překládá při každém requestu a v logu je `[E] css: cannot write scss_out …`. Nasměruj `css.scss_out` do `ramdisk/` (např. `/ramdisk/site.css`), nebo styl přelož při sestavení image |
| web potřebuje při sestavení instalovat balíčky nebo zapisovat jinam | instrukce `RUN` v `Dockerfile` webu patří **před** `USER 10001:10001` (běží jako root); další zapisovatelný adresář předej uživateli stejně jako pracovní adresáře (`chown` v `RUN`) |
| vlastní uid (uzel vyžaduje jiný rozsah) | změň číslo v `Dockerfile` webu na obou místech (`chown` a `USER`); `make check` varuje jen na roota (`USER 0`/`root` nebo žádná instrukce `USER`) |

`Dockerfile` ze starší šablony (bez `USER`) funguje dál, jen image běží jako root — `make check`
vypíše `WARN image webu bezi jako root: Dockerfile nema instrukci USER …`. Nový `Dockerfile` dá
`PWE/tools/new-webapp.pl <web> [--db <profil>] --dir <dočasný adresář>`; po převzetí projdi tabulku
výše (svazky ze staršího image).

K neprivilegovanému uživateli patří i ostatní omezení kontejneru: kořenový souborový systém jen pro
čtení (`docker run --read-only`, Kubernetes `readOnlyRootFilesystem`) se zapisovatelnými jen čtyřmi
pracovními adresáři ([Image vlastního webu](#image-vlastního-webu)), `allowPrivilegeEscalation: false`
a zahozená linuxová oprávnění (vzory hodnot pro Kubernetes je mají).

## Produkční checklist

- [ ] `pwe.development` je 0 (žádný DataDump, žádná vývojová skupina `admin`): výchozí hodnota generátoru,
      v image webu navíc zapečeno `PWE_CONF_pwe_development=0`; `make check` vypíše
      `OK   pwe.development vypnuty (provozni rezim)` a žádné `WARN vyvojovy rezim v image`
- [ ] web má vlastní `Services/UserAccount` s přihlášením — bez zkratky „`admin` pro všechny“;
      ukázková služba enginu `UserAccount` není v `pwe.core_services`
- [ ] unikátní `http.cookie_name`, `web.email_admin`, `pwe.smtp_servers` a `http.base_url` jako skutečná
      adresa webu **včetně schématu** (`https://www.example.cz`) — s holým hostem berou `sitemap.xml`,
      kanonické adresy a `$WEB->absUrl` schéma a host z hlavičky `Host` requestu (`make check`: žádné
      `WARN sluzba Sitemap je zapnuta, ale http.base_url … nema schema`)
- [ ] web se službou `Email` nebo `Accounts` má naplánovanou úlohu, která odesílá frontu e-mailů
      (akce `cli` s `$EMAIL->sendAllEmail()`, [Úlohy z příkazové řádky](#úlohy-z-příkazové-řádky-cron));
      bez ní neodejde ani potvrzení registrace. Fronta v souborech (`email.storage => "file"`) leží na
      svazku, který vidí web i úloha
- [ ] hesla jsou uložená jen jako hash (`$USER->hashPassword`, do konfigurace `make passwd`) a akce, které
      ověřují heslo nebo posílají e-mail, mají limit pokusů (atribut `throttle`); web ve více kontejnerech
      má počítadlo v databázi (`throttle.storage => "db"`), web za proxy správnou adresu klienta (real_ip)
- [ ] `http.csrf_check => 1` a každý formulář s metodou POST vkládá `templates/csrf.html`
      (`make check`: `OK   http.csrf_check zapnuty`, žádné `WARN … bez tokenu proti CSRF`); akce, které
      mění data, mají `$self->{'method'}->{<akce>} = ['POST']`
- [ ] cookie session: `http.cookie_httponly => 1`, `cookie_samesite => "Lax"`, `cookie_secure => "auto"`
      a webserver předává enginu `HTTPS` ([HTTPS za proxy](#https-za-proxy)) — v odpovědi je
      `Set-Cookie: …; Secure; HttpOnly; SameSite=Lax`. Výjimka: API, které volá skript z jiné adresy
      **s přihlášením** (atribut `cors` s `credentials => 1`), potřebuje `cookie_samesite => "None"`
      (a HTTPS) — pak je ochrana proti CSRF jen na tokenu a na seznamu `origins`
      ([04](04-stranky.md#cors--odpověď-pro-skript-z-jiné-adresy))
- [ ] `pwe.strict_validation => 1` a `pwe.utf8_check => 1` (hodnoty generátoru); `http.allowed_methods`
      jen metody, které web používá
- [ ] `pwe.session_strict => 1` (engine přijme jen id session, které sám vydal) a u webu bez databáze
      `pwe.expire_opts_time` nenulové
- [ ] `http.csp` odpovídá zdrojům, které web opravdu používá (konzole prohlížeče bez `Refused to …`),
      nemá `'unsafe-inline'` a není v režimu `csp_report_only`; `http.hsts` je nastavené a web běží jen
      přes HTTPS
- [ ] SMTP s přihlášením jen přes TLS (`auth_require_tls => 1`, `ssl_verify => 1`); `log.sql_values => 0`
- [ ] load balancer nebo monitoring sleduje `/healthz` ([Sondy](#sondy-healthz))
- [ ] `pwe.request_timeout` je nastavený (o něco méně než `fastcgi_read_timeout` webserveru) a akce,
      které smějí běžet déle, mají atribut `timeout`; dlouhé dotazy omezuje i databáze
- [ ] úlohy cronu jsou akce s atributem `cli` spouštěné `pwe.fcgi --cli …`, ne adresy s tajným klíčem
      ([Úlohy z příkazové řádky](#úlohy-z-příkazové-řádky-cron)); odstávka je vyzkoušená
      (`make maintenance`, [Údržba webu](#údržba-webu))
- [ ] klíče, bez kterých web nesmí běžet (hesla, klíče API), jsou v `pwe.require_conf`
- [ ] hesla přes `PWE_CONF_*` (DB, admin, SMTP: `PWE_CONF_smtp_primary_authpw`), ne v `conf/*`; e-mail ověřit `make smtp-test`
- [ ] soukromé klíče (platební brána, klientské certifikáty) kontejner dostává mountem nebo secretem
      a cestu přes `PWE_CONF_*` — do image webu se nezapékají
      ([Image vlastního webu](#image-vlastního-webu))
- [ ] `log.loglevel => 1`, `logout => "STDERR"` (sbírá Docker/k8s) nebo soubor s rotací
- [ ] ukázkové stránky enginu (`formExamples`, `ajaxExamples`, `responsive`) mimo `core_pages`
- [ ] statiku servíruje webserver (`assets/`, `static/`), zdroje webu nejsou dostupné přes HTTP
      (pod Apachem `.htaccess` z aktuálního generátoru — seznam povolených cest)
- [ ] nahrávání souborů: vypnuté (`pwe.cgi_disableupload => 1`), pokud ho web nepoužívá; jinak
      `saveUploadFile` s omezením typu, velikosti a počtu a webserver posílá `/uploadfile/` jako přílohu
      s `nosniff` (jen obrázky a PDF jako obsah). `uploadfile/` je **trvalý svazek** (ne vrstva
      kontejneru ani `tmpfs`) společný všem kontejnerům webu, webserveru, který soubory vydává, a úlohám
      cronu, které s nimi pracují
- [ ] limit těla requestu: `pwe.cgi_maxfilesize` nejmenší, jaký web potřebuje, a stejná hodnota ve
      webserveru (`client_max_body_size`, Ingress `proxy-body-size`)
- [ ] webserver: `server_name` a výchozí server, který cizí `Host` odmítne; port FastCGI enginu není
      dostupný odjinud než z webserveru
- [ ] repozitář webu má `.gitignore` (dočasná data, `conf/local.env`, soukromé klíče)
- [ ] image webu sestavený z aktuální šablony `Dockerfile` ([Image vlastního webu](#image-vlastního-webu);
      `make check` bez varování o staré šabloně): z kořene repozitáře enginu, z čistého checkoutu verze
      enginu, se kterou byl web ověřen, nad závislostním image připnutým na verzi
      (`--build-arg PWE_IMAGE_TAG=<verze>`, ne výchozí `latest`; tag verze je přepisovatelný — kdo
      potřebuje přesně jeden základ, připne digest, [Registr a tagy](#registr-a-tagy)); image webu má
      vlastní neměnný tag (nebo se nasazuje podle digestu jako u `make k8s-deploy`); web nemá
      vlastní `entrypoint.sh` a popisky `version`/`source`/`licenses` v `Dockerfile` jsou doplněné
- [ ] proces image webu neběží jako root: `Dockerfile` končí `USER 10001:10001` (`make check` bez
      `WARN image webu bezi jako root`); svazky a `tmpfs` přes `ramdisk`, `sessions`, `uploadfile`
      a `log` jsou zapisovatelné pro uid 10001, svazky z dřívějšího image mají změněného vlastníka
      ([Uživatel procesu v image](#uživatel-procesu-v-image)); v Kubernetes `runAsNonRoot: true`
- [ ] `FCGI_SOCKET_PATH`: za webserverem na stejném stroji nebo ve stejném podu jen loopback
      (`127.0.0.1:7779`), u unix socketu práva odpovídají uživateli webserveru
      ([FastCGI socket](#fastcgi-socket)); `fastcgi_keep_conn` vypnuté
- [ ] ukončování: orchestrátor posílá `SIGTERM` a limit na ukončení je delší než nejdelší request
      ([Ukončení procesu](#ukončení-procesu-sigterm))
- [ ] časové pásmo pro požadavky: `fastcgi_param TZ` ve webserveru nebo `/etc/localtime` v kontejneru (samotná proměnná `TZ` platí jen při startu, jinak UTC)
- [ ] `pwe.require_core` odpovídá verzi enginu v image
- [ ] v produkci neběží `pwe-debugger` (ladicí nástroje, překladač, klienti databází) a kontejner
      nemá namountovaný repozitář
- [ ] registr s image webu je z produkce dostupný (soukromý registr: `docker login` /
      `imagePullSecrets`)
- [ ] migrace `dbversion` prošly (log při startu), záloha DB před nasazením nové verze; za poolerem
      v režimu transaction pooling je vypnutý zámek spojení
      ([Migrace schématu při startu](#migrace-schématu-při-startu))
- [ ] HTTPS před nginx a `fastcgi_param HTTPS on` (cookie dostane `Secure` a session id prefix `C1`;
      po změně schématu se session založí znovu)
- [ ] `make check WEB=<web>` bez `FAIL`, průchod stránek bez `[E]` v logu
- [ ] celé sestavení (webserver, procesy enginu, databáze, úloha cronu, svazky) je vyzkoušené mimo
      produkci — vzor pro jeden stroj: [Provozní stack](#provozní-stack-docker-compose)

## Aktualizace enginu

1. V repozitáři enginu přejdi na novou verzi (`PWE/VERSION`, `PWE/CHANGELOG.md` popisuje
   změny; major = změna kontraktu) a sestav nebo stáhni její závislostní image (`make images`).
2. Ve webu zkontroluj `pwe.require_core`, spusť `make check WEB=<web>` a projdi stránky
   (`make run`).
3. Sestav nový image webu z kořene repozitáře enginu — engine se do něj zkopíruje z pracovní kopie,
   závislostní image vybere `PWE_IMAGE_TAG` (`docker build --build-arg PWE_IMAGE_TAG=<nová verze> …`,
   [Image vlastního webu](#image-vlastního-webu)) — a nasaď. Přibyla-li v enginu položka přímo
   v `PWE/`, `make check` upozorní, že ji `Dockerfile` webu nekopíruje; pak ho vygeneruj znovu.

Web má vlastní git; verzi enginu, se kterou byl ověřen, drží v `pwe.require_core`.

### Přechod na verzi 3.2.0

Verze 3.2.0 přidává funkce, které si weby dosud psaly samy, a opravuje několik chyb. **Stávající web
se nezmění, dokud nový atribut, službu nebo klíč nezačne používat**; výjimky jsou v prvních pěti
řádcích tabulky.

| Co se týká webu | Co udělat |
| --- | --- |
| pravidlo `is_zipcode` v `rules` | dřív propustilo každou neprázdnou hodnotu, teď ověřuje 5 číslic — formulář, který na tom stál, začne neplatné PSČ odmítat (záměr opravy) |
| `sendAllEmail(limit => N)` nad frontou v databázi | zprávy se berou v pořadí posledního pokusu, ne podle `mid`; schéma tabulky `mailqueue` se nemění |
| e-mail, který SMTP server odmítne natrvalo (odpověď 5xx — neznámý adresát, příliš velká zpráva) | fronta ho vyřadí hned a správci pošle hlášení s důvodem, dřív ho zkoušela 3 dny. Dřívější chování vrací `email.soft_bounce => 1` — vhodné po dobu ladění nového SMTP serveru ([08](08-sluzby.md#email--fronta-e-mailů)) |
| šablona e-mailu renderovaná přes `$EMAIL->sendTemplate` | nedostává `csrf_token` ani `cookie_id`; vlastní render přes `$WEB->genTmpl` se nemění |
| nahrávání souborů (`$USER->saveUploadFile`) | chybu návštěvníka (nepovolený typ, velikost, počet, existující název) zapisuje úrovní `log.validation_level` (výchozí `[W]`), formulář bez souboru jako `[I]`; `[E]` je jen chyba aplikace. Hlídání logu, které počítalo `[E]` z nahrávání, uprav |
| politika CSP bez `'unsafe-inline'` | nový web ji má z generátoru. Existující web ji zavede postupem z [11](11-uzivatele-a-prava.md#přechod-existujícího-webu-na-politiku-bez-unsafe-inline): odkazy na `pwe.js` a `ajaxprogress.js` s `?v=[% start_time \| uri \| html %]`, nová politika s `http.csp_report_only => 1`, `make check`, průchod webu s konzolí, pak `csp_report_only => 0` |
| JSON API, CORS | atributy stránky `json` a `cors`, `$WEB->printJson`, `$USER->getJsonBody` — nic dalšího ([10](10-ajax.md#json-api)) |
| vydání souboru, podmíněné requesty | `$WEB->sendFile`, `sendData`, `notModified`; soubor mimo `uploadfile/` potřebuje adresář v `pwe.sendfile_roots` |
| čísla, měna, datum, množné číslo, stránkování | filtry `number`, `money`, `date`, `pwe.plural`, `$WEB->paginate` fungují hned; měnu a národní prostředí určují `http.currency` a `http.locale` |
| `http.base_url` | piš ji se schématem (`https://www.example.cz`) — s holým hostem berou `$WEB->absUrl`, kanonické adresy a `sitemap.xml` schéma a host z hlavičky `Host` requestu; `make check` na to u webu se službou `Sitemap` upozorní |
| služby `Cache`, `Http`, `Images`, `Sitemap` | přidej název do `pwe.core_services` (u `Sitemap` i stránku `sitemap` do `pwe.core_pages`) a sekci `cache`, `http_client`, `images`, resp. `sitemap` do `conf/web.conf` — bez sekce platí výchozí hodnoty enginu, ale klíč, který v souboru není, nejde přepsat přes `PWE_CONF_*` ([03](03-struktura-webu.md#confwebconf); vzor: `conf/web.conf` nového webu) |
| e-mail ze šablony, fronta e-mailů bez databáze | `$EMAIL->sendTemplate` funguje hned; web bez databáze přidá `"Email"` do `pwe.core_services` (fronta v `sessions/mailqueue/`), sekce `email` je nepovinná ([08](08-sluzby.md#email--fronta-e-mailů)) |
| režim údržby | klíče `pwe.maintenance`, `maintenance_file`, `maintenance_retry`, `maintenance_allow` a `make maintenance WEB=<web> ARGS='on'`; sonda `/healthz` odpovídá i během údržby ([Údržba webu](#údržba-webu)) |
| úlohy cronu | akce s atributem `cli` a `perl /PWE/PWE/pwe.fcgi --cli page=… func=…` místo adresy s tajným klíčem ([13 — Cookbook §9](13-cookbook.md)) |
| limit doby akce | `pwe.request_timeout` (engine 0 = bez limitu, generátor 60) a atribut `timeout` |
| formuláře a zprávy | `templates/form_field.html`, `$WEB->addMessage`; web s vlastním úložištěm session si nezobrazené zprávy ukládá sám |
| log | `log.format => "json"`, `$LOG->audit` (`log.audit`), hlavička `X-Request-Id` (`http.request_id_header`) |
| účty uživatelů (přihlášení, registrace, zapomenuté heslo) | web s databází: `"account"` do `pwe.core_pages`, `"Email"` a `"Accounts"` do `pwe.core_services`, `"MailQueue"` a `"Account"` do `pwe.core_entities`, kroky migrace (`mailqueue`, `account`, sloupec `session.uid`), napojení služby `UserAccount` a `http.base_url` — postup v [11](11-uzivatele-a-prava.md#zapnutí); nový web to má z `make new … --accounts`. Web s vlastní službou `Accounts` nebo entitou `Account` používá dál své moduly (stejný název ve webu má přednost) |
| souhlas s cookies | sekce `consent` s neprázdným seznamem `categories` a `[% INCLUDE templates/cookie_consent.html %]` v patičce layoutu ([11](11-uzivatele-a-prava.md#souhlas-s-cookies)) |
| hezké adresy | `http.routes` a pravidlo webserveru, které neznámou cestu předá enginu ([Hezké adresy a webserver](#hezké-adresy-a-webserver)); odkazy na soubory v layoutu přes `[% web_root \| html %]` |
| image `pwe-example-*` a vzorová nasazení v Kubernetes | nestaví se ani nepublikují; nasazení, compose a CI nad nimi převeď na image vlastního webu ([Přechod z image vzorových webů](#přechod-z-image-vzorových-webů)) |
| `pwe.require_core` | generátor zapisuje `">=3.2"`; web, který nové API používá, nastaví totéž |

### Přechod na verzi 3.1.0

Verze 3.1.0 jen přidává: hash hesla (`$USER->hashPassword`, `verifyPassword`, `passwordNeedsRehash`,
validátor `is_password`, `make passwd`) a limit počtu pokusů (služba `Throttle`, atribut stránky
`throttle`). **Stávající web se nezmění, dokud si službu nezapne** — bez `Throttle`
v `pwe.core_services` se nic nepočítá a nic neukládá.

| Co chceš použít | Co udělat |
| --- | --- |
| hash hesla | nic — metody `$USER` fungují hned. Klíče `pwe.password_cost` a `pwe.password_min` doplň do `conf/web.conf`, jen když chceš jiné hodnoty než 12 a 10 (nebo je přepisovat přes `PWE_CONF_pwe_*`) |
| limit pokusů, web bez databáze | přidej `"Throttle"` do `pwe.core_services` a sekci `throttle` do `conf/web.conf` ([03](03-struktura-webu.md#sekce-throttle--limit-počtu-pokusů); vzor: `conf/web.conf` nového webu). Počítadlo je v `ramdisk/throttle/` — adresář musí být zapisovatelný pro proces enginu (v image webu z generátoru je) |
| limit pokusů, web s databází | totéž se `storage => "db"` a krok migrace s tabulkou `throttle` do `conf/<driver>.dbversion` ([08](08-sluzby.md#throttle--limit-počtu-pokusů)); `make check` na chybějící tabulku upozorní |
| web ve více kontejnerech | počítadlo v souborech má každý kontejner vlastní (limit × počet kontejnerů) — použij `storage => "db"`, u webu bez databáze limit na vstupu clusteru (ingress-nginx: anotace `nginx.ingress.kubernetes.io/limit-rpm`, nginx: `limit_req`) |
| `pwe.require_core` | web, který API verze 3.1 používá, nastaví `">=3.1"` |

### Přechod na verzi 3.0.0

Verze 3.0.0 je bezpečnostní vydání a **mění výchozí chování** — web psaný pro 2.x projdi podle
oddílu „Změny chování — co zkontrolovat při přechodu z 2.x“ v
[`PWE/CHANGELOG.md`](../PWE/CHANGELOG.md). Co se týká nasazení:

| Oblast | Co se změnilo | Co udělat |
| --- | --- | --- |
| nové klíče konfigurace | `PWE_CONF_*` přepíše jen klíč, který v `conf/web.conf` je; starší web nové klíče nemá | doplň je do `conf/web.conf` podle [03 — Struktura webu](03-struktura-webu.md#confwebconf) (vzor: `conf/web.conf` nového webu z `make new`) |
| CSRF | výchozí hodnota enginu je `http.csrf_check => 0`, generátor zapisuje 1 | zapni ho, až mají formuláře `templates/csrf.html` ([11 — CSRF](11-uzivatele-a-prava.md#csrf)); `make check` na vypnutou ochranu upozorní |
| session cookie | atributy `HttpOnly`, `SameSite=Lax`, `Secure` podle `HTTPS`; bez `http.cookie_domain` platí jen pro aktuální host (dřív `domain` = host z hlavičky `Host`) | webserver musí předávat `HTTPS` ([HTTPS za proxy](#https-za-proxy)); web na více subdoménách nastaví `http.cookie_domain` (hodnota `"host"` = původní chování) |
| spojení poolu | při startu se otevírá jen spojení 0, dalších nejvýš `db_pool` až při použití; proces drží tolik spojení, kolik entit současně potřeboval | nic; limit spojení serveru počítej dál jako procesy × (`db_pool` + 1). Všechna spojení při startu: `db_pool_lazy => 0` v `conf/<profil>.conf` |
| log validace | chyby vstupu návštěvníka (`Invalid rule`, `Not-defined input parameter`, `Invalid input parameter`) mají úroveň `[W]` místo `[E]` | uprav hlídání logu, které je počítalo jako `[E]`; dřívější úroveň vrací `log.validation_level => "error"` |
| resource bundle | soubory `rb*.tmpl` jen se statickými texty se vyhodnotí jednou za proces | nic; web s vlastní kopií `templates/resource_bundle.tmpl` cache nepoužívá, dokud šablonu neupraví podle enginu. Vypnutí: `pwe.rb_cache => 0` |
| nepotvrzený zápis | zápis do databáze bez `commit` se na konci requestu zahodí (`[E] … Uncommitted write rolled back …`) | po nasazení zkontroluj log; do akcí doplň `$DBI->commit` ([09](09-databaze-a-entity.md#transakce-a-pool-spojení)) |
| `Services::DBTable` | služba si nic neukládá: entita `Entities::DBTable` z enginu zmizela, tabulka `dbtable` se nepoužívá, klíče `http.dbtable_cleanup_every` a `http.dbtable_expire_days` zanikly. Dotaz platí vždy ten, který stránka právě předala; stranu, řazení a počet řádků nese adresa requestu. Id tabulky (`tableid`) je její název, ne číslo z databáze | do `conf/<profil>.dbversion` přidej nový poslední krok `DROP TABLE IF EXISTS dbtable;` — nasaď ho, až nad databází neběží žádný proces se starší verzí enginu (ten tabulku ještě potřebuje); z `conf/web.conf` odstraň oba úklidové klíče a `DBTable` z `core_entities` (engine s položkou běží dál — seznam jen povoluje, co se smí načíst); pravidla pro `tableid` změň z čísla na název tabulky (`qr/\Atasks-list\z/`); filtr stránky předávej volbou `appendurl` a čti ho z requestu při každém volání; vykresluje-li tabulku i akce formuláře, uveď volby `page` a `func` výslovně (cíl odkazů se už neukládá při prvním zobrazení); vlastní odkazy a šablony stránkování sestav z `table.pagestate` / `table.orderstate` ([09](09-databaze-a-entity.md#stránkované-tabulky-servicesdbtable)) |
| zápis přes DAO a entity | řetězec `'NULL'`, `'NOW()'`, `'CURRENT_TIMESTAMP'` předaný setteru je hodnota, ne klíčové slovo SQL (dřív se jako klíčové slovo zapsal v každém sloupci — i když ho do formuláře napsal návštěvník); `'NULL'` do číselného sloupce setter odmítne | klíčové slovo z kódu předávej odkazem na skalár: `$E->deleted_at(\'NULL')`, `$E->started(\'NOW()')`. Ve sloupcích typu datum a čas platí řetězec `'NOW()'` / `'CURRENT_TIMESTAMP'` dál; `undef` a `''` znamenají `NULL` (nebo výchozí hodnotu sloupce) jako dřív ([09](09-databaze-a-entity.md#čtení-a-zápis)) |
| metody HTTP | neznámá metoda = 405, `HEAD` bez těla, `OPTIONS` = 204 | web s REST API doplní metody do `http.allowed_methods` a `$self->{'method'}` |
| sonda | `/healthz` (`pwe.health_path`) | případně přesměruj sondy load balanceru ([Sondy](#sondy-healthz)) |
| id session | nový klíč `pwe.session_strict` (engine 0, generátor 1): engine přijme jen id session, které sám vydal | doplň klíč do `conf/web.conf`; po zapnutí dostane návštěvník bez uloženého stavu jednou nové id (přihlášených se netýká — jejich session stav má). Web bez databáze: soubor opts vzniká každému novému návštěvníkovi, nech `pwe.expire_opts_time` |
| CSP a HSTS | nové klíče `http.csp`, `http.csp_report_only`, `http.hsts` (engine neposílá nic, generátor politiku jen pro vlastní zdroje a HSTS na rok) | doplň klíče; politiku zaveď přes `csp_report_only => 1` a doplň cizí zdroje, které web používá ([11](11-uzivatele-a-prava.md#content-security-policy-a-hsts)) |
| uživatel procesu v image webu | šablona `Dockerfile` končí `USER 10001:10001` (od 2026-12-13); starší `Dockerfile` běží dál jako root a `make check` na to upozorní | převezmi nový `Dockerfile` a projdi [Uživatel procesu v image](#uživatel-procesu-v-image): vlastník existujících svazků, `tmpfs` s `uid=10001,gid=10001`, v Kubernetes `runAsNonRoot` |
| šablony hlaviček | `PWE/templates/HttpHeader*.tmpl` zrušeny, hlavičky sestavuje engine | vlastní `templates/HttpHeader<Typ>.tmpl` webu platí dál (určuje stav, typ obsahu a cache); session cookie s novými atributy a bezpečnostní hlavičky k ní engine doplní sám, řádek `Set-Cookie` session ze šablony nahradí |
| image | `pwe-base` už neobsahuje Moose (`libmoose-perl`) | web, který Moose používá, si ho přidá ve svém `Dockerfile` ([Přidání knihovny](#přidání-knihovny)) |
| `pwe.require_core` | generátor zapisuje `">=3.0"` | web, který používá API verze 3.0.0 (`$WEB->redirect`, atribut `method`, …), nastaví totéž |

### Přechod na verzi 2.2.1

Verze 2.2.1 nemění kontrakt stránek ani konfiguraci webu (`pwe.require_core => ">=2.2"` vyhovuje dál),
mění ale chování procesu a uspořádání image. Co zkontrolovat v nasazení:

| Oblast | Co se změnilo | Co udělat |
| --- | --- | --- |
| unix socket | práva jsou skutečných 0770 (dřív kvůli chybě 1402 — připojit se směli „ostatní“) | webserver pod jiným uživatelem mimo skupinu enginu: společná skupina, `FCGI_SOCKET_PERM`, nebo TCP na loopbacku ([FastCGI socket](#fastcgi-socket)) |
| `FCGI_SOCKET_PERM` | čte se osmičkově (dřív ji knihovna `CGI::Fast` četla desítkově) | hodnotu zapsanou desítkově přepiš: `432` → `0660`, `438` → `0666`, `511` → `0777` |
| `FCGI_SOCKET_PATH` | nově i `host:port` | engine za webserverem na stejném stroji nebo v podu přepni na `127.0.0.1:7779` (nepovinné) |
| `SIGTERM` | pořádané ukončení s kódem 0, rozpracovaný request doběhne | limity na ukončení lze zkrátit; `preStop` a vyřazení z provozu před ukončením ponech ([Ukončení procesu](#ukončení-procesu-sigterm)) |
| chyba čekání na request | proces končí kódem 1 a `[E]` v logu (dřív tichý kód 0) | nic; restart obstará orchestrátor |
| zámek migrace | vázaný na databázové spojení, po pádu procesu se start zotaví sám | do `conf/<profil>.conf` staršího webu doplň `dbversion_session_lock => 1` a `dbversion_legacy_lock_wait => 300` (jinak je nejde přepsat proměnnou); za PgBouncerem v režimu transaction pooling a v clusteru Galera zámek spojení vypni ([Migrace schématu při startu](#migrace-schématu-při-startu)) |
| výměna verze za běhu | starší procesy zámek spojení neznají | nenasazuj ve chvíli, kdy starší proces právě migruje, nebo měj `dbversion_legacy_lock_wait` delší než nejdelší krok migrace |
| chyby migrace | selhání zápisu verze, nečitelná tabulka `dbversion` a rozbitý soubor migrací ukončí start chybou (dřív tiché pokračování nebo čekání) | chybu oprav podle hlášky v logu |
| tagy image | jen `<verze>` a `latest`, žádné tagy podle větve | `PWE_IMAGE_TAG=master` → `latest`; vlastní compose a manifesty přepiš na `<verze>` nebo `latest` ([Přechod z tagů podle větve](#přechod-z-tagů-podle-větve)) |
| image | závislostní image bez enginu a webu; image `pwe` a `pwe-static` zrušeny | `pwe-static` → `pwe-base`; přímé `docker compose` s profilem `static` doplň o `PWE_FCGI_IMAGE=pwe-base` ([Přechod z tagů podle větve](#přechod-z-tagů-podle-větve)) |
| `Dockerfile` webu | jediný `FROM` závislostního image (`pwe-<profil>`, bez databáze `pwe-base`) + engine zkopírovaný z repozitáře; `PWE_ENGINE_TAG` a `COPY --from` zanikly | `Dockerfile` vygeneruj znovu (`PWE/tools/new-webapp.pl <web> [--db <profil>] --dir <dočasný adresář>` a převezmi z něj `Dockerfile`; `make check` na starou šablonu upozorní) a image webu sestav z kořene repozitáře ([Dockerfile ze starší šablony](#dockerfile-ze-starší-šablony)) |
| publikace image | jen z výchozí větve a z větví v `PUBLISH_BRANCHES` | má-li publikovat i jiná větev, nastav proměnnou repozitáře ([Pipeline GitHub Actions](#pipeline-github-actions)) |
| Kubernetes | engine jen na `127.0.0.1:7779`; názvy image PWE jsou jako `pweImage` vyhrazené | ve vlastní kopii values přepiš `pweImage` z vyhrazeného názvu (např. `pwe-example-generic`) na název image svého webu ([Kubernetes](#kubernetes)) |

### Přechod z rozložení s adresářem `core/`

Do verze 2.1.0 se adresář enginu jmenoval `core/` (v kontejneru `/PWE/core`), od 2.2.0 je to `PWE/`
(v kontejneru `/PWE/PWE`). Mění se jen cesty; existující web a nasazení je potřeba upravit ručně:

- `Dockerfile` webu: `CMD ["perl", "/PWE/PWE/pwe.fcgi"]` a engine v `/PWE/PWE` — nejjednodušší je
  převzít aktuální šablonu ([Image vlastního webu](#image-vlastního-webu)), která zároveň řeší
  [nové uspořádání image](#přechod-ze-starého-uspořádání-image);
- soubor `vars` webu: `PERL5LIB="$(pwd):/PWE/PWE"`, `PWE_CONF_pwe_core=/PWE/PWE/`;
- nginx: `root /PWE/PWE` pro statiku enginu; vlastní compose/Kubernetes manifesty: `command`,
  `PWE_CONF_pwe_core`, mount `PWE/assets` → `/PWE/PWE/assets`;
- cron úlohy, CI a skripty: `perl /PWE/PWE/pwe.fcgi`, `PWE/tools/*`, `PWE/t/` (nebo `make`);
- image: historické `kukam/pwe-*` z Docker Hubu (engine v `/PWE/core`, zapečené
  `PWE_CONF_pwe_core=/PWE/core`) nahradit dnešními `ghcr.io/kukam/pwe-*` a image webu sestavit znovu
  (oddíl [Image](#image)).

Názvy klíčů v `conf/web.conf` se nemění: `pwe.core_pages`, `core_sites`, `core_services`, `core_entities`,
`pwe.require_core` ani název proměnné `PWE_CONF_pwe_core` se nepřejmenovaly („core“ v nich znamená
kořen enginu, ne název adresáře). Web, který už používá cesty `/PWE/PWE`, má mít
`pwe.require_core => ">=2.2"` — rozložení s `/PWE/PWE` platí až od enginu 2.2.0 a stejnou hodnotu
zapisuje do nového webu generátor (`make new`). Podrobně [`PWE/CHANGELOG.md`](../PWE/CHANGELOG.md).
