package Entities::MailQueue::MailQueue;

=head1 NAME

Entities::MailQueue::MailQueue - entita tabulky mailqueue (fronta e-mailu, Services::Email)

=cut

use MIME::Base64;

=head1 DB

    /* POSTGRES */
    CREATE TABLE mailqueue (
        mid 		    SERIAL 				        NOT NULL        PRIMARY KEY,
        mailfrom	    VARCHAR(256)	            NOT NULL,
        mailto		    TEXT			            NOT NULL,
        cc		        TEXT			            NULL,
        bcc		        TEXT			            NULL,
        replyto		    VARCHAR(256)	            NULL,
        returnpath	    VARCHAR(256)	            NULL,
        errorto	        VARCHAR(256)	            NULL,
        subject	        TEXT			            NOT NULL,
        text		    TEXT			            NOT NULL,
        textalt		    TEXT			            NULL,
        attachment      BYTEA                       NULL,
        sendstatus	    VARCHAR(1)		            NOT NULL        DEFAULT 'N',
        started	        TIMESTAMP WITH TIME ZONE 	NOT NULL        DEFAULT NOW(),
        updated         TIMESTAMP WITH TIME ZONE 	NULL,
        created         TIMESTAMP WITH TIME ZONE	NOT NULL 	    DEFAULT NOW()
    );

    /* MYSQL */
    CREATE TABLE IF NOT EXISTS `mailqueue` (
        mid 		    INT(8) 				    UNSIGNED NOT NULL auto_increment,
        mailfrom	    VARCHAR(256)	        NOT NULL,
        mailto		    TEXT			        NOT NULL,
        cc		        TEXT			        DEFAULT NULL,
        bcc		        TEXT			        DEFAULT NULL,
        replyto		    TEXT			        DEFAULT NULL,
        returnpath	    VARCHAR(256)	        DEFAULT NULL,
        errorto	        VARCHAR(256)	        DEFAULT NULL,
        subject	        TEXT			        NOT NULL,
        text		    TEXT			        NOT NULL,
        textalt		    TEXT			        DEFAULT NULL,
        attachment      MEDIUMBLOB              DEFAULT NULL,
        sendstatus	    ENUM('Y','N','E')		NOT NULL            DEFAULT 'N',
        started	        DATETIME			    NOT NULL       	    DEFAULT NOW(),
        updated         TIMESTAMP 				NULL		        DEFAULT NULL ON UPDATE CURRENT_TIMESTAMP,
        created         TIMESTAMP				NOT NULL            DEFAULT CURRENT_TIMESTAMP,
        PRIMARY KEY  (`mid`),
        KEY `sendstatus` (`sendstatus`)
    ) ENGINE=InnoDB  DEFAULT CHARSET=utf8 COLLATE=utf8_czech_ci AUTO_INCREMENT=0;
=cut

use strict;
use base qw(Entities::Entity);

my ($CONF, $LOG, $VALIDATE, $DBI, $USER, $WEB);

=head2 B<[Public] new($conf,$log,$validate,$dbi,$user,$web,$opts)>

    Entita tabulky 'mailqueue' (db1) - fronta odchozich e-mailu pro Services::Email
    (sendstatus N = ceka, Y = odeslano, E = chyba/vyrazeno).

=cut

sub new {
    my ($class, $conf, $log, $validate, $dbi, $user, $web, $opts) = @_;

    $DBI      = $dbi;
    $LOG      = $log;
    $CONF     = $conf;
    $USER     = $user;
    $WEB      = $web;
    $VALIDATE = $validate;

    my $self = new Entities::Entity($CONF, $LOG, $VALIDATE, $DBI, $USER, $WEB, "db1", "mailqueue", $opts);

    bless $self, $class;
    return $self;
}

