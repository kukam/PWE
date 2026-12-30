package Libs::Pics;

=head1 NAME

Libs::Pics - informace o obrazcich a jejich konverze pres externi nastroje ImageMagick (identify, convert)

=head1 POPIS

    Nastroje se spousti primo (seznam argumentu, bez shellu), takze nazev souboru ani hodnota volby
    nemuze zmenit spousteny prikaz. Typ obrazku se urcuje podle obsahu souboru (ne podle pripony)
    a ImageMagicku se predava vyslovne (napr. "jpeg:cesta"); soubor jineho nez povoleneho typu se
    nezpracuje. Kazde spusteni ma omezene zdroje (-limit).

    Nazev nahraneho souboru od klienta neni duveryhodny: pred zpracovanim ho uloz pod vlastnim
    nazvem (viz Libs::User::saveUploadFile).

=cut

use strict;
use warnings;
use POSIX ();

# Typy obrazku rozpoznavane podle zacatku souboru: [nazev koderu ImageMagick, vzor].
my @MAGIC = (
    ['jpeg', qr/\A\xFF\xD8\xFF/],
    ['png',  qr/\A\x89PNG\x0D\x0A\x1A\x0A/],
    ['gif',  qr/\AGIF8[79]a/],
    ['webp', qr/\ARIFF.{4}WEBP/s],
    ['bmp',  qr/\ABM.{4}\x00\x00\x00\x00/s],
    ['tiff', qr/\A(?:II\x2A\x00|MM\x00\x2A)/],
);

# Zkracene volby metody convert: klic => [volba ImageMagick, vzor hodnoty, prevod hodnoty].
# Poradi v @CONVERT_ORDER je poradi na prikazove radce (ImageMagick provadi operace v poradi zapisu).
my @CONVERT_ORDER = ('-r', '-h', '-w', '-g', '-q');
my %CONVERT_OPT   = (
    '-r' => ['-rotate',   qr/\A[+-]?\d+(?:\.\d+)?[<>]?\z/,        sub { return $_[0]; }],
    '-h' => ['-geometry', qr/\A\d+[%!<>^]?\z/,                    sub { return "x$_[0]"; }],
    '-w' => ['-geometry', qr/\A\d+[%!<>^]?\z/,                    sub { return "$_[0]x"; }],
    '-g' => ['-geometry', qr/\A(?=.*\d)[0-9x%!<>^\@+\-.:~]+\z/,   sub { return $_[0]; }],
    '-q' => ['-quality',  qr/\A\d+\z/,                            sub { return $_[0]; }],
);

=head2 B<[Public] new(%opt)>

    Konstruktor obalky nad ImageMagick nastroji /usr/bin/identify a /usr/bin/convert
    (volaji se jako externi prikazy, bez shellu). Nepovinne volby (hash nebo hashref):

    identify => cesta k prikazu identify (vychozi /usr/bin/identify),
    convert  => cesta k prikazu convert (vychozi /usr/bin/convert),
    types    => [ povolene typy podle obsahu souboru ], vychozi jpeg png gif webp bmp tiff;
                undef = typ se nekontroluje a o dekoderu rozhoduje ImageMagick sam (puvodni chovani),
    limits   => { zdroj => hodnota } pro -limit (vychozi time 60, memory 512MiB, map 1GiB, disk 2GiB);
                {} = bez omezeni.

=cut

sub new {
    my $class = shift;
    my %opt   = ((@_ == 1 and ref($_[0]) eq 'HASH') ? %{$_[0]} : @_);
    my $self  = {
        'identify' => "/usr/bin/identify",
        'convert'  => "/usr/bin/convert",
        'types'    => [map { $_->[0] } @MAGIC],
        'limits'   => {time => 60, memory => '512MiB', map => '1GiB', disk => '2GiB'},
        'exitcode' => undef,
    };
    foreach my $key (qw(identify convert types limits)) {
        $self->{$key} = $opt{$key} if (exists($opt{$key}));
    }
    bless $self, $class;
    return $self;
}

=head2 B<[Public] getInfo($file)>

    Metoda zjisti informace o obrazku $file pomoci prikazu 'identify' a vraci je jako hashref:

    {
        file     => "cesta/k/souboru",
        type     => "jpeg",        # typ obrazku (mala pismena)
        width    => 640,           # sirka v px
        height   => 480,           # vyska v px
        geometry => "640x480",
        size     => 12345,         # velikost souboru v bajtech (undef, pokud ji nelze zjistit)
        major    => "width",       # delsi strana: 'width' nebo 'height'
        bad      => 0,
        msg      => "...",         # vystup prikazu identify ("TYP sirka vyska")
    }

    U vicesnimkovych souboru (animovany GIF) se cte jen prvni snimek. Pokud soubor neexistuje,
    neni obrazkem povoleneho typu (viz new, volba types), identify skonci chybou nebo chybi,
    vraci { file => $file, errormsg => "...", bad => 1 } - errormsg obsahuje i chybovy vystup prikazu.

