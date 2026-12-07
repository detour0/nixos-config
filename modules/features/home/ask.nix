{ pkgs, osConfig, ... }:
let
  # ask CLI (~/workspace/ask, Forgejo only); its package bundles markstream. Fetched at eval time over ssh
  # (`nix flake metadata --json 'git+ssh://forgejo/homelab/ask.git?rev=<rev>'` -> locked.narHash).
  rev = "f3a14f86f9244a8634eaaac9cf82375ef5dab6cd";
  narHash = "sha256-9wGXc06F4R2uLp+rnUJpOHvR4TxwfIu+Ork750wVOAE=";
  src = fetchGit {
    url = "ssh://forgejo/homelab/ask.git";
    inherit rev narHash;
  };
  # getFlake refuses a string with store-path context; the path is pinned by narHash anyway.
  ask = builtins.getFlake (builtins.unsafeDiscardStringContext "path:${src}?narHash=${narHash}");
in
{
  home.packages = [ ask.packages.${pkgs.stdenv.hostPlatform.system}.default ];
  # Token for ask.fflaig.de from the sops secret (profiles/dev.nix); $ASK_TOKEN still wins when set.
  xdg.configFile."ask/config.yaml".text = ''
    server:
      token_file: ${osConfig.sops.secrets.ASK_API_TOKEN.path}
  '';
}
