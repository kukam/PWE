package Services::Images::Images;

=head1 NAME

Services::Images::Images - miniatury rastrovych obrazku (JPEG, PNG, GIF, WebP) s cache v souborech

=cut

use strict;
use Cwd ();
use Fcntl qw(:DEFAULT :mode);
use Digest::SHA qw(sha256_hex);

=head1 DESCRIPTION

    Sluzba vyrabi zmensene kopie obrazku modulem Image::Magick (zadny externi prikaz) a uklada je
    do adresare images.dir (vychozi uploadfile/thumbs/), odkud je vydava webserver. Hotova miniatura
    se pri dalsim volani jen najde podle nazvu - zdroj se nedekoduje, volani pri kazdem vykresleni
    stranky je levne.

    my $rel = $IMAGES->thumbnail('uploadfile/foto/a.jpg', w => 400, h => 300, fit => 'cover');
    my $i   = $IMAGES->info('uploadfile/foto/a.jpg');     # { width, height, format, bytes }
    $IMAGES->purge('uploadfile/foto/a.jpg');              # po smazani nebo vymene zdroje
    $IMAGES->cleanup();                                   # z cronu: miniatury, ktere nikdo nepouziva

    Zdroj je cesta od adresare webu (nebo absolutni cesta). Po vyhodnoceni symbolickych odkazu
    musi byt obycejnym souborem v adresari webu nebo v nekterem adresari z images.roots; cesta
    s '..', s ridicim znakem, adresar a zvlastni soubor se odmitnou.

    Zpracuji se jen JPEG, PNG, GIF (prvni snimek) a WebP (ne animovany). Format i rozmery se ctou
    z hlavicky souboru, ne z pripony, a knihovna ImageMagick dostava data z pameti vzdy s vyslovne
    urcenym dekoderem - nazev souboru ani jeho obsah nemuze vybrat jiny dekoder (SVG, MVG, MSL,
    PostScript, PDF). Zdroj vetsi nez images.max_bytes nebo images.max_pixels se nedekoduje.

    Soubor v cache: <images.dir>/<aa>/<32 znaku otisku cesty zdroje><32 znaku otisku varianty>.<pripona>.
    Otisk varianty je SHA-256 skutecne cesty, casu zmeny a velikosti zdroje a voleb; zmeneny zdroj
    ma proto novou miniaturu sam. Adresar <aa> jsou prvni dva znaky otisku cesty, takze vsechny
    miniatury jednoho zdroje lezi vedle sebe (purge).

    Zadna metoda neskonci vyjimkou kvuli obrazku nebo ulozisti: vraci undef, duvod da error()
    a do logu jde zaznam (spatny zdroj [W], uloziste a knihovna [E] nejvys jednou za minutu).

    Omezeni zdroju knihovny ImageMagick (pamet, cas, jedno vlakno) plati pro cely proces, tedy
    i pro kod webu, ktery Image::Magick pouziva sam.

=cut

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

# Pripona souboru v cache podle vystupniho formatu a vychozi vystupni format podle formatu zdroje.
my %EXT     = ('jpeg' => 'jpg',  'png' => 'png', 'webp' => 'webp');
my %DEFAULT = ('jpeg' => 'jpeg', 'png' => 'png', 'gif'  => 'png', 'webp' => 'webp');

# Cas posledniho pouziti miniatury (mtime souboru) se obnovuje nejvys jednou za tolik sekund.
my $TOUCH = 86400;

# Omezeni knihovny ImageMagick. Jedno vlakno: vlakna OpenMP by po fork() zablokovala potomka.
my @LIMITS     = (['memory-limit', '512MiB'], ['map-limit', '1GiB'], ['disk-limit', '1GiB'], ['thread-limit', 1]);
my $TIME_LIMIT = 60;    # sekund na jeden obrazek

=head2 B<[Public] new($conf,$log,$validate,$dbi,$entities,$user,$web)>

    Konstruktor sluzby (vola ho loader pri startu enginu). Sluzba nema zadny hook requestu
    a modul Image::Magick nacita az prvni vyroba miniatury - dokud ji nikdo nevola, nestoji nic.

=cut

sub new {
    my ($class, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI      = $dbi;
    $LOG      = $log;
    $WEB      = $web;
    $CONF     = $conf;
    $USER     = $user;
    $VALIDATE = $validate;
    $ENTITIES = $entities;

    my $self = {
        'error'      => undef,    # duvod posledniho neuspechu (viz error)
        'magick'     => undef,    # 1 = Image::Magick je nacteny, 0 = nacist nejde
        'time_limit' => 0,        # 1 = tato verze knihovny meri casovy limit pro kazdy obrazek zvlast
        'noticed'    => {},       # cas posledniho zaznamu [E] podle druhu (aby se log nezahltil)
    };

    bless $self, $class;
    return $self;
}

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
    require Libs::Config;
    require Libs::Log;
    require Libs::Validate;
    require Libs::MyDBI;
    require Libs::Entities;
    require Libs::User;
    require Libs::Web;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Libs::Web;
}

