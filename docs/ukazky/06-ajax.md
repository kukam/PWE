# Ukázky 06 — AJAX

[← 05 — Formuláře](05-formulare.md) · [Rozcestník](README.md) · další: [07 — Zprávy uživateli](07-zpravy-uzivateli.md)

Knihovna `assets/javascript/pwe.js` z enginu umí tři věci: odkaz, který přepíše části stránky podle JSON
odpovědi, odkaz, který vloží HTML fragment do elementu, a formulář odeslaný bez načtení stránky.
Ke každému requestu přidá parametr `ajax_request=1` a hlavičku `X-CSRF-Token` s tokenem z hlavičky
dokumentu. Stránka k tomu nepotřebuje žádný vlastní skript: chování zapínají atributy `data-pwe-*`,
takže funguje i s politikou CSP, která skript napsaný přímo ve stránce nespustí. Referenční popis:
[10 — AJAX](../10-ajax.md).

## Kostra stránky

<!-- pwe-web: ukazky.web | prikaz -->
```bash
make module TYPE=page WEB=ukazky.web NAME=ajax ARGS='--site Default'
```

Generátor založí `Pages/ajax/ajax.pm` s akcí `default`, šablony `main.html` a `msg.html` a texty
`rb.tmpl` a `rb_EN.tmpl`. Následující soubory je nahrazují celé; šablony `clock.html`, `echo.html`
a `zone.html` jsou nové.

## Co stránka předvádí

Stránka má šest rámečků. Akce `clock`, `echo`, `remove` a `zone` obslouží AJAX i obyčejný request:
s parametrem `ajax_request` odpoví jen změněnou částí stránky, bez něj (prohlížeč bez JavaScriptu)
vykreslí stránku celou.

### Odkaz s JSON odpovědí: printAjaxLayout

Šablona `templates/href.tmpl` s `ajaxjson="1"` udělá z odkazu AJAX volání (`replaceHTML`): odkaz dostane
atributy `data-pwe-href` a `data-pwe-ajax="json"`. Akce odpoví hlavičkou typu `ajax` a metodou
`printAjaxLayout`: pro každé id z `ajax_id` vyrenderuje šablonu z `ajax_tmpl` a `pwe.js` jí nahradí obsah
elementu. Odpověď má tvar `{"REPLACE":[{"ID":"ajax-clock","HTML":"…"}]}`. Stejnou šablonu (`clock.html`)
používá i první vykreslení stránky — `main.html` ji vkládá direktivou `INCLUDE`. Šablona fragmentu si
texty načítá sama prvním řádkem `PROCESS templates/resource_bundle.tmpl`. Vedle času vypisuje číslo
procesu enginu, který request obsloužil.

### Odkaz s HTML odpovědí

S `ajaxhtml="1"` volá odkaz `replaceHTMLSimple`: akce vytiskne obyčejné HTML (šablonu vyrenderovanou
metodou `genTmpl`) a `pwe.js` ho vloží do elementu z parametru `dst`. Parametr `dst` je selektor CSS
cílového elementu – píše ho autor šablony, nikdy to nesmí být hodnota od uživatele.

### Formulář odeslaný AJAXem

Atribut `data-pwe-ajaxform` přepne formulář na odesílání AJAXem. Formulář zůstává běžným formulářem
s metodou POST, tokenem proti CSRF a skrytými poli `page` a `func`, takže funguje i bez JavaScriptu.
Akce `echo` přepíše element `ajax-echo` a uloží zprávu; tu `printAjaxLayout` přidá do odpovědi sám jako
položku s id `messenger`. Chybu validace vrací metoda `error` kódem 400 a `pwe.js` zprávu z odpovědi
zobrazí nad stránkou. Zkus odeslat prázdné pole nebo `<b>text</b>`.

### Dotaz před odesláním: data-pwe-confirm

