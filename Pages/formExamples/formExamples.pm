package Pages::formExamples::formExamples;

=head1 NAME

Pages::formExamples::formExamples - ukazka formulare s validaci, uploadem a AJAX odpovedi

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

# Omezeni uploadu v ukazce: jen neskodne typy, omezena velikost a pocet, nahodna jmena, zadny prepis.
my @UPLOAD_EXT       = qw(jpg jpeg png gif webp pdf txt csv);
my $UPLOAD_MAX_SIZE  = 2 * 1048576;
my $UPLOAD_MAX_FILES = 5;

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Ukazkova stranka formulare: povinne parametry (defined), chybova metoda (error),
    upload souboru ($USER->saveUploadFile s omezenim typu, velikosti a poctu) a odpoved bud klasicky,
    nebo AJAXem (parametr ajax_request). Hodnoty z formulare se do zpravy vypisuji escapovane
    (Pages/formExamples/msg.html), formulare s metodou POST nesou CSRF token (templates/csrf.html).

=cut

sub new {
    my ($class, $self, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI      = $dbi;
    $LOG      = $log;
    $CONF     = $conf;
    $USER     = $user;
    $WEB      = $web;
    $VALIDATE = $validate;
    $ENTITIES = $entities;

    $self->{'func'}->{'default'} = [];
    $self->{'func'}->{'form'}    = [];

    # Musi byt definovano!
    $self->{'defined'} = {form => {parameters => ['email', 'fullname'],},};

    $self->{'error'}->{'form'} = "error";

    bless $self, $class;
    return $self;
}

=head2 B<[Private] Site_Default($site)>

    Injektaz vzhledu Default (vola loader).

=cut

sub Site_Default {
    my ($self, $input) = @_;
    $WEB = $input;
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
    require Libs::Entities;
    require Libs::User;
    require Sites::Default::Default;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Sites::Default::Default;
}

=head2 B<[Public] default()>

    Vykresli Pages/formExamples/main.html (formular).

=cut

sub default {
    my $self = shift;

    my $idp = "formExamples";

    # SET ID Page
    $WEB->setIDP($idp);
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(html_main => "Pages/formExamples/main.html");
}

=head2 B<[Public] form()>

    Zpracuje odeslany formular: precte parametry, ulozi pripadne nahrane soubory do pwe.upload_dir,
    nastavi messenger s vysledkem a vykresli stranku (nebo AJAX odpoved).

    Upload je ukazka bezpecneho pouziti $USER->saveUploadFile: povolene jsou jen pripony z
    @UPLOAD_EXT, soubor do 2 MB, nejvys 5 souboru v poli, uklada se pod nahodnym jmenem a bez
    prepisu existujicich souboru; zprava vypisuje jmena, pod kterymi se soubory opravdu ulozily.
    Nahravat smi jen prihlaseny uzivatel ($USER->getUid), bez prihlaseni jen ve vyvojovem rezimu
    (pwe.development) - jinak chyba error_upload_disabled.

=cut

sub form {
    my $self = shift;

    my %vars = (
        email     => $USER->getParam("email",     0, undef),
        fullname  => $USER->getParam("fullname",  0, undef),
        checkbox  => $USER->getParam("checkbox",  0, 'N'),
        selectbox => $USER->getParam("selectbox", 0, undef),
        button    => $USER->getParam("button1",   0, $USER->getParam("button2", 0, undef)),
    );

    my $all_right = ['correct_form', 'form_dump_email', 'form_dump_fullname', 'form_dump_checkbox', 'form_dump_selectbox', 'form_dump_button'];

    my @upload = grep { $USER->isdefinedParam($_) } ('file_single', 'file_multiple');

    if (@upload) {

        return $self->error(['error_upload_disabled']) unless ($self->uploadAllowed());

        my $home       = $CONF->getHome();
        my $upload_dir = $CONF->getValue("pwe", "upload_dir", "upload_dir/");
        my %limits     = ('ext' => \@UPLOAD_EXT, 'max_size' => $UPLOAD_MAX_SIZE, 'max_files' => $UPLOAD_MAX_FILES, 'rename' => 'random');

        # ULOZIME SOUBORY (bez prepisu; adresar si saveUploadFile zalozi sam)
        my (@errors, @saved);
        foreach my $parameter (@upload) {
            my ($error, @files) = $USER->saveUploadFile($parameter, $home, $upload_dir, 0, \%limits);
            if ($error) {
                push(@errors, $error);
            } else {
                push(@saved, @files);
            }
        }

        # VZNIKLA CHYBA?
        return $self->error(\@errors) if (@errors);

        push(@{$all_right}, 'form_dump_files');
        $vars{'files'} = \@saved;

        # odkaz na vypis adresare jen kdyz ho systemPage smi vypsat (pwe.assets_browse_dir)
        my $browse = $CONF->getValue("pwe", "assets_browse_dir", "");
        if (grep { $_ eq $upload_dir } map { (my $d = $_) =~ s/\A\s+|\s+\z//g; $d } split(/,/, $browse)) {
            push(@{$all_right}, 'form_dump_browse_files');
            $vars{'browse_url'} = $upload_dir;
        }
    }

    $WEB->setMessenger("Pages/formExamples/msg.html", msg_allright => $all_right, %vars);

    if ($USER->getParam("ajax_request", 0, undef)) {
        $WEB->printHttpHeader('type' => 'ajax');
        $WEB->printAjaxLayout();
    } else {
        $self->default();
    }
}

=head2 B<[Private] uploadAllowed()>

    Vraci 1, kdyz smi aktualni navstevnik v ukazce nahravat soubory: prihlaseny uzivatel, nebo
    kdokoli ve vyvojovem rezimu (pwe.development).

=cut

sub uploadAllowed {
    my $self = shift;
    return 1 if ($USER->getUid());
    return ($CONF->getValue("pwe", "development", 0) ? 1 : 0);
}

=head2 B<[Public] error($error)>

    Chybova metoda validace (atribut 'error'): zobrazi klice chyb v messengeru; pri AJAX
    requestu vrati 400, jinak znovu vykresli formular.

=cut

sub error {
    my ($self, $error) = @_;
    $WEB->setMessenger("Pages/formExamples/msg.html", msg_error => $error);
    if ($USER->getParam("ajax_request", 0, undef)) {
        return 400;
    } else {
        $self->default();
    }
}

1;
