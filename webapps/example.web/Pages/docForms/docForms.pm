package Pages::docForms::docForms;

=head1 NAME

Pages::docForms::docForms - dokumentace: formular odeslany metodou POST (atribut method, token proti CSRF, validace, presmerovani)

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $DOC);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Ukazkova stranka dokumentace. Registrovane akce (?page=docForms&func=...):
      default - vykresli stranku s formularem
      send    - zpracuje formular: jen POST s tokenem proti CSRF, povinne parametry name, email
                a topic, pravidla pro vsechna pole; pri chybe vola error, po uspechu presmeruje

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
    $self->{'func'}->{'send'}   = [];
    $self->{'method'}->{'send'} = ['POST'];    # jina metoda requestu = 405 s hlavickou Allow
    $self->{'error'}->{'send'}  = "error";

    # Token proti CSRF hlida engine sam u kazdeho requestu jinou metodou nez GET, HEAD a OPTIONS
    # (conf http.csrf_check => 1): bez platneho tokenu se akce nezavola a odpoved je 403.

    $self->{'defined'}->{'send'} = {parameters => ['name', 'email', 'topic']};
    $self->{'rules'}->{'send'}->{'name'}    = [['is_regx', 'error_name', 'parameter', qr/\A[^\x00-\x1f\x7f]{2,60}\z/]];
    $self->{'rules'}->{'send'}->{'email'}   = [['is_email', 'error_email', 'parameter']];
    $self->{'rules'}->{'send'}->{'topic'}   = [['is_enum', 'error_topic', 'parameter', 'question', 'bug', 'praise']];
    $self->{'rules'}->{'send'}->{'message'} = [['is_regx', 'error_message', 'parameter', qr/\A[^\x00-\x08\x0b\x0c\x0e-\x1f\x7f]{1,500}\z/]];
    $self->{'rules'}->{'send'}->{'copy'}    = [['is_regx', 'error_copy', 'parameter', qr/\A1\z/]];
    # doc:end attributes

    bless $self, $class;
    return $self;
}

=head2 B<[Private] Site_Default($site)>

    Injektaz vzhledu Sites::Default (vola loader) - $WEB je od te chvile vzhled webu.

=cut

sub Site_Default {
    my ($self, $input) = @_;
    $WEB = $input;
}

=head2 B<[Private] Service_DocSource($service)>

    Injektaz sluzby DocSource (vola loader): seznam temat a useky zdrojoveho kodu pro sablony.

=cut

sub Service_DocSource {
    my ($self, $input) = @_;
    $DOC = $input;
}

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
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Sites::Default::Default;
    $DOC      = new Services::DocSource::DocSource;
}

=head2 B<[Public] default()>

    Vykresli stranku dokumentace s formularem.

=cut

sub default {
    my $self = shift;
    return $self->show();
}

=head2 B<[Private] show()>

    Spolecne vykresleni stranky (layout vzhledu + Pages/docForms/main.html).

=cut

sub show {
    my $self = shift;

    $WEB->setIDP("docForms");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(
        html_main => "Pages/docForms/main.html",
        doc       => $DOC->getDoc("Pages/docForms/docForms.pm", "Pages/docForms/main.html", "Pages/docForms/sent.html"),
    );
    return;
}

=head2 B<[Public] send()>

    Zpracuje formular (jen POST, token proti CSRF a hodnoty uz zkontroloval engine): ulozi zpravu
    pro uzivatele a presmeruje zpet na formular. Ukazka nic neuklada ani neodesila.

=cut

# doc:begin send
sub send {
    my $self = shift;

    # sem se request dostane jen metodou POST, s platnym tokenem a s hodnotami, ktere prosly pravidly
    my %form = map { $_ => $USER->getParam($_, 0, '') } qw(name email topic message copy);

    # ... tady by web data ulozil do databaze nebo odeslal e-mailem ...

    # Zprava uzivateli prezije presmerovani. Hodnoty z formulare jsou promenne sablony zpravy
    # (ta je tiskne pres filtr html) - nikdy se nespojuji do textu sablony.
    $WEB->setMessenger("Pages/docForms/sent.html", form => \%form);

    # Po zapisu vzdy presmerovani (Post/Redirect/Get): obnoveni stranky formular neodesle znovu.
    $WEB->redirect($WEB->url(page => 'docForms', func => 'default'));
    return;
}
# doc:end send

=head2 B<[Public] error($error)>

    Chyby validace (pole klicu error_*): zobrazi je v messengeru a znovu vykresli formular
    s odeslanymi hodnotami (sablona je bere z promenne parameters); pri AJAX requestu vraci 400.

=cut

# doc:begin error
sub error {
    my ($self, $error) = @_;

    $WEB->setMessenger("Pages/docForms/msg.html", msg_error => $error);
    return 400 if ($USER->getParam("ajax_request", 0, undef));
    return $self->show();
}
# doc:end error

1;
