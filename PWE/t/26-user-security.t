#!/usr/bin/env perl
# Bezpecnost Libs::User, Services::Session a Services::UserAccount (audit 2026-11, nalezy user-*, services-*):
# nahodne tokeny a session id z /dev/urandom, CSRF token, souborove session (zapis jen pri zmene,
# expirace, uklid, zadne parametry requestu na disku, prava souboru), destroySession, bezpecny upload,
# DB session (delka User-Agent, expirace, jazyk nove session, zadny zbytecny dotaz).
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Path qw(make_path remove_tree);
use Storable ();
use lib "$FindBin::Bin/lib";
use PWE::TestEnv;

my $E   = PWE::TestEnv->boot(loglevel => 4, logout => 'ramdisk/security.log');
my $U   = $E->{'USER'};
my $C   = $E->{'CONF'};
my $APP = PWE::TestEnv::app();
my $SID = qr/\AC0[0-9A-F]{32}\z/;

sub optfile { my $sid = shift; return "${APP}ramdisk/opts/" . substr($sid, 0, 3) . "/$sid.bin"; }
sub slurp { my $f = shift; open(my $fh, '<:raw', $f) or return ''; local $/; my $d = <$fh>; close($fh); return $d; }
sub mode { my $f = shift; return sprintf('%04o', (stat($f))[2] & 07777); }

sub optcount {
    my $n = 0;
    foreach my $d (glob("${APP}ramdisk/opts/*")) {
        next unless (-d $d);
        opendir(my $dh, $d) or next;
        $n += scalar(grep { !/^\.\.?$/ } readdir($dh));
        closedir($dh);
    }
    return $n;
}

# zalozi session se stavem (opts) a vrati jeji sid
sub new_session {
    my ($key, $value) = @_;
    PWE::TestEnv::request($E);
    my $sid = $U->getSid();
    $U->setOpts((defined($value) ? $value : 'v'), ($key || 'k'));
    PWE::TestEnv::finish($E);
    return $sid;
}

# =====================================================================================================
# A. nahodne tokeny a session id (user-1, services-1)
# =====================================================================================================
ok($U->can('genToken'),    'genToken existuje');
ok($U->can('genTokenUrl'), 'genTokenUrl existuje');
SKIP: {
    skip('genToken neni implementovan', 12) unless ($U->can('genToken') and $U->can('genTokenUrl'));

    like($U->genToken(),   qr/\A[0-9a-f]{32}\z/, 'genToken(): 16 bajtu = 32 hex znaku');
    like($U->genToken(8),  qr/\A[0-9a-f]{16}\z/, 'genToken(8): 16 hex znaku');
    like($U->genToken(32), qr/\A[0-9a-f]{64}\z/, 'genToken(32): 64 hex znaku');
    like($U->genToken('x'), qr/\A[0-9a-f]{32}\z/, 'genToken(neplatny pocet) = vychozi delka');
    my %seen = map { $U->genToken() => 1 } (1 .. 200);
    is(scalar(keys %seen), 200, 'genToken: 200 ruznych hodnot');

    like($U->genTokenUrl(),   qr/\A[A-Za-z0-9_-]{22}\z/, 'genTokenUrl(): base64url bez vyplne (=)');
    like($U->genTokenUrl(32), qr/\A[A-Za-z0-9_-]{43}\z/, 'genTokenUrl(32)');

    # bez tiche nahrady generatorem rand(): chybejici nebo kratke zarizeni = die
    {
        no warnings 'once';
        local $Libs::User::RANDOM_DEVICE = '/nonexistent/urandom';
        ok(!eval { $U->genToken(); 1 }, 'genToken: chybejici zarizeni = die');
        like($@, qr{/nonexistent/urandom}, '... hlaska jmenuje zarizeni');
        ok(!eval { $U->generateSid(0); 1 }, 'generateSid: chybejici zarizeni = die (zadny rand)');
        local $Libs::User::RANDOM_DEVICE = '/dev/null';
        ok(!eval { $U->genToken(); 1 }, 'genToken: kratke cteni (/dev/null) = die');
        like($@, qr{/dev/null}, '... hlaska jmenuje zarizeni');
    }
}

# regrese user-1: sid nesmi zaviset na rand() - stejny seed a stejna sekunda davaly stejne sid
{
    my ($a, $b);
    foreach (1 .. 5) {
        my $t0 = time();
        srand(42);
        $a = $U->generateSid(0);
        srand(42);
        $b = $U->generateSid(0);
        last if (time() == $t0);
    }
    isnt($a, $b, 'regrese: session id nezavisi na rand() (stejny seed + stejna sekunda = jine sid)');
    my %sids = map { $U->generateSid(0) => 1 } (1 .. 1000);
    is(scalar(keys %sids), 1000, '1000 ruznych sid');
    is(scalar(grep { $_ !~ $SID } keys %sids), 0, 'vsechna sid maji tvar C0 + 32 hex (velka pismena)');
    like($U->generateSid(1), qr/\AC1[0-9A-F]{32}\z/, 'HTTPS: C1 + 32 hex');
}

# =====================================================================================================
# B. tvar cookie (user-8)
# =====================================================================================================
{
    my $nl = 'C0' . ('A' x 32) . "\n";
    PWE::TestEnv::request($E, sid => $nl);
    isnt($U->getSid(), $nl, 'regrese: sid s koncovym novym radkem se neprijme');
    like($U->getSid(), $SID, '... misto nej nove sid');
    $U->setOpts(1, 'x');
    PWE::TestEnv::finish($E);
    opendir(my $dh, "${APP}ramdisk/opts/C0A") or mkdir("${APP}ramdisk/opts/C0A");
    my @nl = ($dh ? (grep { /\n/ } readdir($dh)) : ());
    closedir($dh) if ($dh);
    is(scalar(@nl), 0, '... a nevznikl soubor s novym radkem v nazvu');
    unlink(glob("${APP}ramdisk/opts/C0A/*"));

    PWE::TestEnv::request($E, sid => 'C0' . ('a' x 32));
    is($U->getSid(), 'C0' . ('A' x 32), 'sid malymi pismeny se prevede na velka (jedna session, ne dve)');
    PWE::TestEnv::finish($E);

    PWE::TestEnv::request($E, sid => ['C0' . ('A' x 32)]);
    like($U->getSid(), $SID, 'sid jako reference se neprijme');
    PWE::TestEnv::finish($E);
}

# HTTPS se pozna jednotne (on / ON / 1)
SKIP: {
    skip('isHttps neni implementovan', 4) unless ($U->can('isHttps'));
    PWE::TestEnv::request($E, env => {HTTPS => 'ON'});
    ok($U->isHttps(), 'isHttps: HTTPS=ON');
    like($U->getSid(), qr/\AC1/, 'HTTPS=ON -> sid C1');
    PWE::TestEnv::finish($E);
    PWE::TestEnv::request($E, env => {HTTPS => 'off'});
    ok(!$U->isHttps(), 'isHttps: HTTPS=off neni HTTPS');
    like($U->getSid(), qr/\AC0/, 'HTTPS=off -> sid C0');
    PWE::TestEnv::finish($E);
}

