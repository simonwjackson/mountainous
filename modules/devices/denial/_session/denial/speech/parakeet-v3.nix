# Parakeet TDT 0.6B v3 (int8, sherpa-onnx export): speechd's default
# engine, 25 European languages. The same archive and SHA-256 as speechd's
# download catalogue (src/catalogue.rs, "parakeet-v3"); $out is a model
# folder with the same model.toml a download writes, so speechd runs it
# through a `type = "model"` entry.
{ lib, fetchurl, runCommand }:
let
  dir = "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8";
  archive = fetchurl {
    url = "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/${dir}.tar.bz2";
    sha256 = "a2bc508667e1016024d4a335627c1f3d866a0b9e70a2279fed299b18e756e3d1";
  };
  languages = [
    "bg" "hr" "cs" "da" "nl" "en" "et" "fi" "fr" "de" "el" "hu" "it"
    "lv" "lt" "mt" "pl" "pt" "ro" "sk" "sl" "es" "sv" "ru" "uk"
  ];
  manifest = ''
    engine = "sherpa"
    name = "Parakeet TDT 0.6B v3 (25 European languages)"
    streaming = false
    model_type = "nemo_transducer"
    encoder = "encoder.int8.onnx"
    decoder = "decoder.int8.onnx"
    joiner = "joiner.int8.onnx"
    tokens = "tokens.txt"
    languages = [${lib.concatMapStringsSep ", " (l: ''"${l}"'') languages}]
  '';
in
runCommand "parakeet-v3"
  {
    passAsFile = [ "manifest" ];
    inherit manifest;
    meta = {
      description = "Parakeet TDT 0.6B v3 speech model (int8, sherpa-onnx)";
      homepage = "https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3";
      license = lib.licenses.cc-by-40;
    };
  }
  ''
    mkdir -p $out
    tar xjf ${archive} -C $out --strip-components=1 \
      ${dir}/encoder.int8.onnx ${dir}/decoder.int8.onnx ${dir}/joiner.int8.onnx ${dir}/tokens.txt
    cp $manifestPath $out/model.toml
    test -s $out/encoder.int8.onnx && test -s $out/tokens.txt
  ''
