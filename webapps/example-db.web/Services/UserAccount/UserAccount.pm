package Services::UserAccount::UserAccount;

=head1 NAME

Services::UserAccount::UserAccount - ucet a skupiny uzivatele webu example-db.web nad Services::Session

=cut

use strict;
our ($AUTOLOAD);

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $SESSION);

=head2 B<[Public] new($conf,$log,$validate,$dbi,$entities,$user,$web)>

    Sluzba uzivatelskeho uctu nad Services::Session (tabulka session v DB). V kazdem requestu
    nacte session, ucet a skupiny uzivatele. Do stranek se injektuje metodou
    Service_UserAccount a nahrazuje $USER (nezname metody deleguje na Session -> Libs::User).

    POZOR: ve vyvojovem rezimu (conf pwe.development = 1, vychozi 0) dostane KAZDY navstevnik
    skupinu 'admin' - zkratka pro vyvoj stranek s pravy, nez web dostane prihlaseni. V provozu
    musi byt pwe.development 0 (image webu ho ma zapecene). Skutecne prihlaseni doplnte do
    newRequest a zkratku pak odstrante.

=cut

sub new {
    my ($class, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI      = $dbi;
    $LOG      = $log;
    $USER     = $user;
    $WEB      = $web;
    $CONF     = $conf;
    $VALIDATE = $validate;
    $ENTITIES = $entities;

    my $self = {'session' => {}, 'account' => {}, 'group' => {}};

    bless $self, $class;
    return $self;
}

=head2 B<[Private] Service_Session($service)>

    Injektaz sluzby Session (vola loader).

=cut

sub Service_Session {
    my ($self, $input) = @_;
    $SESSION = $input;
}

=head2 B<[Public] newRequest()>

    Zacatek requestu (vola Libs::Services): nacte/zalozi session (Services::Session::newSession),
    vynuluje ucet a nastavi skupiny - jen ve vyvojovem rezimu (pwe.development = 1) admin,
    jinak zustava guest.

=cut

sub newRequest {
    my $self = shift;

    $self->{'session'} = $SESSION->newSession();
    $self->{'account'} = {};
    $self->{'group'}   = {};

    # TODO prihlaseni: podle hodnoty v session (napr. $SESSION->getValue('uid')) nacist ucet
    #      z vlastni entity a nastavit skupiny ($USER->addGroup('user')).
    #      Akce prihlaseni: jen POST ($self->{'method'}->{'login'} = ['POST']), formular s tokenem
    #      (INCLUDE templates/csrf.html) a po overeni hesla $USER->regenerateSid() - nove session id.
    #      Akce odhlaseni: take jen POST a v ni $USER->destroySession() (zahodi radek session i jeji id).

    # jen vyvojovy rezim: skupina admin pro vsechny (Libs::Config hodnotu cte prisne - 1/true/yes/on)
    if ($CONF->getValue("pwe", "development", 0)) {
        $self->{'group'}->{'admin'} = 1;
        $USER->deleteGroup('guest');
        $USER->addGroup('admin');
    }
}

=head2 B<[Public] setLanguage($lang)>

    Nastavi jazyk uzivatele do session (perzistentne) i do Libs::User pro aktualni request.

=cut

sub setLanguage {
    my ($self, $lang) = @_;
    $SESSION->setValue('lang', $lang);
    $USER->setLanguage($lang);
}

=head2 B<[Public] getSession()>

    Vraci hash dat session (sid, ipaddres, useragent, lang, expire, ...).

=cut

sub getSession {
    my $self = shift;
    return $self->{'session'};
}

=head2 B<[Public] getAccount()>

    Vraci hash dat uctu prihlaseneho uzivatele (prazdny, dokud neni implementovano prihlaseni).

=cut

sub getAccount {
    my $self = shift;
    return $self->{'account'};
}

=head2 B<[Public] getGroup()>

    Vraci hash skupin uzivatele podle teto sluzby (napr. { admin => 1 }).

=cut

sub getGroup {
    my $self = shift;
    return $self->{'group'};
}

=head2 B<[Public] flush()>

    Konec requestu: vynuluje session, ucet a skupiny v objektu (zapis session do DB dela
    Services::Session::flush).

=cut

sub flush {
    my $self = shift;
    $self->{'session'} = {};
    $self->{'account'} = {};
    $self->{'group'}   = {};
}

=head2 B<[Private] AUTOLOAD(...)>

    Nezname metody deleguje na Services::Session (a ta dale na Libs::User).

=cut

sub AUTOLOAD {
    my $self = shift;
    my $name = $AUTOLOAD;
    $name =~ s/.*://;
    return if ($name =~ /^DESTROY$/);
    return $SESSION->$name(@_);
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
    require Services::Session::Session;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Libs::Web;
    $SESSION  = new Services::Session::Session;
}

1;
