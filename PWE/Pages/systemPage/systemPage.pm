package Pages::systemPage::systemPage;

=head1 NAME

Pages::systemPage::systemPage - servirovani statickych souboru a vypis adresaru (kdyz to nedela webserver)

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

# Content-Type podle pripony pro staticke soubory (file()). Co tu neni, se posila jako priloha
# (application/octet-stream + Content-disposition: attachment).
my %MIME = (
    'css'   => 'text/css; charset=UTF-8',
    'js'    => 'application/javascript; charset=UTF-8',
    'mjs'   => 'application/javascript; charset=UTF-8',
    'map'   => 'application/json; charset=UTF-8',
    'json'  => 'application/json; charset=UTF-8',
    'txt'   => 'text/plain; charset=UTF-8',
    'csv'   => 'text/csv; charset=UTF-8',
    'xml'   => 'application/xml; charset=UTF-8',
    'html'  => 'text/html; charset=UTF-8',
    'htm'   => 'text/html; charset=UTF-8',
    'svg'   => 'image/svg+xml',
    'png'   => 'image/png',
    'jpg'   => 'image/jpeg',
    'jpeg'  => 'image/jpeg',
    'gif'   => 'image/gif',
    'webp'  => 'image/webp',
    'avif'  => 'image/avif',
    'bmp'   => 'image/bmp',
    'ico'   => 'image/x-icon',
    'woff'  => 'font/woff',
    'woff2' => 'font/woff2',
    'ttf'   => 'font/ttf',
    'otf'   => 'font/otf',
    'eot'   => 'application/vnd.ms-fontobject',
    'pdf'   => 'application/pdf',
    'mp3'   => 'audio/mpeg',
    'mp4'   => 'video/mp4',
    'webm'  => 'video/webm',
    'wasm'  => 'application/wasm',
);

# Typy, ktere prohlizec pri primem otevreni spousti v puvodu webu (skripty v HTML, SVG, XML). Z adresaru
# s obsahem od uzivatelu (pwe.assets_untrusted_dir, vychozi pwe.upload_dir) se posilaji jen jako priloha.
my %ACTIVE = map { $_ => 1 } qw(html htm xhtml xht shtml svg svgz xml xsl xslt js mjs);

