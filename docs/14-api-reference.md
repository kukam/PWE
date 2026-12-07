# 14 — API reference

Přehled veřejných metod objektů, které má kód webu k dispozici. Zdrojem pravdy je POD ve zdrojácích
enginu v adresáři `PWE/` (v kontejneru `perldoc /PWE/PWE/Libs/Web.pm`); zde je výtah s tím, co stránky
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
| `isDevelopment()` | 1/0 — vývojový režim (`pwe.development` čtené přísně: jen `1`, `true`, `yes`, `on`) |
| `isExistValue($sekce, $klic)` | 1/0 existence klíče (i s `undef`) |
| `getHome()`, `getCore()` | kořen webu (`pwe.home`) / kořen enginu (`pwe.core`, adresář `PWE/`) s koncovým lomítkem |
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
| `setRequestId($id)`, `getRequestId()` | id requestu v záznamech logu (nastavuje engine z hlavičky `X-Request-Id`, jinak náhodné); `getRequestId()` se hodí do vlastních hlášení a odpovědí API |
| `mask($nazev, $hodnota)` | hodnota bezpečná pro log: `***` pro parametr s citlivým názvem (`pass`, `pwd`, `heslo`, `secret`, `token`, `csrf`, `authpw`, `api_key`, `cookie`, `authorization` + `log.mask_params`), jinak jeden řádek zkrácený na 120 znaků — `$LOG->info("login:" . $LOG->mask('login', $login))` |
| `sendErrorReport($typ, $kdo, $metoda, $chyba)` | e-mailový report (volají loadery; stejná chyba nejvýše jednou za `log.error_report_interval`). Z prostředí requestu obsahuje v plném znění jen proměnné popisující request; z `QUERY_STRING`, `REQUEST_URI` a `HTTP_REFERER` jen názvy parametrů a hodnoty `page`/`func`, z cookie jen názvy, ostatní `[skryto, N znaku]` (výjimky `log.error_report_env_allow`) |

