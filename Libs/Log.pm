package Libs::Log;

=head1 NAME

Libs::Log - logovani s urovnemi, filtry podle paketu a merenim casu (delay)

=head1 POPIS

    Zaznam: "[cas] ip [pid:id requestu] [E|W|I|D|d] Paket:radek :: text". Cil (STDOUT/STDERR/soubor)
    a uroven z conf sekce log. Jeden zaznam je vzdy jeden radek: znaky konce radku a ostatni ridici
    znaky v textu se zapisuji jako \n, \r, \xNN (hodnota z requestu tak nemuze podvrhnout radek logu).
    Hodnoty parametru typu heslo/token se nahrazuji "***" (conf log.mask_params), prilis dlouhy
    zaznam se zkrati (conf log.max_line_length).
    Metoda sendErrorReport posila e-mailem report o padu modulu (vyuziva Libs::Send
    a conf pwe.smtp_servers) - bez tajnych udaju z prostredi.

    S conf log.format => "json" je kazdy zaznam jeden objekt JSON na radku (pro sberace logu):

      {"ts":"2026-12-27T15:36:01.123+01:00","level":"error","pid":12,"rid":"aB3x","ip":"10.0.0.7",
       "src":"Pages::kosik::kosik:88","msg":"..."}

    level je error | warning | info | debug | delay | audit; zaznam requestu (metoda request)
    a auditni zaznam (metoda audit) maji dalsi pole. Text je vzdy platne UTF-8 (neplatne bajty
    se nahradi znakem U+FFFD).

=cut

use strict;
use IO::Handle;
use Time::HiRes;
use POSIX ();

my ($CONF);

# Casti nazvu parametru, jejichz hodnoty se do logu ani do reportu nezapisuji (regularni vyrazy,
# bez ohledu na velikost pismen). Seznam rozsiruje conf log.mask_params.
my @MASK_DEFAULT = ('pass', 'pwd', 'heslo', 'secret', 'token', 'csrf', 'authpw', 'api_?key', 'cookie', 'authorization');

# Promenne prostredi, ktere se v reportu o chybe uvadeji v plnem zneni (popis requestu, ne tajemstvi).
my %ENV_PLAIN = map { $_ => 1 } qw(
    REQUEST_METHOD REQUEST_SCHEME SCRIPT_FILENAME SCRIPT_NAME DOCUMENT_URI DOCUMENT_ROOT GATEWAY_INTERFACE
    SERVER_NAME SERVER_PORT SERVER_PROTOCOL SERVER_SOFTWARE HTTPS HTTP_HOST HTTP_USER_AGENT HTTP_ACCEPT
    HTTP_ACCEPT_LANGUAGE HTTP_ACCEPT_ENCODING HTTP_X_FORWARDED_FOR HTTP_X_FORWARDED_PROTO HTTP_X_REAL_IP
    HTTP_X_REQUEST_ID REMOTE_ADDR REMOTE_PORT CONTENT_TYPE CONTENT_LENGTH HOSTNAME TZ
    PWE_PROFILE PWE_CONF_pwe_home PWE_CONF_pwe_core
);

=head2 B<[Public] new($conf)>

    Konstruktor logovaciho objektu. Cil zapisu (log.logout): "STDOUT", "STDERR", relativni
    cesta k souboru od pwe.home, nebo undef = nikam. Uroven log.loglevel:
    0=vypnuto, 1=error, 2=warning, 3=info, 4=debug. IP se doplnuje az v requestu (setIP),
    id requestu pres setRequestId.

    "STDOUT" znamena standardni vystup PROCESU, jak vypadal pri vytvoreni objektu - nikdy odpoved
    requestu (FastCGI po dobu requestu STDOUT presmerovava do odpovedi). V jednorazovem CGI rezimu
    (v prostredi je GATEWAY_INTERFACE nebo REQUEST_METHOD) je standardni vystup sam odpovedi,
    proto se "STDOUT" chova jako "STDERR".

=cut

sub new {
    my ($class, $conf) = @_;

    $CONF = $conf;

    my $logout = $CONF->getValue("log", "logout", undef);

    my $self = {
        'logout'     => ($logout ? $CONF->getValue("pwe", "home", "") . $logout : "/dev/null"),
        'loglevel'   => $CONF->getValue("log", "loglevel", 0),
        'delayqueue' => {},
        'ip'         => '127.0.0.1',
        'rid'        => '-',
        'sink'       => 'file',
        'format'     => ((lc($CONF->getValue("log", "format", "text") || '') eq 'json') ? 'json' : 'text'),
        'uid'        => undef,
    };

    if (!$logout) {
        $self->{'sink'} = 'null';
    } elsif ($logout eq "STDERR") {
        $self->{'sink'} = 'stderr';
    } elsif ($logout eq "STDOUT") {
        $self->{'sink'} = 'stderr';
        unless (defined($ENV{'GATEWAY_INTERFACE'}) or defined($ENV{'REQUEST_METHOD'})) {

            # vlastni kopie standardniho vystupu procesu - na presmerovani STDOUT do odpovedi nezavisi
            if (open(my $fh, '>&', \*STDOUT)) {
                $fh->autoflush(1);
                $self->{'stdout'} = $fh;
                $self->{'sink'}   = 'stdout';
            }
        }
    }

    bless $self, $class;
    return $self;
}

