#!/usr/bin/env bash
# Installe le panneau de jeux dans la machine virtuelle. Lancé une seule fois, au premier démarrage,
# par le petit disque préparé par installer.sh. Peut être relancé sans risque : chaque étape vérifie
# ce qui existe déjà.

set -Eeuo pipefail

# Versions figées. Le module MCP a été relu à ce commit précis (voir docs/relecture-mcp.md).
PANNEAU_IMAGE="${PANNEAU_IMAGE:-ghcr.io/pelican/panel:v1.0.0@sha256:3d7cb56d01cf4f4e90a19a19db859d6606c439015e93bd792450eaa717a0fb17}"
WINGS_URL="https://github.com/pelican/wings/releases/download/v1.0.0/wings_linux_amd64"
WINGS_SHA256="384c869e94ce691474efe4443bfcdd393d7fa648dc4c3fef7ed8121188a60767"
MCP_DEPOT="https://github.com/olligatorugef/pelican_mcp"
MCP_COMMIT="e525515ac12eb32122188c810ec76ebf28eb768f"
EGGS_MINECRAFT="https://raw.githubusercontent.com/pelican-eggs/minecraft/761d9166858a9ff5b99e4402a643420825c38c38"
EGGS_STEAM="https://raw.githubusercontent.com/pelican-eggs/games-steamcmd/3cb272c0037b1f8b0ac38998998719a155e500fa"

# Ports réservés aux jeux. Minecraft : 25565 à 25570. Palworld : 8211 à 8213.
PORTS="25565-25570,8211-8213"

DOSSIER=/opt/pelican
ETAT=/var/lib/serveur-de-jeux
JOURNAL=/var/log/serveur-de-jeux.log
CONF=/etc/serveur-de-jeux.conf

mkdir -p "$ETAT" "$DOSSIER"
exec > >(tee -a "$JOURNAL") 2>&1

etape() { echo "$*" > "$ETAT/etat"; echo "=== $*"; }
echec() {
  trap - ERR
  sleep 1
  tail -n 25 "$JOURNAL" > "$ETAT/fin-du-journal" || true
  echo "ECHEC pendant : $(cat "$ETAT/etat")" > "$ETAT/etat"
  exit 1
}
trap echec ERR

# shellcheck source=/dev/null
. "$CONF"
: "${ADMIN_EMAIL:?}" "${ADMIN_NOM:?}"

essayer() { local n; for n in 1 2 3 4 5; do "$@" && return 0; sleep $((n * 5)); done; return 1; }

adresse_ip() { ip -4 route get 1.1.1.1 | sed -n 's/.* src \([0-9.]*\).*/\1/p'; }

installer_paquets() {
  export DEBIAN_FRONTEND=noninteractive
  essayer apt-get -o DPkg::Lock::Timeout=300 update -q
  essayer apt-get -o DPkg::Lock::Timeout=300 install -y -q docker.io docker-compose-v2 git curl ca-certificates openssl
  systemctl enable --now docker
}

