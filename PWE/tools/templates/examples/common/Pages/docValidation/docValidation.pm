package Pages::docValidation::docValidation;

=head1 NAME

Pages::docValidation::docValidation - dokumentace: deklarativni validace vstupu (atributy defined, rules, error)

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $DOC);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Ukazkova stranka dokumentace. Registrovane akce (?page=docValidation&func=...):
      default - vykresli stranku s formularem
      check   - zkontroluje formular (povinne parametry email a age, pravidla pro email, age, zip
                a nick); pri chybe vola error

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
    $self->{'func'}->{'check'}  = [];
    $self->{'error'}->{'check'} = "error";    # metoda volana misto akce, kdyz vstup neprojde

    # povinne parametry: chybejici parametr = klic chyby error_exist__<parametr>
    $self->{'defined'}->{'check'} = {parameters => ['email', 'age']};

    # pravidla: [validator, klic chyby, 'parameter', dalsi argumenty validatoru].
    # Nevyplneny nepovinny parametr se preskakuje; u parametru plati prvni pravidlo, ktere neprojde.
    $self->{'rules'}->{'check'}->{'email'} = [['is_email', 'error_email', 'parameter']];
    $self->{'rules'}->{'check'}->{'age'}   = [['is_integer', 'error_age', 'parameter'], ['is_between', 'error_age_range', 'parameter', 18, 120]];
    $self->{'rules'}->{'check'}->{'zip'}   = [['is_regx', 'error_zip', 'parameter', qr/\A[0-9]{3} ?[0-9]{2}\z/]];
    $self->{'rules'}->{'check'}->{'nick'}  = [
        ['is_regx', 'error_nick', 'parameter', qr/\A[A-Za-z0-9_]{3,20}\z/],
        ['Pages::docValidation::is_free_nick', 'error_nick_taken', 'parameter'],
    ];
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

    Vykresli stranku dokumentace s prazdnym formularem.

=cut

sub default {
    my $self = shift;
    return $self->show();
}

=head2 B<[Private] show(%tmpl)>

    Spolecne vykresleni stranky (layout vzhledu + Pages/docValidation/main.html); %tmpl jsou
    promenne sablony.

=cut

sub show {
    my ($self, %tmpl) = @_;

    $WEB->setIDP("docValidation");
    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(
        html_main => "Pages/docValidation/main.html",
        doc       => $DOC->getDoc("Pages/docValidation/docValidation.pm", "Pages/docValidation/main.html", "Pages/docValidation/msg.html", "Pages/docValidation/rb.tmpl"),
        %tmpl,
    );
    return;
}

=head2 B<[Public] check()>

    Akce formulare: engine ji zavola jen tehdy, kdyz vstup prosel atributy defined a rules.

=cut

# doc:begin check
sub check {
    my $self = shift;

    # sem se request dostane jen s hodnotami, ktere prosly kontrolou
    my %value = map { $_ => $USER->getParam($_, 0, '') } qw(email age zip nick);

    return $self->show(checked => \%value);
}
# doc:end check

=head2 B<[Public] error($error)>

    Chyby validace: $error je pole klicu chyb (napr. ['error_exist__email', 'error_age_range']).
    Zobrazi je v messengeru (texty rb.msg.<klic>) a znovu vykresli formular; pri AJAX requestu
    vraci 400.

=cut

# doc:begin error
sub error {
    my ($self, $error) = @_;

    $WEB->setMessenger("Pages/docValidation/msg.html", msg_error => $error);
    return 400 if ($USER->getParam("ajax_request", 0, undef));
    return $self->show(errors => $error);
}
# doc:end error

=head2 B<[Public] is_free_nick($value)>

    Vlastni validator pro atribut rules (['Pages::docValidation::is_free_nick', 'error_nick_taken',
    'parameter']): vraci $value, kdyz prezdivka neni obsazena, jinak undef.

=cut

# doc:begin validator
sub is_free_nick {
    my ($self, $value) = @_;

    # validator vraci definovanou hodnotu = v poradku, undef = chyba
    return undef if (grep { lc($value) eq $_ } qw(admin root pwe));
    return $value;
}
# doc:end validator

1;
