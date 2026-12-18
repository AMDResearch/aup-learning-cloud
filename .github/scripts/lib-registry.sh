# shellcheck shell=bash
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

# Registry lookups that tell "does not exist" apart from "could not ask".
# Source this file; it defines registry_inspect and registry_digest.
#
# Only one answer counts as "missing": buildx reporting exactly
# "ERROR: <ref>: not found" for the manifest itself. Everything else, such as
# a refused or failed token request, a missing config blob or a 5xx, is an
# error. Callers must stop on an error instead of rebuilding or overwriting an
# image that may well exist.
#
# REGISTRY_RETRIES      attempts per lookup (default 3)
# REGISTRY_RETRY_DELAY  seconds before the first retry, doubled after (default 5)

# _registry_query <ref> <format>: one lookup with retries.
# Returns 0 and prints the output when found, 1 when the manifest is reported
# missing, 2 on any other error after all retries.
_registry_query() {
  local ref=$1 format=$2 tries=${REGISTRY_RETRIES:-3} delay=${REGISTRY_RETRY_DELAY:-5}
  local attempt out err msg
  err=$(mktemp)
  for ((attempt = 1; attempt <= tries; attempt++)); do
    if out=$(docker buildx imagetools inspect "$ref" --format "$format" 2> "$err"); then
      rm -f "$err"
      printf '%s\n' "$out"
      return 0
    fi
    msg=$(tr -d '\r' < "$err" | sed '/^[[:space:]]*$/d')
    if [[ "$msg" == "ERROR: $ref: not found" ]]; then
      rm -f "$err"
      return 1
    fi
    echo "  $ref: registry error (attempt $attempt/$tries): $(tr '\n' ' ' <<< "$msg")" >&2
    if ((attempt < tries)); then
      sleep "$delay"
      delay=$((delay * 2))
    fi
  done
  rm -f "$err"
  return 2
}

# registry_inspect <ref> <format>
# Prints `docker buildx imagetools inspect --format <format>` output.
# Returns 0 when found, 1 when the manifest does not exist, 2 on any other
# error. The manifest is looked up on its own first, so a failure while
# reading the image config can never be reported as a missing image.
registry_inspect() {
  local ref=$1 format=$2 rc=0 out
  out=$(_registry_query "$ref" '{{json .Manifest}}') || rc=$?
  if ((rc != 0)); then return "$rc"; fi
  if [[ "$format" == '{{json .Manifest}}' ]]; then
    printf '%s\n' "$out"
    return 0
  fi
  rc=0
  out=$(_registry_query "$ref" "$format") || rc=$?
  if ((rc != 0)); then return 2; fi
  printf '%s\n' "$out"
}

# registry_digest <ref>: prints the manifest digest; same return codes.
registry_digest() {
  local out rc=0
  out=$(registry_inspect "$1" '{{json .Manifest}}') || rc=$?
  if ((rc != 0)); then return "$rc"; fi
  jq -er .digest <<< "$out" || return 2
}
