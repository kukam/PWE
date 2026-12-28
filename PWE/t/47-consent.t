#!/usr/bin/env perl
# Souhlas s cookies:
#   A. $WEB->consent a $WEB->hasConsent: konfigurace, prisne cteni cookie, kategorie
#   B. sablona templates/cookie_consent.html: lista, texty, prepis z rb, bez inline kodu
#   C. pwe.js: pweConsent zapisuje cookie ve tvaru, ktery server cte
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
my $TMP  = tempdir('pwe-t47-XXXXXX', TMPDIR => 1, CLEANUP => 1);

my $PAGE = <<'PAGE';
package Pages::cs::cs;

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB);

sub new {
    my ($class, $self, $conf, $log, $validate, $dbi, $entities, $user, $web) = @_;

    $DBI = $dbi; $LOG = $log; $CONF = $conf; $USER = $user;
    $WEB = $web; $VALIDATE = $validate; $ENTITIES = $entities;

    $self->{'func'}->{$_} = [] foreach (qw(default state own));

    bless $self, $class;
    return $self;
}

# KOMODO-IDE/KOMODO-EDIT
sub KOMODO {
    return;
}

sub default {
    $WEB->setIDP("cs");
    $WEB->printHttpHeader();
    $WEB->printHtmlLayout(html_main => "Pages/cs/main.html");
    return;
}

# Stav souhlasu jako text: klice hashe a vysledky hasConsent.
sub state {
    my $c = $WEB->consent();
    my @out;
    foreach my $key (sort keys %{$c}) {
        next if ($key eq 'labels');
        push(@out, "$key=" . (ref($c->{$key}) eq 'ARRAY' ? join(',', @{$c->{$key}}) : $c->{$key}));
    }
    push(@out, "has.$_=" . $WEB->hasConsent($_)) foreach (qw(necessary analytics marketing stats enabled decided), '');
    push(@out, "has.undef=" . $WEB->hasConsent(undef));
    push(@out, "same=" . (($WEB->consent() == $c) ? 1 : 0));
    $WEB->printHttpHeader('type' => 'plain');
    print join("\n", @out), "\n";
    return;
}

# Stranka, ktera si promennou consent predava sama.
sub own {
    $WEB->setIDP("cs");
    $WEB->printHttpHeader();
    $WEB->printHtmlLayout(html_main => "Pages/cs/main.html", consent => {analytics => 1, vlastni => 'ANO'});
    return;
}

1;
PAGE

my $MAIN = <<'TMPL';
<p id="tpl">enabled=[% consent.enabled %] decided=[% consent.decided %] analytics=[% consent.analytics %] marketing=[% consent.marketing %] vlastni=[% consent.vlastni %]</p>
[% IF consent.analytics %]<script src="https://stats.example/a.js"></script>[% END %]
[% IF consent.marketing %]<script src="https://ads.example/m.js"></script>[% END %]
[% INCLUDE templates/cookie_consent.html %]
TMPL

my $RB = <<'RB';
[% SET rb.cs.title = "T47" %]

RB

my %CONSENT = (categories => ['analytics', 'marketing'], cookie => 'pwe_consent', days => 180, version => 1);

sub web {
    my ($name, %o) = @_;
    return PWE::TestWeb::create(
        "$TMP/$name",
        name => $name,
        conf => {
            pwe  => {default_page => 'cs'},
            http => {languages => ['CZE', 'EN'], detect_language => 1},
            ($o{'consent'} ? (consent => $o{'consent'}) : ()),
        },
        files => {
            'Pages/cs/cs.pm'      => $PAGE,
            'Pages/cs/rb.tmpl'    => ($o{'rb'} || $RB),
            'Pages/cs/rb_EN.tmpl' => ($o{'rb_en'} || $RB),
            'Pages/cs/main.html'  => $MAIN,
        },
    );
}

sub cgi {
    my ($web, %o) = @_;
    my ($out, $err) = run_cgi($web, core => $ROOT, loglevel => 3, %o);
    my $r = {%{parse_response($out)}, raw => $out, log => $err};
    $r->{'body'} =~ s/>\s+</></g if (defined($r->{'body'}));
    return $r;
}

