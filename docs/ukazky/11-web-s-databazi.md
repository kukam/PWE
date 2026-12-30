# Ukázky 11 — Web s databází

[← Rozcestník ukázek](README.md) · další: [12 — Databáze a DAO](12-databaze-a-dao.md)

Web `ukazky-db.web` je druhý web ukázek: má **databázi**. Tato kapitola ho založí z kostry webu, přidá
do migrace schématu tabulky s daty ukázek, doplní menu a upraví úvodní stránku; každá další kapitola
pak přidá jednu stránku. Referenční popis: [09 — Databáze a entity](../09-databaze-a-entity.md).

## Kostra webu

<!-- pwe-web: ukazky-db.web | zaklad mujweb-db -->

Web má všechny soubory [kostry webu s databází](../23-kostra-webu.md#2-web-s-databází): totéž co web bez
databáze (viz [00 — Založení webu](00-zalozeni-webu.md)) a k tomu:

- `conf/mariadb.conf`, `conf/mysql.conf` a `conf/postgres.conf` — spojení s databází (sekce `dbi`,
  databáze `db1`) pro každý profil; `conf/database.conf` je symlink na soubor zvoleného profilu
  (v kontejneru ho podle proměnné `PWE_PROFILE` nastavuje vstupní skript image),
- `conf/<profil>.dbversion` — migraci schématu pro každý profil,
- v `conf/web.conf` služby `DBTable`, `Session` a `Throttle` v `pwe.core_services`, entitu `Session`
  v `pwe.core_entities` a `pwe.save_opt_to => "db"`: session návštěvníka i počítadla pokusů jsou
  v databázi, takže je sdílejí všechny kontejnery webu.

V konfiguraci se mění název webu, jeho doména a název cookie:

<!-- pwe-web: ukazky-db.web | uprava conf/web.conf -->
```diff
         port     => 25,
-        hello    => 'mujweb',                                       # jmeno, kterym se web predstavi SMTP serveru (HELO/EHLO) - domena webu
+        hello    => 'ukazky-db.web',                                       # jmeno, kterym se web predstavi SMTP serveru (HELO/EHLO) - domena webu
         timeout  => 5,
@@
         # locale            => { CZE => { decimal => ",", thousands => " " } },    # zvyklosti formatovani podle jazyka (doplnuji vestavene cs, sk, en, de)
-        name                => 'Můj web',
-        title               => 'Můj web',
+        name                => 'Ukázky PWE s databází',
+        title               => 'Ukázky PWE s databází',
         keywords            => '',
         description         => '',
-        cookie_name         => 'PWE-MUJWEB',
+        cookie_name         => 'PWE-UKAZKY-DB-WEB',
         cookie_expire_guest => 3,                                     # dny
@@
         csp_report_only     => 0,                                     # 1 = politiku jen hlasit do konzole prohlizece (Content-Security-Policy-Report-Only), nic neblokovat
-        base_url            => 'mujweb',                            # adresa webu pro absolutni odkazy ($WEB->absUrl, e-maily, sitemap) a povoleny cil presmerovani. V provozu
+        base_url            => 'ukazky-db.web',                            # adresa webu pro absolutni odkazy ($WEB->absUrl, e-maily, sitemap) a povoleny cil presmerovani. V provozu
                                                                       # ji nastav se schematem ("https://www.example.cz"): jen tak je zavazna i behem requestu - s holym hostem
@@
         email_admin    => 'admin@example.com',                        # prijemce reportu enginu a e-mailu webu (musi projit is_email, ne @localhost)
-        email_subtitle => 'Můj web',
+        email_subtitle => 'Ukázky PWE s databází',
     },
```

## Migrace schématu

Soubor `conf/<profil>.dbversion` je hash kroků: klíč je číslo kroku, hodnota jeden příkaz SQL. Engine si
číslo posledního provedeného kroku pamatuje v tabulce `dbversion` a při startu provede kroky s vyšším
číslem — nová databáze tak dostane celé schéma, starší jen to, co jí chybí. Provedený krok se už
nemění; další změna schématu je vždy nový krok
([03 — Migrace schématu](../03-struktura-webu.md#migrace-schématu-confdriverdbversion)).

Kostra webu má kroky s tabulkami `session` a `throttle`. Ukázky přidávají tabulku `peaks`
(čtrnáct osmitisícovek — stránky [dao](12-databaze-a-dao.md) a [dbtable](14-strankovana-tabulka.md) z ní
jen čtou) a tabulku `notes` (poznámky návštěvníků, stránka [entity](13-entity.md)). Data tabulky `peaks`
vkládá také krok migrace.

MariaDB:

<!-- pwe-web: ukazky-db.web | uprava conf/mariadb.dbversion -->
```diff
 {
     # Migrace schematu: engine aplikuje klice vetsi nez aktualni verze (tabulka dbversion), kazdy klic = jeden
-    # prikaz SQL. Hotove kroky uz nemente - dalsi zmeny pridavejte jako 3 => "CREATE TABLE ...", 4 => "ALTER TABLE ...".
+    # prikaz SQL. Hotove kroky uz nemente - dalsi zmeny pridavejte jako 6 => "CREATE TABLE ...", 7 => "ALTER TABLE ...".
     1 => "
         CREATE TABLE `session` (
@@
         ) ENGINE=InnoDB DEFAULT CHARSET=ascii COLLATE=ascii_bin;
     ",
+    # Data ukazek: tabulka peaks (stranky dao a dbtable z ni jen ctou) a tabulka notes (poznamky
+    # navstevniku, stranka entity).
+    3 => "
+        CREATE TABLE `peaks` (
+          `id` int(8) unsigned NOT NULL AUTO_INCREMENT,
+          `name` varchar(64) NOT NULL,
+          `range_name` varchar(64) NOT NULL,
+          `height` int(11) NOT NULL,
+          `first_ascent` int(11) NOT NULL,
+          PRIMARY KEY (`id`)
+        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb3 COLLATE=utf8mb3_czech_ci;
+    ",
+    4 => "
+        INSERT INTO peaks (name, range_name, height, first_ascent) VALUES
+          ('Mount Everest', 'Himalaya', 8849, 1953),
+          ('K2', 'Karakoram', 8611, 1954),
+          ('Kangchenjunga', 'Himalaya', 8586, 1955),
+          ('Lhotse', 'Himalaya', 8516, 1956),
+          ('Makalu', 'Himalaya', 8485, 1955),
+          ('Cho Oyu', 'Himalaya', 8188, 1954),
+          ('Dhaulagiri', 'Himalaya', 8167, 1960),
+          ('Manaslu', 'Himalaya', 8163, 1956),
+          ('Nanga Parbat', 'Himalaya', 8126, 1953),
+          ('Annapurna', 'Himalaya', 8091, 1950),
+          ('Gasherbrum I', 'Karakoram', 8080, 1958),
+          ('Broad Peak', 'Karakoram', 8051, 1957),
+          ('Gasherbrum II', 'Karakoram', 8035, 1956),
+          ('Shishapangma', 'Himalaya', 8027, 1964);
+    ",
+    5 => "
+        CREATE TABLE `notes` (
+          `id` int(8) unsigned NOT NULL AUTO_INCREMENT,
+          `owner` varchar(64) NOT NULL,
+          `title` varchar(80) NOT NULL,
+          `done` int(11) NOT NULL DEFAULT 0,
+          `created_at` int(11) NOT NULL,
+          PRIMARY KEY (`id`),
+          KEY `owner` (`owner`)
+        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb3 COLLATE=utf8mb3_czech_ci;
+    ",
 };
```

MySQL (stejné kroky jako MariaDB):

<!-- pwe-web: ukazky-db.web | uprava conf/mysql.dbversion -->
```diff
 {
     # Migrace schematu: engine aplikuje klice vetsi nez aktualni verze (tabulka dbversion), kazdy klic = jeden
-    # prikaz SQL. Hotove kroky uz nemente - dalsi zmeny pridavejte jako 3 => "CREATE TABLE ...", 4 => "ALTER TABLE ...".
+    # prikaz SQL. Hotove kroky uz nemente - dalsi zmeny pridavejte jako 6 => "CREATE TABLE ...", 7 => "ALTER TABLE ...".
     1 => "
         CREATE TABLE `session` (
@@
         ) ENGINE=InnoDB DEFAULT CHARSET=ascii COLLATE=ascii_bin;
     ",
+    # Data ukazek: tabulka peaks (stranky dao a dbtable z ni jen ctou) a tabulka notes (poznamky
+    # navstevniku, stranka entity).
+    3 => "
+        CREATE TABLE `peaks` (
+          `id` int(8) unsigned NOT NULL AUTO_INCREMENT,
+          `name` varchar(64) NOT NULL,
+          `range_name` varchar(64) NOT NULL,
+          `height` int(11) NOT NULL,
+          `first_ascent` int(11) NOT NULL,
+          PRIMARY KEY (`id`)
+        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb3 COLLATE=utf8mb3_czech_ci;
+    ",
+    4 => "
+        INSERT INTO peaks (name, range_name, height, first_ascent) VALUES
+          ('Mount Everest', 'Himalaya', 8849, 1953),
+          ('K2', 'Karakoram', 8611, 1954),
+          ('Kangchenjunga', 'Himalaya', 8586, 1955),
+          ('Lhotse', 'Himalaya', 8516, 1956),
+          ('Makalu', 'Himalaya', 8485, 1955),
+          ('Cho Oyu', 'Himalaya', 8188, 1954),
+          ('Dhaulagiri', 'Himalaya', 8167, 1960),
+          ('Manaslu', 'Himalaya', 8163, 1956),
+          ('Nanga Parbat', 'Himalaya', 8126, 1953),
+          ('Annapurna', 'Himalaya', 8091, 1950),
+          ('Gasherbrum I', 'Karakoram', 8080, 1958),
+          ('Broad Peak', 'Karakoram', 8051, 1957),
+          ('Gasherbrum II', 'Karakoram', 8035, 1956),
+          ('Shishapangma', 'Himalaya', 8027, 1964);
+    ",
+    5 => "
+        CREATE TABLE `notes` (
+          `id` int(8) unsigned NOT NULL AUTO_INCREMENT,
+          `owner` varchar(64) NOT NULL,
+          `title` varchar(80) NOT NULL,
+          `done` int(11) NOT NULL DEFAULT 0,
+          `created_at` int(11) NOT NULL,
+          PRIMARY KEY (`id`),
+          KEY `owner` (`owner`)
+        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb3 COLLATE=utf8mb3_czech_ci;
+    ",
 };
```

PostgreSQL má vlastní zápis typů (`SERIAL` místo `AUTO_INCREMENT`) a index tabulky `notes` zakládá
samostatným krokem, protože každý krok je jeden příkaz:

<!-- pwe-web: ukazky-db.web | uprava conf/postgres.dbversion -->
```diff
 {
     # Migrace schematu: engine aplikuje klice vetsi nez aktualni verze (tabulka dbversion), kazdy klic = jeden
-    # prikaz SQL. Hotove kroky uz nemente - dalsi zmeny pridavejte jako 4 => "CREATE TABLE ...", 5 => "ALTER TABLE ...".
+    # prikaz SQL. Hotove kroky uz nemente - dalsi zmeny pridavejte jako 8 => "CREATE TABLE ...", 9 => "ALTER TABLE ...".
     1 => "
         CREATE TABLE session (
@@
     ",
     3 => "CREATE INDEX throttle_expire ON throttle (expire);",
+    # Data ukazek: tabulka peaks (stranky dao a dbtable z ni jen ctou) a tabulka notes (poznamky
+    # navstevniku, stranka entity).
+    4 => "
+        CREATE TABLE peaks (
+            id           SERIAL        NOT NULL PRIMARY KEY,
+            name         VARCHAR(64)   NOT NULL,
+            range_name   VARCHAR(64)   NOT NULL,
+            height       INTEGER       NOT NULL,
+            first_ascent INTEGER       NOT NULL
+        );
+    ",
+    5 => "
+        INSERT INTO peaks (name, range_name, height, first_ascent) VALUES
+          ('Mount Everest', 'Himalaya', 8849, 1953),
+          ('K2', 'Karakoram', 8611, 1954),
+          ('Kangchenjunga', 'Himalaya', 8586, 1955),
+          ('Lhotse', 'Himalaya', 8516, 1956),
+          ('Makalu', 'Himalaya', 8485, 1955),
+          ('Cho Oyu', 'Himalaya', 8188, 1954),
+          ('Dhaulagiri', 'Himalaya', 8167, 1960),
+          ('Manaslu', 'Himalaya', 8163, 1956),
+          ('Nanga Parbat', 'Himalaya', 8126, 1953),
+          ('Annapurna', 'Himalaya', 8091, 1950),
+          ('Gasherbrum I', 'Karakoram', 8080, 1958),
+          ('Broad Peak', 'Karakoram', 8051, 1957),
+          ('Gasherbrum II', 'Karakoram', 8035, 1956),
+          ('Shishapangma', 'Himalaya', 8027, 1964);
+    ",
+    6 => "
+        CREATE TABLE notes (
+            id          SERIAL        NOT NULL PRIMARY KEY,
+            owner       VARCHAR(64)   NOT NULL,
+            title       VARCHAR(80)   NOT NULL,
+            done        INTEGER       NOT NULL DEFAULT 0,
+            created_at  INTEGER       NOT NULL
+        );
+    ",
+    7 => "CREATE INDEX notes_owner ON notes (owner);",
 };
```

Web udržuje migraci pro všechny tři databáze, i když běží jen nad jednou — profil se pak dá změnit bez
úprav kódu. Stránky ukázek používají jen SQL, které je ve všech třech stejné.

## Menu

Menu a úvodní stránka fungují stejně jako u webu bez databáze
([00 — Založení webu](00-zalozeni-webu.md#menu)): seznam stránek ukázek je v proměnné `ukazky` šablony
`Sites/Default/layout_body.html` a rozbalovací položka menu ho projde cyklem.

<!-- pwe-web: ukazky-db.web | uprava Sites/Default/layout_body.html -->
```diff
 <body>
 [% PROCESS templates/resource_bundle.tmpl %]
+[% # stranky ukazek v poradi menu; seznam pouziva i uvodni stranka (Pages/default/main.html) %]
+[% ukazky = ['dao', 'entity', 'dbtable', 'session'] %]
 <nav class="navbar navbar-expand-lg bg-body-tertiary border-bottom mb-4">
   <div class="container">
@@
       <ul class="navbar-nav me-auto">
         <li class="nav-item"><a class="nav-link[% IF idp == "default" %] active[% END %]" href="[% script_name | html %]?page=default&amp;func=default">[% rb.menu_home %]</a></li>
+        <li class="nav-item dropdown">
+          <a class="nav-link dropdown-toggle[% IF ukazky.grep("^${idp}\$").size %] active[% END %]" href="#" role="button" data-bs-toggle="dropdown" aria-expanded="false">[% rb.menu_examples %]</a>
+          <ul class="dropdown-menu">
+            [% FOREACH p IN ukazky %]
+            <li><a class="dropdown-item[% IF idp == p %] active[% END %]" href="[% pwe.url(page=p) | html %]">[% rb.menu_page.$p %]</a></li>
+            [% END %]
+          </ul>
+        </li>
       </ul>
       <ul class="navbar-nav ms-auto">
```

Názvy položek jsou texty vzhledu (`rb.menu_page.<stránka>`):

<!-- pwe-web: ukazky-db.web | uprava Sites/Default/rb.tmpl -->
```diff
-[% SET rb.site_brand = "Můj web" %]
+[% SET rb.site_brand = "Ukázky PWE s databází" %]
 [% SET rb.menu_home = "Domů" %]
+[% SET rb.menu_examples = "Ukázky" %]
+[% SET rb.menu_page.dao = "Databáze: dotazy" %]
+[% SET rb.menu_page.entity = "Databáze: entity" %]
+[% SET rb.menu_page.dbtable = "Stránkovaná tabulka" %]
+[% SET rb.menu_page.session = "Session v databázi" %]
 [% SET rb.footer_text = "Postaveno na PWE (Perl Web Engine)." %]

```

<!-- pwe-web: ukazky-db.web | uprava Sites/Default/rb_EN.tmpl -->
```diff
-[% SET rb.site_brand = "Můj web" %]
+[% SET rb.site_brand = "Ukázky PWE s databází" %]
 [% SET rb.menu_home = "Home" %]
+[% SET rb.menu_examples = "Examples" %]
+[% SET rb.menu_page.dao = "Database: queries" %]
+[% SET rb.menu_page.entity = "Database: entities" %]
+[% SET rb.menu_page.dbtable = "Paged table" %]
+[% SET rb.menu_page.session = "Session in the database" %]
 [% SET rb.footer_text = "Powered by PWE (Perl Web Engine)." %]

```

## Rámeček ukázky

Stránky ukázek skládají obsah z rámečků s nadpisem — šablona, do které se obsah vkládá direktivou
`WRAPPER` Template Toolkitu:

<!-- pwe-web: ukazky-db.web | soubor Sites/Default/ukazka.html -->
```html
[% # Ramecek jedne ukazky; pouziti: WRAPPER Sites/Default/ukazka.html title=rb.nadpis %]
<section class="card mb-4">
  <h2 class="card-header h5">[% title | html %]</h2>
  <div class="card-body">[% content %]</div>
</section>
```

## Úvodní stránka

Úvodní stránka vypíše odkazy na ukázky ze seznamu `ukazky`:

<!-- pwe-web: ukazky-db.web | soubor Pages/default/main.html -->
```html
[% PROCESS templates/resource_bundle.tmpl %]
<h1 class="border-bottom pb-2 mb-3">[% rb.site_brand %]</h1>
<p class="lead">[% rb.home_intro %]</p>
<div class="list-group">
  [% FOREACH p IN ukazky %]
  <a class="list-group-item list-group-item-action" href="[% pwe.url(page=p) | html %]">[% rb.menu_page.$p %]</a>
  [% END %]
</div>
```

<!-- pwe-web: ukazky-db.web | uprava Pages/default/rb.tmpl -->
```diff

-[% SET rb.home_title = "Můj web" %]
-[% SET rb.home_intro = "Nový web vytvořený nad enginem PWE. Obsah této stránky je v Pages/default/main.html, vzhled v Sites/Default/layout_*.html, texty v rb.tmpl." %]
+[% SET rb.home_title = "Ukázky PWE s databází" %]
+[% SET rb.home_intro = "Web s databází sestavený z příkladů v dokumentaci PWE. Každá stránka předvádí jedno téma; její úplný zdrojový kód je v kapitole dokumentace téhož jména." %]

 [% SET rb.msg.error_language = "Neznámý jazyk." %]
```

<!-- pwe-web: ukazky-db.web | uprava Pages/default/rb_EN.tmpl -->
```diff

-[% SET rb.home_title = "Můj web" %]
-[% SET rb.home_intro = "A new web built on the PWE engine. Edit Pages/default/main.html for content, Sites/Default/layout_*.html for the look and rb.tmpl for texts." %]
+[% SET rb.home_title = "Ukázky PWE s databází" %]
+[% SET rb.home_intro = "A web with a database built from the examples in the PWE documentation. Each page shows one topic; its complete source code is in the documentation chapter of the same name." %]

 [% SET rb.msg.error_language = "Unknown language." %]
```

## Spuštění

```bash
make run       # http://127.0.0.1:7778/
make check
```

Příkazy jsou z `Makefile` webu ([24 — Prostředí webu](../24-prostredi-webu.md)). `make run` spustí web
spolu s databází; migrace schématu proběhne při startu enginu. Databáze vývojového stacku má data ve svazku Dockeru — krok migrace, který
už proběhl, se po úpravě souboru `.dbversion` znovu neprovede.

## Ověření

Tabulka počítá s prázdnou databází: zápisy z předchozího průchodu by její výsledek změnily.

<!-- pwe-web: ukazky-db.web | overeni -->
| Request | Stav | Odpověď obsahuje | Odpověď neobsahuje |
| --- | --- | --- | --- |
| `page=default&func=default` | 200 | `<html lang="cs"` `<title>Ukázky PWE s databází</title>` `href="pwe.fcgi?page=dao">Databáze: dotazy</a>` `href="pwe.fcgi?page=entity">Databáze: entity</a>` `href="pwe.fcgi?page=dbtable">Stránkovaná tabulka</a>` `href="pwe.fcgi?page=session">Session v databázi</a>` | `Database: queries` |
| `page=default&func=setlanguage&lang=EN` | 200 | `<html lang="en"` `Database: queries` `Session in the database` | `Databáze: dotazy` |
| `page=default&func=default` | 200 | `<html lang="en"` `Examples` | |
| `page=default&func=setlanguage&lang=XX` | 200 | `Unknown language.` | |
| `page=default&func=setlanguage&lang=CZE` | 200 | `<html lang="cs"` `Ukázky` | |
| `page=neexistuje&func=default` | 404 | | `Databáze: dotazy</a>` |

---

Další: [12 — Databáze a DAO](12-databaze-a-dao.md)
