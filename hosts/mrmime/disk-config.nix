_: {
  disko.devices.disk.main = {
    type = "disk";
    # Transcend 128 GB mSATA SSD
    device = "/dev/disk/by-id/ata-TS128GMTS800S_04345233E10780700171";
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
        swap = {
          size = "4G";
          priority = 2;
          content.type = "swap";
        };
        root = {
          size = "100%";
          priority = 3; # must come last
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
