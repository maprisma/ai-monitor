//! maprisma-ai-monitor-applet: Maprisma AI Monitor's icon in the COSMIC panel
//! (KDE Plasma and Hyprland use `maprisma-ai-monitor-tray`).
//!
//! Shows live agent state (accent icon + active count when agents are working,
//! symbolic icon when paused or idle) and toggles `maprisma-ai-monitor --toggle` on click.
//! The applet itself (panel size, click on press, accent, badge, the tooltip below the icon, the
//! watch loop) is maprisma-kit-applet's; here is what AI Monitor shows.
use ai_monitor_bar::paths::Paths;
use ai_monitor_bar::programs::{self, Programs};
use ai_monitor_bar::state::{self, Look, Poller, Status};
use maprisma_kit_applet::bar::{self, Bar, Face, TooltipAt, Watch};
use std::time::{Duration, Instant};

fn main() -> maprisma_kit_applet::cosmic::iced::Result {
    bar::run::<AiMonitor>()
}

struct AiMonitor;

impl Bar for AiMonitor {
    const APP_ID: &'static str = ai_monitor_bar::APP_ID;
    const AUTOSIZE_ID: &'static str = "ai-monitor-autosize";
    const TOOLTIP_AT: TooltipAt = TooltipAt::Bottom;
    type State = Status;
    type Watch = AimWatch;

    fn face(status: &Status) -> Face {
        let look = state::look(status);
        let running = look == Look::Running;
        Face::symbolic(state::icon(look)).accent(running).badge(running.then(|| status.active.to_string()))
    }

    fn tooltip(status: &Status) -> Option<String> {
        Some(state::status_lines(status).join("\n"))
    }

    fn click(_: &Status) {
        if let Some(cmd) = Programs::session().toggle() {
            programs::spawn_logged(cmd);
        }
    }
}

/// The state every 2 s: `--bar-status` asked only when the database or the prefs changed (or
/// once a minute); the language when the prefs file changed.
struct AimWatch {
    paths: Paths,
    programs: Programs,
    poller: Poller,
    known: Status,
}

impl AimWatch {
    fn new(paths: Paths, programs: Programs) -> Self {
        AimWatch { poller: Poller::new(paths.clone()), paths, programs, known: Status::default() }
    }
}

impl Watch for AimWatch {
    type State = Status;
    const PERIOD: Duration = Duration::from_secs(2);

    fn start() -> Option<Self> {
        Some(AimWatch::new(Paths::session(), Programs::session()))
    }

    fn language_changed(&mut self) -> bool {
        let changed = self.poller.prefs_changed();
        if changed {
            ai_monitor_bar::i18n::set_language(&self.paths.language());
        }
        changed
    }

