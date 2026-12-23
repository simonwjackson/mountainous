{ inputs }:
# Lists in shared layers (notably desktop and base) merge in registration
# order. Keep that order independent of the feature directory. import-tree
# skips /_ files and directories; those belong to their explicit callers.
builtins.sort (a: b: builtins.baseNameOf a < builtins.baseNameOf b) (
  inputs.import-tree.leaves ../modules
)
