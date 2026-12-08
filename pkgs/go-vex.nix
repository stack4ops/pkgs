# A VEX document for a Go package: which known vulnerabilities in the modules
# linked into its binary are reachable from its code, according to
# govulncheck's call-graph analysis, against one pinned snapshot of the Go
# vulnerability database. Written twice, same statements, two formats:
#
#   $out/vex/<name>.openvex.json   what govulncheck produces, normalised
#   $out/vex/<name>.cdx.json       CycloneDX 1.6 VEX, derived from the above
#
# The CycloneDX one is what gets attested: it is the format the admission
# side reads, and the one the SBOM is in, so a single toolchain covers both.
# The OpenVEX one stays because it is the analysis as govulncheck stated it,
# and the CycloneDX document is checked against it (tests/go-vex.nix).
#
# Generic over the package -- `callPackage ./go-vex.nix { package = zot; }` --
# because nothing in it is zot-specific: what to analyse is read from the
# finished binary.
#
# WHY SOURCE MODE: the binaries here are linked with `-s -w`, which drops the
# symbol table. Without symbols govulncheck's binary mode reports a
# vulnerability for every module the binary depends on, which is the SBOM again
# rather than an analysis. Source mode type-checks the package and walks its
# call graph, and only that tells "linked" from "called".
#
# WHAT IS ANALYSED IS WHAT WAS BUILT. The package path, the target platform,
# cgo and the build tags all come from the binary's own build info
# (`go version -m`, which reads and never executes), not from attributes of the
# derivation that could drift from it. The module sources are the package's
# vendored modules (`goModules`), the same tree its build compiled -- so the
# analysis runs offline, in the sandbox, on exactly the code in the binary.
#
# WHY A PINNED DATABASE: a VEX is only true as of the database it was checked
# against. Taking that database as an input -- govulndb, a snapshot locked as
# a flake input -- makes this a pure function of source, modules and
# snapshot: reproducible, cacheable, and dated by the snapshot rather than by
# the clock. Freshness is a separate concern, handled by bumping the pin; this
# derivation then rebuilds and nothing else does, since the document is not
# part of the package or of any image's layers.
#
# WHAT THE NORMALISER CHANGES (pkgs/vex-normalize.jq): govulncheck's
# placeholders ("Unknown Author", "Unknown Product") become real identities;
# the timestamp becomes the snapshot's `modified` instead of the wall clock;
# purls are written the way the SBOM writes them, so a consumer can match a
# statement to a component; and the @id is recomputed over the result.
# pkgs/vex-cyclonedx.jq then rewrites that result as CycloneDX; how the two
# vocabularies map is explained there.
{
  lib,
  runCommand,
  pkgsBuildBuild,
  govulndb,
  package,
  name ? package.pname,
  author ? "stack4ops/pkgs",
}:

let
  binary = lib.getExe package;

  # A Go of the same minor version as the one the package was built with, but
  # native: built for and targeting the build machine. govulncheck runs it to
  # list packages, and it must be new enough for the module's `go` directive.
  #
  # Not `package.go` itself: in a cross package set that is a compiler
  # *targeting* the cross platform. Building govulncheck with it would produce
  # a govulncheck for that platform, which cannot run here; and it is a
  # derivation the binary cache does not have. The analysis does not need a
  # cross compiler anyway -- it reads GOOS/GOARCH from the environment, and
  # every Go can list and type-check packages for every platform.
  goAttr = "go_" + lib.replaceStrings [ "." ] [ "_" ] (lib.versions.majorMinor package.go.version);
  go =
    pkgsBuildBuild.${goAttr}
      or (throw "go-vex: no ${goAttr} in nixpkgs for ${package.name}, built with Go ${package.go.version}");

  # govulncheck type-checks with the go/types it was compiled with, which
  # rejects language features newer than itself. Building it with that same
  # Go keeps the two from drifting apart when the package moves to a newer Go
  # than nixpkgs' default.
  #
  # nixpkgs builds govulncheck with `buildGoLatestModule`; older revisions
  # took `buildGoModule`. Whichever argument the package declares is the one
  # overridden, so a nixpkgs bump that renames it does not break evaluation.
  govulncheck =
    let
      pkg = pkgsBuildBuild.govulncheck;
      builder = pkgsBuildBuild.buildGoModule.override { inherit go; };
      args = lib.functionArgs pkg.override;
      arg =
        lib.findFirst (a: args ? ${a})
          (throw "go-vex: govulncheck in this nixpkgs takes neither buildGoLatestModule nor buildGoModule")
          [
            "buildGoLatestModule"
            "buildGoModule"
          ];
    in
    pkg.override { ${arg} = builder; };
