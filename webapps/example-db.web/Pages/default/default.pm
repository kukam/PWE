package Pages::default::default;

=head1 NAME

Pages::default::default - uvodni stranka webu example-db.web

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Uvodni stranka webu. Registrovane akce (?page=default&func=...):
      default     - vykresli Pages/default/main.html
      setlanguage - prepne jazyk podle parametru lang (pravidlo is_language), pri chybe vola error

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

    $self->{'func'}->{'default'}     = [];
    $self->{'func'}->{'setlanguage'} = [];

    $self->{'rules'}->{'setlanguage'}->{'lang'} = [['is_language', 'error_language', 'parameter']];
    $self->{'error'}->{'setlanguage'} = "error";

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

=head2 B<[Private] Service_UserAccount($service)>

    Injektaz sluzby UserAccount - nahradi $USER objektem se stejnym API jako Libs::User,
    rozsirenym o ucet a skupiny uzivatele.

=cut

sub Service_UserAccount {
    my ($self, $input) = @_;
    $USER = $input;
}

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
    require Libs::Config;
    require Libs::Log;
    require Libs::Validate;
    require Libs::MyDBI;
    require Libs::Entities;
    require Services::UserAccount::UserAccount;
    require Sites::Default::Default;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Services::UserAccount::UserAccount;
    $WEB      = new Sites::Default::Default;
}

=head2 B<[Public] default()>

    Vykresli uvodni stranku (layout vzhledu + Pages/default/main.html).

=cut

sub default {
    my $self = shift;

    $WEB->setIDP("default");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(html_main => "Pages/default/main.html");
    return;
}

=head2 B<[Public] setlanguage()>

    Nastavi jazyk uzivatele podle parametru lang a znovu vykresli uvodni stranku.

=cut

sub setlanguage {
    my $self = shift;

    my $default = $CONF->getValue("http", "languages", ["CZE"])->[0];
    $USER->setLanguage($USER->getParam("lang", 0, $default));
    return $self->default();
}

=head2 B<[Public] error($error)>

    Chyby validace (pole klicu error_*): zobrazi je v messengeru; pri AJAX requestu vrati 400,
    jinak znovu vykresli stranku.

=cut

sub error {
    my ($self, $error) = @_;

    $WEB->setMessenger("Pages/default/msg.html", msg_error => $error);
    return 400 if ($USER->getParam("ajax_request", 0, undef));
    return $self->default();
}

1;
