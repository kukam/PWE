package Services::Throttle::Throttle;

=head1 NAME

Services::Throttle::Throttle - omezeni poctu pokusu (pocitadlo v pevnem okne, odpoved 429)

=cut

use strict;
use Fcntl qw(:DEFAULT :flock);
use Digest::SHA qw(sha256_hex);
use File::Path qw(make_path);

=head1 DESCRIPTION

    Sluzba pocita pokusy za casove okno: pro dvojici "prihradka" (co se hlida, napr. 'login')
    a "klic" (koho se to tyka - IP adresa, hodnota parametru, sid, uid) drzi zacatek okna a pocet
    pokusu v nem. limit => 5, window => 900 znamena nejvys 5 pokusu za 15 minut; okno zacina
    prvnim pokusem a po jeho uplynuti se pocita znovu od nuly (pevne okno - kolem hranice oken
    muze kratce projit az dvojnasobek limitu, dlouhodoby prumer plati).

    Pouziti:

    1) atribut stranky - engine pocita kazde prijate volani akce a nad limitem ji nezavola,
       vrati 429 s hlavickou Retry-After (Libs::Pages::checkRequest, po kontrole metody, prav
       a tokenu proti CSRF, pred validaci vstupu):

       $self->{'throttle'}->{'send'} = { limit => 5, window => 600, by => 'ip' };

    2) sluzba v kodu - pro pocitani jen neuspesnych pokusu (prihlaseni):

       my $key = $THROTTLE->key('ip', 'param:login');
       return $self->tooMany() unless ($THROTTLE->peek('login', $key, limit => 5, window => 900)->{'allowed'});
       if ($USER->verifyPassword(...)) { $THROTTLE->reset('login', $key); ... }
       else                            { $THROTTLE->hit('login', $key, limit => 5, window => 900); ... }

    Uloziste (conf throttle.storage):

    file - soubory v adresari throttle.dir (vychozi ramdisk/throttle/), spolecne pro vsechny
           procesy enginu JEDNOHO kontejneru. Ve vice kontejnerech (podech) ma kazdy vlastni
           pocitadlo a skutecny limit je nasobkem poctu kontejneru.
    db   - tabulka throttle v databazi throttle.dbid (vychozi db1), spolecna pro vsechny
           kontejnery. Ma ji kostra webu s databazi (docs/23). Zapis potvrzuje commit na sdilenem
           spojeni (pool 0) - hit() a reset() proto volej pred vlastnimi zapisy pres
           $DBI->insert/update/delete, nebo az po jejich commit; po nepotvrzenem zapisu
           skonci vyjimkou (cizi zapis by potvrdily).

    V ulozisti je jen otisk SHA-256 prihradky a klice, ne IP adresa ani e-mail.

    Selhani uloziste (plny disk, chybejici tabulka, databaze dole) se zapise do logu jako chyba;
    pokus pak podle throttle.fail_open bud projde (1, vychozi - dostupnost webu ma prednost),
    nebo se odmitne (0; atribut stranky odpovi 503).

    IP adresa je $USER->getIP() (REMOTE_ADDR). Za proxy ji musi webserver nastavit na adresu
    klienta (nginx real_ip), jinak maji vsichni navstevnici jednu adresu a limit plati pro
    cely web dohromady. IPv6 se pocita po prefixu /64.

=cut

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

# Nejdelsi okno v sekundach (30 dni) a nejvyssi limit.
my $MAX_WINDOW = 2592000;
my $MAX_LIMIT  = 1000000;

=head2 B<[Public] new($conf,$log,$validate,$dbi,$entities,$user,$web)>

    Konstruktor sluzby (vola ho loader pri startu enginu). Sluzba nema zadny hook requestu -
    dokud ji nikdo nezavola, nestoji nic.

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
        'writes'  => 0,     # pocet zapsanych pokusu timto procesem (uklid v databazi)
        'noticed' => {},    # cas posledniho varovani podle druhu (aby se log nezahltil)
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

