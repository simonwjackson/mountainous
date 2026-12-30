# Oracle Cloud Ampere A1 VM (aarch64): the OpenClaw and Matrix host. It
# builds nothing since 2026-12-25 (Simon: "yari will not be a build server").
#
# The disk layout is the permafrost layer (modules/fleet/install/permafrost.nix), installed
# on 2026-10-12 with `nix run .#install`. Change it with `nixos-rebuild`. See
# docs/plans/yari-forgerie-host.md.
let
  hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIvcfPMD8iAvxwWA8Epfk95CvszjzsQSDpetkjgdPZPh";
in
{
  # Its identity as a build client: it sends every build away.
  fleet.hostKeys.yari = hostKey;

  nixos.hosts.yari = {
    system = "aarch64-linux";
    layers = [
      "server"
      "permafrost"
      "oracle-vm"
      "send-builds"
      "store-room"
      "openclaw"
      "tailnet-names"
      # Synapse on the tailnet only (https://matrix.<tailnet>), for Sennit
      # and mautrix bridges later.
      "matrix"
      # Google Voice texts in Matrix (@gvoicebot), for Simon only.
      "matrix-gvoice"
      # Telegram in Matrix (@telegrambot), for Simon only.
      "matrix-telegram"
      # Signal in Matrix (@signalbot), a linked device of Simon's account.
      "matrix-signal"
      # WhatsApp in Matrix (@whatsappbot), a linked device of Simon's account.
      "matrix-whatsapp"
      # Microsoft Teams in Matrix (@teamsbot), for Simon only.
      "matrix-teams"
      # Discord in Matrix (@discordbot), signed in through the bot only.
      "matrix-discord"
      # LinkedIn messages in Matrix (@linkedinbot), for Simon only.
      "matrix-linkedin"
      # Instagram messages in Matrix (@instagrambot), for Simon only.
      "matrix-instagram"
      # Link previews for Whomever, behind the Matrix name.
      "whomever-proxy"
      # Alarms into Matrix when ntfy on Rakku does not take them.
      "alarm-relay"
      # The encrypted copy of the password vault, and its watch.
      "vault-store"
      # Who runs the vault: a vote, a stand-in, and a try-out with made-up logins.
      "vault-voter"
      "vault-stand-in"
      "vault-test"
      # Its assistants' state goes to Aka, and it keeps Rakku's
      # (modules/storage/backup/state-backup.nix).
      "state-backup"
      "state-backup-store"
    ];
    module = { config, lib, ... }: {
      # Keys only. PasswordAuthentication is off everywhere, but PAM would still ask for one this way.
      services.openssh.settings.KbdInteractiveAuthentication = false;
      mountainous.features.state-backup =
        let
          gateways = lib.filterAttrs (_: c: c.config.systemd.services ? openclaw-gateway) config.containers;
          inside = map (name: "/var/lib/nixos-containers/${name}/var/lib") (lib.attrNames gateways);
          each = lib.concatMap (what: map (dir: "${dir}/${what}") inside);
        in
        {
          store = "aka";
          onCalendar = "03/6:50:00";
          keepLast = 4;
          files =
            each [
              "openclaw"
              "tailscale" # the front door knows each gateway by its node
            ]
            ++ [ "/var/lib/alarm-relay" ];
          # Made again, or signed in again.
          leaveOut = each [
            "openclaw/browser"
            "openclaw/logs"
            "openclaw/tmp"
          ];
          notHere = [
            # In Matrix's own backup (modules/matrix/matrix-backup.nix).
            "/var/lib/matrix-backup-dump"
            "/var/lib/matrix-synapse"
            "/var/lib/postgresql"
            "/var/lib/tsnet-proxy-matrix"
            # A vote and copies that other machines hold too (modules/vault).
            "/var/lib/etcd"
            "/var/lib/vault-backup"
            "/var/lib/vault-keeper-vault"
            "/var/lib/vault-keeper-vault-test"
            # What a watch has said last.
            "/var/lib/matrix-bridge-watch"
            "/var/lib/vault-watch"
            # State of services with a passing account.
            "/var/lib/private"
          ];
        };
      mountainous.features.state-backup-store = {
        client = "rakku";
        clientKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIA3jARrheLM/MCNjPqnz9Xzj8ukaKmYRLMvwSTWryyLR";
        hours = 30;
      };

      # What it is there for. The assistants' gateways answer by names of their own; how long they take after a restart was not measured.
      # Never switch two of rakku, yari and fuji at once: they are the three votes of the vault (modules/vault/vault-keeper.nix).
      # Take the claim `vault-votes` in Forgerie before a switch, and give it back after.
      mountainous.switch = {
        units = [
          "matrix-synapse.service"
          "matrix-router.service"
          "tsnet-proxy-matrix.service"
          "postgresql.service"
          "mautrix-discord.service"
          "mautrix-gvoice.service"
          "mautrix-instagram.service"
          "mautrix-linkedin.service"
          "mautrix-signal.service"
          "mautrix-teams.service"
          "mautrix-telegram.service"
          "mautrix-whatsapp.service"
          "container@claw-simon.service"
          "container@openclaw.service"
          "etcd.service"
          "vault-backup-fresh.timer"
          "vault-watch.timer"
        ];
        answers = [
          "https://matrix.hummingbird-lake.ts.net/_matrix/client/versions"
          "https://flakey.hummingbird-lake.ts.net/healthz"
          "https://snowy.hummingbird-lake.ts.net/healthz"
          "tcp:2379"
        ];
        patience = 240;
        # Goes once Yari has had its watched start: it has not started since its initrd and kernel parameters changed.
        mayRestart = false;
      };

      # The Oracle boot volume. The id is the volume's WWN, which stays the
      # same in the RAM installer and the installed system.
      mountainous.permafrost.device = "/dev/disk/by-id/scsi-3600746698fac4cdbbc994001bebb9e91";

      # Serve the per-person gateways, not the legacy container.
      mountainous.features.openclaw.legacy.enable = false;
    };
  };
}