=cut

sub getInfo {
    my ($self, $file) = @_;

    my ($input, $error) = $self->_input($file);
    return {file => $file, errormsg => $error, bad => 1} if (defined($error));

    my $msg = join("", $self->_exec($self->{'identify'}, $self->_limits(), '-ping', '-format', '%m %w %h\n', $input . '[0]'));

    if ($self->{'exitcode'} == 0 and $msg =~ /^(\S+) (\d+) (\d+)\s*$/m) {
        my $size = (stat($file))[7];
        return {
            file     => $file,
            type     => lc($1),
            width    => $2,
            height   => $3,
            geometry => "$2x$3",
            size     => ($size ? $size : undef),
            bad      => 0,
            major    => (($2 >= $3) ? 'width' : 'height'),
            msg      => $msg,
        };
    } else {
        return {
            file     => $file,
            errormsg => (length($msg) ? $msg : "[!] '$self->{'identify'}' exit code $self->{'exitcode'}\n"),
            bad      => 1,
        };
    }
}

=head2 B<[Public] convert(%opt)>

    Metoda upravi velikost, rotaci nebo kvalitu obrazku pomoci prikazu 'convert'.

    my @error = $PICS->convert(
        f    => "vstupni_soubor",    # nebo file => ...
        o    => "vystupni_soubor",   # nebo outfile => ...
        '-r' => "90",                # rotace ve stupnich (-rotate)
        '-h' => "640",               # vyska v px (-geometry x640)
        '-w' => "480",               # sirka v px (-geometry 480x)
        '-g' => "640x480",           # rozmer (-geometry 640x480)
        '-q' => "1-100",             # kvalita / komprese (-quality), vychozi 100
    );

    Klice voleb se pisou VCETNE pomlcky ('-w', ne 'w'). Ostatni klice zacinajici na '-' se predaji
    prikazu convert jako samostatna volba s hodnotou (prazdna hodnota = volba bez hodnoty); klice bez
    pomlcky (krome f/file a o/outfile) se ignoruji. Volby se predavaji v pevnem poradi: -r, -h, -w, -g,
    -q a pak ostatni podle abecedy. Hodnoty zkracenych voleb se kontroluji (cislo, rozmer); neplatna
    hodnota, chybejici f/o nebo vstup jineho nez povoleneho typu (viz new) = chyba bez spusteni prikazu.

    Metoda vraci pole radku s chybou: vystup prikazu convert (vcetne chyboveho vystupu), pokud
    skoncil nenulovym navratovym kodem, nebo vlastni hlaseni zacinajici "[!]".
    Prazdne pole = k chybe nedoslo.

=cut

sub convert {
    my ($self, %opt) = @_;

    my $file    = (defined($opt{'f'}) ? $opt{'f'} : $opt{'file'});
    my $outfile = (defined($opt{'o'}) ? $opt{'o'} : $opt{'outfile'});

    return ("[!] Missing input file (f)\n")  unless (defined($file)    and length($file));
    return ("[!] Missing output file (o)\n") unless (defined($outfile) and length($outfile));
    return ("[!] Invalid output file name\n") if ($outfile =~ /\0/);

    # DEF. HODNOTY
    unless ($opt{'-quality'} or $opt{'-q'}) {
        $opt{'-quality'} = 100;
    }

    my @opt;

    foreach my $key (@CONVERT_ORDER) {
        next unless (exists($opt{$key}));
        my ($option, $pattern, $value) = @{$CONVERT_OPT{$key}};
        return ("[!] Invalid value of option '$key'\n") unless (defined($opt{$key}) and $opt{$key} =~ $pattern);
        push(@opt, $option, $value->($opt{$key}));
    }

    foreach my $key (sort keys %opt) {
        next if ($key !~ /^-/ or exists($CONVERT_OPT{$key}));
        return ("[!] Invalid option '$key'\n") unless ($key =~ /\A-[A-Za-z][A-Za-z0-9-]*\z/);
        push(@opt, $key);
        push(@opt, $opt{$key}) if (defined($opt{$key}) and length($opt{$key}));
    }

    my ($input, $error) = $self->_input($file);
    return ("[!] $error\n") if (defined($error));

    my @msg = $self->_exec($self->{'convert'}, $self->_limits(), @opt, $input, $self->_path($outfile));

    return () if ($self->{'exitcode'} == 0);
    return (@msg ? @msg : ("[!] '$self->{'convert'}' exit code $self->{'exitcode'}\n"));
}

