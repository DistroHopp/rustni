
Rustni — Void Linux Wayland Setup (niri без elogind)

Готовый скрипт автоматического развертывания легковесного Wayland-окружения на базе композитора niri для Void Linux (чистый runit + seatd + turnstile, без elogind и systemd).

Состав сборки

Композитор
	niri (скроллируемый тайлинг на Wayland)
Экран входа
	greetd + ReGreet (запускается на vt 7, кнопки выключения/перезагрузки настроены)
Сессия и права
	seatd + turnstile + dbus + polkit
Панель и виджеты
	wayle + wayle-settings
Терминал
	rio
Лаунчеры
	raffi и fuzzel
Обои
	awww (awww-daemon)
Порталы XDG
	xdg-desktop-portal + кастомный бэкенд xdg-desktop-portal-gpui
Звук и Bluetooth
	PipeWire + WirePlumber + alsa-pipewire + BlueZ (libspa-bluetooth)
Сеть и питание
	NetworkManager (с автоматическим переносом Wi-Fi из wpa_supplicant) + power-profiles-daemon
Дополнительно
	Strata


Требования

• Чистая минимальная установка Void Linux (glibc, runit).
• Подключенный интернет (Ethernet или Wi-Fi через wpa_supplicant).
• Видеокарта Intel или AMD (устанавливаются открытые драйверы mesa-dri и mesa-vulkan-*).
• Обычный пользователь с правами sudo (группа wheel). Запускать скрипт от root запрещено.
<img width="1911" height="1060" alt="Screenshot from 2026-12-29 22-07-31" src="https://github.com/user-attachments/assets/39424607-fcec-4f9a-990b-66899b7232a7" />
<img width="1911" height="1060" alt="Screenshot from 2026-12-29 22-10-39" src="https://github.com/user-attachments/assets/44faeec8-ac4a-4bfa-9664-b57ac9e3a7d8" />
<img width="1911" height="1060" alt="Screenshot from 2026-12-29 22-11-34" src="https://github.com/user-attachments/assets/f9f296a8-be99-4988-8182-ab8a8dd79738" />
