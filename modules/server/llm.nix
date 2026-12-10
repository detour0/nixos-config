# llama.cpp's llama-server on the host's NVIDIA GPU (CUDA) in router mode: OpenAI-compatible API (/v1/chat/completions,
# images as data URLs) and web UI on listenAddress, the port open on `interface` only. Models are not in Nix: GGUF files
# copied by hand into modelsDir (owned by modelsOwner), one model on the GPU at a time, loaded on first request. A model
# with several files (a vision model with its mmproj-*.gguf, shards) goes into a subdirectory; the model's name is the
# file name without .gguf or the subdirectory name. The server reads modelsDir at start: restart llama-cpp after adding.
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

    modelsDir = mkOption {
      type = types.str;
      default = "/var/lib/llm-models";
      description = "Directory llama-server finds its GGUF models in; on the system drive, so a reinstall empties it.";
    };

    modelsOwner = mkOption {
      type = types.str;
      description = "User who owns modelsDir and copies models into it (llama-server only reads it).";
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
        models-dir = cfg.modelsDir;
        models-max = 1; # 8 GB GTX 1080: loading a model unloads the last one
        # Every model inherits these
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

    systemd.tmpfiles.rules = [ "d ${cfg.modelsDir} 0755 ${cfg.modelsOwner} users -" ];

    networking.firewall.interfaces.${cfg.interface}.allowedTCPPorts = [ cfg.port ];
  };
}
