# 18 — Testy

Engine má sadu automatických testů v `t/`. Vlastní web se ověřuje příkazem `make check`, jednotlivými
requesty a průchodem běžícího stacku.

## Testy enginu

```bash
t/run.sh                                         # celá sada
t/run.sh t/06-pages.t                            # vybrané testy
t/run.sh -v t/06-pages.t                         # podrobný výpis
PWE_TEST_DB=mariadb t/run.sh t/54-docs-web.t     # weby z dokumentace nad databází (mariadb | mysql | postgres)
```

Skript potřebuje jen Docker. Testy spustí programem `prove` v kontejneru, repozitář enginu je v něm v `/PWE`.
Proměnné prostředí zapečené v image (`PWE_CONF_*`, `PWE_PROFILE`, `FCGI_SOCKET_PATH`) před spuštěním odstraní,
aby neměnily výsledek.

| Proměnná | Význam |
| --- | --- |
| `PWE_TEST_IMAGE` | image, ve kterém testy běží; výchozí `ghcr.io/kukam/pwe-debugger:<obsah VERSION>` |
| `PWE_TEST_DB` | na dobu běhu spustí dočasnou databázi `mariadb`, `mysql` nebo `postgres` a po doběhnutí ji odstraní |

Když image v registru není, sestaví se z repozitáře:

```bash
VERSION=$(cat VERSION) docker buildx bake -f docker/bake.hcl --load debugger
```

Kompilaci všech modulů enginu (`perl -c`) dělá test `t/00-compile.t`.

### Souběžné běhy

Testy sdílejí dočasná data v `t/fixtures/`, nad jednou pracovní kopií proto může běžet jen jeden běh. Druhý
Docker odmítne hláškou `The container name "/pwe-test-…" is already in use`. Víc běhů najednou potřebuje víc
kopií repozitáře.

## Weby z dokumentace

Dokumentace obsahuje úplné weby: [kostru webu](23-kostra-webu.md) ve třech variantách, dva weby
[ukázek](ukazky/README.md) a [tutoriál](12-tutorial-ukolnicek.md). `t/54-docs-web.t` je při každém běhu
sestaví z bloků označených komentářem `pwe-web` a ověří, takže příklad, který neodpovídá enginu, shodí test:

| Co | bez databáze | s `PWE_TEST_DB` |
| --- | --- | --- |
| značky v dokumentaci, sestavení všech webů, konvence souborů | ano | ano |
| requesty z tabulek ověření — weby bez databáze | ano | ano |
| requesty z tabulek ověření — weby s databází | přeskočí se | ano |

S databází dostane každý web vlastní prázdnou databázi, ověří se tedy i kroky migrace pro zvolený ovladač.

