# 04 — Stránky (Pages)

Stránka je controller: modul `Pages/<X>/<X>.pm` (balíček `Pages::<X>::<X>`), který engine
zavolá pro URL `?page=<X>&func=<akce>`. Tato kapitola je úplný kontrakt stránky — co musí
a může deklarovat a jaké API má k dispozici. Zdroj pravdy je `PWE/Libs/Pages.pm`.

Úplná stránka s akcemi, parametry, návratovými kódy a právy včetně ověřených requestů:
[Ukázky 01 — Stránka a akce](ukazky/01-stranka-a-akce.md).

## Kostra

Úplná kostra stránky — zkompiluje se tak, jak je, a podle ní jde stránku založit ručně. Stejný soubor
vytvoří `make module TYPE=page WEB=<web> NAME=mojeStranka ARGS='--site Default --services Tasks'`
(šablona `PWE/tools/templates/page.tmpl`). Při ručním zakládání nahraď `mojeStranka` názvem stránky
(balíček, POD, `setIDP`, cesty k šablonám) a `Tasks` svými službami; stránka bez služeb injektor
`Service_*` ani proměnnou `$TASKS` nemá.

<!-- kostra: plain page mojeStranka --site Default --services Tasks -->
```perl
package Pages::mojeStranka::mojeStranka;

=head1 NAME

Pages::mojeStranka::mojeStranka - stranka mojeStranka

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $TASKS);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Konstruktor stranky (vola ho loader pri startu enginu). Registruje akce
    (?page=mojeStranka&func=<akce>) a jejich validaci:
      default - vykresli Pages/mojeStranka/main.html

=cut

sub new {
    my ($class, $self, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI      = $dbi;
    $LOG      = $log;
    $CONF     = $conf;
    $USER     = $user;
    $WEB      = $web;
    $VALIDATE = $validate;
    $ENTITIES = $entities;

    $self->{'func'}->{'default'} = [];

    $self->{'error'}->{'default'} = "error";

    bless $self, $class;
    return $self;
}

=head2 B<[Private] Site_Default($site)>

    Injektaz vzhledu Default (vola loader) - $WEB je od te chvile vzhled webu.

=cut

sub Site_Default {
    my ($self, $input) = @_;
    $WEB = $input;
}

=head2 B<[Private] Service_Tasks($service)>

    Injektaz sluzby Tasks (vola loader).

=cut

sub Service_Tasks {
    my ($self, $input) = @_;
    $TASKS = $input;
}

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
    require Libs::Config;
    require Libs::Log;
    require Libs::Validate;
    require Libs::MyDBI;
    require Libs::Entities;
    require Libs::User;
    require Sites::Default::Default;
    require Services::Tasks::Tasks;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Sites::Default::Default;
    $TASKS = new Services::Tasks::Tasks;
}

=head2 B<[Public] default()>

    Vychozi akce: vykresli Pages/mojeStranka/main.html v layoutu vzhledu.

=cut

sub default {
    my $self = shift;

    $WEB->setIDP("mojeStranka");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(html_main => "Pages/mojeStranka/main.html");
    return;
}

=head2 B<[Public] error($error)>

    Chyby validace (pole klicu error_*): zobrazi je v messengeru; pri AJAX requestu vrati 400,
    jinak znovu vykresli stranku.

=cut

sub error {
    my ($self, $error) = @_;

    $WEB->setMessenger("Pages/mojeStranka/msg.html", msg_error => $error);
    return 400 if ($USER->getParam("ajax_request", 0, undef));
    return $self->default();
}

1;
```

K modulu patří ve stejném adresáři (`Pages/mojeStranka/`) tyto soubory — s nimi stránka odpovídá na
`?page=mojeStranka&func=default`:

```html
[% # main.html - telo stranky %]
[% PROCESS templates/resource_bundle.tmpl %]
<h1>[% rb.mojeStranka_title %]</h1>
```

```html
[% # msg.html - flash zpravy stranky %]
[% PROCESS templates/resource_bundle.tmpl %]

[% INCLUDE templates/messenger.html %]
```

