# Contributing

*[Français](CONTRIBUTING.fr.md)*

Issues and pull requests are welcome.

## Setup

You need Nix with flakes, and [devenv](https://devenv.sh). With
[direnv](https://direnv.net), run `direnv allow` once and the shell loads when
you enter the folder. Without it, run `devenv shell`.

| Command | Does |
| --- | --- |
| `fmt` | Formats the Nix files |
| `lint` | Runs statix, deadnix and shellcheck |
| `vm-test` | Runs `nix flake check` |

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
| `modules/interfaces.nix` | Network card options shared by both |
| `modules/install.sh` | The install run inside the NixOS ISO |
| `tests/vms.nix` | The VM test |

The test does not run an install from the ISO. If you change `install.sh`, say
in the pull request which disk layouts you tried.

Two rules the module keeps: a rebuild never deletes a VM or deletes, formats or
resizes a disk, and the installer only writes to a blank disk.

## License

Contributions are licensed under the [MIT license](LICENSE).
