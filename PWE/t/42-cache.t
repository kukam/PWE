#!/usr/bin/env perl
# Cache dat: sluzba Services::Cache (pamet procesu + soubory spolecne pro procesy jednoho kontejneru).
#   A. set / get / delete, typy hodnot, kopie
#   B. klice: overeni, nazev souboru jen z otisku, tvar a prava uloziste
#   C. platnost (ttl)
#   D. fetch
#   E. clear
#   F. hodnoty, ktere ulozit nejdou
#   G. limity: max_bytes, max_items, max_files, cleanup_every
#   H. vice procesu (fork): zmena z jineho procesu, otisk souboru, cely soubor pri soubehu
#   I. uloziste memory
#   J. selhani uloziste a poskozene soubory
#   K. cely engine (pwe.fcgi jako CGI): injektaz do stranky, cache spolecna pro procesy
# Cas vyprseni ridi promenna $Services::Cache::Cache::NOW (test nikde neceka).
use strict;
use warnings;

use Test::More;
use FindBin;
use File::Temp qw(tempdir);
use File::Path qw(make_path remove_tree);
use File::Find ();
use Digest::SHA qw(sha256_hex);
use Time::HiRes ();
use Storable    ();
use POSIX       ();
use lib "$FindBin::Bin/lib";
use lib "$FindBin::Bin/../tools/lib";
use PWE::TestEnv;

plan skip_all => 'chybi Template / CGI::Fast (spust v kontejneru: make test)' unless (eval { require Template; require CGI::Fast; require PWE::ToolEnv; 1 });
PWE::ToolEnv->import(qw(run_cgi parse_response));

my $ROOT = PWE::TestEnv::root();
my $TMP  = tempdir('pwe-t42-XXXXXX', TMPDIR => 1, CLEANUP => 1);
my $WEB  = "$TMP/web/";

sub put {
    my ($file, $text) = @_;
    (my $dir = $file) =~ s{/[^/]+$}{};
    make_path($dir) unless (-d $dir);
    open(my $fh, '>', $file) or die "$file: $!";
    binmode($fh);
    print $fh $text;
    close($fh);
}

sub slurp {
    my ($file) = @_;
    open(my $fh, '<', $file) or return '';
    binmode($fh);
    local $/;
    my $t = <$fh>;
    close($fh);
    return (defined($t) ? $t : '');
}

# ---------------------------------------------------------------------------------------------
# Docasny web (dva koreny: pwe.home = docasny web, pwe.core = engine); sekci cache nema = vychozi hodnoty
# ---------------------------------------------------------------------------------------------
my $CONF_TEXT = <<'CONF';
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
        smtp_servers      => ['smtp_test'],
        enable_opt        => 1,
        save_opt_to       => "file",
        cgi_script_name   => undef,
        cgi_disableupload => 1,
        cgi_maxfilesize   => 1048576,
        assets_file       => "/favicon.ico, robots.txt",
        assets_dir        => "assets/, static/",
        assets_browse_dir => "",
        default_page      => "cch",
        default_func      => "default",
        require_core      => ">=1.0",
        core_pages        => ["errorPage", "systemPage"],
        core_sites        => ["Default"],
        core_services     => ["Cache"],
        core_entities     => [],
        development       => 0,
        prettyhtml        => 0,
        health_path       => "/healthz",
        strict_validation => 1,
    },
    smtp_test => { host => "127.0.0.1", port => 1, timeout => 1, debug => 0, hello => "pwe.test" },
    http => {
        http_host_path      => "/",
        layout_error_header => "templates/LayoutErrorHeader.html",
        layout_error_body   => "templates/LayoutErrorBody.html",
        languages           => ["CZE", "EN"],
        name                => 'PWE T42',
        title               => 'PWE T42',
        keywords            => '',
        description         => 'fixture',
        cookie_name         => 'PWE-T42',
        base_url            => 'test.local',
        cookie_expire_guest => 2,
        cookie_expire_user  => 30,
        csrf_check          => 0,
    },
    web  => { email_admin => 'admin@test.local', email_subtitle => 'PWE T42' },
    tmpl => { croot => "ramdisk/templates/", cache => 1 },
    log  => { loglevel => 1, logout => undef, log_delay => 0, log_delay_minimum => "0.001" },
};
CONF
put("${WEB}conf/web.conf", $CONF_TEXT);

my $PAGE_TEXT = <<'PAGE';
package Pages::cch::cch;

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $CACHE);

sub new {
    my ($class, $self, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI = $dbi; $LOG = $log; $CONF = $conf; $USER = $user;
    $WEB = $web; $VALIDATE = $validate; $ENTITIES = $entities;

    $self->{'func'}->{$_} = [] foreach (qw(default api));

    bless $self, $class;
    return $self;
}

sub Service_Cache { my ($self, $input) = @_; $CACHE = $input; }

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
}

sub out {
    my ($self, $text) = @_;
    print "Content-Type: text/plain\n\n$text";
    return;
}

sub default {
    my $self = shift;
    return $self->out("FUNC default");
}

# sluzba z kodu stranky: ?func=api&op=fetch|set|get|delete|clear&key=..&value=..
sub api {
    my $self = shift;

    my $op    = $USER->getParam('op',    0, 'get');
    my $key   = $USER->getParam('key',   0, '');
    my $value = $USER->getParam('value', 0, '');

    if ($op eq 'fetch') {
        my $ran = 0;
        my $v   = $CACHE->fetch($key, 60, sub { $ran = 1; return { pid => $$, value => $value, list => [1, 2, 3] }; });
        return $self->out("ran=$ran own=" . (($v->{'pid'} == $$) ? 1 : 0) . " value=$v->{'value'} list=" . join(',', @{$v->{'list'}}));
    }
    return $self->out("set=" . $CACHE->set($key, $value, 60)) if ($op eq 'set');
    return $self->out("delete=" . $CACHE->delete($key))       if ($op eq 'delete');
    return $self->out("clear=" . $CACHE->clear($key))         if ($op eq 'clear');

    my $v = $CACHE->get($key);
    return $self->out(defined($v) ? "value=$v" : "miss");
}

1;
PAGE
put("${WEB}Pages/cch/cch.pm",     $PAGE_TEXT);
put("${WEB}Pages/cch/rb.tmpl",    "[% SET rb.cch.title = \"T42\" %]\n\n");
put("${WEB}Pages/cch/rb_EN.tmpl", "[% SET rb.cch.title = \"T42\" %]\n\n");

my $E = PWE::TestEnv->boot(app => $WEB, core => $ROOT, logout => 'ramdisk/engine.log', loglevel => 3);
my ($P, $S, $C) = @{$E}{qw(PAGES SERVICES CONF)};
my $LOGFILE = "${WEB}ramdisk/engine.log";
my $DIR     = "${WEB}ramdisk/cache/";

# $NOW = cas sluzby pro vyprseni polozek (stejna promenna pod kratsim jmenem)
our $NOW;
{
    no warnings 'once';
    *NOW = \$Services::Cache::Cache::NOW;
}

sub logtail { my $from = shift; return substr(slurp($LOGFILE), $from); }
sub loglen  { return length(slurp($LOGFILE)); }
sub wipe    { remove_tree($DIR); }

# nova instance sluzby = stav cerstve spusteneho procesu (prazdna pamet) nad stejnymi soubory
sub fresh { return Services::Cache::Cache->new(@{$E}{qw(CONF LOG VALIDATE DBI ENTITIES USER WEB)}); }

sub file_of { my $h = sha256_hex($_[0]); return $DIR . substr($h, 0, 2) . "/$h.cache"; }
sub expire_of { return ((slurp(file_of($_[0])) =~ /\APWEC1 ([0-9]+) /) ? $1 : undef); }

# vsechny soubory pod adresarem (i docasne), s cestou
sub files {
    my $dir = (@_ ? $_[0] : $DIR);
    my @f;
    File::Find::find({ no_chdir => 1, wanted => sub { push(@f, $File::Find::name) if (-f $File::Find::name); } }, $dir) if (-d $dir);
    @f = sort @f;
    return @f;
}

# soubor klice se tvari jako zmeneny pred 100 sekundami - pamet mu pak veri podle otisku (stat)
sub age {
    my $t = time() - 100;
    utime($t, $t, file_of($_[0])) or die "utime: $!";
}

# kod v jinem procesu; vraci jeho navratovy kod (0 = dobehl bez vyjimky)
sub child {
    my $code = shift;
    my $pid  = fork();
    die "fork: $!" unless (defined($pid));
    if ($pid == 0) {
        my $ok = eval { $code->(); 1 };
        POSIX::_exit($ok ? 0 : 1);
    }
    waitpid($pid, 0);
    return $? >> 8;
}

