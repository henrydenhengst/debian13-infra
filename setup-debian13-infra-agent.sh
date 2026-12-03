cat << 'SCRIPT' > ~/setup-debian13-infra-agent.sh
#!/usr/bin/env bash
# ==============================================================================
# Script:      setup-debian13-infra-agent.sh
# Doel:        Richt op Omarchy een lokale werkplek in voor het werken met een
#              terminal AI-agent (Gemini CLI via mise) op de repository
#              `henrydenhengst/debian13-infra`.
#
# Wat dit script doet:
#   1. Controleert of `git`, `omarchy-pkg-add` en `mise` aanwezig zijn.
#   2. Installeert ontbrekende officiële Arch-pakketten (github-cli, ansible,
#      ansible-lint, tmux) via `omarchy-pkg-add` (geen AUR).
#   3. Installeert `@google/gemini-cli` in userspace via `mise`.
#   4. Controleert GitHub CLI-authenticatie (`gh`) en SSH-toegang tot github.com.
#   5. Kloont de repository naar `$PROJECT_DIR` of haalt remote refs op (`fetch`)
#      zonder een bestaande lokale werkmap ongewenst te overschrijven.
#   6. Schrijft een lokale `AGENTS.md` met projectregels en sluit dit bestand
#      via `.git/info/exclude` uit van `git status` / commits.
#
# Randvoorwaarden en aannames:
#   - Draait op Omarchy (Arch Linux-basis met `omarchy-pkg-add` en `mise`).
#   - Gebruikt uitsluitend officiële repositories en `mise` (geen AUR-pakketten).
#   - Verwacht een werkende SSH-sleutel op GitHub voor `git@github.com:...`.
#   - Werkt idempotent bij herhaald uitvoeren: bestaande pakketten worden niet
#     opnieuw geïnstalleerd en bestaande repo's worden niet vernietigd.
#
# Gebruik:
#   chmod +x ~/setup-debian13-infra-agent.sh
#   ~/setup-debian13-infra-agent.sh
#
# Na afloop starten:
#   cd ~/projects/debian13-infra && gemini
#
# Foutopsporing:
#   - Bij een fout toont de ERR-trap het exacte regelnummer en commando.
#   - Mislukt de SSH-check, controleer dan je SSH-agent/key (~/.ssh/) of voeg
#     je sleutel toe via `gh ssh-key add`.
#   - Bestaat `$PROJECT_DIR` al zonder `.git`, dan stopt het script bewust om
#     geen bestaande bestanden in die map te verstoren.
# ==============================================================================

set -Eeuo pipefail

trap 'echo "FOUT op regel $LINENO bij commando: $BASH_COMMAND" >&2' ERR

# Pad waar de repository en lokale AGENTS.md worden geplaatst.
REPO_URL="git@github.com:henrydenhengst/debian13-infra.git"
PROJECT_DIR="$HOME/projects/debian13-infra"

# Stap 1: Controleer verplichte basiscommando's vóór installatie of netwerkacties.
echo "==> 1. Basisvoorwaarden controleren..."
for cmd in git omarchy-pkg-add mise; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "FOUT: vereist commando '$cmd' niet gevonden." >&2
        exit 1
    fi
done

# Stap 2: Installeer alleen officiële Arch-pakketten (geen AUR).
echo "==> 2. Officiële Arch-pakketten installeren (geen AUR)..."
for pkg in github-cli ansible ansible-lint tmux; do
    if ! pacman -Qi "$pkg" >/dev/null 2>&1; then
        omarchy-pkg-add "$pkg"
    else
        echo "Pakket '$pkg' is al geïnstalleerd."
    fi
done

# Stap 3: Installeer de Gemini CLI geïsoleerd in userspace via mise.
echo "==> 3. Gemini CLI installeren in userspace via mise..."
mise use -g npm:@google/gemini-cli

# Stap 4: Verifieer zowel `gh`-login (voor PR's/issues) als SSH (voor git clone/push).
echo "==> 4. GitHub CLI en SSH-toegang controleren..."
if ! gh auth status >/dev/null 2>&1; then
    gh auth login
fi

if ! ssh -T git@github.com 2>&1 | grep -q "successfully authenticated"; then
    echo "WAARSCHUWING: SSH-authenticatie naar github.com lijkt niet actief." >&2
    echo "Controleer je SSH-key (~/.ssh/) of voeg hem toe via: gh ssh-key add" >&2
    exit 1
fi

# Stap 5: Kloon de repo bij een schone start, of haal alleen remote wijzigingen op
# bij een bestaande Git-checkout zodat lokale branches en wijzigingen intact blijven.
echo "==> 5. Repository klonen of status tonen in $PROJECT_DIR..."
mkdir -p "$(dirname "$PROJECT_DIR")"

if [ -d "$PROJECT_DIR/.git" ]; then
    echo "Bestaande Git-repo gevonden; haal remote refs op (werkmap blijft ongewijzigd)..."
    git -C "$PROJECT_DIR" fetch --all --prune
    git -C "$PROJECT_DIR" status -sb
elif [ -e "$PROJECT_DIR" ] && [ -n "$(ls -A "$PROJECT_DIR")" ]; then
    echo "FOUT: $PROJECT_DIR bestaat al en is niet leeg, maar is geen Git-repository." >&2
    exit 1
else
    git clone "$REPO_URL" "$PROJECT_DIR"
fi

# Stap 6: Plaats een lokale AGENTS.md met repository-specifieke kaders en sluit
# het bestand uit via `.git/info/exclude` zodat `git status` schoon blijft.
echo "==> 6. Lokale AGENTS.md aanmaken (genegeerd in git status)..."
cat << 'EOF' > "$PROJECT_DIR/AGENTS.md"
# Projectregels voor debian13-infra

## Bestanden en doel
- `preseed.cfg`: Alleen kale headless Debian 13 (Trixie) installatie zonder Ansible-pull.
- `preseed-ansible.cfg`: Headless Debian 13 (Trixie) inclusief koppeling naar `local.yml` (`ansible-pull` / `first-boot-ansible.*`).
- `first-boot-ansible.sh` & `first-boot-ansible.service`: Systemd first-boot uitvoering van Ansible na installatie.
- `local.yml` & `files/`: Playbook, rollen en configuratiebestanden.

## Technische kaders
- Doel-OS: Debian 13 (Trixie) met ext4 (geen Btrfs, geen Snaps, geen Flatpaks).
- Houd `preseed.cfg` en `preseed-ansible.cfg` synchroon voor gedeelde basisinstellingen, maar voeg nooit `ansible-pull` toe aan `preseed.cfg`.
- Alle Ansible-taken moeten idempotent zijn en veilig draaien wanneer `ansible_is_chroot=true` is gezet.

## Werkwijze en validatie
1. Werk nooit direct op `main`. Maak eerst een feature-branch aan (`git switch -c feat/<korte-naam>`).
2. Draai na wijzigingen in Ansible- of shellbestanden altijd:
   - `ansible-lint`
   - `ansible-playbook --syntax-check local.yml`
   - `bash -n first-boot-ansible.sh`
3. Los lint- of syntaxfouten zelfstandig op voordat je afrondt.
4. Toon aan het einde `git status`, `git diff --stat` en een korte samenvatting.
EOF

EXCLUDE_FILE="$PROJECT_DIR/.git/info/exclude"
if ! grep -qxF "AGENTS.md" "$EXCLUDE_FILE" 2>/dev/null; then
    echo "AGENTS.md" >> "$EXCLUDE_FILE"
fi

echo ""
echo "==> Klaar! Start je sessie met:"
echo "    cd $PROJECT_DIR && gemini"
SCRIPT
