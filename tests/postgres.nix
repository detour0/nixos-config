# VM test of modules/server/postgres.nix as on machoke: Postgres on a non-local address (NetBird IP), the client host
# (schiggi) logs in by name with a password. Not in `checks`, so `nix flake check` stays fast. Run: `just test postgres`.
#   server:   listens on its address with ip_nonlocal_bind, builtin locale; the bootstrap step sets passwords
#             (twice), and no password reaches the server log even with every statement logged.
#   client:   each role reaches its own database only, with the right password only.
#   outsider: refused.
{ pkgs }:
let
  inherit (pkgs) lib;
  # Throwaway, only for this test
  password = builtins.substring 0 24 (builtins.hashString "sha256" "postgres-test");
  psql = lib.getExe' pkgs.postgresql_17 "psql";
in
pkgs.testers.runNixOSTest {
  name = "postgres";
  nodes = {
    server =
      { nodes, ... }:
      {
        imports = [
          ../modules/system/bootstrap.nix
          ../modules/server/postgres.nix
        ];
        # Stand-in for lib/user-manager.nix
        options.myUsers = lib.mkOption { type = lib.types.attrsOf lib.types.anything; };
        config = {
          myUsers.alice = { };
          users.users.alice.isNormalUser = true;
          server.postgres = {
            user = "alice";
            databases = [
              "forgejo"
              "n8n"
            ];
            listenAddress = nodes.server.networking.primaryIPAddress;
            clients = [ "${nodes.client.networking.primaryIPAddress}/32" ];
            interface = "eth1"; # stands in for nb-wt0
            passwords.forgejo = "/etc/pg-forgejo-password";
          };
          environment.etc.pg-forgejo-password.text = password;
          # The bootstrap step must keep its password out of the log even so
          services.postgresql.settings.log_statement = "all";
          boot.kernel.sysctl."net.ipv4.ip_nonlocal_bind" = 1;
        };
      };

    client =
      { nodes, ... }:
      {
        networking.hosts.${nodes.server.networking.primaryIPAddress} = [ "pg.example.internal" ];
      };

    outsider =
      { nodes, ... }:
      {
        networking.hosts.${nodes.server.networking.primaryIPAddress} = [ "pg.example.internal" ];
      };
  };
  testScript = ''
    start_all()
    server.wait_for_unit("postgresql-setup.service")

    def sql(q):
        return server.succeed(f"runuser -u postgres -- ${psql} -XqtA <<'EOF'\n{q}\nEOF").strip()

    def login(node, user, db, pw="${password}"):
        return f"PGPASSWORD='{pw}' PGCONNECT_TIMEOUT=5 ${psql} -XqtA -h pg.example.internal -U {user} -d {db} -c 'SELECT 1'"

    with subtest("new cluster: builtin locale"):
        loc = sql("SELECT concat_ws(' ', datlocprovider, datlocale, datcollate) FROM pg_database WHERE datname = 'forgejo'")
        assert loc == "b C.UTF-8 C.UTF-8", loc
        owner = sql("SELECT pg_get_userbyid(datdba) FROM pg_database WHERE datname = 'n8n'")
        assert owner == "n8n", owner

    with subtest("bootstrap sets the password, twice, without logging it"):
        client.wait_for_unit("multi-user.target")
        client.fail(login(client, "forgejo", "forgejo"))
        for _ in range(2):
            out = server.succeed("/etc/bootstrap postgres")
            assert "password for forgejo: set" in out, out
        assert sql("SELECT left(rolpassword, 14) FROM pg_authid WHERE rolname = 'forgejo'") == "SCRAM-SHA-256$"
        server.succeed("journalctl --sync")
        # Statements are logged (the step's role check is), only the password's session is not
        server.succeed("journalctl -u postgresql.service | grep -F 'FROM pg_roles WHERE rolname'")
        server.fail("journalctl -u postgresql.service | grep -F '${password}'")
        server.fail("grep -rF '${password}' /var/lib/postgresql")

    with subtest("each role its own database, right password only"):
        assert client.succeed(login(client, "forgejo", "forgejo")).strip() == "1"
        client.fail(login(client, "forgejo", "n8n"))
        client.fail(login(client, "forgejo", "forgejo", pw="wrong"))
        # n8n has no password yet (set by the dump restore later)
        client.fail(login(client, "n8n", "n8n"))

    with subtest("other hosts are refused"):
        outsider.wait_for_unit("multi-user.target")
        outsider.fail(login(outsider, "forgejo", "forgejo"))

    with subtest("exporter"):
        server.wait_until_succeeds("curl -fsS http://127.0.0.1:9187/metrics | grep -q '^pg_up 1'", timeout=60)
  '';
}
