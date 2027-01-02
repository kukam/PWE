# 13 — Cookbook

Hotové recepty na časté úkoly. Všechny vycházejí z ověřeného tutoriálového webu
([12](12-tutorial-ukolnicek.md)) nebo z ukázkových stránek enginu (`Pages/formExamples`,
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
`rb.msg.ok_form`. Formulář má skrytá pole `page`/`func`, token proti CSRF a pro AJAX atribut
`data-pwe-ajaxform`:

```html
<form id="idformulare" action="[% script_name %]" method="POST" data-pwe-ajaxform>
  <input type="hidden" name="page" value="X" />
  <input type="hidden" name="func" value="form" />
  [% INCLUDE templates/csrf.html %]
  [% INCLUDE templates/form_field.html field={ name='email' type='email' label=rb.X.email required=1 } %]
  [% INCLUDE templates/form_field.html field={ name='fullname' label=rb.X.fullname required=1 maxlength=128 } %]
  <button type="submit" class="btn btn-primary">[% rb.X.send | html %]</button>
</form>
```

Token kontroluje engine (`http.csrf_check => 1`, recept [19](#19-csrf-token-pro-změnové-akce));
`fullname` v textu zprávy tiskni přes `| html`. `templates/form_field.html` vrátí do pole odeslanou
hodnotu a pod pole s chybou vypíše její text (`rb.msg.error_email`) —
[06](06-sablony-a-i18n.md#pole-formuláře-templatesform_fieldhtml).

Bez vlastní šablony `msg.html` přidá zprávu `$WEB->addMessage` (hodnoty z `vars` převádí pro HTML sama;
text `rb.msg.ok_form = "Děkujeme, %{fullname}."`):

```perl
$WEB->addMessage(level => 'success', key => 'ok_form', vars => {fullname => $fullname});
$WEB->redirect($WEB->url(page => 'X', func => 'default'));    # zpráva přesměrování přežije
return;
```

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

- **Zapnout nahrávání**: web z kostry ho má vypnuté. V `conf/web.conf` nastav
  `cgi_disableupload => 0` a `cgi_maxfilesize` na největší tělo requestu, které web potřebuje
  (překročení → 413 přes `errorPage/cgi_error`); stejný limit dej webserveru (`client_max_body_size`,
  ve vývojovém stacku proměnná `PWE_MAX_BODY`).
- **Omezit typ, velikost a počet** pátým argumentem `saveUploadFile` — vždy. Jméno od klienta engine
  očistí (jen název souboru bez cesty, diakritika na ASCII, jiné znaky než `A-Za-z0-9._-` na `_`,
  nejvýš 200 znaků) a odmítne soubor začínající tečkou a soubor, který má **kdekoli ve jménu**
  spustitelnou příponu (`foto.php.jpg`): `php`, `phtml`, `pl`, `pm`, `cgi`, `py`, `rb`, `sh`, `jsp`,
  `asp`, `tmpl`, `htaccess` a další, plus přípony z `pwe.upload_deny_ext` (kostra: `html`, `htm`,
  `xhtml`, `svg`, `xml`, `js`, `mjs`). Které typy web přijímá, musí říct stránka (`ext` — přípona
  výslovně povolená v `ext` má přednost před seznamem zakázaných; soubor bez přípony nebo s jinou se
  odmítne). `max_size` je limit jednoho souboru v bajtech, `max_files` počet souborů v parametru.
  `rename => 'random'` dá souboru nepředvídatelné jméno (32 hex znaků + přípona) a zabrání přepsání
  cizího souboru; `rename => sub { my ($jmeno, $pripona, $poradi) = @_; … }` jméno určí sám. Všechny
  soubory se zkontrolují dřív, než se první zapíše — při chybě se neuloží žádný.
- **Chybové klíče** (`$err`): `error_parameter_is_empty`, `error_file_type`, `error_file_size`,
  `error_file_count`, `error_file_is_exist`, `error_file_write` — texty patří do `rb.msg.*` stránky.
- **Nepovinný soubor**: `error_parameter_is_empty` znamená jen „soubor nepřišel“. U pole, které
  vyplněné být nemusí, ji neber jako chybu a pokračuj bez souboru:

  ```perl
  my ($err, @files) = $USER->saveUploadFile('photo', $home, $updir . "naradi/", 0,
      {ext => ['jpg', 'jpeg', 'png', 'webp'], max_size => 5 * 1048576, max_files => 1, rename => 'random'});
  return $self->error([$err]) if ($err and $err ne 'error_parameter_is_empty');
  my $photo = $files[0];                  # undef = formulář přišel bez souboru
  ```

- **Cílový adresář** (`$home` + třetí argument, tedy i podadresář `uploadfile/naradi/`) založí
  `saveUploadFile` sama včetně nadřazených adresářů — `mkdir` do kódu nepatří.
- **Log**: formulář odeslaný bez souboru je záznam `[I]`; chybu, kterou způsobil návštěvník (nepovolený
  typ, velký soubor, příliš mnoho souborů, existující název), zapíše engine úrovní z
  `log.validation_level` (výchozí `[W]`) stejně jako chybu validace. `[E]` je jen chyba aplikace —
  soubor nebo adresář nejde zapsat, vlastní funkce `rename` vrátila nepovolený název.
- **Pole ve formuláři** piš ručně (`<input type="file" class="form-control" name="photo"
  accept="image/jpeg,image/png,image/webp">`): šablona `templates/form_field.html` zvláštní podobu pro
  soubor nemá — `type='file'` vykreslí obyčejný `<input>` bez atributů `accept` a `multiple`.
- **Akce s uploadem nepatří anonymnímu návštěvníkovi** bez dalšího omezení: dej jí skupinu
  (`$self->{'func'}->{'form'} = ['admin']`) nebo aspoň přísné limity.
- **Servírování**: nahrané soubory jsou na `uploadfile/<soubor>`. Ve vývojovém stacku je vydává nginx
  a posílá jako obsah jen obrázky a PDF, vše ostatní jako přílohu ke stažení (`nosniff`); totéž nastav
  ve vlastním webserveru ([17 — Nasazení](17-nasazeni.md#nginx)). Má-li soubory vydávat engine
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
<form id="toggle-[% t.id | html %]" action="[% script_name %]" method="POST" class="d-inline" data-pwe-ajaxform>
  <input type="hidden" name="page" value="X" /><input type="hidden" name="func" value="toggle" />
  <input type="hidden" name="id" value="[% t.id | html %]" /><input type="hidden" name="done" value="t" />
  [% INCLUDE templates/csrf.html %]
  <input type="submit" class="btn btn-sm btn-outline-success" name="save" value="[% rb.btn_done | html %]" />
</form>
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

Úvodní stránka z kostry to má hotové:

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
S `http.detect_language => 1` dostane návštěvník, který si ještě nevybral, jazyk podle prohlížeče
([06](06-sablony-a-i18n.md#jazyk-podle-prohlížeče)).

## 7. Chráněná akce a podmíněné tlačítko

```perl
$self->{'func'}->{'remove'}   = ['admin'];                  # 401 pro nepřihlášené, 403 pro přihlášené bez skupiny
$self->{'method'}->{'remove'} = ['POST'];                   # mazání jen metodou POST
```

```html
[% IF group.admin %]
<form action="[% script_name %]" method="POST" class="d-inline" data-pwe-confirm="[% rb.confirm_remove | html %]">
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
# conf/web.conf: pwe.core_services => [..., "Email"], pwe.smtp_servers => ["smtp_primary"],
# sekce smtp_primary => { host => "smtp.example.cz", port => 25, ... } a sekce email (úložiště fronty).
# Web s databází a email.storage => "db" navíc: core_entities => [..., "MailQueue"] a tabulka mailqueue
# v dbversion (SQL v POD Entities/MailQueue/MailQueue.pm). Web bez databáze nepotřebuje nic dalšího.

sub Service_Email { my ($self, $input) = @_; $EMAIL = $input; }

my $ok = $EMAIL->sendTemplate(
    to       => $email,                                  # ověřeno pravidlem is_email
    template => "Pages/ukoly/email.html",
    subject  => 'ukoly.email_subject',                   # rb.ukoly.email_subject v Pages/ukoly/rb*.tmpl
    vars     => { task => $task },
);
```

```
[%# Pages/ukoly/email.html %]
[% PROCESS templates/resource_bundle.tmpl %]
<p>[% rb.ukoly.email_new | html %]: <b>[% task.title | html %]</b></p>
```

E-mail se **zařadí do fronty**; odešle ho `$EMAIL->sendAllEmail()` — volej z cron akce (recept 9).
`sendTemplate` vrací 1, nebo `undef` (důvod je v logu); výjimkou neskončí. Odesílatel je `email.from`
z konfigurace (jinak `web.email_from`, `web.company_email`, `web.email_admin`), textovou část pro klienty
bez HTML služba odvodí z HTML, nebo ji vezme ze souboru `Pages/ukoly/email.txt.tmpl`, když existuje.
Hodnoty v šabloně escapuj jako na stránce (`| html`).

Zprávu sestavenou v kódu zařadí `$EMAIL->addEmailToQueue(from => …, to => …, subject => …, text => …)`;
`text` pak musí začínat hlavičkou `Content-Type` a prázdným řádkem. Přímé odeslání bez fronty umí
`Libs::Send`, ve webu se ale používá služba `Email`.

## 9. Volání stránky z příkazové řádky (cron)

Úlohu cronu napiš jako akci stránky s atributem `cli` — engine ji zavolá jen z příkazové řádky, přes
webserver odpoví 404 ([04](04-stranky.md#cli--akce-jen-pro-příkazovou-řádku)):

```perl
# Pages/cron/cron.pm, new()
$self->{'func'}->{'minute'} = [];
$self->{'cli'}->{'minute'}  = 1;          # jen z příkazové řádky
$self->{'rules'}->{'minute'}->{'limit'} = [ ['is_regx', 'error_limit', 'parameter', qr/\A[0-9]{1,4}\z/] ];   # nepovinný

sub minute {
    my $self = shift;
    my $sent = $EMAIL->sendAllEmail(limit => $USER->getParam('limit', 0, 50));
    $WEB->printHttpHeader('type' => 'plain', 'cookie' => 0);
    print "sent: $sent\n";
    return;
}
```

```bash
# v kontejneru webu (image webu má PWE_CONF_pwe_home zapečené)
perl /PWE/pwe.fcgi --cli page=cron func=minute limit=50
# crontab hostitele: každou minutu v běžícím kontejneru
* * * * * docker exec mujweb-fcgi-1 perl /PWE/pwe.fcgi --cli page=cron func=minute >> /var/log/pwe-cron.log 2>&1
# z hostitele ve vývoji
make cli Q='page=cron&func=minute&limit=50'
```

Na standardní výstup jde jen tělo odpovědi (`sent: 3`), hlavičky ne. Návratový kód `0` = v pořádku,
`4` = odpověď 4xx (překlep v názvu akce, neplatný parametr), `5` = odpověď 5xx (akce spadla, web je
v údržbě) — `CronJob` v Kubernetes nebo `systemd` tak neúspěch poznají bez čtení výstupu. V Kubernetes
spouštěj úlohu jako `CronJob` se stejným image a stejnými proměnnými prostředí jako web
([17](17-nasazeni.md#úlohy-z-příkazové-řádky-cron)).

Co k receptu patří:

- **Kostra stránky.** Je to [stránka bez vzhledu](04-stranky.md#stránka-bez-vzhledu-api-cron-callbacky)
  se službou `Email`.
- **`make cli` a `make cgi`.** `make cli` spustí `pwe.fcgi --cli` v novém kontejneru: parametry z `Q` se
  oddělují znakem `&` a berou se doslova. `make cgi` vypíše celou odpověď včetně hlaviček HTTP a končí
  kódem 0 i pro odpověď 4xx a 5xx. V obou případech platí proměnné `PWE_CONF_*` ze souboru `conf/local.env` webu
  (SMTP účet, `PWE_CONF_http_base_url`) jako ve vývojovém stacku
  ([16](16-ladeni.md#jeden-request-bez-serveru)).
- **Atribut `error`.** Akce `cli` ho mít nemusí: s `pwe.strict_validation => 1` neplatný parametr akci
  nespustí, v logu je `[E]` a běh končí kódem 4. Engine na chybějící `error` u takové akce při startu
  neupozorňuje.
- **Session.** Běh s `--cli` session neukládá — řádek v tabulce `session` nevzniká a hodnoty zapsané
  do session platí jen do konce běhu. Co má úloha předat dalšímu běhu, patří do vlastní tabulky.

Akce `cli` limit `pwe.request_timeout` nemá; dlouhou úlohu omez atributem
`$self->{'timeout'}->{'minute'} = 50;`, ať se dva běhy téže minutové úlohy nepřekrývají, a souběh
více kontejnerů ohlídej zámkem (`$DBI->sessionLock`). Během údržby webu odpovídá 503 i request
z příkazové řádky — úlohy, které mají běžet i tehdy, pusť přes `127.0.0.1` v `pwe.maintenance_allow`.

Starší weby chrání cron dostupný přes HTTP tajným klíčem z konfigurace. Kde cron z příkazové řádky
spustit nejde (hosting jen s HTTP), porovnávej klíč **v konstantním čase** a posílej ho v těle POST
requestu (`curl -d 'page=cron&func=minute&key=…'`), ne v adrese, která končí v logu webserveru:

```perl
# new()
$self->{'func'}->{'minute'} = [];
$self->{'csrf'}->{'minute'} = 0;      # volá cron (curl -X POST), token session nemá

sub minute {
    my $self = shift;
    # conf/web.conf: web => { cron_key => '' }, hodnota jen z prostředí: PWE_CONF_web_cron_key
    return 401 unless ($VALIDATE->secure_compare($USER->getParam('key', 0, ''), $CONF->getValue('web', 'cron_key', '')));
    ...
}
```

`secure_compare` vrací 1, nebo `undef`, a prázdný klíč nesouhlasí nikdy. Pro URL v generovaných
textech bez HTTP requestu slouží `$WEB->absUrl(…)` nad `http.base_url` a `http.base_scheme`.

Callbacky externích systémů (platební brána, webhook) smějí mít cíl v URL (`?page=objednavka&func=navrat`)
i při POST s cizím tělem — engine vezme `page`/`func` z query stringu, když v těle nejsou ([04](04-stranky.md#post-formuláře)).

## 10. Vlastní chybové stránky

Chybu z vlastní stránky vyvoláš návratem stavového kódu — libovolného `4xx`/`5xx`:

```perl
return 404 unless ($task);                         # nenalezeno
return 403 unless ($task->{'owner'} == $uid);      # přihlášený, ale cizí záznam
return 429 if ($self->tooManyRequests());          # příliš mnoho pokusů
return 503 unless ($self->sluzbaBezi());           # část webu dočasně nedostupná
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
   nejjednodušší je zkopírovat `Pages/errorPage/` do webu a upravit šablony a `rb*.tmpl`.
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

Odstávku **celého webu** nepiš do stránek — zapíná ji soubor příznaku nebo
`pwe.maintenance => 1` a engine pak odpovídá 503 sám, bez session a databáze
([17](17-nasazeni.md#údržba-webu)).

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
my $beta     = $CONF->getBool("web", "beta", 0);                # 1/0; z prostředí i "true", "on", "yes"
my $admins   = $CONF->getList("web", "admins", []);             # pole; z prostředí "a@x.cz,b@x.cz"
my $api_key  = $CONF->requireValue("web", "api_key");           # bez hodnoty výjimka s názvem klíče
$LOG->info("Imported $n rows");                                 # [I], loglevel >= 3
$LOG->error("Payment failed: $reason");                         # [E]
$LOG->debug(Dumper($data));                                     # [D], loglevel 4
$LOG->delay("import"); ...; $LOG->delay("import", "CSV import");   # [d] čas úseku (log.log_delay = 1)
```

## 13. Export do CSV / stažení souboru / JSON odpověď

```perl
# soubor z disku: Content-Length, ETag, 304 na opakovany request, Range (pokracovani stahovani, video)
return $WEB->sendFile("uploadfile/faktury/$id.pdf", name => "faktura-$cislo.pdf", inline => 1);

# data slozena v pameti
my @radky = (join(";", 'id', 'title', 'done'));
my $SQL = $DBI->select("db1", "id, title, done FROM tasks ORDER BY id", []);
while (my @r = $SQL->fetchrow_array) { push(@radky, join(";", map { s/"/""/g; qq("$_") } @r)); }
$SQL->finish;
return $WEB->sendData(join("\n", @radky) . "\n", name => 'ukoly.csv');

# velky export po radcich, bez drzeni v pameti
$WEB->printHttpHeader('type' => 'csvdown', 'csv_filename' => 'ukoly.csv');
print join(";", 'id', 'title', 'done'), "\n";
...

return $WEB->printJson({total => 0 + $stats->{'total'}}, 'cookie' => 0);    # application/json; JSON API bez cookie (recept 29)
```

- `sendFile` vrací 404 ještě před prvním výstupem, když soubor chybí nebo leží mimo `pwe.sendfile_roots`
  (bez klíče jen `pwe.upload_dir`) — cesta složená z parametru requestu tak nevydá `conf/` ani zdrojový kód.
  Soubory, které nemá vidět každý, drž mimo `pwe.assets_dir` a posílej je akcí s kontrolou práv.
- `inline => 1` zobrazí v prohlížeči jen obrázky, PDF, text, zvuk a video; HTML a SVG jdou vždy jako
  příloha (nahraný soubor nesmí běžet jako stránka webu).
- Název souboru smí obsahovat diakritiku (engine ho zapíše podle RFC 6266) a smí pocházet z databáze —
  hodnotu hlavičky engine ořízne na prvním řídicím znaku.
- Za nginx může soubor vydat webserver: `pwe.accel_prefix => "/chranene/"`
  ([17 — Nasazení](17-nasazeni.md#soubory-přes-x-accel-redirect)).
- Tiskneš-li tělo sám (`csvdown`), udělej všechno, co může selhat, před `printHttpHeader()`: chybový kód
  vrácený až po odeslání hlaviček už chybovou stránku nepřipojí ([04](04-stranky.md#akce)).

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

Založ `Sites/Admin/Admin.pm` podle kostry [odvozeného vzhledu](07-vzhled-site.md#odvozený-vzhled-druhý-vzhled-s-rodičem),
uprav `Sites/Admin/layout_body.html` (jiné menu) a ve stránkách administrace použij
`sub Site_Admin { $WEB = $_[1] }` místo `Site_Default`. Stránka může mít oba injektory a vybrat
vzhled podle skupiny.

## 17. URL slug, cena, datum a množné číslo

```perl
my $slug = $WEB->convertToRewrite("Příliš žluťoučký kůň");      # prilis_zlutoucky_kun
```

```
[% item.price | money('CZK') %]                       1 234,50 Kč    (EN: CZK 1,234.50)
[% item.created | date('datetime') %]                 5. 3. 2026 07:08
[% pwe.plural(kosik.pocet, rb.kosik.polozky) | html %]    3 položky
```

Tvary množného čísla jsou pole v `rb.tmpl`: `[% SET rb.kosik.polozky = ["%d položka", "%d položky",
"%d položek"] %]`. Formát se řídí jazykem requestu; v Perlu `$WEB->formatMoney`, `formatDate`,
`plural` a `rb` ([06](06-sablony-a-i18n.md#čísla-měna-a-datum-podle-jazyka)).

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
# 1. conf/web.conf (kostra to má): http => { csrf_check => 1, ... }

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

AJAX: formuláře s atributem `data-pwe-ajaxform` a odkazy přes `templates/href.tmpl` posílají token samy
(hlavička `X-CSRF-Token`), pokud má layout v `<head>` řádek `[% INCLUDE templates/meta.html %]`
(vzhled z kostry ho má) nebo je na stránce formulář s polem `csrf_token`. Vlastní `$.ajax`:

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
kostrou, který token držel ve vlastním sloupci session a kontroloval ho pravidlem v `rules`,
může tento kód odstranit — do té doby obě kontroly fungují vedle sebe (vlastní pole se jmenovalo
`csrf`, pole enginu je `csrf_token`).

## 20. Vlastní stránkování bez `DBTable`

```perl
my $total = $CATALOG->countProducts(category_slug => $slug, q => $q);
my $pager = $WEB->paginate(total => $total, per_page => 12, page => $USER->getParam("p", 0, 1));
my $items = $CATALOG->getProducts(category_slug => $slug, q => $q, order => $razeni, limit => $pager->{'limit'}, offset => $pager->{'offset'});
$WEB->printHtmlLayout(html_main => "Pages/katalog/main.html", items => $items, pager => $pager, query => {page => 'katalog', kategorie => $slug, q => $q, razeni => $razeni});
```

```
<p>[% pager.first %]–[% pager.last %] / [% pager.total | number %]</p>
[% INCLUDE templates/pagination.html pager = pager  args = query %]
```

`paginate` snese jakoukoli hodnotu `page` z requestu (text, stranu za koncem) a šablona sestaví odkazy
přes `pwe.url`, takže parametry filtru jsou zakódované. Řazení mapuj na pevné SQL fragmenty
([09](09-databaze-a-entity.md#vlastní-sql-stránkování-hledání-náhodné-pořadí)); popis výsledku
a šablony je v [06](06-sablony-a-i18n.md#stránkování).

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

E-mail zákazníkovi vzniká i tam, kde request jazyk zákazníka nemá — v administraci nebo v úloze
z příkazové řádky. Jazyk e-mailu proto určuje volba `lang`, ne jazyk requestu:

```perl
my $ok = $EMAIL->sendTemplate(
    to           => $order->{'email'},
    template     => "Pages/objednavka/email_confirm.html",
    subject      => 'objednavka.email_subject_confirm',   # "Potvrzení objednávky %{cislo}" / "Order %{cislo} confirmed"
    subject_vars => { cislo => $order->{'number'} },
    vars         => { order => $order, shop_name => $CONF->getValue("web", "shop_name", "Shop") },
    lang         => $order->{'lang'},
);
```

Šablona si texty načte řádkem `[% PROCESS templates/resource_bundle.tmpl %]` a dostane texty stránky
`objednavka` v jazyce objednávky, ať `sendTemplate` volá kterákoli stránka; stejným jazykem se řídí
předmět, `use_language` a filtry `number`, `money` a `date`. Jazyk requestu zůstává po volání stejný —
stránka administrace se dál vykreslí v jazyce správce. Texty jiné stránky zpřístupní volba
`page => 'nazevStranky'`.

Absolutní odkazy v e-mailu neskládejte z `HTTP_HOST` (hlavičku určuje klient a e-mail může vzniknout
i mimo request, např. v cronu) — čtěte veřejnou URL enginu z konfigurace webu (v e-shopu klíč
`web.shop_url`, např. `https://www.example.com/pwe.fcgi`, přepsatelný `PWE_CONF_web_shop_url`)
s fallbackem na `http.base_url` + `/pwe.fcgi`.

## 23. Externí HTTPS API a webhook (služba `Http`)

Cizí API volej službou `Http` z enginu (`'Http'` v `pwe.core_services`), ne přímo `HTTP::Tiny`: hlídá
čas celého volání a velikost odpovědi, ověřuje certifikát a chybu vrací jako hodnotu, ne výjimkou.

```perl
# Services/Kurzy/Kurzy.pm
my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $HTTP);

sub Service_Http { my ($self, $input) = @_; $HTTP = $input; }

# Vrací kurz měny, nebo undef, když API neodpovědělo nebo odpovědělo jinak, než má.
sub rate {
    my ($self, $currency) = @_;

    my $r = $HTTP->get($CONF->getValue('kurzy', 'url', '') . '/v1/rates',
        query   => { base => 'CZK', symbol => $currency },      # služba hodnoty zakóduje sama
        bearer  => $CONF->getValue('kurzy', 'token', ''),       # token jen z PWE_CONF_kurzy_token
        timeout => 5,
    );
    return undef unless ($r->{'ok'});                           # chybu už služba zapsala do logu

    my $rate = ((ref($r->{'data'}) eq 'HASH') ? $r->{'data'}->{'rate'} : undef);
    return ((defined($rate) and !ref($rate) and $rate =~ /\A[0-9]+(?:\.[0-9]+)?\z/) ? $rate : undef);
}

# Oznámení do cizího systému (webhook). Vrací 1, když ho server přijal.
sub notify {
    my ($self, $text) = @_;

    my $r = $HTTP->postJson($CONF->getValue('kurzy', 'webhook', ''), { text => $text },
        json     => 0,       # server odpovídá textem „ok“, ne JSON
        timeout  => 3,
        log_path => 0,       # adresa webhooku má tajný klíč v cestě
    );
    $LOG->error("Kurzy: webhook neprijal oznameni ($r->{'error'}, kod $r->{'status'})") unless ($r->{'ok'});
    return $r->{'ok'};
}
```

- `$r->{'ok'}` je 1 jen pro celou odpověď 2xx (a platný JSON, když se čekal). Podle `$r->{'error'}`
  jde rozlišit, co dál: `timeout` a `connect` = zkusit později, `http` = server odmítl (`status`, tělo
  chyby v `data` nebo `content`), `json` = odpověď není to, co má být.
- Data z cizího API jsou vstup jako každý jiný: před použitím ověř typ a tvar (`ref`, regulární výraz),
  v šabloně je tiskni přes `| html`.
- Adresu, kterou zadal návštěvník, volej s `public_only => 1`
  ([08 — Služby](08-sluzby.md#http--klient-http)).
- Volání trvá — po jeho dobu je proces enginu obsazený. Dej mu krátký `timeout`, výsledek drž ve službě
  `Cache` (recept 30) a akci, která ho spouští, dej limit (`$self->{'throttle'}`).
- Klíče a tajemství drž mimo git (`PWE_CONF_kurzy_token`). Platební brána s podpisem RSA
  (`Crypt::OpenSSL::RSA`), ověřením odpovědi a simulátorem je popsaná v
  [22 — Platební brána ČSOB](22-platebni-brana-csob.md); návratovým parametrům z prohlížeče nikdy nevěř
  bez ověření podpisu a serverového dotazu na stav.

## 24. Společné přihlášení zákazníka i správce (jeden formulář, jedno odhlášení)

Vzor z e-shopu: správce (jméno z `web.admin_login`, hash hesla z `web.admin_password_hash`) i zákazník
(e-mail + hash hesla z tabulky `customers`) se přihlašují **jedním formulářem** `?page=ucet&func=default`;
po přihlášení správce přibudou v menu položky administrace a jediné tlačítko „Odhlásit se“ odhlásí
obě role.

```perl
# Services/UserAccount/UserAccount.pm
sub login {                                          # vraci 'admin' | 'customer' | undef (lastError)
    my ($self, $login, $password) = @_;
    my %limit = (limit => 5, window => 900);
    my $key   = $THROTTLE->key('ip');
    unless ($THROTTLE->peek('login', $key, %limit)->{'allowed'}) { $self->{'error'} = 'error_login_locked'; return undef; }   # (a) zamek IP
    if ($self->verifyAdmin($login, $password)) {     # (b) jmeno secure_compare, heslo $USER->verifyPassword proti hashi z konfigurace - vzdy oboji
        $self->setAdminSession();                    #     session.admin = 't', skupina 'admin', regenerate (novy token CSRF vznikne sam)
        $THROTTLE->reset('login', $key);
        return 'admin';
    }
    ...                                              # (c) zakaznik: Customer podle e-mailu, $USER->verifyPassword($password, $C->password_hash)
    unless ($ok) { $THROTTLE->hit('login', $key, %limit); $self->{'error'} = 'error_login'; return undef; }   # (d)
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
- zámek proti hádání hesla dělá služba `Throttle` z enginu (recept 28) — ne paměť procesu (FastCGI
  běží ve více procesech) a ne `sleep` (blokování procesu je levný DoS); počítadlo maže jen úspěšné
  přihlášení správce;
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

Layout je vypíše řádkem `[% INCLUDE templates/meta.html %]` v `<head>` (vzhled z kostry ho má);
hodnoty se escapují v šabloně, do `setMeta` patří čistý text. Stránku mimo vyhledávače označ
`$WEB->setMeta(robots => 'noindex')`. Absolutní adresy bere `absUrl` z `http.base_url` (se schématem
je závazná — doporučeno pro kanonické adresy) a jazyk dokumentu z proměnné `lang_code`
([06 — Šablony](06-sablony-a-i18n.md#metadata-stránky-templatesmetahtml)).

## 28. Limit pokusů a hash hesla

Akce, kterou jde zneužít opakováním (kontaktní formulář, odeslání e-mailu, registrace, drahý výpočet),
dostane limit jedním řádkem v `new()` — engine nad limitem odpoví **429** s `Retry-After` a akci
nezavolá ([04 — Stránky](04-stranky.md#throttle--limit-počtu-volání)):

```perl
$self->{'throttle'}->{'send'} = { limit => 5, window => 600 };                      # 5 zpráv za 10 minut z jedné IP
$self->{'throttle'}->{'code'} = { limit => 3, window => 3600, by => 'param:email' }; # 3 kódy za hodinu na jednu adresu
```

Přihlášení, které počítá jen špatná hesla, a uložení hesla jako hash:

```perl
# Pages/ucet/ucet.pm
sub Service_Throttle { my ($self, $input) = @_; $THROTTLE = $input; }

sub login {
    my $self  = shift;
    my %limit = (limit => 5, window => 900);
    my $key   = $THROTTLE->key('ip', 'param:email');

    my $state = $THROTTLE->peek('login', $key, %limit);
    unless ($state->{'allowed'}) {
        $WEB->setMessenger("Pages/ucet/locked.html", seconds => $state->{'retry_after'});
        return $self->back();
    }

    my $C = $ENTITIES->createEntityObject('Customer', {where => "email = ?", conds => [$USER->getParam('email', 0, '')]});
    unless ($USER->verifyPassword($USER->getParam('password', 0, ''), ($C->id ? $C->password_hash : undef))) {
        $THROTTLE->hit('login', $key, %limit);
        $WEB->setMessenger("Pages/ucet/msg.html", msg_error => ['error_login']);
        return $self->back();
    }
    $THROTTLE->reset('login', $key);
    ...                                              # nové sid, uid do session, přesměrování
}

sub setPassword {                                    # pravidlo: ['is_password', 'error_password', 'parameter']
    my $self = shift;
    my $hash = $USER->hashPassword($USER->getParam('password', 0, '')) or return 500;
    ...                                              # $C->password_hash($hash); flush; commit
}
```

- chybová zpráva je pro špatné jméno i špatné heslo stejná a `verifyPassword` se volá i pro účet, který
  neexistuje — odpověď trvá stejně dlouho;
- `hit` a `reset` u počítadla v databázi volej před vlastními zápisy, nebo až po jejich `commit`
  ([08 — Služby](08-sluzby.md#throttle--limit-počtu-pokusů));
- hash hesla správce do konfigurace vytvoří `make hash`
  ([11 — Uživatelé a práva](11-uzivatele-a-prava.md#hesla)).

## 29. JSON API pro vlastní JavaScript nebo jinou aplikaci

```perl
# new(): akce prijima a vraci JSON, chyby validace jdou klientovi jako { error: { fields: {...} } }
$self->{'func'}->{$_} = [] foreach (qw(seznam pridat));
$self->{'method'}->{'pridat'} = ['POST'];
$self->{'json'}->{$_} = 1 foreach (qw(seznam pridat));
$self->{'defined'}->{'pridat'} = { parameters => ['title'] };
$self->{'rules'}->{'pridat'}->{'title'} = [ ['is_regx', 'error_title', 'parameter', '\A.{1,128}\z'] ];
$self->{'throttle'}->{'pridat'} = { limit => 30, window => 60 };
$self->{'cors'}->{'seznam'} = { origins => ['https://app.example.cz'] };    # jen kdyz API vola skript z jine adresy

sub seznam {
    my $self = shift;
    my @rows = map { { id => 0 + $_->{'id'}, title => $_->{'title'}, done => ($_->{'done'} ? \1 : \0) } } @{$TASKS->list()};
    return $WEB->printJson({ items => \@rows, total => scalar(@rows) });
}

sub pridat {
    my $self = shift;
    my $id = $TASKS->add($USER->getParam('title', 0, ''));
    $DBI->commit('db1');
    return $WEB->printJson({ id => 0 + $id }, status => 201);
}
```

- klíče těla `{"title": "…"}` čte akce přes `$USER->getParam`, vnořená data přes `$USER->getJsonBody()`;
- klient posílá `Content-Type: application/json` a token v hlavičce `X-CSRF-Token`
  ([10 — AJAX](10-ajax.md#json-api));
- odmítnutí enginem (405, 403, 415, 429, chyba validace 400) i kód vrácený akcí (`return 404;`) přijdou
  jako JSON `{ "error": { "status": …, "reason": …, "fields": {…} } }`;
- atribut `error` akce `json` mít nemusí — chyba validace je odpověď 400 s klíčem `fields` a engine na
  chybějící `error` při startu neupozorňuje;
- modul je [stránka bez vzhledu](04-stranky.md#stránka-bez-vzhledu-api-cron-callbacky);
- z příkazové řádky: `make cgi Q='page=ukoly&func=seznam'`.

## 30. Cache drahého dotazu a její invalidace

Menu, číselník nebo přehled, který se skládá z několika dotazů a mění se jen občas, nemusí vznikat
s každým requestem. Služba `Cache` z enginu (`'Cache'` v `pwe.core_services`) ho podrží pět minut pro
všechny procesy kontejneru; po změně dat se zahodí hned.

```perl
# Services/Menu/Menu.pm
my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $CACHE);

sub Service_Cache { my ($self, $input) = @_; $CACHE = $input; }

sub getMenu {
    my ($self, $lang) = @_;
    return $CACHE->fetch("menu:$lang", 300, sub { return $self->loadMenu($lang); });
}

sub loadMenu {                                   # volá se, jen když hodnota v cache není
    my ($self, $lang) = @_;

    my $SQL = $DBI->select('db1', "id, title, url FROM menu WHERE lang = ? ORDER BY position", [$lang]);
    return undef if ($DBI->error('db1'));        # undef se neuloží, příští request dotaz zopakuje
    my @items;
    while (my $row = $SQL->fetchrow_hashref()) { push(@items, { %{$row} }); }
    $SQL->finish();
    return \@items;                              # pole hashů = data; objekt ani $SQL uložit nejde
}

sub saveItem {
    my ($self, %item) = @_;

    my $M = $ENTITIES->createEntityObject('MenuItem', $item{'id'});
    $M->title($item{'title'});
    $M->flush;
    if ($M->error) { $M->rollback; return undef; }
    $M->commit;

    $CACHE->clear("menu:");                      # až po commit: menu všech jazyků
    return 1;
}
```

- klíč nese vše, na čem hodnota závisí — tady jazyk; kdyby se menu lišilo podle skupiny uživatele,
  patří do klíče i ta (`"menu:$lang:$group"`), jinak host uvidí položky správce;
- `fetch` vrací pokaždé kopii, stránka si ji smí upravit (označit aktivní položku) a cache nezmění;
- prázdné menu (`[]`) se uloží, `undef` ne — když dotaz selže, vrať `undef` a příští request to zkusí
  znovu;
- web ve více kontejnerech: `clear` platí jen v kontejneru, který změnu provedl, ostatní ukazují staré
  menu do vypršení (tady nejvýš 5 minut) — podle toho vol `ttl`
  ([08 — Služby](08-sluzby.md#cache--sdílená-cache-dat)).

## 31. Galerie: miniatura po nahrání a odkaz na originál

Stránka `galerie` se službou `Images` (`'Images'` v `pwe.core_services`, nahrávání zapnuté —
`pwe.cgi_disableupload => 0`, recept 2). První miniatura obrázek celý dekóduje, takže zároveň ověří, že
nahraný soubor obrázek opravdu je.

```perl
sub Service_Images { my ($self, $input) = @_; $IMAGES = $input; }

# v new():
#   $self->{'func'}->{'upload'}   = [];
#   $self->{'error'}->{'upload'}  = "error";
#   $self->{'method'}->{'upload'} = ['POST'];

my %NAHLED = (w => 400, h => 300, fit => 'cover');           # velikost určuje kód, ne request

sub upload {
    my $self = shift;
    my ($err, @files) = $USER->saveUploadFile('image', $CONF->getHome(), 'uploadfile/galerie/', 0,
        {ext => ['jpg', 'jpeg', 'png', 'webp', 'gif'], max_size => 10 * 1048576, max_files => 1, rename => 'random'});
    return $self->fail('error_upload') if ($err or !@files);

    my $src = "uploadfile/galerie/$files[0]";
    unless (defined($IMAGES->thumbnail($src, %NAHLED))) {     # není obrázek, je poškozený nebo příliš velký
        my $why = $IMAGES->error();
        unlink($CONF->getHome() . $src);
        return $self->fail(($why eq 'too_large') ? 'error_image_size' : 'error_image_type');
    }

    my $i = $IMAGES->info($src);
    $GALLERY->add(file => $files[0], width => $i->{'width'}, height => $i->{'height'});   # do DB jen název souboru
    $WEB->redirect($WEB->url(page => 'galerie', func => 'default'));
    return;
}

sub default {
    my $self = shift;
    my @items;
    foreach my $row (@{$GALLERY->list()}) {
        my $src = "uploadfile/galerie/$row->{'file'}";
        push(@items, {original => $src, thumb => $IMAGES->thumbnail($src, %NAHLED), title => $row->{'title'}});
    }
    $WEB->setIDP("galerie");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(html_main => "Pages/galerie/main.html", items => \@items);
    return;
}

sub remove {                                                  # POST, id ověřené pravidlem
    my $self = shift;
    my $row  = $GALLERY->get($USER->getParam('id', 0, 0)) or return 404;
    my $src  = "uploadfile/galerie/$row->{'file'}";
    $GALLERY->remove($row->{'id'});
    unlink($CONF->getHome() . $src);
    $IMAGES->purge($src);                                     # miniatury všech velikostí
    $WEB->redirect($WEB->url(page => 'galerie', func => 'default'));
    return;
}
```

```html
[% FOREACH i IN items %]
  [% NEXT UNLESS i.thumb %]
  <a href="[% i.original | html %]"><img src="[% i.thumb | html %]" width="400" height="300" alt="[% i.title | html %]" loading="lazy"></a>
[% END %]
```

Formulář `enctype="multipart/form-data"` s `[% INCLUDE templates/csrf.html %]`. Opakované volání
`thumbnail` ve výpisu jen najde hotový soubor; miniatury, které nikdo nepoužívá, maže `$IMAGES->cleanup()`
z cronu (recept 9). Podrobnosti: [08 — Služby](08-sluzby.md#images--miniatury-obrázků).

## 32. Auditní záznam změny a id requestu pro podporu

```perl
sub delete {                                          # $self->{'method'}->{'delete'} = ['POST'];
    my $self = shift;
    my $id = $USER->getParam("id", 0, 0);

    $ORDERS->delete($id);                             # služba webu
    $DBI->commit('db1');
    $LOG->audit('order.delete', id => $id, reason => $USER->getParam("reason", 0, ""));

    $WEB->addMessage(level => 'success', key => 'ok_deleted');
    $WEB->redirect($WEB->url(page => 'objednavky', func => 'default'));
    return;
}
```

V logu je řádek `[A] Pages::objednavky::objednavky:57 :: audit event:order.delete uid:5 id:17 reason:"…"`
— píše se i s `log.loglevel => 1` a `uid` přihlášeného uživatele doplní log sám. Auditní záznam piš až
po `commit`: záznam o změně, která se nezapsala, mate.

Aby šel dohledat request, který návštěvník nahlásí, zapni `http.request_id_header => 1` (odpověď nese
`X-Request-Id`) a id vypiš na chybové stránce nebo v patičce:

```perl
$WEB->printHtmlLayout(html_main => "Pages/X/main.html", request_id => $LOG->getRequestId());
```

Podrobnosti a log ve formátu JSON pro sběrače: [16 — Ladění](16-ladeni.md#auditní-záznamy).

## 33. Měření návštěvnosti až po souhlasu s cookies

`conf/web.conf`:

```perl
consent => { categories => ["analytics"], cookie => "pwe_consent", days => 180, version => 1 },
http    => { …, csp => "default-src 'self'; script-src 'self' https://stats.example.cz; connect-src 'self' https://stats.example.cz; …" },
```

Layout (`Sites/Default/layout_footer.html` — web z kostry má lištu i odkaz hotové):

```html
<a href="#" data-pwe-consent-action="open">[% rb.consent.open || consent.labels.open %]</a>
<script type="text/plain" data-pwe-consent="analytics" src="https://stats.example.cz/a.js" async></script>
[% INCLUDE templates/cookie_consent.html %]
```

Skript s `type="text/plain"` prohlížeč nespustí; `pwe.js` ho spustí ve chvíli, kdy návštěvník kategorii
povolí, a pak na každé stránce. Vlastní kód navěs na událost:

```js
document.addEventListener('pwe:consent', function (e) { if (e.detail.analytics) { mereni.start(); } });
```

Na serveru (událost odesílaná z Perlu službou `Http`): `return unless ($WEB->hasConsent('analytics'));`.
Podrobnosti: [06 — Souhlas s cookies](06-sablony-a-i18n.md#souhlas-s-cookies-templatescookie_consenthtml).

## 34. Hezké adresy článků

`conf/web.conf`:

```perl
http => {
    …,
    routes => [
        { path => "/clanky/:strana?", page => "clanek" },
        { path => "/clanek/:slug",    page => "clanek", func => "detail" },
    ],
    routes_redirect => 1,     # stare adresy ?page=clanek&func=detail&slug=.. presmeruje (301)
},
```

Stránka čte `slug` jako každý jiný parametr a validuje ho:

```perl
$self->{'func'}->{'detail'}  = [];
$self->{'error'}->{'detail'} = "notFound";
$self->{'rules'}->{'detail'}->{'slug'} = [['is_regx', 'error_slug', 'parameter', qr/\A[a-z0-9-]{1,80}\z/]];

sub detail {
    my $self = shift;
    my $clanek = $CLANKY->bySlug($USER->getParam('slug', 0, ''));
    return 404 unless ($clanek);
    $WEB->setMeta(title => $clanek->{'title'}, canonical => $WEB->absUrl(page => 'clanek', func => 'detail', slug => $clanek->{'slug'}));
    …
}

sub notFound { return 404; }
```

Šablony — odkazy `pwe.url`, soubory od kořene webu:

```html
<link rel="stylesheet" href="[% web_root | html %]static/css/site.css?v=[% start_time | uri | html %]" />
<a href="[% pwe.url(page='clanek', func='detail', slug=c.slug) | html %]">[% c.title | html %]</a>
[% INCLUDE templates/pagination.html pager=pager param='strana' args={ page='clanek' } %]
```

Stránkování vede na `/clanky/2`, `/clanky/3`. Chybu v zápisu cest hlásí engine
při startu v logu. Podrobnosti: [04 — Hezké adresy](04-stranky.md#hezké-adresy-httproutes).

## 35. `sitemap.xml` a `robots.txt`

`conf/web.conf` — služba `Sitemap` a stránka `sitemap` z enginu, adresy v kořeni webu:

```perl
pwe  => { …, core_pages => ["errorPage", "systemPage", "sitemap"], core_services => ["Throttle", "Sitemap"] },
http => {
    …,
    base_url => "https://www.example.cz",
    routes   => [
        { path => "/sitemap.xml", page => "sitemap", func => "xml" },
        { path => "/robots.txt",  page => "sitemap", func => "robots" },
    ],
},
sitemap => { pages => ["default", "kontakt"], disallow => ["/pwe.fcgi?page=kosik"] },
```

Soubor `robots.txt` v kořeni webu smaž — má před cestou přednost (název `robots.txt` v `pwe.assets_file`
zůstat smí). `http.base_url` piš **se schématem**: s holým hostem by adresy v obou souborech nesly host
z hlavičky `Host` requestu (`make check` na to upozorní). Úvodní stránku zapiš jako kořen webu položkou
`{ loc => "/" }` — `"default"` dá adresu `…/pwe.fcgi?page=default` a cesta `/` v `http.routes` být
nemůže:

```perl
sitemap => { pages => [{ loc => "/" }, "kontakt"], disallow => ["/pwe.fcgi?page=kosik"] },
```

Články doplní služba, která je zná:

```perl
# Services/Clanky/Clanky.pm
sub Service_Sitemap {
    my ($self, $sitemap) = @_;
    $sitemap->addSource('clanky', sub {
        return [map { { page => 'clanek', func => 'detail', slug => $_->{'slug'}, lastmod => $_->{'changed'} } } @{$self->published()}];
    });
}
```

Kontrola: `make cgi Q='page=sitemap&func=xml'`. Zkušební prostředí skryj před vyhledávači
proměnnou `PWE_CONF_sitemap_disallow_all=1` (klíč `disallow_all` musí v `conf/web.conf` být).
Podrobnosti: [08 — Sitemap](08-sluzby.md#sitemap--sitemapxml-a-robotstxt).

## 36. Účty: přihlášení, registrace a stránka jen pro přihlášené

Přihlášení e-mailem a heslem, registrace s potvrzením e-mailu a zapomenuté heslo jsou v enginu hotové
([11 — Účty](11-uzivatele-a-prava.md#účty)). Web je zapne v konfiguraci (web z
[varianty kostry s účty](23-kostra-webu.md#3-web-s-účty-uživatelů) to má hotové):

```perl
# conf/web.conf
pwe => {
    core_pages    => [..., "account"],
    core_services => [..., "Session", "Throttle", "Email", "Accounts"],
    core_entities => [..., "Session", "MailQueue", "Account"],
},
accounts => { registration => 1 },        # 0 = účty zakládá jen kód webu
```

Stránka jen pro přihlášené požaduje skupinu `user` a účet čte ze služby účtu:

```perl
$self->{'func'}->{'default'} = ['user'];             # host dostane 401, přihlášený stránku

sub Service_UserAccount { my ($self, $input) = @_; $USER = $input; }

sub default {
    my $self = shift;
    my $ucet = $USER->getAccount();                  # { uid, email, name, groups, lang, … }
    $WEB->setIDP("muj");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(html_main => "Pages/muj/main.html", ucet => $ucet);
    return;
}
```

V šabloně `[% ucet.email | html %]`; odkaz na přihlášení a účet je `[% pwe.url(page='account') | html %]`.
Akci správce označí `['admin']` a účet se skupinou `admin` založí kód webu pozvánkou — majitel si heslo
nastaví odkazem z e-mailu:

```perl
sub Service_Accounts { $ACCOUNTS = $_[1]; }

my $vysledek = $ACCOUNTS->create(email => $email, name => $jmeno, groups => ['admin'], invite => 1);
# { ok => 1, uid => … } | { error => 'email' | 'name' | 'groups' | 'exists' | 'error' }
```

Vzhled a texty formulářů web změní stejnojmenným souborem ve svém `Pages/account/` (například jen
`login.html`, nebo celou kopií `rb.tmpl` s upravenými texty), texty e-mailů v `Services/Accounts/rb.tmpl`. E-maily s odkazy čekají ve
frontě, dokud je neodešle `$EMAIL->sendAllEmail()` (recept 9).

## 37. Přihlášení přes Google, Seznam a další služby

Hotové v enginu ([11 — Přihlášení přes jinou službu](11-uzivatele-a-prava.md#přihlášení-přes-jinou-službu)); web s účty ho zapne
podle [čtvrté varianty kostry](23-kostra-webu.md#4-web-s-přihlášením-přes-jinou-službu). Tlačítka služeb ukáže stránka `account`
sama. Vlastní stránka účtu nabídne propojení a odpojení ze seznamu služeb:

```perl
sub Service_Identity { $IDENTITY = $_[1]; }

$WEB->printHtmlLayout(html_main => "Pages/muj/main.html", identities => $IDENTITY->overview());
```

Každá položka (`id`, `name`, `icon`, `linked`, `available`) dostane formulář POST na `page=identity` s akcí `start` (propojit)
nebo `unlink` (odpojit) a parametrem `provider`. Aby se návštěvník vrátil na tuto stránku, zapiš její název do `identity.page`.
