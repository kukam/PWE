# 10 — AJAX

PWE má lehkou AJAX vrstvu bez frameworku: server vrátí buď **HTML fragment**, nebo **JSON
s instrukcemi „nahraď obsah elementu #ID tímto HTML“**, klient (`PWE/assets/javascript/pwe.js`,
závisí na jQuery 4 a `ajaxprogress.js`) odpověď aplikuje, zobrazí messenger a zvládne
přesměrování i chyby.

## Princip

1. Klient přidá k requestu parametr `ajax_request=1` (dělají to funkce `pwe.js` samy).
2. Stránka podle `$USER->getParam("ajax_request", 0, undef)` odpoví AJAX hlavičkou a obsahem
   místo celé stránky.
3. Klient podle `Content-Type` a hlaviček odpověď zpracuje.

## Serverová strana

### JSON `REPLACE` (doporučený způsob)

```perl
$WEB->printHttpHeader('type' => 'ajax');                 # Content-Type: text/xml (historicky; tělo je JSON) — lze změnit klíčem http.ajax_content_type
$WEB->printAjaxLayout(
    ajax_id   => ['tasks-list', 'stats'],                # cílové elementy (#tasks-list, #stats)
    ajax_tmpl => ['Pages/ukoly/table.html', 'Pages/ukoly/stats.html'],   # šablona pro každý z nich…
    ajax_data => [{table => $table}, {stats => $stats}], # …a její data (jeden hash = pro všechny)
);
# nebo hotové HTML:
$WEB->printAjaxLayout(ajax_id => ['box'], ajax_html => ['<b>hotovo</b>']);
# nebo jen messenger (bez změny obsahu):
$WEB->printAjaxLayout();
```

Výstup je `{"REPLACE":[{"ID":"tasks-list","HTML":"…"},{"ID":"messenger","HTML":"…"}]}`; volání bez obsahu
a bez messengeru vrací `{"REPLACE":[]}`. Pořadí klíčů `ID` a `HTML` uvnitř položky není stálé (pořadí
položek ano) — v testech odpověď parsuj jako JSON, neporovnávej ji jako text. Volání přijme buď `ajax_tmpl`
(+ `ajax_data`), nebo `ajax_html`, ne obojí; výchozí proměnné vzhledu (`account`, …) se doplňují jen
do `ajax_tmpl` fragmentů.
Messenger nastavený přes `setMessenger` vzhled přidá automaticky pod ID `messenger`; když
v odpovědi není, klient `#messenger` vyprázdní. Vzhled do `ajax_data` doplní své výchozí
proměnné (`getDefaultTemplateValues`), takže fragment má k dispozici `account` a další hodnoty vzhledu
stejně jako celá stránka (automatické proměnné enginu jako `group` má každá šablona). **Texty `rb` se
takto nepředávají**: šablona fragmentu si je musí načíst sama prvním řádkem
`[% PROCESS templates/resource_bundle.tmpl %]`, jinak v ní budou po AJAX překreslení chybět. Hodnoty
z databáze a z requestu tiskni i ve fragmentu přes `| html`.

### HTML fragment

```perl
sub detail {
    my $self = shift;
    $WEB->printHttpHeader();                              # běžná HTML hlavička
    print $WEB->genTmpl("Pages/ukoly/detail.html", task => $TASKS->getTask($USER->getParam('id', 0, 0)));
}
```

Klient (`replaceHTMLSimple`) vloží odpověď do zadaného elementu.

### Přesměrování z AJAXu

```perl
$WEB->setMessenger("Pages/ukoly/msg.html", msg_allright => ['ok_saved']);
return $WEB->redirect($WEB->url(page => 'ukoly', func => 'default'));
```

