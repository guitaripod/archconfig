#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DOTFILES="$(dirname "$SCRIPT_DIR")/home"
HOST="$(cat /etc/hostname)"

echo "=== Dotfiles Linker ==="
echo "Source: $DOTFILES"
echo "Target: $HOME"
echo ""

link_file() {
    local src="$1"
    local dst="$2"

    if [[ -e "$dst" && ! -L "$dst" ]]; then
        echo "  Backing up existing: $dst -> $dst.backup"
        mv "$dst" "$dst.backup"
    fi

    ln -sfn "$src" "$dst"
    echo "  Linked: $dst"
}

has_nvidia_gpu() {
    [[ -e /proc/driver/nvidia/version ]]
}

echo "[1/14] Linking shell configs..."
link_file "$DOTFILES/.bashrc" "$HOME/.bashrc"
link_file "$DOTFILES/.bash_profile" "$HOME/.bash_profile"
link_file "$DOTFILES/.bash_aliases" "$HOME/.bash_aliases"
link_file "$DOTFILES/.bash_logout" "$HOME/.bash_logout"

echo "[2/14] Linking editor configs..."
link_file "$DOTFILES/.vimrc" "$HOME/.vimrc"
if [[ -d "$HOME/.config/nvim/.git" ]]; then
    git -C "$HOME/.config/nvim" pull
else
    rm -rf "$HOME/.config/nvim"
    git clone git@github.com:guitaripod/rawdog.ml.nvim.git "$HOME/.config/nvim"
fi
mkdir -p "$HOME/.config/zed"
link_file "$DOTFILES/.config/zed/settings.json" "$HOME/.config/zed/settings.json"

echo "[3/14] Linking git configs..."
link_file "$DOTFILES/.gitconfig" "$HOME/.gitconfig"
mkdir -p "$HOME/.config/git"
link_file "$DOTFILES/.config/git/ignore" "$HOME/.config/git/ignore"

echo "[4/14] Linking terminal configs..."
if [[ -d "$HOME/.config/ghostty/.git" ]]; then
    git -C "$HOME/.config/ghostty" pull
else
    rm -rf "$HOME/.config/ghostty"
    git clone git@github.com:guitaripod/ghostty-config.git "$HOME/.config/ghostty"
fi
MACHINE_CONFIG="$HOME/.config/ghostty/machines/$(cat /etc/hostname)"
if [[ -f "$MACHINE_CONFIG" ]]; then
    ln -sf "machines/$(cat /etc/hostname)" "$HOME/.config/ghostty/local"
fi
mkdir -p "$HOME/.config/btop"
link_file "$DOTFILES/.config/btop/btop.conf" "$HOME/.config/btop/btop.conf"

# delegate: host.yml is a real per-machine file, not a symlink (see the delegate skill)
DELEGATE_OVERLAY="$DOTFILES/.config/delegate/machines/$HOST.yml"
if [[ -f "$DELEGATE_OVERLAY" ]]; then
    mkdir -p "$HOME/.config/delegate"
    rm -f "$HOME/.config/delegate/host.yml"
    install -Dm 644 "$DELEGATE_OVERLAY" "$HOME/.config/delegate/host.yml"
    echo "  Copied: $HOME/.config/delegate/host.yml"
else
    echo "  Skipped delegate overlay (no $DELEGATE_OVERLAY)"
fi

# opencode: per-machine models/MCPs overlay (shared config lives in claudeconfig)
OPENCODE_OVERLAY="$DOTFILES/.config/opencode/machines/$HOST.json"
if [[ -f "$OPENCODE_OVERLAY" ]]; then
    mkdir -p "$HOME/.config/opencode"
    link_file "$OPENCODE_OVERLAY" "$HOME/.config/opencode/opencode.local.json"
else
    echo "  Skipped opencode overlay (no $OPENCODE_OVERLAY)"
fi

