# Ukázky 08 — Vzhled

[← 07 — Zprávy uživateli](07-zpravy-uzivateli.md) · [Rozcestník](README.md) · další: [09 — Služby](09-sluzby.md)

Vzhled (Site) je modul v `Sites/<Název>/`: obal nad vykreslovacím API enginu se dvěma šablonami –
hlavičkou dokumentu a tělem stránky s menu. Stránka si ho nechá injektovat a tiskne přes něj. Referenční
popis: [07 — Vzhled](../07-vzhled-site.md).

## Kostra stránky

<!-- pwe-web: ukazky.web | prikaz -->
```bash
make module TYPE=page WEB=ukazky.web NAME=vzhled ARGS='--site Default'
```

Generátor založí `Pages/vzhled/vzhled.pm` s akcí `default`, šablony `main.html` a `msg.html` a texty
`rb.tmpl` a `rb_EN.tmpl`. Následující soubory je nahrazují celé, šablona `layout_bare.html` je nová.
Šablona `msg.html` zůstává, jak ji generátor založil — stránka nemá validaci a žádnou zprávu neukládá.

## Co stránka předvádí

### Vzhled webu

Vzhled `Default` založil generátor spolu s webem a kapitola [00 — Založení webu](00-zalozeni-webu.md) do
něj doplnila menu ukázek. Tvoří ho soubory v `Sites/Default/`:

| Soubor | Co v něm je |
| --- | --- |
| `Default.pm` | modul vzhledu, fasáda nad `Libs::Web`: drží cesty k layoutům, metoda `getDefaultTemplateValues` vrací proměnné pro každou šablonu a metody `printHtmlHeader`, `printHtmlLayout` a `printAjaxLayout` je přidávají k proměnným stránky; ostatní volání (`setMessenger`, `genTmpl`, `url`, …) předává enginu |
| `layout_header.html` | začátek dokumentu po `</head>`: jazyk (`<html lang>`), titulek, metadata a token pro `pwe.js` (`templates/meta.html`), styly a skripty z enginu a styl webu `static/css/site.css` |
| `layout_body.html` | `<body>`: menu, element `#messenger`, šablona stránky a patička (`layout_footer.html`) |
| `rb.tmpl`, `rb_EN.tmpl` | texty vzhledu: menu, titulky zpráv, patička |
| `ukazka.html` | rámeček jedné ukázky (kapitola 00) |

