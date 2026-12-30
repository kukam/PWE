#!/usr/bin/env perl
# Libs::MyDBI::DAO - DAO nad mock spojenim: validace sloupcu, unikatnost, generovani SQL, flush, pool lock.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/lib";
use PWE::TestEnv;

# ---------------------------------------------------------------------------
# Mock DB spojeni (rozhrani Libs::MyDBI::DRIVER::*) a mock statement handle.
# ---------------------------------------------------------------------------
package MockSTH;
sub new { my ($c, $rows) = @_; return bless {rows => [@{$rows || []}]}, $c; }
sub fetchrow_array { my $r = shift @{$_[0]->{'rows'}}; return () unless ($r); return (ref($r) eq 'ARRAY' ? @{$r} : %{$r}); }
sub fetchrow_hashref { my $r = shift @{$_[0]->{'rows'}}; return ((ref($r) eq 'HASH') ? $r : undef); }
sub finish { 1 }

package MockDBC;
sub new { return bless {lock => 0, calls => [], rows => [], err => undef, errstr => undef, last_id => 42, update_rv => 1}, shift; }
sub setPoolLock { $_[0]->{'lock'} = ($_[1] ? 1 : 0); }
sub getPoolLock { $_[0]->{'lock'} }
sub select { my ($s, $q, $v) = @_; push(@{$s->{'calls'}}, ['SELECT', $q, [@{$v || []}]]); return MockSTH->new($s->{'rows'}); }
sub insert { my ($s, $q, $v) = @_; push(@{$s->{'calls'}}, ['INSERT', $q, [@{$v}]]); }
sub update { my ($s, $q, $v) = @_; push(@{$s->{'calls'}}, ['UPDATE', $q, [@{$v}]]); return $s->{'update_rv'}; }
sub delete { my ($s, $q, $v) = @_; push(@{$s->{'calls'}}, ['DELETE', $q, [@{$v}]]); }
sub command { my ($s, $q) = @_; push(@{$s->{'calls'}}, ['COMMAND', $q]); }
sub lastInsertID { $_[0]->{'last_id'} }
sub error { defined($_[0]->{'err'}) ? 1 : 0 }
sub getError { return {err => $_[0]->{'err'}, errstr => $_[0]->{'errstr'}, state => undef}; }
sub commit { push(@{$_[0]->{'calls'}}, ['COMMIT']); 1 }
sub rollback { push(@{$_[0]->{'calls'}}, ['ROLLBACK']); 1 }
sub disconnect { 1 }
sub last_call { $_[0]->{'calls'}->[-1] }
sub calls_of { my ($s, $t) = @_; return grep { $_->[0] eq $t } @{$s->{'calls'}}; }

package main;

my $E = PWE::TestEnv->core();
my ($LOG, $V) = @{$E}{qw(LOG VALIDATE)};
require Libs::MyDBI::DAO;

