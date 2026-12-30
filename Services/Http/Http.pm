package Services::Http::Http;

=head1 NAME

Services::Http::Http - klient HTTP pro volani cizich sluzeb (casovy limit, limit velikosti, overeni TLS, ochrana proti SSRF)

=cut

use strict;
use HTTP::Tiny;
use JSON ();
use Socket ();
use Time::HiRes ();
use MIME::Base64 ();

=head1 DESCRIPTION

    Sluzba posila pozadavky HTTP a HTTPS na cizi servery (API, webhooky). Web ji zapina nazvem
    'Http' v pwe.core_services, stranka ji dostane injektorem:

      sub Service_Http { my ($self, $input) = @_; $HTTP = $input; }

      my $r = $HTTP->get($url, %volby);
      my $r = $HTTP->post($url, form => { a => 1 }, %volby);
      my $r = $HTTP->post($url, content => $bajty, type => 'text/xml', %volby);
      my $r = $HTTP->postJson($url, $data, %volby);
      my $r = $HTTP->request('PUT', $url, data => $data, %volby);

    Vysledek je vzdy hash, sitova chyba ani odpoved s chybovym kodem neni vyjimka:

      ok      => 1 | 0         1 jen pro celou prectenou odpoved 2xx (a platny JSON, kdyz se cekal)
      status  => 200           kod odpovedi; 0, kdyz zadna odpoved neprisla
      reason  => 'OK'          text za kodem odpovedi
      headers => { ... }       hlavicky odpovedi, nazvy malymi pismeny (opakovana hlavicka = pole hodnot)
      content => $bajty        telo odpovedi
      data    => ...           dekodovany JSON, jinak undef
      url     => 'https://..'  adresa, ze ktere odpoved prisla (po presmerovani posledni)
      error   => undef         nebo druh chyby:

        timeout     vyprsel cas (volba timeout)
        connect     spojeni se nenavazalo nebo se prerusilo driv, nez prisla cela platna odpoved
        tls         certifikat serveru neprosel overenim nebo selhalo navazani TLS
        too_large   telo odpovedi je vetsi nez max_size (content je prazdny)
        bad_url     adresa (i cil presmerovani) neni platna adresa http/https
        bad_header  hodnota hlavicky, volby type nebo bearer obsahuje nepovolene znaky (i prazdny bearer)
        denied      cil neni povoleny: neverejna adresa pri public_only, presmerovani z https na http
                    nebo z verejne adresy na neverejnou
        redirects   presmerovani je vic nez max_redirect (status a headers jsou z posledniho)
        json        odpoved 2xx mela byt JSON a neni (content zustava)
        http        odpoved s jinym kodem nez 2xx (status, headers, content i data jsou vyplnene)

    Volby jednoho volani: headers => { Nazev => hodnota }, query => { nazev => hodnota } (pripoji
    se k adrese), timeout, max_size, max_redirect, public_only, json => 1 | 0 (odpoved dekodovat
    jako JSON vzdy / nikdy; bez volby podle typu obsahu), basic => [ jmeno, heslo ],
    bearer => $token, log_path => 0 (do logu jen server, ne cesta - pro adresy s tajnym klicem
    v ceste). Telo: form => { ... } (application/x-www-form-urlencoded), content => $bajty
    s type => 'typ/obsahu', nebo data => $data (JSON; odpoved se pak ceka take v JSON). Neznama
    volba, neplatna hodnota volby a nepodporovana metoda konci vyjimkou - je to chyba v kodu
    (preklep ve volbe public_only nesmi ochranu potichu vypnout).

    Vychozi hodnoty jsou v conf sekci http_client: timeout (10 s), max_size (5242880 bajtu),
    max_redirect (5), agent ("PWE"), public_only (0), verify_ssl (1), ssl_ca_file ("" = systemove
    autority; relativni cesta je od adresare webu). Overeni certifikatu jde vypnout jen
    konfiguraci (verify_ssl => 0, false, off nebo no), nikdy volbou volani.

    Retezce jsou bajty UTF-8, stejne jako v celem enginu: telo, pole formulare i data pro JSON se
    posilaji tak, jak jsou (retezec znaku Perlu se prevede na UTF-8), a data z odpovedi maji
    retezce i klice v bajtech UTF-8, logicke hodnoty jako 1 a 0.

    Presmerovani (301, 302, 303, 307, 308) sleduje sluzba sama a kazdy cil overi stejne jako
    prvni adresu. Po 301, 302 a 303 pokracuje metodou GET bez tela, po 307 a 308 stejnou metodou
    i telem. Na jiny server (jine schema, jmeno nebo port) neodejde telo ani hlavicky volajiciho
    krome Accept, Accept-Language a User-Agent - prihlasovaci udaje tak nedostane server, na
    ktery volani nemirilo.

    public_only => 1 je ochrana proti SSRF: jmeno serveru se prelozi na adresy a volani se odmitne
    (error denied, zadne spojeni), kdyz je kterakoli z nich neverejna - loopback, privatni site
    (10/8, 172.16/12, 192.168/16), link-local (169.254/16 vcetne adresy metadat cloudu, fe80::/10),
    100.64/10, 0/8, multicast, fc00::/7, vyhrazene a dokumentacni rozsahy, IPv4 vlozena v IPv6 -
    nebo kdyz je to jmeno localhost. Spojeni se pak navaze primo na overenou adresu (jmeno se
    podruhe nepreklada, takze zmena zaznamu DNS mezi overenim a spojenim nic nezmeni). Adresu,
    kterou zadal navstevnik, volej vzdy s public_only => 1. I bez public_only plati, ze server
    s verejnou adresou nesmi volani presmerovat na jiny server s neverejnou adresou (error denied).

    timeout je rozpocet na cele volani vcetne presmerovani: hlida se pri cekani na data i pri
    cteni tela. Preklad jmena (DNS) do nej zapocitat nejde a navazani spojeni a TLS smi kazde
    trvat az zbytek rozpoctu. Po dobu volani je proces enginu obsazeny - pomale cizi API tak
    zdrzi i ostatni navstevniky. Neuspesne volani sluzba neopakuje; jen GET, HEAD, PUT a DELETE
    posle HTTP::Tiny jednou znovu, kdyz server zavre spojeni bez odpovedi (POST a PATCH nikdy).

    Log: jeden zaznam na volani - metoda, schema://server[:port]/cesta bez query stringu, kod
    odpovedi, pocet bajtu a cas ([I], pri chybe [W] s druhem chyby). Tela, hodnoty hlavicek,
    query string ani prihlasovaci udaje se do logu nepisou. Proxy z promennych prostredi se
    nepouziva.

