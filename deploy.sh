#!/usr/bin/env bash
# Create or upgrade a named immich instance from an offline bundle.
# Runs without internet access. Shipped inside every bundle; run it from the
# extracted bundle directory:
#
#   tar -xf immich-bundle-vX.Y.Z.tar && cd immich-bundle-vX.Y.Z
#   ./deploy.sh --name up --dir /srv/immich/up --port 2284 --start
set -Eeuo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
source "$HERE/lib/common.sh"

NAME=""
DIR=""
PORT=""
LOAD=1
START=0

usage() {
  cat <<EOF
Usage: $0 --name NAME [options]

  --name NAME    instance / compose project name (containers: NAME-immich-server-1, ...)
  --dir DIR      instance directory (default: ./NAME next to the bundle)
  --port PORT    published port, may include a bind address (default 2283;
                 kept from .env on upgrades)
  --skip-load    do not 'docker load' the images (already loaded on this host)
  --start        run 'docker compose up -d' afterwards

If DIR already contains a .env the instance is upgraded: docker-compose.yml is
replaced, IMMICH_VERSION is updated and the model cache is refreshed. Your
.env (passwords, locations) is kept.

If the database folder holds an older PostgreSQL major than this bundle's
(e.g. 14 -> 19 with immich v4), the database runs the bundled -upgrade image
on its next start, which upgrades it with pg_upgrade and keeps the old cluster
as a .bak folder. Run deploy.sh once more afterwards to go back to the plain
image.
EOF
}

while [[ $# -gt 0 ]]; do
  case $1 in
    --name) NAME=$2; shift 2 ;;
    --dir)  DIR=$2; shift 2 ;;
    --port) PORT=$2; shift 2 ;;
    --skip-load) LOAD=0; shift ;;
    --start) START=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "unknown option: $1" ;;
  esac
done

[[ -n $NAME ]] || { usage >&2; die "--name is required"; }
[[ $NAME =~ ^[a-z0-9][a-z0-9_-]*$ ]] || die "invalid name '$NAME' (lowercase letters, digits, - and _)"
need docker tar gzip sha256sum awk sed
need_compose
DIR=${DIR:-$(pwd)/$NAME}

log "verifying bundle checksums"
( cd "$HERE" && sha256sum --quiet -c SHA256SUMS ) || die "bundle is corrupt"
TAG=$(sed -n 's/^IMMICH_VERSION=//p' "$HERE/example.env")

if [[ $LOAD == 1 ]]; then
  log "loading docker images (immich $TAG)"
  docker load -i "$HERE/images.tar.gz"
fi

mkdir -p "$DIR"
UPGRADE=0
[[ -f $DIR/.env ]] && UPGRADE=1

