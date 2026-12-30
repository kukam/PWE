package Sites::Responsive::Responsive;

=head1 NAME

Sites::Responsive::Responsive - ukazkovy vzhled s vlastnimi layouty (nahled webu v ramu podle sirky zarizeni)

=cut

use strict;

our ($AUTOLOAD);

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

=head2 B<[Public] new($conf,$log,$validate,$dbi,$entities,$user,$web)>

    Ukazkovy vzhled s vlastnimi layouty Sites/Responsive/layout_header.html a layout_body.html
    (jQuery, Font Awesome a assets/css/responsive.css z enginu). Do stranek se injektuje metodou
    Site_Responsive. Meni jen printHtmlHeader a printHtmlLayout (doplni sve layouty a vychozi
    promenne sablon), vse ostatni deleguje na Libs::Web (AUTOLOAD).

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
        'web_site'      => "responsive",
        'web_index'     => "/responsive",
        'layout_header' => "Sites/Responsive/layout_header.html",
        'layout_body'   => "Sites/Responsive/layout_body.html",
    };

    bless $self, $class;
    return $self;
}

=head2 B<[Public] getDefaultTemplateValues()>

    Vraci hash vychozich promennych sablon (web_site, web_index, layout_body), ktere se doplni
    do kazdeho printHtmlLayout, pokud je stranka sama nepreda.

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

    Vytiskne hlavicku HTML s layoutem vzhledu (pokud stranka nepreda vlastni layout_header).

=cut

sub printHtmlHeader {
    my ($self, %tmpl) = @_;
    $tmpl{'layout_header'} = $self->{'layout_header'} unless (exists($tmpl{'layout_header'}));
    return $WEB->printHtmlHeader(%tmpl);
}

=head2 B<[Public] printHtmlLayout(%tmpl)>

    Doplni vychozi promenne (getDefaultTemplateValues) a vytiskne telo pres Libs::Web.

=cut

sub printHtmlLayout {
    my ($self, %tmpl) = @_;

    my %def = $self->getDefaultTemplateValues();

    # SET default vaules
    foreach my $key (keys %def) {
        $tmpl{$key} = $def{$key} unless (exists($tmpl{$key}));
    }

    return $WEB->printHtmlLayout(%tmpl);
}

=head2 B<[Private] AUTOLOAD(...)>

    Vse ostatni deleguje na Libs::Web - vzhled ma automaticky cele API render vrstvy
    (printHttpHeader, genTmpl, setMessenger, printAjaxLayout, setIDP, url, redirect, ...).

=cut

sub AUTOLOAD {
    my $self = shift;
    my $name = $AUTOLOAD;
    $name =~ s/.*://;
    return if ($name =~ /^DESTROY$/);
    return $WEB->$name(@_);
}

=head2 B<[Private] KOMODO()>

    Mrtvy kod pro IDE (Komodo/VS Code), aby umelo doplnit typy globalnich promennych.
    Nikdy se nevola - prvni prikaz je return.

=cut

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
    require Libs::Config;
    require Libs::Log;
    require Libs::Validate;
    require Libs::MyDBI;
    require Libs::Entities;
    require Libs::User;
    require Libs::Web;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Libs::Web;
}

1;
