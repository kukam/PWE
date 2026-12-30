package Libs::Send;

=head1 NAME

Libs::Send - odesilani e-mailu pres SMTP (Net::SMTP): hlavicky, UTF-8 predmet, multipart tela a prilohy

=cut

# http://robertmaldon.blogspot.cz/2006/10/sending-email-through-google-smtp-from.html
# https://en.wikipedia.org/wiki/Variable_envelope_return_path (verp)
# http://stackoverflow.com/questions/11440475/verp-and-perl-postfix-not-working

use strict;
use warnings;
use Net::SMTP;
use File::Spec;
use Time::Local;
use MIME::Base64;
use LWP::MediaTypes;
use MIME::QuotedPrint;
use Cz::Cstocs 'utf8_ascii';
use Mail::RFC822::Address qw(valid);

# hostitele, u kterych uz bylo vypsano varovani o prihlaseni bez TLS (jednou za proces)
my %AUTH_WARNED;

=head1 CONSTRUCTOR

    use Libs::Send;

    my $smtp = new Libs::Send(
        {
            host 	    => "smtp.domain.net",
            port        => 25,
            timeout	    => 30,
            debug 	    => 0,
            hello 	    => 'my.domain.net',
            ssl         => 0,   # 1/0
            starttls    => 0,   # 1/0
            authid      => 'username@domain.net',
            authpw      => 'password',
            auth_require_tls => 1,              # 1 = AUTH jen pres ssl/starttls (mimo localhost)
            ssl_ca_file      => '/cesta/ca.pem',    # vlastni certifikacni autorita (nepovinne)
            ssl_verify       => 1,              # 0 = neoverovat certifikat serveru
        }
    );

    $smtp->setFrom('username@domain.net');
    $smtp->setTo('username@domain.net');
    $smtp->setSubjectUTF8($subject);
    $smtp->setBodyPlainUTF8($body);
    my $result = $smtp->send(); # undef = OK, msg = Error
    if ($result and $smtp->isPermanentError()) { ... }    # server zpravu odmitl natrvalo (odpoved 5xx)
    ...

    $smtp->setSubject($subject);
    $smtp->setSubjectUTF8($subject);
    $smtp->setSubjectUTF8toASCI($subject);

    # multi To
    $smtp->setTo('username1@domain.net');
    $smtp->setTo('username2@domain.net');

    # multi Cc
    $smtp->setCc('username1@domain.net');
    $smtp->setCc('username2@domain.net');

    # multi Bcc
    $smtp->setBcc('username1@domain.net');
    $smtp->setBcc('username2@domain.net');

    # single replyTo
    $smtp->setReplyTo('username@domain.net');

    # single Return-Path
    $smtp->setReturnPath('username@domain.net');

    # single Errors-To
    $smtp->setErrorTo('username@domain.net');

    # custom body
    $smtp->setBody("Content-Type: text/plain; charset=UTF-8\n\n".$body);

    # multi body (alternative_body + body)
    $smtp->setBodyPlainUTF8($body1); # Alternative body is fist!
    $smtp->setBodyHtmlUTF8($body2);

    # multi attachments
    $smtp->setAttachment("/tmp/file1.txt");
    $smtp->setAttachment("/tmp/file2.txt");
    $smtp->setAttachment("/tmp/file3.txt");

    Adresa je bud "adresa", nebo "Jmeno <adresa>" (jmeno s carkou patri do uvozovek); vice adres se
    predava opakovanym volanim setteru (seznam v jednom retezci rozdeli splitAddressList).
    Predmet je vzdy jeden radek (CR/LF se nahradi mezerou). Metody *UTF8 prijimaji bajty v UTF-8
    i znakovy retezec Perlu. Nahodne hodnoty (boundary, Message-ID) se berou z /dev/urandom.

=cut

=head2 B<[Public] new($conf)>

    Konstruktor odesilace e-mailu pres SMTP (Net::SMTP). Konfigurace: host, port (25), timeout (30),
    debug, hello (HELO jmeno; bez nej se pouzije host), ssl (1/0), starttls (1/0), authid, authpw,
    auth_require_tls (1 = prihlaseni AUTH se bez ssl/starttls odmitne, pokud server neni localhost;
    vychozi 0 = jen varovani na STDERR), ssl_ca_file (soubor s certifikacni autoritou serveru),
    ssl_verify (vychozi 1; 0 = certifikat serveru se neoveruje).
    Konfigurace se typicky bere ze sekce conf <smtp_servers> (napr. smtp_primary).

=cut

