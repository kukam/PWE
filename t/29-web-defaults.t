#!/usr/bin/env perl
# Bezpecne vychozi hodnoty noveho webu. Kostra webu je v docs/23-kostra-webu.md (weby mujweb bez databaze,
# mujweb-db s databazi, mujweb-ucty s ucty uzivatelu, mujweb-identita s prihlasenim pres sluzbu); test z ni weby sestavi a overi:
#   - vyvojovy rezim se zapina prisne a nikdo v nem bez nej nedostava skupinu admin,
#   - bezpecnostni funkce enginu jsou v conf/web.conf zapnute a za behu funguji (CSRF, cookie, hlavicky,
#     metody HTTP, UTF-8, health endpoint, staticke soubory bez session),
#   - .gitignore a .htaccess nezverejni hesla ani data, DBI trace je vypnuty, sablony escapuji,
#   - kroky migrace databaze a vychozi hodnoty uctu,
#   - kostry modulu v dokumentaci (docs/04, 07, 08, 09, AGENTS.md) se zkompiluji.
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Basename qw(dirname);
use File::Find ();
use File::Path qw(remove_tree make_path);
use lib "$FindBin::Bin/lib";
use PWE::TestEnv;
use PWE::TestCgi qw(run_cgi parse_response);
use PWE::DocsWeb;

plan skip_all => 'chybi Template / CGI::Fast (spust v kontejneru: t/run.sh)' unless (eval { require Template; require CGI::Fast; require Class::Inspector; 1 });

PWE::TestEnv::clean_env();
my $ROOT = PWE::TestEnv::root();
plan skip_all => 'dokumentace neni k dispozici' unless (-f "$ROOT/docs/23-kostra-webu.md");
my $base = PWE::TestEnv::app() . "ramdisk/webapps29";
remove_tree($base);
make_path($base);

sub slurp { my ($f) = @_; open(my $fh, '<', $f) or return ''; local $/; my $s = <$fh>; close($fh); return (defined($s) ? $s : ''); }
sub spit  { my ($f, $s) = @_; make_path(dirname($f)); open(my $fh, '>', $f) or die "$f: $!"; print $fh $s; close($fh); return; }

# Vsechny bezne soubory pod adresarem (relativni cesty), bez docasnych adresaru webu.
sub files_under {
    my ($dir) = @_;
    my @files;
    File::Find::find({no_chdir => 1, wanted => sub {
        if (-d $_ and $_ =~ m{/(?:ramdisk|sessions|uploadfile|log|temp|\.git)$}) { $File::Find::prune = 1; return; }
        push(@files, substr($_, length($dir) + 1)) if (-f $_);
    }}, $dir);
    return sort @files;
}

# weby sestavene z dokumentace: nazev => adresar
my %WEB;
{
    my @steps = PWE::DocsWeb::scan(PWE::DocsWeb::doc_files());
    foreach my $name (qw(mujweb mujweb-db mujweb-ucty mujweb-identita)) {
        $WEB{$name} = "$base/$name";
        ok(eval { PWE::DocsWeb::build(web => $name, dir => $WEB{$name}, steps => \@steps) }, "web $name z dokumentace je sestaveny") or BAIL_OUT($@);
    }
    # soubory prostredi (docs/24): .gitignore a Dockerfile
    ok(eval { PWE::DocsWeb::build(web => 'prostredi', dir => "$base/prostredi", steps => \@steps) }, 'soubory prostredi z dokumentace jsou sestavene') or BAIL_OUT($@);
}