```
[% # rb.tmpl - texty ve vychozim jazyce; rb_<LANG>.tmpl (napr. rb_EN.tmpl) pro kazdy dalsi jazyk z http.languages %]

[% SET rb.mojeStranka_title = "Moje stránka" %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

### Pravidla, která loader vynucuje

- **Název stránky je identifikátor Perlu** (písmeno a dál písmena, číslice, podtržítko — žádná pomlčka
  ani tečka): engine z něj skládá `require Pages::<X>::<X>`.
- **Adresář, soubor i balíček se jmenují stejně**: `Pages/<X>/<X>.pm` s `package Pages::<X>::<X>;`.
  Adresář, ve kterém soubor `<X>.pm` není (jiné jméno, překlep, jiná velikost písmen), loader přeskočí
  **bez záznamu v logu** — stránka pak vrací 404. Špatný řádek `package` naopak v logu je:
  `[E] … Loading page: failed construction of <X> [ FAILED ]`.
- **Akce, injektory a metody validátorů nezačínají podtržítkem** — engine je hledá mezi veřejnými
  metodami modulu (`Class::Inspector`), metodu `_neco` nenajde.
- **Proměnná každé injektované služby je v seznamu `my (…)`** na začátku modulu (`$TASKS` výše);
  s `use strict` se modul bez ní nezkompiluje.
- **Atributy mají pevný tvar**: `$self->{'func'}->{<akce>}` je vždy pole (`[]`), `error`, `defined`,
  `rules`… jsou hashe s klíčem podle akce (`$self->{'error'}->{'form'} = "error"`, ne
  `$self->{'error'} = "error"`). Chybně zapsaný atribut není chyba akce, kterou engine odchytí, ale
  chyba při zpracování requestu ([Akce](#akce)).
- **Každý web potřebuje vzhled `Default` a stránky `errorPage` a `systemPage`** — vlastní, nebo
  z enginu přes `pwe.core_sites`/`pwe.core_pages`. Stránky enginu injektují `Site_Default`
  a bez `errorPage` mají chybové stavy (400, 401, 403, 404, 405, 500, …) jen holé textové tělo.

Konstruktor dostane **předpřipravený** `$self` (hash s klíči `access`, `services_list`,
`entities_list`, `sites_list`, `autostart`), do kterého zapíše atributy, a **musí ho
`bless`-nout a vrátit**. Pokud konstruktor spadne nebo nevrátí objekt, stránka se nenačte
(do logu jde `[E]`, server běží dál bez ní).

Globální proměnné modulu (`my ($CONF, …)`) jsou lexikální proměnné souboru — nastavují se
v `new()` a přežívají celou dobu běhu procesu. **Nikdy do nich neukládej stav requestu.**

## Atributy stránky

### `func` — akce a práva (povinné)

```perl
$self->{'func'}->{'default'} = [];                 # kdokoli (i nepřihlášený = skupina guest)
$self->{'func'}->{'add'}     = ['admin'];          # jen skupina admin
$self->{'func'}->{'report'}  = ['admin', 'manager']; # kterákoli z uvedených skupin
```

Z URL jsou volatelné **jen** metody registrované ve `func`. Hodnota je pole skupin uživatele
s přístupem; prázdné pole = bez omezení. Skupiny uživateli přiděluje služba účtu
(`$USER->addGroup('admin')`, [11 — Uživatelé a práva](11-uzivatele-a-prava.md)).

### `access` — práva na celou stránku

```perl
$self->{'access'} = ['admin'];    # bez skupiny admin → 401/403 na všechny akce
```

Pravidlo (`Libs::Pages::accessFunc`): má-li akce vlastní neprázdný seznam skupin, rozhoduje
on; jinak rozhoduje `access`; jsou-li oba prázdné, má přístup každý. Nepovolený přístup vrací
**401** nepřihlášenému návštěvníkovi (`errorPage/e401` — „přihlas se“) a **403** přihlášenému, který
potřebnou skupinu nemá (`errorPage/status` — přihlášení by nepomohlo). Za přihlášeného engine považuje
uživatele s nastaveným uid (`$USER->setUid`) nebo s jakoukoli skupinou jinou než `guest`.

**Veřejná akce na chráněné stránce** musí skupiny vyjmenovat — prázdné pole u akce při nastaveném
`access` NEznamená „pro všechny“, ale „platí `access`“:

```perl
$self->{'access'}          = ['admin'];                        # celá administrace jen pro správce
$self->{'func'}->{'default'} = ['guest', 'customer', 'admin'];  # přihlašovací formulář vidí každý
$self->{'func'}->{'login'}   = ['guest', 'customer', 'admin'];
$self->{'func'}->{'orders'}  = [];                               # prázdné = platí access = admin
```

### `error` — chybová metoda validace

```perl
$self->{'error'}->{'form'} = "error";
```

Když deklarativní validace akce `form` najde chybu, engine místo `form` zavolá metodu `error`
s referencí na pole klíčů chyb (`['error_exist__email', 'error_email']`). Chybějící metoda uvedená
v `error` → 500.

Pokud atribut `error` pro akci není, rozhoduje klíč **`pwe.strict_validation`**:

| `pwe.strict_validation` | Co se stane při chybě validace akce bez `error` |
| --- | --- |
| `1` (hodnota z generátoru `make new`) | akce se **nezavolá**, request končí kódem **400** (`errorPage/e400`) a chyba je v logu |
| `0` (výchozí hodnota enginu, chování do 2.x) | zavolá se **původní akce** s polem chyb jako argumentem (`sub form { my ($self, $error) = @_; … }`) — akce, která argument nečte, tak neplatný vstup zpracuje |

Akce s validací má mít vždy i `error`; přísný režim je pojistka pro případ, že chybí. Na akci s validací
bez `error` engine upozorní při startu procesu — text říká, co se při chybě validace stane:

```
[W] … Page kontakt: akce 'form' ma validaci (rules) bez atributu 'error' - pri chybe validace engine odpovi kodem 400 bez textu chyby (pwe.strict_validation)
[W] … Page kontakt: akce 'form' ma validaci (rules) bez atributu 'error' - pri chybe validace se akce presto zavola
```

První řádek platí s `pwe.strict_validation => 1`, druhý bez něj. Varování se nevypisuje pro akci
[`json`](#json--tělo-requestu-a-chybové-odpovědi-ve-formátu-json) (odpoví 400 s chybami podle parametru)
a s přísným režimem ani pro akci [`cli`](#cli--akce-jen-pro-příkazovou-řádku) (běh skončí návratovým
kódem 4) — těm atribut `error` chybět smí.

### `method` — povolené metody HTTP

```perl
$self->{'method'}->{'save'}   = ['POST'];            # zápis jen metodou POST
$self->{'method'}->{'detail'} = ['GET'];             # GET povoluje i HEAD
$self->{'method'}->{'api'}    = ['GET', 'PUT', 'DELETE'];
```

Akce bez atributu `method` přijímá každou metodu, kterou web zná (`http.allowed_methods`). S atributem
přijme jen vyjmenované (pole, nebo řetězec oddělený čárkou či mezerou; na velikosti písmen nezáleží);
`GET` vždy znamená i `HEAD`. Jiná metoda končí kódem **405** s hlavičkou `Allow` (`Allow: POST, OPTIONS`)
— a to dřív, než se kontrolují práva a vstupy. **Každá akce, která mění data, má mít
`method => ['POST']`**: odkaz, obrázek ani předčítání stránek prohlížečem ji pak nespustí. Ruční
`return 400 unless ($USER->getRequestMethod() eq 'POST');` na začátku akce atribut nahrazuje.

Engine navíc sám obsluhuje ([19 — Vnitřní fungování](19-engine-internals.md#vstupní-bod-a-fastcgi-smyčka)):

- **`HEAD`** — posoudí se jako `GET`, akce proběhne, klient dostane jen hlavičky;
- **`OPTIONS`** — odpověď `204` s hlavičkou `Allow` (metody, které akce přijímá), akce se nevolá. Výjimka:
  akce, která má `OPTIONS` ve svém `method`, si request obslouží sama (CORS preflight);
- **metodu mimo `http.allowed_methods`** (výchozí `GET HEAD POST PUT PATCH DELETE OPTIONS`; generátor
  zapisuje `GET HEAD POST OPTIONS`) — `405` s `Allow`, stránka se nevolá.

### `csrf` — kontrola tokenu proti CSRF

```perl
$self->{'csrf'}->{'smazat'}  = 1;    # token povinný vždy, i při GET
$self->{'csrf'}->{'webhook'} = 0;    # token se nekontroluje (volá cizí systém: platební brána, cron)
```

Bez atributu rozhoduje klíč `http.csrf_check`: s hodnotou `1` (zapisuje ji generátor; výchozí hodnota
enginu je `0`) musí token nést **každý request jinou metodou než `GET`, `HEAD` a `OPTIONS`**. Engine
token hledá v parametru `csrf_token` (u POST i v query stringu) a v hlavičce `X-CSRF-Token`; chybí-li nebo
nesouhlasí, request končí kódem **403** s textem `rb.msg.error_csrf` a akce se nezavolá. Token do
formuláře vloží `[% INCLUDE templates/csrf.html %]`, AJAX requesty z `pwe.js` ho posílají samy
([06 — Šablony](06-sablony-a-i18n.md#csrf-token-ve-formuláři), [10 — AJAX](10-ajax.md),
[11 — Uživatelé a práva](11-uzivatele-a-prava.md#csrf)).

Akce s `csrf => 0` nemá ochranu tokenem — chraň ji jinak: tajným klíčem z konfigurace
(`$VALIDATE->secure_compare`), podpisem zprávy nebo adresou odesílatele.

### `throttle` — limit počtu volání

```perl
$self->{'throttle'}->{'send'}  = { limit => 5, window => 600 };                       # 5 volání za 10 minut z jedné IP
$self->{'throttle'}->{'login'} = { limit => 20, window => 900, by => ['ip', 'param:login'] };
$self->{'throttle'}->{'a'}     = { limit => 30, window => 60, bucket => 'api' };      # společné počítadlo
$self->{'throttle'}->{'b'}     = { limit => 30, window => 60, bucket => 'api' };      #   akcí a + b
```

Engine počítá každé přijaté volání akce a nad limitem ji nezavolá: request končí kódem **429**
s hlavičkou `Retry-After` (sekundy do konce okna) a záznamem `[W] Too many requests …` v logu. Okno
začíná prvním voláním a po jeho uplynutí se počítá znovu od nuly.

| Klíč | Význam |
|---|---|
| `limit` | nejvyšší počet volání v okně (1 až 1 000 000), povinný |
| `window` | délka okna v sekundách (1 až 2 592 000 = 30 dní), povinná |
| `by` | podle čeho se počítá: `'ip'` (výchozí; IPv6 po prefixu /64), `'sid'` (session), `'uid'` (přihlášený uživatel), `'param:<název>'` (hodnota parametru requestu bez okrajových mezer, malými písmeny); pole = kombinace, jedno počítadlo pro každou kombinaci hodnot |
| `bucket` | název počítadla; bez něj má každá akce vlastní (`page:<stránka>:<akce>`), stejný název u více akcí = společný limit |

Atribut potřebuje službu `Throttle` z enginu (`pwe.core_services`; generátor ji zapisuje) — stránku
s atributem bez služby engine při načtení ohlásí v logu (`[E] … atribut 'throttle' potrebuje sluzbu
Throttle`) a akce s limitem končí kódem 500, nikdy „bez limitu“. Totéž platí pro atribut špatného
tvaru (neznámý klíč, limit mimo rozsah). Nepravdivá hodnota (`= 0`) limit akci vypíná.

Počítá se až request, který prošel kontrolou metody, práv a tokenu proti CSRF, u akce `json` i kontrolou
těla; neplatný vstup se počítá také (validace běží až po limitu). Volání akce enginem (`internal`) se nepočítá. Kde počítadlo
leží, co se stane při jeho výpadku a jak počítat jen **neúspěšné** pokusy (přihlášení), popisuje
[08 — Služby](08-sluzby.md#throttle--limit-počtu-pokusů).

### `json` — tělo requestu a chybové odpovědi ve formátu JSON

```perl
$self->{'func'}->{'ulozit'}   = [];
$self->{'method'}->{'ulozit'} = ['POST'];
$self->{'json'}->{'ulozit'}   = 1;
$self->{'rules'}->{'ulozit'}->{'email'} = [ ['is_email', 'error_email', 'parameter'] ];
```

Akce s atributem `json` je koncový bod API. Request metodou `POST`, `PUT` nebo `PATCH` musí nést tělo
s `Content-Type: application/json` (nebo `application/…+json`) a objektem či polem na nejvyšší úrovni,
jinak engine akci nezavolá:

| Stav | Kdy |
|---|---|
| **415** | request má jiný `Content-Type` (formulář, prostý text) |
| **413** | tělo je větší než `pwe.json_max` (výchozí 65 536 bajtů) |
| **400** | tělo je prázdné, není platný JSON, na nejvyšší úrovni je skalár, nebo je vnořené hlouběji než 32 úrovní |

Je-li tělo objekt, jeho klíče se **stanou parametry requestu**: klíč se skalární hodnotou (řetězec,
číslo, `true` = `1`, `false` = `0`) a klíč s neprázdným polem skalárů (parametr s více hodnotami). Platí
pro ně atributy `defined`, `rules` a `validate` i `by => 'param:…'` limitu volání a akce je čte přes
`$USER->getParam`; stejnojmenný parametr z adresy klíč těla přepíše. Parametrem se nestane klíč s `null`,
s objektem nebo se smíšeným polem, klíče `page` a `func` a klíč, jehož název není identifikátor (písmena,
číslice, `_`, `.`, `-`; nezačíná číslicí, nejvýš 64 znaků). Celé tělo včetně vnořených dat vrací
`$USER->getJsonBody()` — řetězce jsou bajty UTF-8 jako ostatní hodnoty requestu.

**Chybové odpovědi akce jsou JSON**, ne chybová stránka — ať akci odmítl engine, nebo kód vrátila sama:

```json
{ "error": { "status": 400, "message": "Bad Request", "reason": "validation",
             "fields": { "email": ["error_email"] } } }
