#!/usr/bin/env perl
# Miniatury obrazku: sluzba Services::Images (modul Image::Magick, cache v souborech).
#   A. nacteni sluzby a info (format a rozmery z hlavicky souboru)
#   B. thumbnail: geometrie contain a cover
#   C. formaty, pruhlednost, orientace podle EXIF, barevny prostor, metadata
#   D. volby a jejich meze
#   E. cache: nazev a prava souboru, opakovane volani, zmena zdroje
#   F. purge a cleanup
#   G. bezpecnost: cesta zdroje, nazvy s predponou dekoderu, obsah, ktery neni obrazek
#   H. limity: max_bytes, max_pixels, soubory s mnoha snimky
#   I. selhani uloziste a knihovny (undef + duvod, nikdy vyjimka)
#   J. images.roots
#   K. cely engine (pwe.fcgi jako CGI) a samostatny proces (jedno vlakno, fork)
# Obrazky si test vyrabi sam modulem Image::Magick; bez podpory WebP v knihovne se casti s WebP preskoci.
use strict;
use warnings;
no warnings 'once';

# test po praci s knihovnou spousti potomky: vlakna OpenMP by je po fork() zablokovala
BEGIN { $ENV{'MAGICK_THREAD_LIMIT'} = 1; }

use Test::More;
use FindBin;
use File::Temp qw(tempdir);
use File::Path qw(make_path remove_tree);
use Digest::SHA qw(sha256_hex);
use Cwd ();
use Time::HiRes ();
use POSIX ();
use lib "$FindBin::Bin/lib";
use lib "$FindBin::Bin/../tools/lib";
use PWE::TestEnv;

plan skip_all => 'chybi Template / CGI::Fast (spust v kontejneru: make test)' unless (eval { require Template; require CGI::Fast; require PWE::ToolEnv; 1 });
plan skip_all => 'chybi modul Image::Magick (spust v kontejneru: make test)' unless (eval { require Image::Magick; 1 });
PWE::ToolEnv->import(qw(run_cgi parse_response));

my $ROOT = PWE::TestEnv::root();
my $TMP  = Cwd::realpath(tempdir('pwe-t44-XXXXXX', TMPDIR => 1, CLEANUP => 1));
my $WEB  = "$TMP/web/";
my $FOTO = "${WEB}uploadfile/foto/";
my $DIR  = "${WEB}uploadfile/thumbs/";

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

# ---------------------------------------------------------------------------------------------
# Obrazky pro test
# ---------------------------------------------------------------------------------------------

# make(w => .., h => .., spec => 'gradient:red-blue' | ['canvas:red', ...], fmt => 'jpeg', set => {...}, opt => {...})
sub make {
    my (%a) = @_;
    my $i = Image::Magick->new;
    $i->Set(size => "$a{w}x$a{h}");
    my @spec = (ref($a{spec}) ? @{$a{spec}} : ($a{spec} || 'gradient:red-blue'));
    my $x    = $i->Read(@spec);
    die "obrazek pro test: $x" if ("$x");
    if ($a{cmyk}) { $i->Colorspace(colorspace => 'CMYK'); }
    if ($a{append}) { $i = $i->Append(stack => 'false'); }
    $i->Set(%{$a{set}}) if ($a{set});
    my @b = $i->ImageToBlob(magick => $a{fmt}, %{$a{opt} || {}});
    die "obrazek pro test: format $a{fmt}" unless (@b and defined($b[0]) and length($b[0]));
    return $b[0];
}

my $WEBP = (eval { my $b = make(w => 8, h => 8, fmt => 'webp'); my $i = Image::Magick->new; $i->Set(magick => 'webp'); my $x = $i->BlobToImage($b); (!"$x" and @{$i}) ? 1 : 0 } ? 1 : 0);
diag('knihovna ImageMagick v tomto image neumi WebP - casti s WebP se preskakuji') unless ($WEBP);

# EXIF s orientaci 6 (otoceni o 90 stupnu) a popiskem, vlozeny za zacatek JPEG
sub with_exif {
    my ($jpeg, $text) = @_;
    my $tiff = "II*\0" . pack('V', 8) . pack('v', 2) . pack('vvVvv', 0x0112, 3, 1, 6, 0) . pack('vvVV', 0x010E, 2, length($text) + 1, 38) . pack('V', 0) . "$text\0";
    my $app1 = "Exif\0\0" . $tiff;
    return substr($jpeg, 0, 2) . "\xFF\xE1" . pack('n', length($app1) + 2) . $app1 . substr($jpeg, 2);
}

put("${FOTO}a.jpg",     make(w => 1600, h => 1200, fmt => 'jpeg', set => {comment => 'TAJNY KOMENTAR 4711'}));
put("${FOTO}small.jpg", make(w => 64,   h => 48,   fmt => 'jpeg'));
put("${FOTO}big.jpg",   make(w => 3000, h => 2000, fmt => 'jpeg'));
put("${FOTO}prog.jpg",  make(w => 320,  h => 200,  fmt => 'jpeg', set => {interlace => 'Plane'}));
put("${FOTO}exif.jpg",  with_exif(make(w => 60, h => 40, fmt => 'jpeg', spec => 'gradient:white-black'), 'TAJNY POPISEK'));
put("${FOTO}cmyk.jpg",  make(w => 30, h => 30, fmt => 'jpeg', spec => 'canvas:red', cmyk => 1));
put("${FOTO}rgb.png",   make(w => 100,  h => 100,  fmt => 'png', spec => ['canvas:red', 'canvas:lime', 'canvas:blue'], append => 1));
put("${FOTO}note.png",  make(w => 20,   h => 20,   fmt => 'png', spec => 'canvas:red', set => {comment => 'TAJNY KOMENTAR 4711'}));
put("${FOTO}none.png",  make(w => 64,   h => 48,   fmt => 'png', spec => 'canvas:none'));
put("${FOTO}half.png",  make(w => 64,   h => 48,   fmt => 'png', spec => 'canvas:rgba(0,255,0,0.5)'));
put("${FOTO}deep.png",  make(w => 120,  h => 80,   fmt => 'png', spec => 'plasma:fractal', set => {depth => 16}));
put("${FOTO}wide.png",  make(w => 1000, h => 10,   fmt => 'png'));
put("${FOTO}tall.png",  make(w => 10,   h => 1000, fmt => 'png'));
put("${FOTO}tiny.png",  make(w => 3,    h => 7,    fmt => 'png'));
put("${FOTO}line.png",  make(w => 1,    h => 1000, fmt => 'png'));
put("${FOTO}anim.gif",  make(w => 40,   h => 30,   fmt => 'gif', spec => ['canvas:red', 'canvas:lime', 'canvas:blue'], set => {delay => 10}));
if ($WEBP) {
    put("${FOTO}photo.webp", make(w => 64, h => 48, fmt => 'webp'));
    put("${FOTO}ll.webp",    make(w => 33, h => 21, fmt => 'webp', spec => 'canvas:red', set => {option => 'webp:lossless=true'}));
    put("${FOTO}alpha.webp", make(w => 30, h => 20, fmt => 'webp', spec => 'canvas:rgba(255,0,0,0.5)'));
    put("${FOTO}anim.webp",  make(w => 40, h => 30, fmt => 'webp', spec => ['canvas:red', 'canvas:lime', 'canvas:blue'], set => {delay => 10}));
}

# vlastnosti hotove miniatury (cesta od adresare webu)
sub probe {
    my ($rel) = @_;
    return undef unless (defined($rel));
    my $i = Image::Magick->new;
    my $x = $i->Read("$WEB$rel");
    return undef if ("$x" =~ /(\d+)/ and $1 >= 400);
    return {
        w      => $i->Get('width'),
        h      => $i->Get('height'),
        size   => $i->Get('width') . 'x' . $i->Get('height'),
        magick => lc($i->Get('magick')),
        matte  => ($i->Get('matte') ? 1 : 0),
        space  => $i->Get('colorspace'),
        frames => scalar(@{$i}),
        img    => $i,
    };
}

# barva pixelu jako 'r,g,b' zaokrouhlene na jedno desetinne misto
sub pixel {
    my ($p, $x, $y) = @_;
    return join(',', map { sprintf('%.1f', $_) } ($p->{'img'}->GetPixel(x => $x, y => $y))[0 .. 2]);
}

# ---------------------------------------------------------------------------------------------
# Docasny web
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
        assets_file       => "/favicon.ico, robots.txt",
        assets_dir        => "assets/, static/",
        assets_browse_dir => "",
        default_page      => "img",
        default_func      => "default",
        require_core      => ">=1.0",
        core_pages        => ["errorPage", "systemPage"],
        core_sites        => ["Default"],
        core_services     => ["Images"],
        core_entities     => [],
        development       => 0,
        prettyhtml        => 0,
        health_path       => "/healthz",
        strict_validation => 1,
    },
    images => {
        dir          => "uploadfile/thumbs/",
        roots        => [],
        max_bytes    => 20971520,
        max_pixels   => 40000000,
        max_size     => 4000,
        quality      => 85,
        cleanup_days => 30,
    },
    smtp_test => { host => "127.0.0.1", port => 1, timeout => 1, debug => 0, hello => "pwe.test" },
    http => {
        http_host_path      => "/",
        layout_error_header => "templates/LayoutErrorHeader.html",
        layout_error_body   => "templates/LayoutErrorBody.html",
        languages           => ["CZE", "EN"],
        name                => 'PWE T44',
        title               => 'PWE T44',
        keywords            => '',
        description         => 'fixture',
        cookie_name         => 'PWE-T44',
        base_url            => 'test.local',
        cookie_expire_guest => 2,
        cookie_expire_user  => 30,
        csrf_check          => 0,
    },
    web  => { email_admin => 'admin@test.local', email_subtitle => 'PWE T44' },
    tmpl => { croot => "ramdisk/templates/", cache => 1 },
    log  => { loglevel => 1, logout => undef, log_delay => 0, log_delay_minimum => "0.001" },
};
CONF
put("${WEB}conf/web.conf", $CONF_TEXT);

my $PAGE_TEXT = <<'PAGE';
package Pages::img::img;

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $IMAGES);

