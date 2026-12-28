# Ukázky 01 — Stránka a akce

[← 00 — Založení webu](00-zalozeni-webu.md) · [Rozcestník](README.md) · další: [02 — Validace vstupu](02-validace-vstupu.md)

Stránka je modul `Pages/<název>/<název>.pm`. Request `?page=akce&func=hello` zavolá metodu `hello`
stránky `akce` — pokud ji stránka zaregistrovala jako akci. Referenční popis:
[04 — Stránky](../04-stranky.md).

## Kostra stránky

<!-- pwe-web: ukazky.web | prikaz -->
```bash
make module TYPE=page WEB=ukazky.web NAME=akce ARGS='--site Default'
```

Generátor založí `Pages/akce/akce.pm` s akcí `default`, šablony `main.html` a `msg.html` a texty
`rb.tmpl` a `rb_EN.tmpl`. Následující soubory je nahrazují celé.

## Co stránka předvádí

### Registrace akcí a vykreslení stránky

Akce se registrují v konstruktoru atributem `func`: `$self->{'func'}->{'hello'} = [];`. Metodu, která
tam zapsaná není (zde pomocná `show`), z requestu zavolat nejde — engine odpoví 404. Akce nastaví
identifikátor stránky (`setIDP`), vytiskne hlavičky a layout vzhledu s vlastní šablonou a končí
příkazem `return;`. Soubory stránky (šablony, texty `rb.tmpl`) leží ve stejném adresáři jako modul.

### Parametry requestu

Parametry čte `$USER->getParam(název, index, výchozí hodnota)`. Každý parametr, který akce používá,
má mít pravidlo v atributu `rules` (regulární výrazy s kotvami `\A` a `\z`); při chybě engine místo
akce zavolá metodu z atributu `error`. Šablona hodnotu tiskne přes filtr `| html` — zkus do pole
napsat `<b>tučně</b>`. Délka v pravidle se počítá v bajtech (znak s diakritikou zabere dva).

### Návratové kódy a jiný typ odpovědi

Akce, která skončí `return;`, vrací odpověď 200. Návratová hodnota 400, 401, 404 nebo 500 znamená
chybu: engine k odpovědi připojí chybovou stránku (stránka `errorPage` z enginu). Typ odpovědi určuje
`printHttpHeader(type => ...)` — akce `plain` odpovídá prostým textem.

### Práva: skupiny u akce

Neprázdný seznam u akce v atributu `func` říká, které skupiny ji smějí volat. Návštěvník bez přihlášení
je ve skupině `guest` a dostane odpověď 401, přihlášený bez oprávnění 403. Skupiny přiděluje služba
`Services/UserAccount` (ve vývojovém režimu `pwe.development` má každý skupinu `admin`).

## Soubory stránky

