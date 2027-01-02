#!/usr/bin/env perl
# Prihlaseni pres jinou sluzbu: entita Identity, sluzba Services::Identity a stranka Pages::identity.
#   A. soubory: sablony s tokenem a filtry, texty rb pro oba jazyky, konvence modulu
#   B. sluzba v procesu testu nad webem z dokumentace (docs/23, mujweb-identita): zadost ke sluzbe, navrat,
#      zalozeni a propojeni uctu, overeni e-mailu kodem, prevzeti nepotvrzeneho uctu, odpojeni, chyby
#   C. stranka pres Libs::Pages::callPageFunc: presmerovani, stavove kody, zpravy, jazyk; tlacitka na strance account
# Cizi sluzby nahrazuje maketa sluzby Http. Bez databaze bezi test nad maketou entit (PWE::FakeEntity);
# se skutecnou: PWE_TEST_ACCOUNTS_DB=<profil>:<host> (prazdna databaze pwe) jako t/51-accounts.t.
# Cas ridi promenna $main::NOW pres CORE::GLOBAL::time (musi byt nastaveno pred nactenim enginu).
use strict;
use warnings;

our $NOW;

BEGIN {
    no warnings 'once';
    *CORE::GLOBAL::time = sub () { return (defined($main::NOW) ? $main::NOW : CORE::time()); };
}

use Test::More;
use FindBin;
use File::Temp qw(tempdir);
use Data::Dumper ();
use Digest::SHA qw(sha256 hmac_sha256_hex);
use MIME::Base64 qw(encode_base64);
use MIME::QuotedPrint qw(decode_qp);
use JSON ();
use Storable ();
use lib "$FindBin::Bin/lib";
use PWE::TestEnv;
use PWE::DocsWeb;
use PWE::FakeEntity;
use PWE::TestWeb;

plan skip_all => 'chybi Template / CGI::Fast (spust v kontejneru: t/run.sh)' unless (eval { require Template; require CGI::Fast; require PWE::TestCgi; 1 });
PWE::TestCgi->import(qw(parse_response));

my ($MODE, $DBHOST) = ('maketa', undef);
if (defined($ENV{'PWE_TEST_ACCOUNTS_DB'}) and length($ENV{'PWE_TEST_ACCOUNTS_DB'})) {
    die "PWE_TEST_ACCOUNTS_DB ma byt <mariadb|mysql|postgres>:<host>\n" unless ($ENV{'PWE_TEST_ACCOUNTS_DB'} =~ /\A(mariadb|mysql|postgres):([A-Za-z0-9_.\-]+)\z/);
    ($MODE, $DBHOST) = ($1, $2);
}
my $FAKE = (($MODE eq 'maketa') ? 1 : 0);
my $ROOT = PWE::TestEnv::root();
my $TMP  = tempdir('pwe-t55-XXXXXX', TMPDIR => 1, CLEANUP => 1);
my $WEB  = "$TMP/t55.web";
my $PW   = 'Tajne-heslo-55';
my @ALL  = qw(google seznam facebook microsoft mojeid linkedin);

sub put   { return PWE::TestWeb::put(@_); }
sub slurp { return PWE::TestWeb::slurp(@_); }