# =============================================================================================
# 1. Libs::Config: vyvojovy rezim se zapina prisne, vychozi stranky enginu nenabizeji zapis kodu
# =============================================================================================
require Libs::Config;
{
    my $APP = PWE::TestEnv::app();    # fixture web: pwe.development => 0
    my %truth = ('1' => 1, 'true' => 1, 'TRUE' => 1, 'yes' => 1, 'on' => 1, ' 1 ' => 1,
        '0' => 0, '' => 0, 'false' => 0, 'FALSE' => 0, 'off' => 0, 'no' => 0, '2' => 0, 'ano' => 0, "1\nfalse" => 0);
    foreach my $v (sort keys %truth) {
        local $ENV{'PWE_CONF_pwe_development'} = $v;
        my $C = Libs::Config->new($APP, 'pwe.fcgi', 'conf/web.conf', 'conf/database.conf');
        (my $show = $v) =~ s/\n/\\n/g;
        is($C->isDevelopment(), $truth{$v}, "isDevelopment(): PWE_CONF_pwe_development='$show' -> $truth{$v}");
        # regrese: getValue vracelo retezec z prostredi a "false" bylo v Perlu pravdive - vyvojovy rezim se zapnul
        is($C->getValue('pwe', 'development', 0), $truth{$v}, "getValue(pwe, development) je po nacteni prisne 1/0 ('$show' -> $truth{$v})");
    }
    my $C = Libs::Config->new($APP, 'pwe.fcgi', 'conf/web.conf', 'conf/database.conf');
    is($C->isDevelopment(), 0, 'isDevelopment(): fixture web ma development => 0');
    { local $C->{'pwe'}->{'development'} = 'false'; is($C->isDevelopment(), 0, 'isDevelopment(): hodnota "false" zmenena za behu rezim nezapne'); }
    { local $C->{'pwe'}->{'development'} = 1;       is($C->isDevelopment(), 1, 'isDevelopment(): 1 zapina'); }
    { local $C->{'pwe'}->{'development'} = [1];     is($C->isDevelopment(), 0, 'isDevelopment(): reference neni platna hodnota'); }
    delete $C->{'pwe'}->{'development'};
    is($C->isDevelopment(), 0, 'isDevelopment(): chybejici klic = vypnuto');

    # vychozi seznam stranek enginu (web bez klice pwe.core_pages): jen infrastruktura
    local $ENV{'PWE_CONF_pwe_core'} = $ROOT;
    my $C2 = Libs::Config->new(PWE::TestEnv::app2(), 'pwe.fcgi', 'conf/web.conf', 'conf/database.conf');
    delete $C2->{'pwe'}->{'core_pages'};
    my @roots = $C2->getModuleRoots('pages');
    is_deeply([sort keys %{$roots[1]->{'allowed'}}], ['css', 'errorPage', 'systemPage'], 'vychozi pwe.core_pages = css, errorPage, systemPage');
}
# =============================================================================================
# 2. vychozi hodnoty noveho webu
# =============================================================================================
my $app  = $WEB{'mujweb'};
my $conf = do("$app/conf/web.conf");
is(ref($conf), 'HASH', 'web.conf je platny Perl hash');
is($conf->{'pwe'}->{'development'}, 0, 'novy web: vyvojovy rezim je vypnuty');
is_deeply($conf->{'pwe'}->{'core_pages'}, ['css', 'errorPage', 'systemPage'], 'novy web si z enginu bere jen css, errorPage a systemPage');
is($conf->{'pwe'}->{'cgi_disableupload'}, 1, 'novy web: nahravani souboru je vypnute');
is($conf->{'pwe'}->{'cgi_maxfilesize'}, 1048576, 'novy web: limit tela requestu je 1 MB');
unlike($conf->{'pwe'}->{'assets_dir'}, qr/uploadfile/, 'bez uploadu engine adresar uploadfile/ neserviruje');
is($conf->{'pwe'}->{'assets_browse_dir'}, '', 'zadny adresar nejde verejne vypsat');
is_deeply($conf->{'http'}->{'languages'}, ['CZE', 'EN'], 'novy web: jazyky');

