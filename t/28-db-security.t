#!/usr/bin/env perl
# Regresni testy oprav databazove vrstvy z auditu 2026-11: stav spojeni mezi requesty
# (Libs::MyDBI::endRequest, ovladace, DAO), validace pres entity (Libs::Entities) a sluzba DBTable.
# Vse bez skutecne databaze - falesne DBI handle a ovladace jako v t/07-dao.t a t/10-drivers.t.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/lib";
use File::Temp ();
use PWE::TestEnv;

# ---------------------------------------------------------------------------------------------------
# Falesne objekty
# ---------------------------------------------------------------------------------------------------

# DBI statement handle: selze, kdyz text dotazu odpovida vzoru 'fail' sveho databazoveho handle.
package SecSTH;
sub new { my ($c, %a) = @_; return bless {rows => [], %a}, $c; }

sub execute {
    my ($s, @bind) = @_;
    my $dbh = $s->{'dbh'};
    $dbh->{'executed'}++;
    push(@{$dbh->{'binds'}}, [@bind]);
    $s->{'err'} = $s->{'errstr'} = $s->{'state'} = undef;
    if ($dbh->{'fail'} and ($s->{'sql'} =~ $dbh->{'fail'})) {
        ($s->{'err'}, $s->{'errstr'}, $s->{'state'}) = (7, 'ERROR:  column "nosuchcol" does not exist', '42703');
        return undef;
    }
    return 1;
}
sub err    { $_[0]->{'err'} }
sub errstr { $_[0]->{'errstr'} }
sub state  { $_[0]->{'state'} }
sub fetchrow_array { my $r = shift(@{$_[0]->{'rows'}}); return () unless ($r); return %{$r} unless (ref($r) eq 'ARRAY'); return (wantarray ? @{$r} : $r->[0]); }
sub fetchrow_hashref { my $r = shift(@{$_[0]->{'rows'}}); return ((ref($r) eq 'HASH') ? $r : undef); }
sub fetchall_hashref { my ($s, $key) = @_; my %h; foreach my $r (@{$s->{'rows'}}) { $h{$r->{$key}} = $r if ((ref($r) eq 'HASH') and defined($key)); } @{$s->{'rows'}} = (); return \%h; }
sub finish { 1 }

# DBI databazovy handle s cache pripravenych dotazu (CachedKids) jako skutecne DBI.
package SecDBH;
sub new { my ($c, %a) = @_; return bless {rolled => 0, committed => 0, prepared => 0, plain => 0, CachedKids => {}, binds => [], sql => [], %a}, $c; }
sub err    { $_[0]->{'err'} }
sub errstr { $_[0]->{'errstr'} }
sub state  { $_[0]->{'state'} }
sub rollback { $_[0]->{'rolled'}++;    1 }
sub commit   { $_[0]->{'committed'}++; 1 }
sub ping { 1 }
sub trace { 1 }
sub disconnect { 1 }
sub do { my ($s, $sql) = @_; push(@{$s->{'did'}}, $sql); 1 }

sub prepare_cached {
    my ($s, $sql) = @_;
    push(@{$s->{'sql'}}, $sql);
    unless ($s->{'CachedKids'}->{$sql}) {
        $s->{'prepared'}++;
        $s->{'CachedKids'}->{$sql} = SecSTH->new(dbh => $s, sql => $sql);
    }
    return $s->{'CachedKids'}->{$sql};
}
sub prepare { my ($s, $sql) = @_; $s->{'plain'}++; push(@{$s->{'sql'}}, $sql); return SecSTH->new(dbh => $s, sql => $sql); }

# DBI handle pro cteni metadat PostgreSQL (information_schema): radky podle textu dotazu.
package SecMetaDBH;
our @ISA = ('SecDBH');

# Omezeni sloupcu tabulky users: primarni klic (a cizi klic JINE tabulky, ktery na sloupec odkazuje),
# unikatni sloupec a slozene UNIQUE (provider, subject).
my %USAGE = (
    id       => ['users_pkey', 'orders_user_id_fkey'],
    email    => ['users_email_key'],
    provider => ['users_provider_subject_key'],
    subject  => ['users_provider_subject_key'],
);

sub prepare {
    my ($s, $sql) = @_;
    my $rows = [];
    if ($sql =~ /information_schema\.tables\b/) {
        $rows = [{table_name => 'users', table_type => 'BASE TABLE', table_schema => 'public'}];
    } elsif ($sql =~ /information_schema\.columns\b/) {
        $rows = [map { {column_name => $_, is_nullable => 'NO', column_default => undef, data_type => 'integer', character_maximum_length => undef, numeric_precision => 32} } qw(id email provider subject)];
    } elsif ($sql =~ /COUNT\(\*\) FROM information_schema\.constraint_column_usage\b.*constraint_name = '(\w+)'/) {
        $rows = [[scalar(grep { $_ eq $1 } map { @{$_} } values(%USAGE))]];
    } elsif ($sql =~ /information_schema\.constraint_column_usage\b/) {
        my ($column) = ($sql =~ /column_name = '(\w+)'/);
        $rows = [map { {constraint_name => $_} } @{$USAGE{$column}}];
    } elsif ($sql =~ /information_schema\.table_constraints\b/) {
        $rows = [['PRIMARY KEY']] if ($sql =~ /constraint_name = 'users_pkey'/);
        $rows = [['UNIQUE']]      if ($sql =~ /constraint_name = 'users_\w+_key'/);
    }
    return SecSTH->new(dbh => $s, sql => $sql, rows => $rows);
}

# Sberny log (rozhrani Libs::Log, ktere pouziva databazova vrstva).
package SecLog;
sub new { my ($c, %a) = @_; return bless {error => [], warning => [], info => [], debug => [], reports => [], level => 1, %a}, $c; }
sub error   { push(@{$_[0]->{'error'}},   $_[1]); }
sub warning { push(@{$_[0]->{'warning'}}, $_[1]); }
sub info    { push(@{$_[0]->{'info'}},    $_[1]); }
sub debug   { push(@{$_[0]->{'debug'}},   $_[1]); }
sub delay { 0 }
sub getLogLevel { return $_[0]->{'level'}; }
sub sendErrorReport { my $s = shift; push(@{$s->{'reports'}}, [@_]); 1 }
sub reset { my $s = shift; @{$s->{$_}} = () foreach (qw(error warning info debug reports)); }
sub all { my $s = shift; return join("\n", map { @{$s->{$_}} } qw(error warning info debug)); }

# Konfigurace z hashe (rozhrani Libs::Config::getValue).
package SecConf;
sub new { my ($c, %a) = @_; return bless {%a}, $c; }

sub getValue {
    my ($s, $sec, $key, $def) = @_;
    return (exists($s->{$sec}) ? $s->{$sec} : $def) unless (defined($key));
    return ((exists($s->{$sec}) and exists($s->{$sec}->{$key})) ? $s->{$sec}->{$key} : $def);
}

# Ovladac spojeni (rozhrani Libs::MyDBI::DRIVER::*) pro testy Libs::MyDBI a DAO: zaznamenava volani
# a vede stav transakce stejne jako skutecne ovladace (inTransaction/endRequest).
package SecDBC;
sub new { my ($c, %a) = @_; return bless {lock => 0, calls => [], rows => [], err => undef, errstr => undef, state => undef, last_id => 42, lid_calls => 0, txn => 0, ended => 0, %a}, $c; }
sub setPoolLock { $_[0]->{'lock'} = ($_[1] ? 1 : 0); }
sub getPoolLock { $_[0]->{'lock'} }
sub select { my ($s, $q, $v) = @_; push(@{$s->{'calls'}}, ['SELECT', $q, [@{$v || []}]]); return SecSTH->new(rows => [@{$s->{'rows'}}]); }
sub insert { my ($s, $q, $v) = @_; push(@{$s->{'calls'}}, ['INSERT', $q, [@{$v}]]); $s->{'txn'} = 2; ($s->{'err'}, $s->{'errstr'}) = (1062, 'Duplicate entry') if ($s->{'fail_insert'}); return ($s->{'fail_insert'} ? undef : 1); }
sub update { my ($s, $q, $v) = @_; push(@{$s->{'calls'}}, ['UPDATE', $q, [@{$v}]]); $s->{'txn'} = 2; return 1; }
sub delete { my ($s, $q, $v) = @_; push(@{$s->{'calls'}}, ['DELETE', $q, [@{$v}]]); $s->{'txn'} = 2; return 3; }
sub command { my ($s, $q) = @_; push(@{$s->{'calls'}}, ['COMMAND', $q]); $s->{'txn'} = 2; return '0E0'; }
sub lastInsertID { $_[0]->{'lid_calls'}++; return $_[0]->{'last_id'}; }
sub error { return (defined($_[0]->{'err'}) ? 1 : 0); }
sub getError { return {err => $_[0]->{'err'}, errstr => $_[0]->{'errstr'}, state => $_[0]->{'state'}}; }
sub commit   { push(@{$_[0]->{'calls'}}, ['COMMIT']);   $_[0]->{'txn'} = 0; 1 }
sub rollback { push(@{$_[0]->{'calls'}}, ['ROLLBACK']); $_[0]->{'txn'} = 0; 1 }
sub disconnect { $_[0]->{'disconnected'}++; 1 }
sub inTransaction { return $_[0]->{'txn'}; }

sub endRequest {
    my $s = shift;
    die "endRequest selhal\n" if ($s->{'end_dies'});
    my $txn = $s->{'txn'};
    $s->{'ended'}++;
    push(@{$s->{'calls'}}, ['ROLLBACK']) if ($txn);
    $s->{'txn'} = 0;
    $s->{'err'} = $s->{'errstr'} = $s->{'state'} = undef;
    return $txn;
}
sub types { my $s = shift; return [map { $_->[0] } @{$s->{'calls'}}]; }
sub calls_of { my ($s, $t) = @_; return grep { $_->[0] eq $t } @{$s->{'calls'}}; }

# Ovladac starsiho rozhrani (bez endRequest/inTransaction) - napr. zastupne objekty jinych testu.
package SecOldDBC;
our @ISA = ('SecDBC');
sub can { my ($s, $m) = @_; return undef if (($m eq 'endRequest') or ($m eq 'inTransaction')); return $s->SUPER::can($m); }

package main;

# Blok testu: vyjimka uvnitr je selhani jednoho testu, ne konec celeho souboru.
sub section {
    my ($name, $code) = @_;
    note("--- $name");
    my $ok = eval { $code->(); 1 };
    fail("$name: neocekavana vyjimka: $@") unless ($ok);
}

sub cols {
    return {
        id      => {COLUMN_PRIMARY => 1, COLUMN_TYPE => 'INT',       COLUMN_SIZE => 10,    COLUMN_NULLABLE => 0, COLUMN_DEF => undef,               COLUMN_UNSIGNED => 1, COLUMN_UNIQUE => 0},
        name    => {COLUMN_PRIMARY => 0, COLUMN_TYPE => 'VARCHAR',   COLUMN_SIZE => 5,     COLUMN_NULLABLE => 1, COLUMN_DEF => undef,               COLUMN_UNSIGNED => 0, COLUMN_UNIQUE => 1},
        active  => {COLUMN_PRIMARY => 0, COLUMN_TYPE => 'ENUM',      COLUMN_SIZE => 1,     COLUMN_NULLABLE => 0, COLUMN_DEF => 'f',                 COLUMN_UNSIGNED => 0, COLUMN_UNIQUE => 0, COLUMN_ENUM_VALUE => ['t', 'f']},
        status  => {COLUMN_PRIMARY => 0, COLUMN_TYPE => 'VARCHAR',   COLUMN_SIZE => 16,    COLUMN_NULLABLE => 0, COLUMN_DEF => 'new',               COLUMN_UNSIGNED => 0, COLUMN_UNIQUE => 0},
        note    => {COLUMN_PRIMARY => 0, COLUMN_TYPE => 'TEXT',      COLUMN_SIZE => 65535, COLUMN_NULLABLE => 1, COLUMN_DEF => undef,               COLUMN_UNSIGNED => 0, COLUMN_UNIQUE => 0},
        isok    => {COLUMN_PRIMARY => 0, COLUMN_TYPE => 'boolean',   COLUMN_SIZE => 1,     COLUMN_NULLABLE => 1, COLUMN_DEF => undef,               COLUMN_UNSIGNED => 0, COLUMN_UNIQUE => 0},
        price   => {COLUMN_PRIMARY => 0, COLUMN_TYPE => 'DECIMAL',   COLUMN_SIZE => 10,    COLUMN_NULLABLE => 1, COLUMN_DEF => undef,               COLUMN_UNSIGNED => 0, COLUMN_UNIQUE => 0},
    };
}

my $E = PWE::TestEnv->core();
my ($CONF, $V) = @{$E}{qw(CONF VALIDATE)};
my $LOG = SecLog->new;

require DBI;
require Libs::MyDBI;
require Libs::MyDBI::DAO;
require Libs::MyDBI::DRIVER::MySQL;
require Libs::MyDBI::DRIVER::Postgre;

sub dao { my ($dbc, %a) = @_; return Libs::MyDBI::DAO->new(($a{'driver'} || 'mysql'), $dbc, $LOG, $V, ($a{'table'} || 'items'), ($a{'cols'} || cols()), (exists($a{'rewrite'}) ? $a{'rewrite'} : 1), ($a{'shared'} ? 1 : 0)); }

# ===================================================================================================
# 1. Ovladace: stav transakce, hranice requestu, cache dotazu
# ===================================================================================================

section 'Postgre: chybny dotaz nesmi nechat spojeni ve zrusene transakci (TODO 2/8, dao-1, services-2)' => sub {
    my $h = SecDBH->new(AutoCommit => 0, fail => qr/nosuchcol/);
    my $p = Libs::MyDBI::DRIVER::Postgre->new;
    $p->{'DBI'} = $h;
    ok(($p->can('endRequest') and $p->can('inTransaction')), 'Postgre: ovladac ma endRequest a inTransaction');

    $p->select('1 FROM t', []);
    is($p->inTransaction(), 1, 'Postgre: uspesny select pri vypnutem autocommitu otevira transakci');
    $p->select('* FROM users ORDER BY nosuchcol DESC LIMIT 7 OFFSET 0', []);
    ok($p->error(), 'Postgre: chybny dotaz nastavi error()');
    is($h->{'rolled'}, 1, 'regrese: po chybnem dotazu bez nepotvrzeneho zapisu se transakce hned vraci (jinak 25P02 az do restartu)');
    is($p->getError()->{'state'}, '42703', 'Postgre: chyba dotazu zustava v getError() i po rollbacku');
    is($p->inTransaction(), 0, 'Postgre: po rollbacku neni transakce otevrena');
    $p->select('1 FROM t', []);
    ok(!$p->error(), 'Postgre: dalsi dotaz na temze spojeni projde');

    $p->insert('INTO t (a) VALUES (?)', [1]);
    is($p->inTransaction(), 2, 'Postgre: insert = transakce s nepotvrzenym zapisem');
    $p->select('* FROM users ORDER BY nosuchcol', []);
    is($h->{'rolled'}, 1, 'Postgre: s nepotvrzenym zapisem se po chybnem dotazu samo nic nevraci (rozhoduje volajici)');
    is($p->endRequest(), 2, 'Postgre: endRequest vraci 2 = zahozen nepotvrzeny zapis');
    is($h->{'rolled'}, 2, 'regrese: endRequest ukonci rozpracovanou transakci rollbackem');
    ok(!$p->error(), 'regrese: endRequest smaze chybu posledni operace (nepretece do dalsiho requestu)');
    is($p->inTransaction(), 0, 'Postgre: po endRequest neni transakce otevrena');

    $p->update('t SET a = ? WHERE b = ?', [1, 2]);
    $p->commit();
    is($p->inTransaction(), 0, 'Postgre: commit stav transakce nuluje');
    $p->delete('FROM t WHERE a = ?', [1]);
    $p->rollback();
    is($p->inTransaction(), 0, 'Postgre: rollback stav transakce nuluje');
    $p->command('CREATE TABLE x (a int)');
    is($p->inTransaction(), 2, 'Postgre: command je zapis');
    $p->endRequest();

    # transakce otevrena mimo metody ovladace (dotaz na zamek migrace jde primo pres handle)
    my $rolled = $h->{'rolled'};
    is($p->endRequest(), 0, 'Postgre: endRequest bez evidovane transakce vraci 0');
    is($h->{'rolled'}, $rolled + 1, 'Postgre: rollback se pri vypnutem autocommitu vola vzdy (DBD::Pg ho bez transakce neposila)');

    my $ha = SecDBH->new(AutoCommit => 1, fail => qr/nosuchcol/);
    my $pa = Libs::MyDBI::DRIVER::Postgre->new;
    $pa->{'DBI'} = $ha;
    $pa->select('1 FROM t', []);
    $pa->insert('INTO t (a) VALUES (?)', [1]);
    is($pa->inTransaction(), 0, 'Postgre: se zapnutym autocommitem zadna transakce');
    $pa->select('* FROM t ORDER BY nosuchcol', []);
    is($pa->endRequest(), 0, 'Postgre: endRequest s autocommitem vraci 0');
    is($ha->{'rolled'}, 0, 'Postgre: s autocommitem zadny rollback');
    ok(!$pa->error(), 'Postgre: endRequest smaze chybu i s autocommitem');

    my $fresh = Libs::MyDBI::DRIVER::Postgre->new;
    is(eval { $fresh->endRequest() }, 0, 'Postgre: endRequest nepripojeneho ovladace nic nedela') or diag($@);
};

