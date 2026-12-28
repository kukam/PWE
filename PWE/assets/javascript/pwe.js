/* pwe.js - klientska cast AJAX vrstvy enginu PWE
 *
 * Zavislosti (nacitat v tomto poradi, viz Sites/Default/layout_header.html):
 *   jquery.js            (jQuery 4)
 *   bootstrap.bundle.js  (Bootstrap 5.3)
 *   ajaxprogress.js      (addprogress, addpercent_progress - indikace prubehu requestu)
 *
 * Kazdy AJAX request posila parametr ajax_request=1; stranka na serveru podle nej pozna, ze ma
 * odpovedet AJAXem ($WEB->printHttpHeader(type => 'ajax') + $WEB->printAjaxLayout()) misto
 * cele HTML stranky. Odpoved je bud HTML fragment (replaceHTMLSimple), nebo JSON
 * {"REPLACE":[{"ID":"element","HTML":"..."}]} (replaceHTML, AjaxFormAppender), ktery se
 * rozkopiruje do elementu podle ID. Chybove stavy (400 a vyssi) vraci HTML chybove stranky,
 * z ktere se vyjme #messenger-body a zobrazi v #messenger.
 *
 * CSRF: ke kazdemu AJAX requestu na vlastni web se pridava token session - hlavicka X-CSRF-Token,
 * u formularu i pole csrf_token (do adresy odkazu se token nepise). Token se cte z
 * <meta name="csrf-token" content="..."> (vklada ho templates/meta.html), jinak ze skryteho
 * pole csrf_token na strance (templates/csrf.html).
 *
 * Stranka nepotrebuje zadny skript ani atribut onclick (politika CSP bez 'unsafe-inline') - chovani
 * se zapina atributy data-pwe-*, ktere obsluhuje tento soubor:
 *   data-pwe-ajax="json | html"   odkaz nebo tlacitko: replaceHTML / replaceHTMLSimple s adresou
 *                                 z data-pwe-href (jinak href); data-pwe-src = selektor prvku
 *                                 s indikatorem prubehu, data-pwe-dst = selektor cile odpovedi
 *                                 ("none" = zadny prvek, bez atributu prvek sam)
 *   data-pwe-ajaxform             formular odesilany AJAXem (jako AjaxFormAppender)
 *   data-pwe-confirm="text"       dotaz pred kliknutim na prvek nebo pred odeslanim formulare
 *   data-pwe-autosubmit           pole, jehoz zmena odesle formular
 * Po vlozeni odpovedi do prvku se na nem vyvola udalost "pwe:content" (probubla na dokument).
 *
 * Odkazy v sablonach generuje templates/href.tmpl:
 *   [% INCLUDE templates/href.tmpl href="$script_name?page=x&func=y" ajaxjson=1 %]   -> replaceHTML(...)
 *   [% INCLUDE templates/href.tmpl href="..." ajaxhtml=1 dst="#cil" %]               -> replaceHTMLSimple(...)
 * Formulare: <form id="idformulare" data-pwe-ajaxform ...>
 *
 * Nastaveni requestu se predava primo do $.ajax() - globalni nastaveni jQuery (ajaxSetup) se nemeni,
 * aby data jednoho formulare nezustala vychozi hodnotou pro dalsi requesty.
 */

/*
 * pweCsrfToken()
 *
 * Vrati CSRF token session: obsah <meta name="csrf-token">, jinak hodnotu prvniho pole
 * csrf_token na strance, jinak prazdny retezec.
 */

function pweCsrfToken() {
    var token = $('meta[name="csrf-token"]').attr('content');
    if (!token) {
        token = $('input[name="csrf_token"]').first().val();
    }
    return token || '';
}

/*
 * pweIsLocalUrl(url)
 *
 * Vraci true, kdyz adresa vede na tento web (relativni adresa nebo stejny puvod). Token se
 * nikdy neposila na cizi adresu.
 */

function pweIsLocalUrl(url) {
    if (typeof url !== 'string') {
        return false;
    }
    try {
        return new URL(url, window.location.href).origin === window.location.origin;
    } catch (e) {
        return false;
    }
}

/*
 * pweAjaxUrl(url)
 *
 * Doplni k adrese AJAX odkazu parametr ajax_request=1. CSRF token se do adresy nepridava
 * (adresy konci v logu serveru a v historii) - odkazy ho posilaji jen hlavickou X-CSRF-Token.
 */

function pweAjaxUrl(url) {
    return url + (url.indexOf('?') != -1 ? '&' : '?') + 'ajax_request=1';
}

