package Libs::Sites;

=head1 NAME

Libs::Sites - loader vzhledu (Sites), fasad nad Libs::Web

=head1 POPIS

    Vzhled = Sites/<X>/<X>.pm. Do stranky se injektuje metodou Site_<X>; resi layouty, vychozi promenne
    sablon a ulozeni messengeru. Hledani, nacitani a volani modulu je spolecne vsem loaderum
    (Libs::Loader); tato trida dodava popis typu, argumenty konstruktoru vzhledu a jeho hooky.

=cut

use strict;
use base qw(Libs::Loader);

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $SERVICES);

# Popis typu modulu pro Libs::Loader (viz jeho POD); konstruktor ho uklada do $self->{'loader'}.
my $TYPE = {
    'kind'     => 'site',
    'store'    => 'sites',
    'root'     => 'Sites',
    'label'    => 'SITE',
    'loading'  => 'loading site',
    'autoexec' => 'autoexec site :',
};

=head2 B<[Public] new($conf,$log,$validate,$dbi,$user,$web,$entities,$services)>

    Konstruktor loaderu vzhledu (Sites). Nacte vsechny vzhledy, injektuje do nich sluzby
    (Service_*) a jine vzhledy (Site_*) a zavola autostart(). Vytvari se po Services, pred Pages.

=cut

sub new {
    my ($class, $conf, $log, $validate, $dbi, $user, $web, $entities, $services) = @_;

    $DBI      = $dbi;
    $LOG      = $log;
    $WEB      = $web;
    $CONF     = $conf;
    $USER     = $user;
    $SERVICES = $services;
    $VALIDATE = $validate;
    $ENTITIES = $entities;

    my $self = {
        'loader'  => $TYPE,
        'sites'   => {},
        'methods' => {},
    };

    bless $self, $class;
    $self->loadSites();
    $self->registerServices();
    $self->registerSites();
    $self->autostarts();
    return $self;
}

=head2 B<[Private] logAs($method,@args)>

    Zavola $LOG->$method(@args). Libs::Loader pres ni zapisuje do logu, aby zaznam nesl balicek
    Libs::Sites (ne Libs::Loader) a platily pro nej filtry logu podle balicku.

=cut

sub logAs {
    my $self   = shift;
    my $method = shift;
    return $LOG->$method(@_);
}

=head2 B<[Private] loaderArguments($site)>

    Argumenty konstruktoru vzhledu: singletony enginu.

=cut

sub loaderArguments {
    my ($self, $site) = @_;
    return ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);
}

=head2 B<[Private] loadSites()>

    Nacte vsechny vzhledy nalezene metodou findSites.

=cut

sub loadSites {
    my $self = shift;
    $self->loadModules($self->findSites());
}

=head2 B<[Private] registerServices()>

    Pro kazdy nacteny vzhled provede injektaz sluzeb (registerService).

=cut

sub registerServices {
    my $self = shift;
    foreach my $page (@{$self->getLoadSitesList()}) {
        $LOG->delay("page_service_register_$page");
        $self->registerService($page);
        $LOG->delay("page_service_register_$page", "Registring dependency for page : $page");
    }
}

=head2 B<[Private] registerSites()>

    Pro kazdy nacteny vzhled provede injektaz jinych vzhledu (registerSite) - vzhled muze
    rozsirovat jiny vzhled (napr. Sites::Shop pouziva Sites::Default).

=cut

sub registerSites {
    my $self = shift;
    foreach my $site (@{$self->getLoadSitesList()}) {
        $LOG->delay("site_register_$site");
        $self->registerSite($site);
        $LOG->delay("site_register_$site", "Registring dependency for site : $site");
    }
}

=head2 B<[Private] autostarts()>

    Zavola autostart() na vsech vzhledech, ktere tuto metodu maji.

=cut

sub autostarts {
    my $self = shift;
    $self->autostartModules();
}

=head2 B<[Public] newRequest()>

    Na zacatku kazdeho requestu zavola newRequest() na vsech vzhledech, ktere ji definuji
    (vola pwe.fcgi po $USER->newRequest).

=cut

sub newRequest {
    my $self = shift;
    foreach my $site (@{$self->getLoadSitesList()}) {
        next unless ($self->isExistSiteMethod($site, 'newRequest'));
        $LOG->delay("site_newRequest_$site");
        $self->callSiteMethod($site, 'newRequest', undef);
        $LOG->delay("site_newRequest_$site", "Register new request $site is completed");
    }
}

=head2 B<[Public] flush()>

    Na konci kazdeho requestu zavola flush() na vsech vzhledech, ktere ji definuji
    (uklid stavu requestu).

=cut