section 'Postgre: undef bind zustava NULL, navratove hodnoty zapisu' => sub {
    my $h = SecDBH->new(AutoCommit => 0);
    my $p = Libs::MyDBI::DRIVER::Postgre->new;
    $p->{'DBI'} = $h;
    $p->update('tasks SET finished_at = ? WHERE id = ?', [undef, 5]);
    ok(!defined($h->{'binds'}->[-1]->[0]), 'regrese: undef bind se neprevadi na prazdny retezec (utf8::decode)');
    is($h->{'binds'}->[-1]->[1], 5, 'Postgre: ostatni bind hodnoty beze zmeny');
    $p->select('1 FROM t WHERE a = ?', [undef]);
    ok(!defined($h->{'binds'}->[-1]->[0]), 'Postgre: undef bind i u selectu');
    is($p->insert('INTO t (a) VALUES (?)', [1]), 1, 'regrese: Postgre insert vraci vysledek execute');
    is($p->delete('FROM t WHERE a = ?', [1]), 1, 'regrese: Postgre delete vraci vysledek execute');

    # Hodnoty s diakritikou: na spojeni s pg_enable_utf8 = 0 musi jit jako bajty UTF-8. Dekodovanou hodnotu
    # DBD::Pg 3.18 odmitne ("Wide character in subroutine entry") nebo posle v Latin-1 ("invalid byte
    # sequence for encoding UTF8") - overeno na PostgreSQL 18.
    my $caj   = "\xC4\x8Daj";    # bajty UTF-8 (hodnota z requestu)
    my @input = ($caj, "\xC3\xA1no");
    foreach my $call (sub { $p->select('1 FROM t WHERE a = ? AND b = ?', [@_]) }, sub { $p->insert('INTO t (a, b) VALUES (?, ?)', [@_]) }, sub { $p->update('t SET a = ? WHERE b = ?', [@_]) }, sub { $p->delete('FROM t WHERE a = ? AND b = ?', [@_]) }) {
        $call->(@input);
        my @sent = @{$h->{'binds'}->[-1]};
        is_deeply(\@sent, \@input, 'regrese: bind hodnota s diakritikou se pred odeslanim dekodovala (na PostgreSQL nesla ulozit ani hledat)');
        ok(!grep({ utf8::is_utf8($_) } @sent), 'bind hodnoty jdou ovladaci DBD::Pg jako retezce bajtu');
    }
    is_deeply(\@input, [$caj, "\xC3\xA1no"], 'pole volajiciho se nemeni');
    my $chars = "\x{10D}aj";       # retezec znaku (napr. z JSON nebo dekodovaneho textu)
    $p->insert('INTO t (a) VALUES (?)', [$chars]);
    is($h->{'binds'}->[-1]->[0], $caj, 'retezec znaku se pred odeslanim zakoduje do UTF-8');
    ok(!utf8::is_utf8($h->{'binds'}->[-1]->[0]), 'i retezec znaku jde ovladaci jako bajty');
    ok(utf8::is_utf8($chars), 'hodnota volajiciho zustava retezcem znaku');
};

section 'MySQL: nepotvrzeny zapis a stara chyba neprezije hranici requestu (mydbi-1)' => sub {
    my ($r, $w) = (SecDBH->new(AutoCommit => 1, fail => qr/nosuchcol/), SecDBH->new(AutoCommit => 0));
    my $d = Libs::MyDBI::DRIVER::MySQL->new;
    $d->{'DBI_R'} = $r;
    $d->{'DBI_W'} = $w;
    ok(($d->can('endRequest') and $d->can('inTransaction')), 'MySQL: ovladac ma endRequest a inTransaction');

    $d->select('* FROM users ORDER BY nosuchcol', []);
    ok($d->error(), 'MySQL: chybny select nastavi error()');
    is($d->inTransaction(), 0, 'MySQL: select transakci neotevira (cteci spojeni s autocommitem)');
    is($d->endRequest(), 0, 'MySQL: endRequest bez zapisu vraci 0');
    is($w->{'rolled'}, 0, 'MySQL: bez nepotvrzeneho zapisu se na server nic neposila');
    ok(!$d->error(), 'regrese: endRequest smaze chybu posledniho dotazu (validace pres entity ji jinak videla v dalsim requestu)');

    is($d->insert('INTO orders (a) VALUES (?)', [1]), 1, 'regrese: MySQL insert vraci vysledek execute');
    is($d->inTransaction(), 2, 'MySQL: insert bez commitu = nepotvrzeny zapis');
    is($d->endRequest(), 2, 'MySQL: endRequest vraci 2');
    is($w->{'rolled'}, 1, 'regrese: nepotvrzeny zapis se na hranici requestu vraci (jinak ho potvrdil cizi pozdejsi commit)');
    is($d->endRequest(), 0, 'MySQL: druhy endRequest uz nic nedela');
    is($w->{'rolled'}, 1, 'MySQL: zadny dalsi rollback');

    is($d->delete('FROM orders WHERE a = ?', [1]), 1, 'regrese: MySQL delete vraci vysledek execute');
    $d->commit();
    is($d->inTransaction(), 0, 'MySQL: commit stav nuluje');

    # stara chyba cteciho handle se po uspesnem commitu nesmi ohlasit znovu
    $d->{'DBI_R'} = SecDBH->new(AutoCommit => 1, err => 1054, errstr => "Unknown column 'nosuchcol'", state => '42S22');
    $d->update('t SET a = ?', [1]);
    $d->commit();
    ok(!$d->error(), 'regrese: uspesny commit nehlasi starou chybu cteciho spojeni');

    my $wa = SecDBH->new(AutoCommit => 1);
    my $da = Libs::MyDBI::DRIVER::MySQL->new;
    $da->{'DBI_R'} = SecDBH->new(AutoCommit => 1);
    $da->{'DBI_W'} = $wa;
    $da->insert('INTO t (a) VALUES (?)', [1]);
    is($da->endRequest(), 0, 'MySQL: se zapnutym autocommitem neni co vracet');
    is($wa->{'rolled'}, 0, 'MySQL: s autocommitem zadny rollback');
};

section 'cache pripravenych dotazu ma strop (mydbi-2)' => sub {
    my ($r, $w) = (SecDBH->new(AutoCommit => 1), SecDBH->new(AutoCommit => 0));
    my $d = Libs::MyDBI::DRIVER::MySQL->new;
    $d->{'DBI_R'} = $r;
    $d->{'DBI_W'} = $w;
    $d->select("* FROM users LIMIT 7 OFFSET $_", []) foreach (1 .. 1200);
    cmp_ok(scalar(keys %{$r->{'CachedKids'}}), '<=', 500, 'regrese: MySQL - cache dotazu cteciho spojeni nerostla bez omezeni');
    $d->insert("INTO t (a) VALUES ($_)", []) foreach (1 .. 1200);
    cmp_ok(scalar(keys %{$w->{'CachedKids'}}), '<=', 500, 'regrese: MySQL - cache dotazu zapisoveho spojeni');
    my $before = $r->{'prepared'};
    my $held   = $d->select('1 FROM t WHERE a = ?', [1]);
    $d->select('1 FROM t WHERE a = ?', [1]) foreach (1 .. 100);
    is($r->{'prepared'} - $before, 1, 'stejny text dotazu se pripravuje jednou (cache dal funguje)');
    $d->select("2 FROM t LIMIT $_", []) foreach (1 .. 600);
    is($held->finish(), 1, 'dotaz drzeny volajicim zustava po vyprazdneni cache pouzitelny');

    my $h = SecDBH->new(AutoCommit => 0);
    my $p = Libs::MyDBI::DRIVER::Postgre->new;
    $p->{'DBI'} = $h;
    $p->select("* FROM users LIMIT 7 OFFSET $_", []) foreach (1 .. 1200);
    cmp_ok(scalar(keys %{$h->{'CachedKids'}}), '<=', 500, 'regrese: Postgre - cache dotazu nerostla bez omezeni');

    # konfigurace dbi.<dbid>.stmt_cache_max: vlastni strop, 0 = bez cache
    no warnings qw(redefine once);
    my @plan;
    local *DBI::connect = sub { return shift(@plan); };
    use warnings qw(redefine once);
    my $h2 = SecDBH->new(AutoCommit => 0);
    @plan = ($h2);
    my $p2 = Libs::MyDBI::DRIVER::Postgre->new;
    is($p2->connect({homepath => '/tmp/', stmt_cache_max => 10}), 1, 'Postgre: connect se stmt_cache_max');
    $p2->select("1 FROM t LIMIT $_", []) foreach (1 .. 50);
    cmp_ok(scalar(keys %{$h2->{'CachedKids'}}), '<=', 10, 'stmt_cache_max z konfigurace urcuje strop cache');
    my ($r3, $w3) = (SecDBH->new(AutoCommit => 1), SecDBH->new(AutoCommit => 0));
    @plan = ($r3, $w3);
    my $d3 = Libs::MyDBI::DRIVER::MySQL->new;
    is($d3->connect({homepath => '/tmp/', stmt_cache_max => 0}), 1, 'MySQL: connect se stmt_cache_max => 0');
    $d3->select("1 FROM t LIMIT $_", []) foreach (1 .. 20);
    is(scalar(keys %{$r3->{'CachedKids'}}), 0, 'stmt_cache_max 0: dotazy se necachuji');
    is($r3->{'plain'}, 20, 'stmt_cache_max 0: pouziva se prepare');
    @plan = (SecDBH->new(AutoCommit => 0));
    my $p4 = Libs::MyDBI::DRIVER::Postgre->new;
    $p4->connect({homepath => '/tmp/', stmt_cache_max => 'mnoho'});
    is($p4->{'stmt_cache_max'}, 500, 'neplatna hodnota stmt_cache_max = vychozi 500');

    # prazdne heslo v konfiguraci plati (drive ho ovladac tise nahradil vychozim "sa"/"root")
    @plan = (SecDBH->new(AutoCommit => 0));
    my $p5 = Libs::MyDBI::DRIVER::Postgre->new;
    $p5->connect({homepath => '/tmp/', password => ''});
    is($p5->{'password'}, '', 'regrese: Postgre - prazdne heslo z konfigurace nahradilo vychozi heslo ovladace');
    @plan = (SecDBH->new(AutoCommit => 1), SecDBH->new(AutoCommit => 0));
    my $d5 = Libs::MyDBI::DRIVER::MySQL->new;
    $d5->connect({homepath => '/tmp/', password => ''});
    is($d5->{'password'}, '', 'regrese: MySQL - prazdne heslo z konfigurace nahradilo vychozi heslo ovladace');
    @plan = (SecDBH->new(AutoCommit => 1), SecDBH->new(AutoCommit => 0));
    $d5->{'password'} = 'tajne';
    $d5->reconnect();
    is($d5->{'password'}, 'tajne', 'reconnect bez konfigurace heslo nemeni');
};

section 'Postgre: priznaky primarniho a unikatniho sloupce z information_schema' => sub {
    my $p = Libs::MyDBI::DRIVER::Postgre->new;
    $p->{'DBI'} = SecMetaDBH->new(AutoCommit => 0);
    my $meta = $p->getMetaData();
    is($meta->{'users'}->{'TABLE_COLUMNS'}->{'id'}->{'COLUMN_PRIMARY'}, 1, 'regrese: COLUMN_PRIMARY prepsal radek ciziho klice (DAO pak nemel primarni klic)');
    is($meta->{'users'}->{'TABLE_COLUMNS'}->{'id'}->{'COLUMN_UNIQUE'}, 0, 'COLUMN_UNIQUE zustava 0');
    is($meta->{'users'}->{'TABLE_COLUMNS'}->{'email'}->{'COLUMN_UNIQUE'}, 1, 'UNIQUE nad jednim sloupcem: COLUMN_UNIQUE');
    is($meta->{'users'}->{'TABLE_COLUMNS'}->{$_}->{'COLUMN_UNIQUE'}, 0, "regrese: $_ ze slozeneho UNIQUE (provider, subject) se bral jako unikatni sam o sobe") foreach (qw(provider subject));
    is($p->inTransaction(), 1, 'cteni metadat se eviduje jako otevrena transakce (ukonci ji endRequest)');
};

# ===================================================================================================
# 2. Libs::MyDBI
# ===================================================================================================

sub mydbi {
    my (%pools) = @_;
    my $M = Libs::MyDBI->new($CONF, $LOG, $V);
    foreach my $dbid (keys %pools) {
        $M->{'DBC'}->{$dbid} = $pools{$dbid};
        $M->{'dbdriver'}->{$dbid} = 'mysql';
    }
    return $M;
}

section 'Libs::MyDBI::endRequest: rollback na vsech spojenich poolu (TODO 2/8)' => sub {
    ok(Libs::MyDBI->can('endRequest'), 'Libs::MyDBI ma metodu endRequest (sjednane rozhrani, vola pwe.fcgi)');

    my $M0 = Libs::MyDBI->new($CONF, $LOG, $V);
    is(eval { $M0->endRequest() }, 0, 'bez databaze endRequest nic nedela a nespadne') or diag($@);

    my $p0     = SecDBC->new(txn => 1, lock => 1, err => 1064, errstr => 'syntax');
    my $free   = SecDBC->new(txn => 2);
    my $locked = SecDBC->new(txn => 2, lock => 1);
    my $clean  = SecDBC->new();
    my $old    = SecOldDBC->new(txn => 2);
    my $broken = SecDBC->new(txn => 2, end_dies => 1);
    my $M      = mydbi(dbx => {0 => $p0, 1 => $free, 2 => $locked, 3 => $clean}, dby => {0 => $old, 1 => $broken});
    is($M->inTransaction('dbx'), 1, 'inTransaction($dbid): stav sdileneho spojeni pool 0');
    is($M->inTransaction('dby'), 0, 'inTransaction($dbid): ovladac, ktery stav nevede = 0');
    ok(!eval { $M->inTransaction('nic'); 1 }, 'inTransaction($dbid): nezname dbid konci vyjimkou');
    $LOG->reset();
    my $count = eval { $M->endRequest() };
    is($@, '', 'endRequest nekonci vyjimkou, ani kdyz ovladac selze');
    is($count, 3, 'endRequest vraci pocet spojeni s ukoncenou transakci');
    is_deeply([map { $_->{'ended'} } ($p0, $free, $locked, $clean)], [1, 1, 1, 1], 'endRequest ovladace se vola na vsech spojenich poolu (i na tech, ktera drzi DAO)');
    is_deeply([map { $_->{'txn'} } ($p0, $free, $locked)], [0, 0, 0], 'regrese: zadne spojeni nezustava v rozpracovane transakci');
    ok(!$p0->error(), 'regrese: chyba posledni operace na pool 0 se smaze');
    is($old->{'ended'}, 0, 'ovladac bez endRequest (starsi rozhrani) se preskoci');
    is(scalar(grep { /Uncommitted write rolled back.*dbid:dbx dbidpool:[12]/ } @{$LOG->{'error'}}), 2, 'zahozeny nepotvrzeny zapis se loguje jako error s dbid a spojenim');
    is(scalar(grep { /endRequest dbid:dby dbidpool:1 failed/ } @{$LOG->{'error'}}), 1, 'selhani ovladace se zaloguje');
    is($M->endRequest(), 0, 'druhy endRequest uz nema co ukoncit');

    # skutecne ovladace nad falesnym DBI handle: chybny dotaz pres $DBI->select a hranice requestu
    my $h = SecDBH->new(AutoCommit => 0, fail => qr/nosuchcol/);
    my $pg = Libs::MyDBI::DRIVER::Postgre->new;
    $pg->{'DBI'} = $h;
    $pg->setPoolLock(1);
    my $M2 = mydbi(pg => {0 => $pg});
    $M2->insert('pg', 'INTO orders (a) VALUES (?)', [1]);
    $M2->select('pg', '* FROM users ORDER BY nosuchcol', []);
    ok($M2->error('pg'), 'chybny dotaz v transakci se zapisem: error()');
    is($h->{'rolled'}, 0, 'transakce se zapisem ceka na rozhodnuti volajiciho');
    $M2->endRequest();
    is($h->{'rolled'}, 1, 'regrese: konec requestu zrusenou transakci ukonci (dalsi request by jinak dostaval 25P02)');
    ok(!$M2->error('pg'), 'regrese: dalsi request zacina bez chyby na pool 0');
};

