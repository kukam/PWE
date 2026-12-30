#!/usr/bin/env perl
# Zavislostni image: vstupni skript docker/entrypoint.sh (spousti se v docasnych webech), stage a balicky
# v docker/Dockerfile a kontext sestaveni (.dockerignore).
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Path qw(remove_tree make_path);
use lib "$FindBin::Bin/lib";
use PWE::TestEnv;

PWE::TestEnv::clean_env();
my $ROOT = PWE::TestEnv::root();
my $base = PWE::TestEnv::app() . "ramdisk/webapps14";
remove_tree($base);
make_path($base);

sub slurp { my ($f) = @_; open(my $fh, '<', $f) or return ''; local $/; my $s = <$fh>; close($fh); return $s; }


# Spusti prikaz bez shellu (argumenty se predaji presne, i s mezerami a uvodni pomlckou) a vrati
# (navratovy kod, STDOUT+STDERR). Volby: cwd => adresar, env => { PROMENNA => hodnota | undef (= smazat) },
# stderr => soubor (STDERR se zapise zvlast do souboru misto do vraceneho vystupu), drop_root => 1
# (bezi-li test jako root, spusti se prikaz jako nobody: root by zapsal i do adresare bez prava zapisu).
sub run_cmd {
    my ($o, @cmd) = @_;
    my $pid = open(my $fh, '-|');
    die "fork: $!" unless (defined($pid));
    if ($pid == 0) {
        if ($o->{'cwd'}) { chdir($o->{'cwd'}) or do { print "chdir $o->{'cwd'}: $!\n"; exit(125); }; }
        foreach my $k (keys %{$o->{'env'} || {}}) {
            if (defined($o->{'env'}->{$k})) { $ENV{$k} = $o->{'env'}->{$k}; } else { delete $ENV{$k}; }
        }
        if ($o->{'stderr'}) {
            open(STDERR, '>', $o->{'stderr'}) or do { print "stderr $o->{'stderr'}: $!\n"; exit(125); };
        } else {
            open(STDERR, '>&', \*STDOUT);
        }
        if ($o->{'drop_root'} and $> == 0) {
            require POSIX;
            $) = '65534 65534';
            POSIX::setgid(65534);
            POSIX::setuid(65534);
            if ($> == 0) { print "nelze zahodit prava roota\n"; exit(124); }
        }
        exec(@cmd) or do { print "exec $cmd[0]: $!\n"; exit(127); };
    }
    my $out = do { local $/; <$fh> };
    close($fh);
    return ($? >> 8, (defined($out) ? $out : ''));
}

my $ENTRYPOINT_SRC = "$ROOT/docker/entrypoint.sh";
my $BASH           = (grep { -x $_ } map { "$_/bash" } split(/:/, ($ENV{'PATH'} || '')), '/bin')[0];

# Instrukce Dockerfile: bez komentaru a prazdnych radku, pokracovaci radky (\ na konci) spojene do
# jednoho - co radek, to jedna instrukce. Aserce se tak tykaji toho, co build provede, ne zneni
# komentaru (uprava komentare v sablone nesmi test shodit).
sub dockerfile_instructions {
    my ($text) = @_;
    $text =~ s/^[ \t]*#.*\n//mg;
    $text =~ s/^[ \t]*\n//mg;
    $text =~ s/[ \t]*\\\n[ \t]*/ /g;
    return $text;
}

# docasne weby: bez databaze (jen conf/web.conf) a s konfiguraci vsech tri databazi
my ($app, $dbapp) = ("$base/web", "$base/webdb");
foreach my $c ([$app, 'web'], [$dbapp, qw(web mariadb mysql postgres)]) {
    my ($dir, @confs) = @{$c};
    make_path("$dir/conf");
    foreach my $name (@confs) { open(my $fh, '>', "$dir/conf/$name.conf") or die $!; print $fh "{};\n"; close($fh); }
}
symlink('postgres.conf', "$dbapp/conf/database.conf") or die $!;
my ($rc, $out, $err);

