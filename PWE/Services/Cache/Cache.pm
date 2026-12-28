package Services::Cache::Cache;

=head1 NAME

Services::Cache::Cache - cache dat spolecna pro procesy jednoho kontejneru (pamet procesu a soubory)

=cut

use strict;
use Fcntl qw(:DEFAULT :mode);
use Errno qw(ENOENT EEXIST EINTR);
use Digest::SHA qw(sha256_hex);
use File::Path qw(make_path);
use Scalar::Util ();
use Storable     ();
use Time::HiRes  ();

=head1 DESCRIPTION

    Sluzba drzi vysledek drahe operace (dotaz do databaze, sestavene menu, odpoved ciziho API)
    pod klicem po omezenou dobu:

    my $menu = $CACHE->fetch("menu:$lang", 300, sub { return $self->loadMenu($lang); });
    $CACHE->clear("menu:");      # po zmene dat: vsechny klice s timto zacatkem

    Klic je libovolny retezec bajtu dlouhy 1 - 512 bajtu; zacatek pred dvojteckou ("menu:")
    slouzi k hromadnemu mazani a je to jedine, co se z klice pise do logu. Hodnota je skalar,
    pole nebo hash, i vnorene. Hodnota s odkazem na funkci, globem, objektem, odkazem na skalar,
    svazanou promennou (tie) nebo cyklem se neulozi (set vraci 0, v logu je varovani). undef se
    ulozit neda - znamena "v cache neni".

    Sluzba vraci a uklada kopie: zmena vracene struktury ani zmena puvodni struktury po set
    hodnotu v cache nezmeni. Kazde cteni proto hodnotu znovu sestavi (Storable::thaw) a jeho
    cena roste s velikosti hodnoty - velkou strukturu ctenou v requestu mnohokrat si drz
    v promenne.

    Vrstvy (conf cache.storage):

    file   - hodnota je v souboru v adresari cache.dir (vychozi ramdisk/cache/), spolecnem pro
             vsechny procesy enginu JEDNOHO kontejneru; kazdy proces si navic drzi v pameti to,
             co uz precetl. Plati soubor: cteni pokazde overi (stat), ze se soubor od nacteni
             nezmenil, takze hodnotu, kterou jiny proces prepsal nebo smazal, pamet nevrati.
    memory - jen pamet procesu: kazdy proces ma vlastni cache, delete a clear plati jen v nem.

    Ve vice kontejnerech (podech) ma kazdy vlastni cache; zmena dat se do ostatnich dostane az
    vyprsenim polozky. Kdyz zapis do souboru selze (adresar nejde zalozit, plny disk), je v logu
    jedna chyba a sluzba do obnoveni drzi nove polozky jen v pameti procesu, kazdou nejdele
    minutu (pak zapis zkusi znovu); zadna metoda kvuli ulozisti neskonci vyjimkou.

    Soubor <adresar>/<prvni dva znaky otisku>/<otisk SHA-256 klice>.cache se zapisuje do
    docasneho souboru a prejmenuje (ctenar nikdy nevidi rozepsany soubor). Obsah: radek
    "PWEC1 <cas vyprseni> <delka klice> <delka hodnoty>", klic a hodnota (Storable).

    Limity (conf cache.*): ttl (vychozi platnost v sekundach, 300; nejvys 30 dni), max_bytes
    (nejvetsi serializovana hodnota, 1048576), max_items (polozek v pameti procesu, 1000 - nad
    limit se zahodi nejdele nepouzite), max_files (souboru, 10000 - plne uloziste nove klice
    neuklada; pocet je odhad procesu, kratce ho jde prekrocit), cleanup_every (kazde N-te
    ulozeni procesu smaze vyprsele soubory, 200; 0 = nikdy).

    Co do cache nepatri: data jednoho uzivatele pod klicem spolecnym pro vsechny (klic musi
    obsahovat vse, na cem hodnota zavisi - jazyk, id uzivatele, prava).

=cut

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

# Cas pro vyprseni polozek v sekundach od 1970; undef = hodiny systemu. Nastavuji ho jen testy.
our $NOW;

