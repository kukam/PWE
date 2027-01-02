package Services::Identity::Identity;

=head1 NAME

Services::Identity::Identity - prihlaseni pres ucet u jine sluzby (Google, Seznam, Facebook, Microsoft, mojeID, LinkedIn)

=cut

use strict;
use Digest::SHA qw(sha256 sha256_hex hmac_sha256_hex);
use MIME::Base64 qw(encode_base64);
use JSON ();

=head1 DESCRIPTION

    Protokol OAuth 2.0 / OpenID Connect, tok "authorization code": web posle navstevnika ke sluzbe
    (begin), ta ho vrati s jednorazovym kodem a web si za nej primo u sluzby vyzvedne jeho id, jmeno
    a e-mail (finish). Tokeny sluzby se neukladaji.

    Ucet se hleda podle id uzivatele u sluzby, nikdy jen podle e-mailu. Pri prvnim prihlaseni se
    sluzba propoji s uctem, ktery ma stejny e-mail, nebo se zalozi novy ucet. Podminkou je overeny
    e-mail: bud ho za overeny oznaci sluzba, nebo ho navstevnik potvrdi kodem ze zpravy (sendCode,
    confirmCode). Ucet se skupinou (spravce) se samo nepropoji, jen z prihlaseneho uctu.

    Potrebuje sluzby Session, Accounts, Http, Throttle a Email, entitu Identity, tabulku
    account_identity, sloupec login_flow tabulky session (rozpracovane prihlaseni) a stranku
    identity. U sluzby Accounts se prihlasi sama; stranka account pak nabidne tlacitka.

    Konfigurace (conf/web.conf, sekce identity):

      <sluzba>_id, <sluzba>_secret   udaje aplikace zaregistrovane u sluzby (google, seznam, facebook,
                                     microsoft, mojeid, linkedin); bez nich se sluzba nenabidne
      page                           stranka, na ktere prihlaseny propojeni spravuje
                                     ("" = accounts.page)

=cut

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $SESSION, $ACCOUNTS, $HTTP, $THROTTLE, $EMAIL);

# Poradi sluzeb na prihlasovaci strance.
my @ORDER = qw(google seznam facebook microsoft mojeid linkedin);

