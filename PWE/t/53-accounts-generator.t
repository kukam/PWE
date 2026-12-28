#!/usr/bin/env perl
# Generator webu s ucty (new-webapp.pl --accounts) a kontroly sluzby Accounts v check-webapp.pl:
#   A. volba --accounts bez databaze skonci chybou a nic nevytvori
#   B. web s ucty pro kazdou databazi: seznamy pwe.core_*, sekce accounts (stejne klice a hodnoty jako
#      vychozi hodnoty sluzby), fronta e-mailu v databazi, kroky migrace (jeden prikaz na krok, cisla
#      bez mezer), sluzba UserAccount napojena na Accounts, polozka menu, texty, README
#   C. vygenerovana sluzba UserAccount v procesu testu: ucet a skupiny ze sluzby Accounts
#   D. web bez volby se nemeni (zadna zminka o uctech)
#   E. check-webapp.pl: chyby a varovani k nastaveni sluzby Accounts
#   F. POD skriptu generatoru a kontroly webu je bez chyb
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Path qw(remove_tree make_path);
use lib "$FindBin::Bin/lib";
use lib "$FindBin::Bin/../tools/lib";
use PWE::TestEnv;

PWE::TestEnv::clean_env();
my $ROOT  = PWE::TestEnv::root();
my $TOOLS = "$ROOT/tools";
my $base  = PWE::TestEnv::app() . "ramdisk/webapps53";
remove_tree($base);
make_path($base);

sub run_tool {
    my (@args) = @_;
    my $cmd = join(' ', map { (my $a = $_) =~ s/'/'\\''/g; "'$a'" } ($^X, @args)) . ' 2>&1';
    my $out = `$cmd`;
    return ($? >> 8, $out);
}
sub slurp { my ($f) = @_; open(my $fh, '<', $f) or return ''; local $/; my $s = <$fh>; close($fh); return (defined($s) ? $s : ''); }
sub spit  { my ($f, $s) = @_; open(my $fh, '>', $f) or die "$f: $!"; print $fh $s; close($fh); return; }

# Vychozi hodnoty sekce accounts ze zdrojoveho kodu sluzby (hash %DEFAULT).
sub service_defaults {
    my $code = slurp("$ROOT/Services/Accounts/Accounts.pm");
    my ($body) = ($code =~ /^my %DEFAULT = \(\n(.*?)^\);/ms);
    my %def;
    while (defined($body) and $body =~ /^\s*'(\w+)'\s*=>\s*(?:'([^']*)'|([0-9]+)),/mg) {
        $def{$1} = (defined($2) ? $2 : $3);
    }
    return \%def;
}

# =============================================================================================
# A. bez databaze
# =============================================================================================
{
    my ($rc, $out) = run_tool("$TOOLS/new-webapp.pl", 'nodb.web', '--dir', "$base/nodb.web", '--accounts');
    isnt($rc, 0, 'A: --accounts bez --db skonci chybou');
    like($out, qr/Volba --accounts potrebuje databazi/, 'A: chyba rika, ze ucty potrebuji databazi');
    ok(!-e "$base/nodb.web", 'A: nic se nevytvori');

    ($rc, $out) = run_tool("$TOOLS/new-webapp.pl", 'nodb.web', '--dir', "$base/nodb.web", '--db', 'none', '--accounts');
    isnt($rc, 0, 'A: --accounts s --db none skonci chybou');
    ok(!-e "$base/nodb.web", 'A: ani s --db none se nic nevytvori');
}

# =============================================================================================
# B. web s ucty
# =============================================================================================
my $DEFAULTS = service_defaults();
cmp_ok(scalar(keys %{$DEFAULTS}), '>=', 16, 'B: vychozi hodnoty sluzby Accounts nacteny ze zdrojoveho kodu');

my %STEPS = ('mariadb' => 3, 'mysql' => 3, 'postgres' => 5);    # pocet kroku migrace uctu

