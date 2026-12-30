package Libs::Format;

=head1 NAME

Libs::Format - formatovani cisel, meny a data podle jazyka, mnozna cisla a strankovani

=cut

use strict;

=head1 DESCRIPTION

    Funkce (ne metody) bez zavislosti na enginu. Kod webu je vola pres $WEB (formatNumber,
    formatMoney, formatDate, plural, paginate) a pres filtry sablon number, money a date -
    ty doplni jazyk requestu a nastaveni z conf http.locale.

    Retezce jsou bajty UTF-8 jako vsude v enginu. Vystup funkci number, money a date obsahuje
    jen cislice, oddelovace a texty z tabulky zvyklosti (ne vstupni hodnotu), takze je bezpecny
    i bez filtru html; hodnotu, kterou nejde prevest, vraci jako prazdny retezec.

=cut

my $NBSP = "\xc2\xa0";    # nedelitelna mezera

# Zvyklosti podle kodu jazyka (cs, sk, en, de). Klice:
#   decimal, thousands   oddelovac desetinnych mist a tisicu
#   date, datetime, time formaty data (znacky viz date())
#   months, months_short nazvy mesicu pro %B a %b
#   currency             vzor pro menu { KOD => "%s Kc" }, %s = castka
our %LOCALE = (
    'cs' => {
        'decimal'   => ',',
        'thousands' => $NBSP,
        'date'      => '%-d. %-m. %Y',
        'datetime'  => '%-d. %-m. %Y %H:%M',
        'time'      => '%H:%M',
        'months'    => ['ledna', "\xc3\xbanora", "b\xc5\x99ezna", 'dubna', "kv\xc4\x9btna", "\xc4\x8dervna", "\xc4\x8dervence", 'srpna', "z\xc3\xa1\xc5\x99\xc3\xad", "\xc5\x99\xc3\xadjna", 'listopadu', 'prosince'],
        'currency'  => {'CZK' => "%s${NBSP}K\xc4\x8d", 'EUR' => "%s${NBSP}\xe2\x82\xac", 'USD' => "%s${NBSP}\$", 'GBP' => "%s${NBSP}\xc2\xa3"},
    },
    'sk' => {
        'decimal'   => ',',
        'thousands' => $NBSP,
        'date'      => '%-d. %-m. %Y',
        'datetime'  => '%-d. %-m. %Y %H:%M',
        'time'      => '%H:%M',
        'months'    => ["janu\xc3\xa1ra", "febru\xc3\xa1ra", 'marca', "apr\xc3\xadla", "m\xc3\xa1ja", "j\xc3\xbana", "j\xc3\xbala", 'augusta', 'septembra', "okt\xc3\xb3bra", 'novembra', 'decembra'],
        'currency'  => {'CZK' => "%s${NBSP}K\xc4\x8d", 'EUR' => "%s${NBSP}\xe2\x82\xac", 'USD' => "%s${NBSP}\$", 'GBP' => "%s${NBSP}\xc2\xa3"},
    },
    'en' => {
        'decimal'      => '.',
        'thousands'    => ',',
        'date'         => '%-d %B %Y',
        'datetime'     => '%-d %B %Y %H:%M',
        'time'         => '%H:%M',
        'months'       => [qw(January February March April May June July August September October November December)],
        'months_short' => [qw(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec)],
        'currency'     => {'CZK' => "CZK${NBSP}%s", 'EUR' => "\xe2\x82\xac%s", 'USD' => "\$%s", 'GBP' => "\xc2\xa3%s"},
    },
    'de' => {
        'decimal'      => ',',
        'thousands'    => '.',
        'date'         => '%d.%m.%Y',
        'datetime'     => '%d.%m.%Y %H:%M',
        'time'         => '%H:%M',
        'months'       => ['Januar', 'Februar', "M\xc3\xa4rz", 'April', 'Mai', 'Juni', 'Juli', 'August', 'September', 'Oktober', 'November', 'Dezember'],
        'months_short' => ['Jan', 'Feb', "M\xc3\xa4r", 'Apr', 'Mai', 'Jun', 'Jul', 'Aug', 'Sep', 'Okt', 'Nov', 'Dez'],
        'currency'     => {'CZK' => "%s${NBSP}CZK", 'EUR' => "%s${NBSP}\xe2\x82\xac", 'USD' => "%s${NBSP}\$", 'GBP' => "%s${NBSP}\xc2\xa3"},
    },
);