=head2 B<[Public] hit($prihradka,$klic, limit => $n, window => $sekundy)>

    Zapocita pokus a rekne, jestli jeste prosel. Vraci hash:

      allowed     => 1 | 0     pokus je v limitu (pocet po zapocitani <= limit)
      count       => 3         pocet pokusu v okne vcetne tohoto
      remaining   => 2         kolik pokusu v okne zbyva
      retry_after => 0         za kolik sekund okno skonci, kdyz pokus neprosel (jinak 0)
      reset_in    => 840       za kolik sekund okno skonci
      limit, window            hodnoty z volani
      error       => 1         jen pri selhani uloziste (allowed pak urcuje throttle.fail_open)

    Odmitnute pokusy se pocitaji dal, okno ale neprodluzuji. Neplatny limit (1 - 1000000),
    okno (1 - 2592000 s) nebo prazdna prihradka konci vyjimkou - je to chyba v kodu, ne vstup
    navstevnika.

=cut

sub hit {
    my ($self, $bucket, $key, %opt) = @_;

    my ($limit, $window) = $self->limits(\%opt);
    my $hash = $self->keyHash($bucket, $key);
    my $now  = time();

    my $rec = (($self->storage() eq 'db') ? $self->dbHit($hash, $bucket, $window, $now) : $self->fileUpdate('hit', $hash, $window, $now));
    return $self->failed($limit, $window) unless ($rec);
    return $self->result($rec, $limit, $window, 1);
}

=head2 B<[Public] peek($prihradka,$klic, limit => $n, window => $sekundy)>

    Stav pocitadla bez zapocitani pokusu. Vraci stejny hash jako hit(); allowed rika, jestli by
    dalsi pokus jeste prosel (pocet < limit). Hodi se pred drahou operaci (overeni hesla), aby
    zamceny klic ani nespustil vypocet hashe.

=cut

sub peek {
    my ($self, $bucket, $key, %opt) = @_;

    my ($limit, $window) = $self->limits(\%opt);
    my $hash = $self->keyHash($bucket, $key);
    my $now  = time();

    my $rec = (($self->storage() eq 'db') ? $self->dbRead($hash, $now) : $self->fileUpdate('peek', $hash, $window, $now));
    return $self->failed($limit, $window) unless ($rec);
    return $self->result($rec, $limit, $window, 0);
}

=head2 B<[Public] reset($prihradka,$klic)>

    Vynuluje pocitadlo klice (po uspesnem prihlaseni). Vraci 1, pri selhani uloziste 0.

=cut

sub reset {
    my ($self, $bucket, $key) = @_;

    my $hash = $self->keyHash($bucket, $key);
    my $now  = time();

    my $rec = (($self->storage() eq 'db') ? $self->dbReset($hash) : $self->fileUpdate('reset', $hash, 1, $now));
    return ($rec ? 1 : 0);
}

=head2 B<[Public] key(@druhy)>

    Sestavi klic z aktualniho requestu. Druhy: 'ip' (adresa klienta, IPv6 po prefixu /64),
    'sid' (id session - navstevnik se ho zbavi smazanim cookie, samotne nestaci), 'uid'
    (prihlaseny uzivatel), 'param:<nazev>' (hodnota parametru requestu bez okrajovych mezer,
    malymi pismeny). Vic druhu = jeden klic z kombinace hodnot. Bez argumentu 'ip'. Neznamy
    druh konci vyjimkou.

    my $key = $THROTTLE->key('ip', 'param:email');

=cut

