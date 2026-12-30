package Services::DBTable::DBTable;

=head1 NAME

Services::DBTable::DBTable - generator strankovanych a raditelnych tabulek z SQL dotazu (genTable)

=head1 POPIS

    Sluzba si nic neuklada: do databaze nezapisuje a zadnou vlastni tabulku ani entitu
    nepotrebuje. Dotaz, vazane hodnoty a vychozi nastaveni dava stranka pri kazdem volani
    genTable; to, co si zvolil navstevnik (strana, razeni, pocet radku), nese adresa requestu.
    Odkazy v sablonach pagination.html / orderby.html / pager.html (v adresari sluzby) proto
    posilaji cely stav tabulky a adresu jde ulozit do zalozek nebo poslat dal.

    Parametry requestu (tableid, gopage, ordercolumn, orderby, maxrow, nlimit) jsou vstup od
    navstevnika: plati jen pro tabulku, jejiz id se shoduje s tableid, sloupec razeni musi byt
    identifikator (volitelne jen z vyjmenovanych - ordercolumns), pocet radku na strance, pocet
    cisel stranek a cislo strany maji meze. Filtr stranky (dalsi parametry dotazu) se do odkazu
    tabulky predava volbou appendurl.

    Konfigurace (conf sekce http): dbtable_maxrow_max (nejvyssi pocet radku na strance z requestu,
    vychozi 200).

    Do verze 2.x sluzba ukladala nastaveni kazde tabulky do databaze (tabulka dbtable, radek pro
    kazdou dvojici session a tabulka) a dotaz pro dalsi requesty brala z tohoto radku, ne od
    stranky. Tabulka dbtable ani entita DBTable uz se nepouzivaji.

=cut

use strict;
use Digest::MD5 ();

# Vychozi meze hodnot z requestu (viz genTableOptions).
our $MAXROW_MAX = 200;    # radku na strance (conf http.dbtable_maxrow_max, volba maxrow_max)
our $NLIMIT_MAX = 50;     # cisel stranek ve strankovani

# Sloupec razeni z requestu: identifikator, volitelne s nazvem tabulky ("fullname", "u.fullname").
our $ORDERCOLUMN_RE = qr/^[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)?\z/;

# Id tabulky v adrese (parametr tableid): nazev tabulky, pokud ma jen tyto znaky (viz tableId).
our $TABLEID_RE = qr/\A[A-Za-z0-9_.\-]{1,64}\z/;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

=head2 B<[Public] new($conf,$log,$validate,$dbi,$entities,$user,$web)>

    Sluzba generatoru strankovanych/raditelnych tabulek z SQL dotazu. Stav tabulky (strana,
    razeni, pocet radku) cte z parametru requestu, nic neuklada. Do stranky se injektuje
    metodou Service_DBTable.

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

    my $self = {};

    bless $self, $class;
    return $self;
}

