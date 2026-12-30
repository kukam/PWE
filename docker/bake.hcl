# Zavislostni image PWE pro docker buildx bake. Neobsahuji kod enginu ani zadny web.
#
#   VERSION=$(cat VERSION) docker buildx bake -f docker/bake.hcl --load             # vsechny do lokalniho Dockeru
#   VERSION=$(cat VERSION) docker buildx bake -f docker/bake.hcl --load mariadb     # jen jeden cil
#
# Spousti se v koreni enginu. Kazdy image ma tag <VERSION>, a je-li LATEST=true, i tag latest.
# Publikuje je workflow .github/workflows/ci.yml pri vydani nove verze.
#
# Platformy se tu zamerne nenastavuji: vychozi je platforma stroje, CI je dodava parametrem
#   --set '*.platform=linux/amd64,linux/arm64'

# Registry, do kterych se image oznaci (carkou oddeleny seznam, napr. "ghcr.io/kukam,docker.io/kukam").
variable "REGISTRIES" {
  default = "ghcr.io/kukam"
}

# Verze enginu = obsah souboru VERSION (napr. 2.2.1). POVINNA: je to tag vsech image. Popisek verze
# image nenesou (kod enginu neobsahuji): jejich digest se meni jen se zavislostmi, ne s kazdym commitem.
variable "VERSION" {
  default = ""
  validation {
    condition     = VERSION != ""
    error_message = "Promenna VERSION je povinna: VERSION=$(cat VERSION) docker buildx bake -f docker/bake.hcl ..."
  }
  validation {
    condition     = VERSION == "" || can(regex("^[0-9]+[.][0-9]+[.][0-9]+$", VERSION))
    error_message = "Promenna VERSION nema tvar verze X.Y.Z (obsah VERSION)."
  }
}

# Pridat i tag latest?
variable "LATEST" {
  default = "true"
}

# Adresa repozitare pro popisek org.opencontainers.image.source (GitHub podle nej priradi image k repozitari).
variable "SOURCE" {
  default = "https://github.com/kukam/PWE"
}

# Vrati seznam <registr>/<image>:<tag> pro vsechny registry z REGISTRIES.
function "image_tags" {
  params = [image]
  result = flatten([
    for registry in split(",", REGISTRIES) : [
      for tag in (LATEST == "true" ? [VERSION, "latest"] : [VERSION]) : "${trimspace(registry)}/${image}:${tag}"
    ] if trimspace(registry) != ""
  ])
}

group "default" {
  targets = ["base", "mariadb", "mysql", "postgres", "debugger"]
}

# Spolecne nastaveni zavislostnich image (samo se nestavi).
target "_common" {
  context    = "."
  dockerfile = "docker/Dockerfile"
  args = {
    PWE_SOURCE = SOURCE
  }
}

# Behove knihovny enginu; zaklad image webu bez databaze.
target "base" {
  inherits = ["_common"]
  target   = "base"
  tags     = image_tags("pwe-base")
}

# base + ovladace MariaDB (DBD::mysql + DBD::MariaDB); zaklad image webu s MariaDB.
target "mariadb" {
  inherits = ["_common"]
  target   = "mariadb"
  tags     = image_tags("pwe-mariadb")
}

# base + ovladac MySQL (DBD::mysql); zaklad image webu s MySQL.
target "mysql" {
  inherits = ["_common"]
  target   = "mysql"
  tags     = image_tags("pwe-mysql")
}

# base + ovladac PostgreSQL (DBD::Pg); zaklad image webu s PostgreSQL.
target "postgres" {
  inherits = ["_common"]
  target   = "postgres"
  tags     = image_tags("pwe-postgres")
}

# Vyvojovy image: base + vsechny ovladace + ladici nastroje.
target "debugger" {
  inherits = ["_common"]
  target   = "debugger"
  tags     = image_tags("pwe-debugger")
}