sub key {
    my ($self, @by) = @_;

    @by = ('ip') unless (@by);

    my @parts;
    foreach my $spec (@by) {
        die "Throttle: druh klice musi byt 'ip', 'sid', 'uid' nebo 'param:<nazev>'\n" unless (defined($spec) and !ref($spec));
        if ($spec eq 'ip') {
            push(@parts, 'ip=' . $self->ipKey($USER->getIP()));
        } elsif ($spec eq 'sid') {
            my $sid = $USER->getSid();
            push(@parts, 'sid=' . ((defined($sid) and !ref($sid)) ? $sid : ''));
        } elsif ($spec eq 'uid') {
            my $uid = $USER->getUid();
            push(@parts, 'uid=' . ((defined($uid) and !ref($uid)) ? $uid : ''));
        } elsif ($spec =~ /\Aparam:(\w+)\z/) {
            my $name  = $1;
            my $value = $USER->getParam($name, 0, '');
            $value = '' unless (defined($value) and !ref($value));
            $value =~ s/\A\s+//;
            $value =~ s/\s+\z//;
            push(@parts, "param:$name=" . lc($value));
        } else {
            die "Throttle: neznamy druh klice '$spec' (ip, sid, uid, param:<nazev>)\n";
        }
    }

    return join("\x1f", @parts);
}

=head2 B<[Public] check($page,$func,$pravidlo)>

    Vyhodnoti atribut stranky $self->{'throttle'}->{$func} = { limit => 5, window => 600,
    by => 'ip' | ['ip', 'param:email'], bucket => 'nazev' } - vola ji Libs::Pages pred validaci
    vstupu. Klic by je vychozi 'ip', prihradka "page:<stranka>:<akce>" (stejny nazev bucket
    u vice akci = spolecne pocitadlo). Zapocita pokus (hit) a vraci jeho vysledek. Pravidlo
    spatneho tvaru konci vyjimkou (request skonci kodem 500, nikdy "povoleno").

=cut

sub check {
    my ($self, $page, $func, $rule) = @_;

    die "Throttle: atribut throttle akce $page/$func musi byt hash { limit => N, window => S }\n" unless (ref($rule) eq 'HASH');

    my @unknown = grep { $_ !~ /\A(?:limit|window|by|bucket)\z/ } sort keys %{$rule};
    die "Throttle: atribut throttle akce $page/$func ma neznamy klic: " . join(', ', @unknown) . "\n" if (@unknown);

    my $by     = (exists($rule->{'by'}) ? $rule->{'by'} : 'ip');
    my @by     = ((ref($by) eq 'ARRAY') ? @{$by} : ($by));
    my $bucket = ((defined($rule->{'bucket'}) and !ref($rule->{'bucket'}) and length($rule->{'bucket'})) ? $rule->{'bucket'} : "page:$page:$func");

    return $self->hit($bucket, $self->key(@by), 'limit' => $rule->{'limit'}, 'window' => $rule->{'window'});
}

=head2 B<[Private] limits(\%opt)>

    Overi volby limit a window a vrati je jako cisla; neplatna hodnota konci vyjimkou.

=cut

sub limits {
    my ($self, $opt) = @_;

    my ($limit, $window) = ($opt->{'limit'}, $opt->{'window'});
    die "Throttle: limit musi byt cele cislo 1 - $MAX_LIMIT\n"
      unless (defined($limit) and !ref($limit) and $limit =~ /\A[0-9]{1,7}\z/ and $limit >= 1 and $limit <= $MAX_LIMIT);
    die "Throttle: window musi byt pocet sekund 1 - $MAX_WINDOW\n"
      unless (defined($window) and !ref($window) and $window =~ /\A[0-9]{1,7}\z/ and $window >= 1 and $window <= $MAX_WINDOW);

    return ($limit + 0, $window + 0);
}

=head2 B<[Private] keyHash($prihradka,$klic)>

    Vrati otisk SHA-256 (64 hex znaku) prihradky a klice - pod nim je pocitadlo v ulozisti.
    Prazdna nebo nedefinovana prihradka konci vyjimkou; nedefinovany klic je prazdny retezec.

=cut

sub keyHash {
    my ($self, $bucket, $key) = @_;

    die "Throttle: prihradka (nazev pocitadla) musi byt neprazdny retezec\n" unless (defined($bucket) and !ref($bucket) and length($bucket));
    $key = '' unless (defined($key) and !ref($key));

    my $text = "$bucket\0$key";
    utf8::encode($text) if (utf8::is_utf8($text));
    return sha256_hex($text);
}

