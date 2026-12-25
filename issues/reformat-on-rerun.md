# A second run reformats partitions that are not in use

**Fixed** for any system that imports a virt-nix module; see [Fix](#fix).

**Mostly our configuration**: we left one-time format operations in a setup that
runs on every boot, and did not set `probeCurrent`. disk-nix's documentation
says install specs create the initial layout and later changes should use
non-destructive ones.

## Condition

All of these:

- `apply.mode = "boot"` and `apply.execute = true`, so the plan runs every boot
- `apply.allowDestructive` and `apply.allowFormat` are true
- the spec still has `create` and `format` operations, with
  `preserveData = false`
- `apply.probeCurrent` is `false`, **the default**
- the partitions are not in use when the service runs

## What happens

`mkfs` and `mkswap` run again. Every filesystem gets a new UUID and its files are
gone.

While the partitions are mounted, the run fails at its first command instead,
`parted -s <disk> mklabel gpt`, with `Partition(s) on <disk> are being used`. So
a healthy system shows only a failed unit. That protection is gone if nothing on
the disk ends up mounted or swapped on, such as when `nofail` mounts fail.

## Replicate

```sh
nix build -L ./issues#checks.x86_64-linux.reformat-on-rerun
```

The test sets the disk up, writes a file, unmounts, restarts
`disk-nix-plan.service`, and finds new UUIDs and no file.

## Fix

Nothing extra to do on a system that imports `virt-nix.nixosModules.default` or
`.guest`: they include it, and it does nothing without disk-nix. A system that
imports neither can take it alone, as `virt-nix.nixosModules.disk-nix`. To have
disk-nix run on every boot again, set `virt-nix.diskNixRunOnce = false`.

With `execute` on, it:

- runs the plan until it has succeeded once, then skips it, so later boots
  neither reformat nor show a failed unit.
- turns `probeCurrent` on, for the runs that do happen.

**Changing the declaration does not apply the change.** The plan runs again, but
disk-nix refuses all of it because part of it is already done. In a test VM,
adding a filesystem on a new blank disk left that disk unformatted and the unit
failed; the existing disk was untouched. Make later changes by hand, or with a
declaration that holds only non-destructive operations (not tried here).

`nix flake check ./tests/disk-nix` covers it. It does not work around
[service-path.md](service-path.md), which `execute` also needs.

A system installed by virt-nix's ISO installer has no record of that first run,
so with `execute` on, `probeCurrent` refuses the plan at each boot and the unit
shows as failed. Nothing is changed. Leave `execute` off there.

Without the module, `probeCurrent` alone keeps the data:

```nix
services.disk-nix.apply.probeCurrent = true;
```

disk-nix then refuses the whole run, and the unit fails on every later boot:

```
execute refused: current topology comparison reported 3 partially suppressed
reconciliation group(s)
```

```sh
nix build -L ./issues#checks.x86_64-linux.probe-current
```

## What disk-nix could do

`probeCurrent` is off by default, and the module documentation describes it as
adding the comparison to the validation report, not as what stops a reformat.
Turning it on by default with `execute`, or warning about this in the docs,
would have prevented it.

## Does it affect virt-nix?

Not its installer: it runs `disk-nix apply` once, on a disk it has checked is
blank. It matters if the installed system keeps `execute = true`.