=cut

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

# Vychozi hodnoty sekce http_client: timeout v sekundach, max_size v bajtech.
my %DEFAULT = ('timeout' => 10, 'max_size' => 5242880, 'max_redirect' => 5, 'agent' => 'PWE');

# Povolene rozsahy ciselnych voleb: [ nejmensi, nejvetsi ].
my %RANGE = ('timeout' => [0.001, 3600], 'max_size' => [1, 1099511627776], 'max_redirect' => [0, 20]);

my %METHOD = map { $_ => 1 } qw(GET HEAD POST PUT PATCH DELETE);
my %OPTION = map { $_ => 1 } qw(headers query timeout max_size max_redirect public_only json basic bearer form content type data log_path);

# Hlavicky, ktere sestavuje klient sam - volajici je nastavit nesmi.
my %RESERVED = map { $_ => 1 } qw(host content-length transfer-encoding connection);

# Hlavicky, ktere smi po presmerovani odejit i na jiny server.
my %PORTABLE = map { $_ => 1 } qw(accept accept-language user-agent);

# Nejvyssi hloubka vnoreni dat JSON (odesilanych i prijatych).
my $JSON_DEPTH = 64;

# Neverejne rozsahy IPv4: [ adresa site, maska, druh ].
my @IPV4_RANGES = map { [unpack('N', Socket::inet_aton($_->[0])), (0xFFFFFFFF << (32 - $_->[1])) & 0xFFFFFFFF, $_->[2]] } (
    ['0.0.0.0',      8,  'unspecified'],
    ['10.0.0.0',     8,  'private'],
    ['100.64.0.0',   10, 'cgnat'],
    ['127.0.0.0',    8,  'loopback'],
    ['169.254.0.0',  16, 'link_local'],
    ['172.16.0.0',   12, 'private'],
    ['192.0.0.0',    24, 'reserved'],
    ['192.0.2.0',    24, 'reserved'],
    ['192.88.99.0',  24, 'reserved'],
    ['192.168.0.0',  16, 'private'],
    ['198.18.0.0',   15, 'reserved'],
    ['198.51.100.0', 24, 'reserved'],
    ['203.0.113.0',  24, 'reserved'],
    ['224.0.0.0',    4,  'multicast'],
    ['240.0.0.0',    4,  'reserved'],
);

# Zacatky hlaseni HTTP::Tiny, ktera smi do logu (neobsahuji data z requestu ani z odpovedi).
my @SAFE_DETAIL = (
    qr/\ACould not connect to '[^'\n]*': [^\n]*/,
    qr/\ASSL connection failed for [^\n]*/,
    qr/\ASSL_ca_file '[^'\n]*' not found or not readable/,
    qr/\ACouldn't find a CA bundle/,
    qr/\ATimed out while waiting for socket to become ready for (?:reading|writing)/,
    qr/\AUnexpected end of stream/,
    qr/\ASocket closed by remote server/,
    qr/\ACould not (?:read from|write to) (?:SSL )?socket/,
    qr/\AMalformed (?:Status-Line|header line|chunk)/,
    qr/\AUnsupported HTTP protocol/,
    qr/\A(?:Line size|Header lines) exceeds/,
);

=head2 B<[Public] new($conf,$log,$validate,$dbi,$entities,$user,$web)>

    Konstruktor sluzby (vola ho loader pri startu enginu). Sluzba nema zadny hook requestu
    a objekt HTTP::Tiny zaklada az pri prvnim volani - dokud ji nikdo nezavola, nestoji nic.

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
        'clients' => {},    # objekty HTTP::Tiny podle nastaveni TLS (overeni certifikatu, soubor autorit)
        'noticed' => {},    # zpravy, ktere se do logu pisou jen jednou za proces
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

=head2 B<[Public] get($url,%volby)>

    Pozadavek GET. Vraci hash vysledku (viz DESCRIPTION).

    my $r = $HTTP->get('https://api.example.com/v1/items', query => { q => $hledany }, bearer => $token);
    return $self->fail() unless ($r->{'ok'});
    my $items = $r->{'data'}->{'items'};

=cut

sub get {
    my ($self, $url, @opt) = @_;
    return $self->request('GET', $url, @opt);
}

=head2 B<[Public] post($url,%volby)>

    Pozadavek POST. Telo urcuje volba form => { nazev => hodnota } (formular), content => $bajty
    s volbou type, nebo data => $data (JSON). Vraci hash vysledku.

=cut

sub post {
    my ($self, $url, @opt) = @_;
    return $self->request('POST', $url, @opt);
}

=head2 B<[Public] postJson($url,$data,%volby)>

    Pozadavek POST s telem $data v JSON (application/json; undef = null). Odpoved se ceka take
    v JSON: neprazdne telo odpovedi 2xx, ktere JSON neni, je chyba json. Server, ktery odpovida
    jinak nez JSON (webhook s odpovedi "ok"), volej s json => 0.

=cut

sub postJson {
    my ($self, $url, $data, @opt) = @_;
    return $self->request('POST', $url, @opt, 'data' => $data);
}

=head2 B<[Public] request($metoda,$url,%volby)>

    Pozadavek metodou GET, HEAD, POST, PUT, PATCH nebo DELETE. Vraci hash vysledku; vyjimkou
    konci jen chyba v kodu (neznama volba nebo metoda, neplatna hodnota volby, data, ktera nejdou
    prevest na JSON).

=cut

sub request {
    my ($self, $method, $url, @opt) = @_;

    die "Http: volby se predavaji jako dvojice nazev => hodnota\n" if (@opt % 2);
    my $o = $self->options($method, {@opt});

    $LOG->delay("http_request");
    my $run = { 'started' => Time::HiRes::time(), 'hops' => 0, 'from' => '', 'to' => '', 'detail' => '' };
    my $r   = $self->perform($o, $url, $run);
    $self->report($o, $r, $run);

    return $r;
}

=head2 B<[Public] addressClass($ip)>

    Zaradi adresu IPv4 nebo IPv6 (text, i v hranatych zavorkach): 'public', nebo druh neverejne
    adresy - 'loopback', 'private', 'link_local', 'cgnat', 'unique_local', 'multicast',
    'unspecified', 'reserved'; 'invalid', kdyz text adresou neni. Adresa IPv6 s vlozenou IPv4
    (::ffff:a.b.c.d, NAT64 64:ff9b::/96, 6to4 2002::/16) se radi podle vlozene adresy. Verejna je
    z IPv6 jen adresa z 2000::/3 mimo dokumentacni rozsah a Teredo.

=cut

