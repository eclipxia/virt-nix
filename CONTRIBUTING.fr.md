# Contribuer

*[English](CONTRIBUTING.md)*

Les tickets et les demandes de tirage (pull requests) sont les bienvenus.

## Mise en place

Il vous faut Nix avec les flakes, et [devenv](https://devenv.sh). Avec
[direnv](https://direnv.net), lancez `direnv allow` une fois et l'environnement
se charge quand vous entrez dans le dossier. Sans lui, lancez `devenv shell`.

| Commande | Effet |
| --- | --- |
| `fmt` | Formate les fichiers Nix |
| `lint` | Lance statix, deadnix et shellcheck |
| `vm-test` | Lance `nix flake check` |

Le test exécute le module dans une VM qui démarre sa propre VM : il faut une
machine Linux x86_64 avec la virtualisation imbriquée
(`cat /sys/module/kvm_{intel,amd}/parameters/nested`).

## Demandes de tirage

- Partez de `main` : `feat/<nom>`, `fix/<nom>`, `docs/<nom>`.
- Utilisez les [commits conventionnels](https://www.conventionalcommits.org/fr/),
  un changement par commit. Les demandes de tirage sont rebasées, ni écrasées
  (squash) ni fusionnées.
- Lancez d'abord `fmt`, `lint` et `vm-test`.
- Mettez à jour `README.md` et `README.fr.md` quand une option change.

## Organisation

| Chemin | Contenu |
| --- | --- |
| `modules/host.nix` | Options et services de la machine qui exécute les VM |
| `modules/guest.nix` | Adresses fixes dans un invité NixOS |
| `modules/interfaces.nix` | Options des cartes réseau, partagées par les deux |
| `modules/install.sh` | L'installation exécutée dans l'ISO NixOS |
| `tests/vms.nix` | Le test avec VM |

Le test ne lance pas d'installation depuis l'ISO. Si vous modifiez `install.sh`,
indiquez dans la demande de tirage les dispositions de disque que vous avez
essayées.

Deux règles que le module respecte : une reconstruction ne supprime jamais une
VM et ne supprime, ne formate ni ne redimensionne jamais un disque, et
l'installateur n'écrit que sur un disque vierge.

## Licence

Les contributions sont publiées sous la [licence MIT](LICENSE).