sub new {
    my ($class, $conf) = @_;

    my $self = {
        debug    => (defined($conf->{'debug'})    ? $conf->{'debug'}    : 0),
        timeout  => (defined($conf->{'timeout'})  ? $conf->{'timeout'}  : 30),
        host     => (defined($conf->{'host'})     ? $conf->{'host'}     : "localhost"),
        port     => (defined($conf->{'port'})     ? $conf->{'port'}     : "25"),
        hello    => (defined($conf->{'hello'})    ? $conf->{'hello'}    : (defined($conf->{'host'}) ? $conf->{'host'} : "localhost.localdomain")),
        authid   => (defined($conf->{'authid'})   ? $conf->{'authid'}   : undef),
        authpw   => (defined($conf->{'authpw'})   ? $conf->{'authpw'}   : undef),
        ssl      => (defined($conf->{'ssl'})      ? $conf->{'ssl'}      : 0),
        starttls => (defined($conf->{'starttls'}) ? $conf->{'starttls'} : 0),
        auth_require_tls => (defined($conf->{'auth_require_tls'}) ? $conf->{'auth_require_tls'} : 0),
        ssl_ca_file      => (defined($conf->{'ssl_ca_file'})      ? $conf->{'ssl_ca_file'}      : undef),
        ssl_verify       => (defined($conf->{'ssl_verify'})       ? $conf->{'ssl_verify'}       : 1),
        from     => [],
        replyto  => [],
        rpath    => [],
        errto    => [],
        subject  => undef,
        to       => [],
        cc       => [],
        bcc      => [],
        body     => [],
        attachments => [],
    };

    bless $self, $class;
    return $self;
}

=head2 B<[Public] setSubject($subject)>

    Nastavi predmet bez kodovani (jen ASCII). Predmet je jeden radek: CR/LF se nahradi mezerou,
    ostatni ridici znaky se odstrani.

=cut

sub setSubject {
    my ($self, $subject) = @_;
    $self->{'subject'} = $self->_headerText($subject) if (defined($subject));
}

=head2 B<[Public] setSubjectUTF8($subject)>

    Nastavi predmet v UTF-8 zakodovany dle RFC 2047 (=?UTF-8?Q?...?=), pokud obsahuje ne-ASCII znaky.
    Predmet je jeden radek (CR/LF se nahradi mezerou); prijima bajty v UTF-8 i znakovy retezec.

=cut

sub setSubjectUTF8 {
    my ($self, $subject) = @_;
    $self->{'subject'} = $self->_encodeSubject($self->_headerText($subject), 'UTF-8') if (defined($subject));
}

=head2 B<[Public] setSubjectUTF8toASCI($subject)>

    Nastavi predmet prevedeny z UTF-8 na ASCII bez diakritiky (Cz::Cstocs). Predmet je jeden radek
    (CR/LF se nahradi mezerou); znaky, ktere prevest nejdou, se zakoduji dle RFC 2047.

=cut

sub setSubjectUTF8toASCI {
    my ($self, $subject) = @_;
    $self->{'subject'} = $self->_encodeSubject($self->_headerText(utf8_ascii($self->_headerText($subject))), 'UTF-8') if (defined($subject));
}

=head2 B<[Public] setFrom($from)>

    Nastavi odesilatele (pouzije se prvni nastaveny).

=cut

sub setFrom {
    my ($self, $from) = @_;
    push(@{$self->{'from'}}, $from) if (defined($from));
}

=head2 B<[Public] setReturnPath($address)>

    Nastavi hlavicku Return-Path (prvni nastavena).

=cut

sub setReturnPath {
    my ($self, $rpath) = @_;
    push(@{$self->{'rpath'}}, $rpath) if (defined($rpath));
}

=head2 B<[Public] setErrorTo($address)>

    Nastavi hlavicku Errors-To (prvni nastavena).

=cut

sub setErrorTo {
    my ($self, $errto) = @_;
    push(@{$self->{'errto'}}, $errto) if (defined($errto));
}

=head2 B<[Public] setTo($to)>

    Prida prijemce (lze volat opakovane).

=cut

sub setTo {
    my ($self, $to) = @_;
    push(@{$self->{'to'}}, $to) if (defined($to));
}

=head2 B<[Public] setReplyTo($address)>

    Nastavi hlavicku Reply-To (prvni nastavena).

=cut

sub setReplyTo {
    my ($self, $replyto) = @_;
    push(@{$self->{'replyto'}}, $replyto) if (defined($replyto));
}

=head2 B<[Public] setCc($address)>

    Prida prijemce kopie (lze volat opakovane).

