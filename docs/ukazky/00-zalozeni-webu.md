# Ukázky 00 — Založení webu

[← Rozcestník ukázek](README.md) · další: [01 — Stránka a akce](01-stranka-a-akce.md)

Web `ukazky.web` je web **bez databáze** ve dvou jazycích. Tato kapitola ho založí z kostry webu,
doplní menu se stránkami ukázek a upraví úvodní stránku; každá další kapitola pak přidá jednu stránku.

## Kostra webu

<!-- pwe-web: ukazky.web | zaklad mujweb -->

Web má všechny soubory [kostry webu bez databáze](../23-kostra-webu.md#1-web-bez-databáze): úvodní
stránku (`Pages/default`), vzhled (`Sites/Default`), službu `UserAccount` a konfiguraci. První jazyk
(`CZE`) má texty v souborech `rb.tmpl`, druhý v `rb_EN.tmpl`. V konfiguraci se mění název webu, jeho
doména a název cookie:

<!-- pwe-web: ukazky.web | uprava conf/web.conf -->
```diff
         port     => 25,
-        hello    => 'mujweb',                                       # jmeno, kterym se web predstavi SMTP serveru (HELO/EHLO) - domena webu
+        hello    => 'ukazky.web',                                       # jmeno, kterym se web predstavi SMTP serveru (HELO/EHLO) - domena webu
         timeout  => 5,
@@
         # locale            => { CZE => { decimal => ",", thousands => " " } },    # zvyklosti formatovani podle jazyka (doplnuji vestavene cs, sk, en, de)
-        name                => 'Můj web',
-        title               => 'Můj web',
+        name                => 'Ukázky PWE',
+        title               => 'Ukázky PWE',
         keywords            => '',
         description         => '',
-        cookie_name         => 'PWE-MUJWEB',
+        cookie_name         => 'PWE-UKAZKY-WEB',
         cookie_expire_guest => 3,                                     # dny
@@
         csp_report_only     => 0,                                     # 1 = politiku jen hlasit do konzole prohlizece (Content-Security-Policy-Report-Only), nic neblokovat
-        base_url            => 'mujweb',                            # adresa webu pro absolutni odkazy ($WEB->absUrl, e-maily, sitemap) a povoleny cil presmerovani. V provozu
+        base_url            => 'ukazky.web',                            # adresa webu pro absolutni odkazy ($WEB->absUrl, e-maily, sitemap) a povoleny cil presmerovani. V provozu
                                                                       # ji nastav se schematem ("https://www.example.cz"): jen tak je zavazna i behem requestu - s holym hostem
@@
         email_admin    => 'admin@example.com',                        # prijemce reportu enginu a e-mailu webu (musi projit is_email, ne @localhost)
-        email_subtitle => 'Můj web',
+        email_subtitle => 'Ukázky PWE',
     },
```

## Menu

Menu je součást vzhledu: šablona `Sites/Default/layout_body.html`. Seznam stránek ukázek je v ní jednou,
v proměnné `ukazky`; rozbalovací položka menu ho projde cyklem. Adresu stránky skládá `pwe.url(page=…)`,
aktivní položku pozná šablona podle proměnné `idp`, kterou stránka nastavuje voláním `$WEB->setIDP()`.

<!-- pwe-web: ukazky.web | uprava Sites/Default/layout_body.html -->
```diff
 <body>
 [% PROCESS templates/resource_bundle.tmpl %]
+[% # stranky ukazek v poradi menu; seznam pouziva i uvodni stranka (Pages/default/main.html) %]
+[% ukazky = ['akce', 'validace', 'sablony', 'format', 'formular', 'ajax', 'zpravy', 'vzhled', 'sluzby', 'prihlaseni'] %]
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

Rozbalovací menu je komponenta Bootstrapu zapnutá atributem `data-bs-toggle="dropdown"` — žádný skript
ve stránce (politika `http.csp` webu ho nedovoluje, viz
[11 — Stránka bez vloženého skriptu a stylu](../11-uzivatele-a-prava.md#stránka-bez-vloženého-skriptu-a-stylu)).

Názvy položek jsou texty vzhledu. Klíč `rb.menu_page.<stránka>` je položka hashe, takže ho šablona
najde podle názvu stránky v proměnné (`rb.menu_page.$p`):

<!-- pwe-web: ukazky.web | uprava Sites/Default/rb.tmpl -->
```diff
-[% SET rb.site_brand = "Můj web" %]
+[% SET rb.site_brand = "Ukázky PWE" %]
 [% SET rb.menu_home = "Domů" %]
+[% SET rb.menu_examples = "Ukázky" %]
+[% SET rb.menu_page.akce = "Stránka a akce" %]
+[% SET rb.menu_page.validace = "Validace vstupu" %]
+[% SET rb.menu_page.sablony = "Šablony a texty" %]
+[% SET rb.menu_page.format = "Formátování a stránkování" %]
+[% SET rb.menu_page.formular = "Formuláře" %]
+[% SET rb.menu_page.ajax = "AJAX" %]
+[% SET rb.menu_page.zpravy = "Zprávy uživateli" %]
+[% SET rb.menu_page.vzhled = "Vzhled" %]
+[% SET rb.menu_page.sluzby = "Služby" %]
+[% SET rb.menu_page.prihlaseni = "Hesla a limit pokusů" %]
 [% SET rb.footer_text = "Postaveno na PWE (Perl Web Engine)." %]

```

<!-- pwe-web: ukazky.web | uprava Sites/Default/rb_EN.tmpl -->
```diff
-[% SET rb.site_brand = "Můj web" %]
+[% SET rb.site_brand = "Ukázky PWE" %]
 [% SET rb.menu_home = "Home" %]
+[% SET rb.menu_examples = "Examples" %]
+[% SET rb.menu_page.akce = "Page and actions" %]
+[% SET rb.menu_page.validace = "Input validation" %]
+[% SET rb.menu_page.sablony = "Templates and texts" %]
+[% SET rb.menu_page.format = "Formatting and paging" %]
+[% SET rb.menu_page.formular = "Forms" %]
+[% SET rb.menu_page.ajax = "AJAX" %]
+[% SET rb.menu_page.zpravy = "Messages" %]
+[% SET rb.menu_page.vzhled = "Site layout" %]
+[% SET rb.menu_page.sluzby = "Services" %]
+[% SET rb.menu_page.prihlaseni = "Passwords and attempt limits" %]
 [% SET rb.footer_text = "Powered by PWE (Perl Web Engine)." %]

```

## Rámeček ukázky

Stránky ukázek skládají obsah z rámečků s nadpisem. Rámeček je šablona, do které se obsah vkládá
direktivou `WRAPPER` Template Toolkitu — text mezi `[% WRAPPER … %]` a `[% END %]` dostane šablona
v proměnné `content`:

<!-- pwe-web: ukazky.web | soubor Sites/Default/ukazka.html -->
```html
[% # Ramecek jedne ukazky; pouziti: WRAPPER Sites/Default/ukazka.html title=rb.nadpis %]
<section class="card mb-4">
  <h2 class="card-header h5">[% title | html %]</h2>
  <div class="card-body">[% content %]</div>
</section>
```

## Úvodní stránka

Úvodní stránka vypíše odkazy na ukázky. Šablonu stránky vkládá `layout_body.html` direktivou `INCLUDE`,
proto v ní platí proměnná `ukazky` nastavená v layoutu i texty vzhledu (`rb.site_brand`, `rb.menu_page`):

<!-- pwe-web: ukazky.web | soubor Pages/default/main.html -->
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

<!-- pwe-web: ukazky.web | uprava Pages/default/rb.tmpl -->
```diff

-[% SET rb.home_title = "Můj web" %]
-[% SET rb.home_intro = "Nový web vytvořený nad enginem PWE. Obsah této stránky je v Pages/default/main.html, vzhled v Sites/Default/layout_*.html, texty v rb.tmpl." %]
+[% SET rb.home_title = "Ukázky PWE" %]
+[% SET rb.home_intro = "Web sestavený z příkladů v dokumentaci PWE. Každá stránka předvádí jedno téma; její úplný zdrojový kód je v kapitole dokumentace téhož jména." %]

 [% SET rb.msg.error_language = "Neznámý jazyk." %]
```

<!-- pwe-web: ukazky.web | uprava Pages/default/rb_EN.tmpl -->
```diff

-[% SET rb.home_title = "Můj web" %]
-[% SET rb.home_intro = "A new web built on the PWE engine. Edit Pages/default/main.html for content, Sites/Default/layout_*.html for the look and rb.tmpl for texts." %]
+[% SET rb.home_title = "Ukázky PWE" %]
+[% SET rb.home_intro = "A web built from the examples in the PWE documentation. Each page shows one topic; its complete source code is in the documentation chapter of the same name." %]

 [% SET rb.msg.error_language = "Unknown language." %]
```

## Ověření

Jazyk přepíná akce `setlanguage` úvodní stránky (odkazy `CZE` a `EN` v menu); zvolený jazyk si engine
pamatuje v session návštěvníka.

<!-- pwe-web: ukazky.web | overeni -->
| Request | Stav | Odpověď obsahuje | Odpověď neobsahuje |
| --- | --- | --- | --- |
| `page=default&func=default` | 200 | `<html lang="cs"` `<title>Ukázky PWE</title>` `href="pwe.fcgi?page=akce">Stránka a akce</a>` `href="pwe.fcgi?page=prihlaseni">Hesla a limit pokusů</a>` | `Page and actions` |
| `page=default&func=setlanguage&lang=EN` | 200 | `<html lang="en"` `Page and actions` `Passwords and attempt limits` | `Stránka a akce` |
| `page=default&func=default` | 200 | `<html lang="en"` `Examples` | |
| `page=default&func=setlanguage&lang=XX` | 200 | `Unknown language.` | |
| `page=default&func=setlanguage&lang=CZE` | 200 | `<html lang="cs"` `Ukázky` | |
| `page=neexistuje&func=default` | 404 | | `Stránka a akce</a>` |

---

Další: [01 — Stránka a akce](01-stranka-a-akce.md)