sub cols {
    return {
        id      => {COLUMN_PRIMARY => 1, COLUMN_TYPE => 'INT',       COLUMN_SIZE => 10,    COLUMN_NULLABLE => 0, COLUMN_DEF => undef,               COLUMN_UNSIGNED => 1, COLUMN_UNIQUE => 0},
        name    => {COLUMN_PRIMARY => 0, COLUMN_TYPE => 'VARCHAR',   COLUMN_SIZE => 5,     COLUMN_NULLABLE => 1, COLUMN_DEF => undef,               COLUMN_UNSIGNED => 0, COLUMN_UNIQUE => 1},
        active  => {COLUMN_PRIMARY => 0, COLUMN_TYPE => 'ENUM',      COLUMN_SIZE => 1,     COLUMN_NULLABLE => 0, COLUMN_DEF => 'f',                 COLUMN_UNSIGNED => 0, COLUMN_UNIQUE => 0, COLUMN_ENUM_VALUE => ['t', 'f']},
        flag    => {COLUMN_PRIMARY => 0, COLUMN_TYPE => 'TINYINT',   COLUMN_SIZE => 3,     COLUMN_NULLABLE => 1, COLUMN_DEF => '0',                 COLUMN_UNSIGNED => 1, COLUMN_UNIQUE => 0},
        price   => {COLUMN_PRIMARY => 0, COLUMN_TYPE => 'DECIMAL',   COLUMN_SIZE => 10,    COLUMN_NULLABLE => 1, COLUMN_DEF => undef,               COLUMN_UNSIGNED => 0, COLUMN_UNIQUE => 0},
        note    => {COLUMN_PRIMARY => 0, COLUMN_TYPE => 'TEXT',      COLUMN_SIZE => 65535, COLUMN_NULLABLE => 1, COLUMN_DEF => undef,               COLUMN_UNSIGNED => 0, COLUMN_UNIQUE => 0},
        isok    => {COLUMN_PRIMARY => 0, COLUMN_TYPE => 'boolean',   COLUMN_SIZE => 1,     COLUMN_NULLABLE => 1, COLUMN_DEF => undef,               COLUMN_UNSIGNED => 0, COLUMN_UNIQUE => 0},
        created => {COLUMN_PRIMARY => 0, COLUMN_TYPE => 'TIMESTAMP', COLUMN_SIZE => 19,    COLUMN_NULLABLE => 0, COLUMN_DEF => 'CURRENT_TIMESTAMP', COLUMN_UNSIGNED => 0, COLUMN_UNIQUE => 0},
        updated => {COLUMN_PRIMARY => 0, COLUMN_TYPE => 'TIMESTAMP', COLUMN_SIZE => 19,    COLUMN_NULLABLE => 1, COLUMN_DEF => undef,               COLUMN_UNSIGNED => 0, COLUMN_UNIQUE => 0},
    };
}

my $dbc = MockDBC->new;
my $D = Libs::MyDBI::DAO->new('mysql', $dbc, $LOG, $V, 'items', cols(), 1, 0);

is($dbc->getPoolLock(), 1, 'nesdileny DAO zamkne pool spojeni');
is($D->getTableName(), 'items', 'getTableName');
is($D->getPrimaryColumnName(), 'id', 'primarni sloupec detekovan');
is($D->getValue('id', 'unique'), 1, 'primarni sloupec je unique');
is_deeply([sort @{$D->getMethodList()}], [sort keys %{cols()}], 'getMethodList = sloupce');
ok($D->getRewrite(), 'TABLE je zapisovatelna');
ok($D->existsPublicMethodName('name'), 'existsPublicMethodName');
ok(!$D->existsPublicMethodName('nope'), 'existsPublicMethodName neexistujici');
ok($D->existsInternalMethodName('flush'), 'existsInternalMethodName detekuje interni metodu (regrese: spatny nazev paketu)');
ok(!$D->existsInternalMethodName('name'), 'existsInternalMethodName sloupec');
is($D->getValue('active', 'value'), 'f', 'vychozi hodnota z COLUMN_DEF');

{
    my $dbc2 = MockDBC->new;
    eval { Libs::MyDBI::DAO->new('mysql', $dbc2, $LOG, $V, 'bad', {flush => {COLUMN_TYPE => 'INT'}}, 1, 0) };
    like($@, qr/DAO ERROR/, 'sloupec pojmenovany jako interni metoda -> die');
}

# --- getter/setter pres AUTOLOAD + validace typu ------------------------------
$D->setChangeList({});
is($D->name('abc'), 'abc', 'setter vraci hodnotu');
is($D->name(), 'abc', 'getter');
is_deeply($D->getChangeList(), ['name'], 'changelist');
ok(!defined($D->name('toolong')), 'VARCHAR presah -> undef');
ok($D->error(), 'error() po neplatne hodnote');
like(join(' ', @{$D->getErrorList()}), qr/VARCHAR/, 'errorlist obsahuje typ');
is($D->name(), 'abc', 'puvodni hodnota zustala');
$D->setErrorList({});
ok(!$D->error(), 'setErrorList({}) vycisti chyby');