=cut

sub setCc {
    my ($self, $cc) = @_;
    push(@{$self->{'cc'}}, $cc) if (defined($cc));
}

=head2 B<[Public] setBcc($address)>

    Prida prijemce skryte kopie (lze volat opakovane).

=cut

sub setBcc {
    my ($self, $bcc) = @_;
    push(@{$self->{'bcc'}}, $bcc) if (defined($bcc));
}

=head2 B<[Public] setBody($body)>

    Prida telo zpravy vcetne vlastnich MIME hlavicek (napr. "Content-Type: text/plain; charset=UTF-8\n\nText").
    Vice tel = multipart/alternative (prvni je alternativni, posledni preferovane).
    Text se posila tak, jak je - hlavicky tela nesmi obsahovat hodnoty od uzivatele.

=cut

sub setBody {
    my ($self, $body) = @_;
    push(@{$self->{'body'}}, $body) if (defined($body));
}

=head2 B<[Public] setBodyPlainUTF8($text)>

    Prida textove telo v UTF-8 (quoted-printable) s hlavickami. Prijima bajty v UTF-8 i znakovy retezec.

=cut

sub setBodyPlainUTF8 {
    my ($self, $body) = @_;
    if (defined($body)) {
        $body = "Content-Type: text/plain; charset=UTF-8\n" . "Content-Transfer-Encoding: quoted-printable\n\n" . MIME::QuotedPrint::encode($self->_utf8Bytes($body));
        push(@{$self->{'body'}}, $body);
    }
}

=head2 B<[Public] setBodyHtmlUTF8($html)>

    Prida HTML telo v UTF-8 (quoted-printable) s hlavickami. Prijima bajty v UTF-8 i znakovy retezec.

=cut

sub setBodyHtmlUTF8 {
    my ($self, $body) = @_;
    if (defined($body)) {
        $body = "Content-Type: text/html; charset=UTF-8\n" . "Content-Transfer-Encoding: quoted-printable\n\n" . MIME::QuotedPrint::encode($self->_utf8Bytes($body));
        push(@{$self->{'body'}}, $body);
    }
}

=head2 B<[Public] setAttachment($path)>

    Prida prilohu (cesta k souboru; MIME typ se odhadne z pripony). Lze volat opakovane.
    Nazev prilohy v e-mailu je nazev souboru; soubor se otevira jen pro cteni (zadne znaky nazvu
    nemaji zvlastni vyznam).

=cut

sub setAttachment {
    my ($self, $attachment) = @_;
    push(@{$self->{'attachments'}}, $attachment) if (defined($attachment));
}

=head2 B<[Public] splitAddressList($list)>

    Rozdeli seznam adres oddelenych carkou na jednotlive adresy (pole). Carka uvnitr uvozovek
    ("Novak, Jan" <jan@example.cz>) seznam nedeli; adresy jsou bez okolnich mezer, prazdne se vynechaji.
    Lze volat i jako metodu tridy: Libs::Send->splitAddressList($list).

=cut

sub splitAddressList {
    my ($self, $list) = @_;

    my @out;
    return @out unless (defined($list));

    my $item = '';
    while ($list =~ /\G(?:("(?:[^"\\]|\\.)*"?)|([^",]+)|(,))/gs) {
        if (defined($3)) {
            push(@out, $item);
            $item = '';
        } else {
            $item .= (defined($1) ? $1 : $2);
        }
    }
    push(@out, $item);

    foreach (@out) { s/\A[ \t]+//; s/[ \t]+\z//; }

    return grep { length($_) } @out;
}

=head2 B<[Public] send()>

    Odesle zpravu. Overi adresy, povinne From/To a existenci priloh (jeste pred spojenim), pripoji se
    k SMTP (volitelne STARTTLS, AUTH), posle hlavicky, tela (multipart/alternative) a prilohy
    (multipart/mixed, base64). V obalce (MAIL FROM, RCPT TO) jsou prave ty adresy, ktere prosly overenim.
    Vraci undef pri uspechu, jinak text chyby (nikdy die). Po chybe rikaji errorStep, errorCode
    a isPermanentError, ve kterem kroku SMTP a s jakou odpovedi serveru odeslani skoncilo.

=cut

sub send {
    my $self = shift;

    $self->{'error_step'} = undef;
    $self->{'error_code'} = undef;
    $self->{'error_text'} = undef;

    my $result = eval {
        local $SIG{__DIE__} = 'DEFAULT';
        $self->_send();
    };

    if ($@) {
        my $error = $@;
        $error =~ s/\s+\z//;
        return "Send failed: $error";
    }

    return $result;
}