my @DAY_NAME   = qw(Sun Mon Tue Wed Thu Fri Sat);
my @MONTH_NAME = qw(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Systemova stranka pro servirovani statickych souboru a vypis adresaru, kdyz pred enginem
    neni webserver, ktery by to delal sam (nginx/FastCGI primo). Vola ji pwe.fcgi, pokud
    SCRIPT_FILENAME ukazuje na existujici soubor (file) nebo adresar (folder) pod pwe.home.

=cut

sub new {
    my ($class, $self, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI      = $dbi;
    $LOG      = $log;
    $WEB      = $web;
    $CONF     = $conf;
    $USER     = $user;
    $VALIDATE = $validate;
    $ENTITIES = $entities;

    $self->{'func'}->{'file'}   = [];
    $self->{'func'}->{'folder'} = [];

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

=head2 B<[Public] file()>

    Odesle soubor z SCRIPT_FILENAME. Povoleny jsou jen cesty z conf pwe.assets_dir (adresare)
    a pwe.assets_file (konkretni soubory), jinak 401. Soubor se hleda nejdrive ve webu
    (pwe.home), pak v enginu (pwe.core) - sdilena statika enginu (assets/) tak nemusi byt ve webu.
    Soubor nebo adresar zacinajici teckou (.htaccess, .git) se neposila (404); soubor, ktery nejde
    otevrit, je 404 jeste pred odeslanim hlavicky.

    Content-Type se urci podle pripony z mapy %MIME (css, js, obrazky, fonty, pdf, ...) a soubor se
    posle inline bez session cookie s cache hlavickou, s X-Content-Type-Options: nosniff,
    Last-Modified a Content-Length; nezname pripony jdou jako priloha (application/octet-stream).
    Podmineny request (If-Modified-Since shodne s Last-Modified) dostane 304 bez tela.

    Z adresaru s obsahem od uzivatelu (conf pwe.assets_untrusted_dir, seznam oddeleny carkou;
    vychozi je pwe.upload_dir, prazdna hodnota kontrolu vypina) se typy, ktere prohlizec spousti
    (html, svg, xml, js, ...), posilaji jen jako priloha - nahrany soubor tak nemuze bezet jako
    stranka webu. Obrazky, pdf apod. zustavaji inline.

    Soubor se cte po 64 kB blocich. V produkci je lepsi nechat assets/ a static/ servirovat primo
    webserverem (viz docker-compose/docker-compose_nginx.conf).

=cut

sub file {
    my $self = shift;

    my $idp = "read_file";

    # SET ID Page
    $WEB->setIDP($idp);

    my $scriptname = $USER->getEnv('SCRIPT_FILENAME', undef);

    return 401 if (!$self->checkassets($scriptname, 'assets_dir') and !$self->checkassets($scriptname, 'assets_file'));
    return 404 if (hiddenPath($scriptname));

    # soubor se hleda ve webu (pwe.home), pak v enginu (pwe.core) - napr. assets/javascript/pwe.js
    my $home = $CONF->resolveFile($scriptname);
    return 404 unless (defined($home));

    my $file = $home . $scriptname;

    my $fshort = $file;
    $fshort =~ s{.*/}{};

    my ($ext) = ($fshort =~ /\.([A-Za-z0-9]+)$/);
    $ext = (defined($ext) ? lc($ext) : '');
    my $mime = $MIME{$ext};

    # obsah od uzivatelu: aktivni typy jen jako priloha
    my $untrusted = $CONF->getValue('pwe', 'assets_untrusted_dir', $CONF->getValue('pwe', 'upload_dir', ''));
    $mime = undef if ($mime and $ACTIVE{$ext} and $self->matchassets($scriptname, $untrusted));

    # soubor se otevre driv, nez se cokoli odesle - chyba je 404, ne rozepsana odpoved 200
    my $fh;
    unless (open($fh, "<", $file)) {
        $LOG->error("systemPage: cannot open file $scriptname: $!");
        return 404;
    }
    binmode($fh);

    my @stat     = stat($fh);
    my $modified = httpDate($stat[9] || 0);
    my %headers  = ('X-Content-Type-Options' => 'nosniff', 'Last-Modified' => $modified);

    my $since = $USER->getEnv('HTTP_IF_MODIFIED_SINCE', undef);
    if ($mime and defined($since) and $since eq $modified) {
        close($fh);
        $WEB->printHttpHeader('type' => 'static', 'content_type' => $mime, 'status' => 304, 'cookie' => 0, 'headers' => \%headers);
        return 200;
    }

    $headers{'Content-Length'} = $stat[7] if (defined($stat[7]));

    if ($mime) {

        # znamy typ: inline, bez cookie, s cache hlavickou
        $WEB->printHttpHeader('type' => 'static', 'content_type' => $mime, 'cookie' => 0, 'headers' => \%headers);
    } else {

        # neznamy typ (nebo aktivni obsah od uzivatelu): ke stazeni jako priloha
        $WEB->printHttpHeader('type' => 'file', 'filename' => $fshort, 'cookie' => 0, 'headers' => \%headers);
    }

    my $buffer;
    while (read($fh, $buffer, 65536)) { print $buffer; }
    close($fh);

    return 200;
}

=head2 B<[Public] folder()>

    Vypise obsah adresare (jmeno, typ, datum, velikost) sablonou Pages/systemPage/list.html.
    Povoleny jsou jen adresare z conf pwe.assets_browse_dir, jinak 401; adresar zacinajici teckou
    nebo adresar, ktery nejde otevrit, je 404. Polozky jsou serazene podle jmena, jmena se do
    stranky vypisuji escapovana a odkazy zakodovane (%XX), takze jmeno souboru nemuze do vypisu
    vlozit HTML ani skript.

=cut

sub folder {
    my $self = shift;

    # SET ID Page
    $WEB->setIDP('list_directory');

    my $dir = $USER->getEnv('SCRIPT_FILENAME', undef);

    my $basedir = $self->checkassets($dir, 'assets_browse_dir');

    return 401 unless ($basedir);
    return 404 if (hiddenPath($dir));

    # adresa bez koncoveho lomitka: relativni odkazy musi zacinat jmenem adresare
    my $prefix = '';
    unless ($dir =~ m{/\z}) {
        ($prefix) = ($dir =~ m{([^/]+)\z});
        $prefix = uriEscape($prefix) . '/';
        $dir .= '/';
    }

    my $home = $CONF->resolveDir($dir);
    return 404 unless (defined($home));

    my $dh;
    unless (opendir($dh, $home . $dir)) {
        $LOG->error("systemPage: cannot open directory $dir: $!");
        return 404;
    }
    my @names = sort grep { $_ !~ m/^\./ } readdir($dh);
    closedir($dh);

    my $table = {'rows' => []};
    foreach my $name (@names) {
        my @stat = stat($home . $dir . $name);
        next unless (@stat);
        my $isdir = (-d _ ? 1 : 0);
        push(
            @{$table->{'rows'}},
            {
                name => $name . ($isdir ? "/" : ""),
                href => $prefix . uriEscape($name) . ($isdir ? "/" : ""),
                type => ($isdir ? "D" : "F"),
                date => scalar(localtime($stat[9])),
                size => ($isdir ? "-" : scaledbytes($stat[7])),
            }
        );
    }

    # odkaz o uroven vys jen uvnitr povoleneho adresare
    my $parent = ((normalizePath($dir) ne normalizePath($basedir)) ? 1 : 0);

    $WEB->printHttpHeader();
    $WEB->printHtmlHeader(layout_header => "templates/LayoutHeader.html", title => $dir);
    $WEB->printHtmlLayout(layout_body => "templates/LayoutBody.html", html_main => "Pages/systemPage/list.html", basedir => "/$basedir", dir => $dir, parent => $parent, parent_href => ($prefix ? "./" : "../"), table => $table);

    return 200;
}

=head2 B<[Private] scaledbytes($bytes)>

    Prevede pocet bajtu na citelny retezec (bytes, KB, MB, GB, ...).

=cut

sub scaledbytes {
    my ($bytes) = @_;
    $bytes = 0 unless (defined($bytes));
    my @unit = (' bytes', 'KB', 'MB', 'GB', 'TB', 'PB', 'EB');
    while ($bytes >= 1024 and @unit > 1) {
        $bytes /= 1024;
        shift(@unit);
    }
    return (($unit[0] eq ' bytes') ? $bytes : sprintf('%.3g', $bytes)) . $unit[0];
}

=head2 B<[Private] checkassets($path,$conf_key)>

    Overi, ze $path lezi v nektere z cest uvedenych v conf pwe.<conf_key> (oddelene carkou).
    Vraci odpovidajici polozku z conf, nebo undef (viz matchassets).

=cut

sub checkassets {
    my ($self, $check, $asset_key) = @_;
    return $self->matchassets($check, $CONF->getValue('pwe', $asset_key, ""));
}

=head2 B<[Private] matchassets($path,$list)>

    Overi, ze $path lezi v nektere z cest seznamu $list (retezec oddeleny carkou). Porovnava se
    po celych castech cesty: polozka "static" ani "static/" neodpovida ceste "static-private/x"
    a polozka "robots.txt" neodpovida "robots.txt.bak"; uvodni "/" a "./" se u cesty i polozky
    ignoruji a prazdne polozky seznamu se preskakuji (drive povolily vse). Vraci odpovidajici
    polozku tak, jak je v konfiguraci, nebo undef.

=cut

sub matchassets {
    my ($self, $check, $list) = @_;

    return undef unless (defined($check) and !ref($check) and length($check));
    return undef unless (defined($list) and !ref($list));

    my $path = normalizePath($check);
    foreach my $asset (split(/,/, $list)) {
        $asset =~ s/\A\s+|\s+\z//g;
        my $entry = normalizePath($asset);
        next unless (length($entry));
        if ($entry =~ m{/\z}) {
            return $asset if (index($path, $entry) == 0);
        } else {
            return $asset if ($path eq $entry or index($path, "$entry/") == 0);
        }
    }
    return undef;
}

=head2 B<[Private] normalizePath($path)>

    Cesta bez uvodniho "/" nebo "./" a se sloucenymi lomitky - pro porovnani cest z URL a z konfigurace.

=cut

sub normalizePath {
    my ($path) = @_;
    $path = '' unless (defined($path));
    $path =~ s{/+}{/}g;
    $path =~ s{\A(?:\./)+}{};
    $path =~ s{\A/}{};
    return $path;
}

=head2 B<[Private] hiddenPath($path)>

    Vraci 1, kdyz nektera cast cesty zacina teckou (.htaccess, .git/config) - takove soubory
    a adresare stranka neposila ani nevypisuje. Samotne "./" na zacatku cesty skryta cast neni.

=cut

sub hiddenPath {
    my ($path) = @_;
    return 0 unless (defined($path));
    return (($path =~ m{(?:\A|/)\.[^/]}) ? 1 : 0);
}

=head2 B<[Private] uriEscape($value)>

    Percent-encoding jmena souboru pro odkaz: vse krome A-Z a-z 0-9 - _ . ~ jako %XX.

=cut

sub uriEscape {
    my ($value) = @_;
    return '' unless (defined($value));
    utf8::encode($value) if (utf8::is_utf8($value));
    $value =~ s/([^A-Za-z0-9\-_.~])/sprintf('%%%02X', ord($1))/ge;
    return $value;
}

=head2 B<[Private] httpDate($epoch)>

    Datum pro hlavicku Last-Modified v GMT ("Wed, 09 Feb 1994 08:23:32 GMT").

=cut

sub httpDate {
    my ($epoch) = @_;
    my @t = gmtime($epoch);
    return sprintf('%s, %02d %s %04d %02d:%02d:%02d GMT', $DAY_NAME[$t[6]], $t[3], $MONTH_NAME[$t[4]], $t[5] + 1900, $t[2], $t[1], $t[0]);
}

1;
