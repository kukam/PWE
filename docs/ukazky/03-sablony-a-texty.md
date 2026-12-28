# Ukázky 03 — Šablony a texty

[← 02 — Validace vstupu](02-validace-vstupu.md) · [Rozcestník](README.md) · další: [04 — Formátování a stránkování](04-formatovani-a-strankovani.md)

Šablony jsou soubory Template Toolkitu v adresáři stránky. Akce jim předá data, šablona je vypíše —
a každou hodnotu, kterou nenapsal autor webu, tiskne přes filtr. Referenční popis:
[06 — Šablony a i18n](../06-sablony-a-i18n.md).

## Kostra stránky

<!-- pwe-web: ukazky.web | prikaz -->
```bash
make module TYPE=page WEB=ukazky.web NAME=sablony ARGS='--site Default --services UserAccount'
```

Generátor založí `Pages/sablony/sablony.pm` s akcí `default` a injektory `Site_Default`
a `Service_UserAccount`, šablony `main.html` a `msg.html` a texty `rb.tmpl` a `rb_EN.tmpl`.
Následující soubory je nahrazují celé.

## Co stránka předvádí

### Proměnné, podmínky a cykly

Vše, co akce předá metodě `printHtmlLayout`, je v šabloně proměnná — zde skalár `text` a pole hashů
`items`. Šablona pole projde cyklem `FOREACH`, první položku zvýrazní podle `loop.first`, podmínkou
`IF` doplní poznámku a počet položek vypíše jako `items.size`.

Engine k tomu doplní vlastní proměnné (`script_name`, `idp`, `parameters`, `use_language`,
`languages`, `lang_code`, `csrf_token`, `pwe.url(...)`, …). Soubory `.html` se vykreslují s ořezem
bílých znaků kolem direktiv, soubory `.tmpl` bez něj.

### Texty v rb.tmpl a jazyk uživatele

Texty nepatří do šablon, ale do souboru `rb.tmpl` (výchozí jazyk webu) a `rb_<JAZYK>.tmpl` pro každý
další jazyk z `http.languages`. Šablona je načte řádkem `PROCESS templates/resource_bundle.tmpl`
a tiskne jako `rb.klíč` — bez filtru, protože je psal autor webu a smějí obsahovat HTML. Hodnotu od
uživatele proto do textu nikdy nevkládej; vypiš ji vedle textu přes `| html`. Soubor `rb*.tmpl` musí
končit prázdným řádkem.

Jazyk uživatele přepíná akce `language`: zavolá `$USER->setLanguage(…)` a přesměruje zpět na stránku,
která se pak vykreslí s texty z `rb_EN.tmpl`. Přepnutí mění stav uživatele, akce proto přijímá jen
POST (atribut `method`) a formulář s tlačítky jazyků vkládá `templates/csrf.html`. Kód jazyka hlídá
pravidlo `is_language` (jazyk z `http.languages`). Proměnná `$USER` je tu služba `UserAccount`
(injektor `Service_UserAccount`) — má stejné API jako `Libs::User` a jazyk ukládá tam, kde má web
session.

### Escapování: filtry html, attr, uri, js a json

Template Toolkit sám nic neescapuje. Hodnotu z requestu, databáze nebo konfigurace tiskni podle místa,
kam ji vkládáš:

| Místo | Filtr |
| --- | --- |
| text stránky | `\| html` |
| hodnota atributu | `\| attr` (nebo `\| html`) |
| adresa odkazu | `\| uri \| html`, nebo rovnou `pwe.url(...) \| html` |
| řetězec v JavaScriptu | `\| js` |
| hodnota JavaScriptu | `\| json` |

Skriptu ze souboru předej hodnotu datovým blokem `<script type="application/json">` s filtrem
`| json` (nebo atributem `data-*` s filtrem `| html`) — skript napsaný přímo ve stránce politika CSP
webu nespustí. Stránka vypíše text z parametru `text` všemi filtry a pod tím ukáže, co který filtr
poslal do prohlížeče. Zkus odeslat `<script>alert(1)</script>`.

## Soubory stránky

