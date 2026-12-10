# llama.cpp's llama-server on the host's NVIDIA GPU (CUDA): one vision-language model, OpenAI-compatible API
# (/v1/chat/completions, images as data URLs) on listenAddress, the port open on `interface` only.
# No switch: the host imports it. The host sets the driver (hardware.nvidia) itself.
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  inherit (lib) mkOption types;
  cfg = config.server.llm;

  # Own nixpkgs input, pinned to a fixed rev in flake.nix, so `nix flake update` never moves it: no public cache
  # has this CUDA build, it is compiled once per pin (nixbuild.net or by hand) and copied to the host.
  pinned = import inputs.nixpkgs-llama {
    inherit (pkgs.stdenv.hostPlatform) system;
    config = {
      allowUnfree = true; # CUDA
      cudaCapabilities = [ "6.1" ]; # GTX 1080 (Pascal) only: a much shorter build
      cudaForwardCompat = false;
    };
  };
  # CUDA 13 dropped Pascal; 12 is the last with it. No tests: they cost build time and need no GPU to pass anyway.
  package =
    (pinned.llama-cpp.override {
      cudaSupport = true;
      cudaPackages = pinned.cudaPackages_12;
    }).overrideAttrs
      { doCheck = false; };

  # VisionPsy2-850M (Apache-2.0), Q8_0 (about lossless) plus its vision projector, pinned to a commit
  hf =
    name: hash:
    pkgs.fetchurl {
      url = "https://huggingface.co/qvac/VisionPsy2-850M-GGUF/resolve/b5bc085688ccfa7000829ebfdc23dee970940b05/${name}";
      inherit hash;
    };
  model = hf "VisionPsy2-850M-q8_0.gguf" "sha256-ICwVRYhsz6hSbXyevoPbSM1W2f8AqbK3DtrTOZ7uu00=";
  mmproj = hf "mmproj-VisionPsy2-850M-q8.gguf" "sha256-+4DxzSS8FLNZzBnlUHvNJ7ACtSv4Lv6eKBD+1DXLxdg=";
in
{
  options.server.llm = {
    listenAddress = mkOption {
      type = types.str;
      description = "Address to listen on (the host's NetBird IP).";
    };

    port = mkOption {
      type = types.port;
      default = 8080;
      description = "Port of the API, opened on `interface`.";
    };

    interface = mkOption {
      type = types.str;
      default = config.services.netbird.clients.wt0.interface;
      defaultText = lib.literalExpression "config.services.netbird.clients.wt0.interface";
      description = "Interface the port is opened on.";
    };
  };

  config = {
    services.llama-cpp = {
      enable = true;
      inherit package;
      settings = {
        host = cfg.listenAddress;
        inherit (cfg) port;
        model = "${model}";
        mmproj = "${mmproj}";
        alias = "visionpsy2-850m";
        n-gpu-layers = 99; # every layer on the GPU
        # One request at a time with the whole context: pi's system prompt and tools plus images need the room
        ctx-size = 32768;
        parallel = 1;
        metrics = true; # Prometheus format on /metrics
      };
    };
    systemd.services.llama-cpp = {
      # Without a GPU llama-server falls back to the CPU instead of failing. At boot it raced the driver (loaded a
      # second later); nvidia-persistenced (hardware.nvidia.nvidiaPersistenced) only runs once the driver is up.
      after = [ "nvidia-persistenced.service" ];
      wants = [ "nvidia-persistenced.service" ];
      # The CUDA driver library reads /proc/driver/nvidia, which ProcSubset = "pid" hides
      serviceConfig.ProcSubset = lib.mkForce "all";
    };

    networking.firewall.interfaces.${cfg.interface}.allowedTCPPorts = [ cfg.port ];
  };
}
