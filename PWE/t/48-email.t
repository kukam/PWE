#!/usr/bin/env perl
# Sluzba Email:
#   A. sendTemplate - e-mail ze sablony: jazyk requestu a jiny jazyk, predmet z textu i zadany primo, adresy
#      a pokusy o vlozeni hlavicek, HTML a textova cast, UTF-8, chyby sablony
#   B. fronta v souborech: zapis zpravy, prava, poradi, limit, opakovani a vyrazeni, limity, selhani uloziste
#   C. soubezni odesilatele a zprava opustena odesilatelem
#   D. doruceni na mistni SMTP server - presne bajty zpravy
#   E. cely engine nad webem bez databaze: akce stranky zaradi e-mail, akce z prikazove radky odesle frontu
#   F. fronta v databazi (nahrady entity a spojeni)
use strict;
use warnings;

# Prepinace selhani zapisu a prejmenovani souboru - prepis musi existovat driv, nez se zkompiluje sluzba.
our ($SYSWRITE_MODE, $SYSWRITE_CALLS, $RENAME_HOOK);

BEGIN {
    no warnings 'once';
    require Errno;

    # $SYSWRITE_MODE: 'full' = zapis selze (plny disk), 'partial' = prvni volani zapise 10 bajtu a dalsi selze
    *CORE::GLOBAL::syswrite = sub (*$;$$) {
        if (defined($main::SYSWRITE_MODE)) {
            return CORE::syswrite($_[0], $_[1], 10, (defined($_[3]) ? $_[3] : 0)) if ($main::SYSWRITE_MODE eq 'partial' and !$main::SYSWRITE_CALLS++);
            $! = Errno::ENOSPC();
            return undef;
        }
        return CORE::syswrite($_[0], $_[1]) if (@_ == 2);
        return CORE::syswrite($_[0], $_[1], $_[2]) if (@_ == 3);
        return CORE::syswrite($_[0], $_[1], $_[2], $_[3]);
    };

    # $RENAME_HOOK->($z, $na): vrati-li 'fail', prejmenovani selze (EACCES) a soubor zustane na miste
    *CORE::GLOBAL::rename = sub ($$) {
        if ($main::RENAME_HOOK and ($main::RENAME_HOOK->($_[0], $_[1]) || '') eq 'fail') {
            $! = Errno::EACCES();
            return 0;
        }
        return CORE::rename($_[0], $_[1]);
    };
}

no warnings 'once';

use Test::More;
use FindBin;
use File::Temp qw(tempdir);
use File::Path ();
use Time::HiRes ();
use POSIX       ();
use MIME::Base64      ();
use MIME::QuotedPrint ();
use lib "$FindBin::Bin/lib";
use lib "$FindBin::Bin/../tools/lib";
use PWE::TestEnv;
use PWE::TestWeb;

plan skip_all => 'chybi Template / CGI::Fast / Archive::Tar / Net::SMTP (spust v kontejneru: make test)'
  unless (eval { require Template; require CGI::Fast; require Archive::Tar; require Net::SMTP; require IO::Socket::INET; require PWE::ToolEnv; 1 });
PWE::ToolEnv->import(qw(run_cgi parse_response));

my $MAIN_PID = $$;
my $ROOT     = PWE::TestEnv::root();
my $TMP      = tempdir('pwe-t48-XXXXXX', TMPDIR => 1, CLEANUP => 1);
chmod(0755, $TMP);    # potomek bez prav spravce musi do adresare videt

my @SERVERS;          # pid testovacich SMTP serveru

END {
    if (defined($MAIN_PID) and $$ == $MAIN_PID) {
        my $status = $?;
        foreach my $pid (@SERVERS) { kill('TERM', $pid); waitpid($pid, 0); }
        $? = $status;
    }
}

# --- nahrady ---------------------------------------------------------------------------------------------------------

# Nahrada Net::SMTP: zaznamena prijate zpravy, umi odmitnout prijemce a nedostupny server.
# %REJECT: adresa prijemce => odpoved "<kod> <text>"; klic "<host>|<adresa>" plati jen pro jeden server,
# klice "MAIL" a "DATA" (take s "<host>|") odmitnou odesilatele a obsah zpravy. %DOWN_HOST: nedostupne servery.
package T48::SMTP;
our (@SENT, %REJECT, %DOWN_HOST, $DOWN, $HOOK, $AUTOLOAD);
sub reset { @SENT = (); %REJECT = (); %DOWN_HOST = (); $DOWN = 0; $HOOK = undef; return; }

sub new {
    my ($class, $host, %args) = @_;
    return undef if ($DOWN or $DOWN_HOST{$host});
    return bless {host => $host, args => {%args}, rcpt => [], data => ''}, $class;
}

# odpoved pro klic (nejdriv jen pro tento server); odmitnuti si zapamatuje pro message() a code()
sub refused {
    my ($self, $key) = @_;
    my ($reply) = grep { defined($_) } ($REJECT{"$self->{'host'}|$key"}, $REJECT{$key});
    return 0 unless (defined($reply));
    $self->{'message'} = $reply;
    return 1;
}
sub mail { return 0 if ($_[0]->refused('MAIL')); $_[0]->{'from'} = $_[1]; return 1; }

sub rcpt {
    my ($self, $address) = @_;
    return 0 if ($self->refused($address));
    push(@{$self->{'rcpt'}}, $address);
    return 1;
}
sub to       { return $_[0]->rcpt($_[1]); }
sub cc       { return $_[0]->rcpt($_[1]); }
sub bcc      { return $_[0]->rcpt($_[1]); }
sub data     { return 1; }
sub datasend { $_[0]->{'data'} .= $_[1]; return 1; }

sub dataend {
    my $self = shift;
    return 0 if ($self->refused('DATA'));
    $HOOK->($self) if ($HOOK);
    push(@SENT, $self);
    return 1;
}
sub quit     { return 1; }

