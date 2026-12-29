#!/usr/bin/env bash
# Passe Shepod (core, agents et sous-images d'agents) à un tag main-<date>-<sha> publié sur ghcr.io,
# épinglé au digest, puis commite ; ne pousse pas (doc/shepod.md, « Mise à jour »).
# Sous-image (shepod-agent-tyr) : dérivée de shepod-agent par shepod-profiles, avec ses propres tags ;
# sa version de Shepod se lit dans ses couches, qui commencent par celles de shepod-agent.
set -euo pipefail

REGISTRY=https://ghcr.io
OWNER=jbwittner
MANIFESTS="clusters/bleu-kalecgos/shepod/manifests"
# un StatefulSet par dossier agent-<n>/ (glob développé à l'usage de $FILES, non quoté)
# Mimiron construit son image dans sa VM depuis le FROM du Dockerfile.
FILES="$MANIFESTS/core/deployment.yaml $MANIFESTS/agent-*/statefulset.yaml clusters/bleu-kalecgos/mimiron/manifests/Dockerfile"
# tags datés, triables ; les anciens main-<sha> lisaient les secrets dans des fichiers
TAG_PATTERN='^main-[0-9]{14}-[0-9a-f]{7}$'
INDEX_TYPES="application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json"
MANIFEST_TYPES="application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json"

usage() {
  cat <<'USAGE'
Usage : script/shepod-update.sh [tag]

  sans argument : dernier tag de Shepod publié pour le core et l'agent, et sur lequel chaque
                  sous-image déployée (shepod-agent-<n>) a été construite
  tag           : ce tag de Shepod précis (main-20261221170855-dae4a6d)

Sous-images : leur dernier tag construit sur ce tag de Shepod ; aucun, le script s'arrête.
Réécrit les lignes image et FROM (tag@sha256:digest), puis commite « chore(shepod): déployer <tag> ».
À lancer depuis la racine du dépôt ; ne pousse pas.
USAGE
}

die() { echo "$*" >&2; exit 1; }

# Jeton anonyme de lecture (images publiques).
token() {
  curl -fsS "$REGISTRY/token?scope=repository:$OWNER/$1:pull" | jq -r .token
}

# Tags datés de l'image, toutes pages (en-tête Link), un par ligne, triés.
tags() {
  local image=$1 auth url="/v2/$OWNER/$1/tags/list?n=1000" page
  auth=$(token "$image")
  : > "$TMP/$image.tags"
  while [ -n "$url" ]; do
    page=$(curl -fsS -D "$TMP/headers" -H "Authorization: Bearer $auth" "$REGISTRY$url")
    jq -r '.tags[]?' <<<"$page" >> "$TMP/$image.tags"
    url=$(sed -n 's/^[Ll]ink: <\([^>]*\)>.*rel="next".*/\1/p' "$TMP/headers" | tr -d '\r')
  done
  grep -E "$TAG_PATTERN" "$TMP/$image.tags" | sort -u || true
}

# Digest de l'index multi-arch du tag.
digest() {
  local image=$1 tag=$2 auth
  auth=$(token "$image")
  curl -fsSI -H "Authorization: Bearer $auth" -H "Accept: $INDEX_TYPES" \
    "$REGISTRY/v2/$OWNER/$image/manifests/$tag" \
    | sed -n 's/^[Dd]ocker-[Cc]ontent-[Dd]igest: *\(sha256:[0-9a-f]*\).*/\1/p' | tr -d '\r'
}

# Couches amd64 du tag (tableau JSON), gardées le temps du script.
layers() {
  local image=$1 tag=$2 cache="$TMP/$1.$2.layers" auth url index child manifest
  if [ ! -s "$cache" ]; then
    auth=$(token "$image")
    url="$REGISTRY/v2/$OWNER/$image/manifests"
    index=$(curl -fsS -H "Authorization: Bearer $auth" -H "Accept: $INDEX_TYPES" "$url/$tag")
    child=$(jq -er 'first(.manifests[] | select(.platform.architecture == "amd64")).digest' <<<"$index")
    manifest=$(curl -fsS -H "Authorization: Bearer $auth" -H "Accept: $MANIFEST_TYPES" "$url/$child")
    jq -ce '[.layers[].digest] | select(length > 0)' <<<"$manifest" > "$cache"
  fi
  cat "$cache"
}