ok($S->isExistService('Cache'), 'sluzba Cache z enginu je nactena (pwe.core_services)');
my $T = $S->getServiceObject('Cache');
isa_ok($T, 'Services::Cache::Cache');
ok($P->isExistPage('cch'), 'stranka s injektazi Service_Cache je nactena');
ok(!$T->can('newRequest') && !$T->can('flush') && !$T->can('autostart'), 'sluzba nema zadny hook requestu ani startu');
ok(!-e $DIR, 'nacteni sluzby nic nezaklada');

# =====================================================================================================
# A. set / get / delete, typy hodnot, kopie
# =====================================================================================================
$NOW = 1800000000;
{
    is($T->get('nic'),    undef, 'get: neznamy klic -> undef');
    is($T->delete('nic'), 1,     'delete: neznamy klic -> 1');
    is($T->clear('nic:'), 0,     'clear: nic ke smazani -> 0');
    ok(!-e $DIR, 'get, delete ani clear adresar nezakladaji');

    is($T->set('a', 'hodnota'), 1,         'set: skalar -> 1');
    is($T->get('a'),            'hodnota', 'get: vraci ulozenou hodnotu');
    is($T->set('a', 'druha'),   1,         'set: prepis klice');
    is($T->get('a'),            'druha',   '... get vraci novou hodnotu');

    my $data = {
        title => "P\xc5\x99\xc3\xadli\xc5\xa1 \xc5\xbelu\xc5\xa5ou\xc4\x8dk\xc3\xbd",
        list  => [1, 2.5, 'tri', undef, [4, { five => 5 }]],
        empty => {},
        none  => undef,
        zero  => 0,
        str0  => '0',
        ''    => 'prazdny klic hashe',
    };
    is($T->set('struct', $data), 1, 'set: vnorena struktura');
    my $got = $T->get('struct');
    is_deeply($got, $data, 'get: struktura je stejna');
    ok(!utf8::is_utf8($got->{'title'}), 'retezec bajtu (UTF-8) zustal retezcem bajtu');

    my $chars = "\x{159}e\x{10d} \x{1F600}";
    $T->set('chars', $chars);
    my $back = $T->get('chars');
    ok(utf8::is_utf8($back) && $back eq $chars, 'retezec znaku se vraci jako stejny retezec znaku');

    my $binary = join('', map { chr($_) } 0 .. 255) x 3;
    $T->set('binary', $binary);
    ok($T->get('binary') eq $binary, 'binarni data se vraci bajt po bajtu');

    is($T->set('zero', 0), 1, 'set: 0 je hodnota');
    my $zero = $T->get('zero');
    ok(defined($zero) && $zero eq '0', '... a get ji vrati');
    is($T->set('empty', ''), 1, "set: '' je hodnota");
    my $empty = $T->get('empty');
    ok(defined($empty) && $empty eq '', '... a get ji vrati');
    is($T->get('struct')->{'list'}->[3], undef, 'undef uvnitr struktury zustava');

    # kopie
    my $orig = { list => [1, 2, 3], h => { a => 1 } };
    my $same = { list => [1, 2, 3], h => { a => 1 } };
    $T->set('copy', $orig);
    push(@{$orig->{'list'}}, 4);
    $orig->{'h'}->{'a'} = 'zmeneno';
    is_deeply($T->get('copy'), $same, 'zmena puvodni struktury po set hodnotu v cache nezmeni');

    my $g1 = $T->get('copy');
    $g1->{'h'}->{'a'} = 'zmeneno';
    push(@{$g1->{'list'}}, 9);
    delete($g1->{'list'});
    is_deeply($T->get('copy'), $same, 'zmena vracene struktury hodnotu v cache nezmeni');

    # totez, kdyz hodnotu vraci pamet procesu (soubor se od nacteni nezmenil)
    age('copy');
    $T->get('copy');
    my $mem = $T->{'stat'}->{'mem'};
    my $g2  = $T->get('copy');
    my $g3  = $T->get('copy');
    is($T->{'stat'}->{'mem'}, $mem + 2, 'dve cteni z pameti procesu');
    isnt($g2,             $g3,             'kazde cteni vraci novou kopii');
    isnt($g2->{'list'},   $g3->{'list'},   '... i vnorenych casti');
    $g2->{'h'}->{'a'} = 'zmeneno';
    @{$g2->{'list'}} = ();
    is_deeply($T->get('copy'), $same, 'zmena kopie z pameti procesu hodnotu v cache nezmeni');
    is($T->{'stat'}->{'mem'}, $mem + 3, '... i ta byla z pameti');

    # delete, set undef
    is($T->delete('a'), 1,     'delete vraci 1');
    is($T->get('a'),    undef, 'po delete klic v cache neni');
    ok(!-e file_of('a'), '... ani jeho soubor');
    ok(-e file_of('struct'), 'delete se netyka jinych klicu');

    is($T->set('u', 'x'),   1,     'priprava: klic s hodnotou');
    is($T->set('u', undef), 0,     'set undef vraci 0');
    is($T->get('u'),        undef, '... a klic smaze');
    ok(!-e file_of('u'), '... i jeho soubor');
}

# =====================================================================================================
# B. klice
# =====================================================================================================
{
    wipe();
    my $A = fresh();

    foreach my $bad ([undef, 'undef'], ['', 'prazdny'], [['a'], 'odkaz na pole'], [{ a => 1 }, 'odkaz na hash'], ['k' x 513, '513 bajtu']) {
        is($A->set($bad->[0], 'x'), 0,     "neplatny klic ($bad->[1]): set vraci 0");
        is($A->get($bad->[0]),      undef, '... get undef');
        is($A->delete($bad->[0]),   0,     '... delete 0');
    }
    is(scalar(files()), 0, 'neplatny klic nic neulozi');

    my %why = ('neni definovany' => undef, 'je prazdny' => '', 'je odkaz' => ['a']);
    foreach my $why (sort keys %why) {
        $A->{'noticed'} = {};
        my $from = loglen();
        $A->get($why{$why});
        like(logtail($from), qr/\[W\][^\n]*Cache: neplatny klic - \Q$why\E/, "neplatny klic je v logu jako varovani ($why)");
    }
    {
        $A->{'noticed'} = {};
        my $from = loglen();
        $A->set('tajne:' . ('k' x 600), 'hodnota-do-logu-nepatri') for (1 .. 5);
        $A->get('tajne:' . ('k' x 600)) for (1 .. 5);
        my $log = logtail($from);
        my @w   = ($log =~ /\[W\][^\n]*Cache: neplatny klic - 'tajne' ma 606 bajtu, nejvys 512/g);
        is(scalar(@w), 1, 'dlouhy klic: v logu jen zacatek pred dvojteckou, jednou za minutu');
        unlike($log, qr/kkkk|hodnota-do-logu/, '... zbytek klice ani hodnota v logu nejsou');
        like($log, qr/Cache: neplatny klic[^\n]*; volano z main:[0-9]+$/m, '... a je v nem misto, odkud byla sluzba zavolana');

        my $runs = 0;
        is($A->fetch('', 60, sub { $runs++; return 'spocitano'; }), 'spocitano', 'fetch s neplatnym klicem: hodnota z funkce');
        $A->fetch('', 60, sub { $runs++; return 'spocitano'; });
        is($runs, 2, '... ale nic se neuklada');
    }
    is($A->keyLabel('menu:cs:1'),             'menu',         'keyLabel: zacatek pred dvojteckou');
    is($A->keyLabel("a b\n<i>:x"),            'a_b__i_',      'keyLabel: jen bezpecne znaky');
    is($A->keyLabel(('x' x 100) . ':1'),      'x' x 32,       'keyLabel: nejvys 32 znaku');
    is($A->keyLabel(':zacina dvojteckou'),    '',             'keyLabel: klic zacinajici dvojteckou');
    is($A->keyLabel('C0A1B2C3D4E5F6'),        '',             'keyLabel: klic bez dvojtecky se do logu nepise vubec');

    is($A->set('k' x 512, 'max'), 1,     'klic 512 bajtu je platny');
    is($A->get('k' x 512),        'max', '... a cte se');

    # nazev souboru jen z otisku: klic nemuze ukazat mimo adresar cache
    wipe();
    my @before = files($TMP);
    my @odd    = (
        '../../../etc/passwd', '/etc/passwd', '../conf/web.conf', 'a/b/c', '..', '.', "a\0b", "a\0", 'a', ' ', "radek\nPWEC1 1 1 1\n",
        join('', map { chr($_) } 0 .. 255), "menu:\xc5\x99", '*?[]{}$`|;&<>', 'x' x 512,
    );
    my $n = 0;
    is($A->set($_, 'v' . $n++), 1, 'klic se zvlastnimi znaky se ulozi') foreach (@odd);
    $n = 0;
    my $wrong = 0;
    foreach my $key (@odd) { $wrong++ unless (($A->get($key) || '') eq 'v' . $n++); }
    is($wrong, 0, 'kazdy klic se zvlastnimi znaky vraci svou hodnotu (zadne dva nesplyvaji)');
    my @f = files();
    is(scalar(@f), scalar(@odd), 'jeden klic = jeden soubor');
    is(scalar(grep { $_ !~ m{\A\Q$DIR\E([0-9a-f]{2})/\1[0-9a-f]{62}\.cache\z} } @f), 0, 'soubory jsou <adresar>/<dva znaky otisku>/<otisk>.cache');
    is_deeply([@f], [sort map { file_of($_) } @odd], 'otisk = SHA-256 klice');
    is_deeply([grep { index($_, $DIR) != 0 } files($TMP)], [@before], 'mimo adresar cache nevznikl zadny soubor');
    ok(!-e "$TMP/etc" && !-e "${WEB}etc" && !-e '/etc/passwd.cache', '... ani podle cesty v klici');

    # retezec znaku jako klic = jeho bajty v UTF-8
    my $wide  = "menu:\x{159}editel";
    my $bytes = $wide;
    utf8::encode($bytes);
    is(eval { $A->set($wide, 'W') }, 1,   'klic jako retezec znaku (ne bajtu) neskonci chybou');
    is($A->get($bytes),               'W', '... a je to stejny klic jako jeho bajty v UTF-8');
    is($A->get($wide),                'W', '... cteny obema zpusoby');

    # tvar a prava uloziste
    wipe();
    $A->set('hlavicka:1', [1, 2, 3], 120);
    my $file = file_of('hlavicka:1');
    my $raw  = slurp($file);
    like($raw, qr/\APWEC1 [0-9]+ 10 [0-9]+\nhlavicka:1/, 'soubor: radek hlavicky a klic');
    my ($expire, $klen, $blen) = ($raw =~ /\APWEC1 ([0-9]+) ([0-9]+) ([0-9]+)\n/);
    is($expire, $NOW + 120, 'hlavicka: cas vyprseni');
    is(length($raw), length("PWEC1 $expire $klen $blen\n") + $klen + $blen, 'hlavicka: delka klice a hodnoty odpovida souboru');
    is_deeply(${ Storable::thaw(substr($raw, -$blen)) }, [1, 2, 3], 'za klicem je hodnota (Storable)');
    is(sprintf('%04o', (stat($file))[2] & 07777), '0600', 'soubor ma prava 0600');
    (my $shard = $file) =~ s{/[^/]+\z}{};
    is(sprintf('%04o', (stat($shard))[2] & 07777), '0700', 'podadresar ma prava 0700');
    is(sprintf('%04o', (stat($DIR))[2] & 07777),   '0700', 'adresar cache ma prava 0700');
    is(scalar(grep { m{/\.tmp\.} } files()), 0, 'po zapisu nezbyl docasny soubor');
    is($A->fileDir(), $DIR, 'fileDir: vychozi ramdisk/cache/ v adresari webu');
    {
        local $C->{'cache'}->{'dir'} = "$TMP/abs-cache";
        is($A->fileDir(), "$TMP/abs-cache/", 'cache.dir jako absolutni cesta, s koncovym lomitkem');
        is($A->set('abs', 1), 1, '... zapis do ni');
        is(scalar(files("$TMP/abs-cache")), 1, '... soubor je tam');
        local $C->{'cache'}->{'dir'} = 'ramdisk//jina/';
        is($A->fileDir(), "${WEB}ramdisk/jina/", 'cache.dir relativne k adresari webu');
    }
}

