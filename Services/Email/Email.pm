package Services::Email::Email;

=head1 NAME

Services::Email::Email - e-mail ze sablony, fronta odchozich e-mailu (tabulka mailqueue nebo soubory) a odesilani pres SMTP

=cut

use strict;
use Libs::Send;
use MIME::Base64;
use MIME::QuotedPrint ();
use Archive::Tar;
use File::Spec;
use File::Temp;
use File::Path qw(make_path);
use Fcntl qw(:DEFAULT);
use Errno qw(ENOENT EINTR EINVAL);
use IO::Handle ();
use POSIX      ();
use Time::HiRes ();

=head1 DESCRIPTION

    Sluzba zaradi e-mail do fronty (sendTemplate, addEmailToQueue) a fronta se odesila davkove
    pres SMTP servery z conf pwe.smtp_servers (sendAllEmail, typicky z cronu):

    $EMAIL->sendTemplate(
        to       => $order->{'email'},
        template => "Pages/objednavka/email_confirm.html",
        vars     => { order => $order },
        lang     => $order->{'lang'},
        subject  => 'email_subject_confirm',
    );

    Uloziste fronty (conf email.storage):

    db   - tabulka mailqueue v databazi db1 (entita MailQueue), spolecna pro vsechny kontejnery.
    file - jeden soubor na zpravu v adresari email.dir (vychozi sessions/mailqueue/), pro web
           bez databaze. Adresar smi sdilet vice procesu i kontejneru - zpravu si odesilatel
           pred odeslanim privlastni prejmenovanim souboru, takze neodejde dvakrat.

    Bez klice email.storage plati db pro web s databazi db1 a file pro web bez ni.

    Fronta v souborech: <adresar>/tmp (rozepsane zpravy), new (cekajici), work (prave odesilane)
    a failed (vyrazene); adresare maji prava 0700, soubory 0600. Zprava se zapise do tmp
    a prejmenuje do new - ctenar nikdy nevidi rozepsany soubor. Nazev souboru urcuje sluzba:
    <poradi>-<cas started>-<pocet neuspesnych pokusu>-<nahodne id>.msg. Poradi je cas zarazeni
    nebo posledniho pokusu v mikrosekundach: nove zpravy jdou od nejstarsi a zprava, kterou se
    nepodarilo odeslat, se zaradi za ne - s volbou limit tak nezdrzi ostatni.

    Limity (conf email.*): max_bytes (nejvetsi soubor zpravy vcetne priloh, 10485760), max_files
    (nejvyssi pocet cekajicich zprav, 10000), claim_timeout (po kolika sekundach se zprava
    odesilatele, ktery skoncil bez vysledku, vrati do fronty, 900) a failed_days (kolik dni
    zustavaji vyrazene zpravy v adresari failed, 30; 0 = nemazat). Prekroceni limitu a selhani
    uloziste (adresar nejde zalozit, plny disk) je v logu jako chyba, zprava se nezaradi
    a metoda vraci undef - kvuli ulozisti v souborech zadna metoda neskonci vyjimkou.

    Odesilatel pro sendTemplate: conf email.from, jinak web.email_from, web.company_email,
    web.email_admin; adresa pro odpoved: conf email.replyto.

=cut

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

# Cas fronty v souborech v sekundach od 1970; undef = hodiny systemu. Nastavuji ho jen testy.
our $NOW;

# Zacatek souboru zpravy ve fronte: znacka a verze tvaru souboru.
my $MAGIC = 'PWEMAIL1';

# Pole zpravy v souboru fronty - stejna jako sloupce tabulky mailqueue.
my @FILE_FIELDS = qw(from to cc bcc replyto returnpath errorto subject text textalt attachment);

# Nazev souboru zpravy: <poradi v mikrosekundach>-<cas started>-<pocet neuspesnych pokusu>-<id>.msg
my $FILE_NAME = qr/(?<order>[0-9]{17})-(?<ready>[0-9]{11})-(?<tries>[0-9]{4})-(?<id>[0-9a-f]{24})\.msg/;

# Podadresare fronty v souborech.
my @FILE_DIRS = qw(tmp new work failed);

# Konec predmetu reportu o vyrazenych e-mailech (za conf web.email_subtitle); podle nej se report pozna ve fronte.
my $REPORT_SUBJECT = " : Seznam emailu ktere se po nekolika pokusech nepodarilo odeslat!";

# Volby metody sendTemplate.
my %TEMPLATE_OPTIONS = map { $_ => 1 } qw(to cc bcc from replyto returnpath errorto template template_text vars lang page
    subject subject_text subject_vars attachments started);

# Pojmenovane znakove entity HTML, ktere prevod na text zna (hodnota = bajty UTF-8).
my %HTML_ENTITY = (
    'amp'    => '&',
    'lt'     => '<',
    'gt'     => '>',
    'quot'   => '"',
    'apos'   => "'",
    'nbsp'   => ' ',
    'copy'   => "\xc2\xa9",
    'reg'    => "\xc2\xae",
    'deg'    => "\xc2\xb0",
    'sect'   => "\xc2\xa7",
    'laquo'  => "\xc2\xab",
    'raquo'  => "\xc2\xbb",
    'middot' => "\xc2\xb7",
    'times'  => "\xc3\x97",
    'ndash'  => "\xe2\x80\x93",
    'mdash'  => "\xe2\x80\x94",
    'lsquo'  => "\xe2\x80\x98",
    'rsquo'  => "\xe2\x80\x99",
    'sbquo'  => "\xe2\x80\x9a",
    'ldquo'  => "\xe2\x80\x9c",
    'rdquo'  => "\xe2\x80\x9d",
    'bdquo'  => "\xe2\x80\x9e",
    'bull'   => "\xe2\x80\xa2",
    'hellip' => "\xe2\x80\xa6",
    'euro'   => "\xe2\x82\xac",
    'trade'  => "\xe2\x84\xa2",
);

=head2 B<[Public] new($conf,$log,$validate,$dbi,$entities,$user,$web)>

    Sluzba e-mailove fronty: sendTemplate a addEmailToQueue ukladaji zpravy do fronty (tabulka
    mailqueue pres entitu MailQueue, nebo soubory - viz DESCRIPTION), sendAllEmail je odesila
    pres SMTP servery z conf pwe.smtp_servers (vola se typicky z cronu).
    Po 3 dnech neuspesnych pokusu se zprava vyradi (stav 'E') a administrator dostane report;
    zprava, kterou odeslat nejde nikdy (neplatna adresa, poskozena priloha), se vyradi hned.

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
        'last_order'           => 0,                    # posledni poradi pridelene timto procesem (fronta v souborech)
        'noticed'              => {},                   # cas posledni chyby konfigurace podle druhu (aby se log nezahltil)
    };

    bless $self, $class;
    return $self;
}

=head2 B<[Public] sendTemplate(%opt)>

    Vyrenderuje e-mail ze sablony Template Toolkitu a zaradi ho do fronty (addEmailToQueue).
    Vraci 1 pri uspechu, undef pri chybe (duvod je v logu; nic se nezaradi). Nikdy neskonci
    vyjimkou.

    my $ok = $EMAIL->sendTemplate(
        to       => $adresa,                               # adresa, seznam oddeleny carkou, nebo odkaz na pole adres
        template => "Pages/objednavka/email_confirm.html", # sablona tela (HTML), cesta od korene webu nebo enginu
        subject  => 'email_subject_confirm',               # klic textu v resource bundlu (rb.email_subject_confirm) ...
        # subject_text => "Objednavka 123",                # ... nebo predmet zadany primo (prave jedna z obou voleb)

        # Nepovinne hodnoty
        vars          => { order => $order },              # promenne sablony
        lang          => $order->{'lang'},                 # jazyk textu, vychozi = jazyk requestu
        subject_vars  => { cislo => $order->{'id'} },      # hodnoty mist %{nazev} v textu predmetu
        page          => 'objednavka',                     # stranka, jejiz texty (rb) sablona a predmet dostanou
        template_text => "Pages/objednavka/email_confirm.txt.tmpl",   # sablona textove casti
        from          => 'obchod@example.cz',              # vychozi conf email.from, web.email_from, web.company_email, web.email_admin
        replyto       => 'podpora@example.cz',             # vychozi conf email.replyto
        cc => ..., bcc => ..., returnpath => ..., errorto => ..., attachments => [...], started => ...,   # jako addEmailToQueue
    );

    Jazyk: sablona i predmet se vyhodnoti s texty jazyka lang (s navratem k vychozimu jazyku
    webu) - promenna use_language, seznam rb_list, filtry number, money a date i pwe.rb se ridi
    timto jazykem. Jazyk requestu se po dobu renderu jen docasne prepne a po navratu z metody
    je stejny jako pred ni (i po chybe); do opts ani session se nezapise. Jazyk, ktery neni
    v conf http.languages, nahradi vychozi jazyk webu (varovani v logu).

    Texty: bez volby page dostane sablona z adresare Pages/<X>/ texty stranky X (jeji entity,
    sluzby, vzhled a Pages/<X>/rb*.tmpl), jina sablona texty stranky requestu. Sablona si je
    nacte obvyklym radkem [% PROCESS templates/resource_bundle.tmpl %].

    Predmet je vzdy jeden radek: znaky konce radku se nahradi mezerou a ostatni ridici znaky
    odstrani, at prisly z textu, nebo z hodnot subject_vars. Chybejici klic textu je chyba.

    Adresy: kazda adresa je "adresa" nebo "Jmeno <adresa>" (jmeno s carkou v uvozovkach) a musi
    projit stejnou kontrolou jako v entite MailQueue - hodnota s ridicim znakem (CR, LF),
    s vice zavorkami <> nebo s neplatnou adresou e-mail nezaradi. to, cc a bcc jsou seznamy,
    from, replyto, returnpath a errorto prave jedna adresa.

    Telo: HTML ze sablony a textova cast pro klienty bez HTML (multipart/alternative, obe casti
    UTF-8 v quoted-printable). Textova cast je sablona template_text, bez ni soubor se stejnym
    nazvem a priponou .txt.tmpl (email_confirm.html -> email_confirm.txt.tmpl), a kdyz
    neexistuje, text odvozeny z HTML (odstavce, radky tabulek, odkazy jako "text (adresa)").
    Sablona, ktera nevrati zadny text (chyba sablony je v logu), e-mail nezaradi.

    Sablona nedostava token proti CSRF ani id session (promenne csrf_token a cookie_id jsou
    prazdne). Do logu se pise nazev sablony a adresy, nikdy telo ani promenne sablony.

