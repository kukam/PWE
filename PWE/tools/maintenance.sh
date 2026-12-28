#!/bin/bash
# Rezim udrzby webu v pracovni kopii: zalozi nebo smaze soubor priznaku webapps/<web>/ramdisk/maintenance.
# Engine se na soubor pta pri kazdem requestu (restart neni potreba): stranky odpovidaji 503 se sablonou
# templates/Maintenance.html a hlavickou Retry-After, staticke soubory a health endpoint funguji dal.
#
#   PWE/tools/maintenance.sh <web> on [sekundy]     zapne udrzbu; sekundy = Retry-After (bez nich conf pwe.maintenance_retry)
#   PWE/tools/maintenance.sh <web> off              vypne udrzbu
#   PWE/tools/maintenance.sh <web> status           vypise stav (navratovy kod 0 = udrzba, 1 = bezny provoz)
#
#   make maintenance WEB=mujweb.web ARGS=on          make maintenance WEB=mujweb.web ARGS='on 900'
#
# Plati pro web s vychozim conf pwe.maintenance_file ("ramdisk/maintenance"). V nasazenem kontejneru se soubor
# zaklada stejne (cesta /PWE/webapps/<web>/ramdisk/maintenance); kazdy kontejner ma vlastni ramdisk - pro vic
# kontejneru najednou slouzi promenna PWE_CONF_pwe_maintenance=1 nebo soubor na spolecnem svazku.
set -e
# shellcheck disable=SC1007   # "CDPATH= cd": prazdny CDPATH jen pro tento prikaz (jinak cd vypisuje cil na stdout)
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"

USAGE="Pouziti: PWE/tools/maintenance.sh <web> on [sekundy] | off | status"
APP="${1:?$USAGE}"
CMD="${2:?$USAGE}"
SECONDS_ARG="${3:-}"
APP="${APP#webapps/}"
APP="${APP%/}"
[ -f "$ROOT/webapps/$APP/conf/web.conf" ] || { echo "Web webapps/$APP neexistuje (conf/web.conf)" >&2; exit 2; }

FLAG="$ROOT/webapps/$APP/ramdisk/maintenance"

case "$CMD" in
    on)
        if [ -n "$SECONDS_ARG" ] && ! [[ "$SECONDS_ARG" =~ ^[0-9]{1,6}$ ]]; then
            echo "Pocet sekund musi byt cele cislo (nejvys 6 cislic): $SECONDS_ARG" >&2
            exit 2
        fi
        mkdir -p "$ROOT/webapps/$APP/ramdisk"
        printf '%s\n' "$SECONDS_ARG" > "$FLAG"
        echo "[maintenance] $APP: udrzba ZAPNUTA (ramdisk/maintenance${SECONDS_ARG:+, Retry-After $SECONDS_ARG s})"
        ;;
    off)
        rm -f "$FLAG"
        echo "[maintenance] $APP: udrzba vypnuta"
        ;;
    status)
        if [ -e "$FLAG" ]; then
            echo "[maintenance] $APP: udrzba ZAPNUTA (ramdisk/maintenance)"
            exit 0
        fi
        echo "[maintenance] $APP: bezny provoz"
        exit 1
        ;;
    *)
        echo "$USAGE" >&2
        exit 2
        ;;
esac