```

| Klíč | Význam |
|---|---|
| `status`, `message` | stavový kód a jeho anglický název podle HTTP (`400` `Bad Request`, `404` `Not Found`, `409` `Conflict`, `422` `Unprocessable Content`, `429` `Too Many Requests`, …); kód, který engine nezná, má `Error` |
| `reason` | proč engine akci nezavolal: `method`, `access`, `csrf`, `json`, `throttle`, `validation`; chybí, když kód vrátila akce |
| `fields` | chyby validace podle parametru `{ parametr: [klíče chyb] }` — klíče jsou názvy textů `rb.msg.<klíč>` ([05 — Validace](05-validace.md#chyby-podle-parametru)); jen když nějaké jsou |
| `retry_after` | sekundy do konce okna u kódu 429 (stejná hodnota jako hlavička `Retry-After`) |

Chyba validace akce `json` **bez atributu `error`** končí kódem 400 s klíčem `fields` (bez ohledu na
`pwe.strict_validation`) a není to záznam `[E]` v logu; s atributem `error` odpovídá chybová metoda stránky.
Akce `json` proto atribut `error` mít nemusí a engine na jeho chybění při startu neupozorňuje.
Odpověď posílá `$WEB->printJson($data, status => 201)` ([Render API](#render-api-web)).

Token proti CSRF posílá klient hlavičkou `X-CSRF-Token` — kontrola tokenu běží před čtením těla, klíč
`csrf_token` v těle se nečte ([10 — AJAX](10-ajax.md#json-api)). Request `GET` na akci `json` tělo mít
nemusí. Akce bez atributu si tělo JSON může přečíst také (`$USER->getJsonBody()`), jen za ni engine nic
nekontroluje a její chybové odpovědi jsou chybová stránka.

### `cors` — odpověď pro skript z jiné adresy

```perl
$self->{'cors'}->{'seznam'} = 1;                                                   # nastavení z conf http.cors
$self->{'cors'}->{'stav'}   = { origins => ['*'] };                                # veřejná data: kdokoli, bez cookie
$self->{'cors'}->{'ulozit'} = { origins => ['https://app.example.cz'], credentials => 1 };
```

Prohlížeč nedá skriptu z jiné adresy (jiný host, port nebo schéma — tzv. původ, *origin*) přečíst
odpověď, dokud ji server nepovolí hlavičkou `Access-Control-Allow-Origin`. Akce s atributem `cors` ji
posílá, a to jen původu ze seznamu. Hodnota `1` bere nastavení ze sekce `http.cors` v `conf/web.conf`,
hash ho pro akci doplňuje a přepisuje:

| Klíč | Výchozí | Význam |
|---|---|---|
| `origins` | žádný | povolené původy (`https://app.example.cz` — schéma, host, případně port; bez cesty); pole, nebo řetězec oddělený čárkou. `'*'` = kdokoli |
| `credentials` | `0` | `1` = prohlížeč smí k requestu připojit cookie a skript přečíst odpověď přihlášeného uživatele. Platí jen pro vyjmenovaný původ — `'*'` s ním nepovolí nikoho |
| `methods` | metody akce (atribut `method`) | hodnota `Access-Control-Allow-Methods` |
| `headers` | `Content-Type, X-CSRF-Token` | hlavičky, které smí request nést (`Access-Control-Allow-Headers`) |
| `expose` | — | hlavičky odpovědi, které skript přečte (`Access-Control-Expose-Headers`) |
| `max_age` | `600` | kolik sekund si prohlížeč pamatuje odpověď na předběžný dotaz |

