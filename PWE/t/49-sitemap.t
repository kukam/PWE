#!/usr/bin/env perl
# sitemap.xml a robots.txt:
#   A. sluzba Sitemap: polozky z konfigurace a ze zdroju, neplatne polozky, limit, XML, robots
#   B. stranka sitemap: odpovedi, hlavicky, cache, hezke adresy
use strict;
use warnings;

use Test::More;
use FindBin;
use File::Temp qw(tempdir);
use lib "$FindBin::Bin/lib";
use lib "$FindBin::Bin/../tools/lib";
use PWE::TestEnv;
use PWE::TestWeb;

plan skip_all => 'chybi Template / CGI::Fast (spust v kontejneru: make test)' unless (eval { require Template; require CGI::Fast; require PWE::ToolEnv; 1 });
PWE::ToolEnv->import(qw(run_cgi parse_response));

my $ROOT = PWE::TestEnv::root();
my $TMP  = tempdir('pwe-t49-XXXXXX', TMPDIR => 1, CLEANUP => 1);

# Sluzba webu, ktera se prihlasi jako zdroj adres; co vraci, urcuje soubor ramdisk/src (jeden pripad na radek).
my $SOURCE = <<'SRC';
package Services::Clanky::Clanky;

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

sub new {
    my ($class, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;
    $CONF = $conf; $LOG = $log; $WEB = $web; $USER = $user;
    return bless {}, $class;
}

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
}

sub Service_Sitemap {
    my ($self, $sitemap) = @_;
    $self->{'bad1'} = $sitemap->addSource('', sub { return (); });
    $self->{'bad2'} = $sitemap->addSource('x', 'neni funkce');
    $sitemap->addSource('clanky', sub { return ({page => 'STARY'}); });
    $sitemap->addSource('clanky', sub { return $self->entries(); });
    $sitemap->addSource('spadne', sub { die "databaze neni\n"; });
    $sitemap->addSource('seznam', sub { return ({page => 'clanek', func => 'detail', slug => 'ze-seznamu'}, 'kontakt'); });
}

sub entries {
    my $self = shift;
    my $mode = '';
    if (open(my $fh, '<', $CONF->getHome() . "ramdisk/src")) { $mode = <$fh>; close($fh); $mode = '' unless (defined($mode)); chomp($mode); }
    return [map { {page => 'clanek', func => 'detail', slug => "c$_"} } (1 .. 60)] if ($mode eq 'many');
    return [
        {page => 'clanek', func => 'detail', slug => 'prvni', lastmod => 1700000000, changefreq => 'weekly', priority => 0.8},
        {page => 'clanek', func => 'detail', slug => 'druhy & <treti>', lastmod => '2026-03-04 10:20:30', priority => '1.0'},
        {page => 'clanek', func => 'detail', slug => 'prvni'},
        {loc  => '/static/katalog.pdf', lastmod => '2026-01-02', changefreq => 'never', priority => 0},
        {loc  => 'https://jinde.example/a?b=1&c=2'},
        {page => 'clanek', func => 'detail', slug => 'spatna-data', lastmod => 'vcera', changefreq => 'obcas', priority => 7},
        {page => 'clanek', func => 'detail', slug => 'spatna-data-2', lastmod => '2026-13-40', priority => '0.55'},
        {page => 'neni nazev'},
        {loc  => 'ftp://x/y'},
        {loc  => "http://x/a b"},
        {loc  => ['x']},
        {slug => 'bez stranky'},
        ['pole'],
        undef,
        {loc => 'relativni/cesta'},
        {loc => 'https://x.example/' . ('a' x 2100)},
    ];
}

1;
SRC

sub web {
    my ($name, %o) = @_;
    return PWE::TestWeb::create(
        "$TMP/$name",
        name => $name,
        conf => {
            pwe  => {default_page => 'sitemap', default_func => 'xml', core_pages => ["errorPage", "systemPage", "sitemap"], core_services => ["Throttle", "Sitemap"], %{$o{'pwe'} || {}}},
            http => {base_url => 'https://www.example.cz', %{$o{'http'} || {}}},
            sitemap => {pages => ['uvod', {page => 'cenik', priority => 0.5, changefreq => 'monthly'}, 'spatny nazev', {page => 'kontakt', func => 'mapa', mesto => 'Brno'}], max_urls => 50000, cache => 3600, disallow => [], disallow_all => 0, %{$o{'sitemap'} || {}}},
        },
        files => {($o{'nosource'} ? () : ('Services/Clanky/Clanky.pm' => $SOURCE)), %{$o{'files'} || {}}},
    );
}

