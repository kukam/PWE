# Ukázky — weby sestavené z dokumentace

[← Rozcestník dokumentace](../README.md)

Ukázky jsou dva úplné weby nad PWE. **Každý jejich soubor je v těchto kapitolách** — repozitář enginu
žádný hotový web neobsahuje. Kapitola vždy přidá jednu stránku: vysvětlení, úplné soubory a tabulku requestů
s očekávanou odpovědí.

Weby vycházejí z [kostry webu](../23-kostra-webu.md) a kapitoly prochází test enginu (`t/54-docs-web.t`):
co je v dokumentaci, to prokazatelně běží.

| Web | Co ukazuje | Kapitoly |
| --- | --- | --- |
| `ukazky.web` | web **bez databáze**, česky a anglicky | 00–10 |
| `ukazky-db.web` | web **s databází** (MariaDB, MySQL nebo PostgreSQL) | 11–15 |
| `ukoly.web` | tutoriál: úkolníček s databází od zadání po hotový web | [12 — Tutoriál](../12-tutorial-ukolnicek.md) |

## Kapitoly

### Web bez databáze — `ukazky.web`

| Kapitola | Stránka | Co předvádí |
| --- | --- | --- |
| [00 — Založení webu](00-zalozeni-webu.md) | `default` | kostra webu, menu ve vzhledu, texty ve dvou jazycích, úvodní stránka |
| [01 — Stránka a akce](01-stranka-a-akce.md) | `akce` | registrace akcí, parametry requestu, návratové kódy, jiný typ odpovědi, práva akce |
| [02 — Validace vstupu](02-validace-vstupu.md) | `validace` | atributy `defined` a `rules`, vlastní validátor, metoda `error` a texty chyb |
| [03 — Šablony a texty](03-sablony-a-texty.md) | `sablony` | Template Toolkit, texty v `rb.tmpl`, přepnutí jazyka, filtry `html`, `attr`, `uri`, `js`, `json` |
| [04 — Formátování a stránkování](04-formatovani-a-strankovani.md) | `format` | `paginate` a `pagination.html`, filtry `number`, `money`, `date`, množné číslo, text s hodnotami |
| [05 — Formuláře](05-formulare.md) | `formular` | formulář s metodou POST, token proti CSRF, `form_field.html`, zpráva a přesměrování |
| [06 — AJAX](06-ajax.md) | `ajax` | odkazy a formuláře přes `pwe.js`, `printAjaxLayout`, `data-pwe-*`, odpověď JSON |
| [07 — Zprávy uživateli](07-zpravy-uzivateli.md) | `zpravy` | `setMessenger`, `addMessage`, úrovně zpráv, zpráva v AJAX odpovědi |
| [08 — Vzhled](08-vzhled.md) | `vzhled` | modul vzhledu, injektor `Site_Default`, `setMeta`, layout těla, jiný layout pro jednu akci |
| [09 — Služby](09-sluzby.md) | `sluzby` | vlastní služba webu, injektor `Service_*`, stav služby a hák `newRequest`, validátor služby v pravidlech stránky |
| [10 — Hesla a limit pokusů](10-hesla-a-limit-pokusu.md) | `prihlaseni` | atribut `throttle`, `hashPassword` a `verifyPassword`, přihlášení s počítáním neúspěšných pokusů službou `Throttle` |

### Web s databází — `ukazky-db.web`

| Kapitola | Stránka | Co předvádí |
| --- | --- | --- |
| [11 — Web s databází](11-web-s-databazi.md) | `default` | kostra webu s databází, migrace schématu v `conf/<profil>.dbversion`, spuštění s databází |
| [12 — Databáze a DAO](12-databaze-a-dao.md) | `dao` | `$DBI->select` s vázanými hodnotami, agregace, chyba dotazu, řádek jako objekt DAO |
| [13 — Entity](13-entity.md) | `entity` | entita nad tabulkou, služba, která zapisuje, akce jen POST, úprava a smazání řádku |
| [14 — Stránkovaná tabulka](14-strankovana-tabulka.md) | `dbtable` | služba `DBTable`: dotaz, řazení, stránkování, pravidla pro parametry tabulky |
| [15 — Session v databázi](15-session-v-databazi.md) | `session` | hodnoty session, nové id session, zrušení session |