=head2 B<[Private] _send()>

    Vlastni odeslani zpravy (viz send). Vraci undef nebo text chyby; vyjimku zachyti send().

=cut

sub _send {
    my $self = shift;

    my $invalid_email = $self->_findInvalidEmail();
    return "Invalid email address " . $invalid_email if (defined($invalid_email));
    return "SMTP From address is required to send a message!" unless (defined($self->{'from'}[0]));
    return "SMTP To address is required to send a message!"   unless (defined($self->{'to'}[0]));

    # prilohy overime driv, nez se zacne mluvit se serverem
    foreach my $file (@{$self->{'attachments'}}) {
        return "Attachment '$file' does not exist!" unless (-f $file);
    }

    # Prihlaseni bez sifrovani posila jmeno a heslo siti v citelne podobe.
    if ($self->{'authid'} and !$self->{'ssl'} and !$self->{'starttls'} and $self->{'host'} !~ /\A(?:localhost|127(?:\.\d+){3}|\[?::1\]?)\z/i) {
        return "SMTP AUTH without TLS refused for host $self->{'host'} (set ssl => 1 or starttls => 1)" if ($self->{'auth_require_tls'});
        warn "Libs::Send: SMTP AUTH bez TLS (host $self->{'host'}) - jmeno a heslo jdou siti nesifrovane; nastav ssl nebo starttls\n" unless ($AUTH_WARNED{$self->{'host'}}++);
    }

    my %ssl;
    $ssl{'SSL_ca_file'}     = $self->{'ssl_ca_file'} if (defined($self->{'ssl_ca_file'}) and length($self->{'ssl_ca_file'}));
    $ssl{'SSL_verify_mode'} = 0 unless ($self->{'ssl_verify'});

    my $smtp = Net::SMTP->new(
        $self->{'host'},
        SSL     => $self->{'ssl'},
        Port    => $self->{'port'},
        Hello   => $self->{'hello'},
        Timeout => $self->{'timeout'},
        Debug   => $self->{'debug'},
        %ssl,
    ) or return "Could not connect to SMTP host: $self->{'host'}, port: $self->{'port'}";

    # STARTTLS (vyzaduje IO::Socket::SSL), zapina se volbou starttls => 1; pri ssl => 1 uz spojeni sifrovane je
    if ($self->{'starttls'} and !$self->{'ssl'}) {
        $smtp->starttls(%ssl) or return $self->_fail($smtp, "STARTTLS");
    }

    # Authenticate
    if ($self->{'authid'}) {
        $smtp->auth($self->{'authid'}, $self->{'authpw'}) or return $self->_fail($smtp, "AUTH");
    }

    # Create arbitrary boundary text used to seperate
    # different parts of the message
    my $boundry1 = ((@{$self->{'body'}} > 1 or @{$self->{'attachments'}} >= 1) ? $self->_boundry() : undef);
    my $boundry2 = ((@{$self->{'body'}} > 1) ? $self->_boundry() : undef);

    # OBALKA: jen overene adresy (bez jmena)
    $smtp->mail($self->_addrSpec($self->{'from'}[0])) or return $self->_fail($smtp, "MAIL FROM");

    foreach my $recp (@{$self->{'to'}}) {
        $smtp->to($self->_addrSpec($recp)) or return $self->_fail($smtp, "RCPT TO");
    }

    foreach my $recp (@{$self->{'cc'}}) {
        $smtp->cc($self->_addrSpec($recp)) or return $self->_fail($smtp, "RCPT TO (cc)");
    }

    foreach my $recp (@{$self->{'bcc'}}) {
        $smtp->bcc($self->_addrSpec($recp)) or return $self->_fail($smtp, "RCPT TO (bcc)");
    }

    # HLAVICKY
    $smtp->data() or return $self->_fail($smtp, "DATA");
    $smtp->datasend($self->_buildHeader()) or return $self->_fail($smtp, "DATA");

    # SEND BOUNDARY FIRST HEADER
    if ($boundry1) {
        $smtp->datasend("Content-Type: multipart/mixed; boundary=\"$boundry1\"\n\n--$boundry1\n") or return $self->_fail($smtp, "DATA");
    }

    # Send Multi BODY
    if ($boundry2) {
        $smtp->datasend("Content-Type: multipart/alternative; boundary=\"$boundry2\"\n") or return $self->_fail($smtp, "DATA");
        foreach my $body (@{$self->{'body'}}) {
            $smtp->datasend("\n--$boundry2\n" . $body . "\n\n") or return $self->_fail($smtp, "DATA");
        }
        $smtp->datasend("\n--$boundry2--\n") or return $self->_fail($smtp, "DATA");
    } else {
        foreach my $body (@{$self->{'body'}}) {
            $smtp->datasend($body . "\n\n") or return $self->_fail($smtp, "DATA");
        }
    }

    # Send attachments
    foreach my $file (@{$self->{'attachments'}}) {

        $smtp->datasend("--$boundry1\n" . $self->_attachmentHeader($file)) or return $self->_fail($smtp, "DATA");

        # triargumentovy open: nazev souboru je jen nazev (zadna roura ani rezim v nazvu)
        open(my $fh, '<', $file) or return "Attachment '$file': $!";
        binmode($fh);
        while (1) {
            my $bufer;
            my $count = read($fh, $bufer, 57 * 1024);    # nasobek 57 bajtu = cele radky base64
            return "Attachment '$file': $!" unless (defined($count));
            last unless ($count);
            $smtp->datasend(encode_base64($bufer)) or return $self->_fail($smtp, "DATA");
        }
        close($fh);
        $smtp->datasend("\n\n") or return $self->_fail($smtp, "DATA");
    }

    # Quit
    if ($boundry1) {
        $smtp->datasend("\n--$boundry1--\n") or return $self->_fail($smtp, "DATA");    # send boundary end message
    }
    $smtp->datasend("\n\n") or return $self->_fail($smtp, "DATA");
    $smtp->dataend()        or return $self->_fail($smtp, "DATA");

    # zpravu server prijal; selhani QUIT uz na vysledku nic nemeni
    $smtp->quit();

    return undef;
}