section 'Libs::MyDBI::endRequest cisti sdilene DAO objekty (dao-3)' => sub {
    my $p0 = SecDBC->new(lock => 1);
    my $M  = mydbi(dbx => {0 => $p0, 1 => SecDBC->new});
    $M->{'maps'}->{'dbx'}->{'items'} = {TABLE_TYPE => 'TABLE', TABLE_COLUMNS => cols()};
    my $S = $M->getDAO('dbx', 'items', {disable_db_pooler => 1});
    ok($S, 'sdileny DAO vytvoren');
    ok(!defined($S->name('prilis-dlouha-hodnota')), 'neplatna hodnota -> undef');
    ok($S->error(), 'sdileny objekt ma chybu z validace');
    $M->endRequest();
    is_deeply($S->getErrorList(), [], 'regrese: chyba sdilene entity prezila request (jedna neplatna hodnota vyradila validaci exist/replace)');
    ok(!$S->error(), 'sdileny objekt je po konci requestu bez chyby');
    is($S->name('abc'), 'abc', 'dalsi request: platna hodnota projde');
    $M->endRequest();
    ok(!defined($S->name()), 'endRequest vraci sdileny objekt do vychoziho stavu');

    my $N = $M->getDAO('dbx', 'items');
    $N->name('xyz');
    $M->endRequest();
    is($N->name(), 'xyz', 'nesdileny DAO (vlastni spojeni) endRequest necisti');
    undef $N;

    undef $S;
    is(eval { $M->endRequest(); 1 }, 1, 'endRequest po zaniku sdileneho objektu nespadne (slaby odkaz)') or diag($@);
    is(scalar(@{$M->{'shared_dao'}}), 0, 'zaniky objekt se ze seznamu sdilenych vyradi');
};

section 'Libs::MyDBI: verejny zamek spojeni sessionLock/sessionUnlock' => sub {
    # Regrese: sluzba Email si pro zamek fronty sahala primo do poolu ($DBI->DBC->{'db1'}->{'0'}),
    # protoze Libs::MyDBI verejnou metodu nemela.
    {
        package SecLockDBC;
        our @ISA = ('SecDBC');
        sub sessionLock   { my ($s, $name, $wait) = @_; push(@{$s->{'calls'}}, ['LOCK', $name, $wait]); return $s->{'lock_result'}; }
        sub sessionUnlock { my ($s, $name) = @_; push(@{$s->{'calls'}}, ['UNLOCK', $name]); return 1; }
    }
    my $p0 = SecLockDBC->new(lock => 1, lock_result => 1);
    my $p1 = SecLockDBC->new(lock_result => 1);
    my $M  = mydbi(dbx => {0 => $p0, 1 => $p1}, old => {0 => SecDBC->new(lock => 1)});

    ok($M->can('sessionLock') && $M->can('sessionUnlock'), 'Libs::MyDBI ma verejne sessionLock a sessionUnlock') or return;
    is($M->sessionLock('dbx', 'mailqueue'), 1, 'sessionLock vraci vysledek ovladace (1 = zamek drzime)');
    is_deeply([$p0->calls_of('LOCK')], [['LOCK', 'mailqueue', 0]], 'zamek se bere nad spojenim pool 0, vychozi cekani 0 s');
    is(scalar($p1->calls_of('LOCK')), 0, 'ostatni spojeni poolu se zamku neucastni');
    is($M->sessionUnlock('dbx', 'mailqueue'), 1, 'sessionUnlock vraci vysledek ovladace');
    is_deeply([$p0->calls_of('UNLOCK')], [['UNLOCK', 'mailqueue']], 'uvolnuje se nad stejnym spojenim');

    $M->sessionLock('dbx', 'cron', 5);
    is(($p0->calls_of('LOCK'))[-1]->[2], 5, 'cekani v sekundach se predava ovladaci');
    $M->sessionLock('dbx', 'cron', '5; DROP TABLE x');
    is(($p0->calls_of('LOCK'))[-1]->[2], 0, 'necislene cekani = 0');

    $p0->{'lock_result'} = 0;
    is($M->sessionLock('dbx', 'mailqueue', 0), 0, 'zamek drzi jiny proces -> 0');
    $p0->{'lock_result'} = undef;
    ok(!defined($M->sessionLock('dbx', 'mailqueue', 0)), 'chyba dotazu -> undef');

    ok(!defined($M->sessionLock('old', 'mailqueue')), 'ovladac bez zamku spojeni -> undef');
    ok(!defined($M->sessionUnlock('old', 'mailqueue')), 'sessionUnlock: ovladac bez zamku spojeni -> undef');
    eval { $M->sessionLock('nope', 'mailqueue') };
    like($@, qr/^Unknown dbid:nope/, 'sessionLock s neznamym dbid konci srozumitelnou chybou');
    eval { $M->sessionUnlock('nope', 'mailqueue') };
    like($@, qr/^Unknown dbid:nope/, 'sessionUnlock s neznamym dbid konci srozumitelnou chybou');
};

section 'Libs::MyDBI: nezname dbid, navratove hodnoty, ztracene spojeni' => sub {
    my $p0 = SecDBC->new(lock => 1);
    my $M  = mydbi(dbx => {0 => $p0});

    eval { $M->select('nope', '1', []) };
    like($@, qr/^Unknown dbid:nope/, 'regrese: nezname dbid konci srozumitelnou chybou (drive "Can\'t call method select on an undefined value")');
    eval { $M->error('nope') };
    like($@, qr/^Unknown dbid:nope/, 'error() s neznamym dbid');
    is($M->existsDBC('nope2'), 0, 'existsDBC nezname dbid -> 0');
    is_deeply([sort @{$M->getDbidList()}], ['dbx'], 'regrese: dotaz na nezname dbid nezalozi zaznam v poolu (getDbidList)');
    is_deeply($M->getDbIdPoolList('nope3'), [], 'getDbIdPoolList nezname dbid -> []');
    is_deeply([sort @{$M->getDbidList()}], ['dbx'], 'getDbIdPoolList nezname dbid nezaklada');

    is($M->insert('dbx', 'INTO t (a) VALUES (?)', [1]), 1,     'regrese: insert vraci vysledek driveru (drive vysledek $LOG->delay)');
    is($M->delete('dbx', 'FROM t WHERE a = ?',   [1]), 3,     'regrese: delete vraci pocet smazanych radku');
    is($M->command('dbx', 'DELETE FROM t'),            '0E0', 'regrese: command vraci vysledek driveru');
    is($M->update('dbx', 't SET a = ?', [1]), 1, 'update vraci pocet radku (beze zmeny)');

    # chyba, ktera znamena ztracene spojeni, zrusi cas posledniho pingu -> dalsi request hned overi spojeni
    $M->{'last_ping'} = time();
    ($p0->{'err'}, $p0->{'errstr'}) = (1064, 'You have an error in your SQL syntax');
    $M->select('dbx', 'x', []);
    ok(defined($M->{'last_ping'}), 'bezna chyba SQL cas pingu nemeni');
    ($p0->{'err'}, $p0->{'errstr'}) = (2006, 'MySQL server has gone away');
    $M->select('dbx', '1', []);
    ok(!defined($M->{'last_ping'}), 'regrese: po chybe "server has gone away" cekal engine na reconnect az do dalsiho intervalu pingu');
    $M->{'last_ping'} = time();
    ($p0->{'err'}, $p0->{'errstr'}, $p0->{'state'}) = (7, 'server closed the connection unexpectedly', '08006');
    $M->update('dbx', 't SET a = ?', [1]);
    ok(!defined($M->{'last_ping'}), 'PostgreSQL SQLSTATE 08xxx = ztracene spojeni');
    ($p0->{'err'}, $p0->{'errstr'}, $p0->{'state'}) = (undef, undef, undef);
};

section 'Libs::MyDBI: bind hodnoty v logu (mydbi-3)' => sub {
    my $p0 = SecDBC->new(lock => 1);
    my $M  = mydbi(dbx => {0 => $p0});
    local $Libs::MyDBI::DAO::LOG_SQL_VALUES = 0;

    $LOG->reset();
    ($p0->{'err'}, $p0->{'errstr'}) = (1062, 'Duplicate entry');
    $M->insert('dbx', 'INTO users (email,pass) VALUES (?,?)', ['a@b.cz', 'S3CR3T-HASH']);
    $M->select('dbx', '1 FROM users WHERE email = ? AND token = ?', ['a@b.cz', "tok\n[E] FORGED"]);
    my $errors = join("\n", @{$LOG->{'error'}});
    like($errors, qr/INSERT INTO users \(email,pass\) VALUES \(\?,\?\),\[2 values\]/, 'chyba: SQL a pocet bind hodnot');
    like($errors, qr/DB ERROR:1062, Duplicate entry/, 'chyba: text chyby databaze');
    unlike($errors, qr/S3CR3T-HASH|a\@b\.cz|FORGED/, 'regrese: bind hodnoty (hesla, e-maily, tokeny) se psaly do chyboveho logu');

    ($p0->{'err'}, $p0->{'errstr'}) = (undef, undef);
    $LOG->reset();
    $LOG->{'level'} = 3;
    $M->update('dbx', 'users SET pass = ? WHERE uid = ?', ['S3CR3T-HASH', 5]);
    is(scalar(@{$LOG->{'info'}}), 1, 'loglevel 3: zapis se loguje na info');
    unlike($LOG->{'info'}->[0], qr/S3CR3T-HASH/, 'regrese: bind hodnoty v zaznamu info');
    like($LOG->{'info'}->[0], qr/\[2 values\]$/, 'info: pocet hodnot');
    $M->select('dbx', '1 FROM t WHERE a = ?', ['x']);
    is(scalar(@{$LOG->{'debug'}}), 0, 'loglevel 3: zaznam debug se ani nesestavuje');

    $LOG->reset();
    $LOG->{'level'} = 4;
    $M->select('dbx', '1 FROM t WHERE a = ? AND b = ? AND c = ?', ['x' x 200, "radek1\nradek2", undef]);
    is(scalar(@{$LOG->{'debug'}}), 1, 'loglevel 4: zaznam debug s hodnotami');
    like($LOG->{'debug'}->[0], qr/\[x{64}\.\.\.,radek1 radek2,NULL\]$/, 'debug: hodnoty zkracene na 64 znaku, bez konce radku, undef jako NULL');
    $LOG->{'level'} = 1;

    # conf log.sql_values => 1: hodnoty (zkracene) i v zaznamech error/info
    my $C1 = SecConf->new(log => {sql_values => 1});
    Libs::MyDBI->new($C1, $LOG, $V);
    is($Libs::MyDBI::DAO::LOG_SQL_VALUES, 1, 'conf log.sql_values => 1 zapina vypis hodnot');
    Libs::MyDBI->new(SecConf->new(), $LOG, $V);
    is($Libs::MyDBI::DAO::LOG_SQL_VALUES, 0, 'bez klice log.sql_values se hodnoty nevypisuji (vychozi)');
    $Libs::MyDBI::DAO::LOG_SQL_VALUES = 1;
    $LOG->reset();
    ($p0->{'err'}, $p0->{'errstr'}) = (1062, 'Duplicate entry');
    $M->insert('dbx', 'INTO users (email) VALUES (?)', ['a@b.cz']);
    like($LOG->{'error'}->[0], qr/,\[a\@b\.cz\]$/, 'log.sql_values: hodnoty v zaznamu error');
    ($p0->{'err'}, $p0->{'errstr'}) = (undef, undef);
};

section 'Libs::MyDBI::getDAO: primarni klic 0' => sub {
    my ($p0, $p1) = (SecDBC->new(lock => 1), SecDBC->new);
    my $M = mydbi(dbx => {0 => $p0, 1 => $p1});
    $M->{'maps'}->{'dbx'}->{'items'} = {TABLE_TYPE => 'TABLE', TABLE_COLUMNS => cols()};
    { my $D = $M->getDAO('dbx', 'items', 0); }
    my @sel = $p1->calls_of('SELECT');
    is(scalar(@sel), 1, 'regrese: getDAO($dbid,$table,0) radek nehledal a vratil prazdny objekt pro INSERT');
    is_deeply($sel[0]->[2], [0], 'hleda se podle primarniho klice 0');
    $p1->{'calls'} = [];
    { my $D = $M->getDAO('dbx', 'items', ''); }
    is(scalar($p1->calls_of('SELECT')), 0, 'prazdny retezec = prazdny objekt (bez dotazu)');
    { my $D = $M->getDAO('dbx', 'items'); }
    is(scalar($p1->calls_of('SELECT')), 0, 'bez id = prazdny objekt (bez dotazu)');
};

section 'Libs::MyDBI::new: poskozeny soubor mapy DAO, chybejici soubor migraci (mydbi-4)' => sub {
    my $TMP = File::Temp::tempdir(CLEANUP => 1);
    my $write = sub { my ($name, $text) = @_; open(my $fh, '>', "$TMP/$name") or die "$TMP/$name: $!"; print $fh $text; close($fh); };
    $write->('broken_daomap.dump', "{ users => { \n");
    $write->('scalar_daomap.dump', "1;\n");
    $write->('ok_daomap.dump',     "{ ze_souboru => { TABLE_TYPE => 'TABLE', TABLE_COLUMNS => {} } };\n");

    no warnings qw(redefine once);
    local *Libs::MyDBI::createConnection = sub { my ($s, $dbid, $pool) = @_; $s->{'DBC'}->{$dbid}->{$pool} = SecDBC->new; return 1; };
    use warnings qw(redefine once);

    my $new = sub {
        my (%dbconf) = @_;
        my $C = SecConf->new(pwe => {home => $TMP}, dbi => {db1 => {dbdriver => 'mysql', db_pool => 1, %dbconf}});
        my $M = eval { Libs::MyDBI->new($C, $LOG, $V) };
        return ($M, $@);
    };

    my ($M, $err) = $new->(dao => 1, daomap_file => '/broken_daomap.dump');
    like($err, qr/^DAO map: \Q$TMP\E\/broken_daomap\.dump: .*syntax error/s, 'regrese: poskozeny soubor mapy DAO engine tise prijal (prazdna mapa, entity pak hlasily Unknown DAO MAP)');
    ($M, $err) = $new->(dao => 1, daomap_file => '/scalar_daomap.dump');
    is($err, "DAO map: $TMP/scalar_daomap.dump: soubor nevraci hash\n", 'soubor mapy, ktery nevraci hash: die');
    ($M, $err) = $new->(dao => 1, daomap_file => '/ok_daomap.dump');
    is($err, '', 'platny soubor mapy: bez chyby');
    is_deeply([keys %{$M->{'maps'}->{'db1'}}], ['ze_souboru'], 'platny soubor mapy se nacte');
    ($M, $err) = $new->(dao => 0, daomap_file => '/broken_daomap.dump');
    is($err, '', 'dao vypnute: soubor mapy se necte');

    $LOG->reset();
    ($M, $err) = $new->(dao => 0, dbversion_file => 'neexistuje.dbversion');
    is($err, '', 'chybejici soubor migraci start nezastavi');
    is(scalar(grep { /neexistuje\.dbversion: soubor migraci neexistuje/ } @{$LOG->{'error'}}), 1, 'regrese: nastaveny, ale chybejici dbversion_file migrace tise vypnul');
};

