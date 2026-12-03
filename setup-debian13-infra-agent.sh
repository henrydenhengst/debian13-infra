#!/usr/bin/env bash
# ==============================================================================
# Script:      setup-debian13-infra-agent.sh
# Doel:        Richt op Omarchy een lokale werkplek in waar terminal AI-agents
#              (Claude Code en Codex CLI) zelfstandig doorwerken aan de
#              repository `henrydenhengst/debian13-infra`, en hun werk opleveren
#              als pull request. Jij test het resultaat en brengt het naar
#              productie door de pull request op GitHub te mergen naar `main`.
#
# Wat dit script doet:
#   1. Controleert of vereiste basiscommando's (`git`, `omarchy-pkg-add`,
#      `curl`, `ssh`, `pacman`) beschikbaar zijn.
#   2. Installeert ontbrekende officiële Arch-pakketten (`github-cli`, `ansible`,
#      `ansible-lint`, `shellcheck`, `tmux`) via `omarchy-pkg-add` (zonder AUR).
#   3. Installeert optioneel `claude` (Claude Code) en/of `codex` (Codex CLI)
#      via hun officiële installatiescripts en zorgt dat `~/.local/bin` in
#      PATH staat.
#   4. Controleert GitHub CLI-authenticatie (`gh`) en SSH-toegang tot
#      `git@github.com` voor klonen, pushen en pull requests.
#   5. Kloont de repository naar `$PROJECT_DIR`, of haalt bij een bestaande
#      checkout alleen remote refs op (`fetch`); lokaal werk blijft behouden.
#   6. Genereert een lokale `AGENTS.md` (Codex) en `CLAUDE.md` (Claude Code,
#      verwijst naar AGENTS.md) met projectregels en werkwijze, en sluit ze uit
#      via `.git/info/exclude`.
#   7. Zet een lokale Git pre-push hook die pushen naar `main` blokkeert, zodat
#      geen enkele agent productie kan aanpassen; alleen jouw merge op GitHub
#      brengt iets naar `main`.
#   8. Geeft de agents vooraf toestemming voor het normale werk zodat ze kunnen
#      doorwerken:
#      - Claude Code: `.claude/settings.local.json` (bestanden bewerken,
#        checks, commit, push naar feature-branch, PR openen; merge, force-push
#        en push naar main geweigerd).
#      - Codex: starter `codex-debian13` in `~/.local/bin`.
#
# Randvoorwaarden en aannames:
#   - Draait op Omarchy (Arch Linux-basis met `omarchy-pkg-add`).
#   - Vermijdt de AUR; alleen officiële repositories en tool-installers.
#   - Verwacht een werkende SSH-sleutel op GitHub voor `git@github.com:...`.
#   - Idempotent: bestaande pakketten, checkouts, eigen hooks en eigen
#     instellingen worden niet zonder back-up of melding overschreven.
#
# Gebruik:
#   chmod +x ~/setup-debian13-infra-agent.sh
#   ~/setup-debian13-infra-agent.sh
#   Daarna:  cd ~/projects/debian13-infra && claude
#      of:   codex-debian13
#
# Werkwijze:
#   - De agent maakt een feature-branch, voert de wijziging door, draait de
#     checks, commit, pusht de branch en opent een pull request met
#     testinstructies.
#   - Jij test volgens die instructies (bijv. in een test-VM).
#   - Werkt het, dan merge je de pull request op GitHub: dat is productie,
#     want freeboot.nl en ansible-pull gebruiken `main`.
#   - Optioneel: laat een tweede model (de andere CLI of DeepSeek) de pull
#     request kritisch nalezen (`gh pr diff <nr>`), vooral bij schijf-/LVM-
#     logica en het first-boot-gedrag.
#
# Foutopsporing:
#   - Bij een fout meldt de ERR-trap direct het regelnummer en commando.
#   - Faalt de SSH-check, controleer dan je SSH-agent/key (~/.ssh/) of voeg
#     je sleutel toe via `gh ssh-key add`.
#   - Bestaat `$PROJECT_DIR` al zonder `.git`, dan stopt het script bewust.
#   - Wil je zelf vanuit deze checkout naar `main` pushen, gebruik dan
#     `git push --no-verify` (de pre-push hook blokkeert het anders).
# ==============================================================================