Atribut `data-pwe-confirm` na formuláři, tlačítku nebo odkazu položí před akcí dotaz s textem z atributu;
po odmítnutí se nic neodešle. Stránka k tomu nepotřebuje atribut `onclick` ani vlastní skript. Dotaz je
jen pohodlí pro uživatele – ochranou akce zůstává metoda POST a token proti CSRF. Akce `remove` nic
nemaže, jen uloží zprávu; odpověď `printAjaxLayout()` bez argumentů nese samotnou zprávu.

### Odeslání změnou pole: data-pwe-autosubmit

Pole s atributem `data-pwe-autosubmit` odešle svůj formulář, jakmile se jeho hodnota změní – typicky
výběr filtru nad seznamem. Formulář je tu navíc `data-pwe-ajaxform`, odešle se tedy AJAXem (metodou GET,
akce jen čte) a odpověď přepíše celý blok včetně výběru, takže v něm zůstane zvolená hodnota. Bez
JavaScriptu formulář odešle tlačítko v elementu `noscript`.

### Akce s odpovědí JSON: atribut json a printJson

Atribut `json` dělá z akce koncový bod API: odpověď posílá `$WEB->printJson` a chybové odpovědi jsou také
JSON, ne chybová stránka. Chybu validace vrátí engine sám kódem 400 s klíči chyb podle parametru
(`fields`) – texty k nim má klient v `rb.msg.<klíč>`. Request metodou POST by musel nést tělo JSON
a token v hlavičce `X-CSRF-Token`; tato akce jen čte, stačí jí GET. Číslo se do JSON zapíše bez
uvozovek, když vzniklo početní operací (`0 + $n`); odkazy `\1` a `\0` jsou `true` a `false`.

## Soubory stránky

