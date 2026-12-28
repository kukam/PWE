#!/usr/bin/env perl
# Formulare, zpravy a log:
#   A. Libs::Log: auditni zaznam, zaznam requestu, format JSON
#   B. cely engine: stav a doba v zaznamu requestu, hlavicka X-Request-Id, log v JSON
#   C. zpravy s urovnemi ($WEB->addMessage): vykresleni, presmerovani, AJAX, session v databazi
#   D. pole formulare (templates/form_field.html): hodnoty, chyby, atributy, escapovani
use strict;
use warnings;

use Test::More;
use FindBin;
use File::Temp qw(tempdir);
use lib "$FindBin::Bin/lib";
use lib "$FindBin::Bin/../tools/lib";
use PWE::TestEnv;
use PWE::TestWeb;

plan skip_all => 'chybi Template / CGI::Fast / JSON (spust v kontejneru: make test)' unless (eval { require Template; require CGI::Fast; require JSON; require PWE::ToolEnv; 1 });
PWE::ToolEnv->import(qw(run_cgi parse_response));

my $ROOT = PWE::TestEnv::root();
my $TMP  = tempdir('pwe-t46-XXXXXX', TMPDIR => 1, CLEANUP => 1);

sub slurp { return PWE::TestWeb::slurp(@_); }

my $PAGE = <<'PAGE';
package Pages::fm::fm;

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

sub new {
    my ($class, $self, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI = $dbi; $LOG = $log; $CONF = $conf; $USER = $user;
    $WEB = $web; $VALIDATE = $validate; $ENTITIES = $entities;

    $self->{'func'}->{$_} = [] foreach (qw(default own404 late audit msgs both go show ajax form save custom leak));

    $self->{'method'}->{'save'}  = ['POST'];
    $self->{'error'}->{'save'}   = 'error';
    $self->{'defined'}->{'save'} = {parameters => ['email']};
    $self->{'rules'}->{'save'}->{'email'} = [['is_email', 'error_email', 'parameter']];
    $self->{'rules'}->{'save'}->{'note'}  = [['is_regx', 'error_note', 'parameter', qr/\A[a-z ]*\z/]];

    bless $self, $class;
    return $self;
}

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
}

sub out { my ($text) = @_; $WEB->printHttpHeader('type' => 'plain'); print $text; return; }

sub layout {
    my ($main, %tmpl) = @_;
    $WEB->setIDP("fm");
    $WEB->printHttpHeader();
    $WEB->printHtmlLayout(html_main => $main, %tmpl);
    return;
}

sub default { return out("FUNC default"); }
sub own404  { $WEB->printHttpHeader('type' => 'plain', 'status' => 404); print "NENI"; return; }
sub late    { $WEB->printHttpHeader('type' => 'plain'); print "ZACATEK"; return 404; }

sub audit {
    $LOG->audit('order.delete', id => 17, password => 'tajne', reason => "na zadost\nx", items => [1, 2]);
    $USER->setUid(42);
    $LOG->audit('prihlaseni <x>');
    $LOG->audit('export', uid => 7, 'divny klic' => 'a"b');
    $LOG->info("bezny zaznam");
    return out("AUDIT");
}

sub msgs {
    $WEB->addMessage(level => 'success', key => 'ok_saved', vars => {nazev => '<b>Jana</b> & spol.'});
    $WEB->addMessage(level => 'warning', text => 'a < b & "c"', title => 'Pozor <x>');
    $WEB->addMessage(level => 'error', key => ['e_one', 'e_two', 'neni_v_rb']);
    $WEB->addMessage(key => 'info_plain');
    $WEB->addMessage(level => 'ruzova', text => 'neznama uroven');
    my $none = $WEB->addMessage(level => 'info');
    return layout("Pages/fm/show.html", none => $none);
}

sub both {
    $WEB->setMessenger('<p id="stara">STARA [% co | html %]</p>', co => '<&>');
    $WEB->addMessage(level => 'info', text => 'NOVA');
    return layout("Pages/fm/show.html");
}

sub go {
    $WEB->addMessage(level => 'success', text => 'Ulozeno pred presmerovanim');
    $WEB->addMessage(level => 'info',    text => 'Druha zprava');
    $WEB->redirect($WEB->url(page => 'fm', func => 'show'));
    return;
}

sub show { return layout("Pages/fm/show.html"); }

sub ajax {
    $WEB->addMessage(level => 'danger', text => 'Chyba v AJAX');
    $WEB->printHttpHeader('type' => 'ajax');
    $WEB->printAjaxLayout(ajax_id => ['box'], ajax_html => ['<b>box</b>']);
    return;
}

my @COUNTRIES = ({value => 'cz', label => "\xc4\x8cesko"}, {value => 'sk', label => 'Slovensko'}, {value => 'a"b', label => '<Jine>'});

sub form {
    my ($self, %more) = @_;
    return layout("Pages/fm/form.html", countries => \@COUNTRIES, note_default => "vychozi\ntext", %more);
}

sub save {
    my $self = shift;
    $WEB->addMessage(level => 'success', key => 'ok_saved', vars => {nazev => $USER->getParam('email', 0, '')});
    return $self->form();
}

sub error {
    my ($self, $errors) = @_;
    return $self->form();
}

sub custom {
    my $self = shift;
    $USER->addFieldError('password', 'error_password_wrong');
    $USER->addFieldError('agree',    'error_agree');
    $USER->addFieldError('note',     'neni_v_rb');
    return $self->form();
}

sub leak {
    my $self = shift;
    return $self->form(value => 'LEAKVALUE', type => 'hidden', class => 'LEAKCLASS', required => 1, placeholder => 'LEAKPH', label => 'LEAKLABEL', id => 'LEAKID', help => 'LEAKHELP');
}

1;
PAGE

my $RB = <<"RB";
[% SET rb.fm.title = "T46" %]
[% SET rb.msg.ok_saved = "Ulo\xc5\xbeeno: <em>%{nazev}</em>" %]
[% SET rb.msg.e_one = "Prvn\xc3\xad chyba" %]
[% SET rb.msg.e_two = "Druh\xc3\xa1 <strong>chyba</strong>" %]
[% SET rb.msg.info_plain = "Jen informace" %]
[% SET rb.msg.error_email = "Neplatn\xc3\xbd <b>e-mail</b>" %]
[% SET rb.msg.error_exist__email = "E-mail je povinn\xc3\xbd" %]
[% SET rb.msg.error_note = "Jen mal\xc3\xa1 p\xc3\xadsmena" %]
[% SET rb.msg.error_password_wrong = "\xc5\xa0patn\xc3\xa9 heslo" %]
[% SET rb.msg.error_agree = "Bez souhlasu to nejde" %]

