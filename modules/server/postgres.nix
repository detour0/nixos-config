# PostgreSQL for the apps (no switch: the host imports it). One role per database, each owning it.
# Clients on other hosts reach it over NetBird with a password (scram-sha-256), one pg_hba line per database:
# each role only its own database, only from server.postgres.clients. Local users through the socket (peer).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib)
    concatMapStrings
    mkIf
    mkMerge
    mkOption
    types
    ;
  cfg = config.server.postgres;
  pg = config.services.postgresql;
in
{
  options.server.postgres = {
    # Set in the host file: server.postgres.user = dt.name;
    user = mkOption {
      type = types.enum (lib.attrNames config.myUsers);
      description = "Login user with CREATEDB.";
    };

    databases = mkOption {
      type = types.listOf types.str;
      description = "Databases, each owned by a role of the same name that may log in from `clients`.";
    };

    clients = mkOption {
      type = types.listOf types.str;
      example = [ "<netbird-ip of the client host>/32" ];
      description = "Networks (CIDR) the database roles may log in from with their password.";
    };

    listenAddress = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = ''
        Address besides localhost to listen on (the host's NetBird IP); its port is opened on `interface`.
        null: every address (Docker containers on this host).
      '';
    };

    interface = mkOption {
      type = types.str;
      default = config.services.netbird.clients.wt0.interface;
      defaultText = lib.literalExpression "config.services.netbird.clients.wt0.interface";
      description = "Interface the port is opened on when listenAddress is set.";
    };

    exporterAddress = mkOption {
      type = types.str;
      default = "127.0.0.1";
      description = ''
        Address of the stats exporter (port 9187): 127.0.0.1 for a Prometheus on this host, the host's NetBird IP
        for one on another host (server.observability.prometheus.postgresTargets); then its port opens on `interface`.
      '';
    };

    passwords = mkOption {
      type = types.attrsOf types.str;
      default = { };
      example = {
        forgejo = "/run/secrets/forgejo_db_password";
      };
      description = ''
        Role name -> file with its password, set by the bootstrap step `postgres` (sudo /etc/bootstrap postgres).
        Roles without one keep theirs (set by the app or restored from a dump).
      '';
    };
  };

  config = mkMerge [
    {
      services = {
        postgresql = {
          enable = true;
          package = pkgs.postgresql_17;
          # Builtin locale: sorting and case mapping by Unicode code point, independent of glibc (no index
          # rebuilds after a glibc update; a data directory can move to another distro or CloudNativePG).
          # Only applies to a new cluster (initdb); an existing data directory keeps its locale.
          initdbArgs = [
            "--encoding=UTF8"
            "--locale-provider=builtin"
            "--builtin-locale=C.UTF-8"
            "--locale=C.UTF-8"
          ];
          ensureUsers = [
            {
              name = cfg.user;
              ensureClauses.createdb = true;
            }
          ]
          ++ map (name: {
            inherit name;
            ensureDBOwnership = true;
          }) cfg.databases;
          ensureDatabases = cfg.databases;
          authentication = concatMapStrings (
            db: concatMapStrings (net: "host ${db} ${db} ${net} scram-sha-256\n") cfg.clients
          ) cfg.databases;
          settings.listen_addresses = lib.mkForce (
            if cfg.listenAddress == null then "*" else "localhost,${cfg.listenAddress}"
          );
        };

        # Stats exporter, scraped in the observability stack's job postgres-db
        prometheus.exporters.postgres = {
          enable = true;
          runAsLocalSuperUser = true; # Allows the exporter to read database metrics tables safely
          listenAddress = cfg.exporterAddress;
          port = 9187;
        };
      };
    }

    # Exporter on the NetBird IP, for a Prometheus on another host; a NetBird access policy limits who reaches it
    (mkIf (cfg.exporterAddress != "127.0.0.1") {
      networking.firewall.interfaces.${cfg.interface}.allowedTCPPorts = [
        config.services.prometheus.exporters.postgres.port
      ];
    })

    # On the NetBird IP: same pattern as server.nodeExporter
    (mkIf (cfg.listenAddress != null) {
      # The NetBird IP exists only once the NetBird interface is up; the host must let Postgres bind to it before that
      assertions = [
        {
          assertion = toString (config.boot.kernel.sysctl."net.ipv4.ip_nonlocal_bind" or 0) == "1";
          message = "server.postgres listens on ${cfg.listenAddress} (NetBird), which may not exist yet at boot: set boot.kernel.sysctl.\"net.ipv4.ip_nonlocal_bind\" = 1 in this host's config.";
        }
      ];

      # NetBird only; a NetBird access policy limits it to the client hosts
      networking.firewall.interfaces.${cfg.interface}.allowedTCPPorts = [ pg.settings.port ];
    })

    # Sets each role's password from its file. Runs as postgres over the socket. psql reads the file itself and
    # the session logs no statements, so the password shows up neither in argv nor in the server log. Setting the
    # same password again changes nothing that matters (new salt, same password), so the step can run any time.
    (mkIf (cfg.passwords != { }) {
      bootstrap.steps.postgres = {
        user = "postgres";
        runtimeInputs = [ pg.package ];
        credentials = cfg.passwords;
        script = ''
          roles=(${lib.escapeShellArgs (lib.attrNames cfg.passwords)})
          for role in "''${roles[@]}"; do
            # The file must exist and hold one line; a trailing newline is dropped (psql backquotes)
            if [ ! -s "$CREDENTIALS_DIRECTORY/$role" ]; then
              echo "password for $role: $CREDENTIALS_DIRECTORY/$role is empty or missing" >&2
              exit 1
            fi
            # psql only expands variables in queries it reads, not in -c, hence stdin
            psql() { command psql -X -qtA -v ON_ERROR_STOP=1 -h /run/postgresql -d postgres -v role="$role" "$@"; }
            if [ "$(psql <<<"SELECT count(*) FROM pg_roles WHERE rolname = :'role'")" != 1 ]; then
              echo "password for $role: no such role (postgresql-setup creates it)" >&2
              exit 1
            fi
            psql -v file="$CREDENTIALS_DIRECTORY/$role" <<'EOF'
          SET log_statement = 'none';
          SET log_min_duration_statement = -1;
          SET log_min_error_statement = 'panic';
          \set pw `cat :'file'`
          ALTER ROLE :"role" PASSWORD :'pw';
          EOF
            echo "password for $role: set"
          done
        '';
      };
    })
  ];
}
