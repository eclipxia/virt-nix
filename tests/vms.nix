# Runs the host module inside a VM: libvirt creates the declared VMs, then boots
# the NixOS one. Needs nested virtualisation.
{
  self,
  nixpkgs,
  pkgs,
}:
let
  interfaces = [
    { ip = "192.168.122.50/24"; }
    {
      type = "segment";
      name = "lab";
      ip = "10.10.0.2/24";
    }
  ];

  keys = import "${pkgs.path}/nixos/tests/ssh-keys.nix" pkgs;

  guest = nixpkgs.lib.nixosSystem {
    modules = [
      self.nixosModules.guest
      (
        { modulesPath, ... }:
        {
          imports = [
            "${modulesPath}/virtualisation/disk-image.nix"
            "${modulesPath}/profiles/qemu-guest.nix"
          ];
          nixpkgs.hostPlatform = "x86_64-linux";
          networking.hostName = "guest";
          virt-nix.guest = { inherit interfaces; };
          services.openssh.enable = true;
          users.users.root.openssh.authorizedKeys.keys = [ keys.snakeOilPublicKey ];
          system.stateVersion = "26.11";
        }
      )
    ];
  };
in
pkgs.testers.runNixOSTest {
  name = "virt-nix";

  nodes.machine = {
    imports = [ self.nixosModules.default ];

    virtualisation = {
      memorySize = 6144;
      cores = 4;
      diskSize = 20480;
      qemu.options = [ "-cpu host" ];
    };
    networking.nftables.enable = true;

    virt-nix = {
      enable = true;
      nixosConfigurations = { inherit guest; };
      vms = {
        guest = {
          nixos = "guest";
          memory = 2048;
          cpus = 2;
          disk = 8;
          inherit interfaces;
          extraDisks = [ { size = 1; } ];
          shares.data = "/srv/share";
          extraArgs = [ "--description=from extraArgs" ];
        };
        windows = {
          os = "win11";
          secureBoot = true;
          virtio = true;
          memory = 2048;
          cpus = 2;
          disk = 1;
        };
        installer = {
          iso = "${pkgs.writeText "fake.iso" "not bootable"}";
          flake = "github:owner/repo#host";
          disk = 1;
          diskPath = "/srv/vms/installer.qcow2";
          hostDevices = [ "0000:00:02.0" ];
        };
      };
    };

    # The same host after editing a VM.
    specialisation.changed.configuration.virt-nix.vms.guest.memory = nixpkgs.lib.mkForce 1536;
  };

  testScript = ''
    machine.wait_for_unit("libvirt-networks.service")
    machine.wait_for_unit("libvirt-vm-guest.service")
    machine.wait_for_unit("libvirt-vm-installer.service")

    virsh = "virsh -c qemu:///system "
    machine.succeed(virsh + "net-info segment-lab")
    machine.succeed(virsh + "net-dumpxml default | grep 192.168.122.50")
    machine.succeed("test -f /srv/vms/installer.qcow2")
    machine.succeed(virsh + "dumpxml installer | grep vm-install.script")

    machine.wait_for_unit("libvirt-vm-windows.service")
    machine.succeed(virsh + "dumpxml windows | grep virtio-win.iso")
    machine.succeed(virsh + "dumpxml windows | grep \"secure='yes'\"")
    machine.succeed(virsh + "dumpxml installer | grep '<hostdev'")
    # Definitions must not point into the store, which gets garbage collected.
    machine.fail(virsh + "dumpxml guest | grep /nix/store")
    machine.fail(virsh + "dumpxml windows | grep /nix/store")
    machine.succeed(virsh + "desc guest | grep 'from extraArgs'")

    # A second run changes nothing and does not fail.
    machine.succeed("systemctl restart libvirt-networks libvirt-vm-guest")

    machine.succeed("echo hello >/srv/share/file")
    machine.succeed(virsh + "start guest")
    machine.wait_until_succeeds("ping -c1 -W1 192.168.122.50", timeout=600)

    machine.succeed("install -m600 ${keys.snakeOilPrivateKey} /root/key")
    ssh = "ssh -i /root/key -o StrictHostKeyChecking=no root@192.168.122.50 "
    machine.wait_until_succeeds(ssh + "true", timeout=300)
    machine.succeed(ssh + "'lsblk -bdno SIZE | grep -x 1073741824'")
    machine.succeed(ssh + "'mkdir -p /mnt && mount -t virtiofs data /mnt && grep hello /mnt/file'")
    machine.succeed(virsh + "destroy guest")

    # A changed declaration is applied, keeping the UUID and disks.
    uuid = machine.succeed(virsh + "domuuid guest")
    disk = machine.succeed("stat -c %i /var/lib/libvirt/images/guest.qcow2")
    machine.succeed("/run/current-system/specialisation/changed/bin/switch-to-configuration test")
    machine.succeed(virsh + "dumpxml guest | grep \"<memory unit='KiB'>1572864<\"")
    assert uuid == machine.succeed(virsh + "domuuid guest")
    assert disk == machine.succeed("stat -c %i /var/lib/libvirt/images/guest.qcow2")

    # Secure boot firmware with the virtio disk and drivers starts.
    machine.succeed(virsh + "start windows")
    machine.sleep(20)
    machine.succeed(virsh + "domstate windows | grep running")
  '';
}
