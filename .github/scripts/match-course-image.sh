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

# Check published course images against the inputs of a build.
#
# Usage: match-course-image.sh <tree> <name> <base-digest> <image-ref>...
#
# For each <image-ref> (repo:tag or repo@digest) prints one line:
#   match  <image-ref> <repo>@<digest>   labels equal the given inputs
#   differ <image-ref> <repo>@<digest>   published, built from other inputs
#   absent <image-ref>                   the registry reports no such manifest
# Labels compared: io.github.amdresearch.auplc.course.tree,
# io.github.amdresearch.auplc.course.name and org.opencontainers.image.base.digest.
# Exits 2 as soon as any other lookup fails (refused or failed authorization,
# missing config blob, 5xx), so callers never mistake an error for a missing
# image. On GHCR a repository that was never published also fails this way;
# publish a new course with a manual run (images=courses), which always builds.

set -euo pipefail

# shellcheck source=lib-registry.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-registry.sh"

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
  if [[ "$ref" == *@* ]]; then repo=${ref%@*}; else repo=${ref%:*}; fi
  rc=0
  info=$(registry_inspect "$ref" '{"manifest":{{json .Manifest}},"image":{{json .Image}}}') || rc=$?
  if ((rc == 1)); then
    echo "absent $ref"
    continue
  elif ((rc != 0)); then
    echo "::error::Could not look up $ref in the registry" >&2
    exit 2
  fi
  digest=$(jq -r .manifest.digest <<< "$info")
  got_tree=$(jq -r --arg k "$ns.course.tree" '.image.config.Labels[$k] // ""' <<< "$info")
  got_name=$(jq -r --arg k "$ns.course.name" '.image.config.Labels[$k] // ""' <<< "$info")
  got_base=$(jq -r '.image.config.Labels["org.opencontainers.image.base.digest"] // ""' <<< "$info")
  if [[ "$got_tree" == "$tree" && "$got_name" == "$name" && "$got_base" == "$base_digest" ]]; then
    echo "match $ref $repo@$digest"
  else
    echo "  $ref: tree=${got_tree:-none} name=${got_name:-none} base=${got_base:-none}" >&2
    echo "differ $ref $repo@$digest"
  fi
done
