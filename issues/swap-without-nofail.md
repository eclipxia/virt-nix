# The first boot waits for a swap partition that does not exist yet

**Not a bug.** A swap device in NixOS without `nofail` is always waited for. It
only shows here because disk-nix creates the partition during that same boot.

## Condition

- `apply.mode = "boot"` on a blank disk
- a swap declared in `services.disk-nix.swaps`

The module turns it into a `swapDevices` entry with no `nofail`, and its `swaps`
options have no way to add one. Its service runs after `local-fs.target`, after
systemd has already started waiting.

## What happens

```
Timed out waiting for device /dev/vdb1.
```

The boot continues after the device timeout (90 seconds by default in systemd).
The next boot is normal. In a NixOS test VM the timeout is longer than the test
waits for its shell, so the test hangs.

Filesystems declared in disk-nix need `options = [ "nofail" ];` for the same
reason, and there you can set it.

## Replicate

```sh
nix build -L ./issues#checks.x86_64-linux.swap-without-nofail
```

The test shortens the timeout to 45 seconds.

## Workaround

Replace the generated list in your own config:

```nix
swapDevices = lib.mkForce [
  {
    device = "/dev/vdb1"; # your swap partition
    options = [ "nofail" ];
  }
];
```

`mkForce` drops every other `swapDevices` entry, so list them all. The test in
`tests/disk-nix` does the equivalent for its VM, and swap is on from the second
boot.

## Possible improvement

disk-nix could offer mount options on its swaps, or add `nofail` in `boot` mode.