# Nejdelsi platnost polozky v sekundach (30 dni) a nejdelsi klic v bajtech.
my $MAX_TTL = 2592000;
my $MAX_KEY = 512;

# Souboru zmenenemu pred mene nez tolika sekundami se podle otisku (stat) neveri a cte se znovu:
# dalsi zapis ve stejnem okamziku muze dostat stejny inode, cas zmeny i velikost.
my $RACY = 2;

# Zacatek hlavicky souboru cache: znacka a verze tvaru souboru.
my $MAGIC = 'PWEC1';

=head2 B<[Public] new($conf,$log,$validate,$dbi,$entities,$user,$web)>

    Konstruktor sluzby (vola ho loader pri startu enginu). Sluzba nema zadny hook requestu a na
    disk saha az pri prvnim volani - dokud ji nikdo nezavola, nestoji nic.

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
        'mem'      => {},       # pamet procesu: klic => { blob, expire, used, sig + safe | until }
        'tick'     => 0,        # citac pouziti polozek v pameti (nejmensi = nejdele nepouzita)
        'sets'     => 0,        # pocet ulozeni timto procesem (kazde N-te uklizi vyprsele)
        'seq'      => 0,        # poradove cislo v nazvu docasneho souboru
        'files'    => undef,    # odhad poctu souboru cache (undef = jeste nespocitano)
        'scanned'  => 0,        # cas posledniho pruchodu vsemi soubory
        'full'     => 0,        # 1 = na plne uloziste uz log upozornil
        'broken'   => 0,        # 1 = zapis do souboru selhal, nove polozky jsou jen v pameti
        'retry_at' => 0,        # cas, kdy se zapis do souboru zkusi znovu
        'noticed'  => {},       # cas posledniho varovani podle druhu (aby se log nezahltil)
        'stat'     => { 'mem' => 0, 'file' => 0, 'miss' => 0 },    # pocty cteni: z pameti, ze souboru, nenalezeno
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

=head2 B<[Public] fetch($klic,$ttl,$funkce)>

    Vrati hodnotu klice z cache; kdyz v ni neni, zavola $funkce (ve skalarnim kontextu), jeji
    vysledek ulozi na $ttl sekund (viz set) a vrati ho. Vraci-li funkce undef, nic se neulozi
    a fetch vraci undef. Vyjimka z funkce projde k volajicimu a nic se neulozi.

    Funkci nechrani zadny zamek: kdyz hodnota chybi, mohou ji soucasne pocitat dva procesy
    (plati posledni zapis). Hodnota spocitana pred soubeznym delete nebo clear se muze ulozit
    az po nem a zustat do vyprseni - invalidaci volej az po commit zmeny.

    $funkce, ktera neni odkaz na funkci, konci vyjimkou (chyba v kodu).

=cut

sub fetch {
    my ($self, $key, $ttl, $code) = @_;

    die "Cache: fetch() potrebuje jako treti argument odkaz na funkci\n" unless (ref($code) eq 'CODE');

    my $value = $self->get($key);
    return $value if (defined($value));

    $value = $code->();
    $self->set($key, $value, $ttl) if (defined($value));
    return $value;
}

=head2 B<[Public] set($klic,$hodnota,$ttl)>

    Ulozi hodnotu na $ttl sekund; bez $ttl (undef, 0) plati conf cache.ttl (vychozi 300),
    nejvys 30 dni. Vraci 1 = ulozeno, 0 = neulozeno: neplatny klic, hodnota, kterou ulozit
    nejde (viz DESCRIPTION), hodnota vetsi nez cache.max_bytes, plne uloziste. Hodnota undef
    klic smaze (vraci 0).

    Po neuspesnem ulozeni v cache nezustane ani predchozi hodnota klice - cache nikdy nevrati
    nic starsiho nez posledni set.

=cut

