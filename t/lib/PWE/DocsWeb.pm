package PWE::DocsWeb;

=head1 NAME

PWE::DocsWeb - web sestaveny z dokumentace a jeho overeni

=head1 POPIS

    Dokumentace (soubory Markdown v docs/) obsahuje uplne priklady webu. Blok, ktery do webu patri, uvadi
    radek s komentarem HTML tesne nad nim (na GitHubu neni videt):

      <!-- pwe-web: <web> | zaklad <web2> -->    web zacina jako kopie webu <web2> (jen prvni krok webu)
      <!-- pwe-web: <web> | soubor <cesta> -->    blok s uplnym obsahem souboru webu
      <!-- pwe-web: <web> | uprava <cesta> -->    blok ```diff: zmena existujiciho souboru webu
      <!-- pwe-web: <web> | overeni -->           tabulka requestu a ocekavanych odpovedi

    <web> je nazev webu (napr. ukazky.web), <cesta> cesta souboru v adresari webu. Kroky se provadeji
    v poradi souboru (podle jmena) a v poradi, v jakem jsou v souboru. Znacka uvnitr bloku kodu (```) se
    necte - tak se v dokumentaci ukazuje zapis znacky samotne. Z bloku web sestavuje test
    t/54-docs-web.t - co je v dokumentaci, tedy bezi.

    Blok "uprava": radky zacinaji mezerou (beze zmeny), minusem (odebrat) nebo plusem (pridat), prazdny
    radek je prazdny radek beze zmeny, radek "@@" oddeluje dalsi misto v souboru. Radky beze zmeny
    a odebirane radky jednoho mista musi byt v souboru prave jednou, jinak sestaveni skonci chybou.

    Tabulka "overeni" ma sloupce Request | Stav | Odpoved obsahuje | Odpoved neobsahuje (posledni je
    nepovinny). Request je v obracenych apostrofech: query string (metoda GET), nebo "POST <telo>"; text
    "bez tokenu" za nim znamena POST bez tokenu proti CSRF, "novy navstevnik" request bez cookie session.
    Ocekavane a zakazane useky odpovedi jsou take v obracenych apostrofech (vic useku v jedne bunce =
    vsechny) a hledaji se v cele odpovedi vcetne hlavicek. Radky jedne tabulky jsou requesty jednoho
    navstevnika (jedna cookie session, token proti CSRF z posledni stranky).

=cut

use strict;
use warnings;
use File::Path qw(remove_tree);
use PWE::TestCgi qw(core_root write_file run_cgi parse_response);

my $MARK = qr/\A<!--\s*pwe-web:\s*(\S+)\s*\|\s*(\S+)(?:\s+(\S+))?\s*-->\s*\z/;

=head2 B<[Public] doc_files()>

    Vraci serazeny seznam souboru dokumentace (docs/*.md a docs/*/*.md).

=cut

sub doc_files {
    my $docs = core_root() . '/docs';
    return sort(glob("$docs/*.md"), glob("$docs/*/*.md"));
}

=head2 B<[Public] scan(@soubory)>

    Precte soubory Markdown a vrati seznam kroku v poradi, v jakem jsou zapsane. Krok je hash:
    web, kind (zaklad | soubor | uprava | overeni), path (cesta souboru, u zaklad nazev webu), text (obsah bloku),
    rows (radky tabulky u overeni), file, line. Chybne zapsana znacka konci pres die.

=cut

