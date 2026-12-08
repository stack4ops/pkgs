{
  description = "stack4ops Nix packages and NixOS modules";

  inputs = {
    # Tracks nixos-unstable. Packages here are built at the edge, and the
    # integration tests (checks.*) are what catches a bad bump. Stability is
    # established downstream, by digest pinning at runtime and promotion
    # through staging, not by holding nixpkgs back here.
    #
    # nixos-unstable rather than nixpkgs-unstable or master: it only advances
    # once Hydra has built and tested the NixOS set, so the module and the VM
    # tests in this flake always see a revision cache.nixos.org has.
    #
    # Consumers decide which nixpkgs they actually use. One that should not
    # carry a second nixpkgs instance -- and with it a second Go toolchain and
    # cacert -- either applies overlays.default to its own nixpkgs or sets
    # `inputs.pkgs.inputs.nixpkgs.follows = "nixpkgs"`. stack4ops/images goes
    # the other way and follows this one (`nixpkgs.follows = "pkgs/nixpkgs"`),
    # so package, image and the aarch64 cross toolchain share one revision
    # and one binary-cache entry.
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    # Daily snapshots of the Go vulnerability database (vuln.go.dev), one
    # commit per state; pkgs/govulndb.nix explains why it is a repository.
    # An input rather than a fetch with a hash, so the pin is a flake.lock
    # node Renovate moves on its own schedule -- daily, see renovate.json --
    # independently of nixpkgs. A bump rebuilds the *-vex derivations and
    # nothing else.
    #
    # Not a flake: plain data. Branch spelled out so Renovate has a ref to
    # follow.
    govulndb = {
      url = "github:stack4ops/govulndb/main";
      flake = false;
    };
  };

  outputs =
    inputs:
    let
      # Explicit rather than flake-utils' eachDefaultSystem, so the list is a
      # visible decision.
      #
      # ONE SYSTEM, ON PURPOSE. aarch64 used to be in here, served by binfmt
      # emulation, and it cost an hour per build: `go test` compiles a test
      # binary before running it, and compiling under qemu-user is where the
      # time goes. zot is pure Go, so the right tool is cross-compilation --
      # see `zot-aarch64` below, which produces the same artefact at native
      # speed on this one system.
      #
      # Adding a system here means a builder of that architecture, or
      # emulation. Neither is needed for a Go binary.
      #
      # Two gates have to agree before any of this reaches CI: this list, and
      # `services.argunix.systems` on the coordinator. argunix only walks the
      # systems named there, so an entry here alone stays invisible.
      systems = [
        "x86_64-linux"
      ];

      eachSystem =
        systems: f:
        builtins.foldl' (
          acc: system:
          let
            outputs = f system;
          in
          builtins.foldl' (
            acc': name:
            acc'
            // {
              ${name} = (acc'.${name} or { }) // {
                ${system} = outputs.${name};
              };
            }
          ) acc (builtins.attrNames outputs)
        ) { } systems;

      inherit (inputs.nixpkgs) lib;
    in
    {
      # Not per-system, so outside eachSystem.
      #
      # This is the output the images repository consumes. It takes the
      # overlay rather than `packages.<system>.zot` on purpose: an overlay is
      # a plain function and carries no nixpkgs with it, so the consumer keeps
      # exactly one nixpkgs instance in its closure and decides the pin
      # itself. Depending on `packages` instead would pin this flake's
      # nixpkgs into every consumer's closure.
      #
      # That holds for the cross case too. A consumer wanting an aarch64 zot
      # applies this overlay to its own instance and reaches for
      # `pkgsCross.aarch64-multiplatform.zot` -- overlays propagate into
      # `pkgsCross`, so nothing extra is exported for it. `zot-aarch64` below
      # exists to prove that path still compiles, not to be consumed.
      #
      # The overlay is applied with this flake's govulndb input, so a consumer
      # gets the snapshot locked here along with the packages, and bumping
      # this flake in the consumer's lock brings the newer database with it.
      overlays.default = import ./overlay.nix { inherit (inputs) govulndb; };

      # The module defaults `services.zot.package` to `pkgs.zot`, so a
      # consumer that applies the overlay above needs no further wiring.
      nixosModules.zot = ./modules/zot.nix;
      nixosModules.default = inputs.self.nixosModules.zot;
    }
    // eachSystem systems (
      system:
      let
        pkgs = import inputs.nixpkgs {
          inherit system;
          overlays = [ inputs.self.overlays.default ];
        };
      in
      {
        # Plain names, no suffixes. The `zot-bin` name this package used to
        # carry existed only to avoid colliding with the image of the same
        # name when both sets were merged into one `packages`. With the image
        # in its own repository the collision is gone -- and since argunix
        # derives the registry path from the attribute name, there is also no
        # risk of a package accidentally being published: nothing here carries
        # meta.image-format, so argunix builds these and pushes none of them.
        packages = {
          zot = pkgs.zot;
          default = pkgs.zot;

          # The aarch64 binary, cross-compiled on this x86_64 system rather
          # than built under emulation.
          #
          # Go's compiler targets any architecture from any host, so this
          # costs roughly what the native build costs. Emulating it instead
          # cost an hour, almost all of it compiling -- the test binary
          # included, since `go test` has to build one before it can run it.
          #
          # Cross also settles the test question by itself: nixpkgs does not
          # run a check phase for a cross build, because the resulting test
          # binary cannot execute on the build machine. Nothing has to be
          # overridden to get that, which is why the doCheck plumbing this
          # file used to carry is gone.
          #
          # Cross works here because zot is pure Go and built with
          # CGO_ENABLED=0 (pkgs/zot.nix): no C dependency, nothing that would
          # need a cross C toolchain. Should a future zot pull in cgo, the
          # native build already fails on it, with a readable error rather
          # than somewhere inside qemu.
          #
          # NOT WHAT THE IMAGES REPOSITORY CONSUMES. It applies the overlay to
          # its own nixpkgs and takes `pkgsCross.aarch64-multiplatform.zot`
          # from there, for the closure reason given at `overlays.default`.
          # This attribute is the canary: it fails here, in the repository that
          # owns the package, instead of one step downstream.
          zot-aarch64 = pkgs.pkgsCross.aarch64-multiplatform.zot;

          # The Go compiler zot-aarch64 is built with: runs on x86_64, emits
          # arm64. Exposed as a job of its own so that argunix pushes it to
          # the binary cache.
          #
          # WHY IT NEEDS THAT. Static linking is about what zot needs at run
          # time; this is what it needs at build time. nixpkgs builds a Go
          # compiler per target platform, cache.nixos.org does not carry the
          # cross one, and argunix pushes only the output closures of its
          # jobs -- a build-time dependency is in none of them. So every
          # rebuild of zot-aarch64 on a host that no longer has the compiler
          # (after GC, or a fresh machine) compiled it again first: about ten
          # minutes. As a job, it lands in the cache and is substituted.
          #
          # Taken from zot itself (`passthru.go` of buildGoModule) rather than
          # named as go_1_27, so it is always exactly the compiler zot uses and
          # follows zot to a new Go release without a second edit.
          #
          # A CACHE HIT NEEDS THE SAME NIXPKGS. The compiler's store path
          # depends on the nixpkgs revision it comes from; a consumer that
          # applies the overlay to a different nixpkgs gets a different path
          # and builds its own. stack4ops/images therefore either follows this
          # flake's nixpkgs or exposes the same attribute from its own set.
          zot-aarch64-toolchain = pkgs.pkgsCross.aarch64-multiplatform.zot.go;

          # The SBOM of the binary above, in DevGuard's supplementary-SBOM
          # convention: $out/sboms/zot.json, root component named after the
          # binary's path in the image. An image lists it next to zot; see
          # pkgs/zot-sbom.nix for why it is a derivation of its own.
          zot-sbom = pkgs.zot-sbom;

          # The aarch64 counterpart, built from the cross binary. Like
          # zot-aarch64 a canary, not what the images repository consumes --
          # it reaches for pkgsCross.aarch64-multiplatform.zot-sbom itself.
          zot-sbom-aarch64 = pkgs.pkgsCross.aarch64-multiplatform.zot-sbom;

          # Reachability of known vulnerabilities in zot, as OpenVEX and
          # CycloneDX VEX, checked against the snapshot locked as the
          # `govulndb` input -- see pkgs/go-vex.nix. Exported so CI builds it
          # and a bump of the input shows up as a rebuild here; consumers take
          # it from the overlay.
          zot-vex = pkgs.zot-vex;

          # Canary for the cross path, as for zot-sbom-aarch64: the same
          # analysis for GOARCH=arm64, whose build constraints select other
          # files and so can reach other code.
          zot-vex-aarch64 = pkgs.pkgsCross.aarch64-multiplatform.zot-vex;

          # The govulncheck both of the above run, as a job of its own so it
          # lands in the binary cache -- the same reason as
          # zot-aarch64-toolchain. It is built with the Go zot is built with
          # (pkgs/go-vex.nix), so no public cache has it, and argunix pushes
          # job outputs only: as a mere build input it would be rebuilt after
          # every garbage collection. Native in both cases, so the aarch64
          # analysis uses this same derivation.
          zot-vex-govulncheck = pkgs.zot-vex.govulncheck;

          # No `govulndb` here: it is the input's source tree, not a
          # derivation, and `packages` may only hold derivations.
        };

        apps.default = {
          type = "app";
          program = lib.getExe pkgs.zot;
          meta.description = "Run the zot registry";
        };

        devShells.default = pkgs.mkShell {
          packages = [
            pkgs.zot
            # htpasswd, for generating the push credentials the module's
            # htpasswdFile option wants.
            pkgs.apacheHttpd
            # Bumping zot: nix-update rewrites version, src.hash and
            # vendorHash in pkgs/zot.nix in one pass. This is the manual
            # fallback for when Renovate's postUpgradeTasks did not run --
            # see "Updating zot" in the README.
            pkgs.nix-update
            # For reading the module graph when a bump moves vendorHash
            # unexpectedly, which is the one case worth looking at.
            pkgs.go
            # Running the same analysis as zot-vex against the live database
            # while looking into a finding: govulncheck -mode source ./cmd/zot
            pkgs.govulncheck
          ];
        };

        checks = {
          # Assertions on what the module GENERATES: the zot config file and
          # the systemd unit, both read straight out of the evaluation. It
          # asserts on the things that break silently -- the port as a string
          # rather than a number, the credentials path rather than a %d
          # specifier, deleteReferrers, anonymous pull, DynamicUser,
          # StateDirectory, ProtectSystem.
          #
          # nixosSystem is passed in rather than reached for inside the test,
          # so the nixpkgs it evaluates against is this flake's pinned one.
          #
          # `nixpkgs.pkgs = pkgs` hands it the instance built above, overlay
          # and all. Without it nixosSystem instantiates a FRESH nixpkgs that
          # has never seen overlay.nix, and the module's
          # `default = pkgs.zot` fails with "attribute 'zot' missing" --
          # confusingly pointing at the module rather than at the caller.
          # It is also the cheaper route: one nixpkgs instance, not two, and
          # the very same zot derivation the package output builds.
          zot-module-config = pkgs.callPackage ./tests/module-config.nix {
            nixosSystem =
              modules:
              inputs.nixpkgs.lib.nixosSystem {
                modules = modules ++ [ { nixpkgs.pkgs = pkgs; } ];
              };
          };

          # zot-referrers exercises the MODULE AT RUNTIME: DynamicUser,
          # LoadCredential-fed htpasswd, systemd hardening, StateDirectory,
          # and that the native Referrers API really answers. Its node is a
          # systemd-nspawn container, so it needs no /dev/kvm -- only a
          # builder advertising `uid-range`.
          #
          # There is no aarch64 counterpart and there cannot be a useful one
          # until a native aarch64 builder exists: the derivation requires
          # `nixos-test`, and argunix counts that feature only on a builder
          # whose native system matches. A container test is the one thing
          # cross-compilation cannot stand in for -- it has to execute, not
          # just compile.
          #
          # The image's own behavioural test lives in the images repository,
          # which is the point of the split: a module regression and an image
          # regression are separately red.
          zot-referrers = pkgs.testers.runNixOSTest ./tests/zot-referrers.nix;

          # The SBOM against the binary: every linked module listed, stdlib
          # under the name vulnerability databases use, the root component
          # still naming the binary's path, no per-run values. `go version -m`
          # is the reference. Reads the binary, executes nothing.
          zot-sbom = pkgs.callPackage ./tests/zot-sbom.nix { };

          # The VEX against the binary and the snapshot: placeholders
          # replaced, purls in the SBOM's spelling, dated by the database,
          # and every statement about a module linked into zot at the version
          # linked in. Reads, executes nothing.
          zot-vex = pkgs.callPackage ./tests/go-vex.nix { vex = pkgs.zot-vex; };
        };
      }
    );
}
