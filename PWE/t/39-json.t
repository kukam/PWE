#!/usr/bin/env perl
# JSON a CORS (verze 3.2.0): tela requestu a odpovedi ve formatu JSON, hlavicky pro cizi puvod.
#   A. Libs::Json: decode / encode (bajty UTF-8, logicke hodnoty, cisla, hloubka, neprevoditelna data)
#   B. $USER->getJsonBody / getJsonError (Content-Type, metoda, limit pwe.json_max, jednou za request)
#   C. atribut stranky json pres Libs::Pages::callPageFunc (415 / 413 / 400, klice tela = parametry,
#      validace s chybami podle parametru, poradi kontrol, limit pokusu podle klice z tela)
#   D. $WEB->printJson a $WEB->addResponseHeader
#   E. Libs::Pages::corsHeaders (atribut cors, conf http.cors)
#   F. cely engine (pwe.fcgi jako CGI): odpovedi a chybove odpovedi JSON, CSRF, PUT, predbezny dotaz
use strict;
use warnings;

use Test::More;
use FindBin;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use lib "$FindBin::Bin/lib";
use lib "$FindBin::Bin/../tools/lib";
use PWE::TestEnv;

plan skip_all => 'chybi Template / CGI::Fast / JSON (spust v kontejneru: make test)'
  unless (eval { require Template; require CGI::Fast; require JSON; require PWE::ToolEnv; 1 });
PWE::ToolEnv->import(qw(run_cgi parse_response));

my $ROOT = PWE::TestEnv::root();
my $TMP  = tempdir('pwe-t39-XXXXXX', TMPDIR => 1, CLEANUP => 1);
my $WEB  = "$TMP/web/";

# "Prilis zlutoucky" s diakritikou jako bajty UTF-8 (soubor testu je ASCII)
my $CZ = "P\xc5\x99\xc3\xadli\xc5\xa1 \xc5\xbelu\xc5\xa5ou\xc4\x8dk\xc3\xbd";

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
        json_max          => 65536,
        assets_file       => "/favicon.ico, robots.txt",
        assets_dir        => "assets/, static/",
        assets_browse_dir => "",
        default_page      => "js",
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
        name                => 'PWE T39',
        title               => 'PWE T39',
        keywords            => '',
        description         => 'fixture',
        cookie_name         => 'PWE-T39',
        base_url            => 'test.local',
        cookie_expire_guest => 2,
        cookie_expire_user  => 30,
        csrf_check          => 0,
        allowed_methods     => ["GET", "HEAD", "POST", "PUT", "PATCH", "OPTIONS"],
        cors                => { origins => ["https://app.example.com"] },
    },
    web  => { email_admin => 'admin@test.local', email_subtitle => 'PWE T39' },
    tmpl => { croot => "ramdisk/templates/", cache => 1 },
    log  => { loglevel => 1, logout => undef, log_delay => 0, log_delay_minimum => "0.001" },
};
CONF
put("${WEB}conf/web.conf", $CONF_TEXT);

my $PAGE_TEXT = <<'PAGE';
package Pages::js::js;

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $SITE);

our %CALLS = ();

sub new {
    my ($class, $self, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI = $dbi; $LOG = $log; $CONF = $conf; $USER = $user;
    $WEB = $web; $VALIDATE = $validate; $ENTITIES = $entities;

    $self->{'func'}->{$_} = [] foreach (qw(default echo open val vale put raw boom code num bad late token adderr site thr star cred own nocors notjson error));
    $self->{'func'}->{'adm'} = ['admin'];

    $self->{'json'}->{$_} = 1 foreach (qw(echo open val vale put boom code num bad late adderr site thr star cred own adm));
    $self->{'json'}->{'notjson'} = 0;

    $self->{'method'}->{'echo'} = ['POST'];
    $self->{'method'}->{'val'}  = ['POST'];
    $self->{'method'}->{'put'}  = ['PUT', 'PATCH'];
    $self->{'method'}->{'cred'} = ['GET', 'POST'];

    $self->{'defined'} = { val => { parameters => ['code'] }, vale => { parameters => ['code'] } };
    $self->{'rules'}->{'val'}->{'code'}  = [['is_regx', 'error_code', 'parameter', '\A[A-Z]{3}\z']];
    $self->{'rules'}->{'vale'}->{'code'} = [['is_regx', 'error_code', 'parameter', '\A[A-Z]{3}\z']];
    $self->{'error'}->{'vale'} = 'error';

    $self->{'throttle'}->{'thr'} = { limit => 2, window => 60, by => ['param:login'] };

    $self->{'cors'}->{'open'} = 1;
    $self->{'cors'}->{'val'}  = 1;
    $self->{'cors'}->{'star'} = { origins => ['*'] };
    $self->{'cors'}->{'cred'} = { origins => ['*', 'https://app.example.com'], credentials => 1, expose => 'X-Total', methods => 'POST', headers => 'Content-Type', max_age => 60 };
    $self->{'cors'}->{'own'}  = { origins => 'https://one.example.com, https://two.example.com:8443', credentials => 1 };
    $self->{'cors'}->{'nocors'} = 0;

    bless $self, $class;
    return $self;
}

sub Site_Default { my ($self, $input) = @_; $SITE = $input; }

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
}

sub out {
    my ($self, $text) = @_;
    print "Content-Type: text/plain\n\n$text";
    return;
}

sub state {
    my %params;
    my $all = $USER->getParams();
    foreach my $k (keys %{$all}) { $params{$k} = [@{$all->{$k}}]; }
    return { params => \%params, body => $USER->getJsonBody(), error => $USER->getJsonError(), method => $USER->getEnv('REQUEST_METHOD', '') };
}

foreach my $name (qw(echo open put thr star cred own nocors notjson adm)) {
    no strict 'refs';
    *{"Pages::js::js::$name"} = sub {
        my $self = shift;
        $CALLS{$name}++;
        return $WEB->printJson(state());
    };
}

sub default { my $self = shift; $CALLS{'default'}++; return $self->out("FUNC default"); }

sub val { my $self = shift; $CALLS{'val'}++; return $WEB->printJson({ ok => \1, code => $USER->getParam('code', 0, '') }, status => 201); }

sub vale { my $self = shift; $CALLS{'vale'}++; return $WEB->printJson({ ok => \1 }); }

sub error {
    my ($self, $errors) = @_;
    $CALLS{'error'}++;
    return $WEB->printJson({ errors => [sort @{$errors}], fields => $USER->getFieldErrors(), code => $USER->getFieldErrors('code'), none => $USER->getFieldErrors('nic') }, status => 422);
}

# bez atributu json: telo si akce precte sama
sub raw {
    my $self = shift;
    $CALLS{'raw'}++;
    my $data = $USER->getJsonBody();
    return $self->out("raw error=" . $USER->getJsonError() . " keys=" . (ref($data) eq 'HASH' ? join(',', sort keys %{$data}) : '-') . " postdata=" . ($USER->isdefinedParam('POSTDATA') ? 1 : 0));
}

sub boom { my $self = shift; $CALLS{'boom'}++; die "schvalne spadla\n"; }

sub code { my $self = shift; $CALLS{'code'}++; return $USER->getParam('c', 0, 404); }

sub num {
    my $self = shift;
    my $n = $USER->getParam('n', 0, '0');
    return $WEB->printJson({ number => 0 + $n, string => "$n", float => 1.5, yes => \1, no => \0, nothing => undef, list => [1, 'dva', [3]], text => $USER->getParam('t', 0, '') });
}

sub bad { my $self = shift; $CALLS{'bad'}++; return $WEB->printJson({ code => sub { 1 } }); }

sub late {
    my $self = shift;
    $WEB->printHttpHeader('type' => 'json');
    print '{"partial":';
    return 500;
}

sub token { my $self = shift; return $WEB->printJson({ token => $USER->csrfToken() }); }

sub adderr {
    my $self = shift;
    $USER->addFieldError('password', 'error_login');
    $USER->addFieldError('password', 'error_login');
    $USER->addFieldError('password', 'error_locked');
    $USER->addFieldError('',         'error_x');
    $USER->addFieldError('login',    undef);
    return 400;
}