=head2 B<[Public] info($file)>

    Vraci udaje o obrazku z hlavicky souboru (nic se nedekoduje, knihovna se nenacita):

      { width => 1600, height => 1200, format => 'jpeg', bytes => 345678 }

    format je 'jpeg', 'png', 'gif' nebo 'webp'; rozmery jsou tak, jak jsou v souboru ulozene
    (bez otoceni podle EXIF), u GIF rozmery prvniho snimku. Limity images.max_bytes
    a images.max_pixels se tu nehlidaji. Pri neuspechu vraci undef a error() je 'not_found',
    'outside' nebo 'not_image'.

=cut

sub info {
    my ($self, $file) = @_;

    $self->{'error'} = undef;

    my $src = $self->openSource($file, 0);
    return undef unless ($src);

    my ($width, $height) = $self->dimensions($src);
    close($src->{'fh'});
    return $self->fail('not_image', "$src->{'path'}: " . ($src->{'why'} || 'hlavicku obrazku nejde precist')) unless ($width and $height);

    return {'width' => $width, 'height' => $height, 'format' => $src->{'format'}, 'bytes' => $src->{'size'}};
}

=head2 B<[Public] thumbnail($src, w => $px, h => $px, fit => 'contain', quality => 85, format => 'webp')>

    Vraci cestu miniatury od adresare webu (napr. uploadfile/thumbs/3f/3f0c...a1.jpg; jen znaky
    z images.dir, sestnactkove cislice a pevna pripona). Kdyz miniatura v cache neni, vyrobi ji.

      w, h     cilova sirka a vyska v pixelech, 1 az images.max_size; staci jedna z nich
      fit      'contain' (vychozi): obrazek se vejde do w x h, pomer stran zustava a mensi zdroj
               se nezvetsuje; 'cover': vysledek ma presne w x h, co presahuje, se orizne okolo
               stredu (potrebuje w i h; mensi zdroj se zvetsi)
      quality  1 az 100, vychozi images.quality; plati pro jpeg a webp, png je bezeztratove
      format   'jpeg', 'png' nebo 'webp'; vychozi podle zdroje (jpeg -> jpeg, png -> png,
               gif -> png, webp -> webp)

    Obrazek se otoci podle EXIF, prevede do sRGB (CMYK) a na 8 bitu, metadata (EXIF, komentare,
    profily) se odstrani. Pruhledny zdroj ukladany jako jpeg dostane bile pozadi.

    Pri neuspechu vraci undef a error() je 'bad_option' (neznama volba nebo hodnota mimo rozsah),
    'not_found', 'outside', 'not_image', 'too_large' (images.max_bytes, images.max_pixels, limit
    zdroju knihovny) nebo 'failed' (uloziste, knihovna).

=cut

sub thumbnail {
    my ($self, $path, %opt) = @_;

    $self->{'error'} = undef;

    my $o = $self->options(\%opt);
    return undef unless ($o);

    my $dir = $self->cacheDir();
    return undef unless (defined($dir));

    my $src = $self->openSource($path, 1);
    return undef unless ($src);

    my $format  = ($o->{'format'} || $DEFAULT{$src->{'format'}});
    my $quality = (($format eq 'png') ? 0 : $o->{'quality'});
    my $variant = join("\0", $src->{'real'}, $src->{'mtime'}, $src->{'size'}, $o->{'w'}, $o->{'h'}, $o->{'fit'}, $quality, $format);
    my $name    = $self->sourceHash($src->{'real'}) . substr(sha256_hex($variant), 0, 32);
    my $rel     = $dir . substr($name, 0, 2) . "/$name.$EXT{$format}";
    my $file    = $self->home() . $rel;

    my @st = stat($file);
    if (@st and -f _ and $st[7] > 0) {
        close($src->{'fh'});
        my $now = time();
        utime($now, $now, $file) if ($now - $st[9] >= $TOUCH);
        return $rel;
    }

    my $blob = $self->render($src, $o, $format, $quality);
    close($src->{'fh'});
    return undef unless (defined($blob));

    return undef unless ($self->store($rel, $blob));
    return $rel;
}

=head2 B<[Public] purge($src)>

    Smaze z cache vsechny miniatury zdroje $src (vsechny velikosti a formaty) a vrati jejich
    pocet. Zdroj uz nemusi existovat - volej ji po smazani nebo vymene obrazku. Cesta mimo
    adresar webu a images.roots vraci undef (error() 'outside'), necitelny adresar cache undef
    ('failed').

=cut