# =====================================================================================================
# C. platnost (ttl)
# =====================================================================================================
{
    wipe();
    my $A = fresh();

    $A->set('t', 'v', 60);
    is(expire_of('t'), $NOW + 60, 'ttl z volani');
    $NOW += 59;
    is($A->get('t'), 'v', 'sekundu pred koncem platnosti hodnota plati');
    $NOW += 1;
    is($A->get('t'), undef, 'po uplynuti ttl get vraci undef');
    ok(!-e file_of('t'), '... a soubor vyprsele polozky je smazany');

    # vyprseni polozky, kterou drzi pamet procesu
    $A->set('tm', 'v', 60);
    age('tm');
    $A->get('tm');
    my $mem = $A->{'stat'}->{'mem'};
    is($A->get('tm'), 'v', 'polozka v pameti procesu plati');
    is($A->{'stat'}->{'mem'}, $mem + 1, '... a je z pameti');
    $NOW += 60;
    is($A->get('tm'), undef, 'polozka v pameti procesu vyprsi stejne');
    ok(!exists($A->{'mem'}->{'tm'}) && !-e file_of('tm'), '... a zmizi z pameti i z disku');

    $A->set('d', 'v');
    is(expire_of('d'), $NOW + 300, 'bez ttl plati vychozi cache.ttl = 300');
    $A->set('d', 'v', 0);
    is(expire_of('d'), $NOW + 300, 'ttl 0 = vychozi');
    $A->set('d', 'v', undef);
    is(expire_of('d'), $NOW + 300, 'ttl undef = vychozi');
    {
        local $C->{'cache'}->{'ttl'} = 10;
        $A->set('d', 'v');
        is(expire_of('d'), $NOW + 10, 'vychozi ttl z conf cache.ttl');
        $A->set('d', 'v', 20);
        is(expire_of('d'), $NOW + 20, '... ttl z volani ma prednost');
        local $C->{'cache'}->{'ttl'} = 'deset';
        $A->set('d', 'v');
        is(expire_of('d'), $NOW + 300, 'neplatne cache.ttl -> 300');
        local $C->{'cache'}->{'ttl'} = 99999999;
        $A->set('d', 'v');
        is(expire_of('d'), $NOW + 2592000, 'cache.ttl nad 30 dni -> 30 dni');
    }
    $A->set('cap', 'v', 2592001);
    is(expire_of('cap'), $NOW + 2592000, 'ttl nad 30 dni -> 30 dni');
    $A->set('cap', 'v', 2592000);
    is(expire_of('cap'), $NOW + 2592000, 'ttl 30 dni');

    foreach my $bad ('5m', -1, 1.5, [60], ' 60') {
        $A->{'noticed'} = {};
        my $from = loglen();
        is($A->set('badttl', 'v', $bad), 1, 'neplatne ttl: hodnota se ulozi (' . (ref($bad) ? 'odkaz' : "'$bad'") . ')');
        is(expire_of('badttl'), $NOW + 300, '... s vychozi platnosti');
        like(logtail($from), qr/\[W\][^\n]*Cache: neplatne ttl/, '... a varovanim v logu');
    }

    # hodiny skocily zpet: polozka s koncem platnosti dal nez 30 dni neplati
    $A->set('back', 'v', 60);
    $NOW -= 2592000 + 100;
    is($A->get('back'), undef, 'cas vyprseni dal nez 30 dni od ted: polozka neplati');
    $NOW += 2592000 + 100;
    ok(!-e file_of('back'), '... a je smazana');
}