Úplný obsah modulu a layoutů, jak je generátor zakládá, je v referenční kapitole:
[Vzhled webu `Sites/Default`](../07-vzhled-site.md#vzhled-webu-sitesdefault--web-bez-databáze)
a [Layouty](../07-vzhled-site.md#layouty).

### Injektor Site_Default a vykreslení

Metoda `Site_Default` říká enginu, že stránka chce vzhled `Default`; engine jí ho při startu předá
a stránka si ho uloží do `$WEB`. `printHtmlHeader` pak tiskne `Sites/Default/layout_header.html`
a `printHtmlLayout` šablonu `layout_body.html`, která vloží šablonu stránky z proměnné `html_main`.
Vzhled musí web mít (vlastní modul, nebo název v `pwe.core_sites`), jinak engine stránku odregistruje.
Výsledkem je celá stránka: hlavička dokumentu, menu, místo pro zprávy, obsah a patička.

### Metadata dokumentu: setMeta

`setMeta` nastaví titulek, popis, klíčová slova, kanonickou adresu, `robots` a značky OpenGraph pro
aktuální request; volá se před vytištěním hlavičky. Hlavička vzhledu je vypíše (`templates/meta.html`
z enginu, vše přes `| html`) a v šablonách jsou k dispozici jako `meta.*`. Titulek této stránky najdeš
v záhlaví okna prohlížeče. Texty titulku a popisu jsou v `rb.tmpl` stránky a akce je čte voláním
`$WEB->rb(klíč)` — titulek je tak v každém jazyce jiný.

### Layout těla stránky

`Sites/Default/layout_body.html` je obyčejná šablona: menu, element `#messenger` pro zprávy, obsah
stránky (`INCLUDE $html_main`) a patička. Tady se mění vzhled celého webu; styly jsou ve
`static/css/site.css`. Aktivní položku menu určuje proměnná `idp`, kterou stránka nastavuje metodou
`setIDP`.

### Jiný layout pro jednu akci

Proměnná `layout_body` předaná metodě `printHtmlLayout` nahradí výchozí layout vzhledu – například pro
tiskovou verzi nebo stránku bez menu. Akce `bare` tak vykreslí tutéž šablonu stránky v layoutu
`Pages/vzhled/layout_bare.html`. Celý jiný vzhled (jiná hlavička, jiné styly) je samostatný modul
v `Sites/`, typicky odvozený od výchozího; příklad je vzhled `Responsive` z enginu
([07 — Vzhled, Odvozený vzhled](../07-vzhled-site.md#odvozený-vzhled-druhý-vzhled-s-rodičem)).

## Soubory stránky

<!-- pwe-web: ukazky.web | soubor Pages/vzhled/vzhled.pm -->
```perl
package Pages::vzhled::vzhled;

=head1 NAME

Pages::vzhled::vzhled - ukazka: vzhled webu (modul Site, layout, metadata dokumentu setMeta, jiny layout pro jednu akci)

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Ukazkova stranka. Registrovane akce (?page=vzhled&func=...):
      default - vykresli stranku (nastavi metadata dokumentu)
      bare    - tataz stranka s jinym layoutem tela (Pages/vzhled/layout_bare.html)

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
    $self->{'func'}->{'bare'}    = [];

    bless $self, $class;
    return $self;
}

=head2 B<[Private] Site_Default($site)>

    Injektaz vzhledu Sites::Default (vola loader) - $WEB je od te chvile vzhled webu.

=cut

sub Site_Default {
    my ($self, $input) = @_;
    $WEB = $input;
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
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Sites::Default::Default;
}

=head2 B<[Public] default()>

    Vykresli stranku ukazky ve vychozim layoutu vzhledu.

=cut

sub default {
    my $self = shift;
    return $self->show();
}

=head2 B<[Private] show(%tmpl)>

    Spolecne vykresleni stranky: nastavi metadata dokumentu (titulek a popis z textu rb, robots)
    a vytiskne hlavicku a layout vzhledu; %tmpl jsou promenne sablony (napr. jiny layout_body).

=cut

sub show {
    my ($self, %tmpl) = @_;

    $WEB->setIDP("vzhled");

    # Metadata dokumentu se nastavuji pred vytistenim hlavicky; Sites/Default/layout_header.html je
    # vypise (vse pres filtr html). Texty jsou z rb.tmpl stranky: $WEB->rb(klic) je cte v kodu Perlu.
    $WEB->setMeta(
        title       => $WEB->rb('meta_title'),
        description => $WEB->rb('meta_description'),
        robots      => 'noindex',
    );

    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();    # Sites/Default/layout_header.html: zacatek dokumentu po </head>
    $WEB->printHtmlLayout(      # Sites/Default/layout_body.html: <body>, menu, messenger, html_main, paticka
        html_main => "Pages/vzhled/main.html",
        %tmpl,
    );
    return;
}

=head2 B<[Public] bare()>

    Tataz stranka s jinym layoutem tela: promenna layout_body nahradi vychozi layout vzhledu.

=cut

sub bare {
    my $self = shift;
    return $self->show(layout_body => "Pages/vzhled/layout_bare.html");
}

1;
```

Šablona stránky; hodnoty nastavené voláním `setMeta` čte z proměnné `meta`:

<!-- pwe-web: ukazky.web | soubor Pages/vzhled/main.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]
<h1 class="border-bottom pb-2 mb-3">[% rb.h1 %]</h1>
<p class="lead">[% rb.intro %]</p>

[% WRAPPER Sites/Default/ukazka.html title=rb.site_title %]
<p class="mb-0">[% rb.site_result %]</p>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.meta_title_box %]
<dl class="mb-0">
  <dt>title</dt><dd>[% meta.title | html %]</dd>
  <dt>description</dt><dd>[% meta.description | html %]</dd>
  <dt>robots</dt><dd class="mb-0">[% meta.robots | html %]</dd>
</dl>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.layout_title %]
<p class="mb-0">[% rb.layout_result %]</p>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.bare_title %]
<p class="mb-0"><a class="btn btn-primary" href="[% pwe.url(page='vzhled', func='bare') | html %]">[% rb.bare_link %]</a></p>
[% END %]
```

Layout těla stránky pro akci `bare`. Začíná značkou `<body>` a končí `</html>` — hlavičku dokumentu před
ním tiskne `printHtmlHeader`. Element `#messenger` a `INCLUDE $html_main` musí mít každý layout:

<!-- pwe-web: ukazky.web | soubor Pages/vzhled/layout_bare.html -->
```html
<body class="bg-body-tertiary">
[% PROCESS templates/resource_bundle.tmpl %]
<div class="container py-4">
  <p><a class="btn btn-sm btn-outline-primary" href="[% pwe.url(page='vzhled', func='default') | html %]">[% rb.bare_back %]</a></p>
  <div id="messenger">[% messenger %]</div>
  [% INCLUDE $html_main %]
</div>
</body>
</html>
```

Texty stránky včetně titulku a popisu dokumentu (`rb.meta_title`, `rb.meta_description`):

