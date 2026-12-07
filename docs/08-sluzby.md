# 08 — Služby (Services)

Služba je singleton s business logikou: modul `Services/<X>/<X>.pm`, který engine vytvoří
jednou při startu a injektuje do stránek, vzhledů i jiných služeb metodou `Service_<X>`.
Do služby patří vše, co nepatří do controlleru: práce s entitami a transakcemi, výpočty,
komunikace s okolím, validační metody, přihlášení. Stránky pak zůstávají tenké.

## Kontrakt

Úplná kostra služby — zkompiluje se tak, jak je. Stejný soubor vytvoří
`make module TYPE=service WEB=<web> NAME=Tasks ARGS='--services Session'` (šablona
`PWE/tools/templates/service.tmpl`). Služba bez závislostí nemá injektor `Service_*` ani proměnnou
`$SESSION`; každá injektovaná služba naopak **musí** mít proměnnou v seznamu `my (…)` — bez ní se
modul s `use strict` nezkompiluje.

<!-- kostra: db service Tasks --services Session -->
```perl
package Services::Tasks::Tasks;

=head1 NAME

Services::Tasks::Tasks - sluzba Tasks

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $SESSION);

=head2 B<[Public] new($conf,$log,$validate,$dbi,$entities,$user,$web)>

    Konstruktor sluzby (vola ho loader pri startu enginu). Sluzba je jedna instance na proces;
    stranky, vzhledy a jine sluzby ji dostanou metodou Service_Tasks.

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

=head2 B<[Private] Service_Session($service)>

    Injektaz sluzby Session (vola loader).

=cut

sub Service_Session {
    my ($self, $input) = @_;
    $SESSION = $input;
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
    require Libs::Web;
    require Services::Session::Session;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Libs::Web;
    $SESSION = new Services::Session::Session;
}

1;
```

K modulu patří `Services/Tasks/rb.tmpl` a `rb_<LANG>.tmpl` pro každý další jazyk (mohou být prázdné,
musí končit prázdným řádkem). Do kostry se doplňují:

```perl
# Volitelné hooky životního cyklu (engine je volá, pokud existují)
sub autostart {                      # jednou po načtení a injektáži všech služeb
    my $self = shift;
    return;
}

sub newRequest {                     # na začátku každého requestu
    my $self = shift;
    $self->{'last_error'} = undef;   # stav minulého requestu do dalšího nepatří
    return;
}

sub flush {                          # na konci každého requestu
    my $self = shift;
    return;
}

# Veřejné metody = API služby
sub addTask {
    my ($self, %task) = @_;

    my $T = $ENTITIES->createEntityObject('Task');
    $T->title($task{'title'});
    $T->flush;
    if ($T->error) { $T->rollback; return undef; }
    $T->commit;
    return $T->id;
}

# Validátor použitelný v 'rules' stránek: definovaná hodnota = OK, undef = chyba
sub is_task_id {
    my ($self, $id) = @_;
    return undef unless (defined($id) and $id =~ /\A[1-9][0-9]{0,9}\z/);
    return ($ENTITIES->createEntityObject('Task', $id)->id ? 1 : undef);
}
```

Rozdíly proti stránce: konstruktor **nedostává** `$self` (vytvoří si vlastní hash), `$USER` je
vždy `Libs::User` (služba účtu se do jiných služeb injektuje jako `Service_UserAccount`),
`$WEB` je `Libs::Web` (ne vzhled webu — služba renderuje jen fragmenty přes `genTmpl`, např.
e-mail).

### Načítání a injektáž

1. `Libs::Services` načte všechny služby (web, pak povolené z enginu podle `pwe.core_services`)
   v abecedním pořadí.
2. Pro každou zavolá metody `Service_<Nazev>` s instancí jiné služby — pořadí načtení nehraje
   roli, injektáž proběhne až po načtení všech. Neexistující služba = služba se odregistruje
   (a s ní stránky, které ji vyžadují).
3. Zavolá `autostart()` tam, kde existuje.

Služba je **singleton pro celý proces**: data v `$self` přežívají requesty. Stav requestu
(přihlášený uživatel, košík) patří do `$USER` (opts) nebo do session a v `flush()` se má
vynulovat.

### Hooky a pořadí

`newRequest()` služeb se volá po `$USER->newRequest` a po `newRequest()` vzhledů; `flush()` se
volá na konci requestu před `$WEB->flush` a `$USER->flush`. Mezi službami navzájem pořadí
hooků nespoléhej — když služba A v `newRequest` potřebuje výsledek služby B, ať si ho od B
vyžádá sama (tak dělá `UserAccount`, která volá `Session->newSession()`).

