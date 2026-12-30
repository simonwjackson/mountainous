# Slices at the root: for work that others go before, and for the little that goes before others.
#
# A weight counts only among the children of one parent, and so does a policy: the idle policy of a unit in system.slice orders the
# threads inside that unit, and its CPUWeight is held against the other units of system.slice. Against user.slice, where people and
# agents work, all of system.slice has one weight, 100, whatever runs in it. So store-room had 80 % of a core on Fuji while 50
# processes waited for four (2026-12-29).
# IOWeight does something only where the disk's scheduler is bfq; Fuji's has none.
{
  systemd.slices = {
    # Cleaning. Not "idle": who deletes from the Nix store holds its lock, and a command that adds a path waits for an answer from
    # that process. store-room.py asks for more when the disk runs short.
    housekeeping = {
      description = "Cleaning, behind what people do";
      sliceConfig = {
        CPUWeight = 20;
        IOWeight = 20;
      };
    };
    # The only copy of work that somebody just did, every few minutes: goes before the users. At load 50 two runs in a row were cut at their
    # limit and had copied nothing (Fuji, 2026-12-29).
    urgent = {
      description = "Copies that may not wait for other work";
      sliceConfig = {
        CPUWeight = 400;
        IOWeight = 400;
        # Forgerie's server is among the users. On Fuji with all four cores taken, a copy with four threads made it answer in 560 ms instead of
        # 7; with this limit in 9 (2026-12-29).
        CPUQuota = "150%";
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
