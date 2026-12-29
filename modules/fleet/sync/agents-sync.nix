# ~/.agents (shared agent skills) follows pi: every host that syncs pi
# settings. Only the working tree is shared, never its Git repository. That one
# lay on the old Zao, which was a peer until its new installation.
{ config, ... }:
{
  mountainous.fleetSync.folders.agents = {
    inherit (config.mountainous.fleetSync.folders.pi) hosts;
    path = ".agents";
    ignore = [
      # Every Git file and directory at any depth: .git, .gitignore,
      # .gitattributes, .gitmodules, and nested repositories' .git.
      "(?d).git*"
      "(?d)__pycache__"
      "(?d)node_modules"
      "(?d).DS_Store"
      "*.swp"
      "*~"
    ];
  };
}