sub addressClass {
    my ($self, $ip) = @_;

    return 'invalid' unless (defined($ip) and !ref($ip));
    $ip =~ s/\A\[(.*)\]\z/$1/s;

    if ($ip =~ /\A[0-9]{1,3}(?:\.[0-9]{1,3}){3}\z/) {
        my $packed = Socket::inet_pton(Socket::AF_INET(), $ip);
        return (defined($packed) ? $self->ipv4Class(unpack('N', $packed)) : 'invalid');
    }

    return 'invalid' unless ($ip =~ /\A[0-9A-Fa-f:.]+\z/ and index($ip, ':') >= 0);
    my $packed = Socket::inet_pton(Socket::AF_INET6(), $ip);
    return 'invalid' unless (defined($packed));

    my $hex = unpack('H32', $packed);
    return 'unspecified' if ($hex eq ('0' x 32));
    return 'loopback'    if ($hex eq ('0' x 31) . '1');
    return $self->ipv4Class(hex(substr($hex, 24, 8))) if ($hex =~ /\A(?:0{20}ffff|0064ff9b0{16})/);
    return $self->ipv4Class(hex(substr($hex, 4, 8)))  if ($hex =~ /\A2002/);

    my ($first, $second) = (hex(substr($hex, 0, 2)), hex(substr($hex, 2, 2)));
    return 'link_local'   if ($first == 0xfe and ($second & 0xc0) == 0x80);
    return 'unique_local' if (($first & 0xfe) == 0xfc);
    return 'multicast'    if ($first == 0xff);
    return 'reserved' unless (($first & 0xe0) == 0x20);
    return 'reserved' if ($hex =~ /\A2001(?:0db8|0000)/);

    return 'public';
}

=head2 B<[Private] ipv4Class($cislo)>

    Zaradi adresu IPv4 zadanou jako 32bitove cislo: 'public', nebo druh rozsahu z @IPV4_RANGES.

=cut

sub ipv4Class {
    my ($self, $number) = @_;
    foreach my $range (@IPV4_RANGES) {
        return $range->[2] if (($number & $range->[1]) == $range->[0]);
    }
    return 'public';
}

=head2 B<[Private] options($metoda,\%volby)>

    Overi metodu a volby volani a vrati je doplnene o hodnoty z konfigurace: method, timeout,
    max_size, max_redirect, public_only, json (undef = podle typu obsahu), log_path, query
    (zakodovany retezec), body (bajty nebo undef), headers ({ nazev malymi => [ Nazev, hodnota ] })
    a invalid (popis hodnoty hlavicky, ktera neprosla - volani pak skonci chybou bad_header).
    Chyba v kodu konci vyjimkou.

=cut

