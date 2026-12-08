# stack4ops/pkgs

Nix packages and the NixOS modules that run them.

This repository holds the *sources*: a package derivation and, where the thing
is a service, the NixOS module that runs it. It does not build container
images. Those live in [stack4ops/images](https://github.com/stack4ops/images),
which consumes the overlay from here.

The split follows ADR-010. The short version: a package and its NixOS module
version together and belong in one tree, the way nixpkgs keeps `pkgs/` and
`nixos/modules/` together. An image is a downstream artefact of a package, has
a different release cadence and a different failure mode, and gets its own
repository.

## Contents

| Path | What |
|---|---|
| `pkgs/zot.nix` | the zot binary (`buildGo127Module`, minimal build, no extensions, `CGO_ENABLED=0` -- static) |
| `pkgs/zot-sbom.nix` | CycloneDX SBOM of the modules linked into that binary -- see [SBOM](#sbom) |
| `pkgs/sbom-normalize.jq` | turns a `cyclonedx-gomod bin` SBOM into the supplementary-SBOM convention |
| `modules/zot.nix` | `services.zot` -- DynamicUser, systemd hardening, htpasswd via `LoadCredential` |
| `overlay.nix` | exposes `pkgs.zot` |
| `renovate.json` | the version bump, including the `nix-update` hash fixup -- see [Updating zot](#updating-zot) |
| `tests/module-config.nix` | assertions on the generated config and unit |
| `tests/zot-referrers.nix` | behavioural test of the module, in a systemd-nspawn container |
| `tests/zot-sbom.nix` | the SBOM checked against `go version -m` of the binary |
| `pkgs/go-vex.nix` | OpenVEX of the known vulnerabilities a Go package's code reaches (govulncheck) -- see [VEX](#vex) |
| `pkgs/vex-normalize.jq` | puts identities, the database date and SBOM-style purls into govulncheck's OpenVEX |
| `pkgs/govulndb.nix` | the Go vulnerability database snapshot, from the `govulndb` flake input |
| `tests/go-vex.nix` | a VEX checked against the binary and the snapshot |

## Outputs

```
overlays.default                 # pkgs.zot, pkgs.zot-sbom, pkgs.zot-vex, pkgs.govulndb
nixosModules.zot                 # services.zot
nixosModules.default             # = nixosModules.zot
packages.x86_64-linux.zot          # the binary
packages.x86_64-linux.default      # = zot
packages.x86_64-linux.zot-aarch64  # the same binary, cross-compiled
packages.x86_64-linux.zot-sbom     # SBOM of zot: $out/sboms/zot.json
packages.x86_64-linux.zot-aarch64-toolchain  # the cross Go zot-aarch64 is built with, for the binary cache
packages.x86_64-linux.zot-vex-govulncheck    # the govulncheck zot-vex runs, for the binary cache
packages.x86_64-linux.zot-sbom-aarch64  # SBOM of zot-aarch64
packages.x86_64-linux.zot-vex      # OpenVEX of zot: $out/vex/zot.openvex.json
packages.x86_64-linux.zot-vex-aarch64   # OpenVEX of zot-aarch64
apps.x86_64-linux.default          # run the registry
devShells.x86_64-linux.default     # zot, htpasswd, nix-update, go, govulncheck
checks.x86_64-linux.zot-module-config
checks.x86_64-linux.zot-referrers
checks.x86_64-linux.zot-sbom
checks.x86_64-linux.zot-vex
```

**One system, on purpose.** `systems` is `[ "x86_64-linux" ]`. aarch64 used to
be in that list, served by binfmt emulation, and it cost an hour per build:
`go test` compiles a test binary before running it, and compiling under
qemu-user is where the time goes.

zot is pure Go, so the right tool is cross-compilation, and that is what
`zot-aarch64` is -- `pkgsCross.aarch64-multiplatform.zot`, an **x86_64-linux
derivation producing an aarch64 binary**, built at native speed on this one
system. It also settles the test question by itself: nixpkgs runs no check
phase for a cross build, because the resulting test binary cannot execute on
the build machine.

That attribute is not what [stack4ops/images](https://github.com/stack4ops/images)
consumes -- it applies `overlays.default` to its own nixpkgs and reaches for
`pkgsCross` there. It exists as the canary, so a zot release that pulls in cgo
and breaks the cross path fails here, in the repository that owns the package,
rather than one step downstream in the image build.

## Use it

As a NixOS consumer:

```nix
{
  inputs.stack4ops-pkgs = {
    url = "github:stack4ops/pkgs";
    inputs.nixpkgs.follows = "nixpkgs";
  };

  # in the host configuration
  imports = [ inputs.stack4ops-pkgs.nixosModules.zot ];
  nixpkgs.overlays = [ inputs.stack4ops-pkgs.overlays.default ];

  services.zot = {
    enable = true;
    htpasswdFile = config.age.secrets.zot-htpasswd.path;
    pushUsers = [ "argunix" ];
  };
}
```

Note that the module and the overlay are separate imports. The module defaults
`services.zot.package` to `pkgs.zot`, which only exists once the overlay is
applied; set `package` explicitly if you would rather not apply it.

Just the binary:

```sh
nix build github:stack4ops/pkgs#zot
./result/bin/zot --version
```

The binary is built with `subPackages = [ "cmd/zot" ]` -- the core registry as
defined by the OCI Distribution Specification, without extensions. The
Referrers API is part of that core, so SBOM and signature discovery works; the
extensions add the web UI, GraphQL search, CVE scanning and friends. The `tags`
line in `pkgs/zot.nix` turns them on.

## Updating zot

Renovate notices a release and bumps the annotated `version` in
`pkgs/zot.nix`. It cannot compute `src.hash` or `vendorHash`: both are
fixed-output hashes, and a fixed-output derivation needs its hash *before* it
is allowed to fetch anything. No amount of Nix evaluation produces them either
-- evaluation has no network at all. The hashes have to come from somewhere
that is allowed to build.

That somewhere is `nix-update`, run as a `postUpgradeTasks` command: Renovate
executes it after applying the update and before committing, so the corrected
hashes land in the *same* commit and the pull request is correct on its first
build. There is no fixup commit and therefore no race between a fixup landing
and automerge firing.

This works because Renovate runs as a service on the argunix coordinator, a
NixOS host where `nix` and `nix-update` simply exist. The GitHub-Actions-hosted
bot it replaced could not do this without a purpose-built container image.

Three pieces of configuration, in two places:

**On the host** (`renovate.nix` on the coordinator) -- these are self-hosted
options, ignored in a repository config:

```nix
services.renovate = {
  runtimePackages = [ pkgs.nix pkgs.nix-update ];
  settings.allowedCommands = [
    "^nix-update --flake --version [0-9][0-9a-zA-Z.-]* [a-zA-Z0-9_-]+$"
  ];
};
```

**Here**, in `renovate.json`:

```json
{
  "packageRules": [
    {
      "matchDepNames": ["project-zot/zot"],
      "postUpgradeTasks": {
        "commands": ["nix-update --flake --version {{{newVersion}}} zot"],
        "fileFilters": ["pkgs/zot.nix"],
        "executionMode": "update"
      }
    }
  ]
}
```

`allowedCommands` is an allowlist of regular expressions; a command that does
not match is **silently not run**. The anchors matter. Note also that since
Renovate 43 these commands no longer run inside a shell, which is why the
command above is plain argv -- a command using `&&` or a pipe would fail
quietly and need `allowShellExecutorForPostUpgradeCommands`.

`fileFilters` restricts what gets committed after the command runs; anything
touched outside that list is discarded. `nix-update` writes only
`pkgs/zot.nix`.

### When a pull request arrives with stale hashes anyway

The symptom is a red `argunix: evaluation` on a `src.hash` mismatch, with
nothing pointing at the cause. Check, in order: that `nix-update` is on the
Renovate service's PATH; that the templated command matches the
`allowedCommands` regex exactly; and that `fileFilters` covers `pkgs/zot.nix`.
A run with `LOG_LEVEL=debug` says which of the three it is.

Meanwhile, and whenever it misbehaves, the manual path is one command:

```sh
nix develop
nix-update --flake --version <new version> zot
```

Commit that onto the Renovate branch and the next argunix build is green.

## SBOM

`zot-sbom` is a CycloneDX 1.6 SBOM of the Go modules linked into the zot
binary, built as a derivation of its own next to the package. The layout is the
one DevGuard uses for the Go tools it ships, so its scanner, argunix and any
other reader that follows the convention pick it up the same way:

- the document is at `$out/sboms/zot.json`;
- `metadata.component.name` is the binary's path inside the image, without the
  leading slash (`nix/store/<hash>-zot-<version>/bin/zot`) -- that is how a
  reader ties the SBOM to the file it describes, wherever the SBOM itself lies;
- an image that wants it lists it next to `zot`, and `/sboms/zot.json` appears
  as a symlink into this store path.

It is generated by `cyclonedx-gomod bin` from the build info the Go linker
wrote into the finished binary, so it lists exactly the modules linked into
*this* binary, plus the standard library as `pkg:golang/stdlib@<version>`. Not
the go.sum or vendor superset, no network, no source tree.

A derivation of its own rather than a `postInstall` in `pkgs/zot.nix`, for the
same reasons DevGuard gives: the binary stays exactly what `pkgs/zot.nix`
builds, a change to the SBOM tooling rebuilds only the SBOM, the generator
never enters zot's build closure, and `pkgs/zot.nix` stays a plain package.

Consuming it in an image, from whichever package set the image is built from
(native or `pkgsCross`):

```nix
copyToRoot = buildEnv {
  name = "zot-image-root";
  paths = [ zot zot-sbom cacert ];
  pathsToLink = [ "/bin" "/etc" "/sboms" ];
};
```

`checks.<system>.zot-sbom` compares it with `go version -m` of the binary on
every evaluation.

## VEX

`zot-vex` says, for every known vulnerability in a module linked into zot,
whether zot's code can reach it, produced by `govulncheck` in source mode and
written in two formats with the same statements:

| File | Format | Purpose |
| --- | --- | --- |
| `$out/vex/zot.cdx.json` | CycloneDX 1.6 VEX | what gets attested (`https://cyclonedx.org/vex`) and the admission side reads |
| `$out/vex/zot.openvex.json` | OpenVEX 0.2.0 | govulncheck's own statement, normalised; the CycloneDX one is checked against it |

- `affected` -- the vulnerable function is reachable from zot's code;
- `not_affected` with `vulnerable_code_not_in_execute_path` -- the vulnerable
  package is imported, the vulnerable function is never called;
- `not_affected` with `vulnerable_code_not_present` -- the module is required,
  the vulnerable package is not even imported.

Source mode because zot is linked with `-s -w`: without a symbol table,
govulncheck's binary mode can only report every vulnerability of every linked
module, which is the SBOM again. What is analysed is read from the binary's
own build info -- package path, `GOOS`/`GOARCH`, cgo, build tags -- and the
sources are zot's vendored modules, so the analysis runs offline in the
sandbox on exactly the code that was built.

**Dated by the database, not by the build.** A VEX is only true as of the
vulnerability database it was checked against, so that database is an input:
`govulndb`, a snapshot locked as the flake input of that name. The document's
`timestamp` is the snapshot's own `modified`. Same source, same snapshot, same
bytes -- `nix build .#zot-vex --rebuild` checks it.

**Freshness is a pin bump.** vuln.go.dev publishes the database as one zip
under a URL whose content changes daily, which no fixed-output fetch can pin.
The snapshot repository `stack4ops/govulndb` commits each new state of it, and
Renovate moves the `govulndb` input to the newest commit every night,
automerged once `checks.zot-vex` is green (a `packageRules` entry of its own in
`renovate.json`; nixpkgs stays on the weekly lock maintenance). By hand:

```sh
nix flake update govulndb
```

Only the `*-vex` derivations rebuild; zot, its SBOM and every image digest stay
as they are.

**Not part of the image.** Unlike `zot-sbom` it is not listed in `copyToRoot`:
it changes with every snapshot, and an image carrying it would change digest
daily without any change in what it runs. It belongs next to the image as an
attestation of the image's digest, re-attested when the document changes.

**CycloneDX mapping** (`pkgs/vex-cyclonedx.jq`): `affected` becomes
`exploitable`, `not_affected` stays, and the justifications become
`code_not_reachable` and `code_not_present`. The vulnerability `id` is the Go
database's (`GO-2025-3487`); CVE and GHSA aliases are `references`, so a
finding known by its CVE still finds its statement. The affected modules are
listed as components with their purl as `bom-ref`, so every `affects[].ref`
resolves inside the document and matches the SBOM component of the same purl.
Each vulnerability carries a `ratings` entry from the GitHub advisory among
its aliases -- `severity` (`MODERATE` becomes `medium`) and the CVSS vector --
because the Go database assigns no severity and admission policies count
exploitable findings by it. Without such an advisory the rating is
`unknown`, explicitly. The document's `timestamp` is when the snapshot was
checked (`checked.json` in stack4ops/govulndb), not when the database last
changed; that one is `go:vulndb-modified`.

`metadata.properties` records the platform the analysis ran for (`go:GOOS`,
`go:GOARCH`, `go:CGO_ENABLED`, and `go:-tags` if any), read from the binary:
build constraints decide which code exists, so an arm64 document is a
statement about arm64 even when its findings match amd64's.

The `serialNumber` is a UUIDv8 over the sha256 of the rest of the document:
same statements, same serial and same bytes; a database bump that changes a
statement changes the serial, which is how argunix knows to attest again.

`pkgs/go-vex.nix` is generic: `callPackage ./pkgs/go-vex.nix { package = <a Go
package>; }` gives the same for any package built with `buildGoModule`.

`checks.<system>.zot-vex` (`tests/go-vex.nix`) checks the documents against the
binary, the snapshot and each other -- the CycloneDX one must carry exactly
the OpenVEX statements under the mapping above: govulncheck's placeholders replaced, purls in the
SBOM's spelling (`pkg:golang/golang.org/x/net@v0.61.0`,
`pkg:golang/stdlib@1.27.4`), dated by the snapshot, and every statement about
a module linked into zot at the version linked in.

## Tests

`tests/module-config.nix` reads what the module *generates* -- the zot config
file and the systemd unit, both straight out of the evaluation -- and asserts
on the things that break silently: the port as a string rather than a number
(zot rejects a number at startup with an unhelpful message), the
`/run/credentials/zot.service/htpasswd` path rather than a `%d` specifier zot
would never expand, `deleteReferrers = false`, anonymous pull, `DynamicUser`,
`StateDirectory`, `ProtectSystem`, and that both of the module's own assertions
fire when they should.

It is a plain derivation, so it needs no builder capabilities at all, and it is
where the hardening directives are asserted -- a container applies some of them
differently, so the generated unit is the honest place to check them.

```sh
nix build .#checks.x86_64-linux.zot-module-config
```

`tests/zot-referrers.nix` is the behavioural half: run the module, push an
artifact, attach a referrer and assert it is discoverable through the *native*
`/v2/<name>/referrers/<digest>` endpoint rather than only through oras'
fallback to the Referrers Tag Schema. That distinction is the reason this
registry was chosen (ADR-006), so it is the assertion that carries the weight.

Its node is a **systemd-nspawn container**, not a virtual machine. It needs no
`/dev/kvm` -- only a builder that advertises `uid-range`:

```nix
nix.settings = {
  auto-allocate-uids = true;
  extra-experimental-features = [ "auto-allocate-uids" "cgroups" ];
  extra-system-features = [ "uid-range" ];
};
```

`uid-range` gives the build root inside a user namespace with 65536 UIDs,
which is what nspawn needs; `auto-allocate-uids` is a prerequisite of it, and
both the setting and the experimental feature have to be present or the
generated `nix.conf` fails validation. Use `extra-system-features`, not
`system-features`: the latter replaces Nix's defaults and silently drops
`nixos-test` and `kvm` along with them.

```sh
nix build .#checks.x86_64-linux.zot-referrers -L
```

On a shared-vCPU cloud instance with no KVM at all this completes in about six
seconds, boot included.

Two things to know about it:

**It must stay x86_64 only, and the merge gate is why.** The derivation
requires the `nixos-test` feature, and argunix counts that feature only on a
builder whose *native* system matches -- a builder serving aarch64 through
binfmt cannot run an aarch64 container test meaningfully, so it is refused
rather than scheduled. Were this check exposed for aarch64 with no native
aarch64 builder enrolled, the job would land in `SkippedNoBuilder`, which
counts as interrupted, which turns `argunix: evaluation` to Error. Permanently
red, on the one status that gates merges.

Cross-compilation does not help here and is the one place it cannot: a
behavioural test has to *execute*, not just compile. So this is the single
attribute that still waits on real aarch64 hardware. Widen it the day a native
aarch64 builder advertising `uid-range` exists, and not before.

**What a container cannot do**, recorded so a future assertion is not written
against it: no custom kernel, no setuid (the Nix sandbox forbids it, so
`security.wrappers` is disabled on the test node), no ACLs on the build
filesystem (hence `networking.resolvconf.enable = false` there), and systemd
hardening that is applied selectively depending on the container's privileges.
A module that genuinely needs any of those belongs in a VM test.

Note for whoever enrols a builder: the test driver's closure still pulls QEMU
and its VM networking stack even for a container-only run. That is roughly a
quarter of a gigabyte of download that never executes, which matters on a
disk-constrained builder with pressure-triggered GC.

## Builds and the merge gate

**There is no CI in this repository.** No `.github` directory, no workflows.
argunix watches it, evaluates the flake and builds every attribute under
`packages`, `checks` and `devShells` -- which is both tests above, on real
builders with capabilities a hosted runner does not have.

argunix posts commit statuses back to the forge. Three contexts appear:

| Context | What it is |
|---|---|
| `argunix: evaluation` | the rollup over the whole evaluation |
| `argunix: <attr path>` | one per job, e.g. `argunix: checks.x86_64-linux.zot-referrers` |
| `argunix: registry · <target>` | publishing effects; none in this repository |

**Branch protection requires `argunix: evaluation`, and nothing else.** Two
reasons, both load-bearing:

- It is the only stable name. A per-job context contains the attribute path,
  so requiring one of those and later renaming or removing that check means
  the required status never appears again and every pull request blocks
  forever.
- Despite the name it is not the evaluation's status, it is the rollup:
  pending while builds run, then Success only if no job failed and none was
  interrupted. A job that found no matching builder counts as interrupted and
  the status goes to Error, so an unbuildable check cannot read as green.

Above a threshold (100 jobs by default) argunix collapses to that single
rolling status and suppresses the per-job ones. This repository is far below
it, so both appear -- but because the gate is the rollup, it behaves the same
either way.

These are **commit statuses**, not the Checks API, so they appear in the merge
box at the bottom of a pull request and *not* in its "Checks" tab. That is the
usual reason someone concludes argunix posts nothing. The forge token needs
`Commit statuses: read/write`.

Nothing here carries `meta.image-format`, so argunix publishes nothing from
this repository -- it evaluates, builds and reports. Publishing happens one
step later in [stack4ops/images](https://github.com/stack4ops/images), which
consumes this repository's overlay.