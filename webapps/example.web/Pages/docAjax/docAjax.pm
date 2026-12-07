package Pages::docAjax::docAjax;

=head1 NAME

Pages::docAjax::docAjax - dokumentace: AJAX s pwe.js (odkaz, HTML fragment, formular, printAjaxLayout, token proti CSRF)

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $DOC);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Ukazkova stranka dokumentace. Registrovane akce (?page=docAjax&func=...):
      default  - vykresli stranku
      clock    - AJAX odkaz (JSON pro pwe.js): prepise element s casem serveru
      fragment - AJAX odkaz (HTML fragment): vrati kus HTML, ktery pwe.js vlozi do elementu
      echo     - AJAX formular (jen POST, token proti CSRF): vypise odeslany text
    Akce clock a echo bez parametru ajax_request (bez JavaScriptu) vykresli celou stranku.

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

    $self->{'func'}->{'default'}  = [];
    $self->{'func'}->{'clock'}    = [];
    $self->{'func'}->{'fragment'} = [];

    # doc:begin attributes
    $self->{'func'}->{'echo'}   = [];
    $self->{'method'}->{'echo'} = ['POST'];
    $self->{'error'}->{'echo'}  = "error";
    $self->{'defined'}->{'echo'} = {parameters => ['text']};
    $self->{'rules'}->{'echo'}->{'text'} = [['is_regx', 'error_text', 'parameter', qr/\A[^\x00-\x1f\x7f]{1,80}\z/]];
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

    Vykresli stranku dokumentace.

=cut

sub default {
    my $self = shift;
    return $self->show();
}

=head2 B<[Private] show(%tmpl)>

    Spolecne vykresleni cele stranky (layout vzhledu + Pages/docAjax/main.html); %tmpl jsou
    promenne sablony.

=cut

sub show {
    my ($self, %tmpl) = @_;

    $WEB->setIDP("docAjax");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(
        html_main => "Pages/docAjax/main.html",
        doc       => $DOC->getDoc("Pages/docAjax/docAjax.pm", "Pages/docAjax/main.html", "Pages/docAjax/clock.html", "Pages/docAjax/echo.html"),
        clock     => $self->getClock(),
        %tmpl,
    );
    return;
}

=head2 B<[Private] getClock()>

    Data ukazek clock a fragment: cas serveru (UTC) a pocet requestu, ktere tento proces enginu
    obslouzil (pocita sluzba DocSource).

=cut

sub getClock {
    my $self = shift;

    my @t = gmtime();
    return {time => sprintf("%02d:%02d:%02d UTC", $t[2], $t[1], $t[0]), requests => $DOC->getStats()->{'requests'}};
}

=head2 B<[Public] clock()>

    AJAX odkaz s JSON odpovedi: prepise obsah elementu doc-clock sablonou Pages/docAjax/clock.html.
    Bez parametru ajax_request vykresli celou stranku.

=cut

# doc:begin clock
sub clock {
    my $self = shift;

    # pwe.js pridava ke kazdemu AJAX requestu parametr ajax_request=1
    return $self->show() unless ($USER->getParam("ajax_request", 0, undef));

    # odpoved {"REPLACE":[{"ID":"doc-clock","HTML":"..."}]}: pwe.js nahradi obsah elementu s danym id
    $WEB->printHttpHeader(type => 'ajax');
    $WEB->printAjaxLayout(
        ajax_id   => ['doc-clock'],
        ajax_tmpl => ['Pages/docAjax/clock.html'],
        ajax_data => {clock => $self->getClock()},
    );
    return;
}
# doc:end clock

=head2 B<[Public] fragment()>

    AJAX odkaz s HTML odpovedi: vrati vyrenderovanou sablonu Pages/docAjax/clock.html, kterou
    pwe.js (replaceHTMLSimple) vlozi do ciloveho elementu.

=cut

# doc:begin fragment
sub fragment {
    my $self = shift;

    $WEB->printHttpHeader();
    print $WEB->genTmpl("Pages/docAjax/clock.html", clock => $self->getClock());
    return;
}
# doc:end fragment

=head2 B<[Public] echo()>

    AJAX formular (jen POST, token proti CSRF): prepise element doc-echo odeslanym textem
    a prida zpravu do messengeru. Bez parametru ajax_request vykresli celou stranku.

=cut

# doc:begin echo
sub echo {
    my $self = shift;

    my %echo = (text => $USER->getParam("text", 0, ''));
    $echo{'length'} = length($echo{'text'});

    $WEB->setMessenger("Pages/docAjax/msg.html", msg_allright => ['ok_echo']);
    return $self->show(echo => \%echo) unless ($USER->getParam("ajax_request", 0, undef));

    # zprava z messengeru se do odpovedi prida sama (polozka s ID "messenger")
    $WEB->printHttpHeader(type => 'ajax');
    $WEB->printAjaxLayout(ajax_id => ['doc-echo'], ajax_tmpl => ['Pages/docAjax/echo.html'], ajax_data => {echo => \%echo});
    return;
}
# doc:end echo

=head2 B<[Public] error($error)>

    Chyby validace (pole klicu error_*): ulozi je do messengeru; pri AJAX requestu vraci 400
    (pwe.js zpravu z chybove odpovedi zobrazi), jinak znovu vykresli stranku.

=cut

# doc:begin error
sub error {
    my ($self, $error) = @_;

    $WEB->setMessenger("Pages/docAjax/msg.html", msg_error => $error);
    return 400 if ($USER->getParam("ajax_request", 0, undef));
    return $self->show();
}
# doc:end error

1;