=head2 B<[Private] _input($file)>

    Pripravi vstupni argument pro ImageMagick: overi, ze soubor existuje, podle jeho zacatku urci typ
    a vrati ("typ:cesta", undef). Soubor nepovoleneho nebo nerozpoznaneho typu vraci (undef, text chyby).
    S types => undef (bez kontroly typu) vraci jen bezpecnou cestu.

=cut

sub _input {
    my ($self, $file) = @_;

    return (undef, "Missing file name") unless (defined($file) and length($file));
    return (undef, "Invalid file name") if ($file =~ /\0/);
    return (undef, "File '$file' not exist") unless (-f $file);

    return ($self->_path($file), undef) unless (ref($self->{'types'}) eq 'ARRAY');

    my $head = '';
    open(my $fh, '<', $file) or return (undef, "File '$file': $!");
    binmode($fh);
    read($fh, $head, 16);
    close($fh);

    foreach my $magic (@MAGIC) {
        next unless ($head =~ $magic->[1]);
        return (undef, "File '$file': image type '$magic->[0]' is not allowed") unless (grep { $_ eq $magic->[0] } @{$self->{'types'}});
        return ($magic->[0] . ':' . $self->_path($file), undef);
    }

    return (undef, "File '$file' is not an image of allowed type (" . join(', ', @{$self->{'types'}}) . ")");
}

=head2 B<[Private] _path($file)>

    Vraci cestu, kterou ImageMagick nemuze povazovat za volbu ani za predponu koderu:
    relativni ceste predradi "./".

=cut

sub _path {
    my ($self, $file) = @_;
    return (($file =~ m{\A(?:/|\./)}) ? $file : "./$file");
}

=head2 B<[Private] _limits()>

    Vraci argumenty "-limit zdroj hodnota" podle atributu limits (v abecednim poradi zdroju).

=cut

sub _limits {
    my $self = shift;
    my @args;
    return @args unless (ref($self->{'limits'}) eq 'HASH');
    foreach my $key (sort keys %{$self->{'limits'}}) {
        my $value = $self->{'limits'}->{$key};
        next unless ($key =~ /\A[a-z]+\z/ and defined($value) and $value =~ /\A[0-9A-Za-z.]+\z/);
        push(@args, '-limit', $key, $value);
    }
    return @args;
}

=head2 B<[Private] _exec($command,@args)>

    Spusti externi prikaz BEZ shellu (kazdy prvek @args je jeden argument) a vrati jeho standardni
    i chybovy vystup jako pole radku. Navratovy kod ulozi do $self->{'exitcode'} (127 = prikaz nejde
    spustit, 128+N = ukoncen signalem N). Pokud prikaz neni spustitelny, vrati jeden radek s chybou
    "[!] Can't exec". Nikdy die.

=cut

sub _exec {
    my ($self, $command, @args) = @_;

    $self->{'exitcode'} = 127;

    return ("[!] Can't exec: '" . (defined($command) ? $command : '') . "'\n") unless (defined($command) and -f $command and -x $command);
    return ("[!] Can't exec: '$command': invalid argument\n") if (grep { !defined($_) or /\0/ } @args);

    my ($rd, $wr);
    pipe($rd, $wr) or return ("[!] Can't exec: '$command': pipe: $!\n");

    my $pid = fork();
    unless (defined($pid)) {
        my $error = $!;
        close($rd);
        close($wr);
        return ("[!] Can't exec: '$command': fork: $error\n");
    }

    if ($pid == 0) {

        # Potomek pracuje jen s cisly deskriptoru (STDIN/STDOUT jsou pod FastCGI svazane s requestem
        # a deskriptor 0 je naslouchajici socket) a pri neuspechu konci pres _exit - bez END bloku
        # a destruktoru rodice (spojeni s databazi).
        $SIG{$_} = 'DEFAULT' foreach (qw(TERM INT HUP USR1 PIPE));
        close($rd);
        my $null = POSIX::open('/dev/null', POSIX::O_RDONLY());
        POSIX::dup2($null, 0) if (defined($null));
        POSIX::dup2(fileno($wr), 1);
        POSIX::dup2(fileno($wr), 2);
        { no warnings; exec {$command} $command, @args; }
        my $msg = "[!] Can't exec: '$command': $!\n";
        POSIX::write(2, $msg, length($msg));
        POSIX::_exit(127);
    }

    close($wr);
    my @output = <$rd>;
    close($rd);

    if (waitpid($pid, 0) == $pid) {
        $self->{'exitcode'} = (($? & 127) ? (128 + ($? & 127)) : ($? >> 8));
    } else {

        # potomka uz sklidil nekdo jiny (napr. $SIG{CHLD} = 'IGNORE'): navratovy kod nezname
        $self->{'exitcode'} = ((grep { /^\[!\] Can't exec/ } @output) ? 127 : 0);
    }

    return @output;
}

1;
