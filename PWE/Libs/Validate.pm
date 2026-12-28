package Libs::Validate;

=head1 NAME

Libs::Validate - validatory vstupu a SQL hodnot; vola se z 'rules' stranek a z DAO

=head1 POPIS

    Vlastni metody (is_email, is_regx, escape_html, is_local_url, is_sql_*, ...) plus funkce importovane
    z Libs::Validate::Data, Libs::Validate::MySQL a Libs::Validate::Postgres. Konvence: definovana
    hodnota = OK, undef = chyba. Neznama metoda -> die (AUTOLOAD).

    Vzory jsou ukotvene \A...\z (znak $ by pustil i hodnotu s koncovym novym radkem). Hodnota,
    kterou klient poslal jako upload (objekt CGI::File::Temp), se validuje jako retezec = nazev
    souboru; importovane funkce by objekt jinak povazovaly za $self a validovaly dalsi argument.

=cut

use strict;
use warnings;
use vars qw(@ISA);
use Libs::Validate::MySQL;
use Libs::Validate::Postgres;
use Libs::Validate::Data;
use Mail::RFC822::Address qw(valid);
use Scalar::Util qw(blessed);
use Encode ();

our $AUTOLOAD;    # it's a package global

my ($CONF, $LOG);

=head2 B<[Public] new($conf,$log)>

    Konstruktor validatoru. Krome zde definovanych metod jsou jako metody dostupne i vsechny
    funkce exportovane z Libs::Validate::Data (is_integer, is_numeric, is_between, is_equal_to,
    length_is_between, ...), Libs::Validate::MySQL (is_int, is_varchar, is_enum, is_date,
    is_datetime, ...) a Libs::Validate::Postgres (is_psql_boolean). Konvence: validator vraci
    definovanou hodnotu pri uspechu a undef pri chybe.

=cut

sub new {
    my ($class, $conf, $log) = @_;

    $LOG  = $log;
    $CONF = $conf;

    my $self = {};

    bless $self, $class;
    return $self;
}

=head2 B<[Public] validate([ $method, $error_key, @args ])>

    Metoda spusti validator podle pravidla [ $method, $error_key, @args ]: zavola
    $self->$method(@args) a pokud validator vrati undef (chyba), vraci $error_key;
    pri uspechu vraci undef. Pouziva ji Libs::Pages pro atribut 'rules' stranek.

    my $err = $VALIDATE->validate(["is_enum", "error_enum", $value, 'a', 'b', 'c']);
    my $err = $VALIDATE->validate(["is_numeric", "error_cislo", 'a123']);    # vraci "error_cislo"

    Validovana hodnota (prvni argument za klicem chyby), ktera je objektem (upload), se validatoru
    preda jako retezec (plainValue). Pokud validator neexistuje nebo spadne (die), chyba se
    zaloguje, odesle se e-mail report (sendErrorReport) a metoda die; Libs::Pages::callPageFunc
    takovou vyjimku odchyti a request skonci kodem 500.

=cut

sub validate {
    my $self = shift;
    my @args = (@{$_[0]});

    my $method = $args[0];
    my $error  = $args[1];
    my $result = undef;

    splice(@args, 0, 2);

    $args[0] = plainValue($args[0]) if (@args and ref($args[0]));

    eval { local $SIG{__DIE__} = 'DEFAULT'; $result = $self->$method(@args); };

    if ($@) {
        chomp($@);
        my $error = $@;
        $LOG->error($error);
        $LOG->error("VALIDATE : $method [ CRASHED ]");
        $LOG->sendErrorReport("VALIDATE", undef, $method, $error) unless ($error =~ /^Internal error, unknown method name:/);
        die "Internal error, unknown method at validate method:$method";
    }

    return $error unless (defined($result));
    return undef;
}

=head2 B<[Private] plainValue($value)>

    Funkce (ne metoda) prevede hodnotu z requestu na obycejny retezec: objekt (napr. upload
    CGI::File::Temp, ktery je v retezcovem kontextu nazvem souboru) vraci jako retezec, obycejnou
    referenci (pole, hash, kod) jako undef, ostatni beze zmeny. Validatory tak nikdy nedostanou
    objekt, ktery by importovane funkce (my $self = shift if ref($_[0])) povazovaly za $self.