sub new {
    my ($class, $self, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI = $dbi; $LOG = $log; $CONF = $conf; $USER = $user;
    $WEB = $web; $VALIDATE = $validate; $ENTITIES = $entities;

    $self->{'func'}->{'default'} = [];

    bless $self, $class;
    return $self;
}

sub Service_Images { my ($self, $input) = @_; $IMAGES = $input; }

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
}

sub default {
    my $self = shift;

    my @loaded = ($INC{'Image/Magick.pm'} ? 1 : 0);
    my $i = $IMAGES->info('uploadfile/foto/small.jpg');
    push(@loaded, ($INC{'Image/Magick.pm'} ? 1 : 0));
    my $t = $IMAGES->thumbnail('uploadfile/foto/small.jpg', w => 32);
    push(@loaded, ($INC{'Image/Magick.pm'} ? 1 : 0));
    my $bad = $IMAGES->thumbnail('conf/web.conf', w => 32);

    print "Content-Type: text/plain\n\n";
    print "info=$i->{'width'}x$i->{'height'}/$i->{'format'} thumb=" . (defined($t) ? $t : 'undef') . " loaded=" . join('', @loaded);
    print " bad=" . (defined($bad) ? $bad : 'undef') . " error=" . $IMAGES->error() . "\n";
    return;
}

1;
PAGE
put("${WEB}Pages/img/img.pm",     $PAGE_TEXT);
put("${WEB}Pages/img/rb.tmpl",    "[% SET rb.img.title = \"T44\" %]\n\n");
put("${WEB}Pages/img/rb_EN.tmpl", "[% SET rb.img.title = \"T44\" %]\n\n");

my $E = PWE::TestEnv->boot(app => $WEB, core => $ROOT, logout => 'ramdisk/engine.log', loglevel => 3);
my ($S, $C) = @{$E}{qw(SERVICES CONF)};
my $LOGFILE = "${WEB}ramdisk/engine.log";

sub loglen  { return length(slurp($LOGFILE)); }
sub logtail { my $from = shift; return substr(slurp($LOGFILE), $from); }
sub wipe    { remove_tree($DIR); }
sub thumbs  { my @f = sort grep { -f $_ } glob("${DIR}*/*"); return @f; }
sub src_id  { my $rel = shift; return substr(sha256_hex(Cwd::realpath("$WEB$rel")), 0, 32); }

# zadna metoda nesmi skoncit vyjimkou: vola ji v eval a vraci (vysledek, duvod)
my $T;
sub try {
    my ($method, @args) = @_;
    my $r;
    my $ok = eval { $r = $T->$method(@args); 1 };
    return ($ok ? ($r, $T->error()) : ('DIED', $@));
}

# =====================================================================================================
# A. nacteni sluzby a info
# =====================================================================================================
ok($S->isExistService('Images'), 'sluzba Images z enginu je nactena (pwe.core_services)');
$T = $S->getServiceObject('Images');
isa_ok($T, 'Services::Images::Images');
ok($E->{'PAGES'}->isExistPage('img'), 'stranka s injektazi Service_Images je nactena');
ok(!$T->can($_), "sluzba nema hook $_ (zadna cena za request)") foreach (qw(newRequest flush autostart));
is($T->error(), undef, 'error() pred prvnim volanim je undef');

{
    my $i = $T->info('uploadfile/foto/a.jpg');
    is_deeply($i, {width => 1600, height => 1200, format => 'jpeg', bytes => -s "${FOTO}a.jpg"}, 'info: JPEG');
    is($T->error(), undef, 'info: po uspechu je error() undef');
    is_deeply($T->info("${FOTO}a.jpg"), $i, 'info: absolutni cesta do adresare webu');

    like(slurp("${FOTO}prog.jpg"), qr/\xFF\xC2/, 'obrazek pro test: progresivni JPEG ma segment SOF2');
    is_deeply([@{$T->info('uploadfile/foto/prog.jpg')}{qw(width height format)}], [320, 200, 'jpeg'], 'info: progresivni JPEG');
    is_deeply([@{$T->info('uploadfile/foto/exif.jpg')}{qw(width height)}], [60, 40], 'info: rozmery tak, jak jsou ulozene (bez otoceni podle EXIF)');
    is_deeply([@{$T->info('uploadfile/foto/rgb.png')}{qw(width height format)}],  [300, 100, 'png'], 'info: PNG');
    is_deeply([@{$T->info('uploadfile/foto/anim.gif')}{qw(width height format)}], [40,  30,  'gif'], 'info: animovany GIF (prvni snimek)');

    # format se urcuje podle obsahu, ne podle pripony
    put("${FOTO}lie.jpg", slurp("${FOTO}rgb.png"));
    is($T->info('uploadfile/foto/lie.jpg')->{'format'}, 'png', 'info: PNG s priponou .jpg je png');

    # segment SOF az za velkymi segmenty APP (hlavicka delsi nez jedno okno cteni)
    my $jpeg = slurp("${FOTO}small.jpg");
    my $apps = join('', map { "\xFF\xE2" . pack('n', 60002) . ("\x00" x 60000) } (1 .. 3));
    put("${FOTO}apps.jpg", substr($jpeg, 0, 2) . "\xFF\xFF\xFF" . $apps . substr($jpeg, 2));
    is_deeply([@{$T->info('uploadfile/foto/apps.jpg')}{qw(width height)}], [64, 48], 'info: JPEG se 180 kB segmentu pred SOF a vyplnovymi bajty');

    # GIF: rozsireni pred prvnim snimkem, snimek mensi nez platno
    my $gif = "GIF89a" . pack('vvCCC', 200, 100, 0x80, 0, 0) . ("\x00\x00\x00" . "\xFF\xFF\xFF");
    my $comment = "\x21\xFE" . join('', map { "\xFF" . ('x' x 255) } (1 .. 40)) . "\x00";
    put("${FOTO}ext.gif", $gif . $comment . "\x21\xF9\x04\x00\x00\x00\x00\x00" . "\x2C" . pack('vvvvC', 3, 4, 7, 5, 0) . "\x02\x02\x4C\x01\x00\x3B");
    is_deeply([@{$T->info('uploadfile/foto/ext.gif')}{qw(width height format)}], [7, 5, 'gif'], 'info: GIF s 10 kB komentare pred snimkem, rozmery snimku (ne platna)');

  SKIP: {
        skip 'knihovna neumi WebP', 5 unless ($WEBP);
        is_deeply([@{$T->info('uploadfile/foto/photo.webp')}{qw(width height format)}], [64, 48, 'webp'], 'info: WebP ztratovy (VP8)');
        like(slurp("${FOTO}ll.webp"), qr/\ARIFF.{4}WEBPVP8L/s, 'obrazek pro test: bezeztratovy WebP ma blok VP8L');
        is_deeply([@{$T->info('uploadfile/foto/ll.webp')}{qw(width height)}],    [33, 21], 'info: WebP bezeztratovy (VP8L)');
        like(slurp("${FOTO}alpha.webp"), qr/\ARIFF.{4}WEBPVP8X/s, 'obrazek pro test: pruhledny WebP ma blok VP8X');
        is_deeply([@{$T->info('uploadfile/foto/alpha.webp')}{qw(width height)}], [30, 20], 'info: WebP rozsireny (VP8X)');
    }
}

# =====================================================================================================
# B. geometrie
# =====================================================================================================
{
    my @contain = (
        ['a.jpg',    {w => 400, h => 300},   '400x300',   'presne do ramce'],
        ['a.jpg',    {w => 400},             '400x300',   'jen sirka'],
        ['a.jpg',    {h => 150},             '200x150',   'jen vyska'],
        ['a.jpg',    {w => 400, h => 100},   '133x100',   'ramec nizsi nez obrazek'],
        ['a.jpg',    {w => 100, h => 400},   '100x75',    'ramec uzsi nez obrazek'],
        ['a.jpg',    {w => 3000, h => 3000}, '1600x1200', 'vetsi ramec nezvetsuje'],
        ['a.jpg',    {w => 1600},            '1600x1200', 'stejna velikost'],
        ['a.jpg',    {w => 1},               '1x1',       'nejmensi sirka'],
        ['small.jpg', {w => 400, h => 300},  '64x48',     'maly zdroj se nezvetsuje'],
        ['wide.png', {w => 100, h => 100},   '100x1',     'pomer stran 100:1'],
        ['tall.png', {w => 100, h => 100},   '1x100',     'pomer stran 1:100'],
        ['tiny.png', {w => 2},               '2x5',       'zaokrouhleni 3x7 -> 2x4,67'],
        ['line.png', {h => 10},              '1x10',      'strana se nezmensi pod 1 px'],
    );
    foreach my $c (@contain) {
        my ($file, $opt, $size, $name) = @{$c};
        my $p = probe($T->thumbnail("uploadfile/foto/$file", %{$opt}));
        is($p && $p->{'size'}, $size, "contain: $name ($file " . join(' ', map { "$_=$opt->{$_}" } sort keys %{$opt}) . ')');
    }
    is(probe($T->thumbnail('uploadfile/foto/a.jpg', w => 400, h => 300, fit => 'contain'))->{'size'}, '400x300', "contain: vyslovne fit => 'contain'");

    my @cover = (
        ['a.jpg',     300, 300, 'ctverec z obrazku na sirku'],
        ['a.jpg',     400, 300, 'stejny pomer stran'],
        ['a.jpg',     100, 600, 'vysoky vyrez'],
        ['small.jpg', 100, 100, 'maly zdroj se zvetsi'],
        ['line.png',  400, 400, 'zdroj 1x1000 (vyrez pred zvetsenim)'],
        ['wide.png',  50,  200, 'zdroj 1000x10'],
        ['a.jpg',     1,   1,   'jediny pixel'],
    );
    foreach my $c (@cover) {
        my ($file, $w, $h, $name) = @{$c};
        my $p = probe($T->thumbnail("uploadfile/foto/$file", w => $w, h => $h, fit => 'cover'));
        is($p && $p->{'size'}, "${w}x${h}", "cover: $name ($file ${w}x${h})");
    }

    # vyrez je okolo stredu: zdroj 300x100 = cerveny, zeleny a modry ctverec vedle sebe
    my $p = probe($T->thumbnail('uploadfile/foto/rgb.png', w => 100, h => 100, fit => 'cover'));
    is(join(' ', map { pixel($p, @{$_}) } ([0, 0], [50, 50], [99, 99])), '0.0,1.0,0.0 0.0,1.0,0.0 0.0,1.0,0.0', 'cover: ctverec ze stredu je cely zeleny');
    $p = probe($T->thumbnail('uploadfile/foto/rgb.png', w => 50, h => 100, fit => 'cover'));
    is(join(' ', map { pixel($p, @{$_}) } ([0, 0], [49, 99])), '0.0,1.0,0.0 0.0,1.0,0.0', 'cover: uzky vyrez je ze stredu');
    $p = probe($T->thumbnail('uploadfile/foto/rgb.png', w => 300, h => 50, fit => 'cover'));
    is(join(' ', map { pixel($p, @{$_}) } ([10, 25], [150, 25], [290, 25])), '1.0,0.0,0.0 0.0,1.0,0.0 0.0,0.0,1.0', 'cover: vyrez na sirku zachova vsechny tri barvy');
    $p = probe($T->thumbnail('uploadfile/foto/rgb.png', w => 150, h => 50));
    is(join(' ', map { pixel($p, @{$_}) } ([10, 25], [75, 25], [140, 25])), '1.0,0.0,0.0 0.0,1.0,0.0 0.0,0.0,1.0', 'contain: nic se neorezava');
}

