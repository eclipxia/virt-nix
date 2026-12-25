# Development shell: `nix develop`, or automatically with direnv.
{
  pkgs ? import <nixpkgs> { },
}:
pkgs.mkShell {
  packages = with pkgs; [
    git
    nil
    nixfmt-tree
    statix
    deadnix
    shellcheck

    (writeShellScriptBin "fmt" "nix fmt")
    (writeShellScriptBin "lint" ''
      set -e
      statix check .
      deadnix --fail .
      shellcheck --shell=bash -e SC2154,SC2016 modules/install.sh
    '')
    (writeShellScriptBin "vm-test" "nix flake check -L")
    (writeShellScriptBin "disk-nix-test" "nix flake check -L ./tests/disk-nix")
  ];
}