Modul stránky: data pro šablonu v metodě `show`, akce `escape` a přepnutí jazyka v akci `language`:

<!-- pwe-web: ukazky.web | soubor Pages/sablony/sablony.pm -->
```perl
package Pages::sablony::sablony;

=head1 NAME

Pages::sablony::sablony - ukazka: sablony Template Toolkit, texty rb.tmpl, jazyk uzivatele a escapovani vystupu

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Ukazkova stranka. Registrovane akce (?page=sablony&func=...):
      default  - vykresli stranku
      escape   - ukazka escapovani: parametr text vypise ruznymi filtry (pravidlo is_regx)
      language - prepne jazyk uzivatele podle parametru lang (jen POST, pravidlo is_language)
                 a presmeruje zpet na stranku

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
    $self->{'func'}->{'escape'}  = [];

    $self->{'rules'}->{'escape'}->{'text'} = [['is_regx', 'error_text', 'parameter', qr/\A[^\x00-\x1f\x7f]{1,80}\z/]];
    $self->{'error'}->{'escape'} = "error";

    $self->{'func'}->{'language'}    = [];
    $self->{'method'}->{'language'}  = ['POST'];    # zmena stavu uzivatele = jen POST (s tokenem proti CSRF)
    $self->{'defined'}->{'language'} = {parameters => ['lang']};
    $self->{'rules'}->{'language'}->{'lang'} = [['is_language', 'error_language', 'parameter']];
    $self->{'error'}->{'language'} = "error";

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

=head2 B<[Private] Service_UserAccount($service)>

    Injektaz sluzby UserAccount (vola loader) - nahradi $USER objektem se stejnym API jako Libs::User,
    rozsirenym o ucet a skupiny uzivatele (jazyk uzivatele uklada tam, kde ma web session).

=cut

sub Service_UserAccount {
    my ($self, $input) = @_;
    $USER = $input;
}

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
    require Libs::Config;
    require Libs::Log;
    require Libs::Validate;
    require Libs::MyDBI;
    require Libs::Entities;
    require Services::UserAccount::UserAccount;
    require Sites::Default::Default;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Services::UserAccount::UserAccount;
    $WEB      = new Sites::Default::Default;
}

=head2 B<[Public] default()>

    Vykresli stranku ukazky.

=cut

sub default {
    my $self = shift;
    return $self->show();
}

=head2 B<[Private] show(%tmpl)>

    Spolecne vykresleni stranky (layout vzhledu + Pages/sablony/main.html). Sablone preda
    data pro ukazku cyklu (items) a text pro ukazku escapovani (text).

=cut

sub show {
    my ($self, %tmpl) = @_;

    $WEB->setIDP("sablony");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(
        html_main => "Pages/sablony/main.html",

        # promenne sablony: skalar a pole hashu
        text  => q{<b>Tom & "Jerry"</b>},
        items => [{name => 'Perl', year => 1987}, {name => 'Python', year => 1991}, {name => 'PHP', year => 1995}],
        %tmpl,
    );
    return;
}

=head2 B<[Public] escape()>

    Ukazka escapovani: parametr text (libovolne tisknutelne znaky, tedy i znacky HTML) preda
    sablone, ktera ho vypise filtry html, attr, uri, js a json.

=cut

sub escape {
    my $self = shift;
    return $self->show(text => $USER->getParam("text", 0, ''));
}

=head2 B<[Public] language()>

    Prepne jazyk uzivatele podle parametru lang (jazyk z conf http.languages) a presmeruje zpet
    na stranku - texty se pak berou z rb souboru zvoleneho jazyka.

=cut

sub language {
    my $self = shift;

    # $USER je sluzba UserAccount (injektor Service_UserAccount): jazyk ulozi tam, kde ma web session
    $USER->setLanguage($USER->getParam("lang", 0, undef));

    $WEB->redirect($WEB->url(page => 'sablony', func => 'default'));
    return;
}

=head2 B<[Public] error($error)>

    Chyby validace (pole klicu error_*): zobrazi je v messengeru; pri AJAX requestu vrati 400,
    jinak znovu vykresli stranku.

=cut

sub error {
    my ($self, $error) = @_;

    $WEB->setMessenger("Pages/sablony/msg.html", msg_error => $error);
    return 400 if ($USER->getParam("ajax_request", 0, undef));
    return $self->show();
}

1;
```

