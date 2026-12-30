#!/usr/bin/perl
# Cache resource bundlu (Libs::Web::resourceBundleLoad, templates/resource_bundle.tmpl).
#
# Drive se soubory rb*.tmpl vyhodnocovaly pri kazdem renderu - u HTML stranky dvakrat (hlavicka
# a telo). Soubory jen se statickymi texty se ted vyhodnoti jednou za proces a rendery dostavaji
# kopii; seznam se souborem, ktery pouziva promenne renderu, se vyhodnocuje dal pri kazdem renderu.
# Testy hlidaji, ze se vystup sablon cache nemeni.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/lib";
use File::Temp ();
use File::Path qw(make_path);
use File::Find ();
use PWE::TestEnv;

my $ROOT = PWE::TestEnv::root();
my $TMP  = File::Temp::tempdir(CLEANUP => 1);
my $WEB  = "$TMP/web/";

sub put {
    my ($file, $text) = @_;
    (my $dir = $file) =~ s{/[^/]+$}{};
    make_path($dir) unless (-d $dir);
    open(my $fh, '>', $file) or die "$file: $!";
    print $fh $text;
    close($fh);
}

sub slurp {
    my ($file) = @_;
    open(my $fh, '<', $file) or return '';
    local $/;
    my $t = <$fh>;
    close($fh);
    return (defined($t) ? $t : '');
}

# ---------------------------------------------------------------------------------------------
# Docasny web (bez databaze, bez vlastnich stranek)
# ---------------------------------------------------------------------------------------------
put("${WEB}conf/web.conf", <<'CONF');
{
    pwe => {
        home              => undef,
        upload_dir        => "ramdisk/upload/",
        opts_dir          => "ramdisk/opts/",
        expire_opts_time  => 48,
        default_tmpl      => "templates/",
        pages_dir         => "Pages/",
        sites_dir         => "Sites/",
        services_dir      => "Services/",
        entities_dir      => "Entities/",
        smtp_servers      => [],
        enable_opt        => 1,
        save_opt_to       => "file",
        cgi_script_name   => undef,
        cgi_disableupload => 1,
        cgi_maxfilesize   => 1048576,
        assets_file       => "/favicon.ico, robots.txt",
        assets_dir        => "assets/, static/",
        assets_browse_dir => "static/",
        default_page      => "errorPage",
        require_core      => ">=1.0",
        core_pages        => ["errorPage"],
        core_sites        => ["Default"],
        core_services     => [],
        core_entities     => [],
        default_func      => "default",
        development       => 0,
        prettyhtml        => 0,
        rb_cache          => 1,
    },
    http => {
        http_host_path      => "/",
        layout_error_header => "templates/LayoutErrorHeader.html",
        layout_error_body   => "templates/LayoutErrorBody.html",
        languages           => ["CZE", "EN"],
        name                => 'PWE T34',
        title               => 'PWE T34',
        keywords            => '',
        description         => 'fixture',
        cookie_name         => 'PWE-T34',
        base_url            => 'test.local',
        cookie_expire_guest => 2,
        cookie_expire_user  => 30,
        csrf_check          => 0,
    },
    web  => { email_admin => 'admin@test.local', email_subtitle => 'PWE T34', access_vat => [21] },
    tmpl => { croot => "ramdisk/templates/", cache => 0 },
    log  => { loglevel => 1, logout => undef, log_delay => 0, log_delay_minimum => "0.001" },
};
CONF

