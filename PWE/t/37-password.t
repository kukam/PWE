#!/usr/bin/env perl
# Hashovani hesel (verze 3.1.0):
#   A. Libs::Password - hash, verify, identify, needs_rehash, dummy; nahradni schema, zname vektory
#   B. Libs::User - hashPassword, verifyPassword (chybejici hash, neznamy format, volba legacy),
#      passwordNeedsRehash, cena z conf pwe.password_cost
#   C. Libs::Validate::is_password - delka ve znacich, strop 72 bajtu, pwe.password_min
#   D. nastroj PWE/tools/passwd.pl
# Pocet volani crypt() se pocita pres CORE::GLOBAL::crypt (musi byt nastaveno pred nactenim Libs::Password).
use strict;
use warnings;

our $CRYPT_CALLS = 0;

BEGIN {
    no warnings 'once';
    *CORE::GLOBAL::crypt = sub { $main::CRYPT_CALLS++; return CORE::crypt($_[0], $_[1]); };
}

use Test::More;
use FindBin;
use lib "$FindBin::Bin/lib";
use PWE::TestEnv;

plan skip_all => 'chybi Template' unless (eval { require Template; 1 });

my $E = PWE::TestEnv->boot(loglevel => 4, logout => 'ramdisk/password.log');
my ($C, $U, $V, $LOG) = @{$E}{qw(CONF USER VALIDATE LOG)};
my $APP     = PWE::TestEnv::app();
my $ROOT    = PWE::TestEnv::root();
my $LOGFILE = "${APP}ramdisk/password.log";

sub slurp { my $f = shift; open(my $fh, '<:raw', $f) or return ''; local $/; my $d = <$fh>; close($fh); return (defined($d) ? $d : ''); }
sub logtail { my $from = shift; return substr(slurp($LOGFILE), $from); }

my $BCRYPT = qr/\A\$2b\$([0-9]{2})\$[.\/A-Za-z0-9]{53}\z/;

# =====================================================================================================
# A. Libs::Password
# =====================================================================================================
ok(Libs::Password->can('hash') && Libs::Password->can('verify'), 'Libs::Password je nactena (Libs::User ji pouziva)');

