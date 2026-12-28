# Ukázky 07 — Zprávy uživateli

[← 06 — AJAX](06-ajax.md) · [Rozcestník](README.md) · další: [08 — Vzhled](08-vzhled.md)

Zpráva (messenger) je kus HTML uložený k session uživatele. Zobrazí se při nejbližším vykreslení stránky
v elementu `#messenger` layoutu a pak se smaže – přežije tedy přesměrování po odeslání formuláře. Ukládá
ji `setMessenger` (vlastní šablona zprávy) nebo `addMessage` (úroveň a klíč textu). Referenční popis:
[06 — Šablony a texty, oddíl Messenger](../06-sablony-a-i18n.md#messenger-flash-zprávy).

## Kostra stránky

<!-- pwe-web: ukazky.web | prikaz -->
```bash
make module TYPE=page WEB=ukazky.web NAME=zpravy ARGS='--site Default'
```

Generátor založí `Pages/zpravy/zpravy.pm` s akcí `default`, šablony `main.html` a `msg.html` a texty
`rb.tmpl` a `rb_EN.tmpl`. Následující soubory je nahrazují celé; šablona `note.html` je nová.

## Co stránka předvádí

Každý rámeček má formulář s metodou POST. Akce zprávu uloží a přesměruje zpět na stránku (`back`), kde
ji layout zobrazí; po dalším načtení stránky už zpráva není.

### setMessenger s klíči textů

`setMessenger(šablona, proměnné)` vyrenderuje šablonu a výsledek uloží. Šablona stránky `msg.html` jen
vkládá `templates/messenger.html` z enginu: ta pro pole klíčů `msg_allright` a `msg_error` vypíše texty
`rb.msg.<klíč>`. Titulky zpráv (`rb.messanger_allright_title`, `rb.messanger_error_title`) jsou v textech
vzhledu `Sites/Default/rb.tmpl`. Uložení zprávy je zápis do session, akce proto přijímají jen POST.
Formulář má dvě tlačítka s atributem `name="func"` — akci určí to, kterým se odešle.

### addMessage: úrovně zpráv a více zpráv najednou

`$WEB->addMessage(level, key)` nepotřebuje šablonu stránky: text vezme z `rb.msg.<klíč>` a zprávu vykreslí
šablonou enginu `templates/message.html` v barvě úrovně (`success`, `info`, `warning`, `danger`). Zprávu
přidává k těm, které už čekají, takže jedna akce oznámí úspěch i varování zároveň. Místa `%{název}`
v textu nahradí hodnoty z `vars` převedené pro HTML, titulek (`title`) se převede také. Text titulku čte
akce z textů stránky voláním `$WEB->rb('warning_title')`.

### Zpráva s hodnotou od uživatele

Zpráva je HTML. Hodnota z requestu nebo z databáze do ní patří jen jako proměnná šablony vytištěná přes
`| html` – nikdy spojená do prvního argumentu `setMessenger`, protože ten se zpracuje jako šablona.
Zkus odeslat `<script>alert(1)</script>`.

### Zpráva v AJAX odpovědi

`printAjaxLayout` přidá uloženou zprávu do odpovědi sám a `pwe.js` ji vloží do `#messenger` a odroluje
na ni. Proměnná `disable_scrolltomessenger` odrolování vypne – hodí se u akce dole na dlouhé stránce.
Bez JavaScriptu se formulář odešle obyčejně a akce `quiet` přesměruje jako ostatní.

## Soubory stránky

<!-- pwe-web: ukazky.web | soubor Pages/zpravy/zpravy.pm -->
```perl
package Pages::zpravy::zpravy;

=head1 NAME

Pages::zpravy::zpravy - ukazka: zpravy uzivateli (setMessenger, addMessage, texty zprav, hodnota od uzivatele ve zprave, AJAX)

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Ukazkova stranka. Registrovane akce (?page=zpravy&func=...), krome default
    vsechny jen POST (zprava se uklada do session uzivatele):
      default - vykresli stranku
      ok      - ulozi zpravu o uspechu a presmeruje
      fail    - ulozi chybovou zpravu se dvema texty a presmeruje
      levels  - addMessage: dve zpravy ruznych urovni najednou a presmerovani
      note    - zprava s hodnotou od uzivatele (parametr note, pravidlo is_regx) a presmerovani
      quiet   - AJAX: zprava bez odrolovani stranky (disable_scrolltomessenger)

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
    foreach my $func (qw(ok fail levels note quiet)) {
        $self->{'func'}->{$func}   = [];
        $self->{'method'}->{$func} = ['POST'];    # zprava se uklada do session = zapis, tedy jen POST
    }
    $self->{'defined'}->{'note'} = {parameters => ['note']};
    $self->{'rules'}->{'note'}->{'note'} = [['is_regx', 'error_note', 'parameter', qr/\A[^\x00-\x1f\x7f]{1,80}\z/]];
    $self->{'error'}->{'note'} = "error";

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

    Vykresli stranku ukazky (layout vzhledu zobrazi ulozenou zpravu a smaze ji).

=cut

sub default {
    my $self = shift;

    $WEB->setIDP("zpravy");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(html_main => "Pages/zpravy/main.html");
    return;
}

=head2 B<[Public] ok()>

    Ulozi zpravu o uspechu (text rb.msg.ok_saved) a presmeruje na stranku.

=cut

sub ok {
    my $self = shift;

    # msg_allright = pole klicu; text kazdeho klice je v rb.tmpl jako rb.msg.<klic>
    $WEB->setMessenger("Pages/zpravy/msg.html", msg_allright => ['ok_saved']);
    return $self->back();
}

=head2 B<[Private] back()>

    Presmeruje na stranku ukazky (po zapisu zpravy: Post/Redirect/Get).

=cut

sub back {
    my $self = shift;

    # zprava se zobrazi pri pristim vykresleni stranky a pak se smaze - prezije tedy presmerovani
    $WEB->redirect($WEB->url(page => 'zpravy', func => 'default'));
    return;
}

=head2 B<[Public] fail()>

    Ulozi chybovou zpravu se dvema texty (rb.msg.error_first, rb.msg.error_second) a presmeruje.

=cut

sub fail {
    my $self = shift;

    $WEB->setMessenger("Pages/zpravy/msg.html", msg_error => ['error_first', 'error_second']);
    return $self->back();
}

=head2 B<[Public] levels()>

    Ulozi dve zpravy ruznych urovni metodou addMessage (uspech s hodnotou v textu, varovani
    s titulkem) a presmeruje na stranku.

=cut

sub levels {
    my $self = shift;

    # addMessage sablonu stranky nepotrebuje: text je rb.msg.<klic>, mista %{nazev} v nem nahradi
    # hodnoty z vars prevedene pro HTML. Zprava se prida k tem, ktere uz cekaji.
    $WEB->addMessage(level => 'success', key => 'ok_imported', vars => {count => 12});
    $WEB->addMessage(level => 'warning', key => 'warning_skipped', vars => {rows => '3, 8'}, title => $WEB->rb('warning_title'));
    return $self->back();
}

=head2 B<[Public] note()>

    Zprava s hodnotou od uzivatele: parametr note preda sablone zpravy jako promennou (sablona
    ho tiskne pres filtr html) a presmeruje.

=cut

sub note {
    my $self = shift;

    # hodnota od uzivatele je promenna sablony zpravy - nikdy se nespojuje do prvniho argumentu
    $WEB->setMessenger("Pages/zpravy/note.html", note => $USER->getParam("note", 0, ''));
    return $self->back();
}

=head2 B<[Public] quiet()>

    AJAX: zprava, na kterou pwe.js stranku neodroluje (disable_scrolltomessenger). Bez parametru
    ajax_request presmeruje na stranku jako ostatni akce.

=cut

sub quiet {
    my $self = shift;

    $WEB->setMessenger("Pages/zpravy/msg.html", msg_allright => ['ok_quiet'], disable_scrolltomessenger => 1);
    return $self->back() unless ($USER->getParam("ajax_request", 0, undef));

    # printAjaxLayout prida ulozenou zpravu do odpovedi sam (polozka s ID "messenger")
    $WEB->printHttpHeader(type => 'ajax');
    $WEB->printAjaxLayout();
    return;
}

=head2 B<[Public] error($error)>

    Chyby validace (pole klicu error_*): ulozi je do messengeru; pri AJAX requestu vraci 400,
    jinak presmeruje na stranku.

=cut

sub error {
    my ($self, $error) = @_;

    $WEB->setMessenger("Pages/zpravy/msg.html", msg_error => $error);
    return 400 if ($USER->getParam("ajax_request", 0, undef));
    return $self->back();
}

1;
```

Šablona stránky se čtyřmi formuláři; každý nese token proti CSRF (`templates/csrf.html`):

<!-- pwe-web: ukazky.web | soubor Pages/zpravy/main.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]
<h1 class="border-bottom pb-2 mb-3">[% rb.h1 %]</h1>
<p class="lead">[% rb.intro %]</p>

