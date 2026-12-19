//! What the AI Monitor bar icon shows, from `maprisma-ai-monitor-mcp --bar-status`.
//! The core binary is queried only when the database, its WAL, or UI prefs changed
//! (checked via file metadata), or once a minute.
use crate::i18n::{tr, trf};
use crate::paths::Paths;
use std::path::PathBuf;
use std::time::{Duration, Instant, SystemTime};
use tokio::io::AsyncReadExt;

const MAX_STATUS_STDOUT: u64 = 256 * 1024;
const MAX_TITLE_CHARS: usize = 80;
const MAX_AGENT_CHARS: usize = 40;

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct LiveTask {
    pub title: String,
    pub agent: String,
    pub status: String,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Status {
    pub known: bool,
    pub active: u64,
    pub paused: u64,
    pub done_today: u64,
    pub receiving: u64,
    pub live: Vec<LiveTask>,
    pub recent: Vec<LiveTask>,
}

/// Remove control characters and cap display length to [max_chars] characters.
pub fn clean_snippet(raw: &str, max_chars: usize) -> String {
    let cleaned: String = raw
        .chars()
        .filter(|c| !c.is_control())
        .collect();
    let trimmed = cleaned.trim();
    let count = trimmed.chars().count();
    if count <= max_chars {
        trimmed.to_string()
    } else {
        let mut out: String = trimmed.chars().take(max_chars.saturating_sub(1)).collect();
        out.push('…');
        out
    }
}

/// Escape `&`, `<`, `>` for StatusNotifierItem rich-text / Pango tooltips (KDE Plasma & Waybar).
pub fn escape_markup(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for ch in text.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            _ => out.push(ch),
        }
    }
    out
}

/// Parses one JSON line from `maprisma-ai-monitor-mcp --bar-status`.
pub fn parse_status(text: &str) -> Option<Status> {
    let v: serde_json::Value = serde_json::from_str(text).ok()?;
    if v.get("ok")?.as_bool() != Some(true) {
        return None;
    }
    let count = |k: &str| v.get(k).and_then(|x| x.as_u64()).unwrap_or(0);
    let live = v
        .get("live")
        .and_then(|x| x.as_array())
        .map(|arr| {
            arr.iter()
                .take(5)
                .filter_map(|item| {
                    let obj = item.as_object()?;
                    let title = obj
                        .get("title")
                        .and_then(|s| s.as_str())
                        .map(|s| clean_snippet(s, MAX_TITLE_CHARS))
                        .unwrap_or_default();
                    let agent = obj
                        .get("agent")
                        .and_then(|s| s.as_str())
                        .map(|s| clean_snippet(s, MAX_AGENT_CHARS))
                        .unwrap_or_default();
                    Some(LiveTask {
                        title,
                        agent,
                        status: obj
                            .get("status")
                            .and_then(|s| s.as_str())
                            .unwrap_or("active")
                            .to_string(),
                    })
                })
                .collect()
        })
        .unwrap_or_default();

    let recent = v
        .get("recent")
        .and_then(|x| x.as_array())
        .map(|arr| {
            arr.iter()
                .take(3)
                .filter_map(|item| {
                    let obj = item.as_object()?;
                    let title = obj
                        .get("title")
                        .and_then(|s| s.as_str())
                        .map(|s| clean_snippet(s, MAX_TITLE_CHARS))
                        .unwrap_or_default();
                    let agent = obj
                        .get("agent")
                        .and_then(|s| s.as_str())
                        .map(|s| clean_snippet(s, MAX_AGENT_CHARS))
                        .unwrap_or_default();
                    Some(LiveTask {
                        title,
                        agent,
                        status: "done".to_string(),
                    })
                })
                .collect()
        })
        .unwrap_or_default();

    Some(Status {
        known: true,
        active: count("active"),
        paused: count("paused"),
        done_today: count("done_today"),
        receiving: count("receiving"),
        live,
        recent,
    })
}

/// Visual state of the bar icon, most urgent first.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Look {
    /// At least one AI agent has an active task right now.
    Running,
    /// No active tasks, at least one paused task.
    Paused,
    /// Idle (nothing running or paused).
    Idle,
}

pub fn look(s: &Status) -> Look {
    if s.active > 0 || s.receiving > 0 {
        Look::Running
    } else if s.paused > 0 {
        Look::Paused
    } else {
        Look::Idle
    }
}

/// Symbolic icon names (`currentColor` + KDE `ColorScheme-Text` / `ColorScheme-Highlight`).
/// The running icon ends in `-active-symbolic` so Maprisma Shell tints it automatically.
pub fn icon(look: Look) -> &'static str {
    match look {
        Look::Running => "io.github.ubruckhaus.CosmicMaprismaAiMonitor-active-symbolic",
        Look::Paused => "io.github.ubruckhaus.CosmicMaprismaAiMonitor-paused-symbolic",
        Look::Idle => "io.github.ubruckhaus.CosmicMaprismaAiMonitor-symbolic",
    }
}

