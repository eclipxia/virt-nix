# virt-nix

*[Français](README.fr.md)*

Declare libvirt/QEMU virtual machines in your NixOS config. A rebuild creates
the ones that do not exist yet, powered off.

It needs an x86_64 NixOS host with virtualisation enabled in the firmware.

## Setup

```nix
# flake.nix
inputs.virt-nix = {
  url = "github:eclipxia/virt-nix";
  inputs.nixpkgs.follows = "nixpkgs";
};
```

```nix
# on the machine that runs the VMs
{ inputs, ... }:
{
  imports = [ inputs.virt-nix.nixosModules.default ];

  virt-nix = {
    enable = true;
    vms.windows = {
      iso = "/home/me/Downloads/Win11.iso";
      os = "win11";
      secureBoot = true;
      memory = 8192; # MiB
      cpus = 8;
      disk = 128; # GiB
    };
  };

  users.users.me.extraGroups = [ "libvirtd" ];
}
```

## Using it

After a rebuild, start a VM from virt-manager, or:

```sh
virsh -c qemu:///system start windows
```

Each VM is set up by a `libvirt-vm-<name>` service, and the networks by
`libvirt-networks`. If a VM is missing or unchanged after a rebuild, look there:

```sh
journalctl -b -u libvirt-vm-windows -u libvirt-networks
```

## VM options

| Option | Default | |
| --- | --- | --- |
| `memory` | `4096` | MiB |
| `cpus` | `4` | |
| `disk` | `64` | GiB |
| `diskPath` | `/var/lib/libvirt/images/<name>.qcow2` | An existing file is used as it is |
| `iso` | `null` | Install ISO, as a string |
| `nixos` | `null` | NixOS system to copy onto the disk |
| `flake` | `null` | Flake host the NixOS ISO installs |
| `interfaces` | `[ { } ]` | Network cards, see below |
| `os` | detected | `virt-install --osinfo` value |
| `secureBoot` | `false` | Enforced, with Microsoft's keys |
| `autostart` | `false` | |
| `extraDisks` | `[ ]` | More disks, see below |
| `shares` | `{ }` | Host folders shared over virtiofs |
| `hostDevices` | `[ ]` | PCI or USB devices to pass through |
| `virtio` | `false` | Paravirtual disks and network cards |
| `virtioDrivers` | with `virtio` on Windows | Attach the Windows driver disc |
| `extraArgs` | `[ ]` | Further `virt-install` arguments |
| `applyChanges` | `true` | Redefine the VM when its declaration changes |

## Disks, folders and devices

```nix
virt-nix.vms.media = {
  extraDisks = [
    { size = 500; } # media-1.qcow2, next to the first disk
    { size = 100; path = "/mnt/fast/scratch.qcow2"; }
  ];
  shares.music = "/home/me/Music"; # in the guest: mount -t virtiofs music /mnt
  hostDevices = [
    "0000:01:00.0" # PCI, such as a GPU
    "046d:c52b" # USB, by vendor:product
  ];
};
```

Extra disks without a `path` are numbered by their place in the list. Removing
or reordering one that is not last hands its file to another entry, so set
`path` if you may do that.

PCI passthrough needs the IOMMU enabled in the firmware and kernel, and the
host gives up the device while the VM runs.

## Windows 11

```nix
virt-nix.vms.windows = {
  iso = "/home/me/Downloads/Win11.iso";
  os = "win11";
  secureBoot = true;
  virtio = true;
  memory = 8192;
};
```

With `virtio`, Windows setup shows no disk until you choose *Load driver* and
pick `viostor\w11\amd64` on the driver disc. Once installed, run
`virtio-win-guest-tools.exe` from that disc for the network and display
drivers. Leave `virtio` off to skip all of this.

Changing `secureBoot` on a VM that already exists also needs its NVRAM reset,
once: `virsh -c qemu:///system start --reset-nvram <name>`.

## Anything else

`extraArgs` goes to `virt-install` last. Its `--xml` option edits any part of the
generated XML:

```nix
extraArgs = [ "--xml=./devices/video/model/@type=virtio" ];
```

## Networking

One entry per card.