sub cgi {
    my ($web, %o) = @_;
    my ($out, $err) = run_cgi($web, core => $ROOT, loglevel => 3, %o);
    return {%{parse_response($out)}, raw => $out, log => $err};
}

sub locs { my ($xml) = @_; return [$xml =~ /<loc>([^<]*)<\/loc>/g]; }

my $WEB = web('T49');

# =====================================================================================================
# A + B. obsah sitemap
# =====================================================================================================
{
    my $x = cgi($WEB, query => 'page=sitemap&func=xml');
    is($x->{'status'}, 200, 'sitemap: 200');
    like($x->{'headers'}->{'content-type'}, qr/\Atext\/xml; charset=UTF-8\z/i, 'typ obsahu text/xml');
    like($x->{'headers'}->{'cache-control'}, qr/public/, 'verejna cache');
    like($x->{'headers'}->{'cache-control'}, qr/max-age=3600/, '... na sitemap.cache sekund');
    ok(!exists($x->{'headers'}->{'set-cookie'}), 'bez cookie session');
    like($x->{'headers'}->{'content-disposition'} || 'inline', qr/\Ainline/, 'zobrazuje se, nestahuje');
    ok($x->{'headers'}->{'etag'}, 'odpoved ma ETag');

    my $xml = $x->{'body'};
    like($xml, qr/\A<\?xml version="1\.0" encoding="UTF-8"\?>\n<urlset xmlns="http:\/\/www\.sitemaps\.org\/schemas\/sitemap\/0\.9">\n/, 'hlavicka dokumentu');
    like($xml, qr/<\/urlset>\n\z/, 'konec dokumentu');
    is_deeply(
        locs($xml),
        [
            'https://www.example.cz/pwe.fcgi?page=uvod',
            'https://www.example.cz/pwe.fcgi?page=cenik',
            'https://www.example.cz/pwe.fcgi?page=kontakt&amp;func=mapa&amp;mesto=Brno',
            'https://www.example.cz/pwe.fcgi?page=clanek&amp;func=detail&amp;slug=prvni',
            'https://www.example.cz/pwe.fcgi?page=clanek&amp;func=detail&amp;slug=druhy%20%26%20%3Ctreti%3E',
            'https://www.example.cz/static/katalog.pdf',
            'https://jinde.example/a?b=1&amp;c=2',
            'https://www.example.cz/pwe.fcgi?page=clanek&amp;func=detail&amp;slug=spatna-data',
            'https://www.example.cz/pwe.fcgi?page=clanek&amp;func=detail&amp;slug=spatna-data-2',
            'https://www.example.cz/pwe.fcgi?page=clanek&amp;func=detail&amp;slug=ze-seznamu',
            'https://www.example.cz/pwe.fcgi?page=kontakt',
        ],
        'adresy: stranky z konfigurace, pak zdroje v poradi prihlaseni; neplatne polozky a opakovana adresa vynechany'
    ) or diag($xml);
    like($xml, qr/<url><loc>[^<]*page=cenik<\/loc><changefreq>monthly<\/changefreq><priority>0\.5<\/priority><\/url>/, 'stranka z konfigurace s changefreq a priority');
    like($xml, qr/<url><loc>[^<]*slug=prvni<\/loc><lastmod>2023-11-14<\/lastmod><changefreq>weekly<\/changefreq><priority>0\.8<\/priority><\/url>/, 'lastmod z epochy, changefreq, priority');
    like($xml, qr/treti%3E<\/loc><lastmod>2026-03-04<\/lastmod><priority>1\.0<\/priority><\/url>/, 'lastmod z data s casem');
    like($xml, qr/katalog\.pdf<\/loc><lastmod>2026-01-02<\/lastmod><changefreq>never<\/changefreq><priority>0\.0<\/priority><\/url>/, 'polozka loc s cestou; priority 0');
    like($xml, qr/<url><loc>[^<]*slug=spatna-data<\/loc><\/url>/, 'neplatne lastmod, changefreq a priority se vynechaji, adresa zustava');
    like($xml, qr/slug=spatna-data-2<\/loc><priority>0\.6<\/priority><\/url>/, 'neplatne datum se vynecha; priority na jedno desetinne misto');
    unlike($xml, qr/STARY/, 'zdroj stejneho nazvu nahradil drive prihlaseny');
    unlike($xml, qr/ftp:|a b<|relativni|neni nazev|bez stranky|aaaaaaaaaa/, 'neplatne adresy v dokumentu nejsou');
    unlike($xml, qr/<(?!\/?(?:\?xml|urlset|url|loc|lastmod|changefreq|priority)\b)/, 'dokument ma jen elementy protokolu');

    like($x->{'log'}, qr/\[E\] [^\n]*Sitemap: zdroj spadne spadl - databaze neni/, 'zdroj, ktery spadl, je v logu a ostatni se pouzily');
    like($x->{'log'}, qr/\[W\] [^\n]*Sitemap: neplatna polozka zdroje clanky - preskocena/, 'neplatna polozka zdroje je v logu');
    is(scalar(() = $x->{'log'} =~ /neplatna polozka zdroje clanky/g), 1, '... jednou za sestaveni');
    like($x->{'log'}, qr/\[W\] [^\n]*Sitemap: neplatna polozka zdroje sitemap\.pages/, 'neplatna polozka v konfiguraci je v logu');
    like($x->{'log'}, qr/\[E\] [^\n]*Sitemap addSource: nazev zdroje a funkce jsou povinne/, 'neplatne prihlaseni zdroje je v logu');

    # podmineny request
    my $y = cgi($WEB, query => 'page=sitemap&func=xml', env => {HTTP_IF_NONE_MATCH => $x->{'headers'}->{'etag'}});
    is($y->{'status'}, 304, 'podmineny request: 304');

    # limit poctu adres
    PWE::TestWeb::put("${WEB}ramdisk/src", "many\n");
    $x = cgi($WEB, query => 'page=sitemap&func=xml', env => {PWE_CONF_sitemap_max_urls => 10});
    is(scalar(@{locs($x->{'body'})}), 10, 'sitemap.max_urls omezuje pocet adres');
    like($x->{'log'}, qr/\[W\] [^\n]*Sitemap: 55 adres nad limit 10 \(sitemap\.max_urls\) se vynechalo/, '... a pocet vynechanych je v logu');
    $x = cgi($WEB, query => 'page=sitemap&func=xml', env => {PWE_CONF_sitemap_max_urls => 999999});
    is(scalar(@{locs($x->{'body'})}), 65, 'neplatny limit = vychozi (vsechny adresy)');
    unlink("${WEB}ramdisk/src");

    # cache
    $x = cgi($WEB, query => 'page=sitemap&func=xml', env => {PWE_CONF_sitemap_cache => 0});
    like($x->{'headers'}->{'cache-control'}, qr/no-store/, 'sitemap.cache 0: no-store');
    $x = cgi($WEB, query => 'page=sitemap&func=xml', env => {PWE_CONF_sitemap_cache => 'abc'});
    like($x->{'headers'}->{'cache-control'}, qr/max-age=3600/, 'neplatne sitemap.cache: vychozi hodina');

    # POST a neznama akce
    $x = cgi($WEB, query => 'page=sitemap&func=neni');
    is($x->{'status'}, 404, 'neznama akce stranky sitemap: 404');
}

