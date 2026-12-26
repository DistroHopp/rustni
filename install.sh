#!/bin/sh
set -e

if [ "$(id -u)" -eq 0 ]; then
    echo "Ошибка: Запустите этот скрипт от имени вашего обычного пользователя, а не root."
    exit 1
fi

echo "=== Шаг 1: Обновление xbps, системы и установка базовых пакетов ==="
sudo xbps-install -Suy xbps
sudo xbps-install -Suy

# Примечание: pipewire-pulse и 20-pipewire-pulse.conf уже входят в основной пакет pipewire
sudo xbps-install -Sy \
    mesa-dri seatd dumb_runtime_dir dbus polkit \
    niri greetd ReGreet \
    NetworkManager bluez power-profiles-daemon \
    pipewire wireplumber alsa-pipewire libspa-bluetooth \
    wezterm nerd-fonts-ttf nerd-fonts-symbols-ttf dejavu-fonts-ttf \
    xtools git-lfs mesa-vulkan-intel gsettings-desktop-schemas

echo "=== Шаг 2: Настройка пользователей и групп (seatd, audio, video, ReGreet) ==="
if id "_greeter" >/dev/null 2>&1; then
    GREETER_USER="_greeter"
elif id "greeter" >/dev/null 2>&1; then
    GREETER_USER="greeter"
else
    echo "Ошибка: Системный пользователь для greetd не найден."
    exit 1
fi
echo "Найден пользователь экрана входа: $GREETER_USER"

sudo usermod -aG _seatd,audio,video "$USER"
sudo usermod -aG _seatd,video "$GREETER_USER"

sudo mkdir -p /var/lib/regreet /var/log/regreet
sudo chown -R "$GREETER_USER":"$GREETER_USER" /var/lib/regreet /var/log/regreet

echo "=== Шаг 3: Проверка PAM для создания XDG_RUNTIME_DIR (dumb_runtime_dir) ==="
if ! grep -q "pam_dumb_runtime_dir.so" /etc/pam.d/system-login; then
    echo "session optional pam_dumb_runtime_dir.so" | sudo tee -a /etc/pam.d/system-login >/dev/null
    echo "Модуль pam_dumb_runtime_dir.so добавлен в /etc/pam.d/system-login"
else
    echo "Модуль pam_dumb_runtime_dir.so уже присутствует в /etc/pam.d/system-login"
fi

# Дополнительная страховка для /etc/pam.d/greetd, если он не подключает system-login
if [ -f /etc/pam.d/greetd ] && ! grep -qE "system-login|pam_dumb_runtime_dir\.so" /etc/pam.d/greetd; then
    echo "session optional pam_dumb_runtime_dir.so" | sudo tee -a /etc/pam.d/greetd >/dev/null
    echo "Модуль pam_dumb_runtime_dir.so добавлен в /etc/pam.d/greetd"
fi

echo "=== Шаг 4: Настройка правил Polkit для работы без elogind ==="
sudo mkdir -p /etc/polkit-1/rules.d
sudo tee /etc/polkit-1/rules.d/50-wheel.rules >/dev/null << 'EOF'
polkit.addRule(function(action, subject) {
    if (subject.isInGroup("wheel")) {
        return polkit.Result.YES;
    }
});
EOF

echo "=== Шаг 5: Настройка звука (PipeWire + WirePlumber + ALSA) ==="
sudo mkdir -p /etc/pipewire/pipewire.conf.d /etc/alsa/conf.d
sudo ln -sf /usr/share/examples/wireplumber/10-wireplumber.conf /etc/pipewire/pipewire.conf.d/
sudo ln -sf /usr/share/examples/pipewire/20-pipewire-pulse.conf /etc/pipewire/pipewire.conf.d/
sudo ln -sf /usr/share/alsa/alsa.conf.d/50-pipewire.conf /etc/alsa/conf.d/
sudo ln -sf /usr/share/alsa/alsa.conf.d/99-pipewire-default.conf /etc/alsa/conf.d/

echo "=== Шаг 6: Настройка экрана входа (greetd + Niri + ReGreet) ==="
if [ -f /usr/share/wayland-sessions/niri.desktop ]; then
    sudo sed -i 's|^Exec=.*|Exec=dbus-run-session niri --session|' /usr/share/wayland-sessions/niri.desktop
fi

sudo mkdir -p /etc/greetd
sudo tee /etc/greetd/niri-greeter.kdl >/dev/null << 'EOF'
spawn-at-startup "sh" "-c" "regreet; niri msg action quit --skip-confirmation"

hotkey-overlay {
    skip-at-startup
}

layout {
    gaps 0
}
EOF

sudo tee /etc/greetd/config.toml >/dev/null << EOF
[terminal]
vt = 7

[default_session]
command = "sh -c 'mkdir -p /tmp/greeter-runtime && chmod 700 /tmp/greeter-runtime && HOME=/tmp/greeter-runtime XDG_RUNTIME_DIR=/tmp/greeter-runtime exec dbus-run-session niri --config /etc/greetd/niri-greeter.kdl'"
user = "$GREETER_USER"
EOF

if [ ! -f /etc/greetd/regreet.toml ] && [ -f /usr/share/examples/ReGreet/regreet.sample.toml ]; then
    sudo cp /usr/share/examples/ReGreet/regreet.sample.toml /etc/greetd/regreet.toml
fi

echo "=== Шаг 7: Переключение системных служб runit ==="
sudo rm -f /var/service/dhcpcd /var/service/wpa_supplicant

for srv in dbus seatd polkitd NetworkManager bluetoothd power-profiles-daemon greetd; do
    if [ -d "/etc/sv/$srv" ]; then
        sudo ln -sfn "/etc/sv/$srv" "/var/service/$srv"
        echo "Включена служба: $srv"
    else
        echo "Предупреждение: служба /etc/sv/$srv не найдена!"
    fi
done

echo ""
echo "=================================================================="
echo "База успешно установлена и настроена!"
echo "После входа в Niri добавьте в ~/.config/niri/config.kdl запуск звука:"
echo 'spawn-at-startup "pipewire"'
echo "Для перезагрузки выполните: sudo reboot"
echo "=================================================================="