# Popis sluzeb:
#   auth      jak se web prokazuje pri vymene kodu: post = id a secret v tele, basic = v hlavicce
#   pkce      1 = sluzba podporuje PKCE (kod plati jen pro toho, kdo prihlaseni zacal)
#   json      1 = telo pri vymene kodu je JSON, jinak formular
#   query     dalsi parametry dotazu na userinfo
#   proof     1 = dotaz nese podpis tokenu (appsecret_proof)
#   fields    pole s id, e-mailem a jmenem v odpovedi userinfo (jmeno muze byt ve vic polich)
#   verified  pole, ktere rika, ze je e-mail overeny; 1 = overeny je vzdy, 0 = sluzba za nej neruci
my %PROVIDER = (
    'google' => {
        'name'      => 'Google',
        'icon'      => 'fa-brands fa-google',
        'authorize' => 'https://accounts.google.com/o/oauth2/v2/auth',
        'token'     => 'https://oauth2.googleapis.com/token',
        'userinfo'  => 'https://openidconnect.googleapis.com/v1/userinfo',
        'scope'     => 'openid email profile',
        'auth'      => 'post',
        'pkce'      => 1,
        'fields'    => ['sub', 'email', 'name'],
        'verified'  => 'email_verified',
    },
    'seznam' => {
        'name'      => 'Seznam',
        'icon'      => 'fa-solid fa-s',
        'authorize' => 'https://login.seznam.cz/api/v1/oauth/auth',
        'token'     => 'https://login.seznam.cz/api/v1/oauth/token',
        'userinfo'  => 'https://login.seznam.cz/api/v1/user',
        'scope'     => 'identity',
        'auth'      => 'post',
        'json'      => 1,
        'pkce'      => 0,
        'fields'    => ['oauth_user_id', 'email', 'firstname', 'lastname'],
        'verified'  => 1,                                                        # vlastni schranka, nebo adresa overena pri zalozeni uctu
    },
    'facebook' => {
        'name'      => 'Facebook',
        'icon'      => 'fa-brands fa-facebook',
        'authorize' => 'https://www.facebook.com/v27.0/dialog/oauth',
        'token'     => 'https://graph.facebook.com/v27.0/oauth/access_token',
        'userinfo'  => 'https://graph.facebook.com/v27.0/me',
        'query'     => {'fields' => 'id,name,email'},
        'proof'     => 1,
        'scope'     => 'public_profile,email',
        'auth'      => 'post',
        'pkce'      => 0,
        'fields'    => ['id', 'email', 'name'],
        'verified'  => 0,
    },
    'microsoft' => {
        'name'      => 'Microsoft',
        'icon'      => 'fa-brands fa-microsoft',
        'authorize' => 'https://login.microsoftonline.com/common/oauth2/v2.0/authorize',
        'token'     => 'https://login.microsoftonline.com/common/oauth2/v2.0/token',
        'userinfo'  => 'https://graph.microsoft.com/oidc/userinfo',
        'scope'     => 'openid email profile',
        'auth'      => 'post',
        'pkce'      => 1,
        'fields'    => ['sub', 'email', 'name'],
        'verified'  => 0,                                                        # e-mail firemniho uctu nastavuje jeho spravce libovolne
    },
    'mojeid' => {
        'name'      => 'mojeID',
        'icon'      => 'fa-solid fa-id-card',
        'authorize' => 'https://mojeid.cz/oidc/authorization/',
        'token'     => 'https://mojeid.cz/oidc/token/',
        'userinfo'  => 'https://mojeid.cz/oidc/userinfo/',
        'scope'     => 'openid email profile',
        'auth'      => 'basic',
        'pkce'      => 0,
        'fields'    => ['sub', 'email', 'name'],
        'verified'  => 'email_verified',
    },
    'linkedin' => {
        'name'      => 'LinkedIn',
        'icon'      => 'fa-brands fa-linkedin',
        'authorize' => 'https://www.linkedin.com/oauth/v2/authorization',
        'token'     => 'https://www.linkedin.com/oauth/v2/accessToken',
        'userinfo'  => 'https://api.linkedin.com/v2/userinfo',
        'scope'     => 'openid profile email',
        'auth'      => 'post',
        'pkce'      => 0,
        'fields'    => ['sub', 'email', 'name'],
        'verified'  => 'email_verified',
    },
);

# Platnost v sekundach: prihlaseni u sluzby a kod z e-mailu.
my $FLOW_TTL = 900;
my $CODE_TTL = 900;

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
        'order'    => [@ORDER],
        'provider' => {%PROVIDER},
    };

    bless $self, $class;
    return $self;
}

=head2 B<[Private] Service_Session($service)>

    Injektaz sluzby Session: rozpracovane prihlaseni a uid prihlaseneho uctu.

=cut

sub Service_Session {
    my ($self, $input) = @_;
    $SESSION = $input;
}

=head2 B<[Private] Service_Accounts($service)>

    Injektaz sluzby Accounts: prihlaseny ucet, prihlaseni a zalozeni noveho. Zaroven se u ni
    prihlasi, aby stranka account nabidla tlacitka sluzeb.

=cut

sub Service_Accounts {
    my ($self, $input) = @_;
    $ACCOUNTS = $input;
    $ACCOUNTS->setIdentity($self);
}

=head2 B<[Private] Service_Http($service)>

    Injektaz sluzby Http: volani poskytovatele prihlaseni.

=cut

sub Service_Http {
    my ($self, $input) = @_;
    $HTTP = $input;
}

=head2 B<[Private] Service_Throttle($service)>

    Injektaz sluzby Throttle: limit poctu kodu a pokusu o jejich zadani.

=cut

sub Service_Throttle {
    my ($self, $input) = @_;
    $THROTTLE = $input;
}

=head2 B<[Private] Service_Email($service)>

    Injektaz sluzby Email: zprava s kodem.

=cut

sub Service_Email {
    my ($self, $input) = @_;
    $EMAIL = $input;
}

