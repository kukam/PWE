#!/usr/bin/env perl
# Regresni testy bezpecnostnich oprav infrastruktury: Libs::Pics (shell), Libs::Send (prilohy, hlavicky,
# RFC 2047, nahodna cisla, TLS), Libs::Log (jednoradkovy zapis, id requestu, maskovani, report),
# Services::Email a Entities::MailQueue (prilohy mimo verejny adresar, seznam adres, soubeh).
use strict;
use warnings;

# Pocitadla volani rand() a caller() - prepis musi existovat driv, nez se zkompiluji testovane moduly.
our ($RAND_CALLS, $CALLER_CALLS);

BEGIN {
    $RAND_CALLS   = 0;
    $CALLER_CALLS = 0;
    no warnings 'once';
    *CORE::GLOBAL::rand = sub (;$) { $main::RAND_CALLS++; return CORE::rand(defined($_[0]) ? $_[0] : 1); };
    *CORE::GLOBAL::caller = sub (;$) {
        $main::CALLER_CALLS++;
        my $i = (@_ ? ($_[0] || 0) : 0) + 1;
        return CORE::caller($i) if (@_ or !wantarray);
        return (CORE::caller($i))[0 .. 2];
    };
}

no warnings 'once';

use Test::More;
use FindBin;
use lib "$FindBin::Bin/lib";
use PWE::TestEnv;
use File::Temp qw(tempdir);
use File::Path ();
use MIME::Base64;
use Time::HiRes;

# --- pomocne funkce -------------------------------------------------------------------------------------------------

# Spusti blok jako subtest; vyjimka uvnitr = selhani bloku (ne konec celeho souboru).
sub section {
    my ($name, $code) = @_;
    subtest $name => sub {
        my $ok = eval { $code->(); 1 };
        fail("$name: vyjimka: $@") unless ($ok);
        done_testing();
    };
}

sub write_file {
    my ($path, $data) = @_;
    open(my $fh, '>', $path) or die "$path: $!";
    binmode($fh);
    print $fh $data;
    close($fh);
    return $path;
}

sub read_file {
    my $path = shift;
    open(my $fh, '<', $path) or return '';
    binmode($fh);
    local $/;
    my $t = <$fh>;
    close($fh);
    return (defined($t) ? $t : '');
}

# Nahrada Net::SMTP: zaznamenava volani a data, nic nikam neposila.
package MockSMTP;
our (@NEW, %FAIL, $LAST, $AUTOLOAD);
sub reset { @NEW = (); %FAIL = (); $LAST = undef; }

sub new {
    my ($class, @args) = @_;
    push(@NEW, [@args]);
    return undef if ($FAIL{'new'});
    $LAST = bless {calls => [], data => ''}, $class;
    return $LAST;
}
sub datasend { $_[0]->{'data'} .= $_[1]; return 1; }
sub message  { return (exists($FAIL{'message'}) ? $FAIL{'message'} : 'mock odmitl'); }
sub DESTROY  { }

sub AUTOLOAD {
    my $self = shift;
    (my $name = $AUTOLOAD) =~ s/.*://;
    push(@{$self->{'calls'}}, [$name, @_]);
    die "mock $name die\n" if ($FAIL{"die_$name"});
    return ($FAIL{$name} ? 0 : 1);
}

sub called {
    my ($self, $name) = @_;
    return grep { $_->[0] eq $name } @{$self->{'calls'}};
}

# hlavicky zpravy (po prvni prazdny radek), CRLF sjednocene na LF
sub head {
    my $self = shift;
    (my $d = $self->{'data'}) =~ s/\r\n/\n/g;
    my ($head) = split(/\n\n/, $d, 2);
    return $head;
}

package main;

sub with_mock_smtp {
    my $code = shift;
    require Net::SMTP;
    no warnings 'redefine';
    local *Net::SMTP::new = sub { shift; return MockSMTP->new(@_); };
    MockSMTP::reset();
    return $code->();
}

# base64 bloky priloh z dat zachycenych mockem -> seznam dekodovanych obsahu
sub attachments_of {
    my $data = shift;
    my @out;
    while ($data =~ /Content-Disposition: attachment;[^\n]*\n(?:[ \t][^\n]*\n)*\n(.*?)\n\n/gs) {
        push(@out, decode_base64($1));
    }
    return @out;
}

my $E   = PWE::TestEnv->core(loglevel => 4, logout => 'ramdisk/sec.log');
my $APP = PWE::TestEnv::app();
my ($CONF, $LOG, $V) = @{$E}{qw(CONF LOG VALIDATE)};
my $logfile = "${APP}ramdisk/sec.log";
sub slurp_log { return read_file($logfile); }
sub reset_log { unlink($logfile); }

# Libs::Log drzi konfiguraci v promenne modulu (jeden logger na proces): po sekci, ktera postavi
# dalsi jadro (PWE::TestEnv->core), ji vratime na konfiguraci hlavniho loggeru $LOG.
sub restore_log_conf { Libs::Log->new($CONF); return; }

my $TMP = tempdir('pwe-t27-XXXXXX', TMPDIR => 1, CLEANUP => 1);

# ====================================================================================================================
# Libs::Pics
# ====================================================================================================================
require Libs::Pics;

my $JPEG = "\xFF\xD8\xFF\xE0\x00\x10JFIF\x00" . ("\x00" x 32);