# ------------------------------------------------- postgres major upgrade --
# An instance from an older bundle may hold a cluster of an older PostgreSQL
# major (14 up to immich v3). The plain image refuses to start on it. The
# -upgrade variant runs pg_upgrade on start (copying the data, so the volume
# needs that much free space), moves the old cluster to <major>.bak and keeps
# the new one in <DB_DATA_LOCATION>/<major>, which the plain image then runs.
DB_IMAGE=$(get_env "$HERE/postgres.env" DB_IMAGE 2>/dev/null || true)
DB_MAJOR=$(get_env "$HERE/postgres.env" DB_MAJOR 2>/dev/null || true)
DB_UPGRADE_IMAGE=$(get_env "$HERE/postgres.env" DB_UPGRADE_IMAGE 2>/dev/null || true)
DB_UPGRADE=0
DB_DIR=""
if [[ $UPGRADE == 1 && -n $DB_IMAGE && -n $DB_MAJOR ]]; then
  DB_DIR=$(get_env "$DIR/.env" DB_DATA_LOCATION)
  [[ -z $DB_DIR || $DB_DIR == /* ]] || DB_DIR=$DIR/${DB_DIR#./}
fi
if [[ -n $DB_DIR && -d $DB_DIR ]]; then
  docker image inspect "$DB_IMAGE" >/dev/null 2>&1 ||
    die "image $DB_IMAGE is not loaded - run without --skip-load"
  # the data folder belongs to the container's postgres user: look from inside.
  # Prints "<major> <folder>" per cluster, then "<used KiB> <free KiB>".
  # Same folders as immich's entrypoint; <major>.bak backups do not match.
  # shellcheck disable=SC2016
  probe=$(docker run --rm --network none --user 0 --entrypoint sh -v "$DB_DIR:/d:ro" "$DB_IMAGE" -c '
    for f in /d/PG_VERSION /d/[0-9][0-9]/PG_VERSION; do
      [ -s "$f" ] && echo "$(cat "$f") ${f%/PG_VERSION}"
    done
    echo "$(du -sk /d | cut -f1) $(df -Pk /d | awk "NR==2 {print \$4}")"') ||
    die "could not inspect the database folder $DB_DIR"
  has_current=0
  older=""
  while read -r major folder; do
    [[ $folder == /d* ]] || continue   # the size line
    if (( major == DB_MAJOR )); then
      has_current=1
    elif (( major > DB_MAJOR )); then
      die "$DB_DIR holds PostgreSQL $major, newer than this bundle's $DB_MAJOR - downgrades are not possible"
    else
      older+="${older:+, }$major"
    fi
  done <<<"$probe"
  if [[ $has_current == 0 && -n $older ]]; then
    [[ -n $DB_UPGRADE_IMAGE ]] ||
      die "$DB_DIR holds PostgreSQL $older, but this bundle has no image to upgrade it to $DB_MAJOR"
    read -r used free < <(tail -n1 <<<"$probe")
    (( free > used * 11 / 10 )) ||
      die "upgrading PostgreSQL $older -> $DB_MAJOR copies the database: $DB_DIR needs" \
        "$((used * 11 / 10 / 1024)) MiB free, has $((free / 1024)) MiB"
    docker image inspect "$DB_UPGRADE_IMAGE" >/dev/null 2>&1 ||
      die "image $DB_UPGRADE_IMAGE is not loaded - run without --skip-load"
    DB_UPGRADE=1
    warn "database: PostgreSQL $older in $DB_DIR is upgraded to $DB_MAJOR on the next start"
  fi
fi

if [[ -f $DIR/docker-compose.yml ]]; then
  cp "$DIR/docker-compose.yml" "$DIR/docker-compose.yml.bak"
fi
# already patched at build time (patches/); the instance name comes from .env
cp "$HERE/docker-compose.yml" "$DIR/docker-compose.yml"
if [[ $DB_UPGRADE == 1 ]]; then # exact match of the image reference, no regex
  awk -v img="$DB_IMAGE" -v up="$DB_UPGRADE_IMAGE" '
    $1 == "image:" && $2 == img { print substr($0, 1, index($0, img) - 1) up; n++; next }
    { print }
    END { exit n == 1 ? 0 : 1 }' "$DIR/docker-compose.yml" >"$DIR/docker-compose.yml.tmp" ||
    die "could not find 'image: $DB_IMAGE' in docker-compose.yml"
  mv "$DIR/docker-compose.yml.tmp" "$DIR/docker-compose.yml"
fi
for f in hwaccel.ml.yml hwaccel.transcoding.yml; do
  [[ -f $HERE/$f ]] && cp "$HERE/$f" "$DIR/$f"
done

if [[ $UPGRADE == 1 ]]; then
  log "upgrading existing instance in $DIR to $TAG"
  cp "$DIR/.env" "$DIR/.env.bak"
  set_env "$DIR/.env" IMMICH_VERSION "$TAG"
  set_env "$DIR/.env" INSTANCE_NAME "$NAME"
  [[ -n $(get_env "$DIR/.env" MODEL_LOCATION) ]] || set_env "$DIR/.env" MODEL_LOCATION ./model-cache
  [[ -n $(get_env "$DIR/.env" HOST_PORT) ]]    || set_env "$DIR/.env" HOST_PORT "${PORT:-2283}"
  [[ -z $PORT ]] || set_env "$DIR/.env" HOST_PORT "$PORT"
else
  log "creating instance '$NAME' in $DIR"
  cp "$HERE/example.env" "$DIR/.env"
  set_env "$DIR/.env" INSTANCE_NAME "$NAME"
  set_env "$DIR/.env" DB_PASSWORD "$(random_alnum 32)"
  set_env "$DIR/.env" HOST_PORT "${PORT:-2283}"
  chmod 600 "$DIR/.env"
fi

# model cache -> MODEL_LOCATION (relative paths are relative to DIR)
ML_DIR=$(get_env "$DIR/.env" MODEL_LOCATION)
[[ $ML_DIR == /* ]] || ML_DIR=$DIR/${ML_DIR#./}
log "extracting models to $ML_DIR"
mkdir -p "$ML_DIR"
tar -xzf "$HERE/models.tar.gz" -C "$ML_DIR"

( cd "$DIR" && docker compose config -q ) || die "generated compose config is invalid"

if [[ $START == 1 ]]; then
  log "starting instance '$NAME'"
  ( cd "$DIR" && docker compose up -d --pull never )
fi

log "done. instance '$NAME' ($TAG) in $DIR, port $(get_env "$DIR/.env" HOST_PORT)"
[[ $START == 1 ]] || echo "   start with: cd $DIR && docker compose up -d --pull never"
if [[ $DB_UPGRADE == 1 ]]; then
  cat >&2 <<EOF
   The database is upgraded to PostgreSQL $DB_MAJOR on its first start; follow it with
     cd $DIR && docker compose logs -f database
   Wait for "Major upgrade ... complete" and check immich. Then
   - run this deploy.sh once more with the same options (add --skip-load):
     it switches back to the plain image $DB_IMAGE
   - delete the old cluster (the *.bak folder in $DB_DIR, owned by the
     container user) once you no longer need to roll back
EOF
fi
