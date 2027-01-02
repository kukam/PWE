# AGENTS.md — pokyny pro AI asistenty pracující s PWE

Tento soubor čtou AI nástroje (Claude Code, Cursor, Copilot, …) automaticky. Slouží
jako rychlá a závazná příručka pro generování a úpravu kódu nad **PWE (Perl Web
Engine)**. Plná dokumentace je ve složce [`docs/`](docs/README.md).

> **Kde pracuješ:**
>
> - **V repozitáři webu** (engine je v něm git submodul v adresáři `PWE/`): piš jen soubory webu, tedy vše mimo
>   `PWE/`. Submodul neměň. Cesty v tomto souboru jako `conf/web.conf` nebo `Pages/<X>/<X>.pm` jsou relativní
>   ke kořeni webu, `docs/…` je `PWE/docs/…`.
> - **V repozitáři enginu**: platí navíc oddíly 6 a 7. Repozitář obsahuje jen engine a dokumentaci — žádný web,
>   vývojový stack, Makefile ani skripty pro práci s webem; ty vznikají ve webu podle dokumentace.
>
> V kontejnerech je engine v `/PWE` (`PWE_CONF_pwe_core`) a web ve `/web` (`PWE_CONF_pwe_home`). Moduly,
> šablony a statika se hledají nejdřív ve webu, pak v enginu. Co si web z enginu bere, vyjmenovává
> `conf/web.conf` (`pwe.core_pages`, `core_sites`, `core_services`, `core_entities`), verzi enginu hlídá
> `pwe.require_core`. Slovo `core` znamená „kořen enginu“, adresář toho jména neexistuje.
>
> Detailně: [`docs/01-uvod.md`](docs/01-uvod.md) a [`docs/03-struktura-webu.md`](docs/03-struktura-webu.md).

---

## 0. Typický úkol: „založ mi web …“

Postup s kontrolními seznamy je v [`docs/21-novy-web-podle-zadani.md`](docs/21-novy-web-podle-zadani.md),
drž se ho. Ve zkratce:

1. **Rozbor zadání:** databáze ano/ne, účty uživatelů, seznam stránek, jazyky, e-maily. Co v zadání chybí,
   zvol podle výchozích hodnot (web s MariaDB, čeština) a uživateli to napiš.
2. **Kostra webu** z [`docs/23-kostra-webu.md`](docs/23-kostra-webu.md): soubory varianty bez databáze,
   s databází nebo s účty opiš **přesně** do kořene repozitáře webu; měň jen texty z tabulky „Co nahradit“.
   Bloky `diff` jsou změny předchozí varianty.
3. **Prostředí webu** z [`docs/24-prostredi-webu.md`](docs/24-prostredi-webu.md): `.gitignore`, `Makefile`,
   `docker-compose.yml`, `docker/nginx.conf.template`, `Dockerfile`, `.dockerignore`, `VERSION`,
   `.github/workflows/image.yml`, `kubernetes/`, `AGENTS.md`, `CLAUDE.md`, `README.md`.
4. **Ověř kostru:** `make check`, `make run`, `make cgi Q='page=default&func=default'`.
5. **Obsah:** vzhled = `Sites/Default/layout_*.html` + `static/css/site.css`; texty = `rb*.tmpl`; logika =
   `Pages/`, `Services/`, `Entities/`; tabulky = `conf/<profil>.dbversion`.
6. **Ověř stránky**, zkontroluj log na `[E]` a doplň `README.md` webu.

Kostra má **bezpečné výchozí hodnoty** — nevracej je zpět, zapínej jen to, co zadání potřebuje: vývojový režim
(`pwe.development => 0`; pro vývoj jen `PWE_CONF_pwe_development=1` v `conf/local.env`) a nahrávání souborů
(`pwe.cgi_disableupload => 1`) jsou vypnuté; zapnutá je ochrana proti CSRF (`http.csrf_check`), přísná validace
(`pwe.strict_validation`), kontrola UTF-8, přísný režim session, politika `http.csp` bez vloženého skriptu a stylu
a limit pokusů (služba `Throttle`). `PWE_CONF_<sekce>_<klic>` přepíše jen klíč, který v `conf/web.conf`
existuje. Přehled klíčů: [`docs/03`](docs/03-struktura-webu.md#confwebconf).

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
   jazyka, engine použije texty výchozího jazyka).
