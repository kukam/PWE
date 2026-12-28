package Libs::Loader;

=head1 NAME

Libs::Loader - spolecny zaklad loaderu modulu webu (Libs::Pages, Libs::Sites, Libs::Services, Libs::Entities)

=head1 POPIS

    Vsechny ctyri loadery delaji totez: najdou moduly <Typ>/<X>/<X>.pm ve webu a v enginu, nactou
    je, drzi jejich objekty v registru, predavaji jim zavislosti (Service_<X>, Site_<X>) a volaji
    jejich metody tak, aby pad modulu neshodil proces. Tato trida drzi spolecnou cast; loader typu
    je jeji potomek a dodava jen to, cim se typ lisi.

    Trida nema vlastni stav ani globalni promenne. Singletony enginu ($CONF, $LOG, ...) drzi
    potomek ve svych promennych a predava je argumentem nebo metodou logAs.

=head1 CO DODAVA POTOMEK

    $self->{'loader'}         popis typu modulu - konstantni hash, viz nize; potomek ho uklada
                              v konstruktoru spolu s registrem ($self->{<store>} = {})
    logAs($metoda,@args)      zavola $LOG->$metoda(@args); musi byt definovana v balicku potomka
    loaderArguments($name)    argumenty konstruktoru modulu (jen typy nacitane metodou loadModule)

    Popis typu (priklad pro stranky):

      kind     => 'page'             nazev typu v textech logu a v klicich mereni casu
      store    => 'pages'            klic v $self s registrem objektu: $self->{'pages'}->{<X>}
      root     => 'Pages'            zacatek nazvu balicku a adresar modulu: Pages::<X>::<X>, Pages/<X>/<X>.pm
      label    => 'PAGE'             oznaceni typu v zaznamu o padu a v e-mailovem reportu
      loading  => 'Loading page'     zacatek textu chyb pri nacitani
      autoexec => 'autoexec page:'   zacatek zaznamu o volani autostart()

    Seznam verejnych metod modulu je v $self->{'methods'}->{<X>}->{<metoda>} (jen typy nacitane
    metodou loadModule; entity ho nemaji).

    Chovani, ktere se u typu lisi, meni potomek prepsanim obecne metody:

      loadModule($name)                 entity: instance vznika pres createEntityObject
      unloadModule($name)               stranka: maze i cesty resource bundlu
      moduleCrashed($name,$method,$e)   stranka: odregistrovat, poslat report, nacist znovu
      unknownModule($name)              entita: vraci {} misto undef

    Verejna jmena jednotlivych loaderu (loadPage, isExistService, getSiteObject, ...) jsou tenke
    obalky nad obecnymi metodami teto tridy; jejich signatury a navratove hodnoty se nemeni.

    Metody volane pri kazdem requestu (isLoaded, hasModuleMethod, getModuleObject,
    peekModuleObject, callModuleMethod) ctou registr primo: adresare se prochazeji a tridy zkoumaji
    (Class::Inspector) jen pri nacitani modulu. Proti stavu pred zavedenim spolecne tridy stoji
    request navic jen volani obalky potomka a metody logAs (jednotky mikrosekund).

=head1 ZAZNAMY V LOGU

    Libs::Log zapisuje ke kazdemu zaznamu balicek a radek volajiciho a podle balicku funguji
    filtry log.filter_list a log.exclude_list. Tato trida proto nikdy nevola $LOG primo: zapisuje
    metodou logAs potomka, takze zaznam nese balicek potomka (Libs::Pages, ne Libs::Loader)
    a filtry plati stejne jako pred zavedenim spolecne tridy.

=cut

use strict;
use Class::Inspector;

=head2 B<[Public] TIMEOUT_ERROR()>

    Vraci zacatek textu vyjimky, kterou engine ukonci akci bezici dele, nez dovoluje conf
    pwe.request_timeout nebo atribut stranky timeout (pwe.fcgi, request_timeout).

=cut

sub TIMEOUT_ERROR {
    return "Request timeout: ";
}

