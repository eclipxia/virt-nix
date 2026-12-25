# disk-nix declared through its NixOS module, on blank disks in NixOS VMs. No
# installer ISO: `nix flake check ./tests/disk-nix` runs the tests. The one here
# declares a whole disk, and options.nix has one smaller test per storage option.
#
# They also cover virt-nix's guest module, which keeps later boots from running
# the plan again. See issues/.
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    disk-nix.url = "github:hermetic-foundation/disk-nix";
    disk-nix.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs =
    { nixpkgs, disk-nix, ... }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};

      # The storage declaration, as a host would write it. /dev/vdb is the
      # VM's blank second disk.
      storage = {
        imports = [
          disk-nix.nixosModules.default
          ../../modules/guest.nix # brings the run-once fix along
        ];
        services.disk-nix = {
          enable = true;
          apply = {
            mode = "boot";
            execute = true;
            allowDestructive = true;
            allowFormat = true;
            allowOffline = true;
          };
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
              swap = part "1" "1MiB" "513MiB";
              data = part "2" "513MiB" "2GiB";
              home = part "3" "2GiB" "100%";
            };
          swaps.disk = {
            operation = "format";
            device = "/dev/vdb1";
            preserveData = false;
          };
          filesystems =
            let
              format = device: fsType: mountpoint: {
                operation = "format";
                inherit device fsType mountpoint;
                preserveData = false;
                options = [ "nofail" ];
              };
            in
            {
              data = format "/dev/vdb2" "xfs" "/data";
              home = format "/dev/vdb3" "ext4" "/srv/home";
            };
        };
      };

      # What the module generates on a real host. A VM replaces `fileSystems`
      # with its own, so hand these to it.
      generated =
        (nixpkgs.lib.nixosSystem {
          modules = [
            storage
            { nixpkgs.hostPlatform = system; }
          ];
        }).config;

      machine = {
        imports = [
          storage
          # disk-nix bug: its plan runs `disk-nix inspect`, but the service's PATH
          # lacks disk-nix, so `execute` is refused without this.
          (
            { config, ... }:
            {
              systemd.services.disk-nix-plan.path = [ config.services.disk-nix.package ];
            }
          )
        ];
        virtualisation = {
          emptyDiskImages = [ 4096 ];
          fileSystems = {
            "/data" = { inherit (generated.fileSystems."/data") device fsType options; };
            "/srv/home" = { inherit (generated.fileSystems."/srv/home") device fsType options; };
          };
        };
        # disk-nix gives swap no `nofail`, so the first boot waits for a partition
        # that does not exist yet. Do not let that outlast the test.
        swapDevices = nixpkgs.lib.mkVMOverride (
          map (s: {
            inherit (s) device;
            options = [
              "nofail"
              "x-systemd.device-timeout=10s"
            ];
          }) generated.swapDevices
        );
      };
    in
    {
      nixosConfigurations.disk-nix = nixpkgs.lib.nixosSystem {
        modules = [
          machine
          (
            { modulesPath, ... }:
            {
              imports = [ "${modulesPath}/virtualisation/qemu-vm.nix" ];
              nixpkgs.hostPlatform = system;
              users.users.root.initialPassword = "test";
              system.stateVersion = "26.11";
            }
          )
        ];
      };

      checks.${system} = import ./options.nix { inherit nixpkgs disk-nix pkgs; } // {
        default = pkgs.testers.runNixOSTest {
          name = "disk-nix";
          nodes.machine = machine;
          testScript = ''
            def state():
                return machine.succeed("lsblk -rno NAME,FSTYPE,UUID /dev/vdb")

            with subtest("first boot partitions and formats the blank disk"):
                machine.wait_for_unit("multi-user.target")
                print(machine.execute("journalctl -u disk-nix-plan --no-pager")[1])
                machine.succeed("systemctl show -P Result disk-nix-plan | grep -x success")
                for line in ["vdb1 swap", "vdb2 xfs", "vdb3 ext4"]:
                    assert line in state(), state()
                first = state()

            with subtest("the next boot mounts what the module declared"):
                machine.shutdown()
                machine.start()
                machine.wait_for_unit("multi-user.target")
                machine.succeed("findmnt -no SOURCE,FSTYPE /data | grep -E 'vdb2 +xfs'")
                machine.succeed("findmnt -no SOURCE,FSTYPE /srv/home | grep -E 'vdb3 +ext4'")
                machine.succeed("swapon --show=NAME --noheadings | grep -x /dev/vdb1")
                machine.succeed("echo keep >/data/file && echo keep >/srv/home/file && sync")

            with subtest("later boots skip the plan instead of failing"):
                machine.shutdown()
                machine.start()
                machine.wait_for_unit("multi-user.target")
                machine.succeed("systemctl show -P ConditionResult disk-nix-plan | grep -x no")
                machine.fail("systemctl is-failed disk-nix-plan")
                machine.succeed("umount /data /srv/home && swapoff -a")
                machine.succeed("systemctl restart disk-nix-plan && udevadm settle")
                assert first == state(), f"was:\n{first}\nnow:\n{state()}"

            with subtest("if the marker is lost, probeCurrent still protects the data"):
                machine.succeed("rm /var/lib/virt-nix-disk-nix/*")
                machine.execute("systemctl restart disk-nix-plan")
                machine.succeed("udevadm settle")
                assert first == state(), f"was:\n{first}\nnow:\n{state()}"
                machine.succeed("mount /dev/vdb2 /data && grep keep /data/file")
          '';
        };
      };
    };
}
