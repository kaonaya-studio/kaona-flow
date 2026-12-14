#!/bin/sh
# Crochet « pre-commit » facultatif : lance gitleaks sur ce qui est indexé, avant chaque commit.
#
# Installation (une fois par clone) :   sh scripts/gitleaks-pre-commit.sh --install
# Retrait :                              rm "$(git rev-parse --git-path hooks/pre-commit)"
#
# Si gitleaks n'est pas installé, le crochet le dit et laisse passer : la CI refera le contrôle.
# Installer gitleaks : https://github.com/gitleaks/gitleaks#installing

set -eu

if [ "${1:-}" = "--install" ]; then
  crochet=$(git rev-parse --git-path hooks/pre-commit)
  if [ -e "$crochet" ] && ! grep -q "gitleaks-pre-commit" "$crochet"; then
    echo "Un crochet pre-commit existe déjà ($crochet) : je n'y touche pas." >&2
    echo "Ajoutez-y une ligne : sh scripts/gitleaks-pre-commit.sh" >&2
    exit 1
  fi
  mkdir -p "$(dirname "$crochet")"
  # Le chemin est résolu au moment du commit : le crochet sert à tous les worktrees du dépôt.
  printf '#!/bin/sh\n# gitleaks-pre-commit\nexec sh "$(git rev-parse --show-toplevel)/scripts/gitleaks-pre-commit.sh"\n' > "$crochet"
  chmod +x "$crochet"
  echo "Crochet installé : $crochet"
  exit 0
fi

if ! command -v gitleaks >/dev/null 2>&1; then
  echo "gitleaks n'est pas installé : contrôle des secrets ignoré (la CI le fera)." >&2
  exit 0
fi

racine=$(git rev-parse --show-toplevel)
config="$racine/.gitleaks.toml"
[ -f "$config" ] || config=""

if gitleaks protect --help >/dev/null 2>&1; then
  gitleaks protect --staged --redact --no-banner ${config:+--config "$config"}
else
  gitleaks git --pre-commit --staged --redact --no-banner ${config:+--config "$config"}
fi