# =====================================================================================================
# C. formaty, pruhlednost, orientace, metadata
# =====================================================================================================
{
    my %default = ('a.jpg' => ['jpg', 'jpeg'], 'rgb.png' => ['png', 'png'], 'anim.gif' => ['png', 'png']);
    $default{'photo.webp'} = ['webp', 'webp'] if ($WEBP);
    foreach my $file (sort keys %default) {
        my $rel = $T->thumbnail("uploadfile/foto/$file", w => 20);
        like($rel, qr/\.$default{$file}->[0]\z/, "vychozi format: $file -> .$default{$file}->[0]");
        is(probe($rel)->{'magick'}, $default{$file}->[1], '... a obsah souboru odpovida pripone');
    }

    my %magic = (jpeg => qr/\A\xFF\xD8\xFF/, png => qr/\A\x89PNG\r\n\x1A\n/, webp => qr/\ARIFF.{4}WEBP/s);
    my %ext   = (jpeg => 'jpg', png => 'png', webp => 'webp');
    foreach my $file ('a.jpg', 'rgb.png', 'anim.gif', ($WEBP ? ('photo.webp') : ())) {
        foreach my $format ('jpeg', 'png', ($WEBP ? ('webp') : ())) {
            my $rel = $T->thumbnail("uploadfile/foto/$file", w => 24, format => $format);
            like($rel, qr/\.$ext{$format}\z/, "prevod $file -> $format: pripona");
            like(slurp("$WEB$rel"), $magic{$format}, '... a zacatek souboru');
        }
    }

    # animovany GIF: jen prvni snimek
    my $p = probe($T->thumbnail('uploadfile/foto/anim.gif', w => 40));
    is($p->{'frames'}, 1, 'animovany GIF: miniatura ma jeden snimek');
    is(pixel($p, 5, 5), '1.0,0.0,0.0', '... a je to prvni (cerveny)');

    # pruhlednost
    $p = probe($T->thumbnail('uploadfile/foto/none.png', w => 32, format => 'jpeg'));
    is(pixel($p, 10, 10), '1.0,1.0,1.0', 'pruhledny PNG jako jpeg ma bile pozadi');
    $p = probe($T->thumbnail('uploadfile/foto/half.png', w => 32, format => 'jpeg'));
    is($p->{'matte'}, 0, 'polopruhledny PNG jako jpeg: bez pruhlednosti');
    like(pixel($p, 10, 10), qr/\A0\.[45],1\.0,0\.[45]\z/, '... barva smichana s bilou');
    is(probe($T->thumbnail('uploadfile/foto/half.png', w => 32))->{'matte'}, 1, 'polopruhledny PNG jako png: pruhlednost zustava');
  SKIP: {
        skip 'knihovna neumi WebP', 2 unless ($WEBP);
        is(probe($T->thumbnail('uploadfile/foto/half.png', w => 32, format => 'webp'))->{'matte'}, 1, 'polopruhledny PNG jako webp: pruhlednost zustava');
        is(probe($T->thumbnail('uploadfile/foto/alpha.webp', w => 20, format => 'png'))->{'matte'}, 1, 'pruhledny WebP jako png: pruhlednost zustava');
    }

    # orientace podle EXIF: zdroj 60x40 s orientaci 6 se zobrazuje jako 40x60
    $p = probe($T->thumbnail('uploadfile/foto/exif.jpg', w => 100));
    is($p->{'size'}, '40x60', 'EXIF orientace 6: miniatura je otocena');
    $p = probe($T->thumbnail('uploadfile/foto/exif.jpg', w => 20, h => 20));
    is($p->{'size'}, '13x20', '... a ramec se pocita z otoceneho obrazku');

    # barevny prostor a hloubka
    $p = probe($T->thumbnail('uploadfile/foto/cmyk.jpg', w => 20));
    is($p->{'space'}, 'sRGB', 'CMYK JPEG: miniatura je v sRGB');
    is(pixel($p, 5, 5), '1.0,0.0,0.0', '... a barva zustala cervena');
    is(ord(substr(slurp("${FOTO}deep.png"), 24, 1)), 16, 'obrazek pro test: PNG se 16 bity na kanal');
    is(ord(substr(slurp($WEB . $T->thumbnail('uploadfile/foto/deep.png', w => 60)), 24, 1)), 8, '16bitovy PNG: miniatura ma 8 bitu na kanal');

    # metadata
    like(slurp("${FOTO}a.jpg"),    qr/TAJNY KOMENTAR 4711/, 'obrazek pro test: JPEG nese komentar');
    like(slurp("${FOTO}exif.jpg"), qr/Exif\0\0.*TAJNY POPISEK/s, 'obrazek pro test: JPEG nese EXIF s popiskem');
    like(slurp("${FOTO}note.png"), qr/tEXt.*TAJNY KOMENTAR 4711/s, 'obrazek pro test: PNG nese textovy blok');
    foreach my $format ('jpeg', 'png', ($WEBP ? ('webp') : ())) {
        my $out = slurp($WEB . $T->thumbnail('uploadfile/foto/a.jpg', w => 80, format => $format));
        unlike($out, qr/TAJNY/, "metadata: komentar JPEG neni v miniature ($format)");
        $out = slurp($WEB . $T->thumbnail('uploadfile/foto/exif.jpg', w => 30, format => $format));
        unlike($out, qr/TAJNY|Exif|eXIf|EXIF/, "metadata: EXIF neni v miniature ($format)");
        $out = slurp($WEB . $T->thumbnail('uploadfile/foto/note.png', w => 10, format => $format));
        unlike($out, qr/TAJNY|tEXt|tIME|date:/, "metadata: text PNG ani cas neni v miniature ($format)");
    }
    $p = probe($T->thumbnail('uploadfile/foto/a.jpg', w => 1600));
    ok(!$p->{'img'}->Get('comment'), 'metadata: miniatura stejne velikosti je nova kopie bez komentare');
}

# =====================================================================================================
# D. volby
# =====================================================================================================
{
    my $src  = 'uploadfile/foto/a.jpg';
    my $from = loglen();
    my @bad  = (
        [[], 'bez w a h'],
        [[w => 0],                 'w = 0'],
        [[w => -5],                'zaporne w'],
        [[w => 'abc'],             'w neni cislo'],
        [[w => '10 '],             'w s mezerou'],
        [[w => 1.5],               'w neni cele'],
        [[w => ''],                'prazdne w'],
        [[w => [10]],              'w jako pole'],
        [[w => 4001],              'w nad images.max_size'],
        [[h => 4001],              'h nad images.max_size'],
        [[w => 10, h => 0],        'h = 0'],
        [[w => 10, fit => 'fill'], 'neznamy fit'],
        [[w => 10, fit => 'cover'], 'cover bez h'],
        [[h => 10, fit => 'cover'], 'cover bez w'],
        [[w => 10, quality => 0],   'quality 0'],
        [[w => 10, quality => 101], 'quality 101'],
        [[w => 10, quality => 'x'], 'quality neni cislo'],
        [[w => 10, quality => 85.5], 'quality neni cela'],
        [[w => 10, quality => [85]], 'quality jako pole'],
        [[w => 10, format => 'gif'], 'format gif'],
        [[w => 10, format => 'jpg'], 'format jpg'],
        [[w => 10, format => 'svg'], 'format svg'],
        [[w => 10, format => 'JPEG'], 'format velkymi pismeny'],
        [[w => 10, format => ['png']], 'format jako pole'],
        [[w => 10, width => 20],    'neznama volba'],
        [[w => 10, 'crop'],         'lichy pocet argumentu'],
    );
    my $before = scalar(thumbs());
    foreach my $b (@bad) {
        my ($r, $why) = do { no warnings; try('thumbnail', $src, @{$b->[0]}) };
        ok(!defined($r) && defined($why) && $why eq 'bad_option', "volby: $b->[1] -> undef a 'bad_option'");
    }
    is(scalar(thumbs()), $before, 'volby: neplatna volba nic nezapise');
    my $log = logtail($from);
    like($log, qr/\[W\][^\n]*Images: thumbnail: volba w musi byt cele cislo 1 - 4000 \(4001\) \[bad_option\]/, 'volby: zaznam [W] s hodnotou a rozsahem');
    unlike($log, qr/\[E\]/, 'volby: neplatna volba neni chyba [E]');

    my ($r, $why) = try('thumbnail', 'uploadfile/foto/neni.jpg', w => 0);
    is($why, 'bad_option', 'volby se overuji driv nez zdroj');

    ok(defined($T->thumbnail($src, w => 4000, h => 4000)), 'w = h = images.max_size projde');
    ok(defined($T->thumbnail($src, w => '0040')), 'w s uvodnimi nulami je cislo');
    is($T->thumbnail($src, w => '0040'), $T->thumbnail($src, w => 40), '... a stejna miniatura jako w => 40');
    is($T->thumbnail($src, w => 40, h => undef, fit => undef, quality => undef, format => undef), $T->thumbnail($src, w => 40), 'volba s hodnotou undef = nezadana');
    {
        local $C->{'images'}->{'max_size'} = 100;
        ($r, $why) = try('thumbnail', $src, w => 101);
        is($why, 'bad_option', 'images.max_size = 100: w = 101 neprojde');
        ok(defined($T->thumbnail($src, w => 100)), '... w = 100 ano');
        local $C->{'images'}->{'max_size'} = 'hodne';
        ok(defined($T->thumbnail($src, w => 4000)), 'neplatne images.max_size -> vychozi 4000');
    }

    # kvalita
    my %len;
    foreach my $format ('jpeg', ($WEBP ? ('webp') : ())) {
        foreach my $q (1, 100) {
            my $rel = $T->thumbnail('uploadfile/foto/deep.png', w => 120, quality => $q, format => $format);
            ok(defined($rel), "quality $q ($format) projde");
            $len{$format}->{$q} = -s "$WEB$rel";
        }
        cmp_ok($len{$format}->{1}, '<', $len{$format}->{100}, "quality 1 dava mensi soubor nez 100 ($format)");
    }
    is($T->thumbnail($src, w => 50, quality => 85), $T->thumbnail($src, w => 50), 'vychozi quality je images.quality (85)');
    isnt($T->thumbnail($src, w => 50, quality => 84), $T->thumbnail($src, w => 50), 'jina quality = jina miniatura');
    {
        local $C->{'images'}->{'quality'} = 40;
        is($T->thumbnail($src, w => 50, quality => 40), $T->thumbnail($src, w => 50), 'images.quality = 40 meni vychozi hodnotu');
        local $C->{'images'}->{'quality'} = 0;
        is($T->thumbnail($src, w => 50, quality => 85), $T->thumbnail($src, w => 50), 'neplatne images.quality -> 85');
    }
    is($T->thumbnail('uploadfile/foto/rgb.png', w => 50, quality => 10), $T->thumbnail('uploadfile/foto/rgb.png', w => 50, quality => 90), 'png je bezeztratove: quality miniaturu nemeni');
}

