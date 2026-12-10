# Apply or build hosts. `just d all`, `just d shaundi schiggi`, `just b all`.
# shaundi is applied locally with nixos-rebuild; the servers go through deploy-rs (`deploy.nodes` in flake.nix).
# SSH keys have passphrases: `just d` connects to each server once, one at a time, before deploy-rs starts, so the
# passphrase prompt shows up there and ssh-agent caches the key. deploy-rs itself runs without any ssh prompt
# (deploy.sshOpts in flake.nix). A new server's host key is pinned in shaundi's config: switch shaundi first.

self := "shaundi"
servers := "schiggi digda mrmime machoke"

# List recipes
default:
    @just --list

# Deploy hosts (names or `all`): servers via deploy-rs first, then shaundi via nixos-rebuild
d +hosts:
    #!/usr/bin/env bash
    set -euo pipefail
    hosts="{{hosts}}"
    [ "$hosts" = all ] && hosts="{{self}} {{servers}}"
    targets=() apply_self=0
    for h in $hosts; do
      case " {{servers}} " in *" $h "*) targets+=(".#$h"); continue ;; esac
      if [ "$h" = "{{self}}" ]; then apply_self=1
      else echo "unknown host: $h (known: {{self}} {{servers}}, or all)" >&2; exit 1; fi
    done
    if [ $apply_self = 1 ]; then
      # ask for the sudo password now, not after the server deploys, and keep it cached until the end
      sudo -v
      while sleep 60; do sudo -n -v || exit; done &
      trap 'kill $! 2>/dev/null' EXIT
    fi
    if [ ${#targets[@]} -gt 0 ]; then
      for t in "${targets[@]}"; do
        h=${t#.#}
        ssh -o StrictHostKeyChecking=yes -o ConnectTimeout=10 "$h" true || {
          echo "cannot log in to $h. Host key not pinned yet (new server)? Run \`just d {{self}}\` first." >&2; exit 1; }
      done
      deploy --skip-checks --targets "${targets[@]}"
    fi
    if [ $apply_self = 1 ]; then sudo nixos-rebuild switch --flake .#{{self}}; fi

# Build hosts (names or `all`) without applying; needs no root
b +hosts:
    #!/usr/bin/env bash
    set -euo pipefail
    hosts="{{hosts}}"
    [ "$hosts" = all ] && hosts="{{self}} {{servers}}"
    attrs=()
    for h in $hosts; do
      case " {{self}} {{servers}} " in *" $h "*) ;; *) echo "unknown host: $h (known: {{self}} {{servers}}, or all)" >&2; exit 1 ;; esac
      attrs+=(".#nixosConfigurations.$h.config.system.build.toplevel")
    done
    nix build --no-link "${attrs[@]}"

# Run the slow VM tests (tests/), one per argument or all; `nix flake check` skips them
test +names="forgejo-bootstrap forgejo-runner-vm forgejo-runner-remote cadvisor postgres gateway browser-lab-vm":
    for t in {{names}}; do nix build --no-link -L ".#tests.$t" || exit 1; done

# For you only: agents are kept out by a Claude Code deny rule, not here (`! just gh-push` in a Claude session
# sets AI_AGENT too). Pulls main from Forgejo first (fast-forward only) and pushes Forgejo's main, so GitHub always
# gets the newest version, never unpushed local commits. A repo whose main can't fast-forward (diverged, or
# uncommitted changes in the way) fails and isn't pushed. Never forces, so a rewritten history is rejected.
# Pull main from Forgejo, push it + tags of nixos-config, nix-secrets, sway-workrooms to GitHub (fallback copy)
gh-push:
    #!/usr/bin/env bash
    set -uo pipefail
    # without AI_AGENT, ssh uses your keys instead of the agent block (modules/profiles/core.nix)
    git() { env -u AI_AGENT git "$@"; }
    failed=()
    for r in nixos-config nix-secrets sway-workrooms; do
      d=~/workspace/$r
      echo "== $r"
      git -C "$d" fetch -q --tags origin && git -C "$d" fetch -q github || { failed+=("$r"); continue; }
      if [ "$(git -C "$d" symbolic-ref -q --short HEAD)" = main ]; then
        git -C "$d" merge -q --ff-only origin/main
      else
        git -C "$d" fetch -q origin main:main
      fi || { echo "   could not fast-forward local main to Forgejo's (diverged or dirty checkout), not pushed" >&2; failed+=("$r"); continue; }
      ahead=$(git -C "$d" rev-list --count origin/main..main)
      [ "$ahead" = 0 ] || echo "   note: local main has $ahead commit(s) not on Forgejo, not pushed"
      git -C "$d" log --oneline github/main..origin/main | sed 's/^/   /'
      # --no-verify: the repos' pre-push hooks only allow Forgejo, and this is the one sanctioned exception
      git -C "$d" push --no-verify --follow-tags github origin/main:refs/heads/main || failed+=("$r")
    done
    [ ${#failed[@]} -eq 0 ] || { echo "failed: ${failed[*]}" >&2; exit 1; }
