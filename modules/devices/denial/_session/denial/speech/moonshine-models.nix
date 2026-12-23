# Moonshine's English streaming models, as moonshine-voice 0.1.6's catalog
# names them (core/moonshine-model-catalog.cpp, quantized_26_11_02).
# `$out/<size>-streaming-en/` is the folder speechd loads.
{
  lib,
  fetchurl,
  linkFarm,
}:
let
  base = "https://download.moonshine.ai/model";
  dir = "quantized_26_11_02";
  files = {
    medium = {
      "adapter.ort" = "sha256-y8JdoJt4HTx+RRn+fnhp1HyqZlnnO31vPcwAYTpZR68=";
      "cross_kv.ort" = "sha256-WpOFZRXuK6V3q5aPEjilW4Tm1MxVsAX32C1hjXstsPw=";
      "decoder_kv.ort" = "sha256-g5FsNf4RmZqxA0y8hAYCJotPBUKC1NfgN2/y5V3NSBA=";
      "decoder_kv_with_attention.ort" = "sha256-sUpROT2u+7IxEA4RTovB2DKI2S0pchdty7igUQuLRsM=";
      "encoder.ort" = "sha256-Kc63yDh2tEosRyAPX4ZMYC5KkdgP2KCbFyRrW2TyNB0=";
      "frontend.model.ort" = "sha256-cNO43pTjuOO4Gw+7AZ4ypn0+tAoXQpLg2y41Nr3YM7o=";
      "frontend.weights.ort" = "sha256-Ynk0tBXI228nWhTln/QZQ2snJ54Au8jqMKJ0lz38bew=";
      "streaming_config.json" = "sha256-KOg7eijpFHJpKgNeDa4xFkIq5DrrK+9e2CLETOibiK8=";
      "tokenizer.bin" = "sha256-aISzX9Y3fUxNMjNqC8FS82tk0eRbZQNoPNwjglCoRy0=";
    };
    small = {
      "adapter.ort" = "sha256-EA1IBqO6Gbc5+prlyVLk1SZ5gwkO6koIXgjT4L/Wh1s=";
      "cross_kv.ort" = "sha256-qg7QM7cGXvdEw23OACKMcItD8vJBDo7HgqlgEFyFlfc=";
      "decoder_kv.ort" = "sha256-5PrjhphRuGEXe14WGcd+ySYjZbJ0fsMiKY0RdT6Is40=";
      "decoder_kv_with_attention.ort" = "sha256-wN30oUNXUtoJC3t2ANtBbI4hT/YFxNofwL+91LV2XC4=";
      "encoder.ort" = "sha256-9hSG3HsBfO6ZGWNm3Ml3oXP0Xy84ewt5d2ldDwVl0jQ=";
      "frontend.model.ort" = "sha256-So1e9+maXjAR2/Cf+sQXYFZYfyrsIPiF1ga59V++1Ag=";
      "frontend.weights.ort" = "sha256-U3nz3+voScbLrPhPCqdEGVb5Vy7+FyDUSqJn59/5MFY=";
      "streaming_config.json" = "sha256-JvAravsi1ghxpe/YXD045WnMDdtsXrbpPTJgFSropHo=";
      "tokenizer.bin" = "sha256-aISzX9Y3fUxNMjNqC8FS82tk0eRbZQNoPNwjglCoRy0=";
    };
  };
  model =
    size:
    lib.mapAttrsToList (file: hash: {
      name = "${size}-streaming-en/${file}";
      path = fetchurl {
        url = "${base}/${size}-streaming-en/${dir}/${file}";
        inherit hash;
      };
    }) files.${size};
  farm = sizes: linkFarm "moonshine-models-en" (lib.concatMap model sizes);
in
# Medium only: it is the system's default model. Small, like every other
# model, is the user's download (speechd's catalogue, DownloadModel).
(farm [ "medium" ]).overrideAttrs (old: {
  passthru = (old.passthru or { }) // {
    medium = farm [ "medium" ];
    small = farm [ "small" ];
  };
  meta = {
    description = "Moonshine English streaming speech model (Medium)";
    homepage = "https://github.com/moonshine-ai/moonshine";
    license = lib.licenses.mit;
  };
})
