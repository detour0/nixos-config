{ pkgs, ... }:
let
  # ask CLI (~/workspace/ask, Forgejo only); its package bundles markstream. Fetched at eval time over ssh
  # (`nix flake metadata --json 'git+ssh://forgejo/homelab/ask.git?rev=<rev>'` -> locked.narHash).
  rev = "cc144ff483e531815ed75bbae4e173031e45af95";
  narHash = "sha256-0cwtP5nka9NORPaaFc1WMTvr6w6yeCdQFkrXRMipHzU=";
  src = fetchGit {
    url = "ssh://forgejo/homelab/ask.git";
    inherit rev narHash;
  };
  # getFlake refuses a string with store-path context; the path is pinned by narHash anyway.
  ask = builtins.getFlake (builtins.unsafeDiscardStringContext "path:${src}?narHash=${narHash}");
in
{
  home.packages = [ ask.packages.${pkgs.stdenv.hostPlatform.system}.default ];
}