pub const ALL_ICONS: [Look; 3] = [Look::Idle, Look::Running, Look::Paused];

/// Plain-text tooltip lines (used directly by COSMIC `text::body`).
pub fn status_lines(s: &Status) -> Vec<String> {
    if !s.known {
        return vec![tr("AI Monitor is not available")];
    }
    let mut lines = vec![];
    match s.active {
        0 => {
            if s.receiving > 0 {
                lines.push(tr("Receiving data"));
                for item in s.recent.iter().take(3) {
                    let title = clean_snippet(&item.title, MAX_TITLE_CHARS);
                    let agent = clean_snippet(&item.agent, MAX_AGENT_CHARS);
                    if !title.is_empty() {
                        let line = if agent.is_empty() {
                            format!("• {title}")
                        } else {
                            format!("• {title} ({agent})")
                        };
                        lines.push(line);
                    }
                }
            }
        }
        1 => lines.push(tr("1 task active")),
        n => lines.push(trf("{0} tasks active", &[&n.to_string()])),
    }
    for task in s.live.iter().filter(|t| t.status != "paused").take(3) {
        let title = clean_snippet(&task.title, MAX_TITLE_CHARS);
        let agent = clean_snippet(&task.agent, MAX_AGENT_CHARS);
        if !title.is_empty() {
            let line = if agent.is_empty() {
                format!("• {title}")
            } else {
                format!("• {title} ({agent})")
            };
            lines.push(line);
        }
    }
    match s.paused {
        0 => {}
        1 => lines.push(tr("1 paused")),
        n => lines.push(trf("{0} paused", &[&n.to_string()])),
    }
    match s.done_today {
        0 => {}
        1 => lines.push(tr("1 finished today")),
        n => lines.push(trf("{0} finished today", &[&n.to_string()])),
    }
    if lines.is_empty() {
        lines.push(tr("No active tasks right now"));
    }
    lines
}

/// Markup-safe tooltip lines for StatusNotifierItem hosts (KDE Plasma & Waybar).
pub fn status_lines_escaped(s: &Status) -> Vec<String> {
    status_lines(s)
        .into_iter()
        .map(|line| escape_markup(&line))
        .collect()
}

/// Decides when to query `--bar-status` again: when a watched file changed, or every 60 s.
/// Also tracks the `ui_prefs` stamp so the language file is only re-read when it changed.
pub struct Poller {
    paths: Paths,
    seen: Vec<Option<(SystemTime, u64)>>,
    prefs_seen: Option<Option<(SystemTime, u64)>>,
    asked: Option<Instant>,
    pub every: Duration,
}

impl Poller {
    pub fn new(paths: Paths) -> Self {
        Poller {
            paths,
            seen: vec![],
            prefs_seen: None,
            asked: None,
            every: Duration::from_secs(60),
        }
    }

    fn stamp(path: &PathBuf) -> Option<(SystemTime, u64)> {
        std::fs::symlink_metadata(path)
            .ok()
            .and_then(|m| Some((m.modified().ok()?, m.len())))
    }

    fn stamps(&self) -> Vec<Option<(SystemTime, u64)>> {
        self.paths.watched().iter().map(Self::stamp).collect()
    }

    /// Returns true when `ui_prefs` changed (or on the very first call).
    pub fn prefs_changed(&mut self) -> bool {
        let cur = Self::stamp(&self.paths.ui_prefs);
        if self.prefs_seen.as_ref() != Some(&cur) {
            self.prefs_seen = Some(cur);
            return true;
        }
        false
    }

    pub fn due(&mut self, now: Instant) -> bool {
        let stamps = self.stamps();
        let changed = stamps != self.seen;
        let stale = self
            .asked
            .is_none_or(|t| now.duration_since(t) >= self.every);
        if changed || stale {
            self.seen = stamps;
            self.asked = Some(now);
            return true;
        }
        false
    }
}

