# 07 — Vzhled (Sites)

Vzhled (Site) je modul `Sites/<X>/<X>.pm`, který se do stránek injektuje metodou `Site_<X>`
a stránka přes něj renderuje (`$WEB->printHtmlHeader`, `printHtmlLayout`, …). Je to fasáda
nad render vrstvou enginu `Libs::Web`: drží cesty k layoutům, doplňuje výchozí proměnné
do každé šablony a rozhoduje, kam se ukládá messenger. **Každý web má vlastní `Sites/Default`**
— engine má v `PWE/Sites/Default` jen průchozí fasádu bez layoutů.

Úpravu vzhledu, metadata dokumentu a jiný layout pro jednu akci na úplné stránce ukazuje
[Ukázky 08 — Vzhled](ukazky/08-vzhled.md), menu webu [Ukázky 00 — Založení webu](ukazky/00-zalozeni-webu.md).

## Soubory vzhledu

```text
Sites/Default/
├── Default.pm            modul (kontrakt níže)
├── layout_header.html    <!DOCTYPE html><html><head>: meta, title, CSS, JS
├── layout_body.html      <body>: navigace, messenger, [% INCLUDE $html_main %], patička
├── layout_footer.html    patička (+ DataDump modal ve vývoji); includuje ho layout_body
├── rb.tmpl  rb_EN.tmpl   texty menu a titulky messengeru
```

Vlastní CSS a obrázky webu jsou ve `static/` (`static/css/site.css`, `static/images/`).

## Modul vzhledu

Konstruktor vzhledu má signaturu `($class, $conf, $log, $validate, $dbi, $entities, $user, $web)`
— na rozdíl od stránky **nedostává** předpřipravený `$self` a `$web` je `Libs::Web`.

**Vzhled musí umět celé API `Libs::Web`.** Stránky (i stránky enginu `errorPage`, `systemPage`
a ukázky) na něm volají `setIDP`, `printHttpHeader`, `printHtmlHeader`, `printHtmlLayout`,
`printAjaxLayout`, `setMessenger`, `existMessenger`, `genTmpl`, `getScriptName`, `redirect`, `url`,
`absUrl`, `setMeta` a další. Vzhled proto
to, co sám nemění, **deleguje** — vyjmenovanými metodami a zbytek metodou `AUTOLOAD`. Vzhled bez
`AUTOLOAD` spadne na první metodě, kterou zapomněl vyjmenovat.

### Minimální kostra (fasáda nad `Libs::Web`)

Nejmenší vzhled, který se zkompiluje a funguje: nic nemění, vše deleguje na `Libs::Web` (ten renderuje
layouty enginu `templates/LayoutHeader.html` a `LayoutBody.html`). Vytvoří ho
`make module TYPE=site WEB=<web> NAME=Tisk` (šablona `PWE/tools/templates/site.tmpl`); stránka si ho
vybere injektorem `sub Site_Tisk { my ($self, $input) = @_; $WEB = $input; }`.

<!-- kostra: plain site Tisk -->
```perl
package Sites::Tisk::Tisk;

=head1 NAME

Sites::Tisk::Tisk - vzhled Tisk (fasada nad Libs::Web)

=cut

use strict;

our ($AUTOLOAD);

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

=head2 B<[Public] new($conf,$log,$validate,$dbi,$entities,$user,$web)>

    Konstruktor vzhledu (vola ho loader pri startu enginu). Stranky dostanou vzhled metodou
    Site_Tisk jako $WEB. Metody, ktere vzhled nemeni, deleguje na Libs::Web
    (vyjmenovane metody nize, zbytek pres AUTOLOAD).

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

    my $self = {};

    bless $self, $class;
    return $self;
}

# Delegovane metody: prepis tu, kterou ma vzhled zmenit (vlastni layout, vychozi promenne sablon).
# ... dalsi delegovane metody (generator je vypise vsechny; co tu chybi, obslouzi AUTOLOAD)
sub existMessenger { my $self = shift; return $WEB->existMessenger(@_); }
# ... dalsi delegovane metody (generator je vypise vsechny; co tu chybi, obslouzi AUTOLOAD)
sub genTmpl { my $self = shift; return $WEB->genTmpl(@_); }
# ... dalsi delegovane metody (generator je vypise vsechny; co tu chybi, obslouzi AUTOLOAD)
sub getScriptName { my $self = shift; return $WEB->getScriptName(@_); }
# ... dalsi delegovane metody (generator je vypise vsechny; co tu chybi, obslouzi AUTOLOAD)
sub printAjaxLayout { my $self = shift; return $WEB->printAjaxLayout(@_); }
sub printHtmlHeader { my $self = shift; return $WEB->printHtmlHeader(@_); }
sub printHtmlLayout { my $self = shift; return $WEB->printHtmlLayout(@_); }
sub printHttpHeader { my $self = shift; return $WEB->printHttpHeader(@_); }
# ... dalsi delegovane metody (generator je vypise vsechny; co tu chybi, obslouzi AUTOLOAD)
sub setIDP { my $self = shift; return $WEB->setIDP(@_); }
sub setMessenger { my $self = shift; return $WEB->setMessenger(@_); }

=head2 B<[Private] AUTOLOAD(...)>

    Nezname metody deleguje na Libs::Web.

=cut

sub AUTOLOAD {
    my $self = shift;
    my $name = $AUTOLOAD;
    $name =~ s/.*://;
    return if ($name =~ /^DESTROY$/);
    return $WEB->$name(@_);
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

1;
```

