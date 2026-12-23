# The unpatched driver cannot probe the 26 MHz sensor on Myoko. Drop the
# series once linuxPackages_latest supports this clock and get_selection
# without client info, and the preview and stream work without these patches.
{
  nixos.modules.galaxy-book3-camera = {
    # Felipe Calliari's 2026-09-23 v3 series for Samsung's 26 MHz OV02C10.
    # https://ratatoskr.run/linux-media/2026/09/17632924
    # Myoko only. Hiyori's recovery USB keeps its unpatched kernel.
    boot.kernelPatches =
      (map
        (part: {
          name = "ov02c10-26mhz-v3-${toString part}";
          patch = ./galaxy-book3-camera/ov02c10-v3-${toString part}.patch;
        })
        [
          1
          2
          3
          4
          5
        ]
      )
      ++ [
        # The v3 series was written against 7.3-rc1, where get_selection
        # takes a client_info argument. The locked kernel does not have it.
        {
          name = "ov02c10-get-selection-no-client-info";
          patch = ./galaxy-book3-camera/ov02c10-get-selection-no-client-info.patch;
        }
      ];

  };
}
