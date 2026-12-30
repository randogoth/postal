# programs.postal: the package on PATH, config.toml rendered from options,
# per-account secret files, the mailto: desktop entry. Design and the mapping
# rules: docs/adr/0047-postal-ships-as-a-flake-with-a-home-manager-module.md
{ config, lib, pkgs, postalPackage, ... }:

let
  cfg = config.programs.postal;

  inherit (lib) mkOption types;

  nullOr = t: types.nullOr t;

  providerType = nullOr (types.enum [ "google" "microsoft" "icloud" "other" ]);
  composeFormatType = nullOr (types.enum [ "plain" "markdown" ]);

  serverOptions = extra: {
    host = mkOption { type = nullOr types.str; default = null; };
    port = mkOption { type = nullOr types.port; default = null; };
    tls = mkOption { type = nullOr types.bool; default = null; };
    username = mkOption { type = nullOr types.str; default = null; };
  } // extra;

  imapType = types.submodule { options = serverOptions { }; };
  smtpType = types.submodule {
    options = serverOptions {
      starttls = mkOption { type = nullOr types.bool; default = null; };
    };
  };

  # The keys an Account carries; postal reads the top level of config.toml as
  # the first Account, so accounts[0]'s keys are hoisted there.
  accountOptions = {
    provider = mkOption { type = providerType; default = null; };
    name = mkOption { type = nullOr types.str; default = null; };
    signature = mkOption { type = nullOr types.str; default = null; };
    signatureFile = mkOption {
      type = nullOr types.str;
      default = null;
      description = ''
        Signature file. A relative path is read beside config.toml, so pair
        it with xdg.configFile."postal/<file>".
      '';
    };
    composeFormat = mkOption { type = composeFormatType; default = null; };
    imap = mkOption { type = nullOr imapType; default = null; };
    smtp = mkOption { type = nullOr smtpType; default = null; };
  };

  settingsType = types.submodule {
    options = accountOptions // {
      icons = mkOption { type = nullOr (types.enum [ "auto" "nerd" "none" ]); default = null; };
      avatars = mkOption { type = nullOr (types.enum [ "show" "hide" ]); default = null; };
      mouse = mkOption { type = nullOr types.bool; default = null; };
      notify = mkOption { type = nullOr (types.enum [ "unfocused" "always" "never" ]); default = null; };
      terminal = mkOption {
        type = nullOr (
          types.either
            (types.enum [ "terminal" "ghostty" "kitty" "wezterm" "iterm2" ])
            (types.submodule {
              options.command = mkOption { type = types.str; };
            })
        );
        default = null;
        description = "The terminal a mailto: link opens postal in on macOS.";
      };
      contacts = mkOption { type = nullOr (types.enum [ "none" "macos" ]); default = null; };
      update = mkOption { type = nullOr (types.enum [ "off" "notify" "install" ]); default = null; };
      sendDelay = mkOption {
        type = nullOr types.ints.unsigned;
        default = null;
        description = "Seconds a Send is held before it leaves, for `u` to take back.";
      };
      secrets = mkOption {
        type = nullOr (types.submodule {
          options.store = mkOption {
            type = nullOr (types.enum [ "keychain" "file" ]);
            default = null;
            description = ''
              Where account secrets live. "file" reads them from
              postal/secrets/<email>, which an account's secretFile writes.
            '';
          };
        });
        default = null;
      };
    };
  };

  accountType = types.submodule {
    options = accountOptions // {
      email = mkOption {
        type = types.str;
        description = "The account's address.";
        example = "me@example.com";
      };
      secretFile = mkOption {
        type = nullOr types.path;
        default = null;
        description = ''
          A file holding the account's secret (app password or OAuth refresh
          token), e.g. a decrypted sops-nix secret, given as a path string:
          a path literal inside a flake already sits in the world-readable
          store. Copied to postal/secrets/<email> with mode 0600 at
          activation. Needs secrets.store = "file".
        '';
      };
    };
  };

  tomlString =
    s:
    "\""
    + lib.replaceStrings [ "\\" "\"" "\n" "\r" "\t" ] [ "\\\\" "\\\"" "\\n" "\\r" "\\t" ] s
    + "\"";

  tomlValue =
    v:
    if builtins.isBool v then
      if v then "true" else "false"
    else if builtins.isInt v then
      toString v
    else if builtins.isString v then
      tomlString v
    else if builtins.isAttrs v && v ? command then
      "{ command = ${tomlString v.command} }"
    else
      throw "programs.postal: cannot render ${builtins.toJSON v} as TOML";

  entry = name: value: lib.optionalString (value != null) "${name} = ${tomlValue value}\n";

  entries = list: lib.concatStrings (map ({ name, value }: entry name value) list);

  table = name: list:
    let
      body = entries list;
    in
    lib.optionalString (body != "") "[${name}]\n${body}";

  # `starttls` is only an smtp key; the `or null`s drop unset keys, whether
  # s is a submodule (attrs present, null) or the plain { } of orEmpty.
  serverEntries = s: [
    { name = "host"; value = s.host or null; }
    { name = "port"; value = s.port or null; }
    { name = "tls"; value = s.tls or null; }
    { name = "starttls"; value = s.starttls or null; }
    { name = "username"; value = s.username or null; }
  ];

  accountEntries = a: [
    { name = "email"; value = a.email; }
    { name = "provider"; value = a.provider; }
    { name = "name"; value = a.name; }
    { name = "signature"; value = a.signature; }
    { name = "signature-file"; value = a.signatureFile; }
    { name = "compose-format"; value = a.composeFormat; }
  ];

  renderAccount = a:
    "\n[[account]]\n"
    + entries (accountEntries a)
    + table "account.imap" (serverEntries (orEmpty a.imap))
    + table "account.smtp" (serverEntries (orEmpty a.smtp));

  hasFirst = cfg.accounts != [ ];
  first = lib.head cfg.accounts;

  # Top-level account keys come from settings, else from accounts[0]; setting
  # both is ambiguous because the top level *is* accounts[0].
  pick = key:
    let
      s = cfg.settings.${key};
      a = if hasFirst then first.${key} else null;
    in
    if s != null && a != null then
      throw "programs.postal: ${key} is set in both settings and accounts[0]; the top level of config.toml is accounts[0], so set it in one of them"
    else
      if s != null then s else a;

  # `or` defaults only on missing attributes, not null ones, and the module
  # options default to null, so tables go through this.
  orEmpty = v: if v == null then { } else v;

  declaredStore = (orEmpty cfg.settings.secrets).store or null;

  secretsStore =
    if declaredStore != null then
      declaredStore
    else if lib.any (a: a.secretFile != null) cfg.accounts then
      "file"
    else
      null;

  topEntries =
    lib.optional hasFirst { name = "email"; value = first.email; }
    ++ [
      { name = "provider"; value = pick "provider"; }
      { name = "name"; value = pick "name"; }
      { name = "signature"; value = pick "signature"; }
      { name = "signature-file"; value = pick "signatureFile"; }
      { name = "compose-format"; value = pick "composeFormat"; }
      { name = "icons"; value = cfg.settings.icons; }
      { name = "avatars"; value = cfg.settings.avatars; }
      { name = "mouse"; value = cfg.settings.mouse; }
      { name = "notify"; value = cfg.settings.notify; }
      { name = "terminal"; value = cfg.settings.terminal; }
      { name = "contacts"; value = cfg.settings.contacts; }
      { name = "update"; value = cfg.settings.update; }
      { name = "send-delay"; value = cfg.settings.sendDelay; }
    ];

  topTables =
    table "imap" (serverEntries (orEmpty (pick "imap")))
    + table "smtp" (serverEntries (orEmpty (pick "smtp")))
    + table "secrets" [ { name = "store"; value = secretsStore; } ];

  configText =
    ''
      # Written by programs.postal in Home Manager. Postal rewrites
      # config.toml at runtime; the next home-manager switch restores this.
    ''
    + entries topEntries
    + topTables
    + lib.concatStrings (map renderAccount (lib.drop 1 cfg.accounts));

