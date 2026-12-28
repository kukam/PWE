#!/usr/bin/env perl
# Hezke adresy (conf http.routes):
#   A. tabulka cest: zapis, neplatne zaznamy, matchRoute
#   B. cely engine: cesta -> stranka, akce a parametry; prednosti, metody, CSRF, 404
#   C. adresy: $WEB->url, routeUrl, absUrl, promenna script_name, strankovani, presmerovani
#   D. http.routes_redirect: stara adresa -> 301 na hezkou
#   E. web bez http.routes se nemeni; make check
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
my $TMP  = tempdir('pwe-t50-XXXXXX', TMPDIR => 1, CLEANUP => 1);

my $PAGE = <<'PAGE';
package Pages::__NAME__::__NAME__;

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

sub new {
    my ($class, $self, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI = $dbi; $LOG = $log; $CONF = $conf; $USER = $user;
    $WEB = $web; $VALIDATE = $validate; $ENTITIES = $entities;

    $self->{'func'}->{$_} = [] foreach (qw(default detail save urls tmpl go secret));
    $self->{'func'}->{'secret'}  = ['admin'];
    $self->{'method'}->{'save'}  = ['POST'];
    $self->{'error'}->{'detail'} = 'error';
    $self->{'rules'}->{'detail'}->{'slug'} = [['is_regx', 'error_slug', 'parameter', qr/\A[a-z0-9-]{1,64}\z/]];

    bless $self, $class;
    return $self;
}

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
}

# Vypise, co akce z requestu vidi: stranku, akci a vsechny parametry.
sub show {
    my ($self, $what) = @_;
    my $p = $USER->getParams();
    my @out = ("ACTION __NAME__:$what", "page=" . $USER->getValue("page", undef, ''), "func=" . $USER->getValue("func", undef, ''));
    push(@out, "param.$_=" . join('|', map { defined($_) ? $_ : '' } @{$p->{$_}})) foreach (sort keys %{$p});
    $WEB->printHttpHeader('type' => 'plain');
    print join("\n", @out), "\n";
    return;
}

sub default { return $_[0]->show('default'); }
sub detail  { return $_[0]->show('detail'); }
sub save    { return $_[0]->show('save'); }
sub secret  { return $_[0]->show('secret'); }
sub error   { $WEB->printHttpHeader('type' => 'plain', 'status' => 404); print "SPATNY SLUG\n"; return; }

# Adresy sestavene v Perlu: jeden radek "nazev=adresa".
sub urls {
    my @case = (
        ['detail'    => [page => 'clanek',  func => 'detail', slug => 'abc']],
        ['query'     => [page => 'clanek',  func => 'detail', slug => 'abc', x => 1, a => 'b c']],
        ['array'     => [page => 'clanek',  func => 'detail', slug => 'abc', tag => ['x', 'y']]],
        ['escape'    => [page => 'clanek',  func => 'detail', slug => "\xc5\xbelut\xc3\xbd k\xc5\xaf\xc5\x88?#%"]],
        ['slash'     => [page => 'clanek',  func => 'detail', slug => 'a/b']],
        ['backslash' => [page => 'clanek',  func => 'detail', slug => 'a\\b']],
        ['empty'     => [page => 'clanek',  func => 'detail', slug => '']],
        ['dots'      => [page => 'clanek',  func => 'detail', slug => '..']],
        ['noslug'    => [page => 'clanek',  func => 'detail']],
        ['refslug'   => [page => 'clanek',  func => 'detail', slug => ['a', 'b']]],
        ['newline'   => [page => 'clanek',  func => 'detail', slug => "a\nb"]],
        ['list'      => [page => 'katalog', slug => 'boty']],
        ['listpage'  => [page => 'katalog', slug => 'boty', strana => 3, razeni => 'cena']],
        ['listdef'   => [page => 'katalog', func => 'default', slug => 'boty']],
        ['static'    => [page => 'kontakt']],
        ['staticq'   => [page => 'kontakt', ok => 1]],
        ['second'    => [page => 'clanek',  func => 'default']],
        ['nofunc'    => [page => 'clanek',  func => 'save', slug => 'abc']],
        ['noroute'   => [page => 'jina',    func => 'default', id => 5]],
        ['nopage'    => [func => 'detail',  slug => 'abc']],
        ['none'      => []],
        ['utf'       => [page => 'kontakt', func => 'detail']],
    );
    my @out;
    foreach my $c (@case) {
        my $route = $WEB->routeUrl(@{$c->[1]});
        push(@out, "$c->[0]=" . $WEB->url(@{$c->[1]}));
        push(@out, "$c->[0].route=" . (defined($route) ? $route : 'undef'));
    }
    push(@out, "abs.detail=" . $WEB->absUrl(page => 'clanek', func => 'detail', slug => 'abc', x => 1));
    push(@out, "abs.noroute=" . $WEB->absUrl(page => 'jina'));
    push(@out, "abs.none=" . $WEB->absUrl());
    push(@out, "abs.file=" . $WEB->absUrl('static/a.png'));
    push(@out, "script=" . $WEB->getScriptName());
    $WEB->printHttpHeader('type' => 'plain');
    print join("\n", @out), "\n";
    return;
}

