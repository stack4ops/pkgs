# The zot binary itself. Kept as a top-level overlay attribute so both the
# image and any NixOS consumer reuse the identical derivation.
{
  lib,
  buildGo127Module,
  fetchFromGitHub,
}:

# zot requires Go >= 1.27 (since 2.1.22) and this nixpkgs branch defaults to
# 1.26. A release branch does not move its default Go any more, so the
# toolchain is named explicitly here rather than waiting for nixpkgs. This line
# moves with the next bump of zot's requirement.
buildGo127Module rec {
  pname = "zot";

  # The '# renovate:' comment is what the shared preset's regex manager keys
  # on; without it this line is invisible to Renovate. The leading 'v' in
  # upstream tags is stripped by the preset's extractVersionTemplate, and
  # src.rev puts it back.
  #
  # renovate: datasource=github-releases depName=project-zot/zot
  version = "2.1.23";

  src = fetchFromGitHub {
    owner = "project-zot";
    repo = "zot";
    rev = "v${version}";
    hash = "sha256-Q21qFoZzOpJe7oJP4RSGiBvhPF9znCF2ndegsVSHQnY=";
  };

  vendorHash = "sha256-ILHn4EUCHLpwdgSj/CBlX58R1D2zJhr+H6HkcAOdhis=";

  subPackages = [ "cmd/zot" ];

  # Minimal build: the core registry as defined by the OCI Distribution
  # Specification, without extensions. The Referrers API is part of that core,
  # so SBOM and signature discovery works here -- the extensions add the web
  # UI, GraphQL search, CVE scanning and friends, none of which this
  # deployment needs.
  #
  # For the full flavour:
  # tags = [ "sync" "search" "scrub" "metrics" "lint" "ui" "mgmt" "imagetrust" "events" ];

  # No cgo. Nothing in the minimal build needs it -- no package of zot's own
  # or of a dependency links C code -- but Go enables it by default whenever a
  # C compiler is around, and nixpkgs always has one. With it on, the standard
  # library's net and os/user packages take their cgo variants and the binary
  # comes out dynamically linked against glibc: glibc, libgcc, libidn2 and
  # libunistring then ride along in every image's closure and SBOM for the
  # sake of a DNS resolver and a passwd lookup Go also implements natively.
  #
  # Off, the binary is static and self-contained, the cross build needs no
  # cross C toolchain, and the vulnerability analysis (go-vex.nix) needs no C
  # compiler either. It also makes true what flake.nix's cross comment has
  # always claimed: zot here is pure Go.
  #
  # If a future zot, or the full flavour's extensions, pull in a package with
  # `import "C"`, the build fails here with "build constraints exclude all Go
  # files" for that package rather than silently linking C. That is the moment
  # to decide, not before.
  env.CGO_ENABLED = 0;

  ldflags = [
    "-s"
    "-w"
    "-X github.com/project-zot/zot/pkg/api/config.ReleaseTag=v${version}"
  ];

  meta = {
    description = "OCI-native container image registry";
    homepage = "https://zotregistry.dev";
    license = lib.licenses.asl20;
    platforms = lib.platforms.linux ++ lib.platforms.darwin;
    mainProgram = "zot";
  };
}
