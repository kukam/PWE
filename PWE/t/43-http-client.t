#!/usr/bin/env perl
# Klient HTTP: sluzba Services::Http nad mistnimi servery (127.0.0.1, potomci testu). Test se nepripojuje
# nikam jinam a zadne jmeno nepreklada pres DNS (jen cisla, localhost ze souboru hosts a podstrceny resolver).
#   A. nacteni sluzby, volby a konfigurace
#   B. pozadavky a co server skutecne dostal
#   C. JSON v odpovedi
#   D. chyby: kod odpovedi, cas, velikost, spojeni
#   E. presmerovani
#   F. neplatne adresy a hlavicky
#   G. public_only (ochrana proti SSRF)
#   H. log
#   I. TLS
#   J. cely engine (pwe.fcgi jako CGI)
use strict;
use warnings;

use Test::More;
use FindBin;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use IO::Socket::INET;
use MIME::Base64 ();
use POSIX        ();
use Time::HiRes  ();
use lib "$FindBin::Bin/lib";
use lib "$FindBin::Bin/../tools/lib";
use PWE::TestEnv;
use PWE::TestServer qw(free_port wait_for);

plan skip_all => 'chybi Template / CGI::Fast / JSON / HTTP::Tiny (spust v kontejneru: make test)'
  unless (eval { require Template; require CGI::Fast; require JSON; require HTTP::Tiny; require PWE::ToolEnv; 1 });
PWE::ToolEnv->import(qw(run_cgi parse_response));

my $MAIN = $$;
my $ROOT = PWE::TestEnv::root();
my $TMP  = tempdir('pwe-t43-XXXXXX', TMPDIR => 1, CLEANUP => 1);
my $WEB  = "$TMP/web/";
my $J    = JSON->new->utf8(1)->canonical(1);
my @SERVERS;

# Servery i s procesy jednotlivych spojeni (vlastni skupina procesu) konci s testem. Signal KILL, protoze
# TERM zachytava obsluha signalu knihovny FCGI, kterou potomci dedi z procesu testu.
END {
    if (defined($MAIN) and $$ == $MAIN) {
        my $status = $?;
        foreach my $pid (@SERVERS) { kill('-KILL', $pid); kill('KILL', $pid); }
        foreach my $pid (@SERVERS) { waitpid($pid, 0); }
        $? = $status;
    }
}

sub put {
    my ($file, $text) = @_;
    (my $dir = $file) =~ s{/[^/]+$}{};
    make_path($dir) unless (-d $dir);
    open(my $fh, '>', $file) or die "$file: $!";
    binmode($fh);
    print $fh $text;
    close($fh);
}

sub append {
    my ($file, $text) = @_;
    open(my $fh, '>>', $file) or return;
    binmode($fh);
    syswrite($fh, $text);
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

sub enc   { my $s = shift; $s =~ s/([^A-Za-z0-9\-._~])/sprintf('%%%02X', ord($1))/ge; return $s; }
sub unesc { my $s = shift; $s =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/ge;                   return $s; }
sub nap   { select(undef, undef, undef, $_[0]); }

# =====================================================================================================
# Mistni server HTTP: kazde spojeni obslouzi vlastni proces, odpoved urcuje cesta requestu.
# Prijata spojeni zapisuje do connections.log, requesty (JSON na radek) do requests.log.
# =====================================================================================================
sub swrite {
    my ($c, $data) = @_;
    my $off = 0;
    while ($off < length($data)) {
        my $n = syswrite($c, $data, length($data) - $off, $off);
        return 0 unless (defined($n));
        $off += $n;
    }
    return 1;
}

my %REASON = (
    200 => 'OK', 201 => 'Created', 204 => 'No Content', 300 => 'Multiple Choices', 301 => 'Moved Permanently', 302 => 'Found', 303 => 'See Other',
    307 => 'Temporary Redirect', 308 => 'Permanent Redirect', 401 => 'Unauthorized', 404 => 'Not Found', 422 => 'Unprocessable Entity',
    500 => 'Internal Server Error',
);

# vraci 1 = spojeni zustava otevrene pro dalsi request
sub reply {
    my ($c, $req, $status, $headers, $body) = @_;
    my @h   = @{$headers};
    my $out = "HTTP/1.1 $status " . ($REASON{$status} || 'Status') . "\r\n";
    push(@h, 'Content-Length' => length($body)) unless ($status == 204);
    while (@h) { my ($n, $v) = splice(@h, 0, 2); $out .= "$n: $v\r\n"; }
    $out .= "\r\n";
    $out .= $body unless ($req->{'method'} eq 'HEAD' or $status == 204);
    return swrite($c, $out);
}

# posila $total bajtu po 16 KiB (s hlavickou Content-Length, nebo po castech) a zapise, kolik se podarilo odeslat
sub stream {
    my ($c, $total, $chunked, $tag) = @_;
    my $sent  = 0;
    my $block = 'x' x 16384;
    if (swrite($c, "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\n" . ($chunked ? "Transfer-Encoding: chunked\r\n" : "Content-Length: $total\r\n") . "\r\n")) {
        while ($sent < $total) {
            last unless (swrite($c, ($chunked ? sprintf("%x\r\n", length($block)) . $block . "\r\n" : $block)));
            $sent += length($block);
        }
        swrite($c, "0\r\n\r\n") if ($chunked and $sent >= $total);
    }
    put("$TMP/sent.$tag.tmp", $sent);
    rename("$TMP/sent.$tag.tmp", "$TMP/sent.$tag");
    return 0;
}

sub route {
    my ($c, $req, $q, $body, $echo) = @_;
    my $path = $req->{'path'};
    my $json = ['Content-Type' => 'application/json'];
    my $text = ['Content-Type' => 'text/plain'];

    if ($path eq '/ping') { reply($c, $req, 200, [@{$text}, 'Connection' => 'close'], 'pong'); return 0; }
    return reply($c, $req, 200, $json, $echo) if ($path =~ m{/echo(?:/|\z)});
    return reply($c, $req, 200, ['Content-Type' => ($req->{'headers'}->{'content-type'} || 'application/octet-stream')], $body) if ($path eq '/mirror');
    if ($path eq '/raw') {
        my @h = ((defined($q->{'type'}) and length($q->{'type'})) ? ('Content-Type' => $q->{'type'}) : ());
        push(@h, split(/:/, $q->{'h'}, 2)) if (defined($q->{'h'}));
        return reply($c, $req, ($q->{'status'} || 200), \@h, pack('H*', (defined($q->{'hex'}) ? $q->{'hex'} : '')));
    }
    return reply($c, $req, 200, [@{$text}, 'Set-Cookie' => 'a=1', 'Set-Cookie' => 'b=2'], 'ok') if ($path eq '/cookies');
    return reply($c, $req, 204, [], '') if ($path eq '/empty');
    if ($path eq '/sleep') { nap($q->{'sec'}); return reply($c, $req, 200, $text, 'pozde'); }
    if ($path eq '/drip') {
        swrite($c, "HTTP/1.1 " . ($q->{'status'} || 200) . " X\r\nContent-Type: text/plain\r\nContent-Length: 1000\r\n\r\n") or return 0;
        foreach (1 .. 1000) { swrite($c, 'x') or last; nap(0.2); }
        return 0;
    }
    if ($path eq '/driphead') {
        foreach my $char (split(//, "HTTP/1.1 200 OK\r\n" . ("X-Pomalu: ano\r\n" x 60))) { swrite($c, $char) or last; nap(0.05); }
        return 0;
    }
    if ($path eq '/untilclose') { swrite($c, "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nConnection: close\r\n\r\n" . ('y' x ($q->{'n'} || 0))); return 0; }
    return stream($c, $q->{'n'}, 0, $q->{'tag'}) if ($path eq '/big');
    return stream($c, $q->{'n'}, 1, $q->{'tag'}) if ($path eq '/stream');
    if ($path =~ m{/redirect\z}) {
        return reply($c, $req, 200, $json, $echo) unless (defined($q->{'to'}));
        return reply($c, $req, ($q->{'code'} || 302), [@{$text}, 'Location' => $q->{'to'}], 'presmerovani');
    }
    if ($path eq '/hop') {
        nap($q->{'sec'}) if ($q->{'sec'});
        return reply($c, $req, 200, $json, $echo) unless ($q->{'n'});
        return reply($c, $req, 302, ['Location' => '/hop?n=' . ($q->{'n'} - 1) . ($q->{'sec'} ? "&sec=$q->{'sec'}" : '')], '');
    }
    return 0 if ($path eq '/close');
    if ($path eq '/garbage')   { swrite($c, "TOTO NENI HTTP\r\n\r\n"); return 0; }
    if ($path eq '/truncated') { swrite($c, "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 100\r\n\r\n0123456789"); return 0; }
    return reply($c, $req, 404, $text, 'nenalezeno');
}

sub serve {
    my ($c, $port) = @_;

    my ($buf, $nreq) = ('', 0);
    while (1) {
        while ($buf !~ /\r\n\r\n/) {
            my $n = sysread($c, $buf, 65536, length($buf));
            return unless ($n);
        }
        my ($head, $rest) = split(/\r\n\r\n/, $buf, 2);
        my @lines = split(/\r\n/, $head);
        my $first = shift(@lines);
        return unless (defined($first) and $first =~ m{\A([A-Z]+) (\S+) HTTP/1\.[01]\z});
        my ($method, $target) = ($1, $2);

        my %h;
        foreach my $line (@lines) {
            next unless ($line =~ /\A([^:]+):[ \t]*(.*)\z/);
            my ($name, $value) = (lc($1), $2);
            $h{$name} = (exists($h{$name}) ? "$h{$name}, $value" : $value);
        }
        my $length = ($h{'content-length'} || 0);
        while (length($rest) < $length) {
            my $n = sysread($c, $rest, 65536, length($rest));
            return unless ($n);
        }
        my $body = substr($rest, 0, $length);
        $buf = substr($rest, $length);
        $nreq++;

        my ($path, $query) = split(/\?/, $target, 2);
        $query = '' unless (defined($query));
        my %q;
        foreach my $pair (split(/&/, $query)) {
            my ($k, $v) = split(/=/, $pair, 2);
            $q{unesc($k)} = unesc(defined($v) ? $v : '');
        }

        my $req  = {port => $port + 0, method => $method, path => $path, query => $query, headers => \%h, body_hex => unpack('H*', $body), length => length($body), conn => $$ + 0, nreq => $nreq};
        my $echo = $J->encode($req);
        append("$TMP/requests.log", "$echo\n");

        return unless (route($c, $req, \%q, $body, $echo));
    }
}

# Spusti server v potomkovi a vrati port. S volbou tls => [ soubor certifikatu, soubor klice ] mluvi TLS.
sub start_server {
    my (%o) = @_;

    my $listen = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0, Proto => 'tcp', Listen => 64, ReuseAddr => 1);
    die "server nejde spustit: $!" unless ($listen);
    my $port = $listen->sockport();

    my $pid = fork();
    die "fork: $!" unless (defined($pid));
    if ($pid == 0) {
        POSIX::setsid();
        open(STDIN,  '<',  '/dev/null');
        open(STDOUT, '>>', "$TMP/server.log");
        open(STDERR, '>>', "$TMP/server.log");
        $SIG{'CHLD'} = 'IGNORE';
        $SIG{'PIPE'} = 'IGNORE';
        $SIG{$_}     = 'DEFAULT' foreach (qw(TERM INT USR1));
        $listen->timeout(2);
        while (1) {
            my $conn = $listen->accept();
            unless ($conn) {
                POSIX::_exit(0) unless (kill(0, $MAIN));    # test skoncil bez uklidu
                nap(0.01);
                next;
            }
            append("$TMP/connections.log", "$port\n");
            my $kid = fork();
            if (defined($kid) and $kid == 0) {
                close($listen);
                POSIX::_exit(0) if ($o{'tls'} and !IO::Socket::SSL->start_SSL($conn, SSL_server => 1, SSL_cert_file => $o{'tls'}->[0], SSL_key_file => $o{'tls'}->[1], Timeout => 10));
                eval { serve($conn, $port); 1 } or print STDERR "serve: $@";
                POSIX::_exit(0);
            }
            close($conn);
        }
        POSIX::_exit(0);
    }
    close($listen);
    push(@SERVERS, $pid);
    return $port;
}

# pocet spojeni, ktera server na portu zatim prijal od sluzby (kontrolni spojeni testu se nepocitaji)
my %PINGS;

sub connections {
    my ($port) = @_;
    my $s = IO::Socket::INET->new(PeerAddr => '127.0.0.1', PeerPort => $port, Proto => 'tcp', Timeout => 5) or die "kontrolni spojeni: $!";
    print $s "GET /ping HTTP/1.1\r\nHost: test\r\n\r\n";
    my $reply = do { local $/; <$s> };
    close($s);
    die "server na portu $port neodpovida" unless (defined($reply) and $reply =~ /pong/);
    $PINGS{$port}++;
    my $n = grep { $_ eq $port } split(/\n/, slurp("$TMP/connections.log"));
    return $n - $PINGS{$port};
}

# requesty, ktere server na portu dostal (bez kontrolnich)
sub requests {
    my ($port) = @_;
    my @r;
    foreach my $line (split(/\n/, slurp("$TMP/requests.log"))) {
        my $d = eval { $J->decode($line) } or next;
        push(@r, $d) if ($d->{'port'} == $port and $d->{'path'} ne '/ping');
    }
    return @r;
}

my $PA = start_server();
my $PB = start_server();
my $A  = "http://127.0.0.1:$PA";
my $B  = "http://127.0.0.1:$PB";

# ---------------------------------------------------------------------------------------------
# Docasny web (dva koreny: pwe.home = docasny web, pwe.core = engine)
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
        cgi_disableupload => 1,
        cgi_maxfilesize   => 1048576,
        assets_file       => "/favicon.ico, robots.txt",
        assets_dir        => "assets/, static/",
        assets_browse_dir => "",
        default_page      => "out",
        default_func      => "default",
        require_core      => ">=1.0",
        core_pages        => ["errorPage", "systemPage"],
        core_sites        => ["Default"],
        core_services     => ["Http"],
        core_entities     => [],
        development       => 0,
        prettyhtml        => 0,
        health_path       => "/healthz",
        strict_validation => 1,
    },
    http_client => { timeout => 10, max_size => 5242880, max_redirect => 5, agent => "PWE", public_only => 0, verify_ssl => 1, ssl_ca_file => "" },
    smtp_test   => { host => "127.0.0.1", port => 1, timeout => 1, debug => 0, hello => "pwe.test" },
    http => {
        http_host_path      => "/",
        layout_error_header => "templates/LayoutErrorHeader.html",
        layout_error_body   => "templates/LayoutErrorBody.html",
        languages           => ["CZE", "EN"],
        name                => 'PWE T43',
        title               => 'PWE T43',
        keywords            => '',
        description         => 'fixture',
        cookie_name         => 'PWE-T43',
        base_url            => 'test.local',
        cookie_expire_guest => 2,
        cookie_expire_user  => 30,
        csrf_check          => 0,
    },
    web  => { email_admin => 'admin@test.local', email_subtitle => 'PWE T43' },
    tmpl => { croot => "ramdisk/templates/", cache => 1 },
    log  => { loglevel => 1, logout => undef, log_delay => 0, log_delay_minimum => "0" },
};
CONF

