# Ukázky 12 — Databáze a DAO

[← 11 — Web s databází](11-web-s-databazi.md) · [Rozcestník](README.md) · další: [13 — Entity](13-entity.md)

Objekt `$DBI` drží spojení s databázemi z konfigurace (`dbi.db1` v `conf/database.conf`). Stránka `dao`
jen čte z tabulky `peaks`, kterou spolu s daty založila migrace schématu
([11 — Web s databází](11-web-s-databazi.md#migrace-schématu)). Referenční popis:
[09 — Nízkoúrovňové API](../09-databaze-a-entity.md#nízkoúrovňové-api-dbi) a
[09 — DAO bez entity](../09-databaze-a-entity.md#dao-bez-entity).

## Kostra stránky

<!-- pwe-web: ukazky-db.web | prikaz -->
```bash
make module TYPE=page WEB=ukazky-db.web NAME=dao ARGS='--site Default'
```

Generátor založí `Pages/dao/dao.pm`, šablony `main.html` a `msg.html` a texty `rb.tmpl` a `rb_EN.tmpl`.
Následující soubory je nahrazují celé.

## Co stránka předvádí

### Výběr s vázanými hodnotami

`$DBI->select(databáze, dotaz, hodnoty)`: dotaz se píše bez slova `SELECT` a hodnoty z requestu se
předávají jen polem vázaných hodnot — nikdy se nespojují do textu dotazu, takže není co napadnout
(SQL injection). Text dotazu se smí skládat jen z pevných řetězců. Zkus hledat `' OR 1=1 --` nebo `%`:
nenajde se nic, protože hodnota je pro databázi jen text. Znaky `%` a `_` mají v `LIKE` zvláštní
význam, proto je metoda `getPeaks` v hledaném textu označí únikovým znakem (`ESCAPE '!'`).

### Agregace a chyba dotazu

Dotaz může obsahovat cokoli, co umí databáze — agregace, spojení tabulek, poddotazy. Dotaz bez hodnot
dostane prázdné pole. Zda poslední dotaz skončil chybou, říká `$DBI->error(databáze)`, text chyby pro
log vrací `$DBI->getErrorMsg(databáze)`. Pro zápis jsou metody `insert`, `update`, `delete` a `commit`;
nepotvrzený zápis engine na konci requestu vrátí zpět.

### Řádek tabulky jako objekt DAO

`$DBI->getDAO(databáze, tabulka, id)` načte řádek podle primárního klíče jako objekt: sloupce jsou jeho
metody, `hasPrimaryValue()` říká, zda řádek existuje. Stejný objekt umí řádek i změnit (`flush`,
`commit`) — to ukazuje stránka [entity](13-entity.md). Klikni na název vrcholu v první tabulce.

## Soubory stránky

Parametry `min`, `q` a `id` mají pravidla; do dotazu jdou jen jako vázané hodnoty:

<!-- pwe-web: ukazky-db.web | soubor Pages/dao/dao.pm -->
```perl
package Pages::dao::dao;

=head1 NAME

Pages::dao::dao - ukazka: dotazy do databaze pres $DBI (vazane hodnoty, agregace, LIKE) a radek tabulky jako objekt DAO

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Stranka jen cte z tabulky peaks. Registrovana akce
    (?page=dao&func=...):
      default - vypis vrcholu podle parametru min (nejmensi vyska) a q (cast nazvu), souhrn
                podle pohori a detail vrcholu podle parametru id; pri chybe vstupu vola error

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
    # hodnoty, ktere jdou do dotazu, maji pravidla - a do dotazu se dostanou jen jako vazane hodnoty
    $self->{'rules'}->{'default'}->{'min'} = [['is_regx', 'error_min', 'parameter', qr/\A[0-9]{1,5}\z/]];
    $self->{'rules'}->{'default'}->{'q'}   = [['is_regx', 'error_q', 'parameter', qr/\A[^\x00-\x1f\x7f]{1,40}\z/]];
    $self->{'rules'}->{'default'}->{'id'}  = [['is_regx', 'error_id', 'parameter', qr/\A[1-9][0-9]{0,9}\z/]];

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

    Vykresli stranku podle parametru min, q a id (vsechny nepovinne, zkontrolovane pravidly).

=cut

sub default {
    my $self = shift;

    my $id = $USER->getParam("id", 0, undef);

    return $self->show(
        min  => $USER->getParam("min", 0, 8000),
        q    => $USER->getParam("q",   0, ''),
        id   => $id,
        peak => (defined($id) ? $self->getPeak($id) : undef),
    );
}

=head2 B<[Private] show(%tmpl)>

    Spolecne vykresleni stranky (layout vzhledu + Pages/dao/main.html): podle hodnot min a q
    z %tmpl (vychozi 8000 a prazdny retezec) nacte vrcholy, prida souhrn podle pohori.

=cut

sub show {
    my ($self, %tmpl) = @_;

    $tmpl{'min'} = 8000 unless (defined($tmpl{'min'}));
    $tmpl{'q'}   = ''   unless (defined($tmpl{'q'}));

    $WEB->setIDP("dao");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(
        html_main => "Pages/dao/main.html",
        peaks     => $self->getPeaks($tmpl{'min'}, $tmpl{'q'}),
        ranges    => $self->getRanges(),
        %tmpl,
    );
    return;
}

=head2 B<[Private] getPeaks($min,$q)>

    Vraci pole vrcholu (hashe id, name, range_name, height, first_ascent) s vyskou alespon $min,
    jejichz nazev obsahuje $q (prazdne $q = vsechny), od nejvyssiho.

=cut

sub getPeaks {
    my ($self, $min, $q) = @_;

    # Dotaz se pise bez uvodniho slova SELECT. Text dotazu se sklada jen z pevnych retezcu;
    # hodnoty z requestu jdou do pole vazanych hodnot (zastupny znak ?), nikdy do textu.
    my $query = "id, name, range_name, height, first_ascent FROM peaks WHERE height >= ?";
    my @bind  = ($min);

    if (length($q)) {

        # LIKE: znaky % a _ z hledaneho textu maji byt obycejne znaky, proto dostanou unikovy znak
        (my $like = lc($q)) =~ s/([!%_])/!$1/g;
        $query .= " AND LOWER(name) LIKE ? ESCAPE '!'";
        push(@bind, "%$like%");
    }
    $query .= " ORDER BY height DESC";

    my $SQL = $DBI->select("db1", $query, \@bind);    # vraci DBI statement handle
    my @peaks;
    while (my $row = $SQL->fetchrow_hashref()) {
        push(@peaks, $row);
    }
    $SQL->finish();

    return \@peaks;
}

=head2 B<[Private] getRanges()>

    Vraci souhrn podle pohori: pole hashu range_name, peaks (pocet vrcholu), highest (nejvyssi
    vyska) a first (rok prvniho vystupu v pohori).

=cut

sub getRanges {
    my $self = shift;

    my $SQL = $DBI->select("db1", "range_name, COUNT(*) AS peaks, MAX(height) AS highest, MIN(first_ascent) AS first FROM peaks GROUP BY range_name ORDER BY range_name", []);
    my @ranges;
    while (my $row = $SQL->fetchrow_hashref()) {
        push(@ranges, $row);
    }
    $SQL->finish();

    # chyba posledniho dotazu: $DBI->error("db1"), text pro log $DBI->getErrorMsg("db1")
    $LOG->error("dao: " . $DBI->getErrorMsg("db1")) if ($DBI->error("db1"));

    return \@ranges;
}

=head2 B<[Private] getPeak($id)>

    Vraci hash sloupcu vrcholu s primarnim klicem $id nacteneho jako objekt DAO; undef, kdyz
    takovy radek neni.

=cut

sub getPeak {
    my ($self, $id) = @_;

    # objekt DAO = jeden radek tabulky nacteny podle primarniho klice; sloupce jsou jeho metody
    my $PEAK = $DBI->getDAO("db1", "peaks", $id);
    return undef unless ($PEAK->hasPrimaryValue());    # radek s timto id neexistuje

    return {
        id           => $PEAK->getPrimaryValue(),
        name         => $PEAK->name(),
        range_name   => $PEAK->range_name(),
        height       => $PEAK->height(),
        first_ascent => $PEAK->first_ascent(),
    };
}

=head2 B<[Public] error($error)>

    Chyby validace (pole klicu error_*): zobrazi je v messengeru; pri AJAX requestu vrati 400,
    jinak vykresli stranku s vychozim filtrem (neplatne hodnoty se do dotazu nedostanou).

=cut

sub error {
    my ($self, $error) = @_;

    $WEB->setMessenger("Pages/dao/msg.html", msg_error => $error);
    return 400 if ($USER->getParam("ajax_request", 0, undef));
    return $self->show();
}

1;
```

Šablona stránky. Hodnoty z databáze i z requestu tiskne přes filtr `| html`:

<!-- pwe-web: ukazky-db.web | soubor Pages/dao/main.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]
<h1 class="border-bottom pb-2 mb-3">[% rb.h1 %]</h1>
<p class="lead">[% rb.intro %]</p>

[% WRAPPER Sites/Default/ukazka.html title=rb.select_title %]
<form action="[% script_name | html %]" method="GET" class="row g-2 mb-3">
  <input type="hidden" name="page" value="dao" />
  <input type="hidden" name="func" value="default" />
  <div class="col-4"><input type="text" class="form-control" name="min" maxlength="5" value="[% min | html %]" aria-label="[% rb.select_min %]" /></div>
  <div class="col"><input type="text" class="form-control" name="q" maxlength="40" value="[% q | html %]" placeholder="[% rb.select_q %]" aria-label="[% rb.select_q %]" /></div>
  <div class="col-auto"><button type="submit" class="btn btn-primary">[% rb.select_submit %]</button></div>
</form>
<table class="table table-sm mb-0">
  <thead>
    <tr><th>[% rb.col_name %]</th><th>[% rb.col_range %]</th><th class="text-end">[% rb.col_height %]</th></tr>
  </thead>
  <tbody>
    [% FOREACH row IN peaks %]
    <tr>
      <td><a href="[% pwe.url(page='dao', func='default', min=min, q=q, id=row.id) | html %]">[% row.name | html %]</a></td>
      <td>[% row.range_name | html %]</td>
      <td class="text-end">[% row.height | html %] m</td>
    </tr>
    [% END %]
    [% UNLESS peaks.size %]
    <tr><td colspan="3" class="text-body-secondary">[% rb.select_empty %]</td></tr>
    [% END %]
  </tbody>
</table>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.aggregate_title %]
<table class="table table-sm mb-0">
  <thead>
    <tr><th>[% rb.col_range %]</th><th class="text-end">[% rb.col_peaks %]</th><th class="text-end">[% rb.col_highest %]</th><th class="text-end">[% rb.col_first %]</th></tr>
  </thead>
  <tbody>
    [% FOREACH row IN ranges %]
    <tr>
      <td>[% row.range_name | html %]</td>
      <td class="text-end">[% row.peaks | html %]</td>
      <td class="text-end">[% row.highest | html %] m</td>
      <td class="text-end">[% row.first | html %]</td>
    </tr>
    [% END %]
  </tbody>
</table>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.dao_title %]
[% IF peak %]
<dl class="mb-0">
  <dt>[% rb.col_name %]</dt><dd>[% peak.name | html %]</dd>
  <dt>[% rb.col_range %]</dt><dd>[% peak.range_name | html %]</dd>
  <dt>[% rb.col_height %]</dt><dd>[% peak.height | html %] m</dd>
  <dt>[% rb.col_first %]</dt><dd class="mb-0">[% peak.first_ascent | html %]</dd>
</dl>
[% ELSIF id.defined %]
<p class="mb-0">[% rb.dao_missing %] <strong>[% id | html %]</strong></p>
[% ELSE %]
<p class="mb-0 text-body-secondary">[% rb.dao_hint %]</p>
[% END %]
[% END %]
```

Šablona zprávy pro messenger (chyby validace předané metodou `error`):

<!-- pwe-web: ukazky-db.web | soubor Pages/dao/msg.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]

[% INCLUDE templates/messenger.html %]
```

Texty stránky:

<!-- pwe-web: ukazky-db.web | soubor Pages/dao/rb.tmpl -->
```text
[% # RESOURCE BUNDLE (CZE) - ukazka: databaze - dotazy %]

[% SET rb.h1 = "Databáze: dotazy" %]
[% SET rb.intro = "Objekt <code>\$DBI</code> drží spojení s databázemi z konfigurace (<code>dbi.db1</code> v <code>conf/database.conf</code>). Tato stránka jen čte z tabulky <code>peaks</code>, kterou spolu s daty založila migrace schématu (<code>conf/&lt;profil&gt;.dbversion</code>)." %]

[% SET rb.select_title = "Výběr s vázanými hodnotami" %]
[% SET rb.select_min = "Nejmenší výška v metrech" %]
[% SET rb.select_q = "část názvu" %]
[% SET rb.select_submit = "Hledat" %]
[% SET rb.select_empty = "Žádný vrchol neodpovídá." %]
[% SET rb.col_name = "Vrchol" %]
[% SET rb.col_range = "Pohoří" %]
[% SET rb.col_height = "Výška" %]
[% SET rb.col_peaks = "Vrcholů" %]
[% SET rb.col_highest = "Nejvyšší" %]
[% SET rb.col_first = "První výstup" %]

[% SET rb.aggregate_title = "Agregace a chyba dotazu" %]

[% SET rb.dao_title = "Řádek tabulky jako objekt DAO" %]
[% SET rb.dao_hint = "Zatím není vybrán žádný vrchol." %]
[% SET rb.dao_missing = "Vrchol s tímto id neexistuje:" %]

[% SET rb.msg.error_min = "Nejmenší výška musí být číslo (nejvýše pět číslic)." %]
[% SET rb.msg.error_q = "Hledaný text smí mít nejvýše 40 bajtů a nesmí obsahovat řídicí znaky." %]
[% SET rb.msg.error_id = "Neplatné id vrcholu." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

<!-- pwe-web: ukazky-db.web | soubor Pages/dao/rb_EN.tmpl -->
```text
[% # RESOURCE BUNDLE (EN) - example: database - queries %]

[% SET rb.h1 = "Database: queries" %]
[% SET rb.intro = "The <code>\$DBI</code> object holds the connections to the databases from the configuration (<code>dbi.db1</code> in <code>conf/database.conf</code>). This page only reads from the <code>peaks</code> table, which was created together with its data by the schema migration (<code>conf/&lt;profile&gt;.dbversion</code>)." %]

[% SET rb.select_title = "A select with bound values" %]
[% SET rb.select_min = "Minimum height in metres" %]
[% SET rb.select_q = "part of the name" %]
[% SET rb.select_submit = "Search" %]
[% SET rb.select_empty = "No peak matches." %]
[% SET rb.col_name = "Peak" %]
[% SET rb.col_range = "Range" %]
[% SET rb.col_height = "Height" %]
[% SET rb.col_peaks = "Peaks" %]
[% SET rb.col_highest = "Highest" %]
[% SET rb.col_first = "First ascent" %]

[% SET rb.aggregate_title = "Aggregation and a query error" %]

[% SET rb.dao_title = "A table row as a DAO object" %]
[% SET rb.dao_hint = "No peak selected yet." %]
[% SET rb.dao_missing = "There is no peak with this id:" %]

[% SET rb.msg.error_min = "The minimum height must be a number (at most five digits)." %]
[% SET rb.msg.error_q = "The search text may have at most 40 bytes and must not contain control characters." %]
[% SET rb.msg.error_id = "Invalid peak id." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

## Ověření

<!-- pwe-web: ukazky-db.web | overeni -->
| Request | Stav | Odpověď obsahuje | Odpověď neobsahuje |
| --- | --- | --- | --- |
| `page=dao&func=default` | 200 | `<h1 class="border-bottom pb-2 mb-3">Databáze: dotazy</h1>` `Mount Everest</a>` `Shishapangma</a>` `<td class="text-end">10</td>` `<td class="text-end">4</td>` `<td class="text-end">1950</td>` `Zatím není vybrán žádný vrchol.` `dropdown-item active` | |
| `page=dao&func=default&q=ma` | 200 | `Makalu</a>` `Manaslu</a>` | `Lhotse</a>` |
| `page=dao&func=default&min=8500` | 200 | `Lhotse</a>` | `Makalu</a>` |
| `page=dao&func=default&q=%27+OR+1%3D1+--` | 200 | `Žádný vrchol neodpovídá.` `value="&#39; OR 1=1 --"` | `Mount Everest</a>` |
| `page=dao&func=default&q=%25` | 200 | `Žádný vrchol neodpovídá.` | `Mount Everest</a>` |
| `page=dao&func=default&q=_` | 200 | `Žádný vrchol neodpovídá.` | `Mount Everest</a>` |
| `page=dao&func=default&q=!` | 200 | `Žádný vrchol neodpovídá.` | `Mount Everest</a>` |
| `page=dao&func=default&q=%27%3B+DROP+TABLE+peaks%3B+--` | 200 | `Žádný vrchol neodpovídá.` | `Mount Everest</a>` |
| `page=dao&func=default&q=%3Cscript%3Ealert%281%29%3C%2Fscript%3E` | 200 | `value="&lt;script&gt;alert(1)&lt;/script&gt;"` `Žádný vrchol neodpovídá.` | `<script>alert(1)</script>` |
| `page=dao&func=default&q=%3Cscript%3Ealert%281%29%3C%2Fscript%3E%3Cb%3Eprilis+dlouhy+text%3C%2Fb%3E` | 200 | `Hledaný text smí mít nejvýše 40 bajtů` `Mount Everest</a>` | `<script>alert(1)</script>` |
| `page=dao&func=default&min=%3Cscript%3Ealert%281%29%3C%2Fscript%3E` | 200 | `Nejmenší výška musí být číslo` | `<script>alert(1)</script>` |
| `page=dao&func=default&id=2` | 200 | `<dd>K2</dd>` `<dd>Karakoram</dd>` `<dd>8611 m</dd>` `<dd class="mb-0">1954</dd>` | `Zatím není vybrán žádný vrchol.` |
| `page=dao&func=default&id=999` | 200 | `Vrchol s tímto id neexistuje: <strong>999</strong>` | |
| `page=dao&func=default&id=%3Cscript%3Ealert%281%29%3C%2Fscript%3E` | 200 | `Neplatné id vrcholu.` | `<script>alert(1)</script>` |
| `page=dao&func=default` | 200 | `Shishapangma</a>` | |
| `page=default&func=setlanguage&lang=EN` | 200 | `<html lang="en"` | |
| `page=dao&func=default&id=1` | 200 | `Database: queries</h1>` `<dd>Mount Everest</dd>` `A table row as a DAO object` | `Databáze: dotazy` |

---

Další: [13 — Entity](13-entity.md)