in
{
  options.programs.postal = {
    enable = lib.mkEnableOption "postal, the terminal mail client";

    package = mkOption {
      type = types.package;
      default = postalPackage;
      description = "The postal package to put on PATH.";
    };

    settings = mkOption {
      type = settingsType;
      default = { };
      description = "The shared keys at the top level of config.toml; accounts[0] also lives there.";
    };

    accounts = mkOption {
      type = types.listOf accountType;
      default = [ ];
      description = ''
        Mail accounts, in order. accounts[0] is written at the top level of
        config.toml (postal reads it as the first Account); the rest become
        [[account]] tables.
      '';
      example = lib.literalExpression ''
        [
          {
            email = "me@example.com";
            provider = "other";
            secretFile = config.sops.secrets."postal/me".path;
            imap = {
              host = "imap.example.com";
              port = 993;
              tls = true;
            };
            smtp = {
              host = "smtp.example.com";
              port = 587;
              tls = true;
              starttls = true;
            };
          }
        ]
      '';
    };

    configFile = mkOption {
      type = types.package;
      internal = true;
      readOnly = true;
      description = "The rendered config.toml that activation copies into place.";
    };

    mailto = mkOption {
      type = types.submodule {
        options.enable = mkOption {
          type = types.bool;
          default = true;
          description = ''
            Register postal as the handler of mailto: links — the desktop
            entry and xdg-mime default that `postal setup-mailto` write.
          '';
        };
      };
      default = { };
    };
  };

  config = {
    assertions = [
      {
        assertion = lib.all (a: lib.hasInfix "@" a.email) cfg.accounts;
        message = "programs.postal: every account's email needs an @.";
      }
      {
        assertion =
          let
            emails = map (a: lib.toLower a.email) cfg.accounts;
          in
          lib.length (lib.unique emails) == lib.length emails;
        message = "programs.postal: two accounts share an address; postal refuses a config that names one twice.";
      }
      {
        assertion =
          !(lib.any (a: a.secretFile != null) cfg.accounts)
          || declaredStore != "keychain";
        message = "programs.postal: secretFile needs secrets.store = \"file\"; the keychain cannot read a declared file.";
      }
    ];
  } // lib.mkIf cfg.enable {
    home.packages = [ cfg.package ];

    programs.postal.configFile = pkgs.writeText "postal-config.toml" configText;

    # Copies, not xdg.configFile links: postal writes config.toml through a
    # link into the read-only store, and refuses a 0444 secret.
    home.activation.postal = lib.hm.dag.entryAfter [ "linkGeneration" ] (
      ''
        config="${config.xdg.configHome}/postal/config.toml"
        run rm -f "$config"
        run install -Dm644 ${cfg.configFile} "$config"
      ''
      + lib.concatMapStrings
        (a: ''
          dest="${config.xdg.configHome}/postal/secrets/${lib.toLower a.email}"
          run rm -f "$dest"
          run install -Dm600 ${lib.escapeShellArg (toString a.secretFile)} "$dest"
        '')
        (lib.filter (a: a.secretFile != null) cfg.accounts)
    );

    xdg.dataFile = lib.mkIf cfg.mailto.enable {
      "applications/postal.desktop".text = ''
        [Desktop Entry]
        Type=Application
        Name=Postal
        Comment=Write the mail a mailto: link holds
        Exec="${cfg.package}/bin/postal" %u
        Terminal=true
        NoDisplay=true
        MimeType=x-scheme-handler/mailto;
      '';
    };

    xdg.mimeApps.defaultApplications = lib.mkIf cfg.mailto.enable {
      "x-scheme-handler/mailto" = [ "postal.desktop" ];
    };
  };
}
