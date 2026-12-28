# 08 — Služby (Services)

Služba je singleton s business logikou: modul `Services/<X>/<X>.pm`, který engine vytvoří
jednou při startu a injektuje do stránek, vzhledů i jiných služeb metodou `Service_<X>`.
Do služby patří vše, co nepatří do controlleru: práce s entitami a transakcemi, výpočty,
komunikace s okolím, validační metody, přihlášení. Stránky pak zůstávají tenké.

Úplná vlastní služba se stránkou, která ji používá, a ověřenými requesty:
[Ukázky 09 — Služby](ukazky/09-sluzby.md).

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
pro službu `Session`, `MailQueue` pro `Email` s frontou v databázi — `email.storage => "db"`; `DBTable`,
`Throttle`, `Cache`, `Http`, `Images`, `Sitemap` a `UserAccount` entitu nemají).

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

Běh z příkazové řádky (`pwe.fcgi --cli`, úloha cronu) session **neukládá**: `newSession()` do databáze
nesáhne a vrátí data, která platí jen do konce requestu, `flush()` je zahodí. Úloha spouštěná každou
minutu tak v tabulce `session` nenechává řádky. Kód to pozná z `$USER->isSessionless()`.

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

Služba vyrenderuje e-mail ze šablony, zařadí ho do fronty a frontu dávkově odesílá přes SMTP servery
z `pwe.smtp_servers`. Fronta je buď tabulka `mailqueue` v databázi (entita `MailQueue`), nebo adresář se
soubory — web bez databáze tak posílá e-maily stejným API jako web s databází. Službu zapíná `'Email'`
v `pwe.core_services`; nemá žádný hook requestu a na úložiště sáhne až při prvním volání.

| Metoda | Účel |
| --- | --- |
| `sendTemplate(to => …, template => …, subject => …, %volitelne)` | vyrenderuje e-mail ze šablony v zadaném jazyce a zařadí ho do fronty; vrací 1 / `undef`, nikdy neskončí výjimkou |
| `addEmailToQueue(to => …, from => …, subject => …, text => "Content-Type: text/plain; charset=UTF-8\n\nTEXT", %volitelne)` | zařadí hotovou zprávu; volitelně `textalt`, `cc`, `bcc`, `replyto`, `returnpath`, `errorto`, `attachments => [cesty]`, `started => 'YYYY-MM-DD HH:MM:SS'`; více adres v jednom poli odděl čárkou; předmět je vždy jeden řádek (znaky nového řádku z hodnoty se do hlaviček nedostanou); vrací 1 / `undef` |
| `sendAllEmail(%opt)` | odešle zprávy, jejichž čas `started` nastal (`limit => N` = nejvýš N zpráv v jednom běhu); vrací počet odeslaných. Volat periodicky z akce `cli` ([13 — Cookbook §9](13-cookbook.md)) |
| `updateSendResult($id, 'Y'\|'N'\|'E')` | ruční změna stavu zprávy; `$id` je `mid` řádku tabulky, u fronty v souborech id zprávy z hlášení správci |

#### E-mail ze šablony

```perl
sub Service_Email { my ($self, $input) = @_; $EMAIL = $input; }

my $ok = $EMAIL->sendTemplate(
    to           => $order->{'email'},
    template     => "Pages/objednavka/email_confirm.html",
    subject      => 'objednavka.email_subject',            # text rb.objednavka.email_subject
    subject_vars => { cislo => $order->{'number'} },       # místo %{cislo} v textu předmětu
    vars         => { order => $order },
    lang         => $order->{'lang'},
);
```

```
[%# Pages/objednavka/email_confirm.html %]
[% PROCESS templates/resource_bundle.tmpl %]
<p>[% rb.objednavka.email_hello | html %], [% order.name | html %]</p>
<table>
  <tr><td>[% rb.objednavka.email_total | html %]</td><td>[% order.total | number(2) %]</td></tr>
</table>
<p><a href="[% order.url | html %]">[% rb.objednavka.email_link | html %]</a></p>
```

| Volba | Význam |
| --- | --- |
| `to` | příjemci: adresa, seznam oddělený čárkou, nebo odkaz na pole adres (povinná) |
| `template` | šablona těla v HTML: cesta od kořene webu nebo enginu s příponou `.html` nebo `.tmpl` (povinná) |
| `subject` | předmět jako klíč textu v resource bundlu (`'objednavka.email_subject'` = `rb.objednavka.email_subject`) |
| `subject_text` | předmět zadaný přímo textem; zadává se právě jedna z voleb `subject` a `subject_text` |
| `subject_vars` | hodnoty míst `%{název}` v textu předmětu |
| `vars` | proměnné šablony (odkaz na hash) |
| `lang` | jazyk e-mailu; výchozí je jazyk requestu. Jazyk, který není v `http.languages`, nahradí výchozí jazyk webu (`[W]` v logu) |
| `page` | stránka, jejíž texty e-mail dostane. Bez volby je to stránka `X` pro šablonu z `Pages/X/`, jinak stránka requestu |
| `template_text` | šablona textové části. Bez volby soubor se stejným názvem a příponou `.txt.tmpl` (`email_confirm.html` → `email_confirm.txt.tmpl`); když neexistuje, text se odvodí z HTML |
| `from` | odesílatel; výchozí `email.from`, pak `web.email_from`, `web.company_email`, `web.email_admin` |
| `replyto` | adresa pro odpověď; výchozí `email.replyto` |
| `cc`, `bcc`, `returnpath`, `errorto`, `attachments`, `started` | jako u `addEmailToQueue` |

Neznámá volba, chybějící šablona, chybějící text předmětu nebo neplatná adresa e-mail nezařadí: metoda
vrátí `undef` a důvod je v logu (`[E] Email: sendTemplate: …`).

- **Jazyk.** Šablona i předmět se vyhodnotí s texty jazyka `lang` (s návratem k výchozímu jazyku webu
  u textu, který v něm chybí); řídí se jím i `use_language`, `lang_code`, filtry `number`, `money`
  a `date` a `pwe.rb`. Jazyk requestu se přepíná jen po dobu renderu — po návratu z metody je stejný
  jako před ní (i po chybě šablony) a do session ani do `opts` se nezapisuje.
- **Texty.** Šablona si texty načte obvyklým řádkem `[% PROCESS templates/resource_bundle.tmpl %]`.
  Dostane texty stránky, které patří (`Pages/objednavka/…` → stránka `objednavka` včetně textů jejích
  služeb a vzhledu) — i když e-mail zakládá jiná stránka, administrace nebo úloha z příkazové řádky.
- **Předmět** je vždy jeden řádek: znaky konce řádku se nahradí mezerou a ostatní řídicí znaky se
  odstraní, ať přišly z textu, nebo z hodnot `subject_vars`. Znaky mimo ASCII se kódují podle RFC 2047.
- **Adresy.** Každá adresa je `adresa` nebo `Jméno <adresa>` (jméno s čárkou v uvozovkách). Hodnota
  s řídicím znakem (CR, LF), s více dvojicemi `<>` nebo s neplatnou adresou e-mail nezařadí — hodnota
  z formuláře tak do zprávy nepřidá příjemce ani hlavičku. `to`, `cc` a `bcc` jsou seznamy; `from`,
  `replyto`, `returnpath` a `errorto` právě jedna adresa.
- **Tělo** je `multipart/alternative`: textová část pro klienty bez HTML a HTML ze šablony, obě v UTF-8
  a v kódování quoted-printable. Odvozený text zachová odstavce, řádky tabulek a položky seznamů, odkaz
  zapíše jako `text (adresa)` a vynechá `head`, `style` a `script`; mezery uvnitř `<pre>` nezachovává —
  kde na podobě textu záleží, napiš vlastní `*.txt.tmpl`.
- **Proměnné šablony.** Šablona e-mailu dostává stejné automatické proměnné jako šablona stránky
  ([06](06-sablony-a-i18n.md)), jen token proti CSRF a id session ne (`csrf_token` a `cookie_id` jsou
  prázdné). Proměnná `parameters` nese parametry requestu, který e-mail založil (i heslo z formuláře) —
  do e-mailu je nevypisuj, ověřené hodnoty předej ve `vars`. Hodnoty escapuj stejně jako na stránce
  (`| html`, v adrese `| uri`).
- **Log.** Zapisuje se název šablony a adresy odesílatele a příjemce, nikdy tělo ani proměnné šablony.

`addEmailToQueue` zůstává pro zprávu, kterou si kód sestaví sám: tělo `text` se posílá tak, jak je, hned
za hlavičky zprávy — musí začínat MIME hlavičkou `Content-Type` a prázdným řádkem a jeho hlavičky nesmí
obsahovat hodnoty od uživatele.

#### Úložiště fronty