SKIP: {
    skip 'crypt() tohoto systemu neumi bcrypt (mimo image pwe-*)', 60 unless (Libs::Password::supports('bcrypt'));

    is(Libs::Password::scheme(), 'bcrypt', 'scheme: bcrypt, kdyz ho crypt() umi');

    my $h = Libs::Password::hash('tajneheslo', cost => 4);
    like($h, $BCRYPT, 'hash: tvar $2b$<cena>$<53 znaku>');
    is(length($h), 60, 'hash: 60 znaku');
    like($h, qr/\A\$2b\$04\$/, 'hash: cena z volby cost');
    is($Libs::Password::ERROR, '', 'hash: bez chyby je ERROR prazdny');

    my $h2 = Libs::Password::hash('tajneheslo', cost => 4);
    isnt($h2, $h, 'hash: dva hashe tehoz hesla se lisi (nahodna sul)');
    isnt(substr($h2, 7, 22), substr($h, 7, 22), '... lisi se sul');

    is(Libs::Password::verify('tajneheslo', $h),  1, 'verify: spravne heslo');
    is(Libs::Password::verify('tajneheslo', $h2), 1, 'verify: spravne heslo proti druhemu hashi');
    is(Libs::Password::verify('tajneheslO', $h),  0, 'verify: jine heslo');
    is(Libs::Password::verify('',           $h),  0, 'verify: prazdne heslo');
    is(Libs::Password::verify(undef,        $h),  0, 'verify: nedefinovane heslo');
    is(Libs::Password::verify(['x'],        $h),  0, 'verify: reference neni heslo');
    is(Libs::Password::verify("tajneheslo\n", $h), 0, 'verify: koncovy novy radek je jine heslo');

    like(Libs::Password::hash('x', cost => 5), qr/\A\$2b\$05\$/, 'hash: cena 5');
    like(Libs::Password::hash('x'), qr/\A\$2b\$12\$/, 'hash: vychozi cena 12');

    # --- hesla, ktera hash odmitne ---------------------------------------------------------------
    foreach my $case (['',  'empty', 'prazdne heslo'], [undef, 'empty', 'nedefinovane heslo'], [{}, 'empty', 'reference'],
                      [('a' x 73), 'too_long', '73 bajtu'], [("\xc5\x99" x 37), 'too_long', '37 znaku s diakritikou = 74 bajtu'],
                      ["a\0b", 'nul', 'nulovy bajt']) {
        my ($pw, $error, $label) = @{$case};
        ok(!defined(Libs::Password::hash($pw, cost => 4)), "hash odmita: $label");
        is($Libs::Password::ERROR, $error, "... ERROR = $error");
    }
    like(Libs::Password::hash('a' x 72, cost => 4), $BCRYPT, 'hash: 72 bajtu jeste projde');
    foreach my $cost (3, 32, 'abc', '', -1, '4.5') {
        ok(!defined(Libs::Password::hash('x', cost => $cost)), "hash odmita cenu '$cost'");
        is($Libs::Password::ERROR, 'cost', '... ERROR = cost');
    }
    ok(!defined(Libs::Password::valid_cost(undef)), 'valid_cost: undef');
    is(Libs::Password::valid_cost('04'), 4, 'valid_cost: 04 -> 4');
    is(Libs::Password::valid_cost(31), 31, 'valid_cost: 31');

    # --- retezec znaku a retezec bajtu jsou totez heslo ------------------------------------------
    {
        my $chars = "p\x{159}\x{ed}li\x{161} \x{17e}lu\x{165}ou\x{10d}k\x{fd}";
        my $bytes = $chars;
        utf8::encode($bytes);
        my $hc = Libs::Password::hash($chars, cost => 4);
        like($hc, $BCRYPT, 'hash: retezec znaku (ne bajtu) neskonci chybou "Wide character"');
        is(Libs::Password::verify($bytes, $hc), 1, 'verify: bajty UTF-8 proti hashi ze znaku');
        is(Libs::Password::verify($chars, Libs::Password::hash($bytes, cost => 4)), 1, 'verify: znaky proti hashi z bajtu');
    }

    # --- zname vektory ----------------------------------------------------------------------------
    # PHP password_hash("rasmuslerdorf", PASSWORD_BCRYPT) z dokumentace PHP
    my $php = '$2y$10$.vGA1O9wmRjrwAVXD98HNOgsNpDczlqm3Jq7KnEd1rVAGv3Fykk1a';
    is(Libs::Password::verify('rasmuslerdorf', $php), 1, 'vektor PHP ($2y$): spravne heslo');
    is(Libs::Password::verify('rasmuslerdorF', $php), 0, 'vektor PHP ($2y$): jine heslo');
    # testovaci vektor bcrypt (Openwall crypt_blowfish)
    my $openwall = '$2a$05$CCCCCCCCCCCCCCCCCCCCC.E5YPO9kmyuRGyh0XouQYb4YMJKvyOeW';
    is(Libs::Password::verify('U*U', $openwall),  1, 'vektor $2a$: spravne heslo');
    is(Libs::Password::verify('U*U*', $openwall), 0, 'vektor $2a$: jine heslo');
    # verify nezkracuje sam: heslo nad 72 bajtu overi tak, jak ho overi crypt() (hash z jineho systemu)
    {
        my $h72 = Libs::Password::hash('b' x 72, cost => 4);
        is(Libs::Password::verify(('b' x 72) . 'XYZ', $h72), 1, 'verify: bcrypt bere prvnich 72 bajtu (heslo prevzate z jineho systemu se overi)');
        is(Libs::Password::verify(('b' x 71) . 'c', $h72),   0, 'verify: rozdil v 72. bajtu');
    }

    # --- identify ---------------------------------------------------------------------------------
    is_deeply(Libs::Password::identify($h), {scheme => 'bcrypt', id => '2b', cost => 4}, 'identify: bcrypt $2b$');
    is(Libs::Password::identify($php)->{'id'},        '2y', 'identify: $2y$');
    is(Libs::Password::identify($php)->{'cost'},      10,   'identify: cena');
    is(Libs::Password::identify($openwall)->{'id'},   '2a', 'identify: $2a$');
    foreach my $bad (undef, '', 'tajneheslo', '5f4dcc3b5aa765d61d8327deb882cf99', '$2b$12$short', '$2x$12$' . ('a' x 53), '$2b$99$' . ('a' x 53),
                     '$2b$03$' . ('a' x 53), $h . 'x', "$h\n", '$1$abcdefgh$' . ('a' x 22), ['x'], '*0') {
        my $show = defined($bad) ? (ref($bad) ? 'reference' : $bad) : 'undef';
        $show =~ s/\n/\\n/g;
        ok(!defined(Libs::Password::identify($bad)), "identify: neznamy format '" . substr($show, 0, 24) . "'");
    }
    ok(!defined(Libs::Password::verify('x', '5f4dcc3b5aa765d61d8327deb882cf99')), 'verify: neznamy format vraci undef (rozhodne volajici)');
    ok(!defined(Libs::Password::verify('x', undef)), 'verify: chybejici hash vraci undef');

    # --- needs_rehash -----------------------------------------------------------------------------
    is(Libs::Password::needs_rehash($h, cost => 4),  0, 'needs_rehash: stejne schema i cena');
    is(Libs::Password::needs_rehash($h, cost => 5),  1, 'needs_rehash: vyssi cena v konfiguraci');
    is(Libs::Password::needs_rehash($h),             1, 'needs_rehash: bez volby plati vychozi cena 12');
    is(Libs::Password::needs_rehash($php, cost => 10), 1, 'needs_rehash: $2y$ se prepise na $2b$');
    is(Libs::Password::needs_rehash('5f4dcc3b5aa765d61d8327deb882cf99', cost => 4), 1, 'needs_rehash: neznamy format');
    is(Libs::Password::needs_rehash(undef, cost => 4), 1, 'needs_rehash: chybejici hash');

    # --- dummy ------------------------------------------------------------------------------------
    {
        my $before = $CRYPT_CALLS;
        is(Libs::Password::dummy('cokoli', cost => 4), 0, 'dummy: vraci 0');
        cmp_ok($CRYPT_CALLS - $before, '>=', 1, 'dummy: hash se opravdu spocita');
        $before = $CRYPT_CALLS;
        Libs::Password::dummy(undef, cost => 4);
        is($CRYPT_CALLS - $before, 1, 'dummy: vzor hashe se pocita jen jednou za proces, pak jeden vypocet na volani');
    }

    # --- zdroj nahody -----------------------------------------------------------------------------
    {
        no warnings 'once';
        local $Libs::Password::RANDOM_DEVICE = '/nonexistent/urandom';
        my $out = eval { Libs::Password::hash('x', cost => 4) };
        like($@, qr/cannot open random device/, 'hash: bez zdroje nahody konci vyjimkou (rand() se nepouzije)');
        ok(!defined($out), '... a hash nevznikne');
    }
}