sub site { my $self = shift; return $SITE->printJson({ site => ref($SITE), text => $USER->getParam('t', 0, '') }, headers => { 'X-Total' => 3 }); }

1;
PAGE
put("${WEB}Pages/js/js.pm",     $PAGE_TEXT);
put("${WEB}Pages/js/rb.tmpl",    "[% SET rb.js.title = \"T39\" %]\n\n");
put("${WEB}Pages/js/rb_EN.tmpl", "[% SET rb.js.title = \"T39\" %]\n\n");

my $E = PWE::TestEnv->boot(app => $WEB, core => $ROOT, logout => 'ramdisk/engine.log', loglevel => 3);
my ($P, $S, $U, $C, $LOG, $W) = @{$E}{qw(PAGES SERVICES USER CONF LOG WEB)};
my $LOGFILE = "${WEB}ramdisk/engine.log";

sub logtail { my $from = shift; return substr(slurp($LOGFILE), $from); }
sub loglen  { return length(slurp($LOGFILE)); }
sub calls   { no warnings 'once'; return ($Pages::js::js::CALLS{$_[0]} || 0); }

# Zacatek requestu s telem (jako CGI.pm: telo, ktere neni formular, je v parametru <METODA>DATA).
sub begin {
    my ($func, %r) = @_;
    my $method = $r{'method'} || (defined($r{'body'}) ? 'POST' : 'GET');
    my %env = ('REQUEST_METHOD' => $method, %{$r{'env'} || {}});
    $env{'CONTENT_TYPE'} = (defined($r{'type'}) ? $r{'type'} : 'application/json') if (defined($r{'body'}) or defined($r{'type'}));
    PWE::TestEnv::request($E, page => 'js', func => $func, env => \%env, params => $r{'params'}, sid => $r{'sid'});
    if (defined($r{'body'})) {
        $U->getCGI()->param(-name => $method . 'DATA', -value => $r{'body'});
        $U->setParameter($method . 'DATA', [$r{'body'}]);
    }
    return;
}

# Jeden request na akci stranky js: { ret, out, status, headers, body, json, reason, fields, params }.
sub call {
    my ($func, %r) = @_;
    begin($func, %r);
    my ($out, $ret) = PWE::TestEnv::capture(sub { return $P->callPageFunc('js', $func); });
    my $res = parse_response($out);
    my %x   = (%{$res}, ret => $ret, out => $out, reason => $P->getRejectReason(), fields => {%{$U->getFieldErrors()}}, params => {%{$U->getParams()}});
    $x{'json'} = Libs::Json::decode($x{'body'});
    PWE::TestEnv::finish($E);
    return \%x;
}

ok($P->isExistPage('js'), 'stranka s atributy json a cors je nactena');

# =====================================================================================================
# A. Libs::Json
# =====================================================================================================
{
    my $d = Libs::Json::decode('{"a":1,"b":"x","c":[1,2,{"d":null}],"t":true,"f":false,"n":-1.5}');
    is_deeply($d, {a => 1, b => 'x', c => [1, 2, {d => undef}], t => 1, f => 0, n => -1.5}, 'decode: objekt s vnorenymi daty, true/false = 1/0, null = undef');
    is($Libs::Json::ERROR, '', '... bez chyby');
    ok(!ref($d->{'t'}) && !ref($d->{'f'}), '... logicke hodnoty jsou obycejne skalary');
    is_deeply(Libs::Json::decode(' [1, "a"] '), [1, 'a'], 'decode: pole na nejvyssi urovni');

    $d = Libs::Json::decode('{"' . $CZ . '":"' . $CZ . '","u":"\u017elu\u0165"}');
    my ($key) = grep { $_ ne 'u' } keys %{$d};
    is($key, $CZ, 'decode: klic je retezec bajtu UTF-8');
    ok(!utf8::is_utf8($key), '... bez priznaku znaku');
    is($d->{$CZ}, $CZ, 'decode: hodnota je retezec bajtu UTF-8');
    ok(!utf8::is_utf8($d->{$CZ}), '... bez priznaku znaku');
    is($d->{'u'}, "\xc5\xbelu\xc5\xa5", 'decode: zapis \\uXXXX da take bajty UTF-8');
    is(length($d->{$CZ}), length($CZ), '... delka v bajtech sedi');

    foreach my $t ([undef, 'undef'], ['', 'prazdny retezec'], ["  \n\t ", 'jen mezery'], [[], 'reference']) {
        is(Libs::Json::decode($t->[0]), undef, "decode: $t->[1] -> undef");
        is($Libs::Json::ERROR, 'empty', '... duvod empty');
    }
    foreach my $t ('{', '{"a":}', '[1,]', 'abc', '{"a":1} x', "{'a':1}", "{\"a\":\"\xff\xfe\"}") {
        is(Libs::Json::decode($t), undef, 'decode: neplatny JSON -> undef');
        is($Libs::Json::ERROR, 'invalid', '... duvod invalid');
    }
    foreach my $t ('"text"', '5', 'true', 'null') {
        is(Libs::Json::decode($t), undef, "decode: skalar $t na nejvyssi urovni -> undef");
        like($Libs::Json::ERROR, qr/\A(?:scalar|invalid)\z/, '... duvod scalar nebo invalid');
    }

    my $deep = sub { my $n = shift; return ('[' x $n) . (']' x $n); };
    ok(defined(Libs::Json::decode($deep->(32))), 'decode: vnoreni 32 urovni projde');
    is(Libs::Json::decode($deep->(33)), undef, 'decode: vnoreni 33 urovni -> undef');
    is($Libs::Json::ERROR, 'depth', '... duvod depth');
    ok(defined(Libs::Json::decode($deep->(2), 2)), 'decode: vlastni hloubka 2 - dve urovne projdou');
    is(Libs::Json::decode($deep->(3), 2), undef, '... tri uz ne');
    is($Libs::Json::ERROR, 'depth', '... duvod depth');
    ok(defined(Libs::Json::decode($deep->(32), 'abc')), 'decode: neplatna hloubka = vychozi');
    ok(defined(Libs::Json::decode('{"a":1}')), 'decode: po chybe dalsi volani zase projde');
    is($Libs::Json::ERROR, '', '... a duvod je prazdny');

    # encode
    is(Libs::Json::encode({b => 1, a => 'x', c => [1, 'y']}), '{"a":"x","b":1,"c":[1,"y"]}', 'encode: klice v abecednim poradi');
    is(Libs::Json::encode({t => $CZ}), '{"t":"' . $CZ . '"}', 'encode: retezec bajtu UTF-8 se nezakoduje podruhe');
    my $chars = $CZ;
    utf8::decode($chars);
    is(Libs::Json::encode({t => $chars}), '{"t":"' . $CZ . '"}', 'encode: retezec znaku da tentyz vystup');
    is(Libs::Json::encode({$CZ => 1}), '{"' . $CZ . '":1}', 'encode: klic v bajtech UTF-8');
    is(Libs::Json::encode({$chars => [$chars]}), '{"' . $CZ . '":["' . $CZ . '"]}', 'encode: klic i hodnota v retezci znaku');
    is(Libs::Json::encode({t => "\x{1F600}"}), "{\"t\":\"\xf0\x9f\x98\x80\"}", 'encode: znak mimo zakladni rovinu');
    my $out = Libs::Json::encode({t => "a\xffb"});
    is($out, "{\"t\":\"a\xef\xbf\xbdb\"}", 'encode: neplatne UTF-8 nahradi U+FFFD');
    ok(utf8::decode(my $copy = $out), '... vystup je platne UTF-8');
    ok(!utf8::is_utf8($out), '... a je to retezec bajtu');

    is(Libs::Json::encode({n => 0 + '5'}),   '{"n":5}',     'encode: cislo z pocetni operace bez uvozovek');
    is(Libs::Json::encode({n => '5'}),       '{"n":"5"}',   'encode: retezec cislic v uvozovkach');
    is(Libs::Json::encode({n => 1.5}),       '{"n":1.5}',   'encode: desetinne cislo');
    is(Libs::Json::encode({n => -3}),        '{"n":-3}',    'encode: zaporne cislo');
    is(Libs::Json::encode({n => 2**40}),     '{"n":1099511627776}', 'encode: velke cele cislo');
    is(Libs::Json::encode({n => scalar(@{[1, 2, 3]})}), '{"n":3}', 'encode: pocet prvku pole');
    is(Libs::Json::encode({n => '007'}),     '{"n":"007"}', 'encode: retezec s nulami na zacatku zustava retezcem');
    is(Libs::Json::encode({n => '1e3'}),     '{"n":"1e3"}', 'encode: retezec, ktery jen vypada jako cislo');
    is(Libs::Json::encode({n => ''}),        '{"n":""}',    'encode: prazdny retezec');
    is(Libs::Json::encode({a => \1, b => \0, c => undef}), '{"a":true,"b":false,"c":null}', 'encode: \\1, \\0 a undef = true, false, null');
    is(Libs::Json::encode([]),      '[]',     'encode: prazdne pole');
    is(Libs::Json::encode({}),      '{}',     'encode: prazdny hash');
    is(Libs::Json::encode('text'),  '"text"', 'encode: skalar');
    is(Libs::Json::encode(undef),   'null',   'encode: undef');
    is(Libs::Json::encode({o => bless({}, 'T39::Obj')}), '{"o":null}', 'encode: objekt = null');
    is(Libs::Json::encode({t => "a\"b\\c\n</script>"}), '{"t":"a\\"b\\\\c\\n</script>"}', 'encode: uvozovky, zpetne lomitko a novy radek jsou escapovane');

    is(Libs::Json::encode({c => sub { 1 }}), undef, 'encode: odkaz na kod -> undef');
    my $loop = {};
    $loop->{'self'} = $loop;
    is(Libs::Json::encode($loop), undef, 'encode: cyklicky odkaz -> undef');
    delete $loop->{'self'};
    is(Libs::Json::encode({ok => 1}), '{"ok":1}', 'encode: po chybe dalsi volani zase projde');

    my $data = {text => $CZ, list => [1, 2, {$CZ => [$CZ]}], n => 12, e => ''};
    is_deeply(Libs::Json::decode(Libs::Json::encode($data)), $data, 'encode + decode: data se vrati stejna (bajty UTF-8)');
}

