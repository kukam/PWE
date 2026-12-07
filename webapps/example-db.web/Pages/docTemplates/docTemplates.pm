package Pages::docTemplates::docTemplates;

=head1 NAME

Pages::docTemplates::docTemplates - dokumentace: sablony Template Toolkit, texty rb.tmpl, jazyk uzivatele a escapovani vystupu

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $DOC);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Ukazkova stranka dokumentace. Registrovane akce (?page=docTemplates&func=...):
      default  - vykresli stranku
      escape   - ukazka escapovani: parametr text vypise ruznymi filtry (pravidlo is_regx)
      language - prepne jazyk uzivatele podle parametru lang (jen POST, pravidlo is_language)
                 a presmeruje zpet na stranku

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
    $self->{'func'}->{'escape'}  = [];

    $self->{'rules'}->{'escape'}->{'text'} = [['is_regx', 'error_text', 'parameter', qr/\A[^\x00-\x1f\x7f]{1,80}\z/]];
    $self->{'error'}->{'escape'} = "error";

    # doc:begin languageAttributes
    $self->{'func'}->{'language'}    = [];
    $self->{'method'}->{'language'}  = ['POST'];    # zmena stavu uzivatele = jen POST (s tokenem proti CSRF)
    $self->{'defined'}->{'language'} = {parameters => ['lang']};
    $self->{'rules'}->{'language'}->{'lang'} = [['is_language', 'error_language', 'parameter']];
    $self->{'error'}->{'language'} = "error";
    # doc:end languageAttributes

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

=head2 B<[Private] Service_UserAccount($service)>

    Injektaz sluzby UserAccount (vola loader) - nahradi $USER objektem se stejnym API jako Libs::User,
    rozsirenym o ucet a skupiny uzivatele (jazyk uzivatele uklada tam, kde ma web session).

=cut

sub Service_UserAccount {
    my ($self, $input) = @_;
    $USER = $input;
}

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
    require Libs::Config;
    require Libs::Log;
    require Libs::Validate;
    require Libs::MyDBI;
    require Libs::Entities;
    require Services::UserAccount::UserAccount;
    require Sites::Default::Default;
    require Services::DocSource::DocSource;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Services::UserAccount::UserAccount;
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

    Spolecne vykresleni stranky (layout vzhledu + Pages/docTemplates/main.html). Sablone preda
    data pro ukazku cyklu (items), text pro ukazku escapovani (text) a usek textu z rb souboru
    druheho jazyka webu (rb_other), pokud web druhy jazyk ma.

=cut

# doc:begin show
sub show {
    my ($self, %tmpl) = @_;

    # druhy jazyk webu (conf http.languages) ma texty v rb_<JAZYK>.tmpl; nazev jazyka je z konfigurace
    my @languages = @{$CONF->getValue("http", "languages", ["CZE"])};
    my $rb_other  = (@languages > 1) ? $DOC->getSource("Pages/docTemplates/rb_$languages[1].tmpl")->{'texts'} : undef;

    $WEB->setIDP("docTemplates");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(
        html_main => "Pages/docTemplates/main.html",
        doc       => $DOC->getDoc("Pages/docTemplates/docTemplates.pm", "Pages/docTemplates/main.html", "Pages/docTemplates/rb.tmpl"),
        rb_other  => $rb_other,

        # promenne sablony: skalar, pole hashu ...
        text  => q{<b>Tom & "Jerry"</b>},
        items => [{name => 'Perl', year => 1987}, {name => 'Python', year => 1991}, {name => 'PHP', year => 1995}],
        %tmpl,
    );
    return;
}
# doc:end show

=head2 B<[Public] escape()>

    Ukazka escapovani: parametr text (libovolne tisknutelne znaky, tedy i znacky HTML) preda
    sablone, ktera ho vypise filtry html, attr, uri, js a json.

=cut

# doc:begin escape
sub escape {
    my $self = shift;
    return $self->show(text => $USER->getParam("text", 0, ''));
}
# doc:end escape

=head2 B<[Public] language()>

    Prepne jazyk uzivatele podle parametru lang (jazyk z conf http.languages) a presmeruje zpet
    na stranku - texty se pak berou z rb souboru zvoleneho jazyka.

=cut

# doc:begin language
sub language {
    my $self = shift;

    # $USER je sluzba UserAccount (injektor Service_UserAccount): jazyk ulozi tam, kde ma web session
    $USER->setLanguage($USER->getParam("lang", 0, undef));

    $WEB->redirect($WEB->url(page => 'docTemplates', func => 'default'));
    return;
}
# doc:end language

=head2 B<[Public] error($error)>

    Chyby validace (pole klicu error_*): zobrazi je v messengeru; pri AJAX requestu vrati 400,
    jinak znovu vykresli stranku.

=cut

sub error {
    my ($self, $error) = @_;

    $WEB->setMessenger("Pages/docTemplates/msg.html", msg_error => $error);
    return 400 if ($USER->getParam("ajax_request", 0, undef));
    return $self->show();
}

1;