[% WRAPPER Sites/Default/ukazka.html title=rb.keys_title %]
<form action="[% script_name | html %]" method="POST" class="mb-0">
  [% INCLUDE templates/csrf.html %]
  <input type="hidden" name="page" value="zpravy" />
  <button type="submit" name="func" value="ok" class="btn btn-success">[% rb.keys_ok %]</button>
  <button type="submit" name="func" value="fail" class="btn btn-danger">[% rb.keys_fail %]</button>
</form>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.levels_title %]
<form action="[% script_name | html %]" method="POST" class="mb-0">
  [% INCLUDE templates/csrf.html %]
  <input type="hidden" name="page" value="zpravy" />
  <input type="hidden" name="func" value="levels" />
  <button type="submit" class="btn btn-primary">[% rb.levels_submit %]</button>
</form>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.note_title %]
<form action="[% script_name | html %]" method="POST" class="row g-2 mb-0">
  [% INCLUDE templates/csrf.html %]
  <input type="hidden" name="page" value="zpravy" />
  <input type="hidden" name="func" value="note" />
  <div class="col"><input type="text" class="form-control" name="note" maxlength="80" aria-label="[% rb.note_label %]" /></div>
  <div class="col-auto"><button type="submit" class="btn btn-primary">[% rb.note_submit %]</button></div>
