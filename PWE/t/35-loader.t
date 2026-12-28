#!/usr/bin/env perl
# Spolecny zaklad loaderu Libs::Loader a jeho potomci Libs::Pages, Libs::Sites, Libs::Services
# a Libs::Entities: dedicnost, nezmeneny seznam metod a jejich signatur, spolecne hledani modulu ve
# dvou korenech, texty a balicek zaznamu v logu, chovani po padu, nic navic na ceste requestu
# a spolecna kostra kontrol 'exist' / 'validate' / 'unique' (a 'defined') v Libs::Pages.
#
# Test si svuj web zaklada sam v docasnem adresari (dva koreny: pwe.home = docasny web, pwe.core = engine),
# fixture weby v t/fixtures nemeni. Databazi nahrazuje entita Entities::Mock v docasnem webu.
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use lib "$FindBin::Bin/lib";
use lib "$FindBin::Bin/..";
use PWE::TestEnv;

my $ROOT = PWE::TestEnv::root();
my $TMP  = tempdir('pwe-t35-XXXXXX', TMPDIR => 1, CLEANUP => 1);
my $WEB  = "$TMP/web/";

sub put {
    my ($file, $text) = @_;
    (my $dir = $file) =~ s{/[^/]+$}{};
    make_path($dir) unless (-d $dir);
    open(my $fh, '>', $file) or die "$file: $!";
    print $fh $text;
    close($fh);
}

sub slurp {
    my ($file) = @_;
    open(my $fh, '<', $file) or return '';
    local $/;
    my $t = <$fh>;
    close($fh);
    return (defined($t) ? $t : '');
}

# Kod souboru bez POD jako pole [cislo radku, nazev sub (nebo ''), text radku].
sub code_lines {
    my ($file) = @_;
    my (@out, $pod, $sub);
    my $n = 0;
    $sub = '';
    foreach my $line (split(/\n/, slurp($file))) {
        $n++;
        if ($line =~ /^=cut\b/) { $pod = 0; next; }
        if ($line =~ /^=[a-z]/) { $pod = 1; next; }
        next if ($pod);
        $sub = $1 if ($line =~ /^sub\s+(\w+)/);
        push(@out, [$n, $sub, $line]);
        $sub = '' if ($line =~ /^}/);
    }
    return @out;
}

my %FILE = map { ("Libs::$_" => "$ROOT/Libs/$_.pm") } qw(Loader Pages Sites Services Entities);
my @LOADERS = qw(Libs::Pages Libs::Sites Libs::Services Libs::Entities);

# ---------------------------------------------------------------------------------------------
# 1. Tridy: dedicnost, seznam metod a signatury z verze pred zavedenim Libs::Loader
# ---------------------------------------------------------------------------------------------
require Libs::Loader;
require Libs::Log;
require Libs::Pages;
require Libs::Sites;
require Libs::Services;
require Libs::Entities;

# Hlavicky POD (viditelnost a signatura) vsech metod loaderu ve verzi 3.0.0 pred zavedenim Libs::Loader.
my %API = (
    'Libs::Pages' => [
        'Public new($conf,$log,$validate,$dbi,$user,$web,$entities,$services,$sites)',
        'Private loadPages()',
        'Private autostarts()',
        'Private findPages()',
        'Private loadPage($page)',
        'Private checkPageAtributes($page)',
        'Private registerSite($page)',
        'Private registerService($page)',
        'Private registerResourceBundle($page)',
        'Private autostart($page)',
        'Private callPageMethod($page,$method,$value)',
        'Public callPageFunc($page,$func,$internal)',
        'Private checkRequest($page,$func,$internal)',
        'Public getRejectReason()',
        'Private getKnownMethods()',
        'Public isKnownMethod($method)',
        'Public getAllowedMethods($page,$func)',
        'Public isMethodDeclared($page,$func,$method)',
        'Private checkMethod($page,$func,$method)',
        'Private isInternalFunc($page,$func)',
        'Private isLoggedIn()',
        'Private isCsrfRequired($page,$func,$method)',
        'Private getRequestCsrfToken()',
        'Private reloadPage($page)',
        'Private unloadPage($page)',
        'Private accessFunc($page,$func)',
        'Private checkInputData($page,$func)',
        'Private replaceInputParameters($page,$func,$replace,$error)',
        'Private resolveReplaceMethod($meth)',
        'Private hasParamValue($parameter)',
        'Private isEmptyValue($value)',
        'Private replaceInputParametersHelper($page,$object,$method,$value)',
        'Private checkDefined($page,$func,$opt,$error)',
        'Private checkExist($page,$func,$opt,$error)',
        'Private checkParameters($page,$func,$opt,$error)',
        'Private checkUnique($page,$func,$opt,$error)',
        'Private checkRules($page,$func,$rules,$error)',
        q{Private validate([ 'Pages::<page>::<metoda>', $error_key, $value, @args ])},
        'Private logInputError($text)',
        'Public getLoadPagesList()',
        'Public getPageObject($page)',
        'Private getPageAtribute($page,$key,$value,$default)',
        'Private getPnameCname($value)',
        'Public isExistPage($page)',
        'Public isExistPageMethod($page,$method)',
        'Private isExistPageAtribute($page,$key,$value)',
        'Public isExistPageFunc($page,$func)',
        'Private KOMODO()',
    ],
    'Libs::Sites' => [
        'Public new($conf,$log,$validate,$dbi,$user,$web,$entities,$services)',
        'Private loadSites()',
        'Private registerServices()',
        'Private registerSites()',
        'Private autostarts()',
        'Public newRequest()',
        'Public flush()',
        'Private findSites()',
        'Private loadSite($site)',
        'Private registerService($site)',
        'Private registerSite($site)',
        'Private autostart($site)',
        'Private callSiteMethod($site,$method,$value)',
        'Private unloadSite($site)',
        'Public getLoadSitesList()',
        'Public getSiteObject($site)',
        'Public isExistSite($site)',
        'Public isExistSiteMethod($site,$method)',
        'Private KOMODO()',
    ],
    'Libs::Services' => [
        'Public new($conf,$log,$validate,$dbi,$user,$web,$entities)',
        'Private loadServices()',
        'Private registerServices()',
        'Private autostarts()',
        'Public newRequest()',
        'Public flush()',
        'Private findServices()',
        'Private loadService($service)',
        'Private registerService($service)',
        'Private autostart($service)',
        'Private callServiceMethod($service,$method,$value)',
        'Private unloadService($service)',
        q{Private validate([ 'Services::<service>::<metoda>', $error_key, $value, @args ])},
        'Public getLoadServicesList()',
        'Public getServiceObject($service)',
        'Public isExistService($service)',
        'Public isExistServiceMethod($service,$method)',
        'Private KOMODO()',
    ],
    'Libs::Entities' => [
        'Public new($conf,$log,$validate,$dbi,$user,$web)',
        'Private loadEntities()',
        'Private findEntities()',
        'Private validName($entity)',
        'Private loadEntity($entity)',
        'Public createEntityObject($entity,$opts)',
        'Private unloadEntity($entity)',
        q{Private validate([ 'Entities::<entity>::<sloupec>[::<primaryID>]', $error_key, $value ])},
        'Public getEntityObject($entity)',
        'Public getLoadEntitiesList()',
        'Private getEntitiesResourceBundleDir()',
        'Public isExistEntity($entity)',
        'Private KOMODO()',
    ],
);

# Obecne metody spolecne tridy (potomek je dedi nebo prepisuje).
my @GENERIC = qw(findModules validModuleName requireModule loadModules loadModule unloadModule injectModules
  autostartModules autostartModule callModuleMethod moduleCrashed getLoadedList getModuleObject unknownModule
  isLoaded hasModuleMethod);