=head2 B<[Public] errorStep()>

    Krok SMTP, ve kterem posledni send() selhal: STARTTLS, AUTH, MAIL FROM, RCPT TO, RCPT TO (cc),
    RCPT TO (bcc) nebo DATA. undef po uspechu a po chybe pred rozhovorem se serverem (neplatna
    adresa, chybejici priloha, nepodarene spojeni).

=cut

sub errorStep {
    my $self = shift;
    return $self->{'error_step'};
}

=head2 B<[Public] errorCode()>

    Trimistny kod odpovedi serveru v kroku, ve kterem posledni send() selhal (napr. 550), jinak
    undef. Kod 421 dava Net::SMTP i tehdy, kdyz server spojeni ukoncil nebo neodpovedel vcas.

=cut

sub errorCode {
    my $self = shift;
    return $self->{'error_code'};
}

=head2 B<[Public] isPermanentError()>

    Vraci 1, kdyz server posledni zpravu odmitl natrvalo - dalsi pokus se stejnou zpravou
    u tehoz serveru dopadne stejne: odpoved 500-559 v kroku MAIL FROM, RCPT TO nebo DATA
    (neznamy adresat, zprava je prilis velka, odmitnuty obsah). Jinak 0. Za trvale odmitnuti se
    nepocita chyba, kterou opravi nastaveni serveru nebo webu, ne zprava: kody 530-539 (server
    vyzaduje prihlaseni nebo sifrovani) a rozsireny stavovy kod 5.7.x (politika serveru: zakazane
    preposilani, blokovana adresa klienta, SPF).

=cut

sub isPermanentError {
    my $self = shift;

    my ($step, $code, $text) = ($self->{'error_step'}, $self->{'error_code'}, $self->{'error_text'});
    return 0 unless (defined($step) and defined($code));
    return 0 unless ($step =~ /\A(?:MAIL FROM|RCPT TO|DATA)/);
    return 0 unless ($code =~ /\A5[0-5][0-9]\z/);
    return 0 if ($code =~ /\A53/);
    return 0 if (defined($text) and $text =~ /\A5\.7\.[0-9]{1,3}(?:\s|\z)/);
    return 1;
}

=head2 B<[Private] _fail($smtp,$step)>

    Zapamatuje si krok $step a odpoved serveru (errorStep, errorCode, isPermanentError) a vraci
    text chyby s kodem a textem odpovedi (vzdy neprazdny retezec).

=cut

sub _fail {
    my ($self, $smtp, $step) = @_;
    my $message = $smtp->message();
    $message = '' unless (defined($message));
    $message =~ s/\s+\z//;
    my $code = $smtp->code();
    $code = undef unless (defined($code) and $code =~ /\A[1-5][0-9]{2}\z/);

    $self->{'error_step'} = $step;
    $self->{'error_code'} = $code;
    $self->{'error_text'} = $message;

    my $reply = join(' ', grep { length($_) } ((defined($code) ? $code : ''), $message));
    return "SMTP $step failed" . (length($reply) ? ": $reply" : "");
}