=head2 B<[Private] KOMODO()>

    Mrtvy kod pro IDE, aby umelo doplnit typy globalnich promennych. Nikdy se nevola.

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
    require Services::Session::Session;
    require Services::Accounts::Accounts;
    require Services::Http::Http;
    require Services::Throttle::Throttle;
    require Services::Email::Email;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Libs::Web;
    $SESSION  = new Services::Session::Session;
    $ACCOUNTS = new Services::Accounts::Accounts;
    $HTTP     = new Services::Http::Http;
    $THROTTLE = new Services::Throttle::Throttle;
    $EMAIL    = new Services::Email::Email;
}

=head2 B<[Public] addProvider($id, name => ..., authorize => ..., token => ..., userinfo => ..., scope => ..., fields => [...])>

    Prida sluzbu, kterou engine nezna (firemni server OpenID Connect), nebo nahradi popis znameho
    $id. Vola se v injektoru Service_Identity sluzby webu. Klice popisuje tabulka sluzeb na zacatku
    souboru; nepovinne jsou icon, auth (post), pkce (0), json (0), query, proof (0) a verified (0).
    Jeji udaje jsou v klicich identity.<id>_id a <id>_secret. Vraci 1, pri neplatnem popisu 0.

=cut

sub addProvider {
    my ($self, $id, %desc) = @_;

    my @bad = grep { !defined($desc{$_}) or ref($desc{$_}) or !length($desc{$_}) } qw(name authorize token userinfo scope);
    push(@bad, 'fields') unless (ref($desc{'fields'}) eq 'ARRAY' and @{$desc{'fields'}} >= 2);
    push(@bad, 'id')     unless (defined($id) and $id =~ /\A[a-z][a-z0-9_]{0,31}\z/);
    if (@bad) {
        $LOG->error("Identity: addProvider - chybi nebo neplati: " . join(', ', @bad));
        return 0;
    }

    push(@{$self->{'order'}}, $id) unless ($self->{'provider'}->{$id});
    $self->{'provider'}->{$id} = {'icon' => 'fa-solid fa-right-to-bracket', 'auth' => 'post', 'pkce' => 0, 'verified' => 0, %desc};
    return 1;
}

=head2 B<[Public] providers()>

    Sluzby s vyplnenym id a secret aplikace v poradi pro vypis: [{ id, name, icon }].

=cut

sub providers {
    my $self = shift;
    return [map { {'id' => $_, 'name' => $self->{'provider'}->{$_}->{'name'}, 'icon' => $self->{'provider'}->{$_}->{'icon'}} } grep { $self->app($_) } @{$self->{'order'}}];
}

=head2 B<[Public] providerName($provider)>

    Nazev sluzby pro zobrazeni, pro neznamou prazdny retezec.

=cut

sub providerName {
    my ($self, $provider) = @_;
    return ((defined($provider) and $self->{'provider'}->{$provider}) ? $self->{'provider'}->{$provider}->{'name'} : '');
}

=head2 B<[Private] app($provider)>

    Udaje aplikace zaregistrovane u sluzby: { id, secret }, undef pro neznamou nebo nenastavenou.

=cut

sub app {
    my ($self, $provider) = @_;

    return undef unless (defined($provider) and !ref($provider) and $self->{'provider'}->{$provider});

    my %app = map { $_ => $CONF->getValue("identity", "${provider}_$_", "") } qw(id secret);
    return ((length($app{'id'} || '') and length($app{'secret'} || '')) ? \%app : undef);
}

=head2 B<[Public] page()>

    Stranka, na ktere prihlaseny sva propojeni spravuje (identity.page, jinak accounts.page).

=cut

sub page {
    my $self = shift;
    my $page = $CONF->getValue("identity", "page", "");
    return ((defined($page) and $page =~ /\A[A-Za-z][A-Za-z0-9_]{0,63}\z/) ? $page : $ACCOUNTS->conf('page'));
}

=head2 B<[Public] begin($provider)>

    Zacne prihlaseni (u prihlaseneho uctu propojeni) a vrati adresu, na kterou ma web navstevnika
    poslat. Pro nenastavenou sluzbu nebo bez sloupce session.login_flow undef.

=cut