<!-- pwe-web: ukazky.web | soubor Pages/ajax/ajax.pm -->
```perl
package Pages::ajax::ajax;

=head1 NAME

Pages::ajax::ajax - ukazka: AJAX s pwe.js (odkaz, HTML fragment, formular, printAjaxLayout, atributy data-pwe-*, odpoved JSON)

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Ukazkova stranka. Registrovane akce (?page=ajax&func=...):
      default  - vykresli stranku
      clock    - AJAX odkaz (JSON pro pwe.js): prepise element s casem serveru
      fragment - AJAX odkaz (HTML fragment): vrati kus HTML, ktery pwe.js vlozi do elementu
      echo     - AJAX formular (jen POST, token proti CSRF): vypise odeslany text
      remove   - AJAX formular s dotazem pred odeslanim (data-pwe-confirm; jen POST)
      zone     - formular odeslany zmenou vyberu (data-pwe-autosubmit): cas v jinem pasmu
      api      - odpoved JSON (atribut json, printJson): druha mocnina parametru n
    Akce clock, echo, remove a zone bez parametru ajax_request (bez JavaScriptu) vykresli
    celou stranku.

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
    $self->{'func'}->{'clock'}    = [];
    $self->{'func'}->{'fragment'} = [];

    $self->{'func'}->{'echo'}    = [];
    $self->{'method'}->{'echo'}  = ['POST'];
    $self->{'error'}->{'echo'}   = "error";
    $self->{'defined'}->{'echo'} = {parameters => ['text']};
    $self->{'rules'}->{'echo'}->{'text'} = [['is_regx', 'error_text', 'parameter', qr/\A[^\x00-\x1f\x7f]{1,80}\z/]];

    $self->{'func'}->{'remove'}   = [];
    $self->{'method'}->{'remove'} = ['POST'];

    $self->{'func'}->{'zone'}  = [];
    $self->{'error'}->{'zone'} = "error";
    $self->{'rules'}->{'zone'}->{'shift'} = [['is_regx', 'error_shift', 'parameter', qr/\A[0129]\z/]];

    # Atribut json: chybove odpovedi akce jsou JSON, ne chybova stranka. Akce nema atribut error,
    # chybu validace proto vraci engine: 400 s klici chyb podle parametru (fields).
    $self->{'func'}->{'api'} = [];
    $self->{'json'}->{'api'} = 1;
    $self->{'rules'}->{'api'}->{'n'} = [['is_regx', 'error_n', 'parameter', qr/\A[0-9]{1,4}\z/]];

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

    Vykresli stranku ukazky.

=cut

sub default {
    my $self = shift;
    return $self->show();
}

=head2 B<[Private] show(%tmpl)>

    Spolecne vykresleni cele stranky (layout vzhledu + Pages/ajax/main.html); %tmpl jsou
    promenne sablony.

=cut

sub show {
    my ($self, %tmpl) = @_;

    $WEB->setIDP("ajax");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(
        html_main => "Pages/ajax/main.html",
        clock     => $self->getClock(),
        zone      => $self->getZone(0),
        %tmpl,
    );
    return;
}

=head2 B<[Private] getClock()>

    Data akci clock a fragment: cas serveru (UTC) a cislo procesu enginu, ktery request obslouzil.

=cut

sub getClock {
    my $self = shift;

    my @t = gmtime();
    return {time => sprintf("%02d:%02d:%02d UTC", $t[2], $t[1], $t[0]), pid => $$};
}

=head2 B<[Public] clock()>

    AJAX odkaz s JSON odpovedi: prepise obsah elementu ajax-clock sablonou Pages/ajax/clock.html.
    Bez parametru ajax_request vykresli celou stranku.

=cut

sub clock {
    my $self = shift;

    # pwe.js pridava ke kazdemu AJAX requestu parametr ajax_request=1
    return $self->show() unless ($USER->getParam("ajax_request", 0, undef));

    # odpoved {"REPLACE":[{"ID":"ajax-clock","HTML":"..."}]}: pwe.js nahradi obsah elementu s danym id
    $WEB->printHttpHeader(type => 'ajax');
    $WEB->printAjaxLayout(
        ajax_id   => ['ajax-clock'],
        ajax_tmpl => ['Pages/ajax/clock.html'],
        ajax_data => {clock => $self->getClock()},
    );
    return;
}

=head2 B<[Public] fragment()>

    AJAX odkaz s HTML odpovedi: vrati vyrenderovanou sablonu Pages/ajax/clock.html, kterou
    pwe.js (replaceHTMLSimple) vlozi do ciloveho elementu.

=cut

sub fragment {
    my $self = shift;

    $WEB->printHttpHeader();
    print $WEB->genTmpl("Pages/ajax/clock.html", clock => $self->getClock());
    return;
}

=head2 B<[Public] echo()>

    AJAX formular (jen POST, token proti CSRF): prepise element ajax-echo odeslanym textem
    a prida zpravu do messengeru. Bez parametru ajax_request vykresli celou stranku.

=cut

sub echo {
    my $self = shift;

    my %echo = (text => $USER->getParam("text", 0, ''));
    $echo{'length'} = length($echo{'text'});

    $WEB->setMessenger("Pages/ajax/msg.html", msg_allright => ['ok_echo']);
    return $self->show(echo => \%echo) unless ($USER->getParam("ajax_request", 0, undef));

    # zprava z messengeru se do odpovedi prida sama (polozka s ID "messenger")
    $WEB->printHttpHeader(type => 'ajax');
    $WEB->printAjaxLayout(ajax_id => ['ajax-echo'], ajax_tmpl => ['Pages/ajax/echo.html'], ajax_data => {echo => \%echo});
    return;
}

=head2 B<[Public] remove()>

    AJAX formular s atributem data-pwe-confirm (jen POST, token proti CSRF): ulozi zpravu
    o provedeni (nic nemaze). Bez parametru ajax_request vykresli celou stranku.

=cut

sub remove {
    my $self = shift;

    # Dotaz klade pwe.js pred odeslanim formulare; server o nem nevi (bez JavaScriptu se formular
    # odesle rovnou), akci proto dal chrani metoda POST a token proti CSRF.
    $WEB->setMessenger("Pages/ajax/msg.html", msg_allright => ['ok_remove']);
    return $self->show() unless ($USER->getParam("ajax_request", 0, undef));

    $WEB->printHttpHeader(type => 'ajax');
    $WEB->printAjaxLayout();
    return;
}

=head2 B<[Private] getZone($shift)>

    Data akce zone: cas serveru posunuty o $shift hodin od UTC.

=cut

sub getZone {
    my ($self, $shift) = @_;

    my @t = gmtime(time() + 3600 * $shift);
    return {shift => $shift, time => sprintf("%02d:%02d:%02d", $t[2], $t[1], $t[0])};
}

=head2 B<[Public] zone()>

    Formular odeslany zmenou vyberu (data-pwe-autosubmit): prepise element ajax-zone sablonou
    Pages/ajax/zone.html s casem v pasmu z parametru shift. Bez parametru ajax_request
    vykresli celou stranku.

=cut

sub zone {
    my $self = shift;

    my $zone = $self->getZone($USER->getParam("shift", 0, 0));
    return $self->show(zone => $zone) unless ($USER->getParam("ajax_request", 0, undef));

    # odpoved prepise cely blok vcetne formulare - ve vyberu tak zustane zvolena hodnota
    $WEB->printHttpHeader(type => 'ajax');
    $WEB->printAjaxLayout(ajax_id => ['ajax-zone'], ajax_tmpl => ['Pages/ajax/zone.html'], ajax_data => {zone => $zone});
    return;
}

=head2 B<[Public] api()>

    Akce s odpovedi JSON (atribut json): vraci parametr n, jeho druhou mocninu, zda je sudy,
    a cas serveru. Neplatny parametr odmitne engine odpovedi 400 ve formatu JSON.

=cut

sub api {
    my $self = shift;

    my $n = $USER->getParam("n", 0, 0);

    # cislo se zapise bez uvozovek, kdyz vzniklo pocetni operaci; \1 a \0 jsou true a false
    my %data = (n => 0 + $n, square => $n * $n, even => ($n % 2 ? \0 : \1), time => $self->getClock()->{'time'});
    return $WEB->printJson(\%data);
}

=head2 B<[Public] error($error)>

    Chyby validace (pole klicu error_*): ulozi je do messengeru; pri AJAX requestu vraci 400
    (pwe.js zpravu z chybove odpovedi zobrazi), jinak znovu vykresli stranku.

=cut

sub error {
    my ($self, $error) = @_;

    $WEB->setMessenger("Pages/ajax/msg.html", msg_error => $error);
    return 400 if ($USER->getParam("ajax_request", 0, undef));
    return $self->show();
}

1;
```

