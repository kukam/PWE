package Pages::identity::identity;

=head1 NAME

Pages::identity::identity - prihlaseni pres ucet u jine sluzby (Google, Facebook, ...)

=cut

use strict;

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $ACCOUNTS, $IDENTITY);

=head1 DESCRIPTION

    Stranka nad sluzbou Identity. Web ji zapne nazvem "identity" v pwe.core_pages; potrebuje sluzby
    Identity a Accounts a vzhled Default. Tlacitka sluzeb (buttons.html) a seznam propojeni
    (list.html) vklada stranka account.

    Vzhled a texty: sablony main.html, buttons.html, list.html, email.html (zprava s kodem)
    a msg.html, texty rb.tmpl a rb_<LANG>.tmpl. Web prepise kteroukoli stejnojmennym souborem ve svem
    Pages/identity/.

=cut

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Konstruktor stranky (vola ho loader pri startu enginu). Registruje akce
    (?page=identity&func=<akce>), jejich metody, limity a validaci:

      start     POST provider: posle navstevnika ke sluzbe
      callback  navrat od sluzby (provider, state, code nebo error)
      default   overeni e-mailu, kdyz ho sluzba nepredala overeny
      email     POST email: posle na adresu kod
      verify    POST code: overi kod z e-mailu
      unlink    POST provider: zrusi propojeni prihlaseneho uctu se sluzbou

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

    $self->{'func'}->{$_}   = []       foreach (qw(default start callback email verify unlink));
    $self->{'method'}->{$_} = ['POST'] foreach (qw(start email verify unlink));

    $self->{'throttle'}->{'start'}    = {limit => 30, window => 300};
    $self->{'throttle'}->{'callback'} = {limit => 30, window => 300};
    $self->{'throttle'}->{'email'}    = {limit => 10, window => 3600};
    $self->{'throttle'}->{'verify'}   = {limit => 30, window => 3600};

    $self->{'defined'} = {
        'start'    => {parameters => ['provider']},
        'callback' => {parameters => ['provider']},
        'email'    => {parameters => ['email']},
        'verify'   => {parameters => ['code']},
        'unlink'   => {parameters => ['provider']},
    };

    my $provider = ['is_regx', 'error_provider', 'parameter', qr/\A[a-z][a-z0-9_]{0,31}\z/];
    my $text     = qr/\A[\x20-\x7e]{1,4096}\z/;

    $self->{'rules'}->{'start'}    = {'provider' => [$provider]};
    $self->{'rules'}->{'unlink'}   = {'provider' => [$provider]};
    $self->{'rules'}->{'callback'} = {
        'provider' => [$provider],
        'state'    => [['is_regx', 'error_state', 'parameter', qr/\A[0-9a-f]{64}\z/]],
        'code'     => [['is_regx', 'error_state', 'parameter', $text]],
        'error'    => [['is_regx', 'error_state', 'parameter', $text]],
    };
    $self->{'rules'}->{'email'}  = {'email' => [['is_email', 'error_email', 'parameter']]};
    $self->{'rules'}->{'verify'} = {'code'  => [['is_regx',  'error_code',  'parameter', qr/\A\s*[0-9]{4}\s*[0-9]{4}\s*\z/]]};

    $self->{'error'}->{$_} = "error"   foreach (qw(email verify));
    $self->{'error'}->{$_} = "invalid" foreach (qw(start callback unlink));

    bless $self, $class;
    return $self;
}

=head2 B<[Private] Site_Default($site)>

    Injektaz vzhledu Sites::Default (vola loader).

=cut

sub Site_Default {
    my ($self, $input) = @_;
    $WEB = $input;
}

=head2 B<[Private] Service_Accounts($service)>

    Injektaz sluzby Accounts (vola loader): prihlaseny ucet a stranky, na ktere se presmerovava.

=cut

sub Service_Accounts {
    my ($self, $input) = @_;
    $ACCOUNTS = $input;
}

=head2 B<[Private] Service_Identity($service)>

    Injektaz sluzby Identity: komunikace se sluzbami a propojeni uctu.

=cut

sub Service_Identity {
    my ($self, $input) = @_;
    $IDENTITY = $input;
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
    require Services::Accounts::Accounts;
    require Services::Identity::Identity;
    require Sites::Default::Default;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $ACCOUNTS = new Services::Accounts::Accounts;
    $IDENTITY = new Services::Identity::Identity;
    $WEB      = new Sites::Default::Default;
}

=head2 B<[Public] start()>

    Presmeruje na prihlaseni u zvolene sluzby. Nenastavena sluzba = 404.

=cut

sub start {
    my $self = shift;

    my $url = $IDENTITY->begin($USER->getParam("provider", 0, ''));
    return 404 unless ($url);

    $WEB->redirect($url, external => 1);
    return;
}

=head2 B<[Public] callback()>

    Navrat od sluzby: prihlasi, propoji prihlaseny ucet, nebo pokracuje overenim e-mailu.

=cut

sub callback {
    my $self = shift;

    my $provider = $USER->getParam("provider", 0, '');
    return 404 unless ($IDENTITY->providerName($provider));

    # navstevnik prihlaseni u sluzby odmitl nebo zrusil
    return $self->leave('msg_error', 'error_cancelled', $provider) if (length($USER->getParam("error", 0, '')));

    return $self->result($IDENTITY->finish($provider, $USER->getParam("state", 0, undef), $USER->getParam("code", 0, undef)), $provider);
}

