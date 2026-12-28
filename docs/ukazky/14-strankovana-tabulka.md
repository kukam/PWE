# Ukázky 14 — Stránkovaná tabulka

[← 13 — Entity](13-entity.md) · [Rozcestník](README.md) · další: [15 — Session v databázi](15-session-v-databazi.md)

Služba `DBTable` z enginu udělá z dotazu stránkovanou a řazenou tabulku: spočítá řádky, přidá
`ORDER BY` a `LIMIT` a dá šabloně data. Nic si neukládá: stranu, řazení a počet řádků nese adresa,
takže odkaz na tabulku jde poslat dál. Web ji povoluje v `pwe.core_services` (`DBTable`) — web
z generátoru s databází ji tam má. Referenční popis:
[09 — Stránkované tabulky](../09-databaze-a-entity.md#stránkované-tabulky-servicesdbtable).

## Kostra stránky

<!-- pwe-web: ukazky-db.web | prikaz -->
```bash
make module TYPE=page WEB=ukazky-db.web NAME=dbtable ARGS='--site Default --services DBTable'
```

Generátor založí stránku `Pages/dbtable/` se službou `DBTable` injektovanou metodou `Service_DBTable`.
Následující soubory nahrazují vygenerované celé; šablona `table.html` je nová.

## Co stránka předvádí

### genTable: dotaz, řazení a stránkování

`genTable` dostane dotaz bez slova `SELECT`, vázané hodnoty (`conditions`), výchozí řazení, seznam
sloupců, podle kterých smí návštěvník řadit (`ordercolumns`), a počet řádků na stránku. Vrátí hash
s řádky (`rows`) a údaji pro stránkování. Odkazy v záhlaví a pod tabulkou volají tutéž akci AJAXem
a překreslí jen element tabulky; každý nese celý stav tabulky a filtr stránky z volby `appendurl`.
Klikni na záhlaví sloupce nebo na číslo strany.

### Šablona tabulky

Tabulku kreslí šablona stránky: záhlaví sloupců vkládá `Services/DBTable/orderby.html`, stránkování
`pagination.html` (nebo jednodušší `pager.html`) ze služby. Hodnoty z databáze tiskne přes `| html`.
Šablona se používá i samostatně v AJAX odpovědi, proto si texty načítá sama.

### Pravidla pro parametry tabulky

Odkazy tabulky posílají parametry `tableid` (název tabulky), `gopage`, `ordercolumn` a `orderby`;
služba zná i `maxrow` a `nlimit`. Do `ORDER BY` se dostane jen sloupec ze seznamu `ordercolumns`
a počet řádků má horní mez. Pravidla stránky navíc request s jinou hodnotou rovnou odmítnou (400) —
poslední rámeček stránky má odkazy, které to předvedou.

## Soubory stránky

Akce `default` sestaví tabulku při každém requestu znovu; při AJAX requestu vrací jen šablonu tabulky:

<!-- pwe-web: ukazky-db.web | soubor Pages/dbtable/dbtable.pm -->
```perl
package Pages::dbtable::dbtable;

=head1 NAME

Pages::dbtable::dbtable - ukazka: sluzba DBTable - strankovana tabulka z dotazu, razeni podle povolenych sloupcu, AJAX

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $TABLE);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Stranka jen cte z tabulky peaks. Registrovana akce
    (?page=dbtable&func=...):
      default - strankovana a razena tabulka vrcholu (Services::DBTable), filtr podle parametru
                min; pri AJAX requestu vraci jen tabulku. Pri chybe vstupu vola error.

    Sluzba si nic neuklada: stranu, razeni i filtr nese adresa requestu.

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

    $self->{'func'}->{'default'}  = [];
    $self->{'error'}->{'default'} = "error";
    # Parametry, kterymi odkazy tabulky ridi sluzbu DBTable (razeni a strankovani): jen hodnoty,
    # ktere tabulka sama nabizi. Meze hlida i sluzba; pravidla navic odmitnou request s jinou hodnotou.
    # tableid = id tabulky v odkazech, tedy jeji nazev (volba name).
    $self->{'rules'}->{'default'}->{'tableid'}     = [['is_regx', 'error_table', 'parameter', qr/\Apeaks\z/]];
    $self->{'rules'}->{'default'}->{'gopage'}      = [['is_regx', 'error_table', 'parameter', qr/\A[1-9][0-9]{0,5}\z/]];
    $self->{'rules'}->{'default'}->{'maxrow'}      = [['is_regx', 'error_table', 'parameter', qr/\A(?:[1-9]|[1-4][0-9]|50)\z/]];
    $self->{'rules'}->{'default'}->{'nlimit'}      = [['is_regx', 'error_table', 'parameter', qr/\A(?:[1-9]|[1-4][0-9]|50)\z/]];
    $self->{'rules'}->{'default'}->{'ordercolumn'} = [['is_regx', 'error_table', 'parameter', qr/\A(?:name|range_name|height|first_ascent)\z/]];
    $self->{'rules'}->{'default'}->{'orderby'}     = [['is_regx', 'error_table', 'parameter', qr/\A(?:ASC|DESC)\z/]];

    # vlastni filtr stranky (odkazy tabulky ho nesou dal - volba appendurl)
    $self->{'rules'}->{'default'}->{'min'} = [['is_enum', 'error_min', 'parameter', 8000, 8100, 8500]];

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

=head2 B<[Private] Service_DBTable($service)>

    Injektaz sluzby DBTable z enginu (vola loader): strankovana a razena tabulka z dotazu.

=cut

sub Service_DBTable {
    my ($self, $input) = @_;
    $TABLE = $input;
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
    require Services::DBTable::DBTable;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Sites::Default::Default;
    $TABLE    = new Services::DBTable::DBTable;
}

=head2 B<[Public] default()>

    Sestavi tabulku vrcholu (genTable) a vykresli stranku; pri AJAX requestu (odkazy razeni
    a strankovani) vrati jen sablonu tabulky.

=cut

sub default {
    my $self = shift;

    my $min = $USER->getParam("min", 0, undef);    # filtr (overeny pravidlem is_enum)

    # Sluzba si nic neuklada: dotaz a hodnoty dostava pri kazdem volani, stranu a razeni cte
    # z adresy (odkazy tabulky je posilaji cele). Filtr proto musi byt v odkazech take - appendurl.
    my $table = $TABLE->genTable(
        name         => 'peaks',                                        # nazev = id tabulky v odkazech (tableid)
        page         => 'dbtable',
        func         => 'default',
        tmpl         => "Pages/dbtable/table.html",
        query        => "id, name, range_name, height, first_ascent FROM peaks WHERE height >= ?",
        conditions   => [defined($min) ? $min : 8000],                 # vazane hodnoty dotazu
        appendurl    => (defined($min) ? "min=$min" : ""),            # filtr v odkazech razeni a strankovani
        ordercolumn  => "height",
        ordercolumns => [qw(name range_name height first_ascent)],    # podle ceho smi navstevnik radit
        orderby      => "DESC",
        maxrow       => 5,
    );

    $WEB->setIDP("dbtable");
    if ($USER->getParam("ajax_request", 0, undef)) {

        # odkazy razeni a strankovani: prekresli se jen element tabulky
        $WEB->printHttpHeader(type => 'ajax');
        $WEB->printAjaxLayout(ajax_id => [$table->{'name'}], ajax_tmpl => [$table->{'tmpl'}], ajax_data => {table => $table});
        return;
    }

    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(
        html_main => "Pages/dbtable/main.html",
        table     => $table,
    );
    return;
}

=head2 B<[Public] error($error)>

    Chyby validace (pole klicu error_*): ulozi je do messengeru a vraci 400 - s neplatnymi
    parametry tabulky se dotaz neprovadi.

=cut

sub error {
    my ($self, $error) = @_;

    $WEB->setMessenger("Pages/dbtable/msg.html", msg_error => $error);
    return 400;
}

1;
```

Šablona stránky: filtr (formulář metodou GET), element tabulky s `id` rovným názvu tabulky a odkazy
s platnými i neplatnými parametry:

<!-- pwe-web: ukazky-db.web | soubor Pages/dbtable/main.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]
<h1 class="border-bottom pb-2 mb-3">[% rb.h1 %]</h1>
<p class="lead">[% rb.intro %]</p>