=head2 B<[Public] genTable(%opt)>

    Generator strankovane a raditelne tabulky z SQL dotazu. Zkratka za
    genTableData(genTableOptions(%opt)): z %opt a z parametru requestu sestavi nastaveni
    tabulky, provede dotaz a vrati data pro sablonu. Nic neuklada.

    # VSTUP
    my $table = $TABLE->genTable(
        name        => "nazev tabulky; z nej vznika id tabulky v odkazech (parametr tableid). Vice tabulek na jedne strance = kazda svuj nazev",
        id          => "id tabulky v odkazech, kdyz se ma lisit od name (jen znaky A-Z a-z 0-9 _ . -)",
        dbid        => "id databaze z conf, def db1",
        page        => "page, ktera se vola pri razeni/strankovani, def aktualni page",
        func        => "func, ktera se vola pri razeni/strankovani, def aktualni func",
        script      => "cesta pred nazvem skriptu v odkazech, def '/' (nazev skriptu doplni getScriptName)",
        appendurl   => "retezec pripojeny k URL odkazu, napr. 'uid=5&tab=1' - patri sem parametry filtru, podle kterych stranka sklada dotaz",
        tmpl        => "cesta k sablone tabulky; metoda ji nerenderuje, jen ji vraci v klici tmpl (pro ajax_tmpl)",
        query       => "cast dotazu za SELECT, napr. '* FROM tabulka WHERE active = ?'",
        conditions  => ['hodnoty pro placeholdery ? v query'],
        groupby     => "cely SQL fragment vcetne klicoveho slova, napr. 'GROUP BY sloupec1,sloupec2'",
        ordercolumn => "vychozi sloupec, podle ktereho se radi",
        ordercolumns => ['sloupce, podle kterych smi navstevnik radit (parametr ordercolumn); bez teto volby libovolny identifikator'],
        orderby     => "vychozi smer razeni ASC/DESC, def ASC (jina hodnota = ASC)",
        maxrow      => "vychozi pocet radku na strance, def 40",
        maxrow_max  => "nejvyssi pocet radku na strance, ktery si smi navstevnik vyzadat parametrem maxrow, def conf http.dbtable_maxrow_max (200), nejmene maxrow",
        nlimit      => "kolik cisel stranek se zobrazi ve strankovani pod tabulkou, def 10",
        gopage      => "vychozi strana, def 1",
        reset       => "1/0 cislo strany z requestu se nepouzije (tabulka zacne od vychozi strany)",
        resetall    => "1/0 z requestu se nepouzije nic (strana, razeni, pocet radku) - plati jen hodnoty z %opt",
    );

    Dotaz (query, conditions, groupby) plati vzdy ten, ktery stranka prave predala. Parametry
    requestu tableid, gopage, ordercolumn, orderby, maxrow a nlimit (posilaji je odkazy sablon
    pagination.html, pager.html a orderby.html) se pouziji jen pro tabulku, jejiz id se shoduje
    s tableid (nebo nazev s parametrem tablename); stejne tak reset=1 a resetall=1 z requestu.
    Protoze se nic neuklada, nese kazdy odkaz cely stav: odkazy strankovani i razeni a pocet
    radku, odkazy razeni pocet radku (razeni zacina od prvni strany). Vlastni odkaz sestav
    z klicu pagestate / orderstate vystupu.

    Parametry requestu maji meze: ordercolumn musi byt identifikator ("sloupec" nebo
    "tabulka.sloupec"; s volbou ordercolumns jen sloupec z tohoto seznamu nebo vychozi
    ordercolumn), maxrow 1..maxrow_max, nlimit 1..50, gopage 1..pocet stran. Hodnoty mimo meze
    se ignoruji nebo oriznou.

    # VYSTUP - hash: id, name, dbid, page, func, script, appendurl, tmpl, query, groupby,
    # ordercolumn, orderby, maxrow, nlimit, gopage, rowcount, endpage a dale rows (pole hashu
    # = radky vysledku), pagelist (cisla stranek pro strankovani), select (vysledny SQL pro
    # ladeni), conditions (pole), appendmap (hash z appendurl), pagestate a orderstate (stav
    # tabulky pro odkazy, viz stateUrl) a error (1, pokud dotaz skoncil chybou - rows je pak
    # prazdne pole). Hodnoty script a appendurl jsou upravene pro vlozeni do odkazu (viz safeUrl).
    print Dumper($table);

=cut

sub genTable {
    my ($self, %opt) = @_;
    return $self->genTableData($self->genTableOptions(%opt));
}

=head2 B<[Public] genTableOptions(%opt)>

    Prvni krok genTable: z %opt (stejne klice jako u genTable) a z parametru requestu
    (tableid, gopage, ordercolumn, orderby, maxrow, nlimit, reset, resetall) sestavi objekt
    nastaveni tabulky (Services::DBTable::Options - kazda hodnota ma metodu, ktera ji vraci
    a s argumentem nastavuje). Nic necte z databaze a nic do ni neuklada.

    Hodnoty z requestu se prijimaji jen v mezich popsanych u genTable a jen pro tabulku, kterou
    request jmenuje. Vychozi hodnoty z %opt si objekt nese do genTableData (podle nich se pozna,
    co musi byt v odkazech).

    Hodi se, kdyz je potreba nastaveni jeste upravit v kodu pred provedenim dotazu
    (if je zde jen ukazka moznosti rozsireni logiky):

    my $TO = $TABLE->genTableOptions(%opt);    # stejne klice jako u genTable
    if ($TO->gopage() > 1) {
        $TO->gopage(5);
    }
    my $table = $TABLE->genTableData($TO);

=cut