sub set {
    my ($self, $key, $value, $ttl) = @_;

    my $k = $self->keyBytes($key);
    return 0 unless (defined($k));

    unless (defined($value)) {
        $self->remove($k);
        return 0;
    }

    my $bad = $self->unstorable($value, {});
    return $self->refuse($k, 'value', "obsahuje $bad (ulozit jde jen skalar, pole a hash)") if (length($bad));

    my $blob = eval { local $SIG{__DIE__} = 'DEFAULT'; Storable::nfreeze(\$value) };
    return $self->refuse($k, 'value', "nejde serializovat") unless (defined($blob));

    my $max = $self->confInt('max_bytes', 1048576, 1);
    return $self->refuse($k, 'bytes', "ma " . length($blob) . " bajtu, limit cache.max_bytes je $max") if (length($blob) > $max);

    my $now    = $self->now();
    my $expire = int($now) + $self->ttl($ttl);
    my $every  = $self->confInt('cleanup_every', 200, 0);
    my $sweep  = (($every and (++$self->{'sets'} % $every) == 0) ? 1 : 0);

    if ($self->storage() eq 'file') {
        my $done = $self->fileWrite($k, $blob, $expire, $now);
        if (defined($done)) {
            # pamet si soubor nacte az pri cteni, i s jeho otiskem
            if   ($done) { delete($self->{'mem'}->{$k}); }
            else         { $self->remove($k); }
            $self->sweep($now) if ($sweep);
            return $done;
        }
        # zapis selhal: stary soubor by jine procesy vracely dal, polozka v pameti plati
        # jen do dalsiho pokusu o zapis
        $self->remove($k);
        $self->memPut($k, { 'blob' => $blob, 'expire' => $expire, 'until' => $self->{'retry_at'} });
    } else {
        $self->memPut($k, { 'blob' => $blob, 'expire' => $expire });
    }

    $self->sweep($now) if ($sweep);
    return 1;
}

=head2 B<[Public] get($klic)>

    Vrati kopii hodnoty klice, nebo undef: klic v cache neni, vyprsel, nebo je neplatny.

=cut

sub get {
    my ($self, $key) = @_;

    my $k = $self->keyBytes($key);
    return undef unless (defined($k));

    my $entry = $self->lookup($k, $self->now());
    my $ref   = ($entry ? eval { local $SIG{__DIE__} = 'DEFAULT'; Storable::thaw($entry->{'blob'}, 0) } : undef);

    unless (ref($ref) eq 'SCALAR' or ref($ref) eq 'REF') {
        $self->remove($k) if ($entry);    # hodnota nejde sestavit (poskozeny soubor)
        $self->{'stat'}->{'miss'}++;
        return undef;
    }
    return ${$ref};
}

=head2 B<[Public] delete($klic)>

    Smaze klic z cache (v ulozisti file pro vsechny procesy kontejneru). Vraci 1, pro neplatny
    klic 0.

=cut

sub delete {
    my ($self, $key) = @_;

    my $k = $self->keyBytes($key);
    return 0 unless (defined($k));

    $self->remove($k);
    return 1;
}

=head2 B<[Public] clear($prefix)>

    Smaze vsechny klice, ktere zacinaji na $prefix; bez prefixu (undef, '') smaze vse. Vraci
    pocet smazanych polozek. V ulozisti file prochazi vsechny soubory cache a cte jejich
    hlavicky - je to operace pro zmenu dat, ne pro kazdy request.

=cut

sub clear {
    my ($self, $prefix) = @_;

    if (ref($prefix)) {
        $self->notice('key', 'warning', "Cache: clear() dostalo odkaz misto prefixu - mazu vse");
        $prefix = '';
    }
    $prefix = '' unless (defined($prefix));
    $prefix = "$prefix";
    utf8::encode($prefix) if (utf8::is_utf8($prefix));

    return $self->sweep($self->now(), 1, $prefix);
}

=head2 B<[Private] now()>

    Vraci cas pro vyprseni polozek: promennou $NOW (testy), jinak hodiny systemu.

=cut

sub now {
    return (defined($NOW) ? $NOW : time());
}

=head2 B<[Private] storage()>

    Vraci uloziste z conf cache.storage: 'file' (vychozi) nebo 'memory'. Neznama hodnota se
    zaloguje a pouzije se 'file'.

=cut