=head2 B<[Public] getLogLevel()>

    Metoda vraci aktualni uroven logovani (0-4).

=cut

sub getLogLevel {
    my $self = shift;
    return $self->{'loglevel'};
}

=head2 B<[Public] setLogLevel($level)>

    Metoda nastavi uroven logovani za behu (0-4). Necislo se ignoruje.
    Hodi se napr. pro docasne zapnuti debug vypisu v jedne strance.

=cut

sub setLogLevel {
    my ($self, $level) = @_;
    return if (!defined($level) or $level !~ /^\d+$/);
    $self->{'loglevel'} = $level;
}

=head2 B<[Public] setIP($ip)>

    Metoda nastavi IP adresu klienta, ktera se vypisuje v kazdem radku logu.
    Vola ji Libs::User::newRequest na zacatku requestu.

=cut

sub setIP {
    my ($self, $ip) = @_;
    $ip = '-' unless (defined($ip) and length($ip));
    $ip =~ s/[^A-Za-z0-9:._\-]/_/g;
    $self->{'ip'} = $ip;
}

=head2 B<[Public] setRequestId($id)>

    Nastavi id requestu, ktere se spolu s cislem procesu vypisuje v kazdem radku logu
    ("[pid:id]"), aby sly radky jednoho requestu dohledat. Vola pwe.fcgi na zacatku requestu.
    Z hodnoty se pouziji jen znaky A-Z a-z 0-9 . _ - (nejvys 64); undef nebo prazdna hodnota = "-".

=cut

sub setRequestId {
    my ($self, $id) = @_;
    $id = '' unless (defined($id));
    $id =~ s/[^A-Za-z0-9._\-]//g;
    $id = substr($id, 0, 64);
    $self->{'rid'} = (length($id) ? $id : '-');
}

=head2 B<[Public] getRequestId()>

    Vraci id requestu nastavene pres setRequestId ("-" pokud zadne neni).

=cut

sub getRequestId {
    my $self = shift;
    return $self->{'rid'};
}

=head2 B<[Public] error($msg)>

    Zapise zpravu s prefixem [E] (uroven >= 1). Do zaznamu se automaticky doplni
    paket a radek volajiciho (napr. "Pages::eshop::eshop:123 :: text").

=cut

sub error {
    my ($self, $msg) = @_;
    return $self->_log(1, "[E]", 'error', $msg);
}

=head2 B<[Public] warning($msg)>

    Zapise zpravu s prefixem [W] (uroven >= 2).

=cut

sub warning {
    my ($self, $msg) = @_;
    return $self->_log(2, "[W]", 'warning', $msg);
}

=head2 B<[Public] info($msg)>

    Zapise zpravu s prefixem [I] (uroven >= 3).

=cut

sub info {
    my ($self, $msg) = @_;
    return $self->_log(3, "[I]", 'info', $msg);
}

=head2 B<[Public] debug($msg)>

    Zapise zpravu s prefixem [D] (uroven >= 4).

=cut

sub debug {
    my ($self, $msg) = @_;
    return $self->_log(4, "[D]", 'debug', $msg);
}

=head2 B<[Public] setUser($uid)>

    Zapamatuje si id prihlaseneho uzivatele tohoto requestu pro auditni zaznamy a pro log ve
    formatu JSON (pole uid). Vola Libs::User (setUid, zacatek requestu); undef = neprihlaseny.

=cut

sub setUser {
    my ($self, $uid) = @_;
    $self->{'uid'} = ((defined($uid) and !ref($uid) and length($uid)) ? $uid : undef);
}

=head2 B<[Public] audit($udalost,%pole)>

    Auditni zaznam: kdo, kdy a odkud provedl zmenu, kterou je potreba umet dohledat (prihlaseni,
    zmena prav, smazani zaznamu, export dat). Zapise se pri kazde urovni logu krome 0 a filtry
    podle paketu se na nej nevztahuji; conf log.audit => 0 ho vypina.

    $LOG->audit('order.delete', id => $id, reason => $duvod);

    Zaznam: "[A] Paket:radek :: audit event:order.delete uid:5 id:17 reason:\"na zadost\"" - nazev
    udalosti a nazvy poli jen ze znaku A-Z a-z 0-9 . _ : - (jine se nahradi podtrzitkem), hodnoty
    na jednom radku, nejvys 120 znaku, tajne (podle nazvu pole, viz mask) jako ***. Pole uid se
    doplni z prihlaseneho uzivatele, kdyz ho volajici nepreda. Ve formatu JSON jsou pole v objektu
    "fields". Vraci 1, kdyz se zaznam zapsal.

=cut

