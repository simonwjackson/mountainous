# In-place port of the running Home Assistant host at 192.168.1.178.
# Do not add the shared disk layer or use an installer against this host.
{
  config,
  inputs,
  self,
  ...
}:
let
  operatorKey = config.mountainous.sshKey;
in
{
  nixos.hosts.rakku = {
    system = "x86_64-linux";
    layers = [
      "server"
      "home-automation"
      "home-network-services"
      "home-exit-node"
      # Who runs the password vault: a vote.
      "vault-voter"
      "cliproxyapi"
      "logbook"
      "logbook-retired"
      "sparkyfitness"
      "sparkyfitness-ingress"
      "tailnet-names"
      "claw-tools"
      "claw-scryer"
      "groceries"
      "knowledge"
      "meetings"
      "storia"
      "synth"
      "pace"
      "service-app-canaries"
      "pace2"
      "claw-ebay"
      "claw-websearch"
      "decision-gateway"
      "ai-gateway-staging"
      "ai-gateway"
      "notify-server"
      "beszel-hub"
      "pi-assistant"
      "signal-responder"
      "vela"
      "vela-car"
      "no-builds"
      # What its services keep goes to Yari (modules/storage/backup/state-backup.nix).
      "state-backup"
    ];
    module =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      {
        imports = [
          (import ../pi/_household.nix { inherit inputs; })
          (inputs.impermanence-rakku + "/nixos.nix")
          ../../disks/rakku-existing.nix
        ];
        # The pinned impermanence leaves fsType unset on its bind mounts. Rakku's
        # old nixpkgs defaulted it to "auto"; the fleet nixpkgs has no default.
        # Remove once impermanence gives each bind mount an explicit fsType.
        fileSystems = lib.listToAttrs (
          map (entry: {
            name = entry.dirPath;
            value.fsType = lib.mkDefault "auto";
          }) config.environment.persistence."/tundra/permafrost".directories
        );
        # NeededForUsers decrypts before /etc's persisted file links are set up.
        # This filesystem is mounted in stage 1, so the key exists on cold boot.
        sops.age.sshKeyPaths = lib.mkForce [ "/tundra/permafrost/etc/ssh/ssh_host_ed25519_key" ];
        environment.systemPackages = [
          pkgs.nftables # Inspect the SparkyFitness ingress guard.
          self.packages.${pkgs.stdenv.hostPlatform.system}.claw-google-auth
        ];
        # Paused, not removed. The independent apps and persistent homes stay.
        mountainous.features.pi-assistant.instances.enable = false;
        mountainous.features.pi-assistant.atlas.enable = false;
        # Off since 2026-12-28 (Simon). Account, data and mount stay; delete an
        # app's line to bring it back (docs/operations/apps-off.md).
        # Pace 2 (the budgets in OpenClaw) has its line in modules/pace/_on.nix.
        mountainous.serviceApps.groceries.enable = false;
        mountainous.serviceApps.knowledge.enable = false;
        mountainous.serviceApps.meetings.enable = false;
        mountainous.serviceApps.pace.enable = false;
        mountainous.serviceApps.storia.enable = false;
        mountainous.serviceApps.synth.enable = false;
        mountainous.features.state-backup = {
          store = "yari";
          onCalendar = "09:20";
          files = [
            "/var/lib/ai-gateway"
            "/var/lib/atlas"
            "/var/lib/beszel-hub"
            "/var/lib/hass"
            "/var/lib/logbook"
            "/var/lib/ntfy-sh"
            "/var/lib/pi-household-notebook"
            "/var/lib/sparkyfitness"
          ]
          ++ map (name: "/var/lib/pi-assistant-${name}") (
            [ "household" ] ++ lib.attrNames config.mountainous.features.pi-assistant.people
          );
          leaveOut = [
            "/var/lib/hass/home-assistant.log*"
            "/var/lib/hass/tts"
            "/var/lib/sparkyfitness/backups-manual"
          ];
          postgres = [ "sparkyfitness_db" ];
          notHere = [
            "/var/lib/postgresql" # dumped, above
            "/var/lib/cliproxyapi" # sign in again
            # Made again, or joined again.
            "/var/lib/NetworkManager"
            "/var/lib/ai-gateway-staging"
            "/var/lib/assistant-tsgo"
            "/var/lib/beszel-notify"
            "/var/lib/containers"
            "/var/lib/etcd"
            "/var/lib/service-app-canary"
            "/var/lib/service-app-single-canary"
            "/var/lib/signal-responder"
            "/var/lib/tailscale"
            "/var/lib/zwave-js"
          ]
          ++ map (name: "/var/lib/tsnet-proxy-${name}") (lib.attrNames config.mountainous.tailnetNames)
          # Off, and copied by hand (docs/operations/apps-off.md). One that comes back has
          # to go into `files`.
          ++ lib.optional (!import ../pace/_on.nix) "/var/lib/pace2"
          ++ map (name: "/var/lib/${name}") (
            lib.attrNames (lib.filterAttrs (_: app: !app.enable) config.mountainous.serviceApps)
          );
        };
        # What it is there for. The patience is for Home Assistant and the AI gateway; how long they take was not measured.
        # Never switch two of rakku, yari and fuji at once: they are the three votes of the vault (modules/vault/vault-keeper.nix).
        # Take the claim `vault-votes` in Forgerie before a switch, and give it back after.
        mountainous.switch = {
          units = [
            "home-assistant.service"
            "zwave-js.service"
            "ntfy-sh.service"
            "notify-hub.service"
            "tsnet-proxy-ntfy.service"
            "beszel-hub.service"
            "tsnet-proxy-beszel.service"
            "ai-gateway.service"
            "cliproxyapi.service"
            "podman-litellm.service"
            "tsnet-proxy-ai.service"
            "sparkyfitness.service"
            "tsnet-proxy-sparkyfitness.service"
            "postgresql.service"
            "etcd.service"
          ];
          answers = [
            "http:8123/manifest.json"
            "https://ntfy.hummingbird-lake.ts.net/v1/health"
            "https://beszel.hummingbird-lake.ts.net/api/health"
            "https://ai.hummingbird-lake.ts.net/v1/models"
            "https://sparkyfitness.hummingbird-lake.ts.net/"
            "tcp:2379"
          ];
          patience = 240;
        };
        mountainous.features.ai-gateway-staging.enable = true;
        mountainous.features.ai-gateway.enable = true;
        mountainous.features.notify-server.enable = true;
        # Beszel and storage alerts get a read-only triage by Simon's assistant.
        mountainous.features.signal-responder = {
          enable = true;
          person = "simon";
        };
        mountainous.features.cliproxyapi = {
          enable = true;
          deployPublicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIGFCc1rafaJq+i2sfHq2RiZdxGMfk/HeNHwKBzGyS7Q cliproxyapi-updater@unzen";
          signingPublicKey = "cliproxyapi-unzen:KgVn63py+E3v950Hko/PdGkqfeSHZjIl0h01bPWac04=";
          geminiApiKeyFile = config.sops.secrets.cliproxyapi-gemini-api-key.path;
        };
        # Nano Banana (Gemini image) key, served through CLIProxyAPI.
        sops.secrets.cliproxyapi-gemini-api-key = {
          sopsFile = ../../secrets/hosts/rakku.yaml;
          owner = "cliproxyapi";
          mode = "0400";
        };
        # Preserve every driver from the original hardware.nix, including USB
        # storage. The general base layer does not carry usb_storage.
        boot.initrd.availableKernelModules = [
          "ahci"
          "xhci_pci"
          "usb_storage"
          "sd_mod"
        ];
        boot.kernelModules = [
          "igb"
          "cp210x"
          "mt7921u"
        ];
        # Keep the DHCP client and NIC identity that already hold the LAN lease.
        networking.networkmanager.enable = lib.mkForce false;
        networking.useDHCP = true;
        networking.wireless.enable = lib.mkForce false;

        # The old host had no firewall. Preserve home discovery/event callbacks
        # on the existing LAN NIC during the port; do not trust the spare NICs.
        networking.firewall = {
          enable = true;
          trustedInterfaces = [
            "enp1s0"
            "tailscale0"
          ];
        };

        services.zwave-js.serialPort = "/dev/serial/by-id/usb-Silicon_Labs_HubZ_Smart_Home_Controller_61600558-if00-port0";
        services.udev.extraRules = ''
          SUBSYSTEM=="tty", ATTRS{idVendor}=="10c4", ATTRS{idProduct}=="8a2a", ATTRS{bInterfaceNumber}=="00", SYMLINK+="zwave"
          SUBSYSTEM=="tty", ATTRS{idVendor}=="10c4", ATTRS{idProduct}=="8a2a", ATTRS{bInterfaceNumber}=="01", SYMLINK+="zigbee"
        '';

        # Preserve UID 1000 and the old home. Cairn's account is added, not a
        # destructive rename. Retire the old login only in a separate change.
        users.users.simon.uid = 1001;
        # Naedoko's runner (user unit naedoko-runner.service) survives logouts.
        users.users.simon.linger = true;
        users.users.simonwjackson = {
          isNormalUser = true;
          uid = 1000;
          home = "/home/simonwjackson";
          extraGroups = [
            "wheel"
            "video"
            "dialout"
          ];
          openssh.authorizedKeys.keys = [ operatorKey ];
          hashedPasswordFile = config.sops.secrets.user-password.path;
        };
        security.sudo.extraRules = [
          {
            users = [ "simonwjackson" ];
            commands = [
              {
                command = "ALL";
                options = [ "NOPASSWD" ];
              }
            ];
          }
        ];

        sops.secrets.zwave-js-secrets = {
          sopsFile = ../../secrets/hosts/rakku.yaml;
          mode = "0400";
        };

        # Oura OAuth client secret for Logbook (modules/logbook/logbook.nix renders it).
        sops.secrets.oura-api-key = {
          sopsFile = ../../secrets/hosts/rakku.yaml;
          mode = "0400";
        };

        # Withings OAuth client secret for Logbook (modules/logbook/logbook.nix renders it).
        sops.secrets.withings-api-key = {
          sopsFile = ../../secrets/hosts/rakku.yaml;
          mode = "0400";
        };

        # Namecheap API key. No service reads it yet.
        sops.secrets.namecheap-api-key = {
          sopsFile = ../../secrets/hosts/rakku.yaml;
          mode = "0400";
        };

        # ai-gateway.service reads the ElevenLabs API key through LoadCredential.
        sops.secrets.elevenlabs-api-key = {
          sopsFile = ../../secrets/hosts/rakku.yaml;
          mode = "0400";
        };
        # No service reads the xAI API key yet.
        sops.secrets.xai-api-key = {
          sopsFile = ../../secrets/hosts/rakku.yaml;
          mode = "0400";
        };

        assertions = [
          {
            assertion = config.system.stateVersion == "24.11";
            message = "Rakku must retain its existing stateVersion.";
          }
          {
            assertion =
              builtins.match ".*@sha256:[0-9a-f]{64}" config.virtualisation.oci-containers.containers.home-assistant.image
              != null;
            message = "Rakku's Home Assistant image must be pinned by digest.";
          }
          {
            assertion = config.users.users.hass.uid == 286 && config.users.groups.hass.gid == 286;
            message = "Rakku must preserve Home Assistant ownership.";
          }
        ];
      };
  };
}
