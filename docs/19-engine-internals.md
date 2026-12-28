# 19 — Vnitřní fungování enginu

Kapitola pro **údržbáře enginu** (`PWE/Libs/`, `PWE/pwe.fcgi`). Autoři webů ji nepotřebují.
Pravidla změn v enginu: každá oprava má regresní test v `PWE/t/`, `make test` a `make compile`
zelené, záznam v `PWE/CHANGELOG.md`, změna kontraktu = zvýšení `PWE/VERSION`.

Engine je celý v adresáři `PWE/` v kořeni repozitáře (v kontejneru `/PWE/PWE`). V kódu a konfiguraci
se tento adresář nazývá **kořen enginu** a nese historické jméno „core“: klíč `pwe.core`, proměnná
`PWE_CONF_pwe_core`, metody `getCore()`/`coreVersion()`, seznamy `pwe.core_pages` atd. Tyto názvy
jsou kontrakt a s názvem adresáře nesouvisejí.

## Vstupní bod a FastCGI smyčka

[`PWE/pwe.fcgi`](../PWE/pwe.fcgi):

- `dirname`/`basename` skriptu se odvodí ručně (kvůli relativnímu i absolutnímu spuštění, cronu).
- Kořeny: `pwe.home` (web) z `PWE_CONF_pwe_home` (jinak adresář skriptu), `pwe.core` (engine, adresář
  `PWE/`) z `PWE_CONF_pwe_core` (jinak adresář skriptu). `@INC` se seřadí tak, aby web byl před enginem
  (odstranění a `unshift`).
- `Libs::Config::checkCoreVersion` ověří `pwe.require_core` proti `PWE/VERSION`; při nesplnění
  skript skončí s chybou.
- Limity uploadu z conf (`cgi_disableupload` → `$CGI::DISABLE_UPLOADS`, `cgi_maxfilesize` →
  `$CGI::POST_MAX`); `FCGI_DAEMONIZE` → `daemonize()` (fork + `setsid`). Dočasné soubory uploadu
  zakládá CGI.pm 4.x přes `File::Temp`, který se řídí proměnnou `TMPDIR` — engine ji proto pro request
  s tělem `multipart/*` na dobu čtení requestu nastaví na `<pwe.home><pwe.cgi_tmpdirectory>cgitemp/`
  (`upload_tmp_conf`, `upload_tmpdir`; adresář 0700, ne v servírované cestě) a pak vrátí.
  `pwe.cgi_maxopentries` nemá účinek (`$CGITempFile::*` nové CGI.pm nečte).
- **Socket** otevírá engine sám, až po startu všech singletonů (`listen_socket`): `FCGI::OpenSocket`
  nad hodnotou `FCGI_SOCKET_PATH`, `chmod` jen unix socketu (`FCGI_SOCKET_PERM` čtená osmičkově,
  výchozí 0770; socket vzniká s maskou 0177) a request FastCGI předá do `$CGI::Fast::Ext_Request`.
  `CGI::Fast` to sám dělat nesmí: svůj parametr `socket_perm` i `FCGI_SOCKET_PERM` čte desítkově
  (`'0770'` = práva 1402) a `chmod` zkouší i u adresy `host:port`. Zda jde o adresu TCP, určuje
  `socket_is_tcp` stejným pravidlem jako knihovna FastCGI (za první dvojtečkou nenulové číslo portu).
  Bez `FCGI_SOCKET_PATH` engine převezme socket zděděný po webserveru (deskriptor 0), jinak obslouží
  jeden request z prostředí a skončí (CGI režim).
- **Smyčka** `while (my $CGI = next_request()) { … }`; po každém průchodu `undef @CGI::QUERY_PARAM`.
  `next_request` volá `CGI::Fast->new()` a rozlišuje, proč se vrátil bez requestu — výsledek `Accept`
  si pamatuje třída `PWE::Request` (potomek `FCGI`; `CGI::Fast` ho zahazuje): `EINTR` = jiný signál,
  zkusit znovu; `EAGAIN` = žádné spojení nečeká, počkat (`wait_connection`: `select` nejdéle 1 s);
  cokoli jiného = konec smyčky. Na Linuxu je naslouchající socket **neblokující**, takže knihovna
  v `accept()` nikdy nezůstane viset a příznak ukončení se zkontroluje nejpozději za sekundu — samotné
  přerušení `accept()` signálem nestačí (signál těsně před vstupem do `accept()` čekání nepřeruší
  a knihovna se po prázdném spojení vrací do `accept()` sama). Jinde zůstává socket blokující.