# staticke bundly (jen texty)
put("${WEB}rb/a.tmpl", <<'RB');
[% # RESOURCE BUNDLE a %]

[% SET rb.title = "Titulek A" %]
[% SET rb.same = "z a" %]
[% rb.plain = 'bez SET' %]
[%- SET rb.msg.first = "prvni"; SET rb.msg.second = 'druha' -%]
[% SET rb.quote = "s \"uvozovkami\" a \$dolarem" %]
[% SET rb.single = 'apostrofy $neinterpoluji a "uvozovky"' %]
[% SET rb.utf = "Příliš žluťoučký kůň" %]
[% SET rb.multi = "prvni radek
druhy radek" %]

RB
put("${WEB}rb/b.tmpl", <<'RB');
[% SET rb.same = "z b" %]
[% SET rb.msg.third = "treti" %]
[% SET rb.only_b = "jen b" %]

RB

# bundle zavisly na promennych renderu
put("${WEB}rb/dyn.tmpl", <<'RB');
[% SET rb.dyn = "Chyba $status" %]
[% SET rb.title = "Titulek dyn" %]

RB

# sablony
put("${WEB}templates/t34_dump.tmpl", '[% PROCESS templates/resource_bundle.tmpl %][% rb.title %]|[% rb.same %]|[% rb.plain %]|[% rb.msg.first %],[% rb.msg.second %],[% rb.msg.third %]|[% rb.only_b %]|[% rb.quote %]|[% rb.single %]|[% rb.utf %]|[% rb.multi %]|[% rb.dyn %]');
put("${WEB}templates/t34_json.tmpl", '[% PROCESS templates/resource_bundle.tmpl %][% rb.delete("pwe_loaded") %][% rb.json %]');
put("${WEB}templates/t34_modify.tmpl", '[% PROCESS templates/resource_bundle.tmpl %][% rb.title = "ZMENENO"; rb.msg.first = "ZMENENO"; rb.msg.extra = "NAVIC" %][% rb.title %]|[% rb.msg.first %]|[% rb.msg.extra %]');
put("${WEB}templates/t34_reload.tmpl", '[% PROCESS templates/resource_bundle.tmpl %][% rb.title = "ZMENENO" %][% rb.title %]|[% PROCESS templates/resource_bundle.tmpl %][% rb.title %]|[% PROCESS templates/resource_bundle.tmpl rb_reload=1 %][% rb.title %]');
put("${WEB}templates/t34_nested.tmpl", '[% BLOCK inner %]<[% value %]>[% END %][% value = "pred" %][% PROCESS templates/resource_bundle.tmpl %][% PROCESS inner %][% rb.title %][% INCLUDE templates/t34_inc.tmpl %]');
put("${WEB}templates/t34_inc.tmpl",    '{[% PROCESS templates/resource_bundle.tmpl %][% rb.only_b %]}');

# sablona resource bundlu ve tvaru pred cache (web muze mit vlastni starsi kopii)
put("${WEB}templates/t34_old_rb.tmpl", <<'OLD');
[%-
    IF rb_reload OR NOT rb.pwe_loaded;
        rb_reload = 0;
        FOREACH rb_file IN rb_list;
            PROCESS $rb_file FILTER null;
        END;
        rb.pwe_loaded = 1;
    END;
-%]
OLD
put("${WEB}templates/t34_old.tmpl", '[% PROCESS templates/t34_old_rb.tmpl %][% rb.title %]|[% rb.same %]|[% rb.msg.third %]');

my $E = PWE::TestEnv->boot(app => $WEB, core => $ROOT, logout => 'ramdisk/engine.log', loglevel => 1);
my ($W, $CONF) = @{$E}{qw(WEB CONF)};

PWE::TestEnv::request($E, page => 'neexistuje', func => 'default');

# pocitadlo vyhodnoceni (plneni cache)
my $EVAL = 0;
{
    no warnings 'redefine';
    my $orig = \&Libs::Web::resourceBundleEvaluate;
    *Libs::Web::resourceBundleEvaluate = sub { $EVAL++; return $orig->(@_); };
}

my @AB       = ('rb/a.tmpl', 'rb/b.tmpl');
my $EXPECTED = join('|', 'Titulek A', 'z b', 'bez SET', 'prvni,druha,treti', 'jen b', 's "uvozovkami" a $dolarem', 'apostrofy $neinterpoluji a "uvozovky"', "P\xc5\x99\xc3\xadli\xc5\xa1 \xc5\xbelu\xc5\xa5ou\xc4\x8dk\xc3\xbd k\xc5\xaf\xc5\x88", "prvni radek\ndruhy radek", '');

# ---------------------------------------------------------------------------------------------
# 1. Staticke bundly: stejny vystup, jedno vyhodnoceni za proces
# ---------------------------------------------------------------------------------------------
{
    my $off = do { local $CONF->{'pwe'}->{'rb_cache'} = 0; $W->genTmpl('templates/t34_dump.tmpl', rb_list => [@AB]); };
    is($off, $EXPECTED, 'pwe.rb_cache => 0: texty bundlu (vyhodnoceni sablonou jako drive)');
    is($EVAL, 0, 'pwe.rb_cache => 0: cache se neplni');

    my $first = $W->genTmpl('templates/t34_dump.tmpl', rb_list => [@AB]);
    is($first, $EXPECTED, 'cache: prvni render ma stejny vystup jako bez cache');
    is($EVAL, 1, 'cache: prvni render bundly vyhodnotil');

    my $second = $W->genTmpl('templates/t34_dump.tmpl', rb_list => [@AB]);
    is($second, $EXPECTED, 'cache: druhy render (telo stranky po hlavicce) ma stejny vystup');
    is($EVAL, 1, 'regrese: bundly se u stranky vyhodnocovaly dvakrat (hlavicka a telo) - druhy render je bere z cache');

    PWE::TestEnv::finish($E);
    PWE::TestEnv::request($E, page => 'neexistuje', func => 'default');
    is($W->genTmpl('templates/t34_dump.tmpl', rb_list => [@AB]), $EXPECTED, 'cache: dalsi request ma stejny vystup');
    is($EVAL, 1, 'cache: dalsi request bundly znovu nevyhodnocuje');

    my $json_on  = $W->genTmpl('templates/t34_json.tmpl', rb_list => [@AB]);
    my $json_off = do { local $CONF->{'pwe'}->{'rb_cache'} = 0; $W->genTmpl('templates/t34_json.tmpl', rb_list => [@AB]); };
    is($json_on, $json_off, 'cely hash rb je s cache i bez ni shodny');
    like($json_on, qr/"third":"treti"/, 'hash rb obsahuje vnorene klice');

    # jine poradi = jiny vysledek (pozdejsi soubor prepisuje drivejsi) a jiny zaznam cache
    like($W->genTmpl('templates/t34_dump.tmpl', rb_list => ['rb/b.tmpl', 'rb/a.tmpl']), qr/\ATitulek A\|z a\|/, 'poradi souboru: pozdejsi prepisuje drivejsi');
    is($EVAL, 2, 'jine poradi souboru = vlastni zaznam cache');
}

# ---------------------------------------------------------------------------------------------
# 2. Render nesmi zmenit cache; klice volajiciho zustavaji
# ---------------------------------------------------------------------------------------------
{
    is($W->genTmpl('templates/t34_modify.tmpl', rb_list => [@AB]), 'ZMENENO|ZMENENO|NAVIC', 'sablona smi rb ve svem renderu menit');
    is($W->genTmpl('templates/t34_dump.tmpl', rb_list => [@AB]), $EXPECTED, 'regrese: zmena rb v jednom renderu se nesmi dostat do cache (dalsi render ma puvodni texty)');
    unlike($W->genTmpl('templates/t34_json.tmpl', rb_list => [@AB]), qr/NAVIC|ZMENENO/, 'cache neobsahuje klice pridane sablonou');

    my %own = (own => 'vlastni', title => 'prepise bundle', msg => {mine => 'moje', first => 'prepise bundle'});
    my $out = $W->genTmpl('[% PROCESS templates/resource_bundle.tmpl %][% rb.own %]|[% rb.title %]|[% rb.msg.mine %]|[% rb.msg.first %]|[% rb.msg.third %]', rb_list => [@AB], rb => \%own);
    is($out, 'vlastni|Titulek A|moje|prvni|treti', 'hash rb od volajiciho: jeho klice zustavaji, klice bundlu ho prepisuji (jako pri vyhodnoceni sablonou)');
    my $off = do {
        local $CONF->{'pwe'}->{'rb_cache'} = 0;
        $W->genTmpl('[% PROCESS templates/resource_bundle.tmpl %][% rb.own %]|[% rb.title %]|[% rb.msg.mine %]|[% rb.msg.first %]|[% rb.msg.third %]', rb_list => [@AB], rb => {own => 'vlastni', title => 'prepise bundle', msg => {mine => 'moje', first => 'prepise bundle'}});
    };
    is($out, $off, 'hash rb od volajiciho: stejny vystup s cache i bez ni');

    is($W->genTmpl('templates/t34_reload.tmpl', rb_list => [@AB]), 'ZMENENO|ZMENENO|Titulek A', 'rb_reload=1 vrati texty bundlu i z cache; bez nej se v renderu znovu nenacita');

    # pole textu (tvary mnozneho cisla): z cache stejne jako sablonou, render dostava kopii pole
    put("${WEB}rb/list.tmpl", qq{[% SET rb.forms = ["%d kus", '%d kusy', "%d kusu"] %]\n[% SET rb.cart.items = ["a", "b"] %]\n\n});
    my $before = $EVAL;
    my $list   = '[% PROCESS templates/resource_bundle.tmpl %][% rb.forms.join("/") %]|[% rb.cart.items.join("/") %]|[% rb.title %]';
    my $cached = $W->genTmpl($list, rb_list => [@AB, 'rb/list.tmpl']);
    is($cached, '%d kus/%d kusy/%d kusu|a/b|Titulek A', 'pole textu z cache');
    is($EVAL, $before + 1, 'seznam s polem textu se vyhodnotil do cache');
    is(do { local $CONF->{'pwe'}->{'rb_cache'} = 0; $W->genTmpl($list, rb_list => [@AB, 'rb/list.tmpl']); }, $cached, 'pole textu: stejny vystup s cache i bez ni');
    is($W->genTmpl('[% PROCESS templates/resource_bundle.tmpl %][% CALL rb.forms.push("NAVIC") %][% rb.forms.size %]', rb_list => [@AB, 'rb/list.tmpl']), '4', 'sablona smi pole ve svem renderu menit');
    is($W->genTmpl($list, rb_list => [@AB, 'rb/list.tmpl']), $cached, 'zmena pole v jednom renderu se nesmi dostat do cache');
    is($EVAL, $before + 1, 'dalsi rendery berou pole z cache');
}

# ---------------------------------------------------------------------------------------------
# 3. Bundle zavisly na promennych renderu se nekesuje
# ---------------------------------------------------------------------------------------------
{
    my $before = $EVAL;
    my @list   = (@AB, 'rb/dyn.tmpl');
    my $tmpl   = '[% PROCESS templates/resource_bundle.tmpl %][% rb.dyn %]|[% rb.title %]|[% rb.msg.third %]';
    is($W->genTmpl($tmpl, rb_list => [@list], status => 404), 'Chyba 404|Titulek dyn|treti', 'bundle s promennou: hodnota z promenne renderu');
    is($W->genTmpl($tmpl, rb_list => [@list], status => 500), 'Chyba 500|Titulek dyn|treti', 'regrese (duvod, proc cache drive nebyla): dalsi render s jinou promennou ma jiny text');
    is($EVAL, $before, 'seznam s bundlem zavislym na promennych se do cache nedava');
    is($W->resourceBundleLoad({}, [@list]), 0, 'resourceBundleLoad: seznam s nestatickym souborem -> 0 (vyhodnoti sablona)');
    is($W->resourceBundleLoad({}, ['rb/a.tmpl', 'rb/neexistuje.tmpl']), 0, 'resourceBundleLoad: chybejici soubor -> 0 (chybu ohlasi sablona jako drive)');
    is($W->resourceBundleLoad('text', [@AB]), 0, 'resourceBundleLoad: rb neni hash -> 0');
    is($W->resourceBundleLoad({}, undef), 0, 'resourceBundleLoad: rb_list neni pole -> 0');
    my %rb = ();
    is($W->resourceBundleLoad(\%rb, []), 1, 'resourceBundleLoad: prazdny seznam je staticky');
    is_deeply(\%rb, {}, 'prazdny seznam nic nedoplni');
}

# ---------------------------------------------------------------------------------------------
# 4. Zmena souboru, starsi kopie sablony, vlastni promenna pwe, vnoreny render
# ---------------------------------------------------------------------------------------------
{
    my $before = $EVAL;
    put("${WEB}rb/b.tmpl", qq{[% SET rb.same = "z b po zmene" %]\n[% SET rb.msg.third = "treti" %]\n[% SET rb.only_b = "jen b" %]\n\n});
    my $future = time() + 5;
    utime($future, $future, "${WEB}rb/b.tmpl");
    like($W->genTmpl('templates/t34_dump.tmpl', rb_list => [@AB]), qr/\ATitulek A\|z b po zmene\|/, 'zmena souboru bundlu se projevi (novy zaznam cache)');
    is($EVAL, $before + 1, 'po zmene souboru se bundly vyhodnoti prave jednou');
    $W->genTmpl('templates/t34_dump.tmpl', rb_list => [@AB]);
    is($EVAL, $before + 1, '... a pak uz zase z cache');

    # web s vlastni starsi kopii templates/resource_bundle.tmpl (bez pwe.rb_load) funguje jako drive
    $before = $EVAL;
    # (jen soubor, ktery se v testu nemenil: prelozenou sablonu zmeneneho souboru drzi Template Toolkit jeste STAT_TTL sekund)
    is($W->genTmpl('templates/t34_old.tmpl', rb_list => ['rb/a.tmpl']), 'Titulek A|z a|', 'starsi tvar sablony resource_bundle.tmpl: texty se nactou');
    is($EVAL, $before, 'starsi tvar sablony cache nepouziva');

    # volajici, ktery si predava vlastni promennou pwe (bez rb_load)
    is($W->genTmpl('[% PROCESS templates/resource_bundle.tmpl %][% rb.title %]|[% pwe.mine %]', rb_list => [@AB], pwe => {mine => 'moje'}), 'Titulek A|moje', 'vlastni promenna pwe bez rb_load: bundly vyhodnoti sablona');
    is($EVAL, $before, 'vlastni promenna pwe: cache se nepouzije');

    # plneni cache uprostred rozbehnuteho renderu nesmi vnejsi sablone vzit bloky ani promenne
    put("${WEB}rb/c.tmpl", qq{[% SET rb.title = "Titulek C" %]\n[% SET rb.only_b = "z c" %]\n\n});
    $before = $EVAL;
    is($W->genTmpl('templates/t34_nested.tmpl', rb_list => ['rb/c.tmpl']), '<pred>Titulek C{z c}', 'regrese: plneni cache behem renderu nesmi vnejsi sablone zmenit bloky ani promenne');
    is($EVAL, $before + 1, 'vnoreny render: cache se plnila prave jednou (vlozena sablona uz ne)');
}

# ---------------------------------------------------------------------------------------------
# 5. Co je a neni staticky bundle
# ---------------------------------------------------------------------------------------------
{
    my $n     = 0;
    my $check = sub {
        my ($text, $pure, $name) = @_;
        $n++;
        put("${WEB}rb/k$n.tmpl", $text);
        my $record = $W->resourceBundleFile("rb/k$n.tmpl");
        is(($record ? $record->{'pure'} : undef), $pure, "klasifikace: $name");
    };

    $check->(qq{[% SET rb.a = "text" %]\n\n},                               1, 'SET s uvozovkami');
    $check->(qq{[% rb.a = 'text' %]\n\n},                                   1, 'prirazeni bez SET, apostrofy');
    $check->(qq{[%- SET rb.a.b.c = "x" -%]\n[%~ rb.d = "y" ~%]\n},          1, 'vnorene klice a chomp znacky');
    $check->(qq{[% SET rb.a = "x"; SET rb.b = 'y'; %]\n},                   1, 'vice prirazeni v jedne direktive');
    $check->(qq{[% # komentar %]\n[%# komentar %]\n[% SET rb.a = "x" %]\n}, 1, 'komentare');
    $check->(qq{[% SET rb.a = "cena 5 \\\$ a \\"x\\"" %]\n},                1, 'uvozeny dolar a uvozovky');
    $check->(qq{[% SET rb.a = 'neni \$promenna' %]\n},                      1, 'dolar v apostrofech');
    $check->(qq{[% SET rb.a = "radek\ndruhy" %]\n},                         1, 'text pres vice radku');
    $check->(qq{\n\n},                                                      1, 'prazdny soubor');
    $check->(qq{[% SET rb.a = ["%d kus", '%d kusy', "%d kusu"] %]\n},       1, 'pole textu (tvary mnozneho cisla)');
    $check->(qq{[% rb.a.b = [\n    "x",\n    "y",\n] %]\n[% rb.c = [] %]\n}, 1, 'pole pres vice radku s carkou na konci, prazdne pole');
    $check->(qq{[% SET rb.a = ["x", name] %]\n},                            0, 'pole s promennou');
    $check->(qq{[% SET rb.a = ["x", "\$name"] %]\n},                        0, 'pole s interpolovanym textem');
    $check->(qq{[% SET rb.a = ["x", ["y"]] %]\n},                           0, 'vnorene pole');
    $check->(qq{[% SET rb.a = [1 .. 3] %]\n},                               0, 'pole z rozsahu');
    $check->(qq{[% SET rb.a = ["x" %]\n},                                   0, 'neukoncene pole');

    $check->(qq{[% SET rb.a = "Chyba \$status" %]\n},                       0, 'promenna v uvozovkach');
    $check->(qq{[% SET rb.a = "Chyba \${status}." %]\n},                    0, 'promenna ve slozenych zavorkach');
    $check->(qq{[% SET rb.a = rb.b %]\n},                                   0, 'prirazeni jine promenne');
    $check->(qq{[% SET rb.a = "x" _ name %]\n},                             0, 'spojovani s promennou');
    $check->(qq{[% IF conf_development %][% SET rb.a = "x" %][% END %]\n},  0, 'podminka');
    $check->(qq{[% rb.a = { title => "x" } %]\n},                           0, 'hash (vyhodnoti sablona)');
    $check->(qq{[% x = BLOCK %]a[% END %]\n[% SET rb.a = "x" %]\n},         0, 'BLOCK');
    $check->(qq{[% SET title = "x" %]\n},                                   0, 'prirazeni mimo rb');
    $check->(qq{text mimo direktivu\n[% SET rb.a = "x" %]\n},               0, 'text mimo direktivy');
    $check->(qq{[% SET rb.a = "x" %\n},                                     0, 'neukoncena direktiva');
    $check->(qq{[% # komentar\n   SET rb.a = name %]\n},                    0, 'komentar, za kterym direktiva pokracuje na dalsim radku');
    $check->(qq{[% PERL %] 1; [% END %]\n},                                 0, 'PERL blok');
    $check->(qq{[% INCLUDE jiny.tmpl %]\n},                                 0, 'INCLUDE');

    is($W->resourceBundleFile('rb/neexistuje.tmpl'), undef, 'resourceBundleFile: chybejici soubor -> undef');
    is($W->resourceBundleFile(undef),                undef, 'resourceBundleFile: undef -> undef');

    # dlouha rada mezer pred neplatnym obsahem nesmi klasifikaci zdrzet (zpetne prohledavani vyrazu)
    my $t0 = time();
    $check->((" " x 50000) . "x\n", 0, 'dlouha rada mezer a text');
    ok((time() - $t0) < 5, 'klasifikace dlouheho souboru je rychla');
}

# ---------------------------------------------------------------------------------------------
# 6. Soubory enginu: staticke vsechny krome chybove stranky; vysledek z cache je shodny s vyhodnocenim sablonou
# ---------------------------------------------------------------------------------------------
{
    my @files = ();
    File::Find::find({no_chdir => 1, wanted => sub { push(@files, $File::Find::name) if (-f $_ and m{/rb(?:_[A-Za-z]+)?\.tmpl\z} and $_ !~ m{/t/}); }}, map { "$ROOT/$_" } qw(Pages Sites Services Entities));
    ok(scalar(@files) > 20, 'nalezeny soubory rb*.tmpl enginu (' . scalar(@files) . ')');

    my (@dynamic, @checked);
    foreach my $file (sort @files) {
        (my $rel = $file) =~ s{\A\Q$ROOT\E/}{};
        my $record = $W->resourceBundleFile($rel);
        unless ($record) { fail("resourceBundleFile($rel)"); next; }
        unless ($record->{'pure'}) { push(@dynamic, $rel); next; }
        push(@checked, $rel);
    }
    is_deeply(\@dynamic, ['Pages/errorPage/rb.tmpl', 'Pages/errorPage/rb_EN.tmpl'], 'promenne renderu pouziva jen bundle chybove stranky - ostatni bundly enginu jsou staticke (jdou z cache)');

    my ($bad, $nonempty) = (0, 0);
    foreach my $rel (@checked) {
        my $on  = $W->genTmpl('templates/t34_json.tmpl', rb_list => [$rel]);
        my $off = do { local $CONF->{'pwe'}->{'rb_cache'} = 0; $W->genTmpl('templates/t34_json.tmpl', rb_list => [$rel]); };
        $nonempty++ if (length($on) > 2);
        next if ($on eq $off);
        $bad++;
        diag("$rel: vysledek z cache se lisi od vyhodnoceni sablonou\n cache:   $on\n sablona: $off");
    }
    is($bad, 0, 'vsechny staticke bundly enginu (' . scalar(@checked) . '): hash rb z cache = hash rb vyhodnoceny sablonou');
    ok($nonempty >= 10, "porovnani se tyka bundlu s texty ($nonempty)");
}

# ---------------------------------------------------------------------------------------------
# 7. Velikost cache je omezena
# ---------------------------------------------------------------------------------------------
{
    local $Libs::Web::RB_CACHE_MAX = 3;
    foreach my $i (1 .. 8) {
        put("${WEB}rb/m$i.tmpl", qq{[% SET rb.title = "m$i" %]\n\n});
        is($W->genTmpl('[% PROCESS templates/resource_bundle.tmpl %][% rb.title %]', rb_list => ["rb/m$i.tmpl"]), "m$i", "omezena cache: bundle m$i");
    }
    is($W->genTmpl('[% PROCESS templates/resource_bundle.tmpl %][% rb.title %]', rb_list => ['rb/m1.tmpl']), 'm1', 'omezena cache: vyrazeny zaznam se vyhodnoti znovu');
}

unlike(slurp("${WEB}ramdisk/engine.log"), qr/ \[E\] /, 'zadna chyba v logu') or diag(slurp("${WEB}ramdisk/engine.log"));

PWE::TestEnv::finish($E);
done_testing();
