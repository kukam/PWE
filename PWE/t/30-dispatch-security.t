#!/usr/bin/env perl
# Bezpecnostni regrese dispatchu: Libs::Validate, Libs::Pages (validace, metoda, CSRF, prava), Libs::Services,
# Libs::Sites a smycka requestu v pwe.fcgi (vyjimky, HEAD/OPTIONS, health, id requestu).
#
# Test si svuj web zaklada sam v docasnem adresari (dva koreny: pwe.home = docasny web, pwe.core = engine),
# fixture weby v t/fixtures nemeni.
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use Time::HiRes qw(time);
use lib "$FindBin::Bin/lib";
use lib "$FindBin::Bin/../tools/lib";
use PWE::TestEnv;

my $ROOT = PWE::TestEnv::root();
my $TMP  = tempdir('pwe-t30-XXXXXX', TMPDIR => 1, CLEANUP => 1);
my $WEB  = "$TMP/web/";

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
# Docasny web
# ---------------------------------------------------------------------------------------------
put("${WEB}conf/web.conf", <<'CONF');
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
        cgi_disableupload => 0,
        cgi_maxfilesize   => 1048576,
        assets_file       => "/favicon.ico, robots.txt",
        assets_dir        => "assets/, static/",
        assets_browse_dir => "static/",
        default_page      => "sPage",
        require_core      => ">=1.0",
        core_pages        => ["errorPage", "systemPage"],
        core_sites        => ["Default"],
        core_services     => [],
        core_entities     => [],
        default_func      => "default",
        development       => 0,
        prettyhtml        => 0,
        # nove klice s vychozimi hodnotami enginu (promenna PWE_CONF_* prepise jen klic, ktery v souboru je)
        health_path        => "/healthz",
        utf8_check         => 0,
        static_deny_status => 401,
        static_session     => 1,
        strict_validation  => 0,
    },
    smtp_test => { host => "127.0.0.1", port => 1, timeout => 1, debug => 0, hello => "pwe.test" },
    http => {
        http_host_path      => "/",
        layout_error_header => "templates/LayoutErrorHeader.html",
        layout_error_body   => "templates/LayoutErrorBody.html",
        languages           => ["CZE", "EN"],
        name                => 'PWE T30',
        title               => 'PWE T30',
        keywords            => '',
        description         => 'fixture',
        cookie_name         => 'PWE-T30',
        base_url            => 'test.local',
        cookie_expire_guest => 2,
        cookie_expire_user  => 30,
        csrf_check          => 0,
    },
    web  => { email_admin => 'admin@test.local', email_subtitle => 'PWE T30', access_vat => [21] },
    tmpl => { croot => "ramdisk/templates/", cache => 1 },
    log  => { loglevel => 1, logout => undef, log_delay => 0, log_delay_minimum => "0.001" },
};
CONF

put("${WEB}static/a.txt",     "STATIC-A\n");
put("${WEB}conf/secret.conf", "SECRET\n");

put("${WEB}Pages/sPage/rb.tmpl",    "[% SET rb.spage.title = \"T30\" %]\n\n");
put("${WEB}Pages/sPage/rb_EN.tmpl", "[% SET rb.spage.title = \"T30\" %]\n\n");
put("${WEB}Pages/sPage/sPage.pm", <<'PAGE');
package Pages::sPage::sPage;

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $SSVC);

our $BOOM_CALLS = 0;

sub new {
    my ($class, $self, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI = $dbi; $LOG = $log; $CONF = $conf; $USER = $user;
    $WEB = $web; $VALIDATE = $validate; $ENTITIES = $entities;

    foreach my $f (qw(default form list boom typo svcboom nested post_only any_csrf webhook exist uniq ret403 ret503 ret302 setopt umask ip noerr internal dies ents)) {
        $self->{'func'}->{$f} = [];
    }
    $self->{'func'}->{'secret'} = ['admin'];
    $self->{'func'}->{'badacc'} = 'admin';    # zamerne spatny tvar atributu

    foreach my $f (qw(form list exist uniq nested ents)) { $self->{'error'}->{$f} = 'error'; }

    $self->{'rules'}->{'form'}->{'age'}  = [['is_integer', 'error_age', 'parameter']];
    $self->{'rules'}->{'form'}->{'code'} = [['Pages::sPage::is_code', 'error_code', 'parameter']];
    $self->{'rules'}->{'form'}->{'pass'} = [['is_regx', 'error_pass', 'parameter', qr/\A[a-z]{3,8}\z/]];

    $self->{'replace'}->{'list'} = {name => ['escape_jsinjection']};

    $self->{'rules'}->{'boom'}->{'x'}    = [['Pages::sPage::is_boom', 'error_x', 'parameter']];
    $self->{'rules'}->{'typo'}->{'x'}    = [['is_emial', 'error_x', 'parameter']];
    $self->{'rules'}->{'svcboom'}->{'x'} = [['Services::sSvc::boom', 'error_x', 'parameter']];

    $self->{'defined'}->{'nested'} = {parameters => ['a'], difadd => {prefix => 'd_'}};
    $self->{'defined'}->{'noerr'}  = {parameters => ['id']};

    $self->{'method'}->{'post_only'} = ['POST'];
    $self->{'csrf'}->{'any_csrf'}    = 1;
    $self->{'csrf'}->{'webhook'}     = 0;
    $self->{'internal'}->{'internal'} = 1;

    $self->{'exist'}->{'exist'}   = [{entity => 'Entities::Mock', parameters => ['login'], exist => 0}];
    $self->{'validate'}->{'ents'} = [{entity => 'Entities::Mock', parameters => ['login']}];
    $self->{'unique'}->{'uniq'}   = [{entity => 'Entities::Mock', parameters => ['login'], primary => 'uid'}];

    bless $self, $class;
    return $self;
}

sub Site_Default  { my ($self, $input) = @_; $WEB  = $input; }
sub Service_sSvc  { my ($self, $input) = @_; $SSVC = $input; }
sub ssvc          { return $SSVC; }
sub autostart     { my $self = shift; $self->{'autostarted'} = 1; }

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
    require Libs::Config;
    $CONF = new Libs::Config;
}

sub out {
    my ($self, $text) = @_;
    $self->{'calls'}++;
    print "Content-Type: text/plain\n\n$text";
}

sub default   { my $self = shift; $self->out("FUNC default"); }
sub form      { my $self = shift; $self->out("FUNC form"); }
sub list      { my $self = shift; $self->out("FUNC list"); }
sub boom      { my $self = shift; $self->out("FUNC boom"); }
sub typo      { my $self = shift; $self->out("FUNC typo"); }
sub svcboom   { my $self = shift; $self->out("FUNC svcboom"); }
sub badacc    { my $self = shift; $self->out("FUNC badacc"); }
sub nested    { my $self = shift; $self->out("FUNC nested"); }
sub post_only { my $self = shift; $self->out("FUNC post_only"); }
sub any_csrf  { my $self = shift; $self->out("FUNC any_csrf"); }
sub webhook   { my $self = shift; $self->out("FUNC webhook"); }
sub exist     { my $self = shift; $self->out("FUNC exist"); }
sub ents      { my $self = shift; $self->out("FUNC ents"); }
sub uniq      { my $self = shift; $self->out("FUNC uniq"); }
sub secret    { my $self = shift; $self->out("FUNC secret"); }
sub internal  { my $self = shift; $self->out("FUNC internal"); }
sub ret403    { return 403; }
sub ret503    { return 503; }
sub ret302    { my $self = shift; print "Status: 302\nLocation: /x\n\n"; return 302; }
sub dies      { die "page boom"; }
sub umask     { my $self = shift; $self->out(sprintf("UMASK %04o", umask())); }
sub ip        { my $self = shift; $self->out("IP=" . $USER->getIP()); }

sub noerr {
    my ($self, $error) = @_;
    $self->{'noerr_error'} = $error;
    $self->out("FUNC noerr");
}

sub setopt {
    my $self = shift;
    $USER->setOpts("v", "k");
    $self->out("FUNC setopt");
}

sub error {
    my ($self, $error) = @_;
    $self->{'last_error'} = $error;
    print "Content-Type: text/plain\n\nERROR:" . join(',', sort @{$error});
}

sub is_code { my ($self, $value) = @_; return (($value =~ /\A[A-Z]{3}\z/) ? $value : undef); }
sub is_boom { $BOOM_CALLS++; die "validator boom"; }

1;
PAGE

# Stranka, jejiz injektor vzhledu prvnich 30 volani spadne (pojistka proti nekonecne rekurzi reloadu).
put("${WEB}Pages/rPage/rb.tmpl",    "\n");
put("${WEB}Pages/rPage/rb_EN.tmpl", "\n");
put("${WEB}Pages/rPage/rPage.pm", <<'PAGE');
package Pages::rPage::rPage;

use strict;

our $COUNT = 0;