# Stav souhlasu z akce state jako hash.
sub state {
    my ($web, %o) = @_;
    my $x = cgi($web, query => 'page=cs&func=state', %o);
    my %s = map { /\A([^=]+)=(.*)\z/ ? ($1 => $2) : () } split(/\n/, $x->{'body'});
    $s{'_log'} = $x->{'log'};
    return \%s;
}

# =====================================================================================================
# A. stav souhlasu
# =====================================================================================================
my $OFF = web('T47off');
my $ON  = web('T47on', consent => {%CONSENT});
{
    # ---- bez sekce consent
    my $s = state($OFF);
    is($s->{'enabled'},       0,  'bez sekce consent: enabled 0');
    is($s->{'decided'},       0,  '... decided 0');
    is($s->{'categories'},    '', '... zadne kategorie');
    is($s->{'has.analytics'}, 0,  '... hasConsent(analytics) 0');
    is($s->{'has.necessary'}, 1,  '... hasConsent(necessary) 1');
    $s = state($OFF, cookie => 'pwe_consent=v1:analytics.marketing');
    is($s->{'has.analytics'}, 0, 'bez sekce consent cookie souhlas nedava');
    ok(!exists($s->{'analytics'}), '... a stav kategorii nema');

    # ---- se sekci, bez cookie
    $s = state($ON);
    is($s->{'enabled'},       1,                     'sekce consent: enabled 1');
    is($s->{'decided'},       0,                     'bez cookie: decided 0');
    is($s->{'categories'},    'analytics,marketing', 'kategorie z konfigurace');
    is($s->{'cookie'},        'pwe_consent',         'nazev cookie');
    is($s->{'days'},          180,                   'platnost');
    is($s->{'version'},       1,                     'verze');
    is($s->{'path'},          '/',                   'cesta cookie = http.http_host_path');
    is($s->{'analytics'},     0,                     'bez cookie: analytics 0');
    is($s->{'marketing'},     0,                     'bez cookie: marketing 0');
    is($s->{'has.analytics'}, 0,                     'hasConsent(analytics) 0');
    is($s->{'has.necessary'}, 1,                     'hasConsent(necessary) 1 i bez volby');
    is($s->{'has.stats'},     0,                     'hasConsent nezname kategorie 0');
    is($s->{'has.enabled'},   0,                     'hasConsent(enabled) 0 - klic stavu neni kategorie');
    is($s->{'has.decided'},   0,                     'hasConsent(decided) 0');
    is($s->{'has.'},          0,                     'hasConsent("") 0');
    is($s->{'has.undef'},     0,                     'hasConsent(undef) 0');
    is($s->{'same'},          1,                     'consent() vraci v requestu tentyz hash');

    # ---- platne cookie
    my %case = (
        'v1:analytics'               => [1, 1, 0],
        'v1:marketing'               => [1, 0, 1],
        'v1:analytics.marketing'     => [1, 1, 1],
        'v1:marketing.analytics'     => [1, 1, 1],
        'v1:'                        => [1, 0, 0],
        'v1:stats'                   => [1, 0, 0],
        'v1:analytics.stats'         => [1, 1, 0],
        'v1:enabled.decided.version' => [1, 0, 0],
        'v01:analytics'              => [1, 1, 0],
    );
    foreach my $value (sort keys %case) {
        $s = state($ON, cookie => "pwe_consent=$value");
        is(join(',', @{$s}{qw(decided analytics marketing)}), join(',', @{$case{$value}}), "cookie $value -> decided,analytics,marketing = " . join(',', @{$case{$value}}));
        is($s->{'enabled'}, 1, "cookie $value: enabled zustava 1");
    }
    $s = state($ON, cookie => 'pwe_consent=v1:analytics');
    is($s->{'has.analytics'}, 1, 'hasConsent(analytics) 1 po souhlasu');
    is($s->{'has.marketing'}, 0, 'hasConsent(marketing) 0 bez souhlasu');

    # ---- neplatne cookie: zadny souhlas, volba se bere jako neudelana
    my @bad = (
        'v2:analytics',              'v0:analytics',            'analytics',           'v1',
        'v1:ANALYTICS',              'v1:analytics,marketing',  'v1:analytics.',       'v1:.analytics',
        'v1:analytics..marketing',   'v1:analytics%2Emarketing', 'V1:analytics',       'v1:analytics marketing',
        'v1:1analytics',             'v1234567:analytics',      'v-1:analytics',       'v1:analytics"',
        'v1:' . join('.', ('analytics') x 40), 'v1:' . ('a' x 33), "v1:analytics\x7f", "v1:analytics\tmarketing", 'true', '',
    );
    foreach my $value (@bad) {
        $s = state($ON, cookie => "pwe_consent=$value");
        (my $shown = $value) =~ s/[^\x20-\x7e]/?/g;
        is(join(',', @{$s}{qw(decided analytics marketing has.analytics)}), '0,0,0,0', "neplatna cookie '" . substr($shown, 0, 40) . "' souhlas nedava");
    }

    # ---- hledani cookie mezi ostatnimi
    $s = state($ON, cookie => 'a=1; pwe_consent=v1:analytics; b=2');
    is($s->{'analytics'}, 1, 'cookie mezi jinymi se najde');
    $s = state($ON, cookie => 'xpwe_consent=v1:analytics; pwe_consentx=v1:marketing');
    is(join(',', @{$s}{qw(decided analytics marketing)}), '0,0,0', 'cookie s podobnym nazvem se nebere');
    $s = state($ON, cookie => 'pwe_consent=v1:marketing; pwe_consent=v1:analytics');
    is(join(',', @{$s}{qw(analytics marketing)}), '0,1', 'ze dvou cookie stejneho nazvu plati prvni');
    $s = state($ON, cookie => 'pwe_consent=v1:analytics; ' . ('x' x 17000) . '=1');
    is($s->{'decided'}, 0, 'prilis dlouha hlavicka Cookie se necte');

    # ---- konfigurace
    my $V = web('T47ver', consent => {%CONSENT, version => 3, cookie => 'my.consent-1', days => 30, categories => ['stats']});
    $s = state($V, cookie => 'my.consent-1=v3:stats');
    is(join(',', @{$s}{qw(decided stats version days cookie)}), '1,1,3,30,my.consent-1', 'vlastni verze, nazev cookie, platnost a kategorie');
    $s = state($V, cookie => 'my.consent-1=v1:stats');
    is($s->{'decided'}, 0, 'cookie starsi verze: navstevnik voli znovu');
    $s = state($V, cookie => 'myXconsent-1=v3:stats');
    is($s->{'decided'}, 0, 'tecka v nazvu cookie neni zastupny znak');
    $s = state($V, cookie => 'pwe_consent=v3:stats');
    is($s->{'decided'}, 0, 'cookie vychoziho nazvu neplati, kdyz ma web jiny');

    my $B = web('T47bad', consent => {categories => ['analytics', 'Analytics', 'a b', 'enabled', 'necessary', 'labels', '1x', 'ok_1', 'analytics', ['x'], undef, ''], cookie => 'spatny nazev;', days => 'abc', version => -1});
    $s = state($B);
    is($s->{'categories'}, 'analytics,ok_1', 'neplatne a vyhrazene nazvy kategorii se preskoci, opakovany nazev je jednou');
    is(join(',', @{$s}{qw(cookie days version enabled)}), 'pwe_consent,180,1,1', 'neplatny nazev cookie, platnost a verze = vychozi hodnoty');
    foreach my $name ('Analytics', 'a b', 'enabled', 'necessary', 'labels', '1x') {
        like($s->{'_log'}, qr/\[E\] [^\n]*consent\.categories: neplatny nazev kategorie \Q$name\E/, "neplatny nazev kategorie '$name' je v logu");
    }
    is(scalar(() = $s->{'_log'} =~ /neplatny nazev kategorie enabled/g), 1, '... jednou, i kdyz se stav cte vickrat');
    $s = state($B, cookie => 'pwe_consent=v1:enabled.necessary.ok_1');
    is(join(',', @{$s}{qw(enabled ok_1 analytics has.enabled has.necessary)}), '1,1,0,0,1', 'cookie neprepise klice stavu');

    my $E = web('T47empty', consent => {categories => [], cookie => 'pwe_consent', days => 180, version => 1});
    $s = state($E, cookie => 'pwe_consent=v1:analytics');
    is(join(',', @{$s}{qw(enabled decided has.analytics)}), '0,0,0', 'prazdny seznam kategorii = souhlas vypnuty');
    $s = state($E, env => {PWE_CONF_consent_categories => 'analytics, stats'}, cookie => 'pwe_consent=v1:stats');
    is(join('|', @{$s}{qw(enabled categories stats analytics)}), '1|analytics,stats|1|0', 'kategorie jdou nastavit promennou prostredi PWE_CONF_consent_categories');
}

