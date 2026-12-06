_: {
  # Only the system NVMe. The data drive (/storage, host file) is never listed here, so disko never touches it.
  disko.devices.disk.main = {
    type = "disk";
    # WD_BLACK SN770 1TB NVMe
    device = "/dev/disk/by-id/nvme-WD_BLACK_SN770_1TB_24453G404097";
    content = {
      type = "gpt";
      partitions = {
        ESP = {
          size = "1G";
          type = "EF00";
          priority = 1;
          content = {
            type = "filesystem";
            format = "vfat";
            mountpoint = "/boot";
            mountOptions = [ "umask=0077" ];
          };
        };
        root = {
          size = "100%";
          priority = 2; # must come last
          content = {
            type = "filesystem";
            format = "ext4";
            mountpoint = "/";
            mountOptions = [ "noatime" ];
          };
        };
      };
    };
  };
}
