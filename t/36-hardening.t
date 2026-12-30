#!/usr/bin/env perl
# Zpevneni z casti 2 seznamu TODO (2026-12-13):
#   A. striktni rezim session se soubory opts (pwe.session_strict, Libs::User::newRequest, registerSid)
#   B. striktni rezim session s DB session (Services::Session::newSession) nad mock entitou
#   C. hlavicky Strict-Transport-Security a Content-Security-Policy z konfigurace (http.hsts, http.csp,
#      http.csp_report_only; Libs::Web::printHttpHeader)
# Vychozi chovani enginu (bez techto klicu) se nemeni - i to test hlida.
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Path qw(remove_tree);
use lib "$FindBin::Bin/lib";
use PWE::TestEnv;

plan skip_all => 'chybi Template' unless (eval { require Template; 1 });

my $E = PWE::TestEnv->boot(loglevel => 4, logout => 'ramdisk/hardening.log');
my ($C, $W, $U, $LOG, $V) = @{$E}{qw(CONF WEB USER LOG VALIDATE)};
my $APP = PWE::TestEnv::app();
my $SID = qr/\AC0[0-9A-F]{32}\z/;

sub optfile { my $sid = shift; return "${APP}ramdisk/opts/" . substr($sid, 0, 3) . "/$sid.bin"; }
sub inode { my $f = shift; return (stat($f))[1]; }
sub slurp { my $f = shift; open(my $fh, '<:raw', $f) or return ''; local $/; my $d = <$fh>; close($fh); return $d; }
sub mode { my $f = shift; return sprintf('%04o', (stat($f))[2] & 07777); }
sub req { return PWE::TestEnv::request($E, @_); }
sub fin { PWE::TestEnv::finish($E); }
sub hdr { my @a = @_; return scalar PWE::TestEnv::capture(sub { $W->printHttpHeader(@a) }); }
sub cookie { my $h = shift; return ($h =~ /^Set-Cookie: PWE-TEST=([^;\n]*)/m ? $1 : undef); }
sub header { my ($h, $name) = @_; my @v = ($h =~ /^\Q$name\E: ([^\n]*)$/mg); return (wantarray ? @v : $v[0]); }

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

my $FOREIGN = 'C0' . ('AB12' x 8);    # spravny tvar, server ho nikdy nevydal
remove_tree("${APP}ramdisk/opts");

# =====================================================================================================
# A. striktni rezim session - soubory opts
# =====================================================================================================
ok($U->can('strictSession') && $U->can('registerSid'), 'Libs::User ma strictSession a registerSid');

# --- vychozi chovani (bez klice): sid spravneho tvaru se prijme, navstevnik bez stavu nema soubor ---
{
    is($U->strictSession(), 0, 'bez klice pwe.session_strict je striktni rezim vypnuty');
    req(sid => $FOREIGN);
    is($U->getSid(),   $FOREIGN, 'vychozi: sid spravneho tvaru se prijme, i kdyz ho server nevydal');
    is($U->isNewSid(), 0,        '... a nepocita se jako nove');
    is(cookie(hdr()), $FOREIGN, '... cookie ho potvrdi');
    fin();
    req();
    my $sid = $U->getSid();
    hdr();
    is($U->registerSid(), 0, 'vychozi: registerSid nic nezapisuje');
    fin();
    ok(!-e optfile($sid), 'vychozi: navstevnik bez stavu nema soubor session');
    is(optcount(), 0, '... v adresari opts neni nic');
}