# =====================================================================================================
# B. sablona
# =====================================================================================================
{
    my $x = cgi($OFF, query => 'page=cs&func=default');
    is($x->{'status'}, 200, 'stranka bez sekce consent');
    unlike($x->{'body'}, qr/pwe-consent/, '... lista se nevypise');
    like($x->{'body'}, qr/<p id="tpl">enabled=0 decided=0 analytics= marketing= vlastni=<\/p>/, '... promenna consent je v sablone');
    unlike($x->{'body'}, qr/stats\.example|ads\.example/, '... skripty tretich stran se nevlozi');

    $x = cgi($ON, query => 'page=cs&func=default');
    my $h = $x->{'body'};
    unlike($x->{'log'}, qr/\[E\]/, 'lista: bez chyby v logu') or diag($x->{'log'});
    like($h, qr/<p id="tpl">enabled=1 decided=0 analytics=0 marketing=0 vlastni=<\/p>/, 'promenna consent bez volby');
    unlike($h, qr/stats\.example|ads\.example/, 'bez souhlasu se skripty tretich stran nevlozi');
    like($h, qr/<div id="pwe-consent" class="pwe-consent fixed-bottom [^"]*" role="region" aria-labelledby="pwe-consent-title" hidden data-cookie="pwe_consent" data-days="180" data-version="1" data-path="\/" data-categories="analytics marketing">/, 'lista: skryta, s nastavenim v atributech data-*');
    like($h, qr/<h2 id="pwe-consent-title" class="h5">Cookies na tomto webu<\/h2>/, 'vestaveny titulek cesky');
    like($h, qr/<p class="mb-2">Nezbytn\xc3\xa9 cookies web pot\xc5\x99ebuje/, 'vestaveny text cesky (UTF-8)');
    like($h, qr/<div id="pwe-consent-detail" class="mb-2" hidden>/, 'podrobny vyber je skryty');
    like($h, qr/<input type="checkbox" class="form-check-input" id="pwe-consent-necessary" checked disabled><label class="form-check-label" for="pwe-consent-necessary"><strong>Nezbytn\xc3\xa9<\/strong> &ndash; P\xc5\x99ihl\xc3\xa1\xc5\xa1en\xc3\xad, ko\xc5\xa1\xc3\xadk a zabezpe\xc4\x8den\xc3\xad\. V\xc5\xbedy zapnut\xc3\xa9\.<\/label>/, 'nezbytne cookies: zaskrtnute a nemenne');
    like($h, qr/<input type="checkbox" class="form-check-input" id="pwe-consent-analytics" data-pwe-consent-category="analytics"><label class="form-check-label" for="pwe-consent-analytics"><strong>Analytick\xc3\xa9<\/strong> &ndash; M\xc4\x9b\xc5\x99en\xc3\xad n\xc3\xa1v\xc5\xa1t\xc4\x9bvnosti/, 'kategorie analytics: nezaskrtnuta, s popisem');
    like($h, qr/id="pwe-consent-marketing" data-pwe-consent-category="marketing">/, 'kategorie marketing');
    unlike($h, qr/data-pwe-consent-category="[^"]*"[^>]*checked/, 'zadna volitelna kategorie neni predem zaskrtnuta');
    like($h, qr/<button type="button" class="btn btn-primary [^"]*" data-pwe-consent-action="all">Povolit v\xc5\xa1e<\/button><button type="button" class="btn btn-outline-secondary [^"]*" data-pwe-consent-action="necessary">Jen nezbytn\xc3\xa9<\/button><button type="button" class="btn btn-link [^"]*" data-pwe-consent-action="settings" aria-controls="pwe-consent-detail" aria-expanded="false">Nastaven\xc3\xad<\/button><button type="button" class="btn btn-outline-primary [^"]*" data-pwe-consent-action="save" hidden>Ulo\xc5\xbeit v\xc3\xbdb\xc4\x9br<\/button>/, 'tlacitka: vse, jen nezbytne, nastaveni, ulozit (skryte)');
    my ($box) = ($h =~ /(<div id="pwe-consent".*)\z/s);
    unlike($box, qr/\sstyle=|<script|\son[a-z]+=|javascript:/i, 'lista nema inline styl, skript ani obsluhu udalosti v atributech');

    # ---- souhlas v cookie: skripty se vlozi, lista zustava ve strance (otevira ji odkaz na nastaveni)
    $x = cgi($ON, query => 'page=cs&func=default', cookie => 'pwe_consent=v1:analytics');
    $h = $x->{'body'};
    like($h, qr/<p id="tpl">enabled=1 decided=1 analytics=1 marketing=0 vlastni=<\/p>/, 'promenna consent po volbe');
    like($h, qr/<script src="https:\/\/stats\.example\/a\.js"><\/script>/, 'povolena kategorie: skript se vlozi');
    unlike($h, qr/ads\.example/, 'nepovolena kategorie: skript se nevlozi');
    like($h, qr/<div id="pwe-consent" [^>]* hidden /, 'lista je ve strance i po volbe (skryta)');

    # ---- anglicky
    $x = cgi($ON, query => 'page=cs&func=default', env => {HTTP_ACCEPT_LANGUAGE => 'en'});
    like($x->{'body'}, qr/<h2 id="pwe-consent-title" class="h5">Cookies on this website<\/h2>/, 'vestavene texty anglicky');
    like($x->{'body'}, qr/data-pwe-consent-action="all">Accept all<\/button>/, '... tlacitko');
    like($x->{'body'}, qr/<strong>Marketing<\/strong> &ndash; Personalised advertising/, '... kategorie');

    # ---- texty webu a kategorie bez vestaveneho textu
    my $rb = <<"RBX";
[% SET rb.cs.title = "T47" %]
[% SET rb.consent.title = "Su\xc5\xa1enky <em>u n\xc3\xa1s</em>" %]
[% SET rb.consent.all = "Beru v\xc5\xa1e" %]
[% SET rb.consent.cat_stats = "Statistiky" %]
[% SET rb.consent.cat_stats_desc = "Po\xc4\x8d\xc3\xadt\xc3\xa1n\xc3\xad n\xc3\xa1v\xc5\xa1t\xc4\x9bv." %]
[% SET rb.consent.cat_analytics_desc = "Vlastn\xc3\xad popis" %]

RBX
    my $R = web('T47rb', consent => {%CONSENT, categories => ['analytics', 'stats', 'video_embed']}, rb => $rb);
    $x = cgi($R, query => 'page=cs&func=default');
    $h = $x->{'body'};
    like($h, qr/<h2 id="pwe-consent-title" class="h5">Su\xc5\xa1enky <em>u n\xc3\xa1s<\/em><\/h2>/, 'rb.consent.title prepise vestaveny text (HTML autora)');
    like($h, qr/data-pwe-consent-action="all">Beru v\xc5\xa1e<\/button>/, 'rb.consent.all');
    like($h, qr/data-pwe-consent-action="necessary">Jen nezbytn\xc3\xa9<\/button>/, 'klic bez textu v rb ma vestaveny text');
    like($h, qr/<strong>Analytick\xc3\xa9<\/strong> &ndash; Vlastn\xc3\xad popis<\/label>/, 'rb prepise jen popis kategorie');
    like($h, qr/<strong>Statistiky<\/strong> &ndash; Po\xc4\x8d\xc3\xadt\xc3\xa1n\xc3\xad n\xc3\xa1v\xc5\xa1t\xc4\x9bv\.<\/label>/, 'kategorie webu s texty z rb');
    like($h, qr/<label class="form-check-label" for="pwe-consent-video_embed"><strong>Video_embed<\/strong><\/label>/, 'kategorie bez textu: nazev, bez popisu');
    like($h, qr/data-categories="analytics stats video_embed"/, 'kategorie v atributu data-categories');

    # ---- stranka s vlastni promennou consent
    $x = cgi($ON, query => 'page=cs&func=own');
    like($x->{'body'}, qr/<p id="tpl">enabled= decided= analytics=1 marketing= vlastni=ANO<\/p>/, 'promennou consent predanou strankou engine neprepise');
    unlike($x->{'body'}, qr/id="pwe-consent"/, '... a lista se bez consent.enabled nevypise');
}