sub genTableOptions {
    my ($self, %opt) = @_;

    # PARAMETERS
    my $optconditions = $opt{'conditions'};
    my $paramid       = $USER->getParam("tableid");
    my $paramname     = $USER->getParam("tablename");

    my $page        = ($opt{'page'} ? $opt{'page'} : $USER->getValue("page", undef, "unknown"));
    my $func        = ($opt{'func'} ? $opt{'func'} : $USER->getValue("func", undef, "unknown"));
    my $script      = ($opt{'script'} ? $opt{'script'} : "/");
    my $scriptname  = $WEB->getScriptName();
    my $appendurl   = ($opt{'appendurl'} ? $opt{'appendurl'} : "");
    my $name        = (defined($opt{'name'}) ? $opt{'name'} : undef);
    my $id          = $self->tableId(defined($opt{'id'}) ? $opt{'id'} : $name);
    my $dbid        = (defined($opt{'dbid'}) ? $opt{'dbid'} : "db1");
    my $query       = (defined($opt{'query'}) ? $opt{'query'} : "");
    my $groupby     = ($opt{'groupby'} ? $opt{'groupby'} : "");
    my $tmpl        = ($opt{'tmpl'} ? $opt{'tmpl'} : undef);
    my $orderby     = ((defined($opt{'orderby'}) and (uc($opt{'orderby'}) eq "DESC")) ? "DESC" : "ASC");
    my $ordercolumn = ($opt{'ordercolumn'} ? $opt{'ordercolumn'} : undef);
    my $gopage      = (($opt{'gopage'} and ($opt{'gopage'} =~ /^\d{1,9}$/)) ? int($opt{'gopage'}) : 1);
    my $maxrow      = (($opt{'maxrow'} and ($opt{'maxrow'} =~ /^\d{1,9}$/)) ? int($opt{'maxrow'}) : 40);
    my $nlimit      = (($opt{'nlimit'} and ($opt{'nlimit'} =~ /^\d{1,4}$/)) ? int($opt{'nlimit'}) : 10);

    # MEZE HODNOT Z REQUESTU
    my $maxrow_max = $opt{'maxrow_max'};
    $maxrow_max = $CONF->getValue("http", "dbtable_maxrow_max", $MAXROW_MAX) unless (defined($maxrow_max) and ($maxrow_max =~ /^\d{1,9}$/) and ($maxrow_max > 0));
    $maxrow_max = $MAXROW_MAX unless (defined($maxrow_max) and ($maxrow_max =~ /^\d{1,9}$/) and ($maxrow_max > 0));
    $maxrow_max = $maxrow if ($maxrow_max < $maxrow);    # vlastni volba stranky plati vzdy
    my $nlimit_max = (($nlimit > $NLIMIT_MAX) ? $nlimit : $NLIMIT_MAX);

    # povolene sloupce razeni (jen pro hodnotu z requestu; vychozi sloupec stranky je povolen vzdy)
    my $allowed = undef;
    if (ref($opt{'ordercolumns'}) eq 'ARRAY') {
        $allowed = {map { $_ => 1 } grep { defined($_) and length($_) } @{$opt{'ordercolumns'}}};
        $allowed->{$ordercolumn} = 1 if (defined($ordercolumn));
    }

    # TABLE OBJECT: vse od stranky, nic ulozeneho
    my $TO = Services::DBTable::Options->new(
        'id'          => $id,
        'name'        => $name,
        'dbid'        => $dbid,
        'page'        => $page,
        'func'        => $func,
        'script'      => $script . $scriptname . "?page=" . $page . "\&func=" . $func,
        'appendurl'   => $appendurl,
        'tmpl'        => $tmpl,
        'query'       => $query,
        'conditions'  => ((ref($optconditions) eq 'ARRAY') ? [@{$optconditions}] : []),
        'groupby'     => $groupby,
        'ordercolumn' => $ordercolumn,
        'orderby'     => $orderby,
        'maxrow'      => $maxrow,
        'nlimit'      => $nlimit,
        'gopage'      => $gopage,
        'rowcount'    => undef,
        'endpage'     => 0,
    );

    # vychozi hodnoty stranky pro genTableData a stateUrl
    $TO->{'defaults'} = {'maxrow' => $maxrow, 'nlimit' => $nlimit, 'ordercolumn' => $ordercolumn, 'orderby' => $orderby};

    # Parametry requestu plati jen pro tabulku, kterou request jmenuje (tableid nebo tablename) -
    # jinak by razeni jedne tabulky preradilo vsechny tabulky na strance.
    my $match = 0;
    $match = 1 if (defined($paramid)   and ($paramid eq $id));
    $match = 1 if (defined($paramname) and defined($name) and ($paramname eq $name));

    my $reset    = (($opt{'reset'}    or ($match and $USER->getParam("reset",    0, 0))) ? 1 : 0);
    my $resetall = (($opt{'resetall'} or ($match and $USER->getParam("resetall", 0, 0))) ? 1 : 0);

    if ($match and !$resetall) {

        my $param = sub { my $value = $USER->getParam($_[0]); return ((defined($value) and !ref($value)) ? $value : ""); };

        # SETNEME ZMENY POZADOVANE UZIVATELEM (jen hodnoty v mezich, ostatni se ignoruji)
        $TO->orderby("$1") if ($param->("orderby") =~ /^(ASC|DESC)\z/);

        # sloupec razeni: identifikator, zadne pomlcky ("uid--" by zbytek dotazu vcetne LIMIT
        # zmenil v komentar) a je-li dan seznam ordercolumns, jen sloupec z neho
        my $pcolumn = $param->("ordercolumn");
        if (($pcolumn =~ $ORDERCOLUMN_RE) and (length($pcolumn) <= 64) and (!$allowed or $allowed->{$pcolumn})) {
            $TO->ordercolumn($pcolumn);
        } elsif (length($pcolumn)) {
            $LOG->warning("DBTable: ordercolumn from request rejected: " . $self->logText($pcolumn));
        }

        # cisla: prilis dlouhe cislo = nejvyssi hodnota, nula se ignoruje
        my $number = sub {
            my ($value, $max) = @_;
            return undef unless ($value =~ /^\d+\z/);
            return (((length($value) > 9) or ($value > $max)) ? $max : int($value));
        };

        my $pmaxrow = $number->($param->("maxrow"), $maxrow_max);
        $TO->maxrow($pmaxrow) if ($pmaxrow);
        my $pnlimit = $number->($param->("nlimit"), $nlimit_max);
        $TO->nlimit($pnlimit) if ($pnlimit);

        unless ($reset) {
            my $pgopage = $number->($param->("gopage"), 999999999);
            $TO->gopage(($pgopage < 1) ? 1 : $pgopage) if (defined($pgopage));    # horni mez (pocet stran) hlida genTableData
        }
    }

    return $TO;
}