<!-- pwe-web: ukazky.web | soubor Pages/akce/akce.pm -->
```perl
package Pages::akce::akce;

=head1 NAME

Pages::akce::akce - ukazka: stranka, jeji akce (func), parametry requestu, navratove kody a prava

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

# data ukazky akce item (misto databaze)
my %ITEMS = (1 => 'Perl', 2 => 'Template Toolkit', 3 => 'Bootstrap');

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Ukazkova stranka. Registrovane akce (?page=akce&func=...):
      default - vykresli stranku
      hello   - pozdrav podle parametru name (pravidlo is_regx, pri chybe vola error)
      item    - polozka podle parametru id; neznama polozka = navratovy kod 404
      plain   - odpoved text/plain misto HTML
      secret  - jen pro skupinu admin (host dostane 401)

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
    # Akce stranky = metoda zapsana v atributu func: ?page=akce&func=<akce>.
    # Hodnota je seznam skupin, ktere smi akci volat ([] = kdokoli).
    # Metodu, ktera tu zapsana neni (napr. show), z requestu zavolat nejde: 404.
    $self->{'func'}->{'default'} = [];
    $self->{'func'}->{'hello'}   = [];
    $self->{'func'}->{'item'}    = [];
    $self->{'func'}->{'plain'}   = [];
    $self->{'func'}->{'secret'}  = ['admin'];
    # Parametr, ktery akce cte, ma pravidlo; pri chybe engine misto akce zavola metodu error.
    $self->{'rules'}->{'hello'}->{'name'} = [['is_regx', 'error_name', 'parameter', qr/\A[^\x00-\x1f\x7f]{1,60}\z/]];
    $self->{'error'}->{'hello'} = "error";
    $self->{'rules'}->{'item'}->{'id'} = [['is_regx', 'error_id', 'parameter', qr/\A[0-9]{1,6}\z/]];
    $self->{'error'}->{'item'} = "error";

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

    Vykresli stranku ukazky (vsechny ukazky ve vychozim stavu).

=cut

sub default {
    my $self = shift;
    return $self->show();
}

=head2 B<[Private] show(%tmpl)>

    Spolecne vykresleni stranky: layout vzhledu + Pages/akce/main.html. %tmpl jsou promenne
    sablony (vysledek jednotlivych ukazek). Neni v atributu func, z requestu ji zavolat nejde.

=cut

sub show {
    my ($self, %tmpl) = @_;

    $WEB->setIDP("akce");      # promenna idp v sablonach (aktivni polozka menu)
    $WEB->printHttpHeader();      # HTTP hlavicka (Content-Type, cookie session)
    $WEB->printHtmlHeader();      # Sites/Default/layout_header.html
    $WEB->printHtmlLayout(        # Sites/Default/layout_body.html, ktery vlozi html_main
        html_main => "Pages/akce/main.html",
        %tmpl,
    );
    return;                       # akce konci prikazem return; (cislo 400/401/404/500 = chybova stranka)
}

=head2 B<[Public] hello()>

    Ukazka parametru requestu: precte parametr name (uz zkontrolovany pravidlem) a preda ho
    sablone, ktera ho tiskne pres filtr html.

=cut

sub hello {
    my $self = shift;

    # getParam(nazev, index, vychozi hodnota): parametr z query stringu nebo z tela POST
    my $name = $USER->getParam("name", 0, undef);

    return $self->show(hello_name => $name);
}

=head2 B<[Public] item()>

    Ukazka navratoveho kodu: polozka podle parametru id; pro neznamou polozku vraci 404
    (engine k odpovedi pripoji chybovou stranku).

=cut

sub item {
    my $self = shift;

    my $id = $USER->getParam("id", 0, "");
    return 404 unless (exists($ITEMS{$id}));    # engine vypise chybovou stranku 404

    return $self->show(item => {id => $id, name => $ITEMS{$id}});
}

=head2 B<[Public] plain()>

    Ukazka jine odpovedi nez HTML: hlavicka text/plain a telo vytistene primo akci.

=cut

sub plain {
    my $self = shift;

    $WEB->printHttpHeader(type => 'plain');
    print "PWE: page=akce, func=plain\n";
    return;
}

=head2 B<[Public] secret()>

    Ukazka prav: akce je v atributu func zapsana se skupinou admin, engine ji hostovi nezavola (401).

=cut

sub secret {
    my $self = shift;
    return $self->show(secret => 1);
}

=head2 B<[Public] error($error)>

    Chyby validace (pole klicu error_*): zobrazi je v messengeru; pri AJAX requestu vrati 400,
    jinak znovu vykresli stranku. Neplatnou hodnotu sablone nepredava.

=cut

sub error {
    my ($self, $error) = @_;

    $WEB->setMessenger("Pages/akce/msg.html", msg_error => $error);
    return 400 if ($USER->getParam("ajax_request", 0, undef));
    return $self->show();
}

1;
```

Šablona stránky. Adresy odkazů skládá `pwe.url(page=…, func=…, další parametry)`:

<!-- pwe-web: ukazky.web | soubor Pages/akce/main.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]
<h1 class="border-bottom pb-2 mb-3">[% rb.h1 %]</h1>
<p class="lead">[% rb.intro %]</p>