{
    local $C->{'pwe'}->{'session_strict'} = 1;
    is($U->strictSession(), 1, 'pwe.session_strict = 1 zapina striktni rezim');

    # --- cizi sid se nahradi ---
    req(sid => $FOREIGN);
    my $sid = $U->getSid();
    isnt($sid, $FOREIGN, 'regrese: sid, ktere server nevydal, se ve striktnim rezimu neprijme');
    like($sid, $SID, '... request pokracuje pod novym sid spravneho tvaru');
    is($U->isNewSid(), 1, '... ktere se pocita jako nove');
    my $foreign_token = do { local $U->{'sid'} = $FOREIGN; local $U->{'csrf'} = undef; $U->csrfToken() };
    is($U->checkCsrfToken($foreign_token), 0, 'regrese: token CSRF odvozeny z podstrceneho sid neplati');
    my $token = $U->csrfToken();
    ok(!-e optfile($sid), 'pred odeslanim cookie soubor session jeste neni');
    my $h = hdr();
    is(cookie($h), $sid, 'cookie nese nove sid');
    ok(-f optfile($sid), 'regrese: soubor session vznikne uz pri odeslani cookie (ne az na konci requestu)');
    is(mode(optfile($sid)), '0600', '... s pravy 0600');
    ok(!-e optfile($FOREIGN), 'pod podstrcenym sid se nic neulozilo');
    my $ino = inode(optfile($sid));
    hdr();
    is(inode(optfile($sid)), $ino, 'druha hlavicka v requestu soubor znovu nezapisuje');
    fin();
    is(inode(optfile($sid)), $ino, 'flush nezmeneny stav znovu nezapisuje');

    # --- vydane sid se v dalsim requestu prijme ---
    req(sid => $sid);
    is($U->getSid(),   $sid, 'sid vydane serverem se v dalsim requestu prijme');
    is($U->isNewSid(), 0,    '... jako existujici session');
    is($U->checkCsrfToken($token), 1, '... a token z predchozi stranky plati');
    $U->setOpts('hodnota', 'klic');
    hdr();
    fin();
    isnt(inode(optfile($sid)), $ino, 'zmena stavu se na konci requestu zapise');
    req(sid => $sid);
    is($U->getSid(), $sid, 'session se stavem plati dal');
    is($U->getOpts('klic', undef, ''), 'hodnota', '... a stav se nacetl');
    fin();
    req(sid => 'C0' . lc(substr($sid, 2)));
    is($U->getSid(), $sid, 'sid s malymi pismeny v hexadecimalni casti je tataz session');
    fin();

    # --- odpoved bez session cookie soubor nezaklada ---
    my $before = optcount();
    req();
    my $nocookie = $U->getSid();
    hdr(type => 'css');
    fin();
    ok(!-e optfile($nocookie), 'odpoved bez session cookie (css) soubor session nezaklada');
    req();
    $nocookie = $U->getSid();
    hdr(cookie => 0);
    fin();
    ok(!-e optfile($nocookie), 'ani odpoved s volbou cookie => 0');
    req();
    $nocookie = $U->getSid();
    $W->setSessionCookie(0);
    hdr();
    fin();
    $W->setSessionCookie(1);
    ok(!-e optfile($nocookie), 'ani request s vypnutou cookie (setSessionCookie(0))');
    is(optcount(), $before, 'pocet souboru se nezmenil');
    req(sid => $nocookie);
    isnt($U->getSid(), $nocookie, 'sid, ktere klient nikdy nedostal, se neprijme');
    fin();

    # --- expirovana session ---
    my $old = time() - 49 * 3600;
    utime($old, $old, optfile($sid));
    req(sid => $sid);
    isnt($U->getSid(), $sid, 'expirovana session (pwe.expire_opts_time): sid se nahradi novym');
    ok(!-e optfile($sid), '... a jeji soubor je smazany');
    is($U->getOpts('klic', undef, 'nic'), 'nic', '... stav expirovane session se nenacte');
    fin();

    # --- poskozeny soubor ---
    req();
    my $bad = $U->getSid();
    hdr();
    fin();
    open(my $fh, '>', optfile($bad)) or die $!;
    print $fh "neni to Storable";
    close($fh);
    req(sid => $bad);
    isnt($U->getSid(), $bad, 'necitelny soubor session: sid se nahradi novym');
    fin();

    # --- regenerateSid a destroySession ---
    req();
    my $s1 = $U->getSid();
    hdr();
    fin();
    req(sid => $s1);
    my $s2 = $U->regenerateSid();
    ok(!-e optfile($s2), 'regenerateSid: nove sid jeste soubor nema');
    is(cookie(hdr()), $s2, 'regenerateSid: cookie nese nove sid');
    ok(-f optfile($s2), '... a soubor noveho sid vznikl pri odeslani cookie');
    fin();
    ok(!-e optfile($s1), 'soubor stareho sid je po requestu smazany');
    req(sid => $s1);
    isnt($U->getSid(), $s1, 'regrese: stare sid po regenerateSid uz neplati');
    fin();
    req(sid => $s2);
    is($U->getSid(), $s2, 'nove sid plati');
    my $s3 = $U->destroySession();
    is(cookie(hdr()), $s3, 'destroySession: cookie nese nove sid');
    ok(-f optfile($s3), '... ktere je zaregistrovane');
    fin();
    req(sid => $s2);
    isnt($U->getSid(), $s2, 'sid zrusene session uz neplati');
    fin();
    req(sid => $s3);
    is($U->getSid(), $s3, 'sid vydane pri destroySession plati');
    fin();

    # --- kdyz se soubor zapsat neda, request nespadne ---
    {
        local $C->{'pwe'}->{'opts_dir'} = "ramdisk/opts-file";
        open(my $block, '>', "${APP}ramdisk/opts-file") or die $!;    # misto adresare soubor
        close($block);
        local $C->{'pwe'}->{'opts_dir'} = "ramdisk/opts-file/";
        req();
        my $h2 = eval { hdr() };
        ok(defined($h2) && defined(cookie($h2)), 'regrese: chyba zapisu souboru session neshodi odeslani hlavicky');
        fin();
        unlink("${APP}ramdisk/opts-file");
        like(slurp("${APP}ramdisk/hardening.log"), qr/\[E\][^\n]*Registering session FAILED/, '... a je v logu jako [E]');
    }

    # --- bez uloziste nema striktni rezim ucinek ---
    {
        local $C->{'pwe'}->{'enable_opt'} = 0;
        req(sid => $FOREIGN);
        is($U->getSid(), $FOREIGN, 'pwe.enable_opt = 0: bez uloziste se sid prijme (striktni rezim nema ucinek)');
        hdr();
        fin();
        ok(!-e optfile($FOREIGN), '... a nic se neuklada');
    }
    req(sid => $FOREIGN, opt => 0);
    is($U->getSid(), $FOREIGN, 'request s vypnutymi opts: sid se prijme');
    fin();

    # --- tvar sid a prefix podle HTTPS se kontroluji dal ---
    req(sid => 'C1' . ('AB12' x 8));
    like($U->getSid(), $SID, 'cookie C1 pres HTTP se zahodi jako driv');
    fin();
}
remove_tree("${APP}ramdisk/opts");

