# AGENTS.md — pokyny pro AI asistenty pracující s PWE

Tento soubor čtou AI nástroje (Claude Code, Cursor, Copilot, …) automaticky. Slouží
jako rychlá a závazná příručka pro generování a úpravu kódu nad **PWE (Perl Web
Engine)**. Plná dokumentace je ve složce [`docs/`](docs/README.md).

> **Co je co v repozitáři:**
>
> - [`PWE/`](PWE/README.md) = **engine** — adresář `PWE/` v kořeni repozitáře (`pwe.fcgi`,
>   `debug.cgi` = tentýž engine pod jiným jménem pro ladění ve VS Code přes nginx `/debug.cgi`,
>   `Libs/`, `templates/`, `assets/`, sdílené `Pages/ Sites/ Services/ Entities/`, `tools/`,
>   `t/`, `VERSION`). Neupravuje se kvůli jednomu webu; opravy chyb jen s regresním testem.
>   Cesty v tomto souboru jsou relativní ke kořeni repozitáře (ten se po `git clone` obvykle
>   jmenuje také `PWE`); v kontejneru je repozitář v `/PWE`, engine tedy v `/PWE/PWE/`.
> - [`webapps/`](webapps/README.md) = **písek**: konkrétní weby, každý v `webapps/<nazev>/`.
>   Web **neobsahuje kód enginu ani symlinky na něj** — engine ho najde přes
>   `PWE_CONF_pwe_home` a to, co si web z enginu bere, vyjmenovává jeho `conf/web.conf`
>   (`pwe.core_pages`, `core_sites`, `core_services`, `core_entities`); `pwe.require_core`
>   hlídá verzi enginu. Stejný název modulu ve webu i v enginu = platí web.
>   Slovo `core` v těchto názvech (i v `PWE_CONF_pwe_core`, `getCore()`) znamená „kořen
>   enginu“ = adresář `PWE/`; adresář jménem `core` v repozitáři není a názvy klíčů se nemění.
> - **Hotový web repozitář enginu neobsahuje.** Vlastní weby mají vlastní repozitář
>   (`.gitignore: webapps/*`); `webapps-example/` jsou historické weby (mimo git) — **jen ke čtení**.
> - [`docs/ukazky/`](docs/ukazky/README.md) = **příklady, ze kterých jde sestavit běžící web**: bloky
>   dokumentace označené komentářem `pwe-web` (příkaz, celý soubor, úprava souboru, tabulka ověření).
>   `make docs-web WEB=ukazky.web` (bez databáze), `WEB=ukazky-db.web` (s databází) nebo `WEB=ukoly.web`
>   (tutoriál [`docs/12`](docs/12-tutorial-ukolnicek.md)) web sestaví do `webapps/` a projde tabulky
>   ověření; totéž dělá test `PWE/t/54-docs-web.t`. Příklad v dokumentaci je tedy zároveň testem.
>
> Detailně: [`docs/01-uvod.md`](docs/01-uvod.md) a [`docs/03-struktura-webu.md`](docs/03-struktura-webu.md).

---

## 0. Typický úkol: nový web podle zadání

Postup, nástroje a kontrolní seznamy jsou v
[`docs/21-novy-web-podle-zadani.md`](docs/21-novy-web-podle-zadani.md). Ve zkratce
(engine běží v kontejneru z image `ghcr.io/kukam/pwe-*` s tagem verze enginu z `PWE/VERSION`; `make` volá
skripty v `PWE/tools/` — skripty `*.pl` spouští hostitelský Perl, stačí jádro, a zbytek si odbaví
v kontejneru):

```bash
make new WEB=mujweb.web ARGS='--title "Můj web" --lang CZE,EN [--db mariadb] [--accounts]'
make module TYPE=page WEB=mujweb.web NAME=kontakt ARGS='--site Default --services UserAccount'
make check WEB=mujweb.web                          # konvence, perl -c, smoke requesty
make cgi WEB=mujweb.web Q='page=kontakt&func=default'   # jeden request v CGI režimu
make cgi WEB=mujweb.web Q='page=cron&func=minute' ARGS=--cli   # akce cli (úloha cronu): jen tělo, kód 0/4/5
make passwd                                        # hash hesla do konfigurace (heslo čte bez výpisu)
make maintenance WEB=mujweb.web ARGS='on|off|status'   # režim údržby (stránky odpovídají 503)
make run WEB=mujweb.web PROFILE=static|mariadb     # celý stack: http://127.0.0.1:7778/
make docs-web WEB=ukazky.web                       # web sestavený z příkladů v dokumentaci + ověření
```

