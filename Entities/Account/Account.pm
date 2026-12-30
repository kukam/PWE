package Entities::Account::Account;

=head1 NAME

Entities::Account::Account - entita tabulky account (ucty uzivatelu, Services::Accounts)

=cut

=head1 DB

    Casy email_verified, token_expire a last_login zapisuje Services::Accounts v UTC
    (YYYY-MM-DD HH:MM:SS). Sloupec uid tabulky session nese prihlaseny ucet.

    /* POSTGRES */
    CREATE TABLE account (
        uid             SERIAL                      NOT NULL    PRIMARY KEY,
        email           VARCHAR(254)                NOT NULL,
        password_hash   VARCHAR(255)                NULL,
        name            VARCHAR(120)                NULL,
        groups          VARCHAR(255)                NULL,
        active          BOOLEAN                     NOT NULL    DEFAULT TRUE,
        email_verified  TIMESTAMP                   NULL,
        token_hash      CHAR(64)                    NULL,
        token_type      VARCHAR(16)                 NULL,
        token_expire    TIMESTAMP                   NULL,
        lang            VARCHAR(32)                 NULL,
        last_login      TIMESTAMP                   NULL,
        updated         TIMESTAMP WITH TIME ZONE    NULL,
        created         TIMESTAMP WITH TIME ZONE    NOT NULL    DEFAULT NOW(),
        CONSTRAINT account_email_key UNIQUE (email)
    );
    CREATE INDEX account_token_hash_idx ON account (token_hash);
    ALTER TABLE session ADD COLUMN uid INT NULL;
    CREATE INDEX session_uid_idx ON session (uid);

    /* MySQL, MariaDB */
    CREATE TABLE IF NOT EXISTS `account` (
        `uid`             INT UNSIGNED    NOT NULL AUTO_INCREMENT,
        `email`           VARCHAR(254)    NOT NULL,
        `password_hash`   VARCHAR(255)    DEFAULT NULL,
        `name`            VARCHAR(120)    DEFAULT NULL,
        `groups`          VARCHAR(255)    DEFAULT NULL,
        `active`          TINYINT(1)      NOT NULL DEFAULT 1,
        `email_verified`  DATETIME        DEFAULT NULL,
        `token_hash`      CHAR(64)        DEFAULT NULL,
        `token_type`      VARCHAR(16)     DEFAULT NULL,
        `token_expire`    DATETIME        DEFAULT NULL,
        `lang`            VARCHAR(32)     DEFAULT NULL,
        `last_login`      DATETIME        DEFAULT NULL,
        `updated`         TIMESTAMP       NULL DEFAULT NULL ON UPDATE CURRENT_TIMESTAMP,
        `created`         TIMESTAMP       NOT NULL DEFAULT CURRENT_TIMESTAMP,
        PRIMARY KEY (`uid`),
        UNIQUE KEY `email` (`email`),
        KEY `token_hash` (`token_hash`)
    ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb3 COLLATE=utf8mb3_czech_ci;
    ALTER TABLE `session` ADD COLUMN `uid` INT UNSIGNED NULL DEFAULT NULL, ADD KEY `uid` (`uid`);

=cut

use strict;
use base qw(Entities::Entity);

my ($CONF, $LOG, $VALIDATE, $DBI, $USER, $WEB);

=head2 B<[Public] new($conf,$log,$validate,$dbi,$user,$web,$opts)>

    Entita tabulky 'account' (db1) - ucet uzivatele: e-mail (prihlasovaci jmeno), hash hesla,
    jmeno, skupiny, stav a otisk jednorazoveho odkazu z e-mailu. Pouziva Services::Accounts.

=cut

sub new {
    my ($class, $conf, $log, $validate, $dbi, $user, $web, $opts) = @_;

    $DBI      = $dbi;
    $LOG      = $log;
    $CONF     = $conf;
    $USER     = $user;
    $WEB      = $web;
    $VALIDATE = $validate;

    my $self = new Entities::Entity($CONF, $LOG, $VALIDATE, $DBI, $USER, $WEB, "db1", "account", $opts);

    bless $self, $class;
    return $self;
}

=head2 B<[Public] email([$address])>

    Getter/setter e-mailu. Pri zapisu odstrani okrajove mezery a prevede adresu na mala pismena
    (ucet se hleda podle presne shody). Neplatna adresa zapise chybu do errorlistu a setter
    vrati undef.

=cut

sub email {
    my $self = shift;
    return $self->SUPER::email() unless (@_);

    my $value = $_[0];
    if (defined($value) and !ref($value)) {
        $value =~ s/\A\s+//;
        $value =~ s/\s+\z//;
        $value = lc($value);
    }

    unless (defined($VALIDATE->is_email($value))) {
        $self->SUPER::setErrorList("Invalid write data : e-mail address, table:account, column_name:email");
        return undef;
    }

    return $self->SUPER::email($value);
}

=head2 B<[Public] groups([$groups])>

    Getter/setter skupin uctu. Pri zapisu prijima seznam oddeleny carkou nebo odkaz na pole
    a uklada seznam oddeleny carkou bez mezer a opakovani. Nazev skupiny smi obsahovat jen
    pismena, cislice a podtrzitko; jiny zapise chybu do errorlistu a setter vrati undef.

=cut

sub groups {
    my $self = shift;
    return $self->SUPER::groups() unless (@_);

    my $value = $_[0];
    my @names = ((ref($value) eq 'ARRAY') ? @{$value} : split(/,/, (defined($value) and !ref($value)) ? $value : ''));

    my (@list, %seen);
    foreach my $name (@names) {
        $name = '' unless (defined($name) and !ref($name));
        $name =~ s/\A\s+//;
        $name =~ s/\s+\z//;
        next unless (length($name));
        unless ($name =~ /\A[A-Za-z0-9_]{1,64}\z/) {
            $self->SUPER::setErrorList("Invalid write data : group name, table:account, column_name:groups");
            return undef;
        }
        push(@list, $name) unless ($seen{$name}++);
    }

    return $self->SUPER::groups(join(',', @list));
}

=head2 B<[Private] KOMODO()>

    Mrtvy kod pro IDE (Komodo/VS Code), aby umelo doplnit typy globalnich promennych.
    Nikdy se nevola - prvni prikaz je return.

=cut

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
    require Libs::Config;
    require Libs::Log;
    require Libs::Validate;
    require Libs::MyDBI;
    require Libs::User;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $USER     = new Libs::User;
}

1;
