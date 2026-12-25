#!/bin/sh
set -e

if [ "$(id -u)" -eq 0 ]; then
    echo "Ошибка: Запустите этот скрипт от имени вашего обычного пользователя, а не root."
    exit 1
fi

abort_not_installed() {
    echo ""
    echo "=================================================================="
    echo "ОШИБКА: Базовая настройка системы не выполнена!"
    echo "Причина: $1"
    echo ""
    echo "Сначала необходимо выполнить первый этап установки:"
    echo "  ./install.sh"
    echo "После этого перезагрузите систему (sudo reboot) и запустите"
    echo "setup-rustni.sh заново."
    echo "=================================================================="
    echo ""
    exit 1
}

echo ""
echo "=================================================================="
echo "=== Шаг 1: Проверка готовности базовой системы (install.sh) ==="
echo "=================================================================="

[ -f /etc/greetd/niri-greeter.kdl ] || abort_not_installed "не найден /etc/greetd/niri-greeter.kdl"
grep -q "pam_dumb_runtime_dir.so" /etc/pam.d/system-login || abort_not_installed "не настроен pam_dumb_runtime_dir.so в /etc/pam.d/system-login"
[ -L /var/service/seatd ] || abort_not_installed "служба seatd не активирована в /var/service"
[ -L /var/service/greetd ] || abort_not_installed "служба greetd не активирована в /var/service"

for pkg in niri greetd seatd pipewire git-lfs xlocate; do
    command -v "$pkg" >/dev/null 2>&1 || abort_not_installed "не установлена программа '$pkg'"
done

id -nG "$USER" | grep -qw "_seatd" || abort_not_installed "пользователь $USER не состоит в группе _seatd (возможно, не было перезагрузки после install.sh)"

echo "Проверка пройдена: базовая система готова."

echo ""
echo "=================================================================="
echo "=== Шаг 2: Подготовка бинарников (Git LFS) и аудит библиотек ==="
echo "=================================================================="

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BIN_SRC="$SCRIPT_DIR/bin"

if [ ! -d "$BIN_SRC" ]; then
    echo "Ошибка: Папка $BIN_SRC не найдена."
    exit 1
fi

echo "Проверяю и загружаю бинарники через git lfs pull..."
git -C "$SCRIPT_DIR" lfs install --local >/dev/null
git -C "$SCRIPT_DIR" lfs pull
echo "=================================================================="

if [ ! -d "$HOME/.cache/xlocate.git" ]; then
    echo "Загружаю индекс файлов репозитория Void (xlocate -S)..."
    xlocate -S
    echo "=================================================================="
fi

for binfile in $(find "$BIN_SRC" -type f | sort); do
    magic=$(od -An -tx1 -N4 "$binfile" 2>/dev/null | tr -d ' \n')
    if [ "$magic" = "7f454c46" ]; then
        rel_path="${binfile#$SCRIPT_DIR/}"
        echo ""
        echo "=================================================================="
        echo "Бинарник: $rel_path"
        echo "=================================================================="

        ldd "$binfile" 2>/dev/null | while IFS= read -r line; do
            case "$line" in
                *"linux-vdso.so"*|*"/lib64/ld-linux"*|*"/lib/ld-musl"*) continue ;;
            esac

            lib_name=$(echo "$line" | awk '{print $1}')

            if echo "$line" | grep -q "=> not found"; then
                pkg=$(xlocate "/$lib_name" 2>/dev/null | awk '{print $1}' | sed 's/-[0-9].*//' | head -n 1)
                if [ -n "$pkg" ]; then
                    printf "  [НЕ УСТАНОВЛЕНО] %-30s -> пакет: %s\n" "$lib_name" "$pkg"
                else
                    printf "  [НЕ НАЙДЕН]      %-30s -> нет в базе xlocate\n" "$lib_name"
                fi
            elif echo "$line" | grep -q "=> /"; then
                printf "  [УСТАНОВЛЕНО]    %s\n" "$lib_name"
            fi
        done
    fi
done

echo ""
echo "=================================================================="
echo "=== Аудит библиотек завершён! ==="
echo "=================================================================="
