/* ajaxprogress.js - indikator prubehu AJAX requestu (pouziva pwe.js)
 *
 * Pres element, ze ktereho request vzesel (odkaz, formular), se polozi poloprusvitna vrstva
 * s animaci assets/images/ajax-loader.gif a volitelne s procenty prenosu. Vrstva se identifikuje
 * podle id elementu (<id>-progress), element proto musi mit atribut id.
 */

/*
 * Adresa adresare assets/ odvozena z adresy tohoto skriptu - plati i na strance s vnorenou adresou
 * (/clanek/abc) a pro web v podadresari.
 */

var pweAssetsUrl = (function() {
    var src = (document.currentScript && document.currentScript.src) ? document.currentScript.src.replace(/[?#].*$/, '') : '';
    var found = /^(.*\/)javascript\/[^\/]*$/.exec(src);
    return found ? found[1] : 'assets/';
})();

/*
 * addprogress(dst, process_status)
 *
 * Zapne nebo vypne indikator prubehu nad elementem dst.
 *
 *   dst            - jQuery element (musi mit id; bez nej se nic nestane)
 *   process_status - 'start' = polozit pres element vrstvu <id>-progress s ajax-loaderem
 *                    (stejna pozice a rozmery jako element), cokoliv jineho = vrstvu odstranit
 *
 * Vola getAjaxAppender v pwe.js: beforeSend -> 'start', success/chyba -> 'end'.
 */

function addprogress(dst, process_status) {

    if (!dst) {
        return;
    } else if(!dst.attr('id')) {
        return;
    }

    var id = dst.attr('id');

    if (process_status == 'start') {
        var percent = $('<span>').attr('id', id + '-percent_progress').css('color', 'black');
        var layer = $('<div>').attr('id', id + '-progress').append(
            $('<center>').append($('<img>').attr('src', pweAssetsUrl + 'images/ajax-loader.gif'), ' ', percent)
        );
        $("body").last().after(layer);
        var position = dst.offset();
        layer.offset({
            top: (position.top - 2),
            left: (position.left - 2)
        });
        layer.width(dst.width() + 4);
        layer.height(dst.height() + 4);
        layer.css("background-color", "white");
        layer.css("opacity", "0.85");
        layer.css("padding-top", (dst.height() / 2) + "px");
    } else {
        $(document.getElementById(id + '-progress')).remove();
    }
}

/*
 * addpercent_progress(dst, percent)
 *
 * Do bezici vrstvy indikatoru (<id>-percent_progress) zapise procenta prenosu; pri 100 %
 * zobrazi text "cekam na odpoved..." (podle lang atributu <html>: cs = cesky, jinak anglicky).
 * Vola AjaxFormAppender z udalosti progress XMLHttpRequestu (upload i download).
 *
 *   dst     - jQuery element s id (formular)
 *   percent - cele cislo 0-100
 */

function addpercent_progress(dst, percent) {

    if (!dst) {
        return;
    } else if(!dst.attr('id')) {
        return;
    }

    var id = dst.attr('id');

    var waiting = "waiting for response...";

    if (($('html').attr('lang') || '').match(/^cs/)) {
        waiting = 'čekám na odpověd...';
    }

    var target = $(document.getElementById(id + '-percent_progress'));
    if (percent == 100) {
        target.text(" " + waiting);
    } else {
        target.text(" (" + percent + "%) ");
    }
}
