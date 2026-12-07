package Pages::docEntity::docEntity;

=head1 NAME

Pages::docEntity::docEntity - dokumentace: entita nad tabulkou a sluzba, ktera zapisuje (flush, commit, rollback, uprava a smazani vlastniho radku)

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $DOC, $NOTES);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Ukazkova stranka dokumentace: poznamky navstevnika (tabulka doc_notes, entita DocNote, sluzba
    DocNotes). Registrovane akce (?page=docEntity&func=...), krome default jen POST:
      default - vypis poznamek navstevnika a formular
      add     - prida poznamku (parametr title)
      toggle  - prepne stav hotovo/nehotovo poznamky (parametr id)
      remove  - smaze poznamku (parametr id)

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

    # doc:begin attributes
    foreach my $func (qw(add toggle remove)) {
        $self->{'func'}->{$func}   = [];
        $self->{'method'}->{$func} = ['POST'];    # zapis do databaze = jen POST (s tokenem proti CSRF)
        $self->{'error'}->{$func}  = "error";
    }
    $self->{'defined'}->{'add'}    = {parameters => ['title']};
    $self->{'defined'}->{'toggle'} = {parameters => ['id']};
    $self->{'defined'}->{'remove'} = {parameters => ['id']};

    # titulek: 1 az 80 bajtu bez ridicich znaku (sloupec title je VARCHAR(80)); znacky HTML
    # nevadi - sablona hodnotu z databaze tiskne pres filtr html
    $self->{'rules'}->{'add'}->{'title'} = [['is_regx', 'error_title', 'parameter', qr/\A[^\x00-\x1f\x7f]{1,80}\z/]];
    $self->{'rules'}->{'toggle'}->{'id'} = [['is_regx', 'error_id', 'parameter', qr/\A[1-9][0-9]{0,9}\z/]];
    $self->{'rules'}->{'remove'}->{'id'} = [['is_regx', 'error_id', 'parameter', qr/\A[1-9][0-9]{0,9}\z/]];
    # doc:end attributes

    bless $self, $class;
    return $self;
}

=head2 B<[Private] Site_Default($site)>

    Injektaz vzhledu Sites::Default (vola loader) - $WEB je od te chvile vzhled webu.

=cut

# doc:begin siteInjector
sub Site_Default {
    my ($self, $input) = @_;
    $WEB = $input;
}
# doc:end siteInjector

=head2 B<[Private] Service_DocSource($service)>

    Injektaz sluzby DocSource (vola loader): seznam temat a useky zdrojoveho kodu pro sablony.

=cut

# doc:begin injectDocSource
sub Service_DocSource {
    my ($self, $input) = @_;
    $DOC = $input;
}
# doc:end injectDocSource

=head2 B<[Private] Service_DocNotes($service)>

    Injektaz sluzby DocNotes (vola loader): poznamky navstevnika nad entitou DocNote.

=cut

# doc:begin injectDocNotes
sub Service_DocNotes {
    my ($self, $input) = @_;
    $NOTES = $input;
}
# doc:end injectDocNotes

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
    require Services::DocSource::DocSource;
    require Services::DocNotes::DocNotes;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Sites::Default::Default;
    $DOC      = new Services::DocSource::DocSource;
    $NOTES    = new Services::DocNotes::DocNotes;
}

=head2 B<[Public] default()>

    Vykresli stranku s poznamkami aktualniho navstevnika.

=cut

# doc:begin default
sub default {
    my $self = shift;

    $WEB->setIDP("docEntity");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(
        html_main => "Pages/docEntity/main.html",
        doc       => $DOC->getDoc("Pages/docEntity/docEntity.pm", "Pages/docEntity/main.html", "Entities/DocNote/DocNote.pm", "Services/DocNotes/DocNotes.pm"),
        notes     => $NOTES->list(),
        limits    => $NOTES->getLimits(),
    );
    return;
}
# doc:end default

=head2 B<[Public] add()>

    Prida poznamku s titulkem z parametru title, ulozi zpravu o vysledku a presmeruje na stranku.

=cut

# doc:begin addAction
sub add {
    my $self = shift;

    # praci s daty dela sluzba; stranka jen preda zkontrolovany vstup a oznami vysledek
    if (defined($NOTES->add($USER->getParam("title", 0, '')))) {
        $WEB->setMessenger("Pages/docEntity/msg.html", msg_allright => ['ok_added']);
    } else {
        $WEB->setMessenger("Pages/docEntity/msg.html", msg_error => ['error_limit']);
    }
    return $self->back();
}
# doc:end addAction

=head2 B<[Public] toggle()>

    Prepne stav poznamky z parametru id (jen vlastni poznamka navstevnika) a presmeruje.

=cut

# doc:begin toggleAction
sub toggle {
    my $self = shift;

    unless (defined($NOTES->toggle($USER->getParam("id", 0, undef)))) {
        $WEB->setMessenger("Pages/docEntity/msg.html", msg_error => ['error_missing']);
    }
    return $self->back();
}
# doc:end toggleAction

=head2 B<[Public] remove()>

    Smaze poznamku z parametru id (jen vlastni poznamka navstevnika) a presmeruje.

=cut

sub remove {
    my $self = shift;

    if (defined($NOTES->remove($USER->getParam("id", 0, undef)))) {
        $WEB->setMessenger("Pages/docEntity/msg.html", msg_allright => ['ok_removed']);
    } else {
        $WEB->setMessenger("Pages/docEntity/msg.html", msg_error => ['error_missing']);
    }
    return $self->back();
}

=head2 B<[Private] back()>

    Presmeruje na stranku (po zapisu: Post/Redirect/Get - obnoveni stranky zapis nezopakuje).

=cut

sub back {
    my $self = shift;

    $WEB->redirect($WEB->url(page => 'docEntity', func => 'default'));
    return;
}

=head2 B<[Public] error($error)>

    Chyby validace (pole klicu error_*): ulozi je do messengeru; pri AJAX requestu vraci 400,
    jinak presmeruje na stranku.

=cut

sub error {
    my ($self, $error) = @_;

    $WEB->setMessenger("Pages/docEntity/msg.html", msg_error => $error);
    return 400 if ($USER->getParam("ajax_request", 0, undef));
    return $self->back();
}

1;
