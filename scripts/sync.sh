#!/usr/bin/env bash
# Copies the latest .deb of every SWINUX Linux application from its (often private) source
# repository into a release of this public hub repository, then rewrites index.json and
# index.tsv, which https://www.swinux.ch/install-linux.sh and /installer/ read.
#
# Environment:
#   SOURCE_TOKEN    token that can read the source repositories' releases (required)
#   GH_TOKEN        token that can write this hub repository's releases (required unless DRY_RUN=1)
#   HUB_REPO        owner/name of this hub repository (default: $GITHUB_REPOSITORY)
#   CANDIDATES_URL  list of candidate applications (default: https://www.swinux.ch/linux/candidates.json)
#   CANDIDATES_FILE local file to read instead of CANDIDATES_URL
#   ONLY            space-separated ids to process (testing)
#   DRY_RUN=1       download and index without touching the hub; keeps the files in DRY_RUN_DIR
#   DRY_RUN_DIR     where DRY_RUN keeps the .deb files (default: ./dry-run)
#   URL_BASE        base URL written in the index for DRY_RUN (default: the hub release URL)
set -euo pipefail

HUB_REPO="${HUB_REPO:-${GITHUB_REPOSITORY:-nouhailler/swinux-Linux}}"
CANDIDATES_URL="${CANDIDATES_URL:-https://www.swinux.ch/linux/candidates.json}"
DRY_RUN="${DRY_RUN:-0}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INDEX_JSON="$ROOT/index.json"
INDEX_TSV="$ROOT/index.tsv"

log() { printf '%s\n' "$*" >&2; }
die() { log "ERREUR : $*"; exit 1; }

for command in gh jq dpkg-deb sha256sum curl; do
  command -v "$command" >/dev/null || die "commande manquante : $command"
done
[ -n "${SOURCE_TOKEN:-}" ] || die "SOURCE_TOKEN est absent"
if [ "$DRY_RUN" != "1" ]; then
  [ -n "${GH_TOKEN:-}" ] || die "GH_TOKEN est absent"
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
if [ "$DRY_RUN" = "1" ]; then
  keep="${DRY_RUN_DIR:-$ROOT/dry-run}"
  mkdir -p "$keep"
fi

if [ -n "${CANDIDATES_FILE:-}" ]; then
  cp "$CANDIDATES_FILE" "$work/candidates.json"
else
  curl -fsSL --retry 3 "$CANDIDATES_URL" -o "$work/candidates.json"
fi
jq -e '.candidates | type == "array"' "$work/candidates.json" >/dev/null || die "liste des candidates illisible"

previous='[]'
if [ -f "$INDEX_JSON" ]; then
  previous="$(jq -c '.apps // []' "$INDEX_JSON")"
fi

source_api() { GH_TOKEN="$SOURCE_TOKEN" gh api "$@"; }

ensure_hub_release() {
  local id="$1" name="$2"
  if ! gh release view "$id" -R "$HUB_REPO" >/dev/null 2>&1; then
    gh release create "$id" -R "$HUB_REPO" --title "$name" --latest=false \
      --notes "Paquet Debian de $name, copié automatiquement depuis sa release d’origine." >/dev/null
  fi
}

