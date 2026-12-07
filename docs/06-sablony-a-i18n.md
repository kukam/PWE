# 06 — Šablony a texty (i18n)

Výstup se renderuje přes **Template Toolkit** (`[% … %]`). Šablony se adresují relativně
ke kořenům — engine je hledá nejdřív ve webu (`pwe.home`), pak v enginu (`pwe.core`, adresář `PWE/`):
`Pages/ukoly/main.html`, `Sites/Default/layout_body.html`, `templates/messenger.html`.
Implementace: `Libs::Web::genTmpl` / `genTemplateObject`.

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
| `script_name` | `pwe.fcgi` — používej v `action` a odkazech: `[% script_name %]?page=x&func=y` |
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
| `lang_code` | kód jazyka uživatele pro `<html lang="…">`: `CZE` → `cs`, `EN` → `en`, …; vlastní převod `http.lang_codes` |
| `meta` | metadata stránky ze `$WEB->setMeta(…)` (`meta.title`, `meta.description`, `meta.keywords`, `meta.canonical`, `meta.robots`, `meta.og`) |
| `pwe` | sestavení adres: `pwe.url(page='ukoly', func='detail', id=t.id)` (relativní), `pwe.abs_url(page='ukoly')` (absolutní); `pwe.rb_load` je interní (volá ho `templates/resource_bundle.tmpl`) |

Poslední čtyři (`csrf_token`, `lang_code`, `meta`, `pwe`) engine doplní jen tehdy, když volající
proměnnou stejného jména nepředal sám.

Hodnoty odvozené z requestu jsou očištěné: `request_uri` a `http_referer` mají znaky `< > " ' \`,
mezeru a řídicí znaky zakódované procenty a z hlavičky `Host` se bere jen `host[:port]`. I tak je
tiskni přes `| html`.

Proměnná `title` **není** automatická — nastavuje ji stránka přes `printHtmlHeader(title => …)` a layout ji
musí escapovat (`<title>[% title | html %]</title>`), protože často nese název z databáze. Layouty
enginu berou titulek z `title`, jinak z `meta.title`.

`start_time` engine bere z proměnné requestu `APACHE_START_TIME`, kterou musí poslat webserver
(nginx: `fastcgi_param APACHE_START_TIME <hodnota>;` — dodaná konfigurace vývojového stacku posílá čas
startu nginx). Bez ní je prázdná a odkaz `static/css/site.css?v=[% start_time %]` se nemění, takže
prohlížeč drží starou verzi stylu po celou dobu `expires`.

**Template Toolkit nic neescapuje sám.** Každou hodnotu, která není pevný text šablony — hodnotu
z databáze, z requestu, z konfigurace — tiskni přes filtr podle místa, kam ji vkládáš
([Filtry](#filtry)), a to i ve fragmentech pro AJAX. Vzor je ve vzorovém webu
`webapps/example-db.web/Pages/dbTableExamples`.

Vzhled k nim přidává své (`web_site`, `web_index`, `layout_body`, `account`, `css`), stránka
cokoli dalšího. Celý obsah proměnných šablony zobrazí ve vývojovém režimu modal **DataDump**
(`templates/DumpData.tmpl`, odkaz v menu vygenerovaného vzhledu).

## Filtry

| Kam hodnotu vkládáš | Filtr | Příklad |
| --- | --- | --- |
| text HTML | `html` (Template Toolkit) | `<td>[% t.title \| html %]</td>` |
| hodnota atributu | `html` nebo `attr` (navíc `'` a zpětný apostrof) | `<input value="[% hodnota \| attr %]">` |
| parametr v URL | `uri` (Template Toolkit) | `?q=[% q \| uri \| html %]` — nebo celá adresa přes `pwe.url(…)` |
| řetězcový literál JavaScriptu | `js` | `var nazev = '[% nazev \| js %]';` (bezpečné i v atributu `onclick` a uvnitř `<script>`) |
| hodnota JavaScriptu (JSON) | `json` | `var nazev = [% nazev \| json %];` — řetězec včetně uvozovek; celá struktura vmetodou: `var polozky = [% polozky.json %];` |
| cena | `niceprice(mist, oddelovac)` | `[% cena \| niceprice(2) %]` → `1 234.50`; `niceprice(0)` → `1 234,-` |

Filtry `js`, `json`, `attr`, `niceprice` a vmetodu `.json` přidává engine (`Libs::Web`), `html` a `uri`
jsou z Template Toolkitu. Adresu s parametry sestavuj raději `pwe.url` než ručním skládáním:

```
<a href="[% pwe.url(page='ukoly', func='detail', id=t.id) | html %]">[% t.title | html %]</a>
```

`pwe.url` zakóduje názvy i hodnoty parametrů (pořadí `page`, `func`, ostatní abecedně; pole = opakovaný
parametr, `undef` se vynechá) a vrací adresu relativní ke skriptu; výsledek se do atributu tiskne přes
`| html`. `pwe.abs_url(…)` vrací totéž s kořenem webu (schéma a host z `http.base_url`, resp. z requestu)
— pro e-maily, kanonické adresy a RSS.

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
   `[% SET rb.klic = "text" %]` (i `rb.msg.klic`, apostrofy, komentáře `[% # … %]`) bez proměnných —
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

