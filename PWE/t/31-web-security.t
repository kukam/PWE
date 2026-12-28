#!/usr/bin/env perl
# Regresni testy render vrstvy (Libs::Web), sablon enginu, stranek enginu a pwe.js - nalezy auditu web-*,
# templates-*, pages-*: vlozeni HTTP hlavicek, XSS chybove stranky, atributy session cookie,
# bezpecnostni hlavicky, servirovani nahranych souboru, upload v ukazce formExamples, filtry sablon,
# CSRF token, presmerovani, sestaveni URL, metadata stranky.
#
# Test si stavi vlastni docasny web (dva koreny: pwe.home = docasny adresar, pwe.core = engine), ktery si
# z enginu bere vsechny sdilene stranky a oba vzhledy - fixture weby v t/fixtures se nemeni.
use strict;
use warnings;
use Test::More;
use FindBin;
use JSON;
use File::Temp ();
use File::Path qw(make_path);
use lib "$FindBin::Bin/lib";
use PWE::TestEnv;

my $ROOT = PWE::TestEnv::root();
plan skip_all => 'chybi Template' unless (eval { require Template; 1 });

sub write_file {
    my ($path, $content) = @_;
    open(my $fh, '>', $path) or die "$path: $!";
    binmode($fh);
    print $fh $content;
    close($fh);
}

sub read_file {
    my ($path) = @_;
    open(my $fh, '<', $path) or die "$path: $!";
    binmode($fh);
    local $/;
    my $c = <$fh>;
    close($fh);
    return $c;
}

# =====================================================================================================
# docasny web
# =====================================================================================================
my $TMP = File::Temp::tempdir('pwe-t31-XXXXXX', TMPDIR => 1, CLEANUP => 1) . '/';
make_path(map { "$TMP$_" } qw(conf Pages Sites Services Entities static/css static/scss uploadfile uploadfile/sub));
write_file("${TMP}conf/web.conf", <<'CONF');
{
    pwe => {
        home              => undef,
        upload_dir        => "uploadfile/",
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
        cgi_disableupload => 0,
        cgi_maxfilesize   => 8388608,
        cgi_tmpdirectory  => "ramdisk/",
        assets_file       => "/favicon.ico, robots.txt",
        assets_dir        => "assets/, static/, uploadfile/",
        assets_browse_dir => "uploadfile/",
        default_page      => "formExamples",
        default_func      => "default",
        require_core      => ">=1.0",
        core_pages        => ["css", "errorPage", "systemPage", "ajaxExamples", "formExamples", "responsive"],
        core_sites        => ["Default", "Responsive"],
        core_services     => [],
        core_entities     => [],
        development       => 0,
        prettyhtml        => 0,
    },
    smtp_test => { host => "127.0.0.1", port => 1, timeout => 1, debug => 0, hello => "pwe.test" },
    css => { src_css => "static", static_css => "/static/css/site.css", scss_src => "/static/scss/site.scss", scss_out => "/static/css/gen.css" },
    http => {
        http_host_path      => "/",
        layout_error_header => "templates/LayoutErrorHeader.html",
        layout_error_body   => "templates/LayoutErrorBody.html",
        languages           => ["CZE", "EN"],
        name                => 'PWE T31',
        title               => 'PWE T31',
        keywords            => 'klic',
        description         => 'popis webu',
        cookie_name         => 'PWE-T31',
        base_url            => 'test.local',
        cookie_expire_guest => 2,
        cookie_expire_user  => 30,
    },
    tmpl => { croot => "ramdisk/templates/", cache => 1 },
    log  => {
        loglevel => 0, filter_list => [], error_filter_list => [], warning_filter_list => [], info_filter_list => [],
        debug_filter_list => [], delay_filter_list => [], exclude_list => [], error_exclude_list => [],
        warning_exclude_list => [], info_exclude_list => [], debug_exclude_list => [], delay_exclude_list => [],
        logout => undef, log_delay => 0, log_delay_minimum => "0.001",
    },
};
CONF
write_file("${TMP}static/css/site.css",   "body { color: #123456 }\n");
write_file("${TMP}static/scss/site.scss", "a { b: c }\n");
write_file("${TMP}static/page.html",      "<b>staticka stranka webu</b>\n");
write_file("${TMP}static/.secret",        "tajne\n");
write_file("${TMP}static/test.bin",       "BIN");
write_file("${TMP}uploadfile/evil.html",  "<script>alert(1)</script>\n");
write_file("${TMP}uploadfile/evil.svg",   "<svg xmlns='http://www.w3.org/2000/svg' onload='alert(1)'/>\n");
write_file("${TMP}uploadfile/pic.png",    "\x89PNG\r\n\x1a\nxxxx");
write_file("${TMP}uploadfile/a b#1.txt",  "text\n");
write_file("${TMP}uploadfile/sub/in.txt", "uvnitr\n");
my $XSSNAME = '<img src=x onerror=alert(1)>.txt';
my $has_xssname = eval { write_file("${TMP}uploadfile/$XSSNAME", "x\n"); 1 };

# PWE_TEST_LOG=1 posle log enginu (chyby sablon apod.) na STDERR - pomucka pri ladeni testu
my $E = PWE::TestEnv->boot(app => $TMP, core => $ROOT, ($ENV{'PWE_TEST_LOG'} ? (loglevel => 1, logout => 'STDERR') : ()));
my ($W, $U, $C, $P, $S) = @{$E}{qw(WEB USER CONF PAGES SITES)};

is_deeply([sort @{$P->getLoadPagesList()}], [qw(ajaxExamples css errorPage formExamples responsive systemPage)], 'docasny web: stranky enginu nactene');

sub req { return PWE::TestEnv::request($E, page => 'formExamples', @_); }
sub fin { PWE::TestEnv::finish($E); }
sub hdr { my @a = @_; return scalar PWE::TestEnv::capture(sub { $W->printHttpHeader(@a) }); }
sub cookies { my $h = shift; my @c = ($h =~ /^(Set-Cookie:[^\n]*)$/mg); return (wantarray ? @c : scalar(@c)); }

# zavola funkci stranky v novem requestu; vraci (vystup, navratovy kod)
sub call {
    my ($page, $func, %r) = @_;
    my $after    = delete $r{'after'};
    my $internal = delete $r{'internal'};    # volani enginu (pwe.fcgi): smi i akce s atributem internal
    PWE::TestEnv::request($E, page => $page, func => $func, %r);
    $after->() if ($after);
    my ($out, $rc) = PWE::TestEnv::capture(sub { $P->callPageFunc($page, $func, $internal) });
    fin();
    return ($out, $rc);
}

my $COOKIE_RE = qr/PWE-T31=C[01][0-9A-F]{32}/;

# =====================================================================================================
# A. vlozeni HTTP hlavicek (web-1, templates-1, templates-12, lens-sinks-18)
# =====================================================================================================
req();
{
    my $h = hdr(type => 'error', status => "302\nLocation: https://evil.example/");
    like($h, qr/\AStatus: 302\n/, 'regrese: status s LF se orizne na prvni radek');
    unlike($h, qr/^Location:/m, 'regrese: pres status nejde vlozit hlavicka Location');
    is(scalar(() = $h =~ /\n\n/g), 1, 'regrese: hlavicka ma jediny prazdny radek');
    like($h, qr/\n\n\z/, '... a je na konci');

    $h = hdr(type => 'error', status => "200\r\nX-Evil: 1\r\n\r\n<script>x</script>");
    like($h, qr/\AStatus: 200\n/, 'regrese: status s CRLF -> jen cislo');
    unlike($h, qr/X-Evil|<script>/, 'regrese: zadna vlozena hlavicka ani telo');

    like(hdr(type => 'error', status => 'abc'), qr/\AStatus: 500\n/, 'regrese: neciselny status -> 500');
    like(hdr(type => 'error'), qr/\AStatus: 500\n/, 'regrese: chybejici status -> 500');
    like(hdr(type => 'error', status => "200\n"), qr/\AStatus: 200\nSet-Cookie/, 'status s koncovym LF neukonci hlavicky predcasne');
    like(hdr(type => 'error', status => 503), qr/\AStatus: 503\n/, 'platny status zustava');

    $h = hdr(type => 'redirect', redirect_link => "/x\r\nSet-Cookie: evil=1");
    like($h, qr/^Location: \/x$/m, 'regrese: redirect_link se orizne na prvni radek');
    is(scalar(cookies($h)), 1, 'regrese: jedina hlavicka Set-Cookie');
    unlike($h, qr/evil/, 'regrese: vlozena cookie v odpovedi neni');

    my %inj = (
        ajax_redirect => [redirect_link => "/z\nX-Evil: 1"],
        file          => [filename      => "a.bin\r\nX-Evil: 1"],
        csvdown       => [csv_filename  => "a.csv\nX-Evil: 1"],
        image         => [image         => "png\nX-Evil: 1"],
        font          => [font          => "woff2\nX-Evil: 1"],
        static        => [content_type  => "text/plain\nX-Evil: 1"],
    );
    foreach my $t (sort keys %inj) {
        $h = hdr(type => $t, @{$inj{$t}});
        unlike($h, qr/^X-Evil:/m, "regrese: type=$t - hodnota od volajiciho nevlozi hlavicku");
        is(scalar(() = $h =~ /\n\n/g), 1, "regrese: type=$t - jediny prazdny radek");
    }

    $h = hdr(type => 'file', filename => 'a";x=y.bin');
    like($h, qr/^Content-disposition: attachment; filename="[^"\n]*"; filename\*=UTF-8''a%22%3Bx%3Dy\.bin$/m, 'regrese: jmeno souboru s uvozovkou a strednikem je v uvozovkach a zakodovane');
    like(hdr(type => 'file', filename => 'a.bin'), qr/^Content-disposition: attachment; filename=a\.bin$/m, 'jednoduche jmeno souboru zustava bez uvozovek');
    like(hdr(type => 'file', filename => "P\xc5\x99\xc3\xadloha 1.pdf"), qr/^Content-disposition: attachment; filename="P__loha 1\.pdf"; filename\*=UTF-8''P%C5%99%C3%ADloha%201\.pdf$/m, 'jmeno s diakritikou a mezerou: ASCII nahrada + filename*');
    like(hdr(type => 'image', image => 'png; x=<y>'), qr/^Content-Type: image\/pngxy$/m, 'typ obrazku jen z bezpecnych znaku');
    like(hdr(headers => {'X-Test' => "a\nX-Evil: 1", "Bad Name\n" => 'x'}), qr/^X-Test: a$/m, 'headers => {...}: hodnota bez CR/LF');
    unlike(hdr(headers => {'X-Test' => "a\nX-Evil: 1", "Bad Name\n" => 'x'}), qr/X-Evil|Bad Name/, 'headers => {...}: neplatny nazev hlavicky se zahodi');
}
fin();

