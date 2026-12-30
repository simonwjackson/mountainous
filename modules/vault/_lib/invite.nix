# `vault-invite`, for a vault that is a service of its own and for one in a keeper.
{
  pkgs,
  name,
  # Its files, with a token for a few seconds. The server reads `env` in it.
  folder,
  # Who reads that file.
  reader ? "root",
  # Where the invitation goes, and what the person opens.
  server,
  site,
  # The command that starts the server again with the settings in `env`.
  restart,
  inputs ? [ ],
}:
pkgs.writeShellApplication {
  inherit name;
  runtimeInputs = [
    pkgs.coreutils
    pkgs.curl
    pkgs.jq
    pkgs.libargon2
    pkgs.openssl
  ]
  ++ inputs;
  runtimeEnv = {
    DIR = folder;
    READER = reader;
    SERVER = server;
    SITE = site;
    RESTART = restart;
  };
  text = builtins.readFile ../vault-invite.sh;
}