# Texty ovladacich prvku strankovani (templates/pagination.html) podle kodu jazyka.
our %PAGER_LABELS = (
    'cs' => {'nav' => "Str\xc3\xa1nkov\xc3\xa1n\xc3\xad", 'prev' => "P\xc5\x99edchoz\xc3\xad", 'next' => "Dal\xc5\xa1\xc3\xad", 'page' => "Strana"},
    'sk' => {'nav' => "Str\xc3\xa1nkovanie", 'prev' => "Predch\xc3\xa1dzaj\xc3\xbaca", 'next' => "\xc4\x8eal\xc5\xa1ia", 'page' => "Strana"},
    'en' => {'nav' => 'Pagination', 'prev' => 'Previous', 'next' => 'Next', 'page' => 'Page'},
    'de' => {'nav' => 'Seitennavigation', 'prev' => "Zur\xc3\xbcck", 'next' => 'Weiter', 'page' => 'Seite'},
);

=head2 B<[Public] locale($kod,$zmeny)>

    Vraci zvyklosti (hash, kopie) pro kod jazyka ("cs", "en-GB" = "en"); neznamy kod dostane
    zvyklosti "en". $zmeny (hash z conf http.locale pro tento jazyk) vestavene hodnoty doplni
    a prepise; vzory men se slucuji po kodech meny.

=cut

sub locale {
    my ($code, $override) = @_;

    $code = ((defined($code) and !ref($code) and $code =~ /\A([A-Za-z]{2})/) ? lc($1) : 'en');
    my $base = ($LOCALE{$code} || $LOCALE{'en'});

    my %loc = (%{$base}, 'code' => $code, 'currency' => {%{$base->{'currency'}}});
    if (ref($override) eq 'HASH') {
        foreach my $key (keys %{$override}) {
            if ($key eq 'currency') {
                %{$loc{'currency'}} = (%{$loc{'currency'}}, %{$override->{$key}}) if (ref($override->{$key}) eq 'HASH');
            } elsif ($key eq 'months' or $key eq 'months_short') {
                $loc{$key} = $override->{$key} if (ref($override->{$key}) eq 'ARRAY' and @{$override->{$key}} == 12);
            } elsif (defined($override->{$key}) and !ref($override->{$key})) {
                $loc{$key} = $override->{$key};
            }
        }
    }
    return \%loc;
}

=head2 B<[Public] number($hodnota,$mist,$zvyklosti)>

    Cislo s oddelovaci podle zvyklosti: number(1234.5, 2) = "1 234,50" (cs) nebo "1,234.50" (en).
    $mist = pocet desetinnych mist (0-10); bez nej tolik, kolik hodnota ma (nejvys 6). Zaokrouhluje
    od poloviny nahoru v desitkove soustave (2.5 -> 3, 1.005 na 2 mista -> 1.01). Hodnota smi byt
    cislo i retezec z databaze ("1234.50") nebo z formulare ("1234,5"); prazdna hodnota a text,
    ktery cislo neni, daji prazdny retezec.

=cut

sub number {
    my ($value, $decimals, $loc) = @_;

    my $plain = _decimal($value);
    return '' unless (defined($plain));
    $loc = locale() unless (ref($loc) eq 'HASH');

    unless (defined($decimals) and !ref($decimals) and $decimals =~ /\A[0-9]{1,2}\z/) {
        my ($frac) = ($plain =~ /\.([0-9]*?)0*\z/);
        $decimals = (defined($frac) ? length($frac) : 0);
        $decimals = 6 if ($decimals > 6);
    }
    $decimals = 10 if ($decimals > 10);

    my ($sign, $int, $frac) = _round($plain, $decimals);
    my $sep = (defined($loc->{'thousands'}) ? $loc->{'thousands'} : '');
    1 while (length($sep) and $sep !~ /[0-9]/ and $int =~ s/\A([0-9]+)([0-9]{3})(?![0-9])/$1$sep$2/);

    return $sign . $int . ($decimals ? (defined($loc->{'decimal'}) ? $loc->{'decimal'} : '.') . $frac : '');
}

=head2 B<[Public] money($castka,$mena,$zvyklosti,$mist)>

    Castka se symbolem meny: money(1234.5, 'CZK') = "1 234,50 Kc" (cs, s diakritikou a nedelitelnou
    mezerou), "CZK 1,234.50" (en). $mist = pocet desetinnych mist (vychozi 2). Mena bez vzoru
    ve zvyklostech se pripise kodem za castku; bez meny vraci jen cislo. Neplatna castka da
    prazdny retezec.

