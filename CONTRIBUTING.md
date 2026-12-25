# Contributing

*[Français](CONTRIBUTING.fr.md)*

Issues and pull requests are welcome.

## Setup

You need Nix with flakes. `nix develop` opens the shell in `shell.nix`; with
[direnv](https://direnv.net), run `direnv allow` once instead.

| Command | Does |
| --- | --- |
| `fmt` | Formats the Nix files |
| `lint` | Runs statix, deadnix and shellcheck |
| `vm-test` | Runs `nix flake check` |
| `disk-nix-test` | Applies a disk-nix declaration to a blank disk in a VM |

The test runs the module in a VM that starts its own VM, so it needs an x86_64
Linux machine with nested virtualisation
(`cat /sys/module/kvm_{intel,amd}/parameters/nested`).

## Pull requests

- Branch from `main`: `feat/<name>`, `fix/<name>`, `docs/<name>`.
- Use [conventional commits](https://www.conventionalcommits.org), one change
  per commit. Pull requests are rebased, not squashed or merged.
- Run `fmt`, `lint` and `vm-test` first.
- Update `README.md` and `README.fr.md` when an option changes.

## Layout

| Path | Holds |
| --- | --- |
| `modules/host.nix` | Options and services on the machine running the VMs |
| `modules/guest.nix` | Static addresses inside a NixOS guest |
| `modules/disk-nix.nix` | Runs a disk-nix plan once, not every boot |
| `modules/interfaces.nix` | Network card options shared by both |
| `modules/install.sh` | The install run inside the NixOS ISO |
| `tests/vms.nix` | The VM test |
| `tests/disks.nix` | The VM test of the disk options |
| `tests/disk-nix/` | The disk-nix test, a flake of its own |
| `issues/` | Problems found with dependencies, with reproductions |

Neither test runs `install.sh`. If you change it, say in the pull request which
disk layouts you installed with it.

Two rules the module keeps: a rebuild never deletes a VM or deletes, formats or
resizes a disk, and the installer only writes to a blank disk.

## License

Contributions are licensed under the [MIT license](LICENSE).