# =====================================================================================================
# robots.txt
# =====================================================================================================
{
    my $x = cgi($WEB, query => 'page=sitemap&func=robots');
    is($x->{'status'}, 200, 'robots: 200');
    like($x->{'headers'}->{'content-type'}, qr/\Atext\/plain; charset=UTF-8\z/i, 'typ obsahu text/plain');
    ok(!exists($x->{'headers'}->{'set-cookie'}), 'bez cookie session');
    is($x->{'body'}, "User-agent: *\nDisallow:\n\nSitemap: https://www.example.cz/pwe.fcgi?page=sitemap&func=xml\n", 'vse povoleno a adresa sitemap');

    my $D = web('T49dis', sitemap => {disallow => ['/pwe.fcgi?page=admin', '/tmp/', 'bez-lomitka', "/a b", "/x\ny", ['x'], undef, '/ok']});
    $x = cgi($D, query => 'page=sitemap&func=robots');
    is($x->{'body'}, "User-agent: *\nDisallow: /pwe.fcgi?page=admin\nDisallow: /tmp/\nDisallow: /ok\n\nSitemap: https://www.example.cz/pwe.fcgi?page=sitemap&func=xml\n", 'sitemap.disallow: jen platne cesty');

    my $A = web('T49all', sitemap => {disallow_all => 1, disallow => ['/x']});
    $x = cgi($A, query => 'page=sitemap&func=robots');
    is($x->{'body'}, "User-agent: *\nDisallow: /\n", 'sitemap.disallow_all: cely web zakazan, bez adresy sitemap');
}

