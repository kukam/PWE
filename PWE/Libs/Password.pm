package Libs::Password;

=head1 NAME

Libs::Password - hash hesla pro ulozeni (bcrypt pres crypt() systemu) a jeho overeni

=cut

use strict;
use MIME::Base64 qw(encode_base64);

=head1 DESCRIPTION

    Funkce (ne metody) bez zavislosti na enginu - pouziva je Libs::User (hashPassword,
    verifyPassword, passwordNeedsRehash) a nastroj PWE/tools/passwd.pl. Kod webu je primo
    nevola; ma metody $USER.

    Hash pocita funkce crypt() systemu (knihovna libxcrypt, v image pwe-base je): schema
    bcrypt s oznacenim $2b$, sul 16 nahodnych bajtu z /dev/urandom, cena (pocet kol = 2^cena)
    z volby cost. Kde crypt() bcrypt neumi (system bez libxcrypt), pouzije se sha512crypt ($6$)
    s pevnym poctem kol; kde neumi ani ten (macOS), hash() vraci undef.

    Overit jde hash schemat $2a$, $2b$, $2y$ (bcrypt; $2y$ zapisuje PHP password_hash),
    $6$ (sha512crypt) a $5$ (sha256crypt).

    Heslo je retezec bajtu (hodnota z requestu v UTF-8); retezec znaku se do UTF-8 zakoduje.
    bcrypt bere jen prvnich 72 bajtu hesla a konci na nulovem bajtu: hash() delsi heslo
    a heslo s nulovym bajtem odmitne (nezkracuje potichu), verify() delsi heslo overi tak,
    jak ho overi crypt() (kvuli hashum prevzatym z jineho systemu).

=cut

# Zdroj nahody pro sul (testy ho prepisuji).
our $RANDOM_DEVICE = '/dev/urandom';

# Duvod, proc posledni hash() vratil undef: 'empty', 'too_long', 'nul', 'cost', 'unsupported', 'crypt'.
our $ERROR = '';

# Nejvyssi delka hesla v bajtech (omezeni bcrypt).
our $MAX_BYTES = 72;

# Vychozi cena bcrypt a pocet kol nahradniho schematu sha512crypt.
our $DEFAULT_COST  = 12;
our $SHA512_ROUNDS = 200000;

# Co crypt() tohoto systemu umi (schema => 1/0), zjistuje se jednou za proces (testy hodnotu prepisuji).
our %SUPPORT = ();

# Hash pro vypocet naprazdno (dummy) podle ceny - jednou za proces.
my %DUMMY = ();

=head2 B<[Public] supports($schema)>

    Vraci 1, kdyz crypt() systemu umi schema 'bcrypt', 'sha512' nebo 'sha256' (overuje se
    jednim vypoctem se znamym vysledkem, vysledek se pamatuje do konce procesu), jinak 0.

=cut

sub supports {
    my ($scheme) = @_;
    return 0 unless (defined($scheme) and !ref($scheme));
    return $SUPPORT{$scheme} if (exists($SUPPORT{$scheme}));

    my %probe = (
        'bcrypt' => ['$2b$04$' . ('.' x 22), qr/\A\$2b\$04\$[.\/A-Za-z0-9]{53}\z/],
        'sha512' => ['$6$rounds=1000$pwesalt$',  qr/\A\$6\$rounds=1000\$pwesalt\$[.\/A-Za-z0-9]{86}\z/],
        'sha256' => ['$5$rounds=1000$pwesalt$',  qr/\A\$5\$rounds=1000\$pwesalt\$[.\/A-Za-z0-9]{43}\z/],
    );
    return 0 unless ($probe{$scheme});

    my $out = eval { local $SIG{__DIE__} = 'DEFAULT'; crypt('pwe', $probe{$scheme}->[0]) };
    $SUPPORT{$scheme} = ((defined($out) and $out =~ $probe{$scheme}->[1]) ? 1 : 0);
    return $SUPPORT{$scheme};
}

=head2 B<[Public] scheme()>

    Vraci schema, kterym hash() pocita nove hashe: 'bcrypt', nahradni 'sha512' (crypt() bcrypt
    neumi), nebo undef (crypt() neumi ani jedno).

=cut

sub scheme {
    return 'bcrypt' if (supports('bcrypt'));
    return 'sha512' if (supports('sha512'));
    return undef;
}

=head2 B<[Private] random_bytes($pocet)>

    Vrati $pocet nahodnych bajtu z $RANDOM_DEVICE; kdyz zarizeni nejde otevrit nebo neda dost
    bajtu, konci vyjimkou (rand() se nepouzije nikdy).

=cut