# --- nahradni schema a system bez crypt() -----------------------------------------------------------
SKIP: {
    skip 'crypt() tohoto systemu neumi sha512crypt', 12 unless (Libs::Password::supports('sha512'));

    my $bh = (Libs::Password::supports('bcrypt') ? Libs::Password::hash('tajneheslo', cost => 4) : undef);
    {
        local $Libs::Password::SUPPORT{'bcrypt'} = 0;
        local $Libs::Password::SHA512_ROUNDS = 1000;
        is(Libs::Password::scheme(), 'sha512', 'bez bcrypt: nahradni schema sha512');
        my $h = Libs::Password::hash('tajneheslo', cost => 4);
        like($h, qr/\A\$6\$rounds=1000\$[.\/A-Za-z0-9]{16}\$[.\/A-Za-z0-9]{86}\z/, 'bez bcrypt: hash sha512crypt s poctem kol');
        is(Libs::Password::verify('tajneheslo', $h), 1, 'bez bcrypt: verify spravneho hesla');
        is(Libs::Password::verify('jine', $h),       0, 'bez bcrypt: verify jineho hesla');
        is(Libs::Password::needs_rehash($h), 0, 'bez bcrypt: hash nahradniho schematu je aktualni');
        is(Libs::Password::identify($h)->{'rounds'}, 1000, 'identify: pocet kol sha512crypt');
        is(Libs::Password::verify('tajneheslo', $bh), 0, 'bez bcrypt: hash bcrypt overit nejde (0, ne vyjimka)') if (defined($bh));
        {
            local $Libs::Password::SHA512_ROUNDS = 2000;
            is(Libs::Password::needs_rehash($h), 1, 'bez bcrypt: jiny pocet kol = prepsat');
        }
    }
    my $s6 = crypt('heslo', '$6$abcdefgh$');
    is(Libs::Password::verify('heslo', $s6), 1, 'verify: sha512crypt bez rounds=');
    is(Libs::Password::identify($s6)->{'rounds'}, 5000, 'identify: sha512crypt bez rounds= ma 5000 kol');
    is(Libs::Password::needs_rehash($s6, cost => 4), 1, 'needs_rehash: $6$ pri dostupnem bcrypt') if (Libs::Password::supports('bcrypt'));
    {
        local $Libs::Password::SUPPORT{'bcrypt'} = 0;
        local $Libs::Password::SUPPORT{'sha512'} = 0;
        ok(!defined(Libs::Password::scheme()), 'bez crypt(): zadne schema');
        ok(!defined(Libs::Password::hash('x')), 'bez crypt(): hash nevznikne');
        is($Libs::Password::ERROR, 'unsupported', '... ERROR = unsupported');
        is(Libs::Password::needs_rehash('cokoli'), 0, 'bez crypt(): needs_rehash 0 (novy hash by nevznikl)');
    }
}
is(Libs::Password::supports('md5'), 0, 'supports: nezname schema');
is(Libs::Password::supports(undef), 0, 'supports: undef');

