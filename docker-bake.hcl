# Definice vsech image PWE pro docker buildx bake.
#
#   PWE/tools/build-images.sh [--push] [cil...]     # bezny zpusob: doplni VERSION (obsah PWE/VERSION)
#   VERSION="$(cat PWE/VERSION)" docker buildx bake -f docker-bake.hcl --print   # vypise vysledne cile a tagy, nic nestavi
#   VERSION="$(cat PWE/VERSION)" docker buildx bake -f docker-bake.hcl --load    # sestavi a nacte do lokalniho Dockeru
#
# Spoustet z korene repozitare (kontext buildu "." je relativni k aktualnimu adresari).
#
# Cile a image (5) - zavislostni image = stage v PWE/docker/Dockerfile; jen knihovny, zadny kod enginu
# a zadny web:
#     base      -> pwe-base        behove knihovny enginu
#     mariadb   -> pwe-mariadb     base + DBD::mysql + DBD::MariaDB
#     mysql     -> pwe-mysql       base + DBD::mysql
#     postgres  -> pwe-postgres    base + DBD::Pg
#     debugger  -> pwe-debugger    base + vsechny ovladace + ladici nastroje
# Image webu tu nejsou: stavi je Dockerfile webu (webapps/<web>/Dockerfile, sablona PWE/tools/new-webapp.pl)
# nad zavislostnim image.
#
# Tagy: kazdy z 5 image ma prave dva - verzi enginu a latest:
#   <registr>/<image>:<VERSION>      <registr>/<image>:latest
# Tagy podle vetve gitu neexistuji: ktera vetev smi publikovat, rozhoduje pipeline
# (.github/workflows/images.yml), ne jmeno tagu.
#
# Platformy se tu zamerne nenastavuji: vychozi je platforma stroje, CI je dodava parametrem
#   --set '*.platform=linux/amd64,linux/arm64'

# Registry, do kterych se image oznaci (carkou oddeleny seznam, napr. "ghcr.io/kukam,docker.io/kukam").
variable "REGISTRIES" {
  default = "ghcr.io/kukam"
}

# Verze enginu = obsah souboru PWE/VERSION (napr. 2.2.1). POVINNA: je to tag vsech image. Popisek verze
# image nenesou (kod enginu neobsahuji): jejich digest se meni jen se zavislostmi, ne s kazdym commitem.
variable "VERSION" {
  default = ""
  validation {
    condition     = VERSION != ""
    error_message = "Promenna VERSION je povinna (obsah PWE/VERSION): VERSION=\"$(cat PWE/VERSION)\" docker buildx bake ..., nebo PWE/tools/build-images.sh."
  }
  validation {
    condition     = VERSION == "" || can(regex("^[0-9]+[.][0-9]+[.][0-9]+$", VERSION))
    error_message = "Promenna VERSION nema tvar verze X.Y.Z (obsah PWE/VERSION)."
  }
}

# Adresa repozitare pro popisek org.opencontainers.image.source (GitHub podle nej priradi image k repozitari).
variable "SOURCE" {
  default = "https://github.com/kukam/PWE"
}

# Vrati seznam <registr>/<image>:<tag> pro vsechny registry z REGISTRIES a oba tagy image (verze, latest).
function "image_tags" {
  params = [image]
  result = flatten([
    for registry in split(",", REGISTRIES) : [
      for tag in [VERSION, "latest"] : "${trimspace(registry)}/${image}:${tag}"
    ] if trimspace(registry) != ""
  ])
}

group "default" {
  targets = ["base", "mariadb", "mysql", "postgres", "debugger"]
}

# Spolecne nastaveni zavislostnich image (samo se nestavi).
target "_common" {
  context    = "."
  dockerfile = "PWE/docker/Dockerfile"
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
