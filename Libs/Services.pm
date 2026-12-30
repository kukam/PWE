package Libs::Services;

=head1 NAME

Libs::Services - loader sluzeb (Services), singletonu s business logikou

=head1 POPIS

    Sluzba = Services/<X>/<X>.pm. Do stranek a vzhledu se injektuje metodou Service_<X>; muze
    definovat hooky autostart(), newRequest() a flush(). Hledani, nacitani a volani modulu je
    spolecne vsem loaderum (Libs::Loader); tato trida dodava popis typu, argumenty konstruktoru
    sluzby a jeji hooky.

=cut

use strict;
use base qw(Libs::Loader);

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

# Popis typu modulu pro Libs::Loader (viz jeho POD); konstruktor ho uklada do $self->{'loader'}.
my $TYPE = {
    'kind'     => 'service',
    'store'    => 'services',
    'root'     => 'Services',
    'label'    => 'SERVICE',
    'loading'  => 'loading service',
    'autoexec' => 'autoexec service :',
};

=head2 B<[Public] new($conf,$log,$validate,$dbi,$user,$web,$entities)>

    Konstruktor loaderu sluzeb (Services). Nacte vsechny sluzby, injektuje mezi nimi zavislosti
    (Service_*) a zavola autostart(). Sluzby jsou singletony zijici po celou dobu procesu.

=cut

sub new {
    my ($class, $conf, $log, $validate, $dbi, $user, $web, $entities) = @_;

    $DBI      = $dbi;
    $LOG      = $log;
    $WEB      = $web;
    $CONF     = $conf;
    $USER     = $user;
    $VALIDATE = $validate;
    $ENTITIES = $entities;

    my $self = {
        'loader'   => $TYPE,
        'services' => {},
        'methods'  => {},
    };

    bless $self, $class;
    $self->loadServices();
    $self->registerServices();
    $self->autostarts();
    return $self;
}

=head2 B<[Private] logAs($method,@args)>

    Zavola $LOG->$method(@args). Libs::Loader pres ni zapisuje do logu, aby zaznam nesl balicek
    Libs::Services (ne Libs::Loader) a platily pro nej filtry logu podle balicku.

=cut

sub logAs {
    my $self   = shift;
    my $method = shift;
    return $LOG->$method(@_);
}

=head2 B<[Private] loaderArguments($service)>

    Argumenty konstruktoru sluzby: singletony enginu.

=cut

sub loaderArguments {
    my ($self, $service) = @_;
    return ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);
}

=head2 B<[Private] loadServices()>

    Nacte vsechny sluzby nalezene metodou findServices.

=cut

sub loadServices {
    my $self = shift;
    $self->loadModules($self->findServices());
}

=head2 B<[Private] registerServices()>

    Pro kazdou nactenou sluzbu provede injektaz ostatnich sluzeb (registerService).
    Poradi nacitani i injektaze je abecedni; injektaz probiha az po nacteni vsech sluzeb.

=cut

sub registerServices {
    my $self = shift;
    foreach my $service (sort @{$self->getLoadServicesList()}) {
        $LOG->delay("service_register_$service");
        $self->registerService($service);
        $LOG->delay("service_register_$service", "Registring dependency for service : $service");
    }
}

=head2 B<[Private] autostarts()>

    Zavola autostart() na vsech sluzbach, ktere tuto metodu maji.

=cut

sub autostarts {
    my $self = shift;
    $self->autostartModules();
}

=head2 B<[Public] newRequest()>

    Na zacatku kazdeho requestu zavola newRequest() na vsech sluzbach, ktere ji definuji
    (napr. Services::UserAccount zde nacita session a nastavuje skupiny uzivatele).

=cut

sub newRequest {
    my $self = shift;
    foreach my $service (@{$self->getLoadServicesList()}) {
        next unless ($self->isExistServiceMethod($service, 'newRequest'));
        $self->callServiceMethod($service, 'newRequest', undef);
    }
}

=head2 B<[Public] flush()>

    Na konci kazdeho requestu zavola flush() na vsech sluzbach, ktere ji definuji
    (napr. Services::Session zde uklada session do DB).

=cut

sub flush {
    my $self = shift;
    foreach my $service (@{$self->getLoadServicesList()}) {
        next unless ($self->isExistServiceMethod($service, 'flush'));
        $self->callServiceMethod($service, 'flush', undef);
    }
}

=head2 B<[Private] findServices()>

    Vrati abecedne serazeny seznam adresaru s <Adresar>/<Adresar>.pm ze vsech korenu
    (Libs::Config::getModuleRoots: web, pak engine omezeny na pwe.core_services); web ma prednost.

=cut

sub findServices {
    my $self = shift;
    return $self->findModules($CONF->getModuleRoots('services'));
}

