#!/usr/bin/env bash

# SPDX-License-Identifier: BSD-3-Clause
# Copyright 2026 Nitrux Latinoamericana S.C. <hello@nxos.org>

set -euo pipefail

version="${1:-latest}"
upstream_url="https://github.com/ghostty-org/ghostty.git"
public_key="RWQlAjJC23149WL2sEpT/l0QKy7hMIFhYdQOFy0Z7z7PbneUgvlsnYcV"
repo_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
build_dir="$(mktemp -d)"
trap 'rm -rf -- "$build_dir"' EXIT

# Run inside the Debian build container (or as root on a Debian build host).
apt-get update
apt-get install --yes --no-install-recommends \
    build-essential ca-certificates curl debhelper devscripts equivs git \
    jq minisign pkg-config python3 xz-utils

if [[ "$version" == latest ]]; then
    tags="$(git ls-remote --tags --refs "$upstream_url" 'vt-1.*')"
    version="$(printf '%s\n' "$tags" | sed -n 's,.*refs/tags/vt-\(1\.[0-9][0-9]*\.[0-9][0-9]*\)$,\1,p' | sort -V | tail -n 1)"
fi

# The binary package name follows SONAME 1. A new major needs packaging changes.
if [[ ! "$version" =~ ^1\.[0-9]+\.[0-9]+$ ]]; then
    echo "Expected a stable libghostty-vt 1.x version or 'latest': $version" >&2
    exit 1
fi

release_url="https://release.files.ghostty.org/libghostty-vt/$version"
cd "$build_dir"
for archive in "libghostty-vt-$version.tar.gz" "libghostty-vt-$version-deps.tar.gz"; do
    curl --fail --location --silent --show-error "$release_url/$archive" -o "$archive"
    curl --fail --location --silent --show-error "$release_url/$archive.minisig" -o "$archive.minisig"
    minisign -V -P "$public_key" -m "$archive"
    tar -xzf "$archive"
done

source_dir="$build_dir/libghostty-vt-$version"
[[ "$(cat "$source_dir/LIB_VERSION")" == "$version" ]]
cp -a "$repo_dir/debian" "$source_dir/debian"
mv "$build_dir/libghostty-vt-$version-deps" "$source_dir/vendor"

# Use the compiler required by this release; verify the official download hash.
zig_version="$(sed -n 's/.*\.minimum_zig_version = "\([^"]*\)".*/\1/p' "$source_dir/build.zig.zon")"
[[ "$zig_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
case "$(uname -m)" in
    x86_64) zig_platform=x86_64-linux ;;
    aarch64) zig_platform=aarch64-linux ;;
    *) echo 'This build script supports amd64 and arm64 hosts.' >&2; exit 1 ;;
esac
curl --fail --location --silent --show-error https://ziglang.org/download/index.json -o zig-index.json
zig_url="$(jq -er --arg version "$zig_version" --arg platform "$zig_platform" '.[$version][$platform].tarball' zig-index.json)"
zig_hash="$(jq -er --arg version "$zig_version" --arg platform "$zig_platform" '.[$version][$platform].shasum' zig-index.json)"
curl --fail --location --silent --show-error "$zig_url" -o zig.tar.xz
printf '%s  zig.tar.xz\n' "$zig_hash" | sha256sum --check -
mkdir zig
tar -xJf zig.tar.xz -C zig --strip-components=1
export PATH="$build_dir/zig:$PATH"
# Keep the build cache separate from the unpacked dependency packages.
export ZIG_GLOBAL_CACHE_DIR="$build_dir/zig-cache"

cd "$source_dir"

# Ship the notices for every bundled dependency, including Unicode data.
python3 - <<'PYTHON'
import json
import shutil
from pathlib import Path

manifest = Path('deps/libghostty-vt-third-party.json')
notices = Path('debian/third-party-licenses')
notices.mkdir()
shutil.copy2(manifest, notices / manifest.name)
for dependency in json.loads(manifest.read_text())['third_party']:
    source = Path(dependency['path']) if dependency['kind'] == 'vendored' else Path('vendor') / dependency['hash']
    found = False
    for file in source.rglob('*'):
        if file.is_file() and file.name.lower().startswith(('license', 'copying', 'notice', 'copyright')):
            destination = notices / dependency['name'] / file.relative_to(source)
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(file, destination)
            found = True
    if not found:
        raise SystemExit(f"No license notices found for {dependency['name']}")
PYTHON

current_version="$(dpkg-parsechangelog --show-field Version)"
if [[ "${current_version%-*}" != "$version" ]]; then
    dch --newversion "${version}-1" --distribution unstable --maintmaint \
        "Package libghostty-vt $version."
fi

mk-build-deps --install --remove --tool 'apt-get --yes --no-install-recommends'
# Package builds do not run upstream tests.
export DEB_BUILD_OPTIONS="${DEB_BUILD_OPTIONS:+$DEB_BUILD_OPTIONS }nocheck"
debuild --no-lintian --preserve-envvar=PATH --preserve-envvar=ZIG_GLOBAL_CACHE_DIR -b -uc -us
cp "$build_dir"/libghostty-vt*.deb "$repo_dir/"
