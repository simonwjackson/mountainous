# Mobile network: ModemManager over QRTR/QMI, data through IPA
# (rmnet_ipa0 -> qmapmux0.0), as the port's README describes for a
# ModemManager system. Calls and SMS in Denial need Phonewave's dmail and
# callaudio instead, which conflict with ModemManager; not here (README).
#
# Verified 2026-12-01 with a T-Mobile US SIM: registered on LTE + 5G NR,
# IPv6 data on qmapmux0.0.
{
  config,
  lib,
  pkgs,
  ...
}:
{
  networking.modemmanager.enable = true;
  # ModemManager 1.24.2 aborts in its cleanup (mm_iface_modem_count_bearers:
  # assertion max >= ctx.count) whenever it stops or the phone suspends with
  # mobile data up: on IPA every bearer is multiplexed, and the cleanup
  # compared active bearers with the non-multiplexed maximum, 0. Seen
  # 2026-12-01 at every switch-to-configuration and at every s2idle entry;
  # after a few restarts ModemManager lost the modem and mobile data stayed
  # down. The upstream fix (0edcb916, main, 2025-10-03) is not in a release.
  # TODO: drop the patch once nixpkgs ships a ModemManager that has it.
  networking.modemmanager.package = pkgs.modemmanager.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [
      ./modemmanager/base-manager-fix-cleanup-of-multiplexed-bearers.patch
    ];
  });
  # NetworkManager takes every hardware device down before suspend unless it
  # has wake-on-LAN, so mobile data dropped and reconnected at each s2idle
  # entry (26 times in 3 min, a new qmapmux link and IPv6 address each time;
  # 2026-12-01), although ModemManager keeps the modem up in quick mode. The
  # patch leaves modem devices to ModemManager's own suspend handling.
  # TODO: send it upstream, or drop it if NetworkManager gains a setting.
  networking.networkmanager.package = pkgs.networkmanager.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [
      ./networkmanager/keep-modems-through-suspend.patch
    ];
  });
  systemd.services.ModemManager = {
    # The modem stays up through s2idle and wakes the phone for calls and
    # data (nx809j-sleep). The default hooks tear every modem down before
    # each sleep and probe it again after it, and the sleep policy sleeps
    # for seconds at a time; quick mode only re-syncs state on resume.
    serviceConfig.ExecStart = [
      ""
      "${config.networking.modemmanager.package}/sbin/ModemManager --test-quick-suspend-resume"
    ];
    wantedBy = [ "multi-user.target" ];
    after = [ "nx809j-sim-provision.service" ];
    wants = [ "nx809j-sim-provision.service" ];
  };

  # ./device/nx809j-sim-provision: the modem opens no SIM provisioning
  # session by itself (Android's RIL asks for it).
  systemd.services.nx809j-sim-provision = {
    description = "Open the SIM's provisioning session on the modem";
    after = [
      "rmtfs.service"
      "tqftpserv.service"
    ];
    wants = [ "rmtfs.service" ];
    before = [ "ModemManager.service" ];
    path = [
      pkgs.libqmi
      pkgs.gawk
      pkgs.gnugrep
      pkgs.coreutils
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.bash}/bin/bash ${./device/nx809j-sim-provision}";
    };
  };

  # IPv4 over the IPv6-only mobile data: 464XLAT through clatd (TAYGA).
  # NetworkManager's own CLAT (ipv4.clat) cannot do it: it takes the NAT64
  # prefix only from a router advertisement, and T-Mobile's RA on
  # qmapmux0.0 carries no PREF64 option (rdisc6, 2026-12-01). clatd starts
  # only while no IPv4 default route exists, so Wi-Fi and Ethernet keep
  # native IPv4; NetworkManager's dispatcher restarts it on every link
  # change. The prefix is set, not discovered: Tailscale owns the system
  # DNS (~.), so an RFC 7050 lookup of ipv4only.arpa never reaches the
  # carrier's DNS64. T-Mobile US answers on the well-known prefix (checked
  # 2026-12-01: ping 64:ff9b::8.8.8.8 over qmapmux0.0, and a test CLAT gave
  # IPv4 172.59.226.123 from ifconfig.co). Its own DNS64 synthesizes
  # 2607:7700:0:27::/96 (ipv4only.arpa from fd00:976a::9); both reach the
  # NAT64.
  # TODO: discover the prefix per network if another carrier or an
  # IPv6-only Wi-Fi with a different NAT64 prefix matters.
  services.clatd = {
    enable = true;
    settings.plat-prefix = "64:ff9b::/96";
  };
  # clatd exits with an error when no IPv6 route reaches the prefix yet:
  # the home LAN has no IPv6 default route, and mobile data reconnects after
  # a ModemManager restart and after each sleep. Without a route there is
  # nothing to translate to, so skip the start instead of failing it (a
  # failed unit also failed switch-to-configuration); the dispatcher starts
  # clatd again when the mobile link comes up. Other failures retry.
  systemd.services.clatd.serviceConfig = {
    ExecCondition = "${pkgs.runtimeShell} -c '${pkgs.iproute2}/bin/ip -6 route get ${lib.head (lib.splitString "/" config.services.clatd.settings.plat-prefix)} >/dev/null 2>&1 || exit 1'";
    Restart = "on-failure";
    RestartSec = 30;
  };

  # The SIM's data profile. T-Mobile US is IPv6-only (bearer ipv4v6, IPv6
  # address only); IPv4 comes from clatd above.
  networking.networkmanager.ensureProfiles.profiles.mobile = {
    connection = {
      id = "mobile";
      type = "gsm";
      autoconnect = true;
    };
    gsm = {
      apn = "fast.t-mobile.com";
      pin-flags = 4;
      password-flags = 4;
    };
    ipv4.method = "auto";
    ipv6.method = "auto";
  };
}
