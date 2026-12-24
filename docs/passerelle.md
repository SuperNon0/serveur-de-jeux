# Réglages de la Passerelle

À faire dans le projet Hub (SuperNon0/site), une fois la machine installée. Les noms sont des propositions.
`IP_MACHINE` est l'adresse affichée à la fin de l'installation. Elle ne doit plus changer : la réserver sur la box, ou installer avec `IP_FIXE`.

| Adresse publique | Va vers | Authentik |
|---|---|---|
| `jeux.super-nono.cc` | `http://IP_MACHINE:80` | oui, sauf les chemins ci-dessous |
| `noeud-jeux.super-nono.cc` | `http://IP_MACHINE:8080` (avec WebSocket) | **non** |

Chemins de `jeux.super-nono.cc` à laisser passer sans Authentik, car Claude les appelle sans navigateur :

- `/mcp` (exactement ce chemin)
- `/oauth/mcp/*`
- `/.well-known/oauth-*`

`/mcp-authorize` et `/mcp-connections` restent derrière Authentik : ce sont des pages ouvertes par Noë.
Une règle du type « commence par /mcp » est donc trop large.

## Pourquoi deux adresses

La console et les envois de fichiers vont du navigateur directement à Wings, sur la deuxième adresse. Authentik bloquerait ces échanges.
Wings refuse toute demande sans jeton signé par le panneau.

`/api/remote` n'a pas besoin d'être ouvert : Wings parle au panneau à l'intérieur de la machine.

## Ensuite, dans la machine

```bash
jeux-domaine jeux.super-nono.cc noeud-jeux.super-nono.cc IP_DE_LA_PASSERELLE
```

Depuis Proxmox : `qm guest exec NUMERO --timeout 300 -- jeux-domaine ...` avec les mêmes trois valeurs.

À partir de là, le panneau s'ouvre par `https://jeux.super-nono.cc`, plus par son adresse locale.

## Connecteur dans Claude

Paramètres, Connecteurs, ajouter `https://jeux.super-nono.cc/mcp`. Sur la page d'accord, choisir **Tout** pour que Claude puisse créer des serveurs : le choix proposé au départ ne le permet pas.

## Limite

Cloudflare refuse les envois de plus de 100 Mo (offre gratuite). Pour un gros monde : SFTP depuis la maison, port 2022.
