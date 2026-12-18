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
#       Copy the pre-release base images to the final version. Refuses to
#       overwrite a final version that already exists.
#   release-base.sh status <tag>
#       Print exists=true when every base image for <tag> is already published
#       (promoted before the tag was pushed), exists=false when none is. Fails
#       when only some are, so a tag run never mixes promoted and rebuilt bases.
#   release-base.sh float <vX.Y.Z>
#       Point vX.Y and vX at the published vX.Y.Z base images.
#
# Environment:
#   BASE_CPU_IMAGE   e.g. ghcr.io/amdresearch/auplc-default
#   BASE_GPU_IMAGE   e.g. ghcr.io/amdresearch/auplc-base
#   TARGETS          JSON list of GPU targets
#   DRY_RUN          "true" to only print the copies

set -euo pipefail

: "${BASE_CPU_IMAGE:?}" "${BASE_GPU_IMAGE:?}" "${TARGETS:?}"
DRY_RUN=${DRY_RUN:-false}
mapfile -t targets < <(jq -r '.[]' <<< "$TARGETS")
final_re='^v([0-9]+)\.([0-9]+)\.([0-9]+)$'
pre_re='^v([0-9]+)\.([0-9]+)\.([0-9]+)-[0-9A-Za-z.]+$'

digest() {
  docker buildx imagetools inspect "$1" --format '{{json .Manifest}}' 2> /dev/null | jq -er .digest
}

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

# copy <repo> <src-tag> <dest-tag>...: add tags to the exact source manifest.
copy() {
  local repo=$1 src=$2 d args=()
  shift 2
  local want
  if ! want=$(digest "$repo:$src"); then
    echo "::error::$repo:$src is not published" >&2
    return 1
  fi
  for d in "$@"; do args+=(-t "$repo:$d"); done
  echo "$repo@$want -> $*"
  if [[ "$DRY_RUN" == true ]]; then return 0; fi
  # --prefer-index=false copies the manifest as is, keeping its digest.
  docker buildx imagetools create --prefer-index=false "${args[@]}" "$repo@$want"
  for d in "$@"; do
    if [[ "$(digest "$repo:$d")" != "$want" ]]; then
      echo "::error::$repo:$d does not point at $want" >&2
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
    while read -r repo tag; do
      if digest "$repo:$to${tag#"$from"}" > /dev/null; then
        echo "::error::$repo:$to${tag#"$from"} already exists; refusing to overwrite a release" >&2
        exit 1
      fi
    done < <(images "$from")
    while read -r repo tag; do
      copy "$repo" "$tag" "$to${tag#"$from"}"
    done < <(images "$from")
    ;;
  status)
    tag=${2:?tag}
    if [[ ! "$tag" =~ $final_re ]]; then
      echo "exists=false"
      exit 0
    fi
    found=0
    total=0
    while read -r repo t; do
      total=$((total + 1))
      if digest "$repo:$t" > /dev/null; then
        found=$((found + 1))
      else
        echo "  $repo:$t: not published" >&2
      fi
    done < <(images "$tag")
    if [[ $found -eq $total ]]; then
      echo "exists=true"
    elif [[ $found -eq 0 ]]; then
      echo "exists=false"
    else
      echo "::error::Only $found of $total base images for $tag exist; promote the rest with release-base.sh promote or remove them before tagging" >&2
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
    while read -r repo t; do
      copy "$repo" "$t" "$minor${t#"$tag"}" "$major${t#"$tag"}"
    done < <(images "$tag")
    ;;
  *)
    sed -n 's/^# \{0,1\}//p' "${BASH_SOURCE[0]}" | sed -n '/^Usage:/,/^Environment:/p' >&2
    exit 2
    ;;
esac