=head2 B<[Private] _buildHeader()>

    Sestavi hlavicky zpravy (Date, Message-ID, From, To, Cc, Reply-To, Return-Path, Errors-To,
    Subject, MIME-Version) jako text s radky ukoncenymi LF. Jmena u adres koduje dle RFC 2047,
    do hlavicek se dostanou jen overene adresy. Hlavicky tela (Content-Type...) nasleduji az za nimi.

=cut

sub _buildHeader {
    my $self = shift;

    my @header;

    push(@header, "Date: " . $self->_dateAndTime());
    push(@header, "Message-ID: " . $self->_messageID($self->{'from'}[0]));
    push(@header, "From: " . $self->_headerAddress($self->{'from'}[0]));
    push(@header, "To: " . join(",\n ", map { $self->_headerAddress($_) } @{$self->{'to'}}));
    push(@header, "Cc: " . join(",\n ", map { $self->_headerAddress($_) } @{$self->{'cc'}})) if (defined($self->{'cc'}[0]));
    push(@header, "Reply-To: " . $self->_headerAddress($self->{'replyto'}[0]))               if (defined($self->{'replyto'}[0]));
    push(@header, "Return-Path: <" . $self->_addrSpec($self->{'rpath'}[0]) . ">")            if (defined($self->{'rpath'}[0]));
    push(@header, "Errors-To: " . $self->_addrSpec($self->{'errto'}[0]))                     if (defined($self->{'errto'}[0]));
    push(@header, "Subject: " . (defined($self->{'subject'}) ? $self->{'subject'} : ""));

    # MIME-Version patri i ke zprave s jedinym telem (RFC 2045); vlastni telo ji muze prinest samo
    my ($bodyhead) = ((@{$self->{'body'}} == 1 and !@{$self->{'attachments'}}) ? split(/\r?\n\r?\n/, $self->{'body'}[0], 2) : ());
    push(@header, "MIME-Version: 1.0") unless (defined($bodyhead) and $bodyhead =~ /^MIME-Version:/mi);

    return join("\n", @header) . "\n";
}

=head2 B<[Private] _attachmentHeader($file)>

    Vraci hlavicky casti zpravy s prilohou $file (Content-Type, Content-Transfer-Encoding,
    Content-Disposition) vcetne oddelovaciho prazdneho radku. Nazev souboru je v hlavickach bez
    ridicich znaku, uvozovek a zpetnych lomitek; nazev s ne-ASCII znaky se uvadi dle RFC 2231
    (name*/filename*) a navic v ASCII podobe.

=cut