put("${WEB}Pages/out/out.pm", <<'PAGE');
package Pages::out::out;

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $HTTP);

sub new {
    my ($class, $self, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI = $dbi; $LOG = $log; $CONF = $conf; $USER = $user;
    $WEB = $web; $VALIDATE = $validate; $ENTITIES = $entities;

    $self->{'func'}->{'default'} = [];
    $self->{'func'}->{'call'}    = [];

    bless $self, $class;
    return $self;
}

sub Service_Http { my ($self, $input) = @_; $HTTP = $input; }

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
}

sub default {
    my $self = shift;
    print "Content-Type: text/plain\n\nFUNC default";
    return;
}

# ?func=call&url=...&public=1: zavola adresu sluzbou a vypise vysledek
sub call {
    my $self = shift;
    my $r    = $HTTP->get($USER->getParam('url', 0, ''), timeout => 5, public_only => ($USER->getParam('public', 0, 0) ? 1 : 0));
    my $data = ((ref($r->{'data'}) eq 'HASH') ? $r->{'data'} : {});
    print "Content-Type: text/plain\n\n" . join(' ', map { "$_=" . (defined($r->{$_}) ? $r->{$_} : '') } qw(ok status error)) . " method=" . ($data->{'method'} || '') . " query=" . ($data->{'query'} || '');
    return;
}

1;
PAGE
put("${WEB}Pages/out/rb.tmpl",    "[% SET rb.out.title = \"T43\" %]\n\n");
put("${WEB}Pages/out/rb_EN.tmpl", "[% SET rb.out.title = \"T43\" %]\n\n");

my $E = PWE::TestEnv->boot(app => $WEB, core => $ROOT, logout => 'ramdisk/engine.log', loglevel => 4);
my ($P, $S, $U, $C, $V, $LOG, $W, $EN) = @{$E}{qw(PAGES SERVICES USER CONF VALIDATE LOG WEB ENTITIES)};
my $LOGFILE = "${WEB}ramdisk/engine.log";

sub logtail { my $from = shift; return substr(slurp($LOGFILE), $from); }
sub loglen  { return length(slurp($LOGFILE)); }
sub hexbody { my $r    = shift; return pack('H*', $r->{'data'}->{'body_hex'}); }

sub dies_like {
    my ($code, $re, $name) = @_;
    my $ok  = eval { $code->(); 1 };
    my $err = $@;
    ok((!$ok and $err =~ $re), $name) or diag($ok ? 'bez vyjimky' : "vyjimka: $err");
}

# vysledek neuspesneho volani: druh chyby, kod odpovedi, ok => 0
sub fails {
    my ($r, $error, $status, $name) = @_;
    is_deeply([$r->{'ok'}, $r->{'error'}, $r->{'status'}], [0, $error, $status], $name) or diag(explain({%{$r}, content => substr($r->{'content'}, 0, 200)}));
}

sub timed {
    my ($code) = @_;
    my $t = Time::HiRes::time();
    my $r = $code->();
    return ($r, Time::HiRes::time() - $t);
}

# adresa, na ktere server A vrati zadane telo, typ obsahu a kod
sub raw {
    my ($body, $type, %o) = @_;
    return "$A/raw?hex=" . unpack('H*', $body) . (defined($type) ? '&type=' . enc($type) : '') . join('', map { "&$_=" . enc($o{$_}) } sort keys %o);
}

# "Prilis zlutoucky kun" s diakritikou: bajty UTF-8 a tentyz text jako retezec znaku Perlu
my $CZ       = "P\xc5\x99\xc3\xadli\xc5\xa1 \xc5\xbelu\xc5\xa5ou\xc4\x8dk\xc3\xbd k\xc5\xaf\xc5\x88";
my $CZ_CHARS = $CZ;
utf8::decode($CZ_CHARS);
my $KEY       = "kl\xc3\xad\xc4\x8d";
my $KEY_CHARS = $KEY;
utf8::decode($KEY_CHARS);

# =====================================================================================================
# A. nacteni sluzby, volby a konfigurace
# =====================================================================================================
ok($S->isExistService('Http'), 'sluzba Http z enginu je nactena (pwe.core_services)');
my $H = $S->getServiceObject('Http');
isa_ok($H, 'Services::Http::Http');
ok($P->isExistPage('out'), 'stranka s injektorem Service_Http je nactena');
ok(!(grep { $H->can($_) } qw(newRequest flush autostart)), 'sluzba nema hook requestu ani startu');
is(scalar(keys %{$H->{'clients'}}), 0, 'objekt HTTP::Tiny vznika az pri prvnim volani');
unlike(slurp("$ROOT/Services/Http/Http.pm"), qr/^(?:use|require)\s+Libs::/m, 'sluzba nenacita tridy enginu pres use');

{
    my $c0 = connections($PA);
    my @bad = (
        ['neznama volba',                    sub { $H->get("$A/echo", timout => 5) },                                   qr/\AHttp: neznama volba: timout\n\z/],
        ['preklep ve volbe public_only',     sub { $H->get("$A/echo", public_olny => 1) },                              qr/\AHttp: neznama volba: public_olny/],
        ['overeni TLS nejde vypnout volbou', sub { $H->get("$A/echo", verify_ssl => 0) },                               qr/\AHttp: neznama volba: verify_ssl/],
        ['lichy pocet argumentu',            sub { $H->get("$A/echo", 'timeout') },                                     qr/\AHttp: volby se predavaji jako dvojice/],
        ['nepodporovana metoda',             sub { $H->request('TRACE', "$A/echo") },                                   qr/\AHttp: metoda musi byt GET, HEAD, POST, PUT, PATCH nebo DELETE/],
        ['metoda undef',                     sub { $H->request(undef, "$A/echo") },                                     qr/\AHttp: metoda musi byt/],
        ['timeout neni cislo',               sub { $H->get("$A/echo", timeout => 'abc') },                              qr/\AHttp: volba timeout musi byt cislo/],
        ['timeout 0',                        sub { $H->get("$A/echo", timeout => 0) },                                  qr/\AHttp: volba timeout/],
        ['timeout zaporny',                  sub { $H->get("$A/echo", timeout => -1) },                                 qr/\AHttp: volba timeout/],
        ['timeout nad 3600',                 sub { $H->get("$A/echo", timeout => 3601) },                               qr/\AHttp: volba timeout/],
        ['max_size 0',                       sub { $H->get("$A/echo", max_size => 0) },                                 qr/\AHttp: volba max_size/],
        ['max_size neni cele cislo',         sub { $H->get("$A/echo", max_size => '1.5') },                             qr/\AHttp: volba max_size/],
        ['max_redirect nad 20',              sub { $H->get("$A/echo", max_redirect => 21) },                            qr/\AHttp: volba max_redirect/],
        ['max_redirect neni cislo',          sub { $H->get("$A/echo", max_redirect => 'x') },                           qr/\AHttp: volba max_redirect/],
        ['headers neni hash',                sub { $H->get("$A/echo", headers => ['A', 'b']) },                         qr/\AHttp: volba headers musi byt hash/],
        ['nazev hlavicky s mezerou',         sub { $H->get("$A/echo", headers => {'X Y' => 1}) },                       qr/\AHttp: neplatny nazev hlavicky/],
        ['nazev hlavicky s dvojteckou',      sub { $H->get("$A/echo", headers => {'X:Y' => 1}) },                       qr/\AHttp: neplatny nazev hlavicky/],
        ['nazev hlavicky s koncem radku',    sub { $H->get("$A/echo", headers => {"X\r\nY" => 1}) },                    qr/\AHttp: neplatny nazev hlavicky/],
        ['prazdny nazev hlavicky',           sub { $H->get("$A/echo", headers => {'' => 1}) },                          qr/\AHttp: neplatny nazev hlavicky/],
        ['hlavicka Host',                    sub { $H->get("$A/echo", headers => {'Host' => 'jiny.example'}) },         qr/\AHttp: hlavicku Host sestavuje klient sam/],
        ['hlavicka Content-Length',          sub { $H->post("$A/echo", headers => {'content-length' => 5}) },           qr/\AHttp: hlavicku content-length sestavuje klient sam/],
        ['hlavicka Transfer-Encoding',       sub { $H->post("$A/echo", headers => {'Transfer-Encoding' => 'chunked'}) }, qr/\AHttp: hlavicku Transfer-Encoding/],
        ['basic neni pole',                  sub { $H->get("$A/echo", basic => 'a:b') },                                qr/\AHttp: volba basic musi byt pole/],
        ['basic s jednou hodnotou',          sub { $H->get("$A/echo", basic => ['a']) },                                qr/\AHttp: volba basic musi byt pole/],
        ['basic s undef',                    sub { $H->get("$A/echo", basic => ['a', undef]) },                         qr/\AHttp: volba basic musi byt pole/],
        ['basic a bearer soucasne',          sub { $H->get("$A/echo", basic => ['a', 'b'], bearer => 'c') },            qr/\AHttp: volby basic a bearer nejdou pouzit soucasne/],
        ['bearer jako odkaz',                sub { $H->get("$A/echo", bearer => ['x']) },                               qr/\AHttp: volba bearer musi byt retezec/],
        ['form a content soucasne',          sub { $H->post("$A/echo", form => {a => 1}, content => 'x') },             qr/\AHttp: telo urcuje jen jedna z voleb/],
        ['content a data soucasne',          sub { $H->post("$A/echo", content => 'x', data => {}) },                   qr/\AHttp: telo urcuje jen jedna z voleb/],
        ['postJson s volbou content',        sub { $H->postJson("$A/echo", {}, content => 'x') },                       qr/\AHttp: telo urcuje jen jedna z voleb/],
        ['postJson s volbou form',           sub { $H->postJson("$A/echo", {}, form => {a => 1}) },                     qr/\AHttp: telo urcuje jen jedna z voleb/],
        ['telo metodou GET',                 sub { $H->get("$A/echo", form => {a => 1}) },                              qr/\AHttp: telo \(form, content, data\) nejde poslat metodou GET/],
        ['telo metodou HEAD',                sub { $H->request('HEAD', "$A/echo", content => 'x') },                    qr/\AHttp: telo .* nejde poslat metodou HEAD/],
        ['form neni hash ani pole',          sub { $H->post("$A/echo", form => 'a=1') },                                qr/\AHttp: volba form musi byt hash/],
        ['form jako pole s lichym poctem',   sub { $H->post("$A/echo", form => ['a']) },                                qr/\AHttp: volba form musi byt hash/],
        ['form s vnorenym hashem',           sub { $H->post("$A/echo", form => {a => {b => 1}}) },                      qr/\AHttp: hodnota pole ve volbe form/],
        ['query neni hash ani pole',         sub { $H->get("$A/echo", query => 'a=1') },                                qr/\AHttp: volba query musi byt hash/],
        ['content jako odkaz',               sub { $H->post("$A/echo", content => ['x']) },                             qr/\AHttp: volba content musi byt retezec bajtu/],
        ['prazdny type',                     sub { $H->post("$A/echo", content => 'x', type => '') },                   qr/\AHttp: volba type musi byt neprazdny retezec/],
        ['data s kodem',                     sub { $H->postJson("$A/echo", {a => sub { 1 }}) },                         qr/\AHttp: data nejdou prevest na JSON: /],
        ['data s objektem',                  sub { $H->postJson("$A/echo", {a => bless({}, 'T43::Objekt')}) },          qr/\AHttp: data nejdou prevest na JSON: /],
    );
    dies_like($_->[1], $_->[2], "chyba v kodu konci vyjimkou: $_->[0]") foreach (@bad);

    my $deep = 'x';
    $deep = [$deep] for (1 .. 65);
    dies_like(sub { $H->postJson("$A/echo", $deep) }, qr/\AHttp: data nejdou prevest na JSON: data jsou vnorena hloubeji nez 64 urovni\n\z/, 'chyba v kodu konci vyjimkou: data vnorena 65 urovni');
    my $loop = {};
    $loop->{'ja'} = $loop;
    dies_like(sub { $H->postJson("$A/echo", $loop) }, qr/\AHttp: data nejdou prevest na JSON: data jsou vnorena hloubeji/, 'chyba v kodu konci vyjimkou: data odkazuji sama na sebe');
    delete($loop->{'ja'});

    is(connections($PA), $c0, 'chyba v kodu: zadne spojeni se nenavazalo');
}

