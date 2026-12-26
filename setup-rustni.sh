#!/bin/sh
set -e

if [ "$(id -u)" -eq 0 ]; then
    echo "Ошибка: Запустите этот скрипт от имени вашего обычного пользователя, а не root."
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BIN_SRC="$SCRIPT_DIR/bin"
ASSETS_SRC="$SCRIPT_DIR/assets"
BIN_DEST="$HOME/.local/bin"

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

install_bin() {
    src="$1"
    name="$2"
    if [ ! -f "$src" ]; then
        echo "Ошибка: Не найден бинарник $src!"
        exit 1
    fi
    cp -f "$src" "$BIN_DEST/$name"
    chmod +x "$BIN_DEST/$name"
    echo "Установлен бинарник: $name -> $BIN_DEST/$name"
}

copy_asset() {
    src="$1"
    dest="$2"
    if [ ! -f "$src" ]; then
        echo "Ошибка: Не найден файл $src!"
        exit 1
    fi
    mkdir -p "$(dirname "$dest")"
    cp -f "$src" "$dest"
    echo "Скопирован файл: ${src#$SCRIPT_DIR/} -> $dest"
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

[ -d "$BIN_SRC" ] || { echo "Ошибка: Папка $BIN_SRC не найдена."; exit 1; }

echo "Проверяю и загружаю бинарники через git lfs pull..."
git -C "$SCRIPT_DIR" lfs install --local >/dev/null
git -C "$SCRIPT_DIR" lfs pull

if [ ! -d "$HOME/.cache/xlocate.git" ]; then
    echo "Загружаю индекс файлов репозитория Void (xlocate -S)..."
    xlocate -S
fi

PKGS_TO_INSTALL="wl-clipboard xdg-desktop-portal bubblewrap"
UNRESOLVED_LIBS=""

for binfile in $(find "$BIN_SRC" -type f | sort); do
    magic=$(od -An -tx1 -N4 "$binfile" 2>/dev/null | tr -d ' \n')
    if [ "$magic" = "7f454c46" ]; then
        rel_path="${binfile#$SCRIPT_DIR/}"
        missing_for_bin=$(ldd "$binfile" 2>/dev/null | awk '/=> not found/ {print $1}')

        echo ""
        echo "Бинарник: $rel_path"
        if [ -z "$missing_for_bin" ]; then
            echo "  Все динамические библиотеки (.so) уже установлены."
        else
            for lib_name in $missing_for_bin; do
                pkg=$(xlocate "/$lib_name" 2>/dev/null | awk '{print $1}' | grep -vE -- '-(32bit|devel)-[0-9]' | sed 's/-[0-9].*//' | head -n 1)
                if [ -n "$pkg" ]; then
                    printf "  [НЕ УСТАНОВЛЕНО] %-30s -> пакет: %s\n" "$lib_name" "$pkg"
                    case " $PKGS_TO_INSTALL " in
                        *" $pkg "*) ;;
                        *) PKGS_TO_INSTALL="$PKGS_TO_INSTALL $pkg" ;;
                    esac
                else
                    printf "  [НЕ НАЙДЕН]      %-30s -> нет в базе xlocate\n" "$lib_name"
                    case " $UNRESOLVED_LIBS " in
                        *" $lib_name "*) ;;
                        *) UNRESOLVED_LIBS="$UNRESOLVED_LIBS $lib_name" ;;
                    esac
                fi
            done
        fi
    fi
done

echo ""
echo "=================================================================="
echo "=== Шаг 3: Установка системных зависимостей ==="
echo "=================================================================="

echo "Устанавливаю пакеты: $PKGS_TO_INSTALL"
sudo xbps-install -Sy $PKGS_TO_INSTALL

if [ -n "$UNRESOLVED_LIBS" ]; then
    echo ""
    echo "ВНИМАНИЕ! Для следующих библиотек пакеты не найдены в репозитории:"
    echo " $UNRESOLVED_LIBS"
fi

echo ""
echo "=================================================================="
echo "=== Шаг 4: Настройка Niri ==="
echo "=================================================================="

NIRI_CFG_DEST="$HOME/.config/niri/config.kdl"
if [ -f "$NIRI_CFG_DEST" ]; then
    cp -f "$NIRI_CFG_DEST" "${NIRI_CFG_DEST}.bak"
    echo "Создана резервная копия текущего конфига: ${NIRI_CFG_DEST}.bak"
