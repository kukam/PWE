# 14 — API reference

Přehled veřejných metod objektů, které má kód webu k dispozici. Zdrojem pravdy je POD ve zdrojácích
enginu (v kontejneru `perldoc /PWE/Libs/Web.pm`); zde je výtah s tím, co stránky
a služby používají.
Signatury: `$x` skalár, `\@x` reference na pole, `%opt` seznam `klíč => hodnota`.

Jak se objekty dostanou do modulu ([04](04-stranky.md)):

| Proměnná | Třída | Stránka (`new`) | Služba / vzhled (`new`) | Entita (`new`) |
| --- | --- | --- | --- | --- |
| `$CONF` | `Libs::Config` | ano | ano | ano |
| `$LOG` | `Libs::Log` | ano | ano | ano |
| `$VALIDATE` | `Libs::Validate` | ano | ano | ano |
| `$DBI` | `Libs::MyDBI` | ano | ano | ano |
| `$ENTITIES` | `Libs::Entities` | ano | ano | — |
| `$USER` | `Libs::User` (ve stránce typicky nahrazen službou `UserAccount`) | ano | ano | ano |
| `$WEB` | `Libs::Web` (ve stránce nahrazen vzhledem přes `Site_X`) | ano | ano | ano |
| služby | `Services::X::X` | `Service_X` | `Service_X` | — |