Před requestem s tělem JSON nebo vlastní hlavičkou pošle prohlížeč předběžný dotaz (`OPTIONS`, *preflight*)
— odpovídá na něj engine sám (204, akce se nevolá, session se nezakládá) hlavičkami `methods`, `headers`
a `max_age`. Každá odpověď akce s `cors`, i chybová, nese `Vary: Origin`.

CORS není ochrana serveru: request z nepovoleného původu engine **zpracuje**, jen odpověď nedostane
hlavičku a prohlížeč ji skriptu nevydá. Akci, která mění data, chrání dál token proti CSRF a práva.
S `credentials => 1` potřebuje session cookie `http.cookie_samesite => "None"` (jinak ji prohlížeč
k requestu z cizí adresy nepřipojí) a klient token session, který mu vydá jiná akce s `cors`
(`$WEB->printJson({ token => $USER->csrfToken() })`). API pro cizí systém bez prohlížeče CORS
nepotřebuje — tomu vypni `csrf` a ověřuj ho klíčem.

### `internal` — akce jen pro engine

```perl
$self->{'internal'}->{'cgi_error'} = 1;    # jen tato akce
$self->{'internal'} = 1;                   # všechny akce stránky
```

Akci označenou `internal` smí volat jen engine (tak volá `errorPage::cgi_error` a `systemPage::file`
/`folder`); z requestu (`?page=…&func=…`) vrací 404, jako by neexistovala. Hodí se pro vlastní
`errorPage` webu a pro akce, které má spouštět jen jiný kód.

### `cli` — akce jen pro příkazovou řádku

```perl
$self->{'func'}->{'minute'} = [];
$self->{'cli'}->{'minute'}  = 1;
```

Akci označenou `cli` engine zavolá jen tehdy, když request **nepřišel přes webserver** — z cronu,
z úlohy Kubernetes nebo z ruky:

```bash
perl /PWE/PWE/pwe.fcgi --cli page=cron func=minute limit=50
```

Každý argument za `--cli` je jeden parametr requestu `název=hodnota` (hodnotu engine zakóduje sám,
`&` ani `%` v ní nevadí). Na standardní výstup jde jen **tělo** odpovědi, návratový kód říká, jak
request dopadl: `0` = odpověď 2xx/3xx, `4` = 4xx (stránka nebo akce neexistuje, neplatný parametr),
`5` = 5xx (akce spadla, vypršel limit doby, web je v údržbě); při 4 a 5 jde stav odpovědi na chybový
výstup a chybová stránka v HTML se nevypisuje. Kód 4 nebo 5 vrátí i akce, která spadla nebo vrátila
chybový kód až po vytištění hlaviček (výstup do té chvíle zůstává). Přes webserver odpoví akce `cli`
404, jako by neexistovala — nepotřebuje tedy tajný klíč v adrese ani vlastní kontrolu adresy klienta.

