#!/usr/bin/env perl
# Formatovani a texty (verze 3.2.0): Libs::Format, metody $WEB a filtry sablon.
#   A. Libs::Format: number, money, date, plural, paginate (bez enginu)
#   B. $WEB->formatNumber / formatMoney / formatDate / plural podle jazyka requestu, conf http.locale
#   C. filtry sablon number, money, date a pwe.plural
#   D. $WEB->paginate a sablona templates/pagination.html
#   E. $WEB->rb (texty z Perlu, mista %{...}, tvary mnozneho cisla, chybejici klic)
#   F. jazyk podle hlavicky Accept-Language (detectLanguage, http.detect_language) - i cely engine
use strict;
use warnings;

use Test::More;
use FindBin;
use File::Temp qw(tempdir);
use lib "$FindBin::Bin/lib";
use lib "$FindBin::Bin/../tools/lib";
use PWE::TestEnv;
use PWE::TestWeb;

plan skip_all => 'chybi Template / CGI::Fast (spust v kontejneru: make test)' unless (eval { require Template; require CGI::Fast; require PWE::ToolEnv; 1 });
PWE::ToolEnv->import(qw(run_cgi parse_response));

my $ROOT = PWE::TestEnv::root();
my $TMP  = tempdir('pwe-t41-XXXXXX', TMPDIR => 1, CLEANUP => 1);

my $NBSP = "\xc2\xa0";
my $KC   = "K\xc4\x8d";
my $EUR  = "\xe2\x82\xac";

my $PAGE = <<'PAGE';
package Pages::fm::fm;

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

sub new {
    my ($class, $self, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI = $dbi; $LOG = $log; $CONF = $conf; $USER = $user;
    $WEB = $web; $VALIDATE = $validate; $ENTITIES = $entities;

    $self->{'func'}->{$_} = [] foreach (qw(default lang setlang text));

    bless $self, $class;
    return $self;
}

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
}

sub default { my $self = shift; $WEB->printHttpHeader('type' => 'plain'); print "FUNC default"; return; }

sub lang {
    my $self = shift;
    $WEB->printHttpHeader('type' => 'plain');
    print "lang=" . $USER->getValue("language", undef, "") . " set=" . $USER->isLanguageSet() . " money=" . $WEB->formatMoney(1234.5, 'CZK');
    return;
}

sub setlang {
    my $self = shift;
    $USER->setLanguage($USER->getParam('l', 0, ''));
    return $self->lang();
}

sub text {
    my $self = shift;
    $WEB->printHttpHeader('type' => 'plain');
    print join("|", $WEB->rb('fm.saved', nazev => $USER->getParam('n', 0, '')), $WEB->plural($USER->getParam('c', 0, 0), $WEB->rb('fm.items')), $WEB->rb('fm.neni'));
    return;
}

1;
PAGE

my $RB_CZ = <<"RB";
[% SET rb.fm.title = "T41" %]
[% SET rb.fm.saved = "Ulo\xc5\xbeeno: %{nazev} (%{nazev}), %{jine}" %]
[% SET rb.fm.items = ["%d polo\xc5\xbeka", "%d polo\xc5\xbeky", "%d polo\xc5\xbeek"] %]
[% SET rb.fm.only_cz = "jen cesky" %]

RB
my $RB_EN = <<'RB';
[% SET rb.fm.title = "T41" %]
[% SET rb.fm.saved = "Saved: %{nazev} (%{nazev}), %{jine}" %]
[% SET rb.fm.items = ["%d item", "%d items"] %]

RB

my $WEB = PWE::TestWeb::create(
    "$TMP/web",
    name  => 'T41',
    conf  => {pwe => {default_page => 'fm'}, http => {languages => ["CZE", "EN", "DE", "SK"], detect_language => 0, currency => undef, locale => undef}},
    files => {'Pages/fm/fm.pm' => $PAGE, 'Pages/fm/rb.tmpl' => $RB_CZ, 'Pages/fm/rb_EN.tmpl' => $RB_EN, 'Pages/fm/rb_DE.tmpl' => $RB_EN, 'Pages/fm/rb_SK.tmpl' => $RB_CZ},
);

