package Services::DocNotes::DocNotes;

=head1 NAME

Services::DocNotes::DocNotes - poznamky navstevnika nad entitou DocNote (ukazka stranky dokumentace docEntity)

=head1 POPIS

    Ukazka sluzby, ktera zapisuje do databaze. Stranku muze otevrit kdokoli bez prihlaseni, proto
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
    Service_DocNotes.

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

# doc:begin owner
sub owner {
    my $self = shift;
    return Digest::SHA::sha256_hex($USER->getSid());
}
# doc:end owner

=head2 B<[Public] list()>

    Vraci pole poznamek aktualniho navstevnika (hashe id, title, done, created_at) od nejstarsi.

=cut

# doc:begin list
sub list {
    my $self = shift;

    my $SQL = $DBI->select("db1", "id, title, done, created_at FROM doc_notes WHERE owner = ? ORDER BY id", [$self->owner()]);
    my @notes;
    while (my $row = $SQL->fetchrow_hashref()) {
        push(@notes, $row);
    }
    $SQL->finish();
    return \@notes;
}
# doc:end list

=head2 B<[Public] add($title)>

    Prida poznamku aktualniho navstevnika. Vraci id nove poznamky; undef, kdyz je vycerpan limit
    poctu poznamek nebo zapis skoncil chybou (zmena se vrati zpet).

=cut

# doc:begin add
sub add {
    my ($self, $title) = @_;

    return undef unless (defined($title) and length($title));

    # meze zapisu: stranka je verejna, tabulka nesmi rust bez omezeni
    $self->purge();
    my ($total, $own) = $self->count();
    return undef if ($own >= $MAX_OWNER or $total >= $MAX_TOTAL);

    # novy objekt entity = prazdny radek; settery sloupcu hodnotu zkontroluji podle typu sloupce
    my $NOTE = $ENTITIES->createEntityObject('DocNote');
    $NOTE->owner($self->owner());
    $NOTE->title($title);
    $NOTE->created_at(time());
    return $self->save($NOTE);
}
# doc:end add

=head2 B<[Public] toggle($id)>

    Prepne stav hotovo/nehotovo poznamky $id aktualniho navstevnika. Vraci id; undef, kdyz
    poznamka neexistuje nebo patri nekomu jinemu.

=cut

# doc:begin toggle
sub toggle {
    my ($self, $id) = @_;

    my $NOTE = $self->load($id) or return undef;
    $NOTE->done($NOTE->done() ? 0 : 1);
    return $self->save($NOTE);
}
# doc:end toggle

=head2 B<[Public] remove($id)>

    Smaze poznamku $id aktualniho navstevnika. Vraci 1; undef, kdyz poznamka neexistuje, patri
    nekomu jinemu nebo smazani skoncilo chybou.

=cut

# doc:begin remove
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
# doc:end remove

=head2 B<[Private] load($id)>

    Nacte poznamku $id aktualniho navstevnika jako objekt entity; undef, kdyz takova neni.
    Podminka na vlastnika je soucasti dotazu - cizi poznamku nejde nacist, i kdyz nekdo jeji id uhodne.

=cut

# doc:begin load
sub load {
    my ($self, $id) = @_;

    return undef unless (defined($id) and $id =~ /\A[1-9][0-9]{0,9}\z/);

    my $NOTE = $ENTITIES->createEntityObject('DocNote', {where => "id = ? AND owner = ?", conds => [$id, $self->owner()]});

    # objekt bez nacteneho radku je prazdny - flush() by ho vlozil jako novy radek
    return undef unless ($NOTE and $NOTE->hasPrimaryValue());
    return $NOTE;
}
# doc:end load

=head2 B<[Private] save($entity)>

    Zapise entitu (flush) a potvrdi transakci; pri chybe ji zaloguje, vrati zmeny zpet a vraci
    undef, jinak hodnotu primarniho klice.

=cut

# doc:begin save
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
# doc:end save

=head2 B<[Private] count()>

    Vraci dvojici (pocet vsech poznamek v tabulce, pocet poznamek aktualniho navstevnika).

=cut

sub count {
    my $self = shift;

    my $SQL = $DBI->select("db1", "COUNT(*), SUM(CASE WHEN owner = ? THEN 1 ELSE 0 END) FROM doc_notes", [$self->owner()]);
    my ($total, $own) = $SQL->fetchrow_array();
    $SQL->finish();
    return (($total || 0), ($own || 0));
}

=head2 B<[Private] purge()>

    Smaze poznamky starsi nez 24 hodin (vsech navstevniku) a zmenu potvrdi.

=cut

# doc:begin purge
sub purge {
    my $self = shift;

    $DBI->delete("db1", "FROM doc_notes WHERE created_at < ?", [time() - $EXPIRE]);
    if ($DBI->error("db1")) {
        $DBI->rollback("db1");
        return;
    }
    $DBI->commit("db1");
    return;
}
# doc:end purge

1;