=head2 B<[Public] mailto([$address])>

    Getter/setter prijemcu. Pri zapisu prijima jednu adresu nebo seznam oddeleny carkou; adresa je
    "adresa" nebo "Jmeno <adresa>" (jmeno s carkou v uvozovkach). Overuje se KAZDA adresa seznamu,
    hodnota s ridicim znakem (CR, LF) nebo s vice zavorkami <> u jedne adresy je neplatna.
    Platna hodnota se ulozi jako seznam oddeleny ", "; neplatna (i prazdna) zapise chybu
    do errorlistu a setter vrati undef.

=cut

sub mailto {
    my $self = shift;
    return $self->SUPER::mailto() unless (@_);
    my $list = $self->_addressList('mailto', 1, $_[0]);
    return (defined($list) ? $self->SUPER::mailto($list) : undef);
}

=head2 B<[Public] mailfrom([$address])>

    Getter/setter odesilatele se stejnou validaci jako mailto.

=cut

sub mailfrom {
    my $self = shift;
    return $self->SUPER::mailfrom() unless (@_);
    my $list = $self->_addressList('mailfrom', 1, $_[0]);
    return (defined($list) ? $self->SUPER::mailfrom($list) : undef);
}

=head2 B<[Public] cc([$address])>

    Getter/setter prijemcu kopie. Validace jako mailto, navic je povolena prazdna hodnota (undef).

=cut

sub cc {
    my $self = shift;
    return $self->SUPER::cc() unless (@_);
    my $list = $self->_addressList('cc', 0, $_[0]);
    return ((defined($list) or !$self->_filled($_[0])) ? $self->SUPER::cc($list) : undef);
}

=head2 B<[Public] bcc([$address])>

    Getter/setter prijemcu skryte kopie. Validace jako cc.

=cut

sub bcc {
    my $self = shift;
    return $self->SUPER::bcc() unless (@_);
    my $list = $self->_addressList('bcc', 0, $_[0]);
    return ((defined($list) or !$self->_filled($_[0])) ? $self->SUPER::bcc($list) : undef);
}

=head2 B<[Public] replyto([$address])>

    Getter/setter adresy pro odpoved. Validace jako cc.

=cut

sub replyto {
    my $self = shift;
    return $self->SUPER::replyto() unless (@_);
    my $list = $self->_addressList('replyto', 0, $_[0]);
    return ((defined($list) or !$self->_filled($_[0])) ? $self->SUPER::replyto($list) : undef);
}

=head2 B<[Public] returnpath([$address])>

    Getter/setter adresy Return-Path. Validace jako cc.

=cut

sub returnpath {
    my $self = shift;
    return $self->SUPER::returnpath() unless (@_);
    my $list = $self->_addressList('returnpath', 0, $_[0]);
    return ((defined($list) or !$self->_filled($_[0])) ? $self->SUPER::returnpath($list) : undef);
}

=head2 B<[Public] errorto([$address])>

    Getter/setter adresy Errors-To. Validace jako cc.

=cut

sub errorto {
    my $self = shift;
    return $self->SUPER::errorto() unless (@_);
    my $list = $self->_addressList('errorto', 0, $_[0]);
    return ((defined($list) or !$self->_filled($_[0])) ? $self->SUPER::errorto($list) : undef);
}

=head2 B<[Public] subject([$subject])>

    Getter/setter predmetu. Predmet je jeden radek: znaky konce radku se pri zapisu nahradi
    mezerou a ostatni ridici znaky odstrani (hodnota z formulare nesmi do e-mailu vlozit hlavicky).

=cut

sub subject {
    my $self = shift;
    return $self->SUPER::subject() unless (@_);
    my ($value) = @_;
    if (defined($value)) {
        $value =~ s/[\r\n]+[ \t]*/ /g;
        $value =~ s/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]//g;
    }
    return $self->SUPER::subject($value);
}

=head2 B<[Public] sendstatus([$status])>

    Getter/setter stavu odeslani; povoleny jen hodnoty Y, N, E. Neplatna hodnota zapise chybu
    do errorlistu a setter vrati undef.

=cut

