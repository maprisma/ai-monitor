#!/usr/bin/env sh
# Remove Maprisma AI Monitor binaries, desktop entries, autostart entry, and icons
# installed by install.sh. Leaves your work log and settings untouched.
set -eu

XDG_DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"

rm -rf "$HOME/.local/opt/maprisma-ai-monitor"
rm -f \
  "$HOME/.local/bin/maprisma-ai-monitor" \
  "$HOME/.local/bin/maprisma-ai-monitor-mcp" \
  "$HOME/.local/bin/maprisma-ai-monitor-applet" \
  "$HOME/.local/bin/maprisma-ai-monitor-tray" \
  "$XDG_DATA_HOME/applications/com.maprisma.AiMonitor.desktop" \
  "$XDG_DATA_HOME/applications/io.github.ubruckhaus.CosmicMaprismaAiMonitor.desktop" \
  "$XDG_CONFIG_HOME/autostart/io.github.ubruckhaus.CosmicMaprismaAiMonitor.Tray.desktop" \
  "$XDG_DATA_HOME/icons/hicolor/scalable/apps/com.maprisma.AiMonitor.svg" \
  "$XDG_DATA_HOME/icons/hicolor/symbolic/apps/com.maprisma.AiMonitor-symbolic.svg" \
  "$XDG_DATA_HOME/icons/hicolor/scalable/apps/io.github.ubruckhaus.CosmicMaprismaAiMonitor-symbolic.svg" \
  "$XDG_DATA_HOME/icons/hicolor/scalable/apps/io.github.ubruckhaus.CosmicMaprismaAiMonitor-active-symbolic.svg" \
  "$XDG_DATA_HOME/icons/hicolor/scalable/apps/io.github.ubruckhaus.CosmicMaprismaAiMonitor-paused-symbolic.svg"

if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database "$XDG_DATA_HOME/applications" >/dev/null 2>&1 || true
fi

echo "Removed Maprisma AI Monitor. Your work log (~/.local/share/ai-monitor) and settings (~/.config/ai-monitor) were kept."
echo "Note: if any AI assistants are still configured for ai-monitor, disconnect them before uninstalling (or remove the ai-monitor MCP entry from their settings)."
