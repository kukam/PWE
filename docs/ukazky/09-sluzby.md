# Ukázky 09 — Služby

[← 08 — Vzhled](08-vzhled.md) · [Rozcestník](README.md) · další: [10 — Hesla a limit pokusů](10-hesla-a-limit-pokusu.md)

Služba je modul v `Services/<Název>/` s logikou, kterou sdílí víc stránek: práce s daty, e-maily, účet
uživatele. Engine vytvoří jednu instanci na proces a předá ji stránkám, které si o ni řeknou. Referenční
popis: [08 — Služby](../08-sluzby.md).

## Kostra služby a stránky

<!-- pwe-web: ukazky.web | prikaz -->
```bash
make module TYPE=service WEB=ukazky.web NAME=Ukazky
make module TYPE=page WEB=ukazky.web NAME=sluzby ARGS='--site Default --services Ukazky'
```

První příkaz založí službu: modul `Services/Ukazky/Ukazky.pm` s konstruktorem a soubory textů `rb.tmpl`
a `rb_EN.tmpl`. Druhý založí stránku `sluzby` (`sluzby.pm`, `main.html`, `msg.html`, `rb.tmpl`,
`rb_EN.tmpl`); volba `--services Ukazky` jí připíše injektor `Service_Ukazky` a proměnnou `$UKAZKY`.
Následující soubory nahrazují modul služby a soubory stránky celé. Texty služby zůstávají, jak je
generátor založil — služba žádné nemá.

## Co stránka předvádí

### Injektor Service_X

Stránka si o službu řekne metodou `Service_<Název>`; engine ji zavolá při startu a stránka si službu
uloží do proměnné. Závislosti se nenačítají přes `use`. Služba musí být dostupná – vlastní modul webu,
nebo název v `pwe.core_services` (služby enginu jako `Session`, `DBTable`, `Email`) – jinak engine
stránku odregistruje. Stránce s injektorem se navíc načtou texty služby (`Services/<Název>/rb.tmpl`).
Služba je objekt s metodami a stránka je jen volá: první rámeček vypisuje, co vrátila metoda `getStats`.

### Vlastní služba: konstruktor, stav a hák newRequest

Služba dostane v konstruktoru stejné objekty jako stránka (bez `$self`). Protože žije po celou dobu běhu
procesu, přežije v ní stav mezi requesty – proto do ní nepatří data jednoho uživatele. Metodu
`newRequest` volá engine na začátku každého requestu, `flush` na konci. Služba `Ukazky` si při startu
zapamatuje čas a v `newRequest` počítá requesty: v režimu FastCGI roste počet s každým načtením stránky,
při spuštění jako jednorázové CGI (`make cgi`, tabulka ověření níže) je vždy 1.

### Validátor služby v pravidlech stránky

Metodu služby lze použít jako validátor v atributu `rules`: pravidlo ji jmenuje s prefixem
(`Services::Ukazky::is_topic`), metoda vrací definovanou hodnotu, když je vstup v pořádku, jinak `undef`.
Kontrola, která potřebuje data (existuje záznam? je jméno volné?), tak zůstane ve službě a stránka ji
jen deklaruje. Akce `topic` se zavolá jen pro název, který služba zná; seznam názvů čte šablona
z metody `getTopics`.

## Soubory služby a stránky

Služba: seznam témat, stav v `$self`, hák `newRequest` a validátor `is_topic`.