sub begin {
    my ($self, $provider) = @_;

    my $app = $self->app($provider);
    return undef unless ($app);

    my $p       = $self->{'provider'}->{$provider};
    my $account = $ACCOUNTS->current();
    unless ($SESSION->existKey('login_flow')) {
        $LOG->error("Identity: tabulka session nema sloupec login_flow - prihlaseni nejde zacit (krok migrace)");
        return undef;
    }

    my %flow = (
        'step'     => 'provider',
        'provider' => $provider,
        'state'    => $USER->genToken(32),
        'uid'      => ($account ? $account->{'uid'} : 0),
        'expire'   => time() + $FLOW_TTL,
    );

    my @query = (
        'response_type' => 'code',
        'client_id'     => $app->{'id'},
        'redirect_uri'  => $self->callbackUrl($provider),
        'scope'         => $p->{'scope'},
        'state'         => $flow{'state'},
    );

    if ($p->{'pkce'}) {
        $flow{'verifier'} = $USER->genToken(32);
        push(@query, 'code_challenge' => $self->base64url(sha256($flow{'verifier'})), 'code_challenge_method' => 'S256');
    }

    $self->saveFlow(\%flow);

    my @pairs;
    while (my ($name, $value) = splice(@query, 0, 2)) {
        $value =~ s/([^A-Za-z0-9\-._~])/sprintf('%%%02X', ord($1))/ge;
        push(@pairs, "$name=$value");
    }
    return $p->{'authorize'} . '?' . join('&', @pairs);
}

=head2 B<[Public] callbackUrl($provider)>

    Navratova adresa, kterou je potreba zaregistrovat u sluzby. Sklada se z http.base_url; hezkou
    adresu ji da cesta stranky identity v http.routes.

=cut

sub callbackUrl {
    my ($self, $provider) = @_;
    return $WEB->absUrl('page' => 'identity', 'func' => 'callback', 'provider' => $provider);
}

=head2 B<[Public] finish($provider,$state,$code)>

    Dokonci navrat od sluzby. Vraci { ok => 'login' | 'linked' }, { ok => 'email' } (chybi overeny
    e-mail, pokracuje sendCode a confirmCode), nebo { error => $duvod }:

      state         prihlaseni nezacalo v teto session, vyprselo nebo uz bylo pouzito
      provider      sluzba kod neprijala nebo nevratila udaje
      taken         sluzba je propojena s jinym uctem
      conflict      ucet uz je propojeny s jinym uctem teze sluzby
      inactive      ucet je vypnuty
      unverified    e-mail propojeneho uctu neni potvrzeny (accounts.verify_email)
      dalsi duvody vraci $ACCOUNTS->claimEmail (registration, protected, error)

=cut

sub finish {
    my ($self, $provider, $state, $code) = @_;

    my $flow = $self->flow('provider');
    $self->saveFlow(undef);

    return {'error' => 'state'} unless ($flow and defined($state) and defined($code) and length($code));
    return {'error' => 'state'} unless ($flow->{'provider'} eq $provider and $VALIDATE->secure_compare($flow->{'state'}, $state));

    # propojeni patri uctu, ktery ho zacal
    my $account = $ACCOUNTS->current();
    return {'error' => 'state'} unless (($account ? $account->{'uid'} : 0) == $flow->{'uid'});

    my $profile = $self->profile($provider, $code, $flow->{'verifier'});
    return {'error' => 'provider'} unless ($profile);

    my $known = $self->owner($provider, $profile->{'subject'});

    if ($account) {
        return {'error' => 'taken'} if ($known and $known != $account->{'uid'});
        return {'error' => 'conflict'} unless ($known or $self->addLink($account->{'uid'}, $profile));
        $ACCOUNTS->fillName($account->{'uid'}, $profile->{'name'});
        return {'ok' => 'linked'};
    }

    return $self->signIn($known, $profile) if ($known);
    return $self->attach($profile, $profile->{'email'}) if ($profile->{'verified'});

    $self->saveFlow({%{$profile}, 'step' => 'email', 'expire' => time() + $FLOW_TTL});
    return {'ok' => 'email'};
}

=head2 B<[Private] profile($provider,$code,$verifier)>

    Vymeni kod za token a nacte udaje uzivatele: { provider, subject, name, email, verified }. Pri
    chybe undef (duvod je v logu).

