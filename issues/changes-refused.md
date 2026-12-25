# Changes to a disk that is already set up are refused

**disk-nix behaviour**, possibly intended: with `probeCurrent`, it does not run
a plan that is partly done. Its documentation says to make later changes with
separate, non-destructive declarations.

## Condition

- `apply.execute = true` and `apply.probeCurrent = true` (virt-nix's modules set
  the second)
- the disk has been set up once
- you then add to the declaration, leaving the finished `create` and `format`
  operations in it

## What happens

`disk-nix-plan.service` fails and the new part is not created:

```
execute refused: current topology comparison reported N partially suppressed
reconciliation group(s)
```

The existing disk is left alone.

## Replicate

```sh
nix build -L ./issues#checks.x86_64-linux.changes-refused
```

The test sets up one disk, then adds a filesystem on a second blank one.

## Workaround

Make the change by hand. A declaration holding only the new, non-destructive
operations may also work; that has not been tried here.
