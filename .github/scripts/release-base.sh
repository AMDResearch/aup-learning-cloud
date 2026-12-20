#!/usr/bin/env bash
# Copyright (C) 2025 Advanced Micro Devices, Inc. All rights reserved.
#
# Permission is hereby granted, free of charge, to any person obtaining a copy
# of this software and associated documentation files (the "Software"), to deal
# in the Software without restriction, including without limitation the rights
# to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
# copies of the Software, and to permit persons to whom the Software is
# furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in all
# copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
# SOFTWARE.

# Release a base that was tested as a pre-release without rebuilding it.
#
# Usage:
#   release-base.sh promote <vX.Y.Z-pre> <vX.Y.Z>
#       Copy the pre-release base images to the final version. Every source
#       and destination is checked first: a missing source or a destination
#       that points at another digest stops the run before anything is
#       written. Destinations that already point at the source digest are
#       skipped, so an interrupted run can be repeated.
#   release-base.sh status <tag>
#       Print exists=true when the base images for <tag> are already published
#       and need no build, exists=false when the tag run must build them.
#       Published images are accepted only as what they can be shown to be:
#         - every image equals the image of one vX.Y.Z-<pre> git tag, i.e. the
#           base was copied by `promote`: exists=true;
#         - every image was built from this commit (GITHUB_SHA) by an earlier
#           attempt of the tag run: exists=true when the set is complete,
#           exists=false when it is not (the run then rebuilds it).
#       Anything else fails: an incomplete promotion, images built from another
#       commit, or a registry that cannot be read. A tag run therefore neither
#       rebuilds over a promoted base nor releases one of unknown origin.
#   release-base.sh float <vX.Y.Z>
#       Point vX.Y and vX at the published vX.Y.Z base images.
#
# Environment:
#   BASE_CPU_IMAGE   e.g. ghcr.io/amdresearch/auplc-default
#   BASE_GPU_IMAGE   e.g. ghcr.io/amdresearch/auplc-base
#   TARGETS          JSON list of GPU targets
#   DRY_RUN          "true" to only print the copies
#   GITHUB_SHA       (status) commit of the tag run
#   PRERELEASE_TAGS  (status) space-separated pre-release tags to compare with,
#                    instead of the vX.Y.Z-* git tags on origin

set -euo pipefail

# shellcheck source=lib-registry.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-registry.sh"

: "${BASE_CPU_IMAGE:?}" "${BASE_GPU_IMAGE:?}" "${TARGETS:?}"
DRY_RUN=${DRY_RUN:-false}
mapfile -t targets < <(jq -r '.[]' <<< "$TARGETS")
final_re='^v([0-9]+)\.([0-9]+)\.([0-9]+)$'
pre_re='^v([0-9]+)\.([0-9]+)\.([0-9]+)-[0-9A-Za-z.]+$'

# Every base image of a version as "<repo> <tag>" lines: CPU, each GPU
# target, and the unsuffixed default-target alias.
images() {
  local version=$1 t
  echo "$BASE_CPU_IMAGE $version"
  for t in "${targets[@]}"; do
    echo "$BASE_GPU_IMAGE $version-$t"
  done
  echo "$BASE_GPU_IMAGE $version"
}

# lookup <ref>: prints the digest. Returns 0 when found, 1 when absent and 2
# when the registry could not answer (callers then stop without changes).
lookup() {
  local rc=0 d
  d=$(registry_digest "$1") || rc=$?
  if ((rc == 0)); then
    echo "$d"
    return 0
  elif ((rc == 1)); then
    return 1
  fi
  echo "::error::Could not look up $1 in the registry; stopping without changes" >&2
  return 2
}

# found <ref> <var>: sets <var> to the digest and returns 0 when found, 1 when
# absent; exits the script on a registry error.
found() {
  local rc=0 d
  d=$(lookup "$1") || rc=$?
  if ((rc == 2)); then exit 1; fi
  printf -v "$2" '%s' "$d"
  return "$rc"
}