=cut

sub profile {
    my ($self, $provider, $code, $verifier) = @_;

    my $p   = $self->{'provider'}->{$provider};
    my $app = $self->app($provider);
    return undef unless ($app);

    my %form = ('grant_type' => 'authorization_code', 'code' => $code, 'redirect_uri' => $self->callbackUrl($provider));
    $form{'code_verifier'} = $verifier if ($p->{'pkce'});

    my %opt = (($p->{'json'} ? 'data' : 'form') => \%form, 'json' => 1, 'headers' => {'Accept' => 'application/json'});
    if ($p->{'auth'} eq 'basic') {
        $opt{'basic'} = [$app->{'id'}, $app->{'secret'}];
    } else {
        $form{'client_id'}     = $app->{'id'};
        $form{'client_secret'} = $app->{'secret'};
    }

    my $r     = $HTTP->post($p->{'token'}, %opt);
    my $token = (($r->{'ok'} and ref($r->{'data'}) eq 'HASH') ? $r->{'data'}->{'access_token'} : undef);
    return $self->providerError($provider, 'token', $r) unless (defined($token) and !ref($token) and length($token));

    my %query = %{$p->{'query'} || {}};
    $query{'appsecret_proof'} = hmac_sha256_hex($token, $app->{'secret'}) if ($p->{'proof'});

    $r = $HTTP->get($p->{'userinfo'}, 'bearer' => $token, 'json' => 1, (%query ? ('query' => \%query) : ()));
    my $data = ($r->{'ok'} ? $r->{'data'} : undef);
    return $self->providerError($provider, 'userinfo', $r) unless (ref($data) eq 'HASH');

    my ($subject, $email, @name) = map { (defined($data->{$_}) and !ref($data->{$_})) ? "$data->{$_}" : '' } @{$p->{'fields'}};
    return $self->providerError($provider, 'userinfo', $r) unless ($subject =~ /\A[\x21-\x7e]{1,255}\z/);

    $email = $self->cleanEmail($email);
    my $verified = ($p->{'verified'} =~ /\A[01]\z/ ? $p->{'verified'} : $data->{$p->{'verified'}});

    my $name = $self->cleanName(join(' ', @name));
    $LOG->info("Identity: $provider neposlal jmeno uzivatele") unless (length($name));

    return {
        'provider' => $provider,
        'subject'  => $subject,
        'name'     => $name,
        'email'    => $email,
        'verified' => ((length($email) and defined($verified) and $verified =~ /\A(?:1|true)\z/i) ? 1 : 0),
    };
}

=head2 B<[Private] providerError($provider,$step,$response)>

    Zapise do logu chybu volani sluzby (kod chyby podle OAuth, zadne udaje uzivatele). Vraci undef.

=cut

sub providerError {
    my ($self, $provider, $step, $r) = @_;

    my $error = (ref($r->{'data'}) eq 'HASH' ? $r->{'data'}->{'error'} : undef);
    $error = $error->{'type'} if (ref($error) eq 'HASH');
    $error = '' unless (defined($error) and !ref($error) and $error =~ /\A[\x20-\x7e]{1,80}\z/);

    $LOG->error("Identity: $provider $step selhalo: " . join(' ', grep { defined($_) and length($_) } ($r->{'status'}, $r->{'error'}, $error)));
    return undef;
}

=head2 B<[Public] pending()>

    Prihlaseni cekajici na overeny e-mail: { provider, name (sluzby), email, code_sent }, jinak undef.

=cut

sub pending {
    my $self = shift;

    my $flow = $self->flow('email');
    return undef unless ($flow);
    return {
        'provider'  => $flow->{'provider'},
        'name'      => $self->providerName($flow->{'provider'}),
        'email'     => (defined($flow->{'target'}) ? $flow->{'target'} : $flow->{'email'}),
        'code_sent' => ($flow->{'code_hash'} ? 1 : 0),
    };
}

=head2 B<[Public] sendCode($email)>

    Posle na adresu kod, kterym navstevnik potvrdi, ze mu patri. Odpoved nerika, jestli adresa uz
    ucet ma. Vraci { ok => 1 } nebo { error => 'state' | 'email' | 'locked' | 'error' } (locked
    s retry_after v sekundach).