section 'Libs::MyDBI: spojeni poolu se otevira az pri pouziti (db_pool_lazy)' => sub {
    my $TMP = File::Temp::tempdir(CLEANUP => 1);
    open(my $fh, '>', "$TMP/daomap.dump") or die "$TMP/daomap.dump: $!";
    print $fh "{ items => { TABLE_TYPE => 'TABLE', TABLE_COLUMNS => { id => { COLUMN_NAME => 'id', COLUMN_TYPE => 'int', COLUMN_SIZE => 11, COLUMN_NULLABLE => 0, COLUMN_PRIMARY_KEY => 1 } } } };\n";
    close($fh);

    my (@opened, %fail);
    no warnings qw(redefine once);
    local *Libs::MyDBI::createConnection = sub {
        my ($s, $dbid, $pool) = @_;
        push(@opened, $pool);
        if ($fail{$pool}) {
            $s->{'DBC'}->{$dbid}->{$pool} = SecDBC->new;    # jako skutecna metoda: objekt ovladace v poolu zustane i po neuspechu
            $LOG->error("Connect to mysql dbid:$dbid connect_status:0");
            return 0;
        }
        $s->{'DBC'}->{$dbid}->{$pool} = SecDBC->new(name => "pool$pool");
        return 1;
    };
    use warnings qw(redefine once);

    my $new = sub {
        my (%dbconf) = @_;
        my $C = SecConf->new(pwe => {home => $TMP}, dbi => {db1 => {dbdriver => 'mysql', db_pool => 2, dao => 1, daomap_file => '/daomap.dump', %dbconf}});
        @opened = ();
        return Libs::MyDBI->new($C, $LOG, $V);
    };
    my $pools = sub { return [sort { $a <=> $b } @{$_[0]->getDbIdPoolList('db1')}]; };

    # --- vychozi chovani: pri startu jen sdilene spojeni 0
    $LOG->reset();
    my $M = $new->();
    is_deeply(\@opened, [0], 'regrese: start oteviral vsech db_pool+1 spojeni, i kdyz je proces nikdy nepotreboval');
    is_deeply($pools->($M), [0], 'getDbIdPoolList po startu: jen spojeni 0');
    is($M->{'DBC'}->{'db1'}->{'0'}->getPoolLock(), 1, 'spojeni 0 je zamcene (sdilene)');

    { my $S = $M->getDAO('db1', 'items', {disable_db_pooler => 1}); }
    is_deeply(\@opened, [0], 'sdileny DAO objekt (disable_db_pooler) dalsi spojeni neotevira');
    $M->select('db1', '1', []);
    is_deeply(\@opened, [0], 'primy dotaz dalsi spojeni neotevira');

    my $D1 = $M->getDAO('db1', 'items');
    is_deeply(\@opened, [0, 1], 'prvni DAO objekt otevre spojeni 1');
    is($M->{'DBC'}->{'db1'}->{'1'}->getPoolLock(), 1, 'DAO si nove spojeni zamkl');
    is(scalar(grep { /Opened pool connection dbid:db1 dbidpool:1/ } @{$LOG->{'info'}}), 1, 'otevreni spojeni je v logu (info)');
    my $D2 = $M->getDAO('db1', 'items');
    is_deeply(\@opened, [0, 1, 2], 'druhy soubezny DAO objekt otevre spojeni 2');
    is_deeply($pools->($M), [0, 1, 2], 'getDbIdPoolList: vsechna otevrena spojeni');

    $LOG->reset();
    my $D3 = $M->getDAO('db1', 'items');
    is_deeply(\@opened, [0, 1, 2], 'pres db_pool se pool nerozsiruje');
    is(scalar(grep { /MyDBI POOL CONTEINER IS FULL dbid:db1/ } @{$LOG->{'warning'}}), 1, 'plny pool: varovani a sdilene spojeni 0');
    undef $D3;
    is($M->{'DBC'}->{'db1'}->{'0'}->getPoolLock(), 1, 'DAO nad sdilenym spojenim ho po zaniku neodemkne');

    undef $D1;
    is($M->{'DBC'}->{'db1'}->{'1'}->getPoolLock(), 0, 'zanik DAO objektu spojeni uvolni');
    my $D4 = $M->getDAO('db1', 'items');
    is_deeply(\@opened, [0, 1, 2], 'uvolnene spojeni se pouzije znovu, nove se neotevira');
    is($M->{'DBC'}->{'db1'}->{'1'}->getPoolLock(), 1, 'znovu pouzite spojeni je to s nejnizsim indexem');
    undef $D4;
    undef $D2;

    # --- endRequest, disconnect a ping pracuji jen s otevrenymi spojenimi
    $M = $new->();
    is(eval { $M->endRequest() }, 0, 'endRequest s jedinym otevrenym spojenim') or diag($@);
    ok(eval { $M->disconnect('db1'); 1 }, 'disconnect s jedinym otevrenym spojenim') or diag($@);

    # --- neuspesne otevreni: sdilene spojeni, zadny zaznam v poolu, dalsi pokus az po POOL_RETRY
    {
        local $Libs::MyDBI::POOL_RETRY = 3600;
        $LOG->reset();
        $M    = $new->();
        %fail = (1 => 1);
        my $F1 = $M->getDAO('db1', 'items');
        is_deeply(\@opened, [0, 1], 'pokus o otevreni spojeni 1');
        is_deeply($pools->($M), [0], 'regrese: nepripojene spojeni nesmi zustat v poolu (ping a reconnect by s nim pracovaly)');
        is(scalar(grep { /pool connection is not available dbid:db1/ } @{$LOG->{'warning'}}), 1, 'neuspech: varovani a sdilene spojeni 0');
        is(scalar(grep { /POOL CONTEINER IS FULL/ } @{$LOG->{'warning'}}), 0, 'neuspesne otevreni neni "plny pool"');
        ok($F1, 'DAO objekt vznikl i bez dalsiho spojeni');
        my $F2 = $M->getDAO('db1', 'items');
        is_deeply(\@opened, [0, 1], 'dalsi DAO objekt se do POOL_RETRY sekund o pripojeni nepokousi');
        %fail = ();
        my $F3 = $M->getDAO('db1', 'items');
        is_deeply(\@opened, [0, 1], '... ani kdyz uz by se pripojit slo');

        local $Libs::MyDBI::POOL_RETRY = 0;
        $M->{'pool_retry'}->{'db1'} = time() - 1;
        my $F4 = $M->getDAO('db1', 'items');
        is_deeply(\@opened, [0, 1, 1], 'po uplynuti doby se spojeni otevre');
        is_deeply($pools->($M), [0, 1], 'otevrene spojeni je v poolu');
        ok(!exists($M->{'pool_retry'}->{'db1'}), 'uspech smaze odklad dalsiho pokusu');
    }

    # --- createConnection, ktera skonci vyjimkou, DAO objekt neshodi
    {
        local $Libs::MyDBI::POOL_RETRY = 0;
        no warnings qw(redefine once);
        local *Libs::MyDBI::createConnection = sub { my ($s, $dbid, $pool) = @_; return ($s->{'DBC'}->{$dbid}->{$pool} = SecDBC->new) && 1 if ($pool == 0); die "driver boom\n"; };
        use warnings qw(redefine once);
        $LOG->reset();
        $M = $new->();
        my $X = eval { $M->getDAO('db1', 'items') };
        ok($X, 'vyjimka pri otevirani spojeni DAO objekt neshodi') or diag($@);
        is(scalar(grep { /Connect to dbid:db1 dbidpool:1 failed: driver boom/ } @{$LOG->{'error'}}), 1, 'vyjimka je v logu');
        is_deeply($pools->($M), [0], 'po vyjimce v poolu nic nezustane');
    }

    # --- po zadosti o ukonceni procesu se nic neotevira
    {
        $M = $new->();
        local $Libs::MyDBI::STOP_REQUESTED = 1;
        my $S1 = $M->getDAO('db1', 'items');
        is_deeply(\@opened, [0], 'po zadosti o ukonceni se dalsi spojeni neotevira');
    }

    # --- db_pool_lazy => 0: vsechna spojeni pri startu (chovani pred 3.0.0)
    $M = $new->(db_pool_lazy => 0);
    is_deeply(\@opened, [0, 1, 2], 'db_pool_lazy => 0: start otevre vsech db_pool+1 spojeni');
    my $E1 = $M->getDAO('db1', 'items');
    is_deeply(\@opened, [0, 1, 2], 'db_pool_lazy => 0: DAO objekt nic dalsiho neotevira');
    undef $E1;

    # --- db_pool => 0: pool ma jen sdilene spojeni
    $LOG->reset();
    $M = $new->(db_pool => 0);
    my $Z1 = $M->getDAO('db1', 'items');
    is_deeply(\@opened, [0], 'db_pool => 0: zadne dalsi spojeni');
    is(scalar(grep { /POOL CONTEINER IS FULL/ } @{$LOG->{'warning'}}), 1, 'db_pool => 0: DAO pouzije sdilene spojeni (varovani jako drive)');
};

# ===================================================================================================
# 3. Libs::MyDBI::DAO
# ===================================================================================================

section 'DAO: spojeni se do poolu vraci bez rozpracovane transakce (dao-2)' => sub {
    my $dbc = SecDBC->new;
    $LOG->reset();
    {
        my $D = dao($dbc);
        $D->name('zz');
        $D->flush();
    }
    is($dbc->types()->[-1], 'ROLLBACK', 'regrese: DAO vratil spojeni do poolu s nepotvrzenym INSERTem (potvrdil ho az cizi commit)');
    is($dbc->getPoolLock(), 0, 'zamek spojeni uvolnen');
    is(scalar(grep { /uncommitted write rolled back.*table:items/ } @{$LOG->{'error'}}), 1, 'chybejici commit se zaloguje jako error s nazvem tabulky');

    $dbc = SecDBC->new;
    {
        my $D = dao($dbc);
        $D->name('zz');
        $D->flush();
        $D->commit();
    }
    is($dbc->types()->[-1], 'COMMIT', 'flush + commit: zadny rollback navic');
    is(scalar($dbc->calls_of('ROLLBACK')), 0, 'bezna cesta nestoji zadny dotaz navic');

    $dbc = SecDBC->new;
    eval {
        my $D = dao($dbc);
        $D->name('a');
        $D->flush();
        die "boom\n";
    };
    is($@, "boom\n", 'DESTROY neprepise text vyjimky, ktera prave probiha');
    is($dbc->types()->[-1], 'ROLLBACK', 'pad mezi flush a commit: zapis se vraci');
    is($dbc->getPoolLock(), 0, 'pad mezi flush a commit: zamek uvolnen');

    $dbc = SecDBC->new(lock => 1);
    {
        my $D = dao($dbc, shared => 1);
        $D->name('s');
        $D->flush();
    }
    is(scalar($dbc->calls_of('ROLLBACK')), 0, 'sdileny DAO (pool 0) na spojeni nesaha - to uklizi endRequest');
    is($dbc->getPoolLock(), 1, 'sdileny DAO zamek nemeni');

    $dbc = SecOldDBC->new;
    {
        my $D = dao($dbc);
        $D->name('o');
        $D->flush();
    }
    is($dbc->getPoolLock(), 0, 'ovladac bez endRequest: DESTROY jen uvolni zamek');
    is(scalar($dbc->calls_of('ROLLBACK')), 0, 'ovladac bez endRequest: zadny rollback');

    # chyba spojeni po neuspesnem dotazu se s vracenim do poolu smaze
    $dbc = SecDBC->new;
    {
        my $D = dao($dbc);
        ($dbc->{'err'}, $dbc->{'errstr'}) = (1054, 'Unknown column');
    }
    ok(!$dbc->error(), 'regrese: dalsi objekt nad timto spojenim zdedil chybu predchoziho');

    # znovupouziti spojeni pres pool: pozustatek nesmi potvrdit commit dalsiho objektu
    my ($p0, $p1) = (SecDBC->new(lock => 1), SecDBC->new);
    my $M = mydbi(dbx => {0 => $p0, 1 => $p1});
    my $map = {TABLE_TYPE => 'TABLE', TABLE_COLUMNS => cols()};
    {
        my $A = $M->createDAO('dbx', 'items', $map, 0);
        $A->note('a');
        $A->flush();
    }
    {
        my $B = $M->createDAO('dbx', 'items', $map, 0);
        $B->note('b');
        $B->flush();
        $B->commit();
    }
    is_deeply($p1->types(), ['INSERT', 'ROLLBACK', 'INSERT', 'COMMIT'], 'regrese: commit druheho objektu potvrdil i nepotvrzeny zapis prvniho');
};

section 'DAO: flush s chybou z validace nic nezapise' => sub {
    my $dbc = SecDBC->new;
    my $D   = dao($dbc);
    $D->setChangeList({});
    ok(!defined($D->name('prilis-dlouhe')), 'neplatna hodnota');
    is($D->note('platna'), 'platna', 'platna hodnota jineho sloupce');
    ok(!defined($D->flush()), 'flush s chybou v objektu vraci undef');
    is(scalar($dbc->calls_of('INSERT')), 0, 'regrese: flush zapsal jen sloupce, ktere validaci prosly (castecna data)');
    $D->setErrorList({});
    is($D->flush(), 42, 'po vycisteni chyb flush zapise');
    $D->commit();
};

section 'DAO: VARCHAR bez delky a delka ve znacich (dao-4)' => sub {
    my $pc = cols();
    $pc->{'note'}  = {COLUMN_PRIMARY => 0, COLUMN_TYPE => 'character varying', COLUMN_SIZE => undef,  COLUMN_NULLABLE => 1, COLUMN_DEF => undef};
    $pc->{'big'}   = {COLUMN_PRIMARY => 0, COLUMN_TYPE => 'character varying', COLUMN_SIZE => 100000, COLUMN_NULLABLE => 1, COLUMN_DEF => undef};
    my $DP = dao(SecDBC->new, driver => 'postgres', cols => $pc, shared => 1);
    my $v = eval { $DP->note('abc') };
    is($@, '', 'regrese: setter sloupce VARCHAR bez delky (PostgreSQL) koncil vyjimkou "Length limit must be a positive integer"');
    is($v, 'abc', 'VARCHAR bez delky: hodnota prijata');
    ok(!$DP->error(), 'VARCHAR bez delky: bez chyby');
    $v = eval { $DP->big('x' x 70000) };
    is($@, '', 'VARCHAR(100000): bez vyjimky');
    is(length($v || ''), 70000, 'VARCHAR(100000): 70000 znaku se vejde');
    ok(!defined(eval { $DP->big('x' x 100001) }), 'VARCHAR(100000): 100001 znaku ne');
    $DP->setErrorList({});

    my $D = dao(SecDBC->new, shared => 1);
    my $czech = "\xC4\x9B\xC5\xA1\xC4\x8D\xC5\x99\xC5\xBE";    # "escrz" s hacky: 5 znaku, 10 bajtu UTF-8
    is($D->name($czech), $czech, 'regrese: VARCHAR(5) odmitl 5 znaku s diakritikou (delka se pocitala v bajtech)');
    ok(!utf8::is_utf8($D->name()), 'ulozena hodnota zustava retezcem bajtu');
    ok(!defined($D->name($czech . 'x')), '6 znaku se do VARCHAR(5) nevejde');
};

