# 13 — Cookbook

Hotové recepty na časté úkoly. Všechny vycházejí z ověřeného tutoriálového webu
([12](12-tutorial-ukolnicek.md)) nebo z ukázkových stránek enginu (`PWE/Pages/formExamples`,
`ajaxExamples`). Proměnné `$USER`, `$WEB`, `$ENTITIES`, `$DBI`, `$CONF`, `$LOG` jsou globály
stránky ([04](04-stranky.md)).

## 1. Formulář s validací a flash zprávou

```perl
# new()
$self->{'func'}->{'default'} = [];
$self->{'func'}->{'form'}    = [];
$self->{'method'}->{'form'}  = ['POST'];                       # zápis jen metodou POST (GET → 405)
$self->{'defined'}->{'form'} = {parameters => ['email', 'fullname']};
$self->{'rules'}->{'form'}->{'email'} = [['is_email', 'error_email', 'parameter']];
$self->{'error'}->{'form'}   = "error";

sub form {
    my $self = shift;
    my $email    = $USER->getParam("email", 0, "");
    my $fullname = $USER->getParam("fullname", 0, "");
    ...                                                        # uložení přes službu
    $WEB->setMessenger("Pages/X/msg.html", msg_allright => ['ok_form'], fullname => $fullname);
    return $self->default();                                   # default() řeší i ajax_request (viz tutoriál)
}

sub error {
    my ($self, $error) = @_;
    $WEB->setMessenger("Pages/X/msg.html", msg_error => $error);
    return 400 if ($USER->getParam("ajax_request", 0, undef));
    $self->default();
}
```

`rb.tmpl`: `rb.msg.error_exist__email`, `rb.msg.error_exist__fullname`, `rb.msg.error_email`,
`rb.msg.ok_form`. Formulář má skrytá pole `page`/`func`, token proti CSRF a pro AJAX
`<script>$(function(){ AjaxFormAppender($("#idformulare")); });</script>`:

```html
<form id="idformulare" action="[% script_name %]" method="POST">
  <input type="hidden" name="page" value="X" />
  <input type="hidden" name="func" value="form" />
  [% INCLUDE templates/csrf.html %]
  <input type="email" name="email" value="[% parameters.email | html %]" class="form-control" />
  …
</form>
```