in
runCommand "${name}-vex-${package.version}"
  {
    nativeBuildInputs = [
      govulncheck
      go
      pkgsBuildBuild.jq
    ];

    passthru = {
      # govulncheck too, so the flake can expose it as a job of its own:
      # it is built here with a matching Go, so no public cache has it,
      # and as a mere build input it would never reach ours.
      inherit binary govulndb govulncheck;
      document = "vex/${name}.openvex.json";
      cyclonedx = "vex/${name}.cdx.json";
    };

    meta = {
      description = "OpenVEX and CycloneDX VEX of the known vulnerabilities reachable from ${name} ${package.version}";
      inherit (package.meta) platforms;
    };
  }
  ''
    export HOME="$TMPDIR" GOTOOLCHAIN=local GOPROXY=off GOWORK=off GOFLAGS=-mod=vendor

    info=$(go version -m ${lib.escapeShellArg binary})
    # One value of a `build KEY=VALUE` line of the build info.
    setting() {
      printf '%s\n' "$info" | awk -v k="$1" '
        $1 == "build" { i = index($2, "="); if (substr($2, 1, i - 1) == k) print substr($2, i + 1) }'
    }
    pkg=$(printf '%s\n' "$info" | awk '$1 == "path" { print $2 }')
    mod=$(printf '%s\n' "$info" | awk '$1 == "mod" { print $2 }')
    [ -n "$pkg" ] && [ -n "$mod" ] || { echo "no Go build info in ${binary}" >&2; exit 1; }

    export GOOS=$(setting GOOS) GOARCH=$(setting GOARCH) CGO_ENABLED=$(setting CGO_ENABLED)
    tags=$(setting -tags)

    cp -r --no-preserve=mode ${package.src} src
    rm -rf src/vendor
    cp -r --no-preserve=mode ${package.goModules} src/vendor
    cd src

    # Exits 0 with -format openvex whatever it finds; a non-zero exit is a
    # failed analysis and must fail the build.
    govulncheck -db "file://${govulndb}/db" -format openvex \
      ''${tags:+-tags "$tags"} "$pkg" > "$TMPDIR/raw.json"

    # Dated by when the snapshot was CHECKED, not by when the database last
    # changed: the question a consumer asks is how recently these statements
    # were checked, and the Go database can go days without a change. An
    # older snapshot without checked.json falls back to `modified`.
    modified=$(jq -er .modified ${govulndb}/db/index/db.json)
    checked=$(jq -er .checked ${govulndb}/checked.json 2>/dev/null || printf '%s' "$modified")
    jq -S \
      --arg author ${lib.escapeShellArg author} \
      --arg timestamp "$checked" \
      --arg product "pkg:golang/$mod@v${package.version}" \
      -f ${./vex-normalize.jq} "$TMPDIR/raw.json" > "$TMPDIR/body.json"

    # Content-derived @id, over everything but the id itself -- the same idea
    # as govulncheck's own, recomputed because the normaliser changed the
    # content it hashed.
    id=$(sha256sum "$TMPDIR/body.json" | cut -d' ' -f1)
    mkdir -p "$out/vex"
    jq -S --arg id "urn:sha256:$id" '. + {"@id": $id}' "$TMPDIR/body.json" \
      > "$out/vex/${name}.openvex.json"

    # The GitHub advisories among the statements' aliases, as one object
    # keyed by id: the Go database has no severities, these do. Missing
    # ones are simply absent; vex-cyclonedx.jq rates those "unknown".
    jq -r '[.statements[]?.vulnerability.aliases[]?] | unique[] | select(startswith("GHSA-"))' \
      "$out/vex/${name}.openvex.json" \
      | while read -r ghsa; do
          if [ -f "${govulndb}/ghsa/$ghsa.json" ]; then cat "${govulndb}/ghsa/$ghsa.json"; fi
        done \
      | jq -s 'map({(.id): .}) | add // {}' > "$TMPDIR/ghsa.json"

    jq -S \
      --arg product "pkg:golang/$mod@v${package.version}" \
      --arg tool ${lib.escapeShellArg govulncheck.version} \
      --arg modified "$modified" \
      --slurpfile ghsa "$TMPDIR/ghsa.json" \
      --arg author ${lib.escapeShellArg author} \
      --arg goos "$GOOS" --arg goarch "$GOARCH" --arg cgo "$CGO_ENABLED" --arg tags "$tags" \
      -f ${./vex-cyclonedx.jq} "$out/vex/${name}.openvex.json" \
      > "$TMPDIR/cdx.json"

    # A content-derived serialNumber: a UUIDv8 (RFC 9562, "custom") over the
    # sha256 of the document without it. Same statements, same serial;
    # different statements, different serial -- the same idea as the OpenVEX
    # @id. argunix tells an attested document from a new one by its serial,
    # and without one falls back to "any attestation will do", which would
    # never re-attest after a database bump.
    h=$(sha256sum "$TMPDIR/cdx.json" | cut -c1-32)
    variant=$(printf '%x' $(( (0x''${h:16:1} & 0x3) | 0x8 )))
    serial="urn:uuid:''${h:0:8}-''${h:8:4}-8''${h:13:3}-$variant''${h:17:3}-''${h:20:12}"
    jq -S --arg serial "$serial" '. + {serialNumber: $serial}' "$TMPDIR/cdx.json" \
      > "$out/vex/${name}.cdx.json"
  ''