=cut

sub sendCode {
    my ($self, $email) = @_;

    my $flow = $self->flow('email');
    return {'error' => 'state'} unless ($flow);

    $email = $self->cleanEmail($email);
    return {'error' => 'email'} unless (length($email));

    my $state = $THROTTLE->hit('identity:mail', "email=$email", 'limit' => 3, 'window' => 3600);
    return {'error' => 'locked', 'retry_after' => $state->{'retry_after'}} unless ($state->{'allowed'});

    my $code = sprintf('%08d', hex($USER->genToken(4)) % 100_000_000);

    $flow->{'target'}    = $email;
    $flow->{'salt'}      = $USER->genToken(16);
    $flow->{'code_hash'} = sha256_hex($flow->{'salt'} . $code);
    $flow->{'expire'}    = time() + $CODE_TTL;

    my $sent = $EMAIL->sendTemplate(
        'to'           => $email,
        'template'     => "Pages/identity/email.html",
        'page'         => 'identity',
        'subject'      => 'identity.mail_subject',
        'subject_vars' => {'web' => $CONF->getValue("http", "name", "")},
        'vars'         => {
            'code'     => substr($code, 0, 4) . ' ' . substr($code, 4),
            'provider' => $self->providerName($flow->{'provider'}),
            'minutes'  => int($CODE_TTL / 60),
        },
    );
    return {'error' => 'error'} unless ($sent);

    $self->saveFlow($flow);
    return {'ok' => 1};
}

=head2 B<[Public] confirmCode($code)>

    Overi kod z e-mailu a dokonci prihlaseni. Vraci { ok => 'login' }, { error => 'state' } (neni co
    potvrdit nebo kod vyprsel), { error => 'code' } (spatny kod), { error => 'locked' } (vycerpane
    pokusy, kod prestal platit) nebo duvod z attach().

=cut

sub confirmCode {
    my ($self, $code) = @_;

    my $flow = $self->flow('email');
    return {'error' => 'state'} unless ($flow and $flow->{'code_hash'});

    my $state = $THROTTLE->hit('identity:code', "code=$flow->{'code_hash'}", 'limit' => 5, 'window' => $CODE_TTL);
    unless ($state->{'allowed'}) {
        delete $flow->{'code_hash'};
        $self->saveFlow($flow);
        return {'error' => 'locked', 'retry_after' => $state->{'retry_after'}};
    }

    $code = '' unless (defined($code) and !ref($code));
    $code =~ s/\s+//g;
    return {'error' => 'code'} unless ($VALIDATE->secure_compare($flow->{'code_hash'}, sha256_hex($flow->{'salt'} . $code)));

    $self->saveFlow(undef);
    return $self->attach($flow, $flow->{'target'});
}

=head2 B<[Private] attach($profile,$email)>

    Prvni prihlaseni sluzbou s overenym e-mailem: propoji ji s uctem teto adresy, nebo s nove
    zalozenym, a prihlasi. Vraci { ok => 'login' } nebo { error => $duvod } (viz finish).

=cut

sub attach {
    my ($self, $profile, $email) = @_;

    my $claim = $ACCOUNTS->claimEmail('email' => $email, 'name' => $profile->{'name'});
    return {'error' => $claim->{'error'}} unless ($claim->{'ok'});

    return {'error' => 'conflict'} unless ($self->addLink($claim->{'uid'}, $profile));
    return $self->signIn($claim->{'uid'}, $profile);
}

=head2 B<[Private] signIn($uid,$profile)>

    Prihlasi propojeny ucet, k propojeni ulozi cas a uctu bez jmena doplni jmeno od sluzby. Vraci
    { ok => 'login' } nebo { error => ... }.

=cut

sub signIn {
    my ($self, $uid, $profile) = @_;

    unless ($ACCOUNTS->signIn($uid)) {
        my $why = ($ACCOUNTS->lastError() || 'error');
        return {'error' => ($why eq 'invalid' ? 'inactive' : $why)};
    }

    my $I = $self->linkRow($profile->{'provider'}, $profile->{'subject'});
    $I->last_login($self->stamp());
    $self->store($I);
    $ACCOUNTS->fillName($uid, $profile->{'name'});

    $LOG->info("Identity: prihlasen ucet uid:$uid pres $profile->{'provider'}");
    return {'ok' => 'login'};
}

