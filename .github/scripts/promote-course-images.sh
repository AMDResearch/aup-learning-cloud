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
# Every course and GPU target is checked before anything is written; one
# failure leaves all tags untouched.
#
# The source image for a course and target is, in order:
#   1. the digest listed in the validated-digest file, if any. Its labels must
#      still match this commit;
#   2. the first sha-* candidate whose labels match: the image of this commit
#      or of the merged develop commit;
#   3. the other candidates (latest, develop) whose labels match, but only if
#      they all point at one digest. Different digests built from the same
#      inputs are ambiguous: the run fails and asks for a validated digest.
# Labels compared: course directory tree in the teaching-labs submodule,
# course name and base digest. A course without a source fails the run.
#
# Environment:
#   IMAGE_PREFIX     registry and namespace, e.g. ghcr.io/amdresearch
#   IMAGE_SUFFIX     image name suffix, e.g. "" or "-dev"
#   COURSES          JSON list of {"image": ..., "context": ...} (contexts include TL_PATH);
#                    a course's optional "exclude_gpu_targets" skips those targets
#   TARGETS          JSON list of GPU targets
#   DEFAULT_TARGET   target that also gets unsuffixed tags
#   TL_PATH          teaching-labs submodule path
#   SOURCE_TAGS      candidate tags to promote from, in order (without -<gfx>)
#   DEST_TAGS        tags to add (without -<gfx>)
#   VALIDATED_DIGESTS  file of "<repository> <target> <digest>" lines
#                    (default projects/course-validated-digests.txt)
#   ALLOW_PRERELEASE_BASE  "true" to accept a vX.Y.Z-rc.N base (default false)
#   DRY_RUN          "true" to only report what would be tagged

set -euo pipefail

: "${IMAGE_PREFIX:?}" "${COURSES:?}" "${TARGETS:?}" "${TL_PATH:?}" "${SOURCE_TAGS:?}" "${DEST_TAGS:?}"
IMAGE_SUFFIX=${IMAGE_SUFFIX:-}
DEFAULT_TARGET=${DEFAULT_TARGET:-}
VALIDATED_DIGESTS=${VALIDATED_DIGESTS:-projects/course-validated-digests.txt}
ALLOW_PRERELEASE_BASE=${ALLOW_PRERELEASE_BASE:-false}
DRY_RUN=${DRY_RUN:-false}
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
summary=${GITHUB_STEP_SUMMARY:-/dev/null}

# shellcheck source=lib-registry.sh
source "$SCRIPT_DIR/lib-registry.sh"

read -r -a source_tags <<< "$SOURCE_TAGS"
read -r -a dest_tags <<< "$DEST_TAGS"
mapfile -t targets < <(jq -r '.[]' <<< "$TARGETS")
mapfile -t courses < <(jq -c '.[]' <<< "$COURSES")

# validated <repository> <target>: prints the listed digest, if any.
validated() {
  if [[ -f "$VALIDATED_DIGESTS" ]]; then
    sed -e 's/#.*//' "$VALIDATED_DIGESTS" | awk -v r="$1" -v t="$2" '$1 == r && $2 == t { print $3 }'
  fi
}

failed=0
plan=()

# Phase 1: choose a source for every course and target.
for course in "${courses[@]}"; do
  context=$(jq -r '.context | rtrimstr("/")' <<< "$course")
  repository="$(jq -r .image <<< "$course")$IMAGE_SUFFIX"
  image="$IMAGE_PREFIX/$repository"
  name=${context##*/}
  tree=$(git -C "$TL_PATH" rev-parse "HEAD:${context#"$TL_PATH"/}")
  excluded=$(jq -c '.exclude_gpu_targets // []' <<< "$course")

  for target in "${targets[@]}"; do
    # The course is never built for an excluded target, so there is nothing to promote.
    if jq -e --arg t "$target" 'index($t) != null' <<< "$excluded" > /dev/null; then
      continue
    fi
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

    pinned=$(validated "$repository" "$target")
    if [[ $(wc -w <<< "$pinned") -gt 1 ]]; then
      echo "::error file=$VALIDATED_DIGESTS::$repository $target is listed more than once"
      failed=1
      continue
    fi
    if [[ -n "$pinned" ]]; then
      candidates=("$image@$pinned")
    else
      candidates=()
      for tag in "${source_tags[@]}"; do candidates+=("$image:$tag-$target"); done
    fi
    echo "$image ($target):"
    if ! result=$("$SCRIPT_DIR/match-course-image.sh" "$tree" "$name" "$base_digest" "${candidates[@]}"); then
      echo "::error::$image ($target): registry lookup failed; nothing was promoted"
      failed=1
      continue
    fi
    while IFS= read -r line; do echo "  $line"; done <<< "$result"

    source=""
    origin=""
    if [[ -n "$pinned" ]]; then
      if read -r _ origin source < <(grep '^match ' <<< "$result"); then
        origin="validated digest"
      else
        echo "::error file=$VALIDATED_DIGESTS::$image ($target): validated digest $pinned is missing or was built from other inputs (course tree $tree, base $base_version)"
        failed=1
        continue
      fi
    else
      # A sha-* tag names the exact commit, so its first match wins.
      if read -r _ origin source < <(grep -E "^match $image:sha-" <<< "$result" | head -1); then
        :
      else
        others=$(grep '^match ' <<< "$result" || true)
        count=$(awk '{ print $3 }' <<< "$others" | sed '/^$/d' | sort -u | wc -l)
        if ((count == 1)); then
          read -r _ origin source <<< "$(head -1 <<< "$others")"
        elif ((count > 1)); then
          echo "::error file=$VALIDATED_DIGESTS::$image ($target): candidates built from the same inputs point at different digests; list the digest validated on dev as \"$repository $target <digest>\""
          failed=1
          continue
        else
          echo "::error::$image ($target): no tested image matches this commit (course tree $tree, base $base_version). Build it on develop first."
          failed=1
          continue
        fi
      fi
    fi
    plan+=("$image $target $source $origin")
  done
done

if ((failed)); then
  echo "::error::Course promotion stopped before writing any tag"
  exit 1
fi

# Phase 2: write the tags.
{
  echo "### Course image promotion"
  echo
  echo "| Image | Target | Source | Digest |"
  echo "|---|---|---|---|"
} >> "$summary"
for entry in "${plan[@]}"; do
  read -r image target source origin <<< "$entry"
  args=()
  for tag in "${dest_tags[@]}"; do
    args+=(-t "$image:$tag-$target")
    if [[ "$target" == "$DEFAULT_TARGET" ]]; then
      args+=(-t "$image:$tag")
    fi
  done
  echo "$source -> ${args[*]}"
  if [[ "$DRY_RUN" != true ]]; then
    # --prefer-index=false copies the manifest as is, so the digest stays the
    # one that was tested instead of being wrapped in a new index.
    docker buildx imagetools create --prefer-index=false "${args[@]}" "$source"
    for tag in "${dest_tags[@]}"; do
      rc=0
      got=$(registry_digest "$image:$tag-$target") || rc=$?
      if ((rc != 0)) || [[ "$got" != "${source#*@}" ]]; then
        echo "::error::$image:$tag-$target is ${got:-unreadable}, expected ${source#*@}; rerun to finish"
        failed=1
      fi
    done
  fi
  echo "| \`$image\` | $target | ${origin##*:} | \`${source#*@}\` |" >> "$summary"
done

exit "$failed"
