# Ukázky 05 — Formuláře

[← 04 — Formátování a stránkování](04-formatovani-a-strankovani.md) · [Rozcestník](README.md) · další: [06 — AJAX](06-ajax.md)

Akce, která něco mění (ukládá, maže, odesílá), přijímá jen metodu POST a změna se odesílá formulářem,
ne odkazem. Formulář nese token proti CSRF, vstup kontrolují atributy stránky a po zápisu následuje
přesměrování. Referenční popis: [04 — Stránky](../04-stranky.md#post-formuláře) (atributy `method`
a `csrf`, přesměrování) a [06 — Šablony a i18n](../06-sablony-a-i18n.md#csrf-token-ve-formuláři)
(token a šablona `templates/form_field.html`).

## Kostra stránky

<!-- pwe-web: ukazky.web | prikaz -->
```bash
make module TYPE=page WEB=ukazky.web NAME=formular ARGS='--site Default'
```

Generátor založí `Pages/formular/formular.pm` s akcí `default`, šablony `main.html` a `msg.html`
a texty `rb.tmpl` a `rb_EN.tmpl`. Následující soubory je nahrazují celé; šablona zprávy `sent.html`
je nový soubor.

## Co stránka předvádí

### Formulář a atributy akce

Formulář s `method="POST"` vkládá token řádkem `INCLUDE templates/csrf.html` a posílá `page` a `func`
ve skrytých polích (při POST se parametry čtou z těla requestu, ne z adresy). Atribut `method` akce
`send` povolí jen POST, `defined` a `rules` popíšou vstup: jméno, e-mail a téma jsou povinné, zpráva
a zaškrtávací pole ne. Pravidlo má každé pole, které akce čte — i výběr (`is_enum` s povolenými
hodnotami) a zaškrtávací pole. Hodnoty polí se po chybě vyplní znovu z proměnné `parameters` přes
`| html`; výběr a zaškrtávací pole se podle ní označí (`selected`, `checked`).

### Pole šablonou form_field.html a chyba u pole

Šablona enginu `templates/form_field.html` vykreslí z jednoho hashe popisek, prvek formuláře, značku
povinného pole a nápovědu. Odeslanou hodnotu vyplní sama a po chybě validace pole označí (`is-invalid`)
a vypíše pod ním text chyby `rb.msg.<klíč>` — stav pole jí dává `pwe.field(název)`. Tak je kreslené
pole Jméno; ostatní pole formuláře jsou pro srovnání psaná ručně. Zadej do pole Jméno jediné písmeno
a formulář odešli: prohlížeč hodnotu pustí, pravidlo na serveru ne — chyba se vypíše přímo pod polem
i ve zprávě nad stránkou.

### Zpracování, zpráva uživateli a přesměrování

Akce se zavolá jen s platným vstupem. Výsledek oznámí zprávou (`setMessenger`), která přežije
přesměrování, a přesměruje (`$WEB->redirect`, po POST stav 303) — obnovení stránky pak formulář
neodešle znovu. Zpráva se zobrazí jednou, při dalším načtení stránky už není. Hodnoty z formuláře jsou
proměnné šablony zprávy (`sent.html`) a ta je tiskne přes `| html`; do textu šablony se nikdy
nespojují. Víceřádkovou zprávu vypisuje `| html | html_line_break`. Tato ukázka nic neukládá ani
neodesílá.

Po chybě validace metoda `error` uloží klíče chyb do messengeru a formulář vykreslí znovu — bez
přesměrování, aby zůstal vyplněný.

### Co engine odmítne sám

Request jinou metodou, než povoluje atribut `method`, skončí odpovědí 405 s hlavičkou `Allow`. Request
metodou POST bez platného tokenu skončí odpovědí 403 (token hlídá engine u každého requestu jinou
metodou než GET, HEAD a OPTIONS, `http.csrf_check => 1`). Akce se v obou případech vůbec nezavolá.
Stránka má na obojí tlačítko: odkaz na akci `send` a formulář s neplatným tokenem.

## Soubory stránky

Modul stránky: atributy akce `send` v konstruktoru, zpracování s přesměrováním a metoda `error`:

<!-- pwe-web: ukazky.web | soubor Pages/formular/formular.pm -->
```perl
package Pages::formular::formular;

=head1 NAME

Pages::formular::formular - ukazka: formular odeslany metodou POST (atribut method, token proti CSRF, validace, presmerovani)

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Ukazkova stranka. Registrovane akce (?page=formular&func=...):
      default - vykresli stranku s formularem
      send    - zpracuje formular: jen POST s tokenem proti CSRF, povinne parametry name, email
                a topic, pravidla pro vsechna pole; pri chybe vola error, po uspechu presmeruje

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
    $self->{'func'}->{'send'}    = [];
    $self->{'method'}->{'send'}  = ['POST'];    # jina metoda requestu = 405 s hlavickou Allow
    $self->{'error'}->{'send'}   = "error";

    # Token proti CSRF hlida engine sam u kazdeho requestu jinou metodou nez GET, HEAD a OPTIONS
    # (conf http.csrf_check => 1): bez platneho tokenu se akce nezavola a odpoved je 403.

    $self->{'defined'}->{'send'} = {parameters => ['name', 'email', 'topic']};
    $self->{'rules'}->{'send'}->{'name'}    = [['is_regx', 'error_name', 'parameter', qr/\A[^\x00-\x1f\x7f]{2,60}\z/]];
    $self->{'rules'}->{'send'}->{'email'}   = [['is_email', 'error_email', 'parameter']];
    $self->{'rules'}->{'send'}->{'topic'}   = [['is_enum', 'error_topic', 'parameter', 'question', 'bug', 'praise']];
    $self->{'rules'}->{'send'}->{'message'} = [['is_regx', 'error_message', 'parameter', qr/\A[^\x00-\x08\x0b\x0c\x0e-\x1f\x7f]{1,500}\z/]];
    $self->{'rules'}->{'send'}->{'copy'}    = [['is_regx', 'error_copy', 'parameter', qr/\A1\z/]];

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

    Vykresli stranku ukazky s formularem.

=cut

sub default {
    my $self = shift;
    return $self->show();
}

=head2 B<[Private] show()>

    Spolecne vykresleni stranky (layout vzhledu + Pages/formular/main.html).

=cut

sub show {
    my $self = shift;

    $WEB->setIDP("formular");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(
        html_main => "Pages/formular/main.html",
    );
    return;
}

=head2 B<[Public] send()>

    Zpracuje formular (jen POST, token proti CSRF a hodnoty uz zkontroloval engine): ulozi zpravu
    pro uzivatele a presmeruje zpet na formular. Ukazka nic neuklada ani neodesila.

=cut

sub send {
    my $self = shift;

    # sem se request dostane jen metodou POST, s platnym tokenem a s hodnotami, ktere prosly pravidly
    my %form = map { $_ => $USER->getParam($_, 0, '') } qw(name email topic message copy);

    # ... tady by web data ulozil do databaze nebo odeslal e-mailem ...

    # Zprava uzivateli prezije presmerovani. Hodnoty z formulare jsou promenne sablony zpravy
    # (ta je tiskne pres filtr html) - nikdy se nespojuji do textu sablony.
    $WEB->setMessenger("Pages/formular/sent.html", form => \%form);

    # Po zapisu vzdy presmerovani (Post/Redirect/Get): obnoveni stranky formular neodesle znovu.
    $WEB->redirect($WEB->url(page => 'formular', func => 'default'));
    return;
}

=head2 B<[Public] error($error)>

    Chyby validace (pole klicu error_*): zobrazi je v messengeru a znovu vykresli formular
    s odeslanymi hodnotami (sablona je bere z promenne parameters); pri AJAX requestu vraci 400.

=cut

sub error {
    my ($self, $error) = @_;

    $WEB->setMessenger("Pages/formular/msg.html", msg_error => $error);
    return 400 if ($USER->getParam("ajax_request", 0, undef));
    return $self->show();
}

1;
```

Šablona stránky: formulář (pole Jméno šablonou `templates/form_field.html`, ostatní ručně) a dvě
tlačítka pro requesty, které engine odmítne:

<!-- pwe-web: ukazky.web | soubor Pages/formular/main.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]
<h1 class="border-bottom pb-2 mb-3">[% rb.h1 %]</h1>
<p class="lead">[% rb.intro %]</p>