Cíle `make`, které pracují s webem, vyžadují `WEB` zadaný výslovně (výchozí web není — bez něj končí
hláškou `Zadej web: make <cíl> WEB=<nazev>.web`); znak dolaru se v `ARGS` a `Q` píše zdvojeně (`$$`).
Web z `make new` je čistý: z enginu si bere jen stránky `css`, `errorPage` a `systemPage`. Ukázkové stránky
enginu (`ajaxExamples`, `formExamples`, `responsive` se vzhledem `Responsive`) zapneš doplněním do
`pwe.core_pages` a `pwe.core_sites` — jen pro vývoj, do provozu nepatří. Hotové příklady každé funkce
enginu (kód + ověřené odpovědi) jsou v [`docs/ukazky/`](docs/ukazky/README.md). Volba `--accounts` (jen s `--db`)
založí web s účty uživatelů z enginu: stránka `account`, služby `Accounts` a `Email`, entity `Account`
a `MailQueue`, sekce `accounts`, kroky migrace (`mailqueue`, `account`, sloupec `session.uid`), služba
`UserAccount` napojená na přihlášený účet a položka menu
([`docs/16`](docs/16-nastroje.md#účty-uživatelů---accounts)).

1. Ze zadání odvoď: databáze ano/ne, seznam stránek, jazyky, přihlášení, e-maily.
2. Vygeneruj kostru webu a stránek nástroji výše (ne ručně, ne kopírováním jiného webu).
3. Piš jen do `webapps/<nazev>/`. Vzhled = `Sites/Default/layout_*.html` +
   `static/css/site.css`; texty = `rb*.tmpl`; logika = `Pages/`, `Services/`, `Entities/`;
   co se bere z enginu = `conf/web.conf` (`pwe.core_*`).
4. Ověř `make check`, projdi stránky, zkontroluj log na `[E]`, doplň
   `webapps/<nazev>/README.md`.

Web z `make new` má **bezpečné výchozí hodnoty** — nevracej je zpět, zapínej jen to, co zadání
potřebuje: `pwe.development => 0` (vývojový režim = výpis dat šablon a skupina `admin` pro každého
návštěvníka; pro vývoj jen `PWE_CONF_pwe_development=1` v `conf/local.env`, image webu má zapečené 0),
nahrávání souborů vypnuté (`pwe.cgi_disableupload => 1`, tělo requestu nejvýš 1 MB), `uploadfile/`
engine neservíruje, `.htaccess` povoluje jen veřejné cesty, web má vlastní `.gitignore`. Od verze
3.0.0 navíc: ochrana proti CSRF (`http.csrf_check => 1`), metody HTTP jen `GET`/`HEAD`/`POST`/`OPTIONS`
(`http.allowed_methods`), cookie session `HttpOnly` + `SameSite=Lax` + `Secure` při HTTPS, bezpečnostní
hlavičky (`http.security_headers`), přísná validace (`pwe.strict_validation => 1`), kontrola UTF-8
vstupu (`pwe.utf8_check => 1`), sonda `/healthz` (`pwe.health_path`), SMTP přihlášení jen přes TLS,
přísný režim session (`pwe.session_strict => 1`: engine přijme jen id session, které sám vydal),
`Content-Security-Policy` jen pro zdroje z vlastního webu a HSTS (`http.csp`, `http.hsts` — skript, styl,
písmo, obrázek nebo rámec z jiné adresy doplň do politiky, jinak ho prohlížeč zablokuje;
[`docs/11`](docs/11-uzivatele-a-prava.md#content-security-policy-a-hsts)), proces image webu pod uid 10001
(`USER 10001:10001` v `Dockerfile`, zapisovatelné jen `ramdisk`, `sessions`, `uploadfile` a `log`).
Od verze 3.1.0: služba `Throttle` v `pwe.core_services` a sekce `throttle` (počítadlo pokusů v tabulce
`throttle` u webu s databází — společné všem kontejnerům —, jinak v souborech jednoho kontejneru),
cena hashe hesla `pwe.password_cost => 12` a nejkratší heslo `pwe.password_min => 10`.
Od verze 3.2.0: politika `http.csp` **bez `'unsafe-inline'`** (skript ani styl napsaný přímo ve stránce
prohlížeč nepoužije — pravidlo 6), limit doby akce `pwe.request_timeout => 60`, hlavička `X-Request-Id`
(`http.request_id_header => 1`), auditní záznamy v logu (`log.audit => 1`), jazyk podle prohlížeče
(`http.detect_language => 1`) a sekce `cache`, `http_client`, `images`, `consent`, `sitemap` a `email` —
služby `Cache`, `Http`, `Images`, `Sitemap` a `Email` se zapínají až přidáním do `pwe.core_services`.
Přehled klíčů s výchozí hodnotou enginu a generátoru: [`docs/03`](docs/03-struktura-webu.md#confwebconf);
`PWE_CONF_<sekce>_<klic>` přepíše jen klíč, který v `conf/web.conf` existuje.

## 1. Zlatá pravidla (nikdy neporušuj)

1. **Jazyk komentářů a POD je čeština.** Veškeré nové komentáře, POD bloky
   (`=head2 B<[Public] nazev()>`) a dokumentaci piš česky — kvůli konzistenci se
   stávajícím kódem.
2. **Konvence názvů je striktní.** Modul `Foo` musí být v `Foo/Foo.pm` s balíčkem
   `Pages::Foo::Foo` (resp. `Services::`, `Entities::`, `Sites::`) a `Foo` je identifikátor Perlu
   (písmena, číslice, podtržítko; začíná písmenem). Adresář, ve kterém soubor `Foo.pm` není, loader
   přeskočí **bez záznamu v logu**; modul se špatným řádkem `package` se nenačte a v logu je
   `[E] … failed construction`. Akce, injektory a validátory nezačínají podtržítkem.
3. **Závislosti se nevyžadují přes `use`/`require`.** Engine je předává konstruktorem
   a injektory `Service_X` / `Site_Y`. Nikdy v Page/Service/Entity nepiš
   `use Libs::...;` na enginové třídy (výjimkou je mrtvý blok `KOMODO`).
4. **Každý modul musí mít blok `sub KOMODO { return; ... }`.** Je to mrtvý kód jen
   pro IDE (rozpozná `my ($CONF,$LOG,...)` globály). Nevynechávej ho, nevolej ho.
5. **Soubory `rb.tmpl` a `rb_<LANG>.tmpl` musí končit prázdným řádkem** (známý bug
   resource bundle parseru) a mají existovat pro každý jazyk z `http.languages` (chybí-li soubor
   jazyka, engine použije texty výchozího jazyka a `make check` vypíše varování).
6. **Výchozí UI je Bootstrap 5.3.8 + jQuery 4.0.0 + Font Awesome 6.4.2** z `PWE/assets`
   (`assets/css/bootstrap-5.3.8/`, `assets/javascript/jquery-4.0.0/`). Piš Bootstrap 5 markup
   (`data-bs-*`, `btn-close`, `form-select`, `row/col`, `navbar-expand-lg`); Bootstrap 3 třídy
   (`btn-default`, `panel`, `form-group`, `glyphicon`, `data-toggle`) nepoužívej. **Skript ani styl
   nepiš přímo do stránky** (`<script>` bez `src`, `onclick`, `onsubmit`, `style="…"`, `<style>`):
   politika `http.csp` webu z generátoru je nedovoluje a prohlížeč je přeskočí. Chování zapínej atributy
   `data-pwe-*` z `pwe.js` (`data-pwe-ajaxform`, `data-pwe-confirm`, `data-pwe-autosubmit`; AJAX odkazy
   přes `templates/href.tmpl` se selektorem `dst="#cil"`), vlastní kód dej do `static/js/` a spouštěj
   ho `$(function(){...})`, ne `$(window).load(...)` (jQuery 4 ho nemá), styl do `static/css/site.css`
   ([`docs/11`](docs/11-uzivatele-a-prava.md#stránka-bez-vloženého-skriptu-a-stylu)).
7. **Pád metody není fatální.** Engine `die` odchytí, zaloguje a pošle e-mail report; **stránku**
   odregistruje a znovu načte (nová instance, kód se nerekompiluje), služba a vzhled zůstávají ve
   stejné instanci. Request končí kódem 500, proces běží dál. Nepiš obranný kód „aby nespadl
   server“ — piš čitelný kód a chyby validuj přes atributy stránky.
8. **Injektovaná služba/vzhled musí být dostupná** — buď vlastní modul webu, nebo
   název uvedený v `pwe.core_services`/`core_sites`; jinak engine stránku odregistruje.
9. **Výstup escapuj, zápis jen přes POST s tokenem.** Template Toolkit nic neescapuje sám: každou
   hodnotu z databáze, requestu nebo konfigurace tiskni přes `| html` (v URL `| uri`, v JavaScriptu
   `| js` nebo `| json`). Akce, která mění data, přijímá jen POST — deklaruj to atributem
   `$self->{'method'}->{<akce>} = ['POST'];` (jiná metoda = 405 s hlavičkou `Allow`) — a změna se
   odesílá formulářem, ne odkazem. Každý formulář s metodou POST vkládá
   `[% INCLUDE templates/csrf.html %]`: s `http.csrf_check => 1` (výchozí u webu z generátoru) engine
   request bez platného tokenu odmítne (403); AJAX z `pwe.js` posílá token sám, akci volanou cizím
   systémem (webhook) vyjmi `$self->{'csrf'}->{<akce>} = 0` a ověř jinak. Přesměrování
   `$WEB->redirect($WEB->url(page => …, func => …))` (jen místní cíl). Nahrané soubory:
   `saveUploadFile` vždy s omezením typu a velikosti (5. argument `{ext, max_size, max_files, rename}`).
10. **Akci ukonči `return;`.** Návratová hodnota 400–599 (i náhodná, z posledního
    příkazu) připojí k odpovědi chybovou stránku. Chybový kód vracej **před** prvním výstupem
    (`$WEB->print*`): po odeslání hlaviček se chybová stránka už nepřipojí a klient dostane useknutou
    odpověď (`[E] Response already started …` v logu). Zápis do databáze potvrď `commit` — nepotvrzenou
    transakci engine na konci requestu zahodí.
11. **Hesla jen jako hash, pokusy s limitem.** Heslo ukládej výhradně jako výsledek
    `$USER->hashPassword($heslo)` a ověřuj `$USER->verifyPassword($heslo, $hash)` (volej ji i pro
    neexistující účet, s `undef` místo hashe — doba odpovědi pak účet neprozradí); vlastní hashování
    (`sha256_hex`, `md5`) ani čisté heslo v konfiguraci nepiš — hash do konfigurace dá `make passwd`.
    Nové heslo validuj pravidlem `is_password`. Akci, kterou jde zkoušet opakovaně (přihlášení, obnova
    hesla, registrace, kontaktní formulář), dej limit: `$self->{'throttle'}->{<akce>} = {limit => 10,
    window => 600};` (nad limit 429 s `Retry-After`), počítání jen neúspěšných pokusů službou `Throttle`
    (`peek`/`hit`/`reset`). S úložištěm `db` volej `hit` a `reset` před zápisem do databáze, nebo až po
    jeho `commit` ([`docs/08`](docs/08-sluzby.md#throttle--limit-počtu-pokusů),
    [`docs/11`](docs/11-uzivatele-a-prava.md#hesla)). **Přihlášení, registraci, potvrzení e-mailu
    a obnovu hesla nepiš znovu** — u webu s databází použij stránku `account` a službu `Accounts`
    z enginu (`make new … --accounts`; přihlášený účet `$USER->getAccount()`, akce jen pro přihlášené
    `['user']`; [`docs/11`](docs/11-uzivatele-a-prava.md#účty)).

## 2. Než začneš generovat stránku

Použij `make module TYPE=page WEB=<web> NAME=<Nazev> ARGS='--site Default --services ...'`
(`PWE/tools/new-module.pl`; stejně `TYPE=service|site|entity`). Kostry vznikají z kanonických šablon
`PWE/tools/templates/{page,service,site,entity}.tmpl`; názvy ve volbách smějí být jen identifikátory.
Službu `UserAccount` z `--services` generátor stránce injektuje do `$USER` (`$USER = $input;` —
`$USER->getAccount()` pak funguje bez úprav), ostatní služby do vlastní proměnné (`$DBTABLE`); ve službě
a vzhledu má `UserAccount` proměnnou `$USERACCOUNT`. **Stránku bez vzhledu** (JSON API, úloha cronu,
adresa pro cizí systém) založ s `--site none`: nemá injektor `Site_*` ani `main.html` a `msg.html`,
akce `default` odpoví prostým textem a `error` vrací 400
([`docs/04`](docs/04-stranky.md#stránka-bez-vzhledu-api-cron-callbacky)).
Když nástroj použít nejde, založ modul ručně podle **úplné kostry v dokumentaci** (shodné se
šablonami, hlídá to test): stránka [`docs/04`](docs/04-stranky.md#kostra), vzhled včetně varianty
bez databáze a odvozeného vzhledu [`docs/07`](docs/07-vzhled-site.md#modul-vzhledu), služba
[`docs/08`](docs/08-sluzby.md#kontrakt), entita [`docs/09`](docs/09-databaze-a-entity.md#definice).
Generátor kódu v prohlížeči engine nemá.

## 3. Minimální kostra stránky (zkopíruj a uprav)

<!-- kompilace: plain Pages/mojeStranka/mojeStranka.pm -->
```perl
package Pages::mojeStranka::mojeStranka;

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

sub new {
    my ($class, $self, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI = $dbi; $LOG = $log; $CONF = $conf; $USER = $user;
    $WEB = $web; $VALIDATE = $validate; $ENTITIES = $entities;

    $self->{'func'}->{'default'} = [];          # ?page=mojeStranka&func=default

    bless $self, $class;
    return $self;
}

sub Site_Default {                              # injektuje vzhled (render API)
    my ($self, $input) = @_;
    $WEB = $input;
}

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
    require Libs::Config; require Libs::Log; require Libs::Validate;
    require Libs::MyDBI; require Libs::Entities; require Libs::User;
    require Sites::Default::Default;
    $CONF = new Libs::Config; $LOG = new Libs::Log; $VALIDATE = new Libs::Validate;
    $DBI = new Libs::MyDBI; $ENTITIES = new Libs::Entities; $USER = new Libs::User;
    $WEB = new Sites::Default::Default;
}

sub default {
    my $self = shift;
    $WEB->setIDP("mojeStranka");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(html_main => "Pages/mojeStranka/main.html");
    return;
}

1;
```

Ke stránce patří soubory ve stejném adresáři: `main.html`, `msg.html`,
`rb.tmpl` a `rb_<LANG>.tmpl` pro každý další jazyk z `conf` `http.languages`. Kostra je zkrácená
(bez POD a chybové metody) — úplná, jak ji vytvoří `make module`, je v
[`docs/04-stranky.md`](docs/04-stranky.md#kostra); nový modul má mít POD podle oddílu 8.

## 4. Co která globální proměnná umí (cheat sheet)

| Proměnná    | Třída              | Typické použití |
|-------------|--------------------|-----------------|
| `$USER`     | Libs::User         | `getParam($k,0,$def)`, `getJsonBody()`, `getSid()`, `getUid()`, `setParameter()`, `getRequestMethod()`, `saveUploadFile()`, `setOpts/getOpts`, `csrfToken()`, `genToken()`, `regenerateSid()`, `destroySession()`, `isSessionless()`, `hashPassword()`, `verifyPassword()`, `passwordNeedsRehash()` |
| `$WEB`      | Sites::*/Libs::Web | `setIDP()`, `printHttpHeader()`, `printHtmlLayout()`, `printAjaxLayout()`, `setMessenger()`, `addMessage()`, `genTmpl()`, `redirect()`, `url()`, `absUrl()`, `routeUrl()`, `setMeta()`, `printJson()`, `sendFile()`, `sendData()`, `notModified()`, `paginate()`, `plural()`, `rb()`, `consent()`, `hasConsent()`, `cspStrict()` |
| `$DBI`      | Libs::MyDBI        | `select($dbid,$sql,$bind)`, `insert`, `update`, `delete`, `commit`, `getDAO()`, `sessionLock()`, `inTransaction($dbid)` |
| `$ENTITIES` | Libs::Entities     | `createEntityObject('Name',$opts)`, `getEntityObject()` |
| `$VALIDATE` | Libs::Validate     | `validate(['is_email','err',$v])`, `is_*()` (`is_password` pro nové heslo), `secure_compare($a,$b)`, `is_local_url()`, `escape_html()` |
| `$CONF`     | Libs::Config       | `getValue('sekce','klic',$def)`, `getHome()`, `getCore()`, `resolveFile()`, `isDevelopment()` |
| `$LOG`      | Libs::Log          | `error()`, `info()`, `debug()`, `delay()`, `audit($udalost,%pole)`, `mask($nazev,$hodnota)`, `getRequestId()` |

Služby (`$TABLE`, `$EMAIL`, `$THROTTLE`, …) získáš deklarací `sub Service_DBTable { $TABLE = $_[1] }`.
Služby enginu ([`docs/08`](docs/08-sluzby.md#vestavěné-služby-enginu)): `Session`, `DBTable`, `Throttle`,
`Email` (`sendTemplate(to => …, template => …, subject => …)` — e-mail ze šablony do fronty; fronta
v databázi, u webu bez databáze v souborech), `Cache` (`fetch($klic, $ttl, sub {…})`), `Http` (`get`,
`post`, `postJson` — **cizí API volej jen přes ni**, ne přímo `HTTP::Tiny`: hlídá cílové adresy, časy
a velikost odpovědi), `Images` (`thumbnail`), `Sitemap` (+ stránka `sitemap`), `Accounts` (+ stránka
`account` a entita `Account`: `login`, `logout`, `current`, `register`, `requestReset`, `resetPassword`,
`changePassword`, `create`). Další atributy stránky
([`docs/04`](docs/04-stranky.md#atributy-stránky)): `json` (tělo requestu a chyby ve formátu JSON), `cors`,
`cli` (akce jen z příkazové řádky: `pwe.fcgi --cli page=… func=…` — úlohy cronu), `timeout`, `throttle`.
Šablony enginu pro web: `templates/form_field.html` (pole formuláře s chybou), `templates/pagination.html`,
`templates/cookie_consent.html`, `templates/href.tmpl`, `templates/csrf.html`, `templates/meta.html`.

## 5. Validace vstupu — deklarativně, ne ručně

V `new()` nastav atributy a engine je spustí PŘED tvou funkcí; při chybě zavolá
metodu z `$self->{'error'}->{func}`. **Validuj každou hodnotu, kterou akce čte** (i skrytá pole, id
v URL a hodnoty výběrů), a každé akci s validací dej atribut `error` — bez něj engine
s `pwe.strict_validation => 1` (výchozí u webu z generátoru) vrátí při chybě 400 a akci nezavolá
(bez klíče ji zavolá s polem chyb):

```perl
$self->{'func'}->{'form'}  = [];
$self->{'error'}->{'form'} = "error";
$self->{'method'}->{'form'} = ['POST'];          # akce meni data: jen POST (jinak 405)
$self->{'defined'} = { form => { parameters => ['email','fullname'] } };
$self->{'rules'}->{'form'}->{'email'} = [ ['is_email','error_email','parameter'] ];
```

Detaily: [`docs/05-validace.md`](docs/05-validace.md). V regulárních výrazech pravidel piš kotvy
`\A` a `\z` (ne `^` a `$` — `$` přijme koncový nový řádek). Při POST posílej `page` a `func` ve
skrytých polích formuláře: CGI.pm na POST čte parametry jen z těla (engine si `page` a `func` od
verze 2.2.0 doplní i z query stringu, ostatní parametry ne). Do formuláře patří i
`[% INCLUDE templates/csrf.html %]` (pravidlo 9). Tajné hodnoty (klíč cronu, token) porovnávej
`$VALIDATE->secure_compare($a, $b)`, ne `eq`.

## 6. Kontroly při změnách

- PWE běží v Dockeru — viz [`docs/17-nasazeni.md`](docs/17-nasazeni.md).
  Libovolný web: `make run WEB=<web> PROFILE=<profil>` (compose dostane `PWE_WEBAPP` a tag image
  = verze z `PWE/VERSION`, engine běží z `/PWE/PWE`); přímo:
  `PWE_WEBAPP=<web> COMPOSE_PROFILES=mariadb docker compose up` (bez `PWE_IMAGE_TAG` bere image s tagem
  `latest`; bez `PWE_WEBAPP` compose skončí chybou `zadej web`).
  Služba `fcgi` běží v závislostním image profilu `pwe-<profil>`, profil `static` v `pwe-base`
  (proměnná `PWE_FCGI_IMAGE`; `make run` ji nastavuje sám, přímé
  `COMPOSE_PROFILES=static docker compose up` potřebuje `PWE_FCGI_IMAGE=pwe-base`).
- **Testy a kompilace spouštěj v kontejneru**, hostitelský Perl nemá závislosti:
  `make test` (sada `PWE/t/`), `make compile` (`perl -c` všech modulů i skriptů). Oba používají
  image `ghcr.io/kukam/pwe-debugger:<verze>` a mountují repozitář do `/PWE`. `make test` drží zámek
  pracovní kopie `PWE/t/.run-tests.lock`: souběžný běh nad stejnou kopií (i jediný test) čeká, až
  první skončí (nejvýš `PWE_TEST_LOCK_WAIT` s, výchozí 600; `0` = nečekat), pak končí kódem 2 —
  hlášku `[run-tests] … cekam, az skonci` neber jako chybu testů; opuštěný zámek běh převezme sám.
  Weby s databází sestavené z dokumentace běží jen v `make test-db [DB=mariadb|mysql|postgres]`
  (dočasný kontejner databáze a síť, po běhu se smažou); v `make test` se jejich requesty přeskakují.
  Detaily a pravidla pro psaní testů: [`docs/18-testy.md`](docs/18-testy.md).
- **Image** (registr `ghcr.io/kukam`, celkem 5; přehled v
  [`docs/17-nasazeni.md`](docs/17-nasazeni.md#image)):
  - **Závislostní image** (5, stage v `PWE/docker/Dockerfile`) — **bez kódu enginu a bez webu**:
    `pwe-base` = jen běhové knihovny enginu, bez DB ovladačů (základ image webu bez databáze, běží
    v něm služba `fcgi` profilu `static`);
    `pwe-mariadb|mysql|postgres` = `pwe-base` + DB ovladač profilu (základ image webu s databází, běží
    v nich služba `fcgi`; engine i web dostávají mountem repozitáře);
    `pwe-debugger` = `pwe-base` + všechny ovladače + ladicí nástroje (služba
    `debugger` a **výchozí image nástrojů** `make test/compile/check/cgi/module/smtp-test`;
    `make new` běží na hostiteli).
  - **Image webu repozitář nemá ani nepublikuje** — vzniká až z `Dockerfile` konkrétního webu
    (`webapps/<web>/Dockerfile`). Image `pwe` (samotný engine), `pwe-static` a `pwe-example-*` neexistují;
    nástroje takový cíl odmítnou (`… byl zrusen …`).
  - **Každý image má právě dva tagy: `<verze>`** (obsah `PWE/VERSION`, tvar `X.Y.Z`) **a `latest`.**
    Tagy podle větve gitu neexistují (žádné `master`, `pwe.ai`, `pr-N`). Oba tagy se přepisují každým
    sestavením a publikací; přesný obsah určuje jen digest
    ([`docs/17-nasazeni.md`](docs/17-nasazeni.md#registr-a-tagy)).
  - Výběr image: `PWE_IMAGE_REGISTRY` (výchozí `ghcr.io/kukam`), `PWE_IMAGE_TAG` (výchozí verze
    z `PWE/VERSION` — na gitu ani větvi nezávisí; musí to být platný tag, hodnotu s `/` nástroje
    odmítnou; typicky `latest`), `PWE_TEST_IMAGE` (úplné přepsání image nástrojů). Nástroje použitý
    image vypisují (`[run-tests] image …`, `[run-webapp] … registr=… tag=…`) a když v místním Dockeru
    není, vypíšou radu včetně tagů téhož image, které místně jsou.
  - `pull access denied` / `manifest unknown`, u `ghcr.io` také `denied` nebo `403 Forbidden` = image
    této verze nejsou v registru (typicky po zvýšení `PWE/VERSION`, nebo jsou balíčky soukromé
    a Docker není přihlášen) → `make images` (sestaví všech 5 lokálně s tagy `<verze>` a `latest`;
    `make images ARGS='base debugger'` jen vybrané — cíle `base mariadb mysql postgres debugger`),
    nebo — jsou-li image publikované —
    `PWE_IMAGE_TAG=latest make …`. `PWE_IMAGE_TAG` se při `make images` nepoužívá.
  - Knihovna, kterou potřebuje jen web, patří do `Dockerfile` webu, ne do `pwe-base`. V `pwe-base`
    **nejsou** `LWP::UserAgent` (`libwww-perl`), `LWP::Protocol::https`, `Data::UUID`, `Data::GUID`,
    `Crypt::OpenSSL::X509` ani `curl` (ten je jen v `pwe-debugger`); HTTPS klient kódu webu je služba
    `Http` enginu (nad `HTTP::Tiny` + `IO::Socket::SSL`). Image běží v UTC (`tzdata` v image je); proměnná `TZ` platí jen
    při startu enginu — FastCGI v každém requestu nahradí prostředí, pásmo pro requesty proto předává
    webserver (`fastcgi_param TZ`) nebo `/etc/localtime` kontejneru. Sestavení image řídí `PWE/docker/Dockerfile` (závislostní image: stage = image, vše z balíčků Ubuntu — `cpanm` se
    při sestavení nepoužívá; z kontextu sestavení bere jen `PWE/docker/entrypoint.sh`),
    `docker-bake.hcl` (proměnná `VERSION` povinná, každý z 5 cílů s tagy `<verze>` a `latest`) a pipeline
    `.github/workflows/images.yml` (testy v `pwe-base` a kouřové kontroly, pak publikace obou
    platforem). **Publikuje jen push a ruční spuštění nad výchozí větví repozitáře a nad větvemi
    z proměnné repozitáře `PUBLISH_BRANCHES`**; ostatní větve a pull requesty image jen sestaví
    a otestují. Vstupy image jsou `PWE/**` kromě `PWE/t/**` a `PWE/tools/**` (testy a nástroje v image
    nejsou; vstupem zůstávají kouřové kontroly a to, co spouštějí: `PWE/tools/smoke-images.sh`,
    `PWE/tools/lib/images.sh`, generátor `PWE/tools/new-webapp.pl` a `PWE/tools/lib/PWE/ToolEnv.pm` —
    brána před publikací), `docker-bake.hcl` a `.dockerignore`; lehký `.github/workflows/tests.yml` pouští
    jen testy pro změny `PWE/t/**`, `PWE/tools/**`, `docs/**`, compose, `kubernetes/` a `Makefile` — změna
    skriptu, testu nebo dokumentace tedy image nesestaví ani nepublikuje. Kouřové kontroly místních image:
    `make images-check` (`PWE/tools/smoke-images.sh`; šablonu `Dockerfile` webu ověří tak, že generátorem
    založí web bez databáze a s databází, sestaví jejich image a po sobě je smaže). `make images ARGS=--push`
    odmítne necommitnuté změny (`--allow-dirty`).
  - Image webu (`webapps/<web>/Dockerfile`, šablona generátoru) = závislostní image + engine + web:
    **jediný `FROM`** `pwe-<profil>:<tag>`, u webu bez databáze `pwe-base:<tag>` (výchozí
    `PWE_IMAGE_TAG=latest`; žádný image `pwe`, `COPY --from` ani `PWE_ENGINE_TAG`), engine zkopírovaný
    z kontextu sestavení (`COPY --link` položek `PWE/` kromě `PWE/t`, `PWE/docker` a `PWE/tools` do `/PWE/PWE`), web
    do `/PWE/webapps/<web>`, zapečené `PWE_CONF_pwe_home`, `PWE_PROFILE` a `PWE_CONF_pwe_development=0`
    (image webu je vždy v provozním režimu), vlastní `LABEL`,
    pracovní adresáře a `conf/database.conf` založené při sestavení (jediný `RUN`), proces pod uid 10001
    (`USER 10001:10001`; `RUN` mu předá jen `ramdisk`, `sessions`, `uploadfile` a `log`, kód enginu a webu
    přepsat nemůže — závislostní image běží dál jako root; svazky, `tmpfs` a Kubernetes:
    [`docs/17`](docs/17-nasazeni.md#uživatel-procesu-v-image)). **Sestavuje se vždy
    z kořene repozitáře**; verzi enginu v image určuje pracovní kopie, `PWE_IMAGE_TAG` vybírá jen
    závislostní image. `make check` na `Dockerfile` ze starší šablony upozorní (`WARN Dockerfile je ze
    stare sablony …`); nový dá `PWE/tools/new-webapp.pl <web> [--db <profil>] --dir <dočasný adresář>`
    (převzít z výsledku `Dockerfile`). Web **nemá vlastní
    `entrypoint.sh`** — image webu dědí `ENTRYPOINT` ze závislostního image (jediný zdroj
    `PWE/docker/entrypoint.sh`); nepřidávej ho do webu ani do `Dockerfile`. Nad lokálně sestavenými
    image (`make images`) stav prostým `docker build [--build-arg PWE_IMAGE_TAG="$(cat PWE/VERSION)"] …`
    — místní image vidí; `docker buildx build`
    staví vybraným builderem a s typem `docker-container` je nevidí (pak
    `--builder <builder s ovladačem docker> --load`). Soukromé klíče pod `conf/` webu (`*.pem`, `*.key`,
    `*.p12`, `*.pfx`) se do image nezapékají (`.dockerignore`) — kontejner je dostává mountem, viz
    [`docs/17-nasazeni.md`](docs/17-nasazeni.md#image-vlastního-webu).
- Všechny image mají zapečené `PWE_CONF_pwe_core=/PWE/PWE` (z `pwe-base`); `PWE_CONF_pwe_home`
  a `PWE_PROFILE` má zapečené až image webu; závislostní image je nemají.
  `FCGI_SOCKET_PATH=:7779` v image není — mají ho až
  kontejnery compose stacku (z `docker-compose/docker-compose_common.env`). Skripty v `PWE/tools/` tyto proměnné
  nastavují nebo odstraňují samy; při ručním běhu nastav `PWE_CONF_pwe_home` na adresář webu
  a v kontejneru stacku navíc **odstraň** `FCGI_SOCKET_PATH` (`. vars` nebo
  `unset FCGI_SOCKET_PATH`), jinak engine místo jednoho CGI requestu začne poslouchat na socketu.
- Běh procesu (od 2.2.1, [`docs/17-nasazeni.md`](docs/17-nasazeni.md#běh-procesu-enginu)):
  `FCGI_SOCKET_PATH` je `:7779`, `127.0.0.1:7779` nebo cesta k unix socketu (práva
  `FCGI_SOCKET_PERM` osmičkově, výchozí 0770); `SIGTERM` ukončí engine pořádaně s kódem 0
  (rozpracovaný request doběhne); migraci schématu při startu chrání zámek vázaný na databázové
  spojení (klíče `dbversion_session_lock`, `dbversion_legacy_lock_wait` v `conf/<profil>.conf`).
- Engine lze spustit jako jednorázové CGI bez FastCGI socketu (ladění, smoke test):
  `make cgi WEB=<web> Q='page=X&func=default'` (k síti a databázi compose stacku se připojí jen
  tehdy, když stack běží pro **týž** web; běží-li stack jiného webu, web s databází skončí kódem 2 —
  spusť `make run WEB=<web>`), ručně v kontejneru z adresáře webu
  `PWE_CONF_pwe_home=$PWD/ PWE_CONF_pwe_core=/PWE/PWE/ SCRIPT_FILENAME=/pwe.fcgi REQUEST_METHOD=GET QUERY_STRING='page=X' perl /PWE/PWE/pwe.fcgi`.
  `make cgi` vypíše celou odpověď s hlavičkami a končí kódem 0 i pro odpověď 4xx a 5xx; s `ARGS=--cli`
  spustí `pwe.fcgi --cli` (akce s atributem `cli`): na výstup jde jen tělo a návratový kód je 0, 4 (4xx)
  nebo 5 (5xx), parametry se oddělují `&` a berou doslova, nejde s `--post`, `--cookie` ani `--script`.
  Proměnné `PWE_CONF_*` z `conf/local.env` webu (SMTP pro Mailpit, `PWE_CONF_http_base_url`, vývojový
  režim) platí v `make cgi` stejně jako ve vývojovém stacku; `--loglevel` je bez volby 1, neurčí-li ho
  `conf/local.env`. Běh s `--cli` neukládá session (`$USER->isSessionless()`).
- Po vygenerování stránky ověř `make check WEB=<web>` a dostupnost na
  `http://127.0.0.1:7778/?page=<jmeno>&func=default` (změna `.pm` vyžaduje `make restart`).
  Vývojový stack zveřejňuje porty (web, databáze, Mailpit) jen na `127.0.0.1`; jinou adresu určuje
  `PWE_BIND_ADDR`. Nastavení webu (`pwe.assets_dir`, `pwe.save_opt_to`, …) stack nepřepisuje — platí
  `conf/web.conf`; `make check` varuje na zapnutý `pwe.development`, ukázkovou stránku `formExamples`,
  `Dockerfile` bez `PWE_CONF_pwe_development=0`, `Dockerfile` bez instrukce `USER` (image webu by běžel
  jako root), vypnutý nebo chybějící `http.csrf_check`, vypnutý
  `http.cookie_httponly`, na formulář s `method="post"` bez tokenu proti CSRF (`soubor:řádek`), na pole
  hesla, jehož název log nemaskuje (`WARN pole hesla s nazvem, ktery log nemaskuje …` — pole pojmenuj
  s `password` nebo `heslo`, nebo název doplň do `log.mask_params`), a u webu se službou `Sitemap` na
  `http.base_url` bez schématu (adresy v `sitemap.xml`, kanonické adresy a `$WEB->absUrl` by braly
  schéma a host z hlavičky `Host` — v provozu piš `https://www.example.cz`, ve vývoji
  `PWE_CONF_http_base_url=http://127.0.0.1:7778` v `conf/local.env`).
  `make cgi` s POST na web s `http.csrf_check` potřebuje cookie a `csrf_token` z předchozího GET
  ([`docs/16`](docs/16-nastroje.md#pwetoolspwe-cgish--jeden-request-bez-serveru)).
  `make run` odmítne neznámý profil (`Neznamy profil nebo prikaz`) a varuje (`[run-webapp] POZOR`,
  `[entrypoint] VAROVANI`), když profil neodpovídá `conf/` webu — web bez databáze spouštěj
  s `PROFILE=static`.
- **Kubernetes** ([`kubernetes/README.md`](kubernetes/README.md)): `make k8s-image | k8s-template |
  k8s-deploy | k8s-status | k8s-test | k8s-logs | k8s-delete K8S=<název>` (nasazuje se vždy image
  vlastního webu: `make k8s-image` staví `Dockerfile` webu nad `pwe-<profil>`, bez databáze nad
  `pwe-base`, a nahraje ho do `K8S_REGISTRY`; hodnoty `kubernetes/values-<název>.yml` vznikají kopií vzoru
  `kubernetes/values-template-<profil>.yml` — názvy `template-*` jsou vzory, jde s nimi jen
  `make k8s-template`; release `pwe-<název>`, skript `PWE/tools/k8s.sh`, chart
  `nxs-universal-chart` 3.2.2). **Nikdy bez `KUBE_CONTEXT`**
  — skript aktuální kontext `kubectl` nepoužije a bez něj nic nenasadí; **nikdy `kubectl` bez
  `--context <kontext>`** (ani `helm` bez `--kube-context`), ani pro čtení — na stroji mohou být
  kontexty cizích clusterů. `make k8s-template` se ke clusteru nepřipojuje; `k8s-deploy`
  a `k8s-delete` spouštěj jen na výslovný pokyn uživatele. `kubernetes/local.env` a
  `kubernetes/secrets-*.yml` (hesla, mimo git) nečti a necommituj.
- Každá oprava chyby v enginu má mít regresní test v `PWE/t/`; před dokončením práce
  musí projít `make test` i `make compile`. Změna kontraktu stránky/Site = zvýšit `PWE/VERSION`.

## 7. Kam sahat a kam ne

| Smíš upravovat | Needitovat bez vyžádání |
|----------------|--------------------------|
| `webapps/<nazev>/` **nového** webu, na kterém pracuješ (Pages, Services, Entities, Sites, conf, static, README) | `PWE/Libs/`, `PWE/pwe.fcgi`, `PWE/templates/` (jádro enginu; šablony `HttpHeader*.tmpl` engine od 3.0.0 nemá — HTTP hlavičky sestavuje `Libs::Web`) |
| `PWE/Pages/`, `PWE/Sites/`, `PWE/Services/`, `PWE/Entities/` (sdílené moduly) — jen opravy chyb s testem | weby sestavené z dokumentace (`webapps/ukazky.web`, `ukazky-db.web`, `ukoly.web`) — jejich zdroj je `docs/`, upravuje se kapitola, ne sestavený web |
| `PWE/t/`, `PWE/tools/`, `docs/`, `AGENTS.md`, `Makefile`, `docker-compose.yml`, `docker-compose/` | `webapps-example/*` (historické weby, jen ukázky použití; nejsou v gitu) |
| `PWE/docker/`, `docker-bake.hcl`, `.github/` (sestavení a publikace image) — jen změny, které platí pro všechny weby | `kubernetes/local.env`, `kubernetes/secrets-*.yml` (místní nastavení a hesla, mimo git — ani nečíst) |
| `kubernetes/` (vzory `values-template-*.yml`, `*.example.yml`, `README.md`), `PWE/tools/k8s.sh` — jen nasazení, které platí obecně; nasazovat jen na pokyn | |

- Weby ve `webapps-example/` jsou **reálné aplikace dříve provozované nad enginem**
  (`apitea`, `cler`, `knihy`, `lz`, `presence`). Čti je, když potřebuješ vidět skutečné
  použití API (mapování požadavků na konstrukce PWE je v [`docs/21`](docs/21-novy-web-podle-zadani.md)),
  ale neupravuj je a nespouštěj — nemají svou databázi a používají starý režim se symlinky.
- **Image se neupravují kvůli jednomu webu.** Knihovnu, kterou potřebuje jen web, přidej do
  `webapps/<nazev>/Dockerfile`; do stage `base` v `PWE/docker/Dockerfile` patří jen to, bez čeho
  neběží engine (pipeline v `pwe-base` pouští testy enginu). Po změně `PWE/docker/` nebo
  `docker-bake.hcl` ověř `make images`, `make images-check` a `make test`. Vstupní skript image je
  jen `PWE/docker/entrypoint.sh` (dědí ho všechny image včetně image webu, web vlastní kopii nemá)
  a šablona `Dockerfile` webu je jen v `PWE/tools/new-webapp.pl` (funkce `gen_dockerfile`); web nesmí
  mít `entrypoint.sh` — hlídá to `PWE/t/14-tools.t`. Šablona vyjmenovává položky adresáře `PWE/` (kromě
  `t`, `docker` a `tools`): nová položka přímo v `PWE/` znamená doplnit `COPY` do šablony (i to hlídá
  `PWE/t/14-tools.t`). Změna balíčků stage `base` znamená upravit i přesný seznam v `PWE/t/14-tools.t`
  a kontroly v `PWE/tools/smoke-images.sh`.
- **Generátor a dokumentace musí zůstat ve shodě.** Bezpečné výchozí hodnoty nového webu hlídá
  `PWE/t/29-tools-security.t`, který zároveň srovnává kostry v dokumentaci označené `<!-- kostra: … -->`
  s výstupem `make module`. Výstup volby `--accounts` (kroky migrace, napojení `UserAccount`) musí zůstat
  shodný s textem v `docs/11`, oddíl „Účty“ — hlídají to `PWE/t/51-accounts.t`
  a `PWE/t/53-accounts-generator.t`.
- **Příklady v dokumentaci jsou testem** ([`docs/ukazky/README.md`](docs/ukazky/README.md)). Blok kódu, nad
  kterým je řádek `<!-- pwe-web: <web> | prikaz -->`, `| soubor <cesta> -->`, `| uprava <cesta> -->` nebo
  `| overeni -->`, čte `PWE/tools/docs-web.pl` (modul `PWE::DocsWeb`): z příkazů, souborů a úprav web
  sestaví, řádky tabulek ověření pošle enginu a porovná stav a obsah odpovědi. Když měníš engine nebo
  generátor, oprav i kapitoly, kterých se změna týká (úprava `uprava` musí sedět na výstup generátoru
  právě jednou); když měníš kapitolu, drž kód podle pravidel tohoto souboru — `PWE/t/54-docs-web.t` ho
  kontroluje (POD, `KOMODO`, escapování výstupu, formuláře s tokenem, texty pro každý jazyk, `make check`
  bez varování). Novou funkci enginu doplň do příslušné kapitoly `docs/NN-*.md` a příklad s ověřením do
  `docs/ukazky/`. Značka uvnitř bloku kódu se nečte (jen ukázka zápisu). Ověř `make test ARGS='t/54-docs-web.t'`
  a `make test-db`.
- **Necommituj** a nepushuj, pokud o to uživatel výslovně nepožádá.

## 8. Dokumentace v kódu (POD)

- Každá metoda má POD blok těsně nad `sub`: `=head2 B<[Public] nazev($arg,...)>` nebo
  `[Private]`, odsazený popis (4 mezery), `=cut`. Každý modul začíná `=head1 NAME`.
- Text POD a komentářů je **česky bez diakritiky** (ASCII), stejně jako stávající kód;
  diakritika patří do `docs/*.md`, `README.md` a do textů v `rb*.tmpl`.
- `[Public]` = součást API pro stránky/služby, `[Private]` = interní (loadery, pomocné).
- Kontrola: `podchecker <soubor>` v kontejneru (varování „=head2 without preceding
  higher level“ je v pořádku jen u vendorovaných modulů).

Plný rozcestník dokumentace: [`docs/README.md`](docs/README.md).
