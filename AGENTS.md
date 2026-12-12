# Working in this repo

Flake-based NixOS config with home-manager as a NixOS module (nixpkgs 26.11, plus an unstable input).

Before working here, read `GLOSSARY.md` (or `GLOSSARY-MAP.md`) if it exists.

| Host      | Role                                         | User   | Applied by               |
| --------- | -------------------------------------------- | ------ | ------------------------ |
| `shaundi` | sway desktop; the machine this repo lives on | dt     | local `nixos-rebuild`    |
| `schiggi` | headless server                              | dt     | deploy-rs (remote build) |
| `digda`   | headless edge VPS (BIOS/GRUB, disko)         | keeper | deploy-rs (local build)  |
| `mrmime`  | headless LAN box (UEFI, disko), OpenBao      | dt     | deploy-rs (local build)  |
| `machoke` | headless compute server (UEFI, disko), GPU   | dt     | deploy-rs (remote build) |

`installer` (`hosts/installer`) is no machine: the install ISO, minimal NixOS with sshd on and the dt and deploy
public keys for root, for nixos-anywhere. `nix build .#nixosConfigurations.installer.config.system.build.isoImage`.

## Rules

- **Never apply changes yourself.** No `nixos-rebuild switch|test|boot`, no `deploy`, no `sudo`. Build to
  verify, then tell the user what to run.
- Never change `system.stateVersion` (host file) or `stateVersionH` (home-manager's `home.stateVersion`, `flake.nix`); both are pinned per host.
- Never inline secrets, IPs or keys, and never print decrypted values. They come from
  `inputs.nix-secrets.<...>` (plain values) or sops (`config.sops.secrets.<name>.path`).
- `nix flake update [input]` only when asked.
- Commit and push verified steps on the task branch (home repo `AGENTS.md`, "Working across repos"). Style: `feat: …` / `fix: …`, lowercase, comma-separated summary.
- `git add` new files before building: a flake only sees git-tracked files, so an untracked file "does not exist".

## Layout

- `flake.nix`: inputs, one explicit `nixosConfigurations` entry per host, `deploy.nodes`.
- `hosts/<name>/default.nix`: imports and option values only. No logic here; put it in a profile or feature.
  Every host imports `modules/system`, `modules/profiles`, its sops role and its `users/*.nix`.
- `users/*.nix`: `myUsers.<name>` data. Importing the file is what creates the user. The schema and the
  system-user/home-manager wiring are in `lib/user-manager.nix` (`users.mutableUsers = false`, so users exist
  only through `myUsers`). Host files refer to a user as `inherit (config.myUsers) dt;` and list them per
  profile with `users = [ dt.name ];`.
- `lib/default.nix`: helpers merged into `lib`: `mkProfileOptions`, `mkProfileHome`.
- `modules/system/`: baseline for every host (`machine.type`, `machine.bootloader.*`, locale, nix
  settings, `gc.nix` with `machine.gc.*`: weekly `nh clean` that rewrites the boot entries after, weekly store optimise,
  `min-free`/`max-free`, sops-nix, the user manager) and the per-role sops modules. `bootstrap.nix` collects
  `bootstrap.steps.<name>` (user, `after`, `runtimeInputs`, `credentials`, script) from the modules into `/etc/bootstrap`,
  which the user runs by hand after a fresh install (`sudo /etc/bootstrap [step...]`, `--list`). Every step must be
  idempotent. Each step runs as a transient `systemd-run` service: no caller PATH (only coreutils and its
  `runtimeInputs`), no terminal, secrets via `credentials` (LoadCredential) rather than a secret owner.
- SSH client config (`modules/profiles/core.nix`, home-manager): one alias per host and key. A `Match exec
  "printenv AI_AGENT"` block comes first: in AI agent sessions ssh uses only the agent's key (`id_ed25519_claude`,
  pubkey in `nix-secrets.agents.claude`) and the separate user agent `ssh-agent-claude`, never the user's agent.
  `forgejo` is git over SSH to Forgejo on schiggi.
- `modules/profiles/`: `profile.<name>` bundles; `default.nix` imports them all and each does nothing until
  enabled. Each has `enable`, `users` (defaults to every user of the host), and its own options.
