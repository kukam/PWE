#!/usr/bin/env perl
# Odeslani souboru a podminene requesty (verze 3.2.0): $WEB->sendFile, sendData, notModified.
#   A. pomocne funkce: etagValue, parseHttpDate, parseRange
#   B. sendData: hlavicky, nazev, typ, inline, cache, 304, Range, HEAD
#   C. sendFile: soubor po blocich, validatory, povolene adresare, symbolicke odkazy, X-Accel-Redirect
#   D. notModified a volby etag / last_modified metody printHttpHeader
#   E. cely engine (pwe.fcgi jako CGI): binarni telo, HEAD, Range, 404 pred prvnim vystupem
use strict;
use warnings;

use Test::More;
use FindBin;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use Digest::MD5 qw(md5_hex);
use lib "$FindBin::Bin/lib";
use lib "$FindBin::Bin/../tools/lib";
use PWE::TestEnv;
use PWE::TestWeb;

plan skip_all => 'chybi Template / CGI::Fast (spust v kontejneru: make test)' unless (eval { require Template; require CGI::Fast; require PWE::ToolEnv; 1 });
PWE::ToolEnv->import(qw(run_cgi parse_response));

my $ROOT = PWE::TestEnv::root();
my $TMP  = tempdir('pwe-t40-XXXXXX', TMPDIR => 1, CLEANUP => 1);

my $PAGE = <<'PAGE';
package Pages::fl::fl;

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

sub new {
    my ($class, $self, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI = $dbi; $LOG = $log; $CONF = $conf; $USER = $user;
    $WEB = $web; $VALIDATE = $validate; $ENTITIES = $entities;

    $self->{'func'}->{$_} = [] foreach (qw(default file data cond));

    bless $self, $class;
    return $self;
}

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
}

sub opts {
    my %o;
    foreach my $k (qw(name type inline cache)) {
        my $v = $USER->getParam($k, 0, undef);
        $o{$k} = $v if (defined($v));
    }
    return %o;
}

sub default { my $self = shift; $WEB->printHttpHeader('type' => 'plain'); print "FUNC default"; return; }

sub file { my $self = shift; return $WEB->sendFile($USER->getParam('f', 0, ''), opts()); }

sub data { my $self = shift; return $WEB->sendData("id;name\n1;Alice\n", name => 'export.csv', opts()); }

sub cond {
    my $self = shift;
    my %v = (etag => 'clanek-7-' . $USER->getParam('v', 0, '1'), last_modified => 1700000000, cache => 'private');
    return if ($WEB->notModified(%v));
    $WEB->printHttpHeader(%v, 'type' => 'plain');
    print "CONTENT";
    return;
}

1;
PAGE

my $WEB = PWE::TestWeb::create("$TMP/web", name => 'T40', conf => {pwe => {default_page => 'fl'}}, files => {'Pages/fl/fl.pm' => $PAGE, PWE::TestWeb::rb('fl')});

# soubory webu
my $MTIME = 1700000000;
my $BIG   = '%PDF-' . join('', map { chr(($_ * 7 + ($_ >> 8)) & 0xFF) } 0 .. 149_994);
my $UNAME = "zpr\xc3\xa1va \xc4\x8d. 1.txt";    # "zprava c. 1.txt" s diakritikou (bajty UTF-8)
PWE::TestWeb::put("${WEB}uploadfile/doc.pdf",     $BIG);
PWE::TestWeb::put("${WEB}uploadfile/$UNAME",      "text s diakritikou\n");
PWE::TestWeb::put("${WEB}uploadfile/empty.bin",   '');
PWE::TestWeb::put("${WEB}uploadfile/page.html",   '<script>alert(1)</script>');
PWE::TestWeb::put("${WEB}uploadfile/sub/in.txt",  'v podadresari');
PWE::TestWeb::put("${WEB}data/secret.txt",        'TAJNE-DATA');
PWE::TestWeb::put("$TMP/outside/far.txt",         'MIMO-WEB');
utime($MTIME, $MTIME, "${WEB}uploadfile/doc.pdf", "${WEB}uploadfile/empty.bin", "${WEB}uploadfile/$UNAME");
my $LINKS = (symlink('../conf/web.conf', "${WEB}uploadfile/out.txt") and symlink('doc.pdf', "${WEB}uploadfile/in.pdf")) ? 1 : 0;

is(length($BIG), 150_000, 'testovaci soubor ma 150 000 bajtu (vic nez dva bloky cteni)');

my $E = PWE::TestEnv->boot(app => $WEB, core => $ROOT, logout => 'ramdisk/engine.log', loglevel => 3, keep_ramdisk => 1);
my ($U, $C, $W) = @{$E}{qw(USER CONF WEB)};
my $LOGFILE = "${WEB}ramdisk/engine.log";

sub logtail { my $from = shift; return substr(PWE::TestWeb::slurp($LOGFILE), $from); }
sub loglen  { return length(PWE::TestWeb::slurp($LOGFILE)); }

# Jeden request: prostredi (hlavicky requestu) + kod, ktery tiskne odpoved.
sub req {
    my ($env, $code) = @_;
    PWE::TestEnv::request($E, page => 'fl', func => 'default', env => $env);
    my ($out, $ret) = PWE::TestEnv::capture($code);
    PWE::TestEnv::finish($E);
    return {%{parse_response($out)}, ret => $ret, out => $out};
}

