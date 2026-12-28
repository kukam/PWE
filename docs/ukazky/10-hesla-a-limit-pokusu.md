# Ukázky 10 — Hesla a limit pokusů

[← 09 — Služby](09-sluzby.md) · [Rozcestník](README.md)

Heslo se ukládá jen jako hash bcrypt (`$USER->hashPassword`) a počet pokusů omezuje služba `Throttle`
z enginu – atributem stránky, nebo voláním z kódu akce. Služba musí být v `pwe.core_services`
(generátor webu ji tam zapisuje). Referenční popis:
[11 — Uživatelé, session a práva, oddíl Hesla](../11-uzivatele-a-prava.md#hesla)
a [08 — Služby, Throttle](../08-sluzby.md#throttle--limit-počtu-pokusů).

Stránka je ukázka stavebních kamenů, nikoho nepřihlašuje. Hotové přihlášení, registraci a obnovu hesla
má engine pro web s databází ve stránce `account` a službě `Accounts`
([11 — Účty](../11-uzivatele-a-prava.md#účty)).

## Kostra stránky

<!-- pwe-web: ukazky.web | prikaz -->
```bash
make module TYPE=page WEB=ukazky.web NAME=prihlaseni ARGS='--site Default --services Throttle'
```

Generátor založí `Pages/prihlaseni/prihlaseni.pm` s akcí `default`, injektorem `Service_Throttle`
a proměnnou `$THROTTLE`, šablony `main.html` a `msg.html` a texty `rb.tmpl` a `rb_EN.tmpl`. Následující
soubory je nahrazují celé; šablony `result.html` a `state.html` jsou nové.

## Co stránka předvádí

Všechny tři akce mění stav (počítadlo pokusů, zprávu v session), přijímají proto jen POST a po
zpracování přesměrují zpět na stránku.

### Atribut throttle

Atribut `throttle` omezí počet volání akce z jedné IP adresy za dané okno. Engine ho vyhodnotí po
kontrole metody, práv a tokenu a před validací; volání nad limit skončí chybovou stránkou **429**
s hlavičkou `Retry-After` a akce se nezavolá — její kód o limitu neví. Klíč `by` počítá podle něčeho
jiného (`sid`, `uid`, `param:jmeno`). Tlačítko projde třikrát za 30 sekund.

### Hash hesla

`hashPassword` vrací hash s náhodnou solí (stejné heslo dá pokaždé jiný hash, 60 znaků, začíná `$2b$`),
`verifyPassword` ho porovná s heslem v konstantním čase. Pravidlo `is_password` chce nejméně 10 znaků
(`pwe.password_min`) a nejvýš 72 bajtů. Hash pro konfiguraci vytvoří `make passwd`. Akce má limit
5 volání za minutu, protože výpočet je záměrně drahý. `passwordNeedsRehash` říká, jestli je hash slabší
než dnešní nastavení `pwe.password_cost` — u čerstvě spočítaného není.

### Přihlášení s počítáním neúspěšných pokusů

Přihlášení má počítat jen špatná hesla, proto službu volá kód akce: `peek` zjistí stav, `hit` započítá
neúspěch a `reset` po úspěchu počítadlo smaže. Klíč počítadla je dvojice adresa + jméno
(`$THROTTLE->key('ip', 'param:login')`), takže špatná hesla z jedné adresy nezamknou účet ostatním.
Účet ukázky je `demo` s heslem `horolezec-2026`; po třech špatných heslech je dvojice adresa + jméno na
minutu zamčená a akce heslo vůbec neověřuje. Ukázka nikoho nepřihlašuje.

Pro neznámé jméno volá akce `verifyPassword` s hashem `undef`: výpočet trvá stejně dlouho a vrátí 0,
takže doba odpovědi neprozradí, jestli účet existuje. Odpověď je pro neznámý účet i pro špatné heslo
stejná. Hash účtu `demo` vznikl s cenou 10 (`make passwd ARGS='--cost 10'`), web má `pwe.password_cost`
12 — po úspěšném ověření proto zpráva připomíná, že by aplikace teď uložila nový hash.

## Soubory stránky

<!-- pwe-web: ukazky.web | soubor Pages/prihlaseni/prihlaseni.pm -->
```perl
package Pages::prihlaseni::prihlaseni;

=head1 NAME

Pages::prihlaseni::prihlaseni - ukazka: hesla a limit pokusu (hashPassword, verifyPassword, atribut throttle, sluzba Throttle)

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $THROTTLE);

# ucet ukazky: jmeno => hash hesla (heslo horolezec-2026, cena 10: make passwd ARGS='--cost 10')
my %ACCOUNT = (demo => '$2b$10$hbFM1/szV6ag/ZMocxK3lu9uqtnd9PBAcWkzSQtONrAzf8kGtYyVO');

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Ukazkova stranka. Registrovane akce (?page=prihlaseni&func=...), krome default
    vsechny jen POST:
      default - vykresli stranku
      ping    - akce s atributem throttle (nejvys 3 volani za 30 sekund z jedne adresy)
      hash    - spocita hash zadaneho hesla a overi ho (parametr password, pravidlo is_password)
      login   - overi jmeno a heslo ukazkoveho uctu; neuspesne pokusy pocita sluzba Throttle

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

    foreach my $func (qw(ping hash login)) {
        $self->{'func'}->{$func}   = [];
        $self->{'method'}->{$func} = ['POST'];
    }

    # volani nad limit skonci kodem 429 s hlavickou Retry-After a akce se nezavola
    $self->{'throttle'}->{'ping'} = {limit => 3, window => 30};

    # vypocet hashe stoji desetiny sekundy procesoru - limit brani zahlceni webu
    $self->{'throttle'}->{'hash'} = {limit => 5, window => 60};
    $self->{'defined'}->{'hash'}  = {parameters => ['password']};
    $self->{'rules'}->{'hash'}->{'password'} = [['is_password', 'error_password', 'parameter']];
    $self->{'error'}->{'hash'} = "error";

    $self->{'defined'}->{'login'} = {parameters => ['login', 'password']};
    $self->{'rules'}->{'login'}->{'login'}    = [['is_regx', 'error_login', 'parameter', qr/\A[a-z0-9]{1,32}\z/]];
    $self->{'rules'}->{'login'}->{'password'} = [['is_regx', 'error_login', 'parameter', qr/\A[^\x00-\x1f\x7f]{1,72}\z/]];
    $self->{'error'}->{'login'} = "error";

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

=head2 B<[Private] Service_Throttle($service)>

    Injektaz sluzby Throttle z enginu (vola loader): pocitadlo pokusu.

=cut

sub Service_Throttle {
    my ($self, $input) = @_;
    $THROTTLE = $input;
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
    require Services::Throttle::Throttle;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Sites::Default::Default;
    $THROTTLE = new Services::Throttle::Throttle;
}

=head2 B<[Public] default()>

    Vykresli stranku ukazky.

=cut

sub default {
    my $self = shift;

    $WEB->setIDP("prihlaseni");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(html_main => "Pages/prihlaseni/main.html");
    return;
}

=head2 B<[Private] back()>

    Presmeruje na stranku ukazky (Post/Redirect/Get).

=cut

sub back {
    my $self = shift;

    $WEB->redirect($WEB->url(page => 'prihlaseni', func => 'default'));
    return;
}

=head2 B<[Public] ping()>

    Akce s atributem throttle: ulozi zpravu a presmeruje. Volani nad limit sem nedojde.

=cut

sub ping {
    my $self = shift;

    # pokusy pocita engine podle atributu throttle - kod akce o limitu nevi
    $WEB->setMessenger("Pages/prihlaseni/msg.html", msg_allright => ['ok_ping']);
    return $self->back();
}

=head2 B<[Public] hash()>

    Spocita hash hesla z parametru password, overi ho a vysledek ulozi do zpravy.

=cut

sub hash {
    my $self = shift;

    my $password = $USER->getParam("password", 0, '');

    # bcrypt s nahodnou soli: stejne heslo da pokazde jiny hash (60 znaku, zacina $2b$)
    my $hash = $USER->hashPassword($password);
    return 500 unless (defined($hash));

    $WEB->setMessenger(
        "Pages/prihlaseni/result.html",
        hash   => $hash,
        match  => $USER->verifyPassword($password, $hash),
        rehash => $USER->passwordNeedsRehash($hash),    # 1 = hash je slabsi nez pwe.password_cost
    );
    return $self->back();
}

=head2 B<[Public] login()>

    Overi jmeno a heslo ukazkoveho uctu. Neuspesne pokusy pocita sluzba Throttle pro dvojici
    adresa + jmeno; zamcena dvojice heslo neoveruje. Nikoho neprihlasuje - vysledek jen ohlasi.

=cut

sub login {
    my $self = shift;

    my $login    = $USER->getParam("login",    0, '');
    my $password = $USER->getParam("password", 0, '');
    my %limit    = (limit => 3, window => 60);

    # Klic = adresa + jmeno: spatna hesla z jedne adresy nezamknou ucet vsem ostatnim.
    # Prvni argument peek, hit a reset je nazev pocitadla (prihradka).
    my $key   = $THROTTLE->key('ip', 'param:login');
    my $state = $THROTTLE->peek('login', $key, %limit);
    unless ($state->{'allowed'}) {
        $WEB->setMessenger("Pages/prihlaseni/state.html", locked => 1, seconds => $state->{'retry_after'});
        return $self->back();
    }

    # neznamy ucet (hash undef) pocita stejne dlouho a vraci 0 - doba odpovedi ucet neprozradi
    if ($USER->verifyPassword($password, $ACCOUNT{$login})) {
        $THROTTLE->reset('login', $key);

        # aplikace by tady zavolala $USER->regenerateSid() a ulozila prihlaseni
        my $old = $USER->passwordNeedsRehash($ACCOUNT{$login});
        $WEB->setMessenger("Pages/prihlaseni/msg.html", msg_allright => [$old ? 'ok_login_rehash' : 'ok_login']);
        return $self->back();
    }

    $state = $THROTTLE->hit('login', $key, %limit);
    $WEB->setMessenger("Pages/prihlaseni/state.html", locked => 0, remaining => $state->{'remaining'});
    return $self->back();
}

=head2 B<[Public] error($error)>

    Chyby validace (pole klicu error_*): ulozi je do messengeru a presmeruje na stranku.

=cut

sub error {
    my ($self, $error) = @_;

    $WEB->setMessenger("Pages/prihlaseni/msg.html", msg_error => $error);
    return $self->back();
}

1;
```

Šablona stránky se třemi formuláři. Pole hesla se jmenují `password` — hodnoty parametrů s tímto názvem
log maskuje:

<!-- pwe-web: ukazky.web | soubor Pages/prihlaseni/main.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]
<h1 class="border-bottom pb-2 mb-3">[% rb.h1 %]</h1>
<p class="lead">[% rb.intro %]</p>

[% WRAPPER Sites/Default/ukazka.html title=rb.throttle_title %]
<form action="[% script_name | html %]" method="POST" class="mb-0">
  [% INCLUDE templates/csrf.html %]
  <input type="hidden" name="page" value="prihlaseni" />
  <input type="hidden" name="func" value="ping" />
  <button type="submit" class="btn btn-primary">[% rb.throttle_submit %]</button>
  <span class="form-text ms-2">[% rb.throttle_hint %]</span>
</form>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.hash_title %]
<form action="[% script_name | html %]" method="POST" class="row g-2 mb-0">
  [% INCLUDE templates/csrf.html %]
  <input type="hidden" name="page" value="prihlaseni" />
  <input type="hidden" name="func" value="hash" />
  <div class="col"><input type="password" class="form-control" name="password" maxlength="72" autocomplete="new-password" aria-label="[% rb.hash_label %]" /></div>
  <div class="col-auto"><button type="submit" class="btn btn-primary">[% rb.hash_submit %]</button></div>
</form>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.login_title %]
<form action="[% script_name | html %]" method="POST" class="mb-0">
  [% INCLUDE templates/csrf.html %]
  <input type="hidden" name="page" value="prihlaseni" />
  <input type="hidden" name="func" value="login" />
  <div class="mb-2"><input type="text" class="form-control" name="login" value="demo" maxlength="32" autocomplete="username" aria-label="[% rb.login_name %]" /></div>
  <div class="mb-2"><input type="password" class="form-control" name="password" maxlength="72" autocomplete="current-password" aria-label="[% rb.login_password %]" /></div>
  <button type="submit" class="btn btn-primary">[% rb.login_submit %]</button>
  <span class="form-text ms-2">[% rb.login_hint %]</span>
</form>
[% END %]
```

Šablona zprávy s klíči textů:

<!-- pwe-web: ukazky.web | soubor Pages/prihlaseni/msg.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]
[% INCLUDE templates/messenger.html %]
```

Zpráva s výsledkem akce `hash`:

<!-- pwe-web: ukazky.web | soubor Pages/prihlaseni/result.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]
<div id="messenger-body" class="alert alert-info alert-dismissible fade show" role="alert">
  [% rb.hash_result %] <code class="text-break">[% hash | html %]</code><br />
  [% rb.hash_verify %] <strong>[% IF match %][% rb.yes %][% ELSE %][% rb.no %][% END %]</strong><br />
  [% rb.hash_rehash %] <strong>[% IF rehash %][% rb.yes %][% ELSE %][% rb.no %][% END %]</strong>
  <button type="button" class="btn-close" data-bs-dismiss="alert" aria-label="Close"></button>