sub sendstatus {
    my $self = shift;
    if (@_) {

        # ONLY SET
        my ($value) = @_;
        return $self->SUPER::sendstatus(@_) if (defined($value) and ($value eq "Y" or $value eq "N" or $value eq "E"));
        $self->SUPER::setErrorList("Invalid write data : column_name:sendstatus, value:" . (defined($value) ? $value : ''));
        return undef;
    }
    return $self->SUPER::sendstatus();
}

=head2 B<[Private] _filled($value)>

    Vraci 1, pokud je hodnota definovana a neprazdna.

=cut

sub _filled {
    my ($self, $value) = @_;
    return ((defined($value) and length($value)) ? 1 : 0);
}

=head2 B<[Private] _addressList($column,$required,$value)>

    Overi seznam adres pro sloupec $column a vrati ho normalizovany (adresy oddelene ", "),
    nebo undef. Prazdna hodnota je u nepovinneho sloupce v poradku (vraci undef bez chyby),
    u povinneho ($required) je to chyba. Neplatnou hodnotu zapise do errorlistu.

=cut

sub _addressList {
    my ($self, $column, $required, $value) = @_;

    return undef if (!$required and !$self->_filled($value));

    my @list = ($self->_filled($value) ? $self->_splitList($value) : ());

    if (!@list or grep { !$self->_validAddress($_) } @list) {
        $self->SUPER::setErrorList("Invalid write data : column_name:$column, value:" . (defined($value) ? $value : ''));
        return undef;
    }

    return join(', ', @list);
}

=head2 B<[Private] _splitList($list)>

    Rozdeli seznam adres oddelenych carkou; carka uvnitr uvozovek ("Novak, Jan" <jan@example.cz>)
    seznam nedeli. Vraci pole adres bez okolnich mezer (prazdne polozky zustavaji - jsou neplatne).
    Stejne pravidlo pouziva Libs::Send::splitAddressList pri odesilani.

=cut

sub _splitList {
    my ($self, $list) = @_;

    my @out;
    my $item = '';
    while ($list =~ /\G(?:("(?:[^"\\]|\\.)*"?)|([^",]+)|(,))/gs) {
        if (defined($3)) {
            push(@out, $item);
            $item = '';
        } else {
            $item .= (defined($1) ? $1 : $2);
        }
    }
    push(@out, $item);

    foreach (@out) { s/\A[ \t]+//; s/[ \t]+\z//; }

    return @out;
}

=head2 B<[Private] _validAddress($address)>

    Vraci 1 pro jednu platnou adresu ve tvaru "adresa" nebo "Jmeno <adresa>": bez ridicich znaku,
    nejvys jedna dvojice zavorek <>, za zavorkou uz nic, ve jmenu mimo uvozovky zadny zavinac ani
    nesparovana uvozovka a adresa, ktera projde $VALIDATE->is_email. Jinak 0.

=cut

sub _validAddress {
    my ($self, $address) = @_;

    return 0 unless (defined($address) and length($address));
    return 0 if ($address =~ /[\x00-\x1f\x7f]/);

    my $addr = $address;

    if ($address =~ /[<>]/) {
        return 0 unless ($address =~ /\A([^<>]*)<([^<>]*)>\z/);
        my $phrase = $1;
        $addr = $2;

        # ve jmenu mimo uvozovky nesmi byt zavinac (jinak je to seznam adres) ani nesparovana uvozovka
        $phrase =~ s/"(?:[^"\\]|\\.)*"//g;
        return 0 if ($phrase =~ /[\@"]/);
    }

    return ($VALIDATE->is_email($addr) ? 1 : 0);
}

=head2 B<[Public] attachment([$data])>

    Getter/setter prilohy. Zapis ulozi data (tar archiv souboru) zakodovane base64,
    cteni vraci dekodovana data (undef pokud priloha neni).

=cut

sub attachment {
    my $self = shift;
    if (@_) {

        # ONLY SET
        my ($value) = @_;
        return $self->SUPER::attachment(encode_base64($value));
    }
    my $data = $self->SUPER::attachment();
    return (defined($data) ? decode_base64($data) : undef);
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