</form>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.quiet_title %]
<form id="quiet-form" action="[% script_name | html %]" method="POST" class="mb-0" data-pwe-ajaxform>
  [% INCLUDE templates/csrf.html %]
  <input type="hidden" name="page" value="zpravy" />
  <input type="hidden" name="func" value="quiet" />
  <button type="submit" class="btn btn-primary">[% rb.quiet_submit %]</button>
</form>
[% END %]
```

Šablona zprávy s klíči textů — vkládá šablonu enginu:

<!-- pwe-web: ukazky.web | soubor Pages/zpravy/msg.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]
[% # sablona enginu: msg_error / msg_allright = pole klicu, texty rb.msg.<klic>, titulky rb.messanger_*_title %]
[% INCLUDE templates/messenger.html %]
```

Vlastní šablona zprávy pro akci `note`. Element má `id="messenger-body"`, podle kterého `pwe.js` vyjímá
zprávu z chybové odpovědi:

<!-- pwe-web: ukazky.web | soubor Pages/zpravy/note.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]
<div id="messenger-body" class="alert alert-info alert-dismissible fade show" role="alert">
  [% rb.note_saved %] <strong>[% note | html %]</strong>
  <button type="button" class="btn-close" data-bs-dismiss="alert" aria-label="Close"></button>
