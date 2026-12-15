#!/usr/bin/env bash
# Descarga el estado cifrado de la rama "terraform-state" y lo descifra en infrastructure/terraform.tfstate.
# Uso (desde cualquier carpeta del repo, en Git Bash):
#   export TF_STATE_PASSPHRASE='...'
#   bash infrastructure/scripts/state-pull.sh
set -euo pipefail

RAMA="${TF_STATE_BRANCH:-terraform-state}"
: "${TF_STATE_PASSPHRASE:?Define la variable TF_STATE_PASSPHRASE con la contraseña del estado}"
cd "$(dirname "$0")/.." # carpeta infrastructure

if ! git ls-remote --exit-code --heads origin "$RAMA" > /dev/null; then
  echo "No existe la rama $RAMA en origin: todavía no se ha subido ningún estado." >&2
  exit 2
fi

git fetch -q origin "$RAMA"
cifrado=$(mktemp)
claro=$(mktemp)
trap 'rm -f "$cifrado" "$claro"' EXIT
git show "origin/$RAMA:terraform.tfstate.gpg" > "$cifrado"

# Se descifra a un temporal: si la contraseña es incorrecta, el estado local no se toca
gpg --batch --yes --quiet --pinentry-mode loopback --passphrase-fd 0 \
  --decrypt --output "$claro" "$cifrado" <<< "$TF_STATE_PASSPHRASE"

# Copia de seguridad del estado local antes de sobrescribirlo
if [ -f terraform.tfstate ]; then
  cp terraform.tfstate "terraform.tfstate.antes-de-pull"
fi
cp "$claro" terraform.tfstate

echo "Estado descargado de origin/$RAMA en $(pwd)/terraform.tfstate"