=cut

sub money {
    my ($value, $currency, $loc, $decimals) = @_;

    $loc      = locale() unless (ref($loc) eq 'HASH');
    $decimals = 2        unless (defined($decimals) and !ref($decimals) and $decimals =~ /\A[0-9]{1,2}\z/);

    my $amount = number($value, $decimals, $loc);
    return '' unless (length($amount));
    return $amount unless (defined($currency) and !ref($currency) and $currency =~ /\A[A-Za-z]{3}\z/);

    $currency = uc($currency);
    my $pattern = $loc->{'currency'}->{$currency};
    $pattern = "%s$NBSP$currency" unless (defined($pattern) and !ref($pattern) and $pattern =~ /%s/);
    $pattern =~ s/%s/$amount/;
    return $pattern;
}

=head2 B<[Public] date($hodnota,$format,$zvyklosti)>

    Datum a cas podle zvyklosti. $hodnota je epocha (cele cislo; prevadi se v casovem pasmu
    procesu), nebo "RRRR-MM-DD", "RRRR-MM-DD HH:MM[:SS]" (i s "T") z databaze - ta se vypise tak,
    jak je ulozena, bez prevodu pasma - nebo jen cas "HH:MM[:SS]". $format je 'date' (vychozi),
    'datetime', 'time', nebo vlastni vzor se znackami %d %m %Y %y %H %M %S (dve cislice), %-d %-m
    %-H (bez uvodni nuly), %B a %b (nazev mesice a jeho zkratka), %% (procento).

    Prazdna hodnota, nulove datum (0000-00-00) a text, ktery datum neni, daji prazdny retezec.

=cut

sub date {
    my ($value, $format, $loc) = @_;

    return '' unless (defined($value) and !ref($value) and length($value));
    $loc = locale() unless (ref($loc) eq 'HASH');

    my ($y, $mo, $d, $h, $mi, $s);
    my $time_only = 0;
    if ($value =~ /\A[0-9]{1,12}\z/) {
        my @t = localtime($value);
        ($y, $mo, $d, $h, $mi, $s) = ($t[5] + 1900, $t[4] + 1, $t[3], $t[2], $t[1], $t[0]);
    } elsif ($value =~ /\A\s*([0-9]{4})-([0-9]{1,2})-([0-9]{1,2})(?:[ T]([0-9]{1,2}):([0-9]{2})(?::([0-9]{2}))?(?:\.[0-9]+)?)?\s*(?:Z|[+-][0-9]{2}(?::?[0-9]{2})?)?\s*\z/) {
        ($y, $mo, $d, $h, $mi, $s) = ($1, $2, $3, $4 || 0, $5 || 0, $6 || 0);
    } elsif ($value =~ /\A\s*([0-9]{1,2}):([0-9]{2})(?::([0-9]{2}))?\s*\z/) {
        ($y, $mo, $d, $h, $mi, $s) = (0, 1, 1, $1, $2, $3 || 0);
        $time_only = 1;
    } else {
        return '';
    }

    return '' if (!$time_only and ($y == 0 or $mo < 1 or $mo > 12 or $d < 1 or $d > 31));
    return '' if ($h > 23 or $mi > 59 or $s > 60);

    $format = ($time_only ? 'time' : 'date') unless (defined($format) and !ref($format) and length($format));
    $format = $loc->{$format} if ($format =~ /\A(?:date|datetime|time)\z/ and defined($loc->{$format}));

    my $months = ((ref($loc->{'months'}) eq 'ARRAY') ? $loc->{'months'} : $LOCALE{'en'}->{'months'});
    my $short  = ((ref($loc->{'months_short'}) eq 'ARRAY') ? $loc->{'months_short'} : $months);
    my %token = (
        'd'  => sprintf('%02d', $d),
        '-d' => $d + 0,
        'm'  => sprintf('%02d', $mo),
        '-m' => $mo + 0,
        'Y'  => sprintf('%04d', $y),
        'y'  => sprintf('%02d', $y % 100),
        'H'  => sprintf('%02d', $h),
        '-H' => $h + 0,
        'M'  => sprintf('%02d', $mi),
        'S'  => sprintf('%02d', $s),
        'B'  => $months->[$mo - 1],
        'b'  => $short->[$mo - 1],
        '%'  => '%',
    );
    $format =~ s/%(-?[A-Za-z%])/(exists($token{$1}) ? $token{$1} : '')/ge;
    return $format;
}

