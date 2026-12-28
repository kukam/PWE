package Libs::Entities;

=head1 NAME

Libs::Entities - loader entit (objektovych obalek DB tabulek) a jejich pouziti pri validaci

=head1 POPIS

    Entita = Entities/<X>/<X>.pm dedici z Entities::Entity. Loader drzi jednu sdilenou instanci
    kazde entity (pro validaci a metadata); pro praci s daty se vytvari nove instance pres
    createEntityObject. Bez databaze se zadna entita nenacte (weby bez DB).

    Hledani modulu, kontrola nazvu, nacteni souboru a registr jsou spolecne vsem loaderum
    (Libs::Loader). Entita se lisi tim, ze jeji instance vznika pri kazdem volani
    createEntityObject (sdilena instance v registru je jen jedna z nich) a ze loader nevede
    seznam jejich metod - na ty se pta entity samotne (existsPublicMethodName).

=cut

use strict;
use base qw(Libs::Loader);
use Libs::MyDBI::DAO;    # logValue() pro texty do logu

my ($CONF, $LOG, $VALIDATE, $DBI, $USER, $WEB);

# Popis typu modulu pro Libs::Loader (viz jeho POD); konstruktor ho uklada do $self->{'loader'}.
my $TYPE = {
    'kind'    => 'entity',
    'store'   => 'entities',
    'root'    => 'Entities',
    'label'   => 'ENTITY',
    'loading' => 'loading entity',
};

=head2 B<[Public] new($conf,$log,$validate,$dbi,$user,$web)>

    Konstruktor loaderu entit. Nacte vsechny entity (Entities/<X>/<X>.pm) a pro kazdou vytvori
    jednu sdilenou instanci nad DB poolem 0 (disable_db_pooler), ktera slouzi k validaci
    a ke zjistovani metadat tabulky. Vytvari se pred Services.

=cut

sub new {
    my ($class, $conf, $log, $validate, $dbi, $user, $web) = @_;

    $DBI      = $dbi;
    $LOG      = $log;
    $CONF     = $conf;
    $USER     = $user;
    $WEB      = $web;
    $VALIDATE = $validate;

    my $self = {'loader' => $TYPE, 'entities' => {}};

    bless $self, $class;
    $self->loadEntities();
    return $self;
}

=head2 B<[Private] logAs($method,@args)>

    Zavola $LOG->$method(@args). Libs::Loader pres ni zapisuje do logu, aby zaznam nesl balicek
    Libs::Entities (ne Libs::Loader) a platily pro nej filtry logu podle balicku.

=cut

sub logAs {
    my $self   = shift;
    my $method = shift;
    return $LOG->$method(@_);
}

=head2 B<[Private] loadEntities()>

    Nacte vsechny entity nalezene metodou findEntities.

=cut

sub loadEntities {
    my $self = shift;
    $self->loadModules($self->findEntities());
}

=head2 B<[Private] findEntities()>

    Vrati abecedne serazeny seznam adresaru s <Adresar>/<Adresar>.pm ze vsech korenu
    (Libs::Config::getModuleRoots: web, pak engine omezeny na pwe.core_entities); web ma prednost.

=cut

sub findEntities {
    my $self = shift;
    return $self->findModules($CONF->getModuleRoots('entities'));
}

=head2 B<[Private] validName($entity)>

    Vraci 1, pokud je $entity platny nazev entity - identifikator Perlu (pismena, cislice,
    podtrzitko; nezacina cislici), jinak 0. Nazev se sklada do nazvu tridy a cesty k souboru
    (Entities::<X>::<X>, Entities/<X>/<X>.pm); nic jineho se do nich dostat nesmi.

=cut

sub validName {
    my ($self, $entity) = @_;
    return $self->validModuleName($entity);
}

=head2 B<[Private] loadEntity($entity)>

    Nacte modul Entities::<entity>::<entity> a vytvori sdilenou instanci (viz loadModule). Vraci 1/0.

=cut

sub loadEntity {
    my ($self, $entity) = @_;
    return $self->loadModule($entity);
}

=head2 B<[Private] loadModule($entity)>

    Nacteni entity (prepisuje Libs::Loader::loadModule): nacte soubor modulu a vytvori sdilenou
    instanci (createEntityObject s {disable_db_pooler => 1}). Vraci 1/0. Bez databaze (nebo bez
    tabulky v DAO mape) konstruktor entity selze a entita se nenacte - zaloguje se chyba a entita
    v seznamu nactenych (getLoadEntitiesList) neni. Neplatny nazev (viz validName) vraci 0.

=cut

sub loadModule {
    my ($self, $entity) = @_;

    unless ($self->validName($entity)) {
        $LOG->error("loading entity: invalid entity name");
        return 0;
    }

    return 0 unless ($self->requireModule($entity));

    my $ENTITY = $self->createEntityObject($entity, {disable_db_pooler => 1});

    unless ($ENTITY) {

        # Sdilenou instanci se nepodarilo vytvorit: entita neni nactena (ani v seznamu).
        $self->unloadEntity($entity);
        return 0;
    }

    $self->{'entities'}->{$entity} = $ENTITY;

    $LOG->debug("Loading entity: $entity [ OK ]");
    return 1;
}

