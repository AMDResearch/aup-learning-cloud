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

# Promote tested course images to release tags without rebuilding them.
#
# For every course and GPU target, find an already published image whose
# provenance labels match this commit: the same course directory tree in the
# teaching-labs submodule, the same course name and the same base digest. Add
# the destination tags to that exact manifest. A course without a matching
# image fails the run; rebuild it on develop and test it there first.
#
# Environment:
#   IMAGE_PREFIX     registry and namespace, e.g. ghcr.io/amdresearch
#   IMAGE_SUFFIX     image name suffix, e.g. "" or "-dev"
#   COURSES          JSON list of {"image": ..., "context": ...} (contexts include TL_PATH)
#   TARGETS          JSON list of GPU targets
#   DEFAULT_TARGET   target that also gets unsuffixed tags
#   TL_PATH          teaching-labs submodule path
#   SOURCE_TAGS      candidate tags to promote from, in order (without -<gfx>)
#   DEST_TAGS        tags to add (without -<gfx>)
#   ALLOW_PRERELEASE_BASE  "true" to accept a vX.Y.Z-rc.N base (default false)
#   DRY_RUN          "true" to only report what would be tagged

set -euo pipefail

: "${IMAGE_PREFIX:?}" "${COURSES:?}" "${TARGETS:?}" "${TL_PATH:?}" "${SOURCE_TAGS:?}" "${DEST_TAGS:?}"
IMAGE_SUFFIX=${IMAGE_SUFFIX:-}
DEFAULT_TARGET=${DEFAULT_TARGET:-}
ALLOW_PRERELEASE_BASE=${ALLOW_PRERELEASE_BASE:-false}
DRY_RUN=${DRY_RUN:-false}
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
LABEL_NS=io.github.amdresearch.auplc
summary=${GITHUB_STEP_SUMMARY:-/dev/null}

read -r -a source_tags <<< "$SOURCE_TAGS"
read -r -a dest_tags <<< "$DEST_TAGS"
mapfile -t targets < <(jq -r '.[]' <<< "$TARGETS")
mapfile -t courses < <(jq -c '.[]' <<< "$COURSES")

failed=0
{
  echo "### Course image promotion"
  echo
  echo "| Image | Target | Source | Digest |"
  echo "|---|---|---|---|"
} >> "$summary"

for course in "${courses[@]}"; do
  context=$(jq -r '.context | rtrimstr("/")' <<< "$course")
  image="$IMAGE_PREFIX/$(jq -r .image <<< "$course")$IMAGE_SUFFIX"
  name=${context##*/}
  tree=$(git -C "$TL_PATH" rev-parse "HEAD:${context#"$TL_PATH"/}")

  for target in "${targets[@]}"; do
    if ! base=$("$SCRIPT_DIR/resolve-course-base.sh" "$context" "$target"); then
      failed=1
      continue
    fi
    base_version=$(sed -n 's/^version=//p' <<< "$base")
    base_digest=$(sed -n 's/^digest=//p' <<< "$base")
    if [[ "$base_version" == *-* && "$ALLOW_PRERELEASE_BASE" != true ]]; then
      echo "::error::$image ($target): base $base_version is a pre-release; select a final release before promoting"
      failed=1
      continue
    fi

    match=""
    match_tag=""
    for tag in "${source_tags[@]}"; do
      src="$image:$tag-$target"
      if ! info=$(docker buildx imagetools inspect "$src" --format '{"manifest":{{json .Manifest}},"image":{{json .Image}}}' 2> /dev/null); then
        echo "  $src: not published"
        continue
      fi
      got_tree=$(jq -r --arg k "$LABEL_NS.course.tree" '.image.config.Labels[$k] // ""' <<< "$info")
      got_name=$(jq -r --arg k "$LABEL_NS.course.name" '.image.config.Labels[$k] // ""' <<< "$info")
      got_base=$(jq -r '.image.config.Labels["org.opencontainers.image.base.digest"] // ""' <<< "$info")
      if [[ "$got_tree" == "$tree" && "$got_name" == "$name" && "$got_base" == "$base_digest" ]]; then
        match="$image@$(jq -r .manifest.digest <<< "$info")"
        match_tag=$tag
        echo "  $src: matches"
        break
      fi
      echo "  $src: tree=${got_tree:-none} name=${got_name:-none} base=${got_base:-none}; want tree=$tree name=$name base=$base_digest"
    done
    if [[ -z "$match" ]]; then
      echo "::error::$image ($target): no tested image matches this commit (course tree $tree, base $base_version). Build it on develop first."
      failed=1
      continue
    fi

    args=()
    for tag in "${dest_tags[@]}"; do
      args+=(-t "$image:$tag-$target")
      if [[ "$target" == "$DEFAULT_TARGET" ]]; then
        args+=(-t "$image:$tag")
      fi
    done
    echo "$match -> ${args[*]}"
    if [[ "$DRY_RUN" != true ]]; then
      # --prefer-index=false copies the manifest as is, so the digest stays the
      # one that was tested instead of being wrapped in a new index.
      docker buildx imagetools create --prefer-index=false "${args[@]}" "$match"
      for tag in "${dest_tags[@]}"; do
        got=$(docker buildx imagetools inspect "$image:$tag-$target" --format '{{json .Manifest}}' | jq -r .digest)
        if [[ "$got" != "${match#*@}" ]]; then
          echo "::error::$image:$tag-$target is $got, expected ${match#*@}"
          failed=1
        fi
      done
    fi
    echo "| \`$image\` | $target | \`$match_tag-$target\` | \`${match#*@}\` |" >> "$summary"
  done
done

exit "$failed"