# =====================================================================================================
# A. Libs::Format
# =====================================================================================================
require_ok('Libs::Format') or BAIL_OUT('Libs::Format nejde nacist');
{
    my ($cs, $en, $de, $sk) = map { Libs::Format::locale($_) } qw(cs en de sk);

    is(Libs::Format::number(1234.5, 2, $cs), "1${NBSP}234,50", 'number: cs - nedelitelna mezera a carka');
    is(Libs::Format::number(1234.5, 2, $en), '1,234.50',        'number: en - carka a tecka');
    is(Libs::Format::number(1234.5, 2, $de), '1.234,50',        'number: de - tecka a carka');
    is(Libs::Format::number(1234567.891, 2, $en), '1,234,567.89', 'number: miliony');
    is(Libs::Format::number(999, 0, $en),  '999',   'number: tri cislice bez oddelovace');
    is(Libs::Format::number(1000, 0, $en), '1,000', 'number: ctyri cislice');
    is(Libs::Format::number(0, 2, $cs),    '0,00',  'number: nula');
    is(Libs::Format::number(-1234.5, 1, $cs), "-1${NBSP}234,5", 'number: zaporne cislo');
    is(Libs::Format::number(-0.001, 2, $cs),  '0,00', 'number: zaporna nula se vypise bez znamenka');
    is(Libs::Format::number('1234.50', undef, $en), '1,234.5', 'number: bez poctu mist tolik, kolik hodnota ma');
    is(Libs::Format::number('1234', undef, $en),    '1,234',   'number: cele cislo bez desetinne casti');
    is(Libs::Format::number(0.1 + 0.2, undef, $en), '0.3',     'number: soucet 0.1 + 0.2 je 0.3');
    is(Libs::Format::number('3.14159265358', undef, $en), '3.141593', 'number: nejvys 6 mist bez zadani');
    is(Libs::Format::number('1234,5', 2, $en), '1,234.50', 'number: vstup s desetinnou carkou');
    is(Libs::Format::number(' 12 ', 0, $en),   '12',       'number: mezery okolo');
    is(Libs::Format::number('+5', 0, $en),     '5',        'number: znamenko plus');
    is(Libs::Format::number('.5', 1, $en),     '0.5',      'number: zapis bez nuly');
    is(Libs::Format::number('1e3', 0, $en),    '1,000',    'number: exponent');
    is(Libs::Format::number('007', 0, $en),    '7',        'number: uvodni nuly');
    is(Libs::Format::number('12345678901234567890.5', 1, $en), '12,345,678,901,234,567,890.5', 'number: retezec cislic delsi nez presnost plovouci carky');

    # zaokrouhleni od poloviny nahoru
    is(Libs::Format::number(2.5, 0, $en),    '3',    'number: 2.5 -> 3');
    is(Libs::Format::number(0.5, 0, $en),    '1',    'number: 0.5 -> 1');
    is(Libs::Format::number(1.5, 0, $en),    '2',    'number: 1.5 -> 2');
    is(Libs::Format::number(-2.5, 0, $en),   '-3',   'number: -2.5 -> -3');
    is(Libs::Format::number(1.005, 2, $en),  '1.01', 'number: 1.005 na dve mista -> 1.01');
    is(Libs::Format::number(2.675, 2, $en),  '2.68', 'number: 2.675 -> 2.68');
    is(Libs::Format::number('1.994', 2, $en), '1.99', 'number: 1.994 -> 1.99');
    is(Libs::Format::number('9.995', 2, $en), '10.00', 'number: prenos pres vsechny cislice (9.995 -> 10.00)');
    is(Libs::Format::number('999.5', 0, $en), '1,000', 'number: prenos do noveho radu');
    is(Libs::Format::number('0.999', 2, $en), '1.00',  'number: 0.999 -> 1.00');
    is(Libs::Format::number(5, 12, $en), '5.0000000000', 'number: nejvys 10 desetinnych mist');
    is(Libs::Format::number(5, 'abc', $en), '5', 'number: neplatny pocet mist = podle hodnoty');

    foreach my $bad (undef, '', 'abc', '12abc', '1.2.3', '<script>', ['x'], '--5', '1,2,3', 'NaN', 'inf') {
        is(Libs::Format::number($bad, 2, $en), '', 'number: prazdna hodnota nebo text -> prazdny retezec');
    }
    is(Libs::Format::number(1234.5, 2), '1,234.50', 'number: bez zvyklosti plati en');
    is(Libs::Format::number(1234.5, 2, Libs::Format::locale('xx')), '1,234.50', 'locale: neznamy kod = en');
    is(Libs::Format::number(1234.5, 2, Libs::Format::locale('en-GB')), '1,234.50', 'locale: kod s oblasti');
    is(Libs::Format::number(1234.5, 2, Libs::Format::locale('cs', {thousands => '.', decimal => ','})), '1.234,50', 'locale: zmeny z konfigurace');
    is(Libs::Format::number(1234.5, 2, Libs::Format::locale('cs', {thousands => ''})), '1234,50', 'locale: prazdny oddelovac tisicu');
    is(Libs::Format::number(1234.5, 2, Libs::Format::locale('cs', {thousands => '9'})), '1234,50', 'locale: cislice jako oddelovac se nepouzije');

    # money
    is(Libs::Format::money(1234.5, 'CZK', $cs), "1${NBSP}234,50${NBSP}$KC", 'money: cs CZK');
    is(Libs::Format::money(1234.5, 'EUR', $cs), "1${NBSP}234,50${NBSP}$EUR", 'money: cs EUR');
    is(Libs::Format::money(1234.5, 'CZK', $en), "CZK${NBSP}1,234.50", 'money: en CZK');
    is(Libs::Format::money(1234.5, 'EUR', $en), "${EUR}1,234.50", 'money: en EUR');
    is(Libs::Format::money(1234.5, 'USD', $en), '$1,234.50', 'money: en USD');
    is(Libs::Format::money(1234.5, 'EUR', $de), "1.234,50${NBSP}$EUR", 'money: de EUR');
    is(Libs::Format::money(1234.5, 'eur', $de), "1.234,50${NBSP}$EUR", 'money: kod meny malymi pismeny');
    is(Libs::Format::money(1234.5, 'JPY', $cs), "1${NBSP}234,50${NBSP}JPY", 'money: mena bez vzoru se pripise kodem');
    is(Libs::Format::money(1234.5, 'JPY', $cs, 0), "1${NBSP}235${NBSP}JPY", 'money: pocet desetinnych mist');
    is(Libs::Format::money(1234.5, undef, $cs), "1${NBSP}234,50", 'money: bez meny jen cislo');
    is(Libs::Format::money(1234.5, '<b>', $cs), "1${NBSP}234,50", 'money: neplatny kod meny se nevypise');
    is(Libs::Format::money('abc', 'CZK', $cs), '', 'money: neplatna castka -> prazdny retezec');
    is(Libs::Format::money(5, 'CZK', Libs::Format::locale('cs', {currency => {CZK => '%s,- Kc', BTC => 'BTC %s'}})), '5,00,- Kc', 'money: vzor meny z konfigurace');
    is(Libs::Format::money(5, 'BTC', Libs::Format::locale('cs', {currency => {BTC => 'BTC %s'}})), 'BTC 5,00', 'money: nova mena z konfigurace');
    is(Libs::Format::money(5, 'EUR', Libs::Format::locale('cs', {currency => {BTC => 'BTC %s'}})), "5,00${NBSP}$EUR", 'money: vestavene meny zustavaji');
    is(Libs::Format::money(5, 'CZK', Libs::Format::locale('cs', {currency => {CZK => 'bez mista'}})), "5,00${NBSP}CZK", 'money: vzor bez %s se nepouzije');

    # date
    is(Libs::Format::date('2026-12-27', undef, $cs),               '27. 12. 2026',        'date: cs datum');
    is(Libs::Format::date('2026-03-05', 'date', $cs),              '5. 3. 2026',          'date: cs bez uvodnich nul');
    is(Libs::Format::date('2026-03-05 07:08:09', 'datetime', $cs), '5. 3. 2026 07:08',    'date: cs datum a cas');
    is(Libs::Format::date('2026-03-05 07:08:09', 'time', $cs),     '07:08',               'date: jen cas');
    is(Libs::Format::date('2026-03-05', 'date', $en),              '5 March 2026',        'date: en');
    is(Libs::Format::date('2026-03-05 17:08', 'datetime', $en),    '5 March 2026 17:08',  'date: en datum a cas');
    is(Libs::Format::date('2026-03-05', 'date', $de),              '05.03.2026',          'date: de');
    is(Libs::Format::date('2026-03-05T07:08:09', 'datetime', $de), '05.03.2026 07:08',    'date: oddelovac T');
    is(Libs::Format::date('2026-03-05 07:08:09.123456+01:00', 'datetime', $de), '05.03.2026 07:08', 'date: zlomky sekund a pasmo se ignoruji');
    is(Libs::Format::date('2026-03-05T07:08:09Z', '%H:%M:%S', $de), '07:08:09', 'date: pripona Z');
    is(Libs::Format::date('2026-03-05 07:08:09', '%Y/%m/%d %-H.%M (%y) %%', $cs), '2026/03/05 7.08 (26) %', 'date: vlastni vzor');
    is(Libs::Format::date('2026-03-05', '%-d. %B %Y', $cs), "5. b\xc5\x99ezna 2026", 'date: nazev mesice cesky');
    is(Libs::Format::date('2026-03-05', '%-d. %B %Y', $sk), '5. marca 2026', 'date: nazev mesice slovensky');
    is(Libs::Format::date('2026-03-05', '%-d. %B %Y', $de), "5. M\xc3\xa4rz 2026", 'date: nazev mesice nemecky');
    is(Libs::Format::date('2026-12-05', '%-d %b', $en), '5 Dec', 'date: zkratka mesice');
    is(Libs::Format::date('2026-12-05', '%b', $cs), 'prosince', 'date: jazyk bez zkratek pouzije cely nazev');
    is(Libs::Format::date('2026-12-05', '%Q %d', $cs), ' 05', 'date: neznama znacka se vynecha');
    is(Libs::Format::date('07:08', undef, $cs), '07:08', 'date: jen cas na vstupu');
    is(Libs::Format::date('7:08:30', '%H:%M:%S', $cs), '07:08:30', 'date: cas se sekundami');
    {
        local $ENV{'TZ'} = 'UTC';
        POSIX::tzset() if (eval { require POSIX; 1 });
        is(Libs::Format::date(0, 'datetime', $de),          '01.01.1970 00:00', 'date: epocha 0');
        is(Libs::Format::date(1700000000, 'datetime', $de), '14.11.2023 22:13', 'date: epocha v pasmu procesu');
        is(Libs::Format::date('1700000000', '%S', $de),     '20',               'date: epocha jako retezec');
    }
    foreach my $bad (undef, '', 'vcera', '0000-00-00', '0000-00-00 00:00:00', '2026-13-01', '2026-00-10', '2026-01-32', '2026-01-01 25:00', '2026-01-01 10:61', '27.12.2026', '<script>', ['x'], '-5', '25:00') {
        is(Libs::Format::date($bad, 'date', $cs), '', 'date: prazdna, nulova nebo neplatna hodnota -> prazdny retezec');
    }

    # plural
    my @cs = ('%d polozka', '%d polozky', '%d polozek');
    my %expect = (0 => 2, 1 => 0, 2 => 1, 3 => 1, 4 => 1, 5 => 2, 11 => 2, 12 => 2, 21 => 2, 22 => 2, 100 => 2, 1.5 => 1, '2.0' => 1, -1 => 0, -3 => 1);
    foreach my $n (sort { $a <=> $b } keys %expect) {
        is(Libs::Format::plural_index($n, 'cs'), $expect{$n}, "plural_index: cs $n");
    }
    is(Libs::Format::plural_index(1, 'sk'), 0, 'plural_index: sk 1');
    is(Libs::Format::plural_index(3, 'sk'), 1, 'plural_index: sk 3');
    is(Libs::Format::plural_index(9, 'sk'), 2, 'plural_index: sk 9');
    my %pl = (1 => 0, 2 => 1, 4 => 1, 5 => 2, 12 => 2, 13 => 2, 14 => 2, 22 => 1, 24 => 1, 25 => 2, 112 => 2, 122 => 1, 0 => 2, 1.5 => 2);
    foreach my $n (sort { $a <=> $b } keys %pl) {
        is(Libs::Format::plural_index($n, 'pl'), $pl{$n}, "plural_index: pl $n");
    }
    foreach my $code ('en', 'de', 'xx', undef, 'en-GB') {
        is(Libs::Format::plural_index(1, $code), 0, 'plural_index: ostatni jazyky 1 -> 0');
        is(Libs::Format::plural_index(0, $code), 1, 'plural_index: ostatni jazyky 0 -> 1');
        is(Libs::Format::plural_index(2, $code), 1, 'plural_index: ostatni jazyky 2 -> 1');
        is(Libs::Format::plural_index(1.5, $code), 1, 'plural_index: ostatni jazyky 1.5 -> 1');
    }
    is(Libs::Format::plural_index('abc', 'cs'), 2, 'plural_index: text se bere jako 0');

    is(Libs::Format::plural(1, \@cs, $cs), '1 polozka', 'plural: cs 1');
    is(Libs::Format::plural(3, \@cs, $cs), '3 polozky', 'plural: cs 3');
    is(Libs::Format::plural(5, \@cs, $cs), '5 polozek', 'plural: cs 5');
    is(Libs::Format::plural(1500, \@cs, $cs), "1${NBSP}500 polozek", 'plural: cislo se formatuje podle zvyklosti');
    is(Libs::Format::plural(1.5, \@cs, $cs), '1,5 polozky', 'plural: desetinne cislo');
    is(Libs::Format::plural(2, ['%d item', '%d items'], $en), '2 items', 'plural: en');
    is(Libs::Format::plural(1, ['%d item', '%d items'], $en), '1 item', 'plural: en 1');
    is(Libs::Format::plural(5, ['jedna', 'vice'], $cs), 'vice', 'plural: chybejici tvar = posledni');
    is(Libs::Format::plural(5, 'jen jeden tvar: %d', $cs), 'jen jeden tvar: 5', 'plural: jeden retezec');
    is(Libs::Format::plural(5, ['%s ks, 100 %% (%d)'], $cs), '5 ks, 100 % (5)', 'plural: %s a %%');
    is(Libs::Format::plural(5, [], $cs),    '', 'plural: bez tvaru');
    is(Libs::Format::plural(5, undef, $cs), '', 'plural: undef');
    is(Libs::Format::plural(5, [undef, ['x']], $cs), '', 'plural: neplatne tvary');

    # paginate
    is_deeply(
        Libs::Format::paginate(total => 195, per_page => 10, page => 10),
        {page => 10, pages => 20, per_page => 10, total => 195, offset => 90, limit => 10, first => 91, last => 100, prev => 9, next => 11, list => [1, undef, 8, 9, 10, 11, 12, undef, 20]},
        'paginate: prostredni strana'
    );
    is_deeply(Libs::Format::paginate(total => 95, per_page => 10, page => 5)->{'list'},  [1, 2, 3, 4, 5, 6, 7, undef, 10], 'paginate: mezera jedne strany se vypise cislem (strana 2)');
    is_deeply(Libs::Format::paginate(total => 95, per_page => 10, page => 6)->{'list'},  [1, undef, 4, 5, 6, 7, 8, 9, 10], '... i na konci (strana 9)');
    is_deeply(Libs::Format::paginate(total => 95, per_page => 10, page => 1)->{'list'},  [1, 2, 3, undef, 10], 'paginate: prvni strana');
    is_deeply(Libs::Format::paginate(total => 95, per_page => 10, page => 10)->{'list'}, [1, undef, 8, 9, 10], 'paginate: posledni strana');
    is_deeply(Libs::Format::paginate(total => 95, per_page => 10, page => 4)->{'list'},  [1, 2, 3, 4, 5, 6, undef, 10], 'paginate: okoli navazuje na prvni stranu');
    is_deeply(Libs::Format::paginate(total => 95, per_page => 10, page => 7)->{'list'},  [1, undef, 5, 6, 7, 8, 9, 10], 'paginate: okoli navazuje na posledni stranu');
    is_deeply(Libs::Format::paginate(total => 50, per_page => 10, page => 3)->{'list'},  [1, 2, 3, 4, 5], 'paginate: malo stran bez mezer');
    is_deeply(Libs::Format::paginate(total => 95, per_page => 10, page => 5, window => 0)->{'list'}, [1, undef, 5, undef, 10], 'paginate: window 0');
    is_deeply(Libs::Format::paginate(total => 950, per_page => 10, page => 50, window => 1)->{'list'}, [1, undef, 49, 50, 51, undef, 95], 'paginate: window 1');

    my $p = Libs::Format::paginate(total => 95, per_page => 10, page => 10);
    is_deeply([@{$p}{qw(offset first last prev next)}], [90, 91, 95, 9, undef], 'paginate: posledni neuplna strana');
    $p = Libs::Format::paginate(total => 0, per_page => 10, page => 3);
    is_deeply($p, {page => 1, pages => 1, per_page => 10, total => 0, offset => 0, limit => 10, first => 0, last => 0, prev => undef, next => undef, list => [1]}, 'paginate: prazdny seznam');
    $p = Libs::Format::paginate(total => 10, per_page => 10, page => 1);
    is($p->{'pages'}, 1, 'paginate: presne jedna strana');
    $p = Libs::Format::paginate(total => 11, per_page => 10, page => 2);
    is_deeply([@{$p}{qw(pages offset first last)}], [2, 10, 11, 11], 'paginate: jedna polozka na druhe strane');
    foreach my $bad ('abc', -3, 0, '', undef, '1e9', '3; DROP', ['x'], 3.7) {
        is(Libs::Format::paginate(total => 95, per_page => 10, page => $bad)->{'page'}, 1, 'paginate: neplatna strana z requestu = 1');
    }
    is(Libs::Format::paginate(total => 95, per_page => 10, page => 999)->{'page'}, 10, 'paginate: strana za koncem se orizne');
    is(Libs::Format::paginate(total => 95, per_page => 10, page => ' 3 ')->{'page'}, 3, 'paginate: mezery okolo cisla');
    is(Libs::Format::paginate(total => 95)->{'per_page'}, 20, 'paginate: vychozi 20 na stranu');
    foreach my $bad ('abc', 0, -5, undef) {
        is(Libs::Format::paginate(total => 95, per_page => $bad)->{'per_page'}, 20, 'paginate: neplatny pocet na stranu = 20');
    }
    is(Libs::Format::paginate(total => 95, per_page => 5000)->{'per_page'}, 1000, 'paginate: nejvys 1000 na stranu');
    is(Libs::Format::paginate(total => 95, per_page => 500, max_per_page => 50)->{'per_page'}, 50, 'paginate: vlastni strop max_per_page');
    is(Libs::Format::paginate(total => -5)->{'total'}, 0, 'paginate: zaporny pocet = 0');

    is_deeply(Libs::Format::pager_labels('en'), {nav => 'Pagination', prev => 'Previous', next => 'Next', page => 'Page'}, 'pager_labels: en');
    is(Libs::Format::pager_labels('cs')->{'next'}, "Dal\xc5\xa1\xc3\xad", 'pager_labels: cs');
    is(Libs::Format::pager_labels('xx')->{'next'}, 'Next', 'pager_labels: neznamy jazyk = en');
}

