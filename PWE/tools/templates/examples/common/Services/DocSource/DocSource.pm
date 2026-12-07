package Services::DocSource::DocSource;

=head1 NAME

Services::DocSource::DocSource - sluzba stranek dokumentace (Pages/doc*): seznam temat a useky zdrojoveho kodu

=head1 POPIS

    Stranky dokumentace ukazuji zdrojovy kod vedle ziveho vysledku. Kod se neopisuje do sablon:
    sluzba ho cte ze skutecnych souboru webu, takze to, co je videt, je kod, ktery na strance bezi.

    Usek souboru se oznaci dvojici radku se znackou (v Perlu komentar, v sablone komentar
    Template Toolkitu - znacky se do vystupu stranky ani do zobrazeneho kodu nedostanou):

        # doc:begin akce                 [% # doc:begin formular %]
        sub akce { ... }                 <form ...> ... </form>
        # doc:end akce                   [% # doc:end formular %]

    Stranka preda sablone vysledek getDoc() se seznamem svych souboru a sablona usek vypise:

        $WEB->printHtmlLayout(html_main => "Pages/docPage/main.html", doc => $DOC->getDoc("Pages/docPage/docPage.pm"));

        [% INCLUDE Services/DocSource/source.html src=doc.source.akce %]

    Cesty k souborum jsou vzdy pevne retezce v kodu stranky - nikdy hodnota z requestu. Sluzba
    navic cte jen soubory modulu webu (Pages, Services, Sites, Entities) s priponou pm, html, tmpl.

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

# Temata dokumentace v poradi menu (nazev = nazev stranky). Zobrazi se jen ta, ktera web ma:
# stranky docDao az docSession jsou jen ve webu s databazi.
my @TOPICS = qw(docPage docValidation docTemplates docForms docAjax docMessages docSite docServices docDao docEntity docDBTable docSession);

# Dalsi ukazkove stranky (z enginu nebo vlastni), na ktere rozcestnik odkazuje, pokud je web ma.
my @EXAMPLES = qw(ajaxExamples formExamples responsive dbTableExamples);

# Soubor, ktery smi sluzba cist: <Pages|Services|Sites|Entities>/<Modul>/<soubor>.<pm|html|tmpl>
my $FILE_RE = qr{\A(?:Pages|Services|Sites|Entities)/[A-Za-z][A-Za-z0-9_]*/[A-Za-z][A-Za-z0-9_]*\.(?:pm|html|tmpl)\z};

