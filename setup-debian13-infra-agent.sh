#!/usr/bin/env bash
# ==============================================================================
# Script:      setup-debian13-infra-agent.sh
# Doel:        Richt op Omarchy een lokale werkplek in voor het werken met
#              terminal AI-agents (zoals Claude Code en Codex CLI) op de
#              repository `henrydenhengst/debian13-infra`.
#
# Wat dit script doet:
#   1. Controleert of vereiste basiscommando's (`git`, `omarchy-pkg-add`,
#      `curl`, `ssh`, `pacman`) beschikbaar zijn voordat er iets wordt
#      geïnstalleerd of opgehaald.
#   2. Installeert ontbrekende officiële Arch-pakketten (`github-cli`, `ansible`,
#      `ansible-lint`, `tmux`) via `omarchy-pkg-add` (zonder AUR), in één keer.
#   3. Installeert optioneel `claude` (Claude Code) en/of `codex` (Codex CLI)
#      via hun officiële installatiescripts zonder AUR-pakketten, en zorgt dat
#      `~/.local/bin` in PATH staat.
#   4. Controleert GitHub CLI-authenticatie (`gh`) en SSH-toegang tot
#      `git@github.com` voor klonen, branches en pull requests.
#   5. Kloont de repository naar `$PROJECT_DIR` bij een nieuwe setup, of haalt
#      alleen remote refs op (`fetch`) bij een bestaande Git-checkout zodat
#      lokale wijzigingen en branches niet worden overschreven.
#   6. Genereert een lokale `AGENTS.md` (voor Codex) en `CLAUDE.md` (voor
#      Claude Code, verwijst naar AGENTS.md) met projectregels en sluit beide
#      uit via `.git/info/exclude` zodat `git status` schoon blijft.
#      - Wordt AGENTS.md door de repo zelf bijgehouden, dan blijft die
#        ongemoeid.
#      - Wijkt een bestaande lokale AGENTS.md af, dan wordt eerst een
#        back-up gemaakt (AGENTS.md.bak.<datum-tijd>).
#
# Randvoorwaarden en aannames:
#   - Draait op Omarchy (Arch Linux-basis met `omarchy-pkg-add`).
#   - Vermijdt de AUR; gebruikt uitsluitend officiële repositories en
#     officiële tool-installers.
#   - Verwacht een werkende SSH-sleutel op GitHub voor `git@github.com:...`.
#   - Werkt idempotent bij herhaald uitvoeren: bestaande pakketten worden niet
#     opnieuw geïnstalleerd, bestaande repo's niet vernietigd en lokale
#     aanpassingen aan AGENTS.md niet zonder back-up overschreven.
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

# De officiële installers plaatsen binaries in ~/.local/bin; zorg dat die map
# in deze sessie gevonden wordt.
LOCAL_BIN="$HOME/.local/bin"
case ":$PATH:" in
    *":$LOCAL_BIN:"*) ;;
    *) export PATH="$LOCAL_BIN:$PATH" ;;
esac

# Stap 1: Controleer basisgereedschap vóór netwerk- of pakketacties.
echo "==> 1. Basisvoorwaarden controleren..."
for cmd in git omarchy-pkg-add curl ssh pacman; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "FOUT: vereist commando '$cmd' niet gevonden." >&2
        exit 1
    fi
done

# Stap 2: Installeer alleen officiële Arch-pakketten (geen AUR).
echo "==> 2. Officiële Arch-pakketten installeren (geen AUR)..."
missing_pkgs=()
for pkg in github-cli ansible ansible-lint tmux; do
    if pacman -Qi "$pkg" >/dev/null 2>&1; then
        echo "Pakket '$pkg' is al geïnstalleerd."
    else
        missing_pkgs+=("$pkg")
    fi
done
if [ "${#missing_pkgs[@]}" -gt 0 ]; then
    omarchy-pkg-add "${missing_pkgs[@]}"
fi