[% WRAPPER Sites/Default/ukazka.html title=rb.actions_title %]
<ul class="mb-0">
  <li><a href="[% pwe.url(page='akce', func='default') | html %]"><code>func=default</code></a></li>
  <li><a href="[% pwe.url(page='akce', func='hello', name='PWE') | html %]"><code>func=hello</code></a></li>
  <li><a href="[% pwe.url(page='akce', func='show') | html %]"><code>func=show</code></a> &rarr; 404 ([% rb.actions_unregistered %])</li>
</ul>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.params_title %]
<form action="[% script_name | html %]" method="GET" class="row g-2 mb-3">
  <input type="hidden" name="page" value="akce" />
  <input type="hidden" name="func" value="hello" />
  <div class="col">
    <input type="text" class="form-control" name="name" maxlength="60" value="[% hello_name | html %]" aria-label="[% rb.hello_label %]" />
  </div>
  <div class="col-auto"><button type="submit" class="btn btn-primary">[% rb.hello_submit %]</button></div>
</form>
[% IF hello_name.defined %]
<p class="mb-0">[% rb.hello_greeting %] <strong>[% hello_name | html %]</strong>!</p>
[% ELSE %]
<p class="mb-0 text-body-secondary">[% rb.hello_empty %]</p>
[% END %]
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.codes_title %]
<ul>
  [% FOREACH id IN [1, 2, 3, 9] %]
  <li><a href="[% pwe.url(page='akce', func='item', id=id) | html %]"><code>func=item&amp;id=[% id | html %]</code></a>[% IF id == 9 %] &rarr; 404[% END %]</li>
  [% END %]
  <li><a href="[% pwe.url(page='akce', func='plain') | html %]"><code>func=plain</code></a> &rarr; text/plain</li>
</ul>
[% IF item %]
<p class="mb-0">[% rb.item_found %] <strong>[% item.id | html %]</strong>: [% item.name | html %]</p>
[% END %]
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.access_title %]
<p><a href="[% pwe.url(page='akce', func='secret') | html %]"><code>func=secret</code></a> &rarr; [% rb.access_link %]</p>
[% IF secret %]
<div class="alert alert-success mb-0" role="alert">[% rb.access_granted %]</div>
[% ELSE %]
<p class="mb-0">[% rb.access_groups %]&nbsp;[% FOREACH g IN group.keys.sort %]<span class="badge text-bg-secondary">[% g | html %]</span> [% END %]</p>
[% END %]
[% END %]
```

Šablona zprávy pro messenger (chyby validace předané metodou `error`):

<!-- pwe-web: ukazky.web | soubor Pages/akce/msg.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]

[% INCLUDE templates/messenger.html %]
```

Texty stránky. Klíče `rb.msg.error_*` jsou texty chyb validace (druhý prvek pravidla):

