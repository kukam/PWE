package Entities::DocNote::DocNote;

=head1 NAME

Entities::DocNote::DocNote - entita nad tabulkou doc_notes (ukazka stranky dokumentace docEntity)

=cut

use strict;
use base qw(Entities::Entity);

my ($CONF, $LOG, $VALIDATE, $DBI, $USER, $WEB);

=head2 B<[Public] new($conf,$log,$validate,$dbi,$user,$web,$opts)>

    Konstruktor entity (vola ho Libs::Entities: jednou pri startu enginu a pri kazdem
    createEntityObject). Sloupce tabulky doc_notes (id, owner, title, done, created_at) jsou
    metody objektu - getter i setter; setter hodnotu zkontroluje podle typu sloupce, zapis
    provede flush(). $opts = hodnota primarniho klice (nacte radek), nebo hash voleb DAO
    ({where => "...", conds => [...]}).

=cut

# doc:begin entity
sub new {
    my ($class, $conf, $log, $validate, $dbi, $user, $web, $opts) = @_;

    $DBI      = $dbi;
    $LOG      = $log;
    $CONF     = $conf;
    $USER     = $user;
    $WEB      = $web;
    $VALIDATE = $validate;

    # zakladni trida vytvori objekt radku tabulky doc_notes v databazi db1 (conf dbi.db1)
    my $self = new Entities::Entity($CONF, $LOG, $VALIDATE, $DBI, $USER, $WEB, "db1", "doc_notes", $opts);

    bless $self, $class;
    return $self;
}
# doc:end entity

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
