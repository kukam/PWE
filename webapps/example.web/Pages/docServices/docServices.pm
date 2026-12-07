package Pages::docServices::docServices;

=head1 NAME

Pages::docServices::docServices - dokumentace: sluzby (injektor Service_X, vlastni sluzba webu, stav mezi requesty, validator sluzby)

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $DOC);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Ukazkova stranka dokumentace. Registrovane akce (?page=docServices&func=...):
      default - vykresli stranku
      topic   - overi parametr topic validatorem sluzby (Services::DocSource::is_topic)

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

    # doc:begin attributes
    $self->{'func'}->{'topic'}    = [];
    $self->{'error'}->{'topic'}   = "error";
    $self->{'defined'}->{'topic'} = {parameters => ['topic']};

    # validator s prefixem Services:: je metoda sluzby: Services::<Sluzba>::<metoda>
    $self->{'rules'}->{'topic'}->{'topic'} = [['Services::DocSource::is_topic', 'error_topic', 'parameter']];
    # doc:end attributes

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

    Vykresli stranku dokumentace.

=cut

sub default {
    my $self = shift;
    return $self->show();
}

=head2 B<[Private] show(%tmpl)>

    Spolecne vykresleni stranky (layout vzhledu + Pages/docServices/main.html). Sablone preda
    stav sluzby DocSource (stats); %tmpl jsou dalsi promenne sablony.

=cut

# doc:begin show
sub show {
    my ($self, %tmpl) = @_;

    $WEB->setIDP("docServices");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(
        html_main => "Pages/docServices/main.html",
        doc       => $DOC->getDoc("Pages/docServices/docServices.pm", "Pages/docServices/main.html", "Services/DocSource/DocSource.pm"),
        stats     => $DOC->getStats(),    # sluzba = objekt s metodami, stranka je jen vola
        %tmpl,
    );
    return;
}
# doc:end show

=head2 B<[Public] topic()>

    Engine akci zavola jen tehdy, kdyz parametr topic prosel validatorem sluzby.

=cut

# doc:begin topic
sub topic {
    my $self = shift;
    return $self->show(topic => $USER->getParam("topic", 0, ''));
}
# doc:end topic

=head2 B<[Public] error($error)>

    Chyby validace (pole klicu error_*): zobrazi je v messengeru; pri AJAX requestu vrati 400,
    jinak znovu vykresli stranku.

=cut

sub error {
    my ($self, $error) = @_;

    $WEB->setMessenger("Pages/docServices/msg.html", msg_error => $error);
    return 400 if ($USER->getParam("ajax_request", 0, undef));
    return $self->show();
}

1;
