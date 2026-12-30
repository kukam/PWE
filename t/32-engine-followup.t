#!/usr/bin/env perl
# Dokonceni auditu enginu (3. vlna): zprava (messenger) z drivejsiho requestu na chybove strance,
# templates/DumpData.tmpl jen ve vyvojovem rezimu, adresar docasnych souboru uploadu (pwe.cgi_tmpdirectory),
# health endpoint nad databazi (vcetne vetve 503) a rozepsana odpoved pri padu akce.
#
# Test si sve weby zaklada sam v docasnem adresari (dva koreny: pwe.home = docasny web, pwe.core = engine),
# fixture weby v t/fixtures nemeni. Databazi nahrazuje ovladac podstrceny webem (Libs/MyDBI/DRIVER/MySQL.pm
# ve webu ma prednost pred ovladacem enginu), takze bezi cely engine vcetne pwe.fcgi bez databazoveho serveru.
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Temp qw(tempdir);
use File::Path qw(make_path remove_tree);
use POSIX ();
use lib "$FindBin::Bin/lib";
use PWE::TestEnv;

my $ROOT = PWE::TestEnv::root();
my $TMP  = tempdir('pwe-t32-XXXXXX', TMPDIR => 1, CLEANUP => 1);
my $WEB  = "$TMP/web/";     # web bez databaze, vzhled enginu (zpravy v opts)
my $WEBS = "$TMP/webs/";    # web s vlastnim ulozistem zprav ve vzhledu (jako vzhled nad sluzbou Session)
my $WEBD = "$TMP/webd/";    # web s databazi (podstrceny ovladac)
my $SYSTMP = "$TMP/systmp"; # "systemovy" docasny adresar requestu (TMPDIR)
make_path($SYSTMP);

sub put {
    my ($file, $text) = @_;
    (my $dir = $file) =~ s{/[^/]+$}{};
    make_path($dir) unless (-d $dir);
    open(my $fh, '>', $file) or die "$file: $!";
    binmode($fh);
    print $fh $text;
    close($fh);
}

sub slurp {
    my ($file) = @_;
    open(my $fh, '<', $file) or return '';
    binmode($fh);
    local $/;
    my $t = <$fh>;
    close($fh);
    return (defined($t) ? $t : '');
}

sub files_in {
    my ($dir) = @_;
    opendir(my $dh, $dir) or return ();
    my @f = grep { $_ ne '.' and $_ ne '..' } readdir($dh);
    closedir($dh);
    return @f;
}

# Rozlozi CGI vystup na { status, headers => { nazev malymi pismeny => hodnota }, body }.
sub parse {
    my ($out) = @_;
    $out = '' unless (defined($out));
    my ($head, $body) = split(/\r?\n\r?\n/, $out, 2);
    my %headers;
    foreach my $line (split(/\r?\n/, (defined($head) ? $head : ''))) {
        next unless ($line =~ /^([A-Za-z][\w-]*):\s*(.*)$/);
        $headers{lc($1)} = $2;
    }
    my $status = 200;
    $status = $1 if (defined($headers{'status'}) and $headers{'status'} =~ /^(\d{3})/);
    return {status => $status, headers => \%headers, body => (defined($body) ? $body : '')};
}

# Jeden request v rezimu jednorazoveho CGI (samostatny proces pwe.fcgi s PRESNE danym prostredim).
# Volby: query, script, cookie, env => {...}, body + content_type (POST; vychozi typ urlencoded).
# Vraci { status, headers, body, raw, log (STDERR procesu), rc }.
my $RUN = 0;

sub cgi {
    my ($web, %r) = @_;
    (my $home = $web) =~ s{/+$}{};
    my %env = (
        'PATH'                  => ($ENV{'PATH'} || '/usr/bin:/bin'),
        'PERL5LIB'              => "$home:$ROOT",
        'PWE_CONF_pwe_home'     => "$home/",
        'PWE_CONF_pwe_core'     => "$ROOT/",
        'PWE_CONF_log_loglevel' => 3,
        'PWE_CONF_log_logout'   => 'STDERR',
        'SCRIPT_FILENAME'       => (defined($r{'script'}) ? $r{'script'} : '/pwe.fcgi'),
        'REQUEST_METHOD'        => 'GET',
        'QUERY_STRING'          => (defined($r{'query'}) ? $r{'query'} : ''),
        'REMOTE_ADDR'           => '127.0.0.1',
        'HTTP_HOST'             => 'localhost',
        'SERVER_NAME'           => 'localhost',
        'HTTP_USER_AGENT'       => 'pwe-t32',
        'TMPDIR'                => $SYSTMP,
    );
    $env{'HTTP_COOKIE'} = $r{'cookie'} if (defined($r{'cookie'}));
    if (defined($r{'body'})) {
        $env{'REQUEST_METHOD'} = 'POST';
        $env{'CONTENT_TYPE'}   = ($r{'content_type'} || 'application/x-www-form-urlencoded');
        $env{'CONTENT_LENGTH'} = length($r{'body'});
    }
    %env = (%env, %{$r{'env'} || {}});
    foreach my $k (grep { !defined($env{$_}) } keys %env) { delete $env{$k}; }

    $RUN++;
    my ($in, $out, $err) = ("$TMP/cgi-$RUN.in", "$TMP/cgi-$RUN.out", "$TMP/cgi-$RUN.err");
    put($in, (defined($r{'body'}) ? $r{'body'} : ''));
    my $pid = fork();
    die "fork: $!" unless (defined($pid));
    if (!$pid) {
        chdir($home) or POSIX::_exit(126);
        %ENV = %env;
        open(STDIN,  '<', $in)  or POSIX::_exit(125);
        open(STDOUT, '>', $out) or POSIX::_exit(125);
        open(STDERR, '>', $err) or POSIX::_exit(125);
        exec($^X, "$ROOT/pwe.fcgi") or POSIX::_exit(127);
    }
    waitpid($pid, 0);
    my $rc  = $? >> 8;
    my $raw = slurp($out);
    my $log = slurp($err);
    unlink($in, $out, $err);
    return {%{parse($raw)}, raw => $raw, log => $log, rc => $rc};
}

# Telo multipart/form-data: pole => hodnota, soubor = [nazev pole, jmeno souboru, obsah].
sub multipart {
    my ($fields, $file) = @_;
    my $b    = 'PWEt32hranice7391';
    my $body = '';
    foreach my $name (sort keys %{$fields}) {
        $body .= "--$b\r\nContent-Disposition: form-data; name=\"$name\"\r\n\r\n$fields->{$name}\r\n";
    }
    if ($file) {
        $body .= "--$b\r\nContent-Disposition: form-data; name=\"$file->[0]\"; filename=\"$file->[1]\"\r\nContent-Type: application/octet-stream\r\n\r\n$file->[2]\r\n";
    }
    $body .= "--$b--\r\n";
    return (body => $body, content_type => "multipart/form-data; boundary=$b");
}

sub cookie_of {
    my ($res) = @_;
    return ($res->{'raw'} =~ /^Set-Cookie:\s*(PWE-T32=[^;\s]+)/mi) ? $1 : undef;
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
        cgi_maxfilesize   => 4194304,
        cgi_tmpdirectory  => "ramdisk/",
        cgi_maxopentries  => 20,
        assets_file       => "/favicon.ico, robots.txt",
        assets_dir        => "assets/, static/",
        assets_browse_dir => "static/",
        default_page      => "fPage",
        require_core      => ">=1.0",
        core_pages        => ["errorPage", "systemPage"],
        core_sites        => ["Default"],
        core_services     => [],
        core_entities     => [],
        default_func      => "default",
        development       => 0,
        prettyhtml        => 0,
        health_path       => "/healthz",
        static_session    => 1,
        db_ping_interval  => 60,
    },
    smtp_test => { host => "127.0.0.1", port => 1, timeout => 1, debug => 0, hello => "pwe.test" },
    http => {
        http_host_path      => "/",
        layout_error_header => "templates/LayoutErrorHeader.html",
        layout_error_body   => "templates/LayoutErrorBody.html",
        languages           => ["CZE", "EN"],
        name                => 'PWE T32',
        title               => 'PWE T32',
        keywords            => '',
        description         => 'fixture',
        cookie_name         => 'PWE-T32',
        base_url            => 'test.local',
        cookie_expire_guest => 2,
        cookie_expire_user  => 30,
        csrf_check          => 0,
    },
    web  => { email_admin => 'admin@test.local', email_subtitle => 'PWE T32', access_vat => [21] },
    tmpl => { croot => "ramdisk/templates/", cache => 1 },
    log  => { loglevel => 1, logout => undef, log_delay => 0, log_delay_minimum => "0.001" },
};
CONF

put("${WEB}static/a.txt",   "STATIC-A\n");
put("${WEB}static/big.bin", "0123456789abcdef" x 19200);    # 307200 B, vic nez jeden blok systemPage::file

put("${WEB}Pages/fPage/rb.tmpl",    "[% SET rb.fpage.title = \"T32\" %]\n\n");
put("${WEB}Pages/fPage/rb_EN.tmpl", "[% SET rb.fpage.title = \"T32\" %]\n\n");
put("${WEB}Pages/fPage/fPage.pm", <<'PAGE');
package Pages::fPage::fPage;

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

