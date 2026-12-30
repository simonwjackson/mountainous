# Three machines that may hold a vault, three voters, and a writer that saves
# made-up logins without a pause. Then machines stop, freeze and lose the
# network. It passes when no login that was told to be saved is lost, and when
# two machines never answer at the same time.
{
  pkgs,
  keeper,
  vaultwarden,
  dump,
  restore,
  # Which vault_keeper_NAME.py runs after the prelude.
  scenario ? "main",
}:
let
  machines = {
    aka = "192.168.1.1";
    fuji = "192.168.1.3";
    rakku = "192.168.1.4";
    yari = "192.168.1.5";
  };
  cloud = "192.168.1.2";
  order = [
    "aka"
    "yari"
    "fuji"
  ];
  keys = pkgs.runCommand "test-keys" { nativeBuildInputs = [ pkgs.openssl ]; } ''
    mkdir -p $out/certificates
    ${pkgs.lib.concatStrings (
      pkgs.lib.mapAttrsToList (host: address: ''
        bash ${../_lib/certificate.sh} ${host} ${address} $out/${host} >$out/certificates/${host}.crt
      '') machines
    )}
    chmod -R a+rX $out
  '';
  common =
    { config, ... }:
    {
      imports = [
        ../_lib/voters.nix
        ../_lib/keeper.nix
      ];
      virtualisation.memorySize = 700;
      # The power that these machines lose is QEMU's, so what they wrote is safe
      # without a flush of the real disk, which can be slow.
      virtualisation.fileSystems."/".options = [ "barrier=0" ];
      environment.systemPackages = [
        pkgs.iptables
        pkgs.sqlite
        pkgs.restic
        dump
        restore
      ];
      environment.etc."made-up".text = "made-up";
      mountainous.vaultKeeperPackage = keeper;
      mountainous.vaultVoters = {
        voters = [
          "rakku"
          "yari"
          "fuji"
        ];
        inherit machines;
        interface = "eth1";
        certificates = "${keys}/certificates";
        keyFile = "${keys}/${config.networking.hostName}/key";
      };
      mountainous.vaultKeepers.vault = {
        inherit order;
        visitors = [ "fuji" ];
        package = vaultwarden;
        webVault = false;
        settings.DOMAIN = "http://vault.test";
        port = 8222;
        peerPort = 8223;
        api = "http://${cloud}:8000";
        plain = "0.0.0.0:8080";
        oauthIdFile = "/etc/made-up";
        oauthSecretFile = "/etc/made-up";
      };
      networking.firewall.allowedTCPPorts = [ 8080 ];
    };
  urls = pkgs.lib.concatMapStringsSep "," (h: "${h}=http://${machines.${h}}:8080") order;
in
pkgs.testers.runNixOSTest {
  name = "vault-keeper-${scenario}";
  globalTimeout = 2400;
  # The scripts share names that a check of one file alone does not see.
  skipTypeCheck = true;
  skipLint = true;
  nodes = {
    aka = common;
    fuji = common;
    rakku = common;
    yari = common;
    cloud = {
      virtualisation.memorySize = 600;
      environment.systemPackages = [ pkgs.python3 ];
      networking.firewall.enable = false;
      systemd.services.fake-tailscale = {
        wantedBy = [ "multi-user.target" ];
        script = "exec ${pkgs.python3}/bin/python3 ${./fake_tailscale.py} 8000 ${toString order}";
      };
    };
  };
  testScript = ''
    URLS = "${urls}"
    WRITER = "python3 ${./vault_writer.py}"
    KEEPER = "${pkgs.lib.getExe keeper}"
    SERVER = "${pkgs.lib.getExe vaultwarden}"
    ${builtins.readFile ./vault_keeper_prelude.py}
    ${builtins.readFile (./. + "/vault_keeper_${scenario}.py")}
  '';
}