=head2 B<[Private] tableId($name)>

    Vraci id tabulky pro odkazy (parametr tableid) odvozene z nazvu: nazev sam, pokud ma jen
    znaky A-Z a-z 0-9 _ . - a nejvys 64 znaku; jinak "t" a 16 znaku otisku nazvu (id je cast
    adresy a atributu HTML, jine znaky v nem byt nesmi). Bez nazvu vraci "table" - vice tabulek
    na jedne strance proto potrebuje nazvy, jinak by parametry requestu platily pro vsechny.

=cut

sub tableId {
    my ($self, $name) = @_;

    return "table" unless (defined($name) and !ref($name) and length($name));
    return "$name" if ($name =~ $TABLEID_RE);

    my $bytes = "$name";
    utf8::encode($bytes) if (utf8::is_utf8($bytes));
    return "t" . substr(Digest::MD5::md5_hex($bytes), 0, 16);
}

=head2 B<[Private] stateUrl($TO,$with_order)>

    Vraci stav tabulky jako cast adresy pro odkazy: "tableid=<id>" a za nim jen to, co se lisi
    od vychozich hodnot stranky - "&maxrow=N", "&nlimit=N" a s $with_order take razeni
    ("&ordercolumn=<sloupec>&orderby=<ASC|DESC>"). Cislo strany v nem neni, to si odkaz pridava
    sam. Sloupec razeni se do adresy dava jen jako identifikator (jinou hodnotu by dalsi request
    stejne neprijal). Vysledek neobsahuje znaky, ktere by se musely v odkazu kodovat.

    Vystup genTableData ho nabizi ve dvou klicich: pagestate (s razenim; odkazy strankovani)
    a orderstate (bez razeni; odkazy razeni, ktere sloupec a smer doplnuji samy).

=cut