# =====================================================================================================
# E. cache
# =====================================================================================================
wipe();
{
    my $src = 'uploadfile/foto/a.jpg';
    my $id  = src_id($src);
    is(length($id), 32, 'otisk cesty zdroje ma 32 znaku');

    my $old = umask(077);
    my $rel = $T->thumbnail($src, w => 200, h => 100, fit => 'cover', quality => 70, format => 'png');
    umask($old);
    like($rel, qr{\Auploadfile/thumbs/[0-9a-f]{2}/[0-9a-f]{64}\.png\z}, 'cesta miniatury: adresar cache, dva znaky, 64 sestnactkovych cislic, pripona');
    is($rel, 'uploadfile/thumbs/' . substr($id, 0, 2) . "/$id" . substr($rel, -36), 'nazev zacina otiskem skutecne cesty zdroje, adresar jeho prvnimi dvema znaky');
    my @st = stat("${WEB}uploadfile/foto/a.jpg");
    is(substr($rel, -36, 32), substr(sha256_hex(join("\0", Cwd::realpath("${FOTO}a.jpg"), $st[9], $st[7], 200, 100, 'cover', 0, 'png')), 0, 32), 'druha pulka nazvu = otisk cesty, casu zmeny, velikosti a voleb');
    is(sprintf('%04o', (stat("$WEB$rel"))[2] & 07777), '0644', 'soubor miniatury ma prava 0644 (i s umask 077)');
    is(sprintf('%04o', (stat($DIR))[2] & 07777), '0755', 'adresar cache ma prava 0755');
    is(sprintf('%04o', (stat($DIR . substr($id, 0, 2)))[2] & 07777), '0755', 'podadresar ma prava 0755');
    is_deeply([glob("${DIR}*/.*.tmp")], [], 'po zapisu nezustal docasny soubor');

    # opakovane volani: soubor se neprepisuje a zdroj se nedekoduje
    my @one = stat("$WEB$rel");
    {
        no warnings 'redefine';
        local *Image::Magick::Read = sub { die "zdroj se nema dekodovat\n" };
        my ($again, $why) = try('thumbnail', $src, w => 200, h => 100, fit => 'cover', quality => 70, format => 'png');
        is($again, $rel, 'druhe volani vraci tutez cestu bez dekodovani zdroje');
        is($why, undef, '... bez chyby');
    }
    my @two = stat("$WEB$rel");
    is("$two[1] $two[9] $two[7]", "$one[1] $one[9] $one[7]", '... a soubor je tentyz (inode, cas zmeny, velikost)');
    is($T->thumbnail("${FOTO}a.jpg", w => 200, h => 100, fit => 'cover', quality => 70, format => 'png'), $rel, 'absolutni cesta zdroje = tataz miniatura');
    is($T->thumbnail('uploadfile//foto/./a.jpg', w => 200, h => 100, fit => 'cover', quality => 70, format => 'png'), $rel, 'jiny zapis teze cesty = tataz miniatura');

    # cas posledniho pouziti se obnovuje nejvys jednou denne
    my $now = time();
    utime($now - 3600, $now - 3600, "$WEB$rel");
    $T->thumbnail($src, w => 200, h => 100, fit => 'cover', quality => 70, format => 'png');
    is((stat("$WEB$rel"))[9], $now - 3600, 'pouziti hodinu po poslednim zaznamu cas nemeni');
    utime($now - 2 * 86400, $now - 2 * 86400, "$WEB$rel");
    $T->thumbnail($src, w => 200, h => 100, fit => 'cover', quality => 70, format => 'png');
    cmp_ok((stat("$WEB$rel"))[9], '>=', $now, 'pouziti po vice nez dni cas obnovi');
    is((stat("$WEB$rel"))[1], $one[1], '... soubor se pritom neprepisuje');

    # jine volby = jiny soubor ve stejnem adresari
    my %seen = ($rel => 1);
    foreach my $o ([w => 200, h => 100, fit => 'cover', quality => 70], [w => 200, h => 100, fit => 'cover', quality => 71], [w => 200, h => 100],
                   [w => 200], [h => 100], [w => 201, h => 100, fit => 'cover', quality => 70, format => 'png']) {
        my $other = $T->thumbnail($src, @{$o});
        ok(!$seen{$other}, 'jine volby = jina miniatura (' . join(' ', @{$o}) . ')');
        $seen{$other} = 1;
        is(substr($other, 0, 53), substr($rel, 0, 53), '... se stejnym zacatkem nazvu ve stejnem adresari');
    }
    is(scalar(thumbs()), 7, 'v cache je 7 miniatur jednoho zdroje');

    # zmena zdroje = nova miniatura
    my $copy = 'uploadfile/foto/change.png';
    put("$WEB$copy", make(w => 50, h => 40, fmt => 'png', spec => 'canvas:red'));
    utime($now - 500, $now - 500, "$WEB$copy");
    my $first = $T->thumbnail($copy, w => 20);
    is(pixel(probe($first), 3, 3), '1.0,0.0,0.0', 'zmena zdroje: prvni miniatura je cervena');
    put("$WEB$copy", make(w => 50, h => 40, fmt => 'png', spec => 'canvas:blue'));
    utime($now - 400, $now - 400, "$WEB$copy");
    my $second = $T->thumbnail($copy, w => 20);
    isnt($second, $first, 'zmena zdroje (cas zmeny): jina cesta miniatury');
    is(pixel(probe($second), 3, 3), '0.0,0.0,1.0', '... s novym obsahem');
    ok(-f "$WEB$first", '... stara miniatura zustava do purge nebo cleanup');
    is(substr($second, 0, 53), substr($first, 0, 53), '... obe patri temuz zdroji');

    # symbolicky odkaz uvnitr webu = tentyz zdroj
    symlink("${FOTO}a.jpg", "${FOTO}odkaz.jpg") or die "symlink: $!";
    is($T->thumbnail('uploadfile/foto/odkaz.jpg', w => 200), $T->thumbnail($src, w => 200), 'symbolicky odkaz uvnitr webu: miniatura skutecneho souboru');

    # vychozi adresar bez sekce images
    {
        delete(local $C->{'images'});
        like($T->thumbnail($src, w => 33), qr{\Auploadfile/thumbs/}, 'bez sekce images: vychozi adresar uploadfile/thumbs/');
    }
    {
        local $C->{'images'}->{'dir'} = 'uploadfile/cache/mini';
        my $moved = $T->thumbnail($src, w => 33);
        like($moved, qr{\Auploadfile/cache/mini/[0-9a-f]{2}/[0-9a-f]{64}\.jpg\z}, 'images.dir: jiny adresar (koncove lomitko se doplni)');
        ok(-f "$WEB$moved", '... miniatura v nem lezi');
        is(sprintf('%04o', (stat("${WEB}uploadfile/cache"))[2] & 07777), '0755', '... a zalozene adresare maji prava 0755');
    }
}

