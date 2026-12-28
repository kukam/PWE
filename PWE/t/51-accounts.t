#!/usr/bin/env perl
# Ucty: entita Account, sluzba Services::Accounts a stranka Pages::account.
#   A. soubory: sablony bez vlozeneho skriptu, stylu a obsluhy udalosti, formulare s tokenem, texty
#      rb pro oba jazyky, konvence modulu
#   B. web z generatoru (make new --db <profil> --accounts); sluzba v procesu testu: zalozeni uctu,
#      prihlaseni, odhlaseni, limity, registrace, potvrzeni e-mailu, obnova a zmena hesla, pozvanka,
#      e-maily, odkazy, ukonceni session
#   C. stranka pres Libs::Pages::callPageFunc: formulare, chyby, stavove kody, escapovani, jazyk
#   D. cely engine (pwe.fcgi jako CGI) s cookie a tokenem proti CSRF: GET formulare a POST akce
#   E. soubeh: jednorazovy odkaz pouzity vice procesy najednou
# Bez databaze bezi B-E nad maketou zakladni tridy entit (tabulky account, session a mailqueue
# v souborech webu); skutecne entity, sluzby a stranka bezi nad ni beze zmeny.
# Se skutecnou databazi: PWE_TEST_ACCOUNTS_DB=<profil>:<host> (napr. mariadb:mariadb; prazdna
# databaze pwe, uzivatel i heslo pwe jako ve vyvojovem stacku) - tytez scenare nad tabulkami
# z kroku migrace.
# Cas ridi promenna $main::NOW pres CORE::GLOBAL::time (musi byt nastaveno pred nactenim enginu).
use strict;
use warnings;

our $NOW;

BEGIN {
    no warnings 'once';
    *CORE::GLOBAL::time = sub () { return (defined($main::NOW) ? $main::NOW : CORE::time()); };
}

use Test::More;
use FindBin;
use File::Temp qw(tempdir);
use Data::Dumper ();
use Digest::SHA qw(sha256_hex);
use MIME::QuotedPrint qw(decode_qp);
use POSIX ();
use Storable ();
use lib "$FindBin::Bin/lib";
use lib "$FindBin::Bin/../tools/lib";
use PWE::TestEnv;
use PWE::TestWeb;

plan skip_all => 'chybi Template / CGI::Fast (spust v kontejneru: make test)' unless (eval { require Template; require CGI::Fast; require PWE::ToolEnv; 1 });
PWE::ToolEnv->import(qw(run_cgi parse_response));

my $LIVE = $ENV{'PWE_TEST_ACCOUNTS_DB'};
my ($MODE, $DBHOST) = ('maketa', undef);
if (defined($LIVE) and length($LIVE)) {
    die "PWE_TEST_ACCOUNTS_DB ma byt <mariadb|mysql|postgres>:<host>\n" unless ($LIVE =~ /\A(mariadb|mysql|postgres):([A-Za-z0-9_.\-]+)\z/);
    ($MODE, $DBHOST) = ($1, $2);
}
my $FAKE = (($MODE eq 'maketa') ? 1 : 0);

my $ROOT = PWE::TestEnv::root();
my $TMP  = tempdir('pwe-t51-XXXXXX', TMPDIR => 1, CLEANUP => 1);
my $WEB  = "$TMP/t51.web";
my $RUN  = lc(sprintf('%x%x', $$, CORE::time() & 0xffff));
my $PW   = 'Tajne-heslo-51';
my $PW2  = 'Jine-heslo-0051';

sub put   { return PWE::TestWeb::put(@_); }
sub slurp { return PWE::TestWeb::slurp(@_); }

# =====================================================================================================
# A. soubory stranky, sluzby a entity
# =====================================================================================================
my $PDIR = "$ROOT/Pages/account";
my $SDIR = "$ROOT/Services/Accounts";
my @VIEW = qw(login signed register forgot reset confirm password);