<!-- pwe-web: ukazky.web | soubor Services/Ukazky/Ukazky.pm -->
```perl
package Services::Ukazky::Ukazky;

=head1 NAME

Services::Ukazky::Ukazky - ukazka sluzby: seznam temat, pocitadlo requestu a validator

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

# temata ukazek (nazev = nazev stranky)
my @TOPICS = qw(akce validace sablony format formular ajax zpravy vzhled sluzby prihlaseni);

=head2 B<[Public] new($conf,$log,$validate,$dbi,$entities,$user,$web)>

    Konstruktor sluzby (vola ho loader pri startu enginu). Sluzba je jedna instance na proces;
    stranky, vzhledy a jine sluzby ji dostanou metodou Service_Ukazky.

=cut

sub new {
    my ($class, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI      = $dbi;
    $LOG      = $log;
    $WEB      = $web;
    $CONF     = $conf;
    $USER     = $user;
    $VALIDATE = $validate;
    $ENTITIES = $entities;

    # co si sluzba ulozi do $self, prezije mezi requesty (data jednoho uzivatele sem nepatri)
    my $self = {'started' => time(), 'requests' => 0};

    bless $self, $class;
    return $self;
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
    require Libs::Web;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Libs::Web;
}

=head2 B<[Public] newRequest()>

    Hak enginu: vola se na zacatku kazdeho requestu. Pocita requesty obslouzene timto procesem.

=cut

sub newRequest {
    my $self = shift;
    $self->{'requests'}++;
    return;
}

=head2 B<[Public] getStats()>

    Vraci { requests => pocet requestu tohoto procesu, uptime => doba behu procesu v sekundach }.

=cut

sub getStats {
    my $self = shift;
    return {'requests' => $self->{'requests'}, 'uptime' => time() - $self->{'started'}};
}

=head2 B<[Public] getTopics()>

    Vraci odkaz na kopii seznamu temat ukazek (nazvy stranek).

=cut

sub getTopics {
    my $self = shift;
    return [@TOPICS];
}

=head2 B<[Public] is_topic($hodnota)>

    Validator pro pravidla stranek (Services::Ukazky::is_topic): vraci hodnotu, kdyz je to nazev
    tematu, jinak undef.

=cut

sub is_topic {
    my ($self, $value) = @_;

    return undef unless (defined($value) and !ref($value));
    return ((grep { $_ eq $value } @TOPICS) ? $value : undef);
}

1;
```

Stránka s injektorem služby a pravidlem, které volá její validátor:

<!-- pwe-web: ukazky.web | soubor Pages/sluzby/sluzby.pm -->
```perl
package Pages::sluzby::sluzby;

=head1 NAME

Pages::sluzby::sluzby - ukazka: sluzby (injektor Service_X, vlastni sluzba webu, stav mezi requesty, validator sluzby)

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $UKAZKY);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Ukazkova stranka. Registrovane akce (?page=sluzby&func=...):
      default - vykresli stranku
      topic   - overi parametr topic validatorem sluzby (Services::Ukazky::is_topic)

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

    $self->{'func'}->{'topic'}    = [];
    $self->{'error'}->{'topic'}   = "error";
    $self->{'defined'}->{'topic'} = {parameters => ['topic']};

    # validator s prefixem Services:: je metoda sluzby: Services::<Sluzba>::<metoda>
    $self->{'rules'}->{'topic'}->{'topic'} = [['Services::Ukazky::is_topic', 'error_topic', 'parameter']];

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

=head2 B<[Private] Service_Ukazky($service)>

    Injektaz sluzby Ukazky (vola loader pri startu): stranka si sluzbu ulozi do promenne.

=cut

sub Service_Ukazky {
    my ($self, $input) = @_;
    $UKAZKY = $input;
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
    require Services::Ukazky::Ukazky;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Sites::Default::Default;
    $UKAZKY   = new Services::Ukazky::Ukazky;
}

=head2 B<[Public] default()>

    Vykresli stranku ukazky.

=cut

sub default {
    my $self = shift;
    return $self->show();
}

=head2 B<[Private] show(%tmpl)>

    Spolecne vykresleni stranky (layout vzhledu + Pages/sluzby/main.html). Sablone preda
    data ze sluzby Ukazky (stats, topics); %tmpl jsou dalsi promenne sablony.

=cut

sub show {
    my ($self, %tmpl) = @_;

    $WEB->setIDP("sluzby");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(
        html_main => "Pages/sluzby/main.html",
        stats     => $UKAZKY->getStats(),     # sluzba = objekt s metodami, stranka je jen vola
        topics    => $UKAZKY->getTopics(),
        %tmpl,
    );
    return;
}

=head2 B<[Public] topic()>

    Engine akci zavola jen tehdy, kdyz parametr topic prosel validatorem sluzby.

=cut

sub topic {
    my $self = shift;
    return $self->show(topic => $USER->getParam("topic", 0, ''));
}

=head2 B<[Public] error($error)>

    Chyby validace (pole klicu error_*): zobrazi je v messengeru; pri AJAX requestu vrati 400,
    jinak znovu vykresli stranku.

=cut

sub error {
    my ($self, $error) = @_;

    $WEB->setMessenger("Pages/sluzby/msg.html", msg_error => $error);
    return 400 if ($USER->getParam("ajax_request", 0, undef));
    return $self->show();
}

1;
```

Šablona stránky. Název nalezeného tématu je text vzhledu `rb.menu_page.<stránka>` z kapitoly
[00 — Založení webu](00-zalozeni-webu.md):

