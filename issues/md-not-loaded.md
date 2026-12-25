# MD RAID fails when no array exists yet

**disk-nix bug.**

## Condition

- `mdRaids` with `operation = "create"`
- nothing has loaded the `md_mod` kernel module, as on a host with no array

## What happens

`disk-nix-plan.service` fails at its first, read-only command:

```
cat: /proc/mdstat: No such file or directory
```

## Replicate

```sh
nix build -L ./issues#checks.x86_64-linux.md-not-loaded
```

## Workaround

```nix
boot.kernelModules = [ "md_mod" ];
```
