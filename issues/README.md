# disk-nix issues

Found while testing [disk-nix](https://github.com/hermetic-foundation/disk-nix)
through its NixOS module with `mode = "boot"`.

| Document | Whose problem | Effect | Status |
| --- | --- | --- | --- |
| [service-path.md](service-path.md) | disk-nix bug | `execute = true` never runs | Open, not reported upstream; has a workaround |
| [luks-passphrase.md](luks-passphrase.md) | disk-nix limitation | LUKS devices are not created | Open; format by hand |
| [raid1-prompt.md](raid1-prompt.md) | disk-nix bug | RAID1 arrays are not created | Open; create by hand |
| [md-not-loaded.md](md-not-loaded.md) | disk-nix bug | RAID fails on a host with no array | Open; has a workaround |
| [volume-group-devices.md](volume-group-devices.md) | disk-nix bug or undocumented | `devices` list is ignored | Open; has a workaround |
| [changes-refused.md](changes-refused.md) | disk-nix behaviour, possibly intended | New declarations are not applied | Open; change the disk by hand |
| [swap-without-nofail.md](swap-without-nofail.md) | Not a bug: normal NixOS behaviour | Slow first boot | Has a workaround |

Seen with disk-nix `bfedc85cb3d2af8bc8ab3765bf108e051a33c3d5` and nixpkgs
`23bf3288d87fd6d46b0f2ef6e7050b770839f5d6`, pinned in `flake.lock`, on
x86_64-linux.

## Reproducing

[flake.nix](flake.nix) has one VM test per case. They use blank virtual disks
and never touch yours. A check **passes when the behaviour is seen**.

```sh
nix flake check -L ./issues                                  # all of them
nix build -L ./issues#checks.x86_64-linux.service-path       # one
```

To see whether a newer disk-nix still does it:

```sh
nix flake update disk-nix --flake ./issues
```
