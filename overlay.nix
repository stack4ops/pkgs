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
}