=head2 B<[Private] findModules(@roots)>

    Vrati abecedne serazeny seznam adresaru s <Adresar>/<Adresar>.pm ze vsech korenu
    (Libs::Config::getModuleRoots: nejdrive web, pak engine omezeny na pwe.core_<typ>).
    Stejny nazev ve webu i v enginu = modul webu (engine se preskoci). Jine adresare a soubory
    se ignoruji bez zaznamu v logu (konvence nazvu je striktni).

=cut

sub findModules {
    my ($self, @roots) = @_;
    my (@names, %seen);
    foreach my $root (@roots) {
        opendir(my $dh, $root->{'dir'}) or next;
        foreach my $name (readdir($dh)) {
            next if ($name =~ /^\./ or $seen{$name});
            next unless (-d "$root->{'dir'}/$name" and -f "$root->{'dir'}/$name/$name.pm");
            next if ($root->{'allowed'} and !$root->{'allowed'}->{$name});
            $seen{$name} = 1;
            push(@names, $name);
        }
        closedir($dh);
    }
    @names = sort { $a cmp $b } @names;
    return @names;
}

=head2 B<[Private] validModuleName($name)>

    Vraci 1, pokud je $name platny nazev modulu - identifikator Perlu (pismena, cislice,
    podtrzitko; nezacina cislici), jinak 0. Nazev se sklada do nazvu tridy a cesty k souboru
    (<Typ>::<X>::<X>, <Typ>/<X>/<X>.pm); nic jineho se do nich dostat nesmi.

=cut

sub validModuleName {
    my ($self, $name) = @_;
    return ((defined($name) and !ref($name) and ($name =~ /\A[A-Za-z_][A-Za-z0-9_]*\z/)) ? 1 : 0);
}

=head2 B<[Private] requireModule($name)>

    Nacte soubor modulu <Typ>/<name>/<name>.pm (require s cestou k souboru - nazev se nikdy
    nevyhodnocuje jako kod). Pri chybe ji zaloguje a vraci 0, jinak 1. Opakovane volani uz
    nacteny modul znovu nekompiluje (%INC).

=cut

sub requireModule {
    my ($self, $name) = @_;
    my $T = $self->{'loader'};

    return 1 if (eval { local $SIG{__DIE__} = 'DEFAULT'; require "$T->{'root'}/$name/$name.pm"; 1 });

    my $error = $@;
    chomp($error);
    $self->logAs('error', "$error");
    $self->logAs('error', "$T->{'loading'}: failed to load $name");
    return 0;
}

=head2 B<[Private] loadModules(@names)>

    Nacte vsechny uvedene moduly (loadModule) v zadanem poradi.

=cut

sub loadModules {
    my ($self, @names) = @_;
    my $kind = $self->{'loader'}->{'kind'};
    foreach my $name (@names) {
        $self->logAs('delay', "${kind}_name_$name");
        $self->loadModule($name);
        $self->logAs('delay', "${kind}_name_$name", "Loaded $kind $name");
    }
}

=head2 B<[Private] loadModule($name)>

    Nacte modul <Typ>::<name>::<name>: overi nazev, nacte soubor (requireModule), zavola
    konstruktor s argumenty z loaderArguments($name), objekt ulozi do registru a z Class::Inspector
    ulozi seznam verejnych metod. Konstruktor se vola jako metoda tridy. Pri jakekoli chybe ji
    zaloguje, modul odregistruje a vrati 0, jinak 1.

=cut