sub stateUrl {
    my ($self, $TO, $with_order) = @_;

    my $defaults = ((ref($TO->{'defaults'}) eq 'HASH') ? $TO->{'defaults'} : {});
    my @parts    = ("tableid=" . $self->tableId($TO->id()));

    if ($with_order) {
        my $column    = (defined($TO->ordercolumn()) ? $TO->ordercolumn() : "");
        my $defcolumn = (defined($defaults->{'ordercolumn'}) ? $defaults->{'ordercolumn'} : "");
        my $orderby   = ((defined($TO->orderby()) and (uc($TO->orderby()) eq "DESC")) ? "DESC" : "ASC");
        my $deforder  = (defined($defaults->{'orderby'}) ? $defaults->{'orderby'} : "ASC");

        if (($column ne $defcolumn) or ($orderby ne $deforder)) {
            push(@parts, "ordercolumn=" . $column) if (($column ne $defcolumn) and ($column =~ $ORDERCOLUMN_RE) and (length($column) <= 64));
            push(@parts, "orderby=" . $orderby);
        }
    }

    foreach my $key ('maxrow', 'nlimit') {
        my $value = $TO->$key();
        next unless (defined($value) and ($value =~ /^\d{1,9}\z/) and ($value > 0));
        next if (defined($defaults->{$key}) and ($defaults->{$key} == $value));
        push(@parts, $key . "=" . int($value));
    }

    return join("&", @parts);
}

=head2 B<[Private] unsafeOrderColumn($value)>

    Vraci 1, pokud by $value v ORDER BY zalozila SQL komentar nebo dalsi prikaz (obsahuje "--",
    "/*", "*/", strednik, "#" nebo ridici znak), jinak 0. Kontroluje se i hodnota z %opt
    a hodnota nastavena kodem v objektu nastaveni - jde primo do textu dotazu.

=cut

