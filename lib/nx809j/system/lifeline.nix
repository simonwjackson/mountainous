# The lifeline, copied from the tabs6 console (../../tabs6/system/lifeline.nix):
# a USB gadget (RNDIS network + ACM serial) at 172.16.42.1, a DHCP server for
# the host, sshd with key-only login, and a root shell on the ACM port. None
# of it depends on NetworkManager, the session or Wi-Fi, so a broken session
# cannot lock us out. 172.16.42.1 is also the port's bring-up address
# (initramfs/init).
#
# networkd owns usb0 only; NetworkManager owns Wi-Fi and leaves usb0 alone
# (network.nix, as the port's 50-nx809j-usb0-unmanaged.conf does).
{
  lib,
  pkgs,
  ...
}:
let
  address = "172.16.42.1";
  prefix = 24;
  # Simon's id_ed25519.pub, the key the tabs6 console trusts.
  simonKey = lib.removeSuffix "\n" (builtins.readFile ./simonwjackson.pub);

  gadget = pkgs.writeShellApplication {
    name = "nx809j-usb-gadget";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.kmod
    ];
    text = builtins.readFile ./usb-gadget.sh;
  };
in
{
  systemd.services.nx809j-usb-gadget = {
    description = "USB gadget (RNDIS network + ACM serial)";
    wantedBy = [ "sysinit.target" ];
    after = [ "sys-kernel-config.mount" ];
    requires = [ "sys-kernel-config.mount" ];
    before = [
      "systemd-networkd.service"
      "serial-getty@ttyGS0.service"
    ];
    unitConfig.DefaultDependencies = false;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = lib.getExe gadget;
    };
  };

  systemd.network.enable = true;
  systemd.network.wait-online.enable = false;
  systemd.network.networks."10-usb-gadget" = {
    matchConfig.Name = "usb0";
    address = [ "${address}/${toString prefix}" ];
    networkConfig = {
      DHCPServer = true;
      ConfigureWithoutCarrier = true;
      LinkLocalAddressing = "no";
      IPv6AcceptRA = false;
    };
    # One address for the host and no default route or DNS, so plugging the
    # phone in never steals the host's internet.
    dhcpServerConfig = {
      PoolOffset = 10;
      PoolSize = 20;
      EmitRouter = false;
      EmitDNS = false;
    };
    linkConfig.RequiredForOnline = "no";
  };
  networking.firewall.trustedInterfaces = [ "usb0" ];

  services.openssh = {
    enable = true;
    # usb0 is trusted (above), so the lifeline reaches SSH; elsewhere only
    # Tailscale does, the fleet baseline.
    openFirewall = false;
    settings = {
      PermitRootLogin = "prohibit-password";
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
    };
  };
  users.users.root.openssh.authorizedKeys.keys = [ simonKey ];
  users.users.simon.openssh.authorizedKeys.keys = [ simonKey ];

  # Root shell on the ACM port, for when the network side is down. Physical
  # USB access already implies control of this unlocked phone.
  systemd.services."serial-getty@ttyGS0" = {
    enable = true;
    wantedBy = [ "getty.target" ];
    serviceConfig.Restart = "always";
    serviceConfig.ExecStart = lib.mkForce [
      ""
      "@${pkgs.util-linux}/sbin/agetty agetty --login-program ${pkgs.shadow}/bin/login --autologin root --keep-baud 115200,57600,38400,9600 %I $TERM"
    ];
  };
}
