package Pages::errorPage::errorPage;

=head1 NAME

Pages::errorPage::errorPage - systemova stranka chybovych odpovedi (400, 401, 404, 500, cgi_error, status)

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

# Titulek stranky podle stavoveho kodu; kody z teto tabulky maji vlastni text rb.msg.error_<kod>,
# ostatni kody >= 400 pouziji obecny text rb.msg.error_status.
my %STATUS_TITLE = (
    400 => 'Bad parameter',
    401 => 'Access denied',
    403 => 'Forbidden',
    404 => 'Page not found',
    405 => 'Method not allowed',
    429 => 'Too many requests',
    500 => 'Internal error',
    503 => 'Service unavailable',
);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Systemova stranka chybovych odpovedi. Funkce e400, e401, e404, e500 a cgi_error vola
    pwe.fcgi podle navratove hodnoty callPageFunc (nebo chyby CGI), metodu status($kod) pro
    ostatni stavove kody >= 400 (403, 405, 429, 503, ...). Stranka musi byt dostupna v kazdem
    webu (pwe.core_pages, nebo vlastni kopie). Akce cgi_error je oznacena atributem internal
    (vola ji jen engine), metoda status neni akce vubec.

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

    # status() zamerne neni mezi akcemi (func): vola ji jen engine pres callPageMethod, z URL dostupna neni
    $self->{'func'}->{'e400'}      = [];
    $self->{'func'}->{'e401'}      = [];
    $self->{'func'}->{'e404'}      = [];
    $self->{'func'}->{'e500'}      = [];
    $self->{'func'}->{'cgi_error'} = [];

    # cgi_error vola jen engine (z requestu 404); e400-e500 zustavaji dostupne i z URL (error_page webserveru)
    $self->{'internal'}->{'cgi_error'} = 1;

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

=head2 B<[Private] printErrorPage($idp,$status,$title,$key,%vars)>

    Spolecne vykresleni chybove stranky: nastavi id stranky $idp (podle nej se bere nadpis zpravy
    rb.<idp>.messanger_error_title), pokud stranka sama zpravu nenastavila, nastavi messenger
    s klicem $key (text rb.msg.<klic>), vytiskne HTTP hlavicku se stavem $status a chybovy layout
    (conf http.layout_error_header / layout_error_body / layout_error_msg). %vars jsou promenne
    sablony zpravy; klic headers (hash) se preda printHttpHeader jako dalsi hlavicky odpovedi.
    Chybova stranka se oznaci robots noindex (pokud vzhled metodu setMeta nabizi).

    Zprava, ktera v session zustala z drivejsiho requestu (napr. "ulozeno" pred presmerovanim;
    $USER->isStaleMessenger), na chybovou stranku nepatri: odlozi se, stranka zobrazi text chyby
    a zprava se vrati do session pro dalsi beznou stranku (drive ji chybova stranka zobrazila
    misto textu chyby a tim ji spotrebovala - stacil k tomu request na neexistujici soubor).
    Zprava nastavena v tomto requestu (chybova metoda stranky pred navratem 400) se zobrazi dal.

=cut

sub printErrorPage {
    my ($self, $idp, $status, $title, $key, %vars) = @_;

    my $headers = delete $vars{'headers'};

    # SET ID Page
    $WEB->setIDP($idp);

    # zprava z drivejsiho requestu: odlozit (vraci se za vykreslenim stranky)
    my $stale;
    if ($WEB->existMessenger() and $USER->isStaleMessenger() and ($WEB->can('getMessenger') or $WEB->can('AUTOLOAD'))) {
        $stale = $WEB->getMessenger();
    }

    unless ($WEB->existMessenger()) {
        $WEB->setMessenger($CONF->getValue('http', 'layout_error_msg', "Pages/errorPage/msg.html"), msg_error => [$key], status => $status, %vars);
    }

    $WEB->setMeta(robots => 'noindex') if ($WEB->can('setMeta') or $WEB->can('AUTOLOAD'));

    $WEB->printHttpHeader('type' => 'error', 'status' => $status, ((ref($headers) eq 'HASH') ? ('headers' => $headers) : ()));
    $WEB->printHtmlHeader('title' => "$status $title", 'status' => $status, 'layout_header' => $CONF->getValue('http', 'layout_error_header', "templates/LayoutErrorHeader.html"));
    $WEB->printHtmlLayout('layout_body' => $CONF->getValue('http', 'layout_error_body', "templates/LayoutErrorBody.html"));

    # odlozena zprava zpet do session (hotove HTML jde jako promenna, sablonou uz neprochazi)
    $WEB->setMessenger('[% pwe_stale_messenger %]', 'pwe_stale_messenger' => $stale) if (defined($stale) and !ref($stale) and length($stale));

    return;
}

