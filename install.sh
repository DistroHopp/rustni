#!/usr/bin/env bash
set -euo pipefail

if [ "$EUID" -eq 0 ]; then
    echo "Ошибка: запускайте скрипт от имени обычного пользователя, а не root."
    exit 1
fi

TARGET_USER="$USER"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

sudo -v
while true; do sudo -n true; sleep 60; kill -0 "$$" || exit; done 2>/dev/null &

echo "=== 1. Обновление системы ==="
sudo xbps-install -Suy xbps
sudo xbps-install -Suy

echo "=== 2. Установка драйверов, служб, сети, блютуз, композитора, обоев и звука ==="
sudo xbps-install -S -y \
    git git-lfs curl wget file xtools \
    mesa-dri mesa-vulkan-intel mesa-vulkan-radeon \
    seatd turnstile dbus polkit \
    xdg-desktop-portal xdg-utils \
    NetworkManager fzf \
    bluez libspa-bluetooth \
    niri greetd ReGreet rio fuzzel awww \
    pipewire wireplumber alsa-pipewire \
    power-profiles-daemon \
    adwaita-icon-theme gnome-themes-extra dejavu-fonts-ttf noto-fonts-ttf \
    gtksourceview5 gtk4-layer-shell \
    gvfs udisks2 ffmpeg ffmpegthumbnailer bubblewrap

echo "=== 3. Загрузка бинарников из Git LFS ==="
if [ -d "$SCRIPT_DIR/.git" ]; then
    git -C "$SCRIPT_DIR" lfs install --local
    git -C "$SCRIPT_DIR" lfs fetch --all
    git -C "$SCRIPT_DIR" lfs checkout
    git -C "$SCRIPT_DIR" lfs pull
fi

echo "=== 4. Включение базовых служб runit (без elogind) ==="
if [ ! -e "/var/service/dbus" ]; then
    sudo ln -s "/etc/sv/dbus" /var/service/
fi
sudo sv up dbus 2>/dev/null || true

for srv in seatd turnstiled polkitd bluetoothd power-profiles-daemon; do
    if [ -e "/etc/sv/$srv" ] && [ ! -e "/var/service/$srv" ]; then
        sudo ln -s "/etc/sv/$srv" /var/service/
    fi
done

echo "=== 5. Настройка групп, Bash, PAM, крышки ноутбука и прав ==="
touch "$HOME/.bashrc"

PS1_LINE='PS1="[\u@\h]\[\e[1;36m\]\W\[\e[0m\]\$ "'
if ! grep -Fq "$PS1_LINE" "$HOME/.bashrc"; then
    echo "$PS1_LINE" >> "$HOME/.bashrc"
fi

if ! grep -Fq "alias reboot='sudo reboot'" "$HOME/.bashrc"; then
    echo "alias reboot='sudo reboot'" >> "$HOME/.bashrc"
fi

if ! grep -Fq "alias poweroff='sudo poweroff'" "$HOME/.bashrc"; then
    echo "alias poweroff='sudo poweroff'" >> "$HOME/.bashrc"
fi

# Бездействие при закрытии крышки ноутбука (acpid в Void без elogind)
if [ -f /etc/acpi/handler.sh ]; then
    sudo sed -i '/button\/lid)/,/;;/ s/^[[:space:]]*zzz/#&/' /etc/acpi/handler.sh
fi

for grp in _seatd video input audio rfkill network bluetooth; do
    if getent group "$grp" > /dev/null; then
        sudo usermod -aG "$grp" "$TARGET_USER"
    fi
done

for grp in _seatd video input; do
    if getent group "$grp" > /dev/null; then
        sudo usermod -aG "$grp" _greeter
    fi
done

if [ -f /etc/pam.d/greetd ] && ! grep -q "pam_turnstile.so" /etc/pam.d/greetd; then
    echo "-session optional pam_turnstile.so" | sudo tee -a /etc/pam.d/greetd > /dev/null
fi

sudo mkdir -p /etc/polkit-1/rules.d
sudo tee /etc/polkit-1/rules.d/50-power-profiles.rules > /dev/null << 'EOF'
polkit.addRule(function(action, subject) {
    if ((action.id == "org.freedesktop.UPower.PowerProfiles.switch-profile" ||
         action.id == "net.hadess.PowerProfiles.switch-profile") &&
        subject.isInGroup("wheel")) {
        return polkit.Result.YES;
    }
});
EOF

