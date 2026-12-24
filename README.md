# `openbao-plugin-secrets-github`, packaged

An OpenBao external secrets engine that answers a read with a GitHub App
installation token, packaged for this estate's own Debian registry.

## Why this exists

A deploy key can never carry the `workflows` permission. So a mirror push
that touches `.github/workflows` is refused, and the only credential that
can do it is a GitHub App installation token. This engine is what keeps that
capability short-lived: the App's private key stays inside OpenBao, and a
caller gets a token that expires in an hour carrying only the permissions
its permission set names.

## What is built, and from what

Upstream is `rknightion/openbao-plugin-secrets-github`, which carries the
OpenBao SDK port of `martinbaillie`'s original `vault-plugin-secrets-github`.
The two share a history, so **the `v1.x` and `v2.x` tags reachable from it are
the original's and not newer releases of this one** - the fork restarted at
`v0.1.0`. `debian/watch` matches only tags beginning `0` for that reason, and
`go list -m -versions` is the list that counts.

The source comes from the Go module proxy and is verified against
`sum.golang.org`, an append-only public log - a stronger check than a sum
fetched from the same place as the file it covers. `debian/orig-source.sh`
records what the log gave in `debian/upstream/go-sums`, the tag's real commit
in `debian/upstream/commit`, and upstream's declared toolchain floor in
`debian/upstream/go-floor`.

Nothing is fetched at build time: the dependencies arrive as a second orig
component from `go mod vendor`, and the build runs with `GOPROXY=off`.

### The toolchain is a floor, not a preference

Upstream's `go.mod` says `go 1.27.5`, and the toolchain enforces that rather
than advising it. Measured 2026-12-24 against Ubuntu's `golang-1.27-go`
1.27.1-1:

```text
go: go.mod requires go >= 1.27.5 (running go 1.27.1; GOTOOLCHAIN=local)
```

Every command refuses, `go mod download` included - so the archive's 1.27
cannot even fetch this, let alone build it. The `golang-1.27` package in this
estate's own registry is 1.27.5-1 and is the only toolchain on the fleet that
satisfies it. `debian/control` names it once; `debian/rules`,
`debian/orig-source.sh` and `.forgejo/build-check` all read that one line.

## Registering it, which this package deliberately does not do

Installing the binary is not the same as letting the server load it. The
catalog decides what may be loaded, and writing to it needs a token that
reaches `sys/plugins/catalog` - a token able to register one binary is able
to register any binary. So registration is a by-hand step beside
`operator init`, for the same reason `roles/openbao` does not initialize
either.

Read the checksum from the installed file, never from a note beside it:

```sh
sha256sum /usr/lib/openbao/plugins/openbao-plugin-secrets-github
bao plugin register -sha256=<that value> \
    secret openbao-plugin-secrets-github
```

`roles/openbao_github` in `bobbalisa_public` does the mount and the
configuration once the plugin is in the catalog.

### The directory must exist before the service starts

Measured against OpenBao 2.7.4 on 2026-12-24: a configuration naming a
`plugin_directory` that is not there is refused outright.

```text
Error creating KMS plugin catalog: expand plugin directory:
lstat /usr/lib/openbao/plugins: no such file or directory
```

On a host whose seal is transit that would be a service that does not come
back, so `roles/openbao` makes the directory long before it writes the
configuration. This package ships it too, which is belt and braces rather
than redundancy: the role must not depend on a package install having
happened first.

`plugin_directory` is read **at startup only**. It is not among the options a
`SIGHUP` reprocesses, so adding it costs a restart.

### Root-owned and not writable by the server

The directory is `0755 root:root` and the plugin `0755`. Upstream asks for a
writable directory only so it can download plugins into it, which this estate
does not do - there is no `plugin_auto_download` anywhere in the role. A
daemon that cannot write the directory it loads executables from is one fewer
way for a compromised daemon to gain a new one.

## Building it here

```sh
.forgejo/build-check 26.10      # build, lintian, autopkgtest, trivy
```

Run it in a throwaway `ubuntu:26.10` container, never in your own shell. CI
runs the same script with `REGISTRY_SERIES` set, so the registry only ever
receives the exact `.deb` that passed those checks.

To take a new upstream release:

```sh
dch --newversion <new>-1 ...            # edit debian/changelog first
debian/orig-source.sh <new>             # re-pin the sums and the commit
```

`uscan --report` says whether there is one. It notifies; it does not fetch.