set -Eeuo pipefail

trap 'echo "FOUT op regel $LINENO bij commando: $BASH_COMMAND" >&2' ERR

# Doel-repository en lokale werkmap op Omarchy.
REPO_URL="git@github.com:henrydenhengst/debian13-infra.git"
PROJECT_DIR="$HOME/projects/debian13-infra"

# Schakelaars voor CLI-agents (1 = installeren indien nog niet aanwezig, 0 = uit).
INSTALL_CLAUDE=1
INSTALL_CODEX=1

# Codex beschermt `.git` standaard als alleen-lezen in zijn sandbox. Daardoor
# vraagt Codex om toestemming bij commit en push (verder werkt hij door).
# Zet op 1 om Codex zonder sandbox en zonder vragen te laten werken; de
# pre-push hook blijft pushen naar `main` blokkeren.
CODEX_ZONDER_SANDBOX=0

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
for pkg in github-cli ansible ansible-lint shellcheck tmux; do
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

# Hulpfuncties voor stap 6 t/m 8.
EXCLUDE_FILE="$PROJECT_DIR/.git/info/exclude"
mkdir -p "$(dirname "$EXCLUDE_FILE")"
touch "$EXCLUDE_FILE"

add_exclude() {
    grep -qxF "$1" "$EXCLUDE_FILE" || echo "$1" >> "$EXCLUDE_FILE"
}

is_tracked() {
    git -C "$PROJECT_DIR" ls-files --error-unmatch "$1" >/dev/null 2>&1
}

# Schrijft $2 (tijdelijk bestand) naar $1; maakt eerst een back-up als $1 al
# bestaat en afwijkt.
install_with_backup() {
    local target="$1" source="$2" backup
    if [ -f "$target" ] && ! cmp -s "$source" "$target"; then
        backup="$target.bak.$(date +%Y%m%d-%H%M%S)"
        cp "$target" "$backup"
        echo "Bestaande $(basename "$target") wijkt af; back-up gemaakt: $backup"
    fi
    cp "$source" "$target"
}

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

# Stap 6: Plaats een lokale AGENTS.md (Codex) en CLAUDE.md (Claude Code) met
# projectregels en werkwijze, en sluit ze uit in `.git/info/exclude`.
echo "==> 6. Lokale AGENTS.md en CLAUDE.md aanmaken en uitsluiten in .git/info/exclude..."

cat << 'EOF' > "$TMP_DIR/AGENTS.md"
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

## Productie
- `main` is productie: freeboot.nl serveert de preseed-bestanden en `ansible-pull` haalt `main` op. Alles wat op `main` komt, komt direct op nieuw geïnstalleerde pc's.
- Alleen de eigenaar brengt iets naar productie, door een pull request na eigen tests op GitHub te mergen.

## Werkwijze: zelfstandig doorwerken tot een pull request
1. Begin vanaf de actuele `main` op een nieuwe feature-branch:
   `git fetch origin && git switch -c feat/<korte-naam> origin/main`
2. Werk zelfstandig door. Vraag niet om bevestiging voor normale stappen (bestanden lezen/aanpassen, checks draaien, committen, de feature-branch pushen, een pull request openen). Stop en vraag alleen als de opdracht onduidelijk of tegenstrijdig is, of als een stap niet terug te draaien is.
3. Draai na wijzigingen altijd de checks en los fouten zelf op:
   - `ansible-lint`
   - `ansible-playbook -i localhost, --syntax-check local.yml`
   - `bash -n first-boot-ansible.sh` en `shellcheck first-boot-ansible.sh`
   - `bash -n` en `shellcheck` voor elk ander gewijzigd shellscript
