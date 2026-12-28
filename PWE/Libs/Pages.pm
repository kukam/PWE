package Libs::Pages;

=head1 NAME

Libs::Pages - loader stranek, routing (callPageFunc), kontrola prav a deklarativni validace vstupu

=head1 POPIS

    Stranka = Pages/<X>/<X>.pm, package Pages::<X>::<X>. Loader ji nacte, injektuje Site_*/Service_*
    zavislosti, zaregistruje resource bundly a pri requestu zavola funkci registrovanou v $self->{'func'}.
    Pred funkci probehne kontrola metody requestu (atribut method), prav (access, func), tokenu
    proti CSRF (atribut csrf, conf http.csrf_check) a validace podle atributu
    replace/defined/validate/rules/exist/unique.
    Pad metody stranky i vyjimka pri kontrole prav a validaci se izoluje (eval), stranka se znovu
    nacte a klient dostane 500 - proces enginu bezi dal.

    Hledani, nacitani a volani modulu je spolecne vsem loaderum (Libs::Loader). Stranka se lisi
    tim, ze jeji konstruktor dostava navic pripravenou strukturu $self, ze se po padu znovu nacita
    (nova instance) a ze ma resource bundly.

=head1 ATRIBUTY STRANKY PRO DISPATCH

    $self->{'func'}->{'save'}     = [];              # akce volatelna z requestu (pole skupin = prava)
    $self->{'method'}->{'save'}   = ['POST'];        # povolene metody HTTP; jina = 405 + hlavicka Allow
                                                     # (HEAD se bere jako GET; bez atributu vsechny zname)
    $self->{'csrf'}->{'save'}     = 1;               # token csrf_token vyzadovan pri kazde metode;
                                                     # 0 = kontrolu pro akci vypnout (webhook)
    $self->{'internal'}->{'tick'} = 1;               # akci smi volat jen engine (z requestu 404)
    $self->{'cli'}->{'minute'}    = 1;               # akce jen z prikazove radky (pres webserver 404)
    $self->{'timeout'}->{'export'} = 300;            # limit doby akce v sekundach (0 = bez limitu);
                                                     # bez atributu plati conf pwe.request_timeout
    $self->{'error'}->{'save'}    = "error";         # metoda volana pri chybe validace

=cut

use strict;
use base qw(Libs::Loader);

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $SERVICES, $SITES);

# Popis typu modulu pro Libs::Loader (viz jeho POD); konstruktor ho uklada do $self->{'loader'}.
my $TYPE = {
    'kind'     => 'page',
    'store'    => 'pages',
    'root'     => 'Pages',
    'label'    => 'PAGE',
    'loading'  => 'Loading page',
    'autoexec' => 'autoexec page:',
};

=head2 B<[Public] new($conf,$log,$validate,$dbi,$user,$web,$entities,$services,$sites)>

    Konstruktor loaderu stranek. Ulozi si vsechny singletony enginu, najde a nacte vsechny
    stranky (loadPages) a zavola jejich autostart(). Vytvari se jako posledni v pwe.fcgi,
    protoze stranky zavisi na vsech ostatnich vrstvach.

=cut

sub new {
    my ($class, $conf, $log, $validate, $dbi, $user, $web, $entities, $services, $sites) = @_;

    $DBI      = $dbi;
    $LOG      = $log;
    $WEB      = $web;
    $CONF     = $conf;
    $USER     = $user;
    $SITES    = $sites;
    $SERVICES = $services;
    $VALIDATE = $validate;
    $ENTITIES = $entities;

    my $self = {
        'loader'    => $TYPE,
        'pages'     => {},
        'methods'   => {},
        'reloading' => {},       # stranky, jejichz znovunacteni prave bezi (pojistka proti rekurzi)
        'reject'    => undef,    # duvod, proc posledni callPageFunc akci nezavolal
        'retry_after' => undef,  # sekundy pro hlavicku Retry-After, kdyz akci zastavil limit pokusu (429)
        'field_errors' => {},    # chyby validace posledniho callPageFunc podle parametru
        'cli'       => 0,        # 1 = engine bezi z prikazove radky (akce s atributem cli jdou volat)
    };

    bless $self, $class;
    $self->loadPages();
    $self->autostarts();
    return $self;
}

=head2 B<[Private] logAs($method,@args)>

    Zavola $LOG->$method(@args). Libs::Loader pres ni zapisuje do logu, aby zaznam nesl balicek
    Libs::Pages (ne Libs::Loader) a platily pro nej filtry logu podle balicku.

=cut

sub logAs {
    my $self   = shift;
    my $method = shift;
    return $LOG->$method(@_);
}

=head2 B<[Private] loaderArguments($page)>

    Argumenty konstruktoru stranky: predpripravena struktura $self (access, services_list,
    entities_list, sites_list, autostart) a singletony enginu.

=cut

sub loaderArguments {
    my ($self, $page) = @_;

    my $object_structure = {
        'access'        => [],
        'services_list' => $SERVICES->getLoadServicesList(),
        'entities_list' => $ENTITIES->getLoadEntitiesList(),
        'sites_list'    => $SITES->getLoadSitesList(),
        'autostart'     => 0,
    };

    return ($object_structure, $CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);
}

=head2 B<[Private] loadPages()>

    Pro kazdou nalezenou stranku: loadPage (require + konstruktor + seznam metod), registerSite
    (injektaz Site_*), registerService (injektaz Service_*) a registerResourceBundle (mapa rb*.tmpl).
    Pokud se stranka nenacte, preskoci se a zaloguje chyba - server bezi dal.

=cut

sub loadPages {
    my $self = shift;
    foreach my $page ($self->findPages()) {

        # LOAD PAGE
        $LOG->delay("page_name_$page");
        my $result = $self->loadPage($page);
        $LOG->delay("page_name_$page", "Loaded page $page");

        next unless ($result);

        # LOAD SITE
        $LOG->delay("page_site_register_$page");
        $self->registerSite($page);
        $LOG->delay("page_site_register_$page", "Registring dependency site for page : $page");

        # LOAD SERVICE (stranka odregistrovana v predchozim kroku se dal neregistruje)
        $LOG->delay("page_service_register_$page");
        $self->registerService($page);
        $LOG->delay("page_service_register_$page", "Registring dependency service for page : $page");

        # REGISTER RESOURCEBUNDLE
        $LOG->delay("page_resourcebundle_register_$page");
        $self->registerResourceBundle($page) if ($self->isExistPage($page));
        $LOG->delay("page_resourcebundle_register_$page", "Registring dependency resourcebundle for page : $page");

        $self->checkPageAtributes($page) if ($self->isExistPage($page));
    }
}

=head2 B<[Private] autostarts()>

    Zavola autostart() na vsech nactenych strankach, ktere tuto metodu maji.

=cut

sub autostarts {
    my $self = shift;
    $self->autostartModules();
}

=head2 B<[Private] findPages()>

    Vrati abecedne serazeny seznam adresaru s <Adresar>/<Adresar>.pm ze vsech korenu
    (Libs::Config::getModuleRoots: nejdrive web, pak engine omezeny na pwe.core_pages).
    Stejny nazev ve webu i v enginu = modul webu (engine se preskoci). Jine adresare/soubory
    se ignoruji (konvence nazvu je striktni).

=cut

sub findPages {
    my $self = shift;
    return $self->findModules($CONF->getModuleRoots('pages'));
}

=head2 B<[Private] loadPage($page)>

    Nacte modul Pages::<page>::<page> (require) a zavola jeho konstruktor s predpripravenou
    strukturou $self a vsemi singletony (loaderArguments). Seznam verejnych metod ulozi do
    $self->{'methods'}->{$page}. Pri jakekoliv chybe stranku odregistruje a vrati 0, jinak 1.

    Nazev stranky musi byt platny nazev balicku (pismena, cislice, podtrzitko) - jiny adresar se
    nenacte. Modul se nacita pres require souboru a konstruktor se vola jako metoda tridy, nazev
    adresare se tedy nikdy nevyhodnocuje jako kod.

    POZNAMKA: opakovane require uz nacteneho modulu kod znovu nekompiluje (%INC), "reload"
    po padu tedy znamena jen novou instanci objektu.

=cut

sub loadPage {
    my ($self, $page) = @_;
    return $self->loadModule($page);
}

=head2 B<[Private] checkPageAtributes($page)>

    Kontrola atributu stranky po nacteni (jen zaznam do logu, stranka se nacte vzdy): atribut
    'throttle' bez nactene sluzby Throttle (chyba - akce s limitem by koncila kodem 500) a akce,
    ktera ma deklarativni validaci (replace/defined/validate/rules/exist/unique), ale nema
    atribut 'error'. Varovani rika, co se pri chybe validace stane: bez pwe.strict_validation
    se akce presto zavola (s polem chyb jako argumentem), s nim engine odpovi kodem 400 bez
    textu chyby. Neupozornuje na akci s atributem json (odpovi 400 s chybami podle parametru)
    a s pwe.strict_validation ani na akci s atributem cli (skonci navratovym kodem 4).

=cut

sub checkPageAtributes {
    my ($self, $page) = @_;

    my $OBJ = $self->getPageObject($page) or return;

    if (ref($OBJ->{'throttle'}) eq 'HASH' and grep { $OBJ->{'throttle'}->{$_} } keys %{$OBJ->{'throttle'}}) {
        $LOG->error("Page $page: atribut 'throttle' potrebuje sluzbu Throttle (pwe.core_services) - akce s limitem skonci kodem 500")
          unless (ref($SERVICES) and $SERVICES->isExistService('Throttle'));
    }

    return unless (ref($OBJ->{'func'}) eq 'HASH');

    my $strict = ($CONF->getValue("pwe", "strict_validation", 0) ? 1 : 0);

    foreach my $func (sort keys %{$OBJ->{'func'}}) {
        next if (ref($OBJ->{'error'}) eq 'HASH' and exists($OBJ->{'error'}->{$func}));
        my @kinds = grep { ref($OBJ->{$_}) eq 'HASH' and exists($OBJ->{$_}->{$func}) } qw(replace defined validate rules exist unique);
        next unless (@kinds);
        next if ($self->isJsonFunc($page, $func));
        next if ($strict and $self->isCliFunc($page, $func));
        $LOG->warning("Page $page: akce '$func' ma validaci (" . join(',', @kinds) . ") bez atributu 'error' - pri chybe validace "
              . ($strict ? "engine odpovi kodem 400 bez textu chyby (pwe.strict_validation)" : "se akce presto zavola"));
    }
}

=head2 B<[Private] registerSite($page)>

    Pro kazdou metodu stranky pojmenovanou Site_<Nazev> zavola tuto metodu s objektem
    vzhledu Sites::<Nazev> (dependency injection). Pokud vzhled neexistuje, stranku odregistruje.

=cut

sub registerSite {
    my ($self, $page) = @_;
    return $self->injectModules($page, 'Site_', $SITES, "Page $page: registred site object");
}

