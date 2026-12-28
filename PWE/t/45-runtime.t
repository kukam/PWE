#!/usr/bin/env perl
# Beh enginu (verze 3.2.0):
#   A. Libs::Config: seznam a soubor s tajemstvim z promenne prostredi, getList, getBool, requireValue,
#      povinne klice (pwe.require_conf)
#   B. start enginu s konfiguraci z prostredi (CGI)
#   C. rezim udrzby (pwe.maintenance, soubor priznaku, povolene adresy, Retry-After)
#   D. akce jen z prikazove radky (atribut cli) a spusteni s --cli (telo na vystup, navratovy kod)
#   E. limit doby akce (pwe.request_timeout, atribut timeout)
#   F. skutecny FastCGI server: udrzba bez restartu, akce cli pres server, request po vyprseni limitu
#   G. cena requestu: engine neimportuje funkce CGI.pm (CGI::Fast by seznam importu rozepisoval pri kazdem requestu)
use strict;
use warnings;

use Test::More;
use FindBin;
use File::Temp qw(tempdir);
use File::Path ();
use Time::HiRes ();
use POSIX       ();
use lib "$FindBin::Bin/lib";
use lib "$FindBin::Bin/../tools/lib";
use PWE::TestEnv;
use PWE::TestWeb;

plan skip_all => 'chybi Template / CGI::Fast (spust v kontejneru: make test)' unless (eval { require Template; require CGI::Fast; require PWE::ToolEnv; 1 });
PWE::ToolEnv->import(qw(run_cgi parse_response));

my $ROOT = PWE::TestEnv::root();
my $TMP  = tempdir('pwe-t45-XXXXXX', TMPDIR => 1, CLEANUP => 1);

sub slurp { return PWE::TestWeb::slurp(@_); }

my $PAGE = <<'PAGE';
package Pages::rt::rt;

use strict;
use Time::HiRes ();

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

sub new {
    my ($class, $self, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI = $dbi; $LOG = $log; $CONF = $conf; $USER = $user;
    $WEB = $web; $VALIDATE = $validate; $ENTITIES = $entities;

    $self->{'func'}->{$_} = [] foreach (qw(default conf cronjob cronslow cronkeep slow slowok limited swallow partial dies latedies latecode teapot go api badattr));

    $self->{'cli'}->{'cronjob'}     = 1;
    $self->{'cli'}->{'cronslow'}    = 1;
    $self->{'cli'}->{'cronkeep'}    = 1;
    $self->{'timeout'}->{'slowok'}  = 0;
    $self->{'timeout'}->{'limited'} = 1;
    $self->{'timeout'}->{'badattr'} = 'abc';
    $self->{'json'}->{'api'}        = 1;

    bless $self, $class;
    return $self;
}

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
}

sub busy {
    my ($seconds) = @_;
    my $end = Time::HiRes::time() + $seconds;
    while (Time::HiRes::time() < $end) { select(undef, undef, undef, 0.02); }
    return;
}

sub out { my ($text) = @_; $WEB->printHttpHeader('type' => 'plain'); print $text; return; }

sub default  { return out("FUNC default"); }
sub conf     { return out("key=" . $CONF->getValue('web', 'api_key', '') . "|list=" . join(';', @{$CONF->getList('web', 'list')})); }
sub cronjob  { return out("CRON x=" . $USER->getParam('x', 0, '') . " y=" . $USER->getParam('y', 0, '')); }
sub cronslow { busy(2); return out("CRON SLOW DONE"); }
sub cronkeep { $USER->setOpts('v', 'keep'); return out("KEEP " . $USER->getOpts('keep', undef, '')); }
sub slow     { busy(20); return out("SLOW DONE"); }
sub slowok   { busy(2); return out("SLOWOK DONE"); }
sub limited  { busy(20); return out("LIMITED DONE"); }
sub badattr  { return out("BADATTR DONE"); }
sub swallow  { eval { busy(2.5); 1 }; busy(20); return out("SWALLOW DONE"); }
sub partial  { $WEB->printHttpHeader('type' => 'plain'); print "PART1\n"; busy(20); print "PART2\n"; return; }
sub dies     { die "boom\n"; }
sub latedies { $WEB->printHttpHeader('type' => 'plain'); print "PART\n"; die "pozde\n"; }
sub latecode { $WEB->printHttpHeader('type' => 'plain'); print "PART\n"; return 422; }
sub teapot   { $WEB->printJson({'error' => 'nejde'}, 'status' => 422); return; }
sub go       { $WEB->redirect($WEB->url('page' => 'rt', 'func' => 'default')); return; }
sub api      { $WEB->printJson({'ok' => 1}); return; }

1;
PAGE

my $WEB = PWE::TestWeb::create(
    "$TMP/web",
    name => 'T45',
    conf => {
        pwe => {default_page => 'rt', session_strict => 0, maintenance => 0, maintenance_file => "ramdisk/maintenance", maintenance_retry => 300, maintenance_allow => [], request_timeout => 0, require_conf => []},
        http => {detect_language => 0},
        web  => {api_key => '', list => ['a', 'b'], hash => {'a' => 1}},
    },
    files => {'Pages/rt/rt.pm' => $PAGE, PWE::TestWeb::rb('rt'), 'static/a.txt' => "STATIC\n"},
);
my $FLAG = "${WEB}ramdisk/maintenance";

sub cgi {
    my (%o) = @_;
    my $start = Time::HiRes::time();
    my ($out, $err) = run_cgi($WEB, core => $ROOT, loglevel => 3, %o);
    return {%{parse_response($out)}, raw => $out, log => $err, time => Time::HiRes::time() - $start};
}
sub opts_files { my @f = grep { -f $_ } glob("${WEB}ramdisk/opts/*/*"); return scalar(@f); }