=head2 B<[Public] createEntityObject($entity,$opts)>

    Vytvori NOVOU instanci entity (DAO objekt nad vlastnim spojenim z poolu):

      createEntityObject('User')                                  - prazdny radek (pro INSERT)
      createEntityObject('User', $id)                             - nacte radek podle primarniho klice
      createEntityObject('User', {where => "sid = ?", conds => [$sid]}) - nacte radek podle podminky
      createEntityObject('User', {disable_db_pooler => 1})        - sdilene spojeni (pool 0)

    Pri chybe konstruktoru vraci undef a zaloguje chybu; nactena entita pritom zustava
    registrovana (chyba jedne instance nesmi vyradit entitu pro cely proces). Objekt se po
    skonceni (DESTROY) sam uvolni z poolu, drzte ho proto jen v lokalni promenne.

    $entity musi byt nazev entity - identifikator (pismena, cislice, podtrzitko). Jiny retezec
    vraci undef; nazev se nikdy nevykonava jako kod, presto do nej nepatri hodnota z requestu.

=cut

sub createEntityObject {
    my ($self, $entity, $opts) = @_;

    unless ($self->validName($entity)) {
        $LOG->error("loading entity: invalid entity name");
        return undef;
    }

    my $ENTITY = undef;
    my $class  = "Entities::${entity}::${entity}";

    $LOG->delay("create_entity_object_$entity");
    eval { local $SIG{__DIE__} = 'DEFAULT'; $ENTITY = $class->new($CONF, $LOG, $VALIDATE, $DBI, $USER, $WEB, $opts); };
    if ($@ or !$ENTITY) {
        chomp($@);
        $LOG->error("$@");
        $LOG->error("loading entity: failed construction of $entity [ FAILED ]");
        return undef;
    }
    $LOG->delay("create_entity_object_$entity", "Create entity : $entity");

    return $ENTITY;
}

=head2 B<[Private] unloadEntity($entity)>

    Odregistruje entitu (smaze sdilenou instanci).

=cut

sub unloadEntity {
    my ($self, $entity) = @_;
    return $self->unloadModule($entity);
}

=head2 B<[Private] unloadModule($entity)>

    Odregistrovani entity (prepisuje Libs::Loader::unloadModule): loader entit nevede seznam
    metod, maze se jen sdilena instance. Nedefinovany nazev se ignoruje.

=cut

sub unloadModule {
    my ($self, $entity) = @_;

    return unless (defined($entity));

    delete $self->{'entities'}->{$entity};

    $LOG->info("Unloading entity: " . ($self->validName($entity) ? $entity : "(invalid name)") . " [ OK ]");
}

=head2 B<[Private] validate([ 'Entities::<entity>::<sloupec>[::<primaryID>]', $error_key, $value ])>

    Validace hodnoty sloupcem entity (pouziva Libs::Pages pro atributy 'validate', 'unique'
    a 'rules'). Bez primaryID pouzije sdilenou instanci s vypnutou kontrolou unikatnosti;
    s primaryID (neprazdne, jine nez 0) nacte dany radek (UPDATE), s primaryID = 0 nebo prazdnym
    vytvori prazdny (INSERT) - v obou pripadech se po uspesnem setteru kontroluje i unikatnost
    hodnoty v tabulce (CheckUniqueValue; u nacteneho radku s vyjimkou jeho samotneho). Vraci
    undef (OK), "error_validate_unique__<key>" pri duplicite, "error_validate__<key>" pri
    neplatne hodnote, nebo "Internal_error-...".

    Vyjimka v setteru entity proces neshodi: zaloguje se, odesle se hlaseni chyby a vraci se
    "Internal_error-entity_crashed:<entity>:<sloupec>"; entita zustava nactena. Kdyz se instanci
    nepodari vytvorit, vraci "Internal_error-entity_create_failed:<entity>".

    U sdilene instance rozhoduje jen jeji vlastni seznam chyb (getErrorList) - chyba posledni
    operace na sdilenem spojeni pool 0 (napr. z jineho dotazu) platnou hodnotu neznehodnoti.

=cut