=head2 B<[Private] registerService($page)>

    Pro kazdou metodu stranky pojmenovanou Service_<Nazev> zavola tuto metodu s objektem
    sluzby Services::<Nazev>. Pokud sluzba neexistuje, stranku odregistruje.

=cut

sub registerService {
    my ($self, $page) = @_;
    return $self->injectModules($page, 'Service_', $SERVICES, "Page $page: registred service object");
}

=head2 B<[Private] registerResourceBundle($page)>

    Metoda najde vsechny resource bundly (soubory rb*.tmpl) patrici strance $page a zaregistruje
    je pres $WEB->addResourceBundlePagePath($page, $lang, $path). Prohledava adresare (relativne
    k pwe.home): adresare vsech entit ($ENTITIES->getEntitiesResourceBundleDir()), Services/<X>/
    pro kazdou metodu Service_X stranky, Sites/<X>/ pro kazdou metodu Site_X a nakonec Pages/<page>/.

    Soubor rb.tmpl patri vychozimu jazyku, tj. prvnimu v conf http.languages; soubor
    rb_<LANG>.tmpl jazyku LANG (porovnava se bez ohledu na velikost pismen; jazyky, ktere
    v konfiguraci nejsou, se ignoruji). Vola se pri nacteni stranky (loadPages) a po jejim
    znovunacteni (reloadPage).

=cut

sub registerResourceBundle {
    my ($self, $page) = @_;

    my @paths = ();

    push(@paths, @{$ENTITIES->getEntitiesResourceBundleDir()});

    foreach my $method (keys %{$self->{'methods'}->{$page}}) {
        if ($method =~ /^Service_(\S+)$/) {
            push(@paths, $CONF->getValue("pwe", "services_dir", "Services/") . $1 . "/");
        }
    }

    foreach my $method (keys %{$self->{'methods'}->{$page}}) {
        if ($method =~ /^Site_(\S+)$/) {
            push(@paths, $CONF->getValue("pwe", "sites_dir", "Sites/") . $1 . "/");
        }
    }

    push(@paths, $CONF->getValue("pwe", "pages_dir", "Pages/") . $page . "/");

    my @langs = @{$CONF->getValue("http", "languages", [])};
    my $dlang = $langs[0];

    foreach my $rbroot (@paths) {
        # adresar modulu muze byt ve webu (pwe.home) nebo v enginu (pwe.core); web ma prednost
        my $home = $CONF->resolveDir($rbroot) or next;
        opendir(DIR, $home . $rbroot) or next;
        foreach my $x (grep !/^\.\.?$/, readdir(DIR)) {
            if (-f $home . $rbroot . "/" . $x and lc($x) =~ /^rb/) {
                if (lc($x) eq "rb.tmpl") {
                    $WEB->addResourceBundlePagePath($page, $dlang, $rbroot . $x);
                } else {
                    foreach my $lang (@langs) {
                        if (lc($x) eq lc("rb_" . $lang . ".tmpl")) {
                            $WEB->addResourceBundlePagePath($page, $lang, $rbroot . $x);
                        }
                    }
                }
            }
        }
        closedir(DIR);
    }
}

=head2 B<[Private] autostart($page)>

    Pokud ma stranka metodu autostart(), zavola ji (jednou pri startu serveru).
    Vraci 1 pokud se volalo, jinak 0.

=cut

sub autostart {
    my ($self, $page) = @_;
    return $self->autostartModule($page);
}

=head2 B<[Private] callPageMethod($page,$method,$value)>

    Bezpecne zavola metodu $method na objektu stranky s jednim argumentem $value (eval).
    Pri die: zaloguje, stranku odregistruje, posle e-mail report (sendErrorReport), stranku znovu
    nacte (reloadPage) a vrati 500. Navratova hodnota 1 (typicky z print) se mapuje na 200,
    ostatni hodnoty se vraci beze zmeny. Engine (pwe.fcgi) ji vola primo pro stranku errorPage -
    chybova stranka neprochazi kontrolou metody, prav ani CSRF.

=cut

sub callPageMethod {
    my ($self, $page, $method, $value) = @_;

    my ($state, $result) = $self->callModuleMethod($page, $method, $value);

    return 404 if ($state == 0);
    return 500 if ($state == 2);

    if (defined($result) and !ref($result) and $result =~ /\A\d+\z/) {
        return 200 if ($result == 1);
    }

    return $result;
}

=head2 B<[Private] moduleCrashed($page,$method,$error)>

    Co se stane po padu metody stranky (prepisuje Libs::Loader::moduleCrashed; chyba uz je
    v logu): stranka se odregistruje, posle se e-mailovy report a stranka se nacte znovu
    (reloadPage) - dalsi request dostane novou instanci.

=cut

sub moduleCrashed {
    my ($self, $page, $method, $error) = @_;
    $self->unloadPage($page);
    $LOG->sendErrorReport("PAGE", $page, $method, $error);
    $self->reloadPage($page);
}

=head2 B<[Public] callPageFunc($page,$func,$internal)>

    Hlavni vstupni bod routingu: zavola funkci $func stranky $page (pouziva pwe.fcgi).

    Poradi: existence stranky a registrovane funkce (func) -> akce jen pro engine (internal)
    -> metoda requestu (atribut method) -> kontrola prav (accessFunc) -> token proti CSRF
    -> telo JSON (atribut json) -> limit pokusu (atribut throttle)
    -> deklarativni validace vstupu (checkInputData) -> pri chybe validace se misto $func
    zavola metoda z $self->{'error'}->{$func} s polem chyb, jinak $func.

    $internal = 1 pouziva engine pro vlastni volani (systemPage, errorPage): preskoci kontrolu
    metody a CSRF a smi volat i akci oznacenou atributem internal; prava a validace plati dal.

    Navratove hodnoty (pwe.fcgi je mapuje na errorPage):
      undef/'' nebo 200 = v poradku (metoda stranky typicky konci print() -> 1 -> 200)
      404 = stranka/funkce neexistuje, neni registrovana ve 'func' nebo je jen pro engine
      405 = metoda requestu neni pro akci povolena (atribut method; getAllowedMethods = Allow)
      401 = neopravneny pristup hosta (uzivatel bez uid, jen ve skupine guest)
      403 = prihlaseny uzivatel neni v povolene skupine; chybi nebo nesouhlasi token CSRF
      500 = metoda stranky spadla (die), vyjimka pri kontrole prav nebo validaci (padajici
            validator, preklep v nazvu validatoru, spatny tvar atributu), chybi metoda z 'error'
      400 = spatny parametr (vraci ji typicky sama error metoda stranky; pri
            pwe.strict_validation = 1 a u akce s atributem json take chyba validace akce bez
            atributu 'error'); prazdne nebo neplatne telo akce s atributem json
      413, 415 = telo akce s atributem json je vetsi nez pwe.json_max / neni to JSON
      429, 503 = limit pokusu (atribut throttle) je vycerpan / jeho uloziste selhalo
    Jakekoliv jine cislo vracene metodou stranky se propaguje beze zmeny. Duvod, proc se akce
    nezavolala, vraci getRejectReason(). Metoda nikdy nekonci vyjimkou.

=cut

sub callPageFunc {
    my ($self, $page, $func, $internal) = @_;

    $self->{'reject'}       = undef;
    $self->{'retry_after'}  = undef;
    $self->{'field_errors'} = {};

    return 404 if (!$self->isExistPage($page));
    return 404 if (!$self->isExistPageFunc($page, $func));

    $LOG->debug("System call page:$page method:$func");

    my ($code, $error);
    my $ok = eval {
        local $SIG{__DIE__} = 'DEFAULT';
        $code  = $self->checkRequest($page, $func, $internal);
        $error = $self->checkInputData($page, $func) unless ($code);
        $USER->setFieldErrors($self->{'field_errors'}) if ($error);
        1;
    };

    unless ($ok) {
        my $crash = $@;
        chomp($crash);
        $self->{'reject'} = 'crash';
        $LOG->error($crash);
        $LOG->error("PAGE : $page FUNC: $func access/validation [ CRASHED ]");

        # validate() jednotlivych vrstev uz report poslaly ("Internal error, unknown method ...")
        eval { local $SIG{__DIE__} = 'DEFAULT'; $LOG->sendErrorReport("PAGE", $page, $func, $crash) unless ($crash =~ /^Internal error, unknown method/); };
        alarm(0) if (index($crash, Libs::Loader::TIMEOUT_ERROR()) == 0);    # limit doby akce uz nema co hlidat
        $self->reloadPage($page) unless ($self->isExistPage($page));
        return 500;
    }

    return $code if ($code);

    if ($error and $self->isExistPageAtribute($page, "error", $func)) {
        my $method = $self->getPageAtribute($page, "error", $func, undef);
        if ($self->isExistPageMethod($page, $method)) {
            return $self->callPageMethod($page, $method, $error);
        } else {
            $LOG->error("Method name: $method, page:$page not exists!");
            return 500;
        }
    } elsif ($error and $self->isJsonFunc($page, $func)) {

        # akce json bez atributu error: klient dostane 400 s chybami podle parametru
        $self->{'reject'} = 'validation';
        $LOG->info("Validation failed page:$page, func:$func -> 400");
        return 400;
    } elsif ($error and $CONF->getValue("pwe", "strict_validation", 0)) {
        $self->{'reject'} = 'validation';
        $LOG->error("Page $page: akce '$func' nema atribut 'error' a validace selhala (pwe.strict_validation) -> 400");
        return 400;
    } else {
        return $self->callPageMethod($page, $func, $error);
    }

}

=head2 B<[Private] checkRequest($page,$func,$internal)>

    Kontroly pred validaci vstupu: akce jen pro engine (404), metoda requestu (405), prava
    (401 host / 403 prihlaseny), token proti CSRF (403), telo JSON akce s atributem json (415,
    413, 400) a limit poctu pokusu (atribut throttle: 429, pri selhani uloziste s
    throttle.fail_open = 0 kod 503). Vraci 0 = v poradku, jinak kod
    odpovedi; duvod uklada pro getRejectReason(). Vola se v eval (callPageFunc) - vyjimka
    (spatny tvar atributu, atribut throttle bez sluzby Throttle) znamena 500, nikdy "povoleno".

=cut