Šablona stránky. Každý oddíl obaluje `WRAPPER Sites/Default/ukazka.html` (karta s nadpisem
z kapitoly [00](00-zalozeni-webu.md)):

<!-- pwe-web: ukazky.web | soubor Pages/sablony/main.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]
<h1 class="border-bottom pb-2 mb-3">[% rb.h1 %]</h1>
<p class="lead">[% rb.intro %]</p>

[% WRAPPER Sites/Default/ukazka.html title=rb.tt_title %]
<ol>
  [% FOREACH item IN items %]
  <li[% IF loop.first %] class="fw-bold"[% END %]>
    [% item.name | html %] ([% item.year | html %])[% IF item.year < 1990 %] &ndash; [% rb.loop_oldest %][% END %]
  </li>
  [% END %]
</ol>
<p class="mb-0">[% rb.loop_count %] <strong>[% items.size %]</strong></p>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.rb_title %]
<p>[% rb.sample_text %]</p>
<p>[% rb.sample_language %] <strong>[% use_language | html %]</strong> (<code>&lt;html lang="[% lang_code | html %]"&gt;</code>)</p>
<form action="[% script_name | html %]" method="POST" class="mb-0">
  [% INCLUDE templates/csrf.html %]
  <input type="hidden" name="page" value="sablony" />
  <input type="hidden" name="func" value="language" />
  [% FOREACH language IN languages %]
  <button type="submit" name="lang" value="[% language | html %]" class="btn btn-sm [% IF language == use_language %]btn-primary[% ELSE %]btn-outline-primary[% END %]">[% language | html %]</button>
  [% END %]
</form>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.escape_title %]
<form action="[% script_name | html %]" method="GET" class="row g-2 mb-3">
  <input type="hidden" name="page" value="sablony" />
  <input type="hidden" name="func" value="escape" />
  <div class="col"><input type="text" class="form-control" name="text" maxlength="80" value="[% text | html %]" aria-label="[% rb.escape_label %]" /></div>
  <div class="col-auto"><button type="submit" class="btn btn-primary">[% rb.escape_submit %]</button></div>
</form>
<p>[% text | html %]</p>
<p><input type="text" class="form-control" readonly value="[% text | attr %]" /></p>
<p>
  <a href="[% script_name | html %]?page=sablony&amp;func=escape&amp;text=[% text | uri | html %]">[% rb.escape_link_uri %]</a> |
  <a href="[% pwe.url(page='sablony', func='escape', text=text) | html %]">[% rb.escape_link_url %]</a>
</p>
<script type="application/json" id="sablony-data">[% text | json %]</script>
<p class="mt-3 mb-1">[% rb.escape_sent %]</p>
<table class="table table-sm mb-0">
  <tbody>
    <tr><th scope="row"><code>| html</code></th><td><code>[% text | html | html %]</code></td></tr>
    <tr><th scope="row"><code>| attr</code></th><td><code>[% text | attr | html %]</code></td></tr>
    <tr><th scope="row"><code>| uri</code></th><td><code>[% text | uri | html %]</code></td></tr>
    <tr><th scope="row"><code>| js</code></th><td><code>[% text | js | html %]</code></td></tr>
    <tr><th scope="row"><code>| json</code></th><td><code>[% text | json | html %]</code></td></tr>
  </tbody>
</table>
[% END %]
```

Šablona zprávy pro messenger:

<!-- pwe-web: ukazky.web | soubor Pages/sablony/msg.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]

[% INCLUDE templates/messenger.html %]
```

Texty stránky ve výchozím jazyce (čeština):