sub scan {
    my (@files) = @_;
    my @steps;
    foreach my $file (@files) {
        open(my $fh, '<', $file) or die "DocsWeb: nelze cist $file: $!\n";
        my @lines = <$fh>;
        close($fh);
        chomp(@lines);
        s/\r\z// foreach (@lines);
        my $fence;    # ohraniceni bloku kodu, ve kterem cteni prave je (znacka uvnitr bloku je jen ukazka zapisu)
        for (my $i = 0; $i < @lines; $i++) {
            if (defined($fence)) { undef($fence) if ($lines[$i] =~ /\A\Q$fence\E`*\s*\z/); next; }
            if ($lines[$i] =~ /\A(`{3,})/) { $fence = $1; next; }
            next unless ($lines[$i] =~ /pwe-web:/ and $lines[$i] =~ /\A<!--/);
            my $where = "$file:" . ($i + 1);
            my ($web, $kind, $path) = $lines[$i] =~ $MARK or die "DocsWeb: $where: nesrozumitelna znacka pwe-web\n";
            die "DocsWeb: $where: nazev webu '$web'\n" unless ($web =~ /\A[A-Za-z0-9][A-Za-z0-9._-]*\z/);
            my %step = (web => $web, kind => $kind, file => $file, line => $i + 1);
            if ($kind eq 'overeni') {
                die "DocsWeb: $where: znacka overeni nema argument\n" if (defined($path));
                my @rows;
                my $j = $i + 1;
                while ($j < @lines and $lines[$j] =~ /\A\|/) { push(@rows, {text => $lines[$j], line => $j + 1}); $j++; }
                die "DocsWeb: $where: za znackou overeni chybi tabulka\n" if (@rows < 3 or $rows[1]->{'text'} !~ /\A\|[\s:|-]+\|\s*\z/);
                splice(@rows, 0, 2);
                $step{'rows'} = [map { _row($_, $file) } @rows];
                $i = $j - 1;
            }
            elsif ($kind eq 'zaklad') {
                die "DocsWeb: $where: znacka zaklad potrebuje nazev jineho webu\n" unless (defined($path) and $path ne $web);
                die "DocsWeb: $where: zaklad musi byt prvni krok webu $web\n" if (grep { $_->{'web'} eq $web } @steps);
                $step{'path'} = $path;
            }
            elsif ($kind eq 'soubor' or $kind eq 'uprava') {
                die "DocsWeb: $where: chybi cesta souboru\n" unless (defined($path));
                die "DocsWeb: $where: cesta '$path' (jen relativni cesta v adresari webu)\n"
                    unless ($path =~ m{\A[A-Za-z0-9_.][A-Za-z0-9_.-]*(?:/[A-Za-z0-9_.][A-Za-z0-9_.-]*)*\z} and $path !~ m{(?:\A|/)\.\.?(?:/|\z)});
                $step{'path'} = $path;
                my ($fence) = (defined($lines[$i + 1]) ? $lines[$i + 1] : '') =~ /\A(`{3,})[\w-]*\s*\z/
                    or die "DocsWeb: $where: za znackou $kind musi hned nasledovat blok kodu (```)\n";
                my $j = $i + 2;
                my @body;
                while ($j < @lines and $lines[$j] ne $fence) { push(@body, $lines[$j]); $j++; }
                die "DocsWeb: $where: blok kodu neni ukonceny\n" if ($j >= @lines);
                $step{'text'} = join('', map { "$_\n" } @body);
                $i = $j;
            }
            else { die "DocsWeb: $where: neznamy druh bloku '$kind' (zaklad | soubor | uprava | overeni)\n"; }
            push(@steps, \%step);
        }
    }
    return @steps;
}

=head2 B<[Private] _row($radek,$soubor)>

    Rozlozi radek tabulky overeni na { method, request, notoken, fresh, status, has, hasnt, where }.

=cut