/// Runs `maprisma-ai-monitor-mcp --bar-status` (timeout 5 s, stdout capped at 256 KiB,
/// stderr silenced) and parses its JSON line.
pub async fn read_status(programs: &crate::programs::Programs) -> Option<Status> {
    let c = programs.bar_status()?;
    let mut child = tokio::process::Command::new(&c.program)
        .args(&c.args)
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::null())
        .kill_on_drop(true)
        .spawn()
        .ok()?;
    let stdout = child.stdout.take()?;
    let read_future = async move {
        let mut limited = stdout.take(MAX_STATUS_STDOUT);
        let mut buf = Vec::new();
        let _ = limited.read_to_end(&mut buf).await;
        let _ = child.wait().await;
        buf
    };
    let bytes = tokio::time::timeout(Duration::from_secs(5), read_future)
        .await
        .ok()?;
    parse_status(&String::from_utf8_lossy(&bytes))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parsing_sanitizes_control_chars_and_caps_length() {
        let long_title = format!("<b>{}&</b>\x07\n", "a".repeat(120));
        let json = serde_json::json!({
            "ok": true,
            "active": 1,
            "paused": 0,
            "done_today": 2,
            "live": [{"title": long_title, "agent": "Claude\nCode", "status": "active"}]
        })
        .to_string();
        let s = parse_status(&json).unwrap();
        assert!(s.known);
        assert_eq!(s.active, 1);
        assert_eq!(s.live.len(), 1);
        assert!(s.live[0].title.chars().count() <= MAX_TITLE_CHARS);
        assert!(!s.live[0].title.chars().any(|c| c.is_control()));
        assert_eq!(s.live[0].agent, "ClaudeCode");
        assert!(parse_status(r#"{"ok":false}"#).is_none());
        assert!(parse_status("not json").is_none());
    }

    #[test]
    fn tooltip_markup_escaping() {
        crate::i18n::set_language("en");
        let s = Status {
            known: true,
            active: 1,
            live: vec![LiveTask {
                title: "<b>Fake & <img src=x></b>".into(),
                agent: "Agent<1>".into(),
                status: "active".into(),
            }],
            ..Default::default()
        };
        let escaped = status_lines_escaped(&s);
        assert_eq!(
            escaped,
            [
                "1 task active",
                "• &lt;b&gt;Fake &amp; &lt;img src=x&gt;&lt;/b&gt; (Agent&lt;1&gt;)",
            ]
        );
    }

    #[test]
    fn looks_and_icon_names() {
        assert_eq!(look(&Status::default()), Look::Idle);
        assert_eq!(
            look(&Status {
                known: true,
                paused: 1,
                ..Default::default()
            }),
            Look::Paused
        );
        assert_eq!(
            look(&Status {
                known: true,
                active: 1,
                paused: 2,
                ..Default::default()
            }),
            Look::Running
        );
        assert!(icon(Look::Running).ends_with("-active-symbolic"));
        assert!(ALL_ICONS.iter().all(|l| {
            let name = icon(*l);
            name.starts_with(crate::APP_ID) && name.ends_with("-symbolic")
        }));
    }

    #[test]
    fn tooltips() {
        crate::i18n::set_language("en");
        assert_eq!(
            status_lines(&Status::default()),
            ["AI Monitor is not available"]
        );
        assert_eq!(
            status_lines(&Status {
                known: true,
                ..Default::default()
            }),
            ["No active tasks right now"]
        );
        assert_eq!(
            status_lines(&Status {
                known: true,
                active: 1,
                done_today: 2,
                live: vec![LiveTask {
                    title: "Draft newsletter".into(),
                    agent: "Claude Code".into(),
                    status: "active".into(),
                }],
                ..Default::default()
            }),
            [
                "1 task active",
                "• Draft newsletter (Claude Code)",
                "2 finished today",
            ]
        );
        crate::i18n::set_language("de");
        assert_eq!(
            status_lines(&Status {
                known: true,
                done_today: 3,
                ..Default::default()
            }),
            ["3 heute erledigt"]
        );
        crate::i18n::set_language("en");
    }

    #[test]
    fn receiving_data_shows_active_icon_and_recent_tooltip() {
        crate::i18n::set_language("en");
        let parsed = parse_status(
            r#"{"ok":true,"active":0,"paused":0,"done_today":1,"receiving":1,"live":[],"recent":[{"title":"Sync notes","agent":"Pi"}]}"#,
        )
        .unwrap();
        assert_eq!(look(&parsed), Look::Running);
        assert_eq!(
            status_lines(&parsed),
            ["Receiving data", "• Sync notes (Pi)", "1 finished today"]
        );
    }

    #[test]
    fn poller_waits_for_change_or_interval() {
        let dir = std::env::temp_dir().join(format!("aim-poll-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let paths = Paths {
            home: dir.clone(),
            data: dir.clone(),
            ui_prefs: dir.join("ai-monitor.json"),
        };
        let mut p = Poller::new(paths.clone());
        let t = Instant::now();
        assert!(p.prefs_changed());
        assert!(!p.prefs_changed());
        assert!(p.due(t));
        assert!(!p.due(t + Duration::from_secs(2)));
        std::fs::write(paths.database(), "db").unwrap();
        assert!(p.due(t + Duration::from_secs(4)));
        assert!(!p.due(t + Duration::from_secs(6)));
        std::fs::write(paths.database_wal(), "wal").unwrap();
        assert!(p.due(t + Duration::from_secs(8)));
        assert!(p.due(t + Duration::from_secs(70)));
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