[% WRAPPER Sites/Default/ukazka.html title=rb.form_title %]
<form action="[% script_name | html %]" method="POST">
  [% INCLUDE templates/csrf.html %]
  <input type="hidden" name="page" value="formular" />
  <input type="hidden" name="func" value="send" />
  [% INCLUDE templates/form_field.html field={ name='name' label=rb.form_name required=1 maxlength=60 id='formular-name' } %]
  <div class="mb-3">
    <label class="form-label" for="formular-email">[% rb.form_email %]</label>
    <input type="email" class="form-control" id="formular-email" name="email" maxlength="254" required value="[% parameters.email | html %]" />
  </div>
  <div class="mb-3">
    <label class="form-label" for="formular-topic">[% rb.form_topic %]</label>
    <select class="form-select" id="formular-topic" name="topic">
      [% FOREACH topic IN ['question', 'bug', 'praise'] %]
      <option value="[% topic | html %]"[% IF parameters.topic == topic %] selected[% END %]>[% rb.topic.$topic %]</option>
      [% END %]
    </select>
  </div>
  <div class="mb-3">
    <label class="form-label" for="formular-message">[% rb.form_message %]</label>
    <textarea class="form-control" id="formular-message" name="message" rows="3" maxlength="500">[% parameters.message | html %]</textarea>
  </div>
  <div class="form-check mb-3">
    <input type="checkbox" class="form-check-input" id="formular-copy" name="copy" value="1"[% IF parameters.copy %] checked[% END %] />
    <label class="form-check-label" for="formular-copy">[% rb.form_copy %]</label>
  </div>
  <button type="submit" class="btn btn-primary">[% rb.form_submit %]</button>