=head2 B<[Private] addLink($uid,$profile)>

    Propoji ucet se sluzbou. Vraci 1, undef pri chybe nebo kdyz uz je ucet propojeny s jinym uctem
    teze sluzby (jedinecny klic tabulky).

=cut

sub addLink {
    my ($self, $uid, $profile) = @_;

    return undef if ($self->linked($uid)->{$profile->{'provider'}});

    my $I = $ENTITIES->createEntityObject('Identity', {});
    $I->uid($uid);
    $I->provider($profile->{'provider'});
    $I->subject($profile->{'subject'});
    return undef unless ($self->store($I));

    $LOG->audit('identity_linked', 'uid' => $uid, 'provider' => $profile->{'provider'});
    return 1;
}

=head2 B<[Public] linked($uid)>

    Sluzby propojene s uctem: { google => 1, ... }.

=cut

sub linked {
    my ($self, $uid) = @_;

    my $I   = $ENTITIES->createEntityObject('Identity', {});
    my $SQL = $I->select("provider FROM account_identity WHERE uid = ?", [$uid]);
    my %linked;
    while (my $row = $SQL->fetchrow_hashref()) {
        $linked{$row->{'provider'}} = 1;
    }
    $SQL->finish();
    $I->commit;
    return \%linked;
}

=head2 B<[Public] overview()>

    Sluzby pro stranku uctu: nastavene a ty, se kterymi je prihlaseny ucet propojeny:
    [{ id, name, icon, linked, available }].

=cut

sub overview {
    my $self = shift;

    my $account = $ACCOUNTS->current();
    return [] unless ($account);

    my $linked = $self->linked($account->{'uid'});
    my @list;
    foreach my $id (@{$self->{'order'}}) {
        my $available = ($self->app($id) ? 1 : 0);
        next unless ($available or $linked->{$id});
        push(@list, {'id' => $id, 'name' => $self->{'provider'}->{$id}->{'name'}, 'icon' => $self->{'provider'}->{$id}->{'icon'}, 'linked' => ($linked->{$id} ? 1 : 0), 'available' => $available});
    }
    return \@list;
}

=head2 B<[Public] removeLink($provider)>

    Zrusi propojeni prihlaseneho uctu se sluzbou. Vraci { ok => 1 } nebo { error => 'last' } (ucet
    bez hesla by prisel o posledni zpusob prihlaseni), { error => 'login' } (nikdo neni prihlasen),
    { error => 'error' }.

=cut

sub removeLink {
    my ($self, $provider) = @_;

    my $account = $ACCOUNTS->current();
    return {'error' => 'login'} unless ($account);

    my $linked = $self->linked($account->{'uid'});
    return {'ok'    => 1}      unless ($linked->{$provider});
    return {'error' => 'last'} unless ($account->{'has_password'} or scalar(keys %{$linked}) > 1);

    my $I = $ENTITIES->createEntityObject('Identity', {'where' => 'uid = ? AND provider = ?', 'conds' => [$account->{'uid'}, $provider]});
    $I->DELETE_ROW;
    return {'error' => 'error'} unless ($self->finalize($I));

    $LOG->audit('identity_unlinked', 'uid' => $account->{'uid'}, 'provider' => $provider);
    return {'ok' => 1};
}

=head2 B<[Public] removeAll($uid)>

    Zrusi vsechna propojeni uctu (Services::Accounts ji vola pred prevzetim nepotvrzeneho uctu).
    Vraci 1, pri chybe undef.

=cut

sub removeAll {
    my ($self, $uid) = @_;

    my $I = $ENTITIES->createEntityObject('Identity', {});
    $I->delete("FROM account_identity WHERE uid = ?", [$uid]);
    return $self->finalize($I);
}

=head2 B<[Private] linkRow($provider,$subject)>

    Propojeni podle id uzivatele u sluzby jako entita; nezname nema primarni klic.

=cut