# =====================================================================================================
# B. $USER->getJsonBody / getJsonError
# =====================================================================================================
{
    my $json = '{"a":1,"t":"' . $CZ . '"}';

    begin('default', body => $json);
    my $d = $U->getJsonBody();
    is_deeply($d, {a => 1, t => $CZ}, 'getJsonBody: telo application/json');
    is($U->getJsonError(), '', '... bez chyby');
    is($U->getJsonBody(), $d, '... druhe volani vraci tataz data (prevod jednou za request)');
    PWE::TestEnv::finish($E);

    foreach my $type ('application/json; charset=utf-8', 'APPLICATION/JSON', ' application/json ', 'application/vnd.api+json', 'application/problem+json; charset=UTF-8') {
        begin('default', body => $json, type => $type);
        ok(ref($U->getJsonBody()) eq 'HASH', "getJsonBody: Content-Type '$type' je JSON");
        PWE::TestEnv::finish($E);
    }
    foreach my $type ('', 'text/plain', 'application/x-www-form-urlencoded', 'application/jsonx', 'text/json', 'application/json-seq', 'xapplication/json', 'application/+json') {
        begin('default', body => $json, type => $type);
        is($U->getJsonBody(), undef, "getJsonBody: Content-Type '$type' neni JSON");
        is($U->getJsonError(), 'type', '... duvod type');
        PWE::TestEnv::finish($E);
    }

    begin('default');
    is($U->getJsonError(), 'type', 'getJsonError: bez volani getJsonBody (request bez tela) -> type');
    PWE::TestEnv::finish($E);

    begin('default', type => 'application/json');
    is($U->getJsonBody(), undef, 'getJsonBody: GET s hlavickou JSON, bez tela');
    is($U->getJsonError(), 'empty', '... duvod empty');
    PWE::TestEnv::finish($E);

    begin('default', body => '', type => 'application/json');
    is($U->getJsonBody(), undef, 'getJsonBody: POST s prazdnym telem');
    is($U->getJsonError(), 'empty', '... duvod empty');
    PWE::TestEnv::finish($E);

    begin('default', body => "  \n ");
    is($U->getJsonBody(), undef, 'getJsonBody: telo jen z mezer');
    is($U->getJsonError(), 'empty', '... duvod empty');
    PWE::TestEnv::finish($E);

    foreach my $t ('{"a":', '"text"', '[' x 40 . ']' x 40) {
        begin('default', body => $t);
        is($U->getJsonBody(), undef, 'getJsonBody: neplatne telo, skalar nebo prilis hluboke vnoreni');
        is($U->getJsonError(), 'invalid', '... duvod invalid');
        PWE::TestEnv::finish($E);
    }

    foreach my $m (qw(PUT PATCH)) {
        begin('default', body => $json, method => $m);
        ok(ref($U->getJsonBody()) eq 'HASH', "getJsonBody: metoda $m");
        PWE::TestEnv::finish($E);
    }
    begin('default', body => $json, method => 'DELETE');
    is($U->getJsonBody(), undef, 'getJsonBody: metoda DELETE telo nenese');
    is($U->getJsonError(), 'empty', '... duvod empty');
    PWE::TestEnv::finish($E);

    # limit velikosti
    $C->{'pwe'}->{'json_max'} = 30;
    begin('default', body => '{"a":"' . ('x' x 22) . '"}');
    ok(ref($U->getJsonBody()) eq 'HASH', 'getJsonBody: telo presne na limitu pwe.json_max projde (30 bajtu)');
    PWE::TestEnv::finish($E);
    begin('default', body => '{"a":"' . ('x' x 23) . '"}');
    is($U->getJsonBody(), undef, 'getJsonBody: telo o bajt vetsi');
    is($U->getJsonError(), 'too_large', '... duvod too_large');
    PWE::TestEnv::finish($E);
    foreach my $bad ('abc', 0, -5, [], undef) {
        $C->{'pwe'}->{'json_max'} = $bad;
        begin('default', body => $json);
        ok(ref($U->getJsonBody()) eq 'HASH', 'getJsonBody: neplatna hodnota pwe.json_max = vychozi limit');
        PWE::TestEnv::finish($E);
    }
    $C->{'pwe'}->{'json_max'} = 65536;
    begin('default', body => '{"a":"' . ('x' x 65529) . '"}');
    is($U->getJsonError(), 'too_large', 'getJsonBody: vychozi limit 65536 bajtu');
    PWE::TestEnv::finish($E);

    # stav se neprenasi do dalsiho requestu
    begin('default', body => $json);
    $U->getJsonBody();
    PWE::TestEnv::finish($E);
    begin('default');
    is($U->getJsonBody(), undef, 'getJsonBody: dalsi request zacina bez tela predchoziho');
    PWE::TestEnv::finish($E);
}