</form>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.field_title %]
<p class="mb-0">[% rb.field_result %]</p>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.send_title %]
<p class="mb-0">[% rb.send_result %]</p>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.reject_title %]
<p><a class="btn btn-outline-secondary" href="[% pwe.url(page='formular', func='send') | html %]">[% rb.reject_get %]</a></p>
<form action="[% script_name | html %]" method="POST" class="mb-0">
  <input type="hidden" name="csrf_token" value="neplatny-token" />
  <input type="hidden" name="page" value="formular" />
  <input type="hidden" name="func" value="send" />
  <button type="submit" class="btn btn-outline-secondary">[% rb.reject_token %]</button>
</form>
[% END %]
```

Šablona zprávy po úspěšném odeslání — hodnoty formuláře dostává v proměnné `form`:

<!-- pwe-web: ukazky.web | soubor Pages/formular/sent.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]
<div id="messenger-body" class="alert alert-success alert-dismissible fade show" role="alert">
  <strong>[% rb.sent_title %]</strong>
  <ul class="mb-0">
    <li>[% rb.form_name %]: [% form.name | html %]</li>
    <li>[% rb.form_email %]: [% form.email | html %]</li>
    <li>[% rb.form_topic %]: [% form.topic | html %]</li>
    [% IF form.message.length %]<li>[% rb.form_message %]: [% form.message | html | html_line_break %]</li>[% END %]
    [% IF form.copy %]<li>[% rb.sent_copy %]</li>[% END %]
  </ul>
  <button type="button" class="btn-close" data-bs-dismiss="alert" aria-label="Close"></button>
</div>
```

Šablona zprávy s chybami validace:

<!-- pwe-web: ukazky.web | soubor Pages/formular/msg.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]