echo "[5/14] Setting up Claude Code config (claudeconfig)..."
if [[ -d "$HOME/claudeconfig/.git" ]]; then
    git -C "$HOME/claudeconfig" pull
else
    git clone git@github.com:guitaripod/claudeconfig.git "$HOME/claudeconfig"
fi
"$HOME/claudeconfig/scripts/link.sh"
mkdir -p "$HOME/.claude/rules"
for rule in "$DOTFILES"/.claude/rules/*.md; do
    name="$(basename "$rule")"
    case "$name" in
        arch.md)
            if [[ "$HOST" != arch ]]; then
                rm -f "$HOME/.claude/rules/$name"
                echo "  Skipped: $name (arch only)"
                continue
            fi
            ;;
        x1carbon.md)
            if [[ "$HOST" != x1carbon ]]; then
                rm -f "$HOME/.claude/rules/$name"
                echo "  Skipped: $name (x1carbon only)"
                continue
            fi
            ;;
    esac
    link_file "$rule" "$HOME/.claude/rules/$name"
done

echo "[6/14] Copying KDE configs (no symlinks - KDE overwrites them)..."
cp "$DOTFILES/.config/kde/kdeglobals" "$HOME/.config/"
cp "$DOTFILES/.config/kde/kwinrc" "$HOME/.config/"
cp "$DOTFILES/.config/kde/kglobalshortcutsrc" "$HOME/.config/"
cp "$DOTFILES/.config/kde/kwinrulesrc" "$HOME/.config/"
cp "$DOTFILES/.config/kde/plasmashellrc" "$HOME/.config/"
cp "$DOTFILES/.config/kde/khotkeysrc" "$HOME/.config/"
cp "$DOTFILES/.config/kde/klipperrc" "$HOME/.config/"
cp "$DOTFILES/.config/kcminputrc" "$HOME/.config/"
mkdir -p "$HOME/.local/share/kwin/scripts/glint/contents/code"
link_file "$DOTFILES/.local/share/kwin/scripts/glint/metadata.json" "$HOME/.local/share/kwin/scripts/glint/metadata.json"
link_file "$DOTFILES/.local/share/kwin/scripts/glint/contents/code/main.js" "$HOME/.local/share/kwin/scripts/glint/contents/code/main.js"

echo "[7/14] Linking SSH config..."
mkdir -p "$HOME/.ssh"
link_file "$DOTFILES/.ssh/config" "$HOME/.ssh/config"

echo "[8/14] Linking XDG configs..."
link_file "$DOTFILES/.config/mimeapps.list" "$HOME/.config/mimeapps.list"
link_file "$DOTFILES/.config/user-dirs.dirs" "$HOME/.config/user-dirs.dirs"
mkdir -p "$HOME/.config/pacman"
link_file "$DOTFILES/.config/pacman/makepkg.conf" "$HOME/.config/pacman/makepkg.conf"

echo "[9/14] Linking autostart entries..."
mkdir -p "$HOME/.config/autostart"
rm -f "$HOME/.config/autostart/themeswitch.desktop"
link_file "$DOTFILES/.config/autostart/xmousepasteblock.desktop" "$HOME/.config/autostart/xmousepasteblock.desktop"
if [[ "$HOST" == arch ]]; then
    link_file "$DOTFILES/.config/autostart/hdr-game-restore.desktop" "$HOME/.config/autostart/hdr-game-restore.desktop"
else
    rm -f "$HOME/.config/autostart/hdr-game-restore.desktop"
fi

echo "[10/14] Linking PipeWire configs..."
mkdir -p "$HOME/.config/pipewire/pipewire.conf.d"
link_file "$DOTFILES/.config/pipewire/pipewire.conf.d/10-low-latency.conf" "$HOME/.config/pipewire/pipewire.conf.d/10-low-latency.conf"
mkdir -p "$HOME/.config/pipewire/pipewire-pulse.conf.d"
link_file "$DOTFILES/.config/pipewire/pipewire-pulse.conf.d/20-sunshine-capture.conf" "$HOME/.config/pipewire/pipewire-pulse.conf.d/20-sunshine-capture.conf"

mkdir -p "$HOME/.config/circadia"
link_file "$DOTFILES/.config/circadia/config.toml" "$HOME/.config/circadia/config.toml"

mkdir -p "$HOME/.config/ThemeSwitch"
link_file "$DOTFILES/.config/ThemeSwitch/settings.json" "$HOME/.config/ThemeSwitch/settings.json"

mkdir -p "$HOME/.config/mpv"
link_file "$DOTFILES/.config/mpv/mpv.conf" "$HOME/.config/mpv/mpv.conf"
link_file "$DOTFILES/.config/mpv/input.conf" "$HOME/.config/mpv/input.conf"
link_file "$DOTFILES/.config/mpv/scripts" "$HOME/.config/mpv/scripts"

if [[ "$HOST" == arch ]]; then
    for app in llama-swap qbt-sorter nouto nalka kaiku rounds shotcaller unrager crucible-server; do
        mkdir -p "$HOME/.config/$app"
    done
    link_file "$DOTFILES/.config/llama-swap/config.yaml" "$HOME/.config/llama-swap/config.yaml"
    link_file "$DOTFILES/.config/qbt-sorter/taxonomy.toml" "$HOME/.config/qbt-sorter/taxonomy.toml"
    link_file "$DOTFILES/.config/nouto/selection.toml" "$HOME/.config/nouto/selection.toml"
    link_file "$DOTFILES/.config/nalka/config.toml" "$HOME/.config/nalka/config.toml"
    link_file "$DOTFILES/.config/kaiku/config.toml" "$HOME/.config/kaiku/config.toml"
    link_file "$DOTFILES/.config/rounds/config.toml" "$HOME/.config/rounds/config.toml"
    link_file "$DOTFILES/.config/shotcaller/shotcaller.toml" "$HOME/.config/shotcaller/shotcaller.toml"
    link_file "$DOTFILES/.config/shotcaller/dev.toml" "$HOME/.config/shotcaller/dev.toml"
    link_file "$DOTFILES/.config/unrager/filter.toml" "$HOME/.config/unrager/filter.toml"
    link_file "$DOTFILES/.config/crucible-server/config.toml" "$HOME/.config/crucible-server/config.toml"
fi

echo "[11/14] Linking browser configs..."
if has_nvidia_gpu; then
    link_file "$DOTFILES/.config/vivaldi-stable.conf" "$HOME/.config/vivaldi-stable.conf"
else
    echo "  Skipped vivaldi-stable.conf (no NVIDIA GPU)"
fi

echo "[12/14] Installing custom scripts..."
mkdir -p "$HOME/.local/bin"
for script in toggle-perf guitar tailsend clip-to-twitter applink; do
    cp "$SCRIPT_DIR/$script.sh" "$HOME/.local/bin/$script"
    chmod +x "$HOME/.local/bin/$script"
done
cp "$SCRIPT_DIR/applink-picker.py" "$HOME/.local/bin/applink-picker"
chmod +x "$HOME/.local/bin/applink-picker"

if [[ "$HOST" == arch ]]; then
    for script in obsbot-fix-whitebalance qbt-add ufc-rss-fetch github-mirror hdr-game fix-displays; do
        cp "$SCRIPT_DIR/$script.sh" "$HOME/.local/bin/$script"
        chmod +x "$HOME/.local/bin/$script"
    done
    for script in steam-taskbar-icons.py upscayl-watch.py game-cores.py game-yield.py swtor-autologin.py; do
        dest="${script%.py}"
        cp "$SCRIPT_DIR/$script" "$HOME/.local/bin/$dest"
        chmod +x "$HOME/.local/bin/$dest"
    done
    mkdir -p "$HOME/.config/searxng"
    cp "$DOTFILES/.config/searxng/settings.yml" "$DOTFILES/.config/searxng/compose.yml" "$HOME/.config/searxng/"
    [ -f "$HOME/.config/searxng/secret.env" ] || (umask 077 && printf 'SEARXNG_SECRET=%s\n' "$(openssl rand -hex 32)" > "$HOME/.config/searxng/secret.env")
    docker compose -f "$HOME/.config/searxng/compose.yml" up -d >/dev/null 2>&1 || echo "  searxng did not start: docker compose -f ~/.config/searxng/compose.yml up -d"
    mkdir -p "$HOME/.config/upscayl-watch" "$HOME/.local/state/upscayl-watch" "$HOME/.config/talteen"
    cp "$DOTFILES/.config/talteen/config.toml" "$HOME/.config/talteen/config.toml"
    command -v talteen >/dev/null || echo "  talteen is not installed: cargo install talteen"
    command -v github-backup >/dev/null || echo "  github-backup is not installed: uv tool install github-backup"
    command -v mediaforge >/dev/null || echo "  mediaforge is not installed: cargo install --git https://github.com/guitaripod/mediaforge"
    [ -e "$HOME/.config/upscayl-watch/config.toml" ] || cp "$DOTFILES/.config/upscayl-watch/config.toml" "$HOME/.config/upscayl-watch/"
fi

mkdir -p "$HOME/.local/share/kio/servicemenus" "$HOME/.local/share/applications"
cp "$DOTFILES/.local/share/kio/servicemenus/tailsend.desktop" "$HOME/.local/share/kio/servicemenus/"
chmod +x "$HOME/.local/share/kio/servicemenus/tailsend.desktop"
cp "$DOTFILES/.local/share/applications/tailsend-clipboard.desktop" "$HOME/.local/share/applications/"
cp "$DOTFILES/.local/share/applications/applink.desktop" "$HOME/.local/share/applications/"
cp "$DOTFILES/.local/share/applications/rec-toggle.desktop" "$HOME/.local/share/applications/"
mkdir -p "$HOME/.config/applink"
link_file "$DOTFILES/.config/applink/links.tsv" "$HOME/.config/applink/links.tsv"

echo "[13/14] Installing user services..."
mkdir -p "$HOME/.config/systemd/user"
for unit in taildrop.service themeswitch.service; do
    cp "$DOTFILES/.config/systemd/user/$unit" "$HOME/.config/systemd/user/"
done

if [[ "$HOST" == arch ]]; then
    for unit in omp-auth-broker.service obsbot-fix-whitebalance.service \
        qbittorrent-nox.service talteen.service talteen.timer \
        ufc-rss-fetch.service ufc-rss-fetch.timer steam-taskbar-icons.service steam-taskbar-icons.path upscayl-watch.service \
        github-mirror@.service github-mirror-backup.timer github-mirror-sync.timer github-mirror-verify.timer \
        mediaforge.service glint-capture.service game-yield.service; do
        cp "$DOTFILES/.config/systemd/user/$unit" "$HOME/.config/systemd/user/"
    done
    for unit in tailscode-server opencode-serve omp-bridge llama-swap unrager-serve; do
        mkdir -p "$HOME/.config/systemd/user/$unit.service.d"
        cp "$DOTFILES/.config/systemd/user/$unit.service.d/resilience.conf" "$HOME/.config/systemd/user/$unit.service.d/"
    done
    if [[ -f "$HOME/.config/systemd/user/claude-bridge.service" ]]; then
        mkdir -p "$HOME/.config/systemd/user/claude-bridge.service.d"
        cp "$DOTFILES/.config/systemd/user/tailscode-server.service.d/resilience.conf" "$HOME/.config/systemd/user/claude-bridge.service.d/"
    fi
    cp "$DOTFILES/.local/share/applications/qbittorrent-nox.desktop" "$HOME/.local/share/applications/"
elif [[ "$HOST" == x1carbon ]]; then
    cp "$DOTFILES/.config/systemd/user/opencode-serve.service" "$HOME/.config/systemd/user/"
fi
systemctl --user daemon-reload
systemctl --user enable circadia.service taildrop.service themeswitch.service

if [[ "$HOST" == x1carbon ]]; then
    systemctl --user enable opencode-serve.service
    systemctl --user start opencode-serve.service
fi

if [[ "$HOST" == arch ]]; then
    systemctl --user enable obsbot-fix-whitebalance.service qbittorrent-nox.service talteen.timer \
        ufc-rss-fetch.timer steam-taskbar-icons.path upscayl-watch.service \
        github-mirror-backup.timer github-mirror-sync.timer github-mirror-verify.timer mediaforge.service game-yield.service
else
    for unit in obsbot-fix-whitebalance.service qbittorrent-nox.service talteen.timer \
        talteen.service ufc-rss-fetch.timer steam-taskbar-icons.path upscayl-watch.service \
        github-mirror-backup.timer github-mirror-sync.timer github-mirror-verify.timer github-mirror@.service \
        mediaforge.service game-yield.service; do
        systemctl --user disable --now "$unit" 2>/dev/null || true
        rm -f "$HOME/.config/systemd/user/$unit"
    done
    rm -f "$HOME/.local/bin/obsbot-fix-whitebalance" "$HOME/.local/bin/qbt-add" \
        "$HOME/.local/bin/ufc-rss-fetch" "$HOME/.local/bin/steam-taskbar-icons" \
        "$HOME/.local/bin/upscayl-watch" "$HOME/.local/bin/github-mirror" "$HOME/.local/bin/hdr-game" \
        "$HOME/.local/bin/game-cores" "$HOME/.local/bin/game-yield" "$HOME/.local/bin/swtor-autologin"
    rm -f "$HOME/.local/share/applications/qbittorrent-nox.desktop"
    rm -rf "$HOME/.config/upscayl-watch" "$HOME/.local/state/upscayl-watch" "$HOME/.config/talteen"
    systemctl --user daemon-reload
fi

echo "[14/14] Copying emulator configs (no symlinks - emulators overwrite them)..."
mkdir -p "$HOME/.config/rpcs3/custom_configs" "$HOME/.config/rpcs3/GuiConfigs"
cp "$DOTFILES/.config/rpcs3/config.yml" "$HOME/.config/rpcs3/"
cp "$DOTFILES/.config/rpcs3/evdev_positive_axis.yml" "$HOME/.config/rpcs3/"
cp "$DOTFILES/.config/rpcs3/custom_configs/"*.yml "$HOME/.config/rpcs3/custom_configs/"
cp "$DOTFILES/.config/rpcs3/GuiConfigs/CurrentSettings.ini" "$HOME/.config/rpcs3/GuiConfigs/"
cp "$DOTFILES/.config/rpcs3/GuiConfigs/persistent_settings.dat" "$HOME/.config/rpcs3/GuiConfigs/"
mkdir -p "$HOME/.config/PCSX2/inis"
cp "$DOTFILES/.config/PCSX2/inis/PCSX2.ini" "$HOME/.config/PCSX2/inis/"
mkdir -p "$HOME/.config/dolphin-emu"
cp "$DOTFILES/.config/dolphin-emu/"*.ini "$HOME/.config/dolphin-emu/"
mkdir -p "$HOME/.config/Cemu/controllerProfiles"
cp "$DOTFILES/.config/Cemu/settings.xml" "$HOME/.config/Cemu/"
cp "$DOTFILES/.config/Cemu/controllerProfiles/"*.xml "$HOME/.config/Cemu/controllerProfiles/"

echo ""
echo "=== Linking complete ==="
echo "Restart your shell or run: source ~/.bashrc"