Záznam logu je vždy **jeden řádek** tvaru `[čas] ip [pid:id requestu] [E|W|I|D|d] Balíček:řádek :: text`
— znaky nového řádku v textu se zapisují jako `\n`, řídicí znaky jako `\xNN`, délku omezuje
`log.max_line_length` ([16 — Nástroje a ladění](16-nastroje.md#log)).

## `$VALIDATE` — `Libs::Validate`

| Metoda | Popis |
| --- | --- |
| `validate([$metoda, $klic_chyby, @args])` | spustí validátor; `undef` = OK, jinak `$klic_chyby` |
| `is_email($v)`, `is_language($v)`, `is_regx($v, $re)`, `isnot_regx($v, $re)`, `is_percent($v)`, `is_md5hex($v)`, `is_zipcode($null, $v)`, `validate_decimal_vat($v)`, `escape_jsinjection($v)` | vlastní validátory enginu |
| `secure_compare($a, $b)` | porovnání v konstantním čase (1 / `undef`; `undef` a prázdný řetězec nesouhlasí nikdy) — tajné klíče, tokeny |
| `is_same($v, $ocekavana)`, `is_local_url($url)`, `is_utf8($v)` | řetězcová rovnost; místní adresa (pro návratové URL); platné UTF-8 |
| `escape_html($v)`, `escape_js($v)` | escapování hodnoty z kódu: do HTML (text i atribut) / do řetězcového literálu JavaScriptu |
| `is_integer`, `is_numeric`, `is_hex`, `is_oct`, `is_between($v,$min,$max)`, `is_greater_than($v,$n)`, `is_less_than($v,$n)`, `is_equal_to($v,$x)`, `is_even`, `is_odd`, `is_alphanumeric`, `is_printable` | z `Data::Validate` (v `rules`: `['is_between', 'err', 'parameter', 1, 99]`, meze včetně) |
| `is_int`, `is_tinyint`, `is_smallint`, `is_mediumint`, `is_bigint`, `is_float`, `is_double`, `is_decimal`, `is_char`, `is_varchar`, `is_enum`, `is_boolean`, `is_bit`, `is_binary`, `is_varbinary`, `is_tinyblob`, `is_date`, `is_datetime`, `is_timestamp` | z `Data::Validate::MySQL` (datum se ověřuje i proti kalendáři) |
| `is_sql_int($driver,$v,$unsigned)`, `is_sql_tinyint`, `is_sql_varchar($driver,$v,$size)`, `is_sql_enum($driver,$v,\@vals)`, `is_sql_decimal($driver,$v,$p,$s,$unsigned)`, `is_sql_boolean($driver,$v)` | typy podle driveru (používá DAO) |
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
| `getSid()`, `getIP()`, `getUserAgent()`, `getCGI()` | session id, IP, User-Agent, objekt CGI |
| `isHttps()`, `isNewSid()` | request přišel přes HTTPS (`HTTPS` = `on`/`1`); sid vzniklo v tomto requestu |
| `regenerateSid()` | nové session id (`C0`/`C1` + 32 hex z `/dev/urandom`) uložené do objektu; vrací ho. Stav se uloží pod nové sid, soubor starého se smaže, mění se i token CSRF. Po přihlášení proti session fixation — web s DB session volá `Services::Session::regenerate()`. Cookie pošle další `printHttpHeader()` sám |
| `destroySession()` | odhlášení: vymaže opts a uid, vrátí výchozí jazyk, vydá nové sid (vrací ho); skupiny nemění. Web s DB session volá `Services::Session::destroySession()` |
| `csrfToken()`, `checkCsrfToken($hodnota)` | token session proti CSRF (32 hex, odvozený ze sid, neukládá se) a jeho ověření v konstantním čase (1/0) |
| `genToken($bajtu)`, `genTokenUrl($bajtu)` | náhodný token z `/dev/urandom`: hex (výchozí 16 bajtů = 32 znaků, nejvýš 1024 bajtů), resp. base64url bez `=` (22 znaků); při selhání zdroje náhody `die` |
| `maskSid($text)` | text se session id zkráceným pro log |
| `getValue($klic, $podklic, $default)` | atribut objektu (`env`, `HTTP_HOST`), `language`, `page`, … |
| `getUid()`, `setUid($uid)` | id přihlášeného uživatele (nastavuje aplikace) |
| `addGroup($g)`, `deleteGroup($g)`, `existGroup($g)`, `getGroup()` | skupiny (role) |
| `setLanguage($lang)` | jazyk (jen z `http.languages`), ukládá se do opts |
| `setOpts($data, $klic, $podklic)`, `getOpts($klic, $podklic, $default)`, `delOpts($klic, $podklic)` | data mezi requesty |
| `setMessenger($html)`, `getMessenger()`, `existMessenger()` | flash zpráva v opts (stránky používají `$WEB->setMessenger`) |
| `markMessenger('old'\|'new')`, `isStaleMessenger()` | stav zprávy uložené mimo opts (volá úložiště zpráv, např. vzhled nad `Services::Session`): chybová stránka podle něj pozná zprávu, která zůstala z dřívějšího requestu, a nezobrazí ji místo textu chyby |
| `saveUploadFile($param, $home, $path, $rewrite, \%omezeni)` | uloží nahrané soubory; vrací `($error, @names)`. Jméno od klienta očistí, soubory začínající tečkou a se spustitelnou příponou (i uprostřed jména; plus `pwe.upload_deny_ext`) odmítne; pátý argument `{ext => […], max_size => N, max_files => N, rename => 'random'\|'slug'\|sub}` omezuje typ, velikost, počet a jméno — uváděj ho vždy ([13 — Cookbook](13-cookbook.md#2-upload-souboru)). Chyby: `error_parameter_is_empty`, `error_file_type`, `error_file_size`, `error_file_count`, `error_file_is_exist`, `error_file_write`. Cílový adresář bývá veřejně servírovaný |
| `newRequest(...)`, `flush()` | volá engine |

## `$WEB` — `Libs::Web` (a vzhled)

Vzhled webu (`Sites/Default`) tyto metody buď deleguje, nebo obaluje (`printHtmlHeader`,
`printHtmlLayout`, `printAjaxLayout`, `setMessenger`, `existMessenger`) a přidává
`getDefaultTemplateValues()` a `getMessenger()`. Celé API má na vzhledu k dispozici jen stránka, jejíž
vzhled má metodu `AUTOLOAD` (vzhled z generátoru ji má) — přes ni se na `Libs::Web` dostanou i metody
přidané ve verzi 3.0.0 (`redirect`, `url`, `absUrl`, `setMeta`, …). `Libs::Web::getMessenger()`
deleguje na `Libs::User`; vzhled webu s databází čte zprávu z DB session
([07](07-vzhled-site.md#modul-vzhledu)).

| Metoda | Popis |
| --- | --- |
| `setIDP($idp)`, `getIDP()` | id stránky (v šablonách `idp`; výchozí `unknownidp`) |
| `printHttpHeader(type => $typ, %volby)` | HTTP hlavičky odpovědi (sestavuje je engine, bez šablon); typy a volby `status`, `headers`, `cache`, `cookie`, `log_output` v [10 — AJAX](10-ajax.md#typy-http-hlaviček). Přidává session cookie s atributy `http.cookie_*` a hlavičky `http.security_headers` |
| `redirect($url, status => $kod, external => 0\|1, headers => {…})` | přesměrování: `303` po jiné metodě než GET/HEAD, jinak `302` (nebo `status`); při AJAX requestu hlavička `AjaxRedirect`. Cíl musí být místní, jinak se nahradí kořenem webu a zaloguje chyba; `external => 1` kontrolu vypíná |
| `isLocalUrl($url)` | 1/0 — adresa bez hostu (podle `is_local_url`), nebo `http(s)://` s hostem requestu či `http.base_url` |
| `url(page => …, func => …, %parametry)` | relativní adresa `<skript>?page=…&func=…&k=v` se zakódovanými parametry (pořadí `page`, `func`, ostatní abecedně; pole = opakovaný parametr, `undef` se vynechá); v šablonách `pwe.url(…)` |
| `absUrl(page => …, …)`, `absUrl($cesta)` | absolutní adresa: kořen webu + `url(…)` nebo cesta. Kořen: `http.base_url` se schématem je závazná; jinak schéma a host requestu, mimo request `http.base_scheme` + host z `http.base_url`; připojí `http.http_host_path`. V šablonách `pwe.abs_url(…)` |
| `setMeta(%meta)`, `getMeta()` | metadata stránky (`title`, `description`, `keywords`, `canonical`, `robots`, `og => {…}`) pro `templates/meta.html`; volání se slučují, `undef` klíč maže |
| `getMessenger()` | vrátí a smaže flash zprávu (`$USER->getMessenger()`) |
| `isDevelopment()`, `isOutputStarted()` | vývojový režim (1/0); render vrstva už v requestu něco vytiskla — 1 po `printHttpHeader`, `printHtmlHeader`, `printHtmlLayout` nebo `printAjaxLayout` (engine podle toho nepřipojuje chybovou stránku za rozepsanou odpověď) |
| `setSessionCookie($on)` | `0` = v tomto requestu neposílat session cookie (totéž co volba `cookie => 0` u `printHttpHeader`, ale pro všechny hlavičky requestu), `1` = zase posílat |
| `printHtmlHeader(%tmpl)` | `<head>` z `layout_header` (z `%tmpl`, jinak atribut vzhledu); `title => …` |
| `printHtmlLayout(html_main => $cesta, %tmpl)` | tělo z `layout_body`; doplní `messenger` |
| `printAjaxLayout(ajax_id => \@ids, ajax_tmpl => \@tmpl \| ajax_html => \@html, ajax_data => \%data\|\@data)` | JSON `REPLACE` (+ messenger) |
| `setMessenger($tmpl, %tmpl)` | vyrenderuje šablonu a uloží jako flash zprávu |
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
| `error($dbid)`, `getError($dbid)`, `getErrorMsg($dbid)` | chyba poslední operace |
| `getDAO($dbid, $table, $id\|{where, conds}\|{disable_db_pooler => 1})` | DAO objekt |
| `sessionLock($dbid, $name, $wait)`, `sessionUnlock($dbid, $name)` | pojmenovaný zámek databázového spojení (pool 0): 1 = držíme / uvolněno, 0 = drží ho jiný proces / nedrželi jsme, `undef` = ovladač zámek neumí nebo chyba; `$wait` s (výchozí 0). Není součástí transakce ([09](09-databaze-a-entity.md#zámek-pro-úlohy-sessionlock)) |
| `endRequest()` | hranice requestu (volá engine): rollback rozpracované transakce na všech spojeních (nepotvrzený zápis zaloguje jako chybu), vynulování chyby a sdílených DAO objektů; vrací počet zahozených transakcí se zápisem |
| `getDAOList($dbid)`, `getDaoMetaData($dbid)` | tabulky / struktura |
| `getDbDriver($dbid)`, `getDbidList()`, `getDbIdPoolList($dbid)`, `getDBIObject($dbid, $pool)` | informace o spojeních |
| `ping($dbid, $pool)`, `testConnection()`, `reconnect($dbid)`, `disconnect($dbid)` | správa spojení (volá engine) |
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

### `Services::UserAccount` (vygenerovaný ve webu; tutoriál přidává `login`, `logout`, `isLoggedIn`)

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

`addEmailToQueue(%mail)`, `sendAllEmail(limit => $n)` (vrací počet odeslaných; běží pod zámkem fronty,
druhý souběžný běh vrátí 0), `updateSendResult($mid, $stav)` — [08](08-sluzby.md#email--fronta-e-mailů).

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
`send()` nekončí výjimkou — vrací `undef`, nebo text chyby. Přílohy se otevírají jen pro čtení, hodnoty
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
k nástrojům mění `identify` a `convert`. Detail v POD `PWE/Libs/Pics.pm`.

## Loadery (`Libs::Pages`, `Libs::Sites`, `Libs::Services`, `Libs::Entities`)

Veřejné metody loaderů (`getLoadPagesList()`, `isExistPage($p)`, `isExistPageFunc($p, $f)`,
`getPageObject($p)`, `getLoadServicesList()`, `isExistService($s)`, `getServiceObject($s)`,
`getLoadSitesList()`, `isExistSite($s)`, `getSiteObject($s)`) používá `pwe.fcgi` a nástroje.
`Libs::Pages` má od verze 3.0.0 navíc `callPageFunc($page, $func, $internal)` (třetí argument = volání
enginem: přeskočí kontrolu `internal`, metody a tokenu), `getRejectReason()` (proč poslední volání akci
nezavolalo: `method`, `access`, `csrf`, `internal`, `validation`, `crash`), `getAllowedMethods($page, $func)`,
`isKnownMethod($metoda)` a `isMethodDeclared($page, $func, $metoda)`.
`get…Object` pro neznámý název nevrací spolehlivě `undef` (vrací výsledek zalogování chyby) —
existenci ověř napřed metodou `isExist…`.
Moduly webu objekty loaderů nedostávají — závislosti mezi moduly se řeší výhradně injektáží
`Service_X` / `Site_X`.

## Klient `pwe.js`

| Funkce | Popis |
| --- | --- |
| `replaceHTML(url, src, dst)` | GET + `ajax_request=1`, odpověď JSON `REPLACE`; `src` = element s indikátorem průběhu |
| `replaceHTMLSimple(url, src, dst)` | GET, odpověď HTML do `dst` |
| `AjaxFormAppender($form)` | formulář odesílaný AJAXem (JSON `REPLACE`, chybový stav → messenger, upload s procenty); po úspěchu formulář vynuluje, odroluje jen podle messengeru v odpovědi (`disable_scrolltomessenger` respektuje); doplní pole `csrf_token`, když ho formulář nemá |
| `getAjaxAppender(src, dst)` | společné nastavení `$.ajax` (každý chybový stav → `#messenger-body` z chybové stránky do `#messenger`, jinak `Error <kód>`; `AjaxRedirect`) |
| `pweCsrfToken()`, `pweAjaxHeaders(url)`, `pweIsLocalUrl(url)`, `pweAjaxUrl(url)` | token session (`<meta name="csrf-token">`, jinak první pole `csrf_token`); hlavičky AJAX requestu (`X-CSRF-Token` jen pro vlastní web); je adresa na vlastním webu; adresa s `ajax_request=1` |
| `scrollToMessenger()` | odroluje na `#messenger` |
| `addprogress(dst, 'start'\|'end')`, `addpercent_progress(dst, pct)` | `ajaxprogress.js` — indikátory průběhu |

## Nástroje (`PWE/tools`)

Přehled skriptů, voleb a `make` cílů: [16 — Nástroje a ladění](16-nastroje.md).
