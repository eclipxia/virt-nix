# A volume group declared with `devices` is not created

**disk-nix bug or undocumented option.**

## Condition

- `volumeGroups.<name>` with `operation = "create"` and
  `devices = [ "/dev/vdb" ]`

## What happens

`disk-nix-plan.service` fails and nothing is created:

```
execute refused: every planned command must be ready before mutating storage
```

The planned command is `vgcreate vg0 '<physical-volume>'`: the `devices` list is
not used.

## Replicate

```sh
nix build -L ./issues#checks.x86_64-linux.volume-group-devices
```

## Workaround

Name the physical volume with `device` instead:

```nix
volumeGroups.vg0 = {
  operation = "create";
  device = "/dev/vdb";
};
```

Only one physical volume has been tried this way.