# =====================================================================================================
# B. session cookie (web-3, web-6, templates-3, templates-11, user-3)
# =====================================================================================================
req();
{
    my $h = hdr();
    my @c = cookies($h);
    is(scalar(@c), 1, 'vychozi odpoved: jedna Set-Cookie');
    like($c[0], qr/^Set-Cookie: PWE-T31=C0[0-9A-F]{32}; path=\/; expires=\w{3}, \d{2}-\w{3}-\d{4} \d\d:\d\d:\d\d GMT; HttpOnly; SameSite=Lax$/, 'regrese: session cookie ma HttpOnly a SameSite=Lax, bez domain a Secure');
    unlike($c[0], qr/domain=/i, 'regrese: cookie bez atributu domain (jen aktualni host)');
    unlike($c[0], qr/Secure/, 'HTTP: bez Secure');
    my $expday = sprintf('%02d', (gmtime(time() + 2 * 86400))[3]);
    like($c[0], qr/expires=\w{3}, $expday-/, 'expirace cookie = http.cookie_expire_guest');

    {
        local $C->{'http'}->{'cookie_domain'} = '.test.local';
        like((cookies(hdr()))[0], qr/^Set-Cookie: PWE-T31=C0[0-9A-F]{32}; domain=\.test\.local; path=\/; /, 'http.cookie_domain: vlastni domena');
        local $C->{'http'}->{'cookie_domain'} = 'host';
        like((cookies(hdr()))[0], qr/; domain=test\.local; path=/, 'http.cookie_domain = host: puvodni chovani (hlavicka Host)');
        local $C->{'http'}->{'cookie_domain'} = "x.cz\nX-Evil: 1";
        unlike(hdr(), qr/^X-Evil/m, 'cookie_domain s CR/LF nevlozi hlavicku');
    }
    {
        local $C->{'http'}->{'cookie_httponly'} = 0;
        unlike((cookies(hdr()))[0], qr/HttpOnly/, 'http.cookie_httponly = 0');
    }
    {
        local $C->{'http'}->{'cookie_samesite'} = 'Strict';
        like((cookies(hdr()))[0], qr/; SameSite=Strict$/, 'http.cookie_samesite = Strict');
        local $C->{'http'}->{'cookie_samesite'} = '';
        unlike((cookies(hdr()))[0], qr/SameSite/, 'http.cookie_samesite prazdne = bez atributu');
        local $C->{'http'}->{'cookie_samesite'} = 'None';
        like((cookies(hdr()))[0], qr/; SameSite=None; Secure$/, 'SameSite=None vynuti Secure');
    }
    {
        local $C->{'http'}->{'cookie_secure'} = 1;
        like((cookies(hdr()))[0], qr/; Secure$/, 'http.cookie_secure = 1 i na HTTP');
    }

    # kazdy typ s cookie ma prave jednu radku se stejnymi atributy; cacheovatelne typy cookie nemaji
    my %with = (
        ''            => [],
        plain         => [],
        ajax          => [],
        json          => [],
        ajax_redirect => [redirect_link => '/z'],
        svg_xml       => [],
        redirect      => [redirect_link => '/x'],
        file          => [filename => 'a.bin'],
        csvdown       => [],
        400           => [],
        401           => [],
        404           => [],
        500           => [],
        error         => [status => 503],
    );
    foreach my $t (sort keys %with) {
        my $hh = hdr(type => $t, @{$with{$t}});
        my @cc = cookies($hh);
        ok(@cc == 1 && $cc[0] =~ /^Set-Cookie: $COOKIE_RE; path=\/; expires=[^;]+; HttpOnly; SameSite=Lax$/, "type='$t': jedna session cookie s atributy") or diag($hh);
        like($hh, qr/[^\n]\n\n\z/, "type='$t': hlavicka konci jednim prazdnym radkem");
    }
    my %cacheable = (css => [], js => [], font => [], image => [image => 'png'], static => [content_type => 'text/plain']);
    foreach my $t (sort keys %cacheable) {
        my $hh = hdr(type => $t, @{$cacheable{$t}});
        unlike($hh, qr/^Set-Cookie:/mi, "regrese: cacheovatelny typ '$t' neposila session cookie");
        like($hh, qr/^Cache-Control: max-age=[1-9]\d*/m, "typ '$t' ma cache hlavicku");
    }
    unlike(hdr(cookie => 0), qr/^Set-Cookie:/mi, 'cookie => 0: odpoved bez session cookie');
}
fin();

req(env => {HTTPS => 'on'});
like((cookies(hdr()))[0], qr/^Set-Cookie: PWE-T31=C1[0-9A-F]{32}; .*; HttpOnly; SameSite=Lax; Secure$/, 'regrese: HTTPS -> cookie s atributem Secure');
is($W->genTmpl('[% http_https %]'), 'https://', 'HTTPS=on -> https://');
{
    local $C->{'http'}->{'cookie_secure'} = 0;
    unlike((cookies(hdr()))[0], qr/Secure/, 'http.cookie_secure = 0 i na HTTPS');
}
fin();
req(env => {HTTPS => 'off'});
is($W->genTmpl('[% http_https %]'), 'http://', 'regrese: HTTPS=off neni https (shodne s Libs::User::isHttps)');
unlike((cookies(hdr()))[0], qr/Secure/, 'HTTPS=off: bez Secure');
fin();

# prechod z cookie s atributem domain: stara cookie se smaze, kdyz klient posila dve stejnojmenne
{
    my $old = 'C0' . ('A' x 32);
    req(sid => $old, env => {HTTP_COOKIE => "PWE-T31=$old; PWE-T31=$old"});
    my @c = cookies(hdr());
    is(scalar(@c), 2, 'regrese: dve stejnojmenne cookie v requestu -> uklid stare cookie s domenou');
    like($c[0], qr/^Set-Cookie: PWE-T31=deleted; domain=test\.local; path=\/; expires=Thu, 01-Jan-1970 00:00:01 GMT$/, 'uklidova radka je prvni a expiruje starou cookie');
    like($c[1], qr/^Set-Cookie: PWE-T31=\Q$old\E; path=\/;/, 'za ni je platna session cookie');
    {
        local $C->{'http'}->{'cookie_legacy_cleanup'} = 0;
        is(scalar(cookies(hdr())), 1, 'http.cookie_legacy_cleanup = 0: bez uklidu');
    }
    {
        local $C->{'http'}->{'cookie_domain'} = 'host';
        is(scalar(cookies(hdr())), 1, 'http.cookie_domain nastavena: bez uklidu');
    }
    fin();
    req(sid => $old, env => {HTTP_COOKIE => "PWE-T31=$old"});
    is(scalar(cookies(hdr())), 1, 'jedna cookie v requestu a stejne sid: bez uklidu');
    $U->regenerateSid();
    is(scalar(cookies(hdr())), 2, 'regrese: nove sid (regenerateSid) + cookie v requestu -> uklid stare cookie s domenou');
    fin();
}

# hlavicka Host
req(env => {HTTP_HOST => '[::1]:8080'});
is($W->genTmpl('[% http_host %]|[% http_host_full %]'), '[::1]|[::1]:8080', 'regrese: IPv6 host - orizne se jen port');
{
    local $C->{'http'}->{'cookie_domain'} = 'host';
    unlike(hdr(), qr/domain=/, 'cookie_domain = host: pro IP adresu se domain neposila');
}
fin();
req(env => {HTTP_HOST => 'a"onload="alert(1)'});
is($W->genTmpl('[% http_host %]|[% http_host_full %]'), 'test.local|test.local', 'regrese: neplatna hlavicka Host -> http.base_url');
fin();
req(env => {HTTP_HOST => 'test.local:8080'});
is($W->genTmpl('[% http_host %]|[% http_host_full %]'), 'test.local|test.local:8080', 'platny host s portem');
fin();

# =====================================================================================================
# C. bezpecnostni hlavicky (templates-10, lens-request-security-21)
# =====================================================================================================
req();
{
    foreach my $t ('', 'ajax', 'plain', 'css', 'error', 'static') {
        my $h = hdr(type => $t, status => 404, content_type => 'text/plain');
        like($h, qr/^X-Content-Type-Options: nosniff$/m,                     "regrese: type='$t' ma X-Content-Type-Options");
        like($h, qr/^X-Frame-Options: SAMEORIGIN$/m,                         "regrese: type='$t' ma X-Frame-Options");
        like($h, qr/^Referrer-Policy: strict-origin-when-cross-origin$/m,    "regrese: type='$t' ma Referrer-Policy");
    }
    {
        local $C->{'http'}->{'security_headers'} = {};
        unlike(hdr(), qr/X-Frame-Options|nosniff|Referrer-Policy/, 'http.security_headers = {}: vypnuto');
        local $C->{'http'}->{'security_headers'} = {'X-Frame-Options' => 'DENY', 'Content-Security-Policy' => "default-src 'self'"};
        my $h = hdr();
        like($h, qr/^X-Frame-Options: DENY$/m,                         'http.security_headers: vlastni hodnota');
        like($h, qr/^Content-Security-Policy: default-src 'self'$/m,   'http.security_headers: dalsi hlavicka');
        unlike($h, qr/nosniff/, 'http.security_headers nahrazuje vychozi sadu');
    }
    my $h = hdr(headers => {'X-Frame-Options' => 'DENY', 'Referrer-Policy' => undef, 'X-Robots-Tag' => 'noindex'});
    like($h, qr/^X-Frame-Options: DENY$/m, 'headers => {...} prepise bezpecnostni hlavicku');
    is(scalar(() = $h =~ /^X-Frame-Options:/mg), 1, '... bez zdvojeni');
    unlike($h, qr/Referrer-Policy/, 'headers => { nazev => undef } hlavicku odebere');
    like($h, qr/^X-Robots-Tag: noindex$/m, 'headers => {...} prida vlastni hlavicku');
}
fin();

# =====================================================================================================
# D. typy hlavicek, presmerovani, prepsani sablonou webu
# =====================================================================================================
req();
{
    like(hdr(type => 'redirect', redirect_link => '/x'), qr/\AStatus: 302\n/, 'regrese: redirect je vychozi 302 (ne 301)');
    like(hdr(type => 'redirect', redirect_link => '/x', status => 301), qr/\AStatus: 301\n/, 'redirect: status => 301');
    like(hdr(type => 'redirect', redirect_link => '/x', status => 303), qr/\AStatus: 303\n/, 'redirect: status => 303');
    like(hdr(type => 'redirect', redirect_link => '/x', status => 200), qr/\AStatus: 302\n/, 'redirect: neplatny status -> 302');
    like(hdr(type => 'redirect', redirect_link => '/x?y=1'), qr/^Location: \/x\?y=1$/m, 'redirect: Location');

    my $h = hdr(type => 'csvdown', csv_filename => 'export.csv');
    unlike($h, qr/^Content-Encoding:/mi, 'regrese: CSV bez neplatne hlavicky Content-Encoding');
    like($h, qr/^Content-Type: text\/csv; charset=UTF-8$/m, 'CSV: text/csv');
    like($h, qr/^Content-disposition: attachment; filename=export\.csv$/m, 'CSV: jmeno souboru');
    like(hdr(type => 'csvdown'), qr/filename=download\.csv$/m, 'CSV: vychozi jmeno');
    unlike(hdr(), qr/^(?:Encoding|Connection|Keep-Alive):/mi, 'bez nesmyslnych hlavicek Encoding/Connection/Keep-Alive');
    unlike(hdr(type => 'css'), qr/^(?:Encoding|Connection|Keep-Alive):/mi, 'css: bez Connection/Keep-Alive');
    like(hdr(type => 'json'), qr/^Content-Type: application\/json; charset=UTF-8$/m, 'novy typ json');
    like(hdr(type => 'json'), qr/no-store/, 'json se necacheuje');
    like(hdr(type => 'ajax'), qr/^Content-Type: text\/xml; charset=UTF-8$/m, 'ajax: vychozi Content-Type zustava (kompatibilita se starsim pwe.js)');
    {
        local $C->{'http'}->{'ajax_content_type'} = 'application/json; charset=UTF-8';
        like(hdr(type => 'ajax'), qr/^Content-Type: application\/json; charset=UTF-8$/m, 'http.ajax_content_type');
    }
    like(hdr(type => 'font', font => 'woff2'), qr/^Content-Type: font\/woff2$/m, 'font: font/woff2');
    like(hdr(type => 'image', image => 'png'), qr/^Content-Type: image\/png$/m, 'image: bez charset');
    like(hdr(type => 'nesmysl'), qr/^Content-Type: text\/html; charset=UTF-8$/m, 'neznamy typ: HTML hlavicka (kompatibilita)');
    like(hdr(type => 'static', content_type => 'application/json', cache => 'no-store'), qr/no-store/, 'cache => no-store u libovolneho typu');
    like(hdr(type => 'plain', cache => 60), qr/^Cache-Control: max-age=60, public$/m, 'cache => sekundy');
    like(hdr(type => 'static', content_type => 'text/plain', status => 304), qr/\AStatus: 304\n/, 'status => N u libovolneho typu');
}
fin();