# =====================================================================================================
# A. pomocne funkce
# =====================================================================================================
{
    is(Libs::Web::etagValue(undef), undef, 'etagValue: undef');
    is(Libs::Web::etagValue(''),    undef, 'etagValue: prazdny retezec');
    is(Libs::Web::etagValue(['a']), undef, 'etagValue: reference');
    is(Libs::Web::etagValue('abc-12'),   '"abc-12"',   'etagValue: retezec obali uvozovkami');
    is(Libs::Web::etagValue('"abc"'),    '"abc"',      'etagValue: hotovy validator necha');
    is(Libs::Web::etagValue('W/"abc"'),  'W/"abc"',    'etagValue: slaby validator necha');
    is(Libs::Web::etagValue('a b'),      '"' . md5_hex('a b') . '"',   'etagValue: retezec s mezerou nahradi md5');
    is(Libs::Web::etagValue('a"b'),      '"' . md5_hex('a"b') . '"',   'etagValue: retezec s uvozovkou nahradi md5');
    is(Libs::Web::etagValue("x\r\ny"),   '"' . md5_hex("x\r\ny") . '"', 'etagValue: ridici znaky nahradi md5');
    is(Libs::Web::etagValue("\xc4\x8d"), '"' . md5_hex("\xc4\x8d") . '"', 'etagValue: znaky mimo ASCII nahradi md5');

    is(Libs::Web::parseHttpDate('Wed, 09 Feb 1994 08:23:32 GMT'), 760782212, 'parseHttpDate: datum v GMT');
    is(Libs::Web::parseHttpDate(Libs::Web::httpDate($MTIME)), $MTIME, 'parseHttpDate: obraceny prevod httpDate');
    is(Libs::Web::parseHttpDate('  Wed, 09 feb 1994 08:23:32 GMT '), 760782212, 'parseHttpDate: mezery okolo a mala pismena mesice');
    foreach my $bad (undef, '', 'abc', 'Wed, 31 Feb 2024 10:00:00 GMT', 'Wednesday, 09-Feb-94 08:23:32 GMT', 'Wed, 09 Xxx 1994 08:23:32 GMT', 'Wed, 09 Feb 1994 08:23:32 CET', ['x']) {
        is(Libs::Web::parseHttpDate($bad), undef, 'parseHttpDate: neplatny tvar nebo datum -> undef');
    }

    is_deeply(Libs::Web::parseRange('bytes=0-99',   1000), [0, 99],    'parseRange: od-do');
    is_deeply(Libs::Web::parseRange('bytes=100-',   1000), [100, 999], 'parseRange: od do konce');
    is_deeply(Libs::Web::parseRange('bytes=-50',    1000), [950, 999], 'parseRange: poslednich N bajtu');
    is_deeply(Libs::Web::parseRange('bytes=0-5000', 1000), [0, 999],   'parseRange: konec za velikosti se orizne');
    is_deeply(Libs::Web::parseRange('bytes=-5000',  1000), [0, 999],   'parseRange: pripona delsi nez obsah = cely obsah');
    is_deeply(Libs::Web::parseRange(' bytes = 5 - 9 ', 1000), [5, 9],  'parseRange: mezery');
    is_deeply(Libs::Web::parseRange('bytes=999-999', 1000), [999, 999], 'parseRange: posledni bajt');
    is_deeply(Libs::Web::parseRange('bytes=1000-', 1000), [], 'parseRange: zacatek za koncem -> nesplnitelny');
    is_deeply(Libs::Web::parseRange('bytes=-0',    1000), [], 'parseRange: poslednich 0 bajtu -> nesplnitelny');
    is_deeply(Libs::Web::parseRange('bytes=0-',    0),    [], 'parseRange: prazdny obsah -> nesplnitelny');
    is_deeply(Libs::Web::parseRange('bytes=-5',    0),    [], 'parseRange: pripona prazdneho obsahu -> nesplnitelny');
    foreach my $bad ('bytes=5-2', 'bytes=0-1,5-6', 'items=0-5', 'bytes=-', 'bytes=a-b', 'bytes=1', '', undef, ['x'], 'bytes=' . ('9' x 30) . '-') {
        is(Libs::Web::parseRange($bad, 1000), undef, 'parseRange: spatny zapis, vice rozsahu nebo jina jednotka -> ignorovat');
    }
}

