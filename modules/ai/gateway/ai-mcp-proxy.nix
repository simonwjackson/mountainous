# The AI front door extends the pinned media proxy. Its routing patch must
# never change the shared package or existing non-AI proxies.
{ self, ... }:
{
  perSystem =
    { pkgs, lib, ... }:
    let
      package = self.packages.${pkgs.stdenv.hostPlatform.system}.media-tsnet-proxy.overrideAttrs (old: {
        pname = "ai-mcp-tsnet-proxy";
        patches = (old.patches or [ ]) ++ [ ./_packages/ai-mcp-tsnet-proxy/routing.patch ];
        postPatch = (old.postPatch or "") + ''
          cp ${./_packages/ai-mcp-tsnet-proxy/routes.go} routes.go
          cp ${./_packages/ai-mcp-tsnet-proxy/routes_test.go} routes_test.go
        '';
        postCheck = (old.postCheck or "") + ''
          go vet ./...
        '';
      });
    in
    {
      packages.ai-mcp-tsnet-proxy = package;
      checks.ai-mcp-proxy = import ./_mcp-contract.nix { inherit self pkgs lib package; };
    };
}
