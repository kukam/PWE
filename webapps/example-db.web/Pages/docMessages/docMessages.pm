package Pages::docMessages::docMessages;

=head1 NAME

Pages::docMessages::docMessages - dokumentace: zpravy uzivateli (setMessenger, texty zprav, hodnota od uzivatele ve zprave, AJAX)

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $DOC);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Ukazkova stranka dokumentace. Registrovane akce (?page=docMessages&func=...), krome default
    vsechny jen POST (zprava se uklada do session uzivatele):
      default - vykresli stranku
      ok      - ulozi zpravu o uspechu a presmeruje
      fail    - ulozi chybovou zpravu se dvema texty a presmeruje
      note    - zprava s hodnotou od uzivatele (parametr note, pravidlo is_regx) a presmerovani
      quiet   - AJAX: zprava bez odrolovani stranky (disable_scrolltomessenger)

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
    foreach my $func (qw(ok fail note quiet)) {
        $self->{'func'}->{$func}   = [];
        $self->{'method'}->{$func} = ['POST'];    # zprava se uklada do session = zapis, tedy jen POST
    }
    $self->{'defined'}->{'note'} = {parameters => ['note']};
    $self->{'rules'}->{'note'}->{'note'} = [['is_regx', 'error_note', 'parameter', qr/\A[^\x00-\x1f\x7f]{1,80}\z/]];
    $self->{'error'}->{'note'} = "error";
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

    Vykresli stranku dokumentace (layout vzhledu zobrazi ulozenou zpravu a smaze ji).

=cut

sub default {
    my $self = shift;

    $WEB->setIDP("docMessages");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(
        html_main => "Pages/docMessages/main.html",
        doc       => $DOC->getDoc("Pages/docMessages/docMessages.pm", "Pages/docMessages/main.html", "Pages/docMessages/msg.html", "Pages/docMessages/note.html", "Pages/docMessages/rb.tmpl"),
    );
    return;
}

=head2 B<[Public] ok()>

    Ulozi zpravu o uspechu (text rb.msg.ok_saved) a presmeruje na stranku.

=cut

# doc:begin ok
sub ok {
    my $self = shift;

    # msg_allright = pole klicu; text kazdeho klice je v rb.tmpl jako rb.msg.<klic>
    $WEB->setMessenger("Pages/docMessages/msg.html", msg_allright => ['ok_saved']);
    return $self->back();
}
# doc:end ok

=head2 B<[Private] back()>

    Presmeruje na stranku dokumentace (po zapisu zpravy: Post/Redirect/Get).

=cut

# doc:begin back
sub back {
    my $self = shift;

    # zprava se zobrazi pri pristim vykresleni stranky a pak se smaze - prezije tedy presmerovani
    $WEB->redirect($WEB->url(page => 'docMessages', func => 'default'));
    return;
}
# doc:end back

=head2 B<[Public] fail()>

    Ulozi chybovou zpravu se dvema texty (rb.msg.error_first, rb.msg.error_second) a presmeruje.

=cut

# doc:begin fail
sub fail {
    my $self = shift;

    $WEB->setMessenger("Pages/docMessages/msg.html", msg_error => ['error_first', 'error_second']);
    return $self->back();
}
# doc:end fail

=head2 B<[Public] note()>

    Zprava s hodnotou od uzivatele: parametr note preda sablone zpravy jako promennou (sablona
    ho tiskne pres filtr html) a presmeruje.

=cut

# doc:begin note
sub note {
    my $self = shift;

    # hodnota od uzivatele je promenna sablony zpravy - nikdy se nespojuje do prvniho argumentu
    $WEB->setMessenger("Pages/docMessages/note.html", note => $USER->getParam("note", 0, ''));
    return $self->back();
}
# doc:end note

=head2 B<[Public] quiet()>

    AJAX: zprava, na kterou pwe.js stranku neodroluje (disable_scrolltomessenger). Bez parametru
    ajax_request presmeruje na stranku jako ostatni akce.

=cut

# doc:begin quiet
sub quiet {
    my $self = shift;

    $WEB->setMessenger("Pages/docMessages/msg.html", msg_allright => ['ok_quiet'], disable_scrolltomessenger => 1);
    return $self->back() unless ($USER->getParam("ajax_request", 0, undef));

    # printAjaxLayout prida ulozenou zpravu do odpovedi sam (polozka s ID "messenger")
    $WEB->printHttpHeader(type => 'ajax');
    $WEB->printAjaxLayout();
    return;
}
# doc:end quiet

=head2 B<[Public] error($error)>

    Chyby validace (pole klicu error_*): ulozi je do messengeru; pri AJAX requestu vraci 400,
    jinak presmeruje na stranku.

=cut

sub error {
    my ($self, $error) = @_;

    $WEB->setMessenger("Pages/docMessages/msg.html", msg_error => $error);
    return 400 if ($USER->getParam("ajax_request", 0, undef));
    return $self->back();
}

1;
