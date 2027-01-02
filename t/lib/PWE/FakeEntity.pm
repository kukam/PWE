package PWE::FakeEntity;

=head1 NAME

PWE::FakeEntity - maketa zakladni tridy entit pro testy uctu bez databaze

=head1 POPIS

    Maketa Entities::Entity: tabulky account, account_identity, session a mailqueue v souborech webu
    (teststore/). Test ji ulozi do webu jako Entities/Entity.pm, takze ma v @INC prednost pred zakladni
    tridou enginu; entity enginu nad ni bezi beze zmeny. Zapis je okamzity (commit nic nedela), zamek
    souboru dela z kazde operace celek.

        put("$WEB/Entities/Entity.pm", PWE::FakeEntity::source());

=cut

use strict;
use warnings;

my $SOURCE = <<'FAKE';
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
        'cols' => [qw(sid useragent ipaddres admin messenger lang expire uid login_flow updated created)],
    },
    'account_identity' => {
        'pk' => 'id', 'auto' => 1, 'unique' => [], 'pairs' => [[qw(provider subject)], [qw(uid provider)]], 'def' => {}, 'size' => {'provider' => 32, 'subject' => 255},
        'cols' => [qw(id uid provider subject last_login updated created)],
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
    open(my $lock, '>>', "$DIR$table.lock") or die "FakeEntity: $DIR$table.lock: $!\n";
    flock($lock, ($write ? LOCK_EX : LOCK_SH)) or die "FakeEntity: flock: $!\n";
    my $file = "$DIR$table.sto";
    my $data = ((-s $file) ? Storable::retrieve($file) : {'seq' => 0, 'rows' => []});
    my $ret  = $code->($data);
    if ($write) {
        Storable::nstore($data, "$file.$$") or die "FakeEntity: $file: $!\n";
        rename("$file.$$", $file) or die "FakeEntity: $file: $!\n";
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
        $part =~ /\A\s*`?([a-z_]+)`?\s*(=|<>|!=|<)\s*\?\s*\z/ or die "FakeEntity: neznama podminka '$part'\n";
        die "FakeEntity: chybi hodnota podminky '$part'\n" unless (@bind);
        push(@test, [$1, $2, shift(@bind)]);
    }
    die "FakeEntity: podminka '$where' ma hodnoty navic\n" if (@bind);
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

    my $T = $TABLE{$table} or die "FakeEntity: tabulka '$table' v makete neni\n";
    $DIR = $conf->getHome();
    $DIR =~ s{/*\z}{/teststore/};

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

# "<sloupec> FROM <tabulka> WHERE <podminka>"; vraci objekt s fetchrow_hashref a finish
sub select {
    my ($self, $sql, $bind) = @_;
    $sql =~ /\A([a-z_]+)\s+FROM\s+\Q$self->{'table'}\E\s+WHERE\s+(.+)\z/s or die "FakeEntity: maketa nezna SELECT '$sql'\n";
    my ($col, $test) = ($1, _where($2, $bind));
    my $rows = _with($self->{'table'}, 0, sub { return [map { {$col => $_->{$col}} } grep { $test->($_) } @{$_[0]->{'rows'}}]; });
    return bless($rows, 'Entities::Entity::Rows');
}

sub Entities::Entity::Rows::fetchrow_hashref { return shift(@{$_[0]}); }
sub Entities::Entity::Rows::finish           { return; }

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

        # jedinecne dvojice sloupcu
        foreach my $pair (@{$T->{'pairs'} || []}) {
            my $new = join("\x1f", map { $self->{'value'}->{$_} } @{$pair});
            next unless (grep { join("\x1f", @{$_}{@{$pair}}) eq $new and !($mine and $_ == $mine) } @{$data->{'rows'}});
            push(@{$self->{'errors'}}, "Insert invalid unique data : table:$self->{'table'}, column_name:@{$pair}");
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
        die "FakeEntity: radek tabulky $self->{'table'} bez primarniho klice\n" unless (defined($row{$pk}));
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
    $sql =~ /\AFROM\s+`?\Q$self->{'table'}\E`?\s+WHERE\s+(.+)\z/s or die "FakeEntity: maketa nezna DELETE '$sql'\n";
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
    $sql =~ /\A`?\Q$self->{'table'}\E`?\s+SET\s+(.+?)\s+WHERE\s+(.+)\z/s or die "FakeEntity: maketa nezna UPDATE '$sql'\n";
    my ($set, $where) = ($1, $2);
    my @bind = @{$bind || []};
    my %new;
    foreach my $part (split(/\s*,\s*/, $set)) {
        $part =~ /\A`?([a-z_]+)`?\s*=\s*(\?|NULL|CURRENT_TIMESTAMP)\z/ or die "FakeEntity: neznamy zapis '$part'\n";
        die "FakeEntity: sloupec '$1' tabulka $self->{'table'} nema\n" unless (exists($self->{'value'}->{$1}));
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

    die "FakeEntity: tabulka $self->{'table'} nema sloupec ani metodu '$name'\n" unless (exists($self->{'value'}->{$name}));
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

=head2 B<[Public] source()>

    Vraci zdrojovy text makety.

=cut

sub source { return $SOURCE; }

1;