sub tmpl {
    my $pager = $WEB->paginate(total => 95, per_page => 10, page => $USER->getParam('strana', 0, 1));
    $WEB->setIDP("__NAME__");
    $WEB->printHttpHeader();
    $WEB->printHtmlLayout(html_main => "Pages/__NAME__/main.html", pager => $pager);
    return;
}

sub go {
    $WEB->redirect($WEB->url(page => 'clanek', func => 'detail', slug => 'cil', z => 1));
    return;
}

1;
PAGE

my $MAIN = <<'TMPL';
<p id="sn">[% script_name | html %]</p>
<link id="wr" href="[% web_root | html %]static/a.css">
<a id="u1" href="[% pwe.url(page='clanek', func='detail', slug='a b') | html %]">x</a>
<a id="u2" href="[% pwe.url(page='jina', id=5) | html %]">x</a>
<a id="u3" href="[% pwe.abs_url(page='kontakt') | html %]">x</a>
<form id="f" action="[% script_name | html %]" method="post"><input type="hidden" name="page" value="clanek"></form>
[% INCLUDE templates/pagination.html pager=pager param='strana' args={ page='katalog', slug='boty' } %]
TMPL

my $RB = <<'RB';
[% SET rb.x.title = "T50" %]

RB

my @ROUTES = (
    {path => '/clanek/:slug',             page => 'clanek',  func => 'detail'},
    {path => '/kategorie/:slug/:strana?', page => 'katalog', func => 'default'},
    {path => '/kontakt',                  page => 'kontakt'},
    {path => '/clanky/',                  page => 'clanek',  func => 'default'},
    {path => '/admin/tajne',              page => 'clanek',  func => 'secret'},
    {path => '/ulozit/:slug',             page => 'katalog', func => 'save'},
    {path => "/n\xc3\xa1zory/:id",        page => 'kontakt', func => 'detail'},
    {path => '/soubory/:name',            page => 'kontakt', func => 'save'},
);

sub page_files {
    my %f;
    foreach my $name (@_) {
        (my $src = $PAGE) =~ s/__NAME__/$name/g;
        $f{"Pages/$name/$name.pm"}    = $src;
        $f{"Pages/$name/rb.tmpl"}     = $RB;
        $f{"Pages/$name/main.html"}   = $MAIN;
    }
    return %f;
}

sub web {
    my ($name, %o) = @_;
    return PWE::TestWeb::create(
        "$TMP/$name",
        name => $name,
        conf => {
            pwe  => {default_page => 'kontakt', utf8_check => 1, maintenance => 0, %{$o{'pwe'} || {}}},
            http => {(exists($o{'routes'}) ? (routes => $o{'routes'}) : ()), routes_redirect => 0, %{$o{'http'} || {}}},
        },
        files => {page_files(qw(clanek katalog kontakt jina)), %{$o{'files'} || {}}},
    );
}

sub cgi {
    my ($web, %o) = @_;
    my ($out, $err) = run_cgi($web, core => $ROOT, loglevel => 3, %o);
    my $r = {%{parse_response($out)}, raw => $out, log => $err};
    return $r;
}

# Telo odpovedi akce show jako hash.
sub seen {
    my ($x) = @_;
    return {map { /\A([^=]+)=(.*)\z/s ? ($1 => $2) : ($_ => 1) } split(/\n/, defined($x->{'body'}) ? $x->{'body'} : '')};
}

my $WEB = web('T50', routes => \@ROUTES, files => {'static/info.txt' => "STATICKY SOUBOR\n", 'soubory/skutecny.txt' => "SOUBOR V ADRESARI CESTY\n"});