=head2 B<[Private] result($zaznam,$limit,$window,$zapocitano)>

    Z zaznamu uloziste [ pocet, sekund do konce okna ] sestavi hash pro volajiciho (viz hit).
    $zapocitano = 1 pro hit (pocet uz obsahuje tento pokus), 0 pro peek.

=cut

sub result {
    my ($self, $rec, $limit, $window, $counted) = @_;

    my ($count, $left) = @{$rec};
    $left = 0       if ($left < 0);
    $left = $window if ($left > $window);
    $left = 0 unless ($count);

    my $allowed   = ($counted ? ($count <= $limit) : ($count < $limit));
    my $remaining = $limit - $count;
    $remaining = 0 if ($remaining < 0);

    return {
        'allowed'     => ($allowed ? 1 : 0),
        'count'       => $count,
        'limit'       => $limit,
        'window'      => $window,
        'remaining'   => $remaining,
        'retry_after' => ($allowed ? 0 : ($left > 0 ? $left : 1)),
        'reset_in'    => $left,
    };
}

=head2 B<[Private] failed($limit,$window)>

    Vysledek pri selhani uloziste: error => 1 a allowed podle conf throttle.fail_open
    (vychozi 1 = pokus projde).

=cut

sub failed {
    my ($self, $limit, $window) = @_;

    my $open = $CONF->getValue("throttle", "fail_open", 1);
    $open = ((defined($open) and !ref($open) and $open) ? 1 : 0);

    return {
        'allowed'     => $open,
        'error'       => 1,
        'count'       => 0,
        'limit'       => $limit,
        'window'      => $window,
        'remaining'   => ($open ? $limit : 0),
        'retry_after' => 0,
        'reset_in'    => 0,
    };
}

=head2 B<[Private] storage()>

    Vraci uloziste z conf throttle.storage: 'db' nebo 'file' (vychozi; neznama hodnota se
    zaloguje a pouzije se 'file').

=cut

sub storage {
    my $self = shift;

    my $storage = $CONF->getValue("throttle", "storage", "file");
    return 'db'   if (defined($storage) and !ref($storage) and $storage eq 'db');
    return 'file' if (!defined($storage) or (!ref($storage) and ($storage eq 'file' or $storage eq '')));

    $self->notice('storage', 'error', "Throttle: nezname uloziste throttle.storage - pouzivam file");
    return 'file';
}

=head2 B<[Private] notice($druh,$uroven,$text)>

    Zapise zpravu do logu nejvys jednou za 60 sekund pro dany druh (pri utoku by se jinak
    stejna zprava psala s kazdym requestem).

=cut

sub notice {
    my ($self, $kind, $level, $text) = @_;

    my $now = time();
    return if (defined($self->{'noticed'}->{$kind}) and ($now - $self->{'noticed'}->{$kind}) < 60 and ($now - $self->{'noticed'}->{$kind}) >= 0);
    $self->{'noticed'}->{$kind} = $now;

    if    ($level eq 'error')   { $LOG->error($text); }
    elsif ($level eq 'warning') { $LOG->warning($text); }
    else                        { $LOG->info($text); }
    return;
}

=head2 B<[Private] ipKey($ip)>

    Prevede adresu klienta na klic: IPv4 beze zmeny, IPv6 na prefix /64 (jeden zakaznik miva
    cely prefix - pocitat po adresach by limit obesel), IPv6 s vlozenou IPv4 (::ffff:a.b.c.d)
    na IPv4. Hodnotu, ktera adresou neni, vraci malymi pismeny tak, jak je.

=cut

