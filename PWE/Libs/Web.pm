package Libs::Web;

=head1 NAME

Libs::Web - render vrstva: Template Toolkit sablony, HTTP hlavicky, layouty, AJAX (JSON), resource bundle (i18n)

=head1 POPIS

    Do stranek se dostava pres vzhled (Sites::*). genTmpl doplnuje do kazde sablony automaticke promenne
    (script_name, idp, cookie_id, use_language, rb_list, http_host, csrf_token, ...). Sablony: *.tmpl (bez
    chompu), *.html/*.css/*.js (s chompem a trimem), jinak inline retezec. INCLUDE_PATH = pwe.home, pwe.core.

    HTTP hlavicky sestavuje printHttpHeader z tabulky typu primo v Perlu: jedna spolecna radka session
    cookie (atributy z konfigurace), bezpecnostni hlavicky a hodnoty bez CR/LF. Sablona
    templates/HttpHeader<Typ>.tmpl ve webu ma stale prednost (viz printHttpHeader).

    Filtry sablon navic k Template Toolkitu: js (retezec JavaScriptu), json (JSON retezec), attr (hodnota
    HTML atributu), niceprice, number, money a date (formatovani podle jazyka requestu); vmetoda
    json pro hash, pole i skalar.

=cut

use strict;
use JSON;
use Template;

use Sys::Hostname;
use Time::HiRes ();
use File::Basename;
use Cz::Cstocs 'utf8_ascii';
use Cwd ();
use Digest::MD5 ();
use Time::Local ();
use Libs::Json ();
use Libs::Format ();

my ($CONF, $LOG, $VALIDATE, $DBI, $USER);

# Typy HTTP hlavicek pro printHttpHeader(type => ...):
#   tmpl     - sablona templates/HttpHeader<tmpl>.tmpl, kterou si web muze dodat (pak ma prednost)
#   ct       - Content-Type (u typu font, image, static a ajax se sklada z argumentu / konfigurace)
#   cache    - pocet sekund (verejne cacheovatelna odpoved), 'private' (stahovani), jinak no-store
#   cookie   - 0 = bez session cookie (cacheovatelne odpovedi cookie neposilaji nikdy)
#   need     - povinny argument; bez nej se posle bezna HTML hlavicka (puvodni chovani) a zapise chyba
#   status   - vychozi stavovy kod
#   redirect - nazev hlavicky s cilem presmerovani (argument redirect_link)
my %HEADER_TYPE = (
    ''              => {tmpl => 'Standart',     ct => 'text/html; charset=UTF-8'},
    'plain'         => {tmpl => 'Plain',        ct => 'text/plain; charset=UTF-8'},
    'ajax'          => {tmpl => 'Ajax',         ct => 'text/xml; charset=UTF-8'},
    'json'          => {tmpl => 'Json',         ct => 'application/json; charset=UTF-8'},
    'svg_xml'       => {tmpl => 'SVGXML',       ct => 'image/svg+xml; charset=UTF-8'},
    'ajax_redirect' => {tmpl => 'AjaxRedirect', ct => 'text/plain; charset=UTF-8', redirect => 'AjaxRedirect'},
    'redirect'      => {tmpl => 'Redirect',     ct => 'text/html; charset=UTF-8', redirect => 'Location', status => 302},
    'css'           => {tmpl => 'Css',          ct => 'text/css; charset=UTF-8', cache => 172800, cookie => 0},
    'js'            => {tmpl => 'Javascript',   ct => 'text/javascript; charset=UTF-8', cache => 172800, cookie => 0},
    'font'          => {tmpl => 'Font',         cache => 172800, cookie => 0},
    'image'         => {tmpl => 'Image',        need => 'image', cache => 604800, cookie => 0},
    'static'        => {tmpl => 'Static',       need => 'content_type', cache => 604800, cookie => 0},
    'file'          => {tmpl => 'OctetStream',  need => 'filename', ct => 'application/octet-stream', cache => 'private'},
    'csvdown'       => {tmpl => 'CsvDownload',  ct => 'text/csv; charset=UTF-8', cache => 'private'},
    'error'         => {tmpl => 'Error',        ct => 'text/html; charset=UTF-8', status => 500},
    '400'           => {tmpl => '400',          ct => 'text/html; charset=UTF-8', status => 400},
    '401'           => {tmpl => '401',          ct => 'text/html; charset=UTF-8', status => 401},
    '404'           => {tmpl => '404',          ct => 'text/html; charset=UTF-8', status => 404},
    '500'           => {tmpl => '500',          ct => 'text/html; charset=UTF-8', status => 500},
);

# Vychozi bezpecnostni hlavicky (conf http.security_headers je nahrazuje cele, {} je vypina).
my %SECURITY_HEADERS = (
    'X-Content-Type-Options' => 'nosniff',
    'X-Frame-Options'        => 'SAMEORIGIN',
    'Referrer-Policy'        => 'strict-origin-when-cross-origin',
);

# Kod jazyka pro atribut <html lang> podle jazyka enginu (conf http.lang_codes doplnuje / prepisuje).
my %LANG_CODE = (
    'CZE' => 'cs', 'CZ'  => 'cs', 'CS'  => 'cs', 'CES' => 'cs', 'EN'  => 'en', 'ENG' => 'en', 'SK'  => 'sk', 'SVK' => 'sk',
    'SLK' => 'sk', 'DE'  => 'de', 'GER' => 'de', 'DEU' => 'de', 'PL'  => 'pl', 'POL' => 'pl', 'HU'  => 'hu', 'HUN' => 'hu',
    'FR'  => 'fr', 'FRA' => 'fr', 'FRE' => 'fr', 'ES'  => 'es', 'ESP' => 'es', 'SPA' => 'es', 'IT'  => 'it', 'ITA' => 'it',
    'RU'  => 'ru', 'RUS' => 'ru', 'UK'  => 'uk', 'UKR' => 'uk', 'UA'  => 'uk',
);

my @DAY_NAME   = qw(Sun Mon Tue Wed Thu Fri Sat);
my @MONTH_NAME = qw(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec);

# platny nazev HTTP hlavicky / cookie (token podle RFC 7230)
my $TOKEN_RE = qr/\A[!#\$%&'*+.^_`|~0-9A-Za-z-]+\z/;

# Urovne zprav pro addMessage: zapis volajiciho => trida alertu Bootstrapu.
my %MESSAGE_LEVEL = ('success' => 'success', 'ok' => 'success', 'info' => 'info', 'warning' => 'warning', 'danger' => 'danger', 'error' => 'danger');

# Vestavene texty listy souhlasu s cookies (templates/cookie_consent.html) podle kodu jazyka; web je
# prepise klici rb.consent.<klic>.
my %CONSENT_LABELS = (
    'cs' => {
        'title'                => "Cookies na tomto webu",
        'text'                 => "Nezbytn\xc3\xa9 cookies web pot\xc5\x99ebuje ke sv\xc3\xa9mu fungov\xc3\xa1n\xc3\xad. Ostatn\xc3\xad pou\xc5\xbeijeme jen s va\xc5\xa1\xc3\xadm souhlasem.",
        'all'                  => "Povolit v\xc5\xa1e",
        'necessary'            => "Jen nezbytn\xc3\xa9",
        'settings'             => "Nastaven\xc3\xad",
        'save'                 => "Ulo\xc5\xbeit v\xc3\xbdb\xc4\x9br",
        'open'                 => "Nastaven\xc3\xad cookies",
        'cat_necessary'        => "Nezbytn\xc3\xa9",
        'cat_necessary_desc'   => "P\xc5\x99ihl\xc3\xa1\xc5\xa1en\xc3\xad, ko\xc5\xa1\xc3\xadk a zabezpe\xc4\x8den\xc3\xad. V\xc5\xbedy zapnut\xc3\xa9.",
        'cat_analytics'        => "Analytick\xc3\xa9",
        'cat_analytics_desc'   => "M\xc4\x9b\xc5\x99en\xc3\xad n\xc3\xa1v\xc5\xa1t\xc4\x9bvnosti, kter\xc3\xa9 pom\xc3\xa1h\xc3\xa1 web zlep\xc5\xa1ovat.",
        'cat_marketing'        => "Marketingov\xc3\xa9",
        'cat_marketing_desc'   => "P\xc5\x99izp\xc5\xafsoben\xc3\xad reklamy na tomto i jin\xc3\xbdch webech.",
        'cat_preferences'      => "Preferen\xc4\x8dn\xc3\xad",
        'cat_preferences_desc' => "Zapamatov\xc3\xa1n\xc3\xad va\xc5\xa1ich voleb, nap\xc5\x99\xc3\xadklad jazyka.",
    },
    'en' => {
        'title'                => "Cookies on this website",
        'text'                 => "Necessary cookies make the website work. We use the others only with your consent.",
        'all'                  => "Accept all",
        'necessary'            => "Necessary only",
        'settings'             => "Settings",
        'save'                 => "Save selection",
        'open'                 => "Cookie settings",
        'cat_necessary'        => "Necessary",
        'cat_necessary_desc'   => "Sign-in, basket and security. Always on.",
        'cat_analytics'        => "Analytics",
        'cat_analytics_desc'   => "Visit statistics that help us improve the website.",
        'cat_marketing'        => "Marketing",
        'cat_marketing_desc'   => "Personalised advertising on this and other websites.",
        'cat_preferences'      => "Preferences",
        'cat_preferences_desc' => "Remembering your choices, such as language.",
    },
);

# Klice stavu souhlasu, ktere nesmi byt nazvem kategorie (necessary je vzdy povolena).
my %CONSENT_RESERVED = map { $_ => 1 } qw(enabled decided version cookie days path categories labels necessary);

# Typ obsahu podle pripony pro sendFile a sendData; neznama pripona = application/octet-stream.
my %SEND_MIME = (
    'pdf'  => 'application/pdf',
    'zip'  => 'application/zip',
    'gz'   => 'application/gzip',
    'csv'  => 'text/csv; charset=UTF-8',
    'txt'  => 'text/plain; charset=UTF-8',
    'ics'  => 'text/calendar; charset=UTF-8',
    'json' => 'application/json; charset=UTF-8',
    'xml'  => 'application/xml',
    'png'  => 'image/png',
    'jpg'  => 'image/jpeg',
    'jpeg' => 'image/jpeg',
    'gif'  => 'image/gif',
    'webp' => 'image/webp',
    'avif' => 'image/avif',
    'mp4'  => 'video/mp4',
    'webm' => 'video/webm',
    'mp3'  => 'audio/mpeg',
    'ogg'  => 'audio/ogg',
    'wav'  => 'audio/wav',
    'doc'  => 'application/msword',
    'docx' => 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'xls'  => 'application/vnd.ms-excel',
    'xlsx' => 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'odt'  => 'application/vnd.oasis.opendocument.text',
    'ods'  => 'application/vnd.oasis.opendocument.spreadsheet',
);

# Typy, ktere prohlizec smi zobrazit primo (inline => 1). Jine typy (html, svg, xml) by bezely
# jako stranka webu, proto jdou vzdy jako priloha.
my $SEND_INLINE_RE = qr{\A(?:image/(?:png|jpeg|gif|webp|avif)|application/pdf|text/plain|audio/[a-z0-9.+-]+|video/[a-z0-9.+-]+)\s*(?:;|\z)}i;

# host[:port] nebo [IPv6][:port] - cokoli jineho v hlavicce Host se nepouzije
my $HOST_RE = qr/\A(?:[A-Za-z0-9._-]+|\[[0-9A-Fa-f:.]+\])(?::[0-9]{1,5})?\z/;

# Cache resource bundlu (viz resourceBundleLoad). Zije cely proces a je spolecna vsem objektum
# (Libs::Web i vzhledy): klicem je vzdy absolutni cesta a otisk souboru (zarizeni, inode, cas
# zmeny, velikost), takze zmena souboru znamena novy zaznam.
#   %RB_FILE  - cesta souboru => { sig, pure, text }
#   %RB_CACHE - seznam souboru s otisky => vyhodnoceny hash rb (undef = vyhodnoceni selhalo)
my %RB_FILE  = ();
my %RB_CACHE = ();

# Nejvyssi pocet zaznamu v %RB_CACHE a %RB_FILE; pri prekroceni se cache vyprazdni.
our $RB_CACHE_MAX = 500;

# "Staticky" resource bundle: soubor, ktery krome bilych znaku obsahuje jen jednoradkove komentare
# [% # ... %] a prirazeni textu [% [SET] rb.klic[.podklic] = "text" %] nebo pole textu
# [% rb.klic = ["tvar 1", "tvar 2"] %] (tvary mnozneho cisla) bez interpolace promennych
# (v uvozovkach zadny znak dolaru, ktery neni uvozen zpetnym lomitkem; v apostrofech cokoli).
# Vysledek takoveho souboru nezavisi na promennych renderu, takze ho lze vyhodnotit jednou.
my $RB_STRING = qr/"(?:[^"\\\$]|\\.)*"|'(?:[^'\\]|\\.)*'/s;
my $RB_LIST   = qr/\[\s*(?:$RB_STRING\s*(?:,\s*$RB_STRING\s*)*(?:,\s*)?)?\]/;
my $RB_ASSIGN = qr/(?:SET\s+)?rb(?:\.[A-Za-z_][A-Za-z0-9_]*)+\s*=\s*(?:$RB_STRING|$RB_LIST)/;
my $RB_STATIC = qr/\A(?:\s++|\[%[-+~=]?\s*(?:\#(?:(?!%\])[^\n])*|$RB_ASSIGN(?:\s*;\s*$RB_ASSIGN)*\s*;?\s*)[-+~=]?%\])*\z/;

my $JSON_ENCODER = JSON->new->utf8(0)->canonical(1)->allow_nonref(1)->allow_blessed(1);

=head2 B<[Public] new($conf,$log,$validate,$dbi,$user)>

    Konstruktor render vrstvy. Drzi nazev skriptu (pwe.cgi_script_name), vychozi layouty
    (templates/LayoutHeader.html, templates/LayoutBody.html), mapu resource bundlu (rb_map),
    buffer AJAX odpovedi, id stranky (idp) a metadata stranky (meta). Do stranek se typicky
    nedostava primo, ale pres fasadu Sites::<Vzhled> (Site_Default apod.).

=cut

sub new {
    my ($class, $conf, $log, $validate, $dbi, $user) = @_;

    $DBI      = $dbi;
    $LOG      = $log;
    $CONF     = $conf;
    $USER     = $user;
    $VALIDATE = $validate;

    my $self = {
        'script_name'   => $CONF->getValue("pwe", "cgi_script_name", basename($0)),
        'layout_header' => "templates/LayoutHeader.html",
        'layout_body'   => "templates/LayoutBody.html",
        'rb_map'        => {},
        'ajax'          => {},
        'meta'          => {},
        'idp'           => undef,
        'output'        => 0,        # 1 = v tomto requestu uz tato vrstva neco vytiskla (isOutputStarted)
        'cookie_off'    => 0,        # 1 = v tomto requestu se session cookie neposila (setSessionCookie)
    };

    bless $self, $class;

    return $self;
}

=head2 B<[Public] isDevelopment()>

    Vraci 1, kdyz engine bezi ve vyvojovem rezimu (conf pwe.development, viz
    Libs::Config::isDevelopment), jinak 0 - i pred vznikem objektu. Lze volat jako metodu objektu
    i tridy (Libs::Web->isDevelopment()); pouziva ji templates/DumpData.tmpl, aby vypis dat sablon
    nezavisel na promenne sablony conf_development.

=cut

sub isDevelopment {
    return ((ref($CONF) and $CONF->can('isDevelopment') and $CONF->isDevelopment()) ? 1 : 0);
}

=head2 B<[Public] getValue($key,$def)>

    Metoda vraci hodnotu atributu objektu $key (napr. 'idp', 'script_name', 'layout_body').
    Pokud atribut neexistuje, vraci $def (existujici atribut s hodnotou undef vraci undef).

=cut

sub getValue {
    my ($self, $key, $def) = @_;

    return $def unless (exists($self->{$key}));
    return $self->{$key};
}

=head2 B<[Public] getScriptName()>

    Metoda vraci nazev CGI skriptu enginu (conf pwe.cgi_script_name, vychozi 'pwe.fcgi').
    V sablonach je dostupny jako promenna script_name a pouziva se pri sestavovani odkazu
    a akci formularu.

=cut

sub getScriptName {
    my $self = shift;
    return $self->getValue("script_name", 'pwe.fcgi');
}

=head2 B<[Public] addResourceBundlePagePath($page,$lang,$rbpath)>

    Metoda prida do mapy resource bundlu (rb_map) cestu $rbpath (relativni k pwe.home)
    k souboru rb*.tmpl pro stranku $page a jazyk $lang. Vola ji Libs::Pages::registerResourceBundle
    pri nacitani stranky. Mapa pak vypada napr. takto:

    'pagename' => {
        'CZE' => [
            'Entities/MailQueue/rb.tmpl',
            'Entities/Session/rb.tmpl',
            'Services/DBTable/rb.tmpl',
            'Sites/Default/rb.tmpl',
            'Pages/pagename/rb.tmpl',
        ],
        'EN' => [
            'Entities/MailQueue/rb_EN.tmpl',
            'Entities/Session/rb_EN.tmpl',
            'Services/DBTable/rb_EN.tmpl',
            'Sites/Default/rb_EN.tmpl',
            'Pages/pagename/rb_EN.tmpl',
        ],
    }

=cut

sub addResourceBundlePagePath {
    my ($self, $page, $lang, $rbpath) = @_;
    $self->{'rb_map'}->{$page} = {} unless (exists($self->{'rb_map'}->{$page}));
    $self->{'rb_map'}->{$page}->{$lang} = [] unless (exists($self->{'rb_map'}->{$page}->{$lang}));
    push(@{$self->{'rb_map'}->{$page}->{$lang}}, $rbpath);
}

=head2 B<[Public] delResourceBundlePagePaths($page)>

    Metoda smaze z mapy resource bundlu vsechny zaznamy (pro vsechny jazyky) stranky $page.
    Vola se pri odregistrovani stranky (Libs::Pages::unloadPage).

=cut

sub delResourceBundlePagePaths {
    my ($self, $page) = @_;
    delete $self->{'rb_map'}->{$page};
}

=head2 B<[Public] getResourceBundleList($page,$lang)>

    Metoda vraci referenci na pole (kopii) cest ke vsem resource bundlum, ktere jsou prirazeny
    strance $page a jazyku $lang. Pokud stranka nebo jazyk v mape nejsou, vraci prazdne pole [].
    Pouziva ji genTmpl pro sestaveni promenne rb_list.

=cut

sub getResourceBundleList {
    my ($self, $page, $lang) = @_;

    return [] unless (defined($page) and defined($lang));
    return [] unless (exists($self->{'rb_map'}->{$page}));
    return [] unless (exists($self->{'rb_map'}->{$page}->{$lang}));
    return [@{$self->{'rb_map'}->{$page}->{$lang}}];
}

=head2 B<[Private] resourceBundleFile($rbpath)>

    Vrati zaznam o souboru resource bundlu $rbpath (cesta relativni ke koreni; hleda se nejdrive
    ve webu, pak v enginu - stejne jako sablony): { sig, pure, text }. sig je otisk souboru
    (absolutni cesta, zarizeni, inode, cas zmeny, velikost), pure = 1, kdyz je soubor staticky
    (jen prirazeni textu a poli textu bez promennych, viz $RB_STATIC), text je jeho obsah (jen
    u statickeho).
    Zaznam se drzi v cache procesu, dokud se otisk nezmeni. Neexistujici nebo necitelny soubor
    vraci undef.

=cut

sub resourceBundleFile {
    my ($self, $rbpath) = @_;

    return undef unless (defined($rbpath) and !ref($rbpath) and length($rbpath));

    my $root = $CONF->resolveFile($rbpath);
    return undef unless (defined($root));

    my $file = $root . $rbpath;
    my @stat = Time::HiRes::stat($file);
    return undef unless (@stat);

    my $sig    = join(":", $file, @stat[0, 1, 9, 7]);
    my $record = $RB_FILE{$file};
    return $record if ($record and $record->{'sig'} eq $sig);

    my $text = undef;
    if (open(my $fh, '<:raw', $file)) {
        local $/ = undef;
        $text = <$fh>;
        close($fh);
    }
    return undef unless (defined($text));

    %RB_FILE = () if (scalar(keys %RB_FILE) >= $RB_CACHE_MAX);

    my $pure = (($text =~ $RB_STATIC) ? 1 : 0);
    $record = {'sig' => $sig, 'pure' => $pure, 'text' => ($pure ? $text : undef)};
    $RB_FILE{$file} = $record;
    return $record;
}

=head2 B<[Private] resourceBundleLoad($rb,$rb_list)>

    Naplni hash $rb texty resource bundlu ze seznamu $rb_list z cache procesu. Vola ji sablona
    templates/resource_bundle.tmpl (pwe.rb_load(rb, rb_list)); vraci 1, kdyz texty doplnila, a 0,
    kdyz je sablona ma vyhodnotit sama (PROCESS kazdeho souboru jako pred verzi 3.0.0).

    Z cache se bere jen seznam, jehoz VSECHNY soubory jsou staticke (viz resourceBundleFile):
    takove texty nezavisi na promennych renderu, proto se vyhodnoti jednou (pri prvnim pouziti
    a po zmene nektereho souboru) a dalsi rendery - hlavicka i telo stranky, dalsi requesty -
    dostanou kopii. Seznam s jedinym souborem, ktery pouziva promenne ("Chyba $status"), podminky
    nebo jine direktivy, se nekesuje vubec. Hodnoty z cache se do $rb doplnuji po klicich (vnorene
    hashe se slucuji), takze klice, ktere si volajici v rb predal sam, zustavaji - stejne jako
    pri vyhodnoceni sablonou.

    conf pwe.rb_cache => 0 cache vypina (metoda vraci 0).

=cut

sub resourceBundleLoad {
    my ($self, $rb, $rb_list) = @_;

    return 0 unless ((ref($rb) eq 'HASH') and (ref($rb_list) eq 'ARRAY'));
    return 0 unless ($CONF->getValue("pwe", "rb_cache", 1));

    my @files = ();
    foreach my $rbpath (@{$rb_list}) {
        my $record = $self->resourceBundleFile($rbpath);
        return 0 unless ($record and $record->{'pure'});
        push(@files, $record);
    }

    my $key = join("\n", map { $_->{'sig'} } @files);

    unless (exists($RB_CACHE{$key})) {
        %RB_CACHE = () if (scalar(keys %RB_CACHE) >= $RB_CACHE_MAX);
        $RB_CACHE{$key} = $self->resourceBundleEvaluate(\@files);
    }

    my $cached = $RB_CACHE{$key};
    return 0 unless (ref($cached) eq 'HASH');

    resourceBundleMerge($rb, $cached);
    return 1;
}

=head2 B<[Private] resourceBundleEvaluate($files)>

    Vyhodnoti staticke soubory resource bundlu (zaznamy z resourceBundleFile) v danem poradi do
    jednoho hashe a vrati ho. Texty vyhodnocuje Template Toolkit, takze uvozovky a zpetna lomitka
    maji presne stejny vyznam jako pri PROCESS souboru; obsah se predava jako text, aby vysledek
    nezavisel na cache prelozenych sablon. Pouziva vlastni objekt Template (stejne nastaveni jako
    pro soubory *.tmpl), protoze se vola z rozbehnuteho renderu a nesmi mu zmenit stash ani
    tabulku bloku. Pri chybe sablony vraci undef (chybu ohlasi az bezne vyhodnoceni sablonou).

=cut

sub resourceBundleEvaluate {
    my ($self, $files) = @_;

    $LOG->delay("gen_rb_cache");

    my $TEMPLATE = $self->genTemplateObject('rb_cache' => 1);
    my %vars     = ('rb' => {});
    my $ok       = 1;

    foreach my $record (@{$files}) {
        my ($text, $out) = ($record->{'text'}, "");
        next if ($TEMPLATE->process(\$text, \%vars, \$out));
        $ok = 0;
        last;
    }

    $LOG->delay("gen_rb_cache", "Evaluated resource bundle (" . scalar(@{$files}) . " files)");

    return undef unless ($ok and (ref($vars{'rb'}) eq 'HASH'));
    return $vars{'rb'};
}

=head2 B<[Private] resourceBundleMerge($dst,$src)>

    Funkce (ne metoda): zkopiruje hodnoty hashe $src do hashe $dst. Vnorene hashe slucuje po
    klicich (a kopiruje - render nesmi dostat odkaz do cache), ostatni hodnoty prepisuje.

=cut

sub resourceBundleMerge {
    my ($dst, $src) = @_;
    foreach my $key (keys %{$src}) {
        my $value = $src->{$key};
        if (ref($value) eq 'HASH') {
            $dst->{$key} = {} unless (ref($dst->{$key}) eq 'HASH');
            resourceBundleMerge($dst->{$key}, $value);
        } elsif (ref($value) eq 'ARRAY') {
            $dst->{$key} = [@{$value}];
        } else {
            $dst->{$key} = $value;
        }
    }
    return $dst;
}

=head2 B<[Public] printHttpHeader(type => $typ, %opt)>

    Vytiskne HTTP hlavicku odpovedi. Hlavicka se sklada v Perlu z tabulky typu; hodnoty od
    volajiciho se oriznou na prvnim ridicim znaku (CR/LF), takze pres ne nejde vlozit dalsi
    hlavicka ani telo odpovedi.

    Typy (type): bez typu = HTML, plain, ajax (JSON odpoved pro pwe.js; Content-Type z conf
    http.ajax_content_type, vychozi text/xml kvuli starsim kopiim pwe.js), json (application/json),
    svg_xml, css, js, font (+font), image (+image), static (+content_type), file (+filename, priloha),
    csvdown (+csv_filename), redirect (+redirect_link; vychozi Status 302, volba status => 301|302|303|307|308),
    ajax_redirect (+redirect_link, hlavicka AjaxRedirect pro pwe.js), 400, 401, 404, 500 a error
    (+status: tri cislice, jinak 500). Neznamy typ nebo chybejici povinny argument (image, filename,
    content_type) posle HTML hlavicku jako drive a zapise chybu do logu.

    Volby pro kazdy typ:
      status  => 304                    stavovy kod (tri cislice)
      headers => { Nazev => 'hodnota' } dalsi hlavicky; prepisi stejnojmennou hlavicku, undef ji odebere
      cache   => 'no-store' | 'private' | sekundy   prepise cache hlavicky typu (sekundy = verejne
                                        cacheovatelne, 'private' = jen prohlizec, pred pouzitim overit)
      etag    => $verze                 hlavicka ETag (retezec, ktery se meni s obsahem; viz notModified)
      last_modified => $epocha          hlavicka Last-Modified
      cookie  => 0                      neposilat session cookie
      log_output => 1                   zapise hlavicku do logu

    Session cookie: jedna radka Set-Cookie pro vsechny typy krome cacheovatelnych (css, js, font,
    image, static - ty cookie neposilaji nikdy) a krome requestu, ve kterem ji vypnul
    setSessionCookie(0). Atributy z konfigurace: http.cookie_httponly
    (vychozi 1), http.cookie_samesite (Lax; prazdne = bez atributu; None vynuti Secure),
    http.cookie_secure ('auto' = pri HTTPS, 1/0 = vzdy/nikdy), http.cookie_domain (vychozi zadna =
    cookie jen pro aktualni host; 'host' = puvodni chovani, domena z hlavicky Host). Expirace:
    http.cookie_expire_day, jinak http.cookie_expire_guest, jinak 100 dni. Bez http.cookie_domain
    se klientovi, ktery posila dve stejnojmenne cookie (nebo dostava nove sid), jednou smaze stara
    cookie s atributem domain (http.cookie_legacy_cleanup, vychozi 1).

    Bezpecnostni hlavicky: conf http.security_headers (hash nazev => hodnota; vychozi
    X-Content-Type-Options: nosniff, X-Frame-Options: SAMEORIGIN,
    Referrer-Policy: strict-origin-when-cross-origin; {} je vypina). K nim conf http.hsts (hodnota
    Strict-Transport-Security, posila se jen pri HTTPS) a http.csp (hodnota Content-Security-Policy;
    s http.csp_report_only = 1 se posila jako Content-Security-Policy-Report-Only) - vychozi prazdne
    = neposilat. Stranka, ktera potrebuje jinou politiku, ji preda volbou headers
    ('Content-Security-Policy' => "...", undef hlavicku odebere).

    Web si muze hlavicku typu prepsat sablonou templates/HttpHeader<Typ>.tmpl (Standart, Plain,
    Ajax, AjaxRedirect, Redirect, Css, Javascript, Font, Image, Static, OctetStream, CsvDownload,
    SVGXML, Error, 400, 401, 404, 500, Json): sablona urcuje stav, typ obsahu a cache; session
    cookie a bezpecnostni hlavicky i tak doplni engine (radku Set-Cookie session ze sablony nahradi).

=cut

sub printHttpHeader {
    my ($self, %tmpl) = @_;

    my $type = ((defined($tmpl{'type'}) and !ref($tmpl{'type'})) ? $tmpl{'type'} : '');
    my $def  = $HEADER_TYPE{$type};

    # hodnoty od volajiciho bez ridicich znaku (CR/LF) - plati pro vestavene hlavicky i pro sablonu webu
    my %value;
    foreach my $key (keys %tmpl) {
        $value{$key} = (ref($tmpl{$key}) ? $tmpl{$key} : headerValue($tmpl{$key}));
    }

    if (!$def) {
        $LOG->error("printHttpHeader: unknown type '" . headerValue($type) . "', text/html header used");
        $def = $HEADER_TYPE{''};
    } elsif ($def->{'need'} and (ref($value{$def->{'need'}}) or !length($value{$def->{'need'}}))) {
        $LOG->error("printHttpHeader: type '$type' needs argument '" . $def->{'need'} . "', text/html header used");
        $def = $HEADER_TYPE{''};
    }

    # stavovy kod: jen tri cislice; typ error bez platneho kodu = 500, redirect jen presmerovaci kody
    my $status = $def->{'status'};
    my $wanted = $value{'status'};
    if (defined($wanted) and !ref($wanted) and length($wanted)) {
        if ($def->{'redirect'} and $def->{'status'}) {
            $status = $wanted if ($wanted =~ /\A30[12378]\z/);
        } elsif ($wanted =~ /\A[1-5][0-9]{2}\z/) {
            $status = $wanted;
        } elsif ($type ne 'error') {
            $LOG->error("printHttpHeader: invalid status ignored");
        }
    }

    my $head;
    my $override = "templates/HttpHeader" . $def->{'tmpl'} . ".tmpl";
    if (defined($CONF->resolveFile($override))) {

        # sablona hlavicky ve webu: urcuje radky hlavicky, cookie a bezpecnostni hlavicky doplni engine
        my $days = $CONF->getValue("http", "cookie_expire_day", $CONF->getValue("http", "cookie_expire_guest", 100));
        my $text = $self->genTmpl($override, %value, 'status' => $status, 'http_gmt_date' => httpDate(time()), 'cookie_expire_date' => httpDate(time() + 86400 * $days, '-'));
        my $name = $self->cookieName();
        foreach my $line (split(/\r?\n/, $text)) {
            my ($h, $v) = ($line =~ /\A([^:\s]+):\s*(.*)\z/);
            next unless (defined($h) and $h =~ $TOKEN_RE);
            if (lc($h) eq 'status') {
                $status = $1 if (!defined($tmpl{'status'}) and $v =~ /\A([1-5][0-9]{2})(?![0-9])/);
                next;
            }
            next if (lc($h) eq 'set-cookie' and $v =~ /\A\Q$name\E=/);
            push(@{$head}, [$h, $v]);
        }
    }

    unless ($head) {
        $head = [['Date', httpDate(time())]];

        if ($def->{'redirect'}) {
            my $link = $value{'redirect_link'};
            $link = $CONF->getValue("http", "http_host_path", "/") unless (defined($link) and !ref($link) and length($link));
            push(@{$head}, [$def->{'redirect'}, $link]);
        }

        my $cache = ((defined($value{'cache'}) and !ref($value{'cache'}) and length($value{'cache'})) ? $value{'cache'} : $def->{'cache'});
        if (defined($cache) and $cache =~ /\A[0-9]+\z/ and $cache > 0) {
            push(@{$head}, ['Cache-Control', "max-age=" . ($cache + 0) . ", public"]);
        } elsif (defined($cache) and $cache eq 'private') {
            push(@{$head}, ['Cache-Control', 'private, max-age=0, must-revalidate']);
        } else {
            push(@{$head}, ['Pragma', 'no-cache'], ['Cache-Control', 'max-age=0, no-store, no-cache, must-revalidate']);
        }

        my $content_type = $def->{'ct'};
        if ($type eq 'font') {
            $content_type = 'font/' . mimeToken($value{'font'}, 'woff2');
        } elsif ($type eq 'image' and $def->{'need'}) {
            $content_type = 'image/' . mimeToken($value{'image'}, 'png');
        } elsif ($type eq 'static' and $def->{'need'}) {
            $content_type = $value{'content_type'};
        } elsif ($type eq 'ajax') {
            $content_type = $CONF->getValue("http", "ajax_content_type", $def->{'ct'});
        }
        push(@{$head}, ['Content-Type', $content_type]);

        if ($type eq 'file' and $def->{'need'}) {
            push(@{$head}, ['Content-disposition', contentDisposition($value{'filename'})]);
        } elsif ($type eq 'csvdown') {
            push(@{$head}, ['Content-disposition', contentDisposition((defined($value{'csv_filename'}) and !ref($value{'csv_filename'}) and length($value{'csv_filename'})) ? $value{'csv_filename'} : 'download.csv')]);
        }
    }

    my @out;
    push(@out, ['Status', $status]) if (defined($status));

    my $cookie = (exists($def->{'cookie'}) ? $def->{'cookie'} : 1);
    $cookie = 0 if (exists($tmpl{'cookie'}) and !$tmpl{'cookie'});
    $cookie = 0 if ($self->{'cookie_off'});
    push(@out, $self->cookieHeaders()) if ($cookie);

    push(@out, @{$head});

    # bezpecnostni hlavicky, ktere odpoved jeste nema
    my $security = $CONF->getValue("http", "security_headers", \%SECURITY_HEADERS);
    if (ref($security) eq 'HASH') {
        my %have = map { lc($_->[0]) => 1 } @out;
        foreach my $name (sort keys %{$security}) {
            next unless ($name =~ $TOKEN_RE and defined($security->{$name}) and length($security->{$name}));
            push(@out, [$name, $security->{$name}]) unless ($have{lc($name)});
        }
    }

    # Strict-Transport-Security (jen odpoved pres HTTPS) a Content-Security-Policy z konfigurace;
    # hlavicku, kterou odpoved uz ma (http.security_headers, sablona hlavicky webu), engine nepridava
    {
        my %have = map { lc($_->[0]) => 1 } @out;
        my $hsts = $CONF->getValue("http", "hsts", "");
        if (defined($hsts) and !ref($hsts) and length($hsts) and !$have{'strict-transport-security'} and $USER->isHttps()) {
            push(@out, ['Strict-Transport-Security', $hsts]);
        }
        my $csp = $CONF->getValue("http", "csp", "");
        if (defined($csp) and !ref($csp) and length($csp)) {
            my $name = ($CONF->getValue("http", "csp_report_only", 0) ? 'Content-Security-Policy-Report-Only' : 'Content-Security-Policy');
            push(@out, [$name, $csp]) unless ($have{lc($name)});
        }
    }

    # id requestu pro dohledani odpovedi v logu
    if ($CONF->getValue("http", "request_id_header", 0)) {
        my $rid = $LOG->getRequestId();
        push(@out, ['X-Request-Id', $rid]) if (defined($rid) and $rid ne '-' and !grep { lc($_->[0]) eq 'x-request-id' } @out);
    }

    # validatory pro podmineny request (volby etag a last_modified)
    {
        my %have = map { lc($_->[0]) => 1 } @out;
        my $etag = etagValue($tmpl{'etag'});
        push(@out, ['ETag', $etag]) if (defined($etag) and !$have{'etag'});
        if (defined($tmpl{'last_modified'}) and !ref($tmpl{'last_modified'}) and $tmpl{'last_modified'} =~ /\A[0-9]+\z/ and !$have{'last-modified'}) {
            push(@out, ['Last-Modified', httpDate($tmpl{'last_modified'})]);
        }
    }

    # hlavicky pridane pro cely request (addResponseHeader), ktere odpoved jeste nema
    if (ref($self->{'response_headers'}) eq 'ARRAY' and @{$self->{'response_headers'}}) {
        my %have = map { lc($_->[0]) => 1 } @out;
        foreach my $h (@{$self->{'response_headers'}}) {
            push(@out, [$h->[0], $h->[1]]) unless ($have{lc($h->[0])});
        }
    }

    # hlavicky jednoho volani: prepisi stejnojmennou, undef ji odebere
    if (ref($tmpl{'headers'}) eq 'HASH') {
        foreach my $name (sort keys %{$tmpl{'headers'}}) {
            next unless ($name =~ $TOKEN_RE);
            my $v = $tmpl{'headers'}->{$name};
            @out = grep { lc($_->[0]) ne lc($name) } @out;
            push(@out, [$name, $v]) if (defined($v) and !ref($v) and length($v));
        }
    }

    my $output = join('', map { $_->[0] . ": " . headerValue($_->[1]) . "\n" } @out) . "\n";

    # print output to log
    $LOG->info("print layout type: " . headerValue($type) . " \n$output") if ($tmpl{'log_output'});

    $self->{'output'} = 1;
    $self->{'status'} = (defined($status) ? $status + 0 : 200);
    print $output;
}

=head2 B<[Public] responseStatus()>

    Stavovy kod posledni odpovedi vytistene v tomto requestu metodou printHttpHeader (200 bez
    hlavicky Status); undef, dokud se nic netisklo. Pro zaznam requestu v logu.

=cut

sub responseStatus {
    my $self = shift;
    return $self->{'status'};
}

=head2 B<[Public] addResponseHeader($nazev,$hodnota)>

    Prida hlavicku ke kazde odpovedi TOHOTO requestu (kazde dalsi volani printHttpHeader, i chybova
    stranka); flush() seznam vyprazdni. Hlavicku, kterou odpoved uz ma, neprepisuje; stejny nazev
    podruhe nahradi drive pridanou hodnotu, undef ji odebere. Engine tudy posila hlavicky CORS.
    Hlavicku jedine odpovedi predej volbou headers metody printHttpHeader.

=cut

sub addResponseHeader {
    my ($self, $name, $value) = @_;
    return unless (defined($name) and !ref($name) and $name =~ $TOKEN_RE);
    my @list = grep { lc($_->[0]) ne lc($name) } @{$self->{'response_headers'} || []};
    push(@list, [$name, $value]) if (defined($value) and !ref($value) and length($value));
    $self->{'response_headers'} = \@list;
}

=head2 B<[Public] printJson($data, status => $kod, headers => {...}, cache => $sekundy)>

    Vytiskne odpoved JSON: hlavicku typu json (application/json, bez ukladani do cache) a data
    (hash, pole, skalar; vnorene) prevedena na JSON v UTF-8. Retezce dat jsou bajty UTF-8 jako
    vsude v enginu; cislo se zapise bez uvozovek jen tehdy, kdyz vzniklo pocetni operaci
    (0 + $hodnota), \1 a \0 daji true a false, undef null. Volby jsou volby printHttpHeader.

    Vraci undef - hodi se jako posledni prikaz akce. Kdyz data prevest nejdou (odkaz na kod),
    zapise chybu a vraci 500 (jeste pred prvnim vystupem).

    return $WEB->printJson({ok => 1, id => 0 + $id});
    return $WEB->printJson({error => 'not_found'}, status => 404);

=cut

sub printJson {
    my ($self, $data, %opt) = @_;

    my $json = Libs::Json::encode($data);
    unless (defined($json)) {
        $LOG->error("printJson: data nejdou prevest na JSON");
        return 500;
    }

    $self->printHttpHeader(%opt, 'type' => 'json');
    print $json;
    return;
}

=head2 B<[Public] formatNumber($hodnota, $mist, lang => $jazyk)>

    Cislo s oddelovaci podle jazyka requestu: formatNumber(1234.5, 2) = "1 234,50" (CZE) nebo
    "1,234.50" (EN). Bez $mist tolik desetinnych mist, kolik hodnota ma. Zaokrouhluje od poloviny
    nahoru. Text, ktery cislo neni, da prazdny retezec. Volba lang = jiny jazyk nez jazyk requestu
    (e-mail v jazyce objednavky). Zvyklosti jazyka doplni conf http.locale (Libs::Format).

    V sablonach filtr number: [% pocet | number %], [% hmotnost | number(1) %].

=cut

sub formatNumber {
    my ($self, $value, $decimals, %opt) = @_;
    return Libs::Format::number($value, $decimals, $self->formatLocale($opt{'lang'}));
}

=head2 B<[Public] formatMoney($castka, $mena, lang => $jazyk, decimals => $mist)>

    Castka se symbolem meny podle jazyka: formatMoney(1234.5, 'CZK') = "1 234,50 Kc" (s diakritikou
    a nedelitelnou mezerou). Bez $mena plati conf http.currency, bez ni vraci jen cislo; desetinna
    mista vychozi 2.

    V sablonach filtr money: [% cena | money('CZK') %], [% cena | money %].

=cut

sub formatMoney {
    my ($self, $value, $currency, %opt) = @_;
    $currency = $CONF->getValue("http", "currency", undef) unless (defined($currency) and !ref($currency) and length($currency));
    return Libs::Format::money($value, $currency, $self->formatLocale($opt{'lang'}), $opt{'decimals'});
}

=head2 B<[Public] formatDate($hodnota, $format, lang => $jazyk)>

    Datum podle jazyka. $hodnota je epocha nebo "RRRR-MM-DD[ HH:MM[:SS]]" z databaze (vypise se
    tak, jak je ulozena); $format 'date' (vychozi), 'datetime', 'time' nebo vlastni vzor
    ("%d.%m.%Y", znacky v Libs::Format::date). Prazdna a neplatna hodnota da prazdny retezec.

    V sablonach filtr date: [% u.created | date %], [% u.created | date('datetime') %].

=cut

sub formatDate {
    my ($self, $value, $format, %opt) = @_;
    return Libs::Format::date($value, $format, $self->formatLocale($opt{'lang'}));
}

=head2 B<[Public] plural($pocet, $tvary, lang => $jazyk)>

    Tvar mnozneho cisla podle poctu a jazyka: plural(5, ["%d polozka", "%d polozky", "%d polozek"])
    = "5 polozek". Tvary jsou typicky pole z resource bundlu ($WEB->rb('kosik.polozky')); %d se
    nahradi cislem. Pravidla: cs a sk 1 / 2-4 / ostatni, pl, ostatni jazyky 1 / ostatni.

    V sablonach: [% pwe.plural(pocet, rb.kosik.polozky) %].

=cut

sub plural {
    my ($self, $n, $forms, %opt) = @_;
    return Libs::Format::plural($n, $forms, $self->formatLocale($opt{'lang'}));
}

=head2 B<[Public] paginate(total => $pocet, per_page => 20, page => $strana, window => 2)>

    Vypocet strankovani pro libovolny seznam: vraci hash { page, pages, per_page, total, offset,
    limit, first, last, prev, next, list, labels } (viz Libs::Format::paginate; labels = texty
    ovladacich prvku v jazyce requestu). Strana mimo rozsah se orizne, hodnota z requestu smi byt
    cokoli. Vysledek predej sablone templates/pagination.html:

    my $pager = $WEB->paginate(total => $pocet, per_page => 20, page => $USER->getParam('strana', 0, 1));
    [% INCLUDE templates/pagination.html pager = pager  param = "strana"  args = { page => "katalog" } %]

=cut

sub paginate {
    my ($self, %opt) = @_;
    my $pager = Libs::Format::paginate(%opt);
    $pager->{'labels'} = Libs::Format::pager_labels($self->langCode($USER->getValue("language", undef, "CZE")));
    return $pager;
}

=head2 B<[Private] formatLocale($jazyk)>

    Vraci zvyklosti formatovani (Libs::Format::locale) pro jazyk enginu ($jazyk, jinak jazyk
    requestu) s nastavenim z conf http.locale { CZE => { decimal => ",", currency => { CZK =>
    "%s Kc" } } } (klic je jazyk enginu nebo jeho kod). V ramci requestu se drzi v cache.

=cut

sub formatLocale {
    my ($self, $lang) = @_;

    $lang = $USER->getValue("language", undef, "CZE") unless (defined($lang) and !ref($lang) and length($lang));
    $lang = "CZE" unless (defined($lang) and !ref($lang));

    my $cache = ($self->{'locale_cache'} ||= {});
    unless ($cache->{$lang}) {
        my $code = $self->langCode($lang);
        my $conf = $CONF->getValue("http", "locale", undef);
        my $override = ((ref($conf) eq 'HASH') ? (exists($conf->{$lang}) ? $conf->{$lang} : $conf->{lc(substr($code, 0, 2))}) : undef);
        $cache->{$lang} = Libs::Format::locale($code, $override);
    }
    return $cache->{$lang};
}

=head2 B<[Public] rb($klic, %hodnoty)>

    Text z resource bundlu aktivni stranky pro kod v Perlu (zprava do logu udalosti, predmet
    e-mailu, odpoved JSON): rb('msg.ok_saved', nazev => $n) vraci text rb.msg.ok_saved v jazyce
    requestu (s navratem k vychozimu jazyku) a mista %{nazev} v nem nahradi hodnotami. Pole
    (tvary mnozneho cisla) vraci jako odkaz na kopii. Vraci text BEZ escapovani - do HTML patri
    pres filtr html jako kazda hodnota.

    Chybejici klic vraci jako "[klic]" a ve vyvojovem rezimu zapise varovani do logu.
    V sablonach: [% pwe.rb('msg.ok_saved', nazev = polozka.title) | html %].

=cut

sub rb {
    my ($self, $key, @rest) = @_;

    my %vars = urlArgs(@rest);
    $key = '' unless (defined($key) and !ref($key));

    my $value = $self->rbData();
    foreach my $part (split(/\./, $key)) {
        $value = ((ref($value) eq 'HASH') ? $value->{$part} : undef);
        last unless (defined($value));
    }

    unless (length($key) and defined($value) and (!ref($value) or ref($value) eq 'ARRAY')) {
        $LOG->warning("rb: chybi klic " . $LOG->mask(undef, $key) . " (stranka " . $LOG->mask(undef, $USER->getActivePage()) . ")") if ($self->isDevelopment());
        return "[$key]";
    }

    return [@{$value}] if (ref($value) eq 'ARRAY');

    $value =~ s/%\{([A-Za-z0-9_]+)\}/((defined($vars{$1}) and !ref($vars{$1})) ? $vars{$1} : "%{$1}")/ge;
    return $value;
}

=head2 B<[Private] rbData()>

    Vraci hash textu resource bundlu aktivni stranky v jazyce requestu (stejne soubory a poradi
    jako v sablonach). V ramci requestu se pro stranku a jazyk vyhodnoti jednou.

=cut

sub rbData {
    my $self = shift;

    my $page = $USER->getActivePage();
    my $lang = $USER->getValue("language", undef, "");
    my $key  = join('|', (defined($page) ? $page : ''), (defined($lang) ? $lang : ''));

    unless (ref($self->{'rb_data'}) eq 'HASH' and $self->{'rb_data'}->{'key'} eq $key) {
        my %rb;
        $self->genTmpl(\'[% PROCESS templates/resource_bundle.tmpl %]', 'rb' => \%rb);
        delete $rb{'pwe_loaded'};
        $self->{'rb_data'} = {'key' => $key, 'rb' => \%rb};
    }
    return $self->{'rb_data'}->{'rb'};
}

=head2 B<[Public] detectLanguage($hlavicka)>

    Vybere jazyk webu podle hlavicky Accept-Language ($hlavicka, jinak hlavicka requestu): prvni
    jazyk z conf http.languages, jehoz kod (http.lang_codes) klient uvadi, v poradi vah q.
    Vraci nazev jazyka enginu ("EN"), nebo undef, kdyz se zadny neshoduje.

=cut

sub detectLanguage {
    my ($self, $header) = @_;

    $header = $USER->getEnv('HTTP_ACCEPT_LANGUAGE', '') unless (defined($header));
    return undef unless (defined($header) and !ref($header) and length($header) and length($header) <= 1000);

    my %by_code;
    foreach my $lang (@{$CONF->getValue("http", "languages", [])}) {
        next unless (defined($lang) and !ref($lang));
        my $code = lc(substr($self->langCode($lang), 0, 2));
        $by_code{$code} = $lang unless (exists($by_code{$code}));
    }

    my @wanted;
    foreach my $item (split(/,/, $header)) {
        next unless ($item =~ /\A\s*([A-Za-z]{2,3})(?:-[A-Za-z0-9-]+)?\s*(?:;\s*q\s*=\s*([0-9.]+)\s*)?\z/);
        my ($code, $q) = (lc($1), (defined($2) ? $2 : 1));
        next unless ($q =~ /\A(?:0(?:\.[0-9]{0,3})?|1(?:\.0{0,3})?)\z/ and $q > 0);
        push(@wanted, [$code, $q, scalar(@wanted)]);
    }

    foreach my $w (sort { $b->[1] <=> $a->[1] or $a->[2] <=> $b->[2] } @wanted) {
        return $by_code{$w->[0]} if (exists($by_code{$w->[0]}));
    }
    return undef;
}

=head2 B<[Public] notModified(etag => $verze, last_modified => $epocha, %volby)>

    Podmineny request: kdyz klient posila If-None-Match shodne s $verze (nebo If-Modified-Since
    ne starsi nez $epocha) a metoda je GET nebo HEAD, vytiskne hlavicku 304 Not Modified
    (s validatory a volbami printHttpHeader, typicky cache) a vraci 1 - akce pak konci bez tela.
    Jinak nic netiskne a vraci 0. If-None-Match ma prednost pred If-Modified-Since.

    $verze je libovolny retezec, ktery se zmeni se zmenou obsahu (cas posledni upravy, cislo
    verze, md5); stejne volby pak predej printHttpHeader, aby odpoved validatory nesla:

    my %v = (etag => "clanek-$id-$zmeneno", last_modified => $zmeneno, cache => 'private');
    return if ($WEB->notModified(%v));
    $WEB->printHttpHeader(%v);

=cut

sub notModified {
    my ($self, %opt) = @_;

    my $method = uc($USER->getEnv('REQUEST_METHOD', 'GET') || 'GET');
    return 0 unless ($method eq 'GET' or $method eq 'HEAD');

    my $mtime = ((defined($opt{'last_modified'}) and !ref($opt{'last_modified'}) and $opt{'last_modified'} =~ /\A[0-9]+\z/) ? $opt{'last_modified'} : undef);
    return 0 unless ($self->conditionMatches(etagValue($opt{'etag'}), $mtime));

    $self->printHttpHeader(%opt, 'status' => 304);
    return 1;
}

=head2 B<[Public] sendFile($cesta, name => $nazev, type => $typ, inline => 0|1, cache => ..., headers => {...})>

    Odesle soubor jako odpoved: hlavicky (Content-Type, Content-Disposition, Content-Length,
    Last-Modified, ETag, Accept-Ranges) a telo po blocich 64 kB. Vraci undef (hodi se jako
    posledni prikaz akce), nebo 404 jeste pred prvnim vystupem, kdyz soubor neexistuje, nejde
    otevrit nebo lezi mimo povolene adresare.

    $cesta je absolutni, nebo relativni k adresari webu. Po rozvinuti symbolickych odkazu musi
    lezet v nekterem adresari z conf pwe.sendfile_roots (pole nebo retezec oddeleny carkou;
    bez klice jen pwe.upload_dir) - cesta slozena z parametru requestu tak neda soubor odjinud.

    Volby:
      name     nazev souboru pro klienta (vychozi nazev souboru na disku); smi mit diakritiku
      type     Content-Type (vychozi podle pripony nazvu, jinak application/octet-stream)
      inline   1 = zobrazit v prohlizeci misto stazeni - jen obrazky, pdf, text, zvuk a video;
               jiny typ jde vzdy jako priloha
      cache    'private' (vychozi: jen prohlizec uzivatele, pred pouzitim overit), pocet sekund
               (verejna cache; odpoved je pak bez session cookie) nebo 'no-store'
      etag     vlastni validator; undef = bez hlavicky ETag (vychozi cas zmeny a velikost)
      cookie, headers   jako printHttpHeader

    Podmineny request (If-None-Match, If-Modified-Since) dostane 304 bez tela, hlavicka Range
    s jednim rozsahem 206 s casti souboru (pokracovani stahovani, video), nesplnitelny rozsah 416.

    S conf pwe.accel_prefix (napr. "/chranene/") a souborem v adresari webu posle jen hlavicku
    X-Accel-Redirect: <prefix><cesta od korene webu> a soubor vyda nginx.

    return $WEB->sendFile("uploadfile/faktury/$id.pdf", name => "faktura-$cislo.pdf", inline => 1);

=cut

sub sendFile {
    my ($self, $path, %opt) = @_;

    my $file = $self->sendPath($path);
    return 404 unless (defined($file));

    my $fh;
    unless (open($fh, '<', $file)) {
        $LOG->error("sendFile: soubor nejde otevrit: $file: $!");
        return 404;
    }
    binmode($fh);

    my @stat = stat($fh);
    my ($size, $mtime) = ($stat[7] || 0, $stat[9] || 0);
    my $name = ((defined($opt{'name'}) and !ref($opt{'name'}) and length($opt{'name'})) ? $opt{'name'} : basename($file));
    my $etag = (exists($opt{'etag'}) ? $opt{'etag'} : sprintf('%x-%x', $mtime, $size));

    # soubor vyda nginx (X-Accel-Redirect): jen pro soubory pod korenem webu
    my $prefix = $CONF->getValue("pwe", "accel_prefix", "");
    my $home   = Cwd::realpath($CONF->getHome());
    if (defined($prefix) and !ref($prefix) and $prefix =~ m{\A/[A-Za-z0-9._~/-]*\z} and defined($home) and index($file, "$home/") == 0) {
        close($fh);
        $prefix =~ s{/*\z}{/};
        my $rel = join('/', map { uriEscape($_) } split(m{/}, substr($file, length($home) + 1)));
        my ($common, $head) = $self->sendHeaders(\%opt, $name);
        $self->printHttpHeader(%{$common}, 'headers' => {%{$head}, 'X-Accel-Redirect' => $prefix . $rel});
        return;
    }

    return $self->sendResponse(\%opt, 'name' => $name, 'size' => $size, 'mtime' => $mtime, 'etag' => $etag, 'fh' => $fh);
}

=head2 B<[Public] sendData($data, name => $nazev, type => $typ, inline => 0|1, cache => ..., headers => {...})>

    Odesle data z pameti (retezec bajtu nebo odkaz na nej; retezec znaku prevede do UTF-8) jako
    soubor ke stazeni: vygenerovany export, PDF, obrazek. Volby a chovani jako sendFile (Range,
    304); nazev je povinny (bez nej "download"), ETag je md5 dat. Vraci undef.

    return $WEB->sendData($csv, name => 'export.csv');

=cut

sub sendData {
    my ($self, $data, %opt) = @_;

    my $bytes = ((ref($data) eq 'SCALAR') ? ${$data} : $data);
    $bytes = '' unless (defined($bytes) and !ref($bytes));
    utf8::encode($bytes) if (utf8::is_utf8($bytes));

    my $name = ((defined($opt{'name'}) and !ref($opt{'name'}) and length($opt{'name'})) ? $opt{'name'} : 'download');
    my $etag = (exists($opt{'etag'}) ? $opt{'etag'} : Digest::MD5::md5_hex($bytes));

    return $self->sendResponse(\%opt, 'name' => $name, 'size' => length($bytes), 'mtime' => undef, 'etag' => $etag, 'data' => \$bytes);
}

=head2 B<[Private] sendPath($cesta)>

    Vraci skutecnou cestu k souboru (symbolicke odkazy rozvinute), kdyz je to obycejny soubor
    v nekterem z povolenych adresaru (sendRoots), jinak undef. Soubor mimo povolene adresare
    zapise do logu jako chybu, chybejici soubor jen jako informaci.

=cut

sub sendPath {
    my ($self, $path) = @_;

    unless (defined($path) and !ref($path) and length($path) and $path !~ /\0/) {
        $LOG->error("sendFile: chybi cesta k souboru");
        return undef;
    }

    my $full = (($path =~ m{\A/}) ? $path : $CONF->getHome() . $path);
    my $real = Cwd::realpath($full);
    unless (defined($real) and -f $real) {
        $LOG->info("sendFile: soubor neexistuje: " . $LOG->mask(undef, $path));
        return undef;
    }

    foreach my $root ($self->sendRoots()) {
        return $real if (index($real, $root) == 0);
    }

    $LOG->error("sendFile: soubor lezi mimo povolene adresare (pwe.sendfile_roots): " . $LOG->mask(undef, $path));
    return undef;
}

=head2 B<[Private] sendRoots()>

    Vraci seznam adresaru (skutecne cesty s lomitkem na konci), ze kterych smi sendFile posilat:
    conf pwe.sendfile_roots (pole, nebo retezec oddeleny carkou; cesty relativni k adresari webu),
    bez klice pwe.upload_dir. Adresar, ktery neexistuje, a koren souboroveho systemu vynecha.

=cut

sub sendRoots {
    my $self = shift;

    my $list = $CONF->getValue("pwe", "sendfile_roots", undef);
    my @dirs = ((ref($list) eq 'ARRAY') ? @{$list} : ((defined($list) and !ref($list)) ? split(/\s*,\s*/, $list) : ()));
    @dirs = ($CONF->getValue("pwe", "upload_dir", "uploadfile/")) unless (defined($list));

    my @roots;
    foreach my $dir (@dirs) {
        next unless (defined($dir) and !ref($dir) and length($dir));
        my $real = Cwd::realpath(($dir =~ m{\A/}) ? $dir : $CONF->getHome() . $dir);
        next unless (defined($real) and -d $real);
        $real =~ s{/*\z}{/};
        if ($real eq '/') {
            $LOG->error("sendFile: koren souboroveho systemu v pwe.sendfile_roots se ignoruje");
            next;
        }
        push(@roots, $real);
    }
    return @roots;
}

=head2 B<[Private] sendHeaders($volby,$nazev)>

    Vraci (volby printHttpHeader, hlavicky) spolecne vsem odpovedim sendFile a sendData: typ
    obsahu, Content-Disposition (inline jen pro bezpecne typy), cache a session cookie (verejna
    cache = bez cookie), X-Content-Type-Options a hlavicky od volajiciho.

=cut

sub sendHeaders {
    my ($self, $opt, $name) = @_;

    my $type = $opt->{'type'};
    unless (defined($type) and !ref($type) and $type =~ m{\A[A-Za-z0-9!\#\$&^_.+-]+/[A-Za-z0-9!\#\$&^_.+-]+(?:\s*;\s*[A-Za-z0-9-]+=[A-Za-z0-9._-]+)*\z}) {
        my ($ext) = (lc($name) =~ /\.([a-z0-9]+)\z/);
        $type = ((defined($ext) and $SEND_MIME{$ext}) ? $SEND_MIME{$ext} : 'application/octet-stream');
    }

    my $disposition = contentDisposition($name);
    $disposition =~ s/\Aattachment/inline/ if ($opt->{'inline'} and $type =~ $SEND_INLINE_RE);

    my $cache = (exists($opt->{'cache'}) ? $opt->{'cache'} : 'private');
    my $public = ((defined($cache) and !ref($cache) and $cache =~ /\A[0-9]+\z/ and $cache > 0) ? 1 : 0);

    my %common = ('type' => 'file', 'filename' => $name, 'cache' => $cache, 'cookie' => (exists($opt->{'cookie'}) ? $opt->{'cookie'} : ($public ? 0 : 1)));
    my %head = ('Content-Type' => $type, 'Content-Disposition' => $disposition, 'X-Content-Type-Options' => 'nosniff');
    %head = (%head, %{$opt->{'headers'}}) if (ref($opt->{'headers'}) eq 'HASH');

    return (\%common, \%head);
}

=head2 B<[Private] sendResponse($volby, name => ..., size => ..., mtime => ..., etag => ..., fh | data => ...)>

    Spolecna cast sendFile a sendData: validatory, podmineny request (304), jeden rozsah bajtu
    (206, nesplnitelny 416), hlavicky a telo ze souboru (fh, po blocich 64 kB) nebo z pameti
    (data = odkaz na retezec bajtu). Request HEAD telo necte. Vraci undef.

=cut

sub sendResponse {
    my ($self, $opt, %m) = @_;

    my ($common, $head) = $self->sendHeaders($opt, $m{'name'});
    my $etag = etagValue($m{'etag'});
    $head->{'ETag'}          = $etag               if (defined($etag)       and !exists($head->{'ETag'}));
    $head->{'Last-Modified'} = httpDate($m{'mtime'}) if (defined($m{'mtime'}) and !exists($head->{'Last-Modified'}));

    my $method = uc($USER->getEnv('REQUEST_METHOD', 'GET') || 'GET');
    my $read   = (($method eq 'GET' or $method eq 'HEAD') ? 1 : 0);

    if ($read and $self->conditionMatches($etag, $m{'mtime'})) {
        close($m{'fh'}) if ($m{'fh'});
        $self->printHttpHeader(%{$common}, 'status' => 304, 'headers' => $head);
        return;
    }

    $head->{'Accept-Ranges'} = 'bytes';

    my ($from, $to, $status) = (0, $m{'size'} - 1, undef);
    my $range = $USER->getEnv('HTTP_RANGE', undef);
    if ($read and defined($range) and !ref($range) and $self->ifRangeMatches($etag, $m{'mtime'})) {
        my $r = parseRange($range, $m{'size'});
        if (ref($r) and !@{$r}) {
            close($m{'fh'}) if ($m{'fh'});
            $self->printHttpHeader(%{$common}, 'status' => 416, 'headers' => {%{$head}, 'Content-Range' => "bytes */$m{'size'}", 'Content-Length' => 0});
            return;
        }
        ($from, $to, $status) = (@{$r}, 206) if (ref($r));
    }

    my $length = $to - $from + 1;
    $head->{'Content-Length'} = $length;
    $head->{'Content-Range'}  = "bytes $from-$to/$m{'size'}" if ($status);

    $self->printHttpHeader(%{$common}, ($status ? ('status' => $status) : ()), 'headers' => $head);

    if ($m{'fh'}) {
        my $fh = $m{'fh'};
        if ($method ne 'HEAD' and $length > 0 and (!$from or seek($fh, $from, 0))) {
            my ($left, $buffer) = ($length, '');
            while ($left > 0) {
                my $n = read($fh, $buffer, ($left > 65536 ? 65536 : $left));
                last unless ($n);
                print $buffer;
                $left -= $n;
            }
        }
        close($fh);
    } elsif ($method ne 'HEAD' and $length > 0) {
        print substr(${$m{'data'}}, $from, $length);
    }

    return;
}