# ---------------------------------------------------------------------------------------------
# entrypoint image PWE (docker/entrypoint.sh; maji ho vsechny image vcetne image webu): podle
# PWE_PROFILE nastavi conf/database.conf, zalozi pracovni adresare a spusti prikaz. Pri nesouladu
# profilu a webu (i kdyz image nema ovladac databaze profilu) vypise jednoradkove varovani na stderr,
# start nikdy neprerusi. Jen Linux (kontejner): atomicka vymena symlinku pouziva mv -T z GNU coreutils.
# ---------------------------------------------------------------------------------------------
ok(length(slurp($ENTRYPOINT_SRC)) > 0, 'engine ma docker/entrypoint.sh');
SKIP: {
    skip 'entrypoint se testuje jen v kontejneru (Linux, bash)', 1 unless ($^O eq 'linux' and $BASH);
    require File::Temp;
    my $link = "$dbapp/conf/database.conf";
    my %none = (PWE_PROFILE => undef);
    my $errf = "$base/entrypoint.stderr";
    my $warn = qr/\[entrypoint\] VAROVANI: /;

    # Ovladac databaze profilu zjistuje entrypoint prikazem "perl -M<ovladac> -e 1". Testovaci image
    # ovladace mit nemusi (pwe-base nema zadny, pwe-debugger vsechny), proto entrypoint v testu dostava
    # na zacatek PATH falesny perl: argumenty zapise do souboru $perl_calls a skonci kodem 0 (adresar
    # "ok" = ovladac v image je) nebo 2 (adresar "missing" = ovladac chybi, jako skutecny perl).
    # Adresar je mimo mount repozitare a pristupny vsem - cast testu bezi jako nobody.
    my $fake       = File::Temp::tempdir('pwe-fakeperl-XXXXXX', TMPDIR => 1, CLEANUP => 1);
    my $perl_calls = "$fake/perl.calls";
    foreach my $kind (['ok', 0], ['missing', 2]) {
        make_path("$fake/$kind->[0]");
        open(my $fp, '>', "$fake/$kind->[0]/perl") or die $!;
        print $fp "#!/bin/sh\necho \"\$*\" >> '$perl_calls'\nif [ $kind->[1] -ne 0 ]; then echo \"Can't locate modul in \@INC\" >&2; fi\nexit $kind->[1]\n";
        close($fp);
        chmod(0755, "$fake/$kind->[0]", "$fake/$kind->[0]/perl");
    }
    chmod(0755, $fake);
    my $perl_log = sub { my $l = slurp($perl_calls); unlink($perl_calls); return $l; };

    # Spusti entrypoint (pres bash, zdrojovy soubor nemusi byt spustitelny) s prikazem; vraci
    # (navratovy kod, STDOUT, STDERR). Volby: script => jiny soubor entrypointu, perl => 'ok' (vychozi)
    # | 'missing' | 'real' (falesny perl s ovladacem / bez ovladace / skutecny perl image), ostatni jako
    # run_cmd.
    my $entry = sub {
        my ($o, @cmd) = @_;
        my %o = %{$o};
        my $script = delete($o{'script'}) || $ENTRYPOINT_SRC;
        my $perl   = delete($o{'perl'}) || 'ok';
        my %env    = %{$o{'env'} || {}};
        $env{'PATH'} = "$fake/$perl:" . ($ENV{'PATH'} || '/usr/local/bin:/usr/bin:/bin') unless ($perl eq 'real');
        unlink($errf);
        my ($rc_e, $out_e) = run_cmd({%o, env => \%env, stderr => $errf}, $BASH, $script, @cmd);
        my $err_e = slurp($errf);
        unlink($errf);
        return ($rc_e, $out_e, $err_e);
    };

    # --- profil odpovida webu: zadne varovani ---
    ($rc, $out, $err) = $entry->({cwd => $dbapp, env => {PWE_PROFILE => 'mariadb'}}, 'readlink', 'conf/database.conf');
    is($rc, 0, 'entrypoint: PWE_PROFILE=mariadb skoncil 0') or diag($out . $err);
    is($out, "mariadb.conf\n", 'entrypoint: existujici symlink (postgres.conf) nahrazen za mariadb.conf a prikaz spusten');
    is($err, '', 'entrypoint: prepnuti symlinku bez varovani');
    ($rc, $out, $err) = $entry->({cwd => $dbapp, env => \%none}, 'readlink', 'conf/database.conf');
    is($out, "mariadb.conf\n", 'entrypoint: bez PWE_PROFILE symlink nemeni');
    is($err, '', 'entrypoint: bez PWE_PROFILE zadne varovani');
    ($rc, $out, $err) = $entry->({cwd => $dbapp, env => {PWE_PROFILE => ''}}, 'readlink', 'conf/database.conf');
    is($out . $err, "mariadb.conf\n", 'entrypoint: prazdny PWE_PROFILE = nenastaveny (symlink nemeni, zadne varovani)');
    ($rc, $out, $err) = $entry->({cwd => $dbapp, env => {PWE_PROFILE => 'postgres'}}, 'sh', '-c', 'readlink conf/database.conf; exit 7');
    is($out, "postgres.conf\n", 'entrypoint: PWE_PROFILE=postgres -> postgres.conf');
    is($rc, 7, 'entrypoint: navratovy kod prikazu se zachova (exec "$@")');
    is($err, '', 'entrypoint: PWE_PROFILE=postgres bez varovani');
    # Prikaz musi proces entrypointu NAHRADIT (exec), ne bezet jako jeho potomek: PID 1 kontejneru je pak
    # engine a dostane SIGTERM (docker stop, rolling update); bash by signal nepredal a zastaveni by cekalo
    # na timeout a SIGKILL. Entrypoint spousti test primo (bez shellu), takze rodicem prikazu je tento test.
    ($rc, $out, $err) = $entry->({cwd => $dbapp, env => {PWE_PROFILE => 'postgres'}}, 'sh', '-c', 'echo "$PPID"');
    is($out, "$$\n", 'entrypoint: prikaz nahradi proces entrypointu (exec "$@" - rodicem prikazu je test, ne bash entrypointu)');
    ($rc, $out, $err) = $entry->({cwd => $dbapp, env => {PWE_PROFILE => 'postgres'}}, 'readlink', 'conf/database.conf');
    is($out . $err, "postgres.conf\n", 'entrypoint: symlink uz ukazuje na profil -> beze zmeny a bez varovani');
    ok(!(grep { !/^(database|mariadb|mysql|postgres|web)\./ } map { substr($_, length("$dbapp/conf/")) } glob("$dbapp/conf/* $dbapp/conf/.[!.]*")), 'entrypoint: v conf/ nezustal docasny symlink');

    # --- varovani: profil static a v conf/ zustal symlink z jineho profilu ---
    ($rc, $out, $err) = $entry->({cwd => $dbapp, env => {PWE_PROFILE => 'static'}}, 'sh', '-c', 'readlink conf/database.conf; exit 3');
    is($out, "postgres.conf\n", 'entrypoint: PWE_PROFILE=static symlink nemeni a prikaz spusti');
    is($rc, 3, 'entrypoint: PWE_PROFILE=static se symlinkem start neprerusi');
    like($err, qr/\A${warn}PWE_PROFILE=static, ale conf\/database\.conf ukazuje na postgres\.conf\b[^\n]*\n\z/, 'entrypoint: PWE_PROFILE=static a symlink conf/database.conf -> jednoradkove varovani na stderr');

    # --- varovani: neznamy profil (preklep, velka pismena) ---
    ($rc, $out, $err) = $entry->({cwd => $dbapp, env => {PWE_PROFILE => 'MariaDB'}}, 'sh', '-c', 'readlink conf/database.conf; exit 4');
    is($out, "postgres.conf\n", 'entrypoint: neznamy PWE_PROFILE symlink nemeni a prikaz spusti');
    is($rc, 4, 'entrypoint: neznamy PWE_PROFILE start neprerusi');
    like($err, qr/\A${warn}neznamy PWE_PROFILE='MariaDB' \(platne hodnoty: static, mariadb, mysql, postgres\)[^\n]*\n\z/, 'entrypoint: neznamy PWE_PROFILE -> jednoradkove varovani na stderr se seznamem platnych hodnot');
    ($rc, $out, $err) = $entry->({cwd => $dbapp, env => {PWE_PROFILE => "dva\nradky"}}, 'true');
    is(scalar(() = $err =~ /\n/g), 1, 'entrypoint: varovani je jeden radek i s novym radkem v hodnote PWE_PROFILE');

    # --- varovani: databazovy profil a chybi conf/<profil>.conf ---
    rename("$dbapp/conf/mysql.conf", "$dbapp/conf/mysql.conf.off") or die $!;
    ($rc, $out, $err) = $entry->({cwd => $dbapp, env => {PWE_PROFILE => 'mysql'}}, 'sh', '-c', 'readlink conf/database.conf; exit 5');
    is($out, "postgres.conf\n", 'entrypoint: chybi conf/<profil>.conf -> symlink zustava a prikaz se spusti');
    is($rc, 5, 'entrypoint: chybejici conf/<profil>.conf start neprerusi');
    like($err, qr/\A${warn}PWE_PROFILE=mysql, ale conf\/mysql\.conf neexistuje[^\n]*conf\/database\.conf ukazuje na postgres\.conf[^\n]*\n\z/, 'entrypoint: chybi conf/<profil>.conf -> jednoradkove varovani na stderr (vcetne soucasneho stavu symlinku)');
    rename("$dbapp/conf/mysql.conf.off", "$dbapp/conf/mysql.conf") or die $!;

    # --- bezny soubor conf/database.conf = vlastni konfigurace webu: nikdy se neprepisuje, bez varovani ---
    unlink($link) or die $!;
    open(my $own, '>', $link) or die $!; print $own "{ 'db1' => { dbdriver => 'vlastni' } };\n"; close($own);
    ($rc, $out, $err) = $entry->({cwd => $dbapp, env => {PWE_PROFILE => 'mariadb'}}, 'true');
    ok(-f $link && !-l $link && slurp($link) =~ /vlastni/, 'entrypoint: bezny soubor conf/database.conf (vlastni konfigurace webu) se neprepisuje');
    is($err, '', 'entrypoint: bezny soubor conf/database.conf bez varovani');
    ($rc, $out, $err) = $entry->({cwd => $dbapp, env => {PWE_PROFILE => 'static'}}, 'true');
    is($err, '', 'entrypoint: PWE_PROFILE=static a bezny soubor conf/database.conf bez varovani (neni to symlink jineho profilu)');
    unlink($link) or die $!;
    ($rc, $out, $err) = $entry->({cwd => $dbapp, env => {PWE_PROFILE => 'mariadb'}}, 'true');
    ok(-l $link && readlink($link) eq 'mariadb.conf', 'entrypoint: chybejici conf/database.conf vytvori');
    is($err, '', 'entrypoint: vytvoreni conf/database.conf bez varovani');

    remove_tree("$dbapp/ramdisk", "$dbapp/sessions", "$dbapp/uploadfile", "$dbapp/log");
    ($rc, $out, $err) = $entry->({cwd => $dbapp, env => \%none}, 'true');
    ok(-d "$dbapp/ramdisk/templates" && -d "$dbapp/sessions" && -d "$dbapp/uploadfile" && -d "$dbapp/log", 'entrypoint: zalozi ramdisk/templates, sessions, uploadfile a log');

    # --- varovani: conf/database.conf ukazuje na profil, ale image nema jeho ovladac databaze ---
    # (v tuto chvili conf/database.conf -> mariadb.conf; ovladac se zjistuje az po nasmerovani symlinku)
    $perl_log->();
    ($rc, $out, $err) = $entry->({cwd => $dbapp, env => {PWE_PROFILE => 'mariadb'}}, 'readlink', 'conf/database.conf');
    is($out . $err, "mariadb.conf\n", 'entrypoint: ovladac profilu v image je -> bez varovani');
    is($perl_log->(), "-MDBD::mysql -e 1\n", 'entrypoint: profil mariadb -> zjistuje DBD::mysql (perl -MDBD::mysql -e 1)');
    ($rc, $out, $err) = $entry->({cwd => $dbapp, perl => 'missing', env => {PWE_PROFILE => 'postgres'}}, 'sh', '-c', 'readlink conf/database.conf; exit 8');
    is($out, "postgres.conf\n", 'entrypoint: chybi ovladac profilu -> symlink se presto nasmeruje a prikaz se spusti');
    is($rc, 8, 'entrypoint: chybejici ovladac profilu start neprerusi');
    like($err, qr/\A${warn}PWE_PROFILE=postgres, ale image nema ovladac databaze DBD::Pg \(maji ho pwe-postgres a pwe-debugger\) - engine se k databazi nepripoji\n\z/, 'entrypoint: PWE_PROFILE=postgres v image bez DBD::Pg -> jednoradkove varovani na stderr');
    is($perl_log->(), "-MDBD::Pg -e 1\n", 'entrypoint: profil postgres -> zjistuje DBD::Pg');
    foreach my $profile (qw(mariadb mysql)) {
        ($rc, $out, $err) = $entry->({cwd => $dbapp, perl => 'missing', env => {PWE_PROFILE => $profile}}, 'readlink', 'conf/database.conf');
        is($out, "$profile.conf\n", "entrypoint: PWE_PROFILE=$profile bez ovladace -> symlink nasmerovan");
        like($err, qr/\A${warn}PWE_PROFILE=$profile, ale image nema ovladac databaze DBD::mysql \(maji ho pwe-mariadb, pwe-mysql a pwe-debugger\)[^\n]*\n\z/, "entrypoint: PWE_PROFILE=$profile v image bez DBD::mysql -> jednoradkove varovani");
        is($perl_log->(), "-MDBD::mysql -e 1\n", "entrypoint: profil $profile -> zjistuje DBD::mysql (engine ho pouziva pro mariadb i mysql)");
    }
    # ovladac se nezjistuje, kdyz o databazi profil nerozhoduje: profil static, zadny profil, vlastni
    # konfigurace webu (bezny soubor), chybejici conf/<profil>.conf (to uz hlasi jine varovani)
    ($rc, $out, $err) = $entry->({cwd => $dbapp, perl => 'missing', env => {PWE_PROFILE => 'static'}}, 'true');
    like($err, qr/\A${warn}PWE_PROFILE=static, ale conf\/database\.conf ukazuje na[^\n]*\n\z/, 'entrypoint: profil static -> jen varovani o symlinku, zadne o ovladaci');
    ($rc, $out, $err) = $entry->({cwd => $dbapp, perl => 'missing', env => \%none}, 'true');
    is($err, '', 'entrypoint: bez PWE_PROFILE se ovladac nezjistuje (zadne varovani)');
    rename("$dbapp/conf/postgres.conf", "$dbapp/conf/postgres.conf.off") or die $!;
    ($rc, $out, $err) = $entry->({cwd => $dbapp, perl => 'missing', env => {PWE_PROFILE => 'postgres'}}, 'true');
    like($err, qr/\A${warn}PWE_PROFILE=postgres, ale conf\/postgres\.conf neexistuje[^\n]*\n\z/, 'entrypoint: chybi conf/<profil>.conf -> jen varovani o konfiguraci, zadne o ovladaci');
    rename("$dbapp/conf/postgres.conf.off", "$dbapp/conf/postgres.conf") or die $!;
    unlink($link) or die $!;
    open(my $own2, '>', $link) or die $!; print $own2 "{ 'db1' => { dbdriver => 'vlastni' } };\n"; close($own2);
    ($rc, $out, $err) = $entry->({cwd => $dbapp, perl => 'missing', env => {PWE_PROFILE => 'postgres'}}, 'true');
    is($err, '', 'entrypoint: vlastni konfigurace webu (bezny soubor conf/database.conf) -> ovladac profilu se nehlasi');
    unlink($link) or die $!;
    is($perl_log->(), '', 'entrypoint: kdyz o databazi profil nerozhoduje, perl se kvuli ovladaci vubec nespousti');
    # skutecny perl image: varovani prave tehdy, kdyz ovladac v image opravdu neni
    foreach my $c (['postgres', 'DBD::Pg'], ['mariadb', 'DBD::mysql']) {
        my ($profile, $driver) = @{$c};
        my $has = eval("require $driver; 1") ? 1 : 0;
        ($rc, $out, $err) = $entry->({cwd => $dbapp, perl => 'real', env => {PWE_PROFILE => $profile}}, 'readlink', 'conf/database.conf');
        is($out, "$profile.conf\n", "entrypoint (skutecny perl): PWE_PROFILE=$profile -> symlink nasmerovan");
        is((($err =~ /\A${warn}PWE_PROFILE=$profile, ale image nema ovladac databaze \Q$driver\E [^\n]*\n\z/) ? 1 : 0), ($has ? 0 : 1),
            "entrypoint (skutecny perl): varovani o ovladaci $driver " . ($has ? 'neni - ovladac v image je' : 'je - ovladac v image chybi')) or diag($err);
    }

    # --- web bez databaze ---
    ($rc, $out, $err) = $entry->({cwd => $app, env => {PWE_PROFILE => 'static'}}, 'echo', 'bezi');
    is($out, "bezi\n", 'entrypoint webu bez DB: prikaz spusten');
    is($err, '', 'entrypoint webu bez DB s profilem static: zadne varovani');
    ($rc, $out, $err) = $entry->({cwd => $app, env => {PWE_PROFILE => 'mariadb'}}, 'echo', 'bezi');
    is($out, "bezi\n", 'entrypoint webu bez DB s databazovym profilem: prikaz spusten');
    like($err, qr/\A${warn}PWE_PROFILE=mariadb, ale conf\/mariadb\.conf neexistuje[^\n]*conf\/database\.conf neexistuje[^\n]*\n\z/, 'entrypoint webu bez DB s databazovym profilem: jednoradkove varovani');
    ok(!-e "$app/conf/database.conf" && !-l "$app/conf/database.conf", 'entrypoint webu bez DB: conf/database.conf nevznika');

    # --- web zapeceny v image spusteny jako server (FCGI_SOCKET_PATH): vstupni skript nevaruje podle jmena webu
    #     ani podle toho, kde lezi engine - jedine varovani je o profilu, ktery neodpovida conf/ webu
    my $img_root = File::Temp::tempdir('pwe-image-XXXXXX', TMPDIR => 1, CLEANUP => 1);
    chmod(0755, $img_root);
    my $core_img = "$img_root/image/PWE";               # engine zapeceny v image: pwe.fcgi, zadny adresar docker
    make_path($core_img);
    { open(my $fh, '>', "$core_img/pwe.fcgi") or die $!; print $fh "#\n"; close($fh); }
    my %baked;
    foreach my $c (['muj.web', $app], ['obchod.web', $dbapp]) {
        my ($web, $from) = @{$c};
        $baked{$web} = "$img_root/$web";
        make_path("$baked{$web}/conf");
        open(my $fh, '>', "$baked{$web}/conf/web.conf") or die $!; print $fh slurp("$from/conf/web.conf"); close($fh);
    }
    my %server = (PWE_PROFILE => 'static', FCGI_SOCKET_PATH => ':7779', PWE_CONF_pwe_core => $core_img);
    ($rc, $out, $err) = $entry->({cwd => $baked{'muj.web'}, env => {%server}}, 'sh', '-c', 'echo bezi; exit 9');
    is("$rc|$out|$err", "9|bezi\n|", 'entrypoint: web zapeceny v image jako server -> prikaz se spusti s jeho navratovym kodem, bez varovani');
    ($rc, $out, $err) = $entry->({cwd => $baked{'obchod.web'}, env => {%server, PWE_PROFILE => undef}}, 'echo', 'bezi');
    is($out . $err, "bezi\n", 'entrypoint: web s databazi zapeceny v image bez PWE_PROFILE -> bez varovani');
    ($rc, $out, $err) = $entry->({cwd => $baked{'muj.web'}, env => {%server, FCGI_SOCKET_PATH => '/run/pwe/fcgi.sock'}}, 'echo', 'bezi');
    is($out . $err, "bezi\n", 'entrypoint: server na unix socketu -> bez varovani');
    ($rc, $out, $err) = $entry->({cwd => $app, env => {%server}}, 'echo', 'bezi');
    is($out . $err, "bezi\n", 'entrypoint: web namountovany do kontejneru jako server -> bez varovani');
    ($rc, $out, $err) = $entry->({cwd => $baked{'muj.web'}, env => {%server, PWE_PROFILE => 'mariadb'}}, 'sh', '-c', 'exit 4');
    is($rc, 4, 'entrypoint: web s neodpovidajicim profilem start neprerusi');
    like($err, qr/\A${warn}PWE_PROFILE=mariadb, ale conf\/mariadb\.conf neexistuje[^\n]*\n\z/, 'entrypoint: jedine varovani je o profilu (jeden radek)');

    # --- mimo adresar webu (bez conf/web.conf) jen spusti prikaz, PWE_PROFILE se nepouzije ---
    my $outside = "$base/mimo-web";
    make_path($outside);
    ($rc, $out, $err) = $entry->({cwd => $outside, env => {PWE_PROFILE => 'mariadb'}}, 'echo', 'jen', 'prikaz');
    is($rc, 0, 'entrypoint mimo adresar webu skoncil 0');
    is($out, "jen prikaz\n", 'entrypoint mimo adresar webu jen spusti prikaz');
    ($rc, $out, $err) = $entry->({cwd => $outside, env => {PWE_PROFILE => 'Neznamy'}}, 'echo', 'jen', 'prikaz');
    is($out . $err, "jen prikaz\n", 'entrypoint mimo adresar webu nevaruje ani pri neznamem PWE_PROFILE');
    opendir(my $dh, $outside) or die $!;
    my @left = grep { !/^\.\.?$/ } readdir($dh);
    closedir($dh);
    is(scalar(@left), 0, 'entrypoint mimo adresar webu nic nevytvari');
    ($rc, $out, $err) = $entry->({cwd => $outside, env => {%server, PWE_PROFILE => 'mariadb'}}, 'echo', 'jen', 'prikaz');
    is($out . $err, "jen prikaz\n", 'entrypoint mimo adresar webu nevaruje ani pri spusteni jako server');

    # --- web jen pro cteni (read-only root FS, mount :ro): chyby zapisu start neprerusi; varuje se jen
    #     tehdy, kdyz conf/database.conf profilu neodpovida. Adresar je mimo mount repozitare (/tmp
    #     kontejneru) a prikaz bezi bez prav roota - root by do adresare bez prava zapisu zapsal.
    my $tmp = File::Temp::tempdir('pwe-entrypoint-XXXXXX', TMPDIR => 1, CLEANUP => 1);
    my $ro  = "$tmp/ro.web";
    make_path("$ro/conf");
    foreach my $f (qw(web.conf mariadb.conf mysql.conf)) {
        open(my $c, '>', "$ro/conf/$f") or die $!; print $c "{};\n"; close($c);
    }
    symlink('mysql.conf', "$ro/conf/database.conf") or die $!;
    open(my $src, '<', $ENTRYPOINT_SRC) or die $!; my $sh = do { local $/; <$src> }; close($src);
    open(my $cp, '>', "$tmp/entrypoint.sh") or die $!; print $cp $sh; close($cp);
    chmod(0755, $tmp, "$tmp/entrypoint.sh");
    chmod(0555, $ro, "$ro/conf");
    my %ro = (cwd => $ro, script => "$tmp/entrypoint.sh", drop_root => 1);
    my ($rc_p) = run_cmd({cwd => $ro, drop_root => 1}, '/bin/sh', '-c', ': > conf/.zkouska');
  SKIP: {
        skip 'adresar bez prava zapisu je pro testovaciho uzivatele porad zapisovatelny (nelze zahodit prava roota)', 9 if ($rc_p == 0 or $rc_p == 124);
        ($rc, $out, $err) = $entry->({%ro, env => {PWE_PROFILE => 'mariadb'}}, 'sh', '-c', 'readlink conf/database.conf; exit 6');
        is($out, "mysql.conf\n", 'entrypoint: conf/ jen pro cteni -> symlink zustava a prikaz se spusti');
        is($rc, 6, 'entrypoint: chyba zapisu do conf/ start neprerusi');
        like($err, qr/\A${warn}conf\/database\.conf se nepodarilo nasmerovat na mariadb\.conf \(PWE_PROFILE=mariadb[^\n]*conf\/database\.conf ukazuje na mysql\.conf[^\n]*\n\z/, 'entrypoint: symlink nejde nastavit a profilu neodpovida -> jednoradkove varovani na stderr');
        ($rc, $out, $err) = $entry->({%ro, env => {PWE_PROFILE => 'mysql'}}, 'sh', '-c', 'readlink conf/database.conf; exit 6');
        is($out . $err, "mysql.conf\n", 'entrypoint: conf/ jen pro cteni, ale symlink profilu odpovida -> bez varovani');
        is($rc, 6, 'entrypoint: web jen pro cteni s odpovidajicim symlinkem start neprerusi');
        ok(!-e "$ro/ramdisk" && !-e "$ro/log", 'entrypoint: pracovni adresare v adresari jen pro cteni nevznikly a chyba se nehlasi (ohlasi ji engine)');
        opendir(my $cd, "$ro/conf") or die $!;
        is(join(' ', sort grep { !/^\.\.?$/ } readdir($cd)), 'database.conf mariadb.conf mysql.conf web.conf', 'entrypoint: v conf/ jen pro cteni nic nepribylo');
        closedir($cd);
        # ovladac se zjistuje i u webu jen pro cteni, kdyz symlink profilu odpovida
        ($rc, $out, $err) = $entry->({%ro, perl => 'missing', env => {PWE_PROFILE => 'mysql'}}, 'sh', '-c', 'readlink conf/database.conf; exit 6');
        is("$rc|$out", "6|mysql.conf\n", 'entrypoint: web jen pro cteni bez ovladace profilu -> prikaz se spusti');
        like($err, qr/\A${warn}PWE_PROFILE=mysql, ale image nema ovladac databaze DBD::mysql [^\n]*\n\z/, 'entrypoint: web jen pro cteni, symlink odpovida, ovladac chybi -> jednoradkove varovani');
    }
    chmod(0755, $ro, "$ro/conf");
}

# ---------------------------------------------------------------------------------------------
# Dockerfile zavislostnich image (docker/Dockerfile): stage base, mariadb, mysql, postgres, debugger = jen
# knihovny. Zadny stage neobsahuje kod enginu ani web (z kontextu se kopiruje jen entrypoint) a nenastavuje
# PWE_CONF_pwe_home ani PWE_PROFILE. Balicky
# zakladniho image (jen to, co potrebuje beh enginu a webu), ladici nastroje jen v image debugger.
# ---------------------------------------------------------------------------------------------
SKIP: {
    my $engine_df = slurp("$ROOT/docker/Dockerfile");
    skip 'docker/Dockerfile neni k dispozici', 1 unless (length($engine_df));
    my (@stages, %from, %body);
    foreach my $line (split(/\n/, dockerfile_instructions($engine_df))) {
        if ($line =~ /^FROM\s+(\S+)\s+AS\s+(\S+)$/i) {
            push(@stages, $2);
            $from{$2} = $1;
            $body{$2} = '';
        } elsif (@stages) {
            $body{$stages[-1]} .= "$line\n";
        }
    }
    # balicky instalovane v kazdem stage (apt-get install ... ;)
    my %pkg;
    foreach my $st (@stages) {
        $pkg{$st} = [map { split(' ', $_) } ($body{$st} =~ /apt-get install -y --no-install-recommends ([^;]*);/g)];
    }
    my $has_pkg = sub { my ($st, $name) = @_; return scalar(grep { $_ eq $name } @{$pkg{$st} || []}); };
    my @db      = qw(mariadb mysql postgres);

    is_deeply(\@stages, [qw(base mariadb mysql postgres debugger)], 'Dockerfile zavislostnich image: stage base, mariadb, mysql, postgres, debugger (kazdy = jeden image)');
    is($from{'base'}, '${UBUNTU_IMAGE}', 'Dockerfile zavislostnich image: base vychazi z image Ubuntu (jediny vnejsi zaklad)');
    is($from{$_}, 'base', "Dockerfile zavislostnich image: stage $_ vychazi z base") foreach (@db, 'debugger');

    is_deeply([sort @{$pkg{'base'}}], [sort qw(
        perl libcgi-pm-perl libcgi-fast-perl libtemplate-perl libclass-inspector-perl libjson-perl libjson-xs-perl libdbi-perl
        libmail-rfc822-address-perl cstocs liblwp-mediatypes-perl libio-socket-ssl-perl libnet-ssleay-perl libauthen-sasl-perl ca-certificates
        ruby-sass imagemagick tzdata
        libimage-magick-perl libcrypt-openssl-rsa-perl openssl liburi-perl libhtml-parser-perl
    )], 'Dockerfile zavislostnich image: base instaluje prave balicky pro beh enginu a webu (novy balicek = vedoma zmena tohoto seznamu)');
    ok($has_pkg->('base', 'tzdata'), 'Dockerfile zavislostnich image: base ma tzdata (bez nej nema promenna TZ ucinek)');
    like($body{'base'}, qr{\btest -f /usr/share/zoneinfo/Europe/Prague;}, 'Dockerfile zavislostnich image: build base overuje databazi casovych pasem (Europe/Prague)');
    unlike(join('', values %body), qr{^ENV .*\bTZ=}m, 'Dockerfile zavislostnich image: zadny stage nenastavuje TZ (vychozi pasmo zustava UTC, meni se promennou TZ za behu)');
    ok(!(grep { $has_pkg->('base', $_) } qw(libwww-perl liblwp-protocol-https-perl libdata-uuid-perl libdata-guid-perl libcrypt-openssl-x509-perl)), 'Dockerfile zavislostnich image: base nema knihovny, ktere engine ani weby nepouzivaji (LWP, Data::UUID, Data::GUID, Crypt::OpenSSL::X509)');
    ok($has_pkg->('base', 'liblwp-mediatypes-perl'), 'Dockerfile zavislostnich image: LWP::MediaTypes (Libs::Send) zustava ze samostatneho balicku');
    ok(!(grep { /^libdbd-/ } @{$pkg{'base'}}), 'Dockerfile zavislostnich image: base nema zadny databazovy ovladac');
    ok($has_pkg->('debugger', 'curl'), 'Dockerfile zavislostnich image: curl je v image debugger');
    ok(!(grep { $has_pkg->($_, 'curl') } grep { $_ ne 'debugger' } @stages), 'Dockerfile zavislostnich image: curl neni v zadnem jinem image nez debugger');
    is_deeply([sort @{$pkg{'mariadb'}}],  [qw(libdbd-mariadb-perl libdbd-mysql-perl)], 'Dockerfile zavislostnich image: stage mariadb instaluje prave DBD::mysql a DBD::MariaDB');
    is_deeply([sort @{$pkg{'mysql'}}],    ['libdbd-mysql-perl'],                        'Dockerfile zavislostnich image: stage mysql instaluje prave DBD::mysql');
    is_deeply([sort @{$pkg{'postgres'}}], ['libdbd-pg-perl'],                           'Dockerfile zavislostnich image: stage postgres instaluje prave DBD::Pg');
    ok(!(grep { !$has_pkg->('debugger', $_) } qw(libdbd-mysql-perl libdbd-mariadb-perl libdbd-pg-perl cpanminus)), 'Dockerfile zavislostnich image: debugger ma vsechny tri ovladace a cpanm');
    like($body{'debugger'}, qr{^ENV PERL_CPANM_OPT="--from https://www\.cpan\.org/"$}m, 'Dockerfile zavislostnich image: cpanm v image debugger stahuje jen pres HTTPS (PERL_CPANM_OPT)');
    like($body{'base'}, qr{^COPY --chmod=0755 docker/entrypoint\.sh /usr/local/bin/entrypoint\.sh$}m, 'Dockerfile zavislostnich image: base instaluje docker/entrypoint.sh jako spustitelny');
    like($body{'base'}, qr{^ENTRYPOINT \["/usr/local/bin/entrypoint\.sh"\]$}m, 'Dockerfile zavislostnich image: base nastavuje ENTRYPOINT');
    like($body{'base'}, qr{^ENV PWE_CONF_pwe_core=/PWE$}m, 'Dockerfile zavislostnich image: base nastavuje PWE_CONF_pwe_core=/PWE (koren enginu z mountu nebo z image webu)');
    like($body{'base'}, qr{^CMD \["perl", "/PWE/pwe\.fcgi"\]$}m, 'Dockerfile zavislostnich image: base nastavuje CMD perl /PWE/pwe.fcgi');
    ok(!(grep { $body{$_} =~ /^(?:ENTRYPOINT|CMD|WORKDIR)\b/m } grep { $_ ne 'base' } @stages), 'Dockerfile zavislostnich image: odvozene stage ENTRYPOINT, CMD ani WORKDIR neprepisuji (dedi je z base)');
    like($engine_df, qr/^ARG UBUNTU_IMAGE=[a-z0-9][a-z0-9._\/-]*:[A-Za-z0-9_][A-Za-z0-9_.-]*$/m, 'Dockerfile zavislostnich image: zakladni image Ubuntu je pripnuty argumentem UBUNTU_IMAGE tvaru <image>:<tag>');

    # --- zadny kod enginu a zadny web: z kontextu se kopiruje jen entrypoint ---
    my @copies = map { my $st = $_; map { "$st: $_" } ($body{$st} =~ /^(COPY [^\n]*)$/mg) } @stages;
    is_deeply(\@copies, ['base: COPY --chmod=0755 docker/entrypoint.sh /usr/local/bin/entrypoint.sh'], 'Dockerfile zavislostnich image: jedina instrukce COPY v celem souboru je entrypoint (zadny kod enginu, zadny web, zadne COPY --from)');
    unlike($engine_df =~ s/^\s*#.*\n//mgr, qr{^ADD\b}m, 'Dockerfile zavislostnich image: zadna instrukce ADD');
    foreach my $st (@stages) {
        my @run = $body{$st} =~ /^(RUN [^\n]*)$/mg;
        ok(@run == 1 && $run[0] =~ /^RUN set -eux; export DEBIAN_FRONTEND=noninteractive; apt-get update; apt-get install / && $run[0] !~ /--mount\b/,
            "Dockerfile zavislostnich image: stage $st ma jediny RUN (instalace balicku) bez --mount - z kontextu sestaveni se krome entrypointu nic nebere") or diag(join("\n", @run));
    }
    foreach my $st (@stages) {
        unlike($body{$st}, qr{PWE_CONF_pwe_home|PWE_PROFILE|PWE_VERSION}, "Dockerfile zavislostnich image: stage $st je bez ENV webu (PWE_CONF_pwe_home, PWE_PROFILE) a bez verze enginu");
        like($body{$st}, qr{^LABEL .*\borg\.opencontainers\.image\.title="pwe-\Q$st\E"(?: |$)}m, "Dockerfile zavislostnich image: stage $st - popisek title pwe-$st");
        like($body{$st}, qr{^LABEL .*\borg\.opencontainers\.image\.description="[^"]*\bbez kodu enginu\b[^"]*"(?: |$)}m, "Dockerfile zavislostnich image: stage $st - popisek description rika, ze image je bez kodu enginu");
    }
    foreach my $st (@db) {
        my @ins = split(/\n/, $body{$st});
        ok(@ins == 2 && $ins[0] =~ /^RUN [^\n]*apt-get install/ && $ins[1] =~ /^LABEL /, "Dockerfile zavislostnich image: stage $st = jen instalace ovladace a popisky (nic dalsiho)") or diag($body{$st});
    }
    is_deeply([map { $_ =~ /^ENV (\S+?)=/ ? $1 : () } split(/\n/, join('', map { $body{$_} } @stages))], [qw(PWE_CONF_pwe_core PERL_CPANM_OPT)], 'Dockerfile zavislostnich image: jedine ENV jsou PWE_CONF_pwe_core (base) a PERL_CPANM_OPT (debugger)');
    like($body{'base'}, qr{^LABEL .*\borg\.opencontainers\.image\.version=""(?: |$)}m, 'Dockerfile zavislostnich image: base popisek version vyprazdni (verze image Ubuntu o PWE nic nerika; verzi enginu nesou jen image s enginem)');
    unlike(join('', values %body), qr{org\.opencontainers\.image\.version="[^"]|org\.opencontainers\.image\.revision|org\.opencontainers\.image\.created="[^"]}, 'Dockerfile zavislostnich image: verzi enginu, commit ani cas buildu zadny stage nenastavuje (digest se meni jen se zavislostmi; tyto popisky doplnuje docker-bake.hcl image vzorovych webu)');
}

# ---------------------------------------------------------------------------------------------
# kontext sestaveni zavislostnich image: jen vstupni skript, zadny kod enginu
# ---------------------------------------------------------------------------------------------
SKIP: {
    my $ignore = slurp("$ROOT/.dockerignore");
    skip '.dockerignore neni k dispozici', 1 unless (length($ignore));
    is_deeply([grep { length($_) and $_ !~ /^\s*#/ } split(/\n/, $ignore)], ['*', '!docker/entrypoint.sh'], '.dockerignore: do kontextu jde jen docker/entrypoint.sh');
}

remove_tree($base);
done_testing();
