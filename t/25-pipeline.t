#!/usr/bin/env perl
# Workflow GitHub Actions a definice image: image vznikaji jen z tagu verze X.Y.Z nad hlavni vetvi, obsahuji
# jen knihovny (docker/Dockerfile, hlida t/14-images.t) a pred publikaci v nich projdou testy enginu. Krok, ktery
# overuje tag, se spousti doopravdy v docasnem repozitari. Test nic nestavi a k registru se nepripojuje.
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Temp qw(tempdir);
use lib "$FindBin::Bin/lib";
use PWE::TestEnv;

my $ROOT = PWE::TestEnv::root();
sub slurp { my ($f) = @_; open(my $fh, '<', $f) or return ''; local $/; my $s = <$fh>; close($fh); return defined($s) ? $s : ''; }

my $IMAGES = slurp("$ROOT/.github/workflows/images.yml");
my $TESTS  = slurp("$ROOT/.github/workflows/tests.yml");
my $BAKE   = slurp("$ROOT/docker/bake.hcl");
plan skip_all => '.github nebo docker/bake.hcl neni k dispozici' unless (length($IMAGES) && length($TESTS) && length($BAKE));

sub step_names { my ($wf) = @_; return ($wf =~ /^      - name: (.+)$/mg); }
sub step_block { my ($wf, $name) = @_; my ($b) = $wf =~ /^      - name: \Q$name\E\n(.*?)(?=^      - name: |\z)/ms; return defined($b) ? $b : ''; }
sub step_run { my ($b) = step_block(@_) =~ /^        run: \|\n((?:          [^\n]*\n|\n)+)/m; $b = '' unless (defined($b)); $b =~ s/^          //mg; return $b; }

# --- definice image ---
my @TARGETS = qw(base mariadb mysql postgres debugger);
my ($group) = $BAKE =~ /^group "default" \{\s*targets = \[([^\]]*)\]/m;
is_deeply([($group || '') =~ /"([^"]+)"/g], \@TARGETS, 'bake: skupina default stavi vsech pet image');
foreach my $t (@TARGETS) {
    my ($body) = $BAKE =~ /^target "$t" \{\n(.*?)^\}/ms;
    like($body || '', qr/^  target   = "$t"$/m, "bake: cil $t stavi stage $t");
    like($body || '', qr/^  tags     = image_tags\("pwe-$t"\)$/m, "bake: cil $t = image pwe-$t");
}
like($BAKE, qr/^  dockerfile = "docker\/Dockerfile"$/m, 'bake: docker/Dockerfile');
like(slurp("$ROOT/VERSION"), qr/\A\d+\.\d+\.\d+\n\z/, 'VERSION ma tvar X.Y.Z');

# --- images.yml: spousti ho jen tag verze ---
my ($on) = $IMAGES =~ /^on:\n((?:  [^\n]*\n|\n)+)/m;
is($on, "  push:\n    tags:\n      - '[0-9]+.[0-9]+.[0-9]+'\n\n", 'images.yml: spousti ho jen tag X.Y.Z');
my @steps = step_names($IMAGES);
my %pos   = map { $steps[$_] => $_ } 0 .. $#steps;
my ($build)   = grep { /^Build/ } @steps;
my ($publish) = grep { /^Publish/ } @steps;
ok($pos{'Version'} < $pos{$build} && $pos{$build} < $pos{'Engine tests (pwe-base)'} && $pos{'Engine tests (pwe-base)'} < $pos{'Login to ghcr.io'} && $pos{'Login to ghcr.io'} < $pos{$publish},
    'images.yml: overeni verze, sestaveni, testy a teprve pak prihlaseni a publikace') or diag(join(' | ', @steps));
unlike($IMAGES, qr/continue-on-error/, 'images.yml: selhani kroku publikaci zastavi');
is(scalar(() = $IMAGES =~ /--push\b/g), 1, 'images.yml: publikuje jediny krok');
like(step_block($IMAGES, $publish), qr{linux/amd64,linux/arm64}, 'images.yml: publikuji se obe platformy');
like(step_block($IMAGES, 'Checkout'), qr/fetch-depth: 0/, 'images.yml: checkout s historii (overeni vetve a tagu)');
foreach my $s ($build, $publish) {
    unlike(step_block($IMAGES, $s), qr/bake[^\n]*(?:base|mariadb|mysql|postgres|debugger)/, "images.yml: krok '$s' stavi vsechny image (skupina default)");
    like(step_block($IMAGES, $s), qr/VERSION: \$\{\{ steps\.version\.outputs\.version \}\}/, "images.yml: krok '$s' dostava overenou verzi");
}

# --- tests.yml: kazda zmena, bez publikace ---
like($TESTS, qr/^  pull_request:/m, 'tests.yml: bezi u pull requestu');
unlike($TESTS, qr/--push\b|docker\/login-action|packages: write/, 'tests.yml: nic nepublikuje');
foreach my $wf ([images => $IMAGES], [tests => $TESTS]) {
    like($wf->[1], qr{^        run: bash t/run\.sh$}m, "$wf->[0].yml: spousti celou sadu testu");
    like($wf->[1], qr{PWE_TEST_DB: mariadb\n        run: bash t/run\.sh t/54-docs-web\.t}, "$wf->[0].yml: weby z dokumentace s databazi");
    my @uses = $wf->[1] =~ /uses: (\S+)/g;
    ok(@uses && !(grep { !/\@[0-9a-f]{40}\z/ } @uses), "$wf->[0].yml: akce jsou pripnute na commit") or diag("@uses");
}

# --- krok Version doopravdy ---
SKIP: {
    my ($bash) = grep { -x $_ } map { "$_/bash" } grep { length } split(/:/, $ENV{'PATH'} || ''), '/bin';
    skip 'chybi bash nebo git', 1 unless ($bash and `git --version 2>/dev/null` =~ /^git version/);
    my $dir = tempdir(CLEANUP => 1);
    my $sh  = sub { my ($cmd) = @_; my $o = `cd '$dir' && { $cmd\n} 2>&1`; return ($? >> 8, $o); };
    my $git = 'git -c user.name=t -c user.email=t@example.org -c commit.gpgsign=false -c tag.gpgsign=false';
    my ($rc, $out) = $sh->("git init -q -b hlavni . && echo 1.2.0 > VERSION && git add VERSION && $git commit -q -m a && git tag 1.2.0 && git tag 1.1.9"
        . " && git update-ref refs/remotes/origin/hlavni HEAD && git checkout -q -b vedlejsi && $git commit -q --allow-empty -m b");
    is($rc, 0, 'docasny repozitar') or diag($out);
    open(my $fh, '>', "$dir/krok.sh") or die $!;
    print $fh step_run($IMAGES, 'Version');
    close($fh);
    my $run = sub {
        my ($tag, $rev) = @_;
        unlink("$dir/out");
        my ($c, $o) = $sh->("GITHUB_REF_NAME='$tag' GITHUB_SHA=\$(git rev-parse $rev) GITHUB_OUTPUT='$dir/out' DEFAULT_BRANCH=hlavni OWNER=Kukam '$bash' krok.sh");
        return ($c, $o, slurp("$dir/out"));
    };
    my ($c, $o, $res) = $run->('1.2.0', 'hlavni');
    is($c, 0, 'krok Version: tag odpovida VERSION a hlavni vetvi') or diag($o);
    is($res, "version=1.2.0\nregistry=ghcr.io/kukam\nlatest=true\n", '... verze, registr malymi pismeny, nejvyssi verze dostane latest');
    ($c, $o) = $run->('1.1.9', 'hlavni');
    isnt($c, 0, 'krok Version: tag, ktery neodpovida souboru VERSION, skonci chybou');
    ($c, $o) = $run->('1.2.0', 'vedlejsi');
    isnt($c, 0, 'krok Version: tag mimo hlavni vetev skonci chybou');
    like($o, qr/neukazuje na commit vetve hlavni/, '... s vysvetlenim');
    $sh->('git tag 1.10.0');
    ($c, $o, $res) = $run->('1.2.0', 'hlavni');
    like($res, qr/^latest=false$/m, 'krok Version: oprava starsi rady tag latest nedostane');
}

done_testing();
