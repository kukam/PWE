package Services::UserAccount::UserAccount;

=head1 NAME

Services::UserAccount::UserAccount - ucet a skupiny uzivatele webu example.web (varianta bez databaze)

=cut

use strict;
our ($AUTOLOAD);

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

=head2 B<[Public] new($conf,$log,$validate,$dbi,$entities,$user,$web)>

    Sluzba uzivatelskeho uctu. Web bez databaze nema session v DB, stav uzivatele drzi
    Libs::User (opts soubor). Do stranek se injektuje metodou Service_UserAccount a nahrazuje
    $USER (nezname metody deleguje na Libs::User).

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

    my $self = {'account' => {}, 'group' => {}};

    bless $self, $class;
    return $self;
}

=head2 B<[Public] newRequest()>

    Zacatek requestu (vola Libs::Services). Nastavi skupiny uzivatele: jen ve vyvojovem rezimu
    (pwe.development = 1) admin, jinak zustava vychozi guest.

=cut

sub newRequest {
    my $self = shift;

    $self->{'account'} = {};
    $self->{'group'}   = {};

    # TODO prihlaseni: podle opts ($USER->getOpts) nacist ucet a skupiny uzivatele ($USER->addGroup).
    #      Akce prihlaseni: jen POST ($self->{'method'}->{'login'} = ['POST']), formular s tokenem
    #      (INCLUDE templates/csrf.html) a po overeni hesla $USER->regenerateSid() - nove session id.
    #      Akce odhlaseni: take jen POST a v ni $USER->destroySession() (zahodi stav session i jeji id).

    # jen vyvojovy rezim: skupina admin pro vsechny (Libs::Config hodnotu cte prisne - 1/true/yes/on)
    if ($CONF->getValue("pwe", "development", 0)) {
        $self->{'group'}->{'admin'} = 1;
        $USER->deleteGroup('guest');
        $USER->addGroup('admin');
    }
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

    Konec requestu: vynuluje ucet a skupiny v objektu.

=cut

sub flush {
    my $self = shift;
    $self->{'account'} = {};
    $self->{'group'}   = {};
}

=head2 B<[Private] AUTOLOAD(...)>

    Nezname metody deleguje na Libs::User (getParam, getSid, setLanguage, ...).

=cut

sub AUTOLOAD {
    my $self = shift;
    my $name = $AUTOLOAD;
    $name =~ s/.*://;
    return if ($name =~ /^DESTROY$/);
    return $USER->$name(@_);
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

1;