=head2 B<[Public] plural_index($pocet,$kod)>

    Vraci poradi tvaru mnozneho cisla (od 0) pro $pocet v jazyce $kod:
      cs, sk   1 -> 0, 2 az 4 -> 1, ostatni -> 2 (desetinne cislo -> 1)
      pl       1 -> 0, konci na 2 az 4 mimo 12 az 14 -> 1, ostatni -> 2
      jine     1 -> 0, ostatni -> 1

=cut

sub plural_index {
    my ($n, $code) = @_;

    my $plain = _decimal($n);
    $plain = 0 unless (defined($plain));
    $plain =~ s/\A-//;
    my $whole = ($plain =~ /\A[0-9]+(?:\.0*)?\z/) ? 1 : 0;
    my ($int) = ($plain =~ /\A([0-9]+)/);
    $int = '0' unless (defined($int));
    $int =~ s/\A0+(?=[0-9])//;

    $code = ((defined($code) and !ref($code) and $code =~ /\A([A-Za-z]{2})/) ? lc($1) : 'en');

    if ($code eq 'cs' or $code eq 'sk') {
        return 1 unless ($whole);
        return 0 if ($int eq '1');
        return 1 if ($int =~ /\A[234]\z/);
        return 2;
    }
    if ($code eq 'pl') {
        return 2 unless ($whole);
        return 0 if ($int eq '1');
        return 1 if ($int =~ /[234]\z/ and $int !~ /1[234]\z/);
        return 2;
    }
    return (($whole and $int eq '1') ? 0 : 1);
}

=head2 B<[Public] plural($pocet,$tvary,$zvyklosti)>

    Vybere tvar podle poctu a dosadi do nej cislo: plural(5, ["%d polozka", "%d polozky",
    "%d polozek"]) = "5 polozek". $tvary je pole tvaru v poradi plural_index (chybi-li tvar,
    pouzije se posledni), nebo jeden retezec. %d a %s se nahradi cislem formatovanym podle
    zvyklosti (number), %% znakem procenta.

=cut

sub plural {
    my ($n, $forms, $loc) = @_;

    $loc = locale() unless (ref($loc) eq 'HASH');
    my @forms = ((ref($forms) eq 'ARRAY') ? @{$forms} : ((defined($forms) and !ref($forms)) ? ($forms) : ()));
    @forms = grep { defined($_) and !ref($_) } @forms;
    return '' unless (@forms);

    my $index = plural_index($n, $loc->{'code'});
    $index = $#forms if ($index > $#forms);

    my $text   = $forms[$index];
    my $number = number($n, undef, $loc);
    $text =~ s/%([ds%])/($1 eq '%' ? '%' : $number)/ge;
    return $text;
}

=head2 B<[Public] paginate(total => $pocet, per_page => 20, page => $strana, window => 2)>

    Vypocet strankovani. Vraci hash:
      page, pages     aktualni strana (orizne se do rozsahu 1 az pages) a pocet stran (aspon 1)
      per_page, total polozek na stranu a celkem
      offset, limit   pro dotaz (LIMIT limit OFFSET offset) nebo rez pole
      first, last     poradi prvni a posledni polozky na strane (od 1; 0 bez polozek)
      prev, next      cislo predchozi a dalsi strany, undef na kraji
      list            cisla stran k zobrazeni: prvni, posledni a okoli aktualni strany (window
                      stran na kazdou stranu), undef = vynechany usek: [1, undef, 4, 5, 6, undef, 20]

    per_page se omezi na 1 az max_per_page (vychozi 1000); neplatna hodnota = 20. Hodnoty z requestu
    (page, per_page) smi byt cokoli - text ani zaporne cislo vyjimku nevyvola.

=cut