[% INCLUDE templates/messenger.html %]
```

Texty stránky. Text chyby `rb.msg.<klíč>` se vypíše ve zprávě a u pole kresleného šablonou
`form_field.html` i pod ním:

<!-- pwe-web: ukazky.web | soubor Pages/formular/rb.tmpl -->
```text
[% # RESOURCE BUNDLE (CZE) - ukazka: formulare %]

[% SET rb.h1 = "Formuláře" %]
[% SET rb.intro = "Akce, která něco mění (ukládá, maže, odesílá), přijímá jen metodu POST a změna se odesílá formulářem, ne odkazem. Formulář nese token proti CSRF, vstup kontrolují atributy stránky a po zápisu následuje přesměrování." %]

[% SET rb.form_title = "Formulář a atributy akce" %]
[% SET rb.form_name = "Jméno" %]
[% SET rb.form_email = "E-mail" %]
[% SET rb.form_topic = "Téma" %]
[% SET rb.topic.question = "Dotaz" %]
[% SET rb.topic.bug = "Chyba" %]
[% SET rb.topic.praise = "Pochvala" %]
[% SET rb.form_message = "Zpráva (nepovinná, nejvýše 500 bajtů)" %]
[% SET rb.form_copy = "Poslat mi kopii" %]
[% SET rb.form_submit = "Odeslat" %]

[% SET rb.field_title = "Pole šablonou form_field.html a chyba u pole" %]
[% SET rb.field_result = "Pole Jméno ve formuláři nahoře kreslí šablona enginu. Zadej do něj jediné písmeno a formulář odešli: prohlížeč hodnotu pustí, pravidlo na serveru ne &ndash; chyba se vypíše přímo pod polem i ve zprávě nad stránkou." %]

[% SET rb.send_title = "Zpracování, zpráva uživateli a přesměrování" %]
[% SET rb.send_result = "Odešli formulář nahoře: po úspěchu se nad stránkou objeví zelená zpráva s odeslanými hodnotami, po chybě červená zpráva s texty chyb a formulář zůstane vyplněný." %]
[% SET rb.sent_title = "Formulář přijat (ukázka nic neodeslala):" %]
[% SET rb.sent_copy = "kopie vyžádána" %]

[% SET rb.reject_title = "Co engine odmítne sám" %]
[% SET rb.reject_get = "GET na akci send &rarr; 405" %]
[% SET rb.reject_token = "POST s neplatným tokenem &rarr; 403" %]

[% SET rb.msg.error_exist__name = "Vyplň jméno." %]
[% SET rb.msg.error_exist__email = "Vyplň e-mail." %]
[% SET rb.msg.error_exist__topic = "Vyber téma." %]
[% SET rb.msg.error_name = "Jméno má mít 2 až 60 bajtů bez řídicích znaků." %]
[% SET rb.msg.error_email = "E-mail nemá platný tvar." %]
[% SET rb.msg.error_topic = "Neznámé téma." %]
[% SET rb.msg.error_message = "Zpráva smí mít nejvýše 500 bajtů a nesmí obsahovat řídicí znaky." %]
[% SET rb.msg.error_copy = "Neplatná hodnota zaškrtávacího pole." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

<!-- pwe-web: ukazky.web | soubor Pages/formular/rb_EN.tmpl -->
```text
[% # RESOURCE BUNDLE (EN) - example: forms %]

[% SET rb.h1 = "Forms" %]
[% SET rb.intro = "An action that changes something (saves, deletes, sends) accepts only the POST method, and the change is sent by a form, not by a link. The form carries a CSRF token, the input is checked by page attributes and a redirect follows the write." %]

[% SET rb.form_title = "The form and the action attributes" %]
[% SET rb.form_name = "Name" %]
[% SET rb.form_email = "E-mail" %]
[% SET rb.form_topic = "Topic" %]
[% SET rb.topic.question = "Question" %]
[% SET rb.topic.bug = "Bug" %]
[% SET rb.topic.praise = "Praise" %]
[% SET rb.form_message = "Message (optional, at most 500 bytes)" %]
[% SET rb.form_copy = "Send me a copy" %]
[% SET rb.form_submit = "Send" %]

[% SET rb.field_title = "A field from the form_field.html template and an error at the field" %]
[% SET rb.field_result = "The Name field in the form above is rendered by the engine template. Type a single letter into it and send the form: the browser lets the value through, the rule on the server does not &ndash; the error is printed right below the field and in the message above the page." %]

[% SET rb.send_title = "Processing, the user message and the redirect" %]
[% SET rb.send_result = "Send the form above: on success a green message with the submitted values appears at the top of the page, on error a red message with the error texts appears and the form stays filled in." %]
[% SET rb.sent_title = "Form accepted (the example sent nothing):" %]
[% SET rb.sent_copy = "copy requested" %]

[% SET rb.reject_title = "What the engine rejects by itself" %]
[% SET rb.reject_get = "GET to the send action &rarr; 405" %]
[% SET rb.reject_token = "POST with an invalid token &rarr; 403" %]

[% SET rb.msg.error_exist__name = "Fill in the name." %]
[% SET rb.msg.error_exist__email = "Fill in the e-mail." %]
[% SET rb.msg.error_exist__topic = "Choose a topic." %]
[% SET rb.msg.error_name = "The name should have 2 to 60 bytes without control characters." %]
[% SET rb.msg.error_email = "The e-mail is not valid." %]
[% SET rb.msg.error_topic = "Unknown topic." %]
[% SET rb.msg.error_message = "The message may have at most 500 bytes and must not contain control characters." %]
[% SET rb.msg.error_copy = "Invalid checkbox value." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

## Ověření

Request `POST …` posílá tělo s platným tokenem návštěvníka; poznámka „bez tokenu“ znamená tělo přesně
tak, jak je zapsané.

<!-- pwe-web: ukazky.web | overeni -->
| Request | Stav | Odpověď obsahuje | Odpověď neobsahuje |
| --- | --- | --- | --- |
| `page=formular&func=default` | 200 | `Content-Type: text/html; charset=UTF-8` `<html lang="cs"` `</html>` `<h1 class="border-bottom pb-2 mb-3">Formuláře</h1>` `<form action="pwe.fcgi" method="POST"><input type="hidden" name="csrf_token" value="` `name="func" value="send"` `<label class="form-label" for="formular-name">Jméno <span class="text-danger" aria-hidden="true">*</span></label>` `<input type="text" class="form-control" id="formular-name" name="name" value="" maxlength="60" required>` `dropdown-item active` | `is-invalid` `invalid-feedback` `alert-success` `alert-danger` `[%` `%]` |
| `page=formular&func=default` | 200 | `href="pwe.fcgi?page=formular&amp;func=send"` `name="csrf_token" value="neplatny-token"` | |
| `page=formular&func=send` | 405 | `Allow: POST, OPTIONS` `<strong>Chyba 405</strong>` | `alert-success` |
| `page=formular&func=send&name=Eva&email=eva%40example.com&topic=question` | 405 | `Allow: POST, OPTIONS` | `Location:` |
| `POST page=formular&func=send&name=Eva&email=eva%40example.com&topic=question` bez tokenu | 403 | `<strong>Chyba 403</strong>` | `Location:` |
| `POST page=formular&func=send&name=Eva&email=eva%40example.com&topic=question&csrf_token=neplatny-token` bez tokenu | 403 | `<strong>Chyba 403</strong>` | `Location:` |
| `page=formular&func=default` | 200 | `Formuláře</h1>` | `alert-success` |
| `POST page=formular&func=send&name=Eva+Nov%C3%A1&email=eva%40example.com&topic=question&message=Ahoj%0Asv%C4%9Bte&copy=1` | 303 | `Location: ` `?page=formular&func=default` | |
| `page=formular&func=default` | 200 | `alert alert-success` `<strong>Formulář přijat (ukázka nic neodeslala):</strong>` `<li>Jméno: Eva Nová</li>` `<li>E-mail: eva@example.com</li>` `<li>Téma: question</li>` `Ahoj<br />` `<li>kopie vyžádána</li>` `id="formular-name" name="name" value=""` | `alert-danger` |
| `page=formular&func=default` | 200 | `Formuláře</h1>` | `alert-success` `Eva Nová` |
| `POST page=formular&func=send&name=E&email=eva%40example.com&topic=bug&message=Ahoj&copy=1` | 200 | `alert alert-danger` `<li>Jméno má mít 2 až 60 bajtů bez řídicích znaků.</li>` `<input type="text" class="form-control is-invalid" id="formular-name" name="name" value="E" maxlength="60" required aria-invalid="true" aria-describedby="formular-name-error">` `<div id="formular-name-error" class="invalid-feedback">` `<span class="d-block">Jméno má mít 2 až 60 bajtů bez řídicích znaků.</span>` | `alert-success` `Location:` |
| `POST page=formular&func=send&name=E&email=eva%40example.com&topic=bug&message=Ahoj&copy=1` | 200 | `name="email" maxlength="254" required value="eva@example.com"` `<option value="bug" selected>Chyba</option>` `maxlength="500">Ahoj</textarea>` `name="copy" value="1" checked` | `<option value="question" selected>` |
| `page=formular&func=default` | 200 | `id="formular-name" name="name" value=""` | `alert-danger` `is-invalid` |
| `POST page=formular&func=send` | 200 | `<li>Vyplň jméno.</li>` `<li>Vyplň e-mail.</li>` `<li>Vyber téma.</li>` `<span class="d-block">Vyplň jméno.</span>` | `Location:` |
| `POST page=formular&func=send&name=Eva&email=spatne&topic=question` | 200 | `<li>E-mail nemá platný tvar.</li>` `id="formular-name" name="name" value="Eva"` `required value="spatne"` | `is-invalid` `Location:` |
| `POST page=formular&func=send&name=Eva&email=eva%40example.com&topic=jine` | 200 | `<li>Neznámé téma.</li>` | `Location:` |
| `POST page=formular&func=send&name=Eva&email=eva%40example.com&topic=question&copy=2` | 200 | `<li>Neplatná hodnota zaškrtávacího pole.</li>` | `Location:` |
| `POST page=formular&func=send&name=Eva&email=eva%40example.com&topic=question&message=Ahoj%07` | 200 | `<li>Zpráva smí mít nejvýše 500 bajtů a nesmí obsahovat řídicí znaky.</li>` | `Location:` |
| `POST page=formular&func=send&name=%22%3E%3Cscript%3Ealert(1)%3C%2Fscript%3E&email=spatne&topic=question` | 200 | `value="&quot;&gt;&lt;script&gt;alert(1)&lt;/script&gt;"` `E-mail nemá platný tvar.` | `<script>alert(1)` |
| `POST page=formular&func=send&name=Eva&email=%3Cscript%3Ealert(1)%3C%2Fscript%3E&topic=question&message=%3C%2Ftextarea%3E%3Cscript%3Ealert(1)%3C%2Fscript%3E` | 200 | `E-mail nemá platný tvar.` `required value="&lt;script&gt;alert(1)&lt;/script&gt;"` `maxlength="500">&lt;/textarea&gt;&lt;script&gt;alert(1)&lt;/script&gt;</textarea>` | `<script>alert(1)` |
| `POST page=formular&func=send&name=Eva&email=eva%40example.com&topic=%3Cscript%3Ealert(1)%3C%2Fscript%3E&copy=%3Cscript%3Ealert(1)%3C%2Fscript%3E` | 200 | `<li>Neznámé téma.</li>` `<li>Neplatná hodnota zaškrtávacího pole.</li>` | `<script>alert(1)` `Location:` |
| `POST page=formular&func=send&name=%3Cscript%3Ealert(1)%3C%2Fscript%3E&email=eva%40example.com&topic=praise&message=%3Cb%3Etu%C4%8Dn%C4%9B%3C%2Fb%3E` | 303 | `Location: ` `?page=formular&func=default` | |
| `page=formular&func=default` | 200 | `alert alert-success` `<li>Jméno: &lt;script&gt;alert(1)&lt;/script&gt;</li>` `<li>Téma: praise</li>` `&lt;b&gt;tučně&lt;/b&gt;` | `<script>alert(1)` `<b>tučně</b>` `kopie vyžádána` |
| `page=default&func=setlanguage&lang=EN` | 200 | `<html lang="en"` | |
| `page=formular&func=default` | 200 | `Forms</h1>` `<label class="form-label" for="formular-name">Name <span class="text-danger" aria-hidden="true">*</span></label>` `<option value="praise">Praise</option>` | `Formuláře` `Jméno` |
| `POST page=formular&func=send&name=E&email=eva%40example.com&topic=question` | 200 | `<li>The name should have 2 to 60 bytes without control characters.</li>` `<span class="d-block">The name should have 2 to 60 bytes without control characters.</span>` | `Jméno má mít` |
| `POST page=formular&func=send&name=Eva&email=eva%40example.com&topic=question` | 303 | `Location: ` `?page=formular&func=default` | |
| `page=formular&func=default` | 200 | `<strong>Form accepted (the example sent nothing):</strong>` `<li>Name: Eva</li>` `<li>Topic: question</li>` | `copy requested` `Formulář přijat` |

---

Další: [06 — AJAX](06-ajax.md)