# =====================================================================================================
# B. striktni rezim session - DB session (Services::Session nad mock entitou)
# =====================================================================================================
{
    package MockSessDAO;
    our $AUTOLOAD;
    my @COLS = qw(sid useragent ipaddres lang messenger expire admin updated created);
    sub new { my ($c, $store) = @_; return bless {store => $store, data => {(map { $_ => undef } @COLS), lang => 'CZE', admin => 'f'}, changes => {}, pk => undef}, $c; }
    sub load { my ($s, $row) = @_; $s->{'data'} = {%{$s->{'data'}}, %{$row}}; $s->{'pk'} = $row->{'sid'}; }
    sub getMirroredData { return {%{$_[0]->{'data'}}}; }
    sub getChangeList   { return [sort keys %{$_[0]->{'changes'}}]; }
    sub getPrimaryValue { return $_[0]->{'pk'}; }
    sub getTableName    { return 'session'; }
    sub error           { return 0; }
    sub logit           { return; }
    sub commit          { $_[0]->{'changes'} = {}; }
    sub rollback        { $_[0]->{'changes'} = {}; }
    sub flush {
        my $s = shift;
        return unless (%{$s->{'changes'}});
        if (defined($s->{'pk'})) {
            push(@{$s->{'store'}->{'sql'}}, "UPDATE $s->{'pk'}");
        } else {
            $s->{'pk'} = $s->{'data'}->{'sid'};
            push(@{$s->{'store'}->{'sql'}}, "INSERT $s->{'pk'}");
        }
        $s->{'store'}->{'rows'}->{$s->{'pk'}} = {%{$s->{'data'}}};
    }
    sub DELETE_ROW {
        my $s = shift;
        push(@{$s->{'store'}->{'sql'}}, "DELETE_ROW " . (defined($s->{'pk'}) ? $s->{'pk'} : 'undef'));
        delete $s->{'store'}->{'rows'}->{$s->{'pk'}} if (defined($s->{'pk'}));
    }
    sub delete  { return; }
    sub DESTROY { }
    sub AUTOLOAD {
        my $self = shift;
        (my $n = $AUTOLOAD) =~ s/.*://;
        die "unknown column $n" unless (grep { $_ eq $n } @COLS);
        if (@_) {
            my $v   = shift;
            my $old = $self->{'data'}->{$n};
            $self->{'changes'}->{$n} = 1 if ((defined($old) ? $old : '') ne (defined($v) ? $v : ''));
            $self->{'data'}->{$n} = $v;
        }
        return $self->{'data'}->{$n};
    }

    package MockSessEntities;
    sub new { return bless {rows => {}, sql => [], created => 0, selects => 0}, shift; }
    sub createEntityObject {
        my ($s, $name, $opts) = @_;
        $s->{'created'}++;
        my $dao = MockSessDAO->new($s);
        if (ref($opts) eq 'HASH' and defined($opts->{'where'})) {
            $s->{'selects'}++;
            my $sid = $opts->{'conds'}->[0];
            $dao->load($s->{'rows'}->{$sid}) if (exists($s->{'rows'}->{$sid}));
        }
        return $dao;
    }
}

