# One NixOS VM per disk-nix storage option. Each starts with blank disks, lets
# disk-nix run its plan at the first boot, checks what was made, then reboots and
# checks that it is still there and that the plan did not run again.
{
  nixpkgs,
  disk-nix,
  pkgs,
}:
let
  inherit (nixpkgs) lib;

  run =
    name:
    {
      storage, # services.disk-nix
      disks ? [ 1024 ], # MiB each: /dev/vdb, /dev/vdc, ...
      module ? { },
      made, # test script: true after the first boot and after the reboot
    }:
    let
      declaration = {
        imports = [
          disk-nix.nixosModules.default
          ../../modules/guest.nix # brings the run-once fix along
          module
        ];
        services.disk-nix = storage // {
          enable = true;
          apply = {
            mode = "boot";
            execute = true;
            allowDestructive = true;
            allowFormat = true;
            allowOffline = true;
          };
        };
      };

      # A VM replaces `fileSystems` and `swapDevices` with its own, so hand it
      # what the module generates on a real host. `nofail`: at the first boot
      # the devices do not exist yet.
      generated =
        (lib.nixosSystem {
          modules = [
            declaration
            { nixpkgs.hostPlatform = "x86_64-linux"; }
          ];
        }).config;
      late = [
        "nofail"
        "x-systemd.device-timeout=10s"
      ];
      mountpoints = map (fs: fs.mountpoint or null) (lib.attrValues (storage.filesystems or { }));
    in
    pkgs.testers.runNixOSTest {
      name = "disk-nix-${name}";

      nodes.machine =
        { config, ... }:
        {
          imports = [ declaration ];
          virtualisation = {
            memorySize = 2048;
            emptyDiskImages = disks;
            fileSystems = lib.genAttrs mountpoints (m: {
              inherit (generated.fileSystems.${m}) device fsType;
              options = generated.fileSystems.${m}.options ++ late;
            });
          };
          swapDevices = lib.mkVMOverride (
            map (s: {
              inherit (s) device;
              options = late;
            }) generated.swapDevices
          );
          # See issues/service-path.md.
          systemd.services.disk-nix-plan.path = [ config.services.disk-nix.package ];
        };

      testScript = ''
        def made():
        ${lib.concatMapStrings (line: "    ${line}\n") (
          lib.filter (line: line != "") (lib.splitString "\n" made)
        )}

        machine.wait_for_unit("multi-user.target")
        print(machine.execute("journalctl -u disk-nix-plan --no-pager")[1])
        machine.succeed("systemctl show -P Result disk-nix-plan | grep -x success")
        with subtest("made at the first boot"):
            machine.succeed("udevadm settle")
            made()

        with subtest("still there after a reboot, without running the plan again"):
            machine.shutdown()
            machine.start()
            machine.wait_for_unit("multi-user.target")
            machine.succeed("systemctl show -P ConditionResult disk-nix-plan | grep -x no")
            made()
      '';
    };

  format = device: fsType: {
    operation = "format";
    inherit device fsType;
    mountpoint = "/data";
    preserveData = false;
  };

  # A test script condition: the machine has been rebooted since the plan ran.
  rebooted = ''machine.execute("systemctl show -P ConditionResult disk-nix-plan | grep -x no")[0] == 0'';

  # `findmnt` only after the reboot: disk-nix formats but does not mount.
  filesystem = fsType: {
    storage.filesystems.data = format "/dev/vdb" fsType;
    made = ''
      machine.succeed("blkid -o value -s TYPE /dev/vdb | grep -x ${fsType}")
      if ${rebooted}:
          machine.wait_until_succeeds("findmnt -no FSTYPE /data | grep -x ${fsType}", timeout=30)
    '';
  };

  zfsHost = {
    networking.hostId = "8425e349";
    boot.zfs.devNodes = "/dev/disk/by-path";
  };

  volumeGroup = {
    physicalVolumes."/dev/vdb".operation = "create";
    volumeGroups.vg0 = {
      operation = "create";
      # Not a `devices` list: issues/volume-group-devices.md
      device = "/dev/vdb";
    };
  };
