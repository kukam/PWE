#!/usr/bin/env perl
# Weby sestavene z dokumentace. Priklady v docs/ jsou uplne: bloky oznacene komentarem "pwe-web" (prikaz
# generatoru, uplny soubor, uprava souboru, tabulka overeni - popis v PWE::DocsWeb) davaji dohromady cele weby.
# Test je z dokumentace sestavi stejnymi nastroji, jake dokumentace uvadi, a overi, ze funguji:
#   1. knihovna PWE::DocsWeb: cteni znacek, upravy souboru (diff), chybne zapsane bloky,
#   2. dokumentace: znacky jsou citelne, obsahuje ocekavane weby, rozcestnik ukazek odkazuje na kazdou kapitolu,
#   3. sestaveni kazdeho webu a konvence jeho souboru (POD, KOMODO, texty ve vsech jazycich, escapovani,
#      formulare s tokenem proti CSRF, kontrola PWE/tools/check-webapp.pl),
#   4. web bez databaze za behu: kazdy radek tabulek overeni je request enginu v rezimu CGI,
#   5. weby s databazi za behu - jen s promennou PWE_TEST_DOCS_DB=<profil>:<host> (make test-db): databaze
#      pwe1, pwe2, ... (uzivatel a heslo "pwe") musi byt prazdne, kazdy web dostane jednu,
#   6. nastroj PWE/tools/docs-web.pl.
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Basename qw(dirname basename);
use File::Find ();
use File::Path qw(remove_tree make_path);
use lib "$FindBin::Bin/lib";
use lib "$FindBin::Bin/../tools/lib";
use PWE::TestEnv;
use PWE::ToolEnv qw(run_cgi parse_response);
use PWE::DocsWeb;

plan skip_all => 'chybi Template / CGI::Fast (spust v kontejneru: make test, tj. PWE/tools/run-tests.sh)' unless (eval { require Template; require CGI::Fast; require Class::Inspector; 1 });

PWE::TestEnv::clean_env();
my $LIVE_DB = $ENV{'PWE_TEST_DOCS_DB'};
my $ROOT    = PWE::TestEnv::root();    # koren enginu (adresar PWE/ v koreni repozitare)
my $REPO    = dirname($ROOT);
my $TOOLS   = "$ROOT/tools";
my $DOCS    = "$REPO/docs";
plan skip_all => "dokumentace neni k dispozici ($DOCS)" unless (-d "$DOCS/ukazky");

my $base = PWE::TestEnv::app() . "ramdisk/webapps54";
remove_tree($base);
make_path($base);

# weby, ktere dokumentace obsahuje: nazev => ma databazi
my %WEBS = ('ukazky.web' => 0, 'ukazky-db.web' => 1, 'ukoly.web' => 1);

sub run_tool {
    my (@args) = @_;
    my $cmd = join(' ', map { (my $a = $_) =~ s/'/'\\''/g; "'$a'" } ($^X, @args)) . ' 2>&1';
    my $out = `$cmd`;
    return ($? >> 8, $out);
}
sub slurp { my ($f) = @_; open(my $fh, '<', $f) or return ''; local $/; my $s = <$fh>; close($fh); return (defined($s) ? $s : ''); }
sub spew { my ($f, $s) = @_; make_path(dirname($f)); open(my $fh, '>', $f) or die "$f: $!"; print $fh $s; close($fh); return $f; }
sub files_under {
    my ($dir) = @_;
    my @files;
    return () unless (-d $dir);
    File::Find::find({no_chdir => 1, wanted => sub { push(@files, substr($_, length($dir) + 1)) if (-f $_); }}, $dir);
    return sort @files;
}