Šablona stránky. Atributy odkazů píše `templates/href.tmpl`; adresu dostává neescapovanou (proměnná
z `pwe.url`) a escapuje ji sama. Formuláře a odkazy mají `id` — na prvku s `id` ukazuje `pwe.js` průběh
requestu:

<!-- pwe-web: ukazky.web | soubor Pages/ajax/main.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]
<h1 class="border-bottom pb-2 mb-3">[% rb.h1 %]</h1>
<p class="lead">[% rb.intro %]</p>

[% WRAPPER Sites/Default/ukazka.html title=rb.clock_title %]
[% clock_url = pwe.url(page='ajax', func='clock') %]
<p><a id="ajax-clock-link" class="btn btn-primary" [% INCLUDE templates/href.tmpl ajaxjson="1" href=clock_url %]>[% rb.clock_button %]</a></p>
<div id="ajax-clock">[% INCLUDE Pages/ajax/clock.html %]</div>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.fragment_title %]
[% fragment_url = pwe.url(page='ajax', func='fragment') %]
<p><a id="ajax-fragment-link" class="btn btn-primary" [% INCLUDE templates/href.tmpl ajaxhtml="1" href=fragment_url dst="#ajax-fragment" %]>[% rb.fragment_button %]</a></p>
<div id="ajax-fragment" class="text-body-secondary">[% rb.fragment_empty %]</div>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.echo_title %]
<form id="ajax-echo-form" action="[% script_name | html %]" method="POST" class="row g-2 mb-3" data-pwe-ajaxform>
  [% INCLUDE templates/csrf.html %]
  <input type="hidden" name="page" value="ajax" />
  <input type="hidden" name="func" value="echo" />
  <div class="col"><input type="text" class="form-control" name="text" maxlength="80" aria-label="[% rb.echo_label %]" /></div>
  <div class="col-auto"><button type="submit" class="btn btn-primary">[% rb.echo_submit %]</button></div>
