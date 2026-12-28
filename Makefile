# PWE - jednotny vstup pro vyvoj. Engine, testy i stack bezi v kontejneru (image ghcr.io/kukam/pwe-*:<verze>, viz make images); hostitelskym Perlem (staci jadro) se jen spousteji skripty PWE/tools/*.pl, ktere si zbytek odbavi v kontejneru.
# Spoustej z korene repozitare. Engine je v adresari PWE/ (v kontejneru /PWE/PWE), weby ve webapps/<web>/.
#
#   make help
#   make test                      testy enginu (PWE/t/)         make compile   perl -c celeho enginu (PWE/)
#   make test-db [DB=mariadb|mysql|postgres] [ARGS='t/54-docs-web.t']   testy s docasnou databazi: weby s databazi sestavene z dokumentace bezi proti ni
#   make docs-web [WEB=ukazky.web] [ARGS='--no-verify']             sestavi web z prikladu v dokumentaci a overi ho (bez WEB vypise weby, ktere dokumentace obsahuje)
#   make new WEB=mujweb.web ARGS='--db mariadb --title "Muj web"'   kostra noveho webu ve webapps/
#   make module TYPE=page WEB=mujweb.web NAME=kontakt ARGS='--site Default --services UserAccount'
#   make check WEB=mujweb.web      kontrola webu (konvence, perl -c, smoke)
#   make cgi WEB=mujweb.web Q='page=kontakt&func=default'           jeden request v CGI rezimu
#   make smtp-test WEB=mujweb.web ARGS='--to vas@email.cz'          testovaci e-mail pres SMTP z conf (+ conf/local.env)
#   make passwd [ARGS='--cost 12']                                  zepta se na heslo a vypise jeho hash (bcrypt, jako $$USER->hashPassword)
#   make run WEB=mujweb.web [PROFILE=static|mariadb|mysql|postgres] [ARGS='-d']   docker compose up
#   make maintenance WEB=mujweb.web ARGS='on [sekundy]'|off|status   rezim udrzby: stranky odpovidaji 503 (soubor ramdisk/maintenance webu)
#   make restart / logs / down WEB=mujweb.web [PROFILE=...]
#   make images [ARGS='base debugger']   sestavi image do lokalniho Dockeru s tagy <verze> a latest: vsech 5 zavislostnich image, nebo jen vybrane cile
#                                  (base mariadb mysql postgres debugger); ARGS='--help' vypise volby
#   make images-check [ARGS='pwe-base pwe-mariadb']   kourove kontroly image v lokalnim Dockeru (PWE/tools/smoke-images.sh; bez ARGS vsech 5 image aktualniho
#                                  registru a tagu a image webu zalozeneho generatorem; ARGS=--no-web jen zavislostni image)
#   make k8s-image|k8s-template|k8s-deploy|k8s-status|k8s-test|k8s-logs|k8s-delete K8S=<nazev> [ARGS=...]
#                                  nasazeni webu do Kubernetes podle kubernetes/values-<nazev>.yml (PWE/tools/k8s.sh, navod kubernetes/README.md);
#                                  cluster jen pres KUBE_CONTEXT v kubernetes/local.env - aktualni kontext kubectl se nepouziva
#
# WEB: nazev webu (adresar ve webapps/) nebo cesta k nemu; cile, ktere s webem pracuji, ho vyzaduji (make check WEB=mujweb.web, nebo promenna prostredi) - vychozi web neni.
# Znak dolaru se v ARGS a Q pise zdvojene (make ho jinak rozvine); v ARGS uvnitr dvojitych uvozovek navic s lomitkem: ARGS='--title "Cena \$$5"', Q='page=x&cena=$$5'.
#
# Image: zavislostni image nesou jen knihovny (zadny kod enginu, zadny web) - engine i weby bezi z pracovni kopie. Nastroje (test, compile, check, cgi, module, smtp-test)
# bezi v ghcr.io/kukam/pwe-debugger:<verze>, stack (run) v pwe-<profil>:<verze>, profil static v pwe-base:<verze>; image webu (engine + web) stavi webapps/<web>/Dockerfile.
# <verze> = obsah PWE/VERSION (na gitu ani vetvi nezavisi), kazdy image ma navic tag latest. Zmena: PWE_IMAGE_TAG=<tag> (napr. latest), PWE_IMAGE_REGISTRY=ghcr.io/<fork>, PWE_TEST_IMAGE=<cele jmeno image nastroju>.
#
WEB     ?=
PROFILE ?=
Q       ?= page=default&func=default
TYPE    ?= page
K8S     ?=
TOOLS    = PWE/tools