sub ipKey {
    my ($self, $ip) = @_;

    $ip = '' unless (defined($ip) and !ref($ip));
    $ip = lc($ip);
    $ip =~ s/\A\s+//;
    $ip =~ s/\s+\z//;
    $ip =~ s/\A\[(.*)\]\z/$1/;
    $ip =~ s/%.*\z//;

    return $ip if ($ip =~ /\A[0-9]{1,3}(?:\.[0-9]{1,3}){3}\z/);
    return $ip unless ($ip =~ /\A[0-9a-f:.]+\z/ and index($ip, ':') >= 0);
    return $1  if ($ip =~ /\A(?:0{1,4}:){5}ffff:([0-9]{1,3}(?:\.[0-9]{1,3}){3})\z/ or $ip =~ /\A::ffff:([0-9]{1,3}(?:\.[0-9]{1,3}){3})\z/);

    my @halves = split(/::/, $ip, -1);
    return $ip if (@halves > 2);

    my @groups;
    foreach my $half (@halves) {
        my @g;
        foreach my $part (split(/:/, $half, -1)) {
            if ($part =~ /\A([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\z/) {
                return $ip if ($1 > 255 or $2 > 255 or $3 > 255 or $4 > 255);
                push(@g, sprintf('%x', $1 * 256 + $2), sprintf('%x', $3 * 256 + $4));
            } elsif ($part =~ /\A[0-9a-f]{1,4}\z/) {
                push(@g, sprintf('%x', hex($part)));
            } else {
                return $ip;
            }
        }
        push(@groups, \@g);
    }

    my @all;
    if (@groups == 2) {
        my $fill = 8 - @{$groups[0]} - @{$groups[1]};
        return $ip if ($fill < 1);
        @all = (@{$groups[0]}, ('0') x $fill, @{$groups[1]});
    } else {
        @all = @{$groups[0]};
    }
    return $ip unless (@all == 8);

    return join(':', @all[0 .. 3]) . '::/64';
}

=head2 B<[Private] fileDir()>

    Vraci adresar souboru pocitadla s koncovym lomitkem: conf throttle.dir (vychozi
    ramdisk/throttle/), relativni cesta je od adresare webu.

=cut

sub fileDir {
    my $self = shift;

    my $dir = $CONF->getValue("throttle", "dir", undef);
    $dir = 'ramdisk/throttle/' unless (defined($dir) and !ref($dir) and length($dir));
    $dir = $CONF->getHome() . '/' . $dir unless ($dir =~ m{\A/});
    $dir .= '/';
    $dir =~ s{/{2,}}{/}g;
    return $dir;
}

=head2 B<[Private] fileCap()>

    Nejvyssi pocet klicu v jednom souboru pocitadla: conf throttle.max_keys (vychozi 100000
    pro cele uloziste) deleno 256 soubory, nejmene 16.

=cut

sub fileCap {
    my $self = shift;

    my $max = $CONF->getValue("throttle", "max_keys", undef);
    $max = 100000 unless (defined($max) and !ref($max) and $max =~ /\A[0-9]+\z/ and $max > 0);
    my $cap = int($max / 256);
    return ($cap < 16 ? 16 : $cap);
}

=head2 B<[Private] fileUpdate($rezim,$otisk,$window,$now)>

    Pocitadlo v souborech. Klice jsou rozdelene do nejvys 256 souboru <adresar>/<prvni dva
    znaky otisku>.thr; radek souboru je "<otisk> <zacatek okna> <delka okna> <pocet>". Soubor se
    cte a prepisuje cely pod zamkem flock (zapis vylucny, cteni sdilene), takze pocet souboru
    neroste s poctem klicu a vyprsela okna se zahodi pri kazdem zapisu - zadny zvlastni uklid.
    Pri prekroceni fileCap() se zahodi klice, kterym okno konci nejdriv (utok velkym poctem
    ruznych klicu nezaplni disk).

    $rezim: 'hit' (zapocita pokus), 'peek' (jen cte), 'reset' (smaze klic). Vraci zaznam
    [ pocet, sekund do konce okna ], pri chybe souboru undef (chyba je v logu).

=cut

sub fileUpdate {
    my ($self, $mode, $hash, $window, $now) = @_;

    my $dir  = $self->fileDir();
    my $file = $dir . substr($hash, 0, 2) . '.thr';

    if ($mode ne 'hit') {
        return [0, 0] unless (-e $file);
    } elsif (!-d $dir) {
        make_path($dir, { 'mode' => 0700, 'error' => \my $errors });
        return $self->fileError("adresar $dir nejde zalozit") unless (-d $dir);
    }

    my $fh;
    sysopen($fh, $file, (($mode eq 'peek') ? O_RDONLY : (O_RDWR | O_CREAT)), 0600) or return $self->fileError("soubor $file nejde otevrit: $!");
    binmode($fh);
    unless (flock($fh, (($mode eq 'peek') ? LOCK_SH : LOCK_EX))) {
        my $error = $!;
        close($fh);
        return $self->fileError("soubor $file nejde zamknout: $error");
    }

    my $data = do { local $/ = undef; <$fh> };
    $data = '' unless (defined($data));

    my %entry;
    foreach my $line (split(/\n/, $data)) {
        next unless ($line =~ /\A([0-9a-f]{64}) ([0-9]{1,12}) ([0-9]{1,7}) ([0-9]{1,12})\z/);
        my ($k, $start, $len, $count) = ($1, $2 + 0, $3 + 0, $4 + 0);
        next if ($start > $now or $start + $len <= $now);    # okno vyprselo (nebo hodiny skocily zpet)
        $entry{$k} = [$start, $len, $count];
    }

    # okno tohoto klice se pocita delkou z aktualniho volani (zmena limitu v kodu plati hned)
    my $rec = $entry{$hash};
    if ($rec and $rec->[0] + $window <= $now) {
        $rec = undef;
        delete($entry{$hash});
    }

    if ($mode eq 'peek') {
        close($fh);
        return ($rec ? [$rec->[2], $rec->[0] + $window - $now] : [0, 0]);
    }

    if ($mode eq 'reset') {
        delete($entry{$hash});
        $rec = undef;
    } else {
        $rec = [$now, $window, 0] unless ($rec);
        $rec->[1] = $window;
        $rec->[2]++ if ($rec->[2] < 999999999);
        $entry{$hash} = $rec;

        my $cap = $self->fileCap();
        if (scalar(keys %entry) > $cap) {
            my @victims = sort { ($entry{$a}->[0] + $entry{$a}->[1]) <=> ($entry{$b}->[0] + $entry{$b}->[1]) or $a cmp $b } grep { $_ ne $hash } keys %entry;
            my $drop = scalar(keys %entry) - $cap;
            delete(@entry{ @victims[0 .. $drop - 1] });
            $self->notice('cap', 'warning', "Throttle: soubor pocitadla $file je plny ($cap klicu, conf throttle.max_keys) - zahazuji klice s nejblizsim koncem okna");
        }
    }

    my $out = join('', map { "$_ $entry{$_}->[0] $entry{$_}->[1] $entry{$_}->[2]\n" } sort keys %entry);
    my $ok  = (seek($fh, 0, 0) and truncate($fh, 0) and (length($out) ? print {$fh} $out : 1));
    my $error = ($ok ? undef : "$!");
    unless (close($fh)) {
        $error = "$!" unless (defined($error));
        $ok = 0;
    }
    return $self->fileError("soubor $file nejde zapsat: $error") unless ($ok);

    return ($rec ? [$rec->[2], $rec->[0] + $window - $now] : [0, 0]);
}

=head2 B<[Private] fileError($text)>

    Zapise chybu uloziste v souborech do logu (nejvys jednou za minutu) a vrati undef.

=cut

sub fileError {
    my ($self, $text) = @_;
    $self->notice('file', 'error', "Throttle: $text (conf throttle.dir)");
    return undef;
}

=head2 B<[Private] dbid()>

    Vraci id databaze s tabulkou throttle: conf throttle.dbid, vychozi db1.

=cut

sub dbid {
    my $self = shift;
    my $dbid = $CONF->getValue("throttle", "dbid", undef);
    return ((defined($dbid) and !ref($dbid) and length($dbid)) ? $dbid : 'db1');
}

=head2 B<[Private] dbError($text)>

    Zapise chybu uloziste v databazi do logu (nejvys jednou za minutu) vcetne textu chyby
    ovladace a vrati undef.

=cut

sub dbError {
    my ($self, $text) = @_;

    my $detail = eval { local $SIG{__DIE__} = 'DEFAULT'; $DBI->getErrorMsg($self->dbid()) };
    $detail = '' unless (defined($detail) and !ref($detail));
    $detail =~ s/\s+/ /g;
    $self->notice('db', 'error', "Throttle: $text" . (length($detail) ? " ($detail)" : '') . " - tabulku throttle zaklada krok migrace (docs/23-kostra-webu.md; conf throttle.storage, throttle.dbid)");
    return undef;
}

=head2 B<[Private] dbGuard($dbid)>

    Skonci vyjimkou, kdyz je na sdilenem spojeni databaze nepotvrzeny zapis: commit pocitadla
    by ho potvrdil a rollback pri chybe zahodil.

=cut

sub dbGuard {
    my ($self, $dbid) = @_;

    my $txn = eval { local $SIG{__DIE__} = 'DEFAULT'; $DBI->inTransaction($dbid) };
    return 1 unless (defined($txn) and !ref($txn) and $txn eq '2');
    die "Throttle: hit() a reset() s ulozistem db nejdou volat po nepotvrzenem zapisu do databaze '$dbid' - zavolej je pred zapisem, nebo az po jeho commit\n";
}

=head2 B<[Private] dbHit($otisk,$prihradka,$window,$now)>

    Zapocita pokus v tabulce throttle jednim prikazem INSERT ... ON DUPLICATE KEY UPDATE
    (MySQL, MariaDB) / ON CONFLICT DO UPDATE (PostgreSQL): novy klic zalozi, vyprsele okno
    zacne znovu od 1, jinak pricte 1 - soubezne procesy a kontejnery se nepredbehnou. Zapis
    potvrdi (commit) a stav precte zpet (az po potvrzeni: ovladac MySQL cte jinym spojenim nez
    zapisuje). Pri kazdem N-tem zapisu procesu (throttle.cleanup_every, vychozi 100, 0 = nikdy)
    smaze vyprsele radky. Vraci zaznam [ pocet, sekund do konce okna ], pri chybe undef.

=cut

sub dbHit {
    my ($self, $hash, $bucket, $window, $now) = @_;

    my $dbid   = $self->dbid();
    my $expire = $now + $window;

    my $label = "$bucket";
    utf8::encode($label) if (utf8::is_utf8($label));
    $label =~ s/[^A-Za-z0-9_.:\-]/_/g;
    $label = substr($label, 0, 64);

    $self->dbGuard($dbid);

    my $rec = eval {
        local $SIG{__DIE__} = 'DEFAULT';

        my $driver = $DBI->getDbDriver($dbid);
        my $sql;
        if ($driver eq 'postgres') {
            $sql = "INTO throttle (keyhash, bucket, window_start, expire, hits) VALUES (?, ?, ?, ?, 1) "
                 . "ON CONFLICT (keyhash) DO UPDATE SET "
                 . "hits = CASE WHEN throttle.expire <= ? THEN 1 ELSE throttle.hits + 1 END, "
                 . "window_start = CASE WHEN throttle.expire <= ? THEN ? ELSE throttle.window_start END, "
                 . "expire = CASE WHEN throttle.expire <= ? THEN ? ELSE throttle.expire END";
        } elsif ($driver eq 'mysql' or $driver eq 'mariadb') {
            # prirazeni se vyhodnocuji zleva doprava a vidi uz zmenene sloupce - expire proto az posledni
            $sql = "INTO throttle (keyhash, bucket, window_start, expire, hits) VALUES (?, ?, ?, ?, 1) "
                 . "ON DUPLICATE KEY UPDATE "
                 . "hits = IF(expire <= ?, 1, hits + 1), "
                 . "window_start = IF(expire <= ?, ?, window_start), "
                 . "expire = IF(expire <= ?, ?, expire)";
        } else {
            die "neznamy ovladac databaze '$driver'\n";
        }

        my @bind = ($hash, $label, $now, $expire, $now, $now, $now, $now, $expire);

        my $done = 0;
        foreach my $try (1, 2) {
            my $rv = $DBI->insert($dbid, $sql, \@bind);
            if (defined($rv)) { $done = 1; last; }
            last if ($try == 2);
            $DBI->rollback($dbid);    # uvaznuti nebo zrusena transakce: jeden dalsi pokus
        }
        unless ($done) {
            my $failed = $self->dbError("zapis do tabulky throttle selhal");
            $DBI->rollback($dbid);
            return $failed;
        }
        $DBI->commit($dbid);

        my $read = $self->dbRead($hash, $now);
        $read = [1, $window] if ($read and !$read->[0]);    # radek mezitim zmizel (reset, uklid)

        my $every = $CONF->getValue("throttle", "cleanup_every", 100);
        $every = 100 unless (defined($every) and !ref($every) and $every =~ /\A[0-9]+\z/);
        $self->{'writes'}++;
        if ($every and ($self->{'writes'} % $every) == 0) {
            $DBI->commit($dbid) if (defined($DBI->delete($dbid, "FROM throttle WHERE expire < ?", [$now])));
        }

        return $read;
    };
    if ($@) {
        my $error = $@;
        chomp($error);
        return $self->dbError("pocitadlo v databazi '$dbid' selhalo: $error");
    }
    return $rec;
}

=head2 B<[Private] dbRead($otisk,$now)>

    Precte stav klice z tabulky throttle. Vraci [ pocet, sekund do konce okna ] ([0, 0] pro
    klic bez radku nebo s vyprselym oknem), pri chybe undef.

=cut

sub dbRead {
    my ($self, $hash, $now) = @_;

    my $dbid = $self->dbid();
    my $rec  = eval {
        local $SIG{__DIE__} = 'DEFAULT';

        my $SQL = $DBI->select($dbid, "hits, expire FROM throttle WHERE keyhash = ?", [$hash]);
        return $self->dbError("cteni tabulky throttle selhalo") unless (ref($SQL) and !$SQL->err);
        my ($hits, $expire) = $SQL->fetchrow_array();
        $SQL->finish();

        return [0, 0] unless (defined($hits) and defined($expire) and $expire > $now);
        return [$hits + 0, $expire - $now];
    };
    if ($@) {
        my $error = $@;
        chomp($error);
        return $self->dbError("pocitadlo v databazi '$dbid' selhalo: $error");
    }
    return $rec;
}

=head2 B<[Private] dbReset($otisk)>

    Smaze radek klice z tabulky throttle a potvrdi (commit). Vraci [0, 0], pri chybe undef.
    Po nepotvrzenem zapisu na sdilenem spojeni konci vyjimkou (dbGuard), stejne jako dbHit.

=cut

sub dbReset {
    my ($self, $hash) = @_;

    my $dbid = $self->dbid();

    $self->dbGuard($dbid);

    my $rec = eval {
        local $SIG{__DIE__} = 'DEFAULT';

        my $rv = $DBI->delete($dbid, "FROM throttle WHERE keyhash = ?", [$hash]);
        unless (defined($rv)) {
            my $failed = $self->dbError("mazani z tabulky throttle selhalo");
            $DBI->rollback($dbid);
            return $failed;
        }
        $DBI->commit($dbid);
        return [0, 0];
    };
    if ($@) {
        my $error = $@;
        chomp($error);
        return $self->dbError("pocitadlo v databazi '$dbid' selhalo: $error");
    }
    return $rec;
}

1;