sub checkRequest {
    my ($self, $page, $func, $internal) = @_;

    my $method = uc($USER->getEnv("REQUEST_METHOD", "GET") || "GET");

    unless ($internal) {
        if ($self->isInternalFunc($page, $func)) {
            $self->{'reject'} = 'internal';
            return 404;
        }
        if ($self->isCliFunc($page, $func) and !$self->{'cli'}) {
            $self->{'reject'} = 'cli';
            $LOG->info("Akce jen pro prikazovou radku volana pres webserver page:$page, func:$func -> 404");
            return 404;
        }
        unless ($self->checkMethod($page, $func, $method)) {
            $self->{'reject'} = 'method';
            $LOG->info("Method not allowed page:$page, func:$func, method:" . $LOG->mask('method', $method));
            return 405;
        }
    }

    unless ($self->accessFunc($page, $func)) {
        $self->{'reject'} = 'access';
        return ($self->isLoggedIn() ? 403 : 401);
    }

    if (!$internal and $self->isCsrfRequired($page, $func, $method)) {
        unless ($USER->checkCsrfToken($self->getRequestCsrfToken())) {
            $self->{'reject'} = 'csrf';
            $LOG->warning("CSRF token missing or invalid page:$page, func:$func, method:$method");
            return 403;
        }
    }

    unless ($internal) {
        my $code = $self->checkJson($page, $func, $method);
        return $code if ($code);

        $code = $self->checkThrottle($page, $func);
        return $code if ($code);
    }

    return 0;
}

=head2 B<[Public] isJsonFunc($page,$func)>

    Vraci 1, kdyz akce ma atribut $self->{'json'}->{$func} = 1 (akce prijima telo JSON a jeji
    chybove odpovedi jsou JSON), jinak 0.

=cut

sub isJsonFunc {
    my ($self, $page, $func) = @_;
    my $OBJ = $self->peekModuleObject($page) or return 0;
    return 0 unless (ref($OBJ->{'json'}) eq 'HASH' and defined($func) and !ref($func));
    return ($OBJ->{'json'}->{$func} ? 1 : 0);
}

=head2 B<[Private] checkJson($page,$func,$method)>

    Akce s atributem json: request metodou POST, PUT nebo PATCH musi nest platne telo JSON
    ($USER->getJsonBody). Jinak vraci 415 (jiny Content-Type), 413 (telo nad pwe.json_max) nebo
    400 (prazdne nebo neplatne telo); duvod 'json'. Je-li telo objekt, jeho klice se skalarni
    hodnotou (a s polem skalaru) se stanou parametry requestu - plati pro ne atributy defined,
    rules, validate i by => 'param:...' limitu pokusu. Klice page a func se neprebiraji, parametr
    s celym telem (POSTDATA, PUTDATA, PATCHDATA) se mezi parametry nenechava. Vraci 0 = v poradku.

=cut

sub checkJson {
    my ($self, $page, $func, $method) = @_;

    return 0 unless ($self->isJsonFunc($page, $func));
    return 0 unless ($method =~ /\A(?:POST|PUT|PATCH)\z/);

    my $data = $USER->getJsonBody();
    unless (defined($data)) {
        my $why = $USER->getJsonError();
        $self->{'reject'} = 'json';
        $LOG->warning("JSON body rejected page:$page, func:$func, reason:$why");
        return 415 if ($why eq 'type');
        return 413 if ($why eq 'too_large');
        return 400;
    }

    delete $USER->getParams()->{$method . 'DATA'};

    if (ref($data) eq 'HASH') {
        foreach my $key (sort keys %{$data}) {
            next unless ($key =~ /\A[A-Za-z_][A-Za-z0-9_.\-]{0,63}\z/ and $key ne 'page' and $key ne 'func');
            my $value = $data->{$key};
            if (ref($value) eq 'ARRAY') {
                next if (!@{$value} or grep { !defined($_) or ref($_) } @{$value});
                $USER->setParameter($key, [map { "$_" } @{$value}]);
            } elsif (defined($value) and !ref($value)) {
                $USER->setParameter($key, ["$value"]);
            }
        }
    }

    return 0;
}

=head2 B<[Public] corsHeaders($page,$func,$origin,$preflight)>

    Hlavicky CORS pro akci s atributem $self->{'cors'}->{$func} (1 = nastaveni z conf http.cors,
    hash = vlastni nastaveni akce, ktere http.cors doplnuje): origins (seznam povolenych puvodu
    "https://app.example.com", '*' = kdokoli, jen bez credentials), methods a headers (pro
    predbezny dotaz; vychozi metody akce a "Content-Type, X-CSRF-Token"), credentials (1 = posilat
    cookie), expose (hlavicky citelne skriptem), max_age (sekundy, vychozi 600).

    Vraci hash hlavicek: vzdy Vary: Origin; Access-Control-Allow-Origin a dalsi jen pro povoleny
    puvod $origin. $preflight = 1 prida hlavicky odpovedi na predbezny dotaz OPTIONS. Akce bez
    atributu vraci undef (zadne hlavicky CORS - odpoved cizi stranka neprecte).

=cut

