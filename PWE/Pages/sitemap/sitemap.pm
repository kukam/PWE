package Pages::sitemap::sitemap;

=head1 NAME

Pages::sitemap::sitemap - sitemap.xml a robots.txt webu

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);
my ($SITEMAP);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Stranka vydava seznam adres webu pro vyhledavace (akce xml) a robots.txt (akce robots);
    obsah sklada sluzba Sitemap (conf sekce sitemap). Adresy: ?page=sitemap&func=xml
    a ?page=sitemap&func=robots, s conf http.routes /sitemap.xml a /robots.txt:

    http => { routes => [
        { path => '/sitemap.xml', page => 'sitemap', func => 'xml' },
        { path => '/robots.txt',  page => 'sitemap', func => 'robots' },
    ] },

    Odpovedi jsou stejne pro vsechny navstevniky a neposilaji cookie session. Do verejne cache
    (sitemap.cache sekund) smi, kdyz je conf http.base_url adresa se schematem - jinak se schema
    a host adres berou z requestu a odpoved drzi jen prohlizec.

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

    $self->{'func'}->{'xml'}    = [];
    $self->{'func'}->{'robots'} = [];

    bless $self, $class;
    return $self;
}

=head2 B<[Private] Service_Sitemap($sluzba)>

    Injektaz sluzby Sitemap (vola loader).

=cut

sub Service_Sitemap {
    my ($self, $input) = @_;
    $SITEMAP = $input;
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
    require Services::Sitemap::Sitemap;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Libs::Web;
    $SITEMAP  = new Services::Sitemap::Sitemap;
}

=head2 B<[Public] xml()>

    Akce: dokument sitemap se vsemi adresami webu.

=cut

sub xml {
    my $self = shift;
    return $self->respond($SITEMAP->xml(), 'sitemap.xml', 'text/xml; charset=UTF-8');
}

=head2 B<[Public] robots()>

    Akce: robots.txt s pravidly pro roboty a adresou sitemap.

=cut

sub robots {
    my $self = shift;
    return $self->respond($SITEMAP->robots(), 'robots.txt', 'text/plain; charset=UTF-8');
}

=head2 B<[Private] respond($obsah,$nazev,$typ)>

    Odesle obsah k zobrazeni s hlavickami pro verejnou cache (sitemap.cache sekund, 0 = neukladat).
    Odpoved s adresami slozenymi z hlavicky Host requestu ($SITEMAP->fixedBase je 0) smi drzet jen
    prohlizec.

=cut

sub respond {
    my ($self, $content, $name, $type) = @_;

    my $cache = $SITEMAP->cacheSeconds();
    $cache = 'private' if ($cache and !$SITEMAP->fixedBase());

    # bez Content-Disposition: sendData posila XML jako prilohu, obsah sitemap sklada sluzba sama
    return $WEB->sendData(
        $content,
        'name'    => $name,
        'type'    => $type,
        'cache'   => ($cache ? $cache : 'no-store'),
        'cookie'  => 0,
        'headers' => {'Content-Disposition' => undef},
    );
}

1;