# --- bezpecnostni funkce enginu 3.0 jsou v novem webu zapnute; klice musi v conf/web.conf byt, protoze promenna
#     prostredi PWE_CONF_<sekce>_<klic> prepise jen klic, ktery v souboru existuje ---
{
    my %want = (
        'pwe'  => {health_path => '/healthz', strict_validation => 1, utf8_check => 1, static_session => 0, opts_cleanup_every => 20,
            opts_save_last => 0, expire_opts_time => 48, enable_opt => 1, session_strict => 1},
        'http' => {csrf_check => 1, cookie_httponly => 1, cookie_samesite => 'Lax', cookie_secure => 'auto', cookie_domain => '', base_scheme => 'https',
            hsts => 'max-age=31536000', csp_report_only => 0},
        'tmpl' => {evalperl_inline => 0},
        'log'  => {max_line_length => 16384, sql_values => 0},
        'smtp_primary' => {auth_require_tls => 1, ssl_verify => 1, ssl_ca_file => '', hello => 'mujweb'},
    );
    foreach my $section (sort keys %want) {
        foreach my $key (sort keys %{$want{$section}}) {
            ok(exists($conf->{$section}->{$key}), "novy web: klic $section.$key je v conf/web.conf (jinak ho PWE_CONF_${section}_$key neprepise)");
            is($conf->{$section}->{$key}, $want{$section}->{$key}, "novy web: $section.$key => '$want{$section}->{$key}'");
        }
    }
    is_deeply($conf->{'pwe'}->{'upload_deny_ext'}, [qw(html htm xhtml svg xml js mjs)], 'novy web: pwe.upload_deny_ext - aktivni obsah (html, svg, js...) saveUploadFile bez vyslovneho povoleni neulozi');
    is_deeply($conf->{'http'}->{'allowed_methods'}, [qw(GET HEAD POST OPTIONS)], 'novy web: http.allowed_methods jen GET, HEAD, POST, OPTIONS');
    is_deeply($conf->{'http'}->{'security_headers'}, {'X-Content-Type-Options' => 'nosniff', 'X-Frame-Options' => 'SAMEORIGIN', 'Referrer-Policy' => 'strict-origin-when-cross-origin'},
        'novy web: http.security_headers = vychozi sada enginu (viditelna a upravitelna v konfiguraci)');
    # Content-Security-Policy noveho webu: vse z vlastniho hostu, zadne pluginy, formulare a ramce jen na vlastni host
    {
        my %csp = map { my ($d, @v) = split(' ', $_); ($d => join(' ', @v)) } split(/\s*;\s*/, $conf->{'http'}->{'csp'} || '');
        is($csp{'default-src'}, "'self'", "novy web: http.csp ma default-src 'self'");
        is($csp{'object-src'},  "'none'", "novy web: http.csp ma object-src 'none'");
        is($csp{$_}, "'self'", "novy web: http.csp ma $_ 'self'") foreach (qw(base-uri form-action frame-ancestors font-src));
        is($csp{'script-src'}, "'self'", 'novy web: http.csp povoluje skripty jen z vlastniho hostu (zadny skript ve strance)');
        is($csp{'style-src'},  "'self'", 'novy web: http.csp povoluje styly jen z vlastniho hostu (zadny styl ve strance)');
        unlike($conf->{'http'}->{'csp'}, qr/unsafe-inline/, "novy web: http.csp bez 'unsafe-inline'");
        unlike($conf->{'http'}->{'csp'}, qr/unsafe-eval|\*|https?:/, 'novy web: http.csp bez unsafe-eval, hvezdicky a cizich adres');
        is($csp{'img-src'}, "'self' data:", 'novy web: http.csp povoluje obrazky z vlastniho hostu a data: (ikony Bootstrapu)');
    }
    is_deeply($conf->{'log'}->{'mask_params'}, [], 'novy web: log.mask_params (prazdny seznam = vychozi vzory enginu)');
    is_deeply($conf->{'log'}->{'error_report_env_allow'}, [], 'novy web: log.error_report_env_allow');
    ok(!exists($conf->{'pwe'}->{'static_deny_status'}), 'novy web: pwe.static_deny_status se neuvadi (vychozi 401)');
    ok(!exists($conf->{'http'}->{'dbtable_maxrow_max'}), 'novy web bez databaze: zadne klice sluzby DBTable');
    like($conf->{'pwe'}->{'require_core'}, qr/\A>=\d+\.\d+\z/, 'novy web: pwe.require_core podle VERSION');
    my ($major, $minor) = slurp("$ROOT/VERSION") =~ /\A\s*(\d+)\.(\d+)/;
    is($conf->{'pwe'}->{'require_core'}, ">=$major.$minor", "novy web: pwe.require_core = >=$major.$minor (sleduje VERSION)");

    # layout: jazyk dokumentu z promenne enginu, metadata a token pro AJAX z templates/meta.html, vse escapovane
    my $head = slurp("$app/Sites/Default/layout_header.html");
    like($head, qr/^<html lang="\[% lang_code \| html %\]"/m, 'layout_header.html: <html lang> z promenne lang_code (zadna vlastni mapa jazyku)');
    like($head, qr/^\s+\[% INCLUDE templates\/meta\.html %\]$/m, 'layout_header.html: vklada templates/meta.html (popis, canonical, csrf-token)');
    unlike($head, qr/<meta name="(?:description|keywords)"/, 'layout_header.html: popis a klicova slova tiskne jen templates/meta.html (ne dvakrat)');
    my $body = slurp("$app/Sites/Default/layout_body.html");
    unlike($head . $body, qr/\[%\s*(?:script_name|l|start_time|random_number)\s*%\]/, 'layout: script_name, jazyk ani cisla v adresach se netisknou bez filtru');
    my @raw_amp = grep { /&(?!amp;)/ } (($head . $body) =~ /(?:href|src)="([^"]*)"/g);
    is_deeply(\@raw_amp, [], 'layout: znak & v adresach je zapsany jako &amp;') or diag("@raw_amp");
}


my $df = slurp("$base/prostredi/Dockerfile");
like($df, qr/^\s+PWE_CONF_pwe_development=0(?: \\)?$/m, 'Dockerfile webu zapeka PWE_CONF_pwe_development=0');