# =============================================================================================
# 1. knihovna PWE::DocsWeb
# =============================================================================================
{
    my $md = spew("$base/lib/a.md", join("\n",
        '# Nadpis', '',
        '<!-- pwe-web: t.web | prikaz -->', '```bash', '# komentar', 'make new WEB=t.web ARGS=\'--title "Muj web" --lang CZE,EN\'', '```', '',
        'Text s `<!-- pwe-web: t.web | soubor x -->` uvnitr radku neni znacka.', '',
        '<!-- pwe-web: t.web | soubor Pages/a/a.html -->', '```html', '<p>[% x | html %]</p>', '', '```', '',
        '<!-- pwe-web: t.web | uprava conf/web.conf -->', '```diff', ' a', '-b', '+B', '```', '',
        '<!-- pwe-web: t.web | overeni -->',
        '| Request | Stav | Odpoved obsahuje | Odpoved neobsahuje |', '| --- | --- | --- | --- |',
        '| `page=a&func=b` | 200 | `<h1>A</h1>` `x \\| y` | `chyba` |',
        '| `POST page=a&func=save&x=1` bez tokenu | 403 | | |',
        '| `GET page=a` novy navstevnik | 404 | |',
        '', 'Zapis znacky v ukazce:', '', '````markdown', '<!-- pwe-web: t.web | soubor Pages/b/b.html -->', '```html', '<p>b</p>', '```', '````', '',
        '<!-- pwe-web: t.web | soubor Pages/c/README.md -->', '````markdown', '```', 'blok v souboru', '```', '````', '',
        'konec', ''));
    my @steps = PWE::DocsWeb::scan($md);
    is(join(' ', map { $_->{'kind'} } @steps), 'prikaz soubor uprava overeni soubor', 'scan: bloky v poradi souboru; znacka uvnitr bloku kodu se necte');
    is($steps[4]->{'text'}, "```\nblok v souboru\n```\n", 'scan: soubor s blokem kodu uvnitr (delsi ohraniceni)');
    is($steps[1]->{'path'}, 'Pages/a/a.html', 'scan: cesta souboru');
    is($steps[1]->{'text'}, "<p>[% x | html %]</p>\n\n", 'scan: obsah bloku vcetne prazdneho radku na konci');
    is($steps[2]->{'text'}, " a\n-b\n+B\n", 'scan: obsah bloku upravy');
    is($steps[0]->{'line'}, 3, 'scan: cislo radku znacky');
    is_deeply([PWE::DocsWeb::webs(@steps)], ['t.web'], 'webs: web zalozeny prikazem make new');
    my @rows = @{$steps[3]->{'rows'}};
    is(scalar(@rows), 3, 'scan: tri radky tabulky overeni');
    is_deeply([@{$rows[0]}{qw(method request status notoken fresh)}], ['GET', 'page=a&func=b', 200, 0, 0], 'overeni: GET');
    is_deeply($rows[0]->{'has'}, ['<h1>A</h1>', 'x | y'], 'overeni: vic useku v bunce, svislitko se zpetnym lomitkem');
    is_deeply($rows[0]->{'hasnt'}, ['chyba'], 'overeni: zakazany usek');
    is_deeply([@{$rows[1]}{qw(method request status notoken)}], ['POST', 'page=a&func=save&x=1', 403, 1], 'overeni: POST bez tokenu');
    is_deeply([@{$rows[2]}{qw(method request status fresh)}], ['GET', 'page=a', 404, 1], 'overeni: novy navstevnik, tri sloupce');

    my %bad = (
        'neznamy druh'           => "<!-- pwe-web: t.web | smazat x -->\n```\n```\n",
        'znacka bez bloku'       => "<!-- pwe-web: t.web | soubor a.txt -->\n\n```\nx\n```\n",
        'neukonceny blok'        => "<!-- pwe-web: t.web | soubor a.txt -->\n```\nx\n",
        'soubor bez cesty'       => "<!-- pwe-web: t.web | soubor -->\n```\nx\n```\n",
        'cesta mimo web'         => "<!-- pwe-web: t.web | soubor ../a.txt -->\n```\nx\n```\n",
        'absolutni cesta'        => "<!-- pwe-web: t.web | soubor /etc/passwd -->\n```\nx\n```\n",
        'cesta s teckami'        => "<!-- pwe-web: t.web | soubor Pages/../../a -->\n```\nx\n```\n",
        'nesrozumitelna znacka'  => "<!-- pwe-web: t.web soubor a.txt -->\n```\nx\n```\n",
        'overeni bez tabulky'    => "<!-- pwe-web: t.web | overeni -->\n\ntext\n",
        'overeni: spatny stav'   => "<!-- pwe-web: t.web | overeni -->\n| a | b | c |\n| --- | --- | --- |\n| `page=a` | ok | |\n",
        'overeni: bez apostrofu' => "<!-- pwe-web: t.web | overeni -->\n| a | b | c |\n| --- | --- | --- |\n| page=a | 200 | |\n",
        'overeni: poznamka'      => "<!-- pwe-web: t.web | overeni -->\n| a | b | c |\n| --- | --- | --- |\n| `page=a` jinak | 200 | |\n",
    );
    foreach my $name (sort keys %bad) {
        my $f = spew("$base/lib/bad.md", $bad{$name});
        ok(!defined(eval { [PWE::DocsWeb::scan($f)] }) && $@ =~ /\ADocsWeb: \Q$f\E:\d+: /, "scan: $name -> chyba s mistem v dokumentaci") or diag($@);
    }

    my $text = "a\nb\nc\n\nd\nb2\n";
    is(PWE::DocsWeb::apply_diff($text, " a\n-b\n+B\n+B2\n c\n", 'x'), "a\nB\nB2\nc\n\nd\nb2\n", 'apply_diff: nahrada radku s kontextem');
    is(PWE::DocsWeb::apply_diff($text, " c\n\n+novy\n d\n", 'x'), "a\nb\nc\n\nnovy\nd\nb2\n", 'apply_diff: prazdny radek je kontext');
    is(PWE::DocsWeb::apply_diff($text, " a\n+x\n@@\n-b2\n", 'x'), "a\nx\nb\nc\n\nd\n", 'apply_diff: dve mista oddelena @@');
    is(PWE::DocsWeb::apply_diff("x [% a %] (b)\n", "-x [% a %] (b)\n+y\n", 'x'), "y\n", 'apply_diff: text se hleda doslova, ne jako regularni vyraz');
    foreach my $c (['kontext v souboru neni', " z\n+x\n"], ['misto je v souboru dvakrat', "-b\n+x\n", "b\nb\n"], ['nic nemeni', " a\n"], ['jen pridani bez kontextu', "+x\n"],
        ['radek bez znaku', " a\nb\n"], ['prazdna uprava', ""]) {
        my ($name, $diff, $content) = @{$c};
        ok(!defined(eval { PWE::DocsWeb::apply_diff((defined($content) ? $content : $text), $diff, 'misto:1') }) && $@ =~ /\ADocsWeb: misto:1: /, "apply_diff: $name -> chyba") or diag($@);
    }

    # sestaveni: prikaz pro jiny web, neznamy prikaz, uprava souboru, ktery neni
    my $new = "<!-- pwe-web: t.web | prikaz -->\n```bash\nmake new WEB=t.web\n```\n";
    my %build_bad = (
        'prikaz pro jiny web'       => ["<!-- pwe-web: t.web | prikaz -->\n```bash\nmake new WEB=jiny.web\n```\n", qr/prikaz je pro web 'jiny\.web'/],
        'jiny prikaz nez make'      => ["<!-- pwe-web: t.web | prikaz -->\n```bash\ntouch $base/lib/spusteno\n```\n", qr/smi byt jen 'make new \.\.\.' a 'make module \.\.\.'/],
        'jiny cil make'             => ["<!-- pwe-web: t.web | prikaz -->\n```bash\nmake run WEB=t.web\n```\n", qr/smi byt jen/],
        'make module bez NAME'      => ["$new<!-- pwe-web: t.web | prikaz -->\n```bash\nmake module TYPE=page WEB=t.web\n```\n", qr/make module potrebuje TYPE a NAME/],
        'make module pred make new' => ["<!-- pwe-web: t.web | prikaz -->\n```bash\nmake module TYPE=page WEB=t.web NAME=a\n```\n", qr/web jeste neexistuje/],
        'selhani generatoru'        => ["$new<!-- pwe-web: t.web | prikaz -->\n```bash\nmake module TYPE=page WEB=t.web NAME=1a\n```\n", qr/prikaz selhal \(kod \d+\)/],
        'uprava bez souboru'        => ["$new<!-- pwe-web: t.web | uprava nic.txt -->\n```diff\n-a\n+b\n```\n", qr/uprava souboru nic\.txt, ktery ve webu neni/],
        'uprava, ktera nesedi'      => ["$new<!-- pwe-web: t.web | uprava conf/web.conf -->\n```diff\n-tento radek v souboru neni\n+b\n```\n", qr/je v souboru 0x/],
        'soubor pred make new'      => ["<!-- pwe-web: t.web | soubor a.txt -->\n```\nx\n```\n", qr/web jeste neexistuje/],
    );
    my $n = 0;
    foreach my $name (sort keys %build_bad) {
        $n++;
        my ($text, $rx) = @{$build_bad{$name}};
        my $f = spew("$base/lib/build.md", $text);
        my @s = PWE::DocsWeb::scan($f);
        ok(!defined(eval { PWE::DocsWeb::build(web => 't.web', dir => "$base/lib/t$n.web", steps => \@s) }) && $@ =~ /\ADocsWeb: \Q$f\E:\d+: / && $@ =~ $rx, "build: $name -> chyba s mistem v dokumentaci") or diag($@);
    }
    ok(!-e "$base/lib/spusteno", 'build: jiny prikaz nez make new a make module se nespousti');

    # dobry pripad: generator, uplny soubor, uprava; adresar, ktery existuje, se neprepise
    my $f = spew("$base/lib/ok.md", $new . "<!-- pwe-web: t.web | prikaz -->\n```bash\n# stranka\nmake module TYPE=page WEB=t.web NAME=prvni ARGS='--site Default'\n```\n"
        . "<!-- pwe-web: t.web | soubor Pages/prvni/dalsi/a.txt -->\n```\nprvni radek\n```\n<!-- pwe-web: t.web | uprava Pages/prvni/dalsi/a.txt -->\n```diff\n-prvni radek\n+druhy radek\n```\n");
    my @s = PWE::DocsWeb::scan($f);
    my @log;
    is(eval { PWE::DocsWeb::build(web => 't.web', dir => "$base/lib/ok.web/", steps => \@s, log => sub { push(@log, $_[0]); }) }, 4, 'build: ctyri kroky') or diag($@);
    ok(-f "$base/lib/ok.web/conf/web.conf" && -f "$base/lib/ok.web/Pages/prvni/prvni.pm", 'build: web z generatoru a stranka z make module');
    is(slurp("$base/lib/ok.web/Pages/prvni/dalsi/a.txt"), "druhy radek\n", 'build: soubor v novem podadresari a jeho uprava');
    is(scalar(@log), 4, 'build: funkce log dostane kazdy krok');
    ok(!defined(eval { PWE::DocsWeb::build(web => 't.web', dir => "$base/lib/ok.web", steps => \@s) }) && $@ =~ /uz existuje/, 'build: existujici adresar -> chyba');
    ok(!defined(eval { PWE::DocsWeb::build(web => 'jiny.web', dir => "$base/lib/jiny.web", steps => \@s) }) && $@ =~ /nema zadny krok webu jiny\.web/, 'build: web, ktery dokumentace nema -> chyba');

    # ovladac databaze z volby db nahradi ovladac z dokumentace
    $f = spew("$base/lib/db.md", "<!-- pwe-web: d.web | prikaz -->\n```bash\nmake new WEB=d.web ARGS='--db mariadb --title \"Web \$\$1\"'\n```\n");
    @s = PWE::DocsWeb::scan($f);
    ok(eval { PWE::DocsWeb::build(web => 'd.web', dir => "$base/lib/d1.web", steps => \@s); 1 } && readlink("$base/lib/d1.web/conf/database.conf") eq 'mariadb.conf', 'build: web s databazi podle dokumentace (mariadb)') or diag($@);
    ok(eval { PWE::DocsWeb::build(web => 'd.web', dir => "$base/lib/d2.web", steps => \@s, db => 'postgres'); 1 } && readlink("$base/lib/d2.web/conf/database.conf") eq 'postgres.conf', 'build: volba db sestavi web pro jinou databazi (postgres)') or diag($@);
    like(slurp("$base/lib/d1.web/conf/web.conf"), qr/Web \$1/, 'build: zdvojeny dolar z prikazu make je jeden dolar');
}