# =====================================================================================================
# D. fetch
# =====================================================================================================
{
    wipe();
    my $A = fresh();

    my $runs = 0;
    my $code = sub { $runs++; return { n => $runs, list => [1, 2] }; };

    my $v1 = $A->fetch('f:1', 60, $code);
    is($runs, 1, 'fetch: klic v cache neni -> funkce se zavola');
    is_deeply($v1, { n => 1, list => [1, 2] }, '... a fetch vraci jeji vysledek');
    is(expire_of('f:1'), $NOW + 60, '... ulozeny na ttl z volani');

    my $v2 = $A->fetch('f:1', 60, $code);
    is($runs, 1, 'fetch: klic v cache je -> funkce se nevola');
    is_deeply($v2, { n => 1, list => [1, 2] }, '... a fetch vraci hodnotu z cache');
    $v1->{'list'}->[0] = 'zmeneno';
    $v2->{'n'} = 'zmeneno';
    is_deeply($A->fetch('f:1', 60, $code), { n => 1, list => [1, 2] }, 'zmena hodnot vracenych z fetch cache nezmeni');
    is_deeply($A->get('f:1'), { n => 1, list => [1, 2] }, 'hodnotu z fetch cte i get');

    $NOW += 60;
    is($A->fetch('f:1', 60, $code)->{'n'}, 2, 'po vyprseni se funkce vola znovu');
    is($A->fetch('f:d', undef, sub { return 'x'; }), 'x', 'fetch bez ttl');
    is(expire_of('f:d'), $NOW + 300, '... plati vychozi cache.ttl');

    # vyjimka z funkce
    my $n = 0;
    ok(!eval { $A->fetch('f:die', 60, sub { $n++; die "boom\n"; }); 1 }, 'vyjimka z funkce projde k volajicimu');
    is($@, "boom\n", '... beze zmeny');
    is($A->get('f:die'), undef, '... a nic se neulozi');
    ok(!-e file_of('f:die'), '... ani soubor');
    my $obj = bless({ code => 7 }, 'T42::Error');
    ok(!eval { $A->fetch('f:die', 60, sub { die $obj; }); 1 }, 'vyjimka objektem');
    is($@, $obj, '... dorazi jako tentyz objekt');
    is($A->fetch('f:die', 60, sub { $n++; return 'ok'; }), 'ok', 'dalsi fetch funkci vola znovu');
    is($n, 2, '... (dve volani)');

    # undef se neuklada
    $n = 0;
    is($A->fetch('f:undef', 60, sub { $n++; return undef; }), undef, 'funkce vraci undef -> fetch vraci undef');
    is($A->fetch('f:undef', 60, sub { $n++; return; }),       undef, 'funkce bez navratove hodnoty -> undef');
    is($n, 2, '... a nic se neulozilo (funkce se vola pokazde)');
    ok(!-e file_of('f:undef'), '... zadny soubor');

    # 0 a '' jsou hodnoty
    $n = 0;
    my @false = (0, '', '0');
    foreach my $i (0 .. $#false) {
        $A->fetch("f:false:$i", 60, sub { $n++; return $false[$i]; });
        my $again = $A->fetch("f:false:$i", 60, sub { $n++; return 'jina'; });
        ok(defined($again) && $again eq $false[$i], "nepravdiva hodnota '$false[$i]' se ulozi a vrati");
    }
    is($n, 3, '... funkce se pro kazdou volala jen jednou');

    is($A->fetch('f:ctx', 60, sub { return (wantarray ? 'seznam' : 'skalar'); }), 'skalar', 'funkce se vola ve skalarnim kontextu');

    # hodnota, kterou ulozit nejde: fetch ji vrati, ale neulozi
    $n = 0;
    my $o1 = $A->fetch('f:obj', 60, sub { $n++; return bless({}, 'T42::Obj'); });
    my $o2 = $A->fetch('f:obj', 60, sub { $n++; return bless({}, 'T42::Obj'); });
    is(ref($o1) . ref($o2), 'T42::ObjT42::Obj', 'hodnotu, kterou ulozit nejde, fetch vrati');
    is($n, 2, '... a pocita ji pokazde');

    # chyba v kodu: treti argument neni funkce
    foreach my $bad ('neni funkce', undef, { a => 1 }) {
        ok(!eval { $A->fetch('f:code', 60, $bad); 1 }, 'fetch bez odkazu na funkci konci vyjimkou');
    }
    like($@, qr/\ACache: fetch\(\) potrebuje jako treti argument odkaz na funkci/, '... s textem sluzby');
    ok(!eval { $A->fetch('f:1', 60, 'neni funkce'); 1 }, '... i kdyz klic v cache je');
}

# =====================================================================================================
# E. clear
# =====================================================================================================
{
    wipe();
    my $A = fresh();

    $A->set("menu:$_", "m$_") foreach (qw(cs en de));
    $A->set("page:$_", "p$_") foreach (1 .. 3);
    $A->set('menu', 'bez dvojtecky');
    $A->set('jine', 1);
    age("menu:cs");
    $A->get($_) foreach ('menu:cs', 'menu:en', 'page:1');    # cast klicu drzi i pamet procesu

    is($A->clear('menu:'), 3, 'clear s prefixem vraci pocet smazanych klicu');
    is(join(',', map { defined($A->get("menu:$_")) ? 1 : 0 } qw(cs en de)), '0,0,0', '... klice s prefixem jsou pryc');
    is(scalar(grep { index($_, 'menu:') == 0 } keys %{$A->{'mem'}}), 0, '... i z pameti procesu');
    is($A->get('menu'), 'bez dvojtecky', '... klic kratsi nez prefix zustal');
    is(join(',', map { $A->get("page:$_") } 1 .. 3), 'p1,p2,p3', '... ostatni klice zustaly');

    is($A->clear('page:1'),     1, 'prefix = cely klic');
    is($A->clear('page:22222'), 0, 'prefix delsi nez klic nic nesmaze');
    is($A->clear('neni'),       0, 'prefix bez klicu');
    is($A->clear('k' x 600),    0, 'prefix delsi nez nejdelsi klic');
    is(scalar(files()), 4, 'zbyly 4 klice');

    is($A->clear(),     4, 'clear bez prefixu smaze vse');
    is(scalar(files()), 0, '... zadny soubor nezbyl');
    $A->set("x$_", $_) foreach (1 .. 3);
    is($A->clear(''), 3, "clear('') smaze vse");
    $A->set("x$_", $_) foreach (1 .. 3);
    is($A->clear(undef), 3, 'clear(undef) smaze vse');
    is($A->clear(),      0, 'clear nad prazdnou cache');

    # prefix je retezec bajtu, ne vzor
    $A->set("b\0:1", 1);
    $A->set("b\0:2", 2);
    $A->set('b:3',   3);
    $A->set('b.3',   4);
    $A->set('a*c',   5);
    $A->set('abc',   6);
    is($A->clear("b\0:"), 2, 'prefix s nulovym bajtem');
    is($A->clear('b.'),   1, 'tecka v prefixu neni zastupny znak');
    is($A->clear('a*'),   1, 'hvezdicka v prefixu neni zastupny znak');
    is(join(',', map { defined($A->get($_)) ? 1 : 0 } ('b:3', 'abc')), '1,1', '... ostatni klice zustaly');

    my $wide = "menu:\x{159}";
    $A->set("menu:\xc5\x99editel", 1);
    $A->set("menu:reditel",        2);
    is($A->clear($wide), 1, 'prefix jako retezec znaku = jeho bajty v UTF-8');

    # odkaz misto prefixu: smaze se vse (cache nesmi vratit nic stareho), v logu varovani
    $A->{'noticed'} = {};
    my $from = loglen();
    my $left = scalar(files());
    is($A->clear(['menu:']), $left, 'clear s odkazem smaze vse');
    like(logtail($from), qr/\[W\][^\n]*Cache: clear\(\) dostalo odkaz misto prefixu/, '... s varovanim v logu');

    # pruchod pri clear s prefixem smaze i vyprsele soubory (do poctu se nepocitaji)
    $A->set('old:1',  1, 10);
    $A->set('keep:1', 1, 100);
    $NOW += 20;
    is($A->clear('zzz'), 0, 'clear: zadny klic s prefixem');
    ok(!-e file_of('old:1') && -e file_of('keep:1'), '... vyprsely soubor pri pruchodu zmizel, platny zustal');
}