# Stap 3: Installeer gekozen terminal-agents zonder AUR.
echo "==> 3. Gekozen terminal-agents installeren (zonder AUR)..."
if [ "$INSTALL_CLAUDE" -eq 1 ]; then
    if command -v claude >/dev/null 2>&1; then
        echo "Claude Code ('claude') is al aanwezig."
    else
        curl -fsSL https://claude.ai/install.sh | bash
        if ! command -v claude >/dev/null 2>&1; then
            echo "WAARSCHUWING: 'claude' is geïnstalleerd maar niet gevonden in PATH." >&2
        fi
    fi
fi

if [ "$INSTALL_CODEX" -eq 1 ]; then
    if command -v codex >/dev/null 2>&1; then
        echo "Codex CLI ('codex') is al aanwezig."
    else
        curl -fsSL https://chatgpt.com/codex/install.sh | sh
        if ! command -v codex >/dev/null 2>&1; then
            echo "WAARSCHUWING: 'codex' is geïnstalleerd maar niet gevonden in PATH." >&2
        fi
    fi
fi

# Stap 4: Verifieer zowel GitHub CLI (`gh`) als SSH-toegang tot github.com.
echo "==> 4. GitHub CLI en SSH-toegang controleren..."
if ! gh auth status >/dev/null 2>&1; then
    gh auth login
fi

# `ssh -T git@github.com` eindigt ook bij succes met exitcode 1. Daarom eerst de
# uitvoer opvangen en pas daarna controleren (anders breekt pipefail de check).
# BatchMode voorkomt hangen op een wachtwoordvraag; accept-new accepteert de
# host key van github.com bij de eerste verbinding.
ssh_out="$(ssh -T -o BatchMode=yes -o StrictHostKeyChecking=accept-new \
    git@github.com 2>&1 || true)"
if ! grep -q "successfully authenticated" <<<"$ssh_out"; then
    echo "FOUT: SSH-authenticatie naar github.com is niet actief." >&2
    echo "Uitvoer van ssh: $ssh_out" >&2
    exit 1
fi

# Stap 5: Kloon bij een schone map, of haal alleen remote refs op bij een
# bestaande Git-checkout zodat lokale branches en wijzigingen behouden blijven.
echo "==> 5. Repository klonen of status tonen in $PROJECT_DIR..."
mkdir -p "$(dirname "$PROJECT_DIR")"

if [ -d "$PROJECT_DIR/.git" ]; then
    git -C "$PROJECT_DIR" fetch --all --prune
    git -C "$PROJECT_DIR" status -sb
elif [ -e "$PROJECT_DIR" ] && [ ! -d "$PROJECT_DIR" ]; then
    echo "FOUT: $PROJECT_DIR bestaat al maar is geen map." >&2
    exit 1
elif [ -d "$PROJECT_DIR" ] && [ -n "$(ls -A "$PROJECT_DIR")" ]; then
    echo "FOUT: $PROJECT_DIR bestaat al en is niet leeg, maar is geen Git-repository." >&2
    exit 1
else
    git clone "$REPO_URL" "$PROJECT_DIR"
fi

# Stap 6: Plaats een lokale AGENTS.md (Codex) en CLAUDE.md (Claude Code) met
# repository-specifieke kaders en sluit ze uit in `.git/info/exclude` zodat
# `git status` schoon blijft.
echo "==> 6. Lokale AGENTS.md en CLAUDE.md aanmaken en uitsluiten in .git/info/exclude..."

EXCLUDE_FILE="$PROJECT_DIR/.git/info/exclude"
mkdir -p "$(dirname "$EXCLUDE_FILE")"
touch "$EXCLUDE_FILE"

add_exclude() {
    grep -qxF "$1" "$EXCLUDE_FILE" || echo "$1" >> "$EXCLUDE_FILE"
}

is_tracked() {
    git -C "$PROJECT_DIR" ls-files --error-unmatch "$1" >/dev/null 2>&1
}

AGENTS_FILE="$PROJECT_DIR/AGENTS.md"
AGENTS_TMP="$(mktemp)"
trap 'rm -f "$AGENTS_TMP"' EXIT

cat << 'EOF' > "$AGENTS_TMP"
# Projectregels voor debian13-infra

