# virt-nix

*[English](README.md)*

Déclarez des machines virtuelles libvirt/QEMU dans votre configuration NixOS.
Une reconstruction (`rebuild`) crée celles qui n'existent pas encore, éteintes.

Il faut un hôte NixOS x86_64 avec la virtualisation activée dans le
micrologiciel.

## Installation

```nix
# flake.nix
inputs.virt-nix = {
  url = "github:eclipxia/virt-nix";
  inputs.nixpkgs.follows = "nixpkgs";
};
```

```nix
# sur la machine qui exécute les VM
{ inputs, ... }:
{
  imports = [ inputs.virt-nix.nixosModules.default ];

  virt-nix = {
    enable = true;
    vms.windows = {
      iso = "/home/moi/Téléchargements/Win11.iso";
      os = "win11";
      secureBoot = true;
      memory = 8192; # Mio
      cpus = 8;
      disk = 128; # Gio
    };
  };

  users.users.moi.extraGroups = [ "libvirtd" ];
}
```

## Utilisation

Après une reconstruction, démarrez une VM depuis virt-manager, ou avec :

```sh
virsh -c qemu:///system start windows
```

Chaque VM est mise en place par un service `libvirt-vm-<nom>`, et les réseaux par
`libvirt-networks`. Si une VM manque ou n'a pas changé après une reconstruction,
regardez là :

```sh
journalctl -b -u libvirt-vm-windows -u libvirt-networks
```

## Options d'une VM

| Option | Valeur par défaut | |
| --- | --- | --- |
| `memory` | `4096` | Mio |
| `cpus` | `4` | |
| `disk` | `64` | Gio |
| `diskPath` | `/var/lib/libvirt/images/<nom>.qcow2` | Un fichier existant est utilisé tel quel |
| `iso` | `null` | ISO d'installation, sous forme de chaîne |
| `nixos` | `null` | Système NixOS à copier sur le disque |
| `flake` | `null` | Hôte d'un flake installé par l'ISO NixOS |
| `interfaces` | `[ { } ]` | Cartes réseau, voir plus bas |
| `os` | détecté | Valeur de `virt-install --osinfo` |
| `secureBoot` | `false` | Appliqué, avec les clés de Microsoft |
| `autostart` | `false` | |
| `extraDisks` | `[ ]` | Disques supplémentaires |
| `shares` | `{ }` | Dossiers de l'hôte partagés par virtiofs |
| `hostDevices` | `[ ]` | Périphériques PCI ou USB à transmettre |
| `virtio` | `false` | Disques et cartes réseau paravirtualisés |
| `virtioDrivers` | avec `virtio` sous Windows | Ajoute le disque de pilotes Windows |
| `extraArgs` | `[ ]` | Autres arguments de `virt-install` |
| `applyChanges` | `true` | Redéfinit la VM quand sa déclaration change |

## Disques, dossiers et périphériques

```nix
virt-nix.vms.media = {
  extraDisks = [
    { size = 500; } # media-1.qcow2, à côté du premier disque
    { size = 100; path = "/mnt/rapide/temp.qcow2"; }
  ];
  shares.musique = "/home/moi/Musique"; # dans l'invité : mount -t virtiofs musique /mnt
  hostDevices = [
    "0000:01:00.0" # PCI, par exemple une carte graphique
    "046d:c52b" # USB, par vendeur:produit
  ];
};
```

Les disques supplémentaires sans `path` sont numérotés selon leur place dans la
liste. Retirer ou déplacer un disque qui n'est pas le dernier donne son fichier
à une autre entrée : indiquez `path` si cela peut vous arriver.

La transmission PCI demande que l'IOMMU soit activé dans le micrologiciel et le
noyau, et l'hôte perd le périphérique pendant que la VM fonctionne.

## Windows 11

```nix
virt-nix.vms.windows = {
  iso = "/home/moi/Téléchargements/Win11.iso";
  os = "win11";
  secureBoot = true;
  virtio = true;
  memory = 8192;
};
```

Avec `virtio`, le programme d'installation de Windows n'affiche aucun disque
tant que vous n'avez pas choisi *Charger un pilote* puis `viostor\w11\amd64` sur
le disque de pilotes. Une fois Windows installé, lancez
`virtio-win-guest-tools.exe` depuis ce disque pour les pilotes réseau et
d'affichage. Laissez `virtio` désactivé pour éviter tout cela.

Changer `secureBoot` sur une VM qui existe déjà demande aussi de réinitialiser sa
NVRAM, une fois : `virsh -c qemu:///system start --reset-nvram <nom>`.

## Tout le reste

`extraArgs` est passé en dernier à `virt-install`. Son option `--xml` modifie
n'importe quelle partie du XML généré :

```nix
extraArgs = [ "--xml=./devices/video/model/@type=virtio" ];
```

## Réseau

Une entrée par carte.

```nix
interfaces = [
  { ip = "192.168.122.10/24"; } # NAT, adresse fixe
  { type = "bridge"; name = "br0"; } # votre réseau local ; l'hôte doit avoir br0
  { type = "segment"; name = "labo"; } # réseau privé entre VM
];
```