4. Commit in kleine, logische stappen met een duidelijke Nederlandse commitboodschap.
5. Push de feature-branch: `git push -u origin feat/<korte-naam>`
6. Open een pull request naar `main` met `gh pr create --base main` en vermeld daarin:
   - **Wat en waarom**: welke wijziging, welk probleem het oplost.
   - **Checks**: welke checks gedraaid zijn en met welk resultaat.
   - **Zo test je het**: concrete stappen om het resultaat te testen, met de branchnaam erin. Voor wijzigingen aan `local.yml`/`files/` bijvoorbeeld op een test-VM met de kale headless basis (`preseed.cfg`):
     `sudo ansible-pull -U https://github.com/henrydenhengst/debian13-infra.git -C feat/<korte-naam> local.yml -e desktop_user=freeboot`
     Geef bij wijzigingen aan preseed-bestanden of first-boot aan hoe de branchversie getest kan worden zonder `main` te gebruiken.
   - **Risico's**: wat er mis kan gaan en waar de tester op moet letten.
7. Sluit af met de link naar de pull request, `git status` en een korte samenvatting.

## Nooit doen
- Nooit naar `main` pushen, nooit een pull request mergen (`gh pr merge`), nooit `--force` of `--no-verify` gebruiken.
- Nooit hooks of `.git/`-bestanden aanpassen.
- Nooit `sudo` gebruiken of iets buiten deze repository wijzigen.
EOF

AGENTS_FILE="$PROJECT_DIR/AGENTS.md"
if is_tracked AGENTS.md; then
    echo "AGENTS.md wordt door de repository zelf bijgehouden; lokale versie niet aangepast."
else
    install_with_backup "$AGENTS_FILE" "$TMP_DIR/AGENTS.md"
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

