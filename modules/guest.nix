# Imported by a NixOS VM's own config: sets the static addresses of its cards.
# NAT addresses need nothing here, the hypervisor hands them out over DHCP.
{ config, lib, ... }:
let
  interfaces = import ./interfaces.nix { inherit lib; };
  static = lib.filter (card: card.value.type != "nat" && card.value.ip != null) (
    lib.imap0 lib.nameValuePair config.virt-nix.guest.interfaces
  );
in
{
  imports = [ ./disk-nix.nix ];

  options.virt-nix.guest.interfaces = interfaces.option;

  config.networking.networkmanager.enable = lib.mkIf (static != [ ]) true;
  config.networking.networkmanager.ensureProfiles.profiles = lib.listToAttrs (
    map (
      { name, value }:
      lib.nameValuePair "static-${toString name}" {
        connection = {
          id = "static-${toString name}";
          type = "ethernet";
          autoconnect-priority = 10;
        };
        ethernet.mac-address = interfaces.mac config.networking.hostName name;
        ipv4 = {
          method = "manual";
          address1 = value.ip + lib.optionalString (value.gateway != null) ",${value.gateway}";
        }
        // lib.optionalAttrs (value.dns != [ ]) { dns = lib.concatStringsSep ";" value.dns + ";"; };
      }
    ) static
  );
}