sub _row {
    my ($row, $file) = @_;
    my $where = "$file:$row->{'line'}";
    (my $text = $row->{'text'}) =~ s/\A\|\s*|\s*\|\s*\z//g;
    my @cells = map { (my $c = $_) =~ s/\\\|/|/g; $c =~ s/\A\s+|\s+\z//g; $c } split(/(?<!\\)\|/, $text, -1);
    die "DocsWeb: $where: radek overeni ma mit 3 nebo 4 sloupce\n" unless (@cells == 3 or @cells == 4);
    my ($request, $note) = $cells[0] =~ /\A`([^`]+)`(.*)\z/ or die "DocsWeb: $where: request ma byt v obracenych apostrofech\n";
    my $method = ($request =~ s/\APOST\s+// ? 'POST' : 'GET');
    $request =~ s/\AGET\s+//;
    die "DocsWeb: $where: stav '$cells[1]'\n" unless ($cells[1] =~ /\A[1-5][0-9]{2}\z/);
    # poznamky za requestem; "novy navstevnik" smi byt v dokumentaci s diakritikou (bajty UTF-8)
    my $notoken = ($note =~ s/bez tokenu// ? 1 : 0);
    my $fresh   = ($note =~ s/nov\S+ n\S+vn\S+k// ? 1 : 0);
    die "DocsWeb: $where: poznamka u requestu '$cells[0]' (bez tokenu | novy navstevnik)\n" unless ($note =~ /\A[\s,]*\z/);
    return {
        method  => $method,
        request => $request,
        notoken => $notoken,
        fresh   => $fresh,
        status  => $cells[1],
        has     => [$cells[2] =~ /`([^`]+)`/g],
        hasnt   => [(defined($cells[3]) ? $cells[3] : '') =~ /`([^`]+)`/g],
        where   => $where,
    };
}

=head2 B<[Public] webs(@kroky)>

    Vraci nazvy webu, ktere dokumentace obsahuje, v poradi prvniho vyskytu.

=cut

sub webs {
    my (@steps) = @_;
    my %seen;
    return grep { !$seen{$_}++ } map { $_->{'web'} } @steps;
}

=head2 B<[Public] build(web =E<gt> $nazev, dir =E<gt> $adresar, steps =E<gt> \@kroky, ...)>

    Sestavi web $nazev do adresare $adresar (nesmi existovat) z kroku zaklad, soubor a uprava. Volby:
    log = funkce volana s popisem kazdeho kroku, db = databaze (mariadb | mysql | postgres, vychozi mariadb),
    na jejiz konfiguraci ukaze conf/database.conf webu s databazi (za behu to dela vstupni skript image).
    Chyba (web bez zakladu, uprava, ktera na soubor nesedi) konci pres die s mistem v dokumentaci.

=cut

sub build {
    my (%o) = @_;
    my ($web, $dir) = ($o{'web'}, $o{'dir'});
    my $log = $o{'log'} || sub { };
    my $db  = $o{'db'} || 'mariadb';
    $dir =~ s{/+\z}{};
    die "DocsWeb: adresar $dir uz existuje\n" if (-e $dir);
    my @steps = _steps_of($web, $o{'steps'});
    die "DocsWeb: dokumentace nema zadny krok webu $web\n" unless (@steps);
    foreach my $s (@steps) {
        my $file = "$dir/$s->{'path'}";
        $log->("$s->{'kind'} $s->{'path'}");
        if ($s->{'kind'} eq 'soubor') { write_file($file, $s->{'text'}); next; }
        my $where = "$s->{'file'}:$s->{'line'}";
        open(my $fh, '<', $file) or die "DocsWeb: $where: uprava souboru $s->{'path'}, ktery ve webu neni\n";
        my $content = do { local $/; <$fh> };
        close($fh);
        write_file($file, apply_diff($content, $s->{'text'}, $where));
    }
    if (-f "$dir/conf/$db.conf") {
        symlink("$db.conf", "$dir/conf/database.conf") or die "DocsWeb: conf/database.conf: $!\n";
    }
    return scalar(@steps);
}

=head2 B<[Private] _steps_of($web,\@kroky,@odvozene)>

    Vraci kroky sestaveni webu (soubor, uprava); krok zaklad nahradi kroky webu, ze ktereho web vychazi.

=cut

sub _steps_of {
    my ($web, $all, @derived) = @_;
    my @steps;
    foreach my $s (grep { $_->{'web'} eq $web and $_->{'kind'} ne 'overeni' } @{$all}) {
        if ($s->{'kind'} ne 'zaklad') { push(@steps, $s); next; }
        my $where = "$s->{'file'}:$s->{'line'}";
        die "DocsWeb: $where: weby $web a $s->{'path'} vychazeji jeden z druheho\n" if (grep { $_ eq $s->{'path'} } $web, @derived);
        my @base = _steps_of($s->{'path'}, $all, $web, @derived) or die "DocsWeb: $where: dokumentace nema web $s->{'path'}\n";
        push(@steps, @base);
    }
    return @steps;
}

=head2 B<[Public] apply_diff($obsah,$uprava,$misto)>

    Provede upravu (text bloku ```diff) nad obsahem souboru a vrati novy obsah. Kazde misto upravy
    (oddelene radkem "@@") se v obsahu hleda jako souvisly usek radku beze zmeny a odebiranych radku;
    musi tam byt prave jednou.

=cut