# =====================================================================================================
# B. Libs::User
# =====================================================================================================
SKIP: {
    skip 'crypt() tohoto systemu neumi bcrypt (mimo image pwe-*)', 40 unless (Libs::Password::supports('bcrypt'));

    ok($U->can('hashPassword') && $U->can('verifyPassword') && $U->can('passwordNeedsRehash'), 'Libs::User ma hashPassword, verifyPassword a passwordNeedsRehash');

    is($U->passwordCost(), 12, 'bez klice pwe.password_cost je cena 12');
    foreach my $bad (3, 40, 'abc', '', [10]) {
        local $C->{'pwe'}->{'password_cost'} = $bad;
        is($U->passwordCost(), 12, 'neplatna hodnota pwe.password_cost -> 12');
    }
    like($U->hashPassword('vychozi cena'), qr/\A\$2b\$12\$/, 'hashPassword: vychozi cena 12');

    local $C->{'pwe'}->{'password_cost'} = 4;
    is($U->passwordCost(), 4, 'pwe.password_cost = 4');

    my $SECRET = 'Spravne-Heslo-Kone-42';
    my $h      = $U->hashPassword($SECRET);
    like($h, qr/\A\$2b\$04\$[.\/A-Za-z0-9]{53}\z/, 'hashPassword: bcrypt s cenou z konfigurace');
    isnt($U->hashPassword($SECRET), $h, 'hashPassword: pokazde jiny hash');

    is($U->verifyPassword($SECRET, $h),       1, 'verifyPassword: spravne heslo -> 1');
    is($U->verifyPassword('spatne heslo', $h), 0, 'verifyPassword: spatne heslo -> 0');
    is($U->verifyPassword('', $h),             0, 'verifyPassword: prazdne heslo -> 0');
    is($U->verifyPassword(undef, $h),          0, 'verifyPassword: nedefinovane heslo -> 0');

    is($U->passwordNeedsRehash($h), 0, 'passwordNeedsRehash: aktualni hash');
    {
        local $C->{'pwe'}->{'password_cost'} = 5;
        is($U->passwordNeedsRehash($h), 1, 'passwordNeedsRehash: po zvyseni ceny');
    }
    is($U->passwordNeedsRehash('$2y$04$' . substr($h, 7)), 1, 'passwordNeedsRehash: $2y$');
    is($U->passwordNeedsRehash(undef), 1, 'passwordNeedsRehash: chybejici hash');

    # --- hash, ktery nevznikne: undef a chyba v logu (bez hesla) ---------------------------------
    {
        my $from = length(slurp($LOGFILE));
        my $long = 'Dlouhe-Heslo-' . ('z' x 70);
        ok(!defined($U->hashPassword($long)), 'hashPassword: heslo nad 72 bajtu -> undef (nezkracuje potichu)');
        ok(!defined($U->hashPassword('')),    'hashPassword: prazdne heslo -> undef');
        my $log = logtail($from);
        like($log, qr/\[E\].*Hash hesla nevznikl \(too_long\) - metoda hashPassword/, '... duvod je v logu');
        like($log, qr/\[E\].*Hash hesla nevznikl \(empty\)/,    '... i pro prazdne heslo');
        unlike($log, qr/Dlouhe-Heslo/, '... heslo samo v logu neni');
    }

    # --- chybejici hash: 0, ale hash se spocita naprazdno (stejna doba odpovedi) -----------------
    foreach my $missing (undef, '', ['x']) {
        my $before = $CRYPT_CALLS;
        my $from   = length(slurp($LOGFILE));
        is($U->verifyPassword($SECRET, $missing), 0, 'verifyPassword: chybejici hash -> 0');
        cmp_ok($CRYPT_CALLS - $before, '>=', 1, '... crypt() se presto zavola (ucet nejde poznat z doby odpovedi)');
        unlike(logtail($from), qr/\[E\]/, '... bez chyby v logu (neznamy ucet neni chyba)');
    }

    # --- neznamy format ---------------------------------------------------------------------------
    {
        my $md5    = '5f4dcc3b5aa765d61d8327deb882cf99';
        my $before = $CRYPT_CALLS;
        my $from   = length(slurp($LOGFILE));
        is($U->verifyPassword($SECRET, $md5), 0, 'verifyPassword: neznamy format hashe -> 0');
        cmp_ok($CRYPT_CALLS - $before, '>=', 1, '... i tady se hash spocita naprazdno');
        my $log = logtail($from);
        like($log, qr/\[E\].*Neznamy format ulozeneho hashe hesla \(delka 32\) - heslo nejde overit \(metoda verifyPassword\)/, '... a zapise se chyba');
        unlike($log, qr/\Q$md5\E|\Q$SECRET\E/, '... bez hashe a bez hesla');
        is($U->verifyPassword($SECRET, $SECRET), 0, 'verifyPassword: otevrene heslo ulozene misto hashe nikdy neprojde');
    }

    # --- volba legacy -----------------------------------------------------------------------------
    {
        require Digest::MD5;
        my $old = Digest::MD5::md5_hex($SECRET);
        my @seen;
        my $legacy = sub { my ($pw, $hash) = @_; push(@seen, [$pw, $hash]); return (Digest::MD5::md5_hex($pw) eq $hash); };

        my $from = length(slurp($LOGFILE));
        is($U->verifyPassword($SECRET, $old, legacy => $legacy), 1, 'legacy: stary format overi funkce webu');
        is_deeply(\@seen, [[$SECRET, $old]], '... dostane heslo a hash');
        is($U->verifyPassword('spatne', $old, legacy => $legacy), 0, 'legacy: spatne heslo');
        unlike(logtail($from), qr/\[E\]/, 'legacy: neznamy format s funkci neni chyba');
        is($U->passwordNeedsRehash($old), 1, 'legacy: stary hash je potreba prepsat');

        @seen = ();
        is($U->verifyPassword($SECRET, $h, legacy => $legacy), 1, 'legacy: hash, ktery engine zna, overi engine');
        is(scalar(@seen), 0, '... funkce legacy se pro nej nevola');
        is($U->verifyPassword('spatne', $h, legacy => sub { return 1 }), 0, 'legacy: nemuze prebit zamitnuti znameho hashe');
        is($U->verifyPassword($SECRET, undef, legacy => sub { return 1 }), 0, 'legacy: nevola se pro chybejici hash');

        $from = length(slurp($LOGFILE));
        is($U->verifyPassword($SECRET, $old, legacy => sub { die "legacy boom\n" }), 0, 'legacy: vyjimka ve funkci = 0');
        like(logtail($from), qr/\[E\].*funkce legacy skoncila chybou: legacy boom/, '... a chyba v logu');
        is($U->verifyPassword($SECRET, $old, legacy => 'neni kod'), 0, 'legacy: hodnota, ktera neni funkce, se ignoruje');
    }

    unlike(slurp($LOGFILE), qr/\Q$SECRET\E/, 'heslo se nikde v logu neobjevilo');
}