sub options {
    my ($self, $method, $opt) = @_;

    die "Http: metoda musi byt GET, HEAD, POST, PUT, PATCH nebo DELETE\n" unless (defined($method) and !ref($method) and $METHOD{uc($method)});
    $method = uc($method);

    my @unknown = grep { !$OPTION{$_} } sort keys %{$opt};
    die "Http: neznama volba: " . join(', ', @unknown) . "\n" if (@unknown);

    my %o = (
        'method'       => $method,
        'timeout'      => $self->setting('timeout',      $opt->{'timeout'}),
        'max_size'     => $self->setting('max_size',     $opt->{'max_size'}),
        'max_redirect' => $self->setting('max_redirect', $opt->{'max_redirect'}),
        'public_only'  => (defined($opt->{'public_only'}) ? ($opt->{'public_only'} ? 1 : 0) : $self->flag('public_only', 0)),
        'json'         => (defined($opt->{'json'}) ? ($opt->{'json'} ? 1 : 0) : undef),
        'log_path'     => ((defined($opt->{'log_path'}) and !$opt->{'log_path'}) ? 0 : 1),
        'query'        => (defined($opt->{'query'}) ? $self->formEncode($opt->{'query'}, 'query') : undef),
        'headers'      => {},
        'body'         => undef,
        'invalid'      => undef,
    );

    my $agent = $self->headerValue($CONF->getValue("http_client", "agent", $DEFAULT{'agent'}));
    $o{'headers'}->{'user-agent'} = ['User-Agent', ((defined($agent) and length($agent)) ? $agent : $DEFAULT{'agent'})];

    if (defined($opt->{'headers'})) {
        die "Http: volba headers musi byt hash { Nazev => hodnota }\n" unless (ref($opt->{'headers'}) eq 'HASH');
        foreach my $name (sort keys %{$opt->{'headers'}}) {
            die "Http: neplatny nazev hlavicky ve volbe headers\n" unless ($name =~ /\A[A-Za-z0-9!#\$%&'*+.^_`|~\-]+\z/);
            die "Http: hlavicku $name sestavuje klient sam - ve volbe headers byt nesmi\n" if ($RESERVED{lc($name)});
            my $value = $self->headerValue($opt->{'headers'}->{$name});
            $o{'invalid'} = "hlavicka $name" unless (defined($value));
            $o{'headers'}->{lc($name)} = [$name, $value];
        }
    }

    die "Http: volby basic a bearer nejdou pouzit soucasne\n" if (defined($opt->{'basic'}) and defined($opt->{'bearer'}));
    if (defined($opt->{'basic'})) {
        my $basic = $opt->{'basic'};
        die "Http: volba basic musi byt pole [ jmeno, heslo ]\n" unless (ref($basic) eq 'ARRAY' and @{$basic} == 2 and !grep { !defined($_) or ref($_) } @{$basic});
        my ($user, $password) = @{$basic};
        utf8::encode($user)     if (utf8::is_utf8($user));
        utf8::encode($password) if (utf8::is_utf8($password));
        $o{'headers'}->{'authorization'} = ['Authorization', 'Basic ' . MIME::Base64::encode_base64("$user:$password", '')];
    }
    if (defined($opt->{'bearer'})) {
        my $token = $opt->{'bearer'};
        die "Http: volba bearer musi byt retezec\n" if (ref($token));
        $o{'invalid'} = "volba bearer" unless ($token =~ /\A[\x21-\x7e]+\z/);
        $o{'headers'}->{'authorization'} = ['Authorization', "Bearer $token"];
    }

    my @body = grep { exists($opt->{$_}) and ($_ eq 'data' or defined($opt->{$_})) } qw(form content data);
    die "Http: telo urcuje jen jedna z voleb form, content a data\n" if (@body > 1);
    die "Http: telo (form, content, data) nejde poslat metodou $method\n" if (@body and ($method eq 'GET' or $method eq 'HEAD'));

    if (@body and $body[0] eq 'form') {
        $o{'body'} = $self->formEncode($opt->{'form'}, 'form');
        $o{'headers'}->{'content-type'} = ['Content-Type', 'application/x-www-form-urlencoded'];
    } elsif (@body and $body[0] eq 'content') {
        die "Http: volba content musi byt retezec bajtu\n" if (ref($opt->{'content'}));
        my $content = "$opt->{'content'}";
        utf8::encode($content) if (utf8::is_utf8($content));
        $o{'body'} = $content;
    } elsif (@body) {
        $o{'body'} = $self->encodeJson($opt->{'data'});
        $o{'headers'}->{'content-type'} = ['Content-Type', 'application/json'];
        $o{'json'} = 1 unless (defined($o{'json'}));
    }

    if (defined($opt->{'type'})) {
        die "Http: volba type musi byt neprazdny retezec\n" unless (!ref($opt->{'type'}) and length($opt->{'type'}));
        my $type = $self->headerValue($opt->{'type'});
        $o{'invalid'} = "volba type" unless (defined($type));
        $o{'headers'}->{'content-type'} = ['Content-Type', $type];
    }

    return \%o;
}

=head2 B<[Private] setting($nazev,$hodnota)>

    Vraci ciselnou volbu timeout, max_size nebo max_redirect: hodnotu z volani (neplatna konci
    vyjimkou), jinak z conf http_client (neplatna se jednou zaloguje a plati vychozi).

=cut

sub setting {
    my ($self, $name, $value) = @_;

    my ($min, $max) = @{$RANGE{$name}};
    my $pattern = (($name eq 'timeout') ? qr/\A[0-9]{1,6}(?:\.[0-9]{1,6})?\z/ : qr/\A[0-9]{1,13}\z/);
    my $valid   = sub { return ((defined($_[0]) and !ref($_[0]) and $_[0] =~ $pattern and $_[0] >= $min and $_[0] <= $max) ? 1 : 0); };

    if (defined($value)) {
        die "Http: volba $name musi byt cislo $min - $max\n" unless ($valid->($value));
        return $value + 0;
    }

    my $conf = $CONF->getValue("http_client", $name, undef);
    return $DEFAULT{$name} unless (defined($conf));
    return $conf + 0 if ($valid->($conf));

    $self->notice("conf_$name", 'error', "Http: neplatna hodnota http_client.$name (cislo $min - $max) - pouzivam vychozi $DEFAULT{$name}");
    return $DEFAULT{$name};
}

=head2 B<[Private] flag($nazev,$vychozi)>

    Vraci prepinac z conf http_client jako 1 nebo 0. Vypina ho jen 0, false, off nebo no (bez
    ohledu na velikost pismen); jakakoli jina hodnota znamena 1, protoze zapnuty stav je
    u obou prepinacu (verify_ssl, public_only) ten bezpecny.

=cut

sub flag {
    my ($self, $name, $default) = @_;

    my $value = $CONF->getValue("http_client", $name, undef);
    return $default unless (defined($value) and !ref($value));
    return (($value =~ /\A(?:0|false|off|no)\z/i) ? 0 : 1);
}

=head2 B<[Private] notice($klic,$uroven,$text)>

    Zapise zpravu do logu jen jednou za proces (chyba v konfiguraci by se jinak psala s kazdym
    volanim).

=cut

sub notice {
    my ($self, $key, $level, $text) = @_;

    return if ($self->{'noticed'}->{$key}++);
    if   ($level eq 'error') { $LOG->error($text); }
    else                     { $LOG->warning($text); }
    return;
}

=head2 B<[Private] headerValue($hodnota)>

    Vraci hodnotu hlavicky bez okrajovych mezer, nebo undef, kdyz hodnota neni retezec nebo
    obsahuje jiny znak nez tisknutelny ASCII a tabulator (konec radku, ridici znak, bajt nad 126).

=cut

sub headerValue {
    my ($self, $value) = @_;

    return undef unless (defined($value) and !ref($value));
    $value = "$value";
    $value =~ s/\A[ \t]+//;
    $value =~ s/[ \t]+\z//;
    return (($value =~ /\A[\x20-\x7e\t]*\z/) ? $value : undef);
}

=head2 B<[Private] formEncode($data,$volba)>

    Zakoduje pole formulare nebo query stringu: hash (pole v abecednim poradi) nebo pole dvojic
    (poradi zustava), hodnota muze byt pole hodnot. Vraci retezec nazev=hodnota&... s bajty
    zapsanymi jako %XX. Jiny tvar dat konci vyjimkou ($volba je nazev volby do textu chyby).

=cut

sub formEncode {
    my ($self, $data, $option) = @_;

    my @pairs;
    if (ref($data) eq 'HASH') {
        @pairs = map { ($_ => $data->{$_}) } sort keys %{$data};
    } elsif (ref($data) eq 'ARRAY' and @{$data} % 2 == 0) {
        @pairs = @{$data};
    } else {
        die "Http: volba $option musi byt hash { nazev => hodnota } nebo pole [ nazev => hodnota, ... ]\n";
    }

    my @terms;
    while (@pairs) {
        my ($name, $value) = splice(@pairs, 0, 2);
        die "Http: volba $option ma nazev pole, ktery neni retezec\n" unless (defined($name) and !ref($name));
        foreach my $item ((ref($value) eq 'ARRAY') ? @{$value} : ($value)) {
            die "Http: hodnota pole ve volbe $option musi byt retezec nebo pole retezcu\n" if (ref($item));
            push(@terms, $self->escape($name) . '=' . $self->escape($item));
        }
    }

    return join('&', @terms);
}

=head2 B<[Private] escape($text)>

    Vraci text se vsemi bajty krome A-Z a-z 0-9 - . _ ~ zapsanymi jako %XX (undef = prazdny
    retezec). Retezec znaku Perlu se nejdriv prevede na bajty UTF-8.

=cut

sub escape {
    my ($self, $text) = @_;

    return '' unless (defined($text));
    $text = "$text";
    utf8::encode($text) if (utf8::is_utf8($text));
    $text =~ s/([^A-Za-z0-9\-._~])/sprintf('%%%02X', ord($1))/ge;
    return $text;
}

=head2 B<[Private] encodeJson($data)>

    Prevede data Perlu na text JSON v bajtech UTF-8 (klice v abecednim poradi, \1 a \0 jako true
    a false, undef jako null). Data, ktera prevest nejdou (objekt, kod, vnoreni nad 64 urovni),
    konci vyjimkou.

=cut

sub encodeJson {
    my ($self, $data) = @_;

    my $json = eval {
        local $SIG{__DIE__} = 'DEFAULT';
        JSON->new->utf8(0)->canonical(1)->allow_nonref(1)->encode($self->jsonSource($data, 0));
    };
    unless (defined($json)) {
        my $error = (defined($@) ? "$@" : '');
        $error =~ s/\s+\z//;
        $error =~ s/ at \S+ line [0-9]+\.?\z//;
        die "Http: data nejdou prevest na JSON: $error\n";
    }

    # koder vraci retezec znaku, jehoz znaky jsou bajty UTF-8 ze vstupu
    utf8::downgrade($json);
    return $json;
}

=head2 B<[Private] jsonSource($data,$uroven)>

    Vraci kopii dat pro koder JSON: retezce a klice se znaky Perlu prevede na bajty UTF-8,
    ostatni hodnoty (cisla, undef, logicke hodnoty) necha byt. Vnoreni nad 64 urovni konci
    vyjimkou (i data, ktera odkazuji sama na sebe).

=cut

sub jsonSource {
    my ($self, $data, $level) = @_;

    die "data jsou vnorena hloubeji nez $JSON_DEPTH urovni\n" if ($level >= $JSON_DEPTH and (ref($data) eq 'HASH' or ref($data) eq 'ARRAY'));

    if (ref($data) eq 'HASH') {
        my %copy;
        foreach my $key (keys %{$data}) {
            my $name = $key;
            utf8::encode($name) if (utf8::is_utf8($name));
            $copy{$name} = $self->jsonSource($data->{$key}, $level + 1);
        }
        return \%copy;
    }
    return [map { $self->jsonSource($_, $level + 1) } @{$data}] if (ref($data) eq 'ARRAY');
    return $data if (ref($data) or !defined($data));

    my $copy = $data;
    utf8::encode($copy) if (utf8::is_utf8($copy));
    return $copy;
}

=head2 B<[Private] decodeJson($bajty)>

    Prevede text JSON (bajty UTF-8, i se znackou BOM) na data Perlu: retezce a klice jako bajty
    UTF-8, true a false jako 1 a 0, null jako undef. Vraci dvojici (1, $data), pro neplatny JSON
    nebo vnoreni nad 64 urovni (0, undef).

=cut

sub decodeJson {
    my ($self, $bytes) = @_;

    return (0, undef) unless (defined($bytes) and !ref($bytes));
    my $text = $bytes;
    utf8::encode($text) if (utf8::is_utf8($text));
    $text =~ s/\A\xEF\xBB\xBF//;

    my $ok = 0;
    my $data = eval {
        local $SIG{__DIE__} = 'DEFAULT';
        my $decoded = JSON->new->utf8(1)->allow_nonref(1)->max_depth($JSON_DEPTH)->decode($text);
        $ok = 1;
        $self->jsonResult($decoded);
    };
    return ($ok ? (1, $data) : (0, undef));
}

=head2 B<[Private] jsonResult($data)>

    Vraci kopii dat z dekoderu JSON, ve ktere jsou retezce a klice bajty UTF-8 a logicke hodnoty
    cisla 1 a 0. Cisla zustavaji cisly.

=cut

sub jsonResult {
    my ($self, $data) = @_;

    if (ref($data) eq 'HASH') {
        my %copy;
        foreach my $key (keys %{$data}) {
            my $name = $key;
            utf8::encode($name) if (utf8::is_utf8($name));
            $copy{$name} = $self->jsonResult($data->{$key});
        }
        return \%copy;
    }
    return [map { $self->jsonResult($_) } @{$data}] if (ref($data) eq 'ARRAY');
    return ($data ? 1 : 0) if (ref($data));

    utf8::encode($data) if (defined($data) and utf8::is_utf8($data));
    return $data;
}

=head2 B<[Private] parseUrl($url)>

    Rozlozi adresu http/https a vrati popis cile (viz target), nebo (undef, $duvod): 'empty',
    'chars' (mezera nebo ridici znak), 'scheme', 'userinfo' (jmeno a heslo v adrese), 'host',
    'port'. Cast za # zahodi, bajty nad 127 v ceste zapise jako %XX. Adresu pro HTTP::Tiny sklada
    sluzba z overenych casti znovu, takze oba ctou jmeno serveru stejne.

=cut

sub parseUrl {
    my ($self, $url) = @_;

    return (undef, 'empty') unless (defined($url) and !ref($url) and length($url));
    $url = "$url";
    utf8::encode($url) if (utf8::is_utf8($url));
    return (undef, 'chars')  if ($url =~ /[\x00-\x20\x7f]/);
    return (undef, 'scheme') unless ($url =~ m{\A(https?)://([^/?#]*)([^#]*)}i);

    my ($scheme, $authority, $rest) = (lc($1), $2, $3);
    return (undef, 'userinfo') if (index($authority, '@') >= 0);
    return (undef, 'host') unless ($authority =~ /\A(\[[0-9A-Fa-f:.]+\]|[A-Za-z0-9_](?:[A-Za-z0-9._\-]*[A-Za-z0-9_])?\.?)(?::([0-9]{1,5}))?\z/);

    my ($host, $port) = (lc($1), $2);
    $host =~ s/\.\z//;
    return (undef, 'host') if (index($host, '..') >= 0);
    return (undef, 'host') if ($host =~ /\A\[(.*)\]\z/ and !defined(Socket::inet_pton(Socket::AF_INET6(), $1)));

    $port = (($scheme eq 'https') ? 443 : 80) unless (defined($port));
    $port += 0;
    return (undef, 'port') unless ($port >= 1 and $port <= 65535);

    $rest = "/$rest" unless ($rest =~ m{\A/});
    $rest =~ s/([\x80-\xff])/sprintf('%%%02X', ord($1))/ge;
    my ($path, $query) = split(/\?/, $rest, 2);

    return $self->target($scheme, $host, $port, $path, $query);
}

=head2 B<[Private] target($schema,$server,$port,$cesta,$query)>

    Vraci popis cile: scheme, host (malymi pismeny, IPv6 v hranatych zavorkach), port, hostport
    (port jen kdyz neni vychozi), path, query (undef = zadny), origin (schema://server:port - podle
    nej se pozna jiny server) a url (cela adresa).

=cut

sub target {
    my ($self, $scheme, $host, $port, $path, $query) = @_;

    my $hostport = (($port == (($scheme eq 'https') ? 443 : 80)) ? $host : "$host:$port");
    return {
        'scheme'   => $scheme,
        'host'     => $host,
        'port'     => $port,
        'hostport' => $hostport,
        'path'     => $path,
        'query'    => $query,
        'origin'   => "$scheme://$host:$port",
        'url'      => "$scheme://$hostport$path" . (defined($query) ? "?$query" : ''),
    };
}

=head2 B<[Private] absoluteUrl($cil,$location)>

    Vraci adresu z hlavicky Location vztazenou k cili $cil, ktery presmerovani poslal: uplnou
    adresu necha byt, //server/cesta doplni schematem, /cesta serverem a relativni cestu slozi
    s cestou cile (vcetne . a ..). Vysledek jeste neni overeny - overuje ho parseUrl.

=cut

sub absoluteUrl {
    my ($self, $base, $location) = @_;

    $location =~ s/\A[ \t]+//;
    $location =~ s/[ \t]+\z//;
    $location =~ s/#.*\z//s;

    return $location                     if ($location =~ m{\A[A-Za-z][A-Za-z0-9+.\-]*:});
    return "$base->{'scheme'}:$location" if ($location =~ m{\A//});

    my $root = "$base->{'scheme'}://$base->{'hostport'}";
    return $root . $location if ($location =~ m{\A/});
    return $root . $base->{'path'} . (defined($base->{'query'}) ? "?$base->{'query'}" : '') if ($location eq '');
    return $root . $base->{'path'} . $location if ($location =~ /\A\?/);

    (my $directory = $base->{'path'}) =~ s{[^/]*\z}{};
    my ($path, $query) = split(/\?/, $directory . $location, 2);

    my @segments = split(m{/}, $path, -1);
    shift(@segments);
    my @out;
    foreach my $i (0 .. $#segments) {
        if ($segments[$i] eq '.' or $segments[$i] eq '..') {
            pop(@out) if ($segments[$i] eq '..');
            push(@out, '') if ($i == $#segments);    # cesta koncici . nebo .. je adresar
        } else {
            push(@out, $segments[$i]);
        }
    }

    return $root . '/' . join('/', @out) . (defined($query) ? "?$query" : '');
}

=head2 B<[Private] logUrl($cil,$volby)>

    Vraci adresu cile pro log: schema://server[:port]/cesta bez query stringu (cesta nejvys 200
    znaku), s volbou log_path => 0 jen schema://server[:port]/...

=cut

sub logUrl {
    my ($self, $target, $o) = @_;

    my $path = $target->{'path'};
    $path = '/...' unless ($o->{'log_path'});
    $path = substr($path, 0, 200) . '...' if (length($path) > 200);
    return "$target->{'scheme'}://$target->{'hostport'}$path";
}

=head2 B<[Private] resolve($server)>

    Prelozi jmeno serveru na adresy (getaddrinfo se stejnym nastavenim, jake pouziva spojeni)
    a vrati je jako texty v poradi od resolveru; prazdny seznam, kdyz jmeno prelozit nejde.

=cut

sub resolve {
    my ($self, $host) = @_;

    my ($error, @found) = Socket::getaddrinfo($host, undef, { 'socktype' => Socket::SOCK_STREAM(), 'flags' => Socket::AI_ADDRCONFIG() });
    return () if ($error);

    my (@addresses, %seen);
    foreach my $item (@found) {
        my $ip;
        if ($item->{'family'} == Socket::AF_INET()) {
            $ip = Socket::inet_ntop(Socket::AF_INET(), (Socket::unpack_sockaddr_in($item->{'addr'}))[1]);
        } elsif ($item->{'family'} == Socket::AF_INET6()) {
            $ip = Socket::inet_ntop(Socket::AF_INET6(), (Socket::unpack_sockaddr_in6($item->{'addr'}))[1]);
        }
        push(@addresses, $ip) if (defined($ip) and !$seen{$ip}++);
    }
    return @addresses;
}

=head2 B<[Private] publicAddresses($server)>

    Kontrola public_only pro jeden cil. Vraci ('public', @adresy), kdyz jsou vsechny adresy
    serveru verejne (na ne se pak spojeni navaze), jinak jen duvod odmitnuti: 'localhost', druh
    prvni neverejne adresy (viz addressClass), nebo 'unresolved' (jmeno nejde prelozit).

=cut

sub publicAddresses {
    my ($self, $host) = @_;

    return ('localhost') if ($host =~ /(?:\A|\.)localhost\z/);

    my @addresses;
    if ($host =~ /\A\[(.*)\]\z/) {
        @addresses = ($1);
    } elsif ($host =~ /\A[0-9]{1,3}(?:\.[0-9]{1,3}){3}\z/ and defined(Socket::inet_pton(Socket::AF_INET(), $host))) {
        @addresses = ($host);
    } else {
        @addresses = $self->resolve($host);
        return ('unresolved') unless (@addresses);
    }

    foreach my $address (@addresses) {
        my $class = $self->addressClass($address);
        return ($class) if ($class ne 'public');
    }
    return ('public', @addresses);
}

=head2 B<[Private] client()>

    Vraci objekt HTTP::Tiny pro aktualni nastaveni TLS (conf http_client.verify_ssl
    a ssl_ca_file); zaklada ho pri prvnim volani a pak pouziva znovu vcetne otevreneho spojeni.
    Kazde nastaveni TLS ma vlastni objekt, takze spojeni navazane bez overeni certifikatu
    neposlouzi volani, ktere overeni chce. Presmerovani a proxy z prostredi jsou v nem vypnute.

=cut

sub client {
    my $self = shift;

    my $verify = $self->flag('verify_ssl', 1);
    my $ca     = $CONF->getValue("http_client", "ssl_ca_file", '');
    $ca = '' unless (defined($ca) and !ref($ca));
    $ca = $CONF->getHome() . $ca if (length($ca) and $ca !~ m{\A/});

    my $key = "$verify|$ca";
    return $self->{'clients'}->{$key} if ($self->{'clients'}->{$key});

    $self->notice('verify_ssl', 'warning', "Http: overovani certifikatu serveru je vypnute (http_client.verify_ssl) - spojeni HTTPS neni chranene proti podvrzeni serveru") unless ($verify);

    my $deadline;
    my $http = Services::Http::Http::Client->new(
        'verify_SSL'   => $verify,
        'max_redirect' => 0,
        'agent'        => $DEFAULT{'agent'},
        'proxy'        => undef,
        'http_proxy'   => undef,
        'https_proxy'  => undef,
        (length($ca) ? ('SSL_options' => { 'SSL_ca_file' => $ca }) : ()),
    );
    $http->{'pwe_deadline'} = \$deadline;

    $self->{'clients'}->{$key} = $http;
    return $http;
}

=head2 B<[Private] perform($volby,$url,$beh)>

    Provede volani vcetne presmerovani a vrati hash vysledku. Do $beh zapisuje udaje pro log:
    from a to (adresa prvniho a posledniho cile), hops (pocet presmerovani) a detail (upresneni
    chyby).

=cut

sub perform {
    my ($self, $o, $url, $run) = @_;

    my ($target, $why) = $self->parseUrl($url);
    unless ($target) {
        $run->{'detail'} = $why;
        return $self->result('error' => 'bad_url', 'url' => ((defined($url) and !ref($url)) ? "$url" : ''));
    }
    if (defined($o->{'query'}) and length($o->{'query'})) {
        my $query = ((defined($target->{'query'}) and length($target->{'query'})) ? "$target->{'query'}&$o->{'query'}" : $o->{'query'});
        $target = $self->target(@{$target}{qw(scheme host port path)}, $query);
    }
    $run->{'from'} = $self->logUrl($target, $o);

    if (defined($o->{'invalid'})) {
        $run->{'detail'} = $o->{'invalid'};
        return $self->result('error' => 'bad_header', 'url' => $target->{'url'});
    }

    my @peers;
    if ($o->{'public_only'}) {
        my ($class, @addresses) = $self->publicAddresses($target->{'host'});
        if ($class ne 'public') {
            $run->{'detail'} = $class;
            return $self->result('error' => (($class eq 'unresolved') ? 'connect' : 'denied'), 'url' => $target->{'url'});
        }
        @peers = @addresses;
    }

    my $deadline = $run->{'started'} + $o->{'timeout'};
    my $http     = $self->client();
    my $method   = $o->{'method'};
    my $body     = $o->{'body'};
    my %headers  = %{$o->{'headers'}};
    my $res;

    while (1) {
        $res = $self->exchange($http, $method, $target, \%headers, $body, $o->{'max_size'}, $deadline, \@peers);
        if (defined($res->{'error'})) {
            $run->{'detail'} = $res->{'detail'};
            return $self->result('status' => $res->{'status'}, 'reason' => $res->{'reason'}, 'headers' => $res->{'headers'}, 'error' => $res->{'error'}, 'url' => $target->{'url'});
        }

        my $location = (($res->{'status'} =~ /\A30[12378]\z/) ? $res->{'headers'}->{'location'} : undef);
        $location = $location->[0] if (ref($location) eq 'ARRAY');
        last unless (defined($location) and !ref($location) and length($location));

        # chyba pri presmerovani: vysledek nese odpoved, ktera presmerovani poslala
        my %at = ('status' => $res->{'status'}, 'reason' => $res->{'reason'}, 'headers' => $res->{'headers'}, 'url' => $target->{'url'});
        if ($run->{'hops'} >= $o->{'max_redirect'}) {
            $run->{'detail'} = "limit $o->{'max_redirect'}";
            return $self->result(%at, 'error' => 'redirects');
        }

        my ($next, $reason) = $self->parseUrl($self->absoluteUrl($target, $location));
        unless ($next) {
            $run->{'detail'} = "cil presmerovani: $reason";
            return $self->result(%at, 'error' => 'bad_url');
        }
        if ($target->{'scheme'} eq 'https' and $next->{'scheme'} eq 'http') {
            $run->{'detail'} = "presmerovani z https na http";
            return $self->result(%at, 'error' => 'denied');
        }
        # Server z verejne site nesmi volani presmerovat do neverejne: cil na jinem serveru se pak overuje
        # jako s public_only, i kdyz ho volani nema.
        my $guard = $o->{'public_only'};
        if (!$guard and $next->{'origin'} ne $target->{'origin'}) {
            $guard = ((($self->publicAddresses($target->{'host'}))[0] eq 'public') ? 1 : 0);
        }
        if ($guard) {
            my ($class, @addresses) = $self->publicAddresses($next->{'host'});
            if ($class ne 'public') {
                $run->{'detail'} = "cil presmerovani: $class";
                return $self->result(%at, 'error' => (($class eq 'unresolved') ? 'connect' : 'denied'));
            }
            @peers = @addresses;
        }

        if ($next->{'origin'} ne $target->{'origin'}) {
            delete(@headers{ grep { !$PORTABLE{$_} } keys %headers });
            $body = undef;
        }
        if ($res->{'status'} =~ /\A30[123]\z/ and $method ne 'HEAD') {
            $method = 'GET';
            $body   = undef;
        }
        delete($headers{'content-type'}) unless (defined($body));

        $run->{'hops'}++;
        $run->{'to'} = $self->logUrl($next, $o);
        $LOG->debug("Http: presmerovani $res->{'status'} -> $method $run->{'to'}");
        $target = $next;
    }

    my $r = $self->result('status' => $res->{'status'}, 'reason' => $res->{'reason'}, 'headers' => $res->{'headers'}, 'content' => $res->{'content'}, 'url' => $target->{'url'});
    my $success = ($r->{'status'} >= 200 and $r->{'status'} <= 299);
    $r->{'error'} = 'http' unless ($success);

    my $type = $r->{'headers'}->{'content-type'};
    $type = $type->[0] if (ref($type) eq 'ARRAY');
    my $decode = (defined($o->{'json'}) ? $o->{'json'} : ((defined($type) and $type =~ m{\A\s*application/(?:[A-Za-z0-9!#\$&^_.+\-]+\+)?json\s*(?:;|\z)}i) ? 1 : 0));
    if ($decode and $r->{'content'} =~ /\S/) {
        my ($ok, $data) = $self->decodeJson($r->{'content'});
        if ($ok) {
            $r->{'data'} = $data;
        } elsif ($success) {
            $r->{'error'} = 'json';
        }
    }

    $r->{'ok'} = 1 unless (defined($r->{'error'}));
    return $r;
}

=head2 B<[Private] exchange($http,$metoda,$cil,\%hlavicky,$telo,$max,$deadline,\@adresy)>

    Posle jeden pozadavek a precte odpoved (bez sledovani presmerovani). Vraci { status, reason,
    headers, content }, pri chybe { error => druh, detail => text do logu, status, reason, headers }.
    Telo odpovedi 2xx cte po castech a skonci, jakmile prekroci $max bajtu nebo cas $deadline;
    u ostatnich odpovedi hlida velikost HTTP::Tiny (max_size). S neprazdnym seznamem @adresy se
    spojeni navazuje primo na ne (prvni, ktera prijme spojeni) - jmeno serveru se nepreklada.

=cut

sub exchange {
    my ($self, $http, $method, $target, $headers, $body, $max, $deadline, $peers) = @_;

    my @try = (@{$peers} ? @{$peers} : (undef));
    my %none = ('status' => 0, 'reason' => '', 'headers' => {});

    while (@try) {
        my $peer = shift(@try);
        my $left = $deadline - Time::HiRes::time();
        return { %none, 'error' => 'timeout', 'detail' => '' } if ($left <= 0);

        my ($seen, $content) = (undef, '');
        my %args = (
            'headers'       => { map { $_->[0] => $_->[1] } values %{$headers} },
            'data_callback' => sub {
                my ($data, $response) = @_;

                # jina odpoved = HTTP::Tiny pozadavek po preruseni spojeni zopakoval
                unless (defined($seen) and $seen == $response) {
                    ($seen, $content) = ($response, '');
                    my $length = $response->{'headers'}->{'content-length'};
                    die "PWE_HTTP too_large\n" if (defined($length) and !ref($length) and $length =~ /\A[0-9]+\z/ and $length > $max);
                }
                $content .= $data;
                die "PWE_HTTP too_large\n" if (length($content) > $max);
                die "PWE_HTTP timeout\n"   if (Time::HiRes::time() > $deadline);
                return;
            },
        );
        $args{'content'} = $body if (defined($body) and length($body));
        $args{'peer'}    = $peer if (defined($peer));

        my $res = eval {
            local $SIG{__DIE__} = 'DEFAULT';
            $http->timeout($left);
            $http->max_size($max);
            ${$http->{'pwe_deadline'}} = $deadline;
            $http->request($method, $target->{'url'}, \%args);
        };
        ${$http->{'pwe_deadline'}} = undef;
        $res = { 'content' => '' } unless (ref($res) eq 'HASH');

        # skutecna odpoved serveru ma klic protocol, hlaseni HTTP::Tiny o chybe ho nema
        if (exists($res->{'protocol'})) {
            my $status = $res->{'status'} + 0;
            return {
                'status'  => $status,
                'reason'  => (defined($res->{'reason'}) ? $res->{'reason'} : ''),
                'headers' => ((ref($res->{'headers'}) eq 'HASH') ? $res->{'headers'} : {}),
                'content' => (($status >= 200 and $status <= 299) ? $content : (defined($res->{'content'}) ? $res->{'content'} : '')),
            };
        }

        my $text = ((defined($res->{'content'}) and !ref($res->{'content'})) ? $res->{'content'} : '');
        next if (@try and $text =~ /\ACould not connect to /);

        my $error = 'connect';
        if ($text =~ /\A(?:PWE_HTTP too_large|Size of response body exceeds)/) {
            $error = 'too_large';
        } elsif ($text =~ /\A(?:PWE_HTTP timeout|Timed out while waiting)/ or Time::HiRes::time() >= $deadline) {
            $error = 'timeout';
        } elsif ($text =~ /\ASSL connection failed/ or $text =~ /SSL_ca_file|CA bundle|must be installed for https support/) {
            $error = 'tls';
        }

        my $detail;
        foreach my $safe (@SAFE_DETAIL) {
            next unless ($text =~ /($safe)/);
            $detail = $1;
            last;
        }
        $detail = "limit $max B" if ($error eq 'too_large');

        my %got = (($error eq 'too_large' and $seen) ? ('status' => $seen->{'status'} + 0, 'reason' => (defined($seen->{'reason'}) ? $seen->{'reason'} : ''), 'headers' => ($seen->{'headers'} || {})) : %none);
        return { %got, 'error' => $error, 'detail' => (defined($detail) ? substr($detail, 0, 200) : '') };
    }

    return { %none, 'error' => 'connect', 'detail' => '' };
}

=head2 B<[Private] result(%hodnoty)>

    Vraci hash vysledku volani s vychozimi hodnotami (neuspech bez odpovedi) prepsanymi
    hodnotami z argumentu.

=cut

sub result {
    my ($self, %set) = @_;
    return { 'ok' => 0, 'status' => 0, 'reason' => '', 'headers' => {}, 'content' => '', 'data' => undef, 'url' => '', 'error' => undef, %set };
}

=head2 B<[Private] report($volby,$vysledek,$beh)>

    Zapise volani do logu: uspech jako [I], neuspech jako [W] s druhem chyby, a ukonci mereni casu
    ($LOG->delay). Z adresy jde do logu jen to, co vraci logUrl.

=cut

sub report {
    my ($self, $o, $r, $run) = @_;

    my $where = (length($run->{'from'}) ? $run->{'from'} : '(neplatna adresa)');
    my $text  = "$o->{'method'} $where status:$r->{'status'} bytes:" . length($r->{'content'});
    $text .= " redirects:$run->{'hops'} -> $run->{'to'}" if ($run->{'hops'});

    $LOG->delay("http_request", $text);

    my $time = sprintf('%.3f', Time::HiRes::time() - $run->{'started'});
    if ($r->{'ok'}) {
        $LOG->info("Http: $text time:${time}s");
    } else {
        $LOG->warning("Http: $text time:${time}s error:$r->{'error'}" . (length($run->{'detail'}) ? " ($run->{'detail'})" : ''));
    }
    return;
}

package Services::Http::Http::Client;

use strict;

our @ISA = ('HTTP::Tiny');

=head2 B<[Private] Services::Http::Http::Client::_open_handle(@argumenty)>

    Potomek HTTP::Tiny: nove spojeni preda tride Services::Http::Http::Handle, ktera hlida
    celkovy cas volani. Cas konce je ve skalaru, na ktery ukazuje $self->{'pwe_deadline'}.

=cut

sub _open_handle {
    my ($self, @args) = @_;

    my $handle = $self->SUPER::_open_handle(@args);
    if (ref($handle) eq 'HTTP::Tiny::Handle') {
        bless($handle, 'Services::Http::Http::Handle');
        $handle->{'pwe_deadline'} = $self->{'pwe_deadline'};
    }
    return $handle;
}

package Services::Http::Http::Handle;

use strict;

our @ISA = ('HTTP::Tiny::Handle');

=head2 B<[Private] Services::Http::Http::Handle::_do_timeout($druh,$timeout)>

    Cekani na socket zkrati na cas zbyvajici do konce volani a po nem hlasi vyprseni. HTTP::Tiny
    sam meri kazde cekani zvlast, takze server posilajici data po bajtech by drzel proces enginu
    libovolne dlouho.

=cut

sub _do_timeout {
    my ($self, $type, $timeout) = @_;

    my $deadline = ($self->{'pwe_deadline'} ? ${$self->{'pwe_deadline'}} : undef);
    if (defined($deadline)) {
        my $left = $deadline - Time::HiRes::time();
        return 0 if ($left <= 0);
        $timeout = $self->{'timeout'} unless (defined($timeout) and $timeout >= 0);
        $timeout = $left if ($timeout > $left);
    }
    return $self->SUPER::_do_timeout($type, $timeout);
}

1;
