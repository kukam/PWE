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
<a [% INCLUDE templates/href.tmpl href=detail ajaxhtml=1 dst="$('#detail')" %]>…</a>
```

Adresa se šabloně předává **neescapovaná** (escapuje ji sama a `pwe.js` ji čte z atributu
`data-pwe-href`).

Odkazy posílají **GET** — hodí se pro čtení (detail, řazení, stránkování). Akci, která mění data,
neposílej odkazem: použij malý formulář odesílaný metodou POST přes `AjaxFormAppender` (viz
[Formuláře](#formuláře) a přepínač stavu ve vzorovém webu
`webapps/example-db.web/Pages/dbTableExamples/activebtn.html`) a akci omez atributem
`$self->{'method'}->{<akce>} = ['POST'];` — GET pak skončí kódem 405
([04 — Stránky](04-stranky.md#method--povolené-metody-http)). Parametry, které odkaz nese (`id`),
ověř pravidly (`rules`) — do odpovědi se vracejí jako id elementů.

| Funkce | Backend | Co udělá |
| --- | --- | --- |
| `replaceHTML(url, src)` | JSON `REPLACE` | nahradí obsah elementů podle ID, obslouží messenger |
| `replaceHTMLSimple(url, src, dst)` | HTML fragment | vloží odpověď do `dst` |

`src` je jQuery element, na kterém se zobrazí indikátor průběhu (typicky `$(this)`; musí mít
`id`, jinak se indikátor nezobrazí).

### Formuláře

```html
<script>$(function() { AjaxFormAppender($("#task-form")); });</script>
<form id="task-form" action="[% script_name %]?page=ukoly&func=add" method="POST">
  <input type="hidden" name="page" value="ukoly" />
  <input type="hidden" name="func" value="add" />
  [% INCLUDE templates/csrf.html %]
  …
  <input type="submit" class="btn btn-primary" name="save" value="[% rb.form_submit %]" />
</form>
```

`AjaxFormAppender` zachytí `submit`, přidá `ajax_request=1` a jméno/hodnotu stisknutého
tlačítka, zvolí kódování podle `enctype` (`multipart/form-data` pro upload — vždy POST,
`text/plain`, jinak `application/x-www-form-urlencoded`), ukazuje procenta uploadu a po úspěchu
formulář vynuluje. Odpověď zpracuje jako `replaceHTML`, včetně rolování: na `#messenger` odroluje
jen tehdy, když odpověď obsahuje položku `messenger` bez `disable_scrolltomessenger` — formulář
„Do košíku“ u karty dole na stránce tak s `setMessenger(..., disable_scrolltomessenger => 1)`
uživatele neodhodí na začátek stránky (do 2.2.0 klient po úspěchu roloval vždy). Chyby
validace (400) se zobrazí v `#messenger`. Formulář musí mít `id` a odesílací tlačítko musí být
`<input type="submit" name=… value=…>` — jméno a hodnotu stisknutého tlačítka bere klient z
`input[type=submit]:focus`, `<button type="submit">` nepozná (do dat přidá `undefined=undefined`).
Na stránce s mnoha formuláři (karty produktů) musí mít každý unikátní `id` a vlastní volání
`AjaxFormAppender`.

### CSRF token

`pwe.js` přidává ke **každému AJAX requestu na vlastní web** hlavičku `X-CSRF-Token` s tokenem session
a formulářům odesílaným přes `AjaxFormAppender` navíc pole `csrf_token`, pokud ho formulář nemá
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

## Typy HTTP hlaviček

`printHttpHeader(type => …, %volby)` sestaví hlavičky odpovědi přímo v `Libs::Web` (šablony
`templates/HttpHeader*.tmpl` engine od verze 3.0.0 nemá). Ke každé odpovědi přidá bezpečnostní hlavičky
z `http.security_headers` a — kromě typů určených do cache — session cookie
([11 — Uživatelé a práva](11-uzivatele-a-prava.md#session-cookie)).

| `type` | Obsah |
| --- | --- |
| (bez typu) | `text/html; charset=UTF-8`, bez cache |
| `plain` | `text/plain; charset=UTF-8` |
| `ajax` | tělo je JSON pro `pwe.js`; `Content-Type` z `http.ajax_content_type`, výchozí `text/xml; charset=UTF-8` (kvůli starším kopiím `pwe.js`; aktuální klient pozná `REPLACE` i podle `application/json`) |
| `json` | `application/json; charset=UTF-8` — vlastní JSON API |
| `ajax_redirect` + `redirect_link` | hlavička `AjaxRedirect: <url>` pro `pwe.js` |
| `redirect` + `redirect_link` | `Location`, stav **302** (volba `status => 301\|302\|303\|307\|308`); raději `$WEB->redirect`, který kontroluje cíl |
| `css` | `text/css`, cache 2 dny, bez cookie |
| `js` | `text/javascript; charset=UTF-8`, cache 2 dny, bez cookie |
| `svg_xml` | obrázek SVG |
| `font` + `font => 'woff2'` | `font/<typ>` (výchozí `woff2`), bez cookie |
| `image` + `image => 'png'` | `image/<typ>`, cache 7 dní, bez cookie |
| `static` + `content_type` | libovolný `Content-Type`, cache 7 dní, bez cookie (statika) |
| `file` + `filename` | `application/octet-stream`, `Content-disposition: attachment` s názvem souboru (i s diakritikou, RFC 6266), `Cache-Control: private` |
| `csvdown` [+ `csv_filename`] | `text/csv; charset=UTF-8`, příloha (výchozí `download.csv`) |
| `400`, `401`, `404`, `500` | `Status: <kód>`, HTML |
| `error` + `status` | HTML s libovolným stavem (tři číslice, jinak 500) |

Volby platné pro každý typ:

| Volba | Význam |
| --- | --- |
| `status => 304` | stavový kód odpovědi (tři číslice) |
| `headers => {'X-Robots-Tag' => 'noindex', …}` | další hlavičky; stejnojmenná hlavička enginu se přepíše, hodnota `undef` ji odebere |
| `cache => 'no-store'` nebo `cache => 3600` | zákaz cache, nebo doba cache v sekundách |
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

## Ukázky v enginu

Stránky `ajaxExamples` (odkazy, náhrada více elementů, redirect, chyby) a `formExamples`
(AJAX formulář s uploadem) si web zapne přes `core_pages => [..., "ajaxExamples", "formExamples"]`
(`make new WEB=<web> ARGS=--examples`) a prohlédne na `?page=ajaxExamples&func=default`.
