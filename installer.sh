#!/usr/bin/env bash
# Crée sur Proxmox une machine virtuelle qui contient tout le panneau de jeux :
# Pelican (le panneau), Wings (ce qui fait tourner les jeux) et le module MCP (l'accès de Claude).
#
# À lancer en root dans le Shell du nœud Proxmox. Rien d'existant n'est modifié :
# le script ne fait que créer une nouvelle machine virtuelle.
#
# Réglages possibles, à mettre devant la commande (exemple : RAM_GO=24 DISQUE_GO=120 bash installer.sh) :
#   RAM_GO      mémoire de la machine, en Go (20 par défaut : 16 pour Palworld, le reste pour Minecraft et le panneau)
#   DISQUE_GO   taille du disque, en Go (80)
#   COEURS      nombre de cœurs (4, ou moins si le nœud en a moins)
#   STOCKAGE    stockage Proxmox du disque (choisi tout seul s'il n'y en a qu'un)
#   PONT        carte réseau Proxmox (vmbr0)
#   VLAN        numéro de VLAN (aucun)
#   VMID        numéro de la machine (le premier libre)
#   NOM         nom de la machine (jeux)
#   IP_FIXE     adresse avec son masque, par exemple 192.168.1.50/24 (sinon la box en donne une)
#   ROUTEUR     adresse de la box, obligatoire avec IP_FIXE
#   DNS         serveur DNS avec IP_FIXE (l'adresse de ROUTEUR)
#   ADMIN_EMAIL adresse mail du compte administrateur du panneau (demandée si absente)
#   ADMIN_NOM   nom du compte administrateur (admin)
#   VERSION     branche ou version du dépôt à utiliser (main)
#   FORCER=1    continuer même si la mémoire libre semble trop juste
#   OUI=1       ne pas demander de confirmation

set -Eeuo pipefail

DEPOT="https://raw.githubusercontent.com/SuperNon0/serveur-de-jeux"
VERSION="${VERSION:-main}"
IMAGE_URL="https://cloud-images.ubuntu.com/releases/noble/release"
IMAGE_NOM="ubuntu-24.04-server-cloudimg-amd64.img"

RAM_GO="${RAM_GO:-20}"
DISQUE_GO="${DISQUE_GO:-80}"
COEURS="${COEURS:-}"
STOCKAGE="${STOCKAGE:-}"
PONT="${PONT:-vmbr0}"
VLAN="${VLAN:-}"
VMID="${VMID:-}"
NOM="${NOM:-jeux}"
IP_FIXE="${IP_FIXE:-}"
ROUTEUR="${ROUTEUR:-}"
DNS="${DNS:-$ROUTEUR}"
ADMIN_EMAIL="${ADMIN_EMAIL:-}"
ADMIN_NOM="${ADMIN_NOM:-admin}"
FORCER="${FORCER:-0}"
OUI="${OUI:-0}"

dire()   { printf '\n\033[1;36m==>\033[0m %s\n' "$*"; }
erreur() { printf '\n\033[1;31mErreur :\033[0m %s\n' "$*" >&2; exit 1; }

TMP=""
VM_CREEE=0
nettoyer() {
  local code=$?
  [ -z "$TMP" ] || rm -rf "$TMP"
  if [ "$code" -ne 0 ] && [ "$VM_CREEE" = 1 ]; then
    printf '\nLa machine %s a été créée mais n%sest pas terminée. Envoie une capture de cet écran à Claude avant de la supprimer.\n' "$VMID" "'" >&2
  fi
}
trap nettoyer EXIT
trap 'printf "\n\033[1;31mErreur :\033[0m une commande a échoué (ligne %s : %s).\n" "$LINENO" "$BASH_COMMAND" >&2' ERR

entier() { [[ "$2" =~ ^[1-9][0-9]*$ ]] || erreur "$1 doit être un nombre entier (reçu : $2)."; }

