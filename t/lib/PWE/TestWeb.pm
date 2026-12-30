package PWE::TestWeb;

=head1 NAME

PWE::TestWeb - docasny web pro testy enginu PWE (dva koreny: pwe.home = docasny web, pwe.core = engine)

=head1 POPIS

    Zalozi v docasnem adresari web s conf/web.conf (zakladni konfigurace bez databaze + zmeny
    testu) a se soubory testu (stranky, sluzby, sablony). Web se pak spousti v procesu testu
    (PWE::TestEnv->boot(app => $web, core => PWE::TestEnv::root())) nebo jako jednorazove CGI
    (PWE::TestCgi::run_cgi($web, core => ...)).

    use PWE::TestWeb;
    my $WEB = PWE::TestWeb::create(
        "$TMP/web",
        name  => 'T40',                                   # nazev cookie a webu
        conf  => { pwe => { default_page => 'fl' } },     # klice pridane k zakladni konfiguraci
        files => { 'Pages/fl/fl.pm' => $kod },            # soubory webu (cesta od korene webu)
    );

=cut

use strict;
use warnings;
use File::Path qw(make_path);
use Data::Dumper ();

=head2 B<[Public] base_conf($nazev)>

    Vraci zakladni konfiguraci docasneho webu (hash sekci): bez databaze, opts v souborech,
    stranky errorPage a systemPage, vzhled Default a sluzba Throttle z enginu, CSRF vypnute.

=cut

sub base_conf {
    my ($name) = @_;
    return {
        'pwe' => {
            'home'              => undef,
            'upload_dir'        => "uploadfile/",
            'opts_dir'          => "ramdisk/opts/",
            'expire_opts_time'  => 48,
            'default_tmpl'      => "templates/",
            'pages_dir'         => "Pages/",
            'sites_dir'         => "Sites/",
            'services_dir'      => "Services/",
            'entities_dir'      => "Entities/",
            'smtp_servers'      => ['smtp_test'],
            'enable_opt'        => 1,
            'save_opt_to'       => "file",
            'cgi_script_name'   => undef,
            'cgi_disableupload' => 1,
            'cgi_maxfilesize'   => 1048576,
            'assets_file'       => "/favicon.ico, robots.txt",
            'assets_dir'        => "assets/, static/",
            'assets_browse_dir' => "",
            'default_page'      => "default",
            'default_func'      => "default",
            'require_core'      => ">=1.0",
            'core_pages'        => ["errorPage", "systemPage"],
            'core_sites'        => ["Default"],
            'core_services'     => ["Throttle"],
            'core_entities'     => [],
            'development'       => 0,
            'prettyhtml'        => 0,
            'health_path'       => "/healthz",
            'strict_validation' => 1,
        },
        'throttle'  => {'storage' => "file", 'dir' => "ramdisk/throttle/", 'dbid' => "db1", 'cleanup_every' => 100, 'max_keys' => 4096, 'fail_open' => 1},
        'smtp_test' => {'host'    => "127.0.0.1", 'port' => 1, 'timeout' => 1, 'debug' => 0, 'hello' => "pwe.test"},
        'http'      => {
            'http_host_path'      => "/",
            'layout_error_header' => "templates/LayoutErrorHeader.html",
            'layout_error_body'   => "templates/LayoutErrorBody.html",
            'languages'           => ["CZE", "EN"],
            'name'                => "PWE $name",
            'title'               => "PWE $name",
            'keywords'            => '',
            'description'         => 'fixture',
            'cookie_name'         => "PWE-$name",
            'base_url'            => 'test.local',
            'cookie_expire_guest' => 2,
            'cookie_expire_user'  => 30,
            'csrf_check'          => 0,
        },
        'web'  => {'email_admin' => 'admin@test.local', 'email_subtitle' => "PWE $name"},
        'tmpl' => {'croot'       => "ramdisk/templates/", 'cache' => 1},
        'log'  => {'loglevel'    => 1, 'logout' => undef, 'log_delay' => 0, 'log_delay_minimum' => "0.001"},
    };
}

=head2 B<[Public] create($adresar, name => ..., conf => {...}, files => {...})>

    Zalozi web v $adresar a vraci jeho cestu s lomitkem na konci. conf = { sekce => { klic =>
    hodnota } } se prida k zakladni konfiguraci (klic po klici; sekce, ktera v zakladu neni,
    cela). files = { 'cesta/od/korene' => obsah }.

=cut

sub create {
    my ($dir, %opt) = @_;

    $dir =~ s{/*\z}{/};
    my $conf = base_conf($opt{'name'} || 'TEST');
    foreach my $section (keys %{$opt{'conf'} || {}}) {
        foreach my $key (keys %{$opt{'conf'}->{$section}}) {
            $conf->{$section}->{$key} = $opt{'conf'}->{$section}->{$key};
        }
    }

    local $Data::Dumper::Terse    = 1;
    local $Data::Dumper::Indent   = 1;
    local $Data::Dumper::Sortkeys = 1;
    put("${dir}conf/web.conf", Data::Dumper::Dumper($conf) . ";\n");

    my $files = $opt{'files'} || {};
    foreach my $file (sort keys %{$files}) {
        put($dir . $file, $files->{$file});
    }
    make_path("${dir}ramdisk");

    return $dir;
}

=head2 B<[Public] put($soubor,$obsah)>

    Zapise soubor (bajty) a zalozi chybejici adresare.

=cut

sub put {
    my ($file, $text) = @_;
    (my $dir = $file) =~ s{/[^/]+\z}{};
    make_path($dir) unless (-d $dir);
    open(my $fh, '>', $file) or die "$file: $!";
    binmode($fh);
    print $fh $text;
    close($fh);
    return $file;
}

=head2 B<[Public] slurp($soubor)>

    Vraci obsah souboru (bajty); chybejici soubor da prazdny retezec.

=cut

sub slurp {
    my ($file) = @_;
    open(my $fh, '<', $file) or return '';
    binmode($fh);
    local $/;
    my $t = <$fh>;
    close($fh);
    return (defined($t) ? $t : '');
}

=head2 B<[Public] rb($stranka)>

    Vraci soubory resource bundle stranky pro oba jazyky zakladni konfigurace (pro volbu files).

=cut

sub rb {
    my ($page) = @_;
    my $text = "[% SET rb.$page.title = \"$page\" %]\n\n";
    return ("Pages/$page/rb.tmpl" => $text, "Pages/$page/rb_EN.tmpl" => $text);
}

1;
