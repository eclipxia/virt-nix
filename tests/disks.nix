# The disk options, on NixOS and Windows VMs, with and without virtio. The NixOS
# guests are booted and look at their disks. There is no Windows to install, so
# those VMs are checked from the hypervisor's side. Needs nested virtualisation.
{
  self,
  nixpkgs,
  pkgs,
}:
let
  inherit (nixpkgs) lib;
  keys = import "${pkgs.path}/nixos/tests/ssh-keys.nix" pkgs;

  addresses = {
    nix-sata = "192.168.122.61";
    nix-virtio = "192.168.122.62";
  };
  interfaces = name: [ { ip = "${addresses.${name}}/24"; } ];

  guest =
    name: _:
    lib.nixosSystem {
      modules = [
        (
          { modulesPath, ... }:
          {
            imports = [
              "${modulesPath}/virtualisation/disk-image.nix"
              "${modulesPath}/profiles/qemu-guest.nix"
            ];
            nixpkgs.hostPlatform = "x86_64-linux";
            networking.hostName = name;
            services.openssh.enable = true;
            users.users.root.openssh.authorizedKeys.keys = [ keys.snakeOilPublicKey ];
            system.stateVersion = "26.11";
          }
        )
      ];
    };

  nixosVm = name: {
    nixos = name;
    interfaces = interfaces name;
    memory = 1536;
    cpus = 2;
  };

  windowsVm = {
    os = "win11";
    secureBoot = true;
    memory = 2048;
    cpus = 2;
  };

  iso = "${pkgs.writeText "fake.iso" "not bootable"}";