# --- .gitignore vlastniho repozitare webu ---
my $gi = slurp("$base/prostredi/.gitignore");
ok(length($gi), 'web ma .gitignore');
foreach my $pat ('/ramdisk/', '/sessions/', '/uploadfile/', '/log/', '/conf/local.env', '/conf/database.conf', '*.pem', '*.key', '*.env') {
    like($gi, qr/^\Q$pat\E$/m, ".gitignore webu: $pat");
}

# --- .htaccess: seznam povolenych cest misto seznamu zakazanych pripon ---
{
    my $ht = slurp("$app/.htaccess");
    unlike($ht, qr/<Files\s*~/, '.htaccess: zadny seznam zakazanych pripon');
    like($ht, qr/^RewriteEngine On$/m, '.htaccess: RewriteEngine On');
    my ($dot)   = $ht =~ /^RewriteRule (\S+) - \[F,L\]$/m;
    my ($allow) = $ht =~ /^RewriteRule !(\S+) - \[F,L\]$/m;
    ok(defined($dot) && defined($allow), '.htaccess: pravidlo pro teckove soubory a pravidlo povolenych cest') or diag($ht);
    my $denied = sub { my ($p) = @_; return (($p =~ /$dot/) or ($p !~ /$allow/)) ? 1 : 0; };    # vzory jsou PCRE jako v Apachi; cesta relativni k adresari webu
    foreach my $p ('conf/local.env', '.git/config', 'log/mariadb', 'log/pwe.log', 'ramdisk/templates/x/main.htmlc', 'vars', 'Dockerfile', 'README.md',
        'conf/csob/private.pem', 'conf/web.conf', 'conf/web.conf~', 'conf/mariadb.dbversion', 'conf/mariadb_daomap.dump', 'Pages/default/default.pm',
        'Sites/Default/layout_body.html', 'sessions/C0A/C0AB.bin', 'static/.git/config', 'uploadfile/.htaccess', '.htaccess', '.env', 'debug.cgi') {
        ok($denied->($p), ".htaccess: $p je zakazano");
    }
    foreach my $p ('', 'static/css/site.css', 'assets/javascript/pwe.js', 'uploadfile/x.png', 'favicon.ico', 'robots.txt', 'pwe.fcgi', '.well-known/acme-challenge/x') {
        ok(!$denied->($p), ".htaccess: '$p' zustava verejne");
    }
    like($ht, qr/X-Content-Type-Options "nosniff"/, '.htaccess: nosniff pro soubory servirovane Apachem');
    unlike($ht, qr/^\s*(?:Order|Deny|Allow)\b/m, '.htaccess: zadne direktivy Apache 2.2 (Order/Deny), bez mod_access_compat by Apache 2.4 odpovidal 500');
}