# Dernier tag de la sous-image construit sur shepod-agent:<tag> ; vide si aucun.
derived_tag() {
  local image=$1 shepod=$2 base own candidate
  base=$(layers shepod-agent "$shepod")
  for candidate in $(sort -r "$TMP/$image.list"); do
    # plus ancien que sa base : impossible, les suivants aussi
    [[ $candidate > $shepod ]] || break
    own=$(layers "$image" "$candidate")
    if jq -en --argjson base "$base" --argjson own "$own" '$own[:($base | length)] == $base' >/dev/null; then
      echo "$candidate"
      return
    fi
  done
}

# Remplit $TMP/plan (« image tag » par ligne) pour ce tag de Shepod ; échoue s'il manque une sous-image,
# nommée dans $TMP/missing.
plan() {
  local shepod=$1 image found
  : > "$TMP/plan"
  for image in $IMAGES; do
    case $image in
      shepod-core | shepod-agent) found=$shepod ;;
      *)
        found=$(derived_tag "$image" "$shepod") || die "lecture de $image impossible sur ghcr.io"
        [ -n "$found" ] || { echo "$image" > "$TMP/missing"; return 1; }
        ;;
    esac
    echo "$image $found" >> "$TMP/plan"
  done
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

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# images déployées, lues dans les manifestes : une nouvelle sous-image est prise en compte seule
IMAGES=$(sed -n -e 's/^FROM /image: /' -e "s#.*image: ghcr.io/$OWNER/\(shepod-[a-z0-9-]*\):.*#\1#p" $FILES | sort -u)
current=$(sed -n "s#.*image: ghcr.io/$OWNER/shepod-core:\([^@ ]*\).*#\1#p" $FILES)
[ -n "$current" ] || die "image shepod-core introuvable dans $MANIFESTS"

for image in shepod-core shepod-agent $IMAGES; do
  [ -f "$TMP/$image.list" ] || tags "$image" > "$TMP/$image.list"
done
# tags présents pour les deux images : le core n'accepte que la version de contrat courante ou
# précédente, core et agents montent donc ensemble
comm -12 "$TMP/shepod-core.list" "$TMP/shepod-agent.list" > "$TMP/common"

if [ -n "${1:-}" ]; then
  tag=$1
  [[ $tag =~ $TAG_PATTERN ]] || die "tag invalide : $tag (attendu main-<date>-<sha>)"
  grep -qx "$tag" "$TMP/common" || die "$tag introuvable sur ghcr.io pour le core et l'agent"
  plan "$tag" || die "$(cat "$TMP/missing") : aucune image construite sur shepod-agent:$tag (à publier par shepod-profiles)"
else
  tag=
  for candidate in $(sort -r "$TMP/common"); do
    # jamais de retour en arrière sans le demander
    [[ $candidate < $current ]] && break
    if plan "$candidate"; then
      tag=$candidate
      break
    fi
    echo "$candidate ignoré : $(cat "$TMP/missing") pas encore construite dessus (shepod-profiles)" >&2
  done
  [ -n "$tag" ] || die "aucun tag utilisable depuis $current"
fi

while read -r image image_tag; do
  sum=$(digest "$image" "$image_tag") || true
  [ -n "$sum" ] || die "$OWNER/$image:$image_tag introuvable sur ghcr.io"
  echo "$image $image_tag@$sum" >> "$TMP/refs"
done < "$TMP/plan"

# tout est résolu : réécriture ; perl : sed -i diffère entre macOS et GNU
while read -r image ref; do
  echo "$image:$ref"
  IMAGE_REF="ghcr.io/$OWNER/$image:$ref" IMAGE_NAME="ghcr.io/$OWNER/$image" \
    perl -pi -e 's{(image:|^FROM) \Q$ENV{IMAGE_NAME}\E:\S+}{$1 $ENV{IMAGE_REF}}' $FILES
done < "$TMP/refs"

if git diff --quiet -- $FILES; then
  echo "déjà à jour : $tag"
else
  git commit --quiet -m "chore(shepod): déployer $tag" -m "$(sed 's/ /:/' "$TMP/plan")" -- $FILES
  echo "commité : chore(shepod): déployer $tag (git push pour déployer)"
fi
