# 17 — Nasazení

PWE běží jako FastCGI proces v kontejneru; před ním stojí webserver, který předává requesty a vydává
statiku. Kapitola popisuje závislostní image enginu, webserver, proměnné prostředí, běh procesu, provozní
stack a co zkontrolovat před spuštěním do provozu. Soubory, kterými se web spouští, sestavuje a nasazuje
(`Makefile`, `docker-compose.yml`, `Dockerfile`, hodnoty pro Kubernetes, workflow), jsou v úplném znění
v [kapitole 24](24-prostredi-webu.md).

V kontejnerech je engine v `/PWE` a web v `/web`. Příkazy `make …` jsou cíle Makefile webu.

## Image

Engine publikuje **pět závislostních image** do registru `ghcr.io/kukam`. Je v nich jen Perl, knihovny,
případně ovladač databáze a vstupní skript — **žádný kód enginu ani webu**:

| Image | Obsah | K čemu |
| --- | --- | --- |
| `pwe-base` | Ubuntu 26.04, běhové knihovny enginu, `entrypoint.sh` | web bez databáze; základ ostatních image |
| `pwe-mariadb` | `pwe-base` + `DBD::mysql`, `DBD::MariaDB` | web s MariaDB |
| `pwe-mysql` | `pwe-base` + `DBD::mysql` | web s MySQL |
| `pwe-postgres` | `pwe-base` + `DBD::Pg` | web s PostgreSQL |
| `pwe-debugger` | `pwe-base` + všechny ovladače + ladicí nástroje (`Perl::LanguageServer`, `perlcritic`, `perltidy`, `perldoc`, `cpanm`, klienti databází, `curl`, `cgi-fcgi`) | ladění a testy enginu; do provozu nepatří |

Kód enginu se k nim přidá dvěma způsoby:

