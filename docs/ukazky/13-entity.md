# Ukázky 13 — Entity

[← 12 — Databáze a DAO](12-databaze-a-dao.md) · [Rozcestník](README.md) · další: [14 — Stránkovaná tabulka](14-strankovana-tabulka.md)

Entita je modul v `Entities/<Název>/` nad jednou tabulkou: její objekt je jeden řádek, sloupce jsou
metody. Práce s entitami patří do služby, stránka jen předává zkontrolovaný vstup. Ukázka jsou
poznámky: každý návštěvník vidí a mění jen své. Referenční popis:
[09 — Entity](../09-databaze-a-entity.md#entity) a [08 — Služby](../08-sluzby.md).

## Kostra entity, služby a stránky

<!-- pwe-web: ukazky-db.web | prikaz -->
```bash
make module TYPE=entity WEB=ukazky-db.web NAME=Note ARGS='--table notes'
make module TYPE=service WEB=ukazky-db.web NAME=Notes
make module TYPE=page WEB=ukazky-db.web NAME=entity ARGS='--site Default --services Notes'
```

Generátor založí entitu `Entities/Note/Note.pm` nad tabulkou `notes`, službu `Services/Notes/Notes.pm`
a stránku `Pages/entity/` se službou `Notes` injektovanou metodou `Service_Notes`. K entitě a službě
založí i prázdné soubory textů `rb.tmpl` a `rb_EN.tmpl` — ty zůstávají beze změny. Následující soubory
nahrazují vygenerované moduly a šablony celé.

## Co ukázka předvádí

### Entita a služba, která zapisuje

Entita `Note` jen řekne, nad kterou tabulkou stojí; sloupce si engine načte z databáze při startu.
Služba vytvoří objekt (`createEntityObject`), nastaví sloupce — setter hodnotu zkontroluje podle typu
a délky sloupce — a zapíše: `flush()` pošle INSERT nebo UPDATE, `error()` ohlásí chybu, `commit()`
zápis potvrdí a `rollback()` vrátí. Bez `commit` engine zápis na konci requestu vrátí zpět. Tabulku
`notes` založil krok migrace v `conf/<profil>.dbversion`
([11 — Web s databází](11-web-s-databazi.md#migrace-schématu)); tabulka musí existovat dřív, než se
entita poprvé načte.

### Stránka: jen POST, pravidla a přesměrování

Akce, které zapisují, přijímají jen POST (atribut `method`), formulář nese token proti CSRF a vstup má
pravidla. Po zápisu stránka uloží zprávu a přesměruje (Post/Redirect/Get — obnovení stránky zápis
nezopakuje). Zkus přidat poznámku `<script>alert(1)</script>` — uloží se tak, jak je, a escapuje se až
při výpisu.

### Čtení: jen vlastní řádky

Sloupec `owner` nese otisk id session návštěvníka (samotné id session je přihlašovací údaj a jinam se
neukládá). Podmínka na vlastníka je součástí každého dotazu, takže cizí poznámku nelze zobrazit ani
změnit, i kdyby někdo její id uhodl. Hodnoty z databáze tiskne šablona přes `| html`.

### Úprava a smazání řádku

Řádek se načte s podmínkou (`where` a vázané hodnoty `conds`) nebo podle primárního klíče. Objekt bez
načteného řádku je prázdný a `flush()` by ho vložil jako nový, proto se služba nejdřív ptá
`hasPrimaryValue()`. Změna sloupce a `flush()` pošle UPDATE jen změněných sloupců, `DELETE_ROW()` řádek
smaže. Protože je stránka veřejná, má zápis meze — nejvýš 5 poznámek na návštěvníka a 500 celkem —
a poznámky starší než 24 hodin se při přidávání mažou.

## Entita

Entita dědí z `Entities::Entity`; konstruktoru základní třídy předá databázi (`db1`) a tabulku (`notes`):

<!-- pwe-web: ukazky-db.web | soubor Entities/Note/Note.pm -->
```perl
package Entities::Note::Note;

=head1 NAME

Entities::Note::Note - entita nad tabulkou notes (databaze db1)

=cut

use strict;
use base qw(Entities::Entity);

my ($CONF, $LOG, $VALIDATE, $DBI, $USER, $WEB);

=head2 B<[Public] new($conf,$log,$validate,$dbi,$user,$web,$opts)>

    Konstruktor entity (vola ho Libs::Entities: jednou pri startu enginu a pri kazdem
    createEntityObject). Sloupce tabulky notes (id, owner, title, done, created_at) jsou
    metody objektu - getter i setter; setter hodnotu zkontroluje podle typu sloupce, zapis
    provede flush(). $opts = hodnota primarniho klice (nacte radek), nebo hash voleb DAO
    ({where => "...", conds => [...]}).

=cut

sub new {
    my ($class, $conf, $log, $validate, $dbi, $user, $web, $opts) = @_;

    $DBI      = $dbi;
    $LOG      = $log;
    $CONF     = $conf;
    $USER     = $user;
    $WEB      = $web;
    $VALIDATE = $validate;

    # zakladni trida vytvori objekt radku tabulky notes v databazi db1 (conf dbi.db1)
    my $self = new Entities::Entity($CONF, $LOG, $VALIDATE, $DBI, $USER, $WEB, "db1", "notes", $opts);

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
    require Libs::User;
    require Libs::Web;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $USER     = new Libs::User;
    $WEB      = new Libs::Web;
}

1;
```

## Služba

Služba `Notes` je jediné místo, které s tabulkou `notes` pracuje. Metody `add`, `toggle` a `remove`
vracejí `undef`, když zápis neproběhl — stránka podle toho vybere zprávu:

<!-- pwe-web: ukazky-db.web | soubor Services/Notes/Notes.pm -->
```perl
package Services::Notes::Notes;

=head1 NAME

Services::Notes::Notes - poznamky navstevnika nad entitou Note

=head1 POPIS

    Sluzba zapisuje do databaze. Stranku s poznamkami muze otevrit kdokoli bez prihlaseni, proto
    ma zapis meze:

      - navstevnik vidi a meni jen sve poznamky (sloupec owner = otisk id jeho session),
      - nejvys 5 poznamek na navstevnika a 500 celkem, titulek nejvys 80 znaku,
      - poznamky starsi nez 24 hodin se pri pridavani mazou.

=cut

use strict;
use Digest::SHA ();

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

my $MAX_OWNER = 5;        # nejvic poznamek jednoho navstevnika
my $MAX_TOTAL = 500;      # nejvic poznamek v tabulce
my $EXPIRE    = 86400;    # po kolika sekundach se poznamka smaze

=head2 B<[Public] new($conf,$log,$validate,$dbi,$entities,$user,$web)>

    Konstruktor sluzby (vola ho loader pri startu enginu). Stranky ji dostanou metodou
    Service_Notes.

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

=head2 B<[Public] getLimits()>

    Vraci hash mezi zapisu { owner => nejvic poznamek navstevnika, total => nejvic poznamek celkem,
    hours => po kolika hodinach se poznamka smaze } - pro text na strance.

=cut

sub getLimits {
    my $self = shift;
    return {'owner' => $MAX_OWNER, 'total' => $MAX_TOTAL, 'hours' => int($EXPIRE / 3600)};
}

=head2 B<[Private] owner()>

    Vraci oznaceni navstevnika pro sloupec owner: otisk SHA-256 id session (64 znaku hex).
    Samotne id session je prihlasovaci udaj a do dalsi tabulky se neuklada.

=cut

sub owner {
    my $self = shift;
    return Digest::SHA::sha256_hex($USER->getSid());
}

=head2 B<[Public] list()>

    Vraci pole poznamek aktualniho navstevnika (hashe id, title, done, created_at) od nejstarsi.

=cut

sub list {
    my $self = shift;

    my $SQL = $DBI->select("db1", "id, title, done, created_at FROM notes WHERE owner = ? ORDER BY id", [$self->owner()]);
    my @notes;
    while (my $row = $SQL->fetchrow_hashref()) {
        push(@notes, $row);
    }
    $SQL->finish();
    return \@notes;
}

=head2 B<[Public] add($title)>

    Prida poznamku aktualniho navstevnika. Vraci id nove poznamky; undef, kdyz je vycerpan limit
    poctu poznamek nebo zapis skoncil chybou (zmena se vrati zpet).

=cut

sub add {
    my ($self, $title) = @_;

    return undef unless (defined($title) and length($title));

    # meze zapisu: stranka je verejna, tabulka nesmi rust bez omezeni
    $self->purge();
    my ($total, $own) = $self->count();
    return undef if ($own >= $MAX_OWNER or $total >= $MAX_TOTAL);

    # novy objekt entity = prazdny radek; settery sloupcu hodnotu zkontroluji podle typu sloupce
    my $NOTE = $ENTITIES->createEntityObject('Note');
    $NOTE->owner($self->owner());
    $NOTE->title($title);
    $NOTE->created_at(time());
    return $self->save($NOTE);
}

=head2 B<[Public] toggle($id)>

    Prepne stav hotovo/nehotovo poznamky $id aktualniho navstevnika. Vraci id; undef, kdyz
    poznamka neexistuje nebo patri nekomu jinemu.

=cut

sub toggle {
    my ($self, $id) = @_;

    my $NOTE = $self->load($id) or return undef;
    $NOTE->done($NOTE->done() ? 0 : 1);
    return $self->save($NOTE);
}

=head2 B<[Public] remove($id)>

    Smaze poznamku $id aktualniho navstevnika. Vraci 1; undef, kdyz poznamka neexistuje, patri
    nekomu jinemu nebo smazani skoncilo chybou.

=cut

sub remove {
    my ($self, $id) = @_;

    my $NOTE = $self->load($id) or return undef;
    $NOTE->DELETE_ROW();
    if ($NOTE->error()) {
        $NOTE->rollback();
        return undef;
    }
    $NOTE->commit();
    return 1;
}

=head2 B<[Private] load($id)>

    Nacte poznamku $id aktualniho navstevnika jako objekt entity; undef, kdyz takova neni.
    Podminka na vlastnika je soucasti dotazu - cizi poznamku nejde nacist, i kdyz nekdo jeji id uhodne.

=cut

sub load {
    my ($self, $id) = @_;

    return undef unless (defined($id) and $id =~ /\A[1-9][0-9]{0,9}\z/);

    my $NOTE = $ENTITIES->createEntityObject('Note', {where => "id = ? AND owner = ?", conds => [$id, $self->owner()]});

    # objekt bez nacteneho radku je prazdny - flush() by ho vlozil jako novy radek
    return undef unless ($NOTE and $NOTE->hasPrimaryValue());
    return $NOTE;
}

=head2 B<[Private] save($entity)>

    Zapise entitu (flush) a potvrdi transakci; pri chybe ji zaloguje, vrati zmeny zpet a vraci
    undef, jinak hodnotu primarniho klice.

=cut

sub save {
    my ($self, $NOTE) = @_;

    $NOTE->flush();     # INSERT (novy radek) nebo UPDATE (nacteny radek) zmenenych sloupcu
    $NOTE->logit();     # zaznam o zmene do logu
    if ($NOTE->error()) {
        $NOTE->rollback();
        return undef;
    }
    $NOTE->commit();    # bez commit engine zapis na konci requestu vrati zpet
    return $NOTE->getPrimaryValue();
}

=head2 B<[Private] count()>

    Vraci dvojici (pocet vsech poznamek v tabulce, pocet poznamek aktualniho navstevnika).

=cut

sub count {
    my $self = shift;

    my $SQL = $DBI->select("db1", "COUNT(*), SUM(CASE WHEN owner = ? THEN 1 ELSE 0 END) FROM notes", [$self->owner()]);
    my ($total, $own) = $SQL->fetchrow_array();
    $SQL->finish();
    return (($total || 0), ($own || 0));
}

=head2 B<[Private] purge()>

    Smaze poznamky starsi nez 24 hodin (vsech navstevniku) a zmenu potvrdi.

=cut

sub purge {
    my $self = shift;

    $DBI->delete("db1", "FROM notes WHERE created_at < ?", [time() - $EXPIRE]);
    if ($DBI->error("db1")) {
        $DBI->rollback("db1");
        return;
    }
    $DBI->commit("db1");
    return;
}

1;
```

## Soubory stránky

Stránka zapisuje jen přes službu. Každá akce kromě `default` je jen POST a má pravidla pro své parametry:

<!-- pwe-web: ukazky-db.web | soubor Pages/entity/entity.pm -->
```perl
package Pages::entity::entity;

=head1 NAME

Pages::entity::entity - ukazka: entita nad tabulkou a sluzba, ktera zapisuje (flush, commit, rollback, uprava a smazani vlastniho radku)

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $NOTES);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Poznamky navstevnika (tabulka notes, entita Note, sluzba Notes). Registrovane akce (?page=entity&func=...), krome default jen POST:
      default - vypis poznamek navstevnika a formular
      add     - prida poznamku (parametr title)
      toggle  - prepne stav hotovo/nehotovo poznamky (parametr id)
      remove  - smaze poznamku (parametr id)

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
    foreach my $func (qw(add toggle remove)) {
        $self->{'func'}->{$func}   = [];
        $self->{'method'}->{$func} = ['POST'];    # zapis do databaze = jen POST (s tokenem proti CSRF)
        $self->{'error'}->{$func}  = "error";
    }
    $self->{'defined'}->{'add'}    = {parameters => ['title']};
    $self->{'defined'}->{'toggle'} = {parameters => ['id']};
    $self->{'defined'}->{'remove'} = {parameters => ['id']};

    # titulek: 1 az 80 bajtu bez ridicich znaku (sloupec title je VARCHAR(80)); znacky HTML
    # nevadi - sablona hodnotu z databaze tiskne pres filtr html
    $self->{'rules'}->{'add'}->{'title'} = [['is_regx', 'error_title', 'parameter', qr/\A[^\x00-\x1f\x7f]{1,80}\z/]];
    $self->{'rules'}->{'toggle'}->{'id'} = [['is_regx', 'error_id', 'parameter', qr/\A[1-9][0-9]{0,9}\z/]];
    $self->{'rules'}->{'remove'}->{'id'} = [['is_regx', 'error_id', 'parameter', qr/\A[1-9][0-9]{0,9}\z/]];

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

=head2 B<[Private] Service_Notes($service)>

    Injektaz sluzby Notes (vola loader): poznamky navstevnika nad entitou Note.

=cut

sub Service_Notes {
    my ($self, $input) = @_;
    $NOTES = $input;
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
    require Services::Notes::Notes;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Sites::Default::Default;
    $NOTES    = new Services::Notes::Notes;
}

=head2 B<[Public] default()>

    Vykresli stranku s poznamkami aktualniho navstevnika.

=cut

sub default {
    my $self = shift;

    $WEB->setIDP("entity");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(
        html_main => "Pages/entity/main.html",
        notes     => $NOTES->list(),
        limits    => $NOTES->getLimits(),
    );
    return;
}

=head2 B<[Public] add()>

    Prida poznamku s titulkem z parametru title, ulozi zpravu o vysledku a presmeruje na stranku.

=cut

sub add {
    my $self = shift;

    # praci s daty dela sluzba; stranka jen preda zkontrolovany vstup a oznami vysledek
    if (defined($NOTES->add($USER->getParam("title", 0, '')))) {
        $WEB->setMessenger("Pages/entity/msg.html", msg_allright => ['ok_added']);
    } else {
        $WEB->setMessenger("Pages/entity/msg.html", msg_error => ['error_limit']);
    }
    return $self->back();
}

=head2 B<[Public] toggle()>

    Prepne stav poznamky z parametru id (jen vlastni poznamka navstevnika) a presmeruje.

=cut

sub toggle {
    my $self = shift;

    unless (defined($NOTES->toggle($USER->getParam("id", 0, undef)))) {
        $WEB->setMessenger("Pages/entity/msg.html", msg_error => ['error_missing']);
    }
    return $self->back();
}

=head2 B<[Public] remove()>

    Smaze poznamku z parametru id (jen vlastni poznamka navstevnika) a presmeruje.

=cut

sub remove {
    my $self = shift;

    if (defined($NOTES->remove($USER->getParam("id", 0, undef)))) {
        $WEB->setMessenger("Pages/entity/msg.html", msg_allright => ['ok_removed']);
    } else {
        $WEB->setMessenger("Pages/entity/msg.html", msg_error => ['error_missing']);
    }
    return $self->back();
}

=head2 B<[Private] back()>

    Presmeruje na stranku (po zapisu: Post/Redirect/Get - obnoveni stranky zapis nezopakuje).

=cut

sub back {
    my $self = shift;

    $WEB->redirect($WEB->url(page => 'entity', func => 'default'));
    return;
}

=head2 B<[Public] error($error)>

    Chyby validace (pole klicu error_*): ulozi je do messengeru; pri AJAX requestu vraci 400,
    jinak presmeruje na stranku.

=cut

sub error {
    my ($self, $error) = @_;

    $WEB->setMessenger("Pages/entity/msg.html", msg_error => $error);
    return 400 if ($USER->getParam("ajax_request", 0, undef));
    return $self->back();
}

1;
```

Šablona stránky. Každý formulář s metodou POST vkládá token `templates/csrf.html` a posílá `page`
a `func` ve skrytých polích:

<!-- pwe-web: ukazky-db.web | soubor Pages/entity/main.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]
<h1 class="border-bottom pb-2 mb-3">[% rb.h1 %]</h1>
<p class="lead">[% rb.intro %]</p>

[% WRAPPER Sites/Default/ukazka.html title=rb.add_title %]
<form action="[% script_name | html %]" method="POST" class="row g-2 mb-3">
  [% INCLUDE templates/csrf.html %]
  <input type="hidden" name="page" value="entity" />
  <input type="hidden" name="func" value="add" />
  <div class="col"><input type="text" class="form-control" name="title" maxlength="80" required aria-label="[% rb.note_title %]" placeholder="[% rb.note_title %]" /></div>
  <div class="col-auto"><button type="submit" class="btn btn-primary">[% rb.note_add %]</button></div>
</form>
<p class="small text-body-secondary mb-0">[% rb.limit_owner %] <strong>[% limits.owner | html %]</strong>, [% rb.limit_total %] <strong>[% limits.total | html %]</strong>, [% rb.limit_hours %] <strong>[% limits.hours | html %]</strong> h.</p>
[% END %]

[% WRAPPER Sites/Default/ukazka.html title=rb.list_title %]
[% FOREACH note IN notes %]
<div class="d-flex align-items-center gap-2 border-bottom py-2">
  <span class="flex-grow-1[% IF note.done %] text-decoration-line-through text-body-secondary[% END %]">[% note.title | html %]</span>
  <form action="[% script_name | html %]" method="POST">
    [% INCLUDE templates/csrf.html %]
    <input type="hidden" name="page" value="entity" />
    <input type="hidden" name="func" value="toggle" />
    <input type="hidden" name="id" value="[% note.id | html %]" />
    <button type="submit" class="btn btn-sm btn-outline-success">[% IF note.done %][% rb.note_undo %][% ELSE %][% rb.note_done %][% END %]</button>
  </form>
  <form action="[% script_name | html %]" method="POST">
    [% INCLUDE templates/csrf.html %]
    <input type="hidden" name="page" value="entity" />
    <input type="hidden" name="func" value="remove" />
    <input type="hidden" name="id" value="[% note.id | html %]" />
    <button type="submit" class="btn btn-sm btn-outline-danger">[% rb.note_remove %]</button>
  </form>
</div>
[% END %]
[% UNLESS notes.size %]
<p class="mb-0 text-body-secondary">[% rb.list_empty %]</p>
[% END %]
[% END %]
```

Šablona zprávy pro messenger:

<!-- pwe-web: ukazky-db.web | soubor Pages/entity/msg.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]

[% INCLUDE templates/messenger.html %]
```

Texty stránky. Klíče `rb.msg.error_exist__<parametr>` jsou texty chyby chybějícího povinného parametru
(atribut `defined`):

<!-- pwe-web: ukazky-db.web | soubor Pages/entity/rb.tmpl -->
```text
[% # RESOURCE BUNDLE (CZE) - ukazka: databaze - entity %]

[% SET rb.h1 = "Databáze: entity" %]
[% SET rb.intro = "Entita je modul v <code>Entities/&lt;Název&gt;/</code> nad jednou tabulkou: její objekt je jeden řádek, sloupce jsou metody. Práce s entitami patří do služby, stránka jen předává zkontrolovaný vstup. Ukázka jsou poznámky: každý návštěvník vidí a mění jen své." %]

[% SET rb.add_title = "Nová poznámka" %]
[% SET rb.note_title = "Text poznámky" %]
[% SET rb.note_add = "Přidat" %]
[% SET rb.limit_owner = "Meze ukázky: poznámek na návštěvníka" %]
[% SET rb.limit_total = "celkem" %]
[% SET rb.limit_hours = "poznámka se smaže po" %]

[% SET rb.list_title = "Moje poznámky" %]
[% SET rb.list_empty = "Zatím nemáš žádnou poznámku." %]
[% SET rb.note_done = "Hotovo" %]
[% SET rb.note_undo = "Vrátit" %]
[% SET rb.note_remove = "Smazat" %]

[% SET rb.msg.ok_added = "Poznámka přidána." %]
[% SET rb.msg.ok_removed = "Poznámka smazána." %]
[% SET rb.msg.error_limit = "Poznámku se nepodařilo přidat: máš jich už maximum (smaž některou), nebo je tabulka plná." %]
[% SET rb.msg.error_missing = "Taková poznámka neexistuje nebo není tvoje." %]
[% SET rb.msg.error_exist__title = "Vyplň text poznámky." %]
[% SET rb.msg.error_exist__id = "Chybí id poznámky." %]
[% SET rb.msg.error_title = "Poznámka smí mít 1 až 80 bajtů a nesmí obsahovat řídicí znaky." %]
[% SET rb.msg.error_id = "Neplatné id poznámky." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

<!-- pwe-web: ukazky-db.web | soubor Pages/entity/rb_EN.tmpl -->
```text
[% # RESOURCE BUNDLE (EN) - example: database - entities %]

[% SET rb.h1 = "Database: entities" %]
[% SET rb.intro = "An entity is a module in <code>Entities/&lt;Name&gt;/</code> over one table: its object is one row, the columns are methods. Work with entities belongs in a service, the page only passes checked input. The example is a list of notes: every visitor sees and changes only their own." %]

[% SET rb.add_title = "New note" %]
[% SET rb.note_title = "Note text" %]
[% SET rb.note_add = "Add" %]
[% SET rb.limit_owner = "Limits of the example: notes per visitor" %]
[% SET rb.limit_total = "in total" %]
[% SET rb.limit_hours = "a note is deleted after" %]

[% SET rb.list_title = "My notes" %]
[% SET rb.list_empty = "You have no notes yet." %]
[% SET rb.note_done = "Done" %]
[% SET rb.note_undo = "Undo" %]
[% SET rb.note_remove = "Delete" %]

[% SET rb.msg.ok_added = "Note added." %]
[% SET rb.msg.ok_removed = "Note deleted." %]
[% SET rb.msg.error_limit = "The note could not be added: you already have the maximum (delete one), or the table is full." %]
[% SET rb.msg.error_missing = "There is no such note or it is not yours." %]
[% SET rb.msg.error_exist__title = "Fill in the note text." %]
[% SET rb.msg.error_exist__id = "The note id is missing." %]
[% SET rb.msg.error_title = "A note may have 1 to 80 bytes and must not contain control characters." %]
[% SET rb.msg.error_id = "Invalid note id." %]

[% # POZOR: soubor rb*.tmpl musi koncit prazdnym radkem (bug parseru) %]

```

## Ověření

Tabulka počítá s čerstvou databází: první poznámka dostane id 1. Zprávu o výsledku zápisu nese session
do stránky, na kterou akce přesměruje. Řádky od poznámky „nový návštěvník“ posílá jiný návštěvník
(jiná session) — cizí poznámku nevidí a nezmění ji, ani když zná její id.

<!-- pwe-web: ukazky-db.web | overeni -->
| Request | Stav | Odpověď obsahuje | Odpověď neobsahuje |
| --- | --- | --- | --- |
| `page=entity&func=default` | 200 | `<h1 class="border-bottom pb-2 mb-3">Databáze: entity</h1>` `Zatím nemáš žádnou poznámku.` `na návštěvníka <strong>5</strong>, celkem <strong>500</strong>, poznámka se smaže po <strong>24</strong> h.` | `name="func" value="remove"` |
| `page=entity&func=add&title=x` | 405 | `Allow: POST` | |
| `POST page=entity&func=add&title=x` bez tokenu | 403 | | |
| `page=entity&func=default` | 200 | `Zatím nemáš žádnou poznámku.` | `name="func" value="remove"` |
| `POST page=entity&func=add&title=%3Cscript%3Ealert%281%29%3C%2Fscript%3E` | 303 | `Location: ` `page=entity&func=default` | |
| `page=entity&func=default` | 200 | `Poznámka přidána.` `&lt;script&gt;alert(1)&lt;/script&gt;</span>` `name="id" value="1"` `Hotovo</button>` | `<script>alert(1)</script>` `Zatím nemáš žádnou poznámku.` |
| `POST page=entity&func=toggle&id=1` | 303 | | |
| `page=entity&func=default` | 200 | `text-decoration-line-through` `Vrátit</button>` | `Hotovo</button>` |
| `POST page=entity&func=add&title=Druha` | 303 | | |
| `POST page=entity&func=add&title=Treti` | 303 | | |
| `POST page=entity&func=add&title=Ctvrta` | 303 | | |
| `POST page=entity&func=add&title=Pata` | 303 | | |
| `POST page=entity&func=add&title=Sesta` | 303 | | |
| `page=entity&func=default` | 200 | `Poznámku se nepodařilo přidat` `Pata</span>` `name="id" value="5"` | `Sesta</span>` `name="id" value="6"` |
| `POST page=entity&func=remove&id=1` | 303 | | |
| `page=entity&func=default` | 200 | `Poznámka smazána.` `Druha</span>` `name="id" value="2"` | `name="id" value="1"` `alert(1)` |
| `POST page=entity&func=toggle&id=abc` | 303 | | |
| `page=entity&func=default` | 200 | `Neplatné id poznámky.` | |
| `POST page=entity&func=add` | 303 | | |
| `page=entity&func=default` | 200 | `Vyplň text poznámky.` | |
| `POST page=entity&func=toggle&id=abc&ajax_request=1` | 400 | | |
| `POST page=entity&func=toggle&id=99` | 303 | | |
| `page=entity&func=default` | 200 | `Taková poznámka neexistuje nebo není tvoje.` | |
| `page=default&func=setlanguage&lang=EN` | 200 | `<html lang="en"` | |
| `page=entity&func=default` | 200 | `Database: entities</h1>` `My notes` `Druha</span>` `Done</button>` | `Moje poznámky` |
| `page=entity&func=default` nový návštěvník | 200 | `Zatím nemáš žádnou poznámku.` | `Druha</span>` `name="id" value="2"` |
| `POST page=entity&func=toggle&id=2` | 303 | | |
| `page=entity&func=default` | 200 | `Taková poznámka neexistuje nebo není tvoje.` `Zatím nemáš žádnou poznámku.` | `Druha</span>` |
| `POST page=entity&func=remove&id=2` | 303 | | |
| `page=entity&func=default` | 200 | `Taková poznámka neexistuje nebo není tvoje.` `Zatím nemáš žádnou poznámku.` | `Poznámka smazána.` |

---

Další: [14 — Stránkovaná tabulka](14-strankovana-tabulka.md)