{
    no strict 'refs';
    is_deeply([grep { !defined(&{"Libs::Loader::$_"}) } @GENERIC], [], 'Libs::Loader definuje vsechny obecne metody');
    ok(!defined(&{"Libs::Loader::logAs"}), 'Libs::Loader nema vlastni logAs (zapisuje jen potomek)');
    ok(!defined(&{"Libs::Loader::new"}),   'Libs::Loader nema konstruktor (stav drzi potomek)');
    ok(!defined(&{"Libs::Loader::loaderArguments"}), 'Libs::Loader nema loaderArguments (dodava potomek)');

    foreach my $class (@LOADERS) {
        ok($class->isa('Libs::Loader'), "$class je potomek Libs::Loader");
        is_deeply([@{"${class}::ISA"}], ['Libs::Loader'], "$class dedi jen z Libs::Loader");
        ok(defined(&{"${class}::logAs"}), "$class definuje logAs ve svem balicku");

        my $pod   = slurp($FILE{$class});
        my %heads = map { $_ => 1 } ($pod =~ /^=head2 B<\[((?:Public|Private)\] .*)>$/mg);
        my (@nosub, @nopod);
        foreach my $head (@{$API{$class}}) {
            my ($vis, $sig) = split(/ /, $head, 2);
            (my $name = $sig) =~ s/\(.*//s;
            push(@nosub, $name) unless (defined(&{"${class}::$name"}));
            push(@nopod, $head) unless ($heads{"$vis] $sig"});
        }
        is_deeply(\@nosub, [], "$class: kazda metoda z verze pred Libs::Loader je definovana primo v balicku");
        is_deeply(\@nopod, [], "$class: viditelnost a signatura metod v POD se nezmenila");
    }

    # obecne metody, ktere typ meni, jsou prepsane v jeho balicku; ostatni se dedi
    my %OVERRIDE = (
        'Libs::Pages'    => [qw(moduleCrashed unknownModule unloadModule)],
        'Libs::Sites'    => [],
        'Libs::Services' => [],
        'Libs::Entities' => [qw(loadModule unknownModule unloadModule)],
    );
    foreach my $class (@LOADERS) {
        is_deeply([sort grep { defined(&{"${class}::$_"}) } @GENERIC], $OVERRIDE{$class}, "$class prepisuje jen: " . (join(', ', @{$OVERRIDE{$class}}) || 'nic'));
        is($class->can('findModules'), \&Libs::Loader::findModules, "$class hleda moduly spolecnou metodou findModules");
    }
    ok(defined(&{"Libs::$_->[0]::loaderArguments"}) ? $_->[1] : !$_->[1], "Libs::$_->[0]: loaderArguments " . ($_->[1] ? 'ma' : 'nema (instance vznika pres createEntityObject)'))
      foreach (['Pages', 1], ['Sites', 1], ['Services', 1], ['Entities', 0]);
}

# ---------------------------------------------------------------------------------------------
# 2. Zdrojovy kod: spolecna trida nema stav a nevola log sama, potomci neprochazeji adresare
# ---------------------------------------------------------------------------------------------
{
    my @loader = code_lines($FILE{'Libs::Loader'});
    is_deeply([map { "$_->[0]: $_->[2]" } grep { $_->[2] =~ /\$LOG\b|\$CONF\b|\bcaller\b/ } @loader], [], 'Libs::Loader: zadne $LOG, $CONF ani caller - do logu jen pres logAs potomka');
    is_deeply([map { "$_->[0]: $_->[2]" } grep { $_->[1] eq '' and $_->[2] =~ /^\s*(?:my|our|state)\b/ } @loader], [], 'Libs::Loader: zadne promenne na urovni souboru');
    is_deeply([map { "$_->[0]: $_->[2]" } grep { $_->[2] =~ /\beval\s*(?:"|'|\$|\()/ } @loader], [], 'Libs::Loader: zadny eval retezce (nazev modulu se nevyhodnocuje jako kod)');

    # prochazeni adresaru a Class::Inspector jen pri nacitani modulu
    my (%scan, %inspect);
    foreach my $class (sort keys %FILE) {
        foreach my $l (code_lines($FILE{$class})) {
            $scan{"${class}::$l->[1]"}++    if ($l->[2] =~ /\b(?:opendir|readdir|glob|File::Find)\b/);
            $inspect{"${class}::$l->[1]"}++ if ($l->[2] =~ /Class::Inspector/);
        }
    }
    is_deeply([sort keys %scan], ['Libs::Loader::findModules', 'Libs::Pages::registerResourceBundle'], 'adresare prochazi jen findModules a registerResourceBundle');
    is_deeply([sort keys %inspect], ['Libs::Loader::', 'Libs::Loader::loadModule'], 'Class::Inspector pouziva jen Libs::Loader::loadModule');

    foreach my $class (@LOADERS) {
        my @code = code_lines($FILE{$class});
        ok((grep { $_->[2] =~ /^use base qw\(Libs::Loader\);/ } @code), "$class: use base qw(Libs::Loader)");
        ok((grep { $_->[1] eq 'new' and $_->[2] =~ /'loader'\s*=>\s*\$TYPE/ } @code), "$class: konstruktor uklada popis typu do \$self->{'loader'}");
    }
}

# ---------------------------------------------------------------------------------------------
# 3. Spolecne hledani modulu ve dvou korenech (findModules)
# ---------------------------------------------------------------------------------------------
{
    my $F = "$TMP/find";
    put("$F/web/Alpha/Alpha.pm",       "1;\n");
    put("$F/web/Shared/Shared.pm",     "1;\n");
    put("$F/web/NoFile/other.pm",      "1;\n");    # adresar bez <X>/<X>.pm
    put("$F/web/.hidden/.hidden.pm",   "1;\n");    # skryty adresar
    put("$F/web/Plain.pm",             "1;\n");    # soubor, ne adresar
    put("$F/web/a-b/a-b.pm",           "1;\n");    # neplatny nazev: najde se, odmitne ho az loadModule
    put("$F/core/Shared/Shared.pm",    "1;\n");    # stejny nazev jako ve webu
    put("$F/core/Beta/Beta.pm",        "1;\n");
    put("$F/core/Gamma/Gamma.pm",      "1;\n");
    put("$F/core/Alpha/Alpha.pm",      "1;\n");

    my $web = {'dir' => "$F/web/", 'allowed' => undef};
    my $find = sub { return [Libs::Loader->findModules(@_)] };

    is_deeply($find->($web), ['Alpha', 'Shared', 'a-b'], 'jeden koren: jen adresare s <X>/<X>.pm, abecedne');
    is_deeply($find->($web, {'dir' => "$F/core/", 'allowed' => {'Beta' => 1, 'Shared' => 1, 'Nope' => 1}}), ['Alpha', 'Beta', 'Shared', 'a-b'], 'dva koreny: z enginu jen povolene (pwe.core_<typ>), neexistujici povoleny nevadi');
    is_deeply($find->($web, {'dir' => "$F/core/", 'allowed' => undef}), ['Alpha', 'Beta', 'Gamma', 'Shared', 'a-b'], 'dva koreny bez omezeni ("*"): vse z enginu, kazdy nazev jednou');
    is_deeply($find->($web, {'dir' => "$F/core/", 'allowed' => {}}), ['Alpha', 'Shared', 'a-b'], 'prazdny seznam povolenych: z enginu nic');
    is_deeply($find->({'dir' => "$F/neni/", 'allowed' => undef}, $web), ['Alpha', 'Shared', 'a-b'], 'chybejici adresar korene se preskoci');
    is_deeply($find->({'dir' => "$F/core/", 'allowed' => {'Gamma' => 1}}, $web), ['Alpha', 'Gamma', 'Shared', 'a-b'], 'omezeni plati jen pro svuj koren');
    is_deeply($find->(), [], 'bez korenu prazdny seznam');
    is_deeply([map { Libs::Loader->validModuleName($_) } ('Mock', 'a-b', undef, '', '9x', '_x', "x\n", ['x'], 'A::B', '../x')], [1, 0, 0, 0, 0, 1, 0, 0, 0, 0], 'validModuleName: jen identifikator Perlu');
}

# ---------------------------------------------------------------------------------------------
# 4. Docasny web
# ---------------------------------------------------------------------------------------------
put("${WEB}conf/web.conf", <<'CONF');
{
    pwe => {
        home              => undef,
        upload_dir        => "ramdisk/upload/",
        opts_dir          => "ramdisk/opts/",
        expire_opts_time  => 48,
        default_tmpl      => "templates/",
        pages_dir         => "Pages/",
        sites_dir         => "Sites/",
        services_dir      => "Services/",
        entities_dir      => "Entities/",
        smtp_servers      => ['smtp_test'],
        enable_opt        => 1,
        save_opt_to       => "file",
        cgi_script_name   => undef,
        cgi_disableupload => 0,
        cgi_maxfilesize   => 1048576,
        assets_file       => "/favicon.ico, robots.txt",
        assets_dir        => "assets/, static/",
        assets_browse_dir => "static/",
        default_page      => "okPage",
        require_core      => ">=1.0",
        core_pages        => ["errorPage", "systemPage", "nopeCorePage"],
        core_sites        => ["Default"],
        core_services     => [],
        core_entities     => [],
        default_func      => "default",
        development       => 0,
        prettyhtml        => 0,
        strict_validation => 0,
    },
    smtp_test => { host => "127.0.0.1", port => 1, timeout => 1, debug => 0, hello => "pwe.test" },
    http => {
        http_host_path      => "/",
        layout_error_header => "templates/LayoutErrorHeader.html",
        layout_error_body   => "templates/LayoutErrorBody.html",
        languages           => ["CZE", "EN"],
        name                => 'PWE T35',
        title               => 'PWE T35',
        keywords            => '',
        description         => 'fixture',
        cookie_name         => 'PWE-T35',
        base_url            => 'test.local',
        cookie_expire_guest => 2,
        cookie_expire_user  => 30,
        csrf_check          => 0,
    },
    web  => { email_admin => 'admin@test.local', email_subtitle => 'PWE T35', access_vat => [21] },
    tmpl => { croot => "ramdisk/templates/", cache => 1 },
    log  => { loglevel => 4, logout => "ramdisk/engine.log", log_delay => 1, log_delay_minimum => 0, filter_list => [], exclude_list => [] },
};
CONF

# --- stranky ---------------------------------------------------------------------------------
put("${WEB}Pages/okPage/rb.tmpl",    "[% SET rb.okpage.title = \"OK\" %]\n\n");
put("${WEB}Pages/okPage/rb_EN.tmpl", "[% SET rb.okpage.title = \"OK\" %]\n\n");
put("${WEB}Pages/okPage/okPage.pm", <<'PAGE');
package Pages::okPage::okPage;

use strict;

our $NEW = 0;

sub new {
    my ($class, $self, @singletons) = @_;
    $NEW++;
    $self->{'argrefs'} = [map { ref($_) } @singletons];
    foreach my $f (qw(default dies ex ents uniq defd)) { $self->{'func'}->{$f} = []; }
    foreach my $f (qw(ex ents uniq defd)) { $self->{'error'}->{$f} = 'error'; }
    $self->{'exist'}->{'ex'}      = [];
    $self->{'validate'}->{'ents'} = [];
    $self->{'unique'}->{'uniq'}   = [];
    $self->{'defined'}->{'defd'}  = {};
    bless $self, $class;
    return $self;
}

# injektory zapisuji poradi, v jakem je engine volal
sub Site_okSite    { my ($self, $in) = @_; $self->{'inj'} .= 'S'; }
sub Site_Default   { my ($self, $in) = @_; $self->{'inj'} .= 'D'; }
sub Service_okSvc  { my ($self, $in) = @_; $self->{'inj'} .= 'v'; $self->{'svc'} = $in; }
sub Service_depSvc { my ($self, $in) = @_; $self->{'inj'} .= 'd'; }
sub autostart      { my $self = shift; $self->{'autostarted'}++; return 7; }
sub KOMODO         { return; }

sub default { print "Content-Type: text/plain\n\nFUNC default"; }
sub dies    { die "page boom\n"; }
sub ex      { print "Content-Type: text/plain\n\nFUNC ex"; }
sub ents    { print "Content-Type: text/plain\n\nFUNC ents"; }
sub uniq    { print "Content-Type: text/plain\n\nFUNC uniq"; }
sub defd    { print "Content-Type: text/plain\n\nFUNC defd"; }
sub error   { my ($self, $error) = @_; $self->{'last_error'} = $error; print "Content-Type: text/plain\n\nERROR"; }
sub ret1    { return 1; }
sub ret5    { return 5; }
sub retref  { return [1]; }

1;
PAGE
put("${WEB}Pages/a-b/a-b.pm",          "package Pages::a_b; sub new { bless {}, shift } 1;\n");
put("${WEB}Pages/noFile/other.pm",     "1;\n");
put("${WEB}Pages/synPage/synPage.pm",  "package Pages::synPage::synPage;\nsub new { bless {}, shift \n1;\n");
put("${WEB}Pages/ctorPage/ctorPage.pm", "package Pages::ctorPage::ctorPage;\nsub new { die \"page ctor boom\\n\" }\nsub KOMODO { return; }\n1;\n");
put("${WEB}Pages/nonrefPage/nonrefPage.pm", "package Pages::nonrefPage::nonrefPage;\nsub new { return 0 }\nsub KOMODO { return; }\n1;\n");
put("${WEB}Pages/noSitePage/noSitePage.pm", <<'PAGE');
package Pages::noSitePage::noSitePage;
use strict;
sub new { my ($c, $s) = @_; $s->{'func'}->{'default'} = []; bless $s, $c }
sub Site_Missing { }
sub Service_okSvc { }
sub KOMODO { return; }
sub default { print "x"; }
1;
PAGE
put("${WEB}Pages/noSvcPage/noSvcPage.pm", <<'PAGE');
package Pages::noSvcPage::noSvcPage;
use strict;
sub new { my ($c, $s) = @_; $s->{'func'}->{'default'} = []; bless $s, $c }
sub Site_Default { }
sub Service_Missing { }
sub KOMODO { return; }
sub default { print "x"; }
1;
PAGE

# --- sluzby ----------------------------------------------------------------------------------
put("${WEB}Services/okSvc/okSvc.pm", <<'SVC');
package Services::okSvc::okSvc;
use strict;
sub new { my ($class, @args) = @_; return bless {requests => 0, flushed => 0, argrefs => [map { ref($_) } @args]}, $class; }
sub KOMODO     { return; }
sub autostart  { my $self = shift; $self->{'autostarted'}++; }
sub newRequest { my $self = shift; $self->{'requests'}++; }
sub flush      { my $self = shift; $self->{'flushed'}++; }
sub crash      { die "service boom\n"; }
sub echo       { my ($self, $v) = @_; return $v; }
1;
SVC
put("${WEB}Services/depSvc/depSvc.pm", <<'SVC');
package Services::depSvc::depSvc;
use strict;
sub new { my ($class) = @_; return bless {inj => ''}, $class; }
sub KOMODO { return; }
sub Service_okSvc  { my ($self, $in) = @_; $self->{'inj'} .= ref($in); }
sub Service_depSvc { my ($self, $in) = @_; $self->{'inj'} .= '+self'; }
1;
SVC
put("${WEB}Services/missSvc/missSvc.pm", <<'SVC');
package Services::missSvc::missSvc;
use strict;
sub new { my ($class) = @_; return bless {}, $class; }
sub KOMODO { return; }
sub Service_Missing { }
sub autostart { die "nesmi se volat\n"; }
1;
SVC
put("${WEB}Services/ctorSvc/ctorSvc.pm", "package Services::ctorSvc::ctorSvc;\nsub new { die \"svc ctor boom\\n\" }\n1;\n");
put("${WEB}Services/synSvc/synSvc.pm",   "package Services::synSvc::synSvc;\nsub new { bless {}, shift \n1;\n");
put("${WEB}Services/a-b/a-b.pm",         "package Services::a_b; 1;\n");

# --- vzhledy ---------------------------------------------------------------------------------
put("${WEB}Sites/okSite/okSite.pm", <<'SITE');
package Sites::okSite::okSite;
use strict;
sub new { my ($class, @args) = @_; return bless {inj => '', argrefs => [map { ref($_) } @args], requests => 0, flushed => 0}, $class; }
sub KOMODO { return; }
sub Site_Default   { my ($self, $in) = @_; $self->{'inj'} .= 'D'; }
sub Service_okSvc  { my ($self, $in) = @_; $self->{'inj'} .= 'v'; }
sub Service_depSvc { my ($self, $in) = @_; $self->{'inj'} .= 'd'; }
sub Service_aaSvc  { my ($self, $in) = @_; $self->{'inj'} .= 'a'; }
sub autostart  { my $self = shift; $self->{'autostarted'}++; }
sub newRequest { my $self = shift; $self->{'requests'}++; }
sub flush      { my $self = shift; $self->{'flushed'}++; }
sub crash      { die "site boom\n"; }
sub echo       { my ($self, $v) = @_; return $v; }
1;
SITE
put("${WEB}Services/aaSvc/aaSvc.pm", "package Services::aaSvc::aaSvc;\nsub new { bless {}, shift }\nsub KOMODO { return; }\n1;\n");
put("${WEB}Sites/missSite/missSite.pm",   "package Sites::missSite::missSite;\nsub new { bless {}, shift }\nsub Service_Missing { }\nsub Site_Default { }\nsub KOMODO { return; }\n1;\n");
put("${WEB}Sites/missSite2/missSite2.pm", "package Sites::missSite2::missSite2;\nsub new { bless {}, shift }\nsub Site_Missing { }\nsub Service_okSvc { }\nsub KOMODO { return; }\n1;\n");
put("${WEB}Sites/ctorSite/ctorSite.pm",   "package Sites::ctorSite::ctorSite;\nsub new { die \"site ctor boom\\n\" }\n1;\n");
put("${WEB}Sites/a-b/a-b.pm",             "package Sites::a_b; 1;\n");

# --- entity (bez databaze: jednoducha trida s rozhranim, ktere pouziva validace) ------------------
put("${WEB}Entities/Mock/Mock.pm", <<'ENT');
package Entities::Mock::Mock;
use strict;
our @CALLS;
our @NEW;
sub new {
    my ($class, @a) = @_;
    my $opts = $a[6];
    push(@NEW, (ref($opts) ? 'HASH' : (defined($opts) ? "id=$opts" : 'new')));
    return bless {errors => [], unique => 1, uerr => 0, id => (ref($opts) ? undef : $opts), values => {}}, $class;
}
sub getTableName           { return 'mock'; }
sub setUniqueCheckValue    { push(@CALLS, "uniq=$_[1]"); $_[0]->{'unique'} = $_[1]; }
sub existsPublicMethodName { return ($_[1] =~ /\A(?:login|crash|code)\z/) ? 1 : 0; }
sub clearAllMethod         { push(@CALLS, 'clear'); $_[0]->{'errors'} = []; $_[0]->{'unique'} = 1; $_[0]->{'uerr'} = 0; }
sub getErrorList           { return $_[0]->{'errors'}; }
sub error                  { return (@{$_[0]->{'errors'}} ? 1 : 0); }
sub existsUniqueError      { return $_[0]->{'uerr'}; }
sub getValue               { return $_[0]->{'values'}->{$_[1]}; }
sub CheckUniqueValue {
    my ($self, $col, $who, $value) = @_;
    push(@CALLS, "CheckUniqueValue($col," . (defined($value) ? $value : 'undef') . ",id=" . (defined($self->{'id'}) ? $self->{'id'} : 'new') . ")");
    if (defined($value) and lc($value) eq 'dup') { $self->{'uerr'} = 1; push(@{$self->{'errors'}}, 'dup'); }
}
sub login {
    my ($self, $v) = @_;
    push(@CALLS, "login($v)");
    if (length($v) > 5) { push(@{$self->{'errors'}}, 'too long'); return undef; }
    $self->{'values'}->{'login'} = $v;
    return $v;
}
sub code {
    my ($self, $v) = @_;
    push(@CALLS, "code($v)");
    $self->{'values'}->{'code'} = uc($v);
    return uc($v);
}
sub crash  { push(@CALLS, "crash($_[1])"); die "setter boom\n"; }
sub select { my ($self, $sql, $bind) = @_; push(@CALLS, "select($sql|$bind->[0])"); return Entities::Mock::Stmt->new(($bind->[0] =~ /^known/i) ? 1 : undef); }
package Entities::Mock::Stmt;
sub new { my ($c, $v) = @_; return bless {v => $v}, $c; }
sub fetchrow_array { return $_[0]->{'v'}; }
sub finish         { return 1; }
1;
ENT
put("${WEB}Entities/badEnt/badEnt.pm",   "package Entities::badEnt::badEnt;\nsub new { die \"ent ctor boom\\n\" }\n1;\n");
put("${WEB}Entities/nullEnt/nullEnt.pm", "package Entities::nullEnt::nullEnt;\nsub new { return undef }\n1;\n");
put("${WEB}Entities/a-b/a-b.pm",         "package Entities::a_b; 1;\n");

# ---------------------------------------------------------------------------------------------
# Log do souboru; hlaseni chyb se neposilaji, jen zaznamenavaji (kdo, co)
# ---------------------------------------------------------------------------------------------
my $LOGFILE = "${WEB}ramdisk/engine.log";
my $logpos  = 0;

# Vrati nove radky logu od minuleho volani bez casu, hostitele a id requestu: "[E] Balicek:radek :: text".
sub new_log {
    open(my $fh, '<', $LOGFILE) or return ();
    seek($fh, $logpos, 0);
    local $/;
    my $t = <$fh>;
    $logpos = tell($fh);
    close($fh);
    return map { my $l = $_; $l =~ s/^.*?(?=\[\w\] [\w:]+:\d+ :: )//; $l } split(/\n/, (defined($t) ? $t : ''));
}

# Radek "[<uroven>] <balicek>:<radek> :: <text>" (text od zacatku zpravy; $exact = az do konce radku).
sub has_log {
    my ($lines, $level, $pkg, $text, $exact) = @_;
    my $re = ($exact ? qr/\A\[\Q$level\E\] \Q$pkg\E:\d+ :: \Q$text\E\z/ : qr/\A\[\Q$level\E\] \Q$pkg\E:\d+ :: \Q$text\E/);
    return scalar(grep { $_ =~ $re } @{$lines});
}

my @REPORTS;
{
    no warnings qw(redefine once);
    *Libs::Log::sendErrorReport = sub { my ($self, @args) = @_; push(@REPORTS, [scalar(caller), @args]); return 1; };
}

my $E = PWE::TestEnv->boot(app => $WEB, core => $ROOT);
my ($P, $S, $ST, $EN, $U, $W, $LOG, $CONF) = @{$E}{qw(PAGES SERVICES SITES ENTITIES USER WEB LOG CONF)};
my @BOOT = new_log();

# ---------------------------------------------------------------------------------------------
# 5. Nactene moduly a registr
# ---------------------------------------------------------------------------------------------
is_deeply([$P->findPages()],     [qw(a-b ctorPage errorPage noSitePage noSvcPage nonrefPage okPage synPage systemPage)], 'findPages: web + povolene stranky enginu (ostatni stranky enginu ne)');
is_deeply([$S->findServices()],  [qw(a-b aaSvc ctorSvc depSvc missSvc okSvc synSvc)], 'findServices: jen web (pwe.core_services je prazdne)');
is_deeply([$ST->findSites()],    [qw(Default a-b ctorSite missSite missSite2 okSite)], 'findSites: web + Default z enginu (Responsive ne)');
is_deeply([$EN->findEntities()], [qw(Mock a-b badEnt nullEnt)], 'findEntities: jen web');

is_deeply([sort @{$P->getLoadPagesList()}],     [qw(errorPage okPage systemPage)], 'nactene stranky');
is_deeply([sort @{$S->getLoadServicesList()}],  [qw(aaSvc depSvc okSvc)],          'nactene sluzby');
is_deeply([sort @{$ST->getLoadSitesList()}],    [qw(Default okSite)],              'nactene vzhledy');
is_deeply([sort @{$EN->getLoadEntitiesList()}], [qw(Mock)],                        'nactene entity');

is_deeply([map { [sort keys %{$_}] } ($P, $S, $ST, $EN)], [[qw(cli field_errors loader methods pages reject reloading retry_after)], [qw(loader methods services)], [qw(loader methods sites)], [qw(entities loader)]], 'klice objektu loaderu: registr zustal pod puvodnim klicem');
is_deeply(
    [map { $_->{'loader'} } ($P, $S, $ST, $EN)],
    [
        {kind => 'page',    store => 'pages',    root => 'Pages',    label => 'PAGE',    loading => 'Loading page',    autoexec => 'autoexec page:'},
        {kind => 'service', store => 'services', root => 'Services', label => 'SERVICE', loading => 'loading service', autoexec => 'autoexec service :'},
        {kind => 'site',    store => 'sites',    root => 'Sites',    label => 'SITE',    loading => 'loading site',    autoexec => 'autoexec site :'},
        {kind => 'entity',  store => 'entities', root => 'Entities', label => 'ENTITY',  loading => 'loading entity'},
    ],
    'popis typu jednotlivych loaderu'
);

my @SINGLETONS = qw(Libs::Config Libs::Log Libs::Validate Libs::MyDBI Libs::Entities Libs::User Libs::Web);
my $PG = $P->getPageObject('okPage');
isa_ok($PG, 'Pages::okPage::okPage', 'getPageObject');
is_deeply($PG->{'argrefs'}, \@SINGLETONS, 'konstruktor stranky: struktura + singletony ve stejnem poradi');
is_deeply([sort @{$PG->{'services_list'}}], [qw(aaSvc depSvc okSvc)], 'stranka dostava services_list');
is_deeply([sort @{$PG->{'sites_list'}}],    [qw(Default okSite)],     'stranka dostava sites_list');
is_deeply($PG->{'entities_list'}, ['Mock'], 'stranka dostava entities_list');
is_deeply($S->getServiceObject('okSvc')->{'argrefs'}, \@SINGLETONS, 'konstruktor sluzby: singletony ve stejnem poradi');
is_deeply($ST->getSiteObject('okSite')->{'argrefs'},  \@SINGLETONS, 'konstruktor vzhledu: singletony ve stejnem poradi');
is_deeply(\@Entities::Mock::Mock::NEW, ['HASH'], 'entita vznika pres createEntityObject (volba disable_db_pooler)');

# injektaz: metody Service_<X> / Site_<X> v abecednim poradi
is($PG->{'inj'}, 'DSdv', 'stranka: nejdrive Site_*, pak Service_*, kazde abecedne');
is($PG->{'svc'}, $S->getServiceObject('okSvc'), 'stranka dostala instanci sluzby z registru');
is($ST->getSiteObject('okSite')->{'inj'}, 'advD', 'vzhled: nejdrive Service_* abecedne, pak Site_*');
is($S->getServiceObject('depSvc')->{'inj'}, '+selfServices::okSvc::okSvc', 'sluzba: Service_* abecedne (i sama sebe)');
is_deeply([$PG->{'autostarted'}, $S->getServiceObject('okSvc')->{'autostarted'}, $ST->getSiteObject('okSite')->{'autostarted'}], [1, 1, 1], 'autostart() zavolan jednou na strance, sluzbe i vzhledu');

# existence a objekty
is_deeply([map { $P->isExistPage($_) } ('okPage', 'nope', 'a-b', undef, 'synPage', 'ctorPage', 'nonrefPage', 'noSitePage', 'noSvcPage')], [1, 0, 0, 0, 0, 0, 0, 0, 0], 'isExistPage');
is_deeply([map { $S->isExistService($_) } ('okSvc', 'depSvc', 'missSvc', 'ctorSvc', 'synSvc', 'nope', undef)], [1, 1, 0, 0, 0, 0, 0], 'isExistService');
is_deeply([map { $ST->isExistSite($_) } ('Default', 'okSite', 'missSite', 'missSite2', 'ctorSite', 'nope', undef)], [1, 1, 0, 0, 0, 0, 0], 'isExistSite');
is_deeply([map { $EN->isExistEntity($_) } ('Mock', 'badEnt', 'nullEnt', 'nope', undef)], [1, 0, 0, 0, 0], 'isExistEntity');
is_deeply([map { $P->isExistPageMethod(@{$_}) } (['okPage', 'default'], ['okPage', 'ret1'], ['okPage', 'nope'], ['nope', 'default'], ['okPage', undef], [undef, 'default'])], [1, 1, 0, 0, 0, 0], 'isExistPageMethod');
is_deeply([map { $S->isExistServiceMethod(@{$_}) } (['okSvc', 'flush'], ['okSvc', 'nope'], ['nope', 'flush'], ['okSvc', undef], [undef, 'flush'])], [1, 0, 0, 0, 0], 'isExistServiceMethod');
is_deeply([map { $ST->isExistSiteMethod(@{$_}) } (['okSite', 'flush'], ['okSite', 'nope'], ['nope', 'flush'], ['Default', 'getIDP'])], [1, 0, 0, 1], 'isExistSiteMethod');
is_deeply([sort keys %{$S->{'methods'}->{'okSvc'}}], [qw(KOMODO autostart crash echo flush new newRequest)], 'seznam verejnych metod sluzby v $self->{methods}');
ok(!exists($EN->{'methods'}), 'entity seznam metod nemaji');

new_log();
is_deeply([$P->getPageObject('nope'), $S->getServiceObject('nope'), $ST->getSiteObject('nope')], [undef, undef, undef], 'neznama stranka, sluzba a vzhled: get...Object vraci undef');
is_deeply($EN->getEntityObject('nope'), {}, 'neznama entita: getEntityObject vraci {}');
{
    my @log = new_log();
    ok(has_log(\@log, 'E', 'Libs::Pages',    'Unknown page nope !',    1), 'log: Unknown page');
    ok(has_log(\@log, 'E', 'Libs::Services', 'Unknown service nope !', 1), 'log: Unknown service');
    ok(has_log(\@log, 'E', 'Libs::Sites',    'Unknown site nope !',    1), 'log: Unknown site');
    ok(has_log(\@log, 'E', 'Libs::Entities', 'Unknown entity nope !',  1), 'log: Unknown entity');
}

# ---------------------------------------------------------------------------------------------
# 6. Zaznamy v logu pri startu: texty podle typu, balicek potomka, nikdy Libs::Loader
# ---------------------------------------------------------------------------------------------
{
    my @expect = (
        ['D', 'Libs::Pages',    'Loading page: okPage [ OK ]'],
        ['E', 'Libs::Pages',    'Loading page: invalid page name (must be a package name) [ SKIPPED ]'],
        ['E', 'Libs::Pages',    'Loading page: failed to load synPage'],
        ['E', 'Libs::Pages',    'page ctor boom'],
        ['E', 'Libs::Pages',    'Loading page: failed construction of ctorPage [ FAILED ]'],
        ['E', 'Libs::Pages',    'Loading page: failed construction of nonrefPage [ FAILED ]'],
        ['I', 'Libs::Pages',    'Unloading page:ctorPage [ OK ]'],
        ['E', 'Libs::Pages',    'Page noSitePage: registred site object Missing not exist!'],
        ['E', 'Libs::Pages',    'Page noSvcPage: registred service object Missing not exist!'],
        ['I', 'Libs::Pages',    'Unloading page:noSitePage [ OK ]'],
        ['I', 'Libs::Pages',    'autoexec page:okPage method:autostart'],
        ['D', 'Libs::Services', 'Loading service: okSvc [ OK ]'],
        ['E', 'Libs::Services', 'loading service: invalid service name (must be a package name) [ SKIPPED ]'],
        ['E', 'Libs::Services', 'loading service: failed to load synSvc'],
        ['E', 'Libs::Services', 'svc ctor boom'],
        ['E', 'Libs::Services', 'loading service: failed construction of ctorSvc [ FAILED ]'],
        ['I', 'Libs::Services', 'Unloading service: ctorSvc [ OK ]'],
        ['E', 'Libs::Services', 'Service missSvc: registred service object Missing not exist!'],
        ['I', 'Libs::Services', 'Unloading service: missSvc [ OK ]'],
        ['I', 'Libs::Services', 'autoexec service :okSvc method:autostart'],
        ['D', 'Libs::Sites',    'Loading site: okSite [ OK ]'],
        ['D', 'Libs::Sites',    'Loading site: Default [ OK ]'],
        ['E', 'Libs::Sites',    'loading site: invalid site name (must be a package name) [ SKIPPED ]'],
        ['E', 'Libs::Sites',    'site ctor boom'],
        ['E', 'Libs::Sites',    'loading site: failed construction of ctorSite [ FAILED ]'],
        ['I', 'Libs::Sites',    'Unloading site: ctorSite [ OK ]'],
        ['E', 'Libs::Sites',    'Site missSite: registred service object Missing not exist!'],
        ['E', 'Libs::Sites',    'Registred site object Missing not exist!'],
        ['I', 'Libs::Sites',    'Unloading site: missSite2 [ OK ]'],
        ['I', 'Libs::Sites',    'autoexec site :okSite method:autostart'],
        ['D', 'Libs::Entities', 'Loading entity: Mock [ OK ]'],
        ['E', 'Libs::Entities', 'loading entity: invalid entity name'],
        ['E', 'Libs::Entities', 'ent ctor boom'],
        ['E', 'Libs::Entities', 'loading entity: failed construction of badEnt [ FAILED ]'],
        ['E', 'Libs::Entities', 'loading entity: failed construction of nullEnt [ FAILED ]'],
        ['I', 'Libs::Entities', 'Unloading entity: badEnt [ OK ]'],
    );
    my @missing = map { "[$_->[0]] $_->[1] :: $_->[2]" } grep { !has_log(\@BOOT, @{$_}, 1) } @expect;
    is_deeply(\@missing, [], 'start: zaznamy maji puvodni text, uroven i balicek loaderu') or diag(join("\n", @BOOT));

    # mereni casu (log.log_delay) pod puvodnimi klici a z balicku potomka
    my @delay = (
        ['Libs::Pages',    'page_name_okPage :: Loaded page okPage [ delay : '],
        ['Libs::Pages',    'page_namemethod_okPage :: Called page method, page:okPage method: Site_Default [ delay : '],
        ['Libs::Pages',    'page_autostart_okPage :: Autostarting okPage is completed [ delay : '],
        ['Libs::Services', 'service_name_okSvc :: Loaded service okSvc [ delay : '],
        ['Libs::Services', 'service_namemethod_depSvc :: Called service method, service:depSvc method: Service_okSvc [ delay : '],
        ['Libs::Services', 'service_autostart_okSvc :: Autostarting okSvc is completed [ delay : '],
        ['Libs::Sites',    'site_name_okSite :: Loaded site okSite [ delay : '],
        ['Libs::Sites',    'site_namemethod_okSite :: Called site method, site:okSite method: autostart [ delay : '],
        ['Libs::Entities', 'entity_name_Mock :: Loaded entity Mock [ delay : '],
    );
    is_deeply([map { "$_->[0] :: $_->[1]" } grep { !has_log(\@BOOT, 'd', @{$_}) } @delay], [], 'start: mereni casu pod puvodnimi klici');

    is_deeply([grep { /\A\[\w\] Libs::Loader:/ } @BOOT], [], 'zadny zaznam nenese balicek Libs::Loader');
    ok(!has_log(\@BOOT, 'E', 'Libs::Pages', 'Loading page: failed to load noFile'), 'adresar bez <X>/<X>.pm se preskoci bez zaznamu');
    is(scalar(grep { /noFile/ } @BOOT), 0, 'o adresari bez modulu neni v logu nic');
    is_deeply(\@REPORTS, [], 'chyba pri nacitani modulu neposila hlaseni');
}

# Filtry logu podle balicku plati i pro zaznamy, ktere zapisuje spolecna trida.
{
    new_log();
    local $CONF->{'log'}->{'exclude_list'} = ['Libs::Services'];
    $S->getServiceObject('nope');
    $ST->getSiteObject('nope');
    my @log = new_log();
    ok(!has_log(\@log, 'E', 'Libs::Services', 'Unknown service nope !'), 'log.exclude_list = Libs::Services: zaznam loaderu sluzeb se nezapise');
    ok(has_log(\@log, 'E', 'Libs::Sites', 'Unknown site nope !'), 'log.exclude_list = Libs::Services: zaznam loaderu vzhledu ano');

    local $CONF->{'log'}->{'exclude_list'} = [];
    local $CONF->{'log'}->{'filter_list'}  = ['Libs::Sites'];
    $S->getServiceObject('nope');
    $ST->getSiteObject('nope');
    $P->getPageObject('nope');
    $S->callServiceMethod('okSvc', 'echo', 1);
    $ST->callSiteMethod('okSite', 'echo', 1);
    @log = new_log();
    is_deeply([sort map { /\A\[\w\] ([\w:]+):\d+ :: / ? $1 : $_ } @log], ['Libs::Sites', 'Libs::Sites'], 'log.filter_list = Libs::Sites: projdou jen zaznamy loaderu vzhledu (chyba i mereni casu)') or diag(join("\n", @log));

    local $CONF->{'log'}->{'filter_list'} = ['Libs::Loader'];
    $S->getServiceObject('nope');
    $P->getPageObject('nope');
    is_deeply([new_log()], [], 'log.filter_list = Libs::Loader: spolecna trida sama nic nezapisuje');
}

# ---------------------------------------------------------------------------------------------
# 7. Volani metod a chovani po padu: stranka = nova instance, sluzba a vzhled = tataz instance
# ---------------------------------------------------------------------------------------------
is_deeply([$S->callServiceMethod('okSvc', 'echo', 'V')], [1, 'V'], 'callServiceMethod: (1, navrat)');
is_deeply([$ST->callSiteMethod('okSite', 'echo', 'V')],  [1, 'V'], 'callSiteMethod: (1, navrat)');
is_deeply([$S->callServiceMethod('okSvc', 'nope'), $S->callServiceMethod('nope', 'echo'), $S->callServiceMethod(undef, 'echo')], [0, undef, 0, undef, 0, undef], 'callServiceMethod: neznama sluzba nebo metoda (0, undef)');
is_deeply([$ST->callSiteMethod('okSite', 'nope'), $ST->callSiteMethod('nope', 'echo')], [0, undef, 0, undef], 'callSiteMethod: neznamy vzhled nebo metoda (0, undef)');
is_deeply([$S->autostart('okSvc'), $S->autostart('depSvc'), $S->autostart('nope'), $ST->autostart('okSite'), $ST->autostart('Default'), $P->autostart('nope')], [1, 0, 0, 1, 0, 0], 'autostart($modul): 1 jen kdyz modul metodu ma');

{
    new_log();
    @REPORTS = ();
    my $svc  = $S->getServiceObject('okSvc');
    my $site = $ST->getSiteObject('okSite');
    is_deeply([$S->callServiceMethod('okSvc', 'crash')], [2, undef], 'pad metody sluzby: (2, undef)');
    is_deeply([$ST->callSiteMethod('okSite', 'crash')],  [2, undef], 'pad metody vzhledu: (2, undef)');
    is($S->getServiceObject('okSvc'), $svc,  'sluzba zustava po padu tataz instance');
    is($ST->getSiteObject('okSite'),  $site, 'vzhled zustava po padu tataz instance');
    my @log = new_log();
    ok(has_log(\@log, 'E', 'Libs::Services', 'service boom', 1), 'log: text vyjimky sluzby');
    ok(has_log(\@log, 'E', 'Libs::Services', 'SERVICE : okSvc METHOD: crash [ CRASHED ]', 1), 'log: SERVICE ... [ CRASHED ]');
    ok(has_log(\@log, 'E', 'Libs::Sites', 'SITE : okSite METHOD: crash [ CRASHED ]', 1), 'log: SITE ... [ CRASHED ]');
    ok(has_log(\@log, 'd', 'Libs::Services', 'service_namemethod_okSvc :: Called service method, service:okSvc method: crash [ delay : '), 'mereni casu se ukonci i po padu');
    is_deeply(\@REPORTS, [['Libs::Services', 'SERVICE', 'okSvc', 'crash', 'service boom'], ['Libs::Sites', 'SITE', 'okSite', 'crash', 'site boom']], 'hlaseni chyby: typ, modul, metoda, text; odesilatel je balicek potomka');
}

PWE::TestEnv::request($E, page => 'okPage');
is_deeply([$P->callPageMethod('okPage', 'ret1'), $P->callPageMethod('okPage', 'ret5'), $P->callPageMethod('okPage', 'retref'), $P->callPageMethod('okPage', 'nope'), $P->callPageMethod('nope', 'ret1'), $P->callPageMethod(undef, 'ret1')], [200, 5, [1], 404, 404, 404], 'callPageMethod: 1 -> 200, jine hodnoty beze zmeny, nezname 404');
{
    new_log();
    @REPORTS = ();
    my $before = $P->getPageObject('okPage');
    my $svc    = $S->getServiceObject('okSvc');
    is($P->callPageFunc('okPage', 'dies'), 500, 'pad akce stranky: 500');
    my $after = $P->getPageObject('okPage');
    isa_ok($after, 'Pages::okPage::okPage', 'stranka je po padu znovu nactena');
    isnt($after, $before, 'stranka je po padu NOVA instance');
    { no warnings 'once'; is($Pages::okPage::okPage::NEW, 2, 'konstruktor stranky zavolan podruhe'); }
    is($after->{'inj'}, 'DSdv', 'nova instance dostala zavislosti ve stejnem poradi');
    is($after->{'svc'}, $svc, 'nova instance stranky dostala tutez instanci sluzby');
    is($after->{'autostarted'}, 1, 'autostart() nove instance zavolan');
    is_deeply([sort @{$W->getResourceBundleList('okPage', 'CZE') || []}], ['Pages/okPage/rb.tmpl', 'Sites/Default/rb.tmpl'], 'resource bundly stranky jsou po znovunacteni zaregistrovane');
    my @log = new_log();
    ok(has_log(\@log, 'E', 'Libs::Pages', 'page boom', 1), 'log: text vyjimky stranky');
    ok(has_log(\@log, 'E', 'Libs::Pages', 'PAGE : okPage METHOD: dies [ CRASHED ]', 1), 'log: PAGE ... [ CRASHED ]');
    ok(has_log(\@log, 'I', 'Libs::Pages', 'Unloading page:okPage [ OK ]', 1), 'log: odregistrovani stranky');
    ok(has_log(\@log, 'D', 'Libs::Pages', 'Loading page: okPage [ OK ]', 1), 'log: znovunacteni stranky');
    is_deeply(\@REPORTS, [['Libs::Pages', 'PAGE', 'okPage', 'dies', 'page boom']], 'hlaseni chyby stranky');
    is_deeply([grep { /\A\[\w\] Libs::Loader:/ } @log], [], 'ani po padu zadny zaznam z balicku Libs::Loader');
}
PWE::TestEnv::finish($E);

# nacitani jednotlivych modulu primo
is_deeply([$P->loadPage('a-b'), $P->loadPage(undef), $P->loadPage(''), $P->loadPage(['x']), $P->loadPage('neexistuje'), $P->loadPage('synPage'), $P->loadPage('ctorPage'), $P->loadPage('nonrefPage'), $P->loadPage("okPage\n")], [0, 0, 0, 0, 0, 0, 0, 0, 0], 'loadPage: neplatny nazev, chybejici soubor, chyba kompilace i konstruktoru = 0');
is_deeply([$S->loadService('a-b'), $S->loadService(undef), $S->loadService('neexistuje'), $S->loadService('ctorSvc')], [0, 0, 0, 0], 'loadService: 0');
is_deeply([$ST->loadSite('a-b'), $ST->loadSite(undef), $ST->loadSite('neexistuje'), $ST->loadSite('ctorSite')], [0, 0, 0, 0], 'loadSite: 0');
is_deeply([$EN->loadEntity('a-b'), $EN->loadEntity(undef), $EN->loadEntity('neexistuje'), $EN->loadEntity('badEnt'), $EN->loadEntity('nullEnt')], [0, 0, 0, 0, 0], 'loadEntity: 0');
is_deeply([map { $EN->validName($_) } ('Mock', 'a-b', undef, '', '9x', '_x', "x\n", ['x'])], [1, 0, 0, 0, 0, 1, 0, 0], 'Libs::Entities::validName');
{
    my $dep = $S->getServiceObject('depSvc');
    is($S->loadService('depSvc'), 1, 'loadService nactene sluzby: 1');
    isnt($S->getServiceObject('depSvc'), $dep, 'loadService vytvari novou instanci (kod se znovu nekompiluje)');
    is($S->getServiceObject('depSvc')->{'inj'}, '', 'nova instance jeste nema zavislosti');
    is($S->registerService('depSvc'), 1, 'registerService: 1, kdyz sluzba zustava nactena');
    is($S->getServiceObject('depSvc')->{'inj'}, '+selfServices::okSvc::okSvc', 'registerService predal zavislosti');
    is($S->registerService('nope'), 0, 'registerService nezname sluzby: 0');
    $S->unloadService('aaSvc');
    is_deeply([$S->isExistService('aaSvc'), exists($S->{'methods'}->{'aaSvc'}) ? 1 : 0], [0, 0], 'unloadService smaze objekt i seznam metod');
    is($S->loadService('aaSvc'), 1, 'odregistrovanou sluzbu lze nacist znovu');
    $EN->unloadEntity('nope');
    is_deeply([sort keys %{$EN->{'entities'}}], ['Mock'], 'unloadEntity nezname entity registr nezmeni');
}

# ---------------------------------------------------------------------------------------------
# 8. Na ceste requestu se moduly nenacitaji, adresare neprochazeji a tridy nezkoumaji
# ---------------------------------------------------------------------------------------------
{
    my %count;
    no warnings 'redefine';
    no strict 'refs';
    my @watch = ('Libs::Loader::findModules', 'Libs::Loader::requireModule', 'Libs::Loader::loadModule', 'Libs::Entities::loadModule', 'Libs::Pages::registerResourceBundle', 'Class::Inspector::methods');
    my %orig = map { $_ => \&{$_} } @watch;
    foreach my $name (@watch) {
        my $code = $orig{$name};
        *{$name} = sub { $count{$name}++; goto &{$code}; };
    }

    my $pg = $P->getPageObject('okPage');
    local $pg->{'exist'}->{'ex'}      = [{entity => 'Entities::Mock', parameters => ['login'], exist => 1}];
    local $pg->{'validate'}->{'ents'} = [{entity => 'Entities::Mock', parameters => ['login']}];
    local $pg->{'unique'}->{'uniq'}   = [{entity => 'Entities::Mock', parameters => ['login'], primary => 'uid'}];
    my @results;
    foreach my $func (qw(default ex ents uniq nope)) {
        PWE::TestEnv::request($E, page => 'okPage', func => $func, params => {login => 'nob', uid => 4});
        my ($out, $ret) = PWE::TestEnv::capture(sub { $P->callPageFunc('okPage', $func) });
        push(@results, ($out =~ /FUNC (\w+)/ ? $1 : $ret));
        PWE::TestEnv::finish($E);
    }
    PWE::TestEnv::request($E, page => 'nope');
    push(@results, $P->callPageFunc('nope', 'default'));
    PWE::TestEnv::finish($E);

    is_deeply(\@results, ['default', 'ex', 'ents', 'uniq', 404, 404], 'requesty probehly (akce, validace, neznama akce a stranka)');
    is_deeply(\%count, {}, 'behem requestu: zadne hledani ani nacitani modulu, zadny Class::Inspector') or diag(explain(\%count));
    is_deeply([$S->getServiceObject('okSvc')->{'requests'} >= 6 ? 1 : 0, $ST->getSiteObject('okSite')->{'requests'} >= 6 ? 1 : 0], [1, 1], 'newRequest sluzeb a vzhledu se volal v kazdem requestu');
    is($S->getServiceObject('okSvc')->{'requests'}, $S->getServiceObject('okSvc')->{'flushed'}, 'flush sluzby stejne casto jako newRequest');

    # pad stranky: jedno nacteni teze stranky, zadne hledani v adresarich modulu
    %count = ();
    PWE::TestEnv::request($E, page => 'okPage', func => 'dies');
    $P->callPageFunc('okPage', 'dies');
    PWE::TestEnv::finish($E);
    is_deeply(\%count, {'Libs::Loader::loadModule' => 1, 'Libs::Loader::requireModule' => 1, 'Class::Inspector::methods' => 1, 'Libs::Pages::registerResourceBundle' => 1}, 'pad stranky: jedno nacteni stranky, zadne findModules') or diag(explain(\%count));

    *{$_} = $orig{$_} foreach (@watch);
}

# ---------------------------------------------------------------------------------------------
# 9. Spolecna kostra kontrol 'exist' / 'validate' / 'unique'
# ---------------------------------------------------------------------------------------------
my %FUNC = (exist => 'ex', validate => 'ents', unique => 'uniq');

# Spusti validaci vstupu akce s atributem $attr nastavenym na $spec (pole hashu) a parametry requestu.
# Vraci { error => undef | [klice], calls => volani metod entity, new => vytvorene instance, log => [W] a [E] }.
sub check {
    my ($attr, $spec, $params) = @_;
    my $func = $FUNC{$attr};
    my $pg   = $P->getPageObject('okPage');
    local $pg->{$attr}->{$func} = $spec;
    @Entities::Mock::Mock::CALLS = ();
    @Entities::Mock::Mock::NEW   = ();
    PWE::TestEnv::request($E, page => 'okPage', func => $func, params => $params);
    new_log();
    my $error = $P->checkInputData('okPage', $func);
    my @log   = grep { /\A\[[EW]\] / } new_log();
    PWE::TestEnv::finish($E);
    s/:\d+ :: / :: / foreach (@log);
    return {error => $error, calls => [@Entities::Mock::Mock::CALLS], new => [@Entities::Mock::Mock::NEW], log => \@log};
}

my $ENT = 'Entities::Mock';

# Stejne zadani a stejny request pro vsechny tri kontroly; lisi se jen klic chyby. Kazde zadani dostane
# navic entitu a u 'exist' klic exist (vychozi 0), u 'unique' klic primary => 'uid'.
my @CASES = (
    {
        name     => 'request bez parametru: nic se nekontroluje',
        spec     => {parameters => ['login']},
        params   => {},
        exist    => undef,
        validate => undef,
        unique   => undef,
    },
    {
        name     => 'platna hodnota, ktera v tabulce je',
        spec     => {parameters => ['login']},
        params   => {login => 'known'},
        exist    => undef,
        validate => undef,
        unique   => undef,
    },
    {
        name     => 'platna hodnota, ktera v tabulce neni',
        spec     => {parameters => ['login']},
        params   => {login => 'nob'},
        exist    => ['error_not_exist__login'],
        validate => undef,
        unique   => undef,
    },
    {
        name     => 'neplatna hodnota',
        spec     => {parameters => ['login']},
        params   => {login => 'toolongvalue'},
        exist    => ['Internal_error-int_validate:mock:login'],
        validate => ['error_validate__login'],
        unique   => ['error_validate__login'],
    },
    {
        name     => 'duplicitni hodnota',
        spec     => {parameters => ['login']},
        params   => {login => 'dup'},
        exist    => ['error_not_exist__login'],
        validate => undef,
        unique   => ['error_validate_unique__login'],
    },
    {
        name     => 'vice hodnot: prazdne se preskakuji jednotlive, kazda neprazdna se kontroluje',
        spec     => {parameters => ['login']},
        params   => {login => ['', 'known', 'toolongvalue', '', 'dup']},
        exist    => ['Internal_error-int_validate:mock:login', 'error_not_exist__login'],
        validate => ['error_validate__login'],
        unique   => ['error_validate__login', 'error_validate_unique__login'],
    },
    {
        name     => 'jen prazdne hodnoty: parametr se bere jako nevyplneny',
        spec     => {parameters => ['login']},
        params   => {login => ['', '']},
        exist    => undef,
        validate => undef,
        unique   => undef,
        nocalls  => 1,
    },
    {
        name     => 'hodnota 0 neni prazdna',
        spec     => {parameters => ['login#code']},
        params   => {login => '0'},
        exist    => ['error_not_exist__login'],
        validate => undef,
        unique   => undef,
    },
    {
        name     => 'prefix a zapis parametr#sloupec (hodnoty bez prefixu se nectou)',
        spec     => {prefix => 'p_', parameters => ['mylogin#login']},
        params   => {p_mylogin => 'toolongvalue', mylogin => 'known', login => 'known', p_login => 'known'},
        exist    => ['Internal_error-int_validate:mock:login'],
        validate => ['error_validate__mylogin'],
        unique   => ['error_validate__mylogin'],
        logparam => 'p_mylogin',
    },
    {
        name     => 'dva parametry v poradi ze zadani',
        spec     => {parameters => ['code', 'login']},
        params   => {login => 'toolongvalue', code => 'dup'},
        exist    => ['error_not_exist__code', 'Internal_error-int_validate:mock:login'],
        validate => ['error_validate__login'],
        unique   => ['error_validate_unique__code', 'error_validate__login'],
    },
    {
        name     => 'vnoreny hash se nekontroluje, kdyz jeho parametr neni vyplneny',
        spec     => {parameters => ['code'], difadd => {prefix => 'd_', parameters => ['login']}},
        params   => {code => 'known', d_login => 'toolongvalue'},
        exist    => undef,
        validate => undef,
        unique   => undef,
    },
    {
        name     => 'vnoreny hash s vyplnenym parametrem se kontroluje se svym prefixem',
        spec     => {parameters => ['code'], difadd => {prefix => 'd_', parameters => ['login']}},
        params   => {code => 'known', difadd => 1, d_login => 'toolongvalue'},
        exist    => ['Internal_error-int_validate:mock:login'],
        validate => ['error_validate__login'],
        unique   => ['error_validate__login'],
        logparam => 'd_login',
    },
    {
        name     => 'parametr vnoreneho hashe se hleda s prefixem rodice',
        spec     => {prefix => 'p_', parameters => [], difadd => {prefix => 'd_', parameters => ['login']}},
        params   => {difadd => 1, d_login => 'toolongvalue'},
        exist    => undef,
        validate => undef,
        unique   => undef,
        nocalls  => 1,
    },
    {
        name     => 'vnorene hashe v abecednim poradi klicu, vnoreni do hloubky',
        spec     => {parameters => [], zz => {parameters => ['login']}, aa => {parameters => ['code'], mm => {prefix => 'm_', parameters => ['login']}}},
        params   => {zz => 1, aa => 1, mm => 1, login => 'toolongvalue', code => 'dup', m_login => 'toolongvalue'},
        exist    => ['error_not_exist__code', 'Internal_error-int_validate:mock:login', 'Internal_error-int_validate:mock:login'],
        validate => ['error_validate__login', 'error_validate__login'],
        unique   => ['error_validate_unique__code', 'error_validate__login', 'error_validate__login'],
    },
    {
        name     => 'zadani bez entity',
        spec     => {parameters => ['login'], entity => undef},
        params   => {login => 'nob'},
        exist    => ['Internal_Error_atribute_entity_not_defined'],
        validate => ['Internal_Error_atribute_entity_not_defined'],
        unique   => ['Internal_Error_atribute_entity_not_defined'],
        nocalls  => 1,
    },
    {
        name     => 'neznama entita',
        spec     => {parameters => ['login'], entity => 'Entities::Nope'},
        params   => {login => 'nob'},
        exist    => ['Internal_error-entity_not_exist:Nope'],
        validate => ['Internal_error-entity_not_exist:Nope'],
        unique   => ['Internal_error-entity_not_exist:Nope'],
        nocalls  => 1,
    },
    {
        name     => 'sloupec, ktery entita nema',
        spec     => {parameters => ['nocol']},
        params   => {nocol => 'x'},
        exist    => ['Internal_error-entity`s_name_not_exist:Mock:nocol'],
        validate => ['Internal_error-entity`s_name_not_exist:Mock:nocol'],
        unique   => ['Internal_error-entity`s_name_not_exist:Mock:nocol'],
    },
    {
        name     => 'vyjimka v metode sloupce entity proces neshodi',
        spec     => {parameters => ['login#crash', 'code']},
        params   => {login => 'x', code => 'known'},
        exist    => ['Internal_error-entity_crashed:Mock:crash'],
        validate => ['Internal_error-entity_crashed:Mock:crash'],
        unique   => ['Internal_error-entity_crashed:Mock:crash'],
    },
);

foreach my $case (@CASES) {
    foreach my $attr (qw(exist validate unique)) {
        my %spec = (entity => $ENT, (($attr eq 'exist') ? (exist => 0) : ()), (($attr eq 'unique') ? (primary => 'uid') : ()), %{$case->{'spec'}});
        foreach my $key (grep { ref($spec{$_}) eq 'HASH' } keys %spec) {    # vnorene hashe dostanou totez (i o uroven niz)
            my %inner = (entity => $ENT, (($attr eq 'exist') ? (exist => 0) : ()), (($attr eq 'unique') ? (primary => 'uid') : ()), %{$spec{$key}});
            foreach my $k2 (grep { ref($inner{$_}) eq 'HASH' } keys %inner) {
                $inner{$k2} = {entity => $ENT, (($attr eq 'exist') ? (exist => 0) : ()), (($attr eq 'unique') ? (primary => 'uid') : ()), %{$inner{$k2}}};
            }
            $spec{$key} = \%inner;
        }
        my $r = check($attr, [\%spec], $case->{'params'});
        is_deeply($r->{'error'}, $case->{$attr}, "$attr: $case->{'name'}") or diag(explain($r));
        is_deeply($r->{'calls'}, [], "$attr: $case->{'name'} - entita se nevola") if ($case->{'nocalls'});

        # kazda chyba hodnoty ma zaznam [W] z Libs::Pages se jmenem parametru vcetne prefixu
        if ($case->{'logparam'}) {
            my $key = $case->{$attr}->[0];
            is_deeply([grep { /Invalid input parameter/ } @{$r->{'log'}}], ["[W] Libs::Pages :: Invalid input parameter: page:okPage, func:$FUNC{$attr}, parameter:$case->{'logparam'}, value:'toolongvalue' validate_result:'$key'"], "$attr: $case->{'name'} - zaznam v logu");
        }
    }
}

# --- rozdily mezi kontrolami: se kterou instanci entity pracuji a co na ni volaji --------------------
{
    my $r = check('exist', [{entity => $ENT, parameters => ['login'], exist => 0}], {login => 'nob'});
    is_deeply($r->{'calls'}, ['clear', 'uniq=0', 'login(nob)', 'select(1 FROM mock WHERE login = ?|nob)', 'clear', 'uniq=1'], 'exist: sdilena instance, metoda sloupce, dotaz na existenci, vycisteni');
    is_deeply($r->{'new'}, [], 'exist: nova instance entity nevznika');
    is_deeply($r->{'log'}, ["[W] Libs::Pages :: Invalid input parameter: page:okPage, func:ex, parameter:login, value:'nob' validate_result:'error_not_exist__login'"], 'exist: zaznam o neplatne hodnote');

    $r = check('exist', [{entity => $ENT, parameters => ['login', 'code'], exist => 1}], {login => 'known', code => 'nob'});
    is_deeply($r->{'error'}, ['error_exist__login'], 'exist => 1: chyba, kdyz hodnota v tabulce je');
    $r = check('exist', [{entity => $ENT, prefix => 'p_', parameters => ['x#login'], exist => 1}], {p_x => 'known'});
    is_deeply($r->{'error'}, ['error_exist__p_x'], 'exist: klic chyby nese prefix i nazev parametru (ne sloupce)');
    $r = check('exist', [{entity => $ENT, parameters => ['kod#code'], exist => 1}], {kod => 'known'});
    is_deeply($r->{'calls'}->[3], 'select(1 FROM mock WHERE code = ?|KNOWN)', 'exist: do dotazu jde hodnota upravena metodou sloupce');
    $r = check('exist', [{entity => $ENT, parameters => ['login#crash', 'code'], exist => 0}], {login => 'x', code => 'nob'});
    is_deeply($r->{'error'}, ['Internal_error-entity_crashed:Mock:crash', 'error_not_exist__code'], 'exist: po vyjimce metody sloupce pokracuje dalsim parametrem');
    is_deeply([@{$r->{'calls'}}[0 .. 4]], ['clear', 'uniq=0', 'crash(x)', 'clear', 'uniq=1'], 'exist: sdilena instance se vycisti i po vyjimce');
    ok((grep { $_ eq '[E] Libs::Pages :: ENTITY : Mock method:crash exist check [ CRASHED ] page:okPage, func:ex, parameter:login' } @{$r->{'log'}}), 'exist: zaznam o padu') or diag(explain($r->{'log'}));

    $r = check('validate', [{entity => $ENT, parameters => ['login']}], {login => 'toolongvalue'});
    is_deeply($r->{'calls'}, ['clear', 'uniq=0', 'login(toolongvalue)', 'clear'], 'validate: sdilena instance, jen metoda sloupce - zadny dotaz, zadna kontrola unikatnosti');
    is_deeply($r->{'new'}, [], 'validate: nova instance entity nevznika');
    $r = check('validate', [{entity => $ENT, prefix => 'p_', parameters => ['x#login']}], {p_x => 'toolongvalue'});
    is_deeply($r->{'error'}, ['error_validate__x'], 'validate: klic chyby nese nazev parametru bez prefixu');
    $r = check('validate', [{entity => $ENT, parameters => ['login']}, {entity => $ENT, parameters => ['code'], x => {parameters => ['login']}}], {login => 'toolongvalue', code => 'ok', x => 1});
    is_deeply($r->{'error'}, ['error_validate__login', 'Internal_Error_atribute_entity_not_defined'], 'validate: vice zaznamu atributu se scita, vnoreny hash bez entity je chyba zadani');

    $r = check('unique', [{entity => $ENT, parameters => ['login'], primary => 'uid'}], {login => 'dup'});
    is_deeply($r->{'calls'}, ['login(dup)', 'CheckUniqueValue(login,dup,id=new)', 'clear'], 'unique bez primarniho klice v requestu: novy radek s kontrolou unikatnosti');
    is_deeply($r->{'new'}, ['new'], 'unique: pro kazdou hodnotu vznika vlastni instance entity');
    is_deeply($r->{'log'}, ["[W] Libs::Pages :: Invalid input parameter: page:okPage, func:uniq, parameter:login, value:'dup' validate_result:'error_validate_unique__login'"], 'unique: zaznam o duplicite');

    $r = check('unique', [{entity => $ENT, parameters => ['login'], primary => 'uid'}], {login => 'dup', uid => 5});
    is_deeply([$r->{'new'}, $r->{'calls'}->[1]], [['id=5'], 'CheckUniqueValue(login,dup,id=5)'], 'unique: primarni klic z requestu = radek, ktery se z kontroly vynecha');
    $r = check('unique', [{entity => $ENT, prefix => 'p_', parameters => ['login'], primary => 'uid'}], {p_login => 'nob', login => 'dup', p_uid => 3, uid => 4});
    is_deeply([$r->{'error'}, $r->{'new'}], [undef, ['id=3']], 'unique: primarni klic i parametr se ctou s prefixem');
    $r = check('unique', [{entity => $ENT, parameters => ['login', 'code'], primary => 'uid'}], {login => 'dup', code => 'c', uid => ['', 7, 'abc', '000']});
    is_deeply($r->{'new'}, ['new', 'new', 'id=7', 'id=7', 'id=abc', 'id=abc', 'new', 'new'], 'unique: vsechny parametry pro kazdou hodnotu primarniho klice (prazdny a 0 = novy radek)');
    is_deeply($r->{'error'}, [('error_validate_unique__login') x 4], 'unique: chyba za kazdou hodnotu primarniho klice');
    $r = check('unique', [{entity => $ENT, parameters => ['login']}], {login => 'nob'});
    is_deeply([$r->{'error'}, $r->{'calls'}], [['Internal_Error_atribute_primary_not_defined'], []], 'unique bez klice primary: chyba zadani, entita se nevola');
    $r = check('unique', [{entity => $ENT, parameters => ['login'], primary => 'uid'}], {login => 'nob', uid => '-1'});
    is_deeply($r->{'error'}, ['Internal_error-unknown-primaryID'], 'unique: zaporny primarni klic se odmitne');

    # primarni klic prichazi z requestu a sklada se do nazvu validatoru: zadne formatovani ani rozdeleni
    foreach my $uid ('%s%n%d', 'a::b', '%%', '5 OR 1=1') {
        $r = check('unique', [{entity => $ENT, parameters => ['login'], primary => 'uid'}], {login => 'nob', uid => $uid});
        is_deeply([$r->{'error'}, $r->{'new'}, $r->{'calls'}->[1]], [undef, ["id=$uid"], "CheckUniqueValue(login,nob,id=$uid)"], "unique: primarni klic '$uid' se preda beze zmeny");
    }
}

# --- atribut neni pro akci deklarovany: kontrola nic nedela a predane chyby vraci beze zmeny -----------
{
    PWE::TestEnv::request($E, page => 'okPage', func => 'default', params => {login => 'toolongvalue'});
    my %spec = (entity => $ENT, parameters => ['login'], exist => 0, primary => 'uid');
    is_deeply([$P->checkExist('okPage', 'default', \%spec, undef), $P->checkParameters('okPage', 'default', \%spec, undef), $P->checkUnique('okPage', 'default', \%spec, undef)], [undef, undef, undef], 'akce bez atributu: kontroly vraci undef');
    is_deeply([$P->checkExist('nope', 'ex', \%spec, ['puvodni']), $P->checkParameters('nope', 'ents', \%spec, ['puvodni']), $P->checkUnique('nope', 'uniq', \%spec, ['puvodni'])], [['puvodni'], ['puvodni'], ['puvodni']], 'neznama stranka: predane chyby beze zmeny');
    is_deeply(
        [$P->checkExist('okPage', 'ex', \%spec, ['puvodni']), $P->checkParameters('okPage', 'ents', \%spec, ['puvodni']), $P->checkUnique('okPage', 'uniq', \%spec, ['puvodni'])],
        [['puvodni', 'Internal_error-int_validate:mock:login'], ['puvodni', 'error_validate__login'], ['puvodni', 'error_validate__login']],
        'predane pole chyb se rozsiruje'
    );
    PWE::TestEnv::finish($E);
}

# --- 'defined' sdili pruchod vnorenymi hashi (checkNested): abecedni poradi klicu ----------------------
{
    my $pg = $P->getPageObject('okPage');
    local $pg->{'defined'}->{'defd'} = {parameters => ['top'], zz => {parameters => ['z1']}, aa => {prefix => 'a_', parameters => ['a1'], deep => {parameters => ['d1']}}, skip => {parameters => ['s1']}};
    PWE::TestEnv::request($E, page => 'okPage', func => 'defd', params => {zz => 1, aa => 1, a_deep => 1});
    is_deeply($P->checkInputData('okPage', 'defd'), ['error_exist__top', 'error_exist__a_a1', 'error_exist__d1', 'error_exist__z1'], 'defined: rodic, pak vnorene hashe abecedne a do hloubky; nevyplneny klic se preskoci');
    PWE::TestEnv::finish($E);
}

# --- cely request: chyba validace vola chybovou metodu stranky s polem klicu ---------------------------
{
    my $pg = $P->getPageObject('okPage');
    local $pg->{'unique'}->{'uniq'} = [{entity => $ENT, parameters => ['login'], primary => 'uid'}];
    PWE::TestEnv::request($E, page => 'okPage', func => 'uniq', params => {login => 'dup'});
    my ($out, $ret) = PWE::TestEnv::capture(sub { $P->callPageFunc('okPage', 'uniq') });
    like($out, qr/ERROR\z/, 'callPageFunc: pri chybe validace bezi chybova metoda stranky');
    is_deeply($pg->{'last_error'}, ['error_validate_unique__login'], 'chybova metoda dostala klice chyb');
    PWE::TestEnv::finish($E);
}

done_testing();
