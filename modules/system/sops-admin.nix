{ inputs, ... }:
let
  user = "dt";
  inherit (inputs.nix-secrets.networking) schiggi mrmime machoke;
  key = name: {
    path = "/home/${user}/.ssh/id_ed25519_${name}";
    mode = "0600";
    owner = user;
  };
in
{
  sops = {
    defaultSopsFile = "${inputs.nix-secrets}/secrets/admin.yaml";

    secrets = {
      dt_password.neededForUsers = true;
      nb_admin_setup_key = { };
      ssh_github = key "github";
      ssh_deploy = key "deploy";
      ssh_dt = key "dt";
      # The AI agent's own key (Forgejo user claude); see the agent block in profiles/core.nix
      ssh_claude = key "claude";
      # root's Forgejo key (read + write): sudo nixos-rebuild evaluates as root and fetches from Forgejo
      # (ask.nix, flake inputs).
      ssh_root_forgejo = {
        path = "/root/.ssh/id_ed25519_forgejo";
        mode = "0600";
      };
    };
  };

  # Only root and only the forgejo alias; your own ~/.ssh/config keeps its forgejo block.
  programs.ssh = {
    extraConfig = ''
      Match originalhost forgejo localuser root
        HostName ${schiggi.netbirdIp}
        User forgejo
        IdentityFile /root/.ssh/id_ed25519_forgejo
        IdentitiesOnly yes
    '';
    # Forgejo shares schiggi's sshd: pinned so root never stops at an unknown host key.
    knownHosts.schiggi = {
      hostNames = [
        "schiggi"
        "schiggi.dt"
        schiggi.netbirdIp
      ];
      publicKey = schiggi.hostKeyPub;
    };
    # Made before the install (its sops age key), so known from the start: no first-connect prompt
    knownHosts.mrmime = {
      hostNames = [
        "mrmime"
        "mrmime.dt"
        mrmime.netbirdIp
      ];
      publicKey = mrmime.hostKeyPub;
    };
    knownHosts.machoke = {
      hostNames = [
        "machoke"
        "machoke.dt"
        machoke.netbirdIp
      ];
      publicKey = machoke.hostKeyPub;
    };
  };

  systemd.tmpfiles.rules = [
    "d /home/${user}/.ssh 0700 ${user} users - -"
    "d /root/.ssh 0700 root root - -"
  ];
}
