# `fleet switch` between two real machines in a tailnet of their own: `target` starts with systemd-boot from its own disk, so a
# start takes what the boot loader was told, and `hub` is the caller. Each specialisation of `target` is one new system.
{
  pkgs,
  module,
  fleet,
}:
let
  keys = import "${pkgs.path}/nixos/tests/ssh-keys.nix" pkgs;
  certificate = pkgs.runCommand "certificate" { buildInputs = [ pkgs.openssl ]; } ''
    openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes -out cert.pem -keyout key.pem \
      -subj '/CN=hub' -addext "subjectAltName=DNS:hub"
    mkdir -p $out; cp key.pem cert.pem $out
  '';
  tailnet = {
    services.tailscale.enable = true;
    systemd.services.tailscaled.environment.TS_NO_LOGS_NO_SUPPORT = "true";
    security.pki.certificateFiles = [ "${certificate}/cert.pem" ];
  };
  sh = "${pkgs.bash}/bin/sh";
  job = ''
    PATH=${pkgs.coreutils}/bin
    echo one more run >>/run/runs-of-$(basename $0 | cut -d- -f2-)
    was=$(readlink -f /run/current-system)
    while [ "$(readlink -f /run/current-system)" = "$was" ]; do sleep 0.2; done
  '';
  # Runs a while, then does it.
  soon = what: {
    wantedBy = [ "multi-user.target" ];
    serviceConfig.ExecStart = "${pkgs.writeShellScript "soon" "sleep 6; ${what}"}";
  };