Token kontroluje engine (`http.csrf_check => 1`, recept [19](#19-csrf-token-pro-změnové-akce));
`fullname` v textu zprávy tiskni přes `| html`.

## 2. Upload souboru

```perl
sub form {
    my $self = shift;
    my $home  = $CONF->getValue("pwe", "home");
    my $updir = $CONF->getValue("pwe", "upload_dir", "uploadfile/");

    # (parametr, kořen, podadresář, přepsat existující, omezení): povolené přípony, velikost, počet a náhodné jméno
    my ($err, @files) = $USER->saveUploadFile('photo', $home, $updir, 0,
        {ext => ['jpg', 'jpeg', 'png', 'webp'], max_size => 5 * 1048576, max_files => 1, rename => 'random'});
    if ($err) {
        # error_parameter_is_empty | error_file_type | error_file_size | error_file_count | error_file_is_exist | error_file_write
        $WEB->setMessenger("Pages/X/msg.html", msg_error => [$err]);
    } else {
        $WEB->setMessenger("Pages/X/msg.html", msg_allright => ['ok_upload'], files => \@files);
    }
    $self->default();
}
```

Formulář musí mít `enctype="multipart/form-data"` (AJAX formulář to zvládne, ukazuje procenta).

Co je potřeba nastavit a hlídat:

- **Zapnout nahrávání**: vygenerovaný web ho má vypnuté. V `conf/web.conf` nastav
  `cgi_disableupload => 0` a `cgi_maxfilesize` na největší tělo requestu, které web potřebuje
  (překročení → 413 přes `errorPage/cgi_error`); stejný limit dej webserveru (`client_max_body_size`,
  ve vývojovém stacku proměnná `PWE_MAX_BODY`).
- **Omezit typ, velikost a počet** pátým argumentem `saveUploadFile` — vždy. Jméno od klienta engine
  očistí (jen název souboru bez cesty, diakritika na ASCII, jiné znaky než `A-Za-z0-9._-` na `_`,
  nejvýš 200 znaků) a odmítne soubor začínající tečkou a soubor, který má **kdekoli ve jménu**
  spustitelnou příponu (`foto.php.jpg`): `php`, `phtml`, `pl`, `pm`, `cgi`, `py`, `rb`, `sh`, `jsp`,
  `asp`, `tmpl`, `htaccess` a další, plus přípony z `pwe.upload_deny_ext` (generátor: `html`, `htm`,
  `xhtml`, `svg`, `xml`, `js`, `mjs`). Které typy web přijímá, musí říct stránka (`ext` — přípona
  výslovně povolená v `ext` má přednost před seznamem zakázaných; soubor bez přípony nebo s jinou se
  odmítne). `max_size` je limit jednoho souboru v bajtech, `max_files` počet souborů v parametru.
  `rename => 'random'` dá souboru nepředvídatelné jméno (32 hex znaků + přípona) a zabrání přepsání
  cizího souboru; `rename => sub { my ($jmeno, $pripona, $poradi) = @_; … }` jméno určí sám. Všechny
  soubory se zkontrolují dřív, než se první zapíše — při chybě se neuloží žádný.
- **Chybové klíče** (`$err`): `error_parameter_is_empty`, `error_file_type`, `error_file_size`,
  `error_file_count`, `error_file_is_exist`, `error_file_write` — texty patří do `rb.msg.*` stránky.
- **Akce s uploadem nepatří anonymnímu návštěvníkovi** bez dalšího omezení: dej jí skupinu
  (`$self->{'func'}->{'form'} = ['admin']`) nebo aspoň přísné limity.
- **Servírování**: nahrané soubory jsou na `uploadfile/<soubor>`. Ve vývojovém stacku je vydává nginx
  a posílá jako obsah jen obrázky a PDF, vše ostatní jako přílohu ke stažení (`nosniff`); totéž nastav
  ve vlastním webserveru ([17 — Nasazení](17-nasazeni.md#nginx-docker-composedocker-compose_nginxconf)). Má-li soubory vydávat engine
  (`systemPage`), přidej `uploadfile/` do `pwe.assets_dir`; výpis adresáře (`pwe.assets_browse_dir`)
  je veřejný pro každého — zapínej ho jen vědomě.

Obrázky lze zmenšit přes `Libs::Pics` (ImageMagick) —
[14 — API reference](14-api-reference.md#libspics--obrázky-imagemagick).

## 3. Stránkovaná tabulka z databáze

Viz [09 — Stránkované tabulky](09-databaze-a-entity.md#stránkované-tabulky-servicesdbtable)
a kompletní `Pages/ukoly` v tutoriálu (`genTable` + `table.html` + AJAX překreslení). Služba si nic
neukládá, takže:

- stranu, řazení a počet řádků nese adresa (`tableid`, `gopage`, `ordercolumn`, `orderby`, `maxrow`,
  `nlimit`); `tableid` je název tabulky — pravidlo `qr/\Atasks-list\z/`, ne číslo;
- filtr (hledání, kategorie) čti z requestu při každém volání a předej ho ve volbě `appendurl`
  (`appendurl => "stav=$stav"`), jinak se po kliknutí na další stranu ztratí;
- uveď `page` a `func` výslovně, když tabulku vykresluje i jiná akce než ta, na kterou mají vést
  odkazy (odpověď na POST formulář);
- vlastní odkaz sestav z `table.pagestate` / `table.orderstate`:
  `[% table.script %]&[% table.pagestate %]&gopage=2`.

## 4. Překreslení jednoho řádku / části stránky (AJAX)

```perl
# new(): akce meni data, proto jen POST
$self->{'func'}->{'toggle'}   = ['admin'];
$self->{'method'}->{'toggle'} = ['POST'];

sub toggle {
    my $self = shift;
    my $id = $USER->getParam('id', 0, 0);
    my $ok = $TASKS->setDone($id, $USER->getParam('done', 0, 'f'));
    $WEB->setMessenger("Pages/X/msg.html", $ok ? (msg_allright => ['ok_status'], disable_scrolltomessenger => 1) : (msg_error => ['error_status']));
    $WEB->printHttpHeader('type' => 'ajax');
    $WEB->printAjaxLayout(
        ajax_id   => ["row-$id"],                                  # <tr id="row-5"> / <td id="row-5">
        ajax_tmpl => ["Pages/X/row.html"],
        ajax_data => {task => $TASKS->getTask($id)},
    );
    return;
}
```

Tlačítko v šabloně je malý formulář odesílaný AJAXem (ne odkaz — odkaz posílá GET):

```html
<form id="toggle-[% t.id | html %]" action="[% script_name %]" method="POST" class="d-inline">
  <input type="hidden" name="page" value="X" /><input type="hidden" name="func" value="toggle" />
  <input type="hidden" name="id" value="[% t.id | html %]" /><input type="hidden" name="done" value="t" />
  [% INCLUDE templates/csrf.html %]
  <input type="submit" class="btn btn-sm btn-outline-success" name="save" value="[% rb.btn_done | html %]" />
</form>
<script>$(function(){ AjaxFormAppender($("#toggle-[% t.id | js %]")); });</script>
```

Čtení (detail, řazení, stránkování) může zůstat odkazem přes `templates/href.tmpl` s `ajaxjson=1`
([10 — AJAX](10-ajax.md#odkazy)). Více elementů najednou: `ajax_id => ['a', 'b'], ajax_html => [$html_a, $html_b]`.

## 5. Přesměrování po akci

```perl
$WEB->setMessenger("Pages/X/msg.html", msg_allright => ['ok_created']);
return $WEB->redirect($WEB->url(page => 'X', func => 'default'));
```

Jedno volání pro klasický i AJAX request: po POST pošle `303` + `Location` (po GET `302`), při
`ajax_request` hlavičku `AjaxRedirect` a klient provede `window.location`. Messenger se zobrazí na
cílové stránce. Cíl musí být místní — přesměrování na adresu z requestu je recept
[25](#25-bezpečné-přesměrování-s-návratovou-adresou).

## 6. Přepnutí jazyka

Vygenerovaná úvodní stránka to má hotové:

```perl
$self->{'func'}->{'setlanguage'} = [];
$self->{'rules'}->{'setlanguage'}->{'lang'} = [['is_language', 'error_language', 'parameter']];
$self->{'error'}->{'setlanguage'} = "error";

sub setlanguage {
    my $self = shift;
    my $default = $CONF->getValue("http", "languages", ["CZE"])->[0];
    $USER->setLanguage($USER->getParam("lang", 0, $default));    # UserAccount: do session i do Libs::User
    $self->default();
}
```

Odkazy: `?page=default&func=setlanguage&lang=EN`; texty v `rb_EN.tmpl` každého modulu.

## 7. Chráněná akce a podmíněné tlačítko

```perl
$self->{'func'}->{'remove'}   = ['admin'];                  # 401 pro nepřihlášené, 403 pro přihlášené bez skupiny
$self->{'method'}->{'remove'} = ['POST'];                   # mazání jen metodou POST
```

```html
[% IF group.admin %]
<form action="[% script_name %]" method="POST" class="d-inline" onsubmit="return confirm('[% rb.confirm_remove | js %]');">
  <input type="hidden" name="page" value="X" /><input type="hidden" name="func" value="remove" />
  <input type="hidden" name="id" value="[% t.id | html %]" />
  [% INCLUDE templates/csrf.html %]
  <button type="submit" class="btn btn-sm btn-outline-danger">[% rb.btn_remove | html %]</button>
</form>
[% END %]
```

Akci, která mění nebo maže data, nikdy nespouštěj odkazem (`<a href="…&func=remove&id=…">`): odkaz
posílá GET, spustí ho i cizí stránka nebo přednačítání prohlížeče a token by skončil v adrese.

Jak se uživatel do skupiny `admin` dostane: [11 — Uživatelé a práva](11-uzivatele-a-prava.md).

## 8. Odeslání e-mailu

```perl
# conf/web.conf: pwe.smtp_servers => ["smtp_primary"], sekce smtp_primary => { host => "smtp.example.cz", port => 25, ... }
# core_services => [..., "Email"], core_entities => [..., "MailQueue"], tabulka mailqueue v dbversion (SQL v POD PWE/Entities/MailQueue/MailQueue.pm)

sub Service_Email { my ($self, $input) = @_; $EMAIL = $input; }

$EMAIL->addEmailToQueue(
    from    => $CONF->getValue('web', 'email_admin', 'root@localhost'),
    to      => $email,
    subject => 'Nový úkol',
    text    => "Content-Type: text/html; charset=UTF-8\n\n" . $WEB->genTmpl("Pages/X/email.html", task => $task),
);
```

E-mail se **zařadí do fronty**; odešle ho `$EMAIL->sendAllEmail()` — volej z cron akce (recept 9).
Přímé odeslání bez fronty umí `Libs::Send` (vytvoření objektu `new Libs::Send($CONF->getValue('smtp_primary'))`,
`setFrom/setTo/setSubjectUTF8/setBodyHtmlUTF8/send`), ale ve webu se preferuje služba `Email`.

## 9. Volání stránky z příkazové řádky (cron)

Engine spuštěný bez FastCGI socketu obslouží jeden request z prostředí a skončí:

```bash
# v kontejneru webu (např. docker exec do pwe-fcgi-1, nebo CMD cron kontejneru se stejným image)
cd /PWE/webapps/<web> && . vars && QUERY_STRING='page=cron&func=minute' perl /PWE/PWE/pwe.fcgi
# z hostitele ve vývoji
make cgi WEB=<web> Q='page=cron&func=minute'
```

Stránka `cron` s akcemi (`minute`, `hour`, `day`) volá služby (`$EMAIL->sendAllEmail()`); výstup
tiskni `type => 'plain'`. Je-li dostupná i přes web, chraň ji tajným klíčem z konfigurace porovnaným
**v konstantním čase** — `secure_compare` vrací 1, nebo `undef`, a prázdný klíč nesouhlasí nikdy:

```perl
# new()
$self->{'func'}->{'minute'} = [];
$self->{'csrf'}->{'minute'} = 0;      # volá cron (curl -X POST), token session nemá

sub minute {
    my $self = shift;
    # conf/web.conf: web => { cron_key => '' }, hodnota jen z prostředí: PWE_CONF_web_cron_key
    return 401 unless ($VALIDATE->secure_compare($USER->getParam('key', 0, ''), $CONF->getValue('web', 'cron_key', '')));
    my $sent = $EMAIL->sendAllEmail(limit => 50);
    $WEB->printHttpHeader('type' => 'plain', 'cookie' => 0);
    print "sent: $sent\n";
    return;
}
```

Klíč v adrese končí v logu webserveru — pro cron přes HTTP ho posílej v těle POST requestu
(`curl -d 'page=cron&func=minute&key=…'`), nebo cron spouštěj z příkazové řádky jako výše. Request
spuštěný bez webserveru má `REMOTE_ADDR` 127.0.0.1 a metodu z proměnné `REQUEST_METHOD` (soubor `vars`
nastavuje `GET`) — akci volanou z příkazové řádky proto neomezuj atributem `method` na POST. Pro URL
v generovaných textech bez HTTP requestu slouží `$WEB->absUrl(…)` nad `http.base_url` a `http.base_scheme`.

Callbacky externích systémů (platební brána, webhook) smějí mít cíl v URL (`?page=objednavka&func=navrat`)
i při POST s cizím tělem — engine vezme `page`/`func` z query stringu, když v těle nejsou ([04](04-stranky.md#post-formuláře)).

## 10. Vlastní chybové stránky

Chybu z vlastní stránky vyvoláš návratem stavového kódu — libovolného `4xx`/`5xx`:

```perl
return 404 unless ($task);                         # nenalezeno
return 403 unless ($task->{'owner'} == $uid);      # přihlášený, ale cizí záznam
return 429 if ($self->tooManyRequests());          # příliš mnoho pokusů
return 503 if ($self->maintenance());              # odstávka
```

Stránka enginu `errorPage` pro kódy 400, 401, 403, 404, 405, 429, 500 a 503 vypíše text
`rb.msg.error_<kód>` s nadpisem `rb.e<kód>.messanger_error_title`, pro ostatní kódy obecný
`rb.msg.error_status`. Tři způsoby přizpůsobení, od nejmenšího:

1. **Vlastní text pro jeden případ**: nastav messenger před návratem kódu — chybová stránka zobrazí
   ten:

   ```perl
   $WEB->setMessenger("Pages/X/msg.html", msg_error => ['error_too_many_attempts']);
   return 429;
   ```

2. **Vzhled webu**: v `web.conf` `http.layout_error_header => "Sites/Default/layout_header.html"`,
   `http.layout_error_body => "Sites/Default/layout_body.html"` — chyba se vykreslí v designu webu
   (layout musí snést chybějící `html_main`); šablonu zprávy mění `http.layout_error_msg`.
3. **Vlastní stránka**: web vytvoří `Pages/errorPage/errorPage.pm` (přebije modul enginu) —
   nejjednodušší je zkopírovat `PWE/Pages/errorPage/` do webu a upravit šablony a `rb*.tmpl`.
   Kopie musí mít metody `e400`, `e401`, `e404`, `e500`, `cgi_error` (s `$self->{'internal'}->{'cgi_error'} = 1`)
   a `status($kod | {status => …, msg => …, headers => {…}})`; bez metody `status` engine vykreslí 403
   přes `e401` a ostatní kódy přes `e500`.

Odpověď s vlastní hlavičkou (`Retry-After` u 429 a 503) vytiskni v akci sama a vrať `undef`:

```perl
$WEB->printHttpHeader('type' => 'error', 'status' => 503, 'headers' => {'Retry-After' => 120});
$WEB->printHtmlHeader(title => 'Odstávka');
$WEB->printHtmlLayout(html_main => "Pages/X/odstavka.html");
return;
```

Chybové stránky mají `robots noindex`. Zpráva (messenger), která zůstala z dřívějšího requestu, se na
chybové stránce nezobrazí místo textu chyby — počká na další běžnou stránku.

## 11. Data uživatele mezi requesty bez databáze

```perl
my $basket = $USER->getOpts("eshop", "basket", []);     # načtení (default [])
push(@{$basket}, {id => $pid, qty => 1});
$USER->setOpts($basket, "eshop", "basket");             # uloží se ve flush do opts souboru
$USER->delOpts("eshop", "basket");
```

S databází ukládej do session: `$USER->setValue('klic', $hodnota)` (služba účtu deleguje na
`Session`; klíč musí být sloupec tabulky `session`).

## 12. Čtení konfigurace a logování

```perl
my $per_page = $CONF->getValue("web", "tasks_per_page", 10);    # vlastní klíč v sekci web
$LOG->info("Imported $n rows");                                 # [I], loglevel >= 3
$LOG->error("Payment failed: $reason");                         # [E]
$LOG->debug(Dumper($data));                                     # [D], loglevel 4
$LOG->delay("import"); ...; $LOG->delay("import", "CSV import");   # [d] čas úseku (log.log_delay = 1)
```

## 13. Export do CSV / stažení souboru / JSON odpověď

```perl
$WEB->printHttpHeader('type' => 'csvdown', 'csv_filename' => 'ukoly.csv');
print join(";", 'id', 'title', 'done'), "\n";
my $SQL = $DBI->select("db1", "id, title, done FROM tasks ORDER BY id", []);
while (my @r = $SQL->fetchrow_array) { print join(";", map { s/"/""/g; qq("$_") } @r), "\n"; }
$SQL->finish;

open(my $fh, '<', $path) or return 404;                                     # chybový kód vracej PŘED prvním výstupem
binmode($fh);
$WEB->printHttpHeader('type' => 'file', 'filename' => 'export.zip');        # application/octet-stream, příloha
print while (<$fh>); close($fh);

$WEB->printHttpHeader('type' => 'json', 'cookie' => 0, 'cache' => 'no-store');   # application/json; JSON API bez cookie
print JSON::to_json({total => $stats->{'total'}});                         # JSON je ve všech image PWE (use JSON; ve službě)
```

Název souboru v `filename`/`csv_filename` smí obsahovat diakritiku (engine ho zapíše podle RFC 6266)
a smí pocházet z databáze — hodnotu hlavičky engine ořízne na prvním řídicím znaku. Všechno, co
může selhat (otevření souboru, dotaz), udělej před `printHttpHeader()`: chybový kód vrácený až po
odeslání hlaviček už chybovou stránku nepřipojí a klient dostane useknutou odpověď
([04](04-stranky.md#akce)).

## 14. Vlastní validátor s přístupem do DB

```perl
# Services/Tasks/Tasks.pm
sub is_task_id {
    my ($self, $id) = @_;
    return undef unless (defined($id) and $id =~ /^\d+$/);
    my $T = $ENTITIES->createEntityObject('Task', $id);
    return ($T->id ? $id : undef);
}
# stránka
$self->{'rules'}->{'toggle'}->{'id'} = [['Services::Tasks::is_task_id', 'error_task_id', 'parameter']];
```

## 15. Načti-nebo-založ záznam

```perl
my $S = $ENTITIES->createEntityObject('Setting', {where => "name = ?", conds => [$name]});
$S->name($name) unless ($S->id);           # neexistuje → nový řádek
$S->value($value);
$S->flush; $S->logit; $S->error ? $S->rollback : $S->commit;
```

## 16. Druhý vzhled pro administraci

```bash
make module TYPE=site WEB=<web> NAME=Admin ARGS='--parent Default --services Session,UserAccount'
```

Uprav `Sites/Admin/layout_body.html` (jiné menu) a ve stránkách administrace použij
`sub Site_Admin { $WEB = $_[1] }` místo `Site_Default`. Stránka může mít oba injektory a vybrat
vzhled podle skupiny.

## 17. URL slug a formátování ceny

```perl
my $slug = $WEB->convertToRewrite("Příliš žluťoučký kůň");      # prilis_zlutoucky_kun
```

```
[% INCLUDE templates/niceprice.tmpl price = item.price round = 2 currency = "Kč" %]
```

## 18. Jednorázová inicializace a cache ve službě

```perl
sub autostart {                                  # jednou při startu procesu
    my $self = shift;
    $self->{'countries'} = $self->loadCountries();   # číselník do paměti (přežívá requesty)
}
```

Pozor: cache je per proces (compose spouští 3 procesy) a neví o změnách v DB — vhodné jen pro
neměnná data, nebo s invalidací podle času.

## 19. CSRF token pro změnové akce

Token proti CSRF má engine: je odvozený ze session id, nikam se neukládá a kontroluje ho engine před
akcí. Web pro něj potřebuje tři věci:

```perl
# 1. conf/web.conf (generátor to zapisuje): http => { csrf_check => 1, ... }

# 2. stránka: akce měnící data jen metodou POST
$self->{'method'}->{'save'} = ['POST'];
```

```html
<!-- 3. šablona: pole s tokenem v každém formuláři s method="POST" -->
<form action="[% script_name %]" method="POST">
  <input type="hidden" name="page" value="X" /><input type="hidden" name="func" value="save" />
  [% INCLUDE templates/csrf.html %]
  …
</form>
```

AJAX: formuláře přes `AjaxFormAppender` a odkazy přes `templates/href.tmpl` posílají token samy
(hlavička `X-CSRF-Token`), pokud má layout v `<head>` řádek `[% INCLUDE templates/meta.html %]`
(vygenerovaný vzhled ho má) nebo je na stránce formulář s polem `csrf_token`. Vlastní `$.ajax`:

```js
$.ajax({ url: adresa, method: 'POST', data: data, headers: { 'X-CSRF-Token': pweCsrfToken() } });
```

Request bez platného tokenu končí kódem 403 s textem `rb.msg.error_csrf` (ve vlastních `rb*.tmpl`
ho lze přeložit jinak). Výjimky a doplňky:

```perl
$self->{'csrf'}->{'webhook'} = 0;     # volá cizí systém bez session: chraň podpisem nebo klíčem (recept 9)
$self->{'csrf'}->{'smazat'}  = 1;     # token povinný i při GET (když akce nejde omezit na POST)
```

Token v kódu: `$USER->csrfToken()`, ověření `$USER->checkCsrfToken($hodnota)`. S novým sid
(přihlášení `regenerate`, odhlášení `destroySession`) se token mění sám. Web založený starším
generátorem, který token držel ve vlastním sloupci session a kontroloval ho pravidlem v `rules`,
může tento kód odstranit — do té doby obě kontroly fungují vedle sebe (vlastní pole se jmenovalo
`csrf`, pole enginu je `csrf_token`).

## 20. Vlastní stránkování bez `DBTable`

```perl
my $per_page = 12;
my $strana   = int($USER->getParam("strana", 0, 1) || 1);
my $total    = $CATALOG->countProducts(category_slug => $slug, q => $q);
my $pages    = int(($total + $per_page - 1) / $per_page) || 1;
$strana = $pages if ($strana > $pages);
my $items = $CATALOG->getProducts(category_slug => $slug, q => $q, order => $razeni, limit => $per_page, offset => ($strana - 1) * $per_page);
$WEB->printHtmlLayout(html_main => "Pages/katalog/main.html", items => $items, strana => $strana, pages => $pages, query => {kategorie => $slug, q => $q, razeni => $razeni});
```

V šabloně generuj odkazy `?page=katalog&func=default&kategorie=[% query.kategorie | uri %]&q=[% query.q | uri %]&strana=[% n %]`
(filtr `| uri` v URL, `| html` v textu). `strana` validuj `is_integer`, řazení mapuj na pevné SQL fragmenty
([09](09-databaze-a-entity.md#vlastní-sql-stránkování-hledání-náhodné-pořadí)).

## 21. Upload obrázku s kontrolou obsahu

```perl
sub obrazek {
    my $self = shift;
    my ($err, @files) = $USER->saveUploadFile('image', $CONF->getHome(), 'uploadfile/products/', 1,
        {ext => ['jpg', 'jpeg', 'png', 'webp', 'gif'], max_size => 5 * 1048576, max_files => 1});
    return $self->fail('error_upload') if ($err or !@files);
    my $file = $CONF->getHome() . "uploadfile/products/$files[0]";
    my ($ext) = ($files[0] =~ /\.(jpe?g|png|webp|gif)$/i);
    my $ok = $ext && imageLooksValid($file);                 # magická hlavička + Image::Magick->Ping (je ve všech image PWE)
    unless ($ok) { unlink($file); return $self->fail('error_image_type'); }
    my $new = sprintf("%d-%d.%s", $id, time(), lc($ext));      # bezpečné jméno bez vstupu od uživatele
    rename($file, $CONF->getHome() . "uploadfile/products/$new");
    $CATALOG->setProductImage($id, $new);                     # do DB jen basename; starý soubor smaž
    ...
}
```

Formulář `enctype="multipart/form-data"` s `[% INCLUDE templates/csrf.html %]`; v šabloně obrázek `uploadfile/products/[% p.image | uri %]`,
jinak placeholder `static/images/no-image.svg`. Nginx v compose servíruje `uploadfile/` přímo — obrázky
jako obsah, ostatní typy jako přílohu.

## 22. E-mail v jazyce objednávky

Při generování z administrace nebo cronu nemá request jazyk zákazníka. Šablona e-mailu si texty načte sama
([06](06-sablony-a-i18n.md#šablona-v-jiném-jazyce-než-má-uživatel-e-maily)) a předmět se renderuje stejně:

```perl
my %vars = (order => $order, shop_name => $CONF->getValue("web", "shop_name", "Shop"), lang => $order->{'lang'});
my $subject = $WEB->genTmpl("Pages/objednavka/email_subject.html", %vars, kind => 'confirm');
$subject =~ s/\s+/ /g; $subject =~ s/^\s+|\s+$//g;
$EMAIL->addEmailToQueue(from => $from, to => $order->{'email'}, subject => $subject,
    text => "Content-Type: text/html; charset=UTF-8\n\n" . $WEB->genTmpl("Pages/objednavka/email_confirm.html", %vars));
```

Absolutní odkazy v e-mailu neskládejte z `HTTP_HOST` (hlavičku určuje klient a e-mail může vzniknout
i mimo request, např. v cronu) — čtěte veřejnou URL enginu z konfigurace webu (v e-shopu klíč
`web.shop_url`, např. `https://www.example.com/pwe.fcgi`, přepsatelný `PWE_CONF_web_shop_url`)
s fallbackem na `http.base_url` + `/pwe.fcgi`.

## 23. Externí HTTPS API a RSA podpis (platební brána)

Image enginu má `HTTP::Tiny` + `IO::Socket::SSL` (HTTPS), `JSON`, `Crypt::OpenSSL::RSA` a CLI `openssl`.
Vzor klienta brány (ČSOB eAPI) včetně podpisů, ověření odpovědi a vestavěného simulátoru (služba
`Services/Payment`) popisuje [22 — Platební brána ČSOB](22-platebni-brana-csob.md).

```perl
my $res = HTTP::Tiny->new(timeout => 30)->post("$api/payment/init", {content => to_json(\%req), headers => {'Content-Type' => 'application/json'}});
return $self->fail('error_gateway') unless ($res->{'success'});
my $data = from_json($res->{'content'});
```

Klíče a tajemství drž mimo git (`PWE_CONF_csob_*`), návratové parametry z prohlížeče nikdy nevěř bez ověření
podpisu a serverového dotazu na stav.

## 24. Společné přihlášení zákazníka i správce (jeden formulář, jedno odhlášení)

Vzor z e-shopu: správce (jméno a heslo z `web.admin_login`/`web.admin_password`) i zákazník
(e-mail + heslo z tabulky `customers`) se přihlašují **jedním formulářem** `?page=ucet&func=default`;
po přihlášení správce přibudou v menu položky administrace a jediné tlačítko „Odhlásit se“ odhlásí
obě role.

```perl
# Services/UserAccount/UserAccount.pm
sub login {                                          # vraci 'admin' | 'customer' | undef (lastError)
    my ($self, $login, $password) = @_;
    my $ip = $USER->getIP();
    if ($self->loginLocked($ip)) { $self->{'error'} = 'error_login_locked'; return undef; }   # (a) zamek IP
    if ($self->verifyAdmin($login, $password)) {     # (b) obe porovnani $VALIDATE->secure_compare, vzdy obe (konstantni cas)
        $self->setAdminSession();                    #     session.admin = 't', skupina 'admin', regenerate (novy token CSRF vznikne sam)
        $self->clearLoginFails($ip);
        return 'admin';
    }
    ...                                              # (c) zakaznik: Customer podle e-mailu, verifyPassword (PBKDF2)
    unless ($ok) { $self->loginFailed($ip); $self->{'error'} = 'error_login'; return undef; }   # (d)
    return 'customer';                               #     pocitadlo IP se u zakaznika NEnuluje
}
sub logout { ... $SESSION->destroySession(), skupiny -> guest ... }
```

Pravidla, která se osvědčila:

- parametr formuláře je `login` (`type="text"`, ne `type="email"` – správce zadává jméno), `rules`
  jen regulární výraz na tvar; hodnotu parametru `password` engine v logu nahrazuje `***` (maskují se
  parametry s `pass`, `pwd`, `heslo`, … v názvu — jinak pojmenované pole s heslem přidej do
  `log.mask_params`);
- `next` (`checkout|admin`) jen z whitelistu; po úspěchu redirect (PRG), po neúspěchu redirect zpět
  s messengerem – heslo se nikdy nevykresluje;
- chráněná stránka (`access => ['admin']`) má veřejnou jen akci `default`, která nepřihlášeného
  přesměruje na `?page=ucet&func=default&next=admin`; ostatní akce vrací engine 401 (přihlášenému
  zákazníkovi bez skupiny `admin` 403);
- zámek proti hádání hesla **v DB** (tabulka `login_fails` klíčovaná IP, UPDATE → INSERT → při
  duplicitě znovu UPDATE), ne v paměti procesu (FastCGI běží ve více procesech) a bez `sleep`
  (blokování procesu je levný DoS); záznam maže jen úspěšné přihlášení správce;
- po každém přihlášení `Services::Session::regenerate()`, při odhlášení `destroySession()` — token
  proti CSRF se mění se sid;
- akce `login` i `logout` mají `method => ['POST']`;
- v layoutu jeden dropdown: `[% IF account.id OR account.is_admin %]` – položky zákazníka podle
  `account.id`, sekce administrace podle `account.is_admin`, dole jediné „Odhlásit se“.

## 25. Bezpečné přesměrování s návratovou adresou

Formulář přihlášení nebo „zpět na seznam“ často nese adresu, kam se má uživatel vrátit. Hodnota
z requestu smí být jen **místní** adresa — jinak by odkaz na tvůj web přesměroval oběť na cizí stránku:

```perl
sub login {
    my $self = shift;
    ...
    # is_local_url vraci adresu, nebo undef (schema, //host, zpetne lomitko, ridici znak, prazdna, delsi nez 2048 znaku)
    my $back = $VALIDATE->is_local_url($USER->getParam('back', 0, '')) || $WEB->url(page => 'default');
    return $WEB->redirect($back);
}
```

`$WEB->redirect` cíl kontroluje i sám (`$WEB->isLocalUrl`): cizí adresu nahradí kořenem webu
a zaloguje chybu. Do formuláře adresu vlož skrytým polem (`<input type="hidden" name="back"
value="[% parameters.back | html %]" />`), nebo ji validuj deklarativně:

```perl
$self->{'rules'}->{'login'}->{'back'} = [['is_local_url', 'error_back', 'parameter']];
```

Přesměrování na pevně danou cizí adresu (platební brána) se povoluje výslovně:
`$WEB->redirect($adresa_brany, external => 1)`.

## 26. Odhlášení

```perl
# new()
$self->{'func'}->{'logout'}   = [];
$self->{'method'}->{'logout'} = ['POST'];          # odhlaseni odkazem by slo vyvolat z cizi stranky

sub logout {
    my $self = shift;
    $USER->logout();                               # sluzba uctu: $SESSION->destroySession() + skupiny (viz 11)
    $WEB->setMessenger("Pages/ucet/msg.html", msg_allright => ['ok_logout']);   # patri uz nove session
    return $WEB->redirect($WEB->url(page => 'default'));
}
```

`destroySession()` smaže stav session (web s databází řádek tabulky `session`, web bez databáze soubor
opts), vydá nové sid a tím i nový token proti CSRF; novou cookie pošle nejbližší `printHttpHeader`
([11 — Uživatelé a práva](11-uzivatele-a-prava.md#session-cookie)). Tlačítko je formulář s POST
a `[% INCLUDE templates/csrf.html %]`.

## 27. SEO: titulek, popis, kanonická adresa, Open Graph

```perl
sub detail {
    my $self = shift;
    my $clanek = $CLANKY->get($USER->getParam('id', 0, 0)) or return 404;

    $WEB->setMeta(
        title       => $clanek->{'title'},
        description => $clanek->{'perex'},
        canonical   => $WEB->absUrl(page => 'clanky', func => 'detail', id => $clanek->{'id'}),
        og          => {type => 'article', image => $WEB->absUrl('/static/images/clanek.png')},
    );
    $WEB->setIDP("clanky");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader(title => $clanek->{'title'});
    $WEB->printHtmlLayout(html_main => "Pages/clanky/detail.html", clanek => $clanek);
    return;
}
```

Layout je vypíše řádkem `[% INCLUDE templates/meta.html %]` v `<head>` (vygenerovaný vzhled ho má);
hodnoty se escapují v šabloně, do `setMeta` patří čistý text. Stránku mimo vyhledávače označ
`$WEB->setMeta(robots => 'noindex')`. Absolutní adresy bere `absUrl` z `http.base_url` (se schématem
je závazná — doporučeno pro kanonické adresy) a jazyk dokumentu z proměnné `lang_code`
([06 — Šablony](06-sablony-a-i18n.md#metadata-stránky-templatesmetahtml)).
