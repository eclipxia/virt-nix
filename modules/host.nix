# libvirt/QEMU virtual machines, declared in the config.
#   virt-nix.enable = true;
#   virt-nix.vms.windows = { iso = "/path/to.iso"; };
#
# A rebuild creates the VMs that do not exist yet, powered off; start them from
# virt-manager. When a VM's declaration changes, it is redefined with the same
# UUID, taking effect at its next boot. VMs and disks are never deleted.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.virt-nix;
  # Definitions outlive store paths, so they point here instead.
  etc = "/etc/virt-nix";
  allVms = lib.attrValues cfg.vms;
  hasShares = lib.any (vm: vm.shares != { }) allVms;
  inherit (lib) mkOption types escapeShellArg;
  interfaces = import ./interfaces.nix { inherit lib; };

  # Every card of every VM, with its MAC address.
  cards = lib.concatLists (
    lib.mapAttrsToList (
      vm: value:
      lib.imap0 (
        i: card:
        card
        // {
          inherit vm;
          mac = interfaces.mac vm i;
        }
      ) value.interfaces
    ) cfg.vms
  );
  natCards = lib.filter (card: card.type == "nat") cards;
  natNetworks = lib.unique ([ "default" ] ++ map (card: card.name) natCards);
  segments = lib.unique (map (card: card.name) (lib.filter (card: card.type == "segment") cards));

  networkArg =
    card:
    {
      nat = "network=${card.name}";
      bridge = "bridge=${card.name}";
      segment = "network=segment-${card.name}";
    }
    .${card.type};

  # A segment is a libvirt network with no address, routing or DHCP.
  defineSegment =
    name:
    let
      network = "segment-${name}";
      xml = pkgs.writeText "${network}.xml" ''
        <network>
          <name>${network}</name>
          <bridge stp="on" delay="0"/>
        </network>
      '';
    in
    ''
      virsh net-info ${escapeShellArg network} >/dev/null 2>&1 || virsh net-define ${xml}
      virsh net-autostart ${escapeShellArg network}
      virsh net-list --name | grep -qxF ${escapeShellArg network} || virsh net-start ${escapeShellArg network}
    '';

  # A static NAT address is a DHCP reservation, so it works with any guest OS.
  # The old one is dropped first, so changing or removing `ip` applies.
  reserveAddress =
    card:
    let
      update = "virsh net-update ${escapeShellArg card.name}";
      host = ip: escapeShellArg "<host mac='${card.mac}'${ip}/>";
    in
    ''
      ${update} delete ip-dhcp-host ${host ""} --live --config 2>/dev/null || true
    ''
    + lib.optionalString (card.ip != null) ''
      ${update} add-last ip-dhcp-host ${host " ip='${lib.head (lib.splitString "/" card.ip)}'"} --live --config
    '';

  # Handed to the installer ISO as systemd credentials in the VM's SMBIOS data:
  # a service, what starts it, and the script it runs. See install.sh.
  installerCredentials =
    name: vm:
    let
      ref = lib.splitString "#" vm.flake;
    in
    {
      "vm-install.script" = pkgs.writeText "vm-install-${name}.sh" ''
        flake=${escapeShellArg (lib.head ref)}
        host=${escapeShellArg (lib.last ref)}
        ${builtins.readFile ./install.sh}
      '';
      "systemd.extra-unit.vm-install.service" = pkgs.writeText "vm-install.service" ''
        [Unit]
        Description=Install NixOS from a flake
        # The installed system sees the credentials too.
        ConditionPathExists=/iso/nix-store.squashfs
        Wants=network-online.target
        After=network-online.target

        [Service]
        Type=oneshot
        TimeoutStartSec=infinity
        LoadCredential=vm-install.script
        Environment=PATH=/run/wrappers/bin:/run/current-system/sw/bin
        ExecStart=/run/current-system/sw/bin/bash %d/vm-install.script
        StandardOutput=journal+console
        StandardError=journal+console
      '';
      "systemd.unit-dropin.multi-user.target" = pkgs.writeText "vm-install-wants.conf" ''
        [Unit]
        Wants=vm-install.service
      '';
    };

  installerArgs =
    name: vm:
    lib.concatStrings (
      lib.mapAttrsToList (credential: file: ''
        smbios+=" -smbios type=11,value=io.systemd.credential.binary:${credential}=$(base64 -w0 ${file})"
      '') (installerCredentials name vm)
    );

  vmService =
    name: vm:
    let
      disk = vm.diskPath;
      bus = lib.optionalString vm.virtio ",bus=virtio";
      extraDisks = lib.imap1 (
        i: extra:
        extra
        // {
          path = if extra.path != null then extra.path else "${dirOf disk}/${name}-${toString i}.qcow2";
        }
      ) vm.extraDisks;
      stateFile = "/var/lib/virt-nix/${name}";

      # The disk of a NixOS guest is copied from an image of its flake host.
      guest = cfg.nixosConfigurations.${vm.nixos}.config;
      createDisk =
        if vm.nixos == null then
          "qemu-img create -f qcow2 ${escapeShellArg disk} ${toString vm.disk}G"
        else
          ''
            qemu-img convert -O qcow2 ${guest.system.build.image}/${guest.image.filePath} ${escapeShellArg "${disk}.tmp"}
            qemu-img resize ${escapeShellArg "${disk}.tmp"} ${toString vm.disk}G
            mv ${escapeShellArg "${disk}.tmp"} ${escapeShellArg disk}
          '';
      args = [
        "--connect=qemu:///system"
        "--name=${name}"
        "--memory=${toString vm.memory}"
        "--vcpus=${toString vm.cpus}"
        "--osinfo=${vm.os}"
        "--machine=q35"
        "--tpm=default"
        # The serial is how install.sh finds this disk among several.
        "--disk=path=${disk},format=qcow2,boot.order=1,serial=virtnixroot${bus}"
        "--graphics=spice"
        # Only describe the VM, booting the disk first; `virsh define` adds it.
        "--import"
        "--print-xml"
      ]
      ++ (
        if vm.interfaces == [ ] then
          [ "--network=none" ]
        else
          lib.imap0 (
            i: card:
            "--network=${networkArg card},mac=${interfaces.mac name i}"
            + lib.optionalString vm.virtio ",model=virtio"
          ) vm.interfaces
      )
      ++ (
        if vm.secureBoot then
          [
            # Firmware with Microsoft's keys enrolled, so secure boot is enforced.
            "--boot=loader=${etc}/OVMF_CODE.fd,loader.readonly=yes,loader.type=pflash,loader.secure=yes,nvram.template=${etc}/OVMF_VARS.fd"
            "--features=smm.state=on"
          ]
        else
          [ "--boot=firmware=efi,firmware.feature0.name=secure-boot,firmware.feature0.enabled=no" ]
      )
      ++ map (extra: "--disk=path=${extra.path},format=qcow2${bus}") extraDisks
      ++ lib.optional vm.virtioDrivers "--disk=path=${etc}/virtio-win.iso,device=cdrom"
      ++ lib.mapAttrsToList (
        tag: source:
        "--filesystem=source=${source},target=${tag},driver.type=virtiofs,binary.path=/run/current-system/sw/bin/virtiofsd"
      ) vm.shares
      # virtiofs needs the guest's memory to be shared with its daemon.
      ++ lib.optional (vm.shares != { }) "--memorybacking=source.type=memfd,access.mode=shared"
      ++ map (device: "--hostdev=${device}") vm.hostDevices
      # The empty disk is not bootable, so the first boot falls through to this.
      ++ lib.optional (vm.iso != null) "--disk=path=${vm.iso},device=cdrom,boot.order=2"
      # Last, so they can override anything above.
      ++ vm.extraArgs;
    in
    lib.nameValuePair "libvirt-vm-${name}" {
      description = "Declare the ${name} virtual machine";
      wantedBy = [ "multi-user.target" ];
      requires = [ "libvirtd.service" ];
      after = [
        "libvirtd.service"
        "libvirt-networks.service"
      ];
      path = [
        config.virtualisation.libvirtd.package
        config.virtualisation.libvirtd.qemu.package
        pkgs.virt-manager # virt-install
      ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        export LIBVIRT_DEFAULT_URI=qemu:///system
        args=(${lib.escapeShellArgs args})
        ${lib.optionalString (vm.flake != null) ''
          smbios=
          ${installerArgs name vm}
          args+=("--qemu-commandline=$smbios")
        ''}
        xml=$(mktemp)
        trap 'rm -f "$xml"' EXIT
        hash=$(printf '%s\n' "''${args[@]}" | sha256sum)

        # Missing disks are created; existing files are never touched.
        define() {
          mkdir -p ${escapeShellArg (dirOf disk)}
          if [ ! -e ${escapeShellArg disk} ]; then
            ${createDisk}
          fi
          ${lib.concatMapStrings (extra: ''
            mkdir -p ${escapeShellArg (dirOf extra.path)}
            [ -e ${escapeShellArg extra.path} ] ||
              qemu-img create -f qcow2 ${escapeShellArg extra.path} ${toString extra.size}G
          '') extraDisks}
          ${lib.concatMapStrings (source: ''
            mkdir -p ${escapeShellArg source}
          '') (lib.attrValues vm.shares)}
          virt-install "''${args[@]}" "$@" >"$xml"
          # Redefining must keep the UUID, which TPM state is filed under.
          if [ -n "''${uuid:-}" ]; then
            sed -i "s|<uuid>.*</uuid>|<uuid>$uuid</uuid>|" "$xml"
          fi
          virsh define "$xml"
          mkdir -p /var/lib/virt-nix
          echo "$hash" >${escapeShellArg stateFile}
        }

        if ! virsh dominfo ${escapeShellArg name} >/dev/null 2>&1; then
          define
        ${lib.optionalString vm.applyChanges ''
          elif [ ! -e ${escapeShellArg stateFile} ]; then
            # Made before changes were tracked: take it as it is.
            mkdir -p /var/lib/virt-nix
            echo "$hash" >${escapeShellArg stateFile}
          elif [ "$(cat ${escapeShellArg stateFile})" != "$hash" ]; then
            uuid=$(virsh domuuid ${escapeShellArg name})
            define --check=all=off
        ''}
        fi
        virsh autostart ${lib.optionalString (!vm.autostart) "--disable"} ${escapeShellArg name}
      '';
    };
in
{
  imports = [ ./disk-nix.nix ];

  options.virt-nix = {
    enable = lib.mkEnableOption "libvirt/QEMU virtual machines and virt-manager";

    nixosConfigurations = mkOption {
      type = types.attrsOf types.raw;
      default = { };
      example = lib.literalExpression "self.nixosConfigurations";
      description = "The NixOS systems a VM's `nixos` option can name.";
    };

    vms = mkOption {
      default = { };
      description = "Virtual machines to create, by name.";
      type = types.attrsOf (
        types.submodule (
          { name, config, ... }:
          {
            options = {
              memory = mkOption {
                type = types.ints.positive;
                default = 4096;
                description = "Memory in MiB.";
              };
              cpus = mkOption {
                type = types.ints.positive;
                default = 4;
                description = "Virtual CPUs.";
              };
              disk = mkOption {
                type = types.ints.positive;
                default = 64;
                description = "Disk size in GiB. The file grows as it is used.";
              };
              iso = mkOption {
                type = types.nullOr types.str;
                default = null;
                description = "Install ISO, as a string so it is not copied into the Nix store.";
              };
              nixos = mkOption {
                type = types.nullOr types.str;
                default = null;
                example = "web";
                description = ''
                  Name of a system in `virt-nix.nixosConfigurations` to install
                  on the disk. It must import nixpkgs' disk-image.nix.
                '';
              };
              flake = mkOption {
                type = types.nullOr (types.strMatching "[^#]+#[^#]+");
                default = null;
                example = "github:owner/repo#host";
                description = ''
                  With a NixOS `iso`: install this flake host on the first start,
                  without any typing. The flake must be fetchable without
                  credentials. Its host lays out /dev/sda (/dev/vda with
                  `virtio`) with disko or
                  disk-nix, or else mounts / and /boot by the labels nixos and
                  ESP. disk-nix is built inside the installer, so give such a VM
                  8192 MiB of memory. Only a blank disk is installed to.
                '';
              };
              diskPath = mkOption {
                type = types.strMatching "/.+";
                default = "/var/lib/libvirt/images/${name}.qcow2";
                description = "Where the disk file is created. An existing file is used as it is.";
              };
              interfaces = interfaces.option;
              extraDisks = mkOption {
                default = [ ];
                example = [ { size = 500; } ];
                description = "Further disks. Removing one detaches it and keeps its file.";
                type = types.listOf (
                  types.submodule {
                    options = {
                      size = mkOption {
                        type = types.ints.positive;
                        description = "Size in GiB, used when the file is created.";
                      };
                      path = mkOption {
                        type = types.nullOr (types.strMatching "/.+");
                        default = null;
                        description = "Disk file. null is <name>-<n>.qcow2 next to diskPath.";
                      };
                    };
                  }
                );
              };
              shares = mkOption {
                type = types.attrsOf (types.strMatching "/.+");
                default = { };
                example.music = "/home/me/Music";
                description = ''
                  Host folders shared with the guest over virtiofs, by tag. Mount
                  one in Linux with `mount -t virtiofs <tag> <dir>`.
                '';
              };
              hostDevices = mkOption {
                type = types.listOf types.str;
                default = [ ];
                example = [
                  "0000:01:00.0"
                  "046d:c52b"
                ];
                description = ''
                  PCI addresses or USB vendor:product ids handed to the VM. PCI
                  passthrough needs the IOMMU enabled on the host.
                '';
              };
              virtio = mkOption {
                type = types.bool;
                default = false;
                description = ''
                  Paravirtual disks and network cards, which are faster. Windows
                  needs drivers for them; see virtioDrivers.
                '';
              };
              virtioDrivers = mkOption {
                type = types.bool;
                default = config.virtio && lib.hasPrefix "win" config.os;
                defaultText = "virtio, for a Windows os";
                description = "Attach the VirtIO driver disc for Windows.";
              };
              extraArgs = mkOption {
                type = types.listOf types.str;
                default = [ ];
                example = [
                  "--sound=none"
                  "--xml=./devices/video/model/@type=virtio"
                ];
                description = ''
                  Further virt-install arguments, for anything without an option.
                  `--xml` edits the generated XML.
                '';
              };
              applyChanges = mkOption {
                type = types.bool;
                default = true;
                description = ''
                  Redefine the VM when its declaration changes, replacing edits
                  made in virt-manager. false only ever creates it.
                '';
              };
              os = mkOption {
                type = types.str;
                default = "detect=on,require=off";
                example = "win11";
                description = "virt-install --osinfo value; see `virt-install --osinfo list`.";
              };
              secureBoot = mkOption {
                type = types.bool;
                default = false;
                description = ''
                  UEFI secure boot with Microsoft's keys. Windows 11 wants it;
                  many Linux ISOs do not boot with it. Changing it on an existing
                  VM also needs its NVRAM reset (`virsh start --reset-nvram`).
                '';
              };
              autostart = mkOption {
                type = types.bool;
                default = false;
                description = "Start the VM when the host boots.";
              };
            };
          }
        )
      );
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = lib.concatLists (
      lib.mapAttrsToList (name: vm: [
        {
          assertion = vm.nixos == null || vm.iso == null;
          message = "virt-nix.vms.${name}: set nixos or iso, not both.";
        }
        {
          # guest.nix derives the MAC addresses from the host name.
          assertion = vm.nixos == null || vm.nixos == name;
          message = "virt-nix.vms.${name}: nixos must be \"${name}\", the VM's own name.";
        }
        {
          assertion = vm.flake == null || (vm.iso != null && !vm.secureBoot && vm.interfaces != [ ]);
          message = "virt-nix.vms.${name}: flake needs a NixOS iso, a network card and secureBoot off.";
        }
        {
          assertion = lib.all (card: card.name != "") vm.interfaces;
          message = "virt-nix.vms.${name}: bridge and segment cards need a name.";
        }
        {
          assertion = vm.nixos != null || lib.all (card: card.type == "nat" || card.ip == null) vm.interfaces;
          message = "virt-nix.vms.${name}: a static bridge or segment ip needs a NixOS guest; set it inside other systems.";
        }
      ]) cfg.vms
    );

    virtualisation.libvirtd = {
      enable = true;
      qemu.swtpm.enable = true; # emulated TPM
      qemu.vhostUserPackages = lib.mkIf hasShares [ pkgs.virtiofsd ];
    };
    virtualisation.spiceUSBRedirection.enable = true; # pass USB devices to a VM
    environment.systemPackages = lib.mkIf hasShares [ pkgs.virtiofsd ];
    environment.etc = lib.mkMerge [
      (lib.mkIf (lib.any (vm: vm.secureBoot) allVms) {
        "virt-nix/OVMF_CODE.fd".source = "${pkgs.OVMFFull.fd}/FV/OVMF_CODE.ms.fd";
        "virt-nix/OVMF_VARS.fd".source = "${pkgs.OVMFFull.fd}/FV/OVMF_VARS.ms.fd";
      })
      (lib.mkIf (lib.any (vm: vm.virtioDrivers) allVms) {
        "virt-nix/virtio-win.iso".source = pkgs.virtio-win.src;
      })
    ];
    programs.virt-manager.enable = true;

    # DNS and DHCP for guests on libvirt's NAT network.
    networking.firewall.interfaces.virbr0.allowedUDPPorts = [
      53
      67
    ];

    systemd.services = {
      # The networks the VMs use. libvirt leaves "default" stopped.
      libvirt-networks = {
        description = "Set up libvirt networks and address reservations";
        wantedBy = [ "multi-user.target" ];
        requires = [ "libvirtd.service" ];
        after = [ "libvirtd.service" ];
        path = [
          config.virtualisation.libvirtd.package
          pkgs.gnugrep
        ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          export LIBVIRT_DEFAULT_URI=qemu:///system
          ${lib.concatMapStrings (network: ''
            virsh net-autostart ${escapeShellArg network}
            virsh net-list --name | grep -qxF ${escapeShellArg network} || virsh net-start ${escapeShellArg network}
          '') natNetworks}
          ${lib.concatMapStrings defineSegment segments}
          ${lib.concatMapStrings reserveAddress natCards}
        '';
      };
    }
    // lib.mapAttrs' vmService cfg.vms;
  };
}
