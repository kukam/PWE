# Ukázky 02 — Validace vstupu

[← 01 — Stránka a akce](01-stranka-a-akce.md) · [Rozcestník](README.md) · další: [03 — Šablony a texty](03-sablony-a-texty.md)

Vstup se nekontroluje ručně v akci. Stránka v konstruktoru popíše, co akce očekává, a engine kontrolu
provede **před** jejím zavoláním; když vstup neprojde, zavolá místo akce metodu z atributu `error`.
Referenční popis: [05 — Validace vstupu](../05-validace.md).

## Kostra stránky

<!-- pwe-web: ukazky.web | prikaz -->
```bash
make module TYPE=page WEB=ukazky.web NAME=validace ARGS='--site Default'
```

Generátor založí `Pages/validace/validace.pm` s akcí `default`, šablony `main.html` a `msg.html`
a texty `rb.tmpl` a `rb_EN.tmpl`. Následující soubory je nahrazují celé.

## Co stránka předvádí

Stránka má formulář se čtyřmi poli (e-mail, věk, PSČ, přezdívka), který se metodou GET odesílá akci
`check`. Zkus odeslat prázdný formulář, věk 7 nebo přezdívku `admin`.

### Atributy defined a rules

Atribut `defined` vyjmenuje povinné parametry akce. Chybí-li některý (nebo je prázdný), dostane metoda
`error` klíč chyby `error_exist__<parametr>`.

Atribut `rules` drží pravidla pro hodnoty. Jedno pravidlo je pole
`[validátor, klíč chyby, 'parameter', další argumenty validátoru]`. Validátor bez prefixu je metoda
`Libs::Validate` (`is_email`, `is_integer`, `is_between`, `is_regx`, `is_enum`, …). Parametr může mít
pravidel víc — platí první, které neprojde (věk `abc` skončí na `is_integer`, věk 7 až na
`is_between`). Nevyplněný nepovinný parametr engine přeskočí: PSČ a přezdívka se kontrolují, jen když
je návštěvník vyplní.

Regulární výrazy kotvi `\A` a `\z` — znak `$` přijme i hodnotu s novým řádkem na konci.

### Vlastní validátor

Validátor s prefixem `Pages::` nebo `Services::` je metoda stránky či služby
(`Pages::validace::is_free_nick`). Dostane hodnotu parametru a vrací definovanou hodnotu, když je
v pořádku, jinak `undef`. Zde odmítá obsazené přezdívky `admin`, `root` a `pwe`.

### Metoda error a texty chyb

Metoda `error` dostane pole klíčů chyb. Předá je šabloně zprávy (`setMessenger`) a znovu vykreslí
formulář; při AJAX requestu (parametr `ajax_request`) vrací 400. Šablona `templates/messenger.html`
z enginu ke každému klíči vypíše text `rb.msg.<klíč>` z `rb.tmpl` stránky. Formulář se znovu vyplní
odeslanými hodnotami z proměnné `parameters` — vždy přes filtr `| html`.

Do akce `check` se request dostane jen s hodnotami, které kontrolou prošly. Každé nesplněné pravidlo
zapíše engine do logu jako varování (`[W] … Invalid rule: is_between age:7`); hodnoty hesel a tokenů
v logu maskuje.

## Soubory stránky

Modul stránky: atributy `defined`, `rules` a `error` v konstruktoru, akce `check`, metoda `error`
a vlastní validátor `is_free_nick`:

