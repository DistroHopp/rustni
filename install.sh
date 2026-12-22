#!/usr/bin/env bash
set -euo pipefail

# ВНИМАНИЕ: замени \. на обычную точку . в адресе репозитория
REPO_URL="https://github\.com/DistroHopp/rustni\.git"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

# Проверка запуска от root и определение реального пользователя
if [[ $EUID -ne 0 ]]; then
  echo -e "${RED}Ошибка: запустите скрипт от имени root (через sudo).${NC}"
  exit 1
fi

if [[ -z "${SUDO_USER:-}" || "$SUDO_USER" == "root" ]]; then
  echo -e "${RED}Ошибка: запустите скрипт через sudo от обычного пользователя (не из чистой сессии root).${NC}"
  exit 1
fi

TARGET_USER="$SUDO_USER"
TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
chown "$TARGET_USER:$TARGET_USER" "$TMP_DIR"

echo "=== 1. Проверка Fedora, настройка репозиториев и базовых утилит ==="
if [[ ! -f /etc/os-release ]] || ! grep -q '^ID=fedora$' /etc/os-release; then
  echo -e "${RED}Ошибка: не доступный дистрибутив${NC}"
  exit 1
fi

# Принудительно используем IPv4 для DNF, чтобы избежать таймаутов curl (28)
if ! grep -q '^ip_resolve=' /etc/dnf/dnf.conf 2>/dev/null; then
  echo 'ip_resolve=4' >> /etc/dnf/dnf.conf
fi

read -rp "Отключить репозиторий fedora-cisco-openh264 (рекомендуется без VPN)? [y/N]: " disable_cisco < /dev/tty
if [[ "${disable_cisco,,}" =~ ^(y|yes|д|да)$ ]]; then
  dnf config-manager setopt fedora-cisco-openh264.enabled=0 2>/dev/null || \
  dnf config-manager --set-disabled fedora-cisco-openh264 2>/dev/null || true
  echo -e "${GREEN}Репозиторий fedora-cisco-openh264 отключён.${NC}"
fi

# ВНИМАНИЕ: замени \. на обычную точку . в ссылках RPM Fusion ниже
read -rp "Подключить репозитории RPM Fusion (Free и Nonfree)? [y/N]: " enable_fusion < /dev/tty
if [[ "${enable_fusion,,}" =~ ^(y|yes|д|да)$ ]]; then
  dnf install -y \
    "https://download1\.rpmfusion\.org/free/fedora/rpmfusion-free-release-$(rpm -E %fedora)\.noarch\.rpm" \
    "https://download1\.rpmfusion\.org/nonfree/fedora/rpmfusion-nonfree-release-$(rpm -E %fedora)\.noarch\.rpm"
  echo -e "${GREEN}Репозитории RPM Fusion подключены.${NC}"
fi

dnf install -y git git-lfs file
sudo -u "$TARGET_USER" git lfs install

echo "=== 2. Клонирование репозитория и установка зависимостей бинарников ==="
sudo -u "$TARGET_USER" git clone "$REPO_URL" "$TMP_DIR/repo"
(cd "$TMP_DIR/repo" && sudo -u "$TARGET_USER" git lfs pull)

FOUND_LIBS=()
MISSING_LIBS=()

while IFS= read -r -d '' bin_file; do
  if file -b "$bin_file" | grep -q "ELF"; then
    echo "Анализ бинарника: $(basename "$bin_file")"
    while IFS= read -r line; do
      if [[ "$line" == *"not found"* ]]; then
        lib_name="$(awk '{print $1}' <<< "$line")"
        MISSING_LIBS+=("$lib_name")
      elif [[ "$line" == *"=> /"* ]]; then
        lib_path="$(awk '{print $3}' <<< "$line")"
        [[ -e "$lib_path" ]] && FOUND_LIBS+=("$lib_path")
      fi
    done < <(ldd "$bin_file" 2>/dev/null || true)
  fi
done < <(find "$TMP_DIR/repo/bin" -type f -print0)

