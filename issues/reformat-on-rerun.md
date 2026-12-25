# A second run reformats partitions that are not in use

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

## Avoiding it

Set `probeCurrent`:

```nix
services.disk-nix.apply.probeCurrent = true;
```

disk-nix then compares the spec with the disk and refuses the whole run:

```
execute refused: current topology comparison reported 3 partially suppressed
reconciliation group(s)
```

The data stays, but the unit fails on every later boot. Once the disk is set up,
`execute = false` avoids both.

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
