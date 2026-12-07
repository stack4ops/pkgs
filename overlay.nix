# Package overlay for this repository.
#
# Deliberately flat and free of any `prev.<set> or { }` composition: these are
# top-level package attributes, so the ordinary nixpkgs rule applies -- last
# overlay wins for a given name, and nothing needs merging.
#
# Image attributes are NOT defined here. They live in the images repository,
# whose overlay composes `ociImages` on top of whatever this one provides.
final: prev: {
  # Kept as a top-level attribute rather than scoped, because that is what the
  # NixOS module's `package` option defaults to (`pkgs.zot`) and what the
  # images repository builds its image from.
  zot = final.callPackage ./pkgs/zot.nix { };

  # The SBOM of what is linked into that binary, as its own derivation (see
  # pkgs/zot-sbom.nix). Defined here rather than only exported from the flake
  # so that it follows the overlay into `pkgsCross`: the images repository
  # takes `pkgsCross.aarch64-multiplatform.zot-sbom` next to the aarch64 zot,
  # and gets the SBOM of exactly that binary.
  zot-sbom = final.callPackage ./pkgs/zot-sbom.nix { };

  # A pinned snapshot of the Go vulnerability database (pkgs/govulndb.nix),
  # the one input every *-vex document is checked against. Top-level so a
  # consumer can override it with a fresher -- or an older -- snapshot of its
  # own without touching anything else.
  govulndb = final.callPackage ./pkgs/govulndb.nix { };

  # Which known vulnerabilities in zot's linked modules its code actually
  # reaches, per govulncheck, as OpenVEX (pkgs/go-vex.nix). Like zot-sbom it
  # follows the overlay into pkgsCross and describes the binary of the same
  # package set. Unlike zot-sbom it does NOT belong in an image: it changes
  # whenever the database snapshot moves, and an image carrying it would get a
  # new digest every day for no change in what it runs. It is attached to the
  # image as an attestation instead.
  zot-vex = final.callPackage ./pkgs/go-vex.nix { package = final.zot; };
}