sub _attachmentHeader {
    my ($self, $file) = @_;

    # Get the file name without its directory
    my ($volume, $dir, $fileName) = File::Spec->splitpath($file);

    # Try and guess the MIME type from the file extension so
    # that the email client doesn't have to
    my $contentType = guess_media_type($file);
    $contentType = "application/octet-stream" unless (defined($contentType) and $contentType =~ m{\A[A-Za-z0-9.+_-]+/[A-Za-z0-9.+_-]+\z});

    my $name = $self->_utf8Bytes($fileName);
    $name =~ s/[\x00-\x1f\x7f]/_/g;
    (my $ascii = $name) =~ s/[^\x20-\x7e]|["\\]/_/g;

    my ($extname, $extfile) = ("", "");
    if ($name =~ /[^\x20-\x7e]/) {
        (my $pct = $name) =~ s/([^A-Za-z0-9.\-_~])/sprintf('%%%02X', ord($1))/ge;
        $extname = ";\n name*=UTF-8''$pct";
        $extfile = ";\n filename*=UTF-8''$pct";
    }

    return "Content-Type: $contentType; charset=UTF-8; name=\"$ascii\"$extname\n" . "Content-Transfer-Encoding: base64\n" . "Content-Disposition: attachment; filename=\"$ascii\"$extfile\n\n";
}

=head2 B<[Private] _random($bytes)>

    Vraci $bytes nahodnych bajtu z /dev/urandom jako hexadecimalni retezec. Pri chybe die
    (nikdy nepouzije rand()); vyjimku zachyti send().

=cut

sub _random {
    my ($self, $bytes) = @_;

    open(my $fh, '<', '/dev/urandom') or die "Libs::Send: /dev/urandom: $!\n";
    binmode($fh);
    my $data = '';
    while (length($data) < $bytes) {
        my $count = sysread($fh, $data, $bytes - length($data), length($data));
        die "Libs::Send: /dev/urandom: " . (defined($count) ? "unexpected end of file" : $!) . "\n" unless ($count);
    }
    close($fh);

    return unpack('H*', $data);
}

=head2 B<[Private] _boundry()>

    Vygeneruje nahodny MIME boundary retezec (29 znaku 0-9a-f z /dev/urandom).

=cut

sub _boundry {
    my $self = shift;
    return substr($self->_random(15), 0, 29);
}

=head2 B<[Private] _dateAndTime()>

    Vraci aktualni cas ve formatu hlavicky Date (RFC 2822) vcetne posunu zony.

=cut

sub _dateAndTime {
    my $self  = shift;
    my $local = time;
    my $gm    = timelocal(gmtime $local);
    my $sign  = qw( + + - ) [$local <=> $gm];
    my $gmt   = sprintf "%s%02d%02d", $sign, (gmtime abs($local - $gm))[2, 1];
    my $date  = localtime();
    $date =~ s/^(\w+)\s+(\w+)\s+(\d+)\s+(\d+:\d+:\d+)\s+(\d+)$/$1, $3 $2 $5 $4/;
    return "$date $gmt";
}

=head2 B<[Private] _messageID($from)>

    Vygeneruje unikatni Message-ID ve tvaru <YYYYMMDD_HHMMSS_nahodne.adresa>, kde nahodne je
    24 hexadecimalnich znaku z /dev/urandom.

=cut

sub _messageID {
    my ($self, $from) = @_;

    my $addr = $self->_addrSpec($from);
    unless (defined($addr)) {
        $addr = (defined($from) ? $from : "");
        $addr =~ s/.*<//s;
        $addr =~ s/>.*//s;
        $addr =~ s/[^A-Za-z0-9._+\@-]//g;
        $addr = "localhost" unless (length($addr));
    }

    my ($sec, $min, $hour, $mday, $mon, $year) = gmtime(time);
    $mon++;
    $year += 1900;
    return sprintf "<%04d%02d%02d_%02d%02d%02d_%s.%s>", $year, $mon, $mday, $hour, $min, $sec, $self->_random(12), $addr;
}

=head2 B<[Private] _utf8Bytes($str)>

    Vraci retezec jako bajty v UTF-8. Bajtovy retezec vraci beze zmeny; znakovy retezec Perlu
    (priznak UTF-8) zakoduje - krome pripadu, kdy jde o bajty platneho UTF-8, ktere priznak jen
    ziskaly (napr. spojenim se znakovym retezcem).

=cut

sub _utf8Bytes {
    my ($self, $str) = @_;

    return $str unless (defined($str) and utf8::is_utf8($str));

    my $bytes = $str;
    if (utf8::downgrade($bytes, 1)) {
        my $probe = $bytes;
        return $bytes if ($bytes !~ /[\x80-\xff]/ or utf8::decode($probe));
    }

    utf8::encode($str);
    return $str;
}

=head2 B<[Private] _headerText($text)>

    Vraci text bezpecny pro jeden radek hlavicky: bajty v UTF-8, CR/LF (i s navazujicim odsazenim)
    nahrazene mezerou, ostatni ridici znaky odstranene.

=cut

sub _headerText {
    my ($self, $text) = @_;
    return $text unless (defined($text));
    $text = $self->_utf8Bytes($text);
    $text =~ s/[\r\n]+[ \t]*/ /g;
    $text =~ s/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]//g;
    return $text;
}

=head2 B<[Private] _encodeWords($str,$encoding)>

    Zakoduje bajtovy retezec do zakodovanych slov dle RFC 2047 (Q-encoding) a vrati je jako pole.
    Kazde slovo ma nejvys 64 znaku, znaky UTF-8 se mezi slova nedeli, mezera se zapisuje jako "_"
    a vsechny ostatni znaky krome pismen, cislic a ! * + - / jako =XX (tedy i "?", "_" a "=").

=cut