<!-- pwe-web: ukazky.web | soubor Pages/akce/rb.tmpl -->
```text
[% # RESOURCE BUNDLE (CZE) - ukazka: stranka a akce %]

[% SET rb.h1 = "Stránka a akce" %]
[% SET rb.intro = "Stránka je modul <code>Pages/&lt;název&gt;/&lt;název&gt;.pm</code>. Request <code>?page=akce&amp;func=hello</code> zavolá metodu <code>hello</code> stránky <code>akce</code> &ndash; pokud ji stránka zaregistrovala jako akci." %]

[% SET rb.actions_title = "Registrace akcí a vykreslení stránky" %]
[% SET rb.actions_unregistered = "metoda není v atributu <code>func</code>" %]

[% SET rb.params_title = "Parametry requestu" %]
[% SET rb.hello_label = "Jméno" %]
[% SET rb.hello_submit = "Pozdravit" %]
[% SET rb.hello_greeting = "Ahoj," %]
[% SET rb.hello_empty = "Zatím nikdo nepřišel (parametr name chybí)." %]

[% SET rb.codes_title = "Návratové kódy a jiný typ odpovědi" %]
[% SET rb.item_found = "Položka" %]

[% SET rb.access_title = "Práva: skupiny u akce" %]
[% SET rb.access_link = "jen pro skupinu <code>admin</code>" %]
[% SET rb.access_granted = "Akce secret proběhla: jsi ve skupině admin." %]
[% SET rb.access_groups = "Tvoje skupiny:" %]

[% SET rb.msg.error_name = "Parametr name smí mít nejvýše 60 bajtů a nesmí obsahovat řídicí znaky." %]
[% SET rb.msg.error_id = "Parametr id musí být číslo." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

<!-- pwe-web: ukazky.web | soubor Pages/akce/rb_EN.tmpl -->
```text
[% # RESOURCE BUNDLE (EN) - example: page and actions %]

[% SET rb.h1 = "Page and actions" %]
[% SET rb.intro = "A page is a module <code>Pages/&lt;name&gt;/&lt;name&gt;.pm</code>. The request <code>?page=akce&amp;func=hello</code> calls the <code>hello</code> method of the <code>akce</code> page &ndash; provided the page registered it as an action." %]

[% SET rb.actions_title = "Registering actions and rendering the page" %]
[% SET rb.actions_unregistered = "the method is not in the <code>func</code> attribute" %]

[% SET rb.params_title = "Request parameters" %]
[% SET rb.hello_label = "Name" %]
[% SET rb.hello_submit = "Say hello" %]
[% SET rb.hello_greeting = "Hello," %]
[% SET rb.hello_empty = "Nobody has come yet (the name parameter is missing)." %]

[% SET rb.codes_title = "Return codes and another response type" %]
[% SET rb.item_found = "Item" %]

[% SET rb.access_title = "Access rights: groups of an action" %]
[% SET rb.access_link = "only for the <code>admin</code> group" %]
[% SET rb.access_granted = "The secret action ran: you are in the admin group." %]
[% SET rb.access_groups = "Your groups:" %]

[% SET rb.msg.error_name = "The name parameter may have at most 60 bytes and must not contain control characters." %]
[% SET rb.msg.error_id = "The id parameter must be a number." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

## Ověření

<!-- pwe-web: ukazky.web | overeni -->
| Request | Stav | Odpověď obsahuje | Odpověď neobsahuje |
| --- | --- | --- | --- |
| `page=akce&func=default` | 200 | `<h1 class="border-bottom pb-2 mb-3">Stránka a akce</h1>` `func=hello` `dropdown-item active` | |
| `page=akce` | 200 | `Stránka a akce</h1>` | |
| `page=akce&func=hello&name=Eva` | 200 | `Ahoj, <strong>Eva</strong>!` | |
| `page=akce&func=hello&name=%3Cb%3Etu%C4%8Dn%C4%9B%3C%2Fb%3E` | 200 | `&lt;b&gt;tučně&lt;/b&gt;` | `<b>tučně</b>` |
| `page=akce&func=hello&name=radek%0Adruhy` | 200 | `Parametr name smí mít nejvýše 60 bajtů` | `Ahoj,` |
| `page=akce&func=item&id=2` | 200 | `<strong>2</strong>: Template Toolkit` | |
| `page=akce&func=item&id=99` | 404 | | `Položka <strong>` |
| `page=akce&func=item&id=abc` | 200 | `Parametr id musí být číslo.` | |
| `page=akce&func=plain` | 200 | `Content-Type: text/plain` `PWE: page=akce, func=plain` | `<html` |
| `page=akce&func=secret` | 401 | | `alert alert-success` |
| `page=akce&func=show` | 404 | | |
| `page=default&func=setlanguage&lang=EN` | 200 | `<html lang="en"` | |
| `page=akce&func=hello&name=Eva` | 200 | `Page and actions</h1>` `Hello, <strong>Eva</strong>!` | `Ahoj,` |

---

Další: [02 — Validace vstupu](02-validace-vstupu.md)
