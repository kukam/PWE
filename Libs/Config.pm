package Libs::Config;

=head1 NAME

Libs::Config - konfigurace enginu (conf/web.conf + conf/database.conf) s prepisem pres promenne prostredi

=head1 POPIS

    Konfigurace je perlovy hash sekci (pwe, http, web, css, tmpl, log, dbi, smtp_*). Pristup pres
    getValue($sekce,$klic,$default). Klic s hodnotou undef se povazuje za nenastaveny (vraci se default),
    hodnoty 0 a '' se vraceji tak, jak jsou. Prepis z ENV: PWE_CONF_<sekce>_<klic>, PWE_CONF_dbi_<dbid>_<klic>.

    Engine pracuje se dvema koreny:

      pwe.home  - adresar webu (conf/web.conf, vlastni Pages/Sites/Services/Entities, static/, ramdisk/...)
                  = PWE_CONF_pwe_home, jinak adresar skriptu pwe.fcgi
      pwe.core  - adresar enginu (Libs/, templates/, assets/, sdilene Pages/Sites/Services/Entities)
                  = PWE_CONF_pwe_core, jinak adresar skriptu pwe.fcgi

    Repozitar enginu ma web jako submodul PWE/ (v kontejnerech je engine /PWE a web /web). Slovo "core"
    v klicich pwe.core, pwe.core_*, pwe.require_core a v PWE_CONF_pwe_core znamena "koren enginu",
    ne nazev adresare.

    Pokud jsou oba stejne (puvodni rezim webu slozeneho symlinky uvnitr enginu), chova se engine
    jako drive. Pokud se lisi, hledaji se moduly, sablony, resource bundly i staticke soubory
    nejdrive ve webu a pak v enginu (web ma prednost); z enginu se nacitaji jen moduly uvedene
    v pwe.core_pages / core_sites / core_services / core_entities (viz getModuleRoots).

=cut

use strict;

# Zpravy o promennych prostredi PWE_CONF_*, ktere se pri startu nepouzily (envNotes).
my @ENV_NOTES;

# Vychozi moduly enginu, ktere web dostane, kdyz v conf nenastavi pwe.core_<typ>.
my %DEFAULT_CORE = (
    'pages'    => ['css', 'errorPage', 'systemPage'],
    'sites'    => ['Default'],
    'services' => [],
    'entities' => [],
);

=head2 B<[Public] new($dirname,$basename,$mainconfig,$databaseconfig)>

    Konstruktor konfigurace. $dirname je adresar skriptu pwe.fcgi. Koren webu (pwe.home) je
    PWE_CONF_pwe_home, jinak $dirname; koren enginu (pwe.core) je PWE_CONF_pwe_core, jinak $dirname.
    Oba se ukladaji vzdy s koncovym lomitkem. Nacte perlovy hash ze souboru pwe.home.$mainconfig
    (conf/web.conf) a doplni pwe.home, pwe.core a pwe.cgi_script_name = $basename. Pokud existuje
    pwe.home.$databaseconfig (conf/database.conf), nacte ho do sekce 'dbi'.

    Kazdy klic lze prepsat promennou prostredi PWE_CONF_<sekce>_<klic> (napr. PWE_CONF_log_loglevel=4)
    a pro databaze PWE_CONF_dbi_<dbid>_<klic> (napr. PWE_CONF_dbi_db1_password=...). Prepise se jen
    klic, ktery v konfiguraci uz existuje (ochrana proti preklepum). Nazev sekce i klice smi
    obsahovat podtrzitko (napr. PWE_CONF_smtp_primary_authpw = sekce smtp_primary, klic authpw):
    zkousi se kazde rozdeleni jmena na "sekce_klic" a pouzije se prvni, kde sekce i klic existuji.

    Klic, jehoz hodnota je v konfiguraci pole, dostane z promenne seznam oddeleny carkami
    (PWE_CONF_http_languages="CZE, EN"; prazdna hodnota = prazdne pole). Klic s hashem promenna
    neprepise. Promenna s priponou _FILE (PWE_CONF_dbi_db1_password_FILE=/run/secrets/db) da klici
    obsah souboru bez koncoveho radku - pro tajemstvi predana souborem; soubor, ktery nejde
    precist, ukonci start chybou a stejnojmenna promenna bez pripony ma prednost. Co se
    z prostredi nepouzilo a proc, vraci envNotes().

    Prepinac pwe.development se po nacteni (vcetne prepisu z prostredi) prevede na 1/0 prisne:
    vyvojovy rezim zapina jen 1, true, yes nebo on (bez ohledu na velikost pismen). Cokoli jineho
    - i neprazdne retezce false, off, no - znamena 0, takze PWE_CONF_pwe_development=false
    vyvojovy rezim NEZAPNE (viz isDevelopment).

    Pri chybejicim nebo neplatnem hlavnim konfiguraku metoda die (server nenastartuje).

