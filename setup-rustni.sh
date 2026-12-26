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

PKGS_TO_INSTALL=""
UNRESOLVED_LIBS=""

for binfile in $(find "$BIN_SRC" -type f | sort); do
    magic=$(od -An -tx1 -N4 "$binfile" 2>/dev/null | tr -d ' \n')
    if [ "$magic" = "7f454c46" ]; then
        rel_path="${binfile#$SCRIPT_DIR/}"
        echo ""
        echo "=================================================================="
        echo "Бинарник: $rel_path"
        echo "=================================================================="

        missing_for_bin=$(ldd "$binfile" 2>/dev/null | awk '/=> not found/ {print $1}')

        if [ -z "$missing_for_bin" ]; then
            echo "  Все динамические библиотеки (.so) уже установлены!"
        else
            for lib_name in $missing_for_bin; do
                pkg=$(xlocate "/$lib_name" 2>/dev/null | awk '{print $1}' | sed 's/-[0-9].*//' | head -n 1)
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
echo "=== Шаг 3: Установка недостающих системных библиотек ==="
echo "=================================================================="

if [ -n "$PKGS_TO_INSTALL" ]; then
    echo "К установке подготовлены пакеты:$PKGS_TO_INSTALL"
    echo "=================================================================="
    sudo xbps-install -Sy $PKGS_TO_INSTALL
else
    echo "Все необходимые пакеты для бинарников из bin/ уже установлены!"
fi

if [ -n "$UNRESOLVED_LIBS" ]; then
    echo ""
    echo "=================================================================="
    echo "ВНИМАНИЕ! Для следующих библиотек пакеты не найдены в репозитории:"
    echo " $UNRESOLVED_LIBS"
    echo "=================================================================="
fi

echo ""
echo "=================================================================="
echo "=== Шаг 4: Установка Wayle (бинарники и иконки) ==="
echo "=================================================================="

BIN_DEST="$HOME/.local/bin"
ASSETS_SRC="$SCRIPT_DIR/assets"
WAYLE_ICONS_DEST="$HOME/.local/share/wayle/icons"

mkdir -p "$BIN_DEST"

for bin_name in wayle wayle-settings; do
    src_file="$BIN_SRC/wayle/$bin_name"
    if [ -f "$src_file" ]; then
        cp -f "$src_file" "$BIN_DEST/$bin_name"
        chmod +x "$BIN_DEST/$bin_name"
        echo "Установлен бинарник: $bin_name -> $BIN_DEST/$bin_name"
    else
        echo "Ошибка: Не найден файл $src_file!"
        exit 1
    fi
done

if ! grep -qs '\.local/bin' "$HOME/.profile"; then
    echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$HOME/.profile"
    echo "Путь ~/.local/bin добавлен в ~/.profile"
fi

if [ -f "$HOME/.bashrc" ] && ! grep -qs '\.local/bin' "$HOME/.bashrc"; then
    echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$HOME/.bashrc"
    echo "Путь ~/.local/bin добавлен в ~/.bashrc"
fi

if [ -d "$ASSETS_SRC/wayle/icons" ]; then
    mkdir -p "$WAYLE_ICONS_DEST"
    cp -rf "$ASSETS_SRC/wayle/icons/"* "$WAYLE_ICONS_DEST/"
    echo "Иконки скопированы: assets/wayle/icons -> $WAYLE_ICONS_DEST"
else
    echo "Ошибка: Не найдена папка $ASSETS_SRC/wayle/icons!"
    exit 1
fi

echo ""
echo "=================================================================="
echo "=== Шаг 5: Установка Raffi, конфига и wl-clipboard ==="
echo "=================================================================="

echo "Устанавливаю wl-clipboard для работы буфера обмена..."
sudo xbps-install -Sy wl-clipboard

RAFFI_SRC="$BIN_SRC/raffi/raffi"
if [ -f "$RAFFI_SRC" ]; then
    cp -f "$RAFFI_SRC" "$BIN_DEST/raffi"
    chmod +x "$BIN_DEST/raffi"
    echo "Установлен бинарник: raffi -> $BIN_DEST/raffi"
else
    echo "Ошибка: Не найден файл $RAFFI_SRC!"
    exit 1
