# Asama's screen recording (denial's local/screen-record) needs three
# programs on deniald's PATH, which is the tty1 login shell's
# (checks.asama-denial-markup keeps that PATH and the launcher's share):
# screen-record, without which the shell offers no recording; ffmpeg, which
# the recorder and the shell run by name; and denial-clip, which the card
# after a recording opens for Edit and Share. This keeps the three in the
# system profile, on one ffmpeg, with Clip on Markup's GPUI.
#
# The check itself runs that ffmpeg on an aarch64 builder and asks it for
# what a recording uses: libx264 and AAC, the pulse input (the sound) and
# output (Clip's playback), and the MP4 muxer's hybrid_fragmented.
{ self, inputs, ... }:
{
  perSystem =
    { lib, ... }:
    let
      asama = self.nixosConfigurations.asama;
      c = asama.config;
      named = pname: lib.findFirst (p: (p.pname or "") == pname) null c.environment.systemPackages;
      clip = named "denial-clip";
      screenRecord = named "screen-record";
      ffmpeg = named "ffmpeg";
      plain = builtins.unsafeDiscardStringContext;
      # What a package's source copies in beside denial-apps.
      copies =
        input: as: drv:
        lib.hasInfix (plain "cp -R ${input} $out/${as}") (plain (drv.src.buildCommand or ""));
    in
    {
      checks.asama-denial-clip =
        assert lib.assertMsg (screenRecord != null)
          "asama: screen-record is not in environment.systemPackages; the shell would offer no screen recording";
        assert lib.assertMsg (ffmpeg != null)
          "asama: ffmpeg is not in environment.systemPackages; the shell runs it by name for a recording's first frame";
        assert lib.assertMsg (clip != null)
          "asama: denial-clip is not in environment.systemPackages; the card after a recording would offer only Delete";
        assert lib.assertMsg (
          screenRecord.passthru.ffmpeg == ffmpeg && clip.passthru.ffmpeg-headless == ffmpeg
        ) "asama: the recorder, Clip and the session do not share one ffmpeg";
        assert lib.assertMsg (
          clip.passthru.wl-clipboard or null != null
        ) "asama: denial-clip is not wrapped with wl-clipboard";
        assert lib.assertMsg (
          (clip.passthru.gpuiSource.rev or null) == inputs.gpui-markup-source.rev
          && copies inputs.gpui-markup-source "gpui" clip
          && !copies inputs.gpui-source "gpui" clip
        ) "asama: denial-clip is not built with gpui-markup-source";
        assert lib.assertMsg (copies inputs.denial-apps-source "denial-apps"
          clip
        ) "asama: denial-clip is not built from denial-apps-source";
        assert lib.assertMsg (
          screenRecord.passthru.phonewaveSource.rev == inputs.nx809j-phonewave.rev
        ) "asama: screen-record is not built from the Phonewave that nixos-nx809j pins";
        assert lib.assertMsg (
          c.services.pipewire.enable && c.services.pipewire.pulse.enable
        ) "asama: pipewire-pulse is off; a recording would have no sound";
        assert lib.assertMsg (lib.elem "render" c.users.users.simon.extraGroups)
          "asama: simon is not in group render; screen-record opens /dev/dri/renderD128";
        asama.pkgs.runCommand "asama-denial-clip" { nativeBuildInputs = [ ffmpeg ]; } ''
          ffmpeg -hide_banner -encoders >encoders
          grep -qE '^ V[^ ]* libx264 ' encoders
          grep -qE '^ A[^ ]* aac ' encoders
          ffmpeg -hide_banner -devices >devices
          grep -qE '^ DE +pulse ' devices
          ffmpeg -hide_banner -h muxer=mp4 >mp4
          grep -qw hybrid_fragmented mp4
          touch $out
        '';
    };
}