# klice textu "SET rb.<klic> = ..." jednoho souboru
sub rb_keys {
    my ($file) = @_;
    my $text = slurp($file);
    my %key  = map { $_ => 1 } ($text =~ /\[%\s*SET\s+rb\.([A-Za-z0-9_.]+)\s*=/g);
    return \%key;
}

{
    foreach my $view (@VIEW, 'main', 'msg') {
        ok(-f "$PDIR/$view.html", "sablona Pages/account/$view.html existuje");
    }

    my $forms = 0;
    foreach my $file (sort glob("$PDIR/*.html"), "$ROOT/templates/form_field.html", "$ROOT/templates/csrf.html", "$ROOT/templates/messenger.html") {
        (my $name = $file) =~ s{\A\Q$ROOT\E/}{};
        my $text = slurp($file);
        unlike($text, qr/<script/i,                  "$name: bez znacky script");
        unlike($text, qr/<style/i,                   "$name: bez znacky style");
        unlike($text, qr/\bstyle\s*=\s*["']/i,       "$name: bez atributu style");
        unlike($text, qr/[\s"']on[a-z]+\s*=\s*["']/i, "$name: bez obsluhy udalosti (on...=)");
        unlike($text, qr/javascript:/i,              "$name: bez adresy javascript:");
        next unless ($name =~ m{\APages/account/});

        # kazda vypsana hodnota jde pres filtr (direktivy bez vystupu a vlozene sablony se preskakuji)
        my @raw;
        foreach my $dir ($text =~ /\[%(.*?)%\]/gs) {
            next if ($dir =~ /\A\s*(?:#|PROCESS\b|INCLUDE\b|IF\b|ELSIF\b|ELSE\b|END\b|SET\b|FOREACH\b)/);
            push(@raw, $dir) unless ($dir =~ /\|\s*(?:html|uri)\s*\z/);
        }
        is_deeply(\@raw, [], "$name: kazda vypsana hodnota jde pres filtr html nebo uri");

        while ($text =~ /(<form\b.*?<\/form>)/gs) {
            my $form = $1;
            $forms++;
            like($form, qr/\A<form action="\[% script_name \| html %\]" method="POST">/, "$name: formular posila POST na adresu skriptu");
            like($form, qr/\[% INCLUDE templates\/csrf\.html %\]/,                       "$name: formular vklada token proti CSRF");
            like($form, qr/<input type="hidden" name="page" value="account" \/>/,        "$name: formular nese skryte pole page");
            like($form, qr/<input type="hidden" name="func" value="(?:login|logout|register|confirm|forgot|reset|password)" \/>/, "$name: formular nese skryte pole func");
        }
    }
    is($forms, 7, 'kazdy pohled ma prave jeden formular (7 akci menicich data)');

    # texty: stejne klice v obou jazycich, soubory konci prazdnym radkem
    foreach my $dir ($PDIR, $SDIR) {
        (my $name = $dir) =~ s{\A\Q$ROOT\E/}{};
        my ($cz, $en) = (rb_keys("$dir/rb.tmpl"), rb_keys("$dir/rb_EN.tmpl"));
        cmp_ok(scalar(keys %{$cz}), '>=', 10, "$name/rb.tmpl ma texty");
        is_deeply([sort keys %{$en}], [sort keys %{$cz}], "$name: rb.tmpl a rb_EN.tmpl maji stejne klice");
        foreach my $file ("$dir/rb.tmpl", "$dir/rb_EN.tmpl") {
            like(slurp($file), qr/\n\n\z/, "$file konci prazdnym radkem");
            unlike(slurp($file), qr/<[a-z]/i, "$file: texty bez znacek HTML");
        }
        like(slurp("$dir/rb.tmpl"), qr/[\xc3-\xc5][\x80-\xbf]/, "$name/rb.tmpl je cesky s diakritikou");
        unlike(slurp("$dir/rb_EN.tmpl") =~ s/\[%\s*#.*?%\]//gsr, qr/[\xc3-\xc5][\x80-\xbf]/, "$name/rb_EN.tmpl nema ceske texty");
    }

    # kazdy text, ktery sablona nebo kod pouziva, existuje
    my $have = rb_keys("$PDIR/rb.tmpl");
    my %used;
    foreach my $file (sort glob("$PDIR/*.html")) {
        $used{$_} = 1 foreach (slurp($file) =~ /\brb\.(account\.[a-z0-9_]+)/g);
    }
    $used{"account.title_$_"} = 1 foreach (@VIEW);
    my $code = slurp("$PDIR/account.pm");
    $used{$_} = 1 foreach ($code =~ /'(account\.[a-z0-9_]+)'/g);
    $used{"msg.$_"} = 1 foreach (grep { $_ !~ /\Aerror_(?:form|token|exist__token)\z/ } ($code =~ /'((?:ok|error)_[a-z0-9_]+)'/g));
    $used{"msg.error_exist__$_"} = 1 foreach (qw(email password password2 password_old));
    is_deeply([grep { !$have->{$_} } sort keys %used], [], 'stranka: kazdy pouzity text je v rb.tmpl');
    is_deeply([grep { !$used{$_} } sort keys %{$have}], [], 'stranka: rb.tmpl nema nepouzity text');

    my $mail = rb_keys("$SDIR/rb.tmpl");
    my @need = ('accounts.mail_hello', 'accounts.mail_signature', map { my $k = $_; map { "accounts.mail_${k}_$_" } qw(subject intro note) } qw(verify reset invite exists));
    is_deeply([sort keys %{$mail}], [sort @need], 'sluzba: texty e-mailu pro vsechny ctyri druhy');

    # konvence modulu
    foreach my $file ("$ROOT/Entities/Account/Account.pm", "$SDIR/Accounts.pm", "$PDIR/account.pm") {
        (my $name = $file) =~ s{\A\Q$ROOT\E/}{};
        my $text = slurp($file);
        unlike($text, qr/[^\x00-\x7f]/,          "$name: jen ASCII");
        like($text, qr/^use strict;/m,           "$name: use strict");
        like($text, qr/^sub KOMODO \{\n    return;/m, "$name: mrtvy blok KOMODO");
        unlike($text, qr/^\s*use Libs::/m,       "$name: zadne use Libs::");
        like($text, qr/^=head1 NAME\n/m,         "$name: POD NAME");
        my @nopod = grep { $text !~ /^=head2 B<\[(?:Public|Private)\] \Q$_\E\(.*?\n=cut\n\n(?:#[^\n]*\n)?sub \Q$_\E \{/ms } ($text =~ /^sub ([A-Za-z_0-9]+) \{/mg);
        is_deeply(\@nopod, [], "$name: kazda metoda ma POD");
    }
    unlike(slurp("$SDIR/Accounts.pm"), qr/HTTP_HOST/, 'sluzba necte hlavicku Host');
    unlike(slurp("$SDIR/Accounts.pm") . $code, qr/\bsleep\b/, 'sluzba ani stranka neuspavaji proces');
}

# =====================================================================================================
# B. web z generatoru doplneny o ucty
# =====================================================================================================

# Maketa Entities::Entity: tabulky account, session a mailqueue v souborech webu (t51store/).
# Lezi ve webu, takze ma v @INC prednost pred zakladni tridou enginu; entity enginu nad ni bezi
# beze zmeny. Zapis je okamzity (commit nic nedela), zamek souboru dela z kazde operace celek.
my $FAKE_ENTITY = <<'FAKE';
package Entities::Entity;

use strict;
use Fcntl qw(:flock);
use Storable ();

our $AUTOLOAD;

my %TABLE = (
    'account' => {
        'pk' => 'uid', 'auto' => 1, 'unique' => ['email'], 'def' => {'active' => 1},
        'size' => {'email' => 254, 'password_hash' => 255, 'name' => 120, 'groups' => 255, 'token_type' => 16, 'lang' => 32},
        'cols' => [qw(uid email password_hash name groups active email_verified token_hash token_type token_expire lang last_login updated created)],
    },
    'session' => {
        'pk' => 'sid', 'auto' => 0, 'unique' => [], 'def' => {'admin' => 'f', 'lang' => 'CZE'}, 'size' => {},
        'cols' => [qw(sid useragent ipaddres admin messenger lang expire uid updated created)],
    },
    'mailqueue' => {
        'pk' => 'mid', 'auto' => 1, 'unique' => [], 'def' => {'sendstatus' => 'N'}, 'size' => {},
        'cols' => [qw(mid mailfrom mailto cc bcc replyto returnpath errorto subject text textalt attachment sendstatus started updated created)],
    },
);

my $DIR;

sub _now {
    my @t = gmtime(time());
    return sprintf('%04d-%02d-%02d %02d:%02d:%02d', $t[5] + 1900, $t[4] + 1, $t[3], $t[2], $t[1], $t[0]);
}

# nacte tabulku pod zamkem, zavola $code->($data) a pri $write ji ulozi
sub _with {
    my ($table, $write, $code) = @_;
    mkdir($DIR) unless (-d $DIR);
    open(my $lock, '>>', "$DIR$table.lock") or die "T51: $DIR$table.lock: $!\n";
    flock($lock, ($write ? LOCK_EX : LOCK_SH)) or die "T51: flock: $!\n";
    my $file = "$DIR$table.sto";
    my $data = ((-s $file) ? Storable::retrieve($file) : {'seq' => 0, 'rows' => []});
    my $ret  = $code->($data);
    if ($write) {
        Storable::nstore($data, "$file.$$") or die "T51: $file: $!\n";
        rename("$file.$$", $file) or die "T51: $file: $!\n";
    }
    close($lock);
    return $ret;
}

# podminka "a = ? AND b <> ? AND c < ? AND d IS NULL" -> funkce nad radkem; NULL nevyhovi zadnemu porovnani
sub _where {
    my ($where, $bind) = @_;
    my @bind = @{$bind || []};
    my @test;
    foreach my $part (split(/\s+AND\s+/i, $where)) {
        if ($part =~ /\A\s*`?([a-z_]+)`?\s+IS\s+NULL\s*\z/i) {
            push(@test, [$1, 'null']);
            next;
        }
        $part =~ /\A\s*`?([a-z_]+)`?\s*(=|<>|!=|<)\s*\?\s*\z/ or die "T51: neznama podminka '$part'\n";
        die "T51: chybi hodnota podminky '$part'\n" unless (@bind);
        push(@test, [$1, $2, shift(@bind)]);
    }
    die "T51: podminka '$where' ma hodnoty navic\n" if (@bind);
    return sub {
        my $row = shift;
        foreach my $t (@test) {
            my ($col, $op, $want) = @{$t};
            my $have = $row->{$col};
            if ($op eq 'null') {
                return 0 if (defined($have));
                next;
            }
            return 0 unless (defined($have) and defined($want));
            return 0 if ($op eq '='  and $have ne $want);
            return 0 if (($op eq '<>' or $op eq '!=') and $have eq $want);
            return 0 if ($op eq '<'  and !($have < $want));
        }
        return 1;
    };
}

sub new {
    my ($class, $conf, $log, $validate, $dbi, $user, $web, $dbid, $table, $opts) = @_;

    my $T = $TABLE{$table} or die "T51: tabulka '$table' v makete neni\n";
    $DIR = $conf->getHome();
    $DIR =~ s{/*\z}{/t51store/};

    my $self = bless({'table' => $table, 'T' => $T, 'errors' => []}, $class);
    $self->_clear();

    my $test = undef;
    if (ref($opts) eq 'HASH' and defined($opts->{'where'})) {
        $test = _where($opts->{'where'}, $opts->{'conds'});
    } elsif (defined($opts) and !ref($opts) and length($opts)) {
        $test = _where("$T->{'pk'} = ?", [$opts]);
    }
    if ($test) {
        my ($row) = _with($table, 0, sub { return [grep { $test->($_) } @{$_[0]->{'rows'}}]; })->[0];
        if ($row) {
            $self->{'value'}   = {%{$row}};
            $self->{'pk'}      = $row->{$T->{'pk'}};
            $self->{'changed'} = {};
        }
    }

    return $self;
}

sub _clear {
    my $self = shift;
    my $T    = $self->{'T'};
    $self->{'value'}   = {map { $_ => undef } @{$T->{'cols'}}};
    $self->{'changed'} = {};
    $self->{'pk'}      = undef;
    foreach my $col (keys %{$T->{'def'}}) {
        $self->{'value'}->{$col}   = $T->{'def'}->{$col};
        $self->{'changed'}->{$col} = 1;
    }
}

sub DAORef                 { return $_[0]; }
sub setWhoCallingMe        { return; }
sub logit                  { return; }
sub getTableName           { return $_[0]->{'table'}; }
sub getMethodList          { return [@{$_[0]->{'T'}->{'cols'}}]; }
sub getPrimaryColumnName   { return $_[0]->{'T'}->{'pk'}; }
sub getPrimaryValue        { return $_[0]->{'pk'}; }
sub hasPrimaryValue        { return ((defined($_[0]->{'pk'}) and length($_[0]->{'pk'})) ? 1 : 0); }
sub getMirroredData        { return {%{$_[0]->{'value'}}}; }
sub getChangeList          { return [sort keys %{$_[0]->{'changed'}}]; }
sub getErrorList           { return $_[0]->{'errors'}; }
sub existsPublicMethodName { return ((defined($_[1]) and exists($_[0]->{'value'}->{$_[1]})) ? 1 : 0); }
sub error                  { return (@{$_[0]->{'errors'}} ? 1 : 0); }
sub existsUniqueError      { return ((grep { /invalid unique data/ } @{$_[0]->{'errors'}}) ? 1 : 0); }
sub commit                 { $_[0]->{'changed'} = {}; return; }
sub select                 { die "T51: maketa nezna SELECT '$_[1]'\n"; }

sub setErrorList {
    my ($self, $text) = @_;
    if (ref($text) eq 'HASH') { $self->{'errors'} = []; }
    else                      { push(@{$self->{'errors'}}, $text); }
}

sub rollback {
    my $self = shift;
    $self->_clear();
    $self->{'errors'} = [];
}

sub flush {
    my $self = shift;

    return undef if (@{$self->{'errors'}});
    return $self->{'pk'} unless (%{$self->{'changed'}});

    my $T  = $self->{'T'};
    my $pk = $T->{'pk'};

    return _with($self->{'table'}, 1, sub {
        my $data = shift;
        my ($mine) = (defined($self->{'pk'}) ? (grep { $_->{$pk} eq $self->{'pk'} } @{$data->{'rows'}}) : ());

        foreach my $col (@{$T->{'unique'}}, $pk) {
            my $value = $self->{'value'}->{$col};
            next unless ($self->{'changed'}->{$col} and defined($value));
            next unless (grep { defined($_->{$col}) and $_->{$col} eq $value and !($mine and $_ == $mine) } @{$data->{'rows'}});
            push(@{$self->{'errors'}}, (defined($self->{'pk'}) ? 'Update' : 'Insert') . " invalid unique data : table:$self->{'table'}, column_name:$col");
            return undef;
        }

        if (defined($self->{'pk'})) {
            return $self->{'pk'} unless ($mine);
            $mine->{$_} = $self->{'value'}->{$_} foreach (keys %{$self->{'changed'}});
            $mine->{'updated'} = _now();
            return $self->{'pk'};
        }

        my %row = %{$self->{'value'}};
        $row{$pk} = ++$data->{'seq'} if ($T->{'auto'});
        die "T51: radek tabulky $self->{'table'} bez primarniho klice\n" unless (defined($row{$pk}));
        $row{'created'} = _now();
        push(@{$data->{'rows'}}, \%row);
        $self->{'pk'} = $self->{'value'}->{$pk} = $row{$pk};
        return $self->{'pk'};
    });
}

sub DELETE_ROW {
    my $self = shift;
    return unless (defined($self->{'pk'}));
    my $pk = $self->{'T'}->{'pk'};
    _with($self->{'table'}, 1, sub { my $d = shift; $d->{'rows'} = [grep { $_->{$pk} ne $self->{'pk'} } @{$d->{'rows'}}]; return 1; });
    return;
}

# "FROM <tabulka> WHERE <podminka>"
sub delete {
    my ($self, $sql, $bind) = @_;
    $sql =~ /\AFROM\s+`?\Q$self->{'table'}\E`?\s+WHERE\s+(.+)\z/s or die "T51: maketa nezna DELETE '$sql'\n";
    my $test  = _where($1, $bind);
    my $count = _with($self->{'table'}, 1, sub {
        my $d    = shift;
        my @keep = grep { !$test->($_) } @{$d->{'rows'}};
        my $n    = @{$d->{'rows'}} - @keep;
        $d->{'rows'} = \@keep;
        return $n;
    });
    return ($count || '0E0');
}

# "<tabulka> SET a = NULL, b = CURRENT_TIMESTAMP, c = ? WHERE <podminka>"
sub update {
    my ($self, $sql, $bind) = @_;
    $sql =~ /\A`?\Q$self->{'table'}\E`?\s+SET\s+(.+?)\s+WHERE\s+(.+)\z/s or die "T51: maketa nezna UPDATE '$sql'\n";
    my ($set, $where) = ($1, $2);
    my @bind = @{$bind || []};
    my %new;
    foreach my $part (split(/\s*,\s*/, $set)) {
        $part =~ /\A`?([a-z_]+)`?\s*=\s*(\?|NULL|CURRENT_TIMESTAMP)\z/ or die "T51: neznamy zapis '$part'\n";
        die "T51: sloupec '$1' tabulka $self->{'table'} nema\n" unless (exists($self->{'value'}->{$1}));
        $new{$1} = (($2 eq '?') ? shift(@bind) : (($2 eq 'NULL') ? undef : _now()));
    }
    my $test  = _where($where, \@bind);
    my $count = _with($self->{'table'}, 1, sub {
        my $d = shift;
        my $n = 0;
        foreach my $row (grep { $test->($_) } @{$d->{'rows'}}) {
            $row->{$_} = $new{$_} foreach (keys %new);
            $n++;
        }
        return $n;
    });
    return ($count || '0E0');
}

sub AUTOLOAD {
    my $self = shift;
    my $name = $AUTOLOAD;
    $name =~ s/.*:://;
    return if ($name eq 'DESTROY');

    die "T51: tabulka $self->{'table'} nema sloupec ani metodu '$name'\n" unless (exists($self->{'value'}->{$name}));
    return $self->{'value'}->{$name} unless (@_);

    my $value = shift;
    if (ref($value) eq 'SCALAR') {
        $value = ((${$value} =~ /\ANULL\z/i) ? undef : _now());
    }
    $value = undef if (defined($value) and !ref($value) and $value eq '');

    my $size = $self->{'T'}->{'size'}->{$name};
    if (defined($value) and $size and length($value) > $size) {
        push(@{$self->{'errors'}}, "Invalid write data : VARCHAR(size:$size), table:$self->{'table'}, column_name:$name");
        return undef;
    }

    $self->{'value'}->{$name}   = $value;
    $self->{'changed'}->{$name} = 1;
    return $value;
}

1;
FAKE

# Kroky migrace uctu - stejne jako v dokumentaci (docs/11, oddil Ucty) a ve vystupu generatoru.
my %MIGRATION = (
    'mysql' => [
        "CREATE TABLE `mailqueue` (
          `mid` int unsigned NOT NULL AUTO_INCREMENT,
          `mailfrom` varchar(256) NOT NULL,
          `mailto` text NOT NULL,
          `cc` text DEFAULT NULL,
          `bcc` text DEFAULT NULL,
          `replyto` text DEFAULT NULL,
          `returnpath` varchar(256) DEFAULT NULL,
          `errorto` varchar(256) DEFAULT NULL,
          `subject` text NOT NULL,
          `text` mediumtext NOT NULL,
          `textalt` mediumtext DEFAULT NULL,
          `attachment` mediumblob DEFAULT NULL,
          `sendstatus` enum ('Y', 'N', 'E') NOT NULL DEFAULT 'N',
          `started` datetime NOT NULL DEFAULT CURRENT_TIMESTAMP,
          `updated` timestamp NULL DEFAULT NULL ON UPDATE CURRENT_TIMESTAMP,
          `created` timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP,
          PRIMARY KEY (`mid`),
          KEY `sendstatus` (`sendstatus`)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb3 COLLATE=utf8mb3_czech_ci;",
        "CREATE TABLE `account` (
          `uid` int unsigned NOT NULL AUTO_INCREMENT,
          `email` varchar(254) NOT NULL,
          `password_hash` varchar(255) DEFAULT NULL,
          `name` varchar(120) DEFAULT NULL,
          `groups` varchar(255) DEFAULT NULL,
          `active` tinyint(1) NOT NULL DEFAULT 1,
          `email_verified` datetime DEFAULT NULL,
          `token_hash` char(64) DEFAULT NULL,
          `token_type` varchar(16) DEFAULT NULL,
          `token_expire` datetime DEFAULT NULL,
          `lang` varchar(32) DEFAULT NULL,
          `last_login` datetime DEFAULT NULL,
          `updated` timestamp NULL DEFAULT NULL ON UPDATE CURRENT_TIMESTAMP,
          `created` timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP,
          PRIMARY KEY (`uid`),
          UNIQUE KEY `email` (`email`),
          KEY `token_hash` (`token_hash`)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb3 COLLATE=utf8mb3_czech_ci;",
        "ALTER TABLE `session` ADD COLUMN `uid` int unsigned DEFAULT NULL, ADD KEY `uid` (`uid`);",
    ],
    'postgres' => [
        "CREATE TABLE mailqueue (
            mid         SERIAL        NOT NULL PRIMARY KEY,
            mailfrom    VARCHAR(256)  NOT NULL,
            mailto      TEXT          NOT NULL,
            cc          TEXT          NULL,
            bcc         TEXT          NULL,
            replyto     VARCHAR(256)  NULL,
            returnpath  VARCHAR(256)  NULL,
            errorto     VARCHAR(256)  NULL,
            subject     TEXT          NOT NULL,
            text        TEXT          NOT NULL,
            textalt     TEXT          NULL,
            attachment  BYTEA         NULL,
            sendstatus  VARCHAR(1)    NOT NULL DEFAULT 'N',
            started     TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
            updated     TIMESTAMP WITH TIME ZONE NULL,
            created     TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW()
        );",
        "CREATE TABLE account (
            uid             SERIAL        NOT NULL PRIMARY KEY,
            email           VARCHAR(254)  NOT NULL,
            password_hash   VARCHAR(255)  NULL,
            name            VARCHAR(120)  NULL,
            groups          VARCHAR(255)  NULL,
            active          BOOLEAN       NOT NULL DEFAULT TRUE,
            email_verified  TIMESTAMP     NULL,
            token_hash      CHAR(64)      NULL,
            token_type      VARCHAR(16)   NULL,
            token_expire    TIMESTAMP     NULL,
            lang            VARCHAR(32)   NULL,
            last_login      TIMESTAMP     NULL,
            updated         TIMESTAMP WITH TIME ZONE NULL,
            created         TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
            CONSTRAINT account_email_key UNIQUE (email)
        );",
        "CREATE INDEX account_token_hash_idx ON account (token_hash);",
        "ALTER TABLE session ADD COLUMN uid INT NULL;",
        "CREATE INDEX session_uid_idx ON session (uid);",
    ],
);
$MIGRATION{'mariadb'} = $MIGRATION{'mysql'};

# Napojeni sluzby UserAccount na ucty - stejne jako v dokumentaci (docs/11, oddil Ucty) a ve vystupu generatoru.
my $UA_INJECT = <<'CODE';

=head2 B<[Private] Service_Accounts($service)>

    Injektaz sluzby Accounts (vola loader): prihlaseny ucet.

=cut

sub Service_Accounts {
    my ($self, $input) = @_;
    $ACCOUNTS = $input;
}
CODE
my $UA_REQUEST = <<'CODE';
    # prihlaseny ucet: Services::Accounts ho nacte podle sloupce uid session a nastavi $USER uid a skupiny
    my $account = $ACCOUNTS->current();
    if ($account) {
        $self->{'account'} = $account;
        $self->{'group'}->{$_} = 1 foreach (grep { length($_) } ($ACCOUNTS->conf('group'), @{$account->{'groups'}}));
    }

CODE

# Pomocna stranka webu: vola sluzbu primo (soubeh) a ukazuje, co o navstevnikovi vi bezna stranka.
my $T51_PAGE = <<'PAGE';
package Pages::t51::t51;

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $ACCOUNTS, $UA);

sub new {
    my ($class, $self, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI = $dbi; $LOG = $log; $CONF = $conf; $USER = $user;
    $WEB = $web; $VALIDATE = $validate; $ENTITIES = $entities;

    $self->{'func'}->{$_} = [] foreach (qw(confirm reset register whoami));
    $self->{'func'}->{'admin'}  = ['admin'];
    $self->{'func'}->{'member'} = ['user'];

    bless $self, $class;
    return $self;
}

sub Service_Accounts    { $ACCOUNTS = $_[1]; }
sub Service_UserAccount { $UA       = $_[1]; }

sub KOMODO { return; }

sub out {
    my ($self, $text) = @_;
    $WEB->printHttpHeader(type => 'plain');
    print $text;
    return;
}

sub confirm {
    my $self = shift;
    my $r = $ACCOUNTS->confirm($USER->getParam('token', 0, ''), $USER->getParam('password', 0, ''));
    return $self->out($r->{'ok'} ? "ok" : "error=$r->{'error'}");
}

sub register {
    my $self = shift;
    my $r = $ACCOUNTS->register(email => $USER->getParam('email', 0, ''), password => $USER->getParam('password', 0, ''));
    return $self->out($r->{'ok'} ? "ok verify=$r->{'verify'}" : "error=$r->{'error'}");
}

sub reset {
    my $self = shift;
    my $r = $ACCOUNTS->resetPassword($USER->getParam('token', 0, ''), $USER->getParam('password', 0, ''));
    return $self->out($r->{'ok'} ? "ok" : "error=$r->{'error'}");
}

sub whoami {
    my $self = shift;
    my $account = $UA->getAccount();
    return $self->out(join(' ', 'uid=' . (defined($USER->getUid()) ? $USER->getUid() : '-'), 'groups=' . join(',', sort keys %{$USER->getGroup()}), 'email=' . ($account->{'email'} || '-'), 'uagroups=' . join(',', sort keys %{$UA->getGroup()})));
}

sub admin  { return $_[0]->out('admin ok'); }
sub member { return $_[0]->out('member ok'); }

1;
PAGE

my $profile = ($FAKE ? 'mariadb' : $MODE);
{
    my $cmd = join(' ', map { "'$_'" } ($^X, "$ROOT/tools/new-webapp.pl", 't51.web', '--dir', $WEB, '--db', $profile, '--accounts')) . ' 2>&1';
    my $out = `$cmd`;
    is($? >> 8, 0, "[$MODE] new-webapp.pl --db $profile --accounts") or BAIL_OUT("generator: $out");

    my $conf = do "$WEB/conf/web.conf";
    BAIL_OUT("conf/web.conf z generatoru nejde nacist: " . ($@ || $!)) unless (ref($conf) eq 'HASH');

    is_deeply($conf->{'pwe'}->{'core_services'}, [qw(DBTable Session Throttle Email Accounts)], "[$MODE] generator: sluzby webu s ucty");
    is_deeply($conf->{'pwe'}->{'core_entities'}, [qw(Session MailQueue Account)],              "[$MODE] generator: entity webu s ucty");
    is_deeply([grep { $_ eq 'account' } @{$conf->{'pwe'}->{'core_pages'}}], ['account'],       "[$MODE] generator: stranka account");

    $conf->{'pwe'}->{'password_cost'}        = 4;
    $conf->{'http'}->{'name'}                = 'Web T51';
    $conf->{'http'}->{'title'}               = 'Web T51';
    $conf->{'http'}->{'base_url'}            = 'accounts.example';
    $conf->{'http'}->{'cookie_name'}         = 'PWE-T51';
    $conf->{'http'}->{'cookie_expire_guest'} = 100;
    $conf->{'email'}                         = {'storage' => 'db'};
    $conf->{'accounts'}                      = {
        'registration'    => 1,
        'verify_email'    => 1,
        'reset_minutes'   => 60,
        'verify_hours'    => 48,
        'login_limit'     => 5,
        'login_window'    => 900,
        'login_ip_limit'  => 20,
        'login_ip_window' => 900,
        'reset_limit'     => 3,
        'reset_window'    => 3600,
        'register_limit'  => 5,
        'register_window' => 3600,
        'group'           => 'user',
        'page'            => 'account',
        'home'            => 'default',
        'email_from'      => '',
    };

    if ($FAKE) {
        $conf->{'pwe'}->{'core_services'} = [grep { $_ ne 'DBTable' } @{$conf->{'pwe'}->{'core_services'}}];
        $conf->{'throttle'}->{'storage'}  = 'file';
        unlink("$WEB/conf/database.conf") or BAIL_OUT("conf/database.conf: $!");
        put("$WEB/Entities/Entity.pm", $FAKE_ENTITY);
    } else {
        my $dbconf = slurp("$WEB/conf/$profile.conf");
        ($dbconf =~ s/(\bhost\s*=>\s*)"[^"]*"/$1"$DBHOST"/) or BAIL_OUT("conf/$profile.conf: chybi klic host");
        put("$WEB/conf/$profile.conf", $dbconf);

    }

    # kroky migrace uctu z generatoru jsou tytez prikazy jako v dokumentaci (engine je aplikuje ze souboru webu)
    foreach my $drv (qw(mariadb mysql postgres)) {
        my $steps = do "$WEB/conf/$drv.dbversion";
        BAIL_OUT("conf/$drv.dbversion z generatoru nejde nacist") unless (ref($steps) eq 'HASH' and %{$steps});
        my @keys = sort { $a <=> $b } keys %{$steps};
        my @tail = map { (my $sql = $steps->{$_}) =~ s/\A\s+|\s+\z//g; $sql } @keys[(scalar(@keys) - scalar(@{$MIGRATION{$drv}})) .. $#keys];
        is_deeply(\@tail, $MIGRATION{$drv}, "[$MODE] generator: kroky migrace uctu pro $drv odpovidaji dokumentaci");
    }

    {
        local $Data::Dumper::Terse    = 1;
        local $Data::Dumper::Indent   = 1;
        local $Data::Dumper::Sortkeys = 1;
        put("$WEB/conf/web.conf", Data::Dumper::Dumper($conf) . ";\n");
    }

    # sluzba UserAccount z generatoru bere ucet ze sluzby Accounts - stejny kod jako v dokumentaci
    my $ua = slurp("$WEB/Services/UserAccount/UserAccount.pm");
    ok(index($ua, $UA_INJECT) >= 0,  "[$MODE] generator: UserAccount injektuje sluzbu Accounts (kod z dokumentace)") or BAIL_OUT('Services/UserAccount z generatoru ma jiny tvar');
    ok(index($ua, $UA_REQUEST) >= 0, "[$MODE] generator: UserAccount v newRequest nacita ucet (kod z dokumentace)") or BAIL_OUT('Services/UserAccount z generatoru ma jiny tvar');
    like($ua, qr/\$USER, \$WEB, \$SESSION, \$ACCOUNTS\);/, "[$MODE] generator: UserAccount ma promennou \$ACCOUNTS");

    put("$WEB/Pages/t51/t51.pm",     $T51_PAGE);
    put("$WEB/Pages/t51/rb.tmpl",    "\n");
    put("$WEB/Pages/t51/rb_EN.tmpl", "\n");
}
$WEB .= '/';

note($FAKE
    ? "tabulky account, session a mailqueue jsou maketa v souborech; skutecna databaze: PWE_TEST_ACCOUNTS_DB=<profil>:<host>"
    : "skutecna databaze $MODE na hostu $DBHOST");

my $E = PWE::TestEnv->boot(app => $WEB, core => $ROOT, logout => 'ramdisk/engine.log', loglevel => 3);
my ($P, $S, $C) = @{$E}{qw(PAGES SERVICES CONF)};
my $LOGFILE = "${WEB}ramdisk/engine.log";

sub logtail { my $from = shift; return substr(slurp($LOGFILE), $from); }
sub loglen  { return length(slurp($LOGFILE)); }

foreach my $service (qw(Session Throttle Email Accounts UserAccount)) {
    ok($S->isExistService($service), "[$MODE] sluzba $service je nactena") or BAIL_OUT("sluzba $service se nenacetla:\n" . slurp($LOGFILE));
}
ok($P->isExistPage('account'), "[$MODE] stranka account je nactena") or BAIL_OUT("stranka account se nenacetla:\n" . slurp($LOGFILE));
is_deeply([grep { !$E->{'ENTITIES'}->isExistEntity($_) } qw(Session MailQueue Account)], [], "[$MODE] entity Session, MailQueue a Account jsou nactene") or BAIL_OUT(slurp($LOGFILE));
unlike(slurp($LOGFILE), qr/\[E\]/, "[$MODE] start enginu bez chyby v logu") or diag(slurp($LOGFILE));

my $ACC = $S->getServiceObject('Accounts');
my $UA  = $S->getServiceObject('UserAccount');

SKIP: {
    skip('tabulky jsou maketa v souborech (skutecna databaze: PWE_TEST_ACCOUNTS_DB=<profil>:<host>)', 3) if ($FAKE);

    my $SQL = $E->{'DBI'}->select('db1', 'VERSION()', []);
    my ($version) = $SQL->fetchrow_array();
    $SQL->finish();
    my $kind = (($version =~ /MariaDB/i) ? 'mariadb' : (($version =~ /PostgreSQL/i) ? 'postgres' : 'mysql'));
    is($kind, $MODE, "[$MODE] test bezi nad skutecnou databazi ($version)");

    my %have;
    foreach my $col (['account', 'token_hash'], ['session', 'uid'], ['mailqueue', 'sendstatus']) {
        $SQL = $E->{'DBI'}->select('db1', 'COUNT(*) FROM information_schema.columns WHERE table_name = ? AND column_name = ?', $col);
        ($have{"$col->[0].$col->[1]"}) = $SQL->fetchrow_array();
        $SQL->finish();
    }
    is_deeply(\%have, {'account.token_hash' => 1, 'session.uid' => 1, 'mailqueue.sendstatus' => 1}, "[$MODE] kroky migrace zalozily tabulky account a mailqueue a sloupec session.uid");
    is(scalar(my @old = rows('account')), 0, "[$MODE] tabulka account je na zacatku prazdna") or BAIL_OUT('test potrebuje cistou databazi (limity a adresy z predchoziho behu by se pletly)');
}

# ---------------------------------------------------------------------------------------------
# pomocne funkce: uloziste, cas, klient v procesu testu
# ---------------------------------------------------------------------------------------------

# vsechny radky tabulky
sub rows {
    my ($table) = @_;
    if ($FAKE) {
        my $file = "${WEB}t51store/$table.sto";
        return () unless (-s $file);
        return @{Storable::retrieve($file)->{'rows'}};
    }
    my $SQL = $E->{'DBI'}->select('db1', "* FROM $table", []);
    my @rows;
    while (my $row = $SQL->fetchrow_hashref()) { push(@rows, {%{$row}}); }
    $SQL->finish();
    $E->{'DBI'}->endRequest() if ($E->{'DBI'}->can('endRequest'));
    return @rows;
}

sub account  { my ($email) = @_; my ($row) = grep { $_->{'email'} eq $email } rows('account'); return $row; }
sub session  { my ($sid)   = @_; my ($row) = grep { $_->{'sid'} eq $sid } rows('session');     return $row; }
sub sessions { my ($uid)   = @_; return grep { defined($_->{'uid'}) and $_->{'uid'} == $uid } rows('session'); }
sub filled   { return ((defined($_[0]) and length($_[0])) ? 1 : 0); }

# e-maily ve fronte pro adresu, od nejstarsiho; body = dekodovane telo, link a token z nej
sub mails {
    my ($to) = @_;
    my @list;
    foreach my $row (sort { $a->{'mid'} <=> $b->{'mid'} } grep { $_->{'mailto'} eq $to } rows('mailqueue')) {
        my ($head, $qp) = split(/\n\n/, $row->{'text'}, 2);
        my $body  = decode_qp(defined($qp) ? $qp : '');
        my $link  = (($body =~ m{^(https?://\S+)$}m) ? "$1" : '');
        my $token = (($link =~ /[?&]token=([0-9a-f]{64})\z/) ? "$1" : '');
        push(@list, {%{$row}, 'head' => $head, 'body' => $body, 'link' => $link, 'token' => $token});
    }
    return @list;
}
sub lastmail { my @list = mails(@_); return $list[-1]; }

# tokeny vsech odkazu, ktere kdy odesly do fronty
sub sent_tokens {
    my %to = map { $_->{'mailto'} => 1 } rows('mailqueue');
    return grep { length($_) } map { $_->{'token'} } map { mails($_) } sort keys %to;
}
sub mailcount { return scalar(my @all = rows('mailqueue')); }

sub stamp {
    my @t = gmtime($_[0]);
    return sprintf('%04d-%02d-%02d %02d:%02d:%02d', $t[5] + 1900, $t[4] + 1, $t[3], $t[2], $t[1], $t[0]);
}

my $SEQ = 0;
sub ip   { $SEQ++; return sprintf('10.%d.%d.%d', 1 + ($$ % 200), int($SEQ / 250), 1 + ($SEQ % 250)); }
sub addr { return "$_[0]-$RUN\@example.com"; }

# klient = navstevnik s vlastni cookie (sid) a adresou
sub client { my (%o) = @_; return {'sid' => undef, 'ip' => ip(), %o}; }

sub snapshot {
    my ($c) = @_;
    $c->{'sid'}    = $E->{'USER'}->getSid();
    $c->{'uid'}    = $E->{'USER'}->getUid();
    $c->{'groups'} = join(',', sort keys %{$E->{'USER'}->getGroup() || {}});
}

# jeden request, ve kterem bezi $code (volani sluzby); vraci jeho vysledek
sub call {
    my ($c, $code, %env) = @_;
    PWE::TestEnv::request($E, page => 'account', func => 'default', sid => $c->{'sid'}, env => {REMOTE_ADDR => $c->{'ip'}, %env});
    my @r   = eval { $code->() };
    my $err = $@;
    snapshot($c);
    PWE::TestEnv::finish($E);
    die $err if ($err);
    return (wantarray ? @r : $r[0]);
}

# prihlaseni klienta sluzbou: vraci (ucet, duvod neuspechu, sekundy do konce limitu)
sub login {
    my ($c, $email, $password, %env) = @_;
    return call($c, sub { my $a = $ACC->login($email, $password); return ($a, $ACC->lastError(), $ACC->retryAfter()); }, %env);
}

# jeden request na akci stranky pres callPageFunc
sub page {
    my ($c, $func, $method, %params) = @_;
    my $env = delete($params{'-env'}) || {};
    PWE::TestEnv::request($E, page => 'account', func => $func, sid => $c->{'sid'}, env => {REQUEST_METHOD => $method, REMOTE_ADDR => $c->{'ip'}, %{$env}}, params => \%params);
    $E->{'USER'}->setParameter('csrf_token', [$E->{'USER'}->csrfToken()]) if ($method eq 'POST' and !exists($params{'csrf_token'}));
    my ($out, $code) = eval { PWE::TestEnv::capture(sub { $P->callPageFunc('account', $func) }) };
    my $err    = $@;
    my $reason = $P->getRejectReason();
    snapshot($c);
    PWE::TestEnv::finish($E);
    die $err if ($err);
    return {%{parse_response($out)}, 'code' => $code, 'raw' => $out, 'reason' => $reason};
}

$NOW = CORE::time();

# =====================================================================================================
# B1. ucet zalozeny z kodu, prihlaseni, odhlaseni
# =====================================================================================================
{
    my $c     = client();
    my $email = addr('alice');
    my $mails = mailcount();

    my $r = call($c, sub { $ACC->create(email => '  ' . uc($email) . ' ', password => $PW, name => "Alice Nov\xc3\xa1kov\xc3\xa1", groups => ['admin', 'editor', 'admin']) });
    ok($r->{'ok'}, "[$MODE] create: ucet zalozen") or diag(explain($r) . logtail(0));
    like($r->{'uid'}, qr/\A[1-9][0-9]*\z/, "[$MODE] create: vraci uid");

    my $row = account($email);
    is($row->{'email'}, $email, "[$MODE] create: e-mail bez mezer, malymi pismeny");
    like($row->{'password_hash'}, qr/\A\$2[aby]\$04\$.{53}\z/, "[$MODE] create: heslo je hash bcrypt s cenou z konfigurace");
    is($row->{'name'},   "Alice Nov\xc3\xa1kov\xc3\xa1", "[$MODE] create: jmeno v UTF-8");
    is($row->{'groups'}, 'admin,editor', "[$MODE] create: skupiny bez opakovani");
    ok($row->{'active'}, "[$MODE] create: ucet je aktivni");
    ok(filled($row->{'email_verified'}), "[$MODE] create: ucet s heslem bez pozvanky ma e-mail potvrzeny");
    ok(!filled($row->{'token_hash'}),    "[$MODE] create: bez odkazu");
    is(mailcount(), $mails, "[$MODE] create bez pozvanky neposila e-mail");

    is_deeply(call($c, sub { $ACC->create(email => $email, password => $PW) }), {'error' => 'exists'}, "[$MODE] create: adresa uz ucet ma");
    is_deeply(call($c, sub { $ACC->create(email => 'neni-adresa', password => $PW) }), {'error' => 'email'}, "[$MODE] create: neplatna adresa");
    is_deeply(call($c, sub { $ACC->create(email => addr('x1'), password => 'kratke') }), {'error' => 'password'}, "[$MODE] create: kratke heslo");
    is_deeply(call($c, sub { $ACC->create(email => addr('x1'), password => $PW, groups => ['ad min']) }), {'error' => 'groups'}, "[$MODE] create: neplatny nazev skupiny");
    is_deeply(call($c, sub { $ACC->create(email => addr('x1'), password => $PW, name => 'x' x 121) }), {'error' => 'name'}, "[$MODE] create: dlouhe jmeno");
    ok(!account(addr('x1')), "[$MODE] create: odmitnuty ucet v tabulce neni");

    # ucet vlozeny primo do tabulky s hashem z make passwd (prvni ucet spravce)
    call($c, sub {
        my $A = $E->{'ENTITIES'}->createEntityObject('Account', {});
        $A->email(addr('root'));
        $A->password_hash($E->{'USER'}->hashPassword($PW2));
        $A->groups('admin');
        $A->email_verified(\'CURRENT_TIMESTAMP');
        $A->flush;
        $A->commit;
    });
    {
        my $k = client();
        my ($root, $why) = login($k, addr('root'), $PW2);
        ok($root, "[$MODE] ucet vlozeny primo do tabulky se prihlasi") or diag("duvod: " . ($why || ''));
        is($k->{'groups'}, 'admin,user', "[$MODE] ... se skupinou ze sloupce groups");
    }

    # tentyz ucet jednim prikazem SQL z dokumentace (docs/11, oddil Ucty - Prava)
    SKIP: {
        skip('prikaz SQL potrebuje skutecnou databazi', 3) if ($FAKE);
        my $sql = (($MODE eq 'postgres')
            ? "INTO account (email, password_hash, groups, active, email_verified) VALUES (?, ?, 'admin', TRUE, CURRENT_TIMESTAMP)"
            : "INTO account (email, password_hash, `groups`, active, email_verified) VALUES (?, ?, 'admin', 1, CURRENT_TIMESTAMP)");
        my $count = call($c, sub {
            my $n = $E->{'DBI'}->insert('db1', $sql, [addr('sql'), $E->{'USER'}->hashPassword($PW2)]);
            $E->{'DBI'}->commit('db1');
            return $n;
        });
        is($count, 1, "[$MODE] prikaz INSERT z dokumentace vlozi ucet");
        my $k = client();
        my ($root, $why) = login($k, addr('sql'), $PW2);
        ok($root, "[$MODE] ... a ucet se prihlasi") or diag("duvod: " . ($why || ''));
        is($k->{'groups'}, 'admin,user', "[$MODE] ... se skupinou admin");
    }

    # entita Account: zapis e-mailu a skupin
    call($c, sub {
        my $A = $E->{'ENTITIES'}->createEntityObject('Account', {});
        $A->email("  MiXed-$RUN\@Example.COM ");
        is($A->email(), "mixed-$RUN\@example.com", "[$MODE] entita: e-mail bez mezer, malymi pismeny");
        $A->groups(['b', ' a ', 'b', '']);
        is($A->groups(), 'b,a', "[$MODE] entita: skupiny z pole bez opakovani");
        $A->groups('x, y,,x');
        is($A->groups(), 'x,y', "[$MODE] entita: skupiny ze seznamu oddeleneho carkou");
        ok(!$A->error(), "[$MODE] entita: platne hodnoty bez chyby");
        ok(!defined($A->groups(['ad min'])), "[$MODE] entita: neplatny nazev skupiny -> undef");
        ok($A->error(), "[$MODE] entita: ... a chyba v errorlistu");
        $A->rollback;

        my $B = $E->{'ENTITIES'}->createEntityObject('Account', {});
        ok(!defined($B->email('neni-adresa')), "[$MODE] entita: neplatny e-mail -> undef");
        ok($B->error(), "[$MODE] entita: ... a chyba v errorlistu");
        $B->rollback;
    });

    # spatne heslo
    call($c, sub { 1 });
    my $sid0 = $c->{'sid'};
    ok(session($sid0), "[$MODE] navstevnik ma radek session");
    my ($acc, $why) = login($c, $email, 'Spatne-heslo-51');
    ok(!defined($acc), "[$MODE] login: spatne heslo -> undef");
    is($why, 'invalid', "[$MODE] login: duvod invalid");
    is($c->{'sid'}, $sid0, "[$MODE] login: neuspech id session nemeni");
    ok(!defined($c->{'uid'}), "[$MODE] login: po neuspechu neni nikdo prihlasen");
    ok(!filled(session($sid0)->{'uid'}), "[$MODE] login: radek session bez uid");
    ok(!filled(account($email)->{'last_login'}), "[$MODE] login: neuspech nezapisuje cas prihlaseni");

    # spravne heslo, adresa jinak napsana
    ($acc, $why) = login($c, ' ' . uc($email), $PW);
    is(ref($acc), 'HASH', "[$MODE] login: spravne heslo -> ucet") or diag(logtail(0));
    ok(!defined($why), "[$MODE] login: po uspechu lastError undef");
    is_deeply([sort keys %{$acc || {}}], [qw(active email email_verified groups has_password lang last_login name uid)], "[$MODE] login: hash uctu nema hash hesla ani otisk odkazu");
    is($acc->{'email'}, $email, "[$MODE] login: e-mail uctu");
    is_deeply($acc->{'groups'}, ['admin', 'editor'], "[$MODE] login: skupiny uctu jako pole");
    isnt($c->{'sid'}, $sid0, "[$MODE] login: id session se vymenilo");
    ok(!session($sid0), "[$MODE] login: radek stareho id session je smazany");
    is(session($c->{'sid'})->{'uid'}, $r->{'uid'}, "[$MODE] login: novy radek session nese uid");
    is($c->{'uid'}, $r->{'uid'}, "[$MODE] login: \$USER->getUid");
    is($c->{'groups'}, 'admin,editor,user', "[$MODE] login: skupiny uctu + user, bez guest");
    is(account($email)->{'last_login'}, stamp($NOW), "[$MODE] login: cas prihlaseni v UTC");

    # dalsi request teze session
    my $sid1 = $c->{'sid'};
    my $who = call($c, sub { return {'cur' => $ACC->current(), 'ua' => {%{$UA->getAccount()}}, 'uagroup' => {%{$UA->getGroup()}}}; });
    is($who->{'cur'}->{'email'}, $email, "[$MODE] current: dalsi request vidi prihlaseny ucet");
    is($who->{'ua'}->{'email'},  $email, "[$MODE] UserAccount->getAccount vraci ucet ze sluzby Accounts");
    is_deeply($who->{'uagroup'}, {'admin' => 1, 'editor' => 1, 'user' => 1}, "[$MODE] UserAccount->getGroup");
    is($c->{'sid'}, $sid1, "[$MODE] dalsi request id session nemeni");
    is($c->{'groups'}, 'admin,editor,user', "[$MODE] skupiny i v dalsim requestu");

    # stare id session uz nic neznamena
    my $old = client('sid' => $sid0, 'ip' => $c->{'ip'});
    ok(!defined(call($old, sub { $ACC->current() })), "[$MODE] id session z doby pred prihlasenim neni prihlasene");
    is($old->{'groups'}, 'guest', "[$MODE] ... a ma jen skupinu guest");

    # odhlaseni
    call($c, sub { $ACC->logout() });
    isnt($c->{'sid'}, $sid1, "[$MODE] logout: nove id session");
    ok(!session($sid1), "[$MODE] logout: radek session je smazany");
    ok(!defined($c->{'uid'}), "[$MODE] logout: \$USER uz nema uid");
    is($c->{'groups'}, 'guest', "[$MODE] logout: zpet jen skupina guest");
    ok(!defined(call($c, sub { $ACC->current() })), "[$MODE] logout: dalsi request neni prihlaseny");
    my $back = client('sid' => $sid1, 'ip' => $c->{'ip'});
    ok(!defined(call($back, sub { $ACC->current() })), "[$MODE] logout: odhlasene id session uz neplati");
    is(scalar(sessions($r->{'uid'})), 0, "[$MODE] logout: uctu nezbyla zadna session");
}

# =====================================================================================================
# B2. ucty, ktere se prihlasit nesmi; overeni hesla i bez uctu; novy hash po prihlaseni
# =====================================================================================================
{
    my $c = client();
    call($c, sub { $ACC->create(email => addr('off'), password => $PW, active => 0) });
    call($c, sub { $ACC->create(email => addr('nopw')) });
    call($c, sub { $ACC->create(email => addr('bob'), password => $PW) });
    ok(!account(addr('off'))->{'active'},            "[$MODE] create(active => 0): vypnuty ucet");
    ok(!filled(account(addr('nopw'))->{'password_hash'}), "[$MODE] create bez hesla: sloupec hesla je prazdny");
    ok(!filled(account(addr('nopw'))->{'email_verified'}), "[$MODE] create bez hesla: e-mail neni potvrzeny");

    my @seen;
    {
        no warnings 'redefine';
        my $orig = \&Libs::User::verifyPassword;
        local *Libs::User::verifyPassword = sub { push(@seen, (defined($_[2]) ? 'hash' : 'undef')); return $orig->(@_); };

        foreach my $case (['neznamy ucet', addr('nikdo'), $PW], ['vypnuty ucet', addr('off'), $PW], ['ucet bez hesla', addr('nopw'), ''], ['ucet bez hesla, nejake heslo', addr('nopw'), $PW], ['neplatna adresa', 'neni adresa', $PW]) {
            my ($acc, $why) = login(client(), $case->[1], $case->[2]);
            ok(!defined($acc), "[$MODE] login: $case->[0] -> undef");
            is($why, 'invalid', "[$MODE] login: $case->[0] -> stejny duvod jako spatne heslo");
        }
        is_deeply(\@seen, [('undef') x 5], "[$MODE] login: heslo se overuje i bez pouzitelneho uctu (s undef misto hashe)");

        @seen = ();
        login(client(), addr('bob'), 'Spatne-heslo-51');
        is_deeply(\@seen, ['hash'], "[$MODE] login: u existujiciho uctu se overuje proti jeho hashi");
    }

    # hash slabsi nez dnesni nastaveni se po prihlaseni prepise
    my $before = account(addr('bob'))->{'password_hash'};
    {
        local $C->{'pwe'}->{'password_cost'} = 5;
        my (undef, $why) = login(client(), addr('bob'), 'Spatne-heslo-51');
        is($why, 'invalid', "[$MODE] login: spatne heslo ke starsimu hashi");
        is(account(addr('bob'))->{'password_hash'}, $before, "[$MODE] login: neuspesne prihlaseni hash neprepisuje");
        my ($acc) = login(client(), addr('bob'), $PW);
        ok($acc, "[$MODE] login se starsim hashem projde");
        my $after = account(addr('bob'))->{'password_hash'};
        like($after, qr/\A\$2[aby]\$05\$/, "[$MODE] login: hash s jinou cenou je prepsan hashem s dnesni cenou");
        isnt($after, $before, "[$MODE] ... tedy jinym");
        my ($again) = login(client(), addr('bob'), $PW);
        ok($again, "[$MODE] ... a heslo plati dal");
        is(account(addr('bob'))->{'password_hash'}, $after, "[$MODE] login: hash odpovidajici nastaveni se neprepisuje");
    }

    # heslo zmenene jinde behem prihlaseni: novy hash stareho hesla ho neprepise
    {
        my $racer = addr('rehash');
        call(client(), sub { $ACC->create(email => $racer, password => $PW) });
        my $other = call(client(), sub { $E->{'USER'}->hashPassword($PW2) });
        no warnings qw(redefine once);
        local *Libs::User::passwordNeedsRehash = sub {
            my $A = $E->{'ENTITIES'}->createEntityObject('Account', {'where' => 'email = ?', 'conds' => [$racer]});
            $A->password_hash($other);
            $A->flush;
            $A->commit;
            return 1;
        };
        login(client(), $racer, $PW);
        is(account($racer)->{'password_hash'}, $other, "[$MODE] login: novy hash neprepise heslo zmenene behem prihlaseni");
    }

    # ucet vypnuty nebo smazany behem prihlaseni
    my $d = client();
    my ($acc) = login($d, addr('bob'), $PW);
    my $uid = $acc->{'uid'};
    call($d, sub { my $A = $E->{'ENTITIES'}->createEntityObject('Account', {'where' => 'uid = ?', 'conds' => [$uid]}); $A->active(0); $A->flush; $A->commit; });
    ok(!account(addr('bob'))->{'active'}, "[$MODE] ucet je vypnuty");
    ok(!defined(call($d, sub { $ACC->current() })), "[$MODE] current: vypnuty ucet uz prihlaseny neni");
    is($d->{'groups'}, 'guest', "[$MODE] ... a ma jen skupinu guest");
    ok(!filled(session($d->{'sid'})->{'uid'}), "[$MODE] ... a session ztratila uid");
}

# =====================================================================================================
# B3. limit neuspesnych prihlaseni
# =====================================================================================================
{
    my $email = addr('carol');
    call(client(), sub { $ACC->create(email => $email, password => $PW) });

    my $c = client();
    my @why;
    foreach my $n (1 .. 5) { my (undef, $why) = login($c, $email, "Spatne-heslo-$n"); push(@why, $why); }
    is_deeply(\@why, [('invalid') x 5], "[$MODE] limit: pet spatnych hesel projde k overeni");

    my @seen;
    my ($acc, $why, $retry);
    {
        no warnings 'redefine';
        my $orig = \&Libs::User::verifyPassword;
        local *Libs::User::verifyPassword = sub { push(@seen, 1); return $orig->(@_); };
        ($acc, $why, $retry) = login($c, $email, $PW);
    }
    ok(!defined($acc), "[$MODE] limit: sesty pokus je odmitnut i se spravnym heslem");
    is($why, 'locked', "[$MODE] limit: duvod locked");
    ok(($retry >= 1 and $retry <= 900), "[$MODE] limit: retryAfter je v okne limitu ($retry s)");
    is(scalar(@seen), 0, "[$MODE] limit: zamceny klic heslo vubec neoveruje");
    ok(!defined($c->{'uid'}), "[$MODE] limit: nikdo neni prihlasen");

    # jina adresa klienta a jiny ucet ze stejne adresy
    my ($other) = login(client(), $email, $PW);
    ok($other, "[$MODE] limit: z jine adresy se majitel prihlasi (klic je e-mail + adresa)");
    call(client(), sub { $ACC->create(email => addr('dave'), password => $PW) });
    my ($dave) = login(client('ip' => $c->{'ip'}), addr('dave'), $PW);
    ok($dave, "[$MODE] limit: jiny ucet ze stejne adresy projde");

    # neznamy ucet se zamyka stejne
    my $u = client();
    login($u, addr('ghost'), "Spatne-heslo-$_") foreach (1 .. 5);
    (undef, $why) = login($u, addr('ghost'), $PW);
    is($why, 'locked', "[$MODE] limit: neznama adresa se zamyka stejne jako ucet");

    # konec okna
    $NOW += 901;
    ($acc, $why) = login($c, $email, $PW);
    ok($acc, "[$MODE] limit: po uplynuti okna se da prihlasit") or diag("duvod: " . ($why || ''));

    # uspech pocitadlo nuluje
    my $e = client();
    login($e, $email, "Spatne-heslo-$_") foreach (1 .. 4);
    ($acc) = login($e, $email, $PW);
    ok($acc, "[$MODE] limit: ctyri neuspechy a uspech");
    @why = ();
    foreach my $n (1 .. 5) { (undef, $why) = login($e, $email, "Spatne-heslo-$n"); push(@why, $why); }
    is_deeply(\@why, [('invalid') x 5], "[$MODE] limit: uspesne prihlaseni pocitadlo dvojice vynulovalo");
    (undef, $why) = login($e, $email, $PW);
    is($why, 'locked', "[$MODE] limit: ... a dalsi pokus uz je zamceny");

    # limit na adresu klienta pres vsechny ucty
    $NOW += 901;
    {
        local $C->{'accounts'}->{'login_ip_limit'} = 7;
        my $f = client();
        @why = ();
        foreach my $n (1 .. 7) { (undef, $why) = login($f, addr("any$n"), $PW); push(@why, $why); }
        is_deeply(\@why, [('invalid') x 7], "[$MODE] limit adresy: sedm neuspechu s ruznymi e-maily");
        ($acc, $why, $retry) = login($f, $email, $PW);
        is($why, 'locked', "[$MODE] limit adresy: osmy pokus z teze adresy je odmitnut i pro platny ucet");
        ok(($retry >= 1 and $retry <= 900), "[$MODE] limit adresy: retryAfter");
        ($acc) = login(client(), $email, $PW);
        ok($acc, "[$MODE] limit adresy: jina adresa klienta projde");
    }
}

# =====================================================================================================
# B4. registrace a potvrzeni e-mailu
# =====================================================================================================
{
    my $c     = client();
    my $email = addr('erin');

    {
        local $C->{'accounts'}->{'registration'} = 0;
        my $before = mailcount();
        is_deeply(call($c, sub { $ACC->register(email => $email, password => $PW) }), {'error' => 'disabled'}, "[$MODE] register: vypnuta registrace");
        ok(!account($email), "[$MODE] register: vypnuta registrace ucet nezalozi");
        is(mailcount(), $before, "[$MODE] register: ... a neposle e-mail");
    }
    is($ACC->conf('registration'), 1, "[$MODE] conf: registrace je v tomto webu zapnuta");
    {
        local $C->{'accounts'} = {};
        is($ACC->conf('registration'), 0, "[$MODE] conf: bez klice je registrace vypnuta");
        is($ACC->conf('verify_email'), 1, "[$MODE] conf: bez klice se e-mail potvrzuje");
        is_deeply([map { $ACC->conf($_) } qw(reset_minutes verify_hours login_limit login_window)], [60, 48, 5, 900], "[$MODE] conf: vychozi platnost odkazu a limit prihlaseni");
    }

    is_deeply(call($c, sub { $ACC->register(email => 'neni@', password => $PW) }), {'error' => 'email'}, "[$MODE] register: neplatna adresa");
    is_deeply(call($c, sub { $ACC->register(email => $email, password => 'kratke') }), {'error' => 'password'}, "[$MODE] register: kratke heslo");
    is_deeply(call($c, sub { $ACC->register(email => $email, password => $PW, name => "a\nb") }), {'error' => 'name'}, "[$MODE] register: jmeno s ridicim znakem");
    ok(!account($email), "[$MODE] register: odmitnuta registrace ucet nezalozi");

    my $before = mailcount();
    my $new = call($c, sub { $ACC->register(email => uc($email), password => $PW, name => 'Erin') });
    is_deeply($new, {'ok' => 1, 'verify' => 1}, "[$MODE] register: ucet ceka na potvrzeni e-mailu") or diag(explain($new) . logtail(0));
    is(mailcount(), $before + 1, "[$MODE] register: jeden e-mail ve fronte");

    my $row = account($email);
    ok(!filled($row->{'email_verified'}), "[$MODE] register: e-mail neni potvrzeny");
    like($row->{'password_hash'}, qr/\A\$2[aby]\$/, "[$MODE] register: heslo jako hash");
    like($row->{'token_hash'}, qr/\A[0-9a-f]{64}\z/, "[$MODE] register: v tabulce je otisk odkazu");
    is($row->{'token_type'},   'verify', "[$MODE] register: typ odkazu verify");
    is($row->{'token_expire'}, stamp($NOW + 48 * 3600), "[$MODE] register: odkaz plati 48 hodin");
    is($row->{'lang'}, 'CZE', "[$MODE] register: jazyk uctu = jazyk requestu");
    ok(!filled($row->{'groups'}), "[$MODE] register: bez skupin");

    my $mail = lastmail($email);
    is($mail->{'mailfrom'}, 'admin@example.com', "[$MODE] e-mail: odesilatel z konfigurace webu");
    is($mail->{'subject'}, "Potvrzen\xc3\xad e-mailu \xe2\x80\x93 Web T51", "[$MODE] e-mail: predmet cesky s nazvem webu");
    is($mail->{'head'}, "Content-Type: text/plain; charset=UTF-8\nContent-Transfer-Encoding: quoted-printable", "[$MODE] e-mail: hlavicka tela");
    like($mail->{'link'}, qr{\Ahttps://accounts\.example/pwe\.fcgi\?page=account&func=default&form=confirm&token=[0-9a-f]{64}\z}, "[$MODE] e-mail: odkaz na potvrzeni z http.base_url");
    like($mail->{'body'}, qr/\ADobr\xc3\xbd den,\n\n/, "[$MODE] e-mail: osloveni v jazyce uctu");
    like($mail->{'body'}, qr/\Q$email\E/, "[$MODE] e-mail: text jmenuje adresu");
    like($mail->{'body'}, qr/Odkaz plat\xc3\xad 48 hodin/, "[$MODE] e-mail: platnost odkazu");
    unlike($mail->{'body'}, qr/%\{/, "[$MODE] e-mail: vsechna mista jsou doplnena");
    unlike($mail->{'body'}, qr/\Q$PW\E/, "[$MODE] e-mail: heslo v nem neni");
    my $token = $mail->{'token'};
    is(sha256_hex($token), $row->{'token_hash'}, "[$MODE] odkaz: v tabulce je SHA-256 tokenu z e-mailu");
    unlike(join('|', map { defined($_) ? $_ : '' } values %{$row}), qr/\Q$token\E/, "[$MODE] odkaz: token sam v tabulce neni");

    # prihlaseni pred potvrzenim
    my ($acc, $why) = login(client(), $email, $PW);
    ok(!defined($acc), "[$MODE] login pred potvrzenim e-mailu -> undef");
    is($why, 'unverified', "[$MODE] ... duvod unverified (az po spravnem hesle)");
    (undef, $why) = login(client(), $email, 'Spatne-heslo-51');
    is($why, 'invalid', "[$MODE] ... spatne heslo se od neznameho uctu nelisi");

    # odkaz: nezmysl, cizi typ, platny, pouzity
    is_deeply(call($c, sub { $ACC->confirm('x' x 64, $PW) }), {'error' => 'token'}, "[$MODE] confirm: neplatny tvar");
    is_deeply(call($c, sub { $ACC->confirm('a' x 64, $PW) }), {'error' => 'token'}, "[$MODE] confirm: neznamy odkaz");
    is_deeply(call($c, sub { $ACC->confirm(undef, $PW) }), {'error' => 'token'}, "[$MODE] confirm: bez odkazu");
    is_deeply(call($c, sub { $ACC->resetPassword($token, $PW2) }), {'error' => 'token'}, "[$MODE] odkaz na potvrzeni heslo nenastavi");
    is(account($email)->{'password_hash'}, $row->{'password_hash'}, "[$MODE] ... heslo zustalo");
    is(call($c, sub { $ACC->checkToken($token, 'verify') }), 1, "[$MODE] checkToken: platny odkaz");
    is(call($c, sub { $ACC->checkToken($token, 'reset') }),  0, "[$MODE] checkToken: jiny typ");
    is(account($email)->{'token_hash'}, $row->{'token_hash'}, "[$MODE] checkToken odkaz nespotrebuje");

    # samotny odkaz nestaci: e-mail potvrdi jen heslo z registrace
    foreach my $case (['bez hesla', undef], ['prazdne heslo', ''], ['jine heslo', $PW2]) {
        is_deeply(call($c, sub { $ACC->confirm($token, $case->[1]) }), {'error' => 'invalid'}, "[$MODE] confirm: $case->[0] -> invalid");
    }
    ok(!filled(account($email)->{'email_verified'}), "[$MODE] confirm: bez hesla z registrace e-mail potvrdit nejde");
    is(call($c, sub { $ACC->checkToken($token, 'verify') }), 1, "[$MODE] confirm: spatne heslo odkaz nespotrebuje");

    is_deeply(call($c, sub { $ACC->confirm($token, $PW) }), {'ok' => 1, 'email' => $email}, "[$MODE] confirm: odkaz a heslo z registrace potvrdi e-mail");
    $row = account($email);
    is($row->{'email_verified'}, stamp($NOW), "[$MODE] confirm: cas potvrzeni");
    ok((!filled($row->{'token_hash'}) and !filled($row->{'token_type'}) and !filled($row->{'token_expire'})), "[$MODE] confirm: odkaz je z tabulky pryc");
    is_deeply(call($c, sub { $ACC->confirm($token, $PW) }), {'error' => 'token'}, "[$MODE] confirm: odkaz plati jen jednou");
    ($acc) = login(client(), $email, $PW);
    ok($acc, "[$MODE] login po potvrzeni e-mailu");
    is_deeply($acc->{'groups'}, [], "[$MODE] registrovany ucet nema skupiny uctu");

    # vyprseni
    my $late = addr('frank');
    call($c, sub { $ACC->register(email => $late, password => $PW) });
    my $t1 = lastmail($late)->{'token'};
    $NOW += 48 * 3600 - 2;
    is(call($c, sub { $ACC->checkToken($t1, 'verify') }), 1, "[$MODE] odkaz na potvrzeni plati jeste tesne pred koncem 48 hodin");
    $NOW += 3;
    is(call($c, sub { $ACC->checkToken($t1, 'verify') }), 0, "[$MODE] ... a po 48 hodinach uz ne");
    is_deeply(call($c, sub { $ACC->confirm($t1, $PW) }), {'error' => 'token'}, "[$MODE] confirm: vyprsely odkaz");
    ok(!filled(account($late)->{'email_verified'}), "[$MODE] ... e-mail zustal nepotvrzeny");

    # adresa, ktera uz ucet ma: stejna odpoved, ucet beze zmeny
    my $x = client();
    $before = mailcount();
    my $hash = account($email)->{'password_hash'};
    my $dup = call($x, sub { $ACC->register(email => $email, password => $PW2, name => 'Utocnik') });
    is_deeply($dup, $new, "[$MODE] register: adresa s uctem dostane stejnou odpoved jako nova");
    is(mailcount(), $before + 1, "[$MODE] register: ... a stejne jako nova jeden e-mail");
    $row = account($email);
    is($row->{'password_hash'}, $hash,  "[$MODE] register: heslo existujiciho uctu se nezmenilo");
    is($row->{'name'},          'Erin', "[$MODE] register: jmeno existujiciho uctu se nezmenilo");
    ok(!filled($row->{'token_hash'}),   "[$MODE] register: potvrzeny ucet nedostal odkaz");
    $mail = lastmail($email);
    is($mail->{'subject'}, "Registrace \xe2\x80\x93 Web T51", "[$MODE] register: majitel dostal upozorneni");
    is($mail->{'token'}, '', "[$MODE] ... bez tokenu");
    like($mail->{'link'}, qr{\Ahttps://accounts\.example/pwe\.fcgi\?page=account&func=default&form=forgot\z}, "[$MODE] ... s odkazem na zadost o nove heslo");

    # registrace, ktera na potvrzeni teprve ceka: nova ji nahradi (heslo, jmeno, odkaz)
    $hash = account($late)->{'password_hash'};
    $dup  = call(client(), sub { $ACC->register(email => $late, password => $PW2, name => 'Frank') });
    is_deeply($dup, $new, "[$MODE] register: nepotvrzena adresa dostane stejnou odpoved");
    $row = account($late);
    isnt($row->{'password_hash'}, $hash, "[$MODE] register: nova registrace nahradila heslo te, ktera cekala na potvrzeni");
    is($row->{'name'}, 'Frank', "[$MODE] register: ... i jmeno");
    is($row->{'token_type'},   'verify', "[$MODE] register: ... s novym odkazem na potvrzeni");
    is($row->{'token_expire'}, stamp($NOW + 48 * 3600), "[$MODE] register: ... platnym 48 hodin");
    ok(!filled($row->{'email_verified'}), "[$MODE] register: ... e-mail zustava nepotvrzeny");
    $mail = lastmail($late);
    is($mail->{'subject'}, "Potvrzen\xc3\xad e-mailu \xe2\x80\x93 Web T51", "[$MODE] register: na adresu jde novy e-mail s odkazem");
    my $t2 = $mail->{'token'};
    isnt($t2, $t1, "[$MODE] register: odkaz je novy");
    is(sha256_hex($t2), $row->{'token_hash'}, "[$MODE] register: v tabulce je otisk noveho odkazu");
    is_deeply(call($c, sub { $ACC->confirm($t2, $PW) }), {'error' => 'invalid'}, "[$MODE] confirm: heslo z predchozi registrace s novym odkazem neplati");
    is_deeply(call($c, sub { $ACC->confirm($t2, $PW2) }), {'ok' => 1, 'email' => $late}, "[$MODE] confirm: plati heslo registrace, ktera odkaz vydala");
    (undef, $why) = login(client(), $late, $PW);
    is($why, 'invalid', "[$MODE] ... heslo z predchozi registrace se neprihlasi");
    ($acc) = login(client(), $late, $PW2);
    ok($acc, "[$MODE] ... heslo z potvrzene registrace ano");

    # e-maily na jednu adresu maji limit; odpoved se nemeni
    $NOW += 3601;
    my $y = addr('gina');
    call(client(), sub { $ACC->create(email => $y, password => $PW) });
    my @ans;
    $before = mailcount();
    push(@ans, call(client(), sub { $ACC->register(email => $y, password => $PW2) })) foreach (1 .. 5);
    is_deeply(\@ans, [($new) x 5], "[$MODE] register: opakovana registrace cizi adresy odpovida stale stejne");
    is(mailcount(), $before + 3, "[$MODE] register: majitel dostane nejvys tri upozorneni za hodinu");
    is_deeply(call(client(), sub { $ACC->requestReset($y) }), {'ok' => 1}, "[$MODE] register: opakovana registrace cizi adresy nevycerpa jeji zadosti o nove heslo");
    is(lastmail($y)->{'subject'}, "Nov\xc3\xa9 heslo \xe2\x80\x93 Web T51", "[$MODE] ... majitel odkaz na heslo dostane");

    # limit registraci z adresy
    $NOW += 3601;
    my $z = client();
    @ans = ();
    foreach my $k (1 .. 5) {
        push(@ans, call($z, sub { $ACC->register(email => addr("many$k"), password => $PW) }));
    }
    is_deeply(\@ans, [($new) x 5], "[$MODE] register: pet registraci z jedne adresy za hodinu projde");
    my $six = call($z, sub { $ACC->register(email => addr('many6'), password => $PW) });
    is($six->{'error'}, 'locked', "[$MODE] register: sesta registrace z jedne adresy za hodinu je odmitnuta") or diag(explain(\@ans));
    ok(($six->{'retry_after'} >= 1 and $six->{'retry_after'} <= 3600), "[$MODE] register: retry_after");
    ok(!account(addr('many6')), "[$MODE] register: odmitnuta registrace ucet nezalozi");
    is_deeply(call(client(), sub { $ACC->register(email => addr('many7'), password => $PW) }), $new, "[$MODE] register: z jine adresy registrace projde");

    # bez potvrzovani e-mailu
    {
        local $C->{'accounts'}->{'verify_email'} = 0;
        my $v = addr('hugo');
        $before = mailcount();
        is_deeply(call(client(), sub { $ACC->register(email => $v, password => $PW) }), {'ok' => 1, 'verify' => 0}, "[$MODE] register bez potvrzovani: ucet je hned pouzitelny");
        is(mailcount(), $before, "[$MODE] register bez potvrzovani: zadny e-mail");
        ok(!filled(account($v)->{'token_hash'}), "[$MODE] register bez potvrzovani: zadny odkaz");
        ($acc) = login(client(), $v, $PW);
        ok($acc, "[$MODE] register bez potvrzovani: prihlaseni projde");
        is_deeply(call(client(), sub { $ACC->register(email => $v, password => $PW2) }), {'error' => 'exists'}, "[$MODE] register bez potvrzovani: adresa s uctem -> exists");
        is(mailcount(), $before, "[$MODE] ... bez e-mailu");
    }
}

# =====================================================================================================
# B4b. ucet zalozeny nekym jinym na cizi adresu; soubeh potvrzeni a nove registrace
# =====================================================================================================
{
    $NOW += 3601;
    my ($victim, $attacker) = (client(), client());
    my $email = addr('victim');
    my ($PWA, $PWV) = ('Heslo-utocnika-51', 'Heslo-majitele-51');

    # utocnik registruje cizi adresu: majitel dostane odkaz, heslo ale nezna
    call($attacker, sub { $ACC->register(email => $email, password => $PWA) });
    my $t1 = lastmail($email)->{'token'};
    like($t1, qr/\A[0-9a-f]{64}\z/, "[$MODE] cizi registrace: odkaz jde majiteli schranky");
    is_deeply(call($victim, sub { $ACC->confirm($t1, '') }),   {'error' => 'invalid'}, "[$MODE] cizi registrace: majitel schranky ji samotnym odkazem nepotvrdi");
    is_deeply(call($victim, sub { $ACC->confirm($t1, $PWV) }), {'error' => 'invalid'}, "[$MODE] cizi registrace: ... ani svym heslem");
    ok(!filled(account($email)->{'email_verified'}), "[$MODE] cizi registrace: ucet zustava nepotvrzeny");
    my (undef, $why) = login($attacker, $email, $PWA);
    is($why, 'unverified', "[$MODE] cizi registrace: utocnik se nepotvrzenym uctem neprihlasi");

    # majitel se pozdeji registruje sam (prvni odkaz uz vyprsel): heslo utocnika zanika
    $NOW += 72 * 3600;
    is_deeply(call($victim, sub { $ACC->register(email => $email, password => $PWV) }), {'ok' => 1, 'verify' => 1}, "[$MODE] cizi registrace: majitel se registruje sam");
    my $t2 = lastmail($email)->{'token'};
    isnt($t2, $t1, "[$MODE] cizi registrace: majitel dostal novy odkaz");
    is_deeply(call($attacker, sub { $ACC->confirm($t1, $PWA) }), {'error' => 'token'}, "[$MODE] cizi registrace: odkaz a heslo utocnika uz neplati");
    is(call($victim, sub { $ACC->checkToken($t2, 'verify') }), 1, "[$MODE] cizi registrace: odkaz majitele plati");

    # utocnik registraci hned opakuje: novy odkaz jde zase jen majiteli a s heslem majitele neplati
    is_deeply(call($attacker, sub { $ACC->register(email => $email, password => $PWA) }), {'ok' => 1, 'verify' => 1}, "[$MODE] cizi registrace: utocnik ji opakuje");
    my $t3 = lastmail($email)->{'token'};
    is_deeply(call($victim, sub { $ACC->confirm($t2, $PWV) }), {'error' => 'token'},   "[$MODE] cizi registrace: predchozi odkaz majitele tim prestal platit");
    is_deeply(call($victim, sub { $ACC->confirm($t3, $PWV) }), {'error' => 'invalid'}, "[$MODE] cizi registrace: odkaz z registrace utocnika majitel svym heslem nepotvrdi");
    ok(!filled(account($email)->{'email_verified'}), "[$MODE] cizi registrace: ucet s heslem utocnika se potvrzenym nestane");
    (undef, $why) = login($attacker, $email, $PWA);
    is($why, 'unverified', "[$MODE] cizi registrace: utocnik se stale neprihlasi");

    # majitel si necha poslat odkaz na heslo: ucet je jeho
    call($victim, sub { $ACC->requestReset($email) });
    my $t4 = lastmail($email)->{'token'};
    is_deeply(call($attacker, sub { $ACC->confirm($t3, $PWA) }), {'error' => 'token'}, "[$MODE] cizi registrace: zadost o heslo odkaz na potvrzeni zrusila");
    is_deeply(call($victim, sub { $ACC->resetPassword($t4, $PWV) }), {'ok' => 1, 'email' => $email}, "[$MODE] cizi registrace: majitel si nastavi heslo odkazem ze schranky");
    ok(filled(account($email)->{'email_verified'}), "[$MODE] cizi registrace: tim je e-mail potvrzeny");
    (undef, $why) = login($attacker, $email, $PWA);
    is($why, 'invalid', "[$MODE] cizi registrace: heslo utocnika neplati");
    my ($acc) = login($victim, $email, $PWV);
    ok($acc, "[$MODE] cizi registrace: majitel se prihlasi");

    # dalsi registrace uz ucet nemeni
    my $hash = account($email)->{'password_hash'};
    call($attacker, sub { $ACC->register(email => $email, password => $PWA) });
    is(account($email)->{'password_hash'}, $hash, "[$MODE] cizi registrace: potvrzeny ucet dalsi registrace nezmeni");

    # pozvany ucet a ucet zalozeny z kodu nejsou registrace cekajici na potvrzeni: nemeni se
    $NOW += 3601;
    my $inv = addr('invited');
    call(client(), sub { $ACC->create(email => $inv, name => 'Pozvany', invite => 1) });
    my $it     = lastmail($inv)->{'token'};
    my $before = account($inv);
    is_deeply(call(client(), sub { $ACC->register(email => $inv, password => $PWA, name => 'Jiny') }), {'ok' => 1, 'verify' => 1}, "[$MODE] registrace na adresu pozvaneho uctu: stejna odpoved");
    my $after = account($inv);
    is_deeply([@{$after}{qw(password_hash name token_hash token_type token_expire email_verified)}], [@{$before}{qw(password_hash name token_hash token_type token_expire email_verified)}], "[$MODE] ... pozvany ucet se nezmenil");
    is(lastmail($inv)->{'subject'}, "Registrace \xe2\x80\x93 Web T51", "[$MODE] ... majitel dostal upozorneni");
    is(call(client(), sub { $ACC->checkToken($it, 'reset') }), 1, "[$MODE] ... pozvanka plati dal");

    my $pre = addr('preset');
    call(client(), sub { $ACC->create(email => $pre, password => $PWV, verified => 0) });
    $before = account($pre);
    ok(!filled($before->{'email_verified'}), "[$MODE] create(verified => 0): ucet s heslem a nepotvrzenym e-mailem");
    call(client(), sub { $ACC->register(email => $pre, password => $PWA) });
    $after = account($pre);
    is($after->{'password_hash'}, $before->{'password_hash'}, "[$MODE] registrace na adresu uctu zalozeneho z kodu heslo neprepise");
    ok(!filled($after->{'token_hash'}), "[$MODE] ... a odkaz na potvrzeni nevyda");
    is(lastmail($pre)->{'subject'}, "Registrace \xe2\x80\x93 Web T51", "[$MODE] ... majitel dostal upozorneni");

    # limit spatnych hesel u potvrzeni
    my $lk = addr('lockconfirm');
    call(client(), sub { $ACC->register(email => $lk, password => $PW) });
    my $lt = lastmail($lk)->{'token'};
    my @why;
    foreach my $n (1 .. 5) {
        push(@why, call(client(), sub { $ACC->confirm($lt, "Spatne-heslo-$n") })->{'error'});
    }
    is_deeply(\@why, [('invalid') x 5], "[$MODE] confirm: pet spatnych hesel");
    my $locked = call(client(), sub { $ACC->confirm($lt, $PW) });
    is($locked->{'error'}, 'locked', "[$MODE] confirm: sesty pokus je odmitnut i se spravnym heslem (z kterekoli adresy)");
    ok(($locked->{'retry_after'} >= 1 and $locked->{'retry_after'} <= 900), "[$MODE] confirm: retry_after");
    ok(!filled(account($lk)->{'email_verified'}), "[$MODE] confirm: zamceny pokus e-mail nepotvrdi");
    $NOW += 901;
    is_deeply(call(client(), sub { $ACC->confirm($lt, $PW) }), {'ok' => 1, 'email' => $lk}, "[$MODE] confirm: po uplynuti okna odkaz s heslem plati");

    # potvrzeni overilo heslo proti registraci, kterou mezitim nahradila nova: odkaz uz nespotrebuje
    my $race = addr('toctou');
    call(client(), sub { $ACC->register(email => $race, password => $PW) });
    my $old = account($race);
    call(client(), sub { $ACC->register(email => $race, password => $PW2) });
    is(call(client(), sub { $ACC->claimToken($old->{'uid'}, $old->{'token_hash'}, {'email_verified' => stamp($NOW)}) }), 0, "[$MODE] soubeh: potvrzeni overene proti nahrazene registraci odkaz nespotrebuje");
    ok(!filled(account($race)->{'email_verified'}), "[$MODE] soubeh: ... ucet zustava nepotvrzeny");

    # nova registrace precetla ucet jako nepotvrzeny; nez ho prepise, majitel ho potvrdi
    my $stale = account($race);
    is_deeply(call(client(), sub { $ACC->confirm(lastmail($race)->{'token'}, $PW2) }), {'ok' => 1, 'email' => $race}, "[$MODE] soubeh: majitel ucet potvrdi");
    $hash = account($race)->{'password_hash'};
    my $got = call(client(), sub { $ACC->replacePending($stale, {'password_hash' => $E->{'USER'}->hashPassword($PWA), 'name' => '', 'lang' => 'CZE'}) });
    ok(!defined($got), "[$MODE] soubeh: registrace nad mezitim potvrzenym uctem odkaz nevyda");
    $after = account($race);
    is($after->{'password_hash'}, $hash, "[$MODE] soubeh: ... a heslo potvrzeneho uctu neprepise");
    ok(!filled($after->{'token_hash'}), "[$MODE] soubeh: ... ani mu nezapise odkaz");
}

# =====================================================================================================
# B5. obnova hesla
# =====================================================================================================
{
    my $email = addr('ivan');
    my $c     = client();
    my $made  = call($c, sub { $ACC->create(email => $email, password => $PW, lang => 'EN') });
    my $uid   = $made->{'uid'};

    my $before  = mailcount();
    my $unknown = call(client(), sub { $ACC->requestReset(addr('nobody')) });
    is_deeply($unknown, {'ok' => 1}, "[$MODE] requestReset: neznama adresa -> ok");
    is(mailcount(), $before, "[$MODE] requestReset: neznama adresa e-mail nedostane");

    my $known = call(client(), sub { $ACC->requestReset(' ' . uc($email) . ' ') }, HTTP_HOST => 'evil.example');
    is_deeply($known, $unknown, "[$MODE] requestReset: znama adresa odpovida stejne jako neznama");
    is(mailcount(), $before + 1, "[$MODE] requestReset: znama adresa dostane jeden e-mail");

    my $row = account($email);
    is($row->{'token_type'},   'reset', "[$MODE] requestReset: typ odkazu reset");
    is($row->{'token_expire'}, stamp($NOW + 3600), "[$MODE] requestReset: odkaz plati 60 minut");
    my $mail = lastmail($email);
    is($mail->{'subject'}, "New password \xe2\x80\x93 Web T51", "[$MODE] e-mail: jazyk uctu (EN), ne jazyk requestu");
    like($mail->{'body'}, qr/\AHello,\n\n/, "[$MODE] e-mail: anglicke osloveni");
    like($mail->{'body'}, qr/valid for 60 minutes/, "[$MODE] e-mail: platnost v minutach");
    unlike($mail->{'body'}, qr/[\xc3-\xc5][\x80-\xbf]/, "[$MODE] e-mail: anglicky text nema ceska pismena");
    like($mail->{'link'}, qr{\Ahttps://accounts\.example/pwe\.fcgi\?page=account&func=default&form=reset&token=[0-9a-f]{64}\z}, "[$MODE] e-mail: odkaz z konfigurace, ne z hlavicky Host");
    unlike($mail->{'text'}, qr/evil/, "[$MODE] e-mail: podvrzeny Host v nem neni");
    my $t1 = $mail->{'token'};
    is(sha256_hex($t1), $row->{'token_hash'}, "[$MODE] requestReset: v tabulce jen otisk tokenu");

    is_deeply(call(client(), sub { $ACC->requestReset('neni adresa') }), $unknown, "[$MODE] requestReset: neplatna adresa -> stejna odpoved");
    is_deeply(call(client(), sub { $ACC->requestReset(addr('off')) }), $unknown, "[$MODE] requestReset: vypnuty ucet -> stejna odpoved");
    is(scalar(mails(addr('off'))), 0, "[$MODE] requestReset: vypnuty ucet e-mail nedostane");

    # druha zadost nahradi odkaz
    call(client(), sub { $ACC->requestReset($email) });
    my $t2 = lastmail($email)->{'token'};
    isnt($t2, $t1, "[$MODE] requestReset: druha zadost vyda novy odkaz");
    is(call($c, sub { $ACC->checkToken($t1, 'reset') }), 0, "[$MODE] requestReset: predchozi odkaz tim prestal platit");
    is(call($c, sub { $ACC->checkToken($t2, 'reset') }), 1, "[$MODE] requestReset: ucet ma jeden platny odkaz");
    is_deeply(call($c, sub { $ACC->confirm($t2) }), {'error' => 'token'}, "[$MODE] odkaz na heslo e-mail nepotvrzuje");
    is(call($c, sub { $ACC->checkToken($t2, 'reset') }), 1, "[$MODE] ... a zustava platny");

    # limit e-mailu na adresu, stejny pro znamou i neznamou
    call(client(), sub { $ACC->requestReset($email) });
    my $t3 = lastmail($email)->{'token'};
    $before = mailcount();
    my $over = call(client(), sub { $ACC->requestReset($email) });
    is($over->{'error'}, 'locked', "[$MODE] requestReset: ctvrta zadost za hodinu je odmitnuta");
    ok(($over->{'retry_after'} >= 1 and $over->{'retry_after'} <= 3600), "[$MODE] requestReset: retry_after");
    is(mailcount(), $before, "[$MODE] requestReset: nad limit se e-mail neposila");
    is(call($c, sub { $ACC->checkToken($t3, 'reset') }), 1, "[$MODE] requestReset: odmitnuta zadost platny odkaz nerusi");
    my @ghost = map { call(client(), sub { $ACC->requestReset(addr('nobody2')) }) } (1 .. 4);
    is_deeply([map { $_->{'error'} || 'ok' } @ghost], ['ok', 'ok', 'ok', 'locked'], "[$MODE] requestReset: neznama adresa narazi na stejny limit");

    # okno limitu neni delsi nez platnost odkazu: po dobu zamku ma majitel ve schrance platny odkaz
    {
        local $C->{'accounts'}->{'reset_minutes'} = 10;
        my $short = addr('shortlink');
        call(client(), sub { $ACC->create(email => $short, password => $PW) });
        call(client(), sub { $ACC->requestReset($short) }) foreach (1 .. 3);
        my $last = lastmail($short)->{'token'};
        my $over = call(client(), sub { $ACC->requestReset($short) });
        is($over->{'error'}, 'locked', "[$MODE] requestReset s kratsi platnosti odkazu: ctvrta zadost je odmitnuta");
        ok(($over->{'retry_after'} >= 1 and $over->{'retry_after'} <= 600), "[$MODE] ... nejdele na dobu platnosti odkazu ($over->{'retry_after'} s)");
        is(call(client(), sub { $ACC->checkToken($last, 'reset') }), 1, "[$MODE] ... a posledni rozeslany odkaz plati");
        $NOW += 601;
        is(call(client(), sub { $ACC->checkToken($last, 'reset') }), 0, "[$MODE] ... po vyprseni odkazu");
        is_deeply(call(client(), sub { $ACC->requestReset($short) }), {'ok' => 1}, "[$MODE] ... jde pozadat o novy");
    }

    # dve prihlasene session a nove heslo odkazem
    my ($s1, $s2) = (client(), client());
    login($s1, $email, $PW);
    login($s2, $email, $PW);
    is(scalar(sessions($uid)), 2, "[$MODE] ucet je prihlasen ve dvou session");

    my $v = client();
    is_deeply(call($v, sub { $ACC->resetPassword('b' x 64, $PW2) }), {'error' => 'token'}, "[$MODE] resetPassword: neznamy odkaz");
    is_deeply(call($v, sub { $ACC->resetPassword($t3, 'kratke') }), {'error' => 'password'}, "[$MODE] resetPassword: kratke heslo");
    is(call($v, sub { $ACC->checkToken($t3, 'reset') }), 1, "[$MODE] resetPassword: odmitnute heslo odkaz nespotrebuje");
    my $hash = account($email)->{'password_hash'};
    is_deeply(call($v, sub { $ACC->resetPassword($t3, $PW2) }), {'ok' => 1, 'email' => $email}, "[$MODE] resetPassword: platny odkaz nastavi heslo");
    $row = account($email);
    isnt($row->{'password_hash'}, $hash, "[$MODE] resetPassword: hash hesla se zmenil");
    like($row->{'password_hash'}, qr/\A\$2[aby]\$04\$/, "[$MODE] resetPassword: nove heslo je hash");
    ok((!filled($row->{'token_hash'}) and !filled($row->{'token_type'}) and !filled($row->{'token_expire'})), "[$MODE] resetPassword: odkaz je z tabulky pryc");
    is(scalar(sessions($uid)), 0, "[$MODE] resetPassword: ostatni session uctu jsou ukoncene");
    ok(!defined(call($s1, sub { $ACC->current() })), "[$MODE] resetPassword: drive prihlaseny klient uz prihlaseny neni");
    is_deeply(call($v, sub { $ACC->resetPassword($t3, $PW) }), {'error' => 'token'}, "[$MODE] resetPassword: odkaz plati jen jednou");
    my ($acc, $why) = login(client(), $email, $PW);
    is($why, 'invalid', "[$MODE] resetPassword: stare heslo uz neplati");
    ($acc) = login(client(), $email, $PW2);
    ok($acc, "[$MODE] resetPassword: nove heslo plati");

    # vyprseni po 60 minutach
    $NOW += 3601;
    call(client(), sub { $ACC->requestReset($email) });
    my $t4 = lastmail($email)->{'token'};
    $NOW += 3598;
    is(call($c, sub { $ACC->checkToken($t4, 'reset') }), 1, "[$MODE] odkaz na heslo plati jeste tesne pred koncem 60 minut");
    $NOW += 3;
    is_deeply(call($c, sub { $ACC->resetPassword($t4, $PW) }), {'error' => 'token'}, "[$MODE] resetPassword: vyprsely odkaz");
    ($acc) = login(client(), $email, $PW2);
    ok($acc, "[$MODE] ... heslo zustalo");

    # prihlaseny klient si heslo obnovi sam: jeho session zustava, ostatni konci
    $NOW += 3601;
    ($s1, $s2) = (client(), client());
    login($s1, $email, $PW2);
    login($s2, $email, $PW2);
    call(client(), sub { $ACC->requestReset($email) });
    my $t5 = lastmail($email)->{'token'};
    is_deeply(call($s1, sub { $ACC->resetPassword($t5, $PW) }), {'ok' => 1, 'email' => $email}, "[$MODE] resetPassword z prihlasene session");
    is_deeply([map { $_->{'sid'} } sessions($uid)], [$s1->{'sid'}], "[$MODE] resetPassword: zustala jen session, ktera heslo menila");
    ok(!defined(call($s2, sub { $ACC->current() })), "[$MODE] ... druha je odhlasena");

    # odkaz uctu, ktery byl mezitim vypnut, neplati
    my $q = addr('quit');
    call(client(), sub { $ACC->create(email => $q, password => $PW) });
    call(client(), sub { $ACC->requestReset($q) });
    my $t7 = lastmail($q)->{'token'};
    is(call($c, sub { $ACC->checkToken($t7, 'reset') }), 1, "[$MODE] odkaz na heslo aktivniho uctu plati");
    call($c, sub { my $A = $E->{'ENTITIES'}->createEntityObject('Account', {'where' => 'email = ?', 'conds' => [$q]}); $A->active(0); $A->flush; $A->commit; });
    is(call($c, sub { $ACC->checkToken($t7, 'reset') }), 0, "[$MODE] odkaz uctu vypnuteho po jeho vydani neplati");
    is_deeply(call($c, sub { $ACC->resetPassword($t7, $PW2) }), {'error' => 'token'}, "[$MODE] ... a heslo jim nastavit nejde");

    # obnova hesla potvrdi e-mail nepotvrzeneho uctu a zrusi zamek prihlaseni z teze adresy
    my $p = addr('jana');
    my $k = client();
    call($k, sub { $ACC->register(email => $p, password => $PW) });
    login($k, $p, "Spatne-heslo-$_") foreach (1 .. 5);
    (undef, $why) = login($k, $p, $PW);
    is($why, 'locked', "[$MODE] dvojice e-mail + adresa je zamcena");
    call($k, sub { $ACC->requestReset($p) });
    my $t6 = lastmail($p)->{'token'};
    is_deeply(call($k, sub { $ACC->resetPassword($t6, $PW2) }), {'ok' => 1, 'email' => $p}, "[$MODE] resetPassword nepotvrzeneho uctu");
    ok(filled(account($p)->{'email_verified'}), "[$MODE] resetPassword: odkaz dosel do schranky, e-mail je potvrzeny");
    ($acc, $why) = login($k, $p, $PW2);
    ok($acc, "[$MODE] resetPassword: zamek prihlaseni z teze adresy je zruseny") or diag("duvod: " . ($why || ''));
}

# =====================================================================================================
# B6. zmena hesla prihlaseneho uctu
# =====================================================================================================
{
    $NOW += 3601;
    my $email = addr('karel');
    my $uid   = call(client(), sub { $ACC->create(email => $email, password => $PW) })->{'uid'};

    is_deeply(call(client(), sub { $ACC->changePassword($PW, $PW2) }), {'error' => 'login'}, "[$MODE] changePassword: nikdo neni prihlasen");

    my ($s1, $s2) = (client(), client());
    login($s1, $email, $PW);
    login($s2, $email, $PW);
    call(client(), sub { $ACC->requestReset($email) });
    my $token = lastmail($email)->{'token'};
    my $hash  = account($email)->{'password_hash'};

    is_deeply(call($s1, sub { $ACC->changePassword($PW, 'kratke') }), {'error' => 'password'}, "[$MODE] changePassword: kratke nove heslo");
    is_deeply(call($s1, sub { $ACC->changePassword('Spatne-heslo-51', $PW2) }), {'error' => 'invalid'}, "[$MODE] changePassword: spatne stare heslo");
    is(account($email)->{'password_hash'}, $hash, "[$MODE] changePassword: neuspech heslo nemeni");
    is(scalar(sessions($uid)), 2, "[$MODE] changePassword: neuspech session nerusi");

    my $sid = $s1->{'sid'};
    is_deeply(call($s1, sub { $ACC->changePassword($PW, $PW2) }), {'ok' => 1}, "[$MODE] changePassword: zmena hesla");
    isnt(account($email)->{'password_hash'}, $hash, "[$MODE] changePassword: novy hash");
    isnt($s1->{'sid'}, $sid, "[$MODE] changePassword: id session se vymenilo");
    is_deeply([map { $_->{'sid'} } sessions($uid)], [$s1->{'sid'}], "[$MODE] changePassword: ostatni session uctu jsou ukoncene");
    is(call($s1, sub { ($ACC->current() || {})->{'email'} }), $email, "[$MODE] changePassword: menici session zustava prihlasena");
    ok(!defined(call($s2, sub { $ACC->current() })), "[$MODE] changePassword: druha session je odhlasena");
    is(call(client(), sub { $ACC->checkToken($token, 'reset') }), 0, "[$MODE] changePassword: rozeslany odkaz na heslo prestal platit");
    my ($acc, $why) = login(client(), $email, $PW);
    is($why, 'invalid', "[$MODE] changePassword: stare heslo neplati");
    ($acc) = login(client(), $email, $PW2);
    ok($acc, "[$MODE] changePassword: nove heslo plati");

    # limit spatnych starych hesel
    my @why;
    foreach my $n (1 .. 5) {
        push(@why, call($s1, sub { $ACC->changePassword("Spatne-heslo-$n", $PW) })->{'error'});
    }
    is_deeply(\@why, [('invalid') x 5], "[$MODE] changePassword: uspesna zmena pocitadlo vynulovala, pet spatnych hesel projde k overeni");
    my $locked = call($s1, sub { $ACC->changePassword($PW2, $PW) });
    is($locked->{'error'}, 'locked', "[$MODE] changePassword: po peti spatnych heslech zamceno i pro spravne");
    ok(($locked->{'retry_after'} >= 1 and $locked->{'retry_after'} <= 900), "[$MODE] changePassword: retry_after");
}

# =====================================================================================================
# B7. pozvanka, odkazy v e-mailech, session bez sloupce uid
# =====================================================================================================
{
    $NOW += 3601;
    my $email = addr('lada');
    my $c     = client();
    my $made  = call($c, sub { $ACC->create(email => $email, name => 'Lada', groups => 'admin', invite => 1) });
    ok($made->{'ok'}, "[$MODE] create s pozvankou");

    my $row = account($email);
    ok(!filled($row->{'password_hash'}),  "[$MODE] pozvanka: ucet zatim nema heslo");
    ok(!filled($row->{'email_verified'}), "[$MODE] pozvanka: e-mail zatim neni potvrzeny");
    is($row->{'token_type'},   'reset', "[$MODE] pozvanka: odkaz na nastaveni hesla");
    is($row->{'token_expire'}, stamp($NOW + 48 * 3600), "[$MODE] pozvanka: plati 48 hodin");
    my $mail = lastmail($email);
    is($mail->{'subject'}, "Pozv\xc3\xa1nka \xe2\x80\x93 Web T51", "[$MODE] pozvanka: predmet");
    like($mail->{'link'}, qr{&form=reset&token=[0-9a-f]{64}\z}, "[$MODE] pozvanka: odkaz na formular noveho hesla");
    like($mail->{'body'}, qr/Odkaz plat\xc3\xad 48 hodin/, "[$MODE] pozvanka: platnost v textu");

    my (undef, $why) = login(client(), $email, $PW);
    is($why, 'invalid', "[$MODE] pozvanka: bez hesla se prihlasit nejde");
    $NOW += 3 * 3600;
    is_deeply(call($c, sub { $ACC->resetPassword($mail->{'token'}, $PW) }), {'ok' => 1, 'email' => $email}, "[$MODE] pozvanka: heslo nastaveno i po vice nez 60 minutach");
    ok(filled(account($email)->{'email_verified'}), "[$MODE] pozvanka: pouziti odkazu potvrdi e-mail");
    my $k = client();
    my ($acc) = login($k, $email, $PW);
    ok($acc, "[$MODE] pozvanka: prihlaseni novym heslem");
    is($k->{'groups'}, 'admin,user', "[$MODE] pozvanka: skupina z create");

    # koren odkazu
    {
        local $C->{'http'}->{'base_url'} = 'https://www.example.org';
        call(client(), sub { $ACC->requestReset($email) }, HTTP_HOST => 'evil.example');
        like(lastmail($email)->{'link'}, qr{\Ahttps://www\.example\.org/pwe\.fcgi\?page=account&func=default&form=reset&token=}, "[$MODE] odkaz: http.base_url se schematem je zavazne");
    }
    {
        local $C->{'http'}->{'base_scheme'} = 'http';
        local $C->{'http'}->{'http_host_path'} = '/app/';
        call(client(), sub { $ACC->requestReset($email) }, HTTP_HOST => 'evil.example', HTTPS => 'on');
        like(lastmail($email)->{'link'}, qr{\Ahttp://accounts\.example/app/pwe\.fcgi\?page=account}, "[$MODE] odkaz: schema z http.base_scheme a cesta z http.http_host_path");
    }
    {
        # regrese: s hezkymi adresami vraci url() adresu od korene serveru - odkaz mel dve lomitka
        $NOW += 3601;
        local $C->{'http'}->{'routes'} = [{path => '/ucet/:form?', page => 'account', func => 'default'}, {path => '/novinky', page => 'news'}];
        local $E->{'WEB'}->{'routes'};
        call(client(), sub { $ACC->requestReset($email) }, HTTP_HOST => 'evil.example');
        like(lastmail($email)->{'link'}, qr{\Ahttps://accounts\.example/ucet/reset\?token=[0-9a-f]{64}\z}, "[$MODE] odkaz: s http.routes je adresa od korene webu (jedno lomitko)");
        local $C->{'http'}->{'http_host_path'} = '/app/';
        $NOW += 3601;
        call(client(), sub { $ACC->requestReset($email) });
        like(lastmail($email)->{'link'}, qr{\Ahttps://accounts\.example/app/ucet/reset\?token=}, "[$MODE] ... i s webem v podadresari");
        local $C->{'accounts'}->{'page'} = 'ucet2';
        $NOW += 3601;
        call(client(), sub { $ACC->requestReset($email) });
        like(lastmail($email)->{'link'}, qr{\Ahttps://accounts\.example/app/pwe\.fcgi\?page=ucet2&func=default&form=reset&token=}, "[$MODE] ... a stranka bez cesty ma adresu se skriptem");
    }
    $E->{'WEB'}->{'routes'} = undef;
    {
        $NOW += 3601;
        local $C->{'http'}->{'base_url'} = '';
        my $before = mailcount();
        my $from   = loglen();
        is_deeply(call(client(), sub { $ACC->requestReset($email) }, HTTP_HOST => 'evil.example'), {'ok' => 1}, "[$MODE] odkaz: bez http.base_url odpoved stejna");
        is(mailcount(), $before, "[$MODE] odkaz: bez http.base_url se e-mail neposle (z hlavicky Host se neslozi)");
        like(logtail($from), qr/\[E\][^\n]*http\.base_url neni nastaveno/, "[$MODE] odkaz: chyba je v logu");
    }
    {
        local $C->{'accounts'}->{'page'}       = 'ucet';
        local $C->{'accounts'}->{'email_from'} = 'ucty@example.org';
        call(client(), sub { $ACC->requestReset($email) });
        my $m = lastmail($email);
        like($m->{'link'}, qr{\?page=ucet&func=default&form=reset&token=}, "[$MODE] odkaz: stranka z accounts.page");
        is($m->{'mailfrom'}, 'ucty@example.org', "[$MODE] e-mail: odesilatel z accounts.email_from");
    }

    # tabulka session bez sloupce uid: prihlaseni nejde ulozit
    {
        no warnings 'redefine';
        my $orig = \&Services::Session::Session::existKey;
        local *Services::Session::Session::existKey = sub { return undef if ($_[1] eq 'uid'); return $orig->(@_); };
        my $from = loglen();
        my $x    = client();
        ($acc, $why) = login($x, $email, $PW);
        ok(!defined($acc), "[$MODE] session bez sloupce uid: prihlaseni se nepovede");
        is($why, 'error', "[$MODE] ... duvod error");
        like(logtail($from), qr/\[E\][^\n]*tabulka session nema sloupec uid/, "[$MODE] ... s radou v logu");
    }
}

# =====================================================================================================
# C. stranka pres callPageFunc
# =====================================================================================================
{
    $NOW += 3601;
    my $PAGE = $P->getPageObject('account');
    foreach my $func (qw(login logout register confirm forgot reset password)) {
        is_deeply($PAGE->{'method'}->{$func}, ['POST'], "stranka: akce $func prijima jen POST");
        ok(ref($PAGE->{'func'}->{$func}) eq 'ARRAY', "stranka: akce $func je registrovana");
    }
    foreach my $func (sort keys %{$PAGE->{'rules'}}) {
        ok(($PAGE->{'error'}->{$func} and $PAGE->can($PAGE->{'error'}->{$func})), "stranka: akce $func s validaci ma chybovou metodu");
    }
    is_deeply([sort keys %{$PAGE->{'throttle'}}], [qw(confirm forgot login password register reset)], 'stranka: limit volani u akci, ktere jde zkouset opakovane');
    is_deeply([sort keys %{$PAGE->{'func'}}], [qw(confirm default forgot login logout password register reset)], 'stranka: seznam akci');

    my $email = addr('marta');
    my $evil  = '<b>Zlobr</b>"\'';
    my $uid   = call(client(), sub { $ACC->create(email => $email, password => $PW, name => $evil) })->{'uid'};

    # prihlasovaci formular
    my $c = client();
    my $x = page($c, 'default', 'GET');
    is($x->{'status'}, 200, "[$MODE] stranka: GET default -> 200");
    ok(!defined($x->{'code'}), "[$MODE] stranka: akce konci return bez hodnoty");
    like($x->{'body'}, qr/<title>P\xc5\x99ihl\xc3\xa1\xc5\xa1en\xc3\xad \| Web T51<\/title>/, "[$MODE] stranka: titulek");
    like($x->{'body'}, qr/<input type="hidden" name="func" value="login" \/>/, "[$MODE] stranka: prihlasovaci formular");
    like($x->{'body'}, qr/<input type="hidden" name="csrf_token" value="[0-9a-f]{32}" \/>/, "[$MODE] stranka: formular nese token proti CSRF");
    like($x->{'body'}, qr/<input type="password"[^>]*name="password"[^>]*autocomplete="current-password"/, "[$MODE] stranka: pole hesla");
    like($x->{'body'}, qr/href="pwe\.fcgi\?page=account&amp;func=default&amp;form=forgot"/, "[$MODE] stranka: odkaz na zapomenute heslo");
    like($x->{'body'}, qr/form=register"/, "[$MODE] stranka: se zapnutou registraci odkaz na registraci");
    unlike($x->{'body'}, qr/\[msg\.|\[account\./, "[$MODE] stranka: zadny chybejici text");
    {
        local $C->{'accounts'}->{'registration'} = 0;
        $x = page($c, 'default', 'GET');
        unlike($x->{'body'}, qr/form=register/, "[$MODE] stranka: s vypnutou registraci odkaz na registraci neni");
        $x = page($c, 'default', 'GET', 'form' => 'register');
        is($x->{'code'}, 404, "[$MODE] stranka: formular registrace s vypnutou registraci -> 404");
        is($x->{'raw'}, '', "[$MODE] ... bez vystupu (chybovou stranku pripoji engine)");
        $x = page($c, 'register', 'POST', 'email' => addr('n1'), 'password' => $PW, 'password2' => $PW);
        is($x->{'code'}, 404, "[$MODE] stranka: akce register s vypnutou registraci -> 404");
        $x = page($c, 'register', 'POST', 'email' => 'spatne', 'password' => $PW, 'password2' => $PW);
        is($x->{'code'}, 404, "[$MODE] stranka: ... i kdyz validace selze");
        ok(!account(addr('n1')), "[$MODE] stranka: ucet nevznikl");
    }

    # validace
    $x = page($c, 'default', 'GET', 'form' => 'cokoli');
    is($x->{'code'}, 404, "[$MODE] stranka: neznamy formular -> 404");
    $x = page($c, 'login', 'POST', 'email' => '"><script>alert(1)</script>', 'password' => $PW);
    is($x->{'status'}, 400, "[$MODE] stranka: neplatny e-mail -> 400");
    unlike($x->{'body'}, qr/<script>alert/, "[$MODE] stranka: hodnota z requestu se nevraci neescapovana");
    like($x->{'body'}, qr/value="&quot;&gt;&lt;script&gt;alert\(1\)&lt;\/script&gt;"/, "[$MODE] stranka: ... vraci se escapovana v poli");
    like($x->{'body'}, qr/Zadejte platnou e-mailovou adresu\./, "[$MODE] stranka: chyba stoji u pole");
    like($x->{'body'}, qr/name="email"[^>]*aria-invalid="true"|aria-invalid="true"[^>]*name="email"|is-invalid[^>]*name="email"/, "[$MODE] stranka: pole je oznacene jako chybne");
    $x = page($c, 'login', 'POST', 'email' => $email);
    is($x->{'status'}, 400, "[$MODE] stranka: chybi heslo -> 400");
    like($x->{'body'}, qr/Vypl\xc5\x88te heslo\./, "[$MODE] stranka: text chybejiciho hesla");

    # spatne a spravne heslo
    my $sid = $c->{'sid'};
    $x = page($c, 'login', 'POST', 'email' => $email, 'password' => 'Spatne-heslo-51');
    is($x->{'status'}, 200, "[$MODE] stranka: spatne heslo -> formular znovu");
    like($x->{'body'}, qr/Nespr\xc3\xa1vn\xc3\xbd e-mail nebo heslo\./, "[$MODE] stranka: spolecna zprava pro spatny e-mail i heslo");
    like($x->{'body'}, qr/name="email" value="\Q$email\E"/, "[$MODE] stranka: e-mail zustal vyplneny");
    unlike($x->{'body'}, qr/Spatne-heslo-51/, "[$MODE] stranka: heslo se do formulare nevraci");
    my $y = page(client(), 'login', 'POST', 'email' => addr('nikdo2'), 'password' => 'Spatne-heslo-51');
    (my $b1 = $x->{'body'}) =~ s/\Q$email\E|[0-9a-f]{32}//g;
    (my $b2 = $y->{'body'}) =~ s/\Q@{[addr('nikdo2')]}\E|[0-9a-f]{32}//g;
    is($b2, $b1, "[$MODE] stranka: odpoved pro neznamy ucet je stejna jako pro spatne heslo");
    is($y->{'status'}, $x->{'status'}, "[$MODE] stranka: ... i stavovy kod");

    $x = page($c, 'login', 'POST', 'email' => $email, 'password' => $PW);
    is($x->{'status'}, 303, "[$MODE] stranka: prihlaseni -> presmerovani 303");
    is($x->{'headers'}->{'location'}, 'pwe.fcgi?page=default&func=default', "[$MODE] stranka: na stranku accounts.home");
    is($x->{'body'}, '', "[$MODE] stranka: presmerovani bez tela");
    isnt($c->{'sid'}, $sid, "[$MODE] stranka: prihlaseni vymenilo id session");
    is($c->{'uid'}, $uid, "[$MODE] stranka: klient je prihlasen");

    # prihlaseny: ucet, zprava z predchoziho requestu, escapovani jmena
    $x = page($c, 'default', 'GET');
    like($x->{'body'}, qr/Jste p\xc5\x99ihl\xc3\xa1\xc5\xa1eni\./, "[$MODE] stranka: zprava o prihlaseni prezila presmerovani");
    like($x->{'body'}, qr/<strong>\Q$email\E<\/strong>/, "[$MODE] stranka: prihlaseny vidi svuj ucet");
    like($x->{'body'}, qr/&lt;b&gt;Zlobr&lt;\/b&gt;&quot;&#39;/, "[$MODE] stranka: jmeno z databaze je escapovane");
    unlike($x->{'body'}, qr/<b>Zlobr/, "[$MODE] stranka: ... a neescapovane tam neni");
    like($x->{'body'}, qr/name="func" value="logout"/, "[$MODE] stranka: tlacitko odhlaseni je formular POST");
    $x = page($c, 'default', 'GET');
    unlike($x->{'body'}, qr/Jste p\xc5\x99ihl\xc3\xa1\xc5\xa1eni\./, "[$MODE] stranka: zprava se zobrazi jen jednou");

    # zmena hesla
    $x = page($c, 'default', 'GET', 'form' => 'password');
    like($x->{'body'}, qr/name="func" value="password"/, "[$MODE] stranka: formular zmeny hesla");
    like($x->{'body'}, qr/Nejm\xc3\xa9n\xc4\x9b 10 znak\xc5\xaf\./, "[$MODE] stranka: napoveda s delkou z pwe.password_min");
    $x = page($c, 'password', 'POST', 'password_old' => $PW, 'password' => $PW2, 'password2' => 'Neco-jineho-51');
    is($x->{'status'}, 400, "[$MODE] stranka: ruzna nova hesla -> 400");
    like($x->{'body'}, qr/Hesla se neshoduj\xc3\xad\./, "[$MODE] stranka: text neshody hesel");
    $x = page($c, 'password', 'POST', 'password_old' => $PW, 'password' => 'kratke', 'password2' => 'kratke');
    is($x->{'status'}, 400, "[$MODE] stranka: kratke nove heslo -> 400");
    like($x->{'body'}, qr/Heslo mus\xc3\xad m\xc3\xadt nejm\xc3\xa9n\xc4\x9b 10 znak\xc5\xaf/, "[$MODE] stranka: text s delkou hesla");
    $x = page($c, 'password', 'POST', 'password_old' => 'Spatne-heslo-51', 'password' => $PW2, 'password2' => $PW2);
    is($x->{'status'}, 200, "[$MODE] stranka: spatne soucasne heslo -> formular znovu");
    like($x->{'body'}, qr/Sou\xc4\x8dasn\xc3\xa9 heslo nesouhlas\xc3\xad\./, "[$MODE] stranka: text spatneho soucasneho hesla");
    {
        # hodnota, ktera neprojde pravidlem (ridici znak): Libs::Pages ji loguje jako chybu vstupu - musi byt maskovana
        my $from = loglen();
        $x = page($c, 'password', 'POST', 'password_old' => "Tajne-stare\theslo-51", 'password' => $PW2, 'password2' => $PW2);
        is($x->{'status'}, 400, "[$MODE] stranka: soucasne heslo s ridicim znakem -> 400");
        my $log = logtail($from);
        like($log, qr/Invalid rule: is_regx password_old:\*\*\*/, "[$MODE] stranka: chyba vstupu pole password_old je v logu s maskovanou hodnotou");
        unlike($log, qr/Tajne-stare|heslo-51/, "[$MODE] stranka: soucasne heslo se do logu nezapise");
    }
    my $other = client();
    page($other, 'login', 'POST', 'email' => $email, 'password' => $PW);
    is(scalar(sessions($uid)), 2, "[$MODE] stranka: ucet prihlasen ve dvou session");
    $x = page($c, 'password', 'POST', 'password_old' => $PW, 'password' => $PW2, 'password2' => $PW2);
    is($x->{'status'}, 303, "[$MODE] stranka: zmena hesla -> presmerovani");
    is_deeply([map { $_->{'sid'} } sessions($uid)], [$c->{'sid'}], "[$MODE] stranka: zmena hesla ukoncila druhou session");
    $x = page($other, 'default', 'GET');
    like($x->{'body'}, qr/name="func" value="login"/, "[$MODE] stranka: druhy klient vidi prihlasovaci formular");
    $x = page($other, 'default', 'GET', 'form' => 'password');
    like($x->{'body'}, qr/Heslo m\xc5\xaf\xc5\xbee zm\xc4\x9bnit jen p\xc5\x99ihl\xc3\xa1\xc5\xa1en\xc3\xbd/, "[$MODE] stranka: zmena hesla bez prihlaseni vede na prihlaseni");
    $x = page($other, 'password', 'POST', 'password_old' => $PW2, 'password' => $PW, 'password2' => $PW);
    like($x->{'body'}, qr/name="func" value="login"/, "[$MODE] stranka: akce password bez prihlaseni heslo nezmeni");

    # odhlaseni
    $sid = $c->{'sid'};
    $x = page($c, 'logout', 'POST');
    is($x->{'status'}, 303, "[$MODE] stranka: odhlaseni -> presmerovani");
    is($x->{'headers'}->{'location'}, 'pwe.fcgi?page=account&func=default', "[$MODE] stranka: na prihlasovaci formular");
    ok(!session($sid), "[$MODE] stranka: odhlaseni zrusilo session");
    $x = page($c, 'default', 'GET');
    like($x->{'body'}, qr/Byli jste odhl\xc3\xa1\xc5\xa1eni\./, "[$MODE] stranka: zprava o odhlaseni v nove session");
    like($x->{'body'}, qr/name="func" value="login"/, "[$MODE] stranka: po odhlaseni prihlasovaci formular");

    # zamek: 429 s Retry-After
    my $l = client();
    page($l, 'login', 'POST', 'email' => $email, 'password' => "Spatne-heslo-$_") foreach (1 .. 5);
    $x = page($l, 'login', 'POST', 'email' => $email, 'password' => $PW2);
    is($x->{'status'}, 429, "[$MODE] stranka: sesty pokus -> 429");
    like($x->{'headers'}->{'retry-after'} || '', qr/\A[1-9][0-9]{0,2}\z/, "[$MODE] stranka: hlavicka Retry-After");
    like($x->{'body'}, qr/P\xc5\x99\xc3\xadli\xc5\xa1 mnoho pokus\xc5\xaf\. Zkuste to znovu za 15 min\./, "[$MODE] stranka: zprava s dobou cekani");
    ok(!defined($l->{'uid'}), "[$MODE] stranka: zamceny klient neni prihlasen");

    # registrace a potvrzeni
    my $new = addr('nora');
    my $r   = client();
    $x = page($r, 'default', 'GET', 'form' => 'register');
    like($x->{'body'}, qr/name="func" value="register"/, "[$MODE] stranka: formular registrace");
    like($x->{'body'}, qr/name="password2"/, "[$MODE] stranka: heslo se zadava dvakrat");
    $x = page($r, 'register', 'POST', 'email' => $new, 'password' => $PW, 'password2' => 'Jinak-napsane-51', 'name' => 'Nora');
    is($x->{'status'}, 400, "[$MODE] stranka: registrace s ruznymi hesly -> 400");
    like($x->{'body'}, qr/name="name" value="Nora"/, "[$MODE] stranka: vyplnene jmeno zustalo");
    ok(!account($new), "[$MODE] stranka: ucet nevznikl");
    $x = page($r, 'register', 'POST', 'email' => $new, 'password' => 'kratke', 'password2' => 'kratke');
    is($x->{'status'}, 400, "[$MODE] stranka: registrace s kratkym heslem -> 400");
    like($x->{'body'}, qr/Heslo mus\xc3\xad m\xc3\xadt nejm\xc3\xa9n\xc4\x9b 10 znak\xc5\xaf/, "[$MODE] stranka: text s nejmensi delkou hesla");
    ok(!account($new), "[$MODE] stranka: ucet s kratkym heslem nevznikl");
    $x = page($r, 'register', 'POST', 'email' => $new, 'password' => $PW, 'password2' => $PW, 'name' => 'x' x 130);
    is($x->{'status'}, 200, "[$MODE] stranka: jmeno delsi nez 120 znaku -> formular znovu");
    like($x->{'body'}, qr/Jm\xc3\xa9no sm\xc3\xad m\xc3\xadt nejv\xc3\xbd\xc5\xa1 120 znak\xc5\xaf\./, "[$MODE] stranka: text dlouheho jmena");
    $x = page($r, 'register', 'POST', 'email' => $new, 'password' => $PW, 'password2' => $PW, 'name' => 'Nora');
    is($x->{'status'}, 303, "[$MODE] stranka: registrace -> presmerovani");
    my $z = page(client(), 'register', 'POST', 'email' => $email, 'password' => $PW, 'password2' => $PW);
    is_deeply([$z->{'status'}, $z->{'headers'}->{'location'}], [$x->{'status'}, $x->{'headers'}->{'location'}], "[$MODE] stranka: registrace adresy s uctem odpovida stejne");
    $x = page($r, 'default', 'GET');
    like($x->{'body'}, qr/Na zadanou adresu jsme poslali e-mail s odkazem\./, "[$MODE] stranka: zprava po registraci");
    my $token = lastmail($new)->{'token'};
    $x = page($r, 'default', 'GET', 'form' => 'confirm', 'token' => $token);
    like($x->{'body'}, qr/name="func" value="confirm"/, "[$MODE] stranka: odkaz z e-mailu zobrazi potvrzovaci formular");
    like($x->{'body'}, qr/<input type="hidden" name="token" value="$token" \/>/, "[$MODE] stranka: s tokenem ve skrytem poli");
    like($x->{'body'}, qr/<input type="password"[^>]*name="password"[^>]*autocomplete="current-password"/, "[$MODE] stranka: potvrzovaci formular se pta na heslo z registrace");
    is($x->{'headers'}->{'referrer-policy'}, 'no-referrer', "[$MODE] stranka: adresa s odkazem z e-mailu se neposila v hlavicce Referer");
    ok(!filled(account($new)->{'email_verified'}), "[$MODE] stranka: samotne otevreni odkazu (GET) e-mail nepotvrdi");
    $x = page($r, 'default', 'GET', 'form' => 'confirm', 'token' => 'c' x 64);
    like($x->{'body'}, qr/Odkaz na potvrzen\xc3\xad e-mailu nen\xc3\xad platn\xc3\xbd/, "[$MODE] stranka: neznamy odkaz -> zprava");
    $x = page($r, 'default', 'GET', 'form' => 'confirm', 'token' => 'zkraceny');
    is($x->{'status'}, 400, "[$MODE] stranka: poskozeny odkaz -> 400");
    like($x->{'body'}, qr/Odkaz na potvrzen\xc3\xad e-mailu nen\xc3\xad platn\xc3\xbd/, "[$MODE] stranka: ... se stejnou zpravou");
    $x = page($r, 'confirm', 'POST', 'token' => $token);
    is($x->{'status'}, 400, "[$MODE] stranka: potvrzeni bez hesla -> 400");
    like($x->{'body'}, qr/Vypl\xc5\x88te heslo\./, "[$MODE] stranka: text chybejiciho hesla");
    like($x->{'body'}, qr/name="token" value="$token"/, "[$MODE] stranka: formular si token nechal");
    $x = page($r, 'confirm', 'POST', 'token' => $token, 'password' => 'Spatne-heslo-51');
    is($x->{'status'}, 200, "[$MODE] stranka: potvrzeni se spatnym heslem -> formular znovu");
    like($x->{'body'}, qr/Heslo nesouhlas\xc3\xad s heslem z registrace\./, "[$MODE] stranka: text spatneho hesla u potvrzeni");
    like($x->{'body'}, qr/name="token" value="$token"/, "[$MODE] stranka: formular si token nechal i po spatnem hesle");
    unlike($x->{'body'}, qr/Spatne-heslo-51/, "[$MODE] stranka: heslo se do formulare nevraci");
    ok(!filled(account($new)->{'email_verified'}), "[$MODE] stranka: spatne heslo e-mail nepotvrdi");
    $sid = $r->{'sid'};
    $x = page($r, 'confirm', 'POST', 'token' => $token, 'password' => $PW);
    is($x->{'status'}, 303, "[$MODE] stranka: potvrzeni -> presmerovani");
    is($x->{'headers'}->{'location'}, 'pwe.fcgi?page=default&func=default', "[$MODE] stranka: potvrzeni ucet rovnou prihlasi a vede na stranku accounts.home");
    ok(filled(account($new)->{'email_verified'}), "[$MODE] stranka: e-mail je potvrzeny");
    isnt($r->{'sid'}, $sid, "[$MODE] stranka: prihlaseni po potvrzeni vymenilo id session");
    is($r->{'uid'}, account($new)->{'uid'}, "[$MODE] stranka: klient je po potvrzeni prihlasen");
    $x = page($r, 'default', 'GET');
    like($x->{'body'}, qr/E-mail je potvrzen a jste p\xc5\x99ihl\xc3\xa1\xc5\xa1eni\./, "[$MODE] stranka: zprava po potvrzeni");
    page($r, 'logout', 'POST');
    $x = page($r, 'confirm', 'POST', 'token' => $token, 'password' => $PW);
    is($x->{'status'}, 200, "[$MODE] stranka: pouzity odkaz -> stranka se zpravou");
    like($x->{'body'}, qr/Odkaz na potvrzen\xc3\xad e-mailu nen\xc3\xad platn\xc3\xbd/, "[$MODE] stranka: text pouziteho odkazu");

    # obnova hesla
    my $f = client();
    $x = page($f, 'forgot', 'POST', 'email' => $new);
    is($x->{'status'}, 303, "[$MODE] stranka: zadost o odkaz -> presmerovani");
    $z = page(client(), 'forgot', 'POST', 'email' => addr('nikdo3'));
    is_deeply([$z->{'status'}, $z->{'headers'}->{'location'}], [$x->{'status'}, $x->{'headers'}->{'location'}], "[$MODE] stranka: zadost pro neznamou adresu odpovida stejne");
    $x = page($f, 'default', 'GET');
    like($x->{'body'}, qr/Pokud k zadan\xc3\xa9 adrese existuje \xc3\xba\xc4\x8det/, "[$MODE] stranka: zprava neprozradi, jestli ucet existuje");
    $token = lastmail($new)->{'token'};
    $x = page($f, 'default', 'GET', 'form' => 'reset', 'token' => $token);
    like($x->{'body'}, qr/name="func" value="reset"/, "[$MODE] stranka: formular noveho hesla");
    is($x->{'headers'}->{'referrer-policy'}, 'no-referrer', "[$MODE] stranka: ani adresa formulare noveho hesla");
    like($x->{'body'}, qr/name="token" value="$token"/, "[$MODE] stranka: s tokenem");
    $x = page($f, 'reset', 'POST', 'token' => $token, 'password' => $PW2, 'password2' => 'Preklep-v-hesle-51');
    is($x->{'status'}, 400, "[$MODE] stranka: neshoda hesel -> 400");
    like($x->{'body'}, qr/name="token" value="$token"/, "[$MODE] stranka: formular si token nechal");
    $x = page($f, 'reset', 'POST', 'token' => $token, 'password' => $PW2, 'password2' => $PW2);
    is($x->{'status'}, 303, "[$MODE] stranka: nove heslo -> presmerovani");
    $x = page($f, 'default', 'GET', 'form' => 'reset', 'token' => $token);
    like($x->{'body'}, qr/Odkaz na nastaven\xc3\xad hesla nen\xc3\xad platn\xc3\xbd/, "[$MODE] stranka: pouzity odkaz -> zprava");
    like($x->{'body'}, qr/name="func" value="forgot"/, "[$MODE] stranka: ... a formular zadosti o novy");
    $x = page($f, 'login', 'POST', 'email' => $new, 'password' => $PW2);
    is($x->{'status'}, 303, "[$MODE] stranka: prihlaseni novym heslem");

    # limit volani akce z jedne adresy (atribut throttle)
    my $t = client();
    my @codes = map { my $n = $_; my $q = page($t, 'forgot', 'POST', 'email' => addr("thr$n")); $q->{'code'} || $q->{'status'} } (1 .. 11);
    is_deeply(\@codes, [(303) x 10, 429], "[$MODE] stranka: jedenacta zadost o odkaz z jedne adresy -> 429 (atribut throttle)");

    # anglicky
    my $en = client();
    call($en, sub { $UA->setLanguage('EN') });
    $x = page($en, 'default', 'GET');
    like($x->{'body'}, qr/<title>Sign in \| Web T51<\/title>/, "[$MODE] stranka: anglicky titulek");
    like($x->{'body'}, qr/Forgot your password\?/, "[$MODE] stranka: anglicke texty");
    $x = page($en, 'login', 'POST', 'email' => $new, 'password' => 'Spatne-heslo-51');
    like($x->{'body'}, qr/Wrong e-mail or password\./, "[$MODE] stranka: anglicka chyba");
    foreach my $form (qw(register forgot)) {
        $x = page($en, 'default', 'GET', 'form' => $form);
        my ($main) = ($x->{'body'} =~ /(<div class="row justify-content-center">.*)\z/s);
        unlike($main, qr/[\xc3-\xc5][\x80-\xbf]|\[msg\.|\[account\./, "[$MODE] stranka: anglicky formular $form nema ceske ani chybejici texty");
    }
}

# zadne heslo ani token v logu enginu, zadna necekana chyba
{
    my $log = slurp($LOGFILE);
    my @unexpected = grep { /\[E\]/ and !/http\.base_url neni nastaveno|tabulka session nema sloupec uid/ } split(/\n/, $log);
    is_deeply(\@unexpected, [], "[$MODE] log: zadna chyba krome dvou, ktere test vyvolal schvalne");
    unlike($log, qr/uncommitted|nepotvrzen[ae] transakc/i, "[$MODE] log: zadna nepotvrzena transakce");
    unlike($log, qr/\Q$PW\E|\Q$PW2\E|Spatne-heslo/, "[$MODE] log: zadne heslo");
    my @tokens = sent_tokens();
    cmp_ok(scalar(@tokens), '>=', 30, "[$MODE] log: test vydal odkazy");
    is(scalar(grep { !/\A[0-9a-f]{64}\z/ } @tokens), 0, "[$MODE] log: kazdy token z e-mailu ma 64 hex znaku");
    is(scalar(grep { index($log, $_) >= 0 } @tokens), 0, "[$MODE] log: zadny token z e-mailu");
    like($log, qr/Accounts: prihlasen ucet uid:[0-9]+/, "[$MODE] log: zaznamy sluzby v logu jsou (kontrola vyse neni prazdna)");
}

# =====================================================================================================
# D. cely engine (pwe.fcgi jako jednorazove CGI) s cookie a tokenem proti CSRF
# =====================================================================================================
undef($NOW);

sub enc { my $s = shift; $s =~ s/([^A-Za-z0-9_.~-])/sprintf('%%%02X', ord($1))/ge; return $s; }

{

    package T51::Browser;

    sub new { my ($class, %o) = @_; return bless({'cookie' => undef, 'csrf' => '', 'ip' => main::ip(), 'env' => {}, 'log' => '', %o}, $class); }

    sub request {
        my ($self, %r) = @_;
        my %env = ('REMOTE_ADDR' => $self->{'ip'}, 'HTTP_HOST' => 'accounts.example', %{$self->{'env'}}, %{$r{'env'} || {}});
        my ($out, $err) = main::run_cgi($WEB, core => $ROOT, loglevel => 3, env => \%env, (defined($self->{'cookie'}) ? (cookie => $self->{'cookie'}) : ()), (defined($r{'post'}) ? (post => $r{'post'}, query => '') : (query => $r{'query'})));
        $self->{'log'} .= $err;
        my ($head) = split(/\r?\n\r?\n/, $out, 2);
        while (defined($head) and $head =~ /^Set-Cookie:\s*PWE-T51=([^;\r\n]*)/mgi) {
            $self->{'cookie'} = "PWE-T51=$1" if (length($1));
        }
        my $x = main::parse_response($out);
        $self->{'csrf'} = $1 if ($x->{'body'} =~ /name="csrf_token" value="([0-9a-f]{32})"/);
        return {%{$x}, 'raw' => $out, 'log' => $err};
    }

    sub get { my ($self, $query, %r) = @_; return $self->request('query' => $query, %r); }

    sub post {
        my ($self, %p) = @_;
        my $env = delete($p{'-env'});
        $p{'csrf_token'} = $self->{'csrf'} unless (exists($p{'csrf_token'}));
        delete($p{'csrf_token'}) unless (defined($p{'csrf_token'}));
        return $self->request('post' => join('&', map { main::enc($_) . '=' . main::enc($p{$_}) } sort keys %p), 'env' => $env);
    }

    # presmerovani po POST: vraci odpoved cile
    sub follow {
        my ($self, $x) = @_;
        my $to = ($x->{'headers'}->{'location'} || '');
        $to =~ s/\A[^?]*\?//;
        return $self->get($to);
    }
}

{
    my $email = addr('olga');
    my $b     = T51::Browser->new();

    my $x = $b->get('page=account');
    is($x->{'status'}, 200, "[$MODE] CGI: prihlasovaci formular -> 200") or diag($x->{'raw'} . $x->{'log'});
    like($b->{'cookie'} || '', qr/\APWE-T51=C0[0-9A-F]{32}\z/, "[$MODE] CGI: odpoved nastavila cookie session");
    like($b->{'csrf'}, qr/\A[0-9a-f]{32}\z/, "[$MODE] CGI: formular nese token");
    like($x->{'headers'}->{'content-security-policy'} || '', qr/default-src 'self'/, "[$MODE] CGI: stranka jde s hlavickou Content-Security-Policy");
    unlike($x->{'headers'}->{'content-security-policy'} || '', qr/unsafe-inline/, "[$MODE] CGI: politika nepovoluje vlozeny skript ani styl");
    unlike($x->{'log'}, qr/\[E\]/, "[$MODE] CGI: bez chyby v logu") or diag($x->{'log'});

    # metoda a token
    $x = $b->get('page=account&func=login&email=' . enc($email) . '&password=' . enc($PW));
    is($x->{'status'}, 405, "[$MODE] CGI: prihlaseni metodou GET -> 405");
    like($x->{'headers'}->{'allow'} || '', qr/POST/, "[$MODE] CGI: hlavicka Allow");
    $x = $b->get('page=account&func=logout');
    is($x->{'status'}, 405, "[$MODE] CGI: odhlaseni metodou GET -> 405");
    $x = $b->post('page' => 'account', 'func' => 'login', 'email' => $email, 'password' => $PW, 'csrf_token' => undef);
    is($x->{'status'}, 403, "[$MODE] CGI: POST bez tokenu -> 403");
    $x = $b->post('page' => 'account', 'func' => 'login', 'email' => $email, 'password' => $PW, 'csrf_token' => '0' x 32);
    is($x->{'status'}, 403, "[$MODE] CGI: POST s cizim tokenem -> 403");

    # registrace -> e-mail -> potvrzeni -> prihlaseni
    $x = $b->get('page=account&form=register');
    is($x->{'status'}, 200, "[$MODE] CGI: formular registrace");
    my $sent = mailcount();
    $x = $b->post('page' => 'account', 'func' => 'register', 'email' => $email, 'password' => $PW, 'password2' => $PW, 'name' => "Olga \xc5\xa0\xc3\xa1rka");
    is($x->{'status'}, 303, "[$MODE] CGI: registrace -> 303") or diag($x->{'raw'} . $x->{'log'});
    is($x->{'headers'}->{'location'}, 'pwe.fcgi?page=account&func=default', "[$MODE] CGI: presmerovani na stranku uctu");
    unlike($x->{'log'}, qr/\[E\]/, "[$MODE] CGI: registrace bez chyby v logu") or diag($x->{'log'});
    $x = $b->follow($x);
    like($x->{'body'}, qr/Na zadanou adresu jsme poslali e-mail s odkazem\./, "[$MODE] CGI: zprava po registraci prezila presmerovani");
    is(mailcount(), $sent + 1, "[$MODE] CGI: e-mail je ve fronte");
    is(account($email)->{'name'}, "Olga \xc5\xa0\xc3\xa1rka", "[$MODE] CGI: jmeno s diakritikou ulozeno v UTF-8");

    my $mail = lastmail($email);
    like($mail->{'link'}, qr{\Ahttps://accounts\.example/pwe\.fcgi\?page=account&func=default&form=confirm&token=[0-9a-f]{64}\z}, "[$MODE] CGI: odkaz v e-mailu");
    (my $query = $mail->{'link'}) =~ s/\A[^?]*\?//;

    $x = $b->post('page' => 'account', 'func' => 'login', 'email' => $email, 'password' => $PW);
    is($x->{'status'}, 200, "[$MODE] CGI: prihlaseni pred potvrzenim -> formular znovu");
    like($x->{'body'}, qr/E-mail \xc3\xba\xc4\x8dtu je\xc5\xa1t\xc4\x9b nen\xc3\xad potvrzen/, "[$MODE] CGI: zprava o nepotvrzenem e-mailu");

    # odkaz otevre jiny prohlizec (postovni klient), bez cookie
    my $m = T51::Browser->new();
    $x = $m->get($query);
    is($x->{'status'}, 200, "[$MODE] CGI: odkaz z e-mailu -> potvrzovaci formular");
    like($x->{'body'}, qr/name="func" value="confirm"/, "[$MODE] CGI: formular potvrzeni");
    ok(!filled(account($email)->{'email_verified'}), "[$MODE] CGI: GET odkazu e-mail nepotvrdil");
    like($x->{'body'}, qr/<input type="password"[^>]*name="password"/, "[$MODE] CGI: formular se pta na heslo z registrace");
    $x = $m->post('page' => 'account', 'func' => 'confirm', 'token' => $mail->{'token'}, 'password' => 'Spatne-heslo-51');
    is($x->{'status'}, 200, "[$MODE] CGI: potvrzeni se spatnym heslem -> formular znovu");
    like($x->{'body'}, qr/Heslo nesouhlas\xc3\xad s heslem z registrace\./, "[$MODE] CGI: text spatneho hesla");
    ok(!filled(account($email)->{'email_verified'}), "[$MODE] CGI: spatne heslo e-mail nepotvrdilo");
    my $guest = $m->{'cookie'};
    $x = $m->post('page' => 'account', 'func' => 'confirm', 'token' => $mail->{'token'}, 'password' => $PW);
    is($x->{'status'}, 303, "[$MODE] CGI: potvrzeni -> 303") or diag($x->{'raw'} . $x->{'log'});
    is($x->{'headers'}->{'location'}, 'pwe.fcgi?page=default&func=default', "[$MODE] CGI: potvrzeni vede na uvodni stranku");
    isnt($m->{'cookie'}, $guest, "[$MODE] CGI: potvrzeni ucet prihlasilo pod novou cookie");
    $x = $m->follow($x);
    like($x->{'body'}, qr/E-mail je potvrzen a jste p\xc5\x99ihl\xc3\xa1\xc5\xa1eni\./, "[$MODE] CGI: zprava po potvrzeni");
    ok(filled(account($email)->{'email_verified'}), "[$MODE] CGI: e-mail je potvrzeny");
    $x = $m->get('page=t51&func=whoami');
    like($x->{'body'}, qr/\Auid=[1-9][0-9]* groups=user email=\Q$email\E /, "[$MODE] CGI: prohlizec, ktery e-mail potvrdil, je prihlaseny");
    $m->get('page=account');
    $x = $m->post('page' => 'account', 'func' => 'logout');
    is($x->{'status'}, 303, "[$MODE] CGI: odhlaseni po potvrzeni");

    my $before = $b->{'cookie'};
    $b->get('page=account');
    $x = $b->post('page' => 'account', 'func' => 'login', 'email' => $email, 'password' => $PW);
    is($x->{'status'}, 303, "[$MODE] CGI: prihlaseni -> 303") or diag($x->{'raw'} . $x->{'log'});
    is($x->{'headers'}->{'location'}, 'pwe.fcgi?page=default&func=default', "[$MODE] CGI: presmerovani na uvodni stranku");
    isnt($b->{'cookie'}, $before, "[$MODE] CGI: prihlaseni vydalo novou cookie");
    like($x->{'headers'}->{'set-cookie'} || '', qr/HttpOnly/i, "[$MODE] CGI: cookie je HttpOnly");
    $x = $b->follow($x);
    is($x->{'status'}, 200, "[$MODE] CGI: uvodni stranka po prihlaseni");
    like($x->{'body'}, qr/Jste p\xc5\x99ihl\xc3\xa1\xc5\xa1eni\./, "[$MODE] CGI: zprava o prihlaseni");

    my $uid = account($email)->{'uid'};
    $x = $b->get('page=t51&func=whoami');
    is($x->{'body'}, "uid=$uid groups=user email=$email uagroups=user", "[$MODE] CGI: bezna stranka vidi uid, skupiny a ucet") or diag($x->{'log'});
    $x = $b->get('page=t51&func=member');
    is($x->{'body'}, 'member ok', "[$MODE] CGI: akce pro skupinu user je prihlasenemu dostupna");
    $x = $b->get('page=t51&func=admin');
    is($x->{'status'}, 403, "[$MODE] CGI: akce pro skupinu admin -> 403");

    # stara cookie po prihlaseni nic neznamena
    my $o = T51::Browser->new('cookie' => $before);
    $x = $o->get('page=t51&func=whoami');
    like($x->{'body'}, qr/\Auid=- groups=guest email=- /, "[$MODE] CGI: cookie z doby pred prihlasenim prihlasena neni");
    $x = $o->get('page=t51&func=member');
    is($x->{'status'}, 401, "[$MODE] CGI: host na akci pro skupinu user -> 401");

    # druhy prohlizec, zmena hesla v prvnim
    my $b2 = T51::Browser->new();
    $b2->get('page=account');
    $x = $b2->post('page' => 'account', 'func' => 'login', 'email' => $email, 'password' => $PW);
    is($x->{'status'}, 303, "[$MODE] CGI: prihlaseni v druhem prohlizeci");
    is(scalar(sessions($uid)), 2, "[$MODE] CGI: dve session uctu");

    $x = $b->get('page=account&form=password');
    like($x->{'body'}, qr/name="func" value="password"/, "[$MODE] CGI: formular zmeny hesla");
    $x = $b->post('page' => 'account', 'func' => 'password', 'password_old' => $PW, 'password' => $PW2, 'password2' => $PW2);
    is($x->{'status'}, 303, "[$MODE] CGI: zmena hesla -> 303") or diag($x->{'raw'} . $x->{'log'});
    $x = $b->follow($x);
    like($x->{'body'}, qr/Heslo je zm\xc4\x9bn\xc4\x9bno\./, "[$MODE] CGI: zprava po zmene hesla");
    like($x->{'body'}, qr/<strong>\Q$email\E<\/strong>/, "[$MODE] CGI: prvni prohlizec zustal prihlaseny");
    is(scalar(sessions($uid)), 1, "[$MODE] CGI: zbyla jedina session uctu");
    $x = $b2->get('page=t51&func=whoami');
    like($x->{'body'}, qr/\Auid=- groups=guest /, "[$MODE] CGI: druhy prohlizec je odhlaseny");

    # odhlaseni
    my $signed = $b->{'cookie'};
    $x = $b->post('page' => 'account', 'func' => 'logout');
    is($x->{'status'}, 303, "[$MODE] CGI: odhlaseni -> 303");
    isnt($b->{'cookie'}, $signed, "[$MODE] CGI: odhlaseni vydalo novou cookie");
    $x = $b->follow($x);
    like($x->{'body'}, qr/Byli jste odhl\xc3\xa1\xc5\xa1eni\./, "[$MODE] CGI: zprava o odhlaseni");
    like($x->{'body'}, qr/name="func" value="login"/, "[$MODE] CGI: prihlasovaci formular");
    $x = T51::Browser->new('cookie' => $signed)->get('page=t51&func=whoami');
    like($x->{'body'}, qr/\Auid=- groups=guest /, "[$MODE] CGI: cookie odhlasene session uz neplati");
    is(scalar(sessions($uid)), 0, "[$MODE] CGI: ucet nema zadnou session");

    # zapomenute heslo; podvrzena hlavicka Host
    $x = $b->post('page' => 'account', 'func' => 'forgot', 'email' => $email, '-env' => {'HTTP_HOST' => 'evil.example'});
    is($x->{'status'}, 303, "[$MODE] CGI: zadost o odkaz -> 303") or diag($x->{'raw'} . $x->{'log'});
    $mail = lastmail($email);
    like($mail->{'link'}, qr{\Ahttps://accounts\.example/pwe\.fcgi\?page=account&func=default&form=reset&token=[0-9a-f]{64}\z}, "[$MODE] CGI: odkaz na heslo vede na host z konfigurace");
    unlike($mail->{'text'}, qr/evil/, "[$MODE] CGI: podvrzeny Host v e-mailu neni");
    ($query = $mail->{'link'}) =~ s/\A[^?]*\?//;
    $x = $b->get($query);
    like($x->{'body'}, qr/name="func" value="reset"/, "[$MODE] CGI: formular noveho hesla");
    is($x->{'headers'}->{'referrer-policy'}, 'no-referrer', "[$MODE] CGI: stranka s odkazem z e-mailu jde s Referrer-Policy: no-referrer");
    $x = $b->post('page' => 'account', 'func' => 'reset', 'token' => $mail->{'token'}, 'password' => $PW, 'password2' => 'Preklep-v-hesle-51');
    is($x->{'status'}, 400, "[$MODE] CGI: neshoda hesel -> 400");
    like($x->{'body'}, qr/Hesla se neshoduj\xc3\xad\./, "[$MODE] CGI: text neshody hesel");
    $x = $b->post('page' => 'account', 'func' => 'reset', 'token' => $mail->{'token'}, 'password' => $PW, 'password2' => $PW);
    is($x->{'status'}, 303, "[$MODE] CGI: nove heslo -> 303") or diag($x->{'raw'} . $x->{'log'});
    $x = $b->follow($x);
    like($x->{'body'}, qr/Nov\xc3\xa9 heslo je nastaveno\./, "[$MODE] CGI: zprava po nastaveni hesla");
    $x = $b->get($query);
    like($x->{'body'}, qr/Odkaz na nastaven\xc3\xad hesla nen\xc3\xad platn\xc3\xbd/, "[$MODE] CGI: pouzity odkaz uz neplati");

    # limit neuspesnych prihlaseni pres cely engine
    my $l = T51::Browser->new();
    $l->get('page=account');
    my @status = map { $l->post('page' => 'account', 'func' => 'login', 'email' => $email, 'password' => "Spatne-heslo-$_")->{'status'} } (1 .. 5);
    is_deeply(\@status, [(200) x 5], "[$MODE] CGI: pet spatnych hesel -> formular znovu");
    $x = $l->post('page' => 'account', 'func' => 'login', 'email' => $email, 'password' => $PW);
    is($x->{'status'}, 429, "[$MODE] CGI: sesty pokus -> 429 i se spravnym heslem");
    like($x->{'headers'}->{'retry-after'} || '', qr/\A[1-9][0-9]{0,2}\z/, "[$MODE] CGI: hlavicka Retry-After");
    like($x->{'body'}, qr/P\xc5\x99\xc3\xadli\xc5\xa1 mnoho pokus\xc5\xaf\./, "[$MODE] CGI: zprava o limitu");
    $x = $l->get('page=t51&func=whoami');
    like($x->{'body'}, qr/\Auid=- /, "[$MODE] CGI: zamceny klient neni prihlasen");
    $b->get('page=account');
    $x = $b->post('page' => 'account', 'func' => 'login', 'email' => $email, 'password' => $PW);
    is($x->{'status'}, 303, "[$MODE] CGI: z jine adresy se majitel prihlasi");

    # ucet se skupinou admin
    my $boss = addr('petr');
    call(client(), sub { $ACC->create(email => $boss, password => $PW, groups => ['admin']) });
    my $a = T51::Browser->new();
    $a->get('page=account');
    $a->post('page' => 'account', 'func' => 'login', 'email' => $boss, 'password' => $PW);
    $x = $a->get('page=t51&func=admin');
    is($x->{'body'}, 'admin ok', "[$MODE] CGI: ucet se skupinou admin smi na akci pro admin") or diag($x->{'raw'} . $x->{'log'});

    # registrace vypnuta konfiguraci
    my %off = ('env' => {'PWE_CONF_accounts_registration' => 0});
    my $n = T51::Browser->new(%off);
    $x = $n->get('page=account');
    unlike($x->{'body'}, qr/form=register/, "[$MODE] CGI: s vypnutou registraci odkaz na registraci neni");
    $x = $n->get('page=account&form=register');
    is($x->{'status'}, 404, "[$MODE] CGI: formular registrace -> 404");
    $x = $n->post('page' => 'account', 'func' => 'register', 'email' => addr('quido'), 'password' => $PW, 'password2' => $PW);
    is($x->{'status'}, 404, "[$MODE] CGI: akce register -> 404");
    ok(!account(addr('quido')), "[$MODE] CGI: ucet nevznikl");

    # anglicky pres cely engine
    my $en = T51::Browser->new();
    $en->get('page=default&func=setlanguage&lang=EN');
    $x = $en->get('page=account');
    like($x->{'body'}, qr/<title>Sign in \| Web T51<\/title>/, "[$MODE] CGI: anglicka stranka");
    $x = $en->post('page' => 'account', 'func' => 'forgot', 'email' => addr('nikdo4'));
    $x = $en->follow($x);
    like($x->{'body'}, qr/If an account exists for the address/, "[$MODE] CGI: anglicka zprava");

    # logy vsech requestu: zadna chyba, zadne heslo, zadny token
    my $log = join('', map { $_->{'log'} } ($b, $b2, $m, $o, $l, $a, $n, $en));
    unlike($log, qr/\[E\]/, "[$MODE] CGI: zadna chyba v logu") or diag(join("\n", grep { /\[E\]/ } split(/\n/, $log)));
    unlike($log, qr/\Q$PW\E|\Q$PW2\E|Spatne-heslo/, "[$MODE] CGI: zadne heslo v logu");
    is(scalar(grep { index($log, $_) >= 0 } sent_tokens()), 0, "[$MODE] CGI: zadny token z e-mailu v logu");
    like($log, qr/Accounts: prihlasen ucet uid:$uid/, "[$MODE] CGI: prihlaseni je v logu s uid");
}

# =====================================================================================================
# D2. web prepise sablonu a texty stejnojmennym souborem; ostatni se dal berou z enginu
# =====================================================================================================
{
    my $email = addr('vlastni');
    call(client(), sub { $ACC->create(email => $email, password => $PW) });

    my @own = ("${WEB}Pages/account/login.html", "${WEB}Pages/account/rb_EN.tmpl", "${WEB}Services/Accounts/rb.tmpl");
    put($own[0], <<'HTML');
[% PROCESS templates/resource_bundle.tmpl %]
<h1 class="h3 mb-4">Vlastni prihlaseni webu</h1>
<form action="[% script_name | html %]" method="POST">
  [% INCLUDE templates/csrf.html %]
  <input type="hidden" name="page" value="account" />
  <input type="hidden" name="func" value="login" />
  [% INCLUDE templates/form_field.html field={ name='email' type='email' label=rb.account.email required=1 } %]
  [% INCLUDE templates/form_field.html field={ name='password' type='password' label=rb.account.password required=1 } %]
  <button type="submit" class="btn btn-primary">[% rb.account.login_submit | html %]</button>
</form>
HTML
    my $en = slurp("$PDIR/rb_EN.tmpl");
    ($en =~ s/(\[% SET rb\.account\.title_forgot = ")[^"]*(" %\])/${1}Lost password (web)${2}/) or BAIL_OUT('rb_EN.tmpl: chybi text title_forgot');
    put($own[1], $en);
    my $mailrb = slurp("$SDIR/rb.tmpl");
    ($mailrb =~ s/(\[% SET rb\.accounts\.mail_reset_subject = ")[^"]*(" %\])/${1}Heslo z webu %{web}${2}/) or BAIL_OUT('rb.tmpl sluzby: chybi text mail_reset_subject');
    ($mailrb =~ s/(\[% SET rb\.accounts\.mail_hello = ")[^"]*(" %\])/${1}Dobr\xc3\xbd den %{name},${2}/) or BAIL_OUT('rb.tmpl sluzby: chybi text mail_hello');
    put($own[2], $mailrb);

    my $w = T51::Browser->new();
    my $x = $w->get('page=account');
    is($x->{'status'}, 200, "[$MODE] vlastni soubory: stranka z enginu se nacte i s adresarem Pages/account ve webu") or diag($x->{'raw'} . $x->{'log'});
    like($x->{'body'}, qr/<h1 class="h3 mb-4">Vlastni prihlaseni webu<\/h1>/, "[$MODE] vlastni soubory: sablona login.html je z webu");
    like($x->{'body'}, qr/<button type="submit" class="btn btn-primary">P\xc5\x99ihl\xc3\xa1sit<\/button>/, "[$MODE] vlastni soubory: texty, ktere web neprepsal, jsou z enginu");
    unlike($x->{'body'}, qr/form=forgot/, "[$MODE] vlastni soubory: sablona z enginu se pro prihlaseni nepouzila");
    $x = $w->post('page' => 'account', 'func' => 'login', 'email' => $email, 'password' => $PW);
    is($x->{'status'}, 303, "[$MODE] vlastni soubory: formular webu prihlasi") or diag($x->{'raw'} . $x->{'log'});
    $x = $w->get('page=account');
    like($x->{'body'}, qr/Jste p\xc5\x99ihl\xc3\xa1\xc5\xa1eni jako <strong>\Q$email\E<\/strong>/, "[$MODE] vlastni soubory: ostatni sablony jsou z enginu");
    $x = $w->post('page' => 'account', 'func' => 'logout');

    $x = $w->get('page=account&form=forgot');
    like($x->{'body'}, qr/<title>Zapomenut\xc3\xa9 heslo \| Web T51<\/title>/, "[$MODE] vlastni soubory: ceske texty zustavaji z enginu");
    $x = $w->post('page' => 'account', 'func' => 'forgot', 'email' => $email);
    is($x->{'status'}, 303, "[$MODE] vlastni soubory: zadost o odkaz") or diag($x->{'raw'} . $x->{'log'});
    is(lastmail($email)->{'subject'}, "Heslo z webu Web T51", "[$MODE] vlastni soubory: text e-mailu je z webu");
    like(lastmail($email)->{'body'}, qr/\ADobr\xc3\xbd den \Q$email\E,\n\n.*Odkaz plat\xc3\xad 60 minut/s, "[$MODE] vlastni soubory: ostatni texty e-mailu take (soubor webu nahrazuje cely soubor enginu); ucet bez jmena oslovi adresou");

    # jmeno z registrace zadal navstevnik, ktery adresu nepotvrdil: e-mail s potvrzenim ho majiteli adresy neposila
    my $bait  = 'Vyhra na http://zly.example';
    my $fresh = addr('navnada');
    my $r     = T51::Browser->new();
    $r->get('page=account&form=register');
    $x = $r->post('page' => 'account', 'func' => 'register', 'email' => $fresh, 'password' => $PW, 'password2' => $PW, 'name' => $bait);
    is($x->{'status'}, 303, "[$MODE] jmeno v e-mailu: registrace se jmenem, ktere nese cizi adresu") or diag($x->{'raw'} . $x->{'log'});
    is(account($fresh)->{'name'}, $bait, "[$MODE] jmeno v e-mailu: jmeno je ulozene u uctu");
    my $first = lastmail($fresh);
    like($first->{'body'}, qr/\ADobr\xc3\xbd den \Q$fresh\E,\n\n/, "[$MODE] jmeno v e-mailu: potvrzeni registrace oslovuje adresou");
    unlike($first->{'subject'} . $first->{'body'}, qr/zly\.example|Vyhra/, "[$MODE] jmeno v e-mailu: text zadany pri registraci v e-mailu neni");
    $r->get('page=account&form=register');
    $x = $r->post('page' => 'account', 'func' => 'register', 'email' => $fresh, 'password' => $PW2, 'password2' => $PW2, 'name' => $bait);
    is($x->{'status'}, 303, "[$MODE] jmeno v e-mailu: opakovana registrace teze adresy") or diag($x->{'raw'} . $x->{'log'});
    my $second = lastmail($fresh);
    isnt($second->{'mid'}, $first->{'mid'}, "[$MODE] jmeno v e-mailu: opakovana registrace poslala novy e-mail");
    unlike($second->{'subject'} . $second->{'body'}, qr/zly\.example|Vyhra/, "[$MODE] jmeno v e-mailu: ani e-mail z opakovane registrace text nenese");

    my $named = addr('jmenovany');
    call(client(), sub { $ACC->create(email => $named, password => $PW, name => 'Karel') });
    $r->get('page=account&form=forgot');
    $x = $r->post('page' => 'account', 'func' => 'forgot', 'email' => $named);
    is($x->{'status'}, 303, "[$MODE] jmeno v e-mailu: zadost o odkaz pro ucet se jmenem") or diag($x->{'raw'} . $x->{'log'});
    like(lastmail($named)->{'body'}, qr/\ADobr\xc3\xbd den Karel,\n\n/, "[$MODE] jmeno v e-mailu: e-mail potvrzenemu uctu oslovuje jmenem uctu");
    unlike($r->{'log'}, qr/\[E\]/, "[$MODE] jmeno v e-mailu: zadna chyba v logu");

    my $e = T51::Browser->new();
    $e->get('page=default&func=setlanguage&lang=EN');
    $x = $e->get('page=account&form=forgot');
    like($x->{'body'}, qr/<title>Lost password \(web\) \| Web T51<\/title>/, "[$MODE] vlastni soubory: anglicke texty jsou z rb_EN.tmpl webu");
    like($x->{'body'}, qr/<h1 class="h3 mb-4">Lost password \(web\)<\/h1>/, "[$MODE] vlastni soubory: ... i v sablone z enginu");

    unlike($w->{'log'} . $e->{'log'}, qr/\[E\]/, "[$MODE] vlastni soubory: zadna chyba v logu") or diag(join("\n", grep { /\[E\]/ } split(/\n/, $w->{'log'} . $e->{'log'})));
    unlink(@own);
    rmdir("${WEB}Services/Accounts");
    rmdir("${WEB}Pages/account");
}

# =====================================================================================================
# E. soubeh: jeden odkaz pouzity vice procesy najednou
# =====================================================================================================
{
    my $run = sub {
        my (@query) = @_;
        my @pid;
        foreach my $n (0 .. $#query) {
            my $pid = fork();
            die "fork: $!" unless (defined($pid));
            if ($pid == 0) {
                my ($out, $err) = run_cgi($WEB, core => $ROOT, loglevel => 1, query => $query[$n], env => {'REMOTE_ADDR' => "10.250.0.$n"});
                put("${WEB}ramdisk/race-$n.out", parse_response($out)->{'body'} . "\n" . $err);
                POSIX::_exit(0);
            }
            push(@pid, $pid);
        }
        waitpid($_, 0) foreach (@pid);
        return map { slurp("${WEB}ramdisk/race-$_.out") } (0 .. $#query);
    };

    my $email = addr('race');
    call(client(), sub { $ACC->register(email => $email, password => $PW) });
    my $token = lastmail($email)->{'token'};
    my @out   = $run->(("page=t51&func=confirm&token=$token&password=" . enc($PW)) x 8);
    is(scalar(grep { /\Aok\n/ } @out), 1, "[$MODE] soubeh: z osmi soucasnych potvrzeni uspeje prave jedno") or diag(join('|', @out));
    is(scalar(grep { /\Aerror=token\n/ } @out), 7, "[$MODE] soubeh: ostatni dostanou neplatny odkaz");
    is(scalar(grep { /\[E\]/ } @out), 0, "[$MODE] soubeh: bez chyby v logu") or diag(join('|', @out));
    ok(filled(account($email)->{'email_verified'}), "[$MODE] soubeh: e-mail je potvrzeny");

    call(client(), sub { $ACC->requestReset($email) });
    $token = lastmail($email)->{'token'};
    @out   = $run->(map { "page=t51&func=reset&token=$token&password=Soubezne-heslo-$_" } (0 .. 7));
    my @won = grep { $out[$_] =~ /\Aok\n/ } (0 .. 7);
    is(scalar(@won), 1, "[$MODE] soubeh: z osmi soucasnych nastaveni hesla uspeje prave jedno") or diag(join('|', @out));
    is(scalar(grep { /\[E\]/ } @out), 0, "[$MODE] soubeh: bez chyby v logu") or diag(join('|', @out));
    my ($acc) = login(client(), $email, "Soubezne-heslo-$won[0]");
    ok($acc, "[$MODE] soubeh: plati heslo toho, kdo uspel");
    my @lost = grep { $_ != $won[0] } (0 .. 7);
    my (undef, $why) = login(client(), $email, "Soubezne-heslo-$lost[0]");
    is($why, 'invalid', "[$MODE] soubeh: heslo jineho procesu neplati");

    # osm soucasnych registraci teze adresy: jeden ucet, jeden platny odkaz s heslem z teze registrace
    my $many = addr('manyreg');
    @out = $run->(map { 'page=t51&func=register&email=' . enc($many) . "&password=Soubezna-registrace-$_" } (0 .. 7));
    is(scalar(grep { /\Aok verify=1\n/ } @out), 8, "[$MODE] soubeh: osm soucasnych registraci teze adresy dostane stejnou odpoved") or diag(join('|', @out));
    is(scalar(grep { $_->{'email'} eq $many } rows('account')), 1, "[$MODE] soubeh: vznikl jediny ucet");
    my $row     = account($many);
    my @sent    = mails($many);
    my ($valid) = grep { sha256_hex($_->{'token'}) eq $row->{'token_hash'} } @sent;
    cmp_ok(scalar(@sent), '>=', 1, "[$MODE] soubeh: na adresu odesel e-mail s odkazem");
    cmp_ok(scalar(@sent), '<=', 4, "[$MODE] soubeh: e-mailu je nejvys registrace + limit na adresu");
    ok($valid, "[$MODE] soubeh: platny odkaz uctu je jeden z rozeslanych") or diag(scalar(@sent) . ' e-mailu');
    my @match;
    foreach my $n (0 .. 7) {
        push(@match, $n) if ($E->{'USER'}->verifyPassword("Soubezna-registrace-$n", $row->{'password_hash'}));
    }
    is(scalar(@match), 1, "[$MODE] soubeh: ucet ma heslo prave jedne z registraci");
    SKIP: {
        skip('bez platneho odkazu', 2) unless ($valid and @match == 1);
        is_deeply(call(client(), sub { $ACC->confirm($valid->{'token'}, "Soubezna-registrace-$match[0]") }), {'ok' => 1, 'email' => $many}, "[$MODE] soubeh: platny odkaz potvrdi heslo, ktere je v uctu ulozene");
        my ($in) = login(client(), $many, "Soubezna-registrace-$match[0]");
        ok($in, "[$MODE] soubeh: ... a tim heslem se da prihlasit");
    }
}

done_testing();