sub paginate {
    my (%o) = @_;

    my $int = sub {
        my ($value, $default) = @_;
        return ((defined($value) and !ref($value) and $value =~ /\A\s*([0-9]{1,9})\s*\z/) ? $1 + 0 : $default);
    };

    my $total = $int->($o{'total'}, 0);
    my $max   = $int->($o{'max_per_page'}, 1000) || 1000;
    my $per   = $int->($o{'per_page'}, 20) || 20;
    $per = $max if ($per > $max);

    my $pages = ($total > 0 ? int(($total + $per - 1) / $per) : 1);
    my $page  = $int->($o{'page'}, 1) || 1;
    $page = $pages if ($page > $pages);

    my $window = $int->($o{'window'}, 2);
    $window = 10 if ($window > 10);

    my @list;
    my %show = (1 => 1, $pages => 1);
    foreach my $p ($page - $window .. $page + $window) {
        $show{$p} = 1 if ($p >= 1 and $p <= $pages);
    }
    my $prev = 0;
    foreach my $p (sort { $a <=> $b } keys %show) {
        if    ($p - $prev == 2) { push(@list, $prev + 1); }
        elsif ($p - $prev > 2)  { push(@list, undef); }
        push(@list, $p);
        $prev = $p;
    }

    my $offset = ($page - 1) * $per;
    my $last   = ($offset + $per > $total ? $total : $offset + $per);

    return {
        'page'     => $page,
        'pages'    => $pages,
        'per_page' => $per,
        'total'    => $total,
        'offset'   => $offset,
        'limit'    => $per,
        'first'    => ($total > 0 ? $offset + 1 : 0),
        'last'     => $last,
        'prev'     => ($page > 1 ? $page - 1 : undef),
        'next'     => ($page < $pages ? $page + 1 : undef),
        'list'     => \@list,
    };
}

=head2 B<[Public] pager_labels($kod)>

    Vraci texty ovladacich prvku strankovani { nav, prev, next, page } pro kod jazyka
    (neznamy kod = anglicky).

=cut

sub pager_labels {
    my ($code) = @_;
    $code = ((defined($code) and !ref($code) and $code =~ /\A([A-Za-z]{2})/) ? lc($1) : 'en');
    return {%{$PAGER_LABELS{$code} || $PAGER_LABELS{'en'}}};
}

=head2 B<[Private] _decimal($hodnota)>

    Prevede hodnotu na desitkovy zapis "-1234.5" (bez exponentu, s teckou). Prijima cislo,
    retezec cislic s teckou nebo carkou a exponent; jinou hodnotu vraci jako undef.

=cut

sub _decimal {
    my ($value) = @_;

    return undef unless (defined($value) and !ref($value));
    my $v = "$value";
    $v =~ s/\A\s+|\s+\z//g;
    $v =~ s/,/./ if ($v =~ /\A[+-]?[0-9]*,[0-9]+\z/);
    return undef unless ($v =~ /\A[+-]?(?:[0-9]+\.?[0-9]*|\.[0-9]+)(?:[eE][-+]?[0-9]{1,3})?\z/);

    if ($v =~ /[eE]/) {
        $v = sprintf('%.15g', $v);
        $v = sprintf('%.10f', $v) if ($v =~ /[eE]/);
        return undef unless ($v =~ /\A-?[0-9]+(?:\.[0-9]+)?\z/);
    }

    $v =~ s/\A\+//;
    $v = "0$v"           if ($v =~ /\A\./);
    $v =~ s/\A-\./-0./;
    $v =~ s/\.\z//;
    $v =~ s/\A(-?)0+(?=[0-9])/$1/;
    return $v;
}

=head2 B<[Private] _round($zapis,$mist)>

    Zaokrouhli desitkovy zapis (_decimal) na $mist desetinnych mist od poloviny nahoru, pocita
    s cislicemi (bez prevodu na plovouci carku). Vraci (znamenko, cela cast, desetinna cast);
    znamenko "-" jen u nenuloveho vysledku.

=cut

sub _round {
    my ($plain, $decimals) = @_;

    my $negative = ($plain =~ s/\A-// ? 1 : 0);
    my ($int, $frac) = split(/\./, $plain, 2);
    $frac = '' unless (defined($frac));

    if (length($frac) > $decimals) {
        my $next = substr($frac, $decimals, 1);
        $frac = substr($frac, 0, $decimals);
        if ($next >= 5) {
            my $digits = $int . $frac;
            my $i      = length($digits) - 1;
            while ($i >= 0) {
                my $digit = substr($digits, $i, 1);
                if ($digit eq '9') {
                    substr($digits, $i, 1) = '0';
                    $i--;
                } else {
                    substr($digits, $i, 1) = $digit + 1;
                    last;
                }
            }
            $digits = '1' . $digits if ($i < 0);
            $int  = substr($digits, 0, length($digits) - $decimals);
            $frac = ($decimals ? substr($digits, -$decimals) : '');
        }
    } else {
        $frac .= '0' x ($decimals - length($frac));
    }

    $negative = 0 unless ("$int$frac" =~ /[1-9]/);
    return (($negative ? '-' : ''), $int, $frac);
}

1;