# =====================================================================================================
# B. sendData
# =====================================================================================================
{
    my $CSV  = "id;name\n1;Alice\n2;Bob\n";
    my $ETAG = '"' . md5_hex($CSV) . '"';

    my $x = req({}, sub { return $W->sendData($CSV, name => 'export.csv'); });
    ok(!defined($x->{'ret'}), 'sendData: vraci undef');
    is($x->{'status'}, 200, '... stav 200');
    is($x->{'body'},   $CSV, '... telo jsou data');
    is($x->{'headers'}->{'content-type'},        'text/csv; charset=UTF-8',          '... typ podle pripony nazvu');
    is($x->{'headers'}->{'content-disposition'}, 'attachment; filename=export.csv', '... priloha s nazvem');
    is($x->{'headers'}->{'content-length'},      length($CSV),                       '... Content-Length');
    is($x->{'headers'}->{'etag'},                $ETAG,                              '... ETag = md5 dat');
    is($x->{'headers'}->{'accept-ranges'},       'bytes',                            '... Accept-Ranges');
    is($x->{'headers'}->{'x-content-type-options'}, 'nosniff',                       '... X-Content-Type-Options');
    is($x->{'headers'}->{'cache-control'}, 'private, max-age=0, must-revalidate',    '... cache private');
    ok(!defined($x->{'headers'}->{'last-modified'}), '... bez Last-Modified (data nemaji cas zmeny)');
    like($x->{'out'}, qr/^Set-Cookie: PWE-T40=/m, '... se session cookie');
    is(scalar(() = $x->{'out'} =~ /^Content-Type:/mig), 1, '... Content-Type je v odpovedi jednou');
    is(scalar(() = $x->{'out'} =~ /^Content-Disposition:/mig), 1, '... Content-Disposition je v odpovedi jednou');
    ok($W->can('sendData') && $W->can('sendFile'), 'Libs::Web ma metody sendData a sendFile');

    $x = req({}, sub { return $W->sendData(\$CSV, name => 'export.csv'); });
    is($x->{'body'}, $CSV, 'sendData: odkaz na retezec');
    $x = req({}, sub { return $W->sendData($CSV); });
    is($x->{'headers'}->{'content-disposition'}, 'attachment; filename=download', 'sendData: bez nazvu "download"');
    is($x->{'headers'}->{'content-type'}, 'application/octet-stream', '... a typ application/octet-stream');
    $x = req({}, sub { return $W->sendData(undef, name => 'nic.txt'); });
    is($x->{'headers'}->{'content-length'}, 0, 'sendData: undef = prazdny soubor');
    is($x->{'body'}, '', '... bez tela');

    $x = req({}, sub { return $W->sendData('x', name => $UNAME); });
    like($x->{'headers'}->{'content-disposition'}, qr/\Aattachment; filename="zpr_va _\. 1\.txt"; filename\*=UTF-8''zpr%C3%A1va%20%C4%8D\.%201\.txt\z/, 'sendData: nazev s diakritikou a mezerou podle RFC 6266');
    $x = req({}, sub { return $W->sendData('x', name => "a\r\nSet-Cookie: zly=1"); });
    unlike($x->{'out'}, qr/^Set-Cookie: zly/m, 'sendData: novy radek v nazvu hlavicku nepodstrci');

    my $chars = "\x{17e}lu\x{165}";
    $x = req({}, sub { return $W->sendData($chars, name => 'a.txt'); });
    is($x->{'body'}, "\xc5\xbelu\xc5\xa5", 'sendData: retezec znaku se posle v UTF-8');
    is($x->{'headers'}->{'content-length'}, 6, '... Content-Length v bajtech');

    # typ
    $x = req({}, sub { return $W->sendData('x', name => 'a.bin', type => 'application/x-custom'); });
    is($x->{'headers'}->{'content-type'}, 'application/x-custom', 'sendData: volba type');
    $x = req({}, sub { return $W->sendData('x', name => 'a.csv', type => 'text/csv; charset=windows-1250'); });
    is($x->{'headers'}->{'content-type'}, 'text/csv; charset=windows-1250', 'sendData: typ s parametrem');
    foreach my $bad ("text/html\r\nX: 1", 'neni typ', '', ['x'], 'text/html; <script>') {
        $x = req({}, sub { return $W->sendData('x', name => 'a.pdf', type => $bad); });
        is($x->{'headers'}->{'content-type'}, 'application/pdf', 'sendData: neplatny typ = typ podle pripony');
    }
    $x = req({}, sub { return $W->sendData('x', name => 'FOTO.JPG'); });
    is($x->{'headers'}->{'content-type'}, 'image/jpeg', 'sendData: pripona velkymi pismeny');
    $x = req({}, sub { return $W->sendData('x', name => 'a.html'); });
    is($x->{'headers'}->{'content-type'}, 'application/octet-stream', 'sendData: html podle pripony je application/octet-stream');

    # inline jen pro bezpecne typy
    $x = req({}, sub { return $W->sendData('x', name => 'a.pdf', inline => 1); });
    is($x->{'headers'}->{'content-disposition'}, 'inline; filename=a.pdf', 'sendData: inline pro pdf');
    $x = req({}, sub { return $W->sendData('x', name => $UNAME, inline => 1); });
    like($x->{'headers'}->{'content-disposition'}, qr/\Ainline; filename="[^"]+"; filename\*=UTF-8''/, 'sendData: inline s nazvem s diakritikou');
    foreach my $t ('image/png', 'image/jpeg', 'text/plain; charset=UTF-8', 'video/mp4', 'audio/mpeg') {
        $x = req({}, sub { return $W->sendData('x', name => 'a', type => $t, inline => 1); });
        like($x->{'headers'}->{'content-disposition'}, qr/\Ainline;/, "sendData: inline pro $t");
    }
    foreach my $t ('text/html', 'image/svg+xml', 'application/xml', 'text/javascript', 'application/xhtml+xml', 'application/octet-stream', 'text/plainx') {
        $x = req({}, sub { return $W->sendData('x', name => 'a', type => $t, inline => 1); });
        like($x->{'headers'}->{'content-disposition'}, qr/\Aattachment;/, "sendData: $t jde i s inline => 1 jako priloha");
    }
    $x = req({}, sub { return $W->sendData('x', name => 'a.pdf', inline => 0); });
    like($x->{'headers'}->{'content-disposition'}, qr/\Aattachment;/, 'sendData: inline => 0 je priloha');

    # cache a cookie
    $x = req({}, sub { return $W->sendData('x', name => 'a.png', cache => 3600); });
    is($x->{'headers'}->{'cache-control'}, 'max-age=3600, public', 'sendData: cache v sekundach = verejna cache');
    unlike($x->{'out'}, qr/^Set-Cookie:/mi, '... odpoved pro verejnou cache nema session cookie');
    $x = req({}, sub { return $W->sendData('x', name => 'a.png', cache => 3600, cookie => 1); });
    like($x->{'out'}, qr/^Set-Cookie:/mi, 'sendData: volba cookie => 1 ji vrati');
    $x = req({}, sub { return $W->sendData('x', name => 'a.png', cache => 'no-store'); });
    like($x->{'headers'}->{'cache-control'}, qr/no-store/, 'sendData: cache no-store');
    $x = req({}, sub { return $W->sendData('x', name => 'a.png', cookie => 0); });
    unlike($x->{'out'}, qr/^Set-Cookie:/mi, 'sendData: volba cookie => 0');

    # etag a vlastni hlavicky
    $x = req({}, sub { return $W->sendData('x', name => 'a', etag => undef); });
    ok(!defined($x->{'headers'}->{'etag'}), 'sendData: etag => undef = bez hlavicky ETag');
    $x = req({}, sub { return $W->sendData('x', name => 'a', etag => 'verze-7'); });
    is($x->{'headers'}->{'etag'}, '"verze-7"', 'sendData: vlastni etag');
    $x = req({}, sub { return $W->sendData('x', name => 'a', headers => {'X-Total' => 5, 'Content-Disposition' => 'inline'}); });
    is($x->{'headers'}->{'x-total'}, 5, 'sendData: volba headers');
    is($x->{'headers'}->{'content-disposition'}, 'inline', '... prepise i hlavicku metody');

    # podmineny request
    $x = req({HTTP_IF_NONE_MATCH => $ETAG}, sub { return $W->sendData($CSV, name => 'export.csv'); });
    is($x->{'status'}, 304, 'sendData: If-None-Match se shodnym ETag -> 304');
    is($x->{'body'},   '',  '... bez tela');
    is($x->{'headers'}->{'etag'}, $ETAG, '... s hlavickou ETag');
    ok(!defined($x->{'headers'}->{'content-length'}), '... bez Content-Length');
    ok(!defined($x->{'ret'}), '... vraci undef');
    foreach my $h ('*', "W/$ETAG", "\"jiny\", $ETAG", "\"a\",W/$ETAG , \"b\"") {
        $x = req({HTTP_IF_NONE_MATCH => $h}, sub { return $W->sendData($CSV, name => 'export.csv'); });
        is($x->{'status'}, 304, "sendData: If-None-Match '$h' -> 304");
    }
    foreach my $h ('"jiny"', md5_hex($CSV), 'W/"x"', '""') {
        $x = req({HTTP_IF_NONE_MATCH => $h}, sub { return $W->sendData($CSV, name => 'export.csv'); });
        is($x->{'status'}, 200, "sendData: If-None-Match '$h' se neshoduje -> 200");
    }
    $x = req({HTTP_IF_NONE_MATCH => $ETAG, REQUEST_METHOD => 'POST'}, sub { return $W->sendData($CSV, name => 'export.csv'); });
    is($x->{'status'}, 200, 'sendData: podminka se pouzije jen pro GET a HEAD');
    $x = req({HTTP_IF_NONE_MATCH => '*'}, sub { return $W->sendData($CSV, name => 'export.csv', etag => undef); });
    is($x->{'status'}, 200, 'sendData: bez validatoru se podminka nepouzije');

    # Range
    my $n = length($CSV);
    $x = req({HTTP_RANGE => 'bytes=0-3'}, sub { return $W->sendData($CSV, name => 'export.csv'); });
    is($x->{'status'}, 206, 'sendData: Range -> 206');
    is($x->{'body'}, substr($CSV, 0, 4), '... telo je pozadovana cast');
    is($x->{'headers'}->{'content-range'}, "bytes 0-3/$n", '... Content-Range');
    is($x->{'headers'}->{'content-length'}, 4, '... Content-Length casti');
    is($x->{'headers'}->{'etag'}, $ETAG, '... ETag celeho obsahu');
    $x = req({HTTP_RANGE => 'bytes=-5'}, sub { return $W->sendData($CSV, name => 'export.csv'); });
    is($x->{'body'}, substr($CSV, -5), 'sendData: Range poslednich 5 bajtu');
    is($x->{'headers'}->{'content-range'}, 'bytes ' . ($n - 5) . '-' . ($n - 1) . "/$n", '... Content-Range');
    $x = req({HTTP_RANGE => 'bytes=8-'}, sub { return $W->sendData($CSV, name => 'export.csv'); });
    is($x->{'body'}, substr($CSV, 8), 'sendData: Range od bajtu do konce');
    $x = req({HTTP_RANGE => "bytes=$n-"}, sub { return $W->sendData($CSV, name => 'export.csv'); });
    is($x->{'status'}, 416, 'sendData: rozsah za koncem -> 416');
    is($x->{'headers'}->{'content-range'}, "bytes */$n", '... Content-Range s velikosti');
    is($x->{'body'}, '', '... bez tela');
    $x = req({HTTP_RANGE => 'bytes=0-1,4-5'}, sub { return $W->sendData($CSV, name => 'export.csv'); });
    is($x->{'status'}, 200, 'sendData: vice rozsahu se ignoruje -> 200');
    is($x->{'body'}, $CSV, '... s celym obsahem');
    $x = req({HTTP_RANGE => 'bytes=0-3', REQUEST_METHOD => 'POST'}, sub { return $W->sendData($CSV, name => 'export.csv'); });
    is($x->{'status'}, 200, 'sendData: Range jen pro GET a HEAD');
    $x = req({HTTP_RANGE => 'bytes=0-3', HTTP_IF_RANGE => $ETAG}, sub { return $W->sendData($CSV, name => 'export.csv'); });
    is($x->{'status'}, 206, 'sendData: If-Range se shodnym ETag -> 206');
    foreach my $h ('"stary"', "W/$ETAG", 'Wed, 09 Feb 1994 08:23:32 GMT', 'nesmysl') {
        $x = req({HTTP_RANGE => 'bytes=0-3', HTTP_IF_RANGE => $h}, sub { return $W->sendData($CSV, name => 'export.csv'); });
        is($x->{'status'}, 200, "sendData: If-Range '$h' neodpovida -> cely obsah");
        is($x->{'body'}, $CSV, '... 200 s celym telem');
    }
    $x = req({HTTP_RANGE => 'bytes=0-3', HTTP_IF_NONE_MATCH => $ETAG}, sub { return $W->sendData($CSV, name => 'export.csv'); });
    is($x->{'status'}, 304, 'sendData: podminka ma prednost pred Range');

    # HEAD
    $x = req({REQUEST_METHOD => 'HEAD'}, sub { return $W->sendData($CSV, name => 'export.csv'); });
    is($x->{'status'}, 200, 'sendData: HEAD -> 200');
    is($x->{'headers'}->{'content-length'}, $n, '... Content-Length celeho obsahu');
    is($x->{'body'}, '', '... bez tela');
}