# =====================================================================================================
# F. hodnoty, ktere ulozit nejdou
# =====================================================================================================
{

    package T42::Obj;
    sub new { return bless({ tajne => 'heslo123' }, $_[0]); }
}
{
    wipe();
    my $A = fresh();

    require Tie::Hash;
    tie(my %tied, 'Tie::StdHash');
    $tied{'a'} = 1;
    my $cycle = { name => 'cyklus', list => [] };
    push(@{$cycle->{'list'}}, $cycle);

    my @bad = (
        ['odkaz na funkci',         sub { return 'heslo123'; },                    'odkaz typu CODE'],
        ['vnoreny odkaz na funkci', { a => [1, { cb => sub { return 1; } }] },      'odkaz typu CODE'],
        ['glob',                    \*STDOUT,                                       'odkaz typu GLOB'],
        ['vnoreny glob',            [1, [\*STDIN]],                                 'odkaz typu GLOB'],
        ['objekt',                  T42::Obj->new(),                                'objekt tridy T42::Obj'],
        ['vnoreny objekt',          { list => [T42::Obj->new()] },                  'objekt tridy T42::Obj'],
        ['regularni vyraz',         qr/heslo123/,                                   'objekt tridy Regexp'],
        ['odkaz na skalar',         \'heslo123',                                    'odkaz typu SCALAR'],
        ['odkaz na odkaz',          \\'heslo123',                                   'odkaz typu REF'],
        ['svazany hash (tie)',      { t => \%tied },                                'svazanou promennou (tie)'],
        ['cyklus',                  $cycle,                                         'cyklus'],
    );
    foreach my $case (@bad) {
        my ($name, $value, $text) = @{$case};
        my $key = 'bad:tajny-klic-uzivatele';
        is($A->set($key, 'predchozi hodnota'), 1, "$name: priprava - klic ma hodnotu");
        $A->{'noticed'} = {};
        my $from = loglen();
        is(eval { $A->set($key, $value) }, 0, "$name: set vraci 0");
        is($A->get($key), undef, '... a v cache nezustala ani predchozi hodnota');
        my $log = logtail($from);
        like($log, qr/\[W\][^\n]*Cache: hodnota klice 'bad' se neulozila - obsahuje \Q$text\E \(ulozit jde jen skalar, pole a hash\)/, '... varovani se zacatkem klice a duvodem');
        unlike($log, qr/tajny-klic|heslo123|predchozi/, '... bez zbytku klice a bez hodnoty');
    }
    @{$cycle->{'list'}} = ();
    is(scalar(files()), 0, 'zadna z nich se neulozila');

    # glob jako skalar projde kontrolou typu, ale serializovat nejde
    $A->{'noticed'} = {};
    my $from = loglen();
    is(eval { $A->set('bad:glob', *STDOUT) }, 0, 'glob jako skalar: set vraci 0 (bez vyjimky)');
    like(logtail($from), qr/\[W\][^\n]*Cache: hodnota klice 'bad' se neulozila - nejde serializovat/, '... s varovanim');

    # varovani stejneho druhu nejvys jednou za minutu
    $A->{'noticed'} = {};
    $from = loglen();
    $A->set('bad:1', sub { 1 }) for (1 .. 10);
    my $log = logtail($from);
    my @w   = ($log =~ /\[W\][^\n]*Cache: hodnota klice/g);
    is(scalar(@w), 1, 'opakovana chyba v kodu stranky log nezahlti');
    like($log, qr/Cache: hodnota klice[^\n]*; volano z main:[0-9]+$/m, 'varovani uvadi misto, odkud byla sluzba zavolana');

    # klic bez dvojtecky muze byt cely udaj navstevnika (id session): do logu se nepise
    $A->{'noticed'} = {};
    $from = loglen();
    is($A->set('C0A1B2C3D4E5F6-sid-navstevnika', sub { 1 }), 0, 'klic bez dvojtecky: hodnota, kterou ulozit nejde');
    $log = logtail($from);
    like($log, qr/\[W\][^\n]*Cache: hodnota klice '' se neulozila/, '... varovani bez textu klice');
    unlike($log, qr/C0A1B2|sid-navstevnika/, '... klic v logu neni');

    # tataz cast struktury na dvou mistech neni cyklus
    my $shared = [1, 2];
    is($A->set('shared', { a => $shared, b => $shared, c => [$shared, $shared] }), 1, 'opakovany odkaz na tutez cast (bez cyklu) se ulozi');
    is_deeply($A->get('shared'), { a => [1, 2], b => [1, 2], c => [[1, 2], [1, 2]] }, '... a vrati');
}

# =====================================================================================================
# G. limity
# =====================================================================================================
# --- max_bytes ----------------------------------------------------------------------------------------
{
    wipe();
    my $A = fresh();
    local $C->{'cache'}->{'max_bytes'} = 200;

    $A->set('big:1', 'predchozi');
    $A->{'noticed'} = {};
    my $from = loglen();
    is($A->set('big:1', 'x' x 500), 0, 'hodnota nad cache.max_bytes se neulozi');
    like(logtail($from), qr/\[W\][^\n]*Cache: hodnota klice 'big' se neulozila - ma [0-9]+ bajtu, limit cache\.max_bytes je 200/, '... s varovanim');
    is($A->get('big:1'), undef, '... a predchozi hodnota klice je pryc');

    my $fits = 'x' x 150;
    my $size = length(Storable::nfreeze(\$fits));
    {
        local $C->{'cache'}->{'max_bytes'} = $size;
        is($A->set('edge', $fits), 1, 'hodnota presne na limitu se ulozi');
        local $C->{'cache'}->{'max_bytes'} = $size - 1;
        is($A->set('edge', $fits), 0, 'o bajt vetsi uz ne');
    }
    is($A->set('struct', { list => [('polozka') x 100] }), 0, 'limit plati pro serializovanou strukturu');

    # soubor vetsi nez limit (zapsany s vyssim limitem) se necte
    {
        local $C->{'cache'}->{'max_bytes'} = 1048576;
        is($A->set('shrunk', 'y' x 5000), 1, 'priprava: hodnota 5000 bajtu s vychozim limitem');
    }
    is(fresh()->get('shrunk'), undef, 'soubor vetsi nez cache.max_bytes se necte');
    ok(!-e file_of('shrunk'), '... a smaze se');

    local $C->{'cache'}->{'max_bytes'} = 'hodne';
    is($A->set('default', 'z' x 100000), 1, 'neplatne cache.max_bytes -> vychozi 1048576');
    is($A->set('default', 'z' x 1048576), 0, '... hodnota 1 MiB + hlavicka Storable uz je nad limit');
}

# --- max_items ----------------------------------------------------------------------------------------
{
    wipe();
    my $A = fresh();
    local $C->{'cache'}->{'max_items'} = 3;

    $A->set("i$_", "v$_") foreach (1 .. 5);
    is(scalar(keys %{$A->{'mem'}}), 0, 'uloziste file: set pamet procesu neplni (naplni ji cteni)');
    $A->get("i$_") foreach (1 .. 5);
    is(join(',', sort keys %{$A->{'mem'}}), 'i3,i4,i5', 'pamet procesu drzi nejvys cache.max_items polozek - posledni pouzite');
    $A->get('i3');
    $A->get('i1');
    is(join(',', sort keys %{$A->{'mem'}}), 'i1,i3,i5', 'zahodi se nejdele nepouzita, ne nejstarsi');
    is(join(',', map { $A->get("i$_") } 1 .. 5), 'v1,v2,v3,v4,v5', 'polozka vyrazena z pameti se precte ze souboru');
    cmp_ok(scalar(keys %{$A->{'mem'}}), '<=', 3, '... a limit plati dal');

    local $C->{'cache'}->{'storage'}   = 'memory';
    local $C->{'cache'}->{'max_items'} = 20;
    my $M = fresh();
    $M->set("m$_", $_) foreach (1 .. 20);
    is(scalar(keys %{$M->{'mem'}}), 20, 'uloziste memory: 20 polozek pri limitu 20');
    $M->set('m21', 21);
    is(scalar(keys %{$M->{'mem'}}), 18, 'nad limitem se zahodi desetina limitu najednou');
    is(join(',', map { defined($M->get("m$_")) ? 1 : 0 } (1, 2, 3, 4, 21)), '0,0,0,1,1', '... nejdele nepouzite');

    local $C->{'cache'}->{'max_items'} = 0;
    my $D = fresh();
    $D->set("d$_", $_) foreach (1 .. 1001);
    is(scalar(keys %{$D->{'mem'}}), 900, 'neplatne cache.max_items -> vychozi 1000');
}

# --- max_files ----------------------------------------------------------------------------------------
{
    wipe();
    my $A = fresh();
    local $C->{'cache'}->{'max_files'} = 5;

    is(join('', map { $A->set("f$_", $_, 60) } 1 .. 5), '11111', 'do cache.max_files se uklada');
    my $from = loglen();
    is($A->set('f6', 6, 60), 0,     'plne uloziste: novy klic se neulozi');
    is($A->get('f6'),        undef, '... a neni ani v pameti procesu');
    is($A->set('f7', 7, 60), 0,     '... ani dalsi');
    my @w = (logtail($from) =~ /\[W\][^\n]*Cache: uloziste je plne \(5 souboru, conf cache\.max_files\)/g);
    is(scalar(@w), 1, 'na plne uloziste upozorni log jednou za proces');
    is(scalar(files()), 5, 'souboru je stale 5');

    is($A->set('f3', 'nova', 60), 1,      'prepis existujiciho klice projde i v plnem ulozisti');
    is($A->get('f3'),             'nova', '... a plati');
    $A->delete('f1');
    is($A->set('f6', 6, 60), 1, 'po smazani klice je misto pro novy');
    is($A->set('f7', 7, 60), 0, '... jen pro jeden');

    # jiny proces pocet souboru zjisti pruchodem
    my $B = fresh();
    $from = loglen();
    is($B->set('g1', 1, 60), 0, 'jiny proces: plne uloziste pozna pruchodem souboru');
    like(logtail($from), qr/\[W\][^\n]*Cache: uloziste je plne/, '... a upozorni take jednou');

    # vyprsele soubory misto uvolni
    $NOW += 61;
    is($A->set('f8', 8, 60), 1, 'plne uloziste: vyprsele soubory se smazou a novy klic se ulozi');
    is(scalar(files()), 1, '... zbyl jen on');
    is($B->set('g1', 1, 60), 1, 'jiny proces po uplynuti 10 s zjisti misto novym pruchodem');
}