# =====================================================================================================
# C. atribut stranky json
# =====================================================================================================
{
    ok($P->isJsonFunc('js', 'echo'), 'isJsonFunc: akce s atributem json');
    ok(!$P->isJsonFunc('js', 'raw'),     'isJsonFunc: akce bez atributu');
    ok(!$P->isJsonFunc('js', 'notjson'), 'isJsonFunc: atribut s nepravdivou hodnotou');
    ok(!$P->isJsonFunc('nic', 'echo'),   'isJsonFunc: neznama stranka');
    ok(!$P->isJsonFunc('js', undef),     'isJsonFunc: akce undef');
    ok(!$P->isJsonFunc('errorPage', 'e404'), 'isJsonFunc: stranka bez atributu json');

    my $body = '{"name":"' . $CZ . '","age":42,"ok":true,"no":false,"nil":null,"tags":["a","b",3],"obj":{"x":1},"mixed":[1,{"y":2}],"empty":[],'
      . '"page":"jina","func":"jina","a b":"x","1x":"y","dot.key-1":"z","_u":"u","' . ('k' x 65) . '":"dlouhy","' . ('k' x 64) . '":"na hranici"}';
    my $x = call('echo', body => $body);
    ok(!defined($x->{'ret'}), 'json: platne telo -> akce se zavola a vraci undef');
    is($x->{'status'}, 200, '... odpoved 200');
    is($x->{'headers'}->{'content-type'}, 'application/json; charset=UTF-8', '... typu application/json');
    ok(!defined($x->{'reason'}), '... bez duvodu odmitnuti');
    my $p = $x->{'json'}->{'params'};
    is_deeply($p->{'name'}, [$CZ],   'json: retezec z tela je parametr requestu (bajty UTF-8)');
    is_deeply($p->{'age'},  ['42'],  'json: cislo je parametr');
    is_deeply($p->{'ok'},   ['1'],   'json: true je parametr 1');
    is_deeply($p->{'no'},   ['0'],   'json: false je parametr 0');
    is_deeply($p->{'tags'}, ['a', 'b', '3'], 'json: pole skalaru je parametr s vice hodnotami');
    is_deeply($p->{'dot.key-1'}, ['z'], 'json: klic s teckou a pomlckou');
    is_deeply($p->{'_u'},        ['u'], 'json: klic zacinajici podtrzitkem');
    is_deeply($p->{('k' x 64)},  ['na hranici'], 'json: klic o 64 znacich');
    foreach my $k ('nil', 'obj', 'mixed', 'empty', 'a b', '1x', ('k' x 65)) {
        ok(!exists($p->{$k}), "json: klic '" . substr($k, 0, 10) . "' se parametrem nestane (null, objekt, smisene nebo prazdne pole, neplatny nazev)");
    }
    ok(!exists($p->{'POSTDATA'}), 'json: parametr POSTDATA s celym telem mezi parametry nezustava');
    ok(!exists($p->{'page'}) && !exists($p->{'func'}), 'json: klice page a func se z tela neprebiraji');
    is($x->{'json'}->{'body'}->{'obj'}->{'x'}, 1, 'json: cele telo vcetne vnorenych dat ma akce v getJsonBody()');
    is($x->{'json'}->{'body'}->{'page'}, 'jina', '... i s klici, ktere se parametry nestaly');
    is($x->{'json'}->{'error'}, '', '... getJsonError je prazdny');

    # telo JSON prepise stejnojmenny parametr requestu
    $x = call('echo', body => '{"a":"z tela"}', params => {a => 'z adresy', b => 'jen adresa'});
    is_deeply($x->{'json'}->{'params'}->{'a'}, ['z tela'],     'json: klic z tela prepise stejnojmenny parametr');
    is_deeply($x->{'json'}->{'params'}->{'b'}, ['jen adresa'], '... ostatni parametry zustavaji');

    # pole na nejvyssi urovni: zadne parametry, telo v getJsonBody
    $x = call('echo', body => '[1,2,3]');
    is_deeply($x->{'json'}->{'body'}, [1, 2, 3], 'json: pole na nejvyssi urovni je v getJsonBody');
    is_deeply($x->{'json'}->{'params'}, {}, '... a parametry z nej nevznikaji');

    my $n = calls('echo');
    my $from = loglen();
    $x = call('echo', body => 'a=1&b=2', type => 'application/x-www-form-urlencoded');
    is($x->{'ret'}, 415, 'json: jiny Content-Type -> 415');
    is($x->{'reason'}, 'json', '... duvod json');
    is($x->{'out'}, '', '... akce nic nevypsala');
    like(logtail($from), qr/\[W\][^\n]*JSON body rejected page:js, func:echo, reason:type/, '... zaznam [W] v logu');
    unlike(logtail($from), qr/\[E\]/, '... neni to chyba [E]');

    $x = call('echo', body => '{"a":1}', type => '');
    is($x->{'ret'}, 415, 'json: bez Content-Type -> 415');
    $x = call('echo', body => '{"a":', type => 'application/json');
    is($x->{'ret'}, 400, 'json: neplatny JSON -> 400');
    is($x->{'reason'}, 'json', '... duvod json');
    $x = call('echo', body => '"text"');
    is($x->{'ret'}, 400, 'json: skalar na nejvyssi urovni -> 400');
    $x = call('echo', body => '', type => 'application/json');
    is($x->{'ret'}, 400, 'json: prazdne telo -> 400');
    $C->{'pwe'}->{'json_max'} = 10;
    $x = call('echo', body => '{"a":"0123456789"}');
    is($x->{'ret'}, 413, 'json: telo nad pwe.json_max -> 413');
    is($x->{'reason'}, 'json', '... duvod json');
    $C->{'pwe'}->{'json_max'} = 65536;
    is(calls('echo'), $n, 'json: odmitnute telo akci nezavola');

    # GET na akci json: telo se nevyzaduje
    $x = call('open');
    ok(!defined($x->{'ret'}), 'json: GET bez tela na akci json projde');
    is($x->{'json'}->{'error'}, 'type', '... getJsonError rika, ze telo neni');
    $x = call('open', params => {q => 'hledam'});
    is_deeply($x->{'json'}->{'params'}->{'q'}, ['hledam'], '... parametry z adresy plati dal');

    # PUT a PATCH
    foreach my $m (qw(PUT PATCH)) {
        $x = call('put', body => '{"id":7}', method => $m);
        ok(!defined($x->{'ret'}), "json: $m s telem projde");
        is_deeply($x->{'json'}->{'params'}->{'id'}, ['7'], '... klic tela je parametr');
        ok(!exists($x->{'json'}->{'params'}->{$m . 'DATA'}), "... parametr ${m}DATA nezustava");
    }
    $x = call('put', body => '{"id":7}');
    is($x->{'ret'}, 405, 'json: metoda mimo atribut method -> 405 (drive nez kontrola tela)');
    is($x->{'reason'}, 'method', '... duvod method');

    # prava maji prednost pred telem
    $x = call('adm', body => 'neni json', type => 'text/plain');
    is($x->{'ret'}, 401, 'json: host na akci pro skupinu admin -> 401 (drive nez kontrola tela)');
    is($x->{'reason'}, 'access', '... duvod access');

    # akce bez atributu: telo zustava v POSTDATA a akce si ho precte sama
    $x = call('raw', body => '{"b":2,"a":1}');
    is($x->{'body'}, 'raw error= keys=a,b postdata=1', 'bez atributu json: getJsonBody funguje, POSTDATA zustava, klice se parametry nestanou');
    ok(!exists($x->{'params'}->{'a'}), '... parametr a nevznikl');
    $x = call('raw', body => 'a=1', type => 'application/x-www-form-urlencoded');
    is($x->{'body'}, 'raw error=type keys=- postdata=1', 'bez atributu json: jiny Content-Type akci nezastavi');

    # validace: klice tela jsou parametry pro defined a rules
    $n = calls('val');
    $x = call('val', body => '{"code":"ABC"}');
    ok(!defined($x->{'ret'}), 'validace: platna hodnota z tela JSON projde');
    is($x->{'status'}, 201, '... printJson se stavem 201');
    is_deeply($x->{'json'}, {ok => 1, code => 'ABC'}, '... akce cte hodnotu pres getParam');
    is_deeply($x->{'fields'}, {}, '... zadne chyby poli');

    $from = loglen();
    $x = call('val', body => '{"code":"abc"}');
    is($x->{'ret'}, 400, 'validace: akce json bez atributu error -> 400');
    is($x->{'reason'}, 'validation', '... duvod validation');
    is_deeply($x->{'fields'}, {code => ['error_code']}, '... chyba je prirazena parametru');
    unlike(logtail($from), qr/\[E\]/, '... v logu neni [E] (odmitnuty vstup neni chyba webu)');

    $x = call('val', body => '{"jine":"x"}');
    is($x->{'ret'}, 400, 'validace: chybejici povinny parametr -> 400');
    is_deeply($x->{'fields'}, {code => ['error_exist__code']}, '... chyba error_exist__<parametr> u parametru');
    is(calls('val'), $n + 1, '... akce se pri chybe nevolala');

    $C->{'pwe'}->{'strict_validation'} = 0;
    $x = call('val', body => '{"code":"abc"}');
    is($x->{'ret'}, 400, 'validace: akce json vraci 400 i s pwe.strict_validation = 0');
    $C->{'pwe'}->{'strict_validation'} = 1;

    # s atributem error rozhoduje metoda stranky
    $x = call('vale', body => '{"code":"1"}');
    ok(!defined($x->{'ret'}), 'validace: s atributem error se zavola chybova metoda');
    is($x->{'status'}, 422, '... a ta urci stav odpovedi');
    is_deeply($x->{'json'}, {errors => ['error_code'], fields => {code => ['error_code']}, code => ['error_code'], none => []}, '... getFieldErrors() a getFieldErrors($parametr)');
    is(calls('vale'), 0, '... akce se nevolala');

    $x = call('val', body => '{"code":"ABC"}');
    is_deeply($x->{'fields'}, {}, 'validace: chyby poli se neprenaseji do dalsiho requestu');

    # chyby poli doplnene akci
    $x = call('adderr', body => '{}');
    is($x->{'ret'}, 400, 'addFieldError: akce vraci 400');
    is_deeply($x->{'fields'}, {password => ['error_login', 'error_locked']}, '... klic se k parametru neprida dvakrat, prazdny parametr a undef se ignoruji');
    begin('default');
    is_deeply($U->getFieldErrors(), {}, 'getFieldErrors: novy request zacina bez chyb');
    is_deeply($U->getFieldErrors('password'), [], '... i pro jednotlivy parametr');
    $U->setFieldErrors('neni hash');
    is_deeply($U->getFieldErrors(), {}, 'setFieldErrors: jina hodnota nez hash = zadne chyby');
    PWE::TestEnv::finish($E);

    # CSRF ma prednost pred telem, token jde hlavickou
    $C->{'http'}->{'csrf_check'} = 1;
    $x = call('echo', body => 'neni json', type => 'text/plain');
    is($x->{'ret'}, 403, 'poradi: bez tokenu proti CSRF -> 403 (drive nez kontrola tela)');
    is($x->{'reason'}, 'csrf', '... duvod csrf');
    $x = call('echo', body => '{"csrf_token":"' . ('0' x 32) . '"}');
    is($x->{'ret'}, 403, 'poradi: token v tele JSON se necte (kontrola CSRF je pred prevodem tela)');
    {
        begin('echo', body => '{"a":1}');
        my $token = $U->csrfToken();
        my $sid   = $U->getSid();
        PWE::TestEnv::finish($E);
        $x = call('echo', body => '{"a":1}', sid => $sid, env => {HTTP_X_CSRF_TOKEN => $token});
        ok(!defined($x->{'ret'}), 'poradi: s tokenem v hlavicce X-CSRF-Token akce json projde');
        is_deeply($x->{'json'}->{'params'}->{'a'}, ['1'], '... a dostane parametry z tela');
    }
    $C->{'http'}->{'csrf_check'} = 0;

    # limit pokusu podle klice z tela JSON
    my %ip = (env => {REMOTE_ADDR => '198.51.100.9'});
    call('thr', %ip, body => '{"login":"alice"}') for (1 .. 2);
    $x = call('thr', %ip, body => '{"login":"alice"}');
    is($x->{'ret'}, 429, 'limit pokusu: by => param:login pocita podle klice z tela JSON');
    is($x->{'reason'}, 'throttle', '... duvod throttle');
    $x = call('thr', %ip, body => '{"login":"bob"}');
    ok(!defined($x->{'ret'}), '... jiny login ma vlastni pocitadlo');
    $n = calls('thr');
    call('thr', %ip, body => '{"login":"carol"') for (1 .. 5);
    $x = call('thr', %ip, body => '{"login":"carol"}');
    ok(!defined($x->{'ret'}), 'limit pokusu: requesty s neplatnym telem se do limitu nepocitaji (konci 400 pred pocitadlem)');
    is(calls('thr'), $n + 1, '... a akci nezavolaly');
}