# =====================================================================================================
# A. Libs::Config
# =====================================================================================================
require_ok('Libs::Config') or BAIL_OUT('Libs::Config nejde nacist');
{
    my $CW = PWE::TestWeb::create(
        "$TMP/cw",
        name  => 'T45C',
        conf  => {web => {list => ['a', 'b'], hash => {'a' => 1}, secret => '', name => 'x', 'up_FILE' => 'orig', zero => 0, nic => undef}, pwe => {require_conf => []}},
        files => {'conf/database.conf' => "{ 'db1' => { 'driver' => 'none', 'password' => '', 'hosts' => ['h1'] } };\n"},
    );
    my $conf = sub {
        my (%env) = @_;
        local %ENV = ('PATH' => ($ENV{'PATH'} || '/usr/bin:/bin'), 'PWE_CONF_pwe_home' => $CW, 'PWE_CONF_pwe_core' => "$ROOT/", %env);
        my $c = eval { Libs::Config->new("$ROOT/", 'pwe.fcgi', 'conf/web.conf', 'conf/database.conf') };
        return ($c || $@);
    };
    my $secret = sub { my ($text, $name) = @_; return PWE::TestWeb::put("$TMP/" . ($name || 'secret'), $text); };

    my $c = $conf->();
    isa_ok($c, 'Libs::Config', 'konfigurace bez prepisu');
    is_deeply($c->getValue('web', 'list'), ['a', 'b'], 'zaklad: pole z conf/web.conf');
    is_deeply($c->envNotes(), [], 'zaklad: zadne poznamky k prostredi');

    # seznam z promenne
    is_deeply($conf->('PWE_CONF_web_list' => ' x , y,,z ')->getValue('web', 'list'), ['x', 'y', 'z'], 'klic s polem: promenna se rozdeli carkami, bez mezer a prazdnych polozek');
    is_deeply($conf->('PWE_CONF_web_list' => 'jedna')->getValue('web', 'list'),      ['jedna'],       'klic s polem: jedna hodnota = pole o jedne polozce');
    is_deeply($conf->('PWE_CONF_web_list' => '')->getValue('web', 'list', 'DEF'),    [],              'klic s polem: prazdna promenna = prazdne pole');
    is($conf->('PWE_CONF_web_name' => 'a,b')->getValue('web', 'name'), 'a,b', 'klic s retezcem zustava retezcem i s carkou');
    is($conf->('PWE_CONF_web_zero' => '5')->getValue('web', 'zero'), '5', 'klic s cislem se prepise');
    is($conf->('PWE_CONF_web_nic' => 'v')->getValue('web', 'nic'), 'v', 'klic s hodnotou undef se prepise');
    is($conf->('PWE_CONF_web_neni' => 'v')->getValue('web', 'neni', 'DEF'), 'DEF', 'klic, ktery v konfiguraci neni, se nezalozi');
    is_deeply($conf->('PWE_CONF_dbi_db1_hosts' => 'h2, h3')->getValue('dbi', 'db1')->{'hosts'}, ['h2', 'h3'], 'dbi: klic s polem');
    is($conf->('PWE_CONF_dbi_db1_password' => 'pw')->getValue('dbi', 'db1')->{'password'}, 'pw', 'dbi: klic s retezcem');
    ok(!exists($conf->('PWE_CONF_dbi_db9_password' => 'pw')->getValue('dbi')->{'db9'}), 'dbi: neznama databaze se nezalozi');

    # klic s hashem
    $c = $conf->('PWE_CONF_web_hash' => 'retezec');
    is_deeply($c->getValue('web', 'hash'), {'a' => 1}, 'klic s hashem promenna neprepise');
    is(scalar(@{$c->envNotes()}), 1, '... a engine o tom vi (envNotes)');
    like($c->envNotes()->[0], qr/\APWE_CONF_web_hash: /, '... poznamka jmenuje promennou');
    unlike($c->envNotes()->[0], qr/retezec/, '... a neobsahuje jeji hodnotu');
    is_deeply($conf->()->envNotes(), [], 'poznamky patri vzdy posledni nactene konfiguraci');

    # promenna _FILE
    my $file = $secret->("s3cret\n", 'staly');
    is($conf->('PWE_CONF_web_secret_FILE' => $file)->getValue('web', 'secret'), 's3cret', '_FILE: hodnota je obsah souboru bez koncoveho radku');
    is($conf->('PWE_CONF_web_secret_FILE' => $secret->("s3cret\r\n"))->getValue('web', 'secret'), 's3cret', '_FILE: konec radku CRLF');
    is($conf->('PWE_CONF_web_secret_FILE' => $secret->("a\nb\n\n"))->getValue('web', 'secret'), "a\nb\n", '_FILE: odstrani se jen jeden koncovy radek');
    is($conf->('PWE_CONF_web_secret_FILE' => $secret->(" mezery \n"))->getValue('web', 'secret'), ' mezery ', '_FILE: mezery v hodnote zustavaji');
    is($conf->('PWE_CONF_web_secret_FILE' => $secret->(''))->getValue('web', 'secret', 'DEF'), '', '_FILE: prazdny soubor = prazdna hodnota');
    is($conf->('PWE_CONF_web_secret_FILE' => $file, 'PWE_CONF_web_secret' => 'primo')->getValue('web', 'secret'), 'primo', '_FILE a promenna bez pripony: plati promenna bez pripony');
    is_deeply($conf->('PWE_CONF_web_list_FILE' => $secret->("p, q\n"))->getValue('web', 'list'), ['p', 'q'], '_FILE: klic s polem se rozdeli carkami');
    is($conf->('PWE_CONF_dbi_db1_password_FILE' => $file)->getValue('dbi', 'db1')->{'password'}, 's3cret', '_FILE: heslo databaze');
    is($conf->('PWE_CONF_web_up_FILE' => 'primo')->getValue('web', 'up_FILE'), 'primo', '_FILE: klic, ktery se tak opravdu jmenuje, je obycejny prepis');
    isa_ok($conf->('PWE_CONF_web_neni_FILE' => "$TMP/neexistuje"), 'Libs::Config', '_FILE: promenna pro klic, ktery neni, se ignoruje (soubor se necte)');
    $c = $conf->('PWE_CONF_web_hash_FILE' => "$TMP/neexistuje");
    isa_ok($c, 'Libs::Config', '_FILE: klic s hashem se neprepise a soubor se necte');
    is(scalar(@{$c->envNotes()}), 1, '... s poznamkou');

    my $err = $conf->('PWE_CONF_web_secret_FILE' => "$TMP/neexistuje");
    ok(!ref($err), '_FILE: chybejici soubor ukonci start') and like($err, qr{\APWE_CONF_web_secret_FILE: soubor \Q$TMP\E/neexistuje nejde cist: }, '... chyba jmenuje promennou a soubor');
    $err = $conf->('PWE_CONF_web_secret_FILE' => '');
    ok(!ref($err), '_FILE: prazdna cesta ukonci start') and like($err, qr/\APWE_CONF_web_secret_FILE: cesta k souboru je prazdna/, '... s duvodem');
    $err = $conf->('PWE_CONF_web_secret_FILE' => $secret->('x' x 70000, 'velky'));
    ok(!ref($err), '_FILE: soubor nad 64 kB ukonci start') and like($err, qr/vetsi nez 64 kB/, '... s duvodem');
    unlike($err, qr/xxxx/, '... chyba neobsahuje obsah souboru');
    $err = $conf->('PWE_CONF_web_secret_FILE' => $TMP);
    ok(!ref($err), '_FILE: adresar misto souboru ukonci start');
    is(length($conf->('PWE_CONF_web_secret_FILE' => $secret->('y' x 65536, 'presne'))->getValue('web', 'secret')), 65536, '_FILE: presne 64 kB projde');

    # getList, getBool
    $c = $conf->('PWE_CONF_web_name' => ' a , b,, c ', 'PWE_CONF_web_secret' => 'TRUE', 'PWE_CONF_web_zero' => 'off');
    is_deeply($c->getList('web', 'list'), ['a', 'b'], 'getList: pole');
    is_deeply($c->getList('web', 'name'), ['a', 'b', 'c'], 'getList: retezec s carkami');
    is_deeply($c->getList('web', 'neni'), [], 'getList: chybejici klic = prazdne pole');
    is_deeply($c->getList('web', 'neni', ['d']), ['d'], 'getList: vychozi hodnota');
    is_deeply($c->getList('web', 'hash'), [], 'getList: hash = prazdne pole');
    is_deeply($c->getList('web', 'nic'), [], 'getList: undef = prazdne pole');
    is($c->getBool('web', 'secret'), 1, 'getBool: TRUE');
    is($c->getBool('web', 'zero'), 0, 'getBool: off');
    is($c->getBool('web', 'name'), 0, 'getBool: jiny text je 0');
    is($c->getBool('web', 'neni'), 0, 'getBool: chybejici klic je 0');
    is($c->getBool('web', 'neni', 1), 1, 'getBool: vychozi hodnota');
    foreach my $on ('1', 'true', 'Yes', 'ON', ' on ') { is($conf->('PWE_CONF_web_name' => $on)->getBool('web', 'name'), 1, "getBool: '$on' zapina"); }
    foreach my $off ('0', '', 'false', 'no', '2', 'enabled') { is($conf->('PWE_CONF_web_name' => $off)->getBool('web', 'name', 1), 0, "getBool: '$off' nezapina"); }

    # requireValue
    $c = $conf->();
    is($c->requireValue('web', 'name'), 'x', 'requireValue: nastaveny klic vraci hodnotu');
    is($c->requireValue('web', 'zero'), 0, 'requireValue: 0 je hodnota');
    is_deeply($c->requireValue('web', 'list'), ['a', 'b'], 'requireValue: neprazdne pole');
    is_deeply($c->requireValue('web', 'hash'), {'a' => 1}, 'requireValue: hash');
    foreach my $key ('secret', 'nic', 'neni') {
        ok(!eval { $c->requireValue('web', $key); 1 }, "requireValue: klic '$key' bez hodnoty konci vyjimkou");
        like($@, qr/povinny klic web\.$key neni nastaven .*PWE_CONF_web_$key\)/, '... se jmenem klice a promenne');
    }
    ok(!eval { $conf->('PWE_CONF_web_list' => '')->requireValue('web', 'list'); 1 }, 'requireValue: prazdne pole konci vyjimkou');

    # pwe.require_conf
    is($conf->()->checkRequired(), undef, 'checkRequired: bez pwe.require_conf nic nechybi');
    is($conf->('PWE_CONF_pwe_require_conf' => 'web.name, web.zero, web.list, dbi.db1.driver')->checkRequired(), undef, 'checkRequired: vsechny klice maji hodnotu');
    my $msg = $conf->('PWE_CONF_pwe_require_conf' => 'web.name, web.secret, dbi.db1.password, web.neni, bezsekce, dbi.db9.password')->checkRequired();
    like($msg, qr/chybi povinne klice \(pwe\.require_conf\): web\.secret, dbi\.db1\.password, web\.neni, bezsekce, dbi\.db9\.password /, 'checkRequired: seznam chybejicich klicu');
    like($msg, qr/PWE_CONF_web_secret, PWE_CONF_dbi_db1_password, /, '... a promennych, kterymi je jde nastavit');
    unlike($msg, qr/web\.name/, '... nastaveny klic v seznamu neni');
    $msg = $conf->('PWE_CONF_pwe_require_conf' => 'web.secret, dbi.db1.password', 'PWE_CONF_web_secret_FILE' => $file, 'PWE_CONF_dbi_db1_password' => 'tajneheslo')->checkRequired();
    is($msg, undef, 'checkRequired: klice doplnene z prostredi (i ze souboru)');
    $msg = $conf->('PWE_CONF_pwe_require_conf' => 'web.secret, web.name', 'PWE_CONF_web_name' => 'tajnahodnota')->checkRequired();
    unlike($msg, qr/tajnahodnota/, 'checkRequired: hodnoty se nevypisuji');
}