=cut

sub plainValue {
    my ($value) = @_;
    return $value unless (ref($value));
    return undef  unless (blessed($value));
    my $text = eval { local $SIG{__DIE__} = 'DEFAULT'; "$value" };
    return ((defined($text) and !ref($text)) ? $text : undef);
}

=head2 B<[Private] charLength($value)>

    Funkce (ne metoda) vraci delku retezce ve znacich: retezec bajtu, ktery je platnym UTF-8
    (hodnota z requestu), se pocita po znacich, jinak po bajtech; retezec znaku primo.

=cut

sub charLength {
    my ($value) = @_;
    return 0 unless (defined($value));
    my $chars = "$value";
    utf8::decode($chars) unless (utf8::is_utf8($chars));
    return length($chars);
}

=head2 B<[Public] validate_decimal_vat($vat)>

    Metoda overi, ze $vat je povolena sazba DPH zapsana jako desetinny koeficient,
    napr. 1.21 pro 21 %. Povolene sazby v procentech (napr. [21, 10]) se ctou z conf
    web.access_vat. Vraci 1 pri shode, jinak undef. Porovnava se retezcove s hodnotou
    (sazba / 100) + 1, proto musi mit $vat presne tvar, v jakem cislo vypise Perl
    (1.1, nikoliv 1.10).

=cut

sub validate_decimal_vat {
    my ($self, $validate_vat) = @_;
    my $vats = $CONF->getValue("web", "access_vat", []);
    foreach my $v (@{$vats}) { return 1 if ((($v / 100) + 1) eq $validate_vat); }
    return undef;
}

=head2 B<[Public] is_md5hex($value)>

    Vraci 1 pokud je $value neprazdny hexadecimalni retezec (delka se nekontroluje), jinak undef.
    Session cookie uz touto metodou neprochazi (Libs::User::newRequest ma vlastni prisny tvar
    C0/C1 + 32 hex), metoda zustava jako obecny validator.

=cut

sub is_md5hex {
    my ($self, $value) = @_;
    $value = plainValue($value);
    return undef unless (defined($value));
    return (($value =~ /\A[a-fA-F0-9]+\z/) ? 1 : undef);
}

=head2 B<[Public] is_percent($value)>

    Vraci $value pokud je to cislo, volitelne s koncovym znakem % (napr. "15%" nebo "1.21"), jinak undef.

=cut

sub is_percent {
    my ($self, $value) = @_;
    $value = plainValue($value);
    return undef unless (defined($value));
    my $value1 = $value;
    $value1 =~ s/\%\z//;
    return (defined($self->is_numeric($value1)) ? $value : undef);
}