sub new {
    my ($class, $self) = @_;
    $self->{'func'}->{'default'} = [];
    bless $self, $class;
    return $self;
}

sub Site_Default { $COUNT++; die "injektor boom" if ($COUNT <= 30); }
sub KOMODO  { return; }
sub default { print "Content-Type: text/plain\n\nRPAGE"; }

1;
PAGE

# Adresar, jehoz nazev neni platny nazev balicku: nesmi se nacist (a nesmi shodit start).
put("${WEB}Pages/a-b/a-b.pm", "package Pages::a_b; our \$LOADED = 1; sub new { bless {}, shift } 1;\n");

put("${WEB}Services/sSvc/rb.tmpl",    "\n");
put("${WEB}Services/sSvc/rb_EN.tmpl", "\n");
put("${WEB}Services/sSvc/sSvc.pm", <<'SVC');
package Services::sSvc::sSvc;

use strict;

sub new { my ($class) = @_; return bless {requests => 0, flushed => 0}, $class; }

sub KOMODO { return; }

sub newRequest {
    my $self = shift;
    die "hook boom" if (delete $self->{'crash_newrequest'});
    $self->{'requests'}++;
}

sub flush { my $self = shift; $self->{'flushed'}++; }
sub crash { die "service boom"; }
sub boom  { die "service validator boom"; }
sub is_ok { my ($self, $v) = @_; return (($v eq 'ok') ? $v : undef); }

1;
SVC

# ---------------------------------------------------------------------------------------------
# 1. Libs::Validate
# ---------------------------------------------------------------------------------------------
{

    package T30::Upload;    # napodobuje CGI::File::Temp: objekt, ktery je v retezci nazvem souboru a v cisle adresou
    use overload '""' => sub { $_[0]->{'name'} }, '0+' => sub { 4242 }, 'fallback' => 1;
    sub new { my ($c, $n) = @_; return bless {name => $n}, $c; }
}

my $E = PWE::TestEnv->boot(app => $WEB, core => $ROOT, logout => 'ramdisk/engine.log', loglevel => 3);
my ($P, $S, $ST, $EN, $U, $W, $V, $LOG) = @{$E}{qw(PAGES SERVICES SITES ENTITIES USER WEB VALIDATE LOG)};
my $LOGFILE = "${WEB}ramdisk/engine.log";

# --- nove metody -----------------------------------------------------------------------------
is($V->secure_compare('abc', 'abc'), 1, 'secure_compare: shoda');
ok(!defined($V->secure_compare('abc', 'abd')),  'secure_compare: rozdil');
ok(!defined($V->secure_compare('abc', 'abcd')), 'secure_compare: jina delka');
ok(!defined($V->secure_compare(undef, undef)),  'secure_compare: undef neni shoda');
ok(!defined($V->secure_compare('', '')),        'secure_compare: prazdne hodnoty nejsou shoda');

is($V->escape_html(q{<a href="x" title='y'>&</a>}), '&lt;a href=&quot;x&quot; title=&#39;y&#39;&gt;&amp;&lt;/a&gt;', 'escape_html: & < > " \'');
is($V->escape_html(undef), '', 'escape_html: undef -> prazdny retezec');

