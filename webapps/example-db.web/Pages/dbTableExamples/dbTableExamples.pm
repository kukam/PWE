package Pages::dbTableExamples::dbTableExamples;

=head1 NAME

Pages::dbTableExamples::dbTableExamples - ukazka prace s databazi: formular, sluzba nad entitou a strankovana tabulka

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $TABLE, $ACCOUNT);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Konstruktor stranky (vola ho loader pri startu enginu). Akce (?page=dbTableExamples&func=...):
      default - formular a strankovana tabulka uzivatelu (Services::DBTable); parametry tabulky
                z URL (trideni, strankovani) maji pravidla, chybna hodnota = 400
      create  - zalozi uzivatele (jen POST; povinny parametr fullname)
      toggle  - prepne stav uzivatele (jen POST; povinne parametry uid a active)

    Vzor pro vlastni stranky: vstup se overuje deklarativne (defined + rules), zapis jde jen
    metodou POST (atribut method; jina metoda = 405 s hlavickou Allow) s tokenem proti CSRF
    (conf http.csrf_check => 1 a [% INCLUDE templates/csrf.html %] ve formulari; bez tokenu 403)
    a hodnoty z databaze se v sablonach tisknou pres filtr html.

=cut

sub new {
    my ($class, $self, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI      = $dbi;
    $LOG      = $log;
    $CONF     = $conf;
    $USER     = $user;
    $WEB      = $web;
    $VALIDATE = $validate;
    $ENTITIES = $entities;

    $self->{'func'}->{'default'} = [];
    $self->{'func'}->{'create'}  = [];
    $self->{'func'}->{'toggle'}  = [];

    # akce, ktere meni data, prijimaji jen POST (engine jinak odpovi 405 a akci nezavola)
    $self->{'method'}->{'create'} = ['POST'];
    $self->{'method'}->{'toggle'} = ['POST'];

    $self->{'error'}->{'default'} = "error";
    $self->{'error'}->{'create'}  = "error";
    $self->{'error'}->{'toggle'}  = "error";

    # povinne parametry akci
    $self->{'defined'}->{'create'} = {parameters => ['fullname']};
    $self->{'defined'}->{'toggle'} = {parameters => ['uid', 'active']};

    # Pravidla (regularni vyrazy s \A a \z - znak $ by pripustil koncovy novy radek).
    # fullname: 1-128 znaku bez ridicich znaku (tabulka users: varchar(128)); HTML znaky nevadi,
    # protoze sablona hodnotu tiskne pres filtr html.
    $self->{'rules'}->{'create'}->{'fullname'} = [['is_regx', 'error_fullname', 'parameter', qr/\A[^\x00-\x1f\x7f]{1,128}\z/]];
    $self->{'rules'}->{'toggle'}->{'uid'}      = [['is_regx', 'error_uid', 'parameter', qr/\A[1-9][0-9]{0,9}\z/]];
    $self->{'rules'}->{'toggle'}->{'active'}   = [['is_regx', 'error_active_status', 'parameter', qr/\A[tf]\z/]];

    # Parametry, kterymi odkazy tabulky ridi Services::DBTable (trideni a strankovani): jen hodnoty,
    # ktere tabulka sama nabizi. Bez pravidel by slo z URL poslat maxrow=0 nebo cizi sloupec.
    # Sluzba si nic neuklada - stav tabulky nese adresa; tableid je nazev tabulky (volba name).
    $self->{'rules'}->{'default'}->{'tableid'}     = [['is_regx', 'error_table', 'parameter', qr/\Atable-user-list\z/]];
    $self->{'rules'}->{'default'}->{'gopage'}      = [['is_regx', 'error_table', 'parameter', qr/\A[1-9][0-9]{0,5}\z/]];
    $self->{'rules'}->{'default'}->{'maxrow'}      = [['is_regx', 'error_table', 'parameter', qr/\A(?:[1-9]|[1-9][0-9]|100)\z/]];
    $self->{'rules'}->{'default'}->{'nlimit'}      = [['is_regx', 'error_table', 'parameter', qr/\A(?:[1-9]|[1-4][0-9]|50)\z/]];
    $self->{'rules'}->{'default'}->{'ordercolumn'} = [['is_regx', 'error_table', 'parameter', qr/\A(?:uid|fullname|created|updated|active)\z/]];
    $self->{'rules'}->{'default'}->{'orderby'}     = [['is_regx', 'error_table', 'parameter', qr/\A(?:ASC|DESC)\z/]];

    bless $self, $class;
    return $self;
}

=head2 B<[Private] Site_Default($site)>

    Injektaz vzhledu Default (vola loader) - $WEB je od te chvile vzhled webu.

=cut

sub Site_Default {
    my ($self, $input) = @_;
    $WEB = $input;
}

=head2 B<[Private] Service_DBTable($service)>

    Injektaz sluzby DBTable z enginu (strankovane a tridene tabulky).

=cut

sub Service_DBTable {
    my ($self, $input) = @_;
    $TABLE = $input;
}

=head2 B<[Private] Service_Accounts($service)>

    Injektaz sluzby Accounts tohoto webu (zapis uzivatelu pres entitu User).

=cut

sub Service_Accounts {
    my ($self, $input) = @_;
    $ACCOUNT = $input;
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
    require Sites::Default::Default;
    require Services::DBTable::DBTable;
    require Services::Accounts::Accounts;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Sites::Default::Default;
    $TABLE    = new Services::DBTable::DBTable;
    $ACCOUNT  = new Services::Accounts::Accounts;
}

=head2 B<[Public] default()>

    Vykresli stranku s formularem a tabulkou uzivatelu. Pri AJAX requestu (odkazy trideni
    a strankovani) posle jen novy obsah tabulky.

=cut

sub default {
    my $self = shift;

    # page a func vyslovne: odkazy trideni a strankovani maji vest na tuto akci, i kdyz stranku
    # prave vykresluje create nebo toggle (DBTable by jinak pouzil akci aktualniho requestu)
    my $table = $TABLE->genTable(
        name         => 'table-user-list',
        page         => 'dbTableExamples',
        func         => 'default',
        tmpl         => "Pages/dbTableExamples/accountTable.html",
        query        => "uid, fullname, active, created, updated FROM users",
        conditions   => [],
        ordercolumn  => "uid",
        ordercolumns => [qw(uid fullname created updated active)],    # sloupce, podle kterych smi navstevnik radit
        orderby      => "DESC",
        groupby      => "",
        maxrow       => 7,
    );

    $WEB->setIDP("dbTableExamples");
    if ($USER->getParam("ajax_request", 0, undef)) {
        $WEB->printHttpHeader('type' => 'ajax');
        $WEB->printAjaxLayout(
            ajax_id   => [(defined($table->{'name'}) ? $table->{'name'} : $table->{'id'})],
            ajax_tmpl => [$table->{'tmpl'}],
            ajax_data => {table => $table},
        );
    } else {
        $WEB->printHttpHeader();
        $WEB->printHtmlHeader();
        $WEB->printHtmlLayout(
            'html_main' => "Pages/dbTableExamples/main.html",
            'table'     => $table,
        );
    }
    return;
}

=head2 B<[Public] create()>

    Zalozi uzivatele se jmenem z parametru fullname. Metodu (POST), token proti CSRF i vstup
    (defined + rules) uz overil engine. Po zapisu presmeruje na stranku s tabulkou (POST ->
    redirect -> GET: obnoveni stranky formular neodesle znovu); vysledek tam zobrazi messenger.

=cut

sub create {
    my $self = shift;

    my $uid = $ACCOUNT->createAccount($USER->getParam("fullname", 0, undef));
    if (defined($uid)) {
        $WEB->setMessenger("Pages/dbTableExamples/msg.html", msg_allright => ['ok_account_created']);
    } else {
        $WEB->setMessenger("Pages/dbTableExamples/msg.html", msg_error => ['error_account_created']);
    }

    # redirect() posle pri AJAX requestu hlavicku pro pwe.js, jinak 303 See Other
    $WEB->redirect($WEB->url(page => 'dbTableExamples', func => 'default'));
    return;
}

=head2 B<[Public] toggle()>

    Nastavi uzivateli uid stav active (t/f). Metodu (POST), token proti CSRF, uid i active uz
    overil engine. Pri AJAX requestu vymeni jen tlacitko v radku tabulky a tiskne do nej stav,
    ktery je po zapisu skutecne v databazi (pri chybe puvodni); jinak presmeruje na stranku
    s tabulkou.

=cut

sub toggle {
    my $self = shift;

    my $uid    = $USER->getParam('uid',    0, undef);
    my $active = $USER->getParam('active', 0, undef);

    my $ok = $ACCOUNT->setActive($uid, $active);
    if (!defined($ok)) {
        $WEB->setMessenger("Pages/dbTableExamples/msg.html", msg_error => ['error_active_status']);
        $active = ($active eq 't') ? 'f' : 't';    # zapis se nepovedl: tlacitko zustava v puvodnim stavu
    } else {
        $WEB->setMessenger("Pages/dbTableExamples/msg.html", msg_allright => [($active eq 't') ? 'enable_active_status' : 'disable_active_status'], disable_scrolltomessenger => 1);
    }

    if ($USER->getParam("ajax_request", 0, undef)) {
        $WEB->setIDP("dbTableExamples");
        $WEB->printHttpHeader('type' => 'ajax');
        $WEB->printAjaxLayout(
            ajax_id   => ["columnid-$uid"],
            ajax_tmpl => ["Pages/dbTableExamples/activebtn.html"],
            ajax_data => {uid => $uid, active => $active},
        );
        return;
    }
    $WEB->redirect($WEB->url(page => 'dbTableExamples', func => 'default'));
    return;
}

=head2 B<[Public] error($error)>

    Chyby validace (pole klicu error_*): zobrazi je v messengeru. AJAX request a chybne parametry
    tabulky (akce default) konci stavem 400 - stranka se s odmitnutymi hodnotami znovu nevykresluje;
    jinak se vykresli stranka s formularem.

=cut

sub error {
    my ($self, $error) = @_;

    $WEB->setMessenger("Pages/dbTableExamples/msg.html", msg_error => $error);
    return 400 if ($USER->getParam("ajax_request", 0, undef));
    return 400 if (($USER->getFunc() || 'default') eq 'default');
    return $self->default();
}

1;
