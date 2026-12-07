package Pages::docDao::docDao;

=head1 NAME

Pages::docDao::docDao - dokumentace: dotazy do databaze pres $DBI (vazane hodnoty, agregace, LIKE) a radek tabulky jako objekt DAO

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $DOC);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Ukazkova stranka dokumentace (jen cteni z tabulky doc_peaks). Registrovana akce
    (?page=docDao&func=...):
      default - vypis vrcholu podle parametru min (nejmensi vyska) a q (cast nazvu), souhrn
                podle pohori a detail vrcholu podle parametru id; pri chybe vstupu vola error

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
    $self->{'error'}->{'default'} = "error";

    # doc:begin rules
    # hodnoty, ktere jdou do dotazu, maji pravidla - a do dotazu se dostanou jen jako vazane hodnoty
    $self->{'rules'}->{'default'}->{'min'} = [['is_regx', 'error_min', 'parameter', qr/\A[0-9]{1,5}\z/]];
    $self->{'rules'}->{'default'}->{'q'}   = [['is_regx', 'error_q', 'parameter', qr/\A[^\x00-\x1f\x7f]{1,40}\z/]];
    $self->{'rules'}->{'default'}->{'id'}  = [['is_regx', 'error_id', 'parameter', qr/\A[1-9][0-9]{0,9}\z/]];
    # doc:end rules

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

=head2 B<[Private] Service_DocSource($service)>

    Injektaz sluzby DocSource (vola loader): seznam temat a useky zdrojoveho kodu pro sablony.

=cut

sub Service_DocSource {
    my ($self, $input) = @_;
    $DOC = $input;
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
    require Services::DocSource::DocSource;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Sites::Default::Default;
    $DOC      = new Services::DocSource::DocSource;
}

=head2 B<[Public] default()>

    Vykresli stranku podle parametru min, q a id (vsechny nepovinne, zkontrolovane pravidly).

=cut

# doc:begin default
sub default {
    my $self = shift;

    my $id = $USER->getParam("id", 0, undef);

    return $self->show(
        min  => $USER->getParam("min", 0, 8000),
        q    => $USER->getParam("q",   0, ''),
        id   => $id,
        peak => (defined($id) ? $self->getPeak($id) : undef),
    );
}
# doc:end default

=head2 B<[Private] show(%tmpl)>

    Spolecne vykresleni stranky (layout vzhledu + Pages/docDao/main.html): podle hodnot min a q
    z %tmpl (vychozi 8000 a prazdny retezec) nacte vrcholy, prida souhrn podle pohori.

=cut

sub show {
    my ($self, %tmpl) = @_;

    $tmpl{'min'} = 8000 unless (defined($tmpl{'min'}));
    $tmpl{'q'}   = ''   unless (defined($tmpl{'q'}));

    $WEB->setIDP("docDao");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(
        html_main => "Pages/docDao/main.html",
        doc       => $DOC->getDoc("Pages/docDao/docDao.pm", "Pages/docDao/main.html"),
        peaks     => $self->getPeaks($tmpl{'min'}, $tmpl{'q'}),
        ranges    => $self->getRanges(),
        %tmpl,
    );
    return;
}

=head2 B<[Private] getPeaks($min,$q)>

    Vraci pole vrcholu (hashe id, name, range_name, height, first_ascent) s vyskou alespon $min,
    jejichz nazev obsahuje $q (prazdne $q = vsechny), od nejvyssiho.

=cut

# doc:begin select
sub getPeaks {
    my ($self, $min, $q) = @_;

    # Dotaz se pise bez uvodniho slova SELECT. Text dotazu se sklada jen z pevnych retezcu;
    # hodnoty z requestu jdou do pole vazanych hodnot (zastupny znak ?), nikdy do textu.
    my $query = "id, name, range_name, height, first_ascent FROM doc_peaks WHERE height >= ?";
    my @bind  = ($min);

    if (length($q)) {

        # LIKE: znaky % a _ z hledaneho textu maji byt obycejne znaky, proto dostanou unikovy znak
        (my $like = lc($q)) =~ s/([!%_])/!$1/g;
        $query .= " AND LOWER(name) LIKE ? ESCAPE '!'";
        push(@bind, "%$like%");
    }
    $query .= " ORDER BY height DESC";

    my $SQL = $DBI->select("db1", $query, \@bind);    # vraci DBI statement handle
    my @peaks;
    while (my $row = $SQL->fetchrow_hashref()) {
        push(@peaks, $row);
    }
    $SQL->finish();

    return \@peaks;
}
# doc:end select

=head2 B<[Private] getRanges()>

    Vraci souhrn podle pohori: pole hashu range_name, peaks (pocet vrcholu), highest (nejvyssi
    vyska) a first (rok prvniho vystupu v pohori).

=cut

# doc:begin aggregate
sub getRanges {
    my $self = shift;

    my $SQL = $DBI->select("db1", "range_name, COUNT(*) AS peaks, MAX(height) AS highest, MIN(first_ascent) AS first FROM doc_peaks GROUP BY range_name ORDER BY range_name", []);
    my @ranges;
    while (my $row = $SQL->fetchrow_hashref()) {
        push(@ranges, $row);
    }
    $SQL->finish();

    # chyba posledniho dotazu: $DBI->error("db1"), text pro log $DBI->getErrorMsg("db1")
    $LOG->error("docDao: " . $DBI->getErrorMsg("db1")) if ($DBI->error("db1"));

    return \@ranges;
}
# doc:end aggregate

=head2 B<[Private] getPeak($id)>

    Vraci hash sloupcu vrcholu s primarnim klicem $id nacteneho jako objekt DAO; undef, kdyz
    takovy radek neni.

=cut

# doc:begin dao
sub getPeak {
    my ($self, $id) = @_;

    # objekt DAO = jeden radek tabulky nacteny podle primarniho klice; sloupce jsou jeho metody
    my $PEAK = $DBI->getDAO("db1", "doc_peaks", $id);
    return undef unless ($PEAK->hasPrimaryValue());    # radek s timto id neexistuje

    return {
        id           => $PEAK->getPrimaryValue(),
        name         => $PEAK->name(),
        range_name   => $PEAK->range_name(),
        height       => $PEAK->height(),
        first_ascent => $PEAK->first_ascent(),
    };
}
# doc:end dao

=head2 B<[Public] error($error)>

    Chyby validace (pole klicu error_*): zobrazi je v messengeru; pri AJAX requestu vrati 400,
    jinak vykresli stranku s vychozim filtrem (neplatne hodnoty se do dotazu nedostanou).

=cut

sub error {
    my ($self, $error) = @_;

    $WEB->setMessenger("Pages/docDao/msg.html", msg_error => $error);
    return 400 if ($USER->getParam("ajax_request", 0, undef));
    return $self->show();
}

1;
