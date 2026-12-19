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

# Resolve the base image a course builds on.
#
# Usage: resolve-course-base.sh <course-context> <gpu-target>
#
# projects/course-base-version.txt selects one released base for every course;
# <course-context>/base-version.override.txt pins another release for one course.
# Prints key=value lines for $GITHUB_OUTPUT:
#   version=vX.Y.Z[-pre]
#   image=<registry>/auplc-base:<version>-<gpu-target>@sha256:...
#   digest=sha256:...
#
# BASE_REGISTRY overrides the registry (default ghcr.io/amdresearch).
# VERSION_FILE overrides projects/course-base-version.txt.

set -euo pipefail

# shellcheck source=lib-registry.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib-registry.sh"

if [[ $# -ne 2 ]]; then
  echo "usage: $0 <course-context> <gpu-target>" >&2
  exit 2
fi
course_dir=$1
gpu_target=$2
registry=${BASE_REGISTRY:-ghcr.io/amdresearch}
version_file=${VERSION_FILE:-projects/course-base-version.txt}

if [[ -f "$course_dir/base-version.override.txt" ]]; then
  version_file="$course_dir/base-version.override.txt"
  echo "::warning file=$version_file::Course overrides the base selected in projects/course-base-version.txt" >&2
fi
if [[ -f "$course_dir/base-version.txt" ]]; then
  echo "::warning file=$course_dir/base-version.txt::Ignored; LC selects the base in projects/course-base-version.txt" >&2
fi

version=$(sed -e 's/#.*//' -e 's/[[:space:]]//g' "$version_file" | grep -v '^$' || true)
if [[ ! "$version" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]]; then
  echo "::error file=$version_file::Set one released AUP Learning Cloud version (vX.Y.Z)" >&2
  exit 1
fi

if [[ "$gpu_target" == cpu ]]; then
  ref="$registry/auplc-default:$version"
else
  ref="$registry/auplc-base:$version-$gpu_target"
fi
# Pin the digest so a re-pushed tag cannot change the base mid-run.
rc=0
digest=$(registry_digest "$ref") || rc=$?
if ((rc == 1)); then
  echo "::error file=$version_file::Base image $ref is not published" >&2
  exit 1
elif ((rc != 0)); then
  echo "::error::Could not look up base image $ref in the registry" >&2
  exit 1
fi

echo "version=$version"
echo "image=$ref@$digest"
echo "digest=$digest"