**V `newRequest` ještě nejsou parametry requestu.** Engine je do `$USER` kopíruje až po hoocích
`newRequest` (pořadí: `$USER->newRequest` → vzhledy → služby → parametry). `$USER->getParam(…)` tam
proto vrací výchozí hodnotu; k dispozici je cookie/sid, prostředí requestu (`getEnv`), `page` a `func`.
Co závisí na parametrech, patří do metody volané ze stránky.

**Pád hooku nebo injektoru** (`die` v `newRequest`, `flush`, `autostart`, `Service_*`): engine chybu
zaloguje (`SERVICE : <X> METHOD: <metoda> [ CRASHED ]`) a pošle hlášení, ale služba **zůstává
zaregistrovaná jako tatáž instance** — stránky, vzhledy a ostatní služby ji dostaly při startu
a drží ji ve svých proměnných. (Do verze 2.x engine po pádu vytvořil novou instanci: hooky pak
dostávala nová, kód webu pracoval dál se starou, kterou už nikdo nenuloval, a data jednoho návštěvníka
mohl vidět další.) Znovu se po pádu načítají jen **stránky**. Co hook před pádem nestihl nastavit nebo
uklidit, v objektu zůstane — hooky proto piš tak, aby nepadaly: chybu zaloguj (`$LOG->error`) a vrať
se, a stav requestu nuluj hned na začátku `newRequest`.

### Stav requestu ve službě

Služba je singleton: `lastError`, cache výsledků nebo načtený účet přežijí do dalšího requestu. Nuluj je
v hooku `newRequest()` (nebo `flush()`), jinak uživatel uvidí chybu z cizího requestu. Šablony renderované
ze služby přes `$WEB->genTmpl` dostanou jen automatické proměnné enginu — **ne** výchozí hodnoty vzhledu
(`account`, `company`, `cart_count`); co šablona potřebuje, předej explicitně.

### Chyby

Metoda služby smí `die` — volání ze stránky je uvnitř `eval` stránky, takže spadne request
(500, report, reload stránky; služba sama zůstává stejnou instancí). Očekávané chyby (neplatná data, neexistující záznam) vracej
jako `undef` a nech stránku nastavit messenger. Zalogovat lze přes `$LOG->error/warning/info`.

### Služba jako validátor