# =============================================================================================
# 2. dokumentace
# =============================================================================================
my @FILES = PWE::DocsWeb::doc_files();
my @STEPS = eval { PWE::DocsWeb::scan(@FILES) };
is($@, '', 'dokumentace: vsechny znacky pwe-web jsou citelne') or BAIL_OUT('dokumentaci nelze precist');
is_deeply([sort(PWE::DocsWeb::webs(@STEPS))], [sort keys %WEBS], 'dokumentace obsahuje weby ' . join(', ', sort keys %WEBS));
{
    my %unknown = map { $_->{'web'} => 1 } grep { !exists($WEBS{$_->{'web'}}) } @STEPS;
    is_deeply([sort keys %unknown], [], 'dokumentace: kazda znacka patri k webu zalozenemu prikazem make new');
    foreach my $web (sort keys %WEBS) {
        my @checks = grep { $_->{'web'} eq $web and $_->{'kind'} eq 'overeni' } @STEPS;
        my $rows = 0;
        $rows += scalar(@{$_->{'rows'}}) foreach (@checks);
        cmp_ok($rows, '>=', 10, "$web: tabulky overeni maji $rows requestu");
    }

    # rozcestnik ukazek: kazda kapitola je v nem odkazana, kazda kapitola stranky ma tabulku overeni
    my $index = slurp("$DOCS/ukazky/README.md");
    my @chapters = map { basename($_) } grep { !/README\.md\z/ } glob("$DOCS/ukazky/*.md");
    cmp_ok(scalar(@chapters), '>=', 16, 'docs/ukazky: kapitoly ukazek (' . scalar(@chapters) . ')');
    is_deeply([grep { index($index, "]($_)") < 0 } @chapters], [], 'docs/ukazky/README.md odkazuje na kazdou kapitolu');
    my %checked = map { basename($_->{'file'}) => 1 } grep { $_->{'kind'} eq 'overeni' } @STEPS;
    is_deeply([grep { !$checked{$_} } @chapters], [], 'docs/ukazky: kazda kapitola ma tabulku overeni');

    # znacka je v dokumentaci neviditelna: kazdy radek se "pwe-web:" je cely komentar HTML
    # znacka je cely radek v jednotnem zapisu (jinak by ji sestaveni mlcky preskocilo); zminka v textu je
    # v obracenych apostrofech, ukazka zapisu v bloku kodu
    my %marked = map { ("$_->{'file'}:$_->{'line'}" => 1) } @STEPS;
    my @loose;
    foreach my $f (@FILES) {
        my ($n, $fence) = (0, undef);
        foreach my $line (split(/\n/, slurp($f))) {
            $n++;
            if ($marked{"$f:$n"}) { push(@loose, "$f:$n") unless ($line =~ /\A<!-- pwe-web: \S+ \| \S+(?: \S+)? -->\z/); next; }
            if (defined($fence)) { undef($fence) if ($line =~ /\A\Q$fence\E`*\s*\z/); next; }
            if ($line =~ /\A(`{3,})/) { $fence = $1; next; }
            push(@loose, "$f:$n") if ($line =~ /pwe-web:/ and $line !~ /`[^`]*pwe-web:[^`]*`/);
        }
    }
    is_deeply(\@loose, [], 'dokumentace: znacky pwe-web maji jednotny zapis') or diag(join("\n", @loose));
}