fi
copy_asset "$ASSETS_SRC/niri/config.kdl" "$NIRI_CFG_DEST"

echo ""
echo "=================================================================="
echo "=== Шаг 5: Установка Wayle (бинарники и иконки) ==="
echo "=================================================================="

mkdir -p "$BIN_DEST"

for bin_name in wayle wayle-settings; do
    install_bin "$BIN_SRC/wayle/$bin_name" "$bin_name"
done

for rc_file in "$HOME/.profile" "$HOME/.bashrc"; do
    if [ -f "$rc_file" ] || [ "$rc_file" = "$HOME/.profile" ]; then
        if ! grep -qs '\.local/bin' "$rc_file"; then
            echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$rc_file"
            echo "Путь ~/.local/bin добавлен в $rc_file"
        fi
    fi
done

if [ -d "$ASSETS_SRC/wayle/icons" ]; then
    mkdir -p "$HOME/.local/share/wayle/icons"
    cp -rf "$ASSETS_SRC/wayle/icons/"* "$HOME/.local/share/wayle/icons/"
    echo "Иконки скопированы: assets/wayle/icons -> ~/.local/share/wayle/icons"
else
    echo "Ошибка: Не найдена папка $ASSETS_SRC/wayle/icons!"
    exit 1
fi

echo ""
echo "=================================================================="
echo "=== Шаг 6: Установка Raffi ==="
echo "=================================================================="

install_bin "$BIN_SRC/raffi/raffi" "raffi"
copy_asset "$ASSETS_SRC/raffi/raffi.yaml" "$HOME/.config/raffi/raffi.yaml"

echo ""
echo "=================================================================="
echo "=== Шаг 7: Установка xdg-desktop-portal-gpui ==="
echo "=================================================================="

XDG_ASSETS_SRC="$ASSETS_SRC/xdg"

install_bin "$BIN_SRC/xdg/xdg-desktop-portal-gpui" "xdg-desktop-portal-gpui"

[ -f "$XDG_ASSETS_SRC/gpui.portal" ] || { echo "Ошибка: Не найден $XDG_ASSETS_SRC/gpui.portal!"; exit 1; }
sudo mkdir -p /usr/share/xdg-desktop-portal/portals
sudo cp -f "$XDG_ASSETS_SRC/gpui.portal" /usr/share/xdg-desktop-portal/portals/gpui.portal
echo "Установлен дескриптор: /usr/share/xdg-desktop-portal/portals/gpui.portal"

DBUS_SVC_DEST="$HOME/.local/share/dbus-1/services/org.freedesktop.impl.portal.desktop.gpui.service"
copy_asset "$XDG_ASSETS_SRC/org.freedesktop.impl.portal.desktop.gpui.service" "$DBUS_SVC_DEST"
sed -i '/^SystemdService=/d' "$DBUS_SVC_DEST"
sed -i "s|^Exec=.*|Exec=$BIN_DEST/xdg-desktop-portal-gpui|" "$DBUS_SVC_DEST"

[ -f "$XDG_ASSETS_SRC/config.toml" ] && copy_asset "$XDG_ASSETS_SRC/config.toml" "$HOME/.config/xdg-desktop-portal-gpui/config.toml"

if [ -d "$XDG_ASSETS_SRC/icons" ]; then
    mkdir -p "$HOME/.local/share/xdg-desktop-portal-gpui/icons"
    cp -rf "$XDG_ASSETS_SRC/icons/"* "$HOME/.local/share/xdg-desktop-portal-gpui/icons/"
    echo "Иконки скопированы: ~/.local/share/xdg-desktop-portal-gpui/icons/"
fi

mkdir -p "$HOME/.config/xdg-desktop-portal"
cat > "$HOME/.config/xdg-desktop-portal/niri-portals.conf" << 'EOF'
[preferred]
default=gpui;
EOF
echo "Настроена маршрутизация: ~/.config/xdg-desktop-portal/niri-portals.conf"

echo ""
echo "=================================================================="
echo "=== Шаг 8: Установка файлового менеджера Strata ==="
echo "=================================================================="

STRATA_ASSETS_SRC="$ASSETS_SRC/strata"

install_bin "$BIN_SRC/strata/strata" "strata"

if [ -f "$STRATA_ASSETS_SRC/io.github.lgse.Strata.svg" ]; then
    copy_asset "$STRATA_ASSETS_SRC/io.github.lgse.Strata.svg" "$HOME/.local/share/icons/hicolor/scalable/apps/io.github.lgse.Strata.svg"
    ln -sf "io.github.lgse.Strata.svg" "$HOME/.local/share/icons/hicolor/scalable/apps/strata.svg"