=head2 B<[Private] conditionMatches($etag,$mtime)>

    Vraci 1, kdyz podmineny request odpovida aktualnimu obsahu (odpoved ma byt 304): hlavicka
    If-None-Match obsahuje $etag (slabe porovnani, "*" = cokoli), nebo - bez If-None-Match -
    If-Modified-Since neni starsi nez $mtime. Bez podminky nebo bez validatoru vraci 0.

=cut

sub conditionMatches {
    my ($self, $etag, $mtime) = @_;

    my $inm = $USER->getEnv('HTTP_IF_NONE_MATCH', undef);
    if (defined($inm) and !ref($inm) and length($inm)) {
        return 0 unless (defined($etag));
        return 1 if ($inm =~ /\A\s*\*\s*\z/);
        (my $mine = $etag) =~ s{\AW/}{};
        foreach my $candidate ($inm =~ m{((?:W/)?"[^"]*")}g) {
            $candidate =~ s{\AW/}{};
            return 1 if ($candidate eq $mine);
        }
        return 0;
    }

    my $ims = $USER->getEnv('HTTP_IF_MODIFIED_SINCE', undef);
    if (defined($ims) and !ref($ims) and defined($mtime)) {
        my $since = parseHttpDate($ims);
        return 1 if (defined($since) and $mtime <= $since);
    }
    return 0;
}

=head2 B<[Private] ifRangeMatches($etag,$mtime)>

    Vraci 1, kdyz se smi hlavicka Range pouzit: request nema If-Range, nebo If-Range presne
    odpovida validatoru obsahu (silny ETag nebo cas zmeny). Jinak 0 = poslat cely obsah.

=cut

sub ifRangeMatches {
    my ($self, $etag, $mtime) = @_;

    my $value = $USER->getEnv('HTTP_IF_RANGE', undef);
    return 1 unless (defined($value) and !ref($value) and length($value));

    $value =~ s/\A\s+|\s+\z//g;
    return ((defined($etag) and $etag !~ m{\AW/} and $value eq $etag) ? 1 : 0) if ($value =~ m{\A(?:W/)?"});

    my $date = parseHttpDate($value);
    return ((defined($date) and defined($mtime) and $date == $mtime) ? 1 : 0);
}

=head2 B<[Public] isOutputStarted()>

    Vraci 1, kdyz uz v tomto requestu render vrstva neco vytiskla (printHttpHeader,
    printHtmlHeader, printHtmlLayout, printAjaxLayout), jinak 0; nuluje flush(). Engine podle
    toho pozna rozepsanou odpoved: kdyz akce po odeslani hlavicek spadne nebo vrati chybovy kod,
    chybovou stranku (druhe hlavicky a dalsi dokument) uz za ni nepripojuje. Vystup, ktery stranka
    tiskne sama pres print, metoda nevidi.

=cut

sub isOutputStarted {
    my $self = shift;
    return ($self->{'output'} ? 1 : 0);
}

=head2 B<[Public] setSessionCookie($on)>

    Zapne (1) nebo vypne (0) posilani session cookie v hlavickach TOHOTO requestu; flush() vraci
    vychozi stav (zapnuto). Vypnuti plati pro vsechna dalsi volani printHttpHeader v requestu,
    i pro chybovou stranku. Engine cookie vypina u requestu obslouzenych bez session (conf
    pwe.static_session = 0: 404 a zakazana cesta mimo stranky) - sid takoveho requestu se nikam
    neuklada a cookie s nim by jen branila cache. Jednotlivemu volani staci volba cookie => 0.

=cut

sub setSessionCookie {
    my ($self, $on) = @_;
    $self->{'cookie_off'} = ($on ? 0 : 1);
}

=head2 B<[Private] cookieName()>

    Vraci nazev session cookie (conf http.cookie_name) ocisteny na znaky povolene v nazvu cookie.

=cut

sub cookieName {
    my $self = shift;
    my $name = $CONF->getValue("http", "cookie_name", "unknown_cookie_name");
    $name =~ s/[^!#\$%&'*+.^_`|~0-9A-Za-z-]//g;
    return (length($name) ? $name : "unknown_cookie_name");
}

=head2 B<[Private] cookieHeaders()>

    Vraci seznam hlavicek [nazev, hodnota] se session cookie pro printHttpHeader: jedinou radku
    Set-Cookie s atributy z konfigurace (viz printHttpHeader), pred ni pripadne radku, ktera smaze
    starou cookie s atributem domain z verzi enginu do 2.2.2.

=cut

sub cookieHeaders {
    my $self = shift;

    # striktni rezim session: sid, ktere klient timto dostava, musi mit ulozeny stav driv, nez prijde zpet
    $USER->registerSid();

    my $name = $self->cookieName();
    my $sid  = $USER->getSid();
    $sid = '' unless (defined($sid));
    $sid =~ s/[^0-9A-Za-z_.~-]//g;

    my $path = headerValue($CONF->getValue("http", "http_host_path", "/"));
    $path =~ s/[;,\s]//g;
    $path = '/' unless (length($path));

    # Expirace cookie: http.cookie_expire_day, jinak http.cookie_expire_guest (stejna hodnota jako u DB session), jinak 100 dni.
    my $days    = $CONF->getValue("http", "cookie_expire_day", $CONF->getValue("http", "cookie_expire_guest", 100));
    my $expires = httpDate(time() + 86400 * $days, '-');

    my ($host) = $self->requestHost();
    my $is_ip = ($host =~ /\A\[/ or $host =~ /\A[0-9.]+\z/) ? 1 : 0;

    my $domain = $CONF->getValue("http", "cookie_domain", undef);
    $domain = undef unless (defined($domain) and !ref($domain) and length($domain));
    my $legacy = (defined($domain) ? 0 : 1);    # bez http.cookie_domain: cookie jen pro aktualni host
    if (defined($domain)) {
        if (lc($domain) eq 'host') {
            $domain = ($is_ip ? undef : $host);
        } else {
            $domain = headerValue($domain);
            $domain =~ s/[^0-9A-Za-z._-]//g;
        }
    }

    my @attr = ("$name=$sid");
    push(@attr, "domain=$domain") if (defined($domain) and length($domain));
    push(@attr, "path=$path", "expires=$expires");
    push(@attr, "HttpOnly") if ($CONF->getValue("http", "cookie_httponly", 1));

    my $samesite = $CONF->getValue("http", "cookie_samesite", 'Lax');
    $samesite = (($samesite =~ /\A(lax|strict|none)\z/i) ? ucfirst(lc($1)) : '');
    push(@attr, "SameSite=$samesite") if (length($samesite));

    my $secure = $CONF->getValue("http", "cookie_secure", 'auto');
    $secure = ((lc($secure) eq 'auto') ? $USER->isHttps() : ($secure ? 1 : 0));
    $secure = 1 if ($samesite eq 'None');
    push(@attr, "Secure") if ($secure);

    my @lines;

    # Prechod z cookie s atributem domain (verze do 2.2.2) na cookie jen pro aktualni host: prohlizec drzi
    # obe a starou posila prvni, takze by po zmene sid (prihlaseni) vyhravalo stare sid. Stara se proto maze.
    if ($legacy and !$is_ip and length($host) and $CONF->getValue("http", "cookie_legacy_cleanup", 1)) {
        my $sent  = $USER->getValue("env", "HTTP_COOKIE", '');
        my $count = () = $sent =~ /(?:\A|;\s*)\Q$name\E=/g;
        if ($count > 1 or ($count == 1 and $USER->isNewSid())) {
            push(@lines, ['Set-Cookie', "$name=deleted; domain=$host; path=$path; expires=Thu, 01-Jan-1970 00:00:01 GMT"]);
        }
    }

    push(@lines, ['Set-Cookie', join('; ', @attr)]);
    return @lines;
}

=head2 B<[Private] requestHost()>

    Vraci (host, host_s_portem) aktualniho requestu z hlavicky Host. Hlavicka, ktera neni
    host[:port] ani [IPv6][:port] (nebo chybi), se nepouzije a vrati se host z conf http.base_url
    (bez schematu), jinak 'localhost'. Z hostu se odrizne jen port, IPv6 adresa zustava cela.

=cut

sub requestHost {
    my $self = shift;

    my $full = $USER->getValue("env", "HTTP_HOST", undef);
    $full = $self->baseHost() unless (defined($full) and !ref($full) and $full =~ $HOST_RE);

    (my $host = $full) =~ s/:[0-9]+\z//;
    return ($host, $full);
}

=head2 B<[Private] baseHost()>

    Vraci host[:port] z conf http.base_url (hodnota smi byt holy host i adresa se schematem),
    vychozi 'localhost'.

=cut

sub baseHost {
    my $self = shift;
    my $base = $CONF->getValue("http", "base_url", "localhost");
    $base = "localhost" if (ref($base));
    $base =~ s{\A[A-Za-z][A-Za-z0-9+.-]*://}{};
    $base =~ s{[/?#].*\z}{}s;
    return (($base =~ $HOST_RE) ? $base : "localhost");
}

=head2 B<[Public] redirect($url, status => $kod, external => 0|1, headers => {...})>

    Presmeruje prohlizec na $url a vytiskne k tomu HTTP hlavicku (nic dalsiho uz stranka netiskne).
    Pri AJAX requestu (parametr ajax_request) posle hlavicku AjaxRedirect, kterou zpracuje pwe.js,
    jinak Location se stavovym kodem: vychozi 303 po POST (a jine metode nez GET/HEAD), jinak 302;
    status => 301|302|303|307|308 ho urci vyslovne.

    Cil musi byt mistni: relativni adresa, cesta od korene webu, nebo absolutni adresa vlastniho
    hostu (hlavicka Host, http.base_url). Cizi nebo neplatna adresa se nahradi korenem webu
    (http.http_host_path) a zapise se chyba - navratova adresa z parametru requestu tak nemuze
    presmerovat na cizi web. external => 1 kontrolu vypina (platebni brana apod.).

    return $WEB->redirect($WEB->url(page => 'ukoly'));

=cut

sub redirect {
    my ($self, $url, %opt) = @_;

    $url = '' unless (defined($url) and !ref($url));

    unless ($opt{'external'} or $self->isLocalUrl($url)) {
        $LOG->error("redirect: target is not a local URL, redirected to the web root");
        $url = $CONF->getValue("http", "http_host_path", "/");
    }

    my %header = ('redirect_link' => $url);
    $header{'headers'} = $opt{'headers'} if (ref($opt{'headers'}) eq 'HASH');

    if ($USER->getParam("ajax_request", 0, undef)) {
        return $self->printHttpHeader('type' => 'ajax_redirect', %header);
    }

    my $status = $opt{'status'};
    $status = (($USER->getRequestMethod() =~ /\A(?:GET|HEAD)\z/) ? 302 : 303) unless (defined($status));

    return $self->printHttpHeader('type' => 'redirect', 'status' => $status, %header);
}

=head2 B<[Public] isLocalUrl($url)>

    Vraci 1, kdyz $url vede na tento web: adresa bez hostu podle Libs::Validate::is_local_url
    (relativni, cesta od korene, jen query), nebo adresa http(s)://<host> s hostem aktualniho
    requestu ci z http.base_url. Adresa s jinym schematem (javascript:), jinym hostem, ve tvaru
    //host, se zpetnym lomitkem, mezerou nebo ridicim znakem je cizi (0). Pouziva ji redirect().

=cut

sub isLocalUrl {
    my ($self, $url) = @_;

    return 0 unless (defined($url) and !ref($url) and length($url));
    return 0 if ($url =~ /[\x00-\x20\x7f\\]/);

    # uplna adresa: jen http(s) s hostem tohoto webu
    if ($url =~ m{\Ahttps?://([^/?#]*)}i) {
        my $authority = lc($1);
        my ($host, $full) = $self->requestHost();
        foreach my $allowed ($host, $full, $self->baseHost()) {
            return 1 if (length($allowed) and $authority eq lc($allowed));
        }
        return 0;
    }

    # adresa bez hostu: spolecne pravidlo enginu (zadne schema, //host, ridici znaky)
    return ($VALIDATE->is_local_url($url) ? 1 : 0);
}

=head2 B<[Public] url(page => $page, func => $func, %parametry)>

    Sestavi adresu stranky enginu: "<script_name>?page=..&func=..&k=v". Hodnoty jsou zakodovane pro
    URL (percent-encoding), parametry jsou v poradi page, func, ostatni podle abecedy; pole znamena
    opakovany parametr, undef se vynecha. Bez parametru vraci jen nazev skriptu. Adresa je relativni
    (stejne jako "[% script_name %]?page=..." v sablonach); absolutni adresu dava absUrl().

    S tabulkou hezkych adres (conf http.routes) je adresa od korene webu: "/clanek/abc?x=1", kdyz
    strance, akci a predanym parametrum odpovida nektera cesta (viz routeUrl), jinak
    "/<script_name>?page=..". Zanorena cesta by relativni adresu zmenila.

    V sablonach je metoda dostupna jako [% pwe.url(page='ukoly', func='detail', id=t.id) %];
    vysledek patri do atributu pres filtr html: href="[% pwe.url(page='x', q=hledany) | html %]".

=cut

sub url {
    my ($self, @args) = @_;

    my %param = urlArgs(@args);
    my $base  = $self->getScriptName();
    if (@{$self->routes()}) {
        my $path = $self->routePath(\%param);
        $base = $self->webPath() . (defined($path) ? $path : $base);
    }

    return $base . queryString(\%param);
}

=head2 B<[Public] routeUrl(page => $page, func => $func, %parametry)>

    Hezka adresa stranky podle conf http.routes ("/clanek/abc?x=1"), nebo undef, kdyz strance,
    akci a parametrum zadna cesta neodpovida. Plati prvni cesta v poradi konfigurace, jejiz povinne
    casti maji hodnotu; hodnota casti cesty je neprazdny skalar bez lomitka. Parametry, ktere cesta
    nepokryje, jdou do query stringu.

=cut

sub routeUrl {
    my ($self, @args) = @_;

    my %param = urlArgs(@args);
    my $path  = $self->routePath(\%param);
    return undef unless (defined($path));
    return $self->webPath() . $path . queryString(\%param);
}

=head2 B<[Public] matchRoute($cesta)>

    Najde k ceste requestu ("/clanek/abc", dekodovana, od korene serveru) cestu z conf http.routes.
    Vraci { page, func, params => { nazev => hodnota }, path => zapis cesty z konfigurace }, bez
    shody undef. Koncove lomitko se nebere v potaz; cesta s prazdnou casti, "." nebo ".." neodpovida
    nicemu. Vola ji pwe.fcgi pro request, ktery neni strankou ani souborem.

=cut

sub matchRoute {
    my ($self, $path) = @_;

    my $routes = $self->routes();
    return undef unless (@{$routes} and defined($path) and !ref($path) and length($path) <= 2048);

    my $root = $self->webPath();
    return undef unless (index($path, $root) == 0);
    my $rest = substr($path, length($root));
    $rest =~ s{/\z}{};
    return undef unless (length($rest));

    my @parts = split(m{/}, $rest, -1);
    return undef if (grep { $_ eq '' or $_ eq '.' or $_ eq '..' or /\x00/ } @parts);

  ROUTE: foreach my $route (@{$routes}) {
        my $segs = $route->{'segs'};
        my $min  = scalar(@{$segs}) - ($segs->[-1]->{'opt'} ? 1 : 0);
        next if (@parts < $min or @parts > @{$segs});

        my %params;
        for (my $i = 0; $i < @parts; $i++) {
            my $seg = $segs->[$i];
            if (defined($seg->{'lit'})) {
                next ROUTE unless ($parts[$i] eq $seg->{'lit'});
            } else {
                $params{$seg->{'name'}} = $parts[$i];
            }
        }
        return {'page' => $route->{'page'}, 'func' => $route->{'func'}, 'params' => \%params, 'path' => $route->{'path'}};
    }

    return undef;
}

=head2 B<[Private] routes()>

    Tabulka hezkych adres z conf http.routes pripravena pro matchRoute a routePath: pole
    { path, page, func, segs => [ { lit => 'clanek' } | { name => 'slug', opt => 0|1 } ] }.
    Cesta: "/pevna/:parametr/:nepovinny?" - pevne casti, pojmenovane casti a nepovinna posledni
    cast; nazev parametru je identifikator a neni to page ani func. Neplatny zaznam se preskoci
    se zaznamem [E]. Tabulka se sestavi jednou za proces.

=cut

sub routes {
    my $self = shift;

    return $self->{'routes'} if (ref($self->{'routes'}) eq 'ARRAY');

    my @routes;
    my $list   = $CONF->getValue("http", "routes", undef);
    my $number = 0;
    foreach my $item ((ref($list) eq 'ARRAY') ? @{$list} : ()) {
        $number++;

        my ($path, $page, $func) = ((ref($item) eq 'HASH') ? @{$item}{qw(path page func)} : ());
        $func = $CONF->getValue("pwe", "default_func", 'default') unless (defined($func) and !ref($func) and length($func));

        my (@segs, %seen, $error);
        if (!(defined($path) and !ref($path) and $path =~ m{\A/[^/]} and length($path) <= 255)) {
            $error = "path musi zacinat lomitkem a mit aspon jednu cast";
        } elsif (!(defined($page) and !ref($page) and $page =~ /\A[A-Za-z][A-Za-z0-9_]*\z/)) {
            $error = "page neni nazev stranky";
        } elsif ($func !~ /\A[A-Za-z][A-Za-z0-9_]*\z/) {
            $error = "func neni nazev akce";
        } else {
            my @parts = split(m{/}, substr($path, 1), -1);
            pop(@parts) if (@parts > 1 and $parts[-1] eq '');
            for (my $i = 0; $i < @parts and !$error; $i++) {
                my $part = $parts[$i];
                if ($part =~ /\A:([A-Za-z][A-Za-z0-9_]{0,31})(\?)?\z/) {
                    my ($name, $opt) = ($1, ($2 ? 1 : 0));
                    if ($name eq 'page' or $name eq 'func') {
                        $error = "parametr se nesmi jmenovat $name";
                    } elsif ($seen{$name}++) {
                        $error = "parametr $name je v ceste dvakrat";
                    } elsif ($opt and $i != $#parts) {
                        $error = "nepovinna smi byt jen posledni cast";
                    } else {
                        push(@segs, {'name' => $name, 'opt' => $opt});
                    }
                } elsif ($part =~ /\A[^:?#%\\\s\x00-\x1f\x7f]+\z/ and $part ne '.' and $part ne '..') {
                    push(@segs, {'lit' => $part});
                } else {
                    $error = "neplatna cast cesty";
                }
            }
        }

        if ($error) {
            $LOG->error("http.routes: zaznam c. $number (" . $LOG->mask(undef, (defined($path) and !ref($path)) ? $path : '-') . ") se nepouzije - $error");
            next;
        }
        push(@routes, {'path' => $path, 'page' => $page, 'func' => $func, 'segs' => \@segs});
    }

    $self->{'routes'} = \@routes;
    return $self->{'routes'};
}

=head2 B<[Private] routePath($parametry)>

    Cast adresy za korenem webu ("clanek/abc") pro stranku, akci a parametry z hashe $parametry
    podle conf http.routes, nebo undef. Klice, ktere cesta pokryla (page, func a casti cesty),
    z hashe odebere - zbytek patri do query stringu.

=cut

sub routePath {
    my ($self, $param) = @_;

    my $page = $param->{'page'};
    return undef unless (defined($page) and !ref($page) and length($page));
    my $func = $param->{'func'};
    return undef if (ref($func));
    $func = $CONF->getValue("pwe", "default_func", 'default') unless (defined($func) and length($func));

  ROUTE: foreach my $route (@{$self->routes()}) {
        next unless ($route->{'page'} eq $page and $route->{'func'} eq $func);

        my (@out, @used);
        foreach my $seg (@{$route->{'segs'}}) {
            if (defined($seg->{'lit'})) {
                push(@out, uriEscape($seg->{'lit'}));
                next;
            }
            my $value = $param->{$seg->{'name'}};
            if (defined($value) and !ref($value) and length($value) and $value !~ m{[/\\\x00-\x1f\x7f]} and $value ne '.' and $value ne '..') {
                push(@out,  uriEscape($value));
                push(@used, $seg->{'name'});
            } elsif (!($seg->{'opt'} and !defined($value))) {
                next ROUTE;
            }
        }

        delete @{$param}{'page', 'func', @used};
        return join('/', @out);
    }

    return undef;
}

=head2 B<[Public] cspStrict($druh)>

    Vraci 1, kdyz politika z conf http.csp nedovoluje kod vlozeny primo do stranky. $druh
    'script' (vychozi): atribut onclick a element script bez src - smernice script-src; 'style':
    atribut style a element style - smernice style-src. Bez smernice plati default-src. Kod ve
    strance dovoluje zdroj 'unsafe-inline', pokud ho nerusi zdroj nonce, hash nebo
    'strict-dynamic'. Bez politiky a bez smernice vraci 0. Plati i pro politiku posilanou jen
    k hlaseni (http.csp_report_only). Sablony podle ni voli zapis bez vlozeneho kodu (promenne
    csp_strict a csp_strict_style, templates/href.tmpl).

=cut

sub cspStrict {
    my ($self, $kind) = @_;

    $kind = 'script' unless (defined($kind) and $kind eq 'style');
    my $cache = ($self->{'csp_strict'} ||= {});
    return $cache->{$kind} if (defined($cache->{$kind}));

    my $csp = $CONF->getValue("http", "csp", "");
    my %directive;
    foreach my $part (split(/;/, ((defined($csp) and !ref($csp)) ? lc($csp) : ''))) {
        my ($name, @sources) = split(' ', $part);
        $directive{$name} = \@sources if (defined($name) and !exists($directive{$name}));
    }

    my $strict  = 0;
    my $sources = ($directive{"$kind-src"} || $directive{'default-src'});
    if ($sources) {
        my $inline = scalar(grep { $_ eq "'unsafe-inline'" } @{$sources});
        my $cancel = scalar(grep { /\A'(?:nonce-|sha(?:256|384|512)-|strict-dynamic'\z)/ } @{$sources});
        $strict = 1 if (!$inline or $cancel);
    }

    $cache->{$kind} = $strict;
    return $strict;
}

=head2 B<[Private] webPath()>

    Cesta korene webu na serveru z conf http.http_host_path s lomitkem na zacatku i na konci
    ("/", "/app/").

=cut

sub webPath {
    my $self = shift;

    my $path = $CONF->getValue("http", "http_host_path", "/");
    $path = "/" unless (defined($path) and !ref($path) and length($path));
    $path = "/$path" unless ($path =~ m{\A/});
    $path .= "/" unless ($path =~ m{/\z});
    return $path;
}

=head2 B<[Public] absUrl(page => $page, ...) | absUrl($cesta)>

    Absolutni adresa: koren webu + url(...) nebo + $cesta ("static/a.png"; cesta zacinajici
    lomitkem se bere od korene serveru, adresa se schematem se vraci beze zmeny). Bez argumentu
    vraci koren webu.

    Koren webu: conf http.base_url se schematem ("https://www.example.cz") je zavazny - nezavisi
    na hlavicce Host, hodi se pro odkazy v e-mailech a cron. Kdyz http.base_url schema nema (jen
    host), pouzije se behem requestu schema a host requestu; mimo request (cron) schema z
    http.base_scheme (vychozi https) a host z http.base_url. Za host se pripoji http.http_host_path.

    V sablonach: [% pwe.abs_url(page='x') %].

=cut

sub absUrl {
    my ($self, @args) = @_;

    my $root = $self->baseUrl();
    my $path = $self->webPath();

    if (@args == 1 and !ref($args[0])) {
        my $rel = (defined($args[0]) ? $args[0] : '');
        return $rel if ($rel =~ m{\A[A-Za-z][A-Za-z0-9+.-]*://});
        return $root . $rel if ($rel =~ m{\A/});
        return $root . $path . $rel;
    }

    return $root . $path unless (@args);

    # s hezkymi adresami vraci url() adresu od korene serveru (uz s cestou webu)
    my $url = $self->url(@args);
    return $root . (($url =~ m{\A/}) ? $url : $path . $url);
}

=head2 B<[Private] baseUrl()>

    Vraci "schema://host[:port]" korene webu pro absUrl (pravidla viz absUrl).

=cut

sub baseUrl {
    my $self = shift;

    my $base = $CONF->getValue("http", "base_url", undef);
    return $1 if (defined($base) and !ref($base) and $base =~ m{\A(https?://[A-Za-z0-9._\[\]:-]+)}i);

    my $host = $USER->getValue("env", "HTTP_HOST", undef);
    if (defined($host) and !ref($host) and $host =~ $HOST_RE) {
        return ($USER->isHttps() ? "https://" : "http://") . $host;
    }

    my $scheme = $CONF->getValue("http", "base_scheme", "https");
    $scheme = "https" unless ($scheme =~ /\Ahttps?\z/i);
    return lc($scheme) . "://" . $self->baseHost();
}

=head2 B<[Public] setMeta(%meta)>

    Nastavi metadata stranky pro aktualni request (na konci requestu je nuluje flush). Sablony je
    maji v promenne meta, hlavicku dokumentu z nich sklada templates/meta.html (vse escapovane):

      title       - titulek (layouty enginu ho pouziji, kdyz stranka nepreda title)
      description - popis stranky (jinak conf http.description)
      keywords    - klicova slova (jinak conf http.keywords)
      canonical   - kanonicka adresa, typicky $WEB->absUrl(page => ...)
      robots      - napr. 'noindex'
      og          - hash OpenGraph { image => ..., type => ... } (og:title a og:description se doplni)

    Opakovane volani hodnoty doplnuje / prepisuje; undef klic smaze.

    $WEB->setMeta(title => $ukol->{'title'}, canonical => $WEB->absUrl(page => 'ukoly', func => 'detail', id => $id));

=cut

sub setMeta {
    my ($self, %meta) = @_;
    $self->{'meta'} = {} unless (ref($self->{'meta'}) eq 'HASH');
    foreach my $key (keys %meta) {
        if (defined($meta{$key})) {
            $self->{'meta'}->{$key} = $meta{$key};
        } else {
            delete $self->{'meta'}->{$key};
        }
    }
}

=head2 B<[Public] getMeta()>

    Vraci hashref metadat stranky nastavenych pres setMeta() (prazdny hash, kdyz nic nastaveno neni).

=cut

sub getMeta {
    my $self = shift;
    $self->{'meta'} = {} unless (ref($self->{'meta'}) eq 'HASH');
    return $self->{'meta'};
}

=head2 B<[Public] printHtmlHeader(%tmpl)>

    Vytiskne hlavicku HTML dokumentu (<!DOCTYPE html>...<head>) ze sablony layout_header
    (z %tmpl, jinak atribut objektu). Promenne (%tmpl, napr. title) jsou dostupne v sablone.
    Pri pwe.prettyhtml zjednodusi bile znaky.

=cut

sub printHtmlHeader {
    my ($self, %tmpl) = @_;

    my $layout = (defined($tmpl{'layout_header'}) ? $tmpl{'layout_header'} : $self->getValue("layout_header", ""));

    my $output = $self->genTmpl($layout, %tmpl);

    # print output to log
    $LOG->info("print layout : $layout \n$output") if ($tmpl{'log_output'});

    if ($CONF->getValue('pwe', 'prettyhtml', 0)) {
        $output = prettyHtml($output, '');
        $output =~ s/\<html/\n\<html/;
    }
    $self->{'output'} = 1;
    print $output;
}

=head2 B<[Public] printHtmlLayout(html_main => "Pages/X/main.html", %tmpl)>

    Vytiskne telo stranky ze sablony layout_body (z %tmpl, jinak atribut objektu); layout
    typicky INCLUDE-uje html_main. Pokud neni v %tmpl 'messenger', doplni ho z $USER->getMessenger()
    (flash zprava se tim smaze). Vsechny klice %tmpl jsou promenne sablony.

=cut

sub printHtmlLayout {
    my ($self, %tmpl) = @_;

    # zpravy ulozene v $USER (addMessage, setMessenger) se pripoji i ke zprave, kterou dodal vzhled
    if (defined($tmpl{'messenger'}) and $USER->existMessenger()) {
        my $more = $USER->getMessenger();
        $tmpl{'messenger'} .= $more if (defined($more) and !ref($tmpl{'messenger'}));
    }
    unless (defined($tmpl{'messenger'})) {
        $tmpl{'messenger'} = $USER->getMessenger();
    }

    my $layout = (defined($tmpl{'layout_body'}) ? $tmpl{'layout_body'} : $self->getValue("layout_body", ""));

    my $output = $self->genTmpl($layout, %tmpl);

    # print output to log
    $LOG->info("print layout : $layout \n$output") if ($tmpl{'log_output'});

    if ($CONF->getValue('pwe', 'prettyhtml', 0)) {
        $output = prettyHtml($output, ' ');
        $output =~ s/\<\/html\>/\<\/html\>\n/;
    }
    $self->{'output'} = 1;
    print $output;
}

=head2 B<[Public] printAjaxLayout(ajax_id => [...], ajax_tmpl => [...]|ajax_html => [...], ajax_data => {...}|[{...},...])>

    Sestavi a vytiskne JSON odpoved pro pwe.js: {"REPLACE":[{"ID":id,"HTML":html},...]}.
    Pro kazde id v ajax_id se pouzije bud hotove HTML z ajax_html, nebo se vyrenderuje sablona
    z ajax_tmpl s daty z ajax_data (jedna sablona/hash se pouzije pro vsechna id, pole = po
    jednom pro kazde id). Pokud existuje messenger, prida se pod ID "messenger". Bez obsahu
    vraci {"REPLACE":[]} (klient pak vyprazdni #messenger).
    Pouzivat spolu s printHttpHeader(type => 'ajax').

=cut

sub printAjaxLayout {
    my ($self, %tmpl) = @_;

    if ((ref($tmpl{'ajax_tmpl'}) eq "ARRAY") and (ref($tmpl{'ajax_id'}) eq "ARRAY")) {

        if (ref($tmpl{'ajax_data'}) ne "ARRAY") {
            if (ref($tmpl{'ajax_data'}) eq "HASH") {
                $tmpl{'ajax_data'} = [$tmpl{'ajax_data'}];
            } else {
                $LOG->error("Invalid set AjaxLayout data !");
                $tmpl{'ajax_data'} = [{}];
            }
        }

        my @id   = @{$tmpl{'ajax_id'}};
        my @tmpl = @{$tmpl{'ajax_tmpl'}};
        my @data = @{$tmpl{'ajax_data'}};

        my $i = 0;
        foreach (@id) {
            my $html = $self->genTmpl(((@tmpl > 1) ? $tmpl[$i] : $tmpl[0]), %{((@data > 1) ? $data[$i] : $data[0])});
            $html = prettyHtml($html, ' ') if ($CONF->getValue('pwe', 'prettyhtml', 0));
            $self->setAjax($id[$i], $html);
            $i++;
        }

    } elsif ((ref($tmpl{'ajax_html'}) eq "ARRAY") and (ref($tmpl{'ajax_id'}) eq "ARRAY")) {

        my @id   = @{$tmpl{'ajax_id'}};
        my @html = @{$tmpl{'ajax_html'}};

        my $i = 0;
        foreach (@id) {
            $self->setAjax($id[$i], $html[$i]);
            $i++;
        }
    }

    # SET messenger: zprava z $USER se pripoji k polozce, kterou uz pridal vzhled
    if ($self->existMessenger()) {
        my $more  = $USER->getMessenger();
        my ($had) = grep { ref($_) eq 'HASH' and defined($_->{'ID'}) and $_->{'ID'} eq 'messenger' } @{$self->{'ajax'}->{'REPLACE_JSON'}->{'REPLACE'} || []};
        if ($had) {
            $had->{'HTML'} = (defined($had->{'HTML'}) ? $had->{'HTML'} : '') . (defined($more) ? $more : '');
        } else {
            $self->setAjax("messenger", $more);
        }
    }

    my $output = $self->renderReplaceJSON();

    # print output to log
    $LOG->info("print Ajax layout : \n$output") if ($tmpl{'log_output'});

    $self->{'output'} = 1;
    print $output;
}

=head2 B<[Public] genTmpl($src,%tmpl)>

    Metoda vyrenderuje sablonu (Template Toolkit) a vrati vystup jako retezec.

    $src  - cesta k sablone relativni k pwe.home, nebo primo text sablony:
            *.tmpl              - soubor, bez chompu bilych znaku
            *.html, *.css, *.js - soubor, s PRE_CHOMP, POST_CHOMP a TRIM
            \"text [% x %]"     - odkaz na skalar je vzdy text sablony (inline)
            cokoliv jineho      - retezec "text [% promenna %] text" se zpracuje jako sablona;
                                  za cestu se povazuje jen retezec bez mezer a znaku < > [ ] koncici
                                  jednou z pripon vyse ("Ulozeno do report.html" je text)
    %tmpl - promenne pro sablonu (klic => hodnota)

    my $html = $WEB->genTmpl("Pages/mojeStranka/main.html", title => "Nadpis", items => \@items);
    my $text = $WEB->genTmpl("Ahoj [% name %]", name => "svete");

    POZOR: prvni argument je zdroj sablony - nikdy do nej nespojuj data od uzivatele nebo z databaze
    ("Ulozeno: $nazev"), ta patri do promennych. Bloky [% PERL %] v inline sablonach vypina
    conf tmpl.evalperl_inline => 0 (vychozi = tmpl.evalperl kvuli kompatibilite).

    Do %tmpl metoda vzdy doplni (a pripadne prepise) automaticke promenne: idp, script_name,
    parameters, cookie_id, group, script_page, script_func, start_time (cas startu webserveru, jinak
    procesu enginu), http_https, http_host (bez portu), http_host_full, http_referer, server_name,
    request_uri, use_language, languages, def_language, cookie_name, http_host_path, name_page,
    conf_title, conf_keywords, conf_description, conf_development, full_url, hostname, random_number
    (nahodne cislo requestu z /dev/urandom) a rb_list (resource bundly aktivni stranky pro vychozi
    jazyk a pro pouzity jazyk). Hlavicka Host se pouzije jen ve tvaru host[:port], jinak plati
    http.base_url; request_uri a http_referer maji znaky < > " ' ` mezeru a ridici znaky zakodovane
    (%XX), takze je nelze vypsat jako HTML - pri vypisu je presto filtruj (| html).

    Nove promenne se doplni jen tehdy, kdyz je volajici nepredal sam: csrf_token (CSRF token
    session, viz templates/csrf.html), lang_code (kod jazyka pro <html lang>: CZE -> cs, EN -> en,
    conf http.lang_codes), meta (metadata ze setMeta), web_root (cesta korene webu s lomitkem na
    zacatku i na konci - predpona odkazu na soubory: "[% web_root %]static/a.css"), csp_strict
    a csp_strict_style (1 = politika http.csp nedovoluje skript, resp. styl vlozeny do stranky,
    viz cspStrict) a pwe
    (pwe.url(...), pwe.abs_url(...),
    pwe.plural(pocet, tvary), pwe.rb(klic, hodnoty), pwe.rb_load(rb, rb_list)).

    Resource bundle se v jednom renderu vyhodnoti jednou (templates/resource_bundle.tmpl), i kdyz
    ho PROCESSuje vic vlozenych sablon. Soubory jen se statickymi texty se navic vyhodnoti jednou
    za proces a rendery dostavaji kopii z cache (viz resourceBundleLoad).

    Chyba sablony se zaloguje (error) a vrati se to, co se stihlo vygenerovat (typicky "").

=cut

sub genTmpl {
    my ($self, $src, %tmpl) = @_;

    my $out = "";

    $LOG->delay("gen_tmpl");

    $self->setTemplateVariables(\%tmpl);

    my ($TEMPLATE, $input, $label);

    if (defined($src) and !ref($src) and $src =~ /\A[^\s<>\[\]]+\.(tmpl|html|css|js)\z/) {

        # SABLONA JE V SOUBORU (*.tmpl bez chompu, ostatni s chompem a trimem - jiny objekt Template)
        $TEMPLATE = (($1 eq 'tmpl') ? $self->genTemplateObject() : $self->genTemplateObject('postchomp' => 1, 'prechomp' => 1, 'trim' => 1));
        $input    = $src;
        $label    = $src;
    } else {

        # VLASTNI (INLINE) SABLONA: text nebo odkaz na skalar; undef sablona nema
        my $text = ((ref($src) eq 'SCALAR') ? ${$src} : $src);
        $text     = "" if (ref($text) or !$text);
        $TEMPLATE = $self->genTemplateObject('inline' => 1);
        $input    = $self->inlineTemplate($TEMPLATE, $text);
        $label    = "(internal template)";
    }

    # Po renderu se objektu Template vrati stash, ktery mel pred nim. Template Toolkit promenne lokalizuje sam
    # (clone/declone), ale sablona s [% PERL %] blokem muze zivy stash poskodit (napr. smazat _PARENT) a promenne
    # by pak zustaly ve sdilenem objektu i pro dalsi requesty - objekt Template je v cache procesu, takze by data
    # pretekala mezi uzivateli (regrese 2.1.0, templates/DumpData.tmpl). Stejny postup je spravny i pro render
    # volany z jineho renderu (vnejsi sablona dostane zpet svuj stash, ne korenovy). Ze stejneho duvodu se vraci
    # i tabulka bloku: process() ji na zacatku nuluje, takze by vnejsi sablona prisla o sve [% BLOCK %].
    my $context = $TEMPLATE->context;
    my $stash   = $context->stash;
    my $blocks  = $context->{'BLOCKS'};

    $TEMPLATE->process($input, \%tmpl, \$out) || $LOG->error((ref($input) ? '' : "$input ") . $TEMPLATE->error . " " . $Template::ERROR);

    $context->{'STASH'}  = $stash if ($context->stash != $stash);
    $context->{'BLOCKS'} = $blocks if (ref($blocks) eq 'HASH');

    $LOG->delay("gen_tmpl", "Generate template $label");

    return $out;
}

=head2 B<[Private] setTemplateVariables($tmpl)>

    Doplni do hashe promennych sablony automaticke promenne (seznam viz genTmpl). Vetsina se vzdy
    prepise; cookie_id, csrf_token, field_errors, consent, web_root, csp_strict, csp_strict_style,
    lang_code, meta a pwe jen kdyz je volajici nepredal (sablona e-mailu tak dostava id session
    a token prazdne, web se stejnojmennou vlastni promennou ji neztrati).

=cut

sub setTemplateVariables {
    my ($self, $tmpl) = @_;

    my ($host, $host_full) = $self->requestHost();
    my $base_host = $self->baseHost();

    # SET default values
    $tmpl->{'idp'}         = $self->getValue("idp",         undef);
    $tmpl->{'script_name'} = (@{$self->routes()} ? $self->webPath() : '') . $self->getValue("script_name", 'pwe.fcgi');
    $tmpl->{'parameters'}  = $self->getParameters();

    $tmpl->{'cookie_id'}        = $USER->getSid() unless (exists($tmpl->{'cookie_id'}));
    $tmpl->{'group'}            = $USER->getGroup();
    $tmpl->{'script_page'}      = $USER->getValue("page", undef, "default");
    $tmpl->{'script_func'}      = $USER->getValue("func", undef, "default");
    $tmpl->{'start_time'}       = $USER->getValue("env", "APACHE_START_TIME", $^T);
    $tmpl->{'http_https'}       = ($USER->isHttps() ? "https://" : "http://");
    $tmpl->{'http_host'}        = $host;
    $tmpl->{'http_host_full'}   = $host_full;
    $tmpl->{'server_name'}      = $USER->getValue("env", "SERVER_NAME", $base_host);
    $tmpl->{'request_uri'}      = uriSafe($USER->getValue("env", "REQUEST_URI", "/"));
    $tmpl->{'use_language'}     = $USER->getValue("language", undef, "CZE");
    $tmpl->{'languages'}        = $CONF->getValue("http", "languages", ["CZE"]);
    $tmpl->{'def_language'}     = @{$CONF->getValue("http", "languages", ["CZE"])}[0];
    $tmpl->{'cookie_name'}      = $CONF->getValue("http", "cookie_name", "unknown_cookie_name");
    $tmpl->{'http_host_path'}   = $CONF->getValue("http", "http_host_path", "/");
    $tmpl->{'name_page'}        = $CONF->getValue("http", "name", "UNKNOWN_NAME_PAGE");
    $tmpl->{'conf_title'}       = $CONF->getValue("http", "title", "");
    $tmpl->{'conf_keywords'}    = $CONF->getValue("http", "keywords", "");
    $tmpl->{'conf_description'} = $CONF->getValue("http", "description", "");
    $tmpl->{'conf_development'} = $self->isDevelopment();
    $tmpl->{'full_url'}         = $tmpl->{'http_https'} . $tmpl->{'server_name'} . "/";
    $tmpl->{'http_referer'}     = uriSafe($USER->getValue("env", "HTTP_REFERER", $tmpl->{'full_url'}));
    $tmpl->{'hostname'}         = hostname;

    # nahodne cislo requestu: pocita se az pri pouziti v sablone (cteni /dev/urandom), ne z rand()
    $tmpl->{'random_number'} = sub { return $self->randomNumber(); };

    # nove promenne nesmi prepsat stejnojmennou promennou, kterou si web predava sam
    $tmpl->{'csrf_token'} = $USER->csrfToken() unless (exists($tmpl->{'csrf_token'}));
    $tmpl->{'field_errors'} = $USER->getFieldErrors() unless (exists($tmpl->{'field_errors'}));
    $tmpl->{'consent'}      = $self->consent() unless (exists($tmpl->{'consent'}));
    $tmpl->{'web_root'}     = $self->webPath() unless (exists($tmpl->{'web_root'}));
    $tmpl->{'csp_strict'}       = $self->cspStrict()        unless (exists($tmpl->{'csp_strict'}));
    $tmpl->{'csp_strict_style'} = $self->cspStrict('style') unless (exists($tmpl->{'csp_strict_style'}));
    $tmpl->{'lang_code'}  = $self->langCode($tmpl->{'use_language'}) unless (exists($tmpl->{'lang_code'}));
    $tmpl->{'meta'}       = $self->getMeta() unless (exists($tmpl->{'meta'}));
    unless (exists($tmpl->{'pwe'})) {
        $tmpl->{'pwe'} = {
            'url'     => sub { return $self->url(@_); },
            'abs_url' => sub { return $self->absUrl(@_); },
            'rb_load' => sub { return $self->resourceBundleLoad(@_); },    # templates/resource_bundle.tmpl
            'plural'  => sub { my ($n, $forms) = @_; return $self->plural($n, $forms); },
            'rb'      => sub { return $self->rb(@_); },
            'field'   => sub { return $self->fieldState(@_); },                # templates/form_field.html
        };
    }

    # SET resource bundle
    my $activepage   = $USER->getActivePage();
    my @languages    = @{$CONF->getValue("http", "languages", [])};
    my $use_language = $USER->getValue("language", undef, "CZE");
    my $def_language = $languages[0];

    my @rb_list = (ref($tmpl->{'rb_list'}) eq 'ARRAY' ? @{$tmpl->{'rb_list'}} : ());
    if (!defined($def_language) or $use_language ne $def_language) {
        push(@rb_list, @{$self->getResourceBundleList($activepage, $def_language)});
    }
    push(@rb_list, @{$self->getResourceBundleList($activepage, $use_language)});
    $tmpl->{'rb_list'} = \@rb_list;

    # Hash rb je spolecny pro cely render (i pro vlozene sablony), aby templates/resource_bundle.tmpl
    # poznal, ze bundly uz v tomto renderu vyhodnotil (priznak rb.pwe_loaded).
    if (ref($tmpl->{'rb'}) eq 'HASH') {
        delete $tmpl->{'rb'}->{'pwe_loaded'};
    } elsif (!defined($tmpl->{'rb'})) {
        $tmpl->{'rb'} = {};
    }
}

=head2 B<[Private] randomNumber()>

    Vraci nahodne cislo 0..999999998 pro promennou sablon random_number. Bere se z generatoru
    Libs::User::genToken (/dev/urandom), nikdy z rand() - vystup rand() se nesmi dostat do stranky.
    V ramci requestu je stejne (nuluje flush).

=cut

sub randomNumber {
    my $self = shift;
    unless (defined($self->{'random_number'})) {
        my $hex = eval { local $SIG{__DIE__} = 'DEFAULT'; $USER->genToken(4) };
        $self->{'random_number'} = ((defined($hex) and $hex =~ /\A[0-9a-fA-F]{1,8}\z/) ? hex($hex) : (time() ^ ($$ << 8))) % 999999999;
    }
    return $self->{'random_number'};
}

=head2 B<[Private] langCode($language)>

    Prevede jazyk enginu (CZE, EN, ...) na kod jazyka pro atribut <html lang> (cs, en, ...).
    Poradi: conf http.lang_codes { CZE => 'cs' }, vestavena tabulka, dvoupismenny kod malymi
    pismeny, jinak prvni dve pismena.

=cut

sub langCode {
    my ($self, $language) = @_;

    $language = '' unless (defined($language) and !ref($language));
    my $map = $CONF->getValue("http", "lang_codes", undef);
    return $map->{$language} if (ref($map) eq 'HASH' and defined($map->{$language}) and $map->{$language} =~ /\A[A-Za-z0-9-]+\z/);
    return $LANG_CODE{uc($language)} if (exists($LANG_CODE{uc($language)}));
    return lc($1) if ($language =~ /\A([A-Za-z]{2})/);
    return "cs";
}

=head2 B<[Private] inlineTemplate($TEMPLATE,$text)>

    Vrati prelozenou inline sablonu (Template::Document) pro text $text. Prelozene sablony se
    drzi v cache procesu (nejvys 200 textu do 4 kB; pri zaplneni se cache vyprazdni), takze se
    stejny text - titulek, predmet e-mailu, zprava - neparsuje pri kazdem volani. Pri chybe prekladu
    vraci odkaz na text, at chybu standardne ohlasi process().

=cut

sub inlineTemplate {
    my ($self, $TEMPLATE, $text) = @_;

    my $cache = ($self->{'inline_cache'} ||= {});
    my $key   = "$TEMPLATE\n$text";
    return $cache->{$key} if ($cache->{$key});

    my $document = eval { local $SIG{__DIE__} = 'DEFAULT'; $TEMPLATE->context->template(\$text) };
    return \$text unless (ref($document) and UNIVERSAL::isa($document, 'Template::Document'));

    if (length($text) <= 4096) {
        %{$cache} = () if (scalar(keys %{$cache}) >= 200);
        $cache->{$key} = $document;
    }
    return $document;
}

=head2 B<[Public] genTemplateObject(%opt)>

    Metoda vrati objekt Template (Template Toolkit) s INCLUDE_PATH = (pwe.home, pwe.core) - sablona
    se hleda nejdrive ve webu, pak v enginu. Objekt se vytvari jen jednou pro kazdou kombinaci
    voleb a dale se vraci z cache (vytvareni objektu pro kazdy render bylo nejdrazsi casti requestu).
    Volby v %opt (evalperl, postchomp, prechomp, trim, recursion) jsou jen vychozi hodnoty -
    pokud je stejny klic nastaven v conf sekci tmpl, ma prednost konfigurace. Bez voleb
    i konfigurace plati EVAL_PERL=1, POST_CHOMP=0, PRE_CHOMP=0, TRIM=0, RECURSION=1.

    Volba inline => 1 (pouziva genTmpl pro inline sablony): kdyz se conf tmpl.evalperl_inline lisi
    od tmpl.evalperl, vrati zvlastni objekt s timto nastavenim EVAL_PERL a bez cache na disku;
    jinak stejny objekt jako bez voleb.

    Prelozene sablony se ukladaji do pwe.home + tmpl.croot, jen kdyz je zapnute tmpl.cache a
    tmpl.croot je nastaveny (tmpl.cache => 0 tedy na disk nezapisuje nic). Pripona prelozeneho
    souboru nese nastaveni objektu (.ttc<evalperl><prechomp><postchomp><trim>), aby si objekt pro
    *.html a objekt pro *.tmpl nepodavaly sablonu prelozenou s jinym zachazenim s bilymi znaky.

    Kazdy objekt ma filtry js, json, attr, niceprice, number, money a date a vmetodu json
    (viz POPIS).
    Pri selhani konstruktoru Template metoda die.

    my $TEMPLATE = $WEB->genTemplateObject('postchomp' => 1, 'prechomp' => 1, 'trim' => 1);

=cut

sub genTemplateObject {
    my ($self, %opt) = @_;

    my $evalperl = $CONF->getValue("tmpl", "evalperl", (defined($opt{'evalperl'}) ? $opt{'evalperl'} : 1));

    # inline sablony: zvlastni objekt jen kdyz ma mit jine EVAL_PERL nez souborove sablony
    my $inline_only = 0;
    if (delete $opt{'inline'}) {
        my $inline = $CONF->getValue("tmpl", "evalperl_inline", undef);
        if (defined($inline) and (($inline ? 1 : 0) != ($evalperl ? 1 : 0))) {
            $opt{'inline_evalperl'} = ($inline ? 1 : 0);
        }
    }
    if (exists($opt{'inline_evalperl'})) {
        $inline_only = 1;
        $evalperl    = $opt{'inline_evalperl'};
    }

    # Objekt Template je drahy (kompiluje konfiguraci, drzi cache prelozenych sablon) - drzime jeden
    # na kazdou kombinaci voleb po celou dobu zivota procesu. Zmeny souboru sablon hlida Template sam
    # (STAT_TTL), cache prezije i flush().
    my $cache_key = join(';', map { "$_=" . (defined($opt{$_}) ? $opt{$_} : '') } sort keys %opt);
    return $self->{'template_cache'}->{$cache_key} if ($self->{'template_cache'}->{$cache_key});

    $LOG->delay("gen_tmpl_obj");

    my %config = (
        'INCLUDE_PATH' => [$CONF->getRoots()],    # web (pwe.home) ma prednost pred enginem (pwe.core)
        'EVAL_PERL'  => $evalperl,                                                                                     # Povolit pouzivani perl syntaxe v sablonach
        'POST_CHOMP' => $CONF->getValue("tmpl", "postchomp", (defined($opt{'postchomp'}) ? $opt{'postchomp'} : 0)),    # Removes whitespace before/after directives (default: 0).
        'PRE_CHOMP'  => $CONF->getValue("tmpl", "prechomp",  (defined($opt{'prechomp'})  ? $opt{'prechomp'}  : 0)),    # Removes whitespace before/after directives (default: 0).
        'TRIM'       => $CONF->getValue("tmpl", "trim",      (defined($opt{'trim'})      ? $opt{'trim'}      : 0)),    # Remove leading and trailing whitespace from template (default: 0)
        'RECURSION'  => $CONF->getValue("tmpl", "recursion", (defined($opt{'recursion'}) ? $opt{'recursion'} : 1)),    # Povolit volani recursivniho volani (includ zavola sam sebe)
        'FILTERS'    => {
            'js'        => \&filterJs,
            'json'      => \&filterJson,
            'attr'      => \&filterAttr,
            'niceprice' => [sub { my ($context, $round, $point) = @_; return sub { return nicePrice($_[0], $round, $point); }; }, 1],
            'number'    => [sub { my ($context, $decimals) = @_; return sub { return $self->formatNumber($_[0], $decimals); }; }, 1],
            'money'     => [sub { my ($context, $currency, $decimals) = @_; return sub { return $self->formatMoney($_[0], $currency, 'decimals' => $decimals); }; }, 1],
            'date'      => [sub { my ($context, $format) = @_; return sub { return $self->formatDate($_[0], $format); }; }, 1],
        },
    );

    # Cache prelozenych sablon na disku jen kdyz je zapnuta a ma kam zapisovat; pripona podle nastaveni objektu.
    my $croot = $CONF->getValue("tmpl", "croot", undef);
    if (!$inline_only and $CONF->getValue("tmpl", "cache", undef) and defined($croot) and length($croot)) {
        $config{'COMPILE_DIR'} = $CONF->getValue("pwe", "home", "") . $croot;
        $config{'COMPILE_EXT'} = ".ttc" . join('', map { int($_ || 0) } ($config{'EVAL_PERL'}, $config{'PRE_CHOMP'}, $config{'POST_CHOMP'}, $config{'TRIM'}));
    }

    my $TEMPLATE = Template->new(%config) || die $Template::ERROR, "\n";

    # [% data.json %] pro hash, pole i skalar (bezpecne i uvnitr <script>)
    foreach my $kind ('hash', 'list', 'scalar') {
        $TEMPLATE->context->define_vmethod($kind, 'json', \&jsonEncode);
    }

    $LOG->delay("gen_tmpl_obj", "Generated template object");

    $self->{'template_cache'}->{$cache_key} = $TEMPLATE;
    return $TEMPLATE;
}

=head2 B<[Public] convertToRewrite($value)>

    Metoda prevede text na URL "slug": odstrani diakritiku (Cz::Cstocs utf8_ascii),
    vsechny ne-slovni znaky nahradi podtrzitkem, orizne podtrzitka na zacatku a konci
    a prevede na mala pismena. Napr. "Prilis zlutoucky kun!" (s diakritikou) -> "prilis_zlutoucky_kun".

=cut

sub convertToRewrite {
    my ($self, $value) = @_;
    $value = utf8_ascii($value);
    $value =~ s/\W+/_/g;
    $value =~ s/^\_//;
    $value =~ s/\_$//;
    $value = lc($value);
    return $value;
}

=head2 B<[Public] renderReplaceJSON()>

    Metoda vraci obsah AJAX bufferu (naplneneho pres setAjax) jako JSON retezec ve tvaru
    {"REPLACE":[{"ID":"id_elementu","HTML":"obsah"},...]}, ktery zpracovava pwe.js.
    Prazdny buffer dava {"REPLACE":[]}. Vola ji printAjaxLayout.

=cut

sub renderReplaceJSON {
    my $self = shift;
    $LOG->delay("jsonout");
    my $ajax = $self->getValue("ajax", {});
    my $json = to_json(($ajax->{"REPLACE_JSON"} || {'REPLACE' => []}), {'utf8' => 0, 'pretty' => 0});
    $LOG->delay("jsonout", "Revert hash to json (ajax)");

    return $json;
}

###########
### SET ###
###########

=head2 B<[Private] setAjax($key,$value)>

    Metoda prida do AJAX bufferu dvojici ID => $key (id HTML elementu) a HTML => $value
    (novy obsah elementu). Buffer vypisuje renderReplaceJSON a na konci requestu nuluje flush().

=cut

sub setAjax {
    my ($self, $key, $value) = @_;
    push(@{$self->{'ajax'}->{'REPLACE_JSON'}->{'REPLACE'}}, {'ID' => $key, 'HTML' => $value});
}

=head2 B<[Public] setMessenger($msg,%tmpl)>

    Metoda vyrenderuje sablonu $msg (cesta k souboru nebo text, viz genTmpl) s promennymi %tmpl
    a vysledne HTML ulozi jako zpravu (messenger) pres $USER->setMessenger(). Zprava se zobrazi
    pri nejblizsim vykresleni layoutu (printHtmlLayout / printAjaxLayout) a pak se smaze -
    prezije tedy i presmerovani.

    Zprava je HTML: hodnoty od uzivatele do ni patri jen jako promenne sablony vypsane pres
    filtr html, nikdy spojene do prvniho argumentu.

    $WEB->setMessenger("Pages/mojeStranka/msg.html", msg_error => $error);

=cut

sub setMessenger {
    my ($self, $msg, %tmpl) = @_;
    my $messenger = $self->genTmpl($msg, %tmpl);
    $USER->setMessenger($messenger);
}

=head2 B<[Public] addMessage(level => $uroven, key => $klic | text => $text, vars => {...}, title => $titulek)>

    Prida zpravu uzivateli k tem, ktere uz na zobrazeni cekaji (setMessenger zpravu nahrazuje,
    addMessage pridava). Zobrazi se pri nejblizsim vykresleni layoutu a prezije presmerovani.

      level  success | info | warning | danger (vychozi info; ok = success, error = danger)
      key    klic textu rb.msg.<klic> aktivni stranky, nebo pole klicu (zprava se seznamem);
             text je HTML od autora webu, mista %{nazev} se nahradi hodnotami z vars
             prevedenymi pro HTML
      text   hotovy text mimo resource bundle; vypise se prevedeny pro HTML
      title  tucny titulek pred textem (prevede se pro HTML)

    $WEB->addMessage(level => 'success', key => 'ok_saved', vars => { nazev => $nazev });
    $WEB->addMessage(level => 'warning', text => "Sklad hlasi jen $ks ks");

    Vzhled zpravy urcuje sablona templates/message.html (web ji prepise vlastni). Vraci 1,
    bez textu (chybi key i text) 0.

=cut

sub addMessage {
    my ($self, %opt) = @_;

    my $wanted = ((defined($opt{'level'}) and !ref($opt{'level'}) and length($opt{'level'})) ? lc($opt{'level'}) : 'info');
    my $level  = $MESSAGE_LEVEL{$wanted};
    unless ($level) {
        $LOG->error("addMessage: neznama uroven " . $LOG->mask(undef, $wanted) . " - pouzita info");
        $level = 'info';
    }

    my %vars;
    if (ref($opt{'vars'}) eq 'HASH') {
        $vars{$_} = htmlEscape($opt{'vars'}->{$_}) foreach (keys %{$opt{'vars'}});
    }

    my @items;
    foreach my $key ((ref($opt{'key'}) eq 'ARRAY') ? @{$opt{'key'}} : ($opt{'key'})) {
        next unless (defined($key) and !ref($key) and length($key));
        my $text = $self->rb("msg.$key", %vars);
        push(@items, (ref($text) ? htmlEscape("[msg.$key]") : (($text eq "[msg.$key]") ? htmlEscape($text) : $text)));
    }
    push(@items, htmlEscape($opt{'text'})) if (defined($opt{'text'}) and !ref($opt{'text'}) and length($opt{'text'}));
    return 0 unless (@items);

    my $html = $self->genTmpl(
        "templates/message.html",
        'level' => $level,
        'items' => \@items,
        'title' => ((defined($opt{'title'}) and !ref($opt{'title'})) ? $opt{'title'} : ''),
    );

    my $waiting = ($USER->existMessenger() ? $USER->getMessenger() : '');
    $USER->setMessenger((defined($waiting) ? $waiting : '') . $html);
    return 1;
}

=head2 B<[Public] getMessenger()>

    Vraci zpravu (messenger) k zobrazeni a smaze ji; bez zpravy vraci undef. Deleguje na
    $USER->getMessenger() - vzhledy webu bez databaze na tuto metodu deleguji.

=cut

sub getMessenger {
    my $self = shift;
    return $USER->getMessenger();
}

=head2 B<[Public] setIDP($idp)>

    Metoda nastavi identifikator stranky (idp), ktery je v sablonach dostupny jako promenna idp
    (napr. pro zvyrazneni aktivni polozky menu nebo id elementu <body>). Stranka ho typicky
    vola na zacatku kazde funkce: $WEB->setIDP("mojeStranka"). Na konci requestu se nuluje (flush).

=cut

sub setIDP {
    my ($self, $idp) = @_;
    $self->{'idp'} = $idp;
}

=head2 B<[Public] getIDP()>

    Metoda vraci identifikator stranky nastaveny pres setIDP(); pokud nebyl nastaven,
    vraci 'unknownidp'.

=cut

sub getIDP {
    my $self = shift;
    return (defined($self->{'idp'}) ? $self->{'idp'} : 'unknownidp');
}

=head2 B<[Public] getParameters()>

    Metoda vraci hashref vsech vstupnich parametru requestu ve tvaru { nazev => prvni_hodnota }
    (z vicehodnotovych parametru se bere jen prvni hodnota). V sablonach je dostupny jako
    promenna parameters. Hodnoty jsou surova data od klienta - pri vypisu je filtruj (| html).

=cut

sub getParameters {
    my $self       = shift;
    my $parameters = {};
    while (my ($key, $value) = each(%{$USER->getParams()})) {
        $parameters->{$key} = @{$value}[0];
    }
    return $parameters;
}

=head2 B<[Public] consent()>

    Souhlas navstevnika s cookies podle conf sekce consent; v sablonach promenna consent. Vraci hash:
        enabled     1 = web se na souhlas pta (sekce consent ma aspon jednu kategorii)
        decided     1 = navstevnik uz volil (cookie s volbou je platna a ma verzi z konfigurace)
        <kategorie> 1 = navstevnik kategorii povolil; pro kazdou kategorii z consent.categories
        categories  pole nazvu kategorii, version, cookie, days, path - nastaveni pro pwe.js
        labels      vestavene texty listy v jazyce requestu (templates/cookie_consent.html)

    Volbu uklada pwe.js (pweConsent) do cookie consent.cookie ve tvaru "v<verze>:<kategorie>.<kategorie>".
    Hodnota se cte prisne: jina verze, jiny tvar nebo neznama kategorie souhlas nedavaji. Nazev
    kategorie: male pismeno a nejvys 31 dalsich znaku a-z 0-9 _; nazev klice tohoto hashe byt nesmi.

=cut

sub consent {
    my $self = shift;

    return $self->{'consent'} if (ref($self->{'consent'}) eq 'HASH');

    my @categories;
    my $list = $CONF->getValue("consent", "categories", undef);
    foreach my $name ((ref($list) eq 'ARRAY') ? @{$list} : ()) {
        next unless (defined($name) and !ref($name));
        if ($name !~ /\A[a-z][a-z0-9_]{0,31}\z/ or $CONSENT_RESERVED{$name}) {
            $LOG->error("consent.categories: neplatny nazev kategorie " . $LOG->mask(undef, $name) . " - preskocen") unless ($self->{'consent_reported'}->{$name}++);
            next;
        }
        push(@categories, $name) unless (grep { $_ eq $name } @categories);
    }

    my $cookie = $CONF->getValue("consent", "cookie", "pwe_consent");
    $cookie = "pwe_consent" unless (defined($cookie) and !ref($cookie) and $cookie =~ /\A[A-Za-z0-9_.\-]{1,64}\z/);
    my $days = $CONF->getValue("consent", "days", 180);
    $days = 180 unless (defined($days) and !ref($days) and $days =~ /\A[0-9]{1,4}\z/ and $days > 0);
    my $version = $CONF->getValue("consent", "version", 1);
    $version = 1 unless (defined($version) and !ref($version) and $version =~ /\A[0-9]{1,6}\z/);

    my $code   = $self->langCode($USER->getValue("language", undef, "CZE"));
    my %labels = %{$CONSENT_LABELS{$code} || $CONSENT_LABELS{'en'}};
    foreach my $name (@categories) {
        $labels{"cat_$name"}        = ucfirst($name) unless (exists($labels{"cat_$name"}));
        $labels{"cat_${name}_desc"} = ''             unless (exists($labels{"cat_${name}_desc"}));
    }

    my %state = (
        'enabled'    => (@categories ? 1 : 0),
        'decided'    => 0,
        'version'    => $version + 0,
        'cookie'     => $cookie,
        'days'       => $days + 0,
        'path'       => $CONF->getValue("http", "http_host_path", "/"),
        'categories' => [@categories],
        'labels'     => \%labels,
    );
    $state{$_} = 0 foreach (@categories);

    if (@categories) {
        my $sent = $USER->getValue("env", "HTTP_COOKIE", '');
        if (defined($sent) and !ref($sent) and length($sent) <= 16384 and $sent =~ /(?:\A|;\s*)\Q$cookie\E=([^;]*?)\s*(?:;|\z)/) {
            my $value = $1;
            if ($value =~ /\Av([0-9]{1,6}):((?:[a-z][a-z0-9_]{0,31}(?:\.[a-z][a-z0-9_]{0,31}){0,31})?)\z/ and $1 == $state{'version'}) {
                my %allowed = map { $_ => 1 } split(/\./, $2);
                $state{'decided'} = 1;
                $state{$_} = ($allowed{$_} ? 1 : 0) foreach (@categories);
            }
        }
    }

    $self->{'consent'} = \%state;
    return $self->{'consent'};
}

=head2 B<[Public] hasConsent($kategorie)>

    Vraci 1, kdyz navstevnik povolil cookies kategorie $kategorie (viz consent), jinak 0.
    Kategorie "necessary" je povolena vzdy. Bez sekce consent v konfiguraci souhlas neni nikdy.

=cut

sub hasConsent {
    my ($self, $category) = @_;

    return 0 unless (defined($category) and !ref($category) and length($category));
    return 1 if ($category eq 'necessary');

    my $state = $self->consent();
    return 0 unless (grep { $_ eq $category } @{$state->{'categories'}});
    return ($state->{$category} ? 1 : 0);
}

=head2 B<[Public] fieldState($nazev, $hodnota)>

    Stav pole formulare v tomto requestu, v sablone pwe.field(nazev, hodnota). Vraci hash:
        sent      1 = request parametr tohoto nazvu nese
        value     prvni hodnota parametru ('' kdyz neprisel) - surova data od klienta
        has       1 = nektera z hodnot parametru je rovna $hodnota (zaskrtavaci pole, vyber)
        errors    pole klicu chyb validace tohoto pole
        form_sent 1 = formular byl odeslan: request je POST nebo ma chyby validace

    Na rozdil od promennych parameters a field_errors v sablone se nazev pole nikdy nezameni
    s vestavenou metodou Template Toolkitu (size, keys, item, ...).

=cut

sub fieldState {
    my ($self, $name, $wanted) = @_;

    $name = '' unless (defined($name) and !ref($name));

    my $params = $USER->getParams();
    my @values = ((ref($params) eq 'HASH' and ref($params->{$name}) eq 'ARRAY') ? @{$params->{$name}} : ());
    my $first  = $values[0];
    my $has    = 0;
    if (defined($wanted) and !ref($wanted)) {
        $has = ((grep { defined($_) and $_ eq $wanted } @values) ? 1 : 0);
    }

    my $all = $USER->getFieldErrors();

    return {
        'sent'      => (@values ? 1 : 0),
        'value'     => ((defined($first) and !ref($first)) ? $first : ''),
        'has'       => $has,
        'errors'    => [@{$USER->getFieldErrors($name)}],
        'form_sent' => (((uc($USER->getRequestMethod() || '') eq 'POST') or %{$all}) ? 1 : 0),
    };
}

=head2 B<[Public] existMessenger()>

    Metoda vraci 1, pokud je nastavena zprava (messenger) k zobrazeni, jinak undef.
    Deleguje na $USER->existMessenger().

=cut

sub existMessenger {
    my $self = shift;
    return $USER->existMessenger();
}

=head2 B<[Public] flush()>

    Konec requestu: vynuluje buffer AJAX odpovedi, id stranky (idp), metadata stranky (setMeta),
    nahodne cislo requestu, priznak rozepsane odpovedi (isOutputStarted), vypnuti session cookie
    (setSessionCookie) a hlavicky pridane pro request (addResponseHeader). Vola pwe.fcgi.

=cut

sub flush {
    my $self = shift;
    $self->{'ajax'}          = {};
    $self->{'meta'}          = {};
    $self->{'idp'}           = undef;
    $self->{'random_number'} = undef;
    $self->{'output'}        = 0;
    $self->{'status'}        = undef;
    $self->{'cookie_off'}    = 0;

    $self->{'response_headers'} = [];
    $self->{'locale_cache'}     = {};
    $self->{'rb_data'}          = undef;
    $self->{'consent'}          = undef;
}

#################################
### pomocne funkce (ne metody) ###
#################################

=head2 B<[Private] headerValue($value)>

    Hodnota bezpecna pro radek HTTP hlavicky: orizne se na prvnim ridicim znaku (CR, LF, NUL, ...).
    Oriznuti (ne vypusteni znaku) zajisti, ze z "302\nLocation: x" zbyde "302". undef dava "".

=cut

sub headerValue {
    my ($value) = @_;
    return '' unless (defined($value) and !ref($value));
    $value =~ s/[\x00-\x1f\x7f].*\z//s;
    return $value;
}

=head2 B<[Private] mimeToken($value,$default)>

    Cast typu obsahu (image/<x>, font/<x>) jen ze znaku A-Z a-z 0-9 . + -; prazdna hodnota = $default.

=cut

sub mimeToken {
    my ($value, $default) = @_;
    $value = headerValue($value);
    $value =~ s/[^A-Za-z0-9.+-]//g;
    return (length($value) ? $value : $default);
}

=head2 B<[Private] contentDisposition($filename)>

    Hodnota hlavicky Content-disposition pro prilohu. Jednoduche jmeno (A-Z a-z 0-9 . _ -) se pise
    primo, jine v uvozovkach s ASCII nahradou a navic jako filename*=UTF-8''... (RFC 6266), takze
    mezera, strednik ani uvozovka hlavicku nerozbiji a diakritika se zachova.

=cut

sub contentDisposition {
    my ($name) = @_;

    $name = headerValue($name);
    utf8::encode($name) if (utf8::is_utf8($name));
    $name = 'download' unless (length($name));
    return "attachment; filename=$name" if ($name =~ /\A[A-Za-z0-9._-]+\z/);

    (my $ascii = $name) =~ s/[\xc0-\xff][\x80-\xbf]*|[\x80-\xbf]/_/g;
    $ascii =~ s/[^\x20-\x7e]|["\\;%]/_/g;
    return "attachment; filename=\"$ascii\"; filename*=UTF-8''" . uriEscape($name);
}

=head2 B<[Private] etagValue($hodnota)>

    Hodnota hlavicky ETag z retezce volajiciho: hotovy validator ("..." nebo W/"...") necha,
    retezec z tisknutelnych znaku ASCII bez uvozovek obali uvozovkami, jiny nahradi jeho md5.
    Prazdna hodnota, undef a reference daji undef (bez hlavicky).

=cut

sub etagValue {
    my ($value) = @_;
    return undef unless (defined($value) and !ref($value) and length($value));
    return $value if ($value =~ m{\A(?:W/)?"[\x21\x23-\x7e]*"\z});
    return "\"$value\"" if ($value =~ /\A[\x21\x23-\x7e]+\z/);
    my $bytes = $value;
    utf8::encode($bytes) if (utf8::is_utf8($bytes));
    return '"' . Digest::MD5::md5_hex($bytes) . '"';
}

=head2 B<[Private] parseHttpDate($text)>

    Prevede datum z HTTP hlavicky ("Wed, 09 Feb 1994 08:23:32 GMT") na epochu; jiny tvar nebo
    neplatne datum da undef.

=cut

sub parseHttpDate {
    my ($text) = @_;
    return undef unless (defined($text) and !ref($text));
    return undef unless ($text =~ /\A\s*[A-Za-z]{3},\s+([0-9]{2})\s+([A-Za-z]{3})\s+([0-9]{4})\s+([0-9]{2}):([0-9]{2}):([0-9]{2})\s+GMT\s*\z/);
    my ($day, $mon, $year, $h, $m, $s) = ($1, $2, $3, $4, $5, $6);
    my ($index) = grep { lc($MONTH_NAME[$_]) eq lc($mon) } (0 .. 11);
    return undef unless (defined($index));
    return scalar(eval { local $SIG{__DIE__} = 'DEFAULT'; Time::Local::timegm($s, $m, $h, $day, $index, $year) });
}

=head2 B<[Private] parseRange($hlavicka,$velikost)>

    Rozlozi hlavicku Range s jednim rozsahem bajtu ("bytes=0-99", "bytes=100-", "bytes=-50")
    pro obsah o $velikost bajtech. Vraci [od, do] (vcetne), [] pro nesplnitelny rozsah a undef,
    kdyz se ma hlavicka ignorovat (jina jednotka, vice rozsahu, spatny zapis).

=cut

sub parseRange {
    my ($header, $size) = @_;

    return undef unless (defined($header) and !ref($header) and $header =~ /\A\s*bytes\s*=\s*([0-9]{0,18})\s*-\s*([0-9]{0,18})\s*\z/);
    my ($first, $last) = ($1, $2);

    if (length($first)) {
        return [] if ($first >= $size);
        $last = $size - 1 if (!length($last) or $last >= $size);
        return undef if ($last < $first);
        return [$first + 0, $last + 0];
    }

    return undef unless (length($last));
    return [] if ($last == 0 or $size == 0);
    $last = $size if ($last > $size);
    return [$size - $last, $size - 1];
}

=head2 B<[Private] httpDate($epoch,$separator)>

    Datum pro HTTP hlavicky v GMT: "Wed, 09 Feb 1994 08:23:32 GMT"; se separatorem '-' tvar pro
    expiraci cookie "Wed, 09-Feb-1994 08:23:32 GMT". Nazvy dnu a mesicu jsou pevne anglicke
    (nezavisi na locale procesu).

=cut

sub httpDate {
    my ($epoch, $separator) = @_;
    $separator = ' ' unless (defined($separator));
    my @t = gmtime($epoch);
    return sprintf('%s, %02d%s%s%s%04d %02d:%02d:%02d GMT', $DAY_NAME[$t[6]], $t[3], $separator, $MONTH_NAME[$t[4]], $separator, $t[5] + 1900, $t[2], $t[1], $t[0]);
}

=head2 B<[Private] htmlEscape($value)>

    Hodnota prevedena pro vypis v HTML (& < > " ' jako entity); undef a odkaz davaji "".

=cut

sub htmlEscape {
    my ($value) = @_;
    return '' unless (defined($value) and !ref($value));
    $value = "$value";
    $value =~ s/&/&amp;/g;
    $value =~ s/</&lt;/g;
    $value =~ s/>/&gt;/g;
    $value =~ s/"/&quot;/g;
    $value =~ s/'/&#39;/g;
    return $value;
}

=head2 B<[Private] uriEscape($value)>

    Percent-encoding hodnoty pro URL: vse krome A-Z a-z 0-9 - _ . ~ se zakoduje jako %XX (UTF-8).

=cut

sub uriEscape {
    my ($value) = @_;
    return '' unless (defined($value));
    $value = "$value";
    utf8::encode($value) if (utf8::is_utf8($value));
    $value =~ s/([^A-Za-z0-9\-_.~])/sprintf('%%%02X', ord($1))/ge;
    return $value;
}

=head2 B<[Private] uriSafe($uri)>

    Zakoduje (%XX) v adrese od klienta znaky, ktere se v platnem URI nemohou vyskytovat doslovne
    a ktere by pri vypisu do HTML skodily: < > " ' ` \ mezera a ridici znaky. Platna adresa se nemeni.

=cut

sub uriSafe {
    my ($uri) = @_;
    return '' unless (defined($uri) and !ref($uri));
    $uri =~ s/([\x00-\x20"'<>\\`\x7f])/sprintf('%%%02X', ord($1))/ge;
    return $uri;
}

=head2 B<[Private] queryString($parametry)>

    Query string adresy vcetne otazniku z hashe parametru ("?page=x&func=y&a=1"), bez parametru
    prazdny retezec. Poradi: page, func, ostatni podle abecedy; pole = opakovany parametr, undef
    a odkazy se vynechaji.

=cut

sub queryString {
    my ($param) = @_;

    my @pair;
    foreach my $key ((grep { exists($param->{$_}) } ('page', 'func')), (sort grep { $_ ne 'page' and $_ ne 'func' } keys %{$param})) {
        foreach my $value (ref($param->{$key}) eq 'ARRAY' ? @{$param->{$key}} : $param->{$key}) {
            next unless (defined($value) and !ref($value));
            push(@pair, uriEscape($key) . "=" . uriEscape($value));
        }
    }
    return (@pair ? "?" . join("&", @pair) : "");
}

=head2 B<[Private] urlArgs(@args)>

    Sjednoti argumenty url()/absUrl(): seznam klic => hodnota a pripadny posledni hashref
    (pojmenovane parametry z Template Toolkitu: [% pwe.url(page='x') %]) do jednoho seznamu.

=cut

sub urlArgs {
    my (@args) = @_;
    my $named = ((@args and ref($args[-1]) eq 'HASH') ? pop(@args) : {});
    pop(@args) if (@args % 2);
    return (@args, %{$named});
}

=head2 B<[Private] prettyHtml($output,$separator)>

    Zjednoduseni bilych znaku pri pwe.prettyhtml: odstrani konec radku za znackou a bile znaky mezi
    znackami nahradi $separator. Obsah elementu pre, textarea, script a style se nemeni.

=cut

sub prettyHtml {
    my ($output, $separator) = @_;

    my @part = split(m{(<(?:pre|textarea|script|style)\b.*?</(?:pre|textarea|script|style)\s*>)}is, $output);
    for (my $i = 0; $i < @part; $i += 2) {
        $part[$i] =~ s/\>\n/>/g;
        $part[$i] =~ s/\>\s+\</>$separator</g;
    }
    return join('', @part);
}

=head2 B<[Private] filterJs($text)>

    Filtr sablon js: text bezpecny uvnitr retezce JavaScriptu v apostrofech, uvozovkach i zpetnych
    apostrofech. Zaklad je Libs::Validate::escape_js (zpetne lomitko se zdvoji; apostrof, uvozovka,
    < > & = a ridici znaky se zapisi jako \uXXXX, oddelovace radku U+2028/U+2029 take), filtr navic
    zapise zpetny apostrof jako \u0060 a "${" jako \u0024{. Vysledek neobsahuje zadny znak
    s vyznamem v HTML, takze je bezpecny i v atributu (onclick) a ve <script>.

    <script>var nazev = '[% nazev | js %]';</script>

=cut

sub filterJs {
    my ($text) = @_;
    return '' unless (defined($text));
    $text = $VALIDATE->escape_js($text);
    $text =~ s/`/\\u0060/g;
    $text =~ s/\$\{/\\u0024{/g;
    return $text;
}

=head2 B<[Private] filterJson($text)>

    Filtr sablon json: z textu udela JSON retezec vcetne uvozovek, bezpecny uvnitr <script>
    (znaky < > & jsou zapsane jako \u003c \u003e \u0026). Pro struktury je vmetoda json:
    [% data.json %].

    <script>var cfg = { nazev: [% nazev | json %], polozky: [% polozky.json %] };</script>

=cut

sub filterJson {
    my ($text) = @_;
    return jsonEncode(defined($text) ? "$text" : '');
}

=head2 B<[Private] jsonEncode($data)>

    Prevede hodnotu (skalar, pole, hash) na JSON bezpecny uvnitr <script>: klice v abecednim
    poradi, znaky < > & a oddelovace radku U+2028/U+2029 jako \uXXXX. Objekt da null.
    Do HTML atributu patri vysledek jeste pres filtr html.

=cut

sub jsonEncode {
    my ($data) = @_;
    my $json = eval { local $SIG{__DIE__} = 'DEFAULT'; $JSON_ENCODER->encode($data) };
    return 'null' unless (defined($json));
    $json =~ s/</\\u003c/g;
    $json =~ s/>/\\u003e/g;
    $json =~ s/&/\\u0026/g;
    $json =~ s/(?:\xe2\x80\xa8|\x{2028})/\\u2028/g;
    $json =~ s/(?:\xe2\x80\xa9|\x{2029})/\\u2029/g;
    return $json;
}

=head2 B<[Private] filterAttr($text)>

    Filtr sablon attr: hodnota HTML atributu - & < > " ' (Libs::Validate::escape_html) a navic `
    jako entity. Na rozdil od filtru html nevznikne novy atribut ze zpetneho apostrofu u atributu
    bez uvozovek.

    <input value="[% hodnota | attr %]">

=cut

sub filterAttr {
    my ($text) = @_;
    return '' unless (defined($text));
    $text = $VALIDATE->escape_html($text);
    $text =~ s/`/&#96;/g;
    return $text;
}

=head2 B<[Private] nicePrice($price,$round,$point)>

    Filtr sablon niceprice (pouziva templates/niceprice.tmpl): zaokrouhli cenu na $round desetinnych
    mist (vychozi 0, nejvys 10), tisice oddeli $point (vychozi mezera; cislice se jako oddelovac
    nepouzije) a pri $round = 0 pripoji ",-".

    [% cena | niceprice(2) %]   ->  1 234.50

=cut

sub nicePrice {
    my ($price, $round, $point) = @_;

    $round = ((defined($round) and $round =~ /\A[0-9]{1,2}\z/) ? ($round > 10 ? 10 : $round + 0) : 0);
    $point = ' ' unless (defined($point) and length($point) and $point !~ /[0-9]/);
    $price = '' unless (defined($price));
    $price =~ s/\s+//g;
    $price = 0 unless ($price =~ /\A-?(?:[0-9]+\.?[0-9]*|\.[0-9]+)(?:[eE][-+]?[0-9]{1,3})?\z/);

    my $rounded = sprintf("%." . $round . "f", $price);
    1 while ($rounded =~ s/^(-?\d+)(\d\d\d)/$1$point$2/);
    return $rounded . ($round == 0 ? ',-' : '');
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
    require Libs::MyDBI;
    require Libs::User;
    require Libs::Validate;
    $LOG      = new Libs::Log;
    $CONF     = new Libs::Config;
    $DBI      = new Libs::MyDBI;
    $USER     = new Libs::User;
    $VALIDATE = new Libs::Validate;
}

1;