=cut

sub sendTemplate {
    my ($self, %opt) = @_;

    my $done = eval {
        local $SIG{__DIE__} = 'DEFAULT';
        $self->_sendTemplate(\%opt);
    };
    if ($@) {
        my $failure = $@;
        $failure =~ s/\s+\z//;
        return $self->_templateError("vyjimka: " . $LOG->mask(undef, $failure));
    }
    return $done;
}

=head2 B<[Private] _sendTemplate($opt)>

    Telo metody sendTemplate ($opt = odkaz na hash voleb): overi volby a adresy, vyrenderuje
    predmet a telo v jazyce e-mailu a zaradi zpravu. Vraci 1, nebo undef po zapsani chyby do logu.

=cut

sub _sendTemplate {
    my ($self, $opt) = @_;

    my @unknown = grep { !$TEMPLATE_OPTIONS{$_} } sort keys %{$opt};
    return $self->_templateError("neznama volba: " . join(', ', map { $LOG->mask(undef, $_) } @unknown)) if (@unknown);

    return $self->_templateError("sluzba nema objekt uzivatele a vzhledu (vola se mimo engine)")
      unless (UNIVERSAL::isa($USER, 'HASH') and ref($WEB) and $WEB->can('genTmpl') and $WEB->can('rb'));

    # SABLONY
    my $template = $opt->{'template'};
    return $self->_templateError("volba template musi byt cesta k existujici sablone *.html nebo *.tmpl: " . $LOG->mask(undef, $template))
      unless ($self->_templateFile($template));

    my $template_text = $opt->{'template_text'};
    if (defined($template_text)) {
        return $self->_templateError("volba template_text musi byt cesta k existujici sablone *.html nebo *.tmpl: " . $LOG->mask(undef, $template_text))
          unless ($self->_templateFile($template_text));
    } else {
        (my $auto = $template) =~ s/\.(?:html|tmpl)\z/.txt.tmpl/;
        $template_text = $auto if ($self->_templateFile($auto));
    }

    my $vars = (defined($opt->{'vars'}) ? $opt->{'vars'} : {});
    return $self->_templateError("volba vars musi byt odkaz na hash promennych sablony") unless (ref($vars) eq 'HASH');

    my $subject_vars = (defined($opt->{'subject_vars'}) ? $opt->{'subject_vars'} : {});
    return $self->_templateError("volba subject_vars musi byt odkaz na hash") unless (ref($subject_vars) eq 'HASH');

    my $has_key  = $self->_given($opt->{'subject'});
    my $has_text = $self->_given($opt->{'subject_text'});
    return $self->_templateError("predmet urcuje prave jedna z voleb subject (klic textu) a subject_text (text)")
      unless (($has_key xor $has_text) and !ref($opt->{'subject'}) and !ref($opt->{'subject_text'}));
    return $self->_templateError("volba subject musi byt klic textu v resource bundlu: " . $LOG->mask(undef, $opt->{'subject'}))
      if ($has_key and $opt->{'subject'} !~ /\A[A-Za-z0-9_]+(?:\.[A-Za-z0-9_]+)*\z/);

    # ADRESY: seznamy prijemcu a jednotlive adresy
    my %mail;
    foreach my $field (qw(to cc bcc)) {
        next unless ($self->_given($opt->{$field}));
        my $list = $self->_addresses($opt->{$field});
        return $self->_templateError("neplatna adresa ve volbe $field: " . $self->_logAddress($opt->{$field})) unless ($list);
        $mail{$field} = join(', ', @{$list});
    }
    return $self->_templateError("chybi prijemce (volba to)") unless (defined($mail{'to'}));

    my %single = (
        'from'       => ($self->_given($opt->{'from'})    ? $opt->{'from'}    : $self->_defaultFrom()),
        'replyto'    => ($self->_given($opt->{'replyto'}) ? $opt->{'replyto'} : $CONF->getValue("email", "replyto", undef)),
        'returnpath' => $opt->{'returnpath'},
        'errorto'    => $opt->{'errorto'},
    );
    foreach my $field (qw(from replyto returnpath errorto)) {
        next unless ($self->_given($single{$field}));
        my $list = (ref($single{$field}) ? undef : $self->_addresses($single{$field}));
        return $self->_templateError("volba $field musi byt jedna platna adresa: " . $self->_logAddress($single{$field})) unless ($list and @{$list} == 1);
        $mail{$field} = $list->[0];
    }
    return $self->_templateError("chybi odesilatel (volba from, conf email.from, web.email_from nebo web.email_admin)") unless (defined($mail{'from'}));

    # JAZYK A STRANKA TEXTU
    my $lang = $self->_templateLanguage($opt->{'lang'});
    my $page = $self->_templatePage($template, $opt->{'page'});
    return $self->_templateError("volba page musi byt nazev stranky: " . $LOG->mask(undef, $opt->{'page'})) unless (defined($page));

    # RENDER: jazyk a stranka requestu se prepnou jen uvnitr bloku (local je vrati i po vyjimce)
    my ($subject, $html, $text);
    {
        local $USER->{'language'} = $lang;
        local $USER->{'page'}     = $page;

        $subject = ($has_text ? $opt->{'subject_text'} : $self->_subjectText($opt->{'subject'}, $subject_vars));
        if (defined($subject)) {
            $html = $WEB->genTmpl($template,      'csrf_token' => '', 'cookie_id' => '', %{$vars});
            $text = $WEB->genTmpl($template_text, 'csrf_token' => '', 'cookie_id' => '', %{$vars}) if (defined($template_text));
        }
    }

    return $self->_templateError("text predmetu '$opt->{'subject'}' neni v resource bundlu stranky '$page' (jazyk $lang)") unless (defined($subject));

    $subject = $self->_oneLine($subject);
    return $self->_templateError("predmet je prazdny (sablona $template)") unless (length($subject));

    $html = $self->_body($html);
    return $self->_templateError("sablona $template nevratila zadny text") unless (length($html));

    if (defined($template_text)) {
        $text = $self->_body($text);
        return $self->_templateError("sablona $template_text nevratila zadny text") unless (length($text));
    } else {
        $text = $self->_htmlToText($html);
    }

    # textova cast je alternativni telo (prvni cast multipart/alternative), HTML hlavni
    $mail{'subject'} = $subject;
    $mail{'text'}    = $self->_mimePart('text/html', $html);
    $mail{'textalt'} = $self->_mimePart('text/plain', $text) if (length($text));

    $mail{'attachments'} = $opt->{'attachments'} if (defined($opt->{'attachments'}));
    $mail{'started'}     = $opt->{'started'}     if ($opt->{'started'});

    return ($self->addEmailToQueue(%mail) ? 1 : undef);
}

=head2 B<[Private] _templateError($text)>

    Zapise do logu chybu metody sendTemplate a vrati undef.

=cut

sub _templateError {
    my ($self, $text) = @_;
    $LOG->error("Email: sendTemplate: $text");
    return undef;
}

=head2 B<[Private] _given($value)>

    Vraci 1, kdyz je hodnota volby zadana: neprazdny retezec nebo neprazdne pole.

=cut

sub _given {
    my ($self, $value) = @_;
    return 0 unless (defined($value));
    return (scalar(@{$value}) ? 1 : 0) if (ref($value) eq 'ARRAY');
    return (length($value) ? 1 : 0);
}

=head2 B<[Private] _templateFile($path)>

    Vraci 1, kdyz je $path cesta k existujici sablone: relativni od korene webu nebo enginu,
    jen z pismen, cislic a znaku _ . / -, bez "..", s priponou .html nebo .tmpl. Jiny retezec by
    genTmpl vyhodnotil jako text sablony - proto se sem nedostane.

=cut

sub _templateFile {
    my ($self, $path) = @_;
    return 0 unless (defined($path) and !ref($path));
    return 0 unless ($path =~ /\A[A-Za-z0-9_][A-Za-z0-9_.\/-]*\.(?:html|tmpl)\z/ and index($path, '..') < 0);
    return (defined($CONF->resolveFile($path)) ? 1 : 0);
}

=head2 B<[Private] _templateLanguage($lang)>

    Vraci jazyk e-mailu: $lang, kdyz je v conf http.languages; bez $lang jazyk requestu. Jiny
    jazyk zapise do logu jako varovani a vrati vychozi jazyk webu.

=cut

