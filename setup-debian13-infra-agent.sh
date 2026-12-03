cat << 'SCRIPT' > ~/setup-debian13-infra-agent.sh
#!/usr/bin/env bash
# ==============================================================================
# Script:      setup-debian13-infra-agent.sh
# Doel:        Richt op Omarchy een lokale werkplek in voor het werken met
#              terminal AI-agents (zoals Claude Code en Codex CLI) op de
#              repository `henrydenhengst/debian13-infra`.
#
# Wat dit script doet:
#   1. Controleert of vereiste basiscommando's (`git`, `omarchy-pkg-add`, `curl`)
#      beschikbaar zijn voordat er iets wordt geïnstalleerd of opgehaald.
#   2. Installeert ontbrekende officiële Arch-pakketten (`github-cli`, `ansible`,
#      `ansible-lint`, `tmux`) via `omarchy-pkg-add` (zonder AUR).
#   3. Installeert optioneel `claude` (Claude Code) en/of `codex` (Codex CLI)
#      via hun officiële installatiescripts zonder AUR-pakketten.
#   4. Controleert GitHub CLI-authenticatie (`gh`) en SSH-toegang tot
#      `git@github.com` voor klonen, branches en pull requests.
#   5. Kloont de repository naar `$PROJECT_DIR` bij een nieuwe setup, of haalt
#      alleen remote refs op (`fetch`) bij een bestaande Git-checkout zodat
#      lokale wijzigingen en branches niet worden overschreven.
#   6. Genereert een lokale `AGENTS.md` met projectregels voor `debian13-infra`
#      en sluit het bestand uit via `.git/info/exclude` zodat `git status`
#      schoon blijft.
#
# Randvoorwaarden en aannames:
#   - Draait op Omarchy (Arch Linux-basis met `omarchy-pkg-add`).
#   - Vermijdt de AUR; gebruikt uitsluitend officiële repositories en
#     officiële tool-installers.
#   - Verwacht een werkende SSH-sleutel op GitHub voor `git@github.com:...`.
#   - Werkt idempotent bij herhaald uitvoeren: bestaande pakketten worden niet
#     opnieuw geïnstalleerd en bestaande repo's worden niet vernietigd.
#
# Gebruik:
#   chmod +x ~/setup-debian13-infra-agent.sh
#   ~/setup-debian13-infra-agent.sh
#
# Aanbevolen multi-agent werkwijze:
#   - Laat één hoofdagent (bijv. `claude` of `codex`) op een aparte
#     feature-branch (`git switch -c feat/...`) wijzigingen doorvoeren en
#     checks draaien (`ansible-lint`, `ansible-playbook --syntax-check`,
#     `bash -n`).
#   - Gebruik een tweede model (zoals DeepSeek of de andere CLI) als kritische
#     second opinion op `git diff` of complexe delen (schijf-/LVM-logica,
#     `chroot`-gedrag) voordat je zelf commit en pusht.
#
# Foutopsporing:
#   - Bij een fout meldt de ERR-trap direct het regelnummer en commando.
#   - Faalt de SSH-check, controleer dan je SSH-agent/key (~/.ssh/) of voeg
#     je sleutel toe via `gh ssh-key add`.
#   - Bestaat `$PROJECT_DIR` al zonder `.git`, dan stopt het script bewust
#     om bestaande bestanden in die map niet te verstoren.
# ==============================================================================

set -Eeuo pipefail

trap 'echo "FOUT op regel $LINENO bij commando: $BASH_COMMAND" >&2' ERR

# Doel-repository en lokale werkmap op Omarchy.
REPO_URL="git@github.com:henrydenhengst/debian13-infra.git"
PROJECT_DIR="$HOME/projects/debian13-infra"

# Schakelaars voor CLI-agents (1 = installeren indien nog niet aanwezig, 0 = uit).
INSTALL_CLAUDE=1
INSTALL_CODEX=1

# Stap 1: Controleer basisgereedschap vóór netwerk- of pakketacties.
echo "==> 1. Basisvoorwaarden controleren..."
for cmd in git omarchy-pkg-add curl; do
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

# Stap 3: Installeer gekozen terminal-agents zonder AUR.
echo "==> 3. Gekozen terminal-agents installeren (zonder AUR)..."
if [ "$INSTALL_CLAUDE" -eq 1 ]; then
    if ! command -v claude >/dev/null 2>&1; then
        curl -fsSL https://claude.ai/install.sh | bash
    else
        echo "Claude Code ('claude') is al aanwezig."
    fi
fi

if [ "$INSTALL_CODEX" -eq 1 ]; then
    if ! command -v codex >/dev/null 2>&1; then
        curl -fsSL https://chatgpt.com/codex/install.sh | sh
    else
        echo "Codex CLI ('codex') is al aanwezig."
    fi
fi

# Stap 4: Verifieer zowel GitHub CLI (`gh`) als SSH-toegang tot github.com.
echo "==> 4. GitHub CLI en SSH-toegang controleren..."
if ! gh auth status >/dev/null 2>&1; then
    gh auth login
fi

if ! ssh -T git@github.com 2>&1 | grep -q "successfully authenticated"; then
    echo "FOUT: SSH-authenticatie naar github.com is niet actief." >&2
    exit 1
fi

# Stap 5: Kloon bij een schone map, of haal alleen remote refs op bij een
# bestaande Git-checkout zodat lokale branches en wijzigingen behouden blijven.
echo "==> 5. Repository klonen of status tonen in $PROJECT_DIR..."
mkdir -p "$(dirname "$PROJECT_DIR")"

if [ -d "$PROJECT_DIR/.git" ]; then
    git -C "$PROJECT_DIR" fetch --all --prune
    git -C "$PROJECT_DIR" status -sb
elif [ -e "$PROJECT_DIR" ] && [ -n "$(ls -A "$PROJECT_DIR")" ]; then
    echo "FOUT: $PROJECT_DIR bestaat al en is niet leeg, maar is geen Git-repository." >&2
    exit 1
else
    git clone "$REPO_URL" "$PROJECT_DIR"
fi

# Stap 6: Plaats een lokale AGENTS.md met repository-specifieke kaders en sluit
# het bestand uit in `.git/info/exclude` zodat `git status` schoon blijft.
echo "==> 6. Lokale AGENTS.md aanmaken en uitsluiten in .git/info/exclude..."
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
echo "==> Klaar! Ga naar: cd $PROJECT_DIR"
echo "    Start bijv. met: claude   of   codex"
SCRIPT
