package Pages::account::account;

=head1 NAME

Pages::account::account - prihlaseni, odhlaseni, registrace, potvrzeni e-mailu, obnova a zmena hesla (Services::Accounts)

=cut

use strict;

=head1 DESCRIPTION

    Stranka nad sluzbou Accounts. Web ji zapne nazvem "account" v pwe.core_pages; potrebuje
    sluzby Accounts, Session, Throttle a Email a vzhled Default.

    Formulare zobrazuje akce default podle parametru form (GET):

      ?page=account                              prihlaseni; prihlasenemu jeho ucet a odhlaseni
      ?page=account&form=register                registrace (404, kdyz je accounts.registration 0)
      ?page=account&form=forgot                  zadost o odkaz na nove heslo
      ?page=account&form=reset&token=...         nove heslo (odkaz z e-mailu)
      ?page=account&form=confirm&token=...       potvrzeni e-mailu (odkaz z e-mailu)
      ?page=account&form=password                zmena hesla prihlaseneho uctu

    Akce login, logout, register, confirm, forgot, reset a password data meni a prijimaji jen
    POST s tokenem proti CSRF. Odkaz z e-mailu proto jen zobrazi formular (program, ktery odkazy
    v poste predem otevira, ho nespotrebuje); e-mail se potvrdi az heslem z registrace.

    Vzhled a texty: sablony login.html, register.html, forgot.html, reset.html, confirm.html,
    password.html, signed.html, main.html a msg.html a texty rb.tmpl (vychozi jazyk)
    a rb_<LANG>.tmpl. Web prepise kterykoli z nich stejnojmennym souborem ve svem Pages/account/
    - ostatni soubory se dal berou z enginu.

=cut

my ($CONF, $LOG, $VALIDATE, $DBI, $ENTITIES, $USER, $WEB, $ACCOUNTS);

# Tvar odkazu z e-mailu (32 bajtu hex) a hodnoty parametru form akce default.
my $TOKEN_RE = qr/\A[0-9a-f]{64}\z/;
my $FORM_RE  = qr/\A(?:login|register|forgot|reset|confirm|password)\z/;

# Duvod odmitnuti sluzbou => [pole formulare, klic chyby].
my %FIELD_ERROR = (
    'exists'   => ['email',    'error_email_exists'],
    'email'    => ['email',    'error_email'],
    'password' => ['password', 'error_password'],
    'name'     => ['name',     'error_name'],
    'invalid'  => ['password_old', 'error_old'],
);

=head2 B<[Public] new($self,$conf,$log,$validate,$dbi,$entities,$user,$web)>

    Konstruktor stranky (vola ho loader pri startu enginu). Registruje akce
    (?page=account&func=<akce>), jejich metody, limity a validaci:

      default   formulare (parametry form, token; email a name jen predvyplni pole)
      login     POST email, password
      logout    POST
      register  POST email, password, password2, name (nepovinne)
      confirm   POST token, password
      forgot    POST email
      reset     POST token, password, password2
      password  POST password_old, password, password2

    Se sluzbou Identity ma prihlaseni a registrace tlacitka sluzeb a ucet jejich seznam (sablony
    Pages/identity/buttons.html a list.html).

    Atribut throttle omezuje pocet volani akce z jedne adresy; neuspesna prihlaseni, e-maily
    s odkazem a registrace pocita navic Services::Accounts.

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

    $self->{'func'}->{'default'} = [];
    foreach my $func (qw(login logout register confirm forgot reset password)) {
        $self->{'func'}->{$func}   = [];
        $self->{'method'}->{$func} = ['POST'];
    }

    $self->{'error'}->{$_} = "error" foreach (qw(default login register confirm forgot reset password));

    $self->{'throttle'}->{'login'}    = {limit => 30, window => 300};
    $self->{'throttle'}->{'register'} = {limit => 20, window => 3600};
    $self->{'throttle'}->{'forgot'}   = {limit => 10, window => 3600};
    $self->{'throttle'}->{'reset'}    = {limit => 20, window => 3600};
    $self->{'throttle'}->{'confirm'}  = {limit => 30, window => 3600};
    $self->{'throttle'}->{'password'} = {limit => 20, window => 3600};

    $self->{'defined'} = {
        'login'    => {parameters => ['email', 'password']},
        'register' => {parameters => ['email', 'password', 'password2']},
        'confirm'  => {parameters => ['token', 'password']},
        'forgot'   => {parameters => ['email']},
        'reset'    => {parameters => ['token', 'password', 'password2']},
        'password' => {parameters => ['password_old', 'password', 'password2']},
    };

    # jmeno: nejvys 120 znaku (znak UTF-8 ma az 4 bajty; pocet znaku hlida sluzba)
    my $email = ['is_email',    'error_email',    'parameter'];
    my $token = ['is_regx',     'error_token',    'parameter', $TOKEN_RE];
    my $name  = ['is_regx',     'error_name',     'parameter', qr/\A[^\x00-\x1f\x7f]{1,480}\z/];
    my $new   = ['is_password', 'error_password', 'parameter'];
    my $again = ['Pages::account::samePassword', 'error_password2', 'parameter'];

    # heslo k overeni: is_password sem nepatri (starsi kratsi heslo by neproslo validaci)
    my $typed = qr/\A[^\x00-\x1f\x7f]{1,72}\z/;

    $self->{'rules'}->{'default'} = {
        'form'  => [['is_regx', 'error_form', 'parameter', $FORM_RE]],
        'token' => [$token],
        'email' => [$email],
        'name'  => [$name],
    };
    $self->{'rules'}->{'login'}    = {'email' => [$email], 'password' => [['is_regx', 'error_login', 'parameter', $typed]]};
    $self->{'rules'}->{'register'} = {'email' => [$email], 'password' => [$new], 'password2' => [$again], 'name' => [$name]};
    $self->{'rules'}->{'confirm'}  = {'token' => [$token], 'password' => [['is_regx', 'error_confirm', 'parameter', $typed]]};
    $self->{'rules'}->{'forgot'}   = {'email' => [$email]};
    $self->{'rules'}->{'reset'}    = {'token' => [$token], 'password' => [$new], 'password2' => [$again]};
    $self->{'rules'}->{'password'} = {'password_old' => [['is_regx', 'error_old', 'parameter', $typed]], 'password' => [$new], 'password2' => [$again]};

    bless $self, $class;
    return $self;
}

