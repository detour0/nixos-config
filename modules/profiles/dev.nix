{
  inputs,
  config,
  lib,
  pkgs,
  pkgsUnstable,
  ...
}:

let
  inherit (lib)
    genAttrs
    head
    mkEnableOption
    mkIf
    mkMerge
    mkOption
    mkProfileHome
    mkProfileOptions
    optional
    optionals
    types
    ;
  cfg = config.profile.dev;
in
{
  imports = [
    ../features/container.nix
    ../features/vm.nix
    ../features/openbao-client.nix
  ];

  options.profile.dev = mkProfileOptions config "dev profile" {
    editor = mkOption {
      type = types.enum [ "nvim" ];
      default = "nvim";
    };
    vm.enable = mkEnableOption "virtualisation packges/service";
    deploy.enable = mkEnableOption "Deploy software locally/remotely";
    direnv.enable = mkOption {
      type = types.bool;
      default = true;
      description = "direnv + nix-direnv (repo dev shells); off on hosts that only pull and deploy";
    };
    ask.enable = mkEnableOption "ask CLI (research answers with sources, ~/workspace/ask)";
    fj.enable = mkEnableOption "fj (forgejo-cli); AI agents use it with their own Forgejo token";
    logcli.enable = mkEnableOption "logcli for the central logs on schiggi (Grafana token GRAFANA_AGENT_TOKEN)";
    grafanaMcp.enable = mkEnableOption "mcp-grafana for AI agents (Grafana token GRAFANA_AGENT_TOKEN)";
    openbao.enable = mkEnableOption "bao CLI for the OpenBao on mrmime (BAO_ADDR, BAO_CACERT)";
    containers = {
      enable = mkEnableOption "Install container runtime";
      runtime = mkOption {
        type = types.enum [
          "docker"
          "podman"
          "both"
        ];
        default = "docker";
        description = "Container runtime to enable";
      };
      dockerRootless = mkEnableOption "Rootful/Rootless Docker daemon";
    };
  };

  config = mkIf cfg.enable (mkMerge [
    {
      features.container = {
        inherit (cfg.containers) enable runtime;
        rootless = cfg.containers.dockerRootless;
      };
      features.vm.enable = cfg.vm.enable;
      features.openbaoClient.enable = cfg.openbao.enable;
      environment.variables.EDITOR = cfg.editor;
      # devenv's own builds and its Python versions (languages.python.version)
      machine.binaryCaches = lib.mkDefault [
        "devenv"
        "nixpkgs-python"
      ];

      users.users = genAttrs cfg.users (_: {
        extraGroups = optional cfg.vm.enable "kvm" ++ optional (!cfg.containers.dockerRootless) "docker";
      });
    }

    (mkIf cfg.ask.enable {
      # The ask CLI's token (= the server's ASK_API_TOKEN), read through server.token_file (features/home/ask.nix)
      sops.secrets.ASK_API_TOKEN = {
        sopsFile = "${inputs.nix-secrets}/admin.yaml";
        owner = head cfg.users;
      };
    })

    (mkIf cfg.fj.enable {
      # The agent's Forgejo API token (user claude), read by the fj wrapper (features/home/fj.nix)
      sops.secrets.FORGEJO_API_AGENT_TOKEN = {
        sopsFile = "${inputs.nix-secrets}/admin.yaml";
        owner = head cfg.users;
      };
    })

    (mkIf (cfg.logcli.enable || cfg.grafanaMcp.enable) {
      # The agents' Grafana service account token (Editor), read by the logcli and mcp-grafana wrappers
      # (features/home/logcli.nix, grafana-mcp.nix)
      sops.secrets.GRAFANA_AGENT_TOKEN = {
        sopsFile = "${inputs.nix-secrets}/admin.yaml";
        owner = head cfg.users;
      };
    })

    (mkProfileHome cfg {
      imports = [
        ../features/home/tmux.nix
      ]
      ++ optional cfg.direnv.enable ../features/home/direnv.nix
      ++ optional cfg.ask.enable ../features/home/ask.nix
      ++ optional cfg.fj.enable ../features/home/fj.nix
      ++ optional cfg.logcli.enable ../features/home/logcli.nix
      ++ optional cfg.grafanaMcp.enable ../features/home/grafana-mcp.nix
      ++ optional (cfg.editor == "nvim") ../features/home/nvim;

      home.packages = [
        pkgs.git-filter-repo
        pkgs.openssl
        pkgsUnstable.devenv
      ]
      ++ optionals cfg.deploy.enable [
        inputs.deploy-rs.packages.${pkgs.stdenv.hostPlatform.system}.default
        pkgs.just # justfile in nixos-config: `just d <hosts>|all`
        pkgs.sops
        pkgs.age
        # Claude Code sandbox (filesystem and network isolation for shell commands)
        pkgs.bubblewrap
        pkgs.socat
      ];
    })
  ]);
}
