#!/bin/zsh
# Installs the magicos zsh hook: copies shell/magicos.zsh to Application Support and sources it
# from ~/.zshrc (once; a backup of .zshrc is made). New terminal tabs pick it up automatically.
set -euo pipefail
cd "${0:A:h}/.."
DEST="$HOME/Library/Application Support/magicos"
mkdir -p "$DEST"
cp shell/magicos.zsh "$DEST/magicos.zsh"
LINE='[[ -f "$HOME/Library/Application Support/magicos/magicos.zsh" ]] && source "$HOME/Library/Application Support/magicos/magicos.zsh"'
touch ~/.zshrc
if grep -qF 'magicos/magicos.zsh' ~/.zshrc; then
  echo "✓ ~/.zshrc lädt den Hook bereits (Hook-Datei aktualisiert)."
else
  cp ~/.zshrc ~/.zshrc.before-magicos
  printf '\n# magicos: Befehlsverlauf für den Launcher\n%s\n' "$LINE" >> ~/.zshrc
  echo "✓ Hook in ~/.zshrc eingetragen (Backup: ~/.zshrc.before-magicos)."
fi
echo "  Wirkt in neuen Terminal-Tabs (oder: source ~/.zshrc)."