=head2 B<[Private] loadService($service)>

    Nacte modul Services::<service>::<service>, zavola konstruktor se singletony enginu
    a ulozi seznam verejnych metod. Pri chybe sluzbu odregistruje a vrati 0, jinak 1.
    Nazev musi byt platny nazev balicku; modul se nacita pres require souboru a konstruktor
    se vola jako metoda tridy (nazev adresare se nevyhodnocuje jako kod).

=cut

sub loadService {
    my ($self, $service) = @_;
    return $self->loadModule($service);
}

=head2 B<[Private] registerService($service)>

    Pro kazdou metodu Service_<Nazev> sluzby zavola tuto metodu s objektem jine sluzby.
    Neexistujici zavislost = sluzba se odregistruje.

=cut

sub registerService {
    my ($self, $service) = @_;
    return $self->injectModules($service, 'Service_', $self, "Service $service: registred service object");
}

=head2 B<[Private] autostart($service)>

    Pokud ma sluzba metodu autostart(), zavola ji. Vraci 1/0.

=cut

sub autostart {
    my ($self, $service) = @_;
    return $self->autostartModule($service);
}

=head2 B<[Private] callServiceMethod($service,$method,$value)>

    Bezpecne (eval) zavola metodu sluzby s jednim argumentem. Vraci (1,$navrat) pri uspechu,
    (0,undef) pokud sluzba/metoda neexistuje, (2,undef) pri padu - chyba se zaloguje a posle
    se e-mail report.

    Sluzba po padu zustava v registru jako TATAZ instance. Stranky, vzhledy a ostatni sluzby
    ji dostaly pri startu pres Service_<X> a drzi ji ve svych promennych; nova instance by
    dostavala newRequest()/flush() od enginu, zatimco kod webu by dal pracoval se starou,
    kterou uz nikdo necisti (data jednoho navstevnika by videli dalsi).

=cut

sub callServiceMethod {
    my ($self, $service, $method, $value) = @_;
    return $self->callModuleMethod($service, $method, $value);
}

=head2 B<[Private] unloadService($service)>

    Odregistruje sluzbu (smaze objekt a seznam metod). Pouziva se jen pri startu (sluzba,
    ktera se nenacetla nebo ji chybi zavislost).

=cut

sub unloadService {
    my ($self, $service) = @_;
    return $self->unloadModule($service);
}

=head2 B<[Private] validate([ 'Services::<service>::<metoda>', $error_key, $value, @args ])>

    Zavola validacni metodu sluzby (z pravidel 'rules'). Definovany navrat = OK (undef),
    undef = chyba -> vraci $error_key. Pri padu metody zaloguje, posle report a die; sluzba
    zustava nactena (tataz instance, viz callServiceMethod). Libs::Pages::callPageFunc
    vyjimku odchyti a request skonci kodem 500.

=cut

sub validate {
    my $self = shift;
    my @args = (@{$_[0]});

    my ($root, $service, $method) = split(/\:\:/, $args[0]);

    unless ($self->isExistServiceMethod($service, $method)) {
        $LOG->error("Method name:$method, service:$service not exists!");
        return "Internal_error-service`s_method_not_exist:$service:$method";
    }

    my $SERVICE = $self->getServiceObject($service);
    my $error   = $args[1];
    my $result  = undef;

    splice(@args, 0, 2);

    eval { local $SIG{__DIE__} = 'DEFAULT'; $result = $SERVICE->$method(@args); };

    if ($@) {
        chomp($@);
        my $error = $@;
        $LOG->error($error);
        $LOG->error("SERVICE : $service [ CRASHED ]");
        $LOG->sendErrorReport("SERVICE", $service, $method, $error);
        die "Internal error, unknown method service:$service, method:$method\n";
    }

    return $error unless (defined($result));
    return undef;
}

=head2 B<[Public] getLoadServicesList()>

    Vraci referenci na pole nazvu nactenych sluzeb.

=cut

sub getLoadServicesList {
    my $self = shift;
    return $self->getLoadedList();
}

=head2 B<[Public] getServiceObject($service)>

    Vraci instanci sluzby, nebo undef (a zaloguje chybu), pokud neni nactena.

=cut

sub getServiceObject {
    my ($self, $service) = @_;
    return $self->getModuleObject($service);
}

=head2 B<[Public] isExistService($service)>

    Vraci 1/0 podle toho, zda je sluzba nactena.

=cut

sub isExistService {
    my ($self, $service) = @_;
    return $self->isLoaded($service);
}

=head2 B<[Public] isExistServiceMethod($service,$method)>

    Vraci 1/0 podle toho, zda ma nactena sluzba verejnou metodu $method.

=cut

sub isExistServiceMethod {
    my ($self, $service, $method) = @_;
    return $self->hasModuleMethod($service, $method);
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
    $LOG      = new Libs::Log;
    $CONF     = new Libs::Config;
    $DBI      = new Libs::MyDBI;
    $USER     = new Libs::User;
    $WEB      = new Libs::Web;
    $VALIDATE = new Libs::Validate;
    $ENTITIES = new Libs::Entities;
}

1;