=head2 B<[Public] is_regx($value,$regex)>

    Vraci $value pokud odpovida regularnimu vyrazu $regex (qr// nebo retezec), jinak undef.
    V rules: ['is_regx', 'error_x', 'parameter', qr/\A\d+\z/]. Vzor kotvete \A...\z - znak $
    odpovida i pred koncovym novym radkem. Bez vzoru (undef, prazdny retezec) vraci undef:
    prazdny vzor by v Perlu znovu pouzil posledni uspesny vzor procesu.

=cut

sub is_regx {
    my ($self, $value, $args) = @_;
    return undef unless (defined($value) and defined($args) and length($args));
    return (($value =~ /$args/) ? $value : undef);
}

=head2 B<[Public] isnot_regx($value,$regex)>

    Vraci $value pokud NEodpovida regularnimu vyrazu, jinak undef (i kdyz vzor chybi).

=cut

sub isnot_regx {
    my ($self, $value, $args) = @_;
    return undef unless (defined($value) and defined($args) and length($args));
    return (($value !~ /$args/) ? $value : undef);
}

=head2 B<[Public] is_email($value)>

    Vraci $value pokud je to platna e-mailova adresa, jinak undef. Poradi kontrol: delka nejvyse
    254 znaku, vlastni ukotveny vzor (jen bezne znaky v lokalni casti, TLD alespon 2 pismena)
    a teprve pak Mail::RFC822::Address - jeho regex tak nikdy nedostane dlouhy ani nepratelsky
    vstup (uvozovky, zavorky, mezery), nad kterym by hledal exponencialne dlouho.

=cut

sub is_email {
    my ($self, $value) = @_;
    return undef unless (defined($value) and !ref($value) and length($value) <= 254);
    return undef if ($value !~ /\A[_a-zA-Z0-9\.\-\+]+\@[a-zA-Z0-9\.\-]+\.[a-zA-Z]{2,}\z/);
    return undef if (!Mail::RFC822::Address::valid($value));
    return $value;
}

=head2 B<[Public] is_language($value)>

    Vraci $value pokud je to jazyk uvedeny v conf http.languages, jinak undef.

=cut

sub is_language {
    my ($self, $value) = @_;
    return undef unless (defined($value) and !ref($value));
    foreach (@{$CONF->getValue("http", "languages", [])}) {
        return $value if ($value eq $_);
    }
    return undef;
}

=head2 B<[Public] is_zipcode($value)>

    Vraci 1 pro PSC z 5 cislic, jinak undef. Pravidlo v 'rules': ['is_zipcode', 'error_zip', 'parameter'].

    is_zipcode($null, $value) - volani se dvema argumenty (entity): prvni je priznak, zda je
    povolena prazdna hodnota (NULL sloupec), druhy PSC; s $null vraci 1 i pro prazdnou hodnotu.

=cut

sub is_zipcode {
    my $self = shift;
    my ($null, $value) = ((@_ == 1) ? (0, $_[0]) : @_);
    return 1 if ($null and (!defined($value) or $value eq ''));
    return undef unless (defined($value) and !ref($value));
    return undef if ($value !~ /\A[0-9]{5}\z/);
    return 1;
}

=head2 B<[Public] escape_jsinjection($value)>

    Vraci $value s nahrazenymi znaky & < > " ' za HTML entity (&amp; &lt; &gt; &quot; &#39;).
    Typicke pouziti v atributu 'replace' stranky: {'*ALL*' => ['escape_jsinjection']}.
    Od verze s opravou uvozovek je hodnota bezpecna i v atributu HTML; do retezce JavaScriptu
    patri escape_js. Vystup v sablonach presto vzdy filtrujte ("| html") - replace upravuje jen
    parametry requestu, ne data z databaze. Referenci (objekt uploadu) vraci beze zmeny, aby
    '*ALL*' neznicilo handle nahraneho souboru; undef vraci jako undef.

=cut

sub escape_jsinjection {
    my ($self, $value) = @_;
    return $value if (!defined($value) or ref($value));
    return $self->escape_html($value);
}

=head2 B<[Public] escape_html($value)>

    Vraci $value s nahrazenymi znaky & < > " ' za HTML entity - pro vypis do textu i do atributu
    HTML v kodu Perlu (v sablonach pouzijte filtr "| html"). undef vraci jako prazdny retezec.

    my $safe = $VALIDATE->escape_html($USER->getParam('q', 0, ''));

=cut

sub escape_html {
    my ($self, $value) = @_;
    return '' unless (defined($value));
    $value = "$value";
    $value =~ s/&/&amp;/g;
    $value =~ s/</&lt;/g;
    $value =~ s/>/&gt;/g;
    $value =~ s/"/&quot;/g;
    $value =~ s/'/&#39;/g;
    return $value;
}

=head2 B<[Public] escape_js($value)>

    Vraci $value pripravene pro vlozeni do retezce JavaScriptu (mezi uvozovky nebo apostrofy),
    i kdyz je skript primo v HTML: zpetne lomitko, uvozovky, apostrof, < > & a ridici znaky
    (vcetne noveho radku) se zapisi jako \\ nebo \uXXXX, oddelovace radku U+2028/U+2029 take.
    undef vraci jako prazdny retezec.

    var q = '[% q_js %]';       # v Perlu: q_js => $VALIDATE->escape_js($q)

=cut

sub escape_js {
    my ($self, $value) = @_;
    return '' unless (defined($value));
    $value = "$value";
    $value =~ s/\\/\\\\/g;
    $value =~ s/(["'<>&=\x00-\x1f\x7f])/sprintf('\\u%04x', ord($1))/ge;
    $value =~ s/\xe2\x80([\xa8\xa9])/'\\u202' . (($1 eq "\xa8") ? '8' : '9')/ge;
    $value =~ s/([\x{2028}\x{2029}])/sprintf('\\u%04x', ord($1))/ge;
    return $value;
}

=head2 B<[Public] secure_compare($a,$b)>

    Porovna dva retezce (tokeny, hashe, klice) v case, ktery nezavisi na tom, na kolikatem znaku
    se lisi. Vraci 1 pri shode, jinak undef; undef a prazdna hodnota se neshoduji s nicim.

    return 401 unless ($VALIDATE->secure_compare($USER->getParam('key', 0, ''), $CONF->getValue('web', 'cron_key', '')));

=cut

sub secure_compare {
    my ($self, $a, $b) = @_;
    return undef unless (defined($a) and defined($b) and !ref($a) and !ref($b));
    return undef unless (length($a) and length($b));
    utf8::encode($a) if (utf8::is_utf8($a));
    utf8::encode($b) if (utf8::is_utf8($b));
    my $diff = length($a) ^ length($b);
    my $n    = length($a);
    for (my $i = 0; $i < $n; $i++) {
        $diff |= ord(substr($a, $i, 1)) ^ ord(substr($b, $i % length($b), 1));
    }
    return ($diff == 0 ? 1 : undef);
}

=head2 B<[Public] is_password($value,$min)>

    Vraci $value, kdyz hodnotu lze pouzit jako nove heslo pro $USER->hashPassword: aspon $min
    znaku (vychozi conf pwe.password_min, jinak 10), nejvys 72 bajtu (vic bcrypt nebere; znak
    s diakritikou ma v UTF-8 2 bajty) a bez ridicich znaku. Jinak undef. Slozeni hesla (velka
    pismena, cislice) nehlida - delka je ucinnejsi. Patri k registraci a zmene hesla; na
    prihlasovaci formular ji nedavej (starsi kratsi heslo by neproslo validaci).

    $self->{'rules'}->{'save'}->{'password'} = [ ['is_password', 'error_password', 'parameter'] ];

=cut

sub is_password {
    my ($self, $value, $min) = @_;
    return undef unless (defined($value) and !ref($value));

    unless (defined($min) and !ref($min) and $min =~ /\A[0-9]+\z/ and $min > 0) {
        $min = (ref($CONF) ? $CONF->getValue("pwe", "password_min", undef) : undef);
        $min = 10 unless (defined($min) and !ref($min) and $min =~ /\A[0-9]+\z/ and $min > 0);
    }

    my $bytes = "$value";
    utf8::encode($bytes) if (utf8::is_utf8($bytes));
    return undef if (length($bytes) > 72);
    return undef if ($bytes =~ /[\x00-\x1f\x7f]/);
    return undef if (charLength($bytes) < $min);
    return $value;
}

=head2 B<[Public] is_same($value,$expected)>

    Vraci $value, kdyz se retezcove rovna $expected (obe hodnoty definovane), jinak undef.
    Na rozdil od is_equal_to neporovnava ciselne ('1e3' neni '1000'); pro tajne hodnoty
    pouzijte secure_compare.

=cut

sub is_same {
    my ($self, $value, $expected) = @_;
    return undef unless (defined($value) and defined($expected) and !ref($value) and !ref($expected));
    return (($value eq $expected) ? $value : undef);
}

=head2 B<[Public] is_local_url($url)>

    Vraci $url, pokud je to adresa v ramci tohoto webu, na kterou je bezpecne presmerovat
    (navratova adresa z parametru): cesta od korene ("/?page=x"), jen query ("?page=x") nebo
    relativni cesta. undef pro adresu se schematem (http:, javascript:, data:), pro "//host"
    a "/\host" (prohlizec je bere jako jiny server), pro hodnotu s mezerou, zpetnym lomitkem
    nebo ridicim znakem (CR/LF) a pro prazdnou hodnotu.

    my $back = $VALIDATE->is_local_url($USER->getParam('back', 0, '')) || '/';

=cut

sub is_local_url {
    my ($self, $url) = @_;
    return undef unless (defined($url) and !ref($url) and length($url));
    return undef if (length($url) > 2048);
    return undef if ($url =~ /[\x00-\x20\x7f\\]/);
    return undef if ($url =~ m{\A//});
    return undef if ($url =~ m{\A[^/?#]*:});
    return $url;
}

=head2 B<[Public] is_utf8($value)>

    Vraci $value, pokud je to platne UTF-8 (retezec bajtu z requestu; prazdny retezec je platny),
    jinak undef: neplatna nebo useknuta sekvence, prodlouzene kodovani, nahradni pary. Retezec
    znaku (uz dekodovany) je platny, pokud ho lze do UTF-8 zakodovat. Objekt uploadu se kontroluje
    jako nazev souboru. Engine ji vola na vsechny parametry requestu pri pwe.utf8_check = 1.

=cut

sub is_utf8 {
    my ($self, $value) = @_;
    my $text = plainValue($value);
    return undef unless (defined($text));
    my $bytes = "$text";
    if (utf8::is_utf8($bytes)) {
        return undef if ($bytes =~ /[\x{D800}-\x{DFFF}]/ or $bytes =~ /[^\x{0}-\x{10FFFF}]/);
        return $value;
    }
    return $value unless ($bytes =~ /[\x80-\xff]/);
    my $ok = eval { local $SIG{__DIE__} = 'DEFAULT'; Encode::decode('UTF-8', $bytes, Encode::FB_CROAK() | Encode::LEAVE_SRC()); 1 };
    return ($ok ? $value : undef);
}

=head2 B<[Public] is_sql_int($dbdriver,$value,$unsigned)>

    Vraci 1 pokud $value odpovida typu INT daneho driveru (mysql/mariadb/postgres), jinak undef.
    Neznamy driver -> undef.

=cut

sub is_sql_int {
    my ($self, $dbdriver, $value, $unsig) = @_;
    $value = plainValue($value);
    return undef unless (defined($value) and defined($dbdriver));
    if (($dbdriver eq "mysql") or ($dbdriver eq "mariadb")) {
        return (defined(Libs::Validate::MySQL::is_int($value, $unsig)) ? 1 : undef);
    } elsif ($dbdriver eq "postgres") {
        return (defined(Libs::Validate::Postgres::is_int($value)) ? 1 : undef);
    }
    return undef;
}

=head2 B<[Public] is_sql_tinyint($dbdriver,$value,$unsigned)>

    Vraci 1 pokud $value odpovida typu TINYINT (-128..127, unsigned 0..255), jinak undef.
    Postgres TINYINT nema, pouzije se stejny rozsah.

=cut

sub is_sql_tinyint {
    my ($self, $dbdriver, $value, $unsig) = @_;
    $value = plainValue($value);
    return undef unless (defined($value) and defined($dbdriver));
    if (($dbdriver eq "mysql") or ($dbdriver eq "mariadb") or ($dbdriver eq "postgres")) {

        # Postgres TINYINT nema (nejblizsi je SMALLINT); validujeme stejny rozsah jako MySQL.
        return (defined(Libs::Validate::MySQL::is_tinyint($value, $unsig)) ? 1 : undef);
    }
    return undef;
}

=head2 B<[Public] is_sql_varchar($dbdriver,$value,$size)>

    Vraci 1 pokud $value neni delsi nez $size ZNAKU (retezec bajtu v UTF-8 se pocita po znacich,
    stejne jako VARCHAR(n) v databazi), jinak undef. Bez delky ($size undef, prazdne nebo 0 -
    PostgreSQL "character varying" bez omezeni) je sloupec neomezeny a hodnota projde; delka
    neni shora omezena (PostgreSQL povoluje vic nez 65535). Metoda nikdy nekonci vyjimkou.

=cut

sub is_sql_varchar {
    my ($self, $dbdriver, $value, $size) = @_;
    return undef unless (defined($dbdriver) and (($dbdriver eq "mysql") or ($dbdriver eq "mariadb") or ($dbdriver eq "postgres")));
    $value = plainValue($value);
    return undef unless (defined($value));
    return 1 unless (defined($size) and !ref($size) and ($size =~ /\A[0-9]+\z/) and ($size > 0));
    return ((charLength($value) <= $size) ? 1 : undef);
}

=head2 B<[Public] is_sql_enum($dbdriver,$value,\@enum_values)>

    Vraci 1 pokud je $value jednou z povolenych hodnot ENUM, jinak undef.
    Pro postgres neni implementovano (loguje TODO, vraci undef).

=cut

sub is_sql_enum {
    my ($self, $dbdriver, $value, $enumv) = @_;
    $value = plainValue($value);
    return undef unless (defined($value) and defined($dbdriver) and (ref($enumv) eq 'ARRAY'));
    if (($dbdriver eq "mysql") or ($dbdriver eq "mariadb")) {
        return (defined(Libs::Validate::MySQL::is_enum($value, @{$enumv})) ? 1 : undef);
    } elsif ($dbdriver eq "postgres") {
        $LOG->error("TODO : DODELAT VALIDACI PRO POSTGRES ENUM");
        return undef;
    }
    return undef;
}

=head2 B<[Public] is_sql_decimal($dbdriver,$value,$precision,$scale,$unsigned)>

    Vraci 1 pokud $value odpovida typu DECIMAL($precision,$scale), jinak undef.

=cut

sub is_sql_decimal {
    my ($self, $dbdriver, $value0, $value1, $value2, $unsig) = @_;
    $value0 = plainValue($value0);
    return undef unless (defined($value0) and defined($dbdriver));
    return undef unless (defined(Libs::Validate::Data::is_numeric($value0)));
    if (($dbdriver eq "mysql") or ($dbdriver eq "mariadb")) {
        return (defined(Libs::Validate::MySQL::is_decimal($value0, $value1, $value2, $unsig)) ? 1 : undef);
    } elsif ($dbdriver eq "postgres") {
        return (defined(Libs::Validate::MySQL::is_decimal($value0, $value1, $value2)) ? 1 : undef);
    }
    return undef;
}

=head2 B<[Public] is_sql_boolen($dbdriver,$value)>

    Vraci 1 pokud je $value platny zapis boolean hodnoty (t/f, true/false, y/n, yes/no, on/off,
    1/0 - bez ohledu na velikost pismen), jinak undef. Nazev s preklepem je ponechan kvuli
    zpetne kompatibilite, preferujte alias is_sql_boolean.

=cut

sub is_sql_boolen {
    my ($self, $dbdriver, $value) = @_;
    $value = plainValue($value);
    return undef unless (defined($value) and defined($dbdriver));
    if (($dbdriver eq "mysql") or ($dbdriver eq "mariadb") or ($dbdriver eq "postgres")) {

        # MySQL BOOLEAN je ve skutecnosti TINYINT(1); akceptujeme stejne zapisy jako Postgres (t/f, 1/0, true/false, ...)
        return (defined(Libs::Validate::Postgres::is_psql_boolean($value)) ? 1 : undef);
    }
    return undef;
}

=head2 B<[Public] is_sql_boolean($dbdriver,$value)>

    Alias pro is_sql_boolen (spravne pojmenovany).

=cut

sub is_sql_boolean {
    my $self = shift;
    return $self->is_sql_boolen(@_);
}

=head2 B<[Private] AUTOLOAD(...)>

    Volani nezname validacni metody: zaloguje, posle e-mail report a die - preklep v nazvu
    validatoru v 'rules' se tak projevi hned a hlasite.

=cut

sub AUTOLOAD {
    my $self = shift;
    my $name = $AUTOLOAD;
    $name =~ s/.*://;
    return if ($name =~ /^DESTROY$/);
    $LOG->error("INTERNAL ERROR !!!");
    $LOG->error("Unknwon method name:$name");
    $LOG->sendErrorReport("VALIDATE", undef, $name, "Unknwon method name:$name");
    die "Internal error, unknown method name:$name";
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
    $LOG  = new Libs::Log;
    $CONF = new Libs::Config;
}

1;
