package Services::Email::Email;

=head1 NAME

Services::Email::Email - fronta odchozich e-mailu (tabulka mailqueue) a jejich odesilani pres SMTP

=cut

use strict;
use Libs::Send;
use MIME::Base64;
use Archive::Tar;
use File::Spec;
use File::Temp;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

=head2 B<[Public] new($conf,$log,$validate,$dbi,$entities,$user,$web)>

    Sluzba e-mailove fronty: addEmailToQueue uklada zpravy do tabulky mailqueue (entita MailQueue),
    sendAllEmail je odesila pres SMTP servery z conf pwe.smtp_servers (vola se typicky z cronu).
    Po 3 dnech neuspesnych pokusu se zprava oznaci 'E' a administrator dostane report; zprava,
    kterou odeslat nejde nikdy (neplatna adresa, poskozena priloha), se oznaci 'E' hned.

=cut

sub new {
    my ($class, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI      = $dbi;
    $LOG      = $log;
    $WEB      = $web;
    $CONF     = $conf;
    $USER     = $user;
    $VALIDATE = $validate;
    $ENTITIES = $entities;

    my $self = {
        'timeout_for_result_E' => ((3600 * 24) * 3),    # 3 days, za jak dlouhou dobu se email oznaci 'E' v pripade ze ho mailserver stale odmita.
    };

    bless $self, $class;
    return $self;
}

=head2 B<[Public] sendAllEmail(%opt)>

    Pokusi se odeslat e-maily ve fronte: z tabulky mailqueue vybere zaznamy se sendstatus 'N',
    jejichz cas started uz nastal (v poradi mid), a kazdy posle pres Libs::Send na SMTP servery
    z conf pwe.smtp_servers (seznam nazvu sekci conf, def ['smtp_primary']) - zkousi je postupne,
    dokud se odeslani nepodari. Server, se kterym se nepodarilo spojit, se do konce behu preskakuje.
    Nepovinna volba limit => N omezi pocet zprav jednoho behu.

    Prilohy (tar zakodovany base64) se pred odeslanim rozbali do soukromeho docasneho adresare
    (prava 0700, mimo adresare servirovane webem; viz _tmpDir) a po odeslani smazou.

    Odeslany e-mail dostane stav 'Y' (updateSendResult). E-mail, ktery odeslat nejde nikdy
    (neplatna adresa, chybejici odesilatel/prijemce, poskozena priloha), dostane stav 'E' hned;
    e-mail, ktery se nedari odeslat dele nez timeout_for_result_E (3 dny od started), take.
    O vyrazenych e-mailech dostane administrator jeden souhrnny report (sendErrorEmail).
    Chyba jedne zpravy neprerusi odesilani ostatnich.

    Soubezne behy: metoda si bere zamek databazoveho spojeni "mailqueue" (sessionLock ovladace).
    Kdyz frontu prave odesila jiny proces, nic neposila a vraci 0 - prekryvajici se behy cronu tak
    neposlou stejnou zpravu dvakrat. Ovladac bez zamku spojeni = beh bez zamku (puvodni chovani).

    Vola se typicky periodicky (cron). Vraci pocet odeslanych e-mailu.

=cut

sub sendAllEmail {
    my ($self, %opt) = @_;

    my $lock = $self->_queueLock();
    return 0 unless (defined($lock));

    my $sent = eval {
        local $SIG{__DIE__} = 'DEFAULT';
        $self->_sendQueue(%opt);
    };
    my $error = $@;

    $self->_queueUnlock($lock);

    die $error if ($error);
    return $sent;
}

=head2 B<[Private] _queueLock()>

    Vezme zamek databazoveho spojeni "mailqueue" (bez cekani, $DBI->sessionLock nad databazi db1).
    Vraci 1, kdyz zamek drzi, 0 pokud zamek neni k dispozici (web bez databaze db1, ovladac ho
    neumi, chyba dotazu - beh pokracuje bez zamku), nebo undef, pokud zamek drzi jiny proces
    (beh se ma preskocit).

=cut

sub _queueLock {
    my $self = shift;

    return 0 unless (ref($DBI) and $DBI->can('sessionLock') and $DBI->can('sessionUnlock'));

    my $got = eval {
        local $SIG{__DIE__} = 'DEFAULT';
        $DBI->sessionLock('db1', 'mailqueue', 0);
    };
    if ($@) {
        # web bez databaze db1: fronta se odesila bez zamku (puvodni chovani), jina chyba jde do logu
        $LOG->error("mailqueue: zamek spojeni selhal: $@") unless ($@ =~ /\AUnknown dbid:/);
        return 0;
    }

    unless (defined($got)) {
        $LOG->error("mailqueue: zamek spojeni neni k dispozici, fronta se odesila bez ochrany proti soubehu");
        return 0;
    }

    unless ($got) {
        $LOG->info("mailqueue: frontu prave odesila jiny proces, tento beh se preskakuje");
        return undef;
    }

    return 1;
}

=head2 B<[Private] _queueUnlock($lock)>

    Uvolni zamek ziskany pres _queueLock (0 = zadny zamek, nic nedela).

=cut

sub _queueUnlock {
    my ($self, $lock) = @_;
    return unless ($lock);
    eval {
        local $SIG{__DIE__} = 'DEFAULT';
        $DBI->sessionUnlock('db1', 'mailqueue');
    };
    $LOG->error("mailqueue: zamek spojeni se nepodarilo uvolnit: $@") if ($@);
}

=head2 B<[Private] _sendQueue(%opt)>

    Projde frontu a odesle zpravy (telo sendAllEmail po ziskani zamku). Vraci pocet odeslanych.

=cut

sub _sendQueue {
    my ($self, %opt) = @_;

    # TODO : Metoda nerozlisuje nedostupnost postovniho servru a docasne odmitnuti zpravy serverem.
    #        Pri dlouhodobem vypadku mailservru jsou validni emaily po 3 dnech vyrazeny (stav 'E').

    my $SQL    = undef;
    my $error  = undef;
    my $sent   = 0;
    my %dead   = ();
    my $driver = $DBI->getDbDriver("db1") || "";
    my $limit  = " ORDER BY mid" . ((defined($opt{'limit'}) and $opt{'limit'} =~ /\A[1-9]\d{0,8}\z/) ? " LIMIT " . int($opt{'limit'}) : "");

    # Podminka "started <= ted" (ne "<"): cas ma na MySQL/MariaDB rozliseni 1 s, takze zprava zarazena
    # v teze sekunde, kdy bezi fronta, by s ostrou nerovnosti odesla az dalsim behem.
    if (($driver eq "mysql") or ($driver eq "mariadb")) {

        $SQL = $DBI->select("db1", "mid,mailfrom,mailto,replyto,cc,bcc,returnpath,errorto,subject,text,textalt,attachment, TIME_TO_SEC(TIMEDIFF(NOW(),started)) as `timedif` FROM mailqueue WHERE sendstatus = ? AND started <= NOW()" . $limit, ["N"]);

    } elsif ($driver eq "postgres") {

        # clock_timestamp() misto NOW(): NOW() je v PostgreSQL cas zacatku transakce, a ta muze byt na
        # sdilenem spojeni otevrena dlouho - zpravy zarazene po jejim zacatku by se "jeste nemely" odeslat.
        $SQL = $DBI->select("db1","mid,mailfrom,mailto,replyto,cc,bcc,returnpath,errorto,subject,text,textalt,attachment, (extract(epoch from clock_timestamp()) - extract(epoch from started)) as timedif FROM mailqueue WHERE sendstatus = ? AND started <= clock_timestamp()" . $limit,["N"]);
    }

    unless ($SQL) {
        $LOG->error("mailqueue: frontu nelze nacist (ovladac '$driver')");
        return 0;
    }

    while (my ($mid, $from, $to, $replyto, $cc, $bcc, $returnpath, $errorto, $sub, $text, $textalt, $attachment, $timedif) = $SQL->fetchrow()) {

        my %mail = (mid => $mid, from => $from, to => $to, replyto => $replyto, cc => $cc, bcc => $bcc, returnpath => $returnpath, errorto => $errorto, subject => $sub, text => $text, textalt => $textalt, attachment => $attachment);

        # chyba jedne zpravy (poskozena data, vyjimka) nesmi zastavit zbytek fronty
        my $state = eval {
            local $SIG{__DIE__} = 'DEFAULT';
            $self->_sendOne(\%mail, \%dead);
        };
        if ($@) {
            my $failure = $@;
            $failure =~ s/\s+\z//;
            $LOG->error("Trying to send email id:$mid FAIL, msg:$failure");
            $state = 'retry';
        }

        if ($state eq 'sent') {
            $sent++;
            next;
        }

        # ZPRAVU NELZE ODESLAT NIKDY, NEBO SE NEDARI ODESLAT DELSI DOBU: OZNACIME JI STAVEM 'E' + ODESLEME INFO ADMINISTRATOROVI.
        if ($state eq 'failed' or (defined($timedif) and $timedif > $self->getValue('timeout_for_result_E', 3600))) {
            $self->updateSendResult($mid, "E");
            $error->{$mid} = $to;
            $LOG->error("Send error report email to administrator. Error email is '" . (defined($to) ? $to : '') . "' mid: $mid");
        }
    }
    $SQL->finish;
    $self->sendErrorEmail($error) if (defined($error));

    return $sent;
}

=head2 B<[Private] _sendOne($mail,$dead)>

    Odesle jednu zpravu fronty ($mail = hashref sloupcu radku). $dead je hashref nazvu SMTP serveru,
    se kterymi se v tomto behu nepodarilo spojit (preskakuji se a metoda ho doplnuje).
    Vraci 'sent' (odeslano a oznaceno 'Y'), 'retry' (docasna chyba, zprava zustava ve fronte)
    nebo 'failed' (zpravu nejde odeslat nikdy).

=cut

sub _sendOne {
    my ($self, $mail, $dead) = @_;

    my $mid = $mail->{'mid'};
    my $to  = (defined($mail->{'to'}) ? $mail->{'to'} : '');

    # PRILOHY: jednou pro vsechny servery, do soukromeho adresare, ktery zanikne s promennou $tmpdir
    my ($tmpdir, @files);
    if ($mail->{'attachment'}) {
        my $ok = eval {
            local $SIG{__DIE__} = 'DEFAULT';
            ($tmpdir, @files) = $self->_extractAttachments($mail->{'attachment'});
            1;
        };
        unless ($ok) {
            my $failure = $@;
            $failure =~ s/\s+\z//;
            $LOG->error("Trying to send email to:$to id:$mid FAIL, msg:invalid attachment archive ($failure)");
            return 'failed';
        }
    }

    my $state = 'retry';

    foreach my $smtp_server (@{$self->_smtpServers()}) {

        next if ($dead->{$smtp_server});

        my $config = $CONF->getValue($smtp_server, undef, undef);

        if (ref($config) ne "HASH") {
            $LOG->error("smtp server '$smtp_server' config is not defined");
            $dead->{$smtp_server} = 1;
            next;
        }

        my $send = new Libs::Send($config);

        foreach ($send->splitAddressList($mail->{'from'}))       { $send->setFrom($_); }
        foreach ($send->splitAddressList($mail->{'to'}))         { $send->setTo($_); }
        foreach ($send->splitAddressList($mail->{'cc'}))         { $send->setCc($_); }
        foreach ($send->splitAddressList($mail->{'bcc'}))        { $send->setBcc($_); }
        foreach ($send->splitAddressList($mail->{'replyto'}))    { $send->setReplyTo($_); }
        foreach ($send->splitAddressList($mail->{'returnpath'})) { $send->setReturnPath($_); }
        foreach ($send->splitAddressList($mail->{'errorto'}))    { $send->setErrorTo($_); }

        $send->setSubjectUTF8($mail->{'subject'});
        $send->setBody($mail->{'textalt'});
        $send->setBody($mail->{'text'});

        foreach my $path (@files) { $send->setAttachment($path); }

        my $result = $send->send();

        unless ($result) {
            if ($self->updateSendResult($mid, "Y")) {
                $LOG->info("Send mail id:$mid to:$to is completed.");
            } else {
                $LOG->error("Send mail id:$mid to:$to is completed, but sendstatus 'Y' was not saved - the mail will be sent again by the next run!");
            }
            return 'sent';
        }

        $LOG->error("Trying to send email to:$to id:$mid FAIL, msg:$result");

        if ($result =~ /^(?:Invalid email address|SMTP From address is required|SMTP To address is required)/) {

            # chyba ve zprave samotne: jiny server ani dalsi pokus ji neopravi
            $state = 'failed';
            last;
        }

        # server je nedostupny: do konce behu se s nim uz nespojujeme (zadne cekani na timeout u kazde zpravy)
        $dead->{$smtp_server} = 1 if ($result =~ /^Could not connect to SMTP host/);
    }

    return $state;
}

=head2 B<[Private] _smtpServers()>

    Vraci seznam nazvu SMTP sekci z conf pwe.smtp_servers (def ['smtp_primary']) jako referenci
    na pole; hodnotu zadanou retezcem (prepis pres PWE_CONF_*) rozdeli podle carek.

=cut

sub _smtpServers {
    my $self = shift;
    my $list = $CONF->getValue("pwe", "smtp_servers", ["smtp_primary"]);
    return $list if (ref($list) eq 'ARRAY');
    return [] if (ref($list));
    return [grep { length($_) } split(/\s*,\s*/, $list)];
}

=head2 B<[Private] _tmpDir()>

    Vraci adresar, ve kterem se zakladaji docasne adresare priloh: systemovy docasny adresar
    (File::Spec->tmpdir), kdyz do nej nejde psat, tak <pwe.home><pwe.cgi_tmpdirectory>.
    Nikdy ne pwe.upload_dir - ten byva servirovany webem. Kdyz neni kam psat, die.

=cut

sub _tmpDir {
    my $self = shift;
    foreach my $dir (File::Spec->tmpdir(), $CONF->getValue('pwe', 'home', '') . $CONF->getValue('pwe', 'cgi_tmpdirectory', 'ramdisk/')) {
        return $dir if (defined($dir) and length($dir) and -d $dir and -w $dir);
    }
    die "no writable temporary directory for attachments\n";
}

=head2 B<[Private] _extractAttachments($attachment)>

    Rozbali prilohy zpravy (tar zakodovany base64) do noveho soukromeho adresare (prava 0700)
    a vrati (objekt adresare, cesty k souborum). Adresar i s obsahem zanikne, jakmile zanikne
    vraceny objekt (File::Temp). Kazdy soubor lezi ve vlastnim podadresari pod svym nazvem bez
    cesty, takze se prilohy stejneho nazvu neprepisuji a clen archivu nemuze zapsat jinam
    (../, absolutni cesta, odkazy). Soubory zapisuje sama (triargumentovy open), ne Archive::Tar.
    Prazdny nebo poskozeny archiv = die.

=cut

sub _extractAttachments {
    my ($self, $attachment) = @_;

    local $Archive::Tar::WARN = 0;    # chyby archivu hlasime sami (vyjimkou), ne vypisem na STDERR

    my $data = decode_base64($attachment);
    open(my $zip, '<', \$data) or die "attachment: $!\n";
    binmode($zip);
    my $tar = Archive::Tar->new($zip);
    close($zip);
    die "not a tar archive" . (Archive::Tar->error() ? " (" . Archive::Tar->error() . ")" : "") . "\n" unless ($tar);

    my $tmpdir = File::Temp->newdir('pwe-mail-XXXXXXXXXX', DIR => $self->_tmpDir(), CLEANUP => 1);
    chmod(0700, "$tmpdir");

    my @files;
    my $index = 0;

    foreach my $member ($tar->get_files()) {

        next unless ($member->is_file);

        my $name = $member->full_path;
        $name =~ s/.*\///s;
        $name =~ s/[\x00-\x1f\x7f]/_/g;
        $name = substr($name, -200) if (length($name) > 200);
        next if ($name eq '' or $name eq '.' or $name eq '..');

        my $dir = "$tmpdir/" . $index++;
        mkdir($dir, 0700) or die "$dir: $!\n";

        my $path = "$dir/$name";
        open(my $out, '>', $path) or die "$path: $!\n";
        binmode($out);
        print $out $member->get_content;
        close($out) or die "$path: $!\n";

        push(@files, $path);
    }

    return ($tmpdir, @files);
}

=head2 B<[Public] addEmailToQueue(%HASH)>

    Prida novy e-mail do fronty (radek tabulky mailqueue se stavem 'N', entita MailQueue).
    Vraci 1 pri uspechu, undef pri chybe (napr. neplatna adresa - entita validuje kazdou adresu
    seznamu ve vsech adresnich polich; zmeny se odrollbackuji). Vice adres oddeluj carkou; adresa je
    "adresa" nebo "Jmeno <adresa>", jmeno obsahujici carku patri do uvozovek ("Novak, Jan" <jan@example.cz>).
    Odeslani provede az sendAllEmail.

    $EMAIL->addEmailToQueue(
        to      => 'to@email.com',
        from    => 'from@email.com',
        subject => "Subject",
        text    => "Content-Type: text/plain; charset=UTF-8\n\nTEXT",

        # Nepovinne hodnoty
        textalt     => "Content-Type: text/plain; charset=UTF-8\n\nALTERNATIVNI TELO",   # sloupec textalt
        cc          => 'cc@email.com',
        bcc         => 'bcc@email.com',
        replyto     => 'replyto@email.com',
        returnpath  => 'returnpath@email.com',
        errorto     => 'errorto@email.com',
        attachments => [ '/path/filename1.txt', '/path/filename2.txt' ],
        started     => '2003-09-13 13:13:13',    # odeslat nejdrive v tento cas, def NOW()
    );

    Predmet (subject) je jeden radek - znaky konce radku se nahradi mezerou, hodnota z formulare
    tak do zpravy nevlozi dalsi hlavicky. Telo (text) se posila tak, jak je, hned za hlavicky
    e-mailu - musi proto zacinat vlastni MIME hlavickou (Content-Type) a prazdnym radkem; hlavicky
    tela nesmi obsahovat hodnoty od uzivatele. Soubory z attachments se zabali do tar
    archivu (pod nazvem souboru bez cesty) a ulozi do sloupce attachment; neexistujici soubor se jen
    zaloguje a preskoci. Alternativni telo (textalt) se uklada do sloupce textalt a sendAllEmail ho
    posila jako druhou cast tela (setBody) pred hlavnim textem.

=cut

sub addEmailToQueue {
    my ($self, %values) = @_;

    my $MAILQ = $ENTITIES->createEntityObject('MailQueue');

    my $subject = $values{'subject'};
    $subject =~ s/[\r\n]+[ \t]*/ /g if (defined($subject));

    $MAILQ->mailfrom($values{'from'});
    $MAILQ->mailto($values{'to'});
    $MAILQ->subject($subject);
    $MAILQ->text($values{'text'});
    $MAILQ->textalt($values{'textalt'});
    $MAILQ->replyto($values{'replyto'});
    $MAILQ->cc($values{'cc'});
    $MAILQ->bcc($values{'bcc'});
    $MAILQ->returnpath($values{'returnpath'});
    $MAILQ->errorto($values{'errorto'});
    
    ($values{'started'} ? $MAILQ->started($values{'started'}) : $MAILQ->started(\'NOW()'));

    if (ref($values{'attachments'}) eq 'ARRAY') {

        my $tar   = Archive::Tar->new;
        my $count = 0;
        foreach my $file (@{$values{'attachments'}}) {

            # Soubor cteme sami triargumentovym open: Archive::Tar::add_files otevira soubor
            # dvouargumentove a nazev koncici znakem | by spustil prikaz.
            my $data = $self->_readFile($file);
            unless (defined($data)) {
                $LOG->error("File '" . (defined($file) ? $file : '') . "' not exist!");
                next;
            }
            (my $name = $file) =~ s/.*\///s;
            $count++ if ($tar->add_data($name, $data));
        }

        # prazdny archiv se neuklada (pri odesilani by ho nebylo mozne nacist)
        $MAILQ->attachment($tar->write) if ($count);
    }
    
    $MAILQ->flush;
    $MAILQ->logit;
    
    if ($MAILQ->error) {
        $MAILQ->rollback;
        return undef;
    } else {
        $MAILQ->commit;
        $LOG->info("ADD email to queue from:" . (defined($values{'from'}) ? $values{'from'} : '') . " to:" . (defined($values{'to'}) ? $values{'to'} : ''));
        return 1;
    }
}

=head2 B<[Private] _readFile($file)>

    Vraci obsah souboru $file (binarne), nebo undef, pokud soubor neexistuje nebo nejde cist.

=cut

sub _readFile {
    my ($self, $file) = @_;
    return undef unless (defined($file) and -f $file);
    open(my $fh, '<', $file) or return undef;
    binmode($fh);
    local $/ = undef;
    my $data = <$fh>;
    close($fh);
    return (defined($data) ? $data : '');
}

=head2 B<[Public] updateSendResult($mid,$result)>

    Prepne stav e-mailu ve fronte: nacte entitu MailQueue podle $mid (sloupec mid v tabulce
    mailqueue), nastavi sendstatus na $result, zaloguje a commitne; pri chybe (napr. neplatny
    stav - entita povoluje jen Y/N/E) udela rollback. Vraci 1 pri uspechu, undef pri chybe nebo
    kdyz radek s $mid neexistuje (nic se pak nezapisuje).

    Stavy ($result):
    Y = e-mail byl serverem prijat a povazuje se za odeslany,
    E = e-mail se nepodarilo odeslat a byl vyrazen z fronty,
    N = e-mail je novy, jeste nebyl odeslan (ceka ve fronte).

=cut

sub updateSendResult {
    my ($self, $mid, $result) = @_;

    my $EMAIL = $ENTITIES->createEntityObject('MailQueue', $mid);

    # neexistujici radek: prazdna entita by pri flush zalozila novy (prazdny) radek
    unless (defined($EMAIL) and defined($EMAIL->mid)) {
        $LOG->error("mailqueue: zaznam mid:" . (defined($mid) ? $mid : '') . " neexistuje, stav '$result' se neuklada");
        return undef;
    }

    $EMAIL->sendstatus($result);
    $EMAIL->flush;
    $EMAIL->logit;

    if ($EMAIL->error) {
        $EMAIL->rollback;
        return undef;
    } else {
        $EMAIL->commit;
        return 1;
    }
}

=head2 B<[Private] sendErrorEmail($error)>

    Posle administratorovi (conf web.email_admin, jako odesilatel i prijemce; predmet z conf
    web.email_subtitle) report o e-mailech, ktere se po stanovenou dobu nepodarilo odeslat
    a byly vyrazeny z fronty (stav 'E'). Text obsahuje seznam mid/prijemce a SQL prikazy,
    kterymi lze e-maily vratit zpet do fronty. Report se zaradi opet pres addEmailToQueue,
    odejde tedy az pri pristim sendAllEmail.

    $error = {
        mid => 'prijemce@email.com',
        ....
    };

=cut

sub sendErrorEmail {
    my ($self, $error) = @_;

    my $from = $CONF->getValue("web", "email_admin",    "root\@localhost");
    my $to   = $CONF->getValue("web", "email_admin",    "root\@localhost");
    my $sub  = $CONF->getValue("web", "email_subtitle", "Pwe error Report") . " : Seznam emailu ktere se po nekolika pokusech nepodarilo odeslat!";

    my $text = "\nTyto emaily nebylo mozne odeslat, jsou vyrazeny z fronty.\n";

    $text .= "=========================================================\n\n";

    foreach my $id (sort keys %{$error}) {
        my $email = (defined($error->{$id}) ? $error->{$id} : '');
        $email =~ s/[\r\n]+/ /g;
        $text .= "id: $id to: $email\n";
    }

    $text .= "\nTimto prikaze vratis emaily zpet do fronty\n";
    $text .= "==========================================\n\n";

    foreach my $id (sort keys %{$error}) {
        next unless ($id =~ /\A\d+\z/);
        $text .= "UPDATE mailqueue SET sendstatus = 'N', started = NOW() WHERE mid = $id;\n";
    }

    $self->addEmailToQueue(to => $to, from => $from, subject => $sub, text => $text);
}

=head2 B<[Private] getValue($key,$def)>

    Vraci hodnotu atributu $key z objektu sluzby (napr. timeout_for_result_E). Pokud atribut
    neexistuje nebo ma prazdnou hodnotu (false), vraci $def.

=cut

sub getValue {
    my ($self, $key, $def) = @_;
    return $def unless (exists($self->{$key}));
    return $def unless ($self->{$key});
    return $self->{$key};
}

=head2 B<[Private] KOMODO()>

    Mrtvy kod pro IDE (Komodo/VS Code), aby umelo doplnit typy globalnich promennych.
    Nikdy se nevola - prvni prikaz je return.

=cut

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
    require Libs::Config;
    require Libs::Log;
    require Libs::Validate;
    require Libs::MyDBI;
    require Libs::User;
    require Libs::Web;
    require Libs::Entities;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $USER     = new Libs::User;
    $WEB      = new Libs::Web;
    $ENTITIES = new Libs::Entities;
}

1;
