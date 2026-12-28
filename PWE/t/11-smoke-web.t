#!/usr/bin/env perl
# Smoke test: web z generatoru (PWE/tools/new-webapp.pl, bez databaze) spusteny enginem z adresare PWE/ v CGI
# rezimu (dva koreny: pwe.home = adresar webu, pwe.core = <repo>/PWE). Web si z enginu bere stranky podle
# pwe.core_pages; test k nim prida ukazkovou stranku enginu formExamples.
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Path qw(remove_tree make_path);
use lib "$FindBin::Bin/lib";
use lib "$FindBin::Bin/../tools/lib";
use PWE::TestEnv;
use PWE::ToolEnv qw(run_cgi parse_response);

plan skip_all => 'chybi Template / CGI::Fast' unless (eval { require Template; require CGI::Fast; 1 });
PWE::TestEnv::clean_env();

my $ROOT = PWE::TestEnv::root();
my $base = PWE::TestEnv::app() . "ramdisk/webapps11";
remove_tree($base);
make_path($base);
my $app = "$base/smoke.web";

my $gen = `$^X $ROOT/tools/new-webapp.pl smoke.web --dir $app --title "Smoke" --lang CZE,EN 2>&1`;
is($? >> 8, 0, 'new-webapp.pl: web bez databaze') or diag($gen);

# ukazkova stranka enginu se zapina v konfiguraci webu (pwe.core_pages)
{
    open(my $fh, '<', "$app/conf/web.conf") or die $!;
    my $conf = do { local $/; <$fh> };
    close($fh);
    my $n = ($conf =~ s/(core_pages\s*=>\s*\["css", "errorPage", "systemPage")\]/$1, "formExamples"]/);
    is($n, 1, 'conf/web.conf: formExamples pridana do pwe.core_pages');
    open($fh, '>', "$app/conf/web.conf") or die $!;
    print $fh $conf;
    close($fh);
}

ok(!-e "$app/Libs" && !-e "$app/pwe.fcgi" && !-e "$app/templates", 'web nema symlinky na engine ani jeho kopii');
ok(!-e "$app/Pages/errorPage" && !-e "$app/Pages/css", 'sdilene stranky nejsou ve webu (bere je z PWE/)');

my ($out, $err) = run_cgi($app, query => 'page=default&func=default');
my $r = parse_response($out);
is($r->{'status'}, 200, 'default: 200') or diag($err);
like($r->{'headers'}->{'content-type'} || '', qr{^text/html; charset=UTF-8}, 'default: HTML hlavicka');
like($r->{'headers'}->{'set-cookie'} || '', qr/^PWE-SMOKE-WEB=C0[0-9A-F]{32}/, 'default: session cookie');
like($r->{'body'}, qr/<!DOCTYPE html>/, 'default: doctype');
like($r->{'body'}, qr{</html>}, 'default: kompletni HTML');
unlike($err, qr/\[E\]/, 'default: engine nezalogoval chybu') or diag($err);

like($r->{'body'}, qr/assets\/css\/bootstrap-5\.3\.8\/bootstrap\.min\.css/, 'layout nacita Bootstrap 5.3.8 z enginu');
like($r->{'body'}, qr/assets\/javascript\/jquery-4\.0\.0\/jquery-4\.0\.0\.min\.js/, 'layout nacita jQuery 4.0.0 z enginu');
like($r->{'body'}, qr/data-bs-toggle="collapse"/, 'navbar pouziva Bootstrap 5 data-bs-* atributy');
unlike($r->{'body'}, qr/bootstrap-3|jquery-1|glyphicon|navbar-default|btn-default/, 'zadne zbytky Bootstrap 3');