sub _templateLanguage {
    my ($self, $lang) = @_;

    my $current = $USER->getValue("language", undef, "CZE");
    return $current unless (defined($lang) and (ref($lang) or length($lang)));
    return $lang if (!ref($lang) and defined($VALIDATE->is_language($lang)));

    my $default = @{$CONF->getValue("http", "languages", [])}[0];
    $default = $current unless (defined($default));
    $LOG->warning("Email: sendTemplate: jazyk " . $LOG->mask(undef, "$lang") . " neni v conf http.languages - pouzit vychozi jazyk $default");
    return $default;
}

=head2 B<[Private] _templatePage($template,$page)>

    Vraci stranku, jejiz texty (resource bundle) e-mail dostane: volbu $page (nazev stranky;
    neplatny nazev vraci undef), bez ni stranku X pro sablonu z adresare Pages/<X>/, ktera ma
    zaregistrovane texty, jinak stranku requestu.

=cut

sub _templatePage {
    my ($self, $template, $page) = @_;

    if (defined($page) and (ref($page) or length($page))) {
        return ((!ref($page) and $page =~ /\A[A-Za-z][A-Za-z0-9_]*\z/) ? $page : undef);
    }

    my $dir = $CONF->getValue("pwe", "pages_dir", "Pages/");
    if ($WEB->can('getResourceBundleList') and $template =~ /\A\Q$dir\E([A-Za-z][A-Za-z0-9_]*)\//) {
        my $owner   = $1;
        my $default = @{$CONF->getValue("http", "languages", [])}[0];
        return $owner if (@{$WEB->getResourceBundleList($owner, $default)});
    }

    return $USER->getValue("page", undef, "default");
}

=head2 B<[Private] _subjectText($key,$vars)>

    Vraci text predmetu z resource bundlu aktivni stranky v jazyce requestu ($WEB->rb) s misty
    %{nazev} nahrazenymi hodnotami $vars, nebo undef, kdyz klic chybi nebo neni text.

=cut

sub _subjectText {
    my ($self, $key, $vars) = @_;
    my $text = $WEB->rb($key, $vars);
    return undef if (!defined($text) or ref($text) or $text eq "[$key]");
    return $text;
}

=head2 B<[Private] _defaultFrom()>

    Vraci odesilatele z konfigurace: email.from, jinak web.email_from, web.company_email,
    web.email_admin; undef, kdyz neni nastaveny zadny.

=cut

sub _defaultFrom {
    my $self = shift;
    foreach my $where (['email', 'from'], ['web', 'email_from'], ['web', 'company_email'], ['web', 'email_admin']) {
        my $value = $CONF->getValue($where->[0], $where->[1], undef);
        return $value if (defined($value) and !ref($value) and length($value));
    }
    return undef;
}

=head2 B<[Private] _logAddress($value)>

    Vraci adresu nebo seznam adres v podobe pro log: jeden radek, nejvys 120 znaku.

=cut

sub _logAddress {
    my ($self, $value) = @_;
    my $text = ((ref($value) eq 'ARRAY') ? join(', ', map { (defined($_) and !ref($_)) ? $_ : '?' } @{$value}) : (ref($value) ? '?' : $value));
    return $LOG->mask(undef, $text);
}

=head2 B<[Private] _addresses($value)>

    Overi adresu, seznam adres oddeleny carkou nebo pole takovych hodnot a vrati odkaz na pole
    jednotlivych adres. Prazdna hodnota nebo jedina neplatna adresa vraci undef.

=cut

sub _addresses {
    my ($self, $value) = @_;

    my @out;
    foreach my $item ((ref($value) eq 'ARRAY') ? @{$value} : ($value)) {
        return undef unless (defined($item) and !ref($item) and length($item));
        foreach my $address ($self->_splitList($item)) {
            return undef unless ($self->_validAddress($address));
            push(@out, $address);
        }
    }
    return (@out ? \@out : undef);
}

=head2 B<[Private] _splitList($list)>

    Rozdeli seznam adres oddelenych carkou; carka uvnitr uvozovek ("Novak, Jan" <jan@example.cz>)
    seznam nedeli. Vraci pole adres bez okolnich mezer (prazdne polozky zustavaji - jsou neplatne).
    Stejne pravidlo ma entita MailQueue a Libs::Send::splitAddressList.

=cut

sub _splitList {
    my ($self, $list) = @_;

    my @out;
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

    return @out;
}

=head2 B<[Private] _validAddress($address)>

    Vraci 1 pro jednu platnou adresu ve tvaru "adresa" nebo "Jmeno <adresa>": nejvys 512 bajtu,
    bez ridicich znaku, nejvys jedna dvojice zavorek <>, za zavorkou uz nic, ve jmenu mimo uvozovky
    zadny zavinac ani nesparovana uvozovka a adresa, ktera projde $VALIDATE->is_email. Jinak 0.

=cut

sub _validAddress {
    my ($self, $address) = @_;

    return 0 unless (defined($address) and !ref($address) and length($address) and length($address) <= 512);
    return 0 if ($address =~ /[\x00-\x1f\x7f]/);

    my $addr = $address;

    if ($address =~ /[<>]/) {
        return 0 unless ($address =~ /\A([^<>]*)<([^<>]*)>\z/);
        my $phrase = $1;
        $addr = $2;

        # ve jmenu mimo uvozovky nesmi byt zavinac (jinak je to seznam adres) ani nesparovana uvozovka
        $phrase =~ s/"(?:[^"\\]|\\.)*"//g;
        return 0 if ($phrase =~ /[\@"]/);
    }

    return ($VALIDATE->is_email($addr) ? 1 : 0);
}

=head2 B<[Private] _bytes($text)>

    Vraci retezec jako bajty v UTF-8. Bajtovy retezec vraci beze zmeny; znakovy retezec Perlu
    zakoduje - krome bajtu platneho UTF-8, ktere priznak znakoveho retezce jen ziskaly.

=cut

sub _bytes {
    my ($self, $text) = @_;

    return $text unless (defined($text) and utf8::is_utf8($text));

    my $bytes = $text;
    if (utf8::downgrade($bytes, 1)) {
        my $probe = $bytes;
        return $bytes if ($bytes !~ /[\x80-\xff]/ or utf8::decode($probe));
    }

    utf8::encode($text);
    return $text;
}

=head2 B<[Private] _oneLine($text)>

    Vraci text jako jeden radek hlavicky: bajty UTF-8, konce radku a tabulatory nahrazene
    mezerou, ostatni ridici znaky odstranene, bez okrajovych a zdvojenych mezer.

=cut

sub _oneLine {
    my ($self, $text) = @_;

    $text = $self->_bytes(defined($text) ? "$text" : '');
    $text =~ s/[\r\n\t\x0b\x0c]+/ /g;
    $text =~ s/[\x00-\x1f\x7f]//g;
    $text =~ s/ {2,}/ /g;
    $text =~ s/\A //;
    $text =~ s/ \z//;
    return $text;
}

=head2 B<[Private] _body($text)>

    Vraci vyrenderovane telo jako bajty UTF-8 s radky ukoncenymi LF a bez prazdnych radku na
    zacatku a konci; telo jen z bilych znaku (a undef) vraci jako prazdny retezec.

=cut

sub _body {
    my ($self, $text) = @_;

    $text = $self->_bytes((defined($text) and !ref($text)) ? $text : '');
    $text =~ s/\r\n?/\n/g;
    $text =~ s/\A(?:[ \t]*\n)+//;
    $text =~ s/[ \t\n]+\z//;
    return $text;
}

=head2 B<[Private] _mimePart($type,$body)>

    Vraci cast zpravy s vlastnimi MIME hlavickami: Content-Type $type v UTF-8 a telo v kodovani
    quoted-printable (radky nejvys 76 znaku, zadny bajt mimo ASCII).

=cut

sub _mimePart {
    my ($self, $type, $body) = @_;
    return "Content-Type: $type; charset=UTF-8\n" . "Content-Transfer-Encoding: quoted-printable\n\n" . MIME::QuotedPrint::encode_qp($body . "\n", "\n");
}

=head2 B<[Private] _htmlToText($html)>

    Prevede HTML na prosty text pro textovou cast e-mailu: vynecha head, style, script
    a komentare, odstavce, nadpisy a tabulky oddeli prazdnym radkem, radky tabulky, polozky seznamu
    a br novym radkem, odkaz zapise jako "text (adresa)", ostatni znacky odstrani a znakove
    entity prevede na znaky. Vraci bajty UTF-8 bez okrajovych bilych znaku.

=cut

sub _htmlToText {
    my ($self, $html) = @_;

    my $text = (defined($html) ? $html : '');

    $text =~ s/<!--.*?-->//gs;
    $text =~ s/<(head|style|script|title)\b[^>]*>.*?<\/\1\s*>//gis;

    # bile znaky zdroje nemaji v HTML vyznam; radky vznikaji az ze znacek
    $text =~ tr/\x01//d;
    $text =~ s/[ \t\r\n\x0b\x0c]+/ /g;

    $text =~ s/<a\b[^>]*?\bhref\s*=\s*(?:"([^"]*)"|'([^']*)')[^>]*>(.*?)<\/a\s*>/$self->_linkText((defined($1) ? $1 : $2), $3)/gise;

    # \x01 = zacatek noveho radku; vice takovych mist za sebou (</tr><tr>) da jediny konec radku
    $text =~ s/<br\b[^>]*>/\n/gi;
    $text =~ s/<li\b[^>]*>/\x01- /gi;
    $text =~ s/<\/(?:td|th)\s*>/ /gi;
    $text =~ s/<\/?(?:p|div|h[1-6]|table|ul|ol|blockquote|pre|hr)\b[^>]*>/\n\n/gi;
    $text =~ s/<\/?(?:tr|li|dt|dd)\b[^>]*>/\x01/gi;
    $text =~ s/<[^>]*>//g;

    $text =~ s/&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[A-Za-z][A-Za-z0-9]{1,10});/$self->_entity($1)/ge;

    $text =~ s/[ \t]*(?:\x01[ \t]*)+/\n/g;
    $text =~ s/[ \t]+/ /g;
    $text =~ s/ ?\n ?/\n/g;
    $text =~ s/\n{3,}/\n\n/g;
    $text =~ s/\A[ \n]+//;
    $text =~ s/[ \n]+\z//;
    return $text;
}