# =====================================================================================================
# F. purge a cleanup
# =====================================================================================================
wipe();
{
    my @a = map { $T->thumbnail('uploadfile/foto/a.jpg', w => $_) } (10, 20, 30);
    push(@a, $T->thumbnail('uploadfile/foto/a.jpg', w => 10, format => 'png'));
    my @b = map { $T->thumbnail('uploadfile/foto/rgb.png', w => $_) } (10, 20);
    is(scalar(thumbs()), 6, 'purge: v cache je 6 miniatur dvou zdroju');

    is($T->purge('uploadfile/foto/a.jpg'), 4, 'purge: vraci pocet smazanych miniatur zdroje');
    is($T->error(), undef, '... bez chyby');
    is(scalar(grep { -e "$WEB$_" } @a), 0, '... vsechny velikosti a formaty jsou pryc');
    is(scalar(grep { -e "$WEB$_" } @b), 2, '... miniatury jineho zdroje zustaly');
    is($T->purge('uploadfile/foto/a.jpg'), 0, 'purge: podruhe 0');
    is($T->purge('uploadfile/foto/tiny.png'), 0, 'purge: zdroj bez miniatur 0');
    ok(defined($T->thumbnail('uploadfile/foto/a.jpg', w => 10)), 'po purge se miniatura vyrobi znovu');

    # dva zdroje, jejichz miniatury lezi ve stejnem podadresari cache: purge maze jen miniatury sveho zdroje
    my (%first, @pair);
    foreach my $n (1 .. 2000) {
        my $aa = substr(sha256_hex("${FOTO}par/$n.png"), 0, 2);
        if (defined($first{$aa})) { @pair = ($first{$aa}, $n); last; }
        $first{$aa} = $n;
    }
    put("${FOTO}par/$_.png", slurp("${FOTO}tiny.png")) foreach (@pair);
    my @p = map { $T->thumbnail("uploadfile/foto/par/$_.png", w => 2) } @pair;
    is(substr($p[0], 0, 21), substr($p[1], 0, 21), 'purge: miniatury dvou zdroju ve stejnem podadresari cache');
    is($T->purge("uploadfile/foto/par/$pair[0].png"), 1, '... purge prvniho zdroje smaze jednu miniaturu');
    ok(!-e "$WEB$p[0]" && -e "$WEB$p[1]", '... a miniatura druheho zdroje zustala');

    # zdroj uz neexistuje
    put("${FOTO}album/x.png", slurp("${FOTO}rgb.png"));
    put("${FOTO}album/y.png", slurp("${FOTO}rgb.png"));
    my $x = $T->thumbnail('uploadfile/foto/album/x.png', w => 10);
    my $y = $T->thumbnail('uploadfile/foto/album/y.png', w => 10);
    unlink("${FOTO}album/x.png");
    is($T->purge('uploadfile/foto/album/x.png'), 1, 'purge: po smazani zdroje');
    ok(!-e "$WEB$x", '... miniatura je pryc');
    remove_tree("${FOTO}album");
    is($T->purge('uploadfile/foto/album/y.png'), 1, 'purge: po smazani celeho adresare zdroje');
    ok(!-e "$WEB$y", '... miniatura je pryc');
    is($T->purge('uploadfile/foto/neni/nikdy/nebyl.png'), 0, 'purge: neznamy zdroj 0');

    my ($r, $why) = try('purge', '/etc/passwd');
    ok(!defined($r) && $why eq 'outside', "purge: cesta mimo web -> undef a 'outside'");
    ($r, $why) = try('purge', 'uploadfile/../conf/web.conf');
    ok(!defined($r) && $why eq 'outside', "purge: cesta s '..' -> undef a 'outside'");
    ($r, $why) = try('purge', undef);
    ok(!defined($r) && $why eq 'not_found', "purge: bez cesty -> undef a 'not_found'");
    {
        local $C->{'images'}->{'dir'} = 'uploadfile/jinde/';
        is($T->purge('uploadfile/foto/a.jpg'), 0, 'purge: adresar cache jeste neexistuje -> 0');
    }
}