sub storage {
    my $self = shift;

    my $storage = $CONF->getValue("cache", "storage", "file");
    return 'memory' if (!ref($storage) and $storage eq 'memory');
    return 'file'   if (!ref($storage) and ($storage eq 'file' or $storage eq ''));

    $self->notice('storage', 'error', "Cache: nezname uloziste cache.storage - pouzivam file");
    return 'file';
}

=head2 B<[Private] confInt($klic,$vychozi,$min)>

    Vraci cele cislo z conf cache.$klic; chybejici nebo neplatnou hodnotu (ne cislo, mensi nez
    $min) nahradi $vychozi.

=cut

sub confInt {
    my ($self, $name, $default, $min) = @_;

    my $value = $CONF->getValue("cache", $name, undef);
    return $default unless (defined($value) and !ref($value) and $value =~ /\A[0-9]{1,12}\z/ and $value >= $min);
    return $value + 0;
}

=head2 B<[Private] ttl($ttl)>

    Vraci platnost polozky v sekundach: $ttl, bez nej (undef, 0, '') conf cache.ttl (vychozi
    300); nejvys 30 dni. Neplatne $ttl se zaloguje a pouzije se cache.ttl.

=cut

sub ttl {
    my ($self, $ttl) = @_;

    unless (defined($ttl) and !ref($ttl) and $ttl =~ /\A[0-9]{1,12}\z/ and $ttl > 0) {
        $self->notice('ttl', 'warning', "Cache: neplatne ttl (ma to byt pocet sekund) - pouzivam cache.ttl") if (defined($ttl) and (ref($ttl) or $ttl !~ /\A0*\z/));
        $ttl = $self->confInt('ttl', 300, 1);
    }
    return (($ttl > $MAX_TTL) ? $MAX_TTL : $ttl + 0);
}

=head2 B<[Private] keyBytes($klic)>

    Overi klic (definovany, neprazdny, neni odkaz, nejvys 512 bajtu) a vrati ho jako retezec
    bajtu - retezec znaku prevede do UTF-8, takze je to stejny klic jako jeho bajty. Neplatny
    klic zaloguje a vraci undef.

=cut

sub keyBytes {
    my ($self, $key) = @_;

    my $why;
    if    (!defined($key)) { $why = 'neni definovany'; }
    elsif (ref($key))      { $why = 'je odkaz'; }
    elsif (!length($key))  { $why = 'je prazdny'; }
    else {
        my $k = "$key";
        utf8::encode($k) if (utf8::is_utf8($k));
        return $k if (length($k) <= $MAX_KEY);
        $why = "'" . $self->keyLabel($k) . "' ma " . length($k) . " bajtu, nejvys $MAX_KEY";
    }

    $self->notice('key', 'warning', "Cache: neplatny klic - $why");
    return undef;
}

=head2 B<[Private] keyLabel($klic)>

    Vraci podobu klice pro log: zacatek pred prvni dvojteckou, nejvys 32 znaku, jen pismena,
    cislice a znaky _ . - . Zbytek klice i cely klic bez dvojtecky muze byt udaj navstevnika
    (e-mail, id session) - pro takovy klic vraci ''.

=cut

sub keyLabel {
    my ($self, $k) = @_;

    my $end = index($k, ':');
    return '' if ($end < 1);

    my $label = substr($k, 0, (($end > 32) ? 32 : $end));
    $label =~ s/[^A-Za-z0-9_.\-]/_/g;
    return $label;
}

=head2 B<[Private] unstorable($hodnota,\%cesta)>

    Projde hodnotu do hloubky a vrati popis prvni casti, kterou ulozit nejde (objekt, odkaz na
    funkci, glob, odkaz na skalar, svazana promenna, cyklus); '' = hodnota je jen ze skalaru,
    poli a hashu. %cesta drzi odkazy na ceste od korene (pro rozpoznani cyklu).

=cut

