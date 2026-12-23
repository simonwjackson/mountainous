# Oracle Cloud Ampere A1 VM (aarch64): the OpenClaw host, and the fleet's
# second aarch64 builder.
#
# The disk layout is the permafrost layer (modules/permafrost.nix), installed
# on 2026-10-12 with `nix run .#install`. Change it with `nixos-rebuild`. See
# docs/plans/yari-forgerie-host.md.
{
  # aarch64 builder, at idle priority behind OpenClaw. No /dev/kvm.
  fleet.builders.yari = {
    system = "aarch64-linux";
    cpus = 4;
    hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIvcfPMD8iAvxwWA8Epfk95CvszjzsQSDpetkjgdPZPh";
  };
  fleet.hostKeys.yari = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIvcfPMD8iAvxwWA8Epfk95CvszjzsQSDpetkjgdPZPh";

  nixos.hosts.yari = {
    system = "aarch64-linux";
    layers = [
      "server"
      "permafrost"
      "oracle-vm"
      "builder"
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
    ];
    module = {
      # The Oracle boot volume. The id is the volume's WWN, which stays the
      # same in the RAM installer and the installed system.
      mountainous.permafrost.device = "/dev/disk/by-id/scsi-3600746698fac4cdbbc994001bebb9e91";

      # OpenClaw comes first. Builds use the CPU and disk only when
      # OpenClaw leaves them idle.
      nix.daemonCPUSchedPolicy = "idle";
      nix.daemonIOSchedClass = "idle";

      # Set false only after Simon lifts the no-touch constraint at handoff.
      mountainous.features.openclaw.legacy.enable = false;
      system.stateVersion = "24.11";
    };
  };
}