/*
 * pweAjaxHeaders(url)
 *
 * Hlavicky AJAX requestu: X-CSRF-Token pro vlastni web, jinak nic.
 */

function pweAjaxHeaders(url) {
    var token = pweCsrfToken();
    if (token && pweIsLocalUrl(url)) {
        return { 'X-CSRF-Token': token };
    }
    return {};
}

/*
 * replaceHTMLSimple(url, src, dst)
 *
 * Jednoduchy AJAX s HTML backendem: stahne url (GET, prida ajax_request=1) a vysledne HTML
 * vlozi do elementu dst. Server odpovida fragmentem HTML (napr. $WEB->genTmpl(...)).
 *
 *   url - adresa stranky/akce, napr. "pwe.fcgi?page=ajaxExamples&func=replaceHTMLSimple"
 *   src - jQuery element, na kterem se zobrazi indikator prubehu (typicky $(this) = kliknuty odkaz)
 *   dst - jQuery element, do ktereho se vlozi odpoved
 *
 *   <a href="" data-pwe-href="pwe.fcgi?page=x&func=y" data-pwe-ajax="html" data-pwe-dst="#replacediv">ajax</a>
 *   <div id="replacediv"></div>
 */

function replaceHTMLSimple(url,src,dst) {

    $.ajax($.extend(getAjaxAppender(src,dst), {
        url: pweAjaxUrl(url),
        headers: pweAjaxHeaders(url),
        global: false,
        type: "GET",
        dataType: "html"
    }));
}

/*
 * replaceHTML(url, src, dst)
 *
 * AJAX s JSON backendem s pevnou strukturou: stahne url (GET, prida ajax_request=1) a ocekava
 * JSON {"REPLACE":[{"ID":"idelementu","HTML":"..."}, ...]} - kazdy prvek nahradi obsah elementu
 * s danym ID. Server ho vytvori pres $WEB->printAjaxLayout(ajax_id => [...], ajax_tmpl => [...]).
 * Polozka s ID "messenger" je flash zprava; pokud v odpovedi chybi, #messenger se vyprazdni.
 *
 *   url - adresa stranky/akce
 *   src - jQuery element s indikatorem prubehu (typicky $(this))
 *   dst - nepouziva se (cile urcuje JSON), ponechano kvuli stejne signature jako replaceHTMLSimple
 *
 *   <a href="" data-pwe-href="pwe.fcgi?page=x&func=y" data-pwe-ajax="json">ajax</a>
 *   <div id="messenger"></div>
 *   <div id="replacediv2"></div>
 */

function replaceHTML(url,src,dst) {

    $.ajax($.extend(getAjaxAppender(src,dst), {
        url: pweAjaxUrl(url),
        headers: pweAjaxHeaders(url),
        global: false,
        type: "GET",
        dataType: "json"
    }));
}

/*
 * getAjaxAppender(src, dst)
 *
 * Vrati objekt s obsluhou udalosti pro $.ajax() spolecny vsem AJAX volanim enginu (pouzivaji ho
 * replaceHTMLSimple, replaceHTML i AjaxFormAppender; url/type/data si kazde volani doplni samo).
 * Obsahuje:
 *
 *   beforeSend  - zapne indikator prubehu nad elementem src (addprogress)
 *   error       - pro spadle spojeni (stav 0) a kazdy chybovy stav HTTP (400, 401, 403, 404, 405,
 *                 413, 429, 500, 503, ...) vypne indikator, z HTML chybove stranky serveru vyjme
 *                 #messenger-body, zobrazi ho v #messenger, odroluje na nej a do #DATA_DUMPER
 *                 (DataDump modal ve vyvoji) zapise kod chyby
 *   complete    - pokud server poslal hlavicku AjaxRedirect (printHttpHeader type ajax_redirect,
 *                 $WEB->redirect), presmeruje prohlizec na danou adresu
 *   success     - vypne indikator; odpoved text/html vlozi cela do dst, odpoved JSON (Content-Type
 *                 text/xml z puvodni hlavicky ajax, nebo application/json) projde pole REPLACE
 *                 a nahradi obsah elementu podle ID; bez polozky "messenger" se #messenger vyprazdni,
 *                 s polozkou se na nej odroluje, pokud sablona neobsahuje
 *                 <span id="disablescrolltomessenger"> (parametr disable_scrolltomessenger v setMessenger)
 *
 *   src - jQuery element pro indikator prubehu (musi mit atribut id, jinak se indikator nezobrazi)
 *   dst - jQuery element pro HTML odpoved
 */

