# simon's user manager runs from boot to shutdown on every machine that runs
# launched work. Without it, the launcher and all its runs end with the last
# SSH session (off on Myoko, Yakushi, Yari and Fuji until 2026-12-26).
{
  nixos.modules.launch.users.users.simon.linger = true;
}