sub purge {
    my ($self, $path) = @_;

    $self->{'error'} = undef;

    my $real = $self->resolve($path, 1);
    return undef unless (defined($real));

    my $dir = $self->cacheDir();
    return undef unless (defined($dir));

    my $prefix = $self->sourceHash($real);
    my $sub    = $self->home() . $dir . substr($prefix, 0, 2) . '/';
    return 0 unless (-d $sub);

    my $dh;
    opendir($dh, $sub) or return $self->fail('failed', "adresar cache $sub nejde cist: $!", 'cache');
    my @names = grep { /\A\Q$prefix\E[0-9a-f]{32}\.(?:jpg|png|webp)\z/ } readdir($dh);
    closedir($dh);

    my $count = 0;
    foreach my $name (@names) {
        if    (unlink($sub . $name)) { $count++; }
        elsif (-e $sub . $name)      { $self->fail('failed', "miniaturu $sub$name nejde smazat", 'cache'); }
    }
    return $count;
}

=head2 B<[Public] cleanup($days)>

    Smaze miniatury, ktere nikdo nepouzil dele nez $days dni (vychozi images.cleanup_days, 30),
    a vrati jejich pocet. Pouziti se zaznamenava nejvys jednou denne, miniatura proto zmizi
    nejdriv po $days a nejpozdeji po $days + 1 dnech bez pouziti; 0 = smazat vsechny. Uklidi
    i zbytky nedokoncenych zapisu starsi nez hodinu. Neplatny pocet dni (cele cislo 0 - 36500)
    vraci undef ('bad_option'), necitelny adresar cache undef ('failed').

    Sluzba ji sama nevola - patri do akce spoustene z cronu.

=cut

sub cleanup {
    my ($self, $days) = @_;

    $self->{'error'} = undef;

    $days = $self->confInt('cleanup_days', 30, 0, 36500) unless (defined($days));
    return $self->fail('bad_option', "cleanup: pocet dni musi byt cele cislo 0 - 36500 (" . $LOG->mask(undef, $days) . ")")
      unless (!ref($days) and $days =~ /\A[0-9]{1,5}\z/ and $days <= 36500);

    my $dir = $self->cacheDir();
    return undef unless (defined($dir));
    $dir = $self->home() . $dir;
    return 0 unless (-d $dir);

    my $now = time();
    my $age = ($days ? ($days * 86400 + $TOUCH) : 0);

    my $top;
    opendir($top, $dir) or return $self->fail('failed', "adresar cache $dir nejde cist: $!", 'cache');
    my @subs = grep { /\A[0-9a-f]{2}\z/ } readdir($top);
    closedir($top);

    my $count = 0;
    foreach my $sub (sort @subs) {
        my @dst = lstat($dir . $sub);
        next unless (@dst and -d _);

        my $dh;
        opendir($dh, $dir . $sub) or next;
        my @names = readdir($dh);
        closedir($dh);

        foreach my $name (@names) {
            my $temp = (($name =~ /\A\.[0-9a-f]{64}\.(?:jpg|png|webp)\.[0-9]+\.[0-9]+\.tmp\z/) ? 1 : 0);
            next unless ($temp or $name =~ /\A[0-9a-f]{64}\.(?:jpg|png|webp)\z/);

            my $file = "$dir$sub/$name";
            my @st   = lstat($file);
            next unless (@st and -f _);
            next if ($now - $st[9] < ($temp ? 3600 : $age));

            if    (unlink($file)) { $count++ unless ($temp); }
            elsif (-e $file)      { $self->fail('failed', "miniaturu $file nejde smazat", 'cache'); }
        }
    }
    return $count;
}

=head2 B<[Public] error()>

    Duvod, proc posledni volani teto sluzby vratilo undef: 'not_found' (soubor neni nebo nejde
    cist), 'outside' (cesta mimo adresar webu a images.roots), 'not_image' (neni JPEG, PNG, GIF
    ani WebP, nebo je poskozeny), 'too_large', 'bad_option', 'failed'. Po uspesnem volani undef.

=cut

sub error {
    my $self = shift;
    return $self->{'error'};
}

=head2 B<[Private] fail($duvod,$text,$druh)>

    Zapamatuje duvod neuspechu pro error(), zapise zaznam do logu a vrati undef. 'failed' je
    chyba [E], pro dany $druh nejvys jednou za 60 sekund; ostatni duvody jsou [W].

=cut

sub fail {
    my ($self, $code, $text, $kind) = @_;

    $self->{'error'} = $code;

    if ($code ne 'failed') {
        $LOG->warning("Images: $text [$code]");
        return undef;
    }

    $kind = 'other' unless (defined($kind));
    my $now  = time();
    my $last = $self->{'noticed'}->{$kind};
    return undef if (defined($last) and ($now - $last) < 60 and ($now - $last) >= 0);
    $self->{'noticed'}->{$kind} = $now;

    $LOG->error("Images: $text [$code]");
    return undef;
}

=head2 B<[Private] confInt($klic,$vychozi,$min,$max)>

    Vraci cele cislo z conf images.<klic>; chybejici hodnota nebo hodnota mimo rozsah = vychozi.

=cut

sub confInt {
    my ($self, $key, $default, $min, $max) = @_;

    my $value = $CONF->getValue("images", $key, undef);
    return $default unless (defined($value) and !ref($value) and $value =~ /\A[0-9]{1,15}\z/);
    return $default if ($value < $min or (defined($max) and $value > $max));
    return $value + 0;
}

