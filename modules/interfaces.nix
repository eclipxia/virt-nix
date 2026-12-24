# The network cards of a VM, as used by the hypervisor (host.nix) and by a
# NixOS guest (guest.nix).
{ lib }:
let
  inherit (lib) mkOption types;
in
{
  option = mkOption {
    default = [ { } ];
    example = [
      { ip = "192.168.122.10/24"; }
      {
        type = "segment";
        name = "lab";
        ip = "10.10.0.1/24";
      }
    ];
    description = "Network cards, one per entry. [ ] means no network.";
    type = types.listOf (
      types.submodule (
        { config, ... }:
        {
          options = {
            type = mkOption {
              type = types.enum [
                "nat"
                "bridge"
                "segment"
              ];
              default = "nat";
              description = ''
                nat: behind the host, on a libvirt network.
                bridge: on your real LAN, through a bridge the host already has.
                segment: a LAN shared only by the VMs that name it, with no
                host address, internet or DHCP.
              '';
            };
            name = mkOption {
              type = types.str;
              default = if config.type == "nat" then "default" else "";
              defaultText = "\"default\" for nat";
              description = "The libvirt network (nat), host bridge (bridge) or segment name.";
            };
            ip = mkOption {
              type = types.nullOr (types.strMatching "[0-9.]+/[0-9]+");
              default = null;
              example = "192.168.122.10/24";
              description = "Static IPv4 address with prefix length. null uses DHCP.";
            };
            gateway = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = "Default gateway for a static bridge or segment address (NixOS guests).";
            };
            dns = mkOption {
              type = types.listOf types.str;
              default = [ ];
              description = "DNS servers for a static bridge or segment address (NixOS guests).";
            };
          };
        }
      )
    );
  };

  # A stable MAC address for card number `index` of the VM `vm`.
  mac =
    vm: index:
    let
      hash = builtins.hashString "sha256" "${vm}-${toString index}";
      byte = n: builtins.substring (2 * n) 2 hash;
    in
    "52:54:00:${byte 0}:${byte 1}:${byte 2}";
}
