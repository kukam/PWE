# 11 — Uživatelé, session a práva

Engine dává k dispozici stavební kameny: **session cookie** (identita prohlížeče), **skupiny** (role,
podle kterých se povolují akce stránek), **úložiště stavu mezi requesty** (opts soubor, nebo DB
session), **hash hesla** (`$USER->hashPassword`, `verifyPassword`) a **limit počtu pokusů** (služba
`Throttle`). Web s databází nad nimi dostane hotové **účty** — přihlášení, registraci, zapomenuté
heslo a změnu hesla ([Účty](#účty)). Web bez databáze nebo s jediným správcem si vystačí s malou
službou webu, kterou tato kapitola také popisuje — tutoriál ji obsahuje celou a ověřenou.

Úplné stránky s ověřenými requesty: [Ukázky 10 — Hesla a limit pokusů](ukazky/10-hesla-a-limit-pokusu.md)
a [15 — Session v databázi](ukazky/15-session-v-databazi.md).

## Session cookie

- Název cookie je `http.cookie_name` (unikátní pro každý web), hodnota `C0`/`C1` + 32 velkých
  hexadecimálních znaků ze 16 náhodných bajtů `/dev/urandom` (`C0` pro HTTP, `C1` pro HTTPS; cookie
  z druhého schématu se zahodí a vygeneruje nová).
- Vytváří ji engine při prvním requestu (`$USER->newRequest`), posílá ji `printHttpHeader` s každou
  odpovědí kromě typů určených do cache (`static`, `image`, `css`, `js`, `font`) a odpovědí s volbou
  `cookie => 0`. Expirace `http.cookie_expire_day`, jinak `http.cookie_expire_guest` (dny), jinak 100 dní.
- **Atributy cookie** řídí sekce `http` ([03](03-struktura-webu.md#sekce-http--http-a-texty-webu)): `HttpOnly`
  (`cookie_httponly`, výchozí 1 — JavaScript cookie nepřečte), `SameSite` (`cookie_samesite`, výchozí
  `Lax`; `None` vynutí `Secure`), `Secure` (`cookie_secure`, výchozí `auto` = při HTTPS, tedy když
  webserver předá `HTTPS=on`; [17 — Nasazení](17-nasazeni.md#https-za-proxy)) a `Domain`
  (`cookie_domain`, výchozí žádná = cookie platí jen pro přesný host; hodnota `host` vrací chování do
  2.x, kdy se doména brala z hlavičky `Host`). Cesta je `http.http_host_path`.
- V kódu `$USER->getSid()`, v šablonách `cookie_id`. Hodnota se nikde neukládá jako
  „přihlášení“ — identita je jen klíč k datům uživatele.
- Tvar je přísný: přesně `C0`/`C1` + 32 hexadecimálních znaků. Cokoli jiného (kratší, delší,
  podstrčené `C0ABC`) engine zahodí a vygeneruje nové sid.
- **Přísný režim** (`pwe.session_strict => 1` — výchozí u webu z kostry, výchozí hodnota enginu
  je 0): sid z cookie engine přijme jen tehdy, když k němu má uložený stav — u webu bez databáze
  soubor opts, u `Services::Session` řádek tabulky `session`. Id správného tvaru, které nikdy
  nevydal (vymyšlené útočníkem, expirované, zrušené odhlášením), nahradí novým a novou cookie pošle
  s odpovědí. Útočník tak oběti nevnutí sid, které si sám vymyslel, a vymyšlená id nezakládají
  session. Web bez databáze kvůli tomu zapisuje soubor opts už při odeslání cookie novému návštěvníkovi
  (jinak až s prvním stavem) — nech proto zapnutou expiraci `pwe.expire_opts_time`; odpověď bez
  cookie (`css`, `static`, volba `cookie => 0`) soubor nezakládá. Bez úložiště stavu
  (`pwe.enable_opt => 0`) režim nemá účinek. **Výměnu sid po přihlášení nenahrazuje** — útočník si
  může nechat vydat platné sid a oběti vnutit to.
- **Po přihlášení sid vyměň** (ochrana proti session fixation): web s DB session volá
  `$SESSION->regenerate()` (smaže starý řádek `session`, založí nový se stejnými daty pod novým
  sid a vrátí ho), web bez DB `$USER->regenerateSid()`. Novou cookie pošle automaticky
  nejbližší `printHttpHeader()` (i u redirectu) — `cookie_id` se bere z `getSid()` při každém
  volání. Stav uživatele se uloží pod nové sid a soubor starého sid se smaže; s novým sid se mění
  i token proti CSRF. Stránka, která má jako `$USER` službu účtu, smí volat `$USER->regenerateSid()`
  i ve webu s databází (`Services::Session::regenerateSid` je totéž co `regenerate`).
- **Při odhlášení session zruš**: `$SESSION->destroySession()` (web s DB — smaže řádek tabulky
  `session`), resp. `$USER->destroySession()` (web bez DB — smaže opts). Obojí vydá nové sid; staré
  sid i jeho token přestávají platit a hodnoty nastavené potom (zpráva „byl jste odhlášen“) patří už
  nové session.

## CSRF

Token proti CSRF je **odvozený ze session id** (HMAC-SHA256, 32 hexadecimálních znaků) — nikam se
neukládá a mění se se sid (přihlášení, odhlášení).

| Kde | Jak |
| --- | --- |
| formulář | `[% INCLUDE templates/csrf.html %]` → skryté pole `csrf_token` |
| `<head>` (pro `pwe.js`) | `[% INCLUDE templates/meta.html %]` → `<meta name="csrf-token" content="…">` |
| šablona | proměnná `csrf_token` |
| kód | `$USER->csrfToken()`; ověření `$USER->checkCsrfToken($hodnota)` (1/0, porovnání v konstantním čase) |

Kontrolu dělá engine před akcí: při `http.csrf_check = 1` (hodnota z kostry; výchozí hodnota
enginu je 0) u každého requestu jinou metodou než GET, HEAD a OPTIONS, a vždy u akce s atributem
`$self->{'csrf'}->{<akce>} = 1`. Token čte z parametru `csrf_token` nebo z hlavičky `X-CSRF-Token`;
bez platného tokenu vrací 403. Akce volaná cizím systémem (webhook) se z kontroly vyjímá
`$self->{'csrf'}->{<akce>} = 0` a chrání se jinak ([04 — Stránky](04-stranky.md#csrf--kontrola-tokenu-proti-csrf)).
Vlastní token v session ani vlastní pravidlo v `rules` web nepotřebuje.

Další náhodné hodnoty (token pro obnovu hesla, klíč API) generuj `$USER->genToken($bajtu)` (hex,
výchozí 16 bajtů = 32 znaků) nebo `$USER->genTokenUrl($bajtu)` (base64url bez `=`, 22 znaků) — oba
čtou `/dev/urandom`; `rand()` k tomu nepoužívej. Tajné hodnoty porovnávej
`$VALIDATE->secure_compare($a, $b)`.

## Skupiny a práva

Každý request začíná se skupinou `guest`. Služba účtu podle svého stavu skupiny upraví:

```perl
$USER->deleteGroup('guest');
$USER->addGroup('admin');          # nebo 'user', 'manager', ...
$USER->existGroup('admin');        # 1/0
my $groups = $USER->getGroup();    # { admin => 1 }
```

Stránky deklarují, kdo smí co:

```perl
$self->{'func'}->{'default'} = [];                # kdokoli
$self->{'func'}->{'add'}     = ['admin'];         # jen admin
$self->{'access'}            = ['admin', 'user']; # celá stránka (pokud akce nemá vlastní seznam)
```

Nepovolený request dostane **401** (`errorPage/e401`), když návštěvník není přihlášen, a **403**,
když přihlášen je, ale skupinu nemá; při AJAXu se text objeví v messengeru. Přihlášeného engine pozná
podle uid (`$USER->setUid($uid)` ve službě účtu) nebo podle jakékoli skupiny jiné než `guest`. V šablonách
je hash skupin jako `group` — `[% IF group.admin %]…[% END %]` schová tlačítka, která by stejně skončila
chybou.

## Stav mezi requesty

| Web | Mechanismus | Co se ukládá | Konfigurace |
| --- | --- | --- | --- |
| bez DB | **opts soubor** (`Libs::User`, `Storable`) v `pwe.opts_dir/<3 znaky sid>/<sid>.bin` | jazyk, messenger, `setOpts/getOpts` data; s `pwe.opts_save_last => 1` i poslední page/func/parametry | `pwe.enable_opt => 1`, `pwe.save_opt_to => "file"` |
| s DB | **DB session** (`Services::Session`, tabulka `session`) | sloupce tabulky: `lang`, `admin`, `messenger`, `expire`, `ipaddres`, `useragent` + vlastní | `pwe.save_opt_to => "db"`, `core_services => ["Session", …]`, `core_entities => ["Session", …]` |

Opts bez DB:

```perl
$USER->setOpts(\@basket, "eshop", "basket");          # hluboká kopie, uloží se ve flush
my $basket = $USER->getOpts("eshop", "basket", []);
$USER->delOpts("eshop", "basket");
```

Soubor opts vzniká **až když je co uložit** (něco v `setOpts`, messenger nebo jiný než výchozí jazyk)
a přepisuje se jen při změně — návštěvník, který si web jen prohlíží, na disku nic nezakládá. Soubor
má práva 0600 (adresář 0700) a zapisuje se atomicky. Platnost řídí `pwe.expire_opts_time` (hodiny od
poslední změny; výchozí hodnota enginu 0 = bez expirace, kostra má 48): starší soubor se
nenačte a smaže. Soubory session, které se už neohlásí, uklízí engine při každém
`pwe.opts_cleanup_every`-tém nově založeném souboru (výchozí 20, `0` = vypnuto).

Poslední stránku, akci, prostředí a parametry předchozího requestu (`$USER->getLastParam`) engine
ukládá **jen s `pwe.opts_save_last => 1`** (výchozí 0) — a i pak bez parametrů, jejichž název obsahuje
`pass`, `pwd`, `heslo`, `token`, `secret`, `csrf`, `card`, `cvv` nebo `cvc`, a z prostředí jen několik
proměnných popisujících request. Bez tohoto klíče vrací `getLastParam` vždy výchozí hodnotu.

DB session: hodnoty jen přes `Services::Session` (`setValue/getValue`), klíč musí být sloupec
tabulky — vlastní položky přidej migrací (`ALTER TABLE session ADD COLUMN uid int NULL`).
Expirovaná session se smaže při dalším requestu daného sid (`expire` = `http.cookie_expire_guest` dní);
řádky, jejichž sid se už nikdy neohlásí (roboti, `curl` z cronu bez cookie), uklízí engine sám —
při první a pak každé `http.session_cleanup_every`-té (výchozí 20.) nově založené session smaže
všechny řádky s `expire < now` (`0` = vypnuto).

Vzhled z kostry webu s DB ukládá messenger do session, web bez DB do opts — obojí
transparentně přes `$WEB->setMessenger`.

## Služba účtu (`Services/UserAccount`)

Kostra webu má vlastní `Services/UserAccount/UserAccount.pm`, která v `newRequest`
načte session a **jen** ve vývojovém režimu (`pwe.development = 1`; výchozí je 0) dá každému skupinu
`admin` — zkratka pro vývoj stránek s právy, než web dostane přihlášení.
Stránky ji injektují do `$USER`:

```perl
sub Service_UserAccount { my ($self, $input) = @_; $USER = $input; }
```

Proč do `$USER`: služba deleguje neznámé metody na `Session` a ta na `Libs::User`, takže
`$USER->getParam`, `getSid`, `setLanguage` fungují beze změny a navíc jsou k dispozici
`getAccount`, `getSession`, `login`, `logout`.

Vzhled z kostry (`Sites/Default`) službu účtu neinjektuje (jen `Session`) a šablony proměnnou
`account` nedostávají. Má-li menu ukazovat přihlášeného uživatele, doplň do vzhledu injektor
`Service_UserAccount` a klíč `account` v `getDefaultTemplateValues` —
[07 — Data pro menu a patičku](07-vzhled-site.md#data-pro-menu-a-patičku).

### `getValue` a jazyk přes službu účtu

`Services::Session::getValue($klic, $default)` čte sloupce session a má jinou signaturu než
`Libs::User::getValue($klic, $podklic, $default)`. Protože `$USER` ve stránce je služba účtu, která přes
`AUTOLOAD` deleguje na `Session`, nefunguje ve stránce `$USER->getValue("language", undef, "CZE")`. Služba
webu proto definuje vlastní `getLanguage()` (čte `Libs::User`) a případně `getValue` se sémantikou
`Libs::User`. `Libs::User::setLanguage` jazyk sama **neukládá** do DB session — u webu s DB ho zapisuje
služba účtu (`$SESSION->setValue('lang', $lang)`), jak to dělá `setLanguage` z kostry.

## Hotový vzor přihlášení (tutoriál)

Tabulka `session` z kostry má sloupec `admin enum('t','f')`. Přihlášení správce je pak:

1. `web.conf`, sekce `web`: `admin_login => 'admin'`, `admin_password_hash => '$2b$12$…'` — hash
   z `make hash`, v jednoduchých uvozovkách (v produkci přepsat proměnnou
   `PWE_CONF_web_admin_password_hash`).
2. Služba `UserAccount` — jádro (celý soubor v [12 — Tutoriál](12-tutorial-ukolnicek.md#5-přihlášení-správce)):

```perl
sub newRequest {
    my $self = shift;
    $self->{'session'} = $SESSION->newSession();
    $self->{'account'} = {};
    $self->{'group'}   = {};
    my $adm = $SESSION->getValue('admin', 'f');                                     # MariaDB 't'/'f', PostgreSQL (BOOLEAN) 1/0
    $self->setAdminGroup() if (defined($adm) and $adm =~ /^(t|true|1)$/i);         # přihlášený má v session admin = 't'
}

sub login {
    my ($self, $login, $password) = @_;
    my $conf_login = $CONF->getValue("web", "admin_login", "admin");
    my $conf_hash  = $CONF->getValue("web", "admin_password_hash", undef);
    return undef unless (defined($login) and defined($password));
    my $ok_login    = $VALIDATE->secure_compare($login, $conf_login);        # obě ověření vždy -
    my $ok_password = $USER->verifyPassword($password, $conf_hash);          #   doba odpovědi nic neprozradí
    return undef unless ($ok_login and $ok_password);
    $SESSION->regenerate();                           # nové sid - cookie podstrčená před přihlášením už neplatí
    $SESSION->setValue('admin', 't');                 # platí pro další requesty (flush session)
    $self->setAdminGroup();                           # platí pro tento request
    $LOG->info("Admin '$login' logged in from " . $USER->getIP());
    return 1;
}

sub logout {
    my $self = shift;
    $SESSION->destroySession();                       # smaže řádek session a vydá nové sid (i nový token CSRF)
    $self->{'account'} = {}; $self->{'group'} = {};
    $USER->deleteGroup('admin'); $USER->addGroup('guest');
    return 1;
}

sub setAdminGroup {
    my $self = shift;
    $self->{'account'} = {'login' => $CONF->getValue("web", "admin_login", "admin")};
    $self->{'group'}->{'admin'} = 1;
    $USER->deleteGroup('guest');
    $USER->addGroup('admin');
}
```

   `regenerate()` je metoda `Services::Session` (engine ≥ 2.2.0): přenese všechna data session
   včetně vlastních sloupců (`admin`, `uid`, …) pod nové sid, takže hodnoty nastavené před ní i po
   ní se uloží normálně ve `flush`. Volej ji v každém přihlášení (zákazník i správce); token proti
   CSRF se s novým sid změní sám.

3. Stránka `prihlaseni` s akcemi `default` (formulář), `login` (`method => ['POST']`, `defined`
   login + password, limit pokusů `throttle => {limit => 10, window => 600}`, po úspěchu
   `$WEB->redirect` s flash zprávou) a `logout` (také jen POST —
   odhlášení odkazem by šlo vyvolat z cizí stránky).
4. Chráněné akce: `$self->{'func'}->{'add'} = ['admin']`, v šablonách `[% IF group.admin %]`.

Po `make run` se přihlaste na `?page=prihlaseni&func=default` (admin / heslo, ke kterému patří hash
ve `web.conf`).

## Hesla

Heslo se ukládá jen jako hash. Engine k tomu má tři metody `$USER` a jeden validátor; hash počítá
`crypt()` systému (bcrypt, v image enginu vždy k dispozici), žádnou knihovnu navíc web nepotřebuje.

| Volání | Význam |
| --- | --- |
| `$USER->hashPassword($heslo)` | hash pro uložení: `$2b$<cena>$…`, 60 znaků, pokaždé jiný (náhodná sůl). `undef` (a chyba v logu) pro prázdné heslo, heslo delší než 72 bajtů nebo s nulovým bajtem |
| `$USER->verifyPassword($heslo, $hash)` | 1 / 0, porovnání v konstantním čase. Zná `$2b$`, `$2a$`, `$2y$` (bcrypt, i z PHP `password_hash`), `$6$` a `$5$`. **Volej ji i pro účet, který neexistuje** (`$hash` = `undef`): spočítá hash naprázdno a vrátí 0, takže doba odpovědi neprozradí, jestli účet existuje |
| `$USER->passwordNeedsRehash($hash)` | 1, když hash neodpovídá dnešnímu nastavení (jiné schéma, jiná cena) — po úspěšném přihlášení ho přepiš novým |
| `$VALIDATE->is_password($heslo, $min)` | pravidlo pro **nové** heslo: nejméně `pwe.password_min` znaků (10), nejvýš 72 bajtů, bez řídicích znaků |

- **Cena** (`pwe.password_cost`, výchozí 12) určuje, jak dlouho výpočet trvá: každý krok je dvojnásobek,
  cena 12 je řádově 0,2 s na jedno ověření. Tolik procesoru stojí i každý pokus útočníka — a také
  každé přihlášení, proto má přihlašovací akce mít limit pokusů (níže). Po zvýšení ceny se starší
  hashe přepočítají postupně při přihlášení (`passwordNeedsRehash`).
- **Sloupec** pro hash: `varchar(255)`. Sůl je součástí hashe, zvláštní sloupec ani klíč
  v konfiguraci nepotřebuje.
- **Hash do konfigurace** vytvoří `make hash` (na heslo se zeptá bez výpisu). Hash obsahuje `$`: v
  `conf/web.conf` patří do jednoduchých uvozovek, v `docker-compose.yml` a v `Makefile` se `$` zdvojuje.
- **Hesla ze staršího webu** v jiném formátu ověří funkce z volby `legacy`; zavolá se jen pro hash,
  který engine nezná, a po úspěchu hash nahraď:

  ```perl
  my $ok = $USER->verifyPassword($password, $U->password_hash,
      legacy => sub { my ($heslo, $hash) = @_; return ($hash eq sha256_hex($heslo . $sul)); });
  $U->password_hash($USER->hashPassword($password)) if ($ok and $USER->passwordNeedsRehash($U->password_hash));
  ```

- Heslo se nikde neloguje (log maskuje hodnoty parametrů `password`, `heslo`, `token`, …) a s výchozím
  `pwe.opts_save_last => 0` se neukládá ani mezi posledními parametry session.

### Limit pokusů o přihlášení

Bez limitu jde heslo hádat libovolně dlouho a každý pokus stojí procesor serveru. Nejjednodušší je
atribut stránky — počítá všechny pokusy z jedné adresy:

```perl
$self->{'throttle'}->{'login'} = { limit => 10, window => 600 };     # dalších 10 minut odpovídá 429
```

Když se mají počítat jen **neúspěšné** pokusy pro dvojici adresa + účet (úspěšné přihlášení počítadlo
smaže a špatná hesla z jedné adresy nezamknou účet ostatním), volá službu kód akce — vzor s `peek`,
`hit` a `reset` je v [08 — Služby](08-sluzby.md#throttle--limit-počtu-pokusů) a úplná stránka
v [Ukázkách 10 — Hesla a limit pokusů](ukazky/10-hesla-a-limit-pokusu.md). Oba způsoby jdou kombinovat: atribut jako hrubý strop na adresu,
služba jako jemný limit na účet. Limit podle IP předpokládá, že `REMOTE_ADDR` je adresa klienta (za
proxy `real_ip`), a u webu ve více kontejnerech počítadlo v databázi (`throttle.storage => "db"`).

## Účty

Engine má hotové účty uživatelů: přihlášení e-mailem a heslem, odhlášení, registraci s potvrzením
e-mailu, zapomenuté heslo, změnu hesla a pozvánku. Tvoří je tři moduly enginu, které web zapne
v `conf/web.conf`:

| Modul | Co dělá |
| --- | --- |
| entita `Account` | tabulka `account` — jeden řádek na účet; přihlášený účet nese řádek tabulky `session` ve sloupci `uid` |
| služba `Accounts` | veškerá logika: ověření hesla, limity pokusů, jednorázové odkazy, e-maily, ukončení session |
| stránka `account` | formuláře nad službou (`?page=account`): přihlášení, registrace, potvrzení e-mailu, zapomenuté heslo, nové heslo, změna hesla, odhlášení |

Účty potřebují databázi (`db1`), služby `Session`, `Throttle` a `Email` a nastavené `http.base_url`
(z něj se skládají odkazy v e-mailech) — v provozu **včetně schématu** (`https://www.example.cz`). Web
bez databáze je použít nemůže.

### Zapnutí

Web založený z [varianty kostry s účty](23-kostra-webu.md#3-web-s-účty-uživatelů) má všechno níže hotové.
U existujícího webu:

1. **`conf/web.conf`** — k tomu, co web z enginu už bere, přidej:

   ```perl
   pwe => {
       core_pages    => [..., "account"],
       core_services => [..., "Session", "Throttle", "Email", "Accounts"],
       core_entities => [..., "Session", "MailQueue", "Account"],
   },
   http     => { base_url => "https://www.example.cz" },                   # adresa webu včetně schématu
   email    => { storage => "db" },                                        # fronta e-mailů v tabulce mailqueue
   accounts => { registration => 0 },                                      # všechny klíče: tabulka níže
   ```

   a server pro odesílání pošty (`pwe.smtp_servers`, [08 — Služby](08-sluzby.md)). Frontu e-mailů odesílá
   `$EMAIL->sendAllEmail()` — typicky akce volaná cronem ([13 — Cookbook](13-cookbook.md), recept 9);
   dokud neběží, e-maily s odkazy čekají ve frontě.

   **`http.base_url` piš se schématem.** Hodnota se schématem je závazná pro všechny absolutní adresy
   webu (`$WEB->absUrl`, kanonická adresa, `sitemap.xml`). Hodnota bez schématu (`www.example.cz`) slouží
   jen odkazům v e-mailech účtů — ty se z ní a z `http.base_scheme` (výchozí `https`) složí a hlavičku
   `Host` requestu nepoužijí nikdy —, ostatní absolutní adresy pak berou schéma a host z requestu.
   Kostra zapisuje název webu bez schématu jako zástupnou hodnotu; ve vývoji ji přepiš v
   `conf/local.env` řádkem `PWE_CONF_http_base_url=http://127.0.0.1:7778`, aby odkazy v e-mailech vedly
   na běžící stack.
2. **Migrace** — kroky s tabulkami `mailqueue` a `account` a se sloupcem `session.uid` (oddíl
   [Tabulky](#tabulky)) přidej na konec `conf/<profil>.dbversion`.
3. **Služba `UserAccount`** webu převezme přihlášený účet ze služby `Accounts` (oddíl
   [Napojení služby `UserAccount`](#napojení-služby-useraccount)).
4. **Odkaz v menu** na `?page=account` (`[% pwe.url(page='account') | html %]`) — nepřihlášenému stránka
   ukáže přihlášení, přihlášenému jeho účet s odkazem na změnu hesla a tlačítkem odhlášení.

Web se službou `Accounts` tedy potřebuje databázi, služby `Session`, `Throttle` a `Email`, entity `Account`,
`Session` a `MailQueue`, tabulku `account`, sloupec `session.uid`, vyplněné `http.base_url` a stránku
z `accounts.page`.

### Stránka `account`

| Adresa | Co zobrazí |
| --- | --- |
| `?page=account` | přihlašovací formulář; přihlášenému jeho účet, odkaz na změnu hesla a odhlášení |
| `?page=account&form=register` | registrace (e-mail, jméno, heslo dvakrát); s `accounts.registration => 0` odpovídá 404 |
| `?page=account&form=forgot` | žádost o odkaz na nové heslo |
| `?page=account&form=reset&token=…` | nové heslo — sem vede odkaz z e-mailu (zapomenuté heslo, pozvánka) |
| `?page=account&form=confirm&token=…` | potvrzení e-mailu — sem vede odkaz z registrace; formulář se ptá na heslo z registrace |
| `?page=account&form=password` | změna hesla přihlášeného účtu (současné heslo, nové dvakrát) |

Formuláře zobrazuje akce `default` (GET). Data mění akce `login`, `logout`, `register`, `confirm`,
`forgot`, `reset` a `password`: přijímají jen POST s tokenem proti CSRF (jinak 405, resp. 403), každý
parametr má pravidlo validace a akce mají limit počtu volání z jedné adresy (atribut `throttle`).

| Akce (`func`) | Parametry (všechny v těle POST spolu s `page=account`, `func` a `csrf_token`) |
| --- | --- |
| `login` | `email`, `password` |
| `logout` | — |
| `register` | `email`, `password`, `password2` (heslo znovu), nepovinné `name` (nejvýš 120 znaků) |
| `confirm` | `token` (z odkazu v e-mailu), `password` (heslo z registrace) |
| `forgot` | `email` |
| `reset` | `token` (z odkazu v e-mailu), `password`, `password2` |
| `password` | `password_old` (současné heslo), `password` (nové), `password2` |
| `default` (GET) | `form` (`register`, `forgot`, `reset`, `confirm`, `password`; bez něj přihlášení) a u `reset` a `confirm` `token` |

Názvy potřebuje vlastní šablona formuláře (`Pages/account/*.html` webu) i klient, který akce volá
přímo. Nové heslo (`password` akcí `register`, `reset` a `password`) musí vyhovět `is_password`
a `password2` se s ním musí shodovat; chybějící povinný parametr nebo neplatná hodnota = chyba
u pole formuláře.
Otevření odkazu z e-mailu tedy nic nemění — poštovní program, který odkazy předem otevírá, ho
nespotřebuje. Po úspěšné akci stránka přesměruje (Post/Redirect/Get) a zprávu ukáže na další stránce;
po přihlášení vede na stránku `accounts.home`. Vyčerpaný limit pokusů odpovídá kódem 429 s hlavičkou
`Retry-After`. Stránky s odkazem z e-mailu jdou s hlavičkou `Referrer-Policy: no-referrer`.

Šablony nemají vložený skript, styl ani obsluhu událostí, takže vyhoví výchozí
`Content-Security-Policy`. **Vzhled a texty** web změní stejnojmenným souborem ve svém
`Pages/account/` — `login.html`, `register.html`, `forgot.html`, `reset.html`, `confirm.html`,
`password.html`, `signed.html` (přihlášený účet), `main.html` (obal všech pohledů), `msg.html`,
`rb.tmpl` a `rb_<LANG>.tmpl`. Stačí přepsat jen ten soubor, který se má lišit; ostatní se dál berou
z enginu. Soubor webu nahrazuje celý stejnojmenný soubor enginu — soubor textů proto zkopíruj z enginu
celý a uprav v něm, co se má lišit. Texty e-mailů jsou v `Services/Accounts/rb.tmpl` a `rb_<LANG>.tmpl`
(klíče `rb.accounts.mail_*`, místa `%{web}`, `%{email}`, `%{name}`, `%{minutes}`, `%{hours}`) a web je
přepíše stejně. Místo `%{name}` je jméno účtu, u účtu bez jména jeho adresa; v e-mailu s potvrzením
registrace je to vždy adresa — jméno z registrace zadal návštěvník, který adresu ještě nepotvrdil,
a do zprávy pro jejího majitele nepatří.
E-mail je prostý text v UTF-8 a píše se **v jazyce účtu** (sloupec `lang`), ne v jazyce requestu,
který ho vyvolal.

### Průběhy

- **Registrace** (`accounts.registration => 1`). Návštěvník zadá e-mail a heslo, na adresu jde odkaz
  platný `accounts.verify_hours` hodin. E-mail potvrdí ten, kdo má **odkaz ze schránky a zná heslo
  z téže registrace** — potvrzovací formulář se na heslo ptá a po potvrzení účet rovnou přihlásí.
  Samotný odkaz nestačí: účet, který na cizí adresu založil někdo jiný, majitel schránky potvrdit
  nemůže, a nová registrace nepotvrzené adresy heslo i odkaz té předchozí ruší. Kdo heslo nezná,
  nastaví si nové přes „Zapomenuté heslo“ — i to e-mail potvrdí. Do potvrzení se účet nepřihlásí.
  Odpověď na registraci je stejná pro novou adresu i pro adresu, která účet už má (majitel místo
  odkazu dostane upozornění a účet se nemění). S `accounts.verify_email => 0` je účet použitelný hned
  a registrace obsazené adresy hlásí chybu u pole e-mailu.
- **Zapomenuté heslo.** Na adresu jde odkaz platný `accounts.reset_minutes` minut; odpověď je stejná,
  ať adresa účet má, nebo ne. Nový odkaz ruší předchozí. Nastavení hesla odkazem ukončí všechny ostatní
  session účtu a potvrdí jeho e-mail.
- **Změna hesla** vyžaduje současné heslo; ukončí ostatní session účtu, vymění id té aktuální a zruší
  rozeslaný odkaz na nové heslo.
- **Pozvánka.** Účet založený z kódu s `invite => 1` nemá heslo; majitel dostane odkaz platný
  `accounts.verify_hours` hodin a heslo si nastaví sám.
- **Vypnutí účtu** (`active` = 0): přihlášení i odkazy přestanou platit a přihlášené session účet
  ztratí při dalším requestu.
- **Délka přihlášení.** Účet zůstává přihlášený, dokud žije jeho session: `http.cookie_expire_guest` dní
  od posledního requestu. Odhlášení ji ruší hned.

### Práva

Každý přihlášený účet má skupinu `accounts.group` (výchozí `user`) a skupiny ze sloupce `groups`
(seznam oddělený čárkou); skupinu `guest` ztrácí. Akci jen pro přihlášené označí
`$self->{'func'}->{'prehled'} = ['user'];`, akci správce `['admin']` — host dostane 401, přihlášený
bez potřebné skupiny 403 ([Skupiny a práva](#skupiny-a-práva)). Účet správce založí kód webu:

```perl
my $vysledek = $ACCOUNTS->create(email => 'spravce@example.cz', name => 'Správce', groups => ['admin'], invite => 1);
```

Volání patří do akce, kterou nespustí návštěvník — typicky akce s atributem
[`cli`](04-stranky.md#cli--akce-jen-pro-příkazovou-řádku) na
[stránce bez vzhledu](04-stranky.md#stránka-bez-vzhledu-api-cron-callbacky) se službou `Accounts`:

```perl
# Pages/sprava/sprava.pm, new()
$self->{'func'}->{'spravce'}    = [];
$self->{'cli'}->{'spravce'}     = 1;                                   # jen z příkazové řádky
$self->{'error'}->{'spravce'}   = "error";
$self->{'defined'}->{'spravce'} = { parameters => ['email'] };
$self->{'rules'}->{'spravce'}->{'email'} = [ ['is_email', 'error_email', 'parameter'] ];

sub spravce {
    my $self = shift;
    my $vysledek = $ACCOUNTS->create(email => $USER->getParam('email', 0, ''), groups => ['admin'], invite => 1);
    return 400 unless ($vysledek->{'ok'});                             # error: email | exists | …
    $WEB->printHttpHeader('type' => 'plain');
    print "uid: $vysledek->{'uid'}\n";
    return;
}
```

```bash
make cli Q='page=sprava&func=spravce&email=spravce@example.cz'                 # z hostitele ve vývoji
perl /PWE/pwe.fcgi --cli page=sprava func=spravce email=spravce@example.cz     # v kontejneru webu
```

Pozvánka (`invite => 1`) jde do fronty e-mailů — odešle ji až úloha, která frontu odesílá
(`$EMAIL->sendAllEmail()`); ve vývojovém stacku ji pak najdeš v Mailpitu.

Druhá možnost je jeden řádek v databázi s hashem z `make hash` (e-mail malými písmeny):

```sql
INSERT INTO account (email, password_hash, `groups`, active, email_verified)
VALUES ('spravce@example.cz', '<hash z make hash>', 'admin', 1, CURRENT_TIMESTAMP);
```

(v PostgreSQL `groups` bez zpětných apostrofů a `TRUE` místo `1`; v MySQL je `groups` vyhrazené slovo,
proto ty apostrofy). Sloupec `email_verified` tu slouží jen jako příznak potvrzeného e-mailu (vyplněná
hodnota); `CURRENT_TIMESTAMP` je čas v pásmu databázového spojení, kdežto engine zapisuje časy v UTC —
pro shodný čas použij `UTC_TIMESTAMP()` (MariaDB, MySQL), resp. `now() AT TIME ZONE 'UTC'` (PostgreSQL).

Nejčastější případ je skupina pro **účet, který už existuje** (zaregistroval se sám):

```sql
UPDATE account SET `groups` = 'admin' WHERE email = 'spravce@example.cz';   -- PostgreSQL: groups bez apostrofů
```

Skupiny se čtou z databáze při každém requestu, změna tedy platí **od dalšího requestu** účtu — bez
nového přihlášení. SQL ve vývojovém stacku spustíš klientem v kontejneru databáze (přihlášení
i název databáze je `pwe`):

```bash
docker compose exec mariadb mariadb -upwe -ppwe pwe      # MariaDB
docker compose exec mysql mysql -upwe -ppwe pwe          # MySQL
docker compose exec postgres psql -U pwe pwe             # PostgreSQL
```

Na produkční databázi příkaz, který mění data, spouštěj až po kontrole, na kterou databázi míříš.

### Služba `Accounts`

Stránka i jiné moduly webu ji dostanou injektorem `sub Service_Accounts { $ACCOUNTS = $_[1] }`.

| Volání | Vrací |
| --- | --- |
| `login($email, $heslo)` | hash účtu, nebo `undef` — důvod dá `lastError()`: `invalid` (špatný e-mail nebo heslo, vypnutý účet, účet bez hesla — nerozlišuje se), `locked` (limit pokusů; `retryAfter()` = sekundy), `unverified` (správné heslo, e-mail ještě není potvrzen), `error` |
| `logout()` | 1; zruší session (nové id, prázdný řádek), jazyk návštěvníka zůstává |
| `current()` | hash přihlášeného účtu, nebo `undef`; nastaví `$USER->setUid` a skupiny |
| `register(email => …, password => …, name => …, lang => …)` | `{ ok => 1, verify => 1\|0 }`, nebo `{ error => 'disabled' \| 'email' \| 'password' \| 'name' \| 'locked' \| 'exists' \| 'error' }` (`locked` s `retry_after`; `exists` jen s `verify_email => 0`) |
| `confirm($token, $heslo)` | `{ ok => 1, email => … }`, nebo `{ error => 'token' \| 'invalid' \| 'locked' }` — `invalid` = heslo nesouhlasí s heslem z registrace (odkaz platí dál) |
| `requestReset($email)` | `{ ok => 1 }` vždy, ať adresa účet má, nebo ne; nad limit e-mailů na adresu `{ error => 'locked', retry_after => … }` |
| `checkToken($token, 'verify' \| 'reset')` | 1 / 0 — platnost odkazu bez jeho spotřebování (zobrazení formuláře) |
| `resetPassword($token, $nove)` | `{ ok => 1, email => … }`, nebo `{ error => 'password' \| 'token' \| 'error' }` |
| `signIn($uid)` | hash účtu, nebo `undef` (`lastError()`: `invalid`, `unverified`, `error`) — přihlásí bez hesla účet, který kód ověřil jinak |
| `claimEmail(email => …, name => …)` | `{ ok => 1, uid => … }`, nebo `{ error => 'email' \| 'registration' \| 'inactive' \| 'protected' \| 'error' }` — najde nebo založí účet návštěvníka, který prokázal, že mu e-mail patří; nepřihlašuje |
| `fillName($uid, $jmeno)` | 1, když účtu bez jména jméno uložil, jinak 0; vyplněné jméno nemění |
| `changePassword($stare, $nove)` | `{ ok => 1 }`, nebo `{ error => 'login' \| 'password' \| 'invalid' \| 'locked' \| 'error' }` |
| `create(email => …, password => …, name => …, groups => […], lang => …, invite => 1, active => 0, verified => 1)` | `{ ok => 1, uid => … }`, nebo `{ error => 'email' \| 'password' \| 'name' \| 'groups' \| 'exists' \| 'error' }` — založení účtu z kódu; platí i s vypnutou registrací a bez limitu |
| `conf($klic)` | hodnota klíče sekce `accounts` (s výchozí hodnotou) |

**Hash účtu:** `uid`, `email`, `name`, `groups` (pole), `lang`, `active`, `email_verified`,
`last_login`, `has_password`. Hash hesla ani otisk odkazu v něm nejsou.

**Co služba zaručuje:**

- Heslo se ukládá jen jako hash (`$USER->hashPassword`) a ověřuje `$USER->verifyPassword` — i pro
  neznámý, vypnutý a bezheslový účet (s `undef` místo hashe), takže doba odpovědi účet neprozradí.
  Hash, který neodpovídá dnešnímu nastavení, se po přihlášení přepíše. Nové heslo musí projít pravidlem
  `is_password`.
- Přihlášení vymění id session (cookie podstrčená před přihlášením přestává platit), odhlášení session
  zruší, změna a obnova hesla ukončí ostatní session účtu.
- Limity počítá služba `Throttle`: neúspěšná přihlášení na dvojici e-mail + adresa klienta
  (`login_limit`, úspěch počítadlo nuluje) a na adresu klienta přes všechny účty (`login_ip_limit`),
  žádosti o odkaz na heslo a zvlášť e-maily z opakované registrace na jednu adresu (`reset_limit`),
  registrace z jedné adresy klienta (`register_limit`), špatná hesla při změně hesla a při potvrzení
  e-mailu na účet (`login_limit`). Zamčený klíč heslo vůbec neověřuje. Zámek přihlášení je vázaný na
  dvojici e-mail + adresa klienta, takže cizí špatné pokusy majiteli účet nezamknou.
- Přihlášení, žádost o nové heslo ani registrace (s potvrzováním e-mailu) neprozradí, jestli adresa účet
  má: odpověď i e-maily ve frontě se pro neznámou adresu liší jen tím, že žádný e-mail neodejde.
- Odkaz z e-mailu je 32 náhodných bajtů. V databázi je jen jeho otisk SHA-256, platí jednou a jen
  po dobu z konfigurace; účet má nejvýš jeden platný odkaz. Odkaz se spotřebuje jedním příkazem `UPDATE`
  s podmínkou na otisk — ze souběžných použití uspěje právě jedno.
- Adresa v e-mailu se skládá z `http.base_url` (a `http.base_scheme`, `http.http_host_path`), nikdy
  z hlavičky `Host` requestu. Bez `http.base_url` e-mail neodejde a v logu je `[E]`.
- Hesla ani odkazy se nelogují.

**Meze, se kterými je třeba počítat:**

- Zámek celého účtu služba nemá — špatné pokusy z jiné adresy by jím šly majiteli účet zamknout.
  Útočníka, který střídá adresy, tak omezuje jen limit na adresu; na webu za proxy musí být
  `REMOTE_ADDR` adresa klienta.
- S `accounts.verify_email => 0` registrace obsazené adresy hlásí chybu, takže prozradí, že adresa účet má.
- Přihlášení ověřené těsně před souběžnou obnovou hesla si novou session ponechá: obnova ukončí
  session, které v tu chvíli existují.
- Jméno účtu a jeho skupiny v šablonách tiskni přes `| html` jako každou hodnotu z databáze.

Časy v tabulce `account` (`email_verified`, `token_expire`, `last_login`) jsou v UTC z hodin aplikace.

### Konfigurace `accounts`

Všechny klíče jsou nepovinné.

| Klíč | Výchozí | Význam |
| --- | --- | --- |
| `registration` | `0` | 1 = návštěvník si smí založit účet sám; 0 = účty zakládá jen kód webu (`create`), formulář registrace odpovídá 404 |
| `verify_email` | `1` | 1 = účet z registrace se přihlásí až po potvrzení e-mailu |
| `reset_minutes` | `60` | platnost odkazu na nové heslo |
| `verify_hours` | `48` | platnost odkazu na potvrzení e-mailu a pozvánky |
| `login_limit`, `login_window` | `5`, `900` | neúspěšná přihlášení na dvojici e-mail + adresa klienta za okno v sekundách |
| `login_ip_limit`, `login_ip_window` | `20`, `900` | neúspěšná přihlášení z jedné adresy klienta přes všechny účty |
| `reset_limit`, `reset_window` | `3`, `3600` | žádosti o odkaz na nové heslo pro jednu adresu; okno není delší než platnost odkazu (`reset_minutes`), takže po dobu zámku má majitel ve schránce platný odkaz. Stejný limit, počítaný zvlášť, mají e-maily vyvolané registrací adresy, která účet už má |
| `register_limit`, `register_window` | `5`, `3600` | registrace z jedné adresy klienta |
| `group` | `"user"` | skupina každého přihlášeného účtu (`""` = žádná) |
| `page` | `"account"` | stránka, na kterou vedou odkazy v e-mailech |
| `home` | `"default"` | stránka, na kterou stránka `account` přesměruje po přihlášení |
| `email_from` | `""` | odesílatel e-mailů (prázdná hodnota = `email.from`, `web.email_from`, `web.company_email`, `web.email_admin`) |

Limit podle adresy klienta předpokládá, že `REMOTE_ADDR` je adresa klienta (za proxy `real_ip`), a web
ve více kontejnerech počítadlo v databázi (`throttle.storage => "db"`).

### Napojení služby `UserAccount`

Stránky dál injektují `Service_UserAccount`; ta si přihlášený účet bere ze služby `Accounts`. Ve
`Services/UserAccount/UserAccount.pm` z kostry:

1. řádek proměnných: `my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $SESSION, $ACCOUNTS);`
2. injektor za `Service_Session`:

   ```perl
   =head2 B<[Private] Service_Accounts($service)>

       Injektaz sluzby Accounts (vola loader): prihlaseny ucet.

   =cut

   sub Service_Accounts {
       my ($self, $input) = @_;
       $ACCOUNTS = $input;
   }
   ```

3. v `newRequest` za `$self->{'group'} = {};` (místo komentáře `# TODO prihlaseni: …`):

   ```perl
       # prihlaseny ucet: Services::Accounts ho nacte podle sloupce uid session a nastavi $USER uid a skupiny
       my $account = $ACCOUNTS->current();
       if ($account) {
           $self->{'account'} = $account;
           $self->{'group'}->{$_} = 1 foreach (grep { length($_) } ($ACCOUNTS->conf('group'), @{$account->{'groups'}}));
       }
   ```

4. v mrtvém bloku `KOMODO`: `require Services::Accounts::Accounts;` a `$ACCOUNTS = new Services::Accounts::Accounts;`

Stránka, která službu injektuje jako `$USER` (`sub Service_UserAccount { my ($self, $input) = @_; $USER = $input; }`),
pak z `$USER->getAccount()` dostane hash účtu (prázdný hash, když nikdo přihlášen není) a z `getGroup()`
jeho skupiny. Hodnoty platí pro stav na začátku requestu: akce, která sama přihlašuje nebo odhlašuje,
po změně přesměruje.

### Tabulky

Kroky pro `conf/<profil>.dbversion` (čísla navazují na poslední krok webu; u webu z kostry je
`session` krok 1 a `throttle` krok 2, v PostgreSQL 2 a 3).

MariaDB a MySQL:

```perl
    3 => "
        CREATE TABLE `mailqueue` (
          `mid` int unsigned NOT NULL AUTO_INCREMENT,
          `mailfrom` varchar(256) NOT NULL,
          `mailto` text NOT NULL,
          `cc` text DEFAULT NULL,
          `bcc` text DEFAULT NULL,
          `replyto` text DEFAULT NULL,
          `returnpath` varchar(256) DEFAULT NULL,
          `errorto` varchar(256) DEFAULT NULL,
          `subject` text NOT NULL,
          `text` mediumtext NOT NULL,
          `textalt` mediumtext DEFAULT NULL,
          `attachment` mediumblob DEFAULT NULL,
          `sendstatus` enum ('Y', 'N', 'E') NOT NULL DEFAULT 'N',
          `started` datetime NOT NULL DEFAULT CURRENT_TIMESTAMP,
          `updated` timestamp NULL DEFAULT NULL ON UPDATE CURRENT_TIMESTAMP,
          `created` timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP,
          PRIMARY KEY (`mid`),
          KEY `sendstatus` (`sendstatus`)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb3 COLLATE=utf8mb3_czech_ci;
    ",
    4 => "
        CREATE TABLE `account` (
          `uid` int unsigned NOT NULL AUTO_INCREMENT,
          `email` varchar(254) NOT NULL,
          `password_hash` varchar(255) DEFAULT NULL,
          `name` varchar(120) DEFAULT NULL,
          `groups` varchar(255) DEFAULT NULL,
          `active` tinyint(1) NOT NULL DEFAULT 1,
          `email_verified` datetime DEFAULT NULL,
          `token_hash` char(64) DEFAULT NULL,
          `token_type` varchar(16) DEFAULT NULL,
          `token_expire` datetime DEFAULT NULL,
          `lang` varchar(32) DEFAULT NULL,
          `last_login` datetime DEFAULT NULL,
          `updated` timestamp NULL DEFAULT NULL ON UPDATE CURRENT_TIMESTAMP,
          `created` timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP,
          PRIMARY KEY (`uid`),
          UNIQUE KEY `email` (`email`),
          KEY `token_hash` (`token_hash`)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb3 COLLATE=utf8mb3_czech_ci;
    ",
    5 => "ALTER TABLE `session` ADD COLUMN `uid` int unsigned DEFAULT NULL, ADD KEY `uid` (`uid`);",
```

PostgreSQL:

```perl
    4 => "
        CREATE TABLE mailqueue (
            mid         SERIAL        NOT NULL PRIMARY KEY,
            mailfrom    VARCHAR(256)  NOT NULL,
            mailto      TEXT          NOT NULL,
            cc          TEXT          NULL,
            bcc         TEXT          NULL,
            replyto     VARCHAR(256)  NULL,
            returnpath  VARCHAR(256)  NULL,
            errorto     VARCHAR(256)  NULL,
            subject     TEXT          NOT NULL,
            text        TEXT          NOT NULL,
            textalt     TEXT          NULL,
            attachment  BYTEA         NULL,
            sendstatus  VARCHAR(1)    NOT NULL DEFAULT 'N',
            started     TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
            updated     TIMESTAMP WITH TIME ZONE NULL,
            created     TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW()
        );
    ",
    5 => "
        CREATE TABLE account (
            uid             SERIAL        NOT NULL PRIMARY KEY,
            email           VARCHAR(254)  NOT NULL,
            password_hash   VARCHAR(255)  NULL,
            name            VARCHAR(120)  NULL,
            groups          VARCHAR(255)  NULL,
            active          BOOLEAN       NOT NULL DEFAULT TRUE,
            email_verified  TIMESTAMP     NULL,
            token_hash      CHAR(64)      NULL,
            token_type      VARCHAR(16)   NULL,
            token_expire    TIMESTAMP     NULL,
            lang            VARCHAR(32)   NULL,
            last_login      TIMESTAMP     NULL,
            updated         TIMESTAMP WITH TIME ZONE NULL,
            created         TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
            CONSTRAINT account_email_key UNIQUE (email)
        );
    ",
    6 => "CREATE INDEX account_token_hash_idx ON account (token_hash);",
    7 => "ALTER TABLE session ADD COLUMN uid INT NULL;",
    8 => "CREATE INDEX session_uid_idx ON session (uid);",
```

Web, který tabulku `mailqueue` už má, její krok vynechá. E-mail účtu je v tabulce malými písmeny
a jedinečný; sloupec `session.uid` je obyčejný sloupec session (`$SESSION->getValue('uid')`).

## Přihlášení přes jinou službu

Web s [účty](#účty) může nabídnout přihlášení účtem, který návštěvník už má jinde (federované přihlášení, protokol
OAuth 2.0 / OpenID Connect). Engine zná služby Google, Seznam, Facebook, Microsoft, mojeID a LinkedIn:

| Modul | Co dělá |
| --- | --- |
| entita `Identity` | tabulka `account_identity` — propojení účtu s uživatelem služby |
| služba `Identity` | komunikace se službou, nalezení nebo založení účtu, ověření e-mailu kódem, propojení a odpojení |
| stránka `identity` | odeslání ke službě, návrat od ní a formulář pro ověření e-mailu (`?page=identity`) |

Tlačítka služeb ukáže stránka `account` sama u přihlášení a registrace, přihlášenému vypíše propojené služby.

### Zapnutí přihlášení přes službu

[Čtvrtá varianta kostry](23-kostra-webu.md#4-web-s-přihlášením-přes-jinou-službu) má všechno hotové. Existující web s účty
podle ní doplní:

1. moduly enginu: stránku `identity`, služby `Http` a `Identity`, entitu `Identity`,
2. sekci `identity` s klíči `<služba>_id` a `<služba>_secret` — proměnná `PWE_CONF_identity_…` přepíše jen klíč, který
   v konfiguraci je,
3. cestu pro návratovou adresu v `http.routes`; Microsoft adresu s parametry (`?page=…`) u osobních účtů nepřijme,
4. servery služeb ve `form-action` politiky `http.csp` — přihlášení začíná formulářem, který na ně přesměruje,
5. `code` a `state` v `log.mask_params`, ať se jednorázové kódy nezapisují do logu,
6. tabulku `account_identity` a sloupec `session.login_flow` v migraci.

Navíc musí být `http.cookie_samesite` `Lax` (výchozí) — se `Strict` by prohlížeč při návratu od služby cookie neposlal
— a `http.base_url` se schématem, protože se z něj skládá návratová adresa.

### Registrace u služby

U každé služby zaregistruj aplikaci typu web s návratovou adresou `<http.base_url>/login/<služba>/callback` (podle cesty
v `http.routes`). Musí souhlasit na znak. Získané id a secret patří do konfigurace; bez nich se služba nenabídne.

| `<služba>` | Kde | Poznámka |
| --- | --- | --- |
| `google` | [Google Cloud Console](https://console.cloud.google.com/auth/clients) | rozsahy `openid`, `email`, `profile` |
| `seznam` | [Vývojáři Seznam.cz](https://vyvojari.seznam.cz/oauth/admin) | zdarma, aktivaci schvaluje Seznam |
| `facebook` | [Meta for Developers](https://developers.facebook.com/apps/) | produkt Facebook Login, režim Live, Advanced Access pro `email` a `public_profile` |
| `microsoft` | [Microsoft Entra](https://entra.microsoft.com/), App registrations | firemní i osobní účty; secret má omezenou platnost |
| `mojeid` | [správa služeb mojeID](https://mojeid.cz/consumer_admin/) | bezplatná varianta má omezený přístup, plný je na smlouvu |
| `linkedin` | [LinkedIn Developers](https://www.linkedin.com/developers/apps) | produkt Sign In with LinkedIn using OpenID Connect |

Microsoft a Seznam nepřijmou adresu `http://127.0.0.1`; ve vývoji nastav `http.base_url` na `http://localhost:7778`.

### Jak se najde účet

- Podle neměnného id uživatele u služby, nikdy jen podle e-mailu. Změna e-mailu u služby přihlášení neovlivní.
- Při prvním přihlášení se služba propojí s účtem stejného e-mailu, jinak vznikne nový účet bez hesla (jen
  s `accounts.registration => 1`). E-mail musí být ověřený: u Googlu, mojeID a LinkedInu to říká služba v odpovědi,
  u Seznamu platí vždy. U Facebooku a Microsoftu, a když služba ověřený e-mail nepředá, ho návštěvník jednou potvrdí
  osmimístným kódem ze zprávy. Kód platí 15 minut a 5 pokusů, na jednu adresu jdou nejvýš 3 za hodinu.
- Jméno účtu, který žádné nemá, se doplní od služby při přihlášení i propojení. Seznam posílá jméno jen tehdy, když ho
  má uživatel vyplněné ve svém účtu; s `log.loglevel => 3` je v logu `Identity: seznam neposlal jmeno uzivatele`.
- Účet se skupinou (správce) se sám nepropojí. Správce se přihlásí heslem a službu propojí na stránce účtu.
- Účet, jehož e-mail dosud nikdo nepotvrdil, mohl založit někdo cizí: při převzetí přijde o heslo, propojené služby
  i přihlášené session.
- Odpojit nejde poslední službu účtu bez hesla. Heslo si jeho majitel nastaví přes „Zapomenuté heslo“.

Tokeny služeb se neukládají. Přihlášení je vázané na session hodnotou `state`, u Googlu a Microsoftu i PKCE.

### Služba `Identity`

| Volání | Vrací |
| --- | --- |
| `providers()` | nabízené služby `[{ id, name, icon }]` |
| `overview()` | služby přihlášeného účtu `[{ id, name, icon, linked, available }]` — pro vlastní stránku účtu |
| `callbackUrl($služba)` | návratová adresa, kterou je potřeba u služby zaregistrovat |
| `begin($služba)` | adresa, na kterou návštěvníka přesměrovat, nebo `undef` |
| `finish($služba, $state, $code)` | `{ ok => 'login' \| 'linked' \| 'email' }` (`email` = chybí ověřený e-mail), nebo `{ error => … }` |
| `pending()`, `sendCode($email)`, `confirmCode($kód)` | ověření e-mailu kódem |
| `removeLink($služba)` | `{ ok => 1 }`, nebo `{ error => 'last' \| 'login' \| 'error' }` |
| `addProvider($id, name => …, authorize => …, token => …, userinfo => …, scope => …, fields => […])` | 1 / 0; další služba, například firemní server OpenID Connect |

Další službu přidá služba webu ve svém injektoru:

```perl
sub Service_Identity {
    my ($self, $identity) = @_;
    $identity->addProvider('firma',
        name      => 'Firemní účet',
        authorize => 'https://sso.example.cz/authorize',
        token     => 'https://sso.example.cz/token',
        userinfo  => 'https://sso.example.cz/userinfo',
        scope     => 'openid email profile',
        fields    => ['sub', 'email', 'name'],       # pole s id, e-mailem a jmenem v odpovedi userinfo
        verified  => 'email_verified',               # pole, ktere rika, ze je e-mail overeny
        pkce      => 1,
    );
}
```

K ní patří klíče `firma_id` a `firma_secret` v sekci `identity` a její server ve `form-action`.

### Vlastní vzhled a texty

Web přepíše stejnojmenným souborem v `Pages/identity/` šablony `buttons.html` (tlačítka), `list.html` (propojené
služby), `main.html` (ověření e-mailu) a `email.html` (zpráva s kódem; proměnné `code`, `provider`, `minutes`). Jakmile
web adresář `Pages/identity/` má, bere z něj i texty: zkopíruj do něj `rb.tmpl` a `rb_<LANG>.tmpl` každého dalšího
jazyka z enginu a uprav je. Vlastní stránka účtu použije `overview()` a v `identity.page` má svůj název, aby se na ni
návštěvník po propojení a odpojení vrátil.

## Content-Security-Policy a HSTS

Dvě hlavičky, které prohlížeči říkají, odkud smí stránka načítat obsah a že web běží jen přes HTTPS,
posílá engine podle sekce `http`. Výchozí hodnota enginu je neposílat nic (web bez těchto klíčů
se nemění); web z kostry má obě nastavené.

| Klíč | Hlavička | Kdy se posílá |
| --- | --- | --- |
| `http.csp` | `Content-Security-Policy` | s každou odpovědí z `printHttpHeader` |
| `http.csp_report_only => 1` | `Content-Security-Policy-Report-Only` místo předchozí | prohlížeč porušení jen hlásí do konzole, nic neblokuje |
| `http.hsts` | `Strict-Transport-Security` | jen v odpovědi na request přes HTTPS (webserver předal `HTTPS=on`) |

Politika z kostry:

```text
default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; font-src 'self';
object-src 'none'; base-uri 'self'; form-action 'self'; frame-ancestors 'self'
```

- Povoluje jen zdroje z vlastního webu. **Skript, styl, písmo, obrázek nebo rámec z jiné adresy**
  (CDN, mapy, analytika, video) prohlížeč zablokuje a do konzole napíše `Refused to load …` —
  adresu doplň do příslušné direktivy (`script-src 'self' https://cdn.example.com`).
  Formulář odesílaný na cizí adresu (platební brána) potřebuje adresu v `form-action`.
- **Skript ani styl napsaný přímo ve stránce prohlížeč nepoužije** — politika neobsahuje
  `'unsafe-inline'`. Skript, který se do stránky dostal hodnotou vytištěnou bez `| html` (XSS), se
  proto nespustí. Escapování výstupu tím nekončí: vložit do stránky cizí HTML (podvržený formulář,
  odkaz) politika nezabrání. Jak se stránka píše bez vloženého skriptu, je
  [níže](#stránka-bez-vloženého-skriptu-a-stylu).
- `eval` a `new Function` politika nepovoluje (`'unsafe-eval'` v ní není); jQuery 4, Bootstrap 5
  ani `pwe.js` je nepotřebují.
- Jedna akce smí politiku pro svou odpověď změnit nebo vypnout:
  `$WEB->printHttpHeader(headers => { 'Content-Security-Policy' => "default-src 'none'" })`; hodnota
  `undef` hlavičku neposílá. Šablony enginu se řídí politikou z konfigurace (`http.csp`), ne hlavičkou
  jedné odpovědi — politika jedné akce má být stejně přísná nebo přísnější.
- `http.hsts` (kostra `max-age=31536000`): prohlížeč si rok pamatuje, že web smí otevírat jen přes
  HTTPS. Přes HTTP se hlavička neposílá — ve vývojovém stacku ji proto neuvidíš. `includeSubDomains`
  a `preload` přidej, jen když přes HTTPS běží i všechny subdomény; vrátit to jde až po vypršení
  `max-age`.
- K souborům, které webserver vydává sám (`assets/`, `static/`), přidává hlavičky webserver
  ([17 — Nasazení](17-nasazeni.md#nginx)).

### Stránka bez vloženého skriptu a stylu

S politikou kostry prohlížeč přeskočí blok `<script>…</script>` bez `src`, atributy `onclick`,
`onsubmit`, `onchange` a ostatní `on…`, adresu `javascript:`, blok `<style>` i atribut `style="…"`
a do konzole napíše `Refused to execute inline script …` nebo `Refused to apply inline style …`.
Chování se proto zapíná atributy `data-pwe-*`, které obsluhuje `pwe.js`
([10 — AJAX](10-ajax.md#atributy-data-pwe-)), a vlastní kód patří do souboru:

| Místo | Piš |
| --- | --- |
| `<script>…</script>` ve stránce | soubor webu `static/js/web.js` načtený v layoutu: `<script src="[% web_root \| html %]static/js/web.js"></script>` |
| `onclick="replaceHTML(…)"` | `[% INCLUDE templates/href.tmpl href=adresa ajaxjson=1 %]` — dá atribut `data-pwe-ajax` |
| `AjaxFormAppender($("#formular"))` ve stránce | atribut `data-pwe-ajaxform` na formuláři |
| `onsubmit="return confirm('…')"`, `onclick="return confirm('…')"` | `data-pwe-confirm="[% rb.confirm_remove \| html %]"` na formuláři, odkazu nebo tlačítku |
| `onchange="this.form.submit()"` | `data-pwe-autosubmit` na poli formuláře |
| hodnota ze serveru pro skript | atribut `data-*` (`data-id="[% t.id \| html %]"`), strukturu datovým blokem `<script type="application/json" id="data">[% data.json %]</script>` — skript ze souboru ji přečte `JSON.parse(document.getElementById('data').textContent)` |
| skript uvnitř odpovědi AJAXu | posluchač události `pwe:content` v souboru skriptu ([10](10-ajax.md#atributy-data-pwe-)) |
| `style="…"`, `<style>` | třída v `static/css/site.css`; hodnotu, kterou zná až skript (šířka, poloha), nastavuje skript ze souboru přes `element.style` nebo `.css()` — to politika dovoluje |

Šablony a skripty enginu žádný vložený skript ani styl nemají. Dvě šablony volí výstup podle politiky
webu, aby se web bez přísné politiky nezměnil: `templates/href.tmpl` dává atributy `data-pwe-*`, když
politika skript ve stránce nedovoluje (jinak `onclick`), a `templates/niceprice.tmpl` třídu
`pwe-currency` místo atributu `style` (pravidlo `.pwe-currency { text-transform: none !important; }`
má `static/css/site.css` z kostry). Rozhoduje `$WEB->cspStrict()`, v šabloně proměnné `csp_strict`
(skripty) a `csp_strict_style` (styly): 1, když direktiva `script-src`, resp. `style-src` (jinak
`default-src`) v `http.csp` nemá `'unsafe-inline'`, nebo ho ruší `nonce`, hash či `'strict-dynamic'`;
bez politiky 0. Vlastní šablona je smí použít stejně (`[% IF csp_strict %]`).

`make check` u webu s takovou politikou vypíše každé místo šablon webu, které prohlížeč přeskočí
(`WARN skript vlozeny do stranky: Pages/x/main.html:12 (blok <script>), …`, stejně `styl vlozeny do
stranky`).

### Přechod existujícího webu na politiku bez `'unsafe-inline'`

1. Nasaď engine 3.2.0 nebo novější a do odkazů na `pwe.js` a `ajaxprogress.js` v layoutu doplň
   `?v=[% start_time | uri | html %]` — prohlížeč se starší kopií `pwe.js` v cache atributy
   `data-pwe-*` neobslouží.
2. Nastav novou politiku a `http.csp_report_only => 1`: prohlížeč nic neblokuje, porušení jen píše do
   konzole. Šablony enginu už dávají atributy `data-pwe-*`.
3. Najdi skripty, obsluhu událostí a styly napsané v šablonách
   (`grep -rnE '<script>|<style|style="|on(click|submit|change)=' Pages Sites templates`) a oprav je podle
   tabulky výše. Výraz JavaScriptu v parametru
   `src` nebo `dst` šablony `href.tmpl` nahraď selektorem (`dst="#cil"`); výraz `$('#cil')` s jedním
   selektorem šablona převede sama, jiný výraz zůstane v `onclick` a prohlížeč ho nespustí.
4. Projdi web s otevřenou konzolí (i stránky po přihlášení, AJAX a chybové stavy). Bez hlášení
   přepni `csp_report_only` na `0`.

Ověřeno ve skutečném prohlížeči (headless Chromium): weby ukázek, web z tutoriálu a kostra
webu s účty nehlásí s politikou kostry žádné porušení — stránky, AJAX odkazy,
formuláře, atributy `data-pwe-confirm` a `data-pwe-autosubmit`, lišta souhlasu s cookies, registrace,
přihlášení a změna hesla, řazení a stránkování tabulek ani rámec stránky `responsive`. Žádná stránka
neposílá skript, obsluhu události ani styl přímo ve stránce.

## Souhlas s cookies

Cookie session (`http.cookie_name`) je nezbytná pro přihlášení, košík a ochranu proti CSRF — souhlas
nepotřebuje. Pro měření návštěvnosti a skripty třetích stran má engine lištu souhlasu, proměnnou šablon
`consent` a `$WEB->hasConsent('analytics')`; popis je v
[06 — Souhlas s cookies](06-sablony-a-i18n.md#souhlas-s-cookies-templatescookie_consenthtml). Cookie
s volbou (`pwe_consent`) nemá `HttpOnly`, protože ji zapisuje a čte JavaScript; nenese nic než verzi
a názvy povolených kategorií.

## Bezpečnostní poznámky

- Heslo nikdy do gitu a nikdy otevřené: do konfigurace patří jen hash (`make hash`), v provozu
  `PWE_CONF_web_admin_password_hash` (heslo k databázi `PWE_CONF_dbi_db1_password`) v prostředí
  kontejneru ([17 — Nasazení](17-nasazeni.md)).
- Akce, která ověřuje heslo, posílá e-mail nebo jinak stojí prostředky, má mít limit pokusů
  (atribut `throttle`, [04 — Stránky](04-stranky.md#throttle--limit-počtu-volání)).
- **Vývojový režim (`pwe.development`) je ve výchozím stavu vypnutý** a v provozu vypnutý zůstává:
  kostra má v `conf/web.conf` `development => 0` a `Dockerfile` webu zapéká
  `PWE_CONF_pwe_development=0`. Zapnutý režim znamená, že služba `UserAccount` z kostry (i ukázková
  služba enginu) dává skupinu `admin` **každému návštěvníkovi** a layout zobrazuje DataDump s obsahem
  proměnných šablon — tutoriál tuto zkratku nahrazuje přihlášením. Pro vývoj ho zapni jen lokálně
  (`PWE_CONF_pwe_development=1` v `conf/local.env`). Přepínač se čte přísně: zapíná ho jen `1`, `true`,
  `yes`, `on`; hodnoty `false`, `off`, `no` ani prázdný řetězec ho nezapnou.
- Vlastní službu `UserAccount` ve webu má mít každý web (kostra ji obsahuje). Ukázková služba
  enginu `Services/UserAccount` (přes `pwe.core_services`) žádné přihlášení nemá.
- Session fixation: po přihlášení vždy `$SESSION->regenerate()` (resp. `$USER->regenerateSid()`
  bez DB), při odhlášení `destroySession()`, viz výše; engine přijme jen cookie přesného tvaru
  `C0`/`C1` + 32 hex a s `pwe.session_strict => 1` jen id, které sám vydal.
- CSRF: formuláře s POST nesou `templates/csrf.html`, akce měnící data mají `method => ['POST']`
  a web má `http.csrf_check => 1` ([CSRF](#csrf)).
- **Hlavičky odpovědi.** Engine ke každé odpovědi přidává `X-Content-Type-Options: nosniff`,
  `X-Frame-Options: SAMEORIGIN` a `Referrer-Policy: strict-origin-when-cross-origin`
  (`http.security_headers`; vlastní hash sadu nahradí celou, `{}` ji vypne). `Content-Security-Policy`
  posílá podle `http.csp` a `Strict-Transport-Security` podle `http.hsts` — kostra oba klíče
  nastavuje, bez nich engine tyto hlavičky neposílá
  ([Content-Security-Policy a HSTS](#content-security-policy-a-hsts)).
- Výstup uživatelských dat escapuj (`| html`), vstup validuj deklarativně ([05](05-validace.md)).
- **Nahrané soubory jsou cizí obsah.** `saveUploadFile` je ukládá do `pwe.upload_dir`; omez u něj
  vždy přípony, velikost a počet souborů (volby `ext`, `max_size`, `max_files`; soubory se
  spustitelnou příponou a s tečkou na začátku odmítá sám — [13 §2](13-cookbook.md#2-upload-souboru)).
  Soubory pak servíruje webserver ze **stejného původu** jako
  web: konfigurace nginx [vývojového stacku](24-prostredi-webu.md#nginx) proto z `/uploadfile/`
  posílá jako obsah jen obrázky a PDF, vše ostatní (HTML, SVG, skripty) jako přílohu ke stažení
  s `X-Content-Type-Options: nosniff` — stejné pravidlo si přenes do vlastní konfigurace webserveru
  ([17 — Nasazení](17-nasazeni.md#nginx)). Klíče `pwe.assets_dir`/`assets_browse_dir` řídí jen
  servírování a výpis adresáře **enginem** (`systemPage`); webserver, který soubory vydává sám, je
  nečte. Servíruje-li nahrané soubory engine, posílá aktivní typy (HTML, SVG, XML, JavaScript)
  z adresářů `pwe.assets_untrusted_dir` (výchozí `pwe.upload_dir`) jen jako přílohu. Nahrávání je ve
  webu z kostry vypnuté (`pwe.cgi_disableupload => 1`) a `uploadfile/` v `assets_dir` není.
- Přístup k `.pm`, `.conf`, `.tmpl` chrání webserver (nginx servíruje jen `assets/`, `static/`
  a `uploadfile/`; pod Apachem `.htaccess` webu povoluje jen tyto cesty), engine servíruje jen cesty
  z `pwe.assets_dir`/`assets_file` a odmítá `..`.