# =====================================================================================================
# D. $WEB->printJson a $WEB->addResponseHeader
# =====================================================================================================
{
    begin('default');
    my ($out, $ret) = PWE::TestEnv::capture(sub { return $W->printJson({ok => \1, text => $CZ, n => 0 + '3'}); });
    my $r = parse_response($out);
    ok(!defined($ret), 'printJson: vraci undef');
    is($r->{'status'}, 200, '... stav 200');
    is($r->{'headers'}->{'content-type'}, 'application/json; charset=UTF-8', '... Content-Type application/json');
    like($r->{'headers'}->{'cache-control'}, qr/no-store/, '... odpoved se neuklada do cache');
    is($r->{'headers'}->{'x-content-type-options'}, 'nosniff', '... s bezpecnostnimi hlavickami');
    is($r->{'body'}, '{"n":3,"ok":true,"text":"' . $CZ . '"}', '... telo je JSON v UTF-8');
    ok($W->isOutputStarted(), '... odpoved je rozepsana');
    PWE::TestEnv::finish($E);

    begin('default');
    ($out, $ret) = PWE::TestEnv::capture(sub { return $W->printJson([1, 2], status => 201, headers => {'Location' => '/?page=js&func=open', 'X-Total' => 2}, cache => 60); });
    $r = parse_response($out);
    is($r->{'status'}, 201, 'printJson: volba status');
    is($r->{'headers'}->{'location'}, '/?page=js&func=open', '... volba headers');
    is($r->{'headers'}->{'x-total'}, 2, '... vice hlavicek');
    like($r->{'headers'}->{'cache-control'}, qr/max-age=60/, '... volba cache');
    is($r->{'body'}, '[1,2]', '... pole');
    PWE::TestEnv::finish($E);

    begin('default');
    ($out, $ret) = PWE::TestEnv::capture(sub { return $W->printJson({x => 1}, type => 'html'); });
    like($out, qr{^Content-Type: application/json}m, 'printJson: typ odpovedi volbou zmenit nejde');
    PWE::TestEnv::finish($E);

    begin('default');
    my $from = loglen();
    ($out, $ret) = PWE::TestEnv::capture(sub { return $W->printJson({c => sub { 1 }}); });
    is($ret, 500, 'printJson: neprevoditelna data -> 500');
    is($out, '', '... nic nevytiskne');
    ok(!$W->isOutputStarted(), '... odpoved neni rozepsana (engine posle chybovou odpoved)');
    like(logtail($from), qr/\[E\][^\n]*printJson: data nejdou prevest na JSON/, '... zaznam [E] v logu');
    PWE::TestEnv::finish($E);

    # addResponseHeader
    begin('default');
    $W->addResponseHeader('X-One', 'a');
    $W->addResponseHeader('X-Two', 'b');
    $W->addResponseHeader('x-one', 'c');
    $W->addResponseHeader('X-Gone', 'd');
    $W->addResponseHeader('X-Gone', undef);
    $W->addResponseHeader('Bad Name', 'x');
    $W->addResponseHeader("X-Inject", "a\r\nSet-Cookie: zly=1");
    $W->addResponseHeader('Content-Type', 'text/evil');
    $W->addResponseHeader('X-Empty', '');
    $W->addResponseHeader('X-Ref', ['a']);
    ($out) = PWE::TestEnv::capture(sub { $W->printHttpHeader('type' => 'json'); });
    $r = parse_response($out . "\n");
    is($r->{'headers'}->{'x-one'}, 'c', 'addResponseHeader: stejny nazev podruhe nahradi hodnotu (bez ohledu na velikost pismen)');
    is(scalar(() = $out =~ /^x-one:/mig), 1, '... hlavicka je v odpovedi jednou');
    is($r->{'headers'}->{'x-two'}, 'b', 'addResponseHeader: druha hlavicka');
    ok(!exists($r->{'headers'}->{'x-gone'}),  'addResponseHeader: undef hlavicku odebere');
    ok(!exists($r->{'headers'}->{'x-empty'}), 'addResponseHeader: prazdna hodnota se neposila');
    ok(!exists($r->{'headers'}->{'x-ref'}),   'addResponseHeader: reference se neposila');
    unlike($out, qr/Bad Name/, 'addResponseHeader: neplatny nazev se ignoruje');
    unlike($out, qr/^Set-Cookie: zly/m, 'addResponseHeader: novy radek v hodnote hlavicku nepodstrci');
    is($r->{'headers'}->{'content-type'}, 'application/json; charset=UTF-8', 'addResponseHeader: hlavicku, kterou odpoved ma, neprepise');
    ($out) = PWE::TestEnv::capture(sub { $W->printHttpHeader('type' => 'json', 'headers' => {'X-Two' => 'jina'}); });
    like($out, qr/^X-Two: jina$/m, 'addResponseHeader: volba headers jednoho volani ma prednost');
    is(scalar(() = $out =~ /^X-Two:/mg), 1, '... a hlavicka je v odpovedi jednou');
    like($out, qr/^x-one: c$/m, 'addResponseHeader: plati pro kazde dalsi volani printHttpHeader v requestu');
    PWE::TestEnv::finish($E);

    begin('default');
    ($out) = PWE::TestEnv::capture(sub { $W->printHttpHeader('type' => 'json'); });
    unlike($out, qr/^x-(?:one|two):/mi, 'addResponseHeader: dalsi request hlavicky predchoziho nema');
    PWE::TestEnv::finish($E);
}