RB

my $FORM = <<'TMPL';
[% PROCESS templates/resource_bundle.tmpl %]
<form id="f" method="post" action="[% script_name %]">
[% INCLUDE templates/form_field.html field={ name='email' type='email' label='E-mail' required=1 placeholder='a@b.cz' help='Kam odpovime' autocomplete='email' } %]
[% INCLUDE templates/form_field.html field={ name='password' type='password' label='Heslo' value='predvyplneno' } %]
[% INCLUDE templates/form_field.html field={ name='note' type='textarea' label='Poznamka' rows=4 value=note_default } %]
[% INCLUDE templates/form_field.html field={ name='country' type='select' label='Stat' options=countries empty='-- vyber --' value='sk' } %]
[% INCLUDE templates/form_field.html field={ name='size' type='select' options=['S', 'M', 'L'] } %]
[% INCLUDE templates/form_field.html field={ name='agree' type='checkbox' label_html='Souhlas s <a href="/x">podminkami</a>' checked=1 } %]
[% INCLUDE templates/form_field.html field={ name='news' type='checkbox' label='Novinky' value='yes' } %]
[% INCLUDE templates/form_field.html field={ name='x"y<z' label='<i>L</i>' value='"><script>alert(1)</script>' id='moje"id' class='col-6"x' input_class='lg"x' maxlength=5 readonly=1 disabled=1 } %]
[% INCLUDE templates/form_field.html field={ name='plain' } %]
[% INCLUDE templates/form_field.html field={ name='tag' type='checkbox' value='a' label='A' id='tag-a' } %]
[% INCLUDE templates/form_field.html field={ name='tag' type='checkbox' value='b' label='B' id='tag-b' checked=1 } %]
[% INCLUDE templates/form_field.html field={ name='item' } %]
[% INCLUDE templates/form_field.html field={ name='keys' max=9 min=0 step=3 } %]
</form>
TMPL

my $WEB = PWE::TestWeb::create(
    "$TMP/web",
    name => 'T46',
    conf => {
        pwe  => {default_page => 'fm'},
        http => {detect_language => 0, request_id_header => 0},
        log  => {format => 'text', audit => 1, max_line_length => 16384},
    },
    files => {
        'Pages/fm/fm.pm'      => $PAGE,
        'Pages/fm/rb.tmpl'    => $RB,
        'Pages/fm/rb_EN.tmpl' => $RB,
        'Pages/fm/form.html'  => $FORM,
        'Pages/fm/show.html'  => '<p id="main">SHOW[% IF none.defined %] none=[% none %][% END %]</p>',
    },
);

sub cgi {
    my (%o) = @_;
    my ($out, $err) = run_cgi($WEB, core => $ROOT, loglevel => 3, %o);
    my $r = {%{parse_response($out)}, raw => $out, log => $err};
    $r->{'body'} =~ s/>\s+</></g if (defined($r->{'body'}));    # odsazeni mezi znackami neni predmetem testu
    return $r;
}
sub cookie_of { my ($x) = @_; return (($x->{'raw'} =~ /^Set-Cookie:\s*(PWE-T46=[^;\s]+)/mi) ? $1 : undef); }
sub count { my ($text, $re) = @_; my $n = () = $text =~ /$re/g; return $n; }

# Vraci HTML prvku formulare s danym name (input, textarea nebo select vcetne obsahu).
sub element {
    my ($html, $name) = @_;
    my $q = quotemeta($name);
    return $1 if ($html =~ /(<(?:textarea|select)\b[^>]*\bname="$q"[^>]*>.*?<\/(?:textarea|select)>)/s);
    return $1 if ($html =~ /(<input\b[^>]*\bname="$q"[^>]*>)/s);
    return '';
}

# Vraci HTML obalu pole (div s prvkem daneho id az po dalsi obal nebo konec formulare).
sub wrapper {
    my ($html, $id) = @_;
    my $q = quotemeta($id);
    return (($html =~ /(<div class="[^"]*">(?:(?!<div class="(?:mb-3|col-6)).)*?\bid="$q".*?)(?=<div class="(?:mb-3|col-6)|<\/form>)/s) ? $1 : '');
}