# Prints one JSON index entry on stdout, or nothing when the application has no usable .deb.
process() {
  local candidate="$1"
  local id repo name release tag version asset asset_id asset_name asset_updated source_key old file
  id="$(jq -r .id <<<"$candidate")"
  repo="$(jq -r .repo <<<"$candidate")"
  name="$(jq -r .name <<<"$candidate")"

  if [ "${repo,,}" = "${HUB_REPO,,}" ]; then
    log "  $id : c’est ce dépôt de distribution, ignoré"
    return 0
  fi

  if ! release="$(source_api "repos/$repo/releases/latest" 2>/dev/null)"; then
    log "  $id : aucune release, ignorée"
    return 0
  fi
  tag="$(jq -r .tag_name <<<"$release")"
  version="${tag#v}"
  asset="$(jq -c --arg v "$version" '
    [.assets[] | select(.name | endswith(".deb")) | select(.name | test("arm64|armhf|i386|aarch64") | not)] as $debs
    | ([$debs[] | select(.name | contains($v))] | if length > 0 then . else $debs end)
    | sort_by(.updated_at) | last // empty' <<<"$release")"
  if [ -z "$asset" ]; then
    log "  $id : la release $tag ne contient pas de .deb, ignorée"
    return 0
  fi
  asset_id="$(jq -r .id <<<"$asset")"
  asset_name="$(jq -r .name <<<"$asset")"
  asset_updated="$(jq -r .updated_at <<<"$asset")"
  source_key="$repo@$tag/$asset_name/$asset_updated"

  old="$(jq -c --arg id "$id" --arg key "$source_key" '.[] | select(.id == $id and .source.key == $key)' <<<"$previous")"
  if [ -n "$old" ] && [ "$DRY_RUN" != "1" ]; then
    log "  $id : déjà à jour ($asset_name)"
    jq -c --arg name "$name" '.name = $name' <<<"$old"
    return 0
  fi

  file="$work/$asset_name"
  source_api -H "Accept: application/octet-stream" "repos/$repo/releases/assets/$asset_id" >"$file"

  local package deb_version architecture sha256 size url
  package="$(dpkg-deb -f "$file" Package)"
  deb_version="$(dpkg-deb -f "$file" Version)"
  architecture="$(dpkg-deb -f "$file" Architecture)"
  case "$architecture" in
    amd64|all) ;;
    *) log "  $id : architecture $architecture non prise en charge, ignorée"; return 0 ;;
  esac
  sha256="$(sha256sum "$file" | cut -d' ' -f1)"
  size="$(stat -c %s "$file")"

  if [ "$DRY_RUN" = "1" ]; then
    mv "$file" "$keep/$asset_name"
    url="${URL_BASE:-https://github.com/$HUB_REPO/releases/download/$id}/$(jq -rn --arg n "$asset_name" '$n | @uri')"
  else
    ensure_hub_release "$id" "$name"
    gh release view "$id" -R "$HUB_REPO" --json assets -q '.assets[].name' | while read -r existing; do
      if [ "$existing" != "$asset_name" ]; then gh release delete-asset "$id" "$existing" -R "$HUB_REPO" --yes; fi
    done
    gh release upload "$id" "$file" -R "$HUB_REPO" --clobber
    rm -f "$file"
    url="https://github.com/$HUB_REPO/releases/download/$id/$(jq -rn --arg n "$asset_name" '$n | @uri')"
  fi
  log "  $id : $package $deb_version ($architecture) publié"

  jq -cn --arg id "$id" --arg name "$name" --arg package "$package" --arg version "$deb_version" \
    --arg architecture "$architecture" --arg file "$asset_name" --arg url "$url" --arg sha256 "$sha256" \
    --argjson size "$size" --arg repo "$repo" --arg tag "$tag" --arg key "$source_key" \
    '{id: $id, name: $name, package: $package, version: $version, architecture: $architecture,
      file: $file, url: $url, sha256: $sha256, size: $size,
      source: {repo: $repo, tag: $tag, key: $key}}'
}

entries="$work/entries.jsonl"
: >"$entries"
while read -r candidate; do
  id="$(jq -r .id <<<"$candidate")"
  if [ -n "${ONLY:-}" ] && [[ " $ONLY " != *" $id "* ]]; then continue; fi
  log "$id"
  if ! process "$candidate" >>"$entries"; then
    log "  $id : échec, l’entrée précédente est conservée"
    jq -c --arg id "$id" '.[] | select(.id == $id)' <<<"$previous" >>"$entries"
  fi
done < <(jq -c '.candidates[]' "$work/candidates.json")

jq -s --arg hub "$HUB_REPO" '{version: 1, hub: $hub, apps: (sort_by(.name | ascii_downcase))}' "$entries" >"$INDEX_JSON.tmp"
mv "$INDEX_JSON.tmp" "$INDEX_JSON"
{
  printf '# id\tpackage\tversion\tarchitecture\tsize\tsha256\turl\tname\n'
  jq -r '.apps[] | [.id, .package, .version, .architecture, (.size | tostring), .sha256, .url, .name] | @tsv' "$INDEX_JSON"
} >"$INDEX_TSV"
log "$(jq '.apps | length' "$INDEX_JSON") applications dans l’index"