function getAjaxAppender(src,dst) {

    return {
        error: function(xmlHttp, status, error) {
            addprogress(src, 'end');
            if (xmlHttp.getResponseHeader && xmlHttp.getResponseHeader('AjaxRedirect')) {
                return;
            }
            if (xmlHttp.status >= 200 && xmlHttp.status < 300) {
                // odpoved prisla, jen neni v ocekavanem formatu (napr. HTML misto JSON)
                $("#DATA_DUMPER").text("Unexpected response: " + status);
                return;
            }
            scrollToMessenger();
            if (!xmlHttp.status) {
                $('#messenger').text("Broken Pipe error");
                $("#DATA_DUMPER").text("Broken Pipe error");
                return;
            }
            var body = $('<div>').append($.parseHTML(xmlHttp.responseText || '')).find('#messenger-body');
            if (body.length) {
                $('#messenger').html(body);
            } else {
                $('#messenger').text("Error " + xmlHttp.status);
            }
            $("#DATA_DUMPER").text("Error code: " + xmlHttp.status);
        },
        beforeSend: function(xmlHttp, settings) {
            addprogress(src, 'start');
        },
        complete: function(xmlHttp, status) {
            if (xmlHttp.getResponseHeader('AjaxRedirect')) {
                window.location.href = xmlHttp.getResponseHeader('AjaxRedirect');
            }
        },
        success: function(response, status, xmlHttp) {
            addprogress(src, 'end');
            var contentType = xmlHttp.getResponseHeader('Content-Type') || '';
            if (/^text\/html/i.test(contentType)) {
                if (dst && dst.html) {
                    dst.html(response);
                    pweContentChanged(dst);
                }
                $("#DATA_DUMPER").text(response);
            } else if (/^(?:text\/xml|application\/json)/i.test(contentType)) {
                var replace = (response && response.REPLACE) ? response.REPLACE : [];
                var removeMessenger = 1;
                var disable_scrollToMessenger = 0;
                for (var i = 0; i < replace.length; i++) {
                    pweContentChanged($(document.getElementById(replace[i].ID)).html(replace[i].HTML));
                    if (replace[i].ID == "messenger") {
                        removeMessenger = 0;
                        // <span id="disablescrolltomessenger"> v messengeru = neodrolovavat (setMessenger(..., disable_scrolltomessenger => 1))
                        if ($('<div>').append($.parseHTML(replace[i].HTML || '')).find('#disablescrolltomessenger').length) {
                            disable_scrollToMessenger = 1;
                        }
                    }
                }
                if (removeMessenger) {
                    $('#messenger').html('');
                } else if (!disable_scrollToMessenger) {
                    scrollToMessenger();
                }
                $("#DATA_DUMPER").text(JSON.stringify(response));
            }
        }
    };
}

/*
 * AjaxFormAppender(form)
 *
 * Prepne formular na odesilani AJAXem: po odeslani (submit) posbira data, prida ajax_request=1,
 * CSRF token (pokud ho formular sam nenese) a jmeno+hodnotu tlacitka, kterym byl odeslan, odesle
 * je na action formulare a odpoved zpracuje stejne jako replaceHTML (JSON REPLACE; chyby validace
 * 400 -> messenger). Pri uspechu formular vynuluje; na #messenger odroluje jen success handler
 * z getAjaxAppender, tj. jen kdyz odpoved obsahuje polozku messenger bez #disablescrolltomessenger
 * (setMessenger(..., disable_scrolltomessenger => 1) stranku neodroluje - napr. "pridano do kosiku"
 * u karty dole na strance). Behem uploadu zobrazuje procenta (addpercent_progress).
 *
 * Podle enctype formulare:
 *   multipart/form-data               - FormData (upload souboru), vzdy POST; hlavicku Content-Type
 *                                       s hranici casti doplni prohlizec
 *   text/plain                        - serializovana data, hlavicka text/plain
 *   (vychozi) x-www-form-urlencoded   - serializovana data
 *
 * Formular musi mit atribut id (indikator prubehu) a POST formulare musi posilat page a func
 * ve skrytych polich (CGI na POST ignoruje query string). Pouziti:
 *
 *   <form id="mujform" action="pwe.fcgi?page=x&func=form" method="POST" data-pwe-ajaxform>...</form>
 *
 * Formular s atributem data-pwe-ajaxform se prepne sam (i kdyz ho do stranky vlozi az odpoved AJAXu);
 * volani AjaxFormAppender($("#mujform")) je potreba jen pro formular bez atributu.
 *
 *   form - jQuery objekt formulare
 */