## Bestanden en doel
- `preseed.cfg`: Kale headless Debian 13 (Trixie) server. Geen desktop, geen Ansible-pull.
- `preseed-ansible.cfg`: Desktop-pc. Bouwt voort op dezelfde kale headless basis als `preseed.cfg` en maakt er via `ansible-pull` (`local.yml`, `first-boot-ansible.*`) een desktop van.
- `first-boot-ansible.sh` & `first-boot-ansible.service`: Systemd first-boot uitvoering van Ansible na installatie (alleen gebruikt door `preseed-ansible.cfg`).
- `local.yml` & `files/`: Playbook, rollen en configuratiebestanden die de headless basis tot desktop-pc maken.

## Technische kaders
- Doel-OS: Debian 13 (Trixie) met ext4 (geen Btrfs, geen Snaps, geen Flatpaks).
- Houd `preseed.cfg` en `preseed-ansible.cfg` synchroon voor de gedeelde headless basis, maar voeg nooit `ansible-pull` of desktoppakketten toe aan `preseed.cfg`.
- Desktopinrichting hoort in `local.yml`/`files/`, niet in de preseed-bestanden.
- Draai `ansible-pull` nooit direct in de `late_command` van de installer: dat gaf eerder een rood foutscherm in de Debian-installer. De `late_command` van `preseed-ansible.cfg` plaatst alleen `first-boot-ansible.sh` en activeert `first-boot-ansible.service`; Ansible draait pas bij de eerste echte boot.
- Alle Ansible-taken moeten idempotent zijn en ook veilig draaien wanneer de fact `ansible_is_chroot` true is (installatie vanuit chroot).

## Werkwijze en validatie
1. Werk nooit direct op `main`. Maak eerst een feature-branch aan (`git switch -c feat/<korte-naam>`).
2. Draai na wijzigingen in Ansible- of shellbestanden altijd:
   - `ansible-lint`
   - `ansible-playbook -i localhost, --syntax-check local.yml`
   - `bash -n first-boot-ansible.sh`
3. Los lint- of syntaxfouten zelfstandig op voordat je afrondt.
4. Toon aan het einde `git status`, `git diff --stat` en een korte samenvatting.
EOF

if is_tracked AGENTS.md; then
    echo "AGENTS.md wordt door de repository zelf bijgehouden; lokale versie niet aangepast."
else
    if [ -f "$AGENTS_FILE" ] && ! cmp -s "$AGENTS_TMP" "$AGENTS_FILE"; then
        backup="$AGENTS_FILE.bak.$(date +%Y%m%d-%H%M%S)"
        cp "$AGENTS_FILE" "$backup"
        echo "Bestaande AGENTS.md wijkt af; back-up gemaakt: $backup"
    fi
    cp "$AGENTS_TMP" "$AGENTS_FILE"
    add_exclude "AGENTS.md"
    add_exclude "AGENTS.md.bak.*"
fi

# Claude Code leest CLAUDE.md, niet AGENTS.md; laat het naar AGENTS.md verwijzen.
CLAUDE_FILE="$PROJECT_DIR/CLAUDE.md"
if is_tracked CLAUDE.md; then
    echo "CLAUDE.md wordt door de repository zelf bijgehouden; lokale versie niet aangepast."
elif [ ! -f "$CLAUDE_FILE" ]; then
    echo "@AGENTS.md" > "$CLAUDE_FILE"
    add_exclude "CLAUDE.md"
else
    echo "Lokale CLAUDE.md bestaat al; niet overschreven."
    add_exclude "CLAUDE.md"
fi

echo ""
echo "==> Klaar! Ga naar: cd $PROJECT_DIR"
echo "    Start bijv. met: claude   of   codex"
login_path="$(bash -lc 'echo "$PATH"' 2>/dev/null || true)"
if ! grep -qF ":$LOCAL_BIN:" <<<":$login_path:"; then
    echo "    Let op: $LOCAL_BIN staat niet standaard in je PATH."
    echo "    Voeg toe aan je shellconfig: export PATH=\"\$HOME/.local/bin:\$PATH\""
fi