ok(!defined($D->active('x')), 'ENUM neplatna hodnota');
$D->setErrorList({});
is($D->active('t'), 't', 'ENUM platna hodnota');
ok(!defined($D->flag(300)), 'TINYINT 300 -> chyba (regrese is_sql_tinyint)');
$D->setErrorList({});
is($D->flag(5), 5, 'TINYINT 5 OK');
ok(!defined($D->price('abc')), 'DECIMAL text');
$D->setErrorList({});
is($D->price('12.50'), '12.50', 'DECIMAL OK');
is($D->isok('true'), 1, 'boolean true -> 1');
is($D->isok('f'), 0, 'boolean f -> 0');
ok(!defined($D->id('abc')), 'INT text');
$D->setErrorList({});
ok(!defined($D->id(-1)), 'INT unsigned zaporne');
$D->setErrorList({});
{
    my @w; local $SIG{__WARN__} = sub { push(@w, @_) };
    ok(!defined($D->nope('x')), 'neznamy sloupec -> undef');
}
is($D->name('NULL'), 'NULL', 'retezec NULL je u textoveho sloupce obycejna hodnota');
ok(!defined($D->name(undef)), 'undef u nullable sloupce projde');
ok(!$D->error(), 'bez chyby');
is(ref($D->getMirroredData()), 'HASH', 'getMirroredData');
is($D->getMirroredData()->{'active'}, 't', 'getMirroredData hodnota');