sub corsHeaders {
    my ($self, $page, $func, $origin, $preflight) = @_;

    my $OBJ = $self->peekModuleObject($page) or return undef;
    return undef unless (ref($OBJ->{'cors'}) eq 'HASH' and defined($func) and !ref($func) and $OBJ->{'cors'}->{$func});

    my $conf = $CONF->getValue("http", "cors", {});
    my %opt  = ((ref($conf) eq 'HASH') ? %{$conf} : ());
    %opt = (%opt, %{$OBJ->{'cors'}->{$func}}) if (ref($OBJ->{'cors'}->{$func}) eq 'HASH');

    my %head = ('Vary' => 'Origin');
    return \%head unless (defined($origin) and !ref($origin) and $origin =~ m{\A[A-Za-z][A-Za-z0-9+.\-]*://[A-Za-z0-9.\-\[\]:]+\z});

    my @origins = ((ref($opt{'origins'}) eq 'ARRAY') ? @{$opt{'origins'}} : (defined($opt{'origins'}) ? split(/[\s,]+/, $opt{'origins'}) : ()));
    my $any     = ((grep { defined($_) and $_ eq '*' } @origins) ? 1 : 0);
    my $listed  = ((grep { defined($_) and lc($_) eq lc($origin) } @origins) ? 1 : 0);

    # s cookie nelze povolit "kohokoli": prohlizec by hvezdicku odmitl a vypsany puvod by znamenal kazdy web
    return \%head unless ($listed or ($any and !$opt{'credentials'}));

    $head{'Access-Control-Allow-Origin'}      = (($any and !$listed) ? '*' : $origin);
    $head{'Access-Control-Allow-Credentials'} = 'true' if ($opt{'credentials'} and $listed);
    $head{'Access-Control-Expose-Headers'}    = $opt{'expose'} if (defined($opt{'expose'}) and !ref($opt{'expose'}) and length($opt{'expose'}));

    if ($preflight) {
        my $methods = ((defined($opt{'methods'}) and !ref($opt{'methods'}) and length($opt{'methods'})) ? $opt{'methods'} : join(', ', grep { $_ ne 'OPTIONS' } @{$self->getAllowedMethods($page, $func)}));
        my $headers = ((defined($opt{'headers'}) and !ref($opt{'headers'}) and length($opt{'headers'})) ? $opt{'headers'} : 'Content-Type, X-CSRF-Token');
        my $max_age = ((defined($opt{'max_age'}) and !ref($opt{'max_age'}) and $opt{'max_age'} =~ /\A[0-9]+\z/) ? $opt{'max_age'} : 600);
        $head{'Access-Control-Allow-Methods'} = $methods;
        $head{'Access-Control-Allow-Headers'} = $headers;
        $head{'Access-Control-Max-Age'}       = $max_age;
    }

    return \%head;
}

=head2 B<[Private] fieldError($parametr,$klic)>

    Zapamatuje si, ze klic chyby validace patri parametru $parametr (viz $USER->getFieldErrors).

=cut

sub fieldError {
    my ($self, $param, $key) = @_;
    my $list = ($self->{'field_errors'}->{$param} ||= []);
    push(@{$list}, $key) unless (grep { $_ eq $key } @{$list});
}

=head2 B<[Private] checkThrottle($page,$func)>

    Limit poctu pokusu podle atributu stranky $self->{'throttle'}->{$func} = { limit => 5,
    window => 600, by => 'ip' } (viz Services::Throttle::check). Zapocita volani akce; nad
    limitem vraci 429 (duvod 'throttle', sekundy pro Retry-After v getRetryAfter()), pri selhani
    uloziste s conf throttle.fail_open = 0 vraci 503 (duvod 'throttle_error'), jinak 0.
    Akce bez atributu nebo s nepravdivou hodnotou se nepocita. Atribut u stranky, ktera nema
    k dispozici sluzbu Throttle (pwe.core_services), a atribut spatneho tvaru konci vyjimkou.

=cut

sub checkThrottle {
    my ($self, $page, $func) = @_;

    my $OBJ = $self->peekModuleObject($page) or return 0;
    return 0 unless (exists($OBJ->{'throttle'}));
    die "Page $page: atribut throttle musi byt hash { akce => { limit => N, window => S } }\n" unless (ref($OBJ->{'throttle'}) eq 'HASH');
    return 0 unless (exists($OBJ->{'throttle'}->{$func}) and $OBJ->{'throttle'}->{$func});

    die "Page $page: akce '$func' ma atribut throttle, ale sluzba Throttle neni nactena (pwe.core_services)\n"
      unless (ref($SERVICES) and $SERVICES->isExistService('Throttle'));

    my $state = $SERVICES->getServiceObject('Throttle')->check($page, $func, $OBJ->{'throttle'}->{$func});
    return 0 if ($state->{'allowed'});

    if ($state->{'error'}) {
        $self->{'reject'} = 'throttle_error';
        return 503;
    }

    $self->{'reject'}      = 'throttle';
    $self->{'retry_after'} = $state->{'retry_after'};
    $LOG->warning("Too many requests page:$page, func:$func, count:$state->{'count'}, limit:$state->{'limit'}, window:$state->{'window'}s");
    return 429;
}

=head2 B<[Public] getRetryAfter()>

    Vraci pocet sekund do konce okna, kdyz posledni callPageFunc akci nezavolal kvuli limitu
    pokusu (duvod 'throttle'), jinak undef. pwe.fcgi ji posila v hlavicce Retry-After.

=cut

sub getRetryAfter {
    my $self = shift;
    return $self->{'retry_after'};
}

=head2 B<[Public] getRejectReason()>

    Vraci duvod, proc posledni callPageFunc akci nezavolal: 'method' (405), 'access' (401/403),
    'csrf' (403), 'json' (400, 413, 415 - akce s atributem json bez platneho tela), 'throttle'
    (429), 'throttle_error' (503), 'internal' (404), 'cli' (404 - akce jen z prikazove radky),
    'validation' (400 pri pwe.strict_validation), 'crash'
    (500 - vyjimka pri kontrole prav nebo validaci), nebo undef. pwe.fcgi podle nej doplnuje
    hlavicku Allow a text chybove stranky (rb.msg.error_csrf).

=cut

sub getRejectReason {
    my $self = shift;
    return $self->{'reject'};
}

=head2 B<[Private] getKnownMethods()>

    Vraci seznam metod HTTP, ktere engine vubec prijima (conf http.allowed_methods, vychozi
    GET HEAD POST PUT PATCH DELETE OPTIONS); jinou metodu odmita pwe.fcgi kodem 405 driv, nez
    zalozi session. Hodnota z promenne prostredi (retezec) se deli carkami a mezerami.

=cut

sub getKnownMethods {
    my $self = shift;
    my $list = $CONF->getValue("http", "allowed_methods", undef);
    $list = [split(/[\s,]+/, $list)] if (defined($list) and !ref($list));
    $list = [qw(GET HEAD POST PUT PATCH DELETE OPTIONS)] unless (ref($list) eq 'ARRAY' and @{$list});
    return [map { uc($_) } grep { defined($_) and length($_) } @{$list}];
}

=head2 B<[Public] isKnownMethod($method)>

    Vraci 1/0 podle toho, zda engine metodu HTTP prijima (getKnownMethods).

=cut

sub isKnownMethod {
    my ($self, $method) = @_;
    return 0 unless (defined($method) and !ref($method));
    foreach (@{$self->getKnownMethods()}) { return 1 if ($_ eq uc($method)); }
    return 0;
}

=head2 B<[Public] getAllowedMethods($page,$func)>

    Vraci referenci na pole metod HTTP povolenych pro akci (hodnota hlavicky Allow): podle
    atributu $self->{'method'}->{$func} stranky (pole nebo retezec, velikost pismen nerozhoduje;
    GET povoluje i HEAD, OPTIONS odpovida engine vzdy), bez atributu a pro neznamou stranku
    vsechny metody, ktere engine prijima.

    $self->{'method'}->{'save'} = ['POST'];      # GET /?page=x&func=save -> 405, Allow: POST, OPTIONS

=cut

sub getAllowedMethods {
    my ($self, $page, $func) = @_;

    my $attr = (($self->isExistPage($page) and defined($func)) ? $self->getPageAtribute($page, "method", $func, undef) : undef);
    return $self->getKnownMethods() unless (defined($attr));

    my (@list, %seen);
    foreach my $m (ref($attr) eq 'ARRAY' ? @{$attr} : ($attr)) {
        next unless (defined($m) and !ref($m) and $m =~ /\A[A-Za-z]+\z/);
        $m = uc($m);
        next if ($seen{$m}++);
        push(@list, $m);
        push(@list, 'HEAD') if ($m eq 'GET' and !$seen{'HEAD'}++);
    }
    push(@list, 'OPTIONS') unless ($seen{'OPTIONS'});

    return \@list;
}

=head2 B<[Public] isMethodDeclared($page,$func,$method)>

    Vraci 1, kdyz stranka metodu $method pro akci vyslovne uvadi v atributu method. pwe.fcgi
    podle toho pozna akci, ktera si request OPTIONS (CORS preflight) obslouzi sama.

=cut

sub isMethodDeclared {
    my ($self, $page, $func, $method) = @_;
    return 0 unless ($self->isExistPage($page) and defined($func) and defined($method));
    my $attr = eval { local $SIG{__DIE__} = 'DEFAULT'; $self->getPageAtribute($page, "method", $func, undef) };
    return 0 unless (defined($attr));
    foreach my $m (ref($attr) eq 'ARRAY' ? @{$attr} : ($attr)) {
        return 1 if (defined($m) and !ref($m) and uc($m) eq uc($method));
    }
    return 0;
}

=head2 B<[Private] checkMethod($page,$func,$method)>

    Vraci 1, kdyz je metoda requestu pro akci povolena (getAllowedMethods). HEAD se posuzuje
    jako GET: bez tela odpovedi smi jen na akce dostupne pres GET.

=cut

sub checkMethod {
    my ($self, $page, $func, $method) = @_;
    return 1 unless ($self->isExistPageAtribute($page, "method", $func));
    $method = 'GET' if ($method eq 'HEAD');
    return 1 if ($method eq 'OPTIONS' and $self->isMethodDeclared($page, $func, 'OPTIONS'));
    foreach (@{$self->getAllowedMethods($page, $func)}) {
        next if ($_ eq 'OPTIONS');
        return 1 if ($_ eq $method);
    }
    return 0;
}

=head2 B<[Private] isInternalFunc($page,$func)>

    Vraci 1, kdyz akci smi volat jen engine: $self->{'internal'}->{$func} = 1, nebo
    $self->{'internal'} = 1 pro vsechny akce stranky.

=cut

sub isInternalFunc {
    my ($self, $page, $func) = @_;
    my $OBJ = $self->peekModuleObject($page) or return 0;
    return 0 unless (exists($OBJ->{'internal'}));
    return ($OBJ->{'internal'}->{$func} ? 1 : 0) if (ref($OBJ->{'internal'}) eq 'HASH');
    return ($OBJ->{'internal'} ? 1 : 0);
}

=head2 B<[Public] isCliFunc($page,$func)>

    Vraci 1, kdyz akci jde volat jen z prikazove radky: $self->{'cli'}->{$func} = 1 (akce
    cronu, udrzba dat). Pres webserver takova akce odpovi 404.

=cut

sub isCliFunc {
    my ($self, $page, $func) = @_;
    my $OBJ = $self->peekModuleObject($page) or return 0;
    return 0 unless (ref($OBJ->{'cli'}) eq 'HASH');
    return ($OBJ->{'cli'}->{$func} ? 1 : 0);
}

=head2 B<[Public] setCli($zapnout)>

    Rekne loaderu, ze engine bezi z prikazove radky (jednorazovy request bez webserveru) - akce
    s atributem cli pak jdou volat. Nastavuje pwe.fcgi pri startu.

=cut

sub setCli {
    my ($self, $on) = @_;
    $self->{'cli'} = ($on ? 1 : 0);
    return $self->{'cli'};
}

=head2 B<[Public] isCli()>

    Vraci 1, kdyz engine bezi z prikazove radky (viz setCli), jinak 0.

=cut

sub isCli {
    my $self = shift;
    return ($self->{'cli'} ? 1 : 0);
}

=head2 B<[Public] getTimeout($page,$func)>

    Vraci limit doby akce v sekundach, 0 = bez limitu: atribut stranky $self->{'timeout'}->{$func}
    (0 az 86400), bez nej conf pwe.request_timeout. Akce s atributem cli limit z konfigurace
    nema (uloha cronu smi bezet dlouho) - jen ten z atributu timeout.

=cut

sub getTimeout {
    my ($self, $page, $func) = @_;

    my $valid = sub {
        my ($value) = @_;
        return undef unless (defined($value) and !ref($value) and $value =~ /\A[0-9]{1,5}\z/ and $value <= 86400);
        return $value + 0;
    };

    my $OBJ = $self->peekModuleObject($page);
    if ($OBJ and ref($OBJ->{'timeout'}) eq 'HASH' and exists($OBJ->{'timeout'}->{$func})) {
        my $own = $valid->($OBJ->{'timeout'}->{$func});
        return $own if (defined($own));
        $LOG->error("Page $page: atribut timeout akce '$func' neni pocet sekund 0 az 86400 - plati conf pwe.request_timeout");
    }
    return 0 if ($OBJ and $self->isCliFunc($page, $func));

    my $conf = $valid->($CONF->getValue("pwe", "request_timeout", 0));
    return (defined($conf) ? $conf : 0);
}

=head2 B<[Private] isLoggedIn()>

    Vraci 1, kdyz je uzivatel requestu prihlaseny: ma nastavene uid ($USER->setUid), nebo je
    v jine skupine nez 'guest'. Rozlisuje 401 (host - ma se prihlasit) od 403 (prihlaseny bez prav).

=cut

sub isLoggedIn {
    my $self = shift;
    my $uid  = $USER->getUid();
    return 1 if (defined($uid) and !ref($uid) and length($uid) and $uid ne '0');
    my $groups = $USER->getValue("group", undef, {});
    foreach my $group (keys %{$groups || {}}) { return 1 if ($group ne 'guest'); }
    return 0;
}

=head2 B<[Private] isCsrfRequired($page,$func,$method)>

    Vraci 1, kdyz request musi nest platny token proti CSRF:
      - akce ma $self->{'csrf'}->{$func} = 1 -> vzdy (pri kazde metode, i GET),
      - akce ma $self->{'csrf'}->{$func} = 0 -> nikdy (webhook, callback platebni brany),
      - jinak pri conf http.csrf_check = 1 pro vsechny metody krome GET a HEAD.
    Vychozi hodnota http.csrf_check v enginu je 0 (stavajici weby se nemeni).

=cut

sub isCsrfRequired {
    my ($self, $page, $func, $method) = @_;

    if ($self->isExistPageAtribute($page, "csrf", $func)) {
        return ($self->getPageAtribute($page, "csrf", $func, 0) ? 1 : 0);
    }

    return 0 unless ($CONF->getValue("http", "csrf_check", 0));
    return (($method eq 'GET' or $method eq 'HEAD' or $method eq 'OPTIONS') ? 0 : 1);
}

=head2 B<[Private] getRequestCsrfToken()>

    Vraci token proti CSRF z requestu: parametr csrf_token (formular), hlavicka X-CSRF-Token
    (AJAX), u POST jeste csrf_token z query stringu (formular s akci v URL). undef = neni.

=cut

sub getRequestCsrfToken {
    my $self = shift;

    my $token = $USER->getParam("csrf_token", 0, undef);
    return "$token" if (defined($token) and !ref($token) and length($token));

    $token = $USER->getEnv("HTTP_X_CSRF_TOKEN", undef);
    return "$token" if (defined($token) and !ref($token) and length($token));

    my $CGI = $USER->getCGI();
    if (ref($CGI) and UNIVERSAL::can($CGI, 'url_param')) {
        $token = eval { local $SIG{__DIE__} = 'DEFAULT'; scalar($CGI->url_param('csrf_token')) };
        return "$token" if (defined($token) and !ref($token) and length($token));
    }

    return undef;
}

=head2 B<[Private] reloadPage($page)>

    Znovunacteni stranky po padu: loadPage + registerSite + registerService + registerResourceBundle
    + autostart. Bez opetovne registrace by stranka po padu prisla o injektovane objekty, o i18n
    texty a o stav pripraveny v autostart(). Vraci 1/0 podle toho, zda je stranka po reloadu nactena.

    Pojistka proti rekurzi: spadne-li behem znovunacteni injektor Site_*/Service_* (callPageMethod
    by stranku nacital znovu a znovu), dalsi znovunacteni se uz nespusti a stranka zustane
    odregistrovana. Pad autostart() pri znovunacteni se jen zaloguje, stranka zustava nactena.

=cut

sub reloadPage {
    my ($self, $page) = @_;

    if ($self->{'reloading'}->{$page}) {
        $LOG->error("Reloading page: $page crashed during its own reload - page stays unloaded");
        return 0;
    }

    local $self->{'reloading'}->{$page} = 1;

    return 0 unless ($self->loadPage($page));

    # Po znovunacteni je nutne znovu provest injektaz zavislosti a registraci
    # resource bundlu, jinak by stranka po padu prisla o i18n texty a o objekty Site_*/Service_*.
    $self->registerSite($page);
    $self->registerService($page);
    $self->registerResourceBundle($page) if ($self->isExistPage($page));

    if ($self->isExistPageMethod($page, "autostart")) {
        eval { local $SIG{__DIE__} = 'DEFAULT'; $self->{'pages'}->{$page}->autostart(); 1 } or do {
            my $error = $@;
            chomp($error);
            $LOG->error("Reloading page: $page autostart failed: $error");
        };
    }

    return $self->isExistPage($page);
}

=head2 B<[Private] unloadPage($page)>

    Odregistruje stranku (viz unloadModule).

=cut

sub unloadPage {
    my ($self, $page) = @_;
    return $self->unloadModule($page);
}

=head2 B<[Private] unloadModule($page)>

    Odregistrovani stranky (prepisuje Libs::Loader::unloadModule): smaze objekt, seznam metod
    a jeji resource bundle cesty ve $WEB. Zkompilovany kod modulu v pameti zustava (perl ho
    neumi uvolnit), reload vytvari jen novou instanci.

=cut

sub unloadModule {
    my ($self, $page) = @_;

    $LOG->delay("unload_page");

    delete $self->{'pages'}->{$page};
    delete $self->{'methods'}->{$page};

    # CLEAR RESOURCEBUNDLE PATHS
    $WEB->delResourceBundlePagePaths($page);

    $LOG->delay("unload_page", "Unload page $page");
    $LOG->info("Unloading page:$page [ OK ]");
}

=head2 B<[Private] accessFunc($page,$func)>

    Kontrola prav ke spusteni funkce $func stranky $page podle skupin uzivatele ($USER->getGroup()).
    Stranka deklaruje povolene skupiny v atributech:

    $self->{'access'}        = ["admin", "user", ...];    # globalne pro vsechny funkce stranky
    $self->{'func'}->{$func} = ["admin", ...];            # jen pro danou funkci

    Pokud jsou oba seznamy prazdne, ma pristup kazdy (i 'guest'). Pokud je seznam u funkce
    neprazdny, rozhoduje jen on; jinak rozhoduje globalni seznam. Vraci 1 (povoleno) nebo 0
    (callPageFunc pak vraci 401 hostovi a 403 prihlasenemu). Seznam, ktery neni pole, konci
    vyjimkou - callPageFunc ji odchyti a vrati 500 (nikdy "povoleno").

=cut

sub accessFunc {
    my ($self, $page, $func) = @_;

    # GET PAGE OBJECT
    my $OBJ = $self->getPageObject($page);

    my $global_access = $OBJ->{'access'}        || [];
    my $func_access   = $OBJ->{'func'}->{$func} || [];
    my $groups = $USER->getValue("group", undef, {});

    return 1 if (@{$global_access} == 0 and @{$func_access} == 0);

    if (@{$func_access} > 0) {
        foreach my $group (@{$func_access}) {
            return 1 if (defined($groups->{$group}));
        }
    } else {
        foreach my $group (@{$global_access}) {
            return 1 if (defined($groups->{$group}));
        }
    }

    return 0;
}

=head2 B<[Private] checkInputData($page,$func)>

    Spusti deklarativni validaci vstupu pro funkci $func v poradi: replace (uprava hodnot),
    defined (povinne parametry), validate (kontrola entitou), rules (pravidla), exist (existence
    v DB), unique (unikatnost v DB). Kazda dalsi faze bezi jen pokud predchozi neprinesla chybu.
    Vraci undef (vse OK) nebo referenci na pole klicu chyb (napr. ['error_exist__email']).

    Vicehodnotovy parametr: validuje se KAZDA neprazdna hodnota zvlast. Prazdna hodnota se
    preskakuje jednotlive - prazdna prvni hodnota tedy nevypina kontrolu ostatnich ("x=&x=..."
    drive obeslo rules, validate, exist, unique i pojmenovany replace). Parametr bez jedine
    neprazdne hodnoty se bere jako nevyplneny; povinnost (defined) dal posuzuje prvni hodnotu.

    Vola se v eval (callPageFunc): vyjimka validatoru nebo spatny tvar atributu = 500.

=cut

sub checkInputData {
    my ($self, $page, $func) = @_;

    my $error     = undef;
    my $replace   = $self->getPageAtribute($page, "replace", $func, {});
    my $defined   = $self->getPageAtribute($page, "defined", $func, {});
    my $validates = $self->getPageAtribute($page, "validate", $func, []);
    my $exists    = $self->getPageAtribute($page, "exist", $func, []);
    my $uniques   = $self->getPageAtribute($page, "unique", $func, []);
    my $rules     = $self->getPageAtribute($page, "rules", $func, {});

    $error = $self->replaceInputParameters($page, $func, $replace, $error);

    unless (defined($error)) {
        $error = $self->checkDefined($page, $func, $defined, $error);
    }

    unless (defined($error)) {
        foreach my $validate (@{$validates}) {
            $error = $self->checkParameters($page, $func, $validate, $error);
        }
    }

    unless (defined($error)) {
        $error = $self->checkRules($page, $func, $rules, $error);
    }

    unless (defined($error)) {
        foreach my $exist (@{$exists}) {
            $error = $self->checkExist($page, $func, $exist, $error);
        }
    }

    unless (defined($error)) {
        foreach my $unique (@{$uniques}) {
            $error = $self->checkUnique($page, $func, $unique, $error);
        }
    }

    return $error;
}

=head2 B<[Private] replaceInputParameters($page,$func,$replace,$error)>

    Metoda upravi vstupni parametry podle atributu 'replace' stranky: kazdou hodnotu parametru
    protahne uvedenymi metodami a vysledek zapise zpet pres $USER->setParameter(), takze dalsi
    validace i funkce stranky uz pracuji s upravenou hodnotou. Puvodne vznikla kvuli ochrane
    proti JavaScript injection (escape_jsinjection).

    $replace je hash { nazev_parametru => [ metody ] } pro funkci $func; klic '*ALL*' znamena
    vsechny parametry requestu. Pojmenovany parametr bez jedine neprazdne hodnoty se preskakuje,
    jinak se upravi vsechny jeho hodnoty (i ty za prazdnou prvni hodnotou).
    Metoda se zadava jako:
      'escape_jsinjection'           - metoda objektu Libs::Validate
      'Entities::Cpost::split_psc'   - metoda entity (chyba entity -> 'error_validate__<parametr>')
      'Services::Nazev::metoda'      - metoda sluzby
      'Pages::eorder::split_mobile'  - metoda (jine) stranky

    $self->{'replace'} = {
        'form' => {
            '*ALL*' => ['escape_jsinjection'],
            'psc'   => ['Entities::Cpost::split_psc'],
            'mob'   => ['escape_jsinjection', 'Pages::eorder::split_mobilenumber'],
        },
    };

    Pokud volana metoda spadne nebo jeji entita, sluzba ci stranka neexistuje, prida se chyba
    'InternalError_<metoda>' a zpracovani konci.
    Vraci $error (undef nebo referenci na pole klicu chyb).

=cut

sub replaceInputParameters {
    my ($self, $page, $func, $replace, $error) = @_;

    return undef unless ($self->isExistPageAtribute($page, "replace", $func));

    # Razene klice: '*ALL*' je v ASCII pred pismeny, spolecna uprava tedy bezi pred pojmenovanymi.
    foreach my $parkey (sort keys %{$replace || {}}) {

        my $arguments  = $replace->{$parkey};
        my $parameters = [];

        # Vytvorime seznam parametru ktere umistime do pole
        if ($parkey eq "*ALL*") {
            $parameters = $USER->getParamsList();
        } else {
            next unless ($self->hasParamValue($parkey));
            push(@{$parameters}, $parkey);
        }

        # projdeme vsechny parametry ve vytvoreneme poli a vsechny jejich hodnoty protahneme
        # replacovacima metodama, vysledek nasetujeme do uzivatelskych parametru ($USER->setParameter)
        foreach my $meth (@{$arguments || []}) {

            my ($object, $method, $kind, $label) = $self->resolveReplaceMethod($meth);

            unless (ref($object)) {
                $LOG->error("Replace: page:$page, func:$func, method '$meth' - target object not exists!");
                push(@{$error}, "InternalError_$label");
                return $error;
            }

            foreach my $parameter_name (@{$parameters}) {
                my $values = $USER->getParam($parameter_name, "all", []);

                # Pozice v poli hodnot se pocita indexem - upravena hodnota se zapisuje na stejne misto.
                for (my $array_position = 0; $array_position < @{$values}; $array_position++) {
                    my $parameter_value = $values->[$array_position];

                    # Sdilena instance entity si nesmi nest stav z predchozi hodnoty ani requestu.
                    $object->clearAllMethod() if ($kind eq 'entity');

                    my ($result, $new_parameter_value) = $self->replaceInputParametersHelper($page, $object, $method, $parameter_value);

                    if ($kind eq 'entity') {
                        my @errors = eval { local $SIG{__DIE__} = 'DEFAULT'; @{$object->getErrorList()} };
                        eval { local $SIG{__DIE__} = 'DEFAULT'; $object->clearAllMethod(); };
                        if (@errors) {
                            foreach my $errtxt (@errors) { $LOG->error($errtxt); }
                            push(@{$error}, "error_validate__$parameter_name");
                            $self->fieldError($parameter_name, "error_validate__$parameter_name");
                            return $error;
                        }
                    }

                    if (defined($result)) {
                        $USER->setParameter($parameter_name, $new_parameter_value, $array_position);
                    } else {
                        push(@{$error}, "InternalError_$label");
                        return $error;
                    }
                }
            }
        }
    }
    return $error;
}

=head2 B<[Private] resolveReplaceMethod($meth)>

    Rozlozi zapis metody z atributu 'replace' na ($objekt, $metoda, $druh, $oznaceni):
    'Entities::X::m' (druh 'entity'), 'Services::X::m' ('service'), 'Pages::X::m' ('page'),
    jinak metoda Libs::Validate ('validate', oznaceni 'VALIDATE::m'). Neexistujici entita,
    sluzba nebo stranka = $objekt undef (volajici prida chybu InternalError_<oznaceni>).

=cut

sub resolveReplaceMethod {
    my ($self, $meth) = @_;

    if ($meth =~ /Entities\:\:\S+\:\:\S+/) {
        my ($root, $entitie, $method) = split(/\:\:/, $meth);
        return (($ENTITIES->isExistEntity($entitie) ? $ENTITIES->getEntityObject($entitie) : undef), $method, 'entity', $meth);
    } elsif ($meth =~ /Services\:\:\S+\:\:\S+/) {
        my ($root, $service, $method) = split(/\:\:/, $meth);
        return (($SERVICES->isExistService($service) ? $SERVICES->getServiceObject($service) : undef), $method, 'service', $meth);
    } elsif ($meth =~ /Pages\:\:\S+\:\:\S+/) {
        my ($root, $pagename, $method) = split(/\:\:/, $meth);
        return (($self->isExistPage($pagename) ? $self->getPageObject($pagename) : undef), $method, 'page', $meth);
    }

    return ($VALIDATE, $meth, 'validate', "VALIDATE::$meth");
}

=head2 B<[Private] hasParamValue($parameter)>

    Vraci 1, kdyz ma parametr requestu aspon jednu neprazdnou hodnotu (na kterekoli pozici).
    Validacni vrstvy podle ni rozhoduji, zda se parametr vubec kontroluje - na rozdil od
    $USER->isdefinedParam, ktera se diva jen na prvni hodnotu.

=cut

sub hasParamValue {
    my ($self, $parameter) = @_;
    foreach my $value (@{$USER->getParam($parameter, "all", []) || []}) {
        return 1 unless (isEmptyValue($value));
    }
    return 0;
}

=head2 B<[Private] isEmptyValue($value)>

    Funkce (ne metoda): 1 pro undef a prazdny retezec, jinak 0 (objekt uploadu neni prazdny).

=cut

sub isEmptyValue {
    my ($value) = @_;
    return 1 unless (defined($value));
    return 0 if (ref($value));
    return (($value eq '') ? 1 : 0);
}

=head2 B<[Private] replaceInputParametersHelper($page,$object,$method,$value)>

    Pomocna metoda pro replaceInputParameters(): v eval zavola $object->$method($value) a vraci
    seznam (1, $nova_hodnota). Pokud metoda spadne (die), chybu zaloguje, stranku $page
    odregistruje, posle e-mail report (sendErrorReport), stranku znovu nacte a vraci (undef, undef).

=cut

sub replaceInputParametersHelper {
    my ($self, $page, $object, $method, $value) = @_;

    my $return = undef;

    eval { local $SIG{__DIE__} = 'DEFAULT'; $return = $object->$method($value); };

    if ($@) {
        chomp($@);
        my $error = $@;
        $LOG->error($error);
        $LOG->error("PAGE : $page [ CRASHED ]");
        $self->moduleCrashed($page, $method, $error);
        return (undef, undef);
    }

    return (1, $return);

}

=head2 B<[Private] checkDefined($page,$func,$opt,$error)>

    Metoda kontroluje podle atributu 'defined' stranky, zda jsou v requestu vyplneny vsechny
    povinne parametry ($USER->isdefinedParam). Za kazdy chybejici parametr prida do $error klic
    'error_exist__<prefix><parametr>'. Klice atributu (login_form, ...) jsou nazvy funkci stranky;
    $opt je hash pro funkci $func s temito klici:

    prefix     = spolecny prefix vsech parametru v hashi, aby se nemusel psat u kazdeho (nepovinne)
    parameters = pole nazvu povinnych parametru; zapis 'a||b' znamena NEBO (staci jeden z nich,
                 pripadna chyba se hlasi pod prvni alternativou); zapis 'if[p="v"]x' znamena,
                 ze parametr x je povinny jen tehdy, kdyz ma parametr p hodnotu v
    <parametr> = vnoreny hash stejne struktury, ktery se kontroluje jen tehdy, kdyz je parametr
                 <parametr> vyplneny (viz 'difadd' nize); vnorovat lze libovolne hluboko

    $self->{'defined'} = {
        login_form => {
            parameters => [ 'login', 'pass' ],
        },
        password_form => {
            parameters => [ 'pass', 'pass1', 'pass2' ],
        },
        myprofile_form => {
            parameters => [ 'surname||firm', 'email', 'customer', 'town', 'street', 'streetnumber', 'zipcode' ],
            difadd => {
                prefix     => "different_",
                parameters => [ 'surname||firm', 'town', 'street', 'streetnumber', 'zipcode' ],
            },
        },
        customer_form => {
            parameters => [ 'if[customer="P"]surname', 'if[customer="C"]firm', 'email', 'customer' ],
        },
    };

    Vraci $error (undef nebo referenci na pole klicu chyb).

=cut

sub checkDefined {
    my ($self, $page, $func, $opt, $error) = @_;

    return $error unless ($self->isExistPageAtribute($page, "defined", $func));

    my $prefix = (defined($opt->{'prefix'}) ? $opt->{'prefix'} : '');
    my @params = @{$opt->{'parameters'} || []};

  NEXT: foreach my $param (@params) {
        if ($param =~ /^\S+\|\|\S+/) {
            my $e = [];
            foreach (split(/\|\|/, $param)) {
                next NEXT if ($USER->isdefinedParam($prefix . $_));
                push(@{$e}, "error_exist__$prefix$_");
            }
            foreach (@{$e}) {
                push(@{$error}, $_);
                $self->fieldError(substr($_, 13), $_);
                $self->logInputError("Not-defined input parameter(1) page:$page, func:$func, parameter:$_");
                next NEXT;
            }
        } elsif ($param =~ /^if\[(\S+)\=\"(\S+)\"](\S+)/) {
            next NEXT if (!$USER->isdefinedParam($prefix . $1));
            foreach my $value (@{$USER->getParam($prefix . $1, "all", [])}) {
                next NEXT if ($value ne $2);
                if (!$USER->isdefinedParam($prefix . $3)) {
                    push(@{$error}, "error_exist__$prefix$3");
                    $self->fieldError($prefix . $3, "error_exist__$prefix$3");
                    $self->logInputError("Not-defined input parameter(2) page:$page, func:$func, parameter:$prefix$3");
                    next NEXT;    # jedna chyba na parametr, i kdyz ma podminka vic hodnot
                }
            }
        } elsif (!$USER->isdefinedParam($prefix . $param)) {
            push(@{$error}, "error_exist__$prefix$param");
            $self->fieldError($prefix . $param, "error_exist__$prefix$param");
            $self->logInputError("Not-defined input parameter(3) page:$page, func:$func, parameter:$prefix$param");
        }
    }

    return $self->checkNested('checkDefined', $page, $func, $opt, $prefix, $error);
}

=head2 B<[Private] checkNested($check,$page,$func,$opt,$prefix,$error)>

    Spolecny krok kontrol 'defined', 'exist', 'validate' a 'unique': projde vnorene hashe
    atributu $opt v abecednim poradi klicu a pro kazdy, jehoz klic je vyplneny parametr requestu
    ($prefix . $klic, posuzuje se prvni hodnota), zavola kontrolu $check (nazev metody) znovu
    nad vnorenym hashem. Vraci $error (undef nebo referenci na pole klicu chyb).

=cut

sub checkNested {
    my ($self, $check, $page, $func, $opt, $prefix, $error) = @_;

    foreach my $key (sort keys %{$opt}) {
        next if (ref($opt->{$key}) ne "HASH");
        next if (!$USER->isdefinedParam($prefix . $key));
        $error = $self->$check($page, $func, $opt->{$key}, $error);
    }

    return $error;
}

=head2 B<[Private] filledParam($prefix,$param)>

    Spolecny krok kontrol 'exist', 'validate' a 'unique': rozlozi zapis parametru z klice
    'parameters' ('<parametr>' nebo '<parametr>#<sloupec>') a vrati seznam
    ($parametr, $sloupec, @hodnoty), kde @hodnoty jsou vsechny NEPRAZDNE hodnoty parametru
    $prefix . $parametr z requestu v poradi, v jakem prisly. Prazdna hodnota se preskakuje
    jednotlive (prazdna prvni hodnota nevypina kontrolu ostatnich); parametr bez jedine neprazdne
    hodnoty vraci jen ($parametr, $sloupec) a nekontroluje se.

=cut

sub filledParam {
    my ($self, $prefix, $param) = @_;
    my ($pname, $cname) = $self->getPnameCname($param);
    return ($pname, $cname, grep { !isEmptyValue($_) } @{$USER->getParam($prefix . $pname, "all", []) || []});
}

=head2 B<[Private] invalidParam($error,$key,$page,$func,$param,$value)>

    Spolecny krok kontrol 'exist', 'validate' a 'unique': prida klic chyby $key do $error
    a zaloguje neplatnou hodnotu parametru $param (logInputError; hodnota pres $LOG->mask).
    Vraci $error (referenci na pole klicu chyb).

=cut

sub invalidParam {
    my ($self, $error, $key, $page, $func, $param, $value) = @_;
    push(@{$error}, $key);
    $self->fieldError($param, $key);
    $self->logInputError("Invalid input parameter: page:$page, func:$func, parameter:$param, value:'" . $LOG->mask($param, $value) . "' validate_result:'$key'");
    return $error;
}

=head2 B<[Private] validateByEntity($page,$func,$entity,$primary,$prefix,$params,$error)>

    Spolecne telo kontrol 'validate' a 'unique': kazdou neprazdnou hodnotu kazdeho parametru
    ze seznamu $params zvaliduje metodou sloupce entity $entity ('Entities::<X>') pres
    $ENTITIES->validate([ '<entity>::<sloupec><primary>', <parametr>, <hodnota> ]). $primary je
    prazdny retezec (jen validace hodnoty) nebo '::<primarni klic>' (validace s kontrolou
    unikatnosti). Vraci $error doplnene o klice chyb.

=cut

sub validateByEntity {
    my ($self, $page, $func, $entity, $primary, $prefix, $params, $error) = @_;

    foreach my $param (@{$params}) {
        my ($pname, $cname, @values) = $self->filledParam($prefix, $param);
        foreach my $value (@values) {
            my $result = $ENTITIES->validate([$entity . "::" . $cname . $primary, $pname, $value]);
            $error = $self->invalidParam($error, $result, $page, $func, $prefix . $pname, $value) if ($result);
        }
    }

    return $error;
}

=head2 B<[Private] checkExist($page,$func,$opt,$error)>

    Metoda overuje podle atributu 'exist' stranky existenci nebo neexistenci hodnot parametru
    v databazi - jednoducha kontrola, zda napr. id, e-mail nebo md5sum uz v dane tabulce
    a sloupci je, nebo neni. Hodnota se nejdrive protahne metodou sloupce entity (validace
    a uprava hodnoty) a pak se dotazem "SELECT 1 FROM <tabulka> WHERE <sloupec> = ?" pres DAO
    entity zjisti, zda existuje. Pokud se nazev parametru lisi od nazvu sloupce, pouzije se
    zapis '<parametr>#<sloupec>'.

    Atribut je pro kazdou funkci pole hashu ($opt je jeden z nich) s klici:

    prefix     = spolecny prefix vsech parametru v hashi (nepovinne)
    parameters = pole parametru, ktere se kontroluji
    entity     = nazev entity ('Entities::User'), jejiz tabulka a metody sloupcu se pouziji
    exist      = 1 = chyba, kdyz hodnota v DB existuje ('error_exist__<prefix><parametr>')
                 0 = chyba, kdyz hodnota v DB neexistuje ('error_not_exist__<prefix><parametr>')
    <parametr> = vnoreny hash stejne struktury, kontroluje se jen tehdy, kdyz je parametr
                 vyplneny (viz 'difadd' nize)

    $self->{'exist'} = {
        'login_form' => [
            {
                entity     => 'Entities::User',
                parameters => [ 'login', 'useremail#email' ],
                exist      => 0,
            },
        ],
        'myprofile_form' => [
            {
                entity     => 'Entities::User',
                parameters => [ 'uid', 'useremail#email' ],
                exist      => 1,
                difadd => {
                    prefix     => "different_",
                    entity     => 'Entities::UserAddress',
                    parameters => [ 'did' ],
                    exist      => 0,
                },
            },
        ],
    };

    Nevyplnene parametry a prazdne hodnoty se preskakuji (kazda neprazdna hodnota se kontroluje
    zvlast). Pokud hodnota neprojde validaci metodou sloupce, prida se
    'Internal_error-int_validate:<tabulka>:<sloupec>' (resenim je pridat na stranku i atribut
    'validate'). Chybejici entita nebo metoda sloupce se hlasi jako 'Internal_error-...', pad
    metody sloupce nebo dotazu jako 'Internal_error-entity_crashed:<entita>:<sloupec>'.
    Sdilena instance entity se pred kazdou hodnotou i po ni vycisti (clearAllMethod), takze
    neplatna hodnota jednoho requestu neovlivni dalsi.
    Vraci $error (undef nebo referenci na pole klicu chyb).

=cut

sub checkExist {
    my ($self, $page, $func, $opt, $error) = @_;

    return $error unless ($self->isExistPageAtribute($page, "exist", $func));

    my $prefix = (defined($opt->{'prefix'}) ? $opt->{'prefix'} : '');
    my @params = @{$opt->{'parameters'} || []};
    my $entity = $opt->{'entity'};
    my $exist  = $opt->{'exist'};

    unless ($entity) {
        push(@{$error}, "Internal_Error_atribute_entity_not_defined");
        return $error;
    }

    my ($entity_root, $entity_name) = split(/\:\:/, $entity);

    unless ($ENTITIES->isExistEntity($entity_name)) {
        $LOG->error("Entities:$entity_name not exists!");
        push(@{$error}, "Internal_error-entity_not_exist:$entity_name");
        return $error;
    }

    my $ENTITY     = $ENTITIES->getEntityObject($entity_name);
    my $table_name = $ENTITY->getTableName();

    foreach my $param (@params) {

        my ($pname, $cname, @values) = $self->filledParam($prefix, $param);
        next unless (@values);

        unless ($ENTITY->existsPublicMethodName($cname)) {
            $LOG->error("Entities:$entity_name method:$cname not exists!");
            push(@{$error}, "Internal_error-entity`s_name_not_exist:$entity_name:$cname");
            return $error;
        }

        foreach my $input (@values) {

            my ($invalid, $result);

            # Sdilena instance entity (jedna na proces): pred kazdou hodnotou i po ni se vycisti, jinak by
            # chyba jedne neplatne hodnoty vyradila kontrolu pro vsechny dalsi requesty. O neplatnosti
            # rozhoduje seznam chyb entity, ne error() - ta hlasi i chybu jineho dotazu na spojeni.
            my $ok = eval {
                local $SIG{__DIE__} = 'DEFAULT';
                $ENTITY->clearAllMethod();

                # Nad timto objektm nechceme provadet kontrolu na unikatnost
                $ENTITY->setUniqueCheckValue(0);

                # Validace + Oprava (uprava) hodnoty
                my $value = $ENTITY->$cname($input);

                $invalid = ((@{$ENTITY->getErrorList()} > 0) ? 1 : 0);

                unless ($invalid) {

                    # Dotaz jde pres DAO entity (jeji vlastni spojeni/dbid), ne natvrdo pres "db1".
                    my $SQL = $ENTITY->select("1 FROM $table_name WHERE $cname = ?", [$value]);
                    $result = $SQL->fetchrow_array();
                    $SQL->finish;
                }
                1;
            };
            my $crash = $@;

            # clearAllMethod vraci i kontrolu unikatnosti do vychoziho stavu (zapnuto)
            eval { local $SIG{__DIE__} = 'DEFAULT'; $ENTITY->clearAllMethod(); $ENTITY->setUniqueCheckValue(1); };

            unless ($ok) {
                chomp($crash);
                $LOG->error($crash);
                $LOG->error("ENTITY : $entity_name method:$cname exist check [ CRASHED ] page:$page, func:$func, parameter:$prefix$pname");
                push(@{$error}, "Internal_error-entity_crashed:$entity_name:$cname");
                next;
            }

            # Neplatna hodnota vznika v pripade, ze neprovedeme klasickou validaci a rovnou kontrolujeme
            # na existenci. Staci na strance pridat atribut 'validate', a tato chyba se nebude vyskytovat.
            my $key = (
                  $invalid                 ? "Internal_error-int_validate:$table_name:$cname"
                : ($result and $exist)     ? "error_exist__" . $prefix . $pname
                : (!$result and !$exist)   ? "error_not_exist__" . $prefix . $pname
                :                            undef
            );

            $error = $self->invalidParam($error, $key, $page, $func, $prefix . $pname, $input) if (defined($key));
        }
    }

    return $self->checkNested('checkExist', $page, $func, $opt, $prefix, $error);
}

=head2 B<[Private] checkParameters($page,$func,$opt,$error)>

    Metoda zvaliduje hodnoty parametru podle atributu 'validate' stranky tim, ze je necha
    zkontrolovat metodami sloupcu uvedene entity ($ENTITIES->validate). Pri neplatne hodnote
    prida do $error klic 'error_validate__<parametr>' (nazev parametru bez prefixu).
    Pokud se nazev parametru lisi od nazvu sloupce entity, pouzije se zapis '<parametr>#<sloupec>'.

    Atribut je pro kazdou funkci pole hashu ($opt je jeden z nich) s klici:

    prefix     = spolecny prefix vsech parametru v hashi (nepovinne)
    parameters = pole parametru, ktere se validuji
    entity     = nazev entity ('Entities::User'), jejimiz metodami sloupcu se hodnoty validuji
    <parametr> = vnoreny hash stejne struktury, kontroluje se jen tehdy, kdyz je parametr
                 vyplneny (viz 'difadd' nize); vnorovat lze libovolne hluboko

    $self->{'validate'} = {
        'login_form' => [
            {
                entity     => 'Entities::User',
                parameters => [ 'login', 'password#pass' ],
            },
        ],
        'myprofile_form' => [
            {
                entity     => 'Entities::User',
                parameters => [ 'difadd', 'firstname', 'sname#surname', 'firm', 'email', 'customer', 'town', 'street', 'streetnumber', 'zipcode' ],
                difadd => {
                    prefix     => "different_",
                    entity     => 'Entities::UserAddress',
                    parameters => [ 'firstname', 'surname', 'town', 'street', 'streetnumber', 'zipcode' ],
                },
            },
        ],
    };

    Nevyplnene parametry se preskakuji. Vraci $error (undef nebo referenci na pole klicu chyb).

=cut

sub checkParameters {
    my ($self, $page, $func, $opt, $error) = @_;

    return $error unless ($self->isExistPageAtribute($page, "validate", $func));

    my $prefix = (defined($opt->{'prefix'}) ? $opt->{'prefix'} : '');
    my @params = @{$opt->{'parameters'} || []};
    my $entity = $opt->{'entity'};

    unless ($entity) {
        push(@{$error}, "Internal_Error_atribute_entity_not_defined");
        return $error;
    }

    $error = $self->validateByEntity($page, $func, $entity, '', $prefix, \@params, $error);

    return $self->checkNested('checkParameters', $page, $func, $opt, $prefix, $error);
}

=head2 B<[Private] checkUnique($page,$func,$opt,$error)>

    Metoda kontroluje podle atributu 'unique' stranky unikatnost hodnot parametru v databazi
    pres entitu ($ENTITIES->validate s primarnim klicem). Pro kazdou hodnotu parametru 'primary'
    (pri INSERTu parametr v requestu chybi a pouzije se 0 = novy radek; pri UPDATE je to id
    radku, ktery se z kontroly vynecha) se hodnoty parametru zvaliduji metodami sloupcu entity
    se zapnutou kontrolou unikatnosti. Pri duplicite se prida klic 'error_validate_unique__<parametr>',
    pri neplatne hodnote 'error_validate__<parametr>'. Pokud se nazev parametru lisi od nazvu
    sloupce, pouzije se zapis '<parametr>#<sloupec>'.

    Atribut je pro kazdou funkci pole hashu ($opt je jeden z nich) s klici:

    prefix     = spolecny prefix vsech parametru v hashi (nepovinne)
    parameters = pole parametru, ktere se kontroluji
    entity     = nazev entity ('Entities::User')
    primary    = nazev parametru s primarnim klicem radku (povinne; pri INSERTu nemusi byt
                 v requestu, pak se kontroluje jako novy radek)
    <parametr> = vnoreny hash stejne struktury, kontroluje se jen tehdy, kdyz je parametr vyplneny

    $self->{'unique'} = {
        'login_form' => [
            {
                entity     => 'Entities::User',
                parameters => [ 'parameter1#column1', 'column2' ],
                primary    => 'columnPrimaryID',
            },
        ],
        'register_form' => [
            {
                entity     => 'Entities::User',
                primary    => 'columnPrimaryID',
                parameters => [ 'parameter1#column1', 'column2' ],
                column1 => {
                    prefix     => "different_",
                    entity     => 'Entities::UserAddress',
                    primary    => 'columnPrimaryID',
                    parameters => [ 'parameter1#column1', 'columnX' ],
                },
            },
        ],
    };

    Nevyplnene parametry se preskakuji. Vraci $error (undef nebo referenci na pole klicu chyb).

=cut

sub checkUnique {
    my ($self, $page, $func, $opt, $error) = @_;

    return $error unless ($self->isExistPageAtribute($page, "unique", $func));

    my $prefix  = (defined($opt->{'prefix'}) ? $opt->{'prefix'} : '');
    my @params  = @{$opt->{'parameters'} || []};
    my $entity  = $opt->{'entity'};
    my $primary = $opt->{'primary'};

    unless ($entity) {
        push(@{$error}, "Internal_Error_atribute_entity_not_defined");
        return $error;
    }
    unless ($primary) {
        push(@{$error}, "Internal_Error_atribute_primary_not_defined");
        return $error;
    }

    # Hodnota 0 je predkladana jako defaultni schvalne, bez ni by neslo validovat nad insertovanymi daty.
    foreach my $primaryValue (@{$USER->getParam($prefix . $primary, "all", [0])}) {

        # prazdny primarni klic = novy radek (0); objekt (upload) se bere jako retezec
        my $primaryID = (isEmptyValue($primaryValue) ? 0 : "$primaryValue");

        $error = $self->validateByEntity($page, $func, $entity, "::" . $primaryID, $prefix, \@params, $error);
    }

    return $self->checkNested('checkUnique', $page, $func, $opt, $prefix, $error);
}

=head2 B<[Private] checkRules($page,$func,$rules,$error)>

    Kontrola vstupnich hodnot podle pravidel v atributu 'rules' stranky:

    $self->{'rules'}->{'func'}->{'parametr'} = [
        [ 'is_numeric', 'error_num', 'parametr' ],
        [ 'is_enum', 'error_enum', 'parametr', 'a', 'b', 'c' ],
        [ 'Services::Nazev::is_pid', 'error_pid', 'parametr' ],
        [ 'Entities::Nazev::pid', 'error_pid', 'parametr' ],
        [ 'Pages::Nazev::metoda', 'error_x', 'parametr' ],
    ];

    Kazde pravidlo je pole:
      1. pozice:    nazev validacni metody - bez prefixu metoda objektu Libs::Validate, jinak
                    'Entities::<X>::<sloupec>', 'Services::<X>::<metoda>' nebo 'Pages::<X>::<metoda>'
      2. pozice:    klic chyby, ktery se pri neuspechu prida do $error
      3. pozice:    zastupne misto - engine sem pred volanim dosadi aktualni hodnotu parametru
      dalsi pozice: dalsi argumenty predane validacni metode

    Kontroluje se kazda neprazdna hodnota parametru zvlast (i za prazdnou prvni hodnotou);
    parametr bez neprazdne hodnoty se preskakuje. Hodnota poslana jako upload se vestavenym
    validatorum predava jako retezec (nazev souboru). Pri prvnim neuspesnem pravidle se
    zapamatuje jeho klic chyby a prejde se na dalsi parametr. Do logu se hodnota pise pres
    $LOG->mask (hesla a tokeny jako ***, jeden radek). Vraci $error doplnene o klice chyb.

=cut

sub checkRules {
    my ($self, $page, $func, $rules, $error) = @_;

    return undef unless ($self->isExistPageAtribute($page, "rules", $func));

    my $result = {};

  NEXT: foreach my $parameter_name (sort keys %{$rules || {}}) {
        my $arguments = $rules->{$parameter_name};
        next unless ($self->hasParamValue($parameter_name));
        foreach my $arg (@{$arguments || []}) {
            my $meth      = @{$arg}[0];
            my $error_txt = @{$arg}[1];
            foreach my $parameter_value (@{$USER->getParam($parameter_name, "all", [])}) {

                # prazdna hodnota se nevaliduje (jednotlive - ne cely parametr podle prvni hodnoty)
                next if (isEmptyValue($parameter_value));

                my $res = 0;

                # nahradime 2 pozici hodnotou parametru '$parameter_name' - v kopii pravidla, at hodnota
                # z requestu nezustava v atributu stranky sdilenem mezi requesty
                my $call = [@{$arg}];
                splice(@{$call}, 2, 1, $parameter_value);
                if ($meth =~ /Entities\:\:\S+\:\:\S+/) {
                    $res = $ENTITIES->validate($call);
                } elsif ($meth =~ /Services\:\:\S+\:\:\S+/) {
                    $res = $SERVICES->validate($call);
                } elsif ($meth =~ /Pages\:\:\S+\:\:\S+/) {
                    $res = $self->validate($call);
                } else {
                    $res = $VALIDATE->validate($call);
                }

                if (defined($res)) {
                    $result->{$error_txt} = 1;
                    $self->fieldError($parameter_name, $error_txt);
                    $self->logInputError("Invalid rule: $meth $parameter_name:" . $LOG->mask($parameter_name, $parameter_value));
                    next NEXT;
                } else {
                    $LOG->debug("Check rules: $parameter_name, parameter_value: " . $LOG->mask($parameter_name, $parameter_value) . ", method:$meth");
                }
            }
        }
    }

    foreach (sort keys %{$result}) { push(@{$error}, $_); }
    return $error;
}

=head2 B<[Private] validate([ 'Pages::<page>::<metoda>', $error_key, $value, @args ])>

    Zavola validacni metodu jine (nebo stejne) stranky z pravidla 'rules'. Metoda stranky musi
    vratit definovanou hodnotu = OK; undef = chyba -> vraci se $error_key. Pri padu metody
    stranku odregistruje, posle report, stranku znovu nacte a die - callPageFunc vyjimku
    odchyti a request skonci kodem 500 (proces bezi dal).

=cut

sub validate {
    my $self = shift;
    my @args = (@{$_[0]});

    my ($root, $page, $method) = split(/\:\:/, $args[0]);

    unless ($self->isExistPageMethod($page, $method)) {
        $LOG->error("Checking method Pages::$page::$method not exists!");
        return "Internal_error-page`s_method_not_exist:$page:$method";
    }

    my $result = undef;
    my $error  = $args[1];
    splice(@args, 0, 2);
    my $PAGE = $self->getPageObject($page);

    eval { local $SIG{__DIE__} = 'DEFAULT'; $result = $PAGE->$method(@args); };

    if ($@) {
        chomp($@);
        my $error = $@;
        $LOG->error($error);
        $LOG->error("PAGE : $page [ CRASHED ]");
        $self->moduleCrashed($page, $method, $error);
        die "Internal error, unknown method page:$page, method:$method\n";
    }

    return $error unless (defined($result));
    return undef;
}

=head2 B<[Private] logInputError($text)>

    Zaloguje chybu vstupu navstevnika zjistenou validaci (chybejici parametr, neplatna hodnota,
    nesplnene pravidlo). Neni to chyba aplikace, proto se nezapisuje urovni error: uroven urcuje
    conf log.validation_level - 'warning' (vychozi, [W]), 'error' (chovani pred verzi 3.0.0),
    'info' nebo 'debug'; jina hodnota znamena 'warning'. Zaznam nese paket a radek mista, kde
    validace chybu zjistila (ne teto metody).

=cut

sub logInputError {
    my ($self, $text) = @_;
    my $level = $CONF->getValue("log", "validation_level", "warning");
    $level = "warning" unless (defined($level) and !ref($level) and $level =~ /\A(?:error|warning|info|debug)\z/);

    # goto: metoda logu vidi jako volajiciho misto validace, ne tuto pomocnou metodu
    my $method = $LOG->can($level);
    @_ = ($LOG, $text);
    goto &{$method};
}

=head2 B<[Public] getLoadPagesList()>

    Vraci referenci na pole nazvu vsech aktualne nactenych stranek.

=cut

sub getLoadPagesList {
    my $self = shift;
    return $self->getLoadedList();
}

=head2 B<[Public] getPageObject($page)>

    Vraci instanci stranky $page, nebo undef (a zaloguje chybu), pokud neni nactena.

=cut

sub getPageObject {
    my ($self, $page) = @_;
    return $self->getModuleObject($page);
}

=head2 B<[Private] unknownModule($page)>

    Dotaz na objekt stranky, ktera neni nactena (prepisuje Libs::Loader::unknownModule): nazev
    stranky byva z requestu, do logu se proto pise pres $LOG->mask (jeden radek, zkraceny).

=cut

sub unknownModule {
    my ($self, $page) = @_;
    $LOG->error("Unknown page " . (defined($page) ? $LOG->mask('page', $page) : '(undef)') . " !");
    return undef;
}

=head2 B<[Private] getPageAtribute($page,$key,$value,$default)>

    Vraci atribut stranky $self->{$key}->{$value} (napr. 'defined' pro funkci 'form');
    bez $value vraci cely $self->{$key}. Pokud atribut neexistuje, vraci $default.

=cut

sub getPageAtribute {
    my ($self, $page, $key, $value, $default) = @_;
    return $default unless ($self->isExistPageAtribute($page, $key, $value));
    my $OBJ = $self->getPageObject($page);
    return $OBJ->{$key}->{$value} if (defined($value));
    return $OBJ->{$key};
}

=head2 B<[Private] getPnameCname($value)>

    Pomocna metoda validacnich metod (checkExist, checkParameters, checkUnique). Rozdeli zapis
    '<parametr>#<sloupec>' na seznam (nazev_parametru, nazev_sloupce); pokud zapis '#'
    neobsahuje, vraci ($value, $value).

=cut

sub getPnameCname {
    my ($self, $value) = @_;
    if ($value =~ /#/) {
        return split(/#/, $value);
    } else {
        return ($value, $value);
    }
}

=head2 B<[Public] isExistPage($page)>

    Vraci 1/0 podle toho, zda je stranka nactena.

=cut

sub isExistPage {
    my ($self, $page) = @_;
    return $self->isLoaded($page);
}

=head2 B<[Public] isExistPageMethod($page,$method)>

    Vraci 1/0 podle toho, zda ma nactena stranka verejnou metodu $method (dle Class::Inspector).

=cut

sub isExistPageMethod {
    my ($self, $page, $method) = @_;
    return $self->hasModuleMethod($page, $method);
}

=head2 B<[Private] isExistPageAtribute($page,$key,$value)>

    Vraci 1/0 podle existence atributu $self->{$key} (a pripadne podklice $value) ve strance.

=cut

sub isExistPageAtribute {
    my ($self, $page, $key, $value) = @_;
    return 0 if (!$self->isExistPage($page));
    my $OBJ = $self->getPageObject($page);
    return 0 if (!exists($OBJ->{$key}));
    return 1 if (!defined($value));
    return 0 if (ref($OBJ->{$key}) ne 'HASH');
    return 0 if (!exists($OBJ->{$key}->{$value}));
    return 1;
}

=head2 B<[Public] isExistPageFunc($page,$func)>

    Vraci 1 jen pokud metoda $func existuje A JE registrovana v $self->{'func'} stranky.
    Jen takove metody jsou volatelne pres ?page=X&func=Y.

=cut

sub isExistPageFunc {
    my ($self, $page, $func) = @_;
    return 0 if (!$self->isExistPage($page));
    return 0 if (!$self->isExistPageMethod($page, $func));
    return 0 if (ref($self->{'pages'}->{$page}->{'func'}) ne 'HASH');
    return 0 if (!defined($func) or !exists($self->{'pages'}->{$page}->{'func'}->{$func}));
    return 1;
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
    require Libs::Services;
    require Libs::Validate;
    require Libs::Entities;
    require Libs::Sites;
    $LOG      = new Libs::Log;
    $CONF     = new Libs::Config;
    $DBI      = new Libs::MyDBI;
    $USER     = new Libs::User;
    $WEB      = new Libs::Web;
    $SERVICES = new Libs::Services;
    $VALIDATE = new Libs::Validate;
    $ENTITIES = new Libs::Entities;
    $SITES    = new Libs::Sites;
}

1;
