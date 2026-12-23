{ inputs, ... }:
{
  perSystem =
    { pkgs, ... }:
    {
      packages.gogcli = pkgs.callPackage ./_packages/gogcli {
        src = inputs."gogcli-${pkgs.stdenv.hostPlatform.system}-src";
      };
    };
}