# =====================================================================================================
# C. CSRF token
# =====================================================================================================
ok($U->can('csrfToken'),      'csrfToken existuje');
ok($U->can('checkCsrfToken'), 'checkCsrfToken existuje');
ok($U->can('destroySession'), 'destroySession existuje');
SKIP: {
    skip('csrfToken neni implementovan', 17) unless ($U->can('csrfToken') and $U->can('checkCsrfToken'));
    remove_tree("${APP}ramdisk/opts");

    PWE::TestEnv::request($E);
    my $sid = $U->getSid();
    my $tok = $U->csrfToken();
    like($tok, qr/\A[0-9a-f]{32,64}\z/, 'csrfToken: hex retezec');
    is($U->csrfToken(), $tok, 'csrfToken: v jednom requestu stale stejny');
    unlike($sid, qr/\Q$tok\E/i, 'csrfToken neni soucasti sid');
    is($U->checkCsrfToken($tok), 1, 'checkCsrfToken: spravny token = 1');
    is($U->checkCsrfToken(''),            0, 'checkCsrfToken: prazdna hodnota = 0');
    is($U->checkCsrfToken(undef),         0, 'checkCsrfToken: undef = 0');
    is($U->checkCsrfToken('x' x length($tok)), 0, 'checkCsrfToken: spatny token = 0');
    is($U->checkCsrfToken($tok . "\n"),   0, 'checkCsrfToken: token s novym radkem = 0');
    is($U->checkCsrfToken(substr($tok, 0, 8)), 0, 'checkCsrfToken: zacatek tokenu = 0');
    is($U->checkCsrfToken([$tok]),        0, 'checkCsrfToken: reference = 0');
    PWE::TestEnv::finish($E);
    is(optcount(), 0, 'csrfToken navstevnikovi bez stavu nezalozi soubor session');

    PWE::TestEnv::request($E, sid => $sid);
    is($U->csrfToken(), $tok, 'dalsi request stejne session: stejny token');
    my $new = $U->regenerateSid();
    my $tok2 = $U->csrfToken();
    isnt($tok2, $tok, 'po regenerateSid() novy token');
    is($U->checkCsrfToken($tok), 0, '... stary token uz neplati');
    PWE::TestEnv::finish($E);

    PWE::TestEnv::request($E);
    isnt($U->csrfToken(), $tok, 'jina session = jiny token');
    is($U->checkCsrfToken($tok), 0, 'token cizi session neplati');
    PWE::TestEnv::finish($E);

    PWE::TestEnv::request($E, sid => $new);
    is($U->csrfToken(), $tok2, 'token plati i v dalsim requestu pod novym sid');
    PWE::TestEnv::finish($E);
}

# =====================================================================================================
# D. souborove session (user-5, user-6, user-9, vykon)
# =====================================================================================================
umask(022);
remove_tree("${APP}ramdisk/opts");

# D1: navstevnik bez stavu nezanecha soubor
{
    PWE::TestEnv::request($E);
    my $sid = $U->getSid();
    PWE::TestEnv::finish($E);
    ok(!-e optfile($sid), 'regrese user-5: request bez cookie a bez stavu nezalozi soubor session');
    PWE::TestEnv::request($E, sid => $sid);
    is($U->getSid(), $sid, 'sid bez souboru zustava platne');
    PWE::TestEnv::finish($E);
    is(optcount(), 0, 'adresar session je prazdny');
}

# D2: soubor vznikne az se stavem; beze zmeny se neprepisuje
{
    my $sid = new_session('k', 'v');
    ok(-f optfile($sid), 'session se stavem: soubor zapsan');
    my $old = time() - 600;
    utime($old, $old, optfile($sid));
    PWE::TestEnv::request($E, sid => $sid, page => 'tPage', func => 'form', params => {x => ['1']});
    is($U->getOpts('k'), 'v', 'stav nacten');
    PWE::TestEnv::finish($E);
    is((stat(optfile($sid)))[9], $old, 'vykon: request beze zmeny stavu soubor neprepise');

    # zmena jazyka = zmena stavu
    PWE::TestEnv::request($E, sid => $sid);
    $U->setLanguage('EN');
    PWE::TestEnv::finish($E);
    isnt((stat(optfile($sid)))[9], $old, 'zmena jazyka soubor prepise');
    PWE::TestEnv::request($E, sid => $sid);
    is($U->getValue('language'), 'EN', 'jazyk je perzistentni');
    PWE::TestEnv::finish($E);

    # zmena struktury vracene getOpts (bez setOpts) se take ulozi - tak se chovaly weby doposud
    PWE::TestEnv::request($E, sid => $sid);
    $U->setOpts([1], 'list');
    PWE::TestEnv::finish($E);
    PWE::TestEnv::request($E, sid => $sid);
    push(@{$U->getOpts('list')}, 2);
    PWE::TestEnv::finish($E);
    PWE::TestEnv::request($E, sid => $sid);
    is_deeply($U->getOpts('list'), [1, 2], 'zmena dat vracenych getOpts() se ulozi i bez setOpts()');
    PWE::TestEnv::finish($E);

    # samotny jazyk (bez opts) je take stav
    PWE::TestEnv::request($E);
    my $s2 = $U->getSid();
    $U->setLanguage('EN');
    PWE::TestEnv::finish($E);
    ok(-f optfile($s2), 'nevychozi jazyk = stav, soubor zapsan');
}

# D3: parametry requestu ani hlavicky se na disk nepisou; prava souboru
my $secret_sid;
{
    PWE::TestEnv::request($E,
        params => {login => ['a'], password => ['TopSecret1']},
        env    => {HTTP_COOKIE => 'x=SECRETCOOKIE', HTTP_AUTHORIZATION => 'Basic c2VjcmV0'});
    my $sid = $secret_sid = $U->getSid();
    $U->setOpts('keep', 'k');
    PWE::TestEnv::finish($E);
    my $raw = slurp(optfile($sid));
    ok(length($raw), 'soubor session existuje');
    unlike($raw, qr/TopSecret1/,   'regrese user-9: heslo z parametru requestu neni v souboru session');
    unlike($raw, qr/SECRETCOOKIE/, '... ani hlavicka Cookie');
    unlike($raw, qr/c2VjcmV0/,     '... ani hlavicka Authorization');
    my $d = eval { Storable::retrieve(optfile($sid)) } || {};
    ok(!exists($d->{'lastenv'}),        'lastenv se neuklada');
    ok(!exists($d->{'lastparameters'}), 'lastparameters se neukladaji');
    is_deeply($d->{'options'}->{'k'}, ['keep'], 'options se ukladaji');
    is(mode(optfile($sid)), '0600', 'soubor session ma prava 0600');
    is(mode("${APP}ramdisk/opts/" . substr($sid, 0, 3)), '0700', 'adresar session ma prava 0700');

    PWE::TestEnv::request($E, sid => $sid);
    is($U->getLastParam('password', 0, 'd'), 'd', 'getLastParam bez opts_save_last vraci default');
    ok(!$U->existLastParams(), 'existLastParams = 0');
    is($U->getOpts('k'), 'keep', 'opts nactene');
    PWE::TestEnv::finish($E);

    my $um = umask(0);
    remove_tree("${APP}ramdisk/opts");
    my $s0 = new_session();
    is(mode(optfile($s0)), '0600', 'umask 0: soubor session ma stale 0600');
    is(mode("${APP}ramdisk/opts/" . substr($s0, 0, 3)), '0700', 'umask 0: adresar session ma stale 0700');
    is(umask(), 0, 'umask procesu se nezmenil');
    umask($um);
}

# D4: pwe.opts_save_last = 1 vraci data predchoziho requestu, citlive hodnoty ale ne
{
    local $C->{'pwe'}->{'opts_save_last'} = 1;
    PWE::TestEnv::request($E, page => 'tPage', func => 'form',
        params => {a => ['1', 'X'], password => ['TopSecret1'], csrf_token => ['TOKENVALUE']},
        env    => {HTTP_COOKIE => 'x=SECRETCOOKIE', HTTP_AUTHORIZATION => 'Basic c2VjcmV0', PWE_CONF_db1_password => 'DBHESLO'});
    my $sid = $U->getSid();
    PWE::TestEnv::finish($E);
    ok(-f optfile($sid), 'opts_save_last: soubor se pise i bez opts (puvodni chovani)');
    unlike(slurp(optfile($sid)), qr/TopSecret1|SECRETCOOKIE|c2VjcmV0|TOKENVALUE|DBHESLO/, 'opts_save_last: hesla, tokeny, cookie a PWE_CONF_* se neukladaji');
    PWE::TestEnv::request($E, sid => $sid);
    is($U->getLastParam('a', 1), 'X', 'opts_save_last: getLastParam');
    ok($U->existLastParam('a'),   'opts_save_last: existLastParam');
    ok($U->existLastParams(),     'opts_save_last: existLastParams');
    ok(!$U->existLastParam('password'),   'opts_save_last: heslo mezi poslednimi parametry neni');
    ok(!$U->existLastParam('csrf_token'), 'opts_save_last: token mezi poslednimi parametry neni');
    is($U->getValue('lastpage'), 'tPage', 'opts_save_last: lastpage');
    is($U->getValue('lastfunc'), 'form',  'opts_save_last: lastfunc');
    is($U->getLastEnv('REMOTE_ADDR'), '10.0.0.1', 'opts_save_last: getLastEnv');
    is($U->getLastEnv('HTTP_COOKIE', 'd'), 'd', 'opts_save_last: cookie v lastenv neni');
    PWE::TestEnv::finish($E);
}