[% WRAPPER Sites/Default/ukazka.html title=rb.table_title %]
<form action="[% script_name | html %]" method="GET" class="row g-2 mb-3">
  <input type="hidden" name="page" value="dbtable" />
  <input type="hidden" name="func" value="default" />
  <div class="col">
    <select class="form-select" name="min" aria-label="[% rb.filter_label %]">
      [% FOREACH height IN [8000, 8100, 8500] %]
      <option value="[% height | html %]"[% IF table.conditions.0 == height %] selected[% END %]>[% rb.filter_label %]&nbsp;[% height | html %] m</option>
      [% END %]
    </select>
  </div>
  <div class="col-auto"><button type="submit" class="btn btn-primary">[% rb.filter_submit %]</button></div>
</form>
<div id="[% table.name | html %]" class="table-responsive">
  [% INCLUDE Pages/dbtable/table.html %]
</div>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.rules_title %]
<ul class="mb-0">
  <li><a href="[% pwe.url(page='dbtable', func='default', tableid=table.id, ordercolumn='name', orderby='ASC') | html %]">[% rb.rules_ok %]</a></li>
  <li><a href="[% pwe.url(page='dbtable', func='default', tableid=table.id, ordercolumn='(SELECT 1)') | html %]">[% rb.rules_bad_column %]</a> &rarr; 400</li>
  <li><a href="[% pwe.url(page='dbtable', func='default', tableid=table.id, maxrow=100000) | html %]">[% rb.rules_bad_maxrow %]</a> &rarr; 400</li>
