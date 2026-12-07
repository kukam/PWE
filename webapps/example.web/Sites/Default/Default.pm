package Sites::Default::Default;

=head1 NAME

Sites::Default::Default - vzhled webu example.web (layout, menu, messenger), fasada nad Libs::Web

=cut

use strict;

our ($AUTOLOAD);

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

=head2 B<[Public] new($conf,$log,$validate,$dbi,$entities,$user,$web)>

    Vzhled webu: drzi cesty k layoutum (Sites/Default/layout_*.html) a doplnuje vychozi
    hodnoty do kazde sablony. Stranky ho dostavaji metodou Site_Default jako $WEB a volaji
    printHttpHeader / printHtmlHeader / printHtmlLayout / printAjaxLayout / setMessenger.

=cut

sub new {
    my ($class, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI      = $dbi;
    $LOG      = $log;
    $WEB      = $web;
    $CONF     = $conf;
    $USER     = $user;
    $VALIDATE = $validate;
    $ENTITIES = $entities;

    my $self = {
        'web_site'      => "default",
        'web_index'     => "/default",
        'layout_header' => "Sites/Default/layout_header.html",
        'layout_body'   => "Sites/Default/layout_body.html",
    };

    bless $self, $class;
    return $self;
}

=head2 B<[Public] getDefaultTemplateValues()>

    Vychozi promenne pro kazdou sablonu (web_site, web_index, layout_body). Sem patri data,
    ktera potrebuje layout na kazde strance (polozky menu, prihlaseny uzivatel, ...).

=cut

sub getDefaultTemplateValues {
    my $self = shift;

    return (
        'web_site'    => $self->{'web_site'},
        'web_index'   => $self->{'web_index'},
        'layout_body' => $self->{'layout_body'},
    );
}

=head2 B<[Public] printHtmlHeader(%tmpl)>

    Vytiskne <html><head> z layout_header.html (css = conf css.src_css).

=cut

sub printHtmlHeader {
    my ($self, %tmpl) = @_;

    $tmpl{'layout_header'} = $self->{'layout_header'} unless (exists($tmpl{'layout_header'}));
    $tmpl{'css'} = $CONF->getValue("css", "src_css", "static");

    $WEB->printHtmlHeader(%tmpl);
}

=head2 B<[Public] printHtmlLayout(%tmpl)>

    Vytiskne telo stranky: layout_body.html, ktery includuje html_main stranky. Doplni
    vychozi hodnoty (getDefaultTemplateValues) a messenger.

=cut

sub printHtmlLayout {
    my ($self, %tmpl) = @_;

    my %def = $self->getDefaultTemplateValues();
    foreach my $key (keys %def) {
        $tmpl{$key} = $def{$key} unless (exists($tmpl{$key}));
    }

    $WEB->printHtmlLayout(%tmpl);
}

=head2 B<[Public] printAjaxLayout(%tmpl)>

    AJAX odpoved (JSON REPLACE): do kazdeho ajax_data doplni vychozi hodnoty a prida messenger.

=cut

sub printAjaxLayout {
    my ($self, %tmpl) = @_;

    if ((ref($tmpl{'ajax_tmpl'}) eq "ARRAY") and (ref($tmpl{'ajax_id'}) eq "ARRAY")) {

        my %defvalue = $self->getDefaultTemplateValues();

        if (ref($tmpl{'ajax_data'}) ne "ARRAY") {
            if (ref($tmpl{'ajax_data'}) eq "HASH") {
                $tmpl{'ajax_data'} = [$tmpl{'ajax_data'}];
            } else {
                $LOG->error("Invalid set AjaxLayout data !");
                $tmpl{'ajax_data'} = [{}];
            }
        }

        foreach my $hash (@{$tmpl{'ajax_data'}}) {
            foreach my $key (keys %defvalue) {
                $hash->{$key} = $defvalue{$key} unless (exists($hash->{$key}));
            }
        }
    }

    $WEB->printAjaxLayout(%tmpl);
}

=head2 B<[Public] setMessenger($tmpl,%tmpl)>

    Flash zprava - deleguje na Libs::Web (uklada se do opts souboru uzivatele). Do stranky ji
    pri pristim printHtmlLayout/printAjaxLayout doplni Libs::Web sam.

=cut

sub setMessenger { my $self = shift; return $WEB->setMessenger(@_); }

=head2 B<[Public] getMessenger()>

    Vrati flash zpravu uzivatele a smaze ji (Libs::User; Libs::Web tuto metodu nema).

=cut

sub getMessenger { my $self = shift; return $USER->getMessenger(@_); }

=head2 B<[Public] existMessenger()>

    Vraci pravdu, kdyz ma uzivatel ulozenou flash zpravu.

=cut

sub existMessenger { my $self = shift; return $WEB->existMessenger(@_); }

# Ostatni metody deleguje na Libs::Web (explicitne ty nejpouzivanejsi, zbytek pres AUTOLOAD).
sub genTmpl               { my $self = shift; return $WEB->genTmpl(@_); }
sub printHttpHeader       { my $self = shift; return $WEB->printHttpHeader(@_); }
sub setIDP                { my $self = shift; return $WEB->setIDP(@_); }
sub getIDP                { my $self = shift; return $WEB->getIDP(@_); }
sub setAjax               { my $self = shift; return $WEB->setAjax(@_); }
sub renderReplaceJSON     { my $self = shift; return $WEB->renderReplaceJSON(@_); }
sub getScriptName         { my $self = shift; return $WEB->getScriptName(@_); }
sub getValue              { my $self = shift; return $WEB->getValue(@_); }
sub convertToRewrite      { my $self = shift; return $WEB->convertToRewrite(@_); }
sub getResourceBundleList { my $self = shift; return $WEB->getResourceBundleList(@_); }

=head2 B<[Private] AUTOLOAD(...)>

    Nezname metody deleguje na Libs::Web.

=cut

sub AUTOLOAD {
    my $self = shift;
    my $name = $AUTOLOAD;
    $name =~ s/.*://;
    return if ($name =~ /^DESTROY$/);
    return $WEB->$name(@_);
}

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
    require Libs::Config;
    require Libs::Log;
    require Libs::Validate;
    require Libs::MyDBI;
    require Libs::Web;
    require Libs::Entities;
    require Libs::User;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $ENTITIES = new Libs::Entities;
    $DBI      = new Libs::MyDBI;
    $WEB      = new Libs::Web;
    $USER     = new Libs::User;
}

1;