# =====================================================================================================
# B. start enginu
# =====================================================================================================
{
    my $x = cgi(query => 'page=rt&func=conf');
    is($x->{'body'}, 'key=|list=a;b', 'CGI: konfigurace bez prepisu');

    $x = cgi(query => 'page=rt&func=conf', env => {PWE_CONF_web_list => 'x, y', PWE_CONF_web_api_key => 'k1'});
    is($x->{'body'}, 'key=k1|list=x;y', 'CGI: seznam a hodnota z promennych prostredi');

    my $file = PWE::TestWeb::put("$TMP/api.key", "zesouboru\n");
    $x = cgi(query => 'page=rt&func=conf', env => {PWE_CONF_web_api_key_FILE => $file});
    is($x->{'body'}, 'key=zesouboru|list=a;b', 'CGI: tajemstvi ze souboru (_FILE)');
    unlike($x->{'log'}, qr/zesouboru/, '... hodnota neni v logu');

    $x = cgi(query => 'page=rt&func=conf', env => {PWE_CONF_web_api_key_FILE => "$TMP/neni.key"});
    unlike($x->{'raw'}, qr/key=/, 'CGI: chybejici soubor s tajemstvim = engine nenastartuje');
    like($x->{'log'}, qr/PWE_CONF_web_api_key_FILE: soubor .* nejde cist/, '... s chybou na chybovem vystupu');

    $x = cgi(query => 'page=rt&func=conf', env => {PWE_CONF_web_hash => 'zzz'});
    is($x->{'status'}, 200, 'CGI: promenna pro klic s hashem start nezastavi');
    like($x->{'log'}, qr/\[W\][^\n]*Konfigurace z prostredi: PWE_CONF_web_hash: /, '... ale je v logu jako varovani');

    $x = cgi(query => 'page=rt&func=conf', env => {PWE_CONF_pwe_require_conf => 'web.api_key, web.list'});
    unlike($x->{'raw'}, qr/key=/, 'CGI: chybejici povinny klic = engine nenastartuje');
    like($x->{'log'}, qr/\[E\][^\n]*chybi povinne klice \(pwe\.require_conf\): web\.api_key /, '... s chybou v logu');
    like($x->{'log'}, qr/PWE_CONF_web_api_key/, '... a s nazvem promenne');

    $x = cgi(query => 'page=rt&func=conf', env => {PWE_CONF_pwe_require_conf => 'web.api_key, web.list', PWE_CONF_web_api_key => 'k2'});
    is($x->{'body'}, 'key=k2|list=a;b', 'CGI: s doplnenym povinnym klicem engine nastartuje');
}