=head2 B<[Private] home()>

    Vraci adresar webu s koncovym lomitkem.

=cut

sub home {
    my $self = shift;

    my $home = $CONF->getHome();
    $home = './' unless (defined($home) and length($home));
    $home .= '/' unless ($home =~ m{/\z});
    return $home;
}

=head2 B<[Private] cacheDir()>

    Vraci adresar cache od adresare webu s koncovym lomitkem (conf images.dir, vychozi
    uploadfile/thumbs/). Cesta smi obsahovat jen znaky A-Z a-z 0-9 . _ - / a nesmi byt absolutni
    ani obsahovat '..' - vraci se v adrese miniatury. Jina hodnota = undef a 'failed'.

=cut

sub cacheDir {
    my $self = shift;

    my $dir = $CONF->getValue("images", "dir", undef);
    $dir = 'uploadfile/thumbs/' unless (defined($dir) and !ref($dir) and length($dir));
    $dir .= '/';
    $dir =~ s{/{2,}}{/}g;

    return $self->fail('failed', "conf images.dir musi byt cesta od adresare webu ze znaku A-Z a-z 0-9 . _ - / bez '..'", 'conf')
      unless ($dir =~ m{\A(?:[A-Za-z0-9._\-]+/)+\z} and !grep { $_ eq '.' or $_ eq '..' } split(m{/}, $dir));

    return $dir;
}

=head2 B<[Private] sourceHash($real)>

    Vraci prvnich 32 znaku SHA-256 skutecne cesty zdroje - zacatek nazvu vsech jeho miniatur.

=cut

sub sourceHash {
    my ($self, $real) = @_;
    return substr(sha256_hex($real), 0, 32);
}

=head2 B<[Private] realPath($path)>

    Cwd::realpath bez vyjimky: skutecna cesta (i kdyz posledni cast neexistuje), jinak undef.

=cut

sub realPath {
    my ($self, $path) = @_;
    return scalar(eval { local $SIG{__DIE__} = 'DEFAULT'; Cwd::realpath($path) });
}

=head2 B<[Private] resolve($path,$gone)>

    Prevede cestu zdroje na skutecnou cestu (bez symbolickych odkazu) a overi, ze lezi v adresari
    webu nebo v nekterem adresari z conf images.roots (pole, nebo retezec oddeleny carkami;
    cesty od adresare webu nebo absolutni). S $gone smi chybet soubor i jeho nadrazene adresare
    (purge po smazani zdroje). Pri neuspechu vraci undef a nastavi 'not_found' nebo 'outside'.

=cut

sub resolve {
    my ($self, $path, $gone) = @_;

    return $self->fail('not_found', "chybi cesta k obrazku") unless (defined($path) and !ref($path) and length($path));

    my $shown = $LOG->mask(undef, $path);
    utf8::encode($path) if (utf8::is_utf8($path));
    return $self->fail('outside', "cesta $shown obsahuje ridici znak nebo '..'")
      if ($path =~ /[\x00-\x1F\x7F]/ or grep { $_ eq '..' } split(m{/}, $path));

    my $home = $self->realPath($self->home());
    return $self->fail('failed', "adresar webu nejde urcit", 'conf') unless (defined($home) and -d $home);

    my @roots = ($home);
    my $conf  = $CONF->getValue("images", "roots", undef);
    foreach my $dir ((ref($conf) eq 'ARRAY') ? @{$conf} : ((defined($conf) and !ref($conf)) ? split(/\s*,\s*/, $conf) : ())) {
        next unless (defined($dir) and !ref($dir) and length($dir));
        my $root = $self->realPath(($dir =~ m{\A/}) ? $dir : "$home/$dir");
        push(@roots, $root) if (defined($root) and -d $root);
    }

    my $full = (($path =~ m{\A/}) ? $path : "$home/$path");
    my $real = $self->realPath($full);

    # smazany zdroj: skutecna cesta nejblizsiho existujiciho adresare + zbytek cesty
    if ($gone and !defined($real)) {
        my @rest;
        while (!defined($real) and $full =~ s{/+([^/]+)/*\z}{}) {
            unshift(@rest, $1);
            $real = $self->realPath(length($full) ? $full : '/');
        }
        $real = join('/', (($real eq '/') ? '' : $real), @rest) if (defined($real));
    }

    my $inside = sub {
        my $file = shift;
        foreach my $root (@roots) {
            (my $base = $root) =~ s{/+\z}{};
            return 1 if ($file eq $base or index($file, "$base/") == 0);
        }
        return 0;
    };

    # cesta, kterou nejde vyhodnotit (chybi adresar), se posoudi podle zapisu
    return $real if (defined($real) and $inside->($real));
    return $self->fail('not_found', "soubor $shown neexistuje") if (!defined($real) and $inside->($full));
    return $self->fail('outside', "soubor $shown lezi mimo adresar webu a images.roots");
}

=head2 B<[Private] openSource($path,$limit)>

    Otevre zdroj a vrati hash { fh, real, size, mtime, format, path (cesta pro log) }. Overi, ze
    je to obycejny soubor, s $limit i conf images.max_bytes (vychozi 20971520), a podle zacatku
    souboru urci format. Pri neuspechu vraci undef a nastavi duvod.

=cut

sub openSource {
    my ($self, $path, $limit) = @_;

    my $real = $self->resolve($path, 0);
    return undef unless (defined($real));

    my $shown = $LOG->mask(undef, $path);

    # O_NONBLOCK: otevreni roury nebo zarizeni nesmi proces zablokovat
    my $fh;
    sysopen($fh, $real, O_RDONLY | O_NONBLOCK | O_NOFOLLOW) or return $self->fail('not_found', "soubor $shown nejde otevrit: $!");
    binmode($fh);

    my @st = stat($fh);
    unless (@st and S_ISREG($st[2])) {
        close($fh);
        return $self->fail('not_found', "$shown neni obycejny soubor");
    }

    my $src = {'fh' => $fh, 'real' => $real, 'size' => $st[7], 'mtime' => $st[9], 'path' => $shown, 'wpos' => 0, 'win' => ''};

    my $max = $self->confInt('max_bytes', 20971520, 1);
    if ($limit and $src->{'size'} > $max) {
        close($fh);
        return $self->fail('too_large', "$shown ma $src->{'size'} bajtu, limit images.max_bytes je $max");
    }

    my $head = $self->peek($src, 0, 16);
    $src->{'format'} =
        ($head =~ /\A\xFF\xD8\xFF/)            ? 'jpeg'
      : ($head =~ /\A\x89PNG\x0D\x0A\x1A\x0A/) ? 'png'
      : ($head =~ /\AGIF8[79]a/)               ? 'gif'
      : ($head =~ /\ARIFF.{4}WEBPVP8[ LX]/s)   ? 'webp'
      :                                          undef;
    unless (defined($src->{'format'})) {
        close($fh);
        return $self->fail('not_image', "$shown neni JPEG, PNG, GIF ani WebP");
    }

    return $src;
}

=head2 B<[Private] peek($src,$pos,$len)>

    Vraci nejvys $len bajtu zdroje od pozice $pos (mene na konci souboru). Cte po oknech 4096
    bajtu, takze pruchod hlavickou nenacita cely soubor.

=cut

sub peek {
    my ($self, $src, $pos, $len) = @_;

    my $off = $pos - $src->{'wpos'};
    unless ($off >= 0 and $off + $len <= length($src->{'win'})) {
        my $want = (($len > 4096) ? $len : 4096);
        my $buf  = '';
        if (defined(sysseek($src->{'fh'}, $pos, 0))) {
            while (length($buf) < $want) {
                my $n = sysread($src->{'fh'}, $buf, $want - length($buf), length($buf));
                last unless ($n);
            }
        }
        ($src->{'wpos'}, $src->{'win'}) = ($pos, $buf);
        $off = 0;
    }
    return substr($src->{'win'}, $off, $len);
}

=head2 B<[Private] dimensions($src)>

    Precte z hlavicky zdroje sirku a vysku v pixelech a vrati je jako seznam; prazdny seznam =
    hlavicka neni citelna nebo jde o animovany WebP (duvod je v $src->{'why'}).

    Rozmery se nectou metodou Ping knihovny: ta dekoder vybira podle obsahu souboru ze vsech,
    ktere zna, a u animace zalozi zaznam pro kazdy snimek (soubor se statisici snimku vycerpa
    pamet).

      PNG   prvni blok IHDR
      WebP  blok VP8 (ztratovy), VP8L (bezeztratovy) nebo VP8X (rozsireny, s priznakem animace)
      GIF   popis prvniho snimku za hlavickou a rozsirenimi
      JPEG  prvni segment SOF

=cut

sub dimensions {
    my ($self, $src) = @_;

    my $format = $src->{'format'};
    my $head   = $self->peek($src, 0, 32);

    if ($format eq 'png') {
        return () unless (length($head) >= 24 and substr($head, 8, 8) eq "\x00\x00\x00\x0DIHDR");
        return unpack('NN', substr($head, 16, 8));
    }

    if ($format eq 'webp') {
        return () unless (length($head) >= 30);
        my $kind = substr($head, 12, 4);
        if ($kind eq 'VP8 ') {
            return () unless (substr($head, 23, 3) eq "\x9D\x01\x2A");
            my ($w, $h) = unpack('vv', substr($head, 26, 4));
            return ($w & 0x3FFF, $h & 0x3FFF);
        }
        if ($kind eq 'VP8L') {
            return () unless (substr($head, 20, 1) eq "\x2F");
            my $bits = unpack('V', substr($head, 21, 4));
            return (($bits & 0x3FFF) + 1, (($bits >> 14) & 0x3FFF) + 1);
        }

        # animace: knihovna dekoduje vsechny snimky, i kdyz je potreba jen prvni
        if (ord(substr($head, 20, 1)) & 0x02) {
            $src->{'why'} = 'animovany WebP neni podporovan';
            return ();
        }
        return (unpack('V', substr($head, 24, 3) . "\0") + 1, unpack('V', substr($head, 27, 3) . "\0") + 1);
    }

    if ($format eq 'gif') {
        return () unless (length($head) >= 13);
        my $flags = ord(substr($head, 10, 1));
        my $pos   = 13 + (($flags & 0x80) ? (3 * (2 << ($flags & 0x07))) : 0);

        # Pred prvnim snimkem smi byt rozsireni: '!' <typ> a casti dat <delka> <data>, delka 0 = konec.
        # Nejvys 100000 casti (soubor ze samych prazdnych rozsireni).
        my $steps = 0;
        while (1) {
            my $block = $self->peek($src, $pos, 9);
            my $type  = substr($block, 0, 1);
            return unpack('vv', substr($block, 5, 4)) if ($type eq ',' and length($block) == 9);
            return () unless ($type eq '!');
            $pos += 2;
            while (1) {
                return () if (++$steps > 100000);
                my $size = $self->peek($src, $pos, 1);
                return () unless (length($size));
                $pos += 1 + ord($size);
                last unless (ord($size));
            }
        }
    }

    # JPEG: segmenty FF <typ> <delka 2 bajty> <data>; rozmery nese prvni SOF (typ C0 - CF krome C4, C8, CC)
    my $pos = 2;
    foreach my $step (1 .. 4096) {
        my $seg = $self->peek($src, $pos, 9);
        return () unless (length($seg) >= 4 and substr($seg, 0, 1) eq "\xFF");
        my $type = ord(substr($seg, 1, 1));
        if ($type == 0xFF) { $pos++; next; }                                            # vyplnovy bajt
        if ($type == 0x01 or ($type >= 0xD0 and $type <= 0xD8)) { $pos += 2; next; }    # segment bez delky
        return () if ($type == 0x00 or $type == 0xD9 or $type == 0xDA);                 # data nebo konec obrazku pred SOF
        my $len = unpack('n', substr($seg, 2, 2));
        return () if ($len < 2);
        if ($type >= 0xC0 and $type <= 0xCF and $type != 0xC4 and $type != 0xC8 and $type != 0xCC) {
            return () unless (length($seg) == 9);
            my ($h, $w) = unpack('nn', substr($seg, 5, 4));
            return ($w, $h);
        }
        $pos += 2 + $len;
    }
    return ();
}

=head2 B<[Private] options(\%opt)>

    Overi volby metody thumbnail a vrati je s vychozimi hodnotami: { w, h (0 = nezadano), fit,
    quality, format (undef = podle zdroje) }. Nejvetsi w a h urcuje conf images.max_size (vychozi
    4000, nejvys 16383 - vic neumi WebP). Neplatna volba = undef a 'bad_option'.

=cut

sub options {
    my ($self, $opt) = @_;

    my @unknown = grep { $_ !~ /\A(?:w|h|fit|quality|format)\z/ } sort keys %{$opt};
    return $self->fail('bad_option', "thumbnail: neznama volba " . $LOG->mask(undef, join(', ', @unknown))) if (@unknown);

    my $max = $self->confInt('max_size', 4000, 1, 16383);
    my %o;
    foreach my $key ('w', 'h') {
        my $value = $opt->{$key};
        $o{$key} = 0;
        next unless (defined($value));
        return $self->fail('bad_option', "thumbnail: volba $key musi byt cele cislo 1 - $max (" . $LOG->mask(undef, $value) . ")")
          unless (!ref($value) and $value =~ /\A[0-9]{1,5}\z/ and $value >= 1 and $value <= $max);
        $o{$key} = $value + 0;
    }
    return $self->fail('bad_option', "thumbnail: chybi volba w nebo h") unless ($o{'w'} or $o{'h'});

    my $fit = (defined($opt->{'fit'}) ? $opt->{'fit'} : 'contain');
    return $self->fail('bad_option', "thumbnail: volba fit musi byt 'contain' nebo 'cover' (" . $LOG->mask(undef, $fit) . ")")
      unless (!ref($fit) and ($fit eq 'contain' or $fit eq 'cover'));
    return $self->fail('bad_option', "thumbnail: fit => 'cover' potrebuje w i h") if ($fit eq 'cover' and !($o{'w'} and $o{'h'}));
    $o{'fit'} = $fit;

    my $quality = (defined($opt->{'quality'}) ? $opt->{'quality'} : $self->confInt('quality', 85, 1, 100));
    return $self->fail('bad_option', "thumbnail: volba quality musi byt cele cislo 1 - 100 (" . $LOG->mask(undef, $quality) . ")")
      unless (!ref($quality) and $quality =~ /\A[0-9]{1,3}\z/ and $quality >= 1 and $quality <= 100);
    $o{'quality'} = $quality + 0;

    my $format = $opt->{'format'};
    return $self->fail('bad_option', "thumbnail: volba format musi byt 'jpeg', 'png' nebo 'webp' (" . $LOG->mask(undef, $format) . ")")
      if (defined($format) and (ref($format) or !exists($EXT{$format})));
    $o{'format'} = $format;

    return \%o;
}

=head2 B<[Private] geometry($sw,$sh,$o)>

    Spocita pro zdroj $sw x $sh a volby thumbnail seznam ($cw, $ch, $fw, $fh): vyrez okolo stredu
    zdroje (u contain cely zdroj) a vyslednou velikost. Orezava se pred zmenou meritka, takze
    mezivysledek neni nikdy vetsi nez zdroj nebo vysledek.

=cut

sub geometry {
    my ($self, $sw, $sh, $o) = @_;

    my ($w, $h) = ($o->{'w'}, $o->{'h'});

    if ($o->{'fit'} eq 'cover') {
        my ($cw, $ch) = ($sw, $sh);
        if   ($sw * $h > $sh * $w) { $cw = int($sh * $w / $h + 0.5); }
        else                       { $ch = int($sw * $h / $w + 0.5); }
        $cw = 1 if ($cw < 1);
        $ch = 1 if ($ch < 1);
        return ($cw, $ch, $w, $h);
    }

    my $scale = 1;
    $scale = $w / $sw if ($w and $w / $sw < $scale);
    $scale = $h / $sh if ($h and $h / $sh < $scale);
    my ($fw, $fh) = (int($sw * $scale + 0.5), int($sh * $scale + 0.5));
    $fw = 1 if ($fw < 1);
    $fh = 1 if ($fh < 1);
    return ($sw, $sh, $fw, $fh);
}

=head2 B<[Private] magick()>

    Nacte modul Image::Magick (jednou za proces) a vrati 1; kdyz nacist nejde, undef a 'failed'.

=cut

sub magick {
    my $self = shift;

    unless (defined($self->{'magick'})) {

        # pocet vlaken cte knihovna z prostredi jen pri svem startu
        local $ENV{'MAGICK_THREAD_LIMIT'} = 1;
        $self->{'magick'} = (eval { local $SIG{__DIE__} = 'DEFAULT'; require Image::Magick; 1 } ? 1 : 0);

        # starsi verze meri casovy limit od startu procesu a po jeho uplynuti proces ukonci
        my $version = ($self->{'magick'} ? eval { local $SIG{__DIE__} = 'DEFAULT'; Image::Magick->new()->Get('version') } : undef);
        $self->{'time_limit'} = 1
          if (defined($version) and $version =~ /\b([0-9]+)\.([0-9]+)\.([0-9]+)/ and ($1 > 7 or ($1 == 7 and ($2 > 1 or ($2 == 1 and $3 >= 2)))));
    }

    return 1 if ($self->{'magick'});
    return $self->fail('failed', "modul Image::Magick neni k dispozici", 'magick');
}

=head2 B<[Private] render($src,$o,$format,$quality)>

    Vyrobi miniaturu otevreneho zdroje a vrati ji jako data vystupniho formatu. Pred dekodovanim
    overi rozmery z hlavicky proti conf images.max_pixels (vychozi 40000000). Pri neuspechu vraci
    undef a nastavi 'not_image', 'too_large' nebo 'failed'.

=cut

sub render {
    my ($self, $src, $o, $format, $quality) = @_;

    my ($width, $height) = $self->dimensions($src);
    return $self->fail('not_image', "$src->{'path'}: " . ($src->{'why'} || 'hlavicku obrazku nejde precist')) unless ($width and $height);

    my $max = $self->confInt('max_pixels', 40000000, 1);
    return $self->fail('too_large', "$src->{'path'} ma ${width}x${height} px, limit images.max_pixels je $max") if ($width * $height > $max);

    return undef unless ($self->magick());

    my $data = '';
    sysseek($src->{'fh'}, 0, 0);
    while (length($data) < $src->{'size'}) {
        my $n = sysread($src->{'fh'}, $data, $src->{'size'} - length($data), length($data));
        last unless ($n);
    }

    # JPEG jde dekodovat rovnou zmenseny (1/2 az 1/8). $shrink = kolikrat, aby zbyl aspon
    # dvojnasobek vysledne velikosti; pocita se pro obe orientace (otoceni podle EXIF jeste nezname).
    my $shrink = 0;
    if ($src->{'format'} eq 'jpeg') {
        $shrink = 8;
        foreach my $size ([$width, $height], [$height, $width]) {
            my ($cw, $ch, $fw, $fh) = $self->geometry(@{$size}, $o);
            my $ratio = ((($cw / $fw < $ch / $fh) ? $cw / $fw : $ch / $fh) / 2);
            $shrink = int($ratio) if ($ratio < $shrink);
        }
    }

    my ($stage, $blob) = ('read', undef);
    my $done = eval {
        local $SIG{__DIE__} = 'DEFAULT';

        # navratova hodnota metod knihovny: text "Exception <kod>: ..."; kod od 400 je chyba, nizsi varovani
        my $check = sub { my $x = shift; die "$x\n" if (defined($x) and "$x" =~ /\A\D*([0-9]+)/ and $1 >= 400); return 1; };

        my $img = Image::Magick->new();
        $img->Set(@{$_}) foreach (@LIMITS);
        $img->Set('time-limit' => $TIME_LIMIT) if ($self->{'time_limit'});

        # predpona urcuje dekoder, [0] vybira prvni snimek
        $img->Set('filename' => "$src->{'format'}:[0]");
        $img->Set('option' => 'jpeg:size=' . (int($width / $shrink) + 1) . 'x' . (int($height / $shrink) + 1)) if ($shrink >= 2);
        $check->($img->Read('blob' => $data));
        unless (@{$img}) { $stage = 'empty'; die "dekoder nevratil zadny obrazek\n"; }
        $data = undef;

        $check->($img->AutoOrient());
        $img->Set('page' => '0x0+0+0');
        my ($sw, $sh) = $img->Get('width', 'height');
        $stage = 'limit';
        die "po dekodovani ${sw}x${sh} px\n" unless ($sw and $sh and $sw * $sh <= $max);
        $stage = 'edit';

        my $space = $img->Get('colorspace');
        $check->($img->Colorspace('colorspace' => 'sRGB')) unless (defined($space) and $space =~ /\A(?:sRGB|Gray)\z/i);

        if ($format eq 'jpeg' and $img->Get('matte')) {
            $img->Set('background' => 'white');
            $check->($img->Set('alpha' => 'Remove'));
        }

        my ($cw, $ch, $fw, $fh) = $self->geometry($sw, $sh, $o);
        unless ($cw == $sw and $ch == $sh) {
            $check->($img->Crop('width' => $cw, 'height' => $ch, 'x' => int(($sw - $cw) / 2), 'y' => int(($sh - $ch) / 2)));
            $img->Set('page' => '0x0+0+0');
        }
        $check->($img->Resize('width' => $fw, 'height' => $fh)) unless ($fw == $cw and $fh == $ch);

        $img->Set('depth' => 8);
        $check->($img->Strip());

        # kvalita PNG neni ztrata, ale nastaveni komprese: 75 = zlib 7 s adaptivnim filtrem
        $stage = 'write';
        my @out = $img->ImageToBlob('magick' => $format, 'quality' => (($format eq 'png') ? 75 : $quality));
        die "format $format knihovna nezapsala\n" unless (@out and defined($out[0]) and length($out[0]));
        $blob = $out[0];

        undef($img);
        1;
    };
    return $blob if ($done);

    my $error = (defined($@) ? "$@" : '');
    $error =~ s/\s+\z//;
    my $code = (($error =~ /\A\D*([0-9]+)/) ? $1 : 0);
    my $text = "$src->{'path'}: " . $LOG->mask(undef, $error);

    # 400 a 445 = limit zdroju knihovny (pamet, cas); 415, 420, 455, 495, 499 = chybi dekoder nebo ho zakazuje politika.
    # Ostatni chyby dekoderu jsou vada obrazku; vyjimka bez kodu je chyba knihovny.
    return $self->fail('too_large', $text) if ($stage eq 'limit' or $code == 400 or $code == 445);
    return $self->fail('not_image', $text) if ($stage eq 'empty');
    return $self->fail('not_image', $text) if ($stage eq 'read' and $code and !grep { $code == $_ } (415, 420, 455, 495, 499));
    return $self->fail('failed', $text, 'magick');
}

=head2 B<[Private] store($rel,$blob)>

    Zapise miniaturu do cache: zalozi chybejici adresare (prava 0755), data zapise do docasneho
    souboru ve stejnem adresari (0644) a prejmenuje ho - jiny proces ani webserver neuvidi
    rozepsany soubor. Vraci 1, pri neuspechu undef a 'failed'.

=cut

sub store {
    my ($self, $rel, $blob) = @_;

    my ($dir, $name) = ($rel =~ m{\A(.*/)([^/]+)\z});

    my $path = $self->home();
    foreach my $part (split(m{/}, $dir)) {
        $path .= "$part/";
        next if (-d $path);
        next if (mkdir($path, 0755) and chmod(0755, $path));
        my $error = "$!";
        next if (-d $path);
        return $self->fail('failed', "adresar cache $path nejde zalozit: $error", 'cache');
    }

    my $tmp = "$path.$name.$$." . int(rand(1000000000)) . ".tmp";
    my $out;
    sysopen($out, $tmp, O_WRONLY | O_CREAT | O_EXCL, 0644) or return $self->fail('failed', "soubor $tmp nejde zalozit: $!", 'cache');
    binmode($out);

    my $error;
    $error = "$!" unless (print {$out} $blob);
    $error = "$!" unless (chmod(0644, $out) or defined($error));
    $error = "$!" unless (close($out) or defined($error));
    $error = "$!" unless (defined($error) or rename($tmp, $path . $name));
    if (defined($error)) {
        unlink($tmp);
        return $self->fail('failed', "miniaturu $path$name nejde zapsat: $error", 'cache');
    }

    return 1;
}

1;