# --- INSERT dotaz ---------------------------------------------------------------
$D->clearAllMethod();
$D->setChangeList({});
# note/created: hodnota se musi nejdrive zmenit, prazdny retezec nad undef ani default nad defaultem neni zmena
$D->name('ab'); $D->active('t'); $D->flag(''); $D->note('x'); $D->note(''); $D->updated('NOW()'); $D->created('x'); $D->created('CURRENT_TIMESTAMP'); $D->price('1'); $D->price(\'NULL');
my ($q, $vals) = $D->createInsertQuery('tester');
like($q, qr{^/\* DAO:items tester \*/ INTO `items` \(}, 'INSERT prefix + backticks (mysql)');
my ($cols, $ph) = $q =~ /\((.*?)\) VALUES \((.*)\)$/;
my %pair; @pair{split(/, /, $cols)} = split(/, /, $ph);
is($pair{'`name`'},    '?',                 'INSERT bezna hodnota -> placeholder');
is($pair{'`active`'},  '?',                 'INSERT enum -> placeholder');
is($pair{'`flag`'},    '0',                 'INSERT prazdna hodnota s defaultem -> default');
is($pair{'`note`'},    'NULL',              'INSERT prazdna hodnota bez defaultu -> NULL');
is($pair{'`price`'},   'NULL',              'INSERT klicove slovo NULL zadane odkazem');
is($pair{'`updated`'}, 'NOW()',             'INSERT NOW()');
is($pair{'`created`'}, 'CURRENT_TIMESTAMP', 'INSERT CURRENT_TIMESTAMP');
is_deeply([sort @{$vals}], ['ab', 't'], 'INSERT bind hodnoty');

# --- UPDATE / DELETE dotaz ------------------------------------------------------
$D->setPrimaryValue(7);
($q, $vals) = $D->createUpdateQuery('tester');
like($q, qr{^/\* DAO:items tester \*/ `items` SET .* WHERE `id` = \?$}, 'UPDATE tvar');
is($vals->[-1], 7, 'UPDATE posledni bind = primarni klic');
like($q, qr/`updated` = NOW\(\)/, 'UPDATE NOW()');
like($q, qr/`note` = NULL/, 'UPDATE prazdna -> NULL');
like($q, qr/`flag` = \?/, 'UPDATE prazdna s defaultem -> placeholder');
($q, $vals) = $D->createDeleteQuery('t');
is($q, '/* DAO:items t */ FROM `items` WHERE `id` = ?', 'DELETE tvar');
is_deeply($vals, [7], 'DELETE bind');

# --- klicova slova SQL: jen z kodu, ne z hodnoty requestu ---------------------------------------
# regrese: retezce NULL, NOW(), CURRENT_TIMESTAMP se zapisovaly jako klicove slovo SQL v kazdem
# sloupci - hodnota z formulare tak ulozila NULL nebo aktualni cas tam, kde stranka cekala text
{
    my $K = Libs::MyDBI::DAO->new('mysql', MockDBC->new, $LOG, $V, 'items', cols(), 1, 1);
    my $pairs = sub {
        my ($query) = @_;
        my ($c, $p) = $query =~ /\((.*?)\) VALUES \((.*)\)$/;
        my %h; @h{split(/, /, $c)} = split(/, /, $p);
        return \%h;
    };

    $K->setChangeList({});
    is($K->name('NULL'), 'NULL', 'VARCHAR: retezec NULL setter prijme');
    is($K->note('NOW()'), 'NOW()', 'TEXT: retezec NOW() setter prijme');
    my ($kq, $kv) = $K->createInsertQuery('t');
    my $kp = $pairs->($kq);
    is($kp->{'`name`'}, '?', 'INSERT: retezec NULL ve sloupci VARCHAR je vazana hodnota');
    is($kp->{'`note`'}, '?', 'INSERT: retezec NOW() ve sloupci TEXT je vazana hodnota');
    is_deeply([sort @{$kv}], ['NOW()', 'NULL'], 'INSERT: oba retezce jdou do databaze jako text');

    foreach my $text ('CURRENT_TIMESTAMP', 'current_timestamp()') {
        $K->setChangeList({});
        $K->note($text);
        ($kq, $kv) = $K->createInsertQuery('t');
        is($pairs->($kq)->{'`note`'}, '?', "INSERT: retezec $text ve sloupci TEXT je vazana hodnota");
        is_deeply($kv, [$text], "INSERT: $text jde do databaze jako text");
    }

    $K->setPrimaryValue(7);
    $K->setChangeList({});
    $K->name('ab'); $K->name('NULL'); $K->note('x'); $K->note('NOW()');
    ($kq, $kv) = $K->createUpdateQuery('t');
    like($kq, qr/`name` = \?/, 'UPDATE: retezec NULL je vazana hodnota');
    like($kq, qr/`note` = \?/, 'UPDATE: retezec NOW() je vazana hodnota');
    unlike($kq, qr/= (?:NULL|NOW\(\))/, 'UPDATE: zadne klicove slovo z retezce');
    is_deeply([sort @{$kv}], ['7', 'NOW()', 'NULL'], 'UPDATE: retezce jsou mezi vazanymi hodnotami');

    # cislo: retezec NULL neni cislo (drive prosel a zapsal NULL - obesel povinny parametr)
    ok(!defined($K->price('NULL')), 'DECIMAL: retezec NULL setter odmitne');
    ok($K->error(), 'DECIMAL: retezec NULL = chyba validace');
    $K->setErrorList({});
    ok(!defined($K->flag('NULL')), 'TINYINT: retezec NULL setter odmitne');
    $K->setErrorList({});
    ok(!defined($K->isok('NULL')), 'boolean: retezec NULL setter odmitne');
    $K->setErrorList({});

    # klicove slovo zadane kodem = odkaz na skalar
    $K->setChangeList({});
    is($K->name(\'NULL'), 'NULL', 'odkaz \\NULL: setter vraci text klicoveho slova');
    is($K->name(), 'NULL', 'odkaz \\NULL: getter vraci text');
    is($K->note(\'NOW()'), 'NOW()', 'odkaz \\NOW(): setter prijme i u sloupce TEXT');
    $K->price('5'); $K->price(\'NULL');
    ok(!$K->error(), 'odkaz na klicove slovo neni chyba');
    ($kq, $kv) = $K->createUpdateQuery('t');
    like($kq, qr/`name` = NULL/,  'UPDATE: \\NULL se zapise jako klicove slovo');
    like($kq, qr/`note` = NOW\(\)/, 'UPDATE: \\NOW() se zapise jako klicove slovo');
    like($kq, qr/`price` = NULL/, 'UPDATE: \\NULL u cisla');
    is_deeply($kv, [7], 'UPDATE: klicova slova nejsou mezi vazanymi hodnotami');

    # stejny text jako retezec oznaceni rusi (a je to zmena)
    $K->setChangeList({});
    $K->name('NULL');
    is_deeply($K->getChangeList(), ['name'], 'retezec po odkazu se stejnym textem je zmena');
    ($kq, $kv) = $K->createUpdateQuery('t');
    like($kq, qr/`name` = \?/, 'retezec po odkazu: uz zase vazana hodnota');
    $K->setChangeList({});
    $K->name(\'NULL');
    is_deeply($K->getChangeList(), ['name'], 'odkaz po retezci se stejnym textem je zmena');

    # nezname klicove slovo, NULL do sloupce NOT NULL, jina reference
    $K->setErrorList({});
    ok(!defined($K->note(\'1; DROP TABLE items')), 'odkaz na jiny text nez klicove slovo setter odmitne');
    like(join(' ', @{$K->getErrorList()}), qr/unknown SQL keyword/, '... s chybou v errorlistu');
    $K->setErrorList({});
    ok(!defined($K->active(\'NULL')), '\\NULL do sloupce NOT NULL setter odmitne');
    like(join(' ', @{$K->getErrorList()}), qr/NULL in NOT NULL column/, '... s chybou v errorlistu');
    $K->setErrorList({});
    ok(!defined($K->note(sub { 1 })), 'odkaz na kod setter odmitne');
    $K->setErrorList({});
    ok(!defined($K->note(\\'NULL')), 'odkaz na odkaz setter odmitne');
    $K->setErrorList({});

    # datum a cas: retezec NOW() zustava klicovym slovem (text tam daty byt nemuze), NULL ne
    $K->setChangeList({});
    $K->updated('NOW()');
    ($kq, $kv) = $K->createUpdateQuery('t');
    like($kq, qr/`updated` = NOW\(\)/, 'TIMESTAMP: retezec NOW() je dal klicove slovo');
    $K->setChangeList({});
    $K->updated('x'); $K->updated('NULL');
    ($kq, $kv) = $K->createUpdateQuery('t');
    like($kq, qr/`updated` = \?/, 'TIMESTAMP: retezec NULL je vazana hodnota (databaze ho odmitne)');
    $K->setChangeList({});
    $K->updated(\'NULL');
    ($kq, $kv) = $K->createUpdateQuery('t');
    like($kq, qr/`updated` = NULL/, 'TIMESTAMP: \\NULL je klicove slovo');

    # vychozi hodnota ze schematu (CURRENT_TIMESTAMP) se zapise jako klicove slovo i po clearAllMethod
    my $N = Libs::MyDBI::DAO->new('mysql', MockDBC->new, $LOG, $V, 'items', cols(), 1, 1);
    ($kq, $kv) = $N->createInsertQuery('t');
    is($pairs->($kq)->{'`created`'}, 'CURRENT_TIMESTAMP', 'novy objekt: vychozi CURRENT_TIMESTAMP ze schematu je klicove slovo');
    $N->created('2026-01-01 00:00:00');
    $N->clearAllMethod();
    $N->name('ab');
    $N->created('x'); $N->clearAllMethod(); $N->created('x'); $N->created('CURRENT_TIMESTAMP');
    ($kq, $kv) = $N->createInsertQuery('t');
    is($pairs->($kq)->{'`created`'}, 'CURRENT_TIMESTAMP', 'TIMESTAMP: retezec CURRENT_TIMESTAMP je dal klicove slovo');

    # PostgreSQL: nazvy typu "character varying" a "timestamp with time zone"
    my %pc = (
        id      => {COLUMN_PRIMARY => 1, COLUMN_TYPE => 'integer',                  COLUMN_SIZE => 32,    COLUMN_NULLABLE => 0, COLUMN_DEF => undef},
        title   => {COLUMN_PRIMARY => 0, COLUMN_TYPE => 'character varying',        COLUMN_SIZE => 64,    COLUMN_NULLABLE => 1, COLUMN_DEF => undef},
        body    => {COLUMN_PRIMARY => 0, COLUMN_TYPE => 'text',                     COLUMN_SIZE => undef, COLUMN_NULLABLE => 1, COLUMN_DEF => undef},
        started => {COLUMN_PRIMARY => 0, COLUMN_TYPE => 'timestamp with time zone', COLUMN_SIZE => undef, COLUMN_NULLABLE => 1, COLUMN_DEF => undef},
        day     => {COLUMN_PRIMARY => 0, COLUMN_TYPE => 'date',                     COLUMN_SIZE => undef, COLUMN_NULLABLE => 1, COLUMN_DEF => undef},
    );
    my $P = Libs::MyDBI::DAO->new('postgres', MockDBC->new, $LOG, $V, 'notes', \%pc, 1, 1);
    $P->title('NULL'); $P->body('NOW()'); $P->started('NOW()'); $P->day('NOW()');
    ($kq, $kv) = $P->createInsertQuery('t');
    my $pp = $pairs->($kq);
    is($pp->{'title'},   '?',     'postgres: retezec NULL ve sloupci character varying je vazana hodnota');
    is($pp->{'body'},    '?',     'postgres: retezec NOW() ve sloupci text je vazana hodnota');
    is($pp->{'started'}, 'NOW()', 'postgres: retezec NOW() ve sloupci timestamp with time zone je klicove slovo');
    is($pp->{'day'},     'NOW()', 'postgres: retezec NOW() ve sloupci date je klicove slovo');
    is_deeply([sort @{$kv}], ['NOW()', 'NULL'], 'postgres: vazane hodnoty');
}

{
    my $DP = Libs::MyDBI::DAO->new('postgres', MockDBC->new, $LOG, $V, 'items', cols(), 1, 1);
    $DP->setChangeList({});
    $DP->name('x');
    my ($qp) = $DP->createInsertQuery('t');
    like($qp, qr/INTO items \(name\) VALUES \(\?\)/, 'postgres bez backticku');
}

# --- flush: INSERT ---------------------------------------------------------------
$D->clearAllMethod();
$D->setChangeList({});
$dbc->{'calls'} = [];
$D->name('zz');
my $id = $D->flush();
is($id, 42, 'flush INSERT vraci lastInsertID');
is($D->getPrimaryValue(), 42, 'primarni hodnota nastavena po INSERTu');
is($D->getRunDBMethod(), 'INSERT', 'getRunDBMethod');
is(scalar($dbc->calls_of('INSERT')), 1, 'jeden INSERT');
my @sel = $dbc->calls_of('SELECT');
is(scalar(@sel), 1, 'unikatni kontrola name pres SELECT');
like($sel[0]->[1], qr/CHECK FOR UNIQUE VALUE/, 'SELECT je unikatni kontrola');
$D->setChangeList({});
is($D->flush(), 42, 'flush bez zmen vraci primarni klic');

# --- flush: UPDATE ---------------------------------------------------------------
$dbc->{'calls'} = [];
$D->name('yy');
is($D->flush(), 42, 'flush UPDATE vraci primarni klic');
my @upd = $dbc->calls_of('UPDATE');
is(scalar(@upd), 1, 'jeden UPDATE');
like($upd[0]->[1], qr/WHERE `id` = \?/, 'UPDATE podle PK');
is($upd[0]->[2]->[-1], 42, 'UPDATE bind PK');
@sel = $dbc->calls_of('SELECT');
like($sel[0]->[1], qr/AND `id` != \?/, 'unikatni kontrola pri UPDATE vylucuje vlastni radek');

# --- unikatnost ------------------------------------------------------------------
$dbc->{'rows'} = [[1]];
$dbc->{'calls'} = [];
$D->name('dup');
ok(!defined($D->flush()), 'flush pri duplicite vraci undef');
ok($D->existsUniqueError(), 'existsUniqueError');
is(scalar($dbc->calls_of('UPDATE')), 0, 'zadny UPDATE pri duplicite');
$dbc->{'rows'} = [];
$D->setErrorList({});
$D->setUniqueCheckValue(0);
ok(!defined($D->getUniqueCheckValue()), 'setUniqueCheckValue(0)');
$dbc->{'rows'} = [[1]];
$dbc->{'calls'} = [];
$D->name('dup2');
is($D->flush(), 42, 'bez unikatni kontroly flush projde');
is(scalar($dbc->calls_of('SELECT')), 0, 'bez unikatni kontroly zadny SELECT');
$D->setUniqueCheckValue(1);
$dbc->{'rows'} = [];

# --- DELETE_ROW --------------------------------------------------------------------
$dbc->{'calls'} = [];
$D->DELETE_ROW();
is($dbc->last_call()->[0], 'DELETE', 'DELETE_ROW');
is($D->getRunDBMethod(), 'DELETE', 'getRunDBMethod DELETE');
$D->setPrimaryValue(undef);
$dbc->{'calls'} = [];
$D->DELETE_ROW();
is(scalar(@{$dbc->{'calls'}}), 0, 'DELETE_ROW bez PK nic neprovede');

# --- refreshTABLE ------------------------------------------------------------------
$dbc->{'rows'} = [{id => 9, name => 'load', active => 't', flag => 1, price => undef, note => 'n', isok => 1, created => '2024-01-01 00:00:00', updated => undef}];
$D->refreshTABLE('id = ?', [9]);
is($D->getPrimaryValue(), 9, 'refreshTABLE nastavi PK');
is($D->name(), 'load', 'refreshTABLE nacte hodnoty');
is_deeply($D->getChangeList(), [], 'po nacteni je changelist prazdny');
$dbc->{'rows'} = [];
$D->clearAllMethod();
ok(!defined($D->getPrimaryValue()), 'clearAllMethod vynuluje PK');
eval { $D->refreshTABLE('id = ?', [999]) };
ok(!$@, 'refreshTABLE bez vysledku nespadne') or diag($@);

# --- VIEW (rewrite = 0) ------------------------------------------------------------
{
    my $DV = Libs::MyDBI::DAO->new('mysql', MockDBC->new, $LOG, $V, 'v_items', cols(), 0, 1);
    $DV->setChangeList({});
    $DV->name('x');
    ok(!defined($DV->flush()), 'VIEW: flush -> undef');
    ok(!defined($DV->DELETE_ROW()), 'VIEW: DELETE_ROW -> undef');
}

# --- commit / rollback / logit / chyby DB -------------------------------------------
$dbc->{'calls'} = [];
$D->name('c');
$D->commit();
is($dbc->last_call()->[0], 'COMMIT', 'commit');
is_deeply($D->getChangeList(), [], "commit vycisti seznam zmen (regrese: drzena entita by pri dalsim flush znovu UPDATEovala)");
$D->name("r");
is_deeply($D->getChangeList(), ["name"], "po commitu se nove zmeny eviduji znovu");
$D->rollback();
is($dbc->last_call()->[0], 'ROLLBACK', 'rollback');
is_deeply($D->getChangeList(), [], 'rollback vycisti zmeny');
$D->name('l');
eval { $D->logit('test') };
ok(!$@, 'logit nespadne') or diag($@);
$dbc->{'err'} = 1054; $dbc->{'errstr'} = 'Unknown column';
ok($D->error(), 'chyba spojeni se propaguje');
like($D->getError()->{'errstr'}, qr/Unknown column/, 'getError errstr');
is(ref($D->getError()->{'items'}), 'ARRAY', 'getError obsahuje errorlist tabulky');
$dbc->{'err'} = undef; $dbc->{'errstr'} = undef;

# --- DESTROY a pool lock -----------------------------------------------------------
undef $D;
is($dbc->getPoolLock(), 0, 'DESTROY nesdileneho DAO uvolni pool lock');
{
    my $dbc3 = MockDBC->new;
    $dbc3->setPoolLock(1);
    { my $DS = Libs::MyDBI::DAO->new('mysql', $dbc3, $LOG, $V, 'items', cols(), 1, 1); }
    is($dbc3->getPoolLock(), 1, 'sdileny DAO lock nemeni');
}

# --- createDAO: plny pool -> DAO dostane sdilene spojeni 0 a NESMI ho pri zaniku odemknout (regrese) ---
{
    require Libs::MyDBI;
    my $M = Libs::MyDBI->new($E->{'CONF'}, $LOG, $V);
    my $p0 = MockDBC->new; $p0->setPoolLock(1);
    my $p1 = MockDBC->new; $p1->setPoolLock(1);
    $M->{'DBC'}->{'dbx'} = {0 => $p0, 1 => $p1};
    $M->{'dbdriver'}->{'dbx'} = 'mysql';
    my $F = $M->createDAO('dbx', 'items', {TABLE_TYPE => 'TABLE', TABLE_COLUMNS => cols()}, 0);
    ok($F, 'createDAO pri plnem poolu vrati DAO');
    is($F->{'is_share_dbpool'}, 1, 'DAO nad poolem 0 je oznacen jako sdileny');
    undef $F;
    is($p0->getPoolLock(), 1, 'zamek sdileneho spojeni 0 zustal po DESTROY zamceny');
    is($p1->getPoolLock(), 1, 'ostatni pooly beze zmeny');
    ok(!$M->createDAO('dbx', 'v', {TABLE_TYPE => 'WEIRD', TABLE_COLUMNS => {}}, 1), 'neznamy typ tabulky -> undef');
}

done_testing();
