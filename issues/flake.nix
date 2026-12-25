# Reproductions for the documents in this folder. Each check passes when the
# behaviour described is seen:
#   nix flake check -L ./issues
#   nix build -L ./issues#checks.x86_64-linux.changes-refused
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
      inherit (nixpkgs) lib;

      # One ext4 partition and one swap partition on the VM's blank second disk.
      storage = {
        imports = [ disk-nix.nixosModules.default ];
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
              data = part "2" "513MiB" "100%";
            };
          swaps.disk = {
            operation = "format";
            device = "/dev/vdb1";
            preserveData = false;
          };
          filesystems.data = {
            operation = "format";
            device = "/dev/vdb2";
            fsType = "ext4";
            mountpoint = "/data";
            preserveData = false;
          };
        };
      };

      # The workaround for service-path.md.
      addToPath =
        { config, ... }:
        {
          systemd.services.disk-nix-plan.path = [ config.services.disk-nix.package ];
        };

      # A VM with a 2 GiB blank disk. The swap timeout is swap-without-nofail.md.
      vm = {
        virtualisation.emptyDiskImages = [ 2048 ];
        swapDevices = lib.mkVMOverride [
          {
            device = "/dev/vdb1";
            options = [
              "nofail"
              "x-systemd.device-timeout=10s"
            ];
          }
        ];
      };

      run =
        name: modules: testScript:
        pkgs.testers.runNixOSTest {
          inherit name;
          nodes.machine.imports = [ storage ] ++ modules;
          testScript = ''
            def state():
                return machine.succeed("lsblk -rno NAME,FSTYPE,UUID /dev/vdb")

            machine.wait_for_unit("multi-user.target")
            print(machine.execute("journalctl -u disk-nix-plan --no-pager")[1])
          ''
          + testScript;
        };

    in
    {
      checks.${system} = {
        # changes-refused.md: add a filesystem to a disk that is already set up.
        changes-refused =
          run "changes-refused"
            [
              vm
              addToPath
              {
                services.disk-nix.apply.probeCurrent = true;
                virtualisation.emptyDiskImages = lib.mkAfter [ 512 ]; # /dev/vdc
                specialisation.more.configuration.services.disk-nix.filesystems.extra = {
                  operation = "format";
                  device = "/dev/vdc";
                  fsType = "ext4";
                  mountpoint = "/extra";
                  preserveData = false;
                };
              }
            ]
            ''
              machine.succeed("systemctl show -P Result disk-nix-plan | grep -x success")
              before = state()
              # Its new mount fails too, so the switch itself reports an error.
              machine.execute("/run/current-system/specialisation/more/bin/switch-to-configuration test >&2")
              machine.execute("systemctl restart disk-nix-plan")
              machine.succeed("systemctl show -P Result disk-nix-plan | grep -x exit-code")
              machine.succeed("journalctl -u disk-nix-plan | grep 'partially suppressed reconciliation'")
              assert "ext4" not in machine.succeed("lsblk -rno NAME,FSTYPE /dev/vdc")
              assert before == state(), "the existing disk changed"
            '';

        # service-path.md
        service-path = run "service-path" [ vm ] ''
          machine.succeed("systemctl show -P Result disk-nix-plan | grep -x exit-code")
          machine.succeed("journalctl -u disk-nix-plan | grep 'required tool(s) are not available: disk-nix'")
          assert "ext4" not in state()
        '';

        # swap-without-nofail.md: no override here, so this is the module's entry.
        swap-without-nofail =
          run "swap-without-nofail"
            [
              addToPath
              {
                virtualisation.emptyDiskImages = [ 2048 ];
                # A VM drops swapDevices from the host; put the generated ones back.
                swapDevices = lib.mkVMOverride (
                  map (s: { inherit (s) device options; })
                    (lib.nixosSystem {
                      modules = [
                        storage
                        { nixpkgs.hostPlatform = system; }
                      ];
                    }).config.swapDevices
                );
                systemd.settings.Manager.DefaultDeviceTimeoutSec = lib.mkForce "45s";
              }
            ]
            ''
              assert "nofail" not in machine.succeed("grep swap /etc/fstab")
              machine.succeed("journalctl -b | grep -i 'timed out waiting for device.*vdb1'")
            '';
      };
    };
}
