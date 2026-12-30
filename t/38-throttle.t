#!/usr/bin/env perl
# Limit poctu pokusu (verze 3.1.0): sluzba Services::Throttle a atribut stranky throttle.
#   A. sluzba nad soubory: hit / peek / reset, okno, klice, tvar uloziste, strop poctu klicu, soubeh procesu
#   B. klic z requestu (key, ipKey)
#   C. atribut stranky pres Libs::Pages::callPageFunc (429, poradi kontrol, selhani uloziste)
#   D. uloziste v databazi nad maketou $DBI (prikazy SQL, poradi volani, chyby)
#   E. cely engine (pwe.fcgi jako CGI): 429 s hlavickou Retry-After, pocitadlo spolecne pro procesy,
#      atribut bez sluzby
#   F. volitelne skutecna databaze: PWE_TEST_THROTTLE_DB=<profil>:<host> (napr. mariadb:mariadb; prazdna
#      databaze pwe, uzivatel i heslo pwe jako ve vyvojovem stacku) - web z kostry s tabulkou throttle
# Cas ridi promenna $main::NOW pres CORE::GLOBAL::time (musi byt nastaveno pred nactenim sluzby).
use strict;
use warnings;

our $NOW;

BEGIN {
    no warnings 'once';
    *CORE::GLOBAL::time = sub () { return (defined($main::NOW) ? $main::NOW : CORE::time()); };
}

use Test::More;
use FindBin;
use File::Temp qw(tempdir);
use File::Path qw(make_path remove_tree);
use POSIX ();
use lib "$FindBin::Bin/lib";
use PWE::TestEnv;
use PWE::DocsWeb;

plan skip_all => 'chybi Template / CGI::Fast (spust v kontejneru: t/run.sh)' unless (eval { require Template; require CGI::Fast; require PWE::TestCgi; 1 });
PWE::TestCgi->import(qw(run_cgi parse_response));

my $LIVE_DB = $ENV{'PWE_TEST_THROTTLE_DB'};
my $ROOT    = PWE::TestEnv::root();
my $TMP     = tempdir('pwe-t38-XXXXXX', TMPDIR => 1, CLEANUP => 1);
my $WEB     = "$TMP/web/";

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
# Docasny web (dva koreny: pwe.home = docasny web, pwe.core = engine)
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
        default_page      => "thr",
        default_func      => "default",
        require_core      => ">=1.0",
        core_pages        => ["errorPage", "systemPage"],
        core_sites        => ["Default"],
        core_services     => ["Throttle"],
        core_entities     => [],
        development       => 0,
        prettyhtml        => 0,
        health_path       => "/healthz",
        strict_validation => 1,
    },
    throttle => { storage => "file", dir => "ramdisk/throttle/", dbid => "db1", cleanup_every => 100, max_keys => 4096, fail_open => 1 },
    smtp_test => { host => "127.0.0.1", port => 1, timeout => 1, debug => 0, hello => "pwe.test" },
    http => {
        http_host_path      => "/",
        layout_error_header => "templates/LayoutErrorHeader.html",
        layout_error_body   => "templates/LayoutErrorBody.html",
        languages           => ["CZE", "EN"],
        name                => 'PWE T38',
        title               => 'PWE T38',
        keywords            => '',
        description         => 'fixture',
        cookie_name         => 'PWE-T38',
        base_url            => 'test.local',
        cookie_expire_guest => 2,
        cookie_expire_user  => 30,
        csrf_check          => 0,
    },
    web  => { email_admin => 'admin@test.local', email_subtitle => 'PWE T38' },
    tmpl => { croot => "ramdisk/templates/", cache => 1 },
    log  => { loglevel => 1, logout => undef, log_delay => 0, log_delay_minimum => "0.001" },
};
CONF
put("${WEB}conf/web.conf", $CONF_TEXT);

my $PAGE_TEXT = <<'PAGE';
package Pages::thr::thr;

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $THROTTLE);

our %CALLS = ();

sub new {
    my ($class, $self, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI = $dbi; $LOG = $log; $CONF = $conf; $USER = $user;
    $WEB = $web; $VALIDATE = $validate; $ENTITIES = $entities;

    $self->{'func'}->{$_} = [] foreach (qw(default send login a b off post val bad bad2 bad3 bad4 api error));
    $self->{'func'}->{'adm'} = ['admin'];

    $self->{'method'}->{'post'} = ['POST'];
    $self->{'error'}->{'val'}   = 'error';
    $self->{'rules'}->{'val'}->{'code'} = [['is_regx', 'error_code', 'parameter', '\A[A-Z]{3}\z']];

    $self->{'throttle'}->{'send'}  = { limit => 3, window => 60 };
    $self->{'throttle'}->{'login'} = { limit => 2, window => 60, by => ['ip', 'param:login'] };
    $self->{'throttle'}->{'a'}     = { limit => 2, window => 60, bucket => 'shared' };
    $self->{'throttle'}->{'b'}     = { limit => 2, window => 60, bucket => 'shared' };
    $self->{'throttle'}->{'off'}   = 0;
    $self->{'throttle'}->{'post'}  = { limit => 1, window => 60 };
    $self->{'throttle'}->{'adm'}   = { limit => 1, window => 60 };
    $self->{'throttle'}->{'val'}   = { limit => 2, window => 60 };
    $self->{'throttle'}->{'bad'}   = 'pet za minutu';
    $self->{'throttle'}->{'bad2'}  = { limit => 0, window => 60 };
    $self->{'throttle'}->{'bad3'}  = { limit => 1, window => 60, foo => 1 };
    $self->{'throttle'}->{'bad4'}  = { limit => 1, window => 60, by => 'cookie' };

    bless $self, $class;
    return $self;
}

sub Service_Throttle { my ($self, $input) = @_; $THROTTLE = $input; }

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
}

sub out {
    my ($self, $text) = @_;
    print "Content-Type: text/plain\n\n$text";
    return;
}

# akce jsou skutecne metody (engine existenci akce overuje)
foreach my $name (qw(default send login a b off post val bad bad2 bad3 bad4 adm)) {
    no strict 'refs';
    *{"Pages::thr::thr::$name"} = sub {
        my $self = shift;
        $CALLS{$name}++;
        return $self->out("FUNC $name");
    };
}

sub error {
    my ($self, $errors) = @_;
    $CALLS{'error'}++;
    return $self->out("FUNC error");
}

# sluzba primo z kodu: ?func=api&op=hit|peek|reset|dump|sweep&bucket=..&key=..&limit=..&window=..
sub api {
    my $self = shift;

    my $op     = $USER->getParam('op',     0, 'hit');
    my $bucket = $USER->getParam('bucket', 0, 'api');
    my $key    = $USER->getParam('key',    0, '');
    my %lim    = (limit => $USER->getParam('limit', 0, 3), window => $USER->getParam('window', 0, 60));

    if ($op eq 'reset') {
        return $self->out("reset=" . $THROTTLE->reset($bucket, $key));
    }
    if ($op eq 'dump') {
        my $SQL  = $DBI->select('db1', "keyhash, bucket, hits FROM throttle ORDER BY keyhash", []);
        my @rows = ();
        while (my @r = $SQL->fetchrow_array()) { push(@rows, join(' ', @r)); }
        $SQL->finish();
        return $self->out("rows=" . scalar(@rows) . "\n" . join("\n", @rows) . "\n");
    }
    if ($op eq 'dirty') {
        $DBI->insert('db1', "INTO throttle (keyhash, bucket, window_start, expire, hits) VALUES (?, 'dirty', 0, 2000000000, 7)", [$key]);
        my $txn  = $DBI->inTransaction('db1');
        my $died = (eval { $THROTTLE->hit($bucket, $key, %lim); 1 } ? 0 : 1);
        my $still = $DBI->inTransaction('db1');
        $DBI->rollback('db1');
        return $self->out("txn=$txn died=$died still=$still");
    }
    $CONF->{'throttle'}->{'cleanup_every'} = 1 if ($op eq 'sweep');
    my $r = (($op eq 'peek') ? $THROTTLE->peek($bucket, $key, %lim) : $THROTTLE->hit($bucket, $key, %lim));
    return $self->out(join(' ', map { "$_=" . (defined($r->{$_}) ? $r->{$_} : 0) } qw(allowed count remaining retry_after reset_in error)));
}

1;
PAGE
put("${WEB}Pages/thr/thr.pm",      $PAGE_TEXT);
put("${WEB}Pages/thr/rb.tmpl",     "[% SET rb.thr.title = \"T38\" %]\n\n");
put("${WEB}Pages/thr/rb_EN.tmpl",  "[% SET rb.thr.title = \"T38\" %]\n\n");