=cut

sub new {
    my ($class, $dirname, $basename, $mainconfig, $databaseconfig) = @_;

    my $home = _dir((defined($ENV{'PWE_CONF_pwe_home'}) and length($ENV{'PWE_CONF_pwe_home'})) ? $ENV{'PWE_CONF_pwe_home'} : $dirname);
    my $core = _dir((defined($ENV{'PWE_CONF_pwe_core'}) and length($ENV{'PWE_CONF_pwe_core'})) ? $ENV{'PWE_CONF_pwe_core'} : $dirname);

    die "$mainconfig not exist!" unless (-f $home . $mainconfig);

    my $self = do($home . $mainconfig);
    die "$home$mainconfig: " . ($@ || $! || "soubor nevraci hash") . "\n" unless (ref($self) eq 'HASH');

    $self->{'pwe'}->{'home'}            = $home;
    $self->{'pwe'}->{'core'}            = $core;
    $self->{'pwe'}->{'cgi_script_name'} = $basename;
    $self->{'dbi'} = do($home . $databaseconfig) if (-f $home . $databaseconfig);
    bless $self, $class;

    # Moznost prepsat konfiguraci pomoci globalnich promenych (Environment variables)
    # EXAMPLE: PWE_CONF_dbi_dbX_keyname
    # EXAMPLE: PWE_CONF_keyname1_keyname1 (pwe, home)
    # Promenne bez pripony _FILE se zpracuji az po promennych s ni: pri obou plati hodnota bez pripony.
    @ENV_NOTES = ();
    foreach my $key (sort { ($b =~ /_FILE\z/ ? 1 : 0) <=> ($a =~ /_FILE\z/ ? 1 : 0) or $a cmp $b } keys %ENV) {
        next unless ($key =~ /^PWE_CONF_([a-zA-Z0-9_]+)$/);
        my $name = $1;

        my $slot = $self->_envSlot($name);
        my $file = 0;
        if (!$slot and $name =~ /\A(.+)_FILE\z/) {
            $slot = $self->_envSlot($1);
            $file = 1;
        }
        next unless ($slot);

        my ($hash, $subkey) = @{$slot};
        if (ref($hash->{$subkey}) eq 'HASH') {
            push(@ENV_NOTES, "$key: klic s hashem se z prostredi neprepisuje");
            next;
        }

        my $value = ($file ? _readSecret($key, $ENV{$key}) : $ENV{$key});
        $value = [grep { length($_) } map { my $v = $_; $v =~ s/\A\s+|\s+\z//g; $v } split(/,/, $value)] if (ref($hash->{$subkey}) eq 'ARRAY');
        $hash->{$subkey} = $value;
    }

    # Rapair path
    foreach my $key (qw(home core)) {
        $self->{'pwe'}->{$key} = _dir($self->{'pwe'}->{$key});
    }

    # Vyvojovy rezim: prisne 1/0 (retezec "false" z prostredi je v Perlu pravdivy - nesmi rezim zapnout).
    # Normalizuje se jen existujici klic, aby getValue() i sablony (conf_development) videly stejnou hodnotu.
    if (exists($self->{'pwe'}->{'development'})) {
        $self->{'pwe'}->{'development'} = _bool($self->{'pwe'}->{'development'});
    }

    return $self;
}

=head2 B<[Private] _envSlot($jmeno)>

    Najde klic konfigurace pro jmeno promenne prostredi bez predpony PWE_CONF_ ("dbi_db1_password",
    "smtp_primary_authpw"). Vraci [hash sekce, klic], nebo undef, kdyz takovy klic v konfiguraci
    neni. Sekce i klic mohou obsahovat podtrzitko: zkousi se kazde rozdeleni "sekce_klic" zleva
    a pouzije se prvni, kde sekce i klic existuji.

=cut

sub _envSlot {
    my ($self, $name) = @_;

    if ($name =~ /\Adbi_(db\d+)_([a-zA-Z0-9_]+)\z/) {
        my ($dbid, $subkey) = ($1, $2);
        return undef unless (ref($self->{'dbi'}) eq 'HASH' and ref($self->{'dbi'}->{$dbid}) eq 'HASH' and %{$self->{'dbi'}->{$dbid}});
        return (exists($self->{'dbi'}->{$dbid}->{$subkey}) ? [$self->{'dbi'}->{$dbid}, $subkey] : undef);
    }

    my @parts = split(/_/, $name);
    foreach my $i (1 .. $#parts) {
        my ($section, $subkey) = (join('_', @parts[0 .. $i - 1]), join('_', @parts[$i .. $#parts]));
        return [$self->{$section}, $subkey] if ($self->isExistValue($section, $subkey));
    }
    return undef;
}

=head2 B<[Private] _readSecret($promenna,$soubor)>

    Vraci obsah souboru z promenne s priponou _FILE (nejvys 64 kB) bez koncoveho radku. Soubor,
    ktery nejde precist, ukonci start chybou - tajemstvi, ktere chybi, se nesmi tise nahradit
    hodnotou z konfigurace.

=cut

sub _readSecret {
    my ($env, $file) = @_;

    die "$env: cesta k souboru je prazdna\n" unless (defined($file) and length($file));
    open(my $fh, '<', $file) or die "$env: soubor $file nejde cist: $!\n";
    binmode($fh);
    my $data = '';
    my $n    = read($fh, $data, 65537);
    close($fh);
    die "$env: soubor $file nejde cist: $!\n" unless (defined($n));
    die "$env: soubor $file je vetsi nez 64 kB\n" if ($n > 65536);
    $data =~ s/\r?\n\z//;
    return $data;
}

=head2 B<[Public] envNotes()>

    Vraci pole zprav o promennych prostredi PWE_CONF_*, ktere se pri startu nepouzily (klic
    s hashem). Engine je po startu zapise do logu.

=cut

sub envNotes {
    return [@ENV_NOTES];
}

=head2 B<[Public] getBool($key,$subkey,$def)>

    Vraci prepinac jako 1/0: zapnuto je jen 1, true, yes nebo on (bez ohledu na velikost pismen),
    cokoli jineho - i retezce false, off, no z promenne prostredi - je 0. Chybejici klic vraci
    $def (vychozi 0).

=cut

sub getBool {
    my ($self, $key, $subkey, $def) = @_;
    my $value = $self->getValue($key, $subkey, undef);
    return ($def ? 1 : 0) unless (defined($value));
    return _bool($value);
}

=head2 B<[Public] getList($key,$subkey,$def)>

    Vraci hodnotu klice jako pole: pole z konfigurace tak, jak je, retezec rozdeleny carkami
    (bez mezer okolo a prazdnych polozek). Chybejici klic vraci $def (vychozi prazdne pole).

=cut

sub getList {
    my ($self, $key, $subkey, $def) = @_;

    my $value = $self->getValue($key, $subkey, undef);
    return (defined($def) ? $def : []) unless (defined($value));
    return [grep { defined($_) and !ref($_) } @{$value}] if (ref($value) eq 'ARRAY');
    return [] if (ref($value));
    return [grep { length($_) } map { my $v = $_; $v =~ s/\A\s+|\s+\z//g; $v } split(/,/, $value)];
}

=head2 B<[Public] requireValue($key,$subkey)>

    Vraci hodnotu klice, ktery web potrebuje k behu; chybejici nebo prazdna hodnota (undef, '',
    prazdne pole) konci vyjimkou s nazvem klice a promenne prostredi, kterou ho jde nastavit.
    Pro konstruktor sluzby nebo stranky - engine pak modul nenacte a chyba je v logu:

    my $key = $CONF->requireValue('web', 'api_key');

=cut

sub requireValue {
    my ($self, $key, $subkey) = @_;

    my $value = $self->getValue($key, $subkey, undef);
    return $value if (defined($value) and (ref($value) eq 'ARRAY' ? scalar(@{$value}) : (ref($value) or length($value))));
    die "Konfigurace: povinny klic $key.$subkey neni nastaven (conf/web.conf nebo promenna PWE_CONF_${key}_$subkey)\n";
}

=head2 B<[Public] checkRequired()>

    Overi klice vyjmenovane v conf pwe.require_conf ["web.api_key", "dbi.db1.password",
    "smtp_primary.authpw"]: kazdy musi mit neprazdnou hodnotu. Vraci text chyby se seznamem
    chybejicich klicu (hodnoty se nevypisuji), nebo undef. Engine ji vola pri startu a s chybou
    nenastartuje.

=cut

sub checkRequired {
    my $self = shift;

    my @missing;
    foreach my $item (@{$self->getList('pwe', 'require_conf')}) {
        my ($section, $subkey) = ($item =~ /\Adbi\.(db\d+)\.(.+)\z/) ? ("dbi.$1", $2) : split(/\./, $item, 2);
        my $value;
        if (defined($subkey) and $section =~ /\Adbi\.(db\d+)\z/) {
            my $db = $self->getValue('dbi', $1, undef);
            $value = ((ref($db) eq 'HASH') ? $db->{$subkey} : undef);
        } elsif (defined($subkey) and length($subkey)) {
            $value = $self->getValue($section, $subkey, undef);
        }
        push(@missing, $item) unless (defined($value) and (ref($value) eq 'ARRAY' ? scalar(@{$value}) : (ref($value) or length($value))));
    }
    return undef unless (@missing);

    my @env = map { (my $e = $_) =~ s/\./_/g; "PWE_CONF_$e" } @missing;
    return "Konfigurace: chybi povinne klice (pwe.require_conf): " . join(", ", @missing) . " - nastav je v conf/web.conf nebo promennymi " . join(", ", @env);
}

# Prisny prevod prepinace z konfigurace nebo prostredi na 1/0: pravda je jen 1, true, yes, on.
sub _bool {
    my ($value) = @_;
    return 0 unless (defined($value) and !ref($value));
    return ($value =~ /\A\s*(?:1|true|yes|on)\s*\z/i) ? 1 : 0;
}

=head2 B<[Public] isDevelopment()>

    Vraci 1, kdyz je zapnuty vyvojovy rezim (conf pwe.development, prepis PWE_CONF_pwe_development),
    jinak 0. Zapina ho jen hodnota 1, true, yes nebo on; chybejici klic, 0, prazdna hodnota i retezce
    false / off / no znamenaji vypnuto. Vyvojovy rezim je urcen jen pro vyvoj (vypis dat sablon,
    u vygenerovaneho webu skupina admin pro kazdeho navstevnika) - v provozu musi byt vypnuty.

=cut

sub isDevelopment {
    my $self = shift;
    return _bool($self->getValue('pwe', 'development', 0));
}

# Normalizace cesty adresare: koncove lomitko; relativni cesta bez ./ dostane ./ (kvuli do()).
sub _dir {
    my ($dir) = @_;
    $dir = "./" unless (defined($dir) and length($dir));
    $dir = "./$dir" unless ($dir =~ /^[\/\.]/);
    $dir .= "/" unless ($dir =~ /\/$/);
    return $dir;
}

=head2 B<[Public] getValue($key,$subkey,$def)>

    Metoda vraci hodnotu konfigurace ze sekce $key a klice $subkey, napr.
    getValue('http', 'languages', ['CZE']). Pokud sekce nebo klic neexistuje, nebo je
    hodnota klice undef, vraci $def (hodnoty 0 a '' se vraceji tak, jak jsou).
    Bez $subkey vraci celou sekci (typicky hashref), pripadne $def, pokud sekce
    neexistuje nebo je undef.

=cut

sub getValue {
    my ($self, $key, $subkey, $def) = @_;

    return $def unless (exists($self->{$key}));

    if ($subkey) {
        return $def if (ref($self->{$key}) ne "HASH");
        return $def unless (exists($self->{$key}->{$subkey}));
        return $def unless (defined($self->{$key}->{$subkey}));
        return $self->{$key}->{$subkey};
    } else {
        return $def unless (defined($self->{$key}));
        return $self->{$key};
    }
}

=head2 B<[Public] isExistValue($key,$subkey)>

    Metoda vraci 1, pokud v konfiguraci existuje klic $subkey v sekci $key (bez ohledu na
    hodnotu, i undef), jinak 0. Pouziva se pri prepisu konfigurace z promennych prostredi.

=cut

sub isExistValue {
    my ($self, $key, $subkey,) = @_;
    return 0 if (ref($self->{$key}) ne "HASH");
    return 0 unless (exists($self->{$key}->{$subkey}));
    return 1;
}

=head2 B<[Public] getHome()>

    Vraci adresar webu (pwe.home) s koncovym lomitkem.

=cut

sub getHome {
    my $self = shift;
    return $self->getValue('pwe', 'home', './');
}

=head2 B<[Public] getCore()>

    Vraci adresar enginu (pwe.core) s koncovym lomitkem.

=cut

sub getCore {
    my $self = shift;
    return $self->getValue('pwe', 'core', $self->getHome());
}

=head2 B<[Public] getRoots()>

    Vraci seznam korenu v poradi hledani: (pwe.home, pwe.core). Pokud jsou oba stejne
    (web uvnitr enginu), vraci jen jeden. Pouziva Template INCLUDE_PATH, @INC v pwe.fcgi
    a resolveFile/resolveDir.

=cut

sub getRoots {
    my $self = shift;
    my $home = $self->getHome();
    my $core = $self->getCore();
    return ($home) if ($core eq $home);
    return ($home, $core);
}

=head2 B<[Public] resolveFile($relative_path)>

    Pro cestu relativni ke koreni (napr. "/assets/javascript/pwe.js" nebo "Pages/x/rb.tmpl")
    vrati koren (s lomitkem), ve kterem soubor existuje - nejdrive web, pak engine. Pokud
    neexistuje nikde, vraci undef. Vysledna absolutni cesta je $koren . $relative_path.

=cut

sub resolveFile {
    my ($self, $rel) = @_;
    return undef unless (defined($rel));
    foreach my $root ($self->getRoots()) {
        return $root if (-f $root . $rel);
    }
    return undef;
}

=head2 B<[Public] resolveDir($relative_path)>

    Totez co resolveFile, ale pro adresar.

=cut

sub resolveDir {
    my ($self, $rel) = @_;
    return undef unless (defined($rel));
    foreach my $root ($self->getRoots()) {
        return $root if (-d $root . $rel);
    }
    return undef;
}

=head2 B<[Public] getModuleRoots($type)>

    Vraci seznam korenu, ve kterych loadery hledaji moduly typu $type (pages | sites | services |
    entities), v poradi priority. Kazdy prvek je { dir => "<koren>/<pwe.<type>_dir>", allowed => ... }:

      - adresar webu (pwe.home): allowed = undef (nacte se vse),
      - adresar enginu (pwe.core, jen pokud se lisi od webu): allowed = hash povolenych nazvu
        podle conf pwe.core_<type> (pole nazvu, nebo retezec "*" = vse -> undef).

    Vychozi hodnoty, kdyz conf klic chybi: core_pages = css, errorPage, systemPage;
    core_sites = Default; core_services = []; core_entities = []. Web tak v conf/web.conf explicitne
    rika, co si z enginu bere, napr. core_services => ['Session', 'DBTable', 'Email'].

=cut

sub getModuleRoots {
    my ($self, $type) = @_;
    my $sub   = $self->getValue('pwe', "${type}_dir", ucfirst($type) . "/");
    my @roots = ({'dir' => $self->getHome() . $sub, 'allowed' => undef});
    my $core  = $self->getCore();
    if ($core ne $self->getHome()) {
        my $list = $self->getValue('pwe', "core_$type", (exists($DEFAULT_CORE{$type}) ? $DEFAULT_CORE{$type} : []));
        my $allowed = undef;
        if (ref($list) eq 'ARRAY') {
            $allowed = {map { $_ => 1 } @{$list}};
        } elsif (defined($list) and $list ne '*') {
            $allowed = {map { $_ => 1 } grep { length } split(/\s*,\s*/, $list)};
        }
        push(@roots, {'dir' => $core . $sub, 'allowed' => $allowed});
    }
    return @roots;
}

=head2 B<[Public] coreVersion()>

    Vraci verzi enginu ze souboru pwe.core/VERSION (prvni radek bez bilych znaku), nebo undef,
    pokud soubor chybi.

=cut

sub coreVersion {
    my $self = shift;
    my $file = $self->getCore() . "VERSION";
    return undef unless (-f $file);
    open(my $fh, '<', $file) or return undef;
    my $line = <$fh>;
    close($fh);
    return undef unless (defined($line));
    $line =~ s/^\s+|\s+$//g;
    return (length($line) ? $line : undef);
}

=head2 B<[Public] checkCoreVersion()>

    Overi pozadavek webu na verzi enginu z conf pwe.require_core (napr. ">=1.2", ">=1.2.3",
    "=1.2" = rada 1.2.x, ">1.0"; bez operatoru plati >=) proti coreVersion(). Vraci undef,
    pokud pozadavek neni nastaven nebo je splnen, jinak chybovy text (pwe.fcgi s nim skonci).

=cut

sub checkCoreVersion {
    my $self = shift;
    my $req  = $self->getValue('pwe', 'require_core', undef);
    return undef unless (defined($req) and length($req));

    my $ver = $self->coreVersion();
    return "Engine PWE nema soubor VERSION (pwe.core = " . $self->getCore() . "), web vyzaduje pwe.require_core $req" unless (defined($ver));

    my ($op, $want) = ($req =~ /^\s*(>=|==|=|>)?\s*v?(\d+(?:\.\d+){0,2})\s*$/) ? (($1 || '>='), $2) : (undef, undef);
    return "Neplatny format pwe.require_core '$req' (ocekavano napr. >=1.2 nebo =1.2.3)" unless (defined($want));

    my $cmp = _cmpVersion($ver, $want);
    my $ok = ($op eq '>') ? ($cmp > 0) : (($op eq '=' or $op eq '==') ? ($cmp == 0) : ($cmp >= 0));
    return undef if ($ok);
    return "Web vyzaduje engine PWE $op$want, k dispozici je $ver (" . $self->getCore() . "VERSION)";
}

# Porovna verze po castech; porovnava se jen tolik casti, kolik ma pozadovana verze
# (1.2 vyhovuje 1.2.5). Vraci -1 / 0 / 1.
sub _cmpVersion {
    my ($have, $want) = @_;
    my @h = split(/\./, $have);
    my @w = split(/\./, $want);
    foreach my $i (0 .. $#w) {
        my $a = (defined($h[$i]) and $h[$i] =~ /^\d+$/) ? $h[$i] : 0;
        my $b = ($w[$i] =~ /^\d+$/) ? $w[$i] : 0;
        return ($a <=> $b) if ($a != $b);
    }
    return 0;
}

1;