=head2 B<[Private] Site_Default($site)>

    Injektaz vzhledu Default (vola loader) - $WEB je od te chvile vzhled webu.

=cut

sub Site_Default {
    my ($self, $input) = @_;
    $WEB = $input;
}

=head2 B<[Private] Service_Accounts($service)>

    Injektaz sluzby Accounts (vola loader).

=cut

sub Service_Accounts {
    my ($self, $input) = @_;
    $ACCOUNTS = $input;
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
    require Sites::Default::Default;
    require Services::Accounts::Accounts;
    $CONF     = new Libs::Config;
    $LOG      = new Libs::Log;
    $VALIDATE = new Libs::Validate;
    $DBI      = new Libs::MyDBI;
    $ENTITIES = new Libs::Entities;
    $USER     = new Libs::User;
    $WEB      = new Sites::Default::Default;
    $ACCOUNTS = new Services::Accounts::Accounts;
}

=head2 B<[Public] default()>

    Zobrazi formular podle parametru form (vychozi login), viz form().

=cut

sub default {
    my $self = shift;
    return $self->form($self->wanted());
}

=head2 B<[Public] login()>

    Prihlasi ucet (parametry email, password) a presmeruje na stranku accounts.home. Neuspech
    znovu zobrazi formular: spatne udaje jako chybu pole password, nepotvrzeny e-mail zpravou,
    vycerpany limit pokusu kodem 429 s hlavickou Retry-After.

=cut

sub login {
    my $self = shift;

    my $account = $ACCOUNTS->login($USER->getParam("email", 0, ''), $USER->getParam("password", 0, ''));
    if ($account) {
        $self->notify('msg_allright', 'ok_login');
        $WEB->redirect($WEB->url(page => $ACCOUNTS->conf('home'), func => 'default'));
        return;
    }

    my $why = ($ACCOUNTS->lastError() || 'error');
    return $self->locked('login', $ACCOUNTS->retryAfter()) if ($why eq 'locked');
    return 500 if ($why eq 'error');

    if ($why eq 'unverified') {
        $self->notify('msg_error', 'error_unverified');
    } else {
        $USER->addFieldError('password', 'error_login');
    }
    return $self->form('login');
}

=head2 B<[Public] logout()>

    Odhlasi uzivatele (zrusi session) a presmeruje na prihlasovaci formular.

=cut

sub logout {
    my $self = shift;

    $ACCOUNTS->logout();
    $self->notify('msg_allright', 'ok_logout');
    return $self->back();
}

=head2 B<[Public] register()>

    Registrace (parametry email, password, password2, name). S vypnutou registraci vraci 404.
    Po uspechu presmeruje na prihlaseni se zpravou; duvod odmitnuti ukaze u pole formulare.

=cut