Vlastní vzhled z kostry vznikne přepsáním delegovaných metod: `new` dostane cesty k layoutům,
`printHtmlHeader`/`printHtmlLayout`/`printAjaxLayout` je a výchozí proměnné doplní do `%tmpl`
a zavolají `$WEB->…` — přesně to dělá vzhled webu níže.

### Vzhled webu `Sites/Default` — web bez databáze

Každý web má vlastní `Sites/Default`. Tohle je úplný modul, jak ho vytvoří `make new WEB=<web>`
(web bez databáze): vlastní layouty, výchozí proměnné šablon a messenger v souborech uživatele (opts).
Pro ruční založení ho zkopíruj celý a k němu `layout_header.html`, `layout_body.html`,
`layout_footer.html` a `rb*.tmpl` z oddílu [Layouty](#layouty).

<!-- kostra-web: plain Sites/Default/Default.pm -->
```perl
package Sites::Default::Default;

=head1 NAME

Sites::Default::Default - vzhled webu mujweb.web (layout, menu, messenger), fasada nad Libs::Web

=cut

use strict;

our ($AUTOLOAD);

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

=head2 B<[Public] new($conf,$log,$validate,$dbi,$entities,$user,$web)>

    Vzhled webu: drzi cesty k layoutum (Sites/Default/layout_*.html) a doplnuje vychozi
    hodnoty do kazde sablony. Stranky ho dostavaji metodou Site_Default jako $WEB a volaji
    printHttpHeader / printHtmlHeader / printHtmlLayout / printAjaxLayout / setMessenger.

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

    my $self = {
        'web_site'      => "default",
        'web_index'     => "/default",
        'layout_header' => "Sites/Default/layout_header.html",
        'layout_body'   => "Sites/Default/layout_body.html",
    };

    bless $self, $class;
    return $self;
}

=head2 B<[Public] getDefaultTemplateValues()>

    Vychozi promenne pro kazdou sablonu (web_site, web_index, layout_body). Sem patri data,
    ktera potrebuje layout na kazde strance (polozky menu, prihlaseny uzivatel, ...).

=cut

sub getDefaultTemplateValues {
    my $self = shift;

    return (
        'web_site'    => $self->{'web_site'},
        'web_index'   => $self->{'web_index'},
        'layout_body' => $self->{'layout_body'},
    );
}

=head2 B<[Public] printHtmlHeader(%tmpl)>

    Vytiskne <html><head> z layout_header.html (css = conf css.src_css).

=cut

sub printHtmlHeader {
    my ($self, %tmpl) = @_;

    $tmpl{'layout_header'} = $self->{'layout_header'} unless (exists($tmpl{'layout_header'}));
    $tmpl{'css'} = $CONF->getValue("css", "src_css", "static");

    $WEB->printHtmlHeader(%tmpl);
}

=head2 B<[Public] printHtmlLayout(%tmpl)>

    Vytiskne telo stranky: layout_body.html, ktery includuje html_main stranky. Doplni
    vychozi hodnoty (getDefaultTemplateValues) a messenger.

=cut

sub printHtmlLayout {
    my ($self, %tmpl) = @_;

    my %def = $self->getDefaultTemplateValues();
    foreach my $key (keys %def) {
        $tmpl{$key} = $def{$key} unless (exists($tmpl{$key}));
    }

    $WEB->printHtmlLayout(%tmpl);
}

=head2 B<[Public] printAjaxLayout(%tmpl)>

    AJAX odpoved (JSON REPLACE): do kazdeho ajax_data doplni vychozi hodnoty a prida messenger.

=cut

sub printAjaxLayout {
    my ($self, %tmpl) = @_;

    if ((ref($tmpl{'ajax_tmpl'}) eq "ARRAY") and (ref($tmpl{'ajax_id'}) eq "ARRAY")) {

        my %defvalue = $self->getDefaultTemplateValues();

        if (ref($tmpl{'ajax_data'}) ne "ARRAY") {
            if (ref($tmpl{'ajax_data'}) eq "HASH") {
                $tmpl{'ajax_data'} = [$tmpl{'ajax_data'}];
            } else {
                $LOG->error("Invalid set AjaxLayout data !");
                $tmpl{'ajax_data'} = [{}];
            }
        }

        foreach my $hash (@{$tmpl{'ajax_data'}}) {
            foreach my $key (keys %defvalue) {
                $hash->{$key} = $defvalue{$key} unless (exists($hash->{$key}));
            }
        }
    }

    $WEB->printAjaxLayout(%tmpl);
}

=head2 B<[Public] setMessenger($tmpl,%tmpl)>

    Flash zprava - deleguje na Libs::Web (uklada se do opts souboru uzivatele). Do stranky ji
    pri pristim printHtmlLayout/printAjaxLayout doplni Libs::Web sam.

=cut

sub setMessenger { my $self = shift; return $WEB->setMessenger(@_); }

=head2 B<[Public] getMessenger()>

    Vrati flash zpravu uzivatele a smaze ji (Libs::User; Libs::Web tuto metodu nema).

=cut

sub getMessenger { my $self = shift; return $USER->getMessenger(@_); }

=head2 B<[Public] existMessenger()>

    Vraci pravdu, kdyz ma uzivatel ulozenou flash zpravu.

=cut

sub existMessenger { my $self = shift; return $WEB->existMessenger(@_); }

# Ostatni metody deleguje na Libs::Web (explicitne ty nejpouzivanejsi, zbytek pres AUTOLOAD).
sub genTmpl               { my $self = shift; return $WEB->genTmpl(@_); }
sub printHttpHeader       { my $self = shift; return $WEB->printHttpHeader(@_); }
sub setIDP                { my $self = shift; return $WEB->setIDP(@_); }
sub getIDP                { my $self = shift; return $WEB->getIDP(@_); }
sub setAjax               { my $self = shift; return $WEB->setAjax(@_); }
sub renderReplaceJSON     { my $self = shift; return $WEB->renderReplaceJSON(@_); }
sub getScriptName         { my $self = shift; return $WEB->getScriptName(@_); }
sub getValue              { my $self = shift; return $WEB->getValue(@_); }
sub convertToRewrite      { my $self = shift; return $WEB->convertToRewrite(@_); }
sub getResourceBundleList { my $self = shift; return $WEB->getResourceBundleList(@_); }

=head2 B<[Private] AUTOLOAD(...)>

    Nezname metody deleguje na Libs::Web.

=cut

sub AUTOLOAD {
    my $self = shift;
    my $name = $AUTOLOAD;
    $name =~ s/.*://;
    return if ($name =~ /^DESTROY$/);
    return $WEB->$name(@_);
}

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
    require Libs::Config;
    require Libs::Log;
    require Libs::Validate;
    require Libs::MyDBI;
    require Libs::Web;
    require Libs::Entities;
    require Libs::User;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $ENTITIES = new Libs::Entities;
    $DBI      = new Libs::MyDBI;
    $WEB      = new Libs::Web;
    $USER     = new Libs::User;
}

1;
```

Messenger ve webu bez databáze: `setMessenger` a `existMessenger` se delegují na `Libs::Web`,
zprávu do stránky doplní `Libs::Web::printHtmlLayout`/`printAjaxLayout` sám (proto v těchto dvou
metodách vzhledu žádný řádek s messengerem není). Metodu `getMessenger` vzhled čte z `Libs::User`
(`$USER->getMessenger()`), jak je v kostře; od verze 3.0.0 ji má i `Libs::Web` (deleguje tamtéž),
takže vzhled bez vlastní `getMessenger` ji dostane přes `AUTOLOAD` (v enginu 2.x takové volání
končilo chybou „Can't locate object method“).

### Vzhled webu `Sites/Default` — web s databází

Web s databází (`make new … ARGS='--db mariadb'`) ukládá messenger do DB session
(`Services::Session`). Od varianty bez databáze se liší ve čtyřech místech:

1. proměnná `$SESSION` v seznamu `my (…)` a v bloku `KOMODO` (`require Services::Session::Session;`,
   `$SESSION = new Services::Session::Session;`),
2. injektor služby (vzhled smí dostat služby stejně jako stránka):

<!-- vyrez: db Sites/Default/Default.pm -->
```perl
=head2 B<[Private] Service_Session($service)>

    Injektaz sluzby Session (vola loader) - messenger se uklada do DB session, ne do opts souboru.

=cut

sub Service_Session {
    my ($self, $input) = @_;
    $SESSION = $input;
}
```

3. tři metody messengeru místo delegace na `Libs::Web`/`Libs::User`:

<!-- vyrez: db Sites/Default/Default.pm -->
```perl
=head2 B<[Public] setMessenger($tmpl,%tmpl)>

    Ulozi flash zpravu (vyrenderovanou sablonu $tmpl) do DB session (Services::Session),
    zobrazi se pri pristim printHtmlLayout/printAjaxLayout.

=cut

sub setMessenger {
    my ($self, $msg, %tmpl) = @_;
    $SESSION->setValue('messenger', $WEB->genTmpl($msg, %tmpl));
}

=head2 B<[Public] getMessenger()>

    Vrati flash zpravu ze session a smaze ji (zobrazi se jen jednou).

=cut

sub getMessenger {
    my $self = shift;
    my $msg = $SESSION->getValue('messenger');
    $SESSION->setValue('messenger', undef);
    return $msg;
}

=head2 B<[Public] existMessenger()>

    Vraci 1/undef podle toho, zda je v session ulozena flash zprava.

=cut

sub existMessenger {
    my $self = shift;
    return $SESSION->existKeyValue('messenger');
}
```

4. messenger si vzhled do odpovědi doplňuje sám — řádek před `$WEB->printHtmlLayout(%tmpl);`,
   resp. před `$WEB->printAjaxLayout(%tmpl);`:

```perl
    $tmpl{'messenger'} = $self->getMessenger() if ($self->existMessenger());       # printHtmlLayout
    $self->setAjax('messenger', $self->getMessenger()) if ($self->existMessenger());   # printAjaxLayout
```

Bez těchto dvou řádků by zprávu hledal `Libs::Web` v souboru uživatele, kam ji web s databází
neukládá. Naopak web **bez** databáze je mít nesmí, pokud nemá vlastní `getMessenger`.

### Odvozený vzhled (druhý vzhled s rodičem)

Další vzhled webu (administrace, tisk) obvykle mění jen část rodiče. Rodič se injektuje metodou
`Site_<Rodič>` do `$WEB`, takže delegace i `AUTOLOAD` míří na rodičovský vzhled, ne na `Libs::Web`.
Tuto kostru vytvoří `make module TYPE=site WEB=<web> NAME=Admin ARGS='--parent Default'`:

<!-- kostra: plain site Admin --parent Default -->
```perl
package Sites::Admin::Admin;

=head1 NAME

Sites::Admin::Admin - vzhled Admin (odvozeny od vzhledu Default)

=cut

use strict;

our ($AUTOLOAD);

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

=head2 B<[Public] new($conf,$log,$validate,$dbi,$entities,$user,$web)>

    Konstruktor vzhledu (vola ho loader pri startu enginu). Stranky dostanou vzhled metodou
    Site_Admin jako $WEB. Metody, ktere vzhled nemeni, deleguje na rodicovsky vzhled Default
    (vyjmenovane metody nize, zbytek pres AUTOLOAD).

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

    my $self = {};

    bless $self, $class;
    return $self;
}

=head2 B<[Private] Site_Default($site)>

    Injektaz rodicovskeho vzhledu Default (vola loader) - $WEB je od te chvile rodic,
    ne Libs::Web.

=cut

sub Site_Default {
    my ($self, $input) = @_;
    $WEB = $input;
}

# Delegovane metody: prepis tu, kterou ma vzhled zmenit (vlastni layout, vychozi promenne sablon).
# ... dalsi delegovane metody (generator je vypise vsechny; co tu chybi, obslouzi AUTOLOAD)
sub existMessenger { my $self = shift; return $WEB->existMessenger(@_); }
sub genTmpl { my $self = shift; return $WEB->genTmpl(@_); }
sub getDefaultTemplateValues { my $self = shift; return $WEB->getDefaultTemplateValues(@_); }
# ... dalsi delegovane metody (generator je vypise vsechny; co tu chybi, obslouzi AUTOLOAD)
sub getScriptName { my $self = shift; return $WEB->getScriptName(@_); }
# ... dalsi delegovane metody (generator je vypise vsechny; co tu chybi, obslouzi AUTOLOAD)
sub printAjaxLayout { my $self = shift; return $WEB->printAjaxLayout(@_); }
sub printHtmlHeader { my $self = shift; return $WEB->printHtmlHeader(@_); }
sub printHtmlLayout { my $self = shift; return $WEB->printHtmlLayout(@_); }
sub printHttpHeader { my $self = shift; return $WEB->printHttpHeader(@_); }
# ... dalsi delegovane metody (generator je vypise vsechny; co tu chybi, obslouzi AUTOLOAD)
sub setIDP { my $self = shift; return $WEB->setIDP(@_); }
sub setMessenger { my $self = shift; return $WEB->setMessenger(@_); }

=head2 B<[Private] AUTOLOAD(...)>

    Nezname metody deleguje na rodicovsky vzhled Default.

=cut

sub AUTOLOAD {
    my $self = shift;
    my $name = $AUTOLOAD;
    $name =~ s/.*://;
    return if ($name =~ /^DESTROY$/);
    return $WEB->$name(@_);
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

1;
```

Typická úprava: v `new` vlastní cesty k layoutům a přepsané `printHtmlHeader`/`printHtmlLayout`,
které je doplní do `%tmpl` (`$tmpl{'layout_body'} = "Sites/Admin/layout_body.html" unless
(exists($tmpl{'layout_body'}));`) a zavolají rodiče. Hooky životního cyklu rodiče (`newRequest`,
`flush`, `autostart`) se nedelegují — engine je volá na každém vzhledu sám.

### Data pro menu a patičku

Výchozí proměnné pro **každou** šablonu (layout i AJAX fragmenty) vrací `getDefaultTemplateValues`.
Tutoriálový web tak do menu dostává přihlášený účet — vzhled si službu účtu nechá injektovat do
vlastní proměnné (`$ACCOUNT` v seznamu `my (…)`):

```perl
sub Service_UserAccount { my ($self, $input) = @_; $ACCOUNT = $input; }   # přihlášený účet pro menu

sub getDefaultTemplateValues {
    my $self = shift;
    return (
        'web_site'    => $self->{'web_site'},
        'web_index'   => $self->{'web_index'},
        'layout_body' => $self->{'layout_body'},
        'account'     => $ACCOUNT->getAccount(),      # { login => 'admin' } nebo {}
    );
}
```

Co z toho plyne:

- **`getDefaultTemplateValues`** je místo pro data, která potřebuje každá stránka (přihlášený
  uživatel, položky menu z DB, počet položek v košíku). Doplňují se do layoutu i do AJAX
  fragmentů, stránka je může přebít vlastním klíčem.
- Vzhled smí mít injektované **služby** (`Service_X`) i jiné **vzhledy** (`Site_X`) a hooky
  `autostart`, `newRequest`, `flush` (volá je `Libs::Sites`).
- **Pořadí na začátku requestu:** `$USER->newRequest` → `newRequest` vzhledů → `newRequest` služeb →
  teprve potom engine zkopíruje parametry requestu do `$USER`. V `newRequest` vzhledu (ani služby)
  proto ještě není `$USER->getParam(…)` a ve vzhledu ani data session a účtu, které načítají služby
  ve svém `newRequest`. Data pro menu čti až při renderu (`getDefaultTemplateValues`), ne v hooku.
- **Po pádu hooku** (`newRequest`, `flush`, `autostart`, injektor) engine chybu zaloguje a pošle
  hlášení, ale vzhled **zůstává zaregistrovaný jako tatáž instance** — stránky a služby, které ho
  dostaly injektáží, tak drží platný objekt (do verze 2.x engine vytvořil novou instanci, o které
  ostatní moduly nevěděly). Stav, který hook nestihl nastavit nebo uklidit, ale v objektu zůstane:
  hooky piš tak, aby nepadaly (chybu zaloguj a pokračuj), a stav requestu nuluj na začátku `newRequest`.
- Messenger: web **s DB** ho ukládá do DB session (vlastní `setMessenger`/`getMessenger`/
  `existMessenger`), web **bez DB** deleguje na `Libs::Web` (opts soubor) a `getMessenger` čte
  z `Libs::User`.
- Proxy metody jsou vypsané explicitně kvůli čitelnosti a IDE; `AUTOLOAD` zajistí, že vzhled má
  celé API `Libs::Web` ([14 — API reference](14-api-reference.md)).
- Vzhled může přijímat **vlastní volby** z `printHtmlLayout(%tmpl)` — jsou to obyčejné proměnné šablony.
  E-shop tak může mít `full_width => 1` (homepage bez `.container`): v `layout_body.html` stačí
  `[% IF full_width %]…[% ELSE %]<div class="container">…[% END %]`.
- `printAjaxLayout` přijme buď `ajax_tmpl`, nebo `ajax_html` (ne obojí); výchozí proměnné vzhledu se do
  fragmentů doplňují jen ve větvi `ajax_tmpl` — pro odznak košíku je proto lepší mini-šablona než `ajax_html`.

## Layouty

`layout_header.html` — CSS a JS se berou z enginu (`assets/…`), vlastní styl ze `static/`. Hodnoty
z konfigurace a titulek se tisknou přes filtr `html`; jazyk dokumentu (`<html lang>`) plní proměnná
enginu `lang_code` (`CZE` → `cs`, `EN` → `en`, …; vlastní převod `http.lang_codes`) a metadata stránky
i značku `csrf-token` pro `pwe.js` vkládá `[% INCLUDE templates/meta.html %]`
([06 — Šablony](06-sablony-a-i18n.md#metadata-stránky-templatesmetahtml)):

<!-- kostra-web: plain Sites/Default/layout_header.html -->
```html
<!DOCTYPE html>
<html lang="[% lang_code | html %]" data-bs-theme="light">
  <head>
    [% PROCESS templates/resource_bundle.tmpl %]
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>[% IF title || meta.title %][% title || meta.title | html %] | [% END %][% conf_title | html %]</title>
    [% # popis, klicova slova, robots a canonical ($WEB->setMeta, jinak conf http.description / http.keywords) a token csrf-token pro pwe.js %]
    [% INCLUDE templates/meta.html %]
    [% # Bootstrap 5.3, Font Awesome 6, jQuery 4 a pwe.js se serviruji z enginu (PWE/assets) %]
    [% # web_root = koren webu ("/"): odkazy na soubory plati i ze stranky s hezkou adresou (/clanek/abc) %]
    <link rel="stylesheet" href="[% web_root | html %]assets/css/bootstrap-5.3.8/bootstrap.min.css" />
    <link rel="stylesheet" href="[% web_root | html %]assets/css/fontawesome-free-6.4.2/all.min.css" />
    [% IF css == "static" %]
    <link rel="stylesheet" href="[% web_root | html %]static/css/site.css?v=[% start_time | uri | html %]" />
    [% ELSE %]
    <link rel="stylesheet" href="[% script_name | html %]?page=css&amp;func=default&amp;random=[% random_number | uri | html %]" />
    [% END %]
    <script src="[% web_root | html %]assets/javascript/jquery-4.0.0/jquery-4.0.0.min.js"></script>
    <script src="[% web_root | html %]assets/javascript/bootstrap-5.3.8/bootstrap.bundle.min.js"></script>
    <script src="[% web_root | html %]assets/javascript/ajaxprogress.js?v=[% start_time | uri | html %]"></script>
    <script src="[% web_root | html %]assets/javascript/pwe.js?v=[% start_time | uri | html %]"></script>
  </head>
```

`layout_body.html` — navigace, messenger, tělo stránky, patička:

```html
<body>
[% PROCESS templates/resource_bundle.tmpl %]
<nav class="navbar navbar-expand-lg bg-body-tertiary border-bottom mb-4">
  <div class="container">
    <a class="navbar-brand" href="[% script_name | html %]">[% rb.site_brand %]</a>
    <button class="navbar-toggler" type="button" data-bs-toggle="collapse" data-bs-target="#pwe-navbar" aria-controls="pwe-navbar" aria-expanded="false" aria-label="Toggle navigation">
      <span class="navbar-toggler-icon"></span>
    </button>
    <div class="collapse navbar-collapse" id="pwe-navbar">
      <ul class="navbar-nav me-auto">
        <li class="nav-item"><a class="nav-link[% IF idp == "default" %] active[% END %]" href="[% script_name | html %]?page=default&amp;func=default">[% rb.menu_home %]</a></li>
        <li class="nav-item"><a class="nav-link[% IF idp == "ukoly" %] active[% END %]" href="[% script_name | html %]?page=ukoly&amp;func=default">[% rb.menu_tasks %]</a></li>
      </ul>
      <ul class="navbar-nav ms-auto">
        [% IF account.login %]
        <li class="nav-item"><span class="nav-link disabled"><i class="fa-solid fa-user"></i> [% account.login | html %]</span></li>
        <li class="nav-item">
          <form method="post" action="[% script_name | html %]" class="d-inline">
            <input type="hidden" name="page" value="prihlaseni">
            <input type="hidden" name="func" value="logout">
            [% INCLUDE templates/csrf.html %]
            <button type="submit" class="nav-link btn btn-link">[% rb.menu_logout %]</button>
          </form>
        </li>
        [% ELSE %]
        <li class="nav-item"><a class="nav-link[% IF idp == "prihlaseni" %] active[% END %]" href="[% script_name | html %]?page=prihlaseni&amp;func=default">[% rb.menu_login %]</a></li>
        [% END %]
        [% IF languages.size > 1 %][% FOREACH l IN languages %]<li class="nav-item"><a class="nav-link[% IF use_language == l %] active fw-bold[% END %]" href="[% script_name | html %]?page=default&amp;func=setlanguage&amp;lang=[% l | uri | html %]">[% l | html %]</a></li>[% END %][% END %]
        [% IF conf_development %]<li class="nav-item"><a class="nav-link" href="#" data-bs-toggle="modal" data-bs-target="#DumpData">DataDump</a></li>[% END %]
      </ul>
    </div>
  </div>
</nav>

<div class="container">
  <div id="messenger">[% messenger %]</div>
  [% IF html_main %][% INCLUDE $html_main %][% ELSIF print_main %][% print_main %][% END %]
</div>

[% INCLUDE Sites/Default/layout_footer.html %]
</body>
</html>
```

Důležité prvky: `<div id="messenger">` (sem patří flash zprávy, i z AJAXu), `[% INCLUDE
$html_main %]` (tělo stránky), odkazy přes `[% script_name | html %]?page=…&amp;func=…` (hodnoty
z requestu a konfigurace vždy přes `| html`, v adrese `| uri | html`), aktivní položka podle
`idp`, podmínky podle `group.admin` / `account.login` / `conf_development`. Odhlášení mění stav, proto
je to formulář odesílaný metodou POST s tokenem (`templates/csrf.html`), ne odkaz — akce `logout` má
`$self->{'method'}->{'logout'} = ['POST']` ([11 — Uživatelé a práva](11-uzivatele-a-prava.md#csrf)).

`layout_footer.html` obsahuje patičku (text z `rb.footer_text`), lištu souhlasu s cookies
(`[% INCLUDE templates/cookie_consent.html %]` a odkaz „Nastavení cookies“ — obojí se vypíše, jen když
sekce `consent` konfigurace vyjmenuje kategorie, [06](06-sablony-a-i18n.md#souhlas-s-cookies-templatescookie_consenthtml))
a ve vývojovém režimu (`pwe.development = 1`, výchozí 0) modal `DumpData`
(`[% INCLUDE templates/DumpData.tmpl %]`), který vypíše všechny proměnné šablony. Jméno serveru
(`hostname`) do patičky veřejného webu nepatří.

Soubory (styly, skripty, obrázky) odkazuje layout od kořene webu přes proměnnou `web_root`
(`href="[% web_root | html %]static/css/site.css"`), aby odkaz platil i ze stránky s
[hezkou adresou](04-stranky.md#hezké-adresy-httproutes). Layout neobsahuje žádný skript ani styl
napsaný přímo v šabloně — politika `http.csp` z generátoru je nedovoluje
([11](11-uzivatele-a-prava.md#content-security-policy-a-hsts)).

## CSS a statika

| Způsob | Nastavení | Kdy |
| --- | --- | --- |
| statický soubor | `css.src_css => "static"`, odkaz `static/css/site.css?v=[% start_time %]` | výchozí; soubor servíruje nginx (compose) nebo engine přes `pwe.assets_dir` |
| SCSS překlad | `css.src_css => "scss"`, `scss_src`, `scss_out`, `scss_bin` | vývoj se SCSS; stránka enginu `?page=css&func=default` ho přeloží při každém requestu a uloží do `scss_out` |

Vše ve `static/` (CSS, obrázky, fonty, skripty webu) se adresuje od kořene webu
(`[% web_root | html %]static/images/logo.png`) — adresa pak platí i ze stránky s hezkou adresou.
Sdílené knihovny jsou v enginu pod `assets/` a web je **nekopíruje** — do `Dockerfile`
ani do gitu webu nepatří. Vlastní favicon dej do kořene webu (`pwe.assets_file`).

Pravidla pro markup: Bootstrap **5.3.8** (`row/col-md-*`, `navbar-expand-lg`, `btn-primary`,
`data-bs-*`, `btn-close`, `form-select`, `text-bg-*` odznaky), ikony Font Awesome 6
(`<i class="fa-solid fa-check"></i>`). Skript ani styl se nepíše přímo do stránky (politika `http.csp`
webu z generátoru je nedovoluje): chování zapínají atributy `data-pwe-*`, vlastní kód je v souboru
`static/js/` a spouští se `$(function(){ … })`
([11](11-uzivatele-a-prava.md#stránka-bez-vloženého-skriptu-a-stylu)).
Knihovny v `PWE/assets` jsou cizí kód — neupravují se.

## Více vzhledů

Web může mít další vzhledy (administrace, tisková verze, jiná sekce webu):

```bash
make module TYPE=site WEB=mujweb.web NAME=Admin ARGS='--parent Default --services Session,UserAccount'
```

Vznikne `Sites/Admin/Admin.pm` s proxy metodami na rodičovský vzhled (`--parent`, jinak na
`Libs::Web`) — kostra je v oddílu [Odvozený vzhled](#odvozený-vzhled-druhý-vzhled-s-rodičem); uprav mu
`layout_*` a `getDefaultTemplateValues`. Stránka si vzhled vybere injektorem
`sub Site_Admin { $WEB = $_[1] }`. Jedna stránka může mít i dva vzhledy (dva injektory do různých
proměnných) a při renderu zvolit.

Engine obsahuje ukázkový druhý vzhled `Sites/Responsive` (vlastní layouty a
`assets/css/responsive.css`) se stránkou `Pages/responsive` — je to ukázka jedné stránky, ne vzor
modulu: nemá `AUTOLOAD` ani blok `KOMODO`, takže umí jen metody, které vyjmenovává. Web si ho zapne přes
`core_sites => ["Responsive"]` a `core_pages => [..., "responsive"]`. Vzhled slouží jako
**náhled webu v rámečcích zařízení** (počítač, tablet 1024 × 768 / 768 × 1024, mobil 375 × 667 –
obrázky `assets/images/*.svg`): stránka načte web do `<iframe>` a přepínač mění jen CSS třídu
`#iframe-container`. Vlastní variantu stránky (výběr nahlížené stránky parametrem, přístup jen
pro správce nebo při `pwe.development`) si web napíše do svého `Pages/responsive/` – stejnojmenný
modul webu enginový přepíše, stačí pak jen `core_sites => ["Responsive"]`; vzor je v e-shopu.

## Chybové stránky

Chybové stavy (400, 401, 403, 404, 405, 429, 500, 503 i jiné kódy `4xx`/`5xx`) renderuje stránka
enginu `errorPage` s layouty z `http.layout_error_header`
a `http.layout_error_body` (výchozí `templates/LayoutErrorHeader.html`/`LayoutErrorBody.html` — holý
dokument s messengerem). Chceš-li chybu v designu webu, nastav v `web.conf`
`layout_error_header => "Sites/Default/layout_header.html"` a `layout_error_body =>
"Sites/Default/layout_body.html"` (layout musí zvládnout chybějící `html_main`), nebo vytvoř
vlastní `Pages/errorPage` ve webu ([13 — Cookbook](13-cookbook.md)).