# D5: expirace (pwe.expire_opts_time, hodiny) a obnoveni casu aktivni session
{
    my $sid = new_session('logged', 1);
    my $old = time() - 49 * 3600;
    utime($old, $old, optfile($sid));
    PWE::TestEnv::request($E, sid => $sid);
    ok(!$U->existOpts('logged'), 'regrese user-6: session starsi nez pwe.expire_opts_time se nenacte');
    ok(!-e optfile($sid), '... a jeji soubor je smazan');
    PWE::TestEnv::finish($E);
    ok(!-e optfile($sid), '... a po requestu bez stavu nevznikne znovu');

    {
        local $C->{'pwe'}->{'expire_opts_time'} = 0;
        my $s2 = new_session('logged', 1);
        utime($old, $old, optfile($s2));
        PWE::TestEnv::request($E, sid => $s2);
        is($U->getOpts('logged'), 1, 'expire_opts_time = 0: session neexpiruje');
        PWE::TestEnv::finish($E);
        ok(-f optfile($s2), '... a soubor zustava');
    }

    # aktivni session: cas souboru se obnovuje, i kdyz se stav nemeni (jinak by expirovala pri pouzivani)
    my $s3  = new_session('logged', 1);
    my $mid = time() - 10 * 3600;
    utime($mid, $mid, optfile($s3));
    PWE::TestEnv::request($E, sid => $s3);
    PWE::TestEnv::finish($E);
    ok((stat(optfile($s3)))[9] > time() - 300, 'aktivni session: cas souboru obnoven bez prepisu obsahu');
}

# D6: uklid expirovanych souboru (pwe.opts_cleanup_every)
{
    local $C->{'pwe'}->{'opts_cleanup_every'} = 1;
    my $dir = "${APP}ramdisk/opts/C0A/";
    remove_tree($dir);
    make_path($dir);
    my $old = time() - 49 * 3600;
    my @stale = map { $dir . 'C0A' . ($_ x 31) . '.bin' } (1 .. 3);
    my $fresh = $dir . 'C0A' . ('F' x 31) . '.bin';
    my $tmp   = $dir . 'C0A' . ('E' x 31) . '.bin.123.tmp';
    my $other = $dir . 'README.txt';
    foreach my $f (@stale, $fresh, $tmp, $other) { Storable::store({'options' => {'k' => ['v']}}, $f); }
    utime($old, $old, @stale, $tmp, $other);

    my $own = 'C0A' . ('0' x 31);
    PWE::TestEnv::request($E, sid => $own);
    $U->setOpts('x', 'k');
    PWE::TestEnv::finish($E);
    is(scalar(grep { -e $_ } @stale), 0, 'uklid: expirovane soubory session smazany');
    ok(!-e $tmp, 'uklid: stary docasny soubor smazan');
    ok(-f $fresh, 'uklid: cerstvy soubor zustal');
    ok(-f $other, 'uklid: cizi soubor (jina pripona) zustal');
    ok(-f optfile($own), 'uklid: vlastni soubor session zapsan');

    local $C->{'pwe'}->{'expire_opts_time'} = 0;
    foreach my $f (@stale) { Storable::store({'options' => {'k' => ['v']}}, $f); }
    utime($old, $old, @stale);
    unlink(optfile($own));
    PWE::TestEnv::request($E, sid => $own);
    $U->setOpts('x', 'k');
    PWE::TestEnv::finish($E);
    is(scalar(grep { -e $_ } @stale), 3, 'expire_opts_time = 0: uklid nic nemaze');
    remove_tree($dir);
}

# D7: regenerateSid - stary soubor zmizi, stav se prenese (user-6)
my $sidB;
{
    my $a = new_session('logged', 1);
    ok(-f optfile($a), 'session A zalozena');
    PWE::TestEnv::request($E, sid => $a);
    my $b = $sidB = $U->regenerateSid();
    PWE::TestEnv::finish($E);
    ok(-f optfile($b),  'regenerateSid: stav ulozen pod novym sid');
    ok(!-e optfile($a), 'regrese user-6: soubor stareho sid po regenerateSid() smazan');
    PWE::TestEnv::request($E, sid => $a);
    ok(!$U->existOpts('logged'), '... stare sid uz neni prihlasene');
    PWE::TestEnv::finish($E);
    PWE::TestEnv::request($E, sid => $b);
    is($U->getOpts('logged'), 1, '... nove sid stav ma');
    PWE::TestEnv::finish($E);

    # regenerace bez stavu nenecha nic pod starym ani novym sid
    PWE::TestEnv::request($E, sid => $b);
    $U->delOpts('logged');
    my $c = $U->regenerateSid();
    PWE::TestEnv::finish($E);
    ok(!-e optfile($b), 'odhlaseni regeneraci: soubor stareho sid smazan');
    PWE::TestEnv::request($E, sid => $b);
    ok(!$U->existOpts('logged'), '... stare sid neni prihlasene');
    PWE::TestEnv::finish($E);
}

# D8: destroySession
SKIP: {
    skip('destroySession neni implementovan', 9) unless ($U->can('destroySession'));
    my $d = new_session('logged', 1);
    PWE::TestEnv::request($E, sid => $d);
    $U->setLanguage('EN');
    my $n = $U->destroySession();
    isnt($n, $d, 'destroySession vraci nove sid');
    like($n, $SID, '... ve spravnem tvaru');
    is($U->getSid(), $n, '... a getSid ho vraci (posle se v Set-Cookie)');
    ok(!$U->existOpts('logged'), 'destroySession: opts vymazany');
    is($U->getValue('language'), 'CZE', 'destroySession: jazyk zpet na vychozi');
    PWE::TestEnv::finish($E);
    ok(!-e optfile($d), 'destroySession: soubor session smazan');
    ok(!-e optfile($n), 'destroySession: pro nove sid bez stavu soubor nevznikl');
    PWE::TestEnv::request($E, sid => $d);
    ok(!$U->existOpts('logged'), 'destroySession: stare sid uz zadny stav nema');
    PWE::TestEnv::finish($E);

    # stav nastaveny po destroySession patri nove session
    my $d2 = new_session('logged', 1);
    PWE::TestEnv::request($E, sid => $d2);
    my $n2 = $U->destroySession();
    $U->setOpts('bye', 'flash');
    PWE::TestEnv::finish($E);
    PWE::TestEnv::request($E, sid => $n2);
    is($U->getOpts('flash'), 'bye', 'stav nastaveny po destroySession() se ulozi pod nove sid');
    PWE::TestEnv::finish($E);
}

# D9: soubezne zrusena session se koncem jineho requestu neobnovi
{
    my $sid = new_session('logged', 1);
    PWE::TestEnv::request($E, sid => $sid);
    $U->setOpts('changed', 'k');
    unlink(optfile($sid));    # mezitim ji jiny request zrusil (destroySession / regenerateSid)
    PWE::TestEnv::finish($E);
    ok(!-e optfile($sid), 'session zrusena soubeznym requestem se pri flush neobnovi');
}

# D10: chyba pri zapisu session neshodi request (flush vzdy vynuluje stav)
{
    open(my $fh, '>', "${APP}ramdisk/blocker") or die $!;
    close($fh);
    my ($ok, $err);
    {
        local $C->{'pwe'}->{'opts_dir'} = 'ramdisk/blocker/';
        PWE::TestEnv::request($E);
        $U->setOpts('v', 'k');
        $ok  = eval { PWE::TestEnv::finish($E); 1 };
        $err = $@;
    }
    ok($ok, 'flush: nezapsatelny adresar session neshodi proces') or diag($err);
    ok(!defined($U->getSid()), '... a stav requestu je vynulovan');
    $U->flush() if (defined($U->getSid()));
    unlink("${APP}ramdisk/blocker");
}

