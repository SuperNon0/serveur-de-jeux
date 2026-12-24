# Serveur de jeux

Un seul panneau pour les serveurs Minecraft et Palworld, que Claude peut piloter.

- **Pelican 1.0.0** : le panneau. **Wings 1.0.0** : ce qui fait tourner les jeux.
- **Pelican MCP 1.3.1** : l'accès de Claude, [relu ici](docs/relecture-mcp.md).

## 1. Installer

Dans le Shell du nœud Proxmox, en root :

```bash
RAM_GO=20 bash -c "$(curl -fsSL https://raw.githubusercontent.com/SuperNon0/serveur-de-jeux/main/installer.sh)"
```

Le script montre ce qu'il va créer et attend un « oui ». Il crée une nouvelle machine virtuelle et ne touche à rien d'autre.
Les autres réglages (disque, stockage, adresse fixe...) sont en haut de [installer.sh](installer.sh).

À la fin, il affiche l'adresse du panneau sur le réseau local. Le mot de passe se lit à part, avec la commande affichée.

## 2. Ouvrir de loin

Suivre [docs/passerelle.md](docs/passerelle.md), puis lancer `jeux-domaine` dans la machine.

## Où sont les choses, dans la machine

| Quoi | Où |
|---|---|
| Panneau | `/opt/pelican` |
| Réglages de Wings | `/etc/pelican/config.yml` |
| Fichiers des jeux | `/var/lib/pelican/volumes` |
| Journal d'installation | `/var/log/serveur-de-jeux.log` |
| Mot de passe du premier compte | `/root/mot-de-passe-panneau.txt` |

Ports des jeux : Minecraft 25565 à 25570, Palworld 8211 à 8213 (UDP).
Un serveur Minecraft doit avoir sa liste de joueurs autorisés activée avant d'ouvrir son port sur la box.