fi

RAFFI_CFG_SRC="$ASSETS_SRC/raffi/raffi.yaml"
RAFFI_CFG_DEST="$HOME/.config/raffi/raffi.yaml"
if [ -f "$RAFFI_CFG_SRC" ]; then
    mkdir -p "$HOME/.config/raffi"
    cp -f "$RAFFI_CFG_SRC" "$RAFFI_CFG_DEST"
    echo "Конфиг скопирован: assets/raffi/raffi.yaml -> $RAFFI_CFG_DEST"
else
    echo "Ошибка: Не найден конфиг $RAFFI_CFG_SRC!"
    exit 1
fi

echo ""
echo "=================================================================="
echo "=== Шаг 6: Установка xdg-desktop-portal-gpui ==="
echo "=================================================================="

echo "Устанавливаю базовый маршрутизатор xdg-desktop-portal..."
sudo xbps-install -Sy xdg-desktop-portal

XDG_GPUI_SRC="$BIN_SRC/xdg/xdg-desktop-portal-gpui"
XDG_ASSETS_SRC="$ASSETS_SRC/xdg"

if [ -f "$XDG_GPUI_SRC" ]; then
    cp -f "$XDG_GPUI_SRC" "$BIN_DEST/xdg-desktop-portal-gpui"
    chmod +x "$BIN_DEST/xdg-desktop-portal-gpui"
    echo "Установлен бинарник: xdg-desktop-portal-gpui -> $BIN_DEST/xdg-desktop-portal-gpui"
else
    echo "Ошибка: Не найден файл $XDG_GPUI_SRC!"
    exit 1
fi

if [ -f "$XDG_ASSETS_SRC/gpui.portal" ]; then
    sudo mkdir -p /usr/share/xdg-desktop-portal/portals
    sudo cp -f "$XDG_ASSETS_SRC/gpui.portal" /usr/share/xdg-desktop-portal/portals/gpui.portal
    echo "Установлен дескриптор: /usr/share/xdg-desktop-portal/portals/gpui.portal"
else
    echo "Ошибка: Не найден $XDG_ASSETS_SRC/gpui.portal!"
    exit 1
fi

if [ -f "$XDG_ASSETS_SRC/org.freedesktop.impl.portal.desktop.gpui.service" ]; then
    mkdir -p "$HOME/.local/share/dbus-1/services"
    DBUS_SVC_DEST="$HOME/.local/share/dbus-1/services/org.freedesktop.impl.portal.desktop.gpui.service"
    cp -f "$XDG_ASSETS_SRC/org.freedesktop.impl.portal.desktop.gpui.service" "$DBUS_SVC_DEST"
    sed -i '/^SystemdService=/d' "$DBUS_SVC_DEST"
    sed -i "s|^Exec=.*|Exec=$BIN_DEST/xdg-desktop-portal-gpui|" "$DBUS_SVC_DEST"
    echo "Настроен D-Bus сервис: $DBUS_SVC_DEST"
else
    echo "Ошибка: Не найден $XDG_ASSETS_SRC/org.freedesktop.impl.portal.desktop.gpui.service!"
    exit 1
fi

if [ -f "$XDG_ASSETS_SRC/config.toml" ]; then
    mkdir -p "$HOME/.config/xdg-desktop-portal-gpui"
    cp -f "$XDG_ASSETS_SRC/config.toml" "$HOME/.config/xdg-desktop-portal-gpui/config.toml"
    echo "Конфиг скопирован: ~/.config/xdg-desktop-portal-gpui/config.toml"
fi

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
echo "=== Шаг 7: Установка файлового менеджера Strata ==="
echo "=================================================================="

if ! command -v bwrap >/dev/null 2>&1; then
    echo "Устанавливаю bubblewrap для песочницы превью..."
    sudo xbps-install -Sy bubblewrap
else
    echo "Пакет bubblewrap уже установлен."
fi

STRATA_BIN_SRC="$BIN_SRC/strata/strata"
STRATA_ASSETS_SRC="$ASSETS_SRC/strata"