# --- vychozi hodnoty a konfigurace ---------------------------------------------------------------------
{
    local $C->{'http_client'} = {};
    my $o = $H->options('GET', {});
    is_deeply([@{$o}{qw(method timeout max_size max_redirect public_only log_path)}], ['GET', 10, 5242880, 5, 0, 1], 'bez konfigurace: timeout 10 s, max_size 5 MiB, max_redirect 5, public_only 0');
    ok(!defined($o->{'json'}), 'bez volby json se odpoved dekoduje podle typu obsahu');
    is_deeply($o->{'headers'}, {'user-agent' => ['User-Agent', 'PWE']}, 'bez konfigurace: jedina hlavicka User-Agent: PWE');
    is($H->flag('verify_ssl', 1), 1, 'bez konfigurace: overeni certifikatu zapnute');
}
{
    delete(local $C->{'http_client'});
    my $o = $H->options('GET', {});
    is_deeply([@{$o}{qw(timeout max_size max_redirect public_only)}], [10, 5242880, 5, 0], 'web bez sekce http_client v conf: vychozi hodnoty');
    is($H->get("$A/echo")->{'ok'}, 1, '... a volani funguje');
}
{
    local $C->{'http_client'} = {timeout => '2.5', max_size => 1000, max_redirect => 0, agent => 'MujWeb/1.0', public_only => 1};
    my $o = $H->options('get', {});
    is_deeply([@{$o}{qw(method timeout max_size max_redirect public_only)}], ['GET', 2.5, 1000, 0, 1], 'hodnoty z conf http_client (metoda i malymi pismeny)');
    is($o->{'headers'}->{'user-agent'}->[1], 'MujWeb/1.0', 'User-Agent z http_client.agent');
    $o = $H->options('GET', {timeout => 7, max_size => 5, max_redirect => 3, public_only => 0});
    is_deeply([@{$o}{qw(timeout max_size max_redirect public_only)}], [7, 5, 3, 0], 'volba volani ma prednost pred konfiguraci (i public_only => 0)');
}
{
    local $C->{'http_client'} = {timeout => 'abc', max_size => -5, max_redirect => 99, agent => "Zly\r\nX-Injected: 1"};
    my $from = loglen();
    my $o    = $H->options('GET', {});
    $H->options('GET', {});
    is_deeply([@{$o}{qw(timeout max_size max_redirect)}], [10, 5242880, 5], 'neplatne hodnoty v konfiguraci -> vychozi');
    is($o->{'headers'}->{'user-agent'}->[1], 'PWE', 'agent s koncem radku v konfiguraci -> vychozi');
    my $log = logtail($from);
    foreach my $key (qw(timeout max_size max_redirect)) {
        my @e = ($log =~ /\[E\][^\n]*Http: neplatna hodnota http_client\.$key /g);
        is(scalar(@e), 1, "neplatne http_client.$key je v logu jako chyba, jen jednou");
    }
}
foreach my $case (['1', 1], ['yes', 1], ['true', 1], ['', 1], ['abc', 1], ['0', 0], ['false', 0], ['OFF', 0], ['No', 0]) {
    local $C->{'http_client'} = {public_only => $case->[0], verify_ssl => $case->[0]};
    is($H->flag('verify_ssl', 1), $case->[1], "prepinac verify_ssl '$case->[0]' -> $case->[1] (vypina jen 0, false, off, no)");
    is($H->options('GET', {})->{'public_only'}, $case->[1], "prepinac public_only '$case->[0]' -> $case->[1]");
}