### Texty sdílené více stránkami

Resource bundly **injektovaných služeb** se načítají do každé stránky, která službu injektuje — texty
společné pro několik stránek (stavy objednávky, klíče chyb služby) patří do `Services/<X>/rb*.tmpl`,
texty pro celý web do `Sites/Default/rb*.tmpl`.

### Šablona v jiném jazyce než má uživatel (e-maily)

`rb_list` sleduje jazyk aktuálního uživatele. E-mail zákazníkovi generovaný z administrace nebo cronu musí mít
jazyk objednávky, proto si šablona e-mailu texty načte sama a přepne `use_language`:

```
[% PROCESS Pages/objednavka/rb.tmpl %]
[% IF order.lang == 'EN' %][% PROCESS Pages/objednavka/rb_EN.tmpl %][% END %]
[% SET use_language = order.lang %]
[% WRAPPER Pages/objednavka/email_layout.html %] … tělo … [% END %]
```

(`WRAPPER` obalí tělo společnou HTML kostrou e-mailu; `INCLUDE_PATH` hledá šablony ve webu i v enginu.)

### Přepnutí jazyka

Vygenerovaná úvodní stránka má akci `setlanguage` s pravidlem `is_language`; menu vzhledu
nabízí odkazy `?page=default&func=setlanguage&lang=EN`. Jazyk se ukládá do opts / DB session a
platí pro další requesty. HTML atribut `lang` nastavuje layout z proměnné `lang_code`
(`<html lang="[% lang_code | html %]">`).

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

## Odkazy a tlačítka: `templates/href.tmpl`

Generuje atributy odkazu podle toho, zda má jít o klasický přechod, nebo AJAX:

```
[% SET adresa = pwe.url(page='ukoly', func='detail', id=t.id) %]
<a class="btn btn-sm btn-outline-secondary" [% INCLUDE templates/href.tmpl href=adresa ajaxjson=1 %]>…</a>
```

| Parametr | Výsledek |
| --- | --- |
| (nic) | `href="…"` — klasický odkaz |
| `ajaxjson=1` | `data-pwe-href="…" onclick="replaceHTML(this.getAttribute('data-pwe-href'), $(this)); return false;" href=""` — server vrací JSON `REPLACE` |
| `ajaxhtml=1 dst="$('#cil')"` | `data-pwe-href="…" onclick="replaceHTMLSimple(this.getAttribute('data-pwe-href'), $(this), $('#cil')); return false;" href=""` — server vrací HTML fragment |

**Adresa se předává neescapovaná** — šablona ji escapuje sama (`| html`) a do JavaScriptu ji nevkládá:
`pwe.js` si ji čte z atributu `data-pwe-href`. Hodnotu proto předem neescapuj (ani `| html`, ani
`| uri` na celou adresu), jinak by se zakódovala dvakrát. Do verze 2.x šablona adresu vkládala přímo do
`onclick`; kód, který četl adresu z textu `onclick`, je potřeba upravit na `data-pwe-href`. Parametry
`src` a `dst` jsou výrazy JavaScriptu (`"$('#cil')"`) — nikdy do nich nedávej data od uživatele.
Odkazem (GET) spouštěj jen čtení; změna dat patří do formuláře s POST a tokenem
([10 — AJAX](10-ajax.md)).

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
| `templates/href.tmpl` | odkaz klasický / AJAX |
| `templates/DumpData.tmpl` | výpis všech proměnných šablony (vývoj) |
| `templates/csrf.html` | skryté pole `csrf_token` do formuláře ([CSRF token ve formuláři](#csrf-token-ve-formuláři)) |
| `templates/meta.html` | metadata stránky do `<head>` ([Metadata stránky](#metadata-stránky-templatesmetahtml)) |
| `templates/niceprice.tmpl` | formátování ceny: `[% INCLUDE templates/niceprice.tmpl price=1234.5 round=2 currency="Kč" %]` (používá filtr `niceprice`; `currency` se vypisuje jako HTML) |
| `templates/taxprice.tmpl` | DPH obsažená v ceně s daní, výsledek do proměnné: `[% PROCESS templates/taxprice.tmpl tax=21 price=cena round=2 outputname='dph' %]` |
| `templates/LayoutErrorHeader.html`, `LayoutErrorBody.html` | layouty chybových stránek (`http.layout_error_*`) |

Kteroukoli z nich web přebije vlastním souborem stejné cesty (`webapps/<web>/templates/messenger.html`).

Šablony HTTP hlaviček (`templates/HttpHeader*.tmpl`) engine od verze 3.0.0 nemá — hlavičky sestavuje
`Libs::Web::printHttpHeader` ([10 — AJAX](10-ajax.md#typy-http-hlaviček)). Web, který měl vlastní
`templates/HttpHeader<Typ>.tmpl`, ji mít smí dál: engine ji pro daný typ použije (určuje stav, typ obsahu
a cache), cookie session a bezpečnostní hlavičky ale doplní sám.