my $E = PWE::TestEnv->boot(app => $WEB, core => $ROOT, logout => 'ramdisk/engine.log', loglevel => 3);
my ($P, $S, $U, $C, $V, $LOG, $W, $EN) = @{$E}{qw(PAGES SERVICES USER CONF VALIDATE LOG WEB ENTITIES)};
my $LOGFILE = "${WEB}ramdisk/engine.log";
my $DIR     = "${WEB}ramdisk/throttle/";

sub logtail { my $from = shift; return substr(slurp($LOGFILE), $from); }
sub loglen  { return length(slurp($LOGFILE)); }
sub calls   { no warnings 'once'; return ($Pages::thr::thr::CALLS{$_[0]} || 0); }
sub files   { my @f = sort glob("${DIR}*"); return @f; }
sub lines   { my @l; foreach my $f (files()) { push(@l, grep { length($_) } split(/\n/, slurp($f))); } return @l; }
sub wipe    { remove_tree($DIR); }
sub req     { my (%r) = @_; return PWE::TestEnv::request($E, page => 'thr', %r); }
sub fin     { PWE::TestEnv::finish($E); }

# jeden request na akci stranky pres callPageFunc: vraci (navratova hodnota, vystup)
sub call {
    my ($func, %r) = @_;
    req(func => $func, %r);
    my ($out, $ret) = PWE::TestEnv::capture(sub { $P->callPageFunc('thr', $func) });
    my @state = ($P->getRejectReason(), $P->getRetryAfter());
    fin();
    return ($ret, $out, @state);
}

ok($S->isExistService('Throttle'), 'sluzba Throttle z enginu je nactena (pwe.core_services)');
my $T = $S->getServiceObject('Throttle');
isa_ok($T, 'Services::Throttle::Throttle');
ok($P->isExistPage('thr'), 'stranka s atributem throttle a injektazi sluzby je nactena');

# =====================================================================================================
# A. sluzba nad soubory
# =====================================================================================================
$NOW = 1800000000;
my %L = (limit => 3, window => 60);

{
    my $r = $T->peek('login', 'alice', %L);
    is_deeply($r, {allowed => 1, count => 0, limit => 3, window => 60, remaining => 3, retry_after => 0, reset_in => 0}, 'peek: klic bez pokusu');
    is(scalar(files()), 0, 'peek: nic nezapisuje (ani adresar)');

    $r = $T->hit('login', 'alice', %L);
    is_deeply($r, {allowed => 1, count => 1, limit => 3, window => 60, remaining => 2, retry_after => 0, reset_in => 60}, 'hit: prvni pokus otevre okno');
    $NOW += 10;
    $r = $T->hit('login', 'alice', %L);
    is_deeply([@{$r}{qw(allowed count remaining retry_after reset_in)}], [1, 2, 1, 0, 50], 'hit: druhy pokus, okno bezi od prvniho');
    $r = $T->hit('login', 'alice', %L);
    is_deeply([@{$r}{qw(allowed count remaining retry_after reset_in)}], [1, 3, 0, 0, 50], 'hit: treti pokus je jeste v limitu');

    $r = $T->peek('login', 'alice', %L);
    is_deeply([@{$r}{qw(allowed count remaining retry_after)}], [0, 3, 0, 50], 'peek: dalsi pokus by uz neprosel');
    is($T->peek('login', 'alice', %L)->{'count'}, 3, 'peek: pocet nemeni');

    $NOW += 10;
    $r = $T->hit('login', 'alice', %L);
    is_deeply([@{$r}{qw(allowed count remaining retry_after reset_in)}], [0, 4, 0, 40, 40], 'hit: ctvrty pokus neprosel, Retry-After = zbytek okna');
    ok(!exists($r->{'error'}), 'hit: odmitnuti limitem neni chyba uloziste');
    $r = $T->hit('login', 'alice', %L);
    is_deeply([@{$r}{qw(allowed count retry_after)}], [0, 5, 40], 'hit: odmitnute pokusy se pocitaji dal, okno neprodluzuji');

    # jiny klic a jina prihradka maji vlastni pocitadlo
    is($T->hit('login', 'bob', %L)->{'count'},    1, 'jiny klic = vlastni pocitadlo');
    is($T->hit('contact', 'alice', %L)->{'count'}, 1, 'jina prihradka = vlastni pocitadlo');
    is($T->peek('login', 'alice', %L)->{'count'},  5, '... puvodni klic beze zmeny');

    # konec okna
    $NOW += 39;
    is($T->hit('login', 'alice', %L)->{'allowed'}, 0, 'sekundu pred koncem okna stale odmitnuto');
    is($T->peek('login', 'alice', %L)->{'retry_after'}, 1, '... Retry-After 1');
    $NOW += 1;
    $r = $T->peek('login', 'alice', %L);
    is_deeply([@{$r}{qw(allowed count remaining)}], [1, 0, 3], 'po uplynuti okna je klic volny');
    $r = $T->hit('login', 'alice', %L);
    is_deeply([@{$r}{qw(allowed count reset_in)}], [1, 1, 60], '... a dalsi pokus otevre nove okno');

    # reset
    $T->hit('login', 'alice', %L) for (1 .. 4);
    is($T->peek('login', 'alice', %L)->{'allowed'}, 0, 'pred reset: klic zamceny');
    is($T->reset('login', 'alice'), 1, 'reset vraci 1');
    is_deeply([@{$T->peek('login', 'alice', %L)}{qw(allowed count)}], [1, 0], 'po reset: klic volny');
    is($T->peek('login', 'bob', %L)->{'count'}, 1, 'reset se netyka jineho klice');
    is($T->reset('login', 'nikdo'), 1, 'reset neznameho klice je v poradku');

    # zmena delky okna v kodu plati hned
    wipe();
    $T->hit('w', 'k', limit => 2, window => 600);
    $NOW += 100;
    is($T->peek('w', 'k', limit => 2, window => 600)->{'count'}, 1, 'okno 600 s: po 100 s pokus plati');
    is($T->peek('w', 'k', limit => 2, window => 60)->{'count'},  0, 'tentyz klic s oknem 60 s: pokus uz vyprsel');
    is($T->hit('w', 'k', limit => 2, window => 60)->{'count'},   1, '... a hit zacina nove okno');

    # limit 1
    wipe();
    is($T->hit('one', 'k', limit => 1, window => 5)->{'allowed'}, 1, 'limit 1: prvni pokus');
    is($T->hit('one', 'k', limit => 1, window => 5)->{'allowed'}, 0, 'limit 1: druhy pokus');
}

# --- neplatne argumenty jsou chyba v kodu: vyjimka -------------------------------------------------
foreach my $bad ([limit => 0, window => 60], [limit => 'abc', window => 60], [limit => 3, window => 0], [limit => 3], [window => 60],
                 [limit => 3, window => 2592001], [limit => 1000001, window => 60], [limit => -1, window => 60], [limit => 1.5, window => 60], [limit => [3], window => 60]) {
    my %o = @{$bad};
    ok(!eval { $T->hit('x', 'k', %o); 1 }, 'hit: neplatny limit/window konci vyjimkou (' . join(',', map { "$_=" . (ref($o{$_}) ? 'ref' : $o{$_}) } sort keys %o) . ')');
    ok(!eval { $T->peek('x', 'k', %o); 1 }, '... peek take');
}
like($@, qr/Throttle: /, 'vyjimka nese text sluzby');
foreach my $bucket ('', undef, ['x']) {
    ok(!eval { $T->hit($bucket, 'k', %L);   1 }, 'hit: prazdna prihradka konci vyjimkou');
    ok(!eval { $T->reset($bucket, 'k'); 1 },     'reset: prazdna prihradka konci vyjimkou');
}
is($T->hit('undefkey', undef, %L)->{'count'}, 1, 'nedefinovany klic = prazdny retezec (jedno spolecne pocitadlo)');
is($T->hit('undefkey', '', %L)->{'count'},    2, '... stejne jako prazdny klic');
{
    my $wide = "\x{159}editel\@example.cz";
    my $r    = eval { $T->hit('wide', $wide, %L) };
    is($r && $r->{'count'}, 1, 'klic jako retezec znaku (ne bajtu) neskonci chybou');
    my $bytes = $wide;
    utf8::encode($bytes);
    is($T->hit('wide', $bytes, %L)->{'count'}, 2, '... a je to stejny klic jako jeho bajty v UTF-8');
}