sub audit {
    my ($self, $event, @rest) = @_;

    return 0 if ($self->{'loglevel'} < 1 or $self->{'sink'} eq 'null');
    return 0 unless ($CONF->getValue("log", "audit", 1));

    my %fields = ((@rest % 2) ? (@rest, undef) : @rest);
    $fields{'uid'} = $self->{'uid'} if (!exists($fields{'uid'}) and defined($self->{'uid'}));

    $event = '-' unless (defined($event) and !ref($event) and length($event));
    $event =~ s/[^A-Za-z0-9._:\-]/_/g;
    $event = substr($event, 0, 64);

    my (%clean, @order);
    foreach my $name (sort { ($a eq 'uid' ? 0 : 1) <=> ($b eq 'uid' ? 0 : 1) or $a cmp $b } keys %fields) {
        (my $key = $name) =~ s/[^A-Za-z0-9._:\-]/_/g;
        next unless (length($key));
        my $value = $fields{$name};
        $value = join(',', map { defined($_) ? "$_" : '' } @{$value}) if (ref($value) eq 'ARRAY');
        $value = '' if (ref($value));
        next if (exists($clean{$key}));
        $clean{$key} = $self->mask($key, $value);
        push(@order, $key);
    }

    my @caller = caller;
    my $who    = sprintf("%s:%d", $caller[0], $caller[2]);

    my $text = "audit event:$event";
    foreach my $key (@order) {
        my $value = $clean{$key};
        if ($value eq '' or $value =~ /[\s"']/) {
            $value =~ s/"/\\"/g;
            $value = "\"$value\"";
        }
        $text .= " $key:$value";
    }

    $self->write("[A]", "$who :: $text", { 'src' => $who, 'msg' => 'audit', 'event' => $event, 'fields' => \%clean });
    return 1;
}

=head2 B<[Public] request(%pole)>

    Zaznam o obslouzenem requestu (uroven info; vola pwe.fcgi na konci requestu): method, page,
    func, result (text vysledku), script, status (stavovy kod odpovedi) a time (doba v sekundach).
    Text: "Page printed : PID:.. page:.. func:.. result:'..' script:'..' method:.. status:.. time:..s";
    ve formatu JSON jsou hodnoty samostatna pole a doba je duration_ms. Vraci 1, kdyz se zapsal.

=cut

sub request {
    my ($self, %f) = @_;

    return 0 if ($self->{'loglevel'} < 3 or $self->{'sink'} eq 'null');

    my @caller = caller;
    my $who    = sprintf("%s:%d", $caller[0], $caller[2]);
    return 0 unless ($self->filterLog('info', $who));

    foreach my $key (qw(page func result script method)) {
        $f{$key} = (defined($f{$key}) ? $self->mask(undef, $f{$key}) : '-');
    }
    my $status = ((defined($f{'status'}) and $f{'status'} =~ /\A[0-9]{3}\z/) ? $f{'status'} + 0 : 0);
    my $time   = ((defined($f{'time'}) and $f{'time'} =~ /\A[0-9]+(?:\.[0-9]+)?(?:e-?[0-9]+)?\z/i) ? $f{'time'} + 0 : 0);

    my $text = "Page printed : PID:$$ page:$f{'page'} func:$f{'func'} result:'$f{'result'}' script:'$f{'script'}' method:$f{'method'}" . " status:$status time:" . sprintf('%.3f', $time) . "s";

    $self->write("[I]", "$who :: $text", {
        'src'  => $who, 'msg' => 'request', 'method' => $f{'method'}, 'page' => $f{'page'}, 'func' => $f{'func'},
        'result' => $f{'result'}, 'script' => $f{'script'}, 'status' => $status, 'duration_ms' => int($time * 1000 + 0.5),
    });
    return 1;
}

=head2 B<[Private] _log($level,$tag,$method,$msg)>

    Spolecne telo metod error/warning/info/debug. Nejdriv overi uroven a cil zapisu, teprve potom
    zjistuje volajiciho (caller) a filtry - potlaceny zaznam tak nestoji skoro nic.
    Vola se jen primo z uvedenych metod (volajici se bere o jednu uroven vys). Vraci 1, pokud se
    zaznam zapsal, jinak 0.

=cut

sub _log {
    my ($self, $level, $tag, $method, $msg) = @_;

    return 0 if ($self->{'loglevel'} < $level or $self->{'sink'} eq 'null');

    my @caller = caller(1);
    my $who    = sprintf("%s:%d", $caller[0], $caller[2]);

    return 0 unless ($self->filterLog($method, $who));

    my $text = $self->_maskText(defined($msg) ? $msg : '');
    $self->write($tag, "$who :: $text", { 'src' => $who, 'msg' => $text });
    return 1;
}

=head2 B<[Private] filterLog($method,$who)>

    Rozhodne, zda se zaznam urovne $method (error/warning/info/debug/delay) od volajiciho
    $who ("Paket:radek") zapise: nejdrive excludeLog (blacklist), pak acceptLog (whitelist).

=cut

sub filterLog {
    my ($self, $method, $who) = @_;
    return 0 if (!$self->excludeLog($method, $who));
    return $self->acceptLog($method, $who);
}

=head2 B<[Private] acceptLog($method,$who)>

    Whitelist podle paketu volajiciho. Pokud je neprazdny conf log.<method>_filter_list,
    projde jen paket z nej; jinak pokud je neprazdny log.filter_list, projde jen paket z nej;
    jinak projde vse. Cislo radku se z $who pred porovnanim odstrani.

=cut

sub acceptLog {
    my ($self, $method, $who) = @_;
    my $list = $self->_filterList($method, "filter_list");
    return 1 unless ($list);
    return $self->_inList($list, $who);
}

=head2 B<[Private] excludeLog($method,$who)>

    Blacklist podle paketu volajiciho: log.<method>_exclude_list ma prednost pred log.exclude_list.
    Vraci 0 (zahodit) nebo 1 (pokracovat).

=cut

sub excludeLog {
    my ($self, $method, $who) = @_;
    my $list = $self->_filterList($method, "exclude_list");
    return 1 unless ($list);
    return ($self->_inList($list, $who) ? 0 : 1);
}

=head2 B<[Private] _filterList($method,$suffix)>

    Vraci prvni neprazdny seznam z conf log.<method>_<suffix> a log.<suffix> (reference na pole),
    nebo undef. Hodnotu zadanou retezcem (prepis pres PWE_CONF_*) rozdeli podle carek.

=cut

sub _filterList {
    my ($self, $method, $suffix) = @_;
    foreach my $key ($method . "_" . $suffix, $suffix) {
        my $list = $self->_confList("log", $key);
        return $list if (@{$list});
    }
    return undef;
}

=head2 B<[Private] _inList($list,$who)>

    Vraci 1, pokud je paket volajiciho $who ("Paket:radek", cislo radku se odstrani) v seznamu, jinak 0.

=cut

sub _inList {
    my ($self, $list, $who) = @_;
    $who =~ s/\:\d+$//;
    foreach (@{$list}) { return 1 if ($_ eq $who); }
    return 0;
}

=head2 B<[Private] _confList($section,$key,$def)>

    Vraci hodnotu konfigurace jako referenci na pole: pole vraci tak, jak je, retezec (hodnota
    prepsana promennou PWE_CONF_*) rozdeli podle carek, chybejici klic = $def nebo prazdne pole.

=cut

sub _confList {
    my ($self, $section, $key, $def) = @_;
    my $value = $CONF->getValue($section, $key, undef);
    return ($def || []) unless (defined($value));
    return $value if (ref($value) eq 'ARRAY');
    return [] if (ref($value));
    return [grep { length($_) } split(/\s*,\s*/, $value)];
}

=head2 B<[Public] delay($key,$text)>

    Mereni casu mezi dvema misty v kodu. Funguje jen pri zapnute volbe log.log_delay,
    jinak metoda nic nedela a vraci undef.

    Volani jen s $key mereni zahaji (zapamatuje si aktualni cas) a vraci 0. Volani s $key a $text
    mereni ukonci: spocita uplynuly cas v sekundach (5 desetinnych mist), zapise ho do logu
    s prefixem [d] ("Paket:radek :: $key :: $text [ delay : 0.01234/s ]"), mereni pro $key smaze
    a uplynuly cas vraci. Zaznam se zapise jen tehdy, kdyz je cas >= log.log_delay_minimum a projde
    filterLog('delay', ...).

    $LOG->delay("moje_mereni");
    ... mereny kod ...
    my $sec = $LOG->delay("moje_mereni", "popis mereneho useku");

    Kdyz se mezi startem a koncem kod predcasne vrati, dalsi start ze stejneho mista mereni zahaji
    znovu (nezmeri cas od minuleho volani). Konec bez zahajeneho mereni vraci undef a nic nezapise.
    Kvuli zpetne kompatibilite ukonci mereni i druhe volani jen s $key, pokud prijde z jineho
    mista kodu nez start.

=cut

sub delay {
    my ($self, $key, $text) = @_;

    return unless ($CONF->getValue("log", "log_delay", 0));

    my $queue  = $self->{'delayqueue'};
    my @caller = caller;
    my $who    = sprintf("%s:%d", $caller[0], $caller[2]);

    if (@_ < 3) {

        # START: nove mereni, nebo opakovany start ze stejneho mista (predchozi beh se vratil driv)
        if (!defined($queue->{$key}) or $queue->{$key}->[1] eq $who) {
            $queue->{$key} = [Time::HiRes::time(), $who];
            return 0;
        }
    } elsif (!defined($queue->{$key})) {
        return undef;
    }

    $text = "" unless ($text);

    my $start = $queue->{$key}->[0];
    my $stop  = Time::HiRes::time();
    my $delay = sprintf "%.5f", ($stop - $start);
    if ($self->{'sink'} ne 'null' and $delay >= $CONF->getValue("log", "log_delay_minimum", 0) and $self->filterLog('delay', $who)) {
        my $what = $self->_maskText("$key :: $text");
        $self->write("[d]", "$who :: $what [ delay : $delay/s ]", { 'src' => $who, 'msg' => $what, 'duration_ms' => int($delay * 1000 + 0.5) });
    }
    delete $queue->{$key};
    return $delay;
}

=head2 B<[Public] mask($name,$value)>

    Vraci hodnotu parametru $name v podobe vhodne pro log: "***" u parametru, jehoz nazev obsahuje
    nektery ze vzoru hesel a tokenu (pass, pwd, heslo, secret, token, csrf, ... a conf
    log.mask_params), jinak hodnotu na jednom radku zkracenou na 120 znaku. Pouzij ji vsude,
    kde se do logu pise hodnota z requestu:

    $LOG->error("Neplatny parametr $name: " . $LOG->mask($name, $value));

=cut

sub mask {
    my ($self, $name, $value) = @_;

    return '' unless (defined($value));

    my $pattern = $self->_maskPattern();
    return '***' if (defined($name) and $name =~ /$pattern/);

    $value = $self->_oneLine($value);
    $value = substr($value, 0, 120) . '...' if (length($value) > 120);
    return $value;
}

=head2 B<[Private] _maskPattern()>

    Vraci regularni vyraz, kteremu vyhovuji nazvy parametru s tajnou hodnotou (vychozi seznam
    + conf log.mask_params). Neplatny vzor z konfigurace se preskoci.

=cut

sub _maskPattern {
    my $self = shift;

    my $extra = $self->_confList("log", "mask_params");
    my $key   = join("\n", @{$extra});

    unless (defined($self->{'mask_key'}) and $self->{'mask_key'} eq $key) {
        my @parts = @MASK_DEFAULT;
        foreach my $part (@{$extra}) {
            next unless (defined($part) and length($part));
            push(@parts, $part) if (eval { qr/$part/; 1 });
        }
        my $alt = join('|', @parts);
        $self->{'mask_re'}  = qr/(?:$alt)/i;
        $self->{'mask_key'} = $key;
    }

    return $self->{'mask_re'};
}

=head2 B<[Private] _maskText($text)>

    V textu zaznamu nahradi "***" hodnoty, ktere nasleduji za nazvem parametru typu heslo/token:
    tvar "nazev:hodnota" a "nazev=hodnota" (i v query stringu) a tvar hlaseni validace enginu
    "parameter:nazev, value:'hodnota'". Nazvy zustavaji citelne. Nazvy paketu a metod
    (Pages::resetPassword::metoda) se za parametr nepovazuji.

=cut

sub _maskText {
    my ($self, $text) = @_;

    my $pattern = $self->_maskPattern();
    return $text unless ($text =~ /$pattern/);

    my $bare = qr/[A-Za-z0-9_.\-\[\]]*$pattern[A-Za-z0-9_.\-\[\]]*/;
    my $name = qr/(?<![A-Za-z0-9_.\-\[\]:])$bare/;

    # hlaseni Libs::Pages: "... parameter:<nazev>, value:'<hodnota>' validate_result:'...'"
    $text =~ s/(parameter:\s*$bare,\s*value:)(?:'.*'(?=\s+validate_result:)|'[^']*'|\S+)/$1'***'/gs;

    # obecne "nazev:hodnota" / "nazev=hodnota" / "nazev : hodnota"
    $text =~ s/($name[ \t]*(?:=|:(?!:))[ \t]*)(?:'[^']*'|"[^"]*"|[^\s&;,'"]+)/$1***/g;

    return $text;
}

=head2 B<[Private] _oneLine($text)>

    Vraci text na jednom radku: LF jako \n, CR jako \r, ostatni ridici znaky (krome tabulatoru)
    jako \xNN. Znakovy retezec Perlu prevede na bajty UTF-8.

=cut

sub _oneLine {
    my ($self, $text) = @_;
    return '' unless (defined($text));
    utf8::encode($text) if ($text =~ /[^\x00-\xff]/);
    return $text unless ($text =~ /[\x00-\x08\x0a-\x1f\x7f]/);
    $text =~ s/\n/\\n/g;
    $text =~ s/\r/\\r/g;
    $text =~ s/([\x00-\x08\x0b-\x1f\x7f])/sprintf('\\x%02X', ord($1))/ge;
    return $text;
}

=head2 B<[Private] write($who,$text,$pole)>

    Fyzicky zapis jednoho radku "[cas] ip [pid:id requestu] [X] text" na standardni vystup procesu,
    STDERR nebo do souboru (soubor zustava otevreny; po smazani nebo rotaci prejmenovanim se otevre
    znovu). Text se pred zapisem prevede na jeden radek (_oneLine) a zkrati na conf
    log.max_line_length znaku (vychozi 16384, 0 = bez omezeni); tajne hodnoty nahrazuji uz volajici
    metody (_maskText nad textem zpravy, ne nad oznacenim volajiciho).
    S conf log.format => "json" se misto toho zapise objekt JSON (_jsonLine) z hashe $pole
    (src, msg a dalsi pole zaznamu); bez $pole je msg cely text.
    Nikdy die: kdyz zapis selze, zaznam jde na STDERR a soubor se zkusi znovu pri dalsim zaznamu.

=cut

sub write {
    my ($self, $who, $text, $fields) = @_;

    my $line;
    if ($self->{'format'} eq 'json') {
        $line = $self->_jsonLine($who, $text, $fields);
    } else {
        $text = $self->_oneLine("$who " . (defined($text) ? $text : ''));

        my $max = $CONF->getValue("log", "max_line_length", 16384);
        if ($max and $max =~ /^\d+$/ and length($text) > $max) {
            $text = substr($text, 0, $max) . "...[+" . (length($text) - $max) . "]";
        }

        $line = "[" . scalar(localtime(time)) . "] $self->{'ip'} [$$:$self->{'rid'}] $text\n";
    }
    my $sink = $self->{'sink'};

    if ($sink eq 'stdout') {
        return 1 if (print {$self->{'stdout'}} $line);
    } elsif ($sink eq 'file') {
        my $fh = $self->_fileHandle();
        if ($fh and print {$fh} $line) {
            $self->{'write_failed'} = 0;
            return 1;
        }

        # zapis selhal (plny disk, chybejici adresar, prava): handle zahodime a priste zkusime znovu
        my $error = $!;
        close($self->{'fh'}) if ($self->{'fh'});
        delete $self->{'fh'};
        delete $self->{'fhid'};
        print STDERR "[" . scalar(localtime(time)) . "] $self->{'ip'} [$$:$self->{'rid'}] [E] Libs::Log :: nelze zapsat do logu '$self->{'logout'}': $error\n" unless ($self->{'write_failed'}++);
    } elsif ($sink eq 'null') {
        return 1;
    }

    print STDERR $line;
    return 1;
}

=head2 B<[Private] _jsonLine($tag,$text,$pole)>

    Vraci zaznam jako objekt JSON na jednom radku: ts (cas s milisekundami a posunem pasma), level,
    pid, rid, ip, uid (jen prihlaseny), src (paket:radek), msg a dalsi pole z $pole (cisla jako
    cisla, vnoreny hash "fields" jako objekt retezcu). msg se zkrati na conf log.max_line_length.

=cut

sub _jsonLine {
    my ($self, $tag, $text, $fields) = @_;

    my %level = ('E' => 'error', 'W' => 'warning', 'I' => 'info', 'D' => 'debug', 'd' => 'delay', 'A' => 'audit');
    my $letter = ((defined($tag) and $tag =~ /\A\[(.)\]\z/) ? $1 : '');

    my %f = ((ref($fields) eq 'HASH') ? %{$fields} : ('msg' => $text));
    my $msg = (defined($f{'msg'}) ? "$f{'msg'}" : '');
    my $max = $CONF->getValue("log", "max_line_length", 16384);
    if ($max and $max =~ /^\d+$/ and length($msg) > $max) {
        $msg = substr($msg, 0, $max) . "...[+" . (length($msg) - $max) . "]";
    }

    my $now = Time::HiRes::time();
    my @lt  = localtime(int($now));
    my $off = POSIX::strftime('%z', @lt);
    $off =~ s/\A([+\-][0-9]{2})([0-9]{2})\z/$1:$2/;
    my $ts = POSIX::strftime('%Y-%m-%dT%H:%M:%S', @lt) . sprintf('.%03d', int(($now - int($now)) * 1000)) . $off;

    my @out = (
        '"ts":' . $self->_jsonString($ts),
        '"level":' . $self->_jsonString($level{$letter} || 'info'),
        '"pid":' . ($$ + 0),
        '"rid":' . $self->_jsonString($self->{'rid'}),
        '"ip":' . $self->_jsonString($self->{'ip'}),
    );
    push(@out, '"uid":' . $self->_jsonString($self->{'uid'})) if (defined($self->{'uid'}));
    push(@out, '"src":' . $self->_jsonString($f{'src'}))       if (defined($f{'src'}));
    push(@out, '"msg":' . $self->_jsonString($msg));

    foreach my $key (sort keys %f) {
        next if ($key eq 'src' or $key eq 'msg');
        my $value = $f{$key};
        if (ref($value) eq 'HASH') {
            push(@out, $self->_jsonString($key) . ':{' . join(',', map { $self->_jsonString($_) . ':' . $self->_jsonString($value->{$_}) } sort keys %{$value}) . '}');
        } elsif (defined($value) and !ref($value) and ($key eq 'status' or $key eq 'duration_ms') and $value =~ /\A[0-9]{1,15}\z/) {
            push(@out, $self->_jsonString($key) . ':' . ($value + 0));
        } else {
            push(@out, $self->_jsonString($key) . ':' . $self->_jsonString(ref($value) ? '' : $value));
        }
    }

    return '{' . join(',', @out) . "}\n";
}

=head2 B<[Private] _jsonString($text)>

    Vraci text jako retezec JSON v uvozovkach: ridici znaky jako \uXXXX, platne sekvence UTF-8
    beze zmeny, neplatne bajty jako U+FFFD. undef dava "".

=cut

sub _jsonString {
    my ($self, $text) = @_;

    $text = '' unless (defined($text));
    $text = "$text";
    utf8::encode($text) if ($text =~ /[^\x00-\xff]/);

    my $out = '';
    while (length($text)) {
        if ($text =~ s/\A([\x20\x21\x23-\x5b\x5d-\x7e]+)//) {
            $out .= $1;
        } elsif ($text =~ s/\A(["\\])//) {
            $out .= "\\$1";
        } elsif ($text =~ s/\A((?:[\xc2-\xdf][\x80-\xbf]|\xe0[\xa0-\xbf][\x80-\xbf]|[\xe1-\xec\xee\xef][\x80-\xbf]{2}|\xed[\x80-\x9f][\x80-\xbf]|\xf0[\x90-\xbf][\x80-\xbf]{2}|[\xf1-\xf3][\x80-\xbf]{3}|\xf4[\x80-\x8f][\x80-\xbf]{2})+)//) {
            $out .= $1;
        } elsif ($text =~ s/\A([\x00-\x1f\x7f])//) {
            $out .= sprintf('\\u%04x', ord($1));
        } else {
            substr($text, 0, 1, '');
            $out .= "\xef\xbf\xbd";
        }
    }
    return "\"$out\"";
}

=head2 B<[Private] _fileHandle()>

    Vraci otevreny handle souboru logu (append, autoflush). Soubor otevre znovu, kdyz na jeho ceste
    lezi jiny soubor nez ten otevreny (smazani, rotace prejmenovanim). Pri chybe vraci undef.

=cut

sub _fileHandle {
    my $self = shift;

    my $logout = $self->{'logout'};
    my $fh     = $self->{'fh'};
    my @stat   = stat($logout);

    return $fh if ($fh and @stat and defined($self->{'fhid'}) and $self->{'fhid'} eq "$stat[0]:$stat[1]");

    close($fh) if ($fh);
    delete $self->{'fh'};
    delete $self->{'fhid'};

    open($fh, '>>', $logout) or return undef;
    $fh->autoflush(1);
    @stat = stat($fh);
    $self->{'fh'}   = $fh;
    $self->{'fhid'} = (@stat ? "$stat[0]:$stat[1]" : undef);

    return $fh;
}

=head2 B<[Private] sendErrorReport($name,$who,$method,$error)>

    Metoda sestavi a odesle e-mailem report o padu modulu. Volaji ji loadery (Libs::Pages,
    Libs::Services, Libs::Sites, Libs::Entities, Libs::Validate, DAO) pri zachyceni die.
    $name je typ modulu ("PAGE", "SERVICE", "SITE", "ENTITY", "VALIDATE", "DAO"), $who nazev
    modulu (napr. nazev stranky), $method spadla metoda a $error text chyby.

    Report obsahuje $name : $who, METHOD, WHERE (paket:radek volajiciho), DATE, REQUEST (id requestu),
    text chyby po radcich a vypis promennych prostredi (SERVER INFO) serazeny podle nazvu. V plnem
    zneni se uvadeji jen promenne popisujici request (metoda, host, user agent, adresa klienta...
    a promenne z conf log.error_report_env_allow); z QUERY_STRING, REQUEST_URI a HTTP_REFERER
    zustavaji nazvy parametru a hodnoty page a func, z HTTP_COOKIE jen nazvy cookie. Hodnoty
    vsech ostatnich promennych (PWE_CONF_*, hesla k databazi a SMTP, Authorization...) se nahradi
    textem "[skryto, N znaku]". Hodnoty parametru typu heslo/token v textu chyby se nahradi "***".

    Odesilatel i prijemce je web.email_admin (vychozi root@localhost), predmet web.email_subtitle
    + ": PWE error report". Zkousi postupne SMTP servery z pwe.smtp_servers (vychozi
    ["smtp_primary"]; kazdy nazev je sekce v conf) a skonci u prvniho, pres ktery se odeslani
    podari. Neuspech loguje pres error(), uspech pres info(). Metoda nikdy neskonci vyjimkou.

    Stejna chyba (kombinace $name:$who:$method) se posila nejvyse jednou za conf
    log.error_report_interval sekund (vychozi 300, 0 = vzdy); potlacene reporty se spocitaji a
    pocet se uvede v dalsim e-mailu. Vraci 1 (report se odeslal nebo se o to pokusil) nebo 0 (potlacen).

=cut

sub sendErrorReport {
    my ($self, $name, $who, $method, $error) = @_;

    my $where = sprintf("%s:%d", (caller)[0, 2]);

    foreach ($name, $who, $method, $error) { $_ = '' unless (defined($_)); }

    # Stejna chyba se hlasi nejvyse jednou za conf log.error_report_interval sekund (vychozi 300),
    # jinak by rozbita stranka poslala e-mail pri kazdem requestu.
    my $key      = "$name:$who:$method";
    my $interval = $CONF->getValue("log", "error_report_interval", 300);
    my $now      = time();
    if ($interval > 0 and defined($self->{'report_sent'}->{$key}) and ($now - $self->{'report_sent'}->{$key}) < $interval) {
        $self->{'report_suppressed'}->{$key}++;
        $self->info("Error report '$key' suppressed (" . $self->{'report_suppressed'}->{$key} . "x in ${interval}s)");
        return 0;
    }
    my $suppressed = delete($self->{'report_suppressed'}->{$key}) || 0;
    $self->{'report_sent'}->{$key} = $now;

    # Report je jen doplnek k zaznamu v logu: jeho sestaveni ani odeslani nesmi shodit volajiciho
    # (bezi v obsluze chyby, mimo eval loaderu).
    my $ok = eval {
        local $SIG{__DIE__} = 'DEFAULT';
        $self->_sendErrorReport($name, $who, $method, $error, $where, $suppressed);
        1;
    };
    unless ($ok) {
        my $failure = $@;
        $self->error("Trying send error report '$key' FAIL, msg:$failure");
    }

    return 1;
}

=head2 B<[Private] _sendErrorReport($name,$who,$method,$error,$where,$suppressed)>

    Sestavi text reportu a odesle ho pres prvni funkcni SMTP server (viz sendErrorReport).

=cut

sub _sendErrorReport {
    my ($self, $name, $who, $method, $error, $where, $suppressed) = @_;

    my $from = $CONF->getValue("web", "email_admin",    "root\@localhost");
    my $to   = $CONF->getValue("web", "email_admin",    "root\@localhost");
    my $sub  = $CONF->getValue("web", "email_subtitle", "") . ": PWE error report";
    my $date = scalar localtime(time);

    my $text = "\n\n";

    $text .= "+--- PWE DUMP -----------------\n";
    $text .= "| \n";
    $text .= "| " . $self->_oneLine("$name : $who") . " \n";
    $text .= "| METHOD : " . $self->_oneLine($method) . " \n";
    $text .= "| WHERE : $where \n";
    $text .= "| DATE : $date \n";
    $text .= "| REQUEST : $$:$self->{'rid'} \n";
    $text .= "| SUPPRESSED : $suppressed same errors since last report \n" if ($suppressed);
    $text .= "| \n";
    $text .= "| ERROR  \n";
    $text .= "| ===== \n";

    foreach (split(/\n/, $error)) {
        $text .= "| " . $self->_oneLine($self->_maskText($_)) . " \n";
    }

    $text .= "| \n";
    $text .= "| SERVER INFO \n";
    $text .= "| =========== \n";

    foreach my $key (sort keys %ENV) {
        $text .= "| " . $self->_oneLine($key) . " : " . $self->_reportEnvValue($key, $ENV{$key}) . " \n";
    }

    $text .= "+------------------------------\n";

    my @servers = @{$self->_confList("pwe", "smtp_servers", ["smtp_primary"])};

    $self->warning("Error report is not sent: no SMTP server in pwe.smtp_servers") unless (@servers);

    require Libs::Send;

    foreach my $smtp_server (@servers) {

        my $config = $CONF->getValue($smtp_server, undef, undef);

        if (ref($config) ne "HASH") {
            $self->error("smtp server '$smtp_server' config is not defined");
            next;
        }

        my $send = new Libs::Send($config);

        $send->setFrom($from);
        $send->setTo($to);
        $send->setSubjectUTF8($sub);
        $send->setBodyPlainUTF8($text);

        my $result = $send->send();

        if ($result) {
            $self->error("Trying send email to:$to FAIL, msg:$result");
        } else {
            $self->info("Send error report mail to:$to is completed.");
            last;
        }
    }
}

=head2 B<[Private] _reportEnvValue($key,$value)>

    Vraci hodnotu promenne prostredi v podobe pro report o chybe: v plnem zneni jen promenne
    popisujici request (viz sendErrorReport) a promenne z conf log.error_report_env_allow,
    u adres jen nazvy parametru (hodnoty page a func zustavaji), u cookie jen nazvy,
    u vseho ostatniho "[skryto, N znaku]".

=cut

sub _reportEnvValue {
    my ($self, $key, $value) = @_;

    $value = '' unless (defined($value));

    return $self->_oneLine($value) if ($ENV_PLAIN{$key} or grep { $_ eq $key } @{$self->_confList("log", "error_report_env_allow")});

    return $self->_oneLine($self->_reportQuery($value)) if ($key eq 'QUERY_STRING');

    if ($key eq 'REQUEST_URI' or $key eq 'HTTP_REFERER') {
        my ($path, $query) = split(/\?/, $value, 2);
        return $self->_oneLine($path . (defined($query) ? '?' . $self->_reportQuery($query) : ''));
    }

    if ($key eq 'HTTP_COOKIE') {
        return $self->_oneLine(join('; ', map { ((split(/=/, $_, 2))[0] || '') . '=***' } grep { length($_) } split(/\s*;\s*/, $value)));
    }

    return "[skryto, " . length($value) . " znaku]";
}

=head2 B<[Private] _reportQuery($query)>

    Vraci query string pro report o chybe: nazvy parametru zustavaji, hodnoty se nahradi "***"
    (krome parametru page a func, pokud jsou to bezne nazvy).

=cut

sub _reportQuery {
    my ($self, $query) = @_;

    my @out;
    foreach my $pair (split(/[&;]/, $query)) {
        next unless (length($pair));
        my ($name, $value) = split(/=/, $pair, 2);
        if (!defined($value)) {
            push(@out, '***');
        } elsif (($name eq 'page' or $name eq 'func') and $value =~ /\A[A-Za-z0-9_.\-]*\z/) {
            push(@out, "$name=$value");
        } else {
            push(@out, "$name=***");
        }
    }
    return join('&', @out);
}

=head2 B<[Private] KOMODO()>

    Mrtvy kod pro IDE (Komodo/VS Code), aby umelo doplnit typy globalnich promennych.
    Nikdy se nevola - prvni prikaz je return.

=cut

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
    require Libs::Config;
    require Libs::Send;
    $CONF = new Libs::Config;
}

1;
