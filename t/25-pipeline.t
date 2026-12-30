#!/usr/bin/env perl
# Workflow GitHub Actions a definice image: kazda zmena se testuje, nova verze v hlavni vetvi navic vyda image
# (jen knihovny, hlida t/14-images.t), tag a release. Kroky, ktere rozhoduji o vydani a skladaji text release, se
# spousti doopravdy v docasnem repozitari. Test nic nestavi a k registru ani ke GitHubu se nepripojuje.
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Temp qw(tempdir);
use lib "$FindBin::Bin/lib";
use PWE::TestEnv;

my $ROOT = PWE::TestEnv::root();
sub slurp { my ($f) = @_; open(my $fh, '<', $f) or return ''; local $/; my $s = <$fh>; close($fh); return defined($s) ? $s : ''; }

my $CI   = slurp("$ROOT/.github/workflows/ci.yml");
my $BAKE = slurp("$ROOT/docker/bake.hcl");
plan skip_all => '.github nebo docker/bake.hcl neni k dispozici' unless (length($CI) && length($BAKE));

sub job { my ($name) = @_; my ($b) = $CI =~ /^  \Q$name\E:\n(.*?)(?=^  \w+:\n|\z)/ms; return defined($b) ? $b : ''; }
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

# --- ci.yml: co kdy bezi ---
my %job = map { $_ => job($_) } qw(tests version images release);
my ($on) = $CI =~ /^on:\n((?:  [^\n]*\n|\n)+)/m;
is($on, "  push:\n    branches:\n      - '**'\n      - '!dependabot/**'\n  pull_request:\n\n", 'ci.yml: bezi pro kazdou vetev a pull request');
unlike($job{'tests'}, qr/^    (?:if|needs):/m, 'testy bezi vzdy');
like($job{'version'}, qr/^    if: github\.event_name == 'push' && github\.ref_name == github\.event\.repository\.default_branch$/m, 'vydani: jen push do hlavni vetve');
like($job{'images'}, qr/^    needs: \[tests, version\]\n    if: needs\.version\.outputs\.release == 'true'$/m, 'image: az po testech a jen u nove verze');
like($job{'release'}, qr/^    needs: \[version, images\]$/m, 'tag a release: az po image');
unlike($job{'release'}, qr/^    if:/m, '... a jen kdyz image vznikly');
unlike($CI, qr/continue-on-error|always\(\)|!cancelled\(\)/, 'selhani kroku vydani zastavi');
like($CI, qr/^  cancel-in-progress: \$\{\{ github\.ref_name != github\.event\.repository\.default_branch \}\}$/m, 'vydani neprerusi dalsi commit');

# --- opravneni a akce ---
like($CI, qr/^permissions:\n  contents: read\n\n/m, 'vychozi opravneni jen pro cteni');
is(join(' ', grep { $job{$_} =~ /packages: write/ } sort keys %job), 'images', 'zapis do registru ma jen job images');
is(join(' ', grep { $job{$_} =~ /contents: write/ } sort keys %job), 'release', 'zapis do repozitare ma jen job release');
unlike($job{'tests'}, qr/--push\b|docker\/login-action/, 'testy nic nepublikuji');
my @uses = $CI =~ /uses: (\S+)/g;
ok(@uses && !(grep { !/\@[0-9a-f]{40}\z/ } @uses), 'akce jsou pripnute na commit') or diag("@uses");

# --- testy a image ---
like($job{'tests'}, qr{^        run: bash t/run\.sh$}m, 'cela sada testu');
like(step_block($job{'tests'}, 'Release steps test'), qr{run: prove -I\. -It/lib t/25-pipeline\.t$}m, 'kroky vydani se zkousi na runneru, kde je git');
like($job{'tests'}, qr{PWE_TEST_DB: mariadb\n        run: bash t/run\.sh t/54-docs-web\.t}, 'weby z dokumentace s databazi');
my @steps = step_names($job{'images'});
is(join('|', map { (split(/ /, $_))[0] } @steps[-3 .. -1]), 'Build|Login|Publish', 'image: sestaveni vsech, pak prihlaseni a publikace') or diag("@steps");
is(scalar(() = $CI =~ /--push\b/g), 1, 'publikuje jediny krok');
foreach my $s (grep { /^(?:Build|Publish)/ } @steps) {
    like(step_block($job{'images'}, $s), qr{linux/amd64,linux/arm64}, "krok '$s': obe platformy");
    unlike(step_block($job{'images'}, $s), qr/bake[^\n]*(?:base|mariadb|mysql|postgres|debugger)/, "krok '$s': vsechny image (skupina default)");
}
like(step_run($job{'release'}, 'Tag and release'), qr/^gh release create "v\$VERSION" --target "\$GITHUB_SHA"/m, 'tag vX.Y.Z vznikne s releasem na otestovanem commitu');
like(step_block($job{$_}, 'Checkout'), qr/fetch-depth: 0/, "job $_: checkout s historii a tagy") foreach (qw(version release));