sub unsafeOrderColumn {
    my ($self, $value) = @_;
    return 0 unless (defined($value) and length($value));
    return (($value =~ m{--|/\*|\*/|;|\#|[\x00-\x1F\x7F]}) ? 1 : 0);
}

=head2 B<[Private] logText($value)>

    Vraci hodnotu upravenou pro zapis do logu: nejvys 64 znaku, ridici znaky (i konec radku)
    nahrazene mezerou, undef jako prazdny retezec. Hodnota z requestu nesmi v logu zalozit
    vlastni radek.

=cut

sub logText {
    my ($self, $value) = @_;
    return "" unless (defined($value));
    $value = substr("$value", 0, 64);
    $value =~ s/[\x00-\x1F\x7F]/ /g;
    return $value;
}

=head2 B<[Private] safeUrl($url)>

    Upravi cast adresy (script, appendurl) pro vlozeni do odkazu v sablonach sluzby: vsechny
    znaky krome pismen, cislic a - . _ ~ % & = + / : ? , @ ! * zakoduje jako %XX (znak %
    jen tehdy, kdyz za nim nejsou dve hexadecimalni cislice). Vysledek neobsahuje uvozovky,
    apostrof, zpetne lomitko, < > # ani strednik, takze hodnotou nejde opustit atribut href
    ani retezec JavaScriptu v onclick (sablona templates/href.tmpl); uz zakodovana adresa se
    nemeni. Hodnoty parametru s jinymi znaky maji byt URL-kodovane uz od volajiciho.

=cut

sub safeUrl {
    my ($self, $url) = @_;

    return $url unless (defined($url) and length($url));

    utf8::encode($url) if (utf8::is_utf8($url));
    $url =~ s/%(?![0-9A-Fa-f]{2})/%25/g;
    $url =~ s/([^A-Za-z0-9\-._~%&=+\/:?,\@!*])/sprintf("%%%02X", ord($1))/ge;

    return $url;
}

=head2 B<[Public] genTableData($TO)>

    Druhy krok genTable. $TO je objekt nastaveni z genTableOptions. Metoda zjisti celkovy
    pocet radku dotazu (rowcount) a pocet stran (endpage), aktualni stranu orizne do rozsahu
    1..endpage a provede vlastni SELECT s ORDER BY a LIMIT/OFFSET pro aktualni stranku
    (podporuje mysql/mariadb a postgres). Do databaze nic nezapisuje.

    Pocet radku na strance mensi nez 1 se nahradi vychozim (zadne deleni nulou), smer razeni
    jiny nez ASC/DESC je ASC a sloupec razeni, ktery by v SQL zalozil komentar, se nepouzije.
    Kdyz dotaz s razenim selze (napr. neexistujici sloupec z requestu), razeni se vrati na
    vychozi sloupec stranky a dotaz se zopakuje. Chyba dotazu nekonci vyjimkou: rows je prazdne
    pole a klic error je 1.

    Vraci hash s hodnotami nastaveni (id, name, dbid, page, func, script, appendurl, tmpl,
    query, groupby, ordercolumn, orderby, maxrow, nlimit, gopage, rowcount, endpage) doplneny
    o rows (pole hashu = radky vysledku), pagelist (cisla stranek z genTablePageList),
    select (vysledny SQL pro ladeni), conditions (pole vazanych hodnot), appendmap (hash
    klic => hodnota rozparsovany z appendurl), pagestate a orderstate (stav tabulky pro odkazy,
    viz stateUrl) a error (1/0). Hodnoty script a appendurl jsou upravene pro vlozeni do odkazu
    (safeUrl).

=cut

sub genTableData {
    my ($self, $TO) = @_;

    my $defaults = ((ref($TO->{'defaults'}) eq 'HASH') ? $TO->{'defaults'} : {});
    my $dbid     = $TO->dbid();
    my $error    = 0;

    # CONDITIONS
    my $conditions = ((ref($TO->conditions()) eq 'ARRAY') ? $TO->conditions() : []);

    my $query   = (defined($TO->query())   ? $TO->query()   : "");
    my $groupby = (defined($TO->groupby()) ? $TO->groupby() : "");

    # ZJISTIME SI MAX.POCET RADKU
    my $SQL = $DBI->select($dbid, "count(*) FROM (SELECT " . $query . " " . $groupby . ") mytemptablename", $conditions);
    $error = 1 if ($DBI->error($dbid));
    my ($rowcount) = (($SQL and !$error) ? $SQL->fetchrow_array() : ());
    $SQL->finish if ($SQL);
    $rowcount = 0 unless (defined($rowcount) and ($rowcount =~ /^\d+$/));
    $TO->rowcount($rowcount);

    # POCET RADKU NA STRANCE (nikdy mensi nez 1 - delilo by se nulou)
    my $maxrow = $TO->maxrow();
    unless (defined($maxrow) and ($maxrow =~ /^\d+$/) and ($maxrow > 0)) {
        $maxrow = ($defaults->{'maxrow'} || 40);
        $TO->maxrow($maxrow);
    }

    # POCET CISEL STRANEK
    my $nlimit = $TO->nlimit();
    unless (defined($nlimit) and ($nlimit =~ /^\d+$/) and ($nlimit > 0)) {
        $nlimit = ($defaults->{'nlimit'} || 10);
        $TO->nlimit($nlimit);
    }

    # POCET STRAN
    my $endpage = int(($rowcount + $maxrow - 1) / $maxrow);
    $TO->endpage($endpage);

    # AKTUALNI STRANA V ROZSAHU 1..endpage (strana 0 = zaporny OFFSET, strana za koncem = prazdna tabulka)
    my $gopage = $TO->gopage();
    $gopage = 1 unless (defined($gopage) and ($gopage =~ /^\d+$/) and ($gopage > 0));
    $gopage = $endpage if (($endpage > 0) and ($gopage > $endpage));
    $gopage = 1 if ($endpage < 1);
    $TO->gopage($gopage);

    # RAZENI
    my $driver      = $DBI->getDbDriver($dbid);
    my $ordercolumn = $TO->ordercolumn();
    my $orderby     = ((defined($TO->orderby()) and (uc($TO->orderby()) eq "DESC")) ? "DESC" : "ASC");
    $TO->orderby($orderby);
    if ($self->unsafeOrderColumn($ordercolumn)) {
        $LOG->error("DBTable: unsafe ordercolumn ignored: " . $self->logText($ordercolumn));
        $ordercolumn = undef;
        $TO->ordercolumn(undef);
    }

    # SELECT
    my $offset = int($maxrow) * (int($gopage) - 1);
    my $build  = sub {
        my ($column) = @_;
        my $sql = $query . " " . $groupby . " " . ((defined($column) and length($column)) ? "ORDER BY " . $column . " " . $orderby : "");
        if (($driver eq "mysql") or ($driver eq "mariadb")) {
            return $sql . " LIMIT " . $offset . "," . int($maxrow);
        } elsif ($driver eq "postgres") {
            return $sql . " LIMIT " . int($maxrow) . " OFFSET " . $offset;
        }
        return "";
    };

    # NASYPEME OBSAH TABULKY DO ATRIBUTU 'rows'
    my $rows   = [];
    my $select = $build->($ordercolumn);
    unless ($error) {
        my $SQL1 = $DBI->select($dbid, $select, $conditions);
        if ($DBI->error($dbid) and defined($ordercolumn) and length($ordercolumn)) {

            # Razeni podle sloupce, ktery dotaz nezna: vratime vychozi razeni stranky a zkusime to znovu.
            $SQL1->finish if ($SQL1);
            my $default = $defaults->{'ordercolumn'};
            $default = undef if ((defined($default) and ($default eq $ordercolumn)) or $self->unsafeOrderColumn($default));
            $LOG->error("DBTable: query with ordercolumn " . $self->logText($ordercolumn) . " failed, ordering reset");
            $ordercolumn = $default;
            $TO->ordercolumn($ordercolumn);
            $select = $build->($ordercolumn);
            $SQL1   = $DBI->select($dbid, $select, $conditions);
        }
        if ($DBI->error($dbid)) {
            $error = 1;
        } elsif ($SQL1) {
            while (my $row = $SQL1->fetchrow_hashref) { push(@{$rows}, $row); }
        }
        $SQL1->finish if ($SQL1);
    }

    # DATA PRO SABLONU
    my $table = $TO->getMirroredData();

    $table->{'rows'}  = $rows;
    $table->{'error'} = $error;

    # POLE PRO SPRAVNE SESTROJENI PAGOVACIHO MECHANIZMU
    $table->{'pagelist'} = $self->genTablePageList($table->{'gopage'}, $table->{'endpage'}, $table->{'nlimit'});

    # PRO DEBUG ZAPISUJEME JESTE POHLED NA FINALNI SELECT KTERY SE PROVEDL
    $table->{'select'} = $select;

    $table->{'conditions'} = $conditions;

    # Vytvorime jednoduchou hash mapu appendru (hodnota smi obsahovat '=')
    foreach my $url (split('&', (defined($table->{'appendurl'}) ? $table->{'appendurl'} : ""))) {
        my ($key, $value) = split(/=/, $url, 2);
        next unless (defined($key) and length($key));
        $table->{'appendmap'}->{$key} = $value;
    }

    # Do odkazu v sablonach jdou script a appendurl upravene (zadne uvozovky, apostrofy, < >).
    $table->{'script'}    = $self->safeUrl($table->{'script'});
    $table->{'appendurl'} = $self->safeUrl($table->{'appendurl'});

    # STAV TABULKY PRO ODKAZY (nic se neuklada, odkaz nese vse, co se lisi od vychozich hodnot)
    $table->{'id'}         = $self->tableId($table->{'id'});
    $table->{'pagestate'}  = $self->stateUrl($TO, 1);
    $table->{'orderstate'} = $self->stateUrl($TO, 0);

    # VRATIME DATA, PRO DALSI ZPRACOVANI
    return $table;
}

=head2 B<[Private] genTablePageList($gopage,$endpage,$nlimit)>

    Vygeneruje pole cisel stranek, ktera se zobrazi ve strankovani pod tabulkou.
    $gopage  = aktualni stranka (neplatna hodnota se bere jako 1, vetsi nez $endpage jako $endpage),
    $endpage = celkovy pocet stran,
    $nlimit  = kolik cisel stranek se ma zobrazit (delka bloku).
    Vraci referenci na pole cisel od (start - 1) do (start + $nlimit), kde
    start = int($gopage / $nlimit) * $nlimit; cisla mensi nez 1 nebo vetsi nez $endpage se vynechaji.

=cut

sub genTablePageList {
    my ($self, $gopage, $endpage, $nlimit) = @_;

    $gopage  = 1        if ($gopage !~ /^\d+$/);
    $endpage = 1        if (!$endpage);
    $nlimit  = 1        if (!$nlimit);
    $gopage  = $endpage if ($gopage > $endpage);

    my $start = int($gopage / $nlimit) * $nlimit;
    my $end   = ($start + $nlimit) + 1;

    my @return;
    for (my $i = ($start > 1 ? $start - 1 : 1); $i < $end; $i++) {
        last if ($i > $endpage);
        push(@return, $i);
    }

    return \@return;
}

=head2 B<[Public] getTableOptions($id|$tablename)>

    Vraci prazdny objekt nastaveni tabulky (Services::DBTable::Options) s id odvozenym
    z argumentu (viz tableId). Nic se neuklada, proto v nem nejsou zadne drive zvolene hodnoty;
    nastaveni vcetne hodnot z requestu sestavuje genTableOptions.

=cut

sub getTableOptions {
    my ($self, $ident) = @_;
    return Services::DBTable::Options->new('id' => $self->tableId($ident), 'name' => ((defined($ident) and length($ident)) ? $ident : undef));
}

=head2 B<[Public] resetTableOptions($id|$tablename)>

    Zustava kvuli kompatibilite a nedela nic: sluzba si nastaveni tabulky neuklada, neni co
    mazat. Vraci 0. Tabulku na vychozi stav vraci odkaz bez parametru tabulky nebo volba
    resetall.

=cut

sub resetTableOptions {
    my ($self, $ident) = @_;
    return 0;
}

=head2 B<[Public] existTableOptions($id|$tablename)>

    Vraci 1, pokud aktualni request nese stav tabulky se zadanym id nebo nazvem (parametr
    tableid se shoduje s id tabulky, nebo tablename s nazvem); jinak undef.

=cut

sub existTableOptions {
    my ($self, $ident) = @_;

    return undef unless (defined($ident) and !ref($ident) and length($ident));

    my $paramid   = $USER->getParam("tableid");
    my $paramname = $USER->getParam("tablename");

    return 1 if (defined($paramid)   and !ref($paramid)   and ($paramid eq $self->tableId($ident)));
    return 1 if (defined($paramname) and !ref($paramname) and ($paramname eq $ident));
    return undef;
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

package Services::DBTable::Options;

=head1 Services::DBTable::Options

    Objekt nastaveni jedne tabulky, ktery vraci Services::DBTable::genTableOptions a prebira
    genTableData. Obycejny objekt v pameti jednoho requestu - neni to entita a nic neuklada.

=cut

use strict;

# Hodnoty nastaveni; kazda ma stejnojmennou metodu (bez argumentu vraci, s argumentem nastavi).
our @FIELDS = qw(id name dbid page func script appendurl tmpl query conditions groupby ordercolumn orderby maxrow nlimit gopage rowcount endpage);

=head2 B<[Public] new(%values)>

    Zalozi objekt nastaveni s hodnotami z %values (klice podle @FIELDS: id, name, dbid, page,
    func, script, appendurl, tmpl, query, conditions, groupby, ordercolumn, orderby, maxrow,
    nlimit, gopage, rowcount, endpage); ostatni klice ignoruje.

=cut

sub new {
    my ($class, %values) = @_;

    my $self = {'values' => {}, 'defaults' => {}};
    foreach my $field (@FIELDS) {
        $self->{'values'}->{$field} = $values{$field};
    }

    bless $self, $class;
    return $self;
}

=head2 B<[Public] id(), name(), dbid(), page(), func(), script(), appendurl(), tmpl(), query(), conditions(), groupby(), ordercolumn(), orderby(), maxrow(), nlimit(), gopage(), rowcount(), endpage()>

    Metody hodnot nastaveni: bez argumentu vraci hodnotu, s argumentem ji nastavi a vraci
    (i undef). conditions je odkaz na pole vazanych hodnot dotazu. Hodnoty se tu nevaliduji -
    meze a bezpecnost sloupce razeni hlida genTableOptions (vstup z requestu) a genTableData.

        my $TO = $TABLE->genTableOptions(%opt);
        $TO->maxrow(100) if ($export);
        my $table = $TABLE->genTableData($TO);

=cut

foreach my $field (@FIELDS) {
    no strict 'refs';
    *{__PACKAGE__ . "::" . $field} = sub {
        my $self = shift;
        $self->{'values'}->{$field} = $_[0] if (@_);
        return $self->{'values'}->{$field};
    };
}

=head2 B<[Public] getMirroredData()>

    Vraci novy hash { nazev => hodnota, ... } se vsemi hodnotami nastaveni (pro sablonu nebo
    dalsi zpracovani); zmena hashe objekt nemeni.

=cut

sub getMirroredData {
    my $self = shift;
    return {map { $_ => $self->{'values'}->{$_} } @FIELDS};
}

1;
