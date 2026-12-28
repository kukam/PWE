#!/usr/bin/env perl
# Politika CSP bez 'unsafe-inline':
#   A. $WEB->cspStrict a promenne sablon csp_strict, csp_strict_style
#   B. templates/href.tmpl: zapis podle politiky webu a podle tvaru src/dst
#   C. sablony enginu, ukazky a kostry modulu bez kodu vlozeneho do stranky
#   D. pwe.js, ajaxprogress.js: obsluha atributu data-pwe-*, zadne vyhodnocovani retezcu
#   E. ukazkove stranky enginu s prisnou politikou
#   F. make check: varovani na kod vlozeny do stranky
use strict;
use warnings;

use Test::More;
use FindBin;
use File::Find ();
use File::Temp qw(tempdir);
use lib "$FindBin::Bin/lib";
use lib "$FindBin::Bin/../tools/lib";
use PWE::TestEnv;
use PWE::TestWeb;

plan skip_all => 'chybi Template / CGI::Fast (spust v kontejneru: make test)' unless (eval { require Template; require CGI::Fast; require PWE::ToolEnv; 1 });
PWE::ToolEnv->import(qw(run_cgi parse_response));

my $ROOT = PWE::TestEnv::root();
my $TMP  = tempdir('pwe-t52-XXXXXX', TMPDIR => 1, CLEANUP => 1);

my $STRICT = "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; object-src 'none'";
my $LOOSE  = "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'";

my $PAGE = <<'PAGE';
package Pages::cp::cp;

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
    $WEB->setIDP("cp");
    $WEB->printHttpHeader();
    $WEB->printHtmlLayout(
        html_main => "Pages/cp/main.html",
        u         => 'pwe.fcgi?page=cp&func=x&a=1',
        evil      => q{x" onmouseover="alert(1)},
        evilsel   => q{#a" onclick="alert(1)},
    );
    return;
}

sub state {
    $WEB->printHttpHeader('type' => 'plain');
    print "script=" . $WEB->cspStrict() . "\n";
    print "script2=" . $WEB->cspStrict('script') . "\n";
    print "style=" . $WEB->cspStrict('style') . "\n";
    print "other=" . $WEB->cspStrict('img') . "\n";
    return;
}

# Stranka, ktera si promennou csp_strict predava sama.
sub own {
    $WEB->setIDP("cp");
    $WEB->printHttpHeader();
    $WEB->printHtmlLayout(html_main => "Pages/cp/main.html", u => 'pwe.fcgi?page=cp', csp_strict => 'VLASTNI', csp_strict_style => 'VLASTNI2');
    return;
}

1;
PAGE

my $MAIN = <<'TMPL';
<p id="v">script=[% csp_strict %] style=[% csp_strict_style %]</p>
<a id="l1" [% INCLUDE templates/href.tmpl href=u ajaxjson=1 %]>x</a>
<a id="l2" [% INCLUDE templates/href.tmpl href=u ajaxhtml=1 dst="\$('#cil')" %]>x</a>
<a id="l3" [% INCLUDE templates/href.tmpl href=u ajaxhtml=1 src='$("#zdroj")' dst="jQuery( '#cil .x' )" %]>x</a>
<a id="l4" [% INCLUDE templates/href.tmpl href=u ajaxjson=1 src="null" dst="null" %]>x</a>
<a id="l5" [% INCLUDE templates/href.tmpl href=u ajaxhtml=1 dst="#cil" %]>x</a>
<a id="l6" [% INCLUDE templates/href.tmpl href=u ajaxhtml=1 src="none" dst="#a > .b" %]>x</a>
<a id="l7" [% INCLUDE templates/href.tmpl href=u ajaxhtml=1 dst="\$(this).parent()" %]>x</a>
<a id="l8" [% INCLUDE templates/href.tmpl href=u %]>x</a>
<a id="l9" [% INCLUDE templates/href.tmpl href=evil ajaxjson=1 dst=evilsel %]>x</a>
<a id="l10" [% INCLUDE templates/href.tmpl href=u ajaxjson="" ajaxhtml="1" %]>x</a>
<a id="l11" [% INCLUDE templates/href.tmpl href=u ajaxjson="1" ajaxhtml="" %]>x</a>
<a id="l12" [% INCLUDE templates/href.tmpl href=u ajaxjson="" ajaxhtml="" %]>x</a>
<p id="np">[% INCLUDE templates/niceprice.tmpl price=1234.5 round=2 currency="Kc" %]</p>
<p id="leak">[% hf_src %][% hf_dst %][% hf_expr %][% hf_plain %][% hf_m %]</p>
TMPL

