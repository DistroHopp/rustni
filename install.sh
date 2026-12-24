#!/bin/bash
set -e

if [ -z "$SUDO_USER" ]; then
    echo "Запусти скрипт через sudo от обычного пользователя: sudo ./setup-void-niri.sh"
    exit 1
fi

TARGET_USER="$SUDO_USER"
USER_HOME=$(eval echo "~$TARGET_USER")
GREETER_USER="_greeter"

echo "==> 1. Установка пакетов..."
xbps-install -Syu

BASE_PKGS=(
    niri greetd ReGreet wezterm seatd turnstile dbus polkit dejavu-fonts-ttf
    mesa-dri mesa-vulkan-intel mesa-vulkan-radeon
    pipewire wireplumber alsa-pipewire libspa-bluetooth rtkit
    NetworkManager bluez upower power-profiles-daemon inotify-tools curl
)

PKGS_TO_INSTALL=()

for PKG in "${BASE_PKGS[@]}"; do
    if xbps-query "$PKG" >/dev/null 2>&1; then
        echo "  [установлен]  $PKG"
    else
        echo "  [к установке] $PKG"
        PKGS_TO_INSTALL+=("$PKG")
    fi
done

if [ ${#PKGS_TO_INSTALL[@]} -gt 0 ]; then
    xbps-install -y "${PKGS_TO_INSTALL[@]}"
fi

echo "==> 2. Настройка прав пользователей ($TARGET_USER и $GREETER_USER)..."
usermod -aG _seatd,video,input,audio,network,bluetooth,wheel "$TARGET_USER"
usermod -aG _seatd,video,input "$GREETER_USER"

echo "==> 3. Включение системных служб и настройка NetworkManager / Polkit..."
ln -sf /etc/sv/dbus /var/service/
ln -sf /etc/sv/polkitd /var/service/
ln -sf /etc/sv/seatd /var/service/
ln -sf /etc/sv/turnstiled /var/service/
ln -sf /etc/sv/NetworkManager /var/service/
ln -sf /etc/sv/bluetoothd /var/service/
ln -sf /etc/sv/upowerd /var/service/
ln -sf /etc/sv/power-profiles-daemon /var/service/

# Отключаем конфликтующие сетевые службы согласно документации Void Linux
rm -f /var/service/dhcpcd /var/service/wpa_supplicant

# Разрешаем NetworkManager хранить пароли Wi-Fi в системных файлах без keyring
mkdir -p /etc/NetworkManager/conf.d
cat << 'EOF' > /etc/NetworkManager/conf.d/wifi-secrets.conf
[connection]
wifi-sec.psk-flags=0
EOF

# Разрешаем переключение профилей питания в Wayle без elogind и окон ввода пароля
mkdir -p /etc/polkit-1/rules.d
cat << 'EOF' > /etc/polkit-1/rules.d/50-power-profiles.rules
polkit.addRule(function(action, subject) {
    if (action.id.indexOf("org.freedesktop.UPower.PowerProfiles.") == 0 && subject.isInGroup("wheel")) {
        return polkit.Result.YES;
    }
});
EOF

echo "==> 4. Настройка звука (PipeWire + WirePlumber) и пользовательских служб turnstile..."
mkdir -p /etc/pipewire/pipewire.conf.d
ln -sf /usr/share/examples/wireplumber/10-wireplumber.conf /etc/pipewire/pipewire.conf.d/10-wireplumber.conf
ln -sf /usr/share/examples/pipewire/20-pipewire-pulse.conf /etc/pipewire/pipewire.conf.d/20-pipewire-pulse.conf

mkdir -p /etc/alsa/conf.d
ln -sf /usr/share/alsa/alsa.conf.d/50-pipewire.conf /etc/alsa/conf.d/
ln -sf /usr/share/alsa/alsa.conf.d/99-pipewire-default.conf /etc/alsa/conf.d/

# Пользовательский D-Bus (штатный способ из Void Linux Handbook)
mkdir -p "$USER_HOME/.config/service/dbus"
ln -sf /usr/share/examples/turnstile/dbus.run "$USER_HOME/.config/service/dbus/run"
ln -sf /usr/share/examples/turnstile/dbus.check "$USER_HOME/.config/service/dbus/check"

# Ожидание готовности ТОЛЬКО D-Bus перед входом (безопасно для PAM-сессии)
mkdir -p "$USER_HOME/.config/service/turnstile-ready"
cat << 'EOF' > "$USER_HOME/.config/service/turnstile-ready/conf"
core_services="dbus"
EOF

# Пользовательская служба PipeWire с пробросом окружения turnstile (chpst -e)
rm -rf /etc/sv/pipewire-user "$USER_HOME/.config/service/pipewire"
mkdir -p "$USER_HOME/.config/service/pipewire"
cat << 'EOF' > "$USER_HOME/.config/service/pipewire/run"
#!/bin/sh
exec 2>&1
[ -n "$TURNSTILE_ENV_DIR" ] && exec chpst -e "$TURNSTILE_ENV_DIR" pipewire
exec pipewire
EOF
chmod +x "$USER_HOME/.config/service/pipewire/run"

cat << 'EOF' > "$USER_HOME/.config/service/pipewire/finish"
#!/bin/sh
pkill -u "$(id -u)" -x wireplumber 2>/dev/null || true
EOF
chmod +x "$USER_HOME/.config/service/pipewire/finish"

echo "==> 5. Создание конфига Niri для ReGreet (/etc/greetd/niri-greeter.kdl)..."
cat << 'EOF' > /etc/greetd/niri-greeter.kdl
hotkey-overlay {
    skip-at-startup
}

environment {
    GTK_USE_PORTAL "0"
    GDK_DEBUG "no-portals"
}

spawn-at-startup "sh" "-c" "regreet; niri msg action quit --skip-confirmation"
EOF

echo "==> 6. Настройка /etc/greetd/config.toml..."
cat << 'EOF' > /etc/greetd/config.toml
[terminal]
vt = 7

[default_session]
command = "sh -c 'export XDG_RUNTIME_DIR=/tmp/greeter-runtime; mkdir -p $XDG_RUNTIME_DIR; chmod 700 $XDG_RUNTIME_DIR; exec niri -c /etc/greetd/niri-greeter.kdl'"
user = "_greeter"
EOF

echo "==> 7. Настройка файла сессии Niri..."
if [ -f /usr/share/wayland-sessions/niri.desktop ]; then
    sed -i 's|^Exec=.*|Exec=/usr/bin/niri --session|' /usr/share/wayland-sessions/niri.desktop
fi

echo "==> 8. Отключение усыпления при закрытии крышки ноутбука в acpid..."
if [ -f /etc/acpi/handler.sh ]; then
    sed -i '/button\/lid)/,/esac/ s/^\([[:space:]]*\)zzz$/\1# zzz/' /etc/acpi/handler.sh
fi

echo "================= Установка Wayle ==========================================="
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WAYLE_BIN_DIR="$SCRIPT_DIR/bin/wayle"

su - "$TARGET_USER" -c "cd '$SCRIPT_DIR' && git lfs install >/dev/null 2>&1 && git lfs pull"

MISSING_LIBS=$(ldd "$WAYLE_BIN_DIR/wayle" "$WAYLE_BIN_DIR/wayle-settings" 2>/dev/null \
    | grep "=>" | grep "not found" | awk '{print $1}' | sort -u)

PKGS_TO_INSTALL=()

if [ -n "$MISSING_LIBS" ]; then
    for LIB in $MISSING_LIBS; do
        BASE_NAME=$(echo "$LIB" | sed -E 's/^lib//; s/\.so.*//')
        ALT_NAME=$(echo "$BASE_NAME" | sed -E 's/-([0-9]+)$/\1/')

        PKG=$(xbps-query -Rs "" | awk '{print $2}' | sed 's/-[0-9].*//' \
            | grep -E "^(${BASE_NAME}|${ALT_NAME})$" | head -n 1)

        if [ -n "$PKG" ]; then
            if xbps-query "$PKG" >/dev/null 2>&1; then
                echo "  [установлен]  $PKG ($LIB)"
            else
                echo "  [к установке] $PKG ($LIB)"
                PKGS_TO_INSTALL+=("$PKG")
            fi
        else
            echo "  [не найден]   $LIB"
        fi
    done
fi

if [ ${#PKGS_TO_INSTALL[@]} -gt 0 ]; then
    xbps-install -y "${PKGS_TO_INSTALL[@]}"
else
    echo "  Все необходимые библиотеки уже установлены."
fi

mkdir -p "$USER_HOME/.local/bin" \
         "$USER_HOME/.local/share/icons" \
         "$USER_HOME/.config/wayle" \
         "$USER_HOME/.config/niri"

rm -f "$USER_HOME/.local/bin/wayle" "$USER_HOME/.local/bin/wayle-settings"
cp "$WAYLE_BIN_DIR/wayle" "$WAYLE_BIN_DIR/wayle-settings" "$USER_HOME/.local/bin/"
chmod +x "$USER_HOME/.local/bin/wayle" "$USER_HOME/.local/bin/wayle-settings"

if [ -d "$SCRIPT_DIR/assets/wayle/icons" ]; then
    cp -r "$SCRIPT_DIR/assets/wayle/icons/"* "$USER_HOME/.local/share/icons/"
fi

if [ -d "$SCRIPT_DIR/assets/wayle" ]; then
    cp -r "$SCRIPT_DIR/assets/wayle/"* "$USER_HOME/.config/wayle/"
fi

# Запуск Wayle строго после появления сокета pulse/native через inotifywait (без sleep)
NIRI_CONF="$USER_HOME/.config/niri/config.kdl"
touch "$NIRI_CONF"
sed -i '/spawn-at-startup "pipewire"/d' "$NIRI_CONF"
sed -i '/wayle.*panel.*start/d' "$NIRI_CONF"

echo 'spawn-at-startup "sh" "-c" "while [ ! -S $XDG_RUNTIME_DIR/pulse/native ]; do inotifywait -qq -t 1 -e create $XDG_RUNTIME_DIR $XDG_RUNTIME_DIR/pulse 2>/dev/null; done; exec $HOME/.local/bin/wayle panel start"' >> "$NIRI_CONF"

echo "================= Установка Raffi ==========================================="
RAFFI_BIN_DIR="$SCRIPT_DIR/bin/raffi"

if [ -f "$RAFFI_BIN_DIR/raffi" ]; then
    # Утилиты для буфера обмена, автовставки и ссылок
    RAFFI_HELPER_PKGS=(wl-clipboard wtype xdg-utils)
    PKGS_TO_INSTALL=()

    for PKG in "${RAFFI_HELPER_PKGS[@]}"; do
        if xbps-query "$PKG" >/dev/null 2>&1; then
            echo "  [установлен]  $PKG"
        else
            echo "  [к установке] $PKG"
            PKGS_TO_INSTALL+=("$PKG")
        fi
    done

    MISSING_LIBS=$(ldd "$RAFFI_BIN_DIR/raffi" 2>/dev/null \
        | grep "=>" | grep "not found" | awk '{print $1}' | sort -u)

    if [ -n "$MISSING_LIBS" ]; then
        for LIB in $MISSING_LIBS; do
            BASE_NAME=$(echo "$LIB" | sed -E 's/^lib//; s/\.so.*//')
            ALT_NAME=$(echo "$BASE_NAME" | sed -E 's/-([0-9]+)$/\1/')

            PKG=$(xbps-query -Rs "" | awk '{print $2}' | sed 's/-[0-9].*//' \
                | grep -E "^(${BASE_NAME}|${ALT_NAME})$" | head -n 1)

            if [ -n "$PKG" ]; then
                if xbps-query "$PKG" >/dev/null 2>&1; then
                    echo "  [установлен]  $PKG ($LIB)"
                else
                    echo "  [к установке] $PKG ($LIB)"
                    PKGS_TO_INSTALL+=("$PKG")
                fi
            else
                echo "  [не найден]   $LIB"
            fi
        done
    fi

    if [ ${#PKGS_TO_INSTALL[@]} -gt 0 ]; then
        xbps-install -y "${PKGS_TO_INSTALL[@]}"
    else
        echo "  Все необходимые пакеты и библиотеки уже установлены."
    fi

    mkdir -p "$USER_HOME/.local/bin" \
             "$USER_HOME/.config/raffi" \
             "$USER_HOME/.config/niri"

    rm -f "$USER_HOME/.local/bin/raffi"
    cp "$RAFFI_BIN_DIR/raffi" "$USER_HOME/.local/bin/"
    chmod +x "$USER_HOME/.local/bin/raffi"

    if [ -d "$SCRIPT_DIR/assets/raffi" ]; then
        cp -r "$SCRIPT_DIR/assets/raffi/"* "$USER_HOME/.config/raffi/"
    fi

    NIRI_CONF="$USER_HOME/.config/niri/config.kdl"
    touch "$NIRI_CONF"

    # Фоновый сервер Raffi (запись буфера обмена и кеширование в фоне)
    sed -i '/raffi.*--server/d' "$NIRI_CONF"
    echo 'spawn-at-startup "raffi" "--server"' >> "$NIRI_CONF"

    # Официальное правило окна из документации Raffi (для обычного и popup-режима)
    if ! grep -q 'com\\\.chmouel\\\.raffi' "$NIRI_CONF"; then
        cat << 'EOF' >> "$NIRI_CONF"

window-rule {
    match app-id=r#"^com\.chmouel\.raffi(\.popup)?$"#
    open-floating true
    focus-ring { off; }
    border { off; }
}
EOF
    fi
else
    echo "  [ошибка] Бинарник не найден: $RAFFI_BIN_DIR/raffi"
fi


chown -R "$TARGET_USER:$TARGET_USER" "$USER_HOME/.local" "$USER_HOME/.config"

echo "==> 9. Активация greetd..."
ln -sf /etc/sv/greetd /var/service/
echo "Готово! Перезагрузи систему командой: sudo reboot"
