#!/bin/bash
# Fetch everything the source build needs and write it as an orig tarball plus
# one component, so dpkg-buildpackage builds offline:
#
#   openbao-plugin-secrets-github_<v>.orig.tar.gz
#       upstream's source, as a Go module
#   openbao-plugin-secrets-github_<v>.orig-vendor.tar.gz
#       every dependency, from "go mod vendor"
#
# BUILT FROM SOURCE, NOT REPACKAGED. Upstream publishes release binaries and
# an OCI image, and this package uses neither. OpenBao 2.7 can fetch a plugin
# from an OCI registry at boot, which is exactly the dependency on ghcr.io
# that the trivy mirror was built to remove - so a plugin reaches a host here
# the way every other binary does, as a package from this estate's own
# registry, pinned by version and by checksum. The checksum matters twice for
# a plugin: OpenBao's catalog records a sha256 and refuses to load a binary
# that does not match it.
#
# THE SOURCE AND THE DEPENDENCIES ARE VERIFIED BY GO'S CHECKSUM DATABASE,
# sum.golang.org, which is an append-only public log - a much stronger check
# than a sum fetched from the same place as the file it covers. Their sums, as
# the log gave them, are recorded in debian/upstream/go-sums.
#
# THE TOOLCHAIN IS VERIFIED THE SAME WAY, SOMEWHERE ELSE: it is an apt package
# from this estate's own registry, built by the golang-toolchain repository,
# which fetches the golang.org/toolchain module and checks it against that very
# log before packaging it. So the transparency log still covers these bytes;
# the verification happens once, there, instead of during every build here, and
# this build needs no network for it.
#
# WHICH FORK. The module path is rknightion's, not martinbaillie's, and the
# two share a history: rknightion's fork carries the OpenBao SDK port and
# restarted its own versioning at 0.1.0, so the v1.x and v2.x tags still
# reachable in that history are martinbaillie's and NOT newer releases of
# this. "go list -m -versions" is the list that counts, and it is the one this
# script fetches against.
#
# THE UPSTREAM COMMIT IS RECORDED, in debian/upstream/commit, because the
# plugin's own "info" endpoint has a slot for it and a module zip carries no
# VCS metadata to fill it. The module proxy reports the tag's commit in its
# Origin field; that hash is the source's real identity, so it is kept rather
# than left empty or filled in with the tag name pretending to be a hash.
set -euo pipefail

version="${1:?usage: $0 <upstream-version>}"
here="$(cd "$(dirname "$0")" && pwd)"
out="$here/../.."
module="github.com/rknightion/openbao-plugin-secrets-github"
name="openbao-plugin-secrets-github"
work="$(mktemp -d)"
trap 'chmod -R u+w "$work"; rm -rf "$work"' EXIT

# WHICH GO, read from debian/control rather than written out here, so the
# toolchain is declared in one place only: apt installs what Build-Depends
# names, this uses what apt installed, and debian/rules reads the same line the
# same way. Ubuntu's versioned golang packages install outside PATH, under
# /usr/lib/go-<x.y>/bin, so the directory has to be named rather than found.
golang_pkg="$(grep -oE '\bgolang-1\.[0-9]+' "$here/control" | head -1 || true)"
if [ -z "$golang_pkg" ]; then
    echo "FATAL: debian/control's Build-Depends names no golang-1.<x>, so this" >&2
    echo "script cannot tell which toolchain apt was asked for." >&2
    exit 1
fi
GOROOT="/usr/lib/go-${golang_pkg#golang-}"
if [ ! -x "$GOROOT/bin/go" ]; then
    echo "FATAL: ${golang_pkg} is not installed - no ${GOROOT}/bin/go." >&2
    echo "Install this package's build dependencies first." >&2
    exit 1
fi
export GOROOT
export PATH="$GOROOT/bin:$PATH"
go version >&2