Určuje ho sekce `email` v `conf/web.conf`:

| Klíč | Výchozí enginu | Generátor | Význam |
| --- | --- | --- | --- |
| `storage` | `db` u webu s databází `db1`, jinak `file` | `db` u webu s databází, jinak `file` | kde fronta leží |
| `dir` | `sessions/mailqueue/` | totéž | `file`: adresář fronty (relativně k webu, nebo absolutní cesta) |
| `max_bytes` | `10485760` | totéž | `file`: největší zpráva včetně příloh v bajtech |
| `max_files` | `10000` | totéž | `file`: nejvyšší počet čekajících zpráv |
| `claim_timeout` | `900` | totéž | `file`: po kolika sekundách se zpráva, kterou odesílatel nedokončil, vrátí do fronty |
| `failed_days` | `30` | totéž | `file`: kolik dní zůstávají vyřazené zprávy v `<dir>/failed/` (`0` = nemazat) |
| `soft_bounce` | `0` | totéž | `1` = trvalé odmítnutí serverem (odpověď 5xx) se bere jako dočasná chyba a zpráva se zkouší dál |
| `from` | — | `""` | odesílatel pro `sendTemplate` (prázdná hodnota = `web.email_from`, `web.company_email`, `web.email_admin`) |
| `replyto` | — | `""` | adresa pro odpověď pro `sendTemplate` (prázdná hodnota = žádná) |

Neznámá hodnota `storage` je v logu jako chyba a služba se rozhodne podle toho, jestli web má databázi.

- **`db`** — tabulka `mailqueue` (SQL v POD `PWE/Entities/MailQueue/MailQueue.pm`), entita `MailQueue`
  v `pwe.core_entities`. Fronta je **společná pro všechny kontejnery** webu. Stavy zprávy (`sendstatus`):
  `N` = čeká, `Y` = odesláno, `E` = vyřazená. `sendAllEmail` si na dobu běhu bere zámek fronty vázaný na
  databázové spojení (`$DBI->sessionLock('db1', 'mailqueue', 0)`): když frontu právě odesílá jiný proces
  (cron spuštěný dvakrát, více replik), vrátí hned 0 a nic neodešle — zpráva tak neodejde dvakrát.
  S ovladačem, který zámek neumí, běží bez zámku. Zprávy se berou v pořadí času posledního pokusu
  (sloupec `updated`, u nové zprávy `started`): zpráva, kterou se odeslat nepodařilo, jde až za zprávy,
  které čekají déle, takže s volbou `limit` nezdrží ostatní. Bez entity `MailQueue` se zpráva nezařadí
  (`[E]` v logu, metoda vrací `undef`).
- **`file`** — jeden soubor na zprávu v adresáři `dir`. Podadresáře `tmp/` (rozepsané zprávy), `new/`
  (čekající), `work/` (právě odesílané) a `failed/` (vyřazené) mají práva 0700, soubory 0600. Zpráva se
  zapíše do `tmp/`, uloží na disk a přejmenuje do `new/` — čtenář nikdy nevidí rozepsaný soubor. Název
  souboru určuje služba (`<pořadí>-<čas started>-<počet pokusů>-<náhodné id>.msg`), žádná hodnota od
  uživatele se do něj nedostane.

**Odesílání fronty v souborech.** `sendAllEmail` prochází `new/` od nejstarší zprávy a každou si před
odesláním **přivlastní přejmenováním** do `work/`. Přejmenování je atomické, takže ze souběžných procesů —
i z více kontejnerů nad společným adresářem — zprávu získá právě jeden; běhy se navzájem neblokují.
Odeslaná zpráva se smaže. Zpráva, kterou se odeslat nepodařilo, se vrátí do `new/` s vyšším počtem pokusů
a zařadí se **za** zprávy, které čekají déle: zkouší se při každém běhu, ale s volbou `limit` nezdrží
ostatní. Zprávu, kterou odesílatel nedokončil (proces skončil uprostřed odesílání), vrátí do fronty první
běh po uplynutí `claim_timeout`. Když není dostupný žádný SMTP server, zprávy se nepřivlastňují a čekají.

Doručení je **nejméně jednou**: skončí-li odesílatel až poté, co server zprávu přijal, nebo trvá-li
odeslání jedné zprávy déle než `claim_timeout`, odejde zpráva podruhé. Kontejnery, které adresář sdílejí,
musí mít shodné hodiny (rozdíl výrazně menší než `claim_timeout`).

**Vyřazení zprávy** platí pro obě úložiště stejně: zpráva, kterou odeslat nejde nikdy (neplatná adresa,
chybí odesílatel nebo příjemce, poškozená příloha), se vyřadí **hned**, ostatní po 3 dnech neúspěšných
pokusů od času `started`. Hned se vyřadí i zpráva, kterou **server odmítl natrvalo** — odpovědí 5xx na
odesílatele, příjemce nebo obsah (neznámý adresát, zpráva je příliš velká). Je-li v `pwe.smtp_servers`
víc serverů, musí ji takto odmítnout každý z nich; server, který je nedostupný nebo odpoví dočasnou
chybou (4xx), nechává zprávu ve frontě. Za trvalé odmítnutí se nepočítá odpověď, kterou opraví nastavení,
ne zpráva: server vyžaduje přihlášení nebo šifrování (kódy 530–539) a politika serveru (rozšířený kód
`5.7.x` — zakázané přeposílání, blokovaná adresa klienta, SPF); taková zpráva se zkouší dál. Zprávu
s víc příjemci server buď přijme pro všechny, nebo se neodešle nikomu. Při ladění nového SMTP serveru
nastav `email.soft_bounce => 1`: každé odmítnutí je pak dočasné a zprávy zůstávají ve frontě.

Vyřazená zpráva frontu neblokuje — další se odesílají dál. O nově vyřazených zprávách jde správci
(`web.email_admin`) jedno souhrnné hlášení s důvodem (odpověď serveru) a s postupem, jak je vrátit do
fronty: u databáze příkaz `UPDATE`, u souborů volání `$EMAIL->updateSendResult('<id>', 'N')`. Hlášení,
které samo nejde doručit, se jen zapíše do logu (`[E] Error report email … cannot be delivered`).
Vyřazené soubory leží v `<dir>/failed/` po dobu `failed_days`. Přílohy se před odesláním rozbalují do soukromého dočasného
adresáře (práva 0700) mimo adresáře, které web servíruje; když je rozbalit nejde kvůli prostředí (plný
disk, žádný dočasný adresář), zpráva zůstává ve frontě.

**Limity a výpadek úložiště.** Zpráva větší než `max_bytes` a zpráva nad `max_files` čekajících se
nezařadí. Stejně tak když adresář nejde založit, není do něj právo zápisu nebo je disk plný. Ve všech
případech je v logu `[E] Email: …` s důvodem, `sendTemplate` a `addEmailToQueue` vrátí `undef`
a `sendAllEmail` počet do té doby odeslaných — kvůli úložišti v souborech žádná metoda neskončí výjimkou.
Návratovou hodnotu proto kontroluj a návštěvníkovi při `undef` řekni, že se zprávu nepodařilo odeslat.
`max_files` je při souběžném zařazování z více procesů přibližný (o několik zpráv ho lze překročit).

**Adresář fronty.** Výchozí `sessions/mailqueue/` leží v adresáři, který web nezveřejňuje a do kterého smí
zapisovat i proces image webu (uid 10001); ve vývojovém stacku je `sessions/` pojmenovaný svazek, takže
fronta přežije restart kontejneru. `ramdisk/` se nehodí (bývá to `tmpfs`, čekající zprávy by restart
smazal), `uploadfile/` web servíruje a `log/` patří jednomu kontejneru. Adresář uvnitř `pwe.assets_dir`,
`pwe.assets_browse_dir` nebo `pwe.upload_dir` a cestu s `..` služba odmítne (`[E]` v logu, zpráva se
nezařadí). Pro nasazení z toho plyne:

- kontejner s kořenovým souborovým systémem jen pro čtení a `tmpfs` přes `sessions/` drží frontu
  v paměti — připoj místo něj svazek, nebo nastav `email.dir` (`PWE_CONF_email_dir`) na připojený svazek;
- úloha, která frontu odesílá, musí vidět **stejný adresář** jako procesy, které do ní zařazují. V jednom
  kontejneru (`docker exec … perl /PWE/PWE/pwe.fcgi --cli page=cron func=minute`) to platí vždy; více
  kontejnerů nebo `CronJob` v Kubernetes potřebují společný svazek (`ReadWriteMany`). Kde takový svazek
  není, použij `storage => "db"`.

Čas `started` u fronty v souborech se čte v časovém pásmu procesu (image běží v UTC).

