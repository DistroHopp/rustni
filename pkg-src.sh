#!/usr/bin/env bash

VOID_PKGS_DIR="${VOID_PKGS_DIR:-$HOME/void-packages}"
VUP_REPO_URL="https://github.com/VUP-Linux/vup.git"
VUP_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/vup-repo"

if [ ! -d "$VOID_PKGS_DIR/srcpkgs" ]; then
    echo "Ошибка: не найдена директория $VOID_PKGS_DIR/srcpkgs"
    exit 1
fi

if ! command -v fzf >/dev/null 2>&1; then
    echo "Ошибка: не установлен fzf (sudo xbps-install -S fzf)"
    exit 1
fi

# Режим превью для fzf
if [ "$1" = "--preview-source" ]; then
    item="$2"
    if [[ "$item" == *" (unofficial)" ]]; then
        pkg="${item% (unofficial)}"
        tmpl_file=$(find "$VUP_DIR" -path "*/${pkg}/template" 2>/dev/null | head -n1)
        if [ -n "$tmpl_file" ]; then
            bat --style=plain --color=always "$tmpl_file" 2>/dev/null || cat "$tmpl_file"
        fi
    else
        bat --style=plain --color=always "$VOID_PKGS_DIR/srcpkgs/$item/template" 2>/dev/null || \
            cat "$VOID_PKGS_DIR/srcpkgs/$item/template"
    fi
    exit 0
fi

tsize=$(stty size 2>/dev/null || echo "24 80")
cols=$(echo "$tsize" | awk '{print $2}')

mkdir -p "$(dirname "$VUP_DIR")"
if [ ! -d "$VUP_DIR/.git" ]; then
    rm -rf "$VUP_DIR"
    git clone --depth 1 --filter=blob:none --sparse "$VUP_REPO_URL" "$VUP_DIR" >/dev/null 2>&1 && \
        git -C "$VUP_DIR" sparse-checkout set vup/srcpkgs >/dev/null 2>&1 || true
else
    (git -C "$VUP_DIR" pull --ff-only >/dev/null 2>&1 &)
fi

build_and_install () {
    cd "$VOID_PKGS_DIR" || exit 1
    for pkg in "$@"; do
        echo ">>> Сборка: $pkg"
        ./xbps-src pkg "$pkg" || exit 1
    done
    sudo xbps-install -S -f \
        --repository="$VOID_PKGS_DIR/hostdir/binpkgs" \
        --repository="$VOID_PKGS_DIR/hostdir/binpkgs/nonfree" \
        "$@"
}

remove_pkg_and_template () {
    local pkg="$1"
    cd "$VOID_PKGS_DIR" || exit 1

    echo ">>> Удаление пакета '$pkg' из системы..."
    if ! sudo xbps-remove -R "$pkg" </dev/tty; then
        echo "Удаление отменено."
        return 1
    fi

    ./xbps-src clean "$pkg" >/dev/null 2>&1 || true
    rm -f "$VOID_PKGS_DIR/hostdir/binpkgs/${pkg}-"*.xbps \
          "$VOID_PKGS_DIR/hostdir/binpkgs/nonfree/${pkg}-"*.xbps 2>/dev/null || true

    # Удаляем шаблон, только если он сторонний (не из официального git void-packages)
    if [ -d "$VOID_PKGS_DIR/srcpkgs/$pkg" ]; then
        if git -C "$VOID_PKGS_DIR" ls-files --error-unmatch "srcpkgs/$pkg" >/dev/null 2>&1; then
            git -C "$VOID_PKGS_DIR" checkout -- "srcpkgs/$pkg" 2>/dev/null || true
        else
            echo ">>> Удаление шаблона '$pkg' из $VOID_PKGS_DIR/srcpkgs..."
            rm -rf "$VOID_PKGS_DIR/srcpkgs/$pkg"
        fi
    fi
}

prepare_vup_template () {
    local pkg="$1"
    local src_dir
    src_dir=$(find "$VUP_DIR" -type d -name "$pkg" -exec test -f "{}/template" \; -print 2>/dev/null | head -n1)
    if [ -z "$src_dir" ]; then
        echo "Ошибка: не найдена папка пакета '$pkg' в $VUP_DIR"
        exit 1
    fi
    echo ">>> Копирование '$pkg' из VUP в $VOID_PKGS_DIR/srcpkgs/..."
    rm -rf "$VOID_PKGS_DIR/srcpkgs/$pkg"
    cp -r "$src_dir" "$VOID_PKGS_DIR/srcpkgs/"
}

if [[ "$cols" -gt 35 ]]; then
    clear
    echo '
     __     __          _       _
     \ \   / /   ___   (_)   __| |
      \ \ / /   / _ \  | |  / _` |
       \ V /   | (_) | | | | (_| |
        \_/     \___/  |_|  \__,_|
    '
fi

SCRIPT_PATH="$(realpath "$0")"

local_pkgs=$(find "$VOID_PKGS_DIR/srcpkgs" -mindepth 1 -maxdepth 1 -type d -printf "%f\n" | sort)
vup_pkgs=$(find "$VUP_DIR" -name "template" -printf "%h\n" 2>/dev/null | xargs -r -n1 basename | sort -u | \
    while IFS= read -r p; do
        [ -n "$p" ] && [ ! -d "$VOID_PKGS_DIR/srcpkgs/$p" ] && echo "${p} (unofficial)"
    done)

selected=$( { echo "$local_pkgs"; echo "$vup_pkgs"; } | grep -v '^$' | \
    fzf -m --style=full --color=dark --layout=default --height=80% --border \
    --preview "bash '$SCRIPT_PATH' --preview-source {}" \
    --preview-window=down:50%)

if [ -n "$selected" ]; then
    clear
    PKGS_TO_BUILD=()

    while IFS= read -r line; do
        [ -z "$line" ] && continue

        is_unofficial=0
        if [[ "$line" == *" (unofficial)" ]]; then
            pkg="${line% (unofficial)}"
            is_unofficial=1
        else
            pkg="$line"
        fi

        # Проверяем, установлен ли уже этот пакет в системе
        if xbps-query "$pkg" >/dev/null 2>&1; then
            echo "Пакет '$pkg' уже установлен в системе."
            echo "1) Удалить пакет и шаблон"
            echo "2) Пересобрать и переустановить"
            echo "3) Пропустить"
            read -rp "Выбор [1-3]: " action </dev/tty

            case "$action" in
                1)
                    remove_pkg_and_template "$pkg"
                    ;;
                2)
                    [ "$is_unofficial" -eq 1 ] && prepare_vup_template "$pkg"
                    PKGS_TO_BUILD+=("$pkg")
                    ;;
                *)
                    echo "Пропущено: $pkg"
                    ;;
            esac
        else
            [ "$is_unofficial" -eq 1 ] && prepare_vup_template "$pkg"
            PKGS_TO_BUILD+=("$pkg")
        fi
    done <<< "$selected"

    if [ ${#PKGS_TO_BUILD[@]} -gt 0 ]; then
        build_and_install "${PKGS_TO_BUILD[@]}"
    fi
else
    clear
fi