# =====================================================================================================
# C. sendFile
# =====================================================================================================
{
    my $ETAG = sprintf('"%x-%x"', $MTIME, 150_000);
    my $DATE = Libs::Web::httpDate($MTIME);

    my $x = req({}, sub { return $W->sendFile('uploadfile/doc.pdf'); });
    ok(!defined($x->{'ret'}), 'sendFile: vraci undef');
    is($x->{'status'}, 200, '... stav 200');
    is(length($x->{'body'}), 150_000, '... telo ma velikost souboru');
    is(md5_hex($x->{'body'}), md5_hex($BIG), '... a stejny obsah (cteni po blocich)');
    is($x->{'headers'}->{'content-type'},        'application/pdf',              '... typ podle pripony');
    is($x->{'headers'}->{'content-disposition'}, 'attachment; filename=doc.pdf', '... nazev souboru na disku');
    is($x->{'headers'}->{'content-length'},      150_000,                        '... Content-Length');
    is($x->{'headers'}->{'last-modified'},       $DATE,                          '... Last-Modified = cas zmeny souboru');
    is($x->{'headers'}->{'etag'},                $ETAG,                          '... ETag z casu zmeny a velikosti');
    is($x->{'headers'}->{'accept-ranges'},       'bytes',                        '... Accept-Ranges');
    is($x->{'headers'}->{'cache-control'}, 'private, max-age=0, must-revalidate', '... cache private');

    $x = req({}, sub { return $W->sendFile("${WEB}uploadfile/doc.pdf", name => 'faktura 2026.pdf', inline => 1); });
    is($x->{'status'}, 200, 'sendFile: absolutni cesta');
    like($x->{'headers'}->{'content-disposition'}, qr/\Ainline; filename="faktura 2026\.pdf"; filename\*=UTF-8''faktura%202026\.pdf\z/, 'sendFile: volby name a inline');
    $x = req({}, sub { return $W->sendFile("uploadfile/$UNAME"); });
    is($x->{'body'}, "text s diakritikou\n", 'sendFile: soubor s diakritikou v nazvu');
    is($x->{'headers'}->{'content-type'}, 'text/plain; charset=UTF-8', '... typ podle pripony');
    like($x->{'headers'}->{'content-disposition'}, qr/filename\*=UTF-8''zpr%C3%A1va/, '... nazev podle RFC 6266');
    $x = req({}, sub { return $W->sendFile('uploadfile/sub/in.txt'); });
    is($x->{'body'}, 'v podadresari', 'sendFile: soubor v podadresari');
    $x = req({}, sub { return $W->sendFile('uploadfile/sub/../sub/in.txt'); });
    is($x->{'body'}, 'v podadresari', 'sendFile: cesta s ".." uvnitr povoleneho adresare');
    $x = req({}, sub { return $W->sendFile('uploadfile/page.html', inline => 1); });
    is($x->{'headers'}->{'content-type'}, 'application/octet-stream', 'sendFile: html jde jako application/octet-stream');
    like($x->{'headers'}->{'content-disposition'}, qr/\Aattachment;/, '... a jako priloha i s inline => 1');
    $x = req({}, sub { return $W->sendFile('uploadfile/empty.bin'); });
    is($x->{'status'}, 200, 'sendFile: prazdny soubor -> 200');
    is($x->{'headers'}->{'content-length'}, 0, '... Content-Length 0');
    is($x->{'body'}, '', '... bez tela');
    $x = req({HTTP_RANGE => 'bytes=0-'}, sub { return $W->sendFile('uploadfile/empty.bin'); });
    is($x->{'status'}, 416, 'sendFile: Range na prazdny soubor -> 416');

    # Range pres hranici bloku
    $x = req({HTTP_RANGE => 'bytes=65530-65545'}, sub { return $W->sendFile('uploadfile/doc.pdf'); });
    is($x->{'status'}, 206, 'sendFile: Range -> 206');
    is($x->{'body'}, substr($BIG, 65530, 16), '... cast pres hranici bloku 64 kB');
    is($x->{'headers'}->{'content-range'}, 'bytes 65530-65545/150000', '... Content-Range');
    is($x->{'headers'}->{'content-length'}, 16, '... Content-Length');
    $x = req({HTTP_RANGE => 'bytes=-10'}, sub { return $W->sendFile('uploadfile/doc.pdf'); });
    is($x->{'body'}, substr($BIG, -10), 'sendFile: poslednich 10 bajtu');
    $x = req({HTTP_RANGE => 'bytes=10000-'}, sub { return $W->sendFile('uploadfile/doc.pdf'); });
    is(md5_hex($x->{'body'}), md5_hex(substr($BIG, 10000)), 'sendFile: od bajtu do konce (140 000 bajtu, vic bloku)');
    is($x->{'headers'}->{'content-length'}, 140_000, '... Content-Length');
    $x = req({HTTP_RANGE => 'bytes=150000-'}, sub { return $W->sendFile('uploadfile/doc.pdf'); });
    is($x->{'status'}, 416, 'sendFile: rozsah za koncem -> 416');
    is($x->{'headers'}->{'content-range'}, 'bytes */150000', '... Content-Range s velikosti');
    $x = req({HTTP_RANGE => 'bytes=0-9', HTTP_IF_RANGE => $DATE}, sub { return $W->sendFile('uploadfile/doc.pdf'); });
    is($x->{'status'}, 206, 'sendFile: If-Range s casem zmeny souboru -> 206');
    $x = req({HTTP_RANGE => 'bytes=0-9', HTTP_IF_RANGE => Libs::Web::httpDate($MTIME + 1)}, sub { return $W->sendFile('uploadfile/doc.pdf'); });
    is($x->{'status'}, 200, 'sendFile: If-Range s jinym casem -> cely soubor');
    $x = req({HTTP_RANGE => 'bytes=0-9', HTTP_IF_RANGE => $ETAG}, sub { return $W->sendFile('uploadfile/doc.pdf'); });
    is($x->{'status'}, 206, 'sendFile: If-Range s ETag -> 206');

    # podmineny request
    $x = req({HTTP_IF_NONE_MATCH => $ETAG}, sub { return $W->sendFile('uploadfile/doc.pdf'); });
    is($x->{'status'}, 304, 'sendFile: If-None-Match -> 304');
    is($x->{'body'}, '', '... bez tela');
    is($x->{'headers'}->{'last-modified'}, $DATE, '... s Last-Modified');
    $x = req({HTTP_IF_MODIFIED_SINCE => $DATE}, sub { return $W->sendFile('uploadfile/doc.pdf'); });
    is($x->{'status'}, 304, 'sendFile: If-Modified-Since = cas zmeny -> 304');
    $x = req({HTTP_IF_MODIFIED_SINCE => Libs::Web::httpDate($MTIME + 3600)}, sub { return $W->sendFile('uploadfile/doc.pdf'); });
    is($x->{'status'}, 304, 'sendFile: If-Modified-Since novejsi -> 304');
    $x = req({HTTP_IF_MODIFIED_SINCE => Libs::Web::httpDate($MTIME - 1)}, sub { return $W->sendFile('uploadfile/doc.pdf'); });
    is($x->{'status'}, 200, 'sendFile: If-Modified-Since starsi -> 200');
    $x = req({HTTP_IF_MODIFIED_SINCE => 'vcera'}, sub { return $W->sendFile('uploadfile/doc.pdf'); });
    is($x->{'status'}, 200, 'sendFile: neplatne If-Modified-Since -> 200');
    $x = req({HTTP_IF_NONE_MATCH => '"jiny"', HTTP_IF_MODIFIED_SINCE => $DATE}, sub { return $W->sendFile('uploadfile/doc.pdf'); });
    is($x->{'status'}, 200, 'sendFile: If-None-Match ma prednost pred If-Modified-Since');
    $x = req({HTTP_IF_MODIFIED_SINCE => $DATE}, sub { return $W->sendFile('uploadfile/doc.pdf', etag => undef); });
    is($x->{'status'}, 304, 'sendFile: bez ETag plati If-Modified-Since dal');
    ok(!defined($x->{'headers'}->{'etag'}), '... a hlavicka ETag se neposila');

    $x = req({REQUEST_METHOD => 'HEAD'}, sub { return $W->sendFile('uploadfile/doc.pdf'); });
    is($x->{'headers'}->{'content-length'}, 150_000, 'sendFile: HEAD - Content-Length souboru');
    is($x->{'body'}, '', '... bez tela');

    # chybejici soubor
    my $from = loglen();
    $x = req({}, sub { return $W->sendFile('uploadfile/neni.pdf'); });
    is($x->{'ret'}, 404, 'sendFile: chybejici soubor -> 404');
    is($x->{'out'}, '', '... nic nevytiskne (chybovou stranku posle engine)');
    unlike(logtail($from), qr/\[E\]/, '... neni to chyba [E]');
    like(logtail($from), qr/sendFile: soubor neexistuje: uploadfile\/neni\.pdf/, '... v logu je informace');
    $x = req({}, sub { return $W->sendFile('uploadfile/sub'); });
    is($x->{'ret'}, 404, 'sendFile: adresar -> 404');
    $x = req({}, sub { return $W->sendFile('uploadfile/'); });
    is($x->{'ret'}, 404, 'sendFile: povoleny adresar sam -> 404');

    # mimo povolene adresare
    foreach my $p ('conf/web.conf', 'data/secret.txt', 'uploadfile/../conf/web.conf', 'uploadfile/../data/secret.txt', "${WEB}conf/web.conf", "$TMP/outside/far.txt", '/etc/hostname', 'uploadfile/sub/../../conf/web.conf') {
        next unless (-f (($p =~ m{\A/}) ? $p : "$WEB$p"));
        $from = loglen();
        $x = req({}, sub { return $W->sendFile($p); });
        is($x->{'ret'}, 404, "sendFile: soubor mimo povolene adresare -> 404 ($p)");
        is($x->{'out'}, '', '... nic nevytiskne');
        like(logtail($from), qr/\[E\][^\n]*sendFile: soubor lezi mimo povolene adresare \(pwe\.sendfile_roots\)/, '... zaznam [E] v logu');
    }
    foreach my $p (undef, '', ['x'], "uploadfile/doc.pdf\0.txt") {
        $from = loglen();
        $x = req({}, sub { return $W->sendFile($p); });
        is($x->{'ret'}, 404, 'sendFile: chybejici nebo neplatna cesta -> 404');
        like(logtail($from), qr/\[E\][^\n]*sendFile: chybi cesta k souboru/, '... zaznam [E] v logu');
    }

  SKIP: {
        skip 'souborovy system neumi symbolicke odkazy', 5 unless ($LINKS);
        $from = loglen();
        $x = req({}, sub { return $W->sendFile('uploadfile/out.txt'); });
        is($x->{'ret'}, 404, 'sendFile: symbolicky odkaz ven z povoleneho adresare -> 404');
        is($x->{'out'}, '', '... obsah konfigurace se neposle');
        like(logtail($from), qr/\[E\][^\n]*mimo povolene adresare/, '... zaznam [E] v logu');
        $x = req({}, sub { return $W->sendFile('uploadfile/in.pdf'); });
        is($x->{'status'}, 200, 'sendFile: symbolicky odkaz uvnitr povoleneho adresare projde');
        is(length($x->{'body'}), 150_000, '... s obsahem ciloveho souboru');
    }

    # pwe.sendfile_roots
    $C->{'pwe'}->{'sendfile_roots'} = ['uploadfile/', 'data/', "$TMP/outside", 'neexistuje/', '/'];
    $from = loglen();
    $x = req({}, sub { return $W->sendFile('data/secret.txt'); });
    is($x->{'body'}, 'TAJNE-DATA', 'sendfile_roots: dalsi adresar webu');
    like(logtail($from), qr/\[E\][^\n]*koren souboroveho systemu v pwe\.sendfile_roots se ignoruje/, 'sendfile_roots: koren "/" se ignoruje se zaznamem [E]');
    $x = req({}, sub { return $W->sendFile("$TMP/outside/far.txt"); });
    is($x->{'body'}, 'MIMO-WEB', 'sendfile_roots: adresar mimo web (absolutni cesta)');
    $x = req({}, sub { return $W->sendFile('conf/web.conf'); });
    is($x->{'ret'}, 404, 'sendfile_roots: ostatni adresare webu zustavaji zakazane (i s "/" v seznamu)');
    $x = req({}, sub { return $W->sendFile('uploadfile/doc.pdf'); });
    is($x->{'status'}, 200, 'sendfile_roots: vyjmenovany uploadfile/ plati dal');

    $C->{'pwe'}->{'sendfile_roots'} = 'data/ , uploadfile';
    $x = req({}, sub { return $W->sendFile('data/secret.txt'); });
    is($x->{'body'}, 'TAJNE-DATA', 'sendfile_roots: retezec oddeleny carkou');
    $x = req({}, sub { return $W->sendFile('uploadfile/sub/in.txt'); });
    is($x->{'body'}, 'v podadresari', '... adresar bez lomitka na konci');

    $C->{'pwe'}->{'sendfile_roots'} = ['data/'];
    $x = req({}, sub { return $W->sendFile('uploadfile/doc.pdf'); });
    is($x->{'ret'}, 404, 'sendfile_roots: se seznamem uz pwe.upload_dir sam neplati');
    PWE::TestWeb::put("${WEB}data2/x.txt", 'x');
    $C->{'pwe'}->{'sendfile_roots'} = ['data'];
    $x = req({}, sub { return $W->sendFile('data2/x.txt'); });
    is($x->{'ret'}, 404, 'sendfile_roots: adresar se stejnym zacatkem nazvu (data2) povoleny neni');

    $C->{'pwe'}->{'sendfile_roots'} = [];
    $x = req({}, sub { return $W->sendFile('uploadfile/doc.pdf'); });
    is($x->{'ret'}, 404, 'sendfile_roots: prazdny seznam nepovoli nic');
    delete $C->{'pwe'}->{'sendfile_roots'};
    $x = req({}, sub { return $W->sendFile('uploadfile/doc.pdf'); });
    is($x->{'status'}, 200, 'sendfile_roots: bez klice plati pwe.upload_dir');

    # X-Accel-Redirect
    $C->{'pwe'}->{'accel_prefix'} = '/chranene';
    $x = req({HTTP_RANGE => 'bytes=0-9'}, sub { return $W->sendFile('uploadfile/doc.pdf', name => 'f.pdf', inline => 1); });
    ok(!defined($x->{'ret'}), 'accel_prefix: vraci undef');
    is($x->{'status'}, 200, '... stav 200 (rozsah a podminky resi webserver)');
    is($x->{'headers'}->{'x-accel-redirect'}, '/chranene/uploadfile/doc.pdf', '... hlavicka X-Accel-Redirect s cestou od korene webu');
    is($x->{'body'}, '', '... bez tela');
    is($x->{'headers'}->{'content-type'}, 'application/pdf', '... typ obsahu');
    is($x->{'headers'}->{'content-disposition'}, 'inline; filename=f.pdf', '... Content-Disposition');
    ok(!defined($x->{'headers'}->{'content-length'}), '... bez Content-Length');
    $x = req({}, sub { return $W->sendFile("uploadfile/$UNAME"); });
    is($x->{'headers'}->{'x-accel-redirect'}, '/chranene/uploadfile/zpr%C3%A1va%20%C4%8D.%201.txt', 'accel_prefix: cesta je zakodovana (%XX)');
    $x = req({}, sub { return $W->sendFile('uploadfile/neni.pdf'); });
    is($x->{'ret'}, 404, 'accel_prefix: chybejici soubor je 404 uz v enginu');
    $x = req({}, sub { return $W->sendFile('conf/web.conf'); });
    is($x->{'ret'}, 404, 'accel_prefix: povolene adresare plati dal');
    $C->{'pwe'}->{'sendfile_roots'} = ['uploadfile/', "$TMP/outside"];
    $x = req({}, sub { return $W->sendFile("$TMP/outside/far.txt"); });
    ok(!defined($x->{'headers'}->{'x-accel-redirect'}), 'accel_prefix: soubor mimo adresar webu posila engine sam');
    is($x->{'body'}, 'MIMO-WEB', '... s telem');
    delete $C->{'pwe'}->{'sendfile_roots'};
    foreach my $bad ('chranene/', "/a b/", "/x\r\nY: 1/", '', ['x'], '/a?b=') {
        $C->{'pwe'}->{'accel_prefix'} = $bad;
        $x = req({}, sub { return $W->sendFile('uploadfile/sub/in.txt'); });
        ok(!defined($x->{'headers'}->{'x-accel-redirect'}), 'accel_prefix: neplatna hodnota se nepouzije');
        is($x->{'body'}, 'v podadresari', '... soubor posle engine');
    }
    delete $C->{'pwe'}->{'accel_prefix'};
}