# =====================================================================================================
# Engine v procesu testu
# =====================================================================================================
my $E = PWE::TestEnv->boot(app => $WEB, core => $ROOT, logout => 'ramdisk/engine.log', loglevel => 3, keep_ramdisk => 1);
my ($U, $C, $W, $P) = @{$E}{qw(USER CONF WEB PAGES)};
my $LOGFILE = "${WEB}ramdisk/engine.log";

sub logtail { my $from = shift; return substr(PWE::TestWeb::slurp($LOGFILE), $from); }
sub loglen  { return length(PWE::TestWeb::slurp($LOGFILE)); }

# Request v danem jazyce; $code se vola uprostred requestu a jeho vysledek se vraci.
sub in_lang {
    my ($lang, $code, %env) = @_;
    PWE::TestEnv::request($E, page => 'fm', func => 'default', env => \%env);
    $U->setLanguage($lang) if (defined($lang));
    my @r = $code->();
    PWE::TestEnv::finish($E);
    return (wantarray ? @r : $r[0]);
}

# =====================================================================================================
# B. metody $WEB
# =====================================================================================================
{
    is(in_lang('CZE', sub { $W->formatNumber(1234.5, 2) }), "1${NBSP}234,50", 'formatNumber: jazyk requestu CZE');
    is(in_lang('EN',  sub { $W->formatNumber(1234.5, 2) }), '1,234.50',        'formatNumber: jazyk requestu EN');
    is(in_lang('DE',  sub { $W->formatNumber(1234.5, 2) }), '1.234,50',        'formatNumber: jazyk requestu DE');
    is(in_lang(undef, sub { $W->formatNumber(1234.5, 2) }), "1${NBSP}234,50", 'formatNumber: bez volby plati vychozi jazyk webu');
    is(in_lang('CZE', sub { $W->formatNumber(1234.5, 2, lang => 'EN') }), '1,234.50', 'formatNumber: volba lang');
    is(in_lang('CZE', sub { $W->formatNumber('abc') }), '', 'formatNumber: text -> prazdny retezec');

    is(in_lang('CZE', sub { $W->formatMoney(1234.5, 'CZK') }), "1${NBSP}234,50${NBSP}$KC", 'formatMoney: CZE');
    is(in_lang('EN',  sub { $W->formatMoney(1234.5, 'EUR') }), "${EUR}1,234.50", 'formatMoney: EN');
    is(in_lang('CZE', sub { $W->formatMoney(1234.5, 'EUR', lang => 'DE', decimals => 0) }), "1.235${NBSP}$EUR", 'formatMoney: volby lang a decimals');
    is(in_lang('CZE', sub { $W->formatMoney(1234.5) }), "1${NBSP}234,50", 'formatMoney: bez meny a bez http.currency jen cislo');
    $C->{'http'}->{'currency'} = 'EUR';
    is(in_lang('CZE', sub { $W->formatMoney(1234.5) }), "1${NBSP}234,50${NBSP}$EUR", 'formatMoney: vychozi mena z conf http.currency');
    is(in_lang('CZE', sub { $W->formatMoney(1234.5, 'CZK') }), "1${NBSP}234,50${NBSP}$KC", '... zadana mena ma prednost');
    $C->{'http'}->{'currency'} = undef;

    is(in_lang('CZE', sub { $W->formatDate('2026-03-05 07:08:09', 'datetime') }), '5. 3. 2026 07:08', 'formatDate: CZE');
    is(in_lang('EN',  sub { $W->formatDate('2026-03-05') }), '5 March 2026', 'formatDate: EN');
    is(in_lang('CZE', sub { $W->formatDate('2026-03-05', 'date', lang => 'DE') }), '05.03.2026', 'formatDate: volba lang');
    is(in_lang('CZE', sub { $W->formatDate('nesmysl') }), '', 'formatDate: neplatna hodnota');

    is(in_lang('CZE', sub { $W->plural(3, ['%d kus', '%d kusy', '%d kusu']) }), '3 kusy', 'plural: CZE');
    is(in_lang('SK',  sub { $W->plural(7, ['%d kus', '%d kusy', '%d kusov']) }), '7 kusov', 'plural: SK');
    is(in_lang('EN',  sub { $W->plural(3, ['%d piece', '%d pieces']) }), '3 pieces', 'plural: EN');
    is(in_lang('EN',  sub { $W->plural(3, ['%d kus', '%d kusy', '%d kusu'], lang => 'CZE') }), '3 kusy', 'plural: volba lang');

    # conf http.locale: podle jazyka enginu i podle kodu
    $C->{'http'}->{'locale'} = {CZE => {thousands => '.', date => '%d/%m/%Y', currency => {CZK => '%s,- Kc'}}, en => {decimal => ';'}};
    is(in_lang('CZE', sub { $W->formatNumber(1234.5, 2) }), '1.234,50', 'http.locale: oddelovac pro jazyk CZE');
    is(in_lang('CZE', sub { $W->formatDate('2026-03-05') }), '05/03/2026', 'http.locale: format data');
    is(in_lang('CZE', sub { $W->formatMoney(5, 'CZK') }), '5,00,- Kc', 'http.locale: vzor meny');
    is(in_lang('CZE', sub { $W->formatMoney(5, 'EUR') }), "5,00${NBSP}$EUR", 'http.locale: ostatni meny zustavaji vestavene');
    is(in_lang('EN',  sub { $W->formatNumber(1234.5, 2) }), '1,234;50', 'http.locale: klic podle kodu jazyka (en)');
    is(in_lang('DE',  sub { $W->formatNumber(1234.5, 2) }), '1.234,50', 'http.locale: jazyk bez zmen ma vestavene zvyklosti');
    $C->{'http'}->{'locale'} = 'neni hash';
    is(in_lang('CZE', sub { $W->formatNumber(1234.5, 2) }), "1${NBSP}234,50", 'http.locale: neplatna hodnota se ignoruje');
    $C->{'http'}->{'locale'} = undef;

    # http.lang_codes urcuje kod jazyka
    $C->{'http'}->{'lang_codes'} = {EN => 'de-AT'};
    is(in_lang('EN', sub { $W->formatNumber(1234.5, 2) }), '1.234,50', 'formatNumber: kod jazyka z http.lang_codes');
    delete $C->{'http'}->{'lang_codes'};
}