Po změně enginu, která mění odpověď některé stránky, uprav kapitolu (soubor i tabulku ověření), ne test.
Zápis značek popisují [Ukázky](ukazky/README.md#jak-kapitoly-číst).

## Pomocný modul `PWE::TestEnv`

`t/lib/PWE/TestEnv.pm` postaví engine stejně jako `pwe.fcgi` a umožní simulovat request:

```perl
use lib "$FindBin::Bin/lib";
use PWE::TestEnv;

my $E = PWE::TestEnv->boot(app => PWE::TestEnv::app2(), core => PWE::TestEnv::root());   # web + engine
# volitelně conf => { sekce => { klíč => hodnota } } přepíše hodnoty web.conf jen pro tento test (např. pwe.core_pages)
my $out = PWE::TestEnv::capture(sub {
    PWE::TestEnv::request($E, page => 'tPage2', func => 'default', params => {x => 1}, sid => $sid);
    $E->{'PAGES'}->callPageFunc('tPage2', 'default');
});
like($out, qr/<html/, 'stranka se vykreslila');
PWE::TestEnv::finish($E);                       # flush všech vrstev
```

`$E` obsahuje singletony (`CONF`, `LOG`, `USER`, `WEB`, `PAGES`, …). Pro CGI běh celého enginu slouží
`PWE::TestCgi::run_cgi($web, query => '…', post => '…', cookie => '…', script => '…')` a `parse_response($out)`
(`status`, `headers`, `body`). Web z dokumentace sestaví do dočasného adresáře `PWE::DocsWeb::build`.

Test, který potřebuje **běžící server**, použije `t/lib/PWE/TestServer.pm`: spustí vstupní skript
enginu (`pwe.fcgi`, `debug.cgi`) jako samostatný proces se socketem z `FCGI_SOCKET_PATH` a posílá mu
requesty protokolem FastCGI stejně jako nginx (TCP i unix socket):

```perl
use PWE::TestServer qw(free_port port_open wait_for start_server alive exit_status fcgi_get);

my $port = free_port();
my $pid  = start_server(script => "$ROOT/pwe.fcgi", cwd => $APP2, err => "$TMP/server.err",
    env => { %ENV_BASE, 'FCGI_SOCKET_PATH' => ":$port" });
wait_for(sub { port_open($port) }, 20) or die "server nenastartoval";
my ($done, $out) = fcgi_get($port, 'page=tPage2&func=default');
kill('TERM', $pid);
wait_for(sub { !alive($pid) }, 10);
my $st = exit_status($pid);                     # { code => 0, signal => 0 }
```

`t/lib/PWE/ShutdownHooks.pm` je modul jen pro `24-shutdown.t`: načítá se do serveru volbou
`perl -MPWE::ShutdownHooks` a podle proměnných `PWE_TEST_*` zdrží start, napodobí přerušení `Libs::MyDBI`,
přidá falešné databázové spojení nebo pošle `TERM` v přesně daném okamžiku.

## Jak psát test enginu

1. Nová fixture stránka/služba patří do `t/fixtures/app/` nebo `app2/` (stejné konvence
   jako reálný modul; `rb.tmpl` končí prázdným řádkem).
2. Engine postav přes `PWE::TestEnv->boot`, request simuluj `request(...)`, výstup zachyť
   `capture`, request ukonči `finish`.
3. Úspěšný výsledek `callPageFunc` je `undef`/`''` **nebo `200`** (metoda končí `print`).
4. Každá oprava chyby má regresní test (v názvu „regrese“).
5. Test se skutečným serverem (`PWE::TestServer`) nikdy nečeká pevnou dobu — na událost (port
   poslouchá, proces skončil, soubor vznikl) čeká přes `wait_for`. Unix sockety zakládá v dočasném
   adresáři (`File::Temp`, tedy `/tmp`), ne v mountovaném repozitáři.
6. Test nesmí záviset na čísle verze enginu ani na větvi gitu. Sada musí projít i v `pwe-base` — co potřebuje
   ovladač databáze nebo `git`, se tam přeskakuje (`skip`).
7. Před dokončením musí projít celá sada; změna kontraktu = zvýšit `VERSION` a zapsat do `CHANGELOG.md`.

## Test vlastního webu

### Statická kontrola a smoke

```bash
make check                                                # kompilace modulů (perl -c) a request na úvodní stránku
make cgi Q='page=kontakt&func=default' | head -20         # hlavičky + HTML, log na STDERR
```

### Jednotkový test webu v Perlu

Web může mít vlastní `t/` a používat pomocné moduly z enginu (web bez databáze jde takto otestovat celý):

```perl
#!/usr/bin/env perl
# t/01-stranky.t
use strict; use warnings; use Test::More;
use FindBin;
use lib "$FindBin::Bin/../PWE/t/lib";
use PWE::TestCgi qw(run_cgi parse_response);

my $app = "$FindBin::Bin/..";
my ($out, $err) = run_cgi($app, query => 'page=default&func=default');
my $r = parse_response($out);
is($r->{'status'}, 200, 'uvodni stranka 200');
like($r->{'body'}, qr/Můj web/, 'titulek');
unlike($err, qr/\[E\]/, 'bez chyb v logu');
done_testing();
```

```bash
docker run --rm -v "$PWD":/web -v "$PWD/PWE":/PWE -w /web "ghcr.io/kukam/pwe-debugger:$(cat PWE/VERSION)" prove -I/PWE t
```

### Integrační test webu přes compose

Web s databází se testuje proti běžícímu stacku skriptem s `curl`, cookie jar a kontrolami textu a stavových
kódů. Vzor nad webem [tutoriálu](12-tutorial-ukolnicek.md) (přihlášení `admin` / `tajneheslo`):

```bash
make run
BASE=http://127.0.0.1:7778/; JAR=$(mktemp)
curl -s -c $JAR -b $JAR "$BASE?page=default&func=default" | grep -q '</html>'                 && echo OK uvodni stranka
curl -s -o /dev/null -w '%{http_code}\n' -b $JAR -c $JAR "$BASE?page=ukoly&func=default"             # 200: stránka nad databází
curl -s -o /dev/null -w '%{http_code}\n' -b $JAR -c $JAR "$BASE?page=neexistuje"                     # 404
curl -s -o /dev/null -w '%{http_code}\n' "${BASE}healthz"                                            # 200: sonda (bez cookie)
# POST: token proti CSRF patří k session – vezmi ho ze stránky načtené se stejným cookie jar
token() { curl -s -b $JAR -c $JAR "$BASE?page=ukoly&func=default" | sed -n 's/.*name="csrf-token" content="\([^"]*\)".*/\1/p' | head -1; }
curl -s -o /dev/null -w '%{http_code}\n' -b $JAR -c $JAR -d "page=prihlaseni&func=login&login=admin&password=tajneheslo&csrf_token=$(token)" "$BASE"   # 303: přihlášeno
curl -s -o /dev/null -w '%{http_code}\n' -b $JAR -c $JAR -d "page=ukoly&func=add&title=Koupit+mleko&csrf_token=$(token)" "$BASE"   # 200: úkol zapsán
curl -s -o /dev/null -w '%{http_code}\n' -b $JAR -c $JAR -d "page=ukoly&func=add&title=Koupit+mleko" "$BASE"                       # 403: bez tokenu
curl -s -o /dev/null -w '%{http_code}\n' -b $JAR -c $JAR "$BASE?page=ukoly&func=remove&id=1"                                       # 405: zápis jen metodou POST
docker compose logs --no-log-prefix fcgi | grep '\[E\]' | grep -v 'connect_status:0'   # musí být prázdné
make clean
```

- Řádky `[E] … connect_status:0 … Can't connect` hned po startu jsou čekání enginu na databázi, která se při
  prvním spuštění teprve zakládá; proto je výpis vynechává.
- Cookie platí jen pro host z adresy. POST posílá `page` a `func` v těle a s `http.csrf_check => 1`
  i `csrf_token` (jinak 403); token je v `<meta name="csrf-token">` a ve skrytém poli formulářů.
- AJAX requesty mají `ajax_request=1` a vrací JSON.
- Chyby vstupu návštěvníka a odmítnutý token jsou v logu jako `[W]` (`log.validation_level`), každé jiné
  `[E]` znamená problém.

## CI

- **Engine:** `.github/workflows/ci.yml` při každém `push` a pull requestu sestaví `pwe-base`
  a `pwe-mariadb`, v prvním spustí celou sadu a v druhém weby z dokumentace nad databází. Běh v `pwe-base`
  zároveň hlídá, že image obsahuje všechny knihovny, které engine potřebuje. Tytéž testy předcházejí
  [vydání verze](17-nasazeni.md#vydání-verze-enginu).
- **Vlastní web:** před vydáním image spusť `make check`, podle potřeby i testy v `t/` a průchod stacku
  popsaný výše.