# =====================================================================================================
# D. notModified a validatory v printHttpHeader
# =====================================================================================================
{
    my %v = (etag => 'clanek-7-3', last_modified => $MTIME, cache => 'private');
    my $DATE = Libs::Web::httpDate($MTIME);

    my $x = req({}, sub { $W->printHttpHeader(%v); });
    is($x->{'headers'}->{'etag'}, '"clanek-7-3"', 'printHttpHeader: volba etag');
    is($x->{'headers'}->{'last-modified'}, $DATE, 'printHttpHeader: volba last_modified');
    is($x->{'headers'}->{'cache-control'}, 'private, max-age=0, must-revalidate', 'printHttpHeader: cache private');
    $x = req({}, sub { $W->printHttpHeader(etag => undef, last_modified => 'vcera'); });
    ok(!defined($x->{'headers'}->{'etag'}) && !defined($x->{'headers'}->{'last-modified'}), 'printHttpHeader: prazdne nebo neplatne validatory se neposilaji');
    $x = req({}, sub { $W->printHttpHeader(etag => 'a', headers => {'ETag' => '"vlastni"'}); });
    is($x->{'headers'}->{'etag'}, '"vlastni"', 'printHttpHeader: hlavicka z volby headers ma prednost');
    is(scalar(() = $x->{'out'} =~ /^ETag:/mig), 1, '... a je v odpovedi jednou');

    $x = req({}, sub { return $W->notModified(%v); });
    is($x->{'ret'}, 0, 'notModified: request bez podminky -> 0');
    is($x->{'out'}, '', '... nic netiskne');

    $x = req({HTTP_IF_NONE_MATCH => '"clanek-7-3"'}, sub { return $W->notModified(%v); });
    is($x->{'ret'}, 1, 'notModified: If-None-Match se shoduje -> 1');
    is($x->{'status'}, 304, '... vytiskne 304');
    is($x->{'headers'}->{'etag'}, '"clanek-7-3"', '... s ETag');
    is($x->{'headers'}->{'last-modified'}, $DATE, '... s Last-Modified');
    is($x->{'headers'}->{'cache-control'}, 'private, max-age=0, must-revalidate', '... s cache hlavickou z voleb');
    is($x->{'body'}, '', '... bez tela');

    $x = req({HTTP_IF_NONE_MATCH => '"clanek-7-2"'}, sub { return $W->notModified(%v); });
    is($x->{'ret'}, 0, 'notModified: jina verze -> 0');
    $x = req({HTTP_IF_MODIFIED_SINCE => $DATE}, sub { return $W->notModified(%v); });
    is($x->{'ret'}, 1, 'notModified: If-Modified-Since -> 1');
    $x = req({HTTP_IF_MODIFIED_SINCE => Libs::Web::httpDate($MTIME - 60)}, sub { return $W->notModified(%v); });
    is($x->{'ret'}, 0, 'notModified: obsah je novejsi -> 0');
    $x = req({HTTP_IF_NONE_MATCH => '"clanek-7-3"', REQUEST_METHOD => 'POST'}, sub { return $W->notModified(%v); });
    is($x->{'ret'}, 0, 'notModified: jen GET a HEAD');
    $x = req({HTTP_IF_NONE_MATCH => '"clanek-7-3"', REQUEST_METHOD => 'HEAD'}, sub { return $W->notModified(%v); });
    is($x->{'ret'}, 1, 'notModified: HEAD');
    $x = req({HTTP_IF_NONE_MATCH => '*', HTTP_IF_MODIFIED_SINCE => $DATE}, sub { return $W->notModified(); });
    is($x->{'ret'}, 0, 'notModified: bez validatoru -> 0');
    $x = req({HTTP_IF_MODIFIED_SINCE => $DATE}, sub { return $W->notModified(etag => 'x', last_modified => 'neni cislo'); });
    is($x->{'ret'}, 0, 'notModified: neplatny cas zmeny se nepouzije');
}

