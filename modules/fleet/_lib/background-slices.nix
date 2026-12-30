# Slices at the root for work that others go before.
#
# A weight counts only among the children of one parent, and so does a policy: the idle policy of a unit in system.slice orders the
# threads inside that unit, and its CPUWeight is held against the other units of system.slice. Against user.slice, where people and
# agents work, all of system.slice has one weight, 100, whatever runs in it. So store-room had 80 % of a core on Fuji while 50
# processes waited for four (2026-12-29).
# IOWeight does something only where the disk's scheduler is bfq; Fuji's has none.
{
  systemd.slices = {
    # Cleaning: may wait for as long as somebody works.
    housekeeping = {
      description = "Cleaning, when nobody else wants the machine";
      sliceConfig = {
        CPUWeight = "idle";
        IOWeight = 1;
      };
    };
    # Copies: go last too, but have to end. A twentieth of what users get; launch.nix gives those 10 on a machine that builds.
    copies = {
      description = "Copies to other machines";
      sliceConfig = {
        CPUWeight = 5;
        IOWeight = 5;
      };
    };
  };
}
