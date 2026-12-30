{
  lib,
  rustPlatform,
  stdenv,
  aws-lc,
  sqlite,
  cmake,
  perl,
  go,
  pkg-config,
  darwin,
  src,
  version,
  cargoLock,
}:

let
  # Beyond the Rust toolchain: build.rs compiles cpp/ and the vendored
  # litehtml with the C++ compiler stdenv provides. The dev shell takes
  # these via inputsFrom.
  nativeTools = [
    cmake
    perl
    go
    pkg-config
  ];
in
{
  inherit nativeTools;

  package = rustPlatform.buildRustPackage {
    pname = "postal";
    inherit src version cargoLock;

    nativeBuildInputs = nativeTools;

    # nixpkgs' cargo setup hook points the -sys crates at system libraries via
    # pkg-config (AWS_LC_SYS_USE_SYSTEM=1, LIBSQLITE3_SYS_USE_PKG_CONFIG=1).
    buildInputs = [
      aws-lc
      sqlite
    ] ++ lib.optionals stdenv.isDarwin [
      darwin.apple_sdk.frameworks.CoreFoundation
      darwin.apple_sdk.frameworks.Foundation
      darwin.apple_sdk.frameworks.Security
      darwin.apple_sdk.frameworks.Contacts
    ];

    # CI owns the test suite: it needs cargo-nextest and Neovim.
    doCheck = false;

    meta = with lib; {
      description = "A keyboard-driven mail client for the terminal: Gmail, iCloud and any IMAP server";
      homepage = "https://postalmail.dev";
      license = licenses.mit;
      mainProgram = "postal";
      platforms = platforms.unix;
    };
  };
}