=head2 B<[Private] _linkText($href,$inner)>

    Vraci text odkazu pro prevod HTML na text: "text (adresa)" pro adresu http, https a mailto,
    jen adresu, kdyz je text prazdny nebo stejny, a jen text pro ostatni odkazy (kotva, javascript).

=cut

sub _linkText {
    my ($self, $href, $inner) = @_;

    $inner = '' unless (defined($inner));
    (my $label = $inner) =~ s/<[^>]*>//g;
    $label =~ s/\A +//;
    $label =~ s/ +\z//;

    $href = '' unless (defined($href));
    $href =~ s/\A +//;
    $href =~ s/ +\z//;

    return $inner unless ($href =~ /\A(?:https?:\/\/|mailto:)/i);

    (my $target = $href) =~ s/\Amailto://i;
    return $target if (!length($label) or $label eq $target or $label eq $href);
    return "$inner ($target)";
}

=head2 B<[Private] _entity($name)>

    Vraci znak znakove entity HTML jako bajty UTF-8: $name je nazev (amp, nbsp, ...) nebo cislo
    (#233, #xE9). Neznamou entitu a cislo, ktere neni tisknutelny znak, vraci beze zmeny (&nazev;).

=cut

sub _entity {
    my ($self, $name) = @_;

    return $HTML_ENTITY{$name} if (exists($HTML_ENTITY{$name}));

    if ($name =~ /\A#(?:[xX]([0-9a-fA-F]+)|([0-9]+))\z/) {
        my $code = (defined($1) ? hex($1) : $2 + 0);
        return ' ' if ($code == 0xA0);
        if (($code >= 0x20 and $code < 0x7F) or ($code > 0xA0 and $code < 0xD800) or ($code > 0xDFFF and $code <= 0x10FFFF)) {
            my $char = chr($code);
            utf8::encode($char);
            return $char;
        }
    }

    return "&$name;";
}

=head2 B<[Private] _storage()>

    Vraci uloziste fronty: 'db' nebo 'file' z conf email.storage. Bez klice (nebo s prazdnou
    hodnotou) 'db' pro web s databazi db1 a 'file' pro web bez ni; neznamou hodnotu zapise do
    logu a rozhodne stejne.

=cut

sub _storage {
    my $self = shift;

    my $storage = $CONF->getValue("email", "storage", undef);
    if (defined($storage) and (ref($storage) or length($storage))) {
        return $storage if (!ref($storage) and ($storage eq 'db' or $storage eq 'file'));
        $self->_notice('storage', "Email: nezname uloziste v conf email.storage (ma byt db nebo file) - rozhoduje, jestli web ma databazi db1");
    }

    my $driver = eval {
        local $SIG{__DIE__} = 'DEFAULT';
        ((ref($DBI) and $DBI->can('getDbDriver')) ? $DBI->getDbDriver('db1') : undef);
    };
    return ((defined($driver) and $driver eq 'unknown_dbid_dbdriver') ? 'file' : 'db');
}

=head2 B<[Private] _notice($kind,$text)>

    Zapise chybu do logu nejvys jednou za 60 sekund pro dany druh (chyba konfigurace by se jinak
    psala s kazdym volanim sluzby).

=cut

sub _notice {
    my ($self, $kind, $text) = @_;

    my $now  = time();
    my $last = $self->{'noticed'}->{$kind};
    return if (defined($last) and ($now - $last) < 60 and ($now - $last) >= 0);
    $self->{'noticed'}->{$kind} = $now;
    $LOG->error($text);
    return;
}

=head2 B<[Private] _confInt($key,$default,$min)>

    Vraci cele cislo z conf email.$key; chybejici nebo neplatnou hodnotu (ne cislo, mensi nez
    $min) nahradi $default.

=cut

sub _confInt {
    my ($self, $key, $default, $min) = @_;
    my $value = $CONF->getValue("email", $key, undef);
    return $default unless (defined($value) and !ref($value) and $value =~ /\A[0-9]{1,12}\z/ and $value >= $min);
    return $value + 0;
}

=head2 B<[Public] sendAllEmail(%opt)>

    Pokusi se odeslat e-maily ve fronte, jejichz cas started uz nastal, a kazdy posle pres
    Libs::Send na SMTP servery z conf pwe.smtp_servers (seznam nazvu sekci conf,
    def ['smtp_primary']) - zkousi je postupne, dokud se odeslani nepodari. Server, se kterym se
    nepodarilo spojit, se do konce behu preskakuje. Nepovinna volba limit => N omezi pocet zprav
    jednoho behu.

    Prilohy (tar zakodovany base64) se pred odeslanim rozbali do soukromeho docasneho adresare
    (prava 0700, mimo adresare servirovane webem; viz _tmpDir) a po odeslani smazou. Kdyz je
    rozbalit nejde kvuli prostredi (zadny docasny adresar, plny disk), zprava zustava ve fronte.

    E-mail, ktery odeslat nejde nikdy (neplatna adresa, chybejici odesilatel/prijemce, poskozena
    priloha), se vyradi hned. Stejne tak e-mail, ktery kazdy nastaveny server odmitl natrvalo
    (odpoved 5xx na odesilatele, prijemce nebo obsah, viz Libs::Send::isPermanentError) - napr.
    neznamy adresat; conf email.soft_bounce => 1 takove odmitnuti bere jako docasne (ladeni
    nastaveni serveru). E-mail, ktery se nedari odeslat dele nez timeout_for_result_E (3 dny od
    started), se vyradi take. O vyrazenych e-mailech dostane administrator jeden souhrnny report
    s duvodem (sendErrorEmail); report, ktery sam nejde dorucit, se jen zaloguje. Chyba jedne
    zpravy neprerusi odesilani ostatnich.

    Fronta v databazi (email.storage db): zaznamy tabulky mailqueue se sendstatus 'N' v poradi
    casu posledniho pokusu (sloupec updated, u nove zpravy started) - zprava, kterou se nepodarilo
    odeslat, jde az za zpravy, ktere cekaji dele, a s volbou limit je nezdrzi. Odeslany e-mail
    dostane stav 'Y', vyrazeny 'E' (updateSendResult). Soubezne behy: metoda
    si bere zamek databazoveho spojeni "mailqueue" (sessionLock ovladace). Kdyz frontu prave
    odesila jiny proces, nic neposila a vraci 0 - prekryvajici se behy cronu tak neposlou stejnou
    zpravu dvakrat. Ovladac bez zamku spojeni = beh bez zamku.

    Fronta v souborech (email.storage file): viz _fileSendQueue - behy se neprekazi, kazdou
    zpravu odesila prave jeden z nich a selhani uloziste nekonci vyjimkou.

    Vola se typicky periodicky (cron). Vraci pocet odeslanych e-mailu.

=cut

sub sendAllEmail {
    my ($self, %opt) = @_;

    return $self->_fileSendAll(\%opt) if ($self->_storage() eq 'file');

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
        # web bez databaze db1: fronta se odesila bez zamku, jina chyba jde do logu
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

    Projde frontu v databazi a odesle zpravy (telo sendAllEmail po ziskani zamku). Vraci pocet
    odeslanych.

=cut

sub _sendQueue {
    my ($self, %opt) = @_;

    # TODO : Metoda nerozlisuje nedostupnost postovniho servru a docasne odmitnuti zpravy serverem.
    #        Pri dlouhodobem vypadku mailservru jsou validni emaily po 3 dnech vyrazeny (stav 'E').

    my $SQL    = undef;
    my $error  = undef;
    my $reason = {};
    my $sent   = 0;
    my %dead   = ();
    my $driver = $DBI->getDbDriver("db1") || "";
    my $limit  = " ORDER BY COALESCE(updated, started), mid" . ((defined($opt{'limit'}) and $opt{'limit'} =~ /\A[1-9]\d{0,8}\z/) ? " LIMIT " . int($opt{'limit'}) : "");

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
            if ($self->_isErrorReport(\%mail)) {
                $LOG->error("Error report email mid: $mid to '" . (defined($to) ? $to : '') . "' cannot be delivered - check conf web.email_admin");
                next;
            }
            $error->{$mid}  = $to;
            $reason->{$mid} = $mail{'failure'};
            $LOG->error("Send error report email to administrator. Error email is '" . (defined($to) ? $to : '') . "' mid: $mid");
            next;
        }

        # DOCASNA CHYBA: zprava se zaradi za ty, ktere cekaji dele
        $self->_deferRow($mid, $driver);
    }
    $SQL->finish;
    $self->sendErrorEmail($error, $reason) if (defined($error));

    return $sent;
}

=head2 B<[Private] _deferRow($mid,$driver)>

    Zapise cas neuspesneho pokusu o odeslani zpravy $mid fronty v databazi (sloupec updated =
    aktualni cas databaze; $driver je ovladac databaze db1). Fronta se cte v poradi tohoto casu.
    Chybu zapisu jen zaloguje - zprava zustava ve fronte.

=cut

