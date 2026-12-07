#!/usr/bin/env perl
# Stranky dokumentace pro vyvojare (volba --examples generatoru webu; ve vzorovych webech polozka menu Dokumentace):
# kazda stranka vysvetluje jedno tema a ukazuje zdrojovy kod vedle ziveho vysledku.
#
#   1. zdroj stranek je PWE/tools/templates/examples/{common,db}; generator je kopiruje beze zmeny (texty podle
#      jazyku) a vzorove weby webapps/example.web a webapps/example-db.web maji tytez soubory,
#   2. konvence a bezpecnost zdrojovych souboru (POD, KOMODO, texty v obou jazycich, pravidla s \A a \z, zapis jen
#      POST, zadne SQL slozene z promennych, zadny vypis bez filtru),
#   3. web bez databaze za behu (CGI): vsechny stranky a akce v obou jazycich bez chyby v logu, zobrazeny kod je
#      shodny s useky souboru webu, POST bez tokenu 403, GET na akci se zapisem 405, vstupy se escapuji,
#   4. sluzba DocSource cte jen soubory modulu webu,
#   5. stranky webu s databazi staticky (kompilace, useky kodu, sablony, kroky migrace) a sluzba DocNotes nad
#      nahrazkami databaze (meze zapisu, vlastnik radku),
#   6. volitelne: stranky s databazi za behu proti skutecne databazi. Zapina se promennou prostredi
#      PWE_TEST_DOCS_DB=<profil>:<host> (napr. mariadb:mariadb nebo postgres:postgres; databaze, uzivatel
#      i heslo "pwe" jako ve vyvojovem stacku). Databaze ma byt prazdna - test v ni zalozi schema noveho webu.
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Basename qw(dirname);
use File::Find ();
use File::Path qw(remove_tree make_path);
use lib "$FindBin::Bin/lib";
use lib "$FindBin::Bin/../tools/lib";
use PWE::TestEnv;
use PWE::ToolEnv qw(run_cgi parse_response);

plan skip_all => 'chybi Template / CGI::Fast (spust v kontejneru: make test, tj. PWE/tools/run-tests.sh)' unless (eval { require Template; require CGI::Fast; require Class::Inspector; 1 });

my $LIVE_DB = $ENV{'PWE_TEST_DOCS_DB'};
PWE::TestEnv::clean_env();
my $ROOT  = PWE::TestEnv::root();    # koren enginu (adresar PWE/ v koreni repozitare)
my $REPO  = dirname($ROOT);
my $TOOLS = "$ROOT/tools";
my $SRC   = "$TOOLS/templates/examples";
my $base  = PWE::TestEnv::app() . "ramdisk/webapps33";
remove_tree($base);
make_path($base);

