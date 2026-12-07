package Pages::docPage::docPage;

=head1 NAME

Pages::docPage::docPage - dokumentace: stranka, jeji akce (func), parametry requestu, navratove kody a prava

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $DOC);

# data ukazky akce item (misto databaze)
my %ITEMS = (1 => 'Perl', 2 => 'Template Toolkit', 3 => 'Bootstrap');

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Ukazkova stranka dokumentace. Registrovane akce (?page=docPage&func=...):
      default - vykresli stranku
      hello   - pozdrav podle parametru name (pravidlo is_regx, pri chybe vola error)
      item    - polozka podle parametru id; neznama polozka = navratovy kod 404
      plain   - odpoved text/plain misto HTML
      secret  - jen pro skupinu admin (host dostane 401)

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

    # doc:begin actions
    # Akce stranky = metoda zapsana v atributu func: ?page=docPage&func=<akce>.
    # Hodnota je seznam skupin, ktere smi akci volat ([] = kdokoli).
    # Metodu, ktera tu zapsana neni (napr. show), z requestu zavolat nejde: 404.
    $self->{'func'}->{'default'} = [];
    $self->{'func'}->{'hello'}   = [];
    $self->{'func'}->{'item'}    = [];
    $self->{'func'}->{'plain'}   = [];
    $self->{'func'}->{'secret'}  = ['admin'];
    # doc:end actions

    # doc:begin rules
    # Parametr, ktery akce cte, ma pravidlo; pri chybe engine misto akce zavola metodu error.
    $self->{'rules'}->{'hello'}->{'name'} = [['is_regx', 'error_name', 'parameter', qr/\A[^\x00-\x1f\x7f]{1,60}\z/]];
    $self->{'error'}->{'hello'} = "error";
    $self->{'rules'}->{'item'}->{'id'} = [['is_regx', 'error_id', 'parameter', qr/\A[0-9]{1,6}\z/]];
    $self->{'error'}->{'item'} = "error";
    # doc:end rules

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

    Vykresli stranku dokumentace (vsechny ukazky ve vychozim stavu).

=cut

# doc:begin default
sub default {
    my $self = shift;
    return $self->show();
}
# doc:end default

=head2 B<[Private] show(%tmpl)>

    Spolecne vykresleni stranky: layout vzhledu + Pages/docPage/main.html. %tmpl jsou promenne
    sablony (vysledek jednotlivych ukazek). Neni v atributu func, z requestu ji zavolat nejde.

=cut

# doc:begin show
sub show {
    my ($self, %tmpl) = @_;

    $WEB->setIDP("docPage");      # promenna idp v sablonach (aktivni polozka menu)
    $WEB->printHttpHeader();      # HTTP hlavicka (Content-Type, cookie session)
    $WEB->printHtmlHeader();      # Sites/Default/layout_header.html
    $WEB->printHtmlLayout(        # Sites/Default/layout_body.html, ktery vlozi html_main
        html_main => "Pages/docPage/main.html",
        doc       => $DOC->getDoc("Pages/docPage/docPage.pm", "Pages/docPage/main.html"),
        %tmpl,
    );
    return;                       # akce konci prikazem return; (cislo 400/401/404/500 = chybova stranka)
}
# doc:end show

=head2 B<[Public] hello()>

    Ukazka parametru requestu: precte parametr name (uz zkontrolovany pravidlem) a preda ho
    sablone, ktera ho tiskne pres filtr html.

=cut

# doc:begin hello
sub hello {
    my $self = shift;

    # getParam(nazev, index, vychozi hodnota): parametr z query stringu nebo z tela POST
    my $name = $USER->getParam("name", 0, undef);

    return $self->show(hello_name => $name);
}
# doc:end hello

=head2 B<[Public] item()>

    Ukazka navratoveho kodu: polozka podle parametru id; pro neznamou polozku vraci 404
    (engine k odpovedi pripoji chybovou stranku).

=cut

# doc:begin item
sub item {
    my $self = shift;

    my $id = $USER->getParam("id", 0, "");
    return 404 unless (exists($ITEMS{$id}));    # engine vypise chybovou stranku 404

    return $self->show(item => {id => $id, name => $ITEMS{$id}});
}
# doc:end item

=head2 B<[Public] plain()>

    Ukazka jine odpovedi nez HTML: hlavicka text/plain a telo vytistene primo akci.

=cut

# doc:begin plain
sub plain {
    my $self = shift;

    $WEB->printHttpHeader(type => 'plain');
    print "PWE: page=docPage, func=plain\n";
    return;
}
# doc:end plain

=head2 B<[Public] secret()>

    Ukazka prav: akce je v atributu func zapsana se skupinou admin, engine ji hostovi nezavola (401).

=cut

# doc:begin secret
sub secret {
    my $self = shift;
    return $self->show(secret => 1);
}
# doc:end secret

=head2 B<[Public] error($error)>

    Chyby validace (pole klicu error_*): zobrazi je v messengeru; pri AJAX requestu vrati 400,
    jinak znovu vykresli stranku. Neplatnou hodnotu sablone nepredava.

=cut

# doc:begin error
sub error {
    my ($self, $error) = @_;

    $WEB->setMessenger("Pages/docPage/msg.html", msg_error => $error);
    return 400 if ($USER->getParam("ajax_request", 0, undef));
    return $self->show();
}
# doc:end error

1;
