# Relecture du module Pelican MCP

Version 1.3.1, commit `e525515ac12eb32122188c810ec76ebf28eb768f`, relu le 24/12/2026.
Dépôt : https://github.com/olligatorugef/pelican_mcp

**Avis : utilisable.** Rien de caché ni de malveillant trouvé.

## Ce qui a été vérifié

- Aucune commande système, aucun code téléchargé ou exécuté à la volée, aucun envoi de données vers l'auteur.
- Les scripts envoyés par Claude passent par un petit langage fermé : calculs et fonctions du panneau seulement.
- Chaque action vérifie trois choses : l'accord donné à la connexion, les droits du compte, le serveur visé.
- Connexion OAuth avec PKCE obligatoire, codes à usage unique valables 10 minutes, jetons enregistrés sous forme de hachage.
- Supprimer un serveur demande son nom exact.
- Ce que fait Claude est marqué dans le journal du panneau.

## Points à connaître

- Avec l'accord **Tout**, Claude peut aussi supprimer des serveurs et des fichiers. L'accord se retire dans « Connexions IA ».
- L'outil `query`, présenté comme lecture seule, peut lire les fichiers et donc les mots de passe qu'ils contiennent.
- Le module sait aller lire une adresse internet fournie par un client inconnu (« metadata documents »). L'installation désactive cette option : Claude utilise l'autre méthode, l'enregistrement dynamique.
- Le bouton de mise à jour du panneau installerait une version non relue. À relire avant.

## Essais faits

Hors Proxmox, avec les vrais codes de Pelican 1.0.0, de Wings 1.0.0 et du module : connexion OAuth complète, refus sans jeton, liste des jeux, refus d'une action d'écriture dans `query`, demande de création d'un serveur Minecraft.