# =====================================================================================================
# C. rezim udrzby
# =====================================================================================================
{
    unlink($FLAG);
    my $x = cgi(query => 'page=rt&func=default');
    is($x->{'body'}, 'FUNC default', 'udrzba: bez priznaku bezny provoz');

    my $before = opts_files();
    PWE::TestWeb::put($FLAG, '');
    $x = cgi(query => 'page=rt&func=default');
    is($x->{'status'}, 503, 'udrzba: soubor priznaku = 503');
    is($x->{'headers'}->{'retry-after'}, 300, '... hlavicka Retry-After z pwe.maintenance_retry');
    like($x->{'body'}, qr{<h1[^>]*>Prob\xc3\xadh\xc3\xa1 \xc3\xbadr\xc5\xbeba</h1>}, '... sablona templates/Maintenance.html ve vychozim jazyce');
    like($x->{'body'}, qr/za 5 min/, '... s odhadem v minutach');
    like($x->{'body'}, qr{<title>Prob\xc3\xadh\xc3\xa1 \xc3\xbadr\xc5\xbeba \xe2\x80\x93 PWE T45</title>}, '... a nazvem webu');
    unlike($x->{'raw'}, qr/^Set-Cookie:/mi, '... bez cookie session');
    like($x->{'headers'}->{'content-type'}, qr{\Atext/html}, '... typ text/html');
    like($x->{'raw'}, qr/^Cache-Control:[^\n]*no-store/mi, '... odpoved se neuklada do cache');
    is(opts_files(), $before, '... nezaklada session');
    like($x->{'log'}, qr/Page printed : [^\n]*result:'503, Maintenance'/, '... radek v logu');
    unlike($x->{'log'}, qr/\[E\]/, '... bez chyby v logu');
    unlike($x->{'body'}, qr/FUNC default/, '... akce se nezavolala');

    $x = cgi(query => 'page=neexistuje&func=x');
    is($x->{'status'}, 503, 'udrzba: i neexistujici stranka odpovi 503');
    $x = cgi(post => 'page=rt&func=default');
    is($x->{'status'}, 503, 'udrzba: POST odpovi 503');
    $x = cgi(query => 'page=rt&func=default', method => 'HEAD');
    is($x->{'status'}, 503, 'udrzba: HEAD odpovi 503');
    is($x->{'body'}, '', '... bez tela');
    is($x->{'headers'}->{'retry-after'}, 300, '... s hlavickou Retry-After');

    # Retry-After ze souboru a z konfigurace
    PWE::TestWeb::put($FLAG, "900\n");
    $x = cgi(query => 'page=rt&func=default');
    is($x->{'headers'}->{'retry-after'}, 900, 'udrzba: pocet sekund v souboru priznaku');
    like($x->{'body'}, qr/za 15 min/, '... i ve strance');
    PWE::TestWeb::put($FLAG, "brzy <script>\n");
    $x = cgi(query => 'page=rt&func=default');
    is($x->{'headers'}->{'retry-after'}, 300, 'udrzba: jiny obsah souboru se ignoruje');
    unlike($x->{'raw'}, qr/<script>/, '... a nikam se nevypise');
    PWE::TestWeb::put($FLAG, '');
    $x = cgi(query => 'page=rt&func=default', env => {PWE_CONF_pwe_maintenance_retry => 90});
    is($x->{'headers'}->{'retry-after'}, 90, 'udrzba: pwe.maintenance_retry');
    like($x->{'body'}, qr/za 2 min/, '... zaokrouhleno na minuty nahoru');
    $x = cgi(query => 'page=rt&func=default', env => {PWE_CONF_pwe_maintenance_retry => 'abc'});
    is($x->{'headers'}->{'retry-after'}, 300, 'udrzba: neplatne pwe.maintenance_retry = 300');

    # co bezi dal
    $x = cgi(script => '/healthz');
    is($x->{'status'}, 200, 'udrzba: health endpoint odpovida 200');
    is($x->{'body'}, "ok\n", '... "ok"');
    $x = cgi(script => '/static/a.txt');
    is($x->{'status'}, 200, 'udrzba: staticky soubor se vydava dal');
    is($x->{'body'}, "STATIC\n", '... s obsahem');
    unlike($x->{'raw'}, qr/^Set-Cookie:/mi, '... bez session');
    $x = cgi(script => '/static/neni.txt');
    is($x->{'status'}, 404, 'udrzba: chybejici staticky soubor je 404');
    unlike($x->{'raw'}, qr/^Set-Cookie:/mi, '... bez session');
    is(opts_files(), $before, 'udrzba: zadny z requestu nezalozil session');

    # akce s atributem json
    $x = cgi(query => 'page=rt&func=api');
    is($x->{'status'}, 503, 'udrzba: akce json odpovi 503');
    like($x->{'headers'}->{'content-type'}, qr{\Aapplication/json}, '... ve formatu JSON');
    is($x->{'body'}, '{"error":{"message":"Service Unavailable","reason":"maintenance","retry_after":300,"status":503}}', '... s duvodem a dobou');
    is($x->{'headers'}->{'retry-after'}, 300, '... a hlavickou Retry-After');

    # jazyk
    $x = cgi(query => 'page=rt&func=default', env => {HTTP_ACCEPT_LANGUAGE => 'en'});
    like($x->{'body'}, qr/Prob\xc3\xadh\xc3\xa1/, 'udrzba: bez http.detect_language vychozi jazyk');
    $x = cgi(query => 'page=rt&func=default', env => {HTTP_ACCEPT_LANGUAGE => 'en', PWE_CONF_http_detect_language => 1});
    like($x->{'body'}, qr{<h1[^>]*>Maintenance</h1>}, 'udrzba: s http.detect_language jazyk podle prohlizece');
    like($x->{'body'}, qr/<html lang="en">/, '... i v atributu lang');

    # povolene adresy
    my %allow = (PWE_CONF_pwe_maintenance_allow => '10.0.0.0/8, 203.0.113.5, nesmysl, 2001:db8::/32, 999.1.1.1/8, 192.168.1.0/33');
    my %case  = (
        '10.1.2.3'          => 200,
        '10.255.255.255'    => 200,
        '11.0.0.1'          => 503,
        '203.0.113.5'       => 200,
        '203.0.113.6'       => 503,
        '::ffff:10.1.2.3'   => 200,
        '2001:db8::1'       => 200,
        '2001:db8:ffff::1'  => 200,
        '2001:db9::1'       => 503,
        '192.168.1.5'       => 503,
        '127.0.0.1'         => 503,
        'neni adresa'       => 503,
        ''                  => 503,
    );
    foreach my $ip (sort keys %case) {
        $x = cgi(query => 'page=rt&func=default', env => {%allow, REMOTE_ADDR => $ip});
        is($x->{'status'}, $case{$ip}, "udrzba: povolene adresy - '$ip' -> $case{$ip}");
    }
    $x = cgi(query => 'page=rt&func=default', env => {%allow, REMOTE_ADDR => '10.1.2.3'});
    is($x->{'body'}, 'FUNC default', 'udrzba: povolena adresa vidi web normalne');
    $x = cgi(query => 'page=rt&func=default', env => {PWE_CONF_pwe_maintenance_allow => '0.0.0.0/0', REMOTE_ADDR => '198.51.100.7'});
    is($x->{'status'}, 200, 'udrzba: sit /0 povoli vsechny adresy IPv4');
    $x = cgi(query => 'page=rt&func=default', env => {PWE_CONF_pwe_maintenance_allow => '0.0.0.0/0', REMOTE_ADDR => '2001:db8::1'});
    is($x->{'status'}, 503, '... ale ne IPv6');
    $x = cgi(query => 'page=rt&func=default', env => {%allow, REMOTE_ADDR => '11.0.0.1', HTTP_X_FORWARDED_FOR => '10.1.2.3'});
    is($x->{'status'}, 503, 'udrzba: hlavicka X-Forwarded-For o vyjimce nerozhoduje');

    # vlastni sablona webu
    PWE::TestWeb::put("${WEB}templates/Maintenance.html", "VLASTNI UDRZBA [% retry_after | html %]/[% retry_minutes | html %]\n");
    $x = cgi(query => 'page=rt&func=default');
    like($x->{'body'}, qr{\AVLASTNI UDRZBA 300/5}, 'udrzba: web prepise sablonu vlastnim souborem');
    File::Path::remove_tree("${WEB}ramdisk/templates");    # prelozena sablona ze stejne sekundy by zustala v cache
    PWE::TestWeb::put("${WEB}templates/Maintenance.html", "[%# nic %]");
    $x = cgi(query => 'page=rt&func=default');
    is($x->{'status'}, 503, 'udrzba: prazdna sablona = nouzova textova odpoved 503');
    is($x->{'body'}, "Service Unavailable\n", '... s textem');
    is($x->{'headers'}->{'retry-after'}, 300, '... a hlavickou Retry-After');
    unlink("${WEB}templates/Maintenance.html");
    File::Path::remove_tree("${WEB}ramdisk/templates");

    # vypnuty soubor priznaku, absolutni cesta, pwe.maintenance
    $x = cgi(query => 'page=rt&func=default', env => {PWE_CONF_pwe_maintenance_file => ''});
    is($x->{'status'}, 200, 'udrzba: prazdne pwe.maintenance_file soubor priznaku vypina');
    unlink($FLAG);
    my $abs = PWE::TestWeb::put("$TMP/spolecny/udrzba", "60\n");
    $x = cgi(query => 'page=rt&func=default', env => {PWE_CONF_pwe_maintenance_file => $abs});
    is($x->{'status'}, 503, 'udrzba: soubor priznaku s absolutni cestou');
    is($x->{'headers'}->{'retry-after'}, 60, '... s poctem sekund');
    $x = cgi(query => 'page=rt&func=default', env => {PWE_CONF_pwe_maintenance_file => "$TMP/spolecny"});
    is($x->{'status'}, 503, 'udrzba: i adresar na miste priznaku znamena udrzbu');
    $x = cgi(query => 'page=rt&func=default');
    is($x->{'status'}, 200, 'udrzba: bez souboru zase bezny provoz');

    foreach my $on ('1', 'true', 'on') {
        $x = cgi(query => 'page=rt&func=default', env => {PWE_CONF_pwe_maintenance => $on});
        is($x->{'status'}, 503, "udrzba: PWE_CONF_pwe_maintenance=$on zapina");
    }
    foreach my $off ('0', 'false', 'off', '') {
        $x = cgi(query => 'page=rt&func=default', env => {PWE_CONF_pwe_maintenance => $off});
        is($x->{'status'}, 200, "udrzba: PWE_CONF_pwe_maintenance='$off' nezapina");
    }
    $x = cgi(query => 'page=rt&func=default', env => {PWE_CONF_pwe_maintenance => 1, PWE_CONF_pwe_maintenance_allow => '127.0.0.1'});
    is($x->{'status'}, 200, 'udrzba: povolena adresa plati i pro pwe.maintenance');
}