fi

STRATA_DESKTOP_SRC=$(find "$STRATA_ASSETS_SRC" -maxdepth 1 -name "*.desktop" | head -n 1)
if [ -n "$STRATA_DESKTOP_SRC" ] && [ -f "$STRATA_DESKTOP_SRC" ]; then
    STRATA_DESKTOP_NAME="$(basename "$STRATA_DESKTOP_SRC")"
    STRATA_DESKTOP_DEST="$HOME/.local/share/applications/$STRATA_DESKTOP_NAME"
    copy_asset "$STRATA_DESKTOP_SRC" "$STRATA_DESKTOP_DEST"
    sed -i "s|/usr/bin/strata|$BIN_DEST/strata|g; s|^Exec=strata|Exec=$BIN_DEST/strata|" "$STRATA_DESKTOP_DEST"
else
    echo "Ошибка: Не найден .desktop файл в $STRATA_ASSETS_SRC!"
    exit 1
fi

if [ -f "$STRATA_ASSETS_SRC/io.github.lgse.Strata.FileManager1.service" ]; then
    STRATA_DBUS_DEST="$HOME/.local/share/dbus-1/services/io.github.lgse.Strata.FileManager1.service"
    copy_asset "$STRATA_ASSETS_SRC/io.github.lgse.Strata.FileManager1.service" "$STRATA_DBUS_DEST"
    sed -i "s|/usr/bin/strata|$BIN_DEST/strata|g; s|^Exec=strata|Exec=$BIN_DEST/strata|" "$STRATA_DBUS_DEST"
fi

if command -v xdg-mime >/dev/null 2>&1; then
    xdg-mime default "$STRATA_DESKTOP_NAME" inode/directory
    echo "Strata назначен файловым менеджером по умолчанию ($STRATA_DESKTOP_NAME)"
fi

echo ""
echo "=================================================================="
echo "=== Шаг 9: Настройка GTK, крышки ноутбука и питания без пароля ==="
echo "=================================================================="

if command -v gsettings >/dev/null 2>&1; then
    gsettings set org.gnome.desktop.wm.preferences button-layout ':'
    echo "Кнопки заголовков окон GTK скрыты."
fi

sudo sh -s << 'EOF'
set -e

# 1. Отключение сна при закрытии крышки в acpid
HANDLER="/etc/acpi/handler.sh"
if [ -f "$HANDLER" ]; then
    [ ! -f "${HANDLER}.bak" ] && cp "$HANDLER" "${HANDLER}.bak"

    sed -i '/^[[:space:]]*button\/lid)/,/^[[:space:]]*esac/ {
        s/^\([[:space:]]*\)\(zzz\b\)/\1# \2/
        s/^\([[:space:]]*\)\(logger "LID\)/\1# \2/
    }' "$HANDLER"

    if sv status acpid >/dev/null 2>&1; then
        sv restart acpid
    fi
    echo "Поведение крышки в acpid обновлено."
fi

# 2. Управление питанием (reboot, poweroff, zzz) без пароля и префикса sudo
mkdir -p /etc/sudoers.d /usr/local/bin

cat > /etc/sudoers.d/power.tmp << 'SUDO_EOF'
%wheel ALL=(ALL) NOPASSWD: /usr/bin/reboot, /usr/bin/poweroff, /usr/bin/zzz
SUDO_EOF
chmod 0440 /etc/sudoers.d/power.tmp

if visudo -cf /etc/sudoers.d/power.tmp >/dev/null 2>&1; then
    mv -f /etc/sudoers.d/power.tmp /etc/sudoers.d/power
else
    rm -f /etc/sudoers.d/power.tmp
    echo "Ошибка: Некорректный синтаксис sudoers!"
    exit 1
fi

for cmd in reboot poweroff zzz; do
    printf '#!/bin/sh\nexec /usr/bin/sudo /usr/bin/%s "$@"\n' "$cmd" > "/usr/local/bin/$cmd"
    chmod 0755 "/usr/local/bin/$cmd"
done
echo "Обёртки питания (reboot, poweroff, zzz) установлены в /usr/local/bin."
EOF

echo ""
echo "=================================================================="
echo "=== Установка rustni полностью завершена! ==="
echo "=================================================================="