# =====================================================================================================
# A. tabulka cest
# =====================================================================================================
{
    my $E = PWE::TestEnv->boot(app => $WEB, core => $ROOT);
    my $W = $E->{'WEB'};
    PWE::TestEnv::request($E, page => 'kontakt', func => 'default');

    my $m = sub { my $r = $W->matchRoute($_[0]); return (defined($r) ? join(' ', "$r->{'page'}:$r->{'func'}", map { "$_=$r->{'params'}->{$_}" } sort keys %{$r->{'params'}}) : 'undef'); };

    is($m->('/clanek/abc'),              'clanek:detail slug=abc',             'pevna cast a parametr');
    is($m->('/clanek/abc/'),             'clanek:detail slug=abc',             'koncove lomitko se nebere v potaz');
    is($m->('/kategorie/boty'),          'katalog:default slug=boty',          'nepovinna posledni cast chybi');
    is($m->('/kategorie/boty/3'),        'katalog:default slug=boty strana=3', 'nepovinna posledni cast je');
    is($m->('/kontakt'),                 'kontakt:default',                    'pevna cesta; func vychozi default');
    is($m->('/clanky'),                  'clanek:default',                     'cesta zapsana s koncovym lomitkem');
    is($m->("/n\xc3\xa1zory/7"),         'kontakt:detail id=7',                'pevna cast s diakritikou (UTF-8)');
    is($m->('/clanek/a b+c%20d'),        'clanek:detail slug=a b+c%20d',       'hodnota se bere tak, jak prisla (uz dekodovana)');
    is($m->('/clanek/.skryty'),          'clanek:detail slug=.skryty',         'hodnota zacinajici teckou');

    is($m->('/clanek'),                  'undef', 'chybi povinna cast');
    is($m->('/clanek/'),                 'undef', '... ani s lomitkem');
    is($m->('/clanek/abc/dalsi'),        'undef', 'cast navic');
    is($m->('/kategorie/boty/3/4'),      'undef', 'cast za nepovinnou');
    is($m->('/kategorie'),               'undef', 'nepovinna je jen posledni cast');
    is($m->('/Clanek/abc'),              'undef', 'pevna cast rozlisuje velikost pismen');
    is($m->('/clanek//abc'),             'undef', 'prazdna cast cesty');
    is($m->('/clanek/..'),               'undef', 'cast ..');
    is($m->('/clanek/.'),                'undef', 'cast .');
    is($m->('/./clanek/abc'),            'undef', 'cast . uprostred');
    is($m->("/clanek/a\x00b"),           'undef', 'znak NUL');
    is($m->('clanek/abc'),               'undef', 'cesta bez uvodniho lomitka');
    is($m->('/'),                        'undef', 'koren webu');
    is($m->(''),                         'undef', 'prazdna cesta');
    is($m->(undef),                      'undef', 'undef');
    is($m->(['x']),                      'undef', 'odkaz misto cesty');
    is($m->('/neni/abc'),                'undef', 'neznama cesta');
    is($m->('/clanek/' . ('a' x 3000)),  'undef', 'prilis dlouha cesta');
    is($W->matchRoute('/kontakt')->{'path'}, '/kontakt', 'vysledek nese zapis cesty z konfigurace');
    PWE::TestEnv::finish($E);
}

# ---- neplatne zaznamy se preskoci a jsou v logu
{
    my @bad = (
        [{path => 'clanek/:slug', page => 'clanek'},                 'path musi zacinat lomitkem'],
        [{path => '/',            page => 'clanek'},                 'path musi zacinat lomitkem'],
        [{path => '//x',          page => 'clanek'},                 'path musi zacinat lomitkem'],
        [{page => 'clanek'},                                         'path musi zacinat lomitkem'],
        [{path => '/a/:x/:x',     page => 'clanek'},                 'parametr x je v ceste dvakrat'],
        [{path => '/a/:x?/b',     page => 'clanek'},                 'nepovinna smi byt jen posledni cast'],
        [{path => '/a/:page',     page => 'clanek'},                 'parametr se nesmi jmenovat page'],
        [{path => '/a/:func',     page => 'clanek'},                 'parametr se nesmi jmenovat func'],
        [{path => '/a/:1x',       page => 'clanek'},                 'neplatna cast cesty'],
        [{path => '/a/b:c',       page => 'clanek'},                 'neplatna cast cesty'],
        [{path => '/a/../b',      page => 'clanek'},                 'neplatna cast cesty'],
        [{path => '/a//b',        page => 'clanek'},                 'neplatna cast cesty'],
        [{path => '/a b',         page => 'clanek'},                 'neplatna cast cesty'],
        [{path => '/a%20b',       page => 'clanek'},                 'neplatna cast cesty'],
        [{path => '/a?b',         page => 'clanek'},                 'neplatna cast cesty'],
        [{path => '/ok1',         page => 'neni-nazev'},             'page neni nazev stranky'],
        [{path => '/ok2'},                                           'page neni nazev stranky'],
        [{path => '/ok3',         page => 'clanek', func => 'a-b'},  'func neni nazev akce'],
        ['retezec',                                                  'path musi zacinat lomitkem'],
    );
    my $B = web('T50bad', routes => [(map { $_->[0] } @bad), {path => '/dobra/:id', page => 'clanek', func => 'detail'}]);
    my $x = cgi($B, script => '/dobra/abc');
    is(seen($x)->{'param.id'}, 'abc', 'platny zaznam za neplatnymi funguje');
    my $n = 0;
    foreach my $b (@bad) {
        $n++;
        like($x->{'log'}, qr/\[E\] [^\n]*http\.routes: zaznam c\. $n \([^\n]*\) se nepouzije - \Q$b->[1]\E/, "neplatny zaznam c. $n: $b->[1]");
    }
    is(scalar(() = $x->{'log'} =~ /http\.routes: zaznam/g), scalar(@bad), 'kazdy neplatny zaznam je v logu jednou');
    $x = cgi($B, script => '/ok1');
    is($x->{'status'}, 404, 'neplatny zaznam cestu neobsluhuje');

    my $N = web('T50notarray', routes => {path => '/x', page => 'clanek'});
    $x = cgi($N, script => '/x');
    is($x->{'status'}, 404, 'http.routes, ktere neni pole, se nepouzije');
}

