# Ukázky 15 — Session v databázi

[← 14 — Stránkovaná tabulka](14-strankovana-tabulka.md) · [Rozcestník](README.md)

Web s databází drží stav návštěvníka v tabulce `session` (služba `Session` z enginu,
`pwe.save_opt_to => "db"`). Prohlížeč nese jen náhodné id session v cookie; vše ostatní je na serveru.
Referenční popis: [08 — Session](../08-sluzby.md#session--db-session-uživatele) a
[11 — Session cookie](../11-uzivatele-a-prava.md#session-cookie).

## Kostra stránky

<!-- pwe-web: ukazky-db.web | prikaz -->
```bash
make module TYPE=page WEB=ukazky-db.web NAME=session ARGS='--site Default --services Session'
```

Generátor založí stránku `Pages/session/` se službou `Session` injektovanou metodou `Service_Session`.
Následující soubory nahrazují vygenerované celé.

## Co stránka předvádí

### Hodnoty session

Služba načte (nebo založí) řádek session na začátku requestu a na konci ho zapíše. `getValue`
a `setValue` pracují se sloupci tabulky `session` — vlastní hodnotu (například id přihlášeného
uživatele) přidáš novým sloupcem v migraci schématu. Do session se ukládá i jazyk uživatele a zpráva
pro příští stránku. Hlavičku `User-Agent` posílá prohlížeč, proto se i ona tiskne přes `| html`;
id session se vypisuje jen zkráceně (`$USER->maskSid`), protože celé id je přihlašovací údaj.

### Nové id session a zrušení session

Po úspěšném přihlášení vyměň id session (`regenerateSid`): id, které by útočník oběti předem
podstrčil, tím přestane platit. Data session (jazyk, zpráva pro příští stránku) zůstávají. Při
odhlášení session zruš (`destroySession`) — návštěvník dostane novou prázdnou session. S novým id
platí i nový token proti CSRF. Poznámky ze stránky [entity](13-entity.md) jsou vázané na id session,
po obou akcích je tedy už neuvidíš.

## Soubory stránky

Obě akce, které session mění, jsou jen POST; formulář nese token proti CSRF:

<!-- pwe-web: ukazky-db.web | soubor Pages/session/session.pm -->
```perl
package Pages::session::session;

=head1 NAME

Pages::session::session - ukazka: session v databazi (Services::Session) - hodnoty session, nove id session, zruseni session

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $SESSION);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Registrovane akce (?page=session&func=...), krome default jen POST:
      default    - vypis hodnot session navstevnika
      regenerate - vymeni id session (jako po prihlaseni), data session zustavaji
      destroy    - zrusi session (jako pri odhlaseni) a zalozi novou prazdnou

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
    foreach my $func (qw(regenerate destroy)) {
        $self->{'func'}->{$func}   = [];
        $self->{'method'}->{$func} = ['POST'];    # zmena session = jen POST (s tokenem proti CSRF)
    }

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

=head2 B<[Private] Service_Session($service)>

    Injektaz sluzby Session z enginu (vola loader): session navstevnika v tabulce session.

=cut

sub Service_Session {
    my ($self, $input) = @_;
    $SESSION = $input;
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
    require Services::Session::Session;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Sites::Default::Default;
    $SESSION  = new Services::Session::Session;
}

=head2 B<[Public] default()>

    Vykresli stranku s hodnotami session aktualniho navstevnika. Id session se vypisuje jen
    zkracene - cele id je prihlasovaci udaj (cookie session je HttpOnly prave proto, aby se
    k nemu nedostal JavaScript stranky).

=cut

sub default {
    my $self = shift;

    # hodnoty session = sloupce radku tabulky session; nacetla je sluzba na zacatku requestu
    my %session = (
        sid       => $USER->maskSid($SESSION->getValue('sid', '')),
        useragent => $SESSION->getValue('useragent', ''),
        ipaddres  => $SESSION->getValue('ipaddres',  ''),
        lang      => $SESSION->getValue('lang',      ''),
        expire    => scalar(gmtime($SESSION->getValue('expire', 0))) . " UTC",
    );

    $WEB->setIDP("session");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(
        html_main => "Pages/session/main.html",
        session   => \%session,
    );
    return;
}

=head2 B<[Public] regenerate()>

    Vymeni id session (ochrana proti podstrcenemu id - vola se po uspesnem prihlaseni): data
    session zustavaji, stare id i jeho token proti CSRF prestavaji platit.

=cut

sub regenerate {
    my $self = shift;

    $SESSION->regenerateSid();    # novy radek session pod novym id, novou cookie posle hlavicka odpovedi

    $WEB->setMessenger("Pages/session/msg.html", msg_allright => ['ok_regenerated']);
    $WEB->redirect($WEB->url(page => 'session', func => 'default'));
    return;
}

=head2 B<[Public] destroy()>

    Zrusi session (vola se pri odhlaseni): smaze jeji radek a zalozi novou prazdnou session
    pod novym id.

=cut

sub destroy {
    my $self = shift;

    $SESSION->destroySession();

    # zprava uz patri nove session
    $WEB->setMessenger("Pages/session/msg.html", msg_allright => ['ok_destroyed']);
    $WEB->redirect($WEB->url(page => 'session', func => 'default'));
    return;
}

1;
```

Šablona stránky. Jeden formulář má dvě tlačítka — akci určuje hodnota tlačítka `func`:

<!-- pwe-web: ukazky-db.web | soubor Pages/session/main.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]
<h1 class="border-bottom pb-2 mb-3">[% rb.h1 %]</h1>
<p class="lead">[% rb.intro %]</p>

[% WRAPPER Sites/Default/ukazka.html title=rb.values_title %]
<dl class="mb-0">
  <dt>sid</dt><dd><code>[% session.sid | html %]</code></dd>
  <dt>useragent</dt><dd>[% session.useragent | html %]</dd>
  <dt>ipaddres</dt><dd>[% session.ipaddres | html %]</dd>
  <dt>lang</dt><dd>[% session.lang | html %]</dd>
  <dt>expire</dt><dd class="mb-0">[% session.expire | html %]</dd>
</dl>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.change_title %]
<form action="[% script_name | html %]" method="POST" class="mb-0">
  [% INCLUDE templates/csrf.html %]
  <input type="hidden" name="page" value="session" />
  <button type="submit" name="func" value="regenerate" class="btn btn-primary">[% rb.change_regenerate %]</button>
  <button type="submit" name="func" value="destroy" class="btn btn-outline-danger">[% rb.change_destroy %]</button>