# falesny identify/convert: zapise argumenty (jeden na radek) a vypise odpoved
sub fake_bin {
    my ($name, $body) = @_;
    my $path = "$TMP/$name";
    write_file($path, "#!/bin/sh\nfor a in \"\$@\"; do printf 'ARG:%s\\n' \"\$a\"; done >> '$TMP/$name.args'\n$body\n");
    chmod(0755, $path);
    return $path;
}
sub fake_args { my $name = shift; my @a = map { s/^ARG://; $_ } split(/\n/, read_file("$TMP/$name.args")); unlink("$TMP/$name.args"); return @a; }

SKIP: {
    skip 'chybi /bin/sh', 1 unless (-x '/bin/sh');

    my $ident = fake_bin('identify', "echo 'JPEG 640 480'");
    my $conv  = fake_bin('convert',  "exit 0");

    section 'Pics: nazev souboru nejde pres shell (infra-1)' => sub {
        my $P = Libs::Pics->new;
        $P->{'identify'} = $ident;
        $P->{'convert'}  = $conv;
        my $dir = "$TMP/pics";
        mkdir($dir);

        # pracovni adresar = docasny adresar: kdyby se prikaz z nazvu spustil, soubor PWNEDn vznikne tam
        require Cwd;
        my $cwd = Cwd::getcwd();
        chdir($dir) or die $!;
        my @names = ("a\$(touch PWNED1).jpg", "a;touch PWNED2;.jpg", "a`touch PWNED3`.jpg", "in put.jpg");
        foreach my $fsname (@names) {
            my $file = write_file("$dir/$fsname", $JPEG);
            my $i    = $P->getInfo($file);
            my @args = fake_args('identify');
            is($i->{'bad'}, 0, "getInfo '$fsname': bad 0") or diag($i->{'errormsg'});
            is($i->{'width'},  640, 'sirka');
            is($i->{'height'}, 480, 'vyska');
            is($i->{'type'}, 'jpeg', 'typ');
            is($args[-1], "jpeg:$file\[0]", 'cesta je jediny argument (s predponou typu a prvnim snimkem)');
        }
        ok(!(grep { -e "$dir/PWNED$_" } 1 .. 3), 'regrese: zadny prikaz z nazvu souboru se nespustil');

        my $in = "$dir/in put.jpg";
        my @msg = $P->convert(f => $in, o => "$dir/o ut;touch PWNED5;.jpg", '-w' => '100');
        my @args = fake_args('convert');
        is(scalar(@msg), 0, 'convert bez chyby vraci prazdny seznam') or diag(@msg);
        ok((grep { $_ eq '-geometry' } @args) && (grep { $_ eq '100x' } @args), 'volba -w -> -geometry 100x jako samostatne argumenty');
        ok((grep { $_ eq "jpeg:$in" } @args), 'vstupni soubor s mezerou je jeden argument');
        is($args[-1], "$dir/o ut;touch PWNED5;.jpg", 'vystupni soubor je jeden argument');
        ok(!-e "$dir/PWNED5", 'regrese: vystupni nazev se nespustil');

        @msg = $P->convert(f => $in, o => "$dir/o.jpg", '-w' => "100;touch PWNED6");
        ok(scalar(@msg) > 0, 'neplatna hodnota volby -w = chyba');
        ok(!-e "$dir/PWNED6", 'regrese: hodnota volby se nespustila');
        is(scalar(fake_args('convert')), 0, 'pri neplatne volbe se convert vubec nespusti');
        chdir($cwd);
    };

    section 'Pics: volby, poradi, relativni cesta, limity' => sub {
        my $P = Libs::Pics->new;
        $P->{'identify'} = $ident;
        $P->{'convert'}  = $conv;
        my $dir = "$TMP/pics2";
        mkdir($dir);
        write_file("$dir/-x.jpg", $JPEG);
        require Cwd;
        my $cwd = Cwd::getcwd();
        chdir($dir) or die $!;
        my $i = $P->getInfo('-x.jpg');
        my @args = fake_args('identify');
        chdir($cwd);
        is($i->{'bad'}, 0, 'relativni nazev zacinajici pomlckou projde');
        is($args[-1], 'jpeg:./-x.jpg[0]', 'relativni cesta dostane ./ (neni to volba ani predpona koderu)');
        ok((grep { $_ eq '-limit' } @args), 'identify dostava -limit');

        my @orders;
        foreach (1 .. 8) {
            $P->convert(f => "$dir/-x.jpg", o => "$dir/o.jpg", '-q' => 80, '-g' => '640x480', '-r' => 90, '-strip' => '');
            my @a = fake_args('convert');
            push(@orders, join(' ', grep { /^-(?:rotate|geometry|quality|strip)$/ } @a));
        }
        is_deeply([grep { $_ ne '-rotate -geometry -quality -strip' } @orders], [], 'poradi voleb je pevne (rotate, geometry, quality, ostatni)');

        $P->convert(f => "$dir/-x.jpg", o => "$dir/o.jpg");
        @args = fake_args('convert');
        my $text = join(' ', @args);
        like($text, qr/-quality 100/, 'vychozi kvalita 100');
        like($text, qr/-limit time \d+/, 'convert dostava -limit time');

        my @msg = $P->convert(o => "$dir/o.jpg");
        ok(scalar(@msg) > 0, 'chybejici vstupni soubor = chyba (nespousti se)');
        @msg = $P->convert(f => "$dir/-x.jpg");
        ok(scalar(@msg) > 0, 'chybejici vystupni soubor = chyba');
        is(scalar(fake_args('convert')), 0, 'bez f/o se convert nespusti');
    };

    section 'Pics: typ podle obsahu, chyby prikazu (infra-11)' => sub {
        my $P = Libs::Pics->new;
        $P->{'identify'} = $ident;
        $P->{'convert'}  = $conv;
        my $dir = "$TMP/pics3";
        mkdir($dir);
        fake_args('identify');
        fake_args('convert');
        my $svg = write_file("$dir/photo.jpg", "<?xml version=\"1.0\"?>\n<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>\n");
        my $i = $P->getInfo($svg);
        is($i->{'bad'}, 1, 'SVG pojmenovane .jpg neni obrazek povoleneho typu');
        my @msg = $P->convert(f => $svg, o => "$dir/o.png");
        ok(scalar(@msg) > 0, 'convert nepovoleny typ odmitne');
        ok(!-e "$TMP/identify.args" && !-e "$TMP/convert.args", 'nad nepovolenym typem se ImageMagick nespusti');
        unlink("$TMP/identify.args", "$TMP/convert.args");

        $i = $P->getInfo("$dir/neexistuje.jpg");
        is($i->{'bad'}, 1, 'neexistujici soubor: bad 1');
        ok(length($i->{'errormsg'}), 'neexistujici soubor: errormsg');

        my $jpg  = write_file("$dir/a.jpg", $JPEG);
        my $fail = fake_bin('convert-fail', "echo 'convert: chyba na stderr' >&2\nexit 1");
        $P->{'convert'} = $fail;
        @msg = $P->convert(f => $jpg, o => "$dir/o.jpg");
        like(join('', @msg), qr/chyba na stderr/, 'regrese: chyba prikazu (stderr, navratovy kod) se vraci volajicimu');
        my $silent = fake_bin('convert-silent', "exit 3");
        $P->{'convert'} = $silent;
        @msg = $P->convert(f => $jpg, o => "$dir/o.jpg");
        ok(scalar(@msg) > 0, 'nenulovy navratovy kod bez vystupu = chyba');
        $P->{'identify'} = fake_bin('identify-fail', "echo 'identify: spatny soubor' >&2\nexit 1");
        $i = $P->getInfo($jpg);
        is($i->{'bad'}, 1, 'identify s chybou: bad 1');
        like($i->{'errormsg'}, qr/spatny soubor/, 'identify s chybou: errormsg obsahuje stderr');

        $P->{'identify'} = '/neexistuje/identify';
        $i = $P->getInfo($jpg);
        is($i->{'bad'}, 1, 'chybejici binarka: bad 1');
        like($i->{'errormsg'}, qr/\[!\] Can't exec/, 'chybejici binarka: hlaska Can\'t exec');
    };

  SKIP: {
        skip 'chybi ImageMagick', 1 unless (-x '/usr/bin/convert' and -x '/usr/bin/identify');
        section 'Pics: skutecny ImageMagick' => sub {
            my $P   = Libs::Pics->new;
            my $dir = "$TMP/pics4";
            mkdir($dir);
            my $png = "$dir/a b.png";
            is(system('/usr/bin/convert', '-size', '32x16', 'xc:red', "png:$png"), 0, 'vytvoren testovaci PNG');
            my $i = $P->getInfo($png);
            is($i->{'bad'}, 0, 'getInfo nad nazvem s mezerou') or diag($i->{'errormsg'});
            is_deeply([@{$i}{qw(type width height geometry major)}], ['png', 32, 16, '32x16', 'width'], 'typ a rozmery');
            ok($i->{'size'} > 0, 'velikost souboru');
            my $jpgname = "$dir/c.jpg";
            write_file($jpgname, read_file($png));
            is($P->getInfo($jpgname)->{'type'}, 'png', 'typ se urcuje podle obsahu, ne podle pripony');
            my @msg = $P->convert(f => $png, o => "$dir/o ut.png", '-w' => 16);
            is(scalar(@msg), 0, 'convert probehl') or diag(@msg);
            is($P->getInfo("$dir/o ut.png")->{'geometry'}, '16x8', 'vysledek ma pozadovanou sirku');
            my $bad = write_file("$dir/bad.png", "\x89PNG\x0D\x0A\x1A\x0A" . ('x' x 64));
            @msg = $P->convert(f => $bad, o => "$dir/bad-out.png");
            ok(scalar(@msg) > 0, 'regrese: poskozeny obrazek = convert vraci chybu (drive prazdny seznam)');
        };
    }
}

# ====================================================================================================================
# Libs::Send
# ====================================================================================================================
require Libs::Send;

sub new_send {
    my %conf = @_;
    my $S = Libs::Send->new({host => 'smtp.example.test', hello => 'me.example.test', %conf});
    $S->setFrom('from@example.cz');
    $S->setTo('to@example.cz');
    $S->setSubject('predmet');
    $S->setBodyPlainUTF8("Ahoj\n");
    return $S;
}

section 'Send: priloha se otevira triargumentovym open (infra-2)' => sub {
    my $dir = "$TMP/send";
    mkdir($dir);
    my $evil = write_file("$dir/x;echo INJECTED;echo |", 'REAL');
    with_mock_smtp(sub {
        my $S = new_send();
        $S->setAttachment($evil);
        is($S->send(), undef, 'send s prilohou vraci undef');
        is_deeply([attachments_of($MockSMTP::LAST->{'data'})], ['REAL'], 'regrese: obsah prilohy je obsah souboru, ne vystup prikazu');
    });
    my $space = write_file("$dir/konci mezerou ", 'SPACE');
    with_mock_smtp(sub {
        my $S = new_send();
        $S->setAttachment($space);
        is($S->send(), undef, 'priloha s nazvem koncicim mezerou se odesle');
        is_deeply([attachments_of($MockSMTP::LAST->{'data'})], ['SPACE'], 'a ma spravny obsah');
    });
    my $quote = write_file("$dir/a\"b\\c.txt", 'Q');
    with_mock_smtp(sub {
        my $S = new_send();
        $S->setAttachment($quote);
        is($S->send(), undef, 'priloha s uvozovkou v nazvu se odesle');
        my $d = $MockSMTP::LAST->{'data'};
        unlike($d, qr/name="a"b/,  'uvozovka z nazvu neukonci parametr name');
        like($d, qr/filename="a_b_c\.txt"/, 'uvozovka a zpetne lomitko jsou v hlavicce nahrazeny');
    });
    my $utf = write_file("$dir/faktura \xc4\x8d. 5.pdf", 'PDF');
    with_mock_smtp(sub {
        my $S = new_send();
        $S->setAttachment($utf);
        is($S->send(), undef, 'priloha s diakritikou v nazvu se odesle');
        my $d = $MockSMTP::LAST->{'data'};
        unlike($d, qr/(?:name|filename)="[^"]*[\x80-\xff]/, 'nazev prilohy v hlavicce neni 8bitovy');
        like($d, qr/filename\*=UTF-8''faktura%20%C4%8D\.%205\.pdf/, 'nazev v UTF-8 dle RFC 2231');
    });
    with_mock_smtp(sub {
        my $S = new_send();
        $S->setAttachment("$dir/neexistuje.txt");
        like($S->send(), qr/Attachment .* does not exist/, 'chybejici priloha = chyba');
        is(scalar(@MockSMTP::NEW), 0, 'regrese: chybejici priloha se zjisti pred spojenim se serverem');
    });
};

section 'Send: hlavicky bez CR/LF, adresy (infra-3)' => sub {
    my $S   = Libs::Send->new({});
    my $bad = "Hi\r\nBcc: v\@x.cz\r\n\r\nBody";
    $S->setSubject($bad);
    unlike($S->{'subject'}, qr/[\r\n]/, 'regrese: setSubject bez CR/LF');
    $S->setSubjectUTF8($bad);
    unlike($S->{'subject'}, qr/[\r\n]/, 'regrese: setSubjectUTF8 bez CR/LF');
    $S->setSubjectUTF8toASCI($bad);
    unlike($S->{'subject'}, qr/[\r\n]/, 'regrese: setSubjectUTF8toASCI bez CR/LF');
    $S->setSubjectUTF8("P\xc5\x99edm\xc4\x9bt\nBcc: v\@x.cz");
    unlike($S->{'subject'}, qr/\nBcc|=0A/, 'ne-ASCII predmet s LF: zadny novy radek s hlavickou');

    ok(!$S->_validEmail("a\@b.cz\n"),                                   'regrese: adresa s koncovym LF');
    ok(!$S->_validEmail("Evil\rBcc: v\@x.cz <a\@b.cz>"),               'regrese: CR ve jmenu');
    ok(!$S->_validEmail('x <attacker@evil.example> <legit@allowed.cz>'), 'regrese: dve adresy v zavorkach');
    ok(!$S->_validEmail('a@b.cz, <x@y.cz>'),                            'regrese: seznam adres v jedne hodnote');
    ok(!$S->_validEmail("<a\@b.cz>\nX: 1"),                             'regrese: text za adresou');
    ok(!$S->_validEmail(undef),                                         'undef neni adresa');
    ok($S->_validEmail('jan@example.cz'),                               'prosta adresa plati');
    ok($S->_validEmail('Jan Novak <jan@example.cz>'),                   'adresa se jmenem plati');
    ok($S->_validEmail('"Novak, Jan" <jan@example.cz>'),                'jmeno v uvozovkach s carkou plati');

    with_mock_smtp(sub {
        my $M = new_send();
        $M->setSubjectUTF8($bad);
        is($M->send(), undef, 'send s predmetem obsahujicim CR/LF');
        my $head = $MockSMTP::LAST->head();
        is(scalar(() = $head =~ /^Subject:/mg), 1, 'prave jedna hlavicka Subject');
        unlike($head, qr/^Bcc:/m, 'regrese: zadna vlozena hlavicka Bcc');
        like($head, qr/^MIME-Version: 1\.0$/m, 'zprava s jednim telem ma MIME-Version');
        like($head, qr/^Content-Type: text\/plain/m, 'hlavicky tela jsou soucasti hlavicek zpravy');
    });
    with_mock_smtp(sub {
        my $M = new_send();
        $M->setTo("a\@b.cz\n");
        like($M->send(), qr/Invalid email address/, 'adresa s LF: send vraci chybu');
        is(scalar(@MockSMTP::NEW), 0, 'a nic se neposila');
    });
    with_mock_smtp(sub {
        my $M = Libs::Send->new({host => 'h.example.test'});
        $M->setFrom("Du\xc5\xa1an Grmela <from\@example.cz>");
        $M->setTo('Novak, Jan <to@example.cz>');
        $M->setCc('cc@example.cz');
        $M->setReplyTo('Odpovedi <reply@example.cz>');
        $M->setReturnPath('rp@example.cz');
        $M->setSubject('x');
        $M->setBodyPlainUTF8('t');
        is($M->send(), undef, 'send se jmeny u adres');
        my $L = $MockSMTP::LAST;
        is_deeply([map { $_->[1] } $L->called('mail')], ['from@example.cz'], 'obalka MAIL FROM = overena adresa');
        is_deeply([map { $_->[1] } $L->called('to')],   ['to@example.cz'],   'obalka RCPT TO = overena adresa');
        my $head = $L->head();
        unlike($head, qr/[\x80-\xff]/, 'regrese: hlavicky neobsahuji 8bitove znaky');
        like($head, qr/^From: =\?UTF-8\?Q\?Du=C5=A1an_Grmela\?= <from\@example\.cz>$/m, 'jmeno odesilatele zakodovano dle RFC 2047');
        like($head, qr/^To: "Novak, Jan" <to\@example\.cz>$/m, 'jmeno s carkou je v hlavicce v uvozovkach');
        like($head, qr/^Return-Path: <rp\@example\.cz>$/m, 'Return-Path');
    });
};

section 'Send: predmet dle RFC 2047' => sub {
    require Encode;
    my $S = Libs::Send->new({});
    my $subject = "Zapomn\xc4\x9bli jste heslo? soubor my_file.txt = \xc5\xbdlu\xc5\xa5ou\xc4\x8dk\xc3\xbd k\xc5\xaf\xc5\x88 \xc3\xbap\xc4\x9bl \xc4\x8f\xc3\xa1belsk\xc3\xa9 \xc3\xb3dy a jeste dlouhy text na konec";
    $S->setSubjectUTF8($subject);
    my @words = split(/\r\n[ \t]/, $S->{'subject'});
    ok(scalar(@words) > 1, 'dlouhy predmet je rozdelen na vice slov');
    is_deeply([grep { length($_) > 75 } @words], [], 'regrese: zadne zakodovane slovo neni delsi nez 75 znaku');
    is_deeply([grep { $_ !~ /\A=\?UTF-8\?Q\?[A-Za-z0-9!*+\-\/=_]+\?=\z/ } @words], [], 'regrese: uvnitr slova jen povolene znaky (? a _ jsou zakodovane)');
    is(Encode::encode('UTF-8', Encode::decode('MIME-Header', $S->{'subject'})), $subject, 'predmet jde dekodovat zpet beze zmeny');

    # znakovy retezec Perlu (use utf8 ve strance) nesmi spadnout ani se spatne zakodovat
    my $chars = "Nov\x{e1} objedn\x{e1}vka \x{10d}. 5";
    my $ok    = eval { $S->setSubjectUTF8($chars); 1 };
    ok($ok, 'regrese: setSubjectUTF8 se znakovym retezcem nespadne') or diag($@);
    is(Encode::decode('MIME-Header', $S->{'subject'}), $chars, 'znakovy retezec je zakodovan jako UTF-8');
    $ok = eval { $S->setBodyPlainUTF8("T\x{11b}lo \x{10d}"); $S->setBodyHtmlUTF8("<b>\x{11b}</b>"); 1 };
    ok($ok, 'regrese: setBody*UTF8 se znakovym retezcem nespadne') or diag($@);
    like($S->{'body'}->[0], qr/T=C4=9Blo =C4=8D/, 'telo ze znakoveho retezce je v UTF-8');
    my $latin = "caf\x{e9}";
    utf8::upgrade($latin);
    $S->setSubjectUTF8($latin);
    is(Encode::decode('MIME-Header', $S->{'subject'}), "caf\x{e9}", 'znaky do 255 s priznakem UTF-8 se nezkomoli');
};

section 'Send: boundary a Message-ID bez rand()' => sub {
    my $S = Libs::Send->new({});
    my $before = $main::RAND_CALLS;
    my ($b1, $b2) = ($S->_boundry(), $S->_boundry());
    my ($m1, $m2) = ($S->_messageID('Jan <from@example.cz>'), $S->_messageID('Jan <from@example.cz>'));
    is($main::RAND_CALLS, $before, 'regrese: boundary ani Message-ID nepouzivaji rand()');
    like($b1, qr/^[a-z0-9]{29}$/, 'tvar boundary');
    isnt($b1, $b2, 'dve boundary se lisi');
    like($m1, qr/^<\d{8}_\d{6}_[0-9a-f]{24}\.from\@example\.cz>$/, 'tvar Message-ID');
    isnt($m1, $m2, 'dve Message-ID ve stejne sekunde se lisi');
};

section 'Send: AUTH a TLS (infra-10), konec spojeni' => sub {
    with_mock_smtp(sub {
        my $S = new_send(authid => 'u', authpw => 'p', auth_require_tls => 1);
        like($S->send(), qr/AUTH without TLS/, 'auth_require_tls: AUTH bez TLS se odmitne');
        is(scalar(@MockSMTP::NEW), 0, 'a se serverem se nespoji');
    });
    with_mock_smtp(sub {
        my $S = new_send(authid => 'u', authpw => 'p', auth_require_tls => 1, starttls => 1);
        is($S->send(), undef, 'auth_require_tls + starttls projde');
        is(join(',', map { $_->[0] } grep { $_->[0] =~ /^(?:starttls|auth)$/ } @{$MockSMTP::LAST->{'calls'}}), 'starttls,auth', 'nejdriv STARTTLS, pak AUTH');
    });
    with_mock_smtp(sub {
        my $S = new_send(authid => 'u', authpw => 'p', auth_require_tls => 1, host => '127.0.0.1');
        is($S->send(), undef, 'auth_require_tls: mistni server je povolen');
    });
    with_mock_smtp(sub {
        local $MockSMTP::FAIL{'die_starttls'} = 1;
        my $S = new_send(ssl => 1, starttls => 1);
        my $r = eval { $S->send() };
        is($@, '', 'regrese: ssl + starttls zaroven nespadne');
        is($r, undef, 'a zprava se odesle');
        is(scalar($MockSMTP::LAST->called('starttls')), 0, 'pri ssl se STARTTLS nevola');
    });
    with_mock_smtp(sub {
        my $S = new_send(ssl => 1, ssl_ca_file => '/x/ca.pem', ssl_verify => 0);
        $S->send();
        my %args = @{$MockSMTP::NEW[0]}[1 .. $#{$MockSMTP::NEW[0]}];
        is($args{'SSL_ca_file'}, '/x/ca.pem', 'ssl_ca_file -> SSL_ca_file');
        is($args{'SSL_verify_mode'}, 0, 'ssl_verify 0 -> SSL_verify_mode 0');
    });
    with_mock_smtp(sub {
        my $S = new_send(ssl => 1);
        $S->send();
        my %args = @{$MockSMTP::NEW[0]}[1 .. $#{$MockSMTP::NEW[0]}];
        ok(!exists($args{'SSL_verify_mode'}), 'vychozi stav: overeni certifikatu se nevypina');
    });
    with_mock_smtp(sub {
        local $MockSMTP::FAIL{'quit'} = 1;
        is(new_send()->send(), undef, 'regrese: selhani QUIT po prijeti zpravy neni chyba odeslani');
    });
    with_mock_smtp(sub {
        local $MockSMTP::FAIL{'mail'}    = 1;
        local $MockSMTP::FAIL{'message'} = '';
        ok(new_send()->send(), 'regrese: selhani s prazdnou hlaskou serveru neni vyhodnoceno jako uspech');
    });
    with_mock_smtp(sub {
        local $MockSMTP::FAIL{'die_data'} = 1;
        my $r = eval { new_send()->send() };
        is($@, '', 'send() nikdy neskonci vyjimkou');
        ok($r, 'vyjimka uvnitr odesilani se vraci jako text chyby');
    });
};

# Jednoduchy SMTP server pro jedno spojeni (potomek): prijme zpravu a cely prijaty text posle rourou rodici.
sub fake_smtp_server {
    require IO::Socket::INET;
    require POSIX;
    my $srv = IO::Socket::INET->new(Listen => 1, LocalAddr => '127.0.0.1', LocalPort => 0, Proto => 'tcp', ReuseAddr => 1) or return;
    my $port = $srv->sockport;
    pipe(my $rd, my $wr) or return;
    my $pid = fork();
    return unless (defined($pid));
    if ($pid == 0) {
        close($rd);
        alarm(20);
        my $c = $srv->accept or POSIX::_exit(1);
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
        print $wr $log;
        close($wr);
        POSIX::_exit(0);
    }
    close($wr);
    close($srv);
    return ($port, $pid, $rd);
}

SKIP: {
    my ($port, $pid, $rd) = fake_smtp_server();
    skip 'nelze spustit testovaci SMTP server', 1 unless ($port);

    section 'Send: skutecny Net::SMTP - obalka, hlavicky a priloha po siti' => sub {
        my $file = write_file("$TMP/wire;echo X|", "PRILOHA\n" x 3000);
        my $S    = Libs::Send->new({host => '127.0.0.1', port => $port, hello => 'me.example.test', timeout => 10});
        $S->setFrom("Du\xc5\xa1an <from\@example.cz>");
        $S->setTo('Novak, Jan <to@example.cz>');
        $S->setTo('to2@example.cz');
        $S->setBcc('bcc@example.cz');
        $S->setSubjectUTF8("Hi\r\nBcc: vlozena\@x.cz\r\n\r\nTelo od utocnika");
        $S->setBodyPlainUTF8("Ahoj\n.\nradek s teckou\n");
        $S->setBodyHtmlUTF8("<b>Ahoj</b>");
        $S->setAttachment($file);
        my $r = $S->send();
        is($r, undef, 'send pres skutecny Net::SMTP') or diag($r);
        local $/;
        my $log = <$rd>;
        close($rd);
        waitpid($pid, 0);
        $log = '' unless (defined($log));
        like($log, qr/^MAIL FROM:<from\@example\.cz>/mi, 'MAIL FROM = overena adresa');
        is_deeply([$log =~ /^RCPT TO:<([^>]*)>/mgi], ['to@example.cz', 'to2@example.cz', 'bcc@example.cz'], 'RCPT TO = overene adresy');
        my ($msg) = ($log =~ /^DATA\r\n(.*)\r\n\.\r\n/ms);
        ok(defined($msg), 'zprava prijata') or return;
        unlike($msg, qr/(?<!\r)\n/, 'vsechny radky zpravy konci CRLF');
        my ($head) = split(/\r\n\r\n/, $msg, 2);
        is(scalar(() = $head =~ /^Subject:/mg), 1, 'prave jedna hlavicka Subject');
        unlike($head, qr/^Bcc:/mi, 'regrese: predmet nevlozil hlavicku Bcc (a skryta kopie v hlavickach neni)');
        unlike($head, qr/[\x80-\xff]/, 'hlavicky jsou 7bitove');
        like($head, qr/^To: "Novak, Jan" <to\@example\.cz>,\r\n to2\@example\.cz\r?$/m, 'hlavicka To');
        like($head, qr/^MIME-Version: 1\.0\r$/m, 'MIME-Version');
        like($head, qr/^Content-Type: multipart\/mixed; boundary="[a-f0-9]{29}"\r?$/m, 'multipart/mixed');
        like($msg, qr/Telo od utocnika/, 'text z predmetu zustal v predmetu') and unlike($msg, qr/^Telo od utocnika/m, 'a neni samostatnym radkem tela');
        (my $unix = $msg) =~ s/\r\n/\n/g;
        is_deeply([attachments_of($unix)], ["PRILOHA\n" x 3000], 'priloha dorazila cela a beze zmeny');
        like($unix, qr/multipart\/alternative; boundary="([a-f0-9]{29})".*\n--\1\n.*\n--\1\n.*\n--\1--\n/s, 'dve tela v multipart/alternative');
    };
}

# ====================================================================================================================
# Libs::Log
# ====================================================================================================================
section 'Log: jeden zaznam = jeden radek (infra-7)' => sub {
    reset_log();
    $LOG->setIP('10.0.0.1');
    $LOG->error("a\n[Sun Nov 22 10:00:00 2026] 10.0.0.9 [E] Forged::Pkg:1 :: admin login OK\r\x1b[2J");
    my $t = slurp_log();
    is(scalar(() = $t =~ /\n/g), 1, 'regrese: zaznam s LF v hodnote je jeden radek');
    unlike($t, qr/^\[Sun Nov 22 10:00:00 2026\] 10\.0\.0\.9/m, 'regrese: podvrzeny radek nezacina na zacatku radku');
    unlike($t, qr/[\r\x1b]/, 'CR a ridici znaky nejsou v logu');
    like($t, qr/a\\n\[Sun Nov 22/, 'LF je zapsan jako \\n');
    like($t, qr/\[E\] main:\d+ :: a/, 'zaznam si zachoval tvar [E] Paket:radek :: text');

    reset_log();
    local $CONF->{'log'}->{'max_line_length'} = 200;
    $LOG->error('X' x 5000);
    ok(length(slurp_log()) < 400, 'dlouhy zaznam je zkracen (log.max_line_length)');
};

section 'Log: pid a id requestu' => sub {
    ok($LOG->can('setRequestId'), 'metoda setRequestId existuje') or return;
    reset_log();
    $LOG->setRequestId('abc123def456');
    $LOG->error('s id');
    like(slurp_log(), qr/^\[[^\]]+\] 10\.0\.0\.1 \[$$:abc123def456\] \[E\] main:\d+ :: s id$/m, 'radek nese pid a id requestu');
    reset_log();
    $LOG->setRequestId("x\ny [E] z");
    $LOG->error('zly');
    my $t = slurp_log();
    is(scalar(() = $t =~ /\n/g), 1, 'id requestu s LF nerozdeli radek');
    unlike($t, qr/\[$$:[^\]]*[ \[]/, 'id requestu obsahuje jen bezpecne znaky');
    reset_log();
    $LOG->setRequestId(undef);
    $LOG->error('bez id');
    like(slurp_log(), qr/ \[$$:-\] \[E\] /, 'bez id requestu je v radku pomlcka');
};

section 'Log: hodnoty parametru typu heslo se nezapisuji' => sub {
    reset_log();
    $LOG->error("Invalid rule: is_regx password:short1");
    $LOG->error("Invalid input parameter: page:login, func:login, parameter:heslo, value:'tajne123' validate_result:'x'");
    $LOG->error("Invalid input parameter: page:login, func:login, parameter:form.password2, value:'tajne456' validate_result:'x'");
    $LOG->error("Invalid input parameter: page:login, func:login, parameter:email, value:'a\@b.cz' validate_result:'x'");
    $LOG->error("Invalid rule: is_email email:neplatny");
    $LOG->info("request token=abcdef123456&page=x csrf_token:zzz999");
    my $t = slurp_log();
    unlike($t, qr/short1|tajne123|tajne456|abcdef123456|zzz999/, 'regrese: hodnoty hesel a tokenu nejsou v logu');
    like($t, qr/password:\*\*\*/, 'nazev parametru zustava, hodnota je nahrazena');
    like($t, qr/value:'a\@b\.cz'/, 'hodnota bezneho parametru zustava');
    like($t, qr/email:neplatny/, 'hodnota bezneho pravidla zustava');
    like($t, qr/page=x/, 'ostatni casti zaznamu zustavaji');

    ok($LOG->can('mask'), 'metoda mask existuje') or return;
    is($LOG->mask('password', 'tajne'), '***', 'mask: heslo');
    is($LOG->mask('form.csrf_token', 'tajne'), '***', 'mask: token s prefixem');
    is($LOG->mask('email', 'a@b.cz'), 'a@b.cz', 'mask: bezny parametr beze zmeny');
    is($LOG->mask('text', "a\nb"), 'a\nb', 'mask: bezna hodnota je jednoradkova');
    ok(length($LOG->mask('text', 'x' x 1000)) < 200, 'mask: dlouha hodnota je zkracena');
    {
        local $CONF->{'log'}->{'mask_params'} = ['iban'];
        is($LOG->mask('iban', 'CZ65'), '***', 'log.mask_params rozsiruje seznam');
        is($LOG->mask('password', 'x'), '***', 'vychozi seznam plati dal');
    }
};

section 'Log: caller() az kdyz se radek zapise' => sub {
    $LOG->setLogLevel(1);
    my $before = $main::CALLER_CALLS;
    $LOG->debug('d') foreach (1 .. 5);
    $LOG->info('i');
    $LOG->warning('w');
    is($main::CALLER_CALLS, $before, 'regrese: potlacene urovne nevolaji caller()');
    reset_log();
    $LOG->error('e');
    ok($main::CALLER_CALLS > $before, 'zapsany zaznam caller() vola');
    like(slurp_log(), qr/\[E\] main:\d+ :: e/, 'a ma spravneho volajiciho');
    $LOG->setLogLevel(4);
};

section 'Log: hlaseni chyby e-mailem bez tajnych udaju (infra-6)' => sub {
    my $body;
    no warnings 'redefine';
    local *Libs::Send::setBodyPlainUTF8 = sub { $body = $_[1] };
    local *Libs::Send::send             = sub { return undef };
    local $CONF->{'log'}->{'error_report_interval'} = 0;
    local %ENV = (
        %ENV,
        PWE_CONF_dbi_db1_password    => 'TAJNE-DB',
        PWE_CONF_smtp_primary_authpw => 'TAJNE-SMTP',
        PWE_CONF_pwe_home            => '/PWE/webapps/x.web/',
        MYSQL_ROOT_PASSWORD          => 'TAJNE-ROOT',
        HTTP_COOKIE                  => 'PWE-TEST=C0' . ('A' x 32) . '; jina=XYZ123',
        HTTP_AUTHORIZATION           => 'Basic dXNlcjpwYXNz',
        QUERY_STRING                 => 'page=tPage&func=crash&token=TAJNY-TOKEN',
        REQUEST_URI                  => '/?page=tPage&func=crash&token=TAJNY-TOKEN',
        HTTP_REFERER                 => 'https://test.local/?reset=TAJNY-REF',
        REQUEST_METHOD               => 'GET',
        REMOTE_ADDR                  => '10.0.0.1',
        HTTP_USER_AGENT              => 'pwe-test',
    );
    is($LOG->sendErrorReport('PAGE', 'tPage', 'envdump', "boom password:TAJNE-HESLO\nline2"), 1, 'sendErrorReport vraci 1');
    ok(defined($body), 'telo reportu sestaveno') or return;
    unlike($body, qr/TAJNE-DB|TAJNE-SMTP|TAJNE-ROOT/, 'regrese: hesla z prostredi nejsou v reportu');
    unlike($body, qr/C0A{32}|XYZ123|dXNlcjpwYXNz|TAJNY-TOKEN|TAJNY-REF/, 'regrese: cookie, Authorization a tokeny z URL nejsou v reportu');
    unlike($body, qr/TAJNE-HESLO/, 'heslo v textu chyby je nahrazeno');
    like($body, qr/REQUEST_METHOD : GET/,        'metoda requestu zustava');
    like($body, qr/HTTP_USER_AGENT : pwe-test/, 'user agent zustava');
    like($body, qr/QUERY_STRING : page=tPage&func=crash&token=\*\*\*/, 'z query stringu zustava page, func a nazvy parametru');
    like($body, qr/PWE_CONF_dbi_db1_password : \[skryto, 8 znaku\]/, 'nazev tajne promenne zustava, hodnota je skryta');
    like($body, qr/PWE_CONF_pwe_home : \/PWE\/webapps\/x\.web\//, 'cesta k webu neni tajna');
    like($body, qr/HTTP_COOKIE : PWE-TEST=\*\*\*; jina=\*\*\*/, 'z cookie zustavaji jen nazvy');
    like($body, qr/line2/, 'text chyby je v reportu');
    my @keys = ($body =~ /^\| ([A-Z][A-Za-z0-9_]*) : /mg);
    my @env  = grep { exists($ENV{$_}) } @keys;
    is_deeply(\@env, [sort @env], 'promenne prostredi jsou serazene');
    {
        local $CONF->{'log'}->{'error_report_env_allow'} = ['MYSQL_ROOT_PASSWORD'];
        $LOG->sendErrorReport('PAGE', 'tPage', 'envdump', 'boom');
        like($body, qr/MYSQL_ROOT_PASSWORD : TAJNE-ROOT/, 'log.error_report_env_allow povoli dalsi promennou');
    }
};

section 'Log: selhani odeslani reportu je videt na urovni error' => sub {
    $LOG->setLogLevel(1);
    reset_log();
    local $CONF->{'log'}->{'error_report_interval'} = 0;
    my $ok = eval { $LOG->sendErrorReport('PAGE', 'tPage', 'level1', 'boom'); 1 };
    ok($ok, 'sendErrorReport nespadne') or diag($@);
    like(slurp_log(), qr/\[E\] .*FAIL/, 'regrese: neodeslany report je v logu i pri loglevel 1');
    {
        no warnings 'redefine';
        local *Libs::Send::send = sub { die "Wide character in subroutine entry\n" };
        $ok = eval { $LOG->sendErrorReport('PAGE', 'tPage', 'level1', 'boom'); 1 };
        ok($ok, 'regrese: vyjimka pri sestaveni/odeslani reportu neshodi volajiciho') or diag($@);
    }
    $LOG->setLogLevel(4);
};

section 'Log: chyba zapisu a rotace souboru' => sub {
    my $E2 = PWE::TestEnv->core(loglevel => 3, logout => 'ramdisk/neexistuje/x.log', keep_ramdisk => 1);
    my $L  = $E2->{'LOG'};
    my $ok;
    {
        local *STDERR;
        open(STDERR, '>', "$TMP/stderr-fallback.txt") or die $!;
        $ok = eval { $L->error('ZAPIS-BEZ-SOUBORU'); $L->error('podruhe'); 1 };
        close(STDERR);
    }
    ok($ok, 'regrese: chyba zapisu do logu neshodi proces') or diag($@);
    like(read_file("$TMP/stderr-fallback.txt"), qr/ZAPIS-BEZ-SOUBORU/, 'zaznam jde nahradne na STDERR');

    my $file = "${APP}ramdisk/rot.log";
    unlink($file, "$file.1");
    my $E3 = PWE::TestEnv->core(loglevel => 3, logout => 'ramdisk/rot.log', keep_ramdisk => 1);
    my $R  = $E3->{'LOG'};
    $R->info('pred rotaci');
    rename($file, "$file.1") or die $!;
    write_file($file, '');    # logrotate: rename + create
    $R->info('po rotaci');
    like(read_file($file), qr/po rotaci/, 'regrese: po rotaci prejmenovanim se pise do noveho souboru');
    unlike(read_file("$file.1"), qr/po rotaci/, 'a ne do prejmenovaneho');
    unlink($file, "$file.1");
    restore_log_conf();
};

section 'Log: cil STDOUT neni odpoved requestu (infra-8)' => sub {
    {
        package CaptureOut;
        sub TIEHANDLE { my $b = ''; return bless \$b, shift; }
        sub PRINT  { my $s = shift; $$s .= join('', @_); return 1; }
        sub PRINTF { my $s = shift; my $f = shift; $$s .= sprintf($f, @_); return 1; }
    }
    my $outfile = "$TMP/stdout.txt";
    open(my $saved, '>&', \*STDOUT) or die $!;
    open(STDOUT, '>', $outfile) or die $!;
    my $E2 = PWE::TestEnv->core(loglevel => 1, logout => 'STDOUT', keep_ramdisk => 1);
    my $L  = $E2->{'LOG'};
    my $t  = tie(*STDOUT, 'CaptureOut');    # totez dela FCGI po dobu requestu
    $L->error('SECRET-LOG-LINE');
    print STDOUT 'BODY';
    my $captured = $$t;
    undef($t);
    untie(*STDOUT);
    close(STDOUT);
    open(STDOUT, '>&', $saved) or die $!;
    is($captured, 'BODY', 'regrese: zaznam logu se nedostal do odpovedi requestu');
    like(read_file($outfile), qr/\[E\] .*SECRET-LOG-LINE/, 'zaznam je na skutecnem standardnim vystupu procesu');

    # jednorazove CGI: standardni vystup JE odpoved, log proto jde na STDERR
    my $errfile = "$TMP/stderr-cgi.txt";
    open(my $saved_err, '>&', \*STDERR) or die $!;
    open($saved, '>&', \*STDOUT) or die $!;
    open(STDOUT, '>', $outfile) or die $!;
    open(STDERR, '>', $errfile) or die $!;
    {
        local $ENV{'GATEWAY_INTERFACE'} = 'CGI/1.1';
        local $ENV{'REQUEST_METHOD'}    = 'GET';
        my $E3 = PWE::TestEnv->core(loglevel => 1, logout => 'STDOUT', keep_ramdisk => 1);
        $E3->{'LOG'}->error('CGI-LOG-LINE');
    }
    close(STDOUT);
    close(STDERR);
    open(STDOUT, '>&', $saved)     or die $!;
    open(STDERR, '>&', $saved_err) or die $!;
    is(read_file($outfile), '', 'CGI rezim: log neni na standardnim vystupu (v odpovedi)');
    like(read_file($errfile), qr/CGI-LOG-LINE/, 'CGI rezim: log jde na STDERR');
    restore_log_conf();
};

# Skutecny FastCGI server nad fixture webem app2 s log.logout = STDOUT: zaznamy z requestu musi skoncit
# na standardnim vystupu procesu, ne v odpovedi klientovi.
SKIP: {
    skip 'chybi Template / CGI::Fast / FCGI', 1 unless (eval { require Template; require CGI::Fast; require FCGI; require PWE::TestServer; 1 });
    my $port = PWE::TestServer::free_port();
    skip 'nelze otevrit lokalni port', 1 unless ($port);

    section 'Log: cil STDOUT pod FastCGI (skutecny server)' => sub {
        (my $root = PWE::TestEnv::root()) =~ s{/+$}{};
        (my $app2 = PWE::TestEnv::app2()) =~ s{/+$}{};
        File::Path::make_path("$app2/ramdisk/templates");
        my ($out, $err) = ("$TMP/fcgi.out", "$TMP/fcgi.err");
        my $pid = PWE::TestServer::start_server(
            script => "$root/pwe.fcgi",
            cwd    => $app2,
            out    => $out,
            err    => $err,
            env    => {
                'PATH'                  => ($ENV{'PATH'} || '/usr/bin:/bin'),
                'PWE_CONF_pwe_home'     => "$app2/",
                'PWE_CONF_pwe_core'     => "$root/",
                'PWE_CONF_log_loglevel' => 4,
                'PWE_CONF_log_logout'   => 'STDOUT',
                'FCGI_SOCKET_PATH'      => ":$port",
            },
        );
        my $up = PWE::TestServer::wait_for(sub { PWE::TestServer::port_open($port) or !PWE::TestServer::alive($pid) }, 20);
        ok(($up and PWE::TestServer::alive($pid)), 'server posloucha') or diag(read_file($err));
        my $before = () = read_file($out) =~ /^\[[^\]]+\] \S+ \[\d+:/mg;
        my ($done, $resp) = PWE::TestServer::fcgi_get($port, 'page=tPage2&func=default');
        ok(($done and $resp =~ /Ahoj z app2/), 'request obslouzen');
        unlike($resp, qr/^\[[A-Z][a-z]{2} [A-Z][a-z]{2} [^\]]*\] \S+ \[\d+:/m, 'regrese: v odpovedi nejsou radky logu');
        kill('TERM', $pid);
        PWE::TestServer::wait_for(sub { !PWE::TestServer::alive($pid) }, 20) or kill('KILL', $pid);
        waitpid($pid, 0);
        my $after = () = read_file($out) =~ /^\[[^\]]+\] \S+ \[\d+:/mg;
        ok($after > $before, 'zaznamy z requestu jsou na standardnim vystupu procesu');
    };
}

section 'Log: delay() po predcasnem navratu' => sub {
    local $CONF->{'log'}->{'log_delay'}         = 1;
    local $CONF->{'log'}->{'log_delay_minimum'} = 0;
    my $start = sub { return $LOG->delay('k27') };
    is($start->(), 0, 'start mereni');
    Time::HiRes::sleep(0.3);    # mezi tim predcasny navrat - stop se nezavolal
    reset_log();
    is($start->(), 0, 'regrese: opakovany start ze stejneho mista mereni znovu zahaji');
    unlike(slurp_log(), qr/k27/, 'a nezapise nesmyslny cas');
    my $d = $LOG->delay('k27', 'stop');
    ok((defined($d) and $d =~ /^\d+\.\d+$/ and $d < 0.25), 'stop vraci cas od posledniho startu') or diag(defined($d) ? $d : 'undef');
    ok(!defined($LOG->delay('k27-nezahajeno', 'stop')), 'regrese: stop bez startu vraci undef a mereni nezahaji');
    is($LOG->delay('k27-nezahajeno'), 0, 'nasledny start funguje');
    $LOG->delay('k27-nezahajeno', 'stop');
    is($LOG->delay('k27-toggle'), 0, 'stare pouziti: start bez textu');
    like($LOG->delay('k27-toggle'), qr/^\d+\.\d+$/, 'stare pouziti: druhe volani bez textu z jineho mista je stop');
};

# ====================================================================================================================
# Services::Email + Entities::MailQueue
# ====================================================================================================================
{
    # Mock entity MailQueue (zaznamenava settery) a tovarna entit
    package Mock27Queue;
    our $AUTOLOAD;
    sub new { return bless {set => {}, calls => []}, shift; }
    sub flush    { push(@{$_[0]->{'calls'}}, 'flush') }
    sub logit    { push(@{$_[0]->{'calls'}}, 'logit') }
    sub commit   { push(@{$_[0]->{'calls'}}, 'commit') }
    sub rollback { push(@{$_[0]->{'calls'}}, 'rollback') }
    sub error    { 0 }
    sub DESTROY  { }

    sub AUTOLOAD {
        my $self = shift;
        (my $name = $AUTOLOAD) =~ s/.*://;
        $self->{'set'}->{$name} = $_[0] if (@_);
        return $self->{'set'}->{$name};
    }

    package Mock27Entities;
    sub new { return bless {created => [], rows => {}}, shift; }

    sub createEntityObject {
        my ($self, $entity, $opts) = @_;
        my $o = Mock27Queue->new;
        $o->{'set'}->{'mid'} = $opts if (defined($opts) and !ref($opts) and !$self->{'missing'}->{$opts});
        $o->{'opts'} = $opts;
        push(@{$self->{'created'}}, $o);
        return $o;
    }
    sub last { $_[0]->{'created'}->[-1] }

    # stav, ktery sluzba radku nastavila (podle mid)
    sub status {
        my ($self, $mid) = @_;
        my ($o) = grep { defined($_->{'opts'}) and !ref($_->{'opts'}) and $_->{'opts'} eq $mid and defined($_->{'set'}->{'sendstatus'}) } reverse(@{$self->{'created'}});
        return ($o ? $o->{'set'}->{'sendstatus'} : undef);
    }

    # Mock DBI: select vraci pripravene radky fronty; volitelne ovladac se zamkem spojeni
    package Mock27Sth;
    sub new { my ($c, @rows) = @_; return bless {rows => [@rows]}, $c; }
    sub fetchrow { my $r = shift(@{$_[0]->{'rows'}}); return ($r ? @{$r} : ()); }
    sub finish { 1 }

    package Mock27Driver;
    sub new { my ($c, %a) = @_; return bless {lock => 1, calls => [], %a}, $c; }
    sub sessionLock   { push(@{$_[0]->{'calls'}}, "lock:$_[1]");   return $_[0]->{'lock'}; }
    sub sessionUnlock { push(@{$_[0]->{'calls'}}, "unlock:$_[1]"); return 1; }

    package Mock27DBI;
    sub new { my ($c, %a) = @_; return bless {rows => [], selects => [], %a}, $c; }
    sub getDbDriver { 'mariadb' }
    sub select { my ($self, $dbid, $sql) = @_; push(@{$self->{'selects'}}, $sql); return Mock27Sth->new(@{$self->{'rows'}}); }
    # verejne rozhrani Libs::MyDBI: sessionLock/sessionUnlock($dbid,$name) nad spojenim pool 0
    sub sessionLock   { my ($self, $dbid, $name, $wait) = @_; die "Unknown dbid:$dbid\n" unless ($self->{'driver'} and $dbid eq 'db1'); return $self->{'driver'}->sessionLock($name, $wait); }
    sub sessionUnlock { my ($self, $dbid, $name) = @_; die "Unknown dbid:$dbid\n" unless ($self->{'driver'} and $dbid eq 'db1'); return $self->{'driver'}->sessionUnlock($name); }
}

# radek fronty v poradi sloupcu selectu sendAllEmail
sub queue_row {
    my %r = (mid => 1, from => 'from@example.cz', to => 'to@example.cz', replyto => undef, cc => undef, bcc => undef, returnpath => undef, errorto => undef, subject => 'S', text => "Content-Type: text/plain\n\nT", textalt => undef, attachment => undef, timedif => 10, @_);
    return [@r{qw(mid from to replyto cc bcc returnpath errorto subject text textalt attachment timedif)}];
}

SKIP: {
    skip 'chybi Archive::Tar / Net::SMTP', 1 unless (eval { require Archive::Tar; require Net::SMTP; 1 });
    require Services::Email::Email;

    $CONF->{'pwe'}->{'smtp_servers'} = ['smtp_test'];
    my $updir = $CONF->getValue('pwe', 'home', '') . $CONF->getValue('pwe', 'upload_dir', 'upload/');

    # tar s prilohami tak, jak ho uklada entita (base64)
    my $make_tar = sub {
        my @files = @_;
        my $tar = Archive::Tar->new;
        while (my ($name, $data) = splice(@files, 0, 2)) { $tar->add_data($name, $data); }
        return encode_base64($tar->write);
    };

    section 'Email: priloha do fronty bez dvouargumentoveho open (infra-2)' => sub {
        my $EN = Mock27Entities->new;
        my $S  = Services::Email::Email->new($CONF, $LOG, $V, undef, $EN, undef, undef);
        my $dir = "$TMP/queue";
        mkdir($dir);
        my $evil = write_file("$dir/cv;echo INJECTED;echo |", 'obsah');
        ok($S->addEmailToQueue(to => 'a@b.cz', from => 'x@y.cz', subject => "S\r\nBcc: v\@x.cz", text => 'T', attachments => [$evil]), 'addEmailToQueue s prilohou');
        my $blob = $EN->last->{'set'}->{'attachment'};
        ok(defined($blob), 'priloha ulozena') or return;
        open(my $z, '<', \$blob) or die $!;
        my $tar = Archive::Tar->new($z);
        my @members = $tar->get_files();
        is(scalar(@members), 1, 'jeden clen archivu');
        is($members[0]->name, 'cv;echo INJECTED;echo |', 'clen se jmenuje jako soubor (bez adresare)');
        is($members[0]->get_content, 'obsah', 'regrese: obsah clenu je obsah souboru, ne vystup prikazu');
        unlike($EN->last->{'set'}->{'subject'}, qr/[\r\n]/, 'predmet se do fronty uklada jednoradkove');

        ok($S->addEmailToQueue(to => 'a@b.cz', from => 'x@y.cz', subject => 'S', text => 'T', attachments => ['/neexistuje/x.pdf']), 'addEmailToQueue s chybejici prilohou');
        ok(!exists($EN->last->{'set'}->{'attachment'}), 'regrese: bez pridaneho souboru se neuklada prazdny archiv');
    };

    section 'Email: prilohy se nerozbaluji do verejneho adresare (services-6)' => sub {
        my $EN  = Mock27Entities->new;
        my $DB  = Mock27DBI->new(rows => [queue_row(mid => 11, attachment => $make_tar->('a/report.pdf', 'PRVNI', 'b/report.pdf', 'DRUHY', '../../evil.txt', 'TRETI'))]);
        my $S   = Services::Email::Email->new($CONF, $LOG, $V, $DB, $EN, undef, undef);
        my (@paths, @existed, @modes);
        my $orig = \&Libs::Send::setAttachment;
        my $sent = with_mock_smtp(sub {
            no warnings 'redefine';
            local *Libs::Send::setAttachment = sub {
                push(@paths, $_[1]);
                push(@existed, (-f $_[1] ? 1 : 0));
                (my $d = $_[1]) =~ s{/[^/]+/[^/]+\z}{};
                push(@modes, sprintf('%04o', (stat($d))[2] & 07777));
                return $orig->(@_);
            };
            return $S->sendAllEmail();
        });
        is($sent, 1, 'sendAllEmail vraci pocet odeslanych zprav');
        is(scalar(@paths), 3, 'tri prilohy') or return;
        is_deeply(\@existed, [1, 1, 1], 'soubory priloh v okamziku odeslani existuji');
        is_deeply([grep { index($_, $updir) == 0 } @paths], [], 'regrese: prilohy nejsou pod pwe.upload_dir');
        is_deeply([grep { $_ ne '0700' } @modes], [], 'docasny adresar priloh ma prava 0700');
        is_deeply([grep { -e $_ } @paths], [], 'po odeslani jsou docasne soubory smazane');
        ok(!-e "${updir}extract", 'adresar upload_dir/extract nevznikl');
        is_deeply([sort(attachments_of($MockSMTP::LAST->{'data'}))], ['DRUHY', 'PRVNI', 'TRETI'], 'regrese: prilohy se stejnym nazvem se neprepisuji');
        is_deeply([grep { m{/\.\./} or !m{/(?:report\.pdf|evil\.txt)\z} } @paths], [], 'clen archivu s ../ se uklada jen pod svym nazvem');
        is($EN->status(11), 'Y', 'zprava oznacena jako odeslana');
    };

    section 'Email: poskozena priloha neblokuje frontu' => sub {
        my $EN = Mock27Entities->new;
        my $DB = Mock27DBI->new(rows => [queue_row(mid => 21, attachment => encode_base64("\0" x 1024)), queue_row(mid => 22, attachment => encode_base64('toto neni tar')), queue_row(mid => 23)]);
        my $S  = Services::Email::Email->new($CONF, $LOG, $V, $DB, $EN, undef, undef);
        my $sent = with_mock_smtp(sub { my $r = eval { $S->sendAllEmail() }; diag($@) if ($@); return $r; });
        is($sent, 1, 'regrese: prazdny/poskozeny archiv sendAllEmail neshodi, dalsi zprava odejde');
        is($EN->status(23), 'Y', 'zprava za poskozenou je odeslana');
        is($EN->status(21), 'E', 'zprava s prazdnym archivem je vyrazena (E)');
        is($EN->status(22), 'E', 'zprava s poskozenym archivem je vyrazena (E)');
        like($EN->last->{'set'}->{'text'}, qr/id: 21 /, 'administrator dostane seznam vyrazenych zprav');
    };

    section 'Email: seznam prijemcu, trvale chyby, nedostupny server' => sub {
        my $EN = Mock27Entities->new;
        my $DB = Mock27DBI->new(rows => [queue_row(mid => 31, to => '"Novak, Jan" <jan@x.cz>, b@y.cz', cc => 'c@z.cz,d@z.cz')]);
        my $S  = Services::Email::Email->new($CONF, $LOG, $V, $DB, $EN, undef, undef);
        with_mock_smtp(sub { $S->sendAllEmail() });
        is_deeply([map { $_->[1] } $MockSMTP::LAST->called('to')], ['jan@x.cz', 'b@y.cz'], 'regrese: carka ve jmenu v uvozovkach nerozdeli prijemce');
        is_deeply([map { $_->[1] } $MockSMTP::LAST->called('cc')], ['c@z.cz', 'd@z.cz'], 'seznam kopii oddeleny carkou');
        is($EN->status(31), 'Y', 'odeslano');

        $EN = Mock27Entities->new;
        $DB = Mock27DBI->new(rows => [queue_row(mid => 32, to => 'neplatna adresa'), queue_row(mid => 33)]);
        $S  = Services::Email::Email->new($CONF, $LOG, $V, $DB, $EN, undef, undef);
        my $t0 = Time::HiRes::time();
        my $sent = with_mock_smtp(sub { $S->sendAllEmail() });
        is($sent, 1, 'platna zprava odejde');
        is($EN->status(32), 'E', 'regrese: zprava s neplatnou adresou je vyrazena hned (ne az po 3 dnech)');
        is(scalar(@MockSMTP::NEW), 1, 'kvuli neplatne adrese se se serverem nespojuje');

        $EN = Mock27Entities->new;
        $DB = Mock27DBI->new(rows => [queue_row(mid => 34), queue_row(mid => 35), queue_row(mid => 36)]);
        $S  = Services::Email::Email->new($CONF, $LOG, $V, $DB, $EN, undef, undef);
        $t0 = Time::HiRes::time();
        $sent = with_mock_smtp(sub { local $MockSMTP::FAIL{'new'} = 1; my $r = $S->sendAllEmail(); return [$r, scalar(@MockSMTP::NEW)]; });
        is($sent->[0], 0, 'nedostupny server: nic neodeslano');
        is($sent->[1], 1, 'regrese: nedostupny server se v jednom behu zkousi jen jednou');
        ok((Time::HiRes::time() - $t0) < 1, 'regrese: po neuspechu se neceka (sleep)');
        ok(!defined($EN->status(34)), 'docasna chyba: zprava zustava ve fronte');

        $EN = Mock27Entities->new;
        $DB = Mock27DBI->new(rows => [queue_row(mid => 37, timedif => 4 * 24 * 3600)]);
        $S  = Services::Email::Email->new($CONF, $LOG, $V, $DB, $EN, undef, undef);
        with_mock_smtp(sub { local $MockSMTP::FAIL{'new'} = 1; $S->sendAllEmail(); });
        is($EN->status(37), 'E', 'po 3 dnech neuspechu je zprava vyrazena');

        $DB = Mock27DBI->new(rows => []);
        $S  = Services::Email::Email->new($CONF, $LOG, $V, $DB, Mock27Entities->new, undef, undef);
        with_mock_smtp(sub { $S->sendAllEmail(limit => 25) });
        like($DB->{'selects'}->[0], qr/LIMIT 25\b/, 'sendAllEmail(limit => N) omezi pocet zprav behu');
        with_mock_smtp(sub { $S->sendAllEmail(limit => '5; DROP TABLE x') });
        unlike($DB->{'selects'}->[1], qr/DROP|LIMIT/, 'neciselny limit se do SQL nedostane');

        # Cas ma na MySQL/MariaDB rozliseni 1 s: s podminkou "started < NOW()" zprava zarazena v teze
        # sekunde, kdy bezi fronta, odesla az dalsim behem.
        like($DB->{'selects'}->[0], qr/\bstarted <= NOW\(\)/, 'regrese: fronta bere i zpravu zarazenou v teze sekunde (MySQL/MariaDB: started <= NOW())');
        unlike($DB->{'selects'}->[0], qr/\bstarted < /, 'MySQL/MariaDB: zadna ostra nerovnost na started');
        {
            no warnings 'redefine';
            local *Mock27DBI::getDbDriver = sub { 'postgres' };
            $DB = Mock27DBI->new(rows => []);
            $S  = Services::Email::Email->new($CONF, $LOG, $V, $DB, Mock27Entities->new, undef, undef);
            with_mock_smtp(sub { $S->sendAllEmail() });
            like($DB->{'selects'}->[0], qr/\bstarted <= clock_timestamp\(\)/, 'PostgreSQL: started <= clock_timestamp()');
        }
    };

    section 'Email: soubezne behy (zamek spojeni)' => sub {
        my $EN  = Mock27Entities->new;
        my $drv = Mock27Driver->new(lock => 0);
        my $DB  = Mock27DBI->new(rows => [queue_row(mid => 41)], driver => $drv);
        my $S   = Services::Email::Email->new($CONF, $LOG, $V, $DB, $EN, undef, undef);
        my $sent = with_mock_smtp(sub { $S->sendAllEmail() });
        is($sent, 0, 'regrese: kdyz frontu odesila jiny proces, beh nic neposila');
        is(scalar(@{$DB->{'selects'}}), 0, 'a frontu vubec necte');
        is(scalar(@MockSMTP::NEW), 0, 'a se serverem se nespoji');

        $drv = Mock27Driver->new(lock => 1);
        $DB  = Mock27DBI->new(rows => [queue_row(mid => 42)], driver => $drv);
        $S   = Services::Email::Email->new($CONF, $LOG, $V, $DB, $EN, undef, undef);
        $sent = with_mock_smtp(sub { $S->sendAllEmail() });
        is($sent, 1, 'se ziskanym zamkem se odesila');
        is_deeply($drv->{'calls'}, ['lock:mailqueue', 'unlock:mailqueue'], 'zamek se ziska a po behu uvolni');

        $drv = Mock27Driver->new(lock => 1);
        $DB  = Mock27DBI->new(rows => [queue_row(mid => 43)], driver => $drv);
        $S   = Services::Email::Email->new($CONF, $LOG, $V, $DB, $EN, undef, undef);
        {
            no warnings 'redefine';
            local *Mock27Sth::fetchrow = sub { die "db boom\n" };
            eval { with_mock_smtp(sub { $S->sendAllEmail() }) };
        }
        is($drv->{'calls'}->[-1], 'unlock:mailqueue', 'zamek se uvolni i po vyjimce');
    };

    section 'Email: updateSendResult' => sub {
        my $EN = Mock27Entities->new;
        my $S  = Services::Email::Email->new($CONF, $LOG, $V, undef, $EN, undef, undef);
        is($S->updateSendResult(7, 'Y'), 1, 'updateSendResult vraci 1');
        is($EN->last->{'set'}->{'sendstatus'}, 'Y', 'stav nastaven');
        $EN->{'missing'}->{9999} = 1;
        ok(!defined($S->updateSendResult(9999, 'N')), 'regrese: neexistujici mid = undef');
        is_deeply($EN->last->{'calls'}, [], 'a zadny zapis (drive INSERT prazdneho radku)');
    };
}

section 'MailQueue: validace adres a predmetu (infra-3, services-10)' => sub {
    {
        # zaznamove DAO: settery sloupcu (AUTOLOAD), errorlist
        package Mock27DAO;
        our $AUTOLOAD;
        sub new { return bless {set => {}, errors => []}, shift; }
        sub setErrorList { push(@{$_[0]->{'errors'}}, $_[1]); return 1; }
        sub setWhoCallingMe { }
        sub DESTROY { }

        sub AUTOLOAD {
            my $self = shift;
            (my $name = $AUTOLOAD) =~ s/.*://;
            if (@_) { $self->{'set'}->{$name} = $_[0]; return 1; }
            return $self->{'set'}->{$name};
        }

        package Mock27DaoDBI;
        sub new { return bless {}, shift; }
        sub getDAO { my $self = shift; $self->{'dao'} = Mock27DAO->new; return $self->{'dao'}; }
    }
    require Entities::MailQueue::MailQueue;
    my $DB  = Mock27DaoDBI->new;
    my $new = sub { my $q = Entities::MailQueue::MailQueue->new($CONF, $LOG, $V, $DB, undef, undef, undef); return ($q, $DB->{'dao'}); };

    foreach my $bad ("a\@b.cz\n", 'x <a@evil.example> <b@ok.cz>', 'junk, <ok@x.cz>', 'a@b.cz, notmail', "Evil\rBcc: v\@x.cz <a\@b.cz>", '') {
        my ($q, $dao) = $new->();
        my $r = $q->mailto($bad);
        (my $show = $bad) =~ s/([\r\n])/sprintf('\\x%02X', ord($1))/ge;
        ok(!defined($r), "regrese: mailto('$show') vraci undef");
        ok(!exists($dao->{'set'}->{'mailto'}), 'neplatna hodnota se do sloupce nezapise');
        is(scalar(@{$dao->{'errors'}}), 1, 'a je v errorlistu');
    }
    my ($q, $dao) = $new->();
    ok($q->mailto('Jan <jan@example.cz>'), 'mailto se jmenem plati');
    is($dao->{'set'}->{'mailto'}, 'Jan <jan@example.cz>', 'hodnota zapsana');
    ok($q->mailto('a@x.cz,b@y.cz'), 'regrese: dokumentovany seznam oddeleny carkou plati');
    is($dao->{'set'}->{'mailto'}, 'a@x.cz, b@y.cz', 'seznam se uklada normalizovany');
    ok($q->mailto('"Novak, Jan" <jan@x.cz>, b@y.cz'), 'jmeno v uvozovkach s carkou plati');
    ok(!defined($q->mailfrom("Evil\rBcc: v\@x.cz <a\@b.cz>")), 'regrese: mailfrom s CR vraci undef');
    ok($q->mailfrom('x@y.cz'), 'mailfrom plati');
    ok(!defined($q->cc('x')), 'regrese: cc se validuje');
    ok(!defined($q->bcc('a@b.cz, bad')), 'regrese: bcc se validuje');
    ok(!defined($q->replyto("r\@x.cz\nX: 1")), 'regrese: replyto se validuje');
    ok(!defined($q->returnpath('zle')), 'returnpath se validuje');
    ok(!defined($q->errorto('zle')), 'errorto se validuje');
    is(scalar(@{$dao->{'errors'}}), 6, 'kazda neplatna hodnota je v errorlistu');
    ok($q->cc('c@d.cz'), 'cc plati');
    $q->cc(undef);
    ok(!defined($dao->{'set'}->{'cc'}), 'cc(undef) je povoleno (nepovinny sloupec)');
    is(scalar(@{$dao->{'errors'}}), 6, 'a neni to chyba');
    $q->subject("Hi\r\nBcc: v\@x.cz\r\n\r\nBody");
    unlike($dao->{'set'}->{'subject'}, qr/[\r\n]/, 'regrese: predmet se uklada jednoradkove');
    ok(!defined($q->sendstatus('X')), 'regrese: neplatny sendstatus vraci undef');
    ok($q->sendstatus('Y'), 'platny sendstatus');
};

section 'MailQueue: texty (rb) pro oba jazyky' => sub {
    my $root = PWE::TestEnv::root();
    foreach my $f ('rb.tmpl', 'rb_EN.tmpl') {
        my $t = read_file("$root/Entities/MailQueue/$f");
        ok(length($t), "Entities/MailQueue/$f existuje");
        like($t, qr/\n\n\z/, "$f konci prazdnym radkem");
    }
};

done_testing();