sub _deferRow {
    my ($self, $mid, $driver) = @_;

    # v PostgreSQL je NOW() cas zacatku transakce, skutecny cas dava clock_timestamp()
    my $now = (($driver eq "postgres") ? "clock_timestamp()" : "NOW()");
    my $ok = eval {
        local $SIG{__DIE__} = 'DEFAULT';
        $DBI->update("db1", "mailqueue SET updated = $now WHERE mid = ? AND sendstatus = ?", [$mid, "N"]);
        $DBI->commit("db1");
        1;
    };
    unless ($ok) {
        my $failure = $@;
        $failure =~ s/\s+\z//;
        $LOG->error("mailqueue: cas pokusu zpravy mid:$mid se nepodarilo zapsat: $failure");
    }
    return;
}

=head2 B<[Private] _sendOne($mail,$dead)>

    Odesle jednu zpravu fronty ($mail = hash poli zpravy: mid, from, to, replyto, cc, bcc,
    returnpath, errorto, subject, text, textalt, attachment; u fronty v souborech navic file =
    cesta k privlastnenemu souboru). $dead je hashref nazvu SMTP serveru, se kterymi se v tomto
    behu nepodarilo spojit (preskakuji se a metoda ho doplnuje).
    Vraci 'sent' (odeslano a oznaceno jako odeslane), 'retry' (docasna chyba, zprava zustava
    ve fronte - i kdyz prilohy nejde rozbalit kvuli prostredi) nebo 'failed' (zpravu nejde
    odeslat nikdy: neplatna adresa, archiv priloh neni tar, trvale odmitnuti kazdym nastavenym
    serverem). Text posledni chyby uklada do $mail->{'failure'} (report administratorovi).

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

            # poskozeny archiv zpravu vyradi; chyba prostredi (docasny adresar, plny disk) je docasna
            if ($failure =~ /\Anot a tar archive/) {
                $LOG->error("Trying to send email to:$to id:$mid FAIL, msg:invalid attachment archive ($failure)");
                $mail->{'failure'} = "invalid attachment archive";
                return 'failed';
            }
            $LOG->error("Trying to send email to:$to id:$mid FAIL, msg:attachments cannot be unpacked ($failure)");
            return 'retry';
        }
    }

    my $state    = 'retry';
    my @servers  = @{$self->_smtpServers()};
    my $rejected = 0;    # servery, ktere zpravu odmitly natrvalo
    my $soft     = $self->_confInt('soft_bounce', 0, 0);

    foreach my $smtp_server (@servers) {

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
            if ($self->_markSent($mail)) {
                $LOG->info("Send mail id:$mid to:$to is completed.");
            } elsif (defined($mail->{'file'})) {
                $LOG->error("Send mail id:$mid to:$to is completed, but its queue file was not removed - the mail may be sent again (another process took it over after email.claim_timeout)!");
            } else {
                $LOG->error("Send mail id:$mid to:$to is completed, but sendstatus 'Y' was not saved - the mail will be sent again by the next run!");
            }
            return 'sent';
        }

        $LOG->error("Trying to send email to:$to id:$mid FAIL, msg:$result");

        if ($result =~ /^(?:Invalid email address|SMTP From address is required|SMTP To address is required)/) {

            # chyba ve zprave samotne: jiny server ani dalsi pokus ji neopravi
            $mail->{'failure'} = $result;
            $state = 'failed';
            last;
        }

        # trvale odmitnuti (odpoved 5xx): dalsi pokus u tohoto serveru dopadne stejne, jiny server zpravu prijmout muze
        if (!$soft and $send->isPermanentError()) {
            $mail->{'failure'} = $result;
            $rejected++;
            next;
        }
        $mail->{'failure'} = $result unless ($rejected);

        # server je nedostupny: do konce behu se s nim uz nespojujeme (zadne cekani na timeout u kazde zpravy)
        $dead->{$smtp_server} = 1 if ($result =~ /^Could not connect to SMTP host/);
    }

    # zpravu odmitl natrvalo kazdy nastaveny server
    $state = 'failed' if ($state eq 'retry' and $rejected and $rejected == scalar(@servers));

    return $state;
}

=head2 B<[Private] _isErrorReport($mail)>

    Vraci 1, kdyz je zprava $mail (hash poli to a subject) report o vyrazenych e-mailech
    (sendErrorEmail). O reportu, ktery sam nejde dorucit, se dalsi report neposila - jinak by
    kazdy beh fronty zalozil novy.

=cut

sub _isErrorReport {
    my ($self, $mail) = @_;

    my $to  = (defined($mail->{'to'})      ? $mail->{'to'}      : '');
    my $sub = (defined($mail->{'subject'}) ? $mail->{'subject'} : '');
    return 0 unless ($to eq $CONF->getValue("web", "email_admin", "root\@localhost"));
    return ((index($sub, $REPORT_SUBJECT) >= 0) ? 1 : 0);
}

=head2 B<[Private] _markSent($mail)>

    Oznaci odeslanou zpravu: ve fronte v souborech smaze privlastneny soubor, v databazi nastavi
    stav 'Y'. Vraci 1, kdyz se to podarilo.

=cut

