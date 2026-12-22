#!/usr/bin/env bash
set -euo pipefail

REPO_URL="https://github.com/DistroHopp/rustni.git"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

if ! command -v dnf &>/dev/null; then
  echo -e "${RED}Ошибка: этот скрипт предназначен только для Fedora (dnf не найден).${NC}"
  exit 1
fi

echo "=== 1. Проверка Fedora и установка базовых утилит (git, git-lfs) ==="
if ! command -v dnf &>/dev/null; then
  echo -e "${RED}Ошибка: этот скрипт предназначен только для Fedora (dnf не найден).${NC}"
  exit 1
fi

sudo dnf install -y git git-lfs
git lfs install --skip-repo >/dev/null

echo "=== 2. Скачивание репозитория DistroHopp/rustni ==="
git clone --depth 1 "$REPO_URL" "$TMP_DIR/rustni"
cd "$TMP_DIR/rustni"
git lfs pull

echo "=== 3. Анализ системных библиотек для всех бинарников ==="
declare -A MISSING_LIBS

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
    [[ "$lib_name" == linux-vdso* || "$lib_name" == /lib64/ld-linux* ]] && continue

    if echo "$line" | grep -q "not found"; then
      echo -e "  ${YELLOW}[К УСТАНОВКЕ]${NC} $lib_name"
      MISSING_LIBS["$lib_name"]=1
    else
      echo -e "  ${GREEN}[УСТАНОВЛЕН]${NC}  $lib_name"
    fi
  done <<< "$ldd_out"
done

# Поиск и установка пакетов через DNF
if [ ${#MISSING_LIBS[@]} -gt 0 ]; then
  echo -e "\n=== 4. Поиск пакетов в репозиториях Fedora ==="
  declare -A PKGS_TO_INSTALL
  NOT_FOUND_LIBS=()

  for lib in "${!MISSING_LIBS[@]}"; do
    # Ищем строго 64-битный пакет в /usr/lib64, чтобы не зацепить i686 версии
    pkg=$(dnf repoquery -q --arch=x86_64 --whatprovides "/usr/lib64/$lib" --qf "%{name}" | head -n 1 || true)

    # Запасной поиск по любому пути, если библиотека лежит в подпапке (например, pipewire/fftw)
    if [ -z "$pkg" ]; then
      pkg=$(dnf repoquery -q --arch=x86_64 --whatprovides "*/$lib" --qf "%{name}" | head -n 1 || true)
    fi

    if [ -n "$pkg" ]; then
      echo -e "  ${GREEN}[НАЙДЕН]${NC} $lib -> пакет ${YELLOW}$pkg${NC}"
      PKGS_TO_INSTALL["$pkg"]=1
    else
      echo -e "  ${RED}[НЕ НАЙДЕН]${NC} $lib"
      NOT_FOUND_LIBS+=("$lib")
    fi
  done

  if [ ${#NOT_FOUND_LIBS[@]} -gt 0 ]; then
    echo -e "\n${RED}ОШИБКА: Не найдены пакеты для библиотек:${NC}"
    printf '  - %s\n' "${NOT_FOUND_LIBS[@]}"
    echo -e "${RED}Установка отменена, система не изменена.${NC}"
    exit 1
  fi

  echo -e "\n=== 5. Установка всех найденных пакетов ==="
  PKG_LIST=("${!PKGS_TO_INSTALL[@]}")
  sudo dnf install -y "${PKG_LIST[@]}"
else
  echo -e "\n${GREEN}Все системные библиотеки уже установлены!${NC}"
fi


echo -e "\n=== 6. Установка бинарников в /usr/local/bin ==="
for bin in bin/*/*; do
  if [ -f "$bin" ]; then
    echo "  -> Устанавливаю $(basename "$bin")"
    sudo install -m 0755 "$bin" "/usr/local/bin/$(basename "$bin")"
  fi
done