# Cile, ktere pracuji s webem, potrebuji WEB; bez nej make skonci chybou jeste pred spustenim nastroje.
require-web = $(if $(strip $(WEB)),,$(error Zadej web: make $@ WEB=<nazev>.web))

.PHONY: help test test-db compile docs-web new module check cgi smtp-test passwd maintenance run restart logs down images images-check \
        k8s-image k8s-template k8s-deploy k8s-status k8s-test k8s-logs k8s-delete

help:
	@sed -n '2,30p' Makefile | sed 's/^# \{0,1\}//'

test:
	$(TOOLS)/run-tests.sh $(ARGS)

test-db:
	PWE_TEST_DB=$(or $(DB),mariadb) $(TOOLS)/run-tests.sh $(or $(ARGS),t/54-docs-web.t)

compile:
	$(TOOLS)/perl-compile.sh

docs-web:
	$(TOOLS)/docs-web.pl $(if $(strip $(WEB)),$(WEB),--list) $(ARGS)

new:
	$(require-web)
	$(TOOLS)/new-webapp.pl $(WEB) $(ARGS)

module:
	$(require-web)
	$(TOOLS)/new-module.pl $(TYPE) $(WEB) $(NAME) $(ARGS)

check:
	$(require-web)
	$(TOOLS)/check-webapp.pl $(WEB) $(ARGS)

cgi:
	$(require-web)
	$(TOOLS)/pwe-cgi.sh $(WEB) '$(Q)' $(ARGS)

smtp-test:
	$(require-web)
	$(TOOLS)/smtp-test.pl $(WEB) $(ARGS)

passwd:
	@$(TOOLS)/passwd.pl $(ARGS)

# "status" hlasi bezny provoz kodem 1 (pro skripty); pro make to chyba neni
maintenance:
	$(require-web)
	@$(TOOLS)/maintenance.sh $(WEB) $(ARGS) || { rc=$$?; [ "$(firstword $(ARGS))" = status ] && [ $$rc -eq 1 ] || exit $$rc; }

run:
	$(require-web)
	$(TOOLS)/run-webapp.sh $(WEB) $(PROFILE) up --remove-orphans $(ARGS)

restart:
	$(require-web)
	$(TOOLS)/run-webapp.sh $(WEB) $(PROFILE) restart fcgi

logs:
	$(require-web)
	$(TOOLS)/run-webapp.sh $(WEB) $(PROFILE) logs -f fcgi

down:
	$(require-web)
	$(TOOLS)/run-webapp.sh $(WEB) $(PROFILE) down $(ARGS)

images:
	$(TOOLS)/build-images.sh $(ARGS)

images-check:
	$(TOOLS)/smoke-images.sh $(ARGS)

# Nasazeni do Kubernetes: K8S = nazev nasazeni (kubernetes/values-<nazev>.yml), ARGS = dalsi argumenty
# (helm u template/deploy/delete, docker buildx build u image, kubectl logs u logs).
k8s-image k8s-template k8s-deploy k8s-status k8s-test k8s-logs k8s-delete:
	$(TOOLS)/k8s.sh $(patsubst k8s-%,%,$@) '$(K8S)' $(ARGS)