sub loadModule {
    my ($self, $name) = @_;
    my $T = $self->{'loader'};

    unless ($self->validModuleName($name)) {
        $self->logAs('error', "$T->{'loading'}: invalid $T->{'kind'} name (must be a package name) [ SKIPPED ]");
        return 0;
    }

    return 0 unless ($self->requireModule($name));

    my $class  = "$T->{'root'}::${name}::${name}";
    my @args   = $self->loaderArguments($name);
    my $object = eval { local $SIG{__DIE__} = 'DEFAULT'; $class->new(@args); };
    my $error  = $@;
    $self->{$T->{'store'}}->{$name} = $object if (!$error and ref($object));

    if ($error or !$self->isLoaded($name)) {
        chomp($error);
        $self->logAs('error', "$error");
        $self->logAs('error', "$T->{'loading'}: failed construction of $name [ FAILED ]");
        $self->unloadModule($name);
        return 0;
    }

    # SET METHOD LIST
    foreach my $method (@{Class::Inspector->methods($class, 'full', 'public') || []}) {
        $method =~ s/.*\:\://;
        $self->{'methods'}->{$name}->{$method} = 1;
    }

    $self->logAs('debug', "Loading $T->{'kind'}: $name [ OK ]");

    return 1;
}

=head2 B<[Private] unloadModule($name)>

    Odregistruje modul: smaze objekt a seznam metod. Zkompilovany kod modulu v pameti zustava
    (perl ho neumi uvolnit).

=cut

sub unloadModule {
    my ($self, $name) = @_;
    my $T = $self->{'loader'};

    delete $self->{$T->{'store'}}->{$name};
    delete $self->{'methods'}->{$name};

    $self->logAs('info', "Unloading $T->{'kind'}: $name [ OK ]");
}

=head2 B<[Private] injectModules($name,$prefix,$registry,$missing)>

    Predani zavislosti (dependency injection): pro kazdou verejnou metodu modulu $name
    pojmenovanou <prefix><X> (Service_<X>, Site_<X>) zavola tuto metodu s objektem modulu <X>
    z loaderu $registry (loader sluzeb nebo vzhledu, muze to byt i $self). Metody se volaji
    v abecednim poradi. Kdyz modul <X> v $registry neni, zaloguje chybu "$missing <X> not exist!"
    a modul $name odregistruje.

    Vraci 1, kdyz modul $name po predani zavislosti zustava nacteny, jinak 0.

=cut

sub injectModules {
    my ($self, $name, $prefix, $registry, $missing) = @_;

    return 0 unless ($self->isLoaded($name));

    foreach my $method (sort keys %{$self->{'methods'}->{$name}}) {
        next unless ($method =~ /^\Q$prefix\E(\S+)$/);
        my $dependency = $1;
        if ($registry->isLoaded($dependency)) {
            $self->callModuleMethod($name, $method, $registry->getModuleObject($dependency));
        } else {
            $self->logAs('error', "$missing $dependency not exist!");
            $self->unloadModule($name);
            return 0;
        }
    }

    return $self->isLoaded($name);
}

=head2 B<[Private] autostartModules()>

    Zavola autostart() na vsech nactenych modulech, ktere tuto metodu maji.

=cut

sub autostartModules {
    my $self = shift;
    my $kind = $self->{'loader'}->{'kind'};
    foreach my $name (@{$self->getLoadedList()}) {
        $self->logAs('delay', "${kind}_autostart_$name");
        $self->autostartModule($name);
        $self->logAs('delay', "${kind}_autostart_$name", "Autostarting $name is completed");
    }
}

=head2 B<[Private] autostartModule($name)>

    Pokud ma modul metodu autostart(), zavola ji. Vraci 1, pokud se volalo, jinak 0.

=cut

sub autostartModule {
    my ($self, $name) = @_;

    return 0 unless ($self->hasModuleMethod($name, "autostart"));

    $self->logAs('info', $self->{'loader'}->{'autoexec'} . "$name method:autostart");
    $self->callModuleMethod($name, "autostart");
    return 1;
}

=head2 B<[Private] callModuleMethod($name,$method,$value)>

    Bezpecne (eval) zavola verejnou metodu modulu s jednim argumentem. Vraci dvojici:

      (1, $navrat)   metoda probehla
      (0, undef)     modul neni nacteny nebo metodu nema
      (2, undef)     metoda skoncila vyjimkou - chyba se zaloguje a zavola se moduleCrashed()

=cut