require Services::Session::Session;
{
    local $C->{'pwe'}->{'save_opt_to'} = 'db';
    local $C->{'http'}->{'session_cleanup_every'} = 0;
    my $EN = MockSessEntities->new;
    my $S  = Services::Session::Session->new($C, $LOG, $V, undef, $EN, $U, $W);

    # vychozi chovani: session se zalozi pod sid z cookie
    req(sid => $FOREIGN);
    $S->newSession();
    is($U->getSid(), $FOREIGN, 'DB session, vychozi: sid z cookie bez radku se prijme');
    ok(exists($EN->{'rows'}->{$FOREIGN}), '... a radek se zalozi pod nim');
    $S->flush();
    fin();
    delete $EN->{'rows'}->{$FOREIGN};

    local $C->{'pwe'}->{'session_strict'} = 1;

    # cizi sid: radek pod novym sid, zadny dotaz navic
    @{$EN}{qw(created selects)} = (0, 0);
    @{$EN->{'sql'}} = ();
    req(sid => $FOREIGN);
    is($U->getSid(), $FOREIGN, 'DB session: Libs::User sid z cookie neodmita (rozhoduje radek tabulky)');
    $S->newSession();
    my $sid = $U->getSid();
    isnt($sid, $FOREIGN, 'regrese: DB session ve striktnim rezimu neprijme sid bez radku');
    like($sid, $SID, '... session bezi pod novym sid');
    ok(!exists($EN->{'rows'}->{$FOREIGN}), '... pod podstrcenym sid radek nevznikl');
    ok(exists($EN->{'rows'}->{$sid}), '... radek je pod novym sid');
    is($EN->{'selects'}, 1, 'striktni rezim nestoji zadny dotaz navic (jediny SELECT radku session)');
    is(join(',', @{$EN->{'sql'}}), "INSERT $sid", '... a jediny INSERT');
    is($S->getValue('sid'), $sid, 'data session maji nove sid');
    is(cookie(hdr()), $sid, 'cookie nese nove sid');
    $S->flush();
    fin();

    # zname sid zustava
    @{$EN}{qw(created selects)} = (0, 0);
    req(sid => $sid);
    $S->newSession();
    is($U->getSid(), $sid, 'DB session: sid s radkem se prijme');
    is($U->isNewSid(), 0, '... jako existujici session');
    $S->flush();
    fin();

    # sid vygenerovane v tomto requestu: zadny SELECT, zadna dalsi vymena
    @{$EN}{qw(created selects)} = (0, 0);
    req();
    my $fresh = $U->getSid();
    $S->newSession();
    is($U->getSid(), $fresh, 'nove sid z tohoto requestu se nemeni');
    is($EN->{'selects'}, 0, '... a radek se pro nej nehleda');
    ok(exists($EN->{'rows'}->{$fresh}), '... radek zalozen');
    $S->flush();
    fin();

    # expirovany radek: smazat a pokracovat pod novym sid
    $EN->{'rows'}->{$sid}->{'expire'} = time() - 10;
    req(sid => $sid);
    $S->newSession();
    my $after = $U->getSid();
    isnt($after, $sid, 'expirovana DB session: sid se nahradi novym');
    ok(!exists($EN->{'rows'}->{$sid}), '... expirovany radek je smazany');
    ok(exists($EN->{'rows'}->{$after}), '... nova session ma radek');
    $S->flush();
    fin();
}

