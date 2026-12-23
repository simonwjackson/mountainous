# SSH out from the phone to the fleet. The host keys are the fleet's own
# record (deploy/known_hosts), so `ssh unzen` checks the key instead of
# asking. The user key is the phone's own simon@asama key, from sops, at
# ~simon/.ssh/id_ed25519 (fleet.userKeys.asama, modules/fleet/access/user-keys.nix).
{ ... }:
{
  programs.ssh.knownHostsFiles = [ ../../../../deploy/known_hosts ];
}
