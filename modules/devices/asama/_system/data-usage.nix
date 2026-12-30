# Separate service accounts and StateDirectories. Both read dmail on the system bus.
{ inputs, pkgs, lib, ... }:
let
  cross = import ../../denial/_session/denial/cross.nix { inherit inputs pkgs; };
  build = import inputs.nixpkgs { system = "x86_64-linux"; };
  service = name: source: tools:
    let
      src = "${source}/services/modem/${name}";
      package = cross.callWithPlans ({ rustPlatform }:
        rustPlatform.buildRustPackage {
          pname = name;
          version = "0.1.0-${source.shortRev}";
          inherit src;
          cargoLock.lockFile = "${src}/Cargo.lock";
          nativeBuildInputs = tools;
          postInstall = ''
            unit=$out/lib/systemd/system/${name}.service
            install -Dm644 packaging/${name}.service "$unit"
            substituteInPlace "$unit" --replace-fail /usr/bin/${name} "$out/bin/${name}"
            install -Dm644 packaging/org.${name}.conf $out/share/dbus-1/system.d/org.${name}.conf
            install -Dm644 packaging/org.${name}.policy $out/share/polkit-1/actions/org.${name}.policy
          '';
          meta.license = lib.licenses.mit;
        }) { };
    in {
      users.users.${name} = {
        isSystemUser = true;
        group = name;
        extraGroups = [ "dmail" ];
      };
      users.groups.${name} = { };
      services.dbus.packages = [ package ];
      systemd.packages = [ package ];
      environment.systemPackages = [ package ];
      systemd.services.${name}.wantedBy = [ "multi-user.target" ];
    };
in
lib.mkMerge [
  (service "divergence" inputs.divergence-source [ ])
  # build.rs compiles the header-free filter with clang -target bpfel.
  (service "netgate" inputs.netgate-source [ build.llvmPackages.clang-unwrapped ])
]