# =====================================================================================================
# C. pwe.js
# =====================================================================================================
{
    open(my $fh, '<', "$ROOT/assets/javascript/pwe.js") or die "pwe.js: $!";
    my $js = do { local $/; <$fh> };
    close($fh);

    my ($mod) = ($js =~ /(\nvar pweConsent = \(function\(\) \{.*?\n\}\)\(\);)/s);
    ok(defined($mod), 'pwe.js definuje pweConsent') or BAIL_OUT('pweConsent chybi');
    like($mod, qr/return \{ get: get, has: has, set: set, open: open \};/, 'verejne funkce get, has, set, open');
    like($mod, qr/cfg\.cookie \+ '=v' \+ cfg\.version \+ ':' \+ allowed\.join\('\.'\)/, 'zapis cookie: v<verze>:<kategorie oddelene teckou>');
    like($mod, qr/'; Max-Age=' \+ \(cfg\.days \* 86400\) \+ '; Path=' \+ cfg\.path \+ '; SameSite=Lax'/, 'cookie ma Max-Age, Path a SameSite=Lax');
    like($mod, qr/window\.location\.protocol === 'https:' \? '; Secure' : ''/, 'pres HTTPS ma cookie Secure');
    like($mod, qr{/\^v\(\[0-9\]\{1,6\}\):\(\[a-z0-9_\.\]\*\)\$/}, 'cteni cookie: stejny tvar jako na serveru');
    like($mod, qr{var NAME = /\^\[a-z\]\[a-z0-9_\]\{0,31\}\$/;}, 'nazev kategorie: stejne pravidlo jako na serveru');
    like($mod, qr/parseInt\(value\[1\], 10\) === cfg\.version/, 'jina verze = volba neplati');
    like($mod, qr/new CustomEvent\('pwe:consent', \{ detail: state \}\)/, 'po ulozeni volby udalost pwe:consent');
    like($mod, qr/script\[type="text\/plain"\]\[data-pwe-consent\]/, 'odlozene skripty se spousteji po souhlasu');
    like($mod, qr/function granted\(cfg, state, name\) \{.*?return !!cfg && cfg\.categories\.indexOf\(name\) !== -1 && state\[name\] === true;/s, 'souhlas jen s kategorii, kterou web nabizi');
    like($mod, qr/if \(!granted\(cfg, state, this\.getAttribute\('data-pwe-consent'\)\)\) \{/, 'odlozeny skript se spusti jen s udelenym souhlasem kategorie');
    unlike($mod, qr/!state\[this\.getAttribute\('data-pwe-consent'\)\]/, 'regrese: skript s data-pwe-consent="decided" nebo "constructor" se spustil bez souhlasu (klic stavu, zdedena vlastnost)');
    like($mod, qr/function has\(name\) \{\s+var cfg = config\(\);\s+return granted\(cfg, read\(cfg\), name\);/, 'pweConsent.has pouziva stejne pravidlo');
    unlike($mod, qr/\$\.isArray|\$\.trim|\$\.parseJSON|\$\.isFunction|\$\.type\(/, 'bez funkci, ktere jQuery 4 nema');
    unlike($mod, qr/\beval\s*\(|innerHTML|document\.write|new Function/, 'bez eval, innerHTML a document.write');
    foreach my $action (qw(all necessary settings save open)) {
        like($mod, qr/action === '$action'/, "obsluha data-pwe-consent-action=\"$action\"");
    }

    # hodnota, kterou pweConsent zapise, je pro server platna
    my $s = state($ON, cookie => 'pwe_consent=v1:' . join('.', 'analytics', 'marketing'));
    is(join(',', @{$s}{qw(decided analytics marketing)}), '1,1,1', 'server cte hodnotu ve tvaru, ktery pweConsent zapisuje');
}

done_testing();