# =====================================================================================================
# D. akce jen z prikazove radky
# =====================================================================================================
my $HOME = $WEB;
$HOME =~ s{/+\z}{};

# Spusti engine s argumenty (perl pwe.fcgi @args) v prostredi bez webserveru.
sub run_cli {
    my ($args, %o) = @_;

    my %env = (
        'PATH'                  => ($ENV{'PATH'} || '/usr/bin:/bin'),
        'PERL5LIB'              => "$HOME:$ROOT",
        'PWE_CONF_pwe_home'     => "$HOME/",
        'PWE_CONF_pwe_core'     => "$ROOT/",
        'PWE_CONF_log_loglevel' => 3,
        'PWE_CONF_log_logout'   => 'STDERR',
        %{$o{'env'} || {}},
    );
    my ($outf, $errf) = ("$TMP/cli.out", "$TMP/cli.err");
    my $start = Time::HiRes::time();
    my $pid   = fork();
    die "fork: $!" unless (defined($pid));
    if (!$pid) {
        chdir($HOME) or POSIX::_exit(126);
        %ENV = %env;
        open(STDIN,  '<', '/dev/null');
        open(STDOUT, '>', $outf);
        open(STDERR, '>', $errf);
        exec($^X, "$ROOT/pwe.fcgi", @{$args}) or POSIX::_exit(127);
    }
    my $killed = 0;
    local $SIG{ALRM} = sub { $killed = 1; kill('KILL', $pid); };
    alarm(90);
    waitpid($pid, 0);
    my $status = $?;
    alarm(0);
    return {out => slurp($outf), err => slurp($errf), code => ($killed ? -1 : $status >> 8), time => Time::HiRes::time() - $start};
}

