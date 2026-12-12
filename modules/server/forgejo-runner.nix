{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  inherit (lib)
    concatMapStrings
    concatStringsSep
    escapeShellArg
    mapAttrs
    mapAttrsToList
    mkIf
    mkMerge
    mkOption
    optionalAttrs
    removePrefix
    stringToCharacters
    substring
    toHexString
    types
    ;
  cfg = config.server.forgejoRunners;
  # Only set on the host that runs Forgejo (forgejo.nix); a "run" instance on another host never reads it
  fj = config.server.forgejo or { };
  fjLocal = fj.enable or false;
  fjCfg = config.services.forgejo;
  host = config.networking.hostName;
  # Same pinned nixpkgs as Forgejo itself (see forgejo.nix), so server and runner move together
  pinned = inputs.nixpkgs-forgejo.legacyPackages.${pkgs.stdenv.hostPlatform.system};
  # Generated runner secrets, root-only. Not backed up: a lost secret only means a new registration.
  secretsDir = "/var/lib/forgejo-runner-secrets";

  # Offline registration (forgejo.org/docs/latest/admin/actions/registration/#offline-registration):
  # the secret is 40 hex characters, and Forgejo derives the runner's UUID from its first 16, ASCII-hex-
  # encoded. So the first 16 are the instance's fixed, non-secret id from Nix, and the last 24 are random
  # bytes generated once on the host. The UUID is then known at evaluation time, as the module wants it.
  # The ASCII codes of 0-9a-f are 0x30-0x39 and 0x61-0x66, so toHexString yields no letters to case.
  uuidOf =
    id:
    let
      hex = concatMapStrings (c: toHexString (lib.strings.charToInt c)) (stringToCharacters id);
    in
    concatStringsSep "-" [
      (substring 0 8 hex)
      (substring 8 4 hex)
      (substring 12 4 hex)
      (substring 16 4 hex)
      (substring 20 12 hex)
    ];

  forgejoCli = ''
    forgejo --work-path ${escapeShellArg fjCfg.stateDir} \
      --config ${escapeShellArg "${fjCfg.customDir}/conf/app.ini"}'';

  instanceModule =
    { name, config, ... }:
    {
      options = {
        mode = mkOption {
          type = types.enum [
            "local"
            "register"
            "run"
          ];
          default = "local";
          description = ''
            "local": Forgejo and the runner on this host; the secret is generated here.
            "register": this host runs Forgejo and only registers the runner, which runs on another host.
            "run": this host only runs the runner, which talks to Forgejo on another host (url).
            "register" and "run" share the secret (option secret), and the instance has the same name and id
            on both hosts.
          '';
        };
        secret = mkOption {
          type = types.nullOr types.str;
          default = null;
          example = lib.literalExpression "config.sops.secrets.forgejo_runner_nix.path";
          description = ''
            File with the runner secret, for "register" and "run": the id followed by 24 random hex characters
            (printf '%s%s' <id> "$(openssl rand -hex 12)"), on both hosts. "local" generates its own.
          '';
        };
        url = mkOption {
          type = types.str;
          default =
            if config.mode == "run" then
              "https://git.${inputs.nix-secrets.domain}/"
            else
              "http://${fj.listenAddress}:${toString fj.port}/";
          defaultText = ''"local": Forgejo directly; "run": through Traefik (https://git.<domain>/)'';
          description = "Where the runner reaches Forgejo.";
        };
        id = mkOption {
          type = types.strMatching "[0-9a-f]{16}";
          example = "26f7490333c4f02e";
          description = ''
            Fixed first half of the runner secret (od -An -tx1 -N8 /dev/urandom | tr -d ' \n'), not
            secret: it only determines the runner's UUID. Unique per instance. Changing it makes a new
            runner; delete the old one in the web UI.
          '';
        };
        scope = mkOption {
          type = types.str;
          default = "";
          example = "homelab";
          description = ''
            Who the runner takes jobs from: "" for every repo of the instance, "<owner>" for one user or
            organization, "<owner>/<repo>" for one repo. Until the owner exists, registration retries.
          '';
        };
        vm = mkOption {
          type = types.bool;
          default = false;
          description = ''
            Run the runner in its own microVM (forgejo-runner-vm.nix) instead of on the host. The VM is
            then the boundary: jobs run in it natively (`nix:host`) or on its own Docker daemon.
          '';
        };
        labels = mkOption {
          type = types.listOf types.str;
          # On the host each job runs in a throwaway container; in the VM natively too, with the host's store
          default =
            if config.vm then
              [
                "nix:host"
                "docker:docker://node:24-trixie"
              ]
            else
              [ "docker:docker://node:24-trixie" ];
          defaultText = ''[ "nix:host" "docker:docker://node:24-trixie" ] with vm, else the docker label only'';
        };
        capacity = mkOption {
          type = types.ints.positive;
          default = 1;
        };
        runnerName = mkOption {
          type = types.str;
          default = if config.mode == "local" then "${host}-${name}" else name;
          defaultText = ''"<host>-<name>" for "local", else "<name>"'';
          description = "The runner's name in Forgejo's web UI.";
        };

        # Computed, for this module and forgejo-runner-vm.nix
        secretFile = mkOption {
          internal = true;
          readOnly = true;
          type = types.str;
          # A VM runner's secret has a directory of its own: the VM gets exactly that directory as a share.
          # "register" and a "run" without VM read the shared secret where it is.
          default =
            if config.vm then
              "${secretsDir}/vm-${name}/secret"
            else if config.mode == "local" then
              "${secretsDir}/${name}"
            else
              config.secret;
        };
        runnerSettings = mkOption {
          internal = true;
          readOnly = true;
          type = types.attrs;
          default = {
            log.level = "info";
            runner = {
              inherit (config) capacity labels;
            };
            container = {
              # The runner uses the Docker socket to start job containers, but never mounts it
              # into them: a job must not control the daemon (on the host: the production stacks).
              docker_host = "-";
              privileged = false;
              # Jobs may not mount host paths
              valid_volumes = [ ];
            };
            server.connections.forgejo = {
              inherit (config) url;
              uuid = uuidOf config.id;
            };
          };
        };
      };
    };

  perInstance =
    name: inst:
    let
      unit = "forgejo-runner-${name}";
      inherit (inst) secretFile mode;
      # The UUID comes from the id (uuidOf), so a shared secret must start with this instance's id
      checkId = file: ''
        if [ "$(head -c 16 ${file})" != ${escapeShellArg inst.id} ]; then
          echo "runner ${name}: the secret does not start with the id ${inst.id}" >&2
          exit 1
        fi
      '';
      secretUnit = {
        description = "Forgejo runner ${name}: ${if mode == "local" then "generate" else "copy"} secret";
        restartTriggers = [ inst.id ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          StateDirectory = baseNameOf secretsDir;
          StateDirectoryMode = "0700";
          UMask = "0077";
        };
        script = ''
          f="$STATE_DIRECTORY"/${escapeShellArg (removePrefix "${secretsDir}/" secretFile)}
          mkdir -p "$(dirname "$f")"
        ''
        + (
          if mode == "local" then
            # Writes id + 24 random hex once, and again only if the id in Nix changed
            ''
              id=${escapeShellArg inst.id}
              if [ -s "$f" ] && [ "$(head -c 16 "$f")" = "$id" ]; then
                exit 0
              fi
              rand=$(od -An -tx1 -N12 /dev/urandom | tr -d ' \n')
              printf '%s%s' "$id" "$rand" > "$f.tmp"
              mv "$f.tmp" "$f"
              echo "secret for runner ${name}: generated"
            ''
          else
            # "run" with a VM: the shared secret alone goes into the directory the VM gets as a share
            ''
              src=${escapeShellArg inst.secret}
              ${checkId "\"$src\""}
              cp "$src" "$f.tmp"
              mv "$f.tmp" "$f"
              echo "secret for runner ${name}: copied for the VM"
            ''
        );
      };
    in
    {
      instance = {
        enable = true;
        settings = inst.runnerSettings;
        secrets.server.connections.forgejo.token_url = secretFile;
      };

      units =
        optionalAttrs (mode == "local" || (mode == "run" && inst.vm)) { "${unit}-secret" = secretUnit; }
        // optionalAttrs (mode != "run") {
          # Registers the runner (or updates its name and scope: idempotent) through the Forgejo CLI.
          # --keep-labels: the runner sets its labels itself (Declare, only when it starts); without it, every
          # rerun (any switch that changes this unit, e.g. a nixpkgs bump) sets them to [""] and no job matches.
          # Retries forever, e.g. until the org named in scope exists.
          "${unit}-register" = {
            description = "Forgejo runner ${name}: register with Forgejo";
            requires = lib.optional (mode == "local") "${unit}-secret.service";
            after = lib.optional (mode == "local") "${unit}-secret.service" ++ [ "forgejo.service" ];
            wants = [ "forgejo.service" ];
            # "local": pulled in by the runner (or its VM); "register" has no runner here
            wantedBy = lib.optional (mode == "register") "multi-user.target";
            restartTriggers = [
              inst.id
              inst.scope
              inst.runnerName
            ];
            path = [ fjCfg.package ];
            startLimitIntervalSec = 0;
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              User = fjCfg.user;
              Group = fjCfg.group;
              LoadCredential = "secret:${if mode == "local" then secretFile else inst.secret}";
              Restart = "on-failure";
              RestartSec = "30s";
            };
            script = ''
              ${checkId "\"$CREDENTIALS_DIRECTORY/secret\""}
              ${forgejoCli} \
                forgejo-cli actions register --name ${escapeShellArg inst.runnerName} \
                --scope ${escapeShellArg inst.scope} --secret-file "$CREDENTIALS_DIRECTORY/secret" \
                --keep-labels >/dev/null
              echo "runner ${inst.runnerName}: registered (scope: ${
                if inst.scope == "" then "instance" else inst.scope
              })"
            '';
          };
        }
        // optionalAttrs (!inst.vm && mode == "local") {
          # wants, not requires: if registration still fails, the runner starts anyway and keeps
          # restarting (upstream Restart=on-failure) until the register unit has succeeded.
          ${unit} = {
            wants = [ "${unit}-register.service" ];
            after = [ "${unit}-register.service" ];
            restartTriggers = [ inst.id ];
          };
        };
    };
