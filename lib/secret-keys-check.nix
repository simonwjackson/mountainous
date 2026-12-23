# Every sops secret of one system must have its key in its file. sops-nix checks
# this too, but only when the system builds, and it stops at the first one.
{ pkgs, name, secrets }:
let
  inherit (pkgs) lib;
  wanted = lib.mapAttrsToList (secret: s: { inherit secret; file = "${s.sopsFile}"; inherit (s) key; })
    (lib.filterAttrs (_: s: s.format == "yaml" && s.key != "") secrets);
in
assert wanted != [ ];
pkgs.runCommand "${name}-secret-keys" {
  nativeBuildInputs = [ (pkgs.python3.withPackages (p: [ p.pyyaml ])) ];
  wanted = builtins.toJSON wanted;
  passAsFile = [ "wanted" ];
} ''
  python3 - "$wantedPath" <<'EOF'
  import json, sys, yaml
  missing = []
  for want in json.load(open(sys.argv[1])):
      value = yaml.safe_load(open(want["file"]))
      for part in want["key"].split("/"):
          value = value.get(part) if isinstance(value, dict) else None
      if value is None:
          missing.append(f"{want['secret']}: no key {want['key']} in {want['file']}")
  sys.exit("\n".join(missing) or 0)
  EOF
  touch $out
''