# =====================================================================================================
# B. cely engine
# =====================================================================================================
{
    my $x = cgi($WEB, script => '/clanek/prvni-clanek');
    is($x->{'status'}, 200, 'hezka adresa: 200');
    my $s = seen($x);
    ok($s->{'ACTION clanek:detail'}, 'cesta urcila stranku a akci');
    is($s->{'page'},       'clanek',       '$USER zna stranku');
    is($s->{'func'},       'detail',       '$USER zna akci');
    is($s->{'param.slug'}, 'prvni-clanek', 'cast cesty je parametr requestu');
    is($s->{'param.page'}, 'clanek',       'parametr page odpovida ceste');
    is($s->{'param.func'}, 'detail',       'parametr func odpovida ceste');
    like($x->{'log'}, qr/Page printed : [^\n]*page:clanek func:detail result:'200, OK' script:'\/clanek\/prvni-clanek'/, 'zaznam requestu nese stranku, akci i puvodni cestu');

    # query string: ostatni parametry zustavaji, cesta ma prednost
    $x = cgi($WEB, script => '/clanek/abc', query => 'x=1&slug=podvrh&page=jina&func=default&tag=a&tag=b');
    $s = seen($x);
    ok($s->{'ACTION clanek:detail'}, 'page a func z query stringu cestu neprebiji');
    is($s->{'param.slug'}, 'abc',    'cast cesty ma prednost pred stejnojmennym parametrem');
    is($s->{'param.x'},    '1',      'ostatni parametry query stringu zustavaji');
    is($s->{'param.tag'},  'a|b',    '... i opakovane');
    is($s->{'param.page'}, 'clanek', 'parametr page je stranka z cesty');

    $x = cgi($WEB, script => '/kategorie/boty');
    $s = seen($x);
    ok($s->{'ACTION katalog:default'}, 'cesta s nepovinnou casti, bez ni');
    ok(!exists($s->{'param.strana'}), '... parametr nepovinne casti neni');
    $x = cgi($WEB, script => '/kategorie/boty/3/');
    is(seen($x)->{'param.strana'}, '3', 'nepovinna cast a koncove lomitko');
    $x = cgi($WEB, script => '/kontakt');
    ok(seen($x)->{'ACTION kontakt:default'}, 'pevna cesta');
    $x = cgi($WEB, script => "/n\xc3\xa1zory/15");
    is(seen($x)->{'param.id'}, '15', 'cesta s diakritikou');

    # deklarativni validace parametru z cesty
    $x = cgi($WEB, script => '/clanek/Velka_Pismena');
    is($x->{'status'}, 404, 'parametr z cesty prochazi validaci stranky (metoda error -> 404)');
    like($x->{'body'}, qr/SPATNY SLUG/, '... odpoved chybove metody');

    # neplatne UTF-8 v casti cesty
    $x = cgi($WEB, script => "/kategorie/\xff\xfe");
    is($x->{'status'}, 400, 'neplatne UTF-8 v casti cesty: 400');

    # bez shody
    $x = cgi($WEB, script => '/clanek/abc/navic');
    is($x->{'status'}, 404, 'cesta bez shody: 404');
    $x = cgi($WEB, script => '/neni');
    is($x->{'status'}, 404, 'neznama cesta: 404');
    $x = cgi($WEB, script => '/clanek/../kontakt');
    like($x->{'status'}, qr/\A40[134]\z/, 'cesta s ..: odmitnuta jako dosud');
    unlike($x->{'body'}, qr/ACTION/, '... akce se nezavolala');

    # existujici soubor ma prednost pred cestou
    $x = cgi($WEB, script => '/soubory/skutecny.txt');
    unlike($x->{'body'}, qr/ACTION/, 'existujici soubor ma prednost: akce z cesty se nezavola');
    $x = cgi($WEB, script => '/soubory/neni.txt', method => 'POST', post => 'a=1');
    ok(seen($x)->{'ACTION kontakt:save'}, 'stejna cesta bez souboru vede na stranku');
    $x = cgi($WEB, script => '/static/info.txt');
    like($x->{'body'}, qr/STATICKY SOUBOR/, 'staticke soubory se vydavaji dal');

    # stranka bez cesty a koren
    $x = cgi($WEB, query => 'page=jina&func=detail&slug=x');
    ok(seen($x)->{'ACTION jina:detail'}, 'adresa ?page=..&func=.. funguje dal');
    $x = cgi($WEB, query => 'page=clanek&func=detail&slug=abc');
    ok(seen($x)->{'ACTION clanek:detail'}, '... i pro stranku, ktera hezkou adresu ma');
    $x = cgi($WEB, query => '');
    ok(seen($x)->{'ACTION kontakt:default'}, 'koren webu = vychozi stranka');

    # metody, prava, CSRF
    $x = cgi($WEB, script => '/ulozit/abc');
    is($x->{'status'}, 405, 'akce jen pro POST na hezke adrese: GET -> 405');
    like($x->{'headers'}->{'allow'}, qr/POST/, '... s hlavickou Allow');
    $x = cgi($WEB, script => '/ulozit/abc', method => 'POST', post => 'nazev=N&slug=podvrh');
    $s = seen($x);
    ok($s->{'ACTION katalog:save'}, 'POST na hezkou adresu');
    is($s->{'param.slug'},  'abc', '... cast cesty ma prednost pred polem formulare');
    is($s->{'param.nazev'}, 'N',   '... pole formulare');
    $x = cgi($WEB, script => '/ulozit/abc', method => 'OPTIONS');
    is($x->{'status'}, 204, 'OPTIONS na hezke adrese');
    like($x->{'headers'}->{'allow'}, qr/POST/, '... Allow podle akce z cesty');
    $x = cgi($WEB, script => '/clanek/abc', method => 'HEAD');
    is($x->{'status'}, 200, 'HEAD na hezke adrese');
    is($x->{'body'}, '', '... bez tela');
    $x = cgi($WEB, script => '/admin/tajne');
    like($x->{'status'}, qr/\A40[13]\z/, 'prava akce plati i na hezke adrese');
    unlike($x->{'body'}, qr/ACTION/, '... akce se nezavolala');

    my $C = web('T50csrf', routes => \@ROUTES, http => {csrf_check => 1});
    $x = cgi($C, script => '/ulozit/abc', method => 'POST', post => 'nazev=N');
    is($x->{'status'}, 403, 'POST na hezkou adresu bez tokenu: 403');

    # udrzba
    $x = cgi($WEB, script => '/clanek/abc', env => {PWE_CONF_pwe_maintenance => 1});
    is($x->{'status'}, 503, 'rezim udrzby plati i pro hezke adresy');
    unlike($x->{'body'}, qr/ACTION/, '... akce se nezavolala');

    # skript zavolany prepisem adresy (Apache): cesta v REQUEST_URI
    $x = cgi($WEB, env => {REQUEST_URI => '/clanek/z-uri?x=1'}, query => 'x=1');
    $s = seen($x);
    ok($s->{'ACTION clanek:detail'}, 'REQUEST_URI: cesta prepsana na skript');
    is($s->{'param.slug'}, 'z-uri', '... parametr z cesty');
    is($s->{'param.x'},    '1',     '... parametr z query stringu');
    $x = cgi($WEB, query => '', env => {REQUEST_URI => '/kategorie/a%20b%C5%BE'});
    is(seen($x)->{'param.slug'}, "a b\xc5\xbe", 'REQUEST_URI se dekoduje z procent');
    $x = cgi($WEB, query => '', env => {REQUEST_URI => '/clanek/a%2Fb'});
    ok(seen($x)->{'ACTION kontakt:default'}, 'zakodovane lomitko je po dekodovani dalsi cast: bez shody plati skript');
    $x = cgi($WEB, query => '', env => {REQUEST_URI => '/clanek/%zz'});
    ok(seen($x)->{'ACTION kontakt:default'}, 'neplatne kodovani v REQUEST_URI: bez shody');
    $x = cgi($WEB, query => '', env => {REQUEST_URI => '/clanek/%2E%2E'});
    ok(seen($x)->{'ACTION kontakt:default'}, 'zakodovane .. v REQUEST_URI: bez shody');
    $x = cgi($WEB, env => {REQUEST_URI => '/pwe.fcgi?page=clanek&func=detail&slug=q'}, query => 'page=clanek&func=detail&slug=q');
    is(seen($x)->{'param.slug'}, 'q', 'adresa skriptu v REQUEST_URI: plati query string');
    $x = cgi($WEB, env => {REQUEST_URI => '/?page=jina'}, query => 'page=jina');
    ok(seen($x)->{'ACTION jina:default'}, 'koren v REQUEST_URI: plati query string');

    # web v podadresari
    my $S = web('T50sub', routes => \@ROUTES, http => {http_host_path => '/app/'});
    $x = cgi($S, script => '/app/clanek/abc');
    is(seen($x)->{'param.slug'}, 'abc', 'web v podadresari: cesta za http.http_host_path');
    $x = cgi($S, script => '/clanek/abc');
    is($x->{'status'}, 404, 'web v podadresari: cesta mimo nej neodpovida');
    $x = cgi($S, query => 'page=clanek&func=urls');
    my $u = seen($x);
    is($u->{'detail'},      '/app/clanek/abc',                        'web v podadresari: url() s cestou webu');
    like(cgi($S, query => 'page=katalog&func=tmpl')->{'body'}, qr/<link id="wr" href="\/app\/static\/a\.css">/, 'web v podadresari: web_root');
    is($u->{'noroute'},     '/app/pwe.fcgi?page=jina&func=default&id=5', '... i adresa skriptu');
    is($u->{'abs.detail'},  'http://localhost/app/clanek/abc?x=1',    '... absUrl bez zdvojene cesty') or diag($x->{'body'});
    is($u->{'abs.file'},    'http://localhost/app/static/a.png',      '... absUrl souboru');
}

