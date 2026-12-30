{
  description = "Postal: a keyboard-driven mail client for the terminal";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # Only for this flake's checks; a user's Home Manager comes from their own
    # configuration.
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    { self, nixpkgs, home-manager }:
    let
      lib = nixpkgs.lib;
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];
      forAllSystems = f: lib.genAttrs systems (system: f (import nixpkgs { inherit system; }));
      systemOf = pkgs: pkgs.stdenv.hostPlatform.system;

      src = lib.fileset.toSource {
        root = ./.;
        fileset = lib.fileset.unions [
          ./Cargo.toml
          ./Cargo.lock
          ./build.rs
          ./src
          ./cpp
          ./vendor
          ./LICENSE
        ];
      };
      version = (lib.importTOML ./Cargo.toml).package.version;
      cargoLock = {
        lockFile = ./Cargo.lock;
      };
      packageFor = pkgs: (pkgs.callPackage ./nix/package.nix { inherit src version cargoLock; }).package;
    in
    {
      packages = forAllSystems (pkgs: {
        postal = packageFor pkgs;
        default = packageFor pkgs;
      });

      overlays.default = final: _prev: {
        postal = packageFor final;
      };

      homeManagerModules = {
        postal = { pkgs, ... }: {
          imports = [ ./nix/home-manager.nix ];
          _module.args.postalPackage = self.packages.${systemOf pkgs}.postal or self.packages.${systemOf pkgs}.default;
        };
        default = self.homeManagerModules.postal;
      };

      apps = forAllSystems (pkgs: {
        postal = {
          type = "app";
          program = "${packageFor pkgs}/bin/postal";
        };
        default = self.apps.${systemOf pkgs}.postal;
      });

      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          # The package's own toolchain: Rust, the C++ compiler, cmake, perl, go.
          inputsFrom = [ (packageFor pkgs) ];
          # The rest of `make check`.
          packages = with pkgs; [
            cargo-nextest
            cargo-deny
            shellcheck
            stylua
            neovim
            clang-tools
            clippy
            rustfmt
          ];
        };
      });

      checks = forAllSystems (
        pkgs:
        let
          postal = packageFor pkgs;
          hmWith = programsPostal: home-manager.lib.homeManagerConfiguration {
            inherit pkgs;
            modules = [
              self.homeManagerModules.postal
              {
                home.username = "postal-check";
                home.homeDirectory = "/home/postal-check";
                home.stateVersion = "25.11";
                programs.postal = programsPostal;
              }
            ];
          };
          hm = hmWith {
            enable = true;
            settings = {
              icons = "nerd";
              notify = "always";
              sendDelay = 5;
              secrets.store = "file";
              smtp = {
                host = "smtp.example.com";
                port = 587;
                tls = true;
                starttls = true;
              };
            };
            accounts = [
              {
                email = "me@example.com";
                provider = "other";
                # A path string, as a sops-nix secret is: the module never
                # copies it into the store, so the check makes it in $HOME.
                secretFile = "/home/postal-check/secret";
                imap = {
                  host = "imap.example.com";
                  port = 993;
                  tls = true;
                };
              }
              {
                email = "work@example.org";
                provider = "google";
                name = "Me At Work";
                signature = "Me";
              }
            ];
          };
          # No settings at all: the keychain default most users run.
          minimal = hmWith {
            enable = true;
            accounts = [
              {
                email = "me@example.com";
                provider = "other";
                imap = {
                  host = "imap.example.com";
                  port = 993;
                  tls = true;
                };
                smtp = {
                  host = "smtp.example.com";
                  port = 465;
                  tls = true;
                };
              }
            ];
          };
          rendered = hm.config.xdg.configFile."postal/config.toml".text;
          renderedMinimal = minimal.config.xdg.configFile."postal/config.toml".text;
          # Our activation entry alone, run against a scratch home: the full
          # activate script needs a Nix profile the sandbox does not have.
          activate = home: hm': pkgs.writeShellScript "postal-activation" ''
            run() { "$@"; }
            ${lib.replaceStrings [ "/home/postal-check" ] [ home ] hm'.config.home.activation."postal-secrets".data}
          '';
        in
        {
          inherit postal;
          # The rendered config.toml must parse with postal's own
          # deny_unknown_fields loader, and the secret must land at 0600.
          home-manager-module = pkgs.runCommand "postal-home-manager-module-check" { } ''
            export HOME="$TMPDIR/home" XDG_CONFIG_HOME="$TMPDIR/home/.config" XDG_CACHE_HOME="$TMPDIR/home/.cache" XDG_STATE_HOME="$TMPDIR/home/.local/state" XDG_DATA_HOME="$TMPDIR/home/.local/share"
            mkdir -p "$HOME"
            echo postal-flake-check-token > "$HOME/secret"
            ${activate "$TMPDIR/home" hm}
            secret="$XDG_CONFIG_HOME/postal/secrets/me@example.com"
            test "$(stat -c %a "$secret")" = 600
            cmp "$HOME/secret" "$secret"
            cp ${pkgs.writeText "config.toml" rendered} "$XDG_CONFIG_HOME/postal/config.toml"
            chmod 600 "$XDG_CONFIG_HOME/postal/config.toml"
            grep -q '^email = "me@example.com"$' "$XDG_CONFIG_HOME/postal/config.toml"
            grep -q '^\[secrets\]$' "$XDG_CONFIG_HOME/postal/config.toml"
            grep -q '^store = "file"$' "$XDG_CONFIG_HOME/postal/config.toml"
            grep -q '^\[\[account\]\]$' "$XDG_CONFIG_HOME/postal/config.toml"
            # A fresh cache makes `message list` fail — but only after the
            # config parsed, so that failure is the pass condition here.
            if ${postal}/bin/postal --json message list > ok.out 2>&1; then
              echo "expected the uninitialized Cache to fail" >&2; exit 1
            fi
            grep -q 'Cache not ready' ok.out
            if grep -q 'config.toml' ok.out; then
              echo "the rendered config.toml did not parse:" >&2; cat ok.out >&2; exit 1
            fi
            # A broken config fails at the file, naming the bad key.
            printf 'colour = true\n' >> "$XDG_CONFIG_HOME/postal/config.toml"
            if ${postal}/bin/postal --json message list > bad.out 2>&1; then
              echo "expected the broken config to fail" >&2; exit 1
            fi
            grep -q 'config.toml' bad.out
            grep -q 'colour' bad.out
            cp ${pkgs.writeText "config.toml" renderedMinimal} "$XDG_CONFIG_HOME/postal/config.toml"
            chmod 600 "$XDG_CONFIG_HOME/postal/config.toml"
            if grep -q '^\[secrets\]$' "$XDG_CONFIG_HOME/postal/config.toml"; then
              echo "no secretFile and no store: [secrets] must stay out" >&2; exit 1
            fi
            if ${postal}/bin/postal --json message list > minimal.out 2>&1; then
              echo "expected the uninitialized Cache to fail" >&2; exit 1
            fi
            grep -q 'Cache not ready' minimal.out
            touch "$out"
          '';
        }
      );
    };
}