sub unstorable {
    my ($self, $value, $path) = @_;

    my $ref = ref($value);
    return '' unless (length($ref));
    return "objekt tridy $ref" if (defined(Scalar::Util::blessed($value)));
    return "odkaz typu $ref" unless ($ref eq 'ARRAY' or $ref eq 'HASH');
    return "svazanou promennou (tie)" if (($ref eq 'ARRAY') ? tied(@{$value}) : tied(%{$value}));

    my $addr = Scalar::Util::refaddr($value);
    return "cyklus" if ($path->{$addr});
    $path->{$addr} = 1;

    foreach my $item (($ref eq 'ARRAY') ? @{$value} : values(%{$value})) {
        next unless (ref($item));
        my $bad = $self->unstorable($item, $path);
        return $bad if (length($bad));
    }

    delete($path->{$addr});
    return '';
}

=head2 B<[Private] refuse($klic,$druh,$duvod)>

    Hodnotu nejde ulozit: smaze predchozi hodnotu klice, zapise varovani se zacatkem klice
    (hodnota se do logu nepise) a vrati 0.

=cut

sub refuse {
    my ($self, $k, $kind, $why) = @_;

    $self->remove($k);
    $self->notice($kind, 'warning', "Cache: hodnota klice '" . $self->keyLabel($k) . "' se neulozila - $why");
    return 0;
}

=head2 B<[Private] notice($druh,$uroven,$text)>

    Zapise zpravu do logu nejvys jednou za 60 sekund pro dany druh (stejna chyba v kodu stranky
    by se jinak psala s kazdym requestem). K varovani pripoji, odkud byla sluzba zavolana.

=cut

sub notice {
    my ($self, $kind, $level, $text) = @_;

    my $now  = time();
    my $last = $self->{'noticed'}->{$kind};
    return if (defined($last) and ($now - $last) < 60 and ($now - $last) >= 0);
    $self->{'noticed'}->{$kind} = $now;

    if ($level eq 'error') {
        $LOG->error($text);
        return;
    }

    # prvni volajici mimo sluzbu = misto v kodu stranky, ktere je potreba opravit
    my ($depth, $from) = (0, '');
    while (my @frame = caller($depth++)) {
        next if ($frame[0] eq __PACKAGE__);
        $from = "; volano z $frame[0]:$frame[2]";
        last;
    }
    $LOG->warning($text . $from);
    return;
}

=head2 B<[Private] memPut($klic,\%polozka)>

    Vlozi polozku do pameti procesu. Nad conf cache.max_items (vychozi 1000) zahodi nejdele
    nepouzite polozky - najednou desetinu limitu, aby se netridilo s kazdou novou polozkou.

=cut