</div>
```

Texty stránky. Text zprávy smí obsahovat značky HTML (`<strong>` u `ok_imported`) — píše ho autor webu:

<!-- pwe-web: ukazky.web | soubor Pages/zpravy/rb.tmpl -->
```text
[% # RESOURCE BUNDLE (CZE) - ukazka: zpravy uzivateli %]

[% SET rb.h1 = "Zprávy uživateli" %]
[% SET rb.intro = "Zpráva (messenger) je kus HTML uložený k session uživatele: zobrazí se při nejbližším vykreslení stránky a pak se smaže, přežije tedy přesměrování po odeslání formuláře. Ukládá ji <code>setMessenger</code> (vlastní šablona zprávy) nebo <code>addMessage</code> (úroveň a klíč textu)." %]

[% SET rb.keys_title = "setMessenger s klíči textů" %]
[% SET rb.keys_ok = "Zpráva o úspěchu" %]
[% SET rb.keys_fail = "Chybová zpráva" %]

[% SET rb.levels_title = "addMessage: úrovně zpráv a více zpráv najednou" %]
[% SET rb.levels_submit = "Úspěch a varování" %]
[% SET rb.warning_title = "Pozor:" %]

[% SET rb.note_title = "Zpráva s hodnotou od uživatele" %]
[% SET rb.note_label = "Poznámka" %]
[% SET rb.note_submit = "Uložit poznámku" %]
[% SET rb.note_saved = "Poznámka přijata:" %]

[% SET rb.quiet_title = "Zpráva v AJAX odpovědi" %]
[% SET rb.quiet_submit = "Zpráva bez odrolování" %]

[% SET rb.msg.ok_saved = "Uloženo (ukázka nic neuložila)." %]
[% SET rb.msg.ok_quiet = "Hotovo &ndash; stránka zůstala tam, kde byla." %]
[% SET rb.msg.error_first = "První chyba: každý klíč má vlastní text." %]
[% SET rb.msg.error_second = "Druhá chyba: zpráva jich může nést víc." %]
[% SET rb.msg.ok_imported = "Import dokončen, nových záznamů: <strong>%{count}</strong> (ukázka nic neimportovala)." %]
[% SET rb.msg.warning_skipped = "Přeskočené řádky: %{rows}." %]
[% SET rb.msg.error_exist__note = "Vyplň poznámku." %]
[% SET rb.msg.error_note = "Poznámka smí mít 1 až 80 bajtů a nesmí obsahovat řídicí znaky." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

<!-- pwe-web: ukazky.web | soubor Pages/zpravy/rb_EN.tmpl -->
```text
[% # RESOURCE BUNDLE (EN) - example: user messages %]

[% SET rb.h1 = "Messages" %]
[% SET rb.intro = "A message (messenger) is a piece of HTML stored with the user's session: it is shown at the next rendering of a page and then deleted, so it survives the redirect after a form is sent. It is stored by <code>setMessenger</code> (a message template of your own) or <code>addMessage</code> (a level and a text key)." %]

[% SET rb.keys_title = "setMessenger with text keys" %]
[% SET rb.keys_ok = "Success message" %]
[% SET rb.keys_fail = "Error message" %]

[% SET rb.levels_title = "addMessage: message levels and several messages at once" %]
[% SET rb.levels_submit = "Success and warning" %]
[% SET rb.warning_title = "Warning:" %]

[% SET rb.note_title = "A message with a user value" %]
[% SET rb.note_label = "Note" %]
[% SET rb.note_submit = "Save the note" %]
[% SET rb.note_saved = "Note received:" %]

[% SET rb.quiet_title = "A message in an AJAX response" %]
[% SET rb.quiet_submit = "Message without scrolling" %]

[% SET rb.msg.ok_saved = "Saved (the example saved nothing)." %]
[% SET rb.msg.ok_quiet = "Done &ndash; the page stayed where it was." %]
[% SET rb.msg.error_first = "First error: every key has its own text." %]
[% SET rb.msg.error_second = "Second error: a message can carry several." %]
[% SET rb.msg.ok_imported = "Import finished, new records: <strong>%{count}</strong> (the example imported nothing)." %]
[% SET rb.msg.warning_skipped = "Skipped rows: %{rows}." %]
[% SET rb.msg.error_exist__note = "Fill in the note." %]
[% SET rb.msg.error_note = "The note may have 1 to 80 bytes and must not contain control characters." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

## Ověření

Akce odpovídají přesměrováním (303) a zprávu ukáže až následující načtení stránky — a jen to první.

<!-- pwe-web: ukazky.web | overeni -->
| Request | Stav | Odpověď obsahuje | Odpověď neobsahuje |
| --- | --- | --- | --- |
| `page=zpravy&func=default` | 200 | `<h1 class="border-bottom pb-2 mb-3">Zprávy uživateli</h1>` `name="func" value="ok"` `<div id="messenger"></div>` `dropdown-item active` | |
| `POST page=zpravy&func=ok` | 303 | `Location: pwe.fcgi?page=zpravy&func=default` | |
| `page=zpravy&func=default` | 200 | `alert alert-success` `<strong>Hotovo</strong>` `Uloženo (ukázka nic neuložila).` | |
| `page=zpravy&func=default` | 200 | `<div id="messenger"></div>` | `alert alert-success` |
| `POST page=zpravy&func=fail` | 303 | `Location: pwe.fcgi?page=zpravy&func=default` | |
| `page=zpravy&func=default` | 200 | `alert alert-danger` `<strong>Chyba</strong>` `První chyba: každý klíč má vlastní text.` `Druhá chyba: zpráva jich může nést víc.` | |
| `POST page=zpravy&func=levels` | 303 | `Location: pwe.fcgi?page=zpravy&func=default` | |
| `page=zpravy&func=default` | 200 | `alert alert-success alert-dismissible fade show pwe-message` `nových záznamů: <strong>12</strong>` `alert alert-warning alert-dismissible fade show pwe-message` `<strong>Pozor:</strong>` `Přeskočené řádky: 3, 8.` | |
| `page=zpravy&func=default` | 200 | `<div id="messenger"></div>` | `pwe-message` |
| `POST page=zpravy&func=levels&rows=%3Cscript%3Ealert(1)%3C%2Fscript%3E&count=%3Cscript%3Ealert(2)%3C%2Fscript%3E` | 303 | | |
| `page=zpravy&func=default` | 200 | `<strong>12</strong>` `Přeskočené řádky: 3, 8.` | `<script>alert(` |
| `POST page=zpravy&func=note&note=Pozn%C3%A1mka` | 303 | `Location: pwe.fcgi?page=zpravy&func=default` | |
| `page=zpravy&func=default` | 200 | `alert alert-info` `Poznámka přijata: <strong>Poznámka</strong>` | |
| `POST page=zpravy&func=note&note=%3Cscript%3Ealert(1)%3C%2Fscript%3E` | 303 | | |
| `page=zpravy&func=default` | 200 | `<strong>&lt;script&gt;alert(1)&lt;/script&gt;</strong>` | `<script>alert(1)` |
| `POST page=zpravy&func=note&note=` | 303 | | |
| `page=zpravy&func=default` | 200 | `alert alert-danger` `Vyplň poznámku.` | `Poznámka přijata:` |
| `POST page=zpravy&func=note&note=&ajax_request=1` | 400 | `alert alert-danger` `Vyplň poznámku.` | |
| `POST page=zpravy&func=quiet&ajax_request=1` | 200 | `Content-Type: text/xml` `{"REPLACE":[{` `"ID":"messenger"` `alert alert-success` `stránka zůstala tam, kde byla.` `disablescrolltomessenger` | `<html` |
| `page=zpravy&func=default` | 200 | `<div id="messenger"></div>` | `disablescrolltomessenger` |
| `POST page=zpravy&func=quiet` | 303 | `Location: pwe.fcgi?page=zpravy&func=default` | |
| `page=zpravy&func=default` | 200 | `stránka zůstala tam, kde byla.` `disablescrolltomessenger` | |
| `page=zpravy&func=ok` | 405 | `Allow: POST` | |
| `page=zpravy&func=fail` | 405 | `Allow: POST` | |
| `page=zpravy&func=levels` | 405 | `Allow: POST` | |
| `page=zpravy&func=note&note=Ahoj` | 405 | `Allow: POST` | |
| `page=zpravy&func=quiet` | 405 | `Allow: POST` | |
| `page=zpravy&func=default` | 200 | `<div id="messenger"></div>` | |
| `POST page=zpravy&func=ok` bez tokenu | 403 | | `Uloženo` |
| `POST page=zpravy&func=fail` bez tokenu | 403 | | `První chyba` |
| `POST page=zpravy&func=levels` bez tokenu | 403 | | `pwe-message` |
| `POST page=zpravy&func=note&note=Ahoj` bez tokenu | 403 | | `Poznámka přijata:` |
| `POST page=zpravy&func=quiet&ajax_request=1` bez tokenu | 403 | | `"REPLACE"` |
| `page=zpravy&func=default` | 200 | `<div id="messenger"></div>` | |
| `page=default&func=setlanguage&lang=EN` | 200 | `<html lang="en"` | |
| `POST page=zpravy&func=levels` | 303 | | |
| `page=zpravy&func=default` | 200 | `Messages</h1>` `new records: <strong>12</strong>` `<strong>Warning:</strong>` `Skipped rows: 3, 8.` | `Pozor:` |
| `POST page=zpravy&func=ok` | 303 | | |
| `page=zpravy&func=default` | 200 | `<strong>Done</strong>` `Saved (the example saved nothing).` | `Uloženo` |

---

Další: [08 — Vzhled](08-vzhled.md)