=head2 B<[Public] e400()>

    Vykresli chybovou stranku 400 (spatny parametr) s messengerem error_bad_parameter,
    pokud uz stranka messenger nenastavila. Layouty z conf http.layout_error_header/body.

=cut

sub e400 {
    my $self = shift;
    $self->printErrorPage('e400', 400, $STATUS_TITLE{400}, 'error_bad_parameter');
    return;
}

=head2 B<[Public] e401()>

    Vykresli chybovou stranku 401 (pristup odepren), messenger error_access_denied.

=cut

sub e401 {
    my $self = shift;
    $self->printErrorPage('e401', 401, $STATUS_TITLE{401}, 'error_access_denied');
    return;
}

=head2 B<[Public] e404()>

    Vykresli chybovou stranku 404 (stranka nenalezena), messenger error_page_not_found.
    Adresa requestu se v textu vypisuje escapovana.

=cut

sub e404 {
    my $self = shift;
    $self->printErrorPage('e404', 404, $STATUS_TITLE{404}, 'error_page_not_found');
    return;
}

=head2 B<[Public] e500()>

    Vykresli chybovou stranku 500 (interni chyba/pad metody), messenger error_hups.

=cut

sub e500 {
    my $self = shift;
    $self->printErrorPage('e500', 500, $STATUS_TITLE{500}, 'error_hups');
    return;
}

=head2 B<[Public] status($code | { status => $code, msg => $klic, headers => {...} })>

    Vykresli chybovou stranku pro libovolny stavovy kod 400-599. Vola ji engine pro navratove
    kody stranek, ktere nemaji vlastni funkci (403, 405, 429, 503, ...):

      $PAGES->callPageMethod('errorPage', 'status', 403);
      $PAGES->callPageMethod('errorPage', 'status', {status => 405, headers => {Allow => 'POST'}});
      $PAGES->callPageMethod('errorPage', 'status', {status => 403, msg => 'error_csrf'});

    Text zpravy: rb.msg.error_<kod> pro 400, 401, 403, 404, 405, 429, 500 a 503, jinak obecny
    rb.msg.error_status; msg => 'klic' vybere jiny text (napr. error_csrf). headers jsou dalsi
    hlavicky odpovedi (Allow, Retry-After). Pokud stranka pred navratem kodu nastavila vlastni
    messenger, zobrazi se ten.

    Metoda neni registrovana jako akce (func), z URL ji zavolat nelze. Bez platneho kodu vraci 404
    a nic netiskne.

=cut

sub status {
    my ($self, $arg) = @_;

    my ($code, $key, $headers);
    if (ref($arg) eq 'HASH') {
        ($code, $key, $headers) = ($arg->{'status'}, $arg->{'msg'}, $arg->{'headers'});
    } elsif (!ref($arg)) {
        $code = $arg;
    }

    return 404 unless (defined($code) and !ref($code) and $code =~ /\A[45][0-9]{2}\z/);

    my $known = exists($STATUS_TITLE{$code});
    $key = ($known ? "error_$code" : 'error_status') unless (defined($key) and !ref($key) and $key =~ /\A\w+\z/);

    $self->printErrorPage(($known ? "e$code" : 'estatus'), $code, ($known ? $STATUS_TITLE{$code} : 'Error'), $key, 'headers' => $headers);
    return;
}

=head2 B<[Public] cgi_error()>

    Vykresli chybu, kterou ohlasil modul CGI pri cteni requestu (napr. "413 Request entity too
    large" pri prekroceni pwe.cgi_maxfilesize). Text chyby se bere primo z objektu CGI aktualniho
    requestu ($USER->getCGI()->cgi_error()), nikdy z parametru requestu. Akce je jen pro engine
    (atribut internal, z URL 404); bez skutecne chyby vraci 404 a nic netiskne. Stavovy kod je
    cislo na zacatku textu chyby (400-599), jinak 400; text se do stranky vypisuje escapovany.

=cut

sub cgi_error {
    my $self = shift;

    my $cgi   = $USER->getCGI();
    my $error = ((ref($cgi) and UNIVERSAL::can($cgi, 'cgi_error')) ? $cgi->cgi_error() : undef);

    return 404 unless (defined($error) and !ref($error) and length($error));

    my $status = (($error =~ /\A([45][0-9]{2})(?![0-9])/) ? $1 : 400);

    # text chyby do HTML: ridici znaky jako mezera, znaky HTML jako entity
    $error =~ s/[\x00-\x1f\x7f]+/ /g;

    $self->printErrorPage('cgi_error', $status, 'CGI Error', 'error_cgi_error', 'cgi_error' => $VALIDATE->escape_html($error));
    return;
}

1;
