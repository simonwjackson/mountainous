{
  python3Minimal,
  replaceVars,
  rsync,
  runCommand,
}:
let
  script = replaceVars ./rsync-guard.py { rsync = "${rsync}/bin/rsync"; };
in
runCommand "rsync-guard" { meta.mainProgram = "rsync"; } ''
  mkdir -p $out/bin
  { echo '#!${python3Minimal}/bin/python3 -IS'; cat ${script}; } > $out/bin/rsync
  chmod +x $out/bin/rsync
''