ecrire_fichiers() {
  cat > "$DOSSIER/compose.yml" <<'FIN'
# Le panneau Pelican. Les réglages d'adresse sont dans le fichier .env, changés par jeux-domaine.
services:
  panel:
    image: ${PANNEAU_IMAGE}
    restart: always
    ports:
      - "80:80"
    volumes:
      - pelican-data:/pelican-data
      - pelican-logs:/var/www/html/storage/logs
      - pelican-plugins:/var/www/html/plugins
    environment:
      XDG_DATA_HOME: /pelican-data
      APP_ENV: production
      APP_DEBUG: "false"
      APP_URL: ${APP_URL}
      BEHIND_PROXY: "true"
      TRUSTED_PROXIES: ${TRUSTED_PROXIES}
volumes:
  pelican-data:
  pelican-logs:
  pelican-plugins:
networks:
  default:
    ipam:
      config:
        - subnet: 172.20.0.0/16
FIN

  if [ ! -f "$DOSSIER/.env" ]; then
    cat > "$DOSSIER/.env" <<FIN
PANNEAU_IMAGE=$PANNEAU_IMAGE
APP_URL=http://$(adresse_ip)
TRUSTED_PROXIES=127.0.0.1
FIN
  fi

  # Règle le nœud, les ports et les modèles de jeux dans la base du panneau.
  cat > "$DOSSIER/regler.php" <<'FIN'
<?php
require '/var/www/html/vendor/autoload.php';
$app = require '/var/www/html/bootstrap/app.php';
$app->make(Illuminate\Contracts\Console\Kernel::class)->bootstrap();

use App\Models\Egg;
use App\Models\Node;
use App\Services\Allocations\AssignmentService;
use App\Services\Eggs\Sharing\EggImporterService;

$https = getenv('NOEUD_HTTPS') === '1';
$node = Node::query()->where('name', 'jeux')->first() ?? new Node(['name' => 'jeux']);
$nouveau = !$node->exists;

$node->fill([
    'fqdn' => getenv('NOEUD_ADRESSE'),
    'scheme' => $https ? 'https' : 'http',
    'behind_proxy' => $https,
    'daemon_listen' => 8080,
    'daemon_connect' => $https ? 443 : 8080,
    'daemon_config' => array_merge($node->daemon_config ?? [], [
        'allowed_origins' => [getenv('PANNEAU_URL')],
        'api' => ['trusted_proxies' => array_values(array_filter(explode(',', (string) getenv('PASSERELLE_IP'))))],
    ]),
]);
if ($nouveau) {
    $node->fill([
        'public' => true,
        'memory' => (int) getenv('NOEUD_MEMOIRE'),
        'memory_overallocate' => 0,
        'disk' => (int) getenv('NOEUD_DISQUE'),
        'disk_overallocate' => 0,
        'cpu' => 0,
        'cpu_overallocate' => 0,
        'upload_size' => 1024,
        'daemon_sftp' => 2022,
        'daemon_base' => '/var/lib/pelican/volumes',
    ]);
}
// Le nœud n'est prévenu que par son fichier de réglages, écrit juste après par le script.
$node->saveOrFail();

if ($nouveau) {
    App\Models\User::query()->first()?->forceFill(['language' => 'fr', 'timezone' => 'Europe/Paris'])->saveQuietly();
    app(AssignmentService::class)->handle($node, [
        'allocation_ip' => '0.0.0.0',
        'allocation_alias' => getenv('NOEUD_ADRESSE'),
        'allocation_ports' => explode(',', getenv('PORTS')),
    ]);
}

foreach (array_filter(explode(',', (string) getenv('EGGS'))) as $url) {
    for ($essai = 1; ; $essai++) {
        try {
            $egg = app(EggImporterService::class)->fromUrl($url);
            echo "Jeu ajouté : {$egg->name}\n";
            break;
        } catch (Throwable $e) {
            if ($essai >= 5) {
                throw $e;
            }
            sleep(3 * $essai);
        }
    }
}
echo "NOEUD={$node->id}\n";
FIN

  cat > /etc/systemd/system/wings.service <<'FIN'
[Unit]
Description=Wings, fait tourner les serveurs de jeux
After=docker.service network-online.target
Wants=network-online.target
Requires=docker.service
PartOf=docker.service
StartLimitIntervalSec=0

[Service]
User=root
WorkingDirectory=/etc/pelican
LimitNOFILE=4096
ExecStartPre=/bin/sh -c 'until curl -fs -o /dev/null http://127.0.0.1/up; do sleep 3; done'
ExecStart=/usr/local/bin/wings
TimeoutStartSec=600
Restart=on-failure
RestartSec=5s

[Install]
WantedBy=multi-user.target
FIN

  cat > /usr/local/sbin/jeux-commun.sh <<'FIN'
# Fonctions partagées par l'installation et par jeux-domaine.
DOSSIER=/opt/pelican
composer_panneau() { docker compose --project-directory "$DOSSIER" "$@"; }
attendre_panneau() {
  local n
  for n in $(seq 1 100); do
    curl -fs -o /dev/null http://127.0.0.1/up && return 0
    sleep 3
  done
  echo "Le panneau ne répond pas." >&2
  composer_panneau logs --tail 30 panel >&2
  return 1
}
# regler_noeud URL_DU_PANNEAU ADRESSE_DU_NOEUD HTTPS(0/1) IP_PASSERELLE [variables docker -e ...]
regler_noeud() {
  local url=$1 adresse=$2 https=$3 passerelle=$4; shift 4
  composer_panneau exec -T -e PANNEAU_URL="$url" -e NOEUD_ADRESSE="$adresse" -e NOEUD_HTTPS="$https" \
    -e PASSERELLE_IP="$passerelle" "$@" panel php < "$DOSSIER/regler.php" | tee "$DOSSIER/regler.log"
  local id
  id=$(sed -n 's/^NOEUD=//p' "$DOSSIER/regler.log")
  [ -n "$id" ] || { echo "Le nœud n'a pas été réglé." >&2; return 1; }
  mkdir -p /etc/pelican
  # Wings parle au panneau en direct dans la machine, sans repasser par internet ni par Authentik.
  (umask 077; composer_panneau exec -T panel php artisan p:node:configuration "$id" \
    | sed "s#^remote:.*#remote: 'http://127.0.0.1'#" > /etc/pelican/config.yml.nouveau)
  grep -q "^remote: 'http://127.0.0.1'" /etc/pelican/config.yml.nouveau
  grep -q '^token:' /etc/pelican/config.yml.nouveau
  mv /etc/pelican/config.yml.nouveau /etc/pelican/config.yml
}
FIN

  cat > /usr/local/sbin/jeux-domaine <<'FIN'
#!/usr/bin/env bash
# Passe le panneau de l'adresse locale à l'adresse internet, une fois la Passerelle réglée.
# Exemple : jeux-domaine pelican.super-nono.cc noeud-pelican.super-nono.cc 192.168.1.20
set -Eeuo pipefail
. /usr/local/sbin/jeux-commun.sh
[ $# = 3 ] || { echo "Utilisation : jeux-domaine ADRESSE_PANNEAU ADRESSE_NOEUD IP_PASSERELLE" >&2; exit 1; }
for nom in "$1" "$2"; do
  [[ "$nom" =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$ ]] || { echo "Adresse incorrecte : $nom (sans https://)" >&2; exit 1; }
done
[ "$1" != "$2" ] || { echo "Le panneau et le nœud doivent avoir deux adresses différentes." >&2; exit 1; }
[[ "$3" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || { echo "Adresse IP incorrecte : $3" >&2; exit 1; }
sed -i "s#^APP_URL=.*#APP_URL=https://$1#; s#^TRUSTED_PROXIES=.*#TRUSTED_PROXIES=127.0.0.1,$3#" "$DOSSIER/.env"
composer_panneau up -d
attendre_panneau
regler_noeud "https://$1" "$2" 1 "$3"
systemctl restart wings
echo "C'est fait. Panneau : https://$1   Connecteur Claude : https://$1/mcp"
FIN
  chmod 755 /usr/local/sbin/jeux-domaine
}

installer_wings() {
  mkdir -p /etc/pelican /var/run/wings
  if ! echo "$WINGS_SHA256  /usr/local/bin/wings" | sha256sum -c --status 2>/dev/null; then
    essayer curl -fsSL -o /usr/local/bin/wings.nouveau "$WINGS_URL"
    echo "$WINGS_SHA256  /usr/local/bin/wings.nouveau" | sha256sum -c --status
    chmod 755 /usr/local/bin/wings.nouveau
    mv /usr/local/bin/wings.nouveau /usr/local/bin/wings
  fi
}

# Prépare la base et le compte avant d'ouvrir le port : la page d'installation publique
# de Pelican n'est ainsi jamais accessible sur le réseau.
preparer_panneau() {
  essayer composer_panneau pull -q
  if composer_panneau run --rm -T --no-deps panel grep -q '^APP_INSTALLED=true' /pelican-data/.env; then
    return 0
  fi
  if [ ! -s /root/mot-de-passe-panneau.txt ]; then
    (umask 077; openssl rand -base64 18 | tr '+/' 'Aa' > /root/mot-de-passe-panneau.txt)
  fi
  composer_panneau run --rm -T --no-deps -e MDP="$(cat /root/mot-de-passe-panneau.txt)" \
    -e ADMIN_EMAIL="$ADMIN_EMAIL" -e ADMIN_NOM="$ADMIN_NOM" panel /bin/ash -ec '
      php artisan migrate --force --seed
      php artisan p:user:make --email="$ADMIN_EMAIL" --username="$ADMIN_NOM" --password="$MDP" --admin=1 >/dev/null
      sed -i "/^APP_INSTALLED=/d" /pelican-data/.env
      cat >> /pelican-data/.env <<REGLAGES
APP_NAME="Serveurs de jeux"
APP_LOCALE=fr
APP_TIMEZONE=UTC
DB_CONNECTION=sqlite
CACHE_STORE=file
SESSION_DRIVER=file
QUEUE_CONNECTION=database
PELICAN_MCP_ALLOW_CIMD=false
APP_INSTALLED=true
REGLAGES
    '
}

installer_mcp() {
  if composer_panneau exec -T panel test -d /var/www/html/plugins/pelican-mcp; then return 0; fi
  local d
  d=$(mktemp -d)
  git init -q "$d/pelican-mcp"
  essayer git -C "$d/pelican-mcp" fetch -q --depth 1 "$MCP_DEPOT" "$MCP_COMMIT"
  git -C "$d/pelican-mcp" checkout -q "$MCP_COMMIT"
  rm -rf "$d/pelican-mcp/.git" "$d/pelican-mcp/docs"
  composer_panneau cp "$d/pelican-mcp" panel:/var/www/html/plugins/
  composer_panneau exec -T -u root panel chown -R www-data:www-data /var/www/html/plugins/pelican-mcp
  composer_panneau exec -T panel php artisan p:plugin:install pelican-mcp
  rm -rf "$d"
}

verifier() {
  local url
  url=$(sed -n 's/^APP_URL=//p' "$DOSSIER/.env")
  curl -fsS http://127.0.0.1/.well-known/oauth-protected-resource | grep -q "\"$url/mcp\"" \
    || { echo "Le module MCP ne répond pas."; return 1; }
  [ "$(curl -s -o /dev/null -w '%{http_code}' -X POST http://127.0.0.1/mcp)" = 401 ] \
    || { echo "Le module MCP devrait refuser un accès sans autorisation."; return 1; }
  local n
  for n in $(seq 1 60); do
    # Wings répond 401 sans son jeton : c'est le signe qu'il est démarré.
    [ "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/api/system)" = 401 ] && return 0
    sleep 3
  done
  echo "Wings ne répond pas."
  journalctl -u wings -n 20 --no-pager || true
  return 1
}

main() {
  etape "1/6 Installation de Docker"
  installer_paquets
  ecrire_fichiers
  # shellcheck source=/dev/null
  . /usr/local/sbin/jeux-commun.sh
  etape "2/6 Téléchargement du panneau et de Wings"
  installer_wings
  preparer_panneau
  etape "3/6 Démarrage du panneau"
  composer_panneau up -d
  attendre_panneau
  etape "4/6 Ajout du module MCP"
  installer_mcp
  etape "5/6 Ajout de Minecraft et de Palworld"
  local memoire disque url modele jeux=""
  for modele in vanilla/egg-vanilla-minecraft.yaml paper/egg-paper.yaml purpur/egg-purpur.yaml spigot/egg-spigot.yaml \
    forge/egg-forge-minecraft.yaml neoforge/egg-neo-forge.json fabric/egg-fabric.yaml curseforge/egg-curse-forge-generic.yaml; do
    jeux+="$EGGS_MINECRAFT/java/$modele,"
  done
  jeux+="$EGGS_STEAM/palworld/egg-palworld.yaml"
  memoire=$(awk '/^MemTotal:/ {print int($2/1024) - 1536}' /proc/meminfo)
  disque=$(df -Pm / | awk 'NR==2 {print int($4 * 0.9)}')
  url=$(sed -n 's/^APP_URL=//p' "$DOSSIER/.env")
  if [ ! -f /etc/pelican/config.yml ]; then
    regler_noeud "$url" "${url#http://}" 0 "" -e NOEUD_MEMOIRE="$memoire" -e NOEUD_DISQUE="$disque" -e PORTS="$PORTS" \
      -e EGGS="$jeux"
  fi
  systemctl daemon-reload
  systemctl enable --now wings
  etape "6/6 Vérifications"
  verifier
  cat > "$ETAT/resume" <<FIN
Panneau (depuis chez toi) : $url
Compte                    : $ADMIN_NOM ($ADMIN_EMAIL)
Jeux prêts à créer        : Minecraft (Vanilla, Paper, Purpur, Spigot, Forge, NeoForge, Fabric, packs CurseForge) et Palworld
Fichiers par SFTP         : ${url#http://}, port 2022
FIN
  etape "TERMINE"
}

main
