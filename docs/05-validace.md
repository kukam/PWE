# 05 — Validace vstupů

PWE validuje vstupy **deklarativně**: stránka v konstruktoru popíše, co má být vyplněno,
jakého tvaru to má být a co má existovat v databázi. Engine (`Libs::Pages::checkInputData`)
to zkontroluje **před** zavoláním akce. Při chybě sestaví pole klíčů chyb a zavolá metodu
z `$self->{'error'}->{<akce>}`; akce bez atributu `error` skončí podle `pwe.strict_validation` kódem
400, nebo se zavolá s polem chyb — engine na ni při startu upozorní varováním `[W] … bez atributu
'error' …` ([04 — Stránky](04-stranky.md#error--chybová-metoda-validace)). Akce s atributem `json`
odpoví 400 s chybami podle parametru a atribut `error` mít nemusí. Klíče
se v šabloně flash zprávy přeloží z resource bundle (`rb.msg.<klíč>`).

Pořadí vrstev je pevné; běh se zastaví na první, která vrátí chyby:

```
replace → defined → validate → rules → exist → unique
```

Každý atribut je hash klíčovaný **názvem akce**. Nevyplněné parametry se (kromě `defined`)
přeskakují — povinnost řeší `defined`.

> **Validuje se každá hodnota.** Parametr může přijít vícekrát (`ids=1&ids=2`). Vrstvy `validate`,
> `rules`, `exist`, `unique` i `replace` zpracují **každou neprázdnou hodnotu zvlášť**; prázdné hodnoty
> se přeskakují jednotlivě. „Nevyplněný“ je parametr, který nemá žádnou neprázdnou hodnotu. (Do verze
> 2.x rozhodovala první hodnota: byla-li prázdná, přeskočil se parametr celý i s dalšími hodnotami
> — tím šla validace obejít.) Vrstva `defined` posuzuje dál **první hodnotu** (`$USER->isdefinedParam`).
> Prázdné hodnoty vícehodnotového parametru validací neprocházejí — akce, která čte všechny hodnoty
> (`$USER->getParam('ids', 'all', [])`), je má sama vynechat.

Úplné stránky s ověřenými requesty: pravidla, vlastní validátor a texty chyb v
[Ukázkách 02 — Validace vstupu](ukazky/02-validace-vstupu.md), formulář s chybou u pole v
[Ukázkách 05 — Formuláře](ukazky/05-formulare.md).

## `defined` — povinné parametry

```perl
$self->{'defined'}->{'add'} = {parameters => ['title']};

$self->{'defined'}->{'profil'} = {
    parameters => ['surname||firm', 'email', 'if[customer="C"]ico'],   # || = stačí jeden; if[p="v"]x = x povinné jen když p == v
    different => {                                                      # vnořená podmínka: kontroluje se jen když přišel parametr 'different'
        prefix     => "different_",                                     # předřadí se všem parametrům uvnitř
        parameters => ['surname||firm', 'town'],
    },
};
```

Chyba: `error_exist__<prefix><parametr>` (u `a||b` pod prvním z nich). Kontroluje se
`$USER->isdefinedParam` — parametr musí přijít a nesmí být prázdný řetězec. Vnořený blok
(`different` výše) musí mít vlastní klíč `parameters` (pole), stejně jako blok hlavní.

## `validate` — kontrola hodnot entitou

Hodnotu nechá zkontrolovat **metodou sloupce entity** — tedy stejnou validací, jakou by prošla
při zápisu do DB (typ a délka sloupce z DAO mapy + vlastní settery entity).

```perl
$self->{'validate'}->{'add'} = [
    {
        entity     => 'Entities::Task',
        parameters => ['title', 'note'],            # název parametru = název sloupce
    },
    {
        entity     => 'Entities::User',
        parameters => ['useremail#email'],           # parametr#sloupec, když se názvy liší
        prefix     => "u_",
    },
];
```

Chyba: `error_validate__<parametr>` — **bez** prefixu: `town` i `different_town` dají stejný klíč
`error_validate__town` (na rozdíl od `defined` a `exist`, které prefix do klíče píšou). V tutoriálu
entita `Task` přepisuje setter `title`
(ořízne mezery, prázdný název odmítne) — validace to tak hlídá na jednom místě pro formulář
i pro zápis ([09 — Databáze a entity](09-databaze-a-entity.md#vlastní-validace-sloupce)).

## `rules` — pravidla nad parametry

Nejflexibilnější vrstva. Pro každý parametr pole pravidel; pravidlo je pole
`[ <metoda>, <klíč chyby>, 'parameter', <další argumenty> ]`. Řetězec `'parameter'` na
3. pozici engine nahradí hodnotou parametru (neměnit).

```perl
$self->{'rules'}->{'setlanguage'}->{'lang'} = [['is_language', 'error_language', 'parameter']];

$self->{'rules'}->{'toggle'}->{'id'}   = [['Services::Tasks::is_task_id', 'error_task_id', 'parameter']];
$self->{'rules'}->{'toggle'}->{'done'} = [['is_regx', 'error_done', 'parameter', qr/\A[tf]\z/]];

$self->{'rules'}->{'form'}->{'vek'} = [
    ['is_integer', 'error_vek_typ',    'parameter'],
    ['is_between', 'error_vek_rozsah', 'parameter', 18, 120],
];
```

Metoda se hledá podle prefixu:

| Zápis | Volá se |
| --- | --- |
| `is_email` (bez prefixu) | `$VALIDATE->is_email($hodnota, …)` — `Libs::Validate` |
| `Services::Tasks::is_task_id` | metoda služby `Tasks` |
| `Entities::Task::title` | setter sloupce entity (jako `validate`) |
| `Pages::jina::metoda` | metoda jiné (nebo téže) stránky |

Validátor vrací **definovanou hodnotu = OK, `undef` = chyba**. Při prvním neúspěšném pravidle
se zapamatuje jeho klíč a přejde se na další parametr. Vícehodnotové parametry se kontrolují
hodnota po hodnotě (každá neprázdná, viz úvod).

V regulárních výrazech pravidel piš kotvy **`\A` a `\z`**, ne `^` a `$`: znak `$` odpovídá i před
koncovým znakem nového řádku, takže `qr/^[tf]$/` přijme hodnotu `"t\n"`.

## `exist` — (ne)existence hodnoty v DB

```perl
$self->{'exist'}->{'register'} = [
    {
        entity     => 'Entities::User',
        parameters => ['login', 'useremail#email'],
        exist      => 1,    # 1 = chyba, když hodnota v DB existuje (error_exist__<p>); 0 = chyba, když neexistuje (error_not_exist__<p>)
    },
];
```

Hodnota se nejdřív protáhne setterem sloupce entity a pak dotazem `SELECT 1 FROM <tabulka>
WHERE <sloupec> = ?` přes DAO entity.

Dvě věci k `exist`:

- **Klíč chyby pro `exist => 1` je stejný jako u `defined`** (`error_exist__<p>` = „hodnota už
  existuje“ i „parametr chybí“). Má-li formulář obě vrstvy na stejném parametru, text
  `rb.msg.error_exist__login` musí pokrýt obojí („Vyplňte login, který ještě nikdo nemá“), nebo
  duplicitu ohlas vlastním pravidlem (`rules` s metodou služby a vlastním klíčem).
- **`exist` doplň vrstvou `validate` na stejné entitě a parametru.** `exist` pracuje se sdílenou
  instancí entity; `validate` před ním odmítne hodnotu, která neprojde typem a délkou sloupce,
  dřív než se k `exist` dostane (jinak končí kontrola klíčem
  `Internal_error-int_validate:<tabulka>:<sloupec>`). Sdílenou instanci engine před každou hodnotou
  i po ní vyčistí, takže chyba jedné hodnoty neovlivní další ani jiný request. Pád metody entity při
  kontrole request neshodí — dá klíč `Internal_error-entity_crashed:<entita>:<sloupec>`.

## `unique` — unikátnost v DB

```perl
$self->{'unique'}->{'save'} = [
    {
        entity     => 'Entities::User',
        primary    => 'uid',                        # parametr s primárním klíčem (při INSERT chybí → kontroluje se jako nový řádek)
        parameters => ['login', 'email'],
    },
];
```

Chyba: `error_validate_unique__<parametr>` při duplicitě, `error_validate__<parametr>` při
neplatné hodnotě. Při UPDATE se vlastní řádek (`primary`) z kontroly vynechá.

## `replace` — úprava vstupu před zpracováním

Protáhne hodnoty transformačními metodami a výsledek **zapíše zpět** do `$USER` — další
vrstvy i akce už pracují s upravenou hodnotou.

```perl
$self->{'replace'}->{'form'} = {
    'psc'   => ['Entities::Adresa::split_psc'],                 # konkrétní parametr metodou entity
    'tel'   => ['Services::Kontakty::normalize_phone'],         # více metod = v uvedeném pořadí
};

$self->{'replace'}->{'hledat'} = {
    '*ALL*' => ['escape_jsinjection'],            # všechny parametry requestu: & < > " ' → HTML entity
};
```

Stejné směrování metod jako u `rules`. Pád metody (nebo neexistující cíl) přidá chybu
`InternalError_<metoda>`. Pojmenovaný parametr bez neprázdné hodnoty se přeskočí, jinak se upraví
všechny jeho hodnoty.

- **`'*ALL*'` nekombinuj s pojmenovaným parametrem**, který by stejnou metodu dostal podruhé: klíče
  hashe se zpracují v neurčeném pořadí a hodnota by se escapovala dvakrát (`&` → `&amp;amp;`).
- `'*ALL*'` se týká **všech** parametrů requestu — i `page`, `func` a nahraných souborů (z uploadu
  pak zbude jen text a `saveUploadFile` ho odmítne). Na formulář s uploadem ho nedávej.
- Escapování na vstupu (`escape_jsinjection`) nenahrazuje filtr `| html` v šabloně — do databáze
  patří původní hodnota a escapuje se až výstup (viz [Co validace neřeší](#co-validace-neřeší)).
  Od verze 3.0.0 mění i uvozovky (`"` → `&quot;`, `'` → `&#39;`); hodnota takto upravená na vstupu
  a v šabloně znovu tištěná přes `| html` se zobrazí s entitami — vyber si jedno místo, nejlépe výstup.

## Jak engine pravidla vyhodnocuje

- Validátor dostane hodnotu jako **druhý argument**: metoda služby/stránky má signaturu `($self, $value, @dalsi)`,
  kde `@dalsi` jsou argumenty za `'parameter'` v pravidle (`['is_between', 'err', 'parameter', 1, 99]` →
  `is_between($value, 1, 99)`; hranice jsou včetně).
- Pravidla (`rules`) se spouštějí **jen pro vyplněné parametry** — nepovinné pole stačí dát do `rules` bez `defined`.
  Povinnost řeší `defined`.
- Zástupné místo `'parameter'` na 3. pozici engine při každém requestu přepíše hodnotou (`splice`), tedy
  **pozice 2 pravidla patří enginu** — nikdy do ní nedávej vlastní argument a pravidla za běhu neměň. Jeden
  arrayref pravidla lze sdílet mezi více akcemi.
- Token proti CSRF se pravidlem nekontroluje — hlídá ho engine sám ještě před validací
  (`http.csrf_check`, atribut `csrf`; [04 — Stránky](04-stranky.md#csrf--kontrola-tokenu-proti-csrf)).
- Validátor stránky (`Pages::X::metoda`) smí číst další parametry přes `$USER->getParam` — tak se dělá kontrola
  shody hesel:

```perl
$self->{'rules'}->{'register'}->{'password2'} = [['Pages::ucet::is_password2', 'error_password2', 'parameter']];

sub is_password2 {
    my ($self, $value) = @_;
    return (defined($value) and $value eq $USER->getParam("password", 0, "")) ? 1 : undef;
}
```

- Chybová metoda akci znovu vykresluje — pokud `default()` čte nepovinné parametry (filtr, stránka), musí si je
  sama očistit (neprošly validací, když byly prázdné nebo když `default` pravidla nemá).

## Chybová metoda

```perl
sub error {
    my ($self, $error) = @_;                       # $error = ['error_exist__title', 'error_validate__note', ...]

    $WEB->setMessenger("Pages/ukoly/msg.html", msg_error => $error);
    return 400 if ($USER->getParam("ajax_request", 0, undef));   # AJAX: klient vyzvedne messenger z chybové stránky
    $self->default();                                            # klasicky: znovu vykreslit stránku
}
```

Texty klíčů patří do `rb.tmpl` stránky:

```
[% SET rb.msg.error_exist__title = "Vyplňte název úkolu." %]
[% SET rb.msg.error_validate__title = "Název úkolu je prázdný nebo delší než 128 znaků." %]
[% SET rb.msg.error_task_id = "Úkol neexistuje." %]
```

Chybějící překlad se zobrazí jako `[msg.<klíč>]` — snadno se tak najde.

### Chyby podle parametru

Pole `$error` říká, **co** je špatně; ke kterému parametru chyba patří, vrací `$USER->getFieldErrors()`:

```perl
my $chyby = $USER->getFieldErrors();           # { email => ['error_email'], title => ['error_exist__title'] }
my $email = $USER->getFieldErrors('email');    # ['error_email']; prázdné pole = parametr je v pořádku
$USER->addFieldError('password', 'error_login');   # chyba, kterou zjistil až kód akce
```

Engine ho plní při deklarativní validaci (`defined`, `validate`, `rules`); chyby vrstev `exist` a `unique`
se k parametru nepřiřazují. Platí pro jeden request. Akce s atributem `json` ho posílá klientovi v klíči
`fields` chybové odpovědi ([04](04-stranky.md#json--tělo-requestu-a-chybové-odpovědi-ve-formátu-json)).

### Chyby u polí formuláře

Šablona má chyby k dispozici v proměnné `field_errors` a pole formuláře s chybou, vrácenou hodnotou
a popiskem vykreslí pomocná šablona `templates/form_field.html`
([06 — Pole formuláře](06-sablony-a-i18n.md#pole-formuláře-templatesform_fieldhtml)):

```
[% INCLUDE templates/form_field.html field={ name='email' type='email' label=rb.kontakt.email required=1 } %]
```

Chybová metoda pak formulář jen znovu vykreslí — text chyby stojí pod polem, kterého se týká, a souhrnná
zpráva nahoře je volitelná:

```perl
sub error {
    my ($self, $error) = @_;
    $WEB->addMessage(level => 'danger', key => 'error_form');     # "Formulář obsahuje chyby."
    return $self->default();
}
```

Chybu, kterou zjistí až kód akce (obsazený e-mail, špatné heslo), přiřaď poli sám:
`$USER->addFieldError('email', 'error_email_taken')` a formulář vykresli znovu.

> Validační chyby engine loguje úrovní `[W]` (`Not-defined input parameter`, `Invalid rule`,
> `Invalid input parameter`). Jsou to chyby vstupu uživatele, ne chyba aplikace — do verze 2.x se
> zapisovaly úrovní `[E]`; úroveň určuje `log.validation_level` (`warning`, `error`, `info`, `debug`). Řádek logu obsahuje
> název parametru a **odmítnutou hodnotu** zkrácenou na 120 znaků; hodnoty parametrů, jejichž název
> obsahuje `pass`, `pwd`, `heslo`, `secret`, `token`, `csrf`, `authpw`, `api_key`, `cookie` nebo
> `authorization`, nahrazuje `***`. Další názvy přidá `log.mask_params`
> ([03 — Struktura webu](03-struktura-webu.md#sekce-log)) — doplň tam každý parametr s citlivým obsahem,
> který se jmenuje jinak (`pin`, `rodne_cislo`).

## Vestavěné validátory (`Libs::Validate`)

Volání z kódu: `$VALIDATE->is_email($v)` (vrací hodnotu nebo `undef`), nebo kontraktem pravidla
`$VALIDATE->validate(['is_email', 'error_email', $v])` (vrací `undef` při úspěchu, jinak klíč chyby).

| Validátor | Kontroluje |
| --- | --- |
| `is_email($v)` | e-mailová adresa: nejvýš 254 znaků, rozumný tvar (TLD ≥ 2 znaky) a RFC 822 |
| `is_language($v)` | jazyk z `http.languages` |
| `is_regx($v, $re)`, `isnot_regx($v, $re)` | odpovídá / neodpovídá regulárnímu výrazu (`qr//` nebo řetězec) |
| `is_percent($v)` | číslo s volitelným `%` |
| `is_md5hex($v)` | hex řetězec |
| `is_zipcode($v)` | PSČ z 5 číslic; entity ji volají se dvěma argumenty `is_zipcode($null, $v)` (`$null` = prázdná hodnota je povolená) |
| `validate_decimal_vat($v)` | sazba DPH jako koeficient (1.21) proti `web.access_vat` |
| `escape_jsinjection($v)` | pro `replace`: nahradí `& < > " '` entitami (`&amp; &lt; &gt; &quot; &#39;`); objekt nahraného souboru vrací beze změny |
| `escape_html($v)` | totéž pro volání z kódu (`undef` → prázdný řetězec) — hodnota do HTML textu i atributu |
| `escape_js($v)` | hodnota do řetězcového literálu JavaScriptu (bezpečná i uvnitř atributu a `<script>`) |
| `secure_compare($a, $b)` | porovnání dvou řetězců v konstantním čase: 1, nebo `undef`; `undef` a prázdný řetězec nesouhlasí nikdy — pro tajné klíče a tokeny |
| `is_same($v, $ocekavana)` | řetězcová rovnost (běžné porovnání, ne pro tajemství) |
| `is_password($v, $min)` | nové heslo pro `$USER->hashPassword`: nejméně `$min` znaků (bez argumentu `pwe.password_min`, jinak 10), nejvýš 72 bajtů (víc bcrypt nebere; znak s diakritikou má 2 bajty) a bez řídicích znaků. Složení hesla nehlídá. Patří k registraci a změně hesla, **ne** na přihlašovací formulář — starší kratší heslo by neprošlo validací ([11 — Uživatelé a práva](11-uzivatele-a-prava.md#hesla)) |
| `is_local_url($url)` | místní adresa: cesta od kořene, jen query string nebo relativní cesta; `undef` pro adresu se schématem, `//host`, zpětným lomítkem, mezerou, řídicím znakem, prázdnou a delší než 2048 znaků — pro návratové adresy (`back`) |
| `is_utf8($v)` | platné UTF-8 |
| `is_integer`, `is_numeric`, `is_hex`, `is_oct` | typ čísla (`Data::Validate`): `is_integer` jen `-?číslice`, `is_numeric` jen desetinný zápis `[+-]číslice[.číslice]` — bez `Inf`, `NaN`, exponentu (`1e5`) a mezer |
| `is_between($v,$min,$max)`, `is_greater_than($v,$n)`, `is_less_than($v,$n)`, `is_equal_to($v,$x)` | rozsahy a rovnost (číselné) |
| `is_even`, `is_odd`, `is_alphanumeric`, `is_printable` | další z `Data::Validate` |
| `is_int`, `is_tinyint`, `is_smallint`, `is_mediumint`, `is_bigint`, `is_float`, `is_double`, `is_decimal`, `is_char`, `is_varchar`, `is_enum`, `is_boolean`, `is_bit`, `is_binary`, `is_varbinary`, `is_tinyblob` | typy MySQL (`Data::Validate::MySQL`; signatury podle této knihovny); `is_float`, `is_double` a `is_decimal` bez znaménka přijmou nulu |
| `is_date`, `is_datetime`, `is_timestamp` | datum a čas (`Data::Validate::MySQL`), **rok vždy první**: `2027-01-10`, `2027-1-5`, `20270110`, `2027-01-10 12:30:00`, `20270110123000` (oddělovač je libovolné interpunkční znaménko, takže i `2027/01/10`). Kontroluje se i kalendář — den podle měsíce a přestupného roku (`2027-02-30`, `2023-02-29` ani `2027-13-01` neprojde); český zápis `10.1.2027` neprojde (pozor na dvouciferný rok: `10.1.27` projde jako 27. 1. 2010). Vrací **normalizovaný řetězec**, ne vstup: `is_date` → `2027-01-10 00:00:00`, `is_datetime` a `is_timestamp` → `2027-01-10 12:30:00` (bez času `00:00:00`); `is_timestamp` jen roky 1970–2037. Neplatná hodnota = `undef` |
| `is_sql_int($driver,$v,$unsigned)`, `is_sql_tinyint`, `is_sql_varchar($driver,$v,$size)`, `is_sql_enum($driver,$v,\@values)`, `is_sql_decimal($driver,$v,$precision,$scale)`, `is_sql_boolean($driver,$v)` | typy podle DB driveru (používá DAO při zápisu); `is_sql_varchar` počítá délku ve **znacích** (ne bajtech), bez `$size` délku neomezuje; `is_sql_boolean` jde volat i pod názvem `is_sql_boolen` |

Pravidlo v `rules` hodnotu parametru nemění — akce čte to, co přišlo. Pole `<input type="date">` posílá
`RRRR-MM-DD`, takže projde pravidlem `is_date` beze změny; normalizovaný tvar pro databázi získáš
voláním validátoru v akci:

```perl
$self->{'rules'}->{'save'}->{'den'} = [ ['is_date', 'error_den', 'parameter'] ];
…
my $den = substr($VALIDATE->is_date($USER->getParam('den', 0, undef)), 0, 10);   # 2027-01-10
```

Neexistující validátor v `rules` → `Libs::Validate::AUTOLOAD` zaloguje chybu, pošle report a
skončí výjimkou (`die`). Tu engine odchytí: request skončí kódem **500** (v logu
`PAGE : <stránka> FUNC: <akce> access/validation [ CRASHED ]`), proces běží dál. Překlep
v názvu validátoru se tak projeví při prvním odeslání formuláře — vyzkoušej ho hned.

S klíčem `pwe.utf8_check = 1` (zapisuje ho generátor) engine ještě před validací odmítne kódem 400
request, jehož název nebo hodnota parametru není platné UTF-8.

## Vlastní validátor

Nejčistší je metoda **služby** (má přístup k DB i konfiguraci) nebo **setter entity**:

```perl
# Services/Tasks/Tasks.pm — vrací $id při úspěchu, undef při chybě
sub is_task_id {
    my ($self, $id) = @_;
    return undef unless (defined($id) and $id =~ /\A[1-9][0-9]{0,9}\z/);
    my $T = $ENTITIES->createEntityObject('Task', $id);
    return (($T and $T->id) ? $id : undef);
}
```

a v pravidle `['Services::Tasks::is_task_id', 'error_task_id', 'parameter']`. Validátor smí
dostat další argumenty (`'parameter', 1, 100`) — přijdou za hodnotou.

## Co validace neřeší

- **Escapování výstupu.** Hodnoty od uživatele vypisuj v šablonách přes filtr `| html`
  (`[% t.title | html %]`; do JavaScriptu `| js` nebo `| json`, do URL `| uri` —
  [06 — Šablony](06-sablony-a-i18n.md#filtry)).
- **Metodu HTTP a CSRF.** Akci, která mění data, omez atributem `method` na POST a nech engine
  kontrolovat token ([04 — Stránky](04-stranky.md#method--povolené-metody-http)).
- **Soubory.** Nahrané soubory jsou cizí obsah: u `saveUploadFile` vždy omez typ (přípony), velikost
  a počet a nenech je servírovat jako HTML — viz [13 — Cookbook](13-cookbook.md) a oddíl o nahraných
  souborech v [17 — Nasazení](17-nasazeni.md#nginx-docker-composedocker-compose_nginxconf). Nahrávání je ve vygenerovaném webu vypnuté
  (`pwe.cgi_disableupload => 1`), zapni ho, jen když ho web potřebuje.
- **Business pravidla** (např. „úkol nelze smazat, je-li hotový“) patří do služby, která vrátí
  `undef`, a akce nastaví messenger s vlastním klíčem.