**Vývoj a SMTP účet.** Ve vývojovém stacku je SMTP server `mailpit` (UI <http://127.0.0.1:8025>).
Nastavení pro něj patří do místního souboru `webapps/<web>/conf/local.env` (není v gitu), ne do
`conf/web.conf` — ten popisuje provoz:

```bash
PWE_CONF_pwe_smtp_servers=smtp_primary
PWE_CONF_smtp_primary_host=mailpit
PWE_CONF_smtp_primary_port=1025
```

Soubor čte vývojový stack při vytvoření kontejneru (po změně spusť znovu `make run WEB=<web>` — compose
kontejner založí znovu; `make restart` proměnné prostředí nenačte) i `make cgi`. Frontu odešli
`make cgi WEB=<web> Q='page=cron&func=minute' ARGS=--cli` — stack téhož webu musí běžet, jinak kontejner
nástroje server `mailpit` nenajde a zprávy zůstanou ve frontě — nebo přímo v kontejneru stacku
`PWE/tools/run-webapp.sh <web> <profil> exec fcgi perl /PWE/PWE/pwe.fcgi --cli page=cron func=minute`
(viz [13 — Cookbook §9](13-cookbook.md#9-volání-stránky-z-příkazové-řádky-cron)).
Přímé odeslání bez fronty umí `Libs::Send` ([14 — API reference](14-api-reference.md)).

**Skutečný SMTP účet** (testovací i produkční): sekce `smtp_primary` zná `host`, `port`, `timeout`,
`ssl` (SMTPS, typicky 465), `starttls` (typicky 587), `authid`, `authpw`, `hello`, `debug`,
`auth_require_tls` (`1` = přihlášení jen přes `ssl`/`starttls`, jinak se odeslání odmítne;
generátor zapisuje 1, výchozí hodnota enginu 0 jen varuje), `ssl_verify` (ověření certifikátu serveru,
výchozí 1) a `ssl_ca_file` ([03](03-struktura-webu.md#sekce-smtp_nazev)). Hodnoty
nepište do `web.conf`, přepište je proměnnými `PWE_CONF_smtp_primary_<klíč>` — v compose stacku je čte
soubor `webapps/<web>/conf/local.env` (není v gitu, viz
[17 — Nasazení](17-nasazeni.md#vývojový-stack-docker-composeyml)):

```bash
PWE_CONF_smtp_primary_host=smtp.gmail.com     # Seznam: smtp.seznam.cz, port 465, ssl=1, starttls=0
PWE_CONF_smtp_primary_port=587
PWE_CONF_smtp_primary_starttls=1
PWE_CONF_smtp_primary_authid=ucet@gmail.com
PWE_CONF_smtp_primary_authpw=heslo-aplikace   # Gmail: „heslo aplikace“, ne heslo k účtu
PWE_CONF_web_email_from=ucet@gmail.com        # odesílatel = adresa účtu, jinak server zprávu odmítne/přepíše
```

Nastavení ověří `make smtp-test WEB=<web> ARGS='--to vas@email.cz'` ([16 — Nástroje](16-nastroje.md#pwetoolssmtp-testpl--testovací-e-mail)).

### `Throttle` — limit počtu pokusů

Počítá pokusy za časové okno pro dvojici **přihrádka** (co se hlídá, např. `login`) a **klíč** (koho se
to týká — IP adresa, hodnota parametru, session, uživatel). `limit => 5, window => 900` znamená nejvýš
5 pokusů za 15 minut; okno začíná prvním pokusem a po jeho uplynutí se počítá znovu od nuly (kolem
hranice dvou oken proto může krátce projít až dvojnásobek limitu). Službu zapíná `'Throttle'`
v `pwe.core_services` (generátor ji zapisuje); dokud ji nikdo nevolá, nestojí nic.

**Atribut stránky** stačí tam, kde se má počítat každé volání akce (kontaktní formulář, odeslání
e-mailu, drahý výpočet) — engine nad limitem vrátí 429 a akci nezavolá
([04 — Stránky](04-stranky.md#throttle--limit-počtu-volání)):

```perl
$self->{'throttle'}->{'send'} = { limit => 5, window => 600 };
```

**Volání z kódu** je pro případy, kdy se počítá jen něco — typicky neúspěšná přihlášení:

```perl
sub Service_Throttle { my ($self, $input) = @_; $THROTTLE = $input; }

sub login {
    my $self  = shift;
    my %limit = (limit => 5, window => 900);
    my $key   = $THROTTLE->key('ip', 'param:login');             # adresa + jméno

    # zamčená dvojice heslo vůbec neověřuje (žádný výpočet hashe)
    my $state = $THROTTLE->peek('login', $key, %limit);
    return $self->tooMany($state->{'retry_after'}) unless ($state->{'allowed'});

    if ($ACCOUNT->login(...)) { $THROTTLE->reset('login', $key); ... }
    else                      { $THROTTLE->hit('login', $key, %limit); ... }
}
```

| Metoda | Popis |
| --- | --- |
| `hit($prihradka, $klic, limit => $n, window => $s)` | započítá pokus a vrátí stav |
| `peek($prihradka, $klic, limit => $n, window => $s)` | stav bez započítání; `allowed` říká, jestli by další pokus prošel |
| `reset($prihradka, $klic)` | smaže počítadlo klíče (po úspěšném přihlášení); vrací 1, při chybě úložiště 0 |
| `key(@podle)` | klíč z aktuálního requestu: `'ip'` (IPv6 po prefixu /64), `'sid'`, `'uid'`, `'param:<název>'` (bez okrajových mezer, malými písmeny); víc argumentů = jeden klíč pro kombinaci. Klíčem může být i libovolný vlastní řetězec |

Stav je hash: `allowed` (1/0), `count` (pokusů v okně), `remaining` (kolik zbývá), `retry_after` (sekund
do konce okna, když pokus neprošel, jinak 0), `reset_in` (sekund do konce okna), `limit`, `window`
a při výpadku úložiště `error => 1`. Odmítnuté pokusy se počítají dál, okno ale neprodlužují. Neplatný
limit nebo okno končí výjimkou — je to chyba v kódu, ne vstup návštěvníka.

**Úložiště** určuje sekce `throttle` v `conf/web.conf`:

| Klíč | Výchozí enginu | Generátor | Význam |
| --- | --- | --- | --- |
| `storage` | `file` | `db` u webu s databází, jinak `file` | kde počítadlo leží |
| `dir` | `ramdisk/throttle/` | totéž | `file`: adresář souborů (relativně k webu, nebo absolutní cesta) |
| `max_keys` | `100000` | totéž | `file`: nejvyšší počet současně sledovaných klíčů; nad něj se zahodí ty s nejbližším koncem okna (`[W]` v logu) |
| `dbid` | `db1` | totéž | `db`: databáze s tabulkou `throttle` |
| `cleanup_every` | `100` | totéž | `db`: vypršelé řádky smazat při každém N-tém započítaném pokusu procesu (0 = nikdy) |
| `fail_open` | `1` | totéž | výpadek úložiště: `1` = pokus projde (dostupnost webu má přednost), `0` = pokus se odmítne (atribut stránky odpoví 503) |

- **`file`** — 256 souborů `<první dva znaky otisku>.thr` se zámkem, společných pro všechny procesy enginu
  **jednoho kontejneru**. Běží-li web ve více kontejnerech (Kubernetes s více pody), má každý vlastní
  počítadlo a skutečný limit je násobkem jejich počtu. Web bez databáze v takovém nasazení omez raději
  na vstupu clusteru (ingress, nginx `limit_req`).
- **`db`** — tabulka `throttle`, **společná pro všechny kontejnery**. Pokus je jeden příkaz
  `INSERT … ON DUPLICATE KEY UPDATE` (MariaDB, MySQL) / `ON CONFLICT DO UPDATE` (PostgreSQL), takže se
  souběžné procesy nepředběhnou. `hit` a `reset` zápis hned potvrzují (`commit`) na sdíleném spojení
  databáze — volej je proto **před** vlastními zápisy přes `$DBI->insert/update/delete`, nebo až po jejich
  `commit`. Po nepotvrzeném zápisu skončí výjimkou, aby cizí zápis nepotvrdily (atribut stránky se
  vyhodnocuje před akcí, tam nic nepotvrzeného není; zápisy přes entity mají vlastní spojení a nevadí).

Tabulku zakládá krok migrace z generátoru. Stávající web si ho do `conf/<driver>.dbversion` doplní
s dalším volným číslem:

```sql
-- MariaDB, MySQL
CREATE TABLE `throttle` (
  `keyhash` char(64) NOT NULL,
  `bucket` varchar(64) NOT NULL,
  `window_start` bigint NOT NULL,
  `expire` bigint NOT NULL,
  `hits` int NOT NULL DEFAULT 0,
  PRIMARY KEY (`keyhash`),
  KEY `throttle_expire` (`expire`)
) ENGINE=InnoDB DEFAULT CHARSET=ascii COLLATE=ascii_bin;

-- PostgreSQL (dva kroky)
CREATE TABLE throttle (
    keyhash      CHAR(64)     NOT NULL PRIMARY KEY,
    bucket       VARCHAR(64)  NOT NULL,
    window_start BIGINT       NOT NULL,
    expire       BIGINT       NOT NULL,
    hits         INTEGER      NOT NULL DEFAULT 0
);
CREATE INDEX throttle_expire ON throttle (expire);
```

V úložišti je jen otisk SHA-256 přihrádky a klíče (ve sloupci `bucket` zkrácený název přihrádky pro
orientaci) — IP adresa ani e-mail se neukládají. Výpadek úložiště (plný disk, chybějící tabulka,
databáze dole) je v logu jako `[E] Throttle: …`, nejvýš jednou za minutu.

**IP adresa** je `REMOTE_ADDR`. Za proxy nebo load balancerem ji musí webserver nastavit na adresu
klienta (nginx `set_real_ip_from` + `real_ip_header`), jinak mají všichni návštěvníci adresu proxy
a limit platí pro celý web dohromady.

`make check` hlásí stránku s atributem `throttle` bez služby (FAIL), `storage => "db"` ve webu bez
databáze (FAIL) a soubor `conf/<driver>.dbversion` bez tabulky `throttle` (WARN). Úplná stránka
s atributem i se službou je v [Ukázkách 10 — Hesla a limit pokusů](ukazky/10-hesla-a-limit-pokusu.md),
počítadlo v databázi používá přihlášení v [tutoriálu](12-tutorial-ukolnicek.md).

### `Cache` — sdílená cache dat

Drží výsledek drahé operace — dotaz do databáze, sestavené menu, odpověď cizího API — pod klíčem po
omezenou dobu. Hodnotu, kterou uložil jeden proces enginu, vidí i ostatní procesy **téhož kontejneru**.
Službu zapíná `'Cache'` v `pwe.core_services`; nemá žádný hook requestu a na disk sáhne až při prvním
volání, takže dokud ji nikdo nevolá, nestojí nic.

Hodí se pro data, která jsou pro všechny návštěvníky stejná (nebo se dají celá vyjádřit klíčem), mění
se zřídka a jejich sestavení něco stojí. Nehodí se pro to, co musí platit okamžitě ve všech kontejnerech
(stav objednávky, oprávnění), ani jako úložiště — položka může kdykoli zmizet a kód ji musí umět
spočítat znovu.

```perl
sub Service_Cache { my ($self, $input) = @_; $CACHE = $input; }

sub getMenu {
    my ($self, $lang) = @_;
    return $CACHE->fetch("menu:$lang", 300, sub { return $self->loadMenu($lang); });   # 5 minut
}

sub saveItem {
    my ($self, %item) = @_;
    ...                              # zápis do databáze, commit
    $CACHE->clear("menu:");          # až po commit: všechny klíče začínající „menu:“
    return 1;
}
```

| Metoda | Popis |
| --- | --- |
| `fetch($klic, $ttl, sub { … })` | vrátí hodnotu z cache; když v ní není, zavolá funkci (ve skalárním kontextu), výsledek uloží na `$ttl` sekund a vrátí ho. Vrátí-li funkce `undef`, nic se neuloží a `fetch` vrací `undef`. Výjimka z funkce projde k volajícímu a nic se neuloží |
| `set($klic, $hodnota, $ttl)` | uloží hodnotu; vrací 1 = uloženo, 0 = neuloženo (neplatný klíč, hodnota, kterou uložit nejde, hodnota nad `cache.max_bytes`, plné úložiště). `set($klic, undef)` klíč smaže a vrací 0 |
| `get($klic)` | kopie hodnoty, nebo `undef` — klíč v cache není, vypršel, nebo je neplatný |
| `delete($klic)` | smaže klíč; vrací 1, pro neplatný klíč 0 |
| `clear($prefix)` | smaže všechny klíče, které začínají na `$prefix`; bez prefixu (`undef`, `''`) smaže vše. Vrací počet smazaných položek |

- **Klíč** je řetězec 1–512 bajtů a smí obsahovat cokoli, i hodnotu z requestu — název souboru se z něj
  neodvozuje (je to otisk SHA-256 klíče). Začátek před první dvojtečkou (`menu:`) slouží k hromadnému
  mazání a je to jediná část klíče, která se píše do logu. Neplatný klíč (`undef`, prázdný, odkaz, delší
  než 512 bajtů) = `set` vrací 0, `get` vrací `undef` a v logu je `[W] Cache: neplatny klic …`.
  Varování služby se píší nejvýš jednou za minutu na druh (klíč, hodnota, velikost, `ttl`) a proces.
- **Hodnota** je skalár, pole nebo hash, i vnořené. Hodnota, která obsahuje odkaz na funkci, glob, objekt
  (i `qr//`), odkaz na skalár, svázanou proměnnou (`tie`) nebo cyklus, se **neuloží**: `set` vrací 0
  a log dostane `[W] Cache: hodnota klice 'menu' se neulozila - obsahuje … ; volano z <balíček>:<řádek>`
  (hodnota se do logu nepíše). `undef` uložit nejde — znamená „v cache není“; `0` a `''` hodnoty jsou.
- **Kopie.** `get` a `fetch` vracejí pokaždé novou kopii a `set` si ukládá vlastní — změna vrácené ani
  původní struktury hodnotu v cache nezmění. Každé čtení proto hodnotu znovu sestaví
  (`Storable::thaw`): u malé hodnoty jednotky mikrosekund, u pole s tisícem řádků asi 0,2 ms. Velkou
  strukturu čtenou v jednom requestu vícekrát si drž v proměnné.
- **Platnost** (`$ttl`) je v sekundách; bez ní (`undef`, `0`) platí `cache.ttl`, nejvýš 30 dní.
- **Neúspěšný `set`** smaže i předchozí hodnotu klíče — cache nikdy nevrátí nic staršího než poslední
  `set`.
- **Souběh.** Funkci ve `fetch` nechrání žádný zámek: když hodnota chybí, mohou ji současně počítat dva
  procesy (platí poslední zápis). Hodnota spočítaná těsně před `delete` nebo `clear` z jiného procesu se
  může uložit až po něm a zůstat do vypršení — invalidaci proto volej **až po `commit`** změny a `ttl`
  ber jako pojistku.

Sekce `cache` v `conf/web.conf` (bez ní platí výchozí hodnoty):

| Klíč | Výchozí | Význam |
| --- | --- | --- |
| `storage` | `file` | `file` = soubory v `dir` a paměť procesu, `memory` = jen paměť procesu |
| `dir` | `ramdisk/cache/` | `file`: adresář souborů cache (relativně k webu, nebo absolutní cesta) |
| `ttl` | `300` | výchozí platnost položky v sekundách (nejvýš 2592000 = 30 dní) |
| `max_bytes` | `1048576` | největší serializovaná hodnota v bajtech; větší se neuloží (`[W]` v logu) |
| `max_items` | `1000` | nejvyšší počet položek v paměti jednoho procesu; nad limit se zahodí nejdéle nepoužité |
| `max_files` | `10000` | `file`: nejvyšší počet souborů; v plném úložišti se smažou vypršelé, a když místo není, nové klíče se neukládají (`[W]` jednou za proces). Počet je odhad procesu, krátce ho jde překročit |
| `cleanup_every` | `200` | každé N-té uložení procesu smaže vypršelé položky (`0` = nikdy — vypršelá položka pak zmizí až při čtení) |

- **`file`** — každý klíč je soubor `<dir>/<první dva znaky otisku>/<otisk>.cache` (práva 0600, adresáře
  0700). Zapisuje se do dočasného souboru a přejmenuje, takže čtenář nikdy nevidí rozepsaný soubor.
  Každý proces si navíc drží v paměti to, co už přečetl. **Platí soubor:** každé čtení ověří (`stat`),
  že se soubor od načtení nezměnil — jinak ho přečte znovu, a když chybí, klíč v cache není. Hodnotu,
  kterou jiný proces přepsal nebo smazal, tak paměť nevrátí. Souboru změněnému před méně než dvěma
  sekundami se podle `stat` nevěří a čte se pokaždé.
- **`memory`** — jen paměť procesu: každý proces enginu má vlastní cache a `delete` i `clear` platí jen
  v něm; do ostatních procesů se změna dostane až vypršením. Pro data, která se za běhu nemění, nebo
  kde krátký nesoulad mezi procesy nevadí.

**Více kontejnerů.** Cache je společná jen procesům jednoho kontejneru. Běží-li web ve více kontejnerech
(Kubernetes s více pody), má každý vlastní a `delete` ani `clear` se do ostatních nedostane — stará
hodnota v nich žije do vypršení. `ttl` proto vol podle toho, jak dlouho smí být stará data vidět.
Adresář cache nesdílej mezi kontejnery síťovým svazkem: kontrola `stat` na něm nemusí změnu vidět hned.

**Paměť a disk.** Proces drží v paměti nejvýš `max_items` položek, každou nejvýš `max_bytes`; na disku
(u `ramdisk/` v paměti kontejneru) je nejvýš `max_files` souborů. Kdo ukládá velké hodnoty, ať limity
sníží. `clear` s prefixem prochází všechny soubory cache a čte jejich hlavičky — je to operace pro změnu
dat, ne pro každý request.

**Výpadek úložiště** (adresář nejde založit, plný disk): v logu je jedna chyba
`[E] Cache: … - cache pracuje jen v pameti procesu …` na výpadek a proces, žádná metoda kvůli úložišti
neskončí výjimkou. Nové položky drží jen paměť procesu, každou nejdéle minutu; pak se zápis zkusí
znovu a po úspěchu log dostane `[I] Cache: zapis do souboru opet funguje`. Po dobu výpadku se `set`,
`delete` ani `clear` nemusí dostat k ostatním procesům.

**Co do cache nepatří:**

- data jednoho uživatele pod klíčem společným pro všechny — klíč musí obsahovat vše, na čem hodnota
  závisí (jazyk, id uživatele, skupina, filtr); jinak jeden návštěvník uvidí data druhého;
- hesla, tokeny a jiná tajemství (hodnoty leží v souborech čitelných procesem webu);
- objekty a spojení (entita, DAO, výsledek `$DBI->select`) — ukládej data z nich načtená (hash, pole);
- HTML s tokenem proti CSRF nebo jinou hodnotou vázanou na session;
- klíč složený z neověřené hodnoty od návštěvníka: každá nová hodnota je nový soubor a cizí člověk tak
  cache zaplní až po `max_files` — klíč skládej z ověřených hodnot (existující id, jazyk
  z `http.languages`).

### `Http` — klient HTTP

Volá cizí služby přes HTTP a HTTPS — API, webhooky, platební brány. Službu zapíná `'Http'`
v `pwe.core_services`; nemá žádný hook requestu a objekt klienta zakládá až při prvním volání, takže
dokud ji nikdo nevolá, nestojí nic. Proti přímému `HTTP::Tiny` hlídá to, na co se v kódu webu zapomíná:
čas celého volání, velikost odpovědi, ověření certifikátu, cíl přesměrování a co se dostane do logu.
Síťová chyba ani odpověď s chybovým kódem nejsou výjimka — každé volání vrací hash výsledku.

```perl
my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $HTTP);

sub Service_Http { my ($self, $input) = @_; $HTTP = $input; }

sub detail {
    my $self = shift;

    my $r = $HTTP->get("https://api.example.com/v1/orders/" . $USER->getParam('id', 0, 0),    # id ověřené pravidlem is_sql_int
        bearer  => $CONF->getValue('api', 'token', ''),
        timeout => 5,
    );
    return 502 unless ($r->{'ok'});              # chyba už je v logu: [W] … Http: GET https://api.example.com/v1/orders/7 … error:…

    my $order = $r->{'data'};                    # dekódovaný JSON, řetězce v bajtech UTF-8
    ...
}
```

| Metoda | Popis |
| --- | --- |
| `get($url, %volby)` | požadavek `GET` |
| `post($url, %volby)` | požadavek `POST`; tělo určuje `form => { … }` (formulář), `content => $bajty` s `type`, nebo `data => $data` (JSON) |
| `postJson($url, $data, %volby)` | `POST` s tělem `$data` v JSON (`application/json`, `undef` = `null`); odpověď se čeká také v JSON |
| `request($metoda, $url, %volby)` | `GET`, `HEAD`, `POST`, `PUT`, `PATCH` nebo `DELETE` se stejnými volbami |
| `addressClass($ip)` | zařadí adresu IPv4 nebo IPv6: `public`, nebo `loopback`, `private`, `link_local`, `cgnat`, `unique_local`, `multicast`, `unspecified`, `reserved`; `invalid` = text není adresa |

**Výsledek** je vždy hash:

| Klíč | Hodnota |
| --- | --- |
| `ok` | 1 jen pro celou přečtenou odpověď 2xx (a platný JSON, když se čekal), jinak 0 |
| `status` | kód odpovědi; 0, když žádná odpověď nepřišla |
| `reason` | text za kódem odpovědi (`OK`, `Not Found`) |
| `headers` | hlavičky odpovědi, názvy malými písmeny; opakovaná hlavička (`set-cookie`) je pole hodnot |
| `content` | tělo odpovědi v bajtech |
| `data` | dekódovaný JSON, jinak `undef` |
| `url` | adresa, ze které odpověď přišla (po přesměrování poslední) |
| `error` | `undef`, nebo druh chyby z tabulky níže |

| `error` | Kdy |
| --- | --- |
| `timeout` | vypršel čas volání |
| `connect` | spojení se nenavázalo, jméno serveru nejde přeložit, nebo se spojení přerušilo dřív, než přišla celá platná odpověď |
| `tls` | certifikát serveru neprošel ověřením nebo selhalo navázání TLS |
| `too_large` | tělo odpovědi je větší než `max_size`; `content` je prázdný (žádná část odpovědi) |
| `bad_url` | adresa — i cíl přesměrování — není platná adresa `http`/`https` |
| `bad_header` | hodnota hlavičky, volby `type` nebo `bearer` obsahuje nepovolený znak (konec řádku, řídicí znak, znak mimo ASCII), nebo je `bearer` prázdný |
| `denied` | cíl není povolený: neveřejná adresa při `public_only`, přesměrování z `https` na `http`, přesměrování ze serveru s veřejnou adresou na jiný server s neveřejnou adresou (i bez `public_only`) |
| `redirects` | přesměrování je víc než `max_redirect`; `status`, `headers` a `url` jsou z posledního z nich |
| `json` | odpověď 2xx měla být JSON a není; `content` zůstává |
| `http` | odpověď s jiným kódem než 2xx; `status`, `headers` a `content` jsou vyplněné, `data` také, je-li tělo chyby JSON |

Výjimkou (`die "Http: …"`) končí jen **chyba v kódu**: neznámá volba (překlep ve `public_only` tak
ochranu potichu nevypne), nepodporovaná metoda, hodnota volby mimo rozsah, tělo u `GET` a `HEAD`, víc
voleb těla najednou, hlavička `Host`, `Content-Length`, `Transfer-Encoding` nebo `Connection` ve
`headers` a data, která nejdou převést na JSON (objekt, odkaz na funkci, vnoření nad 64 úrovní).

| Volba volání | Význam |
| --- | --- |
| `headers => { Název => hodnota }` | hlavičky požadavku; hodnota jen z tisknutelných znaků ASCII |
| `query => { název => hodnota }` | parametry připojené k adrese, zakódované jako `%XX`; hash (v abecedním pořadí) nebo pole dvojic (pořadí zůstává), hodnota smí být pole hodnot |
| `form => { název => hodnota }` | tělo `application/x-www-form-urlencoded`; stejný tvar jako `query` |
| `content => $bajty`, `type => 'typ/obsahu'` | tělo tak, jak je; bez `type` jde jako `application/octet-stream` |
| `data => $data` | tělo v JSON pro libovolnou metodu (`request('PUT', $url, data => …)`); odpověď se pak čeká také v JSON |
| `json => 1` \| `0` | odpověď dekódovat jako JSON vždy / nikdy; bez volby podle `Content-Type` odpovědi (`application/json`, `application/…+json`) |
| `basic => [$jmeno, $heslo]` | hlavička `Authorization: Basic …` |
| `bearer => $token` | hlavička `Authorization: Bearer …` |
| `timeout`, `max_size`, `max_redirect`, `public_only` | hodnota z konfigurace jen pro toto volání |
| `log_path => 0` | do logu jen server, cesta ne — pro adresy s tajným klíčem v cestě (webhook) |

Sekce `http_client` v `conf/web.conf` (bez ní platí výchozí hodnoty):

| Klíč | Výchozí | Význam |
| --- | --- | --- |
| `timeout` | `10` | nejdelší doba celého volání v sekundách včetně přesměrování (0.001–3600) |
| `max_size` | `5242880` | největší tělo odpovědi v bajtech; hlídá se už při čtení, větší odpověď se nedočte |
| `max_redirect` | `5` | nejvyšší počet přesměrování jednoho volání (`0` = nesledovat, nejvýš 20) |
| `agent` | `"PWE"` | hlavička `User-Agent` |
| `public_only` | `0` | `1` = všechna volání jen na veřejné adresy; jedno volání to mění volbou `public_only` |
| `verify_ssl` | `1` | ověřování certifikátu serveru. Vypnout jde **jen tady** (`0`, `false`, `off`, `no`), nikdy volbou volání; log na to při prvním volání procesu upozorní (`[W]`) |
| `ssl_ca_file` | `""` | soubor s vlastní certifikační autoritou serveru (relativně k adresáři webu, nebo absolutní cesta); `""` = systémové autority |

Neplatná číselná hodnota v konfiguraci se jednou za proces zapíše do logu (`[E] Http: neplatna hodnota
http_client.timeout …`) a platí výchozí. Proměnná `PWE_CONF_http_client_<klic>` přepíše jen klíč, který
v `conf/web.conf` existuje — sekci proto zapisuje generátor celou.

- **Řetězce jsou bajty UTF-8**, stejně jako v celém enginu. Tělo, pole formuláře, `query` i data pro
  JSON se posílají tak, jak jsou; data z odpovědi mají řetězce i klíče v bajtech UTF-8 a jdou rovnou do
  šablony nebo do databáze.
- **JSON.** Z odpovědi je `true`/`false` číslo 1/0 a `null` je `undef`; vnoření nejvýš 64 úrovní.
  Do požadavku jde `\1`/`\0` jako `true`/`false`, `undef` jako `null` a bez uvozovek jen hodnota, která
  je v Perlu číslem (`0 + $id`). Prázdné tělo odpovědi 2xx (i `204`) chyba není — `ok` je 1 a `data`
  `undef`. Server, který na JSON odpovídá jinak (webhook s odpovědí `ok`), volej s `json => 0`.
- **Adresa** musí být `http://` nebo `https://`. Jméno a heslo v adrese (`https://uzivatel:heslo@…`),
  mezera a řídicí znak (konec řádku) jsou `bad_url` a žádné spojení se nenaváže; přihlášení patří do
  voleb `basic` a `bearer`. Parametry z requestu neskládej do adresy ručně — dej je do `query`.
- **Přesměrování** (301, 302, 303, 307, 308) sleduje služba sama a každý cíl ověří stejně jako první
  adresu. Po 301, 302 a 303 pokračuje metodou `GET` bez těla, po 307 a 308 stejnou metodou i tělem.
  Na **jiný server** (jiné schéma, jméno nebo port) neodejde tělo ani hlavičky volajícího kromě
  `Accept`, `Accept-Language` a `User-Agent` — `Authorization`, `Cookie` ani klíč API tak nedostane
  server, na který volání nemířilo. Přesměrování z `https` na `http` se odmítne (`denied`).
- **Opakování.** Neúspěšné volání služba neopakuje. Jen `GET`, `HEAD`, `PUT` a `DELETE` pošle klient
  jednou znovu, když server zavře spojení bez odpovědi (typicky dříve otevřené spojení, které mezitím
  vypršelo); `POST` a `PATCH` nikdy.
- **Co služba neumí:** proxy (proměnné `http_proxy` a `https_proxy` se nepoužijí), cookies mezi
  voláními, komprimované odpovědi a `multipart/form-data` (tělo si sestav sám a pošli ho volbou
  `content` s `type`).

**`public_only` — ochrana proti SSRF.** Adresu, kterou zadal návštěvník (náhled odkazu, import
z adresy, webhook nastavený v administraci), volej **vždy** s `public_only => 1`. Bez ní si návštěvník
nechá enginem přečíst služby, které jsou vidět jen zevnitř — databázi, administraci jiné aplikace,
adresu metadat cloudu `169.254.169.254`.

- Jméno serveru se přeloží na adresy a volání se odmítne (`denied`, žádné spojení), když je **kterákoli**
  z nich neveřejná: loopback (`127.0.0.0/8`, `::1`), privátní sítě (`10/8`, `172.16/12`, `192.168/16`),
  link-local (`169.254/16`, `fe80::/10`), `100.64/10`, `0/8`, multicast, `fc00::/7`, vyhrazené
  a dokumentační rozsahy a adresa IPv4 vložená v IPv6 (`::ffff:10.0.0.1`, NAT64, 6to4). Odmítne se
  i jméno `localhost` a `*.localhost`. Číselné zápisy téže adresy (`2130706433`, `127.1`, `0x7f.0.0.1`)
  se posuzují podle adresy, na kterou vedou.
- Spojení se naváže **přímo na ověřenou adresu** — jméno se podruhé nepřekládá, takže změna záznamu
  DNS mezi ověřením a spojením (DNS rebinding) nic nezmění. Certifikát se dál ověřuje proti jménu.
- Každý cíl **přesměrování** se ověřuje znovu.
- I **bez `public_only`** platí, že server s veřejnou adresou nesmí volání přesměrovat na **jiný** server
  s neveřejnou adresou (`denied`) — cizí API tak klienta nepošle do vnitřní sítě. Přesměrování v rámci
  téhož serveru a z vnitřní adresy na vnitřní se neomezuje.
- Meze: kontrola se týká jen adresy cíle, ne portu ani obsahu — veřejný server může odpověď sestavit
  z čehokoli. Veřejné adresy vlastní infrastruktury (web sám, jiné služby za veřejnou adresou) zůstávají
  dostupné; co nemá být vidět, musí chránit i síť. Jméno, které má veřejnou i neveřejnou adresu, se
  odmítne celé. Vnitřní API (jiný kontejner, služba v clusteru) se volá bez `public_only`, jen s adresou
  z konfigurace.
- K adrese od návštěvníka patří i malý `max_size` a `timeout` a limit počtu volání akce
  (`$self->{'throttle'}`), jinak web poslouží k zahlcování cizích serverů.

**Čas a procesy enginu.** `timeout` je rozpočet na celé volání včetně přesměrování, ne na jedno čtení —
server, který posílá odpověď po bajtech, ho nepřekročí. Nezapočítá se překlad jména (DNS) a navázání
spojení a TLS smí každé trvat až zbytek rozpočtu, takže krajní doba volání je asi dvojnásobek `timeout`.
Po celou dobu volání je proces enginu obsazený a další request neobslouží: web se čtyřmi procesy
a voláním, které čeká 10 s, zastaví čtyři současní návštěvníci. Proto:

- volání v requestu návštěvníka dávej krátký `timeout` (3–5 s) a počítej s tím, že selže;
- odpověď, která se nemění s každým requestem, drž ve službě [`Cache`](#cache--sdílená-cache-dat);
- hromadná a pomalá volání (synchronizace, import) patří do úlohy cronu, ne do requestu;
- akci, která cizí službu volá, dej limit (`$self->{'throttle'}`), ať ji nejde spouštět ve smyčce.

**Log.** Každé volání má jeden záznam — metoda, `schéma://server[:port]/cesta`, kód odpovědi, počet
bajtů těla a čas; úspěch jako `[I]`, neúspěch jako `[W]` s druhem chyby:

```text
[I] Services::Http::Http:1090 :: Http: GET https://api.example.com/v1/orders/7 status:200 bytes:412 time:0.183s
[W] Services::Http::Http:1092 :: Http: POST https://api.example.com/v1/pay status:0 bytes:0 time:5.002s error:timeout (Timed out while waiting for socket to become ready for reading)
[I] Services::Http::Http:1090 :: Http: GET http://old.example.com/a status:200 bytes:90 redirects:1 -> https://new.example.com/a time:0.240s
```

Do logu se **nikdy** nepíše query string, tělo požadavku ani odpovědi, hodnoty hlaviček a přihlašovací
údaje; z neplatné adresy jen důvod (`error:bad_url (userinfo)`). Tajný klíč proto patří do hlavičky
nebo do `query`, ne do cesty; kde ho cizí služba v cestě vyžaduje, volej s `log_path => 0` (v logu pak
je `https://hooks.example.com/...`). S úrovní logu 4 má každé přesměrování záznam `[D]`, se zapnutým
`log.log_delay` se čas volání měří i přes `$LOG->delay` (`[d] … http_request :: …`).

### `Images` — miniatury obrázků

Vyrábí zmenšené kopie obrázků (náhled v galerii, obrázek produktu ve výpisu, avatar) a ukládá je do
souborů, které návštěvníkovi vydává přímo webserver. Originál se nahraje jednou; velikost, ořez a formát
si šablona řekne až při vykreslení. Službu zapíná `'Images'` v `pwe.core_services`. Nemá žádný hook
requestu a modul `Image::Magick` načte až první výroba miniatury — dokud ji nikdo nevolá, nestojí nic.
Externí příkaz (`convert`) se nespouští.

```perl
sub Service_Images { my ($self, $input) = @_; $IMAGES = $input; }

sub detail {
    my $self = shift;
    ...
    my $src   = "uploadfile/products/$produkt->{'image'}";               # cesta od adresáře webu
    my $thumb = $IMAGES->thumbnail($src, w => 400, h => 300, fit => 'cover', format => 'webp');
    $WEB->printHtmlLayout(html_main => "Pages/produkt/detail.html", produkt => $produkt, original => $src, thumb => $thumb);
    return;
}
```

```html
[% IF thumb %]
<a href="[% original | html %]"><img src="[% thumb | html %]" width="400" height="300" alt="[% produkt.name | html %]" loading="lazy"></a>
[% ELSE %]
<img src="static/images/no-image.svg" width="400" height="300" alt="">
[% END %]
```

`thumbnail` vrací cestu od adresáře webu (`uploadfile/thumbs/3f/3f0c…a1.webp`). První volání obrázek
dekóduje a miniaturu uloží; každé další jen ověří zdroj a najde hotový soubor podle názvu (v kontejneru
asi 15 µs), takže se smí volat při každém vykreslení stránky. Výroba stojí desítky milisekund až jednotky
sekund podle velikosti zdroje (JPEG 12 Mpx → 400×300 asi 60 ms; PNG a WebP se dekódují celé) — stránka
s desítkami nových obrázků je proto poprvé pomalá. Miniatury, které web jistě potřebuje, vyrob hned po
nahrání ([cookbook](13-cookbook.md)).

| Metoda | Popis |
| --- | --- |
| `thumbnail($src, %volby)` | cesta miniatury od adresáře webu; když v cache není, vyrobí ji. Při neúspěchu `undef` |
| `info($file)` | `{ width, height, format, bytes }` z hlavičky souboru (nic se nedekóduje, limity se nehlídají); `format` je `jpeg`, `png`, `gif` nebo `webp`, rozměry tak, jak jsou uložené (bez otočení podle EXIF). Při neúspěchu `undef` |
| `purge($src)` | smaže všechny miniatury zdroje (všechny velikosti a formáty) a vrátí jejich počet; zdroj už nemusí existovat. Cesta mimo web `undef` |
| `cleanup($dny)` | smaže miniatury, které nikdo nepoužil déle než `$dny` dní (bez argumentu `images.cleanup_days`; `0` = všechny), a vrátí jejich počet |
| `error()` | proč poslední volání vrátilo `undef`: `not_found`, `outside`, `not_image`, `too_large`, `bad_option`, `failed`; po úspěchu `undef` |

Volby `thumbnail`:

| Volba | Výchozí | Význam |
| --- | --- | --- |
| `w`, `h` | — | cílová šířka a výška v pixelech, 1 až `images.max_size`; stačí jedna z nich |
| `fit` | `'contain'` | `'contain'`: obrázek se vejde do `w`×`h`, poměr stran zůstává a menší zdroj se **nezvětšuje**. `'cover'`: výsledek má přesně `w`×`h`, co přesahuje, se ořízne kolem středu (potřebuje `w` i `h`; menší zdroj se zvětší) |
| `quality` | `images.quality` (85) | 1–100 pro `jpeg` a `webp`; `png` je bezeztrátové a volbu nepoužívá |
| `format` | podle zdroje | `'jpeg'`, `'png'` nebo `'webp'`. Bez volby: jpeg → jpeg, png → png, gif → png, webp → webp |

Neznámá volba, hodnota mimo rozsah nebo `fit => 'cover'` bez obou rozměrů = `undef` a `bad_option`.
Obrázek se otočí podle EXIF, převede do sRGB (CMYK) a na 8 bitů na kanál a **metadata se odstraní**
(EXIF včetně polohy GPS, komentáře, barevné profily). Průhledný zdroj ukládaný jako `jpeg` dostane bílé
pozadí; `png` a `webp` průhlednost zachovají. Z animovaného GIF se bere první snímek.

**Zdroj** je cesta od adresáře webu, nebo absolutní cesta. Po vyhodnocení symbolických odkazů musí být
obyčejným souborem v adresáři webu nebo v některém adresáři z `images.roots`. Cesta s `..` nebo řídicím
znakem a odkaz vedoucí ven končí `outside`; chybějící soubor, adresář a zvláštní soubor (roura, zařízení)
`not_found`.

**Důvody neúspěchu.** Žádná metoda kvůli obrázku nebo úložišti neskončí výjimkou — vrací `undef` a důvod
dá `error()`:

| `error()` | Kdy | Log |
| --- | --- | --- |
| `not_found` | soubor neexistuje, nejde číst nebo není obyčejný soubor | `[W]` |
| `outside` | cesta vede mimo adresář webu a `images.roots`, obsahuje `..` nebo řídicí znak | `[W]` |
| `not_image` | obsah není JPEG, PNG, GIF ani WebP, je poškozený, nebo je to animovaný WebP | `[W]` |
| `too_large` | soubor nad `images.max_bytes`, rozměry nad `images.max_pixels`, vyčerpaný limit paměti nebo času knihovny | `[W]` |
| `bad_option` | neplatná volba `thumbnail` nebo počet dní `cleanup` | `[W]` |
| `failed` | adresář cache nejde založit nebo zapsat, neplatné `images.dir`, chybí modul `Image::Magick` nebo dekodér formátu | `[E]`, nejvýš jednou za minutu na druh chyby a proces |

Šablona má proto vždy počítat s tím, že miniatura není (`[% IF thumb %]`).

Sekce `images` v `conf/web.conf` (bez ní platí výchozí hodnoty):

| Klíč | Výchozí | Význam |
| --- | --- | --- |
| `dir` | `uploadfile/thumbs/` | adresář miniatur od adresáře webu; jen znaky `A-Z a-z 0-9 . _ - /`, ne absolutní cesta a ne `..` (cesta je součástí adresy obrázku) |
| `roots` | `[]` | další adresáře, ze kterých smí být zdroj (pole, nebo řetězec oddělený čárkami; cesty od adresáře webu nebo absolutní) — např. svazek s fotkami připojený mimo web |
| `max_bytes` | `20971520` | největší zdrojový soubor v bajtech (20 MB); větší se nedekóduje |
| `max_pixels` | `40000000` | největší zdroj v pixelech (šířka × výška z hlavičky souboru); větší se nedekóduje |
| `max_size` | `4000` | největší `w` a `h` miniatury (nejvýš 16383) |
| `quality` | `85` | výchozí kvalita `jpeg` a `webp` |
| `cleanup_days` | `30` | `cleanup()` bez argumentu: po kolika dnech bez použití se miniatura smaže |

Neplatná číselná hodnota (text, hodnota mimo rozsah) se nepoužije a platí výchozí; `cleanup_days => 0`
znamená „smazat všechny“.

**Kde cache leží.** Soubor je `<images.dir>/<aa>/<64 šestnáctkových číslic>.<jpg|png|webp>`: prvních 32
číslic je otisk skutečné cesty zdroje (`<aa>` jsou jeho první dva znaky), druhých 32 otisk cesty, času
změny a velikosti zdroje a voleb. Změněný zdroj má tedy novou miniaturu sám a všechny miniatury jednoho
zdroje leží vedle sebe — `purge` čte jediný adresář. Zapisuje se do dočasného souboru a přejmenuje,
takže webserver ani jiný proces nevidí rozepsaný soubor; adresáře mají práva 0755, soubory 0644.

- Adresář **musí vydávat webserver** — výchozí `uploadfile/thumbs/` leží v `uploadfile/`, které nginx
  vývojového stacku i `.htaccess` z generátoru vydávají. Žádná část cesty nesmí začínat tečkou
  (`uploadfile/.thumbs/`): obě konfigurace takovou adresu odmítají.
- Do adresáře **musí smět zapisovat proces enginu** — v image webu uid 10001, kterému patří `uploadfile/`.
  Svazek připojený přes `uploadfile/` musí mít stejného vlastníka
  ([17 — Nasazení](17-nasazeni.md#uživatel-procesu-v-image)). Když zapisovat nejde, `thumbnail` vrací
  `undef` (`failed`) a v logu je `[E] Images: adresar cache … nejde zalozit`.
- Web si do `uploadfile/thumbs/` nic vlastního neukládá. Běží-li ve více kontejnerech, patří miniatury
  na stejný sdílený svazek jako originály.

**Úklid.** Po smazání nebo výměně originálu zavolej `$IMAGES->purge($src)`. Miniatury velikostí, které
web přestal používat, a starých verzí změněných zdrojů maže `cleanup` — služba ho sama nevolá, patří do
akce spouštěné z cronu ([cookbook, recept 9](13-cookbook.md#9-volání-stránky-z-příkazové-řádky-cron)):

```perl
sub day {
    my $self = shift;
    my $n = $IMAGES->cleanup();                 # images.cleanup_days, výchozí 30
    $LOG->info("Images: smazano $n miniatur") if ($n);
    ...
}
```

Použití se zaznamenává časem změny souboru miniatury, nejvýš jednou denně; miniatura proto zmizí
nejdřív po `$dny` a nejpozději po `$dny + 1` dnech bez použití. `cleanup` maže jen soubory s názvem
miniatury a zbytky nedokončených zápisů starší než hodinu, nic jiného v adresáři.

**Limity a bezpečnost:**

- Zpracují se jen **rastrové** formáty JPEG, PNG, GIF a WebP a rozhoduje **obsah** souboru, ne přípona.
  SVG, PDF, PostScript, BMP, TIFF, HEIC ani AVIF služba nezpracuje (`not_image`), animovaný WebP také ne.
- Název souboru se knihovně ImageMagick nepředává: dostává data z paměti s výslovně určeným dekodérem
  a prvním snímkem. Soubor pojmenovaný `msl:x.jpg`, `x.jpg[0]` nebo `|prikaz` je obyčejný soubor a jiný
  dekodér (MSL, MVG, PostScript) nevybere ani jeho obsah.
- Formát a rozměry čte služba z hlavičky souboru sama; soubor nad `images.max_bytes` nebo
  `images.max_pixels` se nedekóduje vůbec. Knihovna má navíc omezenou paměť (512 MiB), mapovanou paměť
  a disk (1 GiB), čas na jeden obrázek (60 s, ImageMagick od verze 7.1.2) a běží v jednom vlákně.
  **Tato omezení platí pro celý proces** — i pro kód webu, který `Image::Magick` používá sám.
- Dekódovaný obrázek zabere v paměti procesu až 8 bajtů na pixel (40 Mpx = 320 MB; JPEG se pro malou
  miniaturu dekóduje rovnou zmenšený). V kontejneru s malým limitem paměti sniž `images.max_pixels`.
- **Velikosti miniatur urči v kódu**, ne z requestu: každá kombinace `w`, `h`, `fit`, `quality` a `format`
  je nový soubor a návštěvník, který by je směl volit, zaplní disk. Stejně tak `$src` skládej z ověřené
  hodnoty (název souboru z databáze), ne přímo z parametru.
- Cesty od návštěvníka se do logu píší na jednom řádku a zkrácené (`$LOG->mask`).

### `Sitemap` — `sitemap.xml` a `robots.txt`

Služba skládá seznam adres webu pro vyhledávače (protokol sitemaps.org) a text `robots.txt`; vydává je
stránka enginu `sitemap` (akce `xml` a `robots`). Zapnutí v `conf/web.conf`:

```perl
pwe => {
    core_pages    => ["errorPage", "systemPage", "sitemap"],
    core_services => ["Throttle", "Sitemap"],
},
http => {
    base_url => "https://www.example.cz",
    routes   => [
        { path => "/sitemap.xml", page => "sitemap", func => "xml" },
        { path => "/robots.txt",  page => "sitemap", func => "robots" },
    ],
},
sitemap => {
    pages    => ["default", "kontakt", { page => "cenik", priority => 0.8 }],
    disallow => ["/pwe.fcgi?page=kosik"],
},
```

Bez cest v `http.routes` jsou obě odpovědi na adresách `?page=sitemap&func=xml` a
`?page=sitemap&func=robots`; vyhledávače ale `robots.txt` hledají jen v kořeni webu. **Soubor na disku
má přednost** — web, který má `robots.txt` v kořeni nebo ho webserver vydává sám, ho musí smazat, jinak
se cesta `/robots.txt` k enginu nedostane. Název `robots.txt` v `pwe.assets_file` (zapisuje ho
generátor) zůstat smí: bez souboru na disku nic nedělá a request převezme cesta z `http.routes`.

**Úvodní stránka.** Položka `"default"` v `sitemap.pages` dá adresu `…/pwe.fcgi?page=default` — cesta
`/` v `http.routes` být nemůže ([04](04-stranky.md#hezké-adresy-httproutes)). Kořen webu zapiš do
seznamu položkou s klíčem `loc`: `pages => [{ loc => "/" }, "kontakt"]` dá `https://www.example.cz/`
(u webu v podadresáři cestu od kořene serveru, `{ loc => "/app/" }`).

**Adresy z dat** dodává služba webu, která je zná. Přihlásí se v injektoru `Service_Sitemap` jako
**zdroj** — funkce, která se zavolá při každém sestavení seznamu a vrátí pole položek:

```perl
sub Service_Sitemap {
    my ($self, $sitemap) = @_;
    $sitemap->addSource('clanky', sub { return $self->sitemapEntries(); });
}

sub sitemapEntries {
    my $self = shift;
    my @items;
    my $SQL = $DBI->select("db1", "slug, changed FROM clanek WHERE published = 1 ORDER BY id", []);
    while (my $row = $SQL->fetchrow_hashref) {
        push(@items, { page => 'clanek', func => 'detail', slug => $row->{'slug'}, lastmod => $row->{'changed'} });
    }
    $SQL->finish;
    return \@items;
}
```

| Klíč položky | Význam |
| --- | --- |
| `page`, `func`, další parametry | adresa stránky — sestaví ji `$WEB->absUrl`, s `http.routes` tedy hezká adresa |
| `loc` | místo `page`: celá adresa (`https://…`), nebo cesta od kořene serveru (`/soubory/cenik.pdf`) |
| `lastmod` | datum poslední změny: epocha, nebo text začínající `RRRR-MM-DD` (hodnota sloupce `TIMESTAMP`) |
| `changefreq` | `always`, `hourly`, `daily`, `weekly`, `monthly`, `yearly`, `never` |
| `priority` | `0` až `1` |

Položka může být i jen název stránky (`"kontakt"`). Pořadí: stránky ze `sitemap.pages`, pak zdroje
v pořadí přihlášení; stejná adresa je v seznamu jednou. Neplatná položka (bez `page` i `loc`, adresa
s mezerou) se přeskočí a zdroj dostane jeden záznam `[W] Sitemap: neplatna polozka zdroje <název> -
preskocena`; zdroj, který spadne, se zapíše jako `[E] Sitemap: zdroj <název> spadl - …` a ostatní se
použijí. Hodnoty se do XML escapují.

| Metoda | Popis |
| --- | --- |
| `addSource($nazev, $funkce)` | přihlásí zdroj adres; zdroj stejného názvu nahradí dřívější |
| `entries()` | pole `{ loc, lastmod, changefreq, priority }` — totéž, co jde do `sitemap.xml` |
| `xml()` | dokument `sitemap.xml` |
| `robots()` | text `robots.txt`: `Disallow` podle `sitemap.disallow` (nebo `Disallow: /` se `sitemap.disallow_all`) a řádek `Sitemap:` s adresou akce `xml` |
| `cacheSeconds()` | hodnota `sitemap.cache` |
| `fixedBase()` | 1, když je `http.base_url` adresa se schématem (adresy nezávisí na requestu), jinak 0 |

**Co vědět:**

- Odpovědi mají `ETag` (opakovaný dotaz se stejným obsahem končí 304) a neposílají cookie session.
  S `http.base_url` se schématem jsou veřejně cacheovatelné (`Cache-Control: public,
  max-age=<sitemap.cache>`). Seznam se při každém requestu, který cache neobslouží, sestavuje znovu —
  drahý dotaz zdroje ulož službou `Cache`.
- Adresy jsou absolutní. Nastav **`http.base_url` se schématem** (`https://www.example.cz`): s holým
  hostem (`www.example.cz`, tak ho zapisuje generátor) nebo bez hodnoty se schéma a host berou z requestu
  (hlavička `Host`). Odpověď pak jde s `Cache-Control: private`, aby se do sdílené cache nedostala adresa,
  pod kterou si o sitemap řekl první návštěvník; zda je adresa pevná, vrací `$SITEMAP->fixedBase()`
  a `make check` na hodnotu bez schématu upozorní (`WARN sluzba Sitemap je zapnuta, ale http.base_url …
  nema schema …`). Ve vývoji dej do `conf/local.env` řádek `PWE_CONF_http_base_url=http://127.0.0.1:7778`.
- Do seznamu dávej jen veřejné stránky, které se mají indexovat — ne výsledky hledání, košík ani
  stránky za přihlášením. Funkce zdroje běží bez ohledu na to, kdo se ptá.
- Jeden soubor nese nejvýš 50 000 adres; index více souborů služba neskládá.
- `robots.txt` není ochrana: zakázanou cestu robot navštívit může a soubor ji navíc prozrazuje.
  Neveřejné stránky chraň právy (`func`, `access`), ne zákazem v `robots.txt`.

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
