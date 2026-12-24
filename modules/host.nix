# libvirt/QEMU virtual machines, declared in the config.
#   virt-nix.enable = true;
#   virt-nix.vms.windows = { iso = "/path/to.iso"; };
#
# A rebuild creates the VMs that do not exist yet, powered off; start them from
# virt-manager. Existing VMs and disks are never changed or deleted, so edit
# those in virt-manager (or `virsh undefine --nvram <name>` and rebuild to
# recreate one; its disk is kept).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.virt-nix;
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
        "--boot=firmware=efi,firmware.feature0.name=secure-boot,firmware.feature0.enabled=${lib.boolToYesNo vm.secureBoot}"
        "--tpm=default"
        "--disk=path=${disk},format=qcow2,boot.order=1"
        "--graphics=spice"
        # Only describe the VM, booting the disk first; `virsh define` adds it.
        "--import"
        "--print-xml"
      ]
      ++ (
        if vm.interfaces == [ ] then
          [ "--network=none" ]
        else
          lib.imap0 (i: card: "--network=${networkArg card},mac=${interfaces.mac name i}") vm.interfaces
      )
      # The empty disk is not bootable, so the first boot falls through to this.
      ++ lib.optional (vm.iso != null) "--disk=path=${vm.iso},device=cdrom,boot.order=2";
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
        if ! virsh dominfo ${escapeShellArg name} >/dev/null 2>&1; then
          mkdir -p ${escapeShellArg (dirOf disk)}
          if [ ! -e ${escapeShellArg disk} ]; then
            ${createDisk}
          fi
          extra=()
          ${lib.optionalString (vm.flake != null) ''
            smbios=
            ${installerArgs name vm}
            extra+=("--qemu-commandline=$smbios")
          ''}
          xml=$(mktemp)
          trap 'rm -f "$xml"' EXIT
          virt-install ${lib.escapeShellArgs args} "''${extra[@]}" >"$xml"
          virsh define "$xml"
        fi
        virsh autostart ${lib.optionalString (!vm.autostart) "--disable"} ${escapeShellArg name}
      '';
    };
in
{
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
          { name, ... }:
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
                  credentials. Its host lays out /dev/sda with disko or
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
              os = mkOption {
                type = types.str;
                default = "detect=on,require=off";
                example = "win11";
                description = "virt-install --osinfo value; see `virt-install --osinfo list`.";
              };
              secureBoot = mkOption {
                type = types.bool;
                default = false;
                description = "UEFI secure boot. Windows 11 wants it; many Linux ISOs do not boot with it.";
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
    };
    virtualisation.spiceUSBRedirection.enable = true; # pass USB devices to a VM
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