6. **Výchozí UI je Bootstrap 5.3.8 + jQuery 4.0.0 + Font Awesome 6.4.2** z `assets`
   (`assets/css/bootstrap-5.3.8/`, `assets/javascript/jquery-4.0.0/`). Piš Bootstrap 5 markup
   (`data-bs-*`, `btn-close`, `form-select`, `row/col`, `navbar-expand-lg`); Bootstrap 3 třídy
   (`btn-default`, `panel`, `form-group`, `glyphicon`, `data-toggle`) nepoužívej. **Skript ani styl
   nepiš přímo do stránky** (`<script>` bez `src`, `onclick`, `onsubmit`, `style="…"`, `<style>`):
   politika `http.csp` webu z kostry je nedovoluje a prohlížeč je přeskočí. Chování zapínej atributy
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
   `[% INCLUDE templates/csrf.html %]`: s `http.csrf_check => 1` (výchozí u webu z kostry) engine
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
    (`sha256_hex`, `md5`) ani čisté heslo v konfiguraci nepiš — hash do konfigurace dá `make hash`.
    Nové heslo validuj pravidlem `is_password`. Akci, kterou jde zkoušet opakovaně (přihlášení, obnova
    hesla, registrace, kontaktní formulář), dej limit: `$self->{'throttle'}->{<akce>} = {limit => 10,
    window => 600};` (nad limit 429 s `Retry-After`), počítání jen neúspěšných pokusů službou `Throttle`
    (`peek`/`hit`/`reset`). S úložištěm `db` volej `hit` a `reset` před zápisem do databáze, nebo až po
    jeho `commit` ([`docs/08`](docs/08-sluzby.md#throttle--limit-počtu-pokusů),
    [`docs/11`](docs/11-uzivatele-a-prava.md#hesla)). **Přihlášení, registraci, potvrzení e-mailu
    a obnovu hesla nepiš znovu** — u webu s databází použij stránku `account` a službu `Accounts`
    z enginu ([`docs/23`](docs/23-kostra-webu.md#3-web-s-účty-uživatelů); přihlášení přes Google, Seznam, Facebook,
    Microsoft, mojeID a LinkedIn dá stránka a služba `identity` / `Identity`,
    [`docs/11`](docs/11-uzivatele-a-prava.md#přihlášení-přes-jinou-službu); přihlášený účet `$USER->getAccount()`, akce jen pro přihlášené
    `['user']`; [`docs/11`](docs/11-uzivatele-a-prava.md#účty)).

## 2. Nový modul

Modul zakládej podle **úplné kostry v dokumentaci** (kostry kompiluje test enginu): stránka
[`docs/04`](docs/04-stranky.md#kostra), vzhled včetně varianty bez databáze a odvozeného vzhledu
[`docs/07`](docs/07-vzhled-site.md#modul-vzhledu), služba [`docs/08`](docs/08-sluzby.md#kontrakt), entita
[`docs/09`](docs/09-databaze-a-entity.md#definice). Službu `UserAccount` stránka injektuje do `$USER`
(`$USER = $input;` — `$USER->getAccount()` pak funguje bez úprav), ostatní služby do vlastní proměnné
(`$DBTABLE`); ve službě a vzhledu má `UserAccount` proměnnou `$USERACCOUNT`. **Stránka bez vzhledu** (JSON API,
úloha cronu, adresa pro cizí systém) nemá injektor `Site_*` ani `main.html` a `msg.html`
([`docs/04`](docs/04-stranky.md#stránka-bez-vzhledu-api-cron-callbacky)). Hotové stránky každého druhu
s ověřenými odpověďmi jsou v [`docs/ukazky/`](docs/ukazky/README.md). Generátor kódu engine nemá.

## 3. Minimální kostra stránky (zkopíruj a uprav)

<!-- kompilace: mujweb Pages/mojeStranka/mojeStranka.pm -->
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
(bez POD a chybové metody) — úplná je v [`docs/04-stranky.md`](docs/04-stranky.md#kostra); nový modul má mít POD podle oddílu 8.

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
`changePassword`, `create`), `Identity` (+ stránka `identity` a entita `Identity`: přihlášení přes jinou službu).
Další atributy stránky
([`docs/04`](docs/04-stranky.md#atributy-stránky)): `json` (tělo requestu a chyby ve formátu JSON), `cors`,
`cli` (akce jen z příkazové řádky: `pwe.fcgi --cli page=… func=…` — úlohy cronu), `timeout`, `throttle`.
Šablony enginu pro web: `templates/form_field.html` (pole formuláře s chybou), `templates/pagination.html`,
`templates/cookie_consent.html`, `templates/href.tmpl`, `templates/csrf.html`, `templates/meta.html`.

## 5. Validace vstupu — deklarativně, ne ručně

V `new()` nastav atributy a engine je spustí PŘED tvou funkcí; při chybě zavolá
metodu z `$self->{'error'}->{func}`. **Validuj každou hodnotu, kterou akce čte** (i skrytá pole, id
v URL a hodnoty výběrů), a každé akci s validací dej atribut `error` — bez něj engine
s `pwe.strict_validation => 1` (výchozí u webu z kostry) vrátí při chybě 400 a akci nezavolá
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

**Ve webu** (příkazy z jeho `Makefile`, přehled vypíše `make help`; Perl běží vždy v kontejneru, hostitelský
závislosti nemá):

- `make check` — kompilace všech modulů a request na úvodní stránku.
- `make cgi Q='page=X&func=default'` — jeden request: hlavičky, HTML a log na STDERR; `make cli Q='…'` — akce
  s atributem `cli` (úloha cronu), jen tělo a návratový kód 0, 4 (4xx) nebo 5 (5xx).
- `make run` spustí web na <http://127.0.0.1:7778/>, `make restart` je potřeba po změně `.pm`, šablony
  a `rb*.tmpl` se načítají za běhu. Log: `docker compose logs --no-log-prefix fcgi | grep '\[E\]'`.
- Request POST potřebuje cookie a `csrf_token` z předchozího GET
  ([`docs/18`](docs/18-testy.md#test-vlastního-webu)).
- Ruční běh enginu v kontejneru stacku vyžaduje `env -u FCGI_SOCKET_PATH`, jinak engine místo jednoho requestu
  začne poslouchat na socketu.
- Knihovna, kterou potřebuje web, patří do jeho `Dockerfile` ([`docs/17`](docs/17-nasazeni.md#přidání-knihovny)).
- `conf/local.env`, `kubernetes/local.env` a `kubernetes/secrets*.yml` obsahují hesla: nečti je a nedávej do gitu.
- **Kubernetes:** nikdy `kubectl` bez `--context` ani `helm` bez `--kube-context`, ani pro čtení. Nasazuj jen
  na výslovný pokyn uživatele; `make k8s-template` se ke clusteru nepřipojuje.

**V enginu:**

- `t/run.sh` spustí celou sadu v kontejneru (`t/run.sh t/06-pages.t` jen vybrané testy), kompilaci hlídá
  `t/00-compile.t`. Nad jednou pracovní kopií běží vždy jen jeden běh. Weby s databází ověří
  `PWE_TEST_DB=mariadb t/run.sh t/54-docs-web.t` ([`docs/18`](docs/18-testy.md)).
- Každá oprava chyby v enginu má regresní test v `t/`. Změna kontraktu stránky/Site = zvýšit `VERSION`; každá
  změna má záznam v `CHANGELOG.md`.
- Závislostní image (`docker/Dockerfile`, `docker/entrypoint.sh`, `docker/bake.hcl`) nesou jen Perl, knihovny
  a ovladače databází, **žádný kód enginu ani webu**. Mají tag verze enginu a `latest`; vydává je workflow
  `.github/workflows/ci.yml`, když se do hlavní větve dostane nová verze v souboru `VERSION`
  ([`docs/17`](docs/17-nasazeni.md#vydání-verze-enginu)). Kvůli jednomu webu se neupravují.
- Tag `vX.Y.Z` a release vytváří stejný workflow, ručně je nezakládej. Text release je commit message, která mění
  `VERSION`: piš ji anglicky, první řádek je hlavní důvod změny.

## 7. Kam sahat a kam ne

| Smíš upravovat | Needitovat bez vyžádání |
|----------------|--------------------------|
| ve webu: vše mimo `PWE/` | ve webu: submodul `PWE/` |
| v enginu: `docs/`, `t/`, `AGENTS.md`, `README.md` | `Libs/`, `pwe.fcgi`, `templates/` (jádro enginu) |
| v enginu: `Pages/`, `Sites/`, `Services/`, `Entities/` — opravy chyb s testem | `assets/` (knihovny třetích stran) |
| v enginu: `docker/`, `.github/` — jen změny, které platí pro všechny weby | místní soubory mimo git (hesla) — ani nečíst |

- **Do repozitáře enginu nepatří** vývojový stack, Makefile, hodnoty pro Kubernetes ani skripty pro práci
  s webem. Jejich úplné znění je v dokumentaci ([`docs/24`](docs/24-prostredi-webu.md)); když se mají změnit,
  uprav kapitolu.
- **Příklady v dokumentaci jsou testem** ([`docs/ukazky/README.md`](docs/ukazky/README.md)). Blok kódu pod
  komentářem `<!-- pwe-web: <web> | soubor <cesta> -->`, `| uprava <cesta> -->`, `| zaklad <web> -->` nebo
  `| overeni -->` čte `t/54-docs-web.t`: web z nich sestaví a řádky tabulek ověření pošle enginu. Kostry pod
  značkami `kostra`, `vyrez` a `kompilace` kontroluje `t/29-web-defaults.t`, který hlídá i bezpečné výchozí
  hodnoty kostry webu. Když měníš engine, oprav i kapitoly, kterých se změna týká (blok `uprava` musí na soubor
  sedět právě jednou). Nová funkce enginu patří do příslušné kapitoly a s ověřením do `docs/ukazky/`.
- **Necommituj** a nepushuj, pokud o to uživatel výslovně nepožádá.

## 8. Dokumentace v kódu (POD)

- Každá metoda má POD blok těsně nad `sub`: `=head2 B<[Public] nazev($arg,...)>` nebo
  `[Private]`, odsazený popis (4 mezery), `=cut`. Každý modul začíná `=head1 NAME`.
- Text POD a komentářů v kódu je **česky bez diakritiky** (ASCII), stejně jako stávající kód;
  diakritika patří do `docs/*.md`, `README.md` a do textů v `rb*.tmpl`.
- `[Public]` = součást API pro stránky/služby, `[Private]` = interní (loadery, pomocné).
- Kontrola: `podchecker <soubor>` v kontejneru `pwe-debugger` (varování „=head2 without preceding
  higher level“ je v pořádku jen u vendorovaných modulů).

Plný rozcestník dokumentace: [`docs/README.md`](docs/README.md).