Účty uživatelů (registrace, přihlášení, obnova hesla) web nepíše sám — bere je z enginu:
[kostra webu s účty](../23-kostra-webu.md#3-web-s-účty-uživatelů), popis v [11 — Uživatelé a práva](../11-uzivatele-a-prava.md#účty).

## Sestavení a spuštění

Web ukázek vznikne stejně jako každý jiný: založ soubory [kostry](../23-kostra-webu.md) a prostředí
([kapitola 24](../24-prostredi-webu.md)), projdi kapitoly v pořadí a web spusť příkazem `make run`. AI asistentovi
stačí zadání „založ web ukázek podle PWE/docs/ukazky/README.md, kapitoly 00–10“.

Sestavení a ověření všech webů z dokumentace dělá test v repozitáři enginu ([18 — Testy](../18-testy.md)):

```bash
t/run.sh t/54-docs-web.t                         # sestavení všech webů, konvence, requesty webů bez databáze
PWE_TEST_DB=mariadb t/run.sh t/54-docs-web.t     # navíc requesty webů s databází (mariadb | mysql | postgres)
```

## Jak kapitoly číst

Blok, který do webu patří, má nad sebou značku — komentář HTML, který GitHub nezobrazí (je vidět ve
zdroji souboru). Značky jsou čtyři:

| Značka nad blokem | Blok | Co s ním sestavení udělá |
| --- | --- | --- |
| `<!-- pwe-web: <web> \| zaklad <jiný web> -->` | — | web začíná soubory jiného webu z dokumentace |
| `<!-- pwe-web: <web> \| soubor <cesta> -->` | kód | zapíše blok jako úplný obsah souboru `<cesta>` ve webu |
| `<!-- pwe-web: <web> \| uprava <cesta> -->` | `diff` | změní existující soubor: řádek s `-` odebere, s `+` přidá |
| `<!-- pwe-web: <web> \| overeni -->` | tabulka | pošle requesty z tabulky a porovná odpověď |

Kroky se provádějí v pořadí kapitol a v pořadí, v jakém jsou v kapitole. Kdo web píše ručně, postupuje
stejně: soubor z bloku `soubor` uloží celý, v bloku `uprava` přidá řádky s plusem
a smaže řádky s minusem.

### Blok `uprava`

Řádek začíná mezerou (zůstává), minusem (odebrat) nebo plusem (přidat); řádek `@@` odděluje další
místo v témže souboru. Řádky, které zůstávají, a řádky k odebrání musí být v souboru právě jednou —
podle nich se místo najde. Blok, který na soubor nesedí, sestavení zastaví.

### Tabulka `overeni`

```markdown
| Request | Stav | Odpověď obsahuje | Odpověď neobsahuje |
| --- | --- | --- | --- |
| `page=akce&func=hello&name=Eva` | 200 | `Ahoj, <strong>Eva</strong>!` | |
| `POST page=formular&func=send&email=x` | 200 | `E-mail nemá správný tvar.` | `Odesláno` |
| `POST page=formular&func=send` bez tokenu | 403 | | |
```

- **Request** je query string (metoda GET), nebo `POST` a tělo requestu. Poznámka `bez tokenu` pošle
  POST bez tokenu proti CSRF, `nový návštěvník` zahodí cookie session.
- **Stav** je stavový kód HTTP odpovědi.
- **Odpověď obsahuje / neobsahuje**: úseky textu v obrácených apostrofech; hledají se v celé odpovědi
  včetně hlaviček. Svislítko uvnitř úseku se píše `\|`.
- Řádky jedné tabulky jsou requesty **jednoho návštěvníka**: sdílejí cookie session a POST posílá token
  proti CSRF z poslední načtené stránky. Další tabulka je jiný návštěvník z jiné adresy.
- Request neprojde také tehdy, když engine při něm zapíše do logu chybu (`[E]`); výjimkou je očekávaný
  stav 5xx.

## Nová kapitola

1. Novou stránku napiš a vyzkoušej ve spuštěném webu ukázek.
2. Do `docs/ukazky/NN-nazev.md` zapiš úplné soubory stránky a tabulku ověření — každý
   blok se značkou. Kapitolu doplň do tabulky výše a do menu webu (seznam `ukazky` v kapitole 00).
3. Ověř, že se web z dokumentace sestaví a projde: `t/run.sh t/54-docs-web.t`.

Test hlídá i konvence souborů z dokumentace: POD nad každou metodou, blok `KOMODO`, texty ve všech
jazycích webu, výstup šablon přes filtr, formuláře s tokenem proti CSRF
([18 — Testy](../18-testy.md)).