<!-- pwe-web: ukazky.web | soubor Pages/sluzby/main.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]
<h1 class="border-bottom pb-2 mb-3">[% rb.h1 %]</h1>
<p class="lead">[% rb.intro %]</p>

[% WRAPPER Sites/Default/ukazka.html title=rb.inject_title %]
<dl class="mb-0">
  <dt>[% rb.stats_requests %]</dt><dd>[% stats.requests | html %]</dd>
  <dt>[% rb.stats_uptime %]</dt><dd class="mb-0">[% stats.uptime | html %] s</dd>
</dl>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.service_title %]
<p class="mb-0">[% rb.service_result %]</p>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.validator_title %]
<form action="[% script_name | html %]" method="GET" class="row g-2 mb-3">
  <input type="hidden" name="page" value="sluzby" />
  <input type="hidden" name="func" value="topic" />
  <div class="col"><input type="text" class="form-control" name="topic" maxlength="40" value="[% parameters.topic || 'akce' | html %]" aria-label="[% rb.topic_label %]" /></div>
  <div class="col-auto"><button type="submit" class="btn btn-primary">[% rb.topic_submit %]</button></div>
</form>
[% IF topic %]
<p class="mb-0">[% rb.topic_found %] <a href="[% pwe.url(page=topic) | html %]">[% rb.menu_page.$topic %]</a></p>
[% ELSE %]
<p class="mb-0 text-body-secondary">[% rb.topic_hint %]&nbsp;[% FOREACH t IN topics %]<code>[% t | html %]</code>[% ', ' UNLESS loop.last %][% END %]</p>
[% END %]
[% END %]
```

Šablona zprávy pro messenger (chyby validace):

<!-- pwe-web: ukazky.web | soubor Pages/sluzby/msg.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]

[% INCLUDE templates/messenger.html %]
```

Texty stránky; `rb.msg.error_topic` je text chyby validátoru služby:

