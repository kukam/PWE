package Entities::Identity::Identity;

=head1 NAME

Entities::Identity::Identity - ucet propojeny s prihlasovaci sluzbou (tabulka account_identity)

=cut

use strict;
use base qw(Entities::Entity);

my ($CONF, $LOG, $VALIDATE, $DBI, $USER, $WEB);

=head2 B<[Public] new($conf,$log,$validate,$dbi,$user,$web,$opts)>

    Entita nad tabulkou account_identity (db1). Sloupce: id, uid (ucet, tabulka account), provider
    (klic sluzby: google, facebook, ...), subject (nemenne id uzivatele u sluzby), last_login (UTC),
    updated, created. Dvojice provider + subject i uid + provider jsou jedinecne.

=cut

sub new {
    my ($class, $conf, $log, $validate, $dbi, $user, $web, $opts) = @_;

    $DBI      = $dbi;
    $LOG      = $log;
    $CONF     = $conf;
    $USER     = $user;
    $WEB      = $web;
    $VALIDATE = $validate;

    my $self = new Entities::Entity($CONF, $LOG, $VALIDATE, $DBI, $USER, $WEB, "db1", "account_identity", $opts);

    bless $self, $class;
    return $self;
}

=head2 B<[Private] KOMODO()>

    Mrtvy kod pro IDE, aby umelo doplnit typy globalnich promennych. Nikdy se nevola.

=cut

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
    require Libs::Config;
    require Libs::Log;
    require Libs::Validate;
    require Libs::MyDBI;
    require Libs::User;
    require Libs::Web;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $USER     = new Libs::User;
    $WEB      = new Libs::Web;
}

1;
