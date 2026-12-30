# 24 — Prostředí webu

Soubory, se kterými se web spouští, sestavuje do image a nasazuje: Makefile, vývojový stack v Docker
Compose, `Dockerfile`, hodnoty pro Kubernetes a workflow, které vydá image. Engine je nemá — patří do
repozitáře webu a web si je upravuje podle sebe. Samotný web je v [kapitole 23](23-kostra-webu.md).

Soubory jsou v úplném znění pro web s databází MariaDB. Web bez databáze a jiné databáze mají rozdíly
v oddílech [Web bez databáze](#web-bez-databáze) a [MySQL a PostgreSQL](#mysql-a-postgresql).

| Soubor | K čemu je |
| --- | --- |
| [`Makefile`](#makefile) | příkazy webu |
| [`docker-compose.yml`](#docker-composeyml), [`docker/nginx.conf.template`](#nginx) | vývojový stack |
| [`Dockerfile`](#dockerfile), [`.dockerignore`](#dockerignore) | image webu |
| [`VERSION`, `.github/workflows/image.yml`](#verze-a-vydání-image) | vydání image s tagem verze |
| [`kubernetes/`](#kubernetes) | hodnoty chartu a vzor hesel |
| [`.gitignore`](#gitignore) | co nepatří do gitu |
| [`AGENTS.md`, `CLAUDE.md`, `README.md`](#pokyny-a-popis-webu) | pokyny pro AI asistenty a popis webu |

## Co nahradit

| Text | Čím |
| --- | --- |
| `mujweb` | název webu (malá písmena, číslice, pomlčka): název stacku, image `pwe-mujweb` i releasu v Kubernetes |
| `ghcr.io/muj-ucet` | registr a účet, kam se image webu nahrává; workflow ho odvozuje z vlastníka repozitáře |
| `mujweb.example.com` | veřejná adresa webu |
| `Můj web` | název webu v `README.md` |

## Závislostní image enginu

Engine publikuje image `ghcr.io/kukam/pwe-<profil>:<verze enginu>`, ve kterých je jen Perl, knihovny
a ovladač databáze — žádný kód enginu ani webu. Vývojový stack do nich připojuje engine a web
z pracovní kopie, `Dockerfile` webu je do image zkopíruje. Tag určuje soubor `PWE/VERSION`, verze
závislostí proto vždy odpovídá enginu v submodulu. Když image v registru není, `make run` ho sestaví
z `PWE/docker/Dockerfile`. Přehled image: [17 — Nasazení](17-nasazeni.md#image).

## Makefile

<!-- pwe-web: prostredi | soubor Makefile -->
```make
# Prikazy webu. Vyzaduji Docker (docker compose) a engine v submodulu PWE/.
#
#   make run                    spusti web na http://127.0.0.1:7778/ (posta http://127.0.0.1:8025/)
#   make stop                   zastavi web; make clean smaze i data (databaze, nahrane soubory)
#   make restart                restart enginu po zmene souboru .pm
#   make logs                   log enginu
#   make check                  kompilace vsech modulu webu (perl -c) a request na uvodni stranku
#   make cgi Q='page=default&func=default'     jeden request, odpoved i s hlavickami
#   make cli Q='page=cron&func=minute'         akce z prikazove radky (atribut stranky cli)
#   make hash                   zepta se na heslo a vypise jeho hash do konfigurace
#   make debug                  spusti i ladici kontejner (http://127.0.0.1:7778/debug.cgi)
#   make image                  sestavi image webu s tagem z VERSION (vydani dela .github/workflows/image.yml)
#   make k8s-image|k8s-template|k8s-deploy|k8s-status     nasazeni do Kubernetes, viz kubernetes/values.yml
#
NAME      = mujweb
Q        ?= page=default&func=default
# zavislostni image maji tag verze enginu
export PWE_IMAGE_TAG ?= $(shell cat PWE/VERSION 2>/dev/null)

# mistni nastaveni nasazeni: IMAGE, KUBE_CONTEXT (neni v gitu)
-include kubernetes/local.env
IMAGE     ?= ghcr.io/muj-ucet/pwe-$(NAME)
IMAGE_TAG ?= $(shell cat VERSION)
NAMESPACE ?= $(NAME)
CHART      = oci://registry.nixys.ru/nuc/nxs-universal-chart --version 3.2.2
VALUES     = -f kubernetes/values.yml $(if $(wildcard kubernetes/secrets.yml),-f kubernetes/secrets.yml) \
             --set-string generic.image=$(IMAGE) --set-string generic.imageTag=$(IMAGE_TAG)
# cluster se vybira jen vyslovne, aktualni kontext kubectl se nepouziva
context    = $(or $(KUBE_CONTEXT),$(error Zadej KUBE_CONTEXT=<kontext> (kubernetes/local.env)))

# jednorazovy kontejner enginu; bez FCGI_SOCKET_PATH engine obslouzi jeden request a skonci
ONCE = docker compose run --rm -T
CGI  = env -u FCGI_SOCKET_PATH REQUEST_METHOD=GET SCRIPT_FILENAME=/pwe.fcgi REMOTE_ADDR=127.0.0.1 HTTP_HOST=localhost

.PHONY: help run stop clean restart logs check cgi cli hash debug image k8s-image k8s-template k8s-deploy k8s-status

help:
	@sed -n '/^#/!q;s/^# \{0,1\}//p' Makefile

PWE/VERSION:
	$(error Chybi engine v PWE/ - spust: git submodule update --init)

run: PWE/VERSION
	docker compose up -d --remove-orphans

stop:
	docker compose --profile debug down

clean:
	docker compose --profile debug down -v

restart:
	docker compose restart fcgi

logs:
	docker compose logs -f fcgi

check: PWE/VERSION
	$(ONCE) --no-deps fcgi sh -c 'for f in $$(find Pages Services Sites Entities -name "*.pm"); do perl -I/web -I/PWE -c "$$f" || exit 1; done'
	$(ONCE) fcgi $(CGI) QUERY_STRING='page=default&func=default' perl /PWE/pwe.fcgi \
	| awk '/^Status:/ {print; bad = 1} /^Content-Type:/ {ok = 1} END {if (ok && !bad) print "OK uvodni stranka"; exit(bad || !ok)}'

cgi:
	$(ONCE) fcgi $(CGI) QUERY_STRING='$(Q)' perl /PWE/pwe.fcgi

cli:
	$(ONCE) fcgi perl /PWE/pwe.fcgi --cli $(foreach p,$(subst &, ,$(Q)),'$(p)')

hash:
	@printf 'Heslo: ' >&2; stty -echo; read -r p; stty echo; echo >&2; \
	printf '%s' "$$p" | $(ONCE) --no-deps fcgi perl -I/PWE -MLibs::Password -e 'print Libs::Password::hash(scalar(<STDIN>)), "\n"'

debug: PWE/VERSION
	docker compose --profile debug up -d --remove-orphans

image: PWE/VERSION
	docker build --build-arg PWE_IMAGE_TAG=$(PWE_IMAGE_TAG) -t $(IMAGE):$(IMAGE_TAG) .

k8s-image: PWE/VERSION
	docker build --platform linux/amd64 --build-arg PWE_IMAGE_TAG=$(PWE_IMAGE_TAG) -t $(IMAGE):$(IMAGE_TAG) --push .

k8s-template:
	helm template $(NAME) $(CHART) --namespace $(NAMESPACE) $(VALUES)

k8s-deploy:
	helm upgrade --install $(NAME) $(CHART) --kube-context $(context) --namespace $(NAMESPACE) --create-namespace --wait --timeout 10m $(VALUES)

k8s-status:
	kubectl --context $(context) --namespace $(NAMESPACE) get pods,services,ingress,pvc
```

## Vývojový stack

### docker-compose.yml

<!-- pwe-web: prostredi | soubor docker-compose.yml -->
```yaml
# Vyvojovy stack webu na http://127.0.0.1:7778/. Engine (submodul PWE/) je v kontejnerech v /PWE, web v /web,
# oboji mountem z pracovni kopie. Porty posloucha jen 127.0.0.1: databaze i posta maji vychozi hesla.
name: mujweb

services:
  fcgi:
    # jen zavislosti enginu (Perl, knihovny, ovladac databaze); neni-li image v registru, sestavi se z PWE/docker
    image: ${PWE_IMAGE_REGISTRY:-ghcr.io/kukam}/pwe-mariadb:${PWE_IMAGE_TAG:-latest}
    build:
      context: ./PWE
      dockerfile: docker/Dockerfile
      target: mariadb
    restart: unless-stopped
    # jeden proces enginu obsluhuje jeden request
    deploy:
      replicas: 3
    depends_on:
      mariadb:
        condition: service_healthy
    working_dir: /web
    command: ["perl", "/PWE/pwe.fcgi"]
    environment: &pwe-environment
      PWE_PROFILE: mariadb
      PWE_CONF_pwe_home: /web
      PWE_CONF_pwe_core: /PWE
      FCGI_SOCKET_PATH: ":7779"
    env_file: &pwe-env-file
      # mistni nastaveni a hesla (PWE_CONF_<sekce>_<klic>), neni v gitu
      - path: conf/local.env
        required: false
    volumes: &pwe-volumes
      - .:/web
      - ./PWE:/PWE
      - uploadfile:/web/uploadfile
      - sessions:/web/sessions
      # casove pasmo: promennou TZ by FastCGI v requestu nahradilo prostredim od nginx
      - /etc/localtime:/etc/localtime:ro

  webproxy:
    image: nginx:stable
    restart: unless-stopped
    depends_on:
      - fcgi
    # cas startu nginx dostava engine jako APACHE_START_TIME (verze statiky v odkazech, start_time v sablonach)
    entrypoint: ["sh", "-c", "PWE_START_TIME=$$(date +%s) exec /docker-entrypoint.sh nginx -g 'daemon off;'"]
    environment:
      NGINX_ENVSUBST_FILTER: ^PWE_
    ports:
      - "${WEB_BIND:-127.0.0.1}:${WEB_PORT:-7778}:80"
    volumes:
      - ./docker/nginx.conf.template:/etc/nginx/templates/default.conf.template:ro
      - ./static:/web/static:ro
      - ./PWE/assets:/PWE/assets:ro
      - uploadfile:/web/uploadfile:ro

  mariadb:
    image: mariadb:11.8
    restart: unless-stopped
    environment:
      MARIADB_RANDOM_ROOT_PASSWORD: "1"
      MARIADB_DATABASE: pwe
      MARIADB_USER: pwe
      MARIADB_PASSWORD: pwe
    healthcheck:
      test: ["CMD", "healthcheck.sh", "--connect", "--innodb_initialized"]
      interval: 2s
      timeout: 5s
      retries: 60
    ports:
      - "127.0.0.1:${DB_PORT:-7776}:3306"
    volumes:
      - mariadb:/var/lib/mysql

  # zachyti odeslane e-maily: PWE_CONF_smtp_primary_host=mailpit, PWE_CONF_smtp_primary_port=1025
  mailpit:
    image: axllent/mailpit:latest
    restart: unless-stopped
    ports:
      - "127.0.0.1:${MAILPIT_PORT:-8025}:8025"

  # kontejner pro debugger ve VS Code (make debug)
  debugger:
    image: ${PWE_IMAGE_REGISTRY:-ghcr.io/kukam}/pwe-debugger:${PWE_IMAGE_TAG:-latest}
    build:
      context: ./PWE
      dockerfile: docker/Dockerfile
      target: debugger
    profiles: [debug]
    init: true
    command: ["sleep", "infinity"]
    working_dir: /web
    environment: *pwe-environment
    env_file: *pwe-env-file
    volumes: *pwe-volumes

volumes:
  uploadfile:
  sessions:
  mariadb:
```

Místní nastavení je v `conf/local.env` (není v gitu), například vývojový režim, adresa pro absolutní
odkazy a odesílání pošty do Mailpitu. Klíč, který má proměnná přepsat, musí být v `conf/web.conf`:

```bash
PWE_CONF_pwe_development=1
PWE_CONF_http_base_url=http://127.0.0.1:7778
PWE_CONF_smtp_primary_host=mailpit
PWE_CONF_smtp_primary_port=1025
```

### nginx

<!-- pwe-web: prostredi | soubor docker/nginx.conf.template -->
```nginx
# Webserver vyvojoveho stacku. Promenne PWE_* dosazuje image nginx pri startu, ostatni patri nginx.

# Nahrane soubory: obrazky se zobrazi, vse ostatni se nabidne ke stazeni.
map $uri $pwe_upload_disposition {
    default                                  attachment;
    ~*\.(?:png|jpe?g|gif|webp|avif)$         '';
}

# Adresy kontejneru se zjistuji prubezne z DNS Dockeru (kontejner fcgi muze po restartu dostat jinou).
resolver 127.0.0.11 valid=5s ipv6=off;

upstream pwe {
    zone pwe 64k;
    # jeden proces enginu obsluhuje jeden request, proto se vybira volny proces
    least_conn;
    server fcgi:7779 max_fails=0 resolve;
}

server {
    listen 80;
    server_tokens off;
    # nejvetsi telo requestu; vlastni limit webu je pwe.cgi_maxfilesize
    client_max_body_size 10m;

    include fastcgi_params;
    fastcgi_param SCRIPT_FILENAME $fastcgi_script_name;
    fastcgi_param APACHE_START_TIME ${PWE_START_TIME};
    # hlavicka Proxy od klienta nesmi do prostredi enginu jako HTTP_PROXY (httpoxy)
    fastcgi_param HTTP_PROXY "";

    location / {
        gzip off;
        fastcgi_pass pwe;
    }

    location = /debug.cgi {
        gzip off;
        set $pwe_debugger debugger:7779;
        fastcgi_pass $pwe_debugger;
    }

    # soubory zacinajici teckou se neserviruji, krome .well-known; lokace musi byt pred statikou
    location ~ /\.(?!well-known/) {
        return 404;
    }

    # Nahrane soubory jsou cizi obsah: nikdy se neposilaji jako HTML, SVG ani JavaScript.
    location ^~ /uploadfile/ {
        root /web;
        location ~ /\. {
            return 404;
        }
        types {
            image/png       png;
            image/jpeg      jpg jpeg;
            image/gif       gif;
            image/webp      webp;
            image/avif      avif;
            application/pdf pdf;
        }
        default_type application/octet-stream;
        add_header X-Content-Type-Options nosniff always;
        add_header Content-Security-Policy "default-src 'none'; sandbox" always;
        add_header Content-Disposition $pwe_upload_disposition always;
        try_files $uri =404;
        expires 7d;
    }

    # statika: nejdriv static/ webu, pak assets/ enginu
    location ~ ^/(assets|static)/ {
        root /web;
        try_files $uri @engine;
        add_header X-Content-Type-Options nosniff always;
        expires 7d;
    }

    location @engine {
        root /PWE;
        add_header X-Content-Type-Options nosniff always;
        expires 7d;
    }
}
```

## Image webu

### Dockerfile

<!-- pwe-web: prostredi | soubor Dockerfile -->
```dockerfile
# Image webu = zavislosti (pwe-mariadb: Perl, knihovny enginu, ovladac databaze) + engine v /PWE + web v /web.
# Sestaveni v koreni webu: make image. Co se do image nedostane, urcuje .dockerignore.
ARG PWE_IMAGE_REGISTRY=ghcr.io/kukam
ARG PWE_IMAGE_TAG=latest
FROM ${PWE_IMAGE_REGISTRY}/pwe-mariadb:${PWE_IMAGE_TAG}

# engine: jen to, co potrebuje za behu
COPY --link PWE/assets /PWE/assets
COPY --link PWE/templates /PWE/templates
COPY --link PWE/Entities /PWE/Entities
COPY --link PWE/Services /PWE/Services
COPY --link PWE/Sites /PWE/Sites
COPY --link PWE/Pages /PWE/Pages
COPY --link PWE/Libs /PWE/Libs
COPY --link PWE/pwe.fcgi PWE/debug.cgi PWE/favicon.ico PWE/VERSION PWE/LICENSE /PWE/
# web bez submodulu s enginem
COPY --link --exclude=PWE . /web

# image je vzdy v provoznim rezimu (vyvojovy rezim dava skupinu admin kazdemu navstevnikovi)
ENV PWE_CONF_pwe_core=/PWE \
    PWE_CONF_pwe_home=/web \
    PWE_CONF_pwe_development=0 \
    PWE_PROFILE=mariadb
LABEL org.opencontainers.image.title="mujweb" \
      org.opencontainers.image.description="Web mujweb nad PWE (Perl Web Engine)" \
      org.opencontainers.image.version="" \
      org.opencontainers.image.source="" \
      org.opencontainers.image.licenses=""
WORKDIR /web

# Engine nebezi jako root a zapisovat smi jen do techto ctyr adresaru; svazek pripojeny pres ne musi
# byt zapisovatelny pro uid 10001.
RUN set -eu; \
    mkdir -p ramdisk/templates sessions uploadfile log; \
    ln -sfn mariadb.conf conf/database.conf; \
    chown -R 10001:10001 ramdisk sessions uploadfile log
USER 10001:10001

# vstupni skript (entrypoint) se dedi ze zavislostniho image
CMD ["perl", "/PWE/pwe.fcgi"]
```

Knihovnu, kterou potřebuje jen web, přidej do `Dockerfile` před `USER`
([17 — Přidání knihovny](17-nasazeni.md#přidání-knihovny)). Pro vývojový stack pak v `docker-compose.yml`
použij místo závislostního image vlastní stage se stejnou knihovnou.

### .dockerignore

<!-- pwe-web: prostredi | soubor .dockerignore -->
```gitignore
# Co se nedostane do image webu.
**/.git
/.github
**/.vscode
**/.claude
**/.DS_Store
/.gitmodules
/.gitignore
/.dockerignore
/AGENTS.md
/CLAUDE.md
/Makefile
/Dockerfile
/docker-compose.yml
/docker
/kubernetes

# docasna data a mistni nastaveni
/ramdisk
/log
/sessions
/uploadfile
/conf/local.env
/conf/database.conf

# soukrome klice a promenne prostredi dostava kontejner mountem nebo jako Secret
**/*.env
**/*.pem
**/*.key
**/*.p12
**/*.pfx
**/*.jks
**/*.keystore
**/id_rsa
**/id_dsa
**/id_ecdsa
**/id_ed25519

# casti enginu, ktere za behu nepotrebuje
/PWE/docker
/PWE/docs
/PWE/t
```

## Verze a vydání image

Web má vlastní verzi v souboru `VERSION`, nezávislou na verzi enginu:

<!-- pwe-web: prostredi | soubor VERSION -->
```text
1.0.0
```

Workflow se spustí po commitu do větve `main`, který změní `VERSION`, a publikuje image webu s touto
verzí a s tagem `latest`. Vydanou verzi nepřepíše. Engine bere ze submodulu a kontroluje, že submodul
je na tagu verze enginu — jen k němu existují závislostní image.

<!-- pwe-web: prostredi | soubor .github/workflows/image.yml -->
```yaml
# Image webu ghcr.io/<vlastnik>/pwe-mujweb:<VERSION> = zavislosti + engine ze submodulu PWE/ + web.
# Spousti se jen pri zmene souboru VERSION ve vetvi main.
name: Image

on:
  push:
    branches: [main]
    paths: [VERSION]

permissions:
  contents: read
  packages: write

concurrency:
  group: image
  cancel-in-progress: false

jobs:
  image:
    runs-on: ubuntu-latest
    timeout-minutes: 30
    defaults:
      run:
        shell: bash
    steps:
      # PWE_TOKEN: pristup ke cteni repozitare enginu; potreba jen tehdy, kdyz je repozitar soukromy
      - name: Checkout
        uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          submodules: true
          token: ${{ secrets.PWE_TOKEN || github.token }}

      # Submodul musi byt na tagu verze enginu: k nemu existuji zavislostni image.
      - name: Versions
        id: version
        env:
          OWNER: ${{ github.repository_owner }}
        run: |
          set -euo pipefail
          version="$(tr -d '[:space:]' < VERSION)"
          engine="$(tr -d '[:space:]' < PWE/VERSION)"
          if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
            echo "::error file=VERSION::VERSION nema tvar X.Y.Z"
            exit 1
          fi
          tag="$(git -C PWE ls-remote --tags origin "refs/tags/v$engine" "refs/tags/v$engine^{}" | tail -n 1 | cut -f 1)"
          if [ "$tag" != "$(git -C PWE rev-parse HEAD)" ]; then
            echo "::error::Submodul PWE neni na tagu v$engine"
            exit 1
          fi
          owner="$(printf '%s' "$OWNER" | tr '[:upper:]' '[:lower:]')"
          {
            echo "version=$version"
            echo "engine=$engine"
            echo "image=ghcr.io/$owner/pwe-mujweb"
          } >> "$GITHUB_OUTPUT"

      - name: Login to ghcr.io
        uses: docker/login-action@8aa5831fb8d48d8f76594c7ddde61ae58019f550 # v4.8.0
        with:
          registry: ghcr.io
          username: ${{ github.actor }}
          password: ${{ secrets.GITHUB_TOKEN }}

      # vydana verze se neprepisuje
      - name: Build and publish
        env:
          IMAGE: ${{ steps.version.outputs.image }}
          VERSION: ${{ steps.version.outputs.version }}
          ENGINE: ${{ steps.version.outputs.engine }}
          SOURCE: ${{ github.server_url }}/${{ github.repository }}
        run: |
          set -euo pipefail
          if docker manifest inspect "$IMAGE:$VERSION" > /dev/null 2>&1; then
            echo "::error file=VERSION::Image $IMAGE:$VERSION uz existuje - zvys verzi"
            exit 1
          fi
          docker build --pull \
            --build-arg "PWE_IMAGE_TAG=$ENGINE" \
            --label "org.opencontainers.image.version=$VERSION" \
            --label "org.opencontainers.image.revision=$GITHUB_SHA" \
            --label "org.opencontainers.image.source=$SOURCE" \
            -t "$IMAGE:$VERSION" -t "$IMAGE:latest" .
          docker push "$IMAGE:$VERSION"
          docker push "$IMAGE:latest"
          echo "Image \`$IMAGE:$VERSION\` s enginem PWE $ENGINE" >> "$GITHUB_STEP_SUMMARY"
```

Je-li repozitář enginu soukromý, založ v repozitáři webu secret `PWE_TOKEN` s tokenem, který smí číst oba
repozitáře. Soukromé závislostní image potřebují navíc v nastavení balíčků povolit přístup repozitáři webu.

Novou verzi enginu web převezme přepnutím submodulu na její tag:

```bash
git -C PWE fetch --tags
git -C PWE checkout v4.0.0
make check
```

Pak zvyš `VERSION` a změny zapiš do gitu společně.

## Kubernetes

Web se nasazuje chartem [`nxs-universal-chart`](https://github.com/nixys/nxs-universal-chart). Soubor
hodnot popisuje celé nasazení, potřeba jsou příkazy `helm` a `kubectl`.

<!-- pwe-web: prostredi | soubor kubernetes/values.yml -->
```yaml
# Hodnoty chartu nxs-universal-chart pro nasazeni webu: make k8s-template (jen vypise), make k8s-deploy.
# Jeden pod = nginx (port 80) a engine (FastCGI na 127.0.0.1:7779). Databaze je StatefulSet s vlastnim svazkem;
# schema si engine zalozi pri prvnim startu. Hesla jsou v kubernetes/secrets.yml (neni v gitu).
generic:
  image: ghcr.io/muj-ucet/pwe-mujweb  # image webu a jeho tag dosazuje Makefile (IMAGE, IMAGE_TAG)
  imageTag: latest
  host: mujweb.example.com             # verejna adresa webu
  issuer: letsencrypt                  # ClusterIssuer cert-manageru pro certifikat
  timezone: Europe/Prague
  nginxImage: nginx
  nginxImageTag: stable
  dbImage: mariadb
  dbImageTag: "11.8"
  # plati jen pri prvnim startu nad prazdnym svazkem
  dbName: pwe
  dbUser: pwe
  # ConfigMapy a Secrety jako bezne zdroje releasu; bez toho je helm uninstall nesmaze
  hookAnnotations: {}

configMaps:
  nginx-conf:
    data:
      default.conf: |
        # HTTPS konci na ingressu, do podu jde HTTP. Engine podle promenne HTTPS voli typ session
        # cookie a schema odkazu, proto se mu puvodni schema predava z hlavicky X-Forwarded-Proto.
        map $http_x_forwarded_proto $pwe_https {
            default "";
            https   on;
        }

        # Nahrane soubory (location /uploadfile/): obrazky se zobrazi, vse ostatni se nabidne ke stazeni.
        map $uri $pwe_upload_disposition {
            default                                  attachment;
            ~*\.(?:png|jpe?g|gif|webp|avif)$         '';
        }

        server {
            listen 80;
            server_tokens off;

            # nejvetsi telo requestu; vlastni limit webu je pwe.cgi_maxfilesize
            client_max_body_size 10m;

            # skutecna adresa klienta z hlavicky ingressu (engine ji cte z REMOTE_ADDR)
            set_real_ip_from 0.0.0.0/0;
            real_ip_header   X-Forwarded-For;

            # kontrola zivosti samotneho nginx (sondy podu)
            location = /healthz {
                access_log off;
                default_type text/plain;
                return 200 "ok\n";
            }

            # Soubory a adresare zacinajici teckou (.git, .htaccess, .env) se neserviruji odnikud - krome
            # .well-known (ACME). Musi byt pred lokaci statiky: z regularnich lokaci plati prvni, ktera odpovida.
            location ~ /\.(?!well-known/) {
                return 404;
            }

            # Nahrane soubory (pwe.upload_dir) jsou cizi obsah: nginx je nikdy neposila jako
            # HTML, SVG ani JavaScript.
            location ^~ /uploadfile/ {
                root /srv/web;
                location ~ /\. {
                    return 404;
                }
                types {
                    image/png       png;
                    image/jpeg      jpg jpeg;
                    image/gif       gif;
                    image/webp      webp;
                    image/avif      avif;
                    application/pdf pdf;
                }
                default_type application/octet-stream;
                add_header X-Content-Type-Options nosniff always;
                add_header Content-Security-Policy "default-src 'none'; sandbox" always;
                add_header Content-Disposition $pwe_upload_disposition always;
                try_files $uri =404;
                expires 7d;
                access_log off;
            }

            # Statika primo z disku: nejdrive static/ a assets/ webu, pak assets/ enginu.
            location ~ ^/(assets|static)/ {
                root /srv/web;
                try_files $uri @engine_assets;
                add_header X-Content-Type-Options nosniff always;
                expires 7d;
                access_log off;
            }

            location @engine_assets {
                root /srv/engine;
                add_header X-Content-Type-Options nosniff always;
                expires 7d;
                access_log off;
            }

            location / {
                gzip off;
                fastcgi_pass 127.0.0.1:7779;
                include fastcgi_params;
                fastcgi_param SCRIPT_FILENAME $fastcgi_script_name;
                fastcgi_param HTTPS $pwe_https if_not_empty;
                # hlavicka Proxy: od klienta nesmi do prostredi enginu jako HTTP_PROXY (httpoxy)
                fastcgi_param HTTP_PROXY "";
                # pasmo pro requesty: promenna TZ kontejneru plati jen pri startu enginu
                fastcgi_param TZ "{{ .Values.generic.timezone }}";
                # verze statiky v odkazech (start_time v sablonach): meni se s kazdym image
                fastcgi_param APACHE_START_TIME "{{ .Values.generic.imageTag | sha1sum | trunc 10 }}";
            }

            error_log  /dev/stderr warn;
            access_log /dev/stdout;
        }

deployments:
  web:
    replicas: 2
    extraSelectorLabels:
      app.kubernetes.io/component: web
    terminationGracePeriodSeconds: 20
    automountServiceAccountToken: false     # pody nepotrebuji pristup k API clusteru
    securityContext:
      seccompProfile:
        type: RuntimeDefault
    initContainers:
      - name: static
        image: "{{ .Values.generic.image }}"
        imageTag: "{{ .Values.generic.imageTag }}"
        command: ["sh", "-c"]
        args:
          - |
            set -eu
            web="/web"
            mkdir -p /srv/engine /srv/web/uploadfile
            cp -a /PWE/assets /srv/engine/
            for dir in static assets; do
                if [ -d "$web/$dir" ]; then cp -a "$web/$dir" /srv/web/; fi
            done
        securityContext:
          runAsNonRoot: true
          allowPrivilegeEscalation: false
          capabilities:
            drop: ["ALL"]
        volumeMounts:
          - name: static
            mountPath: /srv
    containers:
      - name: fcgi
        image: "{{ .Values.generic.image }}"
        imageTag: "{{ .Values.generic.imageTag }}"
        # ingress mezitim vyradi pod z endpointu a rozpracovane pozadavky dobehnou
        lifecycle:
          preStop:
            exec:
              command: ["sleep", "5"]
        env:
          # jen loopback podu: k enginu se dostane jen nginx tehoz podu
          - name: FCGI_SOCKET_PATH
            value: "127.0.0.1:7779"
          # TZ pro start enginu (pro requesty ho predava nginx, viz fastcgi_param TZ)
          - name: TZ
            value: "{{ .Values.generic.timezone }}"
          - name: PWE_CONF_pwe_development
            value: "0"
          - name: PWE_CONF_http_base_url
            value: "https://{{ .Values.generic.host }}"
          - name: PWE_CONF_log_loglevel
            value: "2"
          # pripojeni k databazi (prepisuje hodnoty z conf/mariadb.conf webu v image)
          - name: PWE_CONF_dbi_db1_host
            value: "{{ .Release.Name }}-mariadb"
          - name: PWE_CONF_dbi_db1_database
            value: "{{ .Values.generic.dbName }}"
          - name: PWE_CONF_dbi_db1_login
            value: "{{ .Values.generic.dbUser }}"
          # engine zkousi pripojeni po 1 s; pri prvnim nasazeni databaze teprve startuje
          - name: PWE_CONF_dbi_db1_trayconnect
            value: "60"
        envsFromSecret:
          db:
            - PWE_CONF_dbi_db1_password: MARIADB_PASSWORD
        # Socket otevre engine az po pripojeni k databazi a migracich schematu, proto dlouha startupProbe.
        startupProbe:
          exec:
            command: ["bash", "-c", "exec 3<>/dev/tcp/127.0.0.1/7779"]
          periodSeconds: 5
          failureThreshold: 120
        readinessProbe:
          exec:
            command: ["bash", "-c", "exec 3<>/dev/tcp/127.0.0.1/7779"]
          periodSeconds: 10
        livenessProbe:
          exec:
            command: ["bash", "-c", "exec 3<>/dev/tcp/127.0.0.1/7779"]
          periodSeconds: 20
          timeoutSeconds: 5
        resources:
          requests:
            cpu: 50m
            memory: 128Mi
          limits:
            memory: 512Mi
        # uid 10001 urcuje image webu (USER)
        securityContext:
          runAsNonRoot: true
          allowPrivilegeEscalation: false
          capabilities:
            drop: ["ALL"]
        volumeMounts:
          - name: uploadfile
            mountPath: "/web/uploadfile"
      - name: nginx
        image: "{{ .Values.generic.nginxImage }}"
        imageTag: "{{ .Values.generic.nginxImageTag }}"
        # ingress mezitim vyradi pod z endpointu a rozpracovane pozadavky dobehnou
        lifecycle:
          preStop:
            exec:
              command: ["sleep", "5"]
        ports:
          - name: http
            containerPort: 80
        readinessProbe:
          httpGet:
            path: /healthz
            port: http
          periodSeconds: 10
        livenessProbe:
          httpGet:
            path: /healthz
            port: http
          initialDelaySeconds: 10
          periodSeconds: 20
        resources:
          requests:
            cpu: 10m
            memory: 32Mi
          limits:
            memory: 128Mi
        # nginx potrebuje jen navazat port 80 a prepnout pracovni procesy na uzivatele nginx
        securityContext:
          allowPrivilegeEscalation: false
          capabilities:
            drop: ["ALL"]
            add: ["NET_BIND_SERVICE", "CHOWN", "SETUID", "SETGID"]
        volumeMounts:
          - name: nginx-conf
            mountPath: /etc/nginx/conf.d
          - name: static
            mountPath: /srv
            readOnly: true
          - name: uploadfile
            mountPath: /srv/web/uploadfile
            readOnly: true
    volumes:
      - name: nginx-conf          # ConfigMap <release>-nginx-conf (viz configMaps)
        type: configMap
      - name: static              # kopie statiky z image (plni ji initContainer)
        type: emptyDir
      # Nahrane soubory zaniknou s podem. Web, ktery je potrebuje uchovat, ma misto toho svazek sdileny
      # mezi pody: type: pvc a polozka v pvcs s accessModes ReadWriteMany.
      - name: uploadfile
        type: emptyDir

statefulSets:
  mariadb:
    replicas: 1
    extraSelectorLabels:
      app.kubernetes.io/component: mariadb
    automountServiceAccountToken: false
    securityContext:
      seccompProfile:
        type: RuntimeDefault
    containers:
      - name: mariadb
        image: "{{ .Values.generic.dbImage }}"
        imageTag: "{{ .Values.generic.dbImageTag }}"
        ports:
          - name: mysql
            containerPort: 3306
        env:
          - name: TZ
            value: "{{ .Values.generic.timezone }}"
          - name: MARIADB_DATABASE
            value: "{{ .Values.generic.dbName }}"
          - name: MARIADB_USER
            value: "{{ .Values.generic.dbUser }}"
        envsFromSecret:
          db:
            - MARIADB_ROOT_PASSWORD
            - MARIADB_PASSWORD
        readinessProbe:
          exec:
            command: ["healthcheck.sh", "--connect", "--innodb_initialized"]
          periodSeconds: 10
          timeoutSeconds: 5
        livenessProbe:
          exec:
            command: ["healthcheck.sh", "--connect", "--innodb_initialized"]
          initialDelaySeconds: 60
          periodSeconds: 30
          timeoutSeconds: 5
          failureThreshold: 5
        resources:
          requests:
            cpu: 50m
            memory: 256Mi
          limits:
            memory: 1Gi
        volumeMounts:
          - name: data
            mountPath: /var/lib/mysql
    # Svazek databaze: helm uninstall ho nemaze a po prvnim nasazeni ho nejde pres values menit.
    volumeClaimTemplates:
      - metadata:
          name: data
        spec:
          accessModes: ["ReadWriteOnce"]
          resources:
            requests:
              storage: 1Gi

services:
  web:
    extraSelectorLabels:
      app.kubernetes.io/component: web
    ports:
      - name: http
        port: 80
        targetPort: http

ingresses:
  web:
    ingressClassName: nginx
    annotations:
      # navstevnik zustava u stejneho podu; se sdilenym svazkem pro uploadfile/ to neni potreba
      nginx.ingress.kubernetes.io/affinity: "cookie"
      nginx.ingress.kubernetes.io/session-cookie-name: "pwe-pod"
      nginx.ingress.kubernetes.io/proxy-body-size: "10m"
    certManager:
      originalIssuerName: "{{ .Values.generic.issuer }}"
    hosts:
      - hostname: "{{ .Values.generic.host }}"
        paths:
          - path: /
            serviceName: web
            servicePort: http

# Do podu webu smi zvenku jen port 80, k databazi jen pody webu (pravidla musi umet sitovy plugin clusteru).
networkPolicies:
  web:
    podSelector:
      matchLabels:
        app.kubernetes.io/instance: "{{ .Release.Name }}"
        app.kubernetes.io/component: web
    policyTypes: ["Ingress"]
    ingress:
      - ports:
          - port: 80
            protocol: TCP
  # Databaze prijima spojeni jen z podu webu tehoz releasu.
  mariadb:
    podSelector:
      matchLabels:
        app.kubernetes.io/instance: "{{ .Release.Name }}"
        app.kubernetes.io/component: mariadb
    policyTypes: ["Ingress"]
    ingress:
      - from:
          - podSelector:
              matchLabels:
                app.kubernetes.io/instance: "{{ .Release.Name }}"
                app.kubernetes.io/component: web
        ports:
          - port: 3306
            protocol: TCP
```

<!-- pwe-web: prostredi | soubor kubernetes/secrets.example.yml -->
```yaml
# Hesla databaze. Zkopiruj jako kubernetes/secrets.yml (neni v gitu), kazde CHANGE_ME nahrad vystupem
# "openssl rand -hex 16" a soubor si uschovej: MariaDB si hesla ulozi pri prvnim startu.
secrets:
  db:
    data:
      MARIADB_ROOT_PASSWORD: "CHANGE_ME"
      MARIADB_PASSWORD: "CHANGE_ME"
```

Cluster a registr se nastavují v `kubernetes/local.env` (není v gitu). Kontext je povinný: příkazy
aktuální kontext `kubectl` záměrně nepoužívají.

```make
KUBE_CONTEXT = muj-cluster
NAMESPACE    = mujweb
IMAGE        = ghcr.io/muj-ucet/pwe-mujweb
```

```bash
cp kubernetes/secrets.example.yml kubernetes/secrets.yml    # a doplň hesla
make k8s-template                                           # vypíše manifesty, ke clusteru se nepřipojuje
make k8s-deploy
make k8s-status
```

## .gitignore

<!-- pwe-web: prostredi | soubor .gitignore -->
```gitignore
# docasna data
/ramdisk/
/sessions/
/uploadfile/
/log/
# mistni nastaveni a hesla; conf/database.conf je symlink na konfiguraci databaze
/conf/local.env
/conf/database.conf
/conf/*_daomap.dump
/kubernetes/local.env
/kubernetes/secrets.yml
*.env
# soukrome klice
*.pem
*.key
*.p12
*.pfx
*.jks
*.keystore
.vscode/
.DS_Store
```

## Pokyny a popis webu

`AGENTS.md` čtou AI nástroje. `CLAUDE.md` odkazuje Claude Code na pokyny webu i enginu.

<!-- pwe-web: prostredi | soubor AGENTS.md -->
```markdown
# Pokyny pro AI asistenty: web mujweb

Tento repozitář je web nad enginem PWE (Perl Web Engine). Engine je git submodul v adresáři `PWE/`.
Pravidla pro psaní stránek, služeb, vzhledů a entit jsou v [`PWE/AGENTS.md`](PWE/AGENTS.md) — přečti je,
než začneš měnit kód; dokumentace je v [`PWE/docs/`](PWE/docs/README.md).

- Upravuj jen soubory webu. Submodul `PWE/` neměň: oprava enginu patří do jeho repozitáře.
- Příkazy se spouštějí v kořeni webu, přehled vypíše `make help`.
- Po změně spusť `make check` a stránku ověř přes `make cgi Q='page=…&func=…'`; po změně souboru `.pm`
  ve spuštěném webu i `make restart`.
- Kostry nových modulů: [stránka](PWE/docs/04-stranky.md#kostra),
  [služba](PWE/docs/08-sluzby.md#kontrakt), [entita](PWE/docs/09-databaze-a-entity.md#definice).
- `conf/local.env`, `kubernetes/local.env` a `kubernetes/secrets.yml` obsahují hesla: nečti je a nedávej do gitu.
```

<!-- pwe-web: prostredi | soubor CLAUDE.md -->
```markdown
@AGENTS.md
@PWE/AGENTS.md
```

<!-- pwe-web: prostredi | soubor README.md -->
````markdown
# Můj web

Web nad enginem [PWE](PWE/docs/README.md) (Perl Web Engine), databáze MariaDB, jazyky čeština a angličtina.

## Spuštění

```bash
git submodule update --init      # po git clone bez --recurse-submodules
make run                         # http://127.0.0.1:7778/, pošta http://127.0.0.1:8025/
make check                       # kompilace modulů a request na úvodní stránku
make help                        # přehled příkazů
```

Místní nastavení a hesla (`PWE_CONF_<sekce>_<klíč>=hodnota`) patří do `conf/local.env`, který není v gitu.

## Vydání

Verzi webu určuje soubor `VERSION`. Commit do větve `main`, který ho změní, sestaví a publikuje image
`ghcr.io/muj-ucet/pwe-mujweb:<verze>`. Engine v image je ten, na který ukazuje submodul `PWE/`; submodul
musí být na tagu verze enginu.
````

## Web bez databáze

Stack nemá službu s databází a image vychází z `pwe-base`:

<!-- pwe-web: prostredi-static | zaklad prostredi -->

<!-- pwe-web: prostredi-static | uprava docker-compose.yml -->
```diff
 # Vyvojovy stack webu na http://127.0.0.1:7778/. Engine (submodul PWE/) je v kontejnerech v /PWE, web v /web,
-# oboji mountem z pracovni kopie. Porty posloucha jen 127.0.0.1: databaze i posta maji vychozi hesla.
+# oboji mountem z pracovni kopie. Porty posloucha jen 127.0.0.1: ladici sluzby nemaji hesla.
 name: mujweb
@@
   fcgi:
-    # jen zavislosti enginu (Perl, knihovny, ovladac databaze); neni-li image v registru, sestavi se z PWE/docker
-    image: ${PWE_IMAGE_REGISTRY:-ghcr.io/kukam}/pwe-mariadb:${PWE_IMAGE_TAG:-latest}
+    # jen zavislosti enginu (Perl, knihovny); neni-li image v registru, sestavi se z PWE/docker
+    image: ${PWE_IMAGE_REGISTRY:-ghcr.io/kukam}/pwe-base:${PWE_IMAGE_TAG:-latest}
     build:
       context: ./PWE
       dockerfile: docker/Dockerfile
-      target: mariadb
+      target: base
     restart: unless-stopped
@@
       replicas: 3
-    depends_on:
-      mariadb:
-        condition: service_healthy
     working_dir: /web
     command: ["perl", "/PWE/pwe.fcgi"]
     environment: &pwe-environment
-      PWE_PROFILE: mariadb
+      PWE_PROFILE: static
       PWE_CONF_pwe_home: /web
@@

-  mariadb:
-    image: mariadb:11.8
-    restart: unless-stopped
-    environment:
-      MARIADB_RANDOM_ROOT_PASSWORD: "1"
-      MARIADB_DATABASE: pwe
-      MARIADB_USER: pwe
-      MARIADB_PASSWORD: pwe
-    healthcheck:
-      test: ["CMD", "healthcheck.sh", "--connect", "--innodb_initialized"]
-      interval: 2s
-      timeout: 5s
-      retries: 60
-    ports:
-      - "127.0.0.1:${DB_PORT:-7776}:3306"
-    volumes:
-      - mariadb:/var/lib/mysql
-
   # zachyti odeslane e-maily: PWE_CONF_smtp_primary_host=mailpit, PWE_CONF_smtp_primary_port=1025
@@
   sessions:
-  mariadb:
```

<!-- pwe-web: prostredi-static | uprava Dockerfile -->
```diff
-# Image webu = zavislosti (pwe-mariadb: Perl, knihovny enginu, ovladac databaze) + engine v /PWE + web v /web.
+# Image webu = zavislosti (pwe-base: Perl a knihovny enginu) + engine v /PWE + web v /web.
 # Sestaveni v koreni webu: make image. Co se do image nedostane, urcuje .dockerignore.
 ARG PWE_IMAGE_REGISTRY=ghcr.io/kukam
 ARG PWE_IMAGE_TAG=latest
-FROM ${PWE_IMAGE_REGISTRY}/pwe-mariadb:${PWE_IMAGE_TAG}
+FROM ${PWE_IMAGE_REGISTRY}/pwe-base:${PWE_IMAGE_TAG}

@@
     PWE_CONF_pwe_development=0 \
-    PWE_PROFILE=mariadb
+    PWE_PROFILE=static
 LABEL org.opencontainers.image.title="mujweb" \
@@
     mkdir -p ramdisk/templates sessions uploadfile log; \
-    ln -sfn mariadb.conf conf/database.conf; \
     chown -R 10001:10001 ramdisk sessions uploadfile log
```

Z `kubernetes/values.yml` vynech sekci `statefulSets`, pravidlo `networkPolicies.mariadb`, hodnoty
`generic.db*`, v kontejneru `fcgi` proměnné `PWE_CONF_dbi_*` a `envsFromSecret`; soubor
`kubernetes/secrets.example.yml` není potřeba. Stav návštěvníka je v souborech podu, anotace
`affinity: "cookie"` u ingressu proto musí zůstat.

## MySQL a PostgreSQL

| Kde | MySQL | PostgreSQL |
| --- | --- | --- |
| závislostní image a `target` (`docker-compose.yml`, `Dockerfile`) | `pwe-mysql`, `mysql` | `pwe-postgres`, `postgres` |
| `PWE_PROFILE` a symlink `conf/database.conf` | `mysql`, `mysql.conf` | `postgres`, `postgres.conf` |
| služba databáze: název (= `host` v `conf/<profil>.conf`), image, port | `mysql`, `mysql:8.4`, 3306 | `postgres`, `postgres:18`, 5432 |
| proměnné služby | `MYSQL_RANDOM_ROOT_PASSWORD`, `MYSQL_DATABASE`, `MYSQL_USER`, `MYSQL_PASSWORD` | `POSTGRES_DB`, `POSTGRES_USER`, `POSTGRES_PASSWORD` |
| healthcheck | `mysqladmin ping -h 127.0.0.1 -upwe -ppwe` | `pg_isready -h 127.0.0.1 -U pwe` |
| adresář dat (svazek) | `/var/lib/mysql` | `/var/lib/postgresql` |

V `kubernetes/values.yml` se stejně mění image, port, proměnné, sondy a adresář dat v sekci
`statefulSets`, port v `networkPolicies` a název služby v `PWE_CONF_dbi_db1_host`.