</form>
<div id="ajax-echo">[% INCLUDE Pages/ajax/echo.html %]</div>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.confirm_title %]
<form id="ajax-remove-form" action="[% script_name | html %]" method="POST" class="mb-0" data-pwe-ajaxform data-pwe-confirm="[% rb.confirm_question | html %]">
  [% INCLUDE templates/csrf.html %]
  <input type="hidden" name="page" value="ajax" />
  <input type="hidden" name="func" value="remove" />
  <button type="submit" class="btn btn-danger">[% rb.confirm_submit %]</button>
</form>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.zone_title %]
<div id="ajax-zone">[% INCLUDE Pages/ajax/zone.html %]</div>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.api_title %]
<p><a id="ajax-api-link" class="btn btn-primary" href="[% pwe.url(page='ajax', func='api', n=7) | html %]" target="_blank" rel="noopener">[% rb.api_ok %]</a></p>
<p class="mb-0"><a id="ajax-api-bad" class="btn btn-outline-secondary" href="[% pwe.url(page='ajax', func='api', n='abc') | html %]" target="_blank" rel="noopener">[% rb.api_bad %]</a></p>
[% END %]
```

Fragment s časem serveru. Vkládá ho `main.html` a renderují ho akce `clock` a `fragment`:

<!-- pwe-web: ukazky.web | soubor Pages/ajax/clock.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]
<span class="badge text-bg-primary">[% clock.time | html %]</span>
<span class="text-body-secondary">[% rb.clock_pid %] <strong>[% clock.pid | html %]</strong></span>
```

Fragment s výsledkem formuláře (hodnota od uživatele přes filtr `html`):

<!-- pwe-web: ukazky.web | soubor Pages/ajax/echo.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]
[% IF echo %]
<p class="mb-0">[% rb.echo_result %] <strong>[% echo.text | html %]</strong> (<span>[% echo.length | html %]</span> [% rb.echo_bytes %])</p>
[% ELSE %]
<p class="mb-0 text-body-secondary">[% rb.echo_empty %]</p>
[% END %]
```

Fragment s výběrem pásma. Formulář je uvnitř elementu `ajax-zone`, který odpověď přepisuje:

<!-- pwe-web: ukazky.web | soubor Pages/ajax/zone.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]
<form id="ajax-zone-form" action="[% script_name | html %]" method="GET" class="row g-2 align-items-center mb-0" data-pwe-ajaxform>
  <input type="hidden" name="page" value="ajax" />
  <input type="hidden" name="func" value="zone" />
  <div class="col-auto">
    <select class="form-select" name="shift" aria-label="[% rb.zone_label %]" data-pwe-autosubmit>
      [% FOREACH hours IN [0, 1, 2, 9] %]
      <option value="[% hours | html %]"[% IF zone.shift == hours %] selected[% END %]>UTC+[% hours | html %]</option>
      [% END %]
    </select>
  </div>
  <div class="col-auto"><span class="badge text-bg-primary">[% zone.time | html %]</span></div>
  <noscript><div class="col-auto"><button type="submit" class="btn btn-secondary">[% rb.zone_submit %]</button></div></noscript>
</form>
```