# Radek se znackou useku: "# doc:begin nazev" nebo "[% # doc:begin nazev %]" (a totez s end)
my $MARK_RE = qr{\A\s*(?:#|\[%\s*#)\s*doc:(begin|end)\s+([A-Za-z][A-Za-z0-9_]*)\s*(?:%\])?\s*\z};

=head2 B<[Public] new($conf,$log,$validate,$dbi,$entities,$user,$web)>

    Konstruktor sluzby (vola ho loader pri startu enginu). Sluzba je jedna instance na proces;
    stranky ji dostanou metodou Service_DocSource.

=cut

# doc:begin constructor
sub new {
    my ($class, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI      = $dbi;
    $LOG      = $log;
    $WEB      = $web;
    $CONF     = $conf;
    $USER     = $user;
    $VALIDATE = $validate;
    $ENTITIES = $entities;

    # Sluzba je jedna instance na proces: co si ulozi do $self, prezije mezi requesty.
    my $self = {'started' => time(), 'requests' => 0};

    bless $self, $class;
    return $self;
}
# doc:end constructor

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
    require Libs::Config;
    require Libs::Log;
    require Libs::Validate;
    require Libs::MyDBI;
    require Libs::Entities;
    require Libs::User;
    require Libs::Web;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Libs::Web;
}

=head2 B<[Public] newRequest()>

    Zacatek requestu (vola Libs::Services u kazde sluzby, ktera metodu ma): pocita requesty,
    ktere tento proces obslouzil. Parova metoda flush() by se volala na konci requestu.

=cut

# doc:begin hook
sub newRequest {
    my $self = shift;
    $self->{'requests'}++;
    return;
}
# doc:end hook

=head2 B<[Public] getStats()>

    Vraci hash { requests => pocet requestu obslouzenych timto procesem, uptime => sekundy od
    startu procesu } - ukazka stavu, ktery sluzba drzi mezi requesty.

=cut

# doc:begin stats
sub getStats {
    my $self = shift;
    return {'requests' => $self->{'requests'}, 'uptime' => time() - $self->{'started'}};
}
# doc:end stats

=head2 B<[Public] getTopics()>

    Vraci pole nazvu stranek dokumentace, ktere web ma, v poradi menu.

=cut

sub getTopics {
    my $self = shift;
    return [grep { $self->hasPage($_) } @TOPICS];
}

=head2 B<[Public] getExamples()>

    Vraci pole nazvu dalsich ukazkovych stranek (ajaxExamples, formExamples, ...), ktere web ma.

=cut

sub getExamples {
    my $self = shift;
    return [grep { $self->hasPage($_) } @EXAMPLES];
}

=head2 B<[Public] hasPage($page)>

    Vraci 1, kdyz ma web stranku $page: vlastni (Pages/<page>/<page>.pm), nebo stranku enginu
    povolenou v conf pwe.core_pages; jinak 0.

=cut

sub hasPage {
    my ($self, $page) = @_;

    return 0 unless (defined($page) and !ref($page) and $page =~ /\A[A-Za-z][A-Za-z0-9_]*\z/);
    foreach my $root ($CONF->getModuleRoots('pages')) {
        next if ($root->{'allowed'} and !$root->{'allowed'}->{$page});
        return 1 if (-f $root->{'dir'} . "$page/$page.pm");
    }
    return 0;
}

=head2 B<[Public] is_topic($value)>

    Validator pro atribut rules stranky (['Services::DocSource::is_topic', 'error_topic',
    'parameter']): vraci $value, kdyz je to nazev existujiciho tematu dokumentace, jinak undef.

=cut

# doc:begin validator
sub is_topic {
    my ($self, $value) = @_;

    return undef unless (defined($value) and !ref($value));
    return ((grep { $_ eq $value } @{$self->getTopics()}) ? $value : undef);
}
# doc:end validator

=head2 B<[Public] getDoc(@files)>

    Data pro sablonu stranky dokumentace (promenna doc):
      topics => temata pro menu (getTopics),
      source => useky kodu ze souboru @files (getSource).

=cut

sub getDoc {
    my ($self, @files) = @_;
    return {'topics' => $self->getTopics(), 'source' => $self->getSource(@files)};
}

=head2 B<[Public] getSource(@files)>

    Precte soubory webu @files (cesty relativni k adresari webu, napr. "Pages/docPage/docPage.pm")
    a vrati hash useku kodu: { nazev => { file => cesta, code => text } }.

    Usek je text mezi radky se znackami "doc:begin nazev" a "doc:end nazev" (viz POPIS); useky se
    smi prekryvat i vnorovat. Cely soubor (bez radku se znackami) je navic pod nazvem souboru bez
    pripony ("Sites/Default/layout_header.html" -> layout_header). Z kodu se odstrani spolecne
    odsazeni a prazdne radky na zacatku a na konci. Nazvy useku jsou spolecne pro vsechny soubory
    jednoho volani - pri shode plati pozdejsi.

    Soubor, ktery neodpovida povolenemu tvaru cesty nebo nejde precist, se preskoci a zapise se
    chyba do logu.

=cut

# doc:begin getSource
sub getSource {
    my ($self, @files) = @_;

    my %source;
    foreach my $file (@files) {
        my $lines = $self->readLines($file) or next;

        (my $whole = $file) =~ s{\A.*/|\.[a-z]+\z}{}g;    # "Pages/docPage/main.html" -> "main"
        my %open = ($whole => []);                           # rozepsane useky: nazev => radky

        foreach my $line (@{$lines}) {
            if ($line =~ $MARK_RE) {
                my ($mark, $name) = ($1, $2);
                if ($mark eq 'begin') {
                    $open{$name} = [];
                } elsif ($open{$name} and $name ne $whole) {
                    $source{$name} = {'file' => $file, 'code' => trimCode(delete $open{$name})};
                }
                next;
            }
            push(@{$_}, $line) foreach (values %open);
        }

        $source{$whole} = {'file' => $file, 'code' => trimCode(delete $open{$whole})};
        $LOG->error("DocSource: $file - usek bez znacky doc:end: " . join(', ', sort keys %open)) if (%open);
    }
    return \%source;
}
# doc:end getSource

=head2 B<[Private] readLines($file)>

    Vraci pole radku souboru $file z adresare webu, nebo undef (nepovolena cesta, soubor nejde
    otevrit). Povoleny jsou jen soubory modulu webu: <Pages|Services|Sites|Entities>/<Modul>/
    <soubor>.<pm|html|tmpl> - zadne "..", zadna konfigurace, zadna absolutni cesta.

=cut

# doc:begin readLines
sub readLines {
    my ($self, $file) = @_;

    unless (defined($file) and !ref($file) and $file =~ $FILE_RE) {
        $LOG->error("DocSource: nepovolena cesta k souboru");
        return undef;
    }

    my $fh;
    unless (open($fh, '<', $CONF->getHome() . $file)) {
        $LOG->error("DocSource: soubor $file nejde otevrit: $!");
        return undef;
    }
    my @lines = <$fh>;
    close($fh);

    s/\r?\n\z// foreach (@lines);
    return \@lines;
}
# doc:end readLines

=head2 B<[Private] trimCode($lines)>

    Funkce (ne metoda): z pole radku odstrani prazdne radky na zacatku a na konci a spolecne
    odsazeni (mezery) a vrati text.

=cut

sub trimCode {
    my ($lines) = @_;

    my @code = @{$lines || []};
    shift(@code) while (@code and $code[0] !~ /\S/);
    pop(@code)   while (@code and $code[-1] !~ /\S/);

    my $indent;
    foreach my $line (grep { /\S/ } @code) {
        my ($space) = $line =~ /\A( *)/;
        $indent = length($space) if (!defined($indent) or length($space) < $indent);
    }
    if ($indent) {
        $_ = (length($_) >= $indent ? substr($_, $indent) : '') foreach (@code);
    }

    return join("\n", @code);
}

1;
