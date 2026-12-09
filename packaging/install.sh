#!/usr/bin/env sh
# Install Maprisma AI Monitor from an extracted release archive into ~/.local
# (app window, native stdio MCP server, COSMIC panel applet, KDE/Hyprland tray,
# desktop entries with absolute Exec=/TryExec= paths, and icons).
set -eu

HERE="$(cd "$(dirname "$0")" && pwd -P)"
if [ ! -f "$HERE/app/maprisma-ai-monitor" ]; then
  echo "Run install.sh from an extracted maprisma-ai-monitor release folder." >&2
  exit 1
fi

XDG_DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
OPT_DIR="$HOME/.local/opt/maprisma-ai-monitor"
BIN_DIR="$HOME/.local/bin"
APPS_DIR="$XDG_DATA_HOME/applications"
AUTOSTART_DIR="$XDG_CONFIG_HOME/autostart"
ICONS_SCALABLE="$XDG_DATA_HOME/icons/hicolor/scalable/apps"
ICONS_SYMBOLIC="$XDG_DATA_HOME/icons/hicolor/symbolic/apps"

mkdir -p "$HOME/.local/opt" "$BIN_DIR" "$APPS_DIR" "$AUTOSTART_DIR" "$ICONS_SCALABLE" "$ICONS_SYMBOLIC"

# Replace app bundle cleanly.
TMP_OPT="$OPT_DIR.new.$$"
rm -rf "$TMP_OPT"
cp -a "$HERE/app" "$TMP_OPT"
rm -rf "$OPT_DIR"
mv "$TMP_OPT" "$OPT_DIR"

# Symlink binaries into ~/.local/bin for CLI convenience.
ln -sf "$OPT_DIR/maprisma-ai-monitor" "$BIN_DIR/maprisma-ai-monitor"
ln -sf "$OPT_DIR/bin/maprisma-ai-monitor-mcp" "$BIN_DIR/maprisma-ai-monitor-mcp"
ln -sf "$OPT_DIR/bin/maprisma-ai-monitor-applet" "$BIN_DIR/maprisma-ai-monitor-applet"
ln -sf "$OPT_DIR/bin/maprisma-ai-monitor-tray" "$BIN_DIR/maprisma-ai-monitor-tray"

# $4 = keep: an existing $dst's Hidden=true stays (the Bar page in Maprisma Settings took the
# tray out); only for the autostart entry.
install_desktop() {
  src="$1"
  dst="$2"
  exec_path="$3"
  hidden=
  if [ "${4:-}" = keep ] && [ -f "$dst" ] && grep -qx 'Hidden=true' "$dst"; then hidden=1; fi
  awk -v p="$exec_path" '
    /^Exec=/ { print "Exec=\"" p "\""; print "TryExec=" p; next }
    /^TryExec=/ { next }
    { print }
  ' "$src" > "$dst.tmp.$$"
  if [ -n "$hidden" ]; then echo 'Hidden=true' >> "$dst.tmp.$$"; fi
  mv "$dst.tmp.$$" "$dst"
}

# Main app launcher entry + COSMIC panel applet entry (absolute Exec/TryExec).
install_desktop \
  "$HERE/share/applications/com.maprisma.AiMonitor.desktop" \
  "$APPS_DIR/com.maprisma.AiMonitor.desktop" \
  "$OPT_DIR/maprisma-ai-monitor"

install_desktop \
  "$HERE/share/applications/io.github.ubruckhaus.CosmicMaprismaAiMonitor.desktop" \
  "$APPS_DIR/io.github.ubruckhaus.CosmicMaprismaAiMonitor.desktop" \
  "$OPT_DIR/bin/maprisma-ai-monitor-applet"

# KDE Plasma / Hyprland system-tray autostart entry.
install_desktop \
  "$HERE/share/autostart/io.github.ubruckhaus.CosmicMaprismaAiMonitor.Tray.desktop" \
  "$AUTOSTART_DIR/io.github.ubruckhaus.CosmicMaprismaAiMonitor.Tray.desktop" \
  "$OPT_DIR/bin/maprisma-ai-monitor-tray" \
  keep

# Icons (app + symbolic + bar states).
for svg in "$HERE/share/icons/hicolor/scalable/apps/"*.svg; do
  [ -f "$svg" ] && cp -f "$svg" "$ICONS_SCALABLE/"
done
for svg in "$HERE/share/icons/hicolor/symbolic/apps/"*.svg; do
  [ -f "$svg" ] && cp -f "$svg" "$ICONS_SYMBOLIC/"
done

if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database "$APPS_DIR" >/dev/null 2>&1 || true
fi
if command -v gtk-update-icon-cache >/dev/null 2>&1; then
  gtk-update-icon-cache -f -t "$XDG_DATA_HOME/icons/hicolor" >/dev/null 2>&1 || true
fi

echo "Installed Maprisma AI Monitor into $OPT_DIR"
echo "  App launcher:  $APPS_DIR/com.maprisma.AiMonitor.desktop"
echo "  COSMIC applet: $APPS_DIR/io.github.ubruckhaus.CosmicMaprismaAiMonitor.desktop"
echo "  Tray autostart:$AUTOSTART_DIR/io.github.ubruckhaus.CosmicMaprismaAiMonitor.Tray.desktop"
echo "To remove later, run: $HERE/uninstall.sh"