# D11: save_opt_to = db soubor nenacita; parametr opt nezapne session vypnute v konfiguraci (user-4)
{
    my $sid = new_session('k', 'v');
    {
        local $C->{'pwe'}->{'save_opt_to'} = 'db';
        PWE::TestEnv::request($E, sid => $sid);
        ok(!$U->existOpts('k'), 'save_opt_to = db: stary soubor session se nenacita');
        PWE::TestEnv::finish($E);
    }
    {
        local $C->{'pwe'}->{'enable_opt'} = 0;
        PWE::TestEnv::request($E, sid => $sid, opt => 1);
        ok(!$U->existOpts('k'), 'regrese user-4: opt=1 z requestu nenacte session pri pwe.enable_opt = 0');
        $U->setOpts('z', 'z');
        PWE::TestEnv::finish($E);
        PWE::TestEnv::request($E, opt => 1);
        my $s2 = $U->getSid();
        $U->setOpts('z', 'z');
        PWE::TestEnv::finish($E);
        ok(!-e optfile($s2), '... a nezalozi soubor session');
    }
    PWE::TestEnv::request($E, sid => $sid);
    ok(!$U->existOpts('z'), '... a nic neulozi do existujici session');
    is($U->getOpts('k'), 'v', 'puvodni stav session zustal');
    PWE::TestEnv::finish($E);
    PWE::TestEnv::request($E, sid => $sid, opt => 0);
    ok(!$U->existOpts('k'), 'opt=0 session pro request vypina (beze zmeny)');
    PWE::TestEnv::finish($E);
}

# D12: nacteni souboru - neplatny jazyk a neplatne typy se ignoruji; stary format se precisti
{
    my $sx = 'C0' . ('D' x 32);
    make_path("${APP}ramdisk/opts/C0D");
    Storable::store({'language' => 'DE', 'options' => {'k' => ['v']}, 'lastparameters' => 'bogus', 'lastenv' => 'bogus'}, optfile($sx));
    PWE::TestEnv::request($E, sid => $sx);
    is($U->getValue('language'), 'CZE', 'jazyk, ktery neni v http.languages, se ze souboru neprevezme');
    is($U->getOpts('k'), 'v', 'opts ze souboru nacteny');
    ok(eval { !$U->existLastParam('x') }, 'neplatny typ lastparameters neshodi request') or diag($@);
    eval { PWE::TestEnv::finish($E); 1 } or do { $U->{'lastparameters'} = {}; $U->{'lastenv'} = {}; $U->flush(); };

    Storable::store({'options' => 'bogus'}, optfile($sx));
    PWE::TestEnv::request($E, sid => $sx);
    ok(eval { !$U->existOpts('k') }, 'neplatny typ options se ignoruje') or diag($@);
    ok(eval { $U->setOpts(1, 'k'); PWE::TestEnv::finish($E); 1 }, '... a request skonci v poradku') or do { $U->{'options'} = {}; $U->flush(); };

    my $sy = 'C0' . ('E' x 32);
    make_path("${APP}ramdisk/opts/C0E");
    Storable::store({
        'language' => 'CZE', 'lastpage' => 'x', 'lastfunc' => 'y', 'options' => {'k' => ['v']},
        'lastenv' => {'HTTP_COOKIE' => 'x=SECRETCOOKIE'}, 'lastparameters' => {'password' => ['TopSecret1']},
    }, optfile($sy));
    PWE::TestEnv::request($E, sid => $sy);
    PWE::TestEnv::finish($E);
    unlike(slurp(optfile($sy)), qr/TopSecret1|SECRETCOOKIE/, 'soubor ve starem formatu se pri prvnim requestu precisti (bez hesel a cookie)');
    is_deeply((eval { Storable::retrieve(optfile($sy)) } || {})->{'options'}, {'k' => ['v']}, '... opts v nem zustavaji');
}

# =====================================================================================================
# E. opts: klic pouzity s podklicem i bez nej uz neshodi stranku
# =====================================================================================================
{
    PWE::TestEnv::request($E);
    $U->setOpts([1], 'eshop', 'basket');
    my $r = eval { $U->getOpts('eshop', undef, 'DEF') };
    ok(!$@, 'getOpts bez podklice nad klicem s podklici nespadne') or diag($@);
    is($r, 'DEF', '... a vraci default');
    $U->setOpts('x', 'flat');
    $r = eval { $U->getOpts('flat', 'sub', 'DEF') };
    ok(!$@, 'getOpts s podklicem nad klicem bez podklicu nespadne') or diag($@);
    is($r, 'DEF', '... a vraci default');
    ok(!$U->existOpts('flat', 'sub'), 'existOpts(klic bez podklicu, podklic) = neexistuje');
    $U->delOpts('nokey', 'sub');
    ok(!$U->existOpts('nokey'), 'delOpts s podklicem nezalozi prazdny klic');
    my $ok = eval { $U->setOpts('a', 'k9', 0); $U->setOpts('b', 'k9', 1); 1 };
    ok($ok, 'podklic 0 je podklic (ne cely klic)') or diag($@);
    is(eval { $U->getOpts('k9', 0) }, 'a', 'getOpts s podklicem 0');
    is(eval { $U->getOpts('k9', 1) }, 'b', 'getOpts s podklicem 1');
    ok($U->existOpts('k9', 0), 'existOpts s podklicem 0');
    $U->delOpts('k9', 0);
    ok(!$U->existOpts('k9', 0), 'delOpts s podklicem 0');
    ok($U->existOpts('k9', 1), '... ostatni podklice zustaly');
    $U->setOpts('m', 'messenger');
    is($U->getMessenger(), 'm', 'messenger funguje dal');
    PWE::TestEnv::finish($E);
}

# isdefinedParam: samotny novy radek neni prazdna hodnota (vzor s $ ho bral jako prazdny retezec)
{
    PWE::TestEnv::request($E, params => {nl => ["\n"], empty => [''], undef => [undef]});
    ok($U->isdefinedParam('nl'), 'isdefinedParam: hodnota "\n" neni prazdna');
    ok(!$U->isdefinedParam('empty'), 'isdefinedParam: prazdny retezec');
    ok(!eval { $U->isdefinedParam('undef') }, 'isdefinedParam: undef');
    PWE::TestEnv::finish($E);
}

# =====================================================================================================
# F. upload (user-7)
# =====================================================================================================
my $UPDIR = "${APP}ramdisk/upload/";

# postavi multipart request se soubory ([pole, jmeno od klienta, obsah], ...) a zacne request
sub upload_request {
    my (@files) = @_;
    my $boundary = 'PWETESTBOUNDARY';
    my $body = '';
    foreach my $f (@files) {
        $body .= "--$boundary\r\nContent-Disposition: form-data; name=\"$f->[0]\"; filename=\"$f->[1]\"\r\nContent-Type: application/octet-stream\r\n\r\n$f->[2]\r\n";
    }
    $body .= "--$boundary--\r\n";
    local %ENV = (%ENV, 'REQUEST_METHOD' => 'POST', 'CONTENT_TYPE' => "multipart/form-data; boundary=$boundary", 'CONTENT_LENGTH' => length($body));
    local *STDIN;
    open(STDIN, '<', \$body) or return undef;
    binmode(STDIN);
    CGI::initialize_globals();
    my $cgi = CGI->new();
    $U->newRequest('tPage', 'form', undef, 1, {REMOTE_ADDR => '1.1.1.1', REQUEST_METHOD => 'POST'}, $cgi);
    my %seen;
    foreach my $f (@files) {
        next if ($seen{$f->[0]}++);
        $U->setParameter($f->[0], [$cgi->multi_param($f->[0])]);
    }
    return $cgi;
}

sub updir_list {
    opendir(my $dh, $UPDIR) or return ();
    my @l = sort grep { !/^\.\.?$/ } readdir($dh);
    closedir($dh);
    return @l;
}

# nahraje jeden soubor a vrati ($error, \@names)
sub upload_one {
    my ($name, $content, $rewrite, $opts) = @_;
    upload_request(['f', $name, $content]) or return ('no-cgi', []);
    my ($err, @names) = (defined($opts) ? $U->saveUploadFile('f', $APP, 'ramdisk/upload/', $rewrite, $opts) : $U->saveUploadFile('f', $APP, 'ramdisk/upload/', $rewrite));
    $U->flush();
    return ($err, \@names);
}

