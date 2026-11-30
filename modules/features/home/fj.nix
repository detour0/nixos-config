{
  pkgs,
  inputs,
  osConfig,
  ...
}:
let
  host = "git.${inputs.nix-secrets.domain}";
  token = osConfig.sops.secrets.FORGEJO_API_AGENT_TOKEN.path;
  # fj parses scp-style remotes without a user (forgejo:owner/repo) as URLs with the scheme forgejo: and
  # no host, so it finds no repo ("repo url cannot be a base"). The patch makes it fall back to scp style.
  fj = pkgs.forgejo-cli.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./fj-scp-remote.patch ];
  });
  # fj reads its token only from $XDG_DATA_HOME/forgejo-cli/keys.json. AI agents (AI_AGENT set) get a
  # throwaway one with their own token (Forgejo user claude); your own shells keep your own fj login.
  # The alias maps the ssh alias forgejo (remotes forgejo:owner/repo) to the instance; -H makes fj pick
  # the Forgejo remote when a repo has several (origin + github) and the branch has no upstream yet.
  wrapper = pkgs.writeShellApplication {
    name = "fj";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    text = ''
      [ -n "${"$"}{AI_AGENT-}" ] || exec ${fj}/bin/fj "$@"
      if [ ! -r ${token} ]; then
        echo "fj: agent token ${token} not readable (inside the Claude Code sandbox? run fj unsandboxed)" >&2
        exit 1
      fi
      d=$(mktemp -d)
      trap 'rm -rf "$d"' EXIT
      mkdir "$d/forgejo-cli"
      jq -n --rawfile t ${token} --arg h ${host} \
        '{hosts: {($h): {type: "Application", token: ($t | rtrimstr("\n"))}}, aliases: {forgejo: $h}, default_ssh: [$h]}' \
        >"$d/forgejo-cli/keys.json"
      XDG_DATA_HOME=$d ${fj}/bin/fj -H https://${host} "$@"
    '';
  };
in
{
  # The package itself (completions) with bin/fj swapped for the wrapper
  home.packages = [
    (pkgs.symlinkJoin {
      name = "fj";
      paths = [ fj ];
      postBuild = ''
        rm $out/bin/fj
        ln -s ${wrapper}/bin/fj $out/bin/fj
      '';
    })
  ];
}