sub _markSent {
    my ($self, $mail) = @_;
    return (unlink($mail->{'file'}) ? 1 : undef) if (defined($mail->{'file'}));
    return $self->updateSendResult($mail->{'mid'}, "Y");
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
    Prazdny nebo poskozeny archiv = die s textem "not a tar archive"; jina vyjimka znamena chybu
    prostredi (docasny adresar nejde zalozit, soubor nejde zapsat).

=cut

sub _extractAttachments {
    my ($self, $attachment) = @_;

    local $Archive::Tar::WARN = 0;    # chyby archivu hlasime sami (vyjimkou), ne vypisem na STDERR

    my $data = decode_base64($attachment);
    open(my $zip, '<', \$data) or die "attachment: $!\n";
    binmode($zip);
    my $tar = eval {
        local $SIG{__DIE__} = 'DEFAULT';
        Archive::Tar->new($zip);
    };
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

    Prida novy e-mail do fronty: radek tabulky mailqueue se stavem 'N' (entita MailQueue), nebo
    soubor zpravy (conf email.storage, viz DESCRIPTION). Vraci 1 pri uspechu, undef pri chybe
    (napr. neplatna adresa - overuje se kazda adresa seznamu ve vsech adresnich polich; zmeny
    v databazi se odrollbackuji). Vice adres oddeluj carkou; adresa je "adresa" nebo
    "Jmeno <adresa>", jmeno obsahujici carku patri do uvozovek ("Novak, Jan" <jan@example.cz>).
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
    archivu (pod nazvem souboru bez cesty) a ulozi se zpravou; neexistujici soubor se jen
    zaloguje a preskoci. Alternativni telo (textalt) posila sendAllEmail jako prvni cast tela
    (setBody) pred hlavnim textem.

    Web s databazi bez entity MailQueue (chybi v pwe.core_entities) zpravu nezaradi: chyba je
    v logu a metoda vraci undef.

=cut

sub addEmailToQueue {
    my ($self, %values) = @_;

    return $self->_fileAdd(\%values) if ($self->_storage() eq 'file');

    my $MAILQ = $ENTITIES->createEntityObject('MailQueue');
    unless ($MAILQ) {
        $LOG->error("mailqueue: entita MailQueue neni k dispozici (pwe.core_entities, tabulka mailqueue) - e-mail se nezaradil; web bez databaze pouziva conf email.storage => 'file'");
        return undef;
    }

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

    my $archive = $self->_attachmentArchive($values{'attachments'});
    $MAILQ->attachment($archive) if (defined($archive));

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

=head2 B<[Private] _attachmentArchive($files)>

    Zabali soubory ze seznamu $files (odkaz na pole cest) do tar archivu pod nazvem bez cesty
    a vrati jeho data. Neexistujici soubor zaloguje a preskoci; bez jedineho pridaneho souboru
    (a bez seznamu) vraci undef - prazdny archiv by pri odesilani nebylo mozne nacist.

=cut

sub _attachmentArchive {
    my ($self, $files) = @_;

    return undef unless (ref($files) eq 'ARRAY');

    my $tar   = Archive::Tar->new;
    my $count = 0;
    foreach my $file (@{$files}) {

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

    return ($count ? $tar->write : undef);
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

    Fronta v souborech: $mid je id zpravy (24 hexadecimalnich znaku z nazvu souboru a z reportu
    administratorovi). Y soubor zpravy smaze, E ho presune do adresare failed a N vrati vyrazenou
    zpravu do fronty s casem started = ted. Zpravy, kterou prave odesila jiny proces, se netyka.

=cut

sub updateSendResult {
    my ($self, $mid, $result) = @_;

    return $self->_fileStatus($mid, $result) if ($self->_storage() eq 'file');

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

=head2 B<[Private] sendErrorEmail($error,$reason)>

    Posle administratorovi (conf web.email_admin, jako odesilatel i prijemce; predmet z conf
    web.email_subtitle) report o e-mailech, ktere se nepodarilo odeslat a byly vyrazeny z fronty
    (stav 'E'). Text obsahuje seznam id/prijemce s duvodem vyrazeni (nepovinny hash $reason:
    id => text posledni chyby, napr. odpoved serveru) a postup, kterym lze e-maily vratit zpet
    do fronty: SQL prikazy pro frontu v databazi, volani updateSendResult pro frontu
    v souborech. Report se zaradi opet pres addEmailToQueue, odejde tedy az pri pristim
    sendAllEmail.

    $error = {
        mid => 'prijemce@email.com',
        ....
    };

=cut

sub sendErrorEmail {
    my ($self, $error, $reason) = @_;

    my $from = $CONF->getValue("web", "email_admin",    "root\@localhost");
    my $to   = $CONF->getValue("web", "email_admin",    "root\@localhost");
    my $sub  = $CONF->getValue("web", "email_subtitle", "Pwe error Report") . $REPORT_SUBJECT;

    my $text = "\nTyto emaily nebylo mozne odeslat, jsou vyrazeny z fronty.\n";

    $text .= "=========================================================\n\n";

    foreach my $id (sort keys %{$error}) {
        my $email = (defined($error->{$id}) ? $error->{$id} : '');
        $email =~ s/[\r\n]+/ /g;
        $text .= "id: $id to: $email\n";

        # duvod je text odpovedi ciziho serveru: jeden radek, omezena delka, jen tisknutelne znaky
        my $why = ((ref($reason) eq 'HASH' and defined($reason->{$id})) ? $reason->{$id} : '');
        $why =~ s/[^\x20-\x7e]+/ /g;
        $why = substr($why, 0, 300);
        $text .= "    duvod: $why\n" if (length($why));
    }

    if ($self->_storage() eq 'file') {

        $text .= "\nZpravy jsou v adresari " . $self->_fileDir() . "failed/ (soubor <cas vyrazeni>.<nazev zpravy>).\n";
        $text .= "Timto volanim sluzby Email vratis email zpet do fronty\n";
        $text .= "======================================================\n\n";

        foreach my $id (sort keys %{$error}) {
            next unless ($id =~ /\A[0-9a-f]{24}\z/);
            $text .= "\$EMAIL->updateSendResult('$id', 'N');\n";
        }

    } else {

        $text .= "\nTimto prikaze vratis emaily zpet do fronty\n";
        $text .= "==========================================\n\n";

        foreach my $id (sort keys %{$error}) {
            next unless ($id =~ /\A\d+\z/);
            $text .= "UPDATE mailqueue SET sendstatus = 'N', started = NOW() WHERE mid = $id;\n";
        }
    }

    $self->addEmailToQueue(to => $to, from => $from, subject => $sub, text => $text);
}

=head2 B<[Private] _now()>

    Vraci cas fronty v souborech v sekundach: promennou $NOW (testy), jinak hodiny systemu.

=cut

sub _now {
    return (defined($NOW) ? $NOW : time());
}

=head2 B<[Private] _fileDir()>

    Vraci adresar fronty v souborech s koncovym lomitkem: conf email.dir (vychozi
    sessions/mailqueue/), relativni cesta je od adresare webu.

=cut

sub _fileDir {
    my $self = shift;

    my $dir = $CONF->getValue("email", "dir", undef);
    $dir = 'sessions/mailqueue/' unless (defined($dir) and !ref($dir) and length($dir));
    $dir = $CONF->getHome() . '/' . $dir unless ($dir =~ m{\A/});
    $dir .= '/';
    $dir =~ s{/{2,}}{/}g;
    return $dir;
}

=head2 B<[Private] _fileError($text)>

    Zapise do logu chybu uloziste v souborech a vrati undef.

=cut

sub _fileError {
    my ($self, $text) = @_;
    $LOG->error("Email: $text (conf email.dir)");
    return undef;
}

=head2 B<[Private] _fileInit($dir)>

    Zalozi chybejici adresare fronty (tmp, new, work, failed; prava 0700). Adresar uvnitr
    adresare, ktery web zverejnuje (pwe.assets_dir, pwe.assets_browse_dir, pwe.upload_dir),
    a cestu s ".." odmitne - zpravy by slo stahnout. Vraci 1, pri chybe ji zapise do logu
    a vrati undef.

=cut

sub _fileInit {
    my ($self, $dir) = @_;

    return $self->_fileError("adresar fronty $dir obsahuje '..' - fronta se nepouzije") if ($dir =~ m{(?:\A|/)\.\.(?:/|\z)});

    # cesty verejnych adresaru jsou v konfiguraci od adresare webu (i se zacatecnim lomitkem)
    my $home = $CONF->getHome() . '/';
    foreach my $public (map { split(/\s*,\s*/, (defined($_) and !ref($_)) ? $_ : '') } map { $CONF->getValue("pwe", $_, '') } qw(assets_dir assets_browse_dir upload_dir)) {
        $public =~ s/\A\s+//;
        $public =~ s/\s+\z//;
        next unless ($public =~ m{[^/]});
        my $path = $home . $public . '/';
        $path =~ s{/{2,}}{/}g;
        return $self->_fileError("adresar fronty $dir lezi v adresari $path, ktery web zverejnuje - fronta se nepouzije") if (index($dir, $path) == 0);
    }

    foreach my $sub (@FILE_DIRS) {
        next if (-d "$dir$sub");
        make_path("$dir$sub", {'mode' => 0700, 'error' => \my $errors});
        return $self->_fileError("adresar fronty $dir$sub nejde zalozit") unless (-d "$dir$sub");
    }
    return 1;
}

=head2 B<[Private] _fileList($path)>

    Vraci odkaz na pole nazvu polozek adresare $path (bez . a ..), nebo undef, kdyz adresar
    nejde cist (duvod zustava v $!).

=cut

sub _fileList {
    my ($self, $path) = @_;
    opendir(my $dh, $path) or return undef;
    my @names = grep { $_ ne '.' and $_ ne '..' } readdir($dh);
    closedir($dh);
    return \@names;
}

=head2 B<[Private] _fileNames($path)>

    Vraci nazvy polozek adresare $path (bez . a ..); adresar, ktery nejde cist, da prazdny seznam.

=cut

sub _fileNames {
    my ($self, $path) = @_;
    my $names = $self->_fileList($path);
    return ($names ? @{$names} : ());
}

=head2 B<[Private] _fileOrder()>

    Vraci poradi nove zarazovane zpravy: cas v mikrosekundach jako 17 cislic. V ramci procesu
    vzdy roste, takze zpravy zarazene ve stejnem okamziku zustavaji v poradi zarazeni.

=cut

sub _fileOrder {
    my $self = shift;

    my ($sec, $usec) = (defined($NOW) ? ($NOW, 0) : Time::HiRes::gettimeofday());
    my $order = $sec * 1000000 + $usec;
    $order = $self->{'last_order'} + 1 if ($order <= $self->{'last_order'});
    $self->{'last_order'} = $order;
    return sprintf('%017d', $order);
}

=head2 B<[Private] _fileId()>

    Vraci nahodne id zpravy: 24 hexadecimalnich znaku z /dev/urandom. Bez zdroje nahodnych
    bajtu die (zpravu pak addEmailToQueue nezaradi).

=cut

sub _fileId {
    my $self = shift;

    open(my $fh, '<', '/dev/urandom') or die "/dev/urandom: $!\n";
    binmode($fh);
    my $data = '';
    while (length($data) < 12) {
        my $count = sysread($fh, $data, 12 - length($data), length($data));
        die "/dev/urandom: " . (defined($count) ? "unexpected end of file" : $!) . "\n" unless ($count);
    }
    close($fh);
    return unpack('H*', $data);
}

=head2 B<[Private] _fileStarted($started)>

    Prevede cas started ("RRRR-MM-DD HH:MM:SS" v casovem pasmu procesu, sekundy a cas jsou
    nepovinne) na sekundy od 1970. Neplatnou hodnotu vraci jako undef.

=cut

sub _fileStarted {
    my ($self, $started) = @_;

    return undef unless (defined($started) and !ref($started));
    return undef unless ($started =~ /\A([0-9]{4})-([0-9]{2})-([0-9]{2})(?:[ T]([0-9]{2}):([0-9]{2})(?::([0-9]{2}))?)?\z/);
    my ($year, $mon, $day, $hour, $min, $sec) = ($1, $2, $3, (defined($4) ? $4 : 0), (defined($5) ? $5 : 0), (defined($6) ? $6 : 0));
    return undef unless ($year >= 1970 and $mon >= 1 and $mon <= 12 and $day >= 1 and $day <= 31 and $hour <= 23 and $min <= 59 and $sec <= 60);

    my $time = POSIX::mktime($sec, $min, $hour, $day, $mon - 1, $year - 1900, 0, 0, -1);
    return undef unless (defined($time) and $time >= 0 and $time <= 99999999999);
    return int($time);
}

=head2 B<[Private] _filePack($rec,$created,$started)>

    Sestavi obsah souboru zpravy: radek "PWEMAIL1 <cas zarazeni> <cas started>", pro kazde
    vyplnene pole radek "<pole> <delka v bajtech>", jeho hodnota a novy radek, na konci radek
    "end". Hodnoty jsou bajty (priloha tar v base64 jako ve sloupci tabulky).

=cut

sub _filePack {
    my ($self, $rec, $created, $started) = @_;

    my $data = "$MAGIC $created $started\n";
    foreach my $field (@FILE_FIELDS) {
        next unless (defined($rec->{$field}));
        my $value = $self->_bytes("$rec->{$field}");
        $data .= "$field " . length($value) . "\n" . $value . "\n";
    }
    return $data . "end\n";
}

=head2 B<[Private] _fileUnpack($data)>

    Rozlozi obsah souboru zpravy (viz _filePack) na hash poli s klici created a started.
    Soubor jineho tvaru, s neznamym nebo opakovanym polem, neuplny nebo s daty za koncem vraci
    undef.

=cut

sub _fileUnpack {
    my ($self, $data) = @_;

    return undef unless (defined($data) and $data =~ /\A\Q$MAGIC\E ([0-9]{1,11}) ([0-9]{1,11})\n/g);
    my %rec = ('created' => $1 + 0, 'started' => $2 + 0);

    my %known = map { $_ => 1 } @FILE_FIELDS;

    while (1) {
        return \%rec if ($data =~ /\Gend\n\z/gc);
        return undef unless ($data =~ /\G([a-z]+) ([0-9]{1,10})\n/gc);
        my ($field, $length, $from) = ($1, $2 + 0, pos($data));
        return undef unless ($known{$field} and !exists($rec{$field}));
        return undef unless ($from + $length + 1 <= length($data) and substr($data, $from + $length, 1) eq "\n");
        $rec{$field} = substr($data, $from, $length);
        pos($data) = $from + $length + 1;
    }
}

=head2 B<[Private] _fileRead($path)>

    Precte soubor zpravy a vrati hash jejich poli (viz _fileUnpack), nebo undef, kdyz soubor
    nejde cist nebo ma jiny tvar.

=cut

sub _fileRead {
    my ($self, $path) = @_;

    open(my $fh, '<', $path) or return undef;
    binmode($fh);
    local $/ = undef;
    my $data = <$fh>;
    close($fh);
    return $self->_fileUnpack($data);
}

=head2 B<[Private] _fileWrite($dir,$name,$data)>

    Zapise zpravu do fronty: docasny soubor v <adresar>/tmp (prava 0600, nesmi existovat), obsah
    ulozeny na disk (fsync), prejmenovani do <adresar>/new - soubor ve fronte je vzdy cely -
    a ulozeni adresare new na disk. Vraci 1; pri chybe smaze docasny soubor, zapise chybu do logu
    a vrati undef.

=cut

sub _fileWrite {
    my ($self, $dir, $name, $data) = @_;

    my $tmp = "${dir}tmp/$name";

    my $fh;
    sysopen($fh, $tmp, O_WRONLY | O_CREAT | O_EXCL, 0600) or return $self->_fileError("docasny soubor $tmp nejde zalozit: $!");
    binmode($fh);

    my ($done, $error) = (0, undef);
    while ($done < length($data)) {
        my $count = syswrite($fh, $data, length($data) - $done, $done);
        if (defined($count)) { $done += $count; next; }
        next if ($! == EINTR);
        $error = "$!";
        last;
    }

    # souborovy system bez fsync (EINVAL) neni chyba zapisu
    $error = "$!" if (!defined($error) and !$fh->sync() and $! != EINVAL);

    unless (close($fh)) {
        $error = "$!" unless (defined($error));
    }
    if (!defined($error) and !rename($tmp, "${dir}new/$name")) {
        $error = "$!";
    }
    if (defined($error)) {
        unlink($tmp);
        return $self->_fileError("zpravu nejde zapsat do fronty ${dir}new: $error");
    }

    # zaznam v adresari new se ulozi na disk, aby zprava prezila vypadek stroje (kde to system umi)
    if (open(my $dh, '<', "${dir}new")) {
        $dh->sync();
        close($dh);
    }
    return 1;
}

=head2 B<[Private] _fileAdd($values)>

    Zaradi e-mail do fronty v souborech (addEmailToQueue pro email.storage file; $values = odkaz
    na hash jejich voleb). Vraci 1, nebo undef po zapsani chyby do logu - vyjimku nepusti dal.

=cut

sub _fileAdd {
    my ($self, $values) = @_;

    my $done = eval {
        local $SIG{__DIE__} = 'DEFAULT';
        $self->_fileEnqueue($values);
    };
    if ($@) {
        my $failure = $@;
        $failure =~ s/\s+\z//;
        return $self->_fileRefuse("vyjimka: $failure");
    }
    return $done;
}

=head2 B<[Private] _fileRefuse($text)>

    Zapise do logu, proc se e-mail do fronty v souborech nezaradil, a vrati undef.

=cut

sub _fileRefuse {
    my ($self, $text) = @_;
    $LOG->error("Email: e-mail se do fronty nezaradil - $text");
    return undef;
}

=head2 B<[Private] _fileEnqueue($values)>

    Overi pole zpravy stejne jako entita MailQueue (povinny odesilatel, prijemce, predmet
    a text; kazda adresa kazdeho seznamu platna; predmet jako jeden radek), zabali prilohy
    a zapise soubor zpravy. Hlida limity email.max_bytes a email.max_files. Vraci 1, nebo undef.

=cut

sub _fileEnqueue {
    my ($self, $values) = @_;

    my %rec;

    foreach my $spec (['from', 1], ['to', 1], ['cc', 0], ['bcc', 0], ['replyto', 0], ['returnpath', 0], ['errorto', 0]) {
        my ($field, $required) = @{$spec};
        my $value = $values->{$field};
        next if (!$required and !(defined($value) and length($value)));
        my $list = ((defined($value) and !ref($value)) ? $self->_addresses($value) : undef);
        return $self->_fileRefuse("neplatna adresa v poli $field: " . $self->_logAddress(defined($value) ? $value : '')) unless ($list);
        $rec{$field} = join(', ', @{$list});
    }

    return $self->_fileRefuse("chybi predmet (subject)") unless (defined($values->{'subject'}) and !ref($values->{'subject'}));
    $rec{'subject'} = $self->_bytes("$values->{'subject'}");
    $rec{'subject'} =~ s/[\r\n]+[ \t]*/ /g;
    $rec{'subject'} =~ s/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]//g;

    return $self->_fileRefuse("chybi telo (text)") unless (defined($values->{'text'}) and !ref($values->{'text'}));
    $rec{'text'}    = $values->{'text'};
    $rec{'textalt'} = $values->{'textalt'} if (defined($values->{'textalt'}) and !ref($values->{'textalt'}));

    my $now     = $self->_now();
    my $started = ($values->{'started'} ? $self->_fileStarted($values->{'started'}) : $now);
    return $self->_fileRefuse("neplatny cas started (RRRR-MM-DD HH:MM:SS): " . $LOG->mask(undef, "$values->{'started'}")) unless (defined($started));

    my $archive = $self->_attachmentArchive($values->{'attachments'});
    $rec{'attachment'} = encode_base64($archive) if (defined($archive));

    my $data = $self->_filePack(\%rec, $now, $started);
    my $max  = $self->_confInt('max_bytes', 10485760, 1);
    return $self->_fileRefuse("zprava pro $rec{'to'} ma " . length($data) . " bajtu, limit conf email.max_bytes je $max") if (length($data) > $max);

    my $dir = $self->_fileDir();
    return undef unless ($self->_fileInit($dir));

    my $limit = $self->_confInt('max_files', 10000, 1);
    my $count = scalar(grep { /$FILE_NAME\z/ } ($self->_fileNames("${dir}new"), $self->_fileNames("${dir}work")));
    return $self->_fileRefuse("fronta je plna: $count cekajicich zprav, limit conf email.max_files je $limit (zprava pro $rec{'to'})") if ($count >= $limit);

    my $name = sprintf('%s-%011d-%04d-%s.msg', $self->_fileOrder(), $started, 0, $self->_fileId());
    return undef unless ($self->_fileWrite($dir, $name, $data));

    $LOG->info("ADD email to queue from:$rec{'from'} to:$rec{'to'}");
    return 1;
}

=head2 B<[Private] _fileSendAll($opt)>

    sendAllEmail pro frontu v souborech ($opt = odkaz na hash voleb). Vraci pocet odeslanych
    zprav; vyjimku z prace s ulozistem zapise do logu a vrati pocet odeslanych do te doby.

=cut

sub _fileSendAll {
    my ($self, $opt) = @_;

    my $sent = 0;
    eval {
        local $SIG{__DIE__} = 'DEFAULT';
        $self->_fileSendQueue($opt, \$sent);
    };
    if ($@) {
        my $failure = $@;
        $failure =~ s/\s+\z//;
        $self->_fileError("odesilani fronty skoncilo vyjimkou: $failure");
    }
    return $sent;
}

=head2 B<[Private] _fileSendQueue($opt,$sent)>

    Odesle frontu v souborech; $sent je odkaz na pocitadlo odeslanych zprav.

    Nejdriv vrati do fronty zpravy opustene odesilatelem (_fileRecover). Pak prochazi soubory
    adresare new v poradi nazvu (nejstarsi prvni), vynecha zpravy, jejichz cas started jeste
    nenastal, a kazdou si pred odeslanim privlastni prejmenovanim do adresare work pod nazvem
    <cas privlastneni>-<pid>.<nazev zpravy>. Prejmenovani je atomicke: ze soubeznych procesu
    (i z vice kontejneru nad spolecnym adresarem) zpravu ziska prave jeden, ostatni ji preskoci.

    Vysledek: odeslana zprava se smaze; zprava, kterou odeslat nejde nikdy, nebo je starsi nez
    timeout_for_result_E od started, se presune do adresare failed a administrator dostane
    report; ostatni se vrati do new s vyssim poctem pokusu a s poradim "ted" - zkousi se pri
    kazdem behu, ale az po zpravach, ktere cekaji dele. Volba limit pocita privlastnene zpravy.
    Kdyz neni dostupny zadny SMTP server, zpravy se neprivlastnuji; jen se vyradi ty po lhute.

=cut

sub _fileSendQueue {
    my ($self, $opt, $sent) = @_;

    my $dir = $self->_fileDir();
    return unless (-d "${dir}new");    # do fronty se jeste nic nezaradilo
    return unless ($self->_fileInit($dir));

    my $give_up = $self->getValue('timeout_for_result_E', 3600);
    my $limit   = ((defined($opt->{'limit'}) and !ref($opt->{'limit'}) and $opt->{'limit'} =~ /\A[1-9]\d{0,8}\z/) ? int($opt->{'limit'}) : 0);

    my %error;
    my %reason;
    my %dead;
    my $taken = 0;

    $self->_fileRecover($dir, $give_up, \%error);

    my $waiting = $self->_fileList("${dir}new");
    return $self->_fileError("adresar fronty ${dir}new nejde cist: $!") unless ($waiting);

    my @servers = @{$self->_smtpServers()};
    $LOG->error("Email: conf pwe.smtp_servers je prazdne - fronta v ${dir}new se neodesila") unless (@servers);

    foreach my $name (sort grep { /\A$FILE_NAME\z/ } @{$waiting}) {

        next unless ($name =~ /\A$FILE_NAME\z/);
        my ($ready, $tries, $id) = ($+{'ready'} + 0, $+{'tries'} + 0, $+{'id'});

        my $now = $self->_now();
        next if ($ready > $now);

        # zadny dostupny server: zprava zustava ve fronte bez pokusu, po lhute se vyradi
        unless (grep { !$dead{$_} } @servers) {
            next unless (($now - $ready) > $give_up);
            my $failed = sprintf('%sfailed/%011d.%s', $dir, $now, $name);
            next unless (rename("${dir}new/$name", $failed));
            my $mail = $self->_fileRead($failed);
            if ($mail and $self->_isErrorReport($mail)) {
                $LOG->error("Error report email id: $id cannot be delivered - check conf web.email_admin");
                next;
            }
            $error{$id} = (($mail and defined($mail->{'to'})) ? $mail->{'to'} : '');
            $LOG->error("Send error report email to administrator. Error email is '$error{$id}' id: $id");
            next;
        }

        last if ($limit and $taken >= $limit);

        # PRIVLASTNENI: prejmenovani ziska jen jeden proces, ostatnim soubor zmizi (ENOENT)
        my $claim = sprintf('%swork/%011d-%d.%s', $dir, $now, $$, $name);
        unless (rename("${dir}new/$name", $claim)) {
            next if ($! == ENOENT);
            $self->_fileError("zpravu $name nejde privlastnit (presun do ${dir}work): $!");
            last;
        }
        $taken++;

        my $mail = $self->_fileRead($claim);
        my $state;
        if ($mail) {
            $mail->{'mid'}  = $id;
            $mail->{'file'} = $claim;

            # chyba jedne zpravy (poskozena data, vyjimka) nesmi zastavit zbytek fronty
            $state = eval {
                local $SIG{__DIE__} = 'DEFAULT';
                $self->_sendOne($mail, \%dead);
            };
            if ($@) {
                my $failure = $@;
                $failure =~ s/\s+\z//;
                $LOG->error("Trying to send email id:$id FAIL, msg:$failure");
                $state = 'retry';
            }
        } else {
            $LOG->error("Email: soubor zpravy $name je poskozeny - zprava se vyrazuje");
            $state = 'failed';
        }

        if ($state eq 'sent') {
            ${$sent}++;
            next;
        }

        $now = $self->_now();
        my $to = (($mail and defined($mail->{'to'})) ? $mail->{'to'} : '');

        # ZPRAVU NELZE ODESLAT NIKDY, NEBO SE NEDARI ODESLAT DELSI DOBU: VYRADIME JI + ODESLEME INFO ADMINISTRATOROVI.
        if ($state eq 'failed' or ($now - $ready) > $give_up) {
            if (rename($claim, sprintf('%sfailed/%011d.%s', $dir, $now, $name))) {
                if ($mail and $self->_isErrorReport($mail)) {
                    $LOG->error("Error report email id: $id to '$to' cannot be delivered - check conf web.email_admin");
                    next;
                }
                $error{$id}  = $to;
                $reason{$id} = $mail->{'failure'} if ($mail);
                $LOG->error("Send error report email to administrator. Error email is '$to' id: $id");
            } elsif ($! != ENOENT) {
                $self->_fileError("zpravu $name nejde presunout do ${dir}failed: $!");
            }
            next;
        }

        # DOCASNA CHYBA: zpet do fronty za zpravy, ktere cekaji dele
        my $again = sprintf('%s-%011d-%04d-%s.msg', $self->_fileOrder(), $ready, ($tries < 9999 ? $tries + 1 : 9999), $id);
        $self->_fileError("zpravu $name nejde vratit do ${dir}new: $!") unless (rename($claim, "${dir}new/$again") or $! == ENOENT);
    }

    $self->sendErrorEmail(\%error, \%reason) if (%error);
    return;
}

=head2 B<[Private] _fileRecover($dir,$give_up,$error)>

    Uklid fronty v souborech pred odesilanim:

    - zpravu v adresari work privlastnenou pred vice nez email.claim_timeout sekundami (vychozi
      900; odesilatel skoncil bez vysledku) vrati do new na konec fronty s vyssim poctem pokusu,
      zpravu starsi nez $give_up od started presune do failed (a zapise do $error pro report);
    - smaze soubory v tmp starsi nez hodinu (zapis, ktery nedobehl);
    - smaze vyrazene zpravy starsi nez email.failed_days dni (vychozi 30, 0 = nemazat) a nejstarsi
      nad pocet email.max_files.

=cut

sub _fileRecover {
    my ($self, $dir, $give_up, $error) = @_;

    my $now     = $self->_now();
    my $timeout = $self->_confInt('claim_timeout', 900, 1);

    foreach my $claim ($self->_fileNames("${dir}work")) {
        next unless ($claim =~ /\A(?<taken>[0-9]{11})-[0-9]{1,10}\.(?<name>$FILE_NAME)\z/);
        my ($taken, $name, $ready, $tries, $id) = ($+{'taken'} + 0, $+{'name'}, $+{'ready'} + 0, $+{'tries'} + 0, $+{'id'});
        next if (abs($now - $taken) <= $timeout);

        if (($now - $ready) > $give_up) {
            my $failed = sprintf('%sfailed/%011d.%s', $dir, $now, $name);
            next unless (rename("${dir}work/$claim", $failed));
            my $mail = $self->_fileRead($failed);
            if ($mail and $self->_isErrorReport($mail)) {
                $LOG->error("Error report email id: $id cannot be delivered - check conf web.email_admin");
                next;
            }
            $error->{$id} = (($mail and defined($mail->{'to'})) ? $mail->{'to'} : '');
            $LOG->error("Send error report email to administrator. Error email is '$error->{$id}' id: $id");
            next;
        }

        my $again = sprintf('%s-%011d-%04d-%s.msg', $self->_fileOrder(), $ready, ($tries < 9999 ? $tries + 1 : 9999), $id);
        $LOG->error("Email: zprava id:$id se vraci do fronty - odesilatel ji drzel dele nez $timeout s (conf email.claim_timeout)") if (rename("${dir}work/$claim", "${dir}new/$again"));
    }

    foreach my $name ($self->_fileNames("${dir}tmp")) {
        my @stat = stat("${dir}tmp/$name");
        unlink("${dir}tmp/$name") if (@stat and -f _ and ($now - $stat[9]) > 3600);
    }

    my $days   = $self->_confInt('failed_days', 30, 0);
    my @failed = sort grep { /\A[0-9]{11}\.$FILE_NAME\z/ } $self->_fileNames("${dir}failed");
    my $excess = scalar(@failed) - $self->_confInt('max_files', 10000, 1);
    foreach my $name (@failed) {
        my $since = substr($name, 0, 11) + 0;
        next unless ($excess > 0 or ($days and ($now - $since) > $days * 86400));
        $excess-- if (unlink("${dir}failed/$name"));
    }
    return;
}

=head2 B<[Private] _fileStatus($id,$result)>

    updateSendResult pro frontu v souborech: najde zpravu $id v adresarich new a failed
    a provede zmenu stavu (Y = smazat, E = presunout do failed, N = vratit do new s casem
    started = ted a nulovym poctem pokusu). Vraci 1, nebo undef (neplatne id nebo stav, zprava
    neexistuje, presun selhal).

=cut

sub _fileStatus {
    my ($self, $id, $result) = @_;

    unless (defined($id) and !ref($id) and $id =~ /\A[0-9a-f]{24}\z/ and defined($result) and !ref($result) and $result =~ /\A[YNE]\z/) {
        $LOG->error("Email: neplatne id zpravy nebo stav (Y, N, E) - stav se neuklada");
        return undef;
    }

    my $dir = $self->_fileDir();
    my $now = $self->_now();

    foreach my $sub ('new', 'failed') {
        foreach my $name ($self->_fileNames("$dir$sub")) {
            next unless ($name =~ /\A(?:[0-9]{11}\.)?(?<name>$FILE_NAME)\z/ and $+{'id'} eq $id);
            my $plain = $+{'name'};
            my $path  = "$dir$sub/$name";

            my $done;
            if    ($result eq 'Y')    { $done = unlink($path); }
            elsif ($sub eq 'failed')  { $done = (($result eq 'E') ? 1 : rename($path, sprintf('%snew/%s-%011d-%04d-%s.msg', $dir, $self->_fileOrder(), $now, 0, $id))); }
            else                      { $done = (($result eq 'N') ? 1 : rename($path, sprintf('%sfailed/%011d.%s', $dir, $now, $plain))); }

            return 1 if ($done);
            return $self->_fileError("stav zpravy id:$id nejde zmenit na '$result': $!");
        }
    }

    $LOG->error("Email: zprava id:$id ve fronte neni, stav '$result' se neuklada");
    return undef;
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