function AjaxFormAppender(form) {

    form.on("submit", function(event) {
        event.preventDefault();
        pweAjaxSubmit($(this), event);
    });
}

/*
 * pweAjaxSubmit(form, event)
 *
 * Odesle formular AJAXem (viz AjaxFormAppender) a odpoved zpracuje jako replaceHTML.
 *
 *   form  - jQuery objekt jednoho formulare
 *   event - udalost submit (podle ni se pozna tlacitko, kterym byl formular odeslan)
 */

function pweAjaxSubmit(form, event) {

    var node = form[0];

    // tlacitko, kterym byl formular odeslan (pri odeslani klavesou Enter zadne byt nemusi)
    var btn = (event && event.originalEvent && event.originalEvent.submitter) ? $(event.originalEvent.submitter) : form.find("input[type=submit]:focus, button[type=submit]:focus");
    var btnName = btn.length ? btn.attr("name") : null;
    var btnValue = btn.length ? (btn.val() || "") : "";

    var action = form.attr("action") || window.location.href;
    var method = (form.attr("method") || "GET").toUpperCase();
    var enctype = form.attr("enctype");
    var token = pweIsLocalUrl(action) ? pweCsrfToken() : '';

    var data = null;
    var processData = true;
    var contentType = "application/x-www-form-urlencoded; charset=utf-8";

    if (enctype === "multipart/form-data") {
        data = new FormData(node);
        data.append("ajax_request", 1);
        if (btnName) {
            data.append(btnName, btnValue);
        }
        if (token && !data.has("csrf_token")) {
            data.append("csrf_token", token);
        }
        method = "POST";
        processData = false;
        contentType = false;
    } else {
        data = form.serialize();
        data += (data ? "&" : "") + "ajax_request=1";
        if (btnName) {
            data += "&" + encodeURIComponent(btnName) + "=" + encodeURIComponent(btnValue);
        }
        // formular GET posila data v adrese - token jde jen hlavickou
        if (token && method !== "GET" && !form.find('[name="csrf_token"]').length) {
            data += "&csrf_token=" + encodeURIComponent(token);
        }
        if (enctype === "text/plain") {
            contentType = "text/plain; charset=utf-8";
        }
    }

    $.ajax($.extend(getAjaxAppender(form,form), {
        url: action,
        headers: pweAjaxHeaders(action),
        global: false,
        type: method,
        data: data,
        dataType: "json",
        processData: processData,
        contentType: contentType,
        xhr: function() {
            var xhr = new window.XMLHttpRequest();
            //Upload progress
            xhr.upload.addEventListener("progress", function(evt) {
                if (evt.lengthComputable) {
                    addpercent_progress(form, ((evt.loaded / evt.total) * 100).toFixed(0));
                }
            }, false);
            //Download progress
            xhr.addEventListener("progress", function(evt) {
                if (evt.lengthComputable) {
                    addpercent_progress(form, ((evt.loaded / evt.total) * 100).toFixed(0));
                }
            }, false);
            return xhr;
        }
    })).done(function(response, status, xmlHttp) {
        // scroll ridi success handler podle messengeru v odpovedi (disable_scrolltomessenger)
        node.reset();
    });
}

/*
 * pweTarget(el, name)
 *
 * Prvek, na ktery ukazuje atribut data-pwe-src / data-pwe-dst prvku el: bez atributu prvek sam,
 * "none" (nebo prazdna hodnota) zadny prvek (null), jinak prvky stranky podle selektoru CSS.
 * Hodnota se bere jen jako selektor - HTML se z ni nikdy nevytvari.
 */

function pweTarget(el, name) {
    var value = el.attr(name);
    if (value === undefined) {
        return el;
    }
    if (value === '' || value === 'none') {
        return null;
    }
    try {
        return $(document).find(value);
    } catch (e) {
        return null;
    }
}

/*
 * pweContentChanged(el)
 *
 * Na prvcich, do kterych se vlozila odpoved AJAXu, vyvola udalost "pwe:content" (probubla na
 * dokument). Web na ni navesi inicializaci vlastnich prvku misto skriptu uvnitr odpovedi:
 *
 *   document.addEventListener('pwe:content', function (e) { mujWidget(e.target); });
 */