# $WEB->redirect
{
    req();
    my $h = PWE::TestEnv::capture(sub { $W->redirect('/x?y=1') });
    like($h, qr/\AStatus: 302\n/, 'redirect(): GET -> 302');
    like($h, qr/^Location: \/x\?y=1$/m, 'redirect(): Location');
    like(scalar PWE::TestEnv::capture(sub { $W->redirect('/x', status => 301) }), qr/\AStatus: 301\n/, 'redirect(): status => 301');
    foreach my $bad ('https://evil.example/', '//evil.example/x', '/\\evil.example', 'javascript:alert(1)', "http://test.local.evil.example/", 'http://test.local@evil.example/', "/x\nSet-Cookie: a=b") {
        $h = PWE::TestEnv::capture(sub { $W->redirect($bad) });
        (my $show = $bad) =~ s/\n/\\n/g;
        like($h, qr/^Location: \/$/m, "regrese: redirect() na cizi adresu '$show' -> koren webu");
    }
    like(scalar PWE::TestEnv::capture(sub { $W->redirect('https://evil.example/', external => 1) }), qr/^Location: https:\/\/evil\.example\/$/m, 'redirect(external => 1): cizi adresa povolena');
    like(scalar PWE::TestEnv::capture(sub { $W->redirect('http://test.local/x') }), qr/^Location: http:\/\/test\.local\/x$/m, 'redirect(): absolutni adresa vlastniho hostu');
    like(scalar PWE::TestEnv::capture(sub { $W->redirect('pwe.fcgi?page=x') }), qr/^Location: pwe\.fcgi\?page=x$/m, 'redirect(): relativni adresa');
    like(scalar PWE::TestEnv::capture(sub { $W->redirect($W->url(page => 'x', func => 'y')) }), qr/^Location: pwe\.fcgi\?page=x&func=y$/m, 'redirect() + url()');
    fin();

    req(env => {REQUEST_METHOD => 'POST'});
    like(scalar PWE::TestEnv::capture(sub { $W->redirect('/x') }), qr/\AStatus: 303\n/, 'redirect(): po POST 303');
    fin();

    req(params => {ajax_request => 1});
    $h = PWE::TestEnv::capture(sub { $W->redirect('/x') });
    like($h, qr/^AjaxRedirect: \/x$/m, 'redirect(): AJAX request -> hlavicka AjaxRedirect');
    unlike($h, qr/^(?:Location|Status):/m, 'redirect(): AJAX request bez Location');
    fin();
}

# sablona hlavicky ve webu ma prednost, cookie a bezpecnostni hlavicky doplni engine
{
    make_path("${TMP}templates");
    write_file("${TMP}templates/HttpHeaderPlain.tmpl", "Set-Cookie: [% cookie_name %]=[% cookie_id %]; domain=[% http_host %]; path=[% http_host_path %]; expires=[% cookie_expire_date %]\nDate: [% http_gmt_date %]\nX-Web-Override: ano\nContent-Type: text/plain; charset=UTF-8\n\n");
    req();
    my $h = hdr(type => 'plain');
    like($h, qr/^X-Web-Override: ano$/m, 'sablona templates/HttpHeaderPlain.tmpl ve webu ma prednost');
    my @c = cookies($h);
    ok(@c == 1 && $c[0] =~ /^Set-Cookie: $COOKIE_RE; path=\/; expires=[^;]+; HttpOnly; SameSite=Lax$/, 'prepsana sablona: session cookie nahrazena radkou enginu s atributy') or diag($h);
    like($h, qr/^X-Content-Type-Options: nosniff$/m, 'prepsana sablona: bezpecnostni hlavicky doplneny');
    like($h, qr/^Date: \w{3}, \d{2} \w{3} \d{4}/m, 'prepsana sablona: puvodni promenne funguji');
    like($h, qr/[^\n]\n\n\z/, 'prepsana sablona: jeden prazdny radek na konci');
    unlike(hdr(type => 'plain', x => "a\nX-Evil: 1"), qr/^X-Evil/m, 'prepsana sablona: hodnoty bez CR/LF');
    fin();
    unlink("${TMP}templates/HttpHeaderPlain.tmpl");
    rmdir("${TMP}templates");
}