<!-- pwe-web: ukazky.web | soubor Pages/vzhled/rb.tmpl -->
```text
[% # RESOURCE BUNDLE (CZE) - ukazka: vzhled %]

[% SET rb.h1 = "Vzhled" %]
[% SET rb.intro = "Vzhled (Site) je modul v <code>Sites/&lt;Název&gt;/</code>: obal nad vykreslovacím API enginu se dvěma šablonami &ndash; hlavičkou dokumentu a tělem stránky s menu. Stránka si ho nechá injektovat a tiskne přes něj." %]
[% SET rb.meta_title = "Vzhled webu" %]
[% SET rb.meta_description = "Ukázková stránka PWE: modul vzhledu, layout a metadata dokumentu." %]

[% SET rb.site_title = "Injektor Site_Default a vykreslení" %]
[% SET rb.site_result = "Výsledkem je celá tato stránka: hlavička dokumentu, menu, místo pro zprávy, obsah a patička." %]

[% SET rb.meta_title_box = "Metadata dokumentu: setMeta" %]

[% SET rb.layout_title = "Layout těla stránky" %]
[% SET rb.layout_result = "Menu nahoře a patička dole jsou ze šablony <code>Sites/Default/layout_body.html</code>." %]

[% SET rb.bare_title = "Jiný layout pro jednu akci" %]
[% SET rb.bare_link = "Zobrazit tuto stránku bez menu" %]
[% SET rb.bare_back = "&larr; Zpět do výchozího layoutu" %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

<!-- pwe-web: ukazky.web | soubor Pages/vzhled/rb_EN.tmpl -->
```text
[% # RESOURCE BUNDLE (EN) - example: site layout %]

[% SET rb.h1 = "Site layout" %]
[% SET rb.intro = "A site layout (Site) is a module in <code>Sites/&lt;Name&gt;/</code>: a wrapper over the rendering API of the engine with two templates &ndash; the document head and the page body with the menu. A page has it injected and prints through it." %]
[% SET rb.meta_title = "Site layout" %]
[% SET rb.meta_description = "A PWE example page: the site module, the layout and document metadata." %]

[% SET rb.site_title = "The Site_Default injector and rendering" %]
[% SET rb.site_result = "The result is this whole page: the document head, the menu, the place for messages, the content and the footer." %]

[% SET rb.meta_title_box = "Document metadata: setMeta" %]

[% SET rb.layout_title = "The page body layout" %]
[% SET rb.layout_result = "The menu at the top and the footer at the bottom come from the <code>Sites/Default/layout_body.html</code> template." %]

[% SET rb.bare_title = "A different layout for one action" %]
[% SET rb.bare_link = "Show this page without the menu" %]
[% SET rb.bare_back = "&larr; Back to the default layout" %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

## Ověření

<!-- pwe-web: ukazky.web | overeni -->
| Request | Stav | Odpověď obsahuje | Odpověď neobsahuje |
| --- | --- | --- | --- |
| `page=vzhled&func=default` | 200 | `<title>Vzhled webu \| Ukázky PWE</title>` `<meta name="description" content="Ukázková stránka PWE: modul vzhledu, layout a metadata dokumentu.">` `<meta name="robots" content="noindex">` `<h1 class="border-bottom pb-2 mb-3">Vzhled</h1>` `<dt>robots</dt><dd class="mb-0">noindex</dd>` `<nav class="navbar` `dropdown-item active` `pwe-footer` `</html>` | `bg-body-tertiary">` |
| `page=vzhled&func=bare` | 200 | `<title>Vzhled webu \| Ukázky PWE</title>` `<meta name="robots" content="noindex">` `<body class="bg-body-tertiary">` `Zpět do výchozího layoutu` `<div id="messenger"></div>` `<h1 class="border-bottom pb-2 mb-3">Vzhled</h1>` `</html>` | `<nav class="navbar` `pwe-footer` |
| `page=vzhled&func=bare&title=%3Cscript%3Ealert(1)%3C%2Fscript%3E` | 200 | `<title>Vzhled webu \| Ukázky PWE</title>` | `<script>alert(1)` |
| `page=default&func=default` | 200 | `<title>Ukázky PWE</title>` | `<meta name="robots"` |
| `page=default&func=setlanguage&lang=EN` | 200 | `<html lang="en"` | |
| `page=vzhled&func=default` | 200 | `<title>Site layout \| Ukázky PWE</title>` `<meta name="description" content="A PWE example page: the site module, the layout and document metadata.">` `<dd>Site layout</dd>` | `Vzhled webu` |
| `page=vzhled&func=bare` | 200 | `Back to the default layout` | `<nav class="navbar` |

---

Další: [09 — Služby](09-sluzby.md)