# --- cleanup_every --------------------------------------------------------------------------------------
{
    wipe();
    my $A = fresh();
    local $C->{'cache'}->{'cleanup_every'} = 5;

    $A->set("old$_", 1, 10) foreach (1 .. 3);
    my $shard = file_of('old1');
    $shard =~ s{/[^/]+\z}{};
    put("$shard/" . ('0' x 64) . '.cache', "nesmysl\n");
    put("$shard/.tmp.999.1.stary", 'nedopsany soubor');
    put("$shard/.tmp.999.2.cerstvy", 'rozepsany soubor');
    my $old = time() - 7200;
    utime($old, $old, "$shard/.tmp.999.1.stary") or die "utime: $!";

    $NOW += 11;
    $A->set('n1', 1, 100);
    is(scalar(files()), 7, '4. ulozeni procesu: vyprsele soubory zatim lezi');
    $A->set('n2', 1, 100);
    is(join(',', map { (-e file_of($_)) ? 1 : 0 } qw(old1 old2 old3 n1 n2)), '0,0,0,1,1', 'kazde N-te ulozeni (cache.cleanup_every) smaze vyprsele soubory');
    ok(!-e "$shard/" . ('0' x 64) . '.cache', '... soubor jineho tvaru take');
    ok(!-e "$shard/.tmp.999.1.stary",         '... i docasny soubor starsi nez hodinu');
    ok(-e "$shard/.tmp.999.2.cerstvy",        '... cerstvy docasny soubor (rozepsany zapis) zustal');
    is($A->{'files'}, 2, '... a pocet souboru je prepocitany');

    local $C->{'cache'}->{'cleanup_every'} = 0;
    my $B = fresh();
    $B->set("z$_", 1, 10) foreach (1 .. 3);
    $NOW += 11;
    $B->set("y$_", 1, 100) foreach (1 .. 30);
    ok(-e file_of('z1'), 'cache.cleanup_every = 0: vyprsele soubory se pri ulozeni nemazou');
    is($B->get('z1'), undef, '... ale neplati');
    unlink("$shard/.tmp.999.2.cerstvy");
}

# =====================================================================================================
# H. vice procesu
# =====================================================================================================
{
    wipe();
    my $A = fresh();

    is(child(sub { $A->set('p', { from => 'dite', n => 1 }, 600) or die; }), 0, 'jiny proces uklada');
    is_deeply($A->get('p'), { from => 'dite', n => 1 }, 'hodnotu ulozenou jinym procesem rodic vidi');
    is(child(sub { $A->set('p', { from => 'dite', n => 2 }, 600) or die; }), 0, 'jiny proces prepisuje');
    is($A->get('p')->{'n'}, 2, 'prepis jinym procesem: rodic nevraci starou hodnotu z pameti');

    # nekolik prepisu hned po sobe, hodnota stejne dlouha
    my $stale = 0;
    foreach my $n (3 .. 9) {
        child(sub { $A->set('p', { from => 'dite', n => $n }, 600) or die; });
        $stale++ unless ($A->get('p')->{'n'} == $n);
    }
    is($stale, 0, 'sedm prepisu stejne dlouhou hodnotou behem okamziku: rodic pokazde vidi posledni');

    is(child(sub { $A->delete('p') or die; }), 0, 'jiny proces maze');
    is($A->get('p'), undef, 'smazani jinym procesem rodic vidi');

    $A->set("c:$_", $_, 600) foreach (1 .. 3);
    $A->set('d:1', 'zustane', 600);
    $A->get($_) foreach ('c:1', 'c:2', 'c:3', 'd:1');
    is(child(sub { ($A->clear('c:') == 3) or die; }), 0, 'jiny proces vola clear s prefixem');
    is(join(',', map { defined($A->get("c:$_")) ? 1 : 0 } 1 .. 3), '0,0,0', 'clear jinym procesem rodic vidi');
    is($A->get('d:1'), 'zustane', '... klic bez prefixu zustal');
    is(child(sub { $A->clear(); }), 0, 'jiny proces vola clear bez prefixu');
    is($A->get('d:1'), undef, '... a rodic nema nic');

    # pamet s duveryhodnym otiskem: nezmeneny soubor se necte, zmenu pozna stat
    $A->set('s', 'v1', 600);
    age('s');
    is($A->get('s'), 'v1', 'priprava: hodnota nactena ze souboru zmeneneho pred 100 s');
    my %st = %{$A->{'stat'}};
    $A->get('s') for (1 .. 3);
    is($A->{'stat'}->{'mem'} - $st{'mem'},   3, 'nezmeneny soubor: tri cteni z pameti procesu');
    is($A->{'stat'}->{'file'} - $st{'file'}, 0, '... soubor se znovu necetl (staci stat)');

    is(child(sub { $A->set('s', 'v2', 600) or die; }), 0, 'jiny proces prepisuje stejne dlouhou hodnotou');
    is($A->get('s'), 'v2', 'pamet s duveryhodnym otiskem: prepis jinym procesem se pozna');
    age('s');
    $A->get('s');
    child(sub { $A->delete('s'); });
    is($A->get('s'), undef, '... smazani take');
    $A->set('s', 'v3', 600);
    age('s');
    $A->get('s');
    child(sub { $A->clear('s'); });
    is($A->get('s'), undef, '... clear take');

    # dite, ktere ma hodnotu v pameti z doby pred fork, vidi zmenu rodice
    $A->set('k', 'pred', 600);
    age('k');
    $A->get('k');
    my $pid = fork();
    die "fork: $!" unless (defined($pid));
    if ($pid == 0) {
        my $ok = eval {
            local $SIG{'ALRM'} = sub { die "timeout\n"; };
            alarm(20);
            Time::HiRes::sleep(0.01) while (!-e "$TMP/go");
            my $v = $A->get('k');
            alarm(0);
            (defined($v) and $v eq 'po') or die "stara hodnota\n";
            1;
        };
        POSIX::_exit($ok ? 0 : 1);
    }
    $A->set('k', 'po', 600);
    put("$TMP/go", "1\n");
    waitpid($pid, 0);
    is($? >> 8, 0, 'opacny smer: proces s hodnotou v pameti vidi prepis rodicem');

    # otisk dvou zapisu po sobe
    $A->set('sig', 'AAAA', 600);
    my @s1 = Time::HiRes::stat(file_of('sig'));
    $A->set('sig', 'BBBB', 600);
    my @s2 = Time::HiRes::stat(file_of('sig'));
    is($s1[7], $s2[7], 'priprava: dva zapisy stejne dlouhe hodnoty = stejne velky soubor');
    isnt($s1[1], $s2[1], 'kazdy zapis je novy soubor (jiny inode)');
    isnt($A->signature(\@s1), $A->signature(\@s2), '... a ma jiny otisk, i ve stejne sekunde');

    # nejhorsi pripad: stejny inode, velikost i cas zmeny. Cerstve zmenenemu souboru se podle otisku neveri.
    my $B    = fresh();
    my $file = file_of('racy');
    my $m    = int(time()) + 1;
    $B->set('racy', 'AAAA', 600);
    utime($m, $m, $file) or die "utime: $!";
    is($B->get('racy'), 'AAAA', 'priprava: cerstvy soubor nacteny do pameti');
    my $late = ((Time::HiRes::time() - $m) >= 1.5);    # cteni az 1,5 s po case zmeny = beh se zasekl
    my @r1   = Time::HiRes::stat($file);
    my $raw = slurp($file);
    ($raw =~ s/AAAA\z/BBBB/) or die 'hodnota neni na konci souboru';
    open(my $fh, '+<', $file) or die "$file: $!";
    binmode($fh);
    print $fh $raw;
    close($fh);
    utime($m, $m, $file) or die "utime: $!";
    my @r2 = Time::HiRes::stat($file);
    is($B->signature(\@r2), $B->signature(\@r1), 'priprava: soubor prepsany na miste ma stejny otisk');
  SKIP: {
        skip 'pomaly beh: soubor uz pri nacteni nebyl cerstvy', 1 if ($late);
        is($B->get('racy'), 'BBBB', 'cerstve zmeneny soubor se cte znovu, i kdyz ma stejny otisk');
    }
}