in
pkgs.testers.runNixOSTest {
  name = "virt-nix-disks";

  nodes.machine = {
    imports = [ self.nixosModules.default ];

    virtualisation = {
      memorySize = 6144;
      cores = 4;
      diskSize = 30720;
      qemu.options = [ "-cpu host" ];
    };
    networking.nftables.enable = true;

    virt-nix = {
      enable = true;
      nixosConfigurations = lib.mapAttrs guest addresses;
      vms = {
        nix-sata = nixosVm "nix-sata" // {
          disk = 8;
          extraDisks = [
            { size = 1; }
            {
              size = 2;
              path = "/srv/data/nix-sata.qcow2";
            }
          ];
        };
        nix-virtio = nixosVm "nix-virtio" // {
          virtio = true;
          disk = 9;
          diskPath = "/srv/vms/nix-virtio-root.qcow2";
          extraDisks = [ { size = 1; } ];
        };
        win-sata = windowsVm // {
          inherit iso;
          disk = 4;
          extraDisks = [
            { size = 1; }
            { size = 2; }
          ];
        };
        win-virtio = windowsVm // {
          virtio = true;
          disk = 5;
          diskPath = "/srv/vms/win.qcow2";
          extraDisks = [
            {
              size = 3;
              path = "/srv/data/win.qcow2";
            }
          ];
        };
        win-nodrivers = windowsVm // {
          os = "win10";
          virtio = true;
          virtioDrivers = false;
          disk = 1;
        };
      };
    };

    # The same host after editing the disks of its VMs.
    specialisation.changed.configuration.virt-nix.vms = {
      # The last disk is removed.
      nix-sata.extraDisks = lib.mkForce [ { size = 1; } ];
      # A change that is not to be applied.
      nix-virtio = {
        applyChanges = false;
        extraDisks = lib.mkForce [
          { size = 1; }
          { size = 2; }
        ];
      };
      # A bigger first disk and one more disk.
      win-sata = {
        disk = lib.mkForce 6;
        extraDisks = lib.mkForce [
          { size = 1; }
          { size = 2; }
          { size = 3; }
        ];
      };
      # The first disk moves.
      win-virtio.diskPath = lib.mkForce "/srv/vms/win-moved.qcow2";
    };
  };

  testScript = ''
    import json
    import xml.etree.ElementTree as ET

    GiB = 1024**3
    images = "/var/lib/libvirt/images"
    virsh = "virsh -c qemu:///system "
    addresses = json.loads('${builtins.toJSON addresses}')
    names = list(addresses) + ["win-sata", "win-virtio", "win-nodrivers"]


    def devices(vm, kind):
        """The VM's disks or cdroms: source file -> (bus, serial, boot order)."""
        found = {}
        for disk in ET.fromstring(machine.succeed(virsh + f"dumpxml {vm}")).iter("disk"):
            if disk.get("device") != kind:
                continue
            boot, source, target = disk.find("boot"), disk.find("source"), disk.find("target")
            assert source is not None and target is not None
            found[source.get("file")] = (
                target.get("bus"),
                disk.findtext("serial"),
                None if boot is None else boot.get("order"),
            )
        return found


    def size(path):
        out = machine.succeed(f"qemu-img info -U --output=json {path}")
        return json.loads(out)["virtual-size"] / GiB


    def check_disks(vm, bus, expected):
        """expected: (path, GiB) of each disk, the first one first."""
        disks = devices(vm, "disk")
        assert list(disks) == [path for path, _ in expected], f"{vm}: {disks}"
        for i, (path, gib) in enumerate(expected):
            want = (bus, "virtnixroot", "1") if i == 0 else (bus, None, None)
            assert disks[path] == want, f"{vm} {path}: {disks[path]}"
            assert size(path) == gib, f"{vm} {path}: {size(path)} GiB"


    def ssh(vm):
        return f"ssh -i /root/key -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null root@{addresses[vm]} "


    def boot(vm):
        machine.succeed(virsh + f"start {vm}")
        machine.wait_until_succeeds(ssh(vm) + "true", timeout=900)


    def stop(vm):
        machine.succeed(ssh(vm) + "sync")
        machine.succeed(virsh + f"destroy {vm}")


    def guest_disks(vm):
        """The guest's own view: GiB -> (device name, serial)."""
        out = machine.succeed(ssh(vm) + "lsblk -Jbdo NAME,SIZE,SERIAL,TYPE")
        return {
            d["size"] / GiB: (d["name"], d["serial"])
            for d in json.loads(out)["blockdevices"]
            if d["type"] == "disk"
        }


    machine.wait_for_unit("libvirt-networks.service")
    for vm in names:
        machine.wait_for_unit(f"libvirt-vm-{vm}.service")
    machine.succeed("install -m600 ${keys.snakeOilPrivateKey} /root/key")

    with subtest("size and path of every disk"):
        check_disks("nix-sata", "sata", [
            (f"{images}/nix-sata.qcow2", 8),
            (f"{images}/nix-sata-1.qcow2", 1),
            ("/srv/data/nix-sata.qcow2", 2),
        ])
        # Unnamed disks sit next to diskPath, named after the VM.
        check_disks("nix-virtio", "virtio", [
            ("/srv/vms/nix-virtio-root.qcow2", 9),
            ("/srv/vms/nix-virtio-1.qcow2", 1),
        ])
        check_disks("win-sata", "sata", [
            (f"{images}/win-sata.qcow2", 4),
            (f"{images}/win-sata-1.qcow2", 1),
            (f"{images}/win-sata-2.qcow2", 2),
        ])
        check_disks("win-virtio", "virtio", [
            ("/srv/vms/win.qcow2", 5),
            ("/srv/data/win.qcow2", 3),
        ])
        check_disks("win-nodrivers", "virtio", [(f"{images}/win-nodrivers.qcow2", 1)])

    with subtest("the driver disc and the install ISO"):
        drivers = "/etc/virt-nix/virtio-win.iso"
        assert list(devices("win-virtio", "cdrom")) == [drivers]
        for vm in ["nix-virtio", "win-nodrivers"]:
            assert devices(vm, "cdrom") == {}, devices(vm, "cdrom")
        # The ISO boots after the disk, and is not copied anywhere.
        assert devices("win-sata", "cdrom") == {"${iso}": ("sata", None, "2")}

    with subtest("NixOS guests see their disks"):
        for vm, sizes, prefix in [("nix-sata", [1, 2, 8], "sd"), ("nix-virtio", [1, 9], "vd")]:
            boot(vm)
            seen = guest_disks(vm)
            assert sorted(seen) == sizes, f"{vm}: {seen}"
            assert all(name.startswith(prefix) for name, _ in seen.values()), seen
            # install.sh finds the first disk by this serial.
            assert [gib for gib, (_, serial) in seen.items() if serial == "virtnixroot"] == [max(sizes)], seen
            # The copied system grew to fill the disk.
            root = int(machine.succeed(ssh(vm) + "df --output=size -B1 / | tail -n1"))
            assert root > (max(sizes) - 2) * GiB, f"{vm}: root is {root} bytes"
            device = "/dev/" + seen[1][0]
            machine.succeed(ssh(vm) + f"'mkdir -p /mnt && mkfs.ext4 -q {device} && mount {device} /mnt && echo keep-{vm} >/mnt/file && umount /mnt'")
            stop(vm)

    with subtest("Windows VMs start with their disks"):
        for vm in ["win-sata", "win-virtio", "win-nodrivers"]:
            machine.succeed(virsh + f"start {vm}")
            machine.sleep(10)
            machine.succeed(virsh + f"domstate {vm} | grep -x running")
            for path in devices(vm, "disk"):
                out = machine.succeed(virsh + f"domblkinfo {vm} {path}")
                assert f"{int(size(path) * GiB)}" in out, out
            machine.succeed(virsh + f"destroy {vm}")

    with subtest("existing disk files are used as they are"):
        files = [f"{images}/win-nodrivers.qcow2", f"{images}/win-sata-1.qcow2"]
        for vm, path in zip(["win-nodrivers", "win-sata"], files):
            machine.succeed(virsh + f"undefine --nvram {vm}")
            machine.succeed(f"rm {path} && qemu-img create -f qcow2 {path} 7G")
        before = machine.succeed("sha256sum " + " ".join(files))
        machine.succeed("systemctl restart libvirt-vm-win-nodrivers libvirt-vm-win-sata")
        check_disks("win-nodrivers", "virtio", [(files[0], 7)])
        assert size(files[1]) == 7
        assert before == machine.succeed("sha256sum " + " ".join(files))

    with subtest("changed disks"):
        kept = [
            f"{images}/win-sata.qcow2",
            "/srv/data/nix-sata.qcow2",
            "/srv/vms/win.qcow2",
        ]
        inodes = machine.succeed("stat -c %i " + " ".join(kept))
        machine.succeed("/run/current-system/specialisation/changed/bin/switch-to-configuration test")
        assert inodes == machine.succeed("stat -c %i " + " ".join(kept))

        # An existing disk is never resized; a new one is created.
        check_disks("win-sata", "sata", [
            (f"{images}/win-sata.qcow2", 4),
            (f"{images}/win-sata-1.qcow2", 7),
            (f"{images}/win-sata-2.qcow2", 2),
            (f"{images}/win-sata-3.qcow2", 3),
        ])
        # A new diskPath gets a blank disk, and the old file stays.
        check_disks("win-virtio", "virtio", [
            ("/srv/vms/win-moved.qcow2", 5),
            ("/srv/data/win.qcow2", 3),
        ])
        # A removed disk is detached.
        check_disks("nix-sata", "sata", [
            (f"{images}/nix-sata.qcow2", 8),
            (f"{images}/nix-sata-1.qcow2", 1),
        ])
        # applyChanges = false: neither attached nor created.
        check_disks("nix-virtio", "virtio", [
            ("/srv/vms/nix-virtio-root.qcow2", 9),
            ("/srv/vms/nix-virtio-1.qcow2", 1),
        ])
        machine.fail("test -e /srv/vms/nix-virtio-2.qcow2")

    with subtest("data survives the change"):
        for vm, sizes in [("nix-sata", [1, 8]), ("nix-virtio", [1, 9])]:
            boot(vm)
            seen = guest_disks(vm)
            assert sorted(seen) == sizes, f"{vm}: {seen}"
            machine.succeed(ssh(vm) + f"'mkdir -p /mnt && mount /dev/{seen[1][0]} /mnt && grep keep-{vm} /mnt/file'")
            stop(vm)
  '';
}