in
pkgs.testers.runNixOSTest {
  name = "fleet-switch";
  skipLint = true;
  skipTypeCheck = true;
  # All cases together take 1.5 to 2 hours when the builder is busy; the usual end is after one hour.
  globalTimeout = 14400;

  nodes.hub = {
    imports = [ tailnet ];
    services.headscale = {
      enable = true;
      port = 8080;
      settings = {
        server_url = "https://hub";
        ip_prefixes = [ "100.64.0.0/10" ];
        derp.server = {
          enabled = true;
          region_id = 999;
          stun_listen_addr = "0.0.0.0:3478";
        };
        derp.urls = [ ];
        dns = {
          base_domain = "tailnet";
          override_local_dns = false;
        };
      };
    };
    services.nginx = {
      enable = true;
      virtualHosts.hub = {
        addSSL = true;
        sslCertificate = "${certificate}/cert.pem";
        sslCertificateKey = "${certificate}/key.pem";
        locations."/" = {
          proxyPass = "http://127.0.0.1:8080";
          proxyWebsockets = true;
        };
      };
    };
    networking.firewall.allowedTCPPorts = [ 443 ];
    networking.firewall.allowedUDPPorts = [ 3478 ];
    environment.systemPackages = [
      fleet
      pkgs.git
    ];
    # The caller reads there whether a machine may restart.
    environment.variables.MOUNTAINOUS = "/root/mountainous";
  };

  nodes.target =
    { lib, pkgs, ... }:
    {
      imports = [
        tailnet
        module
      ];
      virtualisation = {
        useBootLoader = true;
        useEFIBoot = true;
        memorySize = 2048;
        qemu.options = [
          "-device i6300esb"
          "-action watchdog=reset"
        ];
      };
      boot.loader.systemd-boot.enable = true;
      boot.loader.efi.canTouchEfiVariables = true;
      boot.loader.timeout = 0;
      boot.kernelModules = [ "i6300esb" ];
      # As on the real machines; the test's own setting restarts at once.
      boot.kernel.sysctl."kernel.panic" = lib.mkForce 0;
      system.switch.enable = true;
      nix.enable = true;
      nix.settings.substituters = lib.mkForce [ ];
      environment.etc."machine-id".text = "1234567890abcdef1234567890abcdef\n";

      # As in modules/fleet/base.nix: ssh only over the tailnet.
      services.openssh = {
        enable = true;
        openFirewall = false;
      };
      users.users.root.openssh.authorizedKeys.keys = [ keys.snakeOilEd25519PublicKey ];
      networking.firewall.interfaces.tailscale0.allowedTCPPorts = [
        22
        8080
      ];

      systemd.services.web = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig.ExecStart = "${pkgs.python3}/bin/python3 -m http.server 8080 --directory /etc/ssh";
      };
      users.users.ann = {
        isNormalUser = true;
        linger = true;
      };
      systemd.user.services.hers = {
        wantedBy = [ "default.target" ];
        unitConfig.ConditionUser = "ann";
        serviceConfig.ExecStart = "${pkgs.coreutils}/bin/sleep infinity";
      };
      # When a test asks for it, it takes 90 s to stop: a switch that has to stop it is cut half way.
      systemd.services.slow = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          ExecStart = "${pkgs.coreutils}/bin/sleep infinity";
          ExecStop = "${sh} -c '[ ! -e /run/slow ] || ${pkgs.coreutils}/bin/sleep 90'";
          TimeoutStopSec = 100;
        };
      };
      # The image is made just large enough for its files; the test gives it a real machine's room.
      environment.systemPackages = [
        pkgs.cloud-utils
        pkgs.e2fsprogs
        # Stands for the votes of the vault: all are there, until a test names one in /run/vote-away, or in /run/vote-away-2 for
        # the second time somebody asks. As the real one, it asks the machine's own too.
        (pkgs.writeShellScriptBin "vault-voters" ''
          [ "$*" = "endpoint health --endpoints https://100.64.0.8:2379,https://100.64.0.9:2379" ] || exit 9
          asked=$(($(cat /run/votes-asked 2>/dev/null || echo 0) + 1)); echo $asked >/run/votes-asked
          bad=0
          for one in 100.64.0.1 100.64.0.8 100.64.0.9; do
            if grep -qsxF $one /run/vote-away /run/vote-away-$asked; then
              bad=1; echo "https://$one:2379 is unhealthy: failed to commit proposal: context deadline exceeded" >&2
            else
              echo "https://$one:2379 is healthy: successfully committed proposal: took = 1ms"
            fi
          done
          exit $bad
        '')
      ];
      systemd.services.etcd = {
        wantedBy = [ "multi-user.target" ];
        environment = {
          ETCD_NAME = "target";
          ETCD_INITIAL_CLUSTER = "second=https://100.64.0.8:2380,target=https://100.64.0.1:2380,third=https://100.64.0.9:2380";
        };
        serviceConfig.ExecStart = "${pkgs.coreutils}/bin/sleep infinity";
      };
      # Runs, and in one new system it ends by itself, without failing.
      systemd.services.quiet = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig.ExecStart = "${pkgs.coreutils}/bin/sleep infinity";
      };
      # Runs, and one new system does not have it.
      systemd.services.dropped = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig.ExecStart = "${pkgs.coreutils}/bin/sleep infinity";
      };
      # As polkit and ModemManager: no target starts them, and what needs the first one stops with it and stays so.
      systemd.services.helper.serviceConfig.ExecStart = "${pkgs.coreutils}/bin/sleep infinity";
      systemd.services.leaner = {
        requires = [ "helper.service" ];
        after = [ "helper.service" ];
        serviceConfig = {
          Restart = "on-failure";
          TimeoutStartSec = 200;
          ExecStartPre = "${sh} -c '[ ! -e /run/leaner-slow ] || ${pkgs.coreutils}/bin/sleep 80; [ ! -e /run/leaner-bad ]'";
          ExecStart = "${pkgs.coreutils}/bin/sleep infinity";
        };
      };
      # Jobs, which a second start would run a second time: by hand, and by a timer. They end when another system comes.
      systemd.services.long-job.serviceConfig.ExecStart = "${pkgs.writeShellScript "long-job" job}";
      systemd.services.timed-job = {
        startAt = "yearly";
        serviceConfig = {
          Restart = "on-failure";
          ExecStart = "${pkgs.writeShellScript "timed-job" job}";
        };
      };
      systemd.services.starts-leaner = {
        wantedBy = [ "multi-user.target" ];
        restartIfChanged = false;
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${pkgs.systemd}/bin/systemctl start --no-block leaner.service";
        };
      };
      # Has a socket, and is started without it too, as systemd-resolved is.
      systemd.sockets.with-socket = {
        wantedBy = [ "sockets.target" ];
        listenStreams = [ "7778" ];
      };
      systemd.services.with-socket = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig.ExecStart = "${pkgs.coreutils}/bin/sleep infinity";
      };
      # Starts again and again, once a test starts it.
      systemd.services.loops-already = {
        unitConfig.StartLimitIntervalSec = 0;
        serviceConfig = {
          ExecStart = "${sh} -c 'sleep 3; exit 1'";
          Restart = "always";
          RestartSec = 2;
        };
        path = [ pkgs.coreutils ];
      };
      # Runs only when somebody asks its socket.
      systemd.sockets.on-demand = {
        wantedBy = [ "sockets.target" ];
        listenStreams = [ "7777" ];
      };
      systemd.services.on-demand.serviceConfig.ExecStart = "${pkgs.coreutils}/bin/sleep infinity";
      # Goes with one new system.
      systemd.user.services.hers-too = {
        wantedBy = [ "default.target" ];
        unitConfig.ConditionUser = "ann";
        serviceConfig.ExecStart = "${pkgs.coreutils}/bin/sleep infinity";
      };
      # When a test asks for it, it crashes after so many seconds and starts again at once: nearly every single look finds it active.
      systemd.services.brittle = {
        wantedBy = [ "multi-user.target" ];
        unitConfig.StartLimitIntervalSec = 0;
        path = [ pkgs.coreutils ];
        script = "[ ! -e /run/brittle ] || { sleep $(cat /run/brittle); exit 1; }; exec sleep infinity";
        serviceConfig = {
          Restart = "always";
          RestartSec = "50ms";
        };
      };
      # When a test asks for it, it comes up only 190 s after that, by trying again.
      systemd.services.slow-up = {
        wantedBy = [ "multi-user.target" ];
        unitConfig.StartLimitIntervalSec = 0;
        path = [ pkgs.coreutils ];
        script = ''
          [ ! -e /run/slow-up ] || [ $(($(date +%s) - $(stat -c %Y /run/slow-up))) -gt 190 ] || exit 1
          exec sleep infinity
        '';
        serviceConfig = {
          Restart = "always";
          RestartSec = 3;
        };
      };
      # Fails today already: it must not count against a new system.
      systemd.services.bad-since-long = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig.ExecStart = "${pkgs.coreutils}/bin/false";
      };
      mountainous.switch = {
        answers = [ "http:8080/" ];
        units = [
          "web.service"
          "ann:hers.service"
          "slow-up.service"
          "brittle.service"
        ];
      };

      specialisation = lib.mapAttrs (_: configuration: { inherit configuration; }) {
        good = {
          environment.etc."new".text = "new";
          systemd.services.web.serviceConfig.Environment = "NEW=1";
        };
        good2.environment.etc."new".text = "newer";
        no-ssh.services.openssh.enable = lib.mkForce false;
        no-tailnet.services.tailscale.enable = lib.mkForce false;
        web-fails.systemd.services.web.serviceConfig.ExecStart = lib.mkForce "${pkgs.coreutils}/bin/false";
        web-loops.systemd.services.web.serviceConfig = {
          ExecStart = lib.mkForce "${sh} -c 'exec ${pkgs.python3}/bin/python3 -m http.server 8080 & sleep 4; kill $!; exit 1'";
          Restart = "always";
          RestartSec = 1;
        };
        # Nobody asks for it by name, and it answers nobody.
        other-loops.systemd.services.restless = {
          wantedBy = [ "multi-user.target" ];
          unitConfig.StartLimitIntervalSec = 0;
          serviceConfig = {
            ExecStart = "${sh} -c '${pkgs.coreutils}/bin/sleep 4; exit 1'";
            Restart = "always";
            RestartSec = 1;
          };
        };
        web-silent.systemd.services.web.serviceConfig.ExecStart =
          lib.mkForce "${pkgs.python3}/bin/python3 -m http.server 8081";
        start-hangs.systemd.services.hangs = {
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${pkgs.coreutils}/bin/sleep infinity";
          };
        };
        # Its rule stays when the system before comes back: only a restart helps.
        network-stays-broken.systemd.services.breaks = soon "${pkgs.iptables}/bin/iptables -I INPUT 1 ! -i lo -j DROP";
        never-restarts = {
          mountainous.switch.mayRestart = false;
          systemd.services.breaks = soon "${pkgs.iptables}/bin/iptables -I INPUT 1 ! -i lo -j DROP";
        };
        panics.systemd.services.breaks = soon "echo c >/proc/sysrq-trigger";
        # Without `panic`, the kernel stands still for ever.
        kernel-hangs.systemd.services.breaks = soon "echo 0 >/proc/sys/kernel/panic; echo c >/proc/sysrq-trigger";
        systemd-hangs.systemd.services.breaks = soon "kill -SEGV 1";
        stop-hangs = {
          systemd.services.slow.serviceConfig.Environment = "NEW=1";
          systemd.services.web.serviceConfig.Environment = "NEW=2";
        };
        other-loader.boot.loader = {
          systemd-boot.enable = lib.mkForce false;
          grub.enable = lib.mkForce false;
          external.enable = true;
          external.installHook = pkgs.writeShellScript "nothing" "exit 0";
        };
        # As the kernel does with a FAT that has an error: errors=remount-ro.
        boot-read-only.boot.loader.systemd-boot.extraInstallCommands =
          "${pkgs.util-linux}/bin/mount -o remount,ro /boot; exit 1";
        helper-changes.systemd.services.helper.environment.NEW = "1";
        quiet-ends.systemd.services.quiet.serviceConfig.ExecStart =
          lib.mkForce "${pkgs.coreutils}/bin/sleep 3";
        fewer = {
          systemd.services.dropped.enable = false;
          systemd.services.on-demand.serviceConfig.Environment = "NEW=1";
        };
        # As a new service with state brings it on a machine with / in RAM; and a disk that is not just that.
        slow-back = {
          mountainous.switch.patience = 240;
          systemd.services.slow-up.environment.NEW = "1";
        };
        brittle-back.systemd.services = {
          brittle.environment.NEW = "1";
          web.serviceConfig.ExecStart = lib.mkForce "${pkgs.coreutils}/bin/false";
        };
        names-nothing.mountainous.switch = {
          answers = lib.mkForce [ ];
          units = lib.mkForce [ ];
        };
        her-units = {
          systemd.user.services.hers.environment.NEW = "1";
          systemd.user.services.hers-too.enable = false;
        };
        more-bound.virtualisation.fileSystems."/var/lib/bound" = {
          device = "/var/kept";
          fsType = "none";
          options = [ "bind" ];
        };
        more-disk.virtualisation.fileSystems."/more" = {
          device = "none";
          fsType = "tmpfs";
        };
        other-start.boot.kernelParams = [ "quiet" ];
        no-entry.boot.loader.systemd-boot.extraInstallCommands = "exit 1";
      };
    };

  testScript = { nodes, ... }: ''
    import re, time

    old = "${nodes.target.system.build.toplevel}"
    new = {
      ${pkgs.lib.concatStringsSep "\n      " (
        pkgs.lib.mapAttrsToList (
          name: s: ''"${name}": "${s.configuration.system.build.toplevel}",''
        ) nodes.target.specialisation
      )}
    }
    quick = "--calm 10 --patience 20 --after 500"

    ${builtins.replaceStrings [ "KEYFILE" ] [ "${keys.snakeOilEd25519PrivateKey}" ] (
      builtins.readFile ./switch-vm.py
    )}
  '';
}