sudo mkdir -p /var/log/regreet /var/cache/regreet
sudo chown -R _greeter:_greeter /var/log/regreet /var/cache/regreet

echo "=== 6. Настройка PipeWire, WirePlumber и ALSA (без elogind) ==="
sudo mkdir -p /etc/pipewire/pipewire.conf.d
sudo ln -sf /usr/share/examples/wireplumber/10-wireplumber.conf /etc/pipewire/pipewire.conf.d/
sudo rm -f /etc/pipewire/pipewire.conf.d/20-pipewire-pulse.conf

sudo mkdir -p /etc/alsa/conf.d
sudo ln -sf /usr/share/alsa/alsa.conf.d/50-pipewire.conf /etc/alsa/conf.d/
sudo ln -sf /usr/share/alsa/alsa.conf.d/99-pipewire-default.conf /etc/alsa/conf.d/

sudo mkdir -p /etc/wireplumber/wireplumber.conf.d
sudo tee /etc/wireplumber/wireplumber.conf.d/50-no-logind.conf > /dev/null << 'EOF'
wireplumber.profiles = {
  main = {
    monitor.bluez.seat-monitoring = disabled
  }
}
EOF

echo "=== 7. Настройка конфига niri для экрана входа ==="
sudo mkdir -p /etc/greetd
sudo tee /etc/greetd/niri.kdl > /dev/null << 'EOF'
output "HDMI-A-1" {
    mode "1920x1080@60.0"
}

hotkey-overlay { skip-at-startup; }

environment {
    GTK_USE_PORTAL "0"
    GDK_DEBUG "no-portals"
}

spawn-at-startup "sh" "-c" "regreet; niri msg action quit --skip-confirmation"
EOF
sudo chmod 644 /etc/greetd/niri.kdl

echo "=== 8. Настройка greetd и сессии niri (главная сессия с D-Bus) ==="
sudo tee /etc/greetd/config.toml > /dev/null << 'EOF'
[terminal]
vt = 7

[default_session]
command = "dbus-run-session niri -c /etc/greetd/niri.kdl"
user = "_greeter"
EOF

if [ -f /usr/share/wayland-sessions/niri.desktop ]; then
    sudo sed -i -E 's|^Exec=(dbus-run-session[[:space:]]+)?(/usr/bin/)?niri([[:space:]]+--session)?|Exec=dbus-run-session /usr/bin/niri --session|' /usr/share/wayland-sessions/niri.desktop
fi
sudo rm -f /usr/local/share/wayland-sessions/niri.desktop

echo "=== 9. Настройка кнопок питания для пользователя и ReGreet (без elogind) ==="
POWEROFF_BIN=$(PATH="$PATH:/sbin:/usr/sbin" command -v poweroff || true)
REBOOT_BIN=$(PATH="$PATH:/sbin:/usr/sbin" command -v reboot || true)
SUDO_BIN=$(command -v sudo)

if [ -z "$POWEROFF_BIN" ] || [ -z "$REBOOT_BIN" ]; then
    echo "Ошибка: не найдены бинарники poweroff или reboot."
    exit 1
fi

POWER_CMDS="/usr/bin/poweroff, /usr/bin/reboot, /usr/sbin/poweroff, /usr/sbin/reboot, /sbin/poweroff, /sbin/reboot, /bin/poweroff, /bin/reboot, /usr/bin/halt, /usr/sbin/halt, /sbin/halt, /bin/halt"

echo "${TARGET_USER} ALL=(ALL) NOPASSWD: ${POWER_CMDS}" | sudo tee /etc/sudoers.d/user-power > /dev/null
sudo chmod 0440 /etc/sudoers.d/user-power
sudo visudo -cf /etc/sudoers.d/user-power

echo "_greeter ALL=(ALL) NOPASSWD: ${POWER_CMDS}" | sudo tee /etc/sudoers.d/greeter-power > /dev/null
sudo chmod 0440 /etc/sudoers.d/greeter-power
sudo visudo -cf /etc/sudoers.d/greeter-power