sub register {
    my $self = shift;

    return 404 unless ($ACCOUNTS->conf('registration'));

    my $result = $ACCOUNTS->register(
        email    => $USER->getParam("email",    0, ''),
        password => $USER->getParam("password", 0, ''),
        name     => $USER->getParam("name",     0, ''),
    );

    if ($result->{'ok'}) {
        $self->notify('msg_allright', ($result->{'verify'} ? 'ok_register_verify' : 'ok_register'));
        return $self->back();
    }

    return $self->refused('register', $result);
}

=head2 B<[Public] confirm()>

    Potvrdi e-mail odkazem z registrace a heslem z teze registrace (parametry token, password)
    a ucet rovnou prihlasi. Spatne heslo ukaze jako chybu pole (odkaz plati dal), vycerpany limit
    pokusu kodem 429, neplatny odkaz zpravou.

=cut

sub confirm {
    my $self = shift;

    my $password = $USER->getParam("password", 0, '');
    my $result   = $ACCOUNTS->confirm($USER->getParam("token", 0, ''), $password);

    unless ($result->{'ok'}) {
        my $why = (defined($result->{'error'}) ? $result->{'error'} : 'token');
        return $self->locked('confirm', $result->{'retry_after'}) if ($why eq 'locked');
        return $self->badLink('confirm') unless ($why eq 'invalid');

        $USER->addFieldError('password', 'error_confirm');
        return $self->form('confirm');
    }

    # heslo uz bylo overeno: navstevnik ho nemusi psat podruhe
    if ($ACCOUNTS->login($result->{'email'}, $password)) {
        $self->notify('msg_allright', 'ok_confirm_login');
        $WEB->redirect($WEB->url(page => $ACCOUNTS->conf('home'), func => 'default'));
        return;
    }

    $self->notify('msg_allright', 'ok_confirm');
    return $self->back();
}

=head2 B<[Public] forgot()>

    Zadost o odkaz na nove heslo (parametr email). Odpoved je stejna pro adresu s uctem i bez nej.

=cut

sub forgot {
    my $self = shift;

    my $result = $ACCOUNTS->requestReset($USER->getParam("email", 0, ''));
    return $self->refused('forgot', $result) unless ($result->{'ok'});

    $self->notify('msg_allright', 'ok_forgot');
    return $self->back();
}

=head2 B<[Public] reset()>

    Nastavi nove heslo odkazem z e-mailu (parametry token, password, password2) a presmeruje na
    prihlaseni.

=cut

sub reset {
    my $self = shift;

    my $result = $ACCOUNTS->resetPassword($USER->getParam("token", 0, ''), $USER->getParam("password", 0, ''));
    if ($result->{'ok'}) {
        $self->notify('msg_allright', 'ok_reset');
        return $self->back();
    }

    return $self->badLink('reset') if ($result->{'error'} eq 'token');
    return $self->refused('reset', $result);
}

=head2 B<[Public] password()>

    Zmeni heslo prihlaseneho uctu (parametry password_old, password, password2). Neprihlasenemu zobrazi
    prihlaseni.

=cut

sub password {
    my $self = shift;

    my $result = $ACCOUNTS->changePassword($USER->getParam("password_old", 0, ''), $USER->getParam("password", 0, ''));
    if ($result->{'ok'}) {
        $self->notify('msg_allright', 'ok_password');
        return $self->back();
    }

    return $self->form('password') if ($result->{'error'} eq 'login');
    return $self->refused('password', $result);
}

=head2 B<[Public] error($error)>

    Chyby validace (pole klicu error_*): znovu zobrazi formular akce s kodem 400; chyby stoji
    u poli formulare. Neplatny tvar odkazu z e-mailu hlasi jako neplatny odkaz, neznamy formular
    vraci 404.

=cut

sub error {
    my ($self, $error) = @_;

    my %bad  = map { $_ => 1 } @{$error || []};
    my $func = $USER->getValue("func", undef, "default");
    my $form = (($func eq 'default') ? $self->wanted() : $func);

    return 404 if ($bad{'error_form'} or $form !~ $FORM_RE);
    return 404 if ($form eq 'register' and !$ACCOUNTS->conf('registration'));
    return $self->badLink($form, 'status' => 400) if ($bad{'error_token'} or $bad{'error_exist__token'});

    return $self->form($form, 'status' => 400);
}

=head2 B<[Public] samePassword($hodnota)>

    Validator pravidla rules pro parametr password2: vraci 1, kdyz se $hodnota rovna parametru
    password, jinak undef.

=cut