echo "Поиск соответствующих RPM-пакетов в системе и репозиториях Fedora (подождите)..."
mapfile -t REQUIRED_PACKAGES < <(
  {
    if [[ ${#FOUND_LIBS[@]} -gt 0 ]]; then
      printf "%s\n" "${FOUND_LIBS[@]}" | sort -u | xargs -r rpm -qf --qf '%{NAME}\n' 2>/dev/null || true
    fi

    if [[ ${#MISSING_LIBS[@]} -gt 0 ]]; then
      mapfile -t WHATPROVIDES_ARGS < <(printf "*/%s\n" "${MISSING_LIBS[@]}" | sort -u)
      dnf repoquery --arch=x86_64 --qf '%{NAME}\n' --whatprovides "${WHATPROVIDES_ARGS[@]}" 2>/dev/null || true
    fi
  } | sort -u
)

if [[ ${#REQUIRED_PACKAGES[@]} -gt 0 ]]; then
  echo -e "${YELLOW}Установка зависимостей:${NC} ${REQUIRED_PACKAGES[*]}"
  dnf install -y "${REQUIRED_PACKAGES[@]}"
else
  echo -e "${GREEN}Дополнительные пакеты не требуются.${NC}"
fi

echo "=== 3. Настройка ReGreet (greetd + Niri) ==="
dnf install -y greetd

install -Dm755 "$TMP_DIR/repo/bin/regreet/regreet" /usr/local/bin/regreet
install -Dm755 "$TMP_DIR/repo/bin/niri/niri" /usr/local/bin/niri
restorecon -v /usr/local/bin/regreet /usr/local/bin/niri || true

mkdir -p /var/lib/regreet /var/log/regreet
chown -R greeter:greeter /var/lib/regreet /var/log/regreet

mkdir -p /etc/greetd
cat > /etc/greetd/niri.kdl <<'EOF'
spawn-sh-at-startup "regreet; niri msg action quit --skip-confirmation"

hotkey-overlay {
    skip-at-startup
}
EOF

cat > /etc/greetd/config.toml <<'EOF'
[terminal]
vt = 2

[default_session]
command = "env GTK_USE_PORTAL=0 GDK_DEBUG=no-portals dbus-run-session /usr/local/bin/niri --config /etc/greetd/niri.kdl"
user = "greeter"
EOF

systemctl disable gdm sddm lightdm 2>/dev/null || true
systemctl enable greetd.service

echo "=== 4. Установка и настройка Wayle ==="
install -Dm755 "$TMP_DIR/repo/bin/wayle/wayle" /usr/local/bin/wayle
install -Dm755 "$TMP_DIR/repo/bin/wayle/wayle-settings" /usr/local/bin/wayle-settings
restorecon -v /usr/local/bin/wayle /usr/local/bin/wayle-settings || true

dnf install -y pipewire-pulseaudio wireplumber NetworkManager bluez upower power-profiles-daemon
systemctl enable --now bluetooth NetworkManager upower power-profiles-daemon 2>/dev/null || true

mkdir -p "$TARGET_HOME/.local/share/wayle/icons" "$TARGET_HOME/.config/wayle"
cp -r "$TMP_DIR/repo/assets/wayle/icons/." "$TARGET_HOME/.local/share/wayle/icons/"
chown -R "$TARGET_USER:$TARGET_USER" "$TARGET_HOME/.local/share/wayle" "$TARGET_HOME/.config/wayle"
sudo -u "$TARGET_USER" gtk-update-icon-cache -f -t "$TARGET_HOME/.local/share/wayle/icons/hicolor" 2>/dev/null || true

echo "=== 5. Настройка XDG и установка xdg-desktop-portal-gpui ==="
dnf install -y xdg-desktop-portal xdg-desktop-portal-gtk oo7

install -Dm755 "$TMP_DIR/repo/bin/xdg/xdg-desktop-portal-gpui" /usr/lib/xdg-desktop-portal-gpui
restorecon -v /usr/lib/xdg-desktop-portal-gpui || true

install -Dm644 "$TMP_DIR/repo/assets/xdg/gpui.portal" /usr/share/xdg-desktop-portal/portals/gpui.portal
install -Dm644 "$TMP_DIR/repo/assets/xdg/org.freedesktop.impl.portal.desktop.gpui.service" /usr/share/dbus-1/services/org.freedesktop.impl.portal.desktop.gpui.service
install -Dm644 "$TMP_DIR/repo/assets/xdg/xdg-desktop-portal-gpui.service" /usr/lib/systemd/user/xdg-desktop-portal-gpui.service
install -Dm644 "$TMP_DIR/repo/assets/xdg/config.toml" /usr/share/doc/xdg-desktop-portal-gpui/config.toml

sed -i 's|^Exec=.*|Exec=/usr/lib/xdg-desktop-portal-gpui|' /usr/share/dbus-1/services/org.freedesktop.impl.portal.desktop.gpui.service
sed -i 's|^ExecStart=.*|ExecStart=/usr/lib/xdg-desktop-portal-gpui|' /usr/lib/systemd/user/xdg-desktop-portal-gpui.service

install -Dm644 "$TMP_DIR/repo/assets/niri/niri-portals.conf" /usr/share/xdg-desktop-portal/niri-portals.conf
sed -i 's|^default=gnome;gpui;|default=gpui;gtk;|' /usr/share/xdg-desktop-portal/niri-portals.conf

echo "=== 6. Установка Raffi, awww, Strata, WezTerm и шрифтов ==="
dnf install -y \
  google-noto-sans-fonts google-noto-emoji-fonts jetbrains-mono-fonts-all fontawesome-fonts-all \
  fuzzel bubblewrap gvfs udiskie

if ! dnf install -y wezterm 2>/dev/null; then
  dnf copr enable -y wezterm/wezterm-nightly
  dnf install -y wezterm
fi

install -Dm755 "$TMP_DIR/repo/bin/raffi/raffi" /usr/local/bin/raffi
install -Dm755 "$TMP_DIR/repo/bin/awww/awww" /usr/local/bin/awww
install -Dm755 "$TMP_DIR/repo/bin/awww/awww-daemon" /usr/local/bin/awww-daemon
install -Dm755 "$TMP_DIR/repo/bin/strata/strata" /usr/local/bin/strata
restorecon -v /usr/local/bin/raffi /usr/local/bin/awww /usr/local/bin/awww-daemon /usr/local/bin/strata || true

mkdir -p "$TARGET_HOME/.config/raffi" "$TARGET_HOME/.config/strata"
chown -R "$TARGET_USER:$TARGET_USER" "$TARGET_HOME/.config/raffi" "$TARGET_HOME/.config/strata"

echo "=== 7. Установка сессии Niri, системных файлов и конфига ==="
install -Dm755 "$TMP_DIR/repo/bin/niri/niri-session" /usr/local/bin/niri-session
restorecon -v /usr/local/bin/niri-session || true

install -Dm644 "$TMP_DIR/repo/assets/niri/niri.desktop" /usr/share/wayland-sessions/niri.desktop
sed -i 's|^Exec=niri-session|Exec=/usr/local/bin/niri-session|' /usr/share/wayland-sessions/niri.desktop

install -Dm644 "$TMP_DIR/repo/assets/niri/niri.service" /usr/lib/systemd/user/niri.service
install -Dm644 "$TMP_DIR/repo/assets/niri/niri-shutdown.target" /usr/lib/systemd/user/niri-shutdown.target

install -Dm644 "$TMP_DIR/repo/assets/niri/rs.bxt.niri.desktop" /usr/share/applications/rs.bxt.niri.desktop
install -Dm644 "$TMP_DIR/repo/assets/niri/niri.svg" /usr/share/icons/hicolor/scalable/apps/niri.svg
install -Dm644 "$TMP_DIR/repo/assets/niri/niri.png" /usr/share/icons/hicolor/128x128/apps/niri.png
gtk-update-icon-cache -f -t /usr/share/icons/hicolor 2>/dev/null || true

install -Dm644 "$TMP_DIR/repo/assets/niri/config.kdl" "$TARGET_HOME/.config/niri/config.kdl"
chown -R "$TARGET_USER:$TARGET_USER" "$TARGET_HOME/.config/niri"

echo -e "${GREEN}=== Установка завершена! Перезагрузите систему (sudo reboot), чтобы войти через ReGreet в Niri ===${NC}"