# =====================================================================================================
# B. pozadavky a co server skutecne dostal
# =====================================================================================================
{
    my $r = $H->get("$A/echo?x=1&y=%C5%99");
    is_deeply([sort keys %{$r}], [qw(content data error headers ok reason status url)], 'vysledek ma prave klice ok, status, reason, headers, content, data, url, error');
    is_deeply([@{$r}{qw(ok status reason error)}], [1, 200, 'OK', undef], 'GET: ok 1, status 200, reason OK, error undef');
    is($r->{'url'}, "$A/echo?x=1&y=%C5%99", 'GET: url je volana adresa');
    is($r->{'headers'}->{'content-type'}, 'application/json', 'GET: hlavicky odpovedi s nazvy malymi pismeny');
    like($r->{'content'}, qr/\A\{.*"method":"GET"/s, 'GET: content je telo odpovedi');
    is_deeply([@{$r->{'data'}}{qw(method path query length)}], ['GET', '/echo', 'x=1&y=%C5%99', 0], 'GET: server dostal metodu, cestu a query string beze zmeny, bez tela');
    is($r->{'data'}->{'headers'}->{'host'},       "127.0.0.1:$PA", 'GET: hlavicka Host');
    is($r->{'data'}->{'headers'}->{'user-agent'}, 'PWE',           'GET: User-Agent PWE');
    ok(!exists($r->{'data'}->{'headers'}->{'content-type'}) && !exists($r->{'data'}->{'headers'}->{'authorization'}), 'GET: zadny Content-Type ani Authorization navic');

    is(scalar(keys %{$H->{'clients'}}), 1, 'po prvnim volani existuje jeden objekt HTTP::Tiny');
    my $http = $H->client();
    isa_ok($http, 'HTTP::Tiny');
    is($http->{'verify_SSL'},   1, 'HTTP::Tiny dostal verify_SSL => 1');
    is($http->{'max_redirect'}, 0, 'HTTP::Tiny sam presmerovani nesleduje');
    ok(!(grep { defined($http->{$_}) } qw(proxy http_proxy https_proxy)), 'HTTP::Tiny nema nastavenou proxy');

    my $r2 = $H->get("$A/echo");
    my $r3 = $H->get("$A/echo");
    is($r3->{'data'}->{'conn'}, $r2->{'data'}->{'conn'},     'dalsi volani na tentyz server pouzije otevrene spojeni');
    is($r3->{'data'}->{'nreq'}, $r2->{'data'}->{'nreq'} + 1, '... jako dalsi request v nem');
    is($H->client(), $http, '... a tentyz objekt HTTP::Tiny');
}

# --- proxy z prostredi se nepouziva ---------------------------------------------------------------------
{
    local @ENV{qw(http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY)} = ('http://127.0.0.1:9/') x 6;
    my $H2 = Services::Http::Http->new($C, $LOG, $V, $E->{'DBI'}, $EN, $U, $W);
    my $r  = $H2->get("$A/echo");
    is($r->{'ok'}, 1, 'promenne prostredi http_proxy, https_proxy a all_proxy klient nepouziva');
}

# --- adresa: normalizace, query, hlavicky -----------------------------------------------------------------
{
    my $r = $H->get("HTTP://LOCALHOST:$PA/echo#kotva");
    is($r->{'ok'},  1,                            'schema a jmeno serveru velkymi pismeny');
    is($r->{'url'}, "http://localhost:$PA/echo", '... url je malymi pismeny a bez casti za #');
    is($r->{'data'}->{'path'}, '/echo', '... cast za # server nedostal');

    $r = $H->get("$A/echo/\xc5\x99?q=\xc5\x99");
    is($r->{'data'}->{'path'},  '/echo/%C5%99', 'bajty nad 127 v ceste se posilaji jako %XX');
    is($r->{'data'}->{'query'}, 'q=%C5%99',     '... i v query stringu');
    my $wide = "$A/echo/\x{159}";
    is($H->get($wide)->{'data'}->{'path'}, '/echo/%C5%99', 'adresa jako retezec znaku Perlu = tytez bajty UTF-8');

    is($H->get("http://127.0.0.1:$PA")->{'status'}, 404, 'adresa bez cesty = cesta /');

    $r = $H->get("$A/echo", query => {b => 'x y&z=1', a => 1, c => [1, 2], k => $CZ, e => undef});
    is($r->{'data'}->{'query'}, 'a=1&b=x%20y%26z%3D1&c=1&c=2&e=&k=' . enc($CZ), 'query: hash v abecednim poradi, pole hodnot, kodovani %XX');
    is($r->{'url'}, "$A/echo?" . $r->{'data'}->{'query'}, '... a je soucasti url ve vysledku');
    $r = $H->get("$A/echo?page=2", query => [z => 1, a => 2, z => 3]);
    is($r->{'data'}->{'query'}, 'page=2&z=1&a=2&z=3', 'query: pripoji se za query string adresy, pole dvojic drzi poradi');
    is($H->get("$A/echo", query => {k => $CZ_CHARS})->{'data'}->{'query'}, 'k=' . enc($CZ), 'query: retezec znaku Perlu = tytez bajty');
    is($H->get("$A/echo?a=1", query => {})->{'data'}->{'query'}, 'a=1', 'query: prazdny hash adresu nemeni');

    $r = $H->get("$A/echo", headers => {'X-Test' => '  hodnota s mezerou  ', 'Accept' => 'application/json', 'X-Tab' => "a\tb"});
    is($r->{'data'}->{'headers'}->{'x-test'}, 'hodnota s mezerou', 'headers: vlastni hlavicka dorazi bez okrajovych mezer');
    is($r->{'data'}->{'headers'}->{'accept'}, 'application/json',  'headers: Accept');
    is($r->{'data'}->{'headers'}->{'x-tab'},  "a\tb",              'headers: tabulator uvnitr hodnoty je v poradku');
    is($H->get("$A/echo", headers => {'User-Agent' => 'Jiny/2'})->{'data'}->{'headers'}->{'user-agent'}, 'Jiny/2', 'headers: User-Agent z volani ma prednost');
    {
        local $C->{'http_client'}->{'agent'} = 'MujWeb/1.0';
        is($H->get("$A/echo")->{'data'}->{'headers'}->{'user-agent'}, 'MujWeb/1.0', 'User-Agent z konfigurace dorazi na server');
    }

    $r = $H->get("$A/echo", basic => ['uzivatel', 'heslo:s dvojteckou']);
    is($r->{'data'}->{'headers'}->{'authorization'}, 'Basic ' . MIME::Base64::encode_base64('uzivatel:heslo:s dvojteckou', ''), 'basic: Authorization Basic base64(jmeno:heslo)');
    is($H->get("$A/echo", basic => ['u', $CZ_CHARS])->{'data'}->{'headers'}->{'authorization'}, 'Basic ' . MIME::Base64::encode_base64("u:$CZ", ''), 'basic: heslo jako retezec znaku = bajty UTF-8');
    is($H->get("$A/echo", bearer => 'abc.DEF-123_~+/=')->{'data'}->{'headers'}->{'authorization'}, 'Bearer abc.DEF-123_~+/=', 'bearer: Authorization Bearer token');
    is($H->get("$A/echo", bearer => 'novy', headers => {'Authorization' => 'Stary'})->{'data'}->{'headers'}->{'authorization'}, 'Bearer novy', 'bearer ma prednost pred hlavickou Authorization z headers');
}

# --- POST: formular, bajty, JSON ---------------------------------------------------------------------------
{
    my $r    = $H->post("$A/echo", form => {b => 'x y&z=1', a => 1, c => [1, 2], k => $CZ, e => undef});
    my $body = 'a=1&b=x%20y%26z%3D1&c=1&c=2&e=&k=' . enc($CZ);
    is($r->{'ok'}, 1, 'POST formulare');
    is($r->{'data'}->{'method'}, 'POST', '... metodou POST');
    is(hexbody($r), $body, '... telo: pole v abecednim poradi, hodnoty jako %XX');
    is($r->{'data'}->{'headers'}->{'content-type'},   'application/x-www-form-urlencoded', '... Content-Type formulare');
    is($r->{'data'}->{'headers'}->{'content-length'}, length($body),                       '... Content-Length = delka tela');
    is(hexbody($H->post("$A/echo", form => [z => 1, a => 2, z => 3])), 'z=1&a=2&z=3',       'form jako pole dvojic drzi poradi');
    is(hexbody($H->post("$A/echo", form => {k => $CZ_CHARS})),          'k=' . enc($CZ),    'form: retezec znaku Perlu = tytez bajty');
    is($H->post("$A/echo", form => {a => 1}, type => 'application/x-www-form-urlencoded; charset=utf-8')->{'data'}->{'headers'}->{'content-type'},
        'application/x-www-form-urlencoded; charset=utf-8', 'form: volba type prepise Content-Type');

    my $bytes = "\x00\x01\xff<a>\xc5\x99</a>\r\n";
    $r = $H->post("$A/echo", content => $bytes, type => 'text/xml');
    is($r->{'data'}->{'body_hex'}, unpack('H*', $bytes), 'content: bajty tela dorazi beze zmeny');
    is($r->{'data'}->{'headers'}->{'content-type'}, 'text/xml', 'content: Content-Type z volby type');
    is(hexbody($H->post("$A/echo", content => $CZ_CHARS, type => 'text/plain; charset=utf-8')), $CZ, 'content jako retezec znaku Perlu se posle v UTF-8');
    is($H->post("$A/echo", content => 'x')->{'data'}->{'headers'}->{'content-type'}, 'application/octet-stream', 'content bez type: application/octet-stream');
    is($H->post("$A/echo", content => 'a;b', headers => {'Content-Type' => 'text/csv'})->{'data'}->{'headers'}->{'content-type'}, 'text/csv', 'content: Content-Type z headers');
    is($H->post("$A/echo", content => 'a;b', headers => {'Content-Type' => 'text/csv'}, type => 'text/plain')->{'data'}->{'headers'}->{'content-type'}, 'text/plain', 'content: volba type ma prednost pred headers');
    $r = $H->post("$A/echo", content => '');
    is_deeply([$r->{'data'}->{'length'}, $r->{'data'}->{'headers'}->{'content-length'}], [0, 0], 'POST s prazdnym telem: Content-Length 0');
    $r = $H->post("$A/echo");
    is_deeply([$r->{'data'}->{'method'}, $r->{'data'}->{'length'}], ['POST', 0], 'POST bez tela');

    my $json = '{"a":"' . $CZ . '","b":[1,"dva",null,true,false,true],"f":1.5,"' . $KEY . '":"x","n":42,"s":"42"}';
    my $data = sub { return {a => $_[0], b => [1, 'dva', undef, \1, \0, JSON::true()], f => 1.5, $_[1] => 'x', n => 42, s => '42'}; };
    $r = $H->postJson("$A/echo", $data->($CZ, $KEY));
    is($r->{'ok'}, 1, 'postJson');
    is(hexbody($r), $json, 'postJson: telo je JSON v bajtech UTF-8 (klice v abecednim poradi, cisla bez uvozovek, true/false/null)');
    is($r->{'data'}->{'headers'}->{'content-type'},   'application/json', 'postJson: Content-Type application/json');
    is($r->{'data'}->{'headers'}->{'content-length'}, length($json),      'postJson: Content-Length v bajtech');
    my $chars = $data->($CZ_CHARS, $KEY_CHARS);
    is(hexbody($H->postJson("$A/echo", $chars)), $json, 'postJson: data s retezci znaku Perlu daji tytez bajty');
    ok(utf8::is_utf8($chars->{'a'}) && exists($chars->{$KEY_CHARS}), 'postJson: data volajiciho zustala beze zmeny');
    is(hexbody($H->postJson("$A/echo", 'text')), '"text"', 'postJson: retezec na nejvyssi urovni');
    is(hexbody($H->postJson("$A/echo", undef)),  'null',   'postJson: undef = null');
    is(hexbody($H->postJson("$A/echo", [])),     '[]',     'postJson: prazdne pole');
    is($H->postJson("$A/echo", {}, type => 'application/vnd.api+json')->{'data'}->{'headers'}->{'content-type'}, 'application/vnd.api+json', 'postJson: volba type prepise Content-Type');

    # tam a zpet: data -> JSON -> server -> JSON -> data
    $r = $H->postJson("$A/mirror", $data->($CZ_CHARS, $KEY_CHARS));
    is_deeply($r->{'data'}, {a => $CZ, b => [1, 'dva', undef, 1, 0, 1], f => 1.5, $KEY => 'x', n => 42, s => '42'}, 'tam a zpet: retezce a klice jako bajty UTF-8, true/false jako 1/0, null jako undef');
    ok(!utf8::is_utf8($r->{'data'}->{'a'}) && length($r->{'data'}->{'a'}) == length($CZ), '... retezec z odpovedi neni retezec znaku Perlu');
    ok(!(grep { utf8::is_utf8($_) } keys %{$r->{'data'}}), '... ani klice');
    is($J->encode($r->{'data'}->{'n'}) . $J->encode($r->{'data'}->{'s'}), '42"42"', '... cislo zustalo cislem, retezec retezcem');

    # ostatni metody
    $r = $H->request('PUT', "$A/echo", data => {id => 7});
    is_deeply([$r->{'data'}->{'method'}, hexbody($r), $r->{'data'}->{'headers'}->{'content-type'}], ['PUT', '{"id":7}', 'application/json'], 'request PUT s volbou data posila JSON');
    $r = $H->request('PATCH', "$A/echo", content => 'zmena', type => 'text/plain');
    is_deeply([$r->{'data'}->{'method'}, hexbody($r)], ['PATCH', 'zmena'], 'request PATCH s telem');
    $r = $H->request('DELETE', "$A/echo/7");
    is_deeply([$r->{'ok'}, $r->{'data'}->{'method'}, $r->{'data'}->{'path'}, $r->{'data'}->{'length'}], [1, 'DELETE', '/echo/7', 0], 'request DELETE bez tela');
    is($H->request('delete', "$A/echo", form => {a => 1})->{'data'}->{'method'}, 'DELETE', 'metoda malymi pismeny, DELETE s telem');
    $r = $H->request('HEAD', "$A/echo");
    is_deeply([$r->{'ok'}, $r->{'status'}, $r->{'content'}, $r->{'data'}], [1, 200, '', undef], 'request HEAD: odpoved bez tela');
    is((requests($PA))[-1]->{'method'}, 'HEAD', '... server dostal metodu HEAD');
}

# =====================================================================================================
# C. JSON v odpovedi
# =====================================================================================================
{
    my $body = '{"text":"' . $CZ . '","ano":true,"ne":false,"nic":null,"cislo":42,"des":1.5,"pole":[1,"' . $CZ . '",{"x":[]}],"' . $KEY . '":{"y":"z"},"esc":"\u0159\ud83d\ude00"}';
    my $r    = $H->get(raw($body, 'application/json; charset=utf-8'));
    is_deeply([$r->{'ok'}, $r->{'error'}], [1, undef], 'odpoved s typem application/json se dekoduje sama');
    is_deeply(
        $r->{'data'},
        {text => $CZ, ano => 1, ne => 0, nic => undef, cislo => 42, des => 1.5, pole => [1, $CZ, {x => []}], $KEY => {y => 'z'}, esc => "\xc5\x99\xf0\x9f\x98\x80"},
        'data: cesky text jako bajty UTF-8, true/false jako 1/0, null jako undef, zapis \u jako bajty'
    );
    ok(!utf8::is_utf8($r->{'data'}->{'text'}) && !utf8::is_utf8($r->{'data'}->{'pole'}->[1]) && !utf8::is_utf8($r->{'data'}->{'esc'}), 'data: zadny retezec neni retezec znaku Perlu');
    ok(!ref($r->{'data'}->{'ano'}) && !ref($r->{'data'}->{'ne'}), 'data: logicke hodnoty nejsou objekty');
    ok(exists($r->{'data'}->{'nic'}), 'data: klic s hodnotou null existuje');
    is($r->{'content'}, $body, 'content zustava puvodni telo');

    foreach my $type ('application/json', 'Application/JSON', 'application/problem+json', 'application/vnd.api+json; charset=UTF-8', ' application/json ;charset=utf-8') {
        is_deeply($H->get(raw('{"a":1}', $type))->{'data'}, {a => 1}, "typ '$type' se dekoduje");
    }
    foreach my $type ('text/plain', 'text/html; charset=utf-8', 'application/jsonp', 'application/x-json-stream', 'text/json') {
        my $x = $H->get(raw('{"a":1}', $type));
        is_deeply([$x->{'ok'}, $x->{'data'}, $x->{'content'}], [1, undef, '{"a":1}'], "typ '$type' se nedekoduje");
    }
    my $x = $H->get(raw('{"a":1}', undef));
    is_deeply([$x->{'ok'}, $x->{'data'}], [1, undef], 'odpoved bez Content-Type se nedekoduje');
    is_deeply($H->get(raw('{"a":1}', 'text/plain'), json => 1)->{'data'}, {a => 1}, 'json => 1 dekoduje bez ohledu na typ');
    $x = $H->get(raw('{"a":1}', 'application/json'), json => 0);
    is_deeply([$x->{'ok'}, $x->{'data'}], [1, undef], 'json => 0 nedekoduje ani application/json');

    $x = $H->get(raw('{"a":', 'application/json'));
    fails($x, 'json', 200, 'neplatny JSON s typem application/json: chyba json');
    is_deeply([$x->{'content'}, $x->{'data'}, $x->{'reason'}], ['{"a":', undef, 'OK'], '... content zustava, data undef');
    fails($H->get(raw('<html>chyba</html>', 'text/html'), json => 1), 'json', 200, 'json => 1 a odpoved, ktera JSON neni: chyba json');
    fails($H->postJson(raw('ok', 'text/plain'), {a => 1}), 'json', 200, 'postJson ceka JSON: odpoved "ok" je chyba json');
    $x = $H->postJson(raw('ok', 'text/plain'), {a => 1}, json => 0);
    is_deeply([$x->{'ok'}, $x->{'content'}, $x->{'data'}], [1, 'ok', undef], 'postJson s json => 0: odpoved, ktera JSON neni, je v poradku');
    fails($H->get(raw("{\"a\":\"\xff\xfe\"}", 'application/json')), 'json', 200, 'JSON s neplatnym UTF-8: chyba json');

    is_deeply($H->get(raw("\xEF\xBB\xBF{\"a\":1}", 'application/json'))->{'data'}, {a => 1}, 'JSON se znackou BOM se dekoduje');
    is_deeply($H->get(raw(('[' x 64) . (']' x 64), 'application/json'))->{'ok'}, 1, 'JSON vnoreny 64 urovni projde');
    fails($H->get(raw(('[' x 65) . (']' x 65), 'application/json')), 'json', 200, 'JSON vnoreny 65 urovni: chyba json');

    $x = $H->get("$A/empty", json => 1);
    is_deeply([$x->{'ok'}, $x->{'status'}, $x->{'data'}, $x->{'content'}], [1, 204, undef, ''], 'json => 1 a odpoved 204 bez tela: ok, data undef');
    $x = $H->postJson(raw('', 'application/json'), {});
    is_deeply([$x->{'ok'}, $x->{'data'}], [1, undef], 'cekany JSON a prazdne telo: ok, data undef');
    is_deeply([@{$H->get(raw(" \r\n", 'application/json'))}{qw(ok data)}], [1, undef], '... stejne telo jen z bilych znaku');

    is($H->get(raw('"jen text"', 'application/json'))->{'data'}, 'jen text', 'JSON s retezcem na nejvyssi urovni');
    is($H->get(raw('17', 'application/json'))->{'data'},         17,         'JSON s cislem na nejvyssi urovni');
    is($H->get(raw('true', 'application/json'))->{'data'},       1,          'JSON true na nejvyssi urovni = 1');
    $x = $H->get(raw('null', 'application/json'));
    is_deeply([$x->{'ok'}, $x->{'data'}], [1, undef], 'JSON null na nejvyssi urovni: ok, data undef');
}

# =====================================================================================================
# D. chyby: kod odpovedi, cas, velikost, spojeni
# =====================================================================================================
{
    my $r = $H->get(raw('{"chyba":"' . $CZ . '"}', 'application/json', status => 404));
    fails($r, 'http', 404, 'odpoved 404: chyba http');
    is($r->{'reason'}, 'Not Found', '... reason');
    is_deeply($r->{'data'}, {chyba => $CZ}, '... telo chybove odpovedi v JSON je v data');
    like($r->{'content'}, qr/\A\{"chyba"/, '... a v content');
    fails($H->get(raw('chyba serveru', 'text/plain', status => 500)), 'http', 500, 'odpoved 500: chyba http');
    $r = $H->postJson(raw('{"a":', 'application/json', status => 422), {});
    fails($r, 'http', 422, 'odpoved 422 s neplatnym JSON: chyba zustava http');
    is_deeply([$r->{'data'}, $r->{'content'}], [undef, '{"a":'], '... data undef, content zustava');
    fails($H->get(raw('', undef, status => 401)),                        'http', 401, 'odpoved 401');
    fails($H->get(raw('', undef, status => 302)),                        'http', 302, 'presmerovani bez hlavicky Location: chyba http');
    fails($H->get("$A/redirect?code=300&to=" . enc('/echo')),            'http', 300, 'kod 300 se nesleduje ani s hlavickou Location');
    fails($H->get("$A/neexistuje"),                                      'http', 404, 'neznama cesta: 404');

    $r = $H->get(raw('x', 'text/plain', h => 'X-Odpoved: ano'));
    is($r->{'headers'}->{'x-odpoved'}, 'ano', 'hlavicka odpovedi pod nazvem malymi pismeny');
    is_deeply($H->get("$A/cookies")->{'headers'}->{'set-cookie'}, ['a=1', 'b=2'], 'opakovana hlavicka odpovedi je pole hodnot');

    # --- cas -------------------------------------------------------------------------------------------
    my $from = loglen();
    my ($t, $sec) = timed(sub { $H->get("$A/sleep?sec=6", timeout => 1) });
    fails($t, 'timeout', 0, 'server neodpovida: chyba timeout');
    ok(($sec >= 0.9 and $sec < 4), 'timeout 1 s: volani skoncilo po zhruba sekunde') or diag("trvalo $sec s");
    like(logtail($from), qr/\[W\][^\n]*Http: GET \Q$A\E\/sleep status:0 bytes:0 time:[0-9.]+s error:timeout/, '... zaznam [W] s druhem chyby');
    {
        local $C->{'http_client'}->{'timeout'} = 1;
        ($t, $sec) = timed(sub { $H->get("$A/sleep?sec=6") });
        fails($t, 'timeout', 0, 'timeout z konfigurace');
        ok($sec < 4, '... take po zhruba sekunde') or diag("trvalo $sec s");
    }
    ($t, $sec) = timed(sub { $H->get("$A/drip", timeout => 1) });
    fails($t, 'timeout', 0, 'server posila telo po bajtech: chyba timeout (cas je rozpocet celeho volani, ne jednoho cteni)');
    ok($sec < 4, '... po zhruba sekunde') or diag("trvalo $sec s");
    ($t, $sec) = timed(sub { $H->get("$A/drip?status=500", timeout => 1) });
    fails($t, 'timeout', 0, 'chybova odpoved posilana po bajtech: take timeout');
    ok($sec < 4, '... po zhruba sekunde') or diag("trvalo $sec s");
    ($t, $sec) = timed(sub { $H->get("$A/driphead", timeout => 1) });
    fails($t, 'timeout', 0, 'hlavicky odpovedi posilane po bajtech: timeout');
    ok($sec < 4, '... po zhruba sekunde') or diag("trvalo $sec s");
    ($t, $sec) = timed(sub { $H->get("$A/hop?n=6&sec=0.4", timeout => 1.3, max_redirect => 10) });
    fails($t, 'timeout', 0, 'rozpocet casu plati pres presmerovani (kazdy krok kratsi nez timeout)');
    ok($sec < 4, '... a volani skoncilo vcas') or diag("trvalo $sec s");
    ($t, $sec) = timed(sub { $H->get("$A/sleep?sec=0.3", timeout => 5) });
    is($t->{'content'}, 'pozde', 'pomala odpoved v ramci casu projde');

    # --- velikost --------------------------------------------------------------------------------------
    is($H->get(raw('x' x 1000, 'text/plain'), max_size => 1000)->{'ok'}, 1, 'telo presne na limitu max_size projde');
    $r = $H->get(raw('x' x 1001, 'text/plain'), max_size => 1000);
    fails($r, 'too_large', 200, 'telo o bajt nad max_size: chyba too_large');
    is($r->{'content'}, '', '... content je prazdny (zadna cast odpovedi)');
    is($r->{'headers'}->{'content-type'}, 'text/plain', '... hlavicky odpovedi jsou k dispozici');
    fails($H->get(raw('x' x 5000, 'text/plain', status => 500), max_size => 1000), 'too_large', 0, 'velke telo chybove odpovedi: take too_large');
    {
        local $C->{'http_client'}->{'max_size'} = 10;
        fails($H->get(raw('x' x 11, 'text/plain')), 'too_large', 200, 'max_size z konfigurace');
        is($H->get(raw('x' x 11, 'text/plain'), max_size => 11)->{'ok'}, 1, '... volba volani ma prednost');
    }

    $r = $H->get("$A/untilclose?n=2000");
    is_deeply([$r->{'ok'}, length($r->{'content'})], [1, 2000], 'odpoved bez Content-Length ukoncena zavrenim spojeni se precte cela');
    fails($H->get("$A/untilclose?n=2000", max_size => 1999), 'too_large', 200, '... a max_size plati i pro ni');

    ($t, $sec) = timed(sub { $H->get("$A/big?n=50000000&tag=big", max_size => 1000) });
    fails($t, 'too_large', 200, 'odpoved s Content-Length 50 MB a limitem 1000 B: too_large');
    ok(wait_for(sub { -e "$TMP/sent.big" }, 15), '... server skoncil s odesilanim');
    cmp_ok(slurp("$TMP/sent.big"), '<', 25000000, '... cteni skoncilo driv, nez server telo odeslal');
    ($t, $sec) = timed(sub { $H->get("$A/stream?n=50000000&tag=stream", max_size => 100000) });
    fails($t, 'too_large', 200, 'odpoved 50 MB bez Content-Length (po castech) a limitem 100 kB: too_large');
    ok(wait_for(sub { -e "$TMP/sent.stream" }, 15), '... server skoncil s odesilanim');
    cmp_ok(slurp("$TMP/sent.stream"), '<', 25000000, '... cteni skoncilo behem prenosu, ne az po nem');
    ok($sec < 10, '... a volani skoncilo hned') or diag("trvalo $sec s");

    # --- spojeni ---------------------------------------------------------------------------------------
    my $closed = free_port();
    $from = loglen();
    $r    = $H->get("http://127.0.0.1:$closed/x");
    fails($r, 'connect', 0, 'na portu nikdo neposloucha: chyba connect');
    is_deeply([$r->{'reason'}, $r->{'content'}, $r->{'data'}, $r->{'headers'}, $r->{'url'}], ['', '', undef, {}, "http://127.0.0.1:$closed/x"], '... bez odpovedi: prazdny reason, content, headers');
    like(logtail($from), qr/\[W\][^\n]*Http: GET http:\/\/127\.0\.0\.1:$closed\/x status:0 bytes:0 time:[0-9.]+s error:connect \(Could not connect to '127\.0\.0\.1:$closed': Connection refused\)/, '... zaznam [W] s duvodem');
    my $nc = scalar(requests($PA));
    fails($H->get("$A/close"), 'connect', 0, 'server zavrel spojeni bez odpovedi: connect');
    cmp_ok(scalar(requests($PA)) - $nc, '<=', 2, '... GET se zopakuje nejvys jednou');
    $nc = scalar(requests($PA));
    fails($H->post("$A/close", content => 'x'), 'connect', 0, '... i u POST');
    is(scalar(requests($PA)) - $nc, 1, '... POST se neopakuje');
    fails($H->get("$A/garbage"),               'connect', 0, 'odpoved, ktera neni HTTP: connect');
    fails($H->get("$A/truncated"),             'connect', 0, 'telo kratsi nez Content-Length (neuplna odpoved): connect');
    is($H->get("$A/echo")->{'ok'}, 1, 'po chybach spojeni dalsi volani funguje');
}

# =====================================================================================================
# E. presmerovani
# =====================================================================================================
{
    my %case = (
        'http://jiny.example/x?y=1' => 'http://jiny.example/x?y=1',
        '//jiny.example/x'          => 'https://jiny.example/x',
        '/koren?q=1'                => 'https://api.example:8443/koren?q=1',
        'soubor'                    => 'https://api.example:8443/a/b/soubor',
        'soubor?q=1'                => 'https://api.example:8443/a/b/soubor?q=1',
        './soubor'                  => 'https://api.example:8443/a/b/soubor',
        '../soubor'                 => 'https://api.example:8443/a/soubor',
        '../../../soubor'           => 'https://api.example:8443/soubor',
        '..'                        => 'https://api.example:8443/a/',
        '.'                         => 'https://api.example:8443/a/b/',
        'x/./y/../z/'               => 'https://api.example:8443/a/b/x/z/',
        '?q=2'                      => 'https://api.example:8443/a/b/c?q=2',
        ''                          => 'https://api.example:8443/a/b/c?p=1',
        '#kotva'                    => 'https://api.example:8443/a/b/c?p=1',
        '/x#kotva'                  => 'https://api.example:8443/x',
        ' /mezery '                 => 'https://api.example:8443/mezery',
        'ftp://jiny.example/x'      => 'ftp://jiny.example/x',
    );
    my $base = $H->parseUrl('https://api.example:8443/a/b/c?p=1');
    is($H->absoluteUrl($base, $_), $case{$_}, "cil presmerovani '$_'") foreach (sort keys %case);

    my $r = $H->get("$A/hop?n=3");
    is_deeply([$r->{'ok'}, $r->{'status'}, $r->{'url'}], [1, 200, "$A/hop?n=0"], 'tri presmerovani: vysledek je posledni odpoved, url posledni adresa');
    is($r->{'data'}->{'query'}, 'n=0', '... z posledniho serveru');

    my $n = scalar(requests($PA));
    $r = $H->get("$A/hop?n=6");
    fails($r, 'redirects', 302, 'sest presmerovani pri limitu 5: chyba redirects');
    is($r->{'url'}, "$A/hop?n=1", '... url je adresa, ktera poslala presmerovani nad limit');
    is($r->{'headers'}->{'location'}, '/hop?n=0', '... hlavicky jsou z teto odpovedi');
    is(scalar(requests($PA)) - $n, 6, '... sedmy request uz neodesel');
    is($H->get("$A/hop?n=6", max_redirect => 6)->{'ok'}, 1, 'max_redirect => 6 tataz adresa projde');
    $n = scalar(requests($PA));
    $r = $H->get("$A/hop?n=1", max_redirect => 0);
    fails($r, 'redirects', 302, 'max_redirect => 0: presmerovani se nesleduje');
    is_deeply([scalar(requests($PA)) - $n, $r->{'headers'}->{'location'}], [1, '/hop?n=0'], '... jediny request, cil je v hlavicce location');
    {
        local $C->{'http_client'}->{'max_redirect'} = 1;
        fails($H->get("$A/hop?n=2"), 'redirects', 302, 'max_redirect z konfigurace');
    }

    # metoda a telo
    foreach my $code (301, 302, 303) {
        $r = $H->post("$A/redirect?code=$code&to=" . enc('/echo?po=1'), form => {a => 1}, headers => {'X-Api-Key' => 'k1'});
        is_deeply([$r->{'ok'}, $r->{'data'}->{'method'}, $r->{'data'}->{'length'}, $r->{'data'}->{'query'}], [1, 'GET', 0, 'po=1'], "POST a presmerovani $code: dal metodou GET bez tela");
        ok(!exists($r->{'data'}->{'headers'}->{'content-type'}), '... bez Content-Type');
        is($r->{'data'}->{'headers'}->{'x-api-key'}, 'k1', '... na tyz server s hlavickami volajiciho');
    }
    $r = $H->request('DELETE', "$A/redirect?code=303&to=" . enc('/echo'));
    is($r->{'data'}->{'method'}, 'GET', 'DELETE a presmerovani 303: dal metodou GET');
    $H->request('HEAD', "$A/redirect?code=302&to=" . enc('/echo'));
    is((requests($PA))[-1]->{'method'}, 'HEAD', 'HEAD a presmerovani 302: metoda zustava HEAD');
    foreach my $code (307, 308) {
        $r = $H->postJson("$A/redirect?code=$code&to=" . enc('/echo'), {a => $CZ});
        is_deeply([$r->{'data'}->{'method'}, hexbody($r), $r->{'data'}->{'headers'}->{'content-type'}], ['POST', '{"a":"' . $CZ . '"}', 'application/json'], "POST a presmerovani $code: stejna metoda, telo i Content-Type");
    }
    $r = $H->request('PUT', "$A/redirect?code=308&to=" . enc('/echo'), content => 'obsah', type => 'text/plain');
    is_deeply([$r->{'data'}->{'method'}, hexbody($r)], ['PUT', 'obsah'], 'PUT a presmerovani 308: stejna metoda i telo');

    # relativni cile na skutecnem serveru
    is($H->get("$A/redirect?to=" . enc('echo?z=1'))->{'url'},      "$A/echo?z=1",       'relativni cil: soubor vedle');
    is($H->get("$A/a/b/redirect?to=" . enc('../echo'))->{'url'},   "$A/a/echo",         'relativni cil: o adresar vys');
    is($H->get("$A/redirect?to=" . enc("//127.0.0.1:$PB/echo"))->{'url'}, "$B/echo",    'cil bez schematu: jiny server, stejne schema');
    is($H->get("$A/redirect?to=" . enc('?q=2'))->{'url'},          "$A/redirect?q=2",   'cil jen s query stringem: stejna cesta');
    is($H->get("$A/redirect?to=" . enc("$A/echo#kotva"))->{'url'}, "$A/echo",           'cil s casti za #');

    # jiny server: hlavicky volajiciho a telo neodejdou
    my %secret = (headers => {'Cookie' => 'sid=tajne', 'X-Api-Key' => 'tajny-klic', 'Accept' => 'application/json', 'Accept-Language' => 'cs', 'User-Agent' => 'Web/1'}, bearer => 'tajny-token');
    $r = $H->get("$A/redirect?to=" . enc("$B/echo"), %secret);
    is($r->{'data'}->{'port'}, $PB, 'presmerovani na jiny port: odpovedel druhy server');
    is_deeply([sort keys %{$r->{'data'}->{'headers'}}], [qw(accept accept-language host user-agent)], '... dostal jen Host, Accept, Accept-Language a User-Agent');
    is_deeply([@{$r->{'data'}->{'headers'}}{qw(accept accept-language user-agent)}], ['application/json', 'cs', 'Web/1'], '... s hodnotami volajiciho');
    $r = $H->get("$A/redirect?to=" . enc('/echo'), %secret);
    is_deeply([@{$r->{'data'}->{'headers'}}{qw(authorization cookie x-api-key)}], ['Bearer tajny-token', 'sid=tajne', 'tajny-klic'], 'presmerovani na tyz server: hlavicky volajiciho zustavaji');
    $r = $H->get("$A/redirect?to=" . enc("http://localhost:$PA/echo"), %secret, basic => undef);
    is_deeply([sort keys %{$r->{'data'}->{'headers'}}], [qw(accept accept-language host user-agent)], 'presmerovani na jine jmeno tehoz serveru (127.0.0.1 -> localhost): hlavicky neodejdou');
    $r = $H->get("$A/redirect?to=" . enc("$B/echo"), basic => ['uzivatel', 'tajne-heslo']);
    ok(!exists($r->{'data'}->{'headers'}->{'authorization'}), 'presmerovani na jiny server: Authorization z volby basic neodejde');
    $r = $H->get("$A/redirect?to=" . enc("$B/redirect?to=" . enc("$A/echo")), %secret);
    is_deeply([$r->{'data'}->{'port'}, exists($r->{'data'}->{'headers'}->{'authorization'}) ? 1 : 0], [$PA, 0], 'presmerovani jinam a zpet: hlavicky se nevraci');

    $r = $H->postJson("$A/redirect?code=307&to=" . enc("$B/echo"), {tajemstvi => 'tajne-telo'}, bearer => 'tajny-token');
    is_deeply([$r->{'data'}->{'port'}, $r->{'data'}->{'method'}, $r->{'data'}->{'length'}], [$PB, 'POST', 0], 'presmerovani 307 na jiny server: metoda zustava, telo neodejde');
    ok(!exists($r->{'data'}->{'headers'}->{'content-type'}) && !exists($r->{'data'}->{'headers'}->{'authorization'}), '... ani Content-Type a Authorization');
    unlike(join("\n", map { pack('H*', $_->{'body_hex'}) . $J->encode($_->{'headers'}) } requests($PB)), qr/tajn/, 'druhy server nedostal zadny tajny udaj v hlavicce ani v tele');

    # neplatny cil
    my $nb = scalar(requests($PB));
    foreach my $to ('ftp://127.0.0.1/x', 'file:///etc/passwd', 'javascript:alert(1)', "http://uzivatel:heslo\@127.0.0.1:$PB/echo", "http://127.0.0.1:$PB/echo s mezerou", 'http://', "http://127.0.0.1:99999/") {
        $r = $H->get("$A/redirect?to=" . enc($to));
        fails($r, 'bad_url', 302, "presmerovani na neplatnou adresu '$to': chyba bad_url");
        is($r->{'url'}, "$A/redirect?to=" . enc($to), '... url je adresa, ktera presmerovani poslala');
    }
    is(scalar(requests($PB)), $nb, 'neplatny cil presmerovani: zadny request na cilovy server');
}

# =====================================================================================================
# F. neplatne adresy a hlavicky
# =====================================================================================================
{
    my $c0   = connections($PA);
    my $n0   = scalar(requests($PA));
    my $from = loglen();
    my @bad  = (
        ['file:///etc/passwd',                         'scheme'],
        ['ftp://127.0.0.1/soubor',                     'scheme'],
        ['gopher://127.0.0.1:70/',                     'scheme'],
        ['javascript:alert(1)',                        'scheme'],
        ['data:text/plain,x',                          'scheme'],
        ["//127.0.0.1:$PA/echo",                       'scheme'],
        ["127.0.0.1:$PA/echo",                         'scheme'],
        ["httpx://127.0.0.1:$PA/echo",                 'scheme'],
        ['',                                           'empty'],
        [undef,                                        'empty'],
        [["$A/echo"],                                  'empty'],
        ['http://',                                    'host'],
        ['http:///echo',                               'host'],
        ["http://uzivatel:TajneHesloVAdrese\@127.0.0.1:$PA/echo", 'userinfo'],
        ["http://uzivatel\@127.0.0.1:$PA/echo",        'userinfo'],
        ["http://jiny.example\\\@127.0.0.1:$PA/echo",  'userinfo'],
        ["http://127.0.0.1:$PA\\.jiny.example/echo",   'host'],
        ["$A/echo s mezerou",                          'chars'],
        [" $A/echo",                                   'chars'],
        ["$A/echo\r\nX-Injected: 1",                   'chars'],
        ["$A/echo\nX-Injected: 1",                     'chars'],
        ["$A/echo\tx",                                 'chars'],
        ["$A/echo\x00",                                'chars'],
        ["$A/echo\x7f",                                'chars'],
        ["http://127.0.0.1\r\nX-Injected: 1:$PA/echo", 'chars'],
        ['http://127.0.0.1:99999/echo',                'port'],
        ['http://127.0.0.1:0/echo',                    'port'],
        ["http://127.0.0.1:$PA:80/echo",               'host'],
        ['http://127.0.0.1:port/echo',                 'host'],
        ['http://[::1/echo',                           'host'],
        ['http://[zz::1]/echo',                        'host'],
        ['http://[1:2:3]/echo',                        'host'],
        ['http://a..b/echo',                           'host'],
        ['http://-a.example/echo',                     'host'],
        ['http://a,b/echo',                            'host'],
        ["http://p\xc5\x99\xc3\xadklad.example/echo",  'host'],
    );
    foreach my $case (@bad) {
        my ($url, $why) = @{$case};
        my $label = (defined($url) ? (ref($url) ? 'odkaz na pole' : "'$url'") : 'undef');
        $label =~ s/([\x00-\x1f\x7f-\xff])/sprintf('\\x%02x', ord($1))/ge;
        my $r = $H->get($url);
        fails($r, 'bad_url', 0, "neplatna adresa $label: chyba bad_url");
        is(($H->parseUrl($url))[1], $why, "... duvod $why");
    }
    is($H->post('ftp://127.0.0.1/x', form => {a => 1})->{'error'}, 'bad_url', 'neplatna adresa u POST');
    is(connections($PA), $c0, 'neplatna adresa: zadne spojeni se nenavazalo');
    my $log = logtail($from);
    like($log, qr/\[W\][^\n]*Http: GET \(neplatna adresa\) status:0 bytes:0 time:[0-9.]+s error:bad_url \(userinfo\)/, 'neplatna adresa je v logu jako [W] s duvodem, bez adresy');
    unlike($log, qr/TajneHesloVAdrese|uzivatel|X-Injected|passwd/, '... jmeno, heslo ani zbytek neplatne adresy v logu nejsou');

    # hodnoty hlavicek
    my @headers = (
        ['konec radku CRLF',     {headers => {'X-Test' => "a\r\nX-Injected: 1"}}],
        ['konec radku LF',       {headers => {'X-Test' => "a\nX-Injected: 1"}}],
        ['znak CR',              {headers => {'X-Test' => "a\rb"}}],
        ['nulovy bajt',          {headers => {'X-Test' => "a\x00b"}}],
        ['bajty nad 126',        {headers => {'X-Test' => $CZ}}],
        ['retezec znaku Perlu',  {headers => {'X-Test' => $CZ_CHARS}}],
        ['undef',                {headers => {'X-Test' => undef}}],
        ['odkaz',                {headers => {'X-Test' => ['a']}}],
        ['bearer s koncem radku', {bearer => "token\r\nX-Injected: 1"}],
        ['bearer s mezerou',     {bearer => 'dve casti'}],
        ['prazdny bearer',       {bearer => ''}],
        ['type s koncem radku',  {content => 'x', type => "text/plain\r\nX-Injected: 1"}],
    );
    foreach my $case (@headers) {
        my $method = (exists($case->[1]->{'content'}) ? 'POST' : 'GET');
        my $r      = $H->request($method, "$A/echo", %{$case->[1]});
        fails($r, 'bad_header', 0, "hodnota hlavicky - $case->[0]: chyba bad_header");
    }
    is($H->get("$A/echo", headers => {'X-Test' => "a\r\nX-Injected: 1"})->{'url'}, "$A/echo", 'bad_header: url je volana adresa');
    like(logtail($from), qr/\[W\][^\n]*Http: GET \Q$A\E\/echo status:0 bytes:0 time:[0-9.]+s error:bad_header \(hlavicka X-Test\)/, 'bad_header je v logu jako [W] s nazvem hlavicky, bez hodnoty');
    is(connections($PA), $c0, 'neplatna hodnota hlavicky: zadne spojeni se nenavazalo');
    is(scalar(requests($PA)), $n0, '... a server nedostal zadny request');
    unlike(slurp("$TMP/requests.log"), qr/x-injected/i, 'zadny request za cely test neprinesl podvrzenou hlavicku');
}

# =====================================================================================================
# G. public_only (ochrana proti SSRF)
# =====================================================================================================
{
    my @class = (
        ['8.8.8.8',                 'public'],
        ['1.1.1.1',                 'public'],
        ['93.184.216.34',           'public'],
        ['172.15.255.255',          'public'],
        ['172.32.0.1',              'public'],
        ['100.63.255.255',          'public'],
        ['100.128.0.1',             'public'],
        ['169.253.1.1',             'public'],
        ['192.167.1.1',             'public'],
        ['223.255.255.255',         'public'],
        ['127.0.0.1',               'loopback'],
        ['127.255.255.254',         'loopback'],
        ['10.0.0.1',                'private'],
        ['10.255.255.255',          'private'],
        ['172.16.0.1',              'private'],
        ['172.31.255.255',          'private'],
        ['192.168.0.1',             'private'],
        ['192.168.255.255',         'private'],
        ['169.254.169.254',         'link_local'],
        ['169.254.0.1',             'link_local'],
        ['100.64.0.1',              'cgnat'],
        ['100.127.255.255',         'cgnat'],
        ['0.0.0.0',                 'unspecified'],
        ['0.1.2.3',                 'unspecified'],
        ['224.0.0.1',               'multicast'],
        ['239.255.255.255',         'multicast'],
        ['240.0.0.1',               'reserved'],
        ['255.255.255.255',         'reserved'],
        ['192.0.2.1',               'reserved'],
        ['198.51.100.7',            'reserved'],
        ['203.0.113.7',             'reserved'],
        ['198.18.0.1',              'reserved'],
        ['192.0.0.1',               'reserved'],
        ['2001:4860:4860::8888',    'public'],
        ['2a00:1450:4014:80a::200e', 'public'],
        ['::1',                     'loopback'],
        ['0:0:0:0:0:0:0:1',         'loopback'],
        ['::',                      'unspecified'],
        ['fe80::1',                 'link_local'],
        ['febf::1',                 'link_local'],
        ['fc00::1',                 'unique_local'],
        ['fd00:ec2::254',           'unique_local'],
        ['ff02::1',                 'multicast'],
        ['::ffff:127.0.0.1',        'loopback'],
        ['::ffff:7f00:1',           'loopback'],
        ['::FFFF:10.0.0.1',         'private'],
        ['::ffff:169.254.169.254',  'link_local'],
        ['::ffff:8.8.8.8',          'public'],
        ['64:ff9b::7f00:1',         'loopback'],
        ['64:ff9b::a00:1',          'private'],
        ['64:ff9b::808:808',        'public'],
        ['2002:7f00:1::1',          'loopback'],
        ['2002:c0a8:101::1',        'private'],
        ['2002:808:808::1',         'public'],
        ['::127.0.0.1',             'reserved'],
        ['fec0::1',                 'reserved'],
        ['2001:db8::1',             'reserved'],
        ['2001::1',                 'reserved'],
        ['100::1',                  'reserved'],
        ['[::1]',                   'loopback'],
        ['[2001:4860:4860::8888]',  'public'],
        ['',                        'invalid'],
        ['localhost',               'invalid'],
        ['1.2.3',                   'invalid'],
        ['256.1.1.1',               'invalid'],
        ['1.2.3.4.5',               'invalid'],
        ['12345::1',                'invalid'],
        ['::1%lo',                  'invalid'],
        ["127.0.0.1\n",             'invalid'],
    );
    is($H->addressClass($_->[0]), $_->[1], "addressClass('" . join('\n', split(/\n/, $_->[0], -1)) . "') = $_->[1]") foreach (@class);
    is($H->addressClass(undef),   'invalid', 'addressClass(undef) = invalid');
    is($H->addressClass(['::1']), 'invalid', 'addressClass(odkaz) = invalid');

    is($H->get("$A/echo")->{'ok'}, 1, 'bez public_only je mistni server dostupny');

    # pocet pozadavku, ktere sluzba predala HTTP::Tiny (jedno volani exchange = jeden pokus o spojeni)
    my $sent     = 0;
    my $exchange = \&Services::Http::Http::exchange;
    no warnings qw(redefine once);
    local *Services::Http::Http::exchange = sub { $sent++; return $exchange->(@_); };
    use warnings qw(redefine once);

    my $c0   = connections($PA);
    my $n0   = scalar(requests($PA));
    my @deny = (
        ["http://127.0.0.1:$PA/echo",                'loopback'],
        ["http://localhost:$PA/echo",                'localhost'],
        ["http://LOCALHOST:$PA/echo",                'localhost'],
        ["http://localhost.:$PA/echo",               'localhost'],
        ["http://cokoli.localhost:$PA/echo",         'localhost'],
        ["http://[::1]:$PA/echo",                    'loopback'],
        ["http://[::ffff:127.0.0.1]:$PA/echo",       'loopback'],
        ["http://[::ffff:7f00:1]:$PA/echo",          'loopback'],
        ["http://[0:0:0:0:0:ffff:7f00:1]:$PA/echo",  'loopback'],
        ["http://2130706433:$PA/echo",               'loopback'],
        ["http://127.1:$PA/echo",                    'loopback'],
        ["http://0x7f.0.0.1:$PA/echo",               'loopback'],
        ["http://0177.0.0.1:$PA/echo",               'loopback'],
        ["http://0:$PA/echo",                        'unspecified'],
        ["http://0.0.0.0:$PA/echo",                  'unspecified'],
        ['http://10.0.0.1/',                         'private'],
        ['http://172.16.5.5/',                       'private'],
        ['http://192.168.1.1/admin',                 'private'],
        ['http://169.254.169.254/latest/meta-data/', 'link_local'],
        ['http://100.64.0.1/',                       'cgnat'],
        ['http://224.0.0.1/',                        'multicast'],
        ['http://[fe80::1]/',                        'link_local'],
        ['http://[fd00:ec2::254]/latest/meta-data/', 'unique_local'],
        ['http://[64:ff9b::a00:1]/',                 'private'],
        ['https://192.168.1.1/',                     'private'],
    );
    my $from = loglen();
    foreach my $case (@deny) {
        my $before = $sent;
        my $r      = $H->get($case->[0], public_only => 1, timeout => 2);
        fails($r, 'denied', 0, "public_only odmitne $case->[0]");
        is(($H->publicAddresses($H->parseUrl($case->[0])->{'host'}))[0], $case->[1], "... duvod $case->[1]");
        is($sent, $before, '... bez pokusu o spojeni');
    }
    is(connections($PA), $c0, 'public_only: na mistni server se nenavazalo zadne spojeni');
    like(logtail($from), qr/\[W\][^\n]*Http: GET http:\/\/169\.254\.169\.254\/latest\/meta-data\/ status:0 bytes:0 time:[0-9.]+s error:denied \(link_local\)/, 'odmitnuti je v logu jako [W] s druhem adresy');
    fails($H->postJson("http://127.0.0.1:$PA/echo", {a => 1}, public_only => 1), 'denied', 0, 'public_only plati i pro POST');
    {
        local $C->{'http_client'}->{'public_only'} = 1;
        fails($H->get("$A/echo"), 'denied', 0, 'public_only z konfigurace plati pro vsechna volani');
        is($H->get("$A/echo", public_only => 0)->{'ok'}, 1, '... volani ho umi vypnout volbou public_only => 0');
    }
    is(scalar(requests($PA)), $n0 + 1, '... a server dostal jen to povolene');

    # dal je 127.0.0.1 "verejna" adresa, aby slo vyzkouset povolenou cestu bez pristupu na Internet;
    # jmena preklada podstrceny resolver
    my $class = \&Services::Http::Http::addressClass;
    my %dns   = ();
    my @asked = ();
    no warnings qw(redefine once);
    local *Services::Http::Http::addressClass = sub { my ($s, $ip) = @_; return ((defined($ip) and !ref($ip) and $ip =~ /\A127\.0\.0\.[12]\z/) ? 'public' : $class->($s, $ip)); };
    local *Services::Http::Http::resolve      = sub { my ($s, $host) = @_; push(@asked, $host); return @{$dns{$host} || []}; };
    use warnings qw(redefine once);

    my $r = $H->get("$A/echo", public_only => 1);
    is($r->{'ok'}, 1, 'public_only: verejna adresa zadana cislem projde');
    is_deeply(\@asked, [], '... a nepreklada se');

    %dns = ('api.test' => ['127.0.0.1']);
    $r   = $H->get("http://api.test:$PA/echo?x=1", public_only => 1);
    is($r->{'ok'}, 1, 'public_only: jmeno s verejnou adresou projde');
    is($r->{'data'}->{'headers'}->{'host'}, "api.test:$PA", '... server dostal v hlavicce Host jmeno z adresy');
    is($r->{'url'}, "http://api.test:$PA/echo?x=1", '... url ve vysledku je se jmenem');
    is_deeply(\@asked, ['api.test'], '... jmeno se prelozilo jednou a spojeni slo na overenou adresu (jmeno jinak prelozit nejde)');

    @asked = ();
    %dns   = ('vice.test' => ['127.0.0.2', '127.0.0.1']);
    $r     = $H->post("http://vice.test:$PA/echo", form => {a => 1}, public_only => 1);
    is_deeply([$r->{'ok'}, $r->{'data'}->{'method'}, hexbody($r)], [1, 'POST', 'a=1'], 'public_only: prvni adresa spojeni neprijme, pouzije se dalsi (i u POST)');

    %dns = ('smes.test' => ['93.184.216.34', '10.0.0.5']);
    my $before = $sent;
    my $x      = $H->get('http://smes.test/', public_only => 1);
    fails($x, 'denied', 0, 'public_only: jmeno s verejnou i privatni adresou se odmitne cele');
    is($sent, $before, '... bez pokusu o spojeni na verejnou adresu');
    %dns = ('vnitrni.test' => ['192.168.5.5']);
    fails($H->get('http://vnitrni.test/', public_only => 1), 'denied', 0, 'public_only: jmeno, ktere vede na privatni adresu');
    %dns = ('metadata.test' => ['169.254.169.254']);
    fails($H->get('http://metadata.test/latest/', public_only => 1), 'denied', 0, 'public_only: jmeno, ktere vede na adresu metadat cloudu');
    %dns = ('v6.test' => ['::ffff:10.0.0.1']);
    fails($H->get('http://v6.test/', public_only => 1), 'denied', 0, 'public_only: jmeno, ktere vede na IPv4 vlozenou v IPv6');
    %dns = ();
    $from = loglen();
    fails($H->get('http://neexistuje.test/', public_only => 1), 'connect', 0, 'public_only: jmeno, ktere nejde prelozit, je chyba connect');
    like(logtail($from), qr/error:connect \(unresolved\)/, '... s duvodem v logu');

    # presmerovani: kazdy cil se overuje znovu
    my $nb = scalar(requests($PB));
    foreach my $to ('http://10.0.0.1/tajne', 'http://169.254.169.254/latest/meta-data/', "http://localhost:$PB/echo", 'http://[::1]/', "http://[::ffff:10.0.0.1]:$PB/echo", "http://0.0.0.0:$PB/echo", '//192.168.1.1/x') {
        $before = $sent;
        $x      = $H->get("$A/redirect?to=" . enc($to), public_only => 1, timeout => 2);
        fails($x, 'denied', 302, "public_only: presmerovani na $to se odmitne");
        is($x->{'url'}, "$A/redirect?to=" . enc($to), '... url je adresa, ktera presmerovani poslala');
        is($sent, $before + 1, '... na cil presmerovani se spojeni nenavazuje');
    }
    %dns = ('vnitrni.test' => ['10.1.2.3']);
    fails($H->get("$A/redirect?to=" . enc('http://vnitrni.test/'), public_only => 1), 'denied', 302, 'public_only: presmerovani na jmeno s privatni adresou se odmitne');
    is(scalar(requests($PB)), $nb, '... druhy server nedostal zadny request');

    %dns = ('druhy.test' => ['127.0.0.1']);
    $r   = $H->get("$A/redirect?to=" . enc("http://druhy.test:$PB/echo"), public_only => 1, bearer => 'tajny-token');
    is_deeply([$r->{'ok'}, $r->{'data'}->{'port'}, $r->{'data'}->{'headers'}->{'host'}], [1, $PB, "druhy.test:$PB"], 'public_only: presmerovani na verejnou adresu projde');
    ok(!exists($r->{'data'}->{'headers'}->{'authorization'}), '... bez prihlasovacich udaju pro puvodni server');

    # bez public_only: server s verejnou adresou nesmi volani presmerovat na jiny server s neverejnou
    %dns = ('vnitrni.test' => ['10.1.2.3'], 'druhy.test' => ['127.0.0.1'], 'smes.test' => ['127.0.0.1', '192.168.5.5']);
    foreach my $to ('http://10.0.0.1/tajne', 'http://169.254.169.254/latest/meta-data/', "http://localhost:$PB/echo", 'http://vnitrni.test/', 'http://smes.test/') {
        $before = $sent;
        $x      = $H->get("$A/redirect?to=" . enc($to), timeout => 2);
        fails($x, 'denied', 302, "bez public_only: presmerovani z verejne adresy na $to se odmitne");
        is($sent, $before + 1, '... na cil presmerovani se spojeni nenavazuje');
    }
    $r = $H->get("$A/redirect?to=" . enc("http://druhy.test:$PB/echo"));
    is_deeply([$r->{'ok'}, $r->{'data'}->{'port'}], [1, $PB], 'bez public_only: presmerovani z verejne adresy na verejnou projde');
    $r = $H->get("$A/redirect?to=" . enc("/echo?x=1"));
    is($r->{'ok'}, 1, 'bez public_only: presmerovani v ramci tehoz serveru projde');
}
# mistni server (neverejna adresa) smi presmerovat na jiny mistni server
{
    my $r = $H->get("$A/redirect?to=" . enc("http://127.0.0.1:$PB/echo"));
    is_deeply([$r->{'ok'}, $r->{'data'}->{'port'}], [1, $PB], 'bez public_only: presmerovani mezi servery s neverejnou adresou projde');
}

# =====================================================================================================
# H. log
# =====================================================================================================
{
    my $from = loglen();
    my $r    = $H->get("$A/echo/cesta?api_key=TajnyKlic789&x=VQuery");
    my $log  = logtail($from);
    my @info = ($log =~ /^[^\n]*\[I\][^\n]*Http: [^\n]*$/mg);
    is(scalar(@info), 1, 'uspesne volani = jeden zaznam [I]');
    like($info[0], qr/Services::Http::Http:[0-9]+ :: Http: GET \Q$A\E\/echo\/cesta status:200 bytes:[1-9][0-9]* time:[0-9]+\.[0-9]{3}s$/, '... metoda, schema://server:port/cesta, kod, pocet bajtu a cas');
    like($info[0], qr/ bytes:@{[length($r->{'content'})]} /, '... pocet bajtu = delka tela odpovedi');
    unlike($log, qr/api_key|TajnyKlic789|VQuery|\?/, '... bez query stringu');
    unlike($log, qr/\[[WE]\][^\n]*Http:/, '... bez varovani a chyb');

    # tajne udaje: prihlaseni, hlavicky, query, telo requestu i odpovedi, adresa presmerovani
    $from = loglen();
    my @secret = qw(TajneHeslo123 TajnyToken456 TajnyKlic789 TajnaHlavicka321 TajneTelo654 TajnaOdpoved987 TajnyParametr111 TajnaCesta222);
    $H->get("$A/echo?api_key=TajnyKlic789", basic => ['uzivatel', 'TajneHeslo123'], headers => {'X-Api-Key' => 'TajnaHlavicka321', 'Cookie' => 'sid=TajnaHlavicka321'});
    $H->postJson("$A/echo?token=TajnyKlic789", {heslo => 'TajneTelo654'}, bearer => 'TajnyToken456');
    $H->post("$A/echo", form => {password => 'TajneTelo654'}, query => {klic => 'TajnyParametr111'});
    $H->post("$A/mirror", content => 'TajneTelo654 TajnaOdpoved987', type => 'text/plain');
    $H->get(raw('{"token":"TajnaOdpoved987"}', 'application/json'));
    $H->get(raw('{"token":"TajnaOdpoved987"', 'application/json'));
    $H->get(raw('TajnaOdpoved987', 'text/plain', status => 500, h => 'X-Tajne: TajnaOdpoved987'));
    $H->get(raw('TajnaOdpoved987' x 100, 'text/plain'), max_size => 100);
    $H->get("$A/redirect?to=" . enc("$B/echo?token=TajnyKlic789"), bearer => 'TajnyToken456');
    $H->get("$A/redirect?to=" . enc('ftp://uzivatel:TajneHeslo123@jiny.example/'));
    $H->get("$A/redirect?to=" . enc('http://10.0.0.1/?k=TajnyKlic789'), public_only => 1);
    $H->get("http://uzivatel:TajneHeslo123\@127.0.0.1:$PA/echo");
    $H->get("$A/echo", bearer => "TajnyToken456\r\nX: 1");
    $H->get("$A/echo", headers => {'X-Api-Key' => "TajnaHlavicka321\n"});
    $H->get("$A/sleep?sec=3&klic=TajnyKlic789", timeout => 0.2, bearer => 'TajnyToken456');
    $H->get("http://127.0.0.1:" . free_port() . "/x?klic=TajnyKlic789", basic => ['u', 'TajneHeslo123']);
    $H->get("$A/hook/TajnaCesta222/echo?x=1", log_path => 0);
    $H->get("$A/redirect?to=" . enc("$B/hook/TajnaCesta222/echo"), log_path => 0);
    $H->get("$A/hook/TajnaCesta222/neni", log_path => 0);
    $log = logtail($from);
    my @lines = ($log =~ /^[^\n]*Http: [^\n]*$/mg);
    cmp_ok(scalar(@lines), '>=', 19, 'kazde volani ma v logu zaznam');
    unlike($log, qr/\Q$_\E/, "v logu neni tajny udaj $_") foreach (@secret);
    unlike($log, qr/dXppdmF0ZWw6|Basic |Bearer |sid=|heslo|password/, 'v logu neni hlavicka Authorization ani Cookie, ani pole tela');
    unlike($log, qr/Http: [^\n]*\?/, 'v zadnem zaznamu neni query string');
    like($log, qr/\[I\][^\n]*Http: GET \Q$A\E\/\.\.\. status:200 /, 'log_path => 0: v logu je jen server, cesta ne');
    like($log, qr/\[I\][^\n]*Http: GET \Q$A\E\/\.\.\. status:200 bytes:[0-9]+ redirects:1 -> \Q$B\E\/\.\.\. time:/, '... ani cesta cile presmerovani');
    like($log, qr/\[W\][^\n]*Http: GET \Q$A\E\/\.\.\. status:404 [^\n]*error:http/, '... ani v zaznamu o chybe');

    # presmerovani a chyby
    $from = loglen();
    $H->get("$A/redirect?to=" . enc("$B/echo/cil?q=1"));
    $log = logtail($from);
    like($log, qr/\[I\][^\n]*Http: GET \Q$A\E\/redirect status:200 bytes:[0-9]+ redirects:1 -> \Q$B\E\/echo\/cil time:/, 'presmerovani: jeden zaznam [I] s poctem presmerovani a posledni adresou');
    like($log, qr/\[D\][^\n]*Http: presmerovani 302 -> GET \Q$B\E\/echo\/cil$/m, '... a zaznam [D] za kazde presmerovani');
    $from = loglen();
    $H->get(raw('nenalezeno', 'text/plain', status => 404));
    like(logtail($from), qr/\[W\][^\n]*Http: GET \Q$A\E\/raw status:404 bytes:10 time:[0-9.]+s error:http$/m, 'odpoved 404 je v logu jako [W] s druhem chyby http');
    $from = loglen();
    $H->get(raw('{"a":', 'application/json'));
    like(logtail($from), qr/\[W\][^\n]*status:200 bytes:5 time:[0-9.]+s error:json$/m, 'neplatny JSON je v logu jako [W] s druhem chyby json');
    $from = loglen();
    $H->get("$A/hop?n=2", max_redirect => 1);
    like(logtail($from), qr/\[W\][^\n]*Http: GET \Q$A\E\/hop status:302 bytes:0 redirects:1 -> \Q$A\E\/hop time:[0-9.]+s error:redirects \(limit 1\)/, 'prekroceny limit presmerovani je v logu jako [W]');
    $from = loglen();
    $H->get(raw('x' x 50, 'text/plain'), max_size => 10);
    like(logtail($from), qr/\[W\][^\n]*error:too_large \(limit 10 B\)/, 'prilis velka odpoved je v logu jako [W] s limitem');

    # mereni casu ($LOG->delay)
    {
        local $C->{'log'}->{'log_delay'} = 1;
        $from = loglen();
        $H->get("$A/echo/mereni?x=1");
        like(logtail($from), qr/\[d\][^\n]*Services::Http::Http:[0-9]+ :: http_request :: GET \Q$A\E\/echo\/mereni status:200 bytes:[0-9]+ \[ delay : [0-9.]+\/s \]/, 'se zapnutym log.log_delay je v logu mereni casu volani');
    }
    $from = loglen();
    $H->get("$A/echo");
    unlike(logtail($from), qr/\[d\]/, 'bez log.log_delay se mereni nepise');
    {
        $LOG->setLogLevel(1);
        $from = loglen();
        $H->get("$A/echo");
        $H->get(raw('', undef, status => 500));
        is(logtail($from), '', 'pri urovni logu 1 (jen chyby) se o volani nepise nic');
        $LOG->setLogLevel(4);
    }
}

# =====================================================================================================
# I. TLS
# =====================================================================================================
SKIP: {
    skip 'chybi IO::Socket::SSL nebo IO::Socket::SSL::Utils', 1 unless (eval { require IO::Socket::SSL; require IO::Socket::SSL::Utils; 1 });

    # vlastni autorita a dva certifikaty: pro 127.0.0.1 / localhost a pro jine jmeno
    my ($cacert, $cakey) = IO::Socket::SSL::Utils::CERT_create(CA => 1, subject => {commonName => 'PWE T43 CA'});
    my ($cert, $key) = IO::Socket::SSL::Utils::CERT_create(issuer => [$cacert, $cakey], subject => {commonName => 'localhost'}, subjectAltNames => [['DNS', 'localhost'], ['IP', '127.0.0.1']], purpose => 'server');
    my ($cert2, $key2) = IO::Socket::SSL::Utils::CERT_create(issuer => [$cacert, $cakey], subject => {commonName => 'jiny.example'}, subjectAltNames => [['DNS', 'jiny.example']], purpose => 'server');
    make_path("${WEB}conf");
    IO::Socket::SSL::Utils::PEM_cert2file($cacert, "${WEB}conf/ca.pem");
    IO::Socket::SSL::Utils::PEM_cert2file($cert,   "$TMP/server.pem");
    IO::Socket::SSL::Utils::PEM_key2file($key, "$TMP/server.key");
    IO::Socket::SSL::Utils::PEM_cert2file($cert2, "$TMP/server2.pem");
    IO::Socket::SSL::Utils::PEM_key2file($key2, "$TMP/server2.key");

    my $PT  = start_server(tls => ["$TMP/server.pem",  "$TMP/server.key"]);
    my $PT2 = start_server(tls => ["$TMP/server2.pem", "$TMP/server2.key"]);
    my $T   = "https://127.0.0.1:$PT";

    my $clients = scalar(keys %{$H->{'clients'}});
    my $from    = loglen();
    my $r       = $H->get("$T/echo");
    fails($r, 'tls', 0, 'certifikat nezname autority: chyba tls (overeni je ve vychozim stavu zapnute)');
    like(logtail($from), qr/\[W\][^\n]*Http: GET \Q$T\E\/echo status:0 bytes:0 time:[0-9.]+s error:tls \(SSL connection failed for 127\.0\.0\.1: /, '... zaznam [W] s duvodem');
    is(scalar(grep { $_->{'port'} == $PT } requests($PT)), 0, '... server zadny request nedostal');
    fails($H->postJson("$T/echo", {tajne => 1}), 'tls', 0, '... ani POST');
    is(scalar(keys %{$H->{'clients'}}), $clients, 'http a https se stejnym nastavenim TLS sdili jeden objekt HTTP::Tiny');
    dies_like(sub { $H->get("$T/echo", verify_ssl => 0) }, qr/\AHttp: neznama volba: verify_ssl/, 'overeni certifikatu nejde vypnout volbou volani');

    {
        local $C->{'http_client'}->{'ssl_ca_file'} = "${WEB}conf/ca.pem";
        $r = $H->get("$T/echo?x=1");
        is_deeply([$r->{'ok'}, $r->{'status'}, $r->{'data'}->{'method'}, $r->{'url'}], [1, 200, 'GET', "$T/echo?x=1"], 'ssl_ca_file s autoritou serveru: HTTPS projde s overenim');
        is($H->client()->{'verify_SSL'}, 1, '... overeni zustava zapnute');
        is(scalar(keys %{$H->{'clients'}}), $clients + 1, '... jine nastaveni TLS ma vlastni objekt HTTP::Tiny');
        is($H->get("https://localhost:$PT/echo")->{'ok'}, 1, '... i pod jmenem localhost z certifikatu');
        $r = $H->postJson("$T/mirror", {a => $CZ});
        is_deeply($r->{'data'}, {a => $CZ}, '... POST s JSON pres HTTPS tam a zpet');

        fails($H->get("https://127.0.0.1:$PT2/echo"), 'tls', 0, 'certifikat duveryhodne autority vystaveny na jine jmeno: chyba tls');

        # public_only: spojeni jde na overenou adresu, certifikat se overuje proti jmenu z adresy
        {
            my $class = \&Services::Http::Http::addressClass;
            my %dns   = ('jiny.example' => ['127.0.0.1'], 'cizi.example' => ['127.0.0.1']);
            no warnings qw(redefine once);
            local *Services::Http::Http::addressClass = sub { my ($s, $ip) = @_; return ((defined($ip) and !ref($ip) and $ip eq '127.0.0.1') ? 'public' : $class->($s, $ip)); };
            local *Services::Http::Http::resolve      = sub { my ($s, $host) = @_; return @{$dns{$host} || []}; };
            use warnings qw(redefine once);

            $r = $H->get("https://jiny.example:$PT2/echo", public_only => 1);
            is_deeply([$r->{'ok'}, $r->{'data'}->{'headers'}->{'host'}], [1, "jiny.example:$PT2"], 'public_only a HTTPS: spojeni na overenou adresu, certifikat souhlasi se jmenem');
            fails($H->get("https://cizi.example:$PT2/echo", public_only => 1), 'tls', 0, 'public_only a HTTPS: certifikat na jine jmeno nez v adrese je chyba tls');
        }

        fails($H->get("$T/redirect?to=" . enc("$A/echo")), 'denied', 302, 'presmerovani z https na http se odmitne');
        $r = $H->get("$A/redirect?to=" . enc("$T/echo"), bearer => 'tajny-token');
        is_deeply([$r->{'ok'}, $r->{'data'}->{'port'}], [1, $PT], 'presmerovani z http na https projde');
        ok(!exists($r->{'data'}->{'headers'}->{'authorization'}), '... jine schema = jiny server, prihlasovaci udaje neodejdou');

        local $C->{'http_client'}->{'ssl_ca_file'} = 'conf/ca.pem';
        is($H->get("$T/echo")->{'ok'}, 1, 'ssl_ca_file jako relativni cesta od adresare webu');
        local $C->{'http_client'}->{'ssl_ca_file'} = "$TMP/neni.pem";
        fails($H->get("$T/echo"), 'tls', 0, 'ssl_ca_file, ktery neexistuje: chyba tls (ne spojeni bez overeni)');
    }

    foreach my $off ('0', 'false') {
        local $C->{'http_client'}->{'verify_ssl'} = $off;
        my $H3 = Services::Http::Http->new($C, $LOG, $V, $E->{'DBI'}, $EN, $U, $W);
        $from = loglen();
        $r    = $H3->get("$T/echo");
        is($r->{'ok'}, 1, "verify_ssl => '$off' v konfiguraci: certifikat se neoveruje");
        is($H3->client()->{'verify_SSL'}, 0, '... HTTP::Tiny dostal verify_SSL => 0');
        $H3->get("https://127.0.0.1:$PT2/echo");
        my @warn = (logtail($from) =~ /\[W\][^\n]*Http: overovani certifikatu serveru je vypnute \(http_client\.verify_ssl\)/g);
        is(scalar(@warn), 1, '... a log na to jednou upozorni');
    }
    {
        local $C->{'http_client'}->{'verify_ssl'} = 0;
        is($H->get("$T/echo")->{'ok'}, 1, 'vypnute overeni: volani projde');
    }
    fails($H->get("$T/echo"), 'tls', 0, 'po navratu konfigurace se certifikat zase overuje (spojeni bez overeni se nepouzije znovu)');
    foreach my $on ('1', 'yes', '', 'ano') {
        local $C->{'http_client'}->{'verify_ssl'} = $on;
        fails($H->get("$T/echo"), 'tls', 0, "verify_ssl => '$on': overeni zustava zapnute");
    }
    {
        delete(local $C->{'http_client'}->{'verify_ssl'});
        fails($H->get("$T/echo"), 'tls', 0, 'bez klice verify_ssl: overeni zapnute');
    }
    {
        local $ENV{'PERL_HTTP_TINY_SSL_INSECURE_BY_DEFAULT'} = 1;
        my $H4 = Services::Http::Http->new($C, $LOG, $V, $E->{'DBI'}, $EN, $U, $W);
        fails($H4->get("$T/echo"), 'tls', 0, 'promenna PERL_HTTP_TINY_SSL_INSECURE_BY_DEFAULT overeni nevypne');
    }
}

# =====================================================================================================
# J. cely engine (pwe.fcgi jako jednorazove CGI)
# =====================================================================================================
{
    my $cgi = sub {
        my (%o) = @_;
        my ($out, $err) = run_cgi($WEB, core => $ROOT, loglevel => 3, %o);
        return {%{parse_response($out)}, raw => $out, log => $err};
    };

    my $x = $cgi->(query => 'page=out&func=call&url=' . enc("$A/echo?klic=TajnyKlic789"));
    is($x->{'status'}, 200, 'CGI: stranka se sluzbou Http z pwe.core_services') or diag($x->{'raw'} . $x->{'log'});
    is($x->{'body'}, 'ok=1 status=200 error= method=GET query=klic=TajnyKlic789', 'CGI: $HTTP->get z akce stranky');
    like($x->{'log'}, qr/\[I\][^\n]*Services::Http::Http:[0-9]+ :: Http: GET \Q$A\E\/echo status:200 bytes:[0-9]+ time:/, 'CGI: zaznam [I] v logu');
    unlike($x->{'log'}, qr/TajnyKlic789/, 'CGI: query string volane adresy v logu neni');
    unlike($x->{'log'}, qr/\[E\]/, 'CGI: bez chyby v logu') or diag($x->{'log'});

    # hlavicka Proxy requestu (HTTP_PROXY) ani proxy z prostredi procesu volani nepresmeruje
    $x = $cgi->(query => 'page=out&func=call&url=' . enc("$A/echo"), env => {HTTP_PROXY => 'http://127.0.0.1:9/', http_proxy => 'http://127.0.0.1:9/', all_proxy => 'http://127.0.0.1:9/'});
    like($x->{'body'}, qr/\Aok=1 status=200 /, 'CGI: hlavicka Proxy ani promenna http_proxy volani nezmeni');

    $x = $cgi->(query => 'page=out&func=call&public=1&url=' . enc("$A/echo"));
    like($x->{'body'}, qr/\Aok=0 status=0 error=denied /, 'CGI: adresa z parametru s public_only na mistni server nedosahne');
    like($x->{'log'}, qr/\[W\][^\n]*error:denied \(loopback\)/, 'CGI: odmitnuti je v logu jako [W]');
    $x = $cgi->(query => 'page=out&func=call&url=' . enc('file:///etc/passwd'));
    like($x->{'body'}, qr/\Aok=0 status=0 error=bad_url /, 'CGI: neplatna adresa z parametru neni vyjimka');
    is($x->{'status'}, 200, '... stranka dobehla');
}

done_testing();