sub validate {
    my $self = shift;
    my @args = (@{$_[0]});

    # Limit 4: prazdny primarni klic na konci ("Entities::User::email::") zustava definovany (novy
    # radek s kontrolou unikatnosti) - bez limitu ho split zahodil a kontrola se preskocila.
    my ($root, $entity, $method, $primaryID) = split(/\:\:/, $args[0], 4);

    unless ($self->isExistEntity($entity)) {
        $LOG->error("Entities:" . Libs::MyDBI::DAO::logValue($entity) . " not exists!");
        return "Internal_error-entity_not_exist:$entity";
    }

    my $ENTITY = undef;
    my $shared = (defined($primaryID) ? 0 : 1);

    if ($shared) {
        $ENTITY = $self->getEntityObject($entity);
        $ENTITY->clearAllMethod();
        $ENTITY->setUniqueCheckValue(0);
    } elsif ($primaryID =~ /^-/) {
        return "Internal_error-unknown-primaryID";
    } elsif (length($primaryID) and ($primaryID !~ /^0+$/)) {

        # Primarni klic nemusi byt cislo (UUID, kod) - porovnava se jako retezec.
        $ENTITY = $self->createEntityObject($entity, $primaryID);
    } else {
        $ENTITY = $self->createEntityObject($entity);
    }

    unless ($ENTITY) {
        $LOG->error("Entities:$entity object was not created!");
        return "Internal_error-entity_create_failed:$entity";
    }

    unless ($ENTITY->existsPublicMethodName($method)) {
        $LOG->error("Entities:$entity method:" . Libs::MyDBI::DAO::logValue($method) . " not exists!");
        return "Internal_error-entity`s_name_not_exist:$entity:$method";
    }

    my $error = $args[1];

    splice(@args, 0, 2);

    eval { local $SIG{__DIE__} = 'DEFAULT'; $ENTITY->$method(@args); };

    if ($@) {
        chomp($@);
        my $error = $@;
        $LOG->error($error);
        $LOG->error("ENTITY : $entity [ CRASHED ]");

        # Entita zustava nactena (nikdo by ji znovu nenacetl) a vyjimka se dal nesiri: validace bezi
        # mimo eval volani stranky a neodchycena vyjimka by ukoncila cely proces enginu.
        eval { local $SIG{__DIE__} = 'DEFAULT'; $ENTITY->clearAllMethod(); };
        eval { local $SIG{__DIE__} = 'DEFAULT'; $LOG->sendErrorReport("ENTITY", $entity, $method, $error); };
        return "Internal_error-entity_crashed:$entity:$method";
    }

    # Atribut 'unique' (instance s primaryID): setter sam unikatnost nekontroluje, tu overuje az
    # flush(). Validace nic nezapisuje, proto se kontrola vola primo.
    if (!$shared and (@{$ENTITY->getErrorList()} == 0)) {
        eval { local $SIG{__DIE__} = 'DEFAULT'; $ENTITY->CheckUniqueValue($method, "Libs::Entities::validate", $ENTITY->getValue($method, 'value')); };
        if ($@) {
            chomp($@);
            $LOG->error("Entities:$entity method:$method unique check failed: $@");
        }
    }

    my $unique_error = $ENTITY->existsUniqueError();

    # Sdilena instance sedi na spojeni pool 0: jeho chyba (error()) patri jinemu dotazu, ne teto hodnote.
    my $entity_error = ($shared ? ((@{$ENTITY->getErrorList()} > 0) ? 1 : 0) : $ENTITY->error());

    $ENTITY->clearAllMethod();

    return ($unique_error ? "error_validate_unique__" . $error : ($entity_error ? "error_validate__" . $error : undef));
}

=head2 B<[Public] getEntityObject($entity)>

    Vraci SDILENOU instanci entity (pool 0). Nepouzivejte ji pro zapis - je spolecna pro
    cely proces; pro praci s daty pouzijte createEntityObject. Pri nezname entite vraci {}.

=cut

sub getEntityObject {
    my ($self, $entity) = @_;
    return $self->getModuleObject($entity);
}

=head2 B<[Private] unknownModule($entity)>

    Dotaz na sdilenou instanci entity, ktera neni nactena (prepisuje Libs::Loader::unknownModule):
    zaloguje chybu a vraci {} - volajici, ktery vysledek rovnou pouzije jako hash, neskonci vyjimkou.

=cut

sub unknownModule {
    my ($self, $entity) = @_;
    $LOG->error("Unknown entity $entity !");
    return {};
}

=head2 B<[Public] getLoadEntitiesList()>

    Vraci referenci na pole nazvu nactenych entit.

=cut

sub getLoadEntitiesList {
    my $self = shift;
    return $self->getLoadedList();
}

=head2 B<[Private] getEntitiesResourceBundleDir()>

    Vraci referenci na pole relativnich cest adresaru vsech nactenych entit
    (napr. ['Entities/MailQueue/', ...]) - jejich rb*.tmpl se pridavaji do kazde stranky.

=cut

sub getEntitiesResourceBundleDir {
    my $self    = shift;
    my $result  = [];
    my $ent_dir = $CONF->getValue("pwe", "entities_dir", "Entities/");    # stejna vychozi hodnota jako Libs::Config::getModuleRoots
    foreach my $ent_name (@{$self->getLoadEntitiesList()}) {
        push(@{$result}, "$ent_dir$ent_name/");
    }
    return $result;
}

=head2 B<[Public] isExistEntity($entity)>

    Vraci 1/0 podle toho, zda je entita nactena.

=cut

sub isExistEntity {
    my ($self, $entity) = @_;
    return $self->isLoaded($entity);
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
    $LOG      = new Libs::Log;
    $CONF     = new Libs::Config;
    $DBI      = new Libs::MyDBI;
    $USER     = new Libs::User;
    $WEB      = new Libs::Web;
    $VALIDATE = new Libs::Validate;
}

1;
