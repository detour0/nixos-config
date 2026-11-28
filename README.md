Very much a work in progress

DOC:

- SSH:
  - Admin clients:
    - Clients only
    - Main user has one key each for decrypting all sops files and server root deployment,
      github read/write, connecting to server-user account.
    - Host-ssh key is for sops decrypting only
  - Server:
    - No keys of its own; deploy-rs copies finished builds, so it never fetches nix-secrets.
    - Public admin keys are written in authorized key files for root and user.

- NetBird: setup keys aren't wired (`modules/features/netbird.nix`). Join each host once by hand:
  `netbird-wt0 up --setup-key ...`

- Stuff so obvious, nobody tells you:
  - Run 'nix-collect-garbage -d' as 'sudo', then rebuild the system to remove previous generations
    from the bootloader

TODO:

- Create central variables for [ theme desktop-environment ]
- Main output variable (kanshi) | show waybar, focus after wr switch
- configure rofi, integrate cliphist
  - exclude passwords from history

Issues:

Firefox:

- addon permissions need to be set manually
- ublock lists need to be set manually
- sync needs to be logged in manually
