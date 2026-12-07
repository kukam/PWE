package Services::Accounts::Accounts;

=head1 NAME

Services::Accounts::Accounts - ukazkova sluzba nad entitou User (tabulka users)

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

=head2 B<[Public] new($conf,$log,$validate,$dbi,$entities,$user,$web)>

    Konstruktor sluzby (vola ho loader pri startu enginu). Stranky ji dostanou metodou
    Service_Accounts.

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

=head2 B<[Public] createAccount($fullname)>

    Zalozi uzivatele se jmenem $fullname (novy radek tabulky users). Vraci uid noveho uzivatele,
    pri chybe (prazdne nebo prilis dlouhe jmeno, chyba databaze) undef - zmena se vrati zpet.

=cut

sub createAccount {
    my ($self, $fullname) = @_;

    return undef unless (defined($fullname) and length($fullname));

    my $ACCOUNT = $ENTITIES->createEntityObject('User');
    $ACCOUNT->fullname($fullname);
    return $self->save($ACCOUNT);
}

=head2 B<[Public] setActive($uid,$active)>

    Nastavi uzivateli $uid stav $active ('t' = aktivni, 'f' = neaktivni). Vraci uid, pri chybe
    undef. Uzivatel musi existovat: neznamy $uid nic nezaklada (createEntityObject by pro
    neexistujici radek vratil prazdny objekt a flush() by ho vlozil jako novy).

=cut

sub setActive {
    my ($self, $uid, $active) = @_;

    return undef unless (defined($uid) and $uid =~ /\A[1-9][0-9]{0,9}\z/);
    return undef unless (defined($active) and $active =~ /\A[tf]\z/);

    my $ACCOUNT = $ENTITIES->createEntityObject('User', $uid);
    return undef unless ($ACCOUNT->hasPrimaryValue());
    $ACCOUNT->active($active);
    return $self->save($ACCOUNT);
}

=head2 B<[Private] save($entity)>

    Zapise entitu (flush) a potvrdi transakci; pri chybe ji zaloguje, vrati zmeny zpet a vraci
    undef, jinak hodnotu primarniho klice.

=cut

sub save {
    my ($self, $ACCOUNT) = @_;

    $ACCOUNT->flush();
    $ACCOUNT->logit();
    if ($ACCOUNT->error()) {
        $ACCOUNT->rollback();
        return undef;
    }
    $ACCOUNT->commit();
    return $ACCOUNT->getPrimaryValue();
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