wipe();
{
    my $day = 86400;
    my $now = time();
    my %age = (10 => 0, 20 => 29, 30 => 30.5, 40 => 31.5, 50 => 400);
    my %rel = map { $_ => $T->thumbnail('uploadfile/foto/a.jpg', w => $_) } sort keys %age;
    utime($now - $age{$_} * $day, $now - $age{$_} * $day, $WEB . $rel{$_}) foreach (keys %age);

    my $sub = $DIR . substr(src_id('uploadfile/foto/a.jpg'), 0, 2) . '/';
    my $tmp = '.' . ('a' x 64) . '.jpg.123.456.tmp';
    put("${sub}$tmp",        'rozepsany soubor');
    put("${sub}.${tmp}",     'cizi skryty soubor');
    put("${sub}poznamka.txt", 'cizi soubor');
    put("${sub}" . ('b' x 64) . '.gif', 'cizi pripona');
    put("${DIR}README",      'cizi soubor');
    put("${DIR}cizi/" . ('c' x 64) . '.jpg', 'cizi adresar');
    utime($now - 400 * $day, $now - 400 * $day, "${sub}poznamka.txt", "${sub}.${tmp}", "${sub}" . ('b' x 64) . '.gif', "${DIR}README", "${DIR}cizi/" . ('c' x 64) . '.jpg');

    is($T->cleanup(), 2, 'cleanup: vychozi images.cleanup_days = 30 smaze miniatury nepouzite dele nez 31 dni');
    is($T->error(), undef, '... bez chyby');
    is(join(' ', map { (-e $WEB . $rel{$_}) ? 1 : 0 } sort keys %age), '1 1 1 0 0', '... dnesni, 29 a 30,5 dne stara zustala; 31,5 a 400 dni je pryc');
    ok(-e "${sub}$tmp", 'cleanup: cerstvy docasny soubor zustava');
    utime($now - 7200, $now - 7200, "${sub}$tmp");
    is($T->cleanup(), 0, 'cleanup: docasny soubor se do poctu nepocita');
    ok(!-e "${sub}$tmp", '... ale dve hodiny stary je pryc');

    is($T->cleanup(29), 1, 'cleanup(29): miniatura stara 30,5 dne');
    is($T->cleanup(28), 1, 'cleanup(28): miniatura stara 29 dni');
    is($T->cleanup(1),  0, 'cleanup(1): dnesni miniatura zustava');
    {
        local $C->{'images'}->{'cleanup_days'} = 0;
        is($T->cleanup(), 1, 'cleanup s images.cleanup_days = 0: vsechny miniatury');
    }
    is(scalar(grep { /\/[0-9a-f]{64}\.(?:jpg|png|webp)\z/ } grep { !/\/cizi\// } thumbs()), 0, '... cache je prazdna');
    ok(-e "${sub}poznamka.txt" && -e "${sub}.${tmp}" && -e "${sub}" . ('b' x 64) . '.gif' && -e "${DIR}README" && -e "${DIR}cizi/" . ('c' x 64) . '.jpg',
        'cleanup: cizi soubory a adresare v cache necha byt');

    $T->thumbnail('uploadfile/foto/a.jpg', w => 10);
    is($T->cleanup(0), 1, 'cleanup(0): smaze i prave vyrobenou miniaturu');

    foreach my $bad ('abc', -1, 1.5, 36501, '', [1], '7 ') {
        my ($r, $why) = try('cleanup', $bad);
        ok(!defined($r) && $why eq 'bad_option', "cleanup: neplatny pocet dni -> undef a 'bad_option'");
    }
    {
        local $C->{'images'}->{'dir'} = 'uploadfile/jinde/';
        is($T->cleanup(0), 0, 'cleanup: adresar cache jeste neexistuje -> 0');
    }
}

# =====================================================================================================
# G. bezpecnost
# =====================================================================================================
wipe();
{
    my $jpeg = slurp("${FOTO}small.jpg");
    my $OUT  = "$TMP/venku";
    put("$OUT/tajne.jpg", $jpeg);
    symlink("$OUT/tajne.jpg", "${FOTO}ven.jpg")  or die "symlink: $!";
    symlink($OUT,             "${FOTO}venku")    or die "symlink: $!";
    symlink("${FOTO}neni.jpg", "${FOTO}visi.jpg") or die "symlink: $!";

    my $from = loglen();
    my @path = (
        [undef,                                   'not_found', 'undef'],
        ['',                                      'not_found', 'prazdna cesta'],
        [['a.jpg'],                               'not_found', 'pole misto cesty'],
        ['uploadfile/foto/neni.jpg',              'not_found', 'soubor neexistuje'],
        ['uploadfile/neni/a.jpg',                 'not_found', 'adresar neexistuje'],
        ['uploadfile/foto',                       'not_found', 'adresar'],
        ['uploadfile/foto/',                      'not_found', 'adresar s lomitkem'],
        ['.',                                     'not_found', 'adresar webu'],
        ['uploadfile/foto/visi.jpg',              'not_found', 'symbolicky odkaz na neexistujici soubor'],
        ['uploadfile/foto/a.jpg/x',               'not_found', 'cesta skrz soubor'],
        ['../venku/tajne.jpg',                    'outside',   "'..' na zacatku"],
        ['uploadfile/../uploadfile/foto/a.jpg',   'outside',   "'..' uprostred (i kdyz vede zpet do webu)"],
        ['uploadfile/foto/..',                    'outside',   "'..' na konci"],
        ["$OUT/tajne.jpg",                        'outside',   'absolutni cesta mimo web'],
        ['/etc/passwd',                           'outside',   '/etc/passwd'],
        ['/neni/adresar/x.jpg',                   'outside',   'absolutni cesta mimo web, ktera neexistuje'],
        ['uploadfile/foto/ven.jpg',               'outside',   'symbolicky odkaz na soubor mimo web'],
        ['uploadfile/foto/venku/tajne.jpg',       'outside',   'symbolicky odkaz na adresar mimo web'],
        ["uploadfile/foto/a.jpg\0",               'outside',   'nulovy bajt na konci'],
        ["uploadfile/foto/a.jpg\0.png",           'outside',   'nulovy bajt uprostred'],
        ["uploadfile/foto/a.jpg\n",               'outside',   'novy radek'],
        ["uploadfile/foto/\x1B[31ma.jpg",         'outside',   'ridici znak'],
        ["uploadfile/foto/a\x7F.jpg",             'outside',   'znak DEL'],
    );
    foreach my $c (@path) {
        my ($path, $want, $name) = @{$c};
        foreach my $call (['info'], ['thumbnail', w => 20]) {
            my ($method, @opt) = @{$call};
            my ($r, $why) = try($method, $path, @opt);
            ok(!defined($r) && defined($why) && $why eq $want, "cesta: $name -> $method vraci undef a '$want'") or diag(defined($why) ? $why : 'undef');
        }
    }
    is(scalar(thumbs()), 0, 'cesta: odmitnuty zdroj nic nezapise');
    my $log = logtail($from);
    unlike($log, qr/\[E\]/, 'cesta: odmitnuty zdroj neni chyba [E]');
    like($log, qr/\[W\][^\n]*Images: soubor uploadfile\/foto\/ven\.jpg lezi mimo adresar webu a images\.roots \[outside\]/, 'cesta: zaznam [W] s cestou a duvodem');
    like($log, qr/\[W\][^\n]*Images: cesta uploadfile\/foto\/a\.jpg\\n obsahuje ridici znak/, 'cesta: ridici znak je v logu zapsany na jednom radku');

    # roura misto souboru: nesmi zablokovat proces
  SKIP: {
        skip 'rouru nejde zalozit', 2 unless (POSIX::mkfifo("${FOTO}roura.jpg", 0644));
        my ($r, $why);
        my $ok = eval { local $SIG{ALRM} = sub { die "blokuje\n" }; alarm(10); ($r, $why) = try('info', 'uploadfile/foto/roura.jpg'); alarm(0); 1 };
        alarm(0);
        ok($ok, 'roura misto souboru: cteni neblokuje');
        ok(!defined($r) && defined($why) && $why eq 'not_found', "... a vraci undef a 'not_found'");
        unlink("${FOTO}roura.jpg");
    }

    # nazev souboru nesmi vybrat dekoder ani nic spustit
    my $marker = "$TMP/spusteno";
    my @names  = ('msl:evil.jpg', 'label:x', 'ephemeral:x.jpg', 'mvg:x.jpg', 'x.jpg[0]', 'x.jpg[10x10]', "|touch $TMP/spusteno;.jpg" =~ s{/}{_}gr, "|touch spusteno", '%d.jpg', '@seznam.jpg', '-resize', 'fd:0', 'a b.jpg', "p\x{159}\x{ed}loha.jpg", 'x.svg');
    foreach my $name (@names) {
        my $bytes = $name;
        utf8::encode($bytes) if (utf8::is_utf8($bytes));
        put("${FOTO}divne/$bytes", $jpeg);
        my ($i, $why) = try('info', "uploadfile/foto/divne/$name");
        is_deeply($i, {width => 64, height => 48, format => 'jpeg', bytes => length($jpeg)}, "nazev '" . ($name =~ s/[^\x20-\x7e]/?/gr) . "': info cte obsah souboru") or diag($why);
        my ($rel) = try('thumbnail', "uploadfile/foto/divne/$name", w => 16);
        my $p = probe($rel);
        is($p && "$p->{'magick'} $p->{'size'}", 'jpeg 16x12', '... a miniatura je z obsahu souboru');
        ok(-f "${FOTO}divne/$bytes", '... zdroj zustal na miste');
    }
    ok(!-e $marker && !-e "${FOTO}divne/spusteno" && !-e "${WEB}spusteno" && !-e 'spusteno', 'nazev s rourou nic nespustil');

    # obsah, ktery neni obrazek, v souboru s priponou obrazku
    my $png = slurp("${FOTO}rgb.png");
    my %fake = (
        'text.jpg'   => "Tohle neni obrazek.\n" x 20,
        'prazdny.jpg' => '',
        'svg.jpg'    => qq{<?xml version="1.0"?>\n<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="10" height="10" fill="red"/></svg>\n},
        'svg.png'    => qq{<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><image href="/etc/passwd"/></svg>\n},
        'pdf.jpg'    => "%PDF-1.4\n1 0 obj\n<< /Type /Catalog >>\nendobj\ntrailer\n<< /Root 1 0 R >>\n%%EOF\n",
        'ps.jpg'     => "%!PS-Adobe-3.0\n%%BoundingBox: 0 0 10 10\n(%pipe%touch $marker) (w) file\nshowpage\n",
        'mvg.jpg'    => "push graphic-context\nviewbox 0 0 10 10\nimage over 0,0 0,0 'label:\@/etc/passwd'\npop graphic-context\n",
        'msl.jpg'    => qq{<?xml version="1.0" encoding="UTF-8"?>\n<image>\n<read filename="${FOTO}a.jpg"/>\n<write filename="$marker"/>\n</image>\n},
        'html.png'   => "<html><body><script>alert(1)</script></body></html>\n",
        'bmp.jpg'    => "BM" . pack('VvvV', 70, 0, 0, 54) . pack('VVVvvVVVVVV', 40, 2, 2, 1, 24, 0, 16, 0, 0, 0, 0) . ("\xFF" x 16),
        'tiff.jpg'   => "II*\0" . pack('V', 8) . ("\0" x 64),
        'jen-hlavicka.jpg' => "\xFF\xD8\xFF" . ('smeti' x 200),
        'jen-zacatek.jpg'  => substr($jpeg, 0, 20),
        'bez-sof.jpg'      => "\xFF\xD8\xFF\xE0" . pack('n', 16) . "JFIF\0\1\1\0\0\1\0\1\0\0" . "\xFF\xDA" . pack('n', 8) . ("\0" x 6) . "\xFF\xD9",
        'jen-podpis.png'   => "\x89PNG\x0D\x0A\x1A\x0A",
        'bez-ihdr.png'     => "\x89PNG\x0D\x0A\x1A\x0A" . pack('N', 13) . 'tEXt' . ("\0" x 17),
        'bez-snimku.gif'   => "GIF89a" . pack('vvCCC', 10, 10, 0, 0, 0) . "\x3B",
        'smeti.gif'        => "GIF89a" . pack('vvCCC', 10, 10, 0, 0, 0) . "smeti" x 50,
        'riff.webp'        => "RIFF" . pack('V', 100) . "WAVEfmt " . ("\0" x 100),
        'kratky.webp'      => "RIFF" . pack('V', 12) . "WEBPVP8 " . pack('V', 4) . "\0\0\0\0",
    );
    foreach my $name (sort keys %fake) {
        put("${FOTO}klam/$name", $fake{$name});
        foreach my $call (['info'], ['thumbnail', w => 20]) {
            my ($method, @opt) = @{$call};
            my ($r, $why) = try($method, "uploadfile/foto/klam/$name", @opt);
            ok(!defined($r) && defined($why) && $why eq 'not_image', "obsah: $name -> $method vraci undef a 'not_image'") or diag(defined($why) ? $why : 'undef');
        }
    }
    ok(!-e $marker, 'obsah: skript v souboru s priponou obrazku se nevykonal');

    # hlavicka v poradku, data poskozena: info projde, miniatura ne
    put("${FOTO}klam/useknuty.png", substr($png, 0, 60));
    is_deeply([@{$T->info('uploadfile/foto/klam/useknuty.png')}{qw(width height)}], [300, 100], 'useknuty PNG: info cte jen hlavicku');
    my ($r, $why) = try('thumbnail', 'uploadfile/foto/klam/useknuty.png', w => 20);
    ok(!defined($r) && $why eq 'not_image', "useknuty PNG: thumbnail vraci undef a 'not_image'");
    put("${FOTO}klam/zamena.png", "\x89PNG\x0D\x0A\x1A\x0A" . pack('N', 13) . 'IHDR' . pack('NN', 64, 48) . "\x08\x02\x00\x00\x00" . substr($jpeg, 2));
    ($r, $why) = try('thumbnail', 'uploadfile/foto/klam/zamena.png', w => 20);
    ok(!defined($r) && $why eq 'not_image', 'hlavicka PNG a data JPEG: dekoder urcuje hlavicka, ne obsah');

    # knihovna dostava data z pameti s urcenym dekoderem a prvnim snimkem, nikdy nazev souboru
    {
        no warnings 'redefine';
        my @seen;
        my $read = Image::Magick->can('Read');
        local *Image::Magick::Read = sub { push(@seen, join(' ', scalar(@_) - 1, $_[1], $_[0]->Get('filename'))); return $read->(@_); };
        my @files = ('small.jpg', 'tiny.png', 'anim.gif', ($WEBP ? ('photo.webp') : ()));
        my @made  = grep { defined($_) } map { $T->thumbnail("uploadfile/foto/$_", w => 9) } @files;
        is(scalar(@made), scalar(@files), 'dekoder: miniatury ctyr formatu vznikly');
        is_deeply(\@seen, ['2 blob jpeg:[0]', '2 blob png:[0]', '2 blob gif:[0]', ($WEBP ? ('2 blob webp:[0]') : ())],
            'dekoder: Read dostava jen data (blob) a dekoder s prvnim snimkem urcuje format z hlavicky');
    }

    put("${FOTO}klam/pul.jpg", substr(slurp("${FOTO}a.jpg"), 0, int((-s "${FOTO}a.jpg") / 2)));
    ($r, $why) = try('thumbnail', 'uploadfile/foto/klam/pul.jpg', w => 20);
    ok((defined($r) ? ($r =~ /\.jpg\z/) : ($why eq 'not_image')), 'napul nahrany JPEG: miniatura z nactene casti nebo not_image, nikdy vyjimka');

    like(logtail($from), qr/\[W\][^\n]*Images: uploadfile\/foto\/klam\/text\.jpg neni JPEG, PNG, GIF ani WebP \[not_image\]/, 'obsah: zaznam [W]');
    unlike(logtail($from), qr/\[E\]/, 'obsah: spatny obrazek neni chyba [E]');
    unlike(logtail($from), qr/Tohle neni obrazek|alert\(1\)/, 'obsah: data souboru se do logu nepisi');

  SKIP: {
        skip 'knihovna neumi WebP', 4 unless ($WEBP);
        foreach my $call (['info'], ['thumbnail', w => 20]) {
            my ($method, @opt) = @{$call};
            my $at = loglen();
            my ($x, $w) = try($method, 'uploadfile/foto/anim.webp', @opt);
            ok(!defined($x) && defined($w) && $w eq 'not_image', "animovany WebP: $method vraci undef a 'not_image'");
            like(logtail($at), qr/\[W\][^\n]*animovany WebP neni podporovan/, '... s duvodem v logu');
        }
    }
}

# =====================================================================================================
# H. limity
# =====================================================================================================
wipe();
{
    my $size = -s "${FOTO}a.jpg";
    {
        local $C->{'images'}->{'max_bytes'} = $size - 1;
        my $from = loglen();
        my ($r, $why) = try('thumbnail', 'uploadfile/foto/a.jpg', w => 20);
        ok(!defined($r) && $why eq 'too_large', "max_bytes o bajt mensi nez soubor: undef a 'too_large'");
        like(logtail($from), qr/\[W\][^\n]*Images: uploadfile\/foto\/a\.jpg ma $size bajtu, limit images\.max_bytes je @{[$size - 1]} \[too_large\]/, '... zaznam [W] s velikosti a limitem');
        is($T->info('uploadfile/foto/a.jpg')->{'bytes'}, $size, '... info limit nehlida');
        local $C->{'images'}->{'max_bytes'} = $size;
        ok(defined($T->thumbnail('uploadfile/foto/a.jpg', w => 20)), 'max_bytes = velikost souboru: projde');
        local $C->{'images'}->{'max_bytes'} = 1;
        is($T->thumbnail('uploadfile/foto/a.jpg', w => 20), undef, 'limit plati i pro miniaturu, ktera uz v cache je');
        local $C->{'images'}->{'max_bytes'} = '20M';
        ok(defined($T->thumbnail('uploadfile/foto/a.jpg', w => 21)), 'neplatne images.max_bytes -> vychozi 20971520');
    }

    {
        local $C->{'images'}->{'max_pixels'} = 5999999;
        my $from = loglen();
        my ($r, $why) = try('thumbnail', 'uploadfile/foto/big.jpg', w => 20);
        ok(!defined($r) && $why eq 'too_large', "max_pixels o pixel mensi nez 3000x2000: undef a 'too_large'");
        like(logtail($from), qr/\[W\][^\n]*big\.jpg ma 3000x2000 px, limit images\.max_pixels je 5999999 \[too_large\]/, '... zaznam [W] s rozmery a limitem');
        is($T->info('uploadfile/foto/big.jpg')->{'width'}, 3000, '... info limit nehlida');
        local $C->{'images'}->{'max_pixels'} = 6000000;
        is(probe($T->thumbnail('uploadfile/foto/big.jpg', w => 30))->{'size'}, '30x20', 'max_pixels = 3000x2000: projde');
    }
    is(probe($T->thumbnail('uploadfile/foto/big.jpg', w => 300, h => 100, fit => 'cover'))->{'size'}, '300x100', 'velky JPEG (dekodovany zmenseny): cover');
    is(probe($T->thumbnail('uploadfile/foto/big.jpg', w => 2999))->{'size'}, '2999x1999', 'velky JPEG: miniatura skoro stejne velikosti');

    # hlavicka slibuje obrovsky obrazek: odmitne se pred dekodovanim
    put("${FOTO}bomba.png", "\x89PNG\x0D\x0A\x1A\x0A" . pack('N', 13) . 'IHDR' . pack('NN', 60000, 60000) . "\x08\x02\x00\x00\x00" . ("\0" x 64));
    put("${FOTO}bomba.gif", "GIF89a" . pack('vvCCC', 10, 10, 0x80, 0, 0) . ("\x00\x00\x00" . "\xFF\xFF\xFF") . "\x2C" . pack('vvvvC', 0, 0, 65535, 65535, 0) . "\x02\x02\x4C\x01\x00\x3B");
    foreach my $file ('bomba.png', 'bomba.gif') {
        no warnings 'redefine';
        local *Image::Magick::Read = sub { die "obrazek nad limit se nema dekodovat\n" };
        my ($r, $why) = try('thumbnail', "uploadfile/foto/$file", w => 20);
        ok(!defined($r) && $why eq 'too_large', "$file s obrovskymi rozmery v hlavicce: 'too_large' bez dekodovani");
    }
    is_deeply([@{$T->info('uploadfile/foto/bomba.png')}{qw(width height)}], [60000, 60000], 'info vraci rozmery z hlavicky');

    # GIF s 200000 snimky: cte se jen prvni
    put("${FOTO}snimky.gif", "GIF89a" . pack('vvCCC', 10, 10, 0x80, 0, 0) . ("\x00\x00\x00" . "\xFF\xFF\xFF") . (("\x2C" . pack('vvvvC', 0, 0, 1, 1, 0) . "\x02\x02\x4C\x01\x00") x 200000) . "\x3B");
    my $t0 = Time::HiRes::time();
    is_deeply([@{$T->info('uploadfile/foto/snimky.gif')}{qw(width height)}], [1, 1], 'GIF s 200000 snimky: info');
    my $p = probe($T->thumbnail('uploadfile/foto/snimky.gif', w => 10));
    is($p && "$p->{'frames'} $p->{'size'}", '1 1x1', 'GIF s 200000 snimky: miniatura prvniho snimku');
    cmp_ok(Time::HiRes::time() - $t0, '<', 10, '... bez prochazeni vsech snimku');

    # GIF ze samych rozsireni: pruchod hlavickou je omezeny
    put("${FOTO}rozsireni.gif", "GIF89a" . pack('vvCCC', 10, 10, 0, 0, 0) . ("\x21\xFE\x00" x 300000) . "\x2C" . pack('vvvvC', 0, 0, 1, 1, 0) . "\x02\x02\x4C\x01\x00\x3B");
    my ($r, $why) = try('info', 'uploadfile/foto/rozsireni.gif');
    ok(!defined($r) && $why eq 'not_image', 'GIF s 300000 rozsirenimi pred snimkem: not_image');

    # pojistka po dekodovani: obrazek vetsi, nez rikala hlavicka
    {
        no warnings 'redefine';
        local *Services::Images::Images::dimensions = sub { return (10, 10); };
        local $C->{'images'}->{'max_pixels'} = 1000;
        ($r, $why) = try('thumbnail', 'uploadfile/foto/rgb.png', w => 17);
        ok(!defined($r) && $why eq 'too_large', "obrazek po dekodovani vetsi nez max_pixels: 'too_large'");
    }

    # limit zdroju knihovny je take too_large
    foreach my $msg ('Exception 445: cache resources exhausted', 'Exception 400: time limit exceeded') {
        no warnings 'redefine';
        local *Image::Magick::Read = sub { return $msg; };
        ($r, $why) = try('thumbnail', 'uploadfile/foto/rgb.png', w => 18);
        ok(!defined($r) && $why eq 'too_large', "knihovna hlasi '$msg': 'too_large'");
    }
}

# =====================================================================================================
# I. selhani uloziste a knihovny
# =====================================================================================================
wipe();
{
    my $src = 'uploadfile/foto/a.jpg';

    # adresar cache nejde zalozit: v ceste lezi soubor
    put("${WEB}uploadfile/soubor", "soubor, ne adresar\n");
    {
        local $C->{'images'}->{'dir'} = 'uploadfile/soubor/thumbs/';
        $T->{'noticed'} = {};
        my $from = loglen();
        my ($r, $why) = try('thumbnail', $src, w => 20);
        ok(!defined($r) && $why eq 'failed', "adresar cache nejde zalozit: undef a 'failed' (zadna vyjimka)");
        ($r, $why) = try('thumbnail', $src, w => 21);
        ok(!defined($r) && $why eq 'failed', '... i pri dalsim volani');
        my @err = (logtail($from) =~ /\[E\][^\n]*Images: adresar cache [^\n]*uploadfile\/soubor\/ nejde zalozit[^\n]*\[failed\]/g);
        is(scalar(@err), 1, '... v logu je chyba [E] jednou, ne s kazdym volanim');
        is($T->purge($src),  0, 'purge nad nepouzitelnym adresarem cache: 0');
        is($T->cleanup(0),   0, 'cleanup nad nepouzitelnym adresarem cache: 0');
        is($T->info($src)->{'width'}, 1600, 'info uloziste nepotrebuje');
    }

    # podadresar cache nejde zalozit: misto nej lezi soubor
    {
        my $sub = $DIR . substr(src_id($src), 0, 2);
        put($sub, 'soubor');
        $T->{'noticed'} = {};
        my ($r, $why) = try('thumbnail', $src, w => 20);
        ok(!defined($r) && $why eq 'failed', "podadresar cache nejde zalozit: undef a 'failed'");
        unlink($sub);
        ok(defined($T->thumbnail($src, w => 20)), '... po odstraneni prekazky miniatura vznikne');
    }

    # adresar bez prava zapisu (root prava obchazi)
  SKIP: {
        skip 'test bezi jako root - prava adresare ho neomezi', 3 if ($> == 0);
        my $sub = $DIR . substr(src_id('uploadfile/foto/rgb.png'), 0, 2);
        make_path($sub);
        chmod(0555, $sub);
        $T->{'noticed'} = {};
        my $from = loglen();
        my ($r, $why) = try('thumbnail', 'uploadfile/foto/rgb.png', w => 20);
        ok(!defined($r) && $why eq 'failed', "adresar cache jen pro cteni: undef a 'failed'");
        like(logtail($from), qr/\[E\][^\n]*Images: soubor [^\n]* nejde zalozit/, '... chyba [E] v logu');
        chmod(0755, $sub);
        ok(defined($T->thumbnail('uploadfile/foto/rgb.png', w => 20)), '... po vraceni prav miniatura vznikne');
    }

    # neplatne images.dir
    foreach my $dir ('/tmp/thumbs/', '../thumbs/', 'uploadfile/../../x/', 'uploadfile/th umbs/', 'uploadfile/./x/', "uploadfile/th\numbs/", 'uploadfile/<b>/', '/') {
        local $C->{'images'}->{'dir'} = $dir;
        $T->{'noticed'} = {};
        my $from = loglen();
        my ($r, $why) = try('thumbnail', $src, w => 20);
        ok(!defined($r) && $why eq 'failed', 'neplatne images.dir (' . ($dir =~ s/\n/\\n/gr) . "): undef a 'failed'");
        like(logtail($from), qr/\[E\][^\n]*Images: conf images\.dir musi byt cesta od adresare webu/, '... s chybou [E] v logu');
        ($r, $why) = try('purge', $src);
        ok(!defined($r) && $why eq 'failed', '... purge take');
        ($r, $why) = try('cleanup', 0);
        ok(!defined($r) && $why eq 'failed', '... cleanup take');
    }
    ok(!-e '/tmp/thumbs' && !-e "$TMP/thumbs", 'neplatne images.dir: mimo web se nic nezalozilo');

    # knihovna chybi nebo selze
    {
        local $T->{'magick'} = 0;
        $T->{'noticed'} = {};
        my $from = loglen();
        my ($r, $why) = try('thumbnail', $src, w => 77);
        ok(!defined($r) && $why eq 'failed', "modul Image::Magick neni: nova miniatura undef a 'failed'");
        like(logtail($from), qr/\[E\][^\n]*Images: modul Image::Magick neni k dispozici \[failed\]/, '... s chybou [E] v logu');
        ok(defined($T->thumbnail($src, w => 20)), '... miniatura z cache se vraci dal');
        is($T->info($src)->{'format'}, 'jpeg', '... a info funguje');
    }
    {
        no warnings 'redefine';
        local *Image::Magick::Read = sub { die "necekana vyjimka knihovny\n" };
        $T->{'noticed'} = {};
        my ($r, $why) = try('thumbnail', $src, w => 78);
        ok(!defined($r) && defined($why) && $why eq 'failed', "vyjimka knihovny pri cteni obrazku: undef a 'failed', zadna vyjimka ven");
    }
    {
        no warnings 'redefine';
        local *Image::Magick::Read = sub { return ''; };
        my ($r, $why) = try('thumbnail', $src, w => 78);
        ok(!defined($r) && defined($why) && $why eq 'not_image', "dekoder nevrati zadny obrazek: undef a 'not_image'");
    }
    {
        no warnings 'redefine';
        local *Image::Magick::Read = sub { return 'Exception 420: no decode delegate for this image format'; };
        $T->{'noticed'} = {};
        my $from = loglen();
        my ($r, $why) = try('thumbnail', $src, w => 79);
        ok(!defined($r) && $why eq 'failed', "knihovna nema dekoder formatu: 'failed' (neni to vada obrazku)");
        like(logtail($from), qr/\[E\][^\n]*Images: uploadfile\/foto\/a\.jpg: Exception 420/, '... s chybou [E] v logu');
    }
    {
        no warnings 'redefine';
        local *Image::Magick::Resize = sub { die "necekana vyjimka knihovny\n" };
        $T->{'noticed'} = {};
        my ($r, $why) = try('thumbnail', $src, w => 80);
        ok(!defined($r) && $why eq 'failed', "vyjimka pri uprave obrazku: undef a 'failed'");
    }
    {
        no warnings 'redefine';
        local *Image::Magick::ImageToBlob = sub { return (); };
        $T->{'noticed'} = {};
        my ($r, $why) = try('thumbnail', $src, w => 81);
        ok(!defined($r) && $why eq 'failed', "knihovna vystupni format nezapise: undef a 'failed'");
    }
    is_deeply([glob("${DIR}*/.*.tmp")], [], 'po selhanich nezustal zadny docasny soubor');
    $T->{'noticed'} = {};

    # error() se s kazdym volanim nuluje
    $T->thumbnail('uploadfile/foto/neni.jpg', w => 10);
    is($T->error(), 'not_found', 'error() po neuspechu');
    $T->info($src);
    is($T->error(), undef, '... a po dalsim uspesnem volani undef');
}

# =====================================================================================================
# J. images.roots
# =====================================================================================================
wipe();
{
    my $EXT = "$TMP/archiv";
    put("$EXT/foto/z.png", slurp("${FOTO}rgb.png"));
    put("$TMP/vedle/v.png", slurp("${FOTO}rgb.png"));
    symlink("$EXT/foto", "${WEB}uploadfile/archiv") or die "symlink: $!";

    my ($r, $why) = try('thumbnail', 'uploadfile/archiv/z.png', w => 30);
    ok(!defined($r) && $why eq 'outside', "bez images.roots: zdroj pres odkaz mimo web je 'outside'");
    ($r, $why) = try('info', "$EXT/foto/z.png");
    ok(!defined($r) && $why eq 'outside', '... absolutni cesta take');

    {
        local $C->{'images'}->{'roots'} = [$EXT];
        my $rel = $T->thumbnail('uploadfile/archiv/z.png', w => 30);
        like($rel, qr{\Auploadfile/thumbs/[0-9a-f]{2}/[0-9a-f]{64}\.png\z}, 'images.roots (absolutni cesta): zdroj pres odkaz projde, miniatura je v cache webu');
        is($T->thumbnail("$EXT/foto/z.png", w => 30), $rel, '... absolutni cesta do korene = tentyz zdroj');
        is($T->info("$EXT/foto/z.png")->{'width'}, 300, '... info take');
        ($r, $why) = try('info', "$TMP/vedle/v.png");
        ok(!defined($r) && $why eq 'outside', '... jiny adresar mimo web zustava zakazany');
        ($r, $why) = try('info', "${EXT}x/foto/z.png");
        ok(!defined($r) && $why eq 'outside', '... adresar se stejnym zacatkem nazvu neni v koreni');
        is($T->purge("$EXT/foto/z.png"), 1, '... purge zdroje z korene');
    }
    {
        local $C->{'images'}->{'roots'} = ['../archiv/foto', 'neni/takovy', undef, ''];
        is($T->info('uploadfile/archiv/z.png')->{'width'}, 300, 'images.roots: cesta od adresare webu; neexistujici a prazdne polozky nevadi');
        ($r, $why) = try('info', "$TMP/vedle/v.png");
        ok(!defined($r) && $why eq 'outside', '... a nic dalsiho nepovoluji');
    }
    {
        local $C->{'images'}->{'roots'} = "neni/takovy , $EXT/foto";
        is($T->info('uploadfile/archiv/z.png')->{'width'}, 300, 'images.roots jako retezec oddeleny carkami');
    }
    {
        local $C->{'images'}->{'roots'} = [$EXT];
        ($r, $why) = try('info', "$EXT/foto/../../vedle/v.png");
        ok(!defined($r) && $why eq 'outside', "images.roots: '..' se odmita i v absolutni ceste");
    }
}

# =====================================================================================================
# K. cely engine a samostatny proces
# =====================================================================================================
wipe();
{
    my ($out, $err) = run_cgi($WEB, core => $ROOT, loglevel => 3, query => 'page=img&func=default');
    my $x = parse_response($out);
    is($x->{'status'}, 200, 'CGI: stranka se sluzbou Images -> 200') or diag($err);
    like($x->{'body'}, qr{\Ainfo=64x48/jpeg thumb=uploadfile/thumbs/[0-9a-f]{2}/[0-9a-f]{64}\.jpg loaded=001 bad=undef error=not_image\n\z},
        'CGI: info modul Image::Magick nenacita, nacte ho az vyroba miniatury') or diag($x->{'body'} . $err);
    unlike($err, qr/\[E\]/, 'CGI: bez chyby [E] v logu') or diag($err);
    like($err, qr/\[W\][^\n]*Images: conf\/web\.conf neni JPEG, PNG, GIF ani WebP \[not_image\]/, 'CGI: odmitnuty zdroj je v logu jako [W]');

    ($out, $err) = run_cgi($WEB, core => $ROOT, loglevel => 3, query => 'page=img&func=default');
    like(parse_response($out)->{'body'}, qr{ thumb=uploadfile/thumbs/[0-9a-f/]+\.jpg loaded=000 }, 'CGI: druhy request bere miniaturu z cache a modul Image::Magick vubec nenacte');
}

SKIP: {
    skip 'chybi /proc/self/status (pocet vlaken procesu)', 5 unless (-r '/proc/self/status');

    put("${FOTO}velky1.png", make(w => 3000, h => 2000, fmt => 'png'));
    put("${FOTO}velky2.jpg", make(w => 2000, h => 3000, fmt => 'jpeg', spec => 'plasma:fractal'));
    my $script = <<'SCRIPT';
use strict;
use warnings;
package T44::Conf;
sub new      { my ($c, $home) = @_; return bless {home => $home}, $c; }
sub getHome  { return $_[0]->{'home'}; }
sub getValue { return $_[3]; }
package T44::Log;
sub new     { return bless {}, shift; }
sub mask    { return $_[2]; }
sub warning { print "LOG W $_[1]\n"; }
sub error   { print "LOG E $_[1]\n"; }
package main;
require Services::Images::Images;
my $S = Services::Images::Images->new(T44::Conf->new($ARGV[0]), T44::Log->new());
print "loaded=" . ($INC{'Image/Magick.pm'} ? 1 : 0) . "\n";
my @r = ($S->thumbnail('uploadfile/foto/velky1.png', w => 900), $S->thumbnail('uploadfile/foto/velky2.jpg', w => 1500));
print "parent=" . join(',', map { defined($_) ? 'ok' : $S->error() } @r) . "\n";
open(my $f, '<', '/proc/self/status') or die;
my $status = do { local $/; <$f> };
print "threads=$1\n" if ($status =~ /^Threads:\s+(\d+)/m);
print "env=" . (defined($ENV{'MAGICK_THREAD_LIMIT'}) ? $ENV{'MAGICK_THREAD_LIMIT'} : 'undef') . "\n";
$| = 1;
my $pid = fork();
die "fork: $!" unless (defined($pid));
if ($pid == 0) {
    alarm(30);
    my $c = $S->thumbnail('uploadfile/foto/velky2.jpg', w => 1400);
    require POSIX;
    POSIX::_exit(defined($c) ? 0 : 4);
}
waitpid($pid, 0);
print "child=" . ($? >> 8) . "/" . ($? & 127) . "\n";
SCRIPT
    put("$TMP/samostatny.pl", $script);
    my $out = do {
        local %ENV = %ENV;
        delete(@ENV{qw(MAGICK_THREAD_LIMIT OMP_NUM_THREADS OMP_THREAD_LIMIT)});
        my $cmd = join(' ', map { "'$_'" } ($^X, "-I$ROOT", "$TMP/samostatny.pl", $WEB)) . ' 2>&1';
        `$cmd`;
    };
    like($out, qr/^loaded=0$/m,     'samostatny proces: po nacteni sluzby modul Image::Magick nacteny neni') or diag($out);
    like($out, qr/^parent=ok,ok$/m, 'samostatny proces: miniatury z 6 Mpx PNG a JPEG') or diag($out);
    like($out, qr/^threads=1$/m,    'samostatny proces: knihovna nezalozila dalsi vlakna') or diag($out);
    like($out, qr/^env=undef$/m,    'samostatny proces: prostredi procesu zustalo beze zmeny') or diag($out);
    like($out, qr/^child=0\/0$/m,   'samostatny proces: potomek po fork() vyrobi miniaturu (nezablokuje se)') or diag($out);
}

done_testing();