# =====================================================================================================
# E. corsHeaders
# =====================================================================================================
{
    my $APP = 'https://app.example.com';
    begin('default');

    is($P->corsHeaders('js', 'echo', $APP, 0), undef, 'cors: akce bez atributu nema zadne hlavicky');
    is($P->corsHeaders('js', 'nocors', $APP, 0), undef, 'cors: atribut s nepravdivou hodnotou');
    is($P->corsHeaders('nic', 'open', $APP, 0), undef, 'cors: neznama stranka');
    is($P->corsHeaders('js', undef, $APP, 0), undef, 'cors: akce undef');

    is_deeply($P->corsHeaders('js', 'open', $APP, 0), {'Vary' => 'Origin', 'Access-Control-Allow-Origin' => $APP}, 'cors: povoleny puvod z conf http.cors');
    is_deeply($P->corsHeaders('js', 'open', 'HTTPS://APP.EXAMPLE.COM', 0), {'Vary' => 'Origin', 'Access-Control-Allow-Origin' => 'HTTPS://APP.EXAMPLE.COM'}, 'cors: velikost pismen puvodu nerozhoduje');
    foreach my $o ('https://evil.example.com', 'http://app.example.com', 'https://app.example.com:8443', 'https://app.example.com.evil.cz', undef, '', 'null', 'https://app.example.com/', "https://app.example.com\r\nX: 1", ['x'], 'app.example.com') {
        is_deeply($P->corsHeaders('js', 'open', $o, 0), {'Vary' => 'Origin'}, 'cors: jiny, chybejici nebo neplatny puvod dostane jen Vary: Origin');
    }

    is_deeply(
        $P->corsHeaders('js', 'open', $APP, 1),
        {'Vary' => 'Origin', 'Access-Control-Allow-Origin' => $APP, 'Access-Control-Allow-Methods' => 'GET, HEAD, POST, PUT, PATCH', 'Access-Control-Allow-Headers' => 'Content-Type, X-CSRF-Token', 'Access-Control-Max-Age' => 600},
        'cors: predbezny dotaz - metody akce bez atributu method jsou vsechny, ktere engine prijima'
    );
    is($P->corsHeaders('js', 'val', $APP, 1)->{'Access-Control-Allow-Methods'}, 'POST', 'cors: predbezny dotaz - metody podle atributu method');
    is_deeply($P->corsHeaders('js', 'open', 'https://evil.example.com', 1), {'Vary' => 'Origin'}, 'cors: predbezny dotaz z jineho puvodu nedostane nic');

    # hvezdicka
    is_deeply($P->corsHeaders('js', 'star', 'https://kdokoli.example.org', 0), {'Vary' => 'Origin', 'Access-Control-Allow-Origin' => '*'}, 'cors: origins * povoli kohokoli hvezdickou');
    is_deeply($P->corsHeaders('js', 'star', $APP, 0), {'Vary' => 'Origin', 'Access-Control-Allow-Origin' => '*'}, 'cors: vlastni nastaveni akce nahrazuje seznam z konfigurace');

    # hvezdicka s credentials: jen vyjmenovany puvod
    is_deeply($P->corsHeaders('js', 'cred', 'https://kdokoli.example.org', 0), {'Vary' => 'Origin'}, 'cors: * s credentials nepovoli nevyjmenovany puvod');
    is_deeply(
        $P->corsHeaders('js', 'cred', $APP, 0),
        {'Vary' => 'Origin', 'Access-Control-Allow-Origin' => $APP, 'Access-Control-Allow-Credentials' => 'true', 'Access-Control-Expose-Headers' => 'X-Total'},
        'cors: vyjmenovany puvod s credentials dostane svuj puvod (ne hvezdicku), Allow-Credentials a Expose-Headers'
    );
    is_deeply(
        $P->corsHeaders('js', 'cred', $APP, 1),
        {
            'Vary' => 'Origin', 'Access-Control-Allow-Origin' => $APP, 'Access-Control-Allow-Credentials' => 'true', 'Access-Control-Expose-Headers' => 'X-Total',
            'Access-Control-Allow-Methods' => 'POST', 'Access-Control-Allow-Headers' => 'Content-Type', 'Access-Control-Max-Age' => 60
        },
        'cors: predbezny dotaz s vlastnimi methods, headers a max_age'
    );

    # seznam puvodu jako retezec
    is($P->corsHeaders('js', 'own', 'https://one.example.com', 0)->{'Access-Control-Allow-Origin'}, 'https://one.example.com', 'cors: origins jako retezec oddeleny carkou');
    is($P->corsHeaders('js', 'own', 'https://two.example.com:8443', 0)->{'Access-Control-Allow-Origin'}, 'https://two.example.com:8443', '... puvod s portem');
    is_deeply($P->corsHeaders('js', 'own', $APP, 0), {'Vary' => 'Origin'}, '... puvod z konfigurace u akce s vlastnim seznamem neplati');

    # konfigurace bez puvodu nepovoli nic
    my $keep = $C->{'http'}->{'cors'};
    foreach my $conf (undef, {}, 'retezec', {origins => []}, {origins => undef}) {
        $C->{'http'}->{'cors'} = $conf;
        is_deeply($P->corsHeaders('js', 'open', $APP, 0), {'Vary' => 'Origin'}, 'cors: bez seznamu puvodu v konfiguraci se nepovoli nikdo');
    }
    $C->{'http'}->{'cors'} = {origins => [$APP], credentials => 1, max_age => 'abc'};
    is($P->corsHeaders('js', 'open', $APP, 1)->{'Access-Control-Allow-Credentials'}, 'true', 'cors: credentials z konfigurace');
    is($P->corsHeaders('js', 'open', $APP, 1)->{'Access-Control-Max-Age'}, 600, 'cors: neplatne max_age = vychozi 600');
    $C->{'http'}->{'cors'} = $keep;

    PWE::TestEnv::finish($E);
}

