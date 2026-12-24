# Development shell: `devenv shell`, or automatically with direnv.
{ pkgs, ... }:
{
  packages = with pkgs; [
    git
    nil
    nixfmt-tree
    statix
    deadnix
    shellcheck
  ];

  scripts = {
    fmt.exec = "nix fmt";
    lint.exec = ''
      set -e
      statix check .
      deadnix --fail --exclude .devenv .direnv
      shellcheck --shell=bash -e SC2154,SC2016 modules/install.sh
    '';
    vm-test.exec = "nix flake check -L";
  };

  enterShell = ''
    echo "virt-nix: fmt, lint, vm-test"
  '';
}