my $RB = <<'RB';
[% SET rb.cp.title = "T52" %]

RB

sub web {
    my ($name, %o) = @_;
    return PWE::TestWeb::create(
        "$TMP/$name",
        name => $name,
        conf => {
            pwe  => {default_page => 'cp', %{$o{'pwe'} || {}}},
            http => {csp => (defined($o{'csp'}) ? $o{'csp'} : ''), csp_report_only => 0, %{$o{'http'} || {}}},
        },
        files => {
            'Pages/cp/cp.pm'     => $PAGE,
            'Pages/cp/rb.tmpl'   => $RB,
            'Pages/cp/main.html' => $MAIN,
            %{$o{'files'} || {}},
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

# Stav cspStrict pro politiku $csp (pres prostredi, web ma klic http.csp).
sub strict {
    my ($web, $csp, %o) = @_;
    my $x = cgi($web, query => 'page=cp&func=state', env => {PWE_CONF_http_csp => $csp}, %o);
    my %s = map { /\A([^=]+)=(.*)\z/ ? ($1 => $2) : () } split(/\n/, $x->{'body'});
    return "$s{'script'}/$s{'style'}";
}

# Atributy odkazu s danym id z tela odpovedi.
sub link_attr {
    my ($body, $id) = @_;
    my ($attr) = $body =~ /<a id="\Q$id\E" ([^>]*)>x<\/a>/;
    return (defined($attr) ? $attr : '(odkaz chybi)');
}

# =====================================================================================================
# A. cspStrict
# =====================================================================================================
my $W = web('T52');
{
    my @case = (
        ['',                                                             '0/0', 'bez politiky'],
        [$LOOSE,                                                         '0/0', "politika s 'unsafe-inline'"],
        [$STRICT,                                                        '1/1', 'politika jen pro vlastni zdroje'],
        ["default-src 'self'",                                           '1/1', 'jen default-src'],
        ["default-src 'self' 'unsafe-inline'",                           '0/0', "default-src s 'unsafe-inline'"],
        ["script-src 'self'; style-src 'self' 'unsafe-inline'",          '1/0', 'prisne jen skripty'],
        ["script-src 'self' 'unsafe-inline'; style-src 'self'",          '0/1', 'prisne jen styly'],
        ["script-src 'self' 'unsafe-inline' 'nonce-abc'",                '1/0', "nonce rusi 'unsafe-inline'; bez smernice stylu 0"],
        ["script-src 'self' 'sha256-abc=' 'unsafe-inline'",              '1/0', "hash rusi 'unsafe-inline'"],
        ["default-src 'none'; script-src 'strict-dynamic' 'unsafe-inline'", '1/1', "'strict-dynamic' rusi 'unsafe-inline'"],
        ["SCRIPT-SRC 'self' 'UNSAFE-INLINE'; Style-Src 'Unsafe-Inline'", '0/0', 'velikost pismen nerozhoduje'],
        ["script-src 'self' 'unsafe-inline'; script-src 'self'",         '0/0', 'plati prvni smernice stejneho nazvu'],
        ["img-src 'self'; frame-ancestors 'none'",                       '0/0', 'politika bez smernic pro skripty a styly'],
        [" ;; script-src   'self' ;",                                    '1/0', 'prazdne casti a mezery'],
        ["script-src 'self' unsafe-inline",                              '1/0', "unsafe-inline bez apostrofu neni zdroj 'unsafe-inline'"],
    );
    foreach my $c (@case) {
        is(strict($W, $c->[0]), $c->[1], "cspStrict: $c->[2]");
    }

    my $x = cgi($W, query => 'page=cp&func=state', env => {PWE_CONF_http_csp => $STRICT});
    like($x->{'body'}, qr/^script2=1$/m, "cspStrict('script') = vychozi druh");
    like($x->{'body'}, qr/^other=1$/m,   'neznamy druh se bere jako script');

    $x = cgi($W, query => 'page=cp&func=state', env => {PWE_CONF_http_csp => $STRICT, PWE_CONF_http_csp_report_only => 1});
    like($x->{'body'}, qr/^script=1$/m, 'politika jen k hlaseni (csp_report_only) je take prisna');
    ok(exists($x->{'headers'}->{'content-security-policy-report-only'}), '... a posila se jako Report-Only');

    $x = cgi($W, query => 'page=cp', env => {PWE_CONF_http_csp => $STRICT});
    like($x->{'body'}, qr/<p id="v">script=1 style=1<\/p>/, 'promenne sablon csp_strict a csp_strict_style');
    is($x->{'headers'}->{'content-security-policy'}, $STRICT, 'hlavicka Content-Security-Policy nese politiku beze zmeny');
    $x = cgi($W, query => 'page=cp');
    like($x->{'body'}, qr/<p id="v">script=0 style=0<\/p>/, '... bez politiky 0');
    $x = cgi($W, query => 'page=cp&func=own', env => {PWE_CONF_http_csp => $STRICT});
    like($x->{'body'}, qr/<p id="v">script=VLASTNI style=VLASTNI2<\/p>/, 'promennou predanou strankou engine neprepise');
}

# =====================================================================================================
# B. templates/href.tmpl
# =====================================================================================================
{
    my $href = 'data-pwe-href="pwe.fcgi?page=cp&amp;func=x&amp;a=1"';

    # web bez politiky (a s politikou, ktera skript ve strance dovoluje): zapis s onclick
    foreach my $csp ('', $LOOSE) {
        my $name = ($csp eq '') ? 'bez politiky' : "s 'unsafe-inline'";
        my $b    = cgi($W, query => 'page=cp', env => {PWE_CONF_http_csp => $csp})->{'body'};
        is(link_attr($b, 'l1'), $href . ' onclick="replaceHTML(this.getAttribute(&#39;data-pwe-href&#39;),$(this)); return false;" href=""', "$name: ajaxjson s onclick");
        is(
            link_attr($b, 'l2'),
            $href . ' onclick="replaceHTMLSimple(this.getAttribute(&#39;data-pwe-href&#39;),$(this),$(&#39;#cil&#39;)); return false;" href=""',
            "$name: ajaxhtml s vyrazem jQuery v dst"
        );
        like(link_attr($b, 'l3'), qr/onclick="replaceHTMLSimple\(this\.getAttribute\(&#39;data-pwe-href&#39;\),\$\(&quot;#zdroj&quot;\),jQuery\( &#39;#cil \.x&#39; \)\); return false;"/, "$name: src i dst jako vyraz");
        like(link_attr($b, 'l4'), qr/onclick="replaceHTML\(this\.getAttribute\(&#39;data-pwe-href&#39;\),null\); return false;"/, "$name: src null");
        unlike(link_attr($b, $_), qr/data-pwe-ajax=/, "$name: $_ bez data-pwe-ajax (odkaz se neobslouzi dvakrat)") foreach (qw(l1 l2 l3 l4 l7));

        # selektor v src/dst = zapis bez skriptu i tady
        is(link_attr($b, 'l5'), $href . ' data-pwe-ajax="html" data-pwe-dst="#cil" href=""', "$name: dst jako selektor dava data-pwe-ajax");
        is(link_attr($b, 'l6'), $href . ' data-pwe-ajax="html" data-pwe-src="none" data-pwe-dst="#a &gt; .b" href=""', "$name: src none, dst selektor");
        unlike(link_attr($b, $_), qr/onclick/, "$name: $_ bez onclick") foreach (qw(l5 l6));
        like(link_attr($b, 'l7'), qr/onclick="replaceHTMLSimple\(this\.getAttribute\(&#39;data-pwe-href&#39;\),\$\(this\),\$\(this\)\.parent\(\)\); return false;"/, "$name: vyraz, ktery neni selektor");
        is(link_attr($b, 'l8'), 'href="pwe.fcgi?page=cp&amp;func=x&amp;a=1"', "$name: bezny odkaz");
        like(link_attr($b, 'l10'), qr/onclick="replaceHTMLSimple\(/, "$name: prazdny ajaxjson a ajaxhtml=1");
        like(link_attr($b, 'l11'), qr/onclick="replaceHTML\(/,       "$name: ajaxjson=1 a prazdny ajaxhtml");
        is(link_attr($b, 'l12'), 'href="pwe.fcgi?page=cp&amp;func=x&amp;a=1"', "$name: oba prazdne = bezny odkaz");
    }

    # prisna politika: zadny onclick, jen atributy data-pwe-*
    my $b = cgi($W, query => 'page=cp', env => {PWE_CONF_http_csp => $STRICT})->{'body'};
    is(link_attr($b, 'l1'), $href . ' data-pwe-ajax="json" href=""',                                                'prisna: ajaxjson');
    is(link_attr($b, 'l2'), $href . ' data-pwe-ajax="html" data-pwe-dst="#cil" href=""',                             'prisna: vyraz jQuery v dst se prevede na selektor');
    is(link_attr($b, 'l3'), $href . ' data-pwe-ajax="html" data-pwe-src="#zdroj" data-pwe-dst="#cil .x" href=""',    'prisna: uvozovky, jQuery() a mezery ve vyrazu');
    is(link_attr($b, 'l4'), $href . ' data-pwe-ajax="json" data-pwe-src="none" data-pwe-dst="none" href=""',         'prisna: null = zadny prvek');
    is(link_attr($b, 'l5'), $href . ' data-pwe-ajax="html" data-pwe-dst="#cil" href=""',                             'prisna: selektor');
    is(link_attr($b, 'l6'), $href . ' data-pwe-ajax="html" data-pwe-src="none" data-pwe-dst="#a &gt; .b" href=""',   'prisna: none a slozeny selektor');
    like(link_attr($b, 'l7'), qr/onclick="replaceHTMLSimple\(/, 'prisna: vyraz, ktery nejde prevest, zustava v onclick (make check na nej upozorni)');
    is(link_attr($b, 'l8'),  'href="pwe.fcgi?page=cp&amp;func=x&amp;a=1"', 'prisna: bezny odkaz');
    is(link_attr($b, 'l10'), $href . ' data-pwe-ajax="html" href=""',       'prisna: prazdny ajaxjson a ajaxhtml=1 (DBTable)');
    is(link_attr($b, 'l11'), $href . ' data-pwe-ajax="json" href=""',       'prisna: ajaxjson=1 a prazdny ajaxhtml');
    is(link_attr($b, 'l12'), 'href="pwe.fcgi?page=cp&amp;func=x&amp;a=1"', 'prisna: oba prazdne = bezny odkaz');
    unlike(link_attr($b, $_), qr/\bon[a-z]+=/, "prisna: $_ bez atributu udalosti") foreach (qw(l1 l2 l3 l4 l5 l6 l8 l10 l11 l12));

    # hodnoty se do atributu escapuji
    foreach my $csp ('', $STRICT) {
        my $name = ($csp eq '') ? 'bez politiky' : 'prisna';
        my $a    = link_attr(cgi($W, query => 'page=cp', env => {PWE_CONF_http_csp => $csp})->{'body'}, 'l9');
        like($a, qr/data-pwe-href="x&quot; onmouseover=&quot;alert\(1\)"/, "$name: adresa neunikne z atributu");
        like($a, qr/data-pwe-dst="#a&quot; onclick=&quot;alert\(1\)"/,    "$name: selektor neunikne z atributu");
        unlike($a, qr/"\s+on[a-z]+="alert/, "$name: zadny podvrzeny atribut udalosti");
    }

    # pomocne promenne sablony nezustavaji v sablone, ktera ji vklada
    like($b, qr/<p id="leak"><\/p>/, 'promenne href.tmpl se do okolni sablony nedostanou');

    # niceprice: trida vzdy, atribut style jen kdyz ho politika dovoluje
    like($b, qr/<p id="np">1 234[.,]50 <span class="pwe-currency">Kc<\/span><\/p>/, 'niceprice s prisnou politikou: bez atributu style');
    like(cgi($W, query => 'page=cp')->{'body'}, qr/<span style="text-transform: none !important;">Kc<\/span>/, 'niceprice bez politiky: atribut style zustava');
    like(
        cgi($W, query => 'page=cp', env => {PWE_CONF_http_csp => "script-src 'self'; style-src 'self' 'unsafe-inline'"})->{'body'},
        qr/<span style="text-transform: none !important;">Kc<\/span>/,
        'niceprice: rozhoduje smernice pro styly, ne pro skripty'
    );
}

# =====================================================================================================
# C. sablony enginu, ukazky a kostry modulu bez kodu ve strance
# =====================================================================================================
{
    my @files;
    foreach my $dir ("$ROOT/templates", "$ROOT/Pages", "$ROOT/Services", "$ROOT/Sites", "$ROOT/Entities", "$ROOT/tools/templates") {
        next unless (-d $dir);
        File::Find::find({no_chdir => 1, wanted => sub { push(@files, $_) if (-f $_ and /\.(?:html|tmpl)\z/); }}, $dir);
    }
    cmp_ok(scalar(@files), '>', 60, 'sablony enginu a ukazek: ' . scalar(@files) . ' souboru');

    # Mista, kde kod ve strance zustava zamerne: [ soubor, vyraz radku ].
    my @allowed = (
        ['templates/href.tmpl',      qr/onclick="replaceHTML(?:Simple)?\(this\.getAttribute/],    # zapis pro weby bez prisne politiky
        ['templates/niceprice.tmpl', qr/\[% IF csp_strict_style %\] class="pwe-currency"\[% ELSE %\] style=/],
    );

    my (@script, @handler, @jsurl, @style);
    foreach my $file (sort @files) {
        (my $rel = $file) =~ s{\A\Q$ROOT\E/}{};
        open(my $fh, '<', $file) or die "$file: $!";
        my $line = 0;
        while (my $row = <$fh>) {
            $line++;
            next if (grep { $rel eq $_->[0] and $row =~ $_->[1] } @allowed);
            while ($row =~ /<script\b([^>]*)>/gi) {
                my $attr = $1;
                next if ($attr =~ /\bsrc\s*=/i or $attr =~ m{\btype\s*=\s*["'](?:application/json|text/plain)["']}i);
                push(@script, "$rel:$line");
            }
            push(@handler, "$rel:$line") if ($row =~ /\son[a-z]+\s*=\s*["']/i);
            push(@jsurl,   "$rel:$line") if ($row =~ /(?:href|src|action)\s*=\s*["']\s*javascript:/i);
            push(@style,   "$rel:$line") if ($row =~ /<style\b/i or $row =~ /\sstyle\s*=\s*["']/i);
        }
        close($fh);
    }
    is_deeply(\@script,  [], 'zadny element <script> s kodem ve strance')  or diag(join("\n", @script));
    is_deeply(\@handler, [], 'zadny atribut udalosti (on*=)')              or diag(join("\n", @handler));
    is_deeply(\@jsurl,   [], 'zadna adresa javascript:')                   or diag(join("\n", @jsurl));
    is_deeply(\@style,   [], 'zadny styl ve strance (<style>, atribut style)') or diag(join("\n", @style));
}

# =====================================================================================================
# D. skripty enginu
# =====================================================================================================
{
    my %js;
    foreach my $name (qw(pwe.js ajaxprogress.js responsive.js)) {
        open(my $fh, '<', "$ROOT/assets/javascript/$name") or die "$name: $!";
        local $/;
        $js{$name} = <$fh>;
        close($fh);
        (my $code = $js{$name}) =~ s{/\*.*?\*/}{}gs;
        $code =~ s{^\s*//.*$}{}mg;
        unlike($code, qr/\beval\s*\(|new\s+Function\b|set(?:Timeout|Interval)\s*\(\s*["']|document\.write|\.innerHTML\s*=|\.setAttribute\(\s*["']on|\.attr\(\s*["']on/, "$name: zadne vyhodnocovani retezcu jako kodu");
        unlike($code, qr/["']\s*<[a-z]+[^"']*\sstyle=/i, "$name: zadne HTML s atributem style skladane z retezcu");
        unlike($js{$name}, qr/[^\x00-\x7f]/, "$name: jen ASCII") unless ($name eq 'ajaxprogress.js');
    }

    my $pwe = $js{'pwe.js'};
    like($pwe, qr/\$\(document\)\.on\('click', '\[data-pwe-ajax\]'/,             'pwe.js: delegovana obsluha odkazu data-pwe-ajax');
    like($pwe, qr/\$\(document\)\.on\('submit', 'form\[data-pwe-ajaxform\]'/,    'pwe.js: delegovana obsluha formulare data-pwe-ajaxform');
    like($pwe, qr/\$\(document\)\.on\('change', '\[data-pwe-autosubmit\]'/,      'pwe.js: delegovana obsluha data-pwe-autosubmit');
    like($pwe, qr/document\.addEventListener\('click', function\(event\) \{[^}]*closest\('\[data-pwe-confirm\]'\)[\s\S]*?\}, true\);/, 'pwe.js: dotaz data-pwe-confirm ve fazi zachyceni (klik)');
    like($pwe, qr/document\.addEventListener\('submit', function\(event\) \{[\s\S]*?data-pwe-confirm[\s\S]*?\}, true\);/,               'pwe.js: dotaz data-pwe-confirm ve fazi zachyceni (formular)');
    like($pwe, qr/event\.isDefaultPrevented\(\)/,                                'pwe.js: formular obslouzeny AjaxFormAppender se neodesle dvakrat');
    like($pwe, qr/function pweTarget\(el, name\)[\s\S]*?\$\(document\)\.find\(value\)/, 'pwe.js: hodnota data-pwe-src/dst se bere jen jako selektor');
    unlike($pwe, qr/pweTarget[\s\S]{0,400}\$\(value\)/,                          '... nikdy jako HTML ($(value))');
    like($pwe, qr/new CustomEvent\('pwe:content', \{ bubbles: true \}\)/,        'pwe.js: udalost pwe:content po vlozeni odpovedi');
    like($pwe, qr/function AjaxFormAppender\(form\)[\s\S]*?pweAjaxSubmit\(\$\(this\), event\)/, 'pwe.js: AjaxFormAppender zustava a vola spolecne odeslani');
    foreach my $fn (qw(replaceHTMLSimple replaceHTML getAjaxAppender AjaxFormAppender pweAjaxSubmit pweTarget pweContentChanged scrollToMessenger)) {
        like($pwe, qr/^function \Q$fn\E\(/m, "pwe.js: funkce $fn");
    }

    my $progress = $js{'ajaxprogress.js'};
    like($progress, qr/document\.currentScript/, 'ajaxprogress.js: adresa assets/ podle adresy skriptu');
    like($progress, qr/pweAssetsUrl \+ 'images\/ajax-loader\.gif'/, '... obrazek indikatoru z ni');
    unlike($progress, qr/"<div id=/, 'ajaxprogress.js: vrstva se nesklada z retezce s id prvku');
}

# =====================================================================================================
# E. ukazkove stranky enginu
# =====================================================================================================
{
    my $E = web('T52ex', csp => $STRICT, pwe => {core_pages => ['errorPage', 'systemPage', 'formExamples', 'ajaxExamples', 'responsive'], core_sites => ['Default', 'Responsive']});

    my $x = cgi($E, query => 'page=formExamples');
    is($x->{'status'}, 200, 'formExamples: 200');
    my $ajax = () = $x->{'body'} =~ /<form [^>]*\bdata-pwe-ajaxform\b[^>]*>/g;
    is($ajax, 4, 'formExamples: ctyri formulare s data-pwe-ajaxform');
    my $forms = () = $x->{'body'} =~ /<form /g;
    cmp_ok($forms, '>', $ajax, '... a formulare bez AJAXu atribut nemaji');
    unlike($x->{'body'}, qr/<script(?![^>]*\bsrc=)[^>]*>/, 'formExamples: zadny skript ve strance');
    unlike($x->{'body'}, qr/AjaxFormAppender/,             '... ani volani AjaxFormAppender');

    $x = cgi($E, query => 'page=ajaxExamples');
    is($x->{'status'}, 200, 'ajaxExamples: 200');
    like($x->{'body'}, qr/<a id="replaceHTMLSimple_I_SRC"[^>]* data-pwe-ajax="html" data-pwe-dst="#replaceHTMLSimple_I_DST" href="">/, 'ajaxExamples: odkaz s cilem jako selektor');
    like($x->{'body'}, qr/<a id="replaceHTML_I_SRC"[^>]* data-pwe-ajax="json" href="">/,                                              'ajaxExamples: odkaz JSON');
    like($x->{'body'}, qr/<a id="replaceHTMLRedirect"[^>]* data-pwe-ajax="json" data-pwe-src="none" data-pwe-dst="none" href="">/,    'ajaxExamples: odkaz bez indikatoru');
    unlike($x->{'body'}, qr/\son[a-z]+\s*=\s*["']/, 'ajaxExamples: zadny atribut udalosti');
    unlike($x->{'body'}, qr/<script(?![^>]*\bsrc=)[^>]*>/, 'ajaxExamples: zadny skript ve strance');

    $x = cgi($E, query => 'page=responsive');
    is($x->{'status'}, 200, 'responsive: 200');
    like($x->{'body'}, qr/<a class="change-device desktop" data-pwe-device="desktop">/, 'responsive: prepinac zarizeni atributem');
    like($x->{'body'}, qr/<script src="\/assets\/javascript\/responsive\.js"><\/script>/, 'responsive: skript ze souboru');
    unlike($x->{'body'}, qr/\son[a-z]+\s*=\s*["']|<script(?![^>]*\bsrc=)[^>]*>/, 'responsive: zadny kod ve strance');
    $x = cgi($E, script => '/assets/javascript/responsive.js', query => '');
    is($x->{'status'}, 200, 'assets/javascript/responsive.js se vydava');

    # stejne stranky bez politiky: zapis s onclick jako dosud
    my $L = web('T52loose', pwe => {core_pages => ['errorPage', 'systemPage', 'ajaxExamples']});
    $x = cgi($L, query => 'page=ajaxExamples');
    like($x->{'body'}, qr/<a id="replaceHTML_I_SRC"[^>]* onclick="replaceHTML\(this\.getAttribute\(&#39;data-pwe-href&#39;\),\$\(this\)\); return false;" href="">/, 'web bez politiky: ajaxExamples s onclick');
    unlike($x->{'body'}, qr/data-pwe-ajax=/, '... bez data-pwe-ajax');
}

# =====================================================================================================
# F. make check
# =====================================================================================================
{
    my $check = sub {
        my ($web) = @_;
        return scalar(`$^X $ROOT/tools/check-webapp.pl --static $web 2>&1`);
    };

    my %bad = (
        'Pages/cp/a.html' => qq{<p>ok</p>\n<a href="#" onclick="smazat()">x</a>\n<button onClick='x()'>y</button>\n},
        'Pages/cp/b.html' => qq{[%# <script>komentar</script> %]\n<script src="static/js/a.js"></script>\n<script type="application/json" id="d">{}</script>\n<script type="text/plain" data-pwe-consent="analytics" src="x.js"></script>\n<script>\nalert(1);\n</script>\n},
        'Pages/cp/c.html' => qq{<a href="javascript:void(0)">x</a>\n},
        'Pages/cp/d.html' => qq{<a [% INCLUDE templates/href.tmpl href=u ajaxhtml=1 dst="\\\$('#ok')" %]>a</a>\n<a [% INCLUDE templates/href.tmpl href=u ajaxhtml=1 dst="#ok" %]>b</a>\n<a [% INCLUDE templates/href.tmpl href=u ajaxhtml=1 dst="\\\$(this).parent()" %]>c</a>\n},
        'Pages/cp/e.html' => qq{<p style="color: red">x</p>\n<style>p { color: red }</style>\n},
        'Pages/cp/f.html' => qq{<p class="x" data-style="a" data-onclick="b">cisty soubor</p>\n},
        'Pages/cp/main.html' => qq{<p>x</p>\n},
    );

    my $S   = web('T52check', csp => $STRICT, files => {%bad});
    my $out = $check->($S);
    my ($script) = $out =~ /^(WARN skript vlozeny do stranky:.*)$/m;
    my ($style)  = $out =~ /^(WARN styl vlozeny do stranky:.*)$/m;
    ok(defined($script), 'make check: varovani na skript ve strance') or diag($out);
    ok(defined($style),  'make check: varovani na styl ve strance')   or diag($out);
    $script = '' unless (defined($script));
    $style  = '' unless (defined($style));
    like($script, qr/Pages\/cp\/a\.html:2 \(atribut onclick\)/,                               '... atribut onclick s radkem');
    like($script, qr/Pages\/cp\/b\.html:5 \(element <script> bez src\)/,                      '... element script bez src; komentar, src, datovy blok a odlozeny skript se nehlasi');
    like($script, qr/Pages\/cp\/c\.html:1 \(adresa javascript:\)/,                             '... adresa javascript:');
    like($script, qr/Pages\/cp\/d\.html:3 \(vyraz JavaScriptu v src\/dst sablony href\.tmpl\)/, '... vyraz v href.tmpl, ktery nejde prevest na selektor');
    unlike($script, qr/Pages\/cp\/[ef]\.html|Pages\/cp\/main\.html/,                           '... soubory bez skriptu se nehlasi');
    like($script, qr/celkem 5 mist/,                                                           '... pocet mist');
    like($style, qr/Pages\/cp\/e\.html:1 \(atribut style\)/, 'make check: styl - prvni misto v souboru');
    like($style, qr/celkem 2 mist/,                          '... pocet mist');
    unlike($style, qr/Pages\/cp\/[abcdf]\.html/,             '... soubory bez stylu se nehlasi');

    # politika, ktera kod ve strance dovoluje, a web bez politiky: bez hlaseni
    foreach my $csp ($LOOSE, '') {
        my $N = web('T52check' . (length($csp) ? 'loose' : 'none'), csp => $csp, files => {%bad});
        unlike($check->($N), qr/vlozeny do stranky/, 'make check: ' . (length($csp) ? "politika s 'unsafe-inline'" : 'web bez politiky') . ' bez hlaseni');
    }

    # prisne jen skripty
    my $M = web('T52checkmix', csp => "script-src 'self'; style-src 'self' 'unsafe-inline'", files => {%bad});
    $out = $check->($M);
    like($out, qr/^WARN skript vlozeny do stranky:/m,   'make check: prisna jen pro skripty hlasi skripty');
    unlike($out, qr/^WARN styl vlozeny do stranky:/m,   '... a styly ne');

    # cisty web
    my $C = web('T52checkok', csp => $STRICT, files => {'Pages/cp/f.html' => $bad{'Pages/cp/f.html'}, 'Pages/cp/main.html' => qq{<p>x</p>\n}});
    $out = $check->($C);
    like($out, qr/^OK   http\.csp: zadny skript vlozeny do stranky \(\d+ sablon\)/m, 'make check: cisty web - OK pro skripty');
    like($out, qr/^OK   http\.csp: zadny styl vlozeny do stranky/m,                  '... a pro styly');
}

done_testing();