function pweContentChanged(el) {
    if (!el || !el.each || typeof window.CustomEvent !== 'function') {
        return;
    }
    el.each(function() {
        this.dispatchEvent(new CustomEvent('pwe:content', { bubbles: true }));
    });
}

/*
 * Obsluha atributu data-pwe-* (viz hlavicka souboru). Dotaz data-pwe-confirm bezi ve fazi
 * zachyceni: po odmitnuti se udalost k dalsi obsluze (AJAX odkaz, odeslani formulare) nedostane.
 */

(function() {
    function refused(node) {
        var text = node.getAttribute('data-pwe-confirm');
        return (text && !window.confirm(text)) ? true : false;
    }

    function stop(event) {
        event.preventDefault();
        event.stopImmediatePropagation();
    }

    document.addEventListener('click', function(event) {
        var node = (event.target && event.target.closest) ? event.target.closest('[data-pwe-confirm]') : null;
        if (node && node.tagName !== 'FORM' && refused(node)) {
            stop(event);
        }
    }, true);

    document.addEventListener('submit', function(event) {
        var form = event.target;
        if (form && form.hasAttribute && form.hasAttribute('data-pwe-confirm') && refused(form)) {
            stop(event);
        }
    }, true);

    $(document).on('click', '[data-pwe-ajax]', function(event) {
        var el = $(this);
        var url = el.attr('data-pwe-href') || el.attr('href');
        event.preventDefault();
        if (!url) {
            return;
        }
        if (el.attr('data-pwe-ajax') === 'html') {
            replaceHTMLSimple(url, pweTarget(el, 'data-pwe-src'), pweTarget(el, 'data-pwe-dst'));
        } else {
            replaceHTML(url, pweTarget(el, 'data-pwe-src'));
        }
    });

    // formular, ktery uz obslouzil AjaxFormAppender, ma vychozi akci zrusenou
    $(document).on('submit', 'form[data-pwe-ajaxform]', function(event) {
        if (event.isDefaultPrevented()) {
            return;
        }
        event.preventDefault();
        pweAjaxSubmit($(this), event);
    });

    $(document).on('change', '[data-pwe-autosubmit]', function() {
        var form = this.form;
        if (!form) {
            return;
        }
        if (typeof form.requestSubmit === 'function') {
            form.requestSubmit();
        } else {
            form.submit();
        }
    });
})();

/*
 * scrollToMessenger()
 *
 * Plynule odroluje stranku na element #messenger (flash zprava), aby uzivatel videl vysledek
 * AJAX akce. Pokud #messenger na strance neni, nic nedela.
 */

function scrollToMessenger() {
    var messenger = $("#messenger");
    if (!messenger.length) {
        return;
    }
    $('html,body').animate({
        scrollTop: (messenger.offset().top - 10)
    }, 'slow');
}

/*
 * pweConsent - souhlas s cookies
 *
 * Pracuje s listou z templates/cookie_consent.html (#pwe-consent), ktera nese nastaveni ze sekce
 * consent konfigurace v atributech data-*. Volba se uklada do cookie ve tvaru
 * "v<verze>:<kategorie>.<kategorie>" (stejny tvar cte server: $WEB->hasConsent, promenna consent).
 *
 *   pweConsent.get()              -> { decided: true, version: 1, analytics: true, marketing: false }
 *   pweConsent.has('analytics')   -> true / false ('necessary' je true vzdy)
 *   pweConsent.set(['analytics']) -> ulozi volbu; take set({analytics: true}), set(true) = vse, set(false) = nic
 *   pweConsent.open()             -> zobrazi listu s podrobnym vyberem
 *
 * Po ulozeni volby se na dokumentu vyvola udalost "pwe:consent" (stav je v event.detail) a spusti se
 * skripty odlozene do souhlasu: <script type="text/plain" data-pwe-consent="analytics" src="..."></script>.
 * Ovladaci prvky: data-pwe-consent-action="all | necessary | settings | save | open".
 */

