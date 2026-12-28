# Nasazení webu PWE do Kubernetes

Web nad PWE se do Kubernetes nasazuje jako **jeden image, který obsahuje knihovny, engine i web**,
obecným chartem [nxs-universal-chart](https://github.com/nixys/nxs-universal-chart) —
`oci://registry.nixys.ru/nuc/nxs-universal-chart`, verze **3.2.2**. Chart nemá žádné šablony
specifické pro PWE: všechno, co se nasadí, popisuje soubor s hodnotami `values-<název>.yml`.
Nasazení i kontrolu dělají cíle `make k8s-*` (skript `PWE/tools/k8s.sh`).

Image webu se staví Dockerfilem webu (`webapps/<web>/Dockerfile`, zakládá ho `make new`) z kořene
repozitáře — závislostní image `pwe-<profil>` (web bez databáze `pwe-base`) + engine z pracovní
kopie + web — a nahrává se do tvého registru. Hotový image webu repozitář neobsahuje ani
nepublikuje: nasazuje se vždy vlastní web.

Celý postup od nového webu po běžící nasazení:

```bash
make new WEB=mujweb.web ARGS='--title "Můj web" --db mariadb'      # web (bez databáze: bez --db)
cp kubernetes/local.env.example kubernetes/local.env               # kontext, doména, registr
cp kubernetes/values-template-mariadb.yml kubernetes/values-mujweb.yml
cp kubernetes/secrets-template-mariadb.example.yml kubernetes/secrets-mujweb.example.yml
$EDITOR kubernetes/local.env kubernetes/values-mujweb.yml          # generic.pweWeb, generic.pweImage
make k8s-image  K8S=mujweb                                         # sestaví a nahraje image webu
make k8s-deploy K8S=mujweb                                         # nasadí release pwe-mujweb
make k8s-test   K8S=mujweb                                         # ověří web přes HTTPS
```

Jednotlivé kroky popisuje oddíl [Postup](#postup).

Manifesty vycházejí z nasazení ověřeného v clusteru s Kubernetes 1.32, ingress-nginx
a cert-managerem (certifikát Let's Encrypt přes DNS-01), s Helm 3.22. Vzory hodnot v tomto adresáři
jsou ověřené vyrenderováním manifestů (`helm template`) a image webu z generátoru kouřovými
kontrolami (`make images-check`); nasazení webu z generátoru podle tohoto návodu **v clusteru
ověřené není**. S Helm 4 a s jinými ingress controllery nasazení ověřené není.

> **Zásada:** skript nikdy nepoužije „aktuální kontext“ `kubectl`. Cluster se vybírá jen proměnnou
> `KUBE_CONTEXT` a každý příkaz `helm` i `kubectl` ji dostane výslovně. I v tomto návodu má každý
> příkaz `kubectl` volbu `--context` — na stroji s více clustery tak nic neskončí jinde.

## Soubory v tomto adresáři

| Soubor | K čemu je |
| --- | --- |
| `values-template-static.yml` | vzor hodnot chartu pro web bez databáze |
| `values-template-mariadb.yml`, `values-template-mysql.yml`, `values-template-postgres.yml` | vzor hodnot chartu pro web s databází MariaDB, MySQL a PostgreSQL (web + databáze v clusteru) |
| `secrets-template-mariadb.example.yml`, `secrets-template-mysql.example.yml`, `secrets-template-postgres.example.yml` | vzor souboru s hesly databáze k hodnotám téhož profilu |
| `local.env.example` | vzor místního nastavení (kontext, doména, registr) |
| `local.env` | tvoje místní nastavení — **není v gitu** (`.gitignore`) |
| `values-<název>.yml` | hodnoty tvého nasazení — kopie vzoru s názvem webu a image |
| `secrets-<název>.example.yml` | vzor hesel tvého nasazení — kopie vzoru hesel (jen web s databází) |
| `secrets-<název>.yml` | skutečná hesla — **nejsou v gitu**, založí se při prvním nasazení |

Názvy `template-*` jsou **vzory, ne nasazení**: web (`mujweb.web`) a image (`mujweb`) v nich jsou
zástupné. Jde s nimi jen `make k8s-template K8S=template-<profil>` (vypíše manifesty; digest image se
v registru nezjišťuje); ostatní cíle skončí chybou `je vzor hodnot, ne nasazeni` s radou, jak vzor
zkopírovat. Vlastní nasazení se proto nesmí jmenovat `template-…`.

## Co se v clusteru vytvoří

```text
Ingress pwe-<název>-web            HTTPS, certifikát vystaví cert-manager (Secret pwe-<název>-web-tls)
  └─ Service pwe-<název>-web       port 80
       └─ Deployment pwe-<název>-web   (výchozí 2 pody)
            ├─ initContainer static    z image zkopíruje statiku do sdíleného svazku
            ├─ kontejner nginx         port 80: statiku posílá sám, ostatní předá enginu
            └─ kontejner fcgi          engine PWE, FastCGI na 127.0.0.1:7779 (jen uvnitř podu)
NetworkPolicy pwe-<název>-web      do podů webu zvenku jen port 80

jen web s databází (příklad pro MariaDB):
StatefulSet pwe-<název>-mariadb    MariaDB, 1 pod, svazek 1 Gi (PVC data-pwe-<název>-mariadb-0)
Service pwe-<název>-mariadb        port 3306, dostupná jen uvnitř clusteru
NetworkPolicy pwe-<název>-mariadb  databáze přijímá spojení jen od podů webu
Secret pwe-<název>-db              hesla databáze
```

- **Jeden pod = nginx + engine.** Proces enginu obsluhuje jeden požadavek najednou; souběžnost
  dávají pody (`deployments.web.replicas`). Statické soubory (`static/` a `assets/` webu,
  `assets/` enginu) posílá nginx přímo z kopie, kterou při startu podu připraví initContainer —
  stejné rozdělení jako ve vývojovém stacku (`docker-compose/docker-compose_nginx.conf`).
- **HTTPS končí na ingressu**, do podu jde HTTP. Nginx v podu předává enginu původní schéma
  (`HTTPS=on` podle hlavičky `X-Forwarded-Proto`) a skutečnou adresu klienta (`X-Forwarded-For`).
- **Engine poslouchá jen na `127.0.0.1:7779`** (`FCGI_SOCKET_PATH`), tedy jen pro nginx téhož podu.
  Z jiných podů port dostupný není — nikdo tak nemůže obejít ingress a nginx a podvrhnout enginu
  adresu klienta nebo HTTPS, a to ani v clusteru, kde se síťová pravidla neuplatní. Adresu
  `host:port` umí engine od verze 2.2.1.
- **Web bez databáze** si stav návštěvníka ukládá do souborů v podu, proto ingress drží návštěvníka
  u stejného podu (cookie `pwe-pod`). **Web s databází** má stav v databázi; schéma si při prvním
  startu založí engine sám (migrace `conf/mariadb.dbversion`).
- **Nahrané soubory** (`uploadfile/`) jsou podle vzorů jen v podu a zaniknou s ním. Web, který
  nahrávání používá, potřebuje sdílený svazek — viz [Škálování a data](#škálování-a-data).
- **Sondy** enginu se spouštějí uvnitř kontejneru (`exec`) a zkoušejí spojení na `127.0.0.1:7779`.
  Engine otevře FastCGI socket až po připojení k databázi a migracích schématu. Do té doby ho hlídá
  jen `startupProbe` (až 10 minut), takže ho liveness sonda nezabije uprostřed migrace. Před
  ukončením podu čekají oba kontejnery 5 s (`preStop`): ingress mezitím pod vyřadí a rozpracované
  požadavky doběhnou.
- **Síťová pravidla** (`networkPolicies`): do podů webu smí zvenku jen port 80 (nginx), databáze
  přijímá spojení jen od podů webu téhož releasu. Pravidla uplatní jen síťový plugin, který
  `NetworkPolicy` podporuje (Calico, Cilium …), a globální pravidla pluginu mají přednost.
  **V ověřovacím clusteru se neuplatnila:** globální pravidlo Calico `default.allow-node-to-node`
  (order 50, `selector: all()`) tam povoluje veškerý provoz mezi pody dřív, než se pravidla
  namespace vyhodnotí. Ochrana portu enginu na nich proto nestojí (viz výše); databázi pak před
  ostatními pody chrání jen heslo. Ověření ve vlastním clusteru: z podu mimo release zkus spojení
  na `pwe-<název>-mariadb.<namespace>:3306` — nesmí se navázat.
- Pody nemají token service accountu, kontejnery běží bez linuxových oprávnění (engine bez
  capabilities, nginx jen s těmi, které potřebuje) a s profilem seccomp `RuntimeDefault`.
- **Engine neběží jako root.** Image webu končí instrukcí `USER 10001:10001` a tomuto uživateli patří
  jen pracovní adresáře webu (`ramdisk/`, `sessions/`, `uploadfile/`, `log/`) — kód enginu, kód webu
  ani `conf/` proces přepsat nemůže. Oba kontejnery z image PWE (`fcgi` a initContainer `static`) mají
  `runAsNonRoot: true`; uid se bere z image, `runAsUser` hodnoty nenastavují. Svazky `emptyDir` jsou
  zapisovatelné pro každého, takže `uploadfile` ani kopie statiky nic dalšího nepotřebují; trvalý
  svazek ano — viz [Škálování a data](#škálování-a-data). Image sestavený starší šablonou (bez `USER`) kubelet s tímto
  nastavením nespustí (`CreateContainerConfigError`, viz [Řešení potíží](#řešení-potíží)).

## Image a tagy

- **Závislostní image** `pwe-base`, `pwe-mariadb`, `pwe-mysql`, `pwe-postgres` a `pwe-debugger` nesou
  jen běhové knihovny (a ovladač databáze). **Engine ani web v nich není**, takže se nasadit nedají:
  jsou základem image webu a ve vývojovém stacku dostávají engine mountem repozitáře. Každý má právě
  dva tagy: `<verze>` (obsah `PWE/VERSION`, např. `3.2.0`) a `latest`; publikuje je pipeline GitHub
  Actions pro `linux/amd64` i `linux/arm64`. Přehled: [`docs/17-nasazeni.md`](../docs/17-nasazeni.md).
- **Image webu** = závislostní image + engine v `/PWE/PWE` + web ve `/PWE/webapps/<web>`. Staví ho
  `make k8s-image` z `webapps/<web>/Dockerfile` a nahrává do registru `K8S_REGISTRY` pod názvem
  `generic.pweImage` a tagem `K8S_IMAGE_TAG` (výchozí `latest`). Je sám spustitelný; podrobnosti jsou
  v oddílu [Image webu](#image-webu).
- **Tag se smí přepsat** (`latest` vždy, vlastní tag novým `make k8s-image`). Proto se **nasazuje
  podle digestu**: `make k8s-deploy` si v registru zjistí digest tagu a pody dostanou odkaz
  `<image>:<tag>@sha256:…`. V clusteru tak běží přesně to, co bylo v registru v okamžiku nasazení,
  a nový image pod stejným tagem vyvolá při dalším `make k8s-deploy` výměnu podů.

Který image se nasadí, určují tyto proměnné (prostředí nebo `kubernetes/local.env`):

| Proměnná | Význam |
| --- | --- |
| `K8S_REGISTRY` | **povinný:** registr, do kterého `make k8s-image` nahrává image webu a ve kterém `make k8s-deploy` zjišťuje jeho digest; výchozí hodnotu nemá |
| `K8S_PULL_REGISTRY` | registr, ze kterého image tahá cluster; výchozí `K8S_REGISTRY`, jiný jen s proxy cache, a to **zrcadlem téhož registru** (digest se zjišťuje v `K8S_REGISTRY`) |
| `K8S_IMAGE_TAG` | tag image webu; výchozí `latest`, na `PWE_IMAGE_TAG` nezávisí |
| `PWE_IMAGE_REGISTRY`, `PWE_IMAGE_TAG` | registr a tag závislostního image `pwe-<profil>` (web bez databáze `pwe-base`), nad kterým se image webu staví; výchozí `ghcr.io/kukam` a verze z `PWE/VERSION`. Engine se bere z pracovní kopie |
| `K8S_PLATFORM`, `K8S_BUILDER` | platforma a builder image webu |

Web, profil a název image čte skript z bloku `generic` ve values:

- `pweWeb` — adresář webu ve `webapps/`,
- `pweProfile` — `static` (web bez databáze), `mariadb`, `mysql` nebo `postgres`; jiná hodnota skončí
  chybou `neni profil PWE`. Určuje závislostní image a soubor `conf/<profil>.conf` a musí odpovídat
  Dockerfilu webu i databázi ve values,
- `pweImage` — název image webu bez registru a tagu: malá písmena, číslice a znaky `. _ - /` (jinak
  `neni nazev image`).

**Vyhrazené názvy** skript jako `pweImage` odmítne (`generic.pweImage '…' je vyhrazeny nazev image
PWE (…)`):

- závislostní image `pwe-base`, `pwe-mariadb`, `pwe-mysql`, `pwe-postgres` a `pwe-debugger`,
- zrušené image `pwe`, `pwe-static` a všechny názvy `pwe-example-*`.

Bez toho by `make k8s-image` nahrál image webu pod jménem image PWE a v registru, kde image PWE jsou
(nebo kde zůstaly tagy zrušených image), by přepsal jeho tag. Platí to i pro název s cestou
(`muj-ucet/pwe-base`).

> **Pozor na společný `local.env`:** `K8S_REGISTRY`, `K8S_PULL_REGISTRY` i `K8S_IMAGE_TAG` zapsané
> v `kubernetes/local.env` platí pro **všechna** nasazení. Kdo má weby v různých registrech, předává
> registr na příkazové řádce — a **s ním i `K8S_PULL_REGISTRY`**, pokud ho `local.env` nastavuje.
> Proxy cache patří k jednomu registru a `K8S_PULL_REGISTRY` ze souboru platí dál, takže se samotným
> jiným `K8S_REGISTRY` by se digest zjistil v jednom registru a cluster by image tahal z proxy cache
> jiného (pody v `ImagePullBackOff`):
>
> ```bash
> make k8s-deploy K8S=mujweb K8S_REGISTRY=docker.io/muj-ucet K8S_PULL_REGISTRY=harbor.example.com/dockerhub/muj-ucet
> make k8s-deploy K8S=druhyweb K8S_REGISTRY=ghcr.io/muj-ucet K8S_PULL_REGISTRY=harbor.example.com/ghcr/muj-ucet
> ```
>
> (Když cluster na registr dosáhne přímo, nastav `K8S_PULL_REGISTRY` na tentýž registr jako
> `K8S_REGISTRY`.) Skript to ověřit neumí — proxy cache bývá dostupná jen z clusteru. Když se
> registry liší, před nasazením to aspoň oznámí: `[k8s] image se overuje v registru … (tam se
> zjistuje digest), cluster ho ale taha z … (K8S_PULL_REGISTRY) - musi to byt zrcadlo (proxy cache)
> registru …`.

## Co je potřeba

Na tvém stroji:

- `docker` s `buildx` — `make k8s-image` jím staví a nahrává image webu a `make k8s-deploy` jím
  v registru zjišťuje jeho digest (`docker buildx imagetools inspect`). K registru musí být `docker`
  přihlášen (`docker login`),
- `helm` 3.8 nebo novější ([instalace](https://helm.sh/docs/intro/install/); chart je v registru
  OCI); ověřeno s Helm 3.22, s Helm 4 ne,
- `kubectl` s kontextem cílového clusteru, `make`, `curl` a Perl (jen jádro) pro `make new`.

V clusteru (ověření v závorce):

- ingress controller třídy `nginx`, tj. ingress-nginx (`kubectl --context <kontext> get ingressclass`);
  s jiným controllerem změň `ingresses.web.ingressClassName` a anotace `nginx.ingress.kubernetes.io/*`
  nahraď jeho obdobami — bez afinity podle cookie nastav u webu bez databáze `deployments.web.replicas: 1`,
- cert-manager s `ClusterIssuer`em, který umí vystavit certifikát pro tvou doménu
  (`kubectl --context <kontext> get clusterissuer`),
- DNS záznam `pwe-<název>.<doména>` mířící na ingress (adresa je po nasazení ve sloupci `ADDRESS`
  výpisu `make k8s-status`),
- pro nasazení s databází výchozí `StorageClass` (`kubectl --context <kontext> get storageclass`, jedna označená
  `(default)`; jinak doplň `storageClassName` do `statefulSets.<databáze>.volumeClaimTemplates`),
- uzly s architekturou `amd64` nebo `arm64` (`kubectl --context <kontext> get nodes -L kubernetes.io/arch`)
  a přístup k registru s image webu: soukromý repozitář a přihlašovací Secret — viz
  [Soukromý registr](#soukromý-registr). Když cluster na registr nedosáhne přímo, použij proxy
  cache (`K8S_PULL_REGISTRY`).

## Postup

### 1. Web

Web zakládá generátor; vznikne v `webapps/<web>/` i s `Dockerfile`, ze kterého se staví image webu:

```bash
make new WEB=mujweb.web ARGS='--title "Můj web"'                  # web bez databáze
make new WEB=mujweb.web ARGS='--title "Můj web" --db mariadb'     # web s databází (mariadb, mysql, postgres)
make check WEB=mujweb.web
```

Web, který už existuje, potřebuje jen `Dockerfile` z aktuální šablony (`make check` na starší
upozorní) — viz [Image webu](#image-webu).

### 2. Místní nastavení

Jednou:

```bash
cp kubernetes/local.env.example kubernetes/local.env
$EDITOR kubernetes/local.env
```

| Proměnná | Význam |
| --- | --- |
| `KUBE_CONTEXT` | kontext `kubectl`, do kterého se nasazuje. **Povinný a bez výchozí hodnoty** — bez něj `deploy`, `status`, `logs` ani `delete` nic neudělají |
| `K8S_NAMESPACE` | namespace (výchozí = název releasu `pwe-<název>`, každé nasazení má vlastní; založí se při prvním nasazení). Hodnota z `local.env` by platila pro všechna nasazení — předávej ji jen na příkazové řádce. Jinak než touto proměnnou se nenastavuje — `-n` a `--namespace` v `ARGS` skript odmítne |
| `K8S_DOMAIN` | doména; nasazení `<název>` poběží na `https://pwe-<název>.<K8S_DOMAIN>` (jinou adresu určuje `generic.pweHost` ve values) |
| `K8S_ISSUER` | `ClusterIssuer` cert-manageru |
| `K8S_REGISTRY` | registr, do kterého se image webu nahrává a ve kterém se zjišťuje jeho digest — viz [Image a tagy](#image-a-tagy). **Povinný**, např. `docker.io/muj-ucet` |
| `K8S_PULL_REGISTRY` | registr, ze kterého image tahá cluster — jen když se liší (proxy cache). Musí to být zrcadlo registru `K8S_REGISTRY`; s jiným `K8S_REGISTRY` změň i tuto proměnnou (viz [Image a tagy](#image-a-tagy)) |
| `K8S_IMAGE_TAG` | tag image webu (výchozí `latest`) — viz [Image a tagy](#image-a-tagy) |
| `K8S_PLATFORM` | platforma image webu (výchozí `linux/amd64`) |
| `K8S_HELM_ARGS` | další argumenty pro `helm`, např. `--set-string generic.pweMirror=harbor.example.com/dockerhub/library/` (předpona registru pro image třetích stran — nginx a databázi — platná pro všechna nasazení); dělí se na mezerách, hodnoty s mezerou nejdou |
| `K8S_TIMEOUT` | jak dlouho `make k8s-deploy` čeká na připravené pody (výchozí `10m`) |
| `K8S_TAIL` | počet řádků logu na kontejner pro `make k8s-logs` (výchozí `100`) |
| `K8S_MAX_LOG_REQUESTS` | z kolika kontejnerů smí `make k8s-logs` číst současně (výchozí `20`; zvyš při větším počtu podů) |
| `K8S_BUILDER` | builder pro `docker buildx` při `make k8s-image` (výchozí builder aktuálního kontextu dockeru) |
| `K8S_CHART`, `K8S_CHART_VERSION` | chart a jeho verze (výchozí `oci://registry.nixys.ru/nuc/nxs-universal-chart`, `3.2.2`) — např. kopie chartu ve vlastním registru |
| `K8S_ALLOW_TAG=1` | výjimka: nasadit jen podle tagu, když digest image nejde zjistit |
| `K8S_NEW_SECRETS=1` | výjimka: vygenerovat nová hesla i pro release, který už existuje nebo jehož stav v clusteru nejde zjistit (viz [Hesla](#hesla)) |
| `K8S_DELETE_WITHOUT_SECRETS=1` | výjimka: `make k8s-delete` odinstaluje release s hesly, i když na tomto stroji chybí `secrets-<název>.yml` (viz [Odinstalování](#odinstalování)) |


V `local.env` se píše `KLÍČ=hodnota`, uvozovky kolem hodnoty a mezery se odstraní. Neprázdná
proměnná prostředí má přednost, takže každou hodnotu lze přepsat i na příkazové řádce:
`make k8s-deploy K8S=mujweb KUBE_CONTEXT=jiny`.

Cluster se vybírá **jen** proměnnou `KUBE_CONTEXT` a namespace jen `K8S_NAMESPACE`. Proměnné,
kterými by je `helm` nebo `kubectl` vybraly jinak — všechny `HELM_KUBE*` (`HELM_KUBEAPISERVER`,
`HELM_KUBETOKEN`, `HELM_KUBECONTEXT` …), `HELM_NAMESPACE` a `KUBERNETES_MASTER` — skript před
spuštěním zruší, ať přišly z prostředí, nebo z `local.env`, a oznámí to (`[k8s] promenne … se
nepouziji`). `KUBECONFIG` se respektuje: určuje jen soubor s kontexty, kontext v něm vybírá vždy
`KUBE_CONTEXT`.

Bez `KUBE_CONTEXT`, `K8S_DOMAIN` (nebo `generic.pweHost`), `K8S_ISSUER` a `K8S_REGISTRY` se nic
nenasadí.

### 3. Hodnoty nasazení

Zkopíruj vzor podle profilu webu pod názvem svého nasazení. Název smí obsahovat jen malá písmena,
číslice a pomlčky a určuje release `pwe-<název>`, namespace i výchozí adresu webu:

```bash
# web bez databáze
cp kubernetes/values-template-static.yml kubernetes/values-mujweb.yml

# web s databází (stejně mysql a postgres)
cp kubernetes/values-template-mariadb.yml kubernetes/values-mujweb.yml
cp kubernetes/secrets-template-mariadb.example.yml kubernetes/secrets-mujweb.example.yml
```

V bloku `generic` souboru `values-mujweb.yml` nastav:

| Klíč | Hodnota |
| --- | --- |
| `pweWeb` | adresář webu ve `webapps/`, např. `mujweb.web` |
| `pweImage` | název image webu, např. `mujweb` (ne [vyhrazený název](#image-a-tagy)) |
| `pweHost` | celá adresa webu, např. `www.mujweb.cz`; prázdné = `pwe-mujweb.<K8S_DOMAIN>` |

`pweProfile` nech podle vzoru — musí odpovídat Dockerfilu webu (`make new` bez `--db` = `static`,
jinak profil databáze). Soubor `secrets-mujweb.example.yml` se neupravuje: skutečná hesla z něj při
prvním nasazení vygeneruje skript (viz [Hesla](#hesla)).

Co se nasadí, ukáže `make k8s-template K8S=mujweb` (ke clusteru se nepřipojuje).

Vlastní weby mají vlastní git mimo tento repozitář. Values svého webu verzuj v jeho repozitáři
(např. `webapps/mujweb.web/kubernetes/values.yml`) a do `kubernetes/` dej symbolický odkaz
`values-mujweb.yml`; soubor s hesly (`secrets-mujweb.yml`) do gitu nepatří nikde.

### 4. Image webu

```bash
make k8s-image K8S=mujweb
```

Sestaví `<K8S_REGISTRY>/<pweImage>:<K8S_IMAGE_TAG>` (výchozí tag `latest`) pro platformu
`K8S_PLATFORM` (výchozí `linux/amd64`) a nahraje ho do registru. `docker` musí být k registru
přihlášen. Co image obsahuje a co dělat, když je závislostní image jen místní nebo pro jinou
platformu, popisuje oddíl [Image webu](#image-webu).

### 5. Nasazení

```bash
make k8s-deploy K8S=mujweb       # helm upgrade --install, čeká na připravené pody
make k8s-status K8S=mujweb       # pody, služba, ingress, svazky, certifikát
make k8s-test   K8S=mujweb       # ověří web přes HTTPS včetně platnosti certifikátu
```

U webu s databází založí první nasazení `kubernetes/secrets-mujweb.yml` s náhodnými hesly —
**soubor si uschovej** (viz [Hesla](#hesla)).

Certifikát vystavuje cert-manager až po nasazení; s ověřením přes DNS to trvá obvykle 1–3 minuty.
Do té doby ingress odpovídá výchozím certifikátem a `make k8s-test` hlásí chybu certifikátu.

### Přehled cílů

| Příkaz | Co udělá |
| --- | --- |
| `make k8s-image K8S=<název>` | sestaví image webu a nahraje ho do registru |
| `make k8s-template K8S=<název>` | vypíše manifesty, které by se nasadily; ke clusteru se nepřipojuje, v registru jen zjišťuje digest (výpis obsahuje hesla — nikam ho nevkládej). Jde i se vzorem (`K8S=template-<profil>`), pak se nezjišťuje ani digest |
| `make k8s-deploy K8S=<název>` | nasadí nebo aktualizuje release `pwe-<název>` |
| `make k8s-deploy K8S=<název> ARGS=--dry-run=server` | zkouška nasucho: cluster manifesty jen zkontroluje, hesla se nezakládají (použije se vzor). Pozná se i v `K8S_HELM_ARGS`; `--dry-run=none` a `--dry-run=false` jsou skutečné nasazení, jinou hodnotu než `client`, `server` a `true` skript odmítne |
| `make k8s-status K8S=<název>` | stav releasu |
| `make k8s-test K8S=<název>` | ověří web přes HTTPS: úvodní stránku, statiku enginu (Bootstrap), statiku webu (`static/css/site.css`, má-li ji web) a `/healthz` |
| `make k8s-logs K8S=<název>` | posledních `K8S_TAIL` řádků logu všech kontejnerů; `ARGS=-f` průběžně, `ARGS='-c fcgi'` jen engine |
| `make k8s-delete K8S=<název>` | odinstaluje release (svazek databáze a certifikát zůstávají); u nasazení s hesly jen tehdy, když je na stroji `secrets-<název>.yml` — viz [Odinstalování](#odinstalování). `ARGS=--dry-run` jen vyzkouší |

Argumenty, které by změnily cluster, kontext, přihlášení nebo namespace, skript odmítne — i v
`K8S_HELM_ARGS`:

- u všech příkazů `--kube-context`, `--kubeconfig`, `--kube-apiserver`, `--kube-token`, `--kube-as-*`,
  `--kube-ca-file`, `--kube-insecure-skip-tls-verify`, `--kube-tls-server-name`, `--context`,
  `--cluster`, `--server` a `--namespace`,
- u `template`, `deploy` a `delete` (a v `K8S_HELM_ARGS`) krátké `-n`, i slepené s hodnotou nebo za
  jiným krátkým přepínačem (`-njiny`, `-n=jiny`, `-in jiny`),
- u `logs` krátké `-s` (API server) a `-n`, opět i slepené (`-shttps://…`, `-s=…`, `-fs …`), a přepínače
  přihlášení a ověření serveru (`--user`, `--username`, `--password`, `--token`, `--as`, `--as-group`,
  `--client-certificate`, `--client-key`, `--certificate-authority`, `--insecure-skip-tls-verify`,
  `--tls-server-name`).

Krátké přepínače s hodnotou projdou, i když jejich hodnota tato písmena obsahuje (`-f values-navic.yml`,
`-c nginx`).

## Aktualizace a návrat

- **Nasazuje se podle digestu** (viz [Image a tagy](#image-a-tagy)). Zjištění digestu potřebuje na
  stroji, ze kterého se nasazuje, `docker` s přístupem k registru. Když digest zjistit nejde (image
  v registru není, registr je nedostupný nebo `docker` není přihlášen), nasazení skončí chybou;
  s `K8S_ALLOW_TAG=1` nasadí jen podle tagu — nový image pod stejným tagem pak pody nevymění.
- **Nová verze webu nebo enginu:** `make k8s-image K8S=<název> && make k8s-deploy K8S=<název>`
  (engine se do image bere z pracovní kopie). Pro produkci použij neměnný tag, např.
  `K8S_IMAGE_TAG=1.4.0` (u obou příkazů), ne `latest`.
- Návrat k předchozí verzi: `helm --kube-context <kontext> -n pwe-<název> rollback pwe-<název>`.

## Nasazení bez make

`make k8s-deploy` jen skládá příkaz `helm`. Totéž ručně — digest tagu vypíše
`docker buildx imagetools inspect docker.io/muj-ucet/mujweb:1.4.0 --format '{{.Manifest.Digest}}'`:

```bash
helm upgrade --install pwe-mujweb oci://registry.nixys.ru/nuc/nxs-universal-chart --version 3.2.2 \
    --kube-context <kontext> --namespace pwe-mujweb --create-namespace --wait --timeout 10m \
    -f kubernetes/values-mujweb.yml \
    --set-string generic.pweRegistry=docker.io/muj-ucet \
    --set-string generic.pweImageTag=1.4.0@sha256:<digest> \
    --set-string generic.pweDomain=example.com \
    --set-string generic.pweIssuer=letsencrypt
```

Pro nasazení s databází přidej `-f kubernetes/secrets-mujweb.yml`.

Bez `generic.pweRegistry` a `generic.pweImageTag` platí hodnoty z values souboru — ve vzoru zástupný
registr `docker.io/muj-ucet` a tag `latest` bez digestu. Tag bez digestu se hodí jen na zkoušku:
chart nastavuje `imagePullPolicy: IfNotPresent`, takže uzel, který už image `latest` má, si novější
nestáhne, a nový image pod stejným tagem pody nevymění.

## Image webu

Image webu vzniká z `webapps/<web>/Dockerfile`, který zakládá `make new`. Staví se vždy
z kořene repozitáře a skládá se ze tří částí: **závislostní image** `<registr>/pwe-<profil>:<tag>`
(web bez databáze `pwe-base`; jen knihovny a ovladač databáze), **engine zkopírovaný z pracovní
kopie** (adresář `PWE/` do `/PWE/PWE`) a **web** (`/PWE/webapps/<web>`). Podrobnosti:
[`docs/17-nasazeni.md`](../docs/17-nasazeni.md).

`make k8s-image` staví image z těchto částí:

- **Engine** v image je vždy ten z pracovní kopie (kontext sestavení je kořen repozitáře); jeho
  verzi říká soubor `/PWE/PWE/VERSION` v image.
- **Závislostní image** je `<PWE_IMAGE_REGISTRY>/pwe-<profil>:<PWE_IMAGE_TAG>`, u webu bez databáze
  (`pweProfile: static`) `<PWE_IMAGE_REGISTRY>/pwe-base:<PWE_IMAGE_TAG>`. Výchozí je `ghcr.io/kukam`
  a verze z `PWE/VERSION`, tedy knihovny, které k enginu v pracovní kopii patří. `PWE_IMAGE_TAG`
  vybírá jen závislosti, verzi enginu neurčuje.

Závislostní image musí existovat pro platformu clusteru:

- **Je v registru** (pipeline ho publikuje pro `linux/amd64` i `linux/arm64`) a v místním Dockeru
  pod tímto tagem není: nic dalšího není potřeba, `buildx` si stáhne správnou platformu.
- **Stroj má stejnou platformu jako uzly clusteru:** stačí místní image z `make images`.
- **Jiná platforma** (typicky Mac s Apple Silicon a cluster s uzly amd64) a závislostní image jen
  místní: sestav ho pro platformu clusteru pod vlastním tagem a ten předej při sestavení webu:

  ```bash
  docker build --platform linux/amd64 --target mariadb \
      -t ghcr.io/kukam/pwe-mariadb:3.2.0-amd64 -f PWE/docker/Dockerfile .
  PWE_IMAGE_TAG=3.2.0-amd64 make k8s-image K8S=mujweb
  ```

  (`--target` je stage závislostního image: `base` pro web bez databáze — image `pwe-base` —, jinak
  `mariadb`, `mysql` nebo `postgres`.) `make images` se na to nehodí: označuje vždy tagy `<verze>`
  a `latest`, takže by image pro platformu stroje, které používá vývojový stack a nástroje,
  nahradil. Postup je ověřený na stroji arm64 (sestavení závislostního image pro
  `linux/amd64` i image webu nad ním); nahrání do registru a nasazení v clusteru v tomto uspořádání
  ověřené není.

Když je závislostní image v místním Dockeru jen pro jinou platformu, `make k8s-image` skončí chybou
s tímto návodem (`mistni image … neni pro platformu …`). Jinak by sestavení podle verze Dockeru
skončilo nesrozumitelnou chybou (`no match for platform in manifest`), nebo by vznikl image webu
s binárkami jiné architektury a pody by v clusteru padaly na `exec format error`.

**Dockerfile z dřívější šablony** `make k8s-image` odmítne (`webapps/<web>/Dockerfile je z drivejsi
sablony (…)`). Pozná ho podle základu, který neexistuje (image `pwe` jako zdroj enginu,
`pwe-static`), nebo podle mazání webu ze základního image. Závislostní image engine
neobsahují: sestavení by skončilo zavádějící chybou, a kde v místním Dockeru zůstal starý tag,
prošlo by a web by dostal starý engine. Nový Dockerfile získáš tak, že web vygeneruješ jinam a
převezmeš z výsledku jen `Dockerfile` (vlastní úpravy přenes ručně):

```bash
PWE/tools/new-webapp.pl mujweb.web --db mariadb --dir /tmp/mujweb-novy     # web bez databáze: bez --db
cp /tmp/mujweb-novy/Dockerfile webapps/mujweb.web/Dockerfile
make check WEB=mujweb.web                                                  # úplná kontrola Dockerfile proti šabloně
```

Tajné hodnoty webu (hesla SMTP, klíče platební brány) nepatří do values souboru ani do image: dej je
do `secrets-<název>.yml` (blok `secrets`) a do kontejneru je předej přes `envsFromSecret`, soubory
(např. soukromý klíč brány) přes svazek typu `secret`.

### Soukromý registr

Image webu obsahuje engine a **celý adresář webu**: zdrojový kód (`Pages/`, `Services/`, `Entities/`,
`Sites/`) i `conf/web.conf` a `conf/<profil>.conf`. Vynechané jsou jen `conf/local.env`, soukromé
klíče a dočasná data (kořenový `.dockerignore`). Kdo image stáhne, má zdrojový kód webu — vlastní
web proto nahrávej do **soukromého** repozitáře (Docker Hub zakládá nový repozitář jako veřejný,
pokud ho předem nezaložíš jako soukromý).

Cluster pak potřebuje přihlašovací Secret v namespace a odkaz na něj ve values:

```bash
kubectl --context <kontext> create namespace pwe-<název>     # pokud ještě neexistuje
kubectl --context <kontext> -n pwe-<název> create secret docker-registry regcred \
    --docker-server=<registr> --docker-username=<uživatel> --docker-password=<token>
```

```yaml
generic:
  extraImagePullSecrets:
    - name: regcred
```

Tato varianta v clusteru ověřená není.

### Databáze

Každý databázový vzor nasazuje k webu jeden pod databáze (blok `statefulSets`) a `pweProfile` v něm
odpovídá ovladači: závislostnímu image `pwe-<profil>`, nad kterým se image webu staví, a souboru
`conf/<profil>.conf` webu.

| Vzor | Databáze | Proměnné hesel | Port | Svazek |
| --- | --- | --- | --- | --- |
| `values-template-mariadb.yml` | MariaDB 11.8 | `MARIADB_*` | 3306 | `/var/lib/mysql` |
| `values-template-mysql.yml` | MySQL 8.4 | `MYSQL_*` | 3306 | `/var/lib/mysql` |
| `values-template-postgres.yml` | PostgreSQL 18 | `POSTGRES_*` | 5432 | `/var/lib/postgresql` |

Web založený s `--db <profil>` začni kopií vzoru téhož profilu a jeho vzoru hesel. Varianty MySQL
a PostgreSQL jsou ověřené jen vyrenderováním manifestů.

**Databáze mimo cluster:** smaž blok `statefulSets`, `PWE_CONF_dbi_db1_host` nastav na její adresu
(jiný port: přidej `PWE_CONF_dbi_db1_port`), `generic.pweDbName` a `pweDbUser` podle té databáze
a před prvním nasazením si sám založ `secrets-<název>.yml` s jejím heslem v proměnné hesla podle
vzoru (`MARIADB_PASSWORD`, `MYSQL_PASSWORD`, resp. `POSTGRES_PASSWORD`; jinak skript vygeneruje
náhodné).

## Konfigurace enginu

Engine v podu čte `conf/web.conf` webu z image. Hodnoty pro cluster se přepisují proměnnými
`PWE_CONF_<sekce>_<klíč>` v `deployments.web.containers` (kontejner `fcgi`, pole `env`) — přepsat
lze jen klíč, který v konfiguraci webu existuje. Příklady už ve values souborech:

| Proměnná | Proč |
| --- | --- |
| `FCGI_SOCKET_PATH=127.0.0.1:7779` | engine poslouchá na FastCGI socketu (bez ní by obsloužil jeden požadavek a skončil), a to jen na loopbacku podu — z jiných podů port dostupný není. Vyžaduje engine 2.2.1 nebo novější; starší umí jen `:7779` (všechna rozhraní) |
| `PWE_CONF_pwe_development=0` | drží web v provozním režimu (žádný výpis dat šablon, žádná skupina `admin` pro všechny); image webu z aktuální šablony `Dockerfile` má tuto hodnotu zapečenou, values ji uvádějí výslovně kvůli image ze starší šablony |
| `PWE_CONF_http_base_url` | adresa webu pro odkazy generované mimo požadavek |
| `PWE_CONF_log_logout=STDERR` | log enginu jde do logu kontejneru (`make k8s-logs`) |
| `PWE_CONF_dbi_db1_*` | připojení k databázi (jen nasazení s databází); heslo se bere ze Secretu |
| `PWE_CONF_dbi_db1_loglevel=0`, `PWE_CONF_dbi_db1_logfile=/dev/null` | vypne trasování DBI: s `loglevel` 1 by se každé SQL včetně vázaných hodnot (e-maily, hashe hesel) zapisovalo do souboru v kontejneru, bez rotace |
| `TZ` | časové pásmo pro start enginu; pro požadavky ho předává nginx podu (`fastcgi_param TZ`). Obojí z `generic.pweTimezone` (image běží v UTC) |

`PWE_CONF_pwe_home` a `PWE_PROFILE` se nenastavují: má je zapečené image webu.
`PWE_CONF_pwe_core=/PWE/PWE` má už základ `pwe-base`. Pracovní adresáře webu (`ramdisk/`, `sessions/`, `uploadfile/`, `log/`) a symlink
`conf/database.conf` zakládá Dockerfile webu při sestavení; pracovní adresáře při něm dostává
uživatel image (uid a gid 10001), pod kterým engine běží.

## Hesla

`secrets-<název>.yml` obsahuje heslo správce databáze a heslo uživatele, pod kterým se připojuje
engine (PostgreSQL jen jedno heslo). Databáze si hesla zapíše do svého svazku **při prvním startu**;
pozdější změna v souboru je v databázi sama nezmění.

- Soubor **není v gitu** — na jiný stroj (kolega, CI) ho musíš přenést sám.
- Dokud release běží, obnovíš ho z clusteru:
  `helm --kube-context <kontext> -n pwe-<název> get values pwe-<název> -o yaml` (klíč `secrets`).
- Když soubor chybí a release nebo jeho svazek databáze v clusteru už existuje, `make k8s-deploy`
  nová hesla **nevygeneruje** a skončí chybou s touto radou. Nová hesla vynutíš `K8S_NEW_SECRETS=1`
  — databáze ve svazku ale zůstane se starými.
- Nová hesla se založí jen tehdy, když release **prokazatelně neexistuje**: `helm status` ohlásí
  `release: not found` a dotaz `kubectl` na svazky releasu proběhne úspěšně a nic nenajde. Když
  stav zjistit nejde (nedostupný cluster, překlep v `KUBE_CONTEXT`, vypršené přihlášení, chybějící
  oprávnění nebo program `kubectl`), `make k8s-deploy` hesla nezaloží, nic nenasadí a skončí kódem 2
  s hláškou `stav releasu … v clusteru nelze zjistit (…)` nebo `svazky releasu … v clusteru nelze
  zjistit (…)` — soubor s hesly po takovém běhu nevznikne. Oprav připojení a spusť nasazení znovu;
  výjimka je opět `K8S_NEW_SECRETS=1` (stav clusteru se pak nezjišťuje vůbec).
- Zkouška nasucho (`--dry-run`, `--dry-run=client|server|true` v `ARGS` nebo v `K8S_HELM_ARGS`) hesla
  nezakládá a použije vzor; `--dry-run=none` a `--dry-run=false` jsou skutečné nasazení se
  skutečnými hesly.
- Po nechtěném nasazení s jinými hesly vrátí původní Secret
  `helm --kube-context <kontext> -n pwe-<název> rollback pwe-<název>`.
- `make k8s-delete` odmítne release odinstalovat, když na stroji soubor s hesly chybí — viz
  [Odinstalování](#odinstalování).
- Když soubor ztratíš i s releasem a svazek zůstane, změň heslo přímo v databázi, nebo svazek smaž
  a databázi nech založit znovu.
- Výstup `make k8s-template` a `helm get values` obsahuje hesla — nikam ho nevkládej.

## Škálování a data

- **Počet podů:** `deployments.web.replicas`. Každý pod obsluhuje jeden dynamický požadavek
  najednou.
- **Web bez databáze:** stav návštěvníka je v souborech podu (`pwe.save_opt_to = file`) a zaniká
  s podem. Ingress proto drží návštěvníka u jednoho podu (anotace `affinity: cookie`).
- **Limit počtu pokusů (služba `Throttle`):** web s databází počítá v tabulce `throttle`, společné všem
  podům. Web bez databáze počítá v souborech podu — každý pod má vlastní počítadlo a skutečný limit je
  násobkem počtu podů; kde na limitu záleží, nastav ho na ingressu (ingress-nginx: anotace
  `nginx.ingress.kubernetes.io/limit-rpm`).
- **Nahrané soubory:** aby je viděly všechny pody a přežily jejich výměnu, nahraď ve
  `values-<název>.yml` svazek `uploadfile` typu `emptyDir` sdíleným svazkem (položky `nginx-conf`
  a `static` v seznamu `volumes` ponech — samostatný soubor přes `-f` by seznam nahradil celý):

  ```yaml
  deployments:
    web:
      volumes:
        - name: nginx-conf
          type: configMap
        - name: static
          type: emptyDir
        - name: uploadfile
          type: pvc              # PVC <release>-uploadfile
  pvcs:
    uploadfile:
      annotations:
        helm.sh/resource-policy: keep   # make k8s-delete svazek s nahranými soubory nesmaže
      accessModes: ["ReadWriteMany"]
      size: 5Gi
      storageClassName: <třída úložiště s podporou ReadWriteMany>
  ```

  Bez anotace `keep` smaže `make k8s-delete` svazek i s nahranými soubory. U webu s databází pak
  nejsou potřeba anotace `affinity` a `session-cookie-name` u ingressu. Engine běží pod uid 10001
  a do svazku musí smět zapisovat: kořen trvalého svazku obvykle patří rootovi, proto k němu přidej
  `fsGroup` podu (kubelet svazku nastaví skupinu 10001 a právo zápisu pro ni; `seccompProfile`
  v témže bloku ponech):

  ```yaml
  deployments:
    web:
      securityContext:
        fsGroup: 10001
        seccompProfile:
          type: RuntimeDefault
  ```

  Úložiště bez podpory změny vlastníka (některé exporty NFS) potřebuje práva nastavit na své straně
  (adresář zapisovatelný pro uid nebo gid 10001). Tato varianta v clusteru ověřená není.
- **Databáze:** jeden pod databáze se svazkem 1 Gi z výchozí třídy úložiště
  (`statefulSets.<databáze>.volumeClaimTemplates`). Je to minimum pro malý web, ne vysoká
  dostupnost; zálohy řeš zvlášť.

## Odinstalování

```bash
make k8s-delete K8S=mujweb
```

Odstraní release (pody, služby, ingress, ConfigMap, Secret s hesly). **Zůstává** svazek databáze
(u MariaDB `data-pwe-mujweb-mariadb-0`), svazky s anotací `keep` a Secret s certifikátem
(`pwe-mujweb-web-tls`) — nové nasazení na ně naváže; skript je po odinstalování vypíše. Úplné
smazání včetně dat:

```bash
kubectl --context <kontext> -n pwe-mujweb delete pvc data-pwe-mujweb-mariadb-0
kubectl --context <kontext> -n pwe-mujweb delete secret pwe-mujweb-web-tls
```

**Pojistka hesel:** hesla databáze jsou jen v `secrets-<název>.yml` a v releasu. Když soubor na
tomto stroji chybí, odinstalování by smazalo jejich poslední kopii, zatímco svazek databáze
zůstává — nové nasazení by se k němu nepřipojilo. `make k8s-delete` proto u nasazení s hesly (má
vzor `secrets-<název>.example.yml`) bez místního `secrets-<název>.yml` skončí kódem 2 a nic
neodinstaluje. Hesla nejdřív ulož (výstup obsahuje hesla — nikam ho nevkládej):

```bash
helm --kube-context <kontext> -n pwe-mujweb get values pwe-mujweb -o yaml     # klíč secrets
```

nebo soubor zkopíruj ze stroje, odkud se nasazovalo. Když data ani hesla nepotřebuješ, odinstaluj
release výslovně: `make k8s-delete K8S=mujweb K8S_DELETE_WITHOUT_SECRETS=1`. Zkouška nasucho
(`ARGS=--dry-run`) pojistku nepotřebuje — nic neodinstaluje.

`make k8s-delete` odinstaluje vždy jen release daného nasazení. V `ARGS` smí být jen přepínače helmu
(`ARGS='--timeout 5m'`); název dalšího releasu skript odmítne (`argument '…' by helm vzal jako dalsi
release`), protože by obešel pojistku hesel — další nasazení odinstaluj samostatným příkazem.

## Přechod ze vzorových nasazení

Nasazení `example-static`, `example-mariadb`, `example-mysql` a `example-postgres` (image
`pwe-example-*` se vzorovým webem) skript nezná: jejich values soubory v repozitáři nejsou a image se
nepublikují. Release, který z nich v clusteru zůstal, odinstaluj přímo helmem — nejdřív si ověř
kontext a namespace:

```bash
helm --kube-context <kontext> -n pwe-example-mariadb status pwe-example-mariadb
helm --kube-context <kontext> -n pwe-example-mariadb uninstall pwe-example-mariadb
kubectl --context <kontext> -n pwe-example-mariadb get pvc,secret        # svazek databáze a certifikát zůstávají
```

Místní soubory `kubernetes/secrets-example-*.yml` s hesly těchto releasů skript nepoužívá a nemaže;
smaž je sám, až svazek databáze nebudeš potřebovat.

## Řešení potíží

| Projev | Příčina a řešení |
| --- | --- |
| `neni nastaven KUBE_CONTEXT` | skript záměrně nepoužívá aktuální kontext; doplň `KUBE_CONTEXT` do `kubernetes/local.env` |
| `prepinac '…' neni povolen` | přepínač v `ARGS` nebo `K8S_HELM_ARGS` by změnil cluster, kontext, přihlášení nebo namespace — nastav `KUBE_CONTEXT`, resp. `K8S_NAMESPACE` (viz [Přehled cílů](#přehled-cílů)) |
| `[k8s] promenne HELM_KUBE… se nepouziji` | v prostředí nebo v `local.env` je proměnná, kterou by `helm` či `kubectl` vybraly cluster nebo namespace jinak; skript ji zrušil — není to chyba, ale proměnnou raději odstraň |
| `make k8s-deploy`: `digest image … nelze zjistit` | image webu s tímto tagem v registru není (`make k8s-image`), `docker` k registru nemá přístup (`docker login`), nebo chybí `docker` či `K8S_REGISTRY`; výjimka `K8S_ALLOW_TAG=1` |
| `kubernetes/values-template-….yml je vzor hodnot, ne nasazeni` | se vzorem jde jen `make k8s-template`; zkopíruj ho pod názvem svého nasazení a nastav `generic.pweWeb` a `generic.pweImage` (viz [Postup](#postup), krok 3) |
| `digest image … nelze zjistit (docker nevypsal digest tvaru sha256:<64 hex>, ale: …)` | `docker buildx imagetools inspect` skončil úspěšně, ale nevypsal digest — jako digest se bere jen řádek přesného tvaru; digest lze předat i výslovně: `K8S_IMAGE_TAG=<tag>@sha256:<digest>` |
| `[k8s] image se overuje v registru …, cluster ho ale taha z … (K8S_PULL_REGISTRY)` | oznámení, ne chyba: `K8S_PULL_REGISTRY` se liší od `K8S_REGISTRY`. Je to v pořádku jen tehdy, když jde o zrcadlo (proxy cache) téhož registru — jinak změň i `K8S_PULL_REGISTRY` |
| pod webu zůstává ve stavu `CreateContainerConfigError`, v událostech `container has runAsNonRoot and image will run as root` | image webu je sestavený starší šablonou `Dockerfile` (bez instrukce `USER`; `make check` vypíše `WARN image webu bezi jako root`). Převezmi nový `Dockerfile` z generátoru a image sestav znovu; `runAsNonRoot` z hodnot neodstraňuj |
| engine po přechodu na nový image nezapíše do trvalého svazku (`Permission denied` v logu, upload končí chybou) | svazek založil dřívější image jako root; engine teď běží pod uid 10001 — nastav `fsGroup: 10001` podu (viz [Škálování a data](#škálování-a-data)), nebo jednorázově změň vlastníka dat svazku na `10001:10001` |
| `generic.pweImage '…' je vyhrazeny nazev image PWE (…)` | `pweImage` je závislostní image (`pwe-base`, `pwe-<profil>`, `pwe-debugger` — jen knihovny, nasadit ho nejde), nebo zrušený `pwe`, `pwe-static` či `pwe-example-*`. Image webu pojmenuj jinak, např. podle webu (viz [Image a tagy](#image-a-tagy)) |
| `generic.pweImage '…' neni nazev image` | `pweImage` je název image bez registru a tagu (malá písmena, číslice, `. _ - /`): registr patří do `K8S_REGISTRY`, tag do `K8S_IMAGE_TAG` |
| `generic.pweProfile '…' neni profil PWE` | `pweProfile` je `static` (web bez databáze), `mariadb`, `mysql` nebo `postgres` |
| `make k8s-image`: `webapps/<web>/Dockerfile je z drivejsi sablony (…)` | Dockerfile webu počítá se základním image, který obsahoval engine (zrušený `pwe` nebo `pwe-static`, mazání webu ze základu) — vygeneruj nový, viz [Image webu](#image-webu) |
| `make k8s-image`: `webapps/<web>/Dockerfile stavi nad zavislostnim image profilu (FROM .../pwe-${PWE_PROFILE}), ale generic.pweProfile … je static` | Dockerfile webu s databází se nasazuje s `pweProfile: static` — image `pwe-static` neexistuje. Nastav `pweProfile` na profil databáze (`mariadb`, `mysql`, `postgres`); u webu bez databáze je Dockerfile z dřívější šablony a vygeneruj nový, viz [Image webu](#image-webu) |
| `docker build` image webu skončí na `Zakladni image … neobsahuje engine` | Dockerfile webu je z dřívější šablony, která engine čekala v základním image (`make k8s-image` takový Dockerfile odmítne ještě před sestavením) — vygeneruj nový, viz [Image webu](#image-webu) |
| `make k8s-image`: `mistni image … neni pro platformu linux/amd64` | závislostní image máš místně jen pro jinou platformu — viz [Image webu](#image-webu) |
| `make k8s-image`: `pull access denied` / `not found` u image `pwe-<profil>` nebo `pwe-base` | závislostní image s tímto tagem není místně ani v registru — `make images`, případně `PWE_IMAGE_TAG` |
| `make k8s-deploy`: `secrets-<název>.yml chybi, ale release … uz existuje` | viz [Hesla](#hesla) |
| `make k8s-deploy`: `stav releasu pwe-<název> v clusteru nelze zjistit (…)` nebo `svazky releasu pwe-<název> v clusteru nelze zjistit (…)` | soubor s hesly chybí a skript nedokázal ověřit, že release ani jeho svazek neexistují (v závorce je chyba `helm`, resp. `kubectl`): nedostupný cluster, překlep v `KUBE_CONTEXT`, vypršené přihlášení, chybějící oprávnění nebo program `kubectl`. Hesla se nezaložila a nic se nenasadilo — oprav příčinu a spusť nasazení znovu; výjimka `K8S_NEW_SECRETS=1` (viz [Hesla](#hesla)) |
| `make k8s-delete`: `secrets-<název>.yml na tomto stroji chybi` | hesla databáze by po odinstalování zůstala jen ve svazku — nejdřív je ulož, nebo `K8S_DELETE_WITHOUT_SECRETS=1` (viz [Odinstalování](#odinstalování)) |
| pod ve stavu `ImagePullBackOff` | cluster image nestáhne: image není v registru, registr je soukromý (viz [Soukromý registr](#soukromý-registr)), nebo `K8S_PULL_REGISTRY` míří jinam než na zrcadlo registru `K8S_REGISTRY` (skript na rozdíl registrů při nasazení upozorňuje, viz [Image a tagy](#image-a-tagy)); `kubectl --context <kontext> -n pwe-<název> describe pod <pod>` |
| pod ve stavu `Init:CrashLoopBackOff` nebo `CrashLoopBackOff`, v logu `exec format error` | image je pro jinou platformu než uzly — nastav `K8S_PLATFORM` a znovu `make k8s-image` |
| kontejner `fcgi` se restartuje, v logu `Couldn't chmod(127.0.0.1:7779)` | image obsahuje engine starší než 2.2.1, který adresu `host:port` neumí — nasaď novější image, nebo ve values změň `FCGI_SOCKET_PATH` na `":7779"` |
| `make k8s-test`: chyba certifikátu | certifikát se ještě vystavuje (`make k8s-status`, sloupec `READY` u certifikátu); důvod případné chyby: `kubectl --context <kontext> -n pwe-<název> describe certificate pwe-<název>-web-tls` |
| při prvním nasazení je v logu `fcgi` několikrát `[E] … Connect to mariadb … error:2003 Can't connect` (u jiné databáze obdobně) | databáze teprve startuje; engine zkouší připojení po 1 s, nejvýš 60×. Jakmile se připojí, pokračuje; když se do té doby nepřipojí, proces skončí (`Unable connect to db1`) a Kubernetes kontejner spustí znovu |
| v logu `fcgi` druhého podu je `Dbversion: migraci databaze dbid:db1 provadi jiny proces, cekam na zamek spojeni (… s)` | není to chyba: schéma právě zakládá (migruje) první pod a druhý čeká na zámek migrace; jakmile první skončí, pokračuje sám. První hláška je úrovně info (při `log.loglevel` 2 z values vidět není), po 30 s čekání se opakuje jako `[E]`. Když čekání nekončí a žádný pod nemigruje, podívej se do logu prvního podu (`make k8s-logs K8S=<název> ARGS='-c fcgi'`) |
| pod `fcgi` se restartuje, v logu `Connect to mariadb … connect_status:0 error:1045 Access denied` | heslo v `secrets-<název>.yml` nesouhlasí se svazkem databáze — viz [Hesla](#hesla) |
| událost `Startup probe failed: … Connection refused` krátce po startu | engine se ještě připojuje k databázi nebo provádí migrace — je to v pořádku, dokud pod do 10 minut naběhne |
| `make k8s-deploy` skončí na `context deadline exceeded` | pody se do limitu nepřipravily; `make k8s-status` a `make k8s-logs` ukážou proč (limit: `K8S_TIMEOUT`, výchozí `10m`) |
| web odpovídá `502` | kontejner `fcgi` neběží nebo neposlouchá na `127.0.0.1:7779` — `make k8s-logs K8S=<název> ARGS='-c fcgi'` |
