package Pages::docs::docs;

=head1 NAME

Pages::docs::docs - rozcestnik dokumentace pro vyvojare (ukazkove stranky Pages/doc*)

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $DOC);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Rozcestnik dokumentace. Registrovana akce (?page=docs&func=...):
      default - seznam temat (stranky doc*, ktere web ma) a dalsich ukazkovych stranek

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

    Vykresli rozcestnik: temata dokumentace, dalsi ukazkove stranky a ukazku, jak stranky
    dokumentace zobrazuji zdrojovy kod (sluzba DocSource).

=cut

# doc:begin default
sub default {
    my $self = shift;

    $WEB->setIDP("docs");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(
        html_main => "Pages/docs/main.html",
        examples  => $DOC->getExamples(),

        # useky kodu k zobrazeni: cesty jsou pevne retezce, nikdy hodnota z requestu
        doc => $DOC->getDoc("Pages/docs/docs.pm", "Pages/docs/main.html", "Services/DocSource/DocSource.pm", "Services/DocSource/source.html"),
    );
    return;
}
# doc:end default

1;
