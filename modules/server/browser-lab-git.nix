# Git config of the browser-lab VM (browser-lab-vm.nix), on its own so tests/browser-lab-vm.nix checks the same.
# Forgejo over HTTPS only: every ssh form of the forgejo alias (remotes forgejo@forgejo:owner/repo, flake inputs
# git+ssh://forgejo/...) is rewritten to url, and the token file answers git's credential requests.
{
  url, # e.g. "https://git.example.org/"
  tokenFile,
  user,
  email,
}:
{
  user = {
    name = user;
    inherit email;
  };
  url.${url}.insteadOf = [
    "ssh://forgejo/"
    "ssh://forgejo@forgejo/"
    "forgejo@forgejo:"
    "forgejo:"
  ];
  credential.${url}.helper =
    "!f() { test \"$1\" = get || exit 0; echo username=${user}; printf 'password=%s\\n' \"$(cat ${tokenFile})\"; }; f";
  init.defaultBranch = "main";
}
