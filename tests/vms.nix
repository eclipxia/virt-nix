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
        };
        installer = {
          iso = "${pkgs.writeText "fake.iso" "not bootable"}";
          flake = "github:owner/repo#host";
          disk = 1;
          diskPath = "/srv/vms/installer.qcow2";
        };
      };
    };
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

    # A second run changes nothing and does not fail.
    machine.succeed("systemctl restart libvirt-networks libvirt-vm-guest")

    machine.succeed(virsh + "start guest")
    machine.wait_until_succeeds("ping -c1 -W1 192.168.122.50", timeout=600)
  '';
}