# --- soubeh: ctenar vzdy dostane celou hodnotu -----------------------------------------------------------
{
    wipe();
    my $A    = fresh();
    my $from = loglen();
    my ($writers, $rounds) = (4, 120);

    my %alive;
    foreach my $n (1 .. $writers) {
        my $pid = fork();
        die "fork: $!" unless (defined($pid));
        if ($pid == 0) {
            my $ok = 1;
            foreach my $i (1 .. $rounds) {
                my $len = 1 + (($n * 7919 + $i * 104729) % 60000);
                $ok = 0 unless (eval { $A->set('atom', { n => $n, i => $i, len => $len, data => chr(64 + $n) x $len }, 600) });
            }
            POSIX::_exit($ok ? 0 : 1);
        }
        $alive{$pid} = 1;
    }

    my ($reads, $whole, $broken, $missing, $failed) = (0, 0, 0, 0, 0);
    while (%alive) {
        foreach my $pid (keys %alive) {
            next unless (waitpid($pid, POSIX::WNOHANG()) > 0);
            $failed++ if ($? != 0);
            delete($alive{$pid});
        }
        my $v = $A->get('atom');
        $reads++;
        if (!defined($v)) {
            $missing++ if ($whole);
        } elsif (ref($v) eq 'HASH' and $v->{'n'} =~ /\A[1-4]\z/ and length($v->{'data'}) == $v->{'len'} and $v->{'data'} eq chr(64 + $v->{'n'}) x $v->{'len'}) {
            $whole++;
        } else {
            $broken++;
        }
    }
    is($failed, 0, 'soubeh: vsichni 4 zapisovatele dobehli a kazdy set vratil 1');
    cmp_ok($whole, '>', 0, "soubeh: ctenar cetl behem zapisu ($reads cteni, $whole hodnot)");
    is($broken,  0, 'soubeh: ctenar nikdy nedostal neuplnou nebo smichanou hodnotu');
    is($missing, 0, 'soubeh: prepisovany klic ctenari nikdy nechybel');
    my $last = $A->get('atom');
    ok(ref($last) eq 'HASH' && $last->{'i'} == $rounds, 'soubeh: na konci plati posledni zapis nektereho procesu');
    is(scalar(files()), 1, 'soubeh: zbyl jediny soubor, zadny docasny');
    unlike(logtail($from), qr/\[E\]|\[W\]/, 'soubeh: bez chyby a varovani v logu');
}

# =====================================================================================================
# I. uloziste memory
# =====================================================================================================
{
    wipe();
    local $C->{'cache'}->{'storage'} = 'memory';
    my $M = fresh();
    is($M->storage(), 'memory', 'cache.storage = memory');

    is($M->set('a', { list => [1, 2] }, 60), 1, 'memory: set');
    is_deeply($M->get('a'), { list => [1, 2] }, 'memory: get');
    my $g = $M->get('a');
    push(@{$g->{'list'}}, 3);
    is_deeply($M->get('a'), { list => [1, 2] }, 'memory: get vraci kopii');
    is($M->fetch('f', 60, sub { return 'spocitano'; }), 'spocitano', 'memory: fetch');
    is($M->fetch('f', 60, sub { return 'znovu'; }),     'spocitano', '... podruhe z cache');
    is($M->set('a', sub { 1 }), 0,     'memory: hodnota, kterou ulozit nejde -> 0');
    is($M->get('a'),            undef, '... a predchozi hodnota je pryc');
    ok(!-e $DIR, 'memory: zadny soubor ani adresar');

    $M->set('t', 'v', 60);
    $NOW += 59;
    is($M->get('t'), 'v', 'memory: pred koncem platnosti');
    $NOW += 1;
    is($M->get('t'), undef, 'memory: po uplynuti ttl');

    $M->set("menu:$_", $_) foreach (1 .. 3);
    $M->set('jine', 1);
    is($M->clear('menu:'), 3, 'memory: clear s prefixem vraci pocet');
    is($M->get('jine'),    1, '... ostatni zustaly');
    is($M->delete('jine'), 1, 'memory: delete');
    is($M->get('jine'), undef, '... klic je pryc');
    $M->set("x$_", $_) foreach (1 .. 4);
    is($M->clear(), 4, 'memory: clear bez prefixu vraci pocet');
    is(scalar(keys %{$M->{'mem'}}), 0, '... pamet je prazdna');

    # kazdy proces ma vlastni cache
    $M->set('own', 'rodic', 600);
    is(child(sub { $M->set('own', 'dite', 600) or die; $M->set('child', 1, 600) or die; ($M->get('own') eq 'dite') or die; }), 0, 'memory: jiny proces uklada do sve pameti');
    is($M->get('own'),   'rodic', 'memory: zmenu z jineho procesu rodic nevidi (kazdy proces ma vlastni cache)');
    is($M->get('child'), undef,   '... ani novy klic');

    # nejdele nepouzita polozka
    local $C->{'cache'}->{'max_items'} = 3;
    my $L = fresh();
    $L->set($_, $_) foreach (qw(a b c));
    $L->get('a');
    $L->set('d', 'd');
    is(join(',', map { defined($L->get($_)) ? 1 : 0 } qw(a b c d)), '1,0,1,1', 'memory: nad cache.max_items se zahodi nejdele nepouzita polozka');

    # uklid vyprselych polozek z pameti
    local $C->{'cache'}->{'max_items'}     = 100;
    local $C->{'cache'}->{'cleanup_every'} = 3;
    my $S2 = fresh();
    $S2->set('x', 1, 10);
    $S2->set('y', 1, 10);
    $NOW += 11;
    is(scalar(keys %{$S2->{'mem'}}), 2, 'memory: vyprsele polozky lezi v pameti do uklidu');
    $S2->set('z', 1, 10);
    is(join(',', sort keys %{$S2->{'mem'}}), 'z', 'memory: kazde N-te ulozeni vyprsele polozky zahodi');
    ok(!-e $DIR, 'memory: ani po vsem zadny soubor');
}
{
    my $A = fresh();
    foreach my $value ('', 'file') {
        local $C->{'cache'}->{'storage'} = $value;
        is($A->storage(), 'file', "cache.storage '$value' = file");
    }
    local $C->{'cache'}->{'storage'} = 'redis';
    my $from = loglen();
    is($A->storage(), 'file', 'nezname uloziste -> file');
    $A->storage() for (1 .. 5);
    my @e = (logtail($from) =~ /\[E\][^\n]*Cache: nezname uloziste cache\.storage/g);
    is(scalar(@e), 1, '... s chybou v logu (jednou za minutu)');
}

