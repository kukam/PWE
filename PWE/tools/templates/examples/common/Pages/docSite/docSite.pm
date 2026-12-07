package Pages::docSite::docSite;

=head1 NAME

Pages::docSite::docSite - dokumentace: vzhled webu (modul Site, layout, metadata dokumentu setMeta, jiny layout pro jednu akci)

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $DOC);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Ukazkova stranka dokumentace. Registrovane akce (?page=docSite&func=...):
      default - vykresli stranku (nastavi metadata dokumentu)
      bare    - tataz stranka s jinym layoutem tela (Pages/docSite/layout_bare.html)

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
    $self->{'func'}->{'bare'}    = [];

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

    Vykresli stranku dokumentace ve vychozim layoutu vzhledu.

=cut

sub default {
    my $self = shift;
    return $self->show();
}

=head2 B<[Private] show(%tmpl)>

    Spolecne vykresleni stranky: nastavi metadata dokumentu (titulek a popis z textu rb, robots)
    a vytiskne hlavicku a layout vzhledu; %tmpl jsou promenne sablony (napr. jiny layout_body).

=cut

# doc:begin show
sub show {
    my ($self, %tmpl) = @_;

    $WEB->setIDP("docSite");

    # Metadata dokumentu se nastavuji pred vytistenim hlavicky; Sites/Default/layout_header.html je
    # vypise (vse pres filtr html). Texty jsou z rb.tmpl stranky - genTmpl s textem misto souboru.
    $WEB->setMeta(
        title       => $WEB->genTmpl('[% PROCESS templates/resource_bundle.tmpl %][% rb.meta_title %]'),
        description => $WEB->genTmpl('[% PROCESS templates/resource_bundle.tmpl %][% rb.meta_description %]'),
        robots      => 'noindex',
    );

    $WEB->printHttpHeader();
    $WEB->printHtmlHeader();      # Sites/Default/layout_header.html: <head> az po </head>
    $WEB->printHtmlLayout(        # Sites/Default/layout_body.html: <body>, menu, messenger, html_main, paticka
        html_main => "Pages/docSite/main.html",
        doc       => $DOC->getDoc("Pages/docSite/docSite.pm", "Pages/docSite/main.html", "Pages/docSite/layout_bare.html", "Sites/Default/layout_header.html", "Sites/Default/layout_body.html"),
        %tmpl,
    );
    return;
}
# doc:end show

=head2 B<[Public] bare()>

    Tataz stranka s jinym layoutem tela: promenna layout_body nahradi vychozi layout vzhledu.

=cut

# doc:begin bare
sub bare {
    my $self = shift;
    return $self->show(layout_body => "Pages/docSite/layout_bare.html");
}
# doc:end bare

1;