</div>
```

Zpráva akce `login` o neúspěchu: zbývající pokusy, nebo doba zámku:

<!-- pwe-web: ukazky.web | soubor Pages/prihlaseni/state.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]
<div id="messenger-body" class="alert alert-danger alert-dismissible fade show" role="alert">
  [% IF locked %]
  [% rb.login_locked %] <strong>[% seconds | html %]</strong> s.
  [% ELSE %]
  [% rb.login_failed %] <strong>[% remaining | html %]</strong>
  [% END %]
  <button type="button" class="btn-close" data-bs-dismiss="alert" aria-label="Close"></button>
</div>
```

Texty stránky. Znak `$` v textu má před sebou zpětné lomítko, jinak by ho Template Toolkit četl jako
proměnnou:

<!-- pwe-web: ukazky.web | soubor Pages/prihlaseni/rb.tmpl -->
```text
[% # RESOURCE BUNDLE (CZE) - ukazka: hesla a limit pokusu %]

[% SET rb.h1 = "Hesla a limit pokusů" %]
[% SET rb.intro = "Heslo se ukládá jen jako hash bcrypt (<code>\$USER-&gt;hashPassword</code>) a počet pokusů omezuje služba <code>Throttle</code> z enginu &ndash; atributem stránky, nebo voláním z kódu akce." %]

[% SET rb.throttle_title = "Atribut throttle" %]
[% SET rb.throttle_submit = "Zavolat akci" %]
[% SET rb.throttle_hint = "Projde třikrát za 30 sekund, další volání skončí odpovědí 429." %]

[% SET rb.hash_title = "Hash hesla" %]
[% SET rb.hash_label = "Nové heslo" %]
[% SET rb.hash_submit = "Spočítat hash" %]
[% SET rb.hash_result = "Hash:" %]
[% SET rb.hash_verify = "heslo souhlasí:" %]
[% SET rb.hash_rehash = "je potřeba nový hash:" %]
[% SET rb.yes = "ano" %]
[% SET rb.no = "ne" %]

[% SET rb.login_title = "Přihlášení s počítáním neúspěšných pokusů" %]
[% SET rb.login_name = "Jméno" %]
[% SET rb.login_password = "Heslo" %]
[% SET rb.login_submit = "Přihlásit" %]
[% SET rb.login_hint = "Účet ukázky: jméno <code>demo</code>, heslo <code>horolezec-2026</code>." %]
[% SET rb.login_locked = "Příliš mnoho pokusů. Zkus to znovu za" %]
[% SET rb.login_failed = "Špatné jméno nebo heslo. Zbývá pokusů:" %]

[% SET rb.msg.ok_ping = "Akce proběhla." %]
[% SET rb.msg.ok_login = "Jméno a heslo souhlasí." %]
[% SET rb.msg.ok_login_rehash = "Jméno a heslo souhlasí. Uložený hash je slabší než dnešní nastavení &ndash; aplikace by teď uložila nový (passwordNeedsRehash)." %]
[% SET rb.msg.error_exist__password = "Vyplň heslo." %]
[% SET rb.msg.error_password = "Heslo musí mít nejméně 10 znaků, nejvýš 72 bajtů a nesmí obsahovat řídicí znaky." %]
[% SET rb.msg.error_exist__login = "Vyplň jméno." %]
[% SET rb.msg.error_login = "Špatné jméno nebo heslo." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

<!-- pwe-web: ukazky.web | soubor Pages/prihlaseni/rb_EN.tmpl -->
```text
[% # RESOURCE BUNDLE (EN) - example: passwords and attempt limits %]

[% SET rb.h1 = "Passwords and attempt limits" %]
[% SET rb.intro = "A password is stored only as a bcrypt hash (<code>\$USER-&gt;hashPassword</code>) and the number of attempts is limited by the engine service <code>Throttle</code> &ndash; with a page attribute, or by calling it from the action code." %]

[% SET rb.throttle_title = "The throttle attribute" %]
[% SET rb.throttle_submit = "Call the action" %]
[% SET rb.throttle_hint = "It passes three times in 30 seconds, the next call ends with a 429 response." %]

[% SET rb.hash_title = "Password hash" %]
[% SET rb.hash_label = "New password" %]
[% SET rb.hash_submit = "Compute the hash" %]
[% SET rb.hash_result = "Hash:" %]
[% SET rb.hash_verify = "password matches:" %]
[% SET rb.hash_rehash = "needs a new hash:" %]
[% SET rb.yes = "yes" %]
[% SET rb.no = "no" %]

[% SET rb.login_title = "Sign-in that counts failed attempts" %]
[% SET rb.login_name = "Name" %]
[% SET rb.login_password = "Password" %]
[% SET rb.login_submit = "Sign in" %]
[% SET rb.login_hint = "The example account: name <code>demo</code>, password <code>horolezec-2026</code>." %]
[% SET rb.login_locked = "Too many attempts. Try again in" %]
[% SET rb.login_failed = "Wrong name or password. Attempts left:" %]

[% SET rb.msg.ok_ping = "The action ran." %]
[% SET rb.msg.ok_login = "The name and password match." %]
[% SET rb.msg.ok_login_rehash = "The name and password match. The stored hash is weaker than the current setting &ndash; an application would store a new one now (passwordNeedsRehash)." %]
[% SET rb.msg.error_exist__password = "Enter a password." %]
[% SET rb.msg.error_password = "The password must have at least 10 characters, at most 72 bytes and no control characters." %]
[% SET rb.msg.error_exist__login = "Enter a name." %]
[% SET rb.msg.error_login = "Wrong name or password." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

## Ověření

Limity se počítají podle IP adresy. Každá tabulka je jiný návštěvník z jiné adresy, a má tedy vlastní
počítadla.

Atribut `throttle` a hash hesla. Request odmítnutý kvůli metodě (405) nebo tokenu (403) se do limitu
nepočítá, čtvrté přijaté volání akce `ping` končí kódem 429:

<!-- pwe-web: ukazky.web | overeni -->
| Request | Stav | Odpověď obsahuje | Odpověď neobsahuje |
| --- | --- | --- | --- |
| `page=prihlaseni&func=default` | 200 | `<h1 class="border-bottom pb-2 mb-3">Hesla a limit pokusů</h1>` `name="func" value="ping"` `name="func" value="hash"` `name="func" value="login"` `autocomplete="new-password"` `dropdown-item active` | |
| `POST page=prihlaseni&func=ping` | 303 | `Location: pwe.fcgi?page=prihlaseni&func=default` | |
| `page=prihlaseni&func=default` | 200 | `alert alert-success` `Akce proběhla.` | |
| `page=prihlaseni&func=ping` | 405 | `Allow: POST` | |
| `POST page=prihlaseni&func=ping` bez tokenu | 403 | | `Akce proběhla.` |
| `POST page=prihlaseni&func=ping` | 303 | | |
| `POST page=prihlaseni&func=ping` | 303 | | |
| `POST page=prihlaseni&func=ping` | 429 | `Retry-After: ` `alert alert-danger` `Příliš mnoho požadavků.` | `Akce proběhla.` |
| `POST page=prihlaseni&func=hash&password=tajne-heslo-123` | 303 | `Location: pwe.fcgi?page=prihlaseni&func=default` | |
| `page=prihlaseni&func=default` | 200 | `alert alert-info` `Hash: <code class="text-break">$2b$12$` `heslo souhlasí: <strong>ano</strong>` `je potřeba nový hash: <strong>ne</strong>` | `tajne-heslo-123` |
| `POST page=prihlaseni&func=hash&password=kratke` | 303 | | |
| `page=prihlaseni&func=default` | 200 | `alert alert-danger` `Heslo musí mít nejméně 10 znaků` | `$2b$` |
| `POST page=prihlaseni&func=hash&password=` | 303 | | |
| `page=prihlaseni&func=default` | 200 | `alert alert-danger` `Vyplň heslo.` | `$2b$` |
| `page=prihlaseni&func=hash&password=tajne-heslo-123` | 405 | `Allow: POST` | `$2b$` |
| `POST page=prihlaseni&func=hash&password=tajne-heslo-123` bez tokenu | 403 | | `$2b$` |

Tři špatná hesla zamknou dvojici adresa + jméno: čtvrtý pokus neprojde ani se správným heslem. Jiné
jméno má z téže adresy vlastní počítadlo a neznámý účet dostane stejnou odpověď jako špatné heslo.
Návštěvník z jiné adresy než v první tabulce má i vlastní limit akce `ping`:

<!-- pwe-web: ukazky.web | overeni -->
| Request | Stav | Odpověď obsahuje | Odpověď neobsahuje |
| --- | --- | --- | --- |
| `page=prihlaseni&func=default` | 200 | `Účet ukázky: jméno <code>demo</code>, heslo <code>horolezec-2026</code>.` | |
| `POST page=prihlaseni&func=ping` | 303 | | |
| `POST page=prihlaseni&func=login&login=demo&password=spatne-heslo` | 303 | `Location: pwe.fcgi?page=prihlaseni&func=default` | |
| `page=prihlaseni&func=default` | 200 | `alert alert-danger` `Špatné jméno nebo heslo. Zbývá pokusů: <strong>2</strong>` | `alert alert-success` |
| `POST page=prihlaseni&func=login&login=demo&password=spatne-heslo` | 303 | | |
| `page=prihlaseni&func=default` | 200 | `Zbývá pokusů: <strong>1</strong>` | |
| `POST page=prihlaseni&func=login&login=demo&password=spatne-heslo` | 303 | | |
| `page=prihlaseni&func=default` | 200 | `Zbývá pokusů: <strong>0</strong>` | |
| `POST page=prihlaseni&func=login&login=demo&password=horolezec-2026` | 303 | | |
| `page=prihlaseni&func=default` | 200 | `alert alert-danger` `Příliš mnoho pokusů. Zkus to znovu za <strong>` `</strong> s.` | `alert alert-success` `Jméno a heslo souhlasí.` |
| `POST page=prihlaseni&func=login&login=jiny&password=horolezec-2026` | 303 | | |
| `page=prihlaseni&func=default` | 200 | `Špatné jméno nebo heslo. Zbývá pokusů: <strong>2</strong>` | `alert alert-success` |
| `POST page=prihlaseni&func=login&login=DEMO&password=horolezec-2026` | 303 | | |
| `page=prihlaseni&func=default` | 200 | `alert alert-danger` `<li>Špatné jméno nebo heslo.</li>` | `alert alert-success` `Zbývá pokusů:` |
| `POST page=prihlaseni&func=login&login=demo` | 303 | | |
| `page=prihlaseni&func=default` | 200 | `alert alert-danger` `Vyplň heslo.` | |
| `page=prihlaseni&func=login&login=demo&password=horolezec-2026` | 405 | `Allow: POST` | `Jméno a heslo souhlasí.` |
| `POST page=prihlaseni&func=login&login=demo&password=horolezec-2026` bez tokenu | 403 | | `Jméno a heslo souhlasí.` |

Správné heslo počítadlo smaže: po dvou špatných heslech a jednom správném má návštěvník zase tři pokusy.
Zámek účtu `demo` z předchozí tabulky pro tuto adresu neplatí:

<!-- pwe-web: ukazky.web | overeni -->
| Request | Stav | Odpověď obsahuje | Odpověď neobsahuje |
| --- | --- | --- | --- |
| `page=prihlaseni&func=default` | 200 | `name="func" value="login"` | |
| `POST page=prihlaseni&func=login&login=demo&password=spatne-heslo` | 303 | | |
| `page=prihlaseni&func=default` | 200 | `Zbývá pokusů: <strong>2</strong>` | |
| `POST page=prihlaseni&func=login&login=demo&password=spatne-heslo` | 303 | | |
| `page=prihlaseni&func=default` | 200 | `Zbývá pokusů: <strong>1</strong>` | |
| `POST page=prihlaseni&func=login&login=demo&password=horolezec-2026` | 303 | | |
| `page=prihlaseni&func=default` | 200 | `alert alert-success` `Jméno a heslo souhlasí.` `passwordNeedsRehash` | `alert alert-danger` |
| `POST page=prihlaseni&func=login&login=demo&password=spatne-heslo` | 303 | | |
| `page=prihlaseni&func=default` | 200 | `Zbývá pokusů: <strong>2</strong>` | |
| `page=default&func=setlanguage&lang=EN` | 200 | `<html lang="en"` | |
| `page=prihlaseni&func=default` | 200 | `Passwords and attempt limits</h1>` `The example account: name <code>demo</code>` | `Hesla a limit pokusů</h1>` |
| `POST page=prihlaseni&func=login&login=demo&password=horolezec-2026` | 303 | | |
| `page=prihlaseni&func=default` | 200 | `alert alert-success` `The name and password match.` | `Jméno a heslo souhlasí.` |
| `POST page=prihlaseni&func=login&login=demo&password=spatne-heslo` | 303 | | |
| `page=prihlaseni&func=default` | 200 | `Wrong name or password. Attempts left: <strong>2</strong>` | `Zbývá pokusů:` |

---

[Rozcestník ukázek](README.md)
