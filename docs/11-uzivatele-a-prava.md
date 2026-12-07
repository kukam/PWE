# 11 — Uživatelé, session a práva

Engine sám neřeší účty ani hesla. Dává k dispozici tři stavební kameny: **session cookie**
(identita prohlížeče), **skupiny** (role, podle kterých se povolují akce stránek) a **úložiště
stavu mezi requesty** (opts soubor, nebo DB session). Přihlášení je pak malá služba webu,
kterou tato kapitola popisuje — tutoriál ji obsahuje celou a ověřenou.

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
  podstrčené `C0ABC`) engine zahodí a vygeneruje nové sid — útočník tak nemůže oběti vnutit sid,
  které si sám vymyslel.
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

Kontrolu dělá engine před akcí: při `http.csrf_check = 1` (hodnota z generátoru; výchozí hodnota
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
poslední změny; výchozí hodnota enginu 0 = bez expirace, generátor zapisuje 48): starší soubor se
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

Vygenerovaný vzhled webu s DB ukládá messenger do session, web bez DB do opts — obojí
transparentně přes `$WEB->setMessenger`.

## Služba účtu (`Services/UserAccount`)

Generátor vytvoří ve webu vlastní `Services/UserAccount/UserAccount.pm`, která v `newRequest`
načte session a **jen** ve vývojovém režimu (`pwe.development = 1`; výchozí je 0) dá každému skupinu
`admin` — zkratka pro vývoj stránek s právy, než web dostane přihlášení.
Stránky ji injektují do `$USER`:

```perl
sub Service_UserAccount { my ($self, $input) = @_; $USER = $input; }
```

Proč do `$USER`: služba deleguje neznámé metody na `Session` a ta na `Libs::User`, takže
`$USER->getParam`, `getSid`, `setLanguage` fungují beze změny a navíc jsou k dispozici
`getAccount`, `getSession`, `login`, `logout`. Vzhled si ji injektuje také (`Service_UserAccount`)
a z `getAccount()` plní proměnnou `account` pro menu.

### `getValue` a jazyk přes službu účtu

`Services::Session::getValue($klic, $default)` čte sloupce session a má jinou signaturu než
`Libs::User::getValue($klic, $podklic, $default)`. Protože `$USER` ve stránce je služba účtu, která přes
`AUTOLOAD` deleguje na `Session`, nefunguje ve stránce `$USER->getValue("language", undef, "CZE")`. Služba
webu proto definuje vlastní `getLanguage()` (čte `Libs::User`) a případně `getValue` se sémantikou
`Libs::User`. `Libs::User::setLanguage` jazyk sama **neukládá** do DB session — u webu s DB ho zapisuje
služba účtu (`$SESSION->setValue('lang', $lang)`), jak to dělá generovaná `setLanguage`.

## Hotový vzor přihlášení (tutoriál)

Tabulka `session` z generátoru má sloupec `admin enum('t','f')`. Přihlášení správce je pak:

1. `web.conf`, sekce `web`: `admin_login => 'admin'`, `admin_password => '…'` (v produkci
   přepsat proměnnou `PWE_CONF_web_admin_password`).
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
    my $conf_login    = $CONF->getValue("web", "admin_login", "admin");
    my $conf_password = $CONF->getValue("web", "admin_password", undef);
    return undef unless (defined($conf_password) and defined($login) and defined($password));
    return undef unless ($login eq $conf_login and $password eq $conf_password);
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
   CSRF se s novým sid změní sám. Heslo z konfigurace porovnávej raději
   `$VALIDATE->secure_compare($password, $conf_password)` než operátorem `eq`.

3. Stránka `prihlaseni` s akcemi `default` (formulář), `login` (`method => ['POST']`, `defined`
   login + password, po úspěchu `$WEB->redirect` s flash zprávou) a `logout` (také jen POST —
   odhlášení odkazem by šlo vyvolat z cizí stránky).
4. Chráněné akce: `$self->{'func'}->{'add'} = ['admin']`, v šablonách `[% IF group.admin %]`.

Po `make run` se přihlaste na `?page=prihlaseni&func=default` (admin / heslo z `web.conf`).

## Uživatelé v databázi (náčrt rozšíření)

Pro více účtů nahraď porovnání s konfigurací tabulkou (vzor, není součástí tutoriálového webu):

1. Migrace: `CREATE TABLE users (uid int unsigned NOT NULL AUTO_INCREMENT, login varchar(64) NOT NULL UNIQUE, password_hash char(64) NOT NULL, role varchar(32) NOT NULL DEFAULT 'user', active enum('t','f') NOT NULL DEFAULT 't', updated timestamp NULL DEFAULT NULL ON UPDATE CURRENT_TIMESTAMP, created timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP, PRIMARY KEY (uid))`
   a `ALTER TABLE session ADD COLUMN uid int unsigned NULL`.
