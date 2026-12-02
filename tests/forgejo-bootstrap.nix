# VM test of the bootstrap step forgejo (modules/server/forgejo.nix): two runs with the same keys
# change nothing, a third run with new keys replaces them. Not in `checks`, so `nix flake check` stays
# fast. Run: `just test`. Fake nix-secrets; ./keys holds throwaway public test keys (root.pub: root's key, owned by dt).
{ inputs, pkgs }:
let
  inherit (pkgs) lib;
  pub = f: lib.trim (builtins.readFile f);
  secrets = dtKey: claudeKey: {
    domain = "example.test";
    users.dt = {
      name = "dt";
      email.private = "dt@example.test";
      sshPub = pub dtKey;
    };
    agents.claude = {
      name = "claude";
      sshPub = pub claudeKey;
    };
    # root's key, owned by dt; the same in both runs
    server.rootForgejoPub = pub ./keys/root.pub;
  };
  modules = [
    ../modules/system/bootstrap.nix
    ../modules/server/forgejo.nix
    {
      server.forgejo = {
        enable = true;
        sshDomain = "localhost";
      };
    }
  ];
  # The same step, built with the second pair of keys
  newKeysBootstrap =
    (inputs.nixpkgs.lib.nixosSystem {
      modules = modules ++ [ { nixpkgs.hostPlatform = pkgs.stdenv.hostPlatform.system; } ];
      specialArgs.inputs = inputs // {
        nix-secrets = secrets ./keys/dt2.pub ./keys/claude2.pub;
      };
    }).config.environment.etc.bootstrap.source;
  body = f: builtins.elemAt (lib.splitString " " (pub f)) 1;
in
pkgs.testers.runNixOSTest {
  name = "forgejo-bootstrap";
  node.specialArgs.inputs = inputs // {
    nix-secrets = secrets ./keys/dt.pub ./keys/claude.pub;
  };
  nodes.machine = {
    imports = modules;
    environment.etc.bootstrap-newkeys.source = newKeysBootstrap;
    virtualisation.memorySize = 2048;
  };
  testScript =
    { nodes, ... }:
    ''
      machine.wait_for_unit("forgejo.service")
      machine.wait_until_succeeds("curl -fsS http://127.0.0.1:3001/api/healthz")

      def sql(q):
          return machine.succeed(f"runuser -u forgejo -- psql -XqtA -d forgejo <<'EOF'\n{q}\nEOF").strip()

      def keys():
          return sql('SELECT string_agg(u.lower_name || \' \' || k.content, \'|\' ORDER BY k.id) '
                     'FROM public_key k JOIN "user" u ON u.id = k.owner_id')

      def has_key(user, body):
          return sql(f"SELECT count(*) FROM public_key k JOIN \"user\" u ON u.id = k.owner_id "
                     f"WHERE u.lower_name = '{user}' AND strpos(k.content, '{body}') > 0") == "1"

      def check(key_count):
          assert sql('SELECT string_agg(lower_name, \',\' ORDER BY lower_name) FROM "user"') == "claude,dt,forgeadmin"
          assert sql("SELECT count(*) FROM public_key") == str(key_count)
          assert sql("SELECT count(*) FROM access_token WHERE name = 'nix-bootstrap'") == "0"
          assert sql("SELECT must_change_password FROM \"user\" WHERE lower_name = 'forgeadmin'") == "t"

      out = machine.succeed("/etc/bootstrap forgejo")
      assert "WARNING" not in out, out
      check(3)
      assert has_key("dt", "${body ./keys/dt.pub}")
      assert has_key("dt", "${body ./keys/root.pub}")
      assert has_key("claude", "${body ./keys/claude.pub}")
      first = keys()

      # Second run, same keys: everything exists, the keys are unchanged
      out = machine.succeed("/etc/bootstrap forgejo")
      assert out.count("exists, skipped") == 6, out
      check(3)
      assert keys() == first, f"keys changed:\n{first}\n{keys()}"

      # A key added by hand (other title) must survive the replacement. The API rejects users who
      # must change their password, so lift forgeadmin's flag around it.
      fj = ("runuser -u forgejo -- ${nodes.machine.services.forgejo.package}/bin/forgejo "
            "--work-path /var/lib/forgejo --config /var/lib/forgejo/custom/conf/app.ini ")
      machine.succeed(fj + "admin user must-change-password --unset forgeadmin")
      machine.succeed(fj + "admin user generate-access-token --username forgeadmin "
                      "--token-name test --scopes write:admin --raw > /root/token")
      machine.succeed("""curl -fsS -X POST -H "Authorization: token $(cat /root/token)" \
        -H 'Content-Type: application/json' -d '{"title": "laptop", "key": "${pub ./keys/hand.pub}"}' \
        http://127.0.0.1:3001/api/v1/admin/users/dt/keys""")
      sql("DELETE FROM access_token WHERE name = 'test'")
      machine.succeed(fj + "admin user must-change-password forgeadmin")
      hand = "${body ./keys/hand.pub}"

      # Third run, new keys: each replaces the key the step added before
      out = machine.succeed("/etc/bootstrap-newkeys forgejo")
      assert "WARNING" not in out, out
      assert out.count("old key") == 2 and out.count(": added") == 2, out
      check(4)
      assert has_key("dt", "${body ./keys/dt2.pub}")
      assert has_key("claude", "${body ./keys/claude2.pub}")
      assert not has_key("dt", "${body ./keys/dt.pub}")
      assert not has_key("claude", "${body ./keys/claude.pub}")
      assert has_key("dt", hand)
      assert has_key("dt", "${body ./keys/root.pub}")
    '';
}