```nix
interfaces = [
  { ip = "192.168.122.10/24"; } # NAT, fixed address
  { type = "bridge"; name = "br0"; } # your LAN; the host must have br0
  { type = "segment"; name = "lab"; } # private LAN between VMs
];
```

`ip` on a NAT card is a DHCP reservation, so it works with any guest. On a
bridge or segment card it is set inside a NixOS guest (with `gateway` and
`dns`); set it by hand in other systems.

| Card option | Default | |
| --- | --- | --- |
| `type` | `"nat"` | `nat`, `bridge` or `segment` |
| `name` | `"default"` for NAT | libvirt network, host bridge or segment; required for the last two |
| `ip` | `null` (DHCP) | Static IPv4 address with prefix length |
| `gateway` | `null` | For a static address inside a NixOS guest |
| `dns` | `[ ]` | Same |

`interfaces = [ ]` gives a VM no network.

## NixOS guests

### Copied onto the disk

The host builds an image of a NixOS system and copies it to the new disk. The
image is part of the host's build, so a change to the guest rebuilds it, but a
disk that already exists is not replaced: update the guest from inside with
`nixos-rebuild`. Give it a user you can log in as.

```nix
# host
virt-nix.nixosConfigurations = self.nixosConfigurations; # or a subset
virt-nix.vms.web = { nixos = "web"; interfaces = import ./web-interfaces.nix; };
```

```nix
# the guest system, named like the VM
{ modulesPath, ... }:
{
  imports = [
    inputs.virt-nix.nixosModules.guest # only for static bridge/segment addresses
    "${modulesPath}/virtualisation/disk-image.nix"
    "${modulesPath}/profiles/qemu-guest.nix"
  ];
  networking.hostName = "web";
  virt-nix.guest.interfaces = import ./web-interfaces.nix;
}
```

### Installed by the NixOS ISO

```nix
virt-nix.vms.server = {
  iso = "/home/me/Downloads/nixos-minimal.iso";
  flake = "github:owner/repo#server";
  memory = 8192;
};
```

The first start installs without any typing (to `/dev/sda`, or `/dev/vda` with `virtio`), using a stock NixOS ISO (24.11 or
newer). The flake must be fetchable without credentials and should create a
user you can log in as. The disk layout comes from, in order:

1. [disk-nix](https://github.com/hermetic-foundation/disk-nix), if enabled. Its
   `apply` policy must allow formatting, and `fileSystems` is what gets
   mounted. It is built inside the installer, so give the VM 8192 MiB.
   The installer does not need `apply.execute`. If you turn it on, virt-nix's
   modules run the plan once rather than on every boot, which could reformat
   partitions. A system that imports neither needs
   `virt-nix.nixosModules.disk-nix`. See [issues/](issues/README.md).
2. [disko](https://github.com/nix-community/disko), if it declares a disk.
3. Otherwise a 1 GiB ESP labelled `ESP` and an ext4 root labelled `nixos`, which
   your `fileSystems` must use.

Only a completely blank disk is installed to. Follow or debug the install on the
VM's console, or with `journalctl -u vm-install` inside the installer. To
retry a failed install, run `wipefs -a <disk>` there and reboot.

## Changing a VM

Edit the declaration and rebuild: the VM is redefined with the same UUID, and
the change applies at its next boot. This replaces edits made in virt-manager;
set `applyChanges = false` to keep those instead.

Disks are never deleted, formatted or resized. A new extra disk is created, a
removed one is detached and its file kept. Removing a VM from the config leaves
it in libvirt; delete it with `virsh undefine --nvram <name>`.

## Test

```sh
nix flake check
```

Runs the module in VMs, which create VMs and boot NixOS ones. The disk options
are tested on NixOS and Windows VMs, with and without `virtio`; the Windows
ones have no system installed, so they are only checked from the host. It needs
nested virtualisation.

It does not cover installing from the ISO. Not yet tried at all: passing through
a real PCI or USB device, bridge cards, traffic between VMs on a segment, and a
complete Windows installation (Windows 11 setup does start with secure boot and
TPM 2.0, and sees a `virtio` disk).

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE)
