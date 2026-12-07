# A CycloneDX SBOM of what is linked into the zot binary, as a derivation of
# its own next to the package -- the convention DevGuard uses for the Go tools
# it ships (nix/sbom-lib.nix there), so its scanner, argunix and anything else
# that follows the convention read it the same way:
#
#   * the document lives at $out/sboms/<name>.json;
#   * metadata.component.name is the binary's path inside the image, without a
#     leading slash -- nix/store/<hash>-zot-<version>/bin/zot. That is how a
#     reader ties the SBOM to the file it describes, wherever the SBOM itself
#     ends up in the image;
#   * an image that wants it lists it next to the package (copyToRoot), and
#     /sboms/zot.json then appears as a symlink into this store path.
#
# WHY A SEPARATE DERIVATION and not a postInstall in pkgs/zot.nix: the binary
# stays exactly what pkgs/zot.nix builds. A change to the SBOM tooling rebuilds
# this derivation and nothing that depends on zot; the generator never enters
# zot's build closure; pkgs/zot.nix stays a plain package that could go to
# nixpkgs as it is; and an independent rebuild of zot (ADR-011) compares the
# binary, not a tool's output.
#
# WHAT IT READS: the Go build info the linker wrote into the finished binary,
# through `cyclonedx-gomod bin` (which calls `go version -m`; the binary is
# never executed). So the modules listed are exactly the ones linked into this
# binary -- not the superset in go.sum or the vendor directory, which also
# holds modules that only tests or other commands of the repository use. No
# network, no module cache, no source tree.
#
# CROSS: built from the overlay, so `pkgsCross.aarch64-multiplatform.zot-sbom`
# describes the aarch64 binary. The tools come from pkgsBuildBuild -- built for
# and targeting the build machine -- because they run there, and because that
# is the set the binary cache has. `buildPackages.go` would be the wrong one:
# in a cross package set it is a Go compiler *targeting aarch64*, a different
# derivation from the native one, which nobody caches -- so asking for it
# compiles a whole Go toolchain from source just to run `go version -m`.
# Reading a foreign-architecture binary needs no foreign toolchain; nothing
# executes it.
{
  lib,
  runCommand,
  pkgsBuildBuild,
  zot,
}:

let
  binary = lib.getExe zot;
in
runCommand "zot-sbom-${zot.version}"
  {
    nativeBuildInputs = [
      pkgsBuildBuild.cyclonedx-gomod
      # `cyclonedx-gomod bin` shells out to `go version -m`. Any Go reads the
      # build info of a binary from a newer one; the toolchain zot is built
      # with does not have to match.
      pkgsBuildBuild.go
      pkgsBuildBuild.jq
    ];

    passthru = {
      # For tests and consumers: the file this SBOM describes.
      inherit binary;
      # The name a reader matches against, as written into the document.
      componentName = lib.removePrefix "/" binary;
    };

    meta = {
      description = "CycloneDX SBOM of the modules linked into zot ${zot.version}";
      inherit (zot.meta) license platforms;
    };
  }
  ''
    export HOME="$TMPDIR"
    # Read the binary, do not resolve or download a toolchain for it.
    export GOTOOLCHAIN=local GOFLAGS= GOPROXY=off

    cyclonedx-gomod bin \
      -json \
      -std \
      -noserial \
      -output-version 1.6 \
      -version "v${zot.version}" \
      -output raw.json \
      ${lib.escapeShellArg binary}

    mkdir -p "$out/sboms"
    jq -S \
      --arg name ${lib.escapeShellArg (lib.removePrefix "/" binary)} \
      -f ${./sbom-normalize.jq} \
      raw.json > "$out/sboms/zot.json"
  ''
