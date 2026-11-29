{
  description = "engram — semantic memory for AI agents";

  # nixos-25.11 ships rustc 1.91; 25.05's 1.86 is too old for the current
  # lockfile (the icu_* crates require >= 1.88).
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-25.11";

  outputs =
    {
      self,
      nixpkgs,
    }:
    let
      inherit (nixpkgs) lib;

      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];

      forAllSystems = lib.genAttrs systems;

      # Single source of truth for the version: Cargo.toml.
      version = (lib.importTOML ./Cargo.toml).package.version;

      # `self` is the git tree, so gitignored paths (target/, result) never
      # leak into the store and the build stays reproducible.
      src = self;

      # clippy runs as its own derivation so `nix flake check` reports it as a
      # distinct failure instead of hiding inside the package build.
      mkClippyCheck =
        pkgs:
        pkgs.rustPlatform.buildRustPackage {
          pname = "engram-clippy";
          inherit version src;

          cargoLock.lockFile = ./Cargo.lock;

          nativeBuildInputs = [ pkgs.clippy ];

          doCheck = false;

          buildPhase = ''
            runHook preBuild
            cargo clippy --all-targets -- -D warnings
            runHook postBuild
          '';

          installPhase = ''
            runHook preInstall
            touch $out
            runHook postInstall
          '';
        };

      # `cargo fmt --check` needs no dependency resolution, so this stays a
      # cheap pure derivation instead of a full cargo build.
      mkFmtCheck =
        pkgs:
        pkgs.stdenvNoCC.mkDerivation {
          pname = "engram-fmt-check";
          inherit version src;

          nativeBuildInputs = [
            pkgs.cargo
            pkgs.nixfmt-rfc-style
            pkgs.rustfmt
          ];

          dontConfigure = true;

          buildPhase = ''
            runHook preBuild
            cargo fmt --all -- --check
            nixfmt --check flake.nix
            runHook postBuild
          '';

          installPhase = ''
            runHook preInstall
            touch $out
            runHook postInstall
          '';
        };

      mkPackage =
        pkgs:
        pkgs.rustPlatform.buildRustPackage {
          pname = "engram";
          inherit version src;

          cargoLock.lockFile = ./Cargo.lock;

          # rusqlite bundles SQLite and sqlite-vec ships a C extension; both
          # build with the cc from stdenv, so there are no extra inputs.

          # Integration tests spawn the built binary and set ENGRAM_TEST_EMBED=1
          # themselves, so they need no network access and no Ollama server.
          preCheck = ''
            export RUST_BACKTRACE=1
          '';

          meta = {
            description = "Fast, portable knowledge base CLI with semantic search";
            homepage = "https://github.com/equitek/engram";
            license = lib.licenses.mit;
            mainProgram = "engram";
            platforms = lib.platforms.unix;
          };
        };

      mkShell =
        pkgs:
        pkgs.mkShell {
          inputsFrom = [ self.packages.${pkgs.stdenv.hostPlatform.system}.default ];

          packages =
            with pkgs;
            [
              cargo
              clippy
              rustc
              rustfmt
              sqlite
            ]
            # cargo-llvm-cov is marked broken on aarch64-darwin in nixpkgs;
            # keep it where it builds (Linux CI is where coverage runs).
            ++ lib.optional (!cargo-llvm-cov.meta.broken) cargo-llvm-cov;

          env = {
            RUST_BACKTRACE = "1";
            CARGO_TARGET_DIR = "target";
          };
        };
    in
    {
      packages = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          engram = mkPackage pkgs;
          default = self.packages.${system}.engram;
        }
      );

      checks = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          package = self.packages.${system}.default;
          clippy = mkClippyCheck pkgs;
          fmt = mkFmtCheck pkgs;
        }
      );

      devShells = forAllSystems (system: {
        default = mkShell nixpkgs.legacyPackages.${system};
      });

      apps = forAllSystems (system: {
        default = {
          type = "app";
          program = lib.getExe self.packages.${system}.default;
          meta.description = "engram — semantic memory for AI agents";
        };
        engram = self.apps.${system}.default;
      });

      formatter = forAllSystems (system: nixpkgs.legacyPackages.${system}.nixfmt-tree);

      overlays.default = _final: prev: {
        engram = mkPackage prev;
      };
    };
}
