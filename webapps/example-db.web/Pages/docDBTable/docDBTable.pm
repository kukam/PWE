package Pages::docDBTable::docDBTable;

=head1 NAME

Pages::docDBTable::docDBTable - dokumentace: sluzba DBTable - strankovana tabulka z dotazu, razeni podle povolenych sloupcu, AJAX

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $DOC, $TABLE);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Ukazkova stranka dokumentace (jen cteni z tabulky doc_peaks). Registrovana akce
    (?page=docDBTable&func=...):
      default - strankovana a razena tabulka vrcholu (Services::DBTable), filtr podle parametru
                min; pri AJAX requestu vraci jen tabulku. Pri chybe vstupu vola error.

    Sluzba si nic neuklada: stranu, razeni i filtr nese adresa requestu.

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
    # Parametry, kterymi odkazy tabulky ridi sluzbu DBTable (razeni a strankovani): jen hodnoty,
    # ktere tabulka sama nabizi. Meze hlida i sluzba; pravidla navic odmitnou request s jinou hodnotou.
    # tableid = id tabulky v odkazech, tedy jeji nazev (volba name).
    $self->{'rules'}->{'default'}->{'tableid'}     = [['is_regx', 'error_table', 'parameter', qr/\Adoc-peaks\z/]];
    $self->{'rules'}->{'default'}->{'gopage'}      = [['is_regx', 'error_table', 'parameter', qr/\A[1-9][0-9]{0,5}\z/]];
    $self->{'rules'}->{'default'}->{'maxrow'}      = [['is_regx', 'error_table', 'parameter', qr/\A(?:[1-9]|[1-4][0-9]|50)\z/]];
    $self->{'rules'}->{'default'}->{'nlimit'}      = [['is_regx', 'error_table', 'parameter', qr/\A(?:[1-9]|[1-4][0-9]|50)\z/]];
    $self->{'rules'}->{'default'}->{'ordercolumn'} = [['is_regx', 'error_table', 'parameter', qr/\A(?:name|range_name|height|first_ascent)\z/]];
    $self->{'rules'}->{'default'}->{'orderby'}     = [['is_regx', 'error_table', 'parameter', qr/\A(?:ASC|DESC)\z/]];

    # vlastni filtr stranky (odkazy tabulky ho nesou dal - volba appendurl)
    $self->{'rules'}->{'default'}->{'min'} = [['is_enum', 'error_min', 'parameter', 8000, 8100, 8500]];
    # doc:end rules

    bless $self, $class;
    return $self;
}

=head2 B<[Private] Site_Default($site)>

    Injektaz vzhledu Sites::Default (vola loader) - $WEB je od te chvile vzhled webu.

=cut

# doc:begin siteInjector
sub Site_Default {
    my ($self, $input) = @_;
    $WEB = $input;
}
# doc:end siteInjector

=head2 B<[Private] Service_DocSource($service)>

    Injektaz sluzby DocSource (vola loader): seznam temat a useky zdrojoveho kodu pro sablony.

=cut

# doc:begin injectDocSource
sub Service_DocSource {
    my ($self, $input) = @_;
    $DOC = $input;
}
# doc:end injectDocSource

=head2 B<[Private] Service_DBTable($service)>

    Injektaz sluzby DBTable z enginu (vola loader): strankovana a razena tabulka z dotazu.

=cut

# doc:begin injectDBTable
sub Service_DBTable {
    my ($self, $input) = @_;
    $TABLE = $input;
}
# doc:end injectDBTable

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
    require Services::DBTable::DBTable;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Sites::Default::Default;
    $DOC      = new Services::DocSource::DocSource;
    $TABLE    = new Services::DBTable::DBTable;
}

=head2 B<[Public] default()>

    Sestavi tabulku vrcholu (genTable) a vykresli stranku; pri AJAX requestu (odkazy razeni
    a strankovani) vrati jen sablonu tabulky.

=cut

# doc:begin default
sub default {
    my $self = shift;

    my $min = $USER->getParam("min", 0, undef);    # filtr (overeny pravidlem is_enum)

    # Sluzba si nic neuklada: dotaz a hodnoty dostava pri kazdem volani, stranu a razeni cte
    # z adresy (odkazy tabulky je posilaji cele). Filtr proto musi byt v odkazech take - appendurl.
    my $table = $TABLE->genTable(
        name         => 'doc-peaks',                                    # nazev = id tabulky v odkazech (tableid)
        page         => 'docDBTable',
        func         => 'default',
        tmpl         => "Pages/docDBTable/table.html",
        query        => "id, name, range_name, height, first_ascent FROM doc_peaks WHERE height >= ?",
        conditions   => [defined($min) ? $min : 8000],                 # vazane hodnoty dotazu
        appendurl    => (defined($min) ? "min=$min" : ""),            # filtr v odkazech razeni a strankovani
        ordercolumn  => "height",
        ordercolumns => [qw(name range_name height first_ascent)],    # podle ceho smi navstevnik radit
        orderby      => "DESC",
        maxrow       => 5,
    );

    $WEB->setIDP("docDBTable");
    if ($USER->getParam("ajax_request", 0, undef)) {

        # odkazy razeni a strankovani: prekresli se jen element tabulky
        $WEB->printHttpHeader(type => 'ajax');
        $WEB->printAjaxLayout(ajax_id => [$table->{'name'}], ajax_tmpl => [$table->{'tmpl'}], ajax_data => {table => $table});
        return;
    }

    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(
        html_main => "Pages/docDBTable/main.html",
        doc       => $DOC->getDoc("Pages/docDBTable/docDBTable.pm", "Pages/docDBTable/main.html", "Pages/docDBTable/table.html"),
        table     => $table,
    );
    return;
}
# doc:end default

=head2 B<[Public] error($error)>

    Chyby validace (pole klicu error_*): ulozi je do messengeru a vraci 400 - s neplatnymi
    parametry tabulky se dotaz neprovadi.

=cut

# doc:begin error
sub error {
    my ($self, $error) = @_;

    $WEB->setMessenger("Pages/docDBTable/msg.html", msg_error => $error);
    return 400;
}
# doc:end error

1;
