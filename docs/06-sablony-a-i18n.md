# 06 — Šablony a texty (i18n)

Výstup se renderuje přes **Template Toolkit** (`[% … %]`). Šablony se adresují relativně
ke kořenům — engine je hledá nejdřív ve webu (`pwe.home`), pak v enginu (`pwe.core`, adresář `PWE/`):
`Pages/ukoly/main.html`, `Sites/Default/layout_body.html`, `templates/messenger.html`.
Implementace: `Libs::Web::genTmpl` / `genTemplateObject`.

Úplné stránky s ověřenými requesty: [Ukázky 03 — Šablony a texty](ukazky/03-sablony-a-texty.md),
[04 — Formátování a stránkování](ukazky/04-formatovani-a-strankovani.md) a
[07 — Zprávy uživateli](ukazky/07-zpravy-uzivateli.md).

## Typy šablon

| Přípona | Zacházení |
| --- | --- |
| `.html`, `.css`, `.js` | šablona ze souboru s ořezem bílých znaků (`PRE_CHOMP`, `POST_CHOMP`, `TRIM`) |
| `.tmpl` | „surová“ šablona bez ořezu — resource bundle, pomocné šablony |
| jiný řetězec | inline šablona: `$WEB->genTmpl("Ahoj [% name %]", name => "světe")` |

Za soubor se první argument považuje jen tehdy, když je to jedno slovo bez mezer a znaků `< > [ ]`
s příponou `.tmpl`, `.html`, `.css` nebo `.js`; vše ostatní je text inline šablony. Odkaz na skalár
(`$WEB->genTmpl(\$text, …)`) je inline šablona vždy. **Do prvního argumentu nikdy neskládej data od
uživatele** — text šablony je kód; hodnoty předávej jako proměnné (`name => $name`).

