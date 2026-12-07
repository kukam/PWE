#!/usr/bin/env perl
# Bezpecne vychozi hodnoty nastroju, vzorovych webu a vyvojoveho stacku (regresni testy k auditu 2026-11):
#   - stranka pweCreator (generator kodu v prohlizeci) je odstranena; kostry modulu jsou v PWE/tools/templates
#     a zaklada je jen new-module.pl (overuje nazvy z prikazove radky),
#   - novy web z new-webapp.pl nestartuje ve vyvojovem rezimu a nikdo v nem nedostava skupinu admin;
#     prepinac pwe.development se cte prisne (retezec "false" rezim nezapne); image webu ma zapecene
#     PWE_CONF_pwe_development=0; upload je vypnuty a telo requestu omezene; .htaccess povoluje jen verejne
#     cesty; web ma vlastni .gitignore,
#   - check-webapp.pl varuje na nastaveni, ktera nepatri do provozu,
#   - vyvojovy stack zverejnuje porty jen na 127.0.0.1 a nginx neposila nahrane soubory jako HTML,
#   - vzorove weby: bez generatoru kodu, bez skupiny admin pro vsechny, hodnoty z databaze escapovane,
#     DBI trace vypnuty, zapis jen metodou POST; soubory z generatoru jsou shodne s jeho vystupem,
#   - kostry modulu v dokumentaci (docs/04, 07, 08, 09, AGENTS.md) se shoduji s vystupem generatoru
#     a zkompiluji se (rucni zalozeni modulu podle dokumentace musi fungovat),
#   - novy web a vzorove weby maji zapnute bezpecnostni funkce enginu 3.0: ochrana proti CSRF (http.csrf_check,
#     templates/csrf.html, templates/meta.html), atributy cookie, bezpecnostni hlavicky, omezene metody HTTP,
#     prisna validace, health endpoint, staticke soubory bez session; check-webapp.pl varuje na vypnutou
#     ochranu proti CSRF a na formular s method="post" bez tokenu.
use strict;
use warnings;
use Test::More;
use FindBin;
use Cwd qw(getcwd);
use File::Basename qw(dirname);
use File::Find ();
use File::Path qw(remove_tree make_path);
use lib "$FindBin::Bin/lib";
use lib "$FindBin::Bin/../tools/lib";
use PWE::TestEnv;
use PWE::ToolEnv qw(run_cgi parse_response);

plan skip_all => 'chybi Template / CGI::Fast (spust v kontejneru: make test, tj. PWE/tools/run-tests.sh)' unless (eval { require Template; require CGI::Fast; require Class::Inspector; 1 });

PWE::TestEnv::clean_env();
my $ROOT  = PWE::TestEnv::root();    # koren enginu (adresar PWE/ v koreni repozitare)
my $REPO  = dirname($ROOT);
my $TOOLS = "$ROOT/tools";
my $base  = PWE::TestEnv::app() . "ramdisk/webapps29";
remove_tree($base);
make_path($base);

sub run_tool {
    my (@args) = @_;
    my $cmd = join(' ', map { (my $a = $_) =~ s/'/'\\''/g; "'$a'" } ($^X, @args)) . ' 2>&1';
    my $out = `$cmd`;
    return ($? >> 8, $out);
}
sub slurp { my ($f) = @_; open(my $fh, '<', $f) or return ''; local $/; my $s = <$fh>; close($fh); return (defined($s) ? $s : ''); }
sub spit  { my ($f, $s) = @_; open(my $fh, '>', $f) or die "$f: $!"; print $fh $s; close($fh); return; }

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

# =============================================================================================
# 1. Libs::Config: vyvojovy rezim se zapina prisne, vychozi stranky enginu jsou bez generatoru kodu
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

    # vychozi seznam stranek enginu (web bez klice pwe.core_pages): jen infrastruktura, zadny generator kodu
    local $ENV{'PWE_CONF_pwe_core'} = $ROOT;
    my $C2 = Libs::Config->new(PWE::TestEnv::app2(), 'pwe.fcgi', 'conf/web.conf', 'conf/database.conf');
    delete $C2->{'pwe'}->{'core_pages'};
    my @roots = $C2->getModuleRoots('pages');
    is_deeply([sort keys %{$roots[1]->{'allowed'}}], ['css', 'errorPage', 'systemPage'], 'vychozi pwe.core_pages = css, errorPage, systemPage (regrese: obsahovalo pweCreator)');
}

# =============================================================================================
# 2. stranka pweCreator je pryc; kostry modulu jsou sablony nastroje new-module.pl
# =============================================================================================
ok(!-e "$ROOT/Pages/pweCreator", 'PWE/Pages/pweCreator neexistuje (generator kodu v prohlizeci byl odstranen)');
ok(!-e "$ROOT/t/18-pwecreator.t", 'test odstranene stranky neexistuje');
ok(-f "$TOOLS/templates/$_.tmpl", "kostra modulu PWE/tools/templates/$_.tmpl") foreach (qw(page service site entity));
ok((grep { $_ eq 'tools' } PWE::ToolEnv::engine_image_excludes()), 'PWE/tools (a s nim sablony koster) se do image webu nekopiruje');
{
    # Zminka o odstranene strance smi zustat jen tam, kde odstraneni popisuje: historie (CHANGELOG), plan
    # prace (TODO.md, audit/), rada v check-webapp.pl, radek v casto kladenych otazkach (docs/20) a regresni testy.
    my %allowed = map { $_ => 1 } qw(PWE/CHANGELOG.md TODO.md PWE/tools/check-webapp.pl PWE/t/11-smoke-example.t PWE/t/14-tools.t PWE/t/29-tools-security.t docs/20-faq.md);
    my @bad;
    foreach my $top (qw(PWE webapps/example.web webapps/example-db.web docs docker-compose kubernetes README.md AGENTS.md webapps/README.md docker-compose.yml docker-bake.hcl Makefile .dockerignore)) {
        my $path = "$REPO/$top";
        next unless (-e $path);
        foreach my $rel ((-d $path) ? (map { "$top/$_" } files_under($path)) : ($top)) {
            next if ($allowed{$rel} or $rel =~ m{^kubernetes/(?:local\.env|secrets-)} or $rel =~ m{^PWE/assets/} or $rel =~ m{^PWE/t/fixtures/app2?/ramdisk/});
            next unless (slurp("$REPO/$rel") =~ /pweCreator/i);
            push(@bad, $rel);
        }
    }
    is_deeply(\@bad, [], 'engine (vcetne POD), nastroje, vzorove weby, compose ani dokumentace stranku pweCreator nezminuji') or diag(join("\n", @bad));
    unlike(slurp("$ROOT/docker/Dockerfile") . slurp("$TOOLS/smoke-images.sh"), qr/libmoose|Class::MOP|Moose/, 'Dockerfile zavislostnich image ani kourove kontroly uz nechteji Moose (Class::MOP pouzivala jen odstranena stranka)');
}

# =============================================================================================
# 3. new-webapp.pl: bezpecne vychozi hodnoty noveho webu
# =============================================================================================
my $app = "$base/safe.web";
my ($rc, $out) = run_tool("$TOOLS/new-webapp.pl", 'safe.web', '--dir', $app, '--title', 'Safe Test', '--lang', 'CZE,EN,DE');
is($rc, 0, 'new-webapp.pl (bez DB, bez --examples) skoncil 0') or diag($out);
my $conf = do("$app/conf/web.conf");
is(ref($conf), 'HASH', 'web.conf je platny Perl hash');
is($conf->{'pwe'}->{'development'}, 0, 'regrese: novy web se generoval s development => 1 (kazdy navstevnik admin) - vychozi je 0');
is_deeply($conf->{'pwe'}->{'core_pages'}, ['css', 'errorPage', 'systemPage'], 'novy web si z enginu bere jen css, errorPage a systemPage (zadny generator kodu)');
is($conf->{'pwe'}->{'cgi_disableupload'}, 1, 'regrese: kazdy web prijimal uploady - bez --examples je nahravani souboru vypnute');
is($conf->{'pwe'}->{'cgi_maxfilesize'}, 1048576, 'regrese: kazdy web prijimal 100 MB tela requestu - vychozi limit je 1 MB');
unlike($conf->{'pwe'}->{'assets_dir'}, qr/uploadfile/, 'bez uploadu engine adresar uploadfile/ neserviruje');
is($conf->{'pwe'}->{'assets_browse_dir'}, '', 'zadny adresar nejde verejne vypsat');
is_deeply($conf->{'http'}->{'languages'}, ['CZE', 'EN', 'DE'], 'http.languages z --lang');