sub samePassword {
    my ($self, $value) = @_;

    my $password = $USER->getParam("password", 0, '');
    return ((defined($value) and !ref($value) and defined($password) and $value eq $password) ? 1 : undef);
}

=head2 B<[Private] wanted()>

    Vraci formular zadany parametrem form akce default; bez parametru 'login'.

=cut

sub wanted {
    my $self = shift;

    my $form = $USER->getParam("form", 0, '');
    return ((defined($form) and !ref($form) and length($form)) ? $form : 'login');
}

=head2 B<[Private] form($formular,%volby)>

    Zobrazi formular $formular (login, register, forgot, reset, confirm, password) podle stavu:
    prihlasenemu misto prihlaseni a registrace jeho ucet, neprihlasenemu misto zmeny hesla
    prihlaseni, pro neplatny odkaz z e-mailu (parametr token) zpravu. Registrace vraci 404,
    kdyz je vypnuta. %volby jdou do show().

=cut

sub form {
    my ($self, $form, %opt) = @_;

    my $account = $ACCOUNTS->current();

    if ($form eq 'register') {
        return 404 unless ($ACCOUNTS->conf('registration'));
        return $self->show(($account ? 'signed' : 'register'), %opt, 'account' => $account);
    }

    return $self->show('forgot', %opt) if ($form eq 'forgot');

    if ($form eq 'reset' or $form eq 'confirm') {
        my $token = $USER->getParam("token", 0, '');
        return $self->badLink($form, %opt) unless ($ACCOUNTS->checkToken($token, (($form eq 'reset') ? 'reset' : 'verify')));
        return $self->show($form, %opt, 'token' => $token);
    }

    if ($form eq 'password') {
        return $self->show('password', %opt, 'account' => $account) if ($account);
        $self->notify('msg_error', 'error_signin');
    }

    return $self->show(($account ? 'signed' : 'login'), %opt, 'account' => $account);
}

=head2 B<[Private] badLink($formular,%volby)>

    Odkaz z e-mailu neplati (neplatny, vyprsely, pouzity): ulozi zpravu a zobrazi zadost o novy
    odkaz (formular reset), nebo prihlaseni (formular confirm).

=cut

sub badLink {
    my ($self, $form, %opt) = @_;

    my $reset = (($form eq 'reset') ? 1 : 0);
    $self->notify('msg_error', ($reset ? 'error_link_reset' : 'error_link_confirm'));
    return $self->form(($reset ? 'forgot' : 'login'), %opt);
}

=head2 B<[Private] refused($formular,$vysledek)>

    Sluzba akci odmitla ($vysledek = { error => $duvod, retry_after => $sekundy }): vycerpany
    limit zobrazi formular s kodem 429, duvod patrici poli formulare jako jeho chybu; vypnuta
    registrace vraci 404, chyba uloziste 500.

=cut

sub refused {
    my ($self, $form, $result) = @_;

    my $why = (defined($result->{'error'}) ? $result->{'error'} : 'error');

    return 404 if ($why eq 'disabled');
    return $self->locked($form, $result->{'retry_after'}) if ($why eq 'locked');

    my $field = $FIELD_ERROR{$why};
    return 500 unless ($field);

    $USER->addFieldError(@{$field});
    return $self->form($form);
}

=head2 B<[Private] locked($formular,$sekund)>

    Vycerpany limit pokusu: zobrazi formular se zpravou a kodem 429; hlavicka Retry-After nese
    pocet sekund do konce okna limitu.

=cut

sub locked {
    my ($self, $form, $retry) = @_;

    $retry = 1 unless (defined($retry) and !ref($retry) and $retry =~ /\A[0-9]+\z/ and $retry > 0);
    $self->notify('msg_error', 'error_locked', 'minutes' => int(($retry + 59) / 60));

    return $self->form($form, 'status' => 429, 'retry_after' => $retry);
}

=head2 B<[Private] back()>

    Presmeruje na vychozi akci stranky (Post/Redirect/Get).

=cut

sub back {
    my $self = shift;

    $WEB->redirect($WEB->url(page => 'account', func => 'default'));
    return;
}

=head2 B<[Private] show($pohled,%volby)>

    Vytiskne stranku se sablonou Pages/account/<pohled>.html. %volby: status (stavovy kod),
    retry_after (hlavicka Retry-After), ostatni jsou promenne sablony (account, token). Stranka
    s odkazem z e-mailu (token) jde s hlavickou Referrer-Policy: no-referrer.

=cut

