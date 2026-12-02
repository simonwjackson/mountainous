# SSH out from the phone to the fleet. The host keys are the fleet's own
# record (deploy/known_hosts), so `ssh unzen` checks the key instead of
# asking. The user key is Simon's RSA key, copied by hand to
# ~/.ssh/id_rsa like his other machines (owner, 2026-12-01); it is not in
# Nix or sops.
{ ... }:
{
  programs.ssh.knownHostsFiles = [ ../../../deploy/known_hosts ];
}
