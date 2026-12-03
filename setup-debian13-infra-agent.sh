cat << 'SCRIPT' > ~/setup-debian13-infra-agent.sh
#!/usr/bin/env bash
set -Eeuo pipefail

trap 'echo "FOUT op regel $LINENO bij commando: $BASH_COMMAND" >&2' ERR

REPO_URL="git@github.com:henrydenhengst/debian13-infra.git"
PROJECT_DIR="$HOME/projects/debian13-infra"

echo "==> 1. Basisvoorwaarden controleren..."
for cmd in git omarchy-pkg-add mise; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "FOUT: vereist commando '$cmd' niet gevonden." >&2
        exit 1
    fi
done

echo "==> 2. Officiële Arch-pakketten installeren (geen AUR)..."
for pkg in github-cli ansible ansible-lint tmux; do
    if ! pacman -Qi "$pkg" >/dev/null 2>&1; then
        omarchy-pkg-add "$pkg"
    else
        echo "Pakket '$pkg' is al geïnstalleerd."
    fi
done

echo "==> 3. Gemini CLI installeren in userspace via mise..."
mise use -g npm:@google/gemini-cli

echo "==> 4. GitHub CLI en SSH-toegang controleren..."
if ! gh auth status >/dev/null 2>&1; then
    gh auth login
fi

if ! ssh -T git@github.com 2>&1 | grep -q "successfully authenticated"; then
    echo "WAARSCHUWING: SSH-authenticatie naar github.com lijkt niet actief." >&2
    echo "Controleer je SSH-key (~/.ssh/) of voeg hem toe via: gh ssh-key add" >&2
    exit 1
fi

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
