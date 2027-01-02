# 15 — Vestavěné moduly enginu

Co engine (submodul `PWE/`, v kontejneru `/PWE`) dává k dispozici každému webu, jak se to zapíná a co lze přebít. Web si moduly enginu zapíná v `conf/web.conf`
(`pwe.core_pages`, `core_sites`, `core_services`, `core_entities` — „core“ v názvech klíčů znamená
kořen enginu); šablony a statika enginu jsou dostupné vždy. Modul nebo
šablona stejné cesty ve webu má přednost.

## Stránky (`Pages`)

| Stránka | Zapnout | Účel |
| --- | --- | --- |
| `css` | `core_pages` (výchozí) | `?page=css&func=default` vrací CSS webu — statický `css.static_css`, nebo SCSS přeložené přes `css.scss_bin` |
| `errorPage` | výchozí | chybové odpovědi `e400`, `e401`, `e404`, `e500`, `cgi_error` (413 při velkém uploadu; akce jen pro engine — atribut `internal`) a metoda `status($kod \| {status, msg, headers})` pro ostatní stavy (403, 405, 429, 503, …; není to akce, z URL ji zavolat nejde); layouty `http.layout_error_*`, texty a titulky `rb.msg.error_*` (403 CSRF: `rb.msg.error_csrf`, neznámý stav: `rb.msg.error_status`). Hodnoty z requestu tiskne escapované; zprávu (messenger), která zůstala z dřívějšího requestu, místo textu chyby nezobrazí — ukáže se až na další běžné stránce |
| `systemPage` | výchozí | servírování souborů z `pwe.assets_dir`/`assets_file` (`file`; Content-Type podle přípony, cache, `X-Content-Type-Options: nosniff`) a výpis adresářů z `pwe.assets_browse_dir` (`folder`); volá ji engine, ne web. Cesta mimo povolené adresáře = 401 (`pwe.static_deny_status`), skrytý soubor (jméno začíná tečkou) = 404; soubory s aktivním obsahem (`html htm xhtml xht shtml svg svgz xml xsl xslt js mjs`) z adresáře nahraných souborů (`pwe.assets_untrusted_dir`, výchozí `pwe.upload_dir`) posílá jen ke stažení (`Content-Disposition: attachment`) |
| `sitemap` | ručně (+ `core_services => ["Sitemap"]`) | `sitemap.xml` (akce `xml`) a `robots.txt` (akce `robots`) ze služby `Sitemap`; veřejná cache, `ETag`, bez cookie session. Adresy `/sitemap.xml` a `/robots.txt` jí přiřadí `http.routes` ([08](08-sluzby.md#sitemap--sitemapxml-a-robotstxt)) |
| `account` | ručně (+ `core_services => ["Session", "Throttle", "Email", "Accounts"]`, `core_entities => ["Session", "MailQueue", "Account"]`; [varianta kostry s účty](23-kostra-webu.md#3-web-s-účty-uživatelů)) | přihlášení, registrace, potvrzení e-mailu, zapomenuté heslo, změna hesla a odhlášení (`?page=account`) nad službou `Accounts`; vzhled `Default`. Šablony a texty přepíše stejnojmenný soubor v `Pages/account/` webu; názvy polí formulářů (`email`, `password`, `password2`, `password_old`, `name`, `token`) jsou v [11](11-uzivatele-a-prava.md#stránka-account); shodu `password2` s `password` hlídá validátor stránky `samePassword` |
| `identity` | ručně (+ stránka `account`, `core_services => ["Http", "Identity"]`, `core_entities => ["Identity"]`; [varianta kostry](23-kostra-webu.md#4-web-s-přihlášením-přes-jinou-službu)) | přihlášení účtem Google, Seznam, Facebook, Microsoft, mojeID nebo LinkedIn a ověření e-mailu kódem nad službou `Identity`; vzhled `Default` ([11](11-uzivatele-a-prava.md#přihlášení-přes-jinou-službu)) |
| `formExamples` | ručně | ukázka formuláře s `defined`, uploadem a AJAX odpovědí; nahrávat smí jen přihlášený uživatel (`$USER->getUid`), bez přihlášení jen ve vývojovém režimu — jinak chyba `error_upload_disabled` |
| `ajaxExamples` | ručně | ukázka AJAX odkazů a náhrady více elementů (akce `replaceHTMLSimple`, `replaceHTML`), přesměrování hlavičkou `AjaxRedirect` (`redirectAjax`, se zprávou po přesměrování `redirectAjax2`) a chyby vstupu s kódem 400 a zprávou v messengeru (`replaceHTMLSimpleError`, `replaceHTMLError`) |
| `responsive` | ručně (+ `core_sites => ["Responsive"]`) | ukázka stránky v jiném vzhledu |

**`errorPage`, `systemPage` a vzhled `Default` potřebuje každý web** — vlastní, nebo z enginu
(`pwe.core_pages`, `pwe.core_sites`): stránky enginu injektují `Site_Default`, bez `errorPage` nemají
chybové stavy žádné tělo odpovědi a bez `systemPage` engine nevydá ani `favicon.ico`.

Chceš-li jinou chybovou stránku, vytvoř ve webu `Pages/errorPage/` (kopie z enginu + úpravy)
— web vyhraje. Vlastní `errorPage` bez metody `status` funguje dál: 403 se vykreslí její `e401`, ostatní
nové stavy `e500` ([13 — Cookbook](13-cookbook.md#10-vlastní-chybové-stránky)). Stránky `*Examples`
jsou ukázky pro vývoj a do provozu nepatří (smaž je z `core_pages`); `make check` na `formExamples`
upozorní.

Ukázkovou stránku enginu zapneš přidáním jejího názvu do `pwe.core_pages` (u `responsive` i vzhledu
`Responsive` do `pwe.core_sites`) a restartem enginu. Ukázky, které jsou psané jako stránky webu —
s úplnými soubory a ověřenými requesty —, jsou v dokumentaci: [Ukázky](ukazky/README.md).

Kostry vlastních modulů jsou v kapitolách [04](04-stranky.md#kostra), [07](07-vzhled-site.md#modul-vzhledu),
[08](08-sluzby.md#kontrakt) a [09](09-databaze-a-entity.md#definice); generátor kódu engine nemá.

## Vzhledy (`Sites`)

| Vzhled | Účel |
| --- | --- |
| `Default` | tenká fasáda nad `Libs::Web` bez layoutů; použije se jen tehdy, když web nemá vlastní `Sites/Default` (pak se renderuje holým `templates/LayoutHeader.html`/`LayoutBody.html`) |
| `Responsive` | ukázkový vzhled s vlastními layouty (`layout_header.html`, `layout_body.html`) a CSS `assets/css/responsive.css`; ukazuje `getDefaultTemplateValues`, `printHtmlHeader` a `printHtmlLayout`, ale **není to vzor modulu** — nemá `AUTOLOAD` ani blok `KOMODO`, umí jen metody, které vyjmenovává. Kostry vzhledu jsou v [07](07-vzhled-site.md#modul-vzhledu) |

Každý reálný web má vlastní `Sites/Default` (je v kostře webu) — [07 — Vzhled](07-vzhled-site.md).

## Služby (`Services`)

| Služba | Závislosti | Účel |
| --- | --- | --- |
| `Session` | entita `Session`, tabulka `session` | DB session uživatele (`newSession`, `getValue`, `setValue`, `regenerate`, `destroySession`, `flush`) |
| `UserAccount` | `Session` | **ukázka bez přihlášení**: jen ve vývojovém režimu (`pwe.development = 1`) dá každému skupinu `admin`, jinak nikomu; weby mají vlastní (je v kostře) |
| `DBTable` | databáze (žádná entita ani vlastní tabulka — nic si neukládá) | stránkované a řaditelné tabulky (`genTable`) + šablony `pagination.html`, `pager.html`, `orderby.html`; stav tabulky nese adresa requestu |
| `Email` | `pwe.smtp_servers`; s `email.storage => "db"` entita `MailQueue` a tabulka `mailqueue`, s `"file"` adresář `sessions/mailqueue/` (web bez databáze) | e-mail ze šablony a fronta e-mailů (`sendTemplate`, `addEmailToQueue`, `sendAllEmail`, `updateSendResult`) |
| `Throttle` | žádné; s `throttle.storage => "db"` tabulka `throttle` | limit počtu pokusů: atribut stránky `throttle` (odpověď 429) a metody `hit`, `peek`, `reset`, `key` |
| `Cache` | žádné (soubory v `ramdisk/cache/`) | cache dat společná pro procesy jednoho kontejneru: `fetch`, `set`, `get`, `delete`, `clear` |
| `Http` | žádné | klient HTTP pro cizí API: `get`, `post`, `postJson`, `request`; časový limit, limit velikosti, ověření TLS, `public_only` |
| `Images` | `Image::Magick` (je ve všech image PWE); soubory v `uploadfile/thumbs/` | miniatury obrázků s cache: `thumbnail`, `info`, `purge`, `cleanup` |
| `Sitemap` | stránka `sitemap` | adresy webu pro vyhledávače a text `robots.txt`: `addSource`, `entries`, `xml`, `robots` |
| `Accounts` | služby `Session`, `Throttle`, `Email`; entity `Account`, `Session`, `MailQueue`; tabulka `account`, sloupec `session.uid`; `http.base_url` | účty uživatelů: `login`, `logout`, `current`, `register`, `confirm`, `requestReset`, `resetPassword`, `changePassword`, `create` ([11](11-uzivatele-a-prava.md#účty)) |
| `Identity` | služby `Session`, `Accounts`, `Http`, `Throttle`, `Email`; entita `Identity`; tabulka `account_identity`, sloupec `session.login_flow` | přihlášení přes jinou službu: `providers`, `begin`, `finish`, `overview`, `removeLink`, `addProvider` ([11](11-uzivatele-a-prava.md#přihlášení-přes-jinou-službu)) |

API: [08 — Služby](08-sluzby.md), [14 — API reference](14-api-reference.md).

## Entity (`Entities`)

| Entita | Tabulka | Poznámka |
| --- | --- | --- |
| `Entity.pm` | — | základní třída všech entit (`use base qw(Entities::Entity)`): DAO delegace, automatická razítka |
| `Session` | `session` | setter `messenger` zhušťuje HTML |
| `MailQueue` | `mailqueue` | validace `mailto`/`mailfrom`, stavy `sendstatus` Y/N/E, příloha base64 (tar) |
| `Account` | `account` | účet uživatele: e-mail malými písmeny (jedinečný), hash hesla, skupiny jako seznam oddělený čárkou, otisk jednorázového odkazu |
| `Identity` | `account_identity` | propojení účtu se službou: `uid`, `provider`, `subject` (neměnné id uživatele u služby) |

SQL tabulek `session`, `mailqueue`, `account` a `account_identity` je v migracích [kostry webu](23-kostra-webu.md#migrace-schématu).
Služba `DBTable` tabulku nemá, nic si neukládá.

## Šablony (`templates`)

| Šablona | Účel |
| --- | --- |
| `LayoutHeader.html`, `LayoutBody.html` | výchozí holé layouty (bez vlastního vzhledu) |
| `LayoutErrorHeader.html`, `LayoutErrorBody.html` | layouty chybových stránek |
| `messenger.html` | flash zpráva (Bootstrap 5 alert) |
| `csrf.html` | skryté pole `csrf_token` do formuláře ([06](06-sablony-a-i18n.md#csrf-token-ve-formuláři)) |
| `meta.html` | metadata stránky do `<head>` (popis, klíčová slova, `robots`, `canonical`, Open Graph) a `<meta name="csrf-token">` pro `pwe.js` ([06](06-sablony-a-i18n.md#metadata-stránky-templatesmetahtml)) |
| `resource_bundle.tmpl` | načtení rb souborů (`rb_list`) |
| `href.tmpl` | odkaz klasický / AJAX JSON / AJAX HTML |
| `DumpData.tmpl` | výpis všech proměnných šablony — jen ve vývojovém režimu |
| `niceprice.tmpl`, `taxprice.tmpl` | formátování ceny / ceny s DPH |

Přebití: stejná cesta ve webu (`templates/messenger.html`).

Šablony HTTP hlaviček (`HttpHeader*.tmpl`) engine od verze 3.0.0 nemá — hlavičky sestavuje
`Libs::Web::printHttpHeader()` ([10 — AJAX](10-ajax.md#typy-http-hlaviček)). Web, který má vlastní
`templates/HttpHeader<Typ>.tmpl`, ji engine použije dál.

## Statika (`assets`)

| Cesta | Obsah |
| --- | --- |
| `assets/javascript/pwe.js`, `ajaxprogress.js` | klientská AJAX vrstva a indikátory průběhu |
| `assets/javascript/jquery-4.0.0/` | jQuery 4.0.0 |
| `assets/javascript/bootstrap-5.3.8/`, `assets/css/bootstrap-5.3.8/` | Bootstrap 5.3.8 (`bootstrap.bundle.min.js`, `bootstrap.min.css`) |
| `assets/css/fontawesome-free-6.4.2/`, `assets/fonts/fontawesome-free-6.4.2/` | Font Awesome 6.4.2 (CSS odkazuje na `/assets/fonts/...`) |
| `assets/css/responsive.css`, `assets/images/*.svg` | pro vzhled `Responsive` |
| `assets/images/ajax-loader.gif` | indikátor průběhu |
| `favicon.ico` (kořen enginu) | výchozí favicon, web může mít vlastní |

Servíruje je nginx (compose) nebo engine (`systemPage`) z `assets/`; web je nekopíruje. Knihovny
třetích stran se neupravují:

| Knihovna | Verze | Kde | Zdroj |
| --- | --- | --- | --- |
| Bootstrap | 5.3.8 | `assets/css/bootstrap-5.3.8/`, `assets/javascript/bootstrap-5.3.8/` | <https://github.com/twbs/bootstrap/releases/tag/v5.3.8> |
| jQuery | 4.0.0 | `assets/javascript/jquery-4.0.0/` | <https://code.jquery.com/jquery-4.0.0.min.js> |
| Font Awesome Free | 6.4.2 | `assets/css/fontawesome-free-6.4.2/` (`all.min.css` s cestami `/assets/fonts/…`), `assets/fonts/fontawesome-free-6.4.2/` | <https://fontawesome.com/download> |
| Data::Validate | 0.08 | `Libs/Validate/Data.pm` | <https://metacpan.org/dist/Data-Validate> |
| Data::Validate::MySQL | 0.03 | `Libs/Validate/MySQL.pm` | <https://metacpan.org/dist/Data-Validate-MySQL> |

## Knihovny (`Libs`)

| Modul | Role |
| --- | --- |
| `Config`, `Log`, `Validate` (+ `Validate/Data`, `MySQL`, `Postgres`) | konfigurace, log, validátory |
| `User`, `Web` | stav requestu, render |
| `Password` | hash hesla přes `crypt()` systému (bcrypt); web ho volá jen přes `$USER->hashPassword` a `verifyPassword` |
| `Pages`, `Sites`, `Services`, `Entities` | loadery a injektáž |
| `MyDBI` (+ `MyDBI/DAO`, `MyDBI/DRIVER/MySQL`, `MyDBI/DRIVER/Postgre`) | databáze |
| `Send` | SMTP e-mail (používá `Services::Email` a reporty) |
| `Pics` | ImageMagick (`identify`, `convert`) |

CPAN moduly dostupné webům ve všech image PWE (`JSON`, `HTTP::Tiny` + `IO::Socket::SSL`, `Crypt::OpenSSL::RSA`, `Image::Magick`, `Digest::SHA`, `URI`, …; DB ovladače jen v image profilu; `LWP::UserAgent`, `Data::UUID` ani `curl` v nich nejsou — web si je přidá ve svém `Dockerfile`): [17 — Nasazení](17-nasazeni.md#moduly-dostupné-kódu-webu).

Do `Libs` web nesahá ani je ne-`require`-uje; vše dostane konstruktorem a injektáží.

## Verze a kompatibilita

`VERSION` (semver) a `CHANGELOG.md`. Web říká `pwe.require_core => ">=3.0"`; nesplnění
= engine nenastartuje s jasnou chybou. Změna kontraktu stránky/vzhledu nebo sdílených šablon
zvyšuje major verzi. Co zkontrolovat ve webu psaném pro verzi 2.x, vyjmenovává oddíl
„Změny chování“ u verze 3.0.0 v [`CHANGELOG.md`](../CHANGELOG.md).