# =====================================================================================================
# C. filtry sablon
# =====================================================================================================
{
    my $t = sub { my ($lang, $tmpl, %vars) = @_; return in_lang($lang, sub { $W->genTmpl(\$tmpl, %vars) }); };

    is($t->('CZE', '[% n | number %]', n => 1234567), "1${NBSP}234${NBSP}567", 'filtr number: CZE');
    is($t->('EN',  '[% n | number(2) %]', n => 1234.5), '1,234.50', 'filtr number s poctem mist: EN');
    is($t->('CZE', '[% n | number %]', n => '<script>alert(1)</script>'), '', 'filtr number: text z requestu se nevypise');
    is($t->('CZE', '[% n | money("CZK") %]', n => 1234.5), "1${NBSP}234,50${NBSP}$KC", 'filtr money: CZE');
    is($t->('EN',  '[% n | money("EUR", 0) %]', n => 1234.5), "${EUR}1,235", 'filtr money s poctem mist: EN');
    is($t->('CZE', '[% n | money %]', n => 5), '5,00', 'filtr money bez meny');
    is($t->('CZE', '[% n | money(c) %]', n => 5, c => '"><script>'), '5,00', 'filtr money: neplatny kod meny z dat se nevypise');
    is($t->('CZE', '[% d | date %]', d => '2026-03-05 10:20:30'), '5. 3. 2026', 'filtr date: CZE');
    is($t->('DE',  '[% d | date("datetime") %]', d => '2026-03-05 10:20:30'), '05.03.2026 10:20', 'filtr date s formatem: DE');
    is($t->('CZE', '[% d | date("%Y") %]', d => '2026-03-05'), '2026', 'filtr date s vlastnim vzorem');
    is($t->('CZE', '[% d | date %]', d => '<b>x</b>'), '', 'filtr date: neplatna hodnota se nevypise');
    is($t->('CZE', '[% d | date %]|[% n | number %]|[% n | money("CZK") %]', d => undef, n => undef), '||', 'filtry: nedefinovana hodnota = prazdny retezec');

    is($t->('CZE', '[% pwe.plural(n, forms) %]', n => 4, forms => ['%d kus', '%d kusy', '%d kusu']), '4 kusy', 'pwe.plural: CZE');
    is($t->('EN',  '[% pwe.plural(n, forms) %]', n => 4, forms => ['%d piece', '%d pieces']), '4 pieces', 'pwe.plural: EN');
    my $rb = '[% PROCESS templates/resource_bundle.tmpl %]';
    is($t->('CZE', $rb . '[% pwe.plural(5, rb.fm.items) %]'), "5 polo\xc5\xbeek", 'pwe.plural: tvary z resource bundlu stranky');
    is($t->('EN',  $rb . '[% pwe.plural(5, rb.fm.items) %]'), '5 items', '... v jazyce requestu');
    is($t->('CZE', $rb . '[% pwe.rb("fm.saved", nazev = n) | html %]', n => '<b>'), "Ulo\xc5\xbeeno: &lt;b&gt; (&lt;b&gt;), %{jine}", 'pwe.rb: text s hodnotami a filtrem html');

    # stejny objekt sablon slouzi dalsimu requestu v jinem jazyce
    is($t->('CZE', '[% n | number(1) %]', n => 2.5), '2,5', 'filtry: jazyk se bere z kazdeho requestu znovu (CZE)');
    is($t->('EN',  '[% n | number(1) %]', n => 2.5), '2.5', '... (EN)');
}