sub linkRow {
    my ($self, $provider, $subject) = @_;
    return $ENTITIES->createEntityObject('Identity', {'where' => 'provider = ? AND subject = ?', 'conds' => [$provider, $subject]});
}

=head2 B<[Private] owner($provider,$subject)>

    Uid uctu, se kterym je uzivatel sluzby propojeny, jinak undef.

=cut

sub owner {
    my ($self, $provider, $subject) = @_;
    my $I = $self->linkRow($provider, $subject);
    return ($I->hasPrimaryValue() ? $I->uid() : undef);
}

=head2 B<[Private] store($entity)>

    Zapise zmeny entity a potvrdi je. Vraci 1, pri chybe undef.

=cut

sub store {
    my ($self, $E) = @_;
    $E->flush;
    return $self->finalize($E);
}

=head2 B<[Private] finalize($entity)>

    Potvrdi transakci entity, pri chybe ji zahodi. Vraci 1/undef.

=cut

sub finalize {
    my ($self, $E) = @_;

    $E->logit;
    if ($E->error()) {
        $E->rollback;
        return undef;
    }
    $E->commit;
    return 1;
}

=head2 B<[Private] flow($step)>

    Rozpracovane prihlaseni ze session v kroku $step (provider = navstevnik je u sluzby, email =
    ceka na overeny e-mail). Jiny krok, vyprsele nebo poskozene vraci undef.

=cut

sub flow {
    my ($self, $step) = @_;

    $SESSION->newSession() unless ($SESSION->existKey('sid'));
    my $json = $SESSION->getValue('login_flow', undef);
    return undef unless (defined($json) and length($json));

    my $flow = eval { local $SIG{__DIE__} = 'DEFAULT'; JSON::from_json($json) };
    return undef unless (ref($flow) eq 'HASH' and ($flow->{'step'} || '') eq $step and ($flow->{'expire'} || 0) > time());

    # texty jsou bajty UTF-8 jako v celem enginu
    foreach my $value (values %{$flow}) {
        utf8::downgrade($value, 1) if (defined($value));
    }
    return $flow;
}

=head2 B<[Private] saveFlow($flow)>

    Ulozi rozpracovane prihlaseni do session (undef = smazat).

=cut

sub saveFlow {
    my ($self, $flow) = @_;
    $SESSION->setValue('login_flow', ($flow ? JSON::to_json($flow, {'canonical' => 1, 'ascii' => 1}) : undef));
}

=head2 B<[Private] cleanEmail($email)>

    Adresa bez okrajovych mezer malymi pismeny, neplatna jako prazdny retezec.

=cut

sub cleanEmail {
    my ($self, $email) = @_;

    return '' unless (defined($email) and !ref($email));
    $email =~ s/\A\s+|\s+\z//g;
    $email = lc($email);
    return ((length($email) <= 254 and defined($VALIDATE->is_email($email))) ? $email : '');
}

=head2 B<[Private] cleanName($name)>

    Jmeno od sluzby bez ridicich znaku a okrajovych mezer, zkracene na 120 znaku.

=cut

sub cleanName {
    my ($self, $name) = @_;

    return '' unless (utf8::decode($name) or $name !~ /[^\x00-\x7f]/);
    $name =~ s/[\x00-\x1f\x7f]+/ /g;
    $name =~ s/\A\s+|\s+\z//g;
    $name = substr($name, 0, 120);
    $name =~ s/\s+\z//;
    utf8::encode($name);
    return $name;
}

=head2 B<[Private] base64url($bytes)>

    Base64 pro adresy: znaky "-" a "_" misto "+" a "/", bez vyplne.

=cut

sub base64url {
    my ($self, $bytes) = @_;

    my $text = encode_base64($bytes, '');
    $text =~ tr{+/}{-_};
    $text =~ s/=+\z//;
    return $text;
}

=head2 B<[Private] stamp()>

    Aktualni cas v UTC pro databazi: RRRR-MM-DD HH:MM:SS.

=cut

sub stamp {
    my $self = shift;
    my @t = gmtime();
    return sprintf('%04d-%02d-%02d %02d:%02d:%02d', $t[5] + 1900, $t[4] + 1, $t[3], $t[2], $t[1], $t[0]);
}

1;