my @COMMON = qw(docPage docValidation docTemplates docForms docAjax docMessages docSite docServices);
my @DBONLY = qw(docDao docEntity docDBTable docSession);
my $EVIL   = q{<script>alert(1)</script>"'><img src=x onerror=alert(2)>};
my $RAW    = qr/<script>alert\(1\)|<img src=x/;
my $SAFE   = qr/&lt;script&gt;alert\(1\)&lt;\\?\/script&gt;/;    # v odpovedi AJAX (JSON) je lomitko zapsane jako \/

sub run_tool {
    my (@args) = @_;
    my $cmd = join(' ', map { (my $a = $_) =~ s/'/'\\''/g; "'$a'" } ($^X, @args)) . ' 2>&1';
    my $out = `$cmd`;
    return ($? >> 8, $out);
}
sub slurp { my ($f) = @_; open(my $fh, '<', $f) or return ''; local $/; my $s = <$fh>; close($fh); return (defined($s) ? $s : ''); }

# Vsechny bezne soubory pod adresarem (relativni cesty).
sub files_under {
    my ($dir) = @_;
    my @files;
    return () unless (-d $dir);
    File::Find::find({no_chdir => 1, wanted => sub { push(@files, substr($_, length($dir) + 1)) if (-f $_); }}, $dir);
    return sort @files;
}

# Soubory stranek dokumentace ve webu: Pages/docs, Pages/doc*, Services/Doc*, Entities/Doc* (relativni cesty).
sub doc_files {
    my ($web) = @_;
    my @files;
    foreach my $top (qw(Pages Services Entities)) {
        opendir(my $dh, "$web/$top") or next;
        foreach my $mod (sort grep { /\A[dD]oc/ } readdir($dh)) {
            push(@files, map { "$top/$mod/$_" } files_under("$web/$top/$mod"));
        }
        closedir($dh);
    }
    return @files;
}

sub enc { my ($s) = @_; $s =~ s/([^A-Za-z0-9_.~-])/sprintf('%%%02X', ord($1))/ge; return $s; }
sub unhtml { my ($s) = @_; $s =~ s/&lt;/</g; $s =~ s/&gt;/>/g; $s =~ s/&quot;/"/g; $s =~ s/&#39;/'/g; $s =~ s/&amp;/&/g; return $s; }
sub no_code { my ($s) = @_; $s =~ s{<pre\b.*?</pre>}{}gs; return $s; }

# Useky kodu souboru - vlastni cteni znacek, nezavisle na sluzbe DocSource: { nazev => text }, cely soubor
# (bez radku se znackami) pod klicem "*". Z textu odstranuje prazdne radky na okrajich a spolecne odsazeni.
sub sections {
    my ($text) = @_;
    my (%open, %done, @whole);
    foreach my $line (split(/\r?\n/, $text)) {
        if ($line =~ /^\s*(?:#|\[%\s*#)\s*doc:(begin|end)\s+(\w+)\s*(?:%\])?\s*$/) {
            if   ($1 eq 'begin') { $open{$2} = []; }
            else                 { $done{$2} = delete $open{$2}; }
            next;
        }
        push(@{$_}, $line) foreach (values %open);
        push(@whole, $line);
    }
    $done{'*'} = \@whole;
    my %out;
    foreach my $name (keys %done) {
        my @code = @{$done{$name} || []};
        shift(@code) while (@code and $code[0] !~ /\S/);
        pop(@code)   while (@code and $code[-1] !~ /\S/);
        my ($indent) = sort { $a <=> $b } map { /^( *)/; length($1) } grep { /\S/ } @code;
        if ($indent) { $_ = (length($_) >= $indent ? substr($_, $indent) : '') foreach (@code); }
        $out{$name} = join("\n", @code);
    }
    $out{"\0open"} = join(',', sort keys %open);
    return \%out;
}

# Ramecky s kodem v odpovedi: kazdy musi byt usekem (nebo celym obsahem) souboru webu z popisku. Vraci (pocet, chyby).
sub check_code {
    my ($web, $body) = @_;
    my ($n, @bad) = (0);
    while ($body =~ m{<figcaption[^>]*>([^<]+)</figcaption>\s*<pre[^>]*><code>(.*?)</code></pre>}gs) {
        my ($file, $code) = ($1, unhtml($2));
        $n++;
        my $sec = sections(slurp("$web/$file"));
        push(@bad, "$file: " . substr($code, 0, 50)) unless (length($code) and -f "$web/$file" and grep { $sec->{$_} eq $code } grep { !/\0/ } keys %{$sec});
    }
    return ($n, @bad);
}

# Klient jedne session nad webem v CGI rezimu: get(query), post(telo) vraci (odpoved, log); pamatuje si cookie
# session a token proti CSRF z hlavicky posledniho dokumentu.
{
    package T33::Client;
    sub new { my ($class, $web, %env) = @_; return bless({web => $web, env => \%env, cookie => undef, token => ''}, $class); }
    sub request {
        my ($self, %r) = @_;
        my ($out, $err) = PWE::ToolEnv::run_cgi($self->{'web'}, %r, loglevel => 2, env => $self->{'env'}, (defined($self->{'cookie'}) ? (cookie => $self->{'cookie'}) : ()));
        my $res = PWE::ToolEnv::parse_response($out);
        foreach my $line (grep { /^Set-Cookie:/i } split(/\r?\n/, (split(/\r?\n\r?\n/, $out, 2))[0] || '')) {
            $self->{'cookie'} = $1 if ($line =~ /^Set-Cookie:\s*([^;=]+=[^;]+)/i);
        }
        $self->{'token'} = $1 if ($res->{'body'} =~ /<meta name="csrf-token" content="([^"]*)"/);
        return ($res, $err);
    }
    sub get { my ($self, $query) = @_; return $self->request(query => $query); }
    sub post {
        my ($self, $body, %o) = @_;
        $body .= '&csrf_token=' . $self->{'token'} unless ($o{'notoken'});
        return $self->request(query => '', post => $body);
    }
    # POST a po presmerovani GET cile: vraci (odpoved na POST, odpoved cile, log obou)
    sub post_follow {
        my ($self, $body) = @_;
        my ($res, $err) = $self->post($body);
        my $loc = $res->{'headers'}->{'location'};
        return ($res, undef, $err) unless (defined($loc) and $loc =~ /\?(.*)\z/);
        my ($res2, $err2) = $self->get($1);
        return ($res, $res2, $err . $err2);
    }
}

# Nova session v jazyce $lang (prepnuti jazyka je akce stranky docTemplates - POST s tokenem).
sub client {
    my ($web, $lang, %env) = @_;
    my $C = T33::Client->new($web, %env);
    $C->get('page=docs&func=default');
    $C->post("page=docTemplates&func=language&lang=$lang") if ($lang ne 'CZE');
    return $C;
}

# =============================================================================================
# 1. zdroj stranek, generator a vzorove weby
# =============================================================================================
ok(-d "$SRC/common/Pages/docs" && -d "$SRC/db/Pages/docDao", 'zdroj stranek dokumentace: PWE/tools/templates/examples/{common,db}');
ok((grep { $_ eq 'tools' } PWE::ToolEnv::engine_image_excludes()), 'PWE/tools (a s nim zdroj stranek) se do image webu nekopiruje - web ma vlastni kopii');

my %web = (plain => "$base/plain/example.web", db => "$base/db/example-db.web", none => "$base/none/none.web", nonedb => "$base/nonedb/nonedb.web");
{
    my ($rc, $out) = run_tool("$TOOLS/new-webapp.pl", 'example.web', '--dir', $web{'plain'}, '--examples', '--title', 'PWE example.web');
    is($rc, 0, 'new-webapp.pl --examples (web bez databaze)') or diag($out);
    like($out, qr/Ukazkove stranky \(--examples\)[^\n]*pred provozem odeber/, 'generator upozorni, ze ukazky do provozu nepatri');
    like($out, qr/Stranky dokumentace: polozka menu Dokumentace \(\?page=docs\); pred provozem smaz Pages\/docs, Pages\/doc\*, Services\/Doc\*\n/, 'generator rekne, kde stranky dokumentace jsou a co pred provozem smazat');
    ($rc, $out) = run_tool("$TOOLS/new-webapp.pl", 'example-db.web', '--dir', $web{'db'}, '--examples', '--title', 'PWE example-db.web', '--db', 'mariadb');
    is($rc, 0, 'new-webapp.pl --examples --db mariadb') or diag($out);
    like($out, qr/pred provozem smaz Pages\/docs, Pages\/doc\*, Services\/Doc\*, Entities\/DocNote\n/, 'generator (web s databazi): k mazani patri i entita DocNote');
    ($rc, $out) = run_tool("$TOOLS/new-webapp.pl", 'none.web', '--dir', $web{'none'});
    is($rc, 0, 'new-webapp.pl bez --examples') or diag($out);
    unlike($out, qr/dokumentace/i, 'bez --examples generator stranky dokumentace nezminuje');
    ($rc, $out) = run_tool("$TOOLS/new-webapp.pl", 'nonedb.web', '--dir', $web{'nonedb'}, '--db', 'postgres');
    is($rc, 0, 'new-webapp.pl --db postgres bez --examples') or diag($out);
}

# web bez --examples stranky dokumentace nema: zadne soubory, polozka menu, text ani tabulky
foreach my $k (qw(none nonedb)) {
    is_deeply([doc_files($web{$k})], [], "web $k bez --examples: zadne soubory stranek dokumentace");
    unlike(slurp("$web{$k}/Sites/Default/layout_body.html") . slurp("$web{$k}/Sites/Default/rb.tmpl") . slurp("$web{$k}/README.md"), qr/page=docs|menu_docs|DocSource/, "web $k bez --examples: zadna polozka menu, text ani zminka v README");
}
unlike(join('', map { slurp("$web{'nonedb'}/conf/$_.dbversion") } qw(mariadb mysql postgres)), qr/doc_(?:peaks|notes)/, 'web s databazi bez --examples: migrace nezaklada tabulky stranek dokumentace');

# generator kopiruje strom zdroje beze zmeny: common do kazdeho webu, db jen do webu s databazi
my @src_common = files_under("$SRC/common");
my @src_db     = files_under("$SRC/db");
cmp_ok(scalar(@src_common), '>=', 40, 'zdroj common: soubory stranek pro kazdy web (' . scalar(@src_common) . ')');
cmp_ok(scalar(@src_db),     '>=', 20, 'zdroj db: soubory stranek jen pro web s databazi (' . scalar(@src_db) . ')');
is_deeply([doc_files($web{'plain'})], \@src_common, 'web bez databaze: prave soubory ze zdroje common');
is_deeply([sort(doc_files($web{'db'}))], [sort(@src_common, @src_db)], 'web s databazi: soubory ze zdroje common i db');
{
    my @diff = grep { slurp("$web{'plain'}/$_") ne slurp("$SRC/common/$_") } @src_common;
    is_deeply(\@diff, [], 'web bez databaze: soubory jsou shodne se zdrojem (jazyky CZE, EN = rb.tmpl cesky, rb_EN.tmpl anglicky)') or diag("@diff");
    @diff = grep { slurp("$web{'db'}/$_") ne slurp((-f "$SRC/db/$_") ? "$SRC/db/$_" : "$SRC/common/$_") } (@src_common, @src_db);
    is_deeply(\@diff, [], 'web s databazi: soubory jsou shodne se zdrojem') or diag("@diff");
    ok(!(grep { -d "$web{'plain'}/Pages/$_" } @DBONLY) && !-d "$web{'plain'}/Services/DocNotes" && !-d "$web{'plain'}/Entities/DocNote", 'web bez databaze: zadna stranka, sluzba ani entita, ktera databazi potrebuje');
    ok(!(grep { m{\A(?!Pages/|Services/|Entities/)} } @src_common, @src_db), 'zdroj obsahuje jen moduly Pages, Services a Entities (zadna konfigurace ani vzhled)');
}

# texty podle jazyku webu: prvni jazyk je rb.tmpl; cestina pro CZE, pro ostatni jazyky anglictina
{
    my $w = "$base/lang/lang.web";
    my ($rc, $out) = run_tool("$TOOLS/new-webapp.pl", 'lang.web', '--dir', $w, '--examples', '--lang', 'EN,CZE,DE');
    is($rc, 0, 'new-webapp.pl --examples --lang EN,CZE,DE') or diag($out);
    my @rb = grep { m{/rb\.tmpl\z} } @src_common;
    ok(!(grep { slurp("$w/$_") ne slurp("$SRC/common/" . dirname($_) . "/rb_EN.tmpl") } @rb), 'prvni jazyk EN: rb.tmpl nese anglicke texty');
    ok(!(grep { slurp("$w/" . dirname($_) . "/rb_CZE.tmpl") ne slurp("$SRC/common/$_") } @rb), 'dalsi jazyk CZE: rb_CZE.tmpl nese ceske texty');
    ok(!(grep { slurp("$w/" . dirname($_) . "/rb_DE.tmpl") ne slurp("$SRC/common/" . dirname($_) . "/rb_EN.tmpl") } @rb), 'jazyk bez vlastnich textu (DE): rb_DE.tmpl nese anglicke texty');
    ok(!(grep { -e "$w/" . dirname($_) . "/rb_EN.tmpl" } @rb), 'soubor rb_EN.tmpl pro prvni jazyk nevznikne');
    like(slurp("$w/Sites/Default/rb.tmpl"), qr/^\[% SET rb\.menu_docs = "Docs" %\]$/m, 'polozka menu v prvnim jazyce EN');
    my ($rc_c, $out_c) = run_tool("$TOOLS/check-webapp.pl", $w, '--static');
    is($rc_c, 0, 'check-webapp.pl --static webu se tremi jazyky bez chyb') or diag($out_c);
    unlike($out_c, qr/^WARN \S+ nema rb/m, 'kazdy modul stranek dokumentace ma texty pro vsechny tri jazyky') or diag($out_c);
}

# menu, texty vzhledu, README a kontrola webu
my $MENU = q{        <li class="nav-item"><a class="nav-link[% IF idp.match('^doc') %] active[% END %]" href="[% script_name | html %]?page=docs&amp;func=default">[% rb.menu_docs %]</a></li>};
foreach my $k (qw(plain db)) {
    my $w = $web{$k};
    like(slurp("$w/Sites/Default/layout_body.html"), qr/^\Q$MENU\E$/m, "novy web ($k): polozka menu Dokumentace vede na rozcestnik (?page=docs)");
    like(slurp("$w/Sites/Default/rb.tmpl"),    qr/^\[% SET rb\.menu_docs = "Dokumentace" %\]$/m, "novy web ($k): text polozky menu cesky");
    like(slurp("$w/Sites/Default/rb_EN.tmpl"), qr/^\[% SET rb\.menu_docs = "Docs" %\]$/m,        "novy web ($k): text polozky menu anglicky");
    my $readme = slurp("$w/README.md");
    like($readme, qr/^## Stránky dokumentace$/m, "novy web ($k): README ma oddil o strankach dokumentace");
    like($readme, qr/^\| `$_` \| /m, "novy web ($k): README uvadi stranku $_") foreach (@COMMON, ($k eq 'db' ? @DBONLY : ()));
    like($readme, qr/před provozem\nsmaž `Pages\/docs`, `Pages\/doc\*`, `Services\/DocSource`/, "novy web ($k): README rika, co pred provozem smazat");
    is(($readme =~ /^\| `docDao` \| /m) ? 1 : 0, ($k eq 'db' ? 1 : 0), "novy web ($k): stranky s databazi v README jen u webu s databazi");
    my ($rc_c, $out_c) = run_tool("$TOOLS/check-webapp.pl", $w, '--static');
    is($rc_c, 0, "check-webapp.pl --static noveho webu ($k) bez chyb") or diag($out_c);
    my @warn = $out_c =~ /^(WARN [^\n]*)$/mg;
    ok(@warn == 1 && $warn[0] =~ /ukazkovou stranku enginu formExamples/, "novy web ($k): stranky dokumentace nepridavaji zadne varovani kontroly") or diag($out_c);
}

# vzorove weby: tytez soubory jako vystup generatoru, polozka menu, texty, README, kroky migrace
foreach my $ex (['example.web', 'plain'], ['example-db.web', 'db']) {
    my ($name, $k) = @{$ex};
    my $dir = "$REPO/webapps/$name";
  SKIP: {
        skip "webapps/$name neni k dispozici", 7 unless (-f "$dir/conf/web.conf");
        my @want = doc_files($web{$k});
        is_deeply([doc_files($dir)], \@want, "webapps/$name: prave soubory stranek dokumentace z generatoru (zadny navic, zadny nechybi)");
        my @diff = grep { slurp("$dir/$_") ne slurp("$web{$k}/$_") } @want;
        is_deeply(\@diff, [], "webapps/$name: soubory stranek dokumentace jsou shodne s vystupem generatoru") or diag("@diff");
        like(slurp("$dir/Sites/Default/layout_body.html"), qr/\[% rb\.menu_home %\]<\/a><\/li>\n\Q$MENU\E\n/, "webapps/$name: polozka menu Dokumentace hned za uvodni strankou");
        like(slurp("$dir/Sites/Default/rb.tmpl"),    qr/^\[% SET rb\.menu_docs = "Dokumentace" %\]$/m, "webapps/$name: text polozky menu cesky");
        like(slurp("$dir/Sites/Default/rb_EN.tmpl"), qr/^\[% SET rb\.menu_docs = "Docs" %\]$/m,        "webapps/$name: text polozky menu anglicky");
        my ($sect)   = slurp("$web{$k}/README.md") =~ /^(## Stránky dokumentace\n.*?)^## /ms;
        my $readme = slurp("$dir/README.md");
        ok(defined($sect) && index($readme, $sect) >= 0, "webapps/$name: README ma oddil o strankach dokumentace shodny s generatorem");
        my @rows = slurp("$web{$k}/README.md") =~ /^(\| `(?:Pages\/docs\/|Services\/Doc)[^\n]*)$/mg;
        ok(@rows >= 2 && !(grep { index($readme, "$_\n") < 0 } @rows), "webapps/$name: README uvadi moduly stranek dokumentace v tabulce struktury");
    }
}

# kroky migrace: generator (web s databazi a --examples) i vzorovy web (za jeho starsimi kroky)
{
    my %first = (mariadb => 2, mysql => 2, postgres => 2);     # prvni krok stranek dokumentace v novem webu (krok 1 = session)
    my %shift = (mariadb => 4, mysql => 4, postgres => 16);    # o kolik jsou tytez kroky dal ve vzorovem webu
    foreach my $p (sort keys %first) {
        my $ver = do("$web{'db'}/conf/$p.dbversion");
        is(ref($ver), 'HASH', "novy web: conf/$p.dbversion je platny Perl hash") or next;
        my @keys = sort { $a <=> $b } keys %{$ver};
        my $n    = ($p eq 'postgres') ? 4 : 3;
        is_deeply(\@keys, [1 .. $first{$p} + $n - 1], "novy web: conf/$p.dbversion ma souvisle kroky 1.." . ($first{$p} + $n - 1));
        my @doc = map { $ver->{$_} } ($first{$p} .. $first{$p} + $n - 1);
        like($doc[0], qr/\A\s*CREATE TABLE `?doc_peaks`? \(/, "conf/$p.dbversion: krok $first{$p} zaklada tabulku doc_peaks");
        like($doc[1], qr/\A\s*INSERT INTO doc_peaks \(name, range_name, height, first_ascent\) VALUES/, "conf/$p.dbversion: dalsi krok ji naplni");
        is(scalar(() = $doc[1] =~ /^\s+\('[A-Za-z0-9 ]+', '(?:Himalaya|Karakoram)', \d{4}, \d{4}\)[,;]$/mg), 14, "conf/$p.dbversion: 14 radku ukazkovych dat (jen pismena, cislice a mezery)");
        like($doc[2], qr/\A\s*CREATE TABLE `?doc_notes`? \(/, "conf/$p.dbversion: tabulka doc_notes");
        like($doc[2], qr/created_at`?\s+(?:int\(11\)|INTEGER)\s+NOT NULL/i, "conf/$p.dbversion: doc_notes.created_at je cislo (cas zapisu), ne sloupec created typu TIMESTAMP");
        like(join("\n", @doc), ($p eq 'postgres') ? qr/CREATE INDEX doc_notes_owner ON doc_notes \(owner\);/ : qr/KEY `owner` \(`owner`\)/, "conf/$p.dbversion: index doc_notes podle vlastnika");
        ok(!(grep { ($_ =~ tr/;//) != 1 } @doc), "conf/$p.dbversion: kazdy krok stranek dokumentace je jeden prikaz SQL");
        like(slurp("$web{'db'}/conf/$p.dbversion"), qr/dalsi zmeny pridavejte jako @{[$first{$p} + $n]} => /, "conf/$p.dbversion: komentar uvadi spravne cislo dalsiho kroku");
        my $plain = do("$web{'nonedb'}/conf/$p.dbversion");
        is_deeply([sort { $a <=> $b } keys %{$plain}], [1 .. $first{$p} - 1], "web bez --examples: conf/$p.dbversion konci krokem " . ($first{$p} - 1));
        like(slurp("$web{'nonedb'}/conf/$p.dbversion"), qr/dalsi zmeny pridavejte jako $first{$p} => /, "web bez --examples: komentar uvadi krok $first{$p}");
      SKIP: {
            my $file = "$REPO/webapps/example-db.web/conf/$p.dbversion";
            skip 'webapps/example-db.web neni k dispozici', 3 unless (-f $file);
            my $ex = do($file);
            my @ex_keys = sort { $a <=> $b } keys %{$ex};
            # za kroky stranek dokumentace ma vzorovy web jeste jeden: zruseni tabulky dbtable
            is_deeply(\@ex_keys, [1 .. $first{$p} + $shift{$p} + $n], "webapps/example-db.web: conf/$p.dbversion ma souvisle kroky 1.." . ($first{$p} + $shift{$p} + $n));
            like($ex->{$ex_keys[-1]}, qr/\ADROP TABLE IF EXISTS `?dbtable`?;\z/, "webapps/example-db.web: conf/$p.dbversion - posledni krok rusi tabulku dbtable");
            is_deeply([map { $ex->{$_ + $shift{$p}} } ($first{$p} .. $first{$p} + $n - 1)], \@doc, "webapps/example-db.web: conf/$p.dbversion ma tytez kroky stranek dokumentace jako novy web (za starsimi kroky)");
        }
    }
}

# =============================================================================================
# 2. konvence a bezpecnost zdrojovych souboru
# =============================================================================================
my %tree = (common => \@src_common, db => \@src_db);
foreach my $t (sort keys %tree) {
    my @files = @{$tree{$t}};
    my (@bad_rb, @bad_keys, @bad_ascii, @bad_pod, @bad_komodo, @bad_use, @bad_bs3, @bad_rx, @bad_print, @bad_wrap, @bad_form, @bad_end, @bad_sql, @bad_open);
    foreach my $f (@files) {
        my $text = slurp("$SRC/$t/$f");
        push(@bad_open, "$f: $1") if (sections($text)->{"\0open"} =~ /(.+)/);
        if ($f =~ m{/rb(?:_EN)?\.tmpl\z}) {
            push(@bad_rb, $f) unless ($text =~ /\n\n\z/);
            next;
        }
        if ($f =~ /\.pm\z/) {
            push(@bad_ascii, $f)  if ($text =~ /[^\x00-\x7f]/);
            push(@bad_komodo, $f) unless ($text =~ /^sub KOMODO \{\n    return;\n/m);
            push(@bad_use, $f)    if ($text =~ /^\s*(?:use|require)\s+Libs::/m and $text !~ /^sub KOMODO \{\n    return;\n(?:    require Libs::[^\n]+\n)+/m);
            push(@bad_pod, "$f: NAME") unless ($text =~ /^=head1 NAME\n\n\S+ - /m);
            foreach my $sub ($text =~ /^sub (\w+)/mg) {
                next if ($sub eq 'KOMODO');
                push(@bad_pod, "$f: $sub") unless ($text =~ /^=head2 B<\[(?:Public|Private)\] \Q$sub\E\([^\n]*\)>\n\n(?:    [^\n]*\n|\n)+=cut\n\n(?:# [^\n]*\n)*sub \Q$sub\E\b/m);
            }
            push(@bad_rx, "$f: $_") foreach (grep { !/\Aqr\/\\A.*\\z\/\z/ } $text =~ /(qr\/[^\n]*?\/)[\],;)]/g);
            push(@bad_end, "$f: csrf")   if ($text =~ /\{'csrf'\}/);
            push(@bad_end, "$f: upload") if ($text =~ /saveUploadFile|uploadfile/);
            # SQL jen z pevnych retezcu: zadna promenna v retezci predanem databazi
            foreach my $line (grep { /->(?:select|insert|update|delete)\(|\b(?:query|where)\s*=>/ } split(/\n/, $text)) {
                push(@bad_sql, "$f: $line") if (grep { /[\$\@]/ } $line =~ /"((?:[^"\\]|\\.)*)"/g);
            }
            next;
        }
        # sablony
        push(@bad_bs3, $f) if ($text =~ /btn-default|panel-|form-group|control-label|glyphicon|data-toggle=|data-dismiss=|sr-only|class="close"|\$\(window\)\.load/);
        foreach my $d ($text =~ /\[%\s*(.*?)\s*%\]/gs) {
            next if ($d =~ /\A(?:#|IF\b|ELSE\b|ELSIF\b|END\b|UNLESS\b|FOREACH\b|INCLUDE\b|PROCESS\b|WRAPPER\b|SET\b|\w+ = )/);
            next if ($d =~ /\|\s*(?:html|uri|attr|js|json)\b/ or $d =~ /\A(?:rb\.[\w.\$]+|content|messenger|items\.size|code\.push\([^()]*\)(?: IF \w+)?)\z/);
            next if ($f eq 'Services/DocSource/example.html' and $d =~ /\A(?:title|text)\z/);    # texty z rb, viz kontrola WRAPPER nize
            push(@bad_print, "$f: [% $d %]");
        }
        foreach my $w ($text =~ /\[%\s*WRAPPER Services\/DocSource\/example\.html\s+(.*?)%\]/gs) {
            push(@bad_wrap, "$f: $w") unless ($w =~ /\Atitle=rb\.\w+ text=rb\.\w+ code=(?:\[(?:doc\.source\.\w+(?:, )?)+\]|code)\s*\z/);
        }
        foreach my $form ($text =~ /(<form\b.*?<\/form>)/gs) {
            next unless ($form =~ /\bmethod="POST"/);
            push(@bad_form, "$f: bez tokenu") unless ($form =~ /^\s+\[% INCLUDE templates\/csrf\.html %\]$/m or $form =~ /name="csrf_token" value="neplatny-token"/);
            push(@bad_form, "$f: bez page") unless ($form =~ /name="page" value="\w+"/);
        }
        push(@bad_form, "$f: method") if ($text =~ /<form\b[^>]*\bmethod="post"/);
    }
    is_deeply(\@bad_open,   [], "$t: kazda znacka doc:begin ma svuj doc:end") or diag(join("\n", @bad_open));
    is_deeply(\@bad_rb,     [], "$t: soubory rb*.tmpl konci prazdnym radkem") or diag("@bad_rb");
    is_deeply(\@bad_ascii,  [], "$t: moduly (komentare, POD) jsou bez diakritiky") or diag("@bad_ascii");
    is_deeply(\@bad_komodo, [], "$t: kazdy modul ma blok KOMODO") or diag("@bad_komodo");
    is_deeply(\@bad_use,    [], "$t: zadny modul nenacita tridy enginu pres use/require") or diag("@bad_use");
    is_deeply(\@bad_pod,    [], "$t: kazdy modul ma =head1 NAME a kazda metoda POD tesne nad sub") or diag(join("\n", @bad_pod));
    is_deeply(\@bad_rx,     [], "$t: regularni vyrazy pravidel maji kotvy \\A a \\z") or diag(join("\n", @bad_rx));
    is_deeply(\@bad_end,    [], "$t: zadna akce nevypina ochranu proti CSRF a nic nenahrava soubory") or diag("@bad_end");
    is_deeply(\@bad_sql,    [], "$t: text dotazu SQL je vzdy pevny retezec (hodnoty jen vazane)") or diag(join("\n", @bad_sql));
    is_deeply(\@bad_bs3,    [], "$t: sablony bez trid Bootstrap 3 a bez \$(window).load") or diag("@bad_bs3");
    is_deeply(\@bad_print,  [], "$t: sablony tisknou bez filtru jen texty rb a hotove bloky") or diag(join("\n", @bad_print));
    is_deeply(\@bad_wrap,   [], "$t: ukazka (example.html) dostava titulek a text jen z rb a kod jen z doc.source") or diag(join("\n", @bad_wrap));
    is_deeply(\@bad_form,   [], "$t: formular s metodou POST nese token proti CSRF a stranku ve skrytem poli") or diag(join("\n", @bad_form));

    # texty: stejne klice v obou jazycich; klice pouzite v sablonach a kodu stranky existuji
    my %keys;
    foreach my $f (grep { m{/rb(?:_EN)?\.tmpl\z} } @files) {
        my $text = slurp("$SRC/$t/$f");
        $keys{$f} = {map { $_ => 1 } $text =~ /^\[% SET (rb\.[\w.]+) = "/mg};
        my @lines = grep { /\S/ and !/\A\[% SET rb\.[\w.]+ = "(?:[^"\\]|\\.)*" %\]\z/ and !/\A\[% #[^%]*%\]\z/ } split(/\n/, $text);
        push(@bad_keys, "$f: $_") foreach (@lines);
    }
    is_deeply(\@bad_keys, [], "$t: soubory rb obsahuji jen radky [% SET rb.klic = \"text\" %] a komentare") or diag(join("\n", @bad_keys));
    my (@bad_pair, @bad_used, @bad_cz);
    foreach my $f (grep { m{/rb\.tmpl\z} } @files) {
        (my $en = $f) =~ s/rb\.tmpl\z/rb_EN.tmpl/;
        push(@bad_pair, $f) unless (ref($keys{$en}) and join(' ', sort keys %{$keys{$f}}) eq join(' ', sort keys %{$keys{$en}}));
        push(@bad_cz, $en) if (slurp("$SRC/$t/$en") =~ /[^\x00-\x7f]/);
        push(@bad_cz, $f)  if (%{$keys{$f}} and $f =~ m{\APages/} and slurp("$SRC/$t/$f") !~ /[\xc3-\xc5][\x80-\xbf]/);
    }
    is_deeply(\@bad_pair, [], "$t: rb.tmpl a rb_EN.tmpl maji stejne klice") or diag("@bad_pair");
    is_deeply(\@bad_cz,   [], "$t: rb.tmpl je cesky s diakritikou, rb_EN.tmpl anglicky") or diag("@bad_cz");

    my %shared = map { %{$keys{$_} || {}} } grep { m{\AServices/[^/]+/rb\.tmpl\z} } @files;
    %shared = (%shared, map { $_ => 1 } slurp("$SRC/common/Services/DocSource/rb.tmpl") =~ /^\[% SET (rb\.[\w.]+) = "/mg);
    $shared{$_} = 1 foreach (slurp("$web{'plain'}/Sites/Default/rb.tmpl") =~ /^\[% SET (rb\.[\w.]+) = "/mg);
    foreach my $page (map { m{\APages/(\w+)/\1\.pm\z} ? $1 : () } @files) {
        my %have = (%shared, %{$keys{"Pages/$page/rb.tmpl"} || {}});
        my $pm   = slurp("$SRC/$t/Pages/$page/$page.pm");
        foreach my $f (grep { m{\APages/\Q$page\E/[^/]+\.html\z} } @files) {
            (my $tpl = slurp("$SRC/$t/$f")) =~ s/\[%\s*#.*?%\]//gs;    # bez komentaru sablony
            foreach my $key ($tpl =~ /\b(rb\.[A-Za-z_][\w.]*)(?![\w.]*\$)/g) {
                $key =~ s/\.\z//;
                push(@bad_used, "$f: $key") unless ($have{$key} or grep { index($_, "$key.") == 0 } keys %have);
            }
        }
        foreach my $key ($pm =~ /'((?:error|ok)_\w+)'/g) {
            push(@bad_used, "$page.pm: rb.msg.$key") unless ($have{"rb.msg.$key"});
        }
        foreach my $list ($pm =~ /\{'defined'\}->\{'\w+'\}\s*=\s*\{parameters => \[([^\]]*)\]\}/g) {
            foreach my $p ($list =~ /'(\w+)'/g) {
                push(@bad_used, "$page.pm: rb.msg.error_exist__$p") unless ($have{"rb.msg.error_exist__$p"});
            }
        }
    }
    is_deeply(\@bad_used, [], "$t: kazdy text pouzity v sablone nebo jako klic zpravy je v rb souborech") or diag(join("\n", @bad_used));
}

# useky kodu, ktere sablony stranek ukazuji, v souborech stranky existuji (staticky, pro oba stromy)
foreach my $k (qw(plain db)) {
    my @bad;
    foreach my $page ('docs', @COMMON, ($k eq 'db' ? @DBONLY : ())) {
        my $pm = slurp("$web{$k}/Pages/$page/$page.pm");
        my ($args) = $pm =~ /\$DOC->getDoc\(([^)]*)\)/;
        my @files = defined($args) ? ($args =~ /"([^"]+)"/g) : ();
        push(@bad, "$page: getDoc bez souboru") unless (@files);
        my %have;
        foreach my $file (@files) {
            push(@bad, "$page: soubor $file neexistuje") unless (-f "$web{$k}/$file");
            my $sec = sections(slurp("$web{$k}/$file"));
            $have{$_} = 1 foreach (grep { !/\0/ and $_ ne '*' and length($sec->{$_}) } keys %{$sec});
            (my $whole = $file) =~ s{\A.*/|\.[a-z]+\z}{}g;
            $have{$whole} = 1;
        }
        opendir(my $dh, "$web{$k}/Pages/$page") or next;
        foreach my $tpl (grep { /\.html\z/ } readdir($dh)) {
            push(@bad, "$page/$tpl: doc.source.$_") foreach (grep { !$have{$_} and $_ ne 'keys' } slurp("$web{$k}/Pages/$page/$tpl") =~ /\bdoc\.source\.(\w+)/g);
        }
        closedir($dh);
    }
    is_deeply(\@bad, [], "web $k: kazdy usek kodu, ktery sablona ukazuje (doc.source.<nazev>), je oznacen v souborech predanych getDoc") or diag(join("\n", @bad));
}

# akce, ktere zapisuji (do session nebo do databaze), prijimaji jen POST - atribut method, ne rucni kontrola
my %WRITE = (
    docTemplates => [qw(language)], docForms => [qw(send)], docAjax => [qw(echo)], docMessages => [qw(ok fail note quiet)],
    docEntity    => [qw(add toggle remove)], docSession => [qw(regenerate destroy)],
);
foreach my $page (sort keys %WRITE) {
    my $pm = slurp("$web{'db'}/Pages/$page/$page.pm");
    my %post;
    $post{$1} = 1 while ($pm =~ /^\s+\$self->\{'method'\}->\{'(\w+)'\}\s*= \['POST'\];/mg);
    if ($pm =~ /foreach my \$func \(qw\(([\w ]+)\)\) \{\n\s+\$self->\{'func'\}->\{\$func\}\s*= \[\];\n\s+\$self->\{'method'\}->\{\$func\}\s*= \['POST'\];/) {
        $post{$_} = 1 foreach (split(' ', $1));
    }
    is_deeply([sort keys %post], [sort @{$WRITE{$page}}], "$page: akce se zapisem (@{$WRITE{$page}}) maji atribut method = ['POST']");
    unlike($pm, qr/getRequestMethod\(\)/, "$page: metodu hlida engine, ne rucni kontrola v akci");
}
foreach my $page ('docs', @COMMON, @DBONLY) {
    my $pm = slurp("$web{'db'}/Pages/$page/$page.pm");
    my @subs = $pm =~ /^(sub \w+ \{\n.*?^\})/msg;
    my @bad  = map { /^sub (\w+)/ ? $1 : () } grep { !/^sub (?:new|KOMODO|Site_\w+|Service_\w+|get\w+|is_\w+) / and !/\n    return\b[^\n]*\n(?:(?:        [^\n]*|    \);)\n)*\}\z/ } @subs;
    is_deeply(\@bad, [], "$page: kazda akce konci prikazem return (nahodna navratova hodnota by pripojila chybovou stranku)") or diag("@bad");
}

# =============================================================================================
# 3. web bez databaze za behu
# =============================================================================================
my $W = $web{'plain'};
my %PAGES = (    # dotaz => [stav, typ obsahu, co v tele ma byt]
    'page=docs&func=default'                                                            => [200, 'text/html', qr/page=docPage/],
    'page=docPage&func=default'                                                         => [200, 'text/html', qr/func=hello/],
    'page=docPage&func=hello&name=Eva'                                                  => [200, 'text/html', qr/Eva/],
    'page=docPage&func=item&id=2'                                                       => [200, 'text/html', qr/<strong>2<\/strong>: \S/],
    'page=docPage&func=plain'                                                           => [200, 'text/plain', qr/\S/],
    'page=docValidation&func=default'                                                   => [200, 'text/html', qr/name="email"/],
    'page=docValidation&func=check&email=eva%40example.com&age=30&zip=110+00&nick=evka' => [200, 'text/html', qr/alert-success/],
    'page=docTemplates&func=default'                                                    => [200, 'text/html', qr/name="lang"/],
    'page=docTemplates&func=escape&text=Tom+%26+Jerry'                                  => [200, 'text/html', qr/Tom &amp; Jerry/],
    'page=docForms&func=default'                                                        => [200, 'text/html', qr/name="func" value="send"/],
    'page=docAjax&func=default'                                                         => [200, 'text/html', qr/id="doc-clock-link"[^>]*replaceHTML\(/],
    'page=docAjax&func=clock'                                                           => [200, 'text/html', qr/id="doc-clock"/],
    'page=docAjax&func=clock&ajax_request=1'                                            => [200, 'text/xml', qr/\A\{"REPLACE":\[\{/],
    'page=docAjax&func=fragment'                                                        => [200, 'text/html', qr/UTC/],
    'page=docMessages&func=default'                                                     => [200, 'text/html', qr/name="func" value="ok"/],
    'page=docSite&func=default'                                                         => [200, 'text/html', qr/<meta name="robots" content="noindex"/],
    'page=docSite&func=bare'                                                            => [200, 'text/html', qr/<\/html>/],
    'page=docServices&func=default'                                                     => [200, 'text/html', qr/name="topic"|func=topic/],
    'page=docServices&func=topic&topic=docPage'                                         => [200, 'text/html', qr/docPage/],
);
my %html_of;    # jazyk => { dotaz => telo } pro porovnani jazyku
foreach my $lang (qw(CZE EN)) {
    my $C = client($W, $lang);
    foreach my $q (sort keys %PAGES) {
        my ($status, $type, $want) = @{$PAGES{$q}};
        my ($r, $err) = $C->get($q);
        is($r->{'status'}, $status, "[$lang] $q: $status") or diag($err);
        like($r->{'headers'}->{'content-type'} || '', qr{\A\Q$type\E; charset=UTF-8}, "[$lang] $q: $type");
        like($r->{'body'}, $want, "[$lang] $q: ocekavany obsah");
        unlike($err, qr/\[E\]/, "[$lang] $q: engine nezalogoval chybu") or diag($err);
        next unless ($type eq 'text/html' and $q !~ /func=fragment/);
        like($r->{'body'}, qr/<html lang="@{[$lang eq 'CZE' ? 'cs' : 'en']}"/, "[$lang] $q: jazyk dokumentu");
        like($r->{'body'}, qr{</html>\s*\z}, "[$lang] $q: uplny dokument");
        unlike($r->{'body'}, qr/alert alert-warning" role="alert"/, "[$lang] $q: zadny usek kodu nechybi");
        my $text = no_code($r->{'body'});
        unlike($text, qr/\[%|%\]/, "[$lang] $q: mimo ramecky s kodem zadna nezpracovana direktiva sablony") if ($q !~ /page=docTemplates/);
        unlike($text, qr/[\xc3-\xc5][\x80-\xbf]/, "[$lang] $q: anglicka stranka nema ceske texty") if ($lang eq 'EN');
        $html_of{$lang}->{$q} = $text;
        next if ($q =~ /func=bare/);
        my ($n, @bad) = check_code($W, $r->{'body'});
        cmp_ok($n, '>=', 3, "[$lang] $q: stranka ukazuje zdrojovy kod ($n ramecku)");
        is_deeply(\@bad, [], "[$lang] $q: kazdy zobrazeny kod je usek skutecneho souboru webu") or diag(join("\n", @bad));
        like($r->{'body'}, qr/page=docs[^"]*"[^>]*>[^<]+<\/a>/, "[$lang] $q: odkaz na rozcestnik dokumentace");
    }

    # stavy mimo 200
    my ($r, $err) = $C->get('page=docPage&func=item&id=99');
    is($r->{'status'}, 404, "[$lang] docPage::item s neznamym id: 404 (navratova hodnota akce)");
    ($r) = $C->get('page=docPage&func=secret');
    is($r->{'status'}, 401, "[$lang] docPage::secret: 401 (akce jen pro skupinu admin, navstevnik je host)");
    unlike($r->{'body'}, qr/alert alert-success mb-0/, "[$lang] docPage::secret: obsah akce se hostovi nevypise");
    ($r) = $C->get('page=docPage&func=nenitu');
    is($r->{'status'}, 404, "[$lang] docPage: neregistrovana akce 404");
    ($r, $err) = $C->get('page=docValidation&func=check&email=spatne&age=7');
    is($r->{'status'}, 200, "[$lang] docValidation::check s neplatnym vstupem: 200 (chybova metoda stranky)");
    like($r->{'body'}, qr/alert alert-danger/, "[$lang] docValidation::check: chyby v boxu zprav");
    ($r) = $C->get('page=docServices&func=topic&topic=nenitu');
    like($r->{'body'}, qr/alert alert-danger/, "[$lang] docServices::topic: validator sluzby odmitne nezname tema");
}
foreach my $q (grep { $html_of{'CZE'}->{$_} } sort keys %PAGES) {
    isnt($html_of{'EN'}->{$q}, $html_of{'CZE'}->{$q}, "$q: anglicka a ceska stranka se lisi (texty z rb_EN.tmpl)");
}

# rozcestnik: vsechna temata webu, ukazky enginu; stranky s databazi web bez databaze nenabizi
{
    my $C = client($W, 'CZE');
    my ($r) = $C->get('page=docs&func=default');
    like($r->{'body'}, qr/href="[^"]*\?page=$_"/, "rozcestnik: odkaz na $_") foreach (@COMMON, qw(ajaxExamples formExamples responsive));
    unlike($r->{'body'}, qr/page=(?:docDao|docEntity|docDBTable|docSession|dbTableExamples)\b/, 'rozcestnik webu bez databaze: zadna stranka, ktera databazi potrebuje');
    like($r->{'body'}, qr/<a class="nav-link active" href="[^"]*\?page=docs&amp;func=default">Dokumentace<\/a>/, 'menu webu: polozka Dokumentace je na strankach dokumentace aktivni');
    ($r) = $C->get('page=docPage&func=default');
    like($r->{'body'}, qr/<a class="nav-link active" href="[^"]*\?page=docs&amp;func=default">/, 'menu webu: aktivni i na strance tematu');
    ($r) = $C->get('page=default&func=default');
    like($r->{'body'}, qr/<a class="nav-link" href="[^"]*\?page=docs&amp;func=default">Dokumentace<\/a>/, 'menu webu: na uvodni strance odkaz na dokumentaci');
    ($r) = $C->get('page=docDao&func=default');
    is($r->{'status'}, 404, 'web bez databaze: stranka docDao neexistuje (404)');
    # puvodni ukazky enginu funguji dal
    foreach my $p (qw(ajaxExamples formExamples responsive)) {
        my ($r2, $err2) = $C->get("page=$p&func=default");
        is($r2->{'status'}, 200, "ukazkova stranka enginu $p: 200") or diag($err2);
        unlike($err2, qr/\[E\]/, "ukazkova stranka enginu $p: bez chyby v logu") or diag($err2);
    }
}

# zapis: jen POST s tokenem
my %POST = (    # "stranka akce" => [telo platneho requestu, ajax?, co ma byt v odpovedi / na strance po presmerovani]
    'docTemplates language' => ['lang=EN',                                                            0, qr/<html lang="en"/],
    'docForms send'         => ['name=Eva+Nov%C3%A1&email=eva%40example.com&topic=question&message=Ahoj', 0, qr/alert alert-success.*Eva Nov\xc3\xa1/s],
    'docAjax echo'          => ['text=Ahoj&ajax_request=1',                                            1, qr/Ahoj/],
    'docMessages ok'        => ['',                                                                    0, qr/alert alert-success/],
    'docMessages fail'      => ['',                                                                    0, qr/alert alert-danger/],
    'docMessages note'      => ['note=Pozn%C3%A1mka',                                                  0, qr/Pozn\xc3\xa1mka/],
    'docMessages quiet'     => ['ajax_request=1',                                                      1, qr/alert/],
);
foreach my $key (sort keys %POST) {
    my ($page, $func) = split(' ', $key);
    my ($body, $ajax, $want) = @{$POST{$key}};
    my $data = "page=$page&func=$func" . (length($body) ? "&$body" : '');

    my $C = client($W, 'CZE');
    my ($r, $err) = $C->get("$data");
    is($r->{'status'}, 405, "$page\::$func metodou GET: 405");
    like($r->{'headers'}->{'allow'} || '', qr/\APOST\b(?!.*GET)/, "$page\::$func metodou GET: hlavicka Allow nabizi POST, ne GET");

    ($r, $err) = $C->post($data, notoken => 1);
    is($r->{'status'}, 403, "$page\::$func metodou POST bez tokenu: 403");
    ($r, $err) = $C->request(query => '', post => "$data&csrf_token=neplatny-token");
    is($r->{'status'}, 403, "$page\::$func s neplatnym tokenem: 403");

    if ($ajax) {
        ($r, $err) = $C->post($data);
        is($r->{'status'}, 200, "$page\::$func metodou POST s tokenem (AJAX): 200") or diag($err);
        like($r->{'body'}, qr/\A\{"/, "$page\::$func: odpoved AJAX je JSON");
        like($r->{'body'}, $want, "$page\::$func: ocekavany obsah odpovedi");
    } else {
        my ($r1, $r2, $err2) = $C->post_follow($data);
        is($r1->{'status'}, 303, "$page\::$func metodou POST s tokenem: 303 (presmerovani po zapisu)") or diag($err2);
        like($r1->{'headers'}->{'location'} || '', qr/\?page=\Q$page\E&func=default\z/, "$page\::$func: presmerovani zpet na stranku");
        is($r2 ? $r2->{'status'} : 0, 200, "$page\::$func: cilova stranka 200");
        like($r2 ? $r2->{'body'} : '', $want, "$page\::$func: ocekavany obsah po presmerovani");
        $err = $err2;
    }
    unlike($err, qr/\[E\]/, "$page\::$func: platny request bez chyby v logu") or diag($err);
}

# zprava po presmerovani se ukaze jednou
{
    my $C = client($W, 'CZE');
    my ($r1, $r2) = $C->post_follow('page=docMessages&func=ok');
    like($r2->{'body'}, qr/alert alert-success/, 'docMessages::ok: zprava na strance po presmerovani');
    my ($r3) = $C->get('page=docMessages&func=default');
    unlike($r3->{'body'}, qr/alert alert-success/, 'docMessages: pri dalsim nacteni uz zprava neni');
}

# escapovani: do kazdeho vstupu ukazek skript - nikde se nesmi vratit neescapovany
{
    my $evil = enc($EVIL);
    my %GET = (    # dotaz => 1, kdyz se hodnota na strance vypisuje (pak musi byt videt escapovana)
        "page=docPage&func=hello&name=$evil"                                               => 1,
        "page=docPage&func=item&id=$evil"                                                  => 0,
        "page=docPage&func=default&name=$evil&x=$evil"                                     => 0,
        "page=docValidation&func=check&email=$evil&age=30"                                 => 1,
        "page=docValidation&func=check&email=eva%40example.com&age=$evil"                  => 1,
        "page=docValidation&func=check&email=eva%40example.com&age=30&zip=$evil"           => 1,
        "page=docValidation&func=check&email=eva%40example.com&age=30&nick=$evil"          => 1,
        "page=docTemplates&func=escape&text=$evil"                                         => 1,
        "page=docServices&func=topic&topic=$evil"                                          => 0,
        "page=docAjax&func=clock&ajax_request=$evil"                                       => 0,
        "page=docSite&func=bare&title=$evil"                                               => 0,
        "page=docs&func=default&topic=$evil"                                               => 0,
        "page=$evil&func=default"                                                          => 0,
        "page=docPage&func=$evil"                                                          => 0,
    );
    my $C = client($W, 'CZE');
    foreach my $q (sort keys %GET) {
        my ($r) = $C->get($q);
        (my $show = $q) =~ s/\Q$evil\E/<skript>/g;
        unlike($r->{'body'}, $RAW, "XSS GET $show: skript se nevrati neescapovany");
        like($r->{'body'}, $SAFE, "XSS GET $show: hodnota je na strance escapovana") if ($GET{$q});
    }
    my %BODY = (
        "page=docForms&func=send&name=$evil&email=eva%40example.com&topic=question"                        => 1,
        "page=docForms&func=send&name=Eva&email=$evil&topic=question"                                      => 1,
        "page=docForms&func=send&name=Eva&email=eva%40example.com&topic=$evil"                             => 0,
        "page=docForms&func=send&name=Eva&email=eva%40example.com&topic=bug&message=$evil"                 => 1,
        "page=docForms&func=send&name=Eva&email=eva%40example.com&topic=bug&message=x&copy=$evil"          => 0,
        "page=docAjax&func=echo&text=$evil&ajax_request=1"                                                 => 1,
        "page=docAjax&func=echo&text=$evil"                                                                => 0,
        "page=docMessages&func=note&note=$evil"                                                            => 1,
        "page=docTemplates&func=language&lang=$evil"                                                       => 0,
    );
    foreach my $data (sort keys %BODY) {
        my ($r1, $r2) = $C->post_follow($data);
        (my $show = $data) =~ s/\Q$evil\E/<skript>/g;
        my $all = $r1->{'body'} . ($r2 ? $r2->{'body'} : '');
        unlike($all, $RAW, "XSS POST $show: skript se nevrati neescapovany (ani po presmerovani)");
        like($all, $SAFE, "XSS POST $show: hodnota je v odpovedi escapovana") if ($BODY{$data});
        unlike(join(' ', map { "$_: $r1->{'headers'}->{$_}" } keys %{$r1->{'headers'}}), qr/<script|onerror/, "XSS POST $show: hodnota se nedostane do hlavicek odpovedi");
    }
}

# stranky nic neukladaji na disk mimo session a prelozene sablony
{
    my @extra = grep { !m{\A(?:ramdisk|sessions|log)/} } files_under($W);
    my ($rc) = run_tool("$TOOLS/new-webapp.pl", 'example.web', '--dir', "$base/plain-again", '--examples', '--title', 'PWE example.web');
    my %orig = map { $_ => 1 } files_under("$base/plain-again");
    my @new  = grep { !$orig{$_} } @extra;
    is_deeply(\@new, [], 'po vsech requestech web nema zadny novy soubor mimo ramdisk/, sessions/ a log/') or diag("@new");
    ok(!(grep { m{\Auploadfile/.} } @extra), 'adresar uploadfile zustal prazdny');
}

# =============================================================================================
# 4. sluzba DocSource: cte jen soubory modulu webu
# =============================================================================================
{
    package T33::Conf;
    sub new { my ($class, $home) = @_; return bless({home => $home}, $class); }
    sub getHome { return $_[0]->{'home'}; }
    sub getModuleRoots { return ({dir => $_[0]->{'home'} . 'Pages/'}); }
    package T33::Log;
    sub new { return bless({errors => []}, shift); }
    sub error { push(@{$_[0]->{'errors'}}, $_[1]); return; }
    sub AUTOLOAD { return; }
}
{
    require "$W/Services/DocSource/DocSource.pm";
    my $log = T33::Log->new();
    my $S   = Services::DocSource::DocSource->new(T33::Conf->new("$W/"), $log);
    isa_ok($S, 'Services::DocSource::DocSource');

    my $src = $S->getSource('Pages/docPage/docPage.pm', 'Pages/docPage/main.html');
    my $own = sections(slurp("$W/Pages/docPage/docPage.pm"));
    is($src->{'hello'}->{'code'}, $own->{'hello'}, 'getSource: usek mezi znackami (shodne s nezavislym ctenim v testu)');
    is($src->{'hello'}->{'file'}, 'Pages/docPage/docPage.pm', 'getSource: u useku nazev souboru');
    like($src->{'hello'}->{'code'}, qr/\Asub hello \{\n.*\n\}\z/s, 'getSource: bez odsazeni a prazdnych radku na okrajich');
    is($src->{'docPage'}->{'code'}, $own->{'*'}, 'getSource: cely soubor pod nazvem bez pripony');
    unlike(join('', map { $_->{'code'} } values %{$src}), qr/doc:(?:begin|end)/, 'getSource: radky se znackami v kodu nejsou');
    is_deeply($log->{'errors'}, [], 'getSource: platne soubory bez chyby v logu');

    foreach my $bad ('conf/web.conf', '../../etc/passwd', '/etc/passwd', 'Pages/docPage/../../conf/web.conf', 'Pages/docPage/docPage.pm/', 'Pages/../conf/web.conf', 'Pages/docPage/.htaccess',
        'Sites/Default/Default.pm.bak', 'sessions/x.pm', "Pages/docPage/docPage.pm\n", "Pages/docPage/docPage.pm\0.html", 'Pages/docPage/sub/x.pm', undef, ['Pages/docPage/docPage.pm']) {
        @{$log->{'errors'}} = ();
        my $got = $S->getSource($bad);
        (my $show = defined($bad) ? (ref($bad) ? 'reference' : $bad) : 'undef') =~ s/[^ -~]/?/g;
        ok(!%{$got} && @{$log->{'errors'}} == 1, "getSource odmitne cestu mimo moduly webu: $show") or diag(join(' ', %{$got}));
    }
    @{$log->{'errors'}} = ();
    is_deeply($S->getSource('Pages/docPage/nenitu.html'), {}, 'getSource: neexistujici soubor = zadne useky');
    like($log->{'errors'}->[0] || '', qr/nejde otevrit/, 'getSource: neexistujici soubor se zapise do logu');
    unlike(join(' ', @{$log->{'errors'}}), qr/\Q$base\E/, 'chyba v logu nenese absolutni cestu webu');

    is_deeply($S->getTopics(), \@COMMON, 'getTopics: temata, ktera web ma, v poradi menu (bez stranek s databazi)');
    is($S->hasPage('docPage'), 1, 'hasPage: stranka webu');
    is($S->hasPage($_), 0, 'hasPage odmitne: ' . (defined($_) ? $_ : 'undef')) foreach ('../conf', 'docDao', '', undef);
    is($S->is_topic('docForms'), 'docForms', 'is_topic: existujici tema vraci hodnotu');
    is($S->is_topic($_), undef, 'is_topic odmitne: ' . (defined($_) ? $_ : 'undef')) foreach ('docDao', 'docs', '<script>', undef);
    $S->newRequest() foreach (1 .. 3);
    is($S->getStats()->{'requests'}, 3, 'newRequest pocita requesty procesu');
}

# =============================================================================================
# 5. web s databazi staticky
# =============================================================================================
my $D = $web{'db'};
foreach my $mod ((map { "Pages/$_/$_.pm" } @DBONLY), 'Services/DocNotes/DocNotes.pm', 'Entities/DocNote/DocNote.pm', 'Services/DocSource/DocSource.pm', (map { "Pages/$_/$_.pm" } 'docs', @COMMON)) {
    my $o = `$^X -I'$D' -I'$ROOT' -c '$D/$mod' 2>&1`;
    like($o, qr/syntax OK/, "perl -c $mod") or diag($o);
}
{
    # sablony stranek s databazi jsou platny Template Toolkit (preklad bez spusteni)
    my $tt = Template->new({INCLUDE_PATH => [$D, $ROOT]}) or die Template->error();
    foreach my $f (grep { m{\APages/.*\.html\z} } @src_db) {
        my $doc = eval { $tt->context->template($f) };
        ok(ref($doc), "sablona $f se prelozi") or diag($@);
    }
    my $pm = slurp("$D/Pages/docDBTable/docDBTable.pm");
    like($pm, qr/ordercolumns => \[qw\(name range_name height first_ascent\)\]/, 'docDBTable: genTable ma seznam sloupcu, podle kterych smi navstevnik radit');
    like($pm, qr/\{'rules'\}->\{'default'\}->\{'ordercolumn'\} = \[\['is_regx', 'error_table', 'parameter', qr\/\\A\(\?:name\|range_name\|height\|first_ascent\)\\z\/\]\];/, 'docDBTable: pravidlo pro ordercolumn pripousti jen tytez sloupce');
    like($pm, qr/\{'rules'\}->\{'default'\}->\{'$_'\}/, "docDBTable: parametr tabulky $_ ma pravidlo") foreach (qw(tableid gopage maxrow nlimit orderby min));
    like($pm, qr/query\s+=> "id, name, range_name, height, first_ascent FROM doc_peaks WHERE height >= \?",\n\s+conditions\s+=> \[/, 'docDBTable: dotaz je pevny retezec, hodnota filtru jde vazanou hodnotou');
    like($pm, qr/\{'rules'\}->\{'default'\}->\{'tableid'\}\s+= \[\['is_regx', 'error_table', 'parameter', qr\/\\Adoc-peaks\\z\/\]\];/, 'docDBTable: tableid je nazev tabulky (sluzba si nic neuklada, id uz neni cislo radku)');
    like($pm, qr/^\s+appendurl\s+=> \(defined\(\$min\) \? "min=\$min" : ""\),/m, 'docDBTable: filtr stranky nesou odkazy tabulky (appendurl)');
    unlike($pm, qr/^\s+reset\s+=>/m, 'docDBTable: zadna volba reset (odkazy strankovani nesou filtr, reset by je vracel na prvni stranu)');
    like(slurp("$D/Pages/docDao/docDao.pm"), qr/LIKE \? ESCAPE '!'/, 'docDao: hledani LIKE s vazanou hodnotou a vlastnim znakem ESCAPE');
    like(slurp("$D/Pages/docSession/docSession.pm"), qr/\$USER->maskSid\(/, 'docSession: id session se vypisuje jen zkracene (maskSid)');
    unlike(join('', map { slurp("$D/$_") } grep { /\.html\z/ } doc_files($D)), qr/\[%\s*(?:sid|USER\.sid|user\.sid)\s*(?:\|[^%]*)?%\]/, 'zadna sablona netiskne id session z promennych enginu');
    like(slurp("$D/Entities/DocNote/DocNote.pm"), qr/use base qw\(Entities::Entity\);/, 'entita DocNote dedi z Entities::Entity');
    like(slurp("$D/Entities/DocNote/DocNote.pm"), qr/"db1", "doc_notes"/, 'entita DocNote stoji nad tabulkou doc_notes');
}

# sluzba DocNotes nad nahrazkami databaze a entit: meze zapisu a vlastnik radku
{
    package T33::Sth;
    sub new { my ($class, @rows) = @_; return bless({rows => [@rows]}, $class); }
    sub fetchrow_array   { my $r = shift(@{$_[0]->{'rows'}}); return ($r ? @{$r} : ()); }
    sub fetchrow_hashref { return shift(@{$_[0]->{'rows'}}); }
    sub finish { return 1; }
    package T33::Dbi;
    sub new { return bless({calls => [], total => 0, own => 0}, shift); }
    sub select { my ($self, @a) = @_; push(@{$self->{'calls'}}, ['select', @a]); return T33::Sth->new(($a[1] =~ /\ACOUNT/) ? [$self->{'total'}, $self->{'own'}] : @{$self->{'rows'} || []}); }
    sub delete   { my ($self, @a) = @_; push(@{$self->{'calls'}}, ['delete', @a]); return 1; }
    sub commit   { push(@{$_[0]->{'calls'}}, ['commit', $_[1]]);   return 1; }
    sub rollback { push(@{$_[0]->{'calls'}}, ['rollback', $_[1]]); return 1; }
    sub error    { return 0; }
    package T33::Note;
    our $AUTOLOAD;
    sub new { my ($class, %o) = @_; return bless({set => {}, calls => [], %o}, $class); }
    sub hasPrimaryValue { return (defined($_[0]->{'pk'}) ? 1 : 0); }
    sub getPrimaryValue { return $_[0]->{'pk'}; }
    sub error { return ($_[0]->{'fail'} ? 1 : 0); }
    sub flush { my $self = shift; push(@{$self->{'calls'}}, 'flush'); $self->{'pk'} = 77 unless (defined($self->{'pk'}) or $self->{'fail'}); return; }
    sub AUTOLOAD {
        my ($self, @a) = @_;
        (my $name = $AUTOLOAD) =~ s/.*:://;
        return if ($name eq 'DESTROY');
        if ($name =~ /\A(?:logit|commit|rollback|DELETE_ROW)\z/) { push(@{$self->{'calls'}}, $name); return; }
        $self->{'set'}->{$name} = $a[0] if (@a);
        return $self->{'set'}->{$name};
    }
    package T33::Entities;
    sub new { return bless({made => [], next => []}, shift); }
    sub createEntityObject { my ($self, @a) = @_; push(@{$self->{'made'}}, [@a]); return (shift(@{$self->{'next'}}) || T33::Note->new()); }
    package T33::User;
    sub new { return bless({sid => $_[1]}, $_[0]); }
    sub getSid { return $_[0]->{'sid'}; }
}
{
    require Digest::SHA;
    require "$D/Services/DocNotes/DocNotes.pm";
    my ($dbi, $ent, $user) = (T33::Dbi->new(), T33::Entities->new(), T33::User->new('C0AAAABBBBCCCCDDDD'));
    my $N = Services::DocNotes::DocNotes->new(undef, T33::Log->new(), undef, $dbi, $ent, $user, undef);
    my $owner = Digest::SHA::sha256_hex('C0AAAABBBBCCCCDDDD');
    is($N->owner(), $owner, 'DocNotes::owner: otisk SHA-256 id session (ne samotne id session)');
    is_deeply($N->getLimits(), {owner => 5, total => 500, hours => 24}, 'DocNotes::getLimits: 5 poznamek na navstevnika, 500 celkem, 24 hodin');

    # add: uklid starych poznamek, pocty, vlozeni
    my $before = time();
    is($N->add('Prvni'), 77, 'add: vraci id nove poznamky');
    my ($del) = grep { $_->[0] eq 'delete' } @{$dbi->{'calls'}};
    is_deeply([@{$del}[1, 2]], ['db1', 'FROM doc_notes WHERE created_at < ?'], 'add: nejdriv smaze poznamky po expiraci (pevny dotaz)');
    ok($del->[3]->[0] <= $before - 86400 + 2 && $del->[3]->[0] >= $before - 86400 - 2, 'add: expirace 24 hodin jde vazanou hodnotou');
    my ($cnt) = grep { $_->[0] eq 'select' } @{$dbi->{'calls'}};
    is_deeply([@{$cnt}[1 .. 3]], ['db1', 'COUNT(*), SUM(CASE WHEN owner = ? THEN 1 ELSE 0 END) FROM doc_notes', [$owner]], 'add: pocty jednim pevnym dotazem, vlastnik vazanou hodnotou');
    is_deeply($ent->{'made'}, [['DocNote']], 'add: novy objekt entity DocNote');
    $dbi->{'own'} = 5;
    @{$ent->{'made'}} = ();
    is($N->add('Sesta'), undef, 'add: sesta poznamka navstevnika se odmitne');
    is_deeply($ent->{'made'}, [], 'add: pri vycerpanem limitu se entita ani nezalozi');
    ($dbi->{'own'}, $dbi->{'total'}) = (0, 500);
    is($N->add('Dalsi'), undef, 'add: plna tabulka (500 poznamek) se odmitne');
    ($dbi->{'own'}, $dbi->{'total'}) = (4, 499);
    my $note = T33::Note->new();
    push(@{$ent->{'next'}}, $note);
    is($N->add('<b>x</b>'), 77, 'add: pod limity projde');
    is($note->{'set'}->{'owner'}, $owner, 'add: sloupec owner = otisk session');
    is($note->{'set'}->{'title'}, '<b>x</b>', 'add: text se uklada tak, jak prisel (escapuje se az pri vypisu)');
    ok($note->{'set'}->{'created_at'} >= $before, 'add: created_at = cas zapisu');
    is_deeply($note->{'calls'}, [qw(flush logit commit)], 'add: flush, logit, commit');
    is($N->add($_), undef, 'add: prazdny text se odmitne') foreach ('', undef);
    my $failed = T33::Note->new(fail => 1);
    push(@{$ent->{'next'}}, $failed);
    is($N->add('Chyba'), undef, 'add: pri chybe zapisu vraci undef');
    is_deeply($failed->{'calls'}, [qw(flush logit rollback)], 'add: pri chybe zapisu rollback, zadny commit');

    # toggle / remove: jen vlastni radek
    @{$ent->{'made'}} = ();
    is($N->toggle($_), undef, 'toggle odmitne id: ' . (defined($_) ? $_ : 'undef')) foreach ('abc', '0', '1 OR 1=1', '', undef, '12345678901');
    is_deeply($ent->{'made'}, [], 'toggle: neplatne id se do databaze vubec nedostane');
    my $missing = T33::Note->new();
    push(@{$ent->{'next'}}, $missing);
    is($N->toggle(8), undef, 'toggle: radek, ktery neexistuje nebo patri jinemu, vraci undef');
    is_deeply($ent->{'made'}, [['DocNote', {where => 'id = ? AND owner = ?', conds => [8, $owner]}]], 'toggle: radek se nacita s podminkou na vlastnika (vazane hodnoty)');
    is_deeply($missing->{'calls'}, [], 'toggle: nenacteny radek se nezapisuje (flush by vlozil novy radek)');
    my $mine = T33::Note->new(pk => 8, set => {done => 0});
    push(@{$ent->{'next'}}, $mine);
    is($N->toggle(8), 8, 'toggle: vlastni radek vraci id');
    is($mine->{'set'}->{'done'}, 1, 'toggle: stav prepnut');
    is_deeply($mine->{'calls'}, [qw(flush logit commit)], 'toggle: flush, logit, commit');
    push(@{$ent->{'next'}}, T33::Note->new());
    is($N->remove(9), undef, 'remove: cizi nebo neexistujici radek vraci undef');
    my $gone = T33::Note->new(pk => 9);
    push(@{$ent->{'next'}}, $gone);
    is($N->remove(9), 1, 'remove: vlastni radek');
    is_deeply($gone->{'calls'}, [qw(DELETE_ROW commit)], 'remove: DELETE_ROW a commit');

    # list: jen radky vlastnika
    @{$dbi->{'calls'}} = ();
    $dbi->{'rows'} = [{id => 1, title => 'a', done => 0, created_at => 1}];
    is_deeply($N->list(), [{id => 1, title => 'a', done => 0, created_at => 1}], 'list: vraci radky');
    is_deeply($dbi->{'calls'}->[0], ['select', 'db1', 'id, title, done, created_at FROM doc_notes WHERE owner = ? ORDER BY id', [$owner]], 'list: pevny dotaz s podminkou na vlastnika');
}

# =============================================================================================
# 6. volitelne: web s databazi za behu (PWE_TEST_DOCS_DB=<profil>:<host>)
# =============================================================================================
SKIP: {
    skip 'stranky s databazi za behu: nastav PWE_TEST_DOCS_DB=<profil>:<host> (prazdna databaze pwe, uzivatel a heslo pwe)', 1 unless (defined($LIVE_DB) and $LIVE_DB =~ /\A(mariadb|mysql|postgres):([\w.-]+)\z/);
    my ($profile, $host) = ($1, $2);
    my $L = "$base/live/docs-$profile.web";
    my ($rc, $out) = run_tool("$TOOLS/new-webapp.pl", "docs-$profile.web", '--dir', $L, '--examples', '--db', $profile);
    is($rc, 0, "[$profile] new-webapp.pl --examples --db $profile") or diag($out);
    my %env = ('PWE_CONF_dbi_db1_host' => $host);

    foreach my $lang (qw(CZE EN)) {
        my $C = client($L, $lang, %env);
        foreach my $page ('docs', @COMMON, @DBONLY, qw(ajaxExamples formExamples responsive)) {
            my ($r, $err) = $C->get("page=$page&func=default");
            is($r->{'status'}, 200, "[$profile $lang] $page: 200") or diag($err);
            unlike($err, qr/\[E\]/, "[$profile $lang] $page: engine nezalogoval chybu") or diag($err);
            next if ($page =~ /Examples|responsive/);
            like($r->{'body'}, qr/<html lang="@{[$lang eq 'CZE' ? 'cs' : 'en']}"/, "[$profile $lang] $page: jazyk dokumentu");
            unlike($r->{'body'}, qr/alert alert-warning" role="alert"/, "[$profile $lang] $page: zadny usek kodu nechybi");
            unlike(no_code($r->{'body'}), qr/[\xc3-\xc5][\x80-\xbf]/, "[$profile $lang] $page: anglicka stranka nema ceske texty") if ($lang eq 'EN');
            my ($n, @bad) = check_code($L, $r->{'body'});
            cmp_ok($n, '>=', 3, "[$profile $lang] $page: stranka ukazuje zdrojovy kod ($n ramecku)");
            is_deeply(\@bad, [], "[$profile $lang] $page: kazdy zobrazeny kod je usek skutecneho souboru webu") or diag(join("\n", @bad));
        }
        my ($r) = $C->get('page=docs&func=default');
        like($r->{'body'}, qr/href="[^"]*\?page=$_"/, "[$profile $lang] rozcestnik: odkaz na $_") foreach (@COMMON, @DBONLY);
    }

    my $evil = enc($EVIL);
    my $C = client($L, 'CZE', %env);

    # docDao: vazane hodnoty
    my ($r, $err) = $C->get('page=docDao&func=default&q=ma');
    my $text = no_code($r->{'body'});
    ok($text =~ /Makalu/ && $text =~ /Manaslu/ && $text !~ /Lhotse/, "[$profile] docDao: hledani podle casti nazvu (bez ohledu na velikost pismen)");
    unlike($err, qr/\[E\]/, "[$profile] docDao: hledani bez chyby v logu") or diag($err);
    ($r, $err) = $C->get('page=docDao&func=default&min=8500');
    $text = no_code($r->{'body'});
    ok($text =~ /Lhotse/ && $text !~ /Makalu/, "[$profile] docDao: filtr podle vysky");
    foreach my $q ("'+OR+1%3D1+--", '%25', '_', '!', "'%3B+DROP+TABLE+doc_peaks%3B+--") {
        ($r, $err) = $C->get("page=docDao&func=default&q=$q");
        is($r->{'status'}, 200, "[$profile] docDao: hledani $q: 200");
        unlike(no_code($r->{'body'}), qr/<td[^>]*>(?:<a[^>]*>)?(?:Mount Everest|Lhotse)/, "[$profile] docDao: hledani $q nevrati zadny radek (hodnota neni soucasti SQL, zastupne znaky LIKE jsou zneskodnene)");
        unlike($err, qr/\[E\]/, "[$profile] docDao: hledani $q bez chyby v logu") or diag($err);
    }
    ($r, $err) = $C->get('page=docDao&func=default&q=' . enc('<script>alert(1)</script>'));    # do 40 bajtu = projde pravidlem
    unlike($r->{'body'}, $RAW, "[$profile] docDao: skript v hledani se nevrati neescapovany");
    like($r->{'body'}, $SAFE, "[$profile] docDao: hledany text je na strance escapovany");
    unlike($err, qr/\[E\]/, "[$profile] docDao: hledani skriptu bez chyby v logu") or diag($err);
    ($r) = $C->get("page=docDao&func=default&q=$evil");
    unlike($r->{'body'}, $RAW, "[$profile] docDao: delsi skript (neprojde pravidlem) se nevrati neescapovany");
    foreach my $p (qw(min id)) {
        ($r) = $C->get("page=docDao&func=default&$p=$evil");
        unlike($r->{'body'}, $RAW, "[$profile] docDao: skript v parametru $p se nevrati neescapovany");
    }
    ($r, $err) = $C->get('page=docDao&func=default&id=2');
    like(no_code($r->{'body'}), qr/K2.*Karakoram.*8611.*1954/s, "[$profile] docDao: radek podle primarniho klice (getDAO)");
    unlike($err, qr/\[E\]/, "[$profile] docDao: getDAO bez chyby v logu") or diag($err);
    ($r, $err) = $C->get('page=docDao&func=default&id=999');
    is($r->{'status'}, 200, "[$profile] docDao: neexistujici id: 200");
    unlike($err, qr/\[E\]/, "[$profile] docDao: neexistujici id bez chyby v logu") or diag($err);
    ($r) = $C->get('page=docDao&func=default');
    like(no_code($r->{'body'}), qr/Himalaya\s*<\/td>\s*<td[^>]*>\s*10\s*<.*Karakoram\s*<\/td>\s*<td[^>]*>\s*4\s*</s, "[$profile] docDao: agregace (10 vrcholu Himalaje, 4 Karakoram)");

    # docEntity: zapis jen POST s tokenem, vlastni radky, meze
    ($r) = $C->get('page=docEntity&func=add&title=x');
    is($r->{'status'}, 405, "[$profile] docEntity::add metodou GET: 405");
    ($r) = $C->post('page=docEntity&func=add&title=x', notoken => 1);
    is($r->{'status'}, 403, "[$profile] docEntity::add bez tokenu: 403");
    ($r) = $C->get('page=docEntity&func=default');
    unlike($r->{'body'}, qr/name="func" value="remove"/, "[$profile] docEntity: odmitnute requesty nic nezapsaly");
    my ($r1, $r2, $err2) = $C->post_follow("page=docEntity&func=add&title=$evil");
    is($r1->{'status'}, 303, "[$profile] docEntity::add: 303") or diag($err2);
    unlike($err2, qr/\[E\]/, "[$profile] docEntity::add bez chyby v logu") or diag($err2);
    unlike($r2->{'body'}, $RAW, "[$profile] docEntity: ulozeny skript se nevypise neescapovany (ulozene XSS)");
    like($r2->{'body'}, $SAFE, "[$profile] docEntity: text poznamky z databaze je escapovany");
    my ($id) = $r2->{'body'} =~ /name="func" value="toggle" \/>\s*<input type="hidden" name="id" value="(\d+)"/;
    ok($id, "[$profile] docEntity: poznamka je v seznamu (id " . ($id || '?') . ")");
    ($r1, $r2, $err2) = $C->post_follow("page=docEntity&func=toggle&id=$id");
    like($r2->{'body'}, qr/text-decoration-line-through/, "[$profile] docEntity::toggle: poznamka je hotova");
    unlike($err2, qr/\[E\]/, "[$profile] docEntity::toggle bez chyby v logu") or diag($err2);

    my $C2 = client($L, 'CZE', %env);    # jiny navstevnik
    ($r) = $C2->get('page=docEntity&func=default');
    unlike($r->{'body'}, qr/name="func" value="remove"/, "[$profile] docEntity: jiny navstevnik cizi poznamky nevidi");
    foreach my $func (qw(toggle remove)) {
        ($r1, $r2) = $C2->post_follow("page=docEntity&func=$func&id=$id");
        like($r2->{'body'}, qr/alert alert-danger/, "[$profile] docEntity::$func ciziho radku: chyba");
    }
    ($r) = $C->get('page=docEntity&func=default');
    like($r->{'body'}, qr/name="id" value="$id".*text-decoration-line-through|text-decoration-line-through.*name="id" value="$id"/s, "[$profile] docEntity: cizi pokusy poznamku nezmenily ani nesmazaly");

    $C->post_follow("page=docEntity&func=add&title=Dalsi+$_") foreach (2 .. 5);
    ($r1, $r2) = $C->post_follow('page=docEntity&func=add&title=Sesta');
    like($r2->{'body'}, qr/alert alert-danger/, "[$profile] docEntity: sesta poznamka se odmitne");
    is(scalar(() = $r2->{'body'} =~ /name="func" value="remove"/g), 5, "[$profile] docEntity: navstevnik ma nejvys 5 poznamek");
    ($r1, $r2, $err2) = $C->post_follow("page=docEntity&func=remove&id=$id");
    is(scalar(() = $r2->{'body'} =~ /name="func" value="remove"/g), 4, "[$profile] docEntity::remove: poznamka smazana");
    unlike($err2, qr/\[E\]/, "[$profile] docEntity::remove bez chyby v logu") or diag($err2);
    ($r1, $r2) = $C->post_follow('page=docEntity&func=toggle&id=abc');
    like($r2->{'body'}, qr/alert alert-danger/, "[$profile] docEntity::toggle s neplatnym id: chyba z pravidel");

    # docDBTable: razeni jen podle povolenych sloupcu, strankovani, AJAX
    ($r, $err) = $C->get('page=docDBTable&func=default');
    my ($tid) = $r->{'body'} =~ /tableid=([\w.-]+)/;
    is($tid, 'doc-peaks', "[$profile] docDBTable: id tabulky v odkazech je jeji nazev");
    my $names = sub { my ($b) = @_; ($b) = $b =~ /(<tbody>.*?<\/tbody>)/s; return [($b || '') =~ /<tr>\s*<td>([^<]+)<\/td>/g]; };
    is_deeply($names->($r->{'body'}), ['Mount Everest', 'K2', 'Kangchenjunga', 'Lhotse', 'Makalu'], "[$profile] docDBTable: vychozi razeni podle vysky sestupne, 5 radku na stranku");
    ($r, $err) = $C->get("page=docDBTable&func=default&tableid=$tid&ordercolumn=name&orderby=ASC");
    # (ceske razeni MariaDB/MySQL radi "Ch" az za "H", proto se overuji jen radky, ktere jsou vsude stejne)
    is_deeply([@{$names->($r->{'body'})}[0, 1]], ['Annapurna', 'Broad Peak'], "[$profile] docDBTable: razeni podle nazvu vzestupne");
    is(scalar(@{$names->($r->{'body'})}), 5, "[$profile] docDBTable: razeni podle nazvu, 5 radku na stranku");
    unlike($err, qr/\[E\]/, "[$profile] docDBTable: razeni bez chyby v logu") or diag($err);
    like($r->{'body'}, qr/data-pwe-href="[^"]*tableid=doc-peaks&amp;ordercolumn=name&amp;orderby=ASC&amp;gopage=3"/, "[$profile] docDBTable: odkazy strankovani nesou razeni (sluzba si nic neuklada)");
    like($r->{'body'}, qr/data-pwe-href="[^"]*tableid=doc-peaks&amp;ordercolumn=height&amp;orderby=(?:ASC|DESC)"/, "[$profile] docDBTable: odkaz razeni podle jineho sloupce");
    ($r) = $C->get("page=docDBTable&func=default&tableid=$tid&ordercolumn=name&orderby=ASC&gopage=3");
    is_deeply($names->($r->{'body'}), ['Manaslu', 'Mount Everest', 'Nanga Parbat', 'Shishapangma'], "[$profile] docDBTable: treti strana s razenim z adresy");
    ($r) = $C->get("page=docDBTable&func=default&tableid=$tid&gopage=3");
    is_deeply($names->($r->{'body'}), ['Gasherbrum I', 'Broad Peak', 'Gasherbrum II', 'Shishapangma'], "[$profile] docDBTable: adresa bez razeni = vychozi razeni (z minuleho requestu nic nezustava)");
    ($r, $err) = $C->get("page=docDBTable&func=default&tableid=$tid&ordercolumn=name&orderby=ASC&gopage=2&ajax_request=1");
    like($r->{'body'}, qr/\A\{"REPLACE":\[\{/, "[$profile] docDBTable: odpoved AJAX je JSON s nahradou obsahu");
    like($r->{'body'}, qr/"ID":"doc-peaks"/, "[$profile] docDBTable: AJAX prekresli jen element tabulky");
    unlike($r->{'body'}, qr/<html|navbar/, "[$profile] docDBTable: AJAX nevraci celou stranku");
    like($r->{'body'}, qr/K2.*Kangchenjunga.*Lhotse.*Makalu/s, "[$profile] docDBTable: AJAX vraci druhou stranu (razeni podle nazvu z adresy)");
    like($r->{'body'}, qr/tableid=doc-peaks&amp;ordercolumn=name&amp;orderby=ASC&amp;gopage=3/, "[$profile] docDBTable: i odkazy v AJAX odpovedi nesou razeni");
    unlike($err, qr/\[E\]/, "[$profile] docDBTable: AJAX bez chyby v logu") or diag($err);
    foreach my $bad ('ordercolumn=id', 'ordercolumn=%28SELECT+1%29', 'ordercolumn=name%3B+DROP+TABLE+doc_peaks', 'orderby=ASC%2C+1', 'maxrow=0', 'maxrow=100000', 'gopage=0', 'tableid=abc', 'min=7000', "ordercolumn=$evil") {
        ($r) = $C->get("page=docDBTable&func=default&tableid=$tid&$bad");
        is($r->{'status'}, 400, "[$profile] docDBTable: $bad -> 400");
        unlike($r->{'body'}, $RAW, "[$profile] docDBTable: $bad - odpoved bez neescapovaneho vstupu");
    }
    ($r) = $C->get('page=docDBTable&func=default&min=8500');
    is_deeply($names->($r->{'body'}), ['Mount Everest', 'K2', 'Kangchenjunga', 'Lhotse'], "[$profile] docDBTable: filtr (vazana hodnota dotazu), vychozi razeni");
    ($r) = $C->get('page=docDBTable&func=default&min=8100');
    like($r->{'body'}, qr/data-pwe-href="[^"]*tableid=doc-peaks&amp;min=8100&amp;gopage=2"/, "[$profile] docDBTable: odkazy strankovani nesou filtr (appendurl)");
    ($r) = $C->get("page=docDBTable&func=default&tableid=$tid&min=8100&gopage=2");
    is_deeply($names->($r->{'body'}), ['Cho Oyu', 'Dhaulagiri', 'Manaslu', 'Nanga Parbat'], "[$profile] docDBTable: druha strana filtrovane tabulky (regrese: dotaz se bral z ulozeneho zaznamu, ne od stranky)");
    ($r) = $C->get("page=docDBTable&func=default&tableid=$tid&gopage=2");
    is_deeply($names->($r->{'body'}), ['Cho Oyu', 'Dhaulagiri', 'Manaslu', 'Nanga Parbat', 'Annapurna'], "[$profile] docDBTable: adresa bez filtru = tabulka bez filtru");
    ($r) = $C->get('page=docDao&func=default');
    like(no_code($r->{'body'}), qr/Shishapangma/, "[$profile] tabulka doc_peaks po vsech pokusech existuje a ma data");

    # docSession: nove id session, zruseni session
    ($r) = $C->get('page=docSession&func=regenerate');
    is($r->{'status'}, 405, "[$profile] docSession::regenerate metodou GET: 405");
    ($r) = $C->post('page=docSession&func=destroy', notoken => 1);
    is($r->{'status'}, 403, "[$profile] docSession::destroy bez tokenu: 403");
    ($r) = $C->get('page=docSession&func=default');
    my ($sid) = $C->{'cookie'} =~ /=(\w+)\z/;
    unlike($r->{'body'}, qr/\Q$sid\E/, "[$profile] docSession: cele id session na strance neni");
    like($r->{'body'}, qr/pwe-tools/, "[$profile] docSession: hodnoty session (User-Agent)");
    my $old = $C->{'cookie'};
    ($r1, $r2, $err2) = $C->post_follow('page=docSession&func=regenerate');
    is($r1->{'status'}, 303, "[$profile] docSession::regenerate: 303") or diag($err2);
    isnt($C->{'cookie'}, $old, "[$profile] docSession::regenerate: prohlizec dostal nove id session");
    like($r2->{'body'}, qr/alert alert-success/, "[$profile] docSession::regenerate: zprava prezila vymenu id (data session zustala)");
    unlike($err2, qr/\[E\]/, "[$profile] docSession::regenerate bez chyby v logu") or diag($err2);
    # data session (jazyk) se prestehovala pod nove id; stare id uz zadna data nenese
    my $CE = client($L, 'EN', %env);
    my $old_en = $CE->{'cookie'};
    ($r1, $r2) = $CE->post_follow('page=docSession&func=regenerate');
    like($r2->{'body'}, qr/<html lang="en"/, "[$profile] docSession::regenerate: jazyk session zustal pod novym id");
    my $C3 = T33::Client->new($L, %env);
    $C3->{'cookie'} = $old_en;
    ($r) = $C3->get('page=docSession&func=default');
    like($r->{'body'}, qr/<html lang="cs"/, "[$profile] docSession::regenerate: stare id session uz data session nenese (prazdna session ve vychozim jazyce)");
    $old = $C->{'cookie'};
    ($r1, $r2, $err2) = $C->post_follow('page=docSession&func=destroy');
    is($r1->{'status'}, 303, "[$profile] docSession::destroy: 303") or diag($err2);
    isnt($C->{'cookie'}, $old, "[$profile] docSession::destroy: nova session");
    is($r2->{'status'}, 200, "[$profile] docSession::destroy: stranka po zruseni session 200");
    unlike($err2, qr/\[E\]/, "[$profile] docSession::destroy bez chyby v logu") or diag($err2);
}

remove_tree($base);
done_testing();