</form>
[% END %]
```

Šablona zprávy pro messenger:

<!-- pwe-web: ukazky-db.web | soubor Pages/session/msg.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]

[% INCLUDE templates/messenger.html %]
```

Texty stránky:

<!-- pwe-web: ukazky-db.web | soubor Pages/session/rb.tmpl -->
```text
[% # RESOURCE BUNDLE (CZE) - ukazka: session v databazi %]

[% SET rb.h1 = "Session v databázi" %]
[% SET rb.intro = "Web s databází drží stav návštěvníka v tabulce <code>session</code> (služba <code>Session</code> z enginu, <code>pwe.save_opt_to =&gt; &quot;db&quot;</code>). Prohlížeč nese jen náhodné id session v cookie; vše ostatní je na serveru." %]

[% SET rb.values_title = "Hodnoty session" %]

[% SET rb.change_title = "Nové id session a zrušení session" %]
[% SET rb.change_regenerate = "Vyměnit id session" %]
[% SET rb.change_destroy = "Zrušit session" %]

[% SET rb.msg.ok_regenerated = "Session má nové id, data zůstala." %]
[% SET rb.msg.ok_destroyed = "Session byla zrušena, toto je nová prázdná session." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

<!-- pwe-web: ukazky-db.web | soubor Pages/session/rb_EN.tmpl -->
```text
[% # RESOURCE BUNDLE (EN) - example: session in the database %]

[% SET rb.h1 = "Session in the database" %]
[% SET rb.intro = "A web with a database keeps the visitor's state in the <code>session</code> table (the <code>Session</code> service from the engine, <code>pwe.save_opt_to =&gt; &quot;db&quot;</code>). The browser carries only a random session id in a cookie; everything else is on the server." %]

[% SET rb.values_title = "Session values" %]

[% SET rb.change_title = "A new session id and destroying the session" %]
[% SET rb.change_regenerate = "Replace the session id" %]
[% SET rb.change_destroy = "Destroy the session" %]

[% SET rb.msg.ok_regenerated = "The session has a new id, the data stayed." %]
[% SET rb.msg.ok_destroyed = "The session was destroyed, this is a new empty session." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

## Ověření

Že návštěvník po výměně id dostal jinou session, je vidět na stránce poznámek: poznámka přidaná před
výměnou patří starému id, a tak už v seznamu není. Jazyk zvolený před výměnou zůstává, po zrušení
session je zpět výchozí.

<!-- pwe-web: ukazky-db.web | overeni -->
| Request | Stav | Odpověď obsahuje | Odpověď neobsahuje |
| --- | --- | --- | --- |
| `page=session&func=default` | 200 | `<h1 class="border-bottom pb-2 mb-3">Session v databázi</h1>` `...</code>` `<dt>useragent</dt><dd>pwe-tools</dd>` `<dt>ipaddres</dt><dd>198.51.100.` `<dt>lang</dt><dd>CZE</dd>` ` UTC</dd>` | |
| `page=session&func=regenerate` | 405 | `Allow: POST` | |
| `page=session&func=destroy` | 405 | `Allow: POST` | |
| `POST page=session&func=destroy` bez tokenu | 403 | | |
| `POST page=entity&func=add&title=Moje+poznamka` | 303 | | |
| `page=entity&func=default` | 200 | `Moje poznamka</span>` | |
| `page=default&func=setlanguage&lang=EN` | 200 | `<html lang="en"` | |
| `POST page=session&func=regenerate` | 303 | `Set-Cookie:` `page=session&func=default` | |
| `page=session&func=default` | 200 | `<html lang="en"` `The session has a new id, the data stayed.` `<dt>lang</dt><dd>EN</dd>` | |
| `page=entity&func=default` | 200 | `You have no notes yet.` | `Moje poznamka</span>` |
| `POST page=entity&func=add&title=Druha+poznamka` | 303 | | |
| `page=entity&func=default` | 200 | `Druha poznamka</span>` | |
| `POST page=session&func=destroy` | 303 | `Set-Cookie:` | |
| `page=session&func=default` | 200 | `<html lang="cs"` `Session byla zrušena, toto je nová prázdná session.` `<dt>lang</dt><dd>CZE</dd>` | |
| `page=entity&func=default` | 200 | `Zatím nemáš žádnou poznámku.` | `Druha poznamka</span>` |

---

[Rozcestník ukázek](README.md)
