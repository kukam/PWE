#!/usr/bin/env perl
# Kompilace (perl -c) vsech modulu enginu (Libs, Entities, Services, Sites, Pages), knihoven testu (t/lib)
# a vstupnich skriptu pwe.fcgi a debug.cgi.
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Find;
use Cwd qw(abs_path);

my $ROOT = abs_path("$FindBin::Bin/..");
my @files = ("$ROOT/pwe.fcgi", "$ROOT/debug.cgi");
find({no_chdir => 1, wanted => sub { push(@files, $_) if (/\.pm$/) }}, map { "$ROOT/$_" } qw(Libs Entities Services Sites Pages t/lib));
@files = sort @files;

plan tests => scalar(@files);

foreach my $f (@files) {
    my $rel = $f; $rel =~ s{^\Q$ROOT\E/}{};
    my $out = `$^X -I$ROOT -I$ROOT/t/lib -c $f 2>&1`;
    ok($out =~ /syntax OK/, "perl -c $rel") or diag($out);
}