# =====================================================================================================
# C. adresy
# =====================================================================================================
{
    my $x = cgi($WEB, query => 'page=clanek&func=urls');
    my $u = seen($x);
    is($u->{'detail'},          '/clanek/abc',                              'url(): hezka adresa');
    is($u->{'detail.route'},    '/clanek/abc',                              'routeUrl(): totez');
    is($u->{'query'},           '/clanek/abc?a=b%20c&x=1',                  'parametry mimo cestu jdou do query stringu');
    is($u->{'array'},           '/clanek/abc?tag=x&tag=y',                  'pole = opakovany parametr');
    is($u->{'escape'},          '/clanek/%C5%BElut%C3%BD%20k%C5%AF%C5%88%3F%23%25', 'hodnota v ceste je zakodovana');
    is($u->{'slash'},           '/pwe.fcgi?page=clanek&func=detail&slug=a%2Fb', 'hodnota s lomitkem: adresa skriptu');
    is($u->{'slash.route'},     'undef',                                    '... routeUrl undef');
    is($u->{'backslash'},       '/pwe.fcgi?page=clanek&func=detail&slug=a%5Cb', 'hodnota se zpetnym lomitkem: adresa skriptu');
    is($u->{'empty'},           '/pwe.fcgi?page=clanek&func=detail&slug=',  'prazdna hodnota povinne casti: adresa skriptu');
    is($u->{'dots'},            '/pwe.fcgi?page=clanek&func=detail&slug=..', 'hodnota ..: adresa skriptu');
    is($u->{'noslug'},          '/pwe.fcgi?page=clanek&func=detail',        'chybi povinna cast: adresa skriptu');
    is($u->{'refslug'},         '/pwe.fcgi?page=clanek&func=detail&slug=a&slug=b', 'pole jako hodnota casti: adresa skriptu');
    is($u->{'newline'},         '/pwe.fcgi?page=clanek&func=detail&slug=a%0Ab', 'ridici znak v hodnote: adresa skriptu');
    is($u->{'list'},            '/kategorie/boty',                          'nepovinna cast vynechana; func neuvedena = default');
    is($u->{'listpage'},        '/kategorie/boty/3?razeni=cena',            'nepovinna cast uvedena, zbytek v query stringu');
    is($u->{'listdef'},         '/kategorie/boty',                          'func => default vyslovne');
    is($u->{'static'},          '/kontakt',                                 'pevna cesta');
    is($u->{'staticq'},         '/kontakt?ok=1',                            'pevna cesta s parametrem');
    is($u->{'second'},          '/clanky',                                  'cesta zapsana s koncovym lomitkem se sestavi bez nej');
    is($u->{'nofunc'},          '/pwe.fcgi?page=clanek&func=save&slug=abc', 'akce bez cesty: adresa skriptu od korene webu');
    is($u->{'noroute'},         '/pwe.fcgi?page=jina&func=default&id=5',    'stranka bez cesty: adresa skriptu od korene webu');
    is($u->{'noroute.route'},   'undef',                                    '... routeUrl undef');
    is($u->{'nopage'},          '/pwe.fcgi?func=detail&slug=abc',           'bez page: adresa skriptu');
    is($u->{'none'},            '/pwe.fcgi',                                'bez parametru: skript od korene webu');
    is($u->{'utf'},             '/pwe.fcgi?page=kontakt&func=detail',       'cesta s povinnou casti bez hodnoty');
    is($u->{'abs.detail'},      'http://localhost/clanek/abc?x=1',          'absUrl(): hezka adresa bez zdvojeneho lomitka') or diag($x->{'body'});
    is($u->{'abs.noroute'},     'http://localhost/pwe.fcgi?page=jina',      'absUrl(): adresa skriptu');
    is($u->{'abs.none'},        'http://localhost/',                        'absUrl() bez argumentu: koren webu');
    is($u->{'abs.file'},        'http://localhost/static/a.png',            'absUrl(soubor)');
    is($u->{'script'},          'pwe.fcgi',                                 'getScriptName() zustava nazev skriptu');

    # adresa sestavena url() vede zpet na stejnou akci a parametr
    $x = cgi($WEB, script => '/clanek/a b');
    is($x->{'status'}, 404, 'hodnota mimo pravidlo stranky: 404 z chybove metody');
    $x = cgi($WEB, script => '/kategorie/boty/3', query => 'razeni=cena');
    my $s = seen($x);
    is(join(',', @{$s}{qw(param.slug param.strana param.razeni)}), 'boty,3,cena', 'adresa z url() vede zpet na stejne parametry');

    # sablona
    $x = cgi($WEB, script => '/kategorie/boty/2', query => 'func=tmpl');
    ok(seen($x)->{'ACTION katalog:default'}, 'func z query stringu cestu neprebije');
    $x = cgi($WEB, query => 'page=katalog&func=tmpl&strana=2');
    my $h = $x->{'body'};
    like($h, qr/<p id="sn">\/pwe\.fcgi<\/p>/, 'promenna script_name je od korene webu');
    like($h, qr/<link id="wr" href="\/static\/a\.css">/, 'promenna web_root je koren webu');
    like($h, qr/<a id="u1" href="\/clanek\/a%20b">/, 'pwe.url v sablone');
    like($h, qr/<a id="u2" href="\/pwe\.fcgi\?page=jina&amp;id=5">/, 'pwe.url stranky bez cesty');
    like($h, qr/<a id="u3" href="http:\/\/localhost\/kontakt">/, 'pwe.abs_url');
    like($h, qr/<form id="f" action="\/pwe\.fcgi" method="post">/, 'formular odesilany na skript');
    like($h, qr/href="\/kategorie\/boty\/3"/, 'strankovani stavi hezke adresy (dalsi strana)');
    like($h, qr/href="\/kategorie\/boty\/1"/, '... predchozi strana');

    # presmerovani
    $x = cgi($WEB, query => 'page=clanek&func=go');
    is($x->{'status'}, 302, 'redirect na hezkou adresu');
    is($x->{'headers'}->{'location'}, '/clanek/cil?z=1', '... Location od korene webu');
    unlike($x->{'log'}, qr/not a local URL/, '... je to mistni adresa');
}