section 'DAO: texty chyb a log bez celych hodnot (dao-7)' => sub {
    my $dbc = SecDBC->new;
    my $D   = dao($dbc, shared => 1);
    local $Libs::MyDBI::DAO::LOG_SQL_VALUES = 0;

    $D->name("heslo-" . ('x' x 500) . "\n[Sun Nov 22 10:00:00 2026] 10.0.0.5 [E] FORGED");
    my $text = join('', @{$D->getErrorList()});
    unlike($text, qr/\n/, 'regrese: text chyby obsahoval konec radku z hodnoty (podvrzeny radek logu)');
    unlike($text, qr/FORGED/, 'regrese: text chyby obsahoval celou odmitnutou hodnotu');
    cmp_ok(length($text), '<', 400, 'text chyby ma omezenou delku');
    like($text, qr/VARCHAR.*column_name:name, value:heslo-x+\.\.\., who:/, 'text chyby: typ, sloupec a zkracena hodnota');

    # hodnota obsahujici text "invalid unique data" neni duplicita
    $D->setErrorList({});
    $D->name('zz invalid unique data zz');
    ok($D->error(), 'prilis dlouha hodnota = chyba');
    ok(!$D->existsUniqueError(), 'regrese: existsUniqueError() hledal text i v hodnote z requestu');
    $D->setErrorList({});
    $dbc->{'rows'} = [[1]];
    $D->name('dup');
    $D->flush();
    ok($D->existsUniqueError(), 'skutecna duplicita se dal pozna');
    $dbc->{'rows'} = [];
    $D->clearAllMethod();

    $LOG->reset();
    ($dbc->{'err'}, $dbc->{'errstr'}) = (1054, "Unknown\ncolumn");
    $D->select('1 FROM items WHERE id = ?', ["1\nFORGED"]);
    my $errors = join("\n", @{$LOG->{'error'}});
    like($errors, qr/SELECT 1 FROM items WHERE id = \?,\[1 values\]/, 'DAO select: SQL a pocet hodnot');
    unlike($errors, qr/FORGED/, 'regrese: DAO psal bind hodnoty do chyboveho logu');
    is(scalar(grep { /\n/ } @{$LOG->{'error'}}), 0, 'zadny zaznam chyby neni viceradkovy');
    ($dbc->{'err'}, $dbc->{'errstr'}) = (undef, undef);

    $LOG->reset();
    $D->refreshTABLE('name = ?', ["tajne\nheslo"]);
    unlike(join("\n", @{$LOG->{'info'}}), qr/tajne/, 'regrese: refreshTABLE bez vysledku psal podminky do logu (info)');

    is(Libs::MyDBI::DAO::logValue(undef), 'NULL', 'logValue: undef');
    is(Libs::MyDBI::DAO::logValue("a\r\nb\tc"), 'a  b c', 'logValue: ridici znaky -> mezera');
    is(Libs::MyDBI::DAO::bindLog(['a', 'b'], 'error'), '2 values', 'bindLog: pro error jen pocet');
    is(Libs::MyDBI::DAO::bindLog(['a', undef], 'debug'), 'a,NULL', 'bindLog: pro debug hodnoty');
};

section 'DAO: id session, hesla a tokeny se do logu zmen nepisou cele' => sub {
    # Regrese: zaznam "INSERT DATA table:session sid:<cele id> ..." (uroven info) daval komukoli
    # s pristupem k logu platne id session; stejne se logoval otisk hesla a tokeny.
    my $sid  = 'C0BA94303F44E84F64E65D3E8112707174';
    my $cols = {
        sid       => {COLUMN_PRIMARY => 1, COLUMN_TYPE => 'VARCHAR', COLUMN_SIZE => 40,    COLUMN_NULLABLE => 0, COLUMN_DEF => undef, COLUMN_UNSIGNED => 0, COLUMN_UNIQUE => 0},
        lang      => {COLUMN_PRIMARY => 0, COLUMN_TYPE => 'VARCHAR', COLUMN_SIZE => 5,     COLUMN_NULLABLE => 1, COLUMN_DEF => undef, COLUMN_UNSIGNED => 0, COLUMN_UNIQUE => 0},
        password  => {COLUMN_PRIMARY => 0, COLUMN_TYPE => 'VARCHAR', COLUMN_SIZE => 100,   COLUMN_NULLABLE => 1, COLUMN_DEF => undef, COLUMN_UNSIGNED => 0, COLUMN_UNIQUE => 0},
        api_token => {COLUMN_PRIMARY => 0, COLUMN_TYPE => 'TEXT',    COLUMN_SIZE => 65535, COLUMN_NULLABLE => 1, COLUMN_DEF => undef, COLUMN_UNSIGNED => 0, COLUMN_UNIQUE => 0},
    };
    my $D = dao(SecDBC->new, table => 'session', cols => $cols, shared => 1);
    $D->sid($sid);
    $D->lang('CZE');
    $D->password('otisk-hesla-123');
    $D->api_token('tajny-token-456');
    $LOG->reset();
    $D->logit('test');
    my $log = $LOG->all();
    like($log, qr/DATA table:session/, 'logit zapsal zaznam o zmene') or return;
    unlike($log, qr/\Q$sid\E/, 'regrese: cele id session v logu zmen');
    like($log, qr/sid:C0BA9430\.\.\./, 'id session je zkracene (prvnich 8 znaku staci k dohledani)');
    unlike($log, qr/otisk-hesla-123/, 'regrese: hodnota sloupce password v logu');
    unlike($log, qr/tajny-token-456/, 'regrese: hodnota sloupce api_token v logu');
    like($log, qr/password:\*\*\*\(VARCHAR\)/, 'heslo je nahrazene ***');
    like($log, qr/lang:CZE\(VARCHAR\)/, 'ostatni sloupce se loguji dal');
    $D->clearAllMethod();

    is(Libs::MyDBI::DAO::logColumn('sid', 'kratke'), '***', 'logColumn: kratke sid cele skryte');
    is(Libs::MyDBI::DAO::logColumn('inside', 'hodnota'), 'hodnota', 'logColumn: sloupec, ktery sid jen obsahuje, se nemaskuje');
    is(Libs::MyDBI::DAO::logColumn('name', undef), 'NULL', 'logColumn: undef');
    is(Libs::MyDBI::DAO::logColumn('fullname', "a\nb"), 'a b', 'logColumn: bezna hodnota pres logValue');
};

section 'DAO: drobne chyby (neznamy sloupec, boolean NULL, klic 0, rucni klic, default, refreshTABLE)' => sub {
    my $dbc = SecDBC->new;
    my $D   = dao($dbc);

    $D->getValue('nope', 'value');
    ok(!$D->existsPublicMethodName('nope'), 'regrese: getValue() neznameho sloupce ho zalozil a setter ho pak prijal');
    {
        local $SIG{__WARN__} = sub { };
        ok(!defined($D->nope('x')), 'neznamy sloupec zustava neznamy');
    }
    ok(!grep({ $_ eq 'nope' } @{$D->getChangeList()}), 'neznamy sloupec neni v seznamu zmen');

    ok(!defined($D->isok(undef)), 'boolean undef');
    ok(!$D->error(), 'regrese: nullable BOOLEAN nesel nastavit na NULL');
    $D->setErrorList({});

    # poradi sloupcu v seznamu zmen je abecedni (stejny text SQL pro stejnou sadu sloupcu)
    $D->setChangeList({});
    $D->status('s'); $D->note('n'); $D->name('nm'); $D->active('t'); $D->price('1.5'); $D->isok('t');
    is_deeply($D->getChangeList(), [qw(active isok name note price status)], 'getChangeList je abecedne serazeny');

    # INSERT: prazdna hodnota s retezcovym defaultem
    $D->clearAllMethod();
    $D->setChangeList({});
    $D->status('x');
    $D->status('');
    my ($q, $vals) = $D->createInsertQuery('t');
    like($q, qr/\(`status`\) VALUES \(\?\)$/, 'regrese: retezcovy default sel do textu INSERTu bez uvozovek (VALUES (new))');
    is_deeply($vals, ['new'], 'retezcovy default jako bind hodnota');

    # rucne zadany primarni klic ma prednost pred poslednim id driveru
    $D->clearAllMethod();
    $D->setChangeList({});
    $dbc->{'calls'} = [];
    $dbc->{'lid_calls'} = 0;
    $D->id(77);
    $D->note('rucni klic');
    is($D->flush(), 77, 'regrese: rucne zadany primarni klic nahradilo posledni id driveru (id jineho radku)');
    is($dbc->{'lid_calls'}, 0, 'u rucniho klice se driveru na posledni id neptame');
    $D->commit();

    # primarni klic 0 je platny
    $D->clearAllMethod();
    $D->setChangeList({});
    $D->setPrimaryValue(0);
    $D->setChangeList({});
    ok($D->hasPrimaryValue(), 'hasPrimaryValue: 0 je platny klic');
    $dbc->{'calls'} = [];
    $D->note('radek s klicem 0');
    $D->flush();
    is(scalar($dbc->calls_of('UPDATE')), 1, 'regrese: radek s primarnim klicem 0 se pri flush INSERToval');
    is(scalar($dbc->calls_of('INSERT')), 0, 'klic 0: zadny INSERT');
    $D->commit();

    # refreshTABLE: nenalezeny radek nenecha v objektu radek predchozi
    $dbc->{'rows'} = [{id => 7, name => 'sedm', active => 't', status => 'new', note => undef, isok => undef, price => undef}];
    $D->refreshTABLE('id = ?', [7]);
    is($D->getPrimaryValue(), 7, 'refreshTABLE nacte radek');
    $dbc->{'rows'} = [];
    $D->refreshTABLE('id = ?', [999]);
    ok(!defined($D->getPrimaryValue()), 'regrese: po nenalezenem radku zustal v objektu primarni klic predchoziho (flush by ho prepsal)');
    ok(!defined($D->name()), 'po nenalezenem radku jsou hodnoty vychozi');

    # tabulka/pohled bez primarniho klice se da nacist
    my $vc = cols();
    $vc->{'id'}->{'COLUMN_PRIMARY'} = 0;
    my $vdbc = SecDBC->new(rows => [{id => 3, name => 'pohled'}, {id => 4, name => 'druhy'}]);
    my $DV = dao($vdbc, cols => $vc, rewrite => 0, shared => 1);
    $DV->refreshTABLE('name = ?', ['pohled']);
    is($DV->name(), 'pohled', 'regrese: tabulka nebo pohled bez primarniho klice se nikdy nenacetl; z vice radku plati prvni');

    # sloupec pojmenovany jako interni metoda: kazdy pokus konci stejne, spojeni se neodpojuje
    my $bc = cols();
    $bc->{'error'} = {COLUMN_PRIMARY => 0, COLUMN_TYPE => 'INT', COLUMN_SIZE => 10, COLUMN_NULLABLE => 1, COLUMN_DEF => undef};
    my $bdbc = SecDBC->new(lock => 1);
    my @result;
    foreach my $try (1 .. 3) {
        my $B = eval { Libs::MyDBI::DAO->new('mysql', $bdbc, $LOG, $V, 'bad', $bc, 1, 1) };
        push(@result, ($B ? 'objekt' : 'die'));
    }
    is_deeply(\@result, ['die', 'die', 'die'], 'regrese: po odmitnutem nazvu sloupce vratila dalsi konstrukce objekt jen s casti sloupcu');
    ok(!$bdbc->{'disconnected'}, 'regrese: chyba konstruktoru odpojila sdilene spojeni pool 0');
};

# ===================================================================================================
# 4. Libs::Entities
# ===================================================================================================

{
    package Entities::tEnt::tEnt;
    sub new { my $c = shift; return bless {args => [@_]}, $c; }

    package Entities::tFail::tFail;
    sub new { my ($c, @a) = @_; die "konstruktor selhal\n" if (defined($a[6]) and !ref($a[6]) and ($a[6] eq 'bad')); return bless {}, $c; }

    package Entities::tBroken::tBroken;
    sub new { die "bez tabulky\n"; }

    # entita nad skutecnym DAO a falesnym spojenim (pro kontrolu unikatnosti)
    package Entities::tUniq::tUniq;
    our ($DBC, $LAST_OPTS);
    sub new {
        my ($c, @a) = @_;
        $LAST_OPTS = $a[6];
        my $dao = Libs::MyDBI::DAO->new('mysql', $DBC, $a[1], $a[2], 'items', main::cols(), 1, (ref($a[6]) ? 1 : 0));
        $dao->setPrimaryValue($a[6]) if (defined($a[6]) and !ref($a[6]));
        $dao->setChangeList({});
        return bless {DAORef => $dao}, 'Entities::Entity';
    }

    # entita, jejiz setter konci vyjimkou
    package SecBoomEntity;
    sub new { return bless {cleared => 0}, shift; }
    sub existsPublicMethodName { 1 }
    sub clearAllMethod { $_[0]->{'cleared'}++; }
    sub setUniqueCheckValue { 1 }
    sub existsUniqueError { 0 }
    sub getErrorList { [] }
    sub error { 0 }
    sub boom { die "boom v setteru\n"; }
}
$INC{"Entities/$_/$_.pm"} = 1 foreach (qw(tEnt tFail tBroken tUniq));

require Entities::Entity;
require Libs::Entities;
my $M0 = Libs::MyDBI->new($CONF, $LOG, $V);
my $EN = Libs::Entities->new($CONF, $LOG, $V, $M0, undef, undef);