sudo touch /etc/greetd/regreet.toml
sudo awk '
    /^\[commands\]/ { in_cmd=1; next }
    /^\[/ { in_cmd=0 }
    !in_cmd { print }
' /etc/greetd/regreet.toml | sudo tee /etc/greetd/regreet.toml.tmp > /dev/null

sudo tee -a /etc/greetd/regreet.toml.tmp > /dev/null << EOF

[commands]
reboot = [ "${SUDO_BIN}", "-n", "${REBOOT_BIN}" ]
poweroff = [ "${SUDO_BIN}", "-n", "${POWEROFF_BIN}" ]
EOF
sudo mv /etc/greetd/regreet.toml.tmp /etc/greetd/regreet.toml
sudo chmod 644 /etc/greetd/regreet.toml

echo "=== 10. Проверка и доустановка зависимостей бинарников в $SCRIPT_DIR/bin ==="
if [ -d "$SCRIPT_DIR/bin" ]; then
    MISSING_LIBS=()

    while IFS= read -r bin_path; do
        if ! file -b "$bin_path" | grep -q "ELF"; then
            continue
        fi

        echo -e "\n>>> Бинарник: $(basename "$bin_path")"
        while IFS= read -r line; do
            if [[ "$line" == *"linux-vdso"* ]] || [[ "$line" == *"ld-linux"* ]]; then
                continue
            fi

            if [[ "$line" == *"not found"* ]]; then
                lib_name=$(echo "$line" | awk '{print $1}')
                echo "  [НЕ УСТАНОВЛЕНО] $lib_name"
                MISSING_LIBS+=("$lib_name")
            else
                lib_path=$(echo "$line" | awk '{print $3}')
                if [ -n "$lib_path" ] && [ -e "$lib_path" ]; then
                    pkg_name=$(xbps-query -o "$lib_path" 2>/dev/null | awk -F':' '{print $1}' | head -n1)
                    echo "  [УСТАНОВЛЕНО]    $(basename "$lib_path") (пакет: ${pkg_name:-системный})"
                fi
            fi
        done < <(ldd "$bin_path" 2>/dev/null || true)
    done < <(find "$SCRIPT_DIR/bin" -mindepth 1 -maxdepth 3 -type f)

    if [ ${#MISSING_LIBS[@]} -gt 0 ]; then
        echo -e "\n>>> Обновление базы xlocate и поиск пакетов..."
        xlocate -S || echo "  [!] Предупреждение: ошибка синхронизации xlocate -S"

        PKGS_TO_INSTALL=()

        for lib in $(printf "%s\n" "${MISSING_LIBS[@]}" | sort -u); do
            raw_matches=$(xlocate -F "/$lib" 2>/dev/null || true)

            if [ -z "$raw_matches" ]; then
                echo "  [!] База xlocate не вернула совпадений для /$lib"
                continue
            fi

            filtered_matches=$(printf '%s\n' "$raw_matches" | grep -E '/usr/lib(64)?/' || printf '%s\n' "$raw_matches")

            found_pkg=""
            while IFS= read -r pkgver; do
                [ -z "$pkgver" ] && continue
                candidate=$(xbps-uhelper getpkgname "$pkgver" 2>/dev/null || true)
                if [[ -n "$candidate" ]] && [[ ! "$candidate" =~ -(devel|32bit|dbg|static)$ ]]; then
                    found_pkg="$candidate"
                    break
                fi
            done < <(
                printf '%s\n' "$filtered_matches" \
                | sed -E 's/[:[:space:]].*//' \
                | awk 'NF { print length, $0 }' | sort -n | cut -d' ' -f2-
            )

            if [ -n "$found_pkg" ]; then
                echo "  Найдено: $lib -> пакет $found_pkg"
                PKGS_TO_INSTALL+=("$found_pkg")
            else
                echo "  [!] Не удалось выделить имя пакета для $lib"
            fi
        done

        if [ ${#PKGS_TO_INSTALL[@]} -gt 0 ]; then
            UNIQUE_PKGS=($(printf "%s\n" "${PKGS_TO_INSTALL[@]}" | sort -u))
            echo ">>> Установка пакетов: ${UNIQUE_PKGS[*]}"
            sudo xbps-install -S -y "${UNIQUE_PKGS[@]}"
        fi
    else
        echo -e "\n>>> Все динамические зависимости для бинарников уже установлены!"
    fi
fi

echo "================= Установка Wayle ======================="
if [ -d "$SCRIPT_DIR/bin/wayle" ]; then
    sudo mkdir -p /usr/local/bin
    for f in "$SCRIPT_DIR/bin/wayle/"*; do
        if [ -f "$f" ]; then
            sudo install -m 755 "$f" /usr/local/bin/
            echo "Установлен: $(basename "$f") -> /usr/local/bin/"
        fi
    done
else
    echo "Предупреждение: директория $SCRIPT_DIR/bin/wayle не найдена."
fi

if [ -d "$SCRIPT_DIR/assets/wayle" ]; then
    mkdir -p "$HOME/.local/share"
    rm -rf "$HOME/.local/share/wayle"
    cp -r "$SCRIPT_DIR/assets/wayle" "$HOME/.local/share/"
    echo "Скопированы ресурсы: $SCRIPT_DIR/assets/wayle -> $HOME/.local/share/wayle"
else
    echo "Предупреждение: директория $SCRIPT_DIR/assets/wayle не найдена."
fi

if [ -d "$SCRIPT_DIR/configs/wayle" ]; then
    mkdir -p "$HOME/.config"
    rm -rf "$HOME/.config/wayle"
    cp -r "$SCRIPT_DIR/configs/wayle" "$HOME/.config/"
    echo "Скопирован конфиг: $SCRIPT_DIR/configs/wayle -> $HOME/.config/wayle"
else
    echo "Предупреждение: директория $SCRIPT_DIR/configs/wayle не найдена."
fi

echo "================= Установка конфига Rio ==================="
if [ -d "$SCRIPT_DIR/configs/rio" ]; then
    mkdir -p "$HOME/.config"
    rm -rf "$HOME/.config/rio"
    cp -r "$SCRIPT_DIR/configs/rio" "$HOME/.config/"
    echo "Скопирован конфиг: $SCRIPT_DIR/configs/rio -> $HOME/.config/rio"
else
    echo "Предупреждение: директория $SCRIPT_DIR/configs/rio не найдена."
fi

echo "======================== Установка Raffi ======================"
if [ -d "$SCRIPT_DIR/bin/raffi" ]; then
    sudo mkdir -p /usr/local/bin
    for f in "$SCRIPT_DIR/bin/raffi/"*; do
        if [ -f "$f" ]; then
            sudo install -m 755 "$f" /usr/local/bin/
            echo "Установлен: $(basename "$f") -> /usr/local/bin/"
        fi
    done
else
    echo "Предупреждение: директория $SCRIPT_DIR/bin/raffi не найдена."
fi

if [ -d "$SCRIPT_DIR/configs/raffi" ]; then
    mkdir -p "$HOME/.config"
    rm -rf "$HOME/.config/raffi"
    cp -r "$SCRIPT_DIR/configs/raffi" "$HOME/.config/"
    echo "Скопирован конфиг: $SCRIPT_DIR/configs/raffi -> $HOME/.config/raffi"
else
    echo "Предупреждение: директория $SCRIPT_DIR/configs/raffi не найдена."
fi

echo "===================== Установка Strata ===================="
if [ -f "$SCRIPT_DIR/bin/strata/strata" ]; then
    if ! file -b "$SCRIPT_DIR/bin/strata/strata" | grep -q "ELF"; then
        echo "Ошибка: $SCRIPT_DIR/bin/strata/strata не является ELF-бинарником!"
        exit 1
    fi

    sudo mkdir -p /usr/local/bin
    sudo install -m 755 "$SCRIPT_DIR/bin/strata/strata" /usr/local/bin/strata
    echo "Установлен: strata -> /usr/local/bin/strata"

    if [ -f "$SCRIPT_DIR/bin/strata/io.github.lgse.Strata.desktop" ]; then
        mkdir -p "$HOME/.local/share/applications"
        install -m 644 "$SCRIPT_DIR/bin/strata/io.github.lgse.Strata.desktop" "$HOME/.local/share/applications/io.github.lgse.Strata.desktop"
        sed -i -E 's|^Exec=[^[:space:]]+|Exec=/usr/local/bin/strata|' "$HOME/.local/share/applications/io.github.lgse.Strata.desktop"
        echo "Скопирован ярлык: io.github.lgse.Strata.desktop"
    fi

    if [ -f "$SCRIPT_DIR/bin/strata/io.github.lgse.Strata.FileManager1.service" ]; then
        mkdir -p "$HOME/.local/share/dbus-1/services"
        install -m 644 "$SCRIPT_DIR/bin/strata/io.github.lgse.Strata.FileManager1.service" "$HOME/.local/share/dbus-1/services/io.github.lgse.Strata.FileManager1.service"
        sed -i -E 's|^Exec=[^[:space:]]+|Exec=/usr/local/bin/strata|' "$HOME/.local/share/dbus-1/services/io.github.lgse.Strata.FileManager1.service"
        echo "Скопирован D-Bus сервис: io.github.lgse.Strata.FileManager1.service"
    fi

    for icon_file in "$SCRIPT_DIR/bin/strata/"*.svg "$SCRIPT_DIR/bin/strata/"*.png; do
        if [ -f "$icon_file" ]; then
            mkdir -p "$HOME/.local/share/icons/hicolor/scalable/apps"
            install -m 644 "$icon_file" "$HOME/.local/share/icons/hicolor/scalable/apps/"
            echo "Скопирована иконка: $(basename "$icon_file")"
        fi
    done

    if command -v xdg-mime >/dev/null 2>&1 && [ -f "$HOME/.local/share/applications/io.github.lgse.Strata.desktop" ]; then
        xdg-mime default io.github.lgse.Strata.desktop inode/directory
    fi
else
    echo "Предупреждение: бинарник $SCRIPT_DIR/bin/strata/strata не найден."
fi

echo "================= Установка xdg-desktop-portal-gpui ================"
if [ -f "$SCRIPT_DIR/bin/xdg/xdg-desktop-portal-gpui" ]; then
    if ! file -b "$SCRIPT_DIR/bin/xdg/xdg-desktop-portal-gpui" | grep -q "ELF"; then
        echo "Ошибка: $SCRIPT_DIR/bin/xdg/xdg-desktop-portal-gpui не является ELF-бинарником!"
        exit 1
    fi

    sudo mkdir -p /usr/libexec /usr/share/dbus-1/services /usr/share/xdg-desktop-portal/portals /etc/xdg/xdg-desktop-portal
    sudo install -m 755 "$SCRIPT_DIR/bin/xdg/xdg-desktop-portal-gpui" /usr/libexec/xdg-desktop-portal-gpui
    echo "Установлен: xdg-desktop-portal-gpui -> /usr/libexec/"

    if [ -f "$SCRIPT_DIR/configs/xdg/org.freedesktop.impl.portal.desktop.gpui.service" ]; then
        sudo install -m 644 "$SCRIPT_DIR/configs/xdg/org.freedesktop.impl.portal.desktop.gpui.service" /usr/share/dbus-1/services/
    fi

    if [ -f "$SCRIPT_DIR/configs/xdg/gpui.portal" ]; then
        sudo install -m 644 "$SCRIPT_DIR/configs/xdg/gpui.portal" /usr/share/xdg-desktop-portal/portals/
    fi

    sudo tee /etc/xdg/xdg-desktop-portal/niri-portals.conf > /dev/null << 'EOF'
[preferred]
default=gpui
org.freedesktop.impl.portal.FileChooser=gpui
EOF
    sudo chmod 644 /etc/xdg/xdg-desktop-portal/niri-portals.conf
    sudo cp /etc/xdg/xdg-desktop-portal/niri-portals.conf /etc/xdg/xdg-desktop-portal/portals.conf

    mkdir -p "$HOME/.config/xdg-desktop-portal"
    cp /etc/xdg/xdg-desktop-portal/niri-portals.conf "$HOME/.config/xdg-desktop-portal/niri-portals.conf"

    if [ -f "$SCRIPT_DIR/configs/xdg/config.toml" ]; then
        rm -rf "$HOME/.config/xdg-desktop-portal-gpui"
        mkdir -p "$HOME/.config/xdg-desktop-portal-gpui"
        cp "$SCRIPT_DIR/configs/xdg/config.toml" "$HOME/.config/xdg-desktop-portal-gpui/config.toml"
        echo "Скопирован конфиг: $SCRIPT_DIR/configs/xdg/config.toml -> $HOME/.config/xdg-desktop-portal-gpui/config.toml"
    fi
else
    echo "Предупреждение: бинарник $SCRIPT_DIR/bin/xdg/xdg-desktop-portal-gpui не найден."
fi

echo "================= Установка конфига Niri =================="
if [ -f "$SCRIPT_DIR/configs/niri/config.kdl" ]; then
    mkdir -p "$HOME/.config/niri"
    cp "$SCRIPT_DIR/configs/niri/config.kdl" "$HOME/.config/niri/config.kdl"
    echo "Скопирован конфиг: $SCRIPT_DIR/configs/niri/config.kdl -> $HOME/.config/niri/config.kdl"
    niri validate -c "$HOME/.config/niri/config.kdl"
else
    echo "Предупреждение: файл $SCRIPT_DIR/configs/niri/config.kdl не найден."
fi

echo "=== 10.5. Установка и настройка void-packages (xbps-src) ==="
VOID_PKGS_DIR="$HOME/void-packages"

if [ ! -d "$VOID_PKGS_DIR" ]; then
    git clone --depth 1 https://github.com/void-linux/void-packages.git "$VOID_PKGS_DIR"
else
    git -C "$VOID_PKGS_DIR" pull --ff-only || true
fi

if [ ! -d "$VOID_PKGS_DIR/masterdir" ]; then
    "$VOID_PKGS_DIR/xbps-src" binary-bootstrap
fi

mkdir -p "$VOID_PKGS_DIR/etc"
if ! grep -Fq "XBPS_ALLOW_RESTRICTED=yes" "$VOID_PKGS_DIR/etc/conf" 2>/dev/null; then
    echo "XBPS_ALLOW_RESTRICTED=yes" >> "$VOID_PKGS_DIR/etc/conf"
fi

if [ -d "$SCRIPT_DIR/srcpkgs" ]; then
    cp -r "$SCRIPT_DIR/srcpkgs/"* "$VOID_PKGS_DIR/srcpkgs/"
    echo "Скопированы пользовательские шаблоны из $SCRIPT_DIR/srcpkgs в $VOID_PKGS_DIR/srcpkgs"
fi

echo "=== 11. Переключение сети на NetworkManager и перенос Wi-Fi ==="
SAVED_WIFI=()
if sudo test -f /etc/wpa_supplicant/wpa_supplicant.conf; then
    while IFS= read -r line; do
        [ -n "$line" ] && SAVED_WIFI+=("$line")
    done < <(sudo awk '
        /^[[:space:]]*network=\{/ { in_net=1; ssid=""; psk="" }
        in_net && /^[[:space:]]*ssid=/ {
            match($0, /ssid="([^"]+)"/, arr)
            if (arr[1] != "") ssid=arr[1]
        }
        in_net && /^[[:space:]]*psk=/ {
            match($0, /psk="([^"]+)"/, arr)
            if (arr[1] != "") psk=arr[1]
            else {
                match($0, /psk=([0-9a-fA-F]{64})/, arr)
                if (arr[1] != "") psk=arr[1]
            }
        }
        in_net && /^[[:space:]]*\}/ {
            if (ssid != "" && psk != "") print ssid "\t" psk
            in_net=0
        }
    ' /etc/wpa_supplicant/wpa_supplicant.conf)
fi

for old_net in dhcpcd wpa_supplicant wicd connmand iwd; do
    if [ -L "/var/service/$old_net" ]; then
        sudo sv down "$old_net" 2>/dev/null || true
        sudo rm "/var/service/$old_net"
        echo "Отключена служба: $old_net"
    fi
done

if [ -f /etc/network/interfaces ]; then
    sudo sed -i -E 's/^([[:space:]]*(auto|iface|allow-hotplug)[[:space:]]+(eth|enp|wlan|wlp).*)/#\1/' /etc/network/interfaces
fi

if [ ! -e "/var/service/NetworkManager" ]; then
    sudo ln -s "/etc/sv/NetworkManager" /var/service/
fi

if [ ${#SAVED_WIFI[@]} -gt 0 ]; then
    echo "Ожидание запуска NetworkManager для переноса Wi-Fi..."
    for _ in {1..15}; do
        if nmcli general status >/dev/null 2>&1; then
            break
        fi
        sleep 1
    done

    sudo rfkill unblock wifi 2>/dev/null || true

    for entry in "${SAVED_WIFI[@]}"; do
        wifi_ssid="${entry%%$'\t'*}"
        wifi_psk="${entry#*$'\t'}"
        echo "Создание профиля Wi-Fi в NetworkManager: $wifi_ssid"
        sudo nmcli connection delete "$wifi_ssid" 2>/dev/null || true
        sudo nmcli connection add \
            type wifi \
            con-name "$wifi_ssid" \
            ssid "$wifi_ssid" \
            wifi-sec.key-mgmt wpa-psk \
            wifi-sec.psk "$wifi_psk" \
            connection.autoconnect yes >/dev/null
        sudo nmcli connection up "$wifi_ssid" || true
    done
fi

echo "=== 12. Запуск greetd ==="
if [ ! -e /var/service/greetd ]; then
    sudo ln -s /etc/sv/greetd /var/service/
fi

echo "Готово! Переключение на vt 7 должно произойти автоматически (или нажмите Ctrl+Alt+F7)."
