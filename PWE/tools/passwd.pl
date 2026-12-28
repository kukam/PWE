#!/usr/bin/env perl

=head1 NAME

PWE/tools/passwd.pl - vypise hash hesla pro konfiguraci nebo databazi webu (Libs::Password, bcrypt)

=head1 POUZITI

    Z korene repozitare (PWE/ je adresar enginu):
        PWE/tools/passwd.pl [--cost 12] [--verify '<hash>']
        make passwd [ARGS='--cost 12']

    Zepta se na heslo (dvakrat, bez vypisu na obrazovku) a na standardni vystup vypise jen jeho
    hash - stejny, jaky vraci $USER->hashPassword (bcrypt $2b$, nahodna sul). Kdyz standardni
    vstup neni terminal, precte heslo z jeho prvniho radku (bez koncoveho noveho radku):

        printf '%s\n' 'moje heslo' | PWE/tools/passwd.pl

    Heslo se nikdy nepredava argumentem (bylo by videt ve vypisu procesu a v historii shellu).

    --cost N       cena bcrypt 4-31 (vychozi 12 = vychozi hodnota conf pwe.password_cost)
    --verify HASH  misto vypoctu overi heslo proti hashi: navratovy kod 0 = souhlasi, 1 = nesouhlasi

    Hash obsahuje znaky dolaru. Do conf/web.conf ho zapis v JEDNODUCHYCH uvozovkach
    (admin_password_hash => '$2b$12$...'), v shellu a v conf/local.env take; v docker-compose.yml
    a v argumentech make se dolar zdvojuje ($$).

    Navratovy kod: 0 = hash vypsan (heslo souhlasi), 1 = heslo nesouhlasi (--verify), 2 = chyba.

    Hash pocita crypt() systemu. Kde bcrypt neumi (macOS, system bez libxcrypt), skript si heslo
    precte sam a vypocet spusti v kontejneru s image nastroju (heslo mu posle standardnim vstupem;
    vychozi ghcr.io/kukam/pwe-debugger:<verze enginu>, viz PWE::ToolEnv::docker_image()).

=cut

use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/lib";
use lib "$FindBin::Bin/..";
use Getopt::Long qw(GetOptions);
use PWE::ToolEnv ();
use Libs::Password ();

my %opt;
GetOptions(\%opt, 'cost=s', 'verify=s', 'help|h') or usage(2);
usage(0) if ($opt{'help'});
usage(2) if (@ARGV);

my $cost = (defined($opt{'cost'}) ? Libs::Password::valid_cost($opt{'cost'}) : $Libs::Password::DEFAULT_COST);
fail("Cena (--cost) musi byt cele cislo 4-31.") unless (defined($cost));
fail("Hodnota --verify neni hash, ktery engine zna (\$2b\$, \$2a\$, \$2y\$, \$6\$, \$5\$). V shellu ho dej do jednoduchych uvozovek.")
  if (defined($opt{'verify'}) and !Libs::Password::identify($opt{'verify'}));

my $password = read_password();
fail("Heslo je prazdne.") unless (length($password));
fail("Heslo ma " . length($password) . " bajtu, bcrypt bere nejvys 72 (znak s diakritikou ma 2 bajty).")
  if (length($password) > $Libs::Password::MAX_BYTES and !defined($opt{'verify'}));
fail("Heslo obsahuje nulovy bajt.") if (index($password, "\0") >= 0);

my $need = (defined($opt{'verify'}) ? Libs::Password::identify($opt{'verify'})->{'scheme'} : 'bcrypt');
unless (Libs::Password::supports($need)) {
    exit(in_docker($password));
}

if (defined($opt{'verify'})) {
    my $ok = Libs::Password::verify($password, $opt{'verify'});
    print STDERR ($ok ? "Heslo souhlasi.\n" : "Heslo NESOUHLASI.\n");
    exit($ok ? 0 : 1);
}

my $hash = Libs::Password::hash($password, 'cost' => $cost);
fail("Hash nevznikl ($Libs::Password::ERROR).") unless (defined($hash));
print "$hash\n";
if (-t STDOUT) {
    print STDERR "\nDo conf/web.conf v jednoduchych uvozovkach:  admin_password_hash => '$hash',\n";
    print STDERR "V docker-compose.yml a v argumentech make se znak dolaru zdvojuje.\n";
}
exit(0);

# Precte heslo: z terminalu dvakrat bez vypisu, jinak prvni radek standardniho vstupu.
sub read_password {
    unless (-t STDIN) {
        my $line = <STDIN>;
        $line = '' unless (defined($line));
        $line =~ s/\r?\n\z//;
        return $line;
    }

    my $ask = sub {
        my ($prompt) = @_;
        print STDERR $prompt;
        system('stty', '-echo');
        my $line = <STDIN>;
        system('stty', 'echo');
        print STDERR "\n";
        $line = '' unless (defined($line));
        $line =~ s/\r?\n\z//;
        return $line;
    };
    local $SIG{'INT'} = sub { system('stty', 'echo'); print STDERR "\n"; exit(2); };

    my $first = $ask->("Heslo: ");
    return $first if (defined($opt{'verify'}) or !length($first));
    my $second = $ask->("Heslo znovu: ");
    fail("Hesla se neshoduji.") unless ($first eq $second);
    return $first;
}

# crypt() tohoto systemu schema neumi: vypocet v kontejneru nastroju, heslo standardnim vstupem.
sub in_docker {
    my ($password) = @_;

    fail("crypt() tohoto systemu neumi bcrypt a skript uz bezi v kontejneru - pouzij image pwe-*.") if (PWE::ToolEnv::in_container());
    fail("crypt() tohoto systemu neumi bcrypt a docker neni k dispozici - spust skript v kontejneru image pwe-debugger.") unless (PWE::ToolEnv::has_docker());

    my $repo  = PWE::ToolEnv::repo_root();
    my $image = PWE::ToolEnv::docker_image();
    my @cmd   = ('docker', 'run', '--rm', '-i', '--entrypoint', 'perl', '-v', "$repo:/PWE:ro", '-w', '/PWE', '-e', 'PWE_TOOLS_IN_DOCKER=1',
                 $image, '/PWE/PWE/tools/passwd.pl', '--cost', $cost);
    push(@cmd, '--verify', $opt{'verify'}) if (defined($opt{'verify'}));
    print STDERR "[tools] crypt() tohoto systemu neumi bcrypt -> pocitam v kontejneru $image\n";

    local $SIG{'PIPE'} = 'IGNORE';
    open(my $pipe, '|-', @cmd) or fail("docker nejde spustit: $!");
    print {$pipe} $password, "\n";
    close($pipe);
    return (($? & 127) ? 2 : ($? >> 8));
}

sub fail {
    my ($text) = @_;
    print STDERR "$text\n";
    exit(2);
}

sub usage {
    my ($rc) = @_;
    my $out = ($rc ? \*STDERR : \*STDOUT);
    print {$out} <<'USAGE';
Pouziti: PWE/tools/passwd.pl [--cost 12] [--verify '<hash>']
         make passwd [ARGS='--cost 12']

Zepta se na heslo a vypise jeho hash (bcrypt, jako $USER->hashPassword). Bez terminalu cte
heslo z prvniho radku standardniho vstupu. --verify overi heslo proti hashi (kod 0 / 1).
Hash zapisuj do konfigurace v jednoduchych uvozovkach - obsahuje znaky dolaru.
USAGE
    exit($rc);
}
