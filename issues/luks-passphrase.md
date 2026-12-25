# LUKS devices cannot be created from a service

**disk-nix limitation.**

## Condition

- `luks.devices.<name>.operation = "create"`
- `apply.execute = true` in `boot` mode (the other service modes were not run)

## What happens

`disk-nix-plan.service` fails and the disk stays blank:

```
Command failed cryptsetup luksFormat /dev/vdb
stderr: Nothing to read on input.
```

disk-nix runs `cryptsetup luksFormat <device>` with no key file, so cryptsetup
asks for a passphrase and a service has no one to type it. The typed
`luks.devices` options have no key file setting. Setting `properties.keyFile`
is refused as an unsupported action.

## Replicate

```sh
nix build -L ./issues#checks.x86_64-linux.luks-passphrase
```

## Workaround

Format the device by hand, then declare it without `operation`.