var pweConsent = (function() {
    var NAME = /^[a-z][a-z0-9_]{0,31}$/;

    function config() {
        var box = $('#pwe-consent');
        if (!box.length) {
            return null;
        }
        return {
            cookie: box.attr('data-cookie') || 'pwe_consent',
            days: parseInt(box.attr('data-days'), 10) || 180,
            version: parseInt(box.attr('data-version'), 10) || 1,
            path: box.attr('data-path') || '/',
            categories: (box.attr('data-categories') || '').split(' ').filter(function(name) {
                return NAME.test(name) && name !== 'decided' && name !== 'version';
            })
        };
    }

    function read(cfg) {
        var state = { decided: false, version: cfg ? cfg.version : 0 };
        if (!cfg) {
            return state;
        }
        $.each(cfg.categories, function(i, name) {
            state[name] = false;
        });
        var cookies = document.cookie ? document.cookie.split(/;\s*/) : [];
        for (var i = 0; i < cookies.length; i++) {
            var at = cookies[i].indexOf('=');
            if (at < 0 || cookies[i].substring(0, at) !== cfg.cookie) {
                continue;
            }
            var value = /^v([0-9]{1,6}):([a-z0-9_.]*)$/.exec(cookies[i].substring(at + 1));
            if (value && parseInt(value[1], 10) === cfg.version) {
                var allowed = value[2].split('.');
                state.decided = true;
                $.each(cfg.categories, function(j, name) {
                    state[name] = (allowed.indexOf(name) !== -1);
                });
            }
            break;
        }
        return state;
    }

    // Souhlas s kategorii: jen s tou, kterou web nabizi (ne jiny klic stavu ani zdedena vlastnost objektu).
    function granted(cfg, state, name) {
        if (name === 'necessary') {
            return true;
        }
        return !!cfg && cfg.categories.indexOf(name) !== -1 && state[name] === true;
    }

    // Spusti skripty odlozene do souhlasu s kategorii, kterou stav povoluje.
    function activate(cfg, state) {
        $('script[type="text/plain"][data-pwe-consent]').each(function() {
            if (!granted(cfg, state, this.getAttribute('data-pwe-consent'))) {
                return;
            }
            var script = document.createElement('script');
            for (var i = 0; i < this.attributes.length; i++) {
                var attr = this.attributes[i];
                if (attr.name !== 'type' && attr.name !== 'data-pwe-consent') {
                    script.setAttribute(attr.name, attr.value);
                }
            }
            if (!this.src) {
                script.text = this.text;
            }
            this.parentNode.replaceChild(script, this);
        });
    }

    function get() {
        return read(config());
    }

    function has(name) {
        var cfg = config();
        return granted(cfg, read(cfg), name);
    }

    function set(choice) {
        var cfg = config();
        if (!cfg) {
            return null;
        }
        var allowed = $.grep(cfg.categories, function(name) {
            if (choice === true || choice === false) {
                return choice;
            }
            return Array.isArray(choice) ? (choice.indexOf(name) !== -1) : !!(choice && choice[name] === true);
        });
        document.cookie = cfg.cookie + '=v' + cfg.version + ':' + allowed.join('.') +
            '; Max-Age=' + (cfg.days * 86400) + '; Path=' + cfg.path + '; SameSite=Lax' +
            (window.location.protocol === 'https:' ? '; Secure' : '');
        $('#pwe-consent').prop('hidden', true);

        var state = read(cfg);
        activate(cfg, state);
        document.dispatchEvent(new CustomEvent('pwe:consent', { detail: state }));
        return state;
    }

    function detail(show) {
        $('#pwe-consent-detail').prop('hidden', !show);
        $('#pwe-consent [data-pwe-consent-action="save"]').prop('hidden', !show);
        $('#pwe-consent [data-pwe-consent-action="settings"]').attr('aria-expanded', show ? 'true' : 'false');
    }

    function open() {
        var state = get();
        $('#pwe-consent [data-pwe-consent-category]').each(function() {
            this.checked = (state[this.getAttribute('data-pwe-consent-category')] === true);
        });
        detail(true);
        $('#pwe-consent').prop('hidden', false);
    }

    $(function() {
        $(document).on('click', '[data-pwe-consent-action]', function(event) {
            var action = this.getAttribute('data-pwe-consent-action');
            event.preventDefault();
            if (action === 'all') {
                set(true);
            } else if (action === 'necessary') {
                set(false);
            } else if (action === 'settings') {
                detail($('#pwe-consent-detail').prop('hidden'));
            } else if (action === 'save') {
                set($('#pwe-consent [data-pwe-consent-category]:checked').map(function() {
                    return this.getAttribute('data-pwe-consent-category');
                }).get());
            } else if (action === 'open') {
                open();
            }
        });

        var cfg = config();
        if (!cfg || !cfg.categories.length) {
            return;
        }
        var state = read(cfg);
        if (state.decided) {
            activate(cfg, state);
        } else {
            $('#pwe-consent').prop('hidden', false);
        }
    });

    return { get: get, has: has, set: set, open: open };
})();
