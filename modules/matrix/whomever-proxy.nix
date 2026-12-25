# The proxy of Whomever, Simon's messenger (~/code/inbox on Zao): it
# asks the outside world, so that his phone never contacts a site itself.
# That is link previews: a page's title, description, site name and picture;
# and a search for GIFs at KLIPY. Without a key of KLIPY
# (mountainous.features.matrix.klipyKeyFile) that answers gifs_unavailable, and
# the app says so. KLIPY wants to approve a proxy in writing first:
# https://docs.klipy.com/getting-started/integration-requirements
#
# Synapse has previews too, and they stay off (url_preview_enabled): it would
# read hostile pages inside the homeserver and keep their pictures in the media
# store, and so in every backup.
#
#   https://matrix.<tailnet>/_whomever/v1/...   (modules/matrix/matrix-router.nix)
#
# It also sends the rest of a file of Synapse, where a download stopped: Synapse
# starts over each time. The router gives it only requests with a Range.
#
# The interface is docs/server-api.md in the app's repository. The program
# listens on loopback, behind the Matrix name, so only the tailnet reaches it;
# and it lets in only an access token that Synapse says is the Matrix admin's.
#
# A page's address comes from other people, so two layers keep it out of the
# network here:
#   - the program checks the address of every connection it opens, after DNS
#     and on each redirect (modules/matrix/_packages/whomever-proxy/address.go)
#   - the kernel drops the unit's packets to private ranges (IPAddressDeny).
#     It cannot refuse loopback, where Synapse answers.
{ self, ... }:
let
  port = 8010;
  # What the unit may never reach. Loopback and the tailnet's DNS server are
  # the exceptions: Synapse, and the names of sites.
  private = [
    "0.0.0.0/8"
    "10.0.0.0/8"
    "100.64.0.0/10"
    "169.254.0.0/16"
    "172.16.0.0/12"
    "192.0.0.0/24"
    "192.168.0.0/16"
    "198.18.0.0/15"
    "224.0.0.0/3"
    "fc00::/7"
    "fe80::/10"
    "ff00::/8"
    "64:ff9b::/96"
    "2002::/16"
  ];
  reachable = [
    "localhost"
    "100.100.100.100/32"
    "fd7a:115c:a1e0::53/128"
  ];
in
{
  perSystem =
    { pkgs, lib, ... }:
    let
      problems = lib.concatLists (
        lib.mapAttrsToList (
          host: system:
          let
            c = system.config;
            matrix = c.mountainous.features.matrix;
            unit = c.systemd.services.whomever-proxy;
            start = unit.serviceConfig.ExecStart;
            want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
          in
          lib.optionals (c.systemd.services ? whomever-proxy) (
            want (lib.hasInfix "-listen 127.0.0.1:${toString port} " start) "the proxy listens beyond loopback"
            ++ want (lib.hasSuffix "-user @${matrix.admin}:${c.services.matrix-synapse.settings.server_name}" start) "the proxy lets someone besides the Matrix admin in"
            ++ want (
              matrix.apps.whomever or "" == "http://127.0.0.1:${toString port}"
            ) "the router does not send /_whomever/ to the proxy"
            ++ want (
              unit.serviceConfig.IPAddressDeny == private && unit.serviceConfig.IPAddressAllow == reachable
            ) "the kernel lets the proxy into private networks"
          )
        ) self.nixosConfigurations
      );
      package = pkgs.callPackage ./_packages/whomever-proxy { };
    in
    {
      packages.whomever-proxy = package;
      # The wiring, and the program with its tests.
      checks.whomever-proxy =
        if problems == [ ] then
          package
        else
          throw "whomever-proxy:\n  ${lib.concatStringsSep "\n  " problems}";
    };

  nixos.modules.whomever-proxy =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      matrix = config.mountainous.features.matrix;
      server = config.services.matrix-synapse.settings.server_name;
      key = matrix.klipyKeyFile;
    in
    {
      options.mountainous.features.matrix.klipyKeyFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "/run/secrets/klipy-key";
        description = "File with the key of KLIPY, for GIFs in Whomever. A path at run time, never in the store.";
      };

      config.mountainous.features.matrix = {
        apps.whomever = "http://127.0.0.1:${toString port}";
        rest = "http://127.0.0.1:${toString port}";
      };

      config.systemd.services.whomever-proxy = {
        description = "Link previews and GIFs for the Whomever messenger";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [
          "network-online.target"
          "matrix-synapse.service"
        ];
        environment.GOMEMLIMIT = "160MiB";
        serviceConfig = {
          ExecStart = lib.concatStringsSep " " [
            (lib.getExe self.packages.${pkgs.stdenv.hostPlatform.system}.whomever-proxy)
            "-listen 127.0.0.1:${toString port}"
            "-homeserver http://127.0.0.1:${toString matrix.port}"
          ]
          + lib.optionalString (key != null) " -klipy-key-file %d/klipy"
          + " -user @${matrix.admin}:${server}";
          LoadCredential = lib.optional (key != null) "klipy:${key}";
          DynamicUser = true;
          Restart = "on-failure";
          RestartSec = "5s";
          IPAddressAllow = reachable;
          IPAddressDeny = private;
          # OpenClaw comes first on Yari, as for Synapse.
          CPUWeight = lib.mkDefault 50;
          IOWeight = lib.mkDefault 50;
          MemoryHigh = lib.mkDefault "192M";
          MemoryMax = lib.mkDefault "256M";
          CapabilityBoundingSet = "";
          LockPersonality = true;
          MemoryDenyWriteExecute = true;
          NoNewPrivileges = true;
          PrivateDevices = true;
          PrivateTmp = true;
          PrivateUsers = true;
          ProtectClock = true;
          ProtectControlGroups = true;
          ProtectHome = true;
          ProtectHostname = true;
          ProtectKernelLogs = true;
          ProtectKernelModules = true;
          ProtectKernelTunables = true;
          ProtectProc = "invisible";
          ProtectSystem = "strict";
          RestrictAddressFamilies = [
            "AF_INET"
            "AF_INET6"
          ];
          RestrictNamespaces = true;
          RestrictRealtime = true;
          RestrictSUIDSGID = true;
          SystemCallArchitectures = "native";
          SystemCallFilter = [ "@system-service" ];
          UMask = "0077";
        };
      };
    };
}