# =====================================================================================================
# C. Libs::Validate::is_password
# =====================================================================================================
{
    ok($V->can('is_password'), 'Libs::Validate ma is_password');
    is($V->is_password('1234567890'), '1234567890', 'is_password: 10 znaku (vychozi minimum)');
    ok(!defined($V->is_password('123456789')), 'is_password: 9 znaku je malo');
    ok(!defined($V->is_password('')),          'is_password: prazdne');
    ok(!defined($V->is_password(undef)),       'is_password: undef');
    ok(!defined($V->is_password(['1234567890'])), 'is_password: reference');
    is($V->is_password('vice slov s mezerami'), 'vice slov s mezerami', 'is_password: mezery jsou v poradku');

    is($V->is_password('a' x 72), 'a' x 72, 'is_password: 72 bajtu');
    ok(!defined($V->is_password('a' x 73)), 'is_password: 73 bajtu je moc (bcrypt by zkratil)');
    ok(!defined($V->is_password("\xc5\x99" x 37)), 'is_password: 37 znaku s diakritikou = 74 bajtu');
    is($V->is_password("\xc5\x99" x 10), "\xc5\x99" x 10, 'is_password: 10 znaku s diakritikou (20 bajtu) - delka se pocita ve znacich');
    ok(!defined($V->is_password("\xc5\x99" x 9)), 'is_password: 9 znaku s diakritikou (18 bajtu) je malo');
    ok(!defined($V->is_password("\x{159}" x 9)),  'is_password: totez jako retezec znaku');
    is($V->is_password("\x{159}" x 10), "\x{159}" x 10, 'is_password: 10 znaku jako retezec znaku');

    foreach my $ctl ("heslo\0heslo", "heslo\nheslo", "heslo heslo\n", "heslo\theslo", "heslo\x7fheslo") {
        ok(!defined($V->is_password($ctl)), 'is_password: ridici znak v hesle');
    }

    is($V->is_password('12345678', 8), '12345678', 'is_password: minimum z argumentu');
    ok(!defined($V->is_password('1234567', 8)), 'is_password: pod minimem z argumentu');
    is($V->is_password('1234567890', 'abc'), '1234567890', 'is_password: neplatne minimum z argumentu -> konfigurace');
    {
        local $C->{'pwe'}->{'password_min'} = 14;
        ok(!defined($V->is_password('1234567890123')), 'pwe.password_min = 14: 13 znaku je malo');
        is($V->is_password('12345678901234'), '12345678901234', 'pwe.password_min = 14: 14 znaku');
        is($V->is_password('12345678', 8), '12345678', '... argument ma prednost pred konfiguraci');
    }
    {
        local $C->{'pwe'}->{'password_min'} = 'abc';
        ok(!defined($V->is_password('123456789')), 'neplatne pwe.password_min -> 10');
    }

    ok(!defined($V->validate(['is_password', 'error_password', 'dostatecne dlouhe heslo'])), 'pravidlo is_password: platne heslo -> bez chyby');
    is($V->validate(['is_password', 'error_password', 'kratke']), 'error_password', 'pravidlo is_password: kratke heslo -> klic chyby');
    is($V->validate(['is_password', 'error_password', '12345678', 8]), undef, 'pravidlo is_password s minimem');
}

