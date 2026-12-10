# pi (coding agent) with the vision-language model on machoke (modules/server/llm.nix) as its only custom model.
# Only models.json is managed; pi writes auth.json, settings.json and its sessions next to it itself.
{
  pkgs,
  inputs,
  ...
}:
{
  # Starts pi without tools, AGENTS.md/CLAUDE.md files and skills, with only a short system prompt: the small model
  # took pi's coding-agent prompt as its job and kept saying it couldn't open files. Subcommands get no flags.
  home.packages = [
    (pkgs.writeShellScriptBin "pi" ''
      case "''${1-}" in
        auth | config | install | list | mcp | remove | uninstall | update) exec ${pkgs.pi-coding-agent}/bin/pi "$@" ;;
      esac
      exec ${pkgs.pi-coding-agent}/bin/pi --no-tools --no-context-files --no-skills \
        --system-prompt "You're a helpful and concise assistant." "$@"
    '')
  ];

  # Pasting an image (Ctrl+V) only puts its temp file's path into the prompt, and the small model garbles paths in
  # read tool calls. This extension attaches every image file a prompt names to the message itself and takes the
  # path out of the text.
  home.file.".pi/agent/extensions/attach-images.ts".source = ./pi-attach-images.ts;

  home.file.".pi/agent/models.json".text = builtins.toJSON {
    providers.machoke = {
      # llama-server over NetBird; port = server.llm.port on machoke
      baseUrl = "http://${inputs.nix-secrets.networking.machoke.netbirdIp}:8080/v1";
      api = "openai-completions";
      apiKey = "none"; # llama-server checks no key; pi lists only models with one
      models = [
        {
          id = "visionpsy2-850m"; # its subdirectory in server.llm.modelsDir
          input = [
            "text"
            "image"
          ];
          contextWindow = 32768; # = ctx-size, one slot
          maxTokens = 4096;
          # Larger images cost thousands of tokens and only slow the GTX 1080 down
          inputLimits.images.resize = {
            maxWidth = 2048;
            maxHeight = 2048;
          };
        }
      ];
    };
  };
}
