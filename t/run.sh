#!/bin/bash
# Spusti testy enginu v kontejneru se vsemi zavislostmi (na hostiteli staci Docker).
#
#   t/run.sh                                   vsechny testy
#   t/run.sh t/03-validate.t t/05-web.t        jen vybrane testy
#   PWE_TEST_DB=mariadb t/run.sh t/54-docs-web.t     weby z dokumentace nad docasnou databazi (mariadb | mysql | postgres)
#
# Image: PWE_TEST_IMAGE, vychozi ghcr.io/kukam/pwe-debugger:<obsah VERSION>. Kdyz neni v registru, sestavi se:
#   VERSION=$(cat VERSION) docker buildx bake -f docker/bake.hcl --load debugger
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
IMAGE="${PWE_TEST_IMAGE:-ghcr.io/kukam/pwe-debugger:$(cat VERSION)}"
[ $# -gt 0 ] || set -- -r t
# Jmeno podle cesty pracovni kopie: testy sdileji docasna data, druhy soubezny beh proto Docker odmitne.
NAME="pwe-test-$(printf '%s' "$ROOT" | cksum | cut -d' ' -f1)"
RUN=()

if [ -n "${PWE_TEST_DB:-}" ]; then
    case "$PWE_TEST_DB" in
        mariadb)
            DB_ENV=(-e MARIADB_USER=pwe -e MARIADB_PASSWORD=pwe -e MARIADB_DATABASE=pwe -e MARIADB_ROOT_PASSWORD=pwe)
            DB_DATA=/var/lib/mysql
            DB_SQL='mariadb -h127.0.0.1 -uroot -ppwe -e "CREATE DATABASE pwe$0; GRANT ALL ON pwe$0.* TO pwe@\"%\""' ;;
        mysql)
            DB_ENV=(-e MYSQL_USER=pwe -e MYSQL_PASSWORD=pwe -e MYSQL_DATABASE=pwe -e MYSQL_ROOT_PASSWORD=pwe)
            DB_DATA=/var/lib/mysql
            DB_SQL='mysql -h127.0.0.1 -uroot -ppwe -e "CREATE DATABASE pwe$0; GRANT ALL ON pwe$0.* TO pwe@\"%\""' ;;
        postgres)
            DB_ENV=(-e POSTGRES_USER=pwe -e POSTGRES_PASSWORD=pwe -e POSTGRES_DB=pwe -e PGPASSWORD=pwe)
            DB_DATA=/var/lib/postgresql
            DB_SQL='psql -h 127.0.0.1 -U pwe -d pwe -q -c "CREATE DATABASE pwe$0"' ;;
        *) echo "PWE_TEST_DB='$PWE_TEST_DB' neni mariadb, mysql ani postgres" >&2; exit 2 ;;
    esac
    trap 'docker rm -f -v "$NAME-db" >/dev/null 2>&1 || true; docker network rm "$NAME" >/dev/null 2>&1 || true' EXIT
    docker network create "$NAME" >/dev/null
    docker run -d --name "$NAME-db" --network "$NAME" --network-alias db --tmpfs "$DB_DATA" "${DB_ENV[@]}" "$PWE_TEST_DB:latest" >/dev/null
    # databaze pwe1..pwe9, jedna pro kazdy web z dokumentace; prvni prikaz zaroven ceka na start serveru
    for n in 1 2 3 4 5 6 7 8 9; do
        i=0
        until docker exec "$NAME-db" sh -c "$DB_SQL" "$n" >/dev/null 2>&1; do
            i=$((i + 1))
            [ "$i" -lt 120 ] || { echo "databaze $PWE_TEST_DB nenabehla" >&2; docker logs --tail 20 "$NAME-db" >&2; exit 2; }
            sleep 1
        done
    done
    RUN=(--network "$NAME" -e "PWE_TEST_DOCS_DB=$PWE_TEST_DB:db")
fi

# promenne enginu zapecene v image by zmenily vysledek testu
docker run --rm --init --name "$NAME" --entrypoint bash ${RUN[@]+"${RUN[@]}"} -v "$ROOT":/PWE -w /PWE "$IMAGE" -c '
    unset FCGI_SOCKET_PATH PWE_PROFILE ${!PWE_CONF_@}
    exec prove -I/PWE -I/PWE/t/lib "$@"' -- "$@"