# =====================================================================================================
# E. cely engine
# =====================================================================================================
{
    my $cgi = sub {
        my (%o) = @_;
        my ($out, $err) = run_cgi($WEB, core => $ROOT, loglevel => 3, %o);
        return {%{parse_response($out)}, raw => $out, log => $err};
    };
    my $ETAG = sprintf('"%x-%x"', $MTIME, 150_000);

    my $x = $cgi->(query => 'page=fl&func=file&f=uploadfile/doc.pdf');
    is($x->{'status'}, 200, 'CGI: sendFile -> 200');
    is(length($x->{'body'}), 150_000, '... binarni telo ma velikost souboru');
    is(md5_hex($x->{'body'}), md5_hex($BIG), '... a stejny obsah');
    is($x->{'headers'}->{'etag'}, $ETAG, '... ETag');
    unlike($x->{'log'}, qr/\[E\]/, '... bez chyby v logu');
    like($x->{'log'}, qr/Page printed [^\n]*page:fl func:file result:'200/, '... radek requestu');

    $x = $cgi->(query => 'page=fl&func=file&f=uploadfile/doc.pdf', method => 'HEAD');
    is($x->{'status'}, 200, 'CGI: HEAD -> 200');
    is($x->{'headers'}->{'content-length'}, 150_000, '... Content-Length souboru');
    is($x->{'body'}, '', '... bez tela');

    $x = $cgi->(query => 'page=fl&func=file&f=uploadfile/doc.pdf', env => {HTTP_RANGE => 'bytes=100-199'});
    is($x->{'status'}, 206, 'CGI: Range -> 206');
    is($x->{'body'}, substr($BIG, 100, 100), '... cast souboru');
    is($x->{'headers'}->{'content-range'}, 'bytes 100-199/150000', '... Content-Range');

    $x = $cgi->(query => 'page=fl&func=file&f=uploadfile/doc.pdf', env => {HTTP_IF_NONE_MATCH => $ETAG});
    is($x->{'status'}, 304, 'CGI: If-None-Match -> 304');
    is($x->{'body'}, '', '... bez tela');

    $x = $cgi->(query => 'page=fl&func=file&f=uploadfile/neni.pdf');
    is($x->{'status'}, 404, 'CGI: chybejici soubor -> 404');
    like($x->{'headers'}->{'content-type'}, qr{text/html}, '... chybova stranka enginu');
    unlike($x->{'log'}, qr/\[E\]/, '... bez [E] v logu');

    $x = $cgi->(query => 'page=fl&func=file&f=uploadfile/../conf/web.conf');
    is($x->{'status'}, 404, 'CGI: cesta ven z povoleneho adresare -> 404');
    unlike($x->{'body'}, qr/cookie_name|PWE-T40/, '... obsah konfigurace v odpovedi neni');
    like($x->{'log'}, qr/\[E\][^\n]*mimo povolene adresare/, '... zaznam [E] v logu');

    $x = $cgi->(query => 'page=fl&func=file&f=uploadfile/page.html&inline=1');
    like($x->{'headers'}->{'content-disposition'}, qr/\Aattachment;/, 'CGI: nahrany soubor html se v prohlizeci nezobrazi jako stranka webu');
    is($x->{'headers'}->{'x-content-type-options'}, 'nosniff', '... X-Content-Type-Options');

    $x = $cgi->(query => 'page=fl&func=data&name=prehled.csv');
    is($x->{'status'}, 200, 'CGI: sendData -> 200');
    is($x->{'body'}, "id;name\n1;Alice\n", '... data');
    is($x->{'headers'}->{'content-disposition'}, 'attachment; filename=prehled.csv', '... nazev z volby');

    $x = $cgi->(query => 'page=fl&func=cond&v=3');
    is($x->{'status'}, 200, 'CGI: notModified - prvni request 200');
    is($x->{'body'}, 'CONTENT', '... s telem');
    is($x->{'headers'}->{'etag'}, '"clanek-7-3"', '... a s ETag');
    $x = $cgi->(query => 'page=fl&func=cond&v=3', env => {HTTP_IF_NONE_MATCH => '"clanek-7-3"'});
    is($x->{'status'}, 304, 'CGI: notModified - opakovany request 304');
    is($x->{'body'}, '', '... bez tela');
    $x = $cgi->(query => 'page=fl&func=cond&v=4', env => {HTTP_IF_NONE_MATCH => '"clanek-7-3"'});
    is($x->{'status'}, 200, 'CGI: notModified - po zmene verze zase 200');
}

done_testing();
