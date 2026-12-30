# 02 — Rychlý start

Cíl: mít běžící vlastní web nad enginem a vědět, kam sáhnout pro další stránku. Engine je knihovna, kterou
si web připojí jako git submodul; kostru webu i jeho prostředí (Docker, Makefile, Kubernetes) založí AI
asistent podle této dokumentace, nebo je zkopíruješ z kapitol [23](23-kostra-webu.md)
a [24](24-prostredi-webu.md).

## Požadavky

- `git`, `make` a Docker s `docker compose` (v2). Perl ani závislosti enginu se na hostitele neinstalují.
- Závislostní image `ghcr.io/kukam/pwe-*` s tagem verze enginu (soubor `VERSION`). Docker je stáhne sám;
  když v registru nejsou, `make run` je sestaví z `PWE/docker/Dockerfile`
  ([17 — Image](17-nasazeni.md#image)).
- Volné porty `7778` (web), `8025` (zachycená pošta) a `7776` (databáze). Vývojový stack poslouchá jen na
  `127.0.0.1`.

## 1. Repozitář webu a engine

Web má vlastní repozitář a engine je v něm submodul v adresáři `PWE/`, připnutý na tag verze:

```bash
mkdir mujweb && cd mujweb && git init -b main     # nebo naklonovaný prázdný repozitář
git submodule add https://github.com/kukam/PWE.git PWE
git -C PWE checkout v4.0.0                        # tag verze enginu, viz PWE/CHANGELOG.md
```

## 2. Kostra webu

AI asistentovi spuštěnému v kořeni repozitáře napiš, co má vzniknout:

```text
Založ mi web „mujweb“ nad enginem PWE, který je v adresáři PWE/. Řiď se souborem PWE/AGENTS.md
a postupem v PWE/docs/21-novy-web-podle-zadani.md.
Název webu je „Můj web“, jazyky čeština a angličtina, databáze MariaDB, bez účtů uživatelů.
Založ i vývojový stack v Docker Compose, Makefile, Dockerfile, hodnoty pro Kubernetes a workflow, které vydá image.
```

Ručně jde totéž: zkopíruj soubory jedné varianty z [kapitoly 23](23-kostra-webu.md) a soubory prostředí
z [kapitoly 24](24-prostredi-webu.md) a nahraď texty z jejich tabulek „Co nahradit“. Výsledek:

```text
mujweb/
├── PWE/                     engine (submodul, neupravuje se)
├── conf/                    konfigurace a migrace databáze
├── Pages/ Sites/ Services/ Entities/ static/     vlastní kód webu
├── docker-compose.yml  docker/  Makefile         vývojový stack
├── Dockerfile  VERSION  .github/                 image webu a jeho vydání
├── kubernetes/              hodnoty pro nasazení
└── AGENTS.md  README.md     pokyny a popis webu
```

Kostra má bezpečné výchozí hodnoty: vývojový režim a nahrávání souborů jsou vypnuté. Výpis dat šablon
(DataDump) a další pomůcky vývojového režimu si zapneš jen u sebe řádkem `PWE_CONF_pwe_development=1`
v `conf/local.env`.

## 3. Spuštění

```bash
make run        # http://127.0.0.1:7778/, pošta http://127.0.0.1:8025/
```

Stack tvoří nginx, tři procesy enginu a databáze. Engine je v kontejnerech v `/PWE`, web v `/web`, obojí
mountem z pracovní kopie; image dodává jen Perl, knihovny a ovladač databáze.

| Příkaz | Kdy |
| --- | --- |
| `make restart` | po změně souboru `.pm` (šablony a `rb*.tmpl` se načítají za běhu) |
| `make logs` | log enginu; chyby mají `[E]` |
| `make stop` | zastavit; `make clean` smaže i databázi a nahrané soubory |
| `make help` | přehled všech příkazů |

## 4. První vlastní stránka

Založ `Pages/kontakt/` s pěti soubory: modul `kontakt.pm` podle [kostry](04-stranky.md#kostra), šablony
`main.html` a `msg.html` a texty `rb.tmpl` a `rb_EN.tmpl`. AI asistentovi stačí „přidej stránku kontakt“.

1. `Pages/kontakt/main.html` — HTML stránky (Template Toolkit, texty přes `[% rb.klic %]`).
2. `Pages/kontakt/rb.tmpl` a `rb_EN.tmpl` — texty v obou jazycích (soubor musí končit prázdným řádkem).
3. `Sites/Default/layout_body.html` — položka menu:
   ```html
   <li class="nav-item"><a class="nav-link[% IF idp == "kontakt" %] active[% END %]" href="[% script_name | html %]?page=kontakt&amp;func=default">[% rb.menu_kontakt %]</a></li>
   ```
   a text `rb.menu_kontakt` do `Sites/Default/rb*.tmpl`.
4. `make restart` a otevři `http://127.0.0.1:7778/?page=kontakt&func=default`.

Modul stránky vypadá takto (to je celý kontrakt; detail v [04 — Stránky](04-stranky.md)):

```perl
package Pages::kontakt::kontakt;

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

sub new {
    my ($class, $self, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI = $dbi; $LOG = $log; $CONF = $conf; $USER = $user;
    $WEB = $web; $VALIDATE = $validate; $ENTITIES = $entities;

    $self->{'func'}->{'default'} = [];          # ?page=kontakt&func=default, přístup pro všechny

    bless $self, $class;
    return $self;
}

sub Site_Default {                              # engine sem vloží vzhled webu (render API)
    my ($self, $input) = @_;
    $WEB = $input;
}

sub Service_UserAccount {                       # engine sem vloží službu účtu (nahrazuje $USER)
    my ($self, $input) = @_;
    $USER = $input;
}

# KOMODO-IDE/KOMODO-EDIT: mrtvý kód jen pro IDE (napovídání typů), nikdy se nevolá
sub KOMODO {
    return;
    require Libs::Config; require Libs::Log; require Libs::Validate; require Libs::MyDBI;
    require Libs::Entities; require Services::UserAccount::UserAccount; require Sites::Default::Default;
    $CONF = new Libs::Config; $LOG = new Libs::Log; $VALIDATE = new Libs::Validate; $DBI = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities; $USER = new Services::UserAccount::UserAccount; $WEB = new Sites::Default::Default;
}

sub default {
    my $self = shift;
    $WEB->setIDP("kontakt");                                   # id stránky pro šablony (aktivní menu)
    $WEB->printHttpHeader();                                   # HTTP hlavička
    $WEB->printHtmlHeader();                                   # <html><head>…
    $WEB->printHtmlLayout(html_main => "Pages/kontakt/main.html");   # <body> z layoutu vzhledu + tvoje HTML
    return;                                                    # akce konci return; (cislo 400-599 = chybova stranka)
}

1;
```

## 5. Kontrola

```bash
make check                                   # kompilace všech modulů a request na úvodní stránku
make cgi Q='page=kontakt&func=default'       # jeden request: HTTP hlavičky a HTML, log na STDERR
```

`make check` skončí řádkem `OK uvodni stranka` a kódem 0.

## 6. Co dál

| Potřebuji | Kapitola |
| --- | --- |
| formulář s validací a flash zprávou | [05 — Validace](05-validace.md), [13 — Cookbook §1](13-cookbook.md) |
| vlastní tabulku v databázi a práci s ní | [09 — Databáze a entity](09-databaze-a-entity.md) |
| upravit vzhled, menu, CSS | [07 — Vzhled](07-vzhled-site.md) |
| přihlášení a práva | [11 — Uživatelé a práva](11-uzivatele-a-prava.md) |
| vidět vše pohromadě na reálném webu | [12 — Tutoriál: Úkolníček](12-tutorial-ukolnicek.md) |
| vydat image a nasadit | [24 — Verze a vydání image](24-prostredi-webu.md#verze-a-vydání-image), [17 — Nasazení](17-nasazeni.md) |
| povýšit engine | [17 — Aktualizace enginu](17-nasazeni.md#aktualizace-enginu) |
