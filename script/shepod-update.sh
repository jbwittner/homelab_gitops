#!/usr/bin/env bash
# Passe Shepod (core et agents) au dernier tag main-<date>-<sha> publié sur ghcr.io, ou au tag
# donné, épinglé à son digest, puis commite ; ne pousse pas (doc/shepod.md, « Mise à jour »).
set -euo pipefail

REGISTRY=https://ghcr.io
OWNER=jbwittner
IMAGES="shepod-core shepod-agent"
MANIFESTS="clusters/bleu-kalecgos/shepod/manifests"
# un StatefulSet par dossier agent-<n>/ (glob développé à l'usage de $FILES, non quoté)
FILES="$MANIFESTS/core/deployment.yaml $MANIFESTS/agent-*/statefulset.yaml"
# tags datés, triables ; les anciens main-<sha> lisaient les secrets dans des fichiers
TAG_PATTERN='^main-[0-9]{14}-[0-9a-f]{7}$'
INDEX_TYPES="application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json"

usage() {
  cat <<'USAGE'
Usage : script/shepod-update.sh [tag]

  sans argument : dernier tag main-<date>-<sha> publié pour le core ET l'agent
  tag           : ce tag précis (main-20261221170855-dae4a6d)

Réécrit les lignes image (tag@sha256:digest), puis commite « chore(shepod): déployer <tag> ».
À lancer depuis la racine du dépôt ; ne pousse pas.
USAGE
}

die() { echo "$*" >&2; exit 1; }

# Jeton anonyme de lecture (images publiques).
token() {
  curl -fsS "$REGISTRY/token?scope=repository:$OWNER/$1:pull" | jq -r .token
}

# Tags datés de l'image, toutes pages (en-tête Link), un par ligne.
tags() {
  local image=$1 auth url="/v2/$OWNER/$1/tags/list?n=1000" headers
  auth=$(token "$image")
  headers=$(mktemp)
  while [ -n "$url" ]; do
    curl -fsS -D "$headers" -H "Authorization: Bearer $auth" "$REGISTRY$url" | jq -r '.tags[]?'
    url=$(sed -n 's/^[Ll]ink: <\([^>]*\)>.*rel="next".*/\1/p' "$headers" | tr -d '\r')
  done | grep -E "$TAG_PATTERN" || true
  rm -f "$headers"
}

# Digest de l'index multi-arch du tag ; vide si le tag n'existe pas.
digest() {
  local image=$1 tag=$2 auth
  auth=$(token "$image")
  curl -fsSI -H "Authorization: Bearer $auth" -H "Accept: $INDEX_TYPES" \
    "$REGISTRY/v2/$OWNER/$image/manifests/$tag" 2>/dev/null \
    | sed -n 's/^[Dd]ocker-[Cc]ontent-[Dd]igest: *\(sha256:[0-9a-f]*\).*/\1/p' | tr -d '\r'
}

case "${1:-}" in
  -h | --help) usage; exit 0 ;;
esac
[ $# -le 1 ] || { usage >&2; exit 1; }
command -v jq >/dev/null || die "jq introuvable"
[ -f "$MANIFESTS/kustomization.yaml" ] || die "à lancer depuis la racine du dépôt homelab_gitops"
for f in $FILES; do
  git diff --quiet -- "$f" && git diff --cached --quiet -- "$f" || die "$f a des changements non commités"
done

if [ -n "${1:-}" ]; then
  tag=$1
  [[ $tag =~ $TAG_PATTERN ]] || die "tag invalide : $tag (attendu main-<date>-<sha>)"
else
  # dernier tag présent pour les deux images : le core n'accepte que la version de contrat
  # courante ou précédente, core et agents montent donc ensemble
  tag=$(comm -12 <(tags shepod-core | sort -u) <(tags shepod-agent | sort -u) | tail -n 1)
  [ -n "$tag" ] || die "aucun tag main-<date>-<sha> commun au core et à l'agent"
fi

for image in $IMAGES; do
  sum=$(digest "$image" "$tag")
  [ -n "$sum" ] || die "$OWNER/$image:$tag introuvable sur ghcr.io"
  echo "$image:$tag@$sum"
  # image ghcr.io/jbwittner/<image>:<tag>@sha256:<digest> ; perl : sed -i diffère entre macOS et GNU
  IMAGE_REF="ghcr.io/$OWNER/$image:$tag@$sum" IMAGE_NAME="ghcr.io/$OWNER/$image" \
    perl -pi -e 's{image: \Q$ENV{IMAGE_NAME}\E:\S+}{image: $ENV{IMAGE_REF}}' $FILES
done

if git diff --quiet -- $FILES; then
  echo "déjà à jour : $tag"
else
  git commit --quiet -m "chore(shepod): déployer $tag" -- $FILES
  echo "commité : chore(shepod): déployer $tag (git push pour déployer)"
fi