<!-- pwe-web: ukazky.web | soubor Pages/sluzby/rb.tmpl -->
```text
[% # RESOURCE BUNDLE (CZE) - ukazka: sluzby %]

[% SET rb.h1 = "Služby" %]
[% SET rb.intro = "Služba je modul v <code>Services/&lt;Název&gt;/</code> s logikou, kterou sdílí víc stránek: práce s daty, e-maily, účet uživatele. Engine vytvoří jednu instanci na proces a předá ji stránkám, které si o ni řeknou." %]

[% SET rb.inject_title = "Injektor Service_X" %]
[% SET rb.stats_requests = "Requestů obsloužených tímto procesem enginu" %]
[% SET rb.stats_uptime = "Proces běží" %]

[% SET rb.service_title = "Vlastní služba: konstruktor, stav a hák newRequest" %]
[% SET rb.service_result = "Čísla v prvním rámečku počítá služba <code>Services/Ukazky</code>. V režimu FastCGI roste počet requestů s každým načtením stránky; při spuštění jako jednorázové CGI je vždy 1." %]

[% SET rb.validator_title = "Validátor služby v pravidlech stránky" %]
[% SET rb.topic_label = "Název tématu" %]
[% SET rb.topic_submit = "Ověřit" %]
[% SET rb.topic_found = "Téma existuje:" %]
[% SET rb.topic_hint = "Neznámý název validátor odmítne. Témata, která služba zná:" %]

[% SET rb.msg.error_exist__topic = "Vyplň název tématu." %]
[% SET rb.msg.error_topic = "Taková ukázka neexistuje." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

<!-- pwe-web: ukazky.web | soubor Pages/sluzby/rb_EN.tmpl -->
```text
[% # RESOURCE BUNDLE (EN) - example: services %]

[% SET rb.h1 = "Services" %]
[% SET rb.intro = "A service is a module in <code>Services/&lt;Name&gt;/</code> holding logic shared by several pages: data handling, e-mails, the user account. The engine creates one instance per process and passes it to the pages that ask for it." %]

[% SET rb.inject_title = "The Service_X injector" %]
[% SET rb.stats_requests = "Requests served by this engine process" %]
[% SET rb.stats_uptime = "The process has been running for" %]

[% SET rb.service_title = "Your own service: constructor, state and the newRequest hook" %]
[% SET rb.service_result = "The numbers in the first box are counted by the <code>Services/Ukazky</code> service. In FastCGI mode the number of requests grows with every page load; when run as one-off CGI it is always 1." %]

[% SET rb.validator_title = "A service validator in page rules" %]
[% SET rb.topic_label = "Topic name" %]
[% SET rb.topic_submit = "Verify" %]
[% SET rb.topic_found = "The topic exists:" %]
[% SET rb.topic_hint = "The validator rejects an unknown name. Topics the service knows:" %]

[% SET rb.msg.error_exist__topic = "Fill in the topic name." %]
[% SET rb.msg.error_topic = "There is no such example." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

## Ověření

Ověření spouští engine jako jednorázové CGI, počet requestů procesu je proto vždy 1. Validátor musí
přijmout každý název ze seznamu služby a ke každému musí existovat text položky menu.

<!-- pwe-web: ukazky.web | overeni -->
| Request | Stav | Odpověď obsahuje | Odpověď neobsahuje |
| --- | --- | --- | --- |
| `page=sluzby&func=default` | 200 | `<h1 class="border-bottom pb-2 mb-3">Služby</h1>` `<dt>Requestů obsloužených tímto procesem enginu</dt><dd>1</dd>` `<dt>Proces běží</dt>` `name="topic" maxlength="40" value="akce"` `<code>akce</code>, <code>validace</code>` `<code>prihlaseni</code></p>` `dropdown-item active` | `Téma existuje:` |
| `page=sluzby&func=topic&topic=akce` | 200 | `Téma existuje: <a href="pwe.fcgi?page=akce">Stránka a akce</a>` `value="akce"` | `alert alert-danger` |
| `page=sluzby&func=topic&topic=validace` | 200 | `Téma existuje: <a href="pwe.fcgi?page=validace">Validace vstupu</a>` | `alert alert-danger` |
| `page=sluzby&func=topic&topic=sablony` | 200 | `Téma existuje: <a href="pwe.fcgi?page=sablony">Šablony a texty</a>` | `alert alert-danger` |
| `page=sluzby&func=topic&topic=format` | 200 | `Téma existuje: <a href="pwe.fcgi?page=format">Formátování a stránkování</a>` | `alert alert-danger` |
| `page=sluzby&func=topic&topic=formular` | 200 | `Téma existuje: <a href="pwe.fcgi?page=formular">Formuláře</a>` | `alert alert-danger` |
| `page=sluzby&func=topic&topic=ajax` | 200 | `Téma existuje: <a href="pwe.fcgi?page=ajax">AJAX</a>` | `alert alert-danger` |
| `page=sluzby&func=topic&topic=zpravy` | 200 | `Téma existuje: <a href="pwe.fcgi?page=zpravy">Zprávy uživateli</a>` | `alert alert-danger` |
| `page=sluzby&func=topic&topic=vzhled` | 200 | `Téma existuje: <a href="pwe.fcgi?page=vzhled">Vzhled</a>` | `alert alert-danger` |
| `page=sluzby&func=topic&topic=sluzby` | 200 | `Téma existuje: <a href="pwe.fcgi?page=sluzby">Služby</a>` | `alert alert-danger` |
| `page=sluzby&func=topic&topic=prihlaseni` | 200 | `Téma existuje: <a href="pwe.fcgi?page=prihlaseni">Hesla a limit pokusů</a>` | `alert alert-danger` |
| `page=sluzby&func=topic&topic=nenitu` | 200 | `alert alert-danger` `Taková ukázka neexistuje.` `value="nenitu"` | `Téma existuje:` |
| `page=sluzby&func=topic&topic=Ajax` | 200 | `Taková ukázka neexistuje.` | `Téma existuje:` |
| `page=sluzby&func=topic` | 200 | `alert alert-danger` `Vyplň název tématu.` | `Téma existuje:` |
| `page=sluzby&func=topic&topic=nenitu&ajax_request=1` | 400 | `Taková ukázka neexistuje.` | `name="topic"` |
| `page=sluzby&func=topic&topic=%3Cscript%3Ealert(1)%3C%2Fscript%3E` | 200 | `Taková ukázka neexistuje.` `value="&lt;script&gt;alert(1)&lt;/script&gt;"` | `<script>alert(1)` |
| `page=default&func=setlanguage&lang=EN` | 200 | `<html lang="en"` | |
| `page=sluzby&func=topic&topic=zpravy` | 200 | `Services</h1>` `<dt>Requests served by this engine process</dt><dd>1</dd>` `The topic exists: <a href="pwe.fcgi?page=zpravy">Messages</a>` | `Téma existuje:` |
| `page=sluzby&func=topic&topic=nenitu` | 200 | `There is no such example.` | `The topic exists:` |

---

Další: [10 — Hesla a limit pokusů](10-hesla-a-limit-pokusu.md)
