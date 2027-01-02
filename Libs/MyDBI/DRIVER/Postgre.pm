package Libs::MyDBI::DRIVER::Postgre;

=head1 NAME

Libs::MyDBI::DRIVER::Postgre - driver pro PostgreSQL (DBD::Pg), jedno spojeni se schematem

=cut

use strict;
use DBI;
use Digest::MD5 ();
use Time::HiRes ();

=head2 B<[Public] new()>

    Konstruktor driveru - jen vychozi hodnoty, pripojeni dela connect(). Vychozi konfigurace:
    host localhost, port 5432, login postgres, password sa, database postgres, encoding UTF8,
    schema public, loglevel 0, logfile /dev/null, autocommit vypnuty, pool lock 0, dsn_options
    prazdne.
    Driver drzi jedno DBI spojeni (DBI) pro cteni i zapis.

    'loglevel' je DBI trace level (viz http://perltraining.com.au/talks/dbi-trick.pdf):
    0 - vypnuto, 1 - volani DBI metod s vysledky/chybami, 2 - navic vstup do metod s parametry,
    3 - navic informace z driveru a DBI, 4 - podrobnejsi informace z driveru, 5 a vice - dalsi
    detaily. Vystup trace jde do 'logfile'.

    Datove typy Postgres: http://www.tutorialspoint.com/postgresql/postgresql_data_types.htm

=cut

sub new {
    my $class = shift;
    my $self  = {
        'DBI'          => {},            # DBI object
        'host'         => "localhost",
        'port'         => "5432",
        'login'        => "postgres",
        'password'     => "sa",
        'database'     => "postgres",
        'encoding'     => "UTF8",
        'schema'       => "public",
        'loglevel'     => 0,
        'logfile'      => "/dev/null",
        'pool_is_lock' => 0,             # Pouziva se pro zamek pri predavani connection z poolu
        'acommit'      => 0,
        'dsn_options'  => "",            # Doplnkove volby DSN (conf 'dsn_options'), napr. "sslmode=require"
        'txn'          => 0,             # Stav transakce: 0 = zadna, 1 = otevrena ctenim, 2 = obsahuje zapis (viz inTransaction)
        'stmt_cache_max' => 500,         # Nejvyssi pocet pripravenych dotazu v cache handle (conf 'stmt_cache_max', 0 = bez cache)
    };
    bless $self, $class;
    return $self;
}

=head2 B<[Public] connect($config)>

    Pripoji se k databazi podle $config (klice host, port, login, password, database, encoding,
    schema, loglevel, logfile, autocommit, dsn_options, homepath; chybejici klic ponecha drive
    nastavenou/vychozi hodnotu). Relativni 'logfile' se doplni o homepath, absolutni (zacina /)
    zustane beze zmeny. Otevre jedno DBI spojeni dbi:Pg (AutoCommit podle 'autocommit', RaiseError/
    PrintError vypnute, InactiveDestroy, TaintIn/TaintOut), nastavi pg_enable_utf8 = 0 (data
    z DB se vraceji bez utf8 flagu jako bajty UTF-8 a stejne tak se posilaji bind hodnoty,
    viz bindBytes) a DBI trace(loglevel, logfile). 'schema' se pouziva jen
    pri cteni metadat (getMetaData), 'encoding' se zatim na spojeni neaplikuje. Vraci 1 pri
    uspechu, 0 pri chybe; chybu DBI z neuspesneho pokusu ($DBI::err, $DBI::errstr, $DBI::state)
    pak vraci getError() (heslo v ni neni), uspesne pripojeni ulozenou chybu smaze. Bez $config
    (volani z reconnect) pouzije hodnoty ulozene z predchoziho connect.

    'dsn_options' jsou volitelne doplnkove volby DSN ovladace DBD::Pg oddelene strednikem (viz
    getDsn), napr. "sslmode=require" nebo "connect_timeout=5". Bez nich je DSN stejny jako
    v drivejsich verzich.

=cut

sub connect {
    my ($self, $config) = @_;

    my $homepath = $config->{'homepath'};

    # GLOB PROPERTIES
    $self->{'host'}     = ($config->{'host'}     ? $config->{'host'}     : $self->{'host'});
    $self->{'port'}     = ($config->{'port'}     ? $config->{'port'}     : $self->{'port'});
    $self->{'login'}    = ($config->{'login'}    ? $config->{'login'}    : $self->{'login'});
    $self->{'password'} = (defined($config->{'password'}) ? $config->{'password'} : $self->{'password'});    # i prazdne heslo plati (drive ho nahradilo vychozi)
    $self->{'database'} = ($config->{'database'} ? $config->{'database'} : $self->{'database'});
    $self->{'encoding'} = ($config->{'encoding'} ? $config->{'encoding'} : $self->{'encoding'});
    $self->{'loglevel'} = ($config->{'loglevel'} ? $config->{'loglevel'} : $self->{'loglevel'});
    $self->{'logfile'} = ($config->{'logfile'}    ? (($config->{'logfile'} =~ /^\//) ? $config->{'logfile'} : $homepath . $config->{'logfile'}) : $self->{'logfile'});
    $self->{'schema'}  = ($config->{'schema'}     ? $config->{'schema'}                                            : $self->{'schema'});
    $self->{'acommit'} = ($config->{'autocommit'} ? $config->{'autocommit'}                                        : $self->{'acommit'});
    $self->{'dsn_options'} = $config->{'dsn_options'} if (defined($config->{'dsn_options'}));
    $self->{'stmt_cache_max'} = $config->{'stmt_cache_max'} if (defined($config->{'stmt_cache_max'}) and ($config->{'stmt_cache_max'} =~ /^\d+$/));

    # CREATE CONNECTIONS
    my $dbi = DBI->connect(
        $self->getDsn(),
        $self->{'login'},
        $self->{'password'},
        {
            'RaiseError'          => 0,
            'PrintError'          => 0,
            'PrintWarn'           => 0,
            'AutoCommit'          => $self->{'acommit'},
            'InactiveDestroy'     => 1,
            'AutoInactiveDestroy' => 1,
            'TaintIn'             => 1,
            'TaintOut'            => 1,
        }
    );

    if ($dbi) {

        # SET FORCE DB ENCODING
        # README: http://blog.endpoint.com/2014/02/dbdpg-utf-8-perl-postgresql.html?m=1
        #
        # If this attribute is set to 0, then the internal C<utf8> flag will *never* be.
        # turned on for returned data, regardless of the current client_encoding..
        #
        # Engine pracuje s retezci bajtu UTF-8 (CGI bez -utf8, sablony, soubory). S pg_enable_utf8 = 0
        # je DBD::Pg vraci i prijima beze zmeny; retezce znaku se pred odeslanim koduji (bindBytes).
        $dbi->{'pg_enable_utf8'} = 0;

        # INCLUDE DBIOBJECT
        $self->{'DBI'} = $dbi;

        # Nove spojeni zadny zamek urovne session nedrzi (pocitadlo viz sessionLock).
        $self->{'session_locks'} = {};

        # Nove spojeni nema otevrenou transakci.
        $self->{'txn'} = 0;

        # SET LOGING/DEBUGING
        $self->{'DBI'}->trace($self->{'loglevel'}, $self->{'logfile'});

        $self->{'err'} = $self->{'errstr'} = $self->{'state'} = undef;

        return 1;
    }

    # Chyba pripojeni pro getError()/error() - Libs::MyDBI ji zapise do logu.
    $self->{'err'}    = $DBI::err;
    $self->{'errstr'} = $DBI::errstr;
    $self->{'state'}  = $DBI::state;

    return 0;
}

=head2 B<[Private] getDsn()>

    Slozi DSN pro DBI->connect: "dbi:Pg:dbname=<database>;host=<host>;port=<port>" a za nej
    volby z conf 'dsn_options' (oddelene strednikem, stredniky a mezery na okrajich se oriznou).
    Bez 'dsn_options' je DSN stejny jako v drivejsich verzich. Heslo v DSN neni, predava se DBI
    zvlast.

=cut

sub getDsn {
    my $self = shift;

    my $dsn = "dbi:Pg:dbname=$self->{'database'};host=$self->{'host'};port=$self->{'port'}";

    (my $options = (defined($self->{'dsn_options'}) ? $self->{'dsn_options'} : "")) =~ s/^[;\s]+|[;\s]+$//g;
    $dsn .= ";" . $options if (length($options));

    return $dsn;
}

=head2 B<[Public] reconnect()>

    Provede disconnect() a znovu connect() s drive ulozenou konfiguraci. Vraci vysledek connect (1/0).

=cut

sub reconnect {
    my $self = shift;
    $self->disconnect();
    $self->connect();
}

=head2 B<[Public] disconnect()>

    Odpoji DBI spojeni od databaze.

=cut

sub disconnect {
    my $self = shift;
    $self->{'DBI'}->disconnect;
}

=head2 B<[Public] select($select,$hodnoty)>

    Provede dotaz "SELECT $select" a vrati DBI statement handle, ze ktereho si volajici data
    vybere. Bind hodnoty posila jako bajty UTF-8 (viz bindBytes; na kopii, pole volajiciho se
    nemeni; undef zustava undef = SQL NULL). Chybu statementu ulozi pres setError.

    Pri vypnutem autocommitu dotaz otevre transakci (viz inTransaction). Kdyz dotaz selze
    a transakce neobsahuje zapis, hned se ukonci rollbackem - PostgreSQL by jinak vsechny dalsi
    prikazy na spojeni odmital (SQLSTATE 25P02); chyba dotazu zustava v getError(). Po chybe
    v transakci se zapisem se nic nevraci samo: rozhoduje volajici (rollback), nejpozdeji
    Libs::MyDBI::endRequest() na konci requestu.

        my $SQL = $self->select("* FROM tabulka WHERE sloupec1 = ?", ["hodnota"]);
        while (my ($a, $b, $c) = $SQL->fetchrow_array()) { ... }
        $SQL->finish();

    $select  - dotaz bez slova SELECT, napr. "* FROM tabulka WHERE sloupec1 = ?"
    $hodnoty - reference na pole bind hodnot, napr. ["hodnota"]

=cut

sub select {
    my $self   = shift;
    my $select = shift;
    my @values = (@{$_[0]});
    $self->bindBytes(\@values);
    my $query = $self->prepareCached("SELECT $select");
    $query->execute(@values);
    $self->setError($query);

    unless ($self->{'DBI'}->{'AutoCommit'}) {
        if ($self->error() and ($self->{'txn'} < 2)) {

            # Chybny dotaz transakci zrusil a PostgreSQL by az do rollbacku odmital vsechny dalsi
            # prikazy (SQLSTATE 25P02). Nepotvrzeny zapis v ni neni, takze ji lze hned ukoncit.
            # Rollback jde primo pres handle, aby chyba dotazu zustala v getError().
            $self->{'DBI'}->rollback;
            $self->{'txn'} = 0;
        } elsif (!$self->{'txn'}) {
            $self->{'txn'} = 1;
        }
    }

    return $query;
}

=head2 B<[Public] insert($insert,$hodnoty)>

    Provede "INSERT $insert", bind hodnoty posila jako bajty UTF-8 (viz bindBytes; undef zustava
    undef = SQL NULL), chybu ulozi pres setError. Vraci pocet vlozenych radku z DBI execute
    (undef pri chybe).
    $insert  - cast prikazu za slovem INSERT, napr. "INTO tabulka (login, text) VALUES (?, ?)"
    $hodnoty - reference na pole bind hodnot, napr. ["hodnota1","hodnota2"]

=cut

sub insert {
    my $self   = shift;
    my $insert = shift;
    my @values = (@{$_[0]});
    $self->bindBytes(\@values);
    my $query = $self->prepareCached("INSERT $insert");
    my $rv    = $query->execute(@values);
    $self->setError($query);
    $query->finish();
    $self->{'txn'} = 2 unless ($self->{'DBI'}->{'AutoCommit'});
    return $rv;
}

=head2 B<[Public] update($update,$hodnoty)>

    Provede "UPDATE $update", bind hodnoty posila jako bajty UTF-8 (viz bindBytes; undef zustava
    undef = SQL NULL), chybu ulozi pres setError. Vraci pocet ovlivnenych radku z DBI execute
    ("0E0" pri nule, undef pri chybe).
    $update  - cast prikazu za slovem UPDATE, napr. "tabulka SET text = ? WHERE id = ? AND login = ?"
    $hodnoty - reference na pole bind hodnot, napr. ["hodnota1","hodnota2","hodnotaN"]

=cut

sub update {
    my $self   = shift;
    my $update = shift;
    my @values = (@{$_[0]});
    $self->bindBytes(\@values);
    my $query = $self->prepareCached("UPDATE $update");
    my $rv    = $query->execute(@values);
    $self->setError($query);
    $query->finish();
    $self->{'txn'} = 2 unless ($self->{'DBI'}->{'AutoCommit'});
    return $rv;
}

=head2 B<[Public] delete($delete,$hodnoty)>

    Provede "DELETE $delete", bind hodnoty posila jako bajty UTF-8 (viz bindBytes; undef zustava
    undef = SQL NULL), chybu ulozi pres setError. Vraci pocet smazanych radku z DBI execute
    ("0E0" pri nule, undef pri chybe).
    $delete  - cast prikazu za slovem DELETE, napr. "FROM tabulka WHERE id = ? AND login = ?"
    $hodnoty - reference na pole bind hodnot, napr. ["hodnota1","hodnotaN"]

=cut

sub delete {
    my $self   = shift;
    my $delete = shift;
    my @values = (@{$_[0]});
    $self->bindBytes(\@values);
    my $query = $self->prepareCached("DELETE $delete");
    my $rv    = $query->execute(@values);
    $self->setError($query);
    $query->finish();
    $self->{'txn'} = 2 unless ($self->{'DBI'}->{'AutoCommit'});
    return $rv;
}

=head2 B<[Private] bindBytes(\@values)>

    Pripravi bind hodnoty (na miste, v predanem poli) pro spojeni s pg_enable_utf8 = 0: kazda
    hodnota jde na server jako retezec bajtu UTF-8. Retezec bajtu (hodnota z requestu, ze
    souboru, z databaze) se nemeni; retezec znaku (ma utf8 flag - napr. z JSON nebo z dekodovaneho
    textu) se zakoduje pres utf8::encode. undef a reference zustavaji beze zmeny.

    Drive se hodnoty naopak dekodovaly (utf8::decode). DBD::Pg 3.18 ale pri pg_enable_utf8 = 0
    posila bind hodnoty jako bajty Perlu (SvPVbyte): dekodovana hodnota se znakem mimo Latin-1
    (c, e, s, r, z s hackem ...) koncila vyjimkou "Wide character in subroutine entry" a znak
    z Latin-1 (a, i, e s carkou ...) chybou serveru "invalid byte sequence for encoding UTF8" -
    text s diakritikou tak na PostgreSQL nesel ulozit ani hledat.

=cut

sub bindBytes {
    my ($self, $values) = @_;

    foreach my $value (@{$values}) {
        utf8::encode($value) if (defined($value) and !ref($value) and utf8::is_utf8($value));
    }

    return $values;
}

=head2 B<[Private] prepareCached($sql)>

    Vraci pripraveny dotaz z cache DBI handle (prepare_cached). Cache DBI sama nic nezahazuje
    a klicem je text dotazu - dotazy s hodnotami primo v textu (LIMIT/OFFSET, ORDER BY) by ji
    v dlouho bezicim procesu plnily bez omezeni. Kdyz ma cache 'stmt_cache_max' polozek
    (conf dbi.<dbid>.stmt_cache_max, vychozi 500), cela se vyprazdni; dotazy, ktere volajici
    jeste drzi, zustavaji platne. S hodnotou 0 se dotazy necachuji vubec (prepare).

=cut

sub prepareCached {
    my ($self, $sql) = @_;

    my $dbh = $self->{'DBI'};
    my $max = $self->{'stmt_cache_max'};

    return $dbh->prepare($sql) if (defined($max) and ($max eq "0") and $dbh->can('prepare'));

    my $cache = $dbh->{'CachedKids'};
    %{$cache} = () if ($max and (ref($cache) eq "HASH") and (scalar(keys %{$cache}) >= $max));

    return $dbh->prepare_cached($sql, undef, 3);
}

=head2 B<[Public] autoCommit($value)>

    Zapne ($value pravdive) nebo vypne autocommit na spojeni (atribut DBI AutoCommit).

=cut

sub autoCommit {
    my ($self, $value) = @_;

    if ($value) {
        $self->{'DBI'}->{'AutoCommit'} = 1;
    } else {
        $self->{'DBI'}->{'AutoCommit'} = 0;
    }
}

=head2 B<[Public] commit()>

    Potvrdi transakci na spojeni a pres setError() prevezme pripadnou chybu z handle.
    Vysledek overte pres error().

=cut

sub commit {
    my $self   = shift;
    my $result = $self->{'DBI'}->commit;
    $self->setError();
    $self->{'txn'} = 0;
    return $result;
}

=head2 B<[Public] rollback()>

    Vrati zpet transakci na spojeni a pres setError() prevezme pripadnou chybu z handle.
    Vysledek overte pres error().

=cut

sub rollback {
    my $self   = shift;
    my $result = $self->{'DBI'}->rollback;
    $self->setError();
    $self->{'txn'} = 0;
    return $result;
}

=head2 B<[Public] inTransaction()>

    Vraci stav transakce na spojeni: 0 = zadna (nebo zapnuty autocommit), 1 = otevrena ctenim
    (select), 2 = obsahuje zapis (insert/update/delete/command), ktery jeste nebyl potvrzen ani
    vracen. Stav nuluje commit(), rollback(), endRequest() a connect().

=cut

sub inTransaction {
    my $self = shift;
    return 0 unless (ref($self->{'DBI'}) and (ref($self->{'DBI'}) ne "HASH"));
    return 0 if ($self->{'DBI'}->{'AutoCommit'});
    return ($self->{'txn'} || 0);
}

=head2 B<[Public] endRequest()>

    Uvede spojeni do vychoziho stavu na hranici requestu (vola Libs::MyDBI::endRequest a DAO
    pri vraceni spojeni do poolu): pri vypnutem autocommitu ukonci rozpracovanou transakci
    rollbackem a smaze ulozenou chybu posledni operace. Rollback se vola vzdy - DBD::Pg ho bez
    otevrene transakce na server neposila, takze ukonci i transakci otevrenou mimo metody
    ovladace (napr. dotazem na zamek migrace) nebo zrusenou chybou. Vraci stav transakce pred
    ukoncenim (viz inTransaction; 2 = zahozen nepotvrzeny zapis).

=cut

sub endRequest {
    my $self = shift;

    return 0 unless (ref($self->{'DBI'}) and (ref($self->{'DBI'}) ne "HASH"));

    my $txn = $self->inTransaction();
    $self->{'DBI'}->rollback unless ($self->{'DBI'}->{'AutoCommit'});
    $self->{'txn'} = 0;
    $self->{'err'} = $self->{'errstr'} = $self->{'state'} = undef;

    return $txn;
}

=head2 B<[Public] command($command)>

    Provede libovolny cely SQL prikaz pres DBI do() (bez bind hodnot), chybu prevezme pres
    setError(). Vraci navratovou hodnotu do(): pocet ovlivnenych radku ("0E0" pri nule, -1 pokud
    neni znam), pri chybe undef.
    $command - cely prikaz, napr. "CREATE TABLE ..."

=cut

sub command {
    my ($self, $command) = @_;
    my $result = $self->{'DBI'}->do($command);
    $self->setError();
    $self->{'txn'} = 2 unless ($self->{'DBI'}->{'AutoCommit'});
    return $result;
}

=head2 B<[Public] lastInsertID($table)>

    Vraci id posledniho INSERTu do tabulky $table pres DBI last_insert_id(undef, undef, $table, undef);
    DBD::Pg podle nazvu tabulky dohleda sekvenci (SERIAL) primarniho klice a vrati jeji aktualni
    hodnotu, proto je $table nutny.
    POZOR: u transakcnich spojeni je nutne volat PRED commitem, jinak vraci 0.

=cut

sub lastInsertID {
    my ($self, $table) = @_;
    return $self->{'DBI'}->last_insert_id(undef, undef, $table, undef);
}

=head2 B<[Public] ping()>

    Overi spojeni pres DBI ping(). Vraci 1 (spojeni zije) nebo 0.

=cut

sub ping {
    my $self = shift;

    return 1 if ($self->{'DBI'}->ping());
    return 0;
}

=head2 B<[Public] sessionLock($name,$timeout)>

    Ziska zamek vazany na databazove spojeni - poradni zamek urovne session
    (pg_try_advisory_lock) s klicem odvozenym od $name a schematu (viz sessionLockKey). Zamek
    zkousi v cyklu po 0,2 s, nejvys $timeout sekund (vychozi 0 = jen jeden pokus). Vraci:
    1     - zamek ziskan,
    0     - do $timeout sekund ho drzi jine spojeni,
    undef - chyba dotazu (je pak v getError()/error()); pri vypnutem autocommitu se po chybe
            provede rollback, aby spojeni nezustalo ve zrusene transakci. Take tehdy, kdyz zamek
            uz drzi serverove spojeni, ale tento objekt si ho nevzal (err -1, errstr "advisory
            lock is already held by this server connection ..."; bez rollbacku, zamek se nebere).

    Zamek urovne session neni soucasti transakce: commit ani rollback ho neuvolni (proto ne
    pg_advisory_xact_lock) a funguje stejne s autocommitem zapnutym i vypnutym. Server ho uvolni
    sam, kdyz spojeni zanikne (pad procesu, SIGKILL, vypadek site); jinak ho uvolnuje
    sessionUnlock() nad stejnym spojenim. Poradni zamky plati v ramci jedne databaze. Totez
    spojeni muze zamek ziskat opakovane, pak ho musi stejnekrat uvolnit (pocet vlastnich zamku
    si objekt pamatuje v 'session_locks', connect() ho nuluje). Pri vypnutem autocommitu
    dotaz na zamek otevre transakci jako kazdy jiny SELECT.

    Pooler v rezimu transaction pooling (PgBouncer pool_mode = transaction): serverove spojeni
    se mezi transakcemi stridaji a pg_try_advisory_lock je v ramci jedne session opakovatelny -
    klient, ktery dostane spojeni se zamkem jineho klienta, by ho "ziskal" take. Proto se pred
    prvnim ziskanim overuje v pg_locks, ze serverove spojeni zamek jeste nema; kdyz ho ma, vraci
    se undef (viz vyse). Zamek urovne session za takovym poolerem nelze spolehlive drzet ani
    uvolnit - migrace se tam ma provozovat s conf dbversion_session_lock => 0.

    Pouziva Libs::MyDBI::checkDbversion jako zamek migrace.

=cut

sub sessionLock {
    my ($self, $name, $timeout) = @_;

    my ($key1, $key2) = $self->sessionLockKey($name);
    my $deadline = Time::HiRes::time() + ((defined($timeout) and ($timeout =~ /^\d+(?:\.\d+)?$/)) ? $timeout : 0);

    # pg_try_advisory_lock je v ramci jedne session opakovatelny: vrati true i tehdy, kdyz zamek uz
    # drzi SERVEROVE spojeni, na kterem dotaz bezi. Za poolerem v rezimu transaction pooling
    # (PgBouncer) to muze byt spojeni, na kterem zamek vzal jiny klient. Dokud tento objekt zamek
    # sam nedrzi, dotaz proto nejdriv zjisti, zda ho serverove spojeni uz nema (hodnota 2).
    my $try  = "pg_try_advisory_lock($key1, $key2)";
    my $held = "EXISTS (SELECT 1 FROM pg_locks WHERE locktype = 'advisory' AND pid = pg_backend_pid() AND classid = ($key1)::oid AND objid = ($key2)::oid AND objsubid = 2)";

    while (1) {
        my $mine = ($self->{'session_locks'}->{$name} ? 1 : 0);
        my ($got) = $self->{'DBI'}->selectrow_array($mine ? "SELECT CASE WHEN $try THEN 1 ELSE 0 END" : "SELECT CASE WHEN $held THEN 2 WHEN $try THEN 1 ELSE 0 END");
        $self->setError();
        if ($self->error()) {

            # Chyba zustava ulozena pro getError(); rollback jde primo pres handle, aby ji neprepsal.
            $self->{'DBI'}->rollback unless ($self->{'DBI'}->{'AutoCommit'});
            return undef;
        }
        if ($got and ($got == 2)) {

            # Zamek drzi serverove spojeni, ale tento objekt si ho nevzal: spojeni je sdilene s jinym
            # klientem a zamek urovne session tu nic nechrani. Zamek se nebere, vraci se chyba.
            $self->{'err'}    = -1;
            $self->{'errstr'} = "advisory lock is already held by this server connection (connection pooler in transaction mode?)";
            $self->{'state'}  = undef;
            return undef;
        }
        if ($got) {
            $self->{'session_locks'}->{$name}++;
            return 1;
        }

        my $left = $deadline - Time::HiRes::time();
        return 0 if ($left <= 0);
        CORE::select(undef, undef, undef, (($left < 0.2) ? $left : 0.2));    # CORE::, paket ma vlastni select()
    }
}

=head2 B<[Public] sessionUnlock($name)>

    Uvolni zamek ziskany pres sessionLock($name) - pg_advisory_unlock nad stejnym spojenim.
    Vraci 1, pokud byl zamek uvolnen, jinak 0 (toto spojeni zamek nedrzi nebo dotaz selhal; chyba
    dotazu je v getError()/error()). Kdyz dotaz selze, protoze spojeni je ve zrusene transakci
    (SQLSTATE 25P02 po chybe predchoziho prikazu pri vypnutem autocommitu), provede rollback
    a uvolneni zkusi jeste jednou - jinak by zamek zustal drzeny do konce spojeni.

=cut

sub sessionUnlock {
    my ($self, $name) = @_;

    my ($key1, $key2) = $self->sessionLockKey($name);

    foreach my $try (1, 2) {
        my ($released) = $self->{'DBI'}->selectrow_array("SELECT CASE WHEN pg_advisory_unlock($key1, $key2) THEN 1 ELSE 0 END");
        $self->setError();
        unless ($self->error()) {

            # Pocitadlo vlastnich zamku (viz sessionLock): neuspesne uvolneni = toto spojeni zamek nema.
            if ($released) {
                $self->{'session_locks'}->{$name}-- if ($self->{'session_locks'}->{$name});
            } else {
                delete($self->{'session_locks'}->{$name});
            }
            return ($released ? 1 : 0);
        }

        last unless (($try == 1) and defined($self->{'state'}) and ($self->{'state'} eq "25P02"));
        $self->{'DBI'}->rollback;
    }

    return 0;
}

=head2 B<[Private] sessionLockKey($name)>

    Vraci dvojici celych cisel se znamenkem (2x 32 bitu) - klic poradniho zamku pro
    pg_try_advisory_lock(int, int)/pg_advisory_unlock(int, int). Klic je prvnich 8 bajtu MD5
    z retezce "pwe.<name>.<schema>": stejne jmeno a schema davaji vzdy stejny klic, weby
    v ruznych schematech teze databaze se navzajem neblokuji (mezi databazemi se poradni zamky
    nesdileji vubec).

=cut

sub sessionLockKey {
    my ($self, $name) = @_;

    my $bytes = "pwe.$name.$self->{'schema'}";
    utf8::encode($bytes) if (utf8::is_utf8($bytes));

    return unpack("l> l>", Digest::MD5::md5($bytes));
}

=head2 B<[Public] getMetaData()>

    Nacte z information_schema (tables, columns, constraint_column_usage, table_constraints)
    popis vsech tabulek v nastavenem 'schema' a 'database' a vrati hash - DAO mapu:
    { tabulka => { TABLE_NAME, TABLE_SCHEM, TABLE_TYPE ("BASE TABLE"/"VIEW"),
    TABLE_COLUMNS => { sloupec => { COLUMN_NAME, COLUMN_TYPE (data_type, napr. "integer",
    "character varying"), COLUMN_SIZE (character_maximum_length, jinak numeric_precision),
    COLUMN_NULLABLE, COLUMN_DEF, COLUMN_UNSIGNED (vzdy 0, Postgres unsigned nema),
    COLUMN_PRIMARY, COLUMN_UNIQUE (1 = sloupec je unikatni sam; sloupce slozeneho omezeni
    UNIQUE (a, b) maji 0) } } } }.
    COLUMN_DEF: default nextval(...)::regclass (SERIAL) se vynecha, u retezcu se z
    'hodnota'::character varying vezme jen hodnota. Na rozdil od MySQL driveru chybi TABLE_ENGINE
    a COLUMN_ENUM_VALUE. Pouziva Libs::MyDBI::getDaoMetaData.

=cut

sub getMetaData {
    my $self = shift;

    my $meta = {};

    # TODO : Pokud PWE nepujde spusti a bude hlasit tuto chybu
    #        Can't call method "fetchrow_hashref" on an undefined value....
    #        pak je to proto, ze neni mozne ziskas schema z databaze (databaze je poskozena).
    #        Mel by se na toto misto dopsat die 'Error', ale zatim nevim jak z objektu DBI ziskat informaci o chybe.

    my $dbname = $self->{'database'};
    my $schema = $self->{'schema'};

    my $SQL = $self->{'DBI'}->prepare("SELECT * FROM information_schema.tables WHERE table_schema = '$schema' AND table_catalog = '$dbname'");
    $SQL->execute();

    while (my $t = $SQL->fetchrow_hashref) {

        $meta->{$t->{'table_name'}}->{'TABLE_TYPE'}  = $t->{'table_type'};
        $meta->{$t->{'table_name'}}->{'TABLE_NAME'}  = $t->{'table_name'};
        $meta->{$t->{'table_name'}}->{'TABLE_SCHEM'} = $t->{'table_schema'};

        my $SQL1 = $self->{'DBI'}->prepare("SELECT * FROM information_schema.columns WHERE table_schema = '$schema' AND table_catalog = '$dbname' AND table_name = '$t->{'table_name'}'");
        $SQL1->execute();

        while (my $h = $SQL1->fetchrow_hashref) {

            # SET TABLE INFO
            $meta->{$t->{'table_name'}}->{'TABLE_COLUMNS'}->{$h->{'column_name'}}->{'COLUMN_NAME'}     = $h->{'column_name'};
            $meta->{$t->{'table_name'}}->{'TABLE_COLUMNS'}->{$h->{'column_name'}}->{'COLUMN_NULLABLE'} = (($h->{'is_nullable'} eq "YES") ? 1 : 0);
            $meta->{$t->{'table_name'}}->{'TABLE_COLUMNS'}->{$h->{'column_name'}}->{'COLUMN_DEF'}      = $h->{'column_default'} if (($h->{'column_default'} !~ /::regclass/) and ($h->{'column_default'} !~ /::character/));
            $meta->{$t->{'table_name'}}->{'TABLE_COLUMNS'}->{$h->{'column_name'}}->{'COLUMN_DEF'}      = "$1" if ($h->{'column_default'} =~ /\'(.*)\'::character/);
            $meta->{$t->{'table_name'}}->{'TABLE_COLUMNS'}->{$h->{'column_name'}}->{'COLUMN_UNSIGNED'} = 0;                                                                                                                    # Postgreska nema unsigned integer

            $meta->{$t->{'table_name'}}->{'TABLE_COLUMNS'}->{$h->{'column_name'}}->{'COLUMN_TYPE'} = $h->{'data_type'};
            $meta->{$t->{'table_name'}}->{'TABLE_COLUMNS'}->{$h->{'column_name'}}->{'COLUMN_SIZE'} = (defined($h->{'character_maximum_length'}) ? $h->{'character_maximum_length'} : $h->{'numeric_precision'});
            $meta->{$t->{'table_name'}}->{'TABLE_COLUMNS'}->{$h->{'column_name'}}->{'COLUMN_PRIMARY'} = 0 unless (defined($meta->{$t->{'table_name'}}->{'TABLE_COLUMNS'}->{$h->{'column_name'}}->{'COLUMN_PRIMARY'}));
            $meta->{$t->{'table_name'}}->{'TABLE_COLUMNS'}->{$h->{'column_name'}}->{'COLUMN_UNIQUE'}  = 0 unless (defined($meta->{$t->{'table_name'}}->{'TABLE_COLUMNS'}->{$h->{'column_name'}}->{'COLUMN_UNIQUE'}));

            my $SQL2 = $self->{'DBI'}->prepare("SELECT * FROM information_schema.constraint_column_usage WHERE table_schema = '$schema' and table_catalog = '$dbname' AND table_name = '$t->{'table_name'}' AND column_name = '$h->{'column_name'}'");
            $SQL2->execute();
            while (my $c = $SQL2->fetchrow_hashref) {

                my $SQL3 = $self->{'DBI'}->prepare("SELECT constraint_type FROM information_schema.table_constraints WHERE table_schema = '$schema' and table_catalog = '$dbname' AND table_name = '$t->{'table_name'}' AND constraint_name = '$c->{'constraint_name'}'");
                $SQL3->execute();
                my $constraint_type = $SQL3->fetchrow_array();
                $SQL3->finish();

                # Priznaky se jen nastavuji, nikdy nenuluji: pohled constraint_column_usage vraci sloupec
                # i pro cizi klice, ktere na nej ODKAZUJI (omezeni jine tabulky - typ se pak nenajde),
                # a pro omezeni CHECK; takovy radek nesmi primarni/unikatni klic sloupce zrusit.
                $constraint_type = "" unless (defined($constraint_type));
                $meta->{$t->{'table_name'}}->{'TABLE_COLUMNS'}->{$h->{'column_name'}}->{'COLUMN_PRIMARY'} = 1 if ($constraint_type eq 'PRIMARY KEY');
                $meta->{$t->{'table_name'}}->{'TABLE_COLUMNS'}->{$h->{'column_name'}}->{'COLUMN_UNIQUE'}  = 1 if (($constraint_type eq 'UNIQUE') and ($self->constraintColumns($t->{'table_name'}, $c->{'constraint_name'}) == 1));
            }
            $SQL2->finish();
        }
        $SQL1->finish();
    }
    $SQL->finish();

    # Cteni metadat otevrelo pri vypnutem autocommitu transakci (ukonci ji endRequest/commit/rollback).
    $self->{'txn'} = 1 unless ($self->{'txn'} or $self->{'DBI'}->{'AutoCommit'});

    return $meta;
}

=head2 B<[Private] constraintColumns($table,$constraint)>

    Vraci pocet sloupcu omezeni $constraint tabulky $table v nastavenem 'schema' a 'database'.

=cut

sub constraintColumns {
    my ($self, $table, $constraint) = @_;

    my $SQL = $self->{'DBI'}->prepare("SELECT COUNT(*) FROM information_schema.constraint_column_usage WHERE table_schema = '$self->{'schema'}' AND table_catalog = '$self->{'database'}' AND table_name = '$table' AND constraint_name = '$constraint'");
    $SQL->execute();
    my ($count) = $SQL->fetchrow_array();
    $SQL->finish();

    return ($count || 0);
}

=head2 B<[Public] getError()>

    Vraci hash { err, errstr, state } s chybou posledni operace, tak jak ji ulozil setError,
    nebo s chybou neuspesneho connect() (bez chyby jsou hodnoty undef).

=cut

sub getError {
    my $self = shift;
    return {
        'err'    => $self->{'err'},
        'errstr' => $self->{'errstr'},
        'state'  => $self->{'state'}
    };
}

=head2 B<[Public] getPoolLock()>

    Vraci 1, pokud je spojeni zamcene (pool 0, nebo si ho vypujcil DAO objekt), jinak 0.
    Podle toho Libs::MyDBI::createDAO vybira volne spojeni z poolu.

=cut

sub getPoolLock {
    my $self = shift;
    return $self->{'pool_is_lock'};
}

=head2 B<[Public] error()>

    Vraci 1, pokud posledni operace skoncila chybou (setError ulozil definovany err), jinak 0.

=cut

sub error {
    my $self = shift;
    return 1 if (defined($self->{'err'}));
    return 0;
}

=head2 B<[Private] setError($sth)>

    Ulozi do objektu stav chyby (err, errstr, state) pro getError()/error(). Se statement handlem
    $sth prevezme hodnoty z nej (select/insert/update/delete); bez argumentu (commit/rollback/
    command) z databazoveho handle DBI. Pokud handle chybu nehlasi, predchozi chyba se smaze.

=cut

sub setError {
    my ($self, $query) = @_;

    if ($query) {
        $self->{'err'}    = $query->err;
        $self->{'errstr'} = $query->errstr;
        $self->{'state'}  = $query->state;
    } else {

        # Bez statementu prebirame stav z handle. Pokud handle chybu nehlasi,
        # predchozi chyba se smaze - jinak by "visela" az do dalsiho selectu.
        $self->{'err'}    = $self->{'DBI'}->err;
        $self->{'errstr'} = $self->{'DBI'}->errstr;
        $self->{'state'}  = $self->{'DBI'}->state;
    }
}

=head2 B<[Public] setPoolLock($value)>

    Nastavi pool lock spojeni na 1 ($value pravdive) nebo 0. Libs::MyDBI zamyka natrvalo pool 0,
    DAO objekt si zamkne vypujcene spojeni pri vytvoreni a v DESTROY ho zase uvolni.

=cut

sub setPoolLock {
    my ($self, $value) = @_;

    if ($value) {
        $self->{'pool_is_lock'} = 1;
    } else {
        $self->{'pool_is_lock'} = 0;
    }
}

=head2 B<[Private] DESTROY()>

    Pri zaniku pripojeneho objektu provede rollback nepotvrzene transakce. Nepripojeny
    objekt (bez DBI handle) se preskoci.

=cut

sub DESTROY {
    my $self = shift;

    # Nepripojeny objekt (DBI je jen prazdny hash) nema co rollbackovat.
    return unless (ref($self->{'DBI'}) and ref($self->{'DBI'}) ne "HASH");
    $self->rollback;
}

1;
