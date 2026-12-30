# 16 — Ladění

Jak zjistit, co se ve webu děje: jeden request z příkazové řádky, log enginu, výpis dat šablony, měření času
a debugger. Příkazy `make` jsou z [`Makefile` webu](24-prostredi-webu.md#makefile).

## Jeden request bez serveru

```bash
make cgi Q='page=kontakt&func=default'      # odpověď i s hlavičkami, log na STDERR
make cli Q='page=cron&func=minute'          # akce s atributem cli: jen tělo, návratový kód 0, 4 (4xx) nebo 5 (5xx)
```

Obojí spustí `pwe.fcgi` v novém kontejneru služby `fcgi` bez proměnné `FCGI_SOCKET_PATH` — s ní by engine
místo jednoho requestu začal poslouchat na socketu. Platí nastavení z `conf/local.env`. Hodnoty v `Q` se
píší tak, jak jsou v adrese (`%20` místo mezery). Akce, která přijímá jen POST, se zkouší proti běžícímu
stacku, protože potřebuje cookie a token proti CSRF ([18 — Test vlastního webu](18-testy.md#test-vlastního-webu)).

## Log

Log vývojového stacku vypisuje `make logs`. Podrobnost určuje `log.loglevel` (0–4), místně
`PWE_CONF_log_loglevel=4` v `conf/local.env`; `log.logout => "STDERR"` posílá log na výstup kontejneru.

Každý záznam je **jeden řádek** tvaru

```
[čas] ip [pid:id requestu] [E|W|I|D|d|A] Balíček:řádek :: text
```

(`[d]` = měření času, `[A]` = [auditní záznam](#auditní-záznamy); s `log.format => "json"` je záznam
[objekt JSON](#log-ve-formátu-json).)

- **id requestu** spojuje všechny řádky jednoho requestu. Engine ho přebírá z hlavičky requestu
  `X-Request-Id` (znaky `A-Z a-z 0-9 . _ -`, nejvýš 64), jinak vygeneruje náhodné (12 hex znaků); mimo
  request je `-`. Aby šel request dohledat přes proxy i engine, nastav hlavičku na webserveru
  (nginx: `fastcgi_param HTTP_X_REQUEST_ID $request_id;`) — vzorové konfigurace
  v [kapitole 24](24-prostredi-webu.md) ji nenastavují. S `http.request_id_header => 1` engine id vrací v hlavičce odpovědi `X-Request-Id`
  (stránky, chybové stránky, přesměrování i odpovědi bez layoutu) — návštěvník nebo klient API ho může
  nahlásit a záznamy se podle něj najdou. V kódu je id k dispozici jako `$LOG->getRequestId()`.
- Znak nového řádku v textu se zapisuje jako `\n`, ostatní řídicí znaky jako `\xNN` — hodnotou
  z requestu nejde do logu podvrhnout řádek. Delší záznam než `log.max_line_length` (výchozí 16384
  znaků) se zkrátí.
- **Hodnoty parametrů se maskují**: parametr, jehož název obsahuje `pass`, `pwd`, `heslo`, `secret`,
  `token`, `csrf`, `authpw`, `api_key`, `cookie` nebo `authorization` (a názvy z `log.mask_params`), je
  v záznamech validace `***`; session id se zapisuje zkrácené. Ve vlastních záznamech použij
  `$LOG->mask($nazev, $hodnota)`.
- Hodnoty vázané na SQL dotazy se logují jen s `log.sql_values => 1` (výchozí 0 — v logu je dotaz
  se zástupnými znaky).
- E-mailový report chyby obsahuje z prostředí requestu jen bezpečné proměnné v plném znění, ostatní
  jako `[skryto, N znaku]` (výjimky `log.error_report_env_allow`).

Užitečné řádky:

| Řádek | Význam |
| --- | --- |
| `Page printed : PID:… page:… func:… result:'200, OK' script:'…' method:GET status:200 time:0.012s` | každý obsloužený request: `result` = výsledek akce, `status` = stavový kód, který odpověď skutečně nesla (akce, která sama vytiskla 404, má `result:'200, OK'` a `status:404`), `time` = doba od přijetí requestu do konce zpracování včetně uložení session |
| `[A] … audit event:order.delete uid:5 id:17` | auditní záznam z `$LOG->audit` ([Auditní záznamy](#auditní-záznamy)) |
| `[W] … Not-defined input parameter` / `Invalid rule` / `Invalid input parameter` | validační chyba vstupu (ne chyba enginu); úroveň určuje `log.validation_level` |
| `[E] … nema atribut 'error' a validace selhala (pwe.strict_validation) -> 400` | akce má validaci, ale ne metodu `error` — s `pwe.strict_validation => 1` se nezavolá ([04](04-stranky.md#atributy-stránky)) |
| `[W] … CSRF token missing or invalid page:…, func:…, method:…` | request jinou metodou než GET/HEAD/OPTIONS bez platného tokenu → 403 ([11 — CSRF](11-uzivatele-a-prava.md#csrf)) |
| `[E] … Response already started (page:… func:…): error page <kód> is not appended, the client got a truncated response` | akce spadla nebo vrátila chybový kód až po odeslání hlaviček |
| `[E] … Uncommitted write rolled back at the end of request (missing commit) dbid:… dbidpool:…` | akce zapsala do databáze a nezavolala `commit` — zápis se na konci requestu zahodil ([09](09-databaze-a-entity.md#transakce-a-pool-spojení)) |
| `[E] … redirect: target is not a local URL, redirected to the web root` | `$WEB->redirect()` dostal cizí adresu ([04 — Přesměrování](04-stranky.md#přesměrování)) |
| `REQUEST page:… func:… [ CRASHED ]` | výjimka mimo akci (hook služby či vzhledu, engine) → 500, proces běží dál |
| `[E] … Registred service object X not exist!` | stránka injektuje neexistující službu/vzhled → není načtena |
| `[E] … Unknown DAO MAP dbid:db1, table:x` | entita nad neexistující tabulkou (chybí migrace) |
| `PAGE : x [ CRASHED ]` + traceback | pád metody stránky (500); e-mail report |
| `Couldn't load any row (CREATE NEW EMPTY ROW)` | `[I]` při „načti nebo založ“ — normální |
| `/* DB:db1 Soubor line N */ SELECT …` | SQL s místem volání (loglevel ≥ 3) |
| `[I] … FastCGI socket :7779: adresa TCP` (nebo `… unix socket s pravy 0770`) | engine dostartoval a poslouchá ([17 — FastCGI socket](17-nasazeni.md#fastcgi-socket)) |
| `[I] … Dbversion update to id N`, `Dbversion: migraci databaze dbid:db1 provadi jiny proces, cekam na zamek spojeni (…)` | migrace schématu při startu; čekání na jiný proces je v pořádku ([17 — Migrace schématu při startu](17-nasazeni.md#migrace-schématu-při-startu)) |
| `[I] … PWE server ukoncen signalem TERM` | pořádané ukončení (`make stop`, `make restart`); proces končí kódem 0 ([17 — Ukončení procesu](17-nasazeni.md#ukončení-procesu-sigterm)) |

## Auditní záznamy

Změnu, kterou je potřeba umět dohledat (přihlášení, změna práv, smazání záznamu, export dat), zapiš
do logu jako auditní záznam:

```perl
$LOG->audit('order.delete', id => $id, reason => $duvod);
```

```
[čas] 203.0.113.7 [41:3f9a1c0b7e21] [A] Pages::objednavky::objednavky:57 :: audit event:order.delete uid:5 id:17 reason:"na zadost zakaznika"
```

- Píše se **při každé úrovni logu kromě 0** a filtry podle balíčků (`filter_list`, `exclude_list`) se na
  něj nevztahují; `log.audit => 0` záznamy vypíná.
- Kdo: `uid` přihlášeného uživatele doplní log sám (bere ho z `$USER->setUid`), odkud: IP a id requestu
  jsou v každém řádku. Vlastní `uid` v polích má přednost.
- Název události a názvy polí smějí obsahovat jen `A-Z a-z 0-9 . _ : -` (jiný znak se nahradí
  podtržítkem, událost má nejvýš 64 znaků). Hodnoty jsou na jednom řádku, nejvýš 120 znaků, pole hodnot
  se spojí čárkou; hodnota pole s citlivým názvem (`password`, `token`, …, `log.mask_params`) je `***`.
- Je to řádek logu: dohledatelnost stojí na tom, kam log teče a jak dlouho se uchovává. Kde je potřeba
  záznam, který nejde ztratit ani přepsat (účetnictví, zákonná evidence), ukládej ho do databáze.

## Log ve formátu JSON

`log.format => "json"` (nebo `PWE_CONF_log_format=json`, je-li klíč v `conf/web.conf`) zapisuje každý
záznam jako objekt JSON na jednom řádku — pro sběrače logů (Loki, Elasticsearch, CloudWatch), které
pak záznamy filtrují podle polí místo regulárních výrazů:

```json
{"ts":"2026-12-27T10:15:02.118+01:00","level":"info","pid":41,"rid":"3f9a1c0b7e21","ip":"203.0.113.7","uid":"5","src":"main:1176","msg":"request","duration_ms":12,"func":"detail","method":"GET","page":"ukoly","result":"200, OK","script":"/pwe.fcgi","status":200}
{"ts":"2026-12-27T10:15:07.530+01:00","level":"audit","pid":41,"rid":"8c2e5a90d1f4","ip":"203.0.113.7","uid":"5","src":"Pages::objednavky::objednavky:57","msg":"audit","event":"order.delete","fields":{"id":"17","reason":"na zadost zakaznika","uid":"5"}}
```

| Pole | Obsah |
| --- | --- |
| `ts` | čas s milisekundami a posunem pásma (ISO 8601) |
| `level` | `error`, `warning`, `info`, `debug`, `delay`, `audit` |
| `pid`, `rid`, `ip` | proces, id requestu (`-` mimo request), adresa klienta |
| `uid` | id přihlášeného uživatele; nepřihlášený request pole nemá |
| `src` | balíček a řádek volajícího |
| `msg` | text záznamu (maskování tajných hodnot a `log.max_line_length` platí stejně jako u textu) |
| `status`, `duration_ms`, `method`, `page`, `func`, `result`, `script` | jen záznam requestu (`msg` = `request`); `status` a `duration_ms` jsou čísla |
| `event`, `fields` | jen auditní záznam; `fields` je objekt řetězců |
| `duration_ms` | také u měření času `$LOG->delay` (`level` = `delay`) |

Text záznamu je platné UTF-8 (neplatné bajty se nahradí znakem U+FFFD), řídicí znaky jsou zapsané jako
`\uXXXX`. Co engine vypíše **mimo** `Libs::Log` — hlášky Perlu na STDERR před načtením konfigurace nebo
vstupní skript image (`[entrypoint] …`) — zůstává prostý text; sběrač musí řádek, který není JSON,
přijmout jako text.

## DataDump

Ve vývojovém režimu (`pwe.development = 1`; výchozí 0, zapni ho lokálně řádkem
`PWE_CONF_pwe_development=1` v `conf/local.env`) má layout kostry v menu odkaz **DataDump**
— modal s výpisem všech proměnných šablony (`templates/DumpData.tmpl`). Šablona data vypíše jen ve
vývojovém režimu, i když ji layout vloží vždy. AJAX odpovědi `pwe.js`
zapisuje do téhož elementu `#DATA_DUMPER`.

## Měření času

`log.log_delay => 1`, `log_delay_minimum => 0.01`: engine loguje `[d]` řádky s dobou trvání
šablon, SQL dotazů a dalších úseků; vlastní měření `$LOG->delay("klic")` … `$LOG->delay("klic", "popis")`.

## Debugger ve VS Code

Rozšíření „Perl – Language Server and Debugger for Perl“ (Gerald Richter, `richterger.perl`) spouští
jazykový server i debugger **v kontejneru** služby `debugger` vývojového stacku
([24 — docker-compose.yml](24-prostredi-webu.md#docker-composeyml)). Kontejner se jmenuje
`<název webu>-debugger-1` a běží z image `pwe-debugger`, který jako jediný obsahuje `Perl::LanguageServer`
(2.6.2, stejná verze jako rozšíření), `perlcritic`, `perltidy`, `perldoc`, klienty databází a `cgi-fcgi`.
Hostitelský Perl závislosti nemá — bez tohoto nastavení rozšíření končí chybou
`Can't locate Perl/LanguageServer.pm in @INC`.

```jsonc
// .vscode/settings.json
{
  "perl.containerCmd": "docker", "perl.containerMode": "exec", "perl.containerName": "mujweb-debugger-1",
  // [cesta v kontejneru, lokální cesta]: engine a web; absolutní cesta navazuje na file:// (celkem tři lomítka)
  "perl.pathMap": [["file:///PWE", "file:///Users/ja/prace/mujweb/PWE"], ["file:///web", "file:///Users/ja/prace/mujweb"]],
  "perl.perlInc": ["/usr/share/perl5", "/PWE", "/web"],                        // cesty v kontejneru
  "perl.fileFilter": [".pm", ".pl", ".cgi", ".fcgi", ".t"],                    // s tečkou, jinak „pl“ zabere i *.tmpl
  "perl.ignoreDirs": [".vscode", ".git", "assets", "ramdisk", "sessions", "uploadfile", "log"]
}
// .vscode/launch.json — konfigurace
{
  "type": "perl", "request": "launch", "name": "PWE: ladit web ze spuštěného stacku (/debug.cgi)",
  "program": "${workspaceFolder}/PWE/debug.cgi",
  "stopOnEntry": false, "reloadModules": false,
  "env": { "FCGI_SOCKET_PATH": ":7779" },
  "pathMap": [["file:///PWE", "file:///Users/ja/prace/mujweb/PWE"], ["file:///web", "file:///Users/ja/prace/mujweb"]]
}
```

Postup: `make debug`, ve VS Code `F5`, v prohlížeči <http://127.0.0.1:7778/debug.cgi?page=…&func=…>.
Nginx směruje `/debug.cgi` do kontejneru `debugger`, ostatní adresy dál obsluhují běžné procesy `fcgi`.

- **Laděný skript je `debug.cgi`, ne `pwe.fcgi`.** Engine bere request jako stránku jen tehdy, když se
  `SCRIPT_FILENAME` shoduje s názvem spuštěného skriptu. `debug.cgi` načte `pwe.fcgi` přes `require`, běží
  tedy stejný kód, breakpointy v `pwe.fcgi` zabírají a odkazy na stránkách vedou zpět na `debug.cgi`.
- **Breakpointy lze přidávat a odebírat i za běhu** a funguje i Pause.
- **`reloadModules` nech na `false`.** Moduly PWE drží závislosti v souborových proměnných (`$WEB`, `$USER`, …),
  které plní jen `new()` a injektory; po znovunačtení modulu debuggerem by zůstaly prázdné a stránka by
  skončila chybou 500. Změna `.pm` se projeví po restartu ladění (`Ctrl+Shift+F5`).
- Pracovní adresář a proměnné prostředí má kontejner ze stacku, proto konfigurace neobsahuje `cwd`.
- `pathMap` potřebuje obě dvojice, engine i web; bez dvojice pro web se breakpointy ve stránkách nenastaví.
- Bez běžícího kontejneru rozšíření ohlásí, že kontejner neexistuje; po `make debug` stačí příkaz
  „Developer: Reload Window“.
- Ladění ukončuj tlačítkem Stop, až potom zavírej nebo znovu načítej okno. Když jazykový server skončí
  dřív, laděný proces v kontejneru zůstane a další `F5` selže na obsazeném portu
  (`Address already in use`); uklidí ho `docker exec mujweb-debugger-1 pkill -f debug.cgi`.

Bloky `KOMODO` v modulech slouží IDE k napovídání typů globálních proměnných.

## Konvence kódu

- Komentáře a POD v `.pm` česky bez diakritiky (ASCII); `=head1 NAME` na začátku modulu,
  `=head2 B<[Public] nazev($arg)>` / `[Private]` nad každou metodou.
- Kontrola ve spuštěném ladicím kontejneru (pracovní adresář je kořen webu):
  `docker exec mujweb-debugger-1 podchecker Pages/kontakt/kontakt.pm`
  a `docker exec mujweb-debugger-1 perlcritic --severity 5 Pages`.
- Texty pro uživatele jen v `rb*.tmpl` (UTF-8 s diakritikou), nikdy v kódu.
- Žádné `use Libs::…` v modulech webu mimo blok `KOMODO`.
- Bootstrap 5 markup; žádný skript ani styl napsaný přímo ve stránce (atributy `data-pwe-*`, kód
  v `static/js/` spouštěný `$(function(){…})`).