# =====================================================================================================
# E. errorPage (dispatch-1, pages-1, pages-2, pages-3, templates-2, web-2, web-7)
# =====================================================================================================
{
    my ($out, $rc) = call('errorPage', 'cgi_error', params => {cgi_error => '200 <img src=x onerror=alert(1)>'});
    is($rc, 404, 'regrese: cgi_error bez skutecne chyby CGI (volani z URL) -> 404');
    is($out, '', 'regrese: ... a nic nevypise');
    ($out, $rc) = call('errorPage', 'cgi_error', params => {cgi_error => "302\nLocation: https://evil.example/"});
    is($rc, 404, 'regrese: cgi_error s LF v parametru -> 404');
    unlike($out, qr/Location|evil/, 'regrese: ... zadna hlavicka z parametru');

    ($out, $rc) = call('errorPage', 'cgi_error', internal => 1, params => {cgi_error => '<script>1</script>'}, after => sub { $U->getCGI()->cgi_error('413 <b>big</b> & more') });
    like($out, qr/\AStatus: 413\n/, 'skutecna chyba CGI: status z textu chyby');
    like($out, qr/CGI Error: 413 &lt;b&gt;big&lt;\/b&gt; &amp; more/, 'regrese: text chyby CGI je escapovany');
    unlike($out, qr/<b>big<\/b>|<script>1/, 'regrese: zadne HTML z textu chyby ani z parametru');
    like($out, qr/<title>413 CGI Error<\/title>/, 'titulek chyby CGI');
    like($out, qr/Chyba CGI: 413/, 'nadpis zpravy s kodem (drive prazdny)');
    ($out, $rc) = call('errorPage', 'cgi_error', after => sub { $U->getCGI()->cgi_error('413 skutecna chyba') });
    is($rc, 404, 'regrese: cgi_error je akce jen pro engine (atribut internal) - z requestu 404 i pri skutecne chybe');
    is($out, '', 'regrese: ... a nic nevypise');
    ($out, $rc) = call('errorPage', 'cgi_error', internal => 1);
    is($rc, 404, 'cgi_error volana enginem bez chyby CGI -> 404');
    ($out) = call('errorPage', 'cgi_error', internal => 1, after => sub { $U->getCGI()->cgi_error('boom bez cisla') });
    like($out, qr/\AStatus: 400\n/, 'chyba CGI bez kodu -> 400 (platny stavovy radek)');

    # 404 a REQUEST_URI
    ($out) = call('errorPage', 'e404', env => {REQUEST_URI => '/nic?a=<script>alert(1)</script>&b="x'});
    like($out, qr/\AStatus: 404\n/, 'e404: status');
    unlike($out, qr/<script>alert\(1\)/, 'regrese: 404 neodrazi REQUEST_URI jako HTML');
    like($out, qr/Stránka neexistuje: '\/nic\?a=%3Cscript%3Ealert\(1\)%3C\/script%3E&amp;b=%22x'/, 'regrese: REQUEST_URI je zakodovana a escapovana');
    ($out) = call('errorPage', 'e404', env => {REQUEST_URI => '/nic?a=<script>alert(1)</script>'}, after => sub { $U->setLanguage('EN') });
    unlike($out, qr/<script>alert\(1\)/, 'regrese: 404 (EN) neodrazi REQUEST_URI jako HTML');
    like($out, qr/Page not found: \/nic\?a=%3Cscript%3E/, '404 (EN): text');
    like($out, qr/<html lang="en">/, 'chybovy layout: jazyk z aktualniho jazyka (EN)');
    ($out) = call('errorPage', 'e404', env => {REQUEST_URI => '/a/b/c'});
    like($out, qr/<html lang="cs">/, 'chybovy layout: jazyk z aktualniho jazyka (CZE)');
    like($out, qr/href="\/assets\/css\/bootstrap-5\.3\.8\/bootstrap\.min\.css"/, 'chybovy layout: assety od korene webu (ne relativne k ceste)');
    like($out, qr/<meta name="robots" content="noindex">/, 'chybova stranka: robots noindex');

    # texty vsech chybovych funkci v obou jazycich
    foreach my $lang ('CZE', 'EN') {
        foreach my $f (qw(e400 e401 e404 e500)) {
            ($out) = call('errorPage', $f, after => sub { $U->setLanguage($lang) });
            (my $code = $f) =~ s/^e//;
            like($out, qr/\AStatus: $code\n/, "$f ($lang): status");
            unlike($out, qr/\[msg\./, "regrese: $f ($lang) ma text zpravy (ne [msg.klic])");
            like($out, qr/<strong>[^<]*$code<\/strong>/, "$f ($lang): nadpis zpravy s kodem");
        }
    }

    # status(): libovolny kod >= 400
    my $status = sub {
        my ($arg, %r) = @_;
        my $after = delete $r{'after'};
        PWE::TestEnv::request($E, page => 'errorPage', func => 'status', %r);
        $after->() if ($after);
        my ($o, $c) = PWE::TestEnv::capture(sub { $P->callPageMethod('errorPage', 'status', $arg) });
        fin();
        return ($o, $c);
    };
    my %text = (403 => qr/nemáte oprávnění/, 405 => qr/není povolen/, 429 => qr/Příliš mnoho požadavků/, 503 => qr/dočasně nedostupná/);
    my %text_en = (403 => qr/not allowed to access/, 405 => qr/method is not allowed/i, 429 => qr/Too many requests/, 503 => qr/temporarily unavailable/);
    foreach my $code (403, 405, 429, 503) {
        ($out, $rc) = $status->($code);
        like($out, qr/\AStatus: $code\n/, "status($code): stavovy radek");
        like($out, $text{$code}, "status($code): text (CZE)");
        unlike($out, qr/\[msg\./, "status($code): zadny chybejici text");
        like($out, qr/<title>$code [^<]+<\/title>/, "status($code): titulek");
        ($out) = $status->($code, after => sub { $U->setLanguage('EN') });
        like($out, $text_en{$code}, "status($code): text (EN)");
    }
    foreach my $code (400, 401, 404, 500) {
        ($out) = $status->($code);
        like($out, qr/\AStatus: $code\n/, "status($code): stavovy radek");
        unlike($out, qr/\[msg\./, "status($code): text existuje");
    }
    ($out) = $status->(418);
    like($out, qr/\AStatus: 418\n/, 'status(418): libovolny kod >= 400');
    like($out, qr/Požadavek skončil chybou 418/, 'status(418): obecny text');
    ($out) = $status->({status => 405, headers => {Allow => 'POST'}});
    like($out, qr/\AStatus: 405\n/, 'status({status => 405, headers => ...})');
    like($out, qr/^Allow: POST$/m, 'status(): hlavicka Allow');
    ($out) = $status->({status => 403, msg => 'error_csrf'});
    like($out, qr/Platnost formuláře vypršela/, 'status({msg => error_csrf}): text rb.msg.error_csrf');
    ($out) = $status->({status => 403, msg => 'error_csrf'}, after => sub { $U->setLanguage('EN') });
    like($out, qr/form has expired/i, 'rb.msg.error_csrf (EN)');
    foreach my $bad (undef, 200, 302, 'abc', "404\nX: y", 4040, {status => 'x'}) {
        ($out, $rc) = $status->($bad);
        is($rc, 404, 'status() s neplatnym kodem -> 404');
        is($out, '', '... bez vystupu');
    }
    ($out, $rc) = call('errorPage', 'status', params => {status => 503, code => 503});
    is($rc, 404, 'status neni akce volatelna z URL');
    is($out, '', '... bez vystupu');
}

# titulek a jazyk v layoutech enginu
req();
foreach my $layout ('templates/LayoutHeader.html', 'templates/LayoutErrorHeader.html', 'Sites/Responsive/layout_header.html') {
    my $h = PWE::TestEnv::capture(sub { $W->printHtmlHeader(title => '</title><script>x</script>', layout_header => $layout) });
    like($h, qr/<title>&lt;\/title&gt;&lt;script&gt;x&lt;\/script&gt;<\/title>/, "regrese: $layout escapuje titulek");
    like($h, qr/<html lang="cs">/, "$layout: lang=cs pro CZE");
    $U->setLanguage('EN');
    like(scalar PWE::TestEnv::capture(sub { $W->printHtmlHeader(title => 'T', layout_header => $layout) }), qr/<html lang="en">/, "regrese: $layout ma jazyk podle aktualniho jazyka");
    $U->setLanguage('CZE');
}
like(scalar PWE::TestEnv::capture(sub { $W->printHtmlHeader(title => 'Titulek') }), qr/<title>Titulek<\/title>/, 'bezny titulek beze zmeny');
fin();

# =====================================================================================================
# F. systemPage (dispatch-4, pages-9, pages-11, pages-12, templates-8)
# =====================================================================================================
sub serve {
    my ($path, %env) = @_;
    my ($out, $rc) = call('systemPage', 'file', env => {SCRIPT_FILENAME => $path, %env});
    my ($head, $body) = split(/\n\n/, $out, 2);
    return ($head || '', $body, $rc);
}
{
    my ($h, $b, $rc) = serve('/uploadfile/evil.html');
    like($h, qr/^Content-disposition: attachment; filename=evil\.html$/m, 'regrese: HTML z adresare nahranych souboru jde jako priloha');
    like($h, qr/^X-Content-Type-Options: nosniff$/m, 'regrese: ... s nosniff');
    unlike($h, qr/^Content-Type: text\/html/m, 'regrese: ... a ne jako text/html');
    like($b, qr/<script>alert\(1\)/, 'obsah souboru se posila beze zmeny');
    ($h) = serve('/uploadfile/evil.svg');
    like($h, qr/^Content-disposition: attachment; filename=evil\.svg$/m, 'regrese: SVG z adresare nahranych souboru jde jako priloha');
    unlike($h, qr/^Content-Type: image\/svg/m, 'regrese: ... a ne jako image/svg+xml');
    ($h, $b) = serve('/uploadfile/pic.png');
    like($h, qr/^Content-Type: image\/png$/m, 'obrazek z uploadu zustava inline');
    unlike($h, qr/Content-disposition/i, '... bez Content-disposition');
    like($h, qr/^X-Content-Type-Options: nosniff$/m, '... s nosniff');
    unlike($h, qr/Set-Cookie/, 'statika bez session cookie');
    like($h, qr/^Content-Length: 12$/m, 'statika: Content-Length');
    like($h, qr/^Last-Modified: \w{3}, \d{2} \w{3} \d{4} \d\d:\d\d:\d\d GMT$/m, 'statika: Last-Modified');
    is(length($b), 12, 'binarni obsah neporusen');
    my ($lm) = $h =~ /^Last-Modified: (.*)$/m;
    ($h, $b, $rc) = serve('/uploadfile/pic.png', HTTP_IF_MODIFIED_SINCE => $lm);
    like($h, qr/\AStatus: 304\n/, 'podmineny request (If-Modified-Since) -> 304');
    ok(!defined($b) || $b eq '', '304 bez tela');
    ($h, $b) = serve('/uploadfile/pic.png', HTTP_IF_MODIFIED_SINCE => 'Thu, 01 Jan 1970 00:00:01 GMT');
    unlike($h, qr/Status: 304/, 'starsi If-Modified-Since -> cely soubor');
    is(length($b), 12, '... s telem');

    ($h, $b) = serve('/static/page.html');
    like($h, qr/^Content-Type: text\/html; charset=UTF-8$/m, 'HTML mimo adresar nahranych souboru zustava inline (kompatibilita)');
    like($h, qr/^X-Content-Type-Options: nosniff$/m, '... s nosniff');
    {
        local $C->{'pwe'}->{'assets_untrusted_dir'} = 'static/, uploadfile/';
        ($h) = serve('/static/page.html');
        like($h, qr/^Content-disposition: attachment/m, 'pwe.assets_untrusted_dir: dalsi adresar s obsahem od uzivatelu');
        local $C->{'pwe'}->{'assets_untrusted_dir'} = '';
        ($h) = serve('/uploadfile/evil.html');
        like($h, qr/^Content-Type: text\/html/m, 'pwe.assets_untrusted_dir prazdne: vypnuto');
    }
    ($h) = serve('/static/test.bin');
    like($h, qr/^Content-Type: application\/octet-stream$/m, 'neznama pripona -> octet-stream');
    like($h, qr/^Content-disposition: attachment; filename=test\.bin$/m, 'neznama pripona -> priloha');
    (undef, undef, $rc) = serve('/static/.secret');
    is($rc, 404, 'regrese: soubor zacinajici teckou se neservíruje');
    (undef, undef, $rc) = serve('/static/neexistuje.png');
    is($rc, 404, 'neexistujici soubor -> 404');
    (undef, undef, $rc) = serve('/conf/web.conf');
    is($rc, 401, 'conf/ neni v assets_dir -> 401');

    # checkassets: hranice cesty a prazdne polozky
    my $sp = $P->getPageObject('systemPage');
    {
        local $C->{'pwe'}->{'assets_dir'} = 'static, assets/';
        is($sp->checkassets('/static/css/site.css', 'assets_dir'), 'static', 'checkassets: adresar bez lomitka');
        ok(!defined($sp->checkassets('/static-private/x.txt', 'assets_dir')), 'regrese: checkassets neporovnava jen prefix (static != static-private)');
        ok(!defined($sp->checkassets('/assetsX/x.txt', 'assets_dir')), 'regrese: checkassets - assets/ != assetsX/');
        is($sp->checkassets('assets/javascript/pwe.js', 'assets_dir'), 'assets/', 'checkassets: cesta bez uvodniho lomitka');
        is($sp->checkassets('./assets/javascript/pwe.js', 'assets_dir'), 'assets/', 'checkassets: cesta s ./');
        local $C->{'pwe'}->{'assets_dir'} = 'assets/, , static/,';
        ok(!defined($sp->checkassets('/conf/web.conf', 'assets_dir')), 'regrese: prazdna polozka seznamu nepovoli vse');
        local $C->{'pwe'}->{'assets_dir'} = '';
        ok(!defined($sp->checkassets('/conf/web.conf', 'assets_dir')), 'prazdny seznam nepovoli nic');
        local $C->{'pwe'}->{'assets_file'} = '/favicon.ico, robots.txt';
        is($sp->checkassets('/robots.txt', 'assets_file'), 'robots.txt', 'checkassets: soubor');
        is($sp->checkassets('/favicon.ico', 'assets_file'), '/favicon.ico', 'checkassets: soubor s lomitkem v conf');
        ok(!defined($sp->checkassets('/robots.txt.bak', 'assets_file')), 'regrese: checkassets - robots.txt != robots.txt.bak');
    }

    # vypis adresare
    my ($out, $c) = call('systemPage', 'folder', env => {SCRIPT_FILENAME => '/uploadfile/'});
    like($out, qr/Index of \/uploadfile\//, 'vypis adresare');
    like($out, qr/<a [^>]*href="a%20b%231\.txt">a b#1\.txt<\/a>/, 'regrese: odkaz ve vypisu je zakodovany (mezera, #)');
    like($out, qr/href="sub\/">sub\/<\/a>/, 'podadresar s lomitkem');
    unlike($out, qr/PWE file browser \(\S/, 'regrese: vypis neprozrazuje jmeno serveru');
    unlike($out, qr/Parent Directory/, 'v korenovem adresari vypisu neni odkaz o uroven vys');
    like($out, qr/evil\.html.*evil\.svg.*pic\.png/s, 'vypis je serazeny');
    like($out, qr/<div id="messenger">/, 'layout vypisu ma misto pro zpravu');
  SKIP: {
        skip('souborovy system nedovoli jmeno se znaky < >', 2) unless ($has_xssname);
        unlike($out, qr/<img src=x onerror/, 'regrese: jmeno souboru ve vypisu se neinterpretuje jako HTML');
        like($out, qr/href="%3Cimg%20src%3Dx%20onerror%3Dalert%281%29%3E\.txt">&lt;img src=x onerror=alert\(1\)&gt;\.txt<\/a>/, 'regrese: jmeno souboru je escapovane v textu i odkazu');
    }
    ($out) = call('systemPage', 'folder', env => {SCRIPT_FILENAME => '/uploadfile/sub'});
    like($out, qr/href="sub\/in\.txt">in\.txt<\/a>/, 'regrese: adresar bez koncoveho lomitka - odkazy vedou do adresare');
    like($out, qr/Parent Directory/, 'podadresar ma odkaz o uroven vys');
    unlike($out, qr/1970/, 'regrese: adresar bez koncoveho lomitka - spravne datum souboru');
    ($out, $c) = call('systemPage', 'folder', env => {SCRIPT_FILENAME => '/static/'});
    is($c, 401, 'adresar mimo assets_browse_dir -> 401');
    ($out) = call('systemPage', 'folder', env => {SCRIPT_FILENAME => '/uploadfile/"><script>x</script>/'});
    unlike($out, qr/<script>x<\/script>/, 'neexistujici adresar: nic se neodrazi');
}

# =====================================================================================================
# G. formExamples (pages-13, pages-14, templates-4)
# =====================================================================================================
{
    my $x = '<svg onload=alert(1)>&"';
    req();
    $W->setIDP('formExamples');
    my $m = $W->genTmpl('Pages/formExamples/msg.html', msg_allright => [qw(form_dump_email form_dump_fullname form_dump_checkbox form_dump_selectbox form_dump_button)], email => $x, fullname => $x, checkbox => $x, selectbox => $x, button => $x);
    unlike($m, qr/<svg/, 'regrese: msg.html neodrazi hodnoty formulare jako HTML');
    is(scalar(() = $m =~ /&lt;svg onload=alert\(1\)&gt;&amp;&quot;/g), 5, 'regrese: vsech pet hodnot je escapovanych');
    like($m, qr/<li>Jméno = &lt;svg/, 'regrese: popisek pole z rb (drive prazdny)');
    like($m, qr/alert alert-success/, 'zprava je uspesna');
    fin();

    my ($out, $rc) = call('formExamples', 'form', params => {email => '<svg onload=alert(1)>', fullname => 'a"<b>'});
    unlike($out, qr/<svg onload/, 'regrese: formExamples::form neodrazi parametry (GET)');
    like($out, qr/Email = &lt;svg onload=alert\(1\)&gt;/, 'hodnota je videt escapovana');
    like($out, qr/<input type="hidden" name="csrf_token" value="[0-9a-f]{32}"/, 'formulare POST maji skryte pole csrf_token');

    my $src = read_file("$ROOT/Pages/formExamples/formExamples.pm");
    unlike($src, qr/htaccess|mkdir/i, 'regrese: formExamples nezaklada adresar ani .htaccess mimo saveUploadFile');
    unlike($src, qr/saveUploadFile\([^;]*,\s*1\s*\)/, 'regrese: formExamples neuklada s prepisem');
}

# upload: multipart request se soubory ([pole, jmeno od klienta, obsah], ...)
sub upload_request {
    my (@files) = @_;
    my $boundary = 'PWETESTBOUNDARY';
    my $body = "--$boundary\r\nContent-Disposition: form-data; name=\"email\"\r\n\r\na\@b.cz\r\n--$boundary\r\nContent-Disposition: form-data; name=\"fullname\"\r\n\r\nJan\r\n";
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
    $U->newRequest('formExamples', 'form', undef, 1, {REMOTE_ADDR => '10.0.0.1', REQUEST_METHOD => 'POST', HTTP_HOST => 'test.local', SCRIPT_FILENAME => '/pwe.fcgi'}, $cgi);
    $S->newRequest();
    $E->{'SERVICES'}->newRequest();
    foreach my $p ($cgi->param()) { $U->setParameter($p, [$cgi->multi_param($p)]); }
    return $cgi;
}

sub upload_list {
    opendir(my $dh, "${TMP}uploadfile/") or return ();
    my @l = sort grep { !/^\./ and -f "${TMP}uploadfile/$_" } readdir($dh);
    closedir($dh);
    return @l;
}

sub upload_call {
    my ($prepare, @files) = @_;
    upload_request(@files) or return ('no-cgi', undef);
    $prepare->() if ($prepare);
    my ($out, $rc) = PWE::TestEnv::capture(sub { $P->callPageFunc('formExamples', 'form') });
    fin();
    return ($out, $rc);
}

SKIP: {
    require CGI;
    my $probe = upload_request(['file_single', 'probe.txt', 'x']);
    my $pfh   = ($probe ? $probe->param('file_single') : undef);
    fin();
    skip('CGI.pm multipart parsovani v tomto prostredi nefunguje', 20) unless (defined($pfh) and ref($pfh));

    my @before = upload_list();

    # mimo vyvojovy rezim a bez prihlaseni se nenahrava
    my ($out) = upload_call(undef, ['file_single', 'foto.png', 'PNG']);
    is_deeply([upload_list()], \@before, 'regrese: bez prihlaseni a mimo vyvojovy rezim formExamples nic neulozi');
    like($out, qr/jen ve vývojovém režimu nebo po přihlášení/, '... a vypise proc');

    # prihlaseny uzivatel smi, ale jen povolene typy
    ($out) = upload_call(sub { $U->setUid(7) }, ['file_single', 'evil.html', '<script>alert(2)</script>']);
    is_deeply([upload_list()], \@before, 'regrese: HTML soubor se pres formExamples nenahraje');
    like($out, qr/typ souboru není povolen/, '... s textem chyby rb.msg.error_file_type');
    ($out) = upload_call(sub { $U->setUid(7) }, ['file_single', 'x.php.png', 'x']);
    is_deeply([upload_list()], \@before, 'regrese: dvojita pripona se nenahraje');

    ($out) = upload_call(sub { $U->setUid(7) }, ['file_single', 'big.png', 'x' x (2 * 1048576 + 1)]);
    is_deeply([upload_list()], \@before, 'regrese: prilis velky soubor se neulozi');
    like($out, qr/příliš velký/, '... s textem chyby rb.msg.error_file_size');

    ($out) = upload_call(sub { $U->setUid(7) }, map { ['file_multiple', "f$_.png", 'x'] } (1 .. 6));
    is_deeply([upload_list()], \@before, 'regrese: prilis mnoho souboru najednou se neulozi');

    # vyvojovy rezim: ulozi pod nahodnym jmenem, existujici soubor neprepise, jmeno od klienta nevraci
    {
        local $C->{'pwe'}->{'development'} = 1;
        ($out) = upload_call(undef, ['file_single', 'pic.png', 'NOVY OBSAH']);
        my %old = map { $_ => 1 } @before;
        my @new = grep { !$old{$_} } upload_list();
        is(scalar(@new), 1, 'vyvojovy rezim: soubor ulozen');
        like($new[0] || '', qr/\A[0-9a-f]{16,}\.png\z/, 'regrese: ulozen pod nahodnym jmenem, ne pod jmenem od klienta');
        is(read_file("${TMP}uploadfile/pic.png"), "\x89PNG\r\n\x1a\nxxxx", 'regrese: existujici soubor stejneho jmena neprepsan');
        like($out, qr/\Q$new[0]\E/, 'odpoved vypisuje skutecne ulozene jmeno');

        ($out) = upload_call(undef, ['file_single', '<img src=x onerror=alert(1)>.png', 'x']);
        unlike($out, qr/<img src=x/, 'regrese: jmeno souboru od klienta se neodrazi do odpovedi');
        unlink("${TMP}uploadfile/$_") foreach (grep { !$old{$_} } upload_list());
    }
}
ok(!-e "$ROOT/uploadfile", 'regrese: upload ve formExamples nezaklada adresar v pracovnim adresari procesu (koren enginu)');

# =====================================================================================================
# H. sablony: filtry, href.tmpl, CSRF, messenger, automaticke promenne
# =====================================================================================================
req();
{
    is($W->genTmpl(q{[% v | js %]}, v => qq{a'b"c\\d\n</script>&\x{e2}\x{80}\x{a8}`\${x}}), q{a\u0027b\u0022c\\\\d\u000a\u003c/script\u003e\u0026\u2028\u0060\u0024{x}}, 'filtr js: retezec bezpecny v JS i v HTML atributu');
    is($W->genTmpl(q{[% v | json %]}, v => qq{a"b</script>\n}), q{"a\"b\u003c/script\u003e\n"}, 'filtr json: retezec');
    is($W->genTmpl(q{[% d.json %]}, d => {b => [1, 'x<y'], a => undef}), q{{"a":null,"b":[1,"x\u003cy"]}}, 'vmetoda json: hash');
    is($W->genTmpl(q{[% l.json %]|[% s.json %]}, l => ['&'], s => 'x'), q{["\u0026"]|"x"}, 'vmetoda json: pole a skalar');
    is($W->genTmpl(q{[% v | attr %]}, v => q{a"b'c<d>&`}), q{a&quot;b&#39;c&lt;d&gt;&amp;&#96;}, 'filtr attr');

    # href.tmpl
    my $evil = q{pwe.fcgi?page=x&q=a');alert(1);//"><script>x</script>};
    my $a = $W->genTmpl('templates/href.tmpl', href => $evil, ajaxjson => 1);
    unlike($a, qr/<script>/, 'regrese: href.tmpl (ajaxjson) nepropusti HTML');
    unlike($a, qr/replaceHTML\('/, 'regrese: href.tmpl - adresa uz neni uvnitr retezce JavaScriptu');
    like($a, qr/data-pwe-href="pwe\.fcgi\?page=x&amp;q=a&#39;\);alert\(1\);\/\/&quot;&gt;&lt;script&gt;x&lt;\/script&gt;"/, 'href.tmpl: adresa v atributu data-pwe-href, escapovana');
    like($a, qr/onclick="replaceHTML\(this\.getAttribute\(&#39;data-pwe-href&#39;\),\$\(this\)\); return false;" href=""/, 'href.tmpl (ajaxjson): volani replaceHTML');
    $a = $W->genTmpl('templates/href.tmpl', href => $evil, ajaxhtml => 1, dst => q{$('#d')});
    unlike($a, qr/<script>|replaceHTMLSimple\('/, 'regrese: href.tmpl (ajaxhtml) nepropusti HTML ani adresu do JS');
    like($a, qr/replaceHTMLSimple\(this\.getAttribute\(&#39;data-pwe-href&#39;\),\$\(this\),\$\(&#39;#d&#39;\)\); return false;/, 'href.tmpl (ajaxhtml): dst zustava vyrazem JavaScriptu');
    $a = $W->genTmpl('templates/href.tmpl', href => q{x" onmouseover="alert(1)});
    like($a, qr/\A\s*href="x&quot; onmouseover=&quot;alert\(1\)"\s*\z/, 'regrese: href.tmpl (bezny odkaz) neunikne z atributu');
    like($W->genTmpl('templates/href.tmpl', href => 'pwe.fcgi?page=x&func=y'), qr/\A\s*href="pwe\.fcgi\?page=x&amp;func=y"\s*\z/, 'href.tmpl: bezny odkaz');
    like($W->genTmpl('templates/href.tmpl', href => 'pwe.fcgi?page=x', ajaxjson => 1, src => q{$("#s")}), qr/getAttribute\(&#39;data-pwe-href&#39;\),\$\(&quot;#s&quot;\)\)/, 'href.tmpl: src');

    # CSRF
    my $token = $U->csrfToken();
    like($token, qr/\A[0-9a-f]{32}\z/, 'csrfToken z Libs::User');
    is($W->genTmpl('[% csrf_token %]'), $token, 'promenna sablon csrf_token');
    is($W->genTmpl('templates/csrf.html'), qq{<input type="hidden" name="csrf_token" value="$token" />}, 'templates/csrf.html: skryte pole');
    is($W->genTmpl('[% csrf_token %]', csrf_token => 'vlastni'), 'vlastni', 'csrf_token predany volajicim ma prednost (weby s vlastnim tokenem)');
    like($W->genTmpl('templates/meta.html'), qr/<meta name="csrf-token" content="$token">/, 'templates/meta.html: token pro pwe.js');

    # messenger: neznamy klic se escapuje
    my $m = $W->genTmpl('templates/messenger.html', msg_error => ['<i>x</i>']);
    unlike($m, qr/<i>x<\/i>/, 'regrese: neznamy klic zpravy se nevypise jako HTML');
    like($m, qr/\[msg\.&lt;i&gt;x&lt;\/i&gt;\]/, 'neznamy klic je videt escapovany');
    $m = $W->genTmpl('templates/messenger.html', msg_allright => ['"><b>']);
    unlike($m, qr/"><b>/, 'regrese: neznamy klic uspesne zpravy se escapuje');
    like($W->genTmpl('templates/messenger.html', msg_error => ['k'], msg => {k => '<b>tucne</b>'}), qr/<li><b>tucne<\/b><\/li>/, 'texty zprav zustavaji HTML (kontrakt)');
}
fin();

# automaticke promenne z requestu
req(env => {REQUEST_URI => "/x?a=<b>&c=\"d\"'e`\x01 f", HTTP_REFERER => 'http://x/"><script>1</script>'});
is($W->genTmpl('[% request_uri %]'), '/x?a=%3Cb%3E&c=%22d%22%27e%60%01%20f', 'regrese: request_uri ma nebezpecne znaky zakodovane');
unlike($W->genTmpl('[% http_referer %]'), qr/[<>"]/, 'regrese: http_referer ma nebezpecne znaky zakodovane');
fin();
req(env => {REQUEST_URI => '/a/b?x=1&y=%20z'});
is($W->genTmpl('[% request_uri %]'), '/a/b?x=1&y=%20z', 'bezna request_uri beze zmeny');
is($W->genTmpl('[% http_referer %]'), 'http://test.local/', 'http_referer bez hlavicky Referer = adresa webu (drive holy host)');
like($W->genTmpl('[% start_time %]'), qr/\A\d+\z/, 'start_time ma hodnotu i bez APACHE_START_TIME');
is($W->genTmpl('[% lang_code %]'), 'cs', 'lang_code pro CZE');
fin();

# random_number neni z rand()
{
    req();
    srand(4242);
    my $n1 = $W->genTmpl('[% random_number %]');
    is($W->genTmpl('[% random_number %]'), $n1, 'random_number je v ramci requestu stejne');
    fin();
    req();
    srand(4242);
    my $n2 = $W->genTmpl('[% random_number %]');
    fin();
    like($n1, qr/\A\d+\z/, 'random_number je cislo');
    isnt($n1, $n2, 'regrese: random_number neprozrazuje vystup rand() (stejny seed -> jine cislo)');
}

# =====================================================================================================
# I. genTmpl: inline sablony, PERL bloky, resource bundle, cache
# =====================================================================================================
req();
{
    is($W->genTmpl('Ahoj [% name %]', name => 'svete'), 'Ahoj svete', 'inline sablona');
    is($W->genTmpl(\'x[% v %]', v => 1), 'x1', 'inline sablona jako odkaz na skalar');
    is($W->genTmpl('Ahoj [% name %]', name => 'podruhe'), 'Ahoj podruhe', 'inline sablona z cache s jinymi promennymi');
    $W->setMessenger('Ulozeno do souboru report.html');
    is($U->getMessenger(), 'Ulozeno do souboru report.html', 'regrese: text koncici .html neni cesta k sablone');
    is($W->getMessenger(), undef, 'Libs::Web::getMessenger existuje (deleguje na Libs::User)');
    $W->setMessenger('M1');
    is($W->getMessenger(), 'M1', 'getMessenger vraci zpravu');

    # cache inline sablon je omezena
    $W->genTmpl("n$_ [% v %]", v => 1) foreach (1 .. 400);
    ok(scalar(keys %{$W->{'inline_cache'} || {}}) <= 200, 'cache inline sablon ma strop') or diag(scalar(keys %{$W->{'inline_cache'} || {}}));

    # PERL bloky v inline sablonach lze vypnout
    is($W->genTmpl('a[% PERL %]print "P";[% END %]b'), 'aPb', 'vychozi: PERL blok v inline sablone funguje (kompatibilita)');
    {
        local $C->{'tmpl'}->{'evalperl_inline'} = 0;
        my $marker = "${TMP}ramdisk/evalperl.$$";
        my $o = $W->genTmpl(qq{a[% PERL %]open(my \$f, '>', '$marker'); print "PWNED";[% END %]b});
        ok(!-e $marker, 'regrese: tmpl.evalperl_inline = 0 - PERL blok v inline sablone se nespusti');
        unlike($o, qr/PWNED/, '... a nic nevypise');
        $W->setMessenger('Ulozeno: [% PERL %]print "PWNED"[% END %]');
        unlike($U->getMessenger() || '', qr/PWNED/, 'regrese: ani pres setMessenger');
        is($W->genTmpl('Ahoj [% name %]', name => 'svete'), 'Ahoj svete', 'evalperl_inline = 0: bezna inline sablona funguje');
        like($W->genTmpl('[% INCLUDE templates/niceprice.tmpl price=1234.5 round=2 currency="Kc" %]'), qr/1 234\.50 <span[^>]*>Kc<\/span>/, 'niceprice.tmpl funguje i bez PERL bloku (z inline sablony)');
        is($W->genTmpl('[% PROCESS templates/taxprice.tmpl tax=21 price=121 round=1 %][% taxprice %]'), '21.0', 'taxprice.tmpl funguje i bez PERL bloku');
        like($W->genTmpl('Pages/formExamples/form.html', method => 'POST', formid => 'f'), qr/<form/, 'souborove sablony nejsou dotcene');
    }
    like($W->genTmpl('templates/niceprice.tmpl', price => 1234.5, round => 2, currency => 'Kc'), qr/\A\s*1 234\.50 <span style="text-transform: none !important;">Kc<\/span>\s*\z/, 'niceprice.tmpl: stejny vystup jako drive');
    like($W->genTmpl('templates/niceprice.tmpl', price => 1234567, round => 0, currency => 'Kc', point => '.'), qr/1\.234\.567,- <span/, 'niceprice.tmpl: round 0 a vlastni oddelovac');
    like($W->genTmpl('templates/niceprice.tmpl', price => 1234, round => 0, currency => 'Kc', point => '5'), qr/1 234,-/, 'regrese: niceprice.tmpl - cislice jako oddelovac nezacykli render');
    is($W->genTmpl('[% SET dan = 0 %][% PROCESS templates/taxprice.tmpl tax=21 price=121 round=2 outputname="dan" %][% dan %]'), '21.00', 'taxprice.tmpl: outputname');
    is($W->genTmpl('[% PROCESS templates/taxprice.tmpl price=121 %][% taxprice %]'), '21.00', 'taxprice.tmpl: vychozi hodnoty');
    {
        local $C->{'pwe'}->{'development'} = 1;
        my $d = $W->genTmpl('templates/DumpData.tmpl', tajne => '<b>X1', deep => {a => {b => {c => {d => {e => {f => {g => {h => {i => 'HLUBOKO'}}}}}}}}});
        like($d, qr/&lt;b&gt;X1/, 'DumpData.tmpl: vypis escapovany');
        unlike($d, qr/HLUBOKO/, 'DumpData.tmpl: omezena hloubka vypisu');
    }

    # vnoreny render nesmi rozbit promenne vnejsiho
    is($W->genTmpl('[% inner() %][% INCLUDE b %][% BLOCK b %][% a %][% END %]', a => 'A', inner => sub { $W->genTmpl('[% b %]', b => 'B') }), 'BA', 'regrese: vnoreny genTmpl nerozbije promenne vnejsiho renderu');
    is($W->genTmpl('x[% a %][% b %]x'), 'xx', '... a nic nepretece do dalsiho renderu');

    # resource bundle: jednou za render, bez bilych znaku
    my $count = 0;
    write_file("${TMP}ramdisk/rbcount.tmpl", "[% CALL counter %]\n[% SET rb.t31 = \"text\" %]\n\n");
    $W->addResourceBundlePagePath('formExamples', 'CZE', 'ramdisk/rbcount.tmpl');
    my $o = $W->genTmpl('[% PROCESS templates/resource_bundle.tmpl %][% rb.t31 %][% INCLUDE templates/messenger.html msg_error=["k"] msg={k="v"} %]', counter => sub { $count++; return ''; });
    is($count, 1, 'regrese: resource bundle se v jednom renderu vyhodnoti jednou (drive pri kazdem PROCESS)');
    like($o, qr/\Atext\s*<div/, 'regrese: PROCESS resource_bundle.tmpl nevypisuje bile znaky pred textem');
    $count = 0;
    $W->genTmpl('[% PROCESS templates/resource_bundle.tmpl %][% PROCESS templates/resource_bundle.tmpl rb_reload=1 %]', counter => sub { $count++; return ''; });
    is($count, 2, 'rb_reload=1 vynuti nove vyhodnoceni');
    $count = 0;
    $W->genTmpl('[% PROCESS templates/resource_bundle.tmpl %]', counter => sub { $count++; return ''; });
    $W->genTmpl('[% PROCESS templates/resource_bundle.tmpl %]', counter => sub { $count++; return ''; });
    is($count, 2, 'kazdy render vyhodnocuje bundle znovu (texty mohou zaviset na promennych renderu)');
    is($W->genTmpl('[% PROCESS templates/resource_bundle.tmpl %][% rb.h1 %]'), 'Jak na formuláře', 'text z rb stranky pres inline sablonu');
    $W->delResourceBundlePagePaths('zz');

    # sablona .tmpl si drzi konce radku i kdyz ji driv prelozil objekt pro .html (sdilena cache na disku)
    write_file("${TMP}ramdisk/ws.tmpl",      "a\n[% x %]\nb\n");
    write_file("${TMP}ramdisk/ws_wrap.html", "[% INCLUDE ramdisk/ws.tmpl %]");
    $W->genTmpl('ramdisk/ws_wrap.html', x => 1);
    is($W->genTmpl('ramdisk/ws.tmpl', x => 1), "a\n1\nb\n", 'regrese: .tmpl prelozena nejdriv z .html sablony neztrati konce radku');

    # tmpl.cache = 0 vypina zapis prelozenych sablon
    {
        local $C->{'tmpl'}->{'cache'} = 0;
        my $t    = $W->genTemplateObject('t31_probe' => 1);
        my $prov = $t->context->load_templates->[0];
        ok(!$prov->{'COMPILE_DIR'} && !$prov->{'COMPILE_EXT'}, 'regrese: tmpl.cache = 0 nezapisuje prelozene sablony na disk');
    }
    {
        my $t    = $W->genTemplateObject('t31_probe2' => 1);
        my $prov = $t->context->load_templates->[0];
        ok($prov->{'COMPILE_DIR'} && $prov->{'COMPILE_EXT'}, 'tmpl.cache = 1: prelozene sablony se ukladaji');
    }
}
fin();

# prettyhtml nesmi menit obsah pre/textarea/script
req();
{
    local $C->{'pwe'}->{'prettyhtml'} = 1;
    my $src = "<body><p>a</p>\n<p>b</p>\n<textarea><b>x</b>\n  <i>y</i></textarea>\n<pre><a>1</a>\n<a>2</a></pre>\n<script>var a = '<b>';\n// komentar <x>\nvar b = 2;</script>\n</body></html>";
    my $o = PWE::TestEnv::capture(sub { $W->printHtmlLayout(layout_body => \$src) });
    like($o, qr/<p>a<\/p> ?<p>b<\/p>/, 'prettyhtml: bile znaky mezi znackami se zjednodusi');
    like($o, qr/<textarea><b>x<\/b>\n  <i>y<\/i><\/textarea>/, 'regrese: prettyhtml nemeni obsah textarea');
    like($o, qr/<pre><a>1<\/a>\n<a>2<\/a><\/pre>/, 'regrese: prettyhtml nemeni obsah pre');
    like($o, qr/\/\/ komentar <x>\nvar b = 2;/, 'regrese: prettyhtml nemeni obsah script');
    like($o, qr/<\/html>\n\z/, 'prettyhtml: zalomeni za </html>');
}
fin();

# =====================================================================================================
# J. nove API: url, absUrl, setMeta, AJAX bez obsahu, vzhledy
# =====================================================================================================
req();
{
    is($W->url(), 'pwe.fcgi', 'url() bez parametru');
    is($W->url(page => 'ukoly', func => 'detail', id => 5, q => 'a b&c=d/é'), 'pwe.fcgi?page=ukoly&func=detail&id=5&q=a%20b%26c%3Dd%2F%C3%A9', 'url(): page, func, dalsi parametry podle abecedy, hodnoty zakodovane');
    is($W->url(func => 'x', page => 'p', tag => ['a', 'b'], nic => undef), 'pwe.fcgi?page=p&func=x&tag=a&tag=b', 'url(): pole = opakovany parametr, undef se vynecha');
    is($W->genTmpl(q{[% pwe.url(page='x', id='1&2') %]}), 'pwe.fcgi?page=x&id=1%262', 'pwe.url() v sablone');
    is($W->absUrl(page => 'x'), 'http://test.local/pwe.fcgi?page=x', 'absUrl(): adresa z aktualniho requestu');
    is($W->absUrl('static/a.png'), 'http://test.local/static/a.png', 'absUrl(cesta)');
    is($W->absUrl('/static/a.png'), 'http://test.local/static/a.png', 'absUrl(/cesta)');
    is($W->absUrl(), 'http://test.local/', 'absUrl() = koren webu');
    is($W->genTmpl(q{[% pwe.abs_url(page='x') %]}), 'http://test.local/pwe.fcgi?page=x', 'pwe.abs_url() v sablone');
    {
        local $C->{'http'}->{'base_url'} = 'https://www.example.cz';
        is($W->absUrl(page => 'x'), 'https://www.example.cz/pwe.fcgi?page=x', 'absUrl(): http.base_url se schematem ma prednost pred hlavickou Host');
        local $C->{'http'}->{'http_host_path'} = '/shop/';
        is($W->absUrl(page => 'x'), 'https://www.example.cz/shop/pwe.fcgi?page=x', 'absUrl(): http.http_host_path');
    }
}
fin();
{
    # mimo HTTP request (cron): host z http.base_url, schema z http.base_scheme
    $U->newRequest('formExamples', 'default', undef, 0, {}, undef);
    is($W->absUrl(page => 'x'), 'https://test.local/pwe.fcgi?page=x', 'absUrl() mimo request: http.base_url + vychozi https');
    {
        local $C->{'http'}->{'base_scheme'} = 'http';
        is($W->absUrl(page => 'x'), 'http://test.local/pwe.fcgi?page=x', 'absUrl() mimo request: http.base_scheme');
    }
    $U->flush();
}

req();
{
    my $meta = $W->genTmpl('templates/meta.html');
    like($meta, qr/<meta name="description" content="popis webu">/, 'meta.html: vychozi popis z konfigurace');
    like($meta, qr/<meta name="keywords" content="klic">/, 'meta.html: klicova slova z konfigurace');
    unlike($meta, qr/canonical|robots|og:/, 'meta.html: nic navic bez setMeta');
    $W->setMeta(title => 'Titul "A"', description => 'Popis <b>', canonical => $W->absUrl(page => 'x'), robots => 'noindex', og => {image => 'http://x/i.png', type => 'article'});
    $meta = $W->genTmpl('templates/meta.html');
    like($meta, qr/<meta name="description" content="Popis &lt;b&gt;">/, 'setMeta: popis (escapovany)');
    like($meta, qr/<link rel="canonical" href="http:\/\/test\.local\/pwe\.fcgi\?page=x">/, 'setMeta: canonical');
    like($meta, qr/<meta name="robots" content="noindex">/, 'setMeta: robots');
    like($meta, qr/<meta property="og:image" content="http:\/\/x\/i\.png">/, 'setMeta: og:image');
    like($meta, qr/<meta property="og:title" content="Titul &quot;A&quot;">/, 'setMeta: og:title z titulku');
    like(scalar PWE::TestEnv::capture(sub { $W->printHtmlHeader() }), qr/<title>Titul &quot;A&quot;<\/title>/, 'layout enginu: titulek ze setMeta');
    like(scalar PWE::TestEnv::capture(sub { $W->printHtmlHeader(title => 'Jiny') }), qr/<title>Jiny<\/title>/, 'layout enginu: predany titulek ma prednost');
    is($W->getMeta()->{'robots'}, 'noindex', 'getMeta');
    $W->flush();
    unlike($W->genTmpl('templates/meta.html'), qr/canonical|robots/, 'flush() metadata vynuluje');

    # AJAX odpoved bez obsahu
    is($W->renderReplaceJSON(), '{"REPLACE":[]}', 'regrese: AJAX odpoved bez obsahu je platna struktura (ne null)');
    is(scalar PWE::TestEnv::capture(sub { $W->printAjaxLayout() }), '{"REPLACE":[]}', 'printAjaxLayout() bez argumentu');
    $W->flush();
}
fin();

# Sites::Responsive: uplna fasada
{
    req(page => 'responsive');
    my $R = $S->getSiteObject('Responsive');
    ok(ref($R), 'vzhled Responsive nacten');
    ok(Sites::Responsive::Responsive->can('KOMODO'), 'regrese: Sites::Responsive ma blok KOMODO');
    ok(Sites::Responsive::Responsive->can('AUTOLOAD'), 'regrese: Sites::Responsive ma AUTOLOAD');
    ok(Pages::responsive::responsive->can('KOMODO'), 'regrese: stranka responsive ma blok KOMODO');
    ok(eval { $R->setMessenger('zprava <b>R</b>'); 1 }, 'regrese: Sites::Responsive deleguje setMessenger') or diag($@);
    ok(eval { $R->existMessenger() }, 'regrese: Sites::Responsive deleguje existMessenger');
    is(eval { $R->getIDP() }, 'unknownidp', 'Sites::Responsive deleguje getIDP');
    is(eval { $R->url(page => 'x') }, 'pwe.fcgi?page=x', 'Sites::Responsive deleguje nove metody (url)');
    is($S->getSiteObject('Default')->url(page => 'x'), 'pwe.fcgi?page=x', 'Sites::Default deleguje nove metody (url)');
    my ($out) = PWE::TestEnv::capture(sub { $P->callPageFunc('responsive', 'default') });
    like($out, qr/zprava <b>R<\/b>/, 'regrese: layout Responsive zobrazi zpravu (drive ji spotreboval a nezobrazil)');
    like($out, qr/<iframe [^>]*src="pwe\.fcgi"/, 'regrese: stranka responsive nevklada hlavicku Host do iframe');
    like($out, qr/href="\/assets\/css\/responsive\.css"/, 'layout Responsive: assety od korene webu');
    fin();
    ($out) = call('responsive', 'default', env => {HTTP_HOST => 'a"onload="alert(1)'});
    unlike($out, qr/a"onload=/, 'regrese: neplatna hlavicka Host se do stranky nedostane');
}

# ajaxExamples: ukazky chyb vraci 400 (ne 500)
{
    my ($out, $rc) = call('ajaxExamples', 'replaceHTMLError');
    is($rc, 400, 'ajaxExamples: ukazka chybnych hodnot vraci 400');
    ($out, $rc) = call('ajaxExamples', 'default');
    like($out, qr/data-pwe-href="pwe\.fcgi\?page=ajaxExamples&amp;func=replaceHTML"/, 'ajaxExamples: odkazy pres href.tmpl');
}

# =====================================================================================================
# K. stranka css (pages-15, pages-16)
# =====================================================================================================
{
    my ($out, $rc) = call('css', 'default');
    like($out, qr/^Content-Type: text\/css; charset=UTF-8$/m, 'css: hlavicka');
    unlike($out, qr/^Set-Cookie:/m, 'regrese: stranka css neposila session cookie (odpoved je cacheovatelna)');
    like($out, qr/color: #123456/, 'css: obsah statickeho souboru');
    ok(!defined($rc), 'regrese: akce default stranky css konci prikazem return (nevraci hodnotu prikazu print)');
    {
        local $C->{'css'}->{'static_css'} = '/static/css/neni.css';
        ($out, $rc) = call('css', 'default');
        is($rc, 404, 'regrese: chybejici soubor CSS -> 404');
        is($out, '', '... bez rozepsane odpovedi 200');
    }

    # rezim scss: prekladac se spousti bez shellu a jen kdyz je zdroj novejsi nez vystup
    my $counter = "${TMP}ramdisk/sass.count";
    write_file("${TMP}fakesass.sh", "#!/bin/sh\necho run >> '$counter'\nfor a in \"\$@\"; do last=\"\$a\"; done\ncat \"\$last\"\n");
    chmod(0755, "${TMP}fakesass.sh");
    local $C->{'css'}->{'src_css'}  = 'scss';
    local $C->{'css'}->{'scss_bin'} = "${TMP}fakesass.sh --style=compressed";
    ($out, $rc) = call('css', 'default');
    like($out, qr/a \{ b: c \}/, 'scss: vystup prekladace');
    ok(-s "${TMP}static/css/gen.css", 'scss: vysledek ulozen do css.scss_out');
    ($out) = call('css', 'default');
    like($out, qr/a \{ b: c \}/, 'scss: druhy request vraci stejny obsah');
    my $runs = (-f $counter ? scalar(split(/\n/, read_file($counter))) : 0);
    is($runs, 1, 'regrese: prekladac SCSS se nespousti pri kazdem requestu');
    my $future = time() + 5;
    utime($future, $future, "${TMP}static/scss/site.scss");
    ($out) = call('css', 'default');
    $runs = scalar(split(/\n/, read_file($counter)));
    is($runs, 2, 'scss: zmena zdroje vyvola novy preklad');
    {
        local $C->{'css'}->{'scss_bin'} = "${TMP}neexistuje-sass";
        $future += 5;
        utime($future, $future, "${TMP}static/scss/site.scss");
        ($out, $rc) = call('css', 'default');
        like($out, qr/a \{ b: c \}/, 'regrese: selhani prekladace neprepise vystup prazdnym souborem (posle se posledni dobry)');
        ok(-s "${TMP}static/css/gen.css", '... a soubor zustava');
    }
    {
        local $C->{'css'}->{'scss_src'} = '/static/scss/site.scss; echo PWNED > ' . "${TMP}ramdisk/pwned";
        ($out, $rc) = call('css', 'default');
        ok(!-e "${TMP}ramdisk/pwned", 'regrese: cesta ke zdroji SCSS nejde pres shell');
    }

    # locale prekladace: zdroje webu jsou v UTF-8, ale request FastCGI zadne locale nenese a Ruby Sass
    # bez nej cte zdroj jako US-ASCII (diakritika = "Invalid US-ASCII character" a stranka css vraci 500)
    my $seen = "${TMP}ramdisk/sass.locale";
    write_file("${TMP}envsass.sh", "#!/bin/sh\nprintf '%s|%s|%s' \"\$LC_ALL\" \"\$LC_CTYPE\" \"\$LANG\" > '$seen'\nfor a in \"\$@\"; do last=\"\$a\"; done\ncat \"\$last\"\n");
    chmod(0755, "${TMP}envsass.sh");
    my $compile = sub {
        my (%env) = @_;
        local $C->{'css'}->{'scss_bin'} = "${TMP}envsass.sh";
        local %ENV = %ENV;
        delete @ENV{qw(LC_ALL LC_CTYPE LANG)};
        $ENV{$_} = $env{$_} foreach (keys %env);
        unlink($seen);
        $future += 5;
        utime($future, $future, "${TMP}static/scss/site.scss");
        my @r = call('css', 'default');
        return ((-f $seen ? read_file($seen) : 'prekladac se nespustil'), @r);
    };
    is(($compile->())[0], 'C.UTF-8||', 'regrese: prekladac SCSS bez locale dostane LC_ALL=C.UTF-8');
    is(($compile->(LANG => 'C'))[0], 'C.UTF-8||C', 'regrese: locale C (ASCII) se pro prekladac zmeni na C.UTF-8');
    is(($compile->(LC_ALL => 'POSIX', LANG => 'cs_CZ.UTF-8'))[0], 'C.UTF-8||cs_CZ.UTF-8', '... i kdyz ho urcuje LC_ALL=POSIX');
    is(($compile->(LC_ALL => '', LANG => 'C'))[0], 'C.UTF-8||C', '... a prazdne LC_ALL se nepocita');
    is(($compile->(LANG => 'cs_CZ.UTF-8'))[0], '||cs_CZ.UTF-8', 'nastavene locale UTF-8 zustava');
    is(($compile->(LC_CTYPE => 'cs_CZ.ISO-8859-2', LANG => 'C'))[0], '|cs_CZ.ISO-8859-2|C', 'locale s jinou znakovou sadou se nemeni');
    is(($compile->(LC_ALL => 'en_US.UTF-8', LANG => 'C'))[0], 'en_US.UTF-8||C', 'LC_ALL ma prednost pred LANG');
    {
        my %before = map { $_ => $ENV{$_} } qw(LC_ALL LC_CTYPE LANG);
        local $C->{'css'}->{'scss_bin'} = "${TMP}envsass.sh";
        $future += 5;
        utime($future, $future, "${TMP}static/scss/site.scss");
        call('css', 'default');
        is_deeply({map { $_ => $ENV{$_} } qw(LC_ALL LC_CTYPE LANG)}, \%before, 'locale procesu enginu se prekladem nemeni');
    }

    # skutecny prekladac (v image je /usr/bin/sass = Ruby Sass): zdroj s diakritikou v komentari i v hodnote
  SKIP: {
        my $default = (read_file("$ROOT/Pages/css/css.pm") =~ /getValue\("css", "scss_bin", "([^"]+)"\)/)[0];
        my ($bin) = split(/\s+/, (defined($default) ? $default : ''));
        skip('skutecny prekladac SCSS (vychozi css.scss_bin) v tomto prostredi neni', 5) unless (defined($bin) and -x $bin);
        make_path("${TMP}static/scss-real");
        write_file("${TMP}static/scss-real/_cast.scss", "// \xc4\x8d\xc3\xa1st importovan\xc3\xa1 z hlavn\xc3\xadho souboru\n\@mixin okraj(\$r) { border-radius: \$r; }\n");
        write_file("${TMP}static/scss-real/web.scss",
            "// P\xc5\x99\xc3\xadli\xc5\xa1 \xc5\xbelu\xc5\xa5ou\xc4\x8dk\xc3\xbd k\xc5\xaf\xc5\x88 (koment\xc3\xa1\xc5\x99 s diakritikou)\n\@import \"cast\";\n\$barva: #336699;\n"
              . ".karta { color: \$barva; \@include okraj(3px); &::before { content: \"\xc5\xbdlu\xc5\xa5ou\xc4\x8dk\xc3\xbd k\xc5\xaf\xc5\x88\"; } }\n");
        local $C->{'css'}->{'scss_bin'} = $default;
        local $C->{'css'}->{'scss_src'} = '/static/scss-real/web.scss';
        local $C->{'css'}->{'scss_out'} = '/static/css/real.css';
        local %ENV = %ENV;
        delete @ENV{qw(LC_ALL LC_CTYPE LANG)};
        ($out, $rc) = call('css', 'default');
        ok(!(defined($rc) and $rc =~ /\A[45]\d\d\z/), 'regrese: SCSS s diakritikou se skutecnym prekladacem neskonci chybou') or diag("rc=$rc");
        like($out, qr/^Content-Type: text\/css; charset=UTF-8$/m, '... odpoved je CSS');
        like($out, qr/\.karta\{color:#369;border-radius:3px\}/, '... prelozene (promenna, import, mixin)');
        like($out, qr/content:"\xc5\xbdlu\xc5\xa5ou\xc4\x8dk\xc3\xbd k\xc5\xaf\xc5\x88"/, '... a text s diakritikou je ve vystupu v UTF-8');
        ok(-s "${TMP}static/css/real.css", '... vysledek je ulozen');
    }
}

# =====================================================================================================
# L. pwe.js (staticka kontrola zdroje)
# =====================================================================================================
{
    my $js = read_file("$ROOT/assets/javascript/pwe.js");
    ok($js !~ qr/\$\.ajaxSetup\s*\(/, 'regrese: pwe.js nemeni globalni nastaveni $.ajaxSetup (data formulare unikala do dalsich requestu)');
    ok($js =~ qr/encodeURIComponent\(/, 'regrese: pwe.js koduje jmeno a hodnotu tlacitka');
    ok($js !~ qr/btn\.attr\("name"\)\s*\+\s*"="\s*\+\s*btn\.attr\("value"\)/, 'regrese: tlacitko se nepripojuje nezakodovane');
    ok($js =~ qr/csrf_token/, 'pwe.js pridava csrf_token');
    my ($ajax_url) = ($js =~ /^function pweAjaxUrl\(url\) \{(.*?)^\}/ms);
    ok((defined($ajax_url) and $ajax_url !~ /csrf/i), 'pwe.js nepise token do adresy AJAX odkazu (jen hlavicka X-CSRF-Token)');
    ok($js =~ /token && method !== "GET"/, 'pwe.js: formular GET token do adresy neprida');
    ok($js =~ qr/meta\[name="csrf-token"\]/, 'pwe.js cte token z <meta name="csrf-token">');
    ok($js !~ qr/#DATA_DUMPER"\)\.html\(/, 'regrese: pwe.js nevklada odpoved do #DATA_DUMPER jako HTML');
    ok($js =~ qr/application\\\/json/, 'pwe.js prijima application/json i text/xml');
    ok($js =~ qr/contentType\s*=\s*false/, 'regrese: multipart formular se posila s hranici (contentType false)');
    foreach my $fn (qw(replaceHTMLSimple replaceHTML getAjaxAppender AjaxFormAppender scrollToMessenger)) {
        ok($js =~ /^function \Q$fn\E\(/m, "pwe.js: funkce $fn zustava");
    }
    my $opens  = () = $js =~ /\{/g;
    my $closes = () = $js =~ /\}/g;
    is($opens, $closes, 'pwe.js: slozene zavorky jsou sparovane');
    my $po = () = $js =~ /\(/g;
    my $pc = () = $js =~ /\)/g;
    is($po, $pc, 'pwe.js: kulate zavorky jsou sparovane');
}

# =====================================================================================================
# M. konvence: rb soubory enginu konci prazdnym radkem, sablony hlavicek
# =====================================================================================================
{
    my @rb = (glob("$ROOT/Pages/*/rb*.tmpl"), glob("$ROOT/Sites/*/rb*.tmpl"));
    ok(scalar(@rb) >= 14, 'rb soubory stranek a vzhledu enginu nalezeny');
    my @bad = grep { read_file($_) !~ /\n\n\z/ } @rb;
    is_deeply(\@bad, [], 'rb soubory stranek a vzhledu enginu konci prazdnym radkem');
    foreach my $page (qw(errorPage formExamples ajaxExamples responsive systemPage)) {
        ok(-f "$ROOT/Pages/$page/rb.tmpl" && -f "$ROOT/Pages/$page/rb_EN.tmpl", "stranka $page ma rb.tmpl i rb_EN.tmpl");
    }
    my %keys;
    foreach my $f ("$ROOT/Pages/errorPage/rb.tmpl", "$ROOT/Pages/errorPage/rb_EN.tmpl") {
        my $c = read_file($f);
        $keys{$f} = [sort ($c =~ /SET (rb\.[\w.]+)/g)];
    }
    is_deeply($keys{"$ROOT/Pages/errorPage/rb_EN.tmpl"}, $keys{"$ROOT/Pages/errorPage/rb.tmpl"}, 'errorPage: rb.tmpl a rb_EN.tmpl maji stejne klice');
    foreach my $code (400, 401, 403, 404, 405, 429, 500, 503) {
        ok((grep { $_ eq "rb.msg.error_$code" } @{$keys{"$ROOT/Pages/errorPage/rb.tmpl"}}), "errorPage: text rb.msg.error_$code");
    }
    %keys = ();
    foreach my $f ("$ROOT/Pages/formExamples/rb.tmpl", "$ROOT/Pages/formExamples/rb_EN.tmpl") {
        my $c = read_file($f);
        my @k = ($c =~ /SET (rb\.[\w.]+)/g);
        my %seen;
        is_deeply([grep { $seen{$_}++ } @k], [], 'formExamples: zadny klic neni v ' . ($f =~ /EN/ ? 'rb_EN.tmpl' : 'rb.tmpl') . ' dvakrat');
        $keys{$f} = [sort @k];
    }
    is_deeply($keys{"$ROOT/Pages/formExamples/rb_EN.tmpl"}, $keys{"$ROOT/Pages/formExamples/rb.tmpl"}, 'formExamples: rb.tmpl a rb_EN.tmpl maji stejne klice');
    foreach my $k (qw(error_file_type error_file_size error_file_count error_file_write error_file_is_exist error_parameter_is_empty)) {
        ok((grep { $_ eq "rb.msg.$k" } @{$keys{"$ROOT/Pages/formExamples/rb.tmpl"}}), "formExamples: text rb.msg.$k");
    }
}

done_testing();