sub apply_diff {
    my ($content, $diff, $where) = @_;
    my @hunks = ([]);
    foreach my $line (split(/\n/, $diff, -1)) {
        if ($line =~ /\A\@\@/) { push(@hunks, []); next; }
        push(@{$hunks[-1]}, $line);
    }
    pop(@{$hunks[-1]}) if (@{$hunks[-1]} and $hunks[-1]->[-1] eq '');    # konec bloku
    my $n = 0;
    foreach my $h (grep { scalar(@{$_}) } @hunks) {
        $n++;
        my ($old, $new, $changed) = ('', '', 0);
        foreach my $line (@{$h}) {
            if    ($line eq '')          { $old .= "\n"; $new .= "\n"; }
            elsif ($line =~ /\A (.*)\z/s)  { $old .= "$1\n"; $new .= "$1\n"; }
            elsif ($line =~ /\A-(.*)\z/s)  { $old .= "$1\n"; $changed++; }
            elsif ($line =~ /\A\+(.*)\z/s) { $new .= "$1\n"; $changed++; }
            else { die "DocsWeb: $where: radek upravy musi zacinat mezerou, minusem nebo plusem: $line\n"; }
        }
        die "DocsWeb: $where: $n. misto upravy nic nemeni\n" unless ($changed);
        die "DocsWeb: $where: $n. misto upravy nema zadny radek, podle ktereho by se v souboru naslo\n" unless (length($old));
        my $count = () = $content =~ /\Q$old\E/g;
        die "DocsWeb: $where: $n. misto upravy je v souboru ${count}x (ma byt prave jednou):\n$old" unless ($count == 1);
        $content =~ s/\Q$old\E/$new/;
    }
    die "DocsWeb: $where: uprava je prazdna\n" unless ($n);
    return $content;
}

=head2 B<[Public] verify(web =E<gt> $nazev, dir =E<gt> $adresar, steps =E<gt> \@kroky, ...)>

    Provede tabulky overeni webu nad sestavenym webem (engine jako jednorazove CGI, PWE::TestCgi::run_cgi)
    a vrati seznam vysledku { ok, name, diag } - jeden za kazdy radek tabulky. Krome stavu a useku
    odpovedi hlida, ze engine nezalogoval chybu ([E]); u ocekavaneho stavu 5xx se log nekontroluje.
    Volby: env = dalsi promenne prostredi requestu (napr. PWE_CONF_dbi_db1_host). Pocitadla sluzby
    Throttle v souborech (ramdisk/throttle) pred overenim maze, aby vysledek nezavisel na predchozim behu.

=cut

sub verify {
    my (%o) = @_;
    my ($web, $dir) = ($o{'web'}, $o{'dir'});
    $dir =~ s{/+\z}{};
    my %env = %{$o{'env'} || {}};
    remove_tree("$dir/ramdisk/throttle");
    my @results;
    my $table = 0;
    foreach my $s (grep { $_->{'web'} eq $web and $_->{'kind'} eq 'overeni' } @{$o{'steps'}}) {
        $table++;
        my ($cookie, $token) = (undef, '');
        my $addr = '198.51.100.' . (($table - 1) % 250 + 1);    # kazda tabulka = jiny navstevnik (limity podle IP)
        foreach my $row (@{$s->{'rows'}}) {
            ($cookie, $token) = (undef, '') if ($row->{'fresh'});
            my %r = (loglevel => 2, env => {REMOTE_ADDR => $addr, %env}, (defined($cookie) ? (cookie => $cookie) : ()));
            if ($row->{'method'} eq 'POST') {
                $r{'query'} = '';
                $r{'post'}  = $row->{'request'} . ($row->{'notoken'} ? '' : "&csrf_token=$token");
            }
            else { $r{'query'} = $row->{'request'}; }
            my ($out, $err) = run_cgi($dir, %r);
            my $res = parse_response($out);
            my ($head) = split(/\r?\n\r?\n/, $out, 2);
            foreach my $line (grep { /^Set-Cookie:/i } split(/\r?\n/, (defined($head) ? $head : ''))) {
                $cookie = $1 if ($line =~ /^Set-Cookie:\s*([^;=]+=[^;]+)/i);
            }
            $token = $1 if ($res->{'body'} =~ /<meta name="csrf-token" content="([^"]*)"/);
            my @bad;
            push(@bad, "stav $res->{'status'}, ocekavan $row->{'status'}") unless ($res->{'status'} == $row->{'status'});
            push(@bad, map { "v odpovedi chybi: $_" } grep { index($out, $_) < 0 } @{$row->{'has'}});
            push(@bad, map { "v odpovedi je: $_" } grep { index($out, $_) >= 0 } @{$row->{'hasnt'}});
            push(@bad, 'engine zalogoval chybu: ' . join(' | ', grep { /\[E\]/ } split(/\n/, $err))) if ($row->{'status'} < 500 and $err =~ /\[E\]/);
            push(@results, {
                ok   => (@bad ? 0 : 1),
                name => "$row->{'method'} $row->{'request'} -> $row->{'status'} ($row->{'where'})",
                diag => join("\n", @bad),
            });
        }
    }
    return @results;
}

1;