- `modules/features/*.nix`: system modules behind `features.<name>.enable`, imported by the profile that
  switches them on.
- `modules/features/home/`: plain home-manager modules, imported by profiles.
- `modules/server/`: server services behind `server.<name>.enable` (grafana, observability, alloy), switched on by
  `profile.monitor`. `observability/` (`server.observability.enable`) is the whole stack, on 127.0.0.1: Loki, the log
  gateway (`log-gateway.nix`, Alloy on 3101, the only way into Loki: its `loki.secretfilter`, rules `secretfilter.toml`,
  turns secrets into `<rule:sha1>`), Prometheus, and `proxy.nix` (nginx on `proxy.listenAddress`, the NetBird IP:3100,
  only if set): push with sops `loki_write_token` goes to the gateway, Loki/Prometheus read API with `loki_read_token`,
  the rest is 403. Clients of a remote stack: `server.alloy.gatewayUrl` and `server.grafana.observabilityUrl` (both
  the proxy URL; they take the matching token from sops). Logs: `alloy.nix` (collector: journal, journals of microVMs that share theirs (runner VM), Forgejo Actions logs, Docker via a read-only socket proxy
  with `server.alloy.docker`) pushes to the gateway.
  Metrics: `node-exporter.nix` (`server.nodeExporter`, imported by the host) listens on the NetBird IP,
  port open on the NetBird interface `nb-wt0` (a NetBird access policy limits who reaches it); Prometheus scrapes its own host's exporter and `server.observability.prometheus.nodeTargets` (job `node-machine-wide`).
  Container metrics: `cadvisor.nix` (`server.cadvisor`, imported by the host, schiggi) on the NetBird IP:9338, open only to
  `server.cadvisor.scrapers` (machoke) and localhost; machoke scrapes it through `server.observability.prometheus.cadvisorTargets`
  (job `cadvisor`). It runs as root (Docker's containerd image store needs containerd's socket, which no read-only proxy
  covers), so its unit is sandboxed. Test: `just test cadvisor`. Loki has the pattern ingester and volume queries on for
  Grafana's Logs Drilldown.
  Services on the NetBird IP bind it before it is up: `features.netbird` sets `net.ipv4.ip_nonlocal_bind = 1`.
  Agents query through Grafana with `logcli` (`profile.dev.logcli`) and `mcp-grafana` (`profile.dev.grafanaMcp`, started from the home repo's `.mcp.json`), both with the token `GRAFANA_AGENT_TOKEN`. Datasource uids are fixed: `loki`, `prometheus`. `postgres.nix` has no switch; the host imports it and sets `server.postgres.user` (the login user with CREATEDB),
  `databases` (each owned by a role of its name) and `clients` (CIDRs; one `host <db> <db> <client> scram-sha-256` line per pair). With
  `listenAddress` (machoke: NetBird IP, clients reach it as `pg.fflaig.internal`, a NetBird custom zone record) port 5432 opens on `nb-wt0` only.
  `passwords.<role>` (sops file) is set by the bootstrap step `postgres` (psql reads the file, the session logs no statements).
  New clusters use the builtin locale (`initdbArgs`). Test: `just test postgres`.
  `llm.nix` (`server.llm`, imported by machoke, which sets the NVIDIA driver `legacy_580` itself): llama.cpp's
  `llama-server` (upstream `services.llama-cpp`) on the GPU in router mode on `listenAddress` (NetBird IP):8080, the port
  open on `nb-wt0` only. Models aren't in Nix: GGUF files copied by hand into `modelsDir` (`/var/lib/llm-models`, owned by
  `modelsOwner`; a vision model in a subdirectory with its `mmproj-*.gguf`), then `systemctl restart llama-cpp`; one
  model on the GPU at a time (`models-max = 1`), named after its file or subdirectory. llama-cpp with CUDA 12 for sm_61
  comes from the `nixpkgs-llama` input, pinned to a fixed rev: no public cache has it, so each bump compiles it again (hours).
  Build it off the host (e.g. nixbuild.net) and `nix copy` it to machoke before deploying; machoke's own builds use
  `nix.settings.cores = 2`. Client: `profile.dev.pi` (`features/home/pi.nix`, shaundi) installs the pi coding agent with
  only `visionpsy2-850m` (the subdirectory of that name in `modelsDir`) in `~/.pi/agent/models.json` (provider
  `machoke`); pi writes the rest of that directory itself.
  Rootful Docker with resolved (`features/container.nix`): containers use the host's resolved through a stub listener on docker0
  (Docker's default 172.17.0.1, `bip` pinned), so they resolve NetBird names too.
  `jellyfin.nix` (`server.jellyfin`) is imported by schiggi directly: `pkgsUnstable.jellyfin`, unpinned on purpose, so back up
  `/var/lib/jellyfin` before updating nixpkgs-unstable (12.x updates can migrate the database). Port 8096 is open on `wt0` only;
  media lives in `/srv/media` (owned by dt), libraries and users are set up in the web UI.
  `openbao.nix` (`server.openbao`, mrmime): OpenBao, single node, raft in `/var/lib/openbao`. Static seal key and TLS key
  from sops (`mrmime.yaml`: `openbao_seal_key`, 64 hex characters without a trailing newline or OpenBao refuses to
  start; `bao_tls_key`) through `LoadCredential`. TLS on the NetBird IP:8200 (open on wt0 only) and 127.0.0.1:8200,
  self-signed cert from nix-secrets `openbao.tlsCert`. The nixpkgs unit doesn't restart on switch (a restart would
  seal it); restart it by hand after a config change. `features/openbao-client.nix` (`features.openbaoClient`): the bao CLI
  with `BAO_ADDR`/`BAO_CACERT`, on mrmime through the server, on shaundi through `profile.dev.openbao`.
  `forgejo.nix` is imported by schiggi directly. Its package comes from the `nixpkgs-forgejo` input, pinned to a fixed
  rev in `flake.nix` so `nix flake update` never moves it. Upgrading is manual and only when asked: dump first
  (`sudo -u forgejo forgejo dump`), then bump that rev and run `nix flake lock`.
  Its bootstrap step `forgejo` creates
  `forgeadmin` (site admin) and `dt` (with dt's SSH key) unless they exist. It never syncs users; the database is the truth. A changed key in nix-secrets replaces the
  key the step added before (titled with the user's name); keys added by hand stay. Test: `just test`.
  `forgejo-runner.nix` (`server.forgejoRunners.<name>`): Actions runners on the host's Docker daemon, wrapping the
  upstream `services.forgejo-runner` module. Offline registration without
  sops: the secret is the instance's fixed `id` (16 hex, sets the UUID) plus 24 random hex that the unit
  `forgejo-runner-<name>-secret` writes once to `/var/lib/forgejo-runner-secrets/<name>`; `forgejo-runner-<name>-register`
  registers it under `scope` and retries until the owner (schiggi: org `homelab`) exists. Job containers never get
  the Docker socket (`docker_host = "-"`). That is `mode = "local"`; a runner on another host than Forgejo is split:
  `mode = "register"` on Forgejo's host (register unit only, at boot) and `mode = "run"` on the runner's host (no Forgejo
  there; reaches it at `url`, by default `https://git.<domain>/`, Traefik), same instance name and `id` on both, and
  the shared secret from sops (`secret`, value: the id plus `openssl rand -hex 12`). Instance `nix`: registered on schiggi,
  runs on machoke (sops `forgejo_runner_nix` in `server.yaml` and `machoke.yaml`).
  With `vm = true` an instance runs in a microVM instead (`forgejo-runner-vm.nix`, `microvm` input, cloud-hypervisor;
  machoke: instance `nix`, VM `runner-nix`, units `microvm@runner-nix`): labels `nix:host` and `docker:…`, the host's
  `/nix/store` read-only over virtiofs plus a writable overlay on a volume. Sizes: `server.forgejoRunnerVm.{vcpu,memory,storeSize,varSize}`.
  Its network (tap `vm-<name>`, NAT out of `server.forgejoRunnerVm.uplink`) is filtered in the raw table:
  `forgejoAddress` (Forgejo's host's NetBird IP) on 443 only (plus Forgejo's own port when Forgejo runs on the same host),
  the internet, nothing else (no host, LAN, NetBird or IPv6). Forgejo on another host: the VM's traffic to it is
  NATed out of `forgejoInterface` (NetBird), so the NetBird policy machoke → schiggi TCP 443 covers it. The overlay and Nix database start fresh when the VM's system changes;
  `sudo forgejo-runner-vm-wipe` wipes every volume, `/var` (Docker, runner state) included. The runner's cache proxy
  listens on fixed port 42000, open in the guest firewall on the job bridges (`br-+`) so `docker` jobs reach it. Cleanup in the
  guest: weekly `docker system prune --all`, Nix GC through `min-free`/`max-free`. Any branch's workflow can
  run code as root in the VM: put nothing in it beyond the runner's own token. Tests of the network filter: `just test forgejo-runner-vm`
  (Forgejo on the same host), `just test forgejo-runner-remote` (split across two hosts).
  `gateway.nix` (`server.gateway.listeners.<name>`): nginx `stream` as the door for non-internet services, each listener
  (address + interface, port opened there only) its own allowlist: `tls.routes` (SNI name -> upstream, TLS passthrough,
  unknown names refused), `tcp`/`udp` (port -> upstream). One journal line per connection (tag `nginx_gateway`). SNI is
  not the Host header: an upstream behind it must serve only those names itself (schiggi: Traefik entrypoint
  `frontend-gateway`, 8444). Test: `just test gateway`.
  `browser-lab-vm.nix` (`server.browserLabVm`, machoke): microVM `browser-lab` (tap `vm-browser-lab`, 10.250.0.4/30, vsock
  CID 4) where an agent session lives: user `agent` (uid 2000, sudo, Docker), Claude Code installed by `agent-init` on
  first boot (native installer, `programs.nix-ld`), home repo cloned; `agent-start` pulls it on every start and opens the
  tmux session `agent`. Out: the internet, plus crw and Forgejo only through the gateway (listener `browser-lab` on
  10.250.0.5:443, routes set by the host). In: gateway listener `browser-lab-in` on the NetBird IP (2222 -> 22). Its chain
  is in mangle PREROUTING (after conntrack, so replies to inbound connections pass), not raw like the runner's; new
  outgoing connections are logged (`browser-lab-vm new:`). Secrets (crw key, Forgejo token, from sops via
  `crwKeyFile`/`forgejoTokenFile`) are copied by `browser-lab-secrets` into `/run/browser-lab-secrets`, the VM's only
  secret share. Git: `browser-lab-git.nix` rewrites every ssh form of the `forgejo` alias to HTTPS with the token, so
  flake inputs `git+ssh://forgejo/...` work too. Volumes: `/home` kept, `/var` and the store overlay wiped by
  `sudo browser-lab-wipe`. `restartIfChanged = false`: a deploy keeps the agent's sessions; restart
  `microvm@browser-lab` by hand. Test: `just test browser-lab-vm`.
- `modules/features/home/voxtype.nix` (`profile.desktop.dictation`): voxtype dictation from the `voxtype` flake input
  (pinned to a release tag, bumped by hand) with its home-manager module and user service; the Parakeet model is
  fetched into the store. The hold-to-talk `bindsym` pair is in `dotfiles/sway/config`.
- `pkgs/<name>/package.nix`: own package recipes, used through `pkgs.callPackage` where needed. Today `tauon` 15.0.0
  (nixpkgs master's recipe bumped; used in `modules/profiles/media.nix`), to drop once nixpkgs ships it.
- `dotfiles/`, `assets/`: raw config files and wallpapers.

## Adding things

- Package or program for a user: the fitting profile's `mkProfileHome cfg { ... }` block (see
  `modules/profiles/core.nix`).
- New home-manager module: a file in `modules/features/home/`, imported from a profile's `mkProfileHome`.
- New system feature: `modules/features/x.nix` with `options.features.x.enable` and `mkIf`, imported and
  switched on by a profile (see `modules/features/sway.nix`).
- New knob: extend the profile's `mkProfileOptions`, set the value in the host file.
- Package from unstable: the `pkgsUnstable` module argument, available in both NixOS and home-manager modules.
- No `with lib;`: name what a file uses from `lib` in an `inherit (lib) …;` at the top of its `let`, or write `lib.x`.

## Dotfiles

sway, waybar, kanshi and wezterm use `config.lib.dotfiles.source "<path>"` (in `lib/user-manager.nix`). Its
`live` flag switches all of them in one place: `false` (the default) copies them into the store, so edits need a
rebuild and the repo can live anywhere; `true` symlinks them into `dir` (`~/workspace/nixos-config/dotfiles`),
so edits apply without a rebuild but the repo must stay there and `nixos-rebuild build-vm` cannot follow them.
swaylock, yazi flavors, rofi and the Neovim Lua config are always store copies.

## Sway

Four layers. Pick the right one before editing.

| Layer            | Where                                                                           | Takes effect |
| ---------------- | ------------------------------------------------------------------------------- | ------------ |
| System           | `modules/features/sway.nix`                                                     | rebuild      |
| Home-manager     | `modules/features/home/sway/*.nix`, plus `../wallpapers.nix`, `nemo.nix`, `gtkTheme.nix` | rebuild      |
| Dotfiles         | `dotfiles/sway/config`, `dotfiles/waybar/*`, `dotfiles/kanshi/config`           | rebuild, or sway reload when `live` |
| Workrooms binary | GitHub `detour0/sway-workrooms`, pinned in `modules/features/home/sway/default.nix` | rebuild      |

**System layer.** Enabled by `profile.desktop.environment = "sway"`. Sets up `programs.sway` (with `swayidle`
as the only extra package, which keeps the defaults like foot out), gnome-keyring, and a tty1 autologin that
starts sway from `loginShellInit`. On the charger logind ignores the lid (opening it briefly drops the external monitors, which made it suspend). The autologin user `dt` is hardcoded. It attaches the home-manager side with
`home-manager.sharedModules = [ ./home/sway ]`, so that side applies to every
home-manager user on the host, not only the profile's `users`.

**Home-manager layer.** Owns packages (grim, slurp, dunst, autotiling, cliphist, zathura and so on), mime
defaults, GTK and cursor theme. It enables `wayland.windowManager.sway` only for the wrapper; the config it
would generate is replaced with `mkForce` by the dotfile. So keybindings, window rules and autostart go
in `dotfiles/sway/config`, never in home-manager sway options.

**Passing store paths into the dotfile.** Home-manager writes `~/.config/sway/script-vars.conf`, which sets
`$workrooms_bin`, `$wallpaper` and `$urgent_focus_bin`, and the dotfile's first line includes it. Anything else the sway config
needs from the Nix store goes through that file. The wallpaper is the custom home-manager option
`config.wallpaper`, defined in `wallpapers.nix`.

**What starts what.** Sway `exec`s waybar, swayidle, autotiling and the urgent-focus script. Waybar's systemd
unit is off on purpose, since having both loads it twice. dunst (D-Bus activated), cliphist and kanshi are
systemd user services from home-manager, so they get no `exec`; the sway config only restarts kanshi with
`exec_always`. `kanshi-profile <name>` appends the current output layout to `dotfiles/kanshi/config` under `dir`
(rebuild afterwards unless `live`). All
lock-screen styling lives in the store-copied `dotfiles/swaylock/everforest.conf`; swayidle and wlogout call
plain `swaylock` without colour flags. Colours used from Nix (dunst, wlogout) come from
`modules/features/home/sway/everforest.nix`.

**Workrooms.** A workroom is a set of workspaces, one per output. The workspace number is
`workroom * 10 + output position`, counting outputs left to right from 1, so workroom 2 is workspaces 21, 22, 23.

- `$mod+z/x/c/v/b` switch to workroom 1 to 5. `$mod+n` and `$mod+m` are global workspaces outside the scheme.
- `$mod+1..9` go to `$$workroom<N>`. The double `$` defers expansion, so the `set $$workroom N` in each switch
  binding retargets the number keys.
- Subcommands: `setup`, `switch`, `move_container`, `move_workspace`, `swap`. Errors go to `/tmp/workroom.log`.
- The build fetches the GitHub source at the pinned `rev`; there is no copy of the tool in this repo. A change
  to it needs a push to the upstream repo, then a new `rev` and `hash` (set `lib.fakeHash`, build, copy the
  reported hash). Say this to the user.

**Checking.** `sway --validate -c ~/.config/sway/config` is safe to run. `swaymsg reload` and
`pkill -SIGUSR2 waybar` act on the user's running session, so ask first.

## Neovim

`modules/features/home/nvim/`, pulled in by `profile.dev.editor = "nvim"`. Written for Neovim 0.12.

- Nix installs everything; lazy.nvim only loads. The real init is `initLua` in `default.nix`: it puts lazy.nvim
  on the runtimepath from the Nix pack, points `dev.path` at that pack and switches off installing, updating and
  change detection. The pack is deliberately not on Neovim's packpath, so a plugin without a spec does not exist.
- `config/lua` is copied to `~/.config/nvim/lua` from the store. Lua edits need a rebuild, and new Lua files
  need `git add`.
- **Adding a plugin takes two edits.**
  1. `pkgs.vimPlugins.<attr>` in `plugins`. Use `pkgsUnstable.vimPlugins` only when stable is too old.
  2. A spec in `config/lua/plugins/<name>.lua` with `dev = true`. The spec name must be the plugin's directory
     name in the pack, which often differs from the Nix attribute: `blink-cmp` is `"blink.cmp"`,
     `conform-nvim` is `"conform.nvim"`, `diffview-nvim` is `"diffview.nvim"`.

  A missing or misnamed plugin fails silently. No `build =` steps, no Mason, nothing that downloads at runtime.
- **Everything is lazy by default** (`defaults.lazy = true`). A spec loads on its `event`, `cmd`, `keys` or
  `ft`, when something `require()`s it, or with `lazy = false`. Libraries that only get required or named in
  `dependencies` are listed once in `plugins/libs.lua`.
- **Adding a language takes up to four edits**: the binary in `extraPackages`; the server name in the `servers`
  list in `plugins/lsp.lua`; the formatter in `plugins/conform.lua`; the linter in `plugins/lint.lua`. LSP setup
  uses `vim.lsp.config` and `vim.lsp.enable` (nvim-lspconfig only supplies the server definitions), and
  buffer keymaps are set in an `LspAttach` autocmd, not through `on_attach`.
- **Treesitter.** Parsers and queries for every language come from `nvim-treesitter.withAllGrammars`, merged into
  one pack directory that `initLua` adds to the runtimepath. Highlighting is Neovim's own, started per buffer by
  the `FileType` autocmd in `plugins/treesitter.lua`. The nvim-treesitter plugin is the rewrite (`main`): there
  is no `nvim-treesitter.configs`, no `ensure_installed`, and textobject keymaps are defined by hand in that file.
- Layout: `config/lua/config/{opts,keys,autocmds}.lua` for core settings (leader is space), one file per
  plugin or topic under `config/lua/plugins/`. Completion is blink.cmp (snippets through `vim.snippet`), the
  picker (including `vim.ui.select`), start screen, notifications and indent guides are snacks.nvim, the theme
  is everforest.
- Lua style: tabs, `local v = vim`, stylua formatting, a `desc` on every keymap (which-key shows it).
- A successful build does not put anything live. Do not report a keymap or plugin as tested until the user
  has switched and tried it.

## Verifying

None of these need root.

- `just test`: VM tests in `tests/` (`legacyPackages.<system>.tests`), minutes each and not part of `nix flake check`.
- `nix flake check --no-build`: evaluates every host. Needs SSH access to the private `nix-secrets` repo.
- `nixos-rebuild build --flake .#shaundi`: full build, writes the gitignored `./result`.
- `nix build .#nixosConfigurations.<host>.config.system.build.toplevel --dry-run`: for the servers.
- Add `--show-trace` on evaluation errors.
- Nix files are formatted with `nixfmt` and linted with `statix`, both in the dev shell (`nix develop`, or direnv).
  The pre-commit hook checks the staged `.nix` files with them.

## Applying (user only)

- `just d all` or `just d shaundi schiggi` (`justfile`): servers through deploy-rs, then shaundi through
  `sudo nixos-rebuild switch`. `just b <hosts>|all` builds without applying. `just gh-push` (user only, agents never
  run it) pulls main from Forgejo and pushes it for this repo, nix-secrets and sway-workrooms to their GitHub fallback.
- Single hosts by hand: `sudo nixos-rebuild switch --flake .#shaundi`, `deploy .#schiggi`, `deploy .#digda`
- `nix flake update nix-secrets` after a change in the secrets repo