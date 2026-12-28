package Pages::css::css;

=head1 NAME

Pages::css::css - vydani CSS webu (staticky soubor nebo preklad ze SCSS)

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Stranka vraci CSS webu: bud staticky soubor (conf css.src_css = "static", soubor css.static_css),
    nebo CSS prelozene ze SCSS (css.src_css = "scss": spusti css.scss_bin nad css.scss_src
    a vysledek ulozi do css.scss_out). Volat jako ?page=css&func=default. Odpoved je cacheovatelna
    a neposila session cookie.

=cut

sub new {
    my ($class, $self, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI      = $dbi;
    $LOG      = $log;
    $CONF     = $conf;
    $USER     = $user;
    $WEB      = $web;
    $VALIDATE = $validate;
    $ENTITIES = $entities;

    $self->{'func'}->{'default'} = [];

    bless $self, $class;
    return $self;
}

=head2 B<[Private] Site_Default($site)>

    Injektaz vzhledu Default (vola loader).

=cut

sub Site_Default {
    my ($self, $input) = @_;
    $WEB = $input;
}

=head2 B<[Private] KOMODO()>

    Mrtvy kod pro IDE (Komodo/VS Code), aby umelo doplnit typy globalnich promennych.
    Nikdy se nevola - prvni prikaz je return.

=cut

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
    require Libs::Config;
    require Libs::Log;
    require Libs::Validate;
    require Libs::MyDBI;
    require Libs::Entities;
    require Libs::User;
    require Sites::Default::Default;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Sites::Default::Default;
}

=head2 B<[Public] default()>

    Vytiskne hlavicku text/css a obsah CSS (viz popis stranky). Obsah se pripravi driv, nez se
    cokoli odesle: chybejici soubor je 404, neznamy rezim nebo selhani prekladu bez drive
    prelozeneho vystupu 500 (ne rozepsana odpoved 200).

=cut

sub default {
    my $self = shift;

    my $src_css = $CONF->getValue("css", "src_css", "static");

    my $css;
    if ($src_css eq "static") {
        my $static_css = $CONF->getValue("css", "static_css", "/static/css/site.css");
        $static_css =~ s{\A/+}{};

        # soubor se hleda ve webu, pak v enginu
        my $root = $CONF->resolveFile($static_css);
        $css = readFile($root . $static_css) if (defined($root));
        unless (defined($css)) {
            $LOG->error("css: static_css '$static_css' not found");
            return 404;
        }
    } elsif ($src_css eq "scss") {
        $css = $self->compileScss();
        return 500 unless (defined($css));
    } else {
        $LOG->error("css: unknown css.src_css '$src_css' (static | scss)");
        return 500;
    }

    $WEB->printHttpHeader('type' => 'css');
    print $css;
    return;
}

=head2 B<[Private] compileScss()>

    Vrati CSS prelozene ze SCSS (conf css.scss_bin, css.scss_src, css.scss_out), nebo undef.
    Prekladac se spousti jen kdyz vystup chybi nebo je nektery soubor *.scss v adresari zdroje
    novejsi nez vystup - ne pri kazdem requestu. Spousti se bez shellu (seznam argumentu: slova
    z css.scss_bin + cesta ke zdroji) a zdroj cte jako UTF-8: kdyz proces nema locale nebo ma
    C/POSIX, dostane prekladac LC_ALL=C.UTF-8. Vystup se zapisuje pres docasny soubor a prejmenovani;
    kdyz preklad selze nebo nic nevrati, vystup se neprepise a posle se posledni dobry (je-li).
    Kdyz adresar vystupu neni zapisovatelny, prelozene CSS se jen posle.

=cut

sub compileScss {
    my $self = shift;

    my $home     = $CONF->getHome();
    my $scss_bin = $CONF->getValue("css", "scss_bin", "/usr/bin/sass -C --scss --style=compressed");
    my $scss_src = $CONF->getValue("css", "scss_src", "/static/scss/site.scss");
    my $scss_out = $CONF->getValue("css", "scss_out", "/static/css/site.css");
    $scss_src =~ s{\A/+}{};
    $scss_out =~ s{\A/+}{};

    my $src = $home . $scss_src;
    my $out = $home . $scss_out;

    unless (-f $src) {
        $LOG->error("css: scss_src '$scss_src' not found");
        return readFile($out);
    }

    # nejnovejsi zmena mezi soubory *.scss v adresari zdroje (zdroj + importovane casti)
    my $newest = (stat($src))[9] || 0;
    (my $dir = $src) =~ s{[^/]+\z}{};
    if (opendir(my $dh, $dir)) {
        foreach my $name (grep { /\.scss\z/ } readdir($dh)) {
            my $mtime = (stat($dir . $name))[9] || 0;
            $newest = $mtime if ($mtime > $newest);
        }
        closedir($dh);
    }

    my @out_stat = stat($out);
    if (@out_stat and $out_stat[7] > 0 and $out_stat[9] >= $newest) {
        my $cached = readFile($out);
        return $cached if (defined($cached));
    }

    # Prekladac (Ruby Sass) cte zdroj v kodovani podle locale procesu. Request FastCGI zadne locale
    # nenese a image ho nenastavuje: zdroj s diakritikou (staci komentar) by skoncil chybou
    # "Invalid US-ASCII character". Zdroje webu jsou v UTF-8, proto prekladac bez locale (nebo
    # s locale C/POSIX, tedy ASCII) dostane C.UTF-8; locale s jinou znakovou sadou se nemeni.
    my ($locale) = grep { defined($_) and length($_) } @ENV{qw(LC_ALL LC_CTYPE LANG)};
    local $ENV{'LC_ALL'} = 'C.UTF-8' if (!defined($locale) or $locale =~ /\A(?:C|POSIX)\z/);

    # preklad: prikaz jako seznam argumentu (zadny shell)
    my @command = grep { length($_) } split(/\s+/, $scss_bin);
    my $css;
    if (@command and open(my $pipe, '-|', @command, $src)) {
        local $/;
        $css = <$pipe>;
        close($pipe);
        $css = undef if ($? != 0);
    }
    unless (defined($css) and length($css)) {
        $LOG->error("css: scss compiler failed ($scss_bin), last compiled output used");
        return readFile($out);
    }

    # zapis pres docasny soubor; neuspech (adresar jen pro cteni) neni chyba odpovedi
    my $tmp = $out . ".tmp.$$";
    if (open(my $fh, '>', $tmp)) {
        binmode($fh);
        print $fh $css;
        if (close($fh) and rename($tmp, $out)) {
            utime($newest, $newest, $out) if ($newest > time());
        } else {
            unlink($tmp);
            $LOG->error("css: cannot write scss_out '$scss_out': $!");
        }
    } else {
        $LOG->error("css: cannot write scss_out '$scss_out': $!");
    }

    return $css;
}

=head2 B<[Private] readFile($path)>

    Vrati obsah souboru, nebo undef, kdyz soubor nejde precist.

=cut

sub readFile {
    my ($path) = @_;
    return undef unless (defined($path) and -f $path);
    open(my $fh, '<', $path) or return undef;
    binmode($fh);
    local $/;
    my $content = <$fh>;
    close($fh);
    return $content;
}

1;
