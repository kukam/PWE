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
 * Odkazy v sablonach generuje templates/href.tmpl:
 *   [% INCLUDE templates/href.tmpl href="$script_name?page=x&func=y" ajaxjson=1 %]   -> replaceHTML(...)
 *   [% INCLUDE templates/href.tmpl href="..." ajaxhtml=1 dst="$('#cil')" %]          -> replaceHTMLSimple(...)
 * Formulare: <script>$(function() { AjaxFormAppender($("#idformulare")); });</script>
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
 *   <a href="" onclick="replaceHTMLSimple('pwe.fcgi?page=x&func=y', $(this), $('#replacediv')); return false;">ajax</a>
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
 *   <a href="" onclick="replaceHTML('pwe.fcgi?page=x&func=y', $(this)); return false;">ajax</a>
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
                }
                $("#DATA_DUMPER").text(response);
            } else if (/^(?:text\/xml|application\/json)/i.test(contentType)) {
                var replace = (response && response.REPLACE) ? response.REPLACE : [];
                var removeMessenger = 1;
                var disable_scrollToMessenger = 0;
                for (var i = 0; i < replace.length; i++) {
                    $(document.getElementById(replace[i].ID)).html(replace[i].HTML);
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
 *   <form id="mujform" action="pwe.fcgi?page=x&func=form" method="POST">...</form>
 *   <script>$(function() { AjaxFormAppender($("#mujform")); });</script>
 *
 *   form - jQuery objekt formulare
 */

function AjaxFormAppender(form) {

    form.on("submit", function(event) {

        event.preventDefault();

        // tlacitko, kterym byl formular odeslan (pri odeslani klavesou Enter zadne byt nemusi)
        var btn = (event.originalEvent && event.originalEvent.submitter) ? $(event.originalEvent.submitter) : $(this).find("input[type=submit]:focus, button[type=submit]:focus");
        var btnName = btn.length ? btn.attr("name") : null;
        var btnValue = btn.length ? (btn.val() || "") : "";

        var action = $(this).attr("action") || window.location.href;
        var method = ($(this).attr("method") || "GET").toUpperCase();
        var enctype = $(this).attr("enctype");
        var token = pweIsLocalUrl(action) ? pweCsrfToken() : '';

        var data = null;
        var processData = true;
        var contentType = "application/x-www-form-urlencoded; charset=utf-8";

        if (enctype === "multipart/form-data") {
            data = new FormData(this);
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
            data = $(this).serialize();
            data += (data ? "&" : "") + "ajax_request=1";
            if (btnName) {
                data += "&" + encodeURIComponent(btnName) + "=" + encodeURIComponent(btnValue);
            }
            // formular GET posila data v adrese - token jde jen hlavickou
            if (token && method !== "GET" && !$(this).find('[name="csrf_token"]').length) {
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
            $(form)[0].reset();
        });
    });
}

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