sub random_bytes {
    my ($count) = @_;
    open(my $fh, '<:raw', $RANDOM_DEVICE) or die "Libs::Password: cannot open random device $RANDOM_DEVICE: $!\n";
    my $bytes = '';
    while (length($bytes) < $count) {
        my $read = sysread($fh, $bytes, $count - length($bytes), length($bytes));
        unless ($read) {
            close($fh);
            die "Libs::Password: short read from random device $RANDOM_DEVICE\n";
        }
    }
    close($fh);
    return $bytes;
}

=head2 B<[Private] password_bytes($heslo)>

    Vrati heslo jako retezec bajtu (retezec znaku zakoduje do UTF-8), nebo undef, kdyz heslo
    neni definovany skalar.

=cut

sub password_bytes {
    my ($password) = @_;
    return undef unless (defined($password) and !ref($password));
    my $bytes = "$password";
    utf8::encode($bytes) if (utf8::is_utf8($bytes));
    return $bytes;
}

=head2 B<[Private] same($a,$b)>

    Porovna dva retezce v case nezavislem na miste prvniho rozdilu. Vraci 1/0.

=cut

sub same {
    my ($a, $b) = @_;
    return 0 unless (defined($a) and defined($b) and length($a) and length($b));
    my $diff = length($a) ^ length($b);
    for (my $i = 0; $i < length($a); $i++) {
        $diff |= ord(substr($a, $i, 1)) ^ ord(substr($b, $i % length($b), 1));
    }
    return ($diff == 0 ? 1 : 0);
}

=head2 B<[Public] valid_cost($cena)>

    Vraci cenu bcrypt jako cislo 4-31, nebo undef, kdyz hodnota cenou neni.

=cut

sub valid_cost {
    my ($cost) = @_;
    return undef unless (defined($cost) and !ref($cost) and $cost =~ /\A[0-9]{1,2}\z/);
    return undef if ($cost < 4 or $cost > 31);
    return $cost + 0;
}

=head2 B<[Public] hash($heslo, cost => 12)>

    Vrati hash hesla pro ulozeni: bcrypt '$2b$<cena>$<sul><hash>' (60 znaku), u systemu bez
    bcrypt sha512crypt '$6$rounds=...$<sul>$<hash>'. Pokazde jina sul, dva hashe tehoz hesla
    se tedy lisi. Vraci undef a duvod v $Libs::Password::ERROR: 'empty' (prazdne nebo
    nedefinovane heslo), 'too_long' (pres 72 bajtu), 'nul' (nulovy bajt v hesle), 'cost' (cena
    mimo 4-31), 'unsupported' (crypt() neumi zadne schema), 'crypt' (crypt() selhal).

=cut

sub hash {
    my ($password, %opt) = @_;

    $ERROR = '';
    my $bytes = password_bytes($password);
    unless (defined($bytes) and length($bytes)) { $ERROR = 'empty'; return undef; }
    if (length($bytes) > $MAX_BYTES) { $ERROR = 'too_long'; return undef; }
    if (index($bytes, "\0") >= 0)    { $ERROR = 'nul';      return undef; }

    my $cost = valid_cost(exists($opt{'cost'}) ? $opt{'cost'} : $DEFAULT_COST);
    unless (defined($cost)) { $ERROR = 'cost'; return undef; }

    my $scheme = scheme();
    unless (defined($scheme)) { $ERROR = 'unsupported'; return undef; }

    my ($setting, $shape);
    if ($scheme eq 'bcrypt') {
        # 16 bajtu = 22 znaku abecedy bcrypt (./A-Za-z0-9); base64 se jen prelozi do jeji abecedy
        my $salt = substr(encode_base64(random_bytes(16), ''), 0, 22);
        $salt =~ tr{A-Za-z0-9+/}{./A-Za-z0-9};
        $setting = sprintf('$2b$%02d$%s', $cost, $salt);
        $shape   = qr/\A\$2b\$[0-9]{2}\$[.\/A-Za-z0-9]{53}\z/;
    } else {
        my $salt = encode_base64(random_bytes(12), '');
        $salt =~ tr{+}{.};
        $setting = '$6$rounds=' . $SHA512_ROUNDS . '$' . $salt . '$';
        $shape   = qr/\A\$6\$rounds=[0-9]+\$[.\/A-Za-z0-9]{16}\$[.\/A-Za-z0-9]{86}\z/;
    }

    my $out = eval { local $SIG{__DIE__} = 'DEFAULT'; crypt($bytes, $setting) };
    unless (defined($out) and $out =~ $shape and index($out, $setting) == 0) { $ERROR = 'crypt'; return undef; }
    return $out;
}

