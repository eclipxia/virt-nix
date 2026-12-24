# Runs inside the NixOS installer ISO of a VM that has `flake` set. The lines
# setting `flake` and `host` are put above this by the hypervisor.
set -euo pipefail
export NIX_CONFIG="experimental-features = nix-command flakes"

# Only ever touch a completely blank disk.
mapfile -t disks < <(lsblk -dnpo NAME,TYPE,RM | awk '$2 == "disk" && $3 == 0 && $1 !~ /zram/ { print $1 }')
[ "${#disks[@]}" = 1 ] || { echo "vm-install: expected one disk, found: ${disks[*]}"; exit 1; }
disk=${disks[0]}
if [ -n "$(wipefs -n "$disk")" ]; then
  echo "vm-install: $disk is not blank, leaving it alone (wipefs -a $disk to reinstall)"
  exit 1
fi

# Wait for the network, and fail before partitioning if the host does not exist.
system="$flake#nixosConfigurations.\"$host\".config"
for try in $(seq 30); do
  layout=$(nix eval --raw --no-write-lock-file "$system" --apply 'c:
    if c.services.disk-nix.enable or false then "disk-nix"
    else if (c.disko.devices.disk or { }) != { } then "disko"
    else "labels"') && break
  [ "$try" != 30 ] || exit 1
  sleep 10
done
echo "vm-install: partitioning $disk ($layout)"

build() { nix build --no-write-lock-file --no-link --print-out-paths "$system.$1"; }

case $layout in
disko)
  script=$(build system.build.diskoScript)
  "$script"
  ;;
disk-nix)
  # The host's own spec, run with its disk-nix and tools.
  tools=$(build system.path)
  spec=$(build 'environment.etc."disk-nix/spec.json".source')
  PATH=$tools/bin:$tools/sbin:$PATH disk-nix apply --spec "$spec" --execute
  udevadm settle
  # disk-nix apply does not mount: mount what the host declares, parents first.
  mounts=$(nix eval --raw --no-write-lock-file "$system.fileSystems" --apply 'fs:
    builtins.concatStringsSep "" (map
      (m: "${fs.${m}.device}\t${m}\t${fs.${m}.fsType}\t${builtins.concatStringsSep "," fs.${m}.options}\n")
      (builtins.filter
        (m: let d = toString fs.${m}.device; in builtins.substring 0 5 d == "/dev/" || fs.${m}.fsType == "zfs")
        (builtins.attrNames fs)))')
  while IFS=$'\t' read -r device mountpoint type options; do
    mkdir -p "/mnt$mountpoint"
    mount -t "$type" -o "$options" "$device" "/mnt$mountpoint"
  done <<<"$mounts"
  ;;
labels)
  # A 1 GiB ESP labelled ESP and an ext4 root labelled nixos.
  printf 'label: gpt\nsize=1GiB, type=U\ntype=L\n' | sfdisk "$disk"
  udevadm settle
  part() { lsblk -lnpo NAME,TYPE "$disk" | awk '$2 == "part" { print $1 }' | sed -n "$1p"; }
  mkfs.fat -F 32 -n ESP "$(part 1)"
  mkfs.ext4 -q -L nixos "$(part 2)"
  udevadm settle
  mount -t ext4 "$(part 2)" /mnt
  mkdir -p /mnt/boot
  mount -t vfat -o umask=0077 "$(part 1)" /mnt/boot
  ;;
esac

nixos-install --no-write-lock-file --no-root-passwd --flake "$flake#$host"
echo "vm-install: done, rebooting"
systemctl reboot
