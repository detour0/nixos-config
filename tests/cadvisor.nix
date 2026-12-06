# VM test of server.cadvisor (modules/server/cadvisor.nix). Not in `checks`, so `nix flake check` stays fast.
# Run: `just test cadvisor`.
#   machine: Docker's containerd image store (driver overlayfs, as on schiggi) and the unit's sandboxing; cAdvisor
#            still names a container and its compose project.
#   remote:  listens on a non-local address with a scraper list, as on schiggi (NetBird IP, machoke scrapes): the
#            unit starts, the scraper gets metrics, any other host is refused.
{ pkgs, ... }:
let
  inherit (pkgs) lib;
  image = pkgs.dockerTools.buildImage {
    name = "sleeper";
    tag = "test";
    copyToRoot = pkgs.busybox;
    config.Cmd = [
      "sleep"
      "infinity"
    ];
  };
in
pkgs.testers.runNixOSTest {
  name = "cadvisor";
  nodes = {
    machine = {
      imports = [ ../modules/server/cadvisor.nix ];
      server.cadvisor.enable = true;
      virtualisation.docker.enable = true;
      virtualisation.memorySize = 2048;
    };

    remote =
      { nodes, ... }:
      {
        imports = [ ../modules/server/cadvisor.nix ];
        server.cadvisor = {
          enable = true;
          listenAddress = nodes.remote.networking.primaryIPAddress;
          scrapers = [ nodes.scraper.networking.primaryIPAddress ];
          interface = "eth1"; # stands in for nb-wt0
        };
        boot.kernel.sysctl."net.ipv4.ip_nonlocal_bind" = 1;
        virtualisation.docker.enable = true;
        virtualisation.memorySize = 1024;
      };

    scraper = { };
    outsider = { };
  };
  testScript =
    { nodes, ... }:
    let
      remoteUrl = "http://${nodes.remote.networking.primaryIPAddress}:9338/metrics";
    in
    ''
      start_all()

      with subtest("docker containers with their compose project"):
          machine.wait_for_unit("docker.service")
          driver = machine.succeed("docker info -f '{{.Driver}}'").strip()
          assert driver == "overlayfs", driver
          machine.succeed("docker load < ${image}")
          machine.succeed("docker run -d --name web --label com.docker.compose.project=demo sleeper:test")
          machine.wait_for_unit("cadvisor.service")
          try:
              for metric in [
                  "container_memory_working_set_bytes",
                  "container_cpu_usage_seconds_total",
                  "container_network_receive_bytes_total",
              ]:
                  pattern = r'^' + metric + r'\{.*container_label_com_docker_compose_project="demo".*name="web"'
                  machine.wait_until_succeeds(f"curl -fsS http://127.0.0.1:9338/metrics | grep -E '{pattern}'", timeout=60)
          except Exception:
              print(machine.execute("journalctl -u cadvisor --no-pager | tail -40")[1])
              print(machine.execute("curl -sS http://127.0.0.1:9338/metrics | grep -E '^container_memory_working_set_bytes' | head")[1])
              raise

      with subtest("non-local address: the unit starts, only the scraper gets in"):
          # The unit must reach "active", not hang in start-post
          remote.wait_for_unit("cadvisor.service", timeout=60)
          scraper.wait_for_unit("multi-user.target")
          scraper.wait_until_succeeds("${lib.getExe pkgs.curl} -fsS -m 5 ${remoteUrl} | grep -q '^container_'", timeout=60)
          outsider.wait_for_unit("multi-user.target")
          outsider.fail("${lib.getExe pkgs.curl} -fsS -m 5 ${remoteUrl}")
    '';
}