Metoda služby se použije v pravidle `['Services::Tasks::is_task_id', 'error_task_id',
'parameter']` nebo v `replace`. Vrací definovanou hodnotu (OK) nebo `undef` (chyba). Validátor
**nemá padat**: `die` v něm engine zaloguje, pošle hlášení a request ukončí kódem 500 — služba zůstává
načtená a proces běží dál ([04 — Stránky](04-stranky.md#akce), [05 — Validace](05-validace.md)).
Chybu databáze ve validátoru proto ošetři a vrať `undef`. Validátor dostane **každou neprázdnou
hodnotu** parametru zvlášť.

### Transakce ve službě

Každá metoda si vytvoří vlastní instanci entity, zapíše a **sama commitne nebo rollbackne**:

```perl
sub setDone {
    my ($self, $id, $done) = @_;

    my $T = $ENTITIES->createEntityObject('Task', $id);
    return undef unless ($T->id);                  # neexistuje

    $T->done($done);
    $T->flush;
    $T->logit;                                     # zápis do logu (co se změnilo)
    if ($T->error) { $T->rollback; return undef; }
    $T->commit;
    return 1;
}
```

Detaily entit a nízkoúrovňového SQL jsou v [09 — Databáze a entity](09-databaze-a-entity.md).

## Vestavěné služby enginu

Web si je zapíná v `pwe.core_services` (a odpovídající entity v `pwe.core_entities`: `Session`
pro službu `Session`, `MailQueue` pro `Email`; `DBTable` a `UserAccount` entitu nemají).

### `Session` — DB session uživatele

Entita `Session`, tabulka `session` (SQL v migracích generátoru). Drží data session aktuálního
requestu a na konci je uloží (jen při změně).

| Metoda | Účel |
| --- | --- |
| `newSession()` | načte/založí řádek podle `sid` z cookie, expirovaný smaže; aktualizuje IP a User-Agent, nastaví jazyk uživatele; vrací hash dat. Volá ji služba účtu v `newRequest` |
| `regenerate()` (též `regenerateSid()`) | po přihlášení: přenese data session pod nové sid (ochrana proti session fixation), vrací nové sid |
| `destroySession()` | při odhlášení: smaže řádek session, zruší stav v `Libs::User`, vydá nové sid a pod ním založí prázdnou session; vrací nové sid |
| `getValue($key, $default)` | hodnota sloupce session (`lang`, `admin`, `messenger`, `expire`, `ipaddres`, `useragent`) |
| `setValue($key, $value)` | nastaví hodnotu; **klíč musí být sloupec tabulky** (jinak chyba v logu při flush) |
| `existKey($key)`, `existKeyValue($key)` | existence klíče / klíče s definovanou hodnotou |
| `flush()` | zapíše změny (UPDATE + commit jen při změně) |
| ostatní | deleguje na `Libs::User` (`getSid`, `getParam`, …) |

Vlastní data v session = vlastní sloupce v tabulce `session` (přidej migrací). Expirace
`http.cookie_expire_guest` dní od posledního requestu (posouvá se); expirované řádky, jejichž sid se už
neohlásí, služba průběžně maže (`http.session_cleanup_every`).

### `UserAccount` — účet a skupiny (ukázka)

Služba enginu `PWE/Services/UserAccount` je jen ukázka bez přihlášení: ve vývojovém režimu
(`pwe.development = 1`) dá skupinu `admin` každému návštěvníkovi, jinak nikomu (a do logu jednou
napíše varování, že web potřebuje vlastní službu). Generátor `make new` vytváří ve webu **vlastní**
`Services/UserAccount` (s databází nad `Session`) se stejnou zkratkou pro vývoj — výchozí
`pwe.development` je 0, tedy host — a tutoriál ji rozšiřuje o skutečné
přihlášení ([11 — Uživatelé a práva](11-uzivatele-a-prava.md)). API: `newRequest`, `getSession`,
`getAccount`, `getGroup`, `setLanguage`, `flush`; neznámé metody deleguje na `Session` → `Libs::User`,
proto ji stránky injektují do `$USER`.

### `DBTable` — stránkované a řaditelné tabulky

Z SQL dotazu udělá stránkovanou a řaditelnou tabulku. **Nic si neukládá** — entitu ani vlastní
tabulku v databázi nemá. Dotaz a výchozí nastavení předává stránka při každém volání `genTable`;
to, co zvolil návštěvník (strana, řazení, počet řádků), nese adresa requestu, takže odkazy
z dodaných šablon posílají celý stav tabulky a adresu jde uložit do záložek. Filtr stránky se do
odkazů předává volbou `appendurl`. Do verze 2.x služba ukládala nastavení i dotaz do tabulky
`dbtable` (entita `DBTable`); obojí zaniklo. Popis `genTable` včetně vstupů, výstupu a šablon je v
[09 — Databáze a entity](09-databaze-a-entity.md#stránkované-tabulky-servicesdbtable).

### `Email` — fronta e-mailů

Entita `MailQueue`, tabulka `mailqueue` (SQL v POD `PWE/Entities/MailQueue/MailQueue.pm`).
Zprávy se řadí do fronty a odesílají dávkově přes SMTP servery z `pwe.smtp_servers`.

| Metoda | Účel |
| --- | --- |
| `addEmailToQueue(to => …, from => …, subject => …, text => "Content-Type: text/plain; charset=UTF-8\n\nTEXT", %volitelne)` | zařadí e-mail (stav `N`); volitelně `textalt`, `cc`, `bcc`, `replyto`, `returnpath`, `errorto`, `attachments => [cesty]`, `started => 'YYYY-MM-DD HH:MM:SS'`; více adres v jednom poli odděl čárkou; předmět je vždy jeden řádek (znaky nového řádku z hodnoty se do hlaviček nedostanou); vrací 1 / `undef` |
| `sendAllEmail(%opt)` | odešle vše ve stavu `N`, jehož čas `started` nastal (`limit => N` = nejvýš N zpráv v jednom běhu); vrací počet odeslaných. Volat periodicky (cron stránka) |
| `updateSendResult($mid, 'Y'\|'N'\|'E')` | ruční změna stavu |

Stavy zprávy (`sendstatus`): `N` = čeká, `Y` = odesláno, `E` = trvale neúspěšná. Do stavu `E` jde zpráva
**hned**, když ji odeslat nejde nikdy (neplatná adresa, chybí odesílatel nebo příjemce, poškozená
příloha), a po 3 dnech neúspěšných pokusů; o nových zprávách ve stavu `E` jde správci jedno souhrnné
hlášení.

**Souběh.** `sendAllEmail` si na dobu běhu bere zámek fronty vázaný na databázové spojení
(`$DBI->sessionLock('db1', 'mailqueue', 0)`): když frontu právě odesílá jiný proces (cron spuštěný
dvakrát, více replik), vrátí hned 0 a nic neodešle — zpráva tak neodejde dvakrát. S ovladačem, který
zámek neumí, běží bez zámku jako dřív. Přílohy se před odesláním rozbalují do soukromého dočasného
adresáře (práva 0700) mimo adresáře, které web servíruje.

Tělo `text` se posílá tak, jak je, hned za hlavičky zprávy — musí začínat MIME hlavičkou
`Content-Type` a prázdným řádkem. Pro HTML e-mail vyrenderuj šablonu přes `$WEB->genTmpl`
a dej `Content-Type: text/html; charset=UTF-8`. Ve vývojovém stacku je SMTP server `mailpit`
(UI <http://127.0.0.1:8025>): v `web.conf` nastav `smtp_primary => { host => "mailpit", port => 1025 }`
a frontu odešli `?page=cron&func=mail&key=…` (viz [13 — Cookbook §9](13-cookbook.md)). Přímé odeslání bez fronty umí `Libs::Send`
([14 — API reference](14-api-reference.md)).

**Skutečný SMTP účet** (testovací i produkční): sekce `smtp_primary` zná `host`, `port`, `timeout`,
`ssl` (SMTPS, typicky 465), `starttls` (typicky 587), `authid`, `authpw`, `hello`, `debug` a od verze
3.0.0 `auth_require_tls` (`1` = přihlášení jen přes `ssl`/`starttls`, jinak se odeslání odmítne;
generátor zapisuje 1, výchozí hodnota enginu 0 jen varuje), `ssl_verify` (ověření certifikátu serveru,
výchozí 1) a `ssl_ca_file` ([03](03-struktura-webu.md#sekce-smtp_nazev)). Hodnoty
nepište do `web.conf`, přepište je proměnnými `PWE_CONF_smtp_primary_<klíč>` (názvy sekcí
s podtržítkem fungují od enginu 2.2.0) — v compose stacku je čte soubor `webapps/<web>/conf/local.env`
(není v gitu, viz [17 — Nasazení](17-nasazeni.md#vývojový-stack-docker-composeyml)):

```bash
PWE_CONF_smtp_primary_host=smtp.gmail.com     # Seznam: smtp.seznam.cz, port 465, ssl=1, starttls=0
PWE_CONF_smtp_primary_port=587
PWE_CONF_smtp_primary_starttls=1
PWE_CONF_smtp_primary_authid=ucet@gmail.com
PWE_CONF_smtp_primary_authpw=heslo-aplikace   # Gmail: „heslo aplikace“, ne heslo k účtu
PWE_CONF_web_email_from=ucet@gmail.com        # odesílatel = adresa účtu, jinak server zprávu odmítne/přepíše
```

Nastavení ověří `make smtp-test WEB=<web> ARGS='--to vas@email.cz'` ([16 — Nástroje](16-nastroje.md#pwetoolssmtp-testpl--testovací-e-mail)).

## Kdy vytvořit službu

| Situace | Řešení |
| --- | --- |
| logika nad jednou tabulkou (CRUD, stavy) | služba `Services/<Entita>s` nad entitou (`Tasks` nad `Task`) |
| proces přes více tabulek (objednávka, platba) | služba s metodou, která vše udělá v jedné transakci na jedné entitě po druhé, nebo přes `$DBI` na poolu 0 s jedním `commit` |
| data pro každý request (přihlášený uživatel, košík) | služba s `newRequest`/`flush`, data v session/opts |
| opakovaná úloha (cron) | stránka s akcemi volaná z CLI, logika ve službě ([13 — Cookbook](13-cookbook.md#9-volání-stránky-z-příkazové-řádky-cron)) |
| validace závislá na DB | metoda služby použitá v `rules` |

Kostru služby vytvoří `make module TYPE=service WEB=<web> NAME=Tasks ARGS='--services Session'`
(šablona `PWE/tools/templates/service.tmpl`), nebo ji založ ručně podle [kontraktu](#kontrakt) výše.