- **Ukončení** (`SIGTERM`, `SIGUSR1` → `terminate`): handler jen nastaví příznak `$STOP`, během startu
  zavolá `Libs::MyDBI::requestStop()`, zakáže knihovně další accept (`LastCall`) a zavře naslouchající
  socket. Rozpracovaný request doběhne (po dobu requestu mají handlery příznak `SA_RESTART`, aby signál
  nepřerušil čtení těla ani odesílání odpovědi — `signal_restart`), po smyčce se výslovně dokončí
  (`Ext_Request->Finish()`), pak `end()` (odpojení databází, lze volat opakovaně i před vznikem `$DBI`)
  a kód 0. Start `Libs::MyDBI->new` běží v `eval`: výjimka `Startup interrupted by termination request`
  po signálu = kód 0 (`startup_failed`), jiná chyba se vyhodí znovu beze změny. Handlery se nastavují
  už v bloku `BEGIN` před načtením `FCGI` — knihovna by si jinak na `TERM` a `USR1` pověsila vlastní.
  Chyba čekání na request = `[E]` a kód 1. Popis pro provozovatele:
  [17 — Běh procesu enginu](17-nasazeni.md#běh-procesu-enginu); testy `PWE/t/24-shutdown.t`.

Engine tím závisí na vnitřnostech `CGI::Fast` (`$CGI::Fast::Ext_Request`) a `FCGI` (dědění z třídy
`FCGI`, `FAIL_ACCEPT_ON_INTR`, `LastCall`); změnu jejich chování po aktualizaci balíčků odhalí
`24-shutdown.t`.

Vedle něj leží [`PWE/debug.cgi`](../PWE/debug.cgi): přes `require` načte tentýž `pwe.fcgi`, jen pod
jménem `debug.cgi` — slouží k ladění ve VS Code přes nginx location `/debug.cgi`
([16 — Nástroje a ladění](16-nastroje.md)).

Singletony se staví jednou a žijí po celou dobu procesu — proto stav requestu patří do `$USER`.

### Obsluha requestu (`handle_request`)

Výjimka už při **čtení requestu** (`CGI::Fast->new` v `next_request` — typicky nejde založit dočasný
soubor uploadu: souborový systém jen pro čtení, plný disk) proces neukončí: `read_failed` zapíše
`[E] Request se nepodarilo nacist: …`, klient dostane textovou odpověď 500 a smyčka pokračuje.

Tělo smyčky je funkce `handle_request` volaná v `eval`: výjimka, která z ní unikne (hook služby
nebo vzhledu, session, chybová stránka), proces neukončí — `request_failed` ji zaloguje
(`REQUEST page:… func:… [ CRASHED ]`), pošle report a odpoví 500 (chybovou stránkou, případně
nouzovým textem `plain_response`). Pořadí kroků:

1. **id requestu** z hlavičky `X-Request-Id` (znaky `A-Za-z0-9._-`, nejvýš 64), jinak
   `$USER->genToken(6)`; `$LOG->setRequestId`;
2. **metoda**: `HEAD` se zpracuje jako `GET` a tělo odpovědi se zahodí; metoda mimo
   `http.allowed_methods` → prostá odpověď 405 s `Allow` ještě před session;
3. **sonda** (`is_health_request` → `health_response`): `200 ok` / `503 unavailable` podle pingu
   databázových spojení, bez session;
4. `page`/`func` z těla, jinak z query stringu (`url_param`), jinak výchozí; `OPTIONS` → 204
   s `Allow`, pokud akce `OPTIONS` sama nedeklaruje v atributu `method`;
   **údržba** (`maintenance_retry`: `pwe.maintenance`, soubor `pwe.maintenance_file`, výjimky
   `pwe.maintenance_allow` přes `ip_in_list`): request na stránku končí v `maintenance_response`
   (503, `Retry-After`, `templates/Maintenance.html` nebo JSON) bez session, služeb a databáze;
   statický soubor se během údržby vydá bez session a `$DBI->testConnection()` se nevolá;
5. `pwe.utf8_check` (400), routing podle `SCRIPT_FILENAME` (stránka / soubor / adresář / zakázaná
   cesta `pwe.static_deny_status` / 404); statický soubor a 404 mimo stránky s
   `pwe.static_session => 0` bez session, služeb a vzhledu (`static_is_light`,
   `$WEB->setSessionCookie(0)`). **Hezké adresy** (`http.routes`): hned po `route()` — tedy před
   `OPTIONS` a údržbou — zkusí `$WEB->matchRoute(route_path($env, $typ))` výsledek `notfound`
   (cesta = `SCRIPT_FILENAME`) a `page` (cesta = `REQUEST_URI` dekódovaná z procent, pro webserver,
   který adresu na skript přepisuje). Shoda nastaví `page`, `func` a typ `page`; části cesty se po
   načtení parametrů zapíšou přes `$USER->setParameter` (s kontrolou UTF-8) a přepíšou `page`
   a `func` z requestu. Bez shody a s `http.routes_redirect` pošle `route_redirect` pro `GET`/`HEAD`
   stav 301 (`plain_response`, bez session). `Libs::Web::routes()` tabulku sestaví jednou za proces;
6. `$USER->newRequest`, `$SITES`/`$SERVICES->newRequest`, `$PAGES->callPageFunc` — kolem něj
   `request_timer($PAGES->getTimeout($page, $func))`: budík `alarm`, jehož handler (`request_timeout`,
   instalovaný `POSIX::sigaction` s `SA_RESTART`, aby nepřerušil čtení a zápis) vyhodí výjimku se
   začátkem `Libs::Loader::TIMEOUT_ERROR()` a nařídí se znovu za 2 s pro případ, že ji kód stránky
   spolkne. Loader po takové výjimce budík vypne; `handle_request` z výsledku udělá 503, pokud
   odpověď ještě nezačala;
7. číselný výsledek 400–599 → `render_error`: 400/401/404/500 metodami `e400`…`e500` stránky
   `errorPage`, ostatní její metodou `status` (vlastní `errorPage` bez `status`: 403 → `e401`, jinak
   `e500`); k 405 přidá `Allow`, k 403 z kontroly tokenu text `error_csrf`. Když už render vrstva
   v requestu něco vytiskla (`$WEB->isOutputStarted()`), chybová stránka se nepřipojuje a do logu jde
   `Response already started …`;
8. `finish_request`: `flush` vzhledů, služeb, `$WEB`, `$USER`, pak **`$DBI->endRequest()`** (rollback
   rozpracovaných transakcí, nepotvrzený zápis = `[E]`) a záznam requestu `$LOG->request(…)` — řádek
   `Page printed : …` se stavovým kódem, který odpověď nesla (`$WEB->responseStatus()`, přečtený před
   `flush`), a dobou od přijetí requestu.

### Příkazová řádka (`--cli`)

Blok `BEGIN` v `pwe.fcgi` zpracuje `--cli` ještě před načtením CGI.pm: argumenty `název=hodnota`
zakóduje do `QUERY_STRING`, nastaví `REQUEST_METHOD=GET` a z prostředí odstraní `FCGI_SOCKET_PATH`,
`SCRIPT_FILENAME`, `REQUEST_URI`, `HTTP_COOKIE`, `CONTENT_LENGTH` a `CONTENT_TYPE` — jen když prostředí
nemá žádnou z proměnných webserveru (`GATEWAY_INTERFACE`, `SERVER_SOFTWARE`, `SERVER_PROTOCOL`,
`SERVER_PORT`, `REMOTE_PORT`); jinak argument ignoruje. Stejná podmínka spolu s jednorázovým během
(`$ONESHOT`) rozhoduje o `$PAGES->setCli(1)`, tedy o tom, zda jdou volat akce s atributem `cli`;
FastCGI server ho má vždy 0. Standardní výstup requestu prochází třídou `PWE::CliFilter` (svázaný
`STDOUT`): zahodí hlavičky, z hlavičky `Status` si zapamatuje stav a tělo `text/html` odpovědi se
stavem 400 a víc nevypíše. Po requestu proces končí kódem 0, 4 (4xx) nebo 5 (5xx).

### Konfigurace z prostředí

`Libs::Config::new` po načtení `conf/web.conf` projde proměnné `PWE_CONF_*`: `_envSlot` najde klíč
(sekce se hledá od nejkratšího prefixu názvu; `dbi_<dbid>_<klic>` zvlášť), proměnné s příponou
`_FILE` (`_readSecret`) se zpracují dřív, takže proměnná bez přípony je přepíše. Pole dostane
položky oddělené čárkou, hash se nepřepisuje (poznámka v `envNotes()`, kterou `pwe.fcgi` zapíše do
logu, jakmile log existuje). `checkRequired()` (klíče z `pwe.require_conf`) volá `pwe.fcgi` po
kontrole `pwe.require_core`; chyba = `die` ještě před připojením k databázi.

## Loadery (Pages / Sites / Services / Entities)

Čtyři loadery jsou potomci jedné třídy **`Libs::Loader`** ([`PWE/Libs/Loader.pm`](../PWE/Libs/Loader.pm),
`use base qw(Libs::Loader)`). Společná třída drží to, co všechny dělají stejně; potomek dodává popis
typu, konstruktor a to, čím se typ liší. Dřívější jména metod (`loadPage`, `isExistService`,
`getSiteObject`, …) v potomcích zůstala se stejnou signaturou a návratovou hodnotou jako tenké obálky
nad obecnými metodami — kód enginu, nástrojů ani testů se kvůli společné třídě neměnil.

Postup při startu (v pořadí Entities → Services → Sites → Pages, takže závislost už existuje):

1. `findModules(@roots)` — projde kořeny z `Libs::Config::getModuleRoots($typ)`: adresář webu (vše)
   a adresář enginu (jen názvy z `pwe.core_<typ>`; `"*"` = vše). Akceptuje jen `Dir/Dir.pm`, řadí
   abecedně, stejný název ve webu vítězí; jiné adresáře přeskočí bez záznamu v logu.
2. `loadModule($name)` — ověří název (`validModuleName`: identifikátor Perlu, jinak
   `[E] … invalid … name`), načte soubor `require "<Typ>/<name>/<name>.pm"` (cesta k souboru — název se
   nikdy nevyhodnocuje jako kód) a zavolá konstruktor jako metodu třídy
   `<Typ>::<name>::<name>->new(loaderArguments($name))`; obojí v `eval` s `local $SIG{__DIE__}`.
   Selhání → `error` + `unloadModule`. Entity tuto metodu přepisují: instanci vytváří
   `createEntityObject($name, { disable_db_pooler => 1 })`.
3. `Class::Inspector->methods(..., 'full', 'public')` → seznam metod do `$self->{'methods'}->{$name}`
   (entity ho nemají).
4. `injectModules($name, $prefix, $registry, $text)` — metody `Service_X` / `Site_X` modulu
   **v abecedním pořadí** → `callModuleMethod($name, "Service_X", $objekt)`. Neexistující závislost =
   modul se odregistruje (`[E] … not exist!`).
5. `registerResourceBundle` (jen Pages): mapa rb souborů stránky (entity → injektované služby →
   injektovaný vzhled → stránka) do `Libs::Web::rb_map`, pro každý jazyk z `http.languages`
   (`rb.tmpl` = první jazyk, `rb_<LANG>.tmpl`).
6. `checkPageAtributes` (jen Pages, hned po registraci stránky): `[E]`, když má stránka atribut
   `throttle` a služba `Throttle` není dostupná; `[W] Page X: akce 'f' ma validaci (…) bez atributu
   'error' - …` pro akci s deklarativní validací bez atributu `error` — ne pro akci `json` a
   s `pwe.strict_validation` ani pro akci `cli` ([04](04-stranky.md#error--chybová-metoda-validace)).
7. `autostartModules()` — `autostart()` tam, kde existuje.

| Obecná metoda `Libs::Loader` | Obálky v potomcích |
| --- | --- |
| `findModules(@roots)` | `findPages`, `findSites`, `findServices`, `findEntities` |
| `validModuleName($name)` | `Libs::Entities::validName` |
| `loadModules(@names)`, `loadModule($name)` | `loadSites`, `loadServices`, `loadEntities`; `loadPage`, `loadSite`, `loadService`, `loadEntity` |
| `injectModules($name, $prefix, $registry, $text)` | `registerSite`, `registerService` |
| `autostartModules()`, `autostartModule($name)` | `autostarts`, `autostart` |
| `callModuleMethod($name, $method, $value)` → `(1, $návrat)` / `(0, undef)` neznámý modul nebo metoda / `(2, undef)` pád | `callServiceMethod`, `callSiteMethod`; `callPageMethod` převádí na 200/404/500 |
| `moduleCrashed($name, $method, $error)` | volá ji `callModuleMethod` po zapsání chyby (níže „Samoléčení“) |
| `unloadModule($name)` | `unloadPage`, `unloadSite`, `unloadService`, `unloadEntity` |
| `getLoadedList()`, `getModuleObject($name)`, `isLoaded($name)`, `hasModuleMethod($name, $method)` | `getLoad…List`, `get…Object`, `isExist…`, `isExist…Method` |

Co dodává potomek:

- **popis typu** `$self->{'loader'}` — konstantní hash uložený v konstruktoru: `kind` (`page`; název
  v textech logu a klíčích měření času), `store` (`pages`; klíč registru objektů v `$self`), `root`
  (`Pages`; začátek názvu balíčku a adresář), `label` (`PAGE`; označení v záznamu o pádu a v reportu),
  `loading` a `autoexec` (začátky textů logu — u stránek historicky s velkým písmenem, proto jsou
  v popisu typu celé);
- **`logAs($metoda, @args)`** = `$LOG->$metoda(@args)`, definovaná v balíčku potomka. `Libs::Log`
  zapisuje balíček a řádek volajícího a podle balíčku fungují filtry `log.filter_list`
  a `log.exclude_list`. `Libs::Loader` proto `$LOG` nikdy nevolá přímo: záznam nese balíček potomka
  (`Libs::Pages`, ne `Libs::Loader`) a filtry platí jako dřív;
- **`loaderArguments($name)`** — argumenty konstruktoru modulu (stránka dostává navíc strukturu
  s `access`, `services_list`, `sites_list`, `entities_list`);
- **přepsané obecné metody** tam, kde se typ liší: `Libs::Pages` přepisuje `unloadModule` (maže i cesty
  resource bundlů), `moduleCrashed` (odregistrovat, report, načíst znovu) a `unknownModule` (název přes
  `$LOG->mask`); `Libs::Entities` přepisuje `loadModule`, `unloadModule` a `unknownModule`
  (`getEntityObject` neznámé entity vrací `{}`, ostatní `get…Object` vrací `undef`).

Společná třída nemá vlastní stav ani proměnné na úrovni souboru; singletony (`my ($CONF, $LOG, …)`)
drží potomek a nastavuje je v `new()`. Metody volané při každém requestu (`isLoaded`,
`hasModuleMethod`, `getModuleObject`, `callModuleMethod`) čtou registr přímo — adresáře se procházejí
a třídy zkoumají (`Class::Inspector`) jen při načítání modulu, nikdy při běžném requestu. Vše výše
hlídá [`PWE/t/35-loader.t`](../PWE/t/35-loader.t). Blok `KOMODO` modulů je mrtvý kód pro IDE.

## Routing a volání stránky

`Libs::Pages::callPageFunc($page, $func, $internal)` (`$internal` = volání enginem, např. chybová
stránka: přeskočí kontrolu `internal`, metody a tokenu):

```
isExistPage / isExistPageFunc     ne → 404
checkRequest:
  internal->{f}                    akce jen pro engine → 404
  cli->{f}                         akce jen z příkazové řádky ($PAGES->isCli) → 404 (log info)
  method->{f}                      metoda requestu není povolena → 405 (+ Allow; log info)
  accessFunc                       ne → 401 host / 403 přihlášený ($USER->getUid)
                                   (func->{f} neprázdný ? func->{f} : access; prázdné = každý)
  CSRF (http.csrf_check,           metoda mimo GET/HEAD/OPTIONS bez platného tokenu
        csrf->{f} = 0 vypíná)      (csrf_token / X-CSRF-Token) → 403 (log warning)
  checkJson (json->{f})            POST/PUT/PATCH bez platného těla JSON → 415 / 413 / 400 (log warning);
                                   klíče objektu se stanou parametry requestu
  checkThrottle (throttle->{f})    služba Throttle započítá volání; nad limitem → 429 + Retry-After
                                   (log warning); výpadek počítadla s fail_open = 0 → 503; atribut
                                   špatného tvaru nebo bez služby → 500. Volání enginem se nepočítá
checkInputData                     chyby → error->{f}($errors); bez atributu error:
                                   akce json nebo pwe.strict_validation ? 400 : f($errors)
callPageMethod                     eval { local $SIG{__DIE__}='DEFAULT'; $obj->$f($arg) }
                                   die → log, unloadPage, sendErrorReport, reloadPage → 500
                                   návrat 1 → 200; jiné číslo se propaguje
```

Důvod, proč se akce nezavolala, drží `getRejectReason()` (`method`, `access`, `csrf`, `json`, `throttle`,
`throttle_error`, `internal`, `cli`, `validation`, `crash`) — `pwe.fcgi` podle něj doplní hlavičku `Allow`,
po odmítnutí limitem `Retry-After` (`getRetryAfter()`) a text chybové stránky. Chybu akce s atributem
`json` nevykresluje `errorPage`, ale `json_error` (`{ "error": { … } }` s chybami podle parametru
z `$USER->getFieldErrors()`); hlavičky CORS akce s atributem `cors` (`Libs::Pages::corsHeaders`) přidává
`pwe.fcgi` přes `$WEB->addResponseHeader` ještě před voláním akce a do odpovědi na `OPTIONS`. Výjimka
už při kontrole práv nebo validaci (např. neznámý validátor) se zaloguje jako
`PAGE : … FUNC: … access/validation [ CRASHED ]` a končí 500. Při načtení stránky loader varuje na akci
s validací bez atributu `error`. Hodnoty parametrů v záznamech validace prochází `$LOG->mask`.

`checkInputData`: `replace → defined → validate → rules → exist → unique`, každá další fáze jen
bez chyb předchozí. Metody `checkDefined`, `checkParameters` (validate), `checkRules`,
`checkExist`, `checkUnique`, `replaceInputParameters`; zápis `param#sloupec` řeší `getPnameCname`.
Kontroly nad entitou sdílejí kostru: `filledParam` (rozloží zápis parametru a vrátí jeho neprázdné
hodnoty — prázdná se přeskakuje jednotlivě), `invalidParam` (klíč chyby do pole + záznam
`Invalid input parameter …`), `validateByEntity` (společné tělo `validate` a `unique` nad
`$ENTITIES->validate`) a `checkNested` (průchod vnořenými hashi atributu **v abecedním pořadí klíčů**,
i pro `defined`). Liší se jen tím, s jakou instancí entity pracují a jaký klíč chyby vracejí:
`exist` sdílená instance + dotaz na existenci (`error_exist__…` / `error_not_exist__…`), `validate`
sdílená instance bez dotazu (`error_validate__…`), `unique` vlastní instance pro každou hodnotu
primárního klíče (`error_validate_unique__…`).
Validační chyby vstupu návštěvníka se logují přes `logInputError` úrovní z `log.validation_level` (výchozí `[W]`).

`reloadPage` po pádu znovu vytvoří objekt **a** zopakuje injektáž i registraci rb (bez toho by
stránka přišla o služby a texty). `require` už načteného modulu (`%INC`) kód nerekompiluje —
reload znamená jen novou instanci; oprava zdrojáku vyžaduje restart procesu.

## Samoléčení a reporty

Pád metody modulu odchytí `Libs::Loader::callModuleMethod`: `chomp $@` → `error` (text výjimky
a `TYP : X METHOD: m [ CRASHED ]`) → `moduleCrashed($name, $method, $error)`. U **stránky**
(`Libs::Pages::moduleCrashed`): `unloadPage` → `$LOG->sendErrorReport(TYP, $name, $method, $error)` →
`reloadPage` (nová instance, injektáž, rb a znovu `autostart`) → 500. U **služby nebo vzhledu** (hook
i metoda volaná loaderem; výchozí `Libs::Loader::moduleCrashed`) se jen pošle report a **instance
zůstává** — stránky, které ji mají injektovanou, by po jejím znovuvytvoření držely starý objekt. Report (místo, chyba,
prostředí requestu — z něj v plném znění jen proměnné popisující request, ostatní
`[skryto, N znaku]`, výjimky `log.error_report_env_allow`) jde e-mailem přes `Libs::Send` na
`web.email_admin` přes servery z `pwe.smtp_servers`;
stejná chyba (`TYP:název:metoda`) nejvýše jednou za `log.error_report_interval` s, potlačené se
počítají do dalšího reportu.

## `Libs::User`

- `newRequest`: session id musí mít přesně tvar prefix `C0` (HTTP) / `C1` (HTTPS) + 32 hex znaků,
  jinak se vygeneruje nové (`generateSid`: prefix + 16 bajtů z `/dev/urandom`, `randomBytes`; při
  selhání zdroje náhody `die`). Do 2.2.0 stačil libovolný hex (`is_md5hex`), do 2.2.2 se sid počítalo
  z času a `rand`. Nastaví IP do logu, skupinu `guest`, načte opts (`pwe.enable_opt`,
  `save_opt_to = file`: `opts_dir/<3 znaky>/<sid>.bin`; soubor starší než `pwe.expire_opts_time`
  se nenačte a smaže). Parametr requestu `opt` ukládání neřídí. S `pwe.session_strict => 1` se sid
  z cookie, ke kterému se nenačetl žádný stav, nahradí novým (`sid_new`); soubor opts nového sid
  zapíše `registerSid` až těsně před odesláním cookie (`Libs::Web::cookieHeaders`), takže odpověď bez
  cookie soubor nezakládá. U DB session dělá totéž `Services::Session::newSession` (cookie bez řádku
  `session` → `regenerateSid`, žádný dotaz navíc).
- `regenerateSid`: nové sid stejným postupem, uloží do objektu a vrátí; `printHttpHeader` bere
  `cookie_id` z `getSid()` při každém volání, takže novou cookie pošle sám. Opts se ve `flush`
  zapíší už pod nové sid a soubor starého sid se smaže. `destroySession` navíc vymaže opts a uid.
- Token proti CSRF (`csrfToken`) je `HMAC-SHA256` ze sid zkrácený na 32 hex znaků — nikam se
  neukládá, platí, dokud platí sid; `checkCsrfToken` porovnává v konstantním čase.
- Opts: `language`, `options`, messenger; `lastpage`, `lastfunc`, `lastenv` a `lastparameters` jen
  s `pwe.opts_save_last => 1`. `flush` ukládá atomicky (`.tmp` + `rename`, práva 0600) a jen tehdy,
  když je co uložit — návštěvník bez stavu soubor nemá; při každém `pwe.opts_cleanup_every`-tém novém
  souboru uklidí expirované (`cleanupOpts`). Hodnoty uploadů (`Fh`) se ukládají jen jako název
  (`exportParameters`). `save_opt_to = db` → perzistenci dělá `Services::Session`.
- `saveUploadFile` očistí jméno od klienta (`cleanFileName`), odmítne skryté soubory a spustitelné
  přípony kdekoli ve jméně (+ `pwe.upload_deny_ext`), hlídá volby `ext`, `max_size`, `max_files`,
  `rename` (`checkUploadType`) a zapisuje bez přepsání existujícího souboru, pokud ho volající nepovolí.
- `flush` na konci kompletně vynuluje stav requestu.

## `Libs::Web`

- `genTmpl`: doplní automatické proměnné ([06](06-sablony-a-i18n.md)), sestaví `rb_list`
  (výchozí jazyk, pak jazyk uživatele), podle přípony zvolí volby TT. Objekt `Template` se drží
  v `template_cache` na kombinaci voleb po celou dobu procesu (dřív nový objekt na každý render —
  nejdražší část requestu). Po každém renderu `resetTemplateStash` vrátí objektu jeho kořenový stash — TT
  proměnné lokalizuje sám (`clone`/`declone`), ale šablona s `[% PERL %]` blokem mohla stash poškodit (historicky
  `DumpData.tmpl` mazal `_PARENT`) a proměnné by zůstaly ve sdíleném objektu pro další requesty.
- `genTemplateObject`: `INCLUDE_PATH` = kořeny (web, engine), `COMPILE_DIR` = `pwe.home + tmpl.croot`,
  `COMPILE_EXT c` při `tmpl.cache`, `EVAL_PERL`/`RECURSION` z conf.
- `printHttpHeader`: hlavičky se skládají v Perlu z tabulky typů (`%HEADER_TYPE`: stav, typ obsahu,
  cache, povinný argument); hodnoty od volajícího se oříznou na prvním řídicím znaku, takže přes ně
  nejde vložit další hlavička. Jedna řádka `Set-Cookie` session s atributy z `http.cookie_*`
  (cacheovatelné typy `css`, `js`, `font`, `image`, `static` cookie neposílají), expirace
  `http.cookie_expire_day`, jinak `cookie_expire_guest`, jinak 100 dní; bezpečnostní hlavičky
  z `http.security_headers`, `Content-Security-Policy` (nebo `-Report-Only`) z `http.csp` a při HTTPS
  `Strict-Transport-Security` z `http.hsts` — hlavičku, kterou už nese `security_headers` nebo volba
  `headers`, engine nezdvojuje. Šablona `templates/HttpHeader<Typ>.tmpl` ve webu má přednost (určuje
  stav, typ a cache; cookie a bezpečnostní hlavičky doplní engine). První tisk nastaví příznak
  `isOutputStarted()`.
- `redirect` ověřuje cíl (`isLocalUrl`), `url`/`absUrl` skládají adresy se zakódovanými parametry
  (kořen `baseUrl`); filtry šablon `js`, `json`, `attr`, `niceprice` registruje `genTemplateObject`.
- Inline šablony (`genTmpl` s textem) se překládají bez `EVAL_PERL`, dokud to web nepovolí
  (`tmpl.evalperl_inline`); přípona cache přeložených šablon nese volby (`.ttc<evalperl><prechomp>…`).
- `printAjaxLayout` → `setAjax` → `renderReplaceJSON` (`{"REPLACE":[{ID,HTML}]}`), messenger pod `messenger`.
- `flush`: nuluje AJAX buffer a `idp` (cache šablon zůstává).

## `Libs::MyDBI`

- Pro každé `dbid` až `db_pool + 1` spojení (`createConnection`); pool 0 se otevírá při startu a je
  zamčený (`setPoolLock(1)`) jako sdílený pro nízkoúrovňové dotazy. Spojení 1..`db_pool` otevírá až
  `createDAO` přes `openPoolConnection`, když DAO nenajde žádné odemčené (`db_pool_lazy => 0` je
  otevře konstruktor); neúspěšné otevření záznam z poolu odstraní a další pokus odloží o
  `$POOL_RETRY` sekund. DAO spojení zamkne a v `DESTROY` uvolní; při plném poolu nebo neúspěchu
  dostane pool 0 s varováním; `disable_db_pooler` = sdílený pool 0 (sdílené entity).
  `getDbIdPoolList`, `ping`, `reconnect`, `endRequest` i sonda `/healthz` pracují jen s otevřenými
  spojeními.
- `createConnection` loguje neúspěch včetně chyby DBI z `getError()` ovladače
  (`… connect_status:0 error:<kód> <text>`). Ovladač MySQL otevírá každé spojení přes `dbiConnect`:
  nejdřív DSN z `getDsn()` (klíče `database`, `host`, `port` a `dsn_options`), po chybě 2061 ještě
  jednou s `mysql_ssl=1` (pokud `dsn_options` neobsahují `mysql_ssl=`).
- `testConnection` pinguje nejvýše jednou za `pwe.db_ping_interval` s; při výpadku `reconnect`
  (až `trayconnect` pokusů po 1 s, pak `die` → restart procesu).
- Drivery: MySQL dvě handle (`DBI_R` autocommit pro SELECT, `DBI_W` transakční), Postgre jedno;
  `prepare_cached` pro SELECT/INSERT/UPDATE/DELETE; SQL komentář s místem volání jen při
  `log.loglevel >= 3` (jinak by každé místo volání rozbilo cache dotazů).
- `getDaoMetaData` čte `information_schema` (MySQL + `SHOW TABLE STATUS`/`DESCRIBE`, Postgres
  `information_schema.columns/constraint_column_usage`) → DAO mapa; `daomap_file` ji cachuje.
- `checkDbversion`: tabulka `dbversion(dbversion, lockid)`, příkazy s číslem > uložená verze
  vzestupně, commit po každém, při chybě rollback + die. Proti souběžné migraci chrání dva zámky —
  viz [Zámek migrace](#zámek-migrace-checkdbversion) níže.
- `endRequest()` (volá `finish_request` v `pwe.fcgi`): na každém spojení poolu ukončí rozpracovanou
  transakci rollbackem — nepotvrzený zápis zaloguje jako chybu (`Uncommitted write rolled back …`),
  otevřenou transakci bez zápisu jen na úrovni debug —, smaže chybu poslední operace a vynuluje
  sdílené DAO objekty, takže stav spojení nepřeteče do dalšího requestu (dřív ho mohl potvrdit
  `commit` jiného requestu). Veřejné `sessionLock($dbid, $name, $wait)` / `sessionUnlock` zpřístupňují
  zámek spojení ovladače kódu webu a službám (`Services::Email` jím hlídá frontu).
- `requestStop()` / `stopRequested()` (funkce paketu, jdou volat i jako metody třídy): příznak
  „engine má při startu skončit“, který nastavuje handler `SIGTERM` v `pwe.fcgi`. Konstruktor ho
  kontroluje před každým pokusem o připojení (i opakovaným, mezi pokusy pak už nečeká),
  `checkDbversion` při čekání na zámek, před zápisem `lockid` a před každým krokem migrace — nikdy
  uprostřed kroku a ne po posledním kroku. Po úklidu zámků končí start přes
  `die "Startup interrupted by termination request\n"`; ten text je kontrakt s `pwe.fcgi`
  (`$Libs::MyDBI::STOP_MESSAGE`).

### Zámek migrace (`checkDbversion`)

Metoda je rozdělená na `dbversionSessionLock` (zámek spojení), `dbversionMigrate` (tabulka, `lockid`,
kroky) a pomocné `dbversionPending`, `dbversionDaoFromDb`, `dbversionLegacyWait`,
`dbversionLegacyLimit`, `dbversionNow`, `dbversionTableExists`, `dbversionRead`, `dbversionCountTry`.

1. **Zámek spojení** — `sessionLock($name, $timeout)` ovladače nad spojením pool 0, logické jméno
   `dbversion`. Vrací 1 (získán), 0 (drží ho jiné spojení) nebo `undef` (chyba, zámek není
   k dispozici); `sessionUnlock($name)` vrací 1/0. Server zámek uvolní sám, když spojení zanikne.
   - MySQL/MariaDB: `GET_LOCK('pwe.<jméno>.<databáze>', <čas>)` nad zapisovacím spojením `DBI_W`
     (tím, které provádí kroky migrace); jméno delší než 64 znaků se nahradí `pwe.<md5 hex>`. Po
     dobu držení zámku je vypnutý tichý reconnect ovladače (`mysql_auto_reconnect`), aby se ztracené
     spojení neobnovilo bez zámku.
   - PostgreSQL: poradní zámek úrovně session `pg_try_advisory_lock(k1, k2)` v cyklu po 0,2 s; klíč
     jsou dvě čísla z prvních 8 bajtů MD5 řetězce `pwe.<jméno>.<schema>`. `sessionUnlock` ve zrušené
     transakci (SQLSTATE 25P02) udělá rollback a zkusí to znovu. Před prvním získáním ověřuje
     v `pg_locks`, že serverové spojení zámek ještě nemá (pooler v režimu transaction pooling) —
     pak vrací `undef`.
   - Zámek není součástí transakce: commit ani rollback ho neuvolní, funguje s autocommitem
     zapnutým i vypnutým. Vlastní ovladač bez těchto metod, vypnutí klíčem
     `dbi.<dbid>.dbversion_session_lock => 0` a `undef` z ovladače = **režim bez zámku spojení**
     (chování starších verzí).
2. **Sloupec `dbversion.lockid`** se zapisuje a uvolňuje dál kvůli starším verzím enginu, které zámek
   spojení neznají — ale jen tehdy, když je co migrovat nebo uklidit. Znaménko říká, jak je majitel
   chráněn: proces se zámkem spojení zapisuje **záporné** číslo, proces bez něj **kladné** (starší
   verze porovnávají jen „nenulový a není můj“). Vlastní číslo není nikdy 0.

Po získání zámku spojení se při vypnutém autocommitu vždy ukončí transakce, ve které se o zámek
žádalo (rollback zámek úrovně session neuvolní) — čtení pod zámkem tak vidí aktuální stav i při
izolaci REPEATABLE READ. Pod zámkem spojení `dbversionMigrate` ověří a případně založí tabulku. Řádek do
tabulky bez řádku (právě založené i nalezené) doplní až po druhém prázdném čtení o `$DBVERSION_POLL`
později — řádek může současně vkládat starší verze enginu, která chybu svého `CREATE TABLE` ignoruje.
Cizí záporný `lockid` (a `NULL`) převezme hned — jeho majitel by musel držet zámek spojení,
který teď drží tento proces — a na cizí kladný čeká přes `dbversionLegacyWait`: sleduje dvojici
(`dbversion`, `lockid`) a převezme ji podmíněným `UPDATE … WHERE lockid = ? AND dbversion = ?` až po
`dbversion_legacy_lock_wait` sekundách beze změny (monotonní hodiny, výchozí 300, `0` = nikdy).
Dokud zámek spojení drží jiný proces, čeká se jen tehdy, když má tento proces co migrovat
(`dbversionPending`, jen čtení) nebo si po migraci čte mapu DAO z databáze (`dbversionDaoFromDb`);
stejné pravidlo platí pro čekání na cizí kladný `lockid`.
Bez zámku spojení se na cizí `lockid` čeká v cyklu po 1 s jako dřív. Oba zámky se uvolní na všech
cestách ven (`eval` + rollback + uvolnění); když zámek spojení nejde uvolnit dotazem, spojení pool 0
se zavře a při úspěšném startu znovu otevře. Selhání zápisu verze po provedeném kroku, nečitelná
tabulka `dbversion`, selhání `CREATE TABLE` pod zámkem spojení (není-li tabulka čitelná jinde),
20 neúspěšných zápisů `lockid` (`$DBVERSION_MAX_TRIES`) a rozbitý soubor migrací končí přes `die`
místo tichého pokračování nebo nekonečné smyčky.

Proměnné paketu pro testy: `$STOP_REQUESTED`, `$DBVERSION_POLL` (1 s), `$DBVERSION_LOG_INTERVAL`
(30 s), `$DBVERSION_MAX_TRIES` (20), `$DBVERSION_LEGACY_WAIT` (300 s), `$DBVERSION_CLOCK`. Hlášky
a provozní důsledky: [17 — Migrace schématu při startu](17-nasazeni.md#migrace-schématu-při-startu);
testy `PWE/t/23-dbversion-lock.t` (falešná databáze) a `PWE/t/10-drivers.t` (ovladače).

## `Libs::MyDBI::DAO` a `Entities::Entity`

- Konstruktor z DAO mapy vytvoří popis sloupců (`type, size, null, def, unsig, unique, enumv, value`),
  odmítne sloupec pojmenovaný jako interní metoda.
- `AUTOLOAD`: getter / setter (`CheckValue` podle typu přes `Libs::Validate::is_sql_*`; `setValue`
  eviduje změnu jen při rozdílu, boolean normalizuje).
- `flush`: bez PK INSERT (`createInsertQuery`), s PK UPDATE (`createUpdateQuery`). Speciální hodnoty:
  `undef` a `''` = `NULL` nebo výchozí hodnota sloupce; klíčové slovo SQL (`NULL`, `NOW()`,
  `CURRENT_TIMESTAMP`, `current_timestamp()`) se do textu příkazu vloží jen tehdy, když ho zadal kód
  odkazem na skalár (`setValue` si sloupec označí, rozhoduje `sqlKeyword`), je to výchozí hodnota
  sloupce ze schématu, nebo jde o řetězec `'NOW()'` / `'CURRENT_TIMESTAMP'` ve sloupci typu datum
  a čas. Každý jiný řetězec — i `'NULL'` — se váže jako hodnota (do verze 2.x se jako klíčové slovo
  zapsal v každém sloupci, tedy i z hodnoty requestu);
  před zápisem `CheckUniqueValue` nad UNIQUE sloupci. `commit` vyprázdní seznam změn (objekt lze
  držet přes request), `flush` ho nechává kvůli `logit`. `rollback` → `clearAllMethod`.
- `Entities::Entity`: `flush` doplní razítka (`autoUpdateTimestamp`), `AUTOLOAD` deleguje na DAO a
  nastaví `setWhoCallingMe` (místo volání do SQL komentáře).

## `Services::Session`

`newSession` načte/založí řádek podle sid (expirovaný smaže a založí znovu), aktualizuje IP a
User-Agent, nastaví jazyk; entitu drží do konce requestu, `flush` ji použije bez dalšího SELECTu
a UPDATE + commit dělá jen při změně hodnoty.

`regenerate` (ochrana proti session fixation, volá služba účtu po přihlášení): bez `newSession`
v requestu ji zavolá; smaže starý řádek (`DELETE_ROW` + commit), nechá `Libs::User` vygenerovat nové
sid, založí nový řádek ze stejných dat (`$self->{'session'}` včetně vlastních sloupců webu; `created`/
`updated` doplní entita, `sid` nové) a drží ho pro `flush`. Vrací nové sid.

`cleanupExpired` (volá `newSession` při zakládání nového řádku): počítadlo nových session v objektu
služby; při první a pak každé `http.session_cleanup_every`-té (výchozí 20, `0` = vypnuto) provede
`DELETE FROM session WHERE expire < ?` s unixovým časem (přenositelné MariaDB/Postgres) přes spojení
entity a commit. Bez toho zůstávaly řádky návštěvníků bez cookie v tabulce navždy — `newSession`
mazala expirovaný řádek jen při návratu stejného sid.

## `Libs::Log`

Úrovně 0–4, `who` = balíček:řádek volajícího, filtry whitelist/blacklist podle balíčku,
`delay` měření, výstup STDOUT/STDERR/soubor (handle drží otevřený, znovu otevře po rotaci).
Záznam `[čas] ip [pid:id requestu] [X] Balíček:řádek :: text` je vždy jeden řádek (konce řádků
a řídicí znaky se zapisují escapované, délku omezuje `log.max_line_length`); `mask($nazev, $hodnota)`
skrývá hodnoty citlivých parametrů (`log.mask_params`), SQL hodnoty se logují jen
s `log.sql_values`. Selhání zápisu do souboru logu ohlásí jednou na STDERR.

## Bezpečnostní pojistky

- session cookie jen přesně `C0`/`C1` + 32 hex z `/dev/urandom` s prefixem vázaným na HTTP/HTTPS,
  atributy `HttpOnly`, `SameSite`, `Secure`; s `pwe.session_strict` jen id, ke kterému engine má
  uložený stav; výměnu sid po
  přihlášení (session fixation) musí zavolat služba účtu webu (`Services::Session::regenerate`,
  `Libs::User::regenerateSid`) a při odhlášení `destroySession` — engine neví, kdy k přihlášení došlo;
- token proti CSRF (`http.csrf_check`), omezení metody akce (`method`), akce jen pro engine
  (`internal`), přísná validace (`pwe.strict_validation`), kontrola UTF-8 vstupu (`pwe.utf8_check`);
- HTTP hlavičky bez šablon a bez řídicích znaků v hodnotách, bezpečnostní hlavičky
  (`http.security_headers`, `http.csp`, `http.hsts`), přesměrování jen na místní adresu (`$WEB->redirect`);
- nepotvrzená transakce se na konci requestu zahodí (`endRequest`);
- nahrané soubory: omezení typu při ukládání (`saveUploadFile`) i při vydávání (`systemPage`
  posílá aktivní typy z `pwe.assets_untrusted_dir` jen ke stažení);
- log na jednom řádku, maskování citlivých hodnot, report bez tajných proměnných prostředí;
- engine nemá žádnou stránku, která by zapisovala kód: kostry modulů zakládá jen nástroj
  `PWE/tools/new-module.pl` (do image webu se nekopíruje) a názvy z příkazové řádky přijme jen jako
  identifikátory;
- vývojový režim (`pwe.development`) se čte přísně (`Libs::Config::isDevelopment`: jen `1`, `true`,
  `yes`, `on`) a image webu ho má vypnutý proměnnou prostředí;
- routing odmítne `..` v `SCRIPT_FILENAME` (401, `pwe.static_deny_status`), statiku servíruje jen
  z `pwe.assets_dir`/`assets_file`, skryté soubory nikdy;
- `escape_jsinjection` přes `replace`, TT filtry `| html`, `| uri`, `| js`, `| json`, `| attr`;
- konfigurace přepsatelná jen pro existující klíče (`PWE_CONF_*`), tajné hodnoty mimo soubory;
- pád modulu izolován, report s omezením četnosti.

## Náměty na další vývoj

- CI: pipeline `.github/workflows/images.yml` už před publikací image spouští `run-tests.sh`
  a `perl-compile.sh` v `pwe-base` ([18 — Testy](18-testy.md#ci)); zbývá `check-webapp.pl` na
  vygenerovaném webu a integrační průchod přes compose.
- Testy nad skutečnou DB (service container MariaDB nebo `DBD::SQLite` v image).
- Postupné zapnutí `use warnings` v `Libs/`.
- `Perl::Critic`/`Perl::Tidy` jsou v image `pwe-debugger`; zbývá je zapojit do CI.
- Sdílená služba účtů v enginu (tabulka uživatelů, hash hesla), aby ji weby jen linkovaly.
- Logovat validační chyby vstupu úrovní `warning` místo `error`.

Hotovo z dřívějších námětů: základní image je připnutý na `ubuntu:26.04` (dřív plovoucí tag; pipeline
ho navíc připíná na digest) a image se publikují automaticky do `ghcr.io/kukam` s tagy `<verze>`
a `latest` — z výchozí větve repozitáře a z větví v proměnné `PUBLISH_BRANCHES`; uspořádání pěti
závislostních image popisuje [17 — Nasazení](17-nasazeni.md#image). Od 2.2.1 je vyřešené i ukončování na `SIGTERM`
a zámek migrace, který přežil pád procesu (dřívější známá omezení).

Historie oprav a změn enginu je v [`PWE/CHANGELOG.md`](../PWE/CHANGELOG.md).
