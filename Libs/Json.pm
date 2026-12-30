package Libs::Json;

=head1 NAME

Libs::Json - prevod dat na JSON a zpet pro tela requestu a odpovedi (retezce enginu jsou bajty UTF-8)

=cut

use strict;
use JSON ();
use Encode ();
use B ();

=head1 DESCRIPTION

    Funkce (ne metody) bez zavislosti na enginu - pouziva je Libs::User (getJsonBody) a Libs::Web
    (printJson). Kod webu je primo nevola; ma metody $USER a $WEB.

    Engine drzi texty jako retezce bajtu v UTF-8 (tak prichazeji z requestu i z databaze), ne jako
    znaky Perlu. decode() proto vraci data, jejichz retezce i klice jsou bajty UTF-8, a encode()
    takove retezce prijima (retezec znaku Perlu prijme take). Vystup encode() je vzdy platne UTF-8:
    bajty, ktere platne UTF-8 nejsou, nahradi znakem U+FFFD.

=cut

# Nejvyssi hloubka vnoreni dat (pole a hashe), kterou decode() prijme.
our $MAX_DEPTH = 32;

# Duvod, proc posledni decode() vratil undef: 'empty', 'invalid', 'depth', 'scalar'.
our $ERROR = '';

my $DECODER = JSON->new->utf8(1);
my $ENCODER = JSON->new->utf8(1)->canonical(1)->allow_nonref(1)->allow_blessed(1);

=head2 B<[Public] decode($bajty,$hloubka)>

    Prevede text JSON (bajty UTF-8) na data Perlu. Na nejvyssi urovni musi byt objekt nebo pole.
    Retezce a klice vraci jako bajty UTF-8, true/false jako 1/0, null jako undef. Vraci undef
    (duvod v $Libs::Json::ERROR), kdyz je text prazdny, neni platny JSON nebo je vnoreny hloubeji
    nez $hloubka (vychozi $MAX_DEPTH).

=cut

sub decode {
    my ($bytes, $depth) = @_;

    $ERROR = '';
    $depth = $MAX_DEPTH unless (defined($depth) and $depth =~ /\A[0-9]+\z/ and $depth > 0);

    unless (defined($bytes) and !ref($bytes) and $bytes =~ /\S/) { $ERROR = 'empty'; return undef; }

    my $data = eval { local $SIG{__DIE__} = 'DEFAULT'; $DECODER->max_depth($depth)->decode($bytes) };
    unless (defined($data)) {
        $ERROR = ((defined($@) and $@ =~ /nesting|depth/i) ? 'depth' : 'invalid');
        return undef;
    }
    unless (ref($data) eq 'HASH' or ref($data) eq 'ARRAY') { $ERROR = 'scalar'; return undef; }

    return _bytes($data);
}

=head2 B<[Private] _bytes($data)>

    Vraci kopii dat z dekoderu JSON, ve ktere jsou retezce a klice bajty UTF-8 a logicke hodnoty
    JSON cisla 1 a 0. Cisla zustavaji cisly.

=cut

sub _bytes {
    my ($data) = @_;

    if (ref($data) eq 'HASH') {
        my %copy;
        foreach my $key (keys %{$data}) {
            my $k = $key;
            utf8::encode($k) if (utf8::is_utf8($k));
            $copy{$k} = _bytes($data->{$key});
        }
        return \%copy;
    }
    return [map { _bytes($_) } @{$data}] if (ref($data) eq 'ARRAY');
    return ($data ? 1 : 0) if (JSON::is_bool($data));
    return undef           if (ref($data));

    utf8::encode($data) if (defined($data) and utf8::is_utf8($data));
    return $data;
}

=head2 B<[Public] encode($data)>

    Prevede data Perlu (skalar, pole, hash, vnorene) na text JSON v bajtech UTF-8; klice v abecednim
    poradi. Odkaz na skalar \1 a \0 da true a false, undef null, objekt null. Retezec vypada jako
    cislo az po pocetni operaci (0 + $hodnota) - jinak se zapise v uvozovkach. Data, ktera prevest
    nejdou (kod, cyklicky odkaz), daji undef.

=cut

sub encode {
    my ($data) = @_;
    my $json = eval { local $SIG{__DIE__} = 'DEFAULT'; $ENCODER->encode(_chars($data, 0)) };
    return $json;
}

=head2 B<[Private] _chars($data,$uroven)>

    Vraci kopii dat pripravenou pro koder JSON: retezce bajtu prevede na znaky (neplatne UTF-8
    nahradi U+FFFD), cisla necha cisly. Vnoreni hlubsi nez 512 konci vyjimkou (cyklicky odkaz).

=cut

sub _chars {
    my ($data, $level) = @_;

    die "Libs::Json: data jsou vnorena prilis hluboko\n" if ($level > 512);

    if (ref($data) eq 'HASH') {
        my %copy;
        foreach my $key (keys %{$data}) {
            $copy{_text($key)} = _chars($data->{$key}, $level + 1);
        }
        return \%copy;
    }
    return [map { _chars($_, $level + 1) } @{$data}] if (ref($data) eq 'ARRAY');
    return $data                                      if (ref($data) or !defined($data));

    # cislo projde beze zmeny, aby se zapsalo bez uvozovek
    return $data if (_is_number($data));
    return _text($data);
}

=head2 B<[Private] _text($retezec)>

    Vraci retezec znaku: bajty UTF-8 dekoduje, neplatne sekvence nahradi U+FFFD.

=cut

sub _text {
    my ($text) = @_;
    return $text if (utf8::is_utf8($text));
    my $copy = $text;
    return $copy if (utf8::decode($copy));
    return Encode::decode('UTF-8', $text, Encode::FB_DEFAULT);
}

=head2 B<[Private] _is_number($hodnota)>

    Vraci 1, kdyz skalar drzi cislo a nema retezcovou podobu (vznikl pocetni operaci, ne jako
    retezec z requestu nebo z databaze).

=cut

sub _is_number {
    my ($value) = @_;
    my $flags = B::svref_2object(\$value)->FLAGS;
    return (($flags & (B::SVp_IOK | B::SVp_NOK)) and !($flags & B::SVp_POK)) ? 1 : 0;
}

1;