=head2 B<[Public] identify($hash)>

    Rozpozna format ulozeneho hashe. Vraci { scheme => 'bcrypt', id => '2b', cost => 12 },
    { scheme => 'sha512' | 'sha256', id => '6' | '5', rounds => 5000 }, nebo undef (neznamy
    format - prazdna hodnota, otevrene heslo, md5, vlastni format webu).

=cut

sub identify {
    my ($hash) = @_;
    return undef unless (defined($hash) and !ref($hash));
    if ($hash =~ /\A\$(2[aby])\$([0-9]{2})\$[.\/A-Za-z0-9]{53}\z/) {
        my ($id, $cost) = ($1, valid_cost($2));
        return undef unless (defined($cost));
        return { 'scheme' => 'bcrypt', 'id' => $id, 'cost' => $cost };
    }
    if ($hash =~ /\A\$6\$(?:rounds=([0-9]{1,9})\$)?[.\/A-Za-z0-9]{1,16}\$[.\/A-Za-z0-9]{86}\z/) {
        return { 'scheme' => 'sha512', 'id' => '6', 'rounds' => (defined($1) ? $1 + 0 : 5000) };
    }
    if ($hash =~ /\A\$5\$(?:rounds=([0-9]{1,9})\$)?[.\/A-Za-z0-9]{1,16}\$[.\/A-Za-z0-9]{43}\z/) {
        return { 'scheme' => 'sha256', 'id' => '5', 'rounds' => (defined($1) ? $1 + 0 : 5000) };
    }
    return undef;
}

=head2 B<[Public] verify($heslo,$hash)>

    Overi heslo proti ulozenemu hashi: spocita crypt($heslo, $hash) a vysledek porovna s hashem
    v konstantnim case. Vraci 1 (souhlasi), 0 (nesouhlasi, prazdne heslo, nebo crypt() systemu
    schema hashe neumi) a undef, kdyz format hashe nezna (identify) - volajici pak rozhodne sam
    (vlastni stary format webu).

=cut

sub verify {
    my ($password, $hash) = @_;

    my $info = identify($hash);
    return undef unless ($info);

    my $bytes = password_bytes($password);
    return 0 unless (defined($bytes) and length($bytes));
    return 0 unless (supports($info->{'scheme'}));

    my $out = eval { local $SIG{__DIE__} = 'DEFAULT'; crypt($bytes, $hash) };
    return (same($out, $hash) ? 1 : 0);
}

=head2 B<[Public] dummy($heslo, cost => 12)>

    Spocita hash hesla naprazdno (vysledek zahodi) - pro ucet, ktery neexistuje nebo nema heslo,
    aby odpoved trvala stejne dlouho jako u existujiciho uctu a z doby odpovedi neslo poznat,
    ktere ucty existuji. Vzor hashe s danou cenou se pocita jednou za proces. Vraci vzdy 0.

=cut

sub dummy {
    my ($password, %opt) = @_;

    my $cost = valid_cost(exists($opt{'cost'}) ? $opt{'cost'} : $DEFAULT_COST);
    $cost = $DEFAULT_COST unless (defined($cost));

    $DUMMY{$cost} = hash('pwe-dummy-password', 'cost' => $cost) unless (defined($DUMMY{$cost}));
    return 0 unless (defined($DUMMY{$cost}));

    my $bytes = password_bytes($password);
    $bytes = 'x' unless (defined($bytes) and length($bytes));
    eval { local $SIG{__DIE__} = 'DEFAULT'; crypt($bytes, $DUMMY{$cost}) };
    return 0;
}

=head2 B<[Public] needs_rehash($hash, cost => 12)>

    Vraci 1, kdyz ulozeny hash neodpovida tomu, co by dnes vytvoril hash(): jine schema nebo
    oznaceni ($2a$, $2y$, $6$ pri dostupnem bcrypt, neznamy format), jina cena bcrypt, jiny pocet
    kol nahradniho schematu. Jinak 0 - i tehdy, kdyz crypt() systemu neumi zadne schema
    (novy hash by nevznikl). Po uspesnem prihlaseni se takovy hash nahradi novym.

=cut

sub needs_rehash {
    my ($hash, %opt) = @_;

    my $scheme = scheme();
    return 0 unless (defined($scheme));

    my $info = identify($hash);
    return 1 unless ($info and $info->{'scheme'} eq $scheme);

    if ($scheme eq 'bcrypt') {
        my $cost = valid_cost(exists($opt{'cost'}) ? $opt{'cost'} : $DEFAULT_COST);
        $cost = $DEFAULT_COST unless (defined($cost));
        return (($info->{'id'} eq '2b' and $info->{'cost'} == $cost) ? 0 : 1);
    }
    return ($info->{'rounds'} == $SHA512_ROUNDS ? 0 : 1);
}

1;
