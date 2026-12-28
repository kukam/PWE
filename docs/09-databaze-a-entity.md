# 09 — Databáze a entity

Databázová vrstva má tři úrovně: **`Libs::MyDBI`** (připojení, pool, SQL s placeholdery),
**DAO** (`Libs::MyDBI::DAO`, jeden řádek tabulky s dynamickými metodami sloupců) a **entity**
(`Entities::<X>`, třída pro tabulku s vlastní validací sloupců). Ve webu se pracuje hlavně
s entitami; nízkoúrovňové SQL se hodí pro agregace a hromadné operace.

Úplné stránky nad databází s ověřenými requesty: [Ukázky 11 — Web s databází](ukazky/11-web-s-databazi.md)
(migrace), [12 — Databáze a DAO](ukazky/12-databaze-a-dao.md), [13 — Entity](ukazky/13-entity.md) a
[14 — Stránkovaná tabulka](ukazky/14-strankovana-tabulka.md).

## Konfigurace a start

- Připojení je v `conf/database.conf` (symlink na `<driver>.conf`), klíč `db1` = `$dbid`
  ([03 — Struktura webu](03-struktura-webu.md#confdatabaseconf-a-driverconf)).
- Při startu engine pro každé `dbid` otevře sdílené spojení (pool 0), spustí migrace
  (`dbversion_file`) a načte **DAO mapu** — popis tabulek a sloupců z `information_schema`
  (typ, délka, NULL, default, unikátnost, primární klíč, hodnoty ENUM). Z ní se pak staví DAO
  objekty a validují hodnoty. Mapu lze cachovat do `daomap_file` (po změně schématu soubor smaž).
- Schéma se mění **jen migracemi** v `conf/<driver>.dbversion`
  ([03 — Migrace](03-struktura-webu.md#migrace-schématu-confdriverdbversion)). Web běží ve více
  procesech a všechny startují nad stejnou databází: migraci provede jen jeden, ostatní na něj
  počkají. Hlídá to zámek vázaný na databázové spojení (od 2.2.1), který server po pádu procesu
  uvolní sám — klíče `dbversion_session_lock` a `dbversion_legacy_lock_wait`
  ([03 — Zámek migrace](03-struktura-webu.md#zámek-migrace)).
- Proces, který při startu čeká na databázi nebo migruje, lze bezpečně ukončit signálem `SIGTERM`:
  start se přeruší mezi pokusy o připojení nebo mezi kroky migrace, rozběhnutý krok se vždy dokončí
  ([17 — Běh procesu enginu](17-nasazeni.md#běh-procesu-enginu)).

Podporované drivery: `mysql`/`mariadb` (`Libs::MyDBI::DRIVER::MySQL` — dvě spojení na pool:
čtecí s autocommit a zapisovací transakční) a `postgres` (`DRIVER::Postgre` — jedno spojení,
`schema`). Rozdíly dialektů (LIMIT/OFFSET, boolean) řeší engine; ve vlastním SQL je řeš podle
`$DBI->getDbDriver("db1")`.

### Šifrované spojení a volby DSN (`dsn_options`)

Engine skládá DSN z klíčů `database`, `host` a `port` (`dbi:mysql:dbname=…;host=…;port=…`, `dbi:Pg:…`).
Volitelný klíč **`dsn_options`** k němu připojí další volby ovladače oddělené středníkem — cokoli, co umí
`DBD::mysql` nebo `DBD::Pg`:

```perl
'db1' => {
    dbdriver    => "mysql",
    # … ostatní klíče beze změny
    dsn_options => "mysql_ssl=1",
},
```

| Příklad | Význam |
| --- | --- |
| `mysql_ssl=1` | MySQL/MariaDB: vždy TLS, bez ověření certifikátu serveru (server musí mít TLS zapnuté) |
| `mysql_ssl=1;mysql_ssl_ca_file=/cesta/ca.pem;mysql_ssl_verify_server_cert=1` | TLS s ověřením certifikátu a jména serveru podle dokumentace `DBD::mysql` — pro databázi mimo důvěryhodnou síť |
| `mysql_ssl=0` | nikdy TLS; vypne i automatický záložní pokus popsaný níže |
| `mysql_connect_timeout=5` | časový limit připojení v sekundách |
| `sslmode=require`, `connect_timeout=5` | PostgreSQL (parametry `libpq`) |

Bez `dsn_options` (výchozí stav) je DSN stejný jako ve starších verzích enginu a spojení **není šifrované**.
Výjimkou je MySQL 8 a novější: účty tam mají výchozí plugin `caching_sha2_password` a server plné ověření
hesla po nešifrovaném spojení odmítne (chyba 2061 `Authentication requires secure connection`). Ovladač
proto po této chybě pokus sám zopakuje s `mysql_ssl=1`. Server si ověřené heslo drží v paměti, takže další
spojení téhož účtu projdou i nešifrovaně (do restartu serveru nebo `FLUSH PRIVILEGES`) — které spojení poolu
je šifrované, tedy není dané předem. Kdo chce šifrovat vždy, nastaví `dsn_options => "mysql_ssl=1"`
(ověřeno i s MariaDB 13). MariaDB a MySQL s `mysql_native_password` chybu 2061 nevracejí a připojují se beze změny.

Když se připojit nepodaří, engine to zkouší `trayconnect`-krát po 1 s a do logu píše důvod:
`[E] … Connect to mysql dbid:db1 connect_status:0 error:<kód> <text chyby DBI>` (heslo v hlášce není).

## Nízkoúrovňové API (`$DBI`)

SQL se píše **bez úvodního klíčového slova** (doplní ho metoda), hodnoty přes placeholdery `?`.
Všechny metody pracují na **poolu 0** daného `dbid`.

```perl
# SELECT → DBI statement handle
my $SQL = $DBI->select("db1", "id, title FROM tasks WHERE done = ? ORDER BY created DESC", ['f']);
while (my $row = $SQL->fetchrow_hashref) { ... $row->{'title'} ... }
$SQL->finish;

# agregace jedním dotazem
my $SQL = $DBI->select("db1", "COUNT(*) AS total, SUM(CASE WHEN done = 't' THEN 1 ELSE 0 END) AS done FROM tasks", []);
my $stats = $SQL->fetchrow_hashref; $SQL->finish;

# INSERT / UPDATE / DELETE — zapisovací spojení je transakční: vždy commit nebo rollback
$DBI->insert("db1", "INTO tasks (title, done) VALUES (?, ?)", ["Nákup", 'f']);
my $id = $DBI->getLastInsertID("db1", "tasks");          # POZOR: před commit
my $n  = $DBI->update("db1", "tasks SET done = ? WHERE id = ?", ['t', $id]);   # počet řádků ("0E0" = žádný)
$DBI->delete("db1", "FROM tasks WHERE id = ?", [$id]);
if ($DBI->error("db1")) { $LOG->error($DBI->getErrorMsg("db1")); $DBI->rollback("db1"); }
else                    { $DBI->commit("db1"); }

# celý příkaz (DDL apod.)
$DBI->command("db1", "TRUNCATE TABLE cache");
```

| Metoda | Poznámka |
| --- | --- |
| `select($dbid, $sql, \@bind)` | vrací `$sth`; po přečtení zavolej `finish` |
| `insert`, `update`, `delete`, `command` | zápis; `update` a `delete` vracejí počet ovlivněných řádků tak, jak ho dá DBI: při nule řetězec `'0E0'` (číselně 0, ale **pravdivá hodnota** — „nic se nesmazalo“ testuj `$n == 0`, ne `!$n`), při chybě `undef` (ověř `error($dbid)`) |
| `getLastInsertID($dbid, $table)` | id posledního INSERTu — u transakčních spojení volat **před** `commit` |
| `commit($dbid)`, `rollback($dbid)` | transakce zapisovacího spojení poolu 0 |
| `error($dbid)`, `getError($dbid)`, `getErrorMsg($dbid)` | chyba poslední operace (1/0, hash `err/errstr/state`, text) |
| `getDbDriver($dbid)` | `mysql` / `mariadb` / `postgres` |
| `getDAOList($dbid)` | názvy tabulek z DAO mapy |
| `getDAO($dbid, $table, $id \| {where, conds})` | DAO objekt bez entity (viz níže) |
| `sessionLock($dbid, $name, $wait)`, `sessionUnlock($dbid, $name)` | pojmenovaný zámek databázového spojení pro úlohy, které nesmějí běžet souběžně (viz [Zámek pro úlohy](#zámek-pro-úlohy-sessionlock)) |
| `endRequest()` | hranice requestu — volá ji engine sám na konci každého requestu (viz [Transakce a pool spojení](#transakce-a-pool-spojení)) |

Při `log.loglevel >= 3` engine před každý dotaz vloží komentář s místem volání
(`/* DB:db1 Services/Tasks/Tasks.pm line 132 */`) — v DB logu je vidět, odkud dotaz přišel.
Vázané hodnoty dotazů jsou v logu enginu jen v záznamech úrovně debug; záznamy úrovně error a info
obsahují jen jejich počet, dokud nezapneš `log.sql_values => 1` (jen pro ladění — hodnoty jsou osobní
údaje a hashe hesel).

> **Zápis bez `commit` se na konci requestu zahodí.** Zapisovací spojení je transakční. Engine na
> konci každého requestu (i po pádu akce) zavolá `$DBI->endRequest()`: rozpracovanou transakci na
> každém spojení poolu ukončí rollbackem a do logu zapíše
> `[E] … Uncommitted write rolled back at the end of request (missing commit) dbid:… dbidpool:…`.
> V enginu 2.x zůstala taková transakce otevřená a potvrdil (nebo zrušil) ji až některý další request
> — často jiného návštěvníka. Po každém `insert`/`update`/`delete`/`flush` proto vždy `commit`, nebo
> `rollback`.

### Zámek pro úlohy (`sessionLock`)

```perl
my $lock = $DBI->sessionLock("db1", "nocni-import", 0);     # 1 = zámek držíme, 0 = drží ho jiný proces, undef = ovladač zámek neumí / chyba
return unless ($lock or !defined($lock));                   # jiný proces už běží → nic nedělat
...                                                         # práce, která nesmí běžet dvakrát
$DBI->sessionUnlock("db1", "nocni-import") if ($lock);
```

Zámek drží databázový server pro spojení pool 0 (MySQL/MariaDB `GET_LOCK`, PostgreSQL poradní zámek
úrovně session). Třetí argument je čekání v sekundách (výchozí 0 = nečekat). Zámek **není součástí
transakce** — `commit`, `rollback` ani konec requestu ho neuvolní; uvolní ho `sessionUnlock`, zánik
spojení nebo konec procesu. Neznámé `$dbid` končí výjimkou. Stejný mechanismus používá zámek migrace
a fronta e-mailů (`Services::Email::sendAllEmail`).

### Vlastní SQL: stránkování, hledání, náhodné pořadí

- **LIMIT/OFFSET** nedávej do placeholderu (`LIMIT ?` DBD::mysql ocituje jako řetězec) — hodnoty převeď `int()` a vlož
  do textu: `"… ORDER BY created DESC LIMIT " . int($limit) . " OFFSET " . int($offset)`. Zápis `LIMIT n OFFSET m`
  funguje v MariaDB/MySQL i Postgres.
- **Řazení z requestu** nikdy neinterpoluj přímo — mapuj povolené hodnoty na pevné SQL fragmenty
  (`my %order = (name => "name_cs ASC", price => "price ASC"); $order{$razeni} || $order{name}`).
- **Hledání LIKE**: escapuj `%`, `_` a `\` ve vstupu (`$q =~ s/([%_\\])/\\$1/g`), použij `LOWER(col) LIKE LOWER(?)`
  s hodnotou `"%$q%"` (Postgres rozlišuje velikost písmen, MySQL ne).
- **Náhodné pořadí**: `RAND()` (MySQL/MariaDB) vs `random()` (Postgres) — větvi podle `$DBI->getDbDriver($dbid)`.
- `$DBI->select` vrací statement handle i při chybě dotazu (nebo `undef`, když selže `prepare`) — po volání
  zkontroluj `$DBI->error($dbid)` (a `defined $SQL`) dřív, než začneš číst.

## Entity

Entita = třída pro jednu tabulku. Dědí z `Entities::Entity`, která drží DAO objekt a vše
nezachycené na něj deleguje. Entita přidává vlastní validaci sloupců a automatická časová
razítka.

### Definice

Úplná kostra entity `Entities/Task/Task.pm` — zkompiluje se tak, jak je. Stejný soubor vytvoří
`make module TYPE=entity WEB=<web> NAME=Task ARGS='--table tasks'` (šablona
`PWE/tools/templates/entity.tmpl`; jinou databázi než `db1` volba `--dbid db2`). Při ručním
zakládání nahraď `Task` názvem entity a `tasks` názvem tabulky.

<!-- kostra: db entity Task --table tasks -->
```perl
package Entities::Task::Task;

=head1 NAME

Entities::Task::Task - entita nad tabulkou tasks (databaze db1)

=cut

use strict;
use base qw(Entities::Entity);

my ($CONF, $LOG, $VALIDATE, $DBI, $USER, $WEB);

=head2 B<[Public] new($conf,$log,$validate,$dbi,$user,$web,$opts)>

    Konstruktor entity (vola ho Libs::Entities: jednou pri startu enginu a pri kazdem
    createEntityObject). Sloupce tabulky tasks jsou metody objektu (getter i setter),
    zapis provede flush(). $opts = hodnota primarniho klice (nacte radek), nebo hash voleb DAO.

=cut

sub new {
    my ($class, $conf, $log, $validate, $dbi, $user, $web, $opts) = @_;

    $DBI      = $dbi;
    $LOG      = $log;
    $CONF     = $conf;
    $USER     = $user;
    $WEB      = $web;
    $VALIDATE = $validate;

    my $self = new Entities::Entity($CONF, $LOG, $VALIDATE, $DBI, $USER, $WEB, "db1", "tasks", $opts);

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
    require Libs::User;
    require Libs::Web;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $USER     = new Libs::User;
    $WEB      = new Libs::Web;
}

1;
```

K modulu patří `Entities/Task/rb.tmpl` a `rb_<LANG>.tmpl` pro každý další jazyk (texty chyb
validace sloupců; mohou být prázdné, musí končit prázdným řádkem).

Kontrakt entity se od stránky a služby liší:

- **Konstruktor** má pořadí `($class, $conf, $log, $validate, $dbi, $user, $web, $opts)` — **bez**
  `$entities`; proto v seznamu `my (…)` ani v bloku `KOMODO` není `$ENTITIES`. `$opts` je hodnota
  primárního klíče (načte řádek), hash `{where => …, conds => […]}`, nebo nic (prázdný řádek).
- Entita **nemá injektory ani hooky**: metody `Service_*`, `Site_*`, `newRequest`, `flush` (ve smyslu
  hooku) ani `autostart` engine na entitě nevolá. Službu, kterou entita potřebuje, jí předej
  argumentem z volající služby.
- Engine vytvoří při startu **jednu sdílenou instanci** každé entity (s volbou
  `{disable_db_pooler => 1}`, tedy nad sdíleným spojením pool 0) — jen pro metadata a validaci.
- Název entity je identifikátor Perlu a adresář, soubor i balíček se jmenují stejně
  (`Entities/<X>/<X>.pm`, `package Entities::<X>::<X>;`), stejně jako u stránky.

Vlastní validace sloupce se do kostry doplní jako metoda se jménem sloupce — ořízne mezery
a prázdný název odmítne:

```perl
sub title {
    my $self = shift;
    if (@_) {
        my ($value) = @_;
        $value =~ s/^\s+|\s+$//g if (defined($value));
        unless (defined($value) and length($value)) {
            $self->SUPER::setErrorList("Invalid write data : column_name:title, value:empty");
            return undef;
        }
        return $self->SUPER::title($value);
    }
    return $self->SUPER::title();
}
```

Tabulka `tasks` musí existovat (migrace), jinak se entita při startu nenačte (`Unknown DAO
MAP`). Loader `Libs::Entities` vytvoří jednu **sdílenou** instanci každé entity (pro validaci
a metadata); pro práci s daty se vytvářejí **nové instance**.

### Vytvoření instance

```perl
my $T = $ENTITIES->createEntityObject('Task');                                       # prázdný řádek → flush udělá INSERT
my $T = $ENTITIES->createEntityObject('Task', 42);                                   # podle primárního klíče
my $T = $ENTITIES->createEntityObject('Task', {where => "title = ?", conds => ["Nákup"]});   # podle podmínky (první řádek)
```

Pokud řádek neexistuje, objekt zůstane prázdný (do logu jde `info` „Couldn't load any row“) —
`$T->id` je `undef` a `flush` by provedl INSERT. Vzor „načti nebo založ“ tak nepotřebuje
zvláštní kód; **změna existujícího řádku si proto musí existenci ověřit sama**
(`return undef unless ($T->hasPrimaryValue());`), jinak úprava neexistujícího id založí nový řádek.
Stejně se chová `createEntityObject('Task', 0)`, `''` i `undef`: prázdný objekt, `flush` = INSERT.
Instance si půjčuje spojení z poolu a vrací ho při zániku — drž ji jen v lokální
proměnné, ne v atributu služby. Když se instanci nepodaří vytvořit (neznámá entita, neplatný název,
chyba konstruktoru), vrací `createEntityObject` `undef` a chybu zaloguje.

### Čtení a zápis

```perl
my $title = $T->title;                 # getter = název sloupce
$T->title("Nákup");                    # setter: validuje podle typu a délky sloupce (+ vlastní metoda entity)
$T->done('t');                         # ENUM: jen povolené hodnoty
my $data = $T->getMirroredData();      # { id => 1, title => ..., done => ..., created => ... } pro šablonu

my $id = $T->flush;                    # INSERT (bez PK) nebo UPDATE (s PK); vrací PK; undef při chybě
$T->logit;                             # zapíše do logu "INSERT DATA table:tasks id:1 title:Nákup(VARCHAR) ..." nebo chyby
if ($T->error) {                       # neplatná hodnota, duplicita, chyba DB
    $T->rollback;                      # vrátí transakci a vyčistí objekt
} else {
    $T->commit;                        # potvrdí; seznam změn se vyprázdní
}

$T->DELETE_ROW; $T->logit; $T->error ? $T->rollback : $T->commit;    # smazání podle PK
```

| Metoda | Účel |
| --- | --- |
| `<sloupec>()` / `<sloupec>($v)` | getter / setter s validací; neplatná hodnota → `undef` + chyba v objektu |
| `flush()` | zápis změněných sloupců; kontrola UNIQUE sloupců před zápisem. Má-li objekt chybu z validace (setter odmítl hodnotu), **nezapíše nic** a vrátí `undef` |
| `commit()`, `rollback()` | transakce spojení entity |
| `error()` | 1, pokud je chyba (DB nebo validační) |
| `getErrorList()` | texty chyb; `existsUniqueError()` — šlo o duplicitu? |
| `logit($text)` | standardní log řádek o změně (volat po `flush`) |
| `DELETE_ROW()` | DELETE podle PK |
| `refreshTABLE($where, \@conds)` | znovu načíst řádek podle podmínky |
| `getMirroredData()` | hash všech sloupců |
| `getPrimaryValue()`, `getPrimaryColumnName()` | PK |
| `getChangeList()` | změněné sloupce od posledního načtení/commitu |
| `getValue($col, 'type'\|'size'\|'def'\|'null'\|'unique'\|'enumv')` | metadata sloupce |
| `setUniqueCheckValue(0)` | vypnout kontrolu unikátnosti při flush |
| `DAORef()` | podkladový DAO objekt |

Setter sám **nepadá** — zapíše chybu do objektu a vrátí `undef`; `flush` pak nezapíše nic (ani
ostatní, platné sloupce — jinak by se uložila jen část dat) a `error()` je pravdivé. Sloupec `UNIQUE`
se před zápisem ověřuje dotazem: duplicita = `flush` vrátí `undef` a `existsUniqueError()` je pravdivé.
Sloupec se nesmí jmenovat jako metoda DAO — konstruktor to odmítne (`die`). Jsou to názvy `new`,
`flush`, `select`, `insert`, `update`, `delete`, `commit`, `rollback`, `error`, `logit`, `DB`, `DAO`,
`DESTROY`, `AUTOLOAD`, `KOMODO`, `DELETE_ROW`, `refreshTABLE`, `resetRow`, `clearAllMethod`,
`defaultValue`, `sqlKeyword`, `logValue`, `logColumn`, `logQuery`, `bindLog`, `checkVarchar`,
`CheckValue`, `CheckUniqueValue`, `createInsertQuery`, `createUpdateQuery`, `createDeleteQuery`,
`existsPublicMethodName`, `existsInternalMethodName`, `existsUniqueError` a všechny, které začínají
`get` nebo `set` a pokračují `Value`, `ChangeList`, `ErrorList`, `PrimaryColumnName`, `PrimaryValue`,
`WhoCallingMe`, `UniqueCheckValue`, `RunDBMethod` (navíc `getError`, `getRewrite`, `getTableName`,
`getMethodList`, `getLastInsertID`, `getMirroredData`, `hasPrimaryValue`). V praxi narazí sloupce
`error`, `update`, `delete`, `select` a `commit` — pojmenuj je jinak (`error_text`, `updated`).

Hodnoty `undef` a `''` se zapisují jako `NULL` (resp. výchozí hodnota sloupce). **Řetězec je vždy
hodnota** a do dotazu se váže: `'NULL'` nebo `'NOW()'` nastavené do textového sloupce se uloží jako
tento text, `'NULL'` do číselného nebo boolean sloupce setter odmítne jako každé jiné nečíslo (vrátí
`undef`, `error()` je pravdivé). Hodnotu z formuláře tak lze setteru předat přímo — návštěvník, který
do pole napíše `NULL` nebo `NOW()`, uloží jen ten text. Klíčové slovo SQL zapisuje pouze kód, a to
**odkazem na skalár**:

```perl
$T->deleted_at(\'NULL');             # SQL NULL - i u sloupce s vychozi hodnotou ('' by zapsalo vychozi hodnotu)
$T->started(\'NOW()');               # cas databaze; stejne \'CURRENT_TIMESTAMP' a \'current_timestamp()'
$T->note($USER->getParam("note"));   # retezec je vzdy hodnota: "NULL" z formulare se ulozi jako text
```

Přijímají se jen tato čtyři klíčová slova (`NULL`, `NOW()`, `CURRENT_TIMESTAMP`,
`current_timestamp()`); `\'NULL'` do sloupce `NOT NULL` a jakýkoli jiný odkaz setter odmítne. Getter
a `getMirroredData()` vracejí po takovém nastavení text klíčového slova, skutečnou hodnotu až po novém
načtení řádku. Kvůli kompatibilitě se ve sloupcích typu datum a čas (`DATE`, `TIME`, `DATETIME`,
`TIMESTAMP`, …) zapisují jako SQL výraz i obyčejné řetězce `'NOW()'`, `'CURRENT_TIMESTAMP'`
a `'current_timestamp()'` — text tam platnými daty být nemůže. Obyčejné `'NULL'` klíčovým slovem není
v žádném sloupci. Do verze 2.x se každý z těchto řetězců zapsal jako klíčové slovo v jakémkoli sloupci:
`NULL` z formuláře uložilo SQL `NULL` (a obešlo pravidlo povinného pole), `NOW()` aktuální čas místo
textu.

### Na co si dát pozor u entit

- `error()` je pravdivé už po **neúspěšném setteru** (dřív než `flush`); po nastavení hodnot zkontroluj `error()` a
  při chybě udělej `rollback` — `flush` se s chybou v objektu stejně neprovede.
- `getErrorList()` vrací texty `"Invalid write data : column_name:<sloupec>, value:<hodnota>"` — služba z nich
  může odvodit klíč `error_validate__<sloupec>` pro messenger.
- `rollback()` objekt **resetuje** (hodnoty na defaulty, PK pryč). Při opakování zápisu (kolize UNIQUE, nové číslo
  objednávky) vytvoř novou instanci; `existsUniqueError()` volej před `rollback`.
- DAO validuje jen INT/TINYINT/VARCHAR/ENUM/DECIMAL/BOOLEAN; `TEXT`, `DATETIME`, `TIMESTAMP` projdou bez kontroly
  (řetězec `'NOW()'` se ve sloupci typu datum a čas zapíše jako SQL výraz; do jiného sloupce se klíčové slovo
  předává odkazem `\'NOW()'`, viz výše).
- Metody `insert()`/`update()`/`delete()` entity jsou interní pro `flush` (insert přepíše PK objektu) — pro podřízené
  řádky použij vlastní entitu nebo `$DBI` na poolu 0.
- Více tabulek v jedné logické operaci (objednávka + položky) není jedna transakce — zapisuj hlavičku, pak položky, a
  při chybě položky kompenzačně smaž hlavičku, nebo použij `$DBI` na poolu 0 s jedním `commit`.

### Automatická časová razítka

`Entities::Entity::flush` před zápisem doplní sloupce, které uživatel sám nezměnil:
`updated` (TIMESTAMP s defaultem NULL) = `NOW()` při UPDATE, `created` (TIMESTAMP s defaultem)
= `NOW()` při INSERT, a každý sloupec s defaultem `CURRENT_TIMESTAMP`. Stačí tabulku
definovat jako v tutoriálu.

### Vlastní validace sloupce

Přepiš metodu sloupce (viz `title` výše). Vzor z enginu (`Entities/MailQueue`):

```perl
sub mailto {
    my $self = shift;
    if (@_) {
        my ($value) = @_;
        $value =~ s/.*<(.*)>.*/$1/;
        return ($VALIDATE->is_email($value) ? $self->SUPER::mailto(@_)
                                             : $self->SUPER::setErrorList("Invalid write data : column_name:mailto, value:$value"));
    }
    return $self->SUPER::mailto();
}
```

Stejná metoda se použije při deklarativní validaci stránky (`validate => [{entity =>
'Entities::Task', parameters => ['title']}]`) — pravidlo je tak na jednom místě pro formulář
i pro zápis.

Validace přes entitu **request neshodí**: když metoda sloupce spadne, engine pád zaloguje, pošle
hlášení a vrátí klíč chyby `Internal_error-entity_crashed:<entita>:<sloupec>` (entita zůstává
načtená); nejde-li instanci vytvořit, `Internal_error-entity_create_failed:<entita>`, pro neznámou
entitu `Internal_error-entity_not_exist:<entita>`. Vrstva `unique` s parametrem `primary` ověřuje
unikátnost i při úpravě existujícího řádku (klíč `error_validate_unique__<parametr>`). Název entity
v `createEntityObject` i v pravidlech musí být identifikátor (písmena, číslice, podtržítko).

### Sdílená instance

`$ENTITIES->getEntityObject('Task')` vrací sdílenou instanci nad poolem 0 — jen pro čtení
metadat (`getValue($col,'type')`, `getMethodList`) nebo validaci, **nikdy pro zápis**. Engine ji na
konci každého requestu (a při validaci před každou hodnotou i po ní) vrací do výchozího stavu, takže
chyba validace z jednoho requestu neplatí v dalším. Pro neznámou
entitu vrací prázdný hash `{}` (ne objekt) a zaloguje chybu — existenci ověř předem
(`$ENTITIES->isExistEntity('Task')`).

## DAO bez entity

Pro tabulku bez vlastní entity (např. číselník):

```perl
my $D = $DBI->getDAO("db1", "cities", 5);                                   # nebo {where => "code = ?", conds => ['PRG']} nebo nic
$D->name("Praha"); $D->flush; $D->error ? $D->rollback : $D->commit;
```

API je stejné jako u entity (entita na DAO deleguje), chybí jen vlastní validace a razítka.

## Transakce a pool spojení

- **Pool 0** je sdílené spojení pro `$DBI->select/insert/…`; `commit("db1")` potvrdí vše, co na
  něm v requestu proběhlo.
- **Hranice requestu.** Na konci každého requestu engine volá `$DBI->endRequest()`: na všech
  spojeních poolu ukončí rozpracovanou transakci rollbackem (nepotvrzený zápis zahodí a zaloguje jako
  chybu), smaže chybu poslední operace (`error($dbid)` začíná v dalším requestu od nuly) a sdílené
  instance entit vrátí do výchozího stavu. Na PostgreSQL tím skončí i transakce otevřená pouhým čtením
  nebo zrušená chybným dotazem (spojení by jinak odmítalo všechny další příkazy). Transakce tedy
  nemůže přesáhnout request.
- Každé spojení si drží nejvýš `stmt_cache_max` připravených dotazů (`conf/<profil>.conf`, výchozí
  500, `0` = bez cache) — web, který skládá SQL s proměnnou částí, tak nezahltí paměť procesu ani
  serveru.
- Každá **entita** si půjčí vlastní spojení z poolu (nejvýš `db_pool` kusů); její `commit` se týká
  jen jejího spojení. Spojení poolu se otevírají **až při použití**: první entita, která žádné volné
  nenajde, si otevře další, a to pak zůstane otevřené do konce procesu — proces, který entity
  nepoužívá, drží jediné spojení (`db_pool_lazy => 0` v `conf/<profil>.conf` otevře všechna už při
  startu). Při vyčerpaném poolu dostane entita pool 0 (zaloguje se varování), stejně jako když se
  další spojení otevřít nepodaří (chyba v logu, další pokus nejdřív za 10 s).
- MySQL/MariaDB čtou přes zvláštní spojení s autocommitem, takže SELECT neotevírá transakci.
  Postgres má jedno spojení — po SELECTu bez zápisu není commit nutný, engine ho dělá sám tam,
  kde řádek načetl (session).
- Dvě entity, které mají být atomické, pracují na různých spojeních — pro skutečnou atomicitu
  použij `$DBI` na poolu 0 s jedním `commit`, nebo pořadí zápisů navrhni tak, aby dílčí selhání
  nevadilo.
- Při výpadku DB `testConnection` (každých `pwe.db_ping_interval` s) spojení obnoví; mezi pingy
  se výpadek projeví chybou dotazu (`error()`).

## Stránkované tabulky (`Services::DBTable`)

Služba `DBTable` (`core_services => ["DBTable"]`) vrátí z SQL dotazu data pro stránkovanou,
řaditelnou tabulku. **Nic si neukládá** — entitu ani tabulku v databázi nemá. Dotaz (`query`,
`conditions`, `groupby`) a výchozí nastavení předává stránka při každém volání `genTable` a platí vždy
to, co právě předala; co si zvolil návštěvník (strana, řazení, počet řádků), nese adresa requestu.
Odkazy stránkování a řazení proto posílají celý stav tabulky a adresu jde uložit do záložek nebo
poslat dál.

```perl
sub Service_DBTable { my ($self, $input) = @_; $DBTABLE = $input; }

my $table = $DBTABLE->genTable(
    name        => 'tasks-list',                # název tabulky = její id v odkazech (parametr tableid) a id elementu v HTML
    tmpl        => "Pages/ukoly/table.html",    # šablona tabulky — služba ji nerenderuje, jen vrací (pro ajax_tmpl)
    query       => "* FROM tasks WHERE done = ?",   # část za SELECT
    conditions  => ['f'],                       # bind hodnoty
    ordercolumn => "created",                   # výchozí řazení
    ordercolumns => [qw(title created done)],   # sloupce, podle kterých smí návštěvník řadit (parametr ordercolumn)
    orderby     => "DESC",                      # ASC | DESC
    maxrow      => 10,                          # řádků na stránku (výchozí 40)
    # volitelně: dbid (db1), groupby ("GROUP BY col"), nlimit (čísel stránek, 10), gopage (1),
    #            page/func (cíl odkazů, výchozí aktuální), script, appendurl ("uid=5&tab=1" - filtr stránky),
    #            maxrow_max (nejvíc řádků na stránku z requestu, výchozí http.dbtable_maxrow_max = 200),
    #            id (id tabulky v odkazech, když se má lišit od name),
    #            reset (číslo strany z requestu se nepoužije), resetall (z requestu se nepoužije nic)
);
```

Vrácený hash (`$table`):

| Klíč | Význam |
| --- | --- |
| `rows` | pole hashů = řádky aktuální stránky (`fetchrow_hashref`) |
| `rowcount`, `endpage`, `gopage` | celkem řádků, poslední strana, aktuální strana |
| `pagelist` | čísla stran pro stránkovací lištu |
| `maxrow`, `nlimit`, `ordercolumn`, `orderby` | aktuální nastavení (výchozí hodnoty stránky upravené parametry requestu) |
| `id`, `name`, `tmpl` | id tabulky v odkazech, název, šablona |
| `script`, `appendurl`, `appendmap` | začátek odkazů (`/<skript>?page=…&func=…`), filtr stránky a tentýž filtr jako hash; `script` a `appendurl` jsou upravené pro vložení do odkazu |
| `pagestate`, `orderstate` | stav tabulky pro odkazy (viz [níže](#stav-tabulky-v-adrese)) |
| `dbid`, `page`, `func`, `query`, `groupby`, `conditions` | hodnoty předané stránkou (`conditions` je pole) |
| `select` | výsledné SQL (ladění) |
| `error` | `1`, když dotaz skončil chybou (`rows` je pak prázdné pole a `genTable` nekončí výjimkou), jinak `0` |

Klíče `sid`, `created` a `updated` z verze 2.x (sloupce tabulky `dbtable`) ve výstupu nejsou.

### Stav tabulky v adrese

Odkazy řazení a stránkování posílají parametry `tableid`, `gopage`, `ordercolumn`, `orderby`,
`maxrow` a `nlimit`. Služba je použije jen pro tabulku, jejíž id se shoduje s `tableid` (nebo název
s parametrem `tablename`) — řazení jedné tabulky tak nepřeřadí ostatní tabulky na stránce.

**Id tabulky** (`$table->{id}`, parametr `tableid`) je její `name`, pokud má jen znaky `A-Z a-z 0-9 _ . -`
a nejvýš 64 znaků; jinak `t` a 16 hexadecimálních znaků (otisk názvu). Tabulka bez názvu má id `table`
— **více tabulek na jedné stránce proto potřebuje různé názvy**. Volba `id` určí id výslovně. Id už
není číslo z databáze jako ve verzi 2.x.

Protože se nic neukládá, **nese každý odkaz celý stav**. Výstup ho nabízí hotový ve dvou klíčích:

| Klíč | Obsah | Kdo ho používá |
| --- | --- | --- |
| `pagestate` | `tableid=<id>` a za ním řazení, `maxrow` a `nlimit`, pokud se liší od výchozích hodnot stránky (např. `tableid=tasks-list&ordercolumn=title&orderby=ASC`) | odkazy stránkování (`pagination.html`, `pager.html`), které připojují `&gopage=N` |
| `orderstate` | `tableid=<id>` a `maxrow`, `nlimit`, pokud se liší od výchozích | odkazy řazení (`orderby.html`), které připojují `&ordercolumn=…&orderby=…`; nové řazení začíná od první strany |

Vlastní odkaz sestav z nich, např. odkaz na druhou stranu:
`[% table.script %]&[% table.pagestate %]&gopage=2` (a `&[% table.appendurl %]`, má-li tabulka filtr).
Odkaz jen s `tableid=…&gopage=2` ztratí řazení i počet řádků, které si návštěvník zvolil. Odkaz bez
parametrů tabulky ji vrací do výchozího stavu.

**Tyto parametry jsou vstup od návštěvníka.** Služba je omezuje sama: `ordercolumn` musí být
identifikátor (`sloupec` nebo `tabulka.sloupec`) a s volbou `ordercolumns` jen sloupec z toho
seznamu, `maxrow` je 1 až `maxrow_max`, `nlimit` 1 až 50, `gopage` 1 až počet stran; hodnoty mimo meze
se ignorují nebo oříznou. **Volbu `ordercolumns` uváděj vždy** — bez ní smí návštěvník řadit podle
kteréhokoli sloupce dotazu, i takového, který tabulka nezobrazuje (pořadí řádků pak prozrazuje jeho
hodnoty). Stránka má parametry navíc omezit pravidly (`rules`) — pravidlo pro `tableid` je název
tabulky, ne číslo:

```perl
$self->{'rules'}->{'default'}->{'tableid'}     = [['is_regx', 'error_table', 'parameter', qr/\Atasks-list\z/]];
$self->{'rules'}->{'default'}->{'gopage'}      = [['is_regx', 'error_table', 'parameter', qr/\A[1-9][0-9]{0,5}\z/]];
$self->{'rules'}->{'default'}->{'ordercolumn'} = [['is_regx', 'error_table', 'parameter', qr/\A(?:title|created|done)\z/]];
$self->{'rules'}->{'default'}->{'orderby'}     = [['is_regx', 'error_table', 'parameter', qr/\A(?:ASC|DESC)\z/]];
```

Volba `reset => 1` znamená „číslo strany z requestu nepoužij“ (tabulka začne od výchozí strany),
`resetall => 1` „z requestu nepoužij nic“ (platí jen hodnoty z `%opt`). Totéž udělají parametry
requestu `reset=1` a `resetall=1` pro tabulku, kterou request jmenuje.

### Filtr stránky: `appendurl`

Filtr (hledaný text, stav objednávky, kategorie — další parametry requestu, ze kterých stránka skládá
`query` a `conditions`) si služba **nepamatuje**. Stránka ho čte z requestu při každém volání a předává
ve volbě `appendurl`, aby ho odkazy stránkování a řazení nesly dál:

```perl
$self->{'rules'}->{'default'}->{'tableid'} = [['is_regx', 'error_table', 'parameter', qr/\Apeaks\z/]];
$self->{'rules'}->{'default'}->{'min'}     = [['is_enum', 'error_min', 'parameter', 8000, 8100, 8500]];

sub default {
    my $self = shift;

    my $min = $USER->getParam("min", 0, 8000);      # filtr: z formulare i z odkazu tabulky, jinak vychozi hodnota

    my $table = $DBTABLE->genTable(
        name         => 'peaks',
        query        => "id, name, height FROM doc_peaks WHERE height >= ?",
        conditions   => [$min],                     # dotaz se sklada z aktualniho requestu
        appendurl    => "min=$min",                 # odkazy strankovani a razeni nesou filtr dal
        ordercolumn  => "height",
        ordercolumns => [qw(name height)],
        orderby      => "DESC",
        maxrow       => 5,
    );
    ...
}
```

- Hodnota v `appendurl` patří do adresy: číslo nebo hodnotu z výčtu lze vložit přímo, volný text
  (hledání) předej URL-kódovaný, např. `"q=" . URI::Escape::uri_escape($q)` (`use URI::Escape ();`,
  modul je v `pwe-base`).
- Formulář filtru odesílá jen své pole (bez `tableid` a `gopage`), nový filtr tedy začíná na první
  straně a s výchozím řazením. **Nepodmiňuj `reset => 1` přítomností parametru filtru** — filtr
  cestuje v `appendurl` každým odkazem tabulky, takže by každý odkaz stránkování skončil na straně 1.
- Do verze 2.x si služba dotaz i vázané hodnoty ukládala a v dalších requestech používala uložené,
  ne ty od stránky (změna filtru potřebovala `reset => 1`). Teď platí vždy dotaz z aktuálního volání
  — filtr, který v `appendurl` není, se po kliknutí na další stranu nebo na řazení ztratí.

### Šablony a AJAX

Šablony enginu:

```
[% SET enable_ajax = 1 %]
<th>[% INCLUDE Services/DBTable/orderby.html thname = rb.th_title ordercolumn = "title" ajaxjson = "$enable_ajax" %]</th>
...
[% FOREACH t IN table.rows %] ... [% t.title | html %] ... [% END %]
...
[% IF table.endpage > 1 %][% INCLUDE Services/DBTable/pagination.html table = table ajaxjson = "$enable_ajax" %][% END %]
[% INCLUDE Services/DBTable/pager.html table = table %]          [% # jednoduché „zpět / další“ %]
```

AJAX překreslení jen tabulky (odkazy mají `ajaxjson=1`):

```perl
if ($USER->getParam("ajax_request", 0, undef)) {
    $WEB->printHttpHeader('type' => 'ajax');
    $WEB->printAjaxLayout(ajax_id => [$table->{'name'}], ajax_tmpl => [$table->{'tmpl'}], ajax_data => {table => $table});
} else {
    $WEB->printHttpHeader(); $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(html_main => "Pages/ukoly/main.html", table => $table);
}
```

a v `main.html` obal `<div id="[% table.name %]">[% INCLUDE Pages/ukoly/table.html %]</div>`.
Šablona tabulky musí začínat `[% PROCESS templates/resource_bundle.tmpl %]`, protože se
renderuje i samostatně. Vlastní šablona stránkování nebo řazení (kopie šablony enginu ve webu)
musí odkazy skládat z `table.pagestate` / `table.orderstate` stejně jako dodané šablony.

Poznámky k `genTable`:

- `ordercolumn` z requestu musí být identifikátor (`sloupec` nebo `tabulka.sloupec`) — u dotazů
  s JOIN sloupce **aliasuj** (`p.name_cs AS name_cs`), řaď podle aliasu a alias uveď v `ordercolumns`.
- Odkazy tabulky míří na `page` a `func` z voleb; bez nich na stránku a akci **aktuálního requestu**.
  Vykresluje-li tabulku i jiná akce (odpověď na POST formulář — `add`, `toggle`), uveď
  `page => 'ukoly', func => 'default'` výslovně, jinak by odkazy řazení a stránkování vedly na akci
  formuláře (405 u akce jen pro POST).
- Akce, která po zápisu (POST) tabulku znovu vykresluje, stav tabulky v adrese nemá — tabulka se
  vykreslí ve výchozím stavu. Má-li zůstat na stejné straně a ve stejném řazení, pošli stav ve
  formuláři jako skrytá pole (`tableid` = `table.id`, `gopage`, `ordercolumn`, `orderby`; případně
  `maxrow` a filtr) — vzor je v [tutoriálu](12-tutorial-ukolnicek.md) (`Pages/ukoly/table.html`).

Dvoukrokové API: `my $TO = $DBTABLE->genTableOptions(%opt);` vrátí objekt nastavení
`Services::DBTable::Options` — obyčejný objekt v paměti requestu (není to entita, nemá `flush` ani
`commit`) s metodou pro každou hodnotu (`id name dbid page func script appendurl tmpl query conditions
groupby ordercolumn orderby maxrow nlimit gopage rowcount endpage`; bez argumentu čte, s argumentem
nastaví; `conditions` je odkaz na pole) a s `getMirroredData()`. Nastavení lze před dotazem upravit
(`$TO->maxrow(100)`) a pak zavolat `my $table = $DBTABLE->genTableData($TO);`.

Metody z verze 2.x zůstávají kvůli kompatibilitě: `resetTableOptions($name)` nedělá nic a vrací 0
(není co mazat), `existTableOptions($name)` vrací 1, když aktuální request nese stav této tabulky
(`tableid` nebo `tablename`), `getTableOptions($name)` vrací prázdný objekt nastavení.

### Přechod z verze 2.x

- Tabulka `dbtable` a entita `Entities::DBTable` se nepoužívají. Do migrace přidej nový krok
  `DROP TABLE IF EXISTS dbtable;` — až ve chvíli, kdy nad databází neběží žádný proces se starší
  verzí enginu. `DBTable` z `core_entities` odstraň (engine s položkou běží dál — seznam jen povoluje,
  co se smí načíst).
- Klíče `http.dbtable_cleanup_every` a `http.dbtable_expire_days` zanikly; zůstává
  `http.dbtable_maxrow_max`.
- Pravidla pro `tableid` změň z čísla (`qr/\A[0-9]{1,10}\z/`) na název tabulky.
- Cíl odkazů (`page`, `func`) si služba už neukládá při prvním zobrazení tabulky: vykresluje-li ji
  i akce formuláře, uveď obě volby výslovně.
- Filtr předávej přes `appendurl` a čti ho z requestu při každém volání; `reset => 1` kvůli změně
  dotazu už není potřeba.
- Vlastní odkazy a vlastní šablony stránkování a řazení musí nést `pagestate` / `orderstate`.

## Více databází a Postgres

- Druhá databáze = další klíč v `database.conf` (`db2`) a entity s `"db2"` v konstruktoru.
- Postgres: boolean sloupce přijímají `t/f`, `true/false`, `1/0` (DAO je převede); `schema`
  v konfiguraci; `getLastInsertID` potřebuje název tabulky (sekvence); ENUM typy DAO
  nevaliduje. SQL v `dbversion` piš pro každý driver zvlášť.

## Web bez databáze

Bez `database.conf` engine neotevře žádné spojení; entity a služby závislé na DB se nenačtou
(`core_services`/`core_entities` nech prázdné, `pwe.save_opt_to => "file"`). Data mezi requesty
drží `$USER->setOpts/getOpts` (soubor v `pwe.opts_dir`), obsah se bere ze šablon nebo souborů.