sub _encodeWords {
    my ($self, $str, $enc) = @_;

    $enc = 'UTF-8' unless ($enc);

    my $max  = 64 - length("=?$enc?Q??=");
    my $word = '';
    my @words;

    while ($str =~ /([\xC0-\xFF][\x80-\xBF]*|.)/gs) {
        my $token = join('', map { (/[A-Za-z0-9!*+\-\/]/ ? $_ : ($_ eq ' ' ? '_' : sprintf('=%02X', ord($_)))) } split(//, $1));
        if (length($word) and (length($word) + length($token)) > $max) {
            push(@words, $word);
            $word = '';
        }
        $word .= $token;
    }
    push(@words, $word) if (length($word));

    return map { "=?$enc?Q?$_?=" } @words;
}

=head2 B<[Private] _encodeSubject($str,$encoding)>

    Zakoduje predmet dle RFC 2047 (Q-encoding, slova nejvys 75 znaku oddelena zalomenim radku),
    ASCII retezec vraci beze zmeny.

=cut

sub _encodeSubject {
    my ($self, $str, $enc) = @_;
    return $str unless (defined($str) and $str =~ /[[:^ascii:]]/);
    return join("\r\n ", $self->_encodeWords($self->_utf8Bytes($str), $enc));
}

=head2 B<[Private] _findInvalidEmail()>

    Projde vsechny nastavene adresy (from, to, replyto, cc, bcc, errto, rpath) a vrati prvni
    neplatnou, nebo undef.

=cut

sub _findInvalidEmail {
    my $self = shift;

    # Validate email
    foreach my $src (qw(from to replyto cc bcc errto rpath)) {
        foreach my $email (@{$self->{$src}}) { return $email unless ($self->_validEmail($email)); }
    }

    return undef;
}

=head2 B<[Private] _validEmail($email)>

    Vraci 1 pokud je adresa platna (povolen i tvar "Jmeno <adresa>"), jinak undef.
    Podrobnosti viz _addrSpec.

=cut

sub _validEmail {
    my ($self, $email) = @_;
    return (defined($self->_addrSpec($email)) ? 1 : undef);
}

=head2 B<[Private] _addrSpec($email)>

    Vraci samotnou adresu (bez jmena a zavorek) z hodnoty "adresa" nebo "Jmeno <adresa>", nebo undef,
    pokud hodnota neni jedna platna adresa: obsahuje ridici znak (CR, LF...), vice nez jednu dvojici
    zavorek <>, text za zavorkou, zavinac nebo neuzavrene uvozovky ve jmenu, nebo adresu neplatneho tvaru.
    Vracena adresa je ta, ktera se pouzije v obalce i v hlavicce.

=cut

sub _addrSpec {
    my ($self, $email) = @_;

    return undef unless (defined($email));
    return undef if ($email =~ /[\x00-\x1f\x7f]/);

    my $addr = $email;

    if ($email =~ /[<>]/) {
        return undef unless ($email =~ /\A([^<>]*)<([^<>]*)>[ \t]*\z/);
        my $phrase = $1;
        $addr = $2;

        # ve jmenu mimo uvozovky nesmi byt zavinac (jinak je to seznam adres) ani nesparovana uvozovka
        $phrase =~ s/"(?:[^"\\]|\\.)*"//g;
        return undef if ($phrase =~ /[\@"]/);
    }

    $addr =~ s/\A[ \t]+//;
    $addr =~ s/[ \t]+\z//;

    return undef if (!Mail::RFC822::Address::valid($addr));
    return undef if ($addr !~ /\A[_a-zA-Z0-9\.\-\+]+@[a-zA-Z0-9\.\-]+\.[a-zA-Z]{2,}\z/);
    return $addr;
}

=head2 B<[Private] _headerAddress($email)>

    Vraci overenou adresu ve tvaru pro hlavicku: "adresa" nebo "Jmeno <adresa>". Jmeno s ne-ASCII
    znaky se koduje dle RFC 2047, jmeno se zvlastnimi znaky (carka, strednik, dvojtecka, zavinac,
    zavorky) se uzavre do uvozovek.

=cut

sub _headerAddress {
    my ($self, $email) = @_;

    my $addr = $self->_addrSpec($email);
    return "" unless (defined($addr));
    return $addr unless ($email =~ /\A([^<>]*)</);

    my $phrase = $self->_utf8Bytes($1);
    $phrase =~ s/\A[ \t]+//;
    $phrase =~ s/[ \t]+\z//;

    return "<$addr>" unless (length($phrase));

    if ($phrase =~ /[[:^ascii:]]/) {
        if ($phrase =~ /\A"((?:[^"\\]|\\.)*)"\z/s) {
            $phrase = $1;
            $phrase =~ s/\\(.)/$1/gs;
        }
        $phrase = join("\n ", $self->_encodeWords($phrase, 'UTF-8'));
    } elsif ($phrase !~ /\A"(?:[^"\\]|\\.)*"\z/s and $phrase =~ /[,;:\@()\[\]\\]/) {
        $phrase =~ s/(["\\])/\\$1/g;
        $phrase = "\"$phrase\"";
    }

    return "$phrase <$addr>";
}

1;
