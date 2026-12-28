#!/usr/bin/env perl

=head1 NAME

PWE/tools/docs-web.pl - sestavi web z prikladu v dokumentaci a overi ho

=head1 POUZITI

    Spousti se z korene repozitare (PWE/ je adresar enginu):

    PWE/tools/docs-web.pl --list                        (make docs-web)
    PWE/tools/docs-web.pl <web> [volby]                 (make docs-web WEB=<web> ARGS='...')

    PWE/tools/docs-web.pl ukazky.web                    # sestavi webapps/ukazky.web a overi ho
    PWE/tools/docs-web.pl ukazky.web --no-verify        # jen sestavi
    PWE/tools/docs-web.pl ukazky.web --verify-only      # overi uz sestaveny web
    PWE/tools/docs-web.pl ukoly.web --db-host mariadb   # overeni webu s databazi proti bezici databazi

    Volby:
      --list             vypise weby, ktere dokumentace obsahuje, a pocty jejich kroku
      --dir <cesta>      sestavit web do teto cesty misto webapps/<web> (adresar nesmi existovat)
      --docs <soubory>   cist jen tyto soubory dokumentace (carkami oddelene cesty) misto celeho docs/
      --no-verify        po sestaveni neprovadet tabulky overeni
      --verify-only      nic nesestavovat, jen overit existujici adresar webu
      --db-host <host>   web s databazi: adresa databaze pro overeni (PWE_CONF_dbi_db1_host); bez ni se
                         tabulky overeni webu s databazi neprovadeji. Tabulky pocitaji s prazdnou databazi
                         (zaznamy a pocitadla pokusu z predchoziho behu by vysledek zmenily): pred
                         opakovanym overenim databazi zaloz znovu (make down WEB=<web> PROFILE=<profil> ARGS=-v)
      --db <ovladac>     web s databazi: sestavit pro mariadb | mysql | postgres misto ovladace, ktery
                         uvadi dokumentace (hodnota volby --db prikazu make new)
      --help

    Priklady webu jsou v dokumentaci jako bloky oznacene komentarem "pwe-web" (popis: PWE::DocsWeb,
    docs/ukazky/README.md). Skript z nich web sestavi stejnymi nastroji, jake dokumentace uvadi
    (new-webapp.pl, new-module.pl), a tabulky overeni projde enginem v rezimu CGI. Sestaveny web je
    obycejny web: make run WEB=<web> PROFILE=static|mariadb, make check WEB=<web>.

    Skript potrebuje zavislosti enginu; pokud na hostiteli chybi, spusti se sam znovu v kontejneru
    s image nastroju (PWE::ToolEnv::ensure_modules) - adresar webu pak musi lezet v repozitari.
    Navratovy kod: 0 = sestaveno a overeno, 1 = chyba sestaveni nebo overeni, 2 = chybne pouziti.

=cut

use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/lib";
use Getopt::Long qw(GetOptions);
use File::Spec;
use PWE::ToolEnv qw(repo_root ensure_modules);
use PWE::DocsWeb;

my %opt;
GetOptions(\%opt, 'list', 'dir=s', 'docs=s', 'no-verify', 'verify-only', 'db-host=s', 'db=s', 'help|h') or usage(2);
die "Neznamy ovladac --db '$opt{'db'}' (mariadb|mysql|postgres)\n" if (defined($opt{'db'}) and $opt{'db'} !~ /\A(?:mariadb|mysql|postgres)\z/);
usage(0) if ($opt{'help'});

my @files = (defined($opt{'docs'}) ? (map { File::Spec->rel2abs($_) } grep { length } split(/\s*,\s*/, $opt{'docs'})) : PWE::DocsWeb::doc_files());
my @steps = eval { PWE::DocsWeb::scan(@files) };
die $@ if ($@);

my $web = shift(@ARGV);
if ($opt{'list'} or !defined($web)) {
    usage(2) unless ($opt{'list'} or !@ARGV);
    foreach my $w (PWE::DocsWeb::webs(@steps)) {
        my @mine = grep { $_->{'web'} eq $w } @steps;
        my %files = map { $_->{'file'} => 1 } @mine;
        my $rows = 0;
        $rows += scalar(@{$_->{'rows'}}) foreach (grep { $_->{'kind'} eq 'overeni' } @mine);
        printf("%-16s %3d kroku sestaveni, %3d overovanych requestu, %d souboru dokumentace\n", $w, scalar(grep { $_->{'kind'} ne 'overeni' } @mine), $rows, scalar(keys %files));
    }
    exit 0;
}
die "Dokumentace nema web '$web' (seznam: PWE/tools/docs-web.pl --list)\n" unless (grep { $_ eq $web } PWE::DocsWeb::webs(@steps));

ensure_modules('Template', 'Class::Inspector', 'CGI::Fast');

my $dir = (defined($opt{'dir'}) and length($opt{'dir'})) ? File::Spec->rel2abs($opt{'dir'}) : repo_root() . "/webapps/$web";
$dir =~ s{/+\z}{};

unless ($opt{'verify-only'}) {
    die "Adresar $dir uz existuje - smaz ho, nebo pouzij --verify-only / --dir <jina cesta>.\n" if (-e $dir);
    my $n = eval { PWE::DocsWeb::build(web => $web, dir => $dir, steps => \@steps, db => $opt{'db'}, log => sub { print "  $_[0]\n"; }) };
    if ($@) { print STDERR $@; exit 1; }
    print "Sestaven web $web z dokumentace ($n kroku): $dir\n";
}
exit 0 if ($opt{'no-verify'});
die "Adresar $dir neni web (chybi conf/web.conf)\n" unless (-f "$dir/conf/web.conf");

if (-e "$dir/conf/database.conf" and !defined($opt{'db-host'})) {
    print "Web $web pouziva databazi: tabulky overeni se bez --db-host <host> neprovadeji.\n";
    exit 0;
}
my %env = (defined($opt{'db-host'}) ? ('PWE_CONF_dbi_db1_host' => $opt{'db-host'}) : ());
my @results = PWE::DocsWeb::verify(web => $web, dir => $dir, steps => \@steps, env => \%env);
my $failed = 0;
foreach my $r (@results) {
    print(($r->{'ok'} ? 'OK   ' : 'FAIL ') . $r->{'name'} . "\n");
    next if ($r->{'ok'});
    $failed++;
    print "       $_\n" foreach (split(/\n/, $r->{'diag'}));
}
print "\nOvereni webu $web: " . scalar(@results) . " requestu, " . ($failed ? "$failed selhalo" : 'vse v poradku') . "\n";
exit($failed ? 1 : 0);

sub usage {
    my ($code) = @_;
    print STDERR <<"USAGE";
Pouziti: PWE/tools/docs-web.pl --list
         PWE/tools/docs-web.pl <web> [--dir <cesta>] [--docs <soubory>] [--no-verify | --verify-only]
                                      [--db <ovladac>] [--db-host <host>]
Sestavi web z prikladu v dokumentaci a overi ho (detaily: perldoc PWE/tools/docs-web.pl, docs/ukazky/README.md).
USAGE
    exit($code);
}
