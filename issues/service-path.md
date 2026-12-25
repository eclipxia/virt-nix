# `execute = true` is refused: disk-nix is not on its service's PATH

**disk-nix bug.**

## Condition

- `services.disk-nix.apply.mode` is `boot` (or `activation` or `install`, which
  use the same service; only `boot` was run here)
- `services.disk-nix.apply.execute = true`
- `services.disk-nix.toolPackages` left at its default

## What happens

`disk-nix-plan.service` fails and nothing on the disk changes:

```
error: execute refused: required tool(s) are not available: disk-nix
```

## Cause

The plan's verification steps run `disk-nix inspect`. The service is given
`path = cfg.toolPackages`, and the default list in
`nix/modules/disk-nix/default.nix` does not include the disk-nix package. It is
in `environment.systemPackages`, which services do not see.

## Replicate

```sh
nix build -L ./issues#checks.x86_64-linux.service-path
```

By hand: enable the options above on any host with a spare blank disk, boot, and
read `journalctl -u disk-nix-plan`.

## Workaround

```nix
systemd.services.disk-nix-plan.path = [ config.services.disk-nix.package ];
```

## Suggested fix

Add `cfg.package` to the service's `path` in the module.