</ul>
[% END %]
```

Šablona tabulky — vkládá ji stránka a samotnou ji vrací AJAX odpověď:

<!-- pwe-web: ukazky-db.web | soubor Pages/dbtable/table.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]
[% # Tabulka se vykresluje i samostatne (AJAX razeni a strankovani), proto si texty nacita sama. %]
[% SET enable_ajax = 1 %]
<table class="table table-striped table-sm align-middle">
  <thead>
    <tr>
      <th>[% INCLUDE Services/DBTable/orderby.html thname=rb.col_name ordercolumn="name" ajaxjson="$enable_ajax" %]</th>
      <th>[% INCLUDE Services/DBTable/orderby.html thname=rb.col_range ordercolumn="range_name" ajaxjson="$enable_ajax" %]</th>
      <th>[% INCLUDE Services/DBTable/orderby.html thname=rb.col_height ordercolumn="height" ajaxjson="$enable_ajax" %]</th>
      <th>[% INCLUDE Services/DBTable/orderby.html thname=rb.col_first ordercolumn="first_ascent" ajaxjson="$enable_ajax" %]</th>
    </tr>
  </thead>
  <tbody>
    [% FOREACH row IN table.rows %]
    <tr>
      <td>[% row.name | html %]</td>
      <td>[% row.range_name | html %]</td>
      <td>[% row.height | html %] m</td>
      <td>[% row.first_ascent | html %]</td>
    </tr>
    [% END %]
  </tbody>
</table>
<p class="small text-body-secondary">[% rb.table_rows %] <strong>[% table.rowcount | html %]</strong>, [% rb.table_page %] <strong>[% table.gopage | html %]</strong> / <span>[% table.endpage | html %]</span></p>
[% IF table.endpage > 1 %]
  [% INCLUDE "Services/DBTable/pagination.html" table = table, ajaxjson="$enable_ajax" %]
[% END %]
```

Šablona zprávy pro messenger:

<!-- pwe-web: ukazky-db.web | soubor Pages/dbtable/msg.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]