{
    my @WEBSERVER = qw(GATEWAY_INTERFACE SERVER_SOFTWARE SERVER_PROTOCOL SERVER_PORT REMOTE_PORT);

    my $x = cgi(query => 'page=rt&func=cronjob&x=1');
    is($x->{'status'}, 200, 'cli: akce s atributem cli jde zavolat z prikazove radky');
    is($x->{'body'}, 'CRON x=1 y=', '... a probehne');

    my %value = (GATEWAY_INTERFACE => 'CGI/1.1', SERVER_SOFTWARE => 'nginx/1.27', SERVER_PROTOCOL => 'HTTP/1.1', SERVER_PORT => 443, REMOTE_PORT => 51234);
    foreach my $name (@WEBSERVER) {
        $x = cgi(query => 'page=rt&func=cronjob&x=1', env => {$name => $value{$name}});
        is($x->{'status'}, 404, "cli: request s promennou webserveru $name -> 404");
        unlike($x->{'raw'}, qr/CRON/, '... akce se nezavolala');
    }
    like($x->{'log'}, qr/Akce jen pro prikazovou radku volana pres webserver page:rt, func:cronjob -> 404/, 'cli: odmitnuti je v logu');
    $x = cgi(query => 'page=rt&func=cronjob', env => {GATEWAY_INTERFACE => ''});
    is($x->{'status'}, 404, 'cli: i prazdna promenna webserveru znamena webserver');
    $x = cgi(query => 'page=rt&func=default', env => {%value});
    is($x->{'body'}, 'FUNC default', 'cli: akce bez atributu funguje pres webserver dal');
    $x = cgi(post => 'page=rt&func=cronjob&x=2', env => {%value});
    is($x->{'status'}, 404, 'cli: POST pres webserver take 404');

    # --cli: telo na vystup, navratovy kod podle stavu
    my $r = run_cli(['--cli', 'page=rt', 'func=cronjob', 'x=a b&c=d%20+e', "y=\xc5\xbelu\xc5\xa5=1"]);
    is($r->{'code'}, 0, '--cli: uspesna akce konci kodem 0') or diag($r->{'err'});
    is($r->{'out'}, "CRON x=a b&c=d%20+e y=\xc5\xbelu\xc5\xa5=1", '--cli: na vystupu je jen telo a hodnoty argumentu se berou doslova');
    unlike($r->{'out'}, qr/Content-Type|Status:/i, '--cli: hlavicky odpovedi se nevypisuji');
    like($r->{'err'}, qr/Page printed : [^\n]*page:rt func:cronjob result:'200, OK'/, '--cli: request je v logu');
    unlike($r->{'err'}, qr/odpoved \d{3}/, '--cli: pri uspechu zadna hlaska o stavu');

    $r = run_cli(['--cli']);
    is($r->{'code'}, 0, '--cli bez parametru: vychozi stranka, kod 0');
    is($r->{'out'}, 'FUNC default', '... s telem');

    $r = run_cli(['--cli', 'page=rt', 'func=go']);
    is($r->{'code'}, 0, '--cli: presmerovani konci kodem 0');
    is($r->{'out'}, '', '... bez tela');

    $r = run_cli(['--cli', 'page=neni', 'func=x']);
    is($r->{'code'}, 4, '--cli: neexistujici stranka konci kodem 4');
    is($r->{'out'}, '', '... chybova stranka v HTML se nevypisuje');
    like($r->{'err'}, qr/^pwe\.fcgi: odpoved 404 \(Page not found\)$/m, '... stav jde na chybovy vystup');

    $r = run_cli(['--cli', 'page=rt', 'func=dies']);
    is($r->{'code'}, 5, '--cli: akce, ktera spadla, konci kodem 5');
    is($r->{'out'}, '', '... bez vystupu');
    like($r->{'err'}, qr/^pwe\.fcgi: odpoved 500 /m, '... stav na chybovem vystupu');
    like($r->{'err'}, qr/\[E\][^\n]*boom/, '... a chyba v logu');

    $r = run_cli(['--cli', 'page=rt', 'func=teapot']);
    is($r->{'code'}, 4, '--cli: chybovy stav z akce (422) konci kodem 4');
    is($r->{'out'}, '{"error":"nejde"}', '... telo, ktere neni HTML, se vypise');

    # akce selhala az po odeslani hlavicek (odpoved nese stav 200): navratovy kod urcuje vysledek akce
    $r = run_cli(['--cli', 'page=rt', 'func=latedies']);
    is($r->{'code'}, 5, '--cli: akce, ktera spadla az po odeslani hlavicek, konci kodem 5');
    is($r->{'out'}, "PART\n", '... vystup pred padem zustava');
    like($r->{'err'}, qr/^pwe\.fcgi: odpoved 500 /m, '... stav na chybovem vystupu');
    like($r->{'err'}, qr/\[E\][^\n]*pozde/, '... a chyba v logu');
    $r = run_cli(['--cli', 'page=rt', 'func=latecode']);
    is($r->{'code'}, 4, '--cli: chybovy kod vraceny az po vystupu (422) konci kodem 4');
    like($r->{'err'}, qr/^pwe\.fcgi: odpoved 422 /m, '... stav na chybovem vystupu');

    # --cli: session se neuklada (dalsi request na ni nenavaze); jednorazovy request CGI ji uklada dal
    {
        my $before = opts_files();
        $r = run_cli(['--cli', 'page=rt', 'func=cronkeep']);
        is($r->{'out'}, 'KEEP v', '--cli: stav session plati do konce requestu') or diag($r->{'err'});
        is(opts_files(), $before, '--cli: soubor session nevznikl');
        $r = run_cli(['--cli', 'page=rt', 'func=default'], env => {PWE_CONF_pwe_session_strict => 1});
        is($r->{'out'}, 'FUNC default', '--cli ve striktnim rezimu session probehne');
        is(opts_files(), $before, '... a soubor session take nevznikl');
        my $x = cgi(query => 'page=rt&func=cronkeep');
        is($x->{'body'}, 'KEEP v', 'request CGI bez --cli: akce probehne');
        is(opts_files(), $before + 1, '... a session ulozi');
        like($x->{'raw'}, qr/^Set-Cookie:\s*PWE-T45=/mi, '... s cookie session');
    }

    # --cli nepouzije socket ani SCRIPT_FILENAME z prostredi (kontejner compose stacku, soubor vars)
    $r = run_cli(['--cli', 'page=rt', 'func=cronjob', 'x=1'], env => {FCGI_SOCKET_PATH => "$TMP/nesmi-vzniknout.sock", SCRIPT_FILENAME => '/static/a.txt', HTTP_COOKIE => 'PWE-T45=C0' . ('A' x 32), REQUEST_METHOD => 'POST', CONTENT_LENGTH => 5, CONTENT_TYPE => 'text/plain'});
    is($r->{'code'}, 0, '--cli: s FCGI_SOCKET_PATH a SCRIPT_FILENAME v prostredi obslouzi jeden request') or diag($r->{'err'});
    is($r->{'out'}, 'CRON x=1 y=', '... akci z argumentu');
    ok(!-e "$TMP/nesmi-vzniknout.sock", '... a socket neotevre');

    # pod webserverem se argument ignoruje (argumenty mohou pochazet z query stringu bez rovnitka)
    foreach my $name (@WEBSERVER) {
        $r = run_cli(['--cli', 'page=rt', 'func=cronjob'], env => {$name => $value{$name}, REQUEST_METHOD => 'GET', QUERY_STRING => 'page=rt&func=default', SCRIPT_FILENAME => '/pwe.fcgi'});
        like($r->{'out'}, qr/\A(?:[A-Za-z-]+:[^\n]*\r?\n)+\r?\nFUNC default\z/, "--cli s promennou webserveru $name: bezna odpoved CGI s hlavickami podle query stringu");
        is($r->{'code'}, 0, '... navratovy kod 0');
    }
    $r = run_cli(['--cli', 'page=rt', 'func=cronjob'], env => {%value, REQUEST_METHOD => 'GET', QUERY_STRING => 'page=rt&func=cronjob', SCRIPT_FILENAME => '/pwe.fcgi'});
    like($r->{'out'}, qr/^Status: 404/m, '--cli pod webserverem: akce cli zustava nedostupna');

    # argument jinde nez prvni nic neznamena
    $r = run_cli(['page=rt', '--cli'], env => {REQUEST_METHOD => 'GET', QUERY_STRING => 'page=rt&func=default'});
    like($r->{'out'}, qr/^Content-Type:/mi, '--cli az jako druhy argument: bezny rezim CGI s hlavickami');

    # udrzba plati i pro prikazovou radku
    PWE::TestWeb::put($FLAG, '');
    $r = run_cli(['--cli', 'page=rt', 'func=cronjob']);
    is($r->{'code'}, 5, '--cli v rezimu udrzby konci kodem 5');
    is($r->{'out'}, '', '... bez vystupu');
    like($r->{'err'}, qr/^pwe\.fcgi: odpoved 503 /m, '... stav na chybovem vystupu');
    $r = run_cli(['--cli', 'page=rt', 'func=cronjob', 'x=7'], env => {PWE_CONF_pwe_maintenance_allow => '127.0.0.1'});
    is($r->{'out'}, 'CRON x=7 y=', '--cli v udrzbe s povolenou adresou 127.0.0.1 probehne');
    unlink($FLAG);
}