verifier_reglages() {
  [ "$(id -u)" = 0 ] || erreur "lance ce script en root, dans le Shell du nœud Proxmox."
  local outil
  for outil in qm pvesm pvesh curl sha256sum base64 perl; do
    command -v "$outil" >/dev/null || erreur "la commande « $outil » manque. Ce script se lance sur le nœud Proxmox, pas dans une machine."
  done
  command -v genisoimage >/dev/null || command -v xorriso >/dev/null || erreur "il manque genisoimage (normalement fourni avec Proxmox)."
  [ "$(uname -m)" = x86_64 ] || erreur "il faut un processeur Intel ou AMD 64 bits."

  [ -n "$COEURS" ] || { COEURS=$(nproc); [ "$COEURS" -le 4 ] || COEURS=4; }
  entier RAM_GO "$RAM_GO"; entier DISQUE_GO "$DISQUE_GO"; entier COEURS "$COEURS"
  [ "$RAM_GO" -ge 4 ] || erreur "RAM_GO doit valoir au moins 4."
  [ "$DISQUE_GO" -ge 30 ] || erreur "DISQUE_GO doit valoir au moins 30."
  [[ "$NOM" =~ ^[a-zA-Z0-9][a-zA-Z0-9-]*$ ]] || erreur "NOM ne peut contenir que des lettres, des chiffres et des tirets."
  [[ "$ADMIN_NOM" =~ ^[a-z0-9][a-z0-9._-]*[a-z0-9]$ ]] || erreur "ADMIN_NOM : minuscules, chiffres, points et tirets seulement."
  [ -z "$VLAN" ] || entier VLAN "$VLAN"
  [ -d "/sys/class/net/$PONT" ] || erreur "la carte réseau $PONT n'existe pas sur ce nœud. Indique la bonne avec PONT=..."

  if [ -n "$IP_FIXE" ]; then
    [[ "$IP_FIXE" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}$ ]] || erreur "IP_FIXE doit ressembler à 192.168.1.50/24."
    [[ "$ROUTEUR" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || erreur "avec IP_FIXE, il faut aussi ROUTEUR (l'adresse de la box)."
    [[ "$DNS" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || erreur "DNS doit être une adresse IP."
    ! ping -c1 -W1 "${IP_FIXE%/*}" >/dev/null 2>&1 || erreur "l'adresse ${IP_FIXE%/*} répond déjà : elle est prise."
  fi

  if [ -n "$VMID" ]; then
    entier VMID "$VMID"
    ! pvesh get "/cluster/nextid" --vmid "$VMID" 2>&1 | grep -qi 'already exists' || erreur "le numéro $VMID est déjà pris."
  else
    VMID=$(pvesh get /cluster/nextid | tr -dc '0-9')
  fi
}

choisir_stockage() {
  local liste
  liste=$(pvesm status --content images 2>/dev/null | awk 'NR>1 && $3=="active" {print $1, int($6/1024/1024)}')
  [ -n "$liste" ] || erreur "aucun stockage Proxmox n'accepte les disques de machines virtuelles."
  if [ -z "$STOCKAGE" ]; then
    if [ "$(wc -l <<<"$liste")" -gt 1 ]; then
      printf '\nStockages possibles (nom, Go libres) :\n%s\n' "$liste"
      erreur "il y a plusieurs stockages : relance en ajoutant STOCKAGE=nom devant la commande."
    fi
    STOCKAGE=${liste%% *}
  fi
  local libre
  libre=$(awk -v s="$STOCKAGE" '$1==s {print $2}' <<<"$liste")
  [ -n "$libre" ] || erreur "le stockage $STOCKAGE n'existe pas ou n'accepte pas les disques de machines."
  [ "$libre" -ge "$DISQUE_GO" ] || erreur "il reste $libre Go sur $STOCKAGE, il en faut $DISQUE_GO. Baisse DISQUE_GO ou change STOCKAGE."
}

verifier_memoire() {
  local libre
  libre=$(awk '/^MemAvailable:/ {print int($2/1024/1024)}' /proc/meminfo)
  if [ "$libre" -lt $((RAM_GO + 1)) ] && [ "$FORCER" != 1 ]; then
    erreur "il reste $libre Go de mémoire sur le nœud, et la machine en demande $RAM_GO. Baisse RAM_GO, ou ajoute FORCER=1 si tu vas arrêter une autre machine."
  fi
}

confirmer() {
  if [ -z "$ADMIN_EMAIL" ]; then
    [ -t 0 ] || erreur "indique ton adresse mail avec ADMIN_EMAIL=..."
    read -r -p "Adresse mail du compte administrateur du panneau : " ADMIN_EMAIL
  fi
  [[ "$ADMIN_EMAIL" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] || erreur "adresse mail incorrecte : $ADMIN_EMAIL"

  cat <<FIN

Je vais créer une nouvelle machine virtuelle :
  Numéro et nom : $VMID ($NOM)
  Mémoire       : $RAM_GO Go
  Disque        : $DISQUE_GO Go sur $STOCKAGE
  Cœurs         : $COEURS
  Réseau        : $PONT${VLAN:+, VLAN $VLAN}, ${IP_FIXE:-adresse donnée par la box}
Tes machines et serveurs actuels ne sont pas touchés.
FIN
  if [ "$OUI" != 1 ]; then
    [ -t 0 ] || erreur "ajoute OUI=1 pour confirmer sans clavier."
    local reponse
    read -r -p "Continuer ? (oui/non) " reponse
    case "$reponse" in oui|OUI|Oui|o|O) ;; *) echo "Arrêté, rien n'a été créé."; exit 0 ;; esac
  fi
}

telecharger() {
  TMP=$(mktemp -d /var/tmp/jeux.XXXXXX)
  local libre
  libre=$(df -Pm "$TMP" | awk 'NR==2 {print $4}')
  [ "$libre" -ge 1500 ] || erreur "il faut 1,5 Go libres dans /var/tmp sur le nœud (il reste $libre Mo)."

  dire "Téléchargement du script de la machine"
  curl -fsSL --retry 3 -o "$TMP/installer-vm.sh" "$DEPOT/$VERSION/vm/installer-vm.sh"
  bash -n "$TMP/installer-vm.sh" || erreur "le script téléchargé est abîmé. Relance la commande."

  dire "Téléchargement d'Ubuntu 24.04 (environ 600 Mo)"
  curl -fL --retry 3 --progress-bar -o "$TMP/$IMAGE_NOM" "$IMAGE_URL/$IMAGE_NOM"
  curl -fsSL --retry 3 -o "$TMP/SHA256SUMS" "$IMAGE_URL/SHA256SUMS"
  (cd "$TMP" && grep -E "[ *]$IMAGE_NOM\$" SHA256SUMS | sha256sum -c - >/dev/null) \
    || erreur "l'image Ubuntu téléchargée est abîmée. Relance la commande."
}

# Le petit disque lu par Ubuntu au premier démarrage. Il ne contient aucun mot de passe.
preparer_demarrage() {
  local d="$TMP/cidata"
  mkdir -p "$d"
  printf 'instance-id: %s-%s\nlocal-hostname: %s\n' "$NOM" "$(date +%s)" "$NOM" > "$d/meta-data"

  if [ -n "$IP_FIXE" ]; then
    cat > "$d/network-config" <<FIN
version: 2
ethernets:
  principale:
    match: {name: "e*"}
    addresses: ["$IP_FIXE"]
    routes: [{to: default, via: "$ROUTEUR"}]
    nameservers: {addresses: ["$DNS"]}
FIN
  else
    cat > "$d/network-config" <<'FIN'
version: 2
ethernets:
  principale:
    match: {name: "e*"}
    dhcp4: true
FIN
  fi

  cat > "$d/user-data" <<FIN
#cloud-config
ssh_pwauth: false
disable_root: true
timezone: Europe/Paris
package_update: true
packages:
  - qemu-guest-agent
write_files:
  - path: /etc/serveur-de-jeux.conf
    permissions: '0600'
    content: |
      ADMIN_EMAIL='$ADMIN_EMAIL'
      ADMIN_NOM='$ADMIN_NOM'
  - path: /usr/local/sbin/installer-vm.sh
    permissions: '0755'
    encoding: b64
    content: $(base64 -w0 "$TMP/installer-vm.sh")
runcmd:
  - [systemctl, start, qemu-guest-agent]
  - [/usr/local/sbin/installer-vm.sh]
FIN

  if command -v genisoimage >/dev/null; then
    genisoimage -quiet -output "$TMP/cidata.img" -volid cidata -joliet -rock "$d"
  else
    xorriso -as mkisofs -quiet -output "$TMP/cidata.img" -volid cidata -joliet -rock "$d"
  fi
}

creer_vm() {
  dire "Création de la machine $VMID"
  local reseau="virtio,bridge=$PONT"
  [ -z "$VLAN" ] || reseau+=",tag=$VLAN"
  qm create "$VMID" --name "$NOM" --ostype l26 --cpu host --cores "$COEURS" \
    --memory $((RAM_GO * 1024)) --balloon 0 --net0 "$reseau" --scsihw virtio-scsi-single \
    --serial0 socket --vga serial0 --agent enabled=1 --onboot 1 \
    --description "Panneau de jeux Pelican (Minecraft et Palworld)"
  VM_CREEE=1
  qm set "$VMID" --scsi0 "$STOCKAGE:0,import-from=$TMP/$IMAGE_NOM,discard=on,iothread=1" >/dev/null
  qm set "$VMID" --scsi1 "$STOCKAGE:0,import-from=$TMP/cidata.img" >/dev/null
  qm set "$VMID" --boot order=scsi0 >/dev/null
  qm disk resize "$VMID" scsi0 "${DISQUE_GO}G" >/dev/null
  qm start "$VMID"
}

# Lit un fichier dans la machine, par l'agent de Proxmox.
lire_dans_vm() {
  qm guest exec "$VMID" --timeout 10 -- cat "$1" 2>/dev/null \
    | perl -MJSON::PP -0777 -ne 'my $r = eval { decode_json($_) } or exit 1; exit 1 if $r->{exitcode}; print $r->{"out-data"} // ""'
}

attendre() {
  dire "Installation dans la machine (10 à 20 minutes, laisse cette fenêtre ouverte)"
  local fin=$((SECONDS + ${ATTENTE_MAX:-2700})) etat="" avant=""
  while [ "$SECONDS" -lt "$fin" ]; do
    etat=$(lire_dans_vm /var/lib/serveur-de-jeux/etat || true)
    if [ -n "$etat" ] && [ "$etat" != "$avant" ]; then
      printf '  %s  %s\n' "$(date +%H:%M)" "$etat"
      avant=$etat
    fi
    case "$etat" in
      TERMINE*) return 0 ;;
      ECHEC*)
        lire_dans_vm /var/lib/serveur-de-jeux/fin-du-journal || true
        erreur "l'installation s'est arrêtée dans la machine. Envoie une capture de cet écran à Claude." ;;
    esac
    sleep "${PAUSE:-10}"
  done
  erreur "l'installation n'a pas fini à temps. Envoie une capture de cet écran à Claude."
}

resumer() {
  dire "C'est prêt"
  lire_dans_vm /var/lib/serveur-de-jeux/resume || true
  cat <<FIN

Pour voir le mot de passe du panneau, tape la ligne suivante
(ne mets pas ce résultat dans une capture) :

  qm guest exec $VMID -- cat /root/mot-de-passe-panneau.txt

FIN
}

main() {
  verifier_reglages
  choisir_stockage
  verifier_memoire
  confirmer
  telecharger
  preparer_demarrage
  creer_vm
  attendre
  resumer
}

main