sub show {
    my ($self, $view, %opt) = @_;

    my $status = delete $opt{'status'};
    my $retry  = delete $opt{'retry_after'};
    my $list   = $self->bundles();
    my $rb     = $self->texts();
    my $ids    = $ACCOUNTS->identity();
    my $min    = $CONF->getValue("pwe", "password_min", 10);
    $min = 10 unless (defined($min) and !ref($min) and $min =~ /\A[0-9]+\z/ and $min > 0);

    # adresa stranky nese odkaz z e-mailu: prohlizec ji v hlavicce Referer nikam neposila
    my %head;
    $head{'Retry-After'}     = $retry        if ($retry);
    $head{'Referrer-Policy'} = 'no-referrer' if (defined($opt{'token'}));

    my %http;
    $http{'status'}  = $status if ($status);
    $http{'headers'} = \%head if (%head);

    $WEB->setIDP("account");
    $WEB->printHttpHeader(%http);
    $WEB->printHtmlHeader('title' => $self->text($rb, "account.title_$view"), 'rb_list' => [@{$list}]);
    $WEB->printHtmlLayout(
        'html_main'     => "Pages/account/main.html",
        'view'          => "Pages/account/$view.html",
        'registration'  => $ACCOUNTS->conf('registration'),
        'password_help' => $self->text($rb, 'account.password_help', 'min' => $min),
        'msg'           => {'error_password' => $self->text($rb, 'msg.error_password', 'min' => $min)},
        'identity_providers' => ($ids ? $ids->providers() : []),
        'identities'         => (($ids and $view eq 'signed') ? $ids->overview() : []),
        %opt,
        'rb_list' => [@{$list}],
    );
    return;
}

=head2 B<[Private] notify($seznam,$klic,%hodnoty)>

    Ulozi zpravu (messenger) s textem rb.msg.<klic>; $seznam je 'msg_allright' nebo 'msg_error'.
    Mista %{nazev} v textu nahradi hodnotami (prevedenymi pro HTML). Zprava se zobrazi pri
    nejblizsim vykresleni stranky a prezije presmerovani.

=cut

sub notify {
    my ($self, $list, $key, %vars) = @_;

    my %tmpl = ($list => [$key], 'rb_list' => $self->bundles());
    if (%vars) {
        my %safe = map { $_ => $VALIDATE->escape_html($vars{$_}) } keys %vars;
        $tmpl{'msg'} = {$key => $self->text($self->texts(), "msg.$key", %safe)};
    }

    $WEB->setMessenger("Pages/account/msg.html", %tmpl);
}

=head2 B<[Private] bundles()>

    Vraci odkaz na pole souboru s texty stranky v jazyce requestu: Pages/account/rb.tmpl
    a rb_<JAZYK>.tmpl, pokud existuje. Kazdy soubor se hleda zvlast - nejdrive ve webu, pak
    v enginu - takze web smi prepsat jen nektery z nich. Se sluzbou Identity jim predchazeji texty
    stranky identity (tlacitka sluzeb).

=cut

sub bundles {
    my $self = shift;

    my $lang = $USER->getValue("language", undef, undef);
    my @files;
    foreach my $page (($ACCOUNTS->identity() ? 'identity' : ()), 'account') {
        push(@files, "Pages/$page/rb.tmpl");
        next unless (defined($lang) and !ref($lang) and $lang =~ /\A[A-Za-z0-9_]{1,32}\z/);
        my $file = "Pages/$page/rb_" . $lang . ".tmpl";
        push(@files, $file) if (defined($CONF->resolveFile($file)));
    }

    return \@files;
}

=head2 B<[Private] texts()>

    Vraci hash textu stranky (rb.*) v jazyce requestu - stejne soubory a poradi jako v sablonach.

=cut

sub texts {
    my $self = shift;

    my %rb;
    $WEB->genTmpl(\'[% PROCESS templates/resource_bundle.tmpl %]', 'rb' => \%rb, 'rb_list' => $self->bundles());

    return \%rb;
}

=head2 B<[Private] text($texty,$klic,%hodnoty)>

    Vraci z hashe texts() text rb.<klic> (napr. 'account.title_login', 'msg.error_locked')
    a mista %{nazev} v nem nahradi hodnotami. Chybejici text vraci jako prazdny retezec.

=cut

sub text {
    my ($self, $value, $key, %vars) = @_;

    foreach my $part (split(/\./, $key)) {
        $value = ((ref($value) eq 'HASH') ? $value->{$part} : undef);
        last unless (defined($value));
    }
    return '' unless (defined($value) and !ref($value));

    $value =~ s/%\{([A-Za-z0-9_]+)\}/((defined($vars{$1}) and !ref($vars{$1})) ? $vars{$1} : "%{$1}")/ge;
    return $value;
}

1;