# =====================================================================================================
# J. selhani uloziste a poskozene soubory
# =====================================================================================================
{
    wipe();
    put("${WEB}ramdisk/blocked", "soubor, ne adresar\n");
    local $C->{'cache'}->{'dir'} = 'ramdisk/blocked/x/';
    my $F    = fresh();
    my $from = loglen();

    is(eval { $F->set('k1', { a => 1 }, 60) }, 1, 'adresar nejde zalozit: set neskonci vyjimkou a vraci 1');
    is_deeply(eval { $F->get('k1') }, { a => 1 }, '... hodnota je v pameti procesu');
    my $died = 0;
    foreach my $n (2 .. 20) { $died++ unless (eval { $F->set("k$n", $n, 60); $F->get("k$n"); $F->get("neni$n"); 1 }); }
    is($died, 0, 'dalsi volani neskonci vyjimkou');
    is(eval { $F->fetch('fx', 60, sub { return 'spocitano'; }) }, 'spocitano', '... fetch pocita');
    is(eval { $F->fetch('fx', 60, sub { return 'znovu'; }) },     'spocitano', '... a podruhe vraci z pameti');
    is(eval { $F->delete('k2') }, 1,     '... delete');
    is($F->get('k2'),             undef, '... klic je pryc');
    is(eval { $F->clear('k1') }, 11, '... clear s prefixem (k1, k10 - k19)');
    is($F->get('k10'), undef, '... klice jsou pryc');
    is($F->get('k3'),  3,     '... ostatni zustaly');
    my $log = logtail($from);
    my @err = ($log =~ /\[E\][^\n]*Cache: /g);
    is(scalar(@err), 1, 'selhani uloziste je v logu jako chyba jednou, ne s kazdym volanim');
    like($log, qr/\[E\][^\n]*Cache: adresar [^\n]*ramdisk\/blocked\/x\/[0-9a-f]{2} nejde zalozit - cache pracuje jen v pameti procesu/, '... s adresarem a s tim, co se deje dal');

    # polozka bez souboru plati nejdele do dalsiho pokusu o zapis (minutu)
    is($F->set('w', 'docasna', 600), 1, 'dalsi polozka v dobe selhani');
    cmp_ok($F->{'mem'}->{'w'}->{'until'} - time(), '<=', 60, '... ma v pameti lhutu nejvys minutu');
    $F->{'mem'}->{'w'}->{'until'} = time() - 1;
    is($F->get('w'), undef, '... a po ni neplati (jiny proces mohl klic mezitim smazat)');

    $NOW += 61;
    is($F->get('k3'), undef, 'polozka jen v pameti vyprsi stejne');

    # obnoveni: zapis se zkousi znovu az po minute
    unlink("${WEB}ramdisk/blocked") or die "unlink: $!";
    is($F->set('r1', 'pamet', 600), 1, 'adresar uz zalozit jde, ale minuta od selhani neuplynula');
    ok(!-e "${WEB}ramdisk/blocked", '... zapis do souboru se zatim nezkousi');
    is($F->get('r1'), 'pamet', '... hodnota je v pameti procesu');
    $F->{'retry_at'} = 0;
    $from = loglen();
    is($F->set('r2', 'soubor', 600), 1, 'po minute se zapis zkusi znovu');
    is(scalar(files("${WEB}ramdisk/blocked/x")), 1, '... a soubor vznikl');
    like(logtail($from), qr/\[I\][^\n]*Cache: zapis do souboru opet funguje/, '... v logu je zprava o obnoveni');
    is($F->get('r2'), 'soubor', '... hodnota se cte');
    is($F->get('r1'), undef, 'polozka ulozena jen do pameti po obnoveni neplati (plati soubor)');
    is(fresh()->get('r2'), 'soubor', 'jiny proces hodnotu ze souboru vidi');

    # dalsi selhani = dalsi chyba v logu
    local $C->{'cache'}->{'dir'} = 'ramdisk/engine.log/x/';
    $from = loglen();
    is(eval { $F->set('again', 1, 60) }, 1, 'nove selhani po obnoveni');
    $F->set("again$_", 1, 60) foreach (1 .. 5);
    @err = (logtail($from) =~ /\[E\][^\n]*Cache: adresar/g);
    is(scalar(@err), 1, '... je v logu znovu, opet jednou');
}
{
    # podadresar klice nejde zalozit (na jeho miste je soubor)
    wipe();
    my $F = fresh();
    my $h = sha256_hex('sh');
    put($DIR . substr($h, 0, 2), "soubor, ne adresar\n");
    my $from = loglen();
    is(eval { $F->set('sh', 'v', 60) }, 1, 'podadresar nejde zalozit: set vraci 1');
    is(eval { $F->get('sh') }, 'v', '... hodnota je v pameti procesu');
    like(logtail($from), qr/\[E\][^\n]*Cache: adresar [^\n]* nejde zalozit/, '... chyba v logu');
    is(eval { fresh()->get('sh') }, undef, 'jiny proces: cteni neskonci vyjimkou');
}
{
    # na miste souboru klice je adresar: rename selze
    wipe();
    my $F = fresh();
    make_path(file_of('isdir'));
    my $from = loglen();
    is(eval { $F->set('isdir', 'v', 60) }, 1, 'soubor nejde prejmenovat: set vraci 1');
    is(eval { $F->get('isdir') }, 'v', '... hodnota je v pameti procesu');
    like(logtail($from), qr/\[E\][^\n]*Cache: soubor [^\n]* nejde zapsat: /, '... chyba v logu');
    is(scalar(files()), 0, '... a docasny soubor nezbyl');
    is(eval { fresh()->get('isdir') }, undef, 'adresar na miste souboru: cteni neskonci vyjimkou');
    is(eval { fresh()->delete('isdir') }, 1, '... ani delete');
    is(eval { fresh()->clear('isdir') },  0, '... ani clear');
}
SKIP: {
    # adresar bez prava zapisu
    skip 'bezi pod rootem: prava adresare zapisu nezabrani', 3 if ($> == 0);
    wipe();
    my $F = fresh();
    $F->set('ro', 'v1', 60);
    (my $shard = file_of('ro')) =~ s{/[^/]+\z}{};
    chmod(0500, $shard) or die "chmod: $!";
    my $from = loglen();
    is(eval { $F->set('ro', 'v2', 60) }, 1, 'adresar bez prava zapisu: set vraci 1');
    is(eval { $F->get('ro') }, 'v2', '... hodnota je v pameti procesu');
    like(logtail($from), qr/\[E\][^\n]*Cache: docasny soubor [^\n]* nejde zalozit: /, '... chyba v logu');
    chmod(0700, $shard) or die "chmod: $!";
}
{
    # poskozene soubory
    wipe();
    my $F = fresh();
    $F->set('c', { a => 1 }, 60);
    my $file = file_of('c');
    my $raw  = slurp($file);
    my ($head) = ($raw =~ /\A(PWEC1 [0-9]+ 1 [0-9]+\nc)/);
    my $blen   = length($raw) - length($head);

    my @cases = (
        ['prazdny soubor',                 ''],
        ['nahodna data',                   "nesmysl\n\x00\xff" x 20],
        ['useknuty soubor',                substr($raw, 0, length($raw) - 3)],
        ['jen hlavicka',                   $head],
        ['data navic',                     $raw . 'x'],
        ['jina znacka',                    'PWEC9' . substr($raw, 5)],
        ['hlavicka bez konce radku',       'PWEC1 1 1 1'],
        ['delka klice 0',                  "PWEC1 " . ($NOW + 60) . " 0 $blen\n" . substr($raw, length($head))],
        ['delka klice nad limit',          "PWEC1 " . ($NOW + 60) . " 999 $blen\n" . ('c' x 999) . substr($raw, length($head))],
        ['hodnota neni Storable',          $head . ("\xff" x $blen)],
    );
    foreach my $case (@cases) {
        put($file, $case->[1]);
        my $G = fresh();
        my $v = eval { $G->get('c'); };
        ok(!$@, "$case->[0]: get neskonci vyjimkou");
        is($v, undef, '... vraci undef');
        ok(!-e $file, '... a soubor smaze');
    }

    # soubor s jinym klicem (kolize otisku) neni hodnota tohoto klice
    $F->set('x2', 'cizi', 60);
    put(file_of('x1'), slurp(file_of('x2')));
    is(fresh()->get('x1'), undef, 'soubor s jinym klicem v hlavicce se pro tento klic nepouzije');
    ok(!-e file_of('x1'), '... a smaze se');
    is(fresh()->get('x2'), 'cizi', '... puvodni klic plati dal');

    # hodnota z poskozeneho souboru nezustane ani v pameti
    $F->set('m', 'dobra', 60);
    age('m');
    is($F->get('m'), 'dobra', 'priprava: hodnota v pameti procesu');
    put(file_of('m'), 'nesmysl');
    is($F->get('m'), undef, 'soubor poskozeny po nacteni: pamet starou hodnotu nevrati');
}

# =====================================================================================================
# K. cely engine (pwe.fcgi jako jednorazove CGI)
# =====================================================================================================
undef($NOW);
{
    wipe();
    my $cgi = sub {
        my ($query) = @_;
        my ($out, $err) = run_cgi($WEB, core => $ROOT, loglevel => 3, query => $query);
        return { %{ parse_response($out) }, raw => $out, log => $err };
    };

    my $x = $cgi->('page=cch&func=default');
    is($x->{'status'}, 200, 'CGI: stranka, ktera cache nevola');
    like($x->{'body'}, qr/FUNC default/, '... se vykreslila');
    ok(!-e $DIR, 'CGI: request bez volani cache na disk nesahne (zadny adresar)');
    unlike($x->{'log'}, qr/\[E\]/, '... bez chyby v logu') or diag($x->{'log'});

    $x = $cgi->('page=cch&func=api&op=fetch&key=menu:cs&value=A');
    is($x->{'status'}, 200, 'CGI: fetch z akce stranky') or diag($x->{'raw'} . $x->{'log'});
    is($x->{'body'}, 'ran=1 own=1 value=A list=1,2,3', 'CGI: prvni proces hodnotu spocital');
    $x = $cgi->('page=cch&func=api&op=fetch&key=menu:cs&value=B');
    is($x->{'body'}, 'ran=0 own=0 value=A list=1,2,3', 'CGI: druhy proces ji dostal z cache (funkce se nevolala)');
    unlike($x->{'log'}, qr/\[E\]|\[W\]/, 'CGI: bez chyby a varovani v logu') or diag($x->{'log'});

    $x = $cgi->('page=cch&func=api&op=set&key=menu:en&value=E');
    is($x->{'body'}, 'set=1', 'CGI: set');
    $x = $cgi->('page=cch&func=api&op=get&key=menu:en');
    is($x->{'body'}, 'value=E', 'CGI: get v jinem procesu');
    $x = $cgi->('page=cch&func=api&op=set&key=jine&value=J');
    $x = $cgi->('page=cch&func=api&op=clear&key=menu:');
    is($x->{'body'}, 'clear=2', 'CGI: clear s prefixem');
    $x = $cgi->('page=cch&func=api&op=get&key=menu:en');
    is($x->{'body'}, 'miss', 'CGI: po clear klic v cache neni');
    $x = $cgi->('page=cch&func=api&op=fetch&key=menu:cs&value=C');
    is($x->{'body'}, 'ran=1 own=1 value=C list=1,2,3', 'CGI: po clear se hodnota pocita znovu');
    $x = $cgi->('page=cch&func=api&op=delete&key=jine');
    is($x->{'body'}, 'delete=1', 'CGI: delete');
    $x = $cgi->('page=cch&func=api&op=get&key=jine');
    is($x->{'body'}, 'miss', 'CGI: po delete klic v cache neni');

    is(scalar(files()), 1, 'CGI: v adresari cache zbyl jeden soubor');
    is(sprintf('%04o', (stat($DIR))[2] & 07777), '0700', 'CGI: adresar cache ma prava 0700');
    is(sprintf('%04o', (stat((files())[0]))[2] & 07777), '0600', 'CGI: soubor ma prava 0600');
}

done_testing();