SKIP: {
    require CGI;
    my $probe = upload_request(['f', 'probe.txt', 'x']);
    my $pfh   = ($probe ? $probe->param('f') : undef);
    $U->flush();
    skip('CGI.pm multipart parsovani v tomto prostredi nefunguje', 67) unless (defined($pfh) and ref($pfh));

    # --- vychozi chovani bez 5. argumentu ---
    remove_tree($UPDIR);
    my ($err, $names) = upload_one('.htaccess', 'AddHandler cgi-script .txt', 1);
    is($err, 'error_file_type', 'regrese user-7: soubor zacinajici teckou je odmitnut');
    is_deeply($names, [], '... nic neni hlaseno jako ulozene');
    is_deeply([updir_list()], [], '... a nic se nezapsalo');

    ($err, $names) = upload_one('...', 'x', 1);
    ok(defined($err), 'jmeno jen z tecek je odmitnuto');
    is_deeply([updir_list()], [], '... a nic se nezapsalo');

    foreach my $bad ('shell.php', 'x.cgi', 'x.pl', 'x.php.jpg', 'X.PHP') {
        ($err, $names) = upload_one($bad, '<?php ?>', 1);
        is($err, 'error_file_type', "spustitelna pripona je odmitnuta: $bad");
    }
    is_deeply([updir_list()], [], 'zadny z odmitnutych souboru se nezapsal');

    ($err, $names) = upload_one('a b<img src=x onerror=alert(1)>.png', 'PNG', 1);
    ok(!defined($err), 'jmeno s HTML znaky: ulozeno bez chyby') or diag($err);
    is(scalar(@{$names}), 1, '... jeden soubor');
    like($names->[0], qr/\A[A-Za-z0-9._-]+\.png\z/, "... pod ocistenym jmenem ($names->[0])");
    is(scalar(grep { /[<>\s"'=()]/ } updir_list()), 0, 'regrese user-7: v adresari neni jmeno s HTML znaky ani mezerou');
    ok(-f $UPDIR . $names->[0], 'vraceny nazev odpovida souboru na disku');

    remove_tree($UPDIR);
    ($err, $names) = upload_one('C:\\fakepath\\x.png', 'PNG', 1);
    is_deeply($names, ['x.png'], 'cesta ve stylu Windows se orizne na jmeno souboru');

    ($err, $names) = upload_one('../../evil.txt', 'hello', 1);
    is_deeply($names, ['evil.txt'], 'cesta s ../ se orizne na jmeno souboru');
    ok(-f "${UPDIR}evil.txt" && !-e "${APP}evil.txt", '... a soubor neskoncil mimo cilovy adresar');

    ($err, $names) = upload_one("P\xc5\x99\xc3\xadloha \xc4\x8d. 1.pdf", 'PDF', 1);
    is_deeply($names, ['Priloha_c._1.pdf'], 'diakritika se prevede na ASCII, mezery na podtrzitko');

    # prepis vypnuty: existujici soubor zustane, nic se nehlasi jako ulozene
    remove_tree($UPDIR);
    ($err, $names) = upload_one('doc.txt', 'prvni', 0);
    ok(!defined($err), 'novy soubor bez prepisu ulozen');
    ($err, $names) = upload_one('doc.txt', 'druhy', 0);
    is($err, 'error_file_is_exist', 'existujici soubor a rewrite = 0 -> chyba');
    is_deeply($names, [], '... neulozeny soubor neni v seznamu ulozenych');
    is(slurp("${UPDIR}doc.txt"), 'prvni', '... a puvodni obsah zustal');
    ($err, $names) = upload_one('doc.txt', 'treti', 1);
    is(slurp("${UPDIR}doc.txt"), 'treti', 'rewrite = 1 soubor prepise');

    # vice souboru: chyba u jednoho = nezapise se zadny
    remove_tree($UPDIR);
    make_path($UPDIR);
    open(my $bf, '>', "${UPDIR}b.txt") or die $!;
    print $bf 'stary';
    close($bf);
    upload_request(['f', 'a.txt', 'A'], ['f', 'b.txt', 'B']);
    my ($merr, @mnames) = $U->saveUploadFile('f', $APP, 'ramdisk/upload/', 0);
    $U->flush();
    is($merr, 'error_file_is_exist', 'vice souboru, jeden existuje -> chyba');
    is_deeply(\@mnames, [], '... zadny soubor neni hlasen jako ulozeny');
    ok(!-e "${UPDIR}a.txt", '... a prvni soubor nezustal na disku');
    is(slurp("${UPDIR}b.txt"), 'stary', '... existujici soubor je nedotceny');

    remove_tree($UPDIR);
    upload_request(['f', 'a.txt', 'A'], ['f', 'b.txt', 'B']);
    ($merr, @mnames) = $U->saveUploadFile('f', $APP, 'ramdisk/upload/', 0);
    $U->flush();
    ok(!defined($merr), 'vice souboru bez chyby');
    is_deeply([sort @mnames], ['a.txt', 'b.txt'], '... oba v seznamu');
    is(slurp("${UPDIR}b.txt"), 'B', '... obsah druheho souboru');

    # textova hodnota misto souboru neni uspech
    PWE::TestEnv::request($E, params => {f => ['photo.png']});
    my ($terr, @tnames) = $U->saveUploadFile('f', $APP, 'ramdisk/upload/', 1);
    is($terr, 'error_parameter_is_empty', 'textova hodnota v poli pro soubor -> error_parameter_is_empty');
    PWE::TestEnv::finish($E);

    # adresar se zalozi rekurzivne
    remove_tree($UPDIR);
    upload_request(['f', 'deep.txt', 'D']);
    my ($derr, @dnames) = $U->saveUploadFile('f', $APP, 'ramdisk/upload/a/b/', 1);
    $U->flush();
    ok(!defined($derr) && -f "${UPDIR}a/b/deep.txt", 'cilovy adresar se zalozi rekurzivne');

    # --- 5. argument: ext, max_size, max_files, rename ---
    remove_tree($UPDIR);
    ($err, $names) = upload_one('note.txt', 'x', 1, {ext => ['png', 'jpg']});
    is($err, 'error_file_type', 'ext: pripona mimo seznam -> error_file_type');
    ($err, $names) = upload_one('noext', 'x', 1, {ext => ['png']});
    is($err, 'error_file_type', 'ext: soubor bez pripony -> error_file_type');
    is_deeply([updir_list()], [], '... nic se nezapsalo');
    ($err, $names) = upload_one('Foto.PNG', 'x', 1, {ext => ['.png']});
    ok(!defined($err), 'ext: velikost pismen a tecka v seznamu nehraji roli') or diag($err);
    ($err, $names) = upload_one('page.html', '<b>x</b>', 1, {ext => ['html']});
    ok(!defined($err), 'ext: vyslovne povolena pripona html projde') or diag($err);
    ($err, $names) = upload_one('x.php.png', 'x', 1, {ext => ['png']});
    is($err, 'error_file_type', 'ext: spustitelna pripona uprostred jmena je odmitnuta i s povolenou koncovkou');

    # --- chyba navstevnika neni chyba aplikace: v logu ma uroven z log.validation_level, ne [E] ---
    {
        my $logf  = "${APP}ramdisk/security.log";
        my $lines = sub { my $from = shift; return [grep { /SaveUploadFile/ } split(/\n/, substr(slurp($logf), $from))]; };
        my $from  = length(slurp($logf));
        remove_tree($UPDIR);
        upload_one('skript.php', 'x', 1);
        upload_one('big.txt', 'x' x 2000, 1, {max_size => 1000});
        upload_one('obr.gif', 'x', 1, {ext => ['jpg']});
        upload_request(['f', 'a.txt', 'A'], ['f', 'b.txt', 'B']);
        $U->saveUploadFile('f', $APP, 'ramdisk/upload/', 1, {max_files => 1});
        $U->flush();
        upload_one('dup.txt', 'x', 1);
        upload_one('dup.txt', 'x', 0);
        my $l = $lines->($from);
        is(scalar(grep { /\[W\]/ and /not allowed|too big|max_files|file exists/ } @{$l}), 5, 'upload: nepovoleny typ, velikost, pocet a existujici nazev jsou v logu jako varovani') or diag(join("\n", @{$l}));
        is(scalar(grep { /\[E\]/ } @{$l}), 0, 'upload: chyba navstevnika neni v logu jako [E]') or diag(join("\n", grep { /\[E\]/ } @{$l}));
        like(join("\n", @{$l}), qr/\[W\] Libs::User:\d+ :: SaveUploadFile, file name or type is not allowed/, 'upload: zaznam nese misto v Libs::User, kde chyba vznikla');

        $from = length(slurp($logf));
        PWE::TestEnv::request($E, env => {REQUEST_METHOD => 'POST'});
        my ($eerr) = $U->saveUploadFile('f', $APP, 'ramdisk/upload/', 1);
        PWE::TestEnv::finish($E);
        is($eerr, 'error_parameter_is_empty', 'upload: pole bez souboru -> error_parameter_is_empty');
        $l = $lines->($from);
        like(join("\n", @{$l}), qr/\[I\] Libs::User:\d+ :: SaveUploadFile, parameter:f is empty/, 'upload: pole bez souboru (nepovinny soubor) je v logu jen jako informace') or diag(join("\n", @{$l}));
        is(scalar(grep { /\[[EW]\]/ } @{$l}), 0, 'upload: pole bez souboru neni chyba ani varovani');

        {
            local $E->{'CONF'}->{'log'}->{'validation_level'} = 'error';
            $from = length(slurp($logf));
            upload_one('skript.php', 'x', 1);
            like(join("\n", @{$lines->($from)}), qr/\[E\] Libs::User:\d+ :: SaveUploadFile, file name or type is not allowed/, 'upload: log.validation_level = error vraci uroven [E]');
        }
        remove_tree($UPDIR);
    }

    remove_tree($UPDIR);
    ($err, $names) = upload_one('big.txt', 'x' x 2000, 1, {max_size => 1000});
    is($err, 'error_file_size', 'max_size: vetsi soubor -> error_file_size');
    is_deeply([updir_list()], [], '... nic se nezapsalo');
    ($err, $names) = upload_one('ok.txt', 'x' x 1000, 1, {max_size => 1000});
    ok(!defined($err), 'max_size: soubor presne na limitu projde') or diag($err);

    remove_tree($UPDIR);
    upload_request(['f', 'a.txt', 'A'], ['f', 'b.txt', 'B'], ['f', 'c.txt', 'C']);
    ($merr, @mnames) = $U->saveUploadFile('f', $APP, 'ramdisk/upload/', 1, {max_files => 2});
    $U->flush();
    is($merr, 'error_file_count', 'max_files: vice souboru -> error_file_count');
    is_deeply([updir_list()], [], '... nic se nezapsalo');

    ($err, $names) = upload_one('Moje Fotka.PNG', 'x', 0, {rename => 'random'});
    ok(!defined($err), 'rename random: bez chyby') or diag($err);
    like($names->[0], qr/\A[0-9a-f]{32}\.png\z/, 'rename random: nahodny nazev + puvodni pripona malymi pismeny');
    ok(-f $UPDIR . $names->[0], '... soubor existuje');
    ($err, $names) = upload_one('Moje Fotka.PNG', 'x', 0, {rename => 'slug'});
    is_deeply($names, ['Moje_Fotka.PNG'], 'rename slug = ocistene jmeno od klienta');
    my @seen;
    ($err, $names) = upload_one('orig.jpg', 'x', 1, {rename => sub { @seen = @_; return "u7/../../$_[1]<b>.jpg"; }});
    is($seen[0], 'orig.jpg', 'rename sub: dostane ocistene jmeno');
    is($seen[1], 'jpg', '... a priponu');
    like($names->[0], qr/\A[A-Za-z0-9._-]+\.jpg\z/, 'rename sub: vysledek se znovu ocisti');
    is(scalar(grep { !-f $UPDIR . $_ } updir_list()), 0, '... a zustane v cilovem adresari');
    ok(!-e "${APP}ramdisk/jpg_b_.jpg" && !-e "${APP}jpg_b_.jpg", '... nic mimo nej');
    ($err, $names) = upload_one('orig.jpg', 'x', 1, {rename => sub { return '.htaccess'; }});
    is($err, 'error_file_type', 'rename sub nesmi vyrobit soubor zacinajici teckou');

    # --- konfigurace: seznam zakazanych pripon ---
    {
        local $C->{'pwe'}->{'upload_deny_ext'} = ['html', 'htm', 'svg', 'js'];
        ($err, $names) = upload_one('evil.html', '<script>alert(1)</script>', 1);
        is($err, 'error_file_type', 'pwe.upload_deny_ext: zakazana pripona html odmitnuta');
        ($err, $names) = upload_one('x.SVG', '<svg/>', 1);
        is($err, 'error_file_type', 'pwe.upload_deny_ext: bez ohledu na velikost pismen');
        ($err, $names) = upload_one('logo.svg', '<svg/>', 1, {ext => ['svg']});
        ok(!defined($err), 'pwe.upload_deny_ext: vyslovne povoleni volbou ext ma prednost') or diag($err);
    }
    remove_tree($UPDIR);
}

# =====================================================================================================
# G. Services::Session a Services::UserAccount nad mock entitou
# =====================================================================================================
{
    package MockDAO26;
    our $AUTOLOAD;
    my @COLS = qw(sid useragent ipaddres lang messenger expire admin updated created);
    sub new { my ($c, $store) = @_; return bless {store => $store, data => {(map { $_ => undef } @COLS), lang => 'CZE', admin => 'f'}, changes => {}, pk => undef, err => 0}, $c; }
    sub load { my ($s, $row) = @_; $s->{'data'} = {%{$s->{'data'}}, %{$row}}; $s->{'pk'} = $row->{'sid'}; }
    sub getMirroredData { return {%{$_[0]->{'data'}}}; }
    sub getChangeList   { return [sort keys %{$_[0]->{'changes'}}]; }
    sub getPrimaryValue { return $_[0]->{'pk'}; }
    sub getTableName    { return 'session'; }
    sub error           { return $_[0]->{'err'}; }
    sub logit           { }
    sub commit          { $_[0]->{'changes'} = {}; }
    # jako DAO::rollback: objekt se vrati do vychoziho stavu
    sub rollback { my $s = shift; $s->{'changes'} = {}; $s->{'err'} = 0; $s->{'pk'} = undef; $s->{'data'} = {(map { $_ => undef } @COLS), lang => 'CZE', admin => 'f'}; }
    sub flush {
        my $s = shift;
        return unless (%{$s->{'changes'}});
        return if ($s->{'err'});
        if (defined($s->{'pk'})) {
            push(@{$s->{'store'}->{'sql'}}, "UPDATE $s->{'pk'}");
        } else {
            # druhy INSERT stejneho sid = poruseni primarniho klice
            if (exists($s->{'store'}->{'rows'}->{$s->{'data'}->{'sid'}})) { $s->{'err'} = 1; return; }
            $s->{'pk'} = $s->{'data'}->{'sid'};
            push(@{$s->{'store'}->{'sql'}}, "INSERT $s->{'pk'}");
        }
        $s->{'store'}->{'rows'}->{$s->{'pk'}} = {%{$s->{'data'}}};
    }
    sub DELETE_ROW {
        my $s = shift;
        push(@{$s->{'store'}->{'sql'}}, "DELETE_ROW " . (defined($s->{'pk'}) ? $s->{'pk'} : 'undef'));
        if ($s->{'store'}->{'delete_fails'}) { $s->{'err'} = 1; return; }
        delete $s->{'store'}->{'rows'}->{$s->{'pk'}} if (defined($s->{'pk'}));
    }
    sub delete { my ($s, $stmt, $bind) = @_; push(@{$s->{'store'}->{'sql'}}, "DELETE $stmt"); }
    sub DESTROY { }
    sub AUTOLOAD {
        my $self = shift;
        (my $n = $AUTOLOAD) =~ s/.*://;
        die "unknown column $n" unless (grep { $_ eq $n } @COLS);
        if (@_) {
            my $v = shift;
            $self->{'store'}->{'setters'}++;
            # jako DAO::CheckValue: delsi hodnota nez sloupec a magicke retezce DAO = chyba objektu
            if (defined($v) and (($n eq 'useragent' and length($v) > 256) or ($n eq 'ipaddres' and length($v) > 128) or $v =~ /\A(?:NULL|NOW\(\)|CURRENT_TIMESTAMP)\z/i)) {
                $self->{'err'} = 1;
                return undef;
            }
            my $old = $self->{'data'}->{$n};
            $self->{'changes'}->{$n} = 1 if ((defined($old) ? $old : '') ne (defined($v) ? $v : ''));
            $self->{'data'}->{$n} = $v;
        }
        return $self->{'data'}->{$n};
    }

    package MockEntities26;
    sub new { return bless {rows => {}, sql => [], selects => 0, created => 0, setters => 0, delete_fails => 0}, shift; }
    sub createEntityObject {
        my ($s, $name, $opts) = @_;
        $s->{'created'}++;
        my $dao = MockDAO26->new($s);
        if (ref($opts) eq 'HASH' and defined($opts->{'where'})) {
            $s->{'selects'}++;
            my $sid = $opts->{'conds'}->[0];
            $dao->load($s->{'rows'}->{$sid}) if (exists($s->{'rows'}->{$sid}));
        }
        return $dao;
    }
}

require Services::Session::Session;
require Services::UserAccount::UserAccount;
my ($W, $LOG, $V) = @{$E}{qw(WEB LOG VALIDATE)};
my %ROW = (useragent => 'ua', ipaddres => '1.1.1.1', lang => 'CZE', admin => 'f');
my $LIFE = 2 * 86400;    # http.cookie_expire_guest fixture = 2 dny

# G1: nove sid = zadny SELECT podle sid (radek existovat nemuze)
{
    my $EN = MockEntities26->new;
    my $S  = Services::Session::Session->new($C, $LOG, $V, undef, $EN, $U, $W);
    PWE::TestEnv::request($E);
    my $sid = $U->getSid();
    $S->newSession();
    ok(exists($EN->{'rows'}->{$sid}), 'nova session: radek zalozen');
    is($EN->{'selects'}, 0, 'vykon: pro sid vygenerovane v tomto requestu se nedela SELECT podle sid');
    # druhe volani v tomtez requestu uz radek najde (zadny druhy INSERT stejneho sid)
    $S->setValue('admin', 't');
    my $again = $S->newSession();
    is($again->{'sid'}, $sid, 'opakovane newSession() v requestu s novym sid nacte existujici radek');
    is(scalar(grep { /^INSERT/ } @{$EN->{'sql'}}), 1, '... a nezaklada ho podruhe');
    $S->flush();
    PWE::TestEnv::finish($E);
    $EN->{'selects'} = 0;

    PWE::TestEnv::request($E, sid => $sid);
    $S->newSession();
    is($EN->{'selects'}, 1, 'sid z cookie: jeden SELECT');
    $EN->{'setters'} = 0;
    $S->flush();
    is($EN->{'setters'}, 0, 'vykon: flush beze zmeny nevola zadny setter entity');
    PWE::TestEnv::finish($E);

    PWE::TestEnv::request($E, sid => $sid);
    $S->newSession();
    $S->setValue('lang', 'EN');
    $EN->{'setters'} = 0;
    $S->flush();
    is($EN->{'setters'}, 1, 'flush zapisuje jen zmenene hodnoty');
    is($EN->{'rows'}->{$sid}->{'lang'}, 'EN', '... a zmena je v radku');
    PWE::TestEnv::finish($E);

    # primy zapis do hashe vraceneho newSession() se ulozi take
    PWE::TestEnv::request($E, sid => $sid);
    my $h = $S->newSession();
    $h->{'messenger'} = '<p>x</p>';
    $S->flush();
    is($EN->{'rows'}->{$sid}->{'messenger'}, '<p>x</p>', 'zmena primo v hashi session se ulozi');
    PWE::TestEnv::finish($E);
}

# G2: dlouhy nebo "magicky" User-Agent session nerozbije
{
    my $EN = MockEntities26->new;
    my $S  = Services::Session::Session->new($C, $LOG, $V, undef, $EN, $U, $W);
    PWE::TestEnv::request($E, env => {HTTP_USER_AGENT => 'Mozilla/5.0 ' . ('x' x 400)});
    my $sid = $U->getSid();
    $S->newSession();
    ok(exists($EN->{'rows'}->{$sid}), 'regrese: User-Agent delsi nez sloupec - session se zalozi');
    ok(length($EN->{'rows'}->{$sid}->{'useragent'} || '') <= 255, '... s oriznutym User-Agent');
    like($EN->{'rows'}->{$sid}->{'useragent'} || '', qr/\AMozilla\/5\.0 x+\z/, '... zacatek hodnoty zachovan');
    $S->flush();
    PWE::TestEnv::finish($E);
    ok(length($EN->{'rows'}->{$sid}->{'useragent'} || '') <= 255, '... a flush ho nevrati v plne delce');

    PWE::TestEnv::request($E, env => {HTTP_USER_AGENT => 'NULL'});
    $sid = $U->getSid();
    $S->newSession();
    ok(exists($EN->{'rows'}->{$sid}), 'regrese: User-Agent "NULL" - session se zalozi');
    isnt($EN->{'rows'}->{$sid}->{'useragent'}, 'NULL', '... hodnota neni magicky retezec DAO');
    $S->flush();
    PWE::TestEnv::finish($E);

    PWE::TestEnv::request($E, env => {HTTP_USER_AGENT => "a\x00b\r\nc\xff", REMOTE_ADDR => "1.2.3.4\r\nX: y"});
    $sid = $U->getSid();
    $S->newSession();
    unlike($EN->{'rows'}->{$sid}->{'useragent'} || "\n", qr/[^\x20-\x7e]/, 'User-Agent: ridici a neASCII znaky nahrazeny');
    like($EN->{'rows'}->{$sid}->{'ipaddres'} || '', qr/\A[0-9A-Fa-f:.]+\z/, 'IP adresa v session ma jen znaky adresy');
    $S->flush();
    PWE::TestEnv::finish($E);
}

# G3: expirace se pri pouzivani posouva; regenerate ji nastavi znovu
{
    my $EN = MockEntities26->new;
    my $S  = Services::Session::Session->new($C, $LOG, $V, undef, $EN, $U, $W);
    my $sid = 'C0' . ('1' x 32);
    $EN->{'rows'}->{$sid} = {%ROW, sid => $sid, expire => time() + 600};
    PWE::TestEnv::request($E, sid => $sid);
    $S->newSession();
    ok($EN->{'rows'}->{$sid}->{'expire'} > time() + $LIFE - 60, 'regrese: pouzivana session s blizkou expiraci se prodlouzi');
    $S->flush();
    PWE::TestEnv::finish($E);

    my $fresh = time() + $LIFE - 3600;
    $EN->{'rows'}->{$sid}->{'expire'} = $fresh;
    PWE::TestEnv::request($E, sid => $sid);
    $S->newSession();
    is($EN->{'rows'}->{$sid}->{'expire'}, $fresh, 'session s dalekou expiraci se neprepisuje (zadny UPDATE navic)');
    $S->flush();
    PWE::TestEnv::finish($E);

    $EN->{'rows'}->{$sid}->{'expire'} = time() + 600;
    PWE::TestEnv::request($E, sid => $sid);
    $S->newSession();
    $EN->{'rows'}->{$sid}->{'expire'} = time() + 600;    # jako by ji newSession neprodlouzila
    $S->{'session'}->{'expire'} = time() + 600;
    my $new = $S->regenerate();
    ok($EN->{'rows'}->{$new}->{'expire'} > time() + $LIFE - 60, 'regenerate(): nova session ma plnou dobu platnosti');
    $S->flush();
    PWE::TestEnv::finish($E);
}

# G4: neuspesne smazani expirovaneho radku nezacykli proces
{
    my $EN = MockEntities26->new;
    my $S  = Services::Session::Session->new($C, $LOG, $V, undef, $EN, $U, $W);
    my $sid = 'C0' . ('2' x 32);
    $EN->{'rows'}->{$sid} = {%ROW, sid => $sid, expire => time() - 10};
    $EN->{'delete_fails'} = 1;
    PWE::TestEnv::request($E, sid => $sid);
    my $done = eval {
        local $SIG{ALRM} = sub { die "timeout\n" };
        alarm(5);
        $S->newSession();
        alarm(0);
        1;
    };
    alarm(0);
    ok($done, 'regrese: newSession se pri chybe mazani expirovaneho radku nezacykli') or diag($@);
    isnt($U->getSid(), $sid, '... a pokracuje pod novym sid');
    ok(exists($EN->{'rows'}->{$U->getSid()}), '... s novym radkem');
    $S->flush();
    PWE::TestEnv::finish($E);
}

# G5: nova session ma vychozi jazyk webu, ne vychozi hodnotu sloupce
{
    local $C->{'http'}->{'languages'} = ['EN', 'CZE'];
    $U->flush();    # vychozi jazyk objektu podle zmenene konfigurace
    my $EN = MockEntities26->new;
    my $S  = Services::Session::Session->new($C, $LOG, $V, undef, $EN, $U, $W);
    PWE::TestEnv::request($E);
    my $sid = $U->getSid();
    $S->newSession();
    is($EN->{'rows'}->{$sid}->{'lang'}, 'EN', 'regrese: nova session ma jazyk http.languages[0]');
    is($U->getValue('language'), 'EN', '... a uzivatel take');
    $S->flush();
    PWE::TestEnv::finish($E);
}
$U->flush();

# G6: destroySession v DB rezimu
SKIP: {
    skip('Services::Session::destroySession neni implementovan', 7) unless (Services::Session::Session->can('destroySession'));
    my $EN = MockEntities26->new;
    my $S  = Services::Session::Session->new($C, $LOG, $V, undef, $EN, $U, $W);
    PWE::TestEnv::request($E);
    my $sid = $U->getSid();
    $S->newSession();
    $S->setValue('admin', 't');
    $S->flush();
    PWE::TestEnv::finish($E);
    is($EN->{'rows'}->{$sid}->{'admin'}, 't', 'session s prihlasenim ulozena');

    PWE::TestEnv::request($E, sid => $sid);
    $S->newSession();
    my $new = $S->destroySession();
    isnt($new, $sid, 'destroySession: nove sid');
    is($U->getSid(), $new, '... i v $USER');
    ok(!exists($EN->{'rows'}->{$sid}), 'destroySession: radek stare session smazan');
    ok(exists($EN->{'rows'}->{$new}), '... a zalozen radek nove');
    is($EN->{'rows'}->{$new}->{'admin'}, 'f', '... bez dat stare session');
    $S->setValue('messenger', 'bye');
    $S->flush();
    is($EN->{'rows'}->{$new}->{'messenger'}, 'bye', 'hodnoty nastavene po destroySession() patri nove session');
    PWE::TestEnv::finish($E);
}

# G6b: regenerateSid() zavolane pres sluzbu presune i radek session (ne jen sid v Libs::User)
{
    my $EN = MockEntities26->new;
    my $S  = Services::Session::Session->new($C, $LOG, $V, undef, $EN, $U, $W);
    PWE::TestEnv::request($E);
    my $sid = $U->getSid();
    $S->newSession();
    $S->setValue('admin', 't');
    my $new = $S->regenerateSid();
    is($U->getSid(), $new, 'Services::Session::regenerateSid: nove sid v $USER');
    ok(!exists($EN->{'rows'}->{$sid}) && exists($EN->{'rows'}->{$new}), 'regrese: regenerateSid() pres sluzbu presune radek session pod nove sid');
    is($EN->{'rows'}->{$new}->{'admin'}, 't', '... vcetne dat');
    $S->flush();
    PWE::TestEnv::finish($E);
}

# G7: csrfToken pres sluzbu (AUTOLOAD -> Libs::User), funguje i v DB rezimu bez sloupce v tabulce
SKIP: {
    skip('csrfToken neni implementovan', 3) unless ($U->can('csrfToken'));
    local $C->{'pwe'}->{'save_opt_to'} = 'db';
    my $EN = MockEntities26->new;
    my $S  = Services::Session::Session->new($C, $LOG, $V, undef, $EN, $U, $W);
    PWE::TestEnv::request($E);
    my $sid = $U->getSid();
    $S->newSession();
    my $tok = $S->csrfToken();
    $S->flush();
    PWE::TestEnv::finish($E);
    PWE::TestEnv::request($E, sid => $sid);
    $S->newSession();
    is($S->checkCsrfToken($tok), 1, 'save_opt_to = db: token z minuleho requestu plati');
    my $new = $S->regenerate();
    is($S->checkCsrfToken($tok), 0, '... po regenerate() uz ne');
    is($S->checkCsrfToken($S->csrfToken()), 1, '... novy token plati');
    $S->flush();
    PWE::TestEnv::finish($E);
}

# G8: Services::UserAccount - skupina admin jen ve vyvojovem rezimu (services-7), jazyk se validuje
{
    package MockSession26;
    sub new { return bless {set => {}}, shift; }
    sub newSession { return {}; }
    sub setValue { $_[0]->{'set'}->{$_[1]} = $_[2]; }
    package main;

    my $MS = MockSession26->new;
    my $A  = Services::UserAccount::UserAccount->new($C, $LOG, $V, undef, undef, $U, $W);
    $A->Service_Session($MS);

    {
        local $C->{'pwe'}->{'development'} = 0;
        PWE::TestEnv::request($E);
        $A->newRequest();
        ok(!$U->existGroup('admin'), 'regrese services-7: bez pwe.development sluzba UserAccount skupinu admin neprideluje');
        ok($U->existGroup('guest'),  '... navstevnik zustava ve skupine guest');
        ok(!$A->getGroup()->{'admin'}, '... ani getGroup() sluzby admin neobsahuje');
        $A->flush();
        PWE::TestEnv::finish($E);
    }
    {
        local $C->{'pwe'}->{'development'} = 1;
        PWE::TestEnv::request($E);
        $A->newRequest();
        ok($U->existGroup('admin'),  'pwe.development = 1: skupina admin (sluzba UserAccount enginu)');
        ok(!$U->existGroup('guest'), '... a bez skupiny guest');

        $A->setLanguage('XX' x 30);
        ok(!exists($MS->{'set'}->{'lang'}), 'setLanguage: neplatny jazyk se do session nezapise');
        $A->setLanguage('EN');
        is($MS->{'set'}->{'lang'}, 'EN', 'setLanguage: platny jazyk se zapise');
        is($U->getValue('language'), 'EN', '... i do $USER');
        $A->flush();
        PWE::TestEnv::finish($E);
    }
}

# G9: request bez ukladane session (uloha z prikazove radky) tabulku session necte ani nemeni
{
    my $EN = MockEntities26->new;
    my $S  = Services::Session::Session->new($C, $LOG, $V, undef, $EN, $U, $W);
    is($U->isSessionless(),   0, 'isSessionless: vychozi 0');
    is($U->setSessionless(1), 1, 'setSessionless(1)');
    PWE::TestEnv::request($E);
    my $sid = $U->getSid();
    my $h   = $S->newSession();
    is($h->{'sid'}, $sid, 'bez ukladane session: newSession vraci data se sid requestu');
    $S->setValue('messenger', '<p>x</p>');
    is($S->getValue('messenger'), '<p>x</p>', '... hodnoty plati do konce requestu');
    my $new = $S->regenerate();
    isnt($new, $sid, '... regenerate vymeni sid');
    is($S->getValue('sid'),       $new,       '... i v datech session');
    is($S->getValue('messenger'), '<p>x</p>', '... a hodnoty zachova');
    $S->destroySession();
    is($S->getValue('messenger'), undef, '... destroySession data zahodi');
    $S->flush();
    is($EN->{'created'}, 0, '... entita session se nevytvari');
    is_deeply($EN->{'sql'}, [], '... zadny zapis do tabulky session');
    is($S->getValue('sid'), undef, '... flush data zahodi');
    PWE::TestEnv::finish($E);

    is($U->setSessionless(0), 0, 'setSessionless(0)');
    PWE::TestEnv::request($E);
    $S->newSession();
    $S->flush();
    is(scalar(grep { /^INSERT/ } @{$EN->{'sql'}}), 1, '... session se zase uklada');
    PWE::TestEnv::finish($E);
}

# =====================================================================================================
# H. session id se do logu nepise cele (user-11, services-11 - cast v mych souborech)
# =====================================================================================================
{
    my $EN = MockEntities26->new;
    my $S  = Services::Session::Session->new($C, $LOG, $V, undef, $EN, $U, $W);
    PWE::TestEnv::request($E);
    my $old = $U->getSid();
    $S->newSession();
    my $new = $S->regenerate();
    $U->setOpts(1, 'k');
    $S->flush();
    PWE::TestEnv::finish($E);
    my $log = slurp("${APP}ramdisk/security.log");
    ok(length($log), 'log se pise');
    like($log, qr/Session regenerated/, 'log obsahuje zaznam o regeneraci');
    unlike($log, qr/\Q$old\E/, 'regrese user-11: stare sid neni v logu cele');
    unlike($log, qr/\Q$new\E/, 'regrese user-11: nove sid neni v logu cele');
    my $short = substr($new, 0, 8);
    like($log, qr/\Q$short\E\.\.\./, '... jen zkracene (prvnich 8 znaku)');
    unlike($log, qr/C[01][0-9A-F]{32}/, 'v logu celeho testu neni zadne cele session id');
}

done_testing();