sub memPut {
    my ($self, $k, $entry) = @_;

    my $mem = $self->{'mem'};
    $entry->{'used'} = ++$self->{'tick'};
    $mem->{$k} = $entry;

    my $max = $self->confInt('max_items', 1000, 1);
    return if (scalar(keys %{$mem}) <= $max);

    my $keep = $max - int($max / 10);
    my @old  = sort { $mem->{$a}->{'used'} <=> $mem->{$b}->{'used'} } keys %{$mem};
    delete(@{$mem}{ @old[0 .. $#old - $keep] });
    return;
}

=head2 B<[Private] lookup($klic,$now)>

    Najde platnou polozku klice a vrati ji ({ blob, expire, ... }), jinak undef.

    V ulozisti file plati soubor: polozka z pameti se pouzije jen tehdy, kdyz ma soubor stejny
    otisk (signature) jako pri nacteni a nebyl tehdy cerstve zmeneny ($RACY); jinak se soubor
    precte znovu. Chybejici soubor = klic v cache neni. Polozka bez souboru (ulozena v dobe,
    kdy zapis selhal) plati jen do dalsiho pokusu o zapis (until), nejdele minutu, a jen dokud
    zapis nefunguje. Vyprsela polozka se smaze.

=cut

sub lookup {
    my ($self, $k, $now) = @_;

    my $mem   = $self->{'mem'};
    my $entry = $mem->{$k};
    my $from  = 'mem';

    my $unsaved = (($entry and defined($entry->{'until'}) and $self->{'broken'} and time() < $entry->{'until'}) ? 1 : 0);

    if ($self->storage() eq 'file' and !$unsaved) {
        my $file = $self->filePath($k);
        my @st   = Time::HiRes::stat($file);
        if (!@st) {
            $entry = undef;
        } elsif (!($entry and defined($entry->{'sig'}) and $entry->{'safe'} and $entry->{'sig'} eq $self->signature(\@st))) {
            $entry = $self->fileRead($k, $file);
            $from  = 'file';
        }
    }

    unless ($entry) {
        delete($mem->{$k});
        return undef;
    }

    # cas vyprseni dal nez nejdelsi platnost = hodiny skocily zpet nebo poskozena hlavicka
    if ($entry->{'expire'} <= $now or $entry->{'expire'} - $now > $MAX_TTL) {
        $self->remove($k);
        return undef;
    }

    if   ($from eq 'file') { $self->memPut($k, $entry); }
    else                   { $entry->{'used'} = ++$self->{'tick'}; }
    $self->{'stat'}->{$from}++;
    return $entry;
}

=head2 B<[Private] remove($klic)>

    Smaze klic z pameti procesu a v ulozisti file i jeho soubor.

=cut

sub remove {
    my ($self, $k) = @_;

    delete($self->{'mem'}->{$k});
    return unless ($self->storage() eq 'file');

    $self->{'files'}-- if (unlink($self->filePath($k)) and $self->{'files'});
    return;
}

=head2 B<[Private] fileDir()>

    Vraci adresar souboru cache s koncovym lomitkem: conf cache.dir (vychozi ramdisk/cache/),
    relativni cesta je od adresare webu.

=cut

sub fileDir {
    my $self = shift;

    my $dir = $CONF->getValue("cache", "dir", undef);
    $dir = 'ramdisk/cache/' unless (defined($dir) and !ref($dir) and length($dir));
    $dir = $CONF->getHome() . '/' . $dir unless ($dir =~ m{\A/});
    $dir .= '/';
    $dir =~ s{/{2,}}{/}g;
    return $dir;
}

=head2 B<[Private] filePath($klic)>

    Vraci cestu k souboru klice: <adresar>/<prvni dva znaky otisku>/<otisk>.cache. Nazev je
    z otisku SHA-256, nikdy z textu klice - klic tak nemuze ukazat mimo adresar cache.

=cut

sub filePath {
    my ($self, $k) = @_;

    my $hash = sha256_hex($k);
    return $self->fileDir() . substr($hash, 0, 2) . "/$hash.cache";
}

=head2 B<[Private] signature(\@stat)>

    Otisk souboru z vysledku stat: zarizeni, inode, cas zmeny na mikrosekundy a velikost. Kazdy
    zapis zaklada novy soubor (rename), takze se otisk zmeni, i kdyz obsah zustane stejne dlouhy.

=cut

sub signature {
    my ($self, $st) = @_;
    return sprintf('%s:%s:%.6f:%s', $st->[0], $st->[1], $st->[9], $st->[7]);
}

=head2 B<[Private] parseHead($data)>

    Rozlozi zacatek souboru cache. Vraci (cas vyprseni, klic, delka hlavicky vcetne klice,
    delka hodnoty), pro data jineho tvaru prazdny seznam.

=cut

sub parseHead {
    my ($self, $data) = @_;

    return unless ($data =~ /\A\Q$MAGIC\E ([0-9]{1,12}) ([0-9]{1,3}) ([0-9]{1,10})\n/);
    my ($expire, $klen, $blen, $hlen) = ($1 + 0, $2 + 0, $3 + 0, $+[0]);

    return unless ($klen >= 1 and $klen <= $MAX_KEY and length($data) >= $hlen + $klen);
    return ($expire, substr($data, $hlen, $klen), $hlen + $klen, $blen);
}

=head2 B<[Private] fileRead($klic,$soubor)>

    Precte soubor cache a vrati polozku pro pamet ({ blob, expire, sig, safe }); undef = soubor
    neni. Soubor jineho tvaru, s jinym klicem (kolize otisku), neuplny nebo vetsi nez
    cache.max_bytes smaze a vraci undef. Otisk bere z otevreneho souboru (fstat), takze patri
    k prectenemu obsahu, i kdyz soubor mezitim nahradil jiny proces.

=cut

sub fileRead {
    my ($self, $k, $file) = @_;

    my $before = Time::HiRes::time();

    my $fh;
    unless (open($fh, '<', $file)) {
        $self->notice('read', 'error', "Cache: soubor $file nejde cist: $!") unless ($! == ENOENT);
        return undef;
    }
    binmode($fh);

    my @st    = Time::HiRes::stat($fh);
    my $limit = $self->confInt('max_bytes', 1048576, 1) + $MAX_KEY + 64;
    my $data  = '';
    my $ok    = ((@st and S_ISREG($st[2]) and $st[7] <= $limit) ? 1 : 0);
    if ($ok) {
        my $n = read($fh, $data, $st[7] + 1);
        $ok = 0 unless (defined($n) and $n == $st[7]);
    }
    close($fh);

    if ($ok) {
        my ($expire, $key, $hlen, $blen) = $self->parseHead($data);
        if (defined($key) and $key eq $k and length($data) == $hlen + $blen) {
            return {
                'blob'   => substr($data, $hlen),
                'expire' => $expire,
                'sig'    => $self->signature(\@st),
                'safe'   => ((($before - $st[9]) >= $RACY) ? 1 : 0),
            };
        }
    }

    unlink($file);
    return undef;
}

=head2 B<[Private] fileWrite($klic,$blob,$expire,$now)>

    Zapise polozku do souboru: docasny soubor ve stejnem adresari (prava 0600, adresare 0700)
    a rename - soubor klice je vzdy cely. Vraci 1 = zapsano, 0 = uloziste je plne
    (cache.max_files), undef = zapis selhal (storageError) nebo se po selhani jeste nezkousi.

=cut

sub fileWrite {
    my ($self, $k, $blob, $expire, $now) = @_;

    return undef if ($self->{'broken'} and time() < $self->{'retry_at'});

    my $hash  = sha256_hex($k);
    my $shard = $self->fileDir() . substr($hash, 0, 2);
    my $file  = "$shard/$hash.cache";

    unless (-d $shard) {
        make_path($shard, { 'mode' => 0700, 'error' => \my $errors });
        return $self->storageError("adresar $shard nejde zalozit") unless (-d $shard);
    }

    my $new = ((-e $file) ? 0 : 1);
    return 0 if ($new and !$self->roomForFile($now));

    # EEXIST: stejne cislo procesu ma jiny kontejner nad spolecnym adresarem - zkusi se dalsi poradi
    my ($fh, $tmp, $error);
    foreach my $try (1 .. 5) {
        $tmp = "$shard/.tmp.$$." . (++$self->{'seq'}) . ".$hash";
        last if (sysopen($fh, $tmp, O_WRONLY | O_CREAT | O_EXCL, 0600));
        $error = "$!";
        $fh    = undef;
        last unless ($! == EEXIST);
    }
    return $self->storageError("docasny soubor $tmp nejde zalozit: $error") unless ($fh);
    binmode($fh);

    my $data = "$MAGIC $expire " . length($k) . ' ' . length($blob) . "\n" . $k . $blob;
    my $done = 0;
    $error = undef;
    while ($done < length($data)) {
        my $n = syswrite($fh, $data, length($data) - $done, $done);
        if (defined($n)) { $done += $n; next; }
        next if ($! == EINTR);
        $error = "$!";
        last;
    }
    unless (close($fh)) {
        $error = "$!" unless (defined($error));
    }
    if (!defined($error) and !rename($tmp, $file)) {
        $error = "$!";
    }
    if (defined($error)) {
        unlink($tmp);
        return $self->storageError("soubor $file nejde zapsat: $error");
    }

    $self->{'files'}++ if ($new and defined($self->{'files'}));
    if ($self->{'broken'}) {
        $self->{'broken'} = 0;
        $LOG->info("Cache: zapis do souboru opet funguje");
    }
    return 1;
}

=head2 B<[Private] roomForFile($now)>

    Rekne, jestli se do uloziste vejde dalsi soubor (conf cache.max_files, vychozi 10000).
    Pocet souboru je odhad procesu z posledniho pruchodu (sweep) a vlastnich zapisu. V plnem
    ulozisti zkusi nejvys jednou za 10 sekund smazat vyprsele soubory; kdyz misto neni, vraci
    0 a jednou za proces zapise varovani.

=cut

sub roomForFile {
    my ($self, $now) = @_;

    my $max = $self->confInt('max_files', 10000, 1);

    $self->sweep($now) unless (defined($self->{'files'}));
    return 1 if ($self->{'files'} < $max);

    if ($now - $self->{'scanned'} >= 10 or $now < $self->{'scanned'}) {
        $self->sweep($now);
        return 1 if ($self->{'files'} < $max);
    }

    unless ($self->{'full'}) {
        $self->{'full'} = 1;
        $LOG->warning("Cache: uloziste je plne ($max souboru, conf cache.max_files) - nove klice se neukladaji, dokud stare nevyprsi");
    }
    return 0;
}

=head2 B<[Private] storageError($text)>

    Zapis do souboru selhal: cache dal pracuje jen v pameti procesu a zapis zkusi znovu za
    minutu. Chybu zapise do logu jednou - dalsi az po obnoveni a novem selhani. Vraci undef.

=cut

sub storageError {
    my ($self, $text) = @_;

    $self->{'retry_at'} = time() + 60;
    unless ($self->{'broken'}) {
        $self->{'broken'} = 1;
        $LOG->error("Cache: $text - cache pracuje jen v pameti procesu, zapis do souboru zkusi znovu za minutu (conf cache.dir)");
    }
    return undef;
}

=head2 B<[Private] sweep($now,$clear,$prefix)>

    Uklid: smaze vyprsele polozky z pameti i ze souboru (a soubory jineho tvaru); s $clear = 1
    take polozky, jejichz klic zacina na $prefix ('' = vsechny). Klic a cas vyprseni cte
    z hlavicky souboru, hodnotu necte. Prepocita odhad poctu souboru pro cache.max_files a smaze
    docasne soubory starsi nez hodinu (zapis, ktery nedobehl). Vraci pocet polozek smazanych
    podle prefixu.

=cut

sub sweep {
    my ($self, $now, $clear, $prefix) = @_;

    $prefix = '' unless (defined($prefix));

    my $file    = ($self->storage() eq 'file');
    my $removed = 0;

    my $mem = $self->{'mem'};
    foreach my $k (keys %{$mem}) {
        if ($clear and index($k, $prefix) == 0) {
            # polozku, ktera ma soubor, zapocita az pruchod soubory
            $removed++ unless ($file and defined($mem->{$k}->{'sig'}));
            delete($mem->{$k});
        } elsif ($mem->{$k}->{'expire'} <= $now) {
            delete($mem->{$k});
        }
    }
    return $removed unless ($file);

    my $dir  = $self->fileDir();
    my $kept = 0;

    my @shards;
    if (opendir(my $dh, $dir)) {
        @shards = grep { /\A[0-9a-f]{2}\z/ } readdir($dh);
        closedir($dh);
    }

    foreach my $shard (@shards) {
        opendir(my $dh, "$dir$shard") or next;
        my @names = readdir($dh);
        closedir($dh);

        foreach my $name (@names) {
            my $path = "$dir$shard/$name";

            if ($name =~ /\A\.tmp\./) {
                my @st = stat($path);
                unlink($path) if (@st and (time() - $st[9]) > 3600);
                next;
            }
            next unless ($name =~ /\A[0-9a-f]{64}\.cache\z/);

            if ($clear and !length($prefix)) {
                $removed++ if (unlink($path));
                next;
            }

            my ($expire, $key);
            if (open(my $fh, '<', $path)) {
                binmode($fh);
                my $head = '';
                read($fh, $head, $MAX_KEY + 64);
                close($fh);
                ($expire, $key) = $self->parseHead($head);
            }

            if (defined($key) and $clear and index($key, $prefix) == 0) {
                $removed++ if (unlink($path));
            } elsif (!defined($key) or $expire <= $now or $expire - $now > $MAX_TTL) {
                unlink($path);
            } else {
                $kept++;
            }
        }
    }

    $self->{'files'}   = $kept;
    $self->{'scanned'} = $now;
    return $removed;
}

1;