<!-- pwe-web: ukazky.web | soubor Pages/validace/validace.pm -->
```perl
package Pages::validace::validace;

=head1 NAME

Pages::validace::validace - ukazka: deklarativni validace vstupu (atributy defined, rules, error)

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Ukazkova stranka. Registrovane akce (?page=validace&func=...):
      default - vykresli stranku s formularem
      check   - zkontroluje formular (povinne parametry email a age, pravidla pro email, age, zip
                a nick); pri chybe vola error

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
    $self->{'func'}->{'check'}   = [];
    $self->{'error'}->{'check'}  = "error";    # metoda volana misto akce, kdyz vstup neprojde

    # povinne parametry: chybejici parametr = klic chyby error_exist__<parametr>
    $self->{'defined'}->{'check'} = {parameters => ['email', 'age']};

    # pravidla: [validator, klic chyby, 'parameter', dalsi argumenty validatoru].
    # Nevyplneny nepovinny parametr se preskakuje; u parametru plati prvni pravidlo, ktere neprojde.
    $self->{'rules'}->{'check'}->{'email'} = [['is_email', 'error_email', 'parameter']];
    $self->{'rules'}->{'check'}->{'age'}   = [['is_integer', 'error_age', 'parameter'], ['is_between', 'error_age_range', 'parameter', 18, 120]];
    $self->{'rules'}->{'check'}->{'zip'}   = [['is_regx', 'error_zip', 'parameter', qr/\A[0-9]{3} ?[0-9]{2}\z/]];
    $self->{'rules'}->{'check'}->{'nick'}  = [
        ['is_regx', 'error_nick', 'parameter', qr/\A[A-Za-z0-9_]{3,20}\z/],
        ['Pages::validace::is_free_nick', 'error_nick_taken', 'parameter'],
    ];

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

    Vykresli stranku ukazky s prazdnym formularem.

=cut

sub default {
    my $self = shift;
    return $self->show();
}

=head2 B<[Private] show(%tmpl)>

    Spolecne vykresleni stranky (layout vzhledu + Pages/validace/main.html); %tmpl jsou
    promenne sablony.

=cut

sub show {
    my ($self, %tmpl) = @_;

    $WEB->setIDP("validace");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(
        html_main => "Pages/validace/main.html",
        %tmpl,
    );
    return;
}

=head2 B<[Public] check()>

    Akce formulare: engine ji zavola jen tehdy, kdyz vstup prosel atributy defined a rules.

=cut

sub check {
    my $self = shift;

    # sem se request dostane jen s hodnotami, ktere prosly kontrolou
    my %value = map { $_ => $USER->getParam($_, 0, '') } qw(email age zip nick);

    return $self->show(checked => \%value);
}

=head2 B<[Public] error($error)>

    Chyby validace: $error je pole klicu chyb (napr. ['error_exist__email', 'error_age_range']).
    Zobrazi je v messengeru (texty rb.msg.<klic>) a znovu vykresli formular; pri AJAX requestu
    vraci 400.

=cut

sub error {
    my ($self, $error) = @_;

    $WEB->setMessenger("Pages/validace/msg.html", msg_error => $error);
    return 400 if ($USER->getParam("ajax_request", 0, undef));
    return $self->show(errors => $error);
}

=head2 B<[Public] is_free_nick($value)>

    Vlastni validator pro atribut rules (['Pages::validace::is_free_nick', 'error_nick_taken',
    'parameter']): vraci $value, kdyz prezdivka neni obsazena, jinak undef.

=cut

sub is_free_nick {
    my ($self, $value) = @_;

    # validator vraci definovanou hodnotu = v poradku, undef = chyba
    return undef if (grep { lc($value) eq $_ } qw(admin root pwe));
    return $value;
}

1;
```

Šablona stránky: formulář vyplněný hodnotami z `parameters`, výpis hodnot, které prošly, a seznam
klíčů chyb:

<!-- pwe-web: ukazky.web | soubor Pages/validace/main.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]
<h1 class="border-bottom pb-2 mb-3">[% rb.h1 %]</h1>
<p class="lead">[% rb.intro %]</p>

[% WRAPPER Sites/Default/ukazka.html title=rb.rules_title %]
<form action="[% script_name | html %]" method="GET">
  <input type="hidden" name="page" value="validace" />
  <input type="hidden" name="func" value="check" />
  [% FOREACH field IN ['email', 'age', 'zip', 'nick'] %]
  <div class="mb-2">
    <label class="form-label mb-0" for="validace-[% field | html %]">[% rb.field.$field %]</label>
    <input type="text" class="form-control" id="validace-[% field | html %]" name="[% field | html %]" value="[% parameters.$field | html %]" />
  </div>
  [% END %]
  <button type="submit" class="btn btn-primary">[% rb.form_submit %]</button>
</form>
[% IF checked %]
<div class="alert alert-success mt-3 mb-0" role="alert">
  [% rb.checked_ok %]
  <ul class="mb-0">
    [% FOREACH field IN ['email', 'age', 'zip', 'nick'] %]
    [% IF checked.$field.length %]<li><code>[% field | html %]</code> = [% checked.$field | html %]</li>[% END %]
    [% END %]
  </ul>
</div>
[% END %]
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.error_title %]
[% IF errors %]
<p>[% rb.error_keys %]</p>
<ul class="mb-0">
  [% FOREACH key IN errors %]
  <li><code>[% key | html %]</code></li>
  [% END %]