# =====================================================================================================
# D. http.routes_redirect
# =====================================================================================================
{
    my $R = web('T50redir', routes => \@ROUTES, http => {routes_redirect => 1});

    my $x = cgi($R, query => 'page=clanek&func=detail&slug=abc&x=1');
    is($x->{'status'}, 301, 'stara adresa s hezkou obdobou: 301');
    is($x->{'headers'}->{'location'}, '/clanek/abc?x=1', '... na hezkou adresu se zbylymi parametry');
    unlike($x->{'body'}, qr/ACTION/, '... akce se nezavolala');
    like($x->{'log'}, qr/Page printed : [^\n]*result:'301, Route redirect'[^\n]*status:301/, '... zaznam requestu');
    ok(!exists($x->{'headers'}->{'set-cookie'}), '... bez cookie session');

    $x = cgi($R, query => 'page=kontakt');
    is($x->{'headers'}->{'location'}, '/kontakt', 'stranka s pevnou cestou');
    $x = cgi($R, query => 'page=katalog&slug=boty&strana=2&tag=a&tag=b');
    is($x->{'headers'}->{'location'}, '/kategorie/boty/2?tag=a&tag=b', 'nepovinna cast a opakovany parametr');
    $x = cgi($R, query => 'page=clanek&func=detail&slug=abc', method => 'HEAD');
    is($x->{'status'}, 301, 'HEAD se presmeruje take');

    $x = cgi($R, query => 'page=jina&func=detail&slug=abc');
    ok(seen($x)->{'ACTION jina:detail'}, 'stranka bez cesty se nepresmeruje');
    $x = cgi($R, query => 'page=clanek&func=detail&slug=a%2Fb');
    is($x->{'status'}, 404, 'hodnota, kterou cesta neunese, se nepresmeruje (obslouzi ji akce)');
    $x = cgi($R, query => 'page=clanek&func=detail&slug=abc&ajax_request=1');
    ok(seen($x)->{'ACTION clanek:detail'}, 'AJAX request se nepresmeruje');
    $x = cgi($R, method => 'POST', post => 'page=katalog&func=save&slug=abc');
    ok(seen($x)->{'ACTION katalog:save'}, 'POST se nepresmeruje');
    $x = cgi($R, query => '');
    ok(seen($x)->{'ACTION kontakt:default'}, 'koren webu bez parametru page se nepresmeruje');
    $x = cgi($R, script => '/clanek/abc');
    ok(seen($x)->{'ACTION clanek:detail'}, 'hezka adresa se nepresmeruje');
    $x = cgi($R, query => "page=clanek&func=detail&slug=%ff");
    is($x->{'status'}, 400, 'neplatne UTF-8 se nepresmeruje (400 jako dosud)');
    $x = cgi($R, query => "page=clanek&func=detail&slug=a%0d%0aSet-Cookie:%20x=1");
    isnt($x->{'status'}, 301, 'hodnota s koncem radku se do Location nedostane');
    unlike($x->{'raw'}, qr/^Set-Cookie: x=1/m, '... hlavicku podvrhnout nejde');

    $x = cgi($WEB, query => 'page=clanek&func=detail&slug=abc');
    is($x->{'status'}, 200, 'bez http.routes_redirect se stara adresa nepresmeruje');
}

