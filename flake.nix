{
  description = "Declarative libvirt virtual machines for NixOS";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      pkgs = nixpkgs.legacyPackages.x86_64-linux;
    in
    {
      nixosModules = {
        default = ./modules/host.nix; # on the machine that runs the VMs
        guest = ./modules/guest.nix; # in a NixOS VM with static addresses
        disk-nix = ./modules/disk-nix.nix; # in both of the above; alone for other hosts
      };

      checks.x86_64-linux = {
        default = import ./tests/vms.nix { inherit self nixpkgs pkgs; };
        disks = import ./tests/disks.nix { inherit self nixpkgs pkgs; };
      };

      formatter.x86_64-linux = pkgs.nixfmt-tree;
      devShells.x86_64-linux.default = import ./shell.nix { inherit pkgs; };
    };
}
