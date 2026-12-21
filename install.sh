#!/usr/bin/env bash
set -euo pipefail

REPO_URL="https://github.com/DistroHopp/rustni.git"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

echo "=== 1. Скачивание репозитория DistroHopp/rustni ==="
git clone --depth 1 "$REPO_URL" "$TMP_DIR/rustni"
cd "$TMP_DIR/rustni"
git lfs pull

echo "=== 2. Проверка системных библиотек для всех бинарников в bin/ ==="
for bin in bin/*/*; do
  [ -f "$bin" ] || continue

  echo -e "\nПрограмма: ${YELLOW}$(basename "$bin")${NC} ($bin)"

  ldd_out=$(ldd "$bin" 2>/dev/null || true)

  if [ -z "$ldd_out" ] || echo "$ldd_out" | grep -q "not a dynamic executable"; then
    echo -e "  ${GREEN}[СТАТИЧЕСКИЙ]${NC} Внешние библиотеки не требуются"
    continue
  fi

  while IFS= read -r line; do
    lib_name=$(echo "$line" | awk '{print $1}')

    # Пропускаем системную виртуальную библиотеку ядра Linux и загрузчик
    [[ "$lib_name" == linux-vdso* || "$lib_name" == /lib64/ld-linux* ]] && continue

    if echo "$line" | grep -q "not found"; then
      echo -e "  ${YELLOW}[К УСТАНОВКЕ]${NC} $lib_name"
    else
      echo -e "  ${GREEN}[УСТАНОВЛЕН]${NC}  $lib_name"
    fi
  done <<< "$ldd_out"
done