# --- bezpecnostni funkce enginu 3.0 jsou v novem webu zapnute; klice musi v conf/web.conf byt, protoze promenna
#     prostredi PWE_CONF_<sekce>_<klic> prepise jen klic, ktery v souboru existuje ---
{
    my %want = (
        'pwe'  => {health_path => '/healthz', strict_validation => 1, utf8_check => 1, static_session => 0, opts_cleanup_every => 20,
            opts_save_last => 0, expire_opts_time => 48, enable_opt => 1},
        'http' => {csrf_check => 1, cookie_httponly => 1, cookie_samesite => 'Lax', cookie_secure => 'auto', cookie_domain => '', base_scheme => 'https'},
        'tmpl' => {evalperl_inline => 0},
        'log'  => {max_line_length => 16384, sql_values => 0},
        'smtp_primary' => {auth_require_tls => 1, ssl_verify => 1, ssl_ca_file => '', hello => 'safe.web'},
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
    is_deeply($conf->{'log'}->{'mask_params'}, [], 'novy web: log.mask_params (prazdny seznam = vychozi vzory enginu)');
    is_deeply($conf->{'log'}->{'error_report_env_allow'}, [], 'novy web: log.error_report_env_allow');
    ok(!exists($conf->{'pwe'}->{'static_deny_status'}), 'novy web: pwe.static_deny_status se neuvadi (vychozi 401)');
    ok(!exists($conf->{'http'}->{'dbtable_maxrow_max'}), 'novy web bez databaze: zadne klice sluzby DBTable');
    like($conf->{'pwe'}->{'require_core'}, qr/\A>=\d+\.\d+\z/, 'novy web: pwe.require_core podle PWE/VERSION');
    my ($major, $minor) = slurp("$ROOT/VERSION") =~ /\A\s*(\d+)\.(\d+)/;
    is($conf->{'pwe'}->{'require_core'}, ">=$major.$minor", "novy web: pwe.require_core = >=$major.$minor (regrese: vzorove weby zustaly na verzi pred zvysenim PWE/VERSION)");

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

my @mentions = grep { slurp("$app/$_") =~ /pweCreator/i } files_under($app);
is_deeply(\@mentions, [], 'zadny soubor noveho webu nezminuje pweCreator (menu, POD, README)') or diag("@mentions");

like(PWE::ToolEnv::shell_quote('x'), qr/^'x'$/, 'ToolEnv::shell_quote k dispozici');
my $df = slurp("$app/Dockerfile");
like($df, qr/^\s+PWE_CONF_pwe_development=0$/m, 'regrese: image z vygenerovaneho Dockerfile bezel v rezimu z web.conf - sablona zapeka PWE_CONF_pwe_development=0');

# --- .gitignore vlastniho repozitare webu ---
my $gi = slurp("$app/.gitignore");
ok(length($gi), 'regrese: novy web nemel .gitignore (git add -A commitnul hesla a sessions)');
foreach my $pat ('/ramdisk/', '/sessions/', '/uploadfile/', '/log/', '/conf/local.env', '/conf/database.conf', '*.pem', '*.key', '*.env') {
    like($gi, qr/^\Q$pat\E$/m, ".gitignore webu: $pat");
}

# --- .htaccess: seznam povolenych cest misto seznamu zakazanych pripon ---
{
    my $ht = slurp("$app/.htaccess");
    unlike($ht, qr/<Files\s*~/, 'regrese: .htaccess byl seznam zakazanych pripon (conf/local.env, .git, log/<driver> zustavaly verejne)');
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
($res) = run_cgi($app, query => 'page=default&func=setlanguage&lang=DE');
like(parse_response($res)->{'body'}, qr/<html lang="de"/, 'regrese: kazdy jazyk krome EN mel lang="cs" - DE -> de');
($res) = run_cgi($app, query => 'page=pweCreator&func=default');
is(parse_response($res)->{'status'}, 404, 'novy web: stranka pweCreator neexistuje (404)');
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
($rc, $out) = run_tool("$TOOLS/new-module.pl", 'page', $app, 'sprava', '--site', 'Default', '--services', 'UserAccount');
is($rc, 0, 'new-module.pl page sprava') or diag($out);
{
    my $pm = slurp("$app/Pages/sprava/sprava.pm");
    ok($pm =~ s/\$self->\{'func'\}->\{'default'\} = \[\];/\$self->{'func'}->{'default'} = ['admin'];/, 'stranka sprava: akce default jen pro skupinu admin');
    spit("$app/Pages/sprava/sprava.pm", $pm);
}
($res, $err) = run_cgi($app, query => 'page=sprava&func=default');
is(parse_response($res)->{'status'}, 401, 'regrese: v novem webu byl kazdy navstevnik admin - stranka pro admina vraci 401') or diag($err);
foreach my $v ('false', 'off', 'no', '0') {
    ($res) = run_cgi($app, query => 'page=sprava&func=default', env => {PWE_CONF_pwe_development => $v});
    is(parse_response($res)->{'status'}, 401, "regrese: PWE_CONF_pwe_development=$v vyvojovy rezim NEZAPNE (retezec byl v Perlu pravdivy) -> 401");
    ($res) = run_cgi($app, env => {PWE_CONF_pwe_development => $v});
    unlike(parse_response($res)->{'body'}, qr/DumpData/, "PWE_CONF_pwe_development=$v: zadny vypis dat sablon");
}
($res, $err) = run_cgi($app, query => 'page=sprava&func=default', env => {PWE_CONF_pwe_development => 1});
is(parse_response($res)->{'status'}, 200, 'vyvojovy rezim zapnuty vyslovne (PWE_CONF_pwe_development=1): zkratka skupina admin funguje') or diag($err);
($res) = run_cgi($app, env => {PWE_CONF_pwe_development => 'true'});
like(parse_response($res)->{'body'}, qr/DumpData/, 'vyvojovy rezim zapnuty vyslovne (true): vypis dat sablon je k dispozici');

# --- --examples: ukazka uploadu potrebuje nahravani, ale s rozumnym limitem ---
{
    my $ex = "$base/ex.web";
    my ($rc_e, $out_e) = run_tool("$TOOLS/new-webapp.pl", 'ex.web', '--dir', $ex, '--examples');
    is($rc_e, 0, 'new-webapp.pl --examples') or diag($out_e);
    my $c = do("$ex/conf/web.conf");
    is($c->{'pwe'}->{'development'}, 0, '--examples: development => 0');
    is($c->{'pwe'}->{'cgi_disableupload'}, 0, '--examples: nahravani zapnute (ukazka formExamples)');
    is($c->{'pwe'}->{'cgi_maxfilesize'}, 10 * 1048576, '--examples: limit tela requestu 10 MB (ne 100 MB)');
    like($c->{'pwe'}->{'assets_dir'}, qr/uploadfile/, '--examples: uploadfile/ se serviruje (ukazka)');
    ok((grep { $_ eq 'formExamples' } @{$c->{'pwe'}->{'core_pages'}}) && !(grep { /creator/i } @{$c->{'pwe'}->{'core_pages'}}), '--examples: ukazkove stranky ano, generator kodu ne');
    like($out_e, qr/Ukazkove stranky \(--examples\)[^\n]*pred provozem odeber/, '--examples: generator upozorni, ze ukazky do provozu nepatri');
}

# --- volby generatoru se zapisuji do kodu a konfigurace: neplatne hodnoty odmitne ---
{
    my ($rc_l, $out_l) = run_tool("$TOOLS/new-webapp.pl", 'lang.web', '--dir', "$base/lang.web", '--lang', 'CZE,EN@US');
    isnt($rc_l, 0, 'regrese: --lang CZE,EN@US se zapsal do web.conf jako "EN@US" (Perl interpoloval @US) - generator ho odmitne');
    like($out_l, qr/Neplatny jazyk --lang 'EN\@US'/, 'new-webapp.pl: srozumitelna chyba k neplatnemu jazyku');
    ok(!-e "$base/lang.web", 'new-webapp.pl: pri neplatnem jazyku nic nevytvori');
    ($rc_l, $out_l) = run_tool("$TOOLS/new-webapp.pl", 'lang.web', '--dir', "$base/lang.web", '--lang', ' cze, en ');
    is($rc_l, 0, 'new-webapp.pl --lang s mezerami') or diag($out_l);
    my $langconf = do("$base/lang.web/conf/web.conf");
    is_deeply($langconf->{'http'}->{'languages'}, ['CZE', 'EN'], 'regrese: uvodni mezera zustavala v nazvu jazyka (" CZE")');
    ok(-f "$base/lang.web/Pages/default/rb_EN.tmpl" && !-e "$base/lang.web/Pages/default/rb_ CZE.tmpl", 'rb soubory podle ocistenych jazyku');

    # --dir je cesta (relativni k aktualnimu adresari), ne nazev webu ve webapps/
    my $cwd = getcwd();
    chdir($base) or die $!;
    my ($rc_d, $out_d) = run_tool("$TOOLS/new-webapp.pl", 'rel.web', '--dir', 'relweb29');
    chdir($cwd) or die $!;
    is($rc_d, 0, 'new-webapp.pl --dir <relativni cesta>') or diag($out_d);
    ok(-f "$base/relweb29/conf/web.conf", 'regrese: --dir bez lomitka zalozil web ve webapps/<nazev> - je to cesta od aktualniho adresare');
    ok(!-e "$REPO/webapps/relweb29", 've webapps/ nic nevzniklo');
    remove_tree("$REPO/webapps/relweb29") if (-d "$REPO/webapps/relweb29" and !-e "$REPO/webapps/relweb29/.git");
}

# =============================================================================================
# 4. new-module.pl: sablony koster, overeni voleb, vychozi adresare
# =============================================================================================
{
    my $pm = slurp("$app/Pages/sprava/sprava.pm");
    like($pm, qr/^=head1 NAME\n\nPages::sprava::sprava - /m, 'kostra stranky: POD NAME');
    like($pm, qr/^=head2 B<\[Public\] default\(\)>$/m, 'kostra stranky: POD u metod');
    like($pm, qr/\$WEB->setIDP\("sprava"\);/, 'regrese: kostra nastavovala idp "<stranka>_default", menu testuje nazev stranky');
    like($pm, qr/require Libs::MyDBI;/, 'kostra stranky: KOMODO s Libs::MyDBI');
    like($pm, qr/^my \(\$CONF, \$LOG, \$VALIDATE, \$DBI, \$ENTITIES, \$USER, \$WEB, \$USERACCOUNT\);$/m, 'kostra stranky: promenna sluzby je deklarovana');
    if (eval { require Pod::Checker; 1 }) {
        foreach my $mod (['page', 'Pages/sprava/sprava.pm']) {
            my $checker = Pod::Checker->new(-quiet => 1);
            open(my $null, '>', '/dev/null') or die $!;
            $checker->parse_from_file("$app/$mod->[1]", $null);
            close($null);
            is($checker->num_errors(), 0, "kostra $mod->[0]: POD bez chyb (podchecker)");
        }
    }

    # nazvy z prikazove radky se vkladaji do kodu Perlu: jen identifikatory
    my @bad = (
        ['page',    'p1', '--services', 'user-account'],
        ['page',    'p2', '--services', 'UserAccount,X;system(1)'],
        ['page',    'p3', '--site', 'Default; BEGIN{1}'],
        ['site',    'S1', '--parent', 'Default::x'],
        ['entity',  'E1', '--table', 'my"t'],
        ['entity',  'E2', '--table', 'items', '--dbid', 'db1"; system(1); "'],
        ['service', "Sv\n"],
    );
    foreach my $b (@bad) {
        my ($type, $name, @o) = @{$b};
        my ($rc_b, $out_b) = run_tool("$TOOLS/new-module.pl", $type, $app, $name, @o);
        (my $show = "$type $name @o") =~ s/\n/\\n/g;
        isnt($rc_b, 0, "regrese: new-module.pl $show - volba se bez kontroly zapsala do kodu modulu; ted je odmitnuta") or diag($out_b);
        my %dirs = (page => 'Pages', site => 'Sites', entity => 'Entities', service => 'Services');
        (my $n = $name) =~ s/\n//g;
        opendir(my $dh, "$app/$dirs{$type}") or die $!;
        my @made = grep { $_ eq $n or $_ eq $name } readdir($dh);
        closedir($dh);
        is(scalar(@made), 0, "new-module.pl $show: nic nevytvoril");
    }
    my ($rc_e, $out_e) = run_tool("$TOOLS/new-module.pl", 'entity', $app, 'Zbozi', '--table', 'zbozi', '--dbid', 'db2');
    is($rc_e, 0, 'new-module.pl entity --dbid db2') or diag($out_e);
    my $ent = slurp("$app/Entities/Zbozi/Zbozi.pm");
    like($ent, qr/"db2", "zbozi", \$opts\)/, 'entita: --dbid a --table v konstruktoru');
    like($ent, qr/^=head1 NAME\n\nEntities::Zbozi::Zbozi - /m, 'kostra entity: POD NAME');
    like($ent, qr/^    \$WEB      = new Libs::Web;$/m, 'kostra entity: blok KOMODO ma telo vcetne $WEB');
    my $o = `$^X -I'$app' -I'$ROOT' -c '$app/Entities/Zbozi/Zbozi.pm' 2>&1`;
    like($o, qr/syntax OK/, 'perl -c kostry entity') or diag($o);
    remove_tree("$app/Entities/Zbozi");    # entita bez databaze by se nenacetla

    # vzhled odvozeny od rodice: hooky zivotniho cyklu rodice se neproxuji (loader by je spustil dvakrat)
    make_path("$app/Sites/Zaklad");
    spit("$app/Sites/Zaklad/Zaklad.pm", <<'PM');
package Sites::Zaklad::Zaklad;
use strict;
our $COUNT = 0;
sub new { my ($class) = @_; return bless({}, $class); }
sub newRequest { $COUNT++; }
sub autostart { return 1; }
sub flush { return 1; }
sub ahoj { return 'ahoj'; }
sub KOMODO { return; }
1;
PM
    my ($rc_s, $out_s) = run_tool("$TOOLS/new-module.pl", 'site', $app, 'Odvozeny', '--parent', 'Zaklad');
    is($rc_s, 0, 'new-module.pl site --parent Zaklad') or diag($out_s);
    my $site = slurp("$app/Sites/Odvozeny/Odvozeny.pm");
    like($site, qr/^sub ahoj \{ my \$self = shift; return \$WEB->ahoj\(\@_\); \}$/m, 'odvozeny vzhled: bezna metoda rodice ma proxy');
    unlike($site, qr/^sub (?:newRequest|autostart|flush) /m, 'regrese: odvozeny vzhled proxoval newRequest a autostart rodice (hook bezel dvakrat)');
    like($site, qr/^sub Site_Zaklad \{/m, 'odvozeny vzhled: injektor rodice');
    like($site, qr/^sub AUTOLOAD \{/m, 'odvozeny vzhled: AUTOLOAD deleguje zbytek');
    $o = `$^X -I'$app' -I'$ROOT' -c '$app/Sites/Odvozeny/Odvozeny.pm' 2>&1`;
    like($o, qr/syntax OK/, 'perl -c odvozeneho vzhledu') or diag($o);
    remove_tree("$app/Sites/Odvozeny", "$app/Sites/Zaklad");

    # web.conf bez klicu pwe.<typ>_dir a bez pwe.core_sites: plati vychozi hodnoty enginu
    my $min = "$base/min.web";
    my ($rc_m, $out_m) = run_tool("$TOOLS/new-webapp.pl", 'min.web', '--dir', $min);
    is($rc_m, 0, 'new-webapp.pl min.web') or diag($out_m);
    my $wc = slurp("$min/conf/web.conf");
    $wc =~ s/^\s+(?:pages|sites|services|entities)_dir\s+=>.*\n//mg;
    $wc =~ s/^\s+core_sites\s+=>.*\n//m;
    spit("$min/conf/web.conf", $wc);
    my $minconf = do("$min/conf/web.conf");
    ok(ref($minconf) eq 'HASH' && !exists($minconf->{'pwe'}->{'pages_dir'}) && !exists($minconf->{'pwe'}->{'core_sites'}), 'min.web: web.conf bez pwe.pages_dir a bez pwe.core_sites');
    ($rc_m, $out_m) = run_tool("$TOOLS/new-module.pl", 'page', $min, 'kontakt', '--site', 'Default');
    is($rc_m, 0, 'new-module.pl nad webem bez pwe.pages_dir') or diag($out_m);
    ok(-f "$min/Pages/kontakt/kontakt.pm" && !-e "$min/Pagess", 'regrese: bez pwe.pages_dir vznikala stranka v adresari Pagess/');
    like(slurp("$min/Pages/kontakt/kontakt.pm"), qr/^package Pages::kontakt::kontakt;/m, 'package Pages::...');
    remove_tree("$min/Sites/Default");    # vzhled Default si web bere z enginu (vychozi pwe.core_sites = Default)
    ($rc_m, $out_m) = run_tool("$TOOLS/new-module.pl", 'page', $min, 'onas', '--site', 'Default');
    unlike($out_m, qr/VAROVANI: vzhled Default/, 'regrese: bez klice pwe.core_sites hlasil new-module.pl vzhled Default z enginu jako chybejici');
    ($rc_m, $out_m) = run_tool("$TOOLS/check-webapp.pl", $min, '--static');
    unlike($out_m, qr/Pagess|Sitess|Servicess|Entitiess/, 'regrese: check-webapp.pl hledal moduly v Pagess/ (vychozi adresar se zdvojenym s)') or diag($out_m);
    like($out_m, qr/^OK   pwe\.default_page 'default' existuje$/m, 'check-webapp.pl: web bez pwe.pages_dir - default stranka nalezena');
    unlike($out_m, qr/^FAIL/m, 'check-webapp.pl: web s vychozimi adresari a vzhledem z enginu bez chyb') or diag($out_m);
}

# =============================================================================================
# 5. check-webapp.pl: varovani na nastaveni, ktera nepatri do provozu
# =============================================================================================
{
    ($rc, $out) = run_tool("$TOOLS/check-webapp.pl", $app, '--static');
    is($rc, 0, 'check-webapp.pl --static: novy web bez chyb') or diag($out);
    like($out, qr/^OK   pwe\.development vypnuty \(provozni rezim\)$/m, 'check-webapp.pl: novy web je v provoznim rezimu');
    unlike($out, qr/^WARN (?:pwe\.development|vyvojovy rezim|pwe\.core_pages|pwe\.cgi_maxfilesize)/m, 'check-webapp.pl: novy web nema zadne varovani k provozu') or diag($out);

    my $wc_orig = slurp("$app/conf/web.conf");
    (my $wc = $wc_orig) =~ s/^(\s+development\s+=>) 0,/$1 1,/m or die 'development';
    $wc =~ s/^(\s+cgi_maxfilesize\s+=>) 1048576,/$1 (100 * 1048576),/m or die 'maxfilesize';
    $wc =~ s/core_pages(\s+)=> \["css", "errorPage", "systemPage"\]/core_pages$1=> ["css", "errorPage", "systemPage", "pweCreator", "formExamples"]/ or die 'core_pages';
    spit("$app/conf/web.conf", $wc);
    my $df_orig = slurp("$app/Dockerfile");
    (my $df_old = $df_orig) =~ s/ \\\n\s+PWE_CONF_pwe_development=0\n/\n/ or die 'ENV';
    spit("$app/Dockerfile", $df_old);
    ($rc, $out) = run_tool("$TOOLS/check-webapp.pl", $app, '--static');
    is($rc, 0, 'check-webapp.pl: nastaveni pro vyvoj jsou varovani, ne chyby') or diag($out);
    like($out, qr/^WARN pwe\.development je zapnuty v conf\/web\.conf: vyvojovy rezim /m, 'check-webapp.pl: WARN na zapnuty vyvojovy rezim');
    like($out, qr/^WARN vyvojovy rezim v image: Dockerfile nenastavuje ENV PWE_CONF_pwe_development=0 /m, 'check-webapp.pl: WARN na Dockerfile bez zapeceneho provozniho rezimu');
    like($out, qr/^WARN pwe\.core_pages povoluje ukazkovou stranku enginu formExamples /m, 'check-webapp.pl: WARN na ukazkovou stranku s uploadem');
    like($out, qr/^WARN pwe\.cgi_maxfilesize = 100 MB/m, 'check-webapp.pl: WARN na 100 MB tela requestu');
    like($out, qr/^WARN pwe\.core_pages uvadi 'pweCreator' - tato stranka byla z enginu odstranena\. Polozku z conf\/web\.conf smaz/m, 'check-webapp.pl: web se starou polozkou pweCreator dostane radu (varovani, ne chybu)');
    unlike($out, qr/^FAIL/m, 'check-webapp.pl: zadny FAIL') or diag($out);
    spit("$app/conf/web.conf", $wc_orig);
    spit("$app/Dockerfile", $df_orig);

    # --- web z verze 2.x ma v core_entities entitu DBTable, kterou engine uz nema: rada, ne chyba ---
    {
        my $dbapp = "$base/dbent.web";
        my ($rc_n, $out_n) = run_tool("$TOOLS/new-webapp.pl", 'dbent.web', '--dir', $dbapp, '--db', 'mariadb');
        is($rc_n, 0, 'new-webapp.pl dbent.web --db mariadb') or diag($out_n);
        my $dbc_orig = slurp("$dbapp/conf/web.conf");
        (my $dbc_old = $dbc_orig) =~ s/core_entities(\s+)=> \["Session"\]/core_entities$1=> ["DBTable", "Session"]/ or die 'core_entities';
        spit("$dbapp/conf/web.conf", $dbc_old);
        my ($rc_e, $out_e) = run_tool("$TOOLS/check-webapp.pl", $dbapp, '--static');
        is($rc_e, 0, 'check-webapp.pl: stara polozka DBTable v core_entities neni chyba') or diag($out_e);
        like($out_e, qr/^WARN pwe\.core_entities uvadi 'DBTable' - tato entita byla z enginu odstranena .*Polozku z conf\/web\.conf smaz/m, 'check-webapp.pl: web se starou polozkou DBTable v core_entities dostane radu (varovani, ne chybu)');
        unlike($out_e, qr/^FAIL/m, 'check-webapp.pl: DBTable v core_entities - zadny FAIL') or diag($out_e);
        spit("$dbapp/conf/web.conf", $dbc_orig);
        ($rc_e, $out_e) = run_tool("$TOOLS/check-webapp.pl", $dbapp, '--static');
        unlike($out_e, qr/^WARN pwe\.core_entities/m, 'check-webapp.pl: novy web s databazi varovani k core_entities nema') or diag($out_e);
    }

    # --- ochrana proti CSRF: vypnuta nebo chybejici v konfiguraci, formular s method="post" bez tokenu ---
    ($rc, $out) = run_tool("$TOOLS/check-webapp.pl", $app, '--static');
    like($out, qr/^OK   http\.csrf_check zapnuty /m, 'check-webapp.pl: novy web ma ochranu proti CSRF zapnutou');
    like($out, qr/^OK   sablony: \d+ souboru, zadny formular s method="post" bez tokenu proti CSRF$/m, 'check-webapp.pl: novy web nema formular bez tokenu');
    unlike($out, qr/^WARN (?:http\.csrf_check|http\.cookie_httponly|formular)/m, 'check-webapp.pl: novy web nema varovani k CSRF ani ke cookie') or diag($out);
    unlike($out, qr/^---- \S+: hlavicka dokumentu nevklada/m, 'check-webapp.pl: layout z generatoru vklada templates/meta.html (zadna informace)') or diag($out);

    ($wc = $wc_orig) =~ s/^(\s+csrf_check\s+=>) 1,/$1 0,/m or die 'csrf_check';
    $wc =~ s/^(\s+cookie_httponly\s+=>) 1,/$1 0,/m or die 'cookie_httponly';
    spit("$app/conf/web.conf", $wc);
    ($rc, $out) = run_tool("$TOOLS/check-webapp.pl", $app, '--static');
    is($rc, 0, 'check-webapp.pl: vypnuta ochrana proti CSRF je varovani, ne chyba') or diag($out);
    like($out, qr/^WARN http\.csrf_check je vypnuty: formulare a akce, ktere meni data, nejsou chraneny proti CSRF\. Nastav http\.csrf_check => 1 /m, 'check-webapp.pl: WARN na http.csrf_check => 0');
    like($out, qr/^WARN http\.cookie_httponly je vypnuty: /m, 'check-webapp.pl: WARN na cookie session bez HttpOnly');
    ($wc = $wc_orig) =~ s/^\s+csrf_check\s+=> 1,[^\n]*\n(?:\s+#[^\n]*\n)*//m or die 'csrf_check radek';
    spit("$app/conf/web.conf", $wc);
    is(ref(do("$app/conf/web.conf")), 'HASH', 'web.conf bez klice csrf_check je platny');
    ($rc, $out) = run_tool("$TOOLS/check-webapp.pl", $app, '--static');
    like($out, qr/^WARN http\.csrf_check v conf\/web\.conf chybi \(vychozi hodnota enginu je 0\): /m, 'check-webapp.pl: WARN na web bez klice http.csrf_check (starsi web)');
    spit("$app/conf/web.conf", $wc_orig);

    # formulare v sablonach webu: hlasi se jen method="post" bez tokenu, mistni cil a pevna metoda
    make_path("$app/Pages/formular");
    spit("$app/Pages/formular/formular.pm", "package Pages::formular::formular;\nuse strict;\nsub new { my (\$class, \$self) = \@_; \$self->{'func'}->{'default'} = []; bless \$self, \$class; return \$self; }\nsub KOMODO { return; }\n1;\n");
    spit("$app/Pages/formular/$_", "[% # RESOURCE BUNDLE %]\n\n") foreach (qw(rb.tmpl rb_EN.tmpl rb_DE.tmpl));
    spit("$app/Pages/formular/main.html", <<'HTML');
<h1>Formulare</h1>
<form id="f1" action="[% script_name | html %]" method="post">
  <input type="text" name="a" />
</form>
<form id="f2" action="[% script_name | html %]" method="POST">
  [% INCLUDE templates/csrf.html %]
  <input type="text" name="b" />
</form>
<form id="f3" action="[% script_name | html %]" method="get"><input type="text" name="q" /></form>
<form id="f4" action="[% script_name | html %]"><input type="text" name="q" /></form>
<form id="f5" action="https://brana.example.com/platba" method="post"><input type="hidden" name="castka" value="1" /></form>
<form id="f6" action="[% script_name | html %]" method="[% method | html %]"><input type="text" name="c" /></form>
<form id="f7" [% IF a > 1 %]class="x"[% END %] action="[% script_name | html %]" method='POST'>
  <input type="hidden" name="csrf_token" value="[% csrf_token | html %]" />
</form>
<form id="f8" [% IF a > 1 %]class="x"[% END %] method=post action="[% script_name | html %]">
  <input type="text" name="d" />
</form>
HTML
    ($rc, $out) = run_tool("$TOOLS/check-webapp.pl", $app, '--static');
    is($rc, 0, 'check-webapp.pl: formular bez tokenu je varovani, ne chyba') or diag($out);
    like($out, qr/^WARN formular s method="post" bez tokenu proti CSRF: Pages\/formular\/main\.html:2, Pages\/formular\/main\.html:16 - vloz do formulare \[% INCLUDE templates\/csrf\.html %\]/m,
        'check-webapp.pl: WARN vyjmenuje formulare s method="post" bez tokenu (soubor:radek); formular s tokenem, GET, cizi cil a metodu z promenne nehlasi') or diag($out);
    unlike($out, qr/^OK   sablony:/m, 'check-webapp.pl: s formularem bez tokenu neni radek OK k sablonam');
    remove_tree("$app/Pages/formular");

    # hlavicka vzhledu bez templates/meta.html: jen informace, zadne varovani
    my $lh_orig = slurp("$app/Sites/Default/layout_header.html");
    (my $lh = $lh_orig) =~ s/^\s+\[% INCLUDE templates\/meta\.html %\]\n//m or die 'meta.html';
    spit("$app/Sites/Default/layout_header.html", $lh);
    ($rc, $out) = run_tool("$TOOLS/check-webapp.pl", $app, '--static');
    like($out, qr/^---- Sites\/Default\/layout_header\.html: hlavicka dokumentu nevklada \[% INCLUDE templates\/meta\.html %\]/m, 'check-webapp.pl: hlavicka vzhledu bez templates/meta.html je informace');
    unlike($out, qr/^(?:WARN|FAIL) [^\n]*meta\.html/m, 'check-webapp.pl: chybejici templates/meta.html neni varovani ani chyba');
    like($out, qr/^---- VYSLEDEK: bez chyb, 0 varovani$/m, 'check-webapp.pl: novy web bez templates/meta.html je stale bez varovani') or diag($out);
    spit("$app/Sites/Default/layout_header.html", $lh_orig);
}

# --- nastroje a prostredi: hodnoty s mezerou, prepisy konfigurace v kontejneru ---
SKIP: {
    my $bash = (grep { -x $_ } map { "$_/bash" } split(/:/, ($ENV{'PATH'} || '')), '/bin')[0];
    skip 'pwe-cgi.sh a ensure_modules se zkousi jen v kontejneru (Linux, bash)', 8 unless ($^O eq 'linux' and $bash);
    require File::Temp;
    my $fake = File::Temp::tempdir('pwe-t29-XXXXXX', TMPDIR => 1, CLEANUP => 1);

    # pwe-cgi.sh: skript, ktery bezi uvnitr kontejneru, predava enginu promenne databaze. Heslo s mezerou
    # se drive rozpadlo na dve slova a env spustil "pass" misto perlu.
    my $cgi = slurp("$TOOLS/pwe-cgi.sh");
    my ($inline) = $cgi =~ /"\$IMAGE" -c '\n(.*)'\s*\z/s;
    ok(defined($inline) && $inline =~ /exec env -i /, 'pwe-cgi.sh: skript pro kontejner nalezen');
    spit("$fake/perl", "#!/bin/sh\nenv | grep '^PWE_CONF_dbi_' | sort\necho \"ARGS=\$*\"\n");
    chmod(0755, "$fake/perl");
    make_path("$fake/web");
    my $pid = open(my $ph, '-|');
    die "fork: $!" unless (defined($pid));
    if ($pid == 0) {
        chdir("$fake/web") or exit(125);
        %ENV = (PATH => "$fake:$ENV{'PATH'}", QS => 'page=default', METHOD => 'GET', SCRIPT => '/pwe.fcgi', COOKIE => '', LOGLEVEL => 1, POST_LEN => 0,
            PWE_CONF_dbi_db1_password => 'my pass', PWE_CONF_dbi_db1_login => 'pwe');
        open(STDERR, '>&', \*STDOUT);
        exec($bash, '-c', ($inline || 'exit 9')) or exit(127);
    }
    my $got = do { local $/; <$ph> };
    close($ph);
    is($? >> 8, 0, 'pwe-cgi.sh: skript v kontejneru skoncil 0 i s heslem obsahujicim mezeru') or diag($got);
    like($got, qr/^PWE_CONF_dbi_db1_password=my pass$/m, 'regrese: heslo databaze s mezerou se rozpadlo na dve slova (neuvozena promenna $DB)') or diag($got);
    like($got, qr/^PWE_CONF_dbi_db1_login=pwe$/m, 'pwe-cgi.sh: ostatni promenne databaze se predaji');
    like($got, qr{^ARGS=/PWE/PWE/pwe\.fcgi$}m, 'pwe-cgi.sh: spousti se engine, ne cast hodnoty promenne') or diag($got);

    # ensure_modules: pri opakovanem spusteni v kontejneru se predaji prepisy konfigurace PWE_CONF_* volajiciho
    spit("$fake/docker", "#!/bin/sh\nfor a in \"\$@\"; do printf '%s\\n' \"\$a\"; done > '$fake/docker.args'\nexit 0\n");
    chmod(0755, "$fake/docker");
    spit("$fake/tool.pl", <<'EOS');
use strict;
use warnings;
use PWE::ToolEnv qw(ensure_modules);
{ no warnings 'redefine'; *PWE::ToolEnv::in_container = sub { return 0; }; }
ensure_modules('PWE::Tento::Modul::Neexistuje');
EOS
    $pid = open($ph, '-|');
    die "fork: $!" unless (defined($pid));
    if ($pid == 0) {
        $ENV{'PATH'} = "$fake:$ENV{'PATH'}";
        $ENV{'PWE_CONF_smtp_primary_host'}   = 'smtp.example.test';
        $ENV{'PWE_CONF_smtp_primary_authpw'} = 'tajne heslo';
        $ENV{'PWE_CONF_pwe_home'}            = '/cesta/na/hostiteli/';
        open(STDERR, '>&', \*STDOUT);
        exec($^X, "-I$TOOLS/lib", "$fake/tool.pl") or exit(127);
    }
    $got = do { local $/; <$ph> };
    close($ph);
    my @dargs = split(/\n/, slurp("$fake/docker.args"));
    my %env_names = map { ($dargs[$_] eq '-e') ? ($dargs[$_ + 1] => 1) : () } 0 .. $#dargs - 1;
    ok($env_names{'PWE_CONF_smtp_primary_host'} && $env_names{'PWE_CONF_smtp_primary_authpw'}, 'regrese: nastroj spusteny znovu v kontejneru zahazoval prepisy PWE_CONF_* volajiciho (smtp-test.pl testoval jine nastaveni)') or diag("@dargs\n$got");
    ok(!(grep { /tajne heslo/ } @dargs), 'ensure_modules: hodnota promenne neni v prikazove radce (predava se jen jmeno)');
    ok(!$env_names{'PWE_CONF_pwe_home'} && !(grep { /^PWE_CONF_pwe_home/ } @dargs), 'ensure_modules: koren webu z hostitele se do kontejneru nepredava');
}

# =============================================================================================
# 6. vyvojovy stack: porty jen na loopbacku, nginx a nahrane soubory
# =============================================================================================
SKIP: {
    my $compose = slurp("$REPO/docker-compose.yml");
    my $nginx   = slurp("$REPO/docker-compose/docker-compose_nginx.conf");
    skip 'docker-compose.yml neni k dispozici (engine bez korene repozitare)', 30 unless (length($compose) and length($nginx));

    my @ports = $compose =~ /^      - "([^"]*:\d+)"$/mg;
    is(scalar(@ports), 5, 'compose: pet zverejnenych portu (tri databaze, web, posta)') or diag("@ports");
    my @open = grep { $_ !~ /^\$\{PWE_BIND_ADDR:-127\.0\.0\.1\}:\$\{[A-Z_]+_PUB_PORT:-\d+\}:\d+$/ } @ports;
    is_deeply(\@open, [], 'regrese: stack zverejnoval web, databaze a postu na vsech rozhranich s vychozimi hesly - porty jen na 127.0.0.1 (PWE_BIND_ADDR)') or diag("@open");
    like($compose, qr/^#.*\bPWE_BIND_ADDR\b/m, 'compose: zahlavi popisuje PWE_BIND_ADDR');
    foreach my $svc (qw(fcgi debugger)) {
        my ($body) = $compose =~ /^  \Q$svc\E:\n((?:(?:    .*)?\n)+)/m;
        unlike($body || 'ports:', qr/^    ports:/m, "compose: sluzba $svc nezverejnuje zadny port (FastCGI nema autentizaci)");
    }
    my $common = slurp("$REPO/docker-compose/docker-compose_common.env");
    unlike($common, qr/^PWE_CONF_pwe_/m, 'compose: spolecne promenne neprepisuji nastaveni webu (assets_dir, assets_browse_dir, upload_dir...) - plati conf/web.conf');
    like($common, qr/^FCGI_SOCKET_PATH=:7779$/m, 'compose: FCGI_SOCKET_PATH zustava');

    # sablonu rozbaluje bash uvnitr dvojitych uvozovek: neescapovana uvozovka by konfiguraci poskodila
    unlike($nginx, qr/(?<!\\)"/, 'nginx: sablona nema neescapovanou dvojitou uvozovku (rozbaluje ji bash)');
    unlike($nginx, qr/`|(?<!\\)\$\(/, 'nginx: sablona nema zpetny apostrof ani $( ) (bash by je spustil)');
    my ($static_loc) = $nginx =~ /^  (location ~ \^\/\([a-z|]+\)\/ \{)$/m;
    is($static_loc, 'location ~ ^/(assets|static)/ {', 'regrese: nginx serviroval uploadfile/ stejne jako duveryhodnou statiku - lokace statiky ho uz neobsahuje');
    my ($upload) = $nginx =~ /^  location \^~ \/uploadfile\/ \{\n(.*?)^  \}$/ms;
    ok(defined($upload), 'nginx: nahrane soubory maji vlastni lokaci (^~ /uploadfile/)') or diag($nginx);
    $upload = '' unless (defined($upload));
    like($upload, qr/^\s+add_header X-Content-Type-Options nosniff always;$/m, 'nginx uploadfile: nosniff');
    like($upload, qr/^\s+add_header Content-Security-Policy \\"default-src 'none'; sandbox\\" always;$/m, 'nginx uploadfile: CSP sandbox');
    like($upload, qr/^\s+add_header Content-Disposition \\\$pwe_upload_disposition always;$/m, 'nginx uploadfile: Content-Disposition (priloha pro vse krome obrazku)');
    like($upload, qr/^\s+default_type application\/octet-stream;$/m, 'nginx uploadfile: neznamy typ = application/octet-stream');
    my ($types) = $upload =~ /types \{(.*?)\}/s;
    unlike($types || 'html', qr/html|svg|xml|javascript|\bjs\b|css/, 'nginx uploadfile: zadny aktivni typ (html, svg, xml, js) se nenabizi');
    like($upload, qr/location ~ \/\\\. \{\s+return 404;/, 'nginx uploadfile: teckove soubory (uploadfile/.htaccess) se neserviruji');
    like($nginx, qr/^\s+~\*\\\.\(\?:png\|jpe\?g\|gif\|webp\|avif\)\\\$\s+'';$/m, 'nginx: obrazky se zobrazuji (prazdna Content-Disposition), ostatni attachment');
    ok(index($nginx, 'location ~ /\.(?!well-known/)') > 0 && index($nginx, 'location ~ /\.(?!well-known/)') < index($nginx, 'location ~ ^/(assets|static)/'), 'nginx: zakaz teckovych souboru je pred lokaci statiky (z regularnich lokaci plati prvni)');
    like($nginx, qr/^  server_tokens off;$/m, 'nginx: server_tokens off');
    like($nginx, qr/^  client_max_body_size \$\{PWE_MAX_BODY\};$/m, 'nginx: limit tela requestu (PWE_MAX_BODY)');
    like($compose, qr/^      PWE_MAX_BODY: \$\{PWE_MAX_BODY:-10m\}$/m, 'compose: PWE_MAX_BODY (vychozi 10m)');
    is(scalar(() = $nginx =~ /^\s+fastcgi_param HTTP_PROXY '';$/mg), 2, 'nginx: hlavicka Proxy se enginu nepredava (obe FastCGI lokace)');
    like($nginx, qr/add_header X-Content-Type-Options nosniff always;.*?location \@core_assets \{[^}]*add_header X-Content-Type-Options nosniff always;/s, 'nginx: nosniff i pro statiku webu a enginu');

  SKIP: {
        my $bash = (grep { -x $_ } map { "$_/bash" } split(/:/, ($ENV{'PATH'} || '')), '/bin')[0];
        skip 'rozbaleni sablony nginx se zkousi jen v kontejneru (Linux, bash)', 6 unless ($^O eq 'linux' and $bash);
        # stejny prikaz jako sluzba webproxy v docker-compose.yml
        my ($cmd) = $compose =~ /^    command: \/bin\/bash -c '(.*)'$/m;
        ok(defined($cmd) && $cmd =~ m{/etc/nginx/default\.conf\.template}, 'compose: prikaz sluzby webproxy rozbaluje sablonu');
        (my $c = ($cmd || 'exit 9')) =~ s{/etc/nginx/default\.conf\.template}{$REPO/docker-compose/docker-compose_nginx.conf};
        $c =~ s{ > /etc/nginx/conf\.d/default\.conf && sleep 2 && nginx -g "daemon off;"$}{} or $c = 'exit 9';
        local $ENV{'PWE_WEBAPP'}   = 'muj.web';
        local $ENV{'PWE_MAX_BODY'} = '10m';
        open(my $ph, '-|', $bash, '-c', $c) or die $!;
        my $expanded = do { local $/; <$ph> };
        close($ph);
        is($? >> 8, 0, 'rozbaleni sablony nginx skoncilo 0');
        like($expanded, qr{^      root /PWE/webapps/muj\.web;$}m, 'rozbalena konfigurace: adresar webu z PWE_WEBAPP');
        like($expanded, qr{^      fastcgi_param SCRIPT_FILENAME \$fastcgi_script_name;$}m, 'rozbalena konfigurace: promenne nginx zustaly');
        like($expanded, qr{^      add_header Content-Security-Policy "default-src 'none'; sandbox" always;$}m, 'rozbalena konfigurace: uvozovky kolem hodnoty hlavicky');
        like($expanded, qr{^      fastcgi_param APACHE_START_TIME \d+;$}m, 'rozbalena konfigurace: cas startu nginx pro promennou sablon start_time');
    }
}

# =============================================================================================
# 7. vzorove weby
# =============================================================================================
foreach my $ex (['example.web', []], ['example-db.web', ['--db', 'mariadb']]) {
    my ($web, $dbopt) = @{$ex};
    my $dir = "$REPO/webapps/$web";
  SKIP: {
        skip "webapps/$web neni k dispozici ($dir)", 30 unless (-f "$dir/conf/web.conf");
        my $c = do("$dir/conf/web.conf");
        is(ref($c), 'HASH', "$web: web.conf je platny Perl hash");
        ok(!(grep { /creator/i } @{$c->{'pwe'}->{'core_pages'}}), "regrese: $web povoloval generator kodu kazdemu navstevnikovi (pweCreator v core_pages)");
        is($c->{'pwe'}->{'development'}, 0, "$web: development => 0");
        ok(!(grep { $_ eq 'UserAccount' } @{$c->{'pwe'}->{'core_services'}}) && -f "$dir/Services/UserAccount/UserAccount.pm", "regrese: $web daval skupinu admin kazdemu navstevnikovi - ma vlastni sluzbu UserAccount z generatoru");
        like(slurp("$dir/Services/UserAccount/UserAccount.pm"), qr/if \(\$CONF->getValue\("pwe", "development", 0\)\) \{\n\s+\$self->\{'group'\}->\{'admin'\} = 1;\n\s+\$USER->deleteGroup\('guest'\);\n\s+\$USER->addGroup\('admin'\);\n\s+\}/, "$web: skupina admin jen ve vyvojovem rezimu");
        is(scalar(() = slurp("$dir/Services/UserAccount/UserAccount.pm") =~ /^\s+\$USER->addGroup\(/mg), 1, "$web: zadne dalsi pridelovani skupin");
        like($c->{'web'}->{'email_admin'}, qr/\@example\.(?:com|org|net)\z/, "regrese: $web mel jako spravce skutecnou cizi adresu");
        ok($c->{'http'}->{'base_url'} eq $web || $c->{'http'}->{'base_url'} =~ /(?:\A|\.)example\.(?:com|org|net)\z/, "$web: base_url neni skutecna cizi domena");
        is_deeply($c->{'pwe'}->{'smtp_servers'}, [], "$web: zadny SMTP server (hlaseni chyb se neposilaji)");
        cmp_ok($c->{'pwe'}->{'cgi_maxfilesize'}, '<=', 10 * 1048576, "regrese: $web prijimal 100 MB tela requestu");
        my @hits = grep { slurp("$dir/$_") =~ /pweCreator|freebox/i } files_under($dir);
        is_deeply(\@hits, [], "$web: zadna zminka o pweCreator ani o cizi domene") or diag("@hits");
        like(slurp("$dir/Sites/Default/layout_header.html"), qr/\[%\s*title(?:\s*\|\|\s*meta\.title)?\s*\|\s*html\s*%\]/, "regrese: $web tiskl title bez escapovani");
        unlike(slurp("$dir/Sites/Default/layout_header.html"), qr/\[%\s*(?:title|conf_title|conf_description)\s*%\]/, "$web: hlavicka netiskne nic bez filtru html");
        unlike(slurp("$dir/Sites/Default/layout_footer.html"), qr/hostname/, "regrese: $web vypisoval jmeno serveru v paticce kazde stranky");
        like(slurp("$dir/Sites/Default/Default.pm"), qr/^sub AUTOLOAD \{/m, "regrese: vzhled $web nemel AUTOLOAD (metody Libs::Web mimo vyjmenovane padaly)");
        foreach my $rb (grep { m{/rb(?:_\w+)?\.tmpl$} } files_under($dir)) {
            like(slurp("$dir/$rb"), qr/\n\n\z/, "$web/$rb konci prazdnym radkem");
        }

        # soubory, ktere vznikly generatorem, se od jeho vystupu nesmi rozejit
        my $gen = "$base/vzor/$web";
        my ($rc_g, $out_g) = run_tool("$TOOLS/new-webapp.pl", $web, '--dir', $gen, '--examples', '--title', "PWE $web", @{$dbopt});
        is($rc_g, 0, "new-webapp.pl $web (vzor pro porovnani)") or diag($out_g);
        my @same = qw(conf/web.conf Sites/Default/Default.pm Sites/Default/layout_header.html Sites/Default/layout_footer.html
            Services/UserAccount/UserAccount.pm Services/UserAccount/rb.tmpl Services/UserAccount/rb_EN.tmpl
            Pages/default/default.pm Pages/default/main.html Pages/default/msg.html
            .htaccess .gitignore vars robots.txt static/css/site.css Dockerfile);
        push(@same, 'Sites/Default/layout_body.html', 'Sites/Default/rb.tmpl', 'Sites/Default/rb_EN.tmpl') if ($web eq 'example.web');
        push(@same, map { "conf/$_.conf" } qw(mariadb mysql postgres)) if (@{$dbopt});
        foreach my $f (@same) {
            ok(-f "$dir/$f" && slurp("$dir/$f") eq slurp("$gen/$f"), "webapps/$web/$f je shodny s vystupem generatoru");
        }
        my ($rc_c, $out_c) = run_tool("$TOOLS/check-webapp.pl", $dir, '--static');
        is($rc_c, 0, "check-webapp.pl --static $web bez chyb") or diag($out_c);
        unlike($out_c, qr/^WARN \S+ nema rb/m, "regrese: modulum $web chybely soubory rb pro nektery jazyk") or diag($out_c);
        my @warn = $out_c =~ /^(WARN [^\n]*)$/mg;
        ok(@warn == 1 && $warn[0] =~ /^WARN pwe\.core_pages povoluje ukazkovou stranku enginu formExamples /, "$web: jedine varovani kontroly je zamerne (ukazkova stranka formExamples)") or diag($out_c);

        # bezpecnostni funkce enginu 3.0 zapnute stejne jako v novem webu (conf/web.conf je vystup generatoru)
        is($c->{'http'}->{'csrf_check'}, 1, "$web: http.csrf_check => 1");
        is($c->{'pwe'}->{'strict_validation'}, 1, "$web: pwe.strict_validation => 1");
        is($c->{'pwe'}->{'health_path'}, '/healthz', "$web: pwe.health_path => /healthz");
        like(slurp("$dir/Sites/Default/layout_header.html"), qr/\[% INCLUDE templates\/meta\.html %\]/, "$web: hlavicka vklada templates/meta.html");
        my @tpl = grep { /\.(?:html|tmpl)\z/ && !m{(?:^|/)rb(?:_\w+)?\.tmpl\z} } files_under($dir);
        my @unescaped = grep { slurp("$dir/$_") =~ /\[%\s*(?:script_name|l|uid|formid|h\.\w+|table\.(?:name|id))\s*%\]/ } @tpl;
        is_deeply(\@unescaped, [], "$web: sablony netisknou script_name, jazyk ani hodnoty z requestu a databaze bez filtru") or diag("@unescaped");
        foreach my $t (@tpl) {
            my $text = slurp("$dir/$t");
            next unless ($text =~ /<form\b[^>]*\bmethod="POST"/i);
            like($text, qr/^\s+\[% INCLUDE templates\/csrf\.html %\]$/m, "$web/$t: formular s metodou POST vklada templates/csrf.html");
        }
    }
}

SKIP: {
    my $dir = "$REPO/webapps/example-db.web";
    skip "webapps/example-db.web neni k dispozici", 20 unless (-f "$dir/conf/web.conf");

    # DBI trace: kazde SQL vcetne vazanych hodnot (session id) se zapisovalo do log/<ovladac>
    foreach my $p (qw(mariadb mysql postgres)) {
        my $dbc = do("$dir/conf/$p.conf");
        ok(ref($dbc) eq 'HASH' && !$dbc->{'db1'}->{'loglevel'}, "regrese: conf/$p.conf mel zapnuty DBI trace (loglevel 1/5 zapisoval sid do log/) - je 0");
    }

    # ulozene XSS: hodnoty z databaze se v tabulce tiskly bez escapovani
    my $tt = Template->new({INCLUDE_PATH => [$dir, $ROOT], ABSOLUTE => 0}) or die Template->error();
    my $evil = '<script>alert(1)</script>';
    my %vars = (script_name => 'pwe.fcgi', table => {id => 1, name => 'table-user-list', script => '/pwe.fcgi?page=dbTableExamples&func=default', endpage => 1,
        rows => [{uid => '7"><img src=x onerror=alert(2)>', fullname => $evil, created => $evil, updated => $evil, active => 'f'}]});
    my $html = '';
    ok($tt->process('Pages/dbTableExamples/accountTable.html', \%vars, \$html), 'accountTable.html se vyrenderuje') or diag($tt->error());
    unlike($html, qr/<script>alert\(1\)|<img src=x/, 'regrese: fullname (a dalsi hodnoty z DB) se tiskly neescapovane - ulozene XSS');
    like($html, qr/&lt;script&gt;alert\(1\)&lt;\/script&gt;/, 'accountTable.html: hodnota z databaze je escapovana (| html)');
    unlike(slurp("$dir/Pages/dbTableExamples/accountTable.html"), qr/\[%\s*h\.\w+\s*%\]/, 'accountTable.html: zadna hodnota radku bez filtru');
    like(slurp("$dir/Pages/dbTableExamples/accountTable.html"), qr/\A\[% PROCESS templates\/resource_bundle\.tmpl %\]/, 'regrese: tabulka vykreslena samostatne (AJAX) nemela texty - nacita si resource bundle sama');

    # zmena dat: jen POST (formular), zadny odkaz s func=...&uid=...; vstup ma pravidla
    my $btn = '';
    ok($tt->process('Pages/dbTableExamples/activebtn.html', {script_name => 'pwe.fcgi', uid => 5, active => 't'}, \$btn), 'activebtn.html se vyrenderuje') or diag($tt->error());
    like($btn, qr/<form id="active-form-5"[^>]* method="POST">/, 'regrese: stav uzivatele se menil odkazem (GET) - prepinac je formular odesilany metodou POST');
    like($btn, qr/name="func" value="toggle"/, 'prepinac: akce toggle ve skrytem poli');
    like($btn, qr/name="active" value="f"/, 'prepinac: aktivni uzivatel -> tlacitko posila opacny stav');
    my $tpls = join('', map { slurp("$dir/Pages/dbTableExamples/$_") } qw(accountTable.html activebtn.html accountForm.html main.html));
    unlike($tpls, qr/func=(?:form|toggle|create)&uid=|href\.tmpl[^\n]*func=(?:form|toggle|create)/, 'sablony: zadny odkaz, ktery by menil data metodou GET');
    my $pm = slurp("$dir/Pages/dbTableExamples/dbTableExamples.pm");
    foreach my $func (qw(create toggle)) {
        like($pm, qr/^    \$self->\{'method'\}->\{'\Q$func\E'\} = \['POST'\];$/m, "dbTableExamples::$func prijima jen POST (atribut method: jina metoda = 405 s hlavickou Allow)");
    }
    unlike($pm, qr/getRequestMethod\(\) eq 'POST'/, 'dbTableExamples: metodu hlida engine (atribut method), ne rucni kontrola v akci');
    unlike($pm, qr/\{'csrf'\}->\{[^}]+\}\s*=\s*0/, 'dbTableExamples: zadna akce nema ochranu proti CSRF vypnutou');
    like($pm, qr/ordercolumns => \[qw\(uid fullname created updated active\)\]/, 'regrese: navstevnik mohl tabulku radit podle libovolneho vyrazu - genTable ma seznam povolenych sloupcu (ordercolumns)');
    like($pm, qr/^    \$WEB->redirect\(\$WEB->url\(page => 'dbTableExamples', func => 'default'\)\);\n    return;$/m, 'dbTableExamples: po zapisu presmerovani ($WEB->redirect) - obnoveni stranky formular neodesle znovu');
    foreach my $f (qw(accountForm.html activebtn.html)) {
        like(slurp("$dir/Pages/dbTableExamples/$f"), qr/^  \[% INCLUDE templates\/csrf\.html %\]$/m, "dbTableExamples/$f: formular nese token proti CSRF");
    }
    like($btn, qr/<input type="hidden" name="csrf_token" value="[^"]*" \/>/, 'prepinac: vyrenderovany formular ma pole csrf_token');

    # schema: nove kroky migrace (stare se neprepisuji), index (sid, name) a endpage jako INTEGER, za nimi
    # kroky stranek dokumentace (tabulky doc_peaks a doc_notes, viz t/33-example-docs.t) a posledni krok
    # rusi tabulku dbtable - sluzba DBTable si od verze 3.0.0 nic neuklada
    my %step = (mariadb => [4, 5, 9], mysql => [4, 5, 9], postgres => [16, 17, 22]);
    foreach my $p (sort keys %step) {
        my $ver = do("$dir/conf/$p.dbversion");
        is(ref($ver), 'HASH', "conf/$p.dbversion je platny Perl hash");
        my ($s_type, $s_index, $s_last) = @{$step{$p}};
        like($ver->{$s_type} || '', qr/\AALTER TABLE `?dbtable`? (?:MODIFY `endpage` int\(11\) DEFAULT 0|ALTER COLUMN endpage TYPE INTEGER);\z/, "conf/$p.dbversion krok $s_type: dbtable.endpage je INTEGER (SMALLINT nestacil na tabulku s vice nez 32767 strankami)");
        like($ver->{$s_index} || '', qr/\A(?:ALTER TABLE `dbtable` ADD KEY `sid_name` \(`sid`,`name`\)|CREATE INDEX dbtable_sid_name ON dbtable \(sid, name\));\z/, "conf/$p.dbversion krok $s_index: index dbtable (sid, name)");
        is((sort { $b <=> $a } keys %{$ver})[0], $s_last, "conf/$p.dbversion: krok $s_last je posledni");
        ok(!(grep { $_ > $s_index and $_ < $s_last and $ver->{$_} !~ /\bdoc_(?:peaks|notes)\b/ } keys %{$ver}), "conf/$p.dbversion: kroky mezi $s_index a $s_last patri jen strankam dokumentace (doc_peaks, doc_notes)");
        like($ver->{$s_last} || '', qr/\ADROP TABLE IF EXISTS `?dbtable`?;\z/, "conf/$p.dbversion krok $s_last: tabulka dbtable se rusi (sluzba DBTable si nic neuklada)");
    }
    like($pm, qr/\{'rules'\}->\{'toggle'\}->\{'uid'\}\s+= \[\['is_regx', 'error_uid', 'parameter', qr\/\\A\[1-9\]\[0-9\]\{0,9\}\\z\/\]\];/, 'regrese: uid se pouzivalo bez validace (reflexe do AJAX fragmentu) - pravidlo s \\A a \\z');
    like($pm, qr/\{'rules'\}->\{'toggle'\}->\{'active'\}\s+= \[\['is_regx', 'error_active_status', 'parameter', qr\/\\A\[tf\]\\z\/\]\];/, 'pravidlo pro active (t/f)');
    like($pm, qr/\{'defined'\}->\{'create'\} = \{parameters => \['fullname'\]\};/, 'create: fullname je povinny');
    like($pm, qr/\{'rules'\}->\{'default'\}->\{'maxrow'\}/, 'regrese: parametry tabulky (maxrow=0 shodil stranku) nemely pravidla');
    like($pm, qr/\{'rules'\}->\{'default'\}->\{'ordercolumn'\} = \[\['is_regx', 'error_table', 'parameter', qr\/\\A\(\?:uid\|fullname\|created\|updated\|active\)\\z\/\]\];/, 'tridit lze jen podle sloupcu, ktere tabulka nabizi');
    unlike($pm, qr/\{'func'\}->\{'test'\}/, 'zadna registrovana akce bez metody');
    unlike($pm, qr{Pages/(?:formExamples|ajaxExamples)/msg\.html}, 'regrese: zpravy se renderovaly sablonami jinych ukazkovych stranek');
    foreach my $rb (qw(rb.tmpl rb_EN.tmpl)) {
        my $text = slurp("$dir/Pages/dbTableExamples/$rb");
        like($text, qr/rb\.msg\.\Q$_\E = /, "dbTableExamples/$rb: text $_") foreach (qw(error_uid error_active_status error_fullname error_table ok_account_created));
    }
    my $svc = slurp("$dir/Services/Accounts/Accounts.pm");
    like($svc, qr/return undef unless \(\$ACCOUNT->hasPrimaryValue\(\)\);/, 'regrese: zmena stavu neexistujiciho uid zakladala novy radek - setActive neznamy uid odmitne');
    unlike($svc, qr/my \$USER\b/, 'sluzba Accounts neprekryva promennou $USER');
    foreach my $mod (qw(Pages/dbTableExamples/dbTableExamples.pm Services/Accounts/Accounts.pm Entities/User/User.pm)) {
        like(slurp("$dir/$mod"), qr/^=head1 NAME$/m, "$mod ma POD NAME");
        my $o = `$^X -I'$dir' -I'$ROOT' -c '$dir/$mod' 2>&1`;
        like($o, qr/syntax OK/, "perl -c $mod") or diag($o);
    }
}

# vzorovy web bez databaze za behu: provozni rezim, nikdo neni admin
SKIP: {
    my $dir = "$REPO/webapps/example.web";
    skip "webapps/example.web neni k dispozici", 5 unless (-f "$dir/conf/web.conf");
    ($res, $err) = run_cgi($dir);
    $r = parse_response($res);
    is($r->{'status'}, 200, 'example.web: default stranka 200') or diag($err);
    unlike($r->{'body'}, qr/DumpData|pweCreator/, 'example.web: zadny vypis dat sablon ani odkaz na generator kodu');
    require Sys::Hostname;
    my ($footer) = $r->{'body'} =~ m{(<footer.*?</footer>)}s;
    unlike($footer || Sys::Hostname::hostname(), qr/\Q@{[Sys::Hostname::hostname()]}\E/, 'regrese: paticka example.web vypisovala jmeno serveru');
    ($res) = run_cgi($dir, query => 'page=default&func=setlanguage&lang=EN');
    like(parse_response($res)->{'body'}, qr/<html lang="en"/, 'example.web: jazyk dokumentu podle jazyka uzivatele');
    unlike($err, qr/\[E\]/, 'example.web: engine nezalogoval chybu') or diag($err);
}

# =============================================================================================
# 8. kostry modulu v dokumentaci: shoda s generatorem a kompilace
# =============================================================================================
# Bloky kodu v dokumentaci oznacene komentarem HTML na radku pred blokem:
#   <!-- kostra: plain|db <typ> <Nazev> [volby] -->   = vystup new-module.pl s temito argumenty nad docasnym webem
#                                                      (plain = web bez databaze, db = web s databazi); u vzhledu se
#                                                      neporovnavaji radky delegovanych metod - jejich vycet zavisi
#                                                      na metodach Libs::Web / rodice a dokumentace ho zkracuje
#   <!-- kostra-web: plain|db <soubor> -->            = soubor, ktery v novem webu vytvori new-webapp.pl (presna shoda)
#   <!-- vyrez: plain|db <soubor> -->                 = souvisly vyrez takoveho souboru
#   <!-- kompilace: plain|db <soubor> -->             = blok ulozeny do webu pod timto jmenem se musi zkompilovat
SKIP: {
    my @docs = grep { -f "$REPO/$_" } qw(docs/04-stranky.md docs/07-vzhled-site.md docs/08-sluzby.md docs/09-databaze-a-entity.md AGENTS.md);
    skip 'dokumentace neni k dispozici (engine bez korene repozitare)', 40 unless (@docs == 5);

    my %web = ('plain' => "$base/doc-plain/mujweb.web", 'db' => "$base/doc-db/mujweb.web");
    my ($rc_p, $out_p) = run_tool("$TOOLS/new-webapp.pl", 'mujweb.web', '--dir', $web{'plain'});
    my ($rc_d, $out_d) = run_tool("$TOOLS/new-webapp.pl", 'mujweb.web', '--dir', $web{'db'}, '--db', 'mariadb');
    is("$rc_p|$rc_d", '0|0', 'docasne weby pro kostry z dokumentace (bez databaze a s databazi)') or diag($out_p . $out_d);

    # novy web s databazi: klic sluzby DBTable v konfiguraci, zadna tabulka dbtable ve schematu
    my $dbc = do("$web{'db'}/conf/web.conf");
    is($dbc->{'http'}->{'dbtable_maxrow_max'}, 200, 'novy web s databazi: http.dbtable_maxrow_max => 200');
    ok(!exists($dbc->{'http'}->{'dbtable_cleanup_every'}), 'novy web s databazi: zadny klic uklidu tabulky dbtable (dbtable_cleanup_every)');
    ok(!exists($dbc->{'http'}->{'dbtable_expire_days'}), 'novy web s databazi: zadny klic uklidu tabulky dbtable (dbtable_expire_days)');
    is_deeply($dbc->{'pwe'}->{'core_services'}, ['DBTable', 'Session'], 'novy web s databazi: sluzby DBTable a Session z enginu');
    is_deeply($dbc->{'pwe'}->{'core_entities'}, ['Session'], 'novy web s databazi: z entit enginu jen Session');
    is($dbc->{'http'}->{'csrf_check'}, 1, 'novy web s databazi: http.csrf_check => 1');
    foreach my $p (qw(mariadb mysql postgres)) {
        my $ver = do("$web{'db'}/conf/$p.dbversion");
        is(ref($ver), 'HASH', "novy web: conf/$p.dbversion je platny Perl hash");
        like($ver->{1} || '', qr/\A\s*CREATE TABLE `?session`? \(/, "novy web: conf/$p.dbversion - krok 1 zaklada tabulku session");
        unlike(join("\n", map { $ver->{$_} } sort keys %{$ver}), qr/dbtable/i, "regrese: novy web zakladal tabulku dbtable, do ktere sluzba DBTable ukladala radek na kazdou session a tabulku ($p)");
        ok(!(grep { ($ver->{$_} =~ tr/;//) > 1 } keys %{$ver}), "novy web: conf/$p.dbversion - kazdy krok je jeden prikaz SQL");
    }

    my %dirs  = (page => 'Pages', service => 'Services', site => 'Sites', entity => 'Entities');
    my $proxy = qr/^(?:sub \w+\s*\{ my \$self = shift; return \$WEB->\w+\(\@_\); \}|# \.\.\. dalsi delegovane metody[^\n]*)\n/m;
    my %seen;
    foreach my $doc (@docs) {
        my $text = slurp("$REPO/$doc");
        while ($text =~ /^<!-- (kostra|kostra-web|vyrez|kompilace): (plain|db) ([^\n]*?) -->\n```\w*\n(.*?)^```$/msg) {
            my ($kind, $w, $spec, $block) = ($1, $2, $3, $4);
            $seen{$kind}++;
            my $label = "$doc ($kind: $w $spec)";
            if ($kind eq 'kostra') {
                my ($type, $name, @o) = split(' ', $spec);
                my ($rc_m, $out_m) = run_tool("$TOOLS/new-module.pl", $type, $web{$w}, $name, @o, '--force');
                is($rc_m, 0, "$label: new-module.pl skoncil 0") or diag($out_m);
                my $file = "$web{$w}/$dirs{$type}/$name/$name.pm";
                my ($gen, $shown) = (slurp($file), $block);
                if ($type eq 'site') { s/$proxy//g foreach ($gen, $shown); }
                ok($gen eq $shown, "$label: kostra v dokumentaci je shodna s vystupem generatoru (sablona PWE/tools/templates/$type.tmpl)")
                    or diag("--- dokumentace\n$shown\n--- generator\n$gen");
                spit($file, $block);    # kompiluje se text z dokumentace (u vzhledu se zkracenym vyctem delegovanych metod)
                my $o = `$^X -I'$web{$w}' -I'$ROOT' -c '$file' 2>&1`;
                like($o, qr/syntax OK/, "$label: kostra z dokumentace se zkompiluje") or diag($o);
                like($block, qr/^=head1 NAME$/m, "$label: kostra ma POD NAME");
                like($block, qr/^# KOMODO-IDE\/KOMODO-EDIT\nsub KOMODO \{\n    return;\n    require Libs::Config;/m, "$label: kostra ma blok KOMODO s telem");
            } elsif ($kind eq 'kostra-web') {
                ok(-f "$web{$w}/$spec" && slurp("$web{$w}/$spec") eq $block, "$label: soubor v dokumentaci je shodny s vystupem new-webapp.pl")
                    or diag("--- dokumentace\n$block\n--- generator\n" . slurp("$web{$w}/$spec"));
                if ($spec =~ /\.pm$/) {
                    my $o = `$^X -I'$web{$w}' -I'$ROOT' -c '$web{$w}/$spec' 2>&1`;
                    like($o, qr/syntax OK/, "$label: modul se zkompiluje") or diag($o);
                }
            } elsif ($kind eq 'vyrez') {
                ok(index(slurp("$web{$w}/$spec"), $block) >= 0, "$label: vyrez v dokumentaci je soucasti souboru z new-webapp.pl") or diag($block);
            } else {
                my $file = "$web{$w}/$spec";
                make_path(dirname($file));
                spit($file, $block);
                my $o = `$^X -I'$web{$w}' -I'$ROOT' -c '$file' 2>&1`;
                like($o, qr/syntax OK/, "$label: blok z dokumentace se zkompiluje") or diag($o);
                unlike($block, qr/Libs::DBI\b/, "$label: blok KOMODO jmenuje Libs::MyDBI");
            }
        }
    }
    cmp_ok($seen{'kostra'} || 0, '>=', 5, 'dokumentace obsahuje kostry stranky, sluzby, entity, vzhledu a odvozeneho vzhledu (docs/04, 07, 08, 09)');
    cmp_ok($seen{'kostra-web'} || 0, '>=', 2, 'dokumentace obsahuje vzhled webu bez databaze a jeho hlavicku z generatoru (docs/07)');
    cmp_ok($seen{'vyrez'} || 0, '>=', 2, 'dokumentace obsahuje rozdily vzhledu webu s databazi (docs/07)');
    cmp_ok($seen{'kompilace'} || 0, '>=', 1, 'AGENTS.md: zkracena kostra stranky se kompiluje');

    # stranka zalozena rucne podle docs/04 (modul + main.html, msg.html a rb soubory z dokumentace) odpovi 200
    my $page = "$web{'plain'}/Pages/mojeStranka";
    (my $pm = slurp("$page/mojeStranka.pm")) =~ s/, \$TASKS\);/);/;
    $pm =~ s/^=head2 B<\[Private\] Service_Tasks.*?^sub Service_Tasks \{.*?^\}\n\n//ms;    # sluzba Tasks v docasnem webu neni
    spit("$page/mojeStranka.pm", $pm);
    my ($res_m, $err_m) = run_cgi($web{'plain'}, query => 'page=mojeStranka&func=default');
    is(parse_response($res_m)->{'status'}, 200, 'stranka podle kostry z docs/04 (bez injektoru neexistujici sluzby) odpovi 200') or diag($err_m);
    like(parse_response($res_m)->{'body'}, qr/<h1>mojeStranka<\/h1>/, 'stranka podle kostry vykresli main.html s textem z rb');
}

remove_tree($base);
done_testing();