2. Entita `User` (`make module TYPE=entity WEB=<web> NAME=User ARGS='--table users'`).
3. Ve službě účtu (`use Digest::SHA qw(sha256_hex);` — standardní modul Perlu je ve webu dovolený,
   zakázané je jen `use Libs::…`):
   ```perl
   sub login {
       my ($self, $login, $password) = @_;
       my $U = $ENTITIES->createEntityObject('User', {where => "login = ? AND active = 't'", conds => [$login]});
       return undef unless ($U->uid and $U->password_hash eq sha256_hex($password . $CONF->getValue("web", "password_salt", "")));
       $SESSION->regenerate();                 # nové sid po přihlášení
       $SESSION->setValue('uid', $U->uid);
       $USER->setUid($U->uid);                 # přihlášený bez potřebné skupiny pak dostane 403, ne 401
       $self->setAccountFromEntity($U);        # account = { uid, login, role }, addGroup($U->role)
       return 1;
   }
   ```
   a v `newRequest` načíst účet podle `$SESSION->getValue('uid')`.
4. Registraci/správu účtů řeší stránka s `unique => [{entity => 'Entities::User', primary => 'uid', parameters => ['login']}]`.

## Bezpečnostní poznámky

- Heslo nikdy do gitu: `PWE_CONF_web_admin_password` (nebo `PWE_CONF_dbi_db1_password` pro DB)
  v prostředí kontejneru ([17 — Nasazení](17-nasazeni.md)).
- **Vývojový režim (`pwe.development`) je ve výchozím stavu vypnutý** a v provozu vypnutý zůstává:
  generátor píše do `conf/web.conf` `development => 0` a `Dockerfile` webu zapéká
  `PWE_CONF_pwe_development=0`. Zapnutý režim znamená, že vygenerovaná služba `UserAccount` (i ukázková
  služba enginu) dává skupinu `admin` **každému návštěvníkovi** a layout zobrazuje DataDump s obsahem
  proměnných šablon — tutoriál tuto zkratku nahrazuje přihlášením. Pro vývoj ho zapni jen lokálně
  (`PWE_CONF_pwe_development=1` v `conf/local.env`). Přepínač se čte přísně: zapíná ho jen `1`, `true`,
  `yes`, `on`; hodnoty `false`, `off`, `no` ani prázdný řetězec ho nezapnou. `make check` na zapnutý
  režim v `conf/web.conf` upozorní.
- Vlastní službu `UserAccount` ve webu má mít každý web (generátor ji vytváří). Ukázková služba
  enginu `Services/UserAccount` (přes `pwe.core_services`) žádné přihlášení nemá.
- Session fixation: po přihlášení vždy `$SESSION->regenerate()` (resp. `$USER->regenerateSid()`
  bez DB), při odhlášení `destroySession()`, viz výše; engine přijme jen cookie přesného tvaru
  `C0`/`C1` + 32 hex.
- CSRF: formuláře s POST nesou `templates/csrf.html`, akce měnící data mají `method => ['POST']`
  a web má `http.csrf_check => 1` ([CSRF](#csrf)).
- **Hlavičky odpovědi.** Engine ke každé odpovědi přidává `X-Content-Type-Options: nosniff`,
  `X-Frame-Options: SAMEORIGIN` a `Referrer-Policy: strict-origin-when-cross-origin`
  (`http.security_headers`; vlastní hash sadu nahradí celou, `{}` ji vypne). `Content-Security-Policy`
  a `Strict-Transport-Security` si web doplní tamtéž nebo na webserveru.
- Výstup uživatelských dat escapuj (`| html`), vstup validuj deklarativně ([05](05-validace.md)).
- **Nahrané soubory jsou cizí obsah.** `saveUploadFile` je ukládá do `pwe.upload_dir`; omez u něj
  vždy přípony, velikost a počet souborů (volby `ext`, `max_size`, `max_files`; soubory se
  spustitelnou příponou a s tečkou na začátku odmítá sám — [13 §2](13-cookbook.md#2-upload-souboru)).
  Soubory pak servíruje webserver ze **stejného původu** jako
  web: dodaná konfigurace nginx (`docker-compose/docker-compose_nginx.conf`) proto z `/uploadfile/`
  posílá jako obsah jen obrázky a PDF, vše ostatní (HTML, SVG, skripty) jako přílohu ke stažení
  s `X-Content-Type-Options: nosniff` — stejné pravidlo si přenes do vlastní konfigurace webserveru
  ([17 — Nasazení](17-nasazeni.md#nginx-docker-composedocker-compose_nginxconf)). Klíče `pwe.assets_dir`/`assets_browse_dir` řídí jen
  servírování a výpis adresáře **enginem** (`systemPage`); webserver, který soubory vydává sám, je
  nečte. Servíruje-li nahrané soubory engine, posílá aktivní typy (HTML, SVG, XML, JavaScript)
  z adresářů `pwe.assets_untrusted_dir` (výchozí `pwe.upload_dir`) jen jako přílohu. Nahrávání je ve
  vygenerovaném webu vypnuté (`pwe.cgi_disableupload => 1`) a `uploadfile/` v `assets_dir` není.
- Přístup k `.pm`, `.conf`, `.tmpl` chrání webserver (nginx servíruje jen `assets/`, `static/`
  a `uploadfile/`; pod Apachem `.htaccess` webu povoluje jen tyto cesty), engine servíruje jen cesty
  z `pwe.assets_dir`/`assets_file` a odmítá `..`.
