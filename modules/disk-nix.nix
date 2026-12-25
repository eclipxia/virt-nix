# Part of the host and guest modules; does nothing without disk-nix's own.
# disk-nix otherwise runs its plan on every boot when `apply.execute` is on,
# which can reformat partitions that are not in use; see
# issues/reformat-on-rerun.md.
{
  config,
  options,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.disk-nix;
  state = "virt-nix-disk-nix";
  # One marker per declaration. An edited one is tried again, but disk-nix refuses
  # a plan that is partly done, so this does not apply later changes.
  marker = "/var/lib/${state}/${
    builtins.hashString "sha256" (
      builtins.unsafeDiscardStringContext "${config.environment.etc."disk-nix/spec.json".source}"
    )
  }";
in
{
  options.virt-nix.diskNixRunOnce = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = ''
      With disk-nix's `apply.execute`, run its plan until it has succeeded once
      instead of on every boot.
    '';
  };

  config = lib.optionalAttrs (options.services ? disk-nix) (
    lib.mkIf (config.virt-nix.diskNixRunOnce && cfg.enable && cfg.apply.execute) {
      # Look at the disk before acting, for the runs that do happen.
      services.disk-nix.apply.probeCurrent = lib.mkDefault true;

      systemd.services.disk-nix-plan = {
        unitConfig.ConditionPathExists = "!${marker}";
        serviceConfig = {
          StateDirectory = state;
          # Only reached when the plan succeeded.
          ExecStartPost = "${pkgs.coreutils}/bin/touch ${marker}";
        };
      };
    }
  );
}