# =====================================================================================================
# A. soubory stranky, sluzby a entity
# =====================================================================================================
my $PDIR = "$ROOT/Pages/identity";
{
    my $keys = sub { return {map { $_ => 1 } (slurp($_[0]) =~ /\[%\s*SET\s+rb\.([A-Za-z0-9_.]+)\s*=/g)}; };
    my ($cz, $en) = ($keys->("$PDIR/rb.tmpl"), $keys->("$PDIR/rb_EN.tmpl"));
    is_deeply([sort keys %{$en}], [sort keys %{$cz}], 'rb.tmpl a rb_EN.tmpl maji stejne klice');
    like(slurp("$PDIR/$_"), qr/\n\n\z/, "$_ konci prazdnym radkem") foreach (qw(rb.tmpl rb_EN.tmpl));

    my (%used, $forms);
    foreach my $file (sort glob("$PDIR/*.html")) {
        (my $name = $file) =~ s{.*/}{};
        my $text = slurp($file);
        unlike($text, qr/<script|<style|\bstyle\s*=|[\s"']on[a-z]+\s*=\s*["']|javascript:/i, "$name: bez vlozeneho skriptu, stylu a obsluhy udalosti");
        my @raw = grep { !/\A\s*(?:#|PROCESS\b|INCLUDE\b|IF\b|ELSE\b|END\b|FOREACH\b)/ and !/\|\s*html\s*\z/ } ($text =~ /\[%(.*?)%\]/gs);
        is_deeply(\@raw, [], "$name: kazda vypsana hodnota jde pres filtr html");
        $used{$_} = 1 foreach ($text =~ /\brb(?:\.|\(')(identity\.[a-z0-9_]+)/g);
        while ($text =~ /(<form\b.*?<\/form>)/gs) {
            my $form = $1;
            $forms++;
            like($form, qr/\[% INCLUDE templates\/csrf\.html %\]/, "$name: formular vklada token proti CSRF");
            like($form, qr/method="POST".*name="page" value="identity"/s, "$name: formular posila POST na stranku identity");
        }
    }
    is($forms, 4, 'ctyri formulare: tlacitka, seznam propojeni, e-mail a kod');

    my $code = slurp("$PDIR/identity.pm");
    $used{$_} = 1 foreach ($code =~ /'(identity\.[a-z0-9_]+)'/g);
    $used{'identity.mail_subject'} = 1;
    $used{"msg.$_"} = 1 foreach (map { "ok_$_" } qw(login linked unlinked code));
    $used{"msg.error_$_"} = 1 foreach (qw(state cancelled provider taken conflict protected registration inactive unverified login last email code locked), map { "exist__$_" } qw(provider email code));
    is_deeply([sort keys %{$cz}], [sort keys %used], 'rb.tmpl ma prave ty texty, ktere stranka pouziva');

    foreach my $file ("$ROOT/Entities/Identity/Identity.pm", "$ROOT/Services/Identity/Identity.pm", "$PDIR/identity.pm") {
        (my $name = $file) =~ s{\A\Q$ROOT\E/}{};
        my $text = slurp($file);
        unlike($text, qr/[^\x00-\x7f]/, "$name: jen ASCII");
        like($text, qr/^sub KOMODO \{\n    return;/m, "$name: mrtvy blok KOMODO");
        unlike($text, qr/^\s*use Libs::/m, "$name: zadne use Libs::");
        my @nopod = grep { $text !~ /^=head2 B<\[(?:Public|Private)\] \Q$_\E\(.*?\n=cut\n\n(?:#[^\n]*\n)?sub \Q$_\E \{/ms } ($text =~ /^sub ([A-Za-z_0-9]+) \{/mg);
        is_deeply(\@nopod, [], "$name: kazda metoda ma POD");
    }
}

# =====================================================================================================
# web z dokumentace
# =====================================================================================================
{
    ok(eval { PWE::DocsWeb::build(web => 'mujweb-identita', dir => $WEB, db => ($FAKE ? 'mariadb' : $MODE), steps => [PWE::DocsWeb::scan(PWE::DocsWeb::doc_files())]) }, "[$MODE] web z dokumentace je sestaveny")
      or BAIL_OUT("web z dokumentace: $@");

    my $conf = do "$WEB/conf/web.conf";
    BAIL_OUT("conf/web.conf nejde nacist: " . ($@ || $!)) unless (ref($conf) eq 'HASH');

    # sluzby, ktere engine zna, maji v kostre klice i server ve form-action
    my $source = slurp("$ROOT/Services/Identity/Identity.pm");
    my ($order) = ($source =~ /^my \@ORDER = qw\(([^)]+)\);/m);
    is($order, "@ALL", 'sluzby enginu');
    is_deeply([sort keys %{$conf->{'identity'}}], [sort('page', map { ("${_}_id", "${_}_secret") } @ALL)], 'kostra: sekce identity ma klice vsech sluzeb');
    is_deeply([grep { defined($_) and length($_) } values %{$conf->{'identity'}}], [], 'kostra: zadna sluzba neni predvyplnena');
    my ($action) = ($conf->{'http'}->{'csp'} =~ /form-action ([^;]+)/);
    foreach my $host ($source =~ m{'authorize' => 'https://([^/']+)}g) {
        (my $any = $host) =~ s/\A[^.]+/*/;
        like($action, qr{(?:\A|\s)https://(?:\Q$host\E|\Q$any\E)(?:\s|\z)}, "kostra: form-action povoluje $host");
    }

    $conf->{'pwe'}->{'password_cost'} = 4;
    $conf->{'http'}->{'name'}         = 'Web T55';
    $conf->{'http'}->{'base_url'}     = 'https://t55.example';
    $conf->{'accounts'}->{'registration'} = 1;
    foreach my $id (@ALL, 'firma') {
        $conf->{'identity'}->{"${id}_id"}     = "id-$id";
        $conf->{'identity'}->{"${id}_secret"} = "sec-$id";
    }
    $conf->{'identity'}->{'linkedin_secret'} = '';

    if ($FAKE) {
        $conf->{'pwe'}->{'core_services'} = [grep { $_ ne 'DBTable' } @{$conf->{'pwe'}->{'core_services'}}];
        $conf->{'throttle'}->{'storage'}  = 'file';
        unlink("$WEB/conf/database.conf") or BAIL_OUT("conf/database.conf: $!");
        put("$WEB/Entities/Entity.pm", PWE::FakeEntity::source());
    } else {
        my $dbconf = slurp("$WEB/conf/$MODE.conf");
        ($dbconf =~ s/(\bhost\s*=>\s*)"[^"]*"/$1"$DBHOST"/) or BAIL_OUT("conf/$MODE.conf: chybi klic host");
        put("$WEB/conf/$MODE.conf", $dbconf);
    }

    local $Data::Dumper::Terse    = 1;
    local $Data::Dumper::Sortkeys = 1;
    put("$WEB/conf/web.conf", Data::Dumper::Dumper($conf) . ";\n");
}
$WEB .= '/';

my $E = PWE::TestEnv->boot(app => $WEB, core => $ROOT, logout => 'ramdisk/engine.log', loglevel => 3);
my ($P, $S, $CONF) = @{$E}{qw(PAGES SERVICES CONF)};
my $LOGFILE = "${WEB}ramdisk/engine.log";
ok($S->isExistService('Identity') && $P->isExistPage('identity') && $P->isExistPage('account') && $E->{'ENTITIES'}->isExistEntity('Identity'), "[$MODE] sluzba, stranka a entita jsou nactene") or BAIL_OUT(slurp($LOGFILE));
unlike(slurp($LOGFILE), qr/\[E\]/, "[$MODE] start enginu bez chyby v logu") or diag(slurp($LOGFILE));

my $ACC = $S->getServiceObject('Accounts');
my $ID  = $S->getServiceObject('Identity');
is($ACC->identity(), $ID, 'sluzba Identity se u sluzby Accounts prihlasila sama');

# maketa sluzby Http: zapise volani a vraci pripravene odpovedi
my (@HTTP, @REPLY);
{
    package T55::Http;
    sub post { my ($self, $url, %opt) = @_; push(@HTTP, {'method' => 'POST', 'url' => $url, %opt}); return shift(@REPLY); }
    sub get  { my ($self, $url, %opt) = @_; push(@HTTP, {'method' => 'GET',  'url' => $url, %opt}); return shift(@REPLY); }
}
$ID->Service_Http(bless({}, 'T55::Http'));
sub json { my ($data, $status) = @_; $status ||= 200; return {'ok' => ($status == 200 ? 1 : 0), 'status' => $status, 'data' => $data}; }

sub rows {
    my ($table) = @_;
    if ($FAKE) {
        my $file = "${WEB}teststore/$table.sto";
        return () unless (-s $file);
        return @{Storable::retrieve($file)->{'rows'}};
    }
    my $SQL = $E->{'DBI'}->select('db1', "* FROM $table", []);
    my @rows;
    while (my $row = $SQL->fetchrow_hashref()) { push(@rows, {%{$row}}); }
    $SQL->finish();
    $E->{'DBI'}->endRequest();
    return @rows;
}
sub account { my ($email) = @_; my ($row) = grep { $_->{'email'} eq $email } rows('account'); return $row; }
sub links   { my ($uid)   = @_; return join(' ', sort map { "$_->{'provider'}:$_->{'subject'}" } grep { $_->{'uid'} == $uid } rows('account_identity')); }

# posledni e-mail na adresu: predmet, telo a osmimistny kod
sub lastmail {
    my ($to) = @_;
    my ($row) = sort { $b->{'mid'} <=> $a->{'mid'} } grep { $_->{'mailto'} eq $to } rows('mailqueue');
    return undef unless ($row);
    my $text = decode_qp($row->{'text'} . ($row->{'textalt'} || ''));
    my ($code) = ($text =~ /\b([0-9]{4} [0-9]{4})\b/);
    return {'subject' => $row->{'subject'}, 'text' => $text, 'code' => $code};
}

my $SEQ = 0;
sub client { $SEQ++; return {'sid' => undef, 'ip' => sprintf('10.55.%d.%d', int($SEQ / 250), 1 + ($SEQ % 250))}; }

# jeden request navstevnika, ve kterem bezi $code
sub call {
    my ($c, $code) = @_;
    PWE::TestEnv::request($E, page => 'identity', func => 'default', sid => $c->{'sid'}, env => {REMOTE_ADDR => $c->{'ip'}});
    my $r   = eval { $code->() };
    my $err = $@;
    $c->{'sid'} = $E->{'USER'}->getSid();
    PWE::TestEnv::finish($E);
    die $err if ($err);
    return $r;
}
sub who { my ($c) = @_; my $a = call($c, sub { $ACC->current() }); return ($a ? $a->{'email'} : ''); }

# jeden request na akci stranky
sub page {
    my ($c, $page, $func, $method, %params) = @_;
    PWE::TestEnv::request($E, page => $page, func => $func, sid => $c->{'sid'}, env => {REQUEST_METHOD => $method, REMOTE_ADDR => $c->{'ip'}}, params => \%params);
    $E->{'USER'}->setParameter('csrf_token', [$E->{'USER'}->csrfToken()]) if ($method eq 'POST');
    my ($out, $code) = eval { PWE::TestEnv::capture(sub { $P->callPageFunc($page, $func) }) };
    my $err = $@;
    $c->{'sid'} = $E->{'USER'}->getSid();
    PWE::TestEnv::finish($E);
    die $err if ($err);
    return {%{parse_response($out)}, 'code' => $code, 'raw' => $out};
}

sub query { my ($url) = @_; my %q; foreach (split(/&/, ($url =~ /\?(.*)/)[0])) { my ($k, $v) = split(/=/, $_, 2); $v =~ s/%([0-9A-F]{2})/chr(hex($1))/ge; $q{$k} = $v; } return \%q; }

# cely pruchod: zacatek, navrat s udaji uzivatele $profile
sub through {
    my ($c, $provider, $profile) = @_;
    my $url = call($c, sub { $ID->begin($provider) });
    @HTTP  = ();
    @REPLY = (json({'access_token' => 'tok'}), json($profile));
    my $state = query($url)->{'state'};
    return call($c, sub { $ID->finish($provider, $state, 'kod') });
}
sub google { my ($sub, $email, $verified) = @_; return {'sub' => $sub, 'email' => $email, 'name' => "Ji\xc5\x99\xc3\xad", 'email_verified' => ($verified ? JSON::true() : JSON::false())}; }

$NOW = CORE::time();

# =====================================================================================================
# B1. zadost ke sluzbe a jeji odpoved
# =====================================================================================================
{
    my $c = client();
    is_deeply([map { $_->{'id'} } @{call($c, sub { $ID->providers() })}], [qw(google seznam facebook microsoft mojeid)], "[$MODE] nabizi se jen sluzby s id i secret");
    ok(!defined(call($c, sub { $ID->begin("linkedin") })), "[$MODE] begin: nenastavena sluzba -> undef");
    ok(!defined(call($c, sub { $ID->begin('neznama') })), "[$MODE] begin: neznama sluzba -> undef");

    my $url = call($c, sub { $ID->begin('google') });
    my $q   = query($url);
    like($url, qr{\Ahttps://accounts\.google\.com/o/oauth2/v2/auth\?}, "[$MODE] begin: adresa sluzby");
    is($q->{'redirect_uri'}, 'https://t55.example/login/google/callback', "[$MODE] begin: navratova adresa z http.base_url a http.routes");
    is(join(' ', @{$q}{qw(response_type client_id scope code_challenge_method)}), 'code id-google openid email profile S256', "[$MODE] begin: parametry zadosti");
    unlike($url, qr/sec-google/, "[$MODE] begin: adresa nenese secret");

    @HTTP  = ();
    @REPLY = (json({'access_token' => 'tok'}), json(google('g-1', 'Eva@Example.com', 1)));
    my $sid = $c->{'sid'};
    is_deeply(call($c, sub { $ID->finish('google', $q->{'state'}, 'kod') }), {'ok' => 'login'}, "[$MODE] finish: overeny e-mail prihlasi");
    is(who($c), 'eva@example.com', "[$MODE] ... novy ucet s e-mailem od sluzby");
    isnt($c->{'sid'}, $sid, "[$MODE] ... pod novym id session");
    my $row = account('eva@example.com');
    ok($row->{'email_verified'} && !defined($row->{'password_hash'}), "[$MODE] ... s overenym e-mailem a bez hesla");
    is($row->{'name'}, "Ji\xc5\x99\xc3\xad", "[$MODE] ... a jmenem v UTF-8");
    is(links($row->{'uid'}), 'google:g-1', "[$MODE] ... propojeny podle id uzivatele");

    my ($token, $info) = @HTTP;
    is($token->{'url'}, 'https://oauth2.googleapis.com/token', "[$MODE] vymena kodu: adresa");
    is(join(' ', @{$token->{'form'}}{qw(grant_type code client_id client_secret redirect_uri)}), "authorization_code kod id-google sec-google $q->{'redirect_uri'}", "[$MODE] vymena kodu: parametry");
    (my $challenge = encode_base64(sha256($token->{'form'}->{'code_verifier'}), '')) =~ tr{+/=}{-_}d;
    is($challenge, $q->{'code_challenge'}, "[$MODE] vymena kodu: code_verifier odpovida code_challenge (PKCE)");
    is($info->{'bearer'}, 'tok', "[$MODE] userinfo: token v hlavicce");

    is_deeply(call($c, sub { $ID->finish('google', $q->{'state'}, 'kod') }), {'error' => 'state'}, "[$MODE] finish: navrat plati jednou");

    # dalsi prihlaseni: rozhoduje id uzivatele, ne e-mail
    my $d = client();
    is_deeply(through($d, 'google', google('g-1', 'jina@example.com', 0)), {'ok' => 'login'}, "[$MODE] znamy uzivatel se prihlasi i se zmenenym e-mailem");
    is(who($d), 'eva@example.com', "[$MODE] ... do sveho uctu");

    # odlisnosti sluzeb
    through(client(), 'mojeid', {'sub' => 'm', 'email' => 'm@example.com', 'email_verified' => 'true'});
    is_deeply($HTTP[0]->{'basic'}, ['id-mojeid', 'sec-mojeid'], "[$MODE] mojeid: udaje aplikace v hlavicce");
    ok(!exists($HTTP[0]->{'form'}->{'client_secret'}), "[$MODE] mojeid: ... a ne v tele");
    is_deeply(through(client(), 'seznam', {'oauth_user_id' => 's', 'email' => 's@example.com', 'firstname' => 'Jan', 'lastname' => 'Dub'}), {'ok' => 'login'}, "[$MODE] seznam: e-mail je overeny vzdy");
    is($HTTP[0]->{'data'}->{'client_id'}, 'id-seznam', "[$MODE] seznam: telo vymeny kodu je JSON");
    is(account('s@example.com')->{'name'}, 'Jan Dub', "[$MODE] seznam: jmeno ze dvou poli");

    # jmeno, ktere sluzba posle az pozdeji
    my %who = ('oauth_user_id' => 's-bez', 'email' => 'bez@example.com');
    is_deeply(through(client(), 'seznam', {%who, 'firstname' => undef, 'lastname' => ''}), {'ok' => 'login'}, "[$MODE] jmeno: sluzba ho neposlala, prihlaseni projde");
    ok(!length(account('bez@example.com')->{'name'} // ''), "[$MODE] ... ucet je bez jmena");
    through(client(), 'seznam', {%who, 'firstname' => "Ji\xc5\x99\xc3\xad", 'lastname' => 'Dub'});
    is(account('bez@example.com')->{'name'}, "Ji\xc5\x99\xc3\xad Dub", "[$MODE] ... doplni se pri dalsim prihlaseni");
    through(client(), 'seznam', {%who, 'firstname' => 'Jiny', 'lastname' => 'Nekdo'});
    is(account('bez@example.com')->{'name'}, "Ji\xc5\x99\xc3\xad Dub", "[$MODE] ... vyplnene jmeno se neprepise");

    my $n = client();
    through($n, 'seznam', {'oauth_user_id' => 's-pak', 'email' => 'pak@example.com'});
    is_deeply(through($n, 'google', google('g-pak', 'pak@example.com', 1)), {'ok' => 'linked'}, "[$MODE] jmeno: prihlaseny ucet propojil dalsi sluzbu");
    is(account('pak@example.com')->{'name'}, "Ji\xc5\x99\xc3\xad", "[$MODE] ... a jmeno ma od ni");
    is_deeply(through(client(), 'facebook', {'id' => 'f', 'name' => 'F', 'email' => 'eva@example.com'}), {'ok' => 'email'}, "[$MODE] facebook: za e-mail neruci, ceka se na kod");
    is($HTTP[1]->{'query'}->{'appsecret_proof'}, hmac_sha256_hex('tok', 'sec-facebook'), "[$MODE] facebook: podpis tokenu");
    is_deeply(through(client(), 'microsoft', {'sub' => 'ms', 'email' => 'eva@example.com', 'email_verified' => 1}), {'ok' => 'email'}, "[$MODE] microsoft: tvrzeni o overenem e-mailu se neveri");
}

# =====================================================================================================
# B2. podvrzeny navrat a chyby sluzby
# =====================================================================================================
{
    my $start = sub { my ($c, $id) = @_; return query(call($c, sub { $ID->begin($id) }))->{'state'}; };
    my $c     = client();
    my $state = $start->($c, 'google');
    @HTTP = ();
    is_deeply(call(client(), sub { $ID->finish('google', $state, 'kod') }), {'error' => 'state'}, "[$MODE] navrat v jine session");
    is_deeply(call($c, sub { $ID->finish('google', '0' x 64, 'kod') }), {'error' => 'state'}, "[$MODE] cizi state");
    is_deeply(call($c, sub { $ID->finish('google', $state, 'kod') }), {'error' => 'state'}, "[$MODE] ... spotrebuje i puvodni zadost");
    $state = $start->($c, 'google');
    is_deeply(call($c, sub { $ID->finish('seznam', $state, 'kod') }), {'error' => 'state'}, "[$MODE] navrat od jine sluzby");
    $state = $start->($c, 'google');
    $NOW += 901;
    is_deeply(call($c, sub { $ID->finish('google', $state, 'kod') }), {'error' => 'state'}, "[$MODE] navrat po 15 minutach");
    is(scalar(@HTTP), 0, "[$MODE] ... sluzba se pri tom nevola");

    my $from = length(slurp($LOGFILE));
    foreach my $reply ([json({'error' => 'invalid_grant'}, 400)], [json({'access_token' => 'tok'}), json({'error' => {'type' => 'OAuthException'}}, 400)], [json({'access_token' => 'tok'}), json({'name' => 'bez id'})]) {
        $state = $start->($c, 'google');
        @REPLY = @{$reply};
        is_deeply(call($c, sub { $ID->finish('google', $state, 'tajny-kod') }), {'error' => 'provider'}, "[$MODE] chyba sluzby");
    }
    my $log = substr(slurp($LOGFILE), $from);
    like($log, qr/Identity: google token selhalo: 400 invalid_grant/, "[$MODE] ... duvod je v logu");
    unlike($log, qr/tajny-kod|sec-google|\btok\b/, "[$MODE] ... bez kodu, tokenu a secret");
    is(who($c), '', "[$MODE] ... a nikdo neni prihlaseny");
}

# =====================================================================================================
# B3. overeni e-mailu kodem
# =====================================================================================================
{
    my $c = client();
    is_deeply(call($c, sub { $ID->sendCode('x@example.com') }), {'error' => 'state'}, "[$MODE] sendCode bez rozpracovaneho prihlaseni");
    through($c, 'facebook', {'id' => 'f-2', 'name' => 'Petra'});
    is_deeply(call($c, sub { $ID->pending() }), {'provider' => 'facebook', 'name' => 'Facebook', 'email' => '', 'code_sent' => 0}, "[$MODE] pending: ceka se na e-mail");
    is_deeply(call($c, sub { $ID->sendCode('neni-adresa') }), {'error' => 'email'}, "[$MODE] sendCode: neplatna adresa");
    is_deeply(call($c, sub { $ID->sendCode(' Petra@Example.com ') }), {'ok' => 1}, "[$MODE] sendCode: kod odeslan");
    my $mail = lastmail('petra@example.com');
    is($mail->{'subject'}, "K\xc3\xb3d pro p\xc5\x99ihl\xc3\xa1\xc5\xa1en\xc3\xad \xe2\x80\x93 Web T55", "[$MODE] e-mail: predmet");
    like($mail->{'text'}, qr/Web T55 p\xc5\x99es Facebook/, "[$MODE] e-mail: nazev webu a sluzby");

    my $wrong = ($mail->{'code'} eq '0000 0000' ? '1111 1111' : '0000 0000');
    is_deeply(call($c, sub { $ID->confirmCode($wrong) }), {'error' => 'code'}, "[$MODE] confirmCode: spatny kod");
    is_deeply(call(client(), sub { $ID->confirmCode($mail->{'code'}) }), {'error' => 'state'}, "[$MODE] confirmCode: kod v jine session neplati");
    is_deeply(call($c, sub { $ID->confirmCode($mail->{'code'}) }), {'ok' => 'login'}, "[$MODE] confirmCode: spravny kod prihlasi");
    is(who($c), 'petra@example.com', "[$MODE] ... do uctu s overenou adresou");
    is_deeply(through(client(), 'facebook', {'id' => 'f-2'}), {'ok' => 'login'}, "[$MODE] podruhe uz bez kodu");

    my $d = client();
    through($d, 'facebook', {'id' => 'f-3', 'name' => 'X'});
    call($d, sub { $ID->sendCode('x3@example.com') });
    $mail  = lastmail('x3@example.com');
    $wrong = ($mail->{'code'} eq '0000 0000' ? '1111 1111' : '0000 0000');
    call($d, sub { $ID->confirmCode($wrong) }) foreach (1 .. 5);
    is(call($d, sub { $ID->confirmCode($mail->{'code'}) })->{'error'}, 'locked', "[$MODE] po peti pokusech neplati ani spravny kod");
    is_deeply(call($d, sub { $ID->confirmCode($mail->{'code'}) }), {'error' => 'state'}, "[$MODE] ... kod je zruseny");
    is(call($d, sub { $ID->sendCode('x3@example.com') })->{'ok'}, 1, "[$MODE] novy kod") foreach (2 .. 3);
    my $r = call($d, sub { $ID->sendCode('x3@example.com') });
    ok($r->{'error'} eq 'locked' && $r->{'retry_after'} > 0, "[$MODE] nejvys tri kody na adresu za hodinu");
    $mail = lastmail('x3@example.com');
    $NOW += 901;
    is_deeply(call($d, sub { $ID->confirmCode($mail->{'code'}) }), {'error' => 'state'}, "[$MODE] kod po 15 minutach neplati");
    ok(!account('x3@example.com'), "[$MODE] ... a ucet nevznikl");
}

# =====================================================================================================
# B4. propojeni s uctem, ktery uz existuje
# =====================================================================================================
{
    my $make = sub { my ($email, %opt) = @_; return call(client(), sub { $ACC->create('email' => $email, 'password' => $PW, %opt) })->{'uid'}; };
    my $in   = sub { my ($c, $email) = @_; return call($c, sub { $ACC->login($email, $PW) }); };

    my $uid = $make->('jana@example.com');
    my $c   = client();
    is_deeply(through($c, 'google', google('g-jana', 'jana@example.com', 1)), {'ok' => 'login'}, "[$MODE] potvrzeny ucet stejneho e-mailu se propoji");
    is(links($uid), 'google:g-jana', "[$MODE] ... zaznam propojeni");
    ok($in->(client(), 'jana@example.com'), "[$MODE] ... heslo plati dal");
    is_deeply(through(client(), 'google', google('g-jina', 'jana@example.com', 1)), {'error' => 'conflict'}, "[$MODE] druhy ucet teze sluzby se nepropoji");

    $make->('sef@example.com', 'groups' => ['admin']);
    is_deeply(through(client(), 'google', google('g-sef', 'sef@example.com', 1)), {'error' => 'protected'}, "[$MODE] ucet se skupinou se sam nepropoji");
    my $sef = client();
    $in->($sef, 'sef@example.com');
    is_deeply(through($sef, 'google', google('g-sef', 'uplne@jina.example', 0)), {'ok' => 'linked'}, "[$MODE] prihlaseny ho propoji bez ohledu na e-mail");
    my $sef2 = client();
    is_deeply(through($sef2, 'google', google('g-sef', 'x@example.com', 1)), {'ok' => 'login'}, "[$MODE] ... a sluzbou se pak prihlasi");
    is(who($sef2), 'sef@example.com', "[$MODE] ... jako spravce");
    is_deeply(through($sef, 'mojeid', {'sub' => 'm', 'email' => 'm@example.com'}), {'error' => 'taken'}, "[$MODE] sluzba propojena s jinym uctem");

    # navrat do jineho uctu, nez ktery propojeni zacal
    my $state = query(call($sef, sub { $ID->begin('seznam') }))->{'state'};
    call($sef, sub { $S->getServiceObject('Session')->setValue("uid", $uid); return 1; });
    is_deeply(call($sef, sub { $ID->finish('seznam', $state, 'kod') }), {'error' => 'state'}, "[$MODE] propojeni patri uctu, ktery ho zacal");

    $make->('vypnuty@example.com', 'active' => 0);
    is_deeply(through(client(), 'google', google('g-off', 'vypnuty@example.com', 1)), {'error' => 'inactive'}, "[$MODE] vypnuty ucet");

    # odpojeni
    is_deeply(call($c, sub { [map { "$_->{'id'}:$_->{'linked'}$_->{'available'}" } @{$ID->overview()}] }), [qw(google:11 seznam:01 facebook:01 microsoft:01 mojeid:01)], "[$MODE] overview: propojene a nabizene sluzby");
    is_deeply(call($c, sub { $ID->removeLink('google') }), {'ok' => 1}, "[$MODE] removeLink: ucet s heslem");
    is(links($uid), '', "[$MODE] ... propojeni zaniklo");
    is_deeply(call(client(), sub { $ID->removeLink('google') }), {'error' => 'login'}, "[$MODE] removeLink: nikdo neni prihlasen");
    my $eva = client();
    through($eva, 'google', google('g-1', 'eva@example.com', 1));
    is_deeply(call($eva, sub { $ID->removeLink('google') }), {'error' => 'last'}, "[$MODE] removeLink: posledni prihlaseni uctu bez hesla zustane");

    $CONF->{'accounts'}->{'registration'} = 0;
    is_deeply(through(client(), 'google', google('g-new', 'novy@example.com', 1)), {'error' => 'registration'}, "[$MODE] s vypnutou registraci novy ucet nevznikne");
    $CONF->{'accounts'}->{'registration'} = 1;
}

# =====================================================================================================
# B5. ucet, ktery na cizi e-mail zalozil nekdo jiny
# =====================================================================================================
{
    # s accounts.verify_email => 0 je ucet hned pouzitelny: utocnik ma session i propojenou sluzbu
    $CONF->{'accounts'}->{'verify_email'} = 0;
    foreach my $how ('sluzbou', 'obnovou hesla') {
        my $mail = ($how eq 'sluzbou' ? 'obet1@example.com' : 'obet2@example.com');
        my $evil = client();
        call($evil, sub { $ACC->register('email' => $mail, 'password' => $PW, 'name' => 'Utocnik') });
        call($evil, sub { $ACC->login($mail, $PW) });
        is_deeply(through($evil, 'google', google("g-$mail", 'utocnik@example.com', 1)), {'ok' => 'linked'}, "[$MODE] prevzeti $how: utocnik propojil svou sluzbu");

        my $uid = account($mail)->{'uid'};
        if ($how eq 'sluzbou') {
            is_deeply(through(client(), 'seznam', {'oauth_user_id' => 's-obet', 'email' => $mail, 'firstname' => 'Majitel'}), {'ok' => 'login'}, "[$MODE] prevzeti $how: majitel e-mailu se prihlasil");
            is(links($uid), 'seznam:s-obet', "[$MODE] prevzeti $how: zustala jen jeho sluzba");
            is(account($mail)->{'name'}, 'Majitel', "[$MODE] prevzeti $how: jmeno majitele");
            ok(!call(client(), sub { $ACC->login($mail, $PW) }), "[$MODE] prevzeti $how: heslo utocnika neplati");
        } else {
            call(client(), sub { $ACC->requestReset($mail) });
            my ($token) = (lastmail($mail)->{'text'} =~ /token=([0-9a-f]{64})/);
            is(call(client(), sub { $ACC->resetPassword($token, 'Nove-heslo-majitele') })->{'ok'}, 1, "[$MODE] prevzeti $how: majitel nastavil heslo");
            is(links($uid), '', "[$MODE] prevzeti $how: sluzba utocnika je odpojena");
        }
        is(who($evil), '', "[$MODE] prevzeti $how: session utocnika skoncila");
    }
    $CONF->{'accounts'}->{'verify_email'} = 1;
}

# =====================================================================================================
# B6. signIn, claimEmail a vlastni sluzba
# =====================================================================================================
{
    my $uid = call(client(), sub { $ACC->create('email' => 'ceka@example.com', 'password' => $PW, 'verified' => 0) })->{'uid'};
    is(call(client(), sub { return ($ACC->signIn($uid) ? 'ok' : $ACC->lastError()) }), 'unverified', "[$MODE] signIn: nepotvrzeny e-mail");
    is(call(client(), sub { return ($ACC->signIn(999999) ? 'ok' : $ACC->lastError()) }), 'invalid', "[$MODE] signIn: neznamy ucet");
    is(call(client(), sub { $ACC->claimEmail('email' => 'nic') })->{'error'}, 'email', "[$MODE] claimEmail: neplatna adresa");

    my %firma = ('name' => 'Firma', 'authorize' => 'https://sso.example/a', 'token' => 'https://sso.example/t', 'userinfo' => 'https://sso.example/u', 'scope' => 'openid', 'fields' => ['sub', 'email'], 'verified' => 1);
    my $from = length(slurp($LOGFILE));
    is($ID->addProvider('firma', %firma, 'token' => ''), 0, 'addProvider: neuplny popis');
    is($ID->addProvider('Firma', %firma), 0, 'addProvider: neplatne id');
    like(substr(slurp($LOGFILE), $from), qr/addProvider - chybi nebo neplati: token/, '... duvod je v logu');
    is($ID->addProvider('firma', %firma), 1, 'addProvider: sluzba pridana');
    is(call(client(), sub { $ID->providers() })->[-1]->{'id'}, 'firma', "[$MODE] addProvider: nabizi se jako posledni");
    is_deeply(through(client(), 'firma', {'sub' => 'u1', 'email' => 'zam@example.com'}), {'ok' => 'login'}, "[$MODE] addProvider: prihlaseni");
}

# =====================================================================================================
# C. stranky identity a account
# =====================================================================================================
{
    my $start = length(slurp($LOGFILE));
    my $c = client();
    my $r = page($c, 'account', 'default', 'GET');
    like($r->{'body'}, qr/<button type="submit" name="provider" value="google"/, "[$MODE] stranka account: tlacitka sluzeb u prihlaseni") or diag($r->{'raw'});
    unlike($r->{'body'}, qr/value="linkedin"/, "[$MODE] stranka account: nenastavena sluzba tlacitko nema");
    like(page($c, 'account', 'default', 'GET', 'form' => 'register')->{'body'}, qr/value="google"/, "[$MODE] stranka account: tlacitka u registrace");
    unlike(page($c, 'account', 'default', 'GET', 'form' => 'forgot')->{'body'}, qr/value="google"/, "[$MODE] stranka account: jinde tlacitka nejsou");

    is(page($c, 'identity', 'start', 'GET', 'provider' => 'google')->{'code'}, 405, "[$MODE] start: jen POST");
    is(page($c, 'identity', 'start', 'POST', 'provider' => 'linkedin')->{'code'}, 404, "[$MODE] start: nenastavena sluzba 404");
    $r = page($c, 'identity', 'start', 'POST', 'provider' => 'facebook');
    my ($to) = ($r->{'raw'} =~ /^Location: (\S+)/mi);
    is($r->{'status'}, 303, "[$MODE] start: presmerovani");
    like($to, qr{\Ahttps://www\.facebook\.com/}, "[$MODE] start: ... ke sluzbe");

    @REPLY = (json({'access_token' => 'tok'}), json({'id' => 'f-9', 'name' => 'Ivo', 'email' => 'ivo@example.com'}));
    $r = page($c, 'identity', 'callback', 'GET', 'provider' => 'facebook', 'state' => query($to)->{'state'}, 'code' => 'kod');
    like($r->{'raw'}, qr{^Location: \S*/login/verify\s*$}mi, "[$MODE] callback: bez overeneho e-mailu na formular");
    $r = page($c, 'identity', 'default', 'GET');
    like($r->{'body'}, qr/name="email"[^>]*value="ivo\@example\.com"|value="ivo\@example\.com"[^>]*name="email"/, "[$MODE] formular predvyplni e-mail od sluzby") or diag($r->{'body'});
    is(page($c, 'identity', 'email', 'POST', 'email' => 'nesmysl')->{'status'}, 400, "[$MODE] email: neplatna adresa 400");
    is(page($c, 'identity', 'email', 'POST', 'email' => 'ivo@example.com')->{'status'}, 303, "[$MODE] email: kod odeslan");
    like(page($c, 'identity', 'default', 'GET')->{'body'}, qr/name="code"/, "[$MODE] formular pro kod");
    is(page($c, 'identity', 'verify', 'POST', 'code' => 'abc')->{'status'}, 400, "[$MODE] verify: neplatny tvar 400");
    $r = page($c, 'identity', 'verify', 'POST', 'code' => lastmail('ivo@example.com')->{'code'});
    is($r->{'status'}, 303, "[$MODE] verify: presmerovani po prihlaseni");
    is(who($c), 'ivo@example.com', "[$MODE] verify: prihlaseno");

    $r = page($c, 'account', 'default', 'GET');
    like($r->{'body'}, qr/Jste p\xc5\x99ihl\xc3\xa1\xc5\xa1eni p\xc5\x99es Facebook\./, "[$MODE] stranka account: zprava po prihlaseni");
    like($r->{'body'}, qr/value="unlink" \/>\s*<input type="hidden" name="provider" value="facebook"/, "[$MODE] stranka account: propojenou sluzbu jde odpojit");
    like($r->{'body'}, qr/form=forgot">Nastavit heslo</, "[$MODE] stranka account: ucet bez hesla si ho muze nastavit");
    page($c, 'identity', 'unlink', 'POST', 'provider' => 'facebook');
    like(page($c, 'account', 'default', 'GET')->{'body'}, qr/Nejd\xc5\x99\xc3\xadv si nastavte heslo/, "[$MODE] unlink: posledni sluzba zustane");

    # host: zruseni u sluzby, poskozeny navrat, anglicke texty
    my $e = client();
    page($e, 'default', 'setlanguage', 'GET', 'lang' => 'EN');
    $r = page($e, 'identity', 'callback', 'GET', 'provider' => 'google', 'error' => 'access_denied');
    like($r->{'raw'}, qr/^Location: \S*page=account/mi, "[$MODE] callback: zruseni vede na prihlaseni");
    $r = page($e, 'account', 'default', 'GET');
    like($r->{'body'}, qr/You did not finish signing in with Google\./, "[$MODE] ... se zpravou v jazyce navstevnika") or diag($r->{'body'});
    like($r->{'body'}, qr/or continue with/, "[$MODE] tlacitka v jazyce navstevnika");
    like(page($e, 'identity', 'callback', 'GET', 'provider' => 'google', 'state' => '<x>', 'code' => 'x')->{'raw'}, qr/^Location: \S*page=account/mi, "[$MODE] callback: poskozeny navrat vede na prihlaseni");
    like(page($e, 'identity', 'default', 'GET')->{'raw'}, qr/^Location: \S*page=account/mi, "[$MODE] formular bez rozpracovaneho prihlaseni vede na prihlaseni");

    my @errors = grep { /\[E\]/ } split(/\n/, substr(slurp($LOGFILE), $start));
    is_deeply(\@errors, [], "[$MODE] stranky bez chyby v logu");
}

done_testing();
