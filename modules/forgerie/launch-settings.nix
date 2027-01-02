# The settings of forgerie-launch on the chat server: which machines builds and tests may go to, what this machine is, and that heavy
# commands go to the line by themselves.
#
# They were files that somebody wrote by hand on zao. Now a new fuji has them at its first start. The launcher and the runner only read
# them. A change in machines.toml or hook.json counts at the next command; one in config.toml needs a restart of forgerie-launch.
#
# config.toml and machines.toml are links into the store. A file made by hand in their place goes at the next switch or start, and does not
# make it fail; the hourly snapshots of the home keep it. So add machines here. To stop one for a while: `forgerie-launch place switch`,
# which writes on that machine and not here. What each takes is said in its own config.toml (forgerie-rs, packaging/launch/config).
#
# After a lasting way back to a system without this module, replace the two links with real files (`cp --remove-destination`). Else a clean-up
# of the store breaks them, and builds run on fuji without a message.
#
# hook.json is a plain file, made only where none is: it is the quick switch when sending builds away goes wrong ({"on": false}).
{ inputs, ... }:
{
  nixos.modules.forgerie-launch-settings =
    { lib, pkgs, ... }:
    let
      folder = "/var/lib/agents/.config/forgerie-launch";
      # The Queue page shows them. The order means nothing, and this machine is always one of them.
      machines = {
        aka = "simon@aka";
        asama = "simon@asama";
        aso = "simonwjackson@aso"; # its port is in ~/.ssh/config
        daisen = "simon@daisen";
        ibuki = "simon@ibuki";
        myoko = "simon@myoko";
        unzen = "simon@unzen";
        yakushi = "simon@yakushi";
        zao = "simonwjackson@zao"; # takes no builds; the Queue page still asks it
      };
      # Their Nix builds nothing itself (max-jobs = 0), so a Nix build does not go there.
      noNix = [
        "asama"
        "daisen"
        "ibuki"
        "zao"
      ];
      files = {
        # Its text alone: a link into the source would bring all of forgerie-rs into the system.
        "config.toml" = builtins.readFile "${inputs.forgerie-rs}/packaging/launch/config/fuji.toml";
        "machines.toml" = lib.concatStrings (
          lib.mapAttrsToList (name: ssh: "[[machine]]\nname = \"${name}\"\nssh = \"${ssh}\"\n${lib.optionalString (lib.elem name noNix) "nix_builds = false\n"}\n") machines
        );
      };
    in
    {
      systemd.tmpfiles.rules = [
        "d /var/lib/agents/.config 0755 forgerie users -"
        "d ${folder} 0755 forgerie users -"
        "f ${folder}/hook.json 0644 forgerie users - ${builtins.toJSON { on = true; }}"
      ]
      ++ lib.mapAttrsToList (
        name: text: "L+ ${folder}/${name} - forgerie users - ${pkgs.writeText name text}"
      ) files;
    };
}