# =====================================================================================================
# F. cely engine (pwe.fcgi jako jednorazove CGI)
# =====================================================================================================
{
    my $cgi = sub {
        my (%o) = @_;
        my ($out, $err) = run_cgi($WEB, core => $ROOT, loglevel => 3, %o);
        my $r = parse_response($out);
        return {%{$r}, raw => $out, log => $err, json => Libs::Json::decode($r->{'body'})};
    };
    my %J = (type => 'application/json');

    my $x = $cgi->(query => 'page=js&func=echo', post => '{"name":"' . $CZ . '","tags":["a","b"],"n":5}', %J);
    is($x->{'status'}, 200, 'CGI: POST s telem JSON -> 200');
    is($x->{'headers'}->{'content-type'}, 'application/json; charset=UTF-8', '... odpoved application/json');
    is_deeply($x->{'json'}->{'params'}, {name => [$CZ], tags => ['a', 'b'], n => ['5']}, '... klice tela jsou parametry, POSTDATA mezi nimi neni');
    is_deeply($x->{'json'}->{'body'}, {name => $CZ, tags => ['a', 'b'], n => 5}, '... cele telo v getJsonBody (UTF-8 beze zmeny)');
    unlike($x->{'log'}, qr/\[E\]/, '... bez chyby v logu');
    unlike($x->{'log'}, qr/POSTDATA|\Q$CZ\E/, '... telo requestu se nezapisuje do logu');

    $x = $cgi->(query => 'page=js&func=num&n=42&t=x', method => 'GET');
    is($x->{'body'}, '{"float":1.5,"list":[1,"dva",[3]],"no":false,"nothing":null,"number":42,"string":"42","text":"x","yes":true}', 'CGI: printJson - cisla, retezce, true/false/null, vnorena pole');

    $x = $cgi->(query => 'page=js&func=site&t=' . join('', map { sprintf('%%%02X', ord($_)) } split(//, $CZ)));
    is($x->{'status'}, 200, 'CGI: printJson pres vzhled (Site) -> 200');
    is_deeply($x->{'json'}, {site => 'Sites::Default::Default', text => $CZ}, '... metodu ma kazdy vzhled, text z requestu projde beze zmeny');
    is($x->{'headers'}->{'x-total'}, 3, '... vcetne volby headers');

    # chybove odpovedi akce json jsou JSON
    $x = $cgi->(query => 'page=js&func=echo', post => 'a=1');
    is($x->{'status'}, 415, 'CGI: formular na akci json -> 415');
    is($x->{'headers'}->{'content-type'}, 'application/json; charset=UTF-8', '... chybova odpoved je JSON');
    is_deeply($x->{'json'}, {error => {status => 415, message => 'Unsupported Media Type', reason => 'json'}}, '... { error: { status, message, reason } }');
    unlike($x->{'body'}, qr/<html|<!DOCTYPE/i, '... bez chybove stranky HTML');
    like($x->{'log'}, qr/Page printed [^\n]*page:js func:echo result:'415/, '... radek requestu s kodem 415');
    unlike($x->{'log'}, qr/\[E\]/, '... bez [E] v logu');

    $x = $cgi->(query => 'page=js&func=echo', post => '{"a":', %J);
    is($x->{'status'}, 400, 'CGI: neplatny JSON -> 400');
    is_deeply($x->{'json'}, {error => {status => 400, message => 'Bad Request', reason => 'json'}}, '... chybova odpoved JSON');

    $x = $cgi->(query => 'page=js&func=echo', post => '{"a":"' . ('x' x 100) . '"}', %J, env => {PWE_CONF_pwe_json_max => 64});
    is($x->{'status'}, 413, 'CGI: telo nad pwe.json_max -> 413');
    is_deeply($x->{'json'}, {error => {status => 413, message => 'Content Too Large', reason => 'json'}}, '... chybova odpoved JSON');

    $x = $cgi->(query => 'page=js&func=val', post => '{"code":"x1"}', %J);
    is($x->{'status'}, 400, 'CGI: chyba validace akce json -> 400');
    is_deeply($x->{'json'}, {error => {status => 400, message => 'Bad Request', reason => 'validation', fields => {code => ['error_code']}}}, '... s chybami podle parametru (fields)');
    unlike($x->{'log'}, qr/\[E\]/, '... bez [E] v logu');
    $x = $cgi->(query => 'page=js&func=val', post => '{}', %J);
    is_deeply($x->{'json'}->{'error'}->{'fields'}, {code => ['error_exist__code']}, 'CGI: chybejici povinny klic tela');
    $x = $cgi->(query => 'page=js&func=val', post => '{"code":"ABC"}', %J);
    is($x->{'status'}, 201, 'CGI: platny vstup -> stav z printJson (201)');
    is_deeply($x->{'json'}, {ok => 1, code => 'ABC'}, '... a data akce');

    $x = $cgi->(query => 'page=js&func=vale', post => '{"code":"x"}', %J);
    is($x->{'status'}, 422, 'CGI: s atributem error odpovida chybova metoda stranky (422)');
    is_deeply($x->{'json'}->{'fields'}, {code => ['error_code']}, '... a ma chyby poli z $USER->getFieldErrors()');

    $x = $cgi->(query => 'page=js&func=adderr', post => '{}', %J);
    is_deeply($x->{'json'}, {error => {status => 400, message => 'Bad Request', fields => {password => ['error_login', 'error_locked']}}}, 'CGI: kod vraceny akci + addFieldError -> fields bez reason');

    $x = $cgi->(query => 'page=js&func=code&c=404');
    is($x->{'status'}, 404, 'CGI: akce json vraci 404');
    is_deeply($x->{'json'}, {error => {status => 404, message => 'Not Found'}}, '... JSON bez reason a fields');
    foreach my $pair ([409, 'Conflict'], [410, 'Gone'], [422, 'Unprocessable Content'], [402, 'Payment Required'], [504, 'Gateway Timeout']) {
        $x = $cgi->(query => "page=js&func=code&c=$pair->[0]");
        is_deeply($x->{'json'}, {error => {status => $pair->[0], message => $pair->[1]}}, "CGI: akce json vraci $pair->[0] -> text stavu '$pair->[1]'");
    }
    $x = $cgi->(query => 'page=js&func=code&c=418');
    is_deeply($x->{'json'}, {error => {status => 418, message => 'Error'}}, 'CGI: kod bez znameho textu');

    $x = $cgi->(query => 'page=js&func=echo');
    is($x->{'status'}, 405, 'CGI: GET na akci jen pro POST -> 405');
    is($x->{'headers'}->{'allow'}, 'POST, OPTIONS', '... s hlavickou Allow');
    is_deeply($x->{'json'}, {error => {status => 405, message => 'Method Not Allowed', reason => 'method'}}, '... chybova odpoved JSON');

    $x = $cgi->(query => 'page=js&func=adm', post => '{}', %J);
    is($x->{'status'}, 401, 'CGI: host na akci json pro skupinu admin -> 401');
    is_deeply($x->{'json'}, {error => {status => 401, message => 'Unauthorized', reason => 'access'}}, '... chybova odpoved JSON');

    $x = $cgi->(query => 'page=js&func=boom', post => '{}', %J);
    is($x->{'status'}, 500, 'CGI: akce json spadla -> 500');
    is($x->{'json'}->{'error'}->{'status'}, 500, '... chybova odpoved JSON');
    is($x->{'json'}->{'error'}->{'message'}, 'Internal Server Error', '... s obecnym textem');
    unlike($x->{'body'}, qr/schvalne spadla/, '... text vyjimky se klientovi neposila');
    like($x->{'log'}, qr/\[E\][^\n]*schvalne spadla/, '... je v logu');

    $x = $cgi->(query => 'page=js&func=bad');
    is($x->{'status'}, 500, 'CGI: printJson s neprevoditelnymi daty -> 500');
    is($x->{'json'}->{'error'}->{'status'}, 500, '... chybova odpoved JSON');

    $x = $cgi->(query => 'page=js&func=late');
    is($x->{'body'}, '{"partial":', 'CGI: chybovy kod po rozepsane odpovedi -> druha odpoved se nepripojuje');
    like($x->{'log'}, qr/\[E\][^\n]*Response already started/, '... zaznam [E] v logu');

    # limit pokusu: 429 s retry_after
    my %ip = (env => {REMOTE_ADDR => '203.0.113.77'});
    $cgi->(query => 'page=js&func=thr', post => '{"login":"dave"}', %J, %ip) for (1 .. 2);
    $x = $cgi->(query => 'page=js&func=thr', post => '{"login":"dave"}', %J, %ip);
    is($x->{'status'}, 429, 'CGI: limit pokusu na akci json -> 429');
    like($x->{'headers'}->{'retry-after'} || '', qr/\A[0-9]+\z/, '... hlavicka Retry-After');
    is($x->{'json'}->{'error'}->{'reason'}, 'throttle', '... reason throttle');
    is($x->{'json'}->{'error'}->{'retry_after'}, $x->{'headers'}->{'retry-after'}, '... retry_after v tele = hlavicka');
    is($x->{'json'}->{'error'}->{'message'}, 'Too Many Requests', '... text stavu');

    # stranka a akce mimo JSON: chybova stranka HTML jako dosud
    $x = $cgi->(query => 'page=js&func=neexistuje');
    is($x->{'status'}, 404, 'CGI: neznama akce -> 404');
    unlike($x->{'headers'}->{'content-type'} || '', qr/json/, '... chybova stranka neni JSON (akce atribut json nema)');
    $x = $cgi->(query => 'page=js&func=raw', post => '{"b":2}', %J);
    is($x->{'body'}, 'raw error= keys=b postdata=1', 'CGI: akce bez atributu json cte telo pres getJsonBody sama');

    # PUT
    $x = $cgi->(query => 'page=js&func=put', post => '{"id":7}', %J, method => 'PUT');
    is($x->{'status'}, 200, 'CGI: PUT s telem JSON -> 200');
    is_deeply($x->{'json'}->{'params'}, {id => ['7']}, '... klice tela jsou parametry, PUTDATA mezi nimi neni');
    is($x->{'json'}->{'method'}, 'PUT', '... metoda requestu');
    $x = $cgi->(query => 'page=js&func=put', post => '{"id":8}', %J, method => 'PATCH');
    is_deeply($x->{'json'}->{'params'}, {id => ['8']}, 'CGI: PATCH s telem JSON');
    $x = $cgi->(query => 'page=js&func=put', post => '{"id":7}', %J);
    is($x->{'status'}, 405, 'CGI: POST na akci pro PUT a PATCH -> 405');
    is($x->{'headers'}->{'allow'}, 'PUT, PATCH, OPTIONS', '... s hlavickou Allow');

    # CSRF: token hlavickou X-CSRF-Token
    my %csrf = (PWE_CONF_http_csrf_check => 1);
    $x = $cgi->(query => 'page=js&func=token', env => {%csrf});
    my $token = $x->{'json'}->{'token'};
    my ($cookie) = ($x->{'raw'} =~ /^Set-Cookie:\s*(PWE-T39=[^;\s]+)/mi);
    like($token, qr/\A[0-9a-f]{32}\z/, 'CGI: token proti CSRF z akce stranky');
    ok(defined($cookie), '... a cookie session');
    $x = $cgi->(query => 'page=js&func=echo', post => '{"a":1}', %J, cookie => $cookie, env => {%csrf});
    is($x->{'status'}, 403, 'CGI: POST JSON bez tokenu -> 403');
    is_deeply($x->{'json'}, {error => {status => 403, message => 'Forbidden', reason => 'csrf'}}, '... chybova odpoved JSON s reason csrf');
    $x = $cgi->(query => 'page=js&func=echo', post => '{"a":1}', %J, cookie => $cookie, env => {%csrf, HTTP_X_CSRF_TOKEN => $token});
    is($x->{'status'}, 200, 'CGI: POST JSON s hlavickou X-CSRF-Token -> 200');
    is_deeply($x->{'json'}->{'params'}, {a => ['1']}, '... a akce dostala parametry');

    # CORS: predbezny dotaz
    my $APP = 'https://app.example.com';
    $x = $cgi->(query => 'page=js&func=val', method => 'OPTIONS', env => {HTTP_ORIGIN => $APP, HTTP_ACCESS_CONTROL_REQUEST_METHOD => 'POST'});
    is($x->{'status'}, 204, 'CGI: predbezny dotaz OPTIONS -> 204');
    is($x->{'headers'}->{'access-control-allow-origin'},  $APP,   '... Access-Control-Allow-Origin = povoleny puvod');
    is($x->{'headers'}->{'access-control-allow-methods'}, 'POST', '... Access-Control-Allow-Methods podle atributu method');
    is($x->{'headers'}->{'access-control-allow-headers'}, 'Content-Type, X-CSRF-Token', '... Access-Control-Allow-Headers');
    is($x->{'headers'}->{'access-control-max-age'}, 600, '... Access-Control-Max-Age');
    is($x->{'headers'}->{'vary'},  'Origin',        '... Vary: Origin');
    is($x->{'headers'}->{'allow'}, 'POST, OPTIONS', '... Allow');
    is($x->{'body'}, '', '... bez tela');
    ok(!defined($x->{'headers'}->{'set-cookie'}), '... a bez session');

    $x = $cgi->(query => 'page=js&func=val', method => 'OPTIONS', env => {HTTP_ORIGIN => 'https://evil.example.com'});
    is($x->{'status'}, 204, 'CGI: predbezny dotaz z jineho puvodu -> 204');
    ok(!defined($x->{'headers'}->{'access-control-allow-origin'}), '... bez Access-Control-Allow-Origin (prohlizec request neposle)');
    is($x->{'headers'}->{'vary'}, 'Origin', '... Vary: Origin');

    $x = $cgi->(query => 'page=js&func=echo', method => 'OPTIONS', env => {HTTP_ORIGIN => $APP});
    is($x->{'status'}, 204, 'CGI: OPTIONS na akci bez atributu cors -> 204');
    ok(!defined($x->{'headers'}->{'access-control-allow-origin'}) && !defined($x->{'headers'}->{'vary'}), '... bez hlavicek CORS');

    # CORS: vlastni request
    $x = $cgi->(query => 'page=js&func=val', post => '{"code":"ABC"}', %J, env => {HTTP_ORIGIN => $APP});
    is($x->{'status'}, 201, 'CGI: request z povoleneho puvodu -> odpoved akce');
    is($x->{'headers'}->{'access-control-allow-origin'}, $APP, '... s Access-Control-Allow-Origin');
    is($x->{'headers'}->{'vary'}, 'Origin', '... a Vary: Origin');
    ok(!defined($x->{'headers'}->{'access-control-allow-methods'}), '... hlavicky predbezneho dotazu v ni nejsou');

    $x = $cgi->(query => 'page=js&func=val', post => '{"code":"x"}', %J, env => {HTTP_ORIGIN => $APP});
    is($x->{'status'}, 400, 'CGI: chybova odpoved akce s cors');
    is($x->{'headers'}->{'access-control-allow-origin'}, $APP, '... ma hlavicky CORS take (skript ciziho puvodu chybu precte)');

    $x = $cgi->(query => 'page=js&func=val', post => '{"code":"ABC"}', %J, env => {HTTP_ORIGIN => 'https://evil.example.com'});
    is($x->{'status'}, 201, 'CGI: request z jineho puvodu engine neodmita (branou je prohlizec)');
    ok(!defined($x->{'headers'}->{'access-control-allow-origin'}), '... ale odpoved nema Access-Control-Allow-Origin');
    is($x->{'headers'}->{'vary'}, 'Origin', '... jen Vary: Origin');

    $x = $cgi->(query => 'page=js&func=val', post => '{"code":"ABC"}', %J);
    ok(!defined($x->{'headers'}->{'access-control-allow-origin'}), 'CGI: request bez hlavicky Origin nema Access-Control-Allow-Origin');

    $x = $cgi->(query => 'page=js&func=cred', env => {HTTP_ORIGIN => $APP});
    is($x->{'headers'}->{'access-control-allow-credentials'}, 'true',    'CGI: credentials -> Access-Control-Allow-Credentials');
    is($x->{'headers'}->{'access-control-expose-headers'},    'X-Total', '... a Access-Control-Expose-Headers');
    $x = $cgi->(query => 'page=js&func=star', env => {HTTP_ORIGIN => 'https://kdokoli.example.org'});
    is($x->{'headers'}->{'access-control-allow-origin'}, '*', 'CGI: origins * -> Access-Control-Allow-Origin: *');

    $x = $cgi->(query => 'page=js&func=default', env => {HTTP_ORIGIN => $APP});
    ok(!defined($x->{'headers'}->{'access-control-allow-origin'}) && !defined($x->{'headers'}->{'vary'}), 'CGI: akce bez atributu cors hlavicky CORS nema');
}

done_testing();