# =============================================================================================
# 3. sestaveni webu a konvence jejich souboru
# =============================================================================================
my ($live_profile, $live_host) = (defined($LIVE_DB) and $LIVE_DB =~ /\A(mariadb|mysql|postgres):([\w.-]+)\z/) ? ($1, $2) : ();
my %DIR;
foreach my $web (sort keys %WEBS) {
    my $dir = "$base/$web";
    my $n = eval { PWE::DocsWeb::build(web => $web, dir => $dir, steps => \@STEPS, ($WEBS{$web} && $live_profile ? (db => $live_profile) : ())) };
    ok(defined($n), "$web: sestaven z dokumentace" . (defined($n) ? " ($n kroku)" : '')) or do { diag($@); next; };
    $DIR{$web} = $dir;
    is((-e "$dir/conf/database.conf" ? 1 : 0), $WEBS{$web}, "$web: " . ($WEBS{$web} ? 'web s databazi' : 'web bez databaze'));

    my ($rc, $out) = run_tool("$TOOLS/check-webapp.pl", $dir, ($WEBS{$web} ? ('--static') : ()));
    is($rc, 0, "$web: check-webapp.pl" . ($WEBS{$web} ? ' --static' : '')) or diag($out);
    like($out, qr/^---- VYSLEDEK: bez chyb, 0 varovani$/m, "$web: kontrola webu bez chyb a bez varovani") or diag($out);

    # soubory modulu webu; %doc = soubory, jejichz uplny obsah je v dokumentaci (ostatni jsou vystup generatoru,
    # ktery hlidaji testy nastroju) - pro ne plati i pravidla o POD, vystupu sablon a navratove hodnote akci
    my @files = grep { m{\A(?:Pages|Services|Sites|Entities)/} } files_under($dir);
    my %doc   = map { $_->{'path'} => 1 } grep { $_->{'web'} eq $web and $_->{'kind'} eq 'soubor' } @STEPS;
    my @langs = map { /"(\w+)"/g } (slurp("$dir/conf/web.conf") =~ /^\s*languages\s*=>\s*\[([^\]]*)\]/m);
    cmp_ok(scalar(@langs), '>=', 1, "$web: jazyky webu (@langs)");
    my (@bad_rb, @bad_keys, @bad_ascii, @bad_pod, @bad_komodo, @bad_use, @bad_rx, @bad_sql, @bad_bs3, @bad_print, @bad_form, @bad_inline, @bad_pair, @bad_used, @bad_return);
    my %keys;
    my $str = qr/"(?:[^"\\]|\\.)*"/;
    foreach my $f (@files) {
        my $text = slurp("$dir/$f");
        if ($f =~ m{/rb(?:_\w+)?\.tmpl\z}) {
            push(@bad_rb, $f) unless ($text =~ /\n\n\z/ or !length($text));
            $keys{$f} = {map { $_ => 1 } $text =~ /^\[% SET (rb\.[\w.]+) = \[?"/mg};
            push(@bad_keys, "$f: $_") foreach (grep { /\S/ and !/\A\[% SET rb\.[\w.]+ = (?:$str|\[$str(?:, $str)*\]) %\]\z/ and !/\A\[% #[^%]*%\]\z/ } split(/\n/, $text));
            next;
        }
        if ($f =~ /\.pm\z/) {
            push(@bad_ascii, $f)  if ($text =~ /[^\x00-\x7f]/);
            push(@bad_komodo, $f) unless ($text =~ /^sub KOMODO \{\n    return;\n/m);
            (my $live = $text) =~ s/^sub KOMODO \{\n    return;\n.*?^\}\n//ms;    # modul bez mrtveho bloku pro IDE
            push(@bad_use, $f)    if ($live =~ /^\s*(?:use|require)\s+(?:Libs|Pages|Services|Sites|Entities)::/m);
            next unless ($doc{$f});
            push(@bad_pod, "$f: NAME") unless ($text =~ /^=head1 NAME\n\n\S+ - /m);
            foreach my $sub ($text =~ /^sub (\w+)/mg) {
                next if ($sub eq 'KOMODO');
                push(@bad_pod, "$f: $sub") unless ($text =~ /^=head2 B<\[(?:Public|Private)\] \Q$sub\E\([^\n]*\)>\n\n(?:    [^\n]*\n|\n)+=cut\n\n(?:# [^\n]*\n)*sub \Q$sub\E\b/m);
            }
            push(@bad_rx, "$f: $_") foreach (grep { !/\Aqr\/\\A.*\\z\/[a-z]*\z/ } $text =~ /(qr\/[^\n]*?\/[a-z]*)[\],;)]/g);
            # SQL jen z pevnych retezcu: zadna promenna v retezci predanem databazi
            foreach my $line (grep { /->(?:select|insert|update|delete)\(|\b(?:query|where)\s*=>/ } split(/\n/, $text)) {
                push(@bad_sql, "$f: $line") if (grep { /[\$\@]/ } $line =~ /"((?:[^"\\]|\\.)*)"/g);
            }
            # akce konci prikazem return: nahodna navratova hodnota 400-599 by pripojila chybovou stranku
            if ($f =~ m{\APages/}) {
                my @subs = $text =~ /^(sub \w+ \{\n.*?^\})/msg;
                push(@bad_return, map { /^sub (\w+)/ ? "$f: $1" : () } grep { !/^sub (?:new|KOMODO|Site_\w+|Service_\w+|get\w+|is_\w+|_\w+) / and !/\n    return\b[^\n]*\n(?:(?:        [^\n]*|    \);)\n)*\}\z/ } @subs);
            }
            next;
        }
        next unless ($f =~ /\.html\z/ and $doc{$f});
        push(@bad_bs3, $f) if ($text =~ /btn-default|panel-|form-group|control-label|glyphicon|data-toggle=|data-dismiss=|sr-only|class="close"|\$\(window\)\.load/);
        push(@bad_inline, $f) if ($text =~ /<script(?![^>]*\bsrc=)(?![^>]*type="application\/json")[^>]*>|<style\b|\sstyle="|\son(?:click|submit|change|load)=/i);
        # vystup sablony: hodnota jde pres filtr; bez filtru jen texty rb a hotove bloky HTML
        foreach my $d ($text =~ /\[%\s*(.*?)\s*%\]/gs) {
            next if ($d =~ /\A(?:#|IF\b|ELSE\b|ELSIF\b|END\b|UNLESS\b|FOREACH\b|INCLUDE\b|PROCESS\b|WRAPPER\b|SET\b|SWITCH\b|CASE\b|NEXT\b|LAST\b|BLOCK\b|FILTER\b|\w+ = )/);
            next if ($d =~ /\|\s*(?:html|uri|attr|js|json|number|money|date)\b/ or $d =~ /\A(?:rb\.[\w.\$]+|content|messenger|print_main|[\w.]+\.size|'[^'\$]*'(?: (?:IF|UNLESS) [\w.]+)?)\z/);
            push(@bad_print, "$f: [% $d %]");
        }
        foreach my $form ($text =~ /(<form\b.*?<\/form>)/gs) {
            next unless ($form =~ /\bmethod="post"/i);
            push(@bad_form, "$f: bez tokenu") unless ($form =~ /\[% INCLUDE templates\/csrf\.html %\]/ or $form =~ /name="csrf_token"/);
            push(@bad_form, "$f: bez page") unless ($form =~ /name="page" value="\w+"/);
        }
    }
    foreach my $f (grep { m{/rb\.tmpl\z} } sort keys %keys) {
        foreach my $lang (@langs[1 .. $#langs]) {
            (my $other = $f) =~ s/rb\.tmpl\z/rb_$lang.tmpl/;
            push(@bad_pair, $other) unless (ref($keys{$other}) and join(' ', sort keys %{$keys{$other}}) eq join(' ', sort keys %{$keys{$f}}));
        }
    }
    # texty pouzite v sablone stranky nebo jako klic zpravy validace jsou v rb souborech stranky, sluzeb a vzhledu
    my %shared = map { %{$keys{$_}} } grep { m{\A(?:Services|Sites|Entities)/[^/]+/rb\.tmpl\z} } keys %keys;
    foreach my $page (map { m{\APages/(\w+)/\1\.pm\z} ? $1 : () } @files) {
        my %have = (%shared, %{$keys{"Pages/$page/rb.tmpl"} || {}});
        my $pm   = slurp("$dir/Pages/$page/$page.pm");
        foreach my $f (grep { m{\APages/\Q$page\E/[^/]+\.html\z} and $doc{$_} } @files) {
            (my $tpl = slurp("$dir/$f")) =~ s/\[%\s*#.*?%\]//gs;    # bez komentaru sablony
            foreach my $key ($tpl =~ /\b(rb\.[A-Za-z_][\w.]*)(?![\w.]*\$)/g) {
                $key =~ s/\.\z//;
                push(@bad_used, "$f: $key") unless ($have{$key} or grep { index($_, "$key.") == 0 } keys %have);
            }
        }
        foreach my $list ($pm =~ /\{'defined'\}->\{'\w+'\}\s*=\s*\{\s*parameters\s*=>\s*\[([^\]]*)\]\s*\}/g) {
            foreach my $p ($list =~ /'(\w+)'/g) {
                push(@bad_used, "$page.pm: rb.msg.error_exist__$p") unless ($have{"rb.msg.error_exist__$p"});
            }
        }
    }
    is_deeply(\@bad_rb,     [], "$web: soubory rb*.tmpl konci prazdnym radkem") or diag("@bad_rb");
    is_deeply(\@bad_keys,   [], "$web: soubory rb obsahuji jen radky [% SET rb.klic = \"text\" %] (nebo pole textu) a komentare") or diag(join("\n", @bad_keys));
    is_deeply(\@bad_pair,   [], "$web: texty kazdeho jazyka maji stejne klice jako rb.tmpl") or diag("@bad_pair");
    is_deeply(\@bad_used,   [], "$web: kazdy text pouzity v sablone stranky nebo jako klic zpravy je v rb souborech") or diag(join("\n", @bad_used));
    is_deeply(\@bad_ascii,  [], "$web: moduly (komentare, POD) jsou bez diakritiky") or diag("@bad_ascii");
    is_deeply(\@bad_komodo, [], "$web: kazdy modul ma blok KOMODO") or diag("@bad_komodo");
    is_deeply(\@bad_use,    [], "$web: zadny modul nenacita tridy enginu pres use/require") or diag("@bad_use");
    is_deeply(\@bad_pod,    [], "$web: kazdy modul ma =head1 NAME a kazda metoda POD tesne nad sub") or diag(join("\n", @bad_pod));
    is_deeply(\@bad_rx,     [], "$web: regularni vyrazy maji kotvy \\A a \\z") or diag(join("\n", @bad_rx));
    is_deeply(\@bad_sql,    [], "$web: text dotazu SQL je vzdy pevny retezec (hodnoty jen vazane)") or diag(join("\n", @bad_sql));
    is_deeply(\@bad_return, [], "$web: kazda akce stranky konci prikazem return") or diag(join("\n", @bad_return));
    is_deeply(\@bad_bs3,    [], "$web: sablony bez trid Bootstrap 3 a bez \$(window).load") or diag("@bad_bs3");
    is_deeply(\@bad_inline, [], "$web: zadny skript ani styl primo ve strance") or diag("@bad_inline");
    is_deeply(\@bad_print,  [], "$web: sablony tisknou bez filtru jen texty rb a hotove bloky") or diag(join("\n", @bad_print));
    is_deeply(\@bad_form,   [], "$web: formular s metodou POST nese token proti CSRF a stranku ve skrytem poli") or diag(join("\n", @bad_form));
}

# =============================================================================================
# 4. a 5. weby za behu: tabulky overeni
# =============================================================================================
my $dbn = 0;
foreach my $web (sort keys %WEBS) {
  SKIP: {
        skip "$web: web se nepodarilo sestavit", 1 unless ($DIR{$web});
        my %env;
        if ($WEBS{$web}) {
            skip "$web za behu: potrebuje databazi - make test-db (PWE_TEST_DOCS_DB=<profil>:<host>, prazdne databaze pwe1, pwe2, ...)", 1 unless ($live_profile);
            $dbn++;
            %env = ('PWE_CONF_dbi_db1_host' => $live_host, 'PWE_CONF_dbi_db1_database' => "pwe$dbn");
        }
        my $state = sub { return {map { $_ => join(':', (stat("$DIR{$web}/$_"))[7, 9]) } grep { !m{\A(?:ramdisk|sessions|log|uploadfile)/} } files_under($DIR{$web})}; };
        my $before = $state->();
        my @results = PWE::DocsWeb::verify(web => $web, dir => $DIR{$web}, steps => \@STEPS, env => \%env);
        cmp_ok(scalar(@results), '>=', 10, "$web: overene requesty (" . scalar(@results) . ")");
        foreach my $r (@results) {
            ok($r->{'ok'}, "$web: $r->{'name'}") or diag($r->{'diag'});
        }
        is_deeply($state->(), $before, "$web: requesty zapisuji jen do ramdisk, sessions, log a uploadfile");
    }
}

# =============================================================================================
# 6. nastroj docs-web.pl
# =============================================================================================
{
    my ($rc, $out) = run_tool("$TOOLS/docs-web.pl", '--list');
    is($rc, 0, 'docs-web.pl --list') or diag($out);
    like($out, qr/^\Q$_\E\s+\d+ kroku sestaveni,\s+\d+ overovanych requestu, \d+ souboru dokumentace$/m, "docs-web.pl --list: $_") foreach (sort keys %WEBS);

    ($rc, $out) = run_tool("$TOOLS/docs-web.pl", 'neni.web', '--dir', "$base/neni.web");
    ok($rc != 0 && $out =~ /Dokumentace nema web 'neni\.web'/ && !-e "$base/neni.web", 'docs-web.pl: neznamy web -> chyba, nic nevytvori') or diag($out);

    ($rc, $out) = run_tool("$TOOLS/docs-web.pl", 'ukazky.web', '--dir', "$base/tool.web", '--no-verify', '--docs', "$DOCS/ukazky/00-zalozeni-webu.md,$DOCS/ukazky/01-stranka-a-akce.md");
    is($rc, 0, 'docs-web.pl ukazky.web --no-verify --docs <dve kapitoly>') or diag($out);
    like($out, qr/^Sestaven web ukazky\.web z dokumentace \(\d+ kroku\)/m, 'docs-web.pl: hlasi sestaveni');
    ok(-f "$base/tool.web/Pages/akce/akce.pm" && !-e "$base/tool.web/Pages/validace", 'docs-web.pl --docs: web jen z uvedenych kapitol');

    ($rc, $out) = run_tool("$TOOLS/docs-web.pl", 'ukazky.web', '--dir', "$base/tool.web", '--no-verify');
    ok($rc != 0 && $out =~ /uz existuje/, 'docs-web.pl: existujici adresar neprepise') or diag($out);

    ($rc, $out) = run_tool("$TOOLS/docs-web.pl", 'ukazky.web', '--dir', "$base/tool.web", '--verify-only', '--docs', "$DOCS/ukazky/00-zalozeni-webu.md,$DOCS/ukazky/01-stranka-a-akce.md");
    is($rc, 0, 'docs-web.pl --verify-only: tabulky overeni nad hotovym webem') or diag($out);
    like($out, qr/^Overeni webu ukazky\.web: \d+ requestu, vse v poradku$/m, 'docs-web.pl: souhrn overeni');
    unlike($out, qr/^FAIL /m, 'docs-web.pl: zadny request neselhal');

    # tabulka, ktera nesedi: FAIL s duvodem a navratovy kod 1
    my $bad = spew("$base/bad.md", "<!-- pwe-web: ukazky.web | prikaz -->\n```bash\nmake new WEB=ukazky.web\n```\n\n<!-- pwe-web: ukazky.web | overeni -->\n| Request | Stav | Odpoved obsahuje | Odpoved neobsahuje |\n| --- | --- | --- | --- |\n"
        . "| `page=akce&func=hello&name=Eva` | 201 | `Nazdar` | `Eva` |\n| `POST page=akce&func=hello&name=Eva` bez tokenu | 403 | | |\n| `page=akce&func=plain` | 200 | `func=plain` | |\n");
    ($rc, $out) = run_tool("$TOOLS/docs-web.pl", 'ukazky.web', '--dir', "$base/tool.web", '--verify-only', '--docs', $bad);
    is($rc, 1, 'docs-web.pl: neplatne ocekavani -> navratovy kod 1') or diag($out);
    like($out, qr/^FAIL GET page=akce&func=hello&name=Eva -> 201 .*\n\s+stav 200, ocekavan 201\n\s+v odpovedi chybi: Nazdar\n\s+v odpovedi je: Eva\n/m, 'docs-web.pl: duvody selhani (stav, chybejici a zakazany usek)');
    like($out, qr/^OK   POST page=akce&func=hello&name=Eva -> 403 /m, 'docs-web.pl: POST bez tokenu proti CSRF -> 403');
    like($out, qr/^Overeni webu ukazky\.web: 3 requestu, 1 selhalo$/m, 'docs-web.pl: souhrn s poctem selhani');
}

remove_tree($base);
done_testing();