[% INCLUDE templates/messenger.html %]
```

Texty stránky:

<!-- pwe-web: ukazky-db.web | soubor Pages/dbtable/rb.tmpl -->
```text
[% # RESOURCE BUNDLE (CZE) - ukazka: strankovana tabulka (sluzba DBTable) %]

[% SET rb.h1 = "Stránkovaná tabulka" %]
[% SET rb.intro = "Služba <code>DBTable</code> z enginu udělá z dotazu stránkovanou a řazenou tabulku: spočítá řádky, přidá <code>ORDER BY</code> a <code>LIMIT</code> a dá šabloně data. Nic si neukládá: stranu, řazení a počet řádků nese adresa, takže odkaz na tabulku jde poslat dál. Web ji povoluje v <code>pwe.core_services</code> (<code>DBTable</code>)." %]

[% SET rb.table_title = "genTable: dotaz, řazení a stránkování" %]
[% SET rb.filter_label = "Výška alespoň" %]
[% SET rb.filter_submit = "Filtrovat" %]
[% SET rb.col_name = "Vrchol" %]
[% SET rb.col_range = "Pohoří" %]
[% SET rb.col_height = "Výška" %]
[% SET rb.col_first = "První výstup" %]
[% SET rb.table_rows = "Řádků:" %]
[% SET rb.table_page = "strana" %]

[% SET rb.rules_title = "Pravidla pro parametry tabulky" %]
[% SET rb.rules_ok = "řazení podle názvu vzestupně" %]
[% SET rb.rules_bad_column = "řazení podle výrazu, který tabulka nenabízí" %]
[% SET rb.rules_bad_maxrow = "100 000 řádků na stránku" %]

[% SET rb.msg.error_table = "Neplatný parametr tabulky." %]
[% SET rb.msg.error_min = "Neplatná hodnota filtru." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

<!-- pwe-web: ukazky-db.web | soubor Pages/dbtable/rb_EN.tmpl -->
```text
[% # RESOURCE BUNDLE (EN) - example: paged table (the DBTable service) %]

[% SET rb.h1 = "Paged table" %]
[% SET rb.intro = "The <code>DBTable</code> service from the engine turns a query into a paginated and sortable table: it counts the rows, adds <code>ORDER BY</code> and <code>LIMIT</code> and gives the template the data. It stores nothing: the page number, sorting and row count travel in the address, so a link to the table can be passed on. A web enables it in <code>pwe.core_services</code> (<code>DBTable</code>)." %]

[% SET rb.table_title = "genTable: query, sorting and pagination" %]
[% SET rb.filter_label = "Height at least" %]
[% SET rb.filter_submit = "Filter" %]
[% SET rb.col_name = "Peak" %]
[% SET rb.col_range = "Range" %]
[% SET rb.col_height = "Height" %]
[% SET rb.col_first = "First ascent" %]
[% SET rb.table_rows = "Rows:" %]
[% SET rb.table_page = "page" %]

[% SET rb.rules_title = "Rules for the table parameters" %]
[% SET rb.rules_ok = "sort by name, ascending" %]
[% SET rb.rules_bad_column = "sort by an expression the table does not offer" %]
[% SET rb.rules_bad_maxrow = "100,000 rows per page" %]

[% SET rb.msg.error_table = "Invalid table parameter." %]
[% SET rb.msg.error_min = "Invalid filter value." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

## Ověření

Řazení podle názvu se ověřuje jen na řádcích, které jsou ve všech databázích stejné: české řazení
MariaDB a MySQL řadí „Ch“ až za „H“.

<!-- pwe-web: ukazky-db.web | overeni -->
| Request | Stav | Odpověď obsahuje | Odpověď neobsahuje |
| --- | --- | --- | --- |
| `page=dbtable&func=default` | 200 | `<h1 class="border-bottom pb-2 mb-3">Stránkovaná tabulka</h1>` `<div id="peaks"` `tableid=peaks` `<td>Mount Everest</td>` `<td>K2</td>` `<td>Kangchenjunga</td>` `<td>Lhotse</td>` `<td>Makalu</td>` `Řádků: <strong>14</strong>, strana <strong>1</strong> / <span>3</span>` | `<td>Cho Oyu</td>` |
| `page=dbtable&func=default&tableid=peaks&ordercolumn=name&orderby=ASC` | 200 | `<td>Annapurna</td>` `<td>Broad Peak</td>` `tableid=peaks&amp;ordercolumn=name&amp;orderby=ASC&amp;gopage=3` `tableid=peaks&amp;ordercolumn=height&amp;orderby=` | `<td>Mount Everest</td>` |
| `page=dbtable&func=default&tableid=peaks&ordercolumn=name&orderby=ASC&gopage=3` | 200 | `<td>Manaslu</td>` `<td>Mount Everest</td>` `<td>Nanga Parbat</td>` `<td>Shishapangma</td>` `strana <strong>3</strong> / <span>3</span>` | `<td>Annapurna</td>` |
| `page=dbtable&func=default&tableid=peaks&gopage=3` | 200 | `<td>Gasherbrum I</td>` `<td>Broad Peak</td>` `<td>Gasherbrum II</td>` `<td>Shishapangma</td>` | `<td>Manaslu</td>` |
| `page=dbtable&func=default&tableid=peaks&ordercolumn=name&orderby=ASC&gopage=2&ajax_request=1` | 200 | `{"REPLACE":[{` `"ID":"peaks"` `K2` `Kangchenjunga` `Lhotse` `Makalu` `tableid=peaks&amp;ordercolumn=name&amp;orderby=ASC&amp;gopage=3` | `<html` `navbar` `Annapurna` |
| `page=dbtable&func=default&tableid=peaks&ordercolumn=id` | 400 | `Neplatný parametr tabulky.` | `<td>Mount Everest</td>` |
| `page=dbtable&func=default&tableid=peaks&ordercolumn=%28SELECT+1%29` | 400 | | `<td>Mount Everest</td>` |
| `page=dbtable&func=default&tableid=peaks&ordercolumn=name%3B+DROP+TABLE+peaks` | 400 | | `<td>Mount Everest</td>` |
| `page=dbtable&func=default&tableid=peaks&orderby=ASC%2C+1` | 400 | | `<td>Mount Everest</td>` |
| `page=dbtable&func=default&tableid=peaks&maxrow=0` | 400 | | `<td>Mount Everest</td>` |
| `page=dbtable&func=default&tableid=peaks&maxrow=100000` | 400 | | `<td>Mount Everest</td>` |
| `page=dbtable&func=default&tableid=peaks&gopage=0` | 400 | | `<td>Mount Everest</td>` |
| `page=dbtable&func=default&tableid=abc` | 400 | `Neplatný parametr tabulky.` | `<td>Mount Everest</td>` |
| `page=dbtable&func=default&min=7000` | 400 | `Neplatná hodnota filtru.` | `<td>Mount Everest</td>` |
| `page=dbtable&func=default&tableid=peaks&ordercolumn=%3Cscript%3Ealert%281%29%3C%2Fscript%3E` | 400 | | `<script>alert(1)</script>` |
| `page=dbtable&func=default&min=8500` | 200 | `<td>Mount Everest</td>` `<td>Lhotse</td>` `Řádků: <strong>4</strong>, strana <strong>1</strong> / <span>1</span>` `value="8500" selected` | `<td>Makalu</td>` |
| `page=dbtable&func=default&min=8100` | 200 | `tableid=peaks&amp;min=8100&amp;gopage=2` `Řádků: <strong>9</strong>` | |
| `page=dbtable&func=default&tableid=peaks&min=8100&gopage=2` | 200 | `<td>Cho Oyu</td>` `<td>Dhaulagiri</td>` `<td>Manaslu</td>` `<td>Nanga Parbat</td>` | `<td>Annapurna</td>` |
| `page=dbtable&func=default&tableid=peaks&gopage=2` | 200 | `<td>Cho Oyu</td>` `<td>Nanga Parbat</td>` `<td>Annapurna</td>` | `<td>Makalu</td>` |
| `page=dbtable&func=default&tableid=peaks&ordercolumn=first_ascent&orderby=ASC&maxrow=3` | 200 | `<td>Annapurna</td>` `tableid=peaks&amp;ordercolumn=first_ascent&amp;orderby=ASC&amp;maxrow=3&amp;gopage=2` `strana <strong>1</strong> / <span>5</span>` | `<td>K2</td>` |
| `page=default&func=setlanguage&lang=EN` | 200 | `<html lang="en"` | |
| `page=dbtable&func=default` | 200 | `Paged table</h1>` `Rows: <strong>14</strong>, page <strong>1</strong> / <span>3</span>` | `Řádků:` |
| `page=dao&func=default` | 200 | `Shishapangma</a>` | |

---

Další: [15 — Session v databázi](15-session-v-databazi.md)