# Stap 7: Pre-push hook die pushen naar `main` blokkeert. Deze geldt voor elke
# agent en elk commando in deze checkout, ook als een agent zijn eigen regels
# negeert. Een bestaande, eigen pre-push hook wordt niet overschreven.
echo "==> 7. Pre-push hook plaatsen die pushen naar main blokkeert..."
HOOK_MARKER="# debian13-infra: blokkeer push naar main"
HOOK_FILE="$(git -C "$PROJECT_DIR" rev-parse --git-path hooks)/pre-push"
case "$HOOK_FILE" in
    /*) ;;
    *) HOOK_FILE="$PROJECT_DIR/$HOOK_FILE" ;;
esac
mkdir -p "$(dirname "$HOOK_FILE")"

cat << EOF > "$TMP_DIR/pre-push"
#!/usr/bin/env bash
$HOOK_MARKER
# Productie (main) wordt alleen bijgewerkt via een gemergde pull request op GitHub.
while read -r local_ref local_sha remote_ref remote_sha; do
    if [ "\$remote_ref" = "refs/heads/main" ]; then
        echo "GEWEIGERD: pushen naar main is geblokkeerd. Push een feature-branch en open een pull request." >&2
        exit 1
    fi
done
exit 0
EOF

if [ -f "$HOOK_FILE" ] && ! grep -qF "$HOOK_MARKER" "$HOOK_FILE"; then
    echo "WAARSCHUWING: er staat al een eigen pre-push hook ($HOOK_FILE); niet overschreven." >&2
    echo "             Pushen naar main is daardoor NIET technisch geblokkeerd." >&2
else
    cp "$TMP_DIR/pre-push" "$HOOK_FILE"
    chmod +x "$HOOK_FILE"
fi

# Stap 8: Vooraf toestemming voor het normale werk, zodat de agents doorwerken.
echo "==> 8. Toestemmingen voor Claude Code en Codex instellen..."

# Claude Code: projectinstellingen (lokaal, niet in git).
mkdir -p "$PROJECT_DIR/.claude"
CLAUDE_SETTINGS="$PROJECT_DIR/.claude/settings.local.json"
cat << 'EOF' > "$TMP_DIR/settings.local.json"
{
  "permissions": {
    "defaultMode": "acceptEdits",
    "allow": [
      "Bash(git status *)",
      "Bash(git diff *)",
      "Bash(git log *)",
      "Bash(git show *)",
      "Bash(git branch *)",
      "Bash(git fetch *)",
      "Bash(git switch *)",
      "Bash(git checkout -b *)",
      "Bash(git add *)",
      "Bash(git commit *)",
      "Bash(git push *)",
      "Bash(ansible-lint *)",
      "Bash(ansible-playbook -i localhost, --syntax-check *)",
      "Bash(ansible-playbook --syntax-check *)",
      "Bash(bash -n *)",
      "Bash(shellcheck *)",
      "Bash(gh pr create *)",
      "Bash(gh pr view *)",
      "Bash(gh pr list *)",
      "Bash(gh pr diff *)",
      "Bash(gh pr edit *)",
      "Bash(gh pr checks *)"
    ],
    "deny": [
      "Bash(git push origin main *)",
      "Bash(git push --force *)",
      "Bash(git push -f *)",
      "Bash(git push --no-verify *)",
      "Bash(git reset --hard *)",
      "Bash(gh pr merge *)",
      "Bash(sudo *)",
      "Edit(**/.git/**)"
    ]
  }
}
EOF

if is_tracked .claude/settings.local.json; then
    echo "WAARSCHUWING: .claude/settings.local.json staat in git; niet aangepast." >&2
elif [ -f "$CLAUDE_SETTINGS" ] && ! cmp -s "$TMP_DIR/settings.local.json" "$CLAUDE_SETTINGS"; then
    # Een bestaand bestand kan eigen regels bevatten ("niet meer vragen"):
    # niet overschrijven, wel melden.
    echo "Bestaande $CLAUDE_SETTINGS niet overschreven."
    echo "  Voorgestelde versie staat in: $CLAUDE_SETTINGS.voorstel"
    cp "$TMP_DIR/settings.local.json" "$CLAUDE_SETTINGS.voorstel"
    add_exclude ".claude/settings.local.json.voorstel"
else
    cp "$TMP_DIR/settings.local.json" "$CLAUDE_SETTINGS"
fi
add_exclude ".claude/settings.local.json"

# Codex: starter die in de projectmap opent met de juiste instellingen.
mkdir -p "$LOCAL_BIN"
if [ "$CODEX_ZONDER_SANDBOX" -eq 1 ]; then
    CODEX_FLAGS='--dangerously-bypass-approvals-and-sandbox'
else
    CODEX_FLAGS='--sandbox workspace-write --ask-for-approval on-request -c sandbox_workspace_write.network_access=true'
fi

cat << EOF > "$TMP_DIR/codex-debian13"
#!/usr/bin/env bash
# Start Codex in debian13-infra (gemaakt door setup-debian13-infra-agent.sh).
cd "$PROJECT_DIR" || exit 1
exec codex $CODEX_FLAGS "\$@"
EOF
install_with_backup "$LOCAL_BIN/codex-debian13" "$TMP_DIR/codex-debian13"
chmod +x "$LOCAL_BIN/codex-debian13"

echo ""
echo "==> Klaar!"
echo "    Claude Code:  cd $PROJECT_DIR && claude"
echo "    Codex:        codex-debian13"
echo "    De agent levert op als pull request; jij test en merget op GitHub (= productie)."
login_path="$(bash -lc 'echo "$PATH"' 2>/dev/null || true)"
if ! grep -qF ":$LOCAL_BIN:" <<<":$login_path:"; then
    echo "    Let op: $LOCAL_BIN staat niet standaard in je PATH."
    echo "    Voeg toe aan je shellconfig: export PATH=\"\$HOME/.local/bin:\$PATH\""
fi