in
lib.mapAttrs run {
  ext4 = filesystem "ext4";
  xfs = filesystem "xfs";
  btrfs = filesystem "btrfs";
  f2fs = filesystem "f2fs";
  vfat = filesystem "vfat";

  partitions = {
    storage = {
      disks."/dev/vdb" = {
        operation = "create";
        partitionType = "gpt";
      };
      partitions =
        let
          part = number: start: end: {
            operation = "create";
            device = "/dev/vdb";
            target = "/dev/vdb${number}";
            partitionNumber = number;
            partitionType = "primary";
            inherit start end;
          };
        in
        {
          first = part "1" "1MiB" "257MiB";
          second = part "2" "257MiB" "100%";
        };
    };
    made = ''
      machine.succeed("blockdev --getsize64 /dev/vdb1 | grep -x $((256 * 1024 * 1024))")
      machine.succeed("test -b /dev/vdb2")
    '';
  };

  swaps = {
    storage.swaps.disk = {
      operation = "format";
      device = "/dev/vdb";
      preserveData = false;
    };
    # Formatted now, switched on by NixOS at the next boot.
    made = ''
      machine.succeed("blkid -o value -s TYPE /dev/vdb | grep -x swap")
      if ${rebooted}:
          machine.wait_until_succeeds("swapon --show=NAME --noheadings | grep -x /dev/vdb", timeout=30)
    '';
  };

  zram = {
    storage.zram.enable = true;
    disks = [ ];
    made = ''
      machine.wait_until_succeeds("swapon --show=NAME --noheadings | grep -x /dev/zram0", timeout=30)
    '';
  };

  volume-groups = {
    storage = volumeGroup;
    made = ''
      machine.succeed("vgs --noheadings -o vg_name | grep -w vg0")
    '';
  };

  volumes = {
    storage = volumeGroup // {
      volumes."vg0/data" = {
        operation = "create";
        size = "256MiB";
      };
    };
    made = ''
      machine.wait_until_succeeds("test -b /dev/vg0/data", timeout=30)
    '';
  };

  thin-pools = {
    storage = volumeGroup // {
      thinPools."vg0/pool" = {
        operation = "create";
        size = "256MiB";
      };
    };
    made = ''
      machine.wait_until_succeeds("lvs --noheadings -o lv_attr vg0/pool | grep '^ *twi-a'", timeout=30)
    '';
  };

  md-raids = {
    storage.mdRaids."/dev/md0" = {
      operation = "create";
      level = "0"; # RAID1 cannot be created: issues/raid1-prompt.md
      devices = [
        "/dev/vdb"
        "/dev/vdc"
      ];
    };
    disks = [
      512
      512
    ];
    # issues/md-not-loaded.md
    module.boot.kernelModules = [ "md_mod" ];
    made = ''
      machine.wait_until_succeeds("grep -E 'raid0 vd[bc]' /proc/mdstat", timeout=30)
    '';
  };

  btrfs-subvolumes = {
    storage = {
      filesystems.data = format "/dev/vdb" "btrfs";
      btrfsSubvolumes."/data/sub".operation = "create";
    };
    made = ''
      machine.succeed("mountpoint -q /data || mount /dev/vdb /data")
      machine.succeed("btrfs subvolume show /data/sub")
    '';
  };

  # A test VM's disks have no serial, so nothing in /dev/disk/by-id to import.
  zfs-pools = {
    storage.pools.tank = {
      operation = "create";
      devices = [ "/dev/vdb" ];
    };
    module = zfsHost;
    made = ''
      machine.wait_until_succeeds("zpool list -H -o name | grep -x tank", timeout=30)
    '';
  };

  zfs-datasets = {
    storage = {
      pools.tank = {
        operation = "create";
        devices = [ "/dev/vdb" ];
      };
      datasets."tank/data".operation = "create";
      zvols."tank/vol" = {
        operation = "create";
        size = "64MiB";
      };
    };
    module = zfsHost;
    made = ''
      machine.wait_until_succeeds("zfs list -H -o name tank/data", timeout=30)
      machine.wait_until_succeeds("test -b /dev/zvol/tank/vol", timeout=30)
    '';
  };

  backing-files = {
    storage.backingFiles."/var/lib/backing.img" = {
      operation = "create";
      size = "64MiB";
    };
    disks = [ ];
    made = ''
      machine.succeed("stat -c %s /var/lib/backing.img | grep -x $((64 * 1024 * 1024))")
    '';
  };
}
