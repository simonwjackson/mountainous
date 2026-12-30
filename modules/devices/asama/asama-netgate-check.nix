{ self, ... }:
{
  perSystem = { pkgs, lib, ... }:
    let
      c = self.nixosConfigurations.asama.config;
      package = name: lib.findFirst (p: (p.pname or "") == name) null c.environment.systemPackages;
      installed = name:
        lib.elem (package name) c.services.dbus.packages
        && lib.elem (package name) c.systemd.packages
        && lib.elem "dmail" c.users.users.${name}.extraGroups
        && lib.elem "multi-user.target" c.systemd.services.${name}.wantedBy;
    in {
      checks.asama-netgate =
        assert installed "netgate" && installed "divergence";
        pkgs.runCommand "asama-netgate" { } ''
          p=${package "netgate"}
          unit=$p/lib/systemd/system/netgate.service
          grep -Fx "ExecStart=$p/bin/netgate" "$unit"
          for key in AmbientCapabilities CapabilityBoundingSet; do
            grep -Fx "$key=CAP_NET_ADMIN CAP_BPF" "$unit"
          done
          grep -Fx StateDirectory=netgate "$unit"
          grep -F 'own="org.netgate"' $p/share/dbus-1/system.d/org.netgate.conf
          grep -F 'id="org.netgate.configure"' $p/share/polkit-1/actions/org.netgate.policy
          test -x ${package "divergence"}/bin/divergence
          touch $out
        '';
    };
}
