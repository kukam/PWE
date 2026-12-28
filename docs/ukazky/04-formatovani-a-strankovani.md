# Ukázky 04 — Formátování a stránkování

[← 03 — Šablony a texty](03-sablony-a-texty.md) · [Rozcestník](README.md) · další: [05 — Formuláře](05-formulare.md)

Čísla, částky a data vypisují filtry šablon podle jazyka requestu, tvar množného čísla vybírá
`pwe.plural`, hodnoty do textu dosazuje `pwe.rb` a stránkování libovolného seznamu počítá
`$WEB->paginate`. Referenční popis: [06 — Šablony a i18n](../06-sablony-a-i18n.md), oddíl
[Čísla, měna a datum podle jazyka](../06-sablony-a-i18n.md#čísla-měna-a-datum-podle-jazyka).

## Kostra stránky

<!-- pwe-web: ukazky.web | prikaz -->
```bash
make module TYPE=page WEB=ukazky.web NAME=format ARGS='--site Default'
```

Generátor založí `Pages/format/format.pm` s akcí `default`, šablony `main.html` a `msg.html` a texty
`rb.tmpl` a `rb_EN.tmpl`. Následující soubory je nahrazují celé.

## Co stránka předvádí

Stránka má jedinou akci `default` se dvěma nepovinnými parametry: `p` (číslo strany seznamu) a `name`
(jméno do pozdravu). Po přepnutí jazyka v menu se čísla, data i texty vypíšou podle druhého jazyka.

### Stránkování seznamu: paginate a pagination.html

`$WEB->paginate(total => …, per_page => …, page => …)` spočítá stránkování pro jakýkoli seznam — pole
v paměti (zde čtrnáct vrcholů po pěti na stranu) i dotaz do databáze (`offset` a `limit` z výsledku).
Číslo strany smí být cokoli, mimo rozsah se ořízne (`p=99` je poslední strana); parametr `p` má přesto
pravidlo, aby se do akce nedostala hodnota, kterou nečeká. Když pravidlo neprojde, metoda `error`
vykreslí první stranu a chybu ukáže v messengeru.

Šablona enginu `templates/pagination.html` z výsledku vykreslí odkazy: `pager` je výsledek `paginate`,
`param` název parametru s číslem strany a `args` ostatní parametry adresy. Rozsah zobrazených položek
(`pager.first`, `pager.last`, `pager.total`) vypisuje text `rb.format.range`. Výšku a datum ve
sloupcích tisknou filtry `number` a `date`.

### Filtry number, money a date

Filtr `number` vypíše číslo s oddělovači tisíců a desetinných míst podle jazyka requestu (argument =
počet desetinných míst), `money` částku se symbolem měny a `date` datum z databáze nebo epochu (`date`,
`datetime`, `time` nebo vlastní vzor):

| Výraz v šabloně | Čeština | Angličtina |
| --- | --- | --- |
| `1234567 \| number` | 1 234 567 | 1,234,567 |
| `1234.5 \| number(2)` | 1 234,50 | 1,234.50 |
| `1234.5 \| money('CZK')` | 1 234,50 Kč | CZK 1,234.50 |
| `1234.5 \| money('EUR')` | 1 234,50 € | €1,234.50 |
| `'2026-03-05 07:08:09' \| date` | 5. 3. 2026 | 5 March 2026 |
| `'2026-03-05 07:08:09' \| date('datetime')` | 5. 3. 2026 07:08 | 5 March 2026 07:08 |

Mezery uvnitř čísla a před symbolem měny jsou nedělitelné. Výstup tvoří jen číslice, oddělovače
a texty ze zvyklostí jazyka, filtr `html` za nimi být nemusí; hodnota, která číslo nebo datum není,
dá prázdný řetězec. Zvyklosti jde upravit v konfiguraci (`http.locale`).

### Množné číslo: pwe.plural

Tvary množného čísla jsou v `rb.tmpl` jako pole: čeština má tři (1, 2 až 4, ostatní), angličtina dva.
`pwe.plural(počet, tvary)` vybere tvar podle počtu a jazyka requestu a místo `%d` dosadí číslo vypsané
jako filtrem `number`. V kódu stránky dělá totéž `$WEB->plural`.

### Text s hodnotami: pwe.rb

Místa `%{název}` v textu nahradí `pwe.rb('klíč', název = hodnota)` hodnotami z volání — pořadí slov tak
určuje překlad, ne šablona. Klíč se píše bez prefixu `rb.` (`pwe.rb('format.hello', …)` čte text
`rb.format.hello`). Výsledek je text bez escapování, do stránky proto patří přes `| html`. Zkus odeslat
`<b>Eva</b>`. V kódu stránky vrací stejný text `$WEB->rb` (předmět e-mailu, odpověď JSON).

## Soubory stránky

Modul stránky: seznam v paměti, pravidla pro nepovinné parametry a výpočet stránkování v metodě `show`:

<!-- pwe-web: ukazky.web | soubor Pages/format/format.pm -->
```perl
package Pages::format::format;

=head1 NAME

Pages::format::format - ukazka: formatovani a strankovani (filtry number, money a date, mnozne cislo, text s hodnotami, paginate)

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

# Seznam v pameti misto dotazu do databaze: nazev, vyska v metrech, datum prvniho vystupu
my @PEAKS = (
    ['Mount Everest', 8849, '1953-05-29'],
    ['K2',            8611, '1954-07-31'],
    ['Kangchenjunga', 8586, '1955-05-25'],
    ['Lhotse',        8516, '1956-05-18'],
    ['Makalu',        8485, '1955-05-15'],
    ['Cho Oyu',       8188, '1954-10-19'],
    ['Dhaulagiri',    8167, '1960-05-13'],
    ['Manaslu',       8163, '1956-05-09'],
    ['Nanga Parbat',  8126, '1953-07-03'],
    ['Annapurna',     8091, '1950-06-03'],
    ['Gasherbrum I',  8080, '1958-07-05'],
    ['Broad Peak',    8051, '1957-06-09'],
    ['Gasherbrum II', 8035, '1956-07-07'],
    ['Shishapangma',  8027, '1964-05-02'],
);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Ukazkova stranka. Registrovane akce (?page=format&func=...):
      default - vykresli stranku; nepovinne parametry p (cislo strany seznamu) a name (jmeno
                do textu s hodnotami) maji pravidla, pri chybe se vola error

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

    # nepovinne parametry: pravidlo plati jen pro vyplnenou hodnotu
    $self->{'rules'}->{'default'}->{'p'}    = [['is_regx', 'error_p',    'parameter', qr/\A[0-9]{1,4}\z/]];
    $self->{'rules'}->{'default'}->{'name'} = [['is_regx', 'error_name', 'parameter', qr/\A[^\x00-\x1f\x7f]{1,60}\z/]];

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

    Vykresli stranku ukazky: stranu seznamu podle parametru p a text se jmenem z parametru
    name (oba prosly pravidly).

=cut

sub default {
    my $self = shift;
    return $self->show($USER->getParam("p", 0, 1), $USER->getParam("name", 0, ''));
}

=head2 B<[Private] show($page,$name)>

    Spolecne vykresleni stranky (layout vzhledu + Pages/format/main.html): $page = cislo
    strany seznamu, $name = jmeno do textu s hodnotami.

=cut

sub show {
    my ($self, $page, $name) = @_;

    # Vypocet strankovani: strana mimo rozsah se orizne (p=99 je posledni strana).
    my $pager = $WEB->paginate(total => scalar(@PEAKS), per_page => 5, page => $page);

    # Rez seznamu podle vysledku; dotaz do databaze by dostal LIMIT $pager->{limit} OFFSET $pager->{offset}.
    my @rows = map { +{name => $_->[0], height => $_->[1], ascent => $_->[2]} } @PEAKS[$pager->{'offset'} .. $pager->{'last'} - 1];

    $WEB->setIDP("format");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(
        html_main => "Pages/format/main.html",
        pager     => $pager,
        rows      => \@rows,
        name      => $name,
        visits    => 1234567,                  # cele cislo
        price     => 1234.5,                   # castka
        updated   => '2026-03-05 07:08:09',    # datum a cas tak, jak je vraci databaze
        counts    => [0, 1, 2, 5, 1500],       # pocty pro mnozne cislo
    );
    return;
}

=head2 B<[Public] error($error)>

    Chyby validace (pole klicu error_*): ulozi je do messengeru a vykresli stranku s vychozimi
    hodnotami (prvni strana, bez jmena) - hodnoty, ktere neprosly pravidly, se nepouziji.

=cut

sub error {
    my ($self, $error) = @_;

    $WEB->setMessenger("Pages/format/msg.html", msg_error => $error);
    return $self->show(1, '');
}

1;
```

Šablona stránky: tabulka se stránkováním, filtry, množné číslo a text s hodnotami:

<!-- pwe-web: ukazky.web | soubor Pages/format/main.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]
<h1 class="border-bottom pb-2 mb-3">[% rb.h1 %]</h1>
<p class="lead">[% rb.intro %]</p>