# --- kroky Version a Notes doopravdy ---
SKIP: {
    my ($bash) = grep { -x $_ } map { "$_/bash" } grep { length } split(/:/, $ENV{'PATH'} || ''), '/bin';
    skip 'chybi bash nebo git', 1 unless ($bash and `git --version 2>/dev/null` =~ /^git version/);
    my $dir = tempdir(CLEANUP => 1);
    my $sh  = sub { my ($cmd) = @_; my $o = `cd '$dir' && { $cmd\n} 2>&1`; return ($? >> 8, $o); };
    my $git = 'git -c user.name=t -c user.email=t@example.org -c commit.gpgsign=false -c tag.gpgsign=false';
    foreach my $s (['version', 'Version'], ['release', 'Notes']) {
        open(my $fh, '>', "$dir/$s->[1].sh") or die $!;
        print $fh step_run($job{$s->[0]}, $s->[1]);
        close($fh);
    }
    my $version = sub {
        unlink("$dir/out");
        my ($c, $o) = $sh->("GITHUB_OUTPUT='$dir/out' OWNER=Kukam '$bash' Version.sh");
        return ($c, $o, slurp("$dir/out"));
    };
    my $notes = sub {
        my ($v) = @_;
        my ($c, $o) = $sh->("GITHUB_SHA=\$(git rev-parse HEAD) RUNNER_TEMP='$dir' VERSION=$v REGISTRY=ghcr.io/kukam REPOSITORY=https://example.org/PWE '$bash' Notes.sh");
        is($c, 0, "krok Notes: $v") or diag($o);
        return slurp("$dir/notes.md");
    };
    my $commit = sub { my ($v, @m) = @_; return "echo $v > VERSION && git add VERSION && $git commit -q " . join(' ', map { "-m '$_'" } @m); };

    my ($rc, $out) = $sh->("git init -q -b hlavni . && " . $commit->('1.2.0', 'First version', 'Body text.', 'Co-authored-by: X <x@example.org>')
        . " && $git commit -q --allow-empty -m 'Later fix'");
    is($rc, 0, 'docasny repozitar') or diag($out);
    my ($c, $o, $res) = $version->();
    is($c, 0, 'krok Version: verze bez tagu') or diag($o);
    is($res, "version=1.2.0\nrelease=true\nlatest=true\nregistry=ghcr.io/kukam\n", '... se vyda, registr malymi pismeny');
    my $n = $notes->('1.2.0');
    like($n, qr/\A## First version\n\nBody text\.\n/, '... text je zprava commitu, ktery zmenil VERSION');
    unlike($n, qr/Later fix|Co-authored-by/i, '... bez pozdejsich commitu a bez adres spoluautoru');
    like($n, qr{`ghcr\.io/kukam/pwe-\{base,mariadb,mysql,postgres,debugger\}:1\.2\.0`}, '... s nazvy image');
    like($n, qr{\(https://example\.org/PWE/blob/v1\.2\.0/CHANGELOG\.md\)}, '... a s odkazem na CHANGELOG');

    $sh->('git tag v1.2.0');
    ($c, $o, $res) = $version->();
    like($res, qr/^release=false$/m, 'krok Version: verze s tagem se znovu nevydava');

    ($rc, $out) = $sh->("git checkout -q -b vetev && $git commit -q --allow-empty -m 'Add feature' -m 'Why it matters.' && " . $commit->('1.3.0', 'Release 1.3.0')
        . " && git checkout -q hlavni && $git merge -q --no-ff -m 'Merge pull request #1' vetev");
    is($rc, 0, 'slouceni vetve') or diag($out);
    $n = $notes->('1.3.0');
    like($n, qr/\A## Add feature\n\nWhy it matters\.\n.*^## Release 1\.3\.0$/ms, 'krok Notes: u merge commitu zpravy commitu vetve od nejstarsi');
    unlike($n, qr/Merge pull request|First version/, '... bez merge commitu a starsich verzi');

    $sh->('git tag v1.10.0');
    ($c, $o, $res) = $version->();
    like($res, qr/^release=true\nlatest=false$/m, 'krok Version: nizsi nez nejvyssi vydana verze latest nedostane');
    $sh->('echo 1.3 > VERSION');
    ($c, $o) = $version->();
    isnt($c, 0, 'krok Version: jiny tvar nez X.Y.Z skonci chybou');
}

done_testing();
