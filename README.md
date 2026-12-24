# virt-nix

Declare libvirt/QEMU virtual machines in your NixOS config. A rebuild creates
the ones that do not exist yet, powered off.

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
| `secureBoot` | `false` | |
| `autostart` | `false` | |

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

## NixOS guests

### Copied onto the disk

The host builds an image of a NixOS system and copies it to the new disk.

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

The first start installs without any typing, using a stock NixOS ISO (24.11 or
newer). The flake must be fetchable without credentials and should create a
user you can log in as. Its disk layout for `/dev/sda` comes from, in order:

1. [disk-nix](https://github.com/hermetic-foundation/disk-nix), if enabled. Its
   `apply` policy must allow formatting, and `fileSystems` is what gets
   mounted. It is built inside the installer, so give the VM 8192 MiB.
2. [disko](https://github.com/nix-community/disko), if it declares a disk.
3. Otherwise a 1 GiB ESP labelled `ESP` and an ext4 root labelled `nixos`, which
   your `fileSystems` must use.

Only a completely blank disk is installed to.

## Changing a VM

Existing VMs are never changed or deleted. Edit them in virt-manager, or run
`virsh undefine --nvram <name>` and rebuild; the disk is kept. NAT addresses and
segment networks are applied on every rebuild.

## Test

```sh
nix flake check
```

Runs the module in a VM, which creates VMs and boots a NixOS one. It needs
nested virtualisation.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE)
