# RAID1 arrays cannot be created from a service

**disk-nix bug.**

## Condition

- `mdRaids."/dev/md0"` with `operation = "create"` and `level = "1"`
- `apply.execute = true` in `boot` mode
- the `md_mod` kernel module already loaded (see
  [md-not-loaded.md](md-not-loaded.md))

## What happens

`disk-nix-plan.service` fails and there is no array. disk-nix runs
`mdadm --create` without `--run`, so mdadm asks for confirmation:

```
mdadm: Note: this array has metadata at the start and
```

RAID0 does not ask, and is created.

## Replicate

```sh
nix build -L ./issues#checks.x86_64-linux.raid1-prompt
```

## Workaround

Create the array by hand.

## Suggested fix

Pass `--run` to `mdadm --create` once the apply policy has allowed it.