Signatury konstruktorů se liší — při ručním psaní modulu je opiš přesně (úplné kostry:
[04](04-stranky.md#kostra), [07](07-vzhled-site.md#modul-vzhledu), [08](08-sluzby.md#kontrakt),
[09](09-databaze-a-entity.md#definice)):

```perl
# stránka: dostane předpřipravený $self, zapíše do něj atributy, bless a return
sub new { my ($class, $self, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_; … }
# služba a vzhled: $self si vytvoří sami
sub new { my ($class, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_; … }
# entita: bez $entities, navíc $opts (primární klíč nebo hash voleb)
sub new { my ($class, $conf, $log, $validate, $dbi, $user, $web, $opts) = @_; … }
```

## `$CONF` — `Libs::Config`

| Metoda | Popis |
| --- | --- |
| `getValue($sekce, $klic, $default)` | hodnota klíče; `undef` v konfiguraci = default, `0`/`''` se vrací; bez `$klic` celá sekce (hashref) |
| `getBool($sekce, $klic, $default)` | 1/0 — přepínač čtený přísně: zapnuto je jen `1`, `true`, `yes`, `on` (bez ohledu na velikost písmen), cokoli jiného 0; klíč bez hodnoty = default. Pro klíče nastavované z prostředí, kde je řetězec `false` v Perlu pravdivý |
| `getList($sekce, $klic, $default)` | pole (arrayref): pole z konfigurace beze změny, řetězec rozdělený čárkami s oříznutými mezerami a bez prázdných položek; klíč bez hodnoty = default, jinak `[]` |
| `requireValue($sekce, $klic)` | hodnota klíče; chybí-li nebo je prázdná, výjimka `Konfigurace: povinny klic <sekce>.<klic> neni nastaven (…)` |
| `checkRequired()` | text chyby s klíči z `pwe.require_conf`, které nemají hodnotu, nebo `undef`; engine volá při startu |
| `envNotes()` | pole poznámek k proměnným `PWE_CONF_*`, které engine nepoužil (klíč s hashem); engine je při startu zapíše do logu |
| `isDevelopment()` | 1/0 — vývojový režim (`pwe.development` čtené přísně: jen `1`, `true`, `yes`, `on`) |
| `isExistValue($sekce, $klic)` | 1/0 existence klíče (i s `undef`) |
| `getHome()`, `getCore()` | kořen webu (`pwe.home`) / kořen enginu (`pwe.core`, submodul `PWE/`) s koncovým lomítkem |
| `getRoots()` | seznam kořenů v pořadí hledání (web, engine) |
| `resolveFile($rel)`, `resolveDir($rel)` | kořen, ve kterém soubor/adresář existuje (web, pak engine), nebo `undef` |
| `getModuleRoots($typ)` | adresáře modulů `pages\|sites\|services\|entities` s povolenými názvy z `pwe.core_*` |
| `coreVersion()`, `checkCoreVersion()` | verze enginu, kontrola `pwe.require_core` |

## `$LOG` — `Libs::Log`

| Metoda | Popis |
| --- | --- |
| `error($msg)`, `warning($msg)`, `info($msg)`, `debug($msg)` | záznam `[E]`/`[W]`/`[I]`/`[D]` s balíčkem a řádkem volajícího; podle `log.loglevel` |
| `delay($key)`, `delay($key, $text)` | 1. volání uloží čas, 2. zapíše `[d]` s uplynulým časem a vrátí ho (jen při `log.log_delay`) |
| `getLogLevel()`, `setLogLevel($n)` | úroveň 0–4 |
| `setIP($ip)` | IP do záznamů (volá engine) |
| `audit($udalost, %pole)` | auditní záznam `[A]` — kdo, kdy a odkud provedl změnu: `$LOG->audit('order.delete', id => $id, reason => $duvod)`. Píše se při každé úrovni logu kromě 0 a bez ohledu na filtry balíčků (`log.audit => 0` ho vypíná); `uid` přihlášeného uživatele doplní sám, tajné hodnoty podle názvu pole jsou `***`. Vrací 1, když se zapsal ([16](16-ladeni.md#auditní-záznamy)) |
| `setUser($uid)` | id přihlášeného uživatele do auditních záznamů a do záznamů ve formátu JSON; volá ho `$USER->setUid`, na začátku requestu a při `destroySession` se nuluje |
| `request(%pole)` | záznam o obslouženém requestu (`Page printed : …`); volá engine na konci requestu |
| `setRequestId($id)`, `getRequestId()` | id requestu v záznamech logu (nastavuje engine z hlavičky `X-Request-Id`, jinak náhodné); `getRequestId()` se hodí do vlastních hlášení a odpovědí API |
| `mask($nazev, $hodnota)` | hodnota bezpečná pro log: `***` pro parametr s citlivým názvem (`pass`, `pwd`, `heslo`, `secret`, `token`, `csrf`, `authpw`, `api_key`, `cookie`, `authorization` + `log.mask_params`), jinak jeden řádek zkrácený na 120 znaků — `$LOG->info("login:" . $LOG->mask('login', $login))` |
| `sendErrorReport($typ, $kdo, $metoda, $chyba)` | e-mailový report (volají loadery; stejná chyba nejvýše jednou za `log.error_report_interval`). Z prostředí requestu obsahuje v plném znění jen proměnné popisující request; z `QUERY_STRING`, `REQUEST_URI` a `HTTP_REFERER` jen názvy parametrů a hodnoty `page`/`func`, z cookie jen názvy, ostatní `[skryto, N znaku]` (výjimky `log.error_report_env_allow`) |

Záznam logu je vždy **jeden řádek** tvaru `[čas] ip [pid:id requestu] [E|W|I|D|d|A] Balíček:řádek :: text`
— znaky nového řádku v textu se zapisují jako `\n`, řídicí znaky jako `\xNN`, délku omezuje
`log.max_line_length`. S `log.format => "json"` je každý záznam objekt JSON na jednom řádku
([16 — Ladění](16-ladeni.md#log)).

## `$VALIDATE` — `Libs::Validate`

| Metoda | Popis |
| --- | --- |
| `validate([$metoda, $klic_chyby, @args])` | spustí validátor; `undef` = OK, jinak `$klic_chyby` |
| `is_email($v)`, `is_language($v)`, `is_regx($v, $re)`, `isnot_regx($v, $re)`, `is_percent($v)`, `is_md5hex($v)`, `is_zipcode($v)` (z entit `is_zipcode($null, $v)`), `validate_decimal_vat($v)`, `escape_jsinjection($v)` | vlastní validátory enginu |
| `secure_compare($a, $b)` | porovnání v konstantním čase (1 / `undef`; `undef` a prázdný řetězec nesouhlasí nikdy) — tajné klíče, tokeny |
| `is_password($v, $min)` | nové heslo pro `hashPassword`: nejméně `$min` znaků (`pwe.password_min`, jinak 10), nejvýš 72 bajtů, bez řídicích znaků |
| `is_same($v, $ocekavana)`, `is_local_url($url)`, `is_utf8($v)` | řetězcová rovnost; místní adresa (pro návratové URL); platné UTF-8 |
| `escape_html($v)`, `escape_js($v)` | escapování hodnoty z kódu: do HTML (text i atribut) / do řetězcového literálu JavaScriptu |
| `is_integer`, `is_numeric`, `is_hex`, `is_oct`, `is_between($v,$min,$max)`, `is_greater_than($v,$n)`, `is_less_than($v,$n)`, `is_equal_to($v,$x)`, `is_even`, `is_odd`, `is_alphanumeric`, `is_printable` | z `Data::Validate` (v `rules`: `['is_between', 'err', 'parameter', 1, 99]`, meze včetně) |
| `is_int`, `is_tinyint`, `is_smallint`, `is_mediumint`, `is_bigint`, `is_float`, `is_double`, `is_decimal`, `is_char`, `is_varchar`, `is_enum`, `is_boolean`, `is_bit`, `is_binary`, `is_varbinary`, `is_tinyblob`, `is_date`, `is_datetime`, `is_timestamp` | z `Data::Validate::MySQL`. Datum má rok první (`2027-01-10`, `2027-1-5`, `20270110`, `2027-01-10 12:30:00`), ověřuje se i proti kalendáři a validátor vrací **normalizovaný řetězec** (`is_date` → `2027-01-10 00:00:00`, `is_datetime` → `2027-01-10 12:30:00`), ne vstup ([05](05-validace.md#vestavěné-validátory-libsvalidate)) |
| `is_sql_int($driver,$v,$unsigned)`, `is_sql_tinyint`, `is_sql_varchar($driver,$v,$size)`, `is_sql_enum($driver,$v,\@vals)`, `is_sql_decimal($driver,$v,$p,$s,$unsigned)`, `is_sql_boolean($driver,$v)` | typy podle driveru (používá DAO); `is_sql_boolean` jde volat i pod názvem `is_sql_boolen` |
| `is_psql_boolean($v)` | Postgres boolean |

Konvence: definovaná hodnota = OK, `undef` = chyba. Neznámá metoda → `die` (AUTOLOAD); při validaci
vstupu ho engine odchytí a request skončí kódem 500.
Podrobnosti a změny chování validátorů ve verzi 3.0.0 v [05 — Validace](05-validace.md#vestavěné-validátory-libsvalidate).

## `$USER` — `Libs::User`

Ve stránce je `$USER` obvykle služba `UserAccount`, která tyto metody deleguje a přidává své
(`login`, `logout`, `getAccount`, `getSession`, `getGroup`, `setLanguage`, `isLoggedIn`).

| Metoda | Popis |
| --- | --- |
| `getParam($k, $idx\|'all', $default)` | hodnota parametru (index, celé pole, nebo první) |
| `getParams()`, `getParamsList()` | hash `{ název => [hodnoty] }` / seznam názvů |
| `isdefinedParam($k)`, `existParam($k)` | neprázdný / přítomný |
| `setParameter($k, \@hodnoty)`, `setParameter($k, $v, $pos)` | přepsat parametr |
| `getLastParam($k, $idx, $default)`, `existLastParam($k)`, `existLastParams()` | parametry předchozího requestu (z opts) — jen s `pwe.opts_save_last => 1`, jinak vždy `$default` / nic |
| `getPage()`, `getFunc()`, `getActivePage()`, `setPage($p)`, `setFunc($f)` | aktuální stránka a akce |
| `getRequestMethod()` | metoda requestu velkými písmeny z `REQUEST_METHOD` (není-li v prostředí, parametr `request_method`, jinak `GET`) |
| `getJsonBody()` | tělo requestu `application/json` (i `application/…+json`; metody POST, PUT, PATCH) jako hash nebo pole — řetězce a klíče jsou bajty UTF-8, `true`/`false` = `1`/`0`, `null` = `undef`. `undef`, když request takové tělo nemá; nejvýš `pwe.json_max` bajtů a 32 úrovní vnoření. Převádí se jednou za request |
| `getJsonError()` | proč `getJsonBody()` vrátila `undef`: `type` (jiný `Content-Type`), `empty`, `too_large`, `invalid`; `''` = tělo je v pořádku |
| `getFieldErrors()`, `getFieldErrors($parametr)` | chyby validace requestu `{ parametr => [klíče chyb] }`, resp. pole klíčů jednoho parametru (prázdné = v pořádku) |
| `addFieldError($parametr, $klic)`, `setFieldErrors(\%chyby)` | přidá chybu k parametru (kontrola v kódu akce); `setFieldErrors` volá engine po validaci |
| `getSid()`, `getIP()`, `getUserAgent()`, `getCGI()` | session id, IP, User-Agent, objekt CGI |
| `isHttps()`, `isNewSid()` | request přišel přes HTTPS (`HTTPS` = `on`/`1`); sid vzniklo v tomto requestu |
| `isSessionless()`, `setSessionless($on)` | 1/0: session tohoto requestu se **neukládá** — běh `pwe.fcgi --cli` (úloha cronu), na jehož sid žádný další request nenaváže. Služba `Session` pak řádek v tabulce `session` nezakládá a hodnoty drží jen do konce requestu, opts se nenačítají ani neukládají a cookie se neposílá. Nastavuje engine při startu (`setSessionless`), stránka jen čte |
| `strictSession()` | 1/0: platí přísný režim session (`pwe.session_strict`) — sid z cookie se přijme jen s uloženým stavem ([11](11-uzivatele-a-prava.md#session-cookie)) |
| `registerSid()` | v přísném režimu u webu bez databáze zapíše soubor opts právě vydaného sid, aby ho další request přijal; vrací 1, když zapsal. Volá ho `printHttpHeader` před odesláním cookie — stránka ho volat nemusí |
| `regenerateSid()` | nové session id (`C0`/`C1` + 32 hex z `/dev/urandom`) uložené do objektu; vrací ho. Stav se uloží pod nové sid, soubor starého se smaže, mění se i token CSRF. Po přihlášení proti session fixation — web s DB session volá `Services::Session::regenerate()`. Cookie pošle další `printHttpHeader()` sám |
| `destroySession()` | odhlášení: vymaže opts a uid, vrátí výchozí jazyk, vydá nové sid (vrací ho); skupiny nemění. Web s DB session volá `Services::Session::destroySession()` |
| `csrfToken()`, `checkCsrfToken($hodnota)` | token session proti CSRF (32 hex, odvozený ze sid, neukládá se) a jeho ověření v konstantním čase (1/0) |
| `genToken($bajtu)`, `genTokenUrl($bajtu)` | náhodný token z `/dev/urandom`: hex (výchozí 16 bajtů = 32 znaků, nejvýš 1024 bajtů), resp. base64url bez `=` (22 znaků); při selhání zdroje náhody `die` |
| `hashPassword($heslo)` | hash hesla pro uložení: bcrypt `$2b$<cena>$…` (60 znaků, náhodná sůl, cena z `pwe.password_cost`); `undef` pro prázdné heslo, heslo nad 72 bajtů nebo s nulovým bajtem |
| `verifyPassword($heslo, $hash, legacy => sub {…})` | 1 / 0 v konstantním čase; zná `$2b$`, `$2a$`, `$2y$`, `$6$`, `$5$`. Chybějící hash = 0 se stejnou dobou výpočtu. Volba `legacy` ověří vlastní starý formát webu ([11](11-uzivatele-a-prava.md#hesla)) |
| `passwordNeedsRehash($hash)` | 1, když hash neodpovídá dnešnímu schématu a ceně — po úspěšném přihlášení ho přepiš |
| `maskSid($text)` | text se session id zkráceným pro log |
| `getValue($klic, $podklic, $default)` | atribut objektu: `language`, `page`, …; proměnná prostředí requestu `getValue("env", "HTTP_HOST" \| "HTTP_USER_AGENT" \| "SERVER_NAME" \| …, $default)` |
| `getUid()`, `setUid($uid)` | id přihlášeného uživatele (nastavuje aplikace) |
| `addGroup($g)`, `deleteGroup($g)`, `existGroup($g)`, `getGroup()` | skupiny (role) |
| `setLanguage($lang)` | jazyk (jen z `http.languages`), ukládá se do opts |
| `isLanguageSet()` | 1, když si jazyk zvolil uživatel (`setLanguage` nebo uložená volba); 0 = platí výchozí jazyk nebo odhad z `Accept-Language` |
| `setDetectedLanguage($lang)` | jazyk odhadnutý z requestu — jen pro tento request, neukládá se a volbu uživatele nepřepíše; volá engine s `http.detect_language => 1`. Vrací 1, když jazyk nastavila |
| `setOpts($data, $klic, $podklic)`, `getOpts($klic, $podklic, $default)`, `delOpts($klic, $podklic)` | data mezi requesty |
| `setMessenger($html)`, `getMessenger()`, `existMessenger()` | flash zpráva v opts (stránky používají `$WEB->setMessenger`) |
| `markMessenger('old'\|'new')`, `isStaleMessenger()` | stav zprávy uložené mimo opts (volá úložiště zpráv, např. vzhled nad `Services::Session`): chybová stránka podle něj pozná zprávu, která zůstala z dřívějšího requestu, a nezobrazí ji místo textu chyby |
| `saveUploadFile($param, $home, $path, $rewrite, \%omezeni)` | uloží nahrané soubory; vrací `($error, @names)`. Jméno od klienta očistí, soubory začínající tečkou a se spustitelnou příponou (i uprostřed jména; plus `pwe.upload_deny_ext`) odmítne; pátý argument `{ext => […], max_size => N, max_files => N, rename => 'random'\|'slug'\|sub}` omezuje typ, velikost, počet a jméno — uváděj ho vždy ([13 — Cookbook](13-cookbook.md#2-upload-souboru)). Chyby: `error_parameter_is_empty` (soubor nepřišel — u nepovinného pole to chyba není), `error_file_type`, `error_file_size`, `error_file_count`, `error_file_is_exist`, `error_file_write`. Cílový adresář založí sama (i s podadresáři) a bývá veřejně servírovaný. Do logu: prázdný parametr `[I]`, chyba návštěvníka (typ, velikost, počet, existující název) úrovní `log.validation_level` (výchozí `[W]`), `[E]` jen chyba aplikace (zápis na disk, název z vlastní funkce `rename`) |
| `newRequest(...)`, `flush()` | volá engine |

## `$WEB` — `Libs::Web` (a vzhled)

Vzhled webu (`Sites/Default`) tyto metody buď deleguje, nebo obaluje (`printHtmlHeader`,
`printHtmlLayout`, `printAjaxLayout`, `setMessenger`, `existMessenger`) a přidává
`getDefaultTemplateValues()` a `getMessenger()`. Celé API má na vzhledu k dispozici jen stránka, jejíž
vzhled má metodu `AUTOLOAD` (vzhled z kostry ji má) — přes ni se na `Libs::Web` dostanou i metody
přidané ve verzi 3.0.0 (`redirect`, `url`, `absUrl`, `setMeta`, …). `Libs::Web::getMessenger()`
deleguje na `Libs::User`; vzhled webu s databází čte zprávu z DB session
([07](07-vzhled-site.md#modul-vzhledu)).

| Metoda | Popis |
| --- | --- |
| `setIDP($idp)`, `getIDP()` | id stránky (v šablonách `idp`; výchozí `unknownidp`) |
| `printHttpHeader(type => $typ, %volby)` | HTTP hlavičky odpovědi (sestavuje je engine, bez šablon); typy a volby `status`, `headers`, `cache`, `cookie`, `log_output` v [10 — AJAX](10-ajax.md#typy-http-hlaviček). Přidává session cookie s atributy `http.cookie_*`, hlavičky `http.security_headers`, `Content-Security-Policy` z `http.csp` a přes HTTPS `Strict-Transport-Security` z `http.hsts` |
| `redirect($url, status => $kod, external => 0\|1, headers => {…})` | přesměrování: `303` po jiné metodě než GET/HEAD, jinak `302` (nebo `status`); při AJAX requestu hlavička `AjaxRedirect`. Cíl musí být místní, jinak se nahradí kořenem webu a zaloguje chyba; `external => 1` kontrolu vypíná |
| `isLocalUrl($url)` | 1/0 — adresa bez hostu (podle `is_local_url`), nebo `http(s)://` s hostem requestu či `http.base_url` |
| `url(page => …, func => …, %parametry)` | relativní adresa `<skript>?page=…&func=…&k=v` se zakódovanými parametry (pořadí `page`, `func`, ostatní abecedně; pole = opakovaný parametr, `undef` se vynechá); v šablonách `pwe.url(…)`. S tabulkou `http.routes` adresa od kořene serveru: hezká (`/clanek/abc?x=1`), jinak `/<skript>?page=…` ([04](04-stranky.md#hezké-adresy-httproutes)) |
| `cspStrict($druh)` | 1, když politika `http.csp` nedovoluje skript (`$druh` `'script'`, výchozí) nebo styl (`'style'`) napsaný přímo ve stránce; v šabloně `csp_strict`, `csp_strict_style` ([11](11-uzivatele-a-prava.md#stránka-bez-vloženého-skriptu-a-stylu)) |
| `routeUrl(page => …, func => …, %parametry)` | hezká adresa podle `http.routes`, nebo `undef`, když stránce, akci a parametrům žádná cesta neodpovídá |
| `matchRoute($cesta)` | opak `routeUrl`: k cestě requestu (`/clanek/abc`) vrací `{ page, func, params => {…}, path }`, nebo `undef`; volá ji engine při zpracování requestu |
| `absUrl(page => …, …)`, `absUrl($cesta)` | absolutní adresa: kořen webu + `url(…)` nebo cesta. Kořen: `http.base_url` se schématem (`https://www.example.cz`) je závazná; s holým hostem nebo bez hodnoty se během requestu berou schéma a host z requestu (hlavička `Host`), mimo request `http.base_scheme` + host z `http.base_url` — v provozu proto piš `http.base_url` vždy se schématem; připojí `http.http_host_path`. V šablonách `pwe.abs_url(…)` |
| `setMeta(%meta)`, `getMeta()` | metadata stránky (`title`, `description`, `keywords`, `canonical`, `robots`, `og => {…}`) pro `templates/meta.html`; volání se slučují, `undef` klíč maže |
| `getMessenger()` | vrátí a smaže flash zprávu (`$USER->getMessenger()`) |
| `isDevelopment()`, `isOutputStarted()` | vývojový režim (1/0); render vrstva už v requestu něco vytiskla — 1 po `printHttpHeader`, `printHtmlHeader`, `printHtmlLayout` nebo `printAjaxLayout` (engine podle toho nepřipojuje chybovou stránku za rozepsanou odpověď) |
| `setSessionCookie($on)` | `0` = v tomto requestu neposílat session cookie (totéž co volba `cookie => 0` u `printHttpHeader`, ale pro všechny hlavičky requestu), `1` = zase posílat |
| `printHtmlHeader(%tmpl)` | `<head>` z `layout_header` (z `%tmpl`, jinak atribut vzhledu); `title => …` |
| `printHtmlLayout(html_main => $cesta, %tmpl)` | tělo z `layout_body`; doplní `messenger` |
| `printAjaxLayout(ajax_id => \@ids, ajax_tmpl => \@tmpl \| ajax_html => \@html, ajax_data => \%data\|\@data)` | JSON `REPLACE` (+ messenger) |
| `printJson($data, status => $kod, headers => {…}, cache => …, cookie => 0)` | odpověď JSON: hlavička typu `json` (volby jako `printHttpHeader`) a data v UTF-8, klíče v abecedním pořadí. Číslo bez uvozovek jen z početní operace (`0 + $x`), `\1`/`\0` = `true`/`false`, `undef` = `null`, objekt = `null`. Vrací `undef`; data, která převést nejdou (odkaz na kód), zapíše do logu a vrací 500 bez výstupu |
| `sendFile($cesta, name => …, type => …, inline => 0\|1, cache => …, etag => …, headers => {…})` | pošle soubor (cesta absolutní nebo od kořene webu; po rozvinutí symbolických odkazů musí ležet v `pwe.sendfile_roots`, bez klíče v `pwe.upload_dir`): typ podle přípony, `Content-Disposition`, `Content-Length`, `Last-Modified`, `ETag`, tělo po 64 kB. 304 na podmíněný request, 206 na jeden rozsah `Range`, 416 na nesplnitelný; `HEAD` bez těla. `cache`: `'private'` (výchozí), sekundy (veřejná cache, bez cookie), `'no-store'`. `inline` jen pro obrázky, PDF, text, zvuk a video. Vrací `undef`, nebo 404 před prvním výstupem. S `pwe.accel_prefix` jen hlavička `X-Accel-Redirect` |
| `sendData($bajty \| \$bajty, name => …, …)` | totéž pro data z paměti (řetězec znaků převede do UTF-8); `ETag` je md5 dat; vrací `undef` |
| `notModified(etag => $verze, last_modified => $epocha, %volby)` | GET/HEAD s `If-None-Match` shodným s `$verze` nebo `If-Modified-Since` ne starším než `$epocha`: vytiskne 304 (volby jako `printHttpHeader`) a vrátí 1; jinak 0 |
| `formatNumber($hodnota, $mist, lang => …)` | číslo s oddělovači podle jazyka requestu (`1 234,50` / `1,234.50`); bez `$mist` tolik desetinných míst, kolik hodnota má; zaokrouhluje od poloviny nahoru; text = `''`. Filtr šablon `number` ([06](06-sablony-a-i18n.md#čísla-měna-a-datum-podle-jazyka)) |
| `formatMoney($castka, $mena, lang => …, decimals => 2)` | částka se symbolem měny podle jazyka (`1 234,50 Kč`); bez `$mena` platí `http.currency`. Filtr `money` |
| `formatDate($hodnota, $format, lang => …)` | datum z epochy nebo `RRRR-MM-DD[ HH:MM[:SS]]`; `$format` `'date'` (výchozí), `'datetime'`, `'time'` nebo vzor (`'%d.%m.%Y'`); neplatná hodnota = `''`. Filtr `date` |
| `plural($pocet, \@tvary, lang => …)` | tvar množného čísla podle počtu a jazyka s dosazeným číslem (`%d`): `plural(5, ["%d položka", "%d položky", "%d položek"])`; v šablonách `pwe.plural(…)` |
| `paginate(total => …, per_page => 20, page => …, window => 2, max_per_page => 1000)` | výpočet stránkování: `{ page, pages, per_page, total, offset, limit, first, last, prev, next, list, labels }` pro `templates/pagination.html` ([06](06-sablony-a-i18n.md#stránkování)); `page` smí být hodnota z requestu |
| `rb($klic, %hodnoty)` | text resource bundlu aktivní stránky v jazyce requestu pro kód v Perlu; místa `%{nazev}` nahradí hodnotami, pole vrací jako kopii, chybějící klíč jako `[klic]` (ve vývojovém režimu varování v logu). Bez escapování. V šablonách `pwe.rb(…)` |
| `detectLanguage($hlavicka)` | jazyk z `http.languages` podle hlavičky `Accept-Language` (bez argumentu hlavička requestu), nebo `undef` |
| `addResponseHeader($nazev, $hodnota)` | hlavička pro každé další `printHttpHeader` tohoto requestu (i chybovou stránku); hlavičku, kterou odpověď už má, nepřepisuje, `undef` ji odebere. Tudy engine posílá hlavičky CORS |
| `setMessenger($tmpl, %tmpl)` | vyrenderuje šablonu a uloží jako flash zprávu |
| `addMessage(level => …, key => … \| text => …, vars => {…}, title => …)` | přidá zprávu s úrovní (`success`, `info`, `warning`, `danger`) k čekajícím; `key` = text `rb.msg.<klíč>` (nebo pole klíčů), hodnoty z `vars` a `text` se převádějí pro HTML. Vzhled `templates/message.html`. Vrací 1, bez textu 0 ([06](06-sablony-a-i18n.md#zprávy-s-úrovní-addmessage)) |
| `consent()`, `hasConsent($kategorie)` | souhlas návštěvníka s cookies podle sekce `consent`: hash `{ enabled, decided, <kategorie> => 0\|1, categories, version, cookie, days, path, labels }`, resp. 1/0 pro jednu kategorii (`necessary` vždy 1; bez sekce `consent` vždy 0). V šablonách proměnná `consent` ([06](06-sablony-a-i18n.md#souhlas-s-cookies-templatescookie_consenthtml)) |
| `fieldState($nazev, $hodnota)` | stav pole formuláře `{ sent, value, has, errors, form_sent }`; v šablonách `pwe.field(…)` ([06](06-sablony-a-i18n.md#pole-formuláře-templatesform_fieldhtml)) |
| `responseStatus()` | stavový kód odpovědi vytištěné v tomto requestu (`printHttpHeader`), `undef`, dokud se nic netisklo |
| `existMessenger()` | je nastavena? |
| `genTmpl($src, %tmpl)` | render šablony do řetězce: soubor (jedno slovo s příponou `.tmpl`/`.html`/`.css`/`.js`), jinak inline text; `\$text` je inline vždy. Do `$src` nikdy neskládej data od uživatele |
| `genTemplateObject(%opt)` | objekt `Template` (cache per volby) — zřídka potřeba |
| `getScriptName()` | `pwe.fcgi` |
| `getParameters()` | hash prvních hodnot parametrů (v šablonách `parameters`) |
| `convertToRewrite($text)` | URL slug bez diakritiky |
| `setAjax($id, $html)`, `renderReplaceJSON()` | ruční skládání AJAX odpovědi |
| `getValue($klic, $default)` | atribut objektu (`idp`, `script_name`, `layout_body`) |
| `addResourceBundlePagePath`, `delResourceBundlePagePaths`, `getResourceBundleList($page, $lang)` | mapa rb souborů (používá engine) |
| `flush()` | volá engine |

Automatické proměnné šablon: [06 — Šablony](06-sablony-a-i18n.md#automatické-proměnné).

## `$DBI` — `Libs::MyDBI`

| Metoda | Popis |
| --- | --- |
| `select($dbid, $sql, \@bind)` | `SELECT` + `$sql`; vrací `$sth` (`fetchrow_hashref`, `fetchrow_array`, `finish`) |
| `insert($dbid, $sql, \@bind)` | `INSERT` + `$sql`; nic nevrací |
| `update($dbid, $sql, \@bind)` | `UPDATE` + `$sql`; počet řádků (`0E0` = 0, `undef` = chyba) |
| `delete($dbid, $sql, \@bind)` | `DELETE` + `$sql` |
| `command($dbid, $sql)` | celý příkaz (`do`) |
| `getLastInsertID($dbid, $table)` | id posledního INSERTu (před `commit`) |
| `commit($dbid)`, `rollback($dbid)` | transakce poolu 0 |
| `inTransaction($dbid)` | stav transakce na sdíleném spojení (pool 0): 0 = žádná, 1 = otevřená čtením (jen PostgreSQL), 2 = obsahuje nepotvrzený zápis |
| `error($dbid)`, `getError($dbid)`, `getErrorMsg($dbid)` | chyba poslední operace |
| `getDAO($dbid, $table, $id\|{where, conds}\|{disable_db_pooler => 1})` | DAO objekt |
| `sessionLock($dbid, $name, $wait)`, `sessionUnlock($dbid, $name)` | pojmenovaný zámek databázového spojení (pool 0): 1 = držíme / uvolněno, 0 = drží ho jiný proces / nedrželi jsme, `undef` = ovladač zámek neumí nebo chyba; `$wait` s (výchozí 0). Není součástí transakce ([09](09-databaze-a-entity.md#zámek-pro-úlohy-sessionlock)) |
| `endRequest()` | hranice requestu (volá engine): rollback rozpracované transakce na všech spojeních (nepotvrzený zápis zaloguje jako chybu), vynulování chyby a sdílených DAO objektů; vrací počet zahozených transakcí se zápisem |
| `getDAOList($dbid)`, `getDaoMetaData($dbid)` | tabulky / struktura |
| `getDbDriver($dbid)`, `getDbidList()`, `getDbIdPoolList($dbid)`, `getDBIObject($dbid, $pool)` | informace o spojeních |
| `ping($dbid, $pool)`, `testConnection()`, `reconnect($dbid)`, `disconnect($dbid)` | správa spojení (volá engine) |
| objekt ovladače z `getDBIObject($dbid, $pool)` | jedno spojení poolu (`Libs::MyDBI::DRIVER::MySQL` / `Postgre`): `autoCommit($value)` zapne nebo vypne autocommit zapisovacího spojení, `lastInsertID($table)` vrací id posledního INSERTu (jen před `commit`), `getPoolLock()` / `setPoolLock($value)` čtou a nastavují příznak, že spojení je vypůjčené (pool 0 trvale, ostatní po dobu života DAO objektu). Stránky používají metody `$DBI` výše |
| `Libs::MyDBI::requestStop()`, `Libs::MyDBI::stopRequested()` | žádost o ukončení během startu: `pwe.fcgi` ji nastavuje z handleru `SIGTERM`, konstruktor a migrace ji kontrolují na bezpečných místech (od 2.2.1; stránky je nevolají) |

## `$ENTITIES` — `Libs::Entities`

| Metoda | Popis |
| --- | --- |
| `createEntityObject($nazev)`, `createEntityObject($nazev, $id)`, `createEntityObject($nazev, {where => "...", conds => [...]})` | nová instance entity (vlastní spojení z poolu) |
| `getEntityObject($nazev)` | sdílená instance (jen čtení metadat / validace); pro neznámou entitu vrací prázdný hash `{}`, ne objekt |
| `isExistEntity($nazev)`, `getLoadEntitiesList()` | načtené entity |

## Entita / DAO — `Entities::Entity`, `Libs::MyDBI::DAO`

| Metoda | Popis |
| --- | --- |
| `<sloupec>()`, `<sloupec>($v)` | getter / setter s validací (neplatná hodnota → `undef` + chyba). Řetězec je vždy hodnota (`'NULL'`, `'NOW()'` se uloží jako text, v číselném sloupci neprojdou); `undef` a `''` = `NULL` nebo výchozí hodnota sloupce; klíčové slovo SQL jen odkazem na skalár: `\'NULL'` (ne do sloupce `NOT NULL`), `\'NOW()'`, `\'CURRENT_TIMESTAMP'`, `\'current_timestamp()'`. Ve sloupcích typu datum a čas platí kvůli kompatibilitě i řetězec `'NOW()'` / `'CURRENT_TIMESTAMP'` / `'current_timestamp()'` ([09](09-databaze-a-entity.md#čtení-a-zápis)) |
| `flush()` | INSERT/UPDATE změněných sloupců (+ razítka `created`/`updated`); vrací PK. S chybou z validace v objektu nezapíše nic a vrací `undef`; před zápisem ověří UNIQUE sloupce |
| `commit()`, `rollback()` | transakce spojení objektu; `commit` vyprázdní seznam změn |
| `logit($text)` | standardní log o změně (po `flush`) |
| `DELETE_ROW()` | DELETE podle PK |
| `refreshTABLE($where, \@conds)` | načíst řádek podle podmínky |
| `error()`, `getErrorList()`, `existsUniqueError()`, `getError()` | chyby |
| `getMirroredData()` | hash všech sloupců |
| `getPrimaryValue()`, `setPrimaryValue($v)`, `getPrimaryColumnName()` | PK |
| `getChangeList()`, `getMethodList()`, `getTableName()`, `getRewrite()` | metadata objektu |
| `getValue($col, 'value'\|'type'\|'size'\|'null'\|'def'\|'unsig'\|'unique'\|'enumv')` | atribut sloupce |
| `setUniqueCheckValue(1\|0)`, `getUniqueCheckValue()` | kontrola UNIQUE při flush |
| `setErrorList($text)`, `setErrorList({})` | zapsat / vyčistit chybu (použití v přepsaném setteru) |
| `clearAllMethod()` | reset objektu na výchozí hodnoty |
| `existsPublicMethodName($name)` | má tabulka sloupec? |
| `select($sql, \@bind)`, `insert`, `update`, `delete` | SQL nad spojením objektu (bez klíčového slova) |
| `getLastInsertID()`, `getRunDBMethod()` | po zápisu |
| `DAORef()` | (jen entita) podkladový DAO |

## Vestavěné služby

### `Services::Session`

`newSession()`, `getValue($k, $default)`, `setValue($k, $v)`, `existKey($k)`, `existKeyValue($k)`,
`regenerate()` (smaže řádek session, vygeneruje nové sid přes `$USER->regenerateSid()`, založí
nový řádek se stejnými daty včetně vlastních sloupců a drží ho pro `flush`; vrací nové sid — volat
po přihlášení; `regenerateSid()` je totéž), `destroySession()` (odhlášení: smaže řádek session,
zavolá `$USER->destroySession()` a pod novým sid založí prázdnou session; vrací nové sid),
`flush()`; ostatní deleguje na `Libs::User`. `newSession` při založení nové
session příležitostně (každá `http.session_cleanup_every`-tá, výchozí 20.) smaže expirované řádky.
V běhu bez ukládané session (`$USER->isSessionless()`, `pwe.fcgi --cli`) do databáze nesahá: `setValue`
a `getValue` pracují s daty v paměti do konce requestu, `flush()` je zahodí a `regenerate()` jen vymění sid.

### `Services::UserAccount` (z kostry webu; tutoriál přidává `login`, `logout`, `isLoggedIn`)

`newRequest()`, `setLanguage($lang)`, `getSession()`, `getAccount()`, `getGroup()`, `flush()`;
ostatní deleguje na `Session` → `Libs::User`.

### `Services::DBTable`

Služba si nic neukládá (žádná entita ani tabulka v databázi): dotaz dává stránka při každém volání,
stav tabulky nese adresa requestu — [09](09-databaze-a-entity.md#stránkované-tabulky-servicesdbtable).

| Metoda | Popis |
| --- | --- |
| `genTable(%opt)` | zkratka za `genTableData(genTableOptions(%opt))`. Volby: `name`, `id`, `dbid`, `page`, `func`, `script`, `appendurl`, `tmpl`, `query`, `conditions`, `groupby`, `ordercolumn`, `ordercolumns`, `orderby`, `maxrow`, `maxrow_max`, `nlimit`, `gopage`, `reset`, `resetall` |
| `genTableOptions(%opt)` | z `%opt` a z parametrů requestu (`tableid`, `gopage`, `ordercolumn`, `orderby`, `maxrow`, `nlimit`, `reset`, `resetall` — jen pro tabulku se shodným `tableid` nebo `tablename`) sestaví objekt `Services::DBTable::Options` |
| `genTableData($TO)` | provede dotaz a vrátí hash: `id`, `name`, `dbid`, `page`, `func`, `script`, `appendurl`, `tmpl`, `query`, `groupby`, `ordercolumn`, `orderby`, `maxrow`, `nlimit`, `gopage`, `rowcount`, `endpage`, `rows`, `pagelist`, `select`, `conditions`, `appendmap`, `pagestate`, `orderstate`, `error` |
| `existTableOptions($id\|$name)` | 1, když aktuální request nese stav této tabulky (`tableid` / `tablename`), jinak `undef` |
| `getTableOptions($id\|$name)`, `resetTableOptions($id\|$name)` | jen kvůli kompatibilitě: prázdný objekt nastavení; nedělá nic a vrací 0 |

`pagestate` = `tableid=<id>` + řazení + `maxrow`/`nlimit`, pokud se liší od výchozích hodnot stránky
(odkazy stránkování připojují `&gopage=N`); `orderstate` = `tableid=<id>` + `maxrow`/`nlimit` (odkazy
řazení připojují `&ordercolumn=…&orderby=…`). Id tabulky = `name`, má-li jen znaky `A-Z a-z 0-9 _ . -`
(nejvýš 64), jinak `t` + 16 hexadecimálních znaků, bez názvu `table`.

`Services::DBTable::Options` (objekt z `genTableOptions`, jen v paměti requestu — není to entita):
metody `id`, `name`, `dbid`, `page`, `func`, `script`, `appendurl`, `tmpl`, `query`, `conditions`
(odkaz na pole), `groupby`, `ordercolumn`, `orderby`, `maxrow`, `nlimit`, `gopage`, `rowcount`,
`endpage` (bez argumentu čtou, s argumentem nastaví) a `getMirroredData()`.

### `Services::Email`

| Metoda | Popis |
| --- | --- |
| `sendTemplate(%opt)` | e-mail ze šablony do fronty. Povinné `to`, `template` a právě jedna z `subject` (klíč textu) a `subject_text`; nepovinné `vars`, `lang`, `page`, `subject_vars`, `template_text`, `from`, `replyto`, `cc`, `bcc`, `returnpath`, `errorto`, `attachments`, `started`. Vrací 1 / `undef` (důvod v logu), nikdy neskončí výjimkou |
| `addEmailToQueue(%mail)` | hotová zpráva do fronty: `to`, `from`, `subject`, `text` (s vlastní hlavičkou `Content-Type`), nepovinně `textalt`, `cc`, `bcc`, `replyto`, `returnpath`, `errorto`, `attachments`, `started`. Vrací 1 / `undef` |
| `sendAllEmail(limit => $n)` | odešle frontu, vrací počet odeslaných. Fronta v databázi běží pod zámkem (druhý souběžný běh vrátí 0); fronta v souborech se mezi souběžné běhy dělí po zprávách |
| `updateSendResult($id, $stav)` | stav zprávy `'Y'` (odesláno), `'N'` (vrátit do fronty), `'E'` (vyřadit); `$id` = `mid` řádku, u fronty v souborech id zprávy. Vrací 1 / `undef` |

Úložiště fronty a jeho limity určuje sekce `email` (`storage`, `dir`, `max_bytes`, `max_files`,
`claim_timeout`, `failed_days`, `soft_bounce`, `from`, `replyto`) — [08](08-sluzby.md#email--fronta-e-mailů).

## `Libs::Send` — přímé odeslání e-mailu

```perl
my $smtp = new Libs::Send($CONF->getValue("smtp_primary"));    # host, port, timeout, hello, ssl, starttls, authid, authpw, auth_require_tls, ssl_verify, ssl_ca_file
$smtp->setFrom($from); $smtp->setTo($to);                       # setTo/setCc/setBcc lze opakovat
$smtp->setSubjectUTF8($subject);
$smtp->setBodyPlainUTF8($text); $smtp->setBodyHtmlUTF8($html);  # více těl = multipart/alternative
$smtp->setAttachment("/cesta/soubor.pdf");
my $error = $smtp->send();                                       # undef = OK, jinak text chyby
```

Další: `setSubject`, `setSubjectUTF8toASCI`, `setReplyTo`, `setReturnPath`, `setErrorTo`, `setBody`
(vlastní MIME hlavičky), `splitAddressList($seznam)` (rozdělí seznam adres oddělených čárkou).
`send()` nekončí výjimkou — vrací `undef`, nebo text chyby (u odmítnutí serverem s kódem odpovědi:
`SMTP RCPT TO failed: 550 5.1.1 User unknown`). Po chybě vrací `errorStep()` krok SMTP (`MAIL FROM`,
`RCPT TO`, `DATA`, `AUTH`, `STARTTLS`), `errorCode()` kód odpovědi serveru a `isPermanentError()` 1, když
server zprávu odmítl natrvalo (odpověď 500–559 na odesílatele, příjemce nebo obsah, kromě kódů 530–539
a rozšířeného kódu `5.7.x`). Přílohy se otevírají jen pro čtení, hodnoty
hlaviček jsou vždy jeden řádek. S `auth_require_tls => 1` se přihlášení (AUTH) bez `ssl`/`starttls`
odmítne (kromě `localhost`); certifikát serveru se ověřuje (`ssl_verify`, vlastní autorita
`ssl_ca_file`). `Libs::Send` používá přímo jen engine (`Services::Email`, e-mailové
reporty) — moduly webu třídy enginu ne-`require`-ují, e-maily posílají přes frontu služby `Email`.

## `Libs::Pics` — obrázky (ImageMagick)

`new(%opt)`, `getInfo($file)` → `{ file, type, width, height, geometry, size, major, bad, msg }`
(při chybě `{ file, errormsg, bad => 1 }`),
`convert(f => $in, o => $out, '-w' => $width, '-h' => $height, '-g' => '640x480', '-q' => $quality, '-r' => $rotate)`
(vrací seznam chyb) — obálka nad `/usr/bin/identify` a `/usr/bin/convert` (balíček `imagemagick` je
v základu `pwe-base`, tedy ve všech image PWE). Nástroje se spouštějí **bez shellu** a hodnoty voleb se
kontrolují, takže název souboru ani rozměr z requestu nemůže spustit jiný příkaz. Soubor musí být
podle **obsahu** jeden z povolených typů — výchozí `jpeg png gif webp bmp tiff` (volba
`types => […]`; `undef` = bez kontroly) —, jiný (SVG, PDF, skript ImageMagicku) se odmítne. Zdroje
omezuje `limits` (výchozí čas 60 s, paměť 512 MiB, mapa 1 GiB, disk 2 GiB; `{}` = bez omezení); cesty
k nástrojům mění `identify` a `convert`. Detail v POD `Libs/Pics.pm`.

### `Services::Throttle`

`hit($prihradka, $klic, limit => $n, window => $s)` (započítá pokus), `peek(…)` (stav bez započítání),
`reset($prihradka, $klic)`, `key('ip' | 'sid' | 'uid' | 'param:<název>', …)` (klíč z requestu). `hit`
a `peek` vrací hash `allowed`, `count`, `remaining`, `retry_after`, `reset_in`, `limit`, `window`
a při výpadku úložiště `error` — [08](08-sluzby.md#throttle--limit-počtu-pokusů). Atribut stránky
`throttle`: [04](04-stranky.md#throttle--limit-počtu-volání).

### `Services::Cache`

Cache dat společná pro procesy jednoho kontejneru — [08](08-sluzby.md#cache--sdílená-cache-dat).

| Metoda | Popis |
| --- | --- |
| `fetch($klic, $ttl, sub { … })` | hodnota z cache; když v ní není, zavolá funkci, výsledek uloží na `$ttl` sekund a vrátí (`undef` z funkce se neukládá, výjimka projde k volajícímu) |
| `set($klic, $hodnota, $ttl)` | uloží skalár, pole nebo hash; vrací 1 / 0 (neuloženo). Bez `$ttl` platí `cache.ttl`, nejvýš 30 dní; `undef` klíč smaže |
| `get($klic)` | kopie hodnoty, nebo `undef` (není, vypršela, neplatný klíč) |
| `delete($klic)` | smaže klíč; vrací 1, pro neplatný klíč 0 |
| `clear($prefix)` | smaže klíče začínající na `$prefix` (bez prefixu vše); vrací počet smazaných |

Klíč: 1–512 bajtů. Konfigurace `cache.storage` (`file` \| `memory`), `cache.dir`, `cache.ttl`,
`cache.max_bytes`, `cache.max_items`, `cache.max_files`, `cache.cleanup_every`.

### `Services::Http`

Klient HTTP pro volání cizích služeb — [08](08-sluzby.md#http--klient-http).

| Metoda | Popis |
| --- | --- |
| `get($url, %volby)` | požadavek `GET`; vrací hash výsledku |
| `post($url, %volby)` | `POST`; tělo `form => { … }`, `content => $bajty` s `type => '…'`, nebo `data => $data` (JSON) |
| `postJson($url, $data, %volby)` | `POST` s tělem v JSON; odpověď se čeká v JSON (`json => 0` = nečekat) |
| `request($metoda, $url, %volby)` | `GET`, `HEAD`, `POST`, `PUT`, `PATCH` nebo `DELETE` |
| `addressClass($ip)` | druh adresy IPv4/IPv6: `public`, `loopback`, `private`, `link_local`, `cgnat`, `unique_local`, `multicast`, `unspecified`, `reserved`, `invalid` |

Výsledek: `ok` (1 = celá odpověď 2xx a platný JSON, když se čekal), `status`, `reason`, `headers` (názvy
malými písmeny), `content`, `data` (dekódovaný JSON), `url`, `error` (`undef` \| `timeout` \| `connect`
\| `tls` \| `too_large` \| `bad_url` \| `bad_header` \| `denied` \| `redirects` \| `json` \| `http`).
`denied` = neveřejná adresa při `public_only`, přesměrování z `https` na `http` a — i bez `public_only` —
přesměrování ze serveru s veřejnou adresou na jiný server s neveřejnou adresou.
Volby: `headers`, `query`, `form`, `content` + `type`, `data`, `json`, `basic => [$jmeno, $heslo]`,
`bearer`, `timeout`, `max_size`, `max_redirect`, `public_only`, `log_path`. Neznámá volba a nepodporovaná
metoda končí výjimkou. Konfigurace `http_client.timeout` (10), `http_client.max_size` (5242880),
`http_client.max_redirect` (5), `http_client.agent` (`"PWE"`), `http_client.public_only` (0),
`http_client.verify_ssl` (1), `http_client.ssl_ca_file` (`""`).

### `Services::Images`

Miniatury obrázků s cache v souborech — [08](08-sluzby.md#images--miniatury-obrázků).

| Metoda | Popis |
| --- | --- |
| `thumbnail($src, w => $px, h => $px, fit => 'contain' \| 'cover', quality => 1..100, format => 'jpeg' \| 'png' \| 'webp')` | cesta miniatury od adresáře webu (`uploadfile/thumbs/<aa>/<64 hex>.<přípona>`), nebo `undef`. Stačí `w` nebo `h`; `cover` potřebuje obě. `contain` menší zdroj nezvětšuje |
| `info($file)` | `{ width, height, format, bytes }` z hlavičky souboru (`format`: `jpeg`, `png`, `gif`, `webp`), nebo `undef` |
| `purge($src)` | smaže miniatury zdroje a vrátí jejich počet (zdroj už nemusí existovat); cesta mimo web `undef` |
| `cleanup($dny)` | smaže miniatury nepoužité déle než `$dny` dní (výchozí `images.cleanup_days`, `0` = všechny) a vrátí jejich počet |
| `error()` | důvod posledního `undef`: `not_found`, `outside`, `not_image`, `too_large`, `bad_option`, `failed` |

Zdroj: cesta od adresáře webu (nebo absolutní) k souboru JPEG, PNG, GIF nebo WebP v adresáři webu nebo
v `images.roots`. Žádná metoda kvůli obrázku nebo úložišti neskončí výjimkou. Konfigurace `images.dir`
(`uploadfile/thumbs/`), `images.roots`, `images.max_bytes` (20971520), `images.max_pixels` (40000000),
`images.max_size` (4000), `images.quality` (85), `images.cleanup_days` (30).

### `Services::Sitemap`

Adresy webu pro `sitemap.xml` a text `robots.txt` — [08](08-sluzby.md#sitemap--sitemapxml-a-robotstxt).

| Metoda | Popis |
| --- | --- |
| `addSource($nazev, $funkce)` | přihlásí zdroj adres (funkce vrací pole položek); volá se v injektoru `Service_Sitemap` služby webu. Vrací 1, při neplatném argumentu 0 |
| `entries()` | pole `{ loc, lastmod, changefreq, priority }`: stránky ze `sitemap.pages`, pak položky zdrojů; bez duplicit, nejvýš `sitemap.max_urls` |
| `xml()` | dokument `sitemap.xml` (`urlset` podle sitemaps.org) |
| `robots()` | text `robots.txt` podle `sitemap.disallow` a `sitemap.disallow_all` s řádkem `Sitemap:` |
| `cacheSeconds()` | `sitemap.cache` (výchozí 3600) |

Položka: název stránky, nebo hash s `page`, `func` a parametry adresy, nebo `loc`; volitelně `lastmod`
(epocha, `RRRR-MM-DD…`), `changefreq`, `priority`. Konfigurace `sitemap.pages` (`[]`), `sitemap.max_urls`
(50000), `sitemap.cache` (3600), `sitemap.disallow` (`[]`), `sitemap.disallow_all` (0).

### `Services::Accounts`

Účty uživatelů nad tabulkou `account` — [11](11-uzivatele-a-prava.md#účty). Potřebuje služby `Session`,
`Throttle` a `Email`, entity `Account`, `Session` a `MailQueue` a `http.base_url`.

| Metoda | Popis |
| --- | --- |
| `login($email, $heslo)` | přihlásí účet: vrací hash účtu, nebo `undef`; vymění id session, zapíše `uid` do session, nastaví `$USER->setUid` a skupiny |
| `lastError()`, `retryAfter()` | důvod posledního neúspěšného `login` (`invalid`, `locked`, `unverified`, `error`) a počet sekund do konce limitu |
| `logout()` | zruší session a vrátí skupinu `guest` |
| `current()` | hash přihlášeného účtu (jednou za request), nebo `undef` |
| `register(email => …, password => …, name => …, lang => …)` | registrace návštěvníkem: `{ ok => 1, verify => 1\|0 }`, nebo `{ error => … }` |
| `confirm($token, $heslo)` | potvrzení e-mailu odkazem z registrace a heslem z téže registrace |
| `requestReset($email)` | e-mail s odkazem na nové heslo; `{ ok => 1 }` i pro neznámou adresu |
| `checkToken($token, $typ)` | 1 / 0: platnost odkazu typu `verify` nebo `reset` bez jeho spotřebování |
| `resetPassword($token, $nove)` | nové heslo odkazem z e-mailu; ukončí ostatní session účtu |
| `signIn($uid)` | přihlásí bez hesla účet, který kód ověřil jinak |
| `claimEmail(email => …, name => …)` | účet návštěvníka s ověřeným e-mailem: najde ho, nebo založí |
| `fillName($uid, $jmeno)` | doplní jméno účtu, který žádné nemá |
| `setIdentity($služba)`, `identity()` | napojení služby `Identity` (volá ji sama) |
| `changePassword($stare, $nove)` | změna hesla přihlášeného účtu; ukončí ostatní session a vymění id té aktuální |
| `create(email => …, password => …, name => …, groups => […], lang => …, invite => 1, active => 0, verified => 1)` | založení účtu z kódu webu: `{ ok => 1, uid => … }`, nebo `{ error => … }` |
| `conf($klic)` | hodnota klíče sekce `accounts` |

Hash účtu: `uid`, `email`, `name`, `groups` (pole), `lang`, `active`, `email_verified`, `last_login`,
`has_password`. Konfigurace: sekce `accounts` (`registration`, `verify_email`, `reset_minutes`,
`verify_hours`, `login_limit`, `login_window`, `login_ip_limit`, `login_ip_window`, `reset_limit`,
`reset_window`, `register_limit`, `register_window`, `group`, `page`, `home`, `email_from`).

Entita `Entities::Account` (tabulka `account`): metoda `email` ukládá adresu bez okrajových mezer malými
písmeny a neplatnou odmítne, metoda `groups` přijímá pole nebo seznam oddělený čárkou a ukládá seznam bez
opakování. Stránka `Pages::account`: akce `default` (formuláře podle parametru `form`), `login`,
`logout`, `register`, `confirm`, `forgot`, `reset`, `password`.

### `Services::Identity`

Přihlášení přes jinou službu (OAuth 2.0 / OpenID Connect) — [11](11-uzivatele-a-prava.md#přihlášení-přes-jinou-službu).
Potřebuje služby `Session`, `Accounts`, `Http`, `Throttle` a `Email`, entitu `Identity` a stránku `identity`.

| Metoda | Popis |
| --- | --- |
| `providers()`, `providerName($id)` | nabízené služby `[{ id, name, icon }]`; název jedné |
| `addProvider($id, %popis)` | přidá službu, kterou engine nezná; 1 / 0 |
| `begin($id)` | začne přihlášení (propojení) a vrátí adresu služby, nebo `undef` |
| `callbackUrl($id)` | návratová adresa pro registraci u služby |
| `finish($id, $state, $code)` | dokončí návrat: `{ ok => 'login' \| 'linked' \| 'email' }`, nebo `{ error => … }` |
| `pending()`, `sendCode($email)`, `confirmCode($kod)` | ověření e-mailu kódem ze zprávy |
| `overview()`, `linked($uid)` | služby přihlášeného účtu; propojení účtu `{ google => 1, … }` |
| `removeLink($id)`, `removeAll($uid)` | zruší propojení přihlášeného účtu; všechna propojení účtu |
| `page()` | stránka, na které přihlášený propojení spravuje |

Konfigurace: sekce `identity` (`<služba>_id`, `<služba>_secret`, `page`). Stránka `Pages::identity`: akce `default`,
`start`, `callback`, `email`, `verify`, `unlink`. Entita `Entities::Identity` je nad tabulkou `account_identity`.

## Loadery (`Libs::Pages`, `Libs::Sites`, `Libs::Services`, `Libs::Entities`)

Veřejné metody loaderů (`getLoadPagesList()`, `isExistPage($p)`, `isExistPageFunc($p, $f)`,
`getPageObject($p)`, `getLoadServicesList()`, `isExistService($s)`, `getServiceObject($s)`,
`getLoadSitesList()`, `isExistSite($s)`, `getSiteObject($s)`) používá `pwe.fcgi` a nástroje.
`Libs::Pages` má od verze 3.0.0 navíc `callPageFunc($page, $func, $internal)` (třetí argument = volání
enginem: přeskočí kontrolu `internal`, metody a tokenu), `getRejectReason()` (proč poslední volání akci
nezavolalo: `method`, `access`, `csrf`, `json`, `throttle`, `throttle_error`, `internal`, `cli`,
`validation`, `crash`),
`getRetryAfter()` (sekundy do konce okna po odmítnutí limitem — hodnota hlavičky `Retry-After`),
`getAllowedMethods($page, $func)`,
`isKnownMethod($metoda)`, `isMethodDeclared($page, $func, $metoda)`, `isCliFunc($page, $func)` (akce
s atributem `cli`), `isJsonFunc($page, $func)` (akce s atributem `json`), `isCli()` (engine běží z příkazové řádky) a `getTimeout($page, $func)` (limit doby
akce v sekundách: atribut `timeout`, jinak `pwe.request_timeout`; 0 = bez limitu).
`get…Object` pro neznámý název zapíše do logu chybu (`[E] … Unknown page <název> !`) a vrací `undef`,
`Libs::Entities::getEntityObject` vrací `{}` — existenci proto ověř napřed metodou `isExist…`.
`isExistPageMethod($page, $metoda)`, `isExistServiceMethod($sluzba, $metoda)`
a `isExistSiteMethod($vzhled, $metoda)` vracejí 1 / 0 podle toho, zda má načtený modul veřejnou metodu
toho jména — engine jimi před voláním ověřuje metodu z atributu `error`, validátor zapsaný v `rules` plným
jménem (`Pages::x::metoda`, `Services::X::metoda`) a nepovinné metody modulu (`autostart`, `newRequest`,
`flush`).
Všechny čtyři loadery jsou potomky společné třídy `Libs::Loader`; její obecné metody (`loadModule`,
`callModuleMethod`, `isLoaded`, …) jsou vnitřní věcí enginu, popisuje je
[19 — Vnitřní fungování enginu](19-engine-internals.md#loadery-pages--sites--services--entities).
Moduly webu objekty loaderů nedostávají — závislosti mezi moduly se řeší výhradně injektáží
`Service_X` / `Site_X`.

## Pomocné knihovny (`Libs::Format`, `Libs::Json`, `Libs::Password`)

Tři knihovny bez závislosti na enginu: obsahují **funkce, ne metody** (volají se plným jménem,
`Libs::Format::number(…)`), a pracují s řetězci bajtů v UTF-8 jako celý engine. Kód webu je přímo nevolá —
má metody `$WEB` a `$USER` a filtry šablon, které doplní jazyk requestu a nastavení z konfigurace. Přehled
je tu pro čtení kódu enginu a pro testy.

### `Libs::Format`

| Funkce | Popis |
| --- | --- |
| `locale($kod, $zmeny)` | zvyklosti jazyka (hash, kopie) pro kód `cs`, `sk`, `en`, `de` (`en-GB` = `en`, neznámý kód = `en`): oddělovače, formáty data, názvy měsíců, vzory měn; `$zmeny` (hash z `http.locale` pro ten jazyk) vestavěné hodnoty doplní a přepíše |
| `number($hodnota, $mist, $zvyklosti)` | číslo s oddělovači (`1 234,50` / `1,234.50`); stojí za `$WEB->formatNumber` a filtrem `number` |
| `money($castka, $mena, $zvyklosti, $mist)` | částka se symbolem měny; měna bez vzoru se připíše kódem za částku. Stojí za `$WEB->formatMoney` a filtrem `money` |
| `date($hodnota, $format, $zvyklosti)` | datum a čas z epochy nebo `RRRR-MM-DD[ HH:MM[:SS]]`; značky vzoru `%d %m %Y %y %H %M %S`, `%-d %-m %-H` (bez úvodní nuly), `%B`, `%b`, `%%`. Stojí za `$WEB->formatDate` a filtrem `date` |
| `plural_index($pocet, $kod)` | pořadí tvaru množného čísla (od 0): `cs`, `sk` — 1 → 0, 2 až 4 → 1, ostatní → 2 (desetinné číslo → 1); `pl` — 1 → 0, končí na 2 až 4 mimo 12 až 14 → 1, ostatní → 2; jiné jazyky — 1 → 0, ostatní → 1 |
| `plural($pocet, $tvary, $zvyklosti)` | vybere tvar podle `plural_index` a dosadí číslo za `%d` / `%s` (chybí-li tvar, použije poslední). Stojí za `$WEB->plural` |
| `paginate(total => …, per_page => 20, page => …, window => 2)` | výpočet stránkování (`page`, `pages`, `offset`, `limit`, `first`, `last`, `prev`, `next`, `list`). Stojí za `$WEB->paginate` |
| `pager_labels($kod)` | texty ovládacích prvků stránkování `{ nav, prev, next, page }` pro kód jazyka (neznámý = anglicky); `$WEB->paginate` je přidává do výsledku jako `labels` a šablona `templates/pagination.html` je použije, když web nemá vlastní texty `rb.pagination.nav` / `prev` / `next` |

Neplatná hodnota (text místo čísla, nulové datum) dá prázdný řetězec, ne výjimku. Výstup funkcí `number`,
`money` a `date` obsahuje jen číslice, oddělovače a texty z tabulky zvyklostí.

### `Libs::Json`

| Funkce | Popis |
| --- | --- |
| `decode($bajty, $hloubka)` | text JSON → data Perlu; na nejvyšší úrovni musí být objekt nebo pole. Řetězce a klíče vrací jako bajty UTF-8, `true` / `false` jako 1 / 0, `null` jako `undef`. `undef` s důvodem v `$Libs::Json::ERROR` (`empty`, `invalid`, `depth`, `scalar`); nejvyšší hloubka vnoření je `$hloubka`, výchozí `$Libs::Json::MAX_DEPTH` = 32. Stojí za `$USER->getJsonBody` |
| `encode($data)` | data Perlu → text JSON v bajtech UTF-8, klíče v abecedním pořadí; `\1` a `\0` dají `true` a `false`, `undef` a objekt `null`. Bajty, které nejsou platné UTF-8, nahradí znakem U+FFFD; data, která převést nejdou (kód, cyklický odkaz), dají `undef`. Stojí za `$WEB->printJson` |

### `Libs::Password`

| Funkce | Popis |
| --- | --- |
| `hash($heslo, cost => 12)` | hash pro uložení: bcrypt `$2b$<cena>$…` (60 znaků, sůl 16 bajtů z `/dev/urandom`); `undef` s důvodem v `$Libs::Password::ERROR` (`empty`, `too_long`, `nul`, `cost`, `unsupported`, `crypt`). Stojí za `$USER->hashPassword` |
| `verify($heslo, $hash)` | 1 / 0 v konstantním čase, `undef` pro neznámý formát hashe. Stojí za `$USER->verifyPassword` |
| `identify($hash)` | formát uloženého hashe: `{ scheme => 'bcrypt', id => '2b', cost => 12 }`, `{ scheme => 'sha512' \| 'sha256', id => '6' \| '5', rounds => … }`, nebo `undef` (prázdná hodnota, otevřené heslo, md5, vlastní formát webu) |
| `needs_rehash($hash, cost => 12)` | 1, když hash neodpovídá tomu, co dnes vytvoří `hash()` (jiné schéma, označení, cena). Stojí za `$USER->passwordNeedsRehash` |
| `dummy($heslo, cost => 12)` | výpočet naprázdno pro účet, který neexistuje nebo nemá heslo — odpověď pak trvá stejně dlouho; vrací vždy 0. Volá ho `$USER->verifyPassword` s `undef` místo hashe |
| `supports($schema)` | 1, když `crypt()` systému umí schéma `bcrypt`, `sha512` nebo `sha256` (zjišťuje se jednou za proces) |
| `scheme()` | schéma nových hashů: `bcrypt`, náhradní `sha512` (systém bez `libxcrypt`), nebo `undef` (`crypt()` neumí ani jedno — `hash()` pak vrací `undef`) |
| `valid_cost($cena)` | cena bcrypt jako číslo 4–31, nebo `undef` |

V image `pwe-base` je `libxcrypt`, nové hashe jsou tedy vždy bcrypt. Heslo delší než 72 bajtů a heslo
s nulovým bajtem `hash()` odmítne — bcrypt by ho potichu zkrátil ([11](11-uzivatele-a-prava.md#hesla)).

## Klient `pwe.js`

| Funkce | Popis |
| --- | --- |
| atributy `data-pwe-ajax`, `data-pwe-href`, `data-pwe-src`, `data-pwe-dst`, `data-pwe-ajaxform`, `data-pwe-confirm`, `data-pwe-autosubmit` | chování zapnuté atributem prvku, bez skriptu ve stránce — [10](10-ajax.md#atributy-data-pwe-) |
| `replaceHTML(url, src, dst)` | GET + `ajax_request=1`, odpověď JSON `REPLACE`; `src` = element s indikátorem průběhu |
| `replaceHTMLSimple(url, src, dst)` | GET, odpověď HTML do `dst` |
| `AjaxFormAppender($form)`, `pweAjaxSubmit($form, event)` | formulář odesílaný AJAXem (JSON `REPLACE`, chybový stav → messenger, upload s procenty); po úspěchu formulář vynuluje, odroluje jen podle messengeru v odpovědi (`disable_scrolltomessenger` respektuje); doplní pole `csrf_token`, když ho formulář nemá. Formulář s atributem `data-pwe-ajaxform` volání nepotřebuje; `pweAjaxSubmit` odešle formulář hned |
| `pweTarget($prvek, atribut)` | prvky podle selektoru v atributu `data-pwe-src` / `data-pwe-dst` (`none` = `null`, bez atributu prvek sám) |
| událost `pwe:content` | vyvolá se na prvku, do kterého `pwe.js` vložil odpověď AJAXu, a probublá na dokument (`pweContentChanged($prvek)`) |
| `getAjaxAppender(src, dst)` | společné nastavení `$.ajax` (každý chybový stav → `#messenger-body` z chybové stránky do `#messenger`, jinak `Error <kód>`; `AjaxRedirect`) |
| `pweCsrfToken()`, `pweAjaxHeaders(url)`, `pweIsLocalUrl(url)`, `pweAjaxUrl(url)` | token session (`<meta name="csrf-token">`, jinak první pole `csrf_token`); hlavičky AJAX requestu (`X-CSRF-Token` jen pro vlastní web); je adresa na vlastním webu; adresa s `ajax_request=1` |
| `scrollToMessenger()` | odroluje na `#messenger` |
| `pweConsent.get()`, `pweConsent.has(kategorie)` | stav souhlasu s cookies `{ decided, version, <kategorie>: true\|false }`; `has('necessary')` je vždy `true` |
| `pweConsent.set(volba)`, `pweConsent.open()` | uloží volbu (`['analytics']`, `{analytics: true}`, `true` = vše, `false` = jen nezbytné), skryje lištu, spustí odložené skripty (`<script type="text/plain" data-pwe-consent="…">`) a vyvolá událost `pwe:consent`; `open()` zobrazí lištu s výběrem. Ovládací prvky: `data-pwe-consent-action="all \| necessary \| settings \| save \| open"`; zaškrtávací pole kategorie ve výběru má `data-pwe-consent-category="<kategorie>"` |
| `addprogress(dst, 'start'\|'end')`, `addpercent_progress(dst, pct)` | `ajaxprogress.js` — indikátory průběhu |