sub callModuleMethod {
    my ($self, $name, $method, $value) = @_;

    my $T       = $self->{'loader'};
    my $object  = $self->{$T->{'store'}}->{$name};
    my $methods = $self->{'methods'}->{$name};
    my $return  = undef;

    return (0, undef) unless (defined($object) and defined($methods) and defined($methods->{$method}));

    $self->logAs('delay', "$T->{'kind'}_namemethod_$name");
    eval { local $SIG{__DIE__} = 'DEFAULT'; $return = $object->$method($value); };
    my $error = $@;
    alarm(0) if ($error and index($error, TIMEOUT_ERROR()) == 0);    # akce skoncila, limit doby uz nema co hlidat
    $self->logAs('delay', "$T->{'kind'}_namemethod_$name", "Called $T->{'kind'} method, $T->{'kind'}:$name method: $method");

    if ($error) {
        chomp($error);
        $self->logAs('error', $error);
        $self->logAs('error', "$T->{'label'} : $name METHOD: $method [ CRASHED ]");
        $self->moduleCrashed($name, $method, $error);
        return (2, undef);
    }

    return (1, $return);
}

=head2 B<[Private] moduleCrashed($name,$method,$error)>

    Co se stane po padu metody modulu (vola callModuleMethod po zapsani chyby do logu): posle
    e-mailovy report. Modul zustava v registru jako TATAZ instance - ostatni moduly ji dostaly
    pri startu pres Service_<X> / Site_<X> a drzi ji ve svych promennych; nova instance by
    dostavala volani od enginu, zatimco kod webu by dal pracoval se starou.

=cut

sub moduleCrashed {
    my ($self, $name, $method, $error) = @_;
    $self->logAs('sendErrorReport', $self->{'loader'}->{'label'}, $name, $method, $error);
}

=head2 B<[Private] getLoadedList()>

    Vraci referenci na pole nazvu nactenych modulu (v poradi hashe, ne abecedne).

=cut

sub getLoadedList {
    my $self = shift;
    return [keys %{$self->{$self->{'loader'}->{'store'}}}];
}

=head2 B<[Private] getModuleObject($name)>

    Vraci instanci nacteneho modulu; pro neznamy modul to, co vrati unknownModule($name).

=cut

sub getModuleObject {
    my ($self, $name) = @_;
    my $object = $self->{$self->{'loader'}->{'store'}}->{$name};
    return $object if (defined($object));
    return $self->unknownModule($name);
}

=head2 B<[Private] peekModuleObject($name)>

    Vraci instanci nacteneho modulu, pro neznamy modul undef bez zaznamu v logu. Pro dotazy na
    modul, jehoz nazev prisel z requestu (neexistujici stranka je chyba klienta, ne aplikace).

=cut

sub peekModuleObject {
    my ($self, $name) = @_;
    return undef unless (defined($name) and !ref($name));
    return $self->{$self->{'loader'}->{'store'}}->{$name};
}

=head2 B<[Private] unknownModule($name)>

    Dotaz na objekt modulu, ktery neni nacteny: zaloguje chybu a vraci undef.

=cut

sub unknownModule {
    my ($self, $name) = @_;
    $self->logAs('error', "Unknown " . $self->{'loader'}->{'kind'} . " " . (defined($name) ? $name : '(undef)') . " !");
    return undef;
}

=head2 B<[Private] isLoaded($name)>

    Vraci 1/0 podle toho, zda je modul nacteny.

=cut

sub isLoaded {
    my ($self, $name) = @_;
    return 1 if (defined($self->{$self->{'loader'}->{'store'}}->{$name}));
    return 0;
}

=head2 B<[Private] hasModuleMethod($name,$method)>

    Vraci 1/0 podle toho, zda ma nacteny modul verejnou metodu $method (seznam z Class::Inspector
    ulozeny pri nacteni - pri requestu se trida neprochazi).

=cut

sub hasModuleMethod {
    my ($self, $name, $method) = @_;
    return 0 if (!defined($self->{$self->{'loader'}->{'store'}}->{$name}));
    return 0 if (!defined($self->{'methods'}->{$name}));
    return 0 if (!defined($self->{'methods'}->{$name}->{$method}));
    return 1;
}

1;