# Libs::Pages v procesu testu
my $E = PWE::TestEnv->boot(app => $WEB, core => $ROOT, logout => 'ramdisk/engine.log', loglevel => 3, keep_ramdisk => 1);
my ($U, $C, $W, $P) = @{$E}{qw(USER CONF WEB PAGES)};
{
    is($P->isCli(), 0, 'Libs::Pages: bez setCli neni prikazova radka');
    is($P->isCliFunc('rt', 'cronjob'), 1, 'isCliFunc: akce s atributem');
    is($P->isCliFunc('rt', 'default'), 0, 'isCliFunc: akce bez atributu');
    is($P->isCliFunc('neni', 'x'),     0, 'isCliFunc: neexistujici stranka');

    PWE::TestEnv::request($E, page => 'rt', func => 'cronjob');
    my $out = PWE::TestEnv::capture(sub { is($P->callPageFunc('rt', 'cronjob'), 404, 'callPageFunc: akce cli mimo prikazovou radku -> 404'); });
    is($P->getRejectReason(), 'cli', '... duvod "cli"');
    is($out, '', '... bez vystupu');
    $out = PWE::TestEnv::capture(sub { is($P->callPageFunc('rt', 'cronjob', 1), undef, 'callPageFunc: vnitrni volani enginu atribut cli neomezuje'); });
    like($out, qr/CRON x=/, '... akce probehla');
    PWE::TestEnv::finish($E);

    is($P->setCli(1), 1, 'setCli(1)');
    is($P->isCli(),   1, '... isCli');
    PWE::TestEnv::request($E, page => 'rt', func => 'cronjob', params => {x => ['q']});
    $out = PWE::TestEnv::capture(sub { is($P->callPageFunc('rt', 'cronjob'), undef, 'callPageFunc: akce cli na prikazove radce'); });
    like($out, qr/CRON x=q/, '... probehla');
    PWE::TestEnv::finish($E);
    $P->setCli(0);

    # getTimeout
    is($P->getTimeout('rt', 'default'), 0, 'getTimeout: bez konfigurace a atributu zadny limit');
    is($P->getTimeout('rt', 'limited'), 1, 'getTimeout: atribut stranky');
    is($P->getTimeout('rt', 'slowok'),  0, 'getTimeout: atribut 0 = bez limitu');
    $C->{'pwe'}->{'request_timeout'} = 30;
    is($P->getTimeout('rt', 'default'),  30, 'getTimeout: conf pwe.request_timeout');
    is($P->getTimeout('rt', 'limited'),  1,  'getTimeout: atribut ma prednost (kratsi)');
    is($P->getTimeout('rt', 'slowok'),   0,  'getTimeout: atribut ma prednost (bez limitu)');
    is($P->getTimeout('rt', 'cronjob'),  0,  'getTimeout: akce cli limit z konfigurace nema');
    is($P->getTimeout('neni', 'x'),      30, 'getTimeout: neznama stranka = limit z konfigurace');
    my $from = length(slurp("${WEB}ramdisk/engine.log"));
    is($P->getTimeout('rt', 'badattr'), 30, 'getTimeout: neplatny atribut = limit z konfigurace');
    like(substr(slurp("${WEB}ramdisk/engine.log"), $from), qr/\[E\][^\n]*atribut timeout akce 'badattr'/, '... s chybou v logu');
    foreach my $bad ('abc', -5, '1.5', 86401, [5], '') {
        $C->{'pwe'}->{'request_timeout'} = $bad;
        is($P->getTimeout('rt', 'default'), 0, 'getTimeout: neplatne pwe.request_timeout = bez limitu');
    }
    $C->{'pwe'}->{'request_timeout'} = 86400;
    is($P->getTimeout('rt', 'default'), 86400, 'getTimeout: nejvys 86400 s');
    $C->{'pwe'}->{'request_timeout'} = 0;
}

# =====================================================================================================
# E. limit doby akce
# =====================================================================================================
{
    my %limit = (PWE_CONF_pwe_request_timeout => 1);

    my $x = cgi(query => 'page=rt&func=slow', env => {%limit});
    is($x->{'status'}, 503, 'limit: akce delsi nez pwe.request_timeout konci 503');
    cmp_ok($x->{'time'}, '<', 12, '... a nedobehla (akce by trvala 20 s)');
    unlike($x->{'raw'}, qr/SLOW DONE/, '... vystup akce v odpovedi neni');
    like($x->{'log'}, qr/\[E\][^\n]*Request timeout: akce bezi dele nez 1 s/, '... vyjimka je v logu');
    like($x->{'log'}, qr/\[E\][^\n]*Request timeout: page:rt func:slow bezela dele nez 1 s/, '... i s nazvem stranky a akce');
    like($x->{'log'}, qr/Page printed : [^\n]*result:'503, Service unavailable'/, '... radek requestu');
    like($x->{'body'}, qr/503/, '... chybova stranka 503');

    $x = cgi(query => 'page=rt&func=default', env => {%limit});
    is($x->{'body'}, 'FUNC default', 'limit: rychla akce probehne');
    unlike($x->{'log'}, qr/Request timeout/, '... bez zaznamu o limitu');

    $x = cgi(query => 'page=rt&func=slowok', env => {%limit});
    is($x->{'body'}, 'SLOWOK DONE', 'limit: atribut timeout 0 limit z konfigurace vypina');

    $x = cgi(query => 'page=rt&func=limited');
    is($x->{'status'}, 503, 'limit: atribut timeout plati i bez pwe.request_timeout');
    cmp_ok($x->{'time'}, '<', 12, '... akce nedobehla');

    $x = cgi(query => 'page=rt&func=cronslow', env => {%limit});
    is($x->{'body'}, 'CRON SLOW DONE', 'limit: akce cli limit z konfigurace nema');

    $x = cgi(query => 'page=rt&func=badattr', env => {%limit});
    is($x->{'body'}, 'BADATTR DONE', 'limit: neplatny atribut akci nezastavi');

    $x = cgi(query => 'page=rt&func=swallow', env => {%limit});
    is($x->{'status'}, 503, 'limit: vyjimku spolknutou kodem stranky engine posle znovu');
    cmp_ok($x->{'time'}, '<', 14, '... akce nedobehla');
    unlike($x->{'raw'}, qr/SWALLOW DONE/, '... a nic nevypsala');

    $x = cgi(query => 'page=rt&func=partial', env => {%limit});
    like($x->{'body'}, qr/\APART1\n/, 'limit: rozepsana odpoved zustava, jak je');
    unlike($x->{'raw'}, qr/PART2|Status: 503/, '... nic dalsiho se nepripoji');
    like($x->{'log'}, qr/Request timeout: page:rt func:partial/, '... limit je v logu');
    like($x->{'log'}, qr/Response already started/, '... i s poznamkou o useknute odpovedi');

    $x = cgi(query => 'page=rt&func=slow', env => {PWE_CONF_pwe_request_timeout => 0});
    cmp_ok($x->{'time'}, '>', 15, 'limit: 0 = bez limitu (akce dobehne)') if ($ENV{'PWE_TEST_SLOW'});

    my $r = run_cli(['--cli', 'page=rt', 'func=limited']);
    is($r->{'code'}, 5, 'limit: --cli po vyprseni limitu konci kodem 5');
    is($r->{'out'}, '', '... bez vystupu');
}