# =====================================================================================================
# E. web bez http.routes; make check
# =====================================================================================================
{
    my $P = web('T50plain');
    my $x = cgi($P, query => 'page=clanek&func=urls');
    my $u = seen($x);
    is($u->{'detail'},       'pwe.fcgi?page=clanek&func=detail&slug=abc', 'bez http.routes: url() relativni jako dosud');
    is($u->{'detail.route'}, 'undef',                                     '... routeUrl undef');
    is($u->{'none'},         'pwe.fcgi',                                  '... bez parametru nazev skriptu');
    is($u->{'query'},        'pwe.fcgi?page=clanek&func=detail&a=b%20c&slug=abc&x=1', '... poradi parametru');
    is($u->{'abs.detail'},   'http://localhost/pwe.fcgi?page=clanek&func=detail&slug=abc&x=1', '... absUrl');
    is($u->{'abs.none'},     'http://localhost/',                         '... koren webu');
    $x = cgi($P, query => 'page=katalog&func=tmpl');
    like($x->{'body'}, qr/<p id="sn">pwe\.fcgi<\/p>/, '... script_name je nazev skriptu');
    like($x->{'body'}, qr/<link id="wr" href="\/static\/a\.css">/, '... web_root je koren webu i bez cest');
    $x = cgi($P, script => '/clanek/abc');
    is($x->{'status'}, 404, '... cesta neni stranka');
    $x = cgi($P, query => '', env => {REQUEST_URI => '/clanek/abc'});
    ok(seen($x)->{'ACTION kontakt:default'}, '... REQUEST_URI se necte');

    my $Z = web('T50empty', routes => []);
    $x = cgi($Z, query => 'page=clanek&func=urls');
    is(seen($x)->{'detail'}, 'pwe.fcgi?page=clanek&func=detail&slug=abc', 'prazdne http.routes = bez hezkych adres');

    # make check
    my $check = sub {
        my ($web) = @_;
        my $out = `$^X $ROOT/tools/check-webapp.pl --no-smoke $web 2>&1`;
        $out = `$^X $ROOT/tools/check-webapp.pl $web 2>&1` if ($out =~ /Unknown option|Neznam/i);
        return $out;
    };
    my $K = web(
        'T50check',
        routes => [
            {path => '/clanek/:slug',  page => 'clanek', func => 'detail'},
            {path => '/clanek/:id',    page => 'clanek', func => 'default'},
            {path => '/x/:a?/b',       page => 'clanek'},
            {path => '/neni/:id',      page => 'neexistuje'},
            {path => '/kat/:slug/:s?', page => 'katalog'},
            {path => '/kat/:jine',     page => 'katalog'},
        ],
        files => {'Sites/Default/layout_x.html' => "<html>\n<link rel=\"stylesheet\" href=\"static/css/site.css\">\n</html>\n"},
    );
    my $out = $check->($K);
    like($out, qr/FAIL http\.routes c\. 3 \(\/x\/:a\?\/b\): nepovinna smi byt jen posledni cast/, 'make check: neplatny zapis cesty');
    like($out, qr/FAIL http\.routes c\. 4 \(\/neni\/:id\): stranka 'neexistuje' neexistuje/, 'make check: cesta na neexistujici stranku');
    like($out, qr/WARN http\.routes c\. 2 \(\/clanek\/:id\): adrese tohoto tvaru odpovida uz zaznam c\. 1/, 'make check: dve cesty stejneho tvaru');
    like($out, qr/WARN http\.routes c\. 6 \(\/kat\/:jine\): adrese tohoto tvaru odpovida uz zaznam c\. 5/, 'make check: tvar nepovinne casti');
    like($out, qr/WARN Sites\/Default\/layout_x\.html:2 odkazuje soubor relativne k adrese stranky/, 'make check: layout s relativnim odkazem na soubor');
    unlike($out, qr/http\.routes c\. 1 /, 'make check: platna cesta bez hlaseni');

    $out = $check->($P);
    unlike($out, qr/http\.routes/, 'make check: web bez http.routes bez hlaseni o cestach');
}

done_testing();
