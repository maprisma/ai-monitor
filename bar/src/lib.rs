//! Maprisma AI Monitor's bar icon, shared by the COSMIC panel applet
//! (`maprisma-ai-monitor-applet`) and the SNI tray for KDE Plasma and Hyprland
//! (`maprisma-ai-monitor-tray`).
//!
//! Privacy invariant: the bar icon only polls the AI Monitor SQLite database
//! timestamps and runs `maprisma-ai-monitor-mcp --bar-status` (read-only).
//! It never reads agent config files and never makes network requests.
pub mod i18n;
pub mod paths;
pub mod programs;
pub mod state;

/// The applet's desktop/icon ID, matching Maprisma's other panel applets.
pub const APP_ID: &str = "io.github.ubruckhaus.CosmicMaprismaAiMonitor";
/// The tray's session bus name (one tray per session).
pub const TRAY_NAME: &str = "io.github.ubruckhaus.CosmicMaprismaAiMonitor.Tray";
/// The StatusNotifierItem `Id`.
pub const SNI_ID: &str = "maprisma-ai-monitor";