</ul>
[% ELSE %]
<p class="mb-0 text-body-secondary">[% rb.error_none %]</p>
[% END %]
[% END %]
```

Šablona zprávy pro messenger:

<!-- pwe-web: ukazky.web | soubor Pages/validace/msg.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]
[% # msg_error = pole klicu chyb; templates/messenger.html ke kazdemu vypise text rb.msg.<klic> %]
[% INCLUDE templates/messenger.html %]
```

Texty stránky. Klíče `rb.msg.error_*` jsou texty chyb validace, `rb.msg.error_exist__*` texty pro
chybějící povinné parametry:

<!-- pwe-web: ukazky.web | soubor Pages/validace/rb.tmpl -->
```text
[% # RESOURCE BUNDLE (CZE) - ukazka: validace vstupu %]

[% SET rb.h1 = "Validace vstupu" %]
[% SET rb.intro = "Vstup se nekontroluje ručně v akci. Stránka v konstruktoru popíše, co akce očekává, a engine kontrolu provede <strong>před</strong> jejím zavoláním; když vstup neprojde, zavolá místo akce metodu z atributu <code>error</code>." %]

[% SET rb.rules_title = "Atributy defined a rules, vlastní validátor" %]
[% SET rb.field.email = "E-mail (povinný)" %]
[% SET rb.field.age = "Věk (povinný, 18 až 120)" %]
[% SET rb.field.zip = "PSČ (nepovinné, pět číslic)" %]
[% SET rb.field.nick = "Přezdívka (nepovinná, 3 až 20 znaků bez diakritiky)" %]
[% SET rb.form_submit = "Zkontrolovat" %]
[% SET rb.checked_ok = "Vstup prošel, engine zavolal akci <code>check</code>:" %]

[% SET rb.error_title = "Metoda error a texty chyb" %]
[% SET rb.error_keys = "Klíče chyb, které metoda <code>error</code> dostala:" %]
[% SET rb.error_none = "Zatím žádná chyba &ndash; odešli formulář s neplatnou hodnotou." %]

[% SET rb.msg.error_exist__email = "Vyplň e-mail." %]
[% SET rb.msg.error_exist__age = "Vyplň věk." %]
[% SET rb.msg.error_email = "E-mail nemá platný tvar." %]
[% SET rb.msg.error_age = "Věk musí být celé číslo." %]
[% SET rb.msg.error_age_range = "Věk musí být od 18 do 120." %]
[% SET rb.msg.error_zip = "PSČ má pět číslic, například 110 00." %]
[% SET rb.msg.error_nick = "Přezdívka smí obsahovat 3 až 20 písmen bez diakritiky, číslic a podtržítek." %]
[% SET rb.msg.error_nick_taken = "Tato přezdívka je obsazená." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

<!-- pwe-web: ukazky.web | soubor Pages/validace/rb_EN.tmpl -->
```text
[% # RESOURCE BUNDLE (EN) - example: input validation %]

[% SET rb.h1 = "Input validation" %]
[% SET rb.intro = "Input is not checked by hand inside the action. In its constructor the page describes what the action expects and the engine runs the checks <strong>before</strong> calling it; when the input fails, the method named in the <code>error</code> attribute is called instead of the action." %]

[% SET rb.rules_title = "The defined and rules attributes, a custom validator" %]
[% SET rb.field.email = "E-mail (required)" %]
[% SET rb.field.age = "Age (required, 18 to 120)" %]
[% SET rb.field.zip = "ZIP code (optional, five digits)" %]
[% SET rb.field.nick = "Nickname (optional, 3 to 20 ASCII characters)" %]
[% SET rb.form_submit = "Check" %]
[% SET rb.checked_ok = "The input passed, the engine called the <code>check</code> action:" %]

[% SET rb.error_title = "The error method and error texts" %]
[% SET rb.error_keys = "Error keys received by the <code>error</code> method:" %]
[% SET rb.error_none = "No error yet &ndash; send the form with an invalid value." %]

[% SET rb.msg.error_exist__email = "Fill in the e-mail." %]
[% SET rb.msg.error_exist__age = "Fill in the age." %]
[% SET rb.msg.error_email = "The e-mail is not valid." %]
[% SET rb.msg.error_age = "The age must be a whole number." %]
[% SET rb.msg.error_age_range = "The age must be between 18 and 120." %]
[% SET rb.msg.error_zip = "A ZIP code has five digits, for example 110 00." %]
[% SET rb.msg.error_nick = "A nickname may contain 3 to 20 ASCII letters, digits and underscores." %]
[% SET rb.msg.error_nick_taken = "This nickname is taken." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

## Ověření

<!-- pwe-web: ukazky.web | overeni -->
| Request | Stav | Odpověď obsahuje | Odpověď neobsahuje |
| --- | --- | --- | --- |
| `page=validace&func=default` | 200 | `Content-Type: text/html; charset=UTF-8` `<html lang="cs"` `<h1 class="border-bottom pb-2 mb-3">Validace vstupu</h1>` `name="func" value="check"` `id="validace-email" name="email" value=""` `Zatím žádná chyba` `dropdown-item active` `</html>` | `alert-danger` `alert-success` `[%` `%]` |
| `page=validace&func=check&email=eva%40example.com&age=30&zip=110+00&nick=evka` | 200 | `alert alert-success mt-3 mb-0` `<code>email</code> = eva@example.com` `<code>age</code> = 30` `<code>zip</code> = 110 00` `<code>nick</code> = evka` `Zatím žádná chyba` | `alert-danger` |
| `page=validace&func=check&email=eva%40example.com&age=30` | 200 | `alert alert-success mt-3 mb-0` `<code>age</code> = 30` | `<code>zip</code>` `<code>nick</code>` `alert-danger` |
| `page=validace&func=check&email=spatne&age=7` | 200 | `alert alert-danger` `E-mail nemá platný tvar.` `Věk musí být od 18 do 120.` `<code>error_email</code>` `<code>error_age_range</code>` `name="email" value="spatne"` `name="age" value="7"` | `alert-success` `Zatím žádná chyba` |
| `page=validace&func=check` | 200 | `Vyplň e-mail.` `Vyplň věk.` `<code>error_exist__email</code>` `<code>error_exist__age</code>` | `alert-success` |
| `page=validace&func=check&email=&age=&zip=&nick=` | 200 | `Vyplň e-mail.` `Vyplň věk.` | `PSČ má pět číslic` `Přezdívka smí` `alert-success` |
| `page=validace&func=check&email=eva%40example.com&age=abc` | 200 | `Věk musí být celé číslo.` `<code>error_age</code>` | `Věk musí být od 18 do 120.` `alert-success` |
| `page=validace&func=check&email=eva%40example.com&age=121` | 200 | `Věk musí být od 18 do 120.` | `alert-success` |
| `page=validace&func=check&email=eva%40example.com&age=30&zip=1234` | 200 | `PSČ má pět číslic, například 110 00.` `<code>error_zip</code>` | `alert-success` |
| `page=validace&func=check&email=eva%40example.com&age=30&zip=11000%0A` | 200 | `PSČ má pět číslic, například 110 00.` | `alert-success` |
| `page=validace&func=check&email=eva%40example.com&age=30&nick=a` | 200 | `Přezdívka smí obsahovat 3 až 20 písmen bez diakritiky, číslic a podtržítek.` | `Tato přezdívka je obsazená.` `alert-success` |
| `page=validace&func=check&email=eva%40example.com&age=30&nick=Admin` | 200 | `Tato přezdívka je obsazená.` `<code>error_nick_taken</code>` `name="nick" value="Admin"` | `alert-success` |
| `page=validace&func=check&email=%3Cscript%3Ealert(1)%3C%2Fscript%3E&age=30` | 200 | `E-mail nemá platný tvar.` `value="&lt;script&gt;alert(1)&lt;/script&gt;"` | `<script>alert(1)` `alert-success` |
| `page=validace&func=check&email=eva%40example.com&age=%3Cscript%3Ealert(1)%3C%2Fscript%3E&zip=%3Cscript%3Ealert(1)%3C%2Fscript%3E&nick=%3Cscript%3Ealert(1)%3C%2Fscript%3E` | 200 | `name="age" value="&lt;script&gt;alert(1)&lt;/script&gt;"` `name="zip" value="&lt;script&gt;alert(1)&lt;/script&gt;"` `name="nick" value="&lt;script&gt;alert(1)&lt;/script&gt;"` `Věk musí být celé číslo.` | `<script>alert(1)` `alert-success` |
| `page=validace&func=check&email=spatne&age=30&ajax_request=1` | 400 | | `alert-success` |
| `page=default&func=setlanguage&lang=EN` | 200 | `<html lang="en"` | |
| `page=validace&func=default` | 200 | `Input validation</h1>` | `Validace vstupu` |
| `page=validace&func=check&email=spatne&age=7` | 200 | `The e-mail is not valid.` `The age must be between 18 and 120.` | `E-mail nemá platný tvar.` |

---

Další: [03 — Šablony a texty](03-sablony-a-texty.md)