=head2 B<[Public] default()>

    Formular pro e-mail, po odeslani kodu i pro kod. Bez rozpracovaneho prihlaseni presmeruje na
    prihlasovaci stranku.

=cut

sub default {
    my $self = shift;
    return $self->show();
}

=head2 B<[Public] email()>

    Posle na zadanou adresu kod.

=cut

sub email {
    my $self = shift;

    my $result = $IDENTITY->sendCode($USER->getParam("email", 0, ''));
    return $self->refused($result) unless ($result->{'ok'});

    $WEB->setMessenger("Pages/identity/msg.html", msg_allright => ['ok_code']);
    $WEB->redirect($WEB->url(page => 'identity'));
    return;
}

=head2 B<[Public] verify()>

    Overi kod z e-mailu a prihlasi.

=cut

sub verify {
    my $self = shift;

    my $pending = $IDENTITY->pending();
    my $result  = $IDENTITY->confirmCode($USER->getParam("code", 0, ''));

    if (($result->{'error'} || '') eq 'code') {
        $USER->addFieldError('code', 'error_code');
        return $self->show();
    }
    return $self->refused($result) if (($result->{'error'} || '') eq 'locked');
    return $self->result($result, ($pending ? $pending->{'provider'} : ''));
}

=head2 B<[Public] unlink()>

    Zrusi propojeni prihlaseneho uctu se sluzbou a vrati se na jeho stranku.

=cut

sub unlink {
    my $self = shift;

    my $provider = $USER->getParam("provider", 0, '');
    my $result = $IDENTITY->removeLink($provider);
    my $why    = ($result->{'error'} || '');
    return 500 if ($why eq 'error');

    return $self->leave('msg_error', "error_$why", $provider) if ($why);
    return $self->leave('msg_allright', 'ok_unlinked', $provider);
}

=head2 B<[Public] error($error)>

    Neplatny e-mail nebo kod: znovu formular s chybou u pole.

=cut

sub error {
    my $self = shift;
    return $self->show(400);
}

=head2 B<[Public] invalid($error)>

    Neplatna sluzba nebo poskozeny navrat od ni.

=cut

sub invalid {
    my $self = shift;
    return $self->leave('msg_error', 'error_state', '');
}

=head2 B<[Private] result($result,$provider)>

    Zpracuje vysledek Services::Identity: presmeruje na ucet, na overeni e-mailu, nebo zpet na
    prihlaseni se zpravou o chybe.

=cut

sub result {
    my ($self, $result, $provider) = @_;

    my $ok = ($result->{'ok'} || '');
    if ($ok eq 'email') {
        $WEB->redirect($WEB->url(page => 'identity'));
        return;
    }
    return $self->leave('msg_allright', "ok_$ok", $provider) if ($ok);
    return 500 if ($result->{'error'} eq 'error');
    return $self->leave('msg_error', "error_$result->{'error'}", $provider);
}

=head2 B<[Private] leave($list,$key,$provider)>

    Ulozi zpravu rb.msg.<key> (misto %{provider} v ni nahradi nazvem sluzby) a presmeruje: po
    prihlaseni na accounts.home, prihlaseneho na stranku s propojenimi (identity.page), hosta na
    prihlaseni (accounts.page).

=cut

sub leave {
    my ($self, $list, $key, $provider) = @_;

    my $name = ($IDENTITY->providerName($provider) || $WEB->rb('identity.any'));
    $WEB->setMessenger("Pages/identity/msg.html", $list => [$key], msg => {$key => $WEB->rb("msg.$key", provider => $name)});

    my $page = $ACCOUNTS->conf('page');
    if ($key eq 'ok_login') {
        $page = $ACCOUNTS->conf('home');
    } elsif ($ACCOUNTS->current()) {
        $page = $IDENTITY->page();
    }
    $WEB->redirect($WEB->url(page => $page, func => 'default'));
    return;
}

=head2 B<[Private] refused($result)>

    Kod nejde poslat nebo overit: bez rozpracovaneho prihlaseni zpet na prihlaseni, vycerpany limit
    zobrazi formular s kodem 429.

=cut

sub refused {
    my ($self, $result) = @_;

    my $why = $result->{'error'};
    return 500 if ($why eq 'error');
    return $self->leave('msg_error', 'error_state', '') if ($why eq 'state');

    if ($why eq 'locked') {
        $WEB->setMessenger("Pages/identity/msg.html", msg_error => ['error_locked'], msg => {'error_locked' => $WEB->rb('msg.error_locked', minutes => int((($result->{'retry_after'} || 1) + 59) / 60))});
        return $self->show(429, $result->{'retry_after'});
    }

    $USER->addFieldError('email', 'error_email');
    return $self->show();
}

=head2 B<[Private] show($status,$retry)>

    Vykresli formular overeni e-mailu (mimo vyhledavace) se stavovym kodem $status a hlavickou
    Retry-After.

=cut

sub show {
    my ($self, $status, $retry) = @_;

    my $pending = $IDENTITY->pending();
    return $self->leave('msg_error', 'error_state', '') unless ($pending);

    my %http;
    $http{'status'}  = $status if ($status);
    $http{'headers'} = {'Retry-After' => $retry} if ($retry);

    $WEB->setIDP("identity");
    $WEB->setMeta(title => $WEB->rb('identity.title'), robots => 'noindex');
    $WEB->printHttpHeader(%http);
    $WEB->printHtmlHeader();
    $WEB->printHtmlLayout(html_main => "Pages/identity/main.html", pending => $pending, login_page => $ACCOUNTS->conf('page'));
    return;
}

1;