# prereleases <vX.Y.Z>: prints the pre-release git tags of that version on
# origin, newest first. PRERELEASE_TAGS, when set, replaces the lookup.
prereleases() {
  local tag=$1 out
  if [[ -n "${PRERELEASE_TAGS+set}" ]]; then
    out=$(tr ' ' '\n' <<< "$PRERELEASE_TAGS")
  elif ! out=$(git ls-remote --tags --refs origin "refs/tags/$tag-*"); then
    echo "::error::Could not list the pre-release tags of $tag on origin" >&2
    return 1
  fi
  while read -r pre; do
    pre=${pre##*refs/tags/}
    if [[ "$pre" =~ $pre_re && "$pre" == "$tag"-* ]]; then echo "$pre"; fi
  done <<< "$out" | sort -rV
}

# revision <ref> <var>: sets <var> to the commit the image was built from
# (org.opencontainers.image.revision, set by docker/metadata-action), or to ""
# when it has none; exits the script when the image cannot be read.
revision() {
  local rc=0 out
  out=$(registry_inspect "$1" '{{json .Image}}') || rc=$?
  if ((rc != 0)); then
    echo "::error::Could not read the image config of $1; stopping without changes" >&2
    exit 1
  fi
  out=$(jq -r '.config.Labels["org.opencontainers.image.revision"] // ""' <<< "$out" 2> /dev/null) || out=""
  printf -v "$2" '%s' "$out"
}

# copy <repo> <digest> <dest-tag>...: add tags to the exact source manifest.
copy() {
  local repo=$1 want=$2 d got args=()
  shift 2
  for d in "$@"; do args+=(-t "$repo:$d"); done
  echo "$repo@$want -> $*"
  if [[ "$DRY_RUN" == true ]]; then return 0; fi
  # --prefer-index=false copies the manifest as is, keeping its digest.
  docker buildx imagetools create --prefer-index=false "${args[@]}" "$repo@$want"
  for d in "$@"; do
    got=""
    found "$repo:$d" got || true
    if [[ "$got" != "$want" ]]; then
      echo "::error::$repo:$d is ${got:-missing}, expected $want; rerun to finish" >&2
      return 1
    fi
  done
}

cmd=${1:-}
case "$cmd" in
  promote)
    from=${2:?source pre-release}
    to=${3:?final version}
    if [[ ! "$from" =~ $pre_re ]]; then
      echo "::error::$from is not a pre-release (vX.Y.Z-<pre>)" >&2
      exit 1
    fi
    if [[ ! "$to" =~ $final_re || "$from" != "$to"-* ]]; then
      echo "::error::$to must be the final release of $from" >&2
      exit 1
    fi
    bad=0
    todo=()
    src=""
    have=""
    while read -r repo tag; do
      dest="$to${tag#"$from"}"
      if ! found "$repo:$tag" src; then
        echo "::error::$repo:$tag is not published" >&2
        bad=1
        continue
      fi
      if found "$repo:$dest" have; then
        if [[ "$have" == "$src" ]]; then
          echo "$repo:$dest already points at $src; skipping"
        else
          echo "::error::$repo:$dest already exists as $have, not $src; refusing to overwrite a release" >&2
          bad=1
        fi
        continue
      fi
      todo+=("$repo $src $dest")
    done < <(images "$from")
    if ((bad)); then
      echo "::error::Nothing was copied" >&2
      exit 1
    fi
    for entry in "${todo[@]}"; do
      read -r repo src dest <<< "$entry"
      copy "$repo" "$src" "$dest"
    done
    ;;
  status)
    tag=${2:?tag}
    if [[ ! "$tag" =~ $final_re ]]; then
      echo "exists=false"
      exit 0
    fi
    present=()
    total=0
    _digest=""
    while read -r repo t; do
      total=$((total + 1))
      if found "$repo:$t" _digest; then
        present+=("$repo $t $_digest")
      else
        echo "  $repo:$t: not published" >&2
      fi
    done < <(images "$tag")
    if ((${#present[@]} == 0)); then
      echo "exists=false"
      exit 0
    fi

    # Published images are trusted only for what they are. First: copies of
    # one pre-release, the result of Promote Release Base.
    pres=$(prereleases "$tag")
    source_pre=""
    got=""
    for pre in $pres; do
      same=1
      for entry in "${present[@]}"; do
        read -r repo t want <<< "$entry"
        got=""
        found "$repo:$pre${t#"$tag"}" got || true
        if [[ "$got" != "$want" ]]; then
          same=0
          break
        fi
      done
      if ((same)); then
        source_pre=$pre
        break
      fi
    done
    if [[ -n "$source_pre" ]]; then
      if ((${#present[@]} == total)); then
        echo "  $tag base images are the $source_pre images, copied unchanged" >&2
        echo "exists=true"
        exit 0
      fi
      echo "::error::Only ${#present[@]} of $total base images for $tag were copied from $source_pre; finish Promote Release Base before tagging" >&2
      exit 1
    fi

    # Second: images an earlier attempt of this tag run built from this commit.
    # A complete set is kept, so a rerun does not change the release digests;
    # an incomplete one is rebuilt.
    rev=""
    for entry in "${present[@]}"; do
      read -r repo t want <<< "$entry"
      revision "$repo@$want" rev
      if [[ -z "${GITHUB_SHA:-}" || "$rev" != "$GITHUB_SHA" ]]; then
        echo "::error::$repo:$t ($want, built from ${rev:-an unknown commit}) is neither a copy of a $tag pre-release nor built from this commit; remove the $tag base images or publish them with Promote Release Base before releasing" >&2
        exit 1
      fi
    done
    if ((${#present[@]} == total)); then
      echo "  $tag base images were built from this commit by an earlier attempt" >&2
      echo "exists=true"
    else
      echo "  ${#present[@]} of $total $tag base images were built from this commit by an earlier attempt; rebuilding" >&2
      echo "exists=false"
    fi
    ;;
  float)
    tag=${2:?tag}
    if [[ ! "$tag" =~ $final_re ]]; then
      echo "::error::$tag is not a final release (vX.Y.Z)" >&2
      exit 1
    fi
    minor="v${BASH_REMATCH[1]}.${BASH_REMATCH[2]}"
    major="v${BASH_REMATCH[1]}"
    src=""
    while read -r repo t; do
      if ! found "$repo:$t" src; then
        echo "::error::$repo:$t is not published" >&2
        exit 1
      fi
      copy "$repo" "$src" "$minor${t#"$tag"}" "$major${t#"$tag"}"
    done < <(images "$tag")
    ;;
  *)
    sed -n 's/^# \{0,1\}//p' "${BASH_SOURCE[0]}" | sed -n '/^Usage:/,/^Environment:/p' >&2
    exit 2
    ;;
esac