in
{
  imports = [ ./forgejo-runner-vm.nix ];

  options.server.forgejoRunners = mkOption {
    type = types.attrsOf (types.submodule instanceModule);
    default = { };
    description = ''
      Forgejo Actions runners, one systemd unit set per instance (forgejo-runner-<name>{,-secret,-register}):
      on the host's Docker daemon, or with `vm` in a microVM (forgejo-runner-vm.nix).
      "local" (default) registers automatically, no sops secret; "register" and "run" split the runner
      across two hosts, with a shared secret (mode).
    '';
  };

  config = mkIf (cfg != { }) {
    assertions = [
      {
        assertion = lib.all (i: i.mode == "run" || fjLocal) (lib.attrValues cfg);
        message = "server.forgejoRunners: \"local\" and \"register\" need server.forgejo on this host.";
      }
      {
        assertion = lib.all (i: i.vm || i.mode == "register" || config.virtualisation.docker.enable) (
          lib.attrValues cfg
        );
        message = "server.forgejoRunners: a runner without vm needs Docker on this host.";
      }
      {
        assertion = lib.all (i: i.mode == "local" || i.secret != null) (lib.attrValues cfg);
        message = "server.forgejoRunners: \"register\" and \"run\" need the shared secret (option secret).";
      }
      {
        assertion = lib.all (i: i.mode != "register" || !i.vm) (lib.attrValues cfg);
        message = "server.forgejoRunners: vm belongs to the \"run\" side, not to \"register\".";
      }
      {
        assertion =
          let
            ids = mapAttrsToList (_: i: i.id) cfg;
          in
          lib.length ids == lib.length (lib.unique ids);
        message = "server.forgejoRunners: every instance needs its own id.";
      }
    ];
    services.forgejo-runner = {
      package = pinned.forgejo-runner;
      instances = mapAttrs (name: inst: (perInstance name inst).instance) (
        lib.filterAttrs (_: inst: !inst.vm && inst.mode != "register") cfg
      );
    };
    # The top-level keys must not depend on cfg (infinite recursion), hence one mkMerge per option
    systemd.services = mkMerge (mapAttrsToList (name: inst: (perInstance name inst).units) cfg);
  };
}