- **ve vývojovém stacku** se engine (submodul `PWE/`) i web připojují z pracovní kopie;
- **do image webu** je zkopíruje [`Dockerfile` webu](24-prostredi-webu.md#dockerfile). Image webu tak nese
  přesně tu verzi enginu, na které je submodul.

### Registr a tagy

Každý image má tag **verze enginu** (obsah souboru `VERSION`); nejvyšší verze má i tag `latest`. Web bere
tag z `PWE/VERSION`, takže závislosti odpovídají enginu v submodulu. Kdo potřebuje při každém sestavení
bitově stejný základ, připne ho v `Dockerfile` digestem (`FROM ghcr.io/kukam/pwe-mariadb@sha256:…`).

Hlásí-li Docker `denied`, `manifest unknown` nebo `403 Forbidden`, image v registru nejsou, nebo jsou
soukromé (`docker login ghcr.io`). Vývojový stack si chybějící image sestaví sám z `PWE/docker/Dockerfile`.

### Vydání verze enginu

Verzi určuje soubor `VERSION` (`4.0.0`). Vydá ji workflow `.github/workflows/ci.yml` enginu, jakmile se nová
hodnota dostane do **hlavní větve** — commitem nebo sloučením pull requestu. Nová je verze, ke které ještě
neexistuje tag. Kroky jdou po sobě a chyba v kterémkoli z nich další zastaví:

1. testy enginu v `pwe-base` a weby z dokumentace nad databází v `pwe-mariadb`,
2. sestavení a publikace všech pěti image pro `linux/amd64` a `linux/arm64` s tagem `4.0.0`; nejvyšší verze
   dostane i `latest`,
3. tag gitu `v4.0.0` a release `PWE v4.0.0`.

Ostatní větve, pull requesty a commity bez nové verze jen projdou testy.

**Text release** je zpráva commitu, který v hlavní větvi změnil `VERSION`: první řádek je nadpis, zbytek tělo.
Sloučení pull requestu se squashem dá jeden commit, u merge commitu se vypíšou zprávy všech commitů větve.
Na konec workflow přidá názvy image a odkaz na `CHANGELOG.md`.

Když vydání selže, spusť neúspěšné joby znovu (**Re-run failed jobs**), nebo chybu oprav dalším commitem:
dokud tag neexistuje, workflow se o vydání pokusí znovu. Tag ručně nevytvářej — verzi s tagem
workflow považuje za vydanou.

Lokálně se image sestaví v kořeni enginu:

```bash
VERSION=$(cat VERSION) docker buildx bake -f docker/bake.hcl --load            # všechny
VERSION=$(cat VERSION) docker buildx bake -f docker/bake.hcl --load mariadb    # jen jeden
```

### Co je v `pwe-base`

Vše je z balíčků Ubuntu 26.04 (Perl 5.40):

| Oblast | Balíčky |
| --- | --- |
| jádro enginu | `perl` (celý základní Perl včetně `prove` a `podchecker`), `libcgi-pm-perl`, `libcgi-fast-perl`, `libtemplate-perl`, `libclass-inspector-perl`, `libjson-perl`, `libjson-xs-perl`, `libdbi-perl` |
| e-maily, SMTP a HTTPS | `libmail-rfc822-address-perl`, `cstocs` (i modul `Cz::Cstocs`), `liblwp-mediatypes-perl` (typy příloh; samostatný balíček, `libwww-perl` v image není), `libio-socket-ssl-perl`, `libnet-ssleay-perl`, `libauthen-sasl-perl` (SMTP AUTH `PLAIN`/`LOGIN`), `ca-certificates` |
| programy volané pevnou cestou | `ruby-sass` (stránka `css`: `/usr/bin/sass`), `imagemagick` (`Libs::Pics`: `/usr/bin/identify`, `/usr/bin/convert`) |
| časová pásma | `tzdata` (`/usr/share/zoneinfo`; bez něj nemá proměnná `TZ` žádný účinek) |
| knihovny pro kód webu | `libimage-magick-perl`, `libcrypt-openssl-rsa-perl`, `openssl` (podpisy RSA platební brány), `liburi-perl`, `libhtml-parser-perl` |

Image běží jako `root`, protože nad připojenou pracovní kopií zapisuje do adresářů webu. Image webu
přepíná na neprivilegovaného uživatele ([Uživatel procesu v image](#uživatel-procesu-v-image)).

### Vstupní skript

`/usr/local/bin/entrypoint.sh` (zdroj `docker/entrypoint.sh`) dědí všechny image včetně image webu.
V adresáři webu (je v něm `conf/web.conf`) před spuštěním příkazu:

1. podle `PWE_PROFILE` (`mariadb`, `mysql`, `postgres`) nasměruje symlink `conf/database.conf` na
   `<profil>.conf`. Běžný soubor `conf/database.conf` (vlastní konfigurace webu) nepřepíše; s hodnotou
   `static` nebo bez proměnné nic nemění;
2. založí `ramdisk/templates`, `sessions`, `uploadfile` a `log`.

Start nikdy nepřeruší. Když profil neodpovídá webu nebo image (neznámá hodnota, chybí `conf/<profil>.conf`,
image nemá ovladač databáze), vypíše jeden řádek `[entrypoint] VAROVANI: …` s důvodem.

### Časové pásmo

Image běží v UTC. **Proměnná `TZ` kontejneru nestačí:** platí jen při startu enginu, protože FastCGI při
každém requestu nahradí prostředí parametry od webserveru. Pásmo proto nastav jedním z těchto způsobů:

- webserver ho předá enginu: `fastcgi_param TZ Europe/Prague;`,
- soubor `/etc/localtime` kontejneru: připojením z hostitele (vývojový stack), nebo v `Dockerfile` webu
  před `USER`: `RUN ln -sf /usr/share/zoneinfo/Europe/Prague /etc/localtime`.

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

Knihovnu, kterou potřebuje jeden web, přidej do **`Dockerfile` webu** hned za `FROM` — závislostní image se
kvůli webu nemění:

```dockerfile
RUN apt-get update \
    && apt-get install -y --no-install-recommends libtext-csv-perl \
    && rm -rf /var/lib/apt/lists/*
```

Názvy balíčků: `LWP::UserAgent` = `libwww-perl` (HTTPS `liblwp-protocol-https-perl`), `Data::UUID` =
`libdata-uuid-perl`, `Data::GUID` = `libdata-guid-perl`, `Crypt::OpenSSL::X509` =
`libcrypt-openssl-x509-perl`. Aby knihovna byla i ve vývojovém stacku, dej instrukci `RUN` do vlastního
stage a použij ho ve službě `fcgi`:

```dockerfile
# Dockerfile webu
FROM ${PWE_IMAGE_REGISTRY}/pwe-mariadb:${PWE_IMAGE_TAG} AS knihovny
RUN …
FROM knihovny
COPY --link PWE/assets /PWE/assets
# … dál beze změny
```

```yaml
# docker-compose.yml, služba fcgi: místo řádků image a build
build:
  context: .
  target: knihovny
  args:
    PWE_IMAGE_TAG: ${PWE_IMAGE_TAG:-latest}
```

Do `docker/Dockerfile` enginu patří jen knihovna, bez které neběží engine.

## nginx

Úplná konfigurace vývojového stacku je v [kapitole 24](24-prostredi-webu.md#nginx), provozní
v oddílu [Provozní stack](#provozní-stack-docker-compose). Na čem v nich záleží:

- **`SCRIPT_FILENAME` je cesta z URL** (`fastcgi_param SCRIPT_FILENAME $fastcgi_script_name;`), ne cesta na
  disku. Engine podle ní pozná, jestli jde o stránku (`/`, `/pwe.fcgi`), nebo o statický soubor.
- **Nahrané soubory (`/uploadfile/`) mají vlastní lokaci.** Je to cizí obsah na původu webu: HTML nebo SVG
  od návštěvníka by v prohlížeči spustilo skript s právy webu. Typ proto dostanou jen obrázky a PDF, ostatní
  se stahuje jako příloha s `nosniff` a `Content-Security-Policy: … sandbox`. Totéž nastav v každém
  webserveru, který nahrané soubory vydává. Typy omez i při ukládání
  ([13 — Cookbook](13-cookbook.md#2-upload-souboru)).
- **`fastcgi_param HTTP_PROXY ""`** — hlavička `Proxy` od klienta nesmí do prostředí enginu.
- **`least_conn` a `resolve`** — jeden proces enginu obsluhuje jeden request, proto se vybírá volný proces;
  `resolve` se `zone` a `resolver` (nginx 1.27.3 a novější) zachytí změnu adres kontejnerů bez restartu.
- **`fastcgi_keep_conn` nezapínej.** Spojení, které si drží jeden worker nginx, by blokovalo proces enginu
  pro ostatní.
- **`client_max_body_size`** nastav na `pwe.cgi_maxfilesize` webu, ne víc: engine načte tělo requestu celé
  ještě před kontrolou práv.
- **Adresa klienta.** Engine ji bere jen z `REMOTE_ADDR`; `X-Forwarded-For` nečte, protože ho může poslat
  klient. Běží-li nginx za další proxy, nastav modul real_ip, jinak limit pokusů i logy uvidí všechny
  návštěvníky pod jednou adresou:

  ```nginx
  set_real_ip_from 10.0.0.0/8;          # adresy důvěryhodné proxy
  real_ip_header   X-Forwarded-For;
  real_ip_recursive on;
  ```

- **Id requestu.** `fastcgi_param HTTP_X_REQUEST_ID $request_id;` dá enginu stejné id, jaké má nginx v logu
  ([16 — Log](16-ladeni.md#log)).
- **V provozu navíc**: `server_name` a výchozí server, který cizí `Host` odmítne (`return 444`),
  `fastcgi_param HTTPS on` za proxy s TLS ([HTTPS za proxy](#https-za-proxy)) a `fastcgi_param TZ`.

Bezpečnostní hlavičky stránek (`http.security_headers`, `http.csp`, `http.hsts`) posílá engine; nginx je
přidává jen k souborům, které vydává sám.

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
    alias /web/;             # koren webu - cesta v hlavicce je od nej
}
```

Hlavička nese cestu od kořene webu (`/chranene/uploadfile/faktury/7.pdf`), `Content-Type`,
`Content-Disposition` a `Cache-Control` zůstávají z odpovědi enginu. nginx musí soubory vidět na stejné
cestě — v kontejnerech jako společný svazek. Soubor z `pwe.sendfile_roots` mimo adresář webu posílá
engine dál sám. Klíč nenastavuj tam, kde před enginem nginx s touto `location` není (Apache, režim CGI):
klient by dostal prázdnou odpověď.

## Apache

Apache s `mod_proxy_fcgi` nastav stejně jako nginx: zveřejni jen `/assets/`, `/static/`, `/uploadfile/`,
`favicon.ico` a `robots.txt`, vše ostatní předej enginu se `SCRIPT_FILENAME` jako cestou z URL. Adresář webu
jako celek do prostoru URL nepatří.

Pro případ, že přesto dostupný je, má kostra webu [`.htaccess`](23-kostra-webu.md#soubory-v-kořeni-webu)
jako druhou linii ochrany: seznam povolených cest, vše ostatní Apache odmítne. Vyžaduje `mod_rewrite`
a `AllowOverride FileInfo`; s `AllowOverride None` se soubor nepoužije, proto na něj nespoléhej jako na
jedinou ochranu. Pravidla ověřují testy jako regulární výrazy, na běžícím Apachi ověřená nejsou.

### Hezké adresy a webserver

[Hezké adresy](04-stranky.md#hezké-adresy-httproutes) (`http.routes`) potřebují, aby webserver předal enginu
i adresu, která není souborem ani `pwe.fcgi`:

- **nginx** podle kapitoly 24 to dělá beze změny;
- **Apache, který adresy přepisuje na skript** (`RewriteRule ^ /pwe.fcgi [L]`): engine cestu přečte
  z `REQUEST_URI`. Do `.htaccess` z kostry doplň pravidlo před poslední `RewriteRule`, např.
  `RewriteRule ^(?:clanek|kategorie|kontakt)(?:/|$) pwe.fcgi [L]`. Na běžícím Apachi ověřeno není.

Soubor, který webserver vydává sám (`robots.txt`), má před stejnou cestou z `http.routes` přednost.

## Proměnné prostředí

| Proměnná | Význam |
| --- | --- |
| `PWE_CONF_pwe_home` | adresář webu; image webu ji má zapečenou (`/web`) |
| `PWE_CONF_pwe_core` | kořen enginu (adresář s `pwe.fcgi`); závislostní image ji mají zapečenou (`/PWE`) |
| `PWE_CONF_<sekce>_<klic>` | přepis klíče `web.conf` (`PWE_CONF_log_loglevel=1`). Klíč s polem bere položky oddělené čárkou, klíč s hashem se nepřepisuje; u přepínačů piš `0`/`1`. Podrobně [03](03-struktura-webu.md#confwebconf) |
| `PWE_CONF_<sekce>_<klic>_FILE` | cesta k souboru, jehož obsah je hodnotou klíče — pro Docker secrets a svazky `Secret`. Nečitelný soubor ukončí start chybou; proměnná bez přípony má přednost |
| `PWE_CONF_dbi_<dbid>_<klic>` | přepis připojení k databázi (`PWE_CONF_dbi_db1_host`, `_login`, `_password`, `_database`) a dalších klíčů databáze |
| `FCGI_SOCKET_PATH` | kde engine poslouchá ([FastCGI socket](#fastcgi-socket)); bez ní obslouží jeden request a skončí |
| `FCGI_SOCKET_PERM` | práva unix socketu osmičkově (`0660`), výchozí `0770` |
| `FCGI_LISTEN_QUEUE` | délka fronty čekajících spojení, výchozí 100 |
| `FCGI_DAEMONIZE` | odpojit od terminálu (mimo kontejnery) |
| `PWE_PROFILE` | databáze webu pro [vstupní skript](#vstupní-skript); image webu ji má zapečenou |
| `TZ` | časové pásmo jen pro start enginu a `--cli` ([Časové pásmo](#časové-pásmo)) |

Přepíše se jen klíč, který v konfiguraci existuje. Tajné hodnoty patří do prostředí nebo secretů, ne do
souborů v gitu. Klíče, bez kterých web nesmí běžet, vyjmenuj v `pwe.require_conf`
(`["dbi.db1.password", "web.api_key"]`): chybí-li hodnota, engine skončí hned při startu s jejich názvy
v logu.

```yaml
# docker compose: heslo ze secretu
services:
  fcgi:
    environment:
      PWE_CONF_dbi_db1_password_FILE: /run/secrets/db_password
    secrets: [db_password]
secrets:
  db_password:
    file: ./secrets/db_password.txt
```

## Běh procesu enginu

### FastCGI socket

Socket se otevírá až po připojení k databázi a po migracích schématu; do té doby jsou spojení odmítána.

| `FCGI_SOCKET_PATH` | Kde engine poslouchá |
| --- | --- |
| `:7779` | TCP port 7779 na všech rozhraních |
| `127.0.0.1:7779` | TCP port 7779 jen na daném rozhraní (IP adresa; `localhost` v kontejneru zpravidla neprojde) |
| `/run/pwe/web.sock` | unix socket (starý soubor na téže cestě se smaže) |
| *(nenastavena)* | nikde: engine obslouží jeden request z prostředí a skončí (režim CGI) |

- **FastCGI nemá autentizaci.** Kdo se k portu dostane, podvrhne enginu adresu klienta i HTTPS. Za
  webserverem na stejném stroji nebo ve stejném podu proto poslouchej jen na `127.0.0.1:7779`, v Dockeru
  port nezveřejňuj.
- **Unix socket** má práva 0770: webserver se připojí, jen když běží pod stejným uživatelem nebo ve stejné
  skupině. Jinak nastav `FCGI_SOCKET_PERM=0666` a přístup omez právy adresáře. Neplatná hodnota ukončí start
  chybou.

### Sondy (`/healthz`)

Engine odpovídá na adrese z `pwe.health_path` (výchozí `/healthz`; prázdná hodnota ji vypíná) bez session
a bez volání služeb a stránek:

| Odpověď | Kdy |
| --- | --- |
| `200`, tělo `ok` | proces obsluhuje requesty a odpovídají všechna jeho otevřená databázová spojení |
| `503`, tělo `unavailable` | některé databázové spojení neodpovídá; v logu `[E]` |

Sonda přes webserver ověřuje webserver, engine i databázi najednou. V nasazení pro Kubernetes podle
[kapitoly 24](24-prostredi-webu.md#kubernetes) odpovídá na `/healthz` nginx podu sám a kontejner enginu má
sondu na port 7779.

### Údržba webu

V režimu údržby odpoví engine na každou stránku **503** s hlavičkou `Retry-After` a šablonou
`templates/Maintenance.html` — bez session, služeb a databáze, web jde tedy odstavit i při výpadku databáze.
Statika se vydává dál, akce s atributem `json` dostane chybu ve formátu JSON a `/healthz` odpovídá 200.

| Jak | Kdy se projeví |
| --- | --- |
| soubor příznaku `ramdisk/maintenance` (`pwe.maintenance_file`) | hned |
| `pwe.maintenance => 1` / `PWE_CONF_pwe_maintenance=1` | po startu enginu |

```bash
# v adresáři webu; obsah souboru je volitelně počet sekund pro Retry-After (jinak pwe.maintenance_retry)
echo 900 > ramdisk/maintenance       # zapnout
rm ramdisk/maintenance               # vypnout
```

- `ramdisk/` má každý kontejner vlastní. Web ve více kontejnerech odstav proměnnou a novým nasazením, nebo
  dej `pwe.maintenance_file` na sdílený svazek (absolutní cesta).
- Kdo web vidí i během údržby, určuje `pwe.maintenance_allow` — adresy a sítě
  (`["10.0.0.0/8", "203.0.113.5"]`). Rozhoduje `REMOTE_ADDR`.
- Vlastní stránku údržby dá web do `templates/Maintenance.html`. Dostává `retry_after`, `retry_minutes`
  a běžné proměnné šablon; nesmí potřebovat databázi ani přihlášení.

### Úlohy z příkazové řádky (cron)

Pravidelné a jednorázové úlohy jsou akce stránek s atributem `cli`
([04](04-stranky.md#cli--akce-jen-pro-příkazovou-řádku)), které engine spustí jedním příkazem a skončí:

```bash
perl /PWE/pwe.fcgi --cli page=cron func=minute limit=50
```

Úloha potřebuje stejný image a stejné prostředí jako web; `FCGI_SOCKET_PATH` s `--cli` ignoruje. Na
standardní výstup jde jen tělo odpovědi, log na `STDERR`. Návratový kód `0` = odpověď 2xx/3xx, `4` = 4xx,
`5` = 5xx, jiný = selhal start. Session se neukládá.

```yaml
# Kubernetes
apiVersion: batch/v1
kind: CronJob
metadata: { name: mujweb-minute }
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
              image: ghcr.io/muj-ucet/pwe-mujweb:1.0.0
              args: ["perl", "/PWE/pwe.fcgi", "--cli", "page=cron", "func=minute"]
              envFrom: [{ secretRef: { name: mujweb-env } }]
```

Web se službou `Email` nebo `Accounts` takovou úlohu **potřebuje**: e-maily čekají ve frontě, dokud ji
neodešle akce volající `$EMAIL->sendAllEmail()`
([13 — Cookbook, recept 9](13-cookbook.md#9-volání-stránky-z-příkazové-řádky-cron)).

### HTTPS za proxy

Engine pozná HTTPS **jen** z proměnné requestu `HTTPS` (`on` nebo `1`). Hlavičky `X-Forwarded-Proto` ani
`Forwarded` nečte — může je poslat klient. Končí-li TLS před webserverem, musí ji nastavit webserver:

```nginx
fastcgi_param HTTPS on;                         # webserver je dostupný jen přes proxy s TLS
# nebo podle hlavičky důvěryhodné proxy:
map $http_x_forwarded_proto $pwe_https { default ""; https on; }
…
fastcgi_param HTTPS $pwe_https if_not_empty;
```

Podle `HTTPS` engine volí atribut `Secure` session cookie (`http.cookie_secure => "auto"`), hlavičku
`Strict-Transport-Security`, prefix session id (`C1`, jinak `C0`) a schéma absolutních adres, když
`http.base_url` schéma nemá.

### Ukončení procesu (SIGTERM)

Signál `TERM` ukončí engine pořádaně a s návratovým kódem 0:

| Kdy signál přijde | Co engine udělá |
| --- | --- |
| proces čeká na request | skončí hned |
| běží request | request doběhne a klient dostane celou odpověď; další spojení už engine nepřijme |
| engine startuje | start se přeruší mezi pokusy o připojení nebo mezi kroky migrace; rozběhnutý krok se dokončí |

- Limit na ukončení (`docker stop -t`, `stop_grace_period`, `terminationGracePeriodSeconds`) nastav o něco
  delší než nejdelší request.
- Před ukončením proces vyřaď z provozu (v Kubernetes `preStop` s krátkým čekáním): spojení čekající ve
  frontě socketu dostanou reset a webserver je zopakuje jen u metod, které opakovat smí.
- Do logu se zapíše `PWE server ukoncen signalem TERM`. `USR1` má stejný účinek, `INT` ukončí proces hned.

### Migrace schématu při startu

Engine při startu provede migrace z `conf/<databáze>.dbversion`
([03](03-struktura-webu.md#migrace-schématu-confdriverdbversion)). Startuje-li víc procesů najednou, každý krok
proběhne právě jednou: chrání je zámek vázaný na databázové spojení, který server uvolní sám, když spojení
zanikne. Ostatní procesy na migraci počkají bez časového limitu — `startupProbe` musí nejdelší migraci unést.

- **Pád procesu uprostřed migrace**: další start opuštěný zámek převezme a migraci dokončí; do logu zapíše
  `[E]` s číslem kroku, který mohl zůstat nedokončený. DDL v MySQL a MariaDB není transakční — když
  opakovaný krok selže, zkontroluj schéma ručně a hotový krok zapiš (`UPDATE dbversion SET dbversion = N`).
- **`SIGTERM` během migrace**: rozběhnutý krok se dokončí, další start pokračuje následujícím.
- **Selhání kroku** ukončí start chybou `Dbversion fail id:<N> : …` s textem SQL.
- **Za poolerem v režimu transaction pooling** (PgBouncer) a v clusteru s více zapisovacími uzly (Galera)
  zámek spojení vypni u všech procesů webu: `dbversion_session_lock => 0` v `conf/<databáze>.conf`. Po pádu
  uprostřed migrace je pak potřeba ruční `UPDATE dbversion SET lockid = 0`.

| Klíč `conf/<databáze>.conf` | Výchozí | Význam |
| --- | --- | --- |
| `dbversion_session_lock` | zapnuto | zámek vázaný na databázové spojení; `0` = jen sloupec `dbversion.lockid` |
| `dbversion_legacy_lock_wait` | `300` | po kolika sekundách beze změny převezme proces zámek procesu, který zámek spojení nepoužívá; `0` = nikdy |

| Hláška v logu | Význam |
| --- | --- |
| `[I] Dbversion update to id <N>` | krok `N` proběhl |
| `Dbversion: migraci databaze dbid:<dbid> provadi jiny proces, cekam na zamek spojeni (<n> s)` | čeká se na jiný proces; poprvé `[I]`, pak každých 30 s `[E]` |
| `[E] Dbversion: zamek lockid:<N> … je opusteny … Prebiram ho` | zotavení po pádu; zkontroluj, že start doběhl |
| `[E] Dbversion is locked by lockid:<N> …` | jen bez zámku spojení: když žádný proces nemigruje, uvolni zámek ručně |

Podrobný popis zámku je v [19 — Vnitřní fungování](19-engine-internals.md).

## Provozní stack (docker compose)

Úplný příklad provozu webu s databází na jednom stroji bez Kubernetes: **image webu, nginx, databáze
a úloha cronu**. Tvoří ho čtyři soubory v jednom adresáři — `compose.yml`, `nginx.conf`, `.env`
a `web.env`. Z repozitáře webu se nic nepřipojuje, vše potřebné je v image webu
([24 — Dockerfile](24-prostredi-webu.md#dockerfile)). Příklad je pro web `mujweb` s databází MariaDB.

```yaml
# compose.yml
name: mujweb

x-web: &web                                  # společné pro engine a cron
  image: ghcr.io/muj-ucet/pwe-mujweb:${WEB_VERSION:?}
  env_file: [web.env]
  environment: &web-env
    TZ: Europe/Prague                        # platí při startu a pro --cli; requestům pásmo předává nginx
    PWE_CONF_dbi_db1_password: ${DB_PASSWORD:?}
  read_only: true                            # kód enginu a webu jen pro čtení
  tmpfs:
    - /web/ramdisk:uid=10001,gid=10001
    - /web/log:uid=10001,gid=10001
  volumes:
    - uploadfile:/web/uploadfile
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
          perl /PWE/pwe.fcgi --cli page=cron func=minute || echo "cron minute: kod $$?" >&2
          sleep 60
        done

  static:                                    # jednorázově: statika z image do svazku pro nginx
    image: ghcr.io/muj-ucet/pwe-mujweb:${WEB_VERSION:?}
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
        cp -a /PWE/assets /srv/new/engine/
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
WEB_VERSION=1.0.0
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
docker compose run --rm --no-deps cron perl /PWE/pwe.fcgi --cli page=cron func=day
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
  (`assets/`) z image do svazku, ze kterého ji vydává nginx. Kopie vzniká vedle a adresář se
  vymění přejmenováním, takže nginx nikdy nevidí rozpracovaný stav.
- **`uploadfile`** je trvalý svazek společný replikám enginu, úloze cronu a nginx (ten ho má jen pro
  čtení a soubory vydává jako cizí obsah, [nginx](#nginx)).
  Nový svazek převezme vlastníka uid 10001 z image.
- **Souborový systém kontejnerů enginu je jen pro čtení**; zapisovat jde do `uploadfile` a do `ramdisk`
  a `log` v paměti (`tmpfs`). `ramdisk` má každý kontejner vlastní: přeložené šablony, cache služby
  `Cache` a soubor příznaku údržby proto platí jen pro jeden kontejner (odstávka všech replik:
  `PWE_CONF_pwe_maintenance=1` ve `web.env` a `docker compose up -d`, [Údržba webu](#údržba-webu)).
  Session, počítadlo pokusů a fronta e-mailů jsou u webu s databází v databázi, tedy společné.
- **`cron`** pouští každou minutu akci `cli` ([Úlohy z příkazové řádky](#úlohy-z-příkazové-řádky-cron))
  ve stejném image a se stejným prostředím jako web — bez ní neodejde žádný e-mail z fronty. Smyčka
  nahrazuje cron hostitele; úlohy s jiným rytmem pouští cron hostitele příkazem `docker compose run`.
  Stránku `cron` s akcemi `minute` a `day` si web píše sám
  ([13 — Cookbook, recept 9](13-cookbook.md#9-volání-stránky-z-příkazové-řádky-cron)); web, který ji nemá,
  hlásí v logu `cron minute: kod 4` — službu `cron` v něm vypusť.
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

**Nová verze webu**: zvyš `VERSION`, workflow publikuje image s novým tagem; pak změň `WEB_VERSION` v `.env` a spusť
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

Hodnoty chartu `nxs-universal-chart`, vzor hesel a cíle `make k8s-*` jsou v
[kapitole 24](24-prostredi-webu.md#kubernetes). Zásady nasazení:

- **Jeden pod = nginx a engine.** Engine poslouchá jen na `127.0.0.1:7779`, takže z jiných podů dostupný
  není ani tam, kde se `NetworkPolicy` neuplatní.
- **Kontext clusteru je vždy výslovný** (`KUBE_CONTEXT`); aktuální kontext `kubectl` Makefile nepoužije.
- **Sondy:** `startupProbe` kryje připojení k databázi a migrace, `preStop` dává ingressu čas pod vyřadit.
- **Omezení kontejneru:** `runAsNonRoot`, `readOnlyRootFilesystem` se zapisovatelnými `ramdisk`, `sessions`,
  `uploadfile` a `log`, `allowPrivilegeEscalation: false`, žádná linuxová oprávnění.
- **Hesla a soukromé klíče** dostává pod ze `Secret`, ne z image.
- **Úlohy cronu** jsou `CronJob` se stejným image ([Úlohy z příkazové řádky](#úlohy-z-příkazové-řádky-cron)).

## Běh bez Dockeru

Engine potřebuje Perl s moduly ze stage `base` v `docker/Dockerfile`, ovladač databáze ze stage profilu a pro
`Libs::Pics` a stránku `css` programy `identify`, `convert` a `sass`:

```bash
cd /srv/mujweb
PWE_CONF_pwe_home=$PWD/ PWE_CONF_pwe_core=$PWD/PWE/ FCGI_SOCKET_PATH=/run/pwe/mujweb.sock perl PWE/pwe.fcgi
```

V `systemd` nastav službě skupinu webserveru (`User=pwe`, `Group=www-data`), aby se připojil k unix socketu
([FastCGI socket](#fastcgi-socket)), a symlink `conf/database.conf` založ ručně — vstupní skript image tu není.

## Uživatel procesu v image

Image webu spouští engine pod uid a gid **10001** (`USER 10001:10001` v `Dockerfile`). Zapisovat smí jen do
`ramdisk`, `sessions`, `uploadfile` a `log`; kód enginu, kód webu ani `conf/` přepsat nemůže.

| Situace | Co udělat |
| --- | --- |
| nový pojmenovaný svazek přes pracovní adresář | nic, prázdný svazek převezme vlastníka z image |
| adresář hostitele nebo svazek vlastněný rootem | jednou `chown -R 10001:10001` |
| `tmpfs` přes pracovní adresář | `<adresář>:uid=10001,gid=10001` |
| Kubernetes | `runAsNonRoot: true`, u trvalého svazku `fsGroup: 10001` |
| unix socket FastCGI | adresář socketu zapisovatelný pro uid 10001, webserver ve skupině socketu |
| přepnutí databáze za běhu (`-e PWE_PROFILE=…`) | nejde, `conf/` procesu nepatří; databázi určuje sestavení image |
| stránka `css` s překladem SCSS | `css.scss_out` nasměruj do `ramdisk/`, nebo styl přelož při sestavení |

## Produkční checklist

Aplikace:

- [ ] `pwe.development` je 0 a web nemá skupinu `admin` pro každého návštěvníka
- [ ] ukázkové stránky enginu (`formExamples`, `ajaxExamples`, `responsive`) nejsou v `pwe.core_pages`
- [ ] unikátní `http.cookie_name`, skutečné `web.email_admin` a `http.base_url` **včetně schématu**
      (`https://www.example.cz`) — bez něj berou odkazy v e-mailech a `sitemap.xml` adresu z hlavičky `Host`
- [ ] `http.csrf_check => 1`, každý formulář s metodou POST vkládá `templates/csrf.html`, akce, které mění
      data, mají `$self->{'method'}->{<akce>} = ['POST']`
- [ ] `pwe.strict_validation => 1`, `pwe.utf8_check => 1`, `pwe.session_strict => 1`
- [ ] `http.csp` odpovídá zdrojům webu (konzole prohlížeče bez `Refused to …`), nemá `'unsafe-inline'` a není
      v režimu `csp_report_only`; `http.hsts` je nastavené
- [ ] hesla jsou uložená jen jako hash (`$USER->hashPassword`, do konfigurace `make hash`); přihlášení, obnova
      hesla a formuláře odesílající e-mail mají limit pokusů (atribut `throttle`)
- [ ] nahrávání souborů je vypnuté (`pwe.cgi_disableupload => 1`), nebo `saveUploadFile` omezuje typ, velikost
      a počet
- [ ] `pwe.request_timeout` je o něco menší než `fastcgi_read_timeout`; delší akce mají atribut `timeout`
- [ ] `pwe.require_core` odpovídá verzi enginu v submodulu
- [ ] `make check` projde a při průchodu webem není v logu `[E]`

Konfigurace a hesla:

- [ ] hesla jen přes `PWE_CONF_*` nebo secrety; povinné klíče jsou v `pwe.require_conf`
- [ ] soukromé klíče dostává kontejner mountem nebo ze secretu a cestu k nim přes `PWE_CONF_*`
- [ ] SMTP s přihlášením jen přes TLS (`auth_require_tls => 1`, `ssl_verify => 1`), `log.sql_values => 0`
- [ ] `log.loglevel => 1`, `log.logout => "STDERR"`

Provoz:

- [ ] image webu je sestavený z tagu verze enginu a má vlastní neměnný tag; proces neběží jako root
- [ ] webserver má `server_name` a cizí `Host` odmítá, předává `HTTPS`, `TZ` a skutečnou adresu klienta
- [ ] port FastCGI enginu není dostupný odjinud než z webserveru, `fastcgi_keep_conn` je vypnuté
- [ ] `/uploadfile/` se posílá jako příloha s `nosniff`; `uploadfile/` je trvalý svazek společný všem
      kontejnerům webu, webserveru i úlohám cronu
- [ ] web ve více kontejnerech má session i počítadlo pokusů v databázi (`throttle.storage => "db"`)
- [ ] úlohy cronu jsou akce s atributem `cli`; web se službou `Email` nebo `Accounts` má úlohu, která odesílá
      frontu e-mailů
- [ ] limit na ukončení procesu je delší než nejdelší request, monitoring sleduje `/healthz`
- [ ] databáze a `uploadfile/` se zálohují; migrace prošly na kopii dat
- [ ] v produkci neběží `pwe-debugger` a kontejner nemá připojenou pracovní kopii

## Aktualizace enginu

```bash
git -C PWE fetch --tags
git -C PWE checkout v4.0.0     # tag nové verze
make check && make run
```

1. V [`CHANGELOG.md`](../CHANGELOG.md) projdi změny od dosavadní verze (major = změna kontraktu).
2. Přepni submodul na tag, uprav `pwe.require_core` a projdi web.
3. Zvyš `VERSION` webu a submodul i verzi zapiš do gitu společně — workflow webu vydá image s novým enginem.

## Přechod webu na verzi 4.0.0

Od verze 4.0.0 je engine v kořeni svého repozitáře a weby ho používají jako git submodul. Kontrakt stránek,
služeb, vzhledů ani entit se nemění.

| Co se týká webu | Co udělat |
| --- | --- |
| umístění enginu | v kořeni repozitáře webu `git submodule add https://github.com/kukam/PWE.git PWE` a přepnout na tag verze |
| `Makefile`, `docker-compose.yml`, `Dockerfile`, hodnoty pro Kubernetes, `.dockerignore` | patří webu: převezmi je z [kapitoly 24](24-prostredi-webu.md) a nahraď názvy |
| cesty v kontejneru | web je v `/web` (dřív `/PWE/webapps/<web>`), engine zůstává v `/PWE`; uprav mounty, svazky a vlastní konfiguraci webserveru |
| nástroje enginu (`make new`, `make module`, `make check`, `make passwd`) | nejsou: kostru dává [kapitola 23](23-kostra-webu.md), kontrolu `make check` webu, hash hesla `make hash` |
| tagy image | odpovídají verzi enginu (`4.0.0`), git tag je `v4.0.0`; `latest` je nejvyšší vydaná verze |
| `pwe.require_core` | `">=4.0"` |

Změny starších verzí (3.x a 2.x) jsou v [`CHANGELOG.md`](../CHANGELOG.md).