„Z příkazové řádky“ znamená jednorázový request bez FastCGI socketu, jehož prostředí nemá žádnou
z proměnných `GATEWAY_INTERFACE`, `SERVER_SOFTWARE`, `SERVER_PROTOCOL`, `SERVER_PORT` a `REMOTE_PORT`
— webserver, který engine spouští jako CGI, je nastavuje (nginx `include fastcgi_params`). Platí to
i pro `make cgi` a pro ruční `. vars && QUERY_STRING=… perl /PWE/PWE/pwe.fcgi`. Z hostitele ve vývoji
spustí tentýž běh `make cgi WEB=<web> Q='page=cron&func=minute&limit=50' ARGS=--cli`
([16 — Nástroje](16-nastroje.md#pwetoolspwe-cgish--jeden-request-bez-serveru)). Akce `cli` nemá
přihlášeného návštěvníka (každý request z příkazové řádky je nový host), proto u ní nedeklaruj
`access` ani `method` — request z `--cli` je vždy `GET` a kontrola tokenu CSRF se ho netýká. Úloha
cronu smí běžet dlouho: limit
`pwe.request_timeout` se na akci `cli` nevztahuje, jen její vlastní atribut `timeout`.

Běh s `--cli` **neukládá session**: na jeho id session už žádný další request nenaváže, služba `Session`
proto řádek v tabulce `session` nezakládá, hodnoty drží jen do konce requestu a cookie se neposílá;
neukládají se ani volby `$USER->setOpts`. Stránka to pozná z `$USER->isSessionless()`.

Chyba deklarativní validace akce `cli` bez atributu `error` končí s `pwe.strict_validation => 1`
návratovým kódem 4 a záznamem `[E]` v logu, akce se nezavolá. Celý recept:
[13 — cookbook](13-cookbook.md#9-volání-stránky-z-příkazové-řádky-cron).

### `timeout` — nejdelší doba akce

```perl
$self->{'timeout'}->{'export'} = 300;      # tato akce smí běžet 5 minut
$self->{'timeout'}->{'nahled'} = 0;        # bez limitu
```

`pwe.request_timeout` (sekundy, `0` = bez limitu) omezuje dobu běhu každé akce stránky — od kontroly
práv po konec akce; atribut `timeout` (0 až 86400) ji mění pro jednu akci. Po vypršení engine akci
ukončí výjimkou `Request timeout: …`, zapíše `[E]` se stránkou, akcí a limitem, stránku zpracuje
jako spadlou (report, nová instance) a klient dostane **503** — proces enginu, který obsluhuje jeden
request po druhém, tak nezůstane viset na jediném návštěvníkovi. Když akce už začala tisknout
odpověď, chybová stránka se nepřipojí a klient dostane useknutou odpověď.

Meze, se kterými počítej:

- výjimka přijde až mezi dvěma operacemi Perlu — čekání uvnitř knihovny psané v C (dotaz do
  databáze, `sleep` systému, překlad jména) nepřeruší, skončí až s ním. Dlouhé dotazy proto omez
  i v databázi (`max_statement_time` v MariaDB, `statement_timeout` v PostgreSQL) a volání ven
  časem služby `Http`;
- kód, který výjimku spolkne (`eval` kolem těla smyčky), dostane další každé 2 sekundy, dokud akce
  neskončí — v `eval` proto výjimku se začátkem `Request timeout:` pošli dál (`die $@`);
- akce, která sama volá `alarm()`, limit enginu zruší;
- zápis do databáze rozdělaný v ukončené akci engine na konci requestu zahodí (rollback), jako
  u každé spadlé akce.

Limit nastav o něco níž než čas, po kterém request vzdá webserver (`fastcgi_read_timeout` v nginx,
výchozí 60 s) — jinak klient dostane 504 od webserveru a engine počítá dál.

### Vyhrazené názvy atributů

Klíče `func`, `access`, `error`, `method`, `csrf`, `throttle`, `json`, `cors`, `internal`, `cli`, `timeout`, `defined`,
`validate`, `rules`, `exist`, `unique` a `replace` v `$self` čte engine, stejně jako klíče předpřipraveného `$self` (`services_list`,
`entities_list`, `sites_list`, `autostart`). Vlastní data stránky si ukládej pod jiné názvy.

### `defined`, `validate`, `rules`, `exist`, `unique`, `replace` — validace vstupu

Spouští se **před** akcí v tomto pořadí; běh se zastaví na první vrstvě, která vrátí chyby.
Kompletní popis včetně syntaxe je v [05 — Validace](05-validace.md).

### Metoda `autostart`

Není to atribut, ale metoda: má-li stránka `sub autostart`, engine ji zavolá **při startu
procesu**, po načtení a injektáži všech stránek, a **znovu po znovunačtení stránky po pádu** (nová
instance by jinak zůstala bez přípravy). Hodí se pro jednorázovou přípravu (např. vytvoření adresáře)
— piš ji tak, aby se dala zavolat opakovaně. Klíč `$self->{'autostart'}`
v předpřipraveném `$self` engine nečte. Hooky `newRequest`/`flush` stránky nemají — ty mají jen
služby a vzhledy.

## Injektážní metody

```perl
sub Site_Default     { my ($self, $in) = @_; $WEB     = $in; }   # vzhled Sites/Default
sub Service_DBTable  { my ($self, $in) = @_; $DBTABLE = $in; }   # služba Services/DBTable (z enginu)
sub Service_Tasks    { my ($self, $in) = @_; $TASKS   = $in; }   # vlastní služba webu
```

Název za `Site_` / `Service_` je přesně název adresáře modulu. Engine metodu zavolá při načtení
stránky s instancí vzhledu/služby. Každý injektovaný modul **musí být dostupný** — buď vlastní
modul webu, nebo název v `pwe.core_sites`/`core_services` — jinak engine stránku odregistruje
a zaloguje `Registred service object X not exist!`.

Konvence: `Site_Default` přepisuje `$WEB` (stránka pak renderuje přes vzhled webu).
`Service_UserAccount` ve stránce přepisuje `$USER` — služba účtu má stejné API jako `Libs::User`
(deleguje na něj) a navíc `getAccount`, `login`, … Ostatní služby mají vlastní proměnnou. Stejně kostru
zapíše generátor: `make module TYPE=page … ARGS='--services UserAccount,DBTable'` dá
`sub Service_UserAccount { … $USER = $input; }` (v bloku `KOMODO`
`$USER = new Services::UserAccount::UserAccount;`) a `$DBTABLE = $input;`. Službě a vzhledu generátor
`$USER` nepřepisuje — `UserAccount` v nich dostane vlastní proměnnou `$USERACCOUNT`.

## Akce

```perl
sub default {
    my $self = shift;

    $WEB->setIDP("mojeStranka");                                  # id stránky pro šablony (menu, rb)
    $WEB->printHttpHeader();                                      # HTTP hlavička text/html + cookie
    $WEB->printHtmlHeader(title => "Moje stránka");               # <!DOCTYPE html><html><head>…</head>
    $WEB->printHtmlLayout(html_main => "Pages/mojeStranka/main.html", polozky => \@polozky);
    return;
}
```

`setIDP` dostává název stránky — podle něj layout zvýrazní položku menu (`[% IF idp == "mojeStranka" %]`).

Akce dostane jako argument `undef` (nebo pole chyb, viz `error`). Vrací:

| Návrat | Význam |
| --- | --- |
| `undef`, `1`, cokoli jiného | 200 OK — stránka už vytiskla odpověď (volání `print` vrací 1) |
| `400` | špatný parametr → `errorPage/e400` (typicky vrací chybová metoda při AJAX requestu) |
| `401` | přihlášení je potřeba → `errorPage/e401` |
| `403` | přístup odepřen i přihlášenému → `errorPage/status` |
| `404` | nenalezeno → `errorPage/e404` |
| `500` | interní chyba → `errorPage/e500` |
| jiné číslo `400`–`599` (`405`, `409`, `410`, `429`, `503`, …) | chybová stránka s tímto stavem → `errorPage/status` |
| `die` | engine odchytí: zaloguje, odregistruje stránku, pošle e-mail report, znovu ji načte (včetně `autostart`), vrátí 500 |

Stavový kód je každá návratová hodnota tvaru tří číslic `4xx` nebo `5xx`. Pro kódy 400, 401, 404 a 500
engine volá metody `e400`, `e401`, `e404`, `e500` stránky `errorPage`, pro ostatní její metodu
`status($kod)`; ta zná titulky a texty pro 400, 401, 403, 404, 405, 429, 500 a 503 (`rb.msg.error_<kód>`)
a pro ostatní kódy má obecný text `rb.msg.error_status`. Vlastní `errorPage` webu, která metodu `status`
nemá, dostane 403 jako volání `e401` a ostatní kódy jako `e500` — odpověď pak nese stav, který tyto
metody tisknou ([13 — Cookbook §10](13-cookbook.md#10-vlastní-chybové-stránky)).

> **Akci ukonči příkazem `return;`.** Návratovou hodnotou metody je v Perlu hodnota posledního
> příkazu. Skončí-li akce například `$pocet = $SQL->rows;` nebo voláním, které vrátí id nového řádku,
> a ta hodnota je zrovna číslo 400 až 599, engine k už vytištěné odpovědi připojí chybovou
> stránku. Kostra proto končí `return;` a chybová metoda vrací `return $self->default();`.

> **Pád před akcí není pád procesu.** Výjimku odchytí engine i ve fázi před akcí (kontrola metody,
> práv, tokenu a deklarativní validace): chybně zapsaný atribut (`$self->{'error'} = "error"`, akce bez
> pole, blok validace bez klíče `parameters`) nebo validátor, který neexistuje či sám spadne, ukončí
> **jen tento request** kódem 500 — v logu je `PAGE : <stránka> access/validation [ CRASHED ]` a správci
> jde hlášení chyby; proces běží dál a stránka zůstává načtená. Kódem 500 bez pádu procesu skončí
> i výjimka, která unikne odjinud ze zpracování requestu (v logu `REQUEST page:… func:… [ CRASHED ]`).
> Atributy přesto piš přesně podle vzoru a nový formulář vždy jednou odešli s platnou i neplatnou hodnotou.

Co engine při pádu akce nevrátí zpět, je část odpovědi, kterou akce stihla odeslat. Když akce spadne
nebo vrátí chybový kód až **po** `printHttpHeader()`, chybová stránka se už nepřipojuje (druhé hlavičky
a další dokument by skončily v těle rozepsané odpovědi): odpověď se ukončí tam, kde je, a v logu je
`[E] Response already started (page:… func:…): error page <kód> is not appended, the client got a truncated response`.
Výstup, který stránka tiskla sama přes `print` bez `$WEB->printHttpHeader()`, engine nevidí — za něj se
chybová stránka připojí. Výpočty a zápisy proto dělej **před** prvním `print`/`printHttpHeader`.

Chybová stránka vykreslí messenger — pokud ho stránka před `return 4xx` nastavila, použije se
její text, jinak výchozí (`rb.msg.error_<kód>`; starší klíče `error_bad_parameter`,
`error_access_denied`, `error_page_not_found` a `error_hups` ve vlastních `rb*.tmpl` platí dál).

### Pořadí kontrol před akcí

```
údržba webu (pwe.maintenance)      ano → 503 + Retry-After (ještě před session a databází)
stránka a akce existují            ne → 404
akce není internal                 jinak 404
akce cli jen z příkazové řádky     jinak 404
metoda HTTP (atribut method)       jinak 405 + Allow
práva (func / access)              jinak 401 (host) nebo 403 (přihlášený)
token CSRF (csrf / http.csrf_check) jinak 403
tělo JSON (atribut json)           jinak 415 (jiný typ), 413 (nad pwe.json_max) nebo 400 (neplatné)
limit volání (atribut throttle)    jinak 429 + Retry-After (výpadek počítadla s fail_open = 0: 503)
validace vstupu                    chyby → metoda z error | 400 (strict_validation, akce json) | akce s polem chyb
```

Akce s atributem `json` dostane každou z těchto chyb jako JSON `{ "error": { … } }`, ostatní akce jako
chybovou stránku. Hlavičky CORS (atribut `cors`) engine přidává ke všem odpovědím requestu, i chybovým.
Limit doby (`pwe.request_timeout`, atribut `timeout`) běží od kontroly práv do konce akce; jeho
vypršení končí kódem 503.

### Typická struktura akcí

| Akce | Co dělá |
| --- | --- |
| `default` | vykreslí stránku (GET) |
| `form` / `add` / `save` | zpracuje POST, nastaví messenger, znovu vykreslí (`$self->default()`) nebo přesměruje |
| `error` | zobrazí chyby validace; při AJAX requestu `return 400` |
| `setlanguage` | `$USER->setLanguage($lang)` a `$self->default()` |

### POST formuláře

CGI.pm při POST čte parametry jen z těla požadavku. Engine od verze 2.2.0 doplní `page` a `func`
z query stringu, když v těle chybí (hodí se pro callbacky platebních bran a webhooky, jejichž tělo
neovlivníš); ostatní parametry z query stringu při POST dostupné nejsou. U vlastních formulářů
posílej `page` a `func` pro jistotu ve skrytých polích:

```html
<form action="[% script_name %]?page=mojeStranka&func=form" method="POST">
  <input type="hidden" name="page" value="mojeStranka" />
  <input type="hidden" name="func" value="form" />
  …
</form>
```

S `http.csrf_check = 1` patří do každého formuláře s `method="POST"` ještě
`[% INCLUDE templates/csrf.html %]` (skryté pole `csrf_token`) — bez něj request skončí kódem 403.

### Přesměrování

```perl
return $WEB->redirect($WEB->url(page => 'ukoly', func => 'default'));
```

`redirect` pošle hlavičku `Location` se stavem **303** po POST (a každé jiné metodě než GET/HEAD) a **302**
po GET; jiný stav určí volba `status => 301|302|303|307|308`. Při AJAX requestu (`ajax_request`) pošle
místo toho hlavičku `AjaxRedirect`, kterou zpracuje `pwe.js`. **Cíl musí být místní** (cesta na tomto
webu, nebo adresa s hostem requestu či `http.base_url`); jiný cíl engine nahradí kořenem webu
(`http.http_host_path`) a zaloguje chybu. Přesměrování na cizí web se povoluje výslovně:
`$WEB->redirect('https://brana.example/pay?id=1', external => 1)` — nikdy s adresou z requestu.
`$WEB->url(page => …, func => …, %parametry)` sestaví adresu a parametry správně zakóduje
(s tabulkou [hezkých adres](#hezké-adresy-httproutes) vrací hezkou adresu).

Messenger nastavený před redirectem se zobrazí na cílové stránce (přežije request). Starší zápis
`printHttpHeader('type' => 'redirect', 'redirect_link' => …)` funguje dál (cíl nekontroluje, stav 302).
Pro AJAX viz [10 — AJAX](10-ajax.md).

## Hezké adresy (`http.routes`)

Adresa stránky je `pwe.fcgi?page=clanek&func=detail&slug=jak-na-to`. Tabulka `http.routes`
v `conf/web.conf` k ní přidá čitelnou podobu `/clanek/jak-na-to`:

```perl
http => {
    routes => [
        { path => "/clanek/:slug",           page => "clanek",  func => "detail" },
        { path => "/kategorie/:slug/:strana?", page => "katalog" },
        { path => "/kontakt",                page => "kontakt" },
    ],
    routes_redirect => 0,
},
```

| Část záznamu | Význam |
| --- | --- |
| `path` | cesta od kořene webu (`http.http_host_path`), začíná lomítkem a má **aspoň jednu část** — samotné `/` cestou být nemůže (kořen webu obsluhuje `pwe.default_page`). Části jsou **pevné** (`clanek`), **pojmenované** (`:slug` — hodnota se stane parametrem requestu) a poslední smí být **nepovinná** (`:strana?`). Název parametru je identifikátor, ne `page` ani `func` |
| `page` | stránka, kterou cesta volá |
| `func` | akce; bez ní `pwe.default_func` |

Stránka o cestě neví — `slug` čte `$USER->getParam('slug', 0, undef)` a validuje ho atributy stejně
jako parametr z query stringu; platí pro ni i práva, `method`, CSRF, `throttle` a ostatní atributy.

**Jak engine cestu hledá:**

- cesta se zkouší jen u requestu, který není souborem (`assets/`, `static/`, `robots.txt` na disku mají
  přednost) ani adresou skriptu; platí **první záznam v pořadí konfigurace**, který odpovídá — pevnou
  cestu (`/clanek/novy`) proto piš před cestu s parametrem (`/clanek/:slug`);
- koncové lomítko nerozhoduje (`/kontakt/` = `/kontakt`); cesta s prázdnou částí, `.` nebo `..`
  neodpovídá ničemu (404);
- hodnota části cesty má přednost před stejnojmenným parametrem z query stringu, `page` a `func` určuje
  jen cesta; ostatní parametry z query stringu a těla requestu zůstávají (`/kategorie/boty?razeni=cena`);
- hodnota je dekódovaná z procent a prochází kontrolou UTF-8 (`pwe.utf8_check`, jinak 400); lomítko
  v hodnotě být nemůže;
- neplatný záznam engine přeskočí a zapíše `[E] http.routes: zaznam c. N (…) se nepouzije - <důvod>`;
  `make check` tytéž chyby hlásí jako `FAIL` a navíc ověří, že stránka existuje.

**Sestavení adresy.** S tabulkou cest vrací `$WEB->url(…)` (v šablonách `pwe.url(…)`) adresu **od kořene
serveru**: hezkou, když stránce, akci a parametrům některá cesta odpovídá, jinak `/pwe.fcgi?page=…`.
Parametry, které cesta nepokryje, jdou do query stringu:

```perl
$WEB->url(page => 'clanek', func => 'detail', slug => 'jak-na-to');          # /clanek/jak-na-to
$WEB->url(page => 'katalog', slug => 'boty', strana => 2, razeni => 'cena'); # /kategorie/boty/2?razeni=cena
$WEB->url(page => 'katalog', slug => 'boty');                                # /kategorie/boty
$WEB->url(page => 'clanek', func => 'edit', id => 5);                        # /pwe.fcgi?page=clanek&func=edit&id=5
$WEB->routeUrl(page => 'clanek', func => 'edit', id => 5);                   # undef - zadna cesta
```

Cesta se použije jen tehdy, když mají všechny její povinné části hodnotu — neprázdný text bez lomítka.
`$WEB->routeUrl(…)` vrací hezkou adresu, nebo `undef`; `$WEB->absUrl(page => …)` (kanonická adresa pro
`setMeta`, odkazy v e-mailech), `$WEB->redirect($WEB->url(…))` a odkazy stránkování
(`templates/pagination.html`) hezké adresy používají samy. Bez `http.routes` vrací `url()` relativní
adresu `pwe.fcgi?page=…`.

**Šablony a soubory.** Z adresy `/clanek/jak-na-to` vede relativní odkaz `static/css/site.css` na
`/clanek/static/css/site.css`. Web s hezkými adresami proto:

- odkazuje soubory od kořene webu — proměnná `web_root` je cesta kořene webu s lomítkem na obou koncích
  (`/`, `/app/`): `<link rel="stylesheet" href="[% web_root | html %]static/css/site.css" />`;
- odkazy na stránky sestavuje `pwe.url(…)`, formuláře míří na `action="[% script_name | html %]"` —
  proměnná `script_name` je s tabulkou cest od kořene serveru (`/pwe.fcgi`). Ručně psané
  `href="pwe.fcgi?page=…"` z vnořené adresy nefunguje;
- adresu pro volání AJAX z JavaScriptu předává ze šablony (`data-url="[% pwe.url(…) | html %]"`).

`make check` na relativní odkaz na soubor v layoutu upozorní
(`WARN Sites/Default/layout_header.html:12 odkazuje soubor relativne k adrese stranky …`).

**Přesměrování starých adres.** S `http.routes_redirect => 1` odpoví engine na `GET`/`HEAD` adresy
`?page=clanek&func=detail&slug=jak-na-to` stavem **301** s hezkou adresou v `Location` (ostatní parametry
zůstanou v query stringu). Nepřesměrovává request AJAX (`ajax_request`), jiné metody ani adresu, které
žádná cesta neodpovídá. Zapni ho, až web hezké adresy všude používá — vyhledávače pak staré adresy
sloučí s novými.

**Webserver.** Dodaná konfigurace nginx předává enginu každou adresu, která není souborem — hezké adresy
fungují bez úprav. Apache a jiné servery: [17](17-nasazeni.md#hezké-adresy-a-webserver).

## Render API (`$WEB`)

`$WEB` je vzhled (Site) webu; co nemá sám, deleguje na `Libs::Web`. Nejpoužívanější metody
(úplný seznam v [14 — API reference](14-api-reference.md)):

| Metoda | Účel |
| --- | --- |
| `setIDP($idp)` | id stránky; v šablonách `idp` (aktivní položka menu, `rb.$idp.*`) |
| `printHttpHeader(%tmpl)` | HTTP hlavička; `type => 'ajax' \| 'json' \| 'redirect' \| 'ajax_redirect' \| 'css' \| 'js' \| 'plain' \| 'file' \| 'image' \| 'static' \| 'csvdown' \| 'error' …`; volby `status`, `headers`, `cache`, `cookie` ([10 — AJAX](10-ajax.md#typy-http-hlaviček)) |
| `redirect($url, %opt)` | bezpečné přesměrování na místní adresu (viz výše) |
| `url(page => …, func => …, %p)`, `absUrl(…)` | relativní / absolutní adresa akce se zakódovanými parametry |
| `setMeta(title => …, description => …, canonical => …, robots => …, og => {…})` | metadata stránky pro `<head>` ([06](06-sablony-a-i18n.md#metadata-stránky-templatesmetahtml)) |
| `printHtmlHeader(%tmpl)` | `<head>` z layoutu vzhledu; `title => …` (čistý text, layout ho escapuje `\| html`); `layout_header => "…"` přebije hlavičku pro tento request (tisk, faktura) |
| `printHtmlLayout(html_main => "Pages/X/main.html", %tmpl)` | `<body>` z layoutu vzhledu, do kterého se vloží `html_main`; všechny klíče `%tmpl` jsou proměnné šablony |
| `printAjaxLayout(ajax_id => [...], ajax_tmpl => [...] \| ajax_html => [...], ajax_data => {...})` | JSON odpověď pro `pwe.js` |
| `printJson($data, status => 201, headers => {…})` | odpověď JSON pro vlastní API: hlavička `application/json` a data (hash, pole; vnořená) v UTF-8. Vrací `undef` — `return $WEB->printJson({ok => \1});` ([10](10-ajax.md#json-api)) |
| `addResponseHeader($nazev, $hodnota)` | hlavička pro každou odpověď tohoto requestu, i chybovou stránku |
| `sendFile($cesta, name => …, inline => 1)`, `sendData($bajty, name => …)` | soubor z disku nebo data z paměti jako odpověď: `Content-Length`, `ETag`, 304 na podmíněný request, 206 na `Range`. Soubor musí ležet v `pwe.sendfile_roots`; `return $WEB->sendFile(…);` ([13 §13](13-cookbook.md#13-export-do-csv--stažení-souboru--json-odpověď)) |
| `notModified(etag => $verze, last_modified => $cas)` | podmíněný request: klientovi s platnou kopií pošle 304 a vrátí 1 ([10](10-ajax.md#podmíněný-request)) |
| `setMessenger("Pages/X/msg.html", msg_allright => ['ok'] \| msg_error => $error, %tmpl)` | flash zpráva |
| `genTmpl("Pages/X/cast.html", %tmpl)` | vyrenderuje šablonu do řetězce (fragmenty, e-maily) |
| `getScriptName()` | `pwe.fcgi` — pro sestavování URL |
| `convertToRewrite($text)` | URL slug bez diakritiky |

## Čtení vstupů (`$USER`)

| Metoda | Účel |
| --- | --- |
| `getParam("email", 0, $default)` | první hodnota parametru (index 0) nebo default; `"all"` místo indexu vrátí celé pole |
| `isdefinedParam("email")` | 1, pokud parametr přišel a není prázdný řetězec |
| `existParam("email")` | 1, pokud parametr přišel (i prázdný) |
| `getParamsList()` / `getParams()` | názvy / hash všech parametrů |
| `setParameter("x", ["v"])`, `setParameter("x", "v", 0)` | přepsat parametr |
| `getRequestMethod()` | `GET`/`POST`/… (z CLI lze předat parametrem `request_method`) |
| `csrfToken()`, `checkCsrfToken($hodnota)` | token session proti CSRF a jeho ověření ([11](11-uzivatele-a-prava.md#csrf)) |
| `getJsonBody()`, `getJsonError()` | tělo requestu poslané jako JSON (hash nebo pole; `undef`, když ho request nemá) a důvod, proč ho nejde použít ([atribut `json`](#json--tělo-requestu-a-chybové-odpovědi-ve-formátu-json)) |
| `getFieldErrors()`, `getFieldErrors($parametr)`, `addFieldError($parametr, $klic)` | chyby validace tohoto requestu podle parametru ([05](05-validace.md#chyby-podle-parametru)) |
| `getSid()`, `getIP()`, `getUserAgent()` | session id, IP, User-Agent |
| `getGroup()`, `existGroup('admin')` | skupiny uživatele |
| `setLanguage("EN")` | přepnutí jazyka (jen jazyk z `http.languages`) |
| `setOpts($data, "klic")`, `getOpts("klic", undef, $default)`, `delOpts("klic")` | data uživatele mezi requesty (opts) |
| `saveUploadFile($param, $home, $path, $rewrite, \%opts)` | uloží nahrané soubory s omezením typu, velikosti a počtu; vrací `($error, @soubory)` ([13 §2](13-cookbook.md#2-upload-souboru)) |

> **`$USER` jako služba účtu.** Když stránka injektuje `Service_UserAccount` do `$USER`, volání neznámých metod
> jde přes `Services::Session` na `Libs::User`. Metody `getParam`, `getSid`, `addGroup` fungují beze změny, ale
> `getValue` má v `Services::Session` jinou signaturu (`getValue($klic, $default)` = sloupec session), takže
> `$USER->getValue("language", undef, "CZE")` vrátí `undef`. Jazyk uživatele zjišťuj metodou vlastní služby
> (např. `getLanguage()`, viz [11](11-uzivatele-a-prava.md)) nebo ve službách přes `Libs::User` (`$USER` ve službě
> je vždy `Libs::User`).

Parametr `ajax_request=1` posílá klient `pwe.js` u každého AJAX volání — podle něj stránka
pozná, zda má odpovědět celou stránkou, nebo AJAX odpovědí:

```perl
if ($USER->getParam("ajax_request", 0, undef)) {
    $WEB->printHttpHeader('type' => 'ajax');
    $WEB->printAjaxLayout(ajax_id => ['tabulka'], ajax_tmpl => ['Pages/X/table.html'], ajax_data => {table => $table});
} else {
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(html_main => "Pages/X/main.html", table => $table);
}
```

## Stránka bez vzhledu (API, cron, callbacky)

Stránka nemusí mít žádný injektor `Site_X`: `$WEB` pak zůstává `Libs::Web` z konstruktoru a stránka
odpovídá přímo. Kostru takové stránky vytvoří generátor s volbou `--site none`:

```bash
make module TYPE=page WEB=mujweb.web NAME=cron ARGS='--site none --services Email'
```

Stránka pak nemá injektor `Site_*` ani šablony `main.html` a `msg.html` (jen modul a `rb*.tmpl`
bez titulku), blok `KOMODO` má `$WEB = new Libs::Web`, akce `default` odpoví prostým textem `OK`
a metoda `error` vrací 400. Akci s vlastní odpovědí napiš takto:

```perl
sub mail {
    my $self = shift;
    # tajny klic z konfigurace, porovnani v konstantnim case (prazdny klic nikdy nesouhlasi)
    return 401 unless ($VALIDATE->secure_compare($USER->getParam("key", 0, ""), $CONF->getValue("web", "cron_key", "")));
    my $n = $EMAIL->sendAllEmail();
    $WEB->printHttpHeader('type' => 'plain');
    print "OK\n";
    return;
}
```

Hodí se pro cron akce, JSON API (`$WEB->printJson`, atribut [`json`](#json--tělo-requestu-a-chybové-odpovědi-ve-formátu-json))
a návratové URL externích systémů. Volá-li takovou
akci cizí systém metodou POST, token session nemá: v `new()` jí nastav `$self->{'csrf'}->{'mail'} = 0`
a chraň ji tajným klíčem z konfigurace (`$VALIDATE->secure_compare`), IP adresou nebo podpisem (platební
brána).

## Blok `KOMODO`

```perl
# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
    require Libs::Config; require Libs::Log; require Libs::Validate; require Libs::MyDBI;
    require Libs::Entities; require Libs::User; require Sites::Default::Default;
    require Services::Tasks::Tasks;
    $CONF = new Libs::Config; $LOG = new Libs::Log; $VALIDATE = new Libs::Validate; $DBI = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities; $USER = new Libs::User; $WEB = new Sites::Default::Default;
    $TASKS = new Services::Tasks::Tasks;
}
```

Mrtvý kód (první příkaz je `return`), který IDE pomůže rozpoznat typy globálních proměnných
a napovídat metody. Je součástí konvence — každý modul ho má, nikdo ho nevolá. Je to zároveň
**jediné místo**, kde se v modulu webu smí objevit `require Libs::…`; závislosti jinak
předává engine. Třídy v něm odpovídají proměnným: `$DBI` je `Libs::MyDBI` (moduly webů psané pro
starší verze tu mívají `Libs::DBI`, která neexistuje — blok se nikdy nevykoná, takže to nevadí, IDE
ale typ nepozná; sdílené moduly enginu jsou od 3.0.0 opravené),
`$WEB` vzhled z injektoru `Site_*` (bez něj `Libs::Web`) a každá služba svou třídu.

## Soubory stránky

| Soubor | Účel |
| --- | --- |
| `Pages/X/X.pm` | modul |
| `Pages/X/main.html` | tělo stránky (vkládá se do layoutu vzhledu přes `html_main`) |
| `Pages/X/msg.html` | šablona flash zpráv: `[% PROCESS templates/resource_bundle.tmpl %]` + `[% INCLUDE templates/messenger.html %]` |
| `Pages/X/*.html` | další fragmenty (formulář, tabulka, řádek) — `INCLUDE` z `main.html` nebo render přes `genTmpl`/`ajax_tmpl` |
| `Pages/X/rb.tmpl`, `rb_<LANG>.tmpl` | texty stránky a klíče chyb `rb.msg.<klíč>` |

Kostru vytvoří `make module TYPE=page WEB=<web> NAME=X ARGS='--site Default --services A,B'`
(šablona `PWE/tools/templates/page.tmpl`), nebo ji založ ručně podle [kostry](#kostra) výše. Stránka
[bez vzhledu](#stránka-bez-vzhledu-api-cron-callbacky) (`--site none`) šablony `main.html` a `msg.html`
nemá.

## Životní cyklus stránky

```
new()                    jednou při startu procesu (a znovu při reloadu po pádu)
Site_X / Service_X       po každém new() (injektáž)
autostart()              při startu procesu a po reloadu po pádu (pokud existuje)
── každý request ──
internal, method         akce jen pro engine (404), metoda HTTP (405)
accessFunc               práva (401 host, 403 přihlášený)
csrf                     token (403)
checkInputData           replace → defined → validate → rules → exist → unique
<akce>() | error($err)   tvoje metoda; tiskne přes $WEB nebo vrací status kód
```

Po změně `.pm` souboru je nutný restart FastCGI procesů (`make restart`); šablony a `rb*.tmpl`
se načítají při requestu.
