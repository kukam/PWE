package PWE::TestCgi;

=head1 NAME

PWE::TestCgi - request enginu v rezimu CGI pro testy

=head1 POPIS

    Spusti pwe.fcgi nad webem jako samostatny proces (jeden request) a rozlozi jeho odpoved.
    Potrebuje jen zakladni moduly Perlu, zavislosti enginu nacita az spusteny proces.

=cut

use strict;
use warnings;
use Cwd qw(abs_path);
use File::Basename qw(dirname);
use File::Path qw(make_path);
use File::Temp ();
use Exporter 'import';

our @EXPORT_OK = qw(core_root shell_quote write_file run_cgi parse_response);

=head2 B<[Public] core_root()>

    Vraci absolutni cestu ke koreni enginu (adresar s pwe.fcgi, v kontejneru /PWE) bez koncoveho
    lomitka. Odvozuje se od umisteni tohoto modulu (<engine>/t/lib/PWE/TestCgi.pm).

=cut

sub core_root {
    my $root = abs_path(dirname(__FILE__) . "/../../..");
    $root =~ s{/+$}{};
    return $root;
}

=head2 B<[Public] shell_quote($text)>

    Vrati text v apostrofech pro bezpecne vlozeni do prikazu shellu.

=cut

sub shell_quote {
    my ($s) = @_;
    $s = '' unless (defined($s));
    $s =~ s/'/'\\''/g;
    return "'$s'";
}

=head2 B<[Public] write_file($cesta,$obsah,%volby)>

    Zapise soubor (vytvori chybejici adresare). Volba exec => 1 nastavi prava 0755.
    Volba keep => 1 existujici soubor neprepise (vraci 0). Vraci 1 pri zapisu; kdyz se zapis
    nepovede (plny disk, kvota), skonci chybou - neuplny soubor se nehlasi jako vytvoreny.

=cut

sub write_file {
    my ($path, $content, %o) = @_;
    return 0 if ($o{'keep'} and -e $path);
    make_path(dirname($path)) unless (-d dirname($path));
    open(my $fh, '>', $path) or die "Nelze zapsat $path: $!\n";
    binmode($fh);
    print {$fh} $content or die "Nelze zapsat $path: $!\n";
    close($fh) or die "Nelze zapsat $path: $!\n";
    chmod(0755, $path) if ($o{'exec'});
    return 1;
}

=head2 B<[Public] run_cgi($webapp,%request)>

    Spusti engine (pwe.fcgi z korene enginu) nad webem $webapp jako jednorazove CGI (bez
    FastCGI socketu, bez databaze): PWE_CONF_pwe_home = web, PWE_CONF_pwe_core = core_root(),
    PERL5LIB = web:engine, ostatni prostredi se zahodi (env -i). Vrati vystup
    (HTTP hlavicky + telo). Ve skalarnim kontextu vraci STDOUT, v seznamovem (STDOUT, STDERR).
    Potrebuje Perl zavislosti enginu (volat v kontejneru). Volby:

      query   => 'page=default&func=default'   QUERY_STRING (vychozi default/default)
      script  => '/pwe.fcgi'                   SCRIPT_FILENAME; cesta /assets/... vrati staticky soubor
      post    => 'a=1&b=2'                     telo POST requestu (x-www-form-urlencoded); page/func patri do tela!
      type    => 'application/json'            Content-Type tela (vychozi application/x-www-form-urlencoded)
      method  => 'PUT'                         metoda requestu (vychozi POST s telem, jinak GET)
      cookie  => 'NAZEV=SID'                   HTTP_COOKIE (session)
      env     => { HTTPS => 'on', ... }        dalsi promenne prostredi
      loglevel => 1                            PWE_CONF_log_loglevel (log jde na STDERR)
      core    => '/jina/cesta/PWE'             jiny koren enginu nez core_root() (adresar s pwe.fcgi)
      entry   => 'debug.cgi'                   vstupni skript enginu misto pwe.fcgi (ladici vstup; k nemu script => '/debug.cgi')

=cut

sub run_cgi {
    my ($webapp, %r) = @_;
    $webapp =~ s{/+$}{};
    my $core = $r{'core'} || core_root();
    $core =~ s{/+$}{};
    die "Web $webapp nema conf/web.conf\n" unless (-f "$webapp/conf/web.conf");
    my $entry = $r{'entry'} || 'pwe.fcgi';
    die "Engine $core nema $entry\n"       unless (-f "$core/$entry");

    my %env = (
        'PATH'                  => ($ENV{'PATH'} || '/usr/bin:/bin'),
        'PERL5LIB'              => "$webapp:$core",
        'PWE_CONF_pwe_home'     => "$webapp/",
        'PWE_CONF_pwe_core'     => "$core/",
        'PWE_CONF_log_loglevel' => (defined($r{'loglevel'}) ? $r{'loglevel'} : 1),
        'PWE_CONF_log_logout'   => 'STDERR',
        'SCRIPT_FILENAME'       => ($r{'script'} || '/pwe.fcgi'),
        'REQUEST_METHOD'        => (defined($r{'method'}) ? $r{'method'} : (defined($r{'post'}) ? 'POST' : 'GET')),
        'QUERY_STRING'          => (defined($r{'query'}) ? $r{'query'} : 'page=default&func=default'),
        'REMOTE_ADDR'           => '127.0.0.1',
        'HTTP_HOST'             => 'localhost',
        'SERVER_NAME'           => 'localhost',
        'HTTP_USER_AGENT'       => 'pwe-test',
        %{$r{'env'} || {}},
    );
    $env{'HTTP_COOKIE'} = $r{'cookie'} if (defined($r{'cookie'}));
    if (defined($r{'post'})) {
        $env{'CONTENT_TYPE'}   = (defined($r{'type'}) ? $r{'type'} : 'application/x-www-form-urlencoded');
        $env{'CONTENT_LENGTH'} = length($r{'post'});
    }

    my $tmp = "$webapp/ramdisk";
    make_path("$tmp/templates") unless (-d "$tmp/templates");
    my $err_file  = "$tmp/pwe-test-cgi-$$.err";
    my $post_file = "$tmp/pwe-test-cgi-$$.post";
    write_file($post_file, (defined($r{'post'}) ? $r{'post'} : ''));

    my $cmd = join(' ', 'cd', shell_quote($webapp), '&&', 'env', '-i', (map { shell_quote("$_=$env{$_}") } sort keys %env), shell_quote($^X), shell_quote("$core/$entry"), '<', shell_quote($post_file), '2>', shell_quote($err_file));
    my $out = `$cmd`;
    my $err = '';
    if (open(my $fh, '<', $err_file)) { local $/; $err = <$fh>; close($fh); }
    unlink($err_file, $post_file);
    return wantarray ? ($out, $err) : $out;
}

=head2 B<[Public] parse_response($vystup)>

    Rozlozi vystup run_cgi na { status => 200|404|..., headers => { 'content-type' => ..., ... },
    body => '...' }. Status se bere z hlavicky Status:, jinak 200.

=cut

sub parse_response {
    my ($out) = @_;
    $out = '' unless (defined($out));
    my ($head, $body) = split(/\r?\n\r?\n/, $out, 2);
    my %headers;
    foreach my $line (split(/\r?\n/, ($head || ''))) {
        next unless ($line =~ /^([A-Za-z][\w-]*):\s*(.*)$/);
        $headers{lc($1)} = $2;
    }
    my $status = 200;
    $status = $1 if (defined($headers{'status'}) and $headers{'status'} =~ /^(\d{3})/);
    return {status => $status, headers => \%headers, body => (defined($body) ? $body : '')};
}

1;