Sur une carte NAT, `ip` est une réservation DHCP, qui fonctionne donc avec
n'importe quel invité. Sur une carte `bridge` ou `segment`, elle est configurée
dans un invité NixOS (avec `gateway` et `dns`) ; dans les autres systèmes,
configurez-la à la main.

| Option de carte | Valeur par défaut | |
| --- | --- | --- |
| `type` | `"nat"` | `nat`, `bridge` ou `segment` |
| `name` | `"default"` en NAT | Réseau libvirt, pont de l'hôte ou segment ; obligatoire pour les deux derniers |
| `ip` | `null` (DHCP) | Adresse IPv4 fixe avec longueur de préfixe |
| `gateway` | `null` | Pour une adresse fixe dans un invité NixOS |
| `dns` | `[ ]` | De même |

`interfaces = [ ]` donne une VM sans réseau.

## Invités NixOS

### Copiés sur le disque

L'hôte construit une image d'un système NixOS et la copie sur le nouveau disque.
L'image fait partie de la construction de l'hôte : un changement de l'invité la
reconstruit, mais un disque qui existe déjà n'est pas remplacé. Mettez l'invité à
jour depuis l'intérieur avec `nixos-rebuild`. Prévoyez un utilisateur avec lequel
vous pouvez vous connecter.

```nix
# hôte
virt-nix.nixosConfigurations = self.nixosConfigurations; # ou une partie
virt-nix.vms.web = { nixos = "web"; interfaces = import ./interfaces-web.nix; };
```

```nix
# le système invité, qui porte le même nom que la VM
{ modulesPath, ... }:
{
  imports = [
    inputs.virt-nix.nixosModules.guest # seulement pour les adresses fixes bridge/segment
    "${modulesPath}/virtualisation/disk-image.nix"
    "${modulesPath}/profiles/qemu-guest.nix"
  ];
  networking.hostName = "web";
  virt-nix.guest.interfaces = import ./interfaces-web.nix;
}
```

### Installés par l'ISO NixOS

```nix
virt-nix.vms.serveur = {
  iso = "/home/moi/Téléchargements/nixos-minimal.iso";
  flake = "github:proprietaire/depot#serveur";
  memory = 8192;
};
```

Au premier démarrage, l'installation se fait sans rien taper (sur `/dev/sda`, ou
`/dev/vda` avec `virtio`), avec une ISO NixOS standard (24.11 ou plus récente).
Le flake doit être téléchargeable sans identifiants et devrait créer un
utilisateur avec lequel vous pouvez vous connecter. La disposition du disque
vient, dans l'ordre :

1. de [disk-nix](https://github.com/hermetic-foundation/disk-nix), s'il est
   activé. Sa politique `apply` doit autoriser le formatage, et ce sont les
   `fileSystems` qui sont montés. Il est compilé dans l'installateur : donnez
   8192 Mio à la VM.
   L'installateur n'a pas besoin de `apply.execute`. Si vous l'activez, les
   modules de virt-nix lancent le plan une seule fois et non à chaque démarrage,
   ce qui pourrait reformater des partitions. Un système qui n'en importe aucun a
   besoin de `virt-nix.nixosModules.disk-nix`. Voir
   [issues/](issues/README.md) (en anglais).
2. de [disko](https://github.com/nix-community/disko), s'il déclare un disque.
3. Sinon, une partition EFI de 1 Gio nommée `ESP` et une racine ext4 nommée
   `nixos`, que vos `fileSystems` doivent utiliser.

Seul un disque complètement vierge est installé. Suivez ou déboguez
l'installation sur la console de la VM, ou avec `journalctl -u vm-install` dans
l'installateur. Pour relancer une installation échouée, lancez-y `wipefs -a <disque>` puis redémarrez.

## Modifier une VM

Modifiez la déclaration puis reconstruisez : la VM est redéfinie avec le même
UUID, et le changement s'applique à son prochain démarrage. Cela remplace les
modifications faites dans virt-manager ; mettez `applyChanges = false` pour les
conserver.

Les disques ne sont jamais supprimés, formatés ni redimensionnés. Un nouveau
disque supplémentaire est créé ; un disque retiré est détaché et son fichier
conservé. Retirer une VM de la configuration la laisse dans libvirt ;
supprimez-la avec `virsh undefine --nvram <nom>`.

## Test

```sh
nix flake check
```

Exécute le module dans des VM, qui créent des VM et en démarrent sous NixOS.
Les options de disque sont testées sur des VM NixOS et Windows, avec et sans
`virtio` ; les VM Windows n'ont aucun système installé, elles ne sont donc
vérifiées que depuis l'hôte. Il faut la virtualisation imbriquée.

Il ne couvre pas l'installation depuis l'ISO. Jamais essayés : la transmission
d'un vrai périphérique PCI ou USB, les cartes `bridge`, le trafic entre VM sur un
segment et une installation complète de
Windows (le programme d'installation de Windows 11 démarre bien avec le secure
boot et le TPM 2.0, et voit un disque `virtio`).

## Contribuer

Voir [CONTRIBUTING.fr.md](CONTRIBUTING.fr.md).

## Licence

[MIT](LICENSE)