# regrese: ladici vstup PWE/debug.cgi (VS Code debugger + nginx location /debug.cgi). Engine bere request
# jako stranku jen pri shode SCRIPT_FILENAME s nazvem spusteneho skriptu - pwe.fcgi na /debug.cgi vraci 401
# (soubor mimo assets). Podrobne testy vstupu nad fixture app2 jsou v t/20-debug-entry.t.
($out, $err) = run_cgi($app, entry => 'debug.cgi', script => '/debug.cgi', query => 'page=default&func=default');
$r = parse_response($out);
is($r->{'status'}, 200, 'debug.cgi + SCRIPT_FILENAME=/debug.cgi: 200') or diag($err);
like($r->{'body'}, qr/debug\.cgi\?page=/, 'debug.cgi: odkazy na strance vedou zpet na debug.cgi (script_name)');
unlike($r->{'body'}, qr/pwe\.fcgi\?page=/, 'debug.cgi: zadny odkaz na pwe.fcgi');
unlike($err, qr/\[E\]/, 'debug.cgi: engine nezalogoval chybu') or diag($err);
($out) = run_cgi($app, script => '/debug.cgi', query => 'page=default&func=default');
$r = parse_response($out);
is($r->{'status'}, 401, 'pwe.fcgi + SCRIPT_FILENAME=/debug.cgi: 401 (jiny nazev skriptu = soubor mimo assets, stranka se nevola)');
unlike($r->{'body'}, qr/use strict|require \$engine/, 'zdrojovy kod debug.cgi se neserviruje');
($out) = run_cgi($app, entry => 'debug.cgi', script => '/pwe.fcgi', query => 'page=default&func=default');
$r = parse_response($out);
is($r->{'status'}, 401, 'debug.cgi + SCRIPT_FILENAME=/pwe.fcgi: 401');
unlike($r->{'body'}, qr/use strict|Libs::Config->new/, 'zdrojovy kod pwe.fcgi se neserviruje');
($out) = run_cgi($app, entry => 'debug.cgi', script => '/assets/javascript/pwe.js');
is(parse_response($out)->{'status'}, 200, 'debug.cgi: statika enginu se serviruje stejne jako u pwe.fcgi');

($out, $err) = run_cgi($app, query => 'page=formExamples&func=default');
$r = parse_response($out);
is($r->{'status'}, 200, 'formExamples (z PWE/Pages pres pwe.core_pages): 200') or diag($err);
like($r->{'body'}, qr/<form/i, 'formExamples: obsahuje formular');
unlike($err, qr/\[E\]/, 'formExamples: engine nezalogoval chybu') or diag($err);

($out) = run_cgi($app, query => 'page=ajaxExamples&func=default');
is(parse_response($out)->{'status'}, 404, 'stranka enginu, ktera neni v pwe.core_pages (ajaxExamples) -> 404');

($out) = run_cgi($app, script => '/assets/css/bootstrap-5.3.8/bootstrap.min.css');
$r = parse_response($out);
is($r->{'status'}, 200, 'bootstrap.min.css servirovan z enginu');
like($r->{'headers'}->{'content-type'} || '', qr{text/css}, 'bootstrap css: text/css');
like($r->{'body'}, qr/Bootstrap  v5\.3\.8/, 'obsah Bootstrap 5.3.8');

($out) = run_cgi($app, script => '/assets/javascript/jquery-4.0.0/jquery-4.0.0.min.js');
like(parse_response($out)->{'body'}, qr/jQuery v4\.0\.0/, 'jQuery 4.0.0 servirovan z enginu');

($out) = run_cgi($app, query => 'page=neexistujici&func=default');
is(parse_response($out)->{'status'}, 404, 'neznama stranka: 404');

($out) = run_cgi($app, query => 'page=css&func=default');
like(parse_response($out)->{'headers'}->{'content-type'} || '', qr{^text/css}, 'css (z PWE/Pages): text/css hlavicka');

($out) = run_cgi($app, script => '/static/css/site.css');
$r = parse_response($out);
is($r->{'status'}, 200, 'vlastni static/css/site.css webu');
like($r->{'headers'}->{'content-type'} || '', qr{text/css}, 'site.css: text/css');

($out) = run_cgi($app, script => '/assets/javascript/pwe.js');
$r = parse_response($out);
is($r->{'status'}, 200, 'pwe.js z enginu -> 200');

($out) = run_cgi($app, script => '/templates/LayoutHeader.html');
is(parse_response($out)->{'status'}, 401, 'templates/ enginu nejsou v assets_dir -> 401');

($out) = run_cgi($app, script => '/conf/web.conf');
isnt(parse_response($out)->{'status'}, 200, 'konfigurace webu se neserviruje');

remove_tree($base);
done_testing();