    async fn read(&mut self) -> Status {
        if self.poller.due(Instant::now()) {
            self.known = state::read_status(&self.programs).await.unwrap_or_default();
        }
        self.known.clone()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ai_monitor_bar::state::LiveTask;
    use std::path::{Path, PathBuf};
    use std::sync::Mutex;

    /// The bar's language is one per process: tests that set it take turns.
    static LANGUAGE: Mutex<()> = Mutex::new(());

    #[test]
    fn ids_and_loop_as_before() {
        assert_eq!(<AiMonitor as Bar>::APP_ID, "io.github.ubruckhaus.CosmicMaprismaAiMonitor");
        assert_eq!(AiMonitor::AUTOSIZE_ID, "ai-monitor-autosize");
        assert_eq!(AiMonitor::TOOLTIP_AT, TooltipAt::Bottom, "below the icon, as before");
        const { assert!(!AiMonitor::KEEP_FONTS) };
        assert_eq!(AimWatch::PERIOD, Duration::from_secs(2));
        assert_eq!(AiMonitor::init(), Status::default());
    }

    #[test]
    fn faces() {
        let idle = Status { known: true, ..Status::default() };
        assert_eq!(AiMonitor::face(&idle), Face::symbolic("io.github.ubruckhaus.CosmicMaprismaAiMonitor-symbolic"));
        let running = AiMonitor::face(&Status { known: true, active: 3, paused: 1, ..Status::default() });
        assert_eq!(running.icon, "io.github.ubruckhaus.CosmicMaprismaAiMonitor-active-symbolic");
        assert!(running.accent && running.symbolic);
        assert_eq!(running.badge.as_deref(), Some("3"), "the active count after the icon");
        let paused = AiMonitor::face(&Status { known: true, paused: 2, ..Status::default() });
        assert_eq!(paused, Face::symbolic("io.github.ubruckhaus.CosmicMaprismaAiMonitor-paused-symbolic"));
    }

    #[test]
    fn tooltips() {
        let _turn = LANGUAGE.lock().unwrap_or_else(|e| e.into_inner());
        ai_monitor_bar::i18n::set_language("en");
        assert_eq!(AiMonitor::tooltip(&Status::default()).as_deref(), Some("AI Monitor is not available"));
        let s = Status {
            known: true,
            active: 2,
            done_today: 1,
            live: vec![LiveTask { title: "Fix tests".into(), agent: "Claude".into(), status: "active".into() }],
            ..Status::default()
        };
        assert_eq!(AiMonitor::tooltip(&s).as_deref(), Some("2 agents active\n• Fix tests (Claude)\n1 finished today"));
    }

    fn temp(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("aim-applet-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn paths_in(root: &Path) -> Paths {
        Paths { home: root.to_path_buf(), data: root.join("data"), ui_prefs: root.join("ai-monitor.json") }
    }

    #[test]
    fn the_watch_follows_the_language() {
        let _turn = LANGUAGE.lock().unwrap_or_else(|e| e.into_inner());
        let root = temp("lang");
        let paths = paths_in(&root);
        let mut watch = AimWatch::new(paths.clone(), Programs { window: None, core: None });
        std::fs::write(&paths.ui_prefs, r#"{"language": "fr"}"#).unwrap();
        assert!(watch.language_changed(), "the first look");
        assert_eq!(ai_monitor_bar::i18n::current(), "fr");
        assert!(!watch.language_changed(), "unchanged");
        std::fs::write(&paths.ui_prefs, r#"{"language": "pl", "other": true}"#).unwrap();
        assert!(watch.language_changed());
        assert_eq!(ai_monitor_bar::i18n::current(), "pl");
        ai_monitor_bar::i18n::set_language("en");
        std::fs::remove_dir_all(&root).unwrap();
    }

    /// A stand-in `maprisma-ai-monitor-mcp` that answers `--bar-status` with `answer`.
    fn fake_core(root: &Path, answer: &str) -> PathBuf {
        use std::os::unix::fs::PermissionsExt;
        let core = root.join("core");
        std::fs::write(&core, format!("#!/bin/sh\n[ \"$1\" = --bar-status ] && printf '%s\\n' '{answer}'\n")).unwrap();
        std::fs::set_permissions(&core, std::fs::Permissions::from_mode(0o755)).unwrap();
        core
    }

    #[test]
    fn the_watch_reads_the_core_when_due() {
        let root = temp("read");
        let core = fake_core(&root, r#"{"ok": true, "active": 2, "paused": 1}"#);
        let mut watch = AimWatch::new(paths_in(&root), Programs { window: None, core: Some(core) });
        let rt = tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
        let s = rt.block_on(watch.read());
        assert_eq!((s.known, s.active, s.paused), (true, 2, 1));
        // not asked again before a watched file changed or a minute went by
        fake_core(&root, r#"{"ok": true, "active": 0}"#);
        assert_eq!(rt.block_on(watch.read()), s);
        // the database changed: asked again
        std::fs::create_dir_all(root.join("data")).unwrap();
        std::fs::write(paths_in(&root).database(), "db").unwrap();
        assert_eq!(rt.block_on(watch.read()).active, 0);
        // no core at all: not available
        let mut none = AimWatch::new(paths_in(&root), Programs { window: None, core: None });
        assert_eq!(rt.block_on(none.read()), Status::default());
        std::fs::remove_dir_all(&root).unwrap();
    }
}