# =====================================================================================================
# hezke adresy
# =====================================================================================================
{
    my $R = web(
        'T49routes',
        http => {routes => [{path => '/sitemap.xml', page => 'sitemap', func => 'xml'}, {path => '/robots.txt', page => 'sitemap', func => 'robots'}, {path => '/clanek/:slug', page => 'clanek', func => 'detail'}]},
    );
    my $x = cgi($R, script => '/sitemap.xml');
    is($x->{'status'}, 200, '/sitemap.xml: 200');
    like($x->{'body'}, qr/<loc>https:\/\/www\.example\.cz\/clanek\/prvni<\/loc>/, 'adresy v sitemap jsou hezke');
    like($x->{'body'}, qr/<loc>https:\/\/www\.example\.cz\/pwe\.fcgi\?page=uvod<\/loc>/, 'stranka bez cesty ma adresu skriptu');
    $x = cgi($R, script => '/robots.txt');
    is($x->{'body'}, "User-agent: *\nDisallow:\n\nSitemap: https://www.example.cz/sitemap.xml\n", '/robots.txt odkazuje na /sitemap.xml');

    # staticky soubor robots.txt ve webu ma prednost pred cestou
    PWE::TestWeb::put("${R}robots.txt", "User-agent: *\nDisallow: /staticky\n");
    $x = cgi($R, script => '/robots.txt', env => {PWE_CONF_pwe_assets_file => 'robots.txt'});
    unlike($x->{'body'}, qr/Sitemap:/, 'soubor robots.txt ve webu ma prednost pred strankou');
}

# =====================================================================================================
# bez zdroju, bez hostu, bez sluzby
# =====================================================================================================
{
    my $N = web('T49nosrc', nosource => 1, sitemap => {pages => []});
    my $x = cgi($N, query => 'page=sitemap&func=xml');
    is($x->{'body'}, qq{<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n</urlset>\n}, 'bez stranek a zdroju: prazdny seznam');

    my $H = web('T49host', nosource => 1, http => {base_url => ''});
    $x = cgi($H, query => 'page=sitemap&func=xml', env => {HTTP_HOST => 'shop.example.org', HTTPS => 'on'});
    like($x->{'body'}, qr/<loc>https:\/\/shop\.example\.org\/pwe\.fcgi\?page=uvod<\/loc>/, 'bez http.base_url: schema a host requestu');
    like($x->{'headers'}->{'cache-control'}, qr/\Aprivate\b/, '... takova odpoved neni pro verejnou cache');
    unlike($x->{'headers'}->{'cache-control'}, qr/public/, '... (bez public)');
    $x = cgi($H, query => 'page=sitemap&func=robots', env => {HTTP_HOST => 'shop.example.org', HTTPS => 'on'});
    like($x->{'body'}, qr{^Sitemap: https://shop\.example\.org/}m, 'robots.txt bez http.base_url: adresa sitemap z requestu');
    like($x->{'headers'}->{'cache-control'}, qr/\Aprivate\b/, '... take jen pro prohlizec');
    foreach my $base ('www.example.cz', 'www.example.cz:8443') {
        $x = cgi($H, query => 'page=sitemap&func=xml', env => {HTTP_HOST => 'shop.example.org', PWE_CONF_http_base_url => $base});
        like($x->{'headers'}->{'cache-control'}, qr/\Aprivate\b/, "http.base_url bez schematu ($base): host je z requestu, odpoved jen pro prohlizec");
    }
    $x = cgi($H, query => 'page=sitemap&func=xml', env => {HTTP_HOST => 'shop.example.org', PWE_CONF_http_base_url => 'www.example.cz', PWE_CONF_sitemap_cache => 0});
    like($x->{'headers'}->{'cache-control'}, qr/no-store/, 'sitemap.cache 0 ma prednost');
    $x = cgi($H, query => 'page=sitemap&func=xml', env => {HTTP_HOST => 'shop.example.org', PWE_CONF_http_base_url => 'https://www.example.cz'});
    like($x->{'headers'}->{'cache-control'}, qr/public/, 'http.base_url se schematem: verejna cache');
    like($x->{'body'}, qr{<loc>https://www\.example\.cz/}, '... a adresy nezavisi na hlavicce Host');
    $x = cgi($H, query => 'page=sitemap&func=xml', env => {HTTP_HOST => 'evil.example"><x'});
    unlike($x->{'body'}, qr/evil|<x/, 'neplatna hlavicka Host se do adres nedostane');

    my $S = web('T49nosvc', nosource => 1, pwe => {core_services => ["Throttle"]});
    $x = cgi($S, query => 'page=sitemap&func=xml');
    is($x->{'status'}, 404, 'bez sluzby Sitemap v pwe.core_services se stranka nenacte');
    like($x->{'log'}, qr/\[E\] [^\n]*registred service object Sitemap not exist/, '... s chybou v logu');
}

done_testing();