sub new {
    my ($class, $self, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI = $dbi; $LOG = $log; $CONF = $conf; $USER = $user;
    $WEB = $web; $VALIDATE = $validate; $ENTITIES = $entities;

    foreach my $f (qw(default flash rawflash show own400 dies partial late404 manual stream streamdie upload env)) {
        $self->{'func'}->{$f} = [];
    }

    bless $self, $class;
    return $self;
}

sub Site_Default { my ($self, $input) = @_; $WEB = $input; }

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO { return; }

sub out { my ($self, $text) = @_; $WEB->printHttpHeader('type' => 'plain'); print $text; return; }

sub default { my $self = shift; return $self->out("FUNC default"); }

# zprava pred presmerovanim: ulozi se a zobrazi ji az dalsi stranka
sub flash {
    my $self = shift;
    $WEB->setMessenger('FLASH-[% co %]', co => 'ULOZENO');
    return $self->out("FLASH SET");
}

# hotove HTML se znaky sablon (nesmi se pri vraceni do session znovu vyhodnotit)
sub rawflash {
    my $self = shift;
    $USER->setMessenger('RAW <b>[% 1 + 1 %]</b> [% conf_title %] $x &amp;');
    return $self->out("RAWFLASH SET");
}

sub show {
    my $self = shift;
    return $self->out("MSG=" . ($WEB->existMessenger() ? $WEB->getMessenger() : 'none'));
}

# chybova metoda stranky: vlastni zprava a navrat 400
sub own400 {
    my $self = shift;
    $WEB->setMessenger('OWN-MESSAGE-[% n %]', n => 400);
    return 400;
}

sub dies { die "boom before output\n"; }

sub partial {
    my $self = shift;
    $WEB->printHttpHeader('type' => 'plain');
    print "PARTIAL-BODY\n";
    die "boom after header\n";
}

sub late404 {
    my $self = shift;
    $WEB->printHttpHeader('type' => 'plain');
    print "LATE-BODY\n";
    return 404;
}

# stranka tiskne sama (bez render vrstvy) - engine jeji vystup nevidi
sub manual {
    my $self = shift;
    print "Content-Type: text/plain\n\nMANUAL-BODY\n";
    return 404;
}

sub stream {
    my $self = shift;
    $WEB->printHttpHeader('type' => 'csvdown', 'csv_filename' => 'export.csv');
    for my $i (1 .. 20000) { print "radek;$i;" . ('x' x 40) . "\n"; }
    return;
}

sub streamdie {
    my $self = shift;
    $WEB->printHttpHeader('type' => 'csvdown', 'csv_filename' => 'export.csv');
    for my $i (1 .. 10) { print "radek;$i\n"; }
    die "boom in export\n";
}

sub upload {
    my $self = shift;
    my $CGI  = $USER->getCGI();
    my $f    = $CGI->param('soubor');
    my $tmp  = (defined($f) and ref($f)) ? ($CGI->tmpFileName($f) || '') : '';
    my $home = $CONF->getValue('pwe', 'home', '');
    my $own  = "${home}ramdisk/cgitemp";
    my $list = sub { my ($d) = @_; return 'none' unless (defined($d) and -d $d); opendir(my $dh, $d) or return 'err'; my @x = grep { !/^\./ } readdir($dh); closedir($dh); return scalar(@x); };
    my $out  = "TMP=$tmp\n";
    $out .= "SIZE=" . ((length($tmp) and -f $tmp) ? (-s $tmp) : 'none') . "\n";
    $out .= "OWNDIR=" . ((-d $own) ? sprintf('%04o', (stat($own))[2] & 07777) : 'none') . "\n";
    $out .= "OWNFILES=" . $list->($own) . "\n";
    $out .= "SYSFILES=" . $list->($ENV{'TMPDIR'}) . "\n";
    $out .= "TMPDIR=" . (defined($ENV{'TMPDIR'}) ? $ENV{'TMPDIR'} : 'undef') . "\n";
    return $self->out($out);
}

sub env {
    my $self = shift;
    return $self->out("TMPDIR=" . (defined($ENV{'TMPDIR'}) ? $ENV{'TMPDIR'} : 'undef') . "\n");
}

1;
PAGE

# --- web s vlastnim ulozistem zprav ve vzhledu (soubor misto tabulky session) ----------------
system('cp', '-r', $WEB, $WEBS) == 0 or die "cp: $?";
put("${WEBS}Sites/Default/rb.tmpl",    "\n\n");
put("${WEBS}Sites/Default/rb_EN.tmpl", "\n\n");
put("${WEBS}Sites/Default/Default.pm", <<'SITE');
package Sites::Default::Default;

use strict;

our ($AUTOLOAD);

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

sub new {
    my ($class, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;
    $DBI = $dbi; $LOG = $log; $WEB = $web; $CONF = $conf; $USER = $user; $VALIDATE = $validate; $ENTITIES = $entities;
    return bless {}, $class;
}

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO { return; }

sub store    { return $CONF->getValue('pwe', 'home', '') . 'ramdisk/flash.txt'; }
sub reports  { return (-e store() . '.noreport') ? 0 : 1; }

# zacatek requestu: zprava v ulozisti je z drivejsiho requestu
sub newRequest {
    my $self = shift;
    $USER->markMessenger('old') if (-s store() and reports());
}

sub existMessenger { return (-s store()) ? 1 : undef; }

sub getMessenger {
    my $self = shift;
    open(my $fh, '<', store()) or return undef;
    local $/;
    my $msg = <$fh>;
    close($fh);
    unlink(store());
    return $msg;
}

sub setMessenger {
    my ($self, $msg, %tmpl) = @_;
    my $html = $WEB->genTmpl($msg, %tmpl);
    open(my $fh, '>', store()) or die store() . ": $!";
    print $fh $html;
    close($fh);
    $USER->markMessenger('new') if (reports());
}

sub printHtmlLayout {
    my ($self, %tmpl) = @_;
    $tmpl{'messenger'} = $self->getMessenger() if ($self->existMessenger());
    return $WEB->printHtmlLayout(%tmpl);
}

sub AUTOLOAD {
    my $self = shift;
    my $name = $AUTOLOAD;
    $name =~ s/.*://;
    return if ($name =~ /^DESTROY$/);
    return $WEB->$name(@_);
}

1;
SITE

# --- web s databazi: ovladac webu misto ovladace enginu ---------------------------------------
system('cp', '-r', $WEB, $WEBD) == 0 or die "cp: $?";
put("${WEBD}conf/database.conf", <<'CONF');
{
    'db1' => {
        dbdriver    => "mysql",
        login       => "t32",
        password    => "t32",
        database    => "t32",
        host        => "127.0.0.1",
        port        => 1,
        logfile     => "ramdisk/mysql",
        loglevel    => 0,
        dao         => 0,
        db_pool     => 2,
        db_pool_lazy => 0,    # testy sondy /healthz nize pracuji s celym poolem otevrenym uz pri startu
        trayconnect => 1,
    }
};
CONF
put("${WEBD}Libs/MyDBI/DRIVER/MySQL.pm", <<'DRIVER');
package Libs::MyDBI::DRIVER::MySQL;

# Nahrada ovladace pro t/32-engine-followup.t: zadna databaze. Kazde volani zapise do souboru
# ramdisk/db-calls.log ("<metoda> <cislo spojeni>"); ping selze spojenim, jejichz cisla (oddelena
# mezerou) jsou v souboru ramdisk/db-down.
use strict;

our $AUTOLOAD;
my $COUNT = 0;

sub new { my ($class) = @_; return bless {'n' => $COUNT++, 'pool_lock' => 0, 'home' => ''}, $class; }

sub note {
    my ($self, $what) = @_;
    open(my $fh, '>>', $self->{'home'} . 'ramdisk/db-calls.log') or return;
    print $fh "$what $self->{'n'}\n";
    close($fh);
}

sub connect {
    my ($self, $dbconf) = @_;
    $self->{'home'} = $dbconf->{'homepath'};
    $self->note('connect');
    return 1;
}

sub ping {
    my $self = shift;
    $self->note('ping');
    open(my $fh, '<', $self->{'home'} . 'ramdisk/db-down') or return 1;
    my $down = <$fh>;
    close($fh);
    $down = '' unless (defined($down));
    return (grep { $_ eq $self->{'n'} } split(' ', $down)) ? 0 : 1;
}

sub reconnect   { $_[0]->note('reconnect');  return 1; }
sub disconnect  { $_[0]->note('disconnect'); return 1; }
sub endRequest  { return 0; }
sub setPoolLock { $_[0]->{'pool_lock'} = ($_[1] ? 1 : 0); }
sub getPoolLock { return $_[0]->{'pool_lock'}; }
sub getError    { return {'err' => undef, 'errstr' => undef, 'state' => undef}; }
sub error       { return 0; }
sub DESTROY     { }

# cokoli dalsiho (select, insert, command, ...) by znamenalo dotaz do databaze
sub AUTOLOAD {
    my $self = shift;
    (my $name = $AUTOLOAD) =~ s/.*://;
    $self->note("SQL:$name") if (ref($self));
    return undef;
}

1;
DRIVER

# =============================================================================================
# 1. Stav zpravy v Libs::User a Services::Session (v procesu)
# =============================================================================================
my $E = PWE::TestEnv->boot(app => $WEB, core => $ROOT, logout => 'ramdisk/engine.log', loglevel => 3);
my ($C, $U, $W, $P) = @{$E}{qw(CONF USER WEB PAGES)};

{
    ok($U->can('markMessenger') && $U->can('isStaleMessenger'), 'Libs::User ma markMessenger a isStaleMessenger');

    PWE::TestEnv::request($E, page => 'fPage', func => 'default');
    my $sid = $U->getSid();
    is($U->isStaleMessenger(), 0, 'novy navstevnik: zadna stara zprava');
    $U->setMessenger('<b>ulozeno</b>');
    is($U->isStaleMessenger(), 0, 'zprava nastavena v tomto requestu neni stara');
    PWE::TestEnv::finish($E);

    PWE::TestEnv::request($E, page => 'fPage', func => 'default', sid => $sid);
    ok($U->existMessenger(), 'zprava prezila do dalsiho requestu');
    is($U->isStaleMessenger(), 1, 'zprava nactena ze session je z drivejsiho requestu');
    $U->markMessenger('bogus');
    $U->markMessenger(undef);
    $U->markMessenger(['new']);
    is($U->isStaleMessenger(), 1, 'markMessenger: neznamy stav nic nemeni');
    $U->setMessenger('<b>nova</b>');
    is($U->isStaleMessenger(), 0, 'prepsana v tomto requestu -> uz neni stara');
    PWE::TestEnv::finish($E);
    is($U->isStaleMessenger(), 0, 'flush stav zpravy nuluje');

    PWE::TestEnv::request($E, page => 'fPage', func => 'default', sid => $sid);
    is($U->isStaleMessenger(), 1, 'dalsi request: zprava je zase stara');
    is($U->getMessenger(), '<b>nova</b>', 'zprava se precte');
    PWE::TestEnv::finish($E);

    PWE::TestEnv::request($E, page => 'fPage', func => 'default', sid => $sid);
    ok(!$U->existMessenger(), 'prectena zprava uz v session neni');
    is($U->isStaleMessenger(), 0, 'bez zpravy v session neni co oznacit');
    $U->markMessenger('old');
    is($U->isStaleMessenger(), 1, 'markMessenger(old): uloziste mimo opts hlasi zpravu z drivejsiho requestu');
    $U->markMessenger('new');
    is($U->isStaleMessenger(), 0, 'markMessenger(new): zprava vznikla v tomto requestu');
    PWE::TestEnv::finish($E);
}

# --- Services::Session: zprava ve sloupci session.messenger ----------------------------------
{
    package T32SessionDAO;
    our $AUTOLOAD;
    sub new { my ($c, %d) = @_; return bless {data => {%d}}, $c; }
    sub getMirroredData { return {%{$_[0]->{'data'}}}; }
    sub getChangeList   { return []; }
    sub flush    { 1 }
    sub logit    { 1 }
    sub commit   { 1 }
    sub rollback { 1 }
    sub error    { 0 }
    sub DESTROY  { }
    sub AUTOLOAD { my $self = shift; (my $n = $AUTOLOAD) =~ s/.*://; $self->{'data'}->{$n} = shift if (@_); return $self->{'data'}->{$n}; }

    package T32SessionEntities;
    sub new { return bless {row => {}}, shift; }
    sub createEntityObject { my ($s) = @_; return T32SessionDAO->new(%{$s->{'row'}}); }

    package main;

    unshift(@INC, $ROOT) unless (grep { $_ eq $ROOT } @INC);
    require Services::Session::Session;
    my $EN = T32SessionEntities->new;
    my $S  = Services::Session::Session->new($C, $E->{'LOG'}, $E->{'VALIDATE'}, undef, $EN, $U, $W);

    PWE::TestEnv::request($E, page => 'fPage', func => 'default');
    my $sid = $U->getSid();
    PWE::TestEnv::finish($E);

    my %row = (sid => $sid, expire => time() + 3600, ipaddres => '10.0.0.1', useragent => 'pwe-test', lang => 'CZE');

    $EN->{'row'} = {%row, messenger => '<b>ulozeno</b>'};
    PWE::TestEnv::request($E, page => 'fPage', func => 'default', sid => $sid);
    $S->newSession();
    is($S->getValue('messenger'), '<b>ulozeno</b>', 'Session: zprava nactena z radku session');
    is($U->isStaleMessenger(), 1, 'Session: zprava z radku session je z drivejsiho requestu (regrese: chybova stranka ji nepoznala)');
    $S->setValue('messenger', '<b>nova</b>');
    is($U->isStaleMessenger(), 0, 'Session: setValue(messenger) v tomto requestu -> neni stara');
    $S->flush();
    PWE::TestEnv::finish($E);

    $EN->{'row'} = {%row, messenger => undef};
    PWE::TestEnv::request($E, page => 'fPage', func => 'default', sid => $sid);
    $S->newSession();
    is($U->isStaleMessenger(), 0, 'Session: radek bez zpravy');
    $S->setValue('lang', 'EN');
    $S->setValue('messenger', '');
    $S->setValue('messenger', undef);
    is($U->isStaleMessenger(), 0, 'Session: jiny klic ani smazani zpravy stav nemeni');
    $U->markMessenger('old');
    $S->setValue('messenger', '');
    is($U->isStaleMessenger(), 1, 'Session: smazani zpravy ji neoznaci za novou');
    $S->flush();
    PWE::TestEnv::finish($E);
}

# =============================================================================================
# 2. templates/DumpData.tmpl jen ve vyvojovem rezimu
# =============================================================================================
{
    PWE::TestEnv::request($E, page => 'fPage', func => 'default');
    is($W->isDevelopment(),         0, 'Libs::Web::isDevelopment: pwe.development = 0');
    is(Libs::Web->isDevelopment(),  0, 'Libs::Web->isDevelopment() jako metoda tridy');
    is($W->genTmpl('[% conf_development %]'), '0', 'promenna sablony conf_development = 0');

    my $d = $W->genTmpl('templates/DumpData.tmpl', tajne => 'UNIKAT-A1');
    unlike($d, qr/UNIKAT-A1|DATA_DUMPER|\$VAR1/, 'DumpData v provoznim rezimu nevypise nic (regrese: vypis vsech promennych sablony)');
    like($d, qr/\A\s*\z/, 'DumpData v provoznim rezimu: prazdny vystup');

    # web, ktery sablonu vklada bez podminky nebo ji promennou conf_development podstrci
    $d = $W->genTmpl("[% INCLUDE templates/DumpData.tmpl conf_development = 1 tajne = 'UNIKAT-B2' %]");
    unlike($d, qr/UNIKAT-B2|\$VAR1/, 'DumpData: promenna conf_development predana sablonou vypis nezapne (rozhoduje konfigurace)');
    $d = $W->genTmpl('templates/DumpData.tmpl', tajne => 'UNIKAT-C3', conf_development => 1);
    unlike($d, qr/UNIKAT-C3|\$VAR1/, 'DumpData: conf_development predana z kodu stranky vypis nezapne');

    foreach my $v ('false', 'off', 'no', '', '0') {
        local $C->{'pwe'}->{'development'} = $v;
        unlike($W->genTmpl('templates/DumpData.tmpl', tajne => 'UNIKAT-D4'), qr/UNIKAT-D4/, "DumpData: pwe.development = '$v' vypis nezapne");
    }
    {
        local $C->{'pwe'}->{'development'} = 1;
        is($W->isDevelopment(), 1, 'Libs::Web::isDevelopment: pwe.development = 1');
        is($W->genTmpl('[% conf_development %]'), '1', 'promenna sablony conf_development = 1');
        $d = $W->genTmpl('templates/DumpData.tmpl', tajne => 'UNIKAT-E5 <b>');
        like($d, qr/DATA_DUMPER/,        'DumpData ve vyvojovem rezimu: vypis je k dispozici');
        like($d, qr/UNIKAT-E5 &lt;b&gt;/, 'DumpData ve vyvojovem rezimu: promenne renderu, escapovane');
    }
    unlike($W->genTmpl('templates/DumpData.tmpl', tajne => 'UNIKAT-F6'), qr/UNIKAT-F6/, 'DumpData: po vypnuti vyvojoveho rezimu zase nic (sablona v cache)');
    PWE::TestEnv::finish($E);
}

# =============================================================================================
# 5a. Priznak rozepsane odpovedi v Libs::Web (v procesu)
# =============================================================================================
{
    ok($W->can('isOutputStarted'), 'Libs::Web ma isOutputStarted');
    PWE::TestEnv::request($E, page => 'fPage', func => 'default');
    is($W->isOutputStarted(), 0, 'zacatek requestu: nic nevytisteno');
    $W->genTmpl('x[% 1 %]');
    $W->setMessenger('zprava');
    $U->getMessenger();
    is($W->isOutputStarted(), 0, 'genTmpl ani setMessenger nic netisknou');
    my $out = PWE::TestEnv::capture(sub { $W->printHttpHeader('type' => 'plain') });
    like($out, qr/^Content-Type: text\/plain/mi, 'printHttpHeader vytiskl hlavicku');
    is($W->isOutputStarted(), 1, 'po printHttpHeader je odpoved rozepsana');
    PWE::TestEnv::finish($E);
    is($W->isOutputStarted(), 0, 'flush priznak nuluje (dalsi request zacina cisty)');

    PWE::TestEnv::request($E, page => 'fPage', func => 'default');
    PWE::TestEnv::capture(sub { $W->printAjaxLayout() });
    is($W->isOutputStarted(), 1, 'po printAjaxLayout je odpoved rozepsana');
    PWE::TestEnv::finish($E);
}

# =============================================================================================
# 9a. Vypnuti session cookie pro jeden request (v procesu)
# =============================================================================================
{
    ok($W->can('setSessionCookie'), 'Libs::Web ma setSessionCookie');
    PWE::TestEnv::request($E, page => 'fPage', func => 'default');
    like(PWE::TestEnv::capture(sub { $W->printHttpHeader('type' => 'plain') }), qr/^Set-Cookie: PWE-T32=/m, 'vychozi stav: hlavicka nese session cookie');
    $W->setSessionCookie(0);
    unlike(PWE::TestEnv::capture(sub { $W->printHttpHeader('type' => 'plain') }), qr/^Set-Cookie:/mi, 'setSessionCookie(0): hlavicka bez cookie');
    unlike(PWE::TestEnv::capture(sub { $W->printHttpHeader('type' => 'error', 'status' => 404) }), qr/^Set-Cookie:/mi, 'setSessionCookie(0): plati i pro chybovou hlavicku');
    $W->setSessionCookie(1);
    like(PWE::TestEnv::capture(sub { $W->printHttpHeader('type' => 'plain') }), qr/^Set-Cookie: PWE-T32=/m, 'setSessionCookie(1): cookie se zase posila');
    $W->setSessionCookie(0);
    PWE::TestEnv::finish($E);
    PWE::TestEnv::request($E, page => 'fPage', func => 'default');
    like(PWE::TestEnv::capture(sub { $W->printHttpHeader('type' => 'plain') }), qr/^Set-Cookie: PWE-T32=/m, 'flush vraci vychozi stav (dalsi request cookie posila)');
    PWE::TestEnv::finish($E);
}

# =============================================================================================
# 10. Blok KOMODO odkazuje jen na existujici moduly (Libs::DBI neexistuje, databazova vrstva je Libs::MyDBI)
# =============================================================================================
foreach my $file (qw(Libs/Web.pm Libs/Pages.pm Libs/Services.pm Libs/Sites.pm Libs/Entities.pm Pages/errorPage/errorPage.pm Pages/systemPage/systemPage.pm Pages/formExamples/formExamples.pm)) {
    my $src = slurp("$ROOT/$file");
    my ($block) = ($src =~ /^sub KOMODO \{(.*?)^\}/ms);
    ok(defined($block), "$file: blok KOMODO existuje") or next;
    like($block, qr/\A\s*return;/, "$file: blok KOMODO zacina return (mrtvy kod)");
    my @missing;
    foreach my $mod ($block =~ /\b(?:require|new)\s+([A-Za-z_][\w:]*)\s*;/g) {
        (my $path = $mod) =~ s{::}{/}g;
        push(@missing, $mod) unless (-f "$ROOT/$path.pm");
    }
    is_deeply(\@missing, [], "$file: blok KOMODO odkazuje jen na existujici moduly enginu") or diag(join(', ', @missing));
}

# =============================================================================================
# Cely engine: jednorazove CGI
# =============================================================================================
SKIP: {
    skip 'chybi Template / CGI::Fast', 1 unless (eval { require Template; require CGI::Fast; 1 });

    PWE::TestEnv::reset_ramdisk($WEB);

    # -----------------------------------------------------------------------------------------
    # 1. zprava z drivejsiho requestu na chybove strance
    # -----------------------------------------------------------------------------------------
    my $x = cgi($WEB, query => 'page=fPage&func=flash');
    is($x->{'status'}, 200, 'flash: stranka nastavila zpravu');
    my $ck = cookie_of($x);
    ok($ck, 'flash: session cookie') or diag($x->{'raw'});

    $x = cgi($WEB, query => 'page=nope', cookie => $ck);
    is($x->{'status'}, 404, 'neexistujici stranka: 404');
    unlike($x->{'body'}, qr/FLASH-ULOZENO/, 'chybova stranka nezobrazi zpravu z drivejsiho requestu (regrese)');
    like($x->{'body'}, qr/neexistuje/, 'chybova stranka zobrazi text chyby (regrese: misto nej stara zprava)');
    like($x->{'body'}, qr/Chyba 404/,  'chybova stranka: nadpis chyby');

    $x = cgi($WEB, script => '/nic/neni.png', cookie => $ck);
    is($x->{'status'}, 404, 'neexistujici soubor: 404');
    unlike($x->{'body'}, qr/FLASH-ULOZENO/, 'ani 404 na soubor zpravu nezobrazi');

    $x = cgi($WEB, query => 'page=fPage&func=dies', cookie => $ck);
    is($x->{'status'}, 500, 'pad akce pred vystupem: chybova stranka 500');
    unlike($x->{'body'}, qr/FLASH-ULOZENO/, 'ani stranka 500 zpravu nezobrazi');

    $x = cgi($WEB, query => 'page=fPage&func=show', cookie => $ck);
    is($x->{'body'}, 'MSG=FLASH-ULOZENO', 'zprava po chybovych strankach ceka dal na beznou stranku (regrese: chybova stranka ji spotrebovala)');
    $x = cgi($WEB, query => 'page=fPage&func=show', cookie => $ck);
    is($x->{'body'}, 'MSG=none', 'zobrazena zprava se uz neopakuje');

    # hotove HTML zpravy se pri vraceni do session znovu nevyhodnocuje jako sablona
    $x = cgi($WEB, query => 'page=fPage&func=rawflash', cookie => $ck);
    $x = cgi($WEB, query => 'page=nope', cookie => $ck);
    is($x->{'status'}, 404, 'rawflash: 404');
    unlike($x->{'body'}, qr/RAW <b>/, 'rawflash: chybova stranka zpravu nezobrazi');
    $x = cgi($WEB, query => 'page=fPage&func=show', cookie => $ck);
    is($x->{'body'}, 'MSG=RAW <b>[% 1 + 1 %]</b> [% conf_title %] $x &amp;', 'vracena zprava je beze zmeny (sablonou neprochazi)');

    # zprava nastavena v tomto requestu na chybovou stranku patri
    $x = cgi($WEB, query => 'page=fPage&func=own400', cookie => $ck);
    is($x->{'status'}, 400, 'own400: 400');
    like($x->{'body'}, qr/OWN-MESSAGE-400/, 'zprava nastavena strankou v tomto requestu se na chybove strance zobrazi');
    $x = cgi($WEB, query => 'page=fPage&func=show', cookie => $ck);
    is($x->{'body'}, 'MSG=none', 'a tim je spotrebovana');

    # stara zprava + stranka nastavi vlastni: plati vlastni (nova)
    cgi($WEB, query => 'page=fPage&func=flash', cookie => $ck);
    $x = cgi($WEB, query => 'page=fPage&func=own400', cookie => $ck);
    like($x->{'body'}, qr/OWN-MESSAGE-400/, 'stara zprava prepsana strankou: zobrazi se nova');
    unlike($x->{'body'}, qr/FLASH-ULOZENO/, 'stara zprava prepsana strankou: stara se nezobrazi');

    # --- vzhled s vlastnim ulozistem zprav (hlasi stav pres $USER->markMessenger) --------------
    PWE::TestEnv::reset_ramdisk($WEBS);
    $x = cgi($WEBS, query => 'page=fPage&func=flash');
    is($x->{'status'}, 200, 'vlastni uloziste: flash');
    ok(-s "${WEBS}ramdisk/flash.txt", 'vlastni uloziste: zprava je v ulozisti vzhledu');
    $x = cgi($WEBS, query => 'page=nope');
    is($x->{'status'}, 404, 'vlastni uloziste: 404');
    unlike($x->{'body'}, qr/FLASH-ULOZENO/, 'vlastni uloziste: chybova stranka starou zpravu nezobrazi (regrese)');
    like($x->{'body'}, qr/neexistuje/, 'vlastni uloziste: text chyby');
    $x = cgi($WEBS, query => 'page=fPage&func=show');
    is($x->{'body'}, 'MSG=FLASH-ULOZENO', 'vlastni uloziste: zprava ceka na beznou stranku');
    $x = cgi($WEBS, query => 'page=fPage&func=own400');
    like($x->{'body'}, qr/OWN-MESSAGE-400/, 'vlastni uloziste: zprava z tohoto requestu se zobrazi');

    # uloziste, ktere stav nehlasi (starsi web): chovani jako driv, zadna zmena
    put("${WEBS}ramdisk/flash.txt.noreport", "1\n");
    cgi($WEBS, query => 'page=fPage&func=flash');
    $x = cgi($WEBS, query => 'page=nope');
    is($x->{'status'}, 404, 'uloziste bez hlaseni stavu: 404');
    like($x->{'body'}, qr/FLASH-ULOZENO/, 'uloziste bez hlaseni stavu: puvodni chovani (zprava se zobrazi) - web musi volat markMessenger');
    unlink("${WEBS}ramdisk/flash.txt.noreport");

    # -----------------------------------------------------------------------------------------
    # 2. DumpData pres cely engine
    # -----------------------------------------------------------------------------------------
    put("${WEB}Pages/fPage/dump.html", "DUMP-START[% INCLUDE templates/DumpData.tmpl %]DUMP-END\n");
    put("${WEB}Pages/dPage/rb.tmpl",    "\n\n");
    put("${WEB}Pages/dPage/rb_EN.tmpl", "\n\n");
    put("${WEB}Pages/dPage/dPage.pm", <<'PAGE');
package Pages::dPage::dPage;

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

sub new {
    my ($class, $self, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;
    $WEB = $web; $CONF = $conf;
    $self->{'func'}->{'default'} = [];
    bless $self, $class;
    return $self;
}

sub Site_Default { my ($self, $input) = @_; $WEB = $input; }
sub KOMODO       { return; }

sub default {
    my $self = shift;
    print "Content-Type: text/plain\n\n" . $WEB->genTmpl('Pages/fPage/dump.html', tajny_udaj => 'TAJNE-HESLO-77');
    return;
}

1;
PAGE
    $x = cgi($WEB, query => 'page=dPage');
    like($x->{'body'}, qr/DUMP-START\s*DUMP-END/, 'CGI: sablona s DumpData bez podminky v provoznim rezimu nevypise nic');
    unlike($x->{'body'}, qr/TAJNE-HESLO-77/, 'CGI: zadna data sablony v odpovedi (regrese)');
    foreach my $v ('false', '0') {
        $x = cgi($WEB, query => 'page=dPage', env => {PWE_CONF_pwe_development => $v});
        unlike($x->{'body'}, qr/TAJNE-HESLO-77/, "CGI: PWE_CONF_pwe_development=$v vypis nezapne");
    }
    $x = cgi($WEB, query => 'page=dPage', env => {PWE_CONF_pwe_development => 1});
    like($x->{'body'}, qr/TAJNE-HESLO-77/, 'CGI: PWE_CONF_pwe_development=1 vypis zapne (vyvoj)');

    # -----------------------------------------------------------------------------------------
    # 3. docasne soubory uploadu (pwe.cgi_tmpdirectory)
    # -----------------------------------------------------------------------------------------
    PWE::TestEnv::reset_ramdisk($WEB);
    my $own     = "${WEB}ramdisk/cgitemp";
    my $content = "OBSAH-SOUBORU\n" x 5000;                                                    # 70000 B
    my %up      = multipart({page => 'fPage', func => 'upload'}, ['soubor', 'data.bin', $content]);
    my $field   = sub { my ($res, $k) = @_; return ($res->{'body'} =~ /^\Q$k\E=(.*)$/m) ? $1 : undef; };

    $x = cgi($WEB, body => 'page=fPage&func=upload');
    is($x->{'status'}, 200, 'POST bez souboru');
    ok(!-e $own, 'adresar docasnych souboru se bez uploadu nezaklada');

    $x = cgi($WEB, %up);
    is($x->{'status'}, 200, 'upload: 200') or diag($x->{'raw'} . $x->{'log'});
    is($field->($x, 'SIZE'), length($content), 'upload: docasny soubor ma cely obsah');
    like($field->($x, 'TMP'), qr{\A\Q$own\E/[^/]+\z}, 'docasny soubor uploadu je v <pwe.home><pwe.cgi_tmpdirectory>cgitemp/ (regrese: klic nemel ucinek, soubor byl v /tmp)');
    is($field->($x, 'OWNFILES'), 1, 'v adresari webu je prave jeden docasny soubor');
    is($field->($x, 'SYSFILES'), 0, 'v systemovem docasnem adresari zadny');
    is($field->($x, 'OWNDIR'), '0700', 'adresar docasnych souboru ma prava 0700');
    is($field->($x, 'TMPDIR'), $SYSTMP, 'kod stranky vidi puvodni TMPDIR (zmena plati jen pri cteni requestu)');
    is(scalar(files_in($own)), 0, 'po requestu v adresari nic nezustane');
    unlike($x->{'log'}, qr/ \[E\] /, 'upload: bez chyby v logu') or diag($x->{'log'});

    # adresar s volnejsimi pravy se zamkne
    chmod(0755, $own);
    $x = cgi($WEB, %up);
    is($field->($x, 'OWNDIR'), '0700', 'existujici adresar s pravy 0755 dostane 0700');
    is($field->($x, 'OWNFILES'), 1, 'a pouzije se');

    # bez klice (prazdna hodnota): rozhoduje system
    $x = cgi($WEB, %up, env => {PWE_CONF_pwe_cgi_tmpdirectory => ''});
    is($field->($x, 'SIZE'), length($content), 'bez pwe.cgi_tmpdirectory: upload funguje');
    like($field->($x, 'TMP'), qr{\A\Q$SYSTMP\E/[^/]+\z}, 'bez pwe.cgi_tmpdirectory: docasny soubor je v systemovem adresari (TMPDIR)');
    is($field->($x, 'OWNFILES'), 0, 'bez pwe.cgi_tmpdirectory: adresar webu se nepouzije');

    # adresar, ktery web serviruje, a cesta s ..
    $x = cgi($WEB, %up, env => {PWE_CONF_pwe_cgi_tmpdirectory => 'static/tmp/'});
    is($field->($x, 'SIZE'), length($content), 'cgi_tmpdirectory v servirovane ceste: upload funguje dal');
    like($field->($x, 'TMP'), qr{\A\Q$SYSTMP\E/[^/]+\z}, 'cgi_tmpdirectory v servirovane ceste (assets_dir) se odmitne');
    like($x->{'log'}, qr/ \[E\] .*pwe\.cgi_tmpdirectory 'static\/tmp\/' lezi v ceste, kterou web serviruje \(pwe\.assets_dir 'static\/'\)/m, 'odmitnuti je v logu jako chyba');
    ok(!-e "${WEB}static/tmp", 'v servirovane ceste nic nevznikne');
    $x = cgi($WEB, %up, env => {PWE_CONF_pwe_cgi_tmpdirectory => 'ramdisk/upload/x/'});
    like($field->($x, 'TMP'), qr{\A\Q$SYSTMP\E/[^/]+\z}, 'cgi_tmpdirectory pod pwe.upload_dir se odmitne');
    like($x->{'log'}, qr/ \[E\] .*pwe\.upload_dir/m, 'odmitnuti (upload_dir) je v logu');
    $x = cgi($WEB, %up, env => {PWE_CONF_pwe_cgi_tmpdirectory => 'ramdisk/../../venku/'});
    like($field->($x, 'TMP'), qr{\A\Q$SYSTMP\E/[^/]+\z}, 'cgi_tmpdirectory s .. se odmitne');
    like($x->{'log'}, qr/ \[E\] .*obsahuje '\.\.'/m, 'odmitnuti (..) je v logu');
    ok(!-e "$TMP/venku", 'mimo web nic nevznikne');

    # symbolicky odkaz misto adresare
    remove_tree($own);
    make_path("$TMP/jinde");
    SKIP: {
        skip 'symlink nejde zalozit', 3 unless (symlink("$TMP/jinde", $own));
        $x = cgi($WEB, %up);
        like($field->($x, 'TMP'), qr{\A\Q$SYSTMP\E/[^/]+\z}, 'symbolicky odkaz misto adresare se nepouzije');
        like($x->{'log'}, qr/ \[E\] .*Docasny adresar uploadu .* se nepouzije \(je symbolicky odkaz\)/m, 'symbolicky odkaz: chyba v logu');
        is(scalar(files_in("$TMP/jinde")), 0, 'symbolicky odkaz: cil zustal prazdny');
        unlink($own);
    }

    # vypnute uploady: adresar se nezaklada, request projde bez souboru
    $x = cgi($WEB, %up, env => {PWE_CONF_pwe_cgi_disableupload => 1});
    is($x->{'status'}, 200, 'vypnute uploady: request projde');
    is($field->($x, 'SIZE'), 'none', 'vypnute uploady: zadny docasny soubor');
    ok(!-e $own, 'vypnute uploady: adresar docasnych souboru se nezaklada');

    # pwe.cgi_maxopentries nema ucinek (CGI.pm 4 ho necte) - engine s nim i bez nej bezi stejne
    $x = cgi($WEB, %up, env => {PWE_CONF_pwe_cgi_maxopentries => 0});
    is($field->($x, 'OWNFILES'), 1, 'pwe.cgi_maxopentries = 0 nic nemeni (klic nema ucinek)');

    # -----------------------------------------------------------------------------------------
    # 5. rozepsana odpoved pri padu akce
    # -----------------------------------------------------------------------------------------
    $x = cgi($WEB, query => 'page=fPage&func=dies');
    is($x->{'status'}, 500, 'pad pred vystupem: 500');
    like($x->{'body'}, qr/Chyba 500/, 'pad pred vystupem: chybova stranka jako driv');
    is($x->{'rc'}, 0, 'pad pred vystupem: kod 0');

    $x = cgi($WEB, query => 'page=fPage&func=partial');
    is($x->{'status'}, 200, 'pad po odeslani hlavicek: stav uz odesle hlavicky nejde zmenit');
    is($x->{'body'}, "PARTIAL-BODY\n", 'pad po odeslani hlavicek: za rozepsanou odpoved se nic nepripoji (regrese: druhe hlavicky a chybova stranka v tele)');
    is(scalar(() = $x->{'raw'} =~ /^Set-Cookie:/mig), 1, 'pad po odeslani hlavicek: jedina hlavicka Set-Cookie');
    unlike($x->{'body'}, qr/Status:|Content-Type:|<html/i, 'pad po odeslani hlavicek: v tele nejsou hlavicky ani druhy dokument');
    like($x->{'log'}, qr/\[E\].*boom after header/, 'pad po odeslani hlavicek: vyjimka je v logu');
    like($x->{'log'}, qr/\[E\].*PAGE : fPage METHOD: partial \[ CRASHED \]/, 'pad po odeslani hlavicek: request oznacen CRASHED');
    like($x->{'log'}, qr/\[E\].*Response already started \(page:fPage func:partial\): error page 500 is not appended/, 'pad po odeslani hlavicek: duvod v logu');
    like($x->{'log'}, qr/Page printed .*page:fPage func:partial result:'500, /, 'pad po odeslani hlavicek: radek requestu nese 500');
    is($x->{'rc'}, 0, 'pad po odeslani hlavicek: kod 0');

    $x = cgi($WEB, query => 'page=fPage&func=streamdie');
    is($x->{'body'}, join('', map { "radek;$_\n" } 1 .. 10), 'pad uprostred exportu CSV: v souboru jsou jen radky exportu (regrese: HTML chybove stranky v CSV)');
    like($x->{'headers'}->{'content-disposition'} || '', qr/export\.csv/, 'pad uprostred exportu: hlavicky exportu');
    like($x->{'log'}, qr/Response already started/, 'pad uprostred exportu: zaznam v logu');

    $x = cgi($WEB, query => 'page=fPage&func=late404');
    is($x->{'body'}, "LATE-BODY\n", 'navratovy kod 404 po vypsani odpovedi: chybova stranka se nepripoji (regrese)');
    like($x->{'log'}, qr/\[E\].*Response already started \(page:fPage func:late404\): error page 404 is not appended/, 'navratovy kod po vypsani odpovedi: chyba v logu');
    like($x->{'log'}, qr/Page printed .*func:late404 result:'404, /, 'navratovy kod po vypsani odpovedi: radek requestu nese 404');

    # stranky, ktere dobehnou, se zmena netyka
    $x = cgi($WEB, query => 'page=fPage&func=stream');
    is($x->{'status'}, 200, 'velky export: 200');
    is(scalar(() = $x->{'body'} =~ /\n/g), 20000, 'velky export: vsechny radky');
    like($x->{'body'}, qr/radek;20000;x+\n\z/, 'velky export: konci poslednim radkem');
    unlike($x->{'log'}, qr/Response already started/, 'velky export: bez zaznamu o rozepsane odpovedi');

    $x = cgi($WEB, script => '/static/big.bin');
    is($x->{'status'}, 200, 'systemPage::file: velky soubor 200');
    is(length($x->{'body'}), 307200, 'systemPage::file: cely soubor');
    is($x->{'body'}, slurp("${WEB}static/big.bin"), 'systemPage::file: obsah beze zmeny');
    $x = cgi($WEB, script => '/conf/web.conf');
    is($x->{'status'}, 401, 'soubor mimo assets: chybova stranka 401 jako driv');
    unlike($x->{'body'}, qr/cookie_name/, 'soubor mimo assets se neposila');
    like($x->{'body'}, qr/Chyba 401/, 'soubor mimo assets: telo chybove stranky');
    $x = cgi($WEB, script => '/static/neni.txt');
    is($x->{'status'}, 404, 'neexistujici soubor: chybova stranka 404 jako driv');

    # stranka, ktera tiskne sama pres print: engine jeji vystup nevidi, plati puvodni chovani
    $x = cgi($WEB, query => 'page=fPage&func=manual');
    like($x->{'body'}, qr/\AMANUAL-BODY\n.*Status: 404/s, 'vystup pres print bez render vrstvy: puvodni chovani (chybova stranka se pripoji)');

    # -----------------------------------------------------------------------------------------
    # 9. request bez session (pwe.static_session = 0) neposila session cookie
    # -----------------------------------------------------------------------------------------
    {
        my %light = (PWE_CONF_pwe_static_session => 0);
        $x = cgi($WEB, script => '/nic/neni.png', env => {%light});
        is($x->{'status'}, 404, 'lehky rezim: neexistujici soubor 404');
        like($x->{'body'}, qr/Chyba 404/, 'lehky rezim: chybova stranka');
        unlike($x->{'raw'}, qr/^Set-Cookie:/mi, 'lehky rezim: chybova stranka 404 neposila session cookie (regrese: nove sid, ktere se nikam neuklada)');
        $x = cgi($WEB, script => '/nic/neni.png', env => {%light}, cookie => 'PWE-T32=C0' . ('A' x 32));
        unlike($x->{'raw'}, qr/^Set-Cookie:/mi, 'lehky rezim: ani klientovi, ktery cookie posila');
        $x = cgi($WEB, script => '/conf/web.conf', env => {%light});
        is($x->{'status'}, 401, 'lehky rezim: soubor mimo assets 401');
        unlike($x->{'raw'}, qr/^Set-Cookie:/mi, 'lehky rezim: chybova stranka 401 neposila session cookie');
        $x = cgi($WEB, script => '/static/../conf/web.conf', env => {%light});
        is($x->{'status'}, 401, 'lehky rezim: cesta s .. 401');
        unlike($x->{'raw'}, qr/^Set-Cookie:/mi, 'lehky rezim: zakazana cesta neposila session cookie');
        $x = cgi($WEB, script => '/static/a.txt', env => {%light});
        is($x->{'body'}, "STATIC-A\n", 'lehky rezim: staticky soubor');
        unlike($x->{'raw'}, qr/^Set-Cookie:/mi, 'lehky rezim: staticky soubor bez cookie (jako vzdy)');

        # stranky bezi se session dal
        $x = cgi($WEB, query => 'page=nope', env => {%light});
        is($x->{'status'}, 404, 'lehky rezim: neexistujici stranka 404');
        like($x->{'raw'}, qr/^Set-Cookie: PWE-T32=/m, 'lehky rezim: chybova stranka requestu na stranku cookie posila (bezi se session)');
        $x = cgi($WEB, query => 'page=fPage&func=default', env => {%light});
        like($x->{'raw'}, qr/^Set-Cookie: PWE-T32=/m, 'lehky rezim: bezna stranka cookie posila');

        # vychozi pwe.static_session = 1: beze zmeny
        $x = cgi($WEB, script => '/nic/neni.png');
        like($x->{'raw'}, qr/^Set-Cookie: PWE-T32=/m, 'pwe.static_session = 1 (vychozi): 404 na soubor bezi se session a cookie posila jako driv');
    }

    # -----------------------------------------------------------------------------------------
    # 4. health endpoint nad databazi
    # -----------------------------------------------------------------------------------------
    PWE::TestEnv::reset_ramdisk($WEBD);
    my $calls = "${WEBD}ramdisk/db-calls.log";
    my $down  = "${WEBD}ramdisk/db-down";

    $x = cgi($WEBD, query => 'page=fPage&func=default');
    is($x->{'status'}, 200, 'web s databazi: stranka') or diag($x->{'raw'} . $x->{'log'});
    like($x->{'body'}, qr/FUNC default/, 'web s databazi: telo stranky');
    my $c = slurp($calls);
    is(scalar(() = $c =~ /^connect \d$/mg), 3, 'start s db_pool_lazy => 0: otevrena vsechna spojeni poolu (db_pool + 1)');

    # vychozi chovani (db_pool_lazy => 1): pri startu jen sdilene spojeni, sonda pinguje jen otevrena spojeni
    unlink($calls);
    PWE::TestEnv::reset_ramdisk($WEBD);
    $x = cgi($WEBD, query => 'page=fPage&func=default', env => {'PWE_CONF_dbi_db1_db_pool_lazy' => 1});
    is($x->{'status'}, 200, 'db_pool_lazy => 1: stranka') or diag($x->{'raw'} . $x->{'log'});
    $c = slurp($calls);
    is(scalar(() = $c =~ /^connect \d$/mg), 1, 'regrese: start oteviral vsechna spojeni poolu - s db_pool_lazy => 1 jen sdilene spojeni 0') or diag($c);
    unlink($calls);
    PWE::TestEnv::reset_ramdisk($WEBD);
    $x = cgi($WEBD, script => '/healthz', env => {'PWE_CONF_dbi_db1_db_pool_lazy' => 1});
    is($x->{'status'}, 200, 'db_pool_lazy => 1: health 200');
    $c = slurp($calls);
    is_deeply([sort ($c =~ /^(ping \d)$/mg)], ['ping 0'], 'db_pool_lazy => 1: health pinguje jen otevrena spojeni') or diag($c);
    unlike($c, qr/^SQL:/m, 'podstrceny ovladac: zadny dotaz') or diag($c);

    unlink($calls);
    PWE::TestEnv::reset_ramdisk($WEBD);
    $x = cgi($WEBD, script => '/healthz');
    is($x->{'status'}, 200, 'health s databazi: 200');
    like($x->{'body'}, qr/\Aok\s*\z/, 'health s databazi: telo ok');
    $c = slurp($calls);
    is_deeply([sort ($c =~ /^(ping \d)$/mg)], ['ping 0', 'ping 1', 'ping 2'], 'health: ping kazdeho spojeni poolu prave jednou') or diag($c);
    unlike($c, qr/^SQL:|^reconnect/m, 'health: zadny dotaz ani reconnect');
    unlike($x->{'raw'}, qr/^Set-Cookie:/mi, 'health: bez cookie');
    is(scalar(grep { -f $_ } glob("${WEBD}ramdisk/opts/* ${WEBD}ramdisk/opts/*/*")), 0, 'health: session se nezaklada (zadny soubor opts)');
    like($x->{'headers'}->{'cache-control'} || '', qr/no-store/, 'health: Cache-Control no-store');
    unlike($x->{'log'}, qr/ \[E\] /, 'health 200: bez chyby v logu');
    unlike($x->{'log'}, qr/Page printed/, 'health: neloguje se jako stranka');

    # jedno spojeni poolu neodpovida -> 503
    put($down, "1\n");
    unlink($calls);
    $x = cgi($WEBD, script => '/healthz', cookie => 'PWE-T32=C0' . ('A' x 32));
    is($x->{'status'}, 503, 'health: spojeni poolu neodpovida -> 503');
    is($x->{'body'}, "unavailable\n", 'health 503: telo unavailable');
    like($x->{'headers'}->{'content-type'} || '', qr{text/plain}, 'health 503: text/plain');
    unlike($x->{'raw'}, qr/^Set-Cookie:/mi, 'health 503: bez cookie');
    like($x->{'log'}, qr/ \[E\] .*Health check: 503 \(database db1 pool 1 is not connected\)/m, 'health 503: v logu je, ktere spojeni neodpovida');
    unlike($x->{'raw'} . $x->{'log'}, qr/t32:t32|password/i, 'health 503: odpoved ani log neobsahuji prihlasovaci udaje');
    $c = slurp($calls);
    unlike($c, qr/^reconnect/m, 'health 503: health sam spojeni neobnovuje');
    is(scalar(grep { -f $_ } glob("${WEBD}ramdisk/opts/* ${WEBD}ramdisk/opts/*/*")), 0, 'health 503: session se nezaklada');
    is($x->{'rc'}, 0, 'health 503: kod 0');

    # sdilene spojeni pool 0
    put($down, "0\n");
    $x = cgi($WEBD, script => '/healthz');
    is($x->{'status'}, 503, 'health: sdilene spojeni pool 0 neodpovida -> 503');
    like($x->{'log'}, qr/Health check: 503 \(database db1 pool 0 is not connected\)/, 'health 503: pool 0 v logu');

    # HEAD
    $x = cgi($WEBD, script => '/healthz', env => {REQUEST_METHOD => 'HEAD'});
    is($x->{'status'}, 503, 'health HEAD: 503');
    is($x->{'body'}, '', 'health HEAD: bez tela');
    unlink($down);
    $x = cgi($WEBD, script => '/healthz', env => {REQUEST_METHOD => 'HEAD'});
    is($x->{'status'}, 200, 'health HEAD: 200');
    is($x->{'body'}, '', 'health HEAD 200: bez tela');

    # vypnuty health endpoint
    $x = cgi($WEBD, script => '/healthz', env => {PWE_CONF_pwe_health_path => ''});
    isnt($x->{'status'}, 200, 'pwe.health_path prazdne: endpoint je vypnuty');
}

# =============================================================================================
# Cely engine: skutecny FastCGI server
# =============================================================================================
SKIP: {
    skip 'chybi Template / CGI::Fast', 1 unless (eval { require Template; require CGI::Fast; require PWE::TestServer; 1 });
    PWE::TestServer->import(qw(free_port port_open wait_for start_server alive exit_status fcgi_get));

    my $server = sub {
        my ($web, $name) = @_;
        my $port = free_port() or return ();
        (my $home = $web) =~ s{/+$}{};
        my $errf = "$TMP/$name.err";
        my %env  = (
            'PATH'                  => ($ENV{'PATH'} || '/usr/bin:/bin'),
            'PERL5LIB'              => "$home:$ROOT",
            'PWE_CONF_pwe_home'     => "$home/",
            'PWE_CONF_pwe_core'     => "$ROOT/",
            'PWE_CONF_log_loglevel' => 3,
            'PWE_CONF_log_logout'   => 'STDERR',
            'FCGI_SOCKET_PATH'      => "127.0.0.1:$port",
            'PWE_CONF_pwe_static_session' => 0,
        );
        my $pid = start_server(script => "$ROOT/pwe.fcgi", cwd => $home, err => $errf, env => \%env);
        wait_for(sub { port_open($port) or !alive($pid) }, 30);
        return ($pid, $port, $errf);
    };
    my $stop = sub {
        my ($pid) = @_;
        kill('TERM', $pid);
        my $ended = wait_for(sub { !alive($pid) }, 15);
        kill('KILL', $pid) unless ($ended);
        my $st = $ended ? exit_status($pid) : undef;
        return ($st ? $st->{'code'} : -1);
    };

    # --- web bez databaze: rozepsana odpoved a upload ----------------------------------------
    PWE::TestEnv::reset_ramdisk($WEB);
    my ($pid, $port, $errf) = $server->($WEB, 'server-a');
    skip 'neni volny port', 1 unless ($pid);
    ok(alive($pid), 'server (web bez databaze) nastartoval') or diag(slurp($errf));
  SKIP: {
        skip 'server nebezi', 1 unless (alive($pid));

        my ($done, $out) = fcgi_get($port, 'page=fPage&func=partial');
        ok($done, 'server: pad po odeslani hlavicek - odpoved je ukoncena');
        my $r = parse($out);
        is($r->{'body'}, "PARTIAL-BODY\n", 'server: za rozepsanou odpoved se nic nepripoji');
        ok(alive($pid), 'server: po padu bezi dal');

        ($done, $out) = fcgi_get($port, 'page=nope');
        $r = parse($out);
        is($r->{'status'}, 404, 'server: dalsi request po rozepsane odpovedi dostane bezne chybovou stranku (priznak se nuluje)');
        like($r->{'body'}, qr/Chyba 404/, 'server: telo chybove stranky');

        ($done, $out) = fcgi_get($port, 'page=fPage&func=late404');
        is(parse($out)->{'body'}, "LATE-BODY\n", 'server: navratovy kod po vypsani odpovedi');

        # request bez session (pwe.static_session = 0) cookie neposila, dalsi request stranky ano
        ($done, $out) = fcgi_get($port, '', script => '/nic/neni.png');
        is(parse($out)->{'status'}, 404, 'server: lehky rezim 404');
        unlike($out, qr/^Set-Cookie:/mi, 'server: lehky rezim - chybova stranka bez cookie');
        ($done, $out) = fcgi_get($port, 'page=fPage&func=default');
        like($out, qr/^Set-Cookie: PWE-T32=/m, 'server: dalsi request stranky cookie posila (vypnuti plati jen pro jeden request)');
        ($done, $out) = fcgi_get($port, 'page=fPage&func=dies');
        is(parse($out)->{'status'}, 500, 'server: pad pred vystupem -> chybova stranka 500');

        # upload: docasny soubor v adresari webu, opakovane
        my $content = "SERVER-UPLOAD\n" x 3000;
        my %up      = multipart({page => 'fPage', func => 'upload'}, ['soubor', 'data.bin', $content]);
        my $own     = "${WEB}ramdisk/cgitemp";
        foreach my $n (1, 2) {
            ($done, $out) = fcgi_get($port, '', %up);
            $r = parse($out);
            like($r->{'body'}, qr{^TMP=\Q$own\E/[^/]+$}m, "server: upload $n - docasny soubor v adresari webu") or diag($out);
            like($r->{'body'}, qr/^SIZE=${\ length($content)}$/m, "server: upload $n - cely obsah");
            like($r->{'body'}, qr/^OWNDIR=0700$/m, "server: upload $n - adresar 0700");
            like($r->{'body'}, qr/^TMPDIR=undef$/m, "server: upload $n - kod stranky zmenu TMPDIR nevidi");
        }
        # docasny soubor posledniho requestu drzi objekt CGI do prichodu dalsiho requestu
        ok(scalar(files_in($own)) <= 1, 'server: v adresari zustava nejvys docasny soubor posledniho requestu');

        # adresar zmizel za behu (uklid ramdisku): zalozi se znovu
        remove_tree($own);
        ($done, $out) = fcgi_get($port, '', %up);
        like(parse($out)->{'body'}, qr{^TMP=\Q$own\E/[^/]+$}m, 'server: smazany adresar se pri dalsim uploadu zalozi znovu');

        ($done, $out) = fcgi_get($port, 'page=fPage&func=env');
        like(parse($out)->{'body'}, qr/^TMPDIR=undef$/m, 'server: request bez uploadu TMPDIR nema');
        is(scalar(files_in($own)), 0, 'server: s dalsim requestem docasny soubor uploadu zmizi');

        is($stop->($pid), 0, 'server: TERM, navratovy kod 0');
        my $log = slurp($errf);
        is(scalar(() = $log =~ /Response already started/g), 2, 'server: dva zaznamy o rozepsane odpovedi') or diag($log);
    }
    kill('KILL', $pid) if (alive($pid));

    # --- web s databazi: health 200 -> 503 -> 200 --------------------------------------------
    PWE::TestEnv::reset_ramdisk($WEBD);
    my $calls = "${WEBD}ramdisk/db-calls.log";
    my $down  = "${WEBD}ramdisk/db-down";
    unlink($calls, $down);
    ($pid, $port, $errf) = $server->($WEBD, 'server-d');
    skip 'neni volny port', 1 unless ($pid);
    ok(alive($pid), 'server (web s databazi) nastartoval') or diag(slurp($errf));
  SKIP: {
        skip 'server nebezi', 1 unless (alive($pid));

        my ($done, $out) = fcgi_get($port, '', script => '/healthz');
        is(parse($out)->{'status'}, 200, 'server: health 200');
        like($out, qr/\n\r?\nok\s*\z/, 'server: health telo ok');

        # health pinguje spojeni pri kazdem volani (ne jednou za pwe.db_ping_interval)
        unlink($calls);
        fcgi_get($port, '', script => '/healthz');
        is_deeply([sort (slurp($calls) =~ /^(ping \d)$/mg)], ['ping 0', 'ping 1', 'ping 2'], 'server: kazdy health request pinguje vsechna spojeni');

        put($down, "2\n");
        ($done, $out) = fcgi_get($port, '', script => '/healthz', params => {HTTP_COOKIE => 'PWE-T32=C0' . ('B' x 32)});
        my $r = parse($out);
        is($r->{'status'}, 503, 'server: vypadek spojeni -> health 503');
        is($r->{'body'}, "unavailable\n", 'server: health 503 telo');
        unlike($out, qr/^Set-Cookie:/mi, 'server: health 503 bez cookie');
        ok(alive($pid), 'server: po 503 bezi dal');

        unlink($down);
        ($done, $out) = fcgi_get($port, '', script => '/healthz');
        is(parse($out)->{'status'}, 200, 'server: po obnoveni spojeni zase 200');
        is(scalar(grep { -f $_ } glob("${WEBD}ramdisk/opts/* ${WEBD}ramdisk/opts/*/*")), 0, 'server: health requesty nezalozily zadnou session');
        unlike(slurp($calls), qr/^SQL:|^reconnect/m, 'server: health neposila dotazy ani neobnovuje spojeni');

        ($done, $out) = fcgi_get($port, 'page=fPage&func=default');
        like($out, qr/FUNC default/, 'server: stranka po health requestech');

        is($stop->($pid), 0, 'server s databazi: TERM, navratovy kod 0');
        my $log = slurp($errf);
        is(scalar(() = $log =~ /Health check: 503/g), 1, 'server: jeden zaznam o 503 v logu');
        is(scalar(() = $log =~ /Page printed/g), 1, 'server: health se neloguje jako stranka');
        is(scalar(() = slurp($calls) =~ /^disconnect \d$/mg), 3, 'server: pri ukonceni se odpoji vsechna spojeni');
    }
    kill('KILL', $pid) if (alive($pid));
}

# =============================================================================================
# Vyjimka pri cteni requestu (CGI::Fast->new) neukonci proces
# =============================================================================================
# Regrese: kdyz docasny soubor uploadu nesel zalozit (souborovy system jen pro cteni, plny disk),
# CGI.pm skoncil vyjimkou mimo jakykoli eval a proces enginu zanikl (webserver vratil 502).
# Selhani navodi modul nacteny pres PERL5OPT: zalozeni docasneho souboru spadne, dokud existuje znacka.
SKIP: {
    skip 'chybi Template / CGI::Fast', 1 unless (eval { require Template; require CGI::Fast; require CGI::File::Temp; require PWE::TestServer; 1 });
    PWE::TestServer->import(qw(free_port port_open wait_for start_server alive exit_status fcgi_get fcgi_send fcgi_read));

    my $inject = "$TMP/inject";
    my $mark   = "$TMP/break-temp.mark";
    mkdir($inject);
    put("$inject/PWEBreakTemp.pm", <<"EOM");
package PWEBreakTemp;
use strict;
require CGI::File::Temp;
{
    no warnings 'redefine';
    *CGI::File::Temp::new = sub { die "docasny soubor nejde zalozit (test)\\n" if (-e '$mark'); return File::Temp::new(\@_); };
}
1;
EOM
    (my $home = $WEB) =~ s{/+$}{};
    my %inject_env = ('PERL5LIB' => "$inject:$home:$ROOT", 'PERL5OPT' => '-MPWEBreakTemp');
    my %up = multipart({page => 'fPage', func => 'upload'}, ['soubor', 'data.bin', "OBSAH\n" x 100]);

    # jednorazove CGI
    PWE::TestEnv::reset_ramdisk($WEB);
    put($mark, '1');
    my $r = cgi($WEB, %up, env => {%inject_env});
    is($r->{'status'}, 500, 'CGI: request, ktery nejde nacist, dostane 500 (drive vyjimka bez odpovedi)') or diag($r->{'raw'} . $r->{'log'});
    like($r->{'body'}, qr/\AInternal Server Error/, 'CGI: textova odpoved bez podrobnosti chyby');
    unlike($r->{'raw'}, qr/docasny soubor|PWEBreakTemp|\.pm line/, 'CGI: text vyjimky se klientovi neposila');
    like($r->{'log'}, qr/\[E\].*Request se nepodarilo nacist: docasny soubor nejde zalozit/, 'CGI: chyba je v logu');
    unlink($mark);
    $r = cgi($WEB, %up, env => {%inject_env});
    is($r->{'status'}, 200, 'CGI: bez selhani se stejny request obslouzi (zastupny modul jinak nic nemeni)') or diag($r->{'raw'} . $r->{'log'});

    # FastCGI server: proces po selhani bezi dal
    my $port = free_port();
    skip 'neni volny port', 1 unless ($port);
    my $errf = "$TMP/server-read.err";
    my %env  = (
        'PATH'                  => ($ENV{'PATH'} || '/usr/bin:/bin'),
        'PWE_CONF_pwe_home'     => "$home/",
        'PWE_CONF_pwe_core'     => "$ROOT/",
        'PWE_CONF_log_loglevel' => 3,
        'PWE_CONF_log_logout'   => 'STDERR',
        'FCGI_SOCKET_PATH'      => "127.0.0.1:$port",
        %inject_env,
    );
    my $pid = start_server(script => "$ROOT/pwe.fcgi", cwd => $home, err => $errf, env => \%env);
    wait_for(sub { port_open($port) or !alive($pid) }, 30);
    ok(alive($pid), 'server se zastupnym modulem nastartoval') or diag(slurp($errf));
  SKIP: {
        skip 'server nebezi', 1 unless (alive($pid));

        put($mark, '1');
        my ($done, $out) = fcgi_get($port, '', method => 'POST', body => $up{'body'}, content_type => $up{'content_type'});
        ok($done, 'server: request, ktery nejde nacist, je ukonceny');
        is(parse($out)->{'status'}, 500, 'server: odpoved 500') or diag($out);
        ok(alive($pid), 'regrese: server po vyjimce pri cteni requestu bezi dal') or diag(slurp($errf));

        ($done, $out) = fcgi_get($port, 'page=fPage&func=default');
        is(parse($out)->{'status'}, 200, 'server: dalsi request se obslouzi');
        like($out, qr/FUNC default/, 'server: telo dalsiho requestu');

        unlink($mark);
        ($done, $out) = fcgi_get($port, '', method => 'POST', body => $up{'body'}, content_type => $up{'content_type'});
        is(parse($out)->{'status'}, 200, 'server: po odstraneni priciny projde i upload') or diag($out);
        like(slurp($errf), qr/\[E\].*Request se nepodarilo nacist/, 'server: chyba je v logu');
    }
    if (alive($pid)) {
        kill('TERM', $pid);
        wait_for(sub { !alive($pid) }, 15) or kill('KILL', $pid);
    }
    unlink($mark);
}

done_testing();
