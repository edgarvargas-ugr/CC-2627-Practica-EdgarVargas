#!/usr/bin/env bash
# Cifra infrastructure/terraform.tfstate (AES256) y lo sube a la rama "terraform-state" del repositorio.
# El estado en claro nunca se sube: contiene contraseñas y cadenas de conexión.
# Uso (después de cada terraform apply / destroy, en Git Bash):
#   export TF_STATE_PASSPHRASE='...'
#   bash infrastructure/scripts/state-push.sh
# Opcional: APPLY_OK_SHA=<commit> guarda además ultimo-apply-ok.txt (commit con el último apply correcto),
# que usa el CD para revertir la infraestructura a ese código si un apply posterior falla.
set -euo pipefail

RAMA="${TF_STATE_BRANCH:-terraform-state}"
: "${TF_STATE_PASSPHRASE:?Define la variable TF_STATE_PASSPHRASE con la contraseña del estado}"
cd "$(dirname "$0")/.." # carpeta infrastructure
[ -f terraform.tfstate ] || { echo "No hay terraform.tfstate en $(pwd)" >&2; exit 1; }

# Se trabaja en un worktree temporal para no tocar la rama actual
tmp=$(mktemp -d)
trap 'git worktree remove --force "$tmp" > /dev/null 2>&1 || true; rm -rf "$tmp"' EXIT

if git ls-remote --exit-code --heads origin "$RAMA" > /dev/null; then
  git fetch -q origin "$RAMA"
  git worktree add -q --detach "$tmp" "origin/$RAMA"
else
  # Primera vez: rama huérfana, sin el código del proyecto
  git worktree add -q --detach "$tmp"
  git -C "$tmp" checkout -q --orphan "$RAMA"
  git -C "$tmp" rm -rq --cached .
  git -C "$tmp" clean -fdq
fi

# El cifrado cambia en cada ejecución (sal aleatoria): se compara el contenido descifrado
if [ -f "$tmp/terraform.tfstate.gpg" ] \
   && gpg --batch --quiet --pinentry-mode loopback --passphrase-fd 0 --decrypt "$tmp/terraform.tfstate.gpg" \
        <<< "$TF_STATE_PASSPHRASE" 2> /dev/null | cmp -s - terraform.tfstate; then
  echo "El estado no cambió."
else
  gpg --batch --yes --quiet --pinentry-mode loopback --passphrase-fd 0 \
    --symmetric --cipher-algo AES256 \
    --output "$tmp/terraform.tfstate.gpg" terraform.tfstate <<< "$TF_STATE_PASSPHRASE"
  git -C "$tmp" add terraform.tfstate.gpg
fi

if [ -n "${APPLY_OK_SHA:-}" ]; then
  echo "$APPLY_OK_SHA" > "$tmp/ultimo-apply-ok.txt"
  git -C "$tmp" add ultimo-apply-ok.txt
fi

if git -C "$tmp" diff --cached --quiet; then
  echo "El estado no cambió; no hay nada que subir."
  exit 0
fi
git -C "$tmp" commit -q -m "chore(state): estado de Terraform cifrado (${STATE_MOTIVO:-actualización manual})"
git -C "$tmp" push -q origin "HEAD:refs/heads/$RAMA"
echo "Estado cifrado subido a origin/$RAMA"