if [ -f "$STRATA_BIN_SRC" ]; then
    cp -f "$STRATA_BIN_SRC" "$BIN_DEST/strata"
    chmod +x "$BIN_DEST/strata"
    echo "Установлен бинарник: strata -> $BIN_DEST/strata"
else
    echo "Ошибка: Не найден файл $STRATA_BIN_SRC!"
    exit 1
fi

if [ -f "$STRATA_ASSETS_SRC/io.github.lgse.Strata.svg" ]; then
    mkdir -p "$HOME/.local/share/icons/hicolor/scalable/apps"
    cp -f "$STRATA_ASSETS_SRC/io.github.lgse.Strata.svg" "$HOME/.local/share/icons/hicolor/scalable/apps/io.github.lgse.Strata.svg"
    ln -sf "io.github.lgse.Strata.svg" "$HOME/.local/share/icons/hicolor/scalable/apps/strata.svg"
    echo "Иконка установлена: ~/.local/share/icons/hicolor/scalable/apps/"
fi

# Ищем .desktop файл в assets/strata/ независимо от точного имени (io.github.lgse.Strata.desktop или strata.desktop)
STRATA_DESKTOP_SRC=$(find "$STRATA_ASSETS_SRC" -maxdepth 1 -name "*.desktop" | head -n 1)
if [ -n "$STRATA_DESKTOP_SRC" ] && [ -f "$STRATA_DESKTOP_SRC" ]; then
    mkdir -p "$HOME/.local/share/applications"
    STRATA_DESKTOP_NAME="$(basename "$STRATA_DESKTOP_SRC")"
    STRATA_DESKTOP_DEST="$HOME/.local/share/applications/$STRATA_DESKTOP_NAME"
    cp -f "$STRATA_DESKTOP_SRC" "$STRATA_DESKTOP_DEST"
    sed -i "s|/usr/bin/strata|$BIN_DEST/strata|g; s|^Exec=strata|Exec=$BIN_DEST/strata|" "$STRATA_DESKTOP_DEST"
    echo "Ярлык установлен: $STRATA_DESKTOP_DEST"
else
    echo "Ошибка: Не найден .desktop файл в $STRATA_ASSETS_SRC!"
    exit 1
fi

if [ -f "$STRATA_ASSETS_SRC/io.github.lgse.Strata.FileManager1.service" ]; then
    mkdir -p "$HOME/.local/share/dbus-1/services"
    STRATA_DBUS_DEST="$HOME/.local/share/dbus-1/services/io.github.lgse.Strata.FileManager1.service"
    cp -f "$STRATA_ASSETS_SRC/io.github.lgse.Strata.FileManager1.service" "$STRATA_DBUS_DEST"
    sed -i "s|/usr/bin/strata|$BIN_DEST/strata|g; s|^Exec=strata|Exec=$BIN_DEST/strata|" "$STRATA_DBUS_DEST"
    echo "Настроен D-Bus сервис: $STRATA_DBUS_DEST"
fi

if command -v xdg-mime >/dev/null 2>&1; then
    xdg-mime default "$STRATA_DESKTOP_NAME" inode/directory
    echo "Strata назначен файловым менеджером по умолчанию ($STRATA_DESKTOP_NAME)"
fi

gsettings set org.gnome.desktop.wm.preferences button-layout ':'

HANDLER="/etc/acpi/handler.sh"
# Делаем резервную копию на всякий случай
cp -n "$HANDLER" "${HANDLER}.bak"

# Комментируем активные строки с zzz и logger внутри блока button/lid) ... esac
sed -i '/^[[:space:]]*button\/lid)/,/^[[:space:]]*esac/ {
    s/^\([[:space:]]*\)\(zzz\b\)/\1# \2/
    s/^\([[:space:]]*\)\(logger "LID\)/\1# \2/
}' "$HANDLER"

# Перезапускаем сервис acpid, если он активен
if sv status acpid >/dev/null 2>&1; then
    sv restart acpid
fi

echo "Готово: закрытие крышки отключено в $HANDLER"


echo ""
echo "=================================================================="
echo "=== Установка rustni полностью завершена! ==="
echo "=================================================================="




echo ""
echo "=================================================================="
echo "=== Установка rustni полностью завершена! ==="
echo "=================================================================="
