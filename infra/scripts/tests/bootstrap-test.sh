#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MOCK_DIR="$(mktemp -d)"
trap 'rm -f "$MOCK_DIR/gh" "$MOCK_DIR/az" "$MOCK_DIR/az.log"; rmdir "$MOCK_DIR"' EXIT

cat > "$MOCK_DIR/gh" <<'EOF'
#!/usr/bin/env bash
if [[ "${MOCK_GH_FAILURE:-}" == "1" ]]; then
  exit 1
fi
printf 'Example\t123\tproject\t456\n'
EOF

cat > "$MOCK_DIR/az" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$MOCK_DIR/az.log"
case "$*" in
  "provider show "*) echo Registered ;;
  "ad app create "*) echo app-id ;;
  "ad sp create "*) echo sp-object-id ;;
  "account show "*) echo tenant-id ;;
esac
EOF

chmod +x "$MOCK_DIR/gh" "$MOCK_DIR/az"
export MOCK_DIR
export PATH="$MOCK_DIR:$PATH"

check_subjects() {
  local prefix="$1"
  : > "$MOCK_DIR/az.log"
  bash "$SCRIPT_DIR/bootstrap.sh" subscription Example/project \
    "$prefix:ref:refs/heads/main" > /dev/null
  for context in "ref:refs/heads/main" "pull_request" \
    "environment:infra-approval" "environment:production"; do
    grep -F "\"subject\": \"$prefix:$context\"" "$MOCK_DIR/az.log" > /dev/null
  done
}

check_subjects "repo:Example@123/project@456"
check_subjects "repo:Example/project"

: > "$MOCK_DIR/az.log"
for invalid_subject in \
  "repo:Example@123/project@999:ref:refs/heads/main" \
  "repo:Example@123/project@456:ref:refs/heads/feature" \
  "repository_owner:Example:repository:project"; do
  if bash "$SCRIPT_DIR/bootstrap.sh" subscription Example/project \
    "$invalid_subject" > /dev/null 2>&1; then
    echo "El subject incorrecto deberia rechazarse: $invalid_subject" >&2
    exit 1
  fi
  if [[ -s "$MOCK_DIR/az.log" ]]; then
    echo "No deben ejecutarse comandos Azure con un subject incorrecto." >&2
    exit 1
  fi
done

if MOCK_GH_FAILURE=1 bash "$SCRIPT_DIR/bootstrap.sh" subscription Example/project \
  "repo:Example@123/project@456:ref:refs/heads/main" > /dev/null 2>&1; then
  echo "Un error de GitHub deberia detener el bootstrap." >&2
  exit 1
fi
if [[ -s "$MOCK_DIR/az.log" ]]; then
  echo "No deben ejecutarse comandos Azure si falla la consulta a GitHub." >&2
  exit 1
fi

echo "Pruebas del bootstrap completadas."