# jako Net::SMTP: code() je kod odpovedi, message() jeji text bez kodu
sub code     { my $m = $_[0]->{'message'}; return ((defined($m) and $m =~ /\A([0-9]{3})(?:\s|\z)/) ? $1 : 421); }
sub message  { my $m = $_[0]->{'message'}; return 'nahrada odmitla' unless (defined($m)); $m =~ s/\A[0-9]{3}\s+//; return $m; }
sub DESTROY  { }
sub AUTOLOAD { return 1; }

# hlavicky zpravy (po prvni prazdny radek)
sub head { my ($head) = split(/\n\n/, $_[0]->{'data'}, 2); return $head; }

# Nahrada entity MailQueue (zaznamenava nastavene hodnoty) a tovarna entit.
package T48::Queue;
our $AUTOLOAD;
sub new      { return bless {set => {}, calls => []}, shift; }
sub flush    { push(@{$_[0]->{'calls'}}, 'flush') }
sub logit    { push(@{$_[0]->{'calls'}}, 'logit') }
sub commit   { push(@{$_[0]->{'calls'}}, 'commit') }
sub rollback { push(@{$_[0]->{'calls'}}, 'rollback') }
sub error    { return 0; }
sub DESTROY  { }

sub AUTOLOAD {
    my $self = shift;
    (my $name = $AUTOLOAD) =~ s/.*://;
    $self->{'set'}->{$name} = $_[0] if (@_);
    return $self->{'set'}->{$name};
}

package T48::Entities;
sub new { return bless {created => []}, shift; }

sub createEntityObject {
    my ($self, $entity, $opts) = @_;
    my $o = T48::Queue->new;
    $o->{'entity'} = $entity;
    $o->{'opts'}   = $opts;
    $o->{'set'}->{'mid'} = $opts if (defined($opts) and !ref($opts));
    push(@{$self->{'created'}}, $o);
    return $o;
}
sub last { return $_[0]->{'created'}->[-1]; }

# stav, ktery sluzba radku nastavila (podle mid)
sub status {
    my ($self, $mid) = @_;
    my ($o) = grep { defined($_->{'opts'}) and !ref($_->{'opts'}) and $_->{'opts'} eq $mid and defined($_->{'set'}->{'sendstatus'}) } reverse(@{$self->{'created'}});
    return ($o ? $o->{'set'}->{'sendstatus'} : undef);
}

# Nahrada Libs::MyDBI: select vraci pripravene radky fronty, zamek spojeni zaznamenava volani.
package T48::Sth;
sub new { my ($class, @rows) = @_; return bless {rows => [@rows]}, $class; }
sub fetchrow { my $r = shift(@{$_[0]->{'rows'}}); return ($r ? @{$r} : ()); }
sub finish   { return 1; }

package T48::DBI;
sub new { my ($class, %a) = @_; return bless {rows => [], selects => [], lock => 1, calls => [], %a}, $class; }
sub getDbDriver { return 'mariadb'; }
sub select { my ($self, $dbid, $sql) = @_; push(@{$self->{'selects'}}, $sql); return T48::Sth->new(@{$self->{'rows'}}); }
sub sessionLock   { my ($self, $dbid, $name) = @_; push(@{$self->{'calls'}}, "lock:$dbid:$name");   return $self->{'lock'}; }
sub sessionUnlock { my ($self, $dbid, $name) = @_; push(@{$self->{'calls'}}, "unlock:$dbid:$name"); return 1; }
sub update { my ($self, $dbid, $sql, $bind) = @_; push(@{$self->{'updates'}}, [$dbid, $sql, [@{$bind}]]); return 1; }
sub commit { my ($self, $dbid) = @_; push(@{$self->{'updates'}}, ['commit', $dbid]); return 1; }

# Nahrada vzhledu, jehoz render skonci vyjimkou.
package T48::DyingWeb;
sub new { return bless {}, shift; }
sub genTmpl               { die "render spadl\n"; }
sub rb                    { return "Predmet"; }
sub getResourceBundleList { return []; }

package main;

# --- pomocne funkce -------------------------------------------------------------------------------------------------

sub slurp { return PWE::TestWeb::slurp(@_); }
sub put   { return PWE::TestWeb::put(@_); }
sub mode  { my @s = stat($_[0]); return (@s ? sprintf('%04o', $s[2] & 07777) : 'chybi'); }

# Spusti blok jako subtest; vyjimka uvnitr = selhani bloku. Po bloku vrati stav, ktery mohl zmenit.
sub section {
    my ($name, $code) = @_;
    subtest $name => sub {
        my $ok = eval { $code->(); 1 };
        fail("$name: vyjimka: $@") unless ($ok);
        done_testing();
    };
    $Services::Email::Email::NOW = undef;
    T48::SMTP::reset();
    $SYSWRITE_MODE = undef;
    $RENAME_HOOK   = undef;
    return;
}

# cas fronty v souborech
sub at { $Services::Email::Email::NOW = $_[0]; return; }

sub with_smtp {
    my $code = shift;
    no warnings 'redefine';
    local *Net::SMTP::new = sub { shift; return T48::SMTP->new(@_); };
    @T48::SMTP::SENT = ();
    return $code->();
}
sub subjects { return map { my ($s) = ($_->{'data'} =~ /^Subject: ([^\r\n]*)/m); $s } @T48::SMTP::SENT; }

# Rozlozi soubor zpravy fronty: radek "PWEMAIL1 <zarazeno> <started>", pole "<nazev> <delka>\n<hodnota>\n", "end\n".
sub parse_msg {
    my ($path) = @_;
    my $data = slurp($path);
    return undef unless ($data =~ s/\APWEMAIL1 ([0-9]+) ([0-9]+)\n//);
    my %m = (created => $1 + 0, started => $2 + 0);
    while ($data ne "end\n") {
        return undef unless ($data =~ s/\A([a-z]+) ([0-9]+)\n//);
        my ($field, $length) = ($1, $2);
        return undef if (exists($m{$field}) or length($data) < $length + 1);
        $m{$field} = substr($data, 0, $length, '');
        return undef unless ($data =~ s/\A\n//);
    }
    return \%m;
}

# pole souboru zpravy tak, jak ho popisuje dokumentace sluzby
sub field { my ($name, $value) = @_; return "$name " . length($value) . "\n$value\n"; }

# cast zpravy s MIME hlavickami -> (hlavicky, dekodovane telo bez koncoveho noveho radku)
sub part {
    my ($part) = @_;
    my ($head, $body) = split(/\n\n/, (defined($part) ? $part : ''), 2);
    my $text = MIME::QuotedPrint::decode_qp(defined($body) ? $body : '');
    $text =~ s/\n\z//;
    return ($head, $text);
}

# hodnota hlavicky vcetne pokracovacich radku
sub header {
    my ($head, $name) = @_;
    my ($value) = ($head =~ /^\Q$name\E: ([^\r\n]*(?:\r?\n[ \t][^\r\n]*)*)/mi);
    return $value;
}

# dekoduje zakodovana slova RFC 2047 (UTF-8, Q) v hodnote hlavicky
sub mime_decode {
    my ($value) = @_;
    return undef unless (defined($value));
    $value =~ s/\r?\n([ \t])/$1/g;
    $value =~ s/(\?=)[ \t]+(=\?)/$1$2/g;
    $value =~ s/=\?UTF-8\?Q\?([^?]*)\?=/my $w = $1; $w =~ tr{_}{ }; $w =~ s{=([0-9A-F]{2})}{chr(hex($1))}ge; $w/ge;
    return $value;
}

# Testovaci SMTP server (potomek): kazde prijate spojeni zapise do souboru <adresar>/session-<poradi>.txt.
sub smtp_server {
    my ($dir) = @_;
    File::Path::make_path($dir);
    my $srv = IO::Socket::INET->new(Listen => 16, LocalAddr => '127.0.0.1', LocalPort => 0, Proto => 'tcp', ReuseAddr => 1) or return;
    my $port = $srv->sockport;
    my $pid  = fork();
    return unless (defined($pid));
    if ($pid == 0) {
        $SIG{'TERM'} = 'DEFAULT';
        $SIG{'PIPE'} = 'IGNORE';
        alarm(300);
        my $count = 0;
        while (my $c = $srv->accept) {
            $count++;
            my ($log, $data) = ('', 0);
            print $c "220 test ESMTP\r\n";
            while (my $line = <$c>) {
                $log .= $line;
                if ($data) {
                    if ($line =~ /^\.\r?\n$/) { $data = 0; print $c "250 OK queued\r\n"; }
                    next;
                }
                if    ($line =~ /^EHLO/i) { print $c "250-test\r\n250 8BITMIME\r\n"; }
                elsif ($line =~ /^DATA/i) { $data = 1; print $c "354 go\r\n"; }
                elsif ($line =~ /^QUIT/i) { print $c "221 bye\r\n"; last; }
                else                      { print $c "250 OK\r\n"; }
            }
            close($c);
            if (open(my $fh, '>', "$dir/session-$count.tmp")) {
                binmode($fh);
                print $fh $log;
                close($fh);
                CORE::rename("$dir/session-$count.tmp", "$dir/session-$count.txt");
            }
        }
        POSIX::_exit(0);
    }
    close($srv);
    push(@SERVERS, $pid);
    return ($port, $pid);
}

# Testovaci SMTP server (potomek) s danymi odpovedmi: N-te spojeni se ridi N-tym hashem seznamu @scripts
# (dalsi spojeni poslednim). Klice hashe: mail, rcpt, data (prikaz DATA), end (konec zpravy) = cela odpoved
# "<kod> <text>" (i vice radku oddelenych CRLF), nebo 'close' = server spojeni bez odpovedi ukonci.
# Prikaz bez klice dostane 250 (DATA 354).
sub smtp_script_server {
    my (@scripts) = @_;
    my $srv = IO::Socket::INET->new(Listen => 16, LocalAddr => '127.0.0.1', LocalPort => 0, Proto => 'tcp', ReuseAddr => 1) or return;
    my $port = $srv->sockport;
    my $pid  = fork();
    return unless (defined($pid));
    if ($pid == 0) {
        $SIG{'TERM'} = 'DEFAULT';
        $SIG{'PIPE'} = 'IGNORE';
        alarm(300);
        my $count = 0;
        while (my $c = $srv->accept) {
            my $script = $scripts[$count < @scripts ? $count : $#scripts] || {};
            $count++;
            my $data  = 0;
            my $reply = sub {
                my ($key, $default) = @_;
                my $r = (defined($script->{$key}) ? $script->{$key} : $default);
                return 0 if ($r eq 'close');
                print $c "$r\r\n";
                return 1;
            };
            print $c "220 test ESMTP\r\n";
            while (my $line = <$c>) {
                if ($data) {
                    next unless ($line =~ /^\.\r?\n$/);
                    $data = 0;
                    last unless ($reply->('end', '250 OK queued'));
                    next;
                }
                if    ($line =~ /^EHLO/i)      { print $c "250-test\r\n250 ENHANCEDSTATUSCODES\r\n"; }
                elsif ($line =~ /^MAIL FROM/i) { last unless ($reply->('mail', '250 2.1.0 OK')); }
                elsif ($line =~ /^RCPT TO/i)   { last unless ($reply->('rcpt', '250 2.1.5 OK')); }
                elsif ($line =~ /^DATA/i)      { last unless ($reply->('data', '354 go')); $data = 1 unless (defined($script->{'data'})); }
                elsif ($line =~ /^QUIT/i)      { print $c "221 bye\r\n"; last; }
                else                           { print $c "250 OK\r\n"; }
            }
            close($c);
        }
        POSIX::_exit(0);
    }
    close($srv);
    push(@SERVERS, $pid);
    return ($port, $pid);
}

# pocka na soubory spojeni testovaciho serveru a vrati jejich obsah
sub sessions {
    my ($dir, $count) = @_;
    my $end = Time::HiRes::time() + 15;
    while (Time::HiRes::time() < $end) {
        last if (scalar(grep { -f "$dir/session-$_.txt" } 1 .. $count) == $count);
        select(undef, undef, undef, 0.05);
    }
    return map { slurp("$dir/session-$_.txt") } grep { -f "$dir/session-$_.txt" } 1 .. $count;
}

# spojeni -> { commands => [prikazy klienta pred zpravou], message => zprava (s CRLF, jak prisla), after => prikazy za ni }
sub session {
    my ($log) = @_;
    return undef unless (defined($log) and $log =~ /\A(.*?)^DATA\r\n(.*?\r\n)\.\r\n(.*)\z/ms);
    my ($before, $message, $after) = ($1, $2, $3);
    return {commands => [split(/\r\n/, $before)], message => $message, after => [split(/\r\n/, $after)]};
}

# --- web bez databaze ------------------------------------------------------------------------------------------------

my $PAGE = <<'PAGE';
package Pages::order::order;

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $EMAIL);

sub new {
    my ($class, $self, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI = $dbi; $LOG = $log; $CONF = $conf; $USER = $user;
    $WEB = $web; $VALIDATE = $validate; $ENTITIES = $entities;

    $self->{'func'}->{$_} = [] foreach (qw(default send cron remind));

    $self->{'method'}->{'send'}           = ['POST'];
    $self->{'error'}->{'send'}            = "invalid";
    $self->{'rules'}->{'send'}->{'email'} = [['is_email', 'error_email', 'parameter']];
    $self->{'cli'}->{$_}                  = 1 foreach (qw(cron remind));

    bless $self, $class;
    return $self;
}

sub Service_Email {
    my ($self, $input) = @_;
    $EMAIL = $input;
}

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
}

sub out { my ($text) = @_; $WEB->printHttpHeader('type' => 'plain'); print $text; return; }

sub default { return out("ORDER"); }
sub invalid { return out("INVALID"); }

sub send {
    my $number = $USER->getParam('number', 0, '');
    my $ok     = $EMAIL->sendTemplate(
        to           => $USER->getParam('email', 0, ''),
        template     => "Pages/order/email_confirm.html",
        subject      => 'order.email_subject',
        subject_vars => {number => $number},
        lang         => $USER->getParam('mail_lang', 0, undef),
        vars         => {name => $USER->getParam('name', 0, ''), number => $number, total => 1234.5, note => ''},
    );
    return out("QUEUED " . ($ok ? 1 : 0) . " LANG " . $USER->getValue('language', undef, ''));
}

sub cron { return out("SENT " . $EMAIL->sendAllEmail(limit => 50)); }

# e-mail zalozeny ulohou z prikazove radky: jazyk urcuje prijemce, ne request
sub remind {
    my $ok = $EMAIL->sendTemplate(
        to           => 'eva@example.com',
        template     => "Pages/order/email_text.html",
        subject      => 'order.email_subject',
        subject_vars => {number => 9},
        lang         => 'EN',
        vars         => {name => 'Eva'},
    );
    return out("QUEUED " . ($ok ? 1 : 0) . " LANG " . $USER->getValue('language', undef, ''));
}

1;
PAGE

(my $OTHER = $PAGE) =~ s/Pages::order::order/Pages::other::other/;

my %FILES = (
    'Pages/order/order.pm' => $PAGE,
    'Pages/other/other.pm' => $OTHER,

    'Pages/order/rb.tmpl' => <<"RB",
[% SET rb.order.title = "Objedn\xc3\xa1vka" %]
[% SET rb.order.email_subject = "Potvrzen\xc3\xad objedn\xc3\xa1vky %{number} \xe2\x80\x93 d\xc4\x9bkujeme" %]
[% SET rb.order.email_hello = "Dobr\xc3\xbd den" %]
[% SET rb.order.email_total = "Celkem" %]
[% SET rb.order.email_link = "Zobrazit objedn\xc3\xa1vku" %]
[% SET rb.order.only_cze = "Jen \xc4\x8desky" %]

RB
    'Pages/order/rb_EN.tmpl' => <<"RB",
[% SET rb.order.title = "Order" %]
[% SET rb.order.email_subject = "Order %{number} confirmed" %]
[% SET rb.order.email_hello = "Hello" %]
[% SET rb.order.email_total = "Total" %]
[% SET rb.order.email_link = "Show the order" %]

RB
    'Pages/other/rb.tmpl'    => "[% SET rb.other.title = \"Jin\xc3\xa1 str\xc3\xa1nka\" %]\n[% SET rb.other.subject = \"Zpr\xc3\xa1va z jin\xc3\xa9 str\xc3\xa1nky\" %]\n\n",
    'Pages/other/rb_EN.tmpl' => "[% SET rb.other.title = \"Other page\" %]\n[% SET rb.other.subject = \"Message from the other page\" %]\n\n",

    'Pages/order/email_confirm.html' => <<'TMPL',
[% PROCESS templates/resource_bundle.tmpl %]
<html>
<head><title>[% rb.order.title | html %]</title><style>p { color: #333; }</style></head>
<body>
<h1>[% rb.order.email_hello | html %], [% name | html %]</h1>
<p>[% rb.order.only_cze | html %] ([% use_language %]/[% lang_code %]/[% script_page %])</p>
<table>
<tr><td>[% rb.order.email_total | html %]:</td><td>[% total | number(2) %]</td></tr>
</table>
<p><a href="https://test.local/?page=order&amp;id=[% number | uri %]">[% rb.order.email_link | html %]</a></p>
<p>[% note | html %]</p>
<p>csrf=[[% csrf_token %]] sid=[[% cookie_id %]]</p>
</body>
</html>
TMPL

    'Pages/order/email_rich.html' => <<'TMPL',
<!-- komentar: do textu nepatri -->
<div>Prvni<br>druhy radek&nbsp;s&nbsp;mezerou</div>
<ul><li>jedna</li><li>dv&#283; &amp; t&#x159;i</li></ul>
<table>
  <tr><th>Zbozi</th><th>Cena</th></tr>
  <tr><td>Caj</td><td>120</td></tr>
  <tr><td>Kava</td><td>90</td></tr>
</table>
<p>Odkaz: <a href="mailto:info@example.cz">info@example.cz</a>, <a href='https://example.cz/x'>https://example.cz/x</a>,
<a class="btn" href="https://example.cz/kosik?a=1&amp;b=2"><b>kosik</b></a>, <a href="#kotva">kotva</a>, <a href="javascript:alert(1)">skript</a></p>
<script>alert("ne")</script>
<p>&copy; 2026 &ndash; &euro; &neznama; &#0; 1 &lt; 2</p>
TMPL

    'Pages/order/email_text.html' => <<'TMPL',
[% PROCESS templates/resource_bundle.tmpl %]
<p>[% rb.order.email_hello | html %], <b>[% name | html %]</b></p>
TMPL
    'Pages/order/email_text.txt.tmpl' => "[% PROCESS templates/resource_bundle.tmpl %]\n[% rb.order.email_hello %], [% name %]!\n\nText psany rucne = bez znacek.\n-- \nPWE\n",
    'Pages/order/email_plain.txt.tmpl' => "Jiny text pro [% name %].\n",

    'Pages/order/email_empty.html' => "[% IF 0 %]nic[% END %]\n",
    'Pages/order/email_bad.html'   => "<p>[% IF %]</p>\n",
    'Pages/order/email_wire.html'  => "<p>Dobr\xc3\xbd den, [% name | html %]</p>\n<pre>[% note | html %]</pre>\n",

    'static/a.txt' => "STATIC\n",
);

my %WEBCONF = (
    pwe  => {default_page => 'order', core_services => ['Throttle', 'Email']},
    http => {detect_language => 0},
);

my $WEBDIR = PWE::TestWeb::create(
    "$TMP/web",
    name  => 'T48',
    conf  => {%WEBCONF, email => {storage => 'file', dir => 'sessions/mailqueue/', from => 'shop@test.local', max_bytes => 10485760, max_files => 10000, claim_timeout => 900, failed_days => 30}},
    files => {%FILES},
);

my $E = PWE::TestEnv->boot(app => $WEBDIR, core => $ROOT, logout => 'ramdisk/t48.log', loglevel => 4);
my ($CONF, $LOG, $V, $USER, $WEB) = @{$E}{qw(CONF LOG VALIDATE USER WEB)};
my $LOGFILE = "${WEBDIR}ramdisk/t48.log";
my $QDIR    = "${WEBDIR}sessions/mailqueue/";
my $T0      = 1900000000;    # cas fronty, od ktereho testy pocitaji

sub log_mark  { return length(slurp($LOGFILE)); }
sub log_since { return substr(slurp($LOGFILE), $_[0]); }

sub req { my (%r) = @_; return PWE::TestEnv::request($E, page => 'order', func => 'default', %r); }
sub fin { PWE::TestEnv::finish($E); return; }

# nova instance sluzby; bez voleb nad objekty enginu (konstruktor nastavuje spolecne promenne modulu)
sub service {
    my (%o) = @_;
    return Services::Email::Email->new($CONF, $LOG, $V, map { exists($o{lc($_)}) ? $o{lc($_)} : $E->{$_} } qw(DBI ENTITIES USER WEB));
}

sub qfiles {
    my ($sub, $dir) = @_;
    $dir = $QDIR unless (defined($dir));
    my @names;
    if (opendir(my $dh, "$dir$sub")) {
        @names = sort grep { !/\A\.\.?\z/ } readdir($dh);
        closedir($dh);
    }
    return @names;
}
sub qcount { my ($dir) = @_; return join(' ', map { "$_=" . scalar(qfiles($_, $dir)) } qw(tmp new work failed)); }
sub qreset { File::Path::remove_tree($QDIR); return; }
sub queued { return map { parse_msg("${QDIR}new/$_") } qfiles('new'); }

sub name_parts {
    my ($name) = @_;
    return undef unless (defined($name) and $name =~ /\A([0-9]{17})-([0-9]{11})-([0-9]{4})-([0-9a-f]{24})\.msg\z/);
    return {order => $1, ready => $2 + 0, tries => $3 + 0, id => $4};
}

# Zapise do fronty soubor zpravy rucne (zprava, kterou by sluzba sama nezaradila).
sub put_msg {
    my (%f) = @_;
    my $order = delete($f{'order'});
    my $id    = delete($f{'id'});
    my $raw   = delete($f{'raw'});
    my $data  = "PWEMAIL1 $T0 $T0\n" . join('', map { field($_, $f{$_}) } grep { defined($f{$_}) } qw(from to cc bcc replyto returnpath errorto subject text textalt attachment)) . "end\n";
    my $name  = sprintf('%017d-%011d-%04d-%s.msg', $order, $T0, 0, $id);
    put("${QDIR}new/$name", (defined($raw) ? $raw : $data));
    chmod(0600, "${QDIR}new/$name");
    return $name;
}

# telo se znackou, ktera se nesmi objevit v logu
my $BODY = "Content-Type: text/plain; charset=UTF-8\n\nTAJNE-48 telo zpravy";
my %MAIL = (from => 'shop@test.local', to => 'jan@example.cz', text => $BODY);

my %ORDER = (
    template     => 'Pages/order/email_confirm.html',
    subject      => 'order.email_subject',
    subject_vars => {number => '2026/001'},
    vars         => {name => "Jan Nov\xc3\xa1k", total => 1234.5, number => '2026/001', note => "Pozn\xc3\xa1mka TAJNE-48 <b> & \"uvozovky\""},
);
my $SUBJECT_CZE = "Potvrzen\xc3\xad objedn\xc3\xa1vky 2026/001 \xe2\x80\x93 d\xc4\x9bkujeme";
my $SUBJECT_EN  = "Order 2026/001 confirmed";

my $HTML_CZE = <<"HTML";
<html>
<head><title>Objedn\xc3\xa1vka</title><style>p { color: #333; }</style></head>
<body>
<h1>Dobr\xc3\xbd den, Jan Nov\xc3\xa1k</h1>
<p>Jen \xc4\x8desky (CZE/cs/order)</p>
<table>
<tr><td>Celkem:</td><td>1\xc2\xa0234,50</td></tr>
</table>
<p><a href="https://test.local/?page=order&amp;id=2026%2F001">Zobrazit objedn\xc3\xa1vku</a></p>
<p>Pozn\xc3\xa1mka TAJNE-48 &lt;b&gt; &amp; &quot;uvozovky&quot;</p>
<p>csrf=[] sid=[]</p>
</body>
</html>
HTML
chomp($HTML_CZE);

my $TEXT_CZE = <<"TEXT";
Dobr\xc3\xbd den, Jan Nov\xc3\xa1k

Jen \xc4\x8desky (CZE/cs/order)

Celkem: 1\xc2\xa0234,50

Zobrazit objedn\xc3\xa1vku (https://test.local/?page=order&id=2026%2F001)

Pozn\xc3\xa1mka TAJNE-48 <b> & "uvozovky"

csrf=[] sid=[]
TEXT
chomp($TEXT_CZE);

my $HTML_EN = <<"HTML";
<html>
<head><title>Order</title><style>p { color: #333; }</style></head>
<body>
<h1>Hello, Jan Nov\xc3\xa1k</h1>
<p>Jen \xc4\x8desky (EN/en/order)</p>
<table>
<tr><td>Total:</td><td>1,234.50</td></tr>
</table>
<p><a href="https://test.local/?page=order&amp;id=2026%2F001">Show the order</a></p>
<p>Pozn\xc3\xa1mka TAJNE-48 &lt;b&gt; &amp; &quot;uvozovky&quot;</p>
<p>csrf=[] sid=[]</p>
</body>
</html>
HTML
chomp($HTML_EN);

my $HEAD_HTML = "Content-Type: text/html; charset=UTF-8\nContent-Transfer-Encoding: quoted-printable";
my $HEAD_TEXT = "Content-Type: text/plain; charset=UTF-8\nContent-Transfer-Encoding: quoted-printable";

ok($E->{'SERVICES'}->isExistService('Email'), 'sluzba Email z enginu je nactena na webu bez databaze (pwe.core_services)');
isa_ok($E->{'SERVICES'}->getServiceObject('Email'), 'Services::Email::Email');
ok($E->{'PAGES'}->isExistPage('order'), 'stranka s injektazi Service_Email je nactena');
ok(!-e $QDIR, 'nacteni sluzby adresar fronty nezaklada');
{
    my $S = service();
    ok(!$S->can('newRequest') && !$S->can('flush') && !$S->can('autostart'), 'sluzba nema zadny hook requestu ani startu');
}

# =====================================================================================================
# A. sendTemplate
# =====================================================================================================
section 'A1 sendTemplate: e-mail v jazyce requestu' => sub {
    my $S = service();
    qreset();
    req();
    at($T0);
    my $mark = log_mark();

    is($S->sendTemplate(to => 'jan@example.cz', %ORDER), 1, 'sendTemplate vraci 1');
    my @m = queued();
    is(scalar(@m), 1, 've fronte je jedna zprava') or return;
    my $m = $m[0];
    is_deeply([sort keys %{$m}], [qw(created from started subject text textalt to)], 'zprava ma jen vyplnena pole');
    is($m->{'to'},      'jan@example.cz',  'prijemce');
    is($m->{'from'},    'shop@test.local', 'odesilatel z conf email.from');
    is($m->{'subject'}, $SUBJECT_CZE,      'predmet z textu stranky s dosazenou hodnotou, v UTF-8');

    my ($head, $html) = part($m->{'text'});
    is($head, $HEAD_HTML, 'hlavni telo je HTML v UTF-8, quoted-printable');
    is($html, $HTML_CZE,  'HTML: texty stranky v jazyce requestu, promenne sablony, prazdny token CSRF');
    like($m->{'text'}, qr/\n\z/, 'telo konci novym radkem');
    unlike($m->{'text'}, qr/[^\x09\x0a\x20-\x7e]/, 'zakodovane telo je 7bitove');
    is_deeply([grep { length($_) > 76 } split(/\n/, $m->{'text'})], [], 'radky zakodovaneho tela maji nejvys 76 znaku');

    ($head, my $text) = part($m->{'textalt'});
    is($head, $HEAD_TEXT, 'alternativni telo je prosty text v UTF-8, quoted-printable');
    is($text, $TEXT_CZE,  'text odvozeny z HTML: odstavce, radek tabulky, odkaz s adresou, znaky misto entit');
    unlike($m->{'textalt'}, qr/[^\x09\x0a\x20-\x7e]/, 'zakodovany text je 7bitovy');

    like(log_since($mark), qr/\[I\][^\n]*ADD email to queue from:shop\@test\.local to:jan\@example\.cz/, 'zarazeni je v logu s adresami');
    is($USER->getValue('language', undef, ''), 'CZE', 'jazyk requestu zustava');
    fin();
};

section 'A2 sendTemplate: jiny jazyk nez jazyk requestu' => sub {
    my $S = service();
    qreset();
    req();
    at($T0);

    my @state = qw(language language_set language_detected page func);
    is($USER->getValue('language', undef, ''), 'CZE', 'request je cesky');
    is($WEB->rb('order.title'), "Objedn\xc3\xa1vka", 'text requestu pred volanim');
    my %before = map { $_ => $USER->{$_} } @state;

    is($S->sendTemplate(to => 'john@example.com', %ORDER, lang => 'EN'), 1, 'sendTemplate s volbou lang');
    my ($m) = queued();
    ok($m, 'zprava je ve fronte') or return;
    is($m->{'subject'}, $SUBJECT_EN, 'predmet je v jazyce e-mailu');
    my (undef, $html) = part($m->{'text'});
    is($html, $HTML_EN, 'HTML v jazyce e-mailu: texty, use_language, lang_code, filtr number; chybejici text z vychoziho jazyka');
    my (undef, $text) = part($m->{'textalt'});
    like($text, qr/\AHello, Jan Nov\xc3\xa1k\n\n.*^Total: 1,234\.50$/ms, 'textova cast je ve stejnem jazyce');

    is_deeply({map { $_ => $USER->{$_} } @state}, \%before, 'jazyk a stranka requestu jsou po volani stejne jako pred nim');
    is($WEB->rb('order.title'), "Objedn\xc3\xa1vka", 'texty requestu jsou dal v jazyce requestu');
    is($WEB->genTmpl(\'[% PROCESS templates/resource_bundle.tmpl %][% rb.order.email_hello %]|[% use_language %]|[% 1234.5 | number(2) %]'), "Dobr\xc3\xbd den|CZE|1\xc2\xa0234,50", 'dalsi sablona requestu se renderuje v jazyce requestu');
    fin();

    # anglicky request, cesky e-mail
    req();
    $USER->setLanguage('EN');
    qreset();
    is($S->sendTemplate(to => 'jan@example.cz', %ORDER, lang => 'CZE'), 1, 'anglicky request, cesky e-mail');
    ($m) = queued();
    is($m->{'subject'}, $SUBJECT_CZE, 'predmet cesky');
    (undef, $html) = part($m->{'text'});
    is($html, $HTML_CZE, 'HTML cesky');
    is($USER->getValue('language', undef, ''), 'EN', 'request zustava anglicky');
    is($WEB->rb('order.title'), 'Order', 'texty requestu jsou dal anglicky');

    qreset();
    is($S->sendTemplate(to => 'john@example.com', %ORDER), 1, 'bez volby lang');
    ($m) = queued();
    is($m->{'subject'}, $SUBJECT_EN, 'plati jazyk requestu');

    # jazyk, ktery web nema
    qreset();
    my $mark = log_mark();
    is($S->sendTemplate(to => 'jan@example.cz', %ORDER, lang => 'DE'), 1, 'jazyk mimo http.languages e-mail nezastavi');
    ($m) = queued();
    is($m->{'subject'}, $SUBJECT_CZE, 'pouzije se vychozi jazyk webu');
    like(log_since($mark), qr/\[W\][^\n]*sendTemplate: jazyk DE neni v conf http\.languages/, 'varovani v logu');
    is($USER->getValue('language', undef, ''), 'EN', 'request zustava anglicky i potom');
    fin();
};

section 'A3 sendTemplate: texty stranky sablony a volba page' => sub {
    my $S = service();
    qreset();
    req(page => 'other');
    at($T0);

    is($WEB->rb('other.title'), "Jin\xc3\xa1 str\xc3\xa1nka", 'request jine stranky ma jeji texty');
    is($WEB->rb('order.title'), '[order.title]', '... a texty stranky order nema');

    is($S->sendTemplate(to => 'jan@example.cz', %ORDER), 1, 'sablona z Pages/order z requestu jine stranky');
    my ($m) = queued();
    ok($m, 'zprava je ve fronte') or return;
    is($m->{'subject'}, $SUBJECT_CZE, 'predmet z textu stranky, ktere sablona patri');
    my (undef, $html) = part($m->{'text'});
    is($html, $HTML_CZE, 'sablona dostala texty sve stranky');
    is($USER->getValue('page', undef, ''), 'other', 'stranka requestu je po volani stejna');
    is($WEB->rb('other.title'), "Jin\xc3\xa1 str\xc3\xa1nka", 'texty requestu jsou dal texty jeho stranky');

    qreset();
    is($S->sendTemplate(to => 'jan@example.cz', %ORDER, page => 'other', subject => 'other.subject', lang => 'EN'), 1, 'volba page');
    ($m) = queued();
    is($m->{'subject'}, 'Message from the other page', 'predmet z textu zvolene stranky v jazyce e-mailu');
    (undef, $html) = part($m->{'text'});
    like($html, qr/<h1>, Jan Nov\xc3\xa1k<\/h1>\n<p> \(EN\/en\/other\)<\/p>/, 'sablona dostala texty zvolene stranky (texty stranky order chybi)');

    foreach my $page ('a/b', '../order', ['order'], '9x') {
        qreset();
        is(eval { $S->sendTemplate(to => 'jan@example.cz', %ORDER, page => $page) }, undef, 'neplatna volba page: ' . (ref($page) ? 'odkaz' : $page));
        is(qcount(), 'tmp=0 new=0 work=0 failed=0', '... nic se nezaradi');
    }
    fin();
};

section 'A4 sendTemplate: predmet' => sub {
    my $S = service();
    req();
    at($T0);
    my %base = (to => 'jan@example.cz', template => 'Pages/order/email_text.html', vars => {name => 'Jan'});
    my $subject_of = sub {
        qreset();
        my $r = eval { $S->sendTemplate(%base, @_) };
        diag($@) if ($@);
        my ($m) = queued();
        return ($r, ($m ? $m->{'subject'} : undef));
    };

    is_deeply([$subject_of->(subject_text => "P\xc5\x99\xc3\xadm\xc3\xbd p\xc5\x99edm\xc4\x9bt")], [1, "P\xc5\x99\xc3\xadm\xc3\xbd p\xc5\x99edm\xc4\x9bt"], 'predmet zadany primo');

    my $chars = "P\xc5\x99edm\xc4\x9bt";
    utf8::decode($chars);
    is_deeply([$subject_of->(subject_text => $chars)], [1, "P\xc5\x99edm\xc4\x9bt"], 'znakovy retezec se ulozi jako UTF-8');

    is_deeply(
        [$subject_of->(subject_text => "Dotaz\r\nBcc: evil\@example.cz\r\n\r\nTelo od utocnika\x00\x07\x1b[31m\ttab")],
        [1, "Dotaz Bcc: evil\@example.cz Telo od utocnika[31m tab"],
        'predmet zadany primo je jeden radek bez ridicich znaku'
    );
    is_deeply(
        [$subject_of->(subject => 'order.email_subject', subject_vars => {number => "7\r\nBcc: evil\@example.cz\n"})],
        [1, "Potvrzen\xc3\xad objedn\xc3\xa1vky 7 Bcc: evil\@example.cz \xe2\x80\x93 d\xc4\x9bkujeme"],
        'hodnota dosazena do textu predmetu radek nezalomi'
    );
    is_deeply([$subject_of->(subject => 'order.email_subject')], [1, "Potvrzen\xc3\xad objedn\xc3\xa1vky %{number} \xe2\x80\x93 d\xc4\x9bkujeme"], 'misto bez hodnoty zustava v textu');
    is_deeply([$subject_of->(subject => 'order.title', lang => 'EN')], [1, 'Order'], 'klic textu v jazyce e-mailu');

    foreach my $case (
        ['obe volby',                  qr/prave jedna z voleb subject/,        subject      => 'order.email_subject', subject_text => 'X'],
        ['zadna volba',                qr/prave jedna z voleb subject/],
        ['prazdny text',               qr/prave jedna z voleb subject/,        subject_text => ''],
        ['jen bile znaky',             qr/predmet je prazdny/,                 subject_text => " \r\n\t "],
        ['odkaz misto textu',          qr/prave jedna z voleb subject/,        subject_text => ['x']],
        ['klic, ktery v textech neni', qr/neni v resource bundlu stranky 'order' \(jazyk CZE\)/, subject => 'order.neexistuje'],
        ['klic na vetev textu',        qr/neni v resource bundlu/,             subject      => 'order'],
        ['klic s novym radkem',        qr/volba subject musi byt klic textu/,  subject      => "order.email_subject\nBcc: evil\@example.cz"],
        ['klic s mezerou',             qr/volba subject musi byt klic textu/,  subject      => 'order email_subject'],
        ['subject_vars neni hash',     qr/volba subject_vars musi byt odkaz/,  subject      => 'order.email_subject', subject_vars => 'x'],
      )
    {
        my ($name, $why, @opt) = @{$case};
        my $mark = log_mark();
        my ($r, $subject) = $subject_of->(@opt);
        is($r, undef, "predmet - $name: sendTemplate vraci undef");
        is(qcount(), 'tmp=0 new=0 work=0 failed=0', '... nic se nezaradi');
        my $log = log_since($mark);
        like($log, qr/\[E\][^\n]*Email: sendTemplate: [^\n]*$why/, '... duvod je v logu');
        unlike($log, qr/^Bcc:/m, '... a log zustava po radcich');
    }
    fin();
};

section 'A5 sendTemplate: adresy a pokusy o vlozeni hlavicek' => sub {
    my $S = service();
    req();
    at($T0);
    my %base = (to => 'jan@example.cz', template => 'Pages/order/email_text.html', subject_text => 'S', vars => {name => 'Jan'});

    # hodnota s koncem radku v kterekoli adrese e-mail nezaradi
    foreach my $field (qw(to cc bcc from replyto returnpath errorto)) {
        foreach my $value ("ok\@example.cz\r\nBcc: evil\@example.cz", "ok\@example.cz\nevil\@example.cz", "Jan <ok\@example.cz>\r\n", "ok\@example.cz\x00") {
            qreset();
            my $mark = log_mark();
            my $r    = eval { $S->sendTemplate(%base, $field => $value) };
            is($@, '', "$field s ridicim znakem: bez vyjimky");
            is($r, undef, '... sendTemplate vraci undef');
            is(qcount(), 'tmp=0 new=0 work=0 failed=0', '... nic se nezaradi');
            my $log = log_since($mark);
            like($log, qr/\[E\][^\n]*Email: sendTemplate: [^\n]*\b$field\b/, '... chyba v logu jmenuje volbu');
            unlike($log, qr/^Bcc:/m, '... a adresa log nezalomi');
        }
    }

    # neplatne adresy
    foreach my $value ('neni-adresa', 'a@', '@example.cz', 'a b@example.cz', 'jan@example.cz, ', ',jan@example.cz', 'Jan <jan@example.cz> <eva@example.cz>', 'jan@example.cz>, <eva@example.cz', '"Jan" <jan@example.cz> eva@example.cz', 'eva@example.cz <jan@example.cz>', 'Jan "Novak <jan@example.cz>', ('a' x 510) . '@example.cz', ['jan@example.cz', 'neni-adresa'], ['jan@example.cz', undef], [['jan@example.cz']], {a => 1}) {
        foreach my $field (qw(to cc bcc)) {
            qreset();
            is(eval { $S->sendTemplate(%base, $field => $value) }, undef, "neplatna adresa ve volbe $field: " . (ref($value) ? 'odkaz' : substr($value, 0, 40)));
            is(qcount(), 'tmp=0 new=0 work=0 failed=0', '... nic se nezaradi');
        }
    }
    foreach my $field (qw(from replyto returnpath errorto)) {
        foreach my $value ('neni-adresa', 'a@example.cz, b@example.cz', ['a@example.cz'], 'Jan <jan@example.cz> x') {
            qreset();
            my $mark = log_mark();
            is(eval { $S->sendTemplate(%base, $field => $value) }, undef, "volba $field musi byt prave jedna adresa: " . (ref($value) ? 'odkaz' : $value));
            is(qcount(), 'tmp=0 new=0 work=0 failed=0', '... nic se nezaradi');
            like(log_since($mark), qr/\[E\][^\n]*volba $field musi byt jedna platna adresa/, '... duvod je v logu');
        }
    }
    qreset();
    is(eval { $S->sendTemplate(%base, to => undef) }, undef, 'bez prijemce');
    is(eval { $S->sendTemplate(%base, to => []) },    undef, 'prazdny seznam prijemcu');
    is(eval { $S->sendTemplate(%base, to => '') },    undef, 'prazdny prijemce');
    is(qcount(), 'tmp=0 new=0 work=0 failed=0', '... nic se nezaradi');

    {
        my $mark = log_mark();
        is(eval { $S->sendTemplate(%base, reply_to => 'podpora@example.cz') }, undef, 'neznama volba (reply_to misto replyto) e-mail nezaradi');
        like(log_since($mark), qr/\[E\][^\n]*sendTemplate: neznama volba: reply_to/, '... a je v logu');
        is(qcount(), 'tmp=0 new=0 work=0 failed=0', '... nic se nezaradi');
    }

    # vice prijemcu a vsechny adresy
    qreset();
    is(
        $S->sendTemplate(
            %base,
            to         => ['a@example.cz', '"Novak, Jan" <jan@example.cz>'],
            cc         => 'c@example.cz, d@example.cz',
            bcc        => ['e@example.cz', "Eva \xc5\xa0\xc3\xa1rka <f\@example.cz>"],
            from       => "Obchod \xc5\xa0koda <obchod\@example.cz>",
            replyto    => 'Podpora <podpora@example.cz>',
            returnpath => 'bounce@example.cz',
            errorto    => 'err@example.cz',
        ),
        1,
        'vice prijemcu, kopie, skryte kopie a vsechny adresy'
    );
    my ($m) = queued();
    ok($m, 'zprava je ve fronte') or return;
    is($m->{'to'},         'a@example.cz, "Novak, Jan" <jan@example.cz>', 'to: pole adres jako seznam');
    is($m->{'cc'},         'c@example.cz, d@example.cz',                  'cc: seznam oddeleny carkou');
    is($m->{'bcc'},        "e\@example.cz, Eva \xc5\xa0\xc3\xa1rka <f\@example.cz>", 'bcc');
    is($m->{'from'},       "Obchod \xc5\xa0koda <obchod\@example.cz>",    'from se jmenem v UTF-8');
    is($m->{'replyto'},    'Podpora <podpora@example.cz>',                'replyto');
    is($m->{'returnpath'}, 'bounce@example.cz',                           'returnpath');
    is($m->{'errorto'},    'err@example.cz',                              'errorto');

    at($T0 + 1);
    is(with_smtp(sub { $S->sendAllEmail() }), 1, 'zprava odesla');
    my $sent = $T48::SMTP::SENT[0];
    is($sent->{'from'}, 'obchod@example.cz', 'obalka: odesilatel');
    is_deeply($sent->{'rcpt'}, [qw(a@example.cz jan@example.cz c@example.cz d@example.cz e@example.cz f@example.cz)], 'obalka: kazdy prijemce jednou');
    my $head = $sent->head();
    is(header($head, 'From'),        '=?UTF-8?Q?Obchod_=C5=A0koda?= <obchod@example.cz>',  'hlavicka From');
    is(header($head, 'To'),          "a\@example.cz,\n \"Novak, Jan\" <jan\@example.cz>",  'hlavicka To');
    is(header($head, 'Cc'),          "c\@example.cz,\n d\@example.cz",                     'hlavicka Cc');
    is(header($head, 'Reply-To'),    'Podpora <podpora@example.cz>',                       'hlavicka Reply-To');
    is(header($head, 'Return-Path'), '<bounce@example.cz>',                                'hlavicka Return-Path');
    is(header($head, 'Errors-To'),   'err@example.cz',                                     'hlavicka Errors-To');
    is(header($head, 'Bcc'),         undef,                                                'skryta kopie v hlavickach neni');
    unlike($head, qr/[^\x0a\x20-\x7e]/, 'hlavicky jsou 7bitove');

    # hodnota promenne sablony zustava v tele
    qreset();
    at($T0);
    is($S->sendTemplate(%base, vars => {name => "Jan\r\nBcc: evil\@example.cz\r\n\r\nX"}), 1, 'promenna sablony s konci radku');
    at($T0 + 1);
    is(with_smtp(sub { $S->sendAllEmail() }), 1, 'zprava odesla');
    $sent = $T48::SMTP::SENT[0];
    is_deeply($sent->{'rcpt'}, ['jan@example.cz'], 'obalka ma jen zadaneho prijemce');
    is(header($sent->head(), 'Bcc'), undef, 'hodnota promenne hlavicku nevlozi');
    like($sent->{'data'}, qr/^Content-Type: text\/html; charset=UTF-8\nContent-Transfer-Encoding: quoted-printable\n\n<p>Dobr=C3=BD den, <b>Jan\nBcc: evil\@example\.cz\n\nX<\/b><\/p>\n/m, 'hodnota je v tele za hlavickami casti (konce radku jako LF)');
    unlike($sent->{'data'}, qr/\r/, 'znak CR z promenne v tele neni');
    fin();
};

section 'A6 sendTemplate: HTML a textova cast' => sub {
    my $S = service();
    qreset();
    req();
    at($T0);

    is($S->sendTemplate(to => 'jan@example.cz', template => 'Pages/order/email_rich.html', subject_text => 'S'), 1, 'sablona bez promennych a bez textove verze');
    my ($m) = queued();
    ok($m, 'zprava je ve fronte') or return;
    my (undef, $text) = part($m->{'textalt'});
    is(
        $text,
        "Prvni\ndruhy radek s mezerou\n\n- jedna\n- dv\xc4\x9b & t\xc5\x99i\n\nZbozi Cena\nCaj 120\nKava 90\n\nOdkaz: info\@example.cz, https://example.cz/x, kosik (https://example.cz/kosik?a=1&b=2), kotva, skript\n\n\xc2\xa9 2026 \xe2\x80\x93 \xe2\x82\xac &neznama; &#0; 1 < 2",
        'text z HTML: br, seznam, radky tabulky, entity, odkazy; bez komentare a skriptu'
    );
    my (undef, $html) = part($m->{'text'});
    like($html, qr/\A<!-- komentar: do textu nepatri -->\n<div>Prvni<br>druhy/, 'HTML cast zustava tak, jak ji sablona vratila');

    # textova verze ze souboru se stejnym nazvem a priponou .txt.tmpl
    qreset();
    is($S->sendTemplate(to => 'jan@example.cz', template => 'Pages/order/email_text.html', subject_text => 'S', vars => {name => "Jan Nov\xc3\xa1k"}), 1, 'sablona s textovou verzi');
    ($m) = queued();
    (undef, $html) = part($m->{'text'});
    is($html, "<p>Dobr\xc3\xbd den, <b>Jan Nov\xc3\xa1k</b></p>", 'HTML cast');
    ((my $head), $text) = part($m->{'textalt'});
    is($head, $HEAD_TEXT, 'textova cast ma hlavicky prosteho textu');
    is($text, "Dobr\xc3\xbd den, Jan Nov\xc3\xa1k!\n\nText psany rucne = bez znacek.\n-- \nPWE", 'textova cast je ze sablony .txt.tmpl (radky zustavaji)');
    like($m->{'textalt'}, qr/^Text psany rucne =3D bez znacek\.\n--=20\nPWE\n\z/m, 'rovnitko a mezera na konci radku jsou zakodovane');

    is($S->sendTemplate(to => 'jan@example.cz', template => 'Pages/order/email_text.html', subject_text => 'S', vars => {name => 'Jan'}, lang => 'EN'), 1, 'textova verze v jinem jazyce');
    (undef, $text) = part((queued())[1]->{'textalt'});
    like($text, qr/\AHello, Jan!\n/, 'textova sablona dostala texty jazyka e-mailu');

    # volba template_text
    qreset();
    is($S->sendTemplate(to => 'jan@example.cz', template => 'Pages/order/email_text.html', template_text => 'Pages/order/email_plain.txt.tmpl', subject_text => 'S', vars => {name => 'Jan'}), 1, 'volba template_text');
    ($m) = queued();
    (undef, $text) = part($m->{'textalt'});
    is($text, 'Jiny text pro Jan.', 'textova cast je ze zvolene sablony');
    fin();
};

section 'A7 sendTemplate: chyby sablony a volani mimo engine' => sub {
    my $S = service();
    req();
    at($T0);
    my %base = (to => 'jan@example.cz', template => 'Pages/order/email_text.html', subject_text => 'S', vars => {name => 'Jan'});

    foreach my $case (
        ['sablona neexistuje',            qr/volba template musi byt cesta/,            template      => 'Pages/order/neni.html'],
        ['chybi volba template',          qr/volba template musi byt cesta/,            template      => undef],
        ['cesta s ..',                    qr/volba template musi byt cesta/,            template      => 'Pages/order/../order/email_text.html'],
        ['absolutni cesta',               qr/volba template musi byt cesta/,            template      => "${WEBDIR}Pages/order/email_text.html"],
        ['text sablony misto cesty',      qr/volba template musi byt cesta/,            template      => 'Dobry den [% name %]'],
        ['odkaz na text sablony',         qr/volba template musi byt cesta/,            template      => \'Dobry den'],
        ['soubor, ktery neni sablona',    qr/volba template musi byt cesta/,            template      => 'conf/web.conf'],
        ['sablona bez vystupu',           qr/email_empty\.html nevratila zadny text/,   template      => 'Pages/order/email_empty.html'],
        ['chyba v sablone',               qr/email_bad\.html nevratila zadny text/,     template      => 'Pages/order/email_bad.html'],
        ['textova sablona neexistuje',    qr/volba template_text musi byt cesta/,       template_text => 'Pages/order/neni.txt.tmpl'],
        ['textova sablona bez vystupu',   qr/email_empty\.html nevratila zadny text/,   template_text => 'Pages/order/email_empty.html'],
        ['vars neni hash',                qr/volba vars musi byt odkaz na hash/,        vars          => ['Jan']],
      )
    {
        my ($name, $why, @opt) = @{$case};
        qreset();
        my $mark = log_mark();
        my $r    = eval { $S->sendTemplate(%base, @opt) };
        is($@, '', "$name: bez vyjimky");
        is($r, undef, '... sendTemplate vraci undef');
        is(qcount(), 'tmp=0 new=0 work=0 failed=0', '... nic se nezaradi');
        like(log_since($mark), qr/\[E\][^\n]*Email: sendTemplate: [^\n]*$why/, '... duvod je v logu');
        is($USER->getValue('language', undef, ''), 'CZE', '... jazyk requestu zustava');
    }

    # sluzba bez objektu uzivatele a vzhledu
    {
        qreset();
        my $mark = log_mark();
        my $bare = service(user => undef, web => undef);
        my $r    = eval { $bare->sendTemplate(%base) };
        is($@, '', 'bez objektu enginu: bez vyjimky');
        is($r, undef, '... sendTemplate vraci undef');
        like(log_since($mark), qr/\[E\][^\n]*sendTemplate: sluzba nema objekt uzivatele a vzhledu/, '... duvod je v logu');
    }

    # vyjimka uprostred renderu: jazyk i stranka requestu se vrati
    {
        qreset();
        my $mark   = log_mark();
        my $broken = service(web => T48::DyingWeb->new);
        my %before = map { $_ => $USER->{$_} } qw(language page);
        my $r      = eval { $broken->sendTemplate(%base, lang => 'EN', page => 'other') };
        is($@, '', 'vyjimka pri renderu: sendTemplate ji nepusti dal');
        is($r, undef, '... a vraci undef');
        is_deeply({map { $_ => $USER->{$_} } qw(language page)}, \%before, '... jazyk a stranka requestu jsou stejne jako pred volanim');
        like(log_since($mark), qr/\[E\][^\n]*sendTemplate: vyjimka: render spadl/, '... vyjimka je v logu');
        is(qcount(), 'tmp=0 new=0 work=0 failed=0', '... nic se nezaradi');
    }
    service();
    fin();
};

section 'A8 sendTemplate: odesilatel a adresa pro odpoved z konfigurace' => sub {
    my $S = service();
    req();
    at($T0);
    my %base = (to => 'jan@example.cz', template => 'Pages/order/email_text.html', subject_text => 'S', vars => {name => 'Jan'});
    my $queued = sub {
        qreset();
        my $r = eval { $S->sendTemplate(%base, @_) };
        my ($m) = queued();
        return ($r, ($m ? ($m->{'from'}, $m->{'replyto'}) : ()));
    };

    local $CONF->{'web'}->{'email_from'}    = 'web@example.cz';
    local $CONF->{'web'}->{'company_email'} = 'firma@example.cz';
    is_deeply([$queued->()], [1, 'shop@test.local', undef], 'odesilatel z conf email.from, bez adresy pro odpoved');
    is_deeply([$queued->(from => 'jiny@example.cz', replyto => 'odpoved@example.cz')], [1, 'jiny@example.cz', 'odpoved@example.cz'], 'volby from a replyto maji prednost');

    local $CONF->{'email'}->{'replyto'} = 'podpora@example.cz';
    is_deeply([$queued->()], [1, 'shop@test.local', 'podpora@example.cz'], 'adresa pro odpoved z conf email.replyto');

    {
        # prazdna hodnota klice (tak ho zapisuje konfigurace webu) = klic neni nastaveny
        local $CONF->{'email'}->{'from'}    = '';
        local $CONF->{'email'}->{'replyto'} = '';
        is_deeply([$queued->()], [1, 'web@example.cz', undef], 'prazdne email.from a email.replyto: dalsi zdroj odesilatele, zadna adresa pro odpoved');
    }

    delete local $CONF->{'email'}->{'from'};
    is_deeply([$queued->()], [1, 'web@example.cz', 'podpora@example.cz'], 'bez email.from plati web.email_from');
    delete local $CONF->{'web'}->{'email_from'};
    is_deeply([$queued->()], [1, 'firma@example.cz', 'podpora@example.cz'], '... pak web.company_email');
    delete local $CONF->{'web'}->{'company_email'};
    is_deeply([$queued->()], [1, 'admin@test.local', 'podpora@example.cz'], '... pak web.email_admin');
    delete local $CONF->{'web'}->{'email_admin'};
    my $mark = log_mark();
    is_deeply([$queued->()], [undef], 'bez odesilatele se e-mail nezaradi');
    like(log_since($mark), qr/\[E\][^\n]*sendTemplate: chybi odesilatel/, '... duvod je v logu');

    local $CONF->{'email'}->{'from'} = "shop\@test.local\r\nBcc: evil\@example.cz";
    is_deeply([$queued->()], [undef], 'neplatny odesilatel v konfiguraci e-mail nezaradi');
    fin();
};

# =====================================================================================================
# B. fronta v souborech
# =====================================================================================================
section 'B1 fronta v souborech: zapis zpravy' => sub {
    my $S = service();
    qreset();
    at($T0);

    ok(!-e $QDIR, 'pred prvni zpravou adresar fronty neexistuje');
    is($S->sendAllEmail(), 0, 'odeslani fronty, ktera jeste neexistuje, vraci 0');
    ok(!-e $QDIR, '... a nic nezaklada');

    # prejmenovani do fronty: v te chvili uz je soubor cely
    my @seen;
    $RENAME_HOOK = sub {
        my ($from, $to) = @_;
        return unless (index($to, "${QDIR}new/") == 0);
        push(@seen, {from => $from, to => $to, size => (-s $from), mode => mode($from), tail => substr(slurp($from), -4), target => (-e $to ? 1 : 0), waiting => scalar(qfiles('new'))});
        return;
    };
    is($S->addEmailToQueue(%MAIL, subject => 'prvni'), 1, 'addEmailToQueue vraci 1');
    $RENAME_HOOK = undef;

    is(scalar(@seen), 1, 'zprava se do fronty dostala jednim prejmenovanim') or return;
    like($seen[0]->{'from'}, qr/\A\Q$QDIR\Etmp\/[^\/]+\z/, 'zapisuje se do podadresare tmp');
    is($seen[0]->{'tail'},    "end\n", 'pred prejmenovanim je soubor cely');
    is($seen[0]->{'mode'},    '0600',  '... a ma prava 0600');
    is($seen[0]->{'target'},  0,       'cilovy soubor pred prejmenovanim neexistuje');
    is($seen[0]->{'waiting'}, 0,       'do prejmenovani ve fronte nic neni');

    my @new = qfiles('new');
    is(qcount(), 'tmp=0 new=1 work=0 failed=0', 've fronte je jeden soubor a zadny docasny') or return;
    is((-s "${QDIR}new/$new[0]"), $seen[0]->{'size'}, 'soubor ve fronte je ten prejmenovany');
    is_deeply([map { mode("$QDIR$_") } '', qw(tmp new work failed)], [('0700') x 5], 'adresare fronty maji prava 0700');
    is(mode("${QDIR}new/$new[0]"), '0600', 'soubor zpravy ma prava 0600');

    my $p = name_parts($new[0]);
    ok($p, 'nazev souboru: poradi-cas started-pokusy-id.msg') or return;
    is($p->{'order'} + 0, $T0 * 1000000, 'poradi = cas zarazeni v mikrosekundach');
    is($p->{'ready'},     $T0,           'cas started = cas zarazeni');
    is($p->{'tries'},     0,             'zadny neuspesny pokus');
    is(slurp("${QDIR}new/$new[0]"), "PWEMAIL1 $T0 $T0\n" . field('from', 'shop@test.local') . field('to', 'jan@example.cz') . field('subject', 'prvni') . field('text', $BODY) . "end\n", 'obsah souboru zpravy');

    is($S->addEmailToQueue(%MAIL, subject => 'druha'), 1, 'druha zprava');
    @new = qfiles('new');
    is(scalar(@new), 2, 'dva soubory') or return;
    my ($first, $second) = map { name_parts($_) } @new;
    is((parse_msg("${QDIR}new/$new[1]") || {})->{'subject'}, 'druha', 'pozdeji zarazena zprava je v poradi nazvu druha');
    isnt($first->{'id'}, $second->{'id'}, 'kazda zprava ma jine id');

    # predmet a adresy se overuji jako v databazi
    qreset();
    is($S->addEmailToQueue(%MAIL, subject => "S\r\n\tBcc: evil\@example.cz\x00", cc => 'c@example.cz,d@example.cz', textalt => "Content-Type: text/plain\n\nALT"), 1, 'predmet s konci radku, seznam kopii, alternativni telo');
    my ($m) = queued();
    is($m->{'subject'}, 'S Bcc: evil@example.cz', 'predmet se uklada jako jeden radek');
    is($m->{'cc'},      'c@example.cz, d@example.cz', 'seznam adres');
    is($m->{'textalt'}, "Content-Type: text/plain\n\nALT", 'alternativni telo');
    is($m->{'text'},    $BODY, 'telo beze zmeny');

    foreach my $case (['to', 'neni-adresa'], ['to', "jan\@example.cz\r\nBcc: evil\@example.cz"], ['to', undef], ['from', undef], ['from', ''], ['cc', 'c@example.cz, neni'], ['bcc', ['e@example.cz']], ['replyto', 'a b@example.cz'], ['returnpath', "x\@example.cz\n"], ['errorto', '<>'], ['subject', undef], ['text', undef], ['started', 'zitra'], ['started', '2031-13-01 00:00:00']) {
        my ($field, $value) = @{$case};
        qreset();
        my $mark = log_mark();
        my $r    = eval { $S->addEmailToQueue(%MAIL, subject => 'S', $field => $value) };
        is($@, '', "neplatne pole $field: bez vyjimky");
        is($r, undef, '... addEmailToQueue vraci undef');
        is(scalar(qfiles('new')) + scalar(qfiles('tmp')), 0, '... nic se nezaradi');
        like(log_since($mark), qr/\[E\][^\n]*Email: e-mail se do fronty nezaradil/, '... duvod je v logu');
    }

    # cas started a prilohy
    qreset();
    is($S->addEmailToQueue(%MAIL, subject => 'pozdeji', started => '2031-05-06 07:08:09'), 1, 'zprava s casem started');
    my $ready = POSIX::mktime(9, 8, 7, 6, 4, 131);
    is(name_parts((qfiles('new'))[0])->{'ready'}, $ready, 'cas started je v nazvu souboru');
    is((queued())[0]->{'started'}, $ready, '... i v souboru');

    qreset();
    my $file = put("$TMP/att/priloha;echo X|", "PRILOHA\n");
    is($S->addEmailToQueue(%MAIL, subject => 'priloha', attachments => [$file, '/neexistuje/x.pdf']), 1, 'zprava s prilohou (chybejici soubor se preskoci)');
    ($m) = queued();
    my $blob = MIME::Base64::decode_base64($m->{'attachment'});
    open(my $in, '<', \$blob) or die $!;
    my @members = Archive::Tar->new($in)->get_files();
    is_deeply([map { [$_->name, $_->get_content] } @members], [['priloha;echo X|', "PRILOHA\n"]], 'priloha je v souboru zpravy jako tar v base64 pod nazvem bez cesty');
    qreset();
    is($S->addEmailToQueue(%MAIL, subject => 'bez prilohy', attachments => ['/neexistuje/x.pdf']), 1, 'zprava jen s chybejici prilohou');
    ok(!exists((queued())[0]->{'attachment'}), '... prazdny archiv se neuklada');

    # volba uloziste
    {
        qreset();
        local $CONF->{'email'}->{'storage'} = 'redis';
        my $mark  = log_mark();
        my $other = service();
        is($other->addEmailToQueue(%MAIL, subject => 'S'), 1, 'nezname uloziste: web bez databaze pouzije soubory');
        is(qcount(), 'tmp=0 new=1 work=0 failed=0', '... zprava je ve fronte');
        like(log_since($mark), qr/\[E\][^\n]*Email: nezname uloziste v conf email\.storage/, '... a chyba konfigurace je v logu');
    }
    {
        qreset();
        delete local $CONF->{'email'}->{'storage'};
        is(service()->addEmailToQueue(%MAIL, subject => 'S'), 1, 'bez klice email.storage: web bez databaze pouzije soubory');
        is(qcount(), 'tmp=0 new=1 work=0 failed=0', '... zprava je ve fronte');
    }
    {
        delete local $CONF->{'email'}->{'dir'};
        File::Path::remove_tree("${WEBDIR}sessions");
        is(service()->addEmailToQueue(%MAIL, subject => 'S'), 1, 'bez klice email.dir');
        is(qcount("${WEBDIR}sessions/mailqueue/"), 'tmp=0 new=1 work=0 failed=0', '... je fronta v sessions/mailqueue/');
    }
    service();
};

section 'B2 fronta v souborech: poradi, limit a cas started' => sub {
    my $S = service();
    qreset();
    at($T0);

    is($S->addEmailToQueue(%MAIL, subject => "zprava $_"), 1, "zprava $_ zarazena") foreach (1 .. 5);
    is($S->addEmailToQueue(%MAIL, subject => 'pozdeji', started => POSIX::strftime('%Y-%m-%d %H:%M:%S', localtime($T0 + 3600))), 1, 'zprava s casem started za hodinu');

    at($T0 + 1);
    is(with_smtp(sub { $S->sendAllEmail(limit => 2) }), 2, 'limit => 2: odejdou dve zpravy');
    is_deeply([subjects()], ['zprava 1', 'zprava 2'], '... ty nejstarsi a v poradi zarazeni');
    is(qcount(), 'tmp=0 new=4 work=0 failed=0', '... ostatni cekaji');

    is(with_smtp(sub { $S->sendAllEmail() }), 3, 'bez limitu odejde zbytek');
    is_deeply([subjects()], ['zprava 3', 'zprava 4', 'zprava 5'], '... v poradi zarazeni');
    is(qcount(), 'tmp=0 new=1 work=0 failed=0', 'zprava, jejiz cas started nenastal, ceka');

    at($T0 + 3599);
    is(with_smtp(sub { $S->sendAllEmail() }), 0, 'sekundu pred casem started nic neodejde');
    at($T0 + 3600);
    is(with_smtp(sub { $S->sendAllEmail() }), 1, 'v case started zprava odejde');
    is_deeply([subjects()], ['pozdeji'], '... je to ona');
    is(qcount(), 'tmp=0 new=0 work=0 failed=0', 'fronta je prazdna - odeslane zpravy se mazou');

    # neplatny limit = bez limitu; jiny proces (nova instance) vidi stejne poradi
    $S->addEmailToQueue(%MAIL, subject => "dalsi $_") foreach (1 .. 3);
    my $other = service();
    is(with_smtp(sub { $other->sendAllEmail(limit => 'x') }), 3, 'neplatny limit neomezuje');
    is_deeply([subjects()], ['dalsi 1', 'dalsi 2', 'dalsi 3'], 'jina instance sluzby odesila ve stejnem poradi');

    # soubory, ktere fronte nepatri, odesilani neprekazi
    put("${QDIR}new/README",                 "x");
    put("${QDIR}new/.hidden.msg",            "x");
    put("${QDIR}new/1-2-3-4.msg",            "x");
    put("${QDIR}work/cizi",                  "x");
    $S->addEmailToQueue(%MAIL, subject => 'mezi cizimi soubory');
    is(with_smtp(sub { $S->sendAllEmail() }), 1, 'cizi soubory v adresari fronty odesilani nezastavi');
    is(qcount(), 'tmp=0 new=3 work=1 failed=0', '... a zustavaji na miste');
};

section 'B3 fronta v souborech: docasna chyba, pocet pokusu, vyrazeni po lhute, vraceni do fronty' => sub {
    my $S = service();
    qreset();
    at($T0);

    $S->addEmailToQueue(%MAIL, to => 'a@example.cz', subject => 'A');
    $S->addEmailToQueue(%MAIL, to => 'b@example.cz', subject => 'B');
    $S->addEmailToQueue(%MAIL, to => 'c@example.cz', subject => 'C');
    my $id = name_parts((qfiles('new'))[0])->{'id'};

    $T48::SMTP::REJECT{'a@example.cz'} = '451 zkuste to pozdeji';
    at($T0 + 10);
    my $mark = log_mark();
    is(with_smtp(sub { $S->sendAllEmail() }), 2, 'server odmita prijemce A: ostatni dve zpravy odejdou');
    is_deeply([subjects()], ['B', 'C'], '... v poradi');
    my @new = qfiles('new');
    is(qcount(), 'tmp=0 new=1 work=0 failed=0', 'neodeslana zprava se vratila do fronty') or return;
    my $p = name_parts($new[0]);
    is($p->{'id'},    $id, '... pod stejnym id');
    is($p->{'tries'}, 1,   '... s jednim neuspesnym pokusem');
    is($p->{'ready'}, $T0, '... cas started se nemeni');
    is($p->{'order'} + 0, ($T0 + 10) * 1000000, '... a poradi je cas pokusu');
    is((queued())[0]->{'subject'}, 'A', '... obsah zustava');
    like(log_since($mark), qr/\[E\][^\n]*Trying to send email to:a\@example\.cz id:$id FAIL, msg:SMTP RCPT TO failed: 451 zkuste to pozdeji/, 'neuspesny pokus je v logu s odpovedi serveru');

    # zprava, kterou se nedari odeslat, s volbou limit nezdrzi zpravu zarazenou po ni
    at($T0 + 20);
    $S->addEmailToQueue(%MAIL, to => 'd@example.cz', subject => 'D');
    at($T0 + 30);
    is(with_smtp(sub { $S->sendAllEmail(limit => 1) }), 0, 'limit 1: na rade je zprava A a znovu neodejde');
    is(join(',', map { name_parts($_)->{'tries'} } qfiles('new')), '0,2', '... ma dva pokusy a je v poradi za zpravou D');
    at($T0 + 40);
    is(with_smtp(sub { $S->sendAllEmail(limit => 1) }), 1, 'limit 1: dalsi beh odesle zpravu D');
    is_deeply([subjects()], ['D'], '... neodeslana zprava ji neblokuje');

    # lhuta 3 dny od started
    at($T0 + 3 * 86400);
    is(with_smtp(sub { $S->sendAllEmail() }), 0, 'presne po 3 dnech se jeste zkousi');
    is(qcount(), 'tmp=0 new=1 work=0 failed=0', '... zprava je dal ve fronte');
    is(name_parts((qfiles('new'))[0])->{'tries'}, 3, '... s dalsim pokusem');

    at($T0 + 3 * 86400 + 1);
    $mark = log_mark();
    is(with_smtp(sub { $S->sendAllEmail() }), 0, 'po lhute zprava neodejde');
    my @failed = qfiles('failed');
    is(scalar(@failed), 1, '... a je vyrazena do adresare failed') or return;
    like($failed[0], qr/\A0*@{[$T0 + 3 * 86400 + 1]}\.[0-9]{17}-[0-9]{11}-0003-$id\.msg\z/, '... pod nazvem <cas vyrazeni>.<nazev zpravy>');
    is(mode("${QDIR}failed/$failed[0]"), '0600', '... s pravy 0600');
    like(log_since($mark), qr/\[E\][^\n]*Send error report email to administrator\. Error email is 'a\@example\.cz' id: $id/, 'vyrazeni je v logu');

    my ($report) = queued();
    ok($report, 'administrator dostane report - je ve fronte') or return;
    is($report->{'to'},   'admin@test.local', '... na web.email_admin');
    is($report->{'from'}, 'admin@test.local', '... od web.email_admin');
    like($report->{'subject'}, qr/\APWE T48 : Seznam emailu/, '... s predmetem z web.email_subtitle');
    like($report->{'text'}, qr/^id: $id to: a\@example\.cz$/m, '... se seznamem vyrazenych zprav');
    like($report->{'text'}, qr/^\$EMAIL->updateSendResult\('$id', 'N'\);$/m, '... a s volanim, ktere zpravu vrati do fronty');
    like($report->{'text'}, qr/\Q${QDIR}failed\/\E/, '... a s adresarem vyrazenych zprav');
    unlike($report->{'text'}, qr/UPDATE mailqueue/, '... bez prikazu SQL');

    # vraceni do fronty
    is($S->updateSendResult($id, 'E'), 1, "updateSendResult(id, 'E') u vyrazene zpravy nic nemeni");
    is($S->updateSendResult($id, 'N'), 1, "updateSendResult(id, 'N') vraci 1");
    is(qcount(), 'tmp=0 new=2 work=0 failed=0', '... zprava je zpet ve fronte');
    $p = name_parts((qfiles('new'))[1]);
    is_deeply([$p->{'id'}, $p->{'tries'}, $p->{'ready'}], [$id, 0, $T0 + 3 * 86400 + 1], '... s casem started = ted a bez pokusu');

    delete $T48::SMTP::REJECT{'a@example.cz'};
    is(with_smtp(sub { $S->sendAllEmail() }), 2, 'report i vracena zprava odejdou');
    is_deeply([map { $_->{'rcpt'}->[0] } @T48::SMTP::SENT], ['admin@test.local', 'a@example.cz'], '... kazda svemu prijemci');
    is(qcount(), 'tmp=0 new=0 work=0 failed=0', 'fronta je prazdna');

    # ostatni stavy a neplatna volani
    $S->addEmailToQueue(%MAIL, subject => 'X');
    my $x = name_parts((qfiles('new'))[0])->{'id'};
    is($S->updateSendResult($x, 'N'), 1, "updateSendResult(id, 'N') u cekajici zpravy nic nemeni");
    is(qcount(), 'tmp=0 new=1 work=0 failed=0', '... zprava ceka dal');
    is($S->updateSendResult($x, 'E'), 1, "updateSendResult(id, 'E') cekajici zpravu vyradi");
    is(qcount(), 'tmp=0 new=0 work=0 failed=1', '... je v adresari failed');
    is($S->updateSendResult($x, 'Y'), 1, "updateSendResult(id, 'Y') zpravu smaze");
    is(qcount(), 'tmp=0 new=0 work=0 failed=0', '... nikde neni');
    $mark = log_mark();
    is($S->updateSendResult($x, 'N'), undef, 'zprava, ktera ve fronte neni: undef');
    like(log_since($mark), qr/\[E\][^\n]*zprava id:$x ve fronte neni/, '... s chybou v logu');
    is(eval { $S->updateSendResult('../../etc/passwd', 'N') }, undef, 'neplatne id: undef');
    is(eval { $S->updateSendResult($x, 'X') },                 undef, 'neplatny stav: undef');
    is(eval { $S->updateSendResult(undef, undef) },            undef, 'bez argumentu: undef');

    # uklid vyrazenych zprav
    my $old = sprintf('%011d.%017d-%011d-%04d-%s.msg', $T0, $T0 * 1000000, $T0, 3, 'a' x 24);
    put("${QDIR}failed/$old", "x");
    at($T0 + 30 * 86400);
    with_smtp(sub { $S->sendAllEmail() });
    ok(-e "${QDIR}failed/$old", 'vyrazena zprava zustava 30 dni (conf email.failed_days)');
    at($T0 + 30 * 86400 + 1);
    {
        local $CONF->{'email'}->{'failed_days'} = 0;
        with_smtp(sub { $S->sendAllEmail() });
        ok(-e "${QDIR}failed/$old", 'failed_days => 0: vyrazene zpravy se nemazou');
    }
    with_smtp(sub { $S->sendAllEmail() });
    ok(!-e "${QDIR}failed/$old", 'po 30 dnech se vyrazena zprava smaze');
};

section 'B4 fronta v souborech: trvala chyba frontu neblokuje, nedostupny server' => sub {
    my $S = service();
    qreset();
    at($T0);

    # zpravy, ktere odeslat nejde nikdy (zapsane mimo sluzbu), a za nimi platna zprava
    my %bad = (
        '1' . ('0' x 23) => put_msg(order => 1, id => '1' . ('0' x 23), raw => "toto neni soubor zpravy\n"),
        '2' . ('0' x 23) => put_msg(order => 2, id => '2' . ('0' x 23), %MAIL, to => 'spatny@example.cz', subject => 'spatna priloha', attachment => MIME::Base64::encode_base64('toto neni tar')),
        '3' . ('0' x 23) => put_msg(order => 3, id => '3' . ('0' x 23), %MAIL, to => 'neni adresa', subject => 'neplatna adresa'),
        '4' . ('0' x 23) => put_msg(order => 4, id => '4' . ('0' x 23), raw => "PWEMAIL1 $T0 $T0\n" . field('from', 'shop@test.local') . "to 999\nkratky\nend\n"),
        '5' . ('0' x 23) => put_msg(order => 5, id => '5' . ('0' x 23), raw => "PWEMAIL1 $T0 $T0\n" . field('from', 'shop@test.local') . field('to', 'jan@example.cz')),
    );
    at($T0 + 1);
    $S->addEmailToQueue(%MAIL, to => 'dobra@example.cz', subject => 'dobra');

    at($T0 + 2);
    my $mark = log_mark();
    my $sent = eval { with_smtp(sub { $S->sendAllEmail() }) };
    is($@, '', 'poskozene zpravy: sendAllEmail neskonci vyjimkou');
    is($sent, 1, '... a zprava za nimi odejde');
    is_deeply([subjects()], ['dobra'], '... je to ta platna');
    is_deeply([sort map { /-([0-9a-f]{24})\.msg\z/ ? $1 : $_ } qfiles('failed')], [sort keys %bad], 'vsechny neodeslatelne zpravy jsou hned vyrazene');
    is(scalar(qfiles('work')), 0, 'zadna zprava nezustala privlastnena');
    my ($report) = queued();
    ok($report, 'report administratorovi je ve fronte') or return;
    like($report->{'text'}, qr/^id: \Q$_\E to: /m, "report jmenuje zpravu $_") foreach (sort keys %bad);
    like($report->{'text'}, qr/^id: 3000[0]+ to: neni adresa$/m, 'report uvadi prijemce vyrazene zpravy');
    my $log = log_since($mark);
    like($log, qr/\[E\][^\n]*soubor zpravy [^\n]*1000[0]+\.msg je poskozeny/, 'poskozeny soubor je v logu');
    like($log, qr/\[E\][^\n]*id:2000[0]+ FAIL, msg:invalid attachment archive/, 'poskozena priloha je v logu');
    like($log, qr/\[E\][^\n]*id:3000[0]+ FAIL, msg:Invalid email address/, 'neplatna adresa je v logu');

    # prilohy nejde rozbalit kvuli prostredi: zprava zustava ve fronte
    qreset();
    at($T0);
    my $file = put("$TMP/att/doklad.txt", "DOKLAD\n");
    $S->addEmailToQueue(%MAIL, subject => 's prilohou', attachments => [$file]);
    at($T0 + 1);
    {
        no warnings 'redefine';
        local *Services::Email::Email::_tmpDir = sub { die "no writable temporary directory for attachments\n"; };
        $mark = log_mark();
        is(with_smtp(sub { $S->sendAllEmail() }), 0, 'docasny adresar priloh neni k dispozici: zprava neodejde');
        is(qcount(), 'tmp=0 new=1 work=0 failed=0', 'regrese: ... ale zustava ve fronte, nevyradi se');
        is(name_parts((qfiles('new'))[0])->{'tries'}, 1, '... s neuspesnym pokusem');
        is(scalar(@T48::SMTP::SENT), 0, '... se serverem se nespojuje');
        like(log_since($mark), qr/\[E\][^\n]*FAIL, msg:attachments cannot be unpacked \(no writable temporary directory for attachments\)/, '... duvod je v logu');
    }
    is(with_smtp(sub { $S->sendAllEmail() }), 1, 'jakmile docasny adresar je, zprava odejde');
    like($T48::SMTP::SENT[0]->{'data'}, qr/\nContent-Disposition: attachment; filename="doklad\.txt"\n\nRE9LTEFECg==\n/, '... i s prilohou');

    # nedostupny server: po prvnim neuspesnem spojeni se dalsi zpravy nezkousi
    qreset();
    at($T0);
    $S->addEmailToQueue(%MAIL, subject => "ceka $_") foreach (1 .. 3);
    my @before = qfiles('new');
    $T48::SMTP::DOWN = 1;
    at($T0 + 5);
    $mark = log_mark();
    is(with_smtp(sub { $S->sendAllEmail() }), 0, 'nedostupny server: nic neodejde');
    my @after = qfiles('new');
    is(qcount(), 'tmp=0 new=3 work=0 failed=0', '... vsechny zpravy zustavaji ve fronte');
    is(join(',', sort map { name_parts($_)->{'tries'} } @after), '0,0,1', '... pokus ma jen prvni zprava, ostatni se serveru nenabizi');
    is(scalar(() = log_since($mark) =~ /Could not connect to SMTP host/g), 1, '... a se serverem se spojuje jen jednou za beh');

    # dlouhy vypadek: zpravy se po lhute vyradi i bez spojeni
    at($T0 + 3 * 86400 + 5);
    is(with_smtp(sub { $S->sendAllEmail() }), 0, 'server nedostupny dele nez 3 dny');
    is(scalar(qfiles('failed')), 3, '... zpravy po lhute jsou vyrazene');
    is(scalar(qfiles('new')), 1, '... a ve fronte je report administratorovi');
    $T48::SMTP::DOWN = 0;

    # konfigurace bez serveru
    qreset();
    at($T0);
    $S->addEmailToQueue(%MAIL, subject => 'S');
    at($T0 + 1);
    {
        local $CONF->{'pwe'}->{'smtp_servers'} = [];
        $mark = log_mark();
        is(with_smtp(sub { $S->sendAllEmail() }), 0, 'prazdne pwe.smtp_servers: nic neodejde');
        like(log_since($mark), qr/\[E\][^\n]*conf pwe\.smtp_servers je prazdne/, '... chyba konfigurace je v logu');
        is(qcount(), 'tmp=0 new=1 work=0 failed=0', '... zprava zustava ve fronte');
    }
    {
        local $CONF->{'pwe'}->{'smtp_servers'} = ['smtp_neni'];
        $mark = log_mark();
        is(with_smtp(sub { $S->sendAllEmail() }), 0, 'server bez sekce v konfiguraci: nic neodejde');
        like(log_since($mark), qr/\[E\][^\n]*smtp server 'smtp_neni' config is not defined/, '... chyba konfigurace je v logu');
        is(qcount(), 'tmp=0 new=1 work=0 failed=0', '... zprava zustava ve fronte');
    }
    {
        local $CONF->{'pwe'}->{'smtp_servers'} = ['smtp_neni', 'smtp_test'];
        is(with_smtp(sub { $S->sendAllEmail() }), 1, 'druhy server v seznamu zpravu odesle');
        is(qcount(), 'tmp=0 new=0 work=0 failed=0', '... fronta je prazdna');
    }
};

section 'B5 fronta v souborech: limit velikosti zpravy a poctu zprav' => sub {
    my $S = service();
    qreset();
    at($T0);

    {
        local $CONF->{'email'}->{'max_bytes'} = 2000;
        my $mark = log_mark();
        is($S->addEmailToQueue(%MAIL, subject => 'velka', text => "Content-Type: text/plain\n\n" . ('x' x 2000)), undef, 'zprava vetsi nez email.max_bytes se nezaradi');
        like(log_since($mark), qr/\[E\][^\n]*zprava pro jan\@example\.cz ma [0-9]+ bajtu, limit conf email\.max_bytes je 2000/, '... chyba v logu jmenuje limit');
        ok(!-e $QDIR || qcount() eq 'tmp=0 new=0 work=0 failed=0', '... a nic po ni nezustane');

        my $file = put("$TMP/att/velka.bin", 'y' x 3000);
        is($S->addEmailToQueue(%MAIL, subject => 'velka priloha', attachments => [$file]), undef, 'do velikosti se pocita i priloha');
        is($S->addEmailToQueue(%MAIL, subject => 'mala', text => "Content-Type: text/plain\n\n" . ('x' x 1000)), 1, 'zprava pod limitem se zaradi');
        req();
        $mark = log_mark();
        is($S->sendTemplate(to => 'jan@example.cz', %ORDER, vars => {%{$ORDER{'vars'}}, note => 'TAJNE-48 ' . ('z' x 3000)}), undef, 'sendTemplate: velke telo se nezaradi');
        like(log_since($mark), qr/\[E\][^\n]*limit conf email\.max_bytes je 2000/, '... se stejnou chybou v logu');
        fin();
        is(qcount(), 'tmp=0 new=1 work=0 failed=0', 've fronte je jen zprava pod limitem');
    }
    {
        local $CONF->{'email'}->{'max_bytes'} = 'hodne';
        is($S->addEmailToQueue(%MAIL, subject => 'S', text => "Content-Type: text/plain\n\n" . ('x' x 100000)), 1, 'neplatna hodnota limitu = vychozi limit');
    }

    qreset();
    {
        local $CONF->{'email'}->{'max_files'} = 3;
        is($S->addEmailToQueue(%MAIL, subject => "zprava $_"), 1, "zprava $_ ze 3") foreach (1 .. 3);
        my $mark = log_mark();
        my $r    = eval { $S->addEmailToQueue(%MAIL, subject => 'zprava 4') };
        is($@, '', 'plna fronta: bez vyjimky');
        is($r, undef, '... zprava nad email.max_files se nezaradi');
        like(log_since($mark), qr/\[E\][^\n]*fronta je plna: 3 cekajicich zprav, limit conf email\.max_files je 3 \(zprava pro jan\@example\.cz\)/, '... chyba v logu jmenuje limit');
        is(qcount(), 'tmp=0 new=3 work=0 failed=0', '... ve fronte jsou tri');

        at($T0 + 1);
        is(with_smtp(sub { $S->sendAllEmail(limit => 1) }), 1, 'jedna zprava odesla');
        is($S->addEmailToQueue(%MAIL, subject => 'zprava 4'), 1, '... a misto ve fronte je volne');
        is($S->addEmailToQueue(%MAIL, subject => 'zprava 5'), undef, '... ale jen jedno');

        # do limitu se pocitaji i zpravy, ktere prave nekdo odesila
        my $name = (qfiles('new'))[0];
        CORE::rename("${QDIR}new/$name", sprintf('%swork/%011d-%d.%s', $QDIR, $T0 + 1, 99999, $name)) or die $!;
        is($S->addEmailToQueue(%MAIL, subject => 'zprava 6'), undef, 'privlastnena zprava se do limitu pocita');
        is(qcount(), 'tmp=0 new=2 work=1 failed=0', '... nic nepribylo');
    }
};

# Spusti kod v potomkovi bez prav spravce (kdyz test bezi jako root, potomek se prepne na uid 65534).
# Vraci (navratovy kod, radky vystupu kodu); kod 3 = uzivatele se nepodarilo zmenit.
sub unprivileged {
    my ($code) = @_;
    pipe(my $rd, my $wr) or die "pipe: $!";
    my $pid = fork();
    die "fork: $!" unless (defined($pid));
    if ($pid == 0) {
        $SIG{'TERM'} = 'DEFAULT';
        close($rd);
        if ($> == 0) {
            $) = "65534 65534";
            POSIX::setgid(65534);
            POSIX::setuid(65534);
            POSIX::_exit(3) if ($> == 0 or $< == 0);
        }
        my @out = eval { $code->() };
        push(@out, "VYJIMKA $@") if ($@);
        print $wr join("\n", map { defined($_) ? $_ : 'undef' } @out);
        close($wr);
        POSIX::_exit(0);
    }
    close($wr);
    my $out = do { local $/; <$rd> };
    close($rd);
    waitpid($pid, 0);
    return ($? >> 8, split(/\n/, (defined($out) ? $out : '')));
}

section 'B6 fronta v souborech: selhani uloziste' => sub {
    my $S = service();
    qreset();
    at($T0);

    my $try = sub {
        my ($name, $why, $code) = @_;
        my $mark = log_mark();
        my $r    = eval { $code->() };
        is($@, '', "$name: bez vyjimky");
        is($r, undef, '... zprava se nezaradi a metoda vraci undef');
        like(log_since($mark), $why, '... duvod je v logu');
    };

    # adresar fronty nejde zalozit
    {
        local $CONF->{'email'}->{'dir'} = 'conf/web.conf/fronta/';
        $try->('adresar fronty pod souborem', qr/\[E\][^\n]*Email: adresar fronty \Q${WEBDIR}\Econf\/web\.conf\/fronta\/tmp nejde zalozit \(conf email\.dir\)/, sub { $S->addEmailToQueue(%MAIL, subject => 'S') });
        is(eval { $S->sendAllEmail() }, 0, 'sendAllEmail nad takovym adresarem vraci 0');
        req();
        $try->('sendTemplate nad takovym adresarem', qr/\[E\][^\n]*nejde zalozit/, sub { $S->sendTemplate(to => 'jan@example.cz', %ORDER) });
        fin();
    }

    # adresar, ktery web zverejnuje
    foreach my $dir ('static/fronta/', 'uploadfile/fronta', "${WEBDIR}assets/q/", 'static//fronta/') {
        local $CONF->{'email'}->{'dir'} = $dir;
        $try->("adresar fronty ve verejnem adresari ($dir)", qr/\[E\][^\n]*Email: adresar fronty [^\n]* lezi v adresari [^\n]*, ktery web zverejnuje/, sub { $S->addEmailToQueue(%MAIL, subject => 'S') });
    }
    {
        local $CONF->{'email'}->{'dir'} = 'sessions/../static/fronta/';
        $try->('adresar fronty s ..', qr/\[E\][^\n]*Email: adresar fronty [^\n]* obsahuje '\.\.'/, sub { $S->addEmailToQueue(%MAIL, subject => 'S') });
    }
    ok(!-e "${WEBDIR}static/fronta" && !-e "${WEBDIR}uploadfile/fronta" && !-e "${WEBDIR}assets/q", 've verejnych adresarich nic nevzniklo');

    # plny disk: zapis selze hned, nebo po nekolika bajtech
    foreach my $mode ('full', 'partial') {
        $SYSWRITE_CALLS = 0;
        $try->(
            "plny disk ($mode)",
            qr/\[E\][^\n]*Email: zpravu nejde zapsat do fronty \Q${QDIR}\Enew: No space left on device/,
            sub {
                local $SYSWRITE_MODE = $mode;
                return $S->addEmailToQueue(%MAIL, subject => 'S');
            }
        );
        is(qcount(), 'tmp=0 new=0 work=0 failed=0', '... ve fronte neni zadny soubor, ani castecny');
    }

    # ulozeni na disk (fsync): chyba zpravu nezaradi, souborovy system bez fsync nevadi
    {
        no warnings 'redefine';
        my @synced;
        my $errno = Errno::EIO();
        local *IO::Handle::sync = sub { push(@synced, ((-d $_[0]) ? 'adresar' : 'soubor')); $! = $errno; return undef; };
        $try->('ulozeni souboru na disk selze', qr/\[E\][^\n]*Email: zpravu nejde zapsat do fronty \Q${QDIR}\Enew: Input\/output error/, sub { $S->addEmailToQueue(%MAIL, subject => 'S') });
        is_deeply(\@synced, ['soubor'], '... po chybe se nic neprejmenuje');
        is(qcount(), 'tmp=0 new=0 work=0 failed=0', '... a ve fronte nic neni');

        $errno  = Errno::EINVAL();
        @synced = ();
        is($S->addEmailToQueue(%MAIL, subject => 'S'), 1, 'souborovy system bez fsync: zprava se zaradi');
        is_deeply(\@synced, ['soubor', 'adresar'], 'na disk se uklada soubor zpravy a po prejmenovani adresar new');
        qreset();
    }

    # prejmenovani do fronty selze
    $RENAME_HOOK = sub { return ((index($_[1], "${QDIR}new/") == 0) ? 'fail' : undef); };
    $try->('prejmenovani do fronty selze', qr/\[E\][^\n]*Email: zpravu nejde zapsat do fronty \Q${QDIR}\Enew: Permission denied/, sub { $S->addEmailToQueue(%MAIL, subject => 'S') });
    $RENAME_HOOK = undef;
    is(qcount(), 'tmp=0 new=0 work=0 failed=0', '... docasny soubor je smazany');
    is($S->addEmailToQueue(%MAIL, subject => 'po chybach'), 1, 'po selhanich jde zprava zaradit');

    # privlastneni selze jinak nez soubehem: beh skonci, zprava zustava
    at($T0 + 1);
    $RENAME_HOOK = sub { return ((index($_[1], "${QDIR}work/") == 0) ? 'fail' : undef); };
    my $mark = log_mark();
    my $sent = eval { with_smtp(sub { $S->sendAllEmail() }) };
    $RENAME_HOOK = undef;
    is($@,    '', 'privlastneni selze: bez vyjimky');
    is($sent, 0,  '... nic neodejde');
    like(log_since($mark), qr/\[E\][^\n]*Email: zpravu [^\n]* nejde privlastnit/, '... duvod je v logu');
    is(qcount(), 'tmp=0 new=1 work=0 failed=0', '... zprava zustava ve fronte');
    is(with_smtp(sub { $S->sendAllEmail() }), 1, 'dalsi beh ji odesle');

    # adresar bez prava zapisu a cteni (potomek bez prav spravce)
    SKIP: {
        my $ro = "$TMP/ro/";
        File::Path::make_path(map { "${ro}fronta/$_" } qw(tmp new work failed));
        put("${ro}fronta/new/" . sprintf('%017d-%011d-%04d-%s.msg', 1, $T0, 0, 'b' x 24), "PWEMAIL1 $T0 $T0\n" . field('from', 'shop@test.local') . field('to', 'jan@example.cz') . field('subject', 'S') . field('text', $BODY) . "end\n");
        chmod(0555, "${ro}fronta/tmp", "${ro}fronta/work", "${ro}fronta/failed", "${ro}fronta", $ro);
        chmod(0000, "${ro}fronta/new");
        $LOG->info("t48: potomek bez prav spravce");    # soubor logu je otevreny driv, nez potomek ztrati prava

        $mark = log_mark();
        my ($code, @out) = unprivileged(
            sub {
                local $CONF->{'email'}->{'dir'} = "${ro}fronta/";
                my @r = (eval { $S->addEmailToQueue(%MAIL, subject => 'S') }, "A $@");
                push(@r, eval { with_smtp(sub { $S->sendAllEmail() }) }, "B $@");
                $CONF->{'email'}->{'dir'} = "${ro}nova/";
                push(@r, eval { $S->addEmailToQueue(%MAIL, subject => 'S') }, "C $@");
                return @r;
            }
        );
        chmod(0755, "${ro}fronta/new", "${ro}fronta/tmp", "${ro}fronta/work", "${ro}fronta/failed", "${ro}fronta", $ro);
        skip 'potomka se nepodarilo spustit bez prav spravce', 6 if ($code != 0);

        is_deeply(\@out, ['undef', 'A ', '0', 'B ', 'undef', 'C '], 'adresar bez prav: zadna vyjimka, zprava se nezaradi, odeslani vraci 0') or diag(join('|', @out));
        my $log = log_since($mark);
        like($log, qr/\[E\][^\n]*Email: docasny soubor \Q${ro}\Efronta\/tmp\/[^\n]* nejde zalozit: Permission denied/, 'zapis do adresare bez prava zapisu je v logu');
        like($log, qr/\[E\][^\n]*Email: adresar fronty \Q${ro}\Efronta\/new nejde cist: Permission denied/, 'cteni fronty bez prava cteni je v logu');
        like($log, qr/\[E\][^\n]*Email: adresar fronty \Q${ro}\Enova\/tmp nejde zalozit/, 'adresar, ktery nejde zalozit, je v logu');
        is(qcount("${ro}fronta/"), 'tmp=0 new=1 work=0 failed=0', 'obsah adresare se nezmenil');
        ok(!-e "${ro}nova", 'novy adresar nevznikl');
    }
};

section 'B7 fronta v souborech: server zpravu odmitne natrvalo (odpoved 5xx)' => sub {
    my $S = service();
    qreset();
    at($T0);

    # regrese: zprava odmitnuta odpovedi 550 se zkousela 3 dny jako docasna chyba
    $S->addEmailToQueue(%MAIL, to => 'neni@example.cz', subject => 'A');
    $S->addEmailToQueue(%MAIL, to => 'b@example.cz',    subject => 'B');
    my $id = name_parts((qfiles('new'))[0])->{'id'};
    $T48::SMTP::REJECT{'neni@example.cz'} = '550 5.1.1 User unknown';
    at($T0 + 10);
    my $mark = log_mark();
    is(with_smtp(sub { $S->sendAllEmail() }), 1, 'odpoved 550 na prijemce: ostatni zpravy odejdou');
    is_deeply([subjects()], ['B'], '... zprava B');
    my @failed = qfiles('failed');
    is(scalar(@failed), 1, 'regrese: odmitnuta zprava je vyrazena hned, ne az po 3 dnech') or return;
    like($failed[0], qr/\A0*@{[$T0 + 10]}\.[0-9]{17}-[0-9]{11}-0000-$id\.msg\z/, '... bez dalsiho pokusu');
    like(log_since($mark), qr/\[E\][^\n]*Trying to send email to:neni\@example\.cz id:$id FAIL, msg:SMTP RCPT TO failed: 550 5\.1\.1 User unknown/, 'odpoved serveru s kodem je v logu');
    my ($report) = queued();
    ok($report, 'administrator dostane report') or return;
    like($report->{'text'}, qr/^id: $id to: neni\@example\.cz\n    duvod: SMTP RCPT TO failed: 550 5\.1\.1 User unknown$/m, '... s duvodem vyrazeni');
    is(with_smtp(sub { $S->sendAllEmail() }), 1, 'report odejde dalsim behem');
    is(qcount(), 'tmp=0 new=0 work=0 failed=1', '... a ve fronte nic nezbyva');

    # odpovedi, ktere zpravu nevyradi: docasne, politika serveru, prihlaseni; conf email.soft_bounce
    my $stays = sub {
        my ($reply, $name, %conf) = @_;
        qreset();
        T48::SMTP::reset();
        at($T0);
        local $CONF->{'email'}->{'soft_bounce'} = $conf{'soft_bounce'} if (exists($conf{'soft_bounce'}));
        $S->addEmailToQueue(%MAIL, to => 'x@example.cz', subject => 'X');
        %T48::SMTP::REJECT = %{$reply};
        with_smtp(sub { $S->sendAllEmail() });
        is(qcount(), 'tmp=0 new=1 work=0 failed=0', "$name: zprava zustava ve fronte");
        is(name_parts((qfiles('new'))[0])->{'tries'}, 1, '... s jednim neuspesnym pokusem');
        return;
    };
    $stays->({'x@example.cz' => '450 4.2.0 Greylisted'},              'docasne odmitnuti 450');
    $stays->({'x@example.cz' => '554 5.7.1 Relay access denied'},     'politika serveru 5.7.1 (zakazane preposilani)');
    $stays->({'MAIL'         => '530 5.7.0 Authentication required'}, 'server vyzaduje prihlaseni (530)');
    $stays->({'x@example.cz' => '550 5.1.1 User unknown'},            'conf email.soft_bounce => 1', soft_bounce => 1);

    # odmitnuti odesilatele a obsahu
    my $drops = sub {
        my ($reply, $name, $text) = @_;
        qreset();
        T48::SMTP::reset();
        at($T0);
        $S->addEmailToQueue(%MAIL, to => 'x@example.cz', subject => 'X');
        %T48::SMTP::REJECT = %{$reply};
        with_smtp(sub { $S->sendAllEmail() });
        is(qcount(), 'tmp=0 new=1 work=0 failed=1', "$name: zprava je vyrazena a ve fronte je report");
        like((queued())[0]->{'text'}, qr/^    duvod: \Q$text\E$/m, '... s duvodem');
        return;
    };
    $drops->({'MAIL' => '553 5.1.8 Sender address rejected'}, 'odmitnuty odesilatel (553)', 'SMTP MAIL FROM failed: 553 5.1.8 Sender address rejected');
    $drops->({'DATA' => '552 5.3.4 Message too big'},         'zprava je prilis velka (552)', 'SMTP DATA failed: 552 5.3.4 Message too big');
    $drops->({'x@example.cz' => "550 neznamy\r\nBcc: <x\@y.cz> \x01" . ('z' x 400)}, 'text odpovedi serveru v reportu: jeden radek, bez ridicich znaku, nejvys 300 znaku', substr('SMTP RCPT TO failed: 550 neznamy Bcc: <x@y.cz>  ' . ('z' x 400), 0, 300));

    # vice serveru: zpravu vyradi az odmitnuti kazdym z nich
    {
        local $CONF->{'smtp_b'} = {host => 'b.test', port => 1, timeout => 1, hello => 'pwe.test'};
        local $CONF->{'pwe'}->{'smtp_servers'} = ['smtp_test', 'smtp_b'];
        my $two = sub {
            my ($name, $want, %set) = @_;
            qreset();
            T48::SMTP::reset();
            at($T0);
            $S->addEmailToQueue(%MAIL, to => 'x@example.cz', subject => 'X');
            %T48::SMTP::REJECT    = %{$set{'reject'} || {}};
            %T48::SMTP::DOWN_HOST = %{$set{'down'}   || {}};
            my $sent = with_smtp(sub { $S->sendAllEmail() });
            is(join(' ', "sent=$sent", qcount(), 'via=' . join(',', map { $_->{'host'} } @T48::SMTP::SENT)), $want, $name);
            return;
        };
        $two->('prvni server odmita 550, druhy prijme: zprava odejde pres druhy', 'sent=1 tmp=0 new=0 work=0 failed=0 via=b.test', reject => {'127.0.0.1|x@example.cz' => '550 5.1.1 User unknown'});
        $two->('prvni odmita 550, druhy je nedostupny: zprava zustava ve fronte',  'sent=0 tmp=0 new=1 work=0 failed=0 via=',        reject => {'127.0.0.1|x@example.cz' => '550 5.1.1 User unknown'}, down => {'b.test' => 1});
        $two->('prvni odmita 550, druhy docasne 451: zprava zustava ve fronte',    'sent=0 tmp=0 new=1 work=0 failed=0 via=',        reject => {'127.0.0.1|x@example.cz' => '550 5.1.1 User unknown', 'b.test|x@example.cz' => '451 4.3.0 Try later'});
        $two->('oba servery odmitaji 550: zprava je vyrazena (ve fronte je report)', 'sent=0 tmp=0 new=1 work=0 failed=1 via=',      reject => {'x@example.cz' => '550 5.1.1 User unknown'});
    }

    # report, ktery sam nejde dorucit, dalsi report nezalozi
    qreset();
    T48::SMTP::reset();
    at($T0);
    $S->addEmailToQueue(%MAIL, to => 'neni@example.cz', subject => 'A');
    %T48::SMTP::REJECT = ('neni@example.cz' => '550 5.1.1 User unknown', 'admin@test.local' => '550 5.1.1 User unknown');
    with_smtp(sub { $S->sendAllEmail() });
    is(qcount(), 'tmp=0 new=1 work=0 failed=1', 'zprava je vyrazena, report ceka ve fronte');
    $mark = log_mark();
    with_smtp(sub { $S->sendAllEmail() });
    is(qcount(), 'tmp=0 new=0 work=0 failed=2', 'report odmitnuty serverem je vyrazen a novy report nevznikl');
    like(log_since($mark), qr/\[E\][^\n]*Error report email id: [0-9a-f]{24} to 'admin\@test\.local' cannot be delivered - check conf web\.email_admin/, '... chyba je v logu');
    with_smtp(sub { $S->sendAllEmail() });
    is(qcount(), 'tmp=0 new=0 work=0 failed=2', '... ani dalsim behem');

    # zprava administratorovi, ktera report neni, se hlasi jako kazda jina
    qreset();
    $S->addEmailToQueue(%MAIL, to => 'admin@test.local', subject => 'Objednavka');
    with_smtp(sub { $S->sendAllEmail() });
    is(qcount(), 'tmp=0 new=1 work=0 failed=1', 'jina zprava na adresu administratora: po vyrazeni vznikne report');
};

# =====================================================================================================
# C. soubezni odesilatele, zprava opustena odesilatelem
# =====================================================================================================

# Spusti $count potomku soucasne (cekaji na spolecny start); kazdy zavola $code a vysledek zapise do souboru.
# Dorucene zpravy potomek zapisuje do souboru $TMP/<prefix>-deliv-<pid>.log. Vraci seznam { pid, result, delivered => [...] }.
sub senders {
    my ($prefix, $count, $code) = @_;
    pipe(my $rd, my $wr) or die "pipe: $!";
    my @pids;
    foreach (1 .. $count) {
        my $pid = fork();
        die "fork: $!" unless (defined($pid));
        if ($pid == 0) {
            $SIG{'TERM'} = 'DEFAULT';
            alarm(120);
            close($wr);
            no warnings 'redefine';
            *Net::SMTP::new = sub { shift; return T48::SMTP->new(@_); };
            $T48::SMTP::HOOK = sub {
                my $smtp = shift;
                select(undef, undef, undef, 0.003);
                my ($subject) = ($smtp->{'data'} =~ /^Subject: ([^\r\n]*)/m);
                open(my $fh, '>>', "$TMP/$prefix-deliv-$$.log") or POSIX::_exit(9);
                print $fh "$subject\n";
                close($fh);
            };
            sysread($rd, my $go, 1);    # start: rodic zavre svuj konec roury
            my $result = eval { $code->() };
            put("$TMP/$prefix-result-$$", (defined($result) ? $result : 'undef') . ($@ ? " VYJIMKA $@" : ''));
            POSIX::_exit(0);
        }
        push(@pids, $pid);
    }
    close($rd);
    select(undef, undef, undef, 0.3);
    close($wr);
    my @out;
    foreach my $pid (@pids) {
        waitpid($pid, 0);
        push(@out, {pid => $pid, exit => $? >> 8, result => slurp("$TMP/$prefix-result-$pid"), delivered => [split(/\n/, slurp("$TMP/$prefix-deliv-$pid.log"))]});
    }
    return @out;
}

section 'C1 dva soubezni odesilatele nad stejnym adresarem' => sub {
    my $S = service();
    qreset();

    my $total = 80;
    $S->addEmailToQueue(%MAIL, subject => "soubeh $_") foreach (1 .. $total);
    is(scalar(qfiles('new')), $total, "$total zprav ve fronte");

    my @run = senders('c1', 2, sub { return $S->sendAllEmail(); });
    is_deeply([map { $_->{'exit'} } @run], [0, 0], 'oba odesilatele dobehli');
    my @delivered = map { @{$_->{'delivered'}} } @run;
    my %times;
    $times{$_}++ foreach (@delivered);
    is(scalar(@delivered), $total, 'pocet doruceni = pocet zprav');
    is_deeply([grep { $times{$_} != 1 } sort keys %times], [], 'zadna zprava neodesla dvakrat');
    is(scalar(keys %times), $total, 'zadna zprava nechybi');
    is($run[0]->{'result'} + $run[1]->{'result'}, $total, 'soucet navratovych hodnot sendAllEmail = pocet zprav');
    is_deeply([map { $_->{'result'} + 0 } @run], [map { scalar(@{$_->{'delivered'}}) } @run], 'kazdy odesilatel vraci pocet zprav, ktere odeslal sam');
    cmp_ok(scalar(@{$_->{'delivered'}}), '>', 0, "odesilatel $_->{'pid'} neco odeslal (behy se opravdu prekryvaly)") foreach (@run);
    is(qcount(), 'tmp=0 new=0 work=0 failed=0', 'fronta je prazdna');

    # s volbou limit si kazdy vezme jen svuj dil
    $S->addEmailToQueue(%MAIL, subject => "limit $_") foreach (1 .. 60);
    @run       = senders('c1b', 2, sub { return $S->sendAllEmail(limit => 20); });
    @delivered = map { @{$_->{'delivered'}} } @run;
    %times     = ();
    $times{$_}++ foreach (@delivered);
    is_deeply([map { $_->{'result'} + 0 } @run], [20, 20], 'limit 20: kazdy odesilatel odesle 20 zprav');
    is(scalar(keys %times), 40, '... dohromady 40 ruznych');
    is(qcount(), 'tmp=0 new=20 work=0 failed=0', '... a 20 jich ceka dal');
};

section 'C2 zprava opustena odesilatelem se po lhute vrati do fronty' => sub {
    my $S = service();
    qreset();
    at($T0);
    $S->addEmailToQueue(%MAIL, subject => 'opustena');
    my $id = name_parts((qfiles('new'))[0])->{'id'};

    # odesilatel skonci uprostred odesilani
    my $pid = fork();
    die "fork: $!" unless (defined($pid));
    if ($pid == 0) {
        $SIG{'TERM'} = 'DEFAULT';
        no warnings 'redefine';
        *Net::SMTP::new = sub { POSIX::_exit(7); };
        $S->sendAllEmail();
        POSIX::_exit(0);
    }
    waitpid($pid, 0);
    is($? >> 8, 7, 'odesilatel skoncil uprostred odesilani');
    is(qcount(), 'tmp=0 new=0 work=1 failed=0', 'zprava zustala privlastnena v adresari work') or return;
    like((qfiles('work'))[0], qr/\A0*$T0-$pid\.[0-9]{17}-[0-9]{11}-0000-$id\.msg\z/, '... pod nazvem <cas privlastneni>-<pid>.<nazev zpravy>');
    is(mode("${QDIR}work/" . (qfiles('work'))[0]), '0600', '... s pravy 0600');

    at($T0 + 900);
    is(with_smtp(sub { $S->sendAllEmail() }), 0, 'do lhuty email.claim_timeout ji jiny odesilatel nebere');
    is(qcount(), 'tmp=0 new=0 work=1 failed=0', '... zustava v adresari work');
    is(scalar(@T48::SMTP::SENT), 0, '... a nic neodeslo');

    at($T0 + 901);
    $T48::SMTP::DOWN = 1;
    my $mark = log_mark();
    is(with_smtp(sub { $S->sendAllEmail() }), 0, 'po lhute se vrati do fronty (server je zrovna nedostupny)');
    $T48::SMTP::DOWN = 0;
    is(qcount(), 'tmp=0 new=1 work=0 failed=0', '... je v adresari new');
    my $p = name_parts((qfiles('new'))[0]);
    is_deeply([$p->{'id'}, $p->{'tries'}, $p->{'ready'}], [$id, 2, $T0], '... se stejnym id a casem started; pokus opusteny i ten neuspesny se pocitaji');
    like(log_since($mark), qr/\[E\][^\n]*Email: zprava id:$id se vraci do fronty - odesilatel ji drzel dele nez 900 s/, '... a vraceni je v logu');

    is(with_smtp(sub { $S->sendAllEmail() }), 1, 'dalsi beh ji odesle');
    is_deeply([subjects()], ['opustena'], '... prave jednou');
    is(qcount(), 'tmp=0 new=0 work=0 failed=0', 'fronta je prazdna');

    # kratsi lhuta z konfigurace; opustena zprava po 3 dnech od started se vyradi
    $S->addEmailToQueue(%MAIL, subject => 'opustena 2');
    my $name = (qfiles('new'))[0];
    CORE::rename("${QDIR}new/$name", sprintf('%swork/%011d-%d.%s', $QDIR, $T0 + 901, 99999, $name)) or die $!;
    {
        local $CONF->{'email'}->{'claim_timeout'} = 60;
        at($T0 + 901 + 60);
        is(with_smtp(sub { $S->sendAllEmail() }), 0, 'claim_timeout 60: po 60 sekundach jeste ne');
        at($T0 + 901 + 61);
        is(with_smtp(sub { $S->sendAllEmail() }), 1, '... po 61 ano');
    }
    $S->addEmailToQueue(%MAIL, subject => 'opustena 3');
    $name = (qfiles('new'))[0];
    my $late = name_parts($name)->{'id'};
    CORE::rename("${QDIR}new/$name", sprintf('%swork/%011d-%d.%s', $QDIR, $T0 + 1000, 99999, $name)) or die $!;
    at($T0 + 4 * 86400);
    is(with_smtp(sub { $S->sendAllEmail() }), 0, 'opustena zprava po 3 dnech od started neodejde');
    is(scalar(qfiles('failed')), 1, '... je vyrazena');
    like((queued())[0]->{'text'}, qr/^id: $late to: jan\@example\.cz$/m, '... a administrator o ni dostane report');

    # docasne soubory, ktere po sobe zapis nechal
    put("${QDIR}tmp/stary.msg", "x");
    put("${QDIR}tmp/novy.msg",  "x");
    utime(time() - 7200, time() - 7200, "${QDIR}tmp/stary.msg");
    at(time());
    with_smtp(sub { $S->sendAllEmail() });
    ok(!-e "${QDIR}tmp/stary.msg", 'docasny soubor starsi nez hodinu se smaze');
    ok(-e "${QDIR}tmp/novy.msg",   'cerstvy docasny soubor zustava');
};

# =====================================================================================================
# D. doruceni na mistni SMTP server
# =====================================================================================================
SKIP: {
    my $dir = "$TMP/smtp-d";
    my ($port, $pid) = smtp_server($dir);
    skip 'nelze spustit testovaci SMTP server', 1 unless ($port);

    section 'D doruceni na mistni SMTP server: presne bajty zpravy' => sub {
        my $S = service();
        qreset();
        req();
        local $CONF->{'smtp_test'}->{'port'}    = $port;
        local $CONF->{'smtp_test'}->{'timeout'} = 10;

        my $file = put("$TMP/att/priloha.txt", "PRILOHA\n");
        is(
            $S->sendTemplate(
                to           => ['jan@example.cz', '"Novak, Jan" <novak@example.cz>'],
                cc           => 'kopie@example.cz',
                bcc          => 'skryta@example.cz',
                from         => "Obchod \xc5\xa0koda <obchod\@example.cz>",
                replyto      => 'podpora@example.cz',
                template     => 'Pages/order/email_wire.html',
                subject_text => "Potvrzen\xc3\xad objedn\xc3\xa1vky\r\nBcc: vlozena\@example.cz",
                vars         => {name => "Jan Nov\xc3\xa1k", note => "prvni radek\n.tecka na zacatku\nBcc: telo\@example.cz = 100%"},
                attachments  => [$file],
            ),
            1,
            'sendTemplate s prilohou'
        );
        is($S->sendTemplate(to => 'eva@example.cz', template => 'Pages/order/email_text.html', subject => 'order.title', vars => {name => 'Eva'}, lang => 'EN'), 1, 'druha zprava bez prilohy');
        fin();

        is($S->sendAllEmail(), 2, 'sendAllEmail odeslal obe zpravy pres skutecny Net::SMTP');
        is(qcount(), 'tmp=0 new=0 work=0 failed=0', 'fronta je prazdna');

        my @got = map { session($_) } sessions($dir, 2);
        is(scalar(@got), 2, 'server prijal dve spojeni') or return;

        my $one = $got[0];
        is_deeply($one->{'commands'}, ['EHLO pwe.test', 'MAIL FROM:<obchod@example.cz>', 'RCPT TO:<jan@example.cz>', 'RCPT TO:<novak@example.cz>', 'RCPT TO:<kopie@example.cz>', 'RCPT TO:<skryta@example.cz>'], 'obalka: odesilatel a kazdy prijemce jednou') or diag(join('|', @{$one->{'commands'}}));
        is_deeply($one->{'after'}, ['QUIT'], 'po zprave klient spojeni ukonci');

        my $message = $one->{'message'};
        unlike($message, qr/(?<!\r)\n/, 'vsechny radky zpravy konci CRLF');
        unlike($message, qr/[^\x0d\x0a\x20-\x7e]/, 'zprava je 7bitova');
        like($message, qr/\ADate: [A-Z][a-z]{2}, [0-9]{1,2} [A-Z][a-z]{2} [0-9]{4} [0-9:]{8} [+-][0-9]{4}\r\nMessage-ID: <[^<>\s]+\@example\.cz>\r\n/, 'hlavicky Date a Message-ID');
        my ($b1) = ($message =~ /^Content-Type: multipart\/mixed; boundary="([a-f0-9]{29})"\r$/m);
        my ($b2) = ($message =~ /^Content-Type: multipart\/alternative; boundary="([a-f0-9]{29})"\r$/m);
        ok((defined($b1) and defined($b2) and $b1 ne $b2), 'oddelovace casti') or return;
        (my $fixed = $message) =~ s/\ADate: [^\r\n]*\r\nMessage-ID: [^\r\n]*\r\n//;
        $fixed =~ s/\Q$b1\E/B1/g;
        $fixed =~ s/\Q$b2\E/B2/g;
        is($fixed, join("\r\n", wire_expected()) . "\r\n", 'zprava bajt po bajtu (bez Date, Message-ID a nahodnych oddelovacu)');
        is(mime_decode(header($message, 'Subject')), "Potvrzen\xc3\xad objedn\xc3\xa1vky Bcc: vlozena\@example.cz", 'predmet po dekodovani: jeden radek v UTF-8');
        is(scalar(() = $message =~ /^Subject:/mg), 1, 'prave jedna hlavicka Subject');

        my $two = $got[1];
        is_deeply($two->{'commands'}, ['EHLO pwe.test', 'MAIL FROM:<shop@test.local>', 'RCPT TO:<eva@example.cz>'], 'druha zprava: obalka');
        like($two->{'message'}, qr/^Subject: Order\r$/m, '... predmet v jazyce e-mailu');
        like($two->{'message'}, qr/^Content-Type: multipart\/mixed; boundary=/m, '... dve tela = vicedilna zprava');
        like($two->{'message'}, qr/\r\nContent-Type: text\/plain; charset=UTF-8\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\nHello, Eva!\r\n\r\nText psany rucne =3D bez znacek\.\r\n--=20\r\nPWE\r\n/, '... textova cast');
        like($two->{'message'}, qr/\r\nContent-Type: text\/html; charset=UTF-8\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\n<p>Hello, <b>Eva<\/b><\/p>\r\n/, '... HTML cast');
        cmp_ok(index($two->{'message'}, 'text/plain'), '<', index($two->{'message'}, 'text/html'), '... text pred HTML (HTML je preferovane telo)');
    };

    kill('TERM', $pid);
    waitpid($pid, 0);
    @SERVERS = grep { $_ != $pid } @SERVERS;
}

# zprava z prvniho spojeni sekce D tak, jak ma prijit (radky bez CRLF)
sub wire_expected {
    return (
        'From: =?UTF-8?Q?Obchod_=C5=A0koda?= <obchod@example.cz>',
        'To: jan@example.cz,',
        ' "Novak, Jan" <novak@example.cz>',
        'Cc: kopie@example.cz',
        'Reply-To: podpora@example.cz',
        'Subject: =?UTF-8?Q?Potvrzen=C3=AD_objedn=C3=A1vky_Bcc=3A_vlozena=40exam?=',
        ' =?UTF-8?Q?ple=2Ecz?=',
        'MIME-Version: 1.0',
        'Content-Type: multipart/mixed; boundary="B1"',
        '',
        '--B1',
        'Content-Type: multipart/alternative; boundary="B2"',
        '',
        '--B2',
        'Content-Type: text/plain; charset=UTF-8',
        'Content-Transfer-Encoding: quoted-printable',
        '',
        'Dobr=C3=BD den, Jan Nov=C3=A1k',
        '',
        'prvni radek .tecka na zacatku Bcc: telo@example.cz =3D 100%',
        '',
        '',
        '',
        '--B2',
        'Content-Type: text/html; charset=UTF-8',
        'Content-Transfer-Encoding: quoted-printable',
        '',
        '<p>Dobr=C3=BD den, Jan Nov=C3=A1k</p>',
        '<pre>prvni radek',
        '..tecka na zacatku',
        'Bcc: telo@example.cz =3D 100%</pre>',
        '',
        '',
        '',
        '--B2--',
        '--B1',
        'Content-Type: text/plain; charset=UTF-8; name="priloha.txt"',
        'Content-Transfer-Encoding: base64',
        'Content-Disposition: attachment; filename="priloha.txt"',
        '',
        'UFJJTE9IQQo=',
        '',
        '',
        '',
        '--B1--',
        '',
        '',
    );
}

SKIP: {
    # [nazev, odpovedi serveru, krok, kod, trvale odmitnuti, text chyby]
    my @cases = (
        ['neznamy adresat (550 5.1.1)',          {rcpt => '550 5.1.1 User unknown'},                   'RCPT TO',   550, 1, qr/\ASMTP RCPT TO failed: 550 5\.1\.1 User unknown\z/],
        ['550 bez rozsireneho kodu',             {rcpt => '550 No such user here'},                    'RCPT TO',   550, 1, qr/\ASMTP RCPT TO failed: 550 No such user here\z/],
        ['viceradkova odpoved 550',              {rcpt => "550-5.1.1 The account\r\n550 5.1.1 does not exist"}, 'RCPT TO', 550, 1, qr/\ASMTP RCPT TO failed: 550 5\.1\.1 The account\n5\.1\.1 does not exist\z/],
        ['docasne odmitnuti (450)',              {rcpt => '450 4.2.0 Greylisted'},                     'RCPT TO',   450, 0, qr/: 450 4\.2\.0 Greylisted\z/],
        ['zakazane preposilani (554 5.7.1)',     {rcpt => '554 5.7.1 Relay access denied'},            'RCPT TO',   554, 0, qr/: 554 5\.7\.1 Relay access denied\z/],
        ['server vyzaduje prihlaseni (530)',     {mail => '530 Authentication required'},              'MAIL FROM', 530, 0, qr/\ASMTP MAIL FROM failed: 530 Authentication required\z/],
        ['odmitnuty odesilatel (553 5.1.8)',     {mail => '553 5.1.8 Sender address rejected'},        'MAIL FROM', 553, 1, qr/\ASMTP MAIL FROM failed: 553/],
        ['prikaz DATA odmitnut (554 5.5.1)',     {data => '554 5.5.1 No valid recipients'},            'DATA',      554, 1, qr/\ASMTP DATA failed: 554 5\.5\.1 No valid recipients\z/],
        ['zprava je prilis velka (552 5.3.4)',   {end => '552 5.3.4 Message size exceeds fixed limit'}, 'DATA',     552, 1, qr/\ASMTP DATA failed: 552 5\.3\.4/],
        ['obsah odmitnut politikou (550 5.7.1)', {end => '550 5.7.1 Message rejected as spam'},        'DATA',      550, 0, qr/\ASMTP DATA failed: 550 5\.7\.1/],
        ['server spojeni ukonci pri RCPT',       {rcpt => 'close'},                                    'RCPT TO',   421, 0, qr/\ASMTP RCPT TO failed: 421 /],
        ['zprava prijata',                       {},                                                   undef,     undef, 0, undef],
    );
    my ($port, $pid) = smtp_script_server(map { $_->[1] } @cases);
    skip 'nelze spustit testovaci SMTP server', 1 unless ($port);

    section 'D2 Libs::Send: krok a kod odpovedi, kterou odeslani skoncilo (skutecny Net::SMTP)' => sub {
        my $send = sub {
            my (%conf) = @_;
            my $s = Libs::Send->new({host => '127.0.0.1', port => $port, timeout => 10, hello => 'pwe.test', %conf});
            $s->setFrom('shop@test.local');
            $s->setTo('jan@example.cz');
            $s->setSubjectUTF8('S');
            $s->setBodyPlainUTF8('T');
            return ($s, $s->send());
        };
        foreach my $case (@cases) {
            my ($name, undef, $step, $code, $permanent, $text) = @{$case};
            my ($s, $result) = $send->();
            if (defined($text)) { like($result, $text, "$name: text chyby") }
            else                { is($result, undef, "$name: send vraci undef") }
            is_deeply([$s->errorStep(), $s->errorCode(), $s->isPermanentError()], [$step, $code, $permanent], '... errorStep, errorCode, isPermanentError');
        }

        # chyba pred rozhovorem se serverem neni odpoved serveru
        my ($s, $result) = $send->(port => 1, timeout => 1);
        like($result, qr/\ACould not connect to SMTP host/, 'nedostupny server: text chyby');
        is_deeply([$s->errorStep(), $s->errorCode(), $s->isPermanentError()], [undef, undef, 0], '... zadny krok ani kod, neni to trvale odmitnuti');
        $s = Libs::Send->new({host => '127.0.0.1', port => $port});
        $s->setFrom('shop@test.local');
        $s->setTo('neni adresa');
        like($s->send(), qr/\AInvalid email address/, 'neplatna adresa: text chyby');
        is_deeply([$s->errorStep(), $s->errorCode(), $s->isPermanentError()], [undef, undef, 0], '... zadny krok ani kod');
    };
    kill('TERM', $pid);
}

# =====================================================================================================
# E. cely engine nad webem bez databaze
# =====================================================================================================
SKIP: {
    my $dir = "$TMP/smtp-e";
    my ($port, $pid) = smtp_server($dir);
    skip 'nelze spustit testovaci SMTP server', 1 unless ($port);

    # web bez sekce email: uloziste i adresar fronty jsou vychozi
    my $SITE = PWE::TestWeb::create(
        "$TMP/e2e",
        name  => 'T48E',
        conf  => {%WEBCONF, web => {email_from => 'shop@test.local'}, smtp_test => {port => $port, timeout => 10}},
        files => {%FILES},
    );
    my $queue = "${SITE}sessions/mailqueue/";
    (my $home = $SITE) =~ s{/+\z}{};

    my $cgi = sub {
        my (%o) = @_;
        my ($out, $err) = run_cgi($SITE, core => $ROOT, loglevel => 3, %o);
        return {%{parse_response($out)}, raw => $out, log => $err};
    };

    # perl pwe.fcgi --cli ... v prostredi bez webserveru
    my $cli = sub {
        my (@args) = @_;
        my %env = ('PATH' => ($ENV{'PATH'} || '/usr/bin:/bin'), 'PERL5LIB' => "$home:$ROOT", 'PWE_CONF_pwe_home' => "$home/", 'PWE_CONF_pwe_core' => "$ROOT/", 'PWE_CONF_log_loglevel' => 3, 'PWE_CONF_log_logout' => 'STDERR');
        my ($outf, $errf) = ("$TMP/cli.out", "$TMP/cli.err");
        my $child = fork();
        die "fork: $!" unless (defined($child));
        if (!$child) {
            $SIG{'TERM'} = 'DEFAULT';
            chdir($home) or POSIX::_exit(126);
            %ENV = %env;
            open(STDIN,  '<', '/dev/null');
            open(STDOUT, '>', $outf);
            open(STDERR, '>', $errf);
            exec($^X, "$ROOT/pwe.fcgi", '--cli', @args) or POSIX::_exit(127);
        }
        my $killed = 0;
        local $SIG{'ALRM'} = sub { $killed = 1; kill('KILL', $child); };
        alarm(90);
        waitpid($child, 0);
        my $status = $?;
        alarm(0);
        return {out => slurp($outf), err => slurp($errf), code => ($killed ? -1 : $status >> 8)};
    };

    section 'E cely engine: akce stranky zaradi e-mail, akce z prikazove radky odesle frontu' => sub {
        my $x = $cgi->(post => 'page=order&func=send&email=jan%40example.cz&name=Jan+Nov%C3%A1k&number=2026%2F001');
        is($x->{'status'}, 200, 'request stranky s akci, ktera vola sendTemplate') or diag($x->{'raw'} . $x->{'log'});
        is($x->{'body'}, 'QUEUED 1 LANG CZE', '... e-mail je zarazen');
        unlike($x->{'log'}, qr/\[E\]/, '... bez chyby v logu') or diag($x->{'log'});
        like($x->{'log'}, qr/\[I\][^\n]*ADD email to queue from:shop\@test\.local to:jan\@example\.cz/, '... zarazeni je v logu');

        $x = $cgi->(post => 'page=order&func=send&email=john%40example.com&name=John&mail_lang=EN&number=7%0D%0ABcc%3A+evil%40example.cz');
        is($x->{'body'}, 'QUEUED 1 LANG CZE', 'e-mail v jinem jazyce: zarazen a jazyk requestu se nezmenil');
        unlike($x->{'log'}, qr/\[E\]/, '... bez chyby v logu') or diag($x->{'log'});

        $x = $cgi->(post => 'page=order&func=send&email=jan%40example.cz%0D%0ABcc%3A+evil%40example.cz&name=X&number=1');
        is($x->{'body'}, 'INVALID', 'adresa s koncem radku neprojde validaci stranky');

        my @new = qfiles('new', $queue);
        is(qcount($queue), 'tmp=0 new=2 work=0 failed=0', 'web bez databaze a bez sekce email: fronta je v souborech pod sessions/mailqueue/') or return;
        is_deeply([map { mode("$queue$_") } '', qw(tmp new work failed)], [('0700') x 5], 'adresare fronty maji prava 0700');
        is_deeply([map { mode("${queue}new/$_") } @new], ['0600', '0600'], 'soubory zprav maji prava 0600');

        # soubor fronty neni dostupny pres web
        foreach my $script ("/sessions/mailqueue/new/$new[0]", "/assets/../sessions/mailqueue/new/$new[0]", "/static/../sessions/mailqueue/new/$new[0]") {
            $x = $cgi->(query => '', script => $script);
            unlike($x->{'raw'}, qr/PWEMAIL1|jan\@example\.cz/, "soubor fronty engine nevyda ($script)");
        }

        # akce pro odeslani fronty je jen pro prikazovou radku
        $x = $cgi->(query => 'page=order&func=cron', env => {GATEWAY_INTERFACE => 'CGI/1.1'});
        is($x->{'status'}, 404, 'akce cron pres webserver: 404');
        is(qcount($queue), 'tmp=0 new=2 work=0 failed=0', '... fronta se neodeslala');

        my $r = $cli->('page=order', 'func=cron');
        is($r->{'code'}, 0, 'pwe.fcgi --cli page=order func=cron konci kodem 0') or diag($r->{'err'});
        is($r->{'out'}, 'SENT 2', '... a odeslal obe zpravy');
        unlike($r->{'err'}, qr/\[E\]/, '... bez chyby v logu') or diag($r->{'err'});
        is(scalar(() = $r->{'err'} =~ /\[I\][^\n]*Send mail id:[0-9a-f]{24} to:[^\n]* is completed\./g), 2, '... odeslani obou zprav je v logu');
        is(qcount($queue), 'tmp=0 new=0 work=0 failed=0', 'fronta je prazdna');

        my @got = map { session($_) } sessions($dir, 2);
        is(scalar(@got), 2, 'SMTP server prijal dve zpravy') or return;

        is_deeply($got[0]->{'commands'}, ['EHLO pwe.test', 'MAIL FROM:<shop@test.local>', 'RCPT TO:<jan@example.cz>'], 'prvni zprava: obalka');
        is(mime_decode(header($got[0]->{'message'}, 'Subject')), $SUBJECT_CZE, '... predmet v jazyce requestu');
        like($got[0]->{'message'}, qr/<h1>Dobr=C3=BD den, Jan Nov=C3=A1k<\/h1>\r\n/, '... HTML cast s texty stranky a hodnotou z formulare');
        like($got[0]->{'message'}, qr/\r\n\r\nDobr=C3=BD den, Jan Nov=C3=A1k\r\n\r\n/, '... textova cast');

        is_deeply($got[1]->{'commands'}, ['EHLO pwe.test', 'MAIL FROM:<shop@test.local>', 'RCPT TO:<john@example.com>'], 'druha zprava: obalka jen se zadanym prijemcem');
        is(mime_decode(header($got[1]->{'message'}, 'Subject')), 'Order 7 Bcc: evil@example.cz confirmed', '... predmet v jazyce e-mailu, hodnota z formulare radek nezalomila');
        is(scalar(() = $got[1]->{'message'} =~ /^Bcc:/mgi), 0, '... zadna hlavicka Bcc');
        like($got[1]->{'message'}, qr/<h1>Hello, John<\/h1>\r\n/, '... HTML cast v jazyce e-mailu');

        $r = $cli->('page=order', 'func=cron');
        is($r->{'out'}, 'SENT 0', 'dalsi beh uz nema co odeslat');

        # e-mail zalozeny akci z prikazove radky (bez HTTP requestu) v jazyce prijemce
        $r = $cli->('page=order', 'func=remind');
        is($r->{'code'}, 0, 'pwe.fcgi --cli page=order func=remind konci kodem 0') or diag($r->{'err'});
        is($r->{'out'}, 'QUEUED 1 LANG CZE', '... akce z prikazove radky zaradila e-mail a jazyk behu se nezmenil');
        unlike($r->{'err'}, qr/\[E\]/, '... bez chyby v logu') or diag($r->{'err'});
        is(qcount($queue), 'tmp=0 new=1 work=0 failed=0', '... zprava ceka ve fronte');

        $r = $cli->('page=order', 'func=cron');
        is($r->{'out'}, 'SENT 1', 'dalsi beh ji odeslal');

        @got = map { session($_) } sessions($dir, 3);
        is(scalar(@got), 3, 'SMTP server prijal treti zpravu') or return;
        is_deeply($got[2]->{'commands'}, ['EHLO pwe.test', 'MAIL FROM:<shop@test.local>', 'RCPT TO:<eva@example.com>'], '... obalka');
        is(mime_decode(header($got[2]->{'message'}, 'Subject')), 'Order 9 confirmed', '... predmet v jazyce e-mailu');
        like($got[2]->{'message'}, qr/\r\n<p>Hello, <b>Eva<\/b><\/p>\r\n/, '... HTML cast v jazyce e-mailu');
        like($got[2]->{'message'}, qr/\r\nHello, Eva!\r\n/, '... textova cast ze sablony .txt.tmpl v jazyce e-mailu');
    };

    kill('TERM', $pid);
    waitpid($pid, 0);
    @SERVERS = grep { $_ != $pid } @SERVERS;
}

# =====================================================================================================
# F. fronta v databazi
# =====================================================================================================

# radek fronty v poradi sloupcu dotazu sendAllEmail
sub queue_row {
    my %r = (mid => 1, from => 'from@example.cz', to => 'to@example.cz', replyto => undef, cc => undef, bcc => undef, returnpath => undef, errorto => undef, subject => 'S', text => "Content-Type: text/plain\n\nT", textalt => undef, attachment => undef, timedif => 10, @_);
    return [@r{qw(mid from to replyto cc bcc returnpath errorto subject text textalt attachment timedif)}];
}

section 'F fronta v databazi: web s databazi pouziva tabulku mailqueue jako driv' => sub {
    qreset();
    delete local $CONF->{'email'}->{'storage'};

    my $EN = T48::Entities->new;
    my $DB = T48::DBI->new;
    my $S  = service(dbi => $DB, entities => $EN);

    # addEmailToQueue -> entita MailQueue
    is($S->addEmailToQueue(to => 'a@b.cz', from => 'x@y.cz', subject => "S\r\nBcc: v\@x.cz", text => "\n\nT", textalt => "\n\nALT", cc => 'c@d.cz', started => '2030-01-01 00:00:00'), 1, 'addEmailToQueue vraci 1');
    my $Q = $EN->last;
    is($Q->{'entity'}, 'MailQueue', 'zprava jde do entity MailQueue');
    is_deeply({%{$Q->{'set'}}}, {mailfrom => 'x@y.cz', mailto => 'a@b.cz', subject => 'S Bcc: v@x.cz', text => "\n\nT", textalt => "\n\nALT", replyto => undef, cc => 'c@d.cz', bcc => undef, returnpath => undef, errorto => undef, started => '2030-01-01 00:00:00'}, '... se stejnymi hodnotami sloupcu');
    is_deeply($Q->{'calls'}, ['flush', 'logit', 'commit'], '... flush, logit, commit');
    $S->addEmailToQueue(to => 'a@b.cz', from => 'x@y.cz', subject => 'S', text => 'T');
    is_deeply($EN->last->{'set'}->{'started'}, \'NOW()', 'bez started plati NOW() databaze');
    ok(!-e $QDIR, 'web s databazi bez klice email.storage soubory fronty nezaklada');

    # sendTemplate -> entita MailQueue
    req();
    is($S->sendTemplate(to => ['jan@example.cz', 'eva@example.cz'], %ORDER), 1, 'sendTemplate nad frontou v databazi');
    fin();
    $Q = $EN->last;
    is($Q->{'set'}->{'mailto'},   'jan@example.cz, eva@example.cz', '... prijemci');
    is($Q->{'set'}->{'mailfrom'}, 'shop@test.local',                '... odesilatel');
    is($Q->{'set'}->{'subject'},  $SUBJECT_CZE,                     '... predmet');
    is((part($Q->{'set'}->{'text'}))[1],    $HTML_CZE, '... HTML ve sloupci text');
    is((part($Q->{'set'}->{'textalt'}))[1], $TEXT_CZE, '... text ve sloupci textalt');
    is_deeply($Q->{'calls'}, ['flush', 'logit', 'commit'], '... flush, logit, commit');
    ok(!-e $QDIR, '... zadny soubor fronty');

    # sendAllEmail: dotaz, zamek spojeni, stavy
    $DB->{'rows'} = [queue_row(mid => 11, textalt => "Content-Type: text/plain\n\nALT"), queue_row(mid => 12, to => 'neni adresa'), queue_row(mid => 13, to => 'pozdni@example.cz', timedif => 3 * 86400 + 1), queue_row(mid => 14, to => 'docasne@example.cz')];
    $T48::SMTP::REJECT{'pozdni@example.cz'}  = '450 pozdeji';
    $T48::SMTP::REJECT{'docasne@example.cz'} = '450 pozdeji';
    is(with_smtp(sub { $S->sendAllEmail(limit => 5) }), 1, 'sendAllEmail vraci pocet odeslanych');
    like($DB->{'selects'}->[-1], qr/\Amid,mailfrom,mailto,replyto,cc,bcc,returnpath,errorto,subject,text,textalt,attachment, TIME_TO_SEC\(TIMEDIFF\(NOW\(\),started\)\) as `timedif` FROM mailqueue WHERE sendstatus = \? AND started <= NOW\(\) ORDER BY COALESCE\(updated, started\), mid LIMIT 5\z/, 'dotaz na frontu: v poradi posledniho pokusu');
    is_deeply($DB->{'updates'}, [['db1', 'mailqueue SET updated = NOW() WHERE mid = ? AND sendstatus = ?', [14, 'N']], ['commit', 'db1']],
        'docasne odmitnuta zprava dostane cas pokusu (zaradi se za cekajici); odeslana ani vyrazena ne');
    is_deeply($DB->{'calls'}, ['lock:db1:mailqueue', 'unlock:db1:mailqueue'], 'zamek spojeni mailqueue kolem odesilani');
    is($EN->status(11), 'Y',   'odeslana zprava ma stav Y');
    is($EN->status(12), 'E',   'zprava s neplatnou adresou ma stav E');
    is($EN->status(13), 'E',   'zprava neodeslana dele nez 3 dny ma stav E');
    is($EN->status(14), undef, 'docasne odmitnuta zprava zustava ve stavu N');
    like($T48::SMTP::SENT[0]->{'data'}, qr/\nALT\n.*\nT\n/s, 'alternativni telo jde pred hlavnim');
    my $report = $EN->last->{'set'};
    is($report->{'mailto'}, 'admin@test.local', 'report administratorovi');
    like($report->{'text'}, qr/^id: 12 to: neni adresa$/m, '... se seznamem vyrazenych zprav');
    like($report->{'text'}, qr/^UPDATE mailqueue SET sendstatus = 'N', started = NOW\(\) WHERE mid = 13;$/m, '... a s prikazem SQL pro vraceni do fronty');
    unlike($report->{'text'}, qr/updateSendResult|failed\//, '... bez pokynu pro frontu v souborech');

    $DB->{'lock'}  = 0;
    $DB->{'calls'} = [];
    is(with_smtp(sub { $S->sendAllEmail() }), 0, 'zamek drzi jiny proces: beh se preskoci');
    is(scalar(@T48::SMTP::SENT), 0, '... nic se neposila');
    $DB->{'lock'} = 1;

    is($S->updateSendResult(7, 'N'), 1, 'updateSendResult nad databazi');
    is_deeply([$EN->last->{'opts'}, $EN->last->{'set'}->{'sendstatus'}, $EN->last->{'calls'}->[-1]], [7, 'N', 'commit'], '... nastavi stav radku a potvrdi');
    ok(!-e $QDIR, 'fronta v databazi adresar fronty v souborech nikdy nezalozi');

    # prilohy nejde rozbalit kvuli prostredi: zprava zustava ve stavu N
    {
        my $tar = Archive::Tar->new;
        $tar->add_data('doklad.txt', "DOKLAD\n");
        my $EN4 = T48::Entities->new;
        my $S4  = service(dbi => T48::DBI->new(rows => [queue_row(mid => 41, attachment => MIME::Base64::encode_base64($tar->write))]), entities => $EN4);
        {
            no warnings 'redefine';
            local *Services::Email::Email::_tmpDir = sub { die "no writable temporary directory for attachments\n"; };
            is(with_smtp(sub { $S4->sendAllEmail() }), 0, 'docasny adresar priloh neni k dispozici: zprava neodejde');
            is(scalar(@{$EN4->{'created'}}), 0, 'regrese: ... zustava ve stavu N a administrator report nedostane');
        }
        is(with_smtp(sub { $S4->sendAllEmail() }), 1, 'jakmile docasny adresar je, zprava odejde');
        is($EN4->status(41), 'Y', '... a ma stav Y');
    }

    # conf email.storage => 'file' na webu s databazi
    {
        local $CONF->{'email'}->{'storage'} = 'file';
        my $EN2 = T48::Entities->new;
        my $S2  = service(dbi => T48::DBI->new, entities => $EN2);
        at($T0);
        is($S2->addEmailToQueue(%MAIL, subject => 'S'), 1, "email.storage => 'file' na webu s databazi");
        is(scalar(@{$EN2->{'created'}}), 0, '... entita se nepouzije');
        is(qcount(), 'tmp=0 new=1 work=0 failed=0', '... zprava je v souboru');
        qreset();
    }

    # conf email.storage => 'db' na webu, ktery entitu MailQueue nema
    {
        local $CONF->{'email'}->{'storage'} = 'db';
        my $S3   = service();
        my $mark = log_mark();
        my $r    = eval { $S3->addEmailToQueue(%MAIL, subject => 'S') };
        is($@, '', 'regrese: fronta v databazi bez entity MailQueue neskonci vyjimkou');
        is($r, undef, '... addEmailToQueue vraci undef');
        like(log_since($mark), qr/\[E\][^\n]*mailqueue: entita MailQueue neni k dispozici/, '... duvod je v logu');
        req();
        $r = eval { $S3->sendTemplate(to => 'jan@example.cz', %ORDER) };
        is($@, '', '... sendTemplate take ne');
        is($r, undef, '... a vraci undef');
        fin();
        ok(!-e $QDIR, '... nic se neuklada do souboru');
    }
    service();
};

section 'F2 fronta v databazi: server zpravu odmitne natrvalo (odpoved 5xx)' => sub {
    qreset();
    delete local $CONF->{'email'}->{'storage'};

    my $EN = T48::Entities->new;
    my $DB = T48::DBI->new;
    my $S  = service(dbi => $DB, entities => $EN);

    $DB->{'rows'} = [queue_row(mid => 21, to => 'neni@example.cz'), queue_row(mid => 22, to => 'politika@example.cz'), queue_row(mid => 23, to => 'jan@example.cz')];
    $T48::SMTP::REJECT{'neni@example.cz'}     = '550 5.1.1 User unknown';
    $T48::SMTP::REJECT{'politika@example.cz'} = '554 5.7.1 Relay access denied';
    is(with_smtp(sub { $S->sendAllEmail() }), 1, 'odejde jen prijata zprava');
    is($EN->status(21), 'E',   'regrese: zprava odmitnuta odpovedi 550 ma stav E hned (timedif 10 s)');
    is($EN->status(22), undef, 'zprava odmitnuta politikou serveru (5.7.1) zustava ve stavu N');
    is($EN->status(23), 'Y',   'prijata zprava ma stav Y');
    is_deeply($DB->{'updates'}, [['db1', 'mailqueue SET updated = NOW() WHERE mid = ? AND sendstatus = ?', [22, 'N']], ['commit', 'db1']], 'cas pokusu dostane jen zprava, ktera ve fronte zustava');
    my $report = $EN->last->{'set'};
    is($report->{'mailto'}, 'admin@test.local', 'report administratorovi');
    like($report->{'text'}, qr/^id: 21 to: neni\@example\.cz\n    duvod: SMTP RCPT TO failed: 550 5\.1\.1 User unknown$/m, '... s duvodem vyrazeni');
    unlike($report->{'text'}, qr/id: 22/, '... bez zpravy, ktera zustava ve fronte');

    # conf email.soft_bounce => 1: odmitnuti 5xx se bere jako docasne
    {
        local $CONF->{'email'}->{'soft_bounce'} = 1;
        my $EN2 = T48::Entities->new;
        my $S2  = service(dbi => T48::DBI->new(rows => [queue_row(mid => 31, to => 'neni@example.cz')]), entities => $EN2);
        is(with_smtp(sub { $S2->sendAllEmail() }), 0, 'email.soft_bounce => 1: zprava neodejde');
        is(scalar(@{$EN2->{'created'}}), 0, '... zustava ve stavu N a report nevznikne');
    }

    # report, ktery sam nejde dorucit, dalsi report nezalozi
    my $EN3 = T48::Entities->new;
    my $S3  = service(dbi => T48::DBI->new(rows => [queue_row(mid => 41, from => 'admin@test.local', to => 'admin@test.local', subject => 'PWE T48 : Seznam emailu ktere se po nekolika pokusech nepodarilo odeslat!')]), entities => $EN3);
    $T48::SMTP::REJECT{'admin@test.local'} = '550 5.1.1 User unknown';
    my $mark = log_mark();
    is(with_smtp(sub { $S3->sendAllEmail() }), 0, 'report odmitnuty serverem neodejde');
    is($EN3->status(41), 'E', '... ma stav E');
    is(scalar(@{$EN3->{'created'}}), 1, '... a novy report nevznikl');
    like(log_since($mark), qr/\[E\][^\n]*Error report email mid: 41 to 'admin\@test\.local' cannot be delivered - check conf web\.email_admin/, '... chyba je v logu');
};

# =====================================================================================================
# make check: nastaveni fronty e-mailu
# =====================================================================================================
section 'G make check: kontroly nastaveni sluzby Email' => sub {
    my $n     = 0;
    my $check = sub {
        my (%o) = @_;
        my $web = PWE::TestWeb::create("$TMP/check" . ++$n, name => 'T48C' . $n, conf => $o{'conf'}, files => ($o{'files'} || {}));
        return scalar(`$^X $ROOT/tools/check-webapp.pl --static --verbose $web 2>&1`);
    };
    my %on = (core_services => ['Throttle', 'Email'], smtp_servers => ['smtp_primary']);

    my $out = $check->(conf => {pwe => {%on}});
    like($out, qr/^OK   fronta e-mailu \(sluzba Email\): soubory v sessions\/mailqueue\//m, 'web bez databaze: fronta v souborech ve vychozim adresari') or diag($out);
    unlike($out, qr/^(?:FAIL|WARN) [^\n]*(?:email\.|sluzba Email)/m, '... bez chyby a varovani');

    $out = $check->(conf => {pwe => {core_services => ['Throttle']}, email => {storage => 'db'}});
    unlike($out, qr/email\.storage|fronta e-mailu|sluzba Email/, 'web bez sluzby Email: sekce email se nekontroluje');

    $out = $check->(conf => {pwe => {%on}, email => {storage => 'db'}});
    like($out, qr/^FAIL email\.storage = db, ale web nema databazi/m,                                'fronta v databazi na webu bez databaze je chyba');
    like($out, qr/^FAIL email\.storage = db, ale entita MailQueue neni ve webu ani v pwe\.core_entities/m, '... stejne jako chybejici entita MailQueue');

    $out = $check->(conf => {pwe => {%on}, email => {storage => 'redis'}});
    like($out, qr/^FAIL email\.storage = 'redis' engine nezna \(file, db\)/m, 'nezname uloziste je chyba');

    $out = $check->(conf => {pwe => {%on, assets_dir => 'assets/, static/'}, email => {dir => 'static/queue/'}});
    like($out, qr/^FAIL email\.dir 'static\/queue\/' lezi v adresari, ktery web zverejnuje \(pwe\.assets_dir 'static\/'\)/m, 'adresar fronty ve zverejnenem adresari je chyba');

    $out = $check->(conf => {pwe => {%on, upload_dir => '/uploadfile/'}, email => {dir => 'uploadfile/mail/'}});
    like($out, qr/^FAIL email\.dir 'uploadfile\/mail\/' lezi v adresari, ktery web zverejnuje \(pwe\.upload_dir/m, '... i kdyz je verejny adresar zapsany s lomitkem na zacatku');

    $out = $check->(conf => {pwe => {%on}, email => {dir => 'sessions/../static/q/'}});
    like($out, qr/^FAIL email\.dir 'sessions\/\.\.\/static\/q\/' obsahuje '\.\.'/m, "adresar fronty s '..' je chyba");

    $out = $check->(conf => {pwe => {%on, smtp_servers => []}});
    like($out, qr/^WARN sluzba Email je zapnuta, ale pwe\.smtp_servers je prazdne/m, 'prazdne pwe.smtp_servers je varovani');

    # web s databazi: bez klice storage plati db
    my %db = (files => {'conf/mariadb.dbversion' => "-- 1\nCREATE TABLE IF NOT EXISTS `session` (sid VARCHAR(64));\n"});
    $out = $check->(conf => {pwe => {%on}}, %db);
    like($out, qr/^FAIL email\.storage = db, ale entita MailQueue neni/m, 'web s databazi bez klice storage: chybejici entita MailQueue je chyba');
    $out = $check->(conf => {pwe => {%on, core_entities => ['MailQueue']}}, %db);
    unlike($out, qr/^FAIL email\./m, 'web s databazi a entitou MailQueue: bez chyby');
    like($out, qr/^WARN conf\/mariadb\.dbversion nezaklada tabulku mailqueue, ale email\.storage = db/m, '... chybejici krok migrace je varovani');
    $out = $check->(conf => {pwe => {%on, core_entities => ['MailQueue']}}, files => {'conf/mariadb.dbversion' => "-- 1\nCREATE TABLE IF NOT EXISTS `mailqueue` (\n mid INT\n);\n"});
    unlike($out, qr/^(?:FAIL|WARN) [^\n]*(?:email\.|mailqueue)/m, 'web s databazi, entitou i tabulkou mailqueue: bez chyby a varovani');
    $out = $check->(conf => {pwe => {%on}, email => {storage => 'file'}}, %db);
    like($out, qr/^OK   fronta e-mailu \(sluzba Email\): soubory v sessions\/mailqueue\//m, 'web s databazi a storage file: fronta v souborech');
};

# =====================================================================================================
# log
# =====================================================================================================
{
    my $log = slurp($LOGFILE);
    cmp_ok(scalar(() = $log =~ /ADD email to queue/g), '>', 100, 'log testu obsahuje zaznamy sluzby');
    unlike($log, qr/TAJNE-48/, 'telo zpravy ani promenne sablony se do logu nedostanou (uroven debug)');
    unlike($log, qr/Pozn\xc3\xa1mka|uvozovky/, '... ani po castech');
}

done_testing();