# --- tvar uloziste -----------------------------------------------------------------------------------
{
    wipe();
    $T->hit('login', 'tajny.klic@example.cz|203.0.113.77', %L);
    $T->hit('login', 'tajny.klic@example.cz|203.0.113.77', %L);
    my @f = files();
    is(scalar(@f), 1, 'jeden klic = jeden soubor');
    like($f[0], qr{/[0-9a-f]{2}\.thr\z}, 'soubor se jmenuje podle prvnich dvou znaku otisku');
    is(sprintf('%04o', (stat($f[0]))[2] & 07777), '0600', 'soubor ma prava 0600');
    is(sprintf('%04o', (stat($DIR))[2] & 07777),  '0700', 'adresar ma prava 0700');
    my $data = slurp($f[0]);
    like($data, qr/\A[0-9a-f]{64} $NOW 60 2\n\z/, 'radek: otisk, zacatek okna, delka okna, pocet');
    unlike($data, qr/example|203\.0\.113|tajny|login/, 'v ulozisti neni klic ani prihradka v citelne podobe');
    is(substr($data, 0, 64), $T->keyHash('login', 'tajny.klic@example.cz|203.0.113.77'), 'otisk = SHA-256 prihradky a klice');
    isnt($T->keyHash('ab', 'c'), $T->keyHash('a', 'bc'), 'prihradka a klic se v otisku neslevaji');

    # vyprsela okna se zahodi pri zapisu, pocet souboru neroste s poctem klicu
    wipe();
    $T->hit('many', "k$_", limit => 5, window => 30) for (1 .. 600);
    my @l = lines();
    is(scalar(@l), 600, '600 klicu = 600 radku');
    cmp_ok(scalar(files()), '<=', 256, '... nejvys ve 256 souborech');
    $NOW += 31;
    $T->hit('many', "k$_", limit => 5, window => 30) for (1 .. 3);
    my %touched = map { substr($T->keyHash('many', "k$_"), 0, 2) => 1 } (1 .. 3);
    my $stale = 0;
    foreach my $f (files()) {
        next unless ($f =~ m{/([0-9a-f]{2})\.thr\z} and $touched{$1});
        $stale += scalar(grep { !/ $NOW 30 1\z/ } grep { length($_) } split(/\n/, slurp($f)));
    }
    is($stale, 0, 'zapis do souboru z nej zahodi vyprsela okna');

    # poskozeny soubor neni chyba
    wipe();
    my $h = $T->keyHash('broken', 'k');
    put($DIR . substr($h, 0, 2) . '.thr', "nesmysl\n$h abc 60 1\n\x00\xff binarni\n$h 1 2\n");
    my $r = $T->hit('broken', 'k', %L);
    is_deeply([@{$r}{qw(allowed count)}], [1, 1], 'poskozeny soubor: radky spatneho tvaru se zahodi, pocitadlo zacne znovu');
    ok(!exists($r->{'error'}), '... bez chyby uloziste');
    is(scalar(lines()), 1, '... a soubor se prepise cisty');

    # hodiny skocily zpet: zaznam z budoucnosti se zahodi
    wipe();
    put($DIR . substr($h, 0, 2) . '.thr', "$h " . ($NOW + 5000) . " 60 99\n");
    is($T->peek('broken', 'k', %L)->{'count'}, 0, 'zaznam se zacatkem okna v budoucnosti neplati');
}