`$WEB->redirect` pozná AJAX request (`ajax_request`) a místo `Location` pošle hlavičku `AjaxRedirect`;
klient provede `window.location`, messenger se zobrazí na cílové stránce. Jedna akce tak obslouží
klasický i AJAX formulář. Cíl musí být místní ([04 — Stránky](04-stranky.md#přesměrování)). Starší zápis
`printHttpHeader('type' => 'ajax_redirect', 'redirect_link' => …)` funguje dál.

### Chyby

Chybová metoda vrátí status kód; engine vykreslí chybovou stránku a klient z ní vyjme
`#messenger-body` do `#messenger`:

```perl
sub error {
    my ($self, $error) = @_;
    $WEB->setMessenger("Pages/ukoly/msg.html", msg_error => $error);
    return 400 if ($USER->getParam("ajax_request", 0, undef));   # libovolný kód 400–599
    $self->default();
}
```

Totéž se stane při každé chybové odpovědi enginu: 401 a 403 (práva), 403 (chybějící nebo neplatný
token CSRF), 404, 405 (nepovolená metoda), 413 (velký upload) a 500 (pád). Když chybová stránka
`#messenger-body` neobsahuje, klient vypíše do `#messenger` text `Error <kód>`.

### Jedna akce pro AJAX i klasický request

```perl
sub add {
    my $self = shift;
    my $id = $TASKS->addTask(title => $USER->getParam("title", 0, ""));
    $WEB->setMessenger("Pages/ukoly/msg.html", $id ? (msg_allright => ['ok_added']) : (msg_error => ['error_db']));
    $self->default();                      # default() sám rozliší ajax_request a vrátí buď JSON s tabulkou, nebo celou stránku
}
```

Tento vzor (změna → `default()`) drží jednu cestu renderu pro formulář, odkazy v tabulce
i klasický reload.

## Klientská strana (`pwe.js`)

Načtení (v `layout_header.html`): jQuery → Bootstrap bundle → `ajaxprogress.js` → `pwe.js`.

### Odkazy

Generuje je `templates/href.tmpl` ([06 — Šablony](06-sablony-a-i18n.md#odkazy-a-tlačítka-templateshreftmpl)):

```
[% SET seznam = pwe.url(page='ukoly', func='default', filtr='hotove') %]
[% SET detail = pwe.url(page='ukoly', func='detail', id=t.id) %]
<a [% INCLUDE templates/href.tmpl href=seznam ajaxjson=1 %]>…</a>
<a [% INCLUDE templates/href.tmpl href=detail ajaxhtml=1 dst="#detail" %]>…</a>
```

Adresa se šabloně předává **neescapovaná** (escapuje ji sama a `pwe.js` ji čte z atributu
`data-pwe-href`). `src` (prvek s indikátorem průběhu) a `dst` (cíl odpovědi) jsou selektory CSS.

Odkazy posílají **GET** — hodí se pro čtení (detail, řazení, stránkování). Akci, která mění data,
neposílej odkazem: použij malý formulář odesílaný metodou POST s atributem `data-pwe-ajaxform` (viz
[Formuláře](#formuláře) a přepínač stavu úkolu v [tutoriálu](12-tutorial-ukolnicek.md)) a akci omez atributem
`$self->{'method'}->{<akce>} = ['POST'];` — GET pak skončí kódem 405
([04 — Stránky](04-stranky.md#method--povolené-metody-http)). Parametry, které odkaz nese (`id`),
ověř pravidly (`rules`) — do odpovědi se vracejí jako id elementů.

| Funkce | Backend | Co udělá |
| --- | --- | --- |
| `replaceHTML(url, src)` | JSON `REPLACE` | nahradí obsah elementů podle ID, obslouží messenger |
| `replaceHTMLSimple(url, src, dst)` | HTML fragment | vloží odpověď do `dst` |

`src` je jQuery element, na kterém se zobrazí indikátor průběhu (typicky odkaz sám; musí mít
`id`, jinak se indikátor nezobrazí). Funkce volá `pwe.js` sám podle atributů odkazu; z vlastního
souboru skriptu je lze volat přímo.

### Atributy `data-pwe-*`

Stránka nepotřebuje žádný skript ani atribut `onclick` — `pwe.js` obsluhuje tyto atributy (i na
prvcích, které do stránky vložila až odpověď AJAXu):

| Atribut | Kde | Co udělá |
| --- | --- | --- |
| `data-pwe-ajax="json"` | odkaz, tlačítko | kliknutí zavolá `replaceHTML` s adresou z `data-pwe-href` (bez něj z `href`) |
| `data-pwe-ajax="html"` | odkaz, tlačítko | kliknutí zavolá `replaceHTMLSimple`; odpověď vloží do prvku z `data-pwe-dst` |
| `data-pwe-src="#prvek"`, `data-pwe-dst="#cil"` | u `data-pwe-ajax` | selektor CSS prvku s indikátorem průběhu, resp. cíle odpovědi; `none` = žádný prvek, bez atributu odkaz sám |
| `data-pwe-ajaxform` | `<form>` | formulář se odešle AJAXem ([Formuláře](#formuláře)) |
| `data-pwe-confirm="text"` | odkaz, tlačítko, `<form>` | před kliknutím, resp. odesláním se zeptá (`confirm`); po odmítnutí se neprovede nic, ani AJAX |
| `data-pwe-autosubmit` | pole formuláře (`<select>`, `<input>`) | změna hodnoty odešle formulář — s `data-pwe-ajaxform` AJAXem |

Odkazům atributy píše `templates/href.tmpl`, ostatní se píšou do šablony ručně; text dotazu escapuj
`| html`:

```html
<form action="[% script_name | html %]" method="POST" data-pwe-confirm="[% rb.confirm_remove | html %]">…</form>
<select name="filtr" class="form-select" data-pwe-autosubmit>…</select>
```

Na webu, jehož politika `http.csp` skript ve stránce dovoluje (nebo žádnou nemá), dává `href.tmpl`
odkazu bez `src` a `dst` atribut `onclick` se stejným chováním
([06](06-sablony-a-i18n.md#odkazy-a-tlačítka-templateshreftmpl)).

**Skript uvnitř odpovědi AJAXu** prohlížeč s politikou generátoru nespustí. Po vložení odpovědi do
prvku na něm `pwe.js` vyvolá událost `pwe:content` (probublá na dokument) — vlastní prvky v odpovědi
oživ v souboru skriptu webu:

```js
document.addEventListener('pwe:content', function (e) { $(e.target).find('.datum').each(mujKalendar); });
```

### Formuláře

```html
<form id="task-form" action="[% script_name %]?page=ukoly&func=add" method="POST" data-pwe-ajaxform>
  <input type="hidden" name="page" value="ukoly" />
  <input type="hidden" name="func" value="add" />
  [% INCLUDE templates/csrf.html %]
  …
  <input type="submit" class="btn btn-primary" name="save" value="[% rb.form_submit %]" />
</form>
```

`pwe.js` zachytí `submit` formuláře s atributem `data-pwe-ajaxform`, přidá `ajax_request=1` a jméno/hodnotu
stisknutého tlačítka, zvolí kódování podle `enctype` (`multipart/form-data` pro upload — vždy POST,
`text/plain`, jinak `application/x-www-form-urlencoded`), ukazuje procenta uploadu a po úspěchu
formulář vynuluje. Odpověď zpracuje jako `replaceHTML`, včetně rolování: na `#messenger` odroluje
jen tehdy, když odpověď obsahuje položku `messenger` bez `disable_scrolltomessenger` — formulář
„Do košíku“ u karty dole na stránce tak s `setMessenger(..., disable_scrolltomessenger => 1)`
uživatele neodhodí na začátek stránky (do 2.2.0 klient po úspěchu roloval vždy). Chyby
validace (400) se zobrazí v `#messenger`. Formulář musí mít `id` (indikátor průběhu); na stránce
s mnoha formuláři (karty produktů) má každý unikátní. Jméno a hodnotu tlačítka, kterým byl formulář
odeslán (`<input type="submit">` i `<button type="submit">` s atributem `name`), klient přidá k datům;
tlačítko bez `name` a odeslání klávesou Enter nepřidá nic. Funkce `AjaxFormAppender($("#task-form"))`
udělá totéž pro formulář bez atributu — volá se ze souboru skriptu webu.

### CSRF token

`pwe.js` přidává ke **každému AJAX requestu na vlastní web** hlavičku `X-CSRF-Token` s tokenem session
a formulářům odesílaným AJAXem (`data-pwe-ajaxform`) navíc pole `csrf_token`, pokud ho formulář nemá
(u běžného kódování jen při jiné metodě než GET). Token čte ze značky
`<meta name="csrf-token" content="…">` — do `<head>` ji vkládá `[% INCLUDE templates/meta.html %]`
v layoutu —, a když v dokumentu není, z prvního pole `csrf_token` na stránce
(`[% INCLUDE templates/csrf.html %]`). Na cizí adresy token neposílá a do adres odkazů ho nepíše.

Engine token kontroluje podle `http.csrf_check` a atributu `csrf` akce
([04 — Stránky](04-stranky.md#csrf--kontrola-tokenu-proti-csrf)); neplatný token = odpověď 403 s textem
`rb.msg.error_csrf` v messengeru. Vlastní volání `$.ajax` nebo `fetch` musí hlavičku přidat sama:

```js
$.ajax({ url: adresa, method: 'POST', data: data, headers: { 'X-CSRF-Token': pweCsrfToken() } });
```

Layout bez `templates/meta.html` a stránka bez formuláře s polem `csrf_token` token nemá — AJAX POST
z ní skončí kódem 403.

### Co klient dělá s odpovědí

| Odpověď | Chování |
| --- | --- |
| `Content-Type: text/html` | vloží tělo do cílového elementu |
| JSON `{"REPLACE":[…]}` | pro každou položku `$("#ID").html(HTML)`; bez položky `messenger` vyprázdní `#messenger`, s ní odroluje na messenger (pokud šablona neobsahuje `#disablescrolltomessenger` — `setMessenger(..., disable_scrolltomessenger => 1)`) |
| hlavička `AjaxRedirect` | `window.location.href = …` |
| chybový status (400, 401, 403, 404, 405, 413, 500, …) | z HTML chybové stránky vyjme `#messenger-body` do `#messenger`, odroluje; bez něj vypíše `Error <kód>` |
| status 0 | „Broken Pipe error“ v `#messenger` |

Stránka proto má mít prázdný `<div id="messenger"></div>` (layout vygenerovaného vzhledu ho má).
Ve vývojovém režimu klient navíc zapisuje odpověď do `#DATA_DUMPER` (modal DataDump).

## JSON API

Vedle protokolu `REPLACE` pro `pwe.js` umí stránka obyčejné JSON API — pro vlastní JavaScript, mobilní
aplikaci nebo jiný systém. Akce s atributem `json` přijímá tělo `application/json`, jeho klíče validuje
jako parametry a chyby vrací jako JSON; odpověď posílá `$WEB->printJson`:

```perl
# new()
$self->{'func'}->{'pridat'}   = [];
$self->{'method'}->{'pridat'} = ['POST'];
$self->{'json'}->{'pridat'}   = 1;
$self->{'defined'}->{'pridat'} = { parameters => ['title'] };
$self->{'rules'}->{'pridat'}->{'title'} = [ ['is_regx', 'error_title', 'parameter', '\A.{1,128}\z'] ];

sub pridat {
    my $self = shift;
    my $body = $USER->getJsonBody();                       # cele telo, i vnorena data
    my $id   = $TASKS->add($USER->getParam('title', 0, ''), $body->{'tags'} || []);
    $DBI->commit('db1');
    return $WEB->printJson({ id => 0 + $id, title => $USER->getParam('title', 0, '') }, status => 201);
}
```

```js
const res = await fetch('/pwe.fcgi?page=ukoly&func=pridat', {
  method: 'POST',
  headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': document.querySelector('meta[name="csrf-token"]').content },
  body: JSON.stringify({ title: 'Koupit mléko', tags: ['domov'] })
});
const data = await res.json();          // 201: { id: 7, title: "…" }   400: { error: { fields: { title: ["error_title"] } } }
```

- **Čísla a logické hodnoty.** Hodnoty z requestu a z databáze jsou řetězce, v JSON tedy `"7"`. Číslo
  bez uvozovek dá početní operace (`0 + $id`), `true` a `false` odkazy `\1` a `\0`, `null` hodnota `undef`.
- **Kódování.** Řetězce předávej tak, jak je engine drží (bajty UTF-8 z requestu, databáze a `rb`);
  výstup je vždy platné UTF-8.
- **Token proti CSRF** posílej hlavičkou `X-CSRF-Token`. Ve stránce je v `<meta name="csrf-token">`
  (vkládá ho `templates/meta.html`), v šabloně v proměnné `csrf_token`. `GET` token nepotřebuje.
- **Chyby** mají vždy tvar `{ "error": { "status": …, "message": …, "reason": …, "fields": {…} } }`
  ([04](04-stranky.md#json--tělo-requestu-a-chybové-odpovědi-ve-formátu-json)); vlastní chybu pošli
  `return $WEB->printJson({ error => { … } }, status => 409);` nebo vrať jen kód (`return 409;` dá
  `"message": "Conflict"`).
- **Atribut `error`** akce `json` mít nemusí: chyba validace je odpověď 400 s chybami podle parametru
  (`fields`) a engine na chybějící `error` při startu neupozorňuje.
- **Volání z jiné adresy** (jiný host nebo port) povolí atribut `cors`
  ([04](04-stranky.md#cors--odpověď-pro-skript-z-jiné-adresy)).
- **Metody `PUT`, `PATCH`, `DELETE`** musí být v `http.allowed_methods` (generátor zapisuje jen `GET`,
  `HEAD`, `POST`, `OPTIONS`) a v atributu `method` akce.

## Typy HTTP hlaviček

`printHttpHeader(type => …, %volby)` sestaví hlavičky odpovědi přímo v `Libs::Web` (šablony
`templates/HttpHeader*.tmpl` engine od verze 3.0.0 nemá). Ke každé odpovědi přidá bezpečnostní hlavičky
z `http.security_headers`, `Content-Security-Policy` z `http.csp`, přes HTTPS `Strict-Transport-Security`
z `http.hsts` a — kromě typů určených do cache — session cookie
([11 — Uživatelé a práva](11-uzivatele-a-prava.md#session-cookie)).

| `type` | Obsah |
| --- | --- |
| (bez typu) | `text/html; charset=UTF-8`, bez cache |
| `plain` | `text/plain; charset=UTF-8` |
| `ajax` | tělo je JSON pro `pwe.js`; `Content-Type` z `http.ajax_content_type`, výchozí `text/xml; charset=UTF-8` (kvůli starším kopiím `pwe.js`; aktuální klient pozná `REPLACE` i podle `application/json`) |
| `json` | `application/json; charset=UTF-8` — vlastní JSON API; hlavičku i tělo najednou pošle `$WEB->printJson` |
| `ajax_redirect` + `redirect_link` | hlavička `AjaxRedirect: <url>` pro `pwe.js` |
| `redirect` + `redirect_link` | `Location`, stav **302** (volba `status => 301\|302\|303\|307\|308`); raději `$WEB->redirect`, který kontroluje cíl |
| `css` | `text/css`, cache 2 dny, bez cookie |
| `js` | `text/javascript; charset=UTF-8`, cache 2 dny, bez cookie |
| `svg_xml` | obrázek SVG |
| `font` + `font => 'woff2'` | `font/<typ>` (výchozí `woff2`), bez cookie |
| `image` + `image => 'png'` | `image/<typ>`, cache 7 dní, bez cookie |
| `static` + `content_type` | libovolný `Content-Type`, cache 7 dní, bez cookie (statika) |
| `file` + `filename` | `application/octet-stream`, `Content-disposition: attachment` s názvem souboru (i s diakritikou, RFC 6266), `Cache-Control: private`. Soubor i s tělem, typem obsahu a rozsahy pošle `$WEB->sendFile` / `sendData` |
| `csvdown` [+ `csv_filename`] | `text/csv; charset=UTF-8`, příloha (výchozí `download.csv`) |
| `400`, `401`, `404`, `500` | `Status: <kód>`, HTML |
| `error` + `status` | HTML s libovolným stavem (tři číslice, jinak 500) |

Volby platné pro každý typ:

| Volba | Význam |
| --- | --- |
| `status => 304` | stavový kód odpovědi (tři číslice) |
| `headers => {'X-Robots-Tag' => 'noindex', …}` | další hlavičky; stejnojmenná hlavička enginu se přepíše, hodnota `undef` ji odebere |
| `cache => 'no-store'`, `cache => 3600` nebo `cache => 'private'` | zákaz cache; doba veřejné cache v sekundách; `private` = jen prohlížeč uživatele a před použitím ověřit u serveru |
| `etag => $verze`, `last_modified => $epocha` | hlavičky `ETag` a `Last-Modified` pro [podmíněný request](#podmíněný-request) |
| `cookie => 0` | odpověď bez session cookie |
| `log_output => 1` | zapíše hlavičky do logu |

```perl
$WEB->printHttpHeader('type' => 'json', 'status' => 201, 'headers' => {'Location' => $WEB->absUrl(page => 'api', func => 'item', id => $id)});
```

Hodnoty hlaviček engine ořízne na prvním řídicím znaku (CR/LF) — hodnota z requestu tak do odpovědi
nevloží další hlavičku. Neznámý typ nebo chybějící povinný argument (`image`, `filename`,
`content_type`) pošle HTML hlavičku a zapíše chybu do logu. Hlavičky proto netiskni ručně
(`print "Content-Type: …\n\n"`) — přišel bys o cookie i bezpečnostní hlavičky; pro netypický obsah je
`type => 'static'` s vlastním `content_type` a volbami výše. Web s vlastní šablonou
`templates/HttpHeader<Typ>.tmpl` ji může mít dál ([06 — Šablony](06-sablony-a-i18n.md#pomocné-šablony-enginu)).

### Podmíněný request

Prohlížeč, který má odpověď z dřívějška, se ptá, jestli se změnila (`If-None-Match` s hodnotou `ETag`,
`If-Modified-Since` s časem). Když ne, stačí mu **304** bez těla — akce nemusí stránku znovu skládat:

```perl
my %v = (etag => "clanek-$id-$zmeneno", last_modified => $zmeneno, cache => 'private');
return if ($WEB->notModified(%v));        # klient ma platnou kopii: 304, konec
$WEB->printHttpHeader(%v);                # jinak hlavicky s validatory a obsah
$WEB->printHtmlHeader();
$WEB->printHtmlLayout(html_main => "Pages/clanek/main.html", clanek => $clanek);
```

`etag` je libovolný řetězec, který se změní se změnou obsahu (čas úpravy, číslo verze, md5); engine ho
obalí uvozovkami, jiný řetězec než tisknutelné ASCII nahradí jeho md5. `notModified` odpovídá jen na
`GET` a `HEAD`; `If-None-Match` má přednost před `If-Modified-Since`. Obsah závislý na přihlášení
posílej s `cache => 'private'` a do `etag` zahrň i to, podle čeho se liší (jazyk, uživatel).
`$WEB->sendFile` a `sendData` podmíněný request i rozsahy (`Range`) obsluhují samy.

## Ukázky

Úplná stránka se vším z této kapitoly (odkazy s odpovědí JSON i HTML, formulář odeslaný AJAXem,
`data-pwe-confirm`, `data-pwe-autosubmit`, akce s atributem `json`) je v
[Ukázkách 06 — AJAX](ukazky/06-ajax.md) včetně ověřených requestů.

Engine má navíc vlastní ukázkové stránky `ajaxExamples` (odkazy, náhrada více elementů, redirect, chyby)
a `formExamples` (AJAX formulář s uploadem). Web si je zapne přidáním do
`core_pages => [..., "ajaxExamples", "formExamples"]` a prohlédne na `?page=ajaxExamples&func=default`;
do provozu nepatří.