sub flush {
    my $self = shift;
    foreach my $site (@{$self->getLoadSitesList()}) {
        next unless ($self->isExistSiteMethod($site, 'flush'));
        $LOG->delay("site_flush_$site");
        $self->callSiteMethod($site, 'flush', undef);
        $LOG->delay("site_flush_$site", "flush $site is completed");
    }
}

=head2 B<[Private] findSites()>

    Vrati abecedne serazeny seznam adresaru s <Adresar>/<Adresar>.pm ze vsech korenu
    (Libs::Config::getModuleRoots: web, pak engine omezeny na pwe.core_sites); web ma prednost.

=cut

sub findSites {
    my $self = shift;
    return $self->findModules($CONF->getModuleRoots('sites'));
}

=head2 B<[Private] loadSite($site)>

    Nacte modul Sites::<site>::<site>, zavola konstruktor se singletony enginu a ulozi seznam
    verejnych metod. Pri chybe vzhled odregistruje a vrati 0, jinak 1. Nazev musi byt platny
    nazev balicku; modul se nacita pres require souboru a konstruktor se vola jako metoda tridy
    (nazev adresare se nevyhodnocuje jako kod).

=cut

sub loadSite {
    my ($self, $site) = @_;
    return $self->loadModule($site);
}

=head2 B<[Private] registerService($site)>

    Pro kazdou metodu Service_<Nazev> vzhledu zavola tuto metodu s objektem sluzby
    (v abecednim poradi nazvu metod). Neexistujici sluzba = vzhled se odregistruje (a s nim
    pak i stranky, ktere ho vyzaduji).

=cut

sub registerService {
    my ($self, $site) = @_;
    return $self->injectModules($site, 'Service_', $SERVICES, "Site $site: registred service object");
}

=head2 B<[Private] registerSite($site)>

    Pro kazdou metodu Site_<Nazev> vzhledu zavola tuto metodu s objektem jineho vzhledu
    (v abecednim poradi nazvu metod). Neexistujici vzhled = vzhled se odregistruje.

=cut

sub registerSite {
    my ($self, $site) = @_;
    return $self->injectModules($site, 'Site_', $self, "Registred site object");
}

=head2 B<[Private] autostart($site)>

    Pokud ma vzhled metodu autostart(), zavola ji. Vraci 1/0.

=cut

sub autostart {
    my ($self, $site) = @_;
    return $self->autostartModule($site);
}

=head2 B<[Private] callSiteMethod($site,$method,$value)>

    Bezpecne (eval) zavola metodu vzhledu s jednim argumentem. Vraci (1,$navrat) pri uspechu,
    (0,undef) pokud vzhled/metoda neexistuje, (2,undef) pri padu - chyba se zaloguje a posle
    se e-mail report. Vzhled po padu zustava v registru jako TATAZ instance: stranky ji dostaly
    pri startu pres Site_<X> a drzi ji v $WEB, nova instance by k nim nedosla.

=cut

sub callSiteMethod {
    my ($self, $site, $method, $value) = @_;
    return $self->callModuleMethod($site, $method, $value);
}

=head2 B<[Private] unloadSite($site)>

    Odregistruje vzhled (smaze objekt a seznam metod). Pouziva se jen pri startu (vzhled,
    ktery se nenacetl nebo mu chybi zavislost).

=cut

sub unloadSite {
    my ($self, $site) = @_;
    return $self->unloadModule($site);
}

=head2 B<[Public] getLoadSitesList()>

    Vraci referenci na pole nazvu nactenych vzhledu.

=cut

sub getLoadSitesList {
    my $self = shift;
    return $self->getLoadedList();
}

=head2 B<[Public] getSiteObject($site)>

    Vraci instanci vzhledu, nebo undef (a zaloguje chybu), pokud neni nacten.

=cut

sub getSiteObject {
    my ($self, $site) = @_;
    return $self->getModuleObject($site);
}

=head2 B<[Public] isExistSite($site)>

    Vraci 1/0 podle toho, zda je vzhled nacten.

=cut

sub isExistSite {
    my ($self, $site) = @_;
    return $self->isLoaded($site);
}

=head2 B<[Public] isExistSiteMethod($site,$method)>

    Vraci 1/0 podle toho, zda ma nacteny vzhled verejnou metodu $method.

=cut

sub isExistSiteMethod {
    my ($self, $site, $method) = @_;
    return $self->hasModuleMethod($site, $method);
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
    require Libs::Web;
    require Libs::Validate;
    require Libs::Entities;
    require Libs::Services;
    $LOG      = new Libs::Log;
    $CONF     = new Libs::Config;
    $DBI      = new Libs::MyDBI;
    $USER     = new Libs::User;
    $WEB      = new Libs::Web;
    $SERVICES = new Libs::Services;
    $VALIDATE = new Libs::Validate;
    $ENTITIES = new Libs::Entities;
}

1;