Volby Template Toolkitu řídí sekce `tmpl` v `web.conf` ([03](03-struktura-webu.md#sekce-tmpl--template-toolkit));
kompilované šablony se ukládají do `tmpl.croot` (`ramdisk/templates/`). `[% PERL %]` bloky povoluje
`tmpl.evalperl`; v inline šablonách je zvlášť řídí `tmpl.evalperl_inline` (generátor zapisuje `0` —
blok `[% PERL %]` v textu předaném `genTmpl` se pak nevykoná).

## Layout pipeline

Stránka volá tři metody a každá odpovídá jedné šabloně:

```
printHttpHeader()   →  (sestaví Libs::Web, bez šablony)      HTTP hlavičky (+ Set-Cookie, bezpečnostní hlavičky)
printHtmlHeader()   →  Sites/Default/layout_header.html      <!DOCTYPE html><html><head>…</head>
printHtmlLayout()   →  Sites/Default/layout_body.html        <body>…[% INCLUDE $html_main %]…</body></html>
```

Které layouty se použijí, určuje vzhled (`Sites/Default/Default.pm`, atributy `layout_header`,
`layout_body`); stránka je může přebít parametrem (`printHtmlLayout(layout_body => "…")`).
Bez vlastního vzhledu platí výchozí `templates/LayoutHeader.html` a `templates/LayoutBody.html`
enginu (holé, bez CSS).

Tělo stránky (`html_main`) je obyčejný fragment HTML; layout ho vloží na své místo. Všechny
klíče předané `printHtmlLayout(%tmpl)` jsou v šabloně proměnné (`table`, `stats`, …).

## Automatické proměnné

`genTmpl` doplní do **každé** šablony (včetně fragmentů renderovaných přes `genTmpl` a AJAX):

| Proměnná | Obsah |
| --- | --- |
| `script_name` | `pwe.fcgi` — používej v `action` a odkazech: `[% script_name %]?page=x&func=y`. S [hezkými adresami](04-stranky.md#hezké-adresy-httproutes) (`http.routes`) je od kořene serveru (`/pwe.fcgi`) |
| `idp` | id stránky ze `setIDP()` (aktivní menu, `rb.$idp.*`) |
| `script_page`, `script_func` | aktuální `page` a `func` |
| `parameters` | hash první hodnoty každého vstupního parametru (`parameters.email`) |
| `cookie_id`, `cookie_name`, `http_host_path` | session id a nastavení cookie |
| `group` | hash skupin uživatele (`[% IF group.admin %]`) |
| `use_language`, `languages`, `def_language` | jazyk uživatele, seznam jazyků, výchozí jazyk |
| `http_https`, `http_host`, `http_host_full`, `server_name`, `request_uri`, `http_referer`, `full_url` | URL kontext (`http_host` bez portu) |
| `name_page`, `conf_title`, `conf_keywords`, `conf_description` | z `http.name/title/keywords/description` |
| `conf_development` | `pwe.development` (podmíněný debug výstup) |
| `hostname`, `start_time`, `random_number` | jméno serveru (do veřejných stránek netiskni), čas startu webserveru (cache-busting statiky, viz níže), náhodné číslo z `/dev/urandom` |
| `rb_list` | seznam rb souborů pro `templates/resource_bundle.tmpl` |
| `messenger` | HTML flash zprávy (doplní `printHtmlLayout`) |
| `csrf_token` | token session proti CSRF (`$USER->csrfToken()`) — do formulářů ho vkládá `templates/csrf.html`, do `<head>` `templates/meta.html` |
| `consent` | souhlas návštěvníka s cookies: `consent.enabled`, `consent.decided` a pro každou kategorii z konfigurace `consent.<kategorie>` (`[% IF consent.analytics %]`) — [Souhlas s cookies](#souhlas-s-cookies-templatescookie_consenthtml) |
| `field_errors` | chyby validace tohoto requestu podle parametru: `{ email => ['error_email'] }` ([05](05-validace.md#chyby-podle-parametru)); v šabloně čti raději `pwe.field('email').errors` |
| `web_root` | cesta kořene webu na serveru s lomítkem na obou koncích (`/`, `/app/` — z `http.http_host_path`): předpona odkazů na soubory, která platí i z vnořené adresy: `href="[% web_root \| html %]static/css/site.css"` |
| `csp_strict`, `csp_strict_style` | 1 = politika `http.csp` nedovoluje skript, resp. styl napsaný přímo ve stránce (`$WEB->cspStrict()`; [11](11-uzivatele-a-prava.md#stránka-bez-vloženého-skriptu-a-stylu)) |
| `lang_code` | kód jazyka uživatele pro `<html lang="…">`: `CZE` → `cs`, `EN` → `en`, …; vlastní převod `http.lang_codes` |
| `meta` | metadata stránky ze `$WEB->setMeta(…)` (`meta.title`, `meta.description`, `meta.keywords`, `meta.canonical`, `meta.robots`, `meta.og`) |
| `pwe` | sestavení adres: `pwe.url(page='ukoly', func='detail', id=t.id)` (relativní; s `http.routes` hezká adresa od kořene serveru), `pwe.abs_url(page='ukoly')` (absolutní); texty: `pwe.plural(pocet, rb.kosik.polozky)` ([množné číslo](#množné-číslo)), `pwe.rb('msg.ok_saved', nazev = t.title)` ([text s hodnotami](#texty-s-hodnotami-a-texty-v-kódu-perlu)); stav pole formuláře: `pwe.field('email')` ([pole formuláře](#pole-formuláře-templatesform_fieldhtml)); `pwe.rb_load` je interní (volá ho `templates/resource_bundle.tmpl`) |

Posledních devět (`csrf_token`, `consent`, `field_errors`, `web_root`, `csp_strict`, `csp_strict_style`, `lang_code`, `meta`, `pwe`) engine doplní jen
tehdy, když volající proměnnou stejného jména nepředal sám.

Hodnoty odvozené z requestu jsou očištěné: `request_uri` a `http_referer` mají znaky `< > " ' \`,
mezeru a řídicí znaky zakódované procenty a z hlavičky `Host` se bere jen `host[:port]`. I tak je
tiskni přes `| html`.

Proměnná `title` **není** automatická — nastavuje ji stránka přes `printHtmlHeader(title => …)` a layout ji
musí escapovat (`<title>[% title | html %]</title>`), protože často nese název z databáze. Layouty
enginu berou titulek z `title`, jinak z `meta.title`.

`start_time` engine bere z proměnné requestu `APACHE_START_TIME`, kterou posílá webserver
(nginx: `fastcgi_param APACHE_START_TIME <hodnota>;` — dodaná konfigurace vývojového stacku posílá čas
startu nginx, [provozní stack](17-nasazeni.md#provozní-stack-docker-compose) verzi webu). Bez ní je to
čas startu procesu enginu: odkaz `static/css/site.css?v=[% start_time %]` se pak mění s každým
restartem a u webu s více procesy má každý proces jinou hodnotu, takže prohlížeč tentýž soubor
stahuje pod několika adresami. V provozu proto posílej jednu hodnotu, která se mění jen s nasazením.

**Template Toolkit nic neescapuje sám.** Každou hodnotu, která není pevný text šablony — hodnotu
z databáze, z requestu, z konfigurace — tiskni přes filtr podle místa, kam ji vkládáš
([Filtry](#filtry)), a to i ve fragmentech pro AJAX. Všechny filtry na jedné stránce ukazuje
[Ukázky 03 — Šablony a texty](ukazky/03-sablony-a-texty.md).

Vzhled k nim přidává své (`web_site`, `web_index`, `layout_body`, `css`), stránka
cokoli dalšího. Proměnnou `account` s přihlášeným účtem vzhled z generátoru nemá — doplníš ji ve vzhledu
podle [07 — Data pro menu a patičku](07-vzhled-site.md#data-pro-menu-a-patičku). Celý obsah proměnných šablony zobrazí ve vývojovém režimu modal **DataDump**
(`templates/DumpData.tmpl`, odkaz v menu vygenerovaného vzhledu).

## Filtry

| Kam hodnotu vkládáš | Filtr | Příklad |
| --- | --- | --- |
| text HTML | `html` (Template Toolkit) | `<td>[% t.title \| html %]</td>` |
| hodnota atributu | `html` nebo `attr` (navíc `'` a zpětný apostrof) | `<input value="[% hodnota \| attr %]">` |
| parametr v URL | `uri` (Template Toolkit) | `?q=[% q \| uri \| html %]` — nebo celá adresa přes `pwe.url(…)` |
| řetězcový literál JavaScriptu | `js` | `var nazev = '[% nazev \| js %]';` (bezpečné i v atributu `onclick` a uvnitř `<script>`; web s politikou generátoru skript ve stránce nespouští — hodnotu předej atributem `data-*` nebo datovým blokem JSON) |
| hodnota JavaScriptu (JSON) | `json` | `var nazev = [% nazev \| json %];` — řetězec včetně uvozovek; celá struktura vmetodou: `var polozky = [% polozky.json %];` |
| číslo podle jazyka | `number(mist)` | `[% pocet \| number %]` → `1 234 567` (CZE), `1,234,567` (EN); `[% hmotnost \| number(1) %]` |
| částka s měnou | `money(mena, mist)` | `[% cena \| money('CZK') %]` → `1 234,50 Kč` (CZE), `CZK 1,234.50` (EN) |
| datum a čas | `date(format)` | `[% t.created \| date %]` → `5. 3. 2026`; `date('datetime')`, `date('%d.%m.%Y')` |
| cena (starší zápis) | `niceprice(mist, oddelovac)` | `[% cena \| niceprice(2) %]` → `1 234.50`; `niceprice(0)` → `1 234,-` |

Filtry `js`, `json`, `attr`, `number`, `money`, `date`, `niceprice` a vmetodu `.json` přidává engine
(`Libs::Web`), `html` a `uri` jsou z Template Toolkitu. Filtry `number`, `money` a `date` popisuje oddíl
[Čísla, měna a datum podle jazyka](#čísla-měna-a-datum-podle-jazyka). Adresu s parametry sestavuj raději `pwe.url` než ručním skládáním:

```
<a href="[% pwe.url(page='ukoly', func='detail', id=t.id) | html %]">[% t.title | html %]</a>
```

`pwe.url` zakóduje názvy i hodnoty parametrů (pořadí `page`, `func`, ostatní abecedně; pole = opakovaný
parametr, `undef` se vynechá) a vrací adresu relativní ke skriptu; výsledek se do atributu tiskne přes
`| html`. `pwe.abs_url(…)` vrací totéž s kořenem webu (schéma a host z `http.base_url`, resp. z requestu)
— pro e-maily, kanonické adresy a RSS.

## Čísla, měna a datum podle jazyka

Filtry `number`, `money` a `date` (a metody `$WEB->formatNumber`, `formatMoney`, `formatDate` pro kód
v Perlu) formátují hodnotu podle **jazyka requestu**. Zvyklosti má engine vestavěné pro češtinu,
slovenštinu, angličtinu a němčinu; jiný jazyk dostane anglické a doplní se v `http.locale`.

| Zápis | CZE | EN | DE |
| --- | --- | --- | --- |
| `[% 1234.5 \| number(2) %]` | `1 234,50` | `1,234.50` | `1.234,50` |
| `[% 1234567 \| number %]` | `1 234 567` | `1,234,567` | `1.234.567` |
| `[% 1234.5 \| money('CZK') %]` | `1 234,50 Kč` | `CZK 1,234.50` | `1.234,50 CZK` |
| `[% 1234.5 \| money('EUR', 0) %]` | `1 235 €` | `€1,235` | `1.235 €` |
| `[% '2026-03-05 07:08:09' \| date %]` | `5. 3. 2026` | `5 March 2026` | `05.03.2026` |
| `[% '2026-03-05 07:08:09' \| date('datetime') %]` | `5. 3. 2026 07:08` | `5 March 2026 07:08` | `05.03.2026 07:08` |

- **`number(mist)`** — oddělovač tisíců a desetinných míst; bez počtu míst tolik, kolik hodnota má
  (nejvýš 6). Zaokrouhluje od poloviny nahoru v desítkové soustavě (`2.5` → `3`, `1.005` na dvě místa →
  `1,01`) a počítá s číslicemi, takže neztratí přesnost ani u `DECIMAL` z databáze. Mezera mezi tisíci
  je nedělitelná.
- **`money(mena, mist)`** — částka se symbolem měny (`CZK`, `EUR`, `USD`, `GBP`; jiný kód se připíše
  za částku). Bez měny platí `http.currency`, bez ní se vypíše jen číslo; desetinná místa výchozí 2.
- **`date(format)`** — hodnota je epocha (převádí se v časovém pásmu procesu), nebo `RRRR-MM-DD`
  a `RRRR-MM-DD HH:MM[:SS]` z databáze (vypíše se tak, jak je uložená, bez převodu pásma), nebo jen
  `HH:MM`. Formát `date` (výchozí), `datetime`, `time`, nebo vlastní vzor se značkami `%d %m %Y %y
  %H %M %S`, `%-d %-m %-H` (bez úvodní nuly), `%B` a `%b` (název měsíce a zkratka), `%%`.

Hodnotu, kterou převést nejde (prázdná, text, `0000-00-00`), vypíšou všechny tři filtry jako **prázdný
řetězec** — výstup obsahuje jen číslice, oddělovače a texty zvyklostí, ne vstupní hodnotu, takže je
bezpečný i bez `| html`.

V Perlu (předmět e-mailu, odpověď JSON, export):

```perl
my $cena  = $WEB->formatMoney($order->{'total'}, 'CZK');                  # jazyk requestu
my $datum = $WEB->formatDate($order->{'created'}, 'datetime', lang => $order->{'lang'});   # jazyk objednavky
my $pocet = $WEB->formatNumber($pocet, 0);
```

Zvyklosti jazyka mění `http.locale` — klíč je jazyk z `http.languages` (nebo jeho kód `cs`, `en`):

```perl
'http' => {
    'currency' => 'CZK',                                   # vychozi mena filtru money
    'locale'   => {
        'CZE' => { 'date' => '%d.%m.%Y', 'currency' => { 'CZK' => '%s,- Kč' } },
        'PL'  => { 'decimal' => ',', 'thousands' => ' ', 'date' => '%d.%m.%Y', 'datetime' => '%d.%m.%Y %H:%M',
                   'months' => ['stycznia', …12 názvů…], 'currency' => { 'PLN' => '%s zł' } },
    },
},
```

Klíče: `decimal`, `thousands` (prázdný řetězec = bez oddělovače), `date`, `datetime`, `time`,
`months` a `months_short` (pole 12 názvů), `currency` (`{ KÓD => vzor }`, `%s` = částka; vestavěné
měny zůstávají). Šablona `templates/niceprice.tmpl` a filtr `niceprice` fungují dál beze změny.

### Množné číslo

Tvary jsou pole v resource bundlu, `%d` je místo pro číslo:

```
[% SET rb.kosik.polozky = ["%d položka", "%d položky", "%d položek"] %]     rb.tmpl
[% SET rb.kosik.polozky = ["%d item", "%d items"] %]                        rb_EN.tmpl
```

```
[% pwe.plural(pocet, rb.kosik.polozky) | html %]        →  1 položka / 3 položky / 5 položek / 1,5 položky
```

Pořadí tvarů podle jazyka requestu: čeština a slovenština `1` / `2–4` (a desetinná čísla) / ostatní,
polština `1` / končí na 2–4 mimo 12–14 / ostatní, další jazyky `1` / ostatní. Chybí-li tvar, použije se
poslední; číslo se formátuje jako filtrem `number`. V Perlu `$WEB->plural($pocet, $WEB->rb('kosik.polozky'))`.

### Stránkování

`$WEB->paginate` spočítá stránkování libovolného seznamu a `templates/pagination.html` ho vykreslí
(Bootstrap 5):

```perl
my $pager = $WEB->paginate(total => $CATALOG->count(q => $q), per_page => 12, page => $USER->getParam('p', 0, 1));
my $items = $CATALOG->list(q => $q, limit => $pager->{'limit'}, offset => $pager->{'offset'});
$WEB->printHtmlLayout(html_main => "Pages/katalog/main.html", items => $items, pager => $pager, q => $q);
```

```
[% INCLUDE templates/pagination.html pager = pager  args = { page => 'katalog', q => q } %]
```

| Klíč výsledku | Obsah |
| --- | --- |
| `page`, `pages` | aktuální strana (oříznutá do rozsahu) a počet stran (aspoň 1) |
| `per_page`, `total` | položek na stranu (1 až `max_per_page`, výchozí strop 1000; neplatná hodnota = 20) a celkem |
| `offset`, `limit` | pro dotaz `LIMIT ? OFFSET ?` nebo řez pole |
| `first`, `last` | pořadí první a poslední položky na straně („41–50 z 95“) |
| `prev`, `next` | číslo předchozí a další strany, na kraji `undef` |
| `list` | čísla stran k zobrazení: první, poslední a okolí aktuální (`window`, výchozí 2 na každou stranu); `undef` = vynechaný úsek |
| `labels` | texty ovládacích prvků v jazyce requestu (`nav`, `prev`, `next`, `page`) |

Hodnota `page` smí přijít přímo z requestu — text, záporné číslo ani strana za koncem nevyvolá chybu.
Šablona bere `pager`, `args` (ostatní parametry adresy; odkazy sestavuje `pwe.url`), `param` (název
parametru se stranou, výchozí `p`) a `class` (další třídy seznamu, např. `justify-content-center`);
při jediné straně nevypíše nic. Texty přebije `rb.pagination.nav`, `rb.pagination.prev`
a `rb.pagination.next`. Tabulky služby `DBTable` mají stránkování vlastní
([09](09-databaze-a-entity.md#stránkované-tabulky-servicesdbtable)).

## CSRF token ve formuláři

Každý formulář s `method="POST"` má obsahovat skryté pole s tokenem — vloží ho šablona enginu:

```html
<form action="[% script_name %]" method="POST">
  <input type="hidden" name="page" value="ukoly" />
  <input type="hidden" name="func" value="add" />
  [% INCLUDE templates/csrf.html %]
  …
</form>
```

Výsledek je `<input type="hidden" name="csrf_token" value="…" />`. Token engine kontroluje při
`http.csrf_check = 1` u každého requestu jinou metodou než GET/HEAD/OPTIONS a u akcí s atributem
`csrf => 1` ([04 — Stránky](04-stranky.md#csrf--kontrola-tokenu-proti-csrf)). AJAX requesty `pwe.js`
ho posílají samy v hlavičce `X-CSRF-Token` — berou ho ze značky `<meta name="csrf-token">`, kterou do
`<head>` vkládá `templates/meta.html`, a když v dokumentu není, z prvního pole `csrf_token`
([10 — AJAX](10-ajax.md#csrf-token)). Token do adres odkazů nepatří (URL končí v logu a v hlavičce
`Referer`).

## Pole formuláře (`templates/form_field.html`)

Jedno pole formuláře ve značkování Bootstrapu 5 — popisek, prvek, text chyby validace a nápověda — vloží
šablona `templates/form_field.html`. Dostává **jediný argument, hash `field`**:

```html
<form action="[% script_name %]" method="post">
  <input type="hidden" name="page" value="kontakt">
  <input type="hidden" name="func" value="send">
  [% INCLUDE templates/csrf.html %]
  [% INCLUDE templates/form_field.html field={ name='email' type='email' label=rb.kontakt.email required=1 autocomplete='email' } %]
  [% INCLUDE templates/form_field.html field={ name='stat' type='select' label=rb.kontakt.stat options=staty empty='— vyberte —' value='cz' } %]
  [% INCLUDE templates/form_field.html field={ name='zprava' type='textarea' label=rb.kontakt.zprava rows=5 maxlength=2000 help=rb.kontakt.zprava_help } %]
  [% INCLUDE templates/form_field.html field={ name='souhlas' type='checkbox' label_html=rb.kontakt.souhlas } %]
  <button type="submit" class="btn btn-primary">[% rb.kontakt.odeslat | html %]</button>
</form>
```

| Klíč `field` | Význam |
| --- | --- |
| `name` | název parametru (povinný) |
| `type` | `text` (výchozí), jiný typ prvku `input` (`email`, `password`, `number`, `tel`, `url`, `date`, …), `textarea`, `select`, `checkbox` |
| `label`, `label_html` | popisek jako text (escapuje se), nebo jako HTML od autora webu (odkaz na podmínky u souhlasu) |
| `value` | výchozí hodnota. Po odeslání formuláře má přednost hodnota z requestu; **heslo se nevrací nikdy**. U `checkbox` je to hodnota zaškrtnutého pole (výchozí `1`) |
| `options`, `empty` | `select`: pole hodnot (`['S', 'M', 'L']`) nebo hashů `{ value => …, label => … }`; `empty` = text prázdné první volby |
| `checked` | `checkbox`: zaškrtnutý, dokud formulář nebyl odeslán |
| `required`, `readonly`, `disabled` | atributy bez hodnoty; `required` přidá k popisku hvězdičku |
| `placeholder`, `autocomplete`, `maxlength`, `minlength`, `min`, `max`, `step`, `pattern`, `inputmode`, `rows` | atributy prvku s hodnotou |
| `help` | nápověda pod polem (text) |
| `id`, `class`, `input_class` | id prvku (výchozí `f-<name>`), třída obalu (výchozí `mb-3`; sloupec mřížky `col-md-6`), další třída prvku |

Co šablona dělá sama:

- **Vrací odeslanou hodnotu.** Když request parametr nese, vypíše se jeho hodnota místo `value` —
  formulář s chybou tak zůstane vyplněný. Výjimkou je `type='password'`. U `select` se vybere volba
  rovná hodnotě, `checkbox` je zaškrtnutý, když request nese jeho hodnotu (pole stejného názvu s různými
  hodnotami tvoří skupinu). Odeslaný formulář bez hodnoty zaškrtávacího pole (request `POST` nebo request
  s chybami validace) znamená „nezaškrtnuto“ a klíč `checked` už neplatí.
- **Ukazuje chyby validace.** Pole s chybou dostane třídu `is-invalid`, atributy `aria-invalid="true"`
  a `aria-describedby` a pod sebe `<div class="invalid-feedback">` s texty chyb: `msg.<klíč>` →
  `rb.msg.<klíč>` → `[msg.<klíč>]`, stejně jako flash zpráva. Chyby plní deklarativní validace
  a `$USER->addFieldError` ([05](05-validace.md#chyby-u-polí-formuláře)).
- **Escapuje.** Všechny hodnoty hashe `field` i hodnota z requestu se tisknou přes filtr `html`;
  výjimkou je `label_html` a texty chyb z `rb` (píše je autor webu).

Proměnné okolní šablony (`value`, `type`, `class`, …) pole neovlivní — šablona čte jen hash `field`
a neznámé klíče přeskakuje. Skryté pole, přepínače (`radio`) a výběr více hodnot piš ručně. Vzhled změníš
vlastním souborem `templates/form_field.html` ve webu.

Stav pole pro vlastní značkování vrací **`pwe.field(nazev, hodnota)`** (v Perlu `$WEB->fieldState`):

```
[% SET f = pwe.field('email') %]
<input name="email" value="[% f.value | html %]" class="form-control[% ' is-invalid' IF f.errors.size %]">
```

| Klíč | Obsah |
| --- | --- |
| `sent` | `1` = request parametr tohoto názvu nese |
| `value` | první hodnota parametru (`''`, když nepřišel) — surová data od klienta, tiskni přes `| html` |
| `has` | `1` = některá z hodnot parametru je rovna druhému argumentu (`pwe.field('barva', 'modra').has`) |
| `errors` | pole klíčů chyb validace tohoto pole |
| `form_sent` | `1` = formulář byl odeslán: request je `POST`, nebo má chyby validace |

Proč ne přímo `parameters.email` a `field_errors.email`: Template Toolkit dá u hashe přednost vestavěné
metodě, když klíč chybí — `parameters.size` je počet parametrů, ne hodnota parametru `size`, a naopak
parametr `item` v requestu změní výsledek `parameters.item('email')`. `pwe.field` čte hodnoty v Perlu
a názvem parametru ho splést nejde.

## Souhlas s cookies (`templates/cookie_consent.html`)

Session cookie enginu je nezbytná a souhlas nepotřebuje. Měření návštěvnosti, reklamní systémy a vložený
obsah třetích stran ano — skript takové služby se smí spustit až poté, co ho návštěvník povolí. Engine
k tomu dává tři věci: stav souhlasu na serveru, lištu s volbou a funkce v `pwe.js`.

**1. Konfigurace** — kategorie, na které se web ptá ([03](03-struktura-webu.md#sekce-consent--souhlas-s-cookies)):

```perl
consent => { categories => ["analytics", "marketing"], cookie => "pwe_consent", days => 180, version => 1 },
```

**2. Lišta v layoutu** — před `</body>` (layout z generátoru ji vkládá sám); bez sekce `consent` šablona
nevypíše nic:

```
[% INCLUDE templates/cookie_consent.html %]
```

Lišta nabízí „Povolit vše“, „Jen nezbytné“ a „Nastavení“ s výběrem po kategoriích. Zobrazuje ji a volbu
ukládá `pwe.js`; žádná kategorie není předem zaškrtnutá. Vlastní lišta (stejnojmenná šablona ve webu) drží
značky, podle kterých ji `pwe.js` ovládá: obal `id="pwe-consent"` s atributy `data-cookie`, `data-days`,
`data-version`, `data-path` a `data-categories` (hodnoty z `consent.*`), tlačítka
`data-pwe-consent-action="all | necessary | settings | save"` a zaškrtávací pole kategorie
`data-pwe-consent-category="<kategorie>"`. Odkaz, který lištu otevře znovu (patří do patičky
— návštěvník musí mít možnost volbu změnit):

```html
<a href="#" data-pwe-consent-action="open">Nastavení cookies</a>
```

**3. Skript třetí strany** vlož do stránky jen se souhlasem:

```
[% IF consent.analytics %]
<script src="https://stats.example.cz/a.js" async></script>
[% END %]
```

Tak se skript načte od příští stránky po volbě. Má-li se spustit hned po kliknutí na lištu, vlož ho
odložený — `pwe.js` ho po souhlasu (a na každé další stránce) spustí sám:

```html
<script type="text/plain" data-pwe-consent="analytics" src="https://stats.example.cz/a.js"></script>
```

Adresu skriptu doplň do `http.csp` (`script-src`), jinak ho prohlížeč zablokuje
([11](11-uzivatele-a-prava.md#content-security-policy-a-hsts)). V Perlu je stav k dispozici jako
`$WEB->hasConsent('analytics')` — třeba než server pošle událost měřicí službě sám.

| `consent.…` | Obsah |
| --- | --- |
| `enabled` | `1` = web se na souhlas ptá (sekce `consent` má aspoň jednu kategorii) |
| `decided` | `1` = návštěvník už volil (i „jen nezbytné“) |
| `<kategorie>` | `1` = návštěvník kategorii povolil |
| `categories`, `version`, `cookie`, `days`, `path` | nastavení, které lišta předává `pwe.js` |
| `labels` | vestavěné texty lišty v jazyce requestu |

**Texty lišty** jsou vestavěné česky a anglicky (jiný jazyk dostane anglické). Web je přepíše klíči
`rb.consent.<klíč>` ve sdíleném souboru textů (`Sites/Default/rb*.tmpl`): `title`, `text`, `all`,
`necessary`, `settings`, `save`, `cat_necessary`, `cat_necessary_desc` a pro každou kategorii
`cat_<název>` a `cat_<název>_desc`. Vestavěné texty mají kategorie `analytics`, `marketing`
a `preferences`; jiná kategorie se bez textu v `rb` vypíše svým názvem. Texty z `rb` jsou HTML od autora
webu (odkaz na zásady zpracování osobních údajů).

**Jak se volba ukládá.** `pwe.js` zapíše cookie `pwe_consent=v1:analytics.marketing` (verze a povolené
kategorie; `v1:` = jen nezbytné) s `SameSite=Lax`, přes HTTPS se `Secure`, na dobu `consent.days`. Server ji
čte přísně: jiná verze, jiný tvar nebo neznámá kategorie souhlas nedávají. Po zvýšení `consent.version`
přestane stará volba platit a lišta se zobrazí znovu. Bez JavaScriptu zůstává lišta skrytá a souhlas není —
skripty třetích stran se nevloží.

Funkce v prohlížeči ([14](14-api-reference.md#klient-pwejs)): `pweConsent.get()`, `pweConsent.has('analytics')`,
`pweConsent.set(['analytics'])`, `pweConsent.open()`; po uložení volby vzniká na dokumentu událost
`pwe:consent` se stavem v `event.detail`:

```js
document.addEventListener('pwe:consent', function (e) {
    if (e.detail.analytics) { /* spustit vlastní měření */ }
});
```

> Stránka, jejíž HTML závisí na souhlasu (`[% IF consent.analytics %]`), se liší podle cookie návštěvníka
> — neposílej ji se sdílenou cache (`Cache-Control: public`, akce s `etag` pro všechny stejná). Odložený
> skript (`type="text/plain"`) tuhle závislost nemá.

Engine dává mechanismus, ne právní posouzení: které cookies jsou nezbytné, jak dlouho souhlas platí a co
musí lišta sdělit, určuje provozovatel webu.

## Metadata stránky (`templates/meta.html`)

```perl
$WEB->setMeta(
    title       => $ukol->{'title'},
    description => $ukol->{'note'},
    canonical   => $WEB->absUrl(page => 'ukoly', func => 'detail', id => $id),
    robots      => 'noindex',
    og          => {type => 'article', image => $WEB->absUrl('/static/images/nahled.png')},
);
```

Hodnoty se v šablonách objeví jako `meta.*`; layout je do `<head>` vypíše řádkem
`[% INCLUDE templates/meta.html %]`: `description` a `keywords` (bez `setMeta` z `http.description`
a `http.keywords`), `robots`, `<link rel="canonical">`, značky Open Graph `og:*` (s `meta.og` se
`og:title` a `og:description` doplní z `title` a `description`) a značku `csrf-token` pro `pwe.js`.
Vše escapované. Opakovaná volání `setMeta` se slučují, `undef` klíč smaže, na konci requestu se metadata
nulují. `$WEB->getMeta()` vrací aktuální hash. Chybové stránky enginu si nastavují `robots => 'noindex'`.

## Resource bundle — texty ve více jazycích

Každý modul (stránka, vzhled, služba, entita) může mít v adresáři:

```
rb.tmpl           výchozí jazyk = první v http.languages
rb_EN.tmpl        každý další jazyk z http.languages (název jazyka velkými písmeny)
```

Obsah jsou přiřazení do hashe `rb`:

```
[% # RESOURCE BUNDLE (CZE) %]

[% SET rb.ukoly_title = "Seznam úkolů" %]
[% SET rb.form_submit = "Přidat" %]
[% SET rb.msg.error_exist__title = "Vyplňte název úkolu." %]
[% SET rb.msg.ok_added = "Úkol byl přidán." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

**Soubor musí končit prázdným řádkem** — poslední `[% SET %]` nesmí být na posledním řádku,
jinak se soubor nenačte. Generátory to hlídají komentářem na konci.

### Jak se texty dostanou do šablony

1. Při načtení stránky `Libs::Pages::registerResourceBundle` sestaví seznam rb souborů, které
   ke stránce patří: všechny **entity**, **injektované služby** (`Service_X`), **injektovaný
   vzhled** (`Site_X`) a adresář **stránky** — v tomto pořadí, takže stránka může přebít text
   vzhledu. Počítají se jen moduly injektované **přímo do stránky**: texty služby, kterou má
   injektovanou jen vzhled (nebo jiná služba), a texty rodičovského vzhledu se nenačtou — službu si
   v takovém případě injektuj i do stránky, nebo text dej do `rb` vzhledu. Seznam se řídí
   **požadovanou stránkou** (`?page=`), i když render provádí jiná. Adresář se hledá nejdřív ve webu:
   má-li web adresář se stejnou cestou jako modul enginu (např. `Services/DBTable/`), jeho `rb`
   soubory ty enginové **nahradí celé**. Texty entit se načtou jen s nastaveným `pwe.entities_dir`
   (generátor ho nastavuje).
2. Při renderu `genTmpl` naplní `rb_list`: nejdřív soubory výchozího jazyka (fallback), pak
   jazyka uživatele.
3. Šablona musí na začátku zavolat
   ```
   [% PROCESS templates/resource_bundle.tmpl %]
   ```
   (smyčka `[% FOREACH rb_file IN rb_list %][% PROCESS $rb_file %][% END %]`). `PROCESS` sdílí
   proměnné, takže `rb` je pak dostupné v šabloně i ve všem, co z ní `INCLUDE`-uje. Fragment,
   který se renderuje **samostatně** (AJAX přes `ajax_tmpl`, `genTmpl`), musí mít řádek také.
   V jednom renderu se soubory vyhodnotí jen jednou, i když řádek obsahuje víc vložených šablon;
   nové vyhodnocení vynutí `[% PROCESS templates/resource_bundle.tmpl rb_reload=1 %]` (když texty
   závisejí na proměnných vložené šablony).
4. **Cache.** Soubory `rb*.tmpl`, které obsahují jen statické texty — řádky
   `[% SET rb.klic = "text" %]` (i `rb.msg.klic`, apostrofy, komentáře `[% # … %]`) a pole textů
   `[% SET rb.klic = ["tvar 1", "tvar 2"] %]` ([množné číslo](#množné-číslo)) bez proměnných —
   engine vyhodnotí **jednou za proces** a každý render dostane kopii; hlavička a tělo stránky ani
   další requesty je znovu nezpracovávají. Změnu souboru engine pozná sám (čas změny a velikost).
   Jakmile seznam souborů aktivní stránky obsahuje jediný soubor s proměnnou (`"Chyba $status"`),
   podmínkou, přiřazením jiné proměnné (`rb.a = rb.b`) nebo jinou direktivou, vyhodnocuje se celý
   seznam při každém renderu jako dřív — výstup se cache nemění. Znak dolaru v textu piš `\$`
   nebo text dej do apostrofů. Cache vypíná `pwe.rb_cache => 0`; web s vlastní starší kopií
   `templates/resource_bundle.tmpl` ji nepoužívá, dokud šablonu neupraví podle enginu
   (`IF NOT pwe.rb_load(rb, rb_list)` kolem smyčky).

Použití: `[% rb.ukoly_title %]`, `[% rb.msg.ok_added %]`. Klíč, který v žádném jazyce není,
se vyrenderuje jako prázdný řetězec (u messengeru jako `[msg.klíč]`).

### Texty s hodnotami a texty v kódu Perlu

Text smí obsahovat pojmenovaná místa `%{nazev}`:

```
[% SET rb.msg.ok_saved = "Úkol „%{nazev}“ byl uložen (%{pocet} změn)." %]
```

```
[% pwe.rb('msg.ok_saved', nazev = t.title, pocet = 3) | html %]
```

```perl
my $text = $WEB->rb('msg.ok_saved', nazev => $task->{'title'}, pocet => 3);   # predmet e-mailu, JSON, log udalosti
```

`$WEB->rb($klic, %hodnoty)` vrací text resource bundlu aktivní stránky v jazyce requestu (s návratem
k výchozímu jazyku) — stejné soubory a pořadí jako v šablonách. Místo bez hodnoty zůstane v textu, pole
(tvary množného čísla) vrací jako kopii. Text vrací **bez escapování**: do HTML patří přes `| html`.
Chybějící klíč vrací jako `[klic]` a ve vývojovém režimu zapíše do logu `[W] … rb: chybi klic …`.

### Texty sdílené více stránkami

Resource bundly **injektovaných služeb** se načítají do každé stránky, která službu injektuje — texty
společné pro několik stránek (stavy objednávky, klíče chyb služby) patří do `Services/<X>/rb*.tmpl`,
texty pro celý web do `Sites/Default/rb*.tmpl`.

### Šablona v jiném jazyce než má uživatel (e-maily)

E-mail zákazníkovi generovaný z administrace nebo cronu musí mít jazyk objednávky, ne jazyk requestu.
Jazyk určuje volba `lang` metody `$EMAIL->sendTemplate` ([08 — Služby](08-sluzby.md#email--fronta-e-mailů)):
šablona si texty načte obvyklým `[% PROCESS templates/resource_bundle.tmpl %]` a `rb`, `use_language`,
`lang_code` i filtry `number`, `money` a `date` se řídí jazykem e-mailu. Společnou HTML kostru e-mailu
obalí `[% WRAPPER Pages/objednavka/email_layout.html %] … tělo … [% END %]` (`INCLUDE_PATH` hledá šablony
ve webu i v enginu).

### Přepnutí jazyka

Vygenerovaná úvodní stránka má akci `setlanguage` s pravidlem `is_language`; menu vzhledu
nabízí odkazy `?page=default&func=setlanguage&lang=EN`. Jazyk se ukládá do opts / DB session a
platí pro další requesty. HTML atribut `lang` nastavuje layout z proměnné `lang_code`
(`<html lang="[% lang_code | html %]">`).

### Jazyk podle prohlížeče

S `http.detect_language => 1` dostane návštěvník, který si jazyk ještě nezvolil, jazyk podle hlavičky
`Accept-Language` — první jazyk z `http.languages`, jehož kód (`http.lang_codes`) prohlížeč uvádí,
v pořadí vah `q`. Když se žádný neshoduje, platí výchozí jazyk. Volba návštěvníka (`setLanguage`) má
vždy přednost a pamatuje se, i když zvolí výchozí jazyk. Odhad se neukládá — vyhodnocuje se v každém
requestu znovu, dokud volba nepadne; u webu s `Services::Session` se zapíše do nového řádku session
a dál platí ten. Engine se tak nerozhoduje pro requesty bez session (statické soubory, sonda
`/healthz`). `$USER->isLanguageSet()` říká, jestli jazyk zvolil návštěvník; `$WEB->detectLanguage()`
vrací odhad pro vlastní logiku (např. nabídka „Zobrazit anglicky?“).

Odpověď, která se liší podle `Accept-Language`, nesmí skončit ve sdílené cache pod jednou adresou:
stránky enginu se posílají s `Cache-Control: no-store`, vlastní veřejně cachované odpovědi
(`cache => $sekund`) proto generuj jen z adres, které jazyk nesou v parametru.

## Messenger (flash zprávy)

Flash zpráva se nastaví v akci, uloží se do opts (bez DB) nebo do DB session (přes vzhled
webu) a zobrazí se při nejbližším vykreslení — přežije tedy i redirect.

```perl
$WEB->setMessenger("Pages/ukoly/msg.html", msg_allright => ['ok_added']);            # zelený box
$WEB->setMessenger("Pages/ukoly/msg.html", msg_error => $error);                      # červený box, $error = pole klíčů
$WEB->setMessenger("Pages/ukoly/msg.html", msg_allright => ['ok_done'], disable_scrolltomessenger => 1);   # bez odrolování (AJAX)
$WEB->setMessenger("Pages/ukoly/msg.html", msg_allright => ['ok_saved'], title => $title);   # další proměnné pro šablonu
```

`Pages/X/msg.html`:

```
[% PROCESS templates/resource_bundle.tmpl %]
[% rb.msg.ok_saved = BLOCK %]Uloženo: [% title | html %][% END %]   [% # volitelně: text s proměnnými z setMessenger %]
[% INCLUDE templates/messenger.html %]
```

`templates/messenger.html` tiskne texty zpráv **bez escapování** (texty v `rb` smějí obsahovat značky,
např. `<b>`). Proměnnou vloženou do textu zprávy proto vždy escapuj sám (`| html`, jako výše) — zápis
`"Uloženo: $title"` by hodnotu od uživatele vložil do stránky jako HTML. Klíč bez textu se vypíše jako
`[msg.<klíč>]`, escapovaný.

`templates/messenger.html` (engine, Bootstrap 5 `alert`) pro každý klíč `v` zobrazí
`msg.$v` → `rb.msg.$v` → `[msg.$v]`. Titulek boxu je `rb.messanger_allright_title` /
`rb.messanger_error_title` (vzhled je má v `Sites/Default/rb*.tmpl`; název s překlepem je
historický a záměrně ponechaný). Box má id `messenger-body`; layout ho vkládá do
`<div id="messenger">[% messenger %]</div>`, kam ho umisťuje i klient `pwe.js`.

### Zprávy s úrovní (`addMessage`)

`setMessenger` zprávu **nahrazuje** a potřebuje šablonu stránky. `$WEB->addMessage` zprávu **přidává**
k těm, které už čekají, a stačí jí klíč textu:

```perl
$WEB->addMessage(level => 'success', key => 'ok_saved', vars => { nazev => $nazev });
$WEB->addMessage(level => 'warning', text => "Sklad hlásí jen $ks ks.");
$WEB->addMessage(level => 'danger', key => ['error_sklad', 'error_doprava'], title => 'Objednávku nejde odeslat');
```

| Volba | Význam |
| --- | --- |
| `level` | `success`, `info` (výchozí), `warning`, `danger`; `ok` = `success`, `error` = `danger`. Neznámá úroveň = `info` a `[E]` v logu |
| `key` | klíč textu `rb.msg.<klíč>` aktivní stránky, nebo pole klíčů (zpráva se seznamem). Text je HTML od autora webu; místa `%{nazev}` se nahradí hodnotami z `vars` **převedenými pro HTML**. Chybějící klíč se vypíše jako `[msg.<klíč>]` |
| `text` | hotový text mimo resource bundle; vypíše se převedený pro HTML |
| `title` | tučný titulek před textem (převede se pro HTML) |

```
[% SET rb.msg.ok_saved = "Uloženo: <b>%{nazev}</b>" %]
```

Zprávy se zobrazí v pořadí, v jakém vznikly, při nejbližším vykreslení layoutu (`printHtmlLayout`
i `printAjaxLayout`) a přežijí přesměrování; zpráva ze `setMessenger` stojí před nimi. Vzhled jedné
zprávy určuje `templates/message.html` (Bootstrap 5 `alert` se zavíracím tlačítkem; proměnné `level`,
`items` = pole hotových textů, `title`) — web ji přepíše vlastním souborem. Bez textu (`key` ani `text`)
metoda nic nepřidá a vrací 0.

Do příštího requestu zprávu nese stejné úložiště jako flash zprávu: opts uživatele, u webu s databází
session — nezobrazenou zprávu do ní na konci requestu přesune služba `Session` enginu. Web s vlastním
úložištěm session ji musí uložit sám (`$USER->existMessenger()`, `$USER->getMessenger()`).

## Odkazy a tlačítka: `templates/href.tmpl`

Generuje atributy odkazu podle toho, zda má jít o klasický přechod, nebo AJAX:

```
[% SET adresa = pwe.url(page='ukoly', func='detail', id=t.id) %]
<a class="btn btn-sm btn-outline-secondary" [% INCLUDE templates/href.tmpl href=adresa ajaxjson=1 %]>…</a>
```

| Parametr | Výsledek |
| --- | --- |
| (nic) | `href="…"` — klasický odkaz |
| `ajaxjson=1` | `data-pwe-href="…" data-pwe-ajax="json" href=""` — server vrací JSON `REPLACE` |
| `ajaxhtml=1 dst="#cil"` | `data-pwe-href="…" data-pwe-ajax="html" data-pwe-dst="#cil" href=""` — server vrací HTML fragment |
| `src="#prvek"` | navíc `data-pwe-src="#prvek"` — prvek s indikátorem průběhu (bez parametru odkaz sám) |

**Adresa se předává neescapovaná** — šablona ji escapuje sama (`| html`) a do JavaScriptu ji nevkládá:
`pwe.js` si ji čte z atributu `data-pwe-href`. Hodnotu proto předem neescapuj (ani `| html`, ani
`| uri` na celou adresu), jinak by se zakódovala dvakrát. Parametry `src` a `dst` jsou selektory CSS
(`"#cil"`; `"null"` = žádný prvek) — nikdy do nich nedávej data od uživatele. Odkazem (GET) spouštěj
jen čtení; změna dat patří do formuláře s POST a tokenem ([10 — AJAX](10-ajax.md)).

Výstup v tabulce platí pro web, jehož politika `http.csp` skript ve stránce nedovoluje (`csp_strict`,
web z generátoru). Na webu bez takové politiky dává šablona odkazu bez `src` a `dst` atribut
`onclick="replaceHTML(this.getAttribute('data-pwe-href'),$(this)); return false;"` se stejným chováním;
odkaz se selektorem v `src` nebo `dst` má atributy `data-pwe-*` vždy. Výraz jQuery s jedním selektorem
(`dst="$('#cil')"`) převede šablona s přísnou politikou na selektor; jiný výraz JavaScriptu zůstává
v `onclick`, který prohlížeč s přísnou politikou nespustí (`make check` na něj upozorní).

Šablony enginu pro stránkování a řazení (`Services/DBTable/pagination.html`, `orderby.html`,
`pager.html`) tento mechanismus používají s parametrem `ajaxjson` / `enable_ajax`. Jejich odkazy
nesou celý stav tabulky (služba si nic neukládá); vlastní odkaz na jinou stranu nebo řazení sestav
z `table.pagestate` / `table.orderstate`
([09](09-databaze-a-entity.md#stránkované-tabulky-servicesdbtable)).

## Skládání šablon

```
[% INCLUDE Pages/ukoly/form.html formid = "task-form" %]       vloží fragment s lokálními proměnnými
[% INCLUDE $html_main %]                                        cesta v proměnné
[% PROCESS templates/resource_bundle.tmpl %]                    PROCESS sdílí proměnné s volajícím
[% INCLUDE Services/DBTable/orderby.html thname = rb.th_title ordercolumn = "title" ajaxjson = 1 %]
```

Užitečné konstrukce Template Toolkitu (filtry viz [Filtry](#filtry)):
`[% IF a == 'b' %]…[% ELSIF %]…[% ELSE %]…[% END %]`, `[% FOREACH t IN table.rows %]…[% END %]`
(uvnitř `loop.first`, `loop.last`, `loop.count`), `[% SET y = (cond ? 'a' : 'b') %]`,
`[% list.size %]`, `[% hash.keys.sort %]`.

## Záludnosti Template Toolkitu

Věci, které v TT fungují jinak, než by člověk čekal (všechny se projevily při psaní e-shopu):

| Zápis | Co se stane | Správně |
| --- | --- | --- |
| `[% # komentář` přes více řádků `%]` | `#` s mezerou za `[%` komentuje **jen zbytek řádku**; další řádky uvnitř direktivy se parsují jako kód a první `%]` v textu komentáře direktivu ukončí | víceřádkový komentář začíná `[%#` bez mezery (ignoruje se celá direktiva) a nesmí obsahovat `%]` — ukázky volání piš bez závorek: `INCLUDE Pages/x/y.html p = p` |
| `[% SET f = price \| format('%.2f') %]` | filtr se aplikuje na (prázdný) výstup direktivy, `f` zůstane neformátované | plugin: `[% USE fmt = format('%.2f') %][% SET f = fmt(price) %]`, nebo zachycení bloku `[% f = BLOCK %][% price \| format('%.2f') %][% END %]` |
| `"…$1…"` v dvojitých uvozovkách | TT interpoluje `$1` jako proměnnou → chyba parseru | řetězce s `$` piš v jednoduchých uvozovkách: `'$1 '` |
| `[% x \| replace('(\d)(?=(\d{3})+\.)', '$1 ') %]` | **filtr** `replace` zpětné odkazy nezná | **vmetoda** `x.replace('(\d)(?=(\d{3})+\.)', '$1 ')` zpětné odkazy `$1` podporuje (oddělovač tisíců: `1 299.50`) |
| `[% a %] [% b %]` (jen mezera mezi dvěma direktivami) | `.html` šablony se renderují s `PRE_CHOMP`/`POST_CHOMP`, mezera se odstraní → `751 22Osek` | mezi direktivy dej `&nbsp;`, text, nebo spoj hodnoty: `[% "${zip} ${city}" \| html %]`; mezera před tagem (`[% x %] <span>`) také zmizí — použij třídu `ms-1`/`me-1` |
| `[% date.format(...) %]` bez `USE` | neznámá proměnná, nic se nevypíše | `[% USE date %]` na začátku šablony (copyright rok: `[% date.format(date.now, '%Y') %]`) |
| `[% IF rb.klic %]` na neexistující klíč | v pořádku — prázdný řetězec; ale v `messenger.html` se chybějící klíč zobrazí jako `[msg.klíč]` | u textů s diakritikou drž klíče v obou `rb*.tmpl` |
| `[% PERL %] … $stash … [% END %]` | `$stash` je živý objekt TT; jeho změna (`delete`, přiřazení) ovlivní lokalizaci proměnných | ve `PERL` blocích `$stash` jen čti (`$stash->get('x')`), nikdy neměň; engine po renderu stash pro jistotu obnovuje |
| `[% IF cena == 0 %]`, `[% IF a != b %]` | `==`/`!=` porovnávají **řetězce** (`eq`); hodnota `DECIMAL` z DB je text `"0.00"`, takže se nerovná `0` | pro čísla používej `<`, `>`, `<=`, `>=` nebo porovnej s `"0.00"`; přepočty dělej v Perlu |
| `rb.klic` podle proměnné | tečková notace klíč nevyhodnotí | dynamický klíč: `[% SET k = "status_" _ order.status %][% rb.$k %]` (stejně `msg.$v` v messengeru) |
| text z `rb` potřebný v Perlu (titulek, předmět e-mailu) | `rb` existuje jen v šabloně | `$WEB->genTmpl('[% PROCESS templates/resource_bundle.tmpl %][% rb.title_katalog %]')` — inline šablona dostane `rb_list` aktivní stránky |

Formát ceny podle jazyka (vzor `Pages/katalog/price.html` e-shopu): `[% USE f = format('%.2f') %][% SET s = f(price).replace('(\d)(?=(\d{3})+\.)', '$1 ') %][% IF use_language == 'EN' %][% s %] CZK[% ELSE %][% s.replace('\.', ',') %] Kč[% END %]` → `1 299,50 Kč` / `1 299.50 CZK`.

## Generování HTML mimo stránku

```perl
my $html = $WEB->genTmpl("Pages/ukoly/table.html", table => $table);   # fragment do proměnné (AJAX, e-mail, PDF…)
my $text = $WEB->genTmpl("Dobrý den [% name %],", name => $name);       # inline šablona
```

`genTmpl` aplikuje stejné automatické proměnné i resource bundle jako layout. Chyba šablony se
zaloguje (`[E]`) a vrátí se, co se stihlo vyrenderovat. Text inline šablony je **kód** — data od
uživatele do něj patří jen jako proměnné, nikdy složená do textu ([Typy šablon](#typy-šablon)).

## Pomocné šablony enginu

| Šablona | Účel |
| --- | --- |
| `templates/resource_bundle.tmpl` | načtení textů (viz výše) |
| `templates/messenger.html` | flash zpráva |
| `templates/message.html` | jedna zpráva s úrovní z `$WEB->addMessage` ([Zprávy s úrovní](#zprávy-s-úrovní-addmessage)) |
| `templates/cookie_consent.html` | lišta souhlasu s cookies ([Souhlas s cookies](#souhlas-s-cookies-templatescookie_consenthtml)) |
| `templates/form_field.html` | pole formuláře s popiskem, vrácenou hodnotou a chybou validace ([Pole formuláře](#pole-formuláře-templatesform_fieldhtml)) |
| `templates/href.tmpl` | odkaz klasický / AJAX |
| `templates/DumpData.tmpl` | výpis všech proměnných šablony (vývoj) |
| `templates/csrf.html` | skryté pole `csrf_token` do formuláře ([CSRF token ve formuláři](#csrf-token-ve-formuláři)) |
| `templates/meta.html` | metadata stránky do `<head>` ([Metadata stránky](#metadata-stránky-templatesmetahtml)) |
| `templates/pagination.html` | stránkování seznamu z `$WEB->paginate` ([Stránkování](#stránkování)) |
| `templates/niceprice.tmpl` | formátování ceny: `[% INCLUDE templates/niceprice.tmpl price=1234.5 round=2 currency="Kč" %]` (používá filtr `niceprice`; `currency` se vypisuje jako HTML; měna je v `<span class="pwe-currency">`, na webu bez přísné politiky stylů v `<span style="…">`) |
| `templates/taxprice.tmpl` | DPH obsažená v ceně s daní, výsledek do proměnné: `[% PROCESS templates/taxprice.tmpl tax=21 price=cena round=2 outputname='dph' %]` |
| `templates/LayoutErrorHeader.html`, `LayoutErrorBody.html` | layouty chybových stránek (`http.layout_error_*`) |

Kteroukoli z nich web přebije vlastním souborem stejné cesty (`webapps/<web>/templates/messenger.html`).

Šablony HTTP hlaviček (`templates/HttpHeader*.tmpl`) engine od verze 3.0.0 nemá — hlavičky sestavuje
`Libs::Web::printHttpHeader` ([10 — AJAX](10-ajax.md#typy-http-hlaviček)). Web, který měl vlastní
`templates/HttpHeader<Typ>.tmpl`, ji mít smí dál: engine ji pro daný typ použije (určuje stav, typ obsahu
a cache), cookie session a bezpečnostní hlavičky ale doplní sám.