# =====================================================================================================
# D. $WEB->paginate a templates/pagination.html
# =====================================================================================================
{
    my $pager = in_lang('CZE', sub { $W->paginate(total => 195, per_page => 10, page => 10) });
    is($pager->{'pages'}, 20, 'paginate: metoda $WEB');
    is_deeply($pager->{'labels'}, Libs::Format::pager_labels('cs'), '... s texty ovladacich prvku v jazyce requestu');
    is(in_lang('EN', sub { $W->paginate(total => 95) })->{'labels'}->{'next'}, 'Next', '... EN');

    my $html = in_lang('CZE', sub { $W->genTmpl('templates/pagination.html', pager => $W->paginate(total => 195, per_page => 10, page => 10), param => 'strana', args => {page => 'katalog', kategorie => 'a b&c'}) });
    like($html, qr{<nav aria-label="Str\xc3\xa1nkov\xc3\xa1n\xc3\xad">}, 'sablona: nav s popiskem v jazyce requestu');
    like($html, qr{<ul class="pagination">}, 'sablona: seznam Bootstrap 5');
    like($html, qr{<li class="page-item active" aria-current="page"><span class="page-link">10</span></li>}, 'sablona: aktualni strana');
    like($html, qr{<a class="page-link" href="pwe\.fcgi\?page=katalog&amp;kategorie=a%20b%26c&amp;strana=8">8</a>}, 'sablona: odkaz pres pwe.url se zakodovanymi parametry');
    like($html, qr{rel="prev" href="pwe\.fcgi\?page=katalog&amp;kategorie=a%20b%26c&amp;strana=9" aria-label="P\xc5\x99edchoz\xc3\xad"}, 'sablona: odkaz na predchozi stranu');
    like($html, qr{rel="next" href="pwe\.fcgi\?page=katalog&amp;kategorie=a%20b%26c&amp;strana=11"}, 'sablona: odkaz na dalsi stranu');
    is(scalar(() = $html =~ /&hellip;/g), 2, 'sablona: dve vynechana mista');
    is(scalar(() = $html =~ /<a class="page-link"/g), 8, 'sablona: odkazy na 6 stran + predchozi a dalsi');
    like($html, qr{strana=20">20</a>}, 'sablona: posledni strana');
    like($html, qr{strana=1">1</a>},   'sablona: prvni strana');

    $html = in_lang('EN', sub { $W->genTmpl('templates/pagination.html', pager => $W->paginate(total => 30, per_page => 10, page => 1), args => {page => 'x'}, class => 'justify-content-center') });
    like($html, qr{<nav aria-label="Pagination">}, 'sablona: EN');
    like($html, qr{<ul class="pagination justify-content-center">}, 'sablona: volba class');
    like($html, qr{<li class="page-item disabled"><span class="page-link" aria-hidden="true">&laquo;</span></li>}, 'sablona: na prvni strane neni odkaz zpet');
    like($html, qr{page=x&amp;p=2">2</a>}, 'sablona: vychozi nazev parametru "p"');
    $html = in_lang('EN', sub { $W->genTmpl('templates/pagination.html', pager => $W->paginate(total => 30, per_page => 10, page => 3), args => {page => 'x'}) });
    like($html, qr{<li class="page-item disabled"><span class="page-link" aria-hidden="true">&raquo;</span></li>}, 'sablona: na posledni strane neni odkaz dal');

    $html = in_lang('CZE', sub { $W->genTmpl('templates/pagination.html', pager => $W->paginate(total => 5, per_page => 10, page => 1), args => {page => 'x'}) });
    unlike($html, qr/<nav/, 'sablona: jedna strana = zadny vystup');
    $html = in_lang('CZE', sub { $W->genTmpl('templates/pagination.html', args => {page => 'x'}) });
    unlike($html, qr/<nav/, 'sablona: bez pager zadny vystup');

    $html = in_lang('CZE', sub { $W->genTmpl('templates/pagination.html', pager => $W->paginate(total => 30, per_page => 10, page => 2), args => {page => 'x', q => '"><script>alert(1)</script>'}) });
    unlike($html, qr/<script>/, 'sablona: hodnota parametru se do stranky nedostane neescapovana');
    like($html, qr{q=%22%3E%3Cscript%3E}, '... je zakodovana v adrese');
    $html = in_lang('CZE', sub { $W->genTmpl('templates/pagination.html', pager => $W->paginate(total => 30, per_page => 10, page => 2), rb => {pagination => {nav => 'Strany <b>', prev => 'Zpet', next => 'Dal'}}, args => {page => 'x'}) });
    like($html, qr{<nav aria-label="Strany &lt;b&gt;">}, 'sablona: vlastni texty z rb.pagination (escapovane)');
    like($html, qr{aria-label="Zpet"}, '... i pro odkaz zpet');
}

# =====================================================================================================
# E. $WEB->rb
# =====================================================================================================
{
    is(in_lang('CZE', sub { $W->rb('fm.title') }), 'T41', 'rb: text stranky');
    is(in_lang('CZE', sub { $W->rb('fm.saved', nazev => 'Koupit <b>', jine => 5) }), "Ulo\xc5\xbeeno: Koupit <b> (Koupit <b>), 5", 'rb: mista %{...} nahradi hodnotami (bez escapovani)');
    is(in_lang('EN',  sub { $W->rb('fm.saved', nazev => 'x') }), 'Saved: x (x), %{jine}', 'rb: jazyk requestu; misto bez hodnoty zustava');
    is(in_lang('EN',  sub { $W->rb('fm.only_cz') }), 'jen cesky', 'rb: chybejici text v jazyce requestu se vezme z vychoziho jazyka');
    is(in_lang('CZE', sub { $W->rb('fm.saved', nazev => undef, jine => ['x']) }), "Ulo\xc5\xbeeno: %{nazev} (%{nazev}), %{jine}", 'rb: undef a reference se nedosazuji');
    is(in_lang('CZE', sub { $W->rb('fm.saved', {nazev => 'z hashe'}) }), "Ulo\xc5\xbeeno: z hashe (z hashe), %{jine}", 'rb: hodnoty v hashi (volani ze sablony)');

    my $forms = in_lang('CZE', sub { $W->rb('fm.items') });
    is_deeply($forms, ["%d polo\xc5\xbeka", "%d polo\xc5\xbeky", "%d polo\xc5\xbeek"], 'rb: pole tvaru mnozneho cisla');
    push(@{$forms}, 'zmena');
    is(scalar(@{in_lang('CZE', sub { $W->rb('fm.items') })}), 3, 'rb: vraci kopii pole (zmena se neprojevi v cache textu)');
    is(in_lang('CZE', sub { $W->plural(2, $W->rb('fm.items')) }), "2 polo\xc5\xbeky", 'rb + plural');

    my $from = loglen();
    foreach my $key ('fm.neni', 'neni.vubec', 'fm', '', 'fm.title.hloubeji') {
        is(in_lang('CZE', sub { $W->rb($key) }), "[$key]", "rb: chybejici klic '$key' -> [klic]");
    }
    is(in_lang('CZE', sub { $W->rb(undef) }), '[]', 'rb: undef');
    unlike(logtail($from), qr/rb: chybi klic/, 'rb: mimo vyvojovy rezim se chybejici klic neloguje');
    $C->{'pwe'}->{'development'} = 1;
    $from = loglen();
    in_lang('CZE', sub { $W->rb('fm.neni') });
    like(logtail($from), qr/\[W\][^\n]*rb: chybi klic fm\.neni \(stranka fm\)/, 'rb: ve vyvojovem rezimu varovani v logu');
    $C->{'pwe'}->{'development'} = 0;

    is(in_lang('CZE', sub { $W->genTmpl(\'[% pwe.rb("fm.saved", nazev = n) | html %]', n => '<b>') }), "Ulo\xc5\xbeeno: &lt;b&gt; (&lt;b&gt;), %{jine}", 'pwe.rb: ze sablony s filtrem html');

    # v jednom requestu se texty vyhodnoti jednou, v dalsim requestu v jinem jazyce znovu
    my @both = in_lang('CZE', sub { my $a = $W->rb('fm.saved', nazev => 1); $U->setLanguage('EN'); return ($a, $W->rb('fm.saved', nazev => 1)); });
    is_deeply(\@both, ["Ulo\xc5\xbeeno: 1 (1), %{jine}", 'Saved: 1 (1), %{jine}'], 'rb: zmena jazyka uprostred requestu se projevi');
}

# =====================================================================================================
# F. jazyk podle Accept-Language
# =====================================================================================================
{
    my $d = sub { my ($h) = @_; return in_lang(undef, sub { $W->detectLanguage($h) }); };

    is($d->('en'),                         'EN',  'detectLanguage: en');
    is($d->('en-US,en;q=0.9,cs;q=0.8'),    'EN',  'detectLanguage: kod s oblasti');
    is($d->('cs-CZ,cs;q=0.9,en;q=0.8'),    'CZE', 'detectLanguage: cs -> CZE');
    is($d->('fr-FR,fr;q=0.9,de;q=0.7,en;q=0.8'), 'EN', 'detectLanguage: poradi podle vah q');
    is($d->('fr;q=0.9, sk;q=0.9, de;q=0.9'), 'SK', 'detectLanguage: pri stejne vaze poradi v hlavicce');
    is($d->('de;q=0, en;q=0.1'),           'EN',  'detectLanguage: q=0 znamena "nechci"');
    is($d->(' DE '),                       'DE',  'detectLanguage: velka pismena a mezery');
    is($d->('*'),                          undef, 'detectLanguage: hvezdicka');
    is($d->('fr,es;q=0.5'),                undef, 'detectLanguage: zadny jazyk webu');
    is($d->(''),                           undef, 'detectLanguage: prazdna hlavicka');
    is($d->('en;q=abc, de;q=2, sk;q=1.0'), 'SK',  'detectLanguage: neplatna vaha polozku vyradi');
    is($d->("en\r\nX: 1"),                 undef, 'detectLanguage: ridici znaky');
    is($d->('en,' x 400),                  undef, 'detectLanguage: prilis dlouha hlavicka se ignoruje');
    is(in_lang(undef, sub { $W->detectLanguage() }, HTTP_ACCEPT_LANGUAGE => 'de-DE,de;q=0.9'), 'DE', 'detectLanguage: bez argumentu cte hlavicku requestu');
    is(in_lang(undef, sub { $W->detectLanguage() }), undef, 'detectLanguage: request bez hlavicky');
    $C->{'http'}->{'lang_codes'} = {EN => 'en-GB', CZE => 'cs'};
    is($d->('en-US'), 'EN', 'detectLanguage: kod z http.lang_codes (en-GB) se porovnava podle jazyka');
    delete $C->{'http'}->{'lang_codes'};

    # Libs::User: odhadnuty jazyk a zvoleny jazyk
    PWE::TestEnv::request($E, page => 'fm', func => 'default');
    is($U->isLanguageSet(), 0, 'isLanguageSet: novy request bez volby');
    is($U->setDetectedLanguage('EN'), 1, 'setDetectedLanguage: nastavi jazyk requestu');
    is($U->getValue('language', undef, ''), 'EN', '... getValue vraci odhadnuty jazyk');
    is($U->isLanguageSet(), 0, '... ale volba to neni');
    is($U->exportUserData()->{'language'}, 'CZE', '... a do opts se uklada vychozi jazyk');
    is($U->setDetectedLanguage('XX'), 0, 'setDetectedLanguage: jazyk mimo http.languages se neprijme');
    is($U->setDetectedLanguage(undef), 0, 'setDetectedLanguage: undef');
    $U->setLanguage('DE');
    is($U->isLanguageSet(), 1, 'setLanguage: volba uzivatele');
    is($U->setDetectedLanguage('EN'), 0, 'setDetectedLanguage: volbu uzivatele neprepise');
    is($U->getValue('language', undef, ''), 'DE', '... jazyk zustava');
    is($U->exportUserData()->{'language'}, 'DE', '... a uklada se');
    PWE::TestEnv::finish($E);
    PWE::TestEnv::request($E, page => 'fm', func => 'default');
    is($U->isLanguageSet(), 0, 'isLanguageSet: dalsi request zacina bez volby');
    PWE::TestEnv::finish($E);
}

# cely engine
{
    my $cgi = sub {
        my (%o) = @_;
        my ($out, $err) = run_cgi($WEB, core => $ROOT, loglevel => 3, %o);
        return {%{parse_response($out)}, raw => $out, log => $err};
    };
    my $cookie = sub { my ($x) = @_; my ($c) = ($x->{'raw'} =~ /^Set-Cookie:\s*(PWE-T41=[^;\s]+)/mi); return $c; };
    my $files  = sub { my @f = grep { -f $_ } glob("${WEB}ramdisk/opts/*/*"); return scalar(@f); };
    my %on = (PWE_CONF_http_detect_language => 1);

    my $x = $cgi->(query => 'page=fm&func=lang', env => {HTTP_ACCEPT_LANGUAGE => 'en-US,en;q=0.9'});
    is($x->{'body'}, "lang=CZE set=0 money=1${NBSP}234,50${NBSP}$KC", 'CGI: bez http.detect_language plati vychozi jazyk');

    my $before = $files->();
    $x = $cgi->(query => 'page=fm&func=lang', env => {%on, HTTP_ACCEPT_LANGUAGE => 'en-US,en;q=0.9'});
    is($x->{'body'}, "lang=EN set=0 money=CZK${NBSP}1,234.50", 'CGI: http.detect_language vybere jazyk podle Accept-Language');
    is($files->(), $before, '... a nezaklada soubor opts (odhad se neuklada)');
    unlike($x->{'log'}, qr/\[E\]/, '... bez chyby v logu');
    my $sid = $cookie->($x);
    ok(defined($sid), '... odpoved nese cookie session');

    $x = $cgi->(query => 'page=fm&func=lang', cookie => $sid, env => {%on, HTTP_ACCEPT_LANGUAGE => 'de'});
    is($x->{'body'}, "lang=DE set=0 money=1.234,50${NBSP}CZK", 'CGI: dalsi request bez volby se odhaduje znovu');
    $x = $cgi->(query => 'page=fm&func=lang', cookie => $sid, env => {%on, HTTP_ACCEPT_LANGUAGE => 'fr,es'});
    like($x->{'body'}, qr/\Alang=CZE set=0/, 'CGI: jazyk, ktery web nema -> vychozi jazyk');
    $x = $cgi->(query => 'page=fm&func=lang', cookie => $sid, env => {%on});
    like($x->{'body'}, qr/\Alang=CZE set=0/, 'CGI: request bez hlavicky -> vychozi jazyk');

    # volba navstevnika ma prednost a uklada se, i kdyz je to vychozi jazyk
    $x = $cgi->(query => 'page=fm&func=setlang&l=CZE', env => {%on, HTTP_ACCEPT_LANGUAGE => 'en'});
    like($x->{'body'}, qr/\Alang=CZE set=1/, 'CGI: navstevnik zvolil vychozi jazyk');
    $sid = $cookie->($x);
    is($files->(), $before + 1, '... volba se ulozila do opts');
    $x = $cgi->(query => 'page=fm&func=lang', cookie => $sid, env => {%on, HTTP_ACCEPT_LANGUAGE => 'en'});
    like($x->{'body'}, qr/\Alang=CZE set=1/, 'CGI: zvoleny vychozi jazyk plati i v dalsim requestu (hlavicka ho neprebije)');

    $x = $cgi->(query => 'page=fm&func=setlang&l=DE', env => {%on, HTTP_ACCEPT_LANGUAGE => 'en'});
    $sid = $cookie->($x);
    $x = $cgi->(query => 'page=fm&func=lang', cookie => $sid, env => {%on, HTTP_ACCEPT_LANGUAGE => 'en'});
    like($x->{'body'}, qr/\Alang=DE set=1/, 'CGI: zvoleny jiny jazyk plati dal');
    $x = $cgi->(query => 'page=fm&func=lang', cookie => $sid, env => {HTTP_ACCEPT_LANGUAGE => 'en'});
    like($x->{'body'}, qr/\Alang=DE set=1/, 'CGI: ulozena volba plati i bez http.detect_language');

    # texty z Perlu v cele ceste requestu
    $x = $cgi->(query => 'page=fm&func=text&n=Seznam&c=3');
    is($x->{'body'}, "Ulo\xc5\xbeeno: Seznam (Seznam), %{jine}|3 polo\xc5\xbeky|[fm.neni]", 'CGI: $WEB->rb a $WEB->plural v akci stranky');
    $x = $cgi->(query => 'page=fm&func=text&n=List&c=1', env => {%on, HTTP_ACCEPT_LANGUAGE => 'en'});
    is($x->{'body'}, 'Saved: List (List), %{jine}|1 item|[fm.neni]', 'CGI: v jazyce odhadnutem z hlavicky');
    unlike($x->{'log'}, qr/rb: chybi klic/, 'CGI: mimo vyvojovy rezim bez varovani');
    $x = $cgi->(query => 'page=fm&func=text&n=x&c=1', env => {PWE_CONF_pwe_development => 1});
    like($x->{'log'}, qr/\[W\][^\n]*rb: chybi klic fm\.neni/, 'CGI: ve vyvojovem rezimu varovani na chybejici text');
}

done_testing();
