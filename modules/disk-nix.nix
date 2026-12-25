# Import next to disk-nix's own module when `apply.execute` is on. disk-nix
# otherwise runs its plan on every boot, which can reformat partitions that are
# not in use; see issues/reformat-on-rerun.md.
{
  config,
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
  config = lib.mkIf (cfg.enable && cfg.apply.execute) {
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
  };
}
