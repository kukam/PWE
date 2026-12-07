package Sites::Default::Default;

=head1 NAME

Sites::Default::Default - vzhled webu example-db.web (layout, menu, messenger), fasada nad Libs::Web

=cut

use strict;

our ($AUTOLOAD);

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $SESSION);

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

=head2 B<[Private] Service_Session($service)>

    Injektaz sluzby Session (vola loader) - messenger se uklada do DB session, ne do opts souboru.

=cut

sub Service_Session {
    my ($self, $input) = @_;
    $SESSION = $input;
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

    $tmpl{'messenger'} = $self->getMessenger() if ($self->existMessenger());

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

    $self->setAjax('messenger', $self->getMessenger()) if ($self->existMessenger());

    $WEB->printAjaxLayout(%tmpl);
}

=head2 B<[Public] setMessenger($tmpl,%tmpl)>

    Ulozi flash zpravu (vyrenderovanou sablonu $tmpl) do DB session (Services::Session),
    zobrazi se pri pristim printHtmlLayout/printAjaxLayout.

=cut

sub setMessenger {
    my ($self, $msg, %tmpl) = @_;
    $SESSION->setValue('messenger', $WEB->genTmpl($msg, %tmpl));
}

=head2 B<[Public] getMessenger()>

    Vrati flash zpravu ze session a smaze ji (zobrazi se jen jednou).

=cut

sub getMessenger {
    my $self = shift;
    my $msg = $SESSION->getValue('messenger');
    $SESSION->setValue('messenger', undef);
    return $msg;
}

=head2 B<[Public] existMessenger()>

    Vraci 1/undef podle toho, zda je v session ulozena flash zprava.

=cut

sub existMessenger {
    my $self = shift;
    return $SESSION->existKeyValue('messenger');
}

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
    require Services::Session::Session;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $ENTITIES = new Libs::Entities;
    $DBI      = new Libs::MyDBI;
    $WEB      = new Libs::Web;
    $USER     = new Libs::User;
    $SESSION  = new Services::Session::Session;
}

1;
