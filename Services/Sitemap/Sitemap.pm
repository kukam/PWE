package Services::Sitemap::Sitemap;

=head1 NAME

Services::Sitemap::Sitemap - adresy webu pro sitemap.xml a obsah robots.txt

=cut

use strict;
use POSIX ();

=head1 DESCRIPTION

    Sluzba sklada seznam adres webu pro vyhledavace (protokol sitemaps.org) a text robots.txt.
    Vydava je stranka enginu Pages::sitemap (akce xml a robots).

    Adresy jsou ze dvou mist:

    1) conf sitemap.pages - stranky bez parametru:

       sitemap => { pages => ["default", "kontakt", { page => "cenik", priority => 0.8 }] },

    2) zdroje - sluzby webu, ktere znaji adresy z dat (clanky, produkty). Sluzba se prihlasi
       v injektoru a vraci seznam polozek:

       sub Service_Sitemap {
           my ($self, $sitemap) = @_;
           $sitemap->addSource('clanky', sub { return $self->sitemapEntries(); });
       }

       sub sitemapEntries {
           my $self = shift;
           return [map { { page => 'clanek', func => 'detail', slug => $_->{'slug'}, lastmod => $_->{'changed'} } } @{$self->published()}];
       }

    Polozka je nazev stranky, nebo hash: bud loc (cela adresa, nebo cesta od korene serveru),
    nebo page, func a parametry pro $WEB->absUrl (s conf http.routes tedy hezka adresa);
    volitelne lastmod (epocha nebo "RRRR-MM-DD ..."), changefreq (always, hourly, daily, weekly,
    monthly, yearly, never) a priority (0 az 1). Neplatna polozka se preskoci se zaznamem
    v logu, stejna adresa je v seznamu jednou.

    Seznam ma nejvys sitemap.max_urls adres (vychozi i nejvyssi hodnota 50000 - limit protokolu);
    co je navic, se vynecha se zaznamem [W].

=cut

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

# Nejvyssi pocet adres v jednom souboru sitemap podle protokolu.
my $MAX_URLS = 50000;

my %CHANGEFREQ = map { $_ => 1 } qw(always hourly daily weekly monthly yearly never);

# Klice polozky, ktere nejsou parametry adresy.
my %ENTRY_KEY = map { $_ => 1 } qw(loc lastmod changefreq priority);

=head2 B<[Public] new($conf,$log,$validate,$dbi,$entities,$user,$web)>

    Konstruktor sluzby (vola ho loader pri startu enginu).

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
        'sources' => [],    # [ nazev, funkce ] v poradi prihlaseni
    };

    bless $self, $class;
    return $self;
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
    require Libs::Web;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Libs::Web;
}

=head2 B<[Public] addSource($nazev,$funkce)>

    Prihlasi zdroj adres: $funkce se vola pri kazdem sestaveni seznamu a vraci pole polozek
    (nebo odkaz na pole). Zdroj stejneho nazvu nahradi drive prihlaseny. Vraci 1, pri
    neplatnem argumentu 0.

=cut

sub addSource {
    my ($self, $name, $code) = @_;

    unless (defined($name) and !ref($name) and length($name) and ref($code) eq 'CODE') {
        $LOG->error("Sitemap addSource: nazev zdroje a funkce jsou povinne");
        return 0;
    }

    @{$self->{'sources'}} = grep { $_->[0] ne $name } @{$self->{'sources'}};
    push(@{$self->{'sources'}}, [$name, $code]);
    return 1;
}

=head2 B<[Public] entries()>

    Vraci pole adres webu { loc, lastmod, changefreq, priority } (lastmod, changefreq a priority
    jen kdyz jsou zadane a platne): nejdriv stranky z conf sitemap.pages, pak polozky zdroju
    v poradi prihlaseni. Zdroj, ktery spadne, se zapise do logu a ostatni se pouziji.

=cut

sub entries {
    my $self = shift;

    my $max = $CONF->getValue("sitemap", "max_urls", $MAX_URLS);
    $max = $MAX_URLS unless (defined($max) and !ref($max) and $max =~ /\A[0-9]{1,5}\z/ and $max >= 1 and $max <= $MAX_URLS);

    my (@out, %seen);
    my $skipped = 0;
    my $add     = sub {
        my ($item, $source) = @_;
        my $entry = $self->_entry($item);
        unless ($entry) {
            $LOG->warning("Sitemap: neplatna polozka zdroje $source - preskocena") unless ($self->{'reported'}->{$source}++);
            return;
        }
        return if ($seen{$entry->{'loc'}}++);
        if (@out >= $max) {
            $skipped++;
            return;
        }
        push(@out, $entry);
    };

    my $pages = $CONF->getValue("sitemap", "pages", undef);
    $add->($_, 'sitemap.pages') foreach ((ref($pages) eq 'ARRAY') ? @{$pages} : ());

    foreach my $source (@{$self->{'sources'}}) {
        my ($name, $code) = @{$source};
        my @items = eval {
            local $SIG{__DIE__} = 'DEFAULT';
            my @result = $code->();
            (@result == 1 and ref($result[0]) eq 'ARRAY') ? @{$result[0]} : @result;
        };
        if ($@) {
            (my $error = "$@") =~ s/\s+\z//;
            $LOG->error("Sitemap: zdroj $name spadl - $error");
            next;
        }
        $add->($_, $name) foreach (@items);
    }
    delete $self->{'reported'};

    $LOG->warning("Sitemap: $skipped adres nad limit $max (sitemap.max_urls) se vynechalo") if ($skipped);
    return \@out;
}

=head2 B<[Public] xml()>

    Vraci dokument sitemap (urlset podle sitemaps.org) se vsemi adresami z entries().