# =====================================================================================================
# F. skutecny FastCGI server
# =====================================================================================================
SKIP: {
    skip 'chybi PWE::TestServer', 1 unless (eval { require PWE::TestServer; 1 });
    PWE::TestServer->import(qw(free_port port_open wait_for start_server alive exit_status fcgi_get));

    my $port = free_port();
    skip 'neni volny port', 1 unless ($port);
    my $errf = "$TMP/server.err";
    my %env  = (
        'PATH'                         => ($ENV{'PATH'} || '/usr/bin:/bin'),
        'PERL5LIB'                     => "$HOME:$ROOT",
        'PWE_CONF_pwe_home'            => "$HOME/",
        'PWE_CONF_pwe_core'            => "$ROOT/",
        'PWE_CONF_log_loglevel'        => 3,
        'PWE_CONF_log_logout'          => 'STDERR',
        'PWE_CONF_pwe_request_timeout' => 1,
        'FCGI_SOCKET_PATH'             => "127.0.0.1:$port",
    );
    unlink($FLAG);
    my $pid = start_server(script => "$ROOT/pwe.fcgi", cwd => $HOME, err => $errf, env => \%env);
    wait_for(sub { port_open($port) or !alive($pid) }, 30);
    ok(alive($pid), 'server nastartoval') or diag(slurp($errf));

  SKIP: {
        skip 'server nebezi', 1 unless (alive($pid));
        my $get = sub { my ($query, %o) = @_; my ($done, $out) = fcgi_get($port, $query, %o); return {%{parse_response($out)}, raw => $out, done => $done}; };

        my $x = $get->('page=rt&func=default');
        is($x->{'body'}, 'FUNC default', 'server: bezny provoz');

        # udrzba se zapina a vypina souborem bez restartu
        PWE::TestWeb::put($FLAG, "45\n");
        $x = $get->('page=rt&func=default');
        is($x->{'status'}, 503, 'server: soubor priznaku zapne udrzbu bez restartu');
        is($x->{'headers'}->{'retry-after'}, 45, '... s poctem sekund ze souboru');
        $x = $get->('', script => '/healthz');
        is($x->{'body'}, "ok\n", 'server: health endpoint v udrzbe odpovida');
        $x = $get->('', script => '/static/a.txt');
        is($x->{'body'}, "STATIC\n", 'server: staticky soubor v udrzbe');
        $x = $get->('page=rt&func=default', params => {REMOTE_ADDR => '203.0.113.9'});
        is($x->{'status'}, 503, 'server: udrzba plati pro kazdou adresu');
        unlink($FLAG);
        $x = $get->('page=rt&func=default');
        is($x->{'body'}, 'FUNC default', 'server: smazani souboru udrzbu vypne');

        # akce cli pres server
        $x = $get->('page=rt&func=cronjob');
        is($x->{'status'}, 404, 'server: akce s atributem cli pres FastCGI -> 404');
        $x = $get->('page=rt&func=cronjob', params => {GATEWAY_INTERFACE => ''});
        is($x->{'status'}, 404, '... i kdyz webserver posle prazdne GATEWAY_INTERFACE');
        $x = $get->('--cli', params => {});
        unlike($x->{'raw'}, qr/CRON/, 'server: "--cli" v query stringu nic neznamena');

        # limit doby: request skonci 503, server zije a stranka funguje dal
        my $start = Time::HiRes::time();
        $x = $get->('page=rt&func=slow');
        is($x->{'status'}, 503, 'server: akce nad limit konci 503');
        ok($x->{'done'}, '... odpoved je cela');
        cmp_ok(Time::HiRes::time() - $start, '<', 12, '... v case limitu');
        ok(alive($pid), '... server bezi dal');
        $x = $get->('page=rt&func=default');
        is($x->{'body'}, 'FUNC default', 'server: dalsi request stejne stranky je v poradku');
        $start = Time::HiRes::time();
        $x     = $get->('page=rt&func=slowok');
        is($x->{'body'}, 'SLOWOK DONE', 'server: akce s atributem timeout 0 dobehne');
        cmp_ok(Time::HiRes::time() - $start, '>', 1.5, '... i kdyz trva dele nez limit z konfigurace');
        $x = $get->('page=rt&func=default');
        is($x->{'body'}, 'FUNC default', 'server: po dlouhe akci dalsi request v poradku (limit se neprenasi)');

        # po akci s limitem nezustava zadny signal na pozdeji
        select(undef, undef, undef, 2.5);
        ok(alive($pid), 'server: 2,5 s po poslednim requestu stale bezi (zadny opozdeny signal ALRM)');
        $x = $get->('page=rt&func=default');
        is($x->{'body'}, 'FUNC default', '... a odpovida');

        kill('TERM', $pid);
        my $ended = wait_for(sub { !alive($pid) }, 15);
        ok($ended, 'server: TERM ho ukonci');
        is(($ended ? exit_status($pid)->{'code'} : -1), 0, '... s navratovym kodem 0');
        my $log = slurp($errf);
        is(scalar(() = $log =~ /Request timeout: page:rt func:slow /g), 1, 'server: jeden zaznam o vyprseni limitu');
        like($log, qr/Page printed : [^\n]*result:'503, Maintenance'/, 'server: udrzba je v logu');
    }
    kill('KILL', $pid) if (alive($pid));
}

# =====================================================================================================
# G. cena requestu
# =====================================================================================================
{
    # CGI::Fast->new() pred kazdym requestem vola CGI::_setup_symbols(@CGI::SAVED_SYMBOLS): se seznamem
    # ":standard" to je 165 nazvu a kolem 60 mikrosekund na request. Engine proto z CGI.pm nic neimportuje.
    my $src = slurp("$ROOT/pwe.fcgi");
    my @uses = $src =~ /^(use CGI\b[^\n]*)$/mg;
    is_deeply(\@uses, ['use CGI::Fast;', 'use CGI ();'], 'pwe.fcgi: CGI::Fast a CGI bez importu funkci') or diag(join("\n", @uses));

    my $probe = join("\n", @uses) . "\n" . 'print scalar(@CGI::SAVED_SYMBOLS), "\n";';
    PWE::TestWeb::put("$TMP/cgi-probe.pl", $probe);
    my $out = `$^X $TMP/cgi-probe.pl 2>&1`;
    is($out, "0\n", 'po nacteni CGI.pm stejne jako v pwe.fcgi je seznam importu prazdny (nic se pri requestu nerozepisuje)');

    # zadna funkce z exportu CGI.pm se v pwe.fcgi nevola holym jmenem (bez importu by az pri behu skoncila chybou)
    require CGI;
    my %seen;
    my @todo = (':standard');
    while (defined(my $tag = shift(@todo))) {
        next if ($seen{$tag}++);
        push(@todo, grep { $_ ne $tag } CGI::expand_tags($tag));
    }
    my @names = grep { /\A[A-Za-z_]\w*\z/ } keys %seen;
    cmp_ok(scalar(@names), '>', 100, 'seznam funkci z CGI.pm :standard nacten (' . scalar(@names) . ')');
    (my $code = $src) =~ s/^=[a-zA-Z].*?^=cut\b[^\n]*$//msg;
    $code =~ s/^\s*#.*$//mg;
    my @called;
    foreach my $name (sort @names) {
        push(@called, $name) if ($code =~ /(?<![\w\$\@%&>:{'"-])\Q$name\E\s*\(/ and $code !~ /^sub \Q$name\E\b/m);
    }
    is_deeply(\@called, [], 'pwe.fcgi nevola zadnou funkci CGI.pm holym jmenem') or diag("@called");
}

done_testing();