# --- vzhled bez databaze: Libs::Web nema getMessenger, proxy na neexistujici metodu by spadla ---
{
    my $site = slurp("$app/Sites/Default/Default.pm");
    unlike($site, qr/\$WEB->getMessenger\(/, 'regrese: vzhled bez DB delegoval getMessenger na Libs::Web, ktery tu metodu nema');
    like($site, qr/^sub getMessenger \{ my \$self = shift; return \$USER->getMessenger\(\@_\); \}$/m, 'vzhled bez DB: getMessenger cte zpravu z Libs::User');
    unlike($site, qr/findResourceBundles/, 'vzhled nedeleguje na neexistujici Libs::Web::findResourceBundles');
    unlike(slurp("$app/Sites/Default/Default.pm") . slurp("$app/Pages/default/default.pm") . slurp("$app/Services/UserAccount/UserAccount.pm"), qr/Libs::DBI\b/, 'blok KOMODO jmenuje skutecnou tridu Libs::MyDBI (Libs::DBI neexistuje)');
    ok(!-e "$ROOT/Libs/DBI.pm" && -f "$ROOT/Libs/MyDBI.pm", 'engine ma Libs/MyDBI.pm, ne Libs/DBI.pm');
}

# --- chovani: zadny vyvojovy rezim, nikdo neni admin; vyvojovy rezim jen vyslovne a prisne ---
my ($res, $err) = run_cgi($app);
my $r = parse_response($res);
is($r->{'status'}, 200, 'novy web: default stranka 200') or diag($err);
unlike($r->{'body'}, qr/DumpData|DataDump/, 'novy web: zadny vypis dat sablon (vyvojovy rezim je vypnuty)');
like($r->{'body'}, qr/<html lang="cs"/, 'atribut lang podle vychoziho jazyka (CZE -> cs)');
unlike($err, qr/\[E\]/, 'novy web: engine nezalogoval chybu') or diag($err);
($res) = run_cgi($app, query => 'page=default&func=setlanguage&lang=EN');
like(parse_response($res)->{'body'}, qr/<html lang="en"/, 'atribut lang podle zvoleneho jazyka (EN -> en)');
($res) = run_cgi($app, script => '/uploadfile/x.png');
isnt(parse_response($res)->{'status'}, 200, 'novy web bez uploadu: engine z uploadfile/ nic neserviruje');

# --- chovani: bezpecnostni funkce enginu v novem webu ---
{
    my ($o, $e) = run_cgi($app);
    my $p = parse_response($o);
    like($p->{'headers'}->{'set-cookie'} || '', qr/; HttpOnly; SameSite=Lax\z/, 'novy web: cookie session ma HttpOnly a SameSite=Lax (bez HTTPS bez Secure)');
    unlike($p->{'headers'}->{'set-cookie'} || 'domain=', qr/domain=/i, 'novy web: cookie session bez atributu domain (jen aktualni host)');
    is($p->{'headers'}->{'x-content-type-options'}, 'nosniff', 'novy web: hlavicka X-Content-Type-Options');
    is($p->{'headers'}->{'x-frame-options'}, 'SAMEORIGIN', 'novy web: hlavicka X-Frame-Options');
    is($p->{'headers'}->{'referrer-policy'}, 'strict-origin-when-cross-origin', 'novy web: hlavicka Referrer-Policy');
    my ($token) = $p->{'body'} =~ /<meta name="csrf-token" content="([0-9a-f]{16,})">/;
    ok(defined($token), 'novy web: hlavicka stranky nese token csrf-token pro pwe.js (templates/meta.html)') or diag(substr($p->{'body'}, 0, 600));
    my ($sid) = ($p->{'headers'}->{'set-cookie'} || '') =~ /\A([^;]+)/;

    ($o) = run_cgi($app, env => {HTTPS => 'on'});
    like(parse_response($o)->{'headers'}->{'set-cookie'} || '', qr/; Secure\z/, 'novy web: pri HTTPS ma cookie session atribut Secure (http.cookie_secure => auto)');

    # zapis: POST bez tokenu 403, s tokenem session projde; metoda mimo http.allowed_methods 405
    ($o, $e) = run_cgi($app, post => 'page=default&func=setlanguage&lang=EN', cookie => $sid);
    is(parse_response($o)->{'status'}, 403, 'novy web: POST bez tokenu proti CSRF -> 403 (http.csrf_check => 1)') or diag($e);
    ($o, $e) = run_cgi($app, post => 'page=default&func=setlanguage&lang=EN&csrf_token=' . ($token || ''), cookie => $sid);
    $p = parse_response($o);
    is($p->{'status'}, 200, 'novy web: POST s tokenem session projde') or diag($e);
    like($p->{'body'}, qr/<html lang="en"/, 'novy web: akce po POST s tokenem probehla');
    ($o) = run_cgi($app, post => 'page=default&func=setlanguage&lang=EN&csrf_token=' . ($token || ''));
    is(parse_response($o)->{'status'}, 403, 'novy web: token cizi session neplati (request bez cookie) -> 403');
    ($o) = run_cgi($app, post => 'page=default&func=setlanguage&lang=EN', env => {PWE_CONF_http_csrf_check => 0});
    is(parse_response($o)->{'status'}, 200, 'novy web: klic http.csrf_check jde prepsat promennou prostredi (je v conf/web.conf)');
    ($o) = run_cgi($app, env => {REQUEST_METHOD => 'DELETE'});
    $p = parse_response($o);
    is($p->{'status'}, 405, 'novy web: metoda DELETE neni v http.allowed_methods -> 405');
    is($p->{'headers'}->{'allow'}, 'GET, HEAD, POST, OPTIONS', 'novy web: hlavicka Allow vyjmenuje povolene metody');

    # health endpoint, staticky soubor a 404 bez session
    ($o, $e) = run_cgi($app, script => '/healthz', query => '');
    $p = parse_response($o);
    is($p->{'status'}, 200, 'novy web: /healthz -> 200 (pwe.health_path)') or diag($e);
    like($p->{'body'}, qr/\Aok\s*\z/, 'novy web: /healthz odpovida "ok"');
    ok(!defined($p->{'headers'}->{'set-cookie'}), 'novy web: /healthz nezaklada session (zadna cookie)');
    remove_tree("$app/sessions");
    make_path("$app/sessions");
    foreach my $req (['/static/css/site.css', 200], ['/neexistuje.txt', 404], ['/conf/web.conf', 401]) {
        ($o, $e) = run_cgi($app, script => $req->[0], query => '');
        is(parse_response($o)->{'status'}, $req->[1], "novy web: $req->[0] -> $req->[1] (pwe.static_session => 0)") or diag($e);
        unlike($e, qr/\[E\]/, "novy web: $req->[0] bez chyby v logu") or diag($e);
    }
    my @session_files;
    File::Find::find({no_chdir => 1, wanted => sub { push(@session_files, $_) if (-f $_); }}, "$app/sessions");
    is_deeply(\@session_files, [], 'novy web: staticke soubory a 404 nezalozily zadny soubor session') or diag("@session_files");

    # neplatne UTF-8 v parametru -> 400 (pwe.utf8_check => 1)
    ($o) = run_cgi($app, query => 'page=default&func=default&x=%C3%28');
    is(parse_response($o)->{'status'}, 400, 'novy web: parametr s neplatnym UTF-8 -> 400 (pwe.utf8_check => 1)');
}


# stranka jen pro skupinu admin: navstevnik ji nesmi dostat, dokud vyvojar vyslovne nezapne vyvojovy rezim
{
    (my $pm = slurp("$app/Pages/default/default.pm")) =~ s/Pages::default::default/Pages::sprava::sprava/g;
    ok($pm =~ s/\$self->\{'func'\}->\{'default'\}\s+= \[\];/\$self->{'func'}->{'default'} = ['admin'];/, 'stranka sprava: akce default jen pro skupinu admin');
    spit("$app/Pages/sprava/sprava.pm", $pm);
    spit("$app/Pages/sprava/$_", slurp("$app/Pages/default/$_")) foreach (qw(main.html msg.html rb.tmpl rb_EN.tmpl));
}
($res, $err) = run_cgi($app, query => 'page=sprava&func=default');
is(parse_response($res)->{'status'}, 401, 'novy web: stranka pro skupinu admin vraci navstevnikovi 401') or diag($err);
foreach my $v ('false', 'off', 'no', '0') {
    ($res) = run_cgi($app, query => 'page=sprava&func=default', env => {PWE_CONF_pwe_development => $v});
    is(parse_response($res)->{'status'}, 401, "PWE_CONF_pwe_development=$v vyvojovy rezim nezapne -> 401");
    ($res) = run_cgi($app, env => {PWE_CONF_pwe_development => $v});
    unlike(parse_response($res)->{'body'}, qr/DumpData/, "PWE_CONF_pwe_development=$v: zadny vypis dat sablon");
}
($res, $err) = run_cgi($app, query => 'page=sprava&func=default', env => {PWE_CONF_pwe_development => 1});
is(parse_response($res)->{'status'}, 200, 'vyvojovy rezim zapnuty vyslovne (PWE_CONF_pwe_development=1): zkratka skupina admin funguje') or diag($err);
($res) = run_cgi($app, env => {PWE_CONF_pwe_development => 'true'});
like(parse_response($res)->{'body'}, qr/DumpData/, 'vyvojovy rezim zapnuty vyslovne (true): vypis dat sablon je k dispozici');
# =============================================================================================
# 3. vsechny tri weby: skupiny uzivatele, escapovani, texty, databaze
# =============================================================================================
foreach my $web (sort keys %WEB) {
    my $dir = $WEB{$web};
    my $c   = do("$dir/conf/web.conf");
    is(ref($c), 'HASH', "$web: web.conf je platny Perl hash") or next;
    is($c->{'pwe'}->{'development'}, 0, "$web: development => 0");
    my $ua = slurp("$dir/Services/UserAccount/UserAccount.pm");
    ok(length($ua) && !(grep { $_ eq 'UserAccount' } @{$c->{'pwe'}->{'core_services'}}), "$web: ma vlastni sluzbu UserAccount");
    like($ua, qr/if \(\$CONF->getValue\("pwe", "development", 0\)\) \{\n\s+\$self->\{'group'\}->\{'admin'\} = 1;\n/, "$web: skupina admin jen ve vyvojovem rezimu");
    is(scalar(() = $ua =~ /addGroup\('admin'\)/g), 1, "$web: skupinu admin nepridava zadne dalsi misto");
    like($c->{'web'}->{'email_admin'}, qr/\@example\.(?:com|org|net)\z/, "$web: adresa spravce je z example.*");
    is_deeply($c->{'pwe'}->{'smtp_servers'}, [], "$web: zadny SMTP server (hlaseni chyb se neposilaji)");
    is($c->{'http'}->{'csrf_check'}, 1, "$web: http.csrf_check => 1");
    is($c->{'pwe'}->{'strict_validation'}, 1, "$web: pwe.strict_validation => 1");

    my $header = slurp("$dir/Sites/Default/layout_header.html");
    like($header, qr/\[%\s*title(?:\s*\|\|\s*meta\.title)?\s*\|\s*html\s*%\]/, "$web: hlavicka tiskne title s escapovanim");
    unlike($header, qr/\[%\s*(?:title|conf_title|conf_description)\s*%\]/, "$web: hlavicka netiskne nic bez filtru html");
    unlike(slurp("$dir/Sites/Default/layout_footer.html"), qr/hostname/, "$web: paticka nevypisuje jmeno serveru");
    like(slurp("$dir/Sites/Default/Default.pm"), qr/^sub AUTOLOAD \{/m, "$web: vzhled deleguje ostatni metody Libs::Web (AUTOLOAD)");
    foreach my $rb (grep { m{/rb(?:_\w+)?\.tmpl$} } files_under($dir)) {
        like(slurp("$dir/$rb"), qr/\n\n\z/, "$web/$rb konci prazdnym radkem");
    }
    my @tpl = grep { /\.(?:html|tmpl)\z/ && !m{(?:^|/)rb(?:_\w+)?\.tmpl\z} } files_under($dir);
    my @unescaped = grep { slurp("$dir/$_") =~ /\[%\s*(?:script_name|l|uid|formid|h\.\w+|table\.(?:name|id))\s*%\]/ } @tpl;
    is_deeply(\@unescaped, [], "$web: sablony netisknou script_name, jazyk ani hodnoty z requestu a databaze bez filtru") or diag("@unescaped");

    if ($web eq 'mujweb') {
        is($c->{'throttle'}->{'storage'}, 'file', "$web: pocitadlo pokusu v souborech");
        is_deeply($c->{'pwe'}->{'core_services'}, ['Throttle'], "$web: ze sluzeb enginu jen Throttle");
        ok(!glob("$dir/conf/*.dbversion"), "$web: bez schematu databaze");
        next;
    }
    is($c->{'http'}->{'dbtable_maxrow_max'}, 200, "$web: http.dbtable_maxrow_max => 200");
    is($c->{'throttle'}->{'storage'}, 'db', "$web: pocitadlo pokusu v tabulce (spolecne pro vsechny kontejnery)");
    my %steps;
    foreach my $p (qw(mariadb mysql postgres)) {
        # DBI trace zapisuje kazde SQL vcetne vazanych hodnot (id session) do log/<ovladac>
        my $dbc = do("$dir/conf/$p.conf");
        ok(ref($dbc) eq 'HASH' && !$dbc->{'db1'}->{'loglevel'}, "$web: conf/$p.conf ma DBI trace vypnuty");
        my $ver = do("$dir/conf/$p.dbversion");
        is(ref($ver), 'HASH', "$web: conf/$p.dbversion je platny Perl hash") or next;
        my $sql = join("\n", map { $ver->{$_} } sort { $a <=> $b } keys %{$ver});
        like($ver->{1} || '', qr/\A\s*CREATE TABLE `?session`? \(/, "$web: conf/$p.dbversion - krok 1 zaklada tabulku session");
        like($sql, qr/CREATE TABLE [`"]?throttle[`"]? /, "$web: conf/$p.dbversion zaklada tabulku throttle");
        unlike($sql, qr/dbtable/i, "$web: conf/$p.dbversion nezaklada tabulku dbtable");
        ok(!(grep { ($ver->{$_} =~ tr/;//) > 1 } keys %{$ver}), "$web: conf/$p.dbversion - kazdy krok je jeden prikaz SQL");
        is_deeply([sort { $a <=> $b } keys %{$ver}], [1 .. scalar(keys %{$ver})], "$web: conf/$p.dbversion - kroky jdou po sobe od 1");
        $steps{$p} = scalar(keys %{$ver});
        next if ($web eq 'mujweb-db');
        like($sql, qr/CREATE TABLE [`"]?\Q$_\E[`"]? /, "$web: conf/$p.dbversion zaklada tabulku $_") foreach (qw(mailqueue account));
        like($sql, qr/ALTER TABLE [`"]?session[`"]? [^;]*\buid\b/s, "$web: conf/$p.dbversion pridava sloupec session.uid");
    }
}

# web s ucty: sekce accounts ma stejne klice a hodnoty, jake ma sluzba Accounts jako vychozi
{
    my $c = do("$WEB{'mujweb-ucty'}/conf/web.conf");
    my ($body) = slurp("$ROOT/Services/Accounts/Accounts.pm") =~ /^my %DEFAULT = \(\n(.*?)^\);/ms;
    my $defaults = eval("{ $body }");
    is(ref($defaults), 'HASH', 'Services::Accounts: vychozi hodnoty nalezeny') or diag($@);
    is_deeply($c->{'accounts'}, $defaults, 'web s ucty: sekce accounts = vychozi hodnoty sluzby Accounts');
    is($c->{'accounts'}->{'registration'}, 0, 'web s ucty: registrace navstevniku je vypnuta');
    is($c->{'accounts'}->{'verify_email'}, 1, 'web s ucty: potvrzeni e-mailu je zapnute');
    is_deeply($c->{'pwe'}->{'core_services'}, [qw(DBTable Session Throttle Email Accounts)], 'web s ucty: sluzby enginu');
    is_deeply($c->{'pwe'}->{'core_entities'}, [qw(Session MailQueue Account)], 'web s ucty: entity enginu');
    ok((grep { $_ eq 'account' } @{$c->{'pwe'}->{'core_pages'}}), 'web s ucty: stranka account');
    ok(!exists((do("$WEB{'mujweb-db'}/conf/web.conf"))->{'accounts'}), 'web bez uctu: conf/web.conf nema sekci accounts');
}

# =============================================================================================
# 4. kostry modulu v dokumentaci
# =============================================================================================
# Bloky kodu oznacene komentarem HTML na radku pred blokem:
#   <!-- kostra: <web> <soubor> -->       uplny modul; ulozeny do webu z dokumentace se zkompiluje a ma POD a KOMODO
#   <!-- kompilace: <web> <soubor> -->    zkraceny modul; jen se zkompiluje
#   <!-- vyrez: <web> <soubor> -->        cast souboru webu z docs/23 (presna shoda)
{
    my (%seen, %saved);
    foreach my $doc (qw(docs/04-stranky.md docs/07-vzhled-site.md docs/08-sluzby.md docs/09-databaze-a-entity.md AGENTS.md)) {
        my $text = slurp("$ROOT/$doc");
        while ($text =~ /^<!-- (kostra|vyrez|kompilace): (\S+) (\S+) -->\n```\w*\n(.*?)^```$/msg) {
            my ($kind, $w, $file, $block) = ($1, $2, $3, $4);
            my $label = "$doc ($kind: $w $file)";
            $seen{$kind}++;
            unless ($WEB{$w}) { fail("$label: neznamy web"); next; }
            if ($kind eq 'vyrez') {
                my $orig = slurp("$WEB{$w}/$file");
                ok(index($orig, $block) >= 0, "$label: je soucasti souboru z docs/23") or diag($block);
                next;
            }
            spit("$WEB{$w}/$file", $block);
            my $o = `$^X -I'$WEB{$w}' -I'$ROOT' -c '$WEB{$w}/$file' 2>&1`;
            like($o, qr/syntax OK/, "$label: zkompiluje se") or diag($o);
            unlike($block, qr/Libs::DBI\b/, "$label: blok KOMODO jmenuje Libs::MyDBI");
            next if ($kind eq 'kompilace');
            $saved{$file} = $block;
            like($block, qr/^=head1 NAME$/m, "$label: ma POD NAME");
            like($block, qr/^# KOMODO-IDE\/KOMODO-EDIT\nsub KOMODO \{\n    return;\n    require Libs::Config;/m, "$label: ma blok KOMODO s telem");
        }
    }
    cmp_ok($seen{'kostra'} || 0, '>=', 5, 'dokumentace obsahuje kostry stranky, sluzby, entity, vzhledu a odvozeneho vzhledu');
    cmp_ok($seen{'vyrez'} || 0, '>=', 4, 'dokumentace obsahuje casti vzhledu z docs/23');
    cmp_ok($seen{'kompilace'} || 0, '>=', 1, 'AGENTS.md obsahuje zkracenou kostru stranky');

    # stranka zalozena podle docs/04 (jen sluzba Tasks v tomto webu neni) odpovi 200
    my $page = "$app/Pages/mojeStranka";
    my $pm   = $saved{'Pages/mojeStranka/mojeStranka.pm'} || '';
    $pm =~ s/^=head2 B<\[Private\] Service_Tasks.*?^sub Service_Tasks \{.*?^\}\n\n//ms;
    spit("$page/mojeStranka.pm", $pm);
    spit("$page/$_", slurp("$app/Pages/default/$_")) foreach (qw(msg.html rb.tmpl rb_EN.tmpl));
    spit("$page/main.html", "<h1>mojeStranka</h1>\n");
    my ($o, $e) = run_cgi($app, query => 'page=mojeStranka&func=default');
    is(parse_response($o)->{'status'}, 200, 'stranka podle kostry z docs/04 odpovi 200') or diag($e);
    like(parse_response($o)->{'body'}, qr/<h1>mojeStranka<\/h1>/, 'stranka podle kostry vykresli main.html');
}

remove_tree($base);
done_testing();