# =====================================================================================================
# A. Libs::Log
# =====================================================================================================
require_ok('Libs::Log')    or BAIL_OUT('Libs::Log nejde nacist');
require_ok('Libs::Config') or BAIL_OUT('Libs::Config nejde nacist');
{
    my $logfile = "${WEB}log/a.log";
    PWE::TestWeb::put($logfile, '');

    my $mklog = sub {
        my (%env) = @_;
        local %ENV = ('PATH' => ($ENV{'PATH'} || '/usr/bin:/bin'), 'PWE_CONF_pwe_home' => $WEB, 'PWE_CONF_pwe_core' => "$ROOT/", 'PWE_CONF_log_logout' => 'log/a.log', 'PWE_CONF_log_loglevel' => 4, %env);
        my $c = Libs::Config->new("$ROOT/", 'pwe.fcgi', 'conf/web.conf', 'conf/database.conf');
        my $l = Libs::Log->new($c);
        return $l;
    };
    my $lines = sub { my $t = slurp($logfile); PWE::TestWeb::put($logfile, ''); return [split(/\n/, $t)]; };

    # ---- textovy format
    my $L = $mklog->();
    $L->setRequestId('rid1');
    $L->setIP('10.1.2.3');

    $L->error("chyba \"x\"\ndruhy radek");
    my $l = $lines->();
    is(scalar(@{$l}), 1, 'text: jeden zaznam = jeden radek');
    like($l->[0], qr/\A\[[^\]]+\] 10\.1\.2\.3 \[\d+:rid1\] \[E\] main:\d+ :: chyba "x"\\ndruhy radek\z/, 'text: tvar zaznamu se nezmenil');

    is($L->audit('order.delete', id => 17, password => 'tajne', reason => "na zadost\nx", items => [1, 2], prazdne => ''), 1, 'audit vraci 1');
    $l = $lines->();
    is(scalar(@{$l}), 1, 'audit: jeden radek');
    like($l->[0], qr/ \[A\] main:\d+ :: audit event:order\.delete /, 'audit: znacka [A], volajici a nazev udalosti');
    like($l->[0], qr/ id:17 /,                 'audit: pole nazev:hodnota');
    like($l->[0], qr/ password:\*\*\*/,        'audit: tajna hodnota podle nazvu pole je ***');
    unlike($l->[0], qr/tajne/,                 'audit: heslo v zaznamu neni');
    like($l->[0], qr/ reason:"na zadost\\nx"/, 'audit: hodnota s mezerou v uvozovkach, konec radku jako \\n');
    like($l->[0], qr/ items:1,2/,              'audit: pole hodnot spojene carkou');
    like($l->[0], qr/ prazdne:""/,             'audit: prazdna hodnota v uvozovkach');
    unlike($l->[0], qr/ uid:/,                 'audit: bez prihlaseneho uzivatele neni uid');

    $L->setUser(42);
    $L->audit("zly nazev <x>\n", 'divny klic' => 'a"b\\c', uid_extra => 1);
    $l = $lines->();
    like($l->[0], qr/audit event:zly_nazev__x__ uid:42 /, 'audit: nazev udalosti jen z povolenych znaku, uid prihlaseneho uzivatele jako prvni');
    like($l->[0], qr/ divny_klic:"a\\"b\\c"/, 'audit: nazev pole ocisteny, uvozovka v hodnote escapovana');
    $L->audit('x', uid => 7);
    like($lines->()->[0], qr/audit event:x uid:7\z/, 'audit: uid predane volajicim ma prednost');
    $L->setUser(undef);
    $L->audit(undef);
    like($lines->()->[0], qr/audit event:-\z/, 'audit: bez nazvu udalosti "-"');
    $L->audit('dlouhy', text => 'x' x 500);
    like($lines->()->[0], qr/ text:x{120}\.\.\.\z/, 'audit: hodnota zkracena na 120 znaku');
    $L->audit('e' x 200);
    like($lines->()->[0], qr/audit event:e{64}\z/, 'audit: nazev udalosti nejvys 64 znaku');
    $L->audit('licha', 'jen_klic');
    like($lines->()->[0], qr/audit event:licha jen_klic:""\z/, 'audit: lichy pocet argumentu = posledni pole bez hodnoty');

    $L->setLogLevel(1);
    is($L->audit('pri urovni 1'), 1, 'audit se pise i pri urovni 1 (error)');
    is(scalar(@{$lines->()}), 1, '... zaznam je v logu');
    is($L->info("info pri urovni 1"), 0, '... info ne');
    $L->setLogLevel(0);
    is($L->audit('pri urovni 0'), 0, 'audit: uroven 0 = nic');
    is(scalar(@{$lines->()}), 0, '... log je prazdny');

    my $LA = $mklog->('PWE_CONF_log_audit' => 0);
    is($LA->audit('vypnuto'), 0, 'log.audit => 0 auditni zaznamy vypina');
    is(scalar(@{$lines->()}), 0, '... log je prazdny');

    # ---- zaznam requestu
    $L->setLogLevel(3);
    is($L->request(page => 'kosik', func => "pri\ndat", result => '200, OK', script => '/pwe.fcgi', method => 'POST', status => 200, time => 0.12345), 1, 'request vraci 1');
    $l = $lines->();
    like($l->[0], qr/ \[I\] main:\d+ :: Page printed : PID:\d+ page:kosik func:pri\\ndat result:'200, OK' script:'\/pwe\.fcgi' method:POST status:200 time:0\.123s\z/, 'request: text s vysledkem, stavem a dobou');
    $L->request(page => 'x', func => 'y', status => 'abc', time => 'zle');
    like($lines->()->[0], qr/result:'-' script:'-' method:- status:0 time:0\.000s\z/, 'request: chybejici a neplatne hodnoty');
    $L->setLogLevel(2);
    is($L->request(page => 'x', func => 'y'), 0, 'request: pri urovni warning se nepise');
    is(scalar(@{$lines->()}), 0, '... log je prazdny');

    # ---- format JSON
    my $J = $mklog->('PWE_CONF_log_format' => 'json');
    $J->setRequestId('rid2');
    $J->setIP('2001:db8::1');
    my $json = JSON->new->utf8(1);
    my $rec  = sub { my $all = $lines->(); return [map { my $d = eval { $json->decode($_) }; defined($d) ? $d : "NEPLATNY JSON: $_" } @{$all}]; };

    $J->error("chyba \"x\"\ndruhy\tradek \\ zpetne \x01 \xc5\xbelu\xc5\xa5 \xff\xfe konec");
    my $r = $rec->();
    is(scalar(@{$r}), 1, 'json: jeden zaznam = jeden radek');
    is(ref($r->[0]), 'HASH', 'json: radek je platny objekt JSON') or diag(explain($r));
    is($r->[0]->{'level'}, 'error',       'json: level');
    is($r->[0]->{'rid'},   'rid2',        'json: rid');
    is($r->[0]->{'ip'},    '2001:db8::1', 'json: ip');
    is($r->[0]->{'pid'},   $$,            'json: pid je cislo procesu');
    like($r->[0]->{'src'}, qr/\Amain:\d+\z/, 'json: src = paket:radek volajiciho');
    like($r->[0]->{'ts'}, qr/\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}[+\-]\d\d:\d\d\z/, 'json: ts s milisekundami a posunem pasma');
    ok(!exists($r->[0]->{'uid'}), 'json: bez prihlaseneho uzivatele neni uid');
    {
        my $msg = $r->[0]->{'msg'};
        utf8::encode($msg);
        is($msg, "chyba \"x\"\ndruhy\tradek \\ zpetne \x01 \xc5\xbelu\xc5\xa5 \xef\xbf\xbd\xef\xbf\xbd konec", 'json: msg nese uvozovky, konce radku, ridici znak a UTF-8; neplatne bajty jsou U+FFFD');
    }

    $J->warning("w");
    $J->info("i");
    $J->debug("d");
    $r = $rec->();
    is_deeply([map { $_->{'level'} } @{$r}], ['warning', 'info', 'debug'], 'json: urovne warning, info, debug');

    $J->info("heslo password=tajne123 a dal");
    $r = $rec->();
    unlike($r->[0]->{'msg'}, qr/tajne123/, 'json: tajne hodnoty v textu se maskuji stejne jako v textovem formatu');

    $J->setUser(42);
    $J->audit('order.delete', id => 17, password => 'tajne', reason => "na zadost");
    $r = $rec->();
    is($r->[0]->{'level'}, 'audit',        'json audit: level');
    is($r->[0]->{'event'}, 'order.delete', 'json audit: event');
    is($r->[0]->{'uid'},   '42',           'json audit: uid prihlaseneho uzivatele');
    is_deeply($r->[0]->{'fields'}, {id => '17', password => '***', reason => 'na zadost', uid => '42'}, 'json audit: pole jako objekt, tajne hodnoty ***');
    $J->setUser(undef);

    $J->request(page => 'kosik', func => 'pridat', result => '404, Not found', script => '/pwe.fcgi', method => 'GET', status => 404, time => 1.2345);
    $r = $rec->();
    is($r->[0]->{'msg'},    'request', 'json request: msg');
    is($r->[0]->{'page'},   'kosik',   'json request: page');
    is($r->[0]->{'func'},   'pridat',  'json request: func');
    is($r->[0]->{'method'}, 'GET',     'json request: method');
    is($r->[0]->{'result'}, '404, Not found', 'json request: result');
    cmp_ok($r->[0]->{'status'},      '==', 404,  'json request: status');
    cmp_ok($r->[0]->{'duration_ms'}, '==', 1235, 'json request: duration_ms');
    like(slurp($logfile) . join('', map { '' } 1), qr/\A\z/, 'json: log je po precteni prazdny');
    $J->request(page => 'a', func => 'b', status => 200, time => 0);
    like(slurp($logfile), qr/"status":200[,}]/, 'json request: status je cislo, ne retezec');
    like(slurp($logfile), qr/"duration_ms":0[,}]/, 'json request: duration_ms je cislo');
    $lines->();

    my $JD = $mklog->('PWE_CONF_log_format' => 'JSON', 'PWE_CONF_log_log_delay' => 1, 'PWE_CONF_log_log_delay_minimum' => 0);
    $JD->delay('mereni');
    $JD->delay('mereni', 'popis');
    $r = $rec->();
    is($r->[0]->{'level'}, 'delay', 'json delay: level (format bez ohledu na velikost pismen)');
    like($r->[0]->{'msg'}, qr/mereni :: popis/, 'json delay: msg');
    ok(defined($r->[0]->{'duration_ms'}) && $r->[0]->{'duration_ms'} =~ /\A\d+\z/, 'json delay: duration_ms');

    my $JM = $mklog->('PWE_CONF_log_format' => 'json', 'PWE_CONF_log_max_line_length' => 50);
    $JM->error('x' x 500);
    $r = $rec->();
    like($r->[0]->{'msg'}, qr/\Ax{50}\.\.\.\[\+450\]\z/, 'json: msg zkraceny podle log.max_line_length');

    my $JX = $mklog->('PWE_CONF_log_format' => 'xml');
    $JX->error("neznamy format");
    like($lines->()->[0], qr/ \[E\] main:\d+ :: neznamy format\z/, 'neznamy log.format = textovy format');

    # ---- pole typu heslo v sablonach enginu: nazev musi maskovani znat, jinak by hodnotu
    #      pri chybe validace zapsal Libs::Pages do logu (regrese: soucasne heslo v poli "old")
    my @files = grep { -f $_ } map { glob($_) } (
        "$ROOT/Pages/*/*.html",              "$ROOT/Sites/*/*.html", "$ROOT/Services/*/*.html", "$ROOT/templates/*.html", "$ROOT/templates/*.tmpl",
    );
    my @fields;
    foreach my $file (@files) {
        my $text = slurp($file);
        while ($text =~ /<input\b((?:\[%.*?%\]|[^>])*)>/gis) {
            my $attr = $1;
            next unless ($attr =~ /\btype\s*=\s*(["']?)password\1(?:\s|\z|\/)/i);
            push(@fields, [$file, $1]) if ($attr =~ /\bname\s*=\s*["']([A-Za-z0-9_.\-]+)["']/);
        }
        while ($text =~ /\bfield\s*=\s*\{([^{}]*)\}/gs) {
            my $attr = $1;
            next unless ($attr =~ /\btype\s*=\s*(["'])password\1/i);
            push(@fields, [$file, $1]) if ($attr =~ /\bname\s*=\s*["']([A-Za-z0-9_.\-]+)["']/);
        }
    }
    cmp_ok(scalar(@fields), '>=', 8, 'sablony enginu a prikladu: pole typu heslo nalezena (' . scalar(@fields) . ')');
    ok((grep { $_->[1] eq 'password_old' and $_->[0] =~ m{/Pages/account/password\.html\z} } @fields), 'stranka account: pole se soucasnym heslem se jmenuje password_old');
    my @open = grep { $L->mask($_->[1], 'Tajne-heslo-46') ne '***' } @fields;
    is(scalar(@open), 0, 'kazde pole typu heslo ma nazev, ktery Libs::Log::mask nahradi ***')
      or diag(join("\n", map { "$_->[0]: $_->[1]" } @open));
    is($L->mask('old', 'Tajne-heslo-46'), 'Tajne-heslo-46', 'kontrola testu: nazev "old" maskovani nezna');
}

# =====================================================================================================
# B. cely engine
# =====================================================================================================
{
    my $x = cgi(query => 'page=fm&func=default');
    is($x->{'body'}, 'FUNC default', 'CGI: akce probehla');
    like($x->{'log'}, qr/Page printed : PID:\d+ page:fm func:default result:'200, OK' script:'[^']*' method:GET status:200 time:\d+\.\d{3}s/, 'zaznam requestu nese stav a dobu');
    ok(!exists($x->{'headers'}->{'x-request-id'}), 'bez http.request_id_header odpoved hlavicku X-Request-Id nema');

    $x = cgi(query => 'page=fm&func=own404');
    is($x->{'status'}, 404, 'akce vytiskla vlastni stav 404 a vratila undef');
    like($x->{'log'}, qr/Page printed : [^\n]*func:own404 result:'200, OK' [^\n]*status:404 /, '... zaznam requestu nese skutecne odeslany stav 404');

    $x = cgi(query => 'page=fm&func=late');
    like($x->{'log'}, qr/Page printed : [^\n]*func:late result:'404, [^\n]*status:200 /, 'chybovy kod po zacatku odpovedi: result 404, odeslany stav 200');

    $x = cgi(query => 'page=fm&func=neni');
    is($x->{'status'}, 404, 'neexistujici akce: 404');
    like($x->{'log'}, qr/Page printed : [^\n]*result:'404, [^\n]*status:404 /, '... v zaznamu requestu stav 404');

    $x = cgi(query => 'page=fm&func=default', method => 'TRACE');
    is($x->{'status'}, 405, 'neznama metoda: 405');
    like($x->{'log'}, qr/Page printed : [^\n]*result:'405, [^\n]*status:405 /, '... stav jednoduche odpovedi je ze zaznamu vysledku');

    # X-Request-Id
    my %rid = (PWE_CONF_http_request_id_header => 1);
    $x = cgi(query => 'page=fm&func=default', env => {%rid});
    like($x->{'headers'}->{'x-request-id'}, qr/\A[A-Za-z0-9._\-]{6,64}\z/, 'http.request_id_header => 1: odpoved nese X-Request-Id');
    like($x->{'log'}, qr/\[\d+:\Q$x->{'headers'}->{'x-request-id'}\E\]/, '... stejne id je v radcich logu');
    $x = cgi(query => 'page=fm&func=default', env => {%rid, HTTP_X_REQUEST_ID => "abc-123\r\nSet-Cookie: x=1"});
    is($x->{'headers'}->{'x-request-id'}, 'abc-123Set-Cookiex1', 'id z hlavicky requestu se vraci ocistene (jen povolene znaky)');
    unlike($x->{'raw'}, qr/^Set-Cookie: x=1/m, '... hlavicku podvrhnout nejde');
    $x = cgi(query => 'page=fm&func=neni', env => {%rid, HTTP_X_REQUEST_ID => 'err-1'});
    is($x->{'headers'}->{'x-request-id'}, 'err-1', 'X-Request-Id je i v chybove strance');
    $x = cgi(query => 'page=fm&func=default', method => 'TRACE', env => {%rid, HTTP_X_REQUEST_ID => 'plain-1'});
    is($x->{'headers'}->{'x-request-id'}, 'plain-1', 'X-Request-Id je i v jednoduche odpovedi (405)');
    $x = cgi(query => 'page=fm&func=go', env => {%rid, HTTP_X_REQUEST_ID => 'redir-1'});
    is($x->{'headers'}->{'x-request-id'}, 'redir-1', 'X-Request-Id je i v presmerovani');

    # audit z akce
    $x = cgi(query => 'page=fm&func=audit');
    is($x->{'body'}, 'AUDIT', 'akce s auditnimi zaznamy probehla');
    like($x->{'log'}, qr/\[A\] Pages::fm::fm:\d+ :: audit event:order\.delete id:17 items:1,2 password:\*\*\* reason:"na zadost\\nx"\n/, 'audit z akce: zaznam s poli v abecednim poradi');
    like($x->{'log'}, qr/\[A\] Pages::fm::fm:\d+ :: audit event:prihlaseni__x_ uid:42\n/, 'audit z akce: uid po $USER->setUid');
    like($x->{'log'}, qr/audit event:export uid:7 divny_klic:"a\\"b"\n/, 'audit z akce: predane uid');
    $x = cgi(query => 'page=fm&func=audit', loglevel => 1);
    is(count($x->{'log'}, qr/\[A\] /), 3, 'audit se pise i s log.loglevel 1');
    unlike($x->{'log'}, qr/bezny zaznam/, '... zaznam urovne info ne');

    # log v JSON celym enginem
    $x = cgi(query => 'page=fm&func=audit', env => {PWE_CONF_log_format => 'json', HTTP_X_REQUEST_ID => 'json-1'});
    is($x->{'body'}, 'AUDIT', 'log.format json: akce probehla');
    my $json = JSON->new->utf8(1);
    my @rec;
    my $bad = 0;
    foreach my $line (grep { length($_) } split(/\n/, $x->{'log'})) {
        my $d = eval { $json->decode($line) };
        if (ref($d) eq 'HASH') { push(@rec, $d); }
        else                   { $bad++; diag("neplatny radek: $line"); }
    }
    is($bad, 0, 'log.format json: kazdy radek logu enginu je objekt JSON');
    cmp_ok(scalar(@rec), '>=', 5, '... a zaznamu je vic');
    is(scalar(grep { $_->{'rid'} ne 'json-1' } grep { $_->{'msg'} ne 'request' and $_->{'level'} ne 'debug' } @rec[-5 .. -1]), 0, '... zaznamy requestu nesou jeho id');
    my ($req) = grep { $_->{'msg'} eq 'request' } @rec;
    ok($req, 'log.format json: zaznam requestu') or diag(explain(\@rec));
    is($req->{'page'}, 'fm',    '... page');
    is($req->{'func'}, 'audit', '... func');
    cmp_ok($req->{'status'}, '==', 200, '... status');
    like($req->{'duration_ms'}, qr/\A\d+\z/, '... duration_ms');
    is($req->{'uid'}, '42', '... uid prihlaseneho uzivatele');
    my @audit = grep { $_->{'level'} eq 'audit' } @rec;
    is(scalar(@audit), 3, 'log.format json: tri auditni zaznamy');
    is($audit[0]->{'event'}, 'order.delete', '... event');
    is_deeply($audit[0]->{'fields'}, {id => '17', items => '1,2', password => '***', reason => 'na zadost\nx'}, '... fields');
    ok(!exists($audit[0]->{'uid'}), '... pred prihlasenim bez uid');
    is($audit[1]->{'uid'}, '42', '... po prihlaseni s uid');
    my ($info) = grep { $_->{'msg'} =~ /bezny zaznam/ } @rec;
    is($info->{'src'} =~ /\APages::fm::fm:\d+\z/ ? 1 : 0, 1, 'log.format json: src bezneho zaznamu je volajici');

    # uid se neprenasi do dalsiho requestu (jednorazove CGI = novy proces; overuje se vynulovani v requestu)
    $x = cgi(query => 'page=fm&func=default', env => {PWE_CONF_log_format => 'json'});
    unlike($x->{'log'}, qr/"uid":/, 'request bez prihlaseni nema v logu uid');
}

# =====================================================================================================
# C. zpravy s urovnemi
# =====================================================================================================
{
    my $x = cgi(query => 'page=fm&func=msgs');
    is($x->{'status'}, 200, 'addMessage: stranka se vykreslila');
    my ($box) = ($x->{'body'} =~ /<div id="messenger">(.*?)<p id="main">/s);
    ok(defined($box), 'zpravy jsou v kontejneru #messenger pred obsahem') or diag($x->{'body'});
    $box = '' unless (defined($box));
    my @alerts = ($box =~ /(<div class="alert .*?<\/div>)/gs);
    is(scalar(@alerts), 5, 'pet zprav = pet alertu (zprava bez textu se neprida)') or diag($box);
    like($alerts[0], qr/class="alert alert-success alert-dismissible fade show pwe-message" role="status"/, 'success: trida a role status');
    like($alerts[0], qr/<span>Ulo\xc5\xbeeno: <em>&lt;b&gt;Jana&lt;\/b&gt; &amp; spol\.<\/em><\/span>/, 'text z rb je HTML autora, hodnota z vars je escapovana');
    like($alerts[1], qr/class="alert alert-warning [^"]*" role="alert"/, 'warning: role alert');
    like($alerts[1], qr/<strong>Pozor &lt;x&gt;<\/strong>/,              'titulek je escapovany');
    like($alerts[1], qr/<span>a &lt; b &amp; &quot;c&quot;<\/span>/,     'volba text je escapovana');
    like($alerts[2], qr/class="alert alert-danger /,                     'level error = danger');
    like($alerts[2], qr/<ul class="mb-0"><li>Prvn\xc3\xad chyba<\/li><li>Druh\xc3\xa1 <strong>chyba<\/strong><\/li><li>\[msg\.neni_v_rb\]<\/li><\/ul>/, 'pole klicu = seznam; chybejici klic jako [msg.klic]');
    like($alerts[3], qr/class="alert alert-info [^"]*" role="status"/,   'bez level = info');
    like($alerts[3], qr/<span>Jen informace<\/span>/,                    '... text z rb');
    like($alerts[4], qr/class="alert alert-info /,                       'neznama uroven = info');
    like($x->{'log'}, qr/\[E\] [^\n]*addMessage: neznama uroven ruzova/, '... a chyba v logu');
    is(count($box, qr/data-bs-dismiss="alert"/), 5, 'kazda zprava ma zaviraci tlacitko');
    like($x->{'body'}, qr/none=0/, 'addMessage bez textu vraci 0');
    unlike($x->{'body'}, qr/style=|<script|onclick/i, 'zpravy bez inline stylu a skriptu');

    # setMessenger + addMessage
    $x = cgi(query => 'page=fm&func=both');
    like($x->{'body'}, qr/<div id="messenger"><p id="stara">STARA &lt;&amp;&gt;<\/p><div class="alert alert-info [^>]*>.*?NOVA/s, 'addMessage se pripoji za zpravu ze setMessenger');

    # presmerovani: zpravy pockaji na dalsi request a zobrazi se jednou
    $x = cgi(query => 'page=fm&func=go');
    is($x->{'status'}, 302, 'akce se zpravami presmerovala');
    my $cookie = cookie_of($x);
    ok($cookie, '... a poslala cookie session');
    unlike($x->{'body'}, qr/Ulozeno pred/, '... zprava v odpovedi s presmerovanim neni');
    my $y = cgi(query => 'page=fm&func=show', cookie => $cookie);
    is(count($y->{'body'}, qr/class="alert /), 2, 'dalsi request teze session zobrazi obe zpravy');
    like($y->{'body'}, qr/alert-success.*Ulozeno pred presmerovanim.*alert-info.*Druha zprava/s, '... v poradi, v jakem vznikly');
    $y = cgi(query => 'page=fm&func=show', cookie => $cookie);
    is(count($y->{'body'}, qr/class="alert /), 0, 'treti request uz zpravy nezobrazi');
    $y = cgi(query => 'page=fm&func=show');
    is(count($y->{'body'}, qr/class="alert /), 0, 'jina session zpravy nevidi');

    # AJAX
    $x = cgi(query => 'page=fm&func=ajax');
    my $data = eval { JSON->new->utf8(1)->decode($x->{'body'}) };
    is(ref($data), 'HASH', 'AJAX: odpoved je JSON') or diag($x->{'body'});
    my @m = grep { $_->{'ID'} eq 'messenger' } @{$data->{'REPLACE'} || []};
    is(scalar(@m), 1, 'AJAX: prave jedna polozka messenger');
    like($m[0]->{'HTML'}, qr/alert-danger.*Chyba v AJAX/s, '... se zpravou z addMessage');

    # vlastni sablona webu
    PWE::TestWeb::put("${WEB}templates/message.html", '<aside class="moje-[% level %]">[% items.join("|") %]</aside>');
    $x = cgi(query => 'page=fm&func=both');
    like($x->{'body'}, qr/<aside class="moje-info">NOVA<\/aside>/, 'web prepise templates/message.html vlastnim souborem');
    unlink("${WEB}templates/message.html");
    File::Path::remove_tree("${WEB}ramdisk/templates") if (eval { require File::Path; 1 });
}

# ---- zprava vytvorena pres $USER ceka v session databaze (Services::Session::flush)
{
    {

        package T46::Dao;
        our $AUTOLOAD;
        sub new { my ($c, $store) = @_; return bless {store => $store, data => {}, changes => {}, pk => undef}, $c; }
        sub load            { my ($s, $row) = @_; $s->{'data'} = {%{$row}}; $s->{'pk'} = $row->{'sid'}; }
        sub getMirroredData { return {%{$_[0]->{'data'}}}; }
        sub getChangeList   { return [sort keys %{$_[0]->{'changes'}}]; }
        sub getPrimaryValue { return $_[0]->{'pk'}; }
        sub getTableName    { return 'session'; }
        sub error           { return 0; }
        sub logit           { }
        sub commit          { $_[0]->{'changes'} = {}; }
        sub rollback        { $_[0]->{'changes'} = {}; }
        sub delete          { }

        sub flush {
            my $s = shift;
            return unless (%{$s->{'changes'}});
            $s->{'pk'} = $s->{'data'}->{'sid'} unless (defined($s->{'pk'}));
            $s->{'store'}->{'rows'}->{$s->{'pk'}} = {%{$s->{'data'}}};
        }
        sub DESTROY { }

        sub AUTOLOAD {
            my $self = shift;
            (my $n = $AUTOLOAD) =~ s/.*://;
            if (@_) {
                my $v   = shift;
                my $old = $self->{'data'}->{$n};
                $self->{'changes'}->{$n} = 1 if ((defined($old) ? $old : '') ne (defined($v) ? $v : ''));
                $self->{'data'}->{$n} = $v;
            }
            return $self->{'data'}->{$n};
        }

        package T46::Entities;
        sub new { return bless {rows => {}}, shift; }

        sub createEntityObject {
            my ($s, $name, $opts) = @_;
            my $dao = T46::Dao->new($s);
            if (ref($opts) eq 'HASH' and defined($opts->{'where'})) {
                my $sid = $opts->{'conds'}->[0];
                $dao->load($s->{'rows'}->{$sid}) if (exists($s->{'rows'}->{$sid}));
            }
            return $dao;
        }
    }

    my $E = PWE::TestEnv->boot(app => $WEB, core => $ROOT);
    my ($C, $W, $U, $LOG, $V) = @{$E}{qw(CONF WEB USER LOG VALIDATE)};
    require Services::Session::Session;

    my $EN = T46::Entities->new;
    my $S  = Services::Session::Session->new($C, $LOG, $V, undef, $EN, $U, $W);

    PWE::TestEnv::request($E, page => 'fm', func => 'default');
    my $sid = $U->getSid();
    $S->newSession();
    $S->setValue('messenger', '<p>ze session</p>');
    $W->addMessage(level => 'success', text => 'z addMessage');
    ok($U->existMessenger(), 'addMessage ulozila zpravu do $USER');
    $S->flush();
    like($EN->{'rows'}->{$sid}->{'messenger'}, qr/\A<p>ze session<\/p><div class="alert alert-success .*z addMessage/s, 'Session::flush pripojila nezobrazenou zpravu ke zprave session');
    ok(!$U->existMessenger(), '... a v $USER uz neceka');
    PWE::TestEnv::finish($E);

    PWE::TestEnv::request($E, page => 'fm', func => 'default', sid => $sid);
    $S->newSession();
    is($S->getValue('messenger'), $EN->{'rows'}->{$sid}->{'messenger'}, 'dalsi request zpravu nacte ze session');
    $S->setValue('messenger', undef);
    $S->flush();
    PWE::TestEnv::finish($E);

    PWE::TestEnv::request($E, page => 'fm', func => 'default', sid => $sid);
    $S->newSession();
    my $before = $EN->{'rows'}->{$sid}->{'messenger'};
    $S->flush();
    is($EN->{'rows'}->{$sid}->{'messenger'}, $before, 'request bez zpravy session nemeni');
    PWE::TestEnv::finish($E);
}

# =====================================================================================================
# D. pole formulare
# =====================================================================================================
{
    # ---- prvni zobrazeni
    my $x = cgi(query => 'page=fm&func=form');
    is($x->{'status'}, 200, 'formular se vykreslil');
    my $h = $x->{'body'};
    unlike($x->{'log'}, qr/\[E\]/, '... bez chyby v logu') or diag($x->{'log'});

    my $email = element($h, 'email');
    like($email, qr/\A<input type="email" class="form-control" id="f-email" name="email" value="" placeholder="a\@b\.cz" autocomplete="email" required aria-describedby="f-email-help">\z/, 'input: typ, trida, id, atributy v pevnem poradi, napoveda v aria-describedby');
    like($h, qr/<label class="form-label" for="f-email">E-mail <span class="text-danger" aria-hidden="true">\*<\/span><\/label>/, 'popisek s hvezdickou povinneho pole');
    like($h, qr/<div id="f-email-help" class="form-text">Kam odpovime<\/div>/, 'napoveda pod polem');
    unlike($h, qr/is-invalid|invalid-feedback|aria-invalid/, 'bez chyb zadne is-invalid');

    like(element($h, 'password'), qr/\A<input type="password" class="form-control" id="f-password" name="password" value="predvyplneno">\z/, 'heslo: vychozi hodnota z volby value');
    like(element($h, 'note'), qr/\A<textarea class="form-control" id="f-note" name="note" rows="4">vychozi\ntext<\/textarea>\z/, 'textarea s vychozi hodnotou a atributem rows');

    my $country = element($h, 'country');
    like($country, qr/\A<select class="form-select" id="f-country" name="country">/, 'select: trida form-select');
    like($country, qr/<option value="">-- vyber --<\/option><option value="cz">\xc4\x8cesko<\/option><option value="sk" selected>Slovensko<\/option><option value="a&quot;b">&lt;Jine&gt;<\/option>/, 'select: prazdna volba, vybrana vychozi hodnota, escapovane volby');
    like(element($h, 'size'), qr/<option value="S">S<\/option><option value="M">M<\/option><option value="L">L<\/option>/, 'select: volby jako pole hodnot, nic vybraneho');
    unlike($h, qr/<label[^>]*for="f-size"/, 'pole bez popisku nema label');

    like(element($h, 'agree'), qr/\A<input type="checkbox" class="form-check-input" id="f-agree" name="agree" value="1" checked>\z/, 'checkbox: vychozi hodnota 1, zaskrtnuty volbou checked');
    like($h, qr/<div class="mb-3 form-check"><input type="checkbox"[^>]*name="agree"[^>]*><label class="form-check-label" for="f-agree">Souhlas s <a href="\/x">podminkami<\/a><\/label>/, 'checkbox: obal form-check, label_html bez escapovani');
    like(element($h, 'news'), qr/\A<input type="checkbox" class="form-check-input" id="f-news" name="news" value="yes">\z/, 'checkbox: vlastni hodnota, nezaskrtnuty');

    my $evil = element($h, 'x"y<z');
    is($evil, '', 'nazev s uvozovkou se do atributu nedostane neescapovany');
    like($h, qr/<div class="col-6&quot;x"><label class="form-label" for="moje&quot;id">&lt;i&gt;L&lt;\/i&gt;<\/label><input type="text" class="form-control lg&quot;x" id="moje&quot;id" name="x&quot;y&lt;z" value="&quot;&gt;&lt;script&gt;alert\(1\)&lt;\/script&gt;" maxlength="5" readonly disabled>/, 'vsechny hodnoty escapovane: trida, id, name, value, popisek');
    unlike($h, qr/<script>alert/, '... skript se do stranky nedostal');
    like(element($h, 'plain'), qr/\A<input type="text" class="form-control" id="f-plain" name="plain" value="">\z/, 'pole jen s nazvem: text, bez dalsich atributu');
    unlike($h, qr/style=|onclick|<script/i, 'pole formulare bez inline stylu a skriptu');

    # ---- odeslani s chybami (deklarativni validace)
    $x = cgi(post => 'page=fm&func=save&email=neni-email&password=tajne&note=VELKA+"x"&country=cz&size=M&news=yes');
    $h = $x->{'body'};
    is($x->{'status'}, 200, 'chyba validace: metoda error vykreslila formular');
    like(element($h, 'email'), qr/\A<input type="email" class="form-control is-invalid" id="f-email" name="email" value="neni-email" placeholder="a\@b\.cz" autocomplete="email" required aria-invalid="true" aria-describedby="f-email-error">\z/, 'chybne pole: is-invalid, vracena hodnota, aria-invalid a odkaz na text chyby');
    like($h, qr/<div id="f-email-error" class="invalid-feedback"><span class="d-block">Neplatn\xc3\xbd <b>e-mail<\/b><\/span><\/div>/, 'text chyby z rb.msg pod polem');
    like(element($h, 'password'), qr/value="predvyplneno"/, 'heslo se z requestu nevraci');
    unlike($h, qr/value="tajne"/, '... odeslane heslo ve strance neni');
    like(element($h, 'note'), qr/\A<textarea class="form-control is-invalid" id="f-note" name="note" rows="4" aria-invalid="true" aria-describedby="f-note-error">VELKA &quot;x&quot;<\/textarea>\z/, 'textarea: vracena hodnota escapovana, is-invalid');
    like($h, qr/<div id="f-note-error" class="invalid-feedback"><span class="d-block">Jen mal\xc3\xa1 p\xc3\xadsmena<\/span><\/div>/, '... s textem chyby');
    like(element($h, 'country'), qr/<option value="cz" selected>.*<option value="sk">Slovensko/s, 'select: vybrana odeslana hodnota, ne vychozi');
    like(element($h, 'size'), qr/<option value="M" selected>M<\/option>/, 'select z pole hodnot: vybrana odeslana hodnota');
    unlike(element($h, 'agree'), qr/checked/, 'checkbox: po odeslani formulare bez zaskrtnuti zustane nezaskrtnuty (volba checked uz neplati)');
    like(element($h, 'news'), qr/value="yes" checked>/, 'checkbox: odeslana hodnota = zaskrtnuty');
    unlike(element($h, 'country'), qr/is-invalid/, 'pole bez chyby is-invalid nema');

    $x = cgi(post => 'page=fm&func=save&email=&note=ok');
    like($x->{'body'}, qr/<div id="f-email-error" class="invalid-feedback"><span class="d-block">E-mail je povinn\xc3\xbd<\/span><\/div>/, 'chybejici povinny parametr: text chyby rb.msg.error_exist__email');
    like(element($x->{'body'}, 'email'), qr/value="" /, '... prazdna odeslana hodnota zustava prazdna');

    # ---- odeslani bez chyb
    $x = cgi(post => 'page=fm&func=save&email=jana%40example.cz&note=ok&agree=1');
    unlike($x->{'body'}, qr/is-invalid|invalid-feedback/, 'platny formular: zadne chyby u poli');
    like($x->{'body'}, qr/alert-success.*Ulo\xc5\xbeeno: <em>jana\@example\.cz<\/em>/s, '... a zprava z addMessage');
    like(element($x->{'body'}, 'agree'), qr/value="1" checked>/, '... zaskrtnuty checkbox zustava zaskrtnuty');

    # ---- chyby pridane kodem akce
    $x = cgi(query => 'page=fm&func=custom');
    $h = $x->{'body'};
    like(element($h, 'password'), qr/class="form-control is-invalid"[^>]*aria-invalid="true" aria-describedby="f-password-error"/, 'addFieldError: pole hesla oznacene');
    like($h, qr/<div id="f-password-error" class="invalid-feedback"><span class="d-block">\xc5\xa0patn\xc3\xa9 heslo<\/span><\/div>/, '... s textem');
    like(element($h, 'agree'), qr/class="form-check-input is-invalid"/, 'addFieldError: checkbox oznaceny');
    like($h, qr/<div id="f-agree-error" class="invalid-feedback"><span class="d-block">Bez souhlasu to nejde<\/span><\/div>/, '... s textem');
    like($h, qr/<div id="f-note-error" class="invalid-feedback"><span class="d-block">\[msg\.neni_v_rb\]<\/span><\/div>/, 'chybejici text chyby jako [msg.klic]');
    unlike(element($h, 'agree'), qr/checked/, 'checkbox pri chybach bez odeslane hodnoty neni zaskrtnuty');

    # ---- nazvy shodne s vestavenymi metodami Template Toolkitu (size, item, keys, max, empty)
    $x = cgi(post => 'page=fm&func=save&email=a%40b.cz&item=POLOZKA&keys=KLICE&size=L&exists=1&defined=1');
    $h = $x->{'body'};
    unlike($h, qr/is-invalid|invalid-feedback/, 'parametry item, keys, size, exists: zadne pole neni oznaceno jako chybne');
    like(element($h, 'plain'), qr/value="">\z/, '... pole bez odeslane hodnoty zustava prazdne');
    like(element($h, 'item'),  qr/value="POLOZKA">\z/, '... pole item ma svou hodnotu');
    like(element($h, 'keys'),  qr/\A<input type="text" class="form-control" id="f-keys" name="keys" value="KLICE" min="0" max="9" step="3">\z/, '... pole keys ma svou hodnotu a atributy min, max, step');
    like(element($h, 'size'),  qr/<option value="L" selected>/, '... vyber size ma vybranou odeslanou hodnotu');
    like(element($h, 'email'), qr/value="a\@b\.cz"/, '... e-mail ma svou hodnotu');
    unlike(element($h, 'size'), qr/<option value="">/, 'vyber bez klice empty nema prazdnou volbu');
    unlike(element($h, 'plain'), qr/ max=| min=/, 'pole bez klice max atribut max nema');

    # ---- skupina zaskrtavacich poli stejneho nazvu
    $x = cgi(query => 'page=fm&func=form');
    like($x->{'body'}, qr/id="tag-a" name="tag" value="a">.*id="tag-b" name="tag" value="b" checked>/s, 'skupina checkboxu: vychozi stav podle checked');
    $x = cgi(post => 'page=fm&func=save&email=a%40b.cz&tag=a');
    like($x->{'body'}, qr/id="tag-a" name="tag" value="a" checked>.*id="tag-b" name="tag" value="b">/s, 'skupina checkboxu: zaskrtnuta jen odeslana hodnota');
    $x = cgi(post => 'page=fm&func=save&email=a%40b.cz&tag=a&tag=b');
    like($x->{'body'}, qr/id="tag-a" name="tag" value="a" checked>.*id="tag-b" name="tag" value="b" checked>/s, 'skupina checkboxu: vic odeslanych hodnot');
    $x = cgi(post => 'page=fm&func=save&email=a%40b.cz');
    like($x->{'body'}, qr/id="tag-a" name="tag" value="a">.*id="tag-b" name="tag" value="b">/s, 'skupina checkboxu: odeslany formular bez hodnoty = nic zaskrtnuto');

    # ---- promenne vnejsi sablony do poli neprosaknou
    $x = cgi(query => 'page=fm&func=leak');
    $h = $x->{'body'};
    my ($form) = ($h =~ /(<form id="f".*<\/form>)/s);
    unlike($form, qr/LEAK/, 'promenne stranky (value, type, class, label, id, help, placeholder) se do poli nedostanou') or diag($form);
    like(element($h, 'plain'), qr/\A<input type="text" class="form-control" id="f-plain" name="plain" value="">\z/, '... pole jen s nazvem je stejne jako bez nich');
}

done_testing();