# --- strop poctu klicu v souboru (throttle.max_keys = 4096 -> 16 na soubor) ---------------------------
{
    wipe();
    is($T->fileCap(), 16, 'max_keys 4096 = 16 klicu na soubor');
    my (@same, $prefix);
    for (my $i = 0; @same < 40 and $i < 200000; $i++) {
        my $h = $T->keyHash('cap', "k$i");
        $prefix = substr($h, 0, 2) unless (defined($prefix));
        push(@same, "k$i") if (substr($h, 0, 2) eq $prefix);
    }
    is(scalar(@same), 40, '40 klicu, ktere padnou do stejneho souboru');
    my $from = loglen();
    my $n    = 0;
    foreach my $k (@same) {
        $T->hit('cap', $k, limit => 5, window => 100 + $n);    # pozdejsi klic = pozdejsi konec okna
        $n++;
    }
    my @l = lines();
    is(scalar(@l), 16, 'soubor drzi nejvys 16 klicu');
    is(scalar(files()), 1, '... v jednom souboru');
    is($T->peek('cap', $same[-1], limit => 5, window => 139)->{'count'}, 1, 'posledni zapsany klic zustal');
    is($T->peek('cap', $same[0], limit => 5, window => 100)->{'count'},  0, 'zahozen byl klic s nejblizsim koncem okna');
    is($T->peek('cap', $same[24], limit => 5, window => 124)->{'count'}, 1, 'klice s pozdejsim koncem okna zustaly');
    my $log = logtail($from);
    my @warn = ($log =~ /\[W\][^\n]*Throttle: soubor pocitadla[^\n]*je plny \(16 klicu/g);
    is(scalar(@warn), 1, 'na plny soubor upozorni log jednou, ne s kazdym pokusem');
    {
        local $C->{'throttle'}->{'max_keys'} = 10;
        is($T->fileCap(), 16, 'max_keys pod 4096: nejmene 16 klicu na soubor');
        local $C->{'throttle'}->{'max_keys'} = 'abc';
        is($T->fileCap(), 390, 'neplatne max_keys -> vychozi 100000 (390 na soubor)');
    }
}

# --- soubeh procesu: zadny pokus se neztrati ----------------------------------------------------------
{
    wipe();
    my ($kids, $each) = (8, 25);
    my @pids;
    foreach my $n (1 .. $kids) {
        my $pid = fork();
        die "fork: $!" unless (defined($pid));
        if ($pid == 0) {
            my $ok = 1;
            for (1 .. $each) { $ok = 0 unless (eval { $T->hit('race', 'spolecny klic', limit => 1000, window => 600); 1 }); }
            POSIX::_exit($ok ? 0 : 1);
        }
        push(@pids, $pid);
    }
    my $failed = 0;
    foreach my $pid (@pids) { waitpid($pid, 0); $failed++ if ($? != 0); }
    is($failed, 0, 'soubeh: vsech 8 procesu dobehlo bez chyby');
    is($T->peek('race', 'spolecny klic', limit => 1000, window => 600)->{'count'}, $kids * $each, 'soubeh: 8 procesu x 25 pokusu = 200 (zamek souboru)');
}

# --- selhani uloziste -------------------------------------------------------------------------------
{
    wipe();
    put("${WEB}ramdisk/blocked", "soubor, ne adresar\n");
    local $C->{'throttle'}->{'dir'} = 'ramdisk/blocked/x/';
    my $from = loglen();
    my $r    = $T->hit('fail', 'k', %L);
    is_deeply($r, {allowed => 1, error => 1, count => 0, limit => 3, window => 60, remaining => 3, retry_after => 0, reset_in => 0}, 'selhani uloziste, fail_open = 1: pokus projde, error => 1');
    $T->hit('fail', 'k', %L);
    my @err = (logtail($from) =~ /\[E\][^\n]*Throttle: adresar [^\n]* nejde zalozit/g);
    is(scalar(@err), 1, 'selhani uloziste je v logu jako chyba, jednou za minutu');
    {
        local $C->{'throttle'}->{'fail_open'} = 0;
        $r = $T->hit('fail', 'k', %L);
        is_deeply([@{$r}{qw(allowed error remaining)}], [0, 1, 0], 'selhani uloziste, fail_open = 0: pokus se odmitne');
    }
    $NOW += 61;
    $from = loglen();
    $T->hit('fail', 'k', %L);
    like(logtail($from), qr/\[E\][^\n]*Throttle: adresar/, '... po minute se chyba zapise znovu');
    is($T->peek('fail', 'k', %L)->{'count'}, 0, 'peek nad chybejicim ulozistem neni chyba (nic zapsano)');
}
{
    local $C->{'throttle'}->{'dir'} = "$TMP/abs-throttle";
    wipe();
    $T->hit('abs', 'k', %L);
    ok(-d "$TMP/abs-throttle", 'throttle.dir jako absolutni cesta');
    is($T->fileDir(), "$TMP/abs-throttle/", 'fileDir: koncove lomitko');
}
is($T->fileDir(), $DIR, 'fileDir: relativni cesta je od adresare webu');
{
    local $C->{'throttle'}->{'storage'} = 'redis';
    my $from = loglen();
    is($T->storage(), 'file', 'nezname uloziste -> file');
    like(logtail($from), qr/\[E\][^\n]*nezname uloziste throttle\.storage/, '... s chybou v logu');
    delete(local $C->{'throttle'}->{'storage'});
    is($T->storage(), 'file', 'bez klice throttle.storage -> file');
}

# =====================================================================================================
# B. klic z requestu
# =====================================================================================================
{
    my @ip = (
        ['203.0.113.7',                      '203.0.113.7',          'IPv4 beze zmeny'],
        [' 203.0.113.7 ',                    '203.0.113.7',          'okrajove mezery'],
        ['2001:db8:1:2:3:4:5:6',             '2001:db8:1:2::/64',    'IPv6 -> prefix /64'],
        ['2001:DB8:1:2:ffff:ffff:ffff:ffff', '2001:db8:1:2::/64',    'IPv6 velkymi pismeny, jina adresa tehoz prefixu'],
        ['2001:db8:1:3::1',                  '2001:db8:1:3::/64',    'jiny prefix /64'],
        ['2001:0db8:0001:0002::1',           '2001:db8:1:2::/64',    'uvodni nuly'],
        ['2001:db8::1',                      '2001:db8:0:0::/64',    'zkraceny zapis ::'],
        ['::1',                              '0:0:0:0::/64',         'loopback'],
        ['::',                               '0:0:0:0::/64',         'same nuly'],
        ['fe80::1%eth0',                     'fe80:0:0:0::/64',      'zona za procentem'],
        ['[2001:db8:1:2::9]',                '2001:db8:1:2::/64',    'hranate zavorky'],
        ['::ffff:203.0.113.7',               '203.0.113.7',          'IPv4 vlozena v IPv6'],
        ['0:0:0:0:0:ffff:203.0.113.7',       '203.0.113.7',          'IPv4 vlozena v IPv6, plny zapis'],
        ['64:ff9b::203.0.113.7',             '64:ff9b:0:0::/64',     'IPv4 na konci bezne IPv6'],
        ['unix:',                            'unix:',                'neni adresa: beze zmeny'],
        ['2001:db8:::1',                     '2001:db8:::1',         'neplatna IPv6: beze zmeny'],
        ['1:2:3:4:5:6:7:8:9',                '1:2:3:4:5:6:7:8:9',    'devet skupin: beze zmeny'],
        ['',                                 '',                     'prazdna'],
    );
    is($T->ipKey($_->[0]), $_->[1], "ipKey: $_->[2]") foreach (@ip);
    is($T->ipKey(undef), '', 'ipKey: undef');

    req(func => 'default', env => {REMOTE_ADDR => '203.0.113.7'}, params => {login => '  Alice@Example.CZ ', other => 'x'});
    is($T->key(),     'ip=203.0.113.7', 'key: bez argumentu podle IP');
    is($T->key('ip'), 'ip=203.0.113.7', "key('ip')");
    is($T->key('param:login'), 'param:login=alice@example.cz', 'key: parametr bez okrajovych mezer, malymi pismeny');
    is($T->key('ip', 'param:login'), "ip=203.0.113.7\x1fparam:login=alice\@example.cz", 'key: kombinace = jeden klic');
    is($T->key('param:chybi'), 'param:chybi=', 'key: chybejici parametr = prazdna hodnota');
    like($T->key('sid'), qr/\Asid=C0[0-9A-F]{32}\z/, "key('sid')");
    is($T->key('uid'), 'uid=', "key('uid'): neprihlaseny");
    $U->setUid(42);
    is($T->key('uid'), 'uid=42', "key('uid'): prihlaseny");
    foreach my $bad ('cookie', 'param:', 'param:a b', 'IP', '', undef, ['ip']) {
        ok(!eval { $T->key($bad); 1 }, 'key: neznamy druh konci vyjimkou');
    }
    fin();

    req(func => 'default', env => {REMOTE_ADDR => '2001:db8:1:2::aaaa'});
    my $k1 = $T->key('ip');
    fin();
    req(func => 'default', env => {REMOTE_ADDR => '2001:db8:1:2::bbbb'});
    is($T->key('ip'), $k1, 'dve adresy IPv6 tehoz prefixu /64 = jeden klic');
    fin();
}

# =====================================================================================================
# C. atribut stranky
# =====================================================================================================
$NOW = 1800100000;
wipe();
{
    my %ip = (env => {REMOTE_ADDR => '198.51.100.1'});

    my ($ret, $out) = call('default', %ip);
    like($out, qr/FUNC default/, 'akce bez atributu throttle se nepocita');
    call('default', %ip) for (1 .. 10);
    is(calls('default'), 11, '... ani pri opakovani');
    is(scalar(lines()), 0, '... a nic se neuklada');

    my ($reason, $retry);
    foreach my $n (1 .. 3) {
        ($ret, $out, $reason, $retry) = call('send', %ip);
        like($out, qr/FUNC send/, "send: $n. volani v limitu projde");
        ok(!defined($reason), '... bez duvodu odmitnuti');
    }
    $NOW += 20;
    my $from = loglen();
    ($ret, $out, $reason, $retry) = call('send', %ip);
    is($ret, 429, 'send: 4. volani -> 429');
    is($out, '', '... akce nic nevypsala');
    is(calls('send'), 3, '... a nezavolala se');
    is($reason, 'throttle', '... duvod odmitnuti throttle');
    is($retry, 40, '... Retry-After = zbytek okna');
    like(logtail($from), qr/\[W\][^\n]*Too many requests page:thr, func:send, count:4, limit:3, window:60s/, '... zaznam [W] v logu');

    ($ret, $out) = call('send', env => {REMOTE_ADDR => '198.51.100.2'});
    like($out, qr/FUNC send/, 'send: jina IP ma vlastni pocitadlo');
    ($ret, $out, $reason, $retry) = call('default', %ip);
    ok(!defined($ret) && !defined($reason) && !defined($retry), 'dalsi request na jinou akci: duvod i Retry-After jsou zase prazdne');

    $NOW += 40;
    ($ret, $out) = call('send', %ip);
    like($out, qr/FUNC send/, 'send: po uplynuti okna zase projde');

    # prihradka je "page:<stranka>:<akce>", klic IP
    is($T->peek('page:thr:send', 'ip=198.51.100.1', limit => 3, window => 60)->{'count'}, 1, 'atribut pocita do prihradky page:<stranka>:<akce> s klicem IP');

    # by => ['ip', 'param:login']
    call('login', %ip, params => {login => 'alice'}) for (1 .. 2);
    ($ret) = call('login', %ip, params => {login => 'alice'});
    is($ret, 429, 'login: limit 2 pro dvojici IP + login');
    ($ret, $out) = call('login', %ip, params => {login => 'ALICE '});
    is($ret, 429, 'login: velikost pismen a mezery klic nemeni');
    ($ret, $out) = call('login', %ip, params => {login => 'bob'});
    like($out, qr/FUNC login/, 'login: jiny login z teze IP projde');
    ($ret, $out) = call('login', env => {REMOTE_ADDR => '198.51.100.9'}, params => {login => 'alice'});
    like($out, qr/FUNC login/, 'login: tentyz login z jine IP projde');

    # spolecna prihradka
    call('a', %ip);
    call('b', %ip);
    ($ret) = call('a', %ip);
    is($ret, 429, 'spolecna prihradka (bucket): akce a + b pocitaji dohromady');
    ($ret) = call('b', %ip);
    is($ret, 429, '... a limit plati pro obe');

    # nepravdiva hodnota = bez limitu
    call('off', %ip) for (1 .. 5);
    is(calls('off'), 5, "throttle => 0: akce bez limitu");

    # poradi kontrol: metoda, prava a token se vyhodnoti driv a pokus nezapocitaji
    ($ret, $out, $reason) = call('post', %ip);
    is($ret, 405, 'post: GET na akci jen pro POST -> 405');
    is($reason, 'method', '... duvod method');
    ($ret, $out, $reason) = call('post', %ip) for (1 .. 3);
    ($ret, $out) = call('post', env => {REMOTE_ADDR => '198.51.100.1', REQUEST_METHOD => 'POST'});
    like($out, qr/FUNC post/, 'post: odmitnute requesty (405) limit nevycerpaly');
    ($ret) = call('post', env => {REMOTE_ADDR => '198.51.100.1', REQUEST_METHOD => 'POST'});
    is($ret, 429, 'post: druhy POST uz ano');

    ($ret, $out, $reason) = call('adm', %ip);
    is($ret, 401, 'adm: host na akci pro skupinu admin -> 401');
    call('adm', %ip) for (1 .. 3);
    is($T->peek('page:thr:adm', 'ip=198.51.100.1', limit => 1, window => 60)->{'count'}, 0, 'adm: odmitnuti prav limit nepocita');

    # validace bezi az po limitu: i neplatny vstup se pocita
    ($ret, $out) = call('val', %ip, params => {code => 'spatne'});
    like($out, qr/FUNC error/, 'val: neplatny vstup vola chybovou metodu');
    ($ret, $out) = call('val', %ip, params => {code => 'spatne'});
    ($ret, $out, $reason) = call('val', %ip, params => {code => 'ABC'});
    is($ret, 429, 'val: neplatne pokusy limit vycerpaly (limit se pocita pred validaci)');
    is(calls('val'), 0, '... akce se nezavolala ani s platnym vstupem');

    # volani z enginu (internal) se nepocita
    {
        req(func => 'send', env => {REMOTE_ADDR => '198.51.100.50'});
        PWE::TestEnv::capture(sub { $P->callPageFunc('thr', 'send', 1) }) for (1 .. 6);
        fin();
        is($T->peek('page:thr:send', 'ip=198.51.100.50', limit => 3, window => 60)->{'count'}, 0, 'volani akce enginem (internal) se nepocita');
    }

    # atribut spatneho tvaru: 500, nikdy "povoleno"
    foreach my $func (qw(bad bad2 bad3 bad4)) {
        $from = loglen();
        ($ret, $out, $reason) = call($func, %ip);
        is($ret, 500, "$func: atribut spatneho tvaru -> 500");
        is($reason, 'crash', '... duvod crash');
        is(calls($func), 0, '... akce se nezavolala');
        like(logtail($from), qr/\[E\][^\n]*(?:Throttle: |atribut throttle)/, '... chyba v logu');
    }

    # selhani uloziste
    {
        local $C->{'throttle'}->{'dir'} = 'ramdisk/blocked/x/';
        my $before = calls('send');
        ($ret, $out, $reason) = call('send', env => {REMOTE_ADDR => '198.51.100.60'});
        like($out, qr/FUNC send/, 'selhani uloziste, fail_open = 1: akce se zavola');
        local $C->{'throttle'}->{'fail_open'} = 0;
        ($ret, $out, $reason) = call('send', env => {REMOTE_ADDR => '198.51.100.60'});
        is($ret, 503, 'selhani uloziste, fail_open = 0: 503');
        is($reason, 'throttle_error', '... duvod throttle_error');
        is(calls('send'), $before + 1, '... akce se nezavolala');
    }
}

# =====================================================================================================
# D. uloziste v databazi - maketa $DBI
# =====================================================================================================
{

    package T38::STH;
    sub new { my ($c, %a) = @_; return bless {%a}, $c; }
    sub err { return $_[0]->{'err'}; }
    sub fetchrow_array { my $s = shift; return ($s->{'row'} ? @{delete($s->{'row'})} : ()); }
    sub finish { return 1; }

    package T38::DBI;

    sub new { my ($c, %a) = @_; return bless {driver => 'mariadb', rows => {}, calls => [], fail_insert => 0, fail_select => 0, fail_delete => 0, die_on => '', txn => 0, %a}, $c; }
    sub inTransaction { my ($s, $dbid) = @_; die "Unknown dbid:$dbid\n" if ($s->{'die_on'} eq 'txn'); return $s->{'txn'}; }
    sub note { my ($s, @c) = @_; push(@{$s->{'calls'}}, [@c]); }
    sub ops { my $s = shift; return join(' ', map { $_->[0] } @{$s->{'calls'}}); }
    sub clear { my $s = shift; $s->{'calls'} = []; }
    sub getDbDriver { return $_[0]->{'driver'}; }
    sub getErrorMsg { return "Table 'pwe.throttle' doesn't exist"; }
    sub commit   { my ($s, $dbid) = @_; $s->note('commit',   $dbid); return 1; }
    sub rollback { my ($s, $dbid) = @_; $s->note('rollback', $dbid); return 1; }

    sub insert {
        my ($s, $dbid, $sql, $b) = @_;
        $s->note('insert', $dbid, $sql, [@{$b}]);
        die "Unknown dbid:$dbid\n" if ($s->{'die_on'} eq 'insert');
        if ($s->{'fail_insert'}) { $s->{'fail_insert'}--; return undef; }
        my ($hash, $label, $now, $expire, $cmp) = @{$b};
        my $row = $s->{'rows'}->{$hash};
        if (!$row) { $s->{'rows'}->{$hash} = {bucket => $label, start => $now, expire => $expire, hits => 1}; return 1; }
        if ($row->{'expire'} <= $cmp) { @{$row}{qw(start expire hits)} = ($now, $expire, 1); }
        else                          { $row->{'hits'}++; }
        return 2;
    }

    sub select {
        my ($s, $dbid, $sql, $b) = @_;
        $s->note('select', $dbid, $sql, [@{$b}]);
        die "Unknown dbid:$dbid\n" if ($s->{'die_on'} eq 'select');
        if ($s->{'fail_select'}) { $s->{'fail_select'}--; return T38::STH->new(err => 1146); }
        my $row = $s->{'rows'}->{$b->[0]};
        return T38::STH->new(row => ($row ? [$row->{'hits'}, $row->{'expire'}] : undef));
    }

    sub delete {
        my ($s, $dbid, $sql, $b) = @_;
        $s->note('delete', $dbid, $sql, [@{$b}]);
        if ($s->{'fail_delete'}) { $s->{'fail_delete'}--; return undef; }
        my $n = 0;
        if ($sql =~ /keyhash = \?/) { $n = (delete($s->{'rows'}->{$b->[0]}) ? 1 : 0); }
        else {
            foreach my $k (keys %{$s->{'rows'}}) { next unless ($s->{'rows'}->{$k}->{'expire'} < $b->[0]); delete($s->{'rows'}->{$k}); $n++; }
        }
        return ($n || '0E0');
    }
}

{
    $NOW = 1800200000;
    my $M  = T38::DBI->new();
    my $TD = Services::Throttle::Throttle->new($C, $LOG, $V, $M, $EN, $U, $W);
    local $C->{'throttle'}->{'storage'} = 'db';
    is($TD->storage(), 'db', 'throttle.storage = db');

    my $r = $TD->hit('login', 'alice', limit => 3, window => 60);
    is_deeply($r, {allowed => 1, count => 1, limit => 3, window => 60, remaining => 2, retry_after => 0, reset_in => 60}, 'db: prvni pokus');
    is($M->ops(), 'insert commit select', 'db: zapis, potvrzeni, teprve pak cteni (ovladac MySQL cte jinym spojenim)');
    my ($op, $dbid, $sql, $bind) = @{$M->{'calls'}->[0]};
    is($dbid, 'db1', 'db: vychozi databaze db1');
    like($sql, qr/\AINTO throttle \(keyhash, bucket, window_start, expire, hits\) VALUES \(\?, \?, \?, \?, 1\) ON DUPLICATE KEY UPDATE /, 'db (mariadb): INSERT ... ON DUPLICATE KEY UPDATE');
    like($sql, qr/hits = IF\(expire <= \?, 1, hits \+ 1\), window_start = IF\(expire <= \?, \?, window_start\), expire = IF\(expire <= \?, \?, expire\)\z/, 'db (mariadb): sloupec expire se prirazuje az posledni');
    is(scalar(() = $sql =~ /\?/g), scalar(@{$bind}), 'db (mariadb): pocet otazniku = pocet hodnot');
    is_deeply($bind, [$TD->keyHash('login', 'alice'), 'login', $NOW, $NOW + 60, $NOW, $NOW, $NOW, $NOW, $NOW + 60], 'db: vazane hodnoty (otisk, prihradka, cas, konec okna, ...)');
    is($M->{'calls'}->[2]->[2], 'hits, expire FROM throttle WHERE keyhash = ?', 'db: cteni stavu podle otisku');
    unlike(join(' ', map { ref($_) ? @{$_} : $_ } map { @{$_} } @{$M->{'calls'}}), qr/alice/, 'db: klic v citelne podobe do databaze nejde');

    $NOW += 10;
    $TD->hit('login', 'alice', limit => 3, window => 60);
    $r = $TD->hit('login', 'alice', limit => 3, window => 60);
    is_deeply([@{$r}{qw(allowed count remaining reset_in)}], [1, 3, 0, 50], 'db: treti pokus v limitu');
    $r = $TD->hit('login', 'alice', limit => 3, window => 60);
    is_deeply([@{$r}{qw(allowed count retry_after)}], [0, 4, 50], 'db: ctvrty pokus odmitnut, Retry-After z konce okna');

    $M->clear();
    $r = $TD->peek('login', 'alice', limit => 3, window => 60);
    is_deeply([@{$r}{qw(allowed count retry_after)}], [0, 4, 50], 'db: peek');
    is($M->ops(), 'select', 'db: peek jen cte (zadny zapis ani commit)');
    is_deeply([@{$TD->peek('login', 'nikdo', limit => 3, window => 60)}{qw(allowed count)}], [1, 0], 'db: peek klice bez radku');

    $NOW += 50;
    is_deeply([@{$TD->peek('login', 'alice', limit => 3, window => 60)}{qw(allowed count)}], [1, 0], 'db: po konci okna je klic volny');
    $r = $TD->hit('login', 'alice', limit => 3, window => 60);
    is_deeply([@{$r}{qw(allowed count reset_in)}], [1, 1, 60], 'db: dalsi pokus zacne nove okno');

    $M->clear();
    is($TD->reset('login', 'alice'), 1, 'db: reset');
    is($M->ops(), 'delete commit', 'db: reset = DELETE + commit');
    is($M->{'calls'}->[0]->[2], 'FROM throttle WHERE keyhash = ?', 'db: reset maze podle otisku');
    is($TD->peek('login', 'alice', limit => 3, window => 60)->{'count'}, 0, 'db: po reset je pocitadlo nulove');

    # uklid vyprselych radku pri kazdem N-tem zapisu
    {
        local $C->{'throttle'}->{'cleanup_every'} = 3;
        $TD->{'writes'} = 0;
        $TD->hit('old', "k$_", limit => 3, window => 5) for (1 .. 2);
        $NOW += 10;
        $M->clear();
        $TD->hit('new', 'k', limit => 3, window => 60);
        is($M->ops(), 'insert commit select delete commit', 'db: treti zapis procesu uklidi vyprsele radky');
        is($M->{'calls'}->[3]->[2], 'FROM throttle WHERE expire < ?', 'db: uklid podle sloupce expire');
        is_deeply($M->{'calls'}->[3]->[3], [$NOW], '... starsi nez ted');
        is(scalar(grep { $_->{'bucket'} eq 'old' } values %{$M->{'rows'}}), 0, 'db: vyprsele radky jsou pryc');
        $M->clear();
        $TD->hit('new', 'k', limit => 3, window => 60);
        is($M->ops(), 'insert commit select', 'db: ctvrty zapis uz neuklizi');
        local $C->{'throttle'}->{'cleanup_every'} = 0;
        $TD->{'writes'} = 0;
        $M->clear();
        $TD->hit('new', 'k', limit => 9, window => 60) for (1 .. 5);
        unlike($M->ops(), qr/delete/, 'db: cleanup_every = 0 neuklizi nikdy');
    }

    # prihradka v tabulce je jen popisek: bezpecne znaky, nejvys 64
    $M->clear();
    $TD->hit("page:thr:send <x> \x{159}" . ('a' x 100), 'k', limit => 3, window => 60);
    like($M->{'calls'}->[0]->[3]->[1], qr/\Apage:thr:send__x____a+\z/, 'db: popisek prihradky jen z bezpecnych znaku');
    is(length($M->{'calls'}->[0]->[3]->[1]), 64, '... zkraceny na 64 znaku');

    # PostgreSQL
    {
        local $M->{'driver'} = 'postgres';
        $M->clear();
        $r = $TD->hit('pg', 'k', limit => 3, window => 60);
        is($r->{'count'}, 1, 'db (postgres): pokus zapocitan');
        my ($pgsql, $pgbind) = @{$M->{'calls'}->[0]}[2, 3];
        like($pgsql, qr/ON CONFLICT \(keyhash\) DO UPDATE SET hits = CASE WHEN throttle\.expire <= \? THEN 1 ELSE throttle\.hits \+ 1 END/, 'db (postgres): INSERT ... ON CONFLICT DO UPDATE');
        unlike($pgsql, qr/DUPLICATE|IF\(/, 'db (postgres): bez syntaxe MySQL');
        is(scalar(() = $pgsql =~ /\?/g), scalar(@{$pgbind}), 'db (postgres): pocet otazniku = pocet hodnot');
    }
    {
        local $M->{'driver'} = 'mysql';
        $M->clear();
        $TD->hit('my', 'k', limit => 3, window => 60);
        like($M->{'calls'}->[0]->[2], qr/ON DUPLICATE KEY UPDATE/, 'db (mysql): stejny prikaz jako mariadb');
    }

    # jina databaze
    {
        local $C->{'throttle'}->{'dbid'} = 'db2';
        $M->clear();
        $TD->hit('other', 'k', limit => 3, window => 60);
        is_deeply([map { $_->[1] } @{$M->{'calls'}}], ['db2', 'db2', 'db2'], 'db: throttle.dbid urcuje databazi vsech prikazu');
    }

    # chyby: jeden dalsi pokus, pak selhani uloziste
    $NOW += 100;
    $M->clear();
    $M->{'fail_insert'} = 1;
    $r = $TD->hit('retry', 'k', limit => 3, window => 60);
    is($M->ops(), 'insert rollback insert commit select', 'db: po chybe zapisu rollback a jeden dalsi pokus');
    is_deeply([@{$r}{qw(allowed count)}], [1, 1], '... ktery uspel');
    ok(!exists($r->{'error'}), '... bez chyby uloziste');

    $M->clear();
    $M->{'fail_insert'} = 2;
    my $from = loglen();
    $r = $TD->hit('retry', 'k', limit => 3, window => 60);
    is($M->ops(), 'insert rollback insert rollback', 'db: dve chyby zapisu = selhani, transakce vracena');
    is_deeply([@{$r}{qw(allowed error count)}], [1, 1, 0], 'db: selhani uloziste, fail_open = 1: pokus projde');
    my $log = logtail($from);
    like($log, qr/\[E\][^\n]*Throttle: zapis do tabulky throttle selhal \(Table 'pwe\.throttle' doesn't exist\)/, 'db: chyba ovladace je v logu');
    like($log, qr/tabulku throttle zaklada krok migrace \(docs\/23-kostra-webu\.md/, '... s radou, kde se tabulka bere');
    {
        local $C->{'throttle'}->{'fail_open'} = 0;
        $M->{'fail_insert'} = 2;
        $r = $TD->hit('retry', 'k', limit => 3, window => 60);
        is_deeply([@{$r}{qw(allowed error)}], [0, 1], 'db: selhani uloziste, fail_open = 0: pokus se odmitne');
    }

    $M->clear();
    $M->{'fail_select'} = 1;
    $r = $TD->peek('retry', 'k', limit => 3, window => 60);
    is($r->{'error'}, 1, 'db: chyba cteni = selhani uloziste');
    $M->{'fail_delete'} = 1;
    $M->clear();
    is($TD->reset('retry', 'k'), 0, 'db: chyba mazani -> reset vraci 0');
    is($M->ops(), 'delete rollback', '... a transakce se vrati');

    {
        local $M->{'driver'} = 'oracle';
        $M->clear();
        $r = $TD->hit('drv', 'k', limit => 3, window => 60);
        is($r->{'error'}, 1, 'db: neznamy ovladac = selhani uloziste (ne vyjimka)');
        is($M->ops(), '', '... bez jedineho prikazu');
    }
    foreach my $where (qw(insert select)) {
        local $M->{'die_on'} = $where;
        $r = eval { ($where eq 'insert') ? $TD->hit('die', 'k', limit => 3, window => 60) : $TD->peek('die', 'k', limit => 3, window => 60) };
        is($r && $r->{'error'}, 1, "db: vyjimka databazove vrstvy ($where, napr. nezname dbid) = selhani uloziste");
    }

    # nepotvrzeny zapis stranky na sdilenem spojeni: pocitadlo ho nesmi potvrdit ani zahodit
    {
        local $M->{'txn'} = 2;
        $M->clear();
        ok(!eval { $TD->hit('guard', 'k', limit => 3, window => 60); 1 }, 'db: hit po nepotvrzenem zapisu konci vyjimkou');
        like($@, qr/Throttle: hit\(\) a reset\(\) s ulozistem db nejdou volat po nepotvrzenem zapisu do databaze 'db1'/, '... s textem, co s tim');
        ok(!eval { $TD->reset('guard', 'k'); 1 }, 'db: reset po nepotvrzenem zapisu konci vyjimkou');
        is($M->ops(), '', '... bez jedineho prikazu (zadny commit ani rollback ciziho zapisu)');
        is($TD->peek('guard', 'k', limit => 3, window => 60)->{'count'}, 0, 'db: peek po nepotvrzenem zapisu jen cte');
        is($M->ops(), 'select', '... bez commit');
    }
    {
        local $M->{'txn'} = 1;
        is($TD->hit('guard', 'k', limit => 3, window => 60)->{'count'}, 1, 'db: transakce otevrena jen ctenim (PostgreSQL) pocitadlu nevadi');
        local $M->{'txn'}    = 2;
        local $M->{'die_on'} = 'txn';
        is($TD->hit('guard', 'k', limit => 3, window => 60)->{'count'}, 2, 'db: stav transakce nejde zjistit -> pocitadlo pracuje dal');
    }

    # radek zmizel mezi zapisem a ctenim (reset nebo uklid jineho procesu)
    {
        no warnings 'redefine';
        my $orig = \&T38::DBI::select;
        local *T38::DBI::select = sub { my ($s, $d, $q, $b) = @_; delete($s->{'rows'}->{$b->[0]}); return $orig->(@_); };
        $r = $TD->hit('gone', 'k', limit => 3, window => 60);
        is_deeply([@{$r}{qw(allowed count reset_in)}], [1, 1, 60], 'db: radek smazany mezi zapisem a ctenim = prvni pokus noveho okna');
    }

    # kostra webu s databazi (docs/23): sloupce, ktere prikazy pouzivaji, jsou v kroku migrace
    ok(eval { PWE::DocsWeb::build(web => 'mujweb-db', dir => "$TMP/kostra", steps => [PWE::DocsWeb::scan(PWE::DocsWeb::doc_files())]) }, 'web z dokumentace je sestaveny') or diag($@);
    foreach my $db (qw(mariadb mysql postgres)) {
        my ($sql) = slurp("$TMP/kostra/conf/$db.dbversion") =~ /(CREATE TABLE [`"]?throttle[`"]? \([^;]*)/s;
        like($sql || '', qr/^\s*[`"]?$_[`"]?\s+[A-Z]/mi, "conf/$db.dbversion: tabulka throttle ma sloupec $_") foreach (qw(keyhash bucket window_start expire hits));
    }
}
undef($NOW);

# =====================================================================================================
# E. cely engine (pwe.fcgi jako jednorazove CGI)
# =====================================================================================================
{
    wipe();
    unlink("${WEB}ramdisk/blocked");
    my $cgi = sub {
        my ($web, %o) = @_;
        my ($out, $err) = run_cgi($web, core => $ROOT, loglevel => 3, %o);
        return {%{parse_response($out)}, raw => $out, log => $err};
    };

    my $x;
    foreach my $n (1 .. 3) {
        $x = $cgi->($WEB, query => 'page=thr&func=send');
        is($x->{'status'}, 200, "CGI: $n. request v limitu -> 200");
        like($x->{'body'}, qr/FUNC send/, '... akce se zavolala');
    }
    $x = $cgi->($WEB, query => 'page=thr&func=send');
    is($x->{'status'}, 429, 'CGI: 4. request -> 429 (pocitadlo je spolecne pro procesy)');
    like($x->{'headers'}->{'retry-after'} || '', qr/\A[0-9]+\z/, 'CGI: hlavicka Retry-After v sekundach');
    cmp_ok($x->{'headers'}->{'retry-after'}, '>=', 1,  '... aspon 1');
    cmp_ok($x->{'headers'}->{'retry-after'}, '<=', 60, '... nejvys delka okna');
    unlike($x->{'body'}, qr/FUNC send/, 'CGI: akce se nezavolala');
    like($x->{'body'}, qr/429/, 'CGI: telo je chybova stranka 429');
    like($x->{'log'}, qr/\[W\][^\n]*Too many requests page:thr, func:send, count:4, limit:3/, 'CGI: zaznam [W] v logu');
    like($x->{'log'}, qr/Page printed [^\n]*page:thr func:send result:'429/, 'CGI: radek requestu s kodem 429');
    unlike($x->{'log'}, qr/\[E\]/, 'CGI: odmitnuti limitem neni chyba [E]');

    $x = $cgi->($WEB, query => 'page=thr&func=send', env => {REMOTE_ADDR => '203.0.113.200'});
    is($x->{'status'}, 200, 'CGI: jina IP projde');
    ok(!defined($x->{'headers'}->{'retry-after'}), 'CGI: bez odmitnuti neni Retry-After');
    $x = $cgi->($WEB, query => 'page=thr&func=default');
    is($x->{'status'}, 200, 'CGI: akce bez limitu z teze IP projde');

    # sluzba z kodu stranky
    $x = $cgi->($WEB, query => 'page=thr&func=api&op=hit&key=k1&limit=2&window=60');
    like($x->{'body'}, qr/\Aallowed=1 count=1 remaining=1 retry_after=0 reset_in=60 error=0/, 'CGI: $THROTTLE->hit z akce stranky');
    $cgi->($WEB, query => 'page=thr&func=api&op=hit&key=k1&limit=2&window=60');
    $x = $cgi->($WEB, query => 'page=thr&func=api&op=hit&key=k1&limit=2&window=60');
    like($x->{'body'}, qr/\Aallowed=0 count=3 remaining=0 retry_after=[0-9]+/, 'CGI: treti pokus nad limitem 2');
    $x = $cgi->($WEB, query => 'page=thr&func=api&op=reset&key=k1');
    is($x->{'body'}, 'reset=1', 'CGI: reset');
    $x = $cgi->($WEB, query => 'page=thr&func=api&op=peek&key=k1&limit=2&window=60');
    like($x->{'body'}, qr/\Aallowed=1 count=0/, 'CGI: po reset je klic volny');

    # stranka s atributem throttle ve webu bez sluzby Throttle
    my $WEB2 = "$TMP/web2/";
    (my $conf2 = $CONF_TEXT) =~ s/core_services     => \["Throttle"\]/core_services     => []/ or die 'conf2';
    (my $page2 = $PAGE_TEXT) =~ s/^sub Service_Throttle[^\n]*\n//m or die 'page2';
    put("${WEB2}conf/web.conf",        $conf2);
    put("${WEB2}Pages/thr/thr.pm",     $page2);
    put("${WEB2}Pages/thr/rb.tmpl",    "\n");
    put("${WEB2}Pages/thr/rb_EN.tmpl", "\n");
    $x = $cgi->($WEB2, query => 'page=thr&func=send');
    is($x->{'status'}, 500, 'web bez sluzby Throttle: akce s atributem throttle -> 500 (nikdy "povoleno")');
    unlike($x->{'body'}, qr/FUNC send/, '... akce se nezavolala');
    like($x->{'log'}, qr/\[E\][^\n]*Page thr: atribut 'throttle' potrebuje sluzbu Throttle \(pwe\.core_services\)/, '... chyba uz pri nacteni stranky');
    like($x->{'log'}, qr/\[E\][^\n]*akce 'send' ma atribut throttle, ale sluzba Throttle neni nactena/, '... a pri requestu');
    $x = $cgi->($WEB2, query => 'page=thr&func=default');
    is($x->{'status'}, 200, 'web bez sluzby Throttle: akce bez limitu funguje');
    $x = $cgi->($WEB2, query => 'page=thr&func=off');
    is($x->{'status'}, 200, 'web bez sluzby Throttle: akce s throttle => 0 funguje');

    # web, ktery sluzbu ani atribut nepouziva, o nicem nevi (zadny adresar pocitadla)
    my $WEB3 = "$TMP/web3/";
    (my $page3 = $page2) =~ s/^\s*\$self->\{'throttle'\}[^\n]*\n//mg;
    put("${WEB3}conf/web.conf",        $conf2);
    put("${WEB3}Pages/thr/thr.pm",     $page3);
    put("${WEB3}Pages/thr/rb.tmpl",    "\n");
    put("${WEB3}Pages/thr/rb_EN.tmpl", "\n");
    $x = $cgi->($WEB3, query => 'page=thr&func=send');
    is($x->{'status'}, 200, 'web bez atributu a bez sluzby: beze zmeny');
    unlike($x->{'log'}, qr/\[E\]|hrottle/, '... bez zaznamu o limitu');
    ok(!-e "${WEB3}ramdisk/throttle", '... a bez adresare pocitadla');
}

# =====================================================================================================
# F. volitelne: skutecna databaze (PWE_TEST_THROTTLE_DB=<profil>:<host>)
# =====================================================================================================
SKIP: {
    skip 'pocitadlo ve skutecne databazi: nastav PWE_TEST_THROTTLE_DB=<profil>:<host> (prazdna databaze pwe, uzivatel a heslo pwe)', 1
      unless (defined($LIVE_DB) and $LIVE_DB =~ /\A(mariadb|mysql|postgres):([A-Za-z0-9_.\-]+)\z/);
    my ($profile, $host) = ($1, $2);

    my $L   = "$TMP/live-$profile.web";
    ok(eval { PWE::DocsWeb::build(web => 'mujweb-db', dir => $L, db => $profile, steps => [PWE::DocsWeb::scan(PWE::DocsWeb::doc_files())]) }, "[$profile] web z dokumentace je sestaveny") or diag($@);
    like(slurp("$L/conf/web.conf"), qr/storage\s+=> "db"/, "[$profile] web s databazi ma throttle.storage = db");
    like(slurp("$L/conf/web.conf"), qr/core_services\s+=> \[[^\]]*"Throttle"/, "[$profile] ... a sluzbu Throttle v core_services");
    put("$L/Pages/thr/thr.pm",     $PAGE_TEXT);
    put("$L/Pages/thr/rb.tmpl",    "\n");
    put("$L/Pages/thr/rb_EN.tmpl", "\n");

    my %env = ('PWE_CONF_dbi_db1_host' => $host);
    my $run = sub {
        my ($query, %e) = @_;
        my ($o, $err) = run_cgi($L, core => $ROOT, loglevel => 1, query => $query, env => {%env, %e});
        return {%{parse_response($o)}, raw => $o, log => $err};
    };
    my $bucket = "live$$" . CORE::time();
    my $api    = sub { my (%p) = @_; my %q = (page => 'thr', func => 'api', bucket => $bucket, %p); return $run->(join('&', map { "$_=$q{$_}" } sort keys %q)); };

    my $x = $api->(op => 'hit', key => 'alice', limit => 3, window => 60);
    is($x->{'status'}, 200, "[$profile] prvni request (migrace schematu vcetne tabulky throttle)") or diag($x->{'log'});
    like($x->{'body'}, qr/\Aallowed=1 count=1 remaining=2 retry_after=0 reset_in=(?:59|60) error=0/, "[$profile] hit: prvni pokus") or diag($x->{'raw'} . $x->{'log'});
    unlike($x->{'log'}, qr/\[E\]/, "[$profile] bez chyby v logu") or diag($x->{'log'});
    $x = $api->(op => 'hit', key => 'alice', limit => 3, window => 60);
    like($x->{'body'}, qr/\Aallowed=1 count=2 remaining=1/, "[$profile] hit: druhy pokus z jineho procesu");
    $x = $api->(op => 'hit', key => 'alice', limit => 3, window => 60);
    like($x->{'body'}, qr/\Aallowed=1 count=3 remaining=0/, "[$profile] hit: treti pokus");
    $x = $api->(op => 'hit', key => 'alice', limit => 3, window => 60);
    like($x->{'body'}, qr/\Aallowed=0 count=4 remaining=0 retry_after=[1-9][0-9]?/, "[$profile] hit: ctvrty pokus odmitnut");
    $x = $api->(op => 'peek', key => 'alice', limit => 3, window => 60);
    like($x->{'body'}, qr/\Aallowed=0 count=4/, "[$profile] peek: stav beze zmeny");
    $x = $api->(op => 'peek', key => 'bob', limit => 3, window => 60);
    like($x->{'body'}, qr/\Aallowed=1 count=0 remaining=3/, "[$profile] peek: jiny klic");
    $x = $api->(op => 'reset', key => 'alice');
    is($x->{'body'}, 'reset=1', "[$profile] reset");
    $x = $api->(op => 'hit', key => 'alice', limit => 3, window => 60);
    like($x->{'body'}, qr/\Aallowed=1 count=1 /, "[$profile] po reset zacina pocitadlo znovu");

    # konec okna: okno 1 s, po 2 s zacina nove
    $api->(op => 'hit', key => 'short', limit => 1, window => 1);
    $x = $api->(op => 'hit', key => 'short', limit => 1, window => 1);
    like($x->{'body'}, qr/\Aallowed=(?:0 count=2|1 count=1)/, "[$profile] okno 1 s: druhy pokus (odmitnut, pokud okno jeste bezi)");
    CORE::sleep(2);
    $x = $api->(op => 'hit', key => 'short', limit => 1, window => 1);
    like($x->{'body'}, qr/\Aallowed=1 count=1 /, "[$profile] po uplynuti okna zacina nove (vyprsely radek se prepise)");

    # soubeh: 6 procesu x 5 pokusu
    {
        my @pids;
        foreach my $n (1 .. 6) {
            my $pid = fork();
            die "fork: $!" unless (defined($pid));
            if ($pid == 0) {
                my $ok = 1;
                for (1 .. 5) {
                    my $y = $api->(op => 'hit', key => 'race', limit => 1000, window => 600);
                    $ok = 0 unless ($y->{'status'} == 200 and $y->{'body'} =~ /\Aallowed=1 count=[0-9]+ / and $y->{'log'} !~ /\[E\]/);
                }
                POSIX::_exit($ok ? 0 : 1);
            }
            push(@pids, $pid);
        }
        my $failed = 0;
        foreach my $pid (@pids) { waitpid($pid, 0); $failed++ if ($? != 0); }
        is($failed, 0, "[$profile] soubeh: 6 procesu dobehlo bez chyby");
        $x = $api->(op => 'peek', key => 'race', limit => 1000, window => 600);
        like($x->{'body'}, qr/\Aallowed=1 count=30 /, "[$profile] soubeh: 6 procesu x 5 pokusu = 30 (zadny se neztratil)");
    }

    # v tabulce je jen otisk
    $x = $run->('page=thr&func=api&op=dump');
    like($x->{'body'}, qr/\Arows=[1-9]/, "[$profile] tabulka throttle ma radky");
    like($x->{'body'}, qr/^[0-9a-f]{64} \Q$bucket\E [0-9]+$/m, "[$profile] radek: otisk, popisek prihradky, pocet");
    unlike($x->{'body'}, qr/alice|race|short/, "[$profile] klice v citelne podobe v tabulce nejsou");

    # uklid vyprselych radku
    $x = $api->(op => 'sweep', key => 'sweeper', limit => 5, window => 60);
    like($x->{'body'}, qr/\Aallowed=1 count=1 /, "[$profile] zapis s uklidem");
    unlike($x->{'log'}, qr/\[E\]/, "[$profile] uklid bez chyby") or diag($x->{'log'});
    $x = $run->('page=thr&func=api&op=dump');
    my $short = do { my $h = Digest::SHA::sha256_hex("$bucket\0short"); ($x->{'body'} =~ /^\Q$h\E /m) ? 1 : 0 };
    $api->(op => 'peek', key => 'short', limit => 1, window => 1);
    CORE::sleep(2);
    $api->(op => 'sweep', key => 'sweeper', limit => 5, window => 60);
    $x = $run->('page=thr&func=api&op=dump');
    unlike($x->{'body'}, qr/^\Q@{[Digest::SHA::sha256_hex("$bucket\0short")]}\E /m, "[$profile] vyprsely radek uklid smazal");
    like($x->{'body'}, qr/^\Q@{[Digest::SHA::sha256_hex("$bucket\0race")]}\E \Q$bucket\E 30$/m, "[$profile] ... platne radky zustaly");

    # nepotvrzeny zapis stranky: hit skonci vyjimkou a cizi radek nepotvrdi
    $x = $api->(op => 'dirty', key => 'dirtyrow');
    is($x->{'body'}, 'txn=2 died=1 still=2', "[$profile] hit po nepotvrzenem zapisu: vyjimka, transakce stranky zustala otevrena");
    $x = $run->('page=thr&func=api&op=dump');
    unlike($x->{'body'}, qr/^dirtyrow /m, "[$profile] ... a nepotvrzeny radek stranky se do tabulky nedostal");

    # atribut stranky pres cely engine
    my %ip = (REMOTE_ADDR => '203.0.113.' . (1 + ($$ % 200)));
    $run->('page=thr&func=api&op=reset&bucket=page:thr:send&key=ip%3D' . $ip{'REMOTE_ADDR'}, %ip);
    foreach my $n (1 .. 3) {
        $x = $run->('page=thr&func=send', %ip);
        is($x->{'status'}, 200, "[$profile] atribut: $n. request v limitu");
    }
    $x = $run->('page=thr&func=send', %ip);
    is($x->{'status'}, 429, "[$profile] atribut: 4. request -> 429");
    like($x->{'headers'}->{'retry-after'} || '', qr/\A[1-9][0-9]?\z/, "[$profile] atribut: Retry-After");
    unlike($x->{'log'}, qr/\[E\]/, "[$profile] atribut: bez chyby v logu") or diag($x->{'log'});
}

done_testing();