# =====================================================================================================
# D. nastroj passwd.pl
# =====================================================================================================
SKIP: {
    my $tool = "$ROOT/tools/passwd.pl";
    skip 'chybi PWE/tools/passwd.pl', 14 unless (-f $tool);
    skip 'crypt() tohoto systemu neumi bcrypt (mimo image pwe-*)', 14 unless (Libs::Password::supports('bcrypt'));

    my $run = sub {
        my ($stdin, @args) = @_;
        my $in  = "${APP}ramdisk/passwd.in";
        my $err = "${APP}ramdisk/passwd.err";
        open(my $fh, '>:raw', $in) or die "$in: $!";
        print $fh $stdin;
        close($fh);
        my $cmd = join(' ', map { "'$_'" } ($^X, $tool, @args)) . " < '$in' 2> '$err'";
        my $out = `$cmd`;
        return ($out, slurp($err), $? >> 8);
    };

    my ($out, $err, $rc) = $run->("Heslo-Z-Nastroje-1\n", '--cost', 4);
    is($rc, 0, 'passwd.pl: heslo ze standardniho vstupu -> kod 0') or diag($err);
    chomp(my $hash = $out);
    like($hash, qr/\A\$2b\$04\$[.\/A-Za-z0-9]{53}\z/, 'passwd.pl: na vystupu je jen hash');
    is(Libs::Password::verify('Heslo-Z-Nastroje-1', $hash), 1, 'passwd.pl: hash odpovida heslu (bez koncoveho noveho radku)');
    unlike($out . $err, qr/Heslo-Z-Nastroje/, 'passwd.pl: heslo se nevypisuje');

    ($out, $err, $rc) = $run->("Heslo-Z-Nastroje-1\n");
    like($out, qr/\A\$2b\$12\$/, 'passwd.pl: vychozi cena 12');

    ($out, $err, $rc) = $run->("\n", '--cost', 4);
    isnt($rc, 0, 'passwd.pl: prazdne heslo -> chyba');
    is($out, '', '... bez hashe na vystupu');
    like($err, qr/prazdne/i, '... s vysvetlenim');

    ($out, $err, $rc) = $run->(('x' x 80) . "\n", '--cost', 4);
    isnt($rc, 0, 'passwd.pl: heslo nad 72 bajtu -> chyba');
    like($err, qr/72/, '... s vysvetlenim');

    ($out, $err, $rc) = $run->("Heslo-Z-Nastroje-1\n", '--cost', 99);
    isnt($rc, 0, 'passwd.pl: neplatna cena -> chyba');

    ($out, $err, $rc) = $run->("Heslo-Z-Nastroje-1\n", '--cost', 4, '--verify', $hash);
    is($rc, 0, 'passwd.pl --verify: spravne heslo -> kod 0');
    ($out, $err, $rc) = $run->("jine heslo\n", '--verify', $hash);
    is($rc, 1, 'passwd.pl --verify: jine heslo -> kod 1');

    ($out, $err, $rc) = $run->('', '--help');
    like($out . $err, qr/make passwd/, 'passwd.pl --help: napoveda');
}

done_testing();
