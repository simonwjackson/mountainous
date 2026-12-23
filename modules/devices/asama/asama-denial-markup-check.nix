# Asama's screenshot preview card (denial's local/screenshot-preview) offers
# Edit and Share only when denial-markup is on deniald's PATH. deniald runs
# from simon's tty1 login shell (modules/devices/denial/_session/denial.nix), so its PATH
# and XDG_DATA_DIRS are the login environment's: the system profile's bin
# for the card, its share for the launcher's .desktop and icon. This keeps
# Markup installed there, with wl-copy on its wrapper's PATH. Markup alone
# takes GPUI from gpui-markup-source (two-finger pan and pinch); Settings
# and Tasks keep gpui-source, the revision Denial's settings lock names.
# Evaluation only: the package's own install check builds on the aarch64
# builders.
{ self, inputs, ... }:
{
  perSystem =
    { pkgs, lib, ... }:
    let
      c = self.nixosConfigurations.asama.config;
      named = pname: lib.findFirst (p: (p.pname or "") == pname) null c.environment.systemPackages;
      markup = named "denial-markup";
      tasks = named "denial-tasks";
      settings = (named "denial").passthru.settings or null;
      # The GPUI a package's source copies in beside denial-apps.
      copies =
        input: drv:
        let
          plain = builtins.unsafeDiscardStringContext;
        in
        lib.hasInfix (plain "cp -R ${input} $out/gpui") (plain (drv.src.buildCommand or ""));
      environment = c.system.build.setEnvironment.text;
      exported =
        name:
        let
          line = lib.findFirst (lib.hasPrefix "export ${name}=") "" (lib.splitString "\n" environment);
        in
        lib.splitString ":" (lib.removeSuffix "\"" (lib.removePrefix "export ${name}=\"" line));
    in
    {
      checks.asama-denial-markup =
        assert lib.assertMsg (markup != null) "asama: denial-markup is not in environment.systemPackages; the preview card would offer only Delete";
        assert lib.assertMsg (lib.hasInfix "exec " c.environment.loginShellInit && lib.hasInfix "/bin/denial-session" c.environment.loginShellInit) "asama: Denial no longer starts from the login shell; check where deniald's PATH comes from";
        assert lib.assertMsg (lib.elem "/run/current-system/sw/bin" (exported "PATH")) "asama: the login PATH lacks /run/current-system/sw/bin, where denial-markup is";
        assert lib.assertMsg (lib.elem "/run/current-system/sw/share" (exported "XDG_DATA_DIRS")) "asama: XDG_DATA_DIRS lacks /run/current-system/sw/share, where the launcher finds Markup";
        assert lib.assertMsg (lib.all (p: lib.elem p c.environment.pathsToLink) [ "/share/applications" "/share/icons" ]) "asama: the system profile does not link Markup's .desktop and icon";
        assert lib.assertMsg (markup.passthru.wl-clipboard or null != null) "asama: denial-markup is not wrapped with wl-clipboard";
        assert lib.assertMsg (inputs.gpui-markup-source.rev != inputs.gpui-source.rev) "asama: gpui-markup-source is gpui-source; drop it or point it at the fork's integration tag";
        assert lib.assertMsg ((markup.passthru.gpuiSource.rev or null) == inputs.gpui-markup-source.rev && copies inputs.gpui-markup-source markup && !copies inputs.gpui-source markup) "asama: denial-markup is not built with gpui-markup-source";
        assert lib.assertMsg (settings != null && copies inputs.gpui-source settings && !copies inputs.gpui-markup-source settings) "asama: Settings is not built with gpui-source alone (its lock names that GPUI)";
        assert lib.assertMsg (tasks != null && copies inputs.gpui-source tasks && !copies inputs.gpui-markup-source tasks) "asama: Tasks is not built with gpui-source alone";
        pkgs.runCommand "asama-denial-markup" { } "touch $out";
    };
}