=cut

sub xml {
    my $self = shift;

    my $out = qq{<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n};
    foreach my $entry (@{$self->entries()}) {
        $out .= "<url><loc>" . _xmlEscape($entry->{'loc'}) . "</loc>";
        foreach my $key (qw(lastmod changefreq priority)) {
            $out .= "<$key>" . _xmlEscape($entry->{$key}) . "</$key>" if (defined($entry->{$key}));
        }
        $out .= "</url>\n";
    }
    return $out . "</urlset>\n";
}

=head2 B<[Public] robots()>

    Vraci text robots.txt: pravidla pro vsechny roboty a adresu sitemap. conf sitemap.disallow
    (pole cest od korene serveru) = zakazane cesty, bez nej je povoleno vse;
    sitemap.disallow_all => 1 zakaze cely web (zkusebni prostredi) a adresu sitemap neuvadi.

=cut

sub robots {
    my $self = shift;

    my $out = "User-agent: *\n";
    if ($CONF->getValue("sitemap", "disallow_all", 0)) {
        return $out . "Disallow: /\n";
    }

    my $list  = $CONF->getValue("sitemap", "disallow", undef);
    my @paths = grep { defined($_) and !ref($_) and m{\A/[\x21-\x7e]{0,255}\z} } ((ref($list) eq 'ARRAY') ? @{$list} : ());
    $out .= (@paths ? join('', map { "Disallow: $_\n" } @paths) : "Disallow:\n");

    my $sitemap = $WEB->absUrl('page' => 'sitemap', 'func' => 'xml');
    $out .= "\nSitemap: $sitemap\n" if (defined($sitemap) and $sitemap =~ m{\Ahttps?://[\x21-\x7e]+\z});
    return $out;
}

=head2 B<[Public] cacheSeconds()>

    Doba v sekundach, po kterou smi klient a proxy drzet sitemap.xml a robots.txt
    (conf sitemap.cache, vychozi 3600; 0 = neukladat).

=cut

sub cacheSeconds {
    my $self = shift;

    my $cache = $CONF->getValue("sitemap", "cache", 3600);
    return 3600 unless (defined($cache) and !ref($cache) and $cache =~ /\A[0-9]{1,8}\z/);
    return $cache + 0;
}

=head2 B<[Public] fixedBase()>

    Vraci 1, kdyz adresy v sitemap.xml a robots.txt nezavisi na requestu: conf http.base_url je
    adresa se schematem ("https://www.example.cz"). Jinak 0 - schema a host jsou z requestu
    (hlavicka Host) a odpoved do verejne cache nepatri.

=cut

sub fixedBase {
    my $self = shift;

    my $base = $CONF->getValue("http", "base_url", undef);
    return ((defined($base) and !ref($base) and $base =~ m{\Ahttps?://[A-Za-z0-9._\[\]:-]+}i) ? 1 : 0);
}

=head2 B<[Private] _entry($polozka)>

    Prevede polozku (nazev stranky nebo hash, viz DESCRIPTION) na { loc, lastmod, changefreq,
    priority }; neplatnou vraci jako undef. loc je cela adresa bez bilych a ridicich znaku,
    nejvys 2048 znaku.

=cut

sub _entry {
    my ($self, $item) = @_;

    $item = {'page' => $item} if (defined($item) and !ref($item));
    return undef unless (ref($item) eq 'HASH');

    my $loc;
    if (defined($item->{'loc'})) {
        return undef if (ref($item->{'loc'}));
        $loc = (($item->{'loc'} =~ m{\Ahttps?://}i) ? $item->{'loc'} : (($item->{'loc'} =~ m{\A/}) ? $WEB->absUrl($item->{'loc'}) : undef));
    } elsif (defined($item->{'page'}) and !ref($item->{'page'}) and $item->{'page'} =~ /\A[A-Za-z][A-Za-z0-9_]*\z/) {
        my %args = map { $_ => $item->{$_} } grep { !$ENTRY_KEY{$_} } keys %{$item};
        $loc = $WEB->absUrl(%args);
    }
    return undef unless (defined($loc) and length($loc) <= 2048 and $loc =~ m{\Ahttps?://[\x21-\x7e]+\z}i);

    my %entry = ('loc' => $loc);

    my $lastmod = $item->{'lastmod'};
    if (defined($lastmod) and !ref($lastmod)) {
        if ($lastmod =~ /\A[0-9]{9,11}\z/) {
            $entry{'lastmod'} = POSIX::strftime('%Y-%m-%d', gmtime($lastmod));
        } elsif ($lastmod =~ /\A([0-9]{4})-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])(?:[ T].*)?\z/) {
            $entry{'lastmod'} = "$1-$2-$3";
        }
    }

    my $freq = $item->{'changefreq'};
    $entry{'changefreq'} = $freq if (defined($freq) and !ref($freq) and $CHANGEFREQ{$freq});

    my $priority = $item->{'priority'};
    if (defined($priority) and !ref($priority) and $priority =~ /\A(?:0(?:\.[0-9]+)?|1(?:\.0+)?)\z/) {
        $entry{'priority'} = sprintf('%.1f', $priority);
    }

    return \%entry;
}

=head2 B<[Private] _xmlEscape($text)>

    Prevede text pro obsah elementu XML (& < > " ').

=cut

sub _xmlEscape {
    my ($text) = @_;
    $text = '' unless (defined($text));
    $text =~ s/&/&amp;/g;
    $text =~ s/</&lt;/g;
    $text =~ s/>/&gt;/g;
    $text =~ s/"/&quot;/g;
    $text =~ s/'/&apos;/g;
    return $text;
}

1;
