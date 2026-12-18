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
#       Print exists=true when every base image for <tag> is already published
#       (promoted before the tag was pushed), exists=false when none is. Fails
#       when only some are, or when the registry cannot be read, so a tag run
#       never rebuilds over a promoted base.
#   release-base.sh float <vX.Y.Z>
#       Point vX.Y and vX at the published vX.Y.Z base images.
#
# Environment:
#   BASE_CPU_IMAGE   e.g. ghcr.io/amdresearch/auplc-default
#   BASE_GPU_IMAGE   e.g. ghcr.io/amdresearch/auplc-base
#   TARGETS          JSON list of GPU targets
#   DRY_RUN          "true" to only print the copies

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
    found=0
    total=0
    _digest=""
    while read -r repo t; do
      total=$((total + 1))
      if found "$repo:$t" _digest; then
        found=$((found + 1))
      else
        echo "  $repo:$t: not published" >&2
      fi
    done < <(images "$tag")
    if ((found == total)); then
      echo "exists=true"
    elif ((found == 0)); then
      echo "exists=false"
    else
      echo "::error::Only $found of $total base images for $tag exist; finish Promote Release Base or remove them before tagging" >&2
      exit 1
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