section 'Libs::Entities: nazev entity se nevykonava jako kod (dao-6)' => sub {
    local $main::PWNED = 0;
    my $evil = q{X; BEGIN { $main::PWNED = 1 } #};
    ok(!defined($EN->createEntityObject($evil)), 'neplatny nazev entity -> undef');
    ok(!$main::PWNED, 'regrese: createEntityObject vykonal nazev entity jako kod (retezcovy eval)');
    ok(!$EN->loadEntity($evil), 'loadEntity s neplatnym nazvem -> 0');
    ok(!$main::PWNED, 'regrese: loadEntity vykonal nazev entity jako kod');
    $EN->unloadEntity($evil);
    ok(!$main::PWNED, 'regrese: unloadEntity vykonal nazev entity jako kod');
    foreach my $bad ('A::B', '../x', 'a b', '', "tEnt\n", undef) {
        ok(!defined($EN->createEntityObject($bad)), 'neplatny nazev -> undef: ' . (defined($bad) ? "'" . join('\n', split(/\n/, $bad, -1)) . "'" : 'undef'));
    }

    my $o = $EN->createEntityObject('tEnt', 5);
    isa_ok($o, 'Entities::tEnt::tEnt', 'platny nazev: objekt');
    is(scalar(@{$o->{'args'}}), 7, 'konstruktor dostal conf, log, validate, dbi, user, web, opts');
    is($o->{'args'}->[-1], 5, 'opts predany konstruktoru');
    ok($EN->loadEntity('tEnt'), 'loadEntity platne entity');
    ok($EN->isExistEntity('tEnt'), 'entita je nactena');
    is_deeply($EN->getEntityObject('tEnt')->{'args'}->[-1], {disable_db_pooler => 1}, 'sdilena instance vznika s disable_db_pooler');
};

section 'Libs::Entities: chyba jedne instance nevyradi entitu' => sub {
    ok($EN->loadEntity('tFail'), 'entita tFail nactena');
    ok(!defined($EN->createEntityObject('tFail', 'bad')), 'konstruktor instance selze -> undef');
    ok($EN->isExistEntity('tFail'), 'regrese: jedna neuspesna instance odregistrovala entitu pro cely proces');

    ok(!$EN->loadEntity('tBroken'), 'entita, jejiz sdilena instance nejde vytvorit, se nenacte');
    ok(!$EN->isExistEntity('tBroken'), 'nenactena entita neexistuje');
    ok(!grep({ $_ eq 'tBroken' } @{$EN->getLoadEntitiesList()}), 'regrese: nenactena entita zustala v seznamu nactenych');

    delete local $CONF->{'pwe'}->{'entities_dir'};
    ok(scalar(grep { $_ eq 'Entities/tEnt/' } @{$EN->getEntitiesResourceBundleDir()}), 'regrese: bez klice pwe.entities_dir mely texty entit cestu bez adresare Entities/');
};

section 'Libs::Entities::validate: vyjimka v setteru neshodi proces (TODO 2/7, dao-4)' => sub {
    my $boom = SecBoomEntity->new;
    $EN->{'entities'}->{'tBoom'} = $boom;
    $LOG->reset();
    my $r = eval { $EN->validate(['Entities::tBoom::boom', 'note', 'x']) };
    is($@, '', 'regrese: vyjimka ze setteru entity opustila validate() - mimo eval stranky ukoncila proces enginu');
    is($r, 'Internal_error-entity_crashed:tBoom:boom', 'validate vraci chybovy klic');
    ok($EN->isExistEntity('tBoom'), 'regrese: entita se po vyjimce odregistrovala (nikdo ji znovu nenacetl)');
    is(scalar(@{$LOG->{'reports'}}), 1, 'hlaseni chyby se odesle');
    like(join("\n", @{$LOG->{'error'}}), qr/boom v setteru/, 'vyjimka je v logu');
    cmp_ok($boom->{'cleared'}, '>=', 2, 'sdilena instance se po vyjimce vycisti');

    # instanci se nepodari vytvorit (napr. vypadek spojeni) -> chybovy klic, ne volani metody nad undef
    $r = eval { $EN->validate(['Entities::tFail::col::bad', 'col', 'x']) };
    is($@, '', 'regrese: neuspesne vytvoreni instance koncilo vyjimkou "Can\'t call method ... on an undefined value"');
    is($r, 'Internal_error-entity_create_failed:tFail', 'validate vraci chybovy klic');
    like($EN->validate(['Entities::Nope::col', 'e', 1]), qr/^Internal_error-entity_not_exist:Nope$/, 'neznama entita (beze zmeny)');
};

section 'Libs::Entities::validate: sdilena instance a stara chyba spojeni (dao-3)' => sub {
    my $dbc = SecDBC->new(lock => 1);
    $EN->{'entities'}->{'Item'} = bless({DAORef => dao($dbc, shared => 1)}, 'Entities::Entity');
    ($dbc->{'err'}, $dbc->{'errstr'}) = (1064, 'chyba po dotazu jineho requestu');
    ok(!defined($EN->validate(['Entities::Item::name', 'name', 'abc'])), 'regrese: stara chyba na spojeni pool 0 znehodnotila platnou hodnotu (error_validate__name)');
    is($EN->validate(['Entities::Item::name', 'name', 'prilis-dlouha']), 'error_validate__name', 'neplatna hodnota se dal odmita');
    ok(!defined($EN->validate(['Entities::Item::name', 'name', 'abc'])), 'chyba predchozi hodnoty neplati pro dalsi');
    ($dbc->{'err'}, $dbc->{'errstr'}) = (undef, undef);
};

section 'Libs::Entities::validate: atribut unique opravdu kontroluje unikatnost' => sub {
    $EN->{'entities'}->{'tUniq'} = bless({}, 'Entities::tUniq::tUniq');

    $Entities::tUniq::tUniq::DBC = SecDBC->new(rows => [[1]]);
    is($EN->validate(['Entities::tUniq::name::0', 'name', 'dup']), 'error_validate_unique__name', 'regrese: atribut unique duplicitu nikdy neodhalil (kontrola bezela jen ve flush)');
    my @sel = $Entities::tUniq::tUniq::DBC->calls_of('SELECT');
    is(scalar(@sel), 1, 'novy radek: jeden dotaz na duplicitu');
    is_deeply($sel[0]->[2], ['dup'], 'novy radek: hleda se hodnota');

    $Entities::tUniq::tUniq::DBC = SecDBC->new(rows => []);
    ok(!defined($EN->validate(['Entities::tUniq::name::0', 'name', 'volne'])), 'volna hodnota projde');

    $Entities::tUniq::tUniq::DBC = SecDBC->new(rows => [[1]]);
    is($EN->validate(['Entities::tUniq::name::7', 'name', 'dup']), 'error_validate_unique__name', 'existujici radek: duplicita u jineho radku');
    @sel = $Entities::tUniq::tUniq::DBC->calls_of('SELECT');
    is_deeply($sel[-1]->[2], ['dup', 7], 'existujici radek: vlastni radek se z kontroly vylucuje');
    is($Entities::tUniq::tUniq::LAST_OPTS, 7, 'ciselny primarni klic: instance se nacita podle nej');

    $Entities::tUniq::tUniq::DBC = SecDBC->new(rows => []);
    $EN->validate(['Entities::tUniq::name::a1b2-uuid', 'name', 'x']);
    is($Entities::tUniq::tUniq::LAST_OPTS, 'a1b2-uuid', 'regrese: neciselny primarni klic (UUID) se bral jako novy radek');
    $EN->validate(['Entities::tUniq::name::a::b', 'name', 'x']);
    is($Entities::tUniq::tUniq::LAST_OPTS, 'a::b', 'primarni klic obsahujici :: se nezkracuje');

    # prazdny primarni klic (parametr prisel prazdny) = novy radek S kontrolou unikatnosti
    $Entities::tUniq::tUniq::DBC = SecDBC->new(rows => [[1]]);
    is($EN->validate(['Entities::tUniq::name::', 'name', 'dup']), 'error_validate_unique__name', 'regrese: s prazdnym primarnim klicem se kontrola unikatnosti preskocila');
    $Entities::tUniq::tUniq::DBC = SecDBC->new(rows => []);
    $EN->validate(['Entities::tUniq::name::0', 'name', 'x']);
    ok(!defined($Entities::tUniq::tUniq::LAST_OPTS), 'primarni klic 0 = novy radek');
    is($EN->validate(['Entities::tUniq::name::-5', 'name', 'x']), 'Internal_error-unknown-primaryID', 'zaporny primarni klic (beze zmeny)');

    $Entities::tUniq::tUniq::DBC = SecDBC->new(rows => [[1]]);
    is($EN->validate(['Entities::tUniq::name::0', 'name', 'prilis-dlouha']), 'error_validate__name', 'neplatna hodnota: chyba validace, ne duplicita');
    is(scalar($Entities::tUniq::tUniq::DBC->calls_of('SELECT')), 0, 'neplatna hodnota se v tabulce nehleda');
};

# ===================================================================================================
# 5. Services::DBTable
# ===================================================================================================

{
    package SecUser;
    sub new { return bless {params => {}, sid => 'C0' . ('a' x 32)}, shift; }
    sub getSid { $_[0]->{'sid'} }
    sub getParam { my ($s, $k, $i, $def) = @_; return (exists($s->{'params'}->{$k}) ? $s->{'params'}->{$k} : $def); }
    sub getValue { my ($s, $k, $i, $def) = @_; return {page => 'tpage', func => 'default'}->{$k} || $def; }

    package SecWeb;
    sub new { return bless {}, shift; }
    sub getScriptName { 'pwe.fcgi' }

    # $DBI pro sluzbu: pocet radku a radky dotazu, volitelne selhani podle textu dotazu. Vse krome
    # select (zapis, commit, zamky) se zaznamenava do 'writes' - sluzba nic takoveho volat nesmi.
    package SecTableDBI;
    our $AUTOLOAD;
    sub new { my ($c, %a) = @_; return bless {driver => 'postgres', calls => [], count => 100, err => 0, writes => [], %a}, $c; }
    sub getDbDriver { $_[0]->{'driver'} }
    sub error { $_[0]->{'err'} }

    sub select {
        my ($s, $dbid, $sql, $binds) = @_;
        push(@{$s->{'calls'}}, [$sql, [@{$binds}], $dbid]);
        $s->{'err'} = (($s->{'fail'} and ($sql =~ $s->{'fail'})) ? 1 : 0);
        return SecSTH->new(rows => []) if ($s->{'err'});
        return SecSTH->new(rows => [[$s->{'count'}]]) if ($sql =~ /^count\(\*\)/);
        return SecSTH->new(rows => [{uid => 1, fullname => 'Jan'}, {uid => 2, fullname => 'Eva'}]);
    }
    sub data_sql { my $s = shift; return [map { $_->[0] } grep { $_->[0] !~ /^count\(\*\)/ } @{$s->{'calls'}}]; }
    sub DESTROY { }

    sub AUTOLOAD {
        my ($s, @a) = @_;
        (my $name = $AUTOLOAD) =~ s/.*:://;
        push(@{$s->{'writes'}}, [$name, @a]);
        return undef;
    }

    # $ENTITIES pro sluzbu: sluzba si nic neuklada, na entity nesmi sahnout vubec
    package SecTableEntities;
    our $AUTOLOAD;
    sub new { return bless {calls => []}, shift; }
    sub DESTROY { }

    sub AUTOLOAD {
        my ($s, @a) = @_;
        (my $name = $AUTOLOAD) =~ s/.*:://;
        push(@{$s->{'calls'}}, [$name, @a]);
        die "sluzba DBTable sahla na entity: $name\n";
    }
}

require Services::DBTable::DBTable;
my $TU   = SecUser->new;
my $TDBI = SecTableDBI->new;
my $TEN  = SecTableEntities->new;
my $T    = Services::DBTable::DBTable->new($CONF, $LOG, $V, $TDBI, $TEN, $TU, SecWeb->new);

my %OPT = (name => 'users-list', query => '* FROM users', conditions => [], ordercolumn => 'uid', orderby => 'DESC', maxrow => 7);
my $TID = 'users-list';    # id tabulky v odkazech = jeji nazev

# Jedno volani genTable; vraci vystupni hash.
sub gen {
    my (%opt) = @_;
    @{$TDBI->{'calls'}} = ();
    return $T->genTable(%OPT, %opt);
}

# Novy request: jen parametry podle argumentu - mezi requesty si sluzba nic nepamatuje.
sub request {
    my (%params) = @_;
    $TU->{'params'}   = {%params};
    $TDBI->{'fail'}   = undef;
    $TDBI->{'count'}  = 100;
    $TDBI->{'driver'} = 'postgres';
}

# parametry requestu z odkazu sablony: "tableid=x&maxrow=25" + dalsi dvojice
sub link_params {
    my ($state, %more) = @_;
    return ((map { split(/=/, $_, 2) } split(/&/, $state)), %more);
}

section 'DBTable: prvni zobrazeni' => sub {
    request();
    my $t = gen();
    is($t->{'select'}, '* FROM users  ORDER BY uid DESC LIMIT 7 OFFSET 0', 'postgres: ORDER BY + LIMIT/OFFSET');
    is($t->{'endpage'}, 15, '100 radku po 7 = 15 stran');
    is($t->{'rowcount'}, 100, 'rowcount');
    is(scalar(@{$t->{'rows'}}), 2, 'radky vysledku');
    is($t->{'id'}, $TID, 'id tabulky v odkazech je jeji nazev');
    is($t->{'name'}, 'users-list', 'name');
    is($t->{'error'}, 0, 'bez chyby');
    is($t->{'script'}, '/pwe.fcgi?page=tpage&func=default', 'script beze zmeny');
    is($t->{'pagestate'},  "tableid=$TID", 'pagestate: vychozi stav = jen tableid');
    is($t->{'orderstate'}, "tableid=$TID", 'orderstate: vychozi stav = jen tableid');
    ok(!exists($t->{'sid'}), 'vystup neobsahuje id session');

    request();
    $TDBI->{'driver'} = 'mariadb';
    $t = gen();
    is($t->{'select'}, '* FROM users  ORDER BY uid DESC LIMIT 0,7', 'mariadb: LIMIT offset,pocet');
};

section 'DBTable: nic se neuklada, stav nese adresa' => sub {

    # regrese: nastaveni kazde tabulky se ukladalo do tabulky dbtable (radek na session a tabulku)
    request();
    @{$TDBI->{'writes'}} = ();
    @{$TEN->{'calls'}}   = ();
    my $t = eval { gen() };
    is($@, '', 'genTable nepotrebuje entity');
    is(scalar(@{$TEN->{'calls'}}), 0, 'regrese: sluzba zakladala entitu DBTable (radek v databazi na kazdou session a tabulku)');
    is(scalar(@{$TDBI->{'writes'}}), 0, 'do databaze jdou jen dotazy SELECT (zadny zapis, commit ani rollback)');
    is(scalar(@{$TDBI->{'calls'}}), 2, 'dva dotazy: pocet radku a radky');
    is_deeply([map { $_->[2] } @{$TDBI->{'calls'}}], ['db1', 'db1'], 'dotazy jdou do databaze z volby dbid');

    # regrese: pro dalsi requesty platil dotaz ulozeny v dbtable, ne ten, ktery stranka prave predala
    request(tableid => $TID, gopage => 2);
    $t = gen(query => '* FROM users WHERE owner = ?', conditions => [5]);
    is($t->{'select'}, '* FROM users WHERE owner = ?  ORDER BY uid DESC LIMIT 7 OFFSET 7', 'plati dotaz, ktery stranka prave predala');
    is_deeply($TDBI->{'calls'}->[-1]->[1], [5], '... i jeho vazane hodnoty');
    request(tableid => $TID, gopage => 2);
    $t = gen(query => '* FROM users WHERE owner = ?', conditions => [6], groupby => 'GROUP BY uid');
    is_deeply($TDBI->{'calls'}->[-1]->[1], [6], 'dalsi request: vazane hodnoty tohoto requestu (zadne z minuleho)');
    like($t->{'select'}, qr/owner = \? GROUP BY uid ORDER BY/, 'groupby tohoto requestu');
    like($TDBI->{'calls'}->[0]->[0], qr/^count\(\*\) FROM \(SELECT \* FROM users WHERE owner = \? GROUP BY uid\)/, 'pocet radku pocita tentyz dotaz');

    # razeni a pocet radku z requestu se do dalsiho requestu neprenesou samy...
    request(tableid => $TID, ordercolumn => 'fullname', orderby => 'ASC', maxrow => 25, nlimit => 5);
    $t = gen();
    is_deeply([@{$t}{qw(ordercolumn orderby maxrow nlimit gopage)}], ['fullname', 'ASC', 25, 5, 1], 'stav z parametru requestu');
    is($t->{'pagestate'},  "tableid=$TID&ordercolumn=fullname&orderby=ASC&maxrow=25&nlimit=5", 'pagestate nese razeni i pocet radku');
    is($t->{'orderstate'}, "tableid=$TID&maxrow=25&nlimit=5", 'orderstate nese pocet radku, razeni si odkaz doplni sam');
    my ($pagestate, $orderstate) = @{$t}{qw(pagestate orderstate)};
    request();
    $t = gen();
    is_deeply([@{$t}{qw(ordercolumn orderby maxrow nlimit)}], ['uid', 'DESC', 7, 10], 'request bez parametru tabulky = vychozi nastaveni stranky');

    # ...nese je odkaz: strankovani zachova razeni, razeni zachova pocet radku
    request(link_params($pagestate, gopage => 3));
    $t = gen();
    is($t->{'select'}, '* FROM users  ORDER BY fullname ASC LIMIT 25 OFFSET 50', 'odkaz strankovani: razeni a pocet radku z adresy, strana 3');
    is($t->{'pagestate'}, $pagestate, 'stav se odkazem nemeni');
    request(link_params($orderstate, ordercolumn => 'uid', orderby => 'ASC'));
    $t = gen();
    is($t->{'select'}, '* FROM users  ORDER BY uid ASC LIMIT 25 OFFSET 0', 'odkaz razeni: novy sloupec, pocet radku z adresy, prvni strana');
    is($t->{'pagestate'}, "tableid=$TID&orderby=ASC&maxrow=25&nlimit=5", 'vychozi sloupec s jinym smerem: v adrese jen smer');

    # hodnoty shodne s vychozimi se do adresy nedavaji
    request(tableid => $TID, ordercolumn => 'uid', orderby => 'DESC', maxrow => 7, nlimit => 10, gopage => 2);
    $t = gen();
    is($t->{'pagestate'}, "tableid=$TID", 'vychozi hodnoty v adrese nejsou');
    is($t->{'gopage'}, 2, 'strana z requestu');

    # sloupec nastaveny kodem, ktery neni identifikator, se do adresy nedava (request by ho neprijal)
    request();
    my $TO = $T->genTableOptions(%OPT);
    $TO->ordercolumn('lower(fullname)');
    $t = $T->genTableData($TO);
    like($t->{'select'}, qr/ORDER BY lower\(fullname\) DESC/, 'sloupec nastaveny kodem se pouzije');
    is($t->{'pagestate'}, "tableid=$TID&orderby=DESC", 'vyraz nastaveny kodem v adrese neni');
    unlike($t->{'pagestate'}, qr/[()'" <>]/, 'adresa stavu neobsahuje znaky, ktere by se musely kodovat');

    # vice tabulek na strance: parametry plati jen pro tabulku, kterou request jmenuje
    request(tableid => 'orders-list', ordercolumn => 'fullname', gopage => 4, maxrow => 30);
    $t = gen();
    is_deeply([@{$t}{qw(ordercolumn gopage maxrow)}], ['uid', 1, 7], 'parametry s cizim tableid se neaplikuji');
    $t = gen(name => 'orders-list');
    is_deeply([@{$t}{qw(ordercolumn gopage maxrow)}], ['fullname', 4, 30], '... a pro jmenovanou tabulku plati');
    request(tablename => 'users-list', gopage => 2);
    $t = gen();
    is($t->{'gopage'}, 2, 'tabulku jde jmenovat i parametrem tablename');
    request(gopage => 5, ordercolumn => 'fullname');
    $t = gen();
    is_deeply([@{$t}{qw(ordercolumn gopage)}], ['uid', 1], 'parametry bez tableid se neaplikuji');

    # id tabulky
    is($T->tableId('users-list'), 'users-list', 'tableId: bezny nazev = id');
    is($T->tableId('a.b_c-1'), 'a.b_c-1', 'tableId: tecka, podtrzitko, pomlcka');
    is($T->tableId(undef), 'table', 'tableId: bez nazvu "table"');
    is($T->tableId(''), 'table', 'tableId: prazdny nazev "table"');
    my $odd = $T->tableId(q{seznam "uzivatelu" & <b>});
    like($odd, qr/\At[0-9a-f]{16}\z/, 'tableId: nazev s jinymi znaky = otisk');
    is($T->tableId(q{seznam "uzivatelu" & <b>}), $odd, 'tableId: otisk je stabilni');
    isnt($T->tableId(q{seznam "uzivatelu" & <i>}), $odd, 'tableId: jiny nazev = jiny otisk');
    like($T->tableId('x' x 65), qr/\At[0-9a-f]{16}\z/, 'tableId: prilis dlouhy nazev = otisk');
    like($T->tableId("\x{10d}aj"), qr/\At[0-9a-f]{16}\z/, 'tableId: nazev s diakritikou = otisk (bez vyjimky)');
    request();
    $t = gen(name => q{seznam "uzivatelu" & <b>});
    is($t->{'id'}, $odd, 'vystup: id je otisk nazvu');
    is($t->{'pagestate'}, "tableid=$odd", 'adresa: otisk nazvu');
    request(tableid => $odd, gopage => 2);
    $t = gen(name => q{seznam "uzivatelu" & <b>});
    is($t->{'gopage'}, 2, 'request s otiskem v tableid plati pro tuto tabulku');
    request();
    $t = gen(name => undef);
    is($t->{'id'}, 'table', 'tabulka bez nazvu ma id "table"');
    $t = gen(id => 'u1');
    is($t->{'id'}, 'u1', 'volba id urcuje id tabulky');
    request(tableid => 'u1', gopage => 2);
    $t = gen(id => 'u1');
    is($t->{'gopage'}, 2, 'request s tableid z volby id');
};

section 'DBTable: ordercolumn z requestu (services-3)' => sub {
    request(tableid => $TID, ordercolumn => 'uid--');
    my $t = gen();
    is($t->{'ordercolumn'}, 'uid', 'regrese: ordercolumn=uid-- prosel a zbytek dotazu vcetne LIMIT se stal komentarem');
    unlike($t->{'select'}, qr/--/, 'dotaz neobsahuje SQL komentar');
    like($t->{'select'}, qr/ LIMIT 7 OFFSET 0$/, 'LIMIT/OFFSET zustava');

    foreach my $bad ('a-b', 'uid;DROP', 'uid desc', '1', 'uid,fullname', 'a.b.c', 'x' x 65, 'uid/**/', 'NULL()', '(SELECT 1)') {
        request(tableid => $TID, ordercolumn => $bad);
        $t = gen();
        is($t->{'ordercolumn'}, 'uid', "ordercolumn '" . substr($bad, 0, 20) . "' se odmitne");
        unlike($t->{'pagestate'}, qr/ordercolumn/, "ordercolumn '" . substr($bad, 0, 20) . "' se nedostane do odkazu");
    }
    foreach my $good ('fullname', 'u.fullname', '_created') {
        request(tableid => $TID, ordercolumn => $good);
        $t = gen();
        is($t->{'ordercolumn'}, $good, "ordercolumn '$good' se prijme");
        like($t->{'select'}, qr/ORDER BY \Q$good\E DESC LIMIT/, "razeni podle '$good'");
    }
    request(tableid => $TID, ordercolumn => ['fullname', 'uid']);
    $t = eval { gen() };
    is($@, '', 'ordercolumn jako pole nekonci vyjimkou');
    is($t->{'ordercolumn'}, 'uid', 'ordercolumn jako pole se ignoruje');

    # seznam povolenych sloupcu
    request(tableid => $TID, ordercolumn => 'password');
    $t = gen(ordercolumns => ['fullname', 'created']);
    is($t->{'ordercolumn'}, 'uid', 'regrese: navstevnik mohl radit podle libovolneho (i nezobrazeneho) sloupce - s ordercolumns jen podle vyjmenovanych');
    request(tableid => $TID, ordercolumn => 'fullname');
    $t = gen(ordercolumns => ['fullname', 'created']);
    is($t->{'ordercolumn'}, 'fullname', 'sloupec ze seznamu ordercolumns se prijme');
    request(tableid => $TID, ordercolumn => 'uid');
    $t = gen(ordercolumns => ['fullname']);
    is($t->{'ordercolumn'}, 'uid', 'vychozi sloupec stranky je povolen vzdy');

    # smer razeni z %opt a hodnota nastavena v kodu
    request();
    $t = gen(orderby => 'ASC; DROP TABLE users');
    is($t->{'orderby'}, 'ASC', 'neplatny smer razeni z voleb = ASC');
    request();
    my $TO = $T->genTableOptions(%OPT);
    $TO->ordercolumn('uid/*x*/');
    $TO->orderby('DESC -- x');
    $t = $T->genTableData($TO);
    unlike($t->{'select'}, qr/--|\/\*|ORDER BY/, 'genTableData: sloupec s komentarem se do dotazu nedostane');
    is($t->{'orderby'}, 'ASC', 'genTableData: neplatny smer nastaveny kodem = ASC');
    unlike($t->{'pagestate'}, qr/--|\/\*|\s/, 'genTableData: neplatne hodnoty se nedostanou do odkazu');

    request(tableid => $TID, orderby => 'ASC');
    $t = gen();
    like($t->{'select'}, qr/ORDER BY uid ASC LIMIT/, 'orderby=ASC z requestu');
    request(tableid => $TID, orderby => 'ASC,(SELECT 1)');
    $t = gen();
    like($t->{'select'}, qr/ORDER BY uid DESC LIMIT/, 'jiny smer nez ASC/DESC z requestu se ignoruje');
};

section 'DBTable: strankovani ma meze (services-4)' => sub {
    request(tableid => $TID, maxrow => 0);
    my $t = eval { gen() };
    is($@, '', 'regrese: maxrow=0 koncilo vyjimkou "Illegal division by zero" (500 a hlaseni chyby na kazdy request)');
    is($t->{'maxrow'}, 7, 'maxrow=0 se ignoruje');

    request(tableid => $TID, maxrow => 2147483647);
    $t = gen();
    is($t->{'maxrow'}, 200, 'regrese: maxrow z requestu bez mezi (cela tabulka v pameti) - strop 200');
    like($t->{'select'}, qr/ LIMIT 200 OFFSET 0$/, 'LIMIT odpovida stropu');
    request(tableid => $TID, maxrow => '99999999999999999999');
    $t = gen();
    is($t->{'maxrow'}, 200, 'nesmyslne dlouhe cislo = strop');
    request(tableid => $TID, maxrow => '1e3');
    $t = gen();
    is($t->{'maxrow'}, 7, 'maxrow, ktere neni cele cislo, se ignoruje');
    request(tableid => $TID, maxrow => 500);
    $t = gen(maxrow_max => 20);
    is($t->{'maxrow'}, 20, 'volba maxrow_max urcuje strop');
    request(tableid => $TID, maxrow => 500);
    {
        local $CONF->{'http'}->{'dbtable_maxrow_max'} = 300;
        $t = gen();
        is($t->{'maxrow'}, 300, 'conf http.dbtable_maxrow_max urcuje vychozi strop');
    }
    request();
    $t = gen(maxrow => 1000);
    is($t->{'maxrow'}, 1000, 'vlastni maxrow stranky nad strop plati (strop je jen pro request)');
    request(tableid => $TID, maxrow => 25);
    $t = gen();
    is($t->{'maxrow'}, 25, 'maxrow v mezich se prijme');

    request(tableid => $TID, gopage => 0);
    $t = gen();
    is($t->{'gopage'}, 1, 'regrese: gopage=0 dalo zaporny OFFSET (chyba SQL, na PostgreSQL zrusena transakce)');
    like($t->{'select'}, qr/ OFFSET 0$/, 'OFFSET neni zaporny');
    request(tableid => $TID, gopage => 999999);
    $t = gen();
    is($t->{'gopage'}, 15, 'gopage za koncem se orizne na posledni stranu');
    like($t->{'select'}, qr/ LIMIT 7 OFFSET 98$/, 'OFFSET posledni strany');
    request(tableid => $TID, gopage => '99999999999999999999');
    $t = gen();
    is($t->{'gopage'}, 15, 'nesmyslne dlouhe cislo strany = posledni strana');
    request(tableid => $TID, gopage => 3);
    $t = gen();
    like($t->{'select'}, qr/ LIMIT 7 OFFSET 14$/, 'gopage=3');
    request(tableid => $TID, gopage => '-1');
    $t = gen();
    is($t->{'gopage'}, 1, 'zaporna strana se ignoruje');

    request(tableid => $TID, nlimit => 9999);
    $t = gen();
    is($t->{'nlimit'}, 50, 'nlimit z requestu ma strop 50');
    cmp_ok(scalar(@{$t->{'pagelist'}}), '<=', 52, 'pocet cisel stranek je omezeny');
    request(tableid => $TID, nlimit => 0);
    $t = gen();
    is($t->{'nlimit'}, 10, 'nlimit=0 se ignoruje');

    # nuly nastavene kodem
    request();
    my $TO = $T->genTableOptions(%OPT);
    $TO->maxrow(0);
    $TO->gopage(0);
    $TO->nlimit(0);
    $t = eval { $T->genTableData($TO) };
    is($@, '', 'maxrow 0 nastavene kodem: zadne deleni nulou');
    is_deeply([$t->{'maxrow'}, $t->{'gopage'}, $t->{'nlimit'}], [7, 1, 10], 'nuly se nahradi vychozimi hodnotami stranky');

    # prazdny vysledek
    request(tableid => $TID, gopage => 4);
    $TDBI->{'count'} = 0;
    $t = gen();
    is_deeply([$t->{'endpage'}, $t->{'gopage'}], [0, 1], 'prazdny vysledek: endpage 0, gopage 1');
    like($t->{'select'}, qr/ OFFSET 0$/, 'prazdny vysledek: OFFSET 0');

    # hodne stran: pocet stran neni nicim omezen (drive se ukladal do sloupce SMALLINT)
    request(tableid => $TID, maxrow => 2, gopage => 35001);
    $TDBI->{'count'} = 70001;
    $t = gen();
    is($t->{'endpage'}, 35001, 'pocet stran nad 32767');
    is($t->{'gopage'}, 35001, 'posledni strana nad 32767');
    like($t->{'select'}, qr/ LIMIT 2 OFFSET 70000$/, 'OFFSET posledni strany');
};

section 'DBTable: vazane hodnoty dotazu' => sub {
    my $caj = "\xC4\x8Daj";    # "caj" s hackem jako bajty UTF-8 (tak prichazi z requestu)
    request();
    my @conds = ("%$caj%", 1);
    my $t = gen(query => '* FROM products WHERE name LIKE ? AND active = ?', conditions => \@conds);
    is($t->{'conditions'}->[0], "%$caj%", 'hodnota s diakritikou jde do dotazu beze zmeny');
    ok(!utf8::is_utf8($t->{'conditions'}->[0]), 'hodnota zustava retezcem bajtu');
    is($TDBI->{'calls'}->[-1]->[1]->[0], "%$caj%", 'do dotazu jde puvodni hodnota');
    is($t->{'conditions'}->[1], 1, 'ciselna hodnota beze zmeny');
    is_deeply($TDBI->{'calls'}->[0]->[1], ["%$caj%", 1], 'stejne hodnoty dostane i dotaz na pocet radku');

    my $TO = $T->genTableOptions(%OPT, conditions => \@conds);
    push(@conds, 'navic');
    is(scalar(@{$TO->conditions()}), 2, 'objekt nastaveni ma vlastni kopii pole hodnot');

    request();
    $t = gen(conditions => 'neni pole');
    is_deeply($t->{'conditions'}, [], 'conditions, ktere nejsou pole = zadne hodnoty');
    $t = gen(conditions => undef);
    is_deeply($t->{'conditions'}, [], 'conditions undef = zadne hodnoty');
};

section 'DBTable: appendurl a script v odkazech (services-9)' => sub {
    request();
    my $t = gen(appendurl => q{q=');alert(1);//});
    unlike($t->{'appendurl'}, qr/['"<>;\\]/, 'regrese: appendurl sel do odkazu (href, onclick) neupraveny');
    is($t->{'appendurl'}, 'q=%27%29%3Balert%281%29%3B//', 'nebezpecne znaky jsou zakodovane jako %XX');
    is($t->{'appendmap'}->{'q'}, q{');alert(1);//}, 'appendmap obsahuje puvodni hodnotu');

    request();
    $t = gen(appendurl => q{q=" autofocus onfocus=alert(1) x="&r=<b>&s=&#39;});
    unlike($t->{'appendurl'}, qr/["<> #;]/, 'uvozovky, mezery, < > # a strednik jsou zakodovane');

    request();
    $t = gen(appendurl => 'stav=paid&tab=1&q=%C4%8Daj&token=YWJj==');
    is($t->{'appendurl'}, 'stav=paid&tab=1&q=%C4%8Daj&token=YWJj==', 'bezny a uz zakodovany appendurl se nemeni');
    is($t->{'appendmap'}->{'token'}, 'YWJj==', 'regrese: appendmap orezal hodnotu za znakem =');
    is($t->{'appendmap'}->{'stav'}, 'paid', 'appendmap: bezna hodnota');

    request();
    $t = gen(appendurl => "q=\xC4\x8Daj 100%");
    is($t->{'appendurl'}, 'q=%C4%8Daj%20100%25', 'diakritika, mezera a samotne procento se zakoduji');

    request();
    $t = gen(script => q{/x'y"/});
    unlike($t->{'script'}, qr/['"]/, 'script: uvozovky a apostrofy zakodovane');
    like($t->{'script'}, qr/pwe\.fcgi\?page=tpage&func=default$/, 'script: adresa stranky beze zmeny');

    # appendurl je vzdy ten z aktualniho volani (zadny ulozeny z minuleho requestu)
    request(tableid => $TID, gopage => 2);
    $t = gen();
    is($t->{'appendurl'}, '', 'bez volby appendurl je prazdny');
    ok(!$t->{'appendmap'}, 'bez volby appendurl neni appendmap');
};

section 'DBTable: reset a resetall' => sub {
    request(tableid => $TID, gopage => 3, ordercolumn => 'fullname', maxrow => 25, reset => 1);
    my $TO = $T->genTableOptions(%OPT);
    is($TO->gopage(), 1, 'reset=1 z requestu: cislo strany se nepouzije');
    is_deeply([$TO->ordercolumn(), $TO->maxrow()], ['fullname', 25], 'reset=1: razeni a pocet radku z requestu plati');

    request(tableid => $TID, gopage => 3, ordercolumn => 'fullname', maxrow => 25, resetall => 1);
    $TO = $T->genTableOptions(%OPT);
    is_deeply([$TO->gopage(), $TO->ordercolumn(), $TO->maxrow()], [1, 'uid', 7], 'resetall=1 z requestu: plati jen hodnoty stranky');

    request(tablename => 'users-list', gopage => 3, reset => 1);
    $TO = $T->genTableOptions(%OPT);
    is($TO->gopage(), 1, 'reset=1 s odpovidajicim tablename plati');

    request(tableid => 'orders-list', reset => 1, resetall => 1, gopage => 3);
    $TO = $T->genTableOptions(%OPT);
    is($TO->gopage(), 1, 'reset pro jinou tabulku: tato tabulka parametry requestu stejne nepouziva');

    request(tableid => $TID, gopage => 3, ordercolumn => 'fullname');
    $TO = $T->genTableOptions(%OPT, reset => 1);
    is_deeply([$TO->gopage(), $TO->ordercolumn()], [1, 'fullname'], 'volba reset => 1 stranky: strana z requestu se nepouzije, razeni ano');
    $TO = $T->genTableOptions(%OPT, reset => 1, gopage => 2);
    is($TO->gopage(), 2, 'volba reset => 1: plati vychozi strana z voleb');
    $TO = $T->genTableOptions(%OPT, resetall => 1);
    is_deeply([$TO->gopage(), $TO->ordercolumn()], [1, 'uid'], 'volba resetall => 1 stranky: z requestu se nepouzije nic');
};

section 'DBTable: chyba dotazu' => sub {

    # razeni podle sloupce, ktery dotaz nezna: vychozi razeni a novy pokus
    request(tableid => $TID, ordercolumn => 'nosuchcol');
    $TDBI->{'fail'} = qr/ORDER BY nosuchcol/;
    @{$TDBI->{'writes'}} = ();
    my $t = eval { gen() };
    is($@, '', 'dotaz s neznamym sloupcem razeni nekonci vyjimkou');
    is($t->{'ordercolumn'}, 'uid', 'neexistujici sloupec razeni z requestu: vystup ma vychozi sloupec');
    is(scalar(@{$t->{'rows'}}), 2, 'po navratu k vychozimu razeni tabulka radky ma');
    is($t->{'error'}, 0, 'opakovany dotaz probehl');
    is_deeply($TDBI->data_sql(), ['* FROM users  ORDER BY nosuchcol DESC LIMIT 7 OFFSET 0', '* FROM users  ORDER BY uid DESC LIMIT 7 OFFSET 0'], 'druhy pokus s vychozim sloupcem');
    unlike($t->{'pagestate'}, qr/nosuchcol/, 'chybny sloupec se nedostane do odkazu strankovani');

    # selze i pocet radku (chybny dotaz stranky): prazdna tabulka, zadna vyjimka
    request(tableid => $TID);
    $TDBI->{'fail'} = qr/./;
    $t = eval { gen() };
    is($@, '', 'chyba dotazu nekonci vyjimkou');
    is_deeply($t->{'rows'}, [], 'chyba dotazu: zadne radky');
    is($t->{'error'}, 1, 'chyba dotazu: error = 1');
    is_deeply([$t->{'endpage'}, $t->{'gopage'}], [0, 1], 'chyba dotazu: endpage 0, gopage 1');
    is(scalar(@{$TDBI->{'writes'}}), 0, 'sluzba na sdilenem spojeni sama nic nepotvrzuje ani nevraci');

    # dlouha volba stranky (drive ji odmitl setter entity podle delky sloupce v dbtable)
    request();
    $t = gen(groupby => 'GROUP BY ' . ('x' x 200));
    like($t->{'select'}, qr/GROUP BY x{200} ORDER BY/, 'dlouhy groupby se pouzije cely (zadne omezeni delkou sloupce)');
};

section 'DBTable: objekt nastaveni a metody pro kompatibilitu' => sub {
    request();
    my $TO = $T->genTableOptions(%OPT, tmpl => 'Pages/x/table.html', dbid => 'db2');
    isa_ok($TO, 'Services::DBTable::Options');
    is_deeply([$TO->id(), $TO->name(), $TO->dbid(), $TO->tmpl(), $TO->page(), $TO->func()], [$TID, 'users-list', 'db2', 'Pages/x/table.html', 'tpage', 'default'], 'hodnoty z voleb');
    is($TO->gopage(5), 5, 'setter vraci nastavenou hodnotu');
    is($TO->gopage(), 5, 'getter');
    ok(!defined($TO->ordercolumn(undef)), 'setter prijme undef');
    my $mirror = $TO->getMirroredData();
    is($mirror->{'gopage'}, 5, 'getMirroredData');
    $mirror->{'gopage'} = 9;
    is($TO->gopage(), 5, 'getMirroredData vraci kopii');
    ok(!$TO->can('sid'), 'objekt nastaveni nema id session');
    ok(!$TO->can('flush'), 'objekt nastaveni neni entita (nema flush)');
    my $t = $T->genTableData($TO);
    is($TDBI->{'calls'}->[-1]->[2], 'db2', 'dotaz jde do databaze z volby dbid');
    is($t->{'tmpl'}, 'Pages/x/table.html', 'tmpl ve vystupu');

    # metody z doby, kdy se nastaveni ukladalo
    @{$TDBI->{'writes'}} = ();
    @{$TDBI->{'calls'}}  = ();
    is($T->resetTableOptions('users-list'), 0, 'resetTableOptions: neni co mazat, vraci 0');
    is($T->resetTableOptions(undef), 0, 'resetTableOptions bez argumentu');
    is(scalar(@{$TDBI->{'writes'}}) + scalar(@{$TDBI->{'calls'}}), 0, 'resetTableOptions na databazi nesahne');
    request();
    ok(!defined($T->existTableOptions('users-list')), 'existTableOptions: request stav tabulky nenese');
    request(tableid => $TID, gopage => 2);
    is($T->existTableOptions('users-list'), 1, 'existTableOptions: request nese stav teto tabulky (tableid)');
    ok(!defined($T->existTableOptions('orders-list')), 'existTableOptions: jina tabulka');
    request(tablename => 'users-list');
    is($T->existTableOptions('users-list'), 1, 'existTableOptions: tablename');
    ok(!defined($T->existTableOptions(undef)), 'existTableOptions bez argumentu');
    is(scalar(@{$TDBI->{'writes'}}) + scalar(@{$TDBI->{'calls'}}), 0, 'existTableOptions na databazi nesahne');
    my $empty = $T->getTableOptions('users-list');
    isa_ok($empty, 'Services::DBTable::Options');
    is_deeply([$empty->id(), $empty->name(), $empty->query()], [$TID, 'users-list', undef], 'getTableOptions: prazdny objekt s id a nazvem');
    is($T->getTableOptions(undef)->id(), 'table', 'getTableOptions bez argumentu');

    # sluzba uz nema uklid tabulky dbtable ani praci s JSON
    ok(!$T->can('cleanupExpired'), 'uklid tabulky dbtable uz neexistuje');
    ok(!$T->can('decodeConditions'), 'vazane hodnoty se neprevadeji pres JSON');
    ok(!-e PWE::TestEnv::root() . '/Entities/DBTable', 'engine nema entitu DBTable');
};

section 'DBTable: texty sluzby' => sub {
    my $dir = PWE::TestEnv::root() . '/Services/DBTable';
    foreach my $file ('rb.tmpl', 'rb_EN.tmpl') {
        open(my $fh, '<', "$dir/$file") or die "$dir/$file: $!";
        my $text = do { local $/; <$fh> };
        close($fh);
        like($text, qr/\n\n\z/, "$file konci prazdnym radkem (pravidlo resource bundle)");
        like($text, qr/rb\.dbtable_pagination\b/, "$file definuje rb.dbtable_pagination (pouziva pagination.html)");
    }
};

# ===================================================================================================
# 6. Sablony sluzby DBTable (render pres Libs::Web::genTmpl nad fixture webem app2)
# ===================================================================================================

SKIP: {
    skip 'chybi Template', 1 unless (eval { require Template; 1 });

    my $E2 = PWE::TestEnv->boot(app => PWE::TestEnv::app2(), core => PWE::TestEnv::root());
    my $W  = $E2->{'WEB'};
    PWE::TestEnv::request($E2, page => 'tPage2', func => 'default');

    section 'sablony DBTable: hodnota appendurl neopusti odkaz' => sub {
        request();
        my $t = gen(appendurl => q{q=');alert(1);//&r=" onfocus=alert(2) x="});
        $t->{'endpage'}  = 3;
        $t->{'gopage'}   = 2;
        $t->{'pagelist'} = [1, 2, 3];
        foreach my $tmpl ('pagination.html', 'pager.html', 'orderby.html') {
            foreach my $ajax (0, 1) {
                my $out = $W->genTmpl("Services/DBTable/$tmpl", table => $t, thname => 'UID', ordercolumn => 'uid', enable_ajax => $ajax);
                unlike($out, qr/'\);alert\(1\)/, "regrese: $tmpl (ajax $ajax) - apostrof z appendurl ukoncil retezec v onclick");
                unlike($out, qr/" onfocus=alert\(2\)/, "regrese: $tmpl (ajax $ajax) - uvozovka z appendurl ukoncila atribut href");
                like($out, qr/tableid=users-list&amp;q=%27/, "$tmpl (ajax $ajax): odkaz nese zakodovany appendurl");
            }
        }
    };

    section 'sablony DBTable: odkazy nesou cely stav tabulky' => sub {

        # regrese navrhu: stav se uz neuklada, takze odkaz strankovani musi nest razeni a pocet radku
        # a odkaz razeni pocet radku - jinak by se klikem na dalsi stranu razeni ztratilo
        request(tableid => $TID, ordercolumn => 'fullname', orderby => 'ASC', maxrow => 25, gopage => 2);
        my $t = gen(appendurl => 'min=8000', ordercolumns => ['uid', 'fullname']);
        is($t->{'gopage'}, 2, 'strana 2 ze 4');
        my $pg = $W->genTmpl('Services/DBTable/pagination.html', table => $t);
        like($pg, qr/href="\/pwe\.fcgi\?page=tpage&amp;func=default&amp;tableid=users-list&amp;ordercolumn=fullname&amp;orderby=ASC&amp;maxrow=25&amp;min=8000&amp;gopage=3"/, 'pagination.html: odkaz na dalsi stranu nese razeni, pocet radku a filtr');
        my @links = $pg =~ /href="([^"]*)"/g;
        cmp_ok(scalar(@links), '>=', 4, 'pagination.html: odkazy stran');
        is(scalar(grep { !/tableid=users-list&amp;ordercolumn=fullname&amp;orderby=ASC&amp;maxrow=25&amp;min=8000&amp;gopage=\d+\z/ } @links), 0, 'pagination.html: kazdy odkaz nese cely stav');
        my $pager = $W->genTmpl('Services/DBTable/pager.html', table => $t);
        like($pager, qr/tableid=users-list&amp;ordercolumn=fullname&amp;orderby=ASC&amp;maxrow=25&amp;min=8000&amp;gopage=1"/, 'pager.html: odkaz zpet nese cely stav');
        like($pager, qr/tableid=users-list&amp;ordercolumn=fullname&amp;orderby=ASC&amp;maxrow=25&amp;min=8000&amp;gopage=3"/, 'pager.html: odkaz dal nese cely stav');
        my $ob = $W->genTmpl('Services/DBTable/orderby.html', table => $t, thname => 'UID', ordercolumn => 'uid');
        like($ob, qr/href="\/pwe\.fcgi\?page=tpage&amp;func=default&amp;tableid=users-list&amp;maxrow=25&amp;min=8000&amp;ordercolumn=uid&amp;orderby=DESC"/, 'orderby.html: odkaz nese pocet radku a filtr, razeni doplnuje sam');
        unlike($ob, qr/gopage=/, 'orderby.html: nove razeni zacina od prvni strany');
        unlike($ob, qr/ordercolumn=fullname/, 'orderby.html: odkaz nenese puvodni sloupec razeni');
        $ob = $W->genTmpl('Services/DBTable/orderby.html', table => $t, thname => 'NAME', ordercolumn => 'fullname');
        like($ob, qr/ordercolumn=fullname&amp;orderby=DESC"/, 'orderby.html: aktualni sloupec nabizi opacny smer');
        like($ob, qr/fa-sort-up/, 'orderby.html: aktualni sloupec ma sipku');

        # vlastni script predany sablone
        $pg = $W->genTmpl('Services/DBTable/pagination.html', table => $t, script => '/x.cgi?page=jina');
        like($pg, qr/href="\/x\.cgi\?page=jina&amp;tableid=users-list&amp;ordercolumn=fullname&amp;orderby=ASC&amp;maxrow=25&amp;min=8000&amp;gopage=3"/, 'pagination.html: vlastni script, stav zustava');
    };

    section 'sablony DBTable: prazdny vysledek a prepinace ajaxu' => sub {
        my %table = (id => 5, gopage => 1, endpage => 0, pagelist => [1], nlimit => 10, script => 'pwe.fcgi?page=x&func=default', appendurl => '', ordercolumn => 'uid', orderby => 'ASC');
        my $pg = $W->genTmpl('Services/DBTable/pagination.html', table => \%table);
        unlike($pg, qr/gopage=0/, 'regrese: pagination.html tisklo pro prazdny vysledek odkaz na stranu 0');
        unlike($pg, qr/page-item/, 'prazdny vysledek: zadne strankovani');
        my $pager = $W->genTmpl('Services/DBTable/pager.html', table => \%table);
        unlike($pager, qr/gopage=2/, 'regrese: pager.html nabizel pro prazdny vysledek dalsi stranu');
        unlike($pager, qr/gopage=0/, 'pager: zadny odkaz na stranu 0');
        my $disabled = () = $pager =~ /page-item disabled/g;
        is($disabled, 2, 'pager: prazdny vysledek ma oba odkazy disabled');

        %table = (id => 5, gopage => 2, endpage => 3, pagelist => [1, 2, 3], nlimit => 10, script => 'pwe.fcgi?page=x&func=default', appendurl => '', ordercolumn => 'uid', orderby => 'ASC');
        my $ob = $W->genTmpl('Services/DBTable/orderby.html', table => \%table, thname => 'UID', ordercolumn => 'uid', ajaxjson => 1);
        like($ob, qr/data-pwe-href="[^"]+" onclick="replaceHTML\(this\.getAttribute\(/, 'regrese: orderby.html ignoroval argument ajaxjson (fungoval jen pres enable_ajax)');
        $ob = $W->genTmpl('Services/DBTable/orderby.html', table => \%table, thname => 'UID', ordercolumn => 'uid', ajaxhtml => 1);
        like($ob, qr/data-pwe-href="[^"]+" onclick="replaceHTMLSimple\(this\.getAttribute\(/, 'orderby.html: argument ajaxhtml');
        $ob = $W->genTmpl('Services/DBTable/orderby.html', table => \%table, thname => 'UID', ordercolumn => 'uid');
        like($ob, qr/href="pwe\.fcgi\?page=x&amp;func=default&amp;tableid=5&amp;ordercolumn=uid&amp;orderby=DESC"/, 'orderby.html bez ajaxu: bezny odkaz (beze zmeny)');
        $pager = $W->genTmpl('Services/DBTable/pager.html', table => \%table, ajaxjson => 1);
        like($pager, qr/data-pwe-href="[^"]+" onclick="replaceHTML\(this\.getAttribute\(/, 'regrese: pager.html ignoroval argument ajaxjson');
        $pager = $W->genTmpl('Services/DBTable/pager.html', table => \%table);
        like($pager, qr/href="pwe\.fcgi\?page=x&amp;func=default&amp;tableid=5&amp;gopage=1"/, 'pager.html bez ajaxu: bezny odkaz (beze zmeny)');
        $pg = $W->genTmpl('Services/DBTable/pagination.html', table => \%table, ajaxhtml => 1);
        like($pg, qr/data-pwe-href="[^"]+" onclick="replaceHTMLSimple\(this\.getAttribute\(/, 'pagination.html: argument ajaxhtml');
    };

    PWE::TestEnv::finish($E2);
}

done_testing();