foreach my $profile (qw(mariadb mysql postgres)) {
    my $app = "$base/acc-$profile.web";
    my ($rc, $out) = run_tool("$TOOLS/new-webapp.pl", "acc-$profile.web", '--dir', $app, '--db', $profile, '--accounts', '--lang', 'CZE,EN,DE');
    is($rc, 0, "B[$profile]: new-webapp.pl --db $profile --accounts") or diag($out);
    like($out, qr/Ucty \(--accounts\): stranka \?page=account; pred provozem nastav http\.base_url/, "B[$profile]: shrnuti pripomina nastaveni pred provozem");

    my $conf = do "$app/conf/web.conf";
    is(ref($conf), 'HASH', "B[$profile]: conf/web.conf jde nacist") or diag($@ || $!);
    is_deeply($conf->{'pwe'}->{'core_pages'},    [qw(css errorPage systemPage account)],       "B[$profile]: pwe.core_pages s account");
    is_deeply($conf->{'pwe'}->{'core_services'}, [qw(DBTable Session Throttle Email Accounts)], "B[$profile]: pwe.core_services s Email a Accounts");
    is_deeply($conf->{'pwe'}->{'core_entities'}, [qw(Session MailQueue Account)],              "B[$profile]: pwe.core_entities s MailQueue a Account");
    is_deeply($conf->{'accounts'}, $DEFAULTS, "B[$profile]: sekce accounts = vychozi hodnoty sluzby Accounts");
    is($conf->{'email'}->{'storage'}, 'db', "B[$profile]: fronta e-mailu v databazi");
    is($conf->{'accounts'}->{'registration'}, 0, "B[$profile]: registrace navstevniku je vypnuta");
    is($conf->{'accounts'}->{'verify_email'}, 1, "B[$profile]: potvrzeni e-mailu je zapnute");

    # kroky migrace vsech tri ovladacu (web ma soubory pro vsechny)
    foreach my $drv (qw(mariadb mysql postgres)) {
        my $steps = do "$app/conf/$drv.dbversion";
        is(ref($steps), 'HASH', "B[$profile]: conf/$drv.dbversion jde nacist") or diag($@ || $!);
        my @keys     = sort { $a <=> $b } keys %{$steps};
        my $throttle = (($drv eq 'postgres') ? 2 : 1);
        is_deeply(\@keys, [1 .. (1 + $throttle + $STEPS{$drv})], "B[$profile]: $drv - kroky 1 az " . (1 + $throttle + $STEPS{$drv}) . " bez mezer");
        my $first = 2 + $throttle;
        like($steps->{$first},     qr/\A\s*CREATE TABLE `?mailqueue`? \(/, "B[$profile]: $drv - krok $first zaklada mailqueue");
        like($steps->{$first + 1}, qr/\A\s*CREATE TABLE `?account`? \(/,   "B[$profile]: $drv - krok " . ($first + 1) . " zaklada account");
        like($steps->{$first + 1}, qr/UNIQUE(?: KEY `email`)? \(`?email`?\)/, "B[$profile]: $drv - e-mail uctu je jedinecny");
        my $all = join("\n", map { $steps->{$_} } @keys);
        like($all, qr/ALTER TABLE `?session`? ADD COLUMN `?uid`? /, "B[$profile]: $drv - sloupec session.uid");
        like($all, qr/token_hash/, "B[$profile]: $drv - index otisku odkazu");
        unlike($all, qr/password\s+(?:varchar|text)/i, "B[$profile]: $drv - zadny sloupec s heslem v citelne podobe");
        my @multi = grep { (my $s = $steps->{$_}) =~ s/\s+\z//; $s =~ /;.*\S/s } @keys;
        is_deeply(\@multi, [], "B[$profile]: $drv - kazdy krok je jeden prikaz SQL");
    }

    # sluzba UserAccount
    my $ua = slurp("$app/Services/UserAccount/UserAccount.pm");
    like($ua, qr/^my \(\$CONF, \$LOG, \$VALIDATE, \$DBI, \$ENTITIES, \$USER, \$WEB, \$SESSION, \$ACCOUNTS\);$/m, "B[$profile]: UserAccount ma promennou \$ACCOUNTS");
    like($ua, qr/^sub Service_Accounts \{\n    my \(\$self, \$input\) = \@_;\n    \$ACCOUNTS = \$input;\n\}$/m, "B[$profile]: UserAccount injektuje sluzbu Accounts");
    like($ua, qr/my \$account = \$ACCOUNTS->current\(\);/, "B[$profile]: newRequest bere ucet ze sluzby Accounts");
    unlike($ua, qr/TODO prihlaseni/, "B[$profile]: UserAccount nema poznamku o chybejicim prihlaseni");
    like($ua, qr/^    require Services::Accounts::Accounts;$/m, "B[$profile]: blok KOMODO zna sluzbu Accounts");
    unlike($ua, qr/^\s*use Libs::/m, "B[$profile]: UserAccount nenacita tridy enginu pres use");
    unlike($ua, qr/[^\x00-\x7f]/, "B[$profile]: UserAccount je ASCII");
    my ($rc_c, $out_c) = run_tool('-c', "$app/Services/UserAccount/UserAccount.pm");
    is($rc_c, 0, "B[$profile]: perl -c UserAccount.pm") or diag($out_c);
    SKIP: {
        skip('Pod::Checker neni k dispozici', 1) unless (eval { require Pod::Checker; 1 });
        my $checker = Pod::Checker->new('-quiet' => 1);
        open(my $null, '>', \my $sink) or die $!;
        $checker->parse_from_file("$app/Services/UserAccount/UserAccount.pm", $null);
        close($null);
        is($checker->num_errors(), 0, "B[$profile]: POD sluzby UserAccount bez chyb") or diag($sink);
    }

    # vzhled a texty
    my $body = slurp("$app/Sites/Default/layout_body.html");
    like($body, qr{<li class="nav-item"><a class="nav-link\[% IF idp == "account" %\] active\[% END %\]" href="\[% pwe\.url\(page='account'\) \| html %\]">\[% rb\.menu_account %\]</a></li>}, "B[$profile]: polozka menu Ucet");
    like(slurp("$app/Sites/Default/rb.tmpl"),    qr/^\[% SET rb\.menu_account = "\S+" %\]$/m,   "B[$profile]: text polozky menu (vychozi jazyk)");
    like(slurp("$app/Sites/Default/rb_EN.tmpl"), qr/^\[% SET rb\.menu_account = "Account" %\]$/m, "B[$profile]: text polozky menu (EN)");
    like(slurp("$app/Sites/Default/rb_DE.tmpl"), qr/^\[% SET rb\.menu_account = "Account" %\]$/m, "B[$profile]: text polozky menu (dalsi jazyk dostane anglictinu)");

    my $readme = slurp("$app/README.md");
    like($readme, qr/^## \xc3\x9a\xc4\x8dty u\xc5\xbeivatel\xc5\xaf$/m, "B[$profile]: README ma oddil o uctech");
    like($readme, qr/conf\/$profile\.dbversion/, "B[$profile]: README odkazuje na migraci profilu");
    like($readme, qr/`http\.base_url`/, "B[$profile]: README pripomina http.base_url");
    unlike($readme, qr/p\xc5\x99ihl\xc3\xa1\xc5\xa1en\xc3\xad dopl\xc5\x88 do `newRequest`/, "B[$profile]: README nerika, ze prihlaseni chybi");

    # check-webapp.pl: jedine varovani je prazdne pwe.smtp_servers
    my ($rc_k, $out_k) = run_tool("$TOOLS/check-webapp.pl", $app, '--static');
    is($rc_k, 0, "B[$profile]: check-webapp.pl --static bez chyb") or diag($out_k);
    unlike($out_k, qr/^FAIL/m, "B[$profile]: zadny FAIL") or diag($out_k);
    my @warn = ($out_k =~ /^(WARN [^\n]*)$/mg);
    is(scalar(@warn), 1, "B[$profile]: jedno varovani") or diag($out_k);
    like($warn[0] || '', qr/^WARN sluzba Email je zapnuta, ale pwe\.smtp_servers je prazdne/, "B[$profile]: varovani pripomina SMTP");
}

# =============================================================================================
# C. vygenerovana sluzba UserAccount nad maketami sluzeb
# =============================================================================================
{
    package T53::Conf;
    sub new { return bless({'development' => 0}, $_[0]); }
    sub getValue { my ($self, $section, $key, $def) = @_; return (($section eq 'pwe' and $key eq 'development') ? $self->{'development'} : $def); }

    package T53::User;
    sub new { return bless({'calls' => []}, $_[0]); }
    sub deleteGroup { push(@{$_[0]->{'calls'}}, "deleteGroup:$_[1]"); }
    sub addGroup    { push(@{$_[0]->{'calls'}}, "addGroup:$_[1]"); }

    package T53::Session;
    sub new { return bless({'loaded' => 0}, $_[0]); }
    sub newSession { $_[0]->{'loaded'}++; return {'sid' => 'S53'}; }
    sub getSid { return 'S53'; }

    package T53::Accounts;
    sub new { return bless({'account' => undef, 'group' => 'user'}, $_[0]); }
    sub current { return $_[0]->{'account'}; }
    sub conf { return (($_[1] eq 'group') ? $_[0]->{'group'} : undef); }
}
{
    my $file = "$base/acc-mariadb.web/Services/UserAccount/UserAccount.pm";
    my $ok = eval { require $file; 1 };
    ok($ok, 'C: vygenerovana sluzba UserAccount jde nacist') or diag($@);

    my ($conf, $user, $session, $accounts) = (T53::Conf->new(), T53::User->new(), T53::Session->new(), T53::Accounts->new());
    my $ua = Services::UserAccount::UserAccount->new($conf, undef, undef, undef, undef, $user, undef);
    $ua->Service_Session($session);
    $ua->Service_Accounts($accounts);

    $ua->newRequest();
    is($session->{'loaded'}, 1, 'C: newRequest nacte session');
    is_deeply($ua->getAccount(), {}, 'C: neprihlaseny navstevnik - prazdny ucet');
    is_deeply($ua->getGroup(),   {}, 'C: neprihlaseny navstevnik - zadne skupiny');
    is_deeply($user->{'calls'},  [], 'C: bez vyvojoveho rezimu se skupiny $USER nemeni');
    is($ua->getSid(), 'S53', 'C: nezname metody jdou na sluzbu Session');
    $ua->flush();

    $accounts->{'account'} = {'uid' => 7, 'email' => 'a@example.org', 'groups' => ['editor', '', 'admin']};
    $ua->newRequest();
    is($ua->getAccount()->{'uid'}, 7, 'C: prihlaseny ucet ze sluzby Accounts');
    is_deeply($ua->getGroup(), {'user' => 1, 'editor' => 1, 'admin' => 1}, 'C: skupina accounts.group a skupiny uctu (prazdna se vynecha)');
    $ua->flush();
    is_deeply($ua->getAccount(), {}, 'C: flush ucet zapomene');
    is_deeply($ua->getGroup(),   {}, 'C: flush skupiny zapomene');

    $accounts->{'group'} = '';
    $ua->newRequest();
    is_deeply($ua->getGroup(), {'editor' => 1, 'admin' => 1}, 'C: prazdne accounts.group skupinu neprida');
    $ua->flush();

    $accounts->{'account'} = undef;
    $conf->{'development'} = 1;
    $ua->newRequest();
    is_deeply($ua->getGroup(), {'admin' => 1}, 'C: vyvojovy rezim dava skupinu admin');
    is_deeply($user->{'calls'}, ['deleteGroup:guest', 'addGroup:admin'], 'C: vyvojovy rezim meni skupiny $USER');
}

# =============================================================================================
# D. web bez volby
# =============================================================================================
{
    my $app = "$base/plain.web";
    my ($rc, $out) = run_tool("$TOOLS/new-webapp.pl", 'plain.web', '--dir', $app, '--db', 'mariadb');
    is($rc, 0, 'D: new-webapp.pl --db mariadb (bez --accounts)') or diag($out);
    unlike($out, qr/--accounts/, 'D: shrnuti o uctech nemluvi');
    my $conf = do "$app/conf/web.conf";
    ok(!exists($conf->{'accounts'}), 'D: conf/web.conf nema sekci accounts');
    is_deeply($conf->{'pwe'}->{'core_services'}, [qw(DBTable Session Throttle)], 'D: pwe.core_services beze zmeny');
    is_deeply($conf->{'pwe'}->{'core_entities'}, [qw(Session)],                  'D: pwe.core_entities beze zmeny');
    is_deeply($conf->{'pwe'}->{'core_pages'},    [qw(css errorPage systemPage)], 'D: pwe.core_pages beze zmeny');
    foreach my $f ('conf/web.conf', 'conf/mariadb.dbversion', 'conf/postgres.dbversion', 'Services/UserAccount/UserAccount.pm', 'Sites/Default/layout_body.html', 'Sites/Default/rb.tmpl') {
        unlike(slurp("$app/$f"), qr/Accounts|menu_account|CREATE TABLE `?(?:account|mailqueue)`?/, "D: $f bez uctu");
    }
    like(slurp("$app/Services/UserAccount/UserAccount.pm"), qr/TODO prihlaseni/, 'D: UserAccount bez uctu ma poznamku, kam prihlaseni doplnit');
    unlike(slurp("$app/README.md"), qr/^## \xc3\x9a\xc4\x8dty u\xc5\xbeivatel\xc5\xaf$/m, 'D: README bez oddilu o uctech');
}

# =============================================================================================
# E. check-webapp.pl: nastaveni sluzby Accounts
# =============================================================================================
{
    my $app  = "$base/acc-mariadb.web";
    my $orig = slurp("$app/conf/web.conf");
    my $check = sub {
        my ($change) = @_;
        my $text = $orig;
        $change->(\$text);
        spit("$app/conf/web.conf", $text);
        my ($rc, $out) = run_tool("$TOOLS/check-webapp.pl", $app, '--static');
        spit("$app/conf/web.conf", $orig);
        return ($rc, $out);
    };

    my ($rc, $out) = $check->(sub { ${$_[0]} =~ s/"Throttle", "Email", "Accounts"/"Throttle", "Accounts"/ or die; });
    isnt($rc, 0, 'E: Accounts bez sluzby Email je chyba');
    like($out, qr/^FAIL sluzba Accounts injektuje sluzbu Email, ale ta neni ve webu ani v pwe\.core_services/m, 'E: FAIL jmenuje chybejici sluzbu Email') or diag($out);

    ($rc, $out) = $check->(sub { ${$_[0]} =~ s/"DBTable", "Session", "Throttle", "Email", "Accounts"/"DBTable", "Session", "Email", "Accounts"/ or die; });
    like($out, qr/^FAIL sluzba Accounts injektuje sluzbu Throttle, /m, 'E: FAIL jmenuje chybejici sluzbu Throttle') or diag($out);

    ($rc, $out) = $check->(sub { ${$_[0]} =~ s/\["Session", "MailQueue", "Account"\]/["Session", "MailQueue"]/ or die; });
    isnt($rc, 0, 'E: Accounts bez entity Account je chyba');
    like($out, qr/^FAIL sluzba Accounts potrebuje entitu Account, ale ta neni ve webu ani v pwe\.core_entities/m, 'E: FAIL jmenuje chybejici entitu Account') or diag($out);

    ($rc, $out) = $check->(sub { ${$_[0]} =~ s/^(\s*base_url\s*=>\s*)'[^']*'/$1''/m or die; });
    is($rc, 0, 'E: prazdne http.base_url je varovani, ne chyba') or diag($out);
    like($out, qr/^WARN sluzba Accounts je zapnuta, ale http\.base_url je prazdne - e-maily uctu /m, 'E: WARN na prazdne http.base_url') or diag($out);

    ($rc, $out) = $check->(sub { ${$_[0]} =~ s/^(\s*base_url\s*=>\s*)'[^']*'/$1'moje adresa'/m or die; });
    like($out, qr/^WARN sluzba Accounts: http\.base_url 'moje adresa' neni host ani adresa se schematem/m, 'E: WARN na http.base_url, ze ktereho odkaz nejde slozit') or diag($out);

    ($rc, $out) = $check->(sub { ${$_[0]} =~ s/^(\s*base_url\s*=>\s*)'[^']*'/$1'https:\/\/www.example.org'/m or die; });
    unlike($out, qr/^WARN sluzba Accounts/m, 'E: adresa se schematem je v poradku') or diag($out);

    ($rc, $out) = $check->(sub { ${$_[0]} =~ s/"systemPage", "account"/"systemPage"/ or die; });
    like($out, qr/^WARN sluzba Accounts: stranka 'account' \(accounts\.page\), na kterou vedou odkazy v e-mailech, neni ve webu ani v pwe\.core_pages/m, 'E: WARN na chybejici stranku uctu') or diag($out);

    # web se sluzbou Accounts, ale bez kroku migrace uctu
    my $old = "$base/plain.web";
    my $text = slurp("$old/conf/web.conf");
    $text =~ s/\["DBTable", "Session", "Throttle"\]/["DBTable", "Session", "Throttle", "Email", "Accounts"]/ or die;
    $text =~ s/core_entities(\s*)=> \["Session"\]/core_entities$1=> ["Session", "MailQueue", "Account"]/ or die;
    $text =~ s/"systemPage"\]/"systemPage", "account"]/ or die;
    spit("$old/conf/web.conf", $text);
    ($rc, $out) = run_tool("$TOOLS/check-webapp.pl", $old, '--static');
    is($rc, 0, 'E: chybejici kroky migrace jsou varovani, ne chyba') or diag($out);
    like($out, qr/^WARN conf\/mariadb\.dbversion nezaklada tabulku account, ale sluzba Accounts je zapnuta/m, 'E: WARN na migraci bez tabulky account') or diag($out);
    like($out, qr/^WARN conf\/postgres\.dbversion nepridava tabulce session sloupec uid/m, 'E: WARN na migraci bez sloupce session.uid') or diag($out);
    like($out, qr/^WARN conf\/mysql\.dbversion nezaklada tabulku mailqueue, ale email\.storage = db/m, 'E: WARN na migraci bez tabulky mailqueue') or diag($out);
}

# =============================================================================================
# F. POD skriptu generatoru: sablony modulu v nem maji bloky POD, ktere musi byt uplne
# =============================================================================================
SKIP: {
    skip('Pod::Checker neni k dispozici', 2) unless (eval { require Pod::Checker; 1 });
    foreach my $tool (qw(new-webapp.pl check-webapp.pl)) {
        my $checker = Pod::Checker->new('-quiet' => 1);
        open(my $null, '>', \my $sink) or die $!;
        $checker->parse_from_file("$TOOLS/$tool", $null);
        close($null);
        is($checker->num_errors(), 0, "F: POD skriptu $tool bez chyb") or diag($sink);
    }
}

remove_tree($base);
done_testing();