<!-- pwe-web: ukazky.web | soubor Pages/sablony/rb.tmpl -->
```text
[% # RESOURCE BUNDLE (CZE) - ukazka: sablony a texty %]

[% SET rb.h1 = "Šablony a texty" %]
[% SET rb.intro = "Šablony jsou soubory Template Toolkitu v adresáři stránky. Akce jim předá data, šablona je vypíše &ndash; a každou hodnotu, kterou nenapsal autor webu, tiskne přes filtr." %]

[% SET rb.tt_title = "Proměnné, podmínky a cykly" %]
[% SET rb.loop_oldest = "nejstarší" %]
[% SET rb.loop_count = "Počet položek:" %]

[% SET rb.rb_title = "Texty v rb.tmpl a jazyk uživatele" %]
[% SET rb.sample_text = "Tento text je z <code>rb.tmpl</code> (čeština)." %]
[% SET rb.sample_language = "Jazyk uživatele:" %]

[% SET rb.escape_title = "Escapování: filtry html, attr, uri, js a json" %]
[% SET rb.escape_label = "Text k vypsání" %]
[% SET rb.escape_submit = "Vypsat" %]
[% SET rb.escape_link_uri = "odkaz (uri | html)" %]
[% SET rb.escape_link_url = "odkaz (pwe.url | html)" %]
[% SET rb.escape_sent = "Co jednotlivé filtry pošlou do prohlížeče:" %]

[% SET rb.msg.error_text = "Text smí mít 1 až 80 bajtů a nesmí obsahovat řídicí znaky." %]
[% SET rb.msg.error_exist__lang = "Chybí jazyk." %]
[% SET rb.msg.error_language = "Neznámý jazyk." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

Tytéž klíče anglicky — použijí se, když má uživatel jazyk `EN`:

<!-- pwe-web: ukazky.web | soubor Pages/sablony/rb_EN.tmpl -->
```text
[% # RESOURCE BUNDLE (EN) - example: templates and texts %]

[% SET rb.h1 = "Templates and texts" %]
[% SET rb.intro = "Templates are Template Toolkit files in the page directory. An action passes data to them, the template prints the data &ndash; and every value not written by the author of the web goes through a filter." %]

[% SET rb.tt_title = "Variables, conditions and loops" %]
[% SET rb.loop_oldest = "the oldest" %]
[% SET rb.loop_count = "Number of items:" %]

[% SET rb.rb_title = "Texts in rb.tmpl and the user's language" %]
[% SET rb.sample_text = "This text comes from <code>rb_EN.tmpl</code> (English)." %]
[% SET rb.sample_language = "User's language:" %]

[% SET rb.escape_title = "Escaping: the html, attr, uri, js and json filters" %]
[% SET rb.escape_label = "Text to print" %]
[% SET rb.escape_submit = "Print" %]
[% SET rb.escape_link_uri = "link (uri | html)" %]
[% SET rb.escape_link_url = "link (pwe.url | html)" %]
[% SET rb.escape_sent = "What each filter sends to the browser:" %]

[% SET rb.msg.error_text = "The text may have 1 to 80 bytes and must not contain control characters." %]
[% SET rb.msg.error_exist__lang = "The language is missing." %]
[% SET rb.msg.error_language = "Unknown language." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

## Ověření

<!-- pwe-web: ukazky.web | overeni -->
| Request | Stav | Odpověď obsahuje | Odpověď neobsahuje |
| --- | --- | --- | --- |
| `page=sablony&func=default` | 200 | `Content-Type: text/html; charset=UTF-8` `<html lang="cs"` `</html>` `<h1 class="border-bottom pb-2 mb-3">Šablony a texty</h1>` `<li class="fw-bold">Perl (1987) &ndash; nejstarší` `<li>Python (1991)` `<li>PHP (1995)` `Počet položek: <strong>3</strong>` `Tento text je z <code>rb.tmpl</code> (čeština).` `Jazyk uživatele: <strong>CZE</strong> (<code>&lt;html lang="cs"&gt;</code>)` `dropdown-item active` | `<li class="fw-bold">Python` `[%` `%]` |
| `page=sablony&func=default` | 200 | `<form action="pwe.fcgi" method="POST" class="mb-0"><input type="hidden" name="csrf_token" value="` `name="func" value="language"` `<button type="submit" name="lang" value="CZE" class="btn btn-sm btn-primary">` `<button type="submit" name="lang" value="EN" class="btn btn-sm btn-outline-primary">` | |
| `page=sablony&func=default` | 200 | `<p>&lt;b&gt;Tom &amp; &quot;Jerry&quot;&lt;/b&gt;</p>` `readonly value="&lt;b&gt;Tom &amp; &quot;Jerry&quot;&lt;/b&gt;"` `func=escape&amp;text=%3Cb%3ETom%20%26%20%22Jerry%22%3C%2Fb%3E">odkaz (uri \| html)</a>` `<script type="application/json" id="sablony-data">"\u003cb\u003eTom \u0026 \"Jerry\"\u003c/b\u003e"</script>` `<code>\| js</code></th><td><code>\u003cb\u003eTom \u0026 \u0022Jerry\u0022\u003c/b\u003e</code>` | `<b>Tom` |
| `page=sablony&func=escape&text=Tom+%26+Jerry` | 200 | `<p>Tom &amp; Jerry</p>` `text=Tom%20%26%20Jerry">odkaz (pwe.url \| html)</a>` `<code>\| html</code></th><td><code>Tom &amp;amp; Jerry</code>` | `<p>Tom & Jerry</p>` |
| `page=sablony&func=escape&text=%3Cscript%3Ealert(1)%3C%2Fscript%3E%22%27%3E%3Cimg+src%3Dx+onerror%3Dalert(2)%3E` | 200 | `<p>&lt;script&gt;alert(1)&lt;/script&gt;&quot;&#39;&gt;&lt;img src=x onerror=alert(2)&gt;</p>` `id="sablony-data">"\u003cscript\u003ealert(1)\u003c/script\u003e\"'\u003e\u003cimg src=x onerror=alert(2)\u003e"</script>` | `<script>alert(1)` `<img src=x` `alert-danger` |
| `page=sablony&func=escape&text=radek%0Adruhy` | 200 | `alert alert-danger` `Text smí mít 1 až 80 bajtů a nesmí obsahovat řídicí znaky.` `<p>&lt;b&gt;Tom &amp; &quot;Jerry&quot;&lt;/b&gt;</p>` | `<p>radek` |
| `page=sablony&func=language&lang=EN` | 405 | `Allow: POST, OPTIONS` `<strong>Chyba 405</strong>` | `Location:` |
| `POST page=sablony&func=language&lang=EN` bez tokenu | 403 | `<strong>Chyba 403</strong>` | `Location:` |
| `POST page=sablony&func=language&lang=EN&csrf_token=neplatny-token` bez tokenu | 403 | `<strong>Chyba 403</strong>` | `Location:` |
| `page=sablony&func=default` | 200 | `<html lang="cs"` `Šablony a texty</h1>` | `Templates and texts` |
| `POST page=sablony&func=language&lang=EN` | 303 | `Location: ` `?page=sablony&func=default` | |
| `page=sablony&func=default` | 200 | `<html lang="en"` `Templates and texts</h1>` `This text comes from <code>rb_EN.tmpl</code> (English).` `User's language: <strong>EN</strong> (<code>&lt;html lang="en"&gt;</code>)` `<li class="fw-bold">Perl (1987) &ndash; the oldest` `Number of items: <strong>3</strong>` `<button type="submit" name="lang" value="EN" class="btn btn-sm btn-primary">` | `Šablony a texty` `nejstarší` |
| `POST page=sablony&func=language&lang=XX` | 200 | `alert alert-danger` `Unknown language.` `Templates and texts</h1>` | `Location:` |
| `POST page=sablony&func=language&lang=%3Cscript%3Ealert(1)%3C%2Fscript%3E` | 200 | `Unknown language.` | `<script>alert(1)` `Location:` |
| `POST page=sablony&func=language` | 200 | `The language is missing.` | `Location:` |
| `POST page=sablony&func=language&lang=CZE` | 303 | `Location: ` `?page=sablony&func=default` | |
| `page=sablony&func=default` | 200 | `<html lang="cs"` `Šablony a texty</h1>` `Jazyk uživatele: <strong>CZE</strong>` | `Templates and texts` |

---

Další: [04 — Formátování a stránkování](04-formatovani-a-strankovani.md)