my $js = $V->escape_js(qq{a'b"c\\d\n</script>&});
unlike($js, qr/['"\n<>&]/, 'escape_js: zadna uvozovka, novy radek ani < > & nezustane');
like($js, qr/\\\\d/, 'escape_js: zpetne lomitko zdvojeno');

is($V->is_local_url('/?page=x&func=y'), '/?page=x&func=y', 'is_local_url: cesta od korene');
is($V->is_local_url('?page=x'),         '?page=x',         'is_local_url: jen query');
is($V->is_local_url('a/b.html'),        'a/b.html',        'is_local_url: relativni cesta');
foreach my $bad ('//evil.example/x', 'http://evil.example/', 'javascript:alert(1)', '/\\evil.example', "/a\nSet-Cookie: x=1", ' /a', '', "/a\\b", 'data:text/html,x') {
    (my $show = $bad) =~ s/\n/\\n/g;
    ok(!defined($V->is_local_url($bad)), "is_local_url odmita '$show'");
}
ok(!defined($V->is_local_url(undef)), 'is_local_url: undef');

is($V->is_utf8("p\xc5\x99\xc3\xadli\xc5\xa1"), "p\xc5\x99\xc3\xadli\xc5\xa1", 'is_utf8: platne UTF-8');
is($V->is_utf8('ascii'), 'ascii', 'is_utf8: ASCII');
is($V->is_utf8(''), '', 'is_utf8: prazdny retezec je platny');
ok(!defined($V->is_utf8("\xff\xfe")),   'is_utf8: neplatna sekvence');
ok(!defined($V->is_utf8("\xc3")),       'is_utf8: useknuta sekvence');
ok(!defined($V->is_utf8("\xc0\xaf")),   'is_utf8: prodlouzene kodovani');
ok(!defined($V->is_utf8(undef)),        'is_utf8: undef');

is($V->is_same('abc', 'abc'), 'abc', 'is_same: retezcova shoda');
ok(!defined($V->is_same('1e3', '1000')), 'is_same: neporovnava ciselne (is_equal_to ano)');

# --- escape_jsinjection: uvozovky, objekt uploadu ---------------------------------------------
is($V->escape_jsinjection(q{" onmouseover="x" a='b'}), '&quot; onmouseover=&quot;x&quot; a=&#39;b&#39;', 'escape_jsinjection: uvozovky se escapuji (regrese: prosly)');
{
    my $up = T30::Upload->new('a<b>.txt');
    is(ref($V->escape_jsinjection($up)), 'T30::Upload', 'escape_jsinjection: objekt uploadu zustava objektem (regrese: znicil se handle)');
}

# --- vzory s $ pousti koncovy novy radek ------------------------------------------------------
ok(!defined($V->is_md5hex("abc\n")),         'is_md5hex: koncovy novy radek (regrese)');
ok(!defined($V->is_zipcode(0, "12345\n")),   'is_zipcode: koncovy novy radek (regrese)');
ok(!defined($V->is_zipcode(0, "1234\n")),    'is_zipcode: 4 cislice + novy radek (regrese: proslo jako 5 znaku)');

# is_zipcode v rules se vola s jedinym argumentem (hodnotou): neplatna hodnota nesmi projit
is($V->is_zipcode('12345'), 1, 'is_zipcode($value): 5 cislic');
foreach my $bad ('abc', '<script>alert(1)</script>', '1', '1234', '123456', "12345\n", ' 12345', '') {
    (my $label = $bad) =~ s/\n/\\n/g;
    ok(!defined($V->is_zipcode($bad)), "is_zipcode(\$value): '$label' neprojde (regrese: v rules proslo cokoli neprazdneho)");
}
ok(!defined($V->is_zipcode(undef)), 'is_zipcode($value): undef neprojde');
ok(!defined($V->validate(['is_zipcode', 'error_zip', '12345'])), 'pravidlo is_zipcode: platne PSC bez chyby');
is($V->validate(['is_zipcode', 'error_zip', 'abc']), 'error_zip', 'pravidlo is_zipcode: neplatna hodnota vraci chybu');
is($V->validate(['is_zipcode', 'error_zip', '12345', 1]), 'error_zip', 'pravidlo is_zipcode s argumentem navic neprojde');
is($V->is_zipcode(1, undef), 1, 'is_zipcode($null, $value): prazdna hodnota s $null projde jako driv');
ok(!defined($V->is_zipcode(0, undef)), 'is_zipcode($null, $value): prazdna hodnota bez $null neprojde');
ok(!defined($V->is_email("a\@b.cz\n")),      'is_email: koncovy novy radek (regrese)');
ok(!defined($V->is_percent("15%\n")),        'is_percent: koncovy novy radek (regrese)');

# --- is_email: delka a poradi kontrol ---------------------------------------------------------
ok(!defined($V->is_email(('a' x 300) . '@b.cz')), 'is_email: adresa nad 254 znaku (regrese: bez omezeni)');
{
    # Cas hledani v regexu Mail::RFC822::Address se s kazdou mezerou zdvojnasobuje; 23 mezer staci, aby byl
    # rozdil videt, a test bez opravy jeste dobehl (regex nejde prerusit signalem).
    my $t0   = time();
    my $evil = '"' . (' ' x 23) . '@b.cz';
    ok(!defined($V->is_email($evil)), 'is_email: uvozovka a mezery odmitnuty');
    ok((time() - $t0) < 1, 'is_email: bez exponencialniho hledani v cizim regexu (regrese: ReDoS)') or diag(sprintf('%.2f s', time() - $t0));
    ok(!defined($V->is_email(T30::Upload->new('a@b.cz'))), 'is_email: objekt neni adresa');
}

# --- ciselne validatory -----------------------------------------------------------------------
foreach my $bad ('+Inf', '-Inf', 'Infinity', 'NaN', '-NaN', '1e5', '1E5', ' 5', "5\n", '0 but true', '0x10', '') {
    (my $show = $bad) =~ s/\n/\\n/g;
    ok(!defined($V->is_numeric($bad)), "is_numeric odmita '$show' (regrese: nekonecno, NaN, exponent, mezery)");
}
foreach my $good ('0', '12', '-12', '+3', '12.5', '.5', '5.', '-0.25') {
    is($V->is_numeric($good), $good, "is_numeric prijima '$good'");
}
ok(!defined($V->is_between('+Inf', 0, undef)),     'is_between: +Inf neni v rozsahu (regrese)');
ok(!defined($V->is_greater_than('+Inf', 0)),       'is_greater_than: +Inf (regrese)');
ok(!defined($V->is_less_than('-Inf', 5)),          'is_less_than: -Inf (regrese)');
ok(!defined($V->is_percent('+Inf%')),              'is_percent: +Inf% (regrese)');
ok(!defined($V->is_sql_decimal('mysql', '-NaN', 65, 30, 0)), 'is_sql_decimal: NaN (regrese)');
is($V->is_between('12345678901.5', 0, undef), '12345678901.5', 'is_between: dlouhe desetinne cislo (regrese: odmitnuto / NaN)');
is($V->is_between('123456789012', 0, '999999999999'), '123456789012', 'is_between: dlouhe cele cislo');
ok(!defined($V->is_between('123456789012', 0, 5)), 'is_between: dlouhe cele cislo mimo rozsah');
{
    my $t0 = time();
    local $SIG{ALRM} = sub { die "timeout\n" };
    alarm(20);
    my @r = eval { ($V->is_integer('1e999999999'), $V->is_between('1e999999999', 0, 10), $V->is_int('1e99999999', 1), $V->is_sql_int('mysql', '1e99999999', 1), $V->is_even('1e99999999')) };
    alarm(0);
    is($@, '', 'exponentovy zapis: validatory dobehnou (regrese: obri Math::BigInt)');
    ok(!grep({ defined($_) } @r), 'exponentovy zapis neni cele cislo');
    ok((time() - $t0) < 3, 'exponentovy zapis: bez dlouheho vypoctu');
}
is($V->is_integer('12345678901234567890'), '12345678901234567890', 'is_integer: dlouhe cele cislo dal projde');
is($V->is_integer('-42'), '-42', 'is_integer: zaporne');

# --- prevzate validatory: nula v UNSIGNED sloupci, kalendar -----------------------------------
is($V->is_sql_decimal('mysql', '0', 10, 2, 1),    1, 'is_sql_decimal: nula v UNSIGNED sloupci (regrese: odmitnuta)');
is($V->is_sql_decimal('mysql', '0.00', 10, 2, 1), 1, 'is_sql_decimal: 0.00 v UNSIGNED sloupci');
ok(!defined($V->is_sql_decimal('mysql', '-1', 10, 2, 1)), 'is_sql_decimal: zaporne cislo v UNSIGNED sloupci ne');
ok(defined($V->is_date('2024-02-29')),  'is_date: 29. unor v prestupnem roce');
ok(!defined($V->is_date('2023-02-29')), 'is_date: 29. unor v neprestupnem roce (regrese)');
ok(!defined($V->is_date('2024-02-99')), 'is_date: den 99 (regrese: horni mez se porovnavala s mesicem)');
ok(!defined($V->is_date('2024-04-31')), 'is_date: 31. duben (regrese)');
ok(defined($V->is_date('2024-12-31')),  'is_date: 31. prosinec');

# --- parametr poslany jako upload (objekt) ----------------------------------------------------
{
    my $up = T30::Upload->new('1 OR 1=1<script>e');
    foreach my $drv (qw(mysql postgres)) {
        my @r = eval { ($V->is_sql_varchar($drv, $up, 255), $V->is_sql_int($drv, $up, 1), $V->is_sql_int($drv, $up, 0), $V->is_sql_tinyint($drv, $up, 1), $V->is_sql_decimal($drv, $up, 65, 30, 0)) };
        is($@, '', "$drv: objekt uploadu v is_sql_* neskonci vyjimkou (regrese: croak v is_varchar)");
        is($r[0], 1, "$drv: is_sql_varchar meri nazev souboru");
        ok(!grep({ defined($_) } @r[1 .. 4]), "$drv: objekt uploadu neni cislo (regrese: validoval se priznak unsigned)");
    }
    is($V->validate(['is_numeric', 'err', $up]), 'err', 'validate: objekt uploadu neprojde jako cislo (regrese)');
    is($V->validate(['is_percent', 'err', $up]), 'err', 'validate: objekt uploadu neprojde jako procento');
    ok(!defined($V->validate(['is_regx', 'err', T30::Upload->new('foto.png'), qr/\A[a-z]+\.png\z/])), 'validate: nazev nahraneho souboru jde dal overit vzorem');
}

# --- is_sql_varchar: znaky, bez croak ---------------------------------------------------------
is($V->is_sql_varchar('mysql', "\xc4\x9b\xc5\xa1\xc4\x8d", 3), 1, 'is_sql_varchar: delka ve znacich, ne v bajtech (regrese)');
ok(!defined($V->is_sql_varchar('mysql', "\xc4\x9b\xc5\xa1\xc4\x8d\xc5\x99", 3)), 'is_sql_varchar: 4 znaky do VARCHAR(3) ne');
foreach my $size (undef, 0, '', 100000) {
    my $r = eval { $V->is_sql_varchar('postgres', 'abc', $size) };
    is($@, '', 'is_sql_varchar: bez vyjimky pro delku ' . (defined($size) ? "'$size'" : 'undef') . ' (regrese: croak)');
    is($r, 1, 'is_sql_varchar: sloupec bez omezeni / s velkou delkou prijme hodnotu');
}
ok(!defined($V->is_sql_varchar('postgres', 'x' x 100001, 100000)), 'is_sql_varchar: delka nad 65535 se porovna');
is($V->is_sql_varchar('mysql', "a\nb", 3), 1, 'is_sql_varchar: hodnota s novym radkem');
ok(!defined($V->is_sql_varchar('mysql', undef, 3)), 'is_sql_varchar: undef');

# ---------------------------------------------------------------------------------------------
# 2. Libs::Pages - loader
# ---------------------------------------------------------------------------------------------
ok($P->isExistPage('sPage'), 'sPage nactena');
ok(!$P->isExistPage('a-b'), 'adresar s neplatnym nazvem balicku se nenacte');
{
    no warnings 'once';
    ok(!$Pages::a_b::LOADED, 'soubor z adresare s neplatnym nazvem se nespusti');
    ok($Pages::rPage::rPage::COUNT <= 2, 'padajici injektor: reload se neopakuje do nekonecna (regrese: rekurze)')
      or diag("pocet volani injektoru: $Pages::rPage::rPage::COUNT");
}
ok(!$P->isExistPage('rPage'), 'stranka s padajicim injektorem zustane odregistrovana');
ok(!defined($P->getPageObject('nope')),    'getPageObject neznama stranka -> undef (regrese: 1)');
ok(!defined($S->getServiceObject('nope')), 'getServiceObject neznama sluzba -> undef (regrese: 1)');
ok(!defined($ST->getSiteObject('nope')),   'getSiteObject neznamy vzhled -> undef (regrese: 1)');
like(slurp($LOGFILE), qr/\[W\].*sPage.*noerr/, 'start: varovani na akci s validaci bez atributu error');
unlike(slurp($LOGFILE), qr/\[W\].*sPage.*'form'/, 'start: akce s atributem error varovani nema');

sub call {
    my ($func, %o) = @_;
    my $env = {%{$o{'env'} || {}}};
    $env->{'REQUEST_METHOD'} = $o{'method'} if ($o{'method'});
    PWE::TestEnv::request($E, page => 'sPage', func => $func, params => ($o{'params'} || {}), env => $env);
    $U->setUid($o{'uid'}) if ($o{'uid'});
    $U->addGroup($_) foreach (@{$o{'groups'} || []});
    $o{'before'}->() if ($o{'before'});
    my $pg = $P->getPageObject('sPage');
    $pg->{'last_error'} = undef if ($pg);
    my ($out, $ret) = eval { PWE::TestEnv::capture(sub { $P->callPageFunc('sPage', $func) }) };
    my $died = $@;
    $pg = $P->getPageObject('sPage');
    my $err = ($pg ? $pg->{'last_error'} : undef);
    my $reason = ($P->can('getRejectReason') ? $P->getRejectReason() : undef);
    eval { PWE::TestEnv::finish($E) };
    return {out => $out, ret => $ret, err => $err, died => $died, reason => $reason};
}

sub is_ok_ret { my ($r, $name) = @_; ok((!$r->{'died'} and (!$r->{'ret'} or $r->{'ret'} eq '200')), $name) or diag("ret=" . (defined($r->{'ret'}) ? $r->{'ret'} : 'undef') . " died=$r->{'died'}"); }

# ---------------------------------------------------------------------------------------------
# 3. Obejiti deklarativni validace prazdnou prvni hodnotou (dispatch-2, validate-6)
# ---------------------------------------------------------------------------------------------
my $r = call('form', params => {age => ['', 'abc']});
is_deeply($r->{'err'}, ['error_age'], 'rules: prazdna prvni hodnota nevypne kontrolu dalsich (regrese: bez chyby)');
$r = call('form', params => {code => ['', 'abc']});
is_deeply($r->{'err'}, ['error_code'], 'rules Pages::: dalsi hodnota se overi');
$r = call('form', params => {age => ['', '20'], code => ['', 'ABC']});
ok(!$r->{'err'}, 'rules: prazdna hodnota se dal preskakuje, platna projde');
like($r->{'out'}, qr/FUNC form/, 'akce zavolana');
$r = call('form', params => {age => ''});
ok(!$r->{'err'}, 'rules: nevyplneny parametr se nevaliduje (beze zmeny)');
$r = call('form', params => {age => ['12', 'x']});
is_deeply($r->{'err'}, ['error_age'], 'rules: kazda hodnota zvlast (beze zmeny)');

PWE::TestEnv::request($E, page => 'sPage', func => 'list', params => {name => ['', '<b>', '', "'x'"]});
PWE::TestEnv::capture(sub { $P->callPageFunc('sPage', 'list') });
is_deeply($U->getParam('name', 'all'), ['', '&lt;b&gt;', '', '&#39;x&#39;'], 'replace pojmenovaneho parametru: i hodnoty za prazdnou, na spravne pozici (regrese: preskoceno)');
PWE::TestEnv::finish($E);

# ---------------------------------------------------------------------------------------------
# 4. Vyjimka ve fazi pristupu a validace nesmi opustit callPageFunc (dispatch-3, validate-4, infra-4)
# ---------------------------------------------------------------------------------------------
$r = call('typo', params => {x => 1});
is($r->{'died'}, '', 'preklep v nazvu validatoru: zadna vyjimka z callPageFunc (regrese: konec procesu)');
is($r->{'ret'}, 500, 'preklep v nazvu validatoru -> 500');

$r = call('boom', params => {x => 1});
is($r->{'died'}, '', 'padajici validator stranky: zadna vyjimka');
is($r->{'ret'}, 500, 'padajici validator stranky -> 500');
ok($P->isExistPage('sPage'), 'stranka je po padu validatoru nactena (regrese: zustala odregistrovana)');
ok(@{$W->getResourceBundleList('sPage', 'CZE')} > 0, 'resource bundle stranky po padu validatoru');
is($P->getPageObject('sPage')->{'autostarted'}, 1, 'reload po padu vola autostart (regrese)');

my $SV = $S->getServiceObject('sSvc');
$r = call('svcboom', params => {x => 1});
is($r->{'died'}, '', 'padajici validator sluzby: zadna vyjimka');
is($r->{'ret'}, 500, 'padajici validator sluzby -> 500');
is($S->getServiceObject('sSvc'), $SV, 'sluzba po padu validatoru: v registru tataz instance (regrese: odregistrovana)');

$r = call('badacc');
is($r->{'died'}, '', 'spatny tvar atributu func: zadna vyjimka');
is($r->{'ret'}, 500, 'spatny tvar atributu func -> 500 (ne povoleno)');
unlike(($r->{'out'} || ''), qr/FUNC badacc/, 'akce se spatnym atributem prav se nezavola');

$r = call('nested', params => {a => 1, difadd => 1});
is($r->{'died'}, '', 'vnoreny popis bez parameters: zadna vyjimka (regrese)');
like(($r->{'out'} || ''), qr/FUNC nested/, 'vnoreny popis bez parameters = nic se nekontroluje');

$r = call('default');
is_ok_ret($r, 'po vsech padech dal funguje bezny request');
like($r->{'out'}, qr/FUNC default/, 'default vykreslena');
$r = call('boom');
like($r->{'out'}, qr/FUNC boom/, 'akce s padajicim pravidlem bez parametru projde (pravidlo se preskoci)');

# validate() volane primo dal konci vyjimkou (kontrakt), ale modul zustava nacteny
eval { $P->validate(['Pages::sPage::is_boom', 'e', 1]) };
like($@, qr/Internal error/, 'PAGES->validate: pad validatoru = vyjimka pro primeho volajiciho');
ok($P->isExistPage('sPage'), 'PAGES->validate: stranka po padu znovu nactena (regrese)');
eval { $S->validate(['Services::sSvc::boom', 'e', 1]) };
like($@, qr/Internal error/, 'SERVICES->validate: pad validatoru = vyjimka pro primeho volajiciho');
is($S->getServiceObject('sSvc'), $SV, 'SERVICES->validate: sluzba zustava nactena (regrese)');
ok(!defined($S->validate(['Services::sSvc::is_ok', 'e', 'ok'])), 'SERVICES->validate: po padu dal funguje');

# pad akce: 500 a reload
$r = call('dies');
is($r->{'ret'}, 500, 'pad akce -> 500');

# ---------------------------------------------------------------------------------------------
# 5. Samoopraveni sluzby a vzhledu drzi tutez instanci (infra-5)
# ---------------------------------------------------------------------------------------------
is_deeply([$S->callServiceMethod('sSvc', 'crash')], [2, undef], 'pad sluzby -> (2, undef)');
is($S->getServiceObject('sSvc'), $SV, 'po padu sluzby je v registru tataz instance (regrese: nova)');
is($P->getPageObject('sPage')->ssvc, $S->getServiceObject('sSvc'), 'stranka a registr drzi stejny objekt sluzby');
{
    my ($req, $fl) = ($SV->{'requests'}, $SV->{'flushed'});
    $SV->{'crash_newrequest'} = 1;
    PWE::TestEnv::request($E, page => 'sPage');
    PWE::TestEnv::finish($E);
    PWE::TestEnv::request($E, page => 'sPage');
    PWE::TestEnv::finish($E);
    is($SV->{'requests'}, $req + 1, 'po padu newRequest dostava instance drzena strankou dalsi requesty (regrese)');
    is($SV->{'flushed'},  $fl + 2,  'flush dal chodi do instance drzene strankou (regrese)');
}
{
    no strict 'refs';
    no warnings 'once';
    my $site = $ST->getSiteObject('Default');
    *{ref($site) . '::t30crash'} = sub { die "site boom" };
    $ST->{'methods'}->{'Default'}->{'t30crash'} = 1;
    is_deeply([$ST->callSiteMethod('Default', 't30crash')], [2, undef], 'pad vzhledu -> (2, undef)');
    is($ST->getSiteObject('Default'), $site, 'po padu vzhledu je v registru tataz instance (regrese: nova)');
    ok($ST->isExistSiteMethod('Default', 'getIDP'), 'vzhled ma po padu dal sve metody');
}

# ---------------------------------------------------------------------------------------------
# 6. Omezeni akce na metodu (405) a HEAD
# ---------------------------------------------------------------------------------------------
$r = call('post_only');
is($r->{'ret'}, 405, 'akce jen pro POST volana pres GET -> 405');
is($r->{'reason'}, 'method', 'duvod odmitnuti: method');
unlike(($r->{'out'} || ''), qr/FUNC post_only/, 'akce se nezavolala');
is_deeply($P->getAllowedMethods('sPage', 'post_only'), ['POST', 'OPTIONS'], 'getAllowedMethods pro hlavicku Allow');
$r = call('post_only', method => 'HEAD');
is($r->{'ret'}, 405, 'HEAD na akci jen pro POST -> 405 (HEAD = jen akce dostupne pres GET)');
$r = call('post_only', method => 'POST');
like($r->{'out'}, qr/FUNC post_only/, 'POST na akci jen pro POST projde');
$r = call('default', method => 'HEAD');
like($r->{'out'}, qr/FUNC default/, 'HEAD na akci bez omezeni se zpracuje jako GET');
$r = call('default', method => 'DELETE');
like($r->{'out'}, qr/FUNC default/, 'akce bez atributu method: znama metoda projde (beze zmeny)');
ok(grep({ $_ eq 'HEAD' } @{$P->getAllowedMethods('sPage', 'default')}) > 0, 'getAllowedMethods bez atributu obsahuje HEAD');
{
    my $pg = $P->getPageObject('sPage');
    local $pg->{'method'}->{'default'} = 'get';
    $r = call('default', method => 'POST');
    is($r->{'ret'}, 405, 'atribut method jako retezec malymi pismeny');
    is_deeply($P->getAllowedMethods('sPage', 'default'), ['GET', 'HEAD', 'OPTIONS'], 'GET v atributu povoluje i HEAD');
}

# ---------------------------------------------------------------------------------------------
# 7. CSRF
# ---------------------------------------------------------------------------------------------
$r = call('form', method => 'POST');
like($r->{'out'}, qr/FUNC form/, 'http.csrf_check vypnuto (vychozi): POST bez tokenu projde (zpetna kompatibilita)');
$r = call('any_csrf', method => 'POST');
is($r->{'ret'}, 403, 'akce s csrf => 1: POST bez tokenu -> 403');
is($r->{'reason'}, 'csrf', 'duvod odmitnuti: csrf');
unlike(($r->{'out'} || ''), qr/FUNC any_csrf/, 'akce se nezavolala');
$r = call('any_csrf', method => 'POST', params => {csrf_token => 'spatny'});
is($r->{'ret'}, 403, 'akce s csrf => 1: spatny token -> 403');
$r = call('any_csrf');
is($r->{'ret'}, 403, 'akce s csrf => 1: i GET bez tokenu -> 403 (vyslovne chranena akce)');
{
    PWE::TestEnv::request($E, page => 'sPage', func => 'any_csrf', env => {REQUEST_METHOD => 'POST'});
    my $token = $U->csrfToken();
    $U->setParameter('csrf_token', [$token]);
    my ($out, $ret) = PWE::TestEnv::capture(sub { $P->callPageFunc('sPage', 'any_csrf') });
    like($out, qr/FUNC any_csrf/, 'akce s csrf => 1: platny token v parametru csrf_token projde');
    PWE::TestEnv::finish($E);

    my $env = PWE::TestEnv::request($E, page => 'sPage', func => 'any_csrf', env => {REQUEST_METHOD => 'POST'});
    $env->{'HTTP_X_CSRF_TOKEN'} = $U->csrfToken();
    ($out, $ret) = PWE::TestEnv::capture(sub { $P->callPageFunc('sPage', 'any_csrf') });
    like($out, qr/FUNC any_csrf/, 'platny token v hlavicce X-CSRF-Token projde');
    PWE::TestEnv::finish($E);
}
{
    local $E->{'CONF'}->{'http'}->{'csrf_check'} = 1;
    $r = call('form', method => 'POST');
    is($r->{'ret'}, 403, 'http.csrf_check = 1: POST bez tokenu -> 403');
    $r = call('form', method => 'PUT');
    is($r->{'ret'}, 403, 'http.csrf_check = 1: PUT bez tokenu -> 403');
    $r = call('form');
    like($r->{'out'}, qr/FUNC form/, 'http.csrf_check = 1: GET se nekontroluje');
    $r = call('form', method => 'HEAD');
    like($r->{'out'}, qr/FUNC form/, 'http.csrf_check = 1: HEAD se nekontroluje');
    $r = call('webhook', method => 'POST');
    like($r->{'out'}, qr/FUNC webhook/, 'akce s csrf => 0 (webhook): POST bez tokenu projde');

    PWE::TestEnv::request($E, page => 'sPage', func => 'form', env => {REQUEST_METHOD => 'POST'});
    $U->setParameter('csrf_token', [$U->csrfToken()]);
    my ($out) = PWE::TestEnv::capture(sub { $P->callPageFunc('sPage', 'form') });
    like($out, qr/FUNC form/, 'http.csrf_check = 1: POST s platnym tokenem projde');
    PWE::TestEnv::finish($E);
}

# ---------------------------------------------------------------------------------------------
# 8. 401 pro hosta, 403 pro prihlaseneho bez skupiny; interni akce
# ---------------------------------------------------------------------------------------------
$r = call('secret');
is($r->{'ret'}, 401, 'host bez skupiny -> 401');
$r = call('secret', uid => 7);
is($r->{'ret'}, 403, 'prihlaseny (uid) bez potrebne skupiny -> 403');
$r = call('secret', groups => ['user']);
is($r->{'ret'}, 403, 'uzivatel s jinou skupinou nez guest -> 403');
$r = call('secret', groups => ['admin']);
like($r->{'out'}, qr/FUNC secret/, 'uzivatel ve skupine projde');

$r = call('internal');
is($r->{'ret'}, 404, 'akce oznacena internal neni z requestu volatelna -> 404');
PWE::TestEnv::request($E, page => 'sPage', func => 'internal');
{
    my ($out, $ret) = PWE::TestEnv::capture(sub { $P->callPageFunc('sPage', 'internal', 1) });
    like($out, qr/FUNC internal/, 'interni volani enginu (3. argument) akci zavola');
}
PWE::TestEnv::finish($E);

# ---------------------------------------------------------------------------------------------
# 9. Validace bez atributu error; pwe.strict_validation
# ---------------------------------------------------------------------------------------------
$r = call('noerr');
like($r->{'out'}, qr/FUNC noerr/, 'bez atributu error se akce vola i pri chybe validace (dokumentovany kontrakt)');
is_deeply($P->getPageObject('sPage')->{'noerr_error'}, ['error_exist__id'], 'akce dostane pole chyb');
{
    local $E->{'CONF'}->{'pwe'}->{'strict_validation'} = 1;
    $r = call('noerr');
    is($r->{'ret'}, 400, 'pwe.strict_validation = 1: chyba validace bez atributu error -> 400');
    unlike(($r->{'out'} || ''), qr/FUNC noerr/, 'pwe.strict_validation = 1: akce se nezavola');
    $r = call('noerr', params => {id => 5});
    like($r->{'out'}, qr/FUNC noerr/, 'pwe.strict_validation = 1: platny vstup projde');
}
{
    # varovani pri nacteni stranky rika, co se pri chybe validace opravdu stane; akce json (400 s chybami
    # podle parametru) a s pwe.strict_validation i akce cli (navratovy kod 4) varovani nemaji
    my $OBJ   = $P->getPageObject('sPage');
    my $check = sub {
        my $from = length(slurp($LOGFILE));
        $P->checkPageAtributes('sPage');
        return join("\n", grep { /akce 'noerr'/ } split(/\n/, substr(slurp($LOGFILE), $from)));
    };
    like($check->(), qr/\[W\].*Page sPage: akce 'noerr' ma validaci \(defined\) bez atributu 'error' - pri chybe validace se akce presto zavola\z/,
        'varovani bez pwe.strict_validation: akce se presto zavola');
    {
        local $E->{'CONF'}->{'pwe'}->{'strict_validation'} = 1;
        like($check->(), qr/\[W\].*akce 'noerr' ma validaci \(defined\) bez atributu 'error' - pri chybe validace engine odpovi kodem 400 bez textu chyby \(pwe\.strict_validation\)\z/,
            'varovani s pwe.strict_validation: engine odpovi kodem 400');
        local $OBJ->{'cli'} = {'noerr' => 1};
        is($check->(), '', 'akce cli s pwe.strict_validation: bez varovani (chyba validace = navratovy kod 4)');
    }
    {
        local $OBJ->{'cli'} = {'noerr' => 1};
        like($check->(), qr/se akce presto zavola\z/, 'akce cli bez pwe.strict_validation: varovani zustava (akce by se zavolala s chybami)');
    }
    {
        local $OBJ->{'json'} = {'noerr' => 1};
        is($check->(), '', 'akce json: bez varovani (chyba validace = 400 s chybami podle parametru)');
        local $E->{'CONF'}->{'pwe'}->{'strict_validation'} = 1;
        is($check->(), '', 'akce json s pwe.strict_validation: bez varovani');
    }
}

# ---------------------------------------------------------------------------------------------
# 10. Sdilena instance entity si nesmi drzet chybovy stav (dao-3); exist/validate/unique po hodnotach
# ---------------------------------------------------------------------------------------------
{

    package T30::Stmt;
    sub new { my ($c, $v) = @_; return bless {v => $v}, $c; }
    sub fetchrow_array { return $_[0]->{'v'}; }
    sub finish         { return 1; }

    package T30::Entity;    # napodobuje sdilenou instanci entity (Libs::MyDBI::DAO)
    sub new { return bless {errors => {}, cleared => 0, unique => 1, selects => []}, $_[0]; }
    sub getTableName          { return 'mock'; }
    sub setUniqueCheckValue   { $_[0]->{'unique'} = $_[1]; }
    sub existsPublicMethodName { return ($_[1] eq 'login' or $_[1] eq 'crash') ? 1 : 0; }
    sub clearAllMethod        { $_[0]->{'errors'} = {}; $_[0]->{'cleared'}++; $_[0]->{'unique'} = 1; }
    sub getErrorList          { return [keys %{$_[0]->{'errors'}}]; }
    sub error                 { return ($_[0]->{'dberror'} or keys %{$_[0]->{'errors'}}) ? 1 : 0; }
    sub existsUniqueError     { return 0; }
    sub login {
        my ($self, $v) = @_;
        if (length($v) > 5) { $self->{'errors'}->{'too long'} = 1; return undef; }
        return $v;
    }
    sub crash  { die "setter boom"; }
    sub select { my ($self, $sql, $bind) = @_; push(@{$self->{'selects'}}, $bind->[0]); return T30::Stmt->new($bind->[0] eq 'known' ? 1 : undef); }
}
my $MOCK = T30::Entity->new();
$EN->{'entities'}->{'Mock'} = $MOCK;

$r = call('exist', params => {login => 'toolongvalue'});
is_deeply($r->{'err'}, ['Internal_error-int_validate:mock:login'], 'exist: neplatna hodnota -> interni chyba validace');
$r = call('exist', params => {login => 'known'});
ok(!$r->{'err'}, 'exist: po neplatne hodnote dalsi request s platnou hodnotou projde (regrese: chyba zustala na sdilene entite)')
  or diag(join(',', @{$r->{'err'} || []}));
is(scalar(@{$MOCK->getErrorList()}), 0, 'exist: sdilena entita po kontrole bez chyboveho stavu');
$r = call('exist', params => {login => 'nob'});
is_deeply($r->{'err'}, ['error_not_exist__login'], 'exist: neexistujici hodnota');
{
    local $MOCK->{'dberror'} = 1;    # chyba jineho dotazu na sdilenem spojeni nesmi vyradit kontrolu
    $r = call('exist', params => {login => 'known'});
    ok(!$r->{'err'}, 'exist: rozhoduje seznam chyb entity, ne chyba spojeni (regrese)');
}
$MOCK->{'selects'} = [];
$r = call('exist', params => {login => ['', 'nob']});
is_deeply($r->{'err'}, ['error_not_exist__login'], 'exist: prazdna prvni hodnota nevypne kontrolu dalsich (regrese)');
is_deeply($MOCK->{'selects'}, ['nob'], 'exist: prazdna hodnota se do dotazu neposila');
{
    my $pg = $P->getPageObject('sPage');
    local $pg->{'exist'}->{'exist'} = [{entity => 'Entities::Mock', parameters => ['login#crash'], exist => 0}];
    $r = call('exist', params => {login => 'x'});
    is($r->{'died'}, '', 'exist: padajici setter entity neskonci vyjimkou');
    ok(($r->{'err'} and grep({ /^Internal_error-entity_crashed:Mock:crash$/ } @{$r->{'err'}})), 'exist: padajici setter -> interni chyba')
      or diag(explain($r));
    is($MOCK->{'unique'}, 1, 'exist: kontrola unikatnosti na sdilene entite je po padu zpet zapnuta');
}
{
    my $pg = $P->getPageObject('sPage');
    local $pg->{'replace'}->{'exist'} = {login => ['Entities::Nope::fix']};
    $r = call('exist', params => {login => 'x'});
    is($r->{'died'}, '', 'replace s neznamou entitou: zadna vyjimka (regrese)');
    ok($r->{'err'}, 'replace s neznamou entitou: chyba validace');
    local $pg->{'replace'}->{'exist'} = {login => ['Services::Nope::fix']};
    $r = call('exist', params => {login => 'x'});
    is($r->{'died'}, '', 'replace s neznamou sluzbou: zadna vyjimka (regrese: metoda nad "1")');
    ok(($r->{'err'} or $r->{'ret'}), 'replace s neznamou sluzbou: chyba');
}

# ---------------------------------------------------------------------------------------------
# 11. Hodnoty z requestu v logu (dispatch-10)
# ---------------------------------------------------------------------------------------------
{
    open(my $trunc, '>', $LOGFILE);
    close($trunc);
    call('form', params => {pass => "Tajne-Heslo-123", age => "12x\n[E] podvrzeny radek"});
    my $log = slurp($LOGFILE);
    unlike($log, qr/Tajne-Heslo-123/, 'log: hodnota parametru s heslem se nezapisuje (regrese)');
    unlike($log, qr/^\[E\] podvrzeny/m, 'log: hodnota s novym radkem nevytvori dalsi radek logu (regrese)');
    like($log, qr/Invalid rule/, 'log: chyba pravidla se dal zapisuje');

    # Chyba vstupu navstevnika neni chyba aplikace: zapisuje se urovni [W], ne [E]
    # (regrese: preklep navstevnika vypadal v logu jako chyba aplikace). Uroven urcuje log.validation_level.
    like($log, qr/^\[[^\]]*\] \S+ \[\S+\] \[W\] \S+ :: Invalid rule: /m, 'log: nesplnene pravidlo je zaznam urovne [W]');
    unlike($log, qr/ \[E\] \S+ :: (?:Invalid rule|Invalid input parameter|Not-defined input parameter)/, 'regrese: chyba vstupu navstevnika se nezapisuje urovni [E]');
    like($log, qr/ \[W\] Libs::Pages:\d+ :: Invalid rule/, 'log: zaznam nese paket a radek validace');

    open($trunc, '>', $LOGFILE);
    close($trunc);
    call('nested', params => {});
    $log = slurp($LOGFILE);
    like($log, qr/^\[[^\]]*\] \S+ \[\S+\] \[W\] \S+ :: Not-defined input parameter/m, 'log: chybejici povinny parametr je zaznam urovne [W]');
    unlike($log, qr/ \[E\] \S+ :: Not-defined input parameter/, 'regrese: chybejici parametr se nezapisuje urovni [E]');

    my $logconf = $E->{'CONF'}->{'log'};
    local $logconf->{'validation_level'} = 'error';
    open($trunc, '>', $LOGFILE);
    close($trunc);
    call('form', params => {pass => "x", age => "12x"});
    $log = slurp($LOGFILE);
    like($log, qr/^\[[^\]]*\] \S+ \[\S+\] \[E\] \S+ :: Invalid rule: /m, 'log.validation_level => error: chyba pravidla urovni [E] (chovani pred 3.0.0)');

    local $logconf->{'validation_level'} = 'info';
    open($trunc, '>', $LOGFILE);
    close($trunc);
    call('form', params => {pass => "x", age => "12x"});
    $log = slurp($LOGFILE);
    like($log, qr/^\[[^\]]*\] \S+ \[\S+\] \[I\] \S+ :: Invalid rule: /m, 'log.validation_level => info: chyba pravidla urovni [I]');

    local $logconf->{'validation_level'} = 'smazat-vse';
    open($trunc, '>', $LOGFILE);
    close($trunc);
    call('form', params => {pass => "x", age => "12x"});
    $log = slurp($LOGFILE);
    like($log, qr/^\[[^\]]*\] \S+ \[\S+\] \[W\] \S+ :: Invalid rule: /m, 'log.validation_level s neznamou hodnotou = warning');
}

# ---------------------------------------------------------------------------------------------
# 12. pwe.fcgi - jednorazove CGI
# ---------------------------------------------------------------------------------------------
SKIP: {
    skip 'chybi Template / CGI::Fast', 1 unless (eval { require Template; require CGI::Fast; require PWE::ToolEnv; 1 });
    PWE::ToolEnv->import(qw(run_cgi parse_response));
    my $has_status = (slurp("$ROOT/Pages/errorPage/errorPage.pm") =~ /^sub status\b/m) ? 1 : 0;
    diag("errorPage::status " . ($has_status ? 'existuje' : 'zatim neexistuje (nahradni e401/e500)'));

    my $cgi = sub {
        my (%o) = @_;
        my ($out, $err) = run_cgi($WEB, core => $ROOT, loglevel => 3, %o);
        my $rc = $? >> 8;
        my $res = parse_response($out);
        return {%{$res}, raw => $out, log => $err, rc => $rc};
    };

    my $x = $cgi->(query => 'page=sPage&func=default');
    is($x->{'status'}, 200, 'CGI: bezna stranka 200');
    like($x->{'body'}, qr/FUNC default/, 'CGI: telo stranky');
    like($x->{'log'}, qr/Page printed .*page:sPage func:default result:'200, OK'/, 'CGI: radek logu requestu');
    like($x->{'log'}, qr/\[\d+:[0-9a-f]{12}\]/, 'CGI: radek logu nese vygenerovane id requestu');

    # --- vyjimka ve validaci: 500 a radne ukonceni --------------------------------------------
    $x = $cgi->(query => 'page=sPage&func=typo&x=1');
    is($x->{'status'}, 500, 'CGI: preklep ve validatoru -> 500 (regrese: prazdna odpoved)');
    is($x->{'rc'}, 0, 'CGI: proces skoncil s kodem 0 (regrese: neodchycena vyjimka)');
    $x = $cgi->(query => 'page=sPage&func=boom&x=1');
    is($x->{'status'}, 500, 'CGI: padajici validator -> 500');
    is($x->{'rc'}, 0, 'CGI: padajici validator, kod 0');

    # --- navratove kody stranek ---------------------------------------------------------------
    $x = $cgi->(query => 'page=sPage&func=ret403');
    is($x->{'status'}, ($has_status ? 403 : 401), 'CGI: akce vraci 403 -> chybova stranka (regrese: prazdna odpoved 200)');
    ok(length($x->{'body'}) > 0, 'CGI: 403 ma telo');
    like($x->{'log'}, qr/result:'403/, 'CGI: 403 v logu (regrese: 200, OK)');
    $x = $cgi->(query => 'page=sPage&func=ret503');
    is($x->{'status'}, ($has_status ? 503 : 500), 'CGI: akce vraci 503 -> chybova stranka');
    $x = $cgi->(query => 'page=sPage&func=ret302');
    is($x->{'status'}, 302, 'CGI: navratova hodnota pod 400 se nemapuje na chybovou stranku');
    $x = $cgi->(query => 'page=sPage&func=secret');
    is($x->{'status'}, 401, 'CGI: host bez prav -> 401');
    $x = $cgi->(query => 'page=sPage&func=internal');
    is($x->{'status'}, 404, 'CGI: interni akce -> 404');

    # --- metoda -------------------------------------------------------------------------------
    $x = $cgi->(query => 'page=sPage&func=post_only');
    is($x->{'status'}, ($has_status ? 405 : 500), 'CGI: GET na akci jen pro POST -> 405');
    is($x->{'headers'}->{'allow'}, 'POST, OPTIONS', 'CGI: 405 nese hlavicku Allow');
    $x = $cgi->(post => 'page=sPage&func=post_only', query => '');
    is($x->{'status'}, 200, 'CGI: POST na akci jen pro POST');

    $x = $cgi->(query => 'page=sPage&func=default', env => {REQUEST_METHOD => 'HEAD'});
    is($x->{'status'}, 200, 'CGI HEAD: 200');
    like($x->{'headers'}->{'content-type'}, qr{text/plain}, 'CGI HEAD: hlavicky stranky');
    is($x->{'body'}, '', 'CGI HEAD: bez tela (regrese: cela stranka)');
    $x = $cgi->(query => 'page=nope', env => {REQUEST_METHOD => 'HEAD'});
    is($x->{'status'}, 404, 'CGI HEAD: 404');
    is($x->{'body'}, '', 'CGI HEAD: ani chybova stranka nema telo');
    $x = $cgi->(query => 'page=sPage&func=post_only', env => {REQUEST_METHOD => 'HEAD'});
    is($x->{'headers'}->{'allow'}, 'POST, OPTIONS', 'CGI HEAD na akci jen pro POST: Allow');
    isnt($x->{'status'}, 200, 'CGI HEAD na akci jen pro POST neni 200');

    $x = $cgi->(query => 'page=sPage&func=default', env => {REQUEST_METHOD => 'OPTIONS'});
    is($x->{'status'}, 204, 'CGI OPTIONS: 204');
    like($x->{'headers'}->{'allow'}, qr/\bGET\b.*\bPOST\b/, 'CGI OPTIONS: Allow');
    unlike($x->{'raw'}, qr/FUNC default/, 'CGI OPTIONS: stranka se nevola');
    unlike($x->{'raw'}, qr/^Set-Cookie:/mi, 'CGI OPTIONS: bez cookie');
    $x = $cgi->(query => 'page=sPage&func=post_only', env => {REQUEST_METHOD => 'OPTIONS'});
    is($x->{'headers'}->{'allow'}, 'POST, OPTIONS', 'CGI OPTIONS: Allow podle atributu method');

    $x = $cgi->(query => 'page=sPage&func=default', env => {REQUEST_METHOD => 'TRACE'});
    is($x->{'status'}, 405, 'CGI: neznama metoda TRACE -> 405');
    ok(defined($x->{'headers'}->{'allow'}), 'CGI: 405 pro neznamou metodu nese Allow');
    unlike($x->{'raw'}, qr/FUNC default/, 'CGI: stranka se pro neznamou metodu nevola');

    # --- CSRF pres cely engine ----------------------------------------------------------------
    $x = $cgi->(post => 'page=sPage&func=form', query => '', env => {PWE_CONF_http_csrf_check => 1});
    is($x->{'status'}, ($has_status ? 403 : 401), 'CGI: http.csrf_check = 1, POST bez tokenu -> 403');
    unlike($x->{'raw'}, qr/FUNC form/, 'CGI: akce se bez tokenu nezavola');
    $x = $cgi->(post => 'page=sPage&func=webhook', query => '', env => {PWE_CONF_http_csrf_check => 1});
    is($x->{'status'}, 200, 'CGI: webhook (csrf => 0) projde');
    $x = $cgi->(post => 'page=nope', query => '', env => {PWE_CONF_http_csrf_check => 1});
    is($x->{'status'}, 404, 'CGI: POST na neznamou stranku je 404 i se zapnutou kontrolou CSRF (chybova stranka se nekontroluje)');
    unlike($x->{'log'}, qr/Unknown page/, 'regrese: request na neznamou stranku zapsal do logu trikrat [E] Unknown page (chyba klienta neni chyba aplikace)') or diag($x->{'log'});
    $x = $cgi->(query => 'page=nope&func=x', env => {HTTP_ORIGIN => 'https://app.example', HTTP_ACCEPT => 'application/json'});
    is($x->{'status'}, 404, 'CGI: GET na neznamou stranku s hlavickou Origin je 404');
    unlike($x->{'log'}, qr/Unknown page/, '... take bez chyby v logu') or diag($x->{'log'});
    $x = $cgi->(query => 'page=nope', method => 'OPTIONS', env => {HTTP_ORIGIN => 'https://app.example', HTTP_ACCESS_CONTROL_REQUEST_METHOD => 'POST'});
    unlike($x->{'log'}, qr/Unknown page/, 'CGI: predbezny dotaz CORS na neznamou stranku chybu do logu nepise') or diag($x->{'log'});
    $x = $cgi->(post => 'page=sPage&func=form', query => '');
    is($x->{'status'}, 200, 'CGI: bez http.csrf_check POST projde (zpetna kompatibilita)');

    # --- web s vlastni strankou errorPage bez metody status (starsi web) -----------------------
    {
        my $WEB2 = "$TMP/web2/";
        system('cp', '-r', $WEB, $WEB2) == 0 or die "cp: $?";
        put("${WEB2}Pages/errorPage/rb.tmpl",    "\n");
        put("${WEB2}Pages/errorPage/rb_EN.tmpl", "\n");
        put("${WEB2}Pages/errorPage/errorPage.pm", <<'PAGE');
package Pages::errorPage::errorPage;

use strict;

sub new {
    my ($class, $self) = @_;
    $self->{'func'}->{$_} = [] foreach (qw(e400 e401 e404 e500));
    bless $self, $class;
    return $self;
}

sub KOMODO { return; }
sub e400   { print "Status: 400\nContent-Type: text/plain\n\nOWN 400"; }
sub e401   { print "Status: 401\nContent-Type: text/plain\n\nOWN 401"; }
sub e404   { print "Status: 404\nContent-Type: text/plain\n\nOWN 404"; }
sub e500   { print "Status: 500\nContent-Type: text/plain\n\nOWN 500"; }

1;
PAGE
        my $own = sub {
            my (%o) = @_;
            my ($out, $err) = run_cgi($WEB2, core => $ROOT, loglevel => 3, %o);
            return {%{parse_response($out)}, raw => $out, log => $err};
        };
        my $y = $own->(query => 'page=nope');
        is($y->{'status'}, 404, 'vlastni errorPage webu: 404');
        like($y->{'body'}, qr/OWN 404/, 'vlastni errorPage webu: e404 se vola dal');
        $y = $own->(query => 'page=sPage&func=ret403');
        is($y->{'status'}, 401, 'vlastni errorPage bez status: 403 se vykresli jako e401');
        like($y->{'log'}, qr/result:'403/, 'vlastni errorPage bez status: v logu zustava 403');
        $y = $own->(query => 'page=sPage&func=ret503');
        is($y->{'status'}, 500, 'vlastni errorPage bez status: 503 se vykresli jako e500');
        $y = $own->(query => 'page=sPage&func=post_only');
        is($y->{'status'}, 500, 'vlastni errorPage bez status: 405 se vykresli jako e500');
        is($y->{'headers'}->{'allow'}, 'POST, OPTIONS', 'vlastni errorPage bez status: hlavicku Allow doplni engine');
        like($y->{'body'}, qr/OWN 500/, 'vlastni errorPage bez status: telo chybove stranky webu');
        $y = $own->(query => 'page=sPage&func=typo&x=1');
        is($y->{'status'}, 500, 'vlastni errorPage: vyjimka ve validaci -> e500');
    }

    # --- health endpoint ----------------------------------------------------------------------
    $x = $cgi->(script => '/healthz', query => '');
    is($x->{'status'}, 200, 'health: 200');
    like($x->{'body'}, qr/\Aok\s*\z/, 'health: telo ok');
    unlike($x->{'raw'}, qr/^Set-Cookie:/mi, 'health: bez cookie');
    my @opts = glob("${WEB}ramdisk/opts/*/*");
    $x = $cgi->(script => '/healthz', query => '', env => {PWE_CONF_pwe_health_path => '/zdravi'});
    isnt($x->{'status'}, 200, 'health: jina cesta v pwe.health_path -> /healthz uz neni health');
    $x = $cgi->(script => '/zdravi', query => '', env => {PWE_CONF_pwe_health_path => '/zdravi'});
    is($x->{'status'}, 200, 'health: nastavitelna cesta');

    # --- id requestu --------------------------------------------------------------------------
    $x = $cgi->(query => 'page=sPage&func=default', env => {HTTP_X_REQUEST_ID => "abc-123<x>\tz"});
    like($x->{'log'}, qr/\[\d+:abc-123xz\]/, 'id requestu z hlavicky X-Request-Id, ocistene');

    # --- parametr opt z requestu nevypina ukladani session ------------------------------------
    PWE::TestEnv::reset_ramdisk($WEB);
    $x = $cgi->(query => 'page=sPage&func=setopt&opt=0');
    is($x->{'status'}, 200, 'CGI: setopt');
    my @files = glob("${WEB}ramdisk/opts/*/*.bin");
    is(scalar(@files), 1, 'parametr opt=0 z requestu ukladani session nevypne (regrese)');

    # --- kontrola UTF-8 -----------------------------------------------------------------------
    $x = $cgi->(query => 'page=sPage&func=default&x=%ff%fe');
    is($x->{'status'}, 200, 'pwe.utf8_check vypnuto (vychozi): neplatne UTF-8 projde (zpetna kompatibilita)');
    $x = $cgi->(query => 'page=sPage&func=default&x=%ff%fe', env => {PWE_CONF_pwe_utf8_check => 1});
    is($x->{'status'}, 400, 'pwe.utf8_check = 1: neplatne UTF-8 v parametru -> 400');
    unlike($x->{'raw'}, qr/FUNC default/, 'pwe.utf8_check = 1: stranka se nevola');
    $x = $cgi->(query => 'page=sPage&func=default&x=%c5%99', env => {PWE_CONF_pwe_utf8_check => 1});
    is($x->{'status'}, 200, 'pwe.utf8_check = 1: platne UTF-8 projde');

    # --- staticke soubory ---------------------------------------------------------------------
    $x = $cgi->(script => '/static/a.txt', query => '');
    is($x->{'status'}, 200, 'staticky soubor z assets_dir');
    like($x->{'body'}, qr/STATIC-A/, 'obsah statickeho souboru');
    $x = $cgi->(script => '/conf/secret.conf', query => '');
    is($x->{'status'}, 401, 'existujici soubor mimo assets: 401 (vychozi, zpetna kompatibilita)');
    unlike($x->{'raw'}, qr/SECRET/, 'soubor mimo assets se neposila');
    $x = $cgi->(script => '/conf/secret.conf', query => '', env => {PWE_CONF_pwe_static_deny_status => 404});
    is($x->{'status'}, 404, 'pwe.static_deny_status = 404: existujici soubor mimo assets se nelisi od neexistujiciho');
    $x = $cgi->(script => '/conf/../conf/secret.conf', query => '', env => {PWE_CONF_pwe_static_deny_status => 404});
    is($x->{'status'}, 404, 'pwe.static_deny_status = 404: i cesta s ..');
    PWE::TestEnv::reset_ramdisk($WEB);
    $x = $cgi->(script => '/static/a.txt', query => '', env => {PWE_CONF_pwe_static_session => 0}, cookie => 'PWE-T30=C0' . ('A' x 32));
    is($x->{'status'}, 200, 'pwe.static_session = 0: staticky soubor');
    like($x->{'body'}, qr/STATIC-A/, 'pwe.static_session = 0: obsah');
    $x = $cgi->(script => '/nic/neni.txt', query => '', env => {PWE_CONF_pwe_static_session => 0});
    is($x->{'status'}, 404, 'pwe.static_session = 0: 404');

    # --- SCRIPT_FILENAME ----------------------------------------------------------------------
    $x = $cgi->(script => './pwe.fcgi', query => 'page=sPage&func=default');
    is($x->{'status'}, 200, 'SCRIPT_FILENAME ./pwe.fcgi je stranka (regrese: 401)');
    $x = $cgi->(script => "$ROOT/pwe.fcgi", query => 'page=sPage&func=default');
    is($x->{'status'}, 200, 'SCRIPT_FILENAME jako absolutni cesta skriptu je stranka (regrese: 404)');
    $x = $cgi->(script => '', query => 'page=sPage&func=ip');
    like($x->{'body'}, qr/IP=/, 'prazdne SCRIPT_FILENAME: vola se pozadovana stranka');

    # --- jednorazove CGI bez webserveru: REMOTE_ADDR ------------------------------------------
    $x = $cgi->(query => 'page=sPage&func=ip', env => {REMOTE_ADDR => ''});
    like($x->{'body'}, qr/IP=127\.0\.0\.1\b/, 'jednorazove CGI bez REMOTE_ADDR: 127.0.0.1');

    # --- umask po daemonize -------------------------------------------------------------------
    $x = $cgi->(query => 'page=sPage&func=umask', env => {FCGI_DAEMONIZE => 1});
    like($x->{'body'}, qr/UMASK 0[0-7][2367][2367]\b/, 'daemonize: umask nepovoli zapis skupine a ostatnim (regrese: umask 0)') or diag($x->{'raw'});
}

# ---------------------------------------------------------------------------------------------
# 13. pwe.fcgi - skutecny FastCGI server: vyjimka neshodi proces
# ---------------------------------------------------------------------------------------------
SKIP: {
    skip 'chybi Template / CGI::Fast', 1 unless (eval { require Template; require CGI::Fast; require PWE::TestServer; 1 });
    PWE::TestServer->import(qw(free_port port_open wait_for start_server alive exit_status fcgi_get));
    my $port = free_port();
    skip 'neni volny port', 1 unless ($port);
    PWE::TestEnv::reset_ramdisk($WEB);
    my $errf = "$TMP/server.err";
    my %env = (
        'PATH'                  => ($ENV{'PATH'} || '/usr/bin:/bin'),
        'PERL5LIB'              => "$WEB:$ROOT",
        'PWE_CONF_pwe_home'     => $WEB,
        'PWE_CONF_pwe_core'     => "$ROOT/",
        'PWE_CONF_log_loglevel' => 3,
        'PWE_CONF_log_logout'   => 'STDERR',
        'FCGI_SOCKET_PATH'      => "127.0.0.1:$port",
    );
    my $pid = start_server(script => "$ROOT/pwe.fcgi", cwd => $WEB, err => $errf, env => \%env);
    my $up  = wait_for(sub { port_open($port) or !alive($pid) }, 30);
    ok(($up and alive($pid)), 'server nastartoval') or diag(slurp($errf));

  SKIP: {
        skip 'server nebezi', 1 unless (alive($pid));
        my ($done, $out) = fcgi_get($port, 'page=sPage&func=default');
        like($out, qr/FUNC default/, 'server: bezny request');

        foreach my $q ('page=sPage&func=typo&x=1', 'page=sPage&func=boom&x=1', 'page=sPage&func=svcboom&x=1', 'page=sPage&func=badacc', 'page=sPage&func=dies') {
            ($done, $out) = fcgi_get($port, $q);
            ok($done, "server: '$q' dostal celou odpoved (regrese: spojeni spadlo)");
            like($out, qr/^Status: 500/m, "server: '$q' -> 500");
            ok(alive($pid), "server: po '$q' proces bezi dal (regrese: konec procesu)");
        }
        ($done, $out) = fcgi_get($port, 'page=sPage&func=default');
        like($out, qr/FUNC default/, 'server: po vyjimkach dal obsluhuje requesty');

        ($done, $out) = fcgi_get($port, '', script => '/healthz');
        like($out, qr/\n\r?\nok\s*\z/, 'server: health endpoint') or diag($out);
        unlike($out, qr/^Set-Cookie:/mi, 'server: health bez cookie');

        ($done, $out) = fcgi_get($port, '', body => 'page=sPage&func=post_only');
        like($out, qr/FUNC post_only/, 'server: POST');

        kill('TERM', $pid);
        ok(wait_for(sub { !alive($pid) }, 15), 'server: TERM ukonci proces');
        my $st = exit_status($pid);
        is(($st ? $st->{'code'} : -1), 0, 'server: navratovy kod 0');
        my $log = slurp($errf);
        is(scalar(() = $log =~ /Page printed/g), 8, 'server: radek logu za kazdy request stranky (health se neloguje jako stranka)') or diag($log);
        unlike($log, qr/Deep recursion|Out of memory/, 'server: log bez rekurze');
    }
    kill('KILL', $pid) if (alive($pid));
}

done_testing();