[% WRAPPER Sites/Default/ukazka.html title=rb.pager_title %]
<table class="table table-sm">
  <thead>
    <tr><th>[% rb.pager_name %]</th><th class="text-end">[% rb.pager_height %]</th><th class="text-end">[% rb.pager_ascent %]</th></tr>
  </thead>
  <tbody>
    [% FOREACH row IN rows %]
    <tr><td>[% row.name | html %]</td><td class="text-end">[% row.height | number %] m</td><td class="text-end">[% row.ascent | date %]</td></tr>
    [% END %]
  </tbody>
</table>
<p class="text-body-secondary">[% pwe.rb('format.range', first = pager.first, last = pager.last, total = pager.total) | html %]</p>
[% INCLUDE templates/pagination.html pager = pager param = "p" args = { page => "format", func => "default" } class = "mb-0" %]
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.filters_title %]
<table class="table table-sm mb-0">
  <tbody>
    <tr><td><code>visits | number</code></td><td class="text-end">[% visits | number %]</td></tr>
    <tr><td><code>price | number(2)</code></td><td class="text-end">[% price | number(2) %]</td></tr>
    <tr><td><code>price | money('CZK')</code></td><td class="text-end">[% price | money('CZK') %]</td></tr>
    <tr><td><code>price | money('EUR')</code></td><td class="text-end">[% price | money('EUR') %]</td></tr>
    <tr><td><code>updated | date</code></td><td class="text-end">[% updated | date %]</td></tr>
    <tr><td><code>updated | date('datetime')</code></td><td class="text-end">[% updated | date('datetime') %]</td></tr>
  </tbody>
