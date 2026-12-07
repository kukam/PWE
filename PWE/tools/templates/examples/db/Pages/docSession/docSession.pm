package Pages::docSession::docSession;

=head1 NAME

Pages::docSession::docSession - dokumentace: session v databazi (Services::Session) - hodnoty session, nove id session, zruseni session

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $DOC, $SESSION);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Ukazkova stranka dokumentace. Registrovane akce (?page=docSession&func=...), krome default
    jen POST:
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

    # doc:begin attributes
    foreach my $func (qw(regenerate destroy)) {
        $self->{'func'}->{$func}   = [];
        $self->{'method'}->{$func} = ['POST'];    # zmena session = jen POST (s tokenem proti CSRF)
    }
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

=head2 B<[Private] Service_Session($service)>

    Injektaz sluzby Session z enginu (vola loader): session navstevnika v tabulce session.

=cut

# doc:begin injectSession
sub Service_Session {
    my ($self, $input) = @_;
    $SESSION = $input;
}
# doc:end injectSession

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
    require Services::Session::Session;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Sites::Default::Default;
    $DOC      = new Services::DocSource::DocSource;
    $SESSION  = new Services::Session::Session;
}

=head2 B<[Public] default()>

    Vykresli stranku s hodnotami session aktualniho navstevnika. Id session se vypisuje jen
    zkracene - cele id je prihlasovaci udaj (cookie session je HttpOnly prave proto, aby se
    k nemu nedostal JavaScript stranky).

=cut

# doc:begin default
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

    $WEB->setIDP("docSession");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(
        html_main => "Pages/docSession/main.html",
        doc       => $DOC->getDoc("Pages/docSession/docSession.pm", "Pages/docSession/main.html"),
        session   => \%session,
    );
    return;
}
# doc:end default

=head2 B<[Public] regenerate()>

    Vymeni id session (ochrana proti podstrcenemu id - vola se po uspesnem prihlaseni): data
    session zustavaji, stare id i jeho token proti CSRF prestavaji platit.

=cut

# doc:begin regenerate
sub regenerate {
    my $self = shift;

    $SESSION->regenerateSid();    # novy radek session pod novym id, novou cookie posle hlavicka odpovedi

    $WEB->setMessenger("Pages/docSession/msg.html", msg_allright => ['ok_regenerated']);
    $WEB->redirect($WEB->url(page => 'docSession', func => 'default'));
    return;
}
# doc:end regenerate

=head2 B<[Public] destroy()>

    Zrusi session (vola se pri odhlaseni): smaze jeji radek a zalozi novou prazdnou session
    pod novym id.

=cut

# doc:begin destroy
sub destroy {
    my $self = shift;

    $SESSION->destroySession();

    # zprava uz patri nove session
    $WEB->setMessenger("Pages/docSession/msg.html", msg_allright => ['ok_destroyed']);
    $WEB->redirect($WEB->url(page => 'docSession', func => 'default'));
    return;
}
# doc:end destroy

1;
