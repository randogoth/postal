# Postal ships as a flake with a Home Manager module

Install and configuration are declarative: the repository's `flake.nix`
builds the release binary as `packages.<system>.postal` (and an overlay),
`devShells.<system>.default` carries the same build dependencies, and
`homeManagerModules.postal` gives `programs.postal`, which renders
`~/.config/postal/config.toml` and the files beside it.

## The package

`nix/package.nix` is a `rustPlatform.buildRustPackage` over the locked
`Cargo.lock`. Its source is only what the build reads (`Cargo.toml`,
`Cargo.lock`, `build.rs`, `src/`, `cpp/`, `vendor/`, `LICENSE`); the version
comes from `Cargo.toml`, so release-please bumps carry over. The vendored
litehtml and `cpp/` compile through `build.rs` with the C++ compiler of stdenv.
nixpkgs' cargo setup hook points the `-sys` crates at system libraries through
pkg-config (`AWS_LC_SYS_USE_SYSTEM=1`, `LIBSQLITE3_SYS_USE_PKG_CONFIG=1`), so
`aws-lc-sys` links nixpkgs' `aws-lc` and `libsqlite3-sys` links `sqlite` from
`buildInputs` instead of building their bundled copies; `pkg-config` (with
cmake, perl, go) is in `nativeBuildInputs` and `nativeTools` for the dev
shell. On macOS the keyring and Contacts crates link the Security,
CoreFoundation, Foundation and Contacts frameworks.
Tests stay with CI (`doCheck = false`): the suite needs cargo-nextest and
Neovim, which a package build should not drag in.

Targets: `x86_64-linux`, `aarch64-linux`, `x86_64-darwin`, `aarch64-darwin`,
the same four the release workflow publishes.

## The module

`programs.postal` maps onto `config.toml` exactly as postal parses it
(`src/account/partial_config.rs`, `deny_unknown_fields`):

- `settings` holds the shared top-level keys: `icons`, `avatars`, `mouse`,
  `notify`, `terminal`, `contacts`, `update`, `send-delay`, the `[imap]`
  and `[smtp]` tables, `[secrets] store`, and the first account's
  `provider`/`name`/`signature`/`signature-file`/`compose-format`.
- `accounts` is an ordered list; `accounts[0]` is written at the top level
  because postal reads the top level as the first Account (naming one
  address twice is a config error), and the rest become `[[account]]`
  tables with their `[account.imap]`/`[account.smtp]`. Setting the same
  account-level key in both `settings` and `accounts[0]` is an eval-time
  assertion.
- TOML is assembled key by key (scalars, then tables, then `[[account]]`),
  not via one `generators.toTOML` call, so attrset ordering cannot put an
  `[[account]]` ahead of the top-level keys.

The undocumented `[oauth]` and `[autoconfig]` tables are test-only hooks and
are deliberately not exposed.

## Secrets

Secrets are never Nix strings — the store is world-readable. An account's
`secretFile` (a decrypted sops-nix/agenix path, given as a string so it is
never copied into the store) is copied at activation, after `linkGeneration`,
to `postal/secrets/<lowercased email>` with `install -Dm600`, the file store
postal reads when `secrets.store = "file"` (`src/account/secret.rs` refuses a
mode with group/other bits, which a store-symlinked `home.file` would have).
Any `secretFile` implies `store = "file"`; declaring both a `secretFile` and
`store = "keychain"` fails
evaluation. The default remains `"keychain"` (Secret Service on Linux), and
OAuth providers still need one interactive `postal login`, whose refresh
token lands in the keychain.

## mailto:

`programs.postal.mailto.enable` (default) writes the same
`applications/postal.desktop` with `Exec="<package>/bin/postal" %u` that
`postal setup-mailto` writes (`src/account/handler_desktop.rs`), and sets the
`x-scheme-handler/mailto` default in `xdg.mimeApps`.

## Runtime writes

Postal rewrites `config.toml` itself (Settings, `postal login`, signature
edits, and every sign-in of a `provider = "other"` Account). Its
`atomic_file::write` follows a link to replace the file it names, so a store
symlink from `xdg.configFile` makes every such write fail on the read-only
store. The module therefore renders the file into the store
(`programs.postal.configFile`) and its activation entry copies it to
`postal/config.toml` as a regular `0644` file, after removing whatever was
there. Postal can write it, and each `home-manager switch` puts the declared
content back over runtime edits; the rendered file carries a two-line header
saying so.

## The check

`checks.<system>.home-manager-module` evaluates `homeManagerConfiguration`
with a two-account sample and with one that sets no `settings`, runs the
module's activation entry against a scratch home (over a stale link, as a
switch from an older generation leaves), asserts a regular `0644`
`config.toml` and the secret at `0600`, and runs the built binary's
`postal --json message list` over the result — so a module change that
postal's parser rejects fails `nix flake check`. CI runs `nix flake check`.