</table>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.plural_title %]
<ul class="mb-0">
  [% FOREACH n IN counts %]
  <li>[% pwe.plural(n, rb.format.items) | html %]</li>
  [% END %]
</ul>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.hello_title %]
[% SET who = name.length ? name : rb.hello_guest %]
<p id="format-hello" class="fs-5">[% pwe.rb('format.hello', name = who) | html %]</p>
<form action="[% script_name | html %]#format-hello" method="GET" class="row g-2 mb-0">
  <input type="hidden" name="page" value="format" />
  <input type="hidden" name="func" value="default" />
  <div class="col"><input type="text" class="form-control" name="name" maxlength="60" value="[% name | html %]" aria-label="[% rb.hello_label %]" /></div>
  <div class="col-auto"><button type="submit" class="btn btn-primary">[% rb.hello_submit %]</button></div>
</form>
[% END %]
```

Šablona zprávy pro messenger:

<!-- pwe-web: ukazky.web | soubor Pages/format/msg.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]

[% INCLUDE templates/messenger.html %]
```

Texty stránky. Pole `rb.format.items` drží tvary množného čísla, `rb.format.hello` a `rb.format.range`
texty s místy pro hodnoty:

<!-- pwe-web: ukazky.web | soubor Pages/format/rb.tmpl -->
```text
[% # RESOURCE BUNDLE (CZE) - ukazka: formatovani a strankovani %]

[% SET rb.h1 = "Formátování a stránkování" %]
[% SET rb.intro = "Čísla, částky a data vypisují filtry šablon podle jazyka requestu, tvar množného čísla vybírá <code>pwe.plural</code>, hodnoty do textu dosazuje <code>pwe.rb</code> a stránkování libovolného seznamu počítá <code>\$WEB-&gt;paginate</code>. Po přepnutí jazyka v menu se čísla, data i texty vypíšou podle druhého jazyka." %]

[% SET rb.pager_title = "Stránkování seznamu: paginate a pagination.html" %]
[% SET rb.pager_name = "Vrchol" %]
[% SET rb.pager_height = "Výška" %]
[% SET rb.pager_ascent = "První výstup" %]

[% SET rb.filters_title = "Filtry number, money a date" %]

[% SET rb.plural_title = "Množné číslo: pwe.plural" %]
[% SET rb.format.items = ["%d položka", "%d položky", "%d položek"] %]

[% SET rb.hello_title = "Text s hodnotami: pwe.rb" %]
[% SET rb.hello_guest = "návštěvníku" %]
[% SET rb.hello_label = "Jméno" %]
[% SET rb.hello_submit = "Pozdravit" %]
[% SET rb.format.hello = "Dobrý den, %{name}!" %]
[% SET rb.format.range = "Položky %{first} až %{last} z %{total}" %]

[% SET rb.msg.error_p = "Číslo strany smí mít nejvýše čtyři číslice." %]
[% SET rb.msg.error_name = "Jméno smí mít 1 až 60 bajtů a nesmí obsahovat řídicí znaky." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

Angličtina má jen dva tvary množného čísla a jiné pořadí slov:

<!-- pwe-web: ukazky.web | soubor Pages/format/rb_EN.tmpl -->
```text
[% # RESOURCE BUNDLE (EN) - example: formatting and pagination %]

[% SET rb.h1 = "Formatting and pagination" %]
[% SET rb.intro = "Numbers, amounts and dates are printed by template filters according to the language of the request, <code>pwe.plural</code> picks the plural form, <code>pwe.rb</code> puts values into a text and <code>\$WEB-&gt;paginate</code> calculates the pagination of any list. Switch the language in the menu: numbers, dates and texts are printed the other way." %]

[% SET rb.pager_title = "Paginating a list: paginate and pagination.html" %]
[% SET rb.pager_name = "Peak" %]
[% SET rb.pager_height = "Height" %]
[% SET rb.pager_ascent = "First ascent" %]

[% SET rb.filters_title = "The number, money and date filters" %]

[% SET rb.plural_title = "Plural forms: pwe.plural" %]
[% SET rb.format.items = ["%d item", "%d items"] %]

[% SET rb.hello_title = "A text with values: pwe.rb" %]
[% SET rb.hello_guest = "visitor" %]
[% SET rb.hello_label = "Name" %]
[% SET rb.hello_submit = "Say hello" %]
[% SET rb.format.hello = "Hello, %{name}!" %]
[% SET rb.format.range = "Items %{first} to %{last} of %{total}" %]

[% SET rb.msg.error_p = "The page number may have at most four digits." %]
[% SET rb.msg.error_name = "The name may have 1 to 60 bytes and must not contain control characters." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

## Ověření

Fragmenty s čísly jsou voleny tak, aby neobsahovaly nedělitelnou mezeru (`234,50</td>` místo celé
částky).

<!-- pwe-web: ukazky.web | overeni -->
| Request | Stav | Odpověď obsahuje | Odpověď neobsahuje |
| --- | --- | --- | --- |
| `page=format&func=default` | 200 | `Content-Type: text/html; charset=UTF-8` `<html lang="cs"` `</html>` `<h1 class="border-bottom pb-2 mb-3">Formátování a stránkování</h1>` `<td>Mount Everest</td>` `<td>Makalu</td>` `<td class="text-end">29. 5. 1953</td>` `Položky 1 až 5 z 14` `dropdown-item active` | `<td>Cho Oyu</td>` `alert-danger` `[%` `%]` |
| `page=format&func=default` | 200 | `<nav aria-label="Stránkování">` `<li class="page-item disabled"><span class="page-link" aria-hidden="true">&laquo;</span></li>` `<li class="page-item active" aria-current="page"><span class="page-link">1</span></li>` `<a class="page-link" rel="next" href="pwe.fcgi?page=format&amp;func=default&amp;p=2" aria-label="Další">` | `rel="prev"` |
| `page=format&func=default&p=2` | 200 | `<td>Cho Oyu</td>` `<td class="text-end">19. 10. 1954</td>` `<td>Annapurna</td>` `Položky 6 až 10 z 14` `<li class="page-item active" aria-current="page"><span class="page-link">2</span></li>` `rel="prev" href="pwe.fcgi?page=format&amp;func=default&amp;p=1"` `rel="next" href="pwe.fcgi?page=format&amp;func=default&amp;p=3"` | `<td>Makalu</td>` `<td>Gasherbrum I</td>` |
| `page=format&func=default&p=3` | 200 | `<td>Gasherbrum I</td>` `<td>Shishapangma</td>` `Položky 11 až 14 z 14` `<li class="page-item active" aria-current="page"><span class="page-link">3</span></li>` | `rel="next"` `<td>Annapurna</td>` |
| `page=format&func=default&p=99` | 200 | `<td>Shishapangma</td>` `Položky 11 až 14 z 14` | `alert-danger` |
| `page=format&func=default&p=0` | 200 | `<td>Mount Everest</td>` `Položky 1 až 5 z 14` | `alert-danger` |
| `page=format&func=default&p=abc` | 200 | `alert alert-danger` `Číslo strany smí mít nejvýše čtyři číslice.` `<td>Mount Everest</td>` | `<td>Cho Oyu</td>` |
| `page=format&func=default&p=12345` | 200 | `Číslo strany smí mít nejvýše čtyři číslice.` `Položky 1 až 5 z 14` | |
| `page=format&func=default&p=%3Cscript%3Ealert(1)%3C%2Fscript%3E` | 200 | `Číslo strany smí mít nejvýše čtyři číslice.` `<td>Mount Everest</td>` | `<script>alert(1)` |
| `page=format&func=default` | 200 | `234,50</td>` `Kč</td>` `€</td>` `<td class="text-end">5. 3. 2026</td>` `<td class="text-end">5. 3. 2026 07:08</td>` | `1,234` `March` |
| `page=format&func=default` | 200 | `<li>0 položek</li>` `<li>1 položka</li>` `<li>2 položky</li>` `<li>5 položek</li>` `500 položek</li>` | `%d` |
| `page=format&func=default` | 200 | `<p id="format-hello" class="fs-5">Dobrý den, návštěvníku!</p>` `name="name" maxlength="60" value=""` | `%{name}` |
| `page=format&func=default&name=Eva` | 200 | `<p id="format-hello" class="fs-5">Dobrý den, Eva!</p>` `name="name" maxlength="60" value="Eva"` | `návštěvníku!` |
| `page=format&func=default&p=2&name=Eva` | 200 | `Dobrý den, Eva!` `<td>Cho Oyu</td>` | |
| `page=format&func=default&name=%3Cb%3EEva%3C%2Fb%3E` | 200 | `Dobrý den, &lt;b&gt;Eva&lt;/b&gt;!` `value="&lt;b&gt;Eva&lt;/b&gt;"` | `<b>Eva</b>` |
| `page=format&func=default&name=%3Cscript%3Ealert(1)%3C%2Fscript%3E` | 200 | `Dobrý den, &lt;script&gt;alert(1)&lt;/script&gt;!` | `<script>alert(1)` |
| `page=format&func=default&name=radek%0Adruhy` | 200 | `alert alert-danger` `Jméno smí mít 1 až 60 bajtů a nesmí obsahovat řídicí znaky.` `Dobrý den, návštěvníku!` | `Dobrý den, radek` |
| `page=default&func=setlanguage&lang=EN` | 200 | `<html lang="en"` | |
| `page=format&func=default&p=2` | 200 | `Formatting and pagination</h1>` `<td class="text-end">8,188 m</td>` `<td class="text-end">19 October 1954</td>` `Items 6 to 10 of 14` `<nav aria-label="Pagination">` `aria-label="Previous"` `aria-label="Next"` | `Položky` `Stránkování` |
| `page=format&func=default` | 200 | `<td class="text-end">1,234,567</td>` `<td class="text-end">1,234.50</td>` `1,234.50</td>` `<td class="text-end">€1,234.50</td>` `<td class="text-end">5 March 2026</td>` `<td class="text-end">5 March 2026 07:08</td>` | `234,50` `5. 3. 2026` |
| `page=format&func=default&name=Eva` | 200 | `<li>0 items</li>` `<li>1 item</li>` `<li>2 items</li>` `<li>5 items</li>` `<li>1,500 items</li>` `<p id="format-hello" class="fs-5">Hello, Eva!</p>` | `položek` `Dobrý den` |
| `page=format&func=default&p=abc` | 200 | `The page number may have at most four digits.` `<p id="format-hello" class="fs-5">Hello, visitor!</p>` | |

---

Další: [05 — Formuláře](05-formulare.md)