Šablona zprávy pro messenger:

<!-- pwe-web: ukazky.web | soubor Pages/ajax/msg.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]

[% INCLUDE templates/messenger.html %]
```

Texty stránky; text dotazu `rb.confirm_question` tiskne šablona do atributu přes filtr `html`:

<!-- pwe-web: ukazky.web | soubor Pages/ajax/rb.tmpl -->
```text
[% # RESOURCE BUNDLE (CZE) - ukazka: AJAX %]

[% SET rb.h1 = "AJAX" %]
[% SET rb.intro = "Knihovna <code>pwe.js</code> z enginu přepíše část stránky odpovědí serveru a odešle formulář bez načtení stránky. Stránka k tomu nepotřebuje vlastní skript: chování zapínají atributy <code>data-pwe-*</code>." %]

[% SET rb.clock_title = "Odkaz s JSON odpovědí: printAjaxLayout" %]
[% SET rb.clock_button = "Zjistit čas serveru" %]
[% SET rb.clock_pid = "odpověděl proces enginu číslo" %]

[% SET rb.fragment_title = "Odkaz s HTML odpovědí" %]
[% SET rb.fragment_button = "Načíst fragment" %]
[% SET rb.fragment_empty = "Sem se vloží odpověď." %]

[% SET rb.echo_title = "Formulář odeslaný AJAXem" %]
[% SET rb.echo_label = "Text" %]
[% SET rb.echo_submit = "Odeslat AJAXem" %]
[% SET rb.echo_result = "Server přijal:" %]
[% SET rb.echo_bytes = "bajtů" %]
[% SET rb.echo_empty = "Zatím nic neodesláno." %]

[% SET rb.confirm_title = "Dotaz před odesláním: data-pwe-confirm" %]
[% SET rb.confirm_question = "Opravdu smazat? (Ukázka nic nemaže.)" %]
[% SET rb.confirm_submit = "Smazat záznam" %]

[% SET rb.zone_title = "Odeslání změnou pole: data-pwe-autosubmit" %]
[% SET rb.zone_label = "Časové pásmo" %]
[% SET rb.zone_submit = "Zobrazit" %]

[% SET rb.api_title = "Akce s odpovědí JSON: atribut json a printJson" %]
[% SET rb.api_ok = "Otevřít odpověď (n=7)" %]
[% SET rb.api_bad = "Neplatný parametr &rarr; 400" %]

[% SET rb.msg.ok_echo = "Formulář byl zpracován." %]
[% SET rb.msg.ok_remove = "Smazáno (ukázka nic nesmazala)." %]
[% SET rb.msg.error_exist__text = "Vyplň text." %]
[% SET rb.msg.error_text = "Text smí mít 1 až 80 bajtů a nesmí obsahovat řídicí znaky." %]
[% SET rb.msg.error_shift = "Neznámé časové pásmo." %]
[% SET rb.msg.error_n = "Parametr n je celé číslo od 0 do 9999." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

<!-- pwe-web: ukazky.web | soubor Pages/ajax/rb_EN.tmpl -->
```text
[% # RESOURCE BUNDLE (EN) - example: AJAX %]

[% SET rb.h1 = "AJAX" %]
[% SET rb.intro = "The engine library <code>pwe.js</code> rewrites a part of the page with the server response and sends a form without a page load. The page needs no script of its own: the behaviour is switched on by <code>data-pwe-*</code> attributes." %]

[% SET rb.clock_title = "A link with a JSON response: printAjaxLayout" %]
[% SET rb.clock_button = "Get the server time" %]
[% SET rb.clock_pid = "answered by engine process number" %]

[% SET rb.fragment_title = "A link with an HTML response" %]
[% SET rb.fragment_button = "Load the fragment" %]
[% SET rb.fragment_empty = "The response goes here." %]

[% SET rb.echo_title = "A form sent with AJAX" %]
[% SET rb.echo_label = "Text" %]
[% SET rb.echo_submit = "Send with AJAX" %]
[% SET rb.echo_result = "The server received:" %]
[% SET rb.echo_bytes = "bytes" %]
[% SET rb.echo_empty = "Nothing sent yet." %]

[% SET rb.confirm_title = "A question before sending: data-pwe-confirm" %]
[% SET rb.confirm_question = "Really delete? (The example deletes nothing.)" %]
[% SET rb.confirm_submit = "Delete the record" %]

[% SET rb.zone_title = "Sending on a field change: data-pwe-autosubmit" %]
[% SET rb.zone_label = "Time zone" %]
[% SET rb.zone_submit = "Show" %]

[% SET rb.api_title = "An action with a JSON response: the json attribute and printJson" %]
[% SET rb.api_ok = "Open the response (n=7)" %]
[% SET rb.api_bad = "Invalid parameter &rarr; 400" %]

[% SET rb.msg.ok_echo = "The form was processed." %]
[% SET rb.msg.ok_remove = "Deleted (the example deleted nothing)." %]
[% SET rb.msg.error_exist__text = "Fill in the text." %]
[% SET rb.msg.error_text = "The text may have 1 to 80 bytes and must not contain control characters." %]
[% SET rb.msg.error_shift = "Unknown time zone." %]
[% SET rb.msg.error_n = "The n parameter is a whole number from 0 to 9999." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

## Ověření

AJAX request se od obyčejného liší parametrem `ajax_request=1`. Odpověď pro `pwe.js` má typ `text/xml`
a tělo JSON; pořadí klíčů `ID` a `HTML` v položce není stálé, tabulka proto hledá každý zvlášť.

<!-- pwe-web: ukazky.web | overeni -->
| Request | Stav | Odpověď obsahuje | Odpověď neobsahuje |
| --- | --- | --- | --- |
| `page=ajax&func=default` | 200 | `<h1 class="border-bottom pb-2 mb-3">AJAX</h1>` `id="ajax-clock-link" class="btn btn-primary" data-pwe-href="pwe.fcgi?page=ajax&amp;func=clock" data-pwe-ajax="json"` `data-pwe-ajax="html" data-pwe-dst="#ajax-fragment"` `data-pwe-ajaxform data-pwe-confirm="Opravdu smazat? (Ukázka nic nemaže.)"` `data-pwe-autosubmit` `href="pwe.fcgi?page=ajax&amp;func=api&amp;n=7"` `Zatím nic neodesláno.` `dropdown-item active` | `onclick` |
| `page=ajax&func=clock` | 200 | `<div id="ajax-clock"><span class="badge text-bg-primary">` `UTC</span>` `</html>` | |
| `page=ajax&func=clock&ajax_request=1` | 200 | `Content-Type: text/xml` `{"REPLACE":[{` `"ID":"ajax-clock"` `<span class=\"badge text-bg-primary\">` | `<html` |
| `page=ajax&func=fragment` | 200 | `Content-Type: text/html` `<span class="badge text-bg-primary">` `UTC</span>` | `<html` `REPLACE` |
| `POST page=ajax&func=echo&text=Ahoj&ajax_request=1` | 200 | `"ID":"ajax-echo"` `Server přijal: <strong>Ahoj</strong> (<span>4</span> bajtů)` `"ID":"messenger"` `Formulář byl zpracován.` | `<html` |
| `POST page=ajax&func=echo&text=Ahoj` | 200 | `<div id="ajax-echo"><p class="mb-0">Server přijal: <strong>Ahoj</strong>` `alert alert-success` `</html>` | |
| `POST page=ajax&func=echo&text=%3Cscript%3Ealert(1)%3C%2Fscript%3E&ajax_request=1` | 200 | `<strong>&lt;script&gt;alert(1)&lt;` | `<script>alert(1)` |
| `POST page=ajax&func=echo&text=&ajax_request=1` | 400 | `alert alert-danger` `Vyplň text.` | `"REPLACE"` |
| `POST page=ajax&func=echo&text=Ahoj` bez tokenu | 403 | | `Server přijal:` |
| `POST page=ajax&func=echo&text=Ahoj&csrf_token=spatny` bez tokenu | 403 | | `Server přijal:` |
| `page=ajax&func=echo&text=Ahoj` | 405 | `Allow: POST` | `Server přijal:` |
| `POST page=ajax&func=remove&ajax_request=1` | 200 | `{"REPLACE":[{` `"ID":"messenger"` `alert alert-success` `Smazáno (ukázka nic nesmazala).` | `<html` |
| `POST page=ajax&func=remove` | 200 | `alert alert-success` `Smazáno (ukázka nic nesmazala).` `</html>` | |
| `POST page=ajax&func=remove&ajax_request=1&confirm=%3Cscript%3Ealert(1)%3C%2Fscript%3E` | 200 | `"ID":"messenger"` | `<script>alert(1)` |
| `POST page=ajax&func=remove` bez tokenu | 403 | | `Smazáno` |
| `page=ajax&func=remove` | 405 | `Allow: POST` | `Smazáno` |
| `page=ajax&func=zone&shift=2` | 200 | `<option value="2" selected>UTC+2</option>` `</html>` | |
| `page=ajax&func=zone&shift=9&ajax_request=1` | 200 | `"ID":"ajax-zone"` `<form id=\"ajax-zone-form\"` `<option value=\"9\" selected>UTC+9</option>` | `<html` |
| `page=ajax&func=zone&shift=5` | 200 | `alert alert-danger` `Neznámé časové pásmo.` `<option value="0" selected>UTC+0</option>` | |
| `page=ajax&func=zone&shift=5&ajax_request=1` | 400 | `Neznámé časové pásmo.` | `ajax-zone-form` |
| `page=ajax&func=zone&shift=%3Cscript%3Ealert(1)%3C%2Fscript%3E` | 200 | `Neznámé časové pásmo.` | `<script>alert(1)` |
| `page=ajax&func=api&n=7` | 200 | `Content-Type: application/json` `"n":7` `"square":49` `"even":false` `UTC"` | `<html` |
| `page=ajax&func=api` | 200 | `"n":0` `"square":0` `"even":true` | |
| `page=ajax&func=api&n=abc` | 400 | `Content-Type: application/json` `"fields":{"n":["error_n"]}` `"reason":"validation"` `"status":400` | `<html` |
| `page=ajax&func=api&n=%3Cscript%3Ealert(1)%3C%2Fscript%3E` | 400 | `"reason":"validation"` | `<script>alert(1)` |
| `page=ajax&func=clock&ajax_request=%3Cscript%3Ealert(1)%3C%2Fscript%3E` | 200 | `"ID":"ajax-clock"` | `<script>alert(1)` |
| `page=default&func=setlanguage&lang=EN` | 200 | `<html lang="en"` | |
| `page=ajax&func=default` | 200 | `Get the server time` `data-pwe-confirm="Really delete? (The example deletes nothing.)"` `Nothing sent yet.` | `Zjistit čas serveru` |
| `page=ajax&func=clock&ajax_request=1` | 200 | `answered by engine process number` | `odpověděl proces` |
| `POST page=ajax&func=echo&text=Hello&ajax_request=1` | 200 | `The server received: <strong>Hello</strong> (<span>5</span> bytes)` `The form was processed.` | |
| `page=ajax&func=zone&shift=5` | 200 | `Unknown time zone.` | `Neznámé časové pásmo.` |

---

Další: [07 — Zprávy uživateli](07-zpravy-uzivateli.md)
