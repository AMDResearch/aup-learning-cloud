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

# Find a published course image built from the same inputs.
#
# Usage: match-course-image.sh <tree> <name> <base-digest> <image-ref>...
#
# Checks each <image-ref> in order and prints "<ref>" and "<repo>@<digest>" of
# the first one whose labels match: io.github.amdresearch.auplc.course.tree,
# io.github.amdresearch.auplc.course.name and org.opencontainers.image.base.digest.
# Progress goes to stderr. Exits 1 when nothing matches.

set -euo pipefail

if [[ $# -lt 4 ]]; then
  echo "usage: $0 <tree> <name> <base-digest> <image-ref>..." >&2
  exit 2
fi
tree=$1
name=$2
base_digest=$3
shift 3
ns=io.github.amdresearch.auplc

for ref in "$@"; do
  if ! info=$(docker buildx imagetools inspect "$ref" --format '{"manifest":{{json .Manifest}},"image":{{json .Image}}}' 2> /dev/null); then
    echo "  $ref: not published" >&2
    continue
  fi
  got_tree=$(jq -r --arg k "$ns.course.tree" '.image.config.Labels[$k] // ""' <<< "$info")
  got_name=$(jq -r --arg k "$ns.course.name" '.image.config.Labels[$k] // ""' <<< "$info")
  got_base=$(jq -r '.image.config.Labels["org.opencontainers.image.base.digest"] // ""' <<< "$info")
  if [[ "$got_tree" == "$tree" && "$got_name" == "$name" && "$got_base" == "$base_digest" ]]; then
    echo "  $ref: matches" >&2
    echo "$ref"
    echo "${ref%:*}@$(jq -r .manifest.digest <<< "$info")"
    exit 0
  fi
  echo "  $ref: tree=${got_tree:-none} name=${got_name:-none} base=${got_base:-none}; want tree=$tree name=$name base=$base_digest" >&2
done
exit 1