# THE TOOLCHAIN FLOOR IS CHECKED HERE TOO, and not left to the first confusing
# refusal. Upstream's go.mod carries "go 1.27.5", which GOTOOLCHAIN=local
# enforces on every command - "go mod download" included - so an older 1.27
# fails this script with a message about the module rather than about the
# toolchain. Measured 2026-12-24 against Ubuntu's golang-1.27-go 1.27.1-1.
floor="$here/upstream/go-floor"
want="$(sed -n 's/^go \([0-9.]*\)$/\1/p' "$floor" 2>/dev/null || true)"
if [ -n "$want" ]; then
    have="$(go env GOVERSION | sed 's/^go//')"
    oldest="$(printf '%s\n%s\n' "$want" "$have" | sort -V | head -1)"
    if [ "$oldest" != "$want" ]; then
        echo "FATAL: upstream needs go >= $want and $GOROOT is $have." >&2
        echo "The archive's golang-1.27 is too old; this estate's own" >&2
        echo "golang-1.27 package is the one that satisfies it." >&2
        exit 1
    fi
fi

export GOPATH="$work/gopath" GOMODCACHE="$work/gopath/pkg/mod"
export GOFLAGS=-modcacherw GOTOOLCHAIN=local
export GOPROXY=https://proxy.golang.org GOSUMDB=sum.golang.org
export SOURCE_DATE_EPOCH
SOURCE_DATE_EPOCH="$(dpkg-parsechangelog -l "$here/changelog" -STimestamp)"

# Reproducible archives, dated from debian/changelog rather than 1970.
pack() { # <directory under $work> <output>
    tar -C "$work" --sort=name --owner=0 --group=0 --numeric-owner \
        --mtime="@$SOURCE_DATE_EPOCH" -cf - "$1" | gzip -n > "$2"
    echo "wrote $(basename "$2")" >&2
}

mkdir -p "$here/upstream"
echo "fetching ${module}@v${version}" >&2
download="$(go mod download -json "${module}@v${version}")"

dir="$(printf '%s' "$download" | sed -n 's/^\t"Dir": "\(.*\)",$/\1/p')"
test -n "$dir" || { echo "FATAL: the proxy reported no Dir for ${module}@v${version}." >&2; exit 1; }
cp -r "$dir" "$work/${name}-${version}"
chmod -R u+w "$work/${name}-${version}"

printf '%s' "$download" |
    sed -n 's/^\t"\(Path\|Version\|Sum\)": "\(.*\)",$/\2/p' |
    paste - - - > "$here/upstream/go-sums"

# The floor upstream declares, recorded so the check above has something to
# read and so a bump that raises it is visible in the diff rather than only in
# a build failure.
sed -n 's/^\(go [0-9.]*\)$/\1/p' "$work/${name}-${version}/go.mod" \
    | head -1 > "$here/upstream/go-floor"

# The tag's commit, for the version string. Taken from the proxy's Origin
# block, and REFUSED IF ABSENT rather than defaulted: a blank here would be
# built into a binary that claims to be from commit "" instead of saying it
# does not know.
commit="$(printf '%s' "$download" | sed -n 's/^\t\t"Hash": "\(.*\)",$/\1/p')"
if [ -z "$commit" ]; then
    echo "FATAL: the proxy reported no Origin.Hash for ${module}@v${version}," >&2
    echo "so the upstream commit cannot be recorded. Read what it did return" >&2
    echo "before working around this." >&2
    exit 1
fi
printf '%s\n' "$commit" > "$here/upstream/commit"
echo "upstream commit ${commit}" >&2

echo "vendoring dependencies" >&2
# THE ORIG TARBALL IS THE PROXY'S TREE, UNTOUCHED, so the sums recorded in
# debian/upstream/go-sums still describe it. The vendor component is made from
# a copy, because "go mod vendor" writes into the tree it is run in and
# "go build -mod=vendor" holds vendor/modules.txt and go.mod to each other.
#
# There are no debian/patches today. When there are, vendor from a PATCHED
# copy: vendoring from the unpacked tree would ship the very version a patch
# exists to replace.
if [ -s "$here/patches/series" ]; then
    echo "FATAL: debian/patches/series is not empty, but this script vendors" >&2
    echo "from an unpatched tree. See the note above and patch a copy first." >&2
    exit 1
fi
cp -r "$work/${name}-${version}" "$work/patched"
# go mod verify first, so a dependency whose sum does not match the checksum
# database fails here rather than in a build log.
(cd "$work/patched" && go mod verify && go mod vendor && mv vendor "$work/vendor")

pack "${name}-${version}" "$out/${name}_${version}.orig.tar.gz"
pack vendor "$out/${name}_${version}.orig-vendor.tar.gz"