# =====================================================================================================
# C. Strict-Transport-Security a Content-Security-Policy
# =====================================================================================================
my $POLICY = "default-src 'self'; script-src 'self' 'unsafe-inline'; object-src 'none'";
{
    # vychozi: engine hlavicky neposila
    req(env => {HTTPS => 'on'});
    my $h = hdr();
    ok(!defined(header($h, 'Strict-Transport-Security')), 'vychozi: Strict-Transport-Security se neposila');
    ok(!defined(header($h, 'Content-Security-Policy')),   'vychozi: Content-Security-Policy se neposila');
    is(header($h, 'X-Content-Type-Options'), 'nosniff', 'vychozi sada bezpecnostnich hlavicek zustava');
    fin();

    local $C->{'http'}->{'hsts'} = 'max-age=31536000';
    local $C->{'http'}->{'csp'}  = $POLICY;

    req();
    $h = hdr();
    ok(!defined(header($h, 'Strict-Transport-Security')), 'http.hsts: pres HTTP se hlavicka neposila');
    is(header($h, 'Content-Security-Policy'), $POLICY, 'http.csp: hlavicka Content-Security-Policy');
    ok(!defined(header($h, 'Content-Security-Policy-Report-Only')), '... bez varianty Report-Only');
    is(scalar(() = $h =~ /\n\n/g), 1, 'hlavicka ma jediny prazdny radek');
    fin();

    req(env => {HTTPS => 'on'});
    $h = hdr();
    is(header($h, 'Strict-Transport-Security'), 'max-age=31536000', 'http.hsts: pres HTTPS se hlavicka posila');
    foreach my $type ('ajax', 'json', 'error', '404', 'redirect', 'css', 'plain') {
        my $t = hdr(type => $type, ($type eq 'redirect' ? (redirect_link => '/') : ()));
        is(header($t, 'Strict-Transport-Security'), 'max-age=31536000', "HSTS i u odpovedi typu $type");
        is(header($t, 'Content-Security-Policy'), $POLICY, "CSP i u odpovedi typu $type");
    }
    fin();

    # jedna stranka muze politiku zmenit nebo vypnout
    req();
    $h = hdr(headers => {'Content-Security-Policy' => "default-src 'none'"});
    is_deeply([header($h, 'Content-Security-Policy')], ["default-src 'none'"], 'volba headers politiku pro jednu odpoved prepise (jedina hlavicka)');
    $h = hdr(headers => {'Content-Security-Policy' => undef});
    ok(!defined(header($h, 'Content-Security-Policy')), 'volba headers s undef politiku pro jednu odpoved odebere');
    fin();

    # jen hlaseni
    {
        local $C->{'http'}->{'csp_report_only'} = 1;
        req();
        $h = hdr();
        is(header($h, 'Content-Security-Policy-Report-Only'), $POLICY, 'http.csp_report_only: hlavicka Report-Only');
        ok(!defined(header($h, 'Content-Security-Policy')), '... a vynucujici hlavicka se neposila');
        fin();
    }

    # hlavicka z http.security_headers ma prednost, nic se nezdvoji
    {
        local $C->{'http'}->{'security_headers'} = {'Content-Security-Policy' => "default-src 'self'", 'strict-transport-security' => 'max-age=60'};
        req(env => {HTTPS => 'on'});
        $h = hdr();
        is_deeply([header($h, 'Content-Security-Policy')], ["default-src 'self'"], 'CSP uz v http.security_headers: jedina hlavicka, engine nepridava druhou');
        is(scalar(() = $h =~ /^strict-transport-security:/mig), 1, 'HSTS uz v http.security_headers: jedina hlavicka');
        fin();
    }

    # hodnota z konfigurace nemuze vlozit dalsi hlavicku
    {
        local $C->{'http'}->{'csp'}  = "default-src 'self'\r\nX-Injected: 1";
        local $C->{'http'}->{'hsts'} = "max-age=1\nSet-Cookie: a=b";
        req(env => {HTTPS => 'on'});
        $h = hdr();
        unlike($h, qr/^X-Injected:/m, 'regrese: hodnota http.csp s novym radkem nevlozi dalsi hlavicku');
        unlike($h, qr/^Set-Cookie: a=b/m, 'regrese: hodnota http.hsts s novym radkem nevlozi dalsi hlavicku');
        is(scalar(() = $h =~ /\n\n/g), 1, '... hlavicka ma jediny prazdny radek');
        fin();
    }

    # neplatne hodnoty = neposilat
    foreach my $bad ('', undef, ['x'], {a => 1}) {
        local $C->{'http'}->{'csp'}  = $bad;
        local $C->{'http'}->{'hsts'} = $bad;
        req(env => {HTTPS => 'on'});
        $h = hdr();
        ok((!defined(header($h, 'Content-Security-Policy')) and !defined(header($h, 'Strict-Transport-Security'))),
            'prazdna hodnota nebo reference v http.csp / http.hsts = hlavicky se neposilaji');
        fin();
    }
}

done_testing();
