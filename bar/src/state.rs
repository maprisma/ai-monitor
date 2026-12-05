//! What the AI Monitor bar icon shows, from `maprisma-ai-monitor-mcp --bar-status`.
//! The core binary is queried only when the database, its WAL, or UI prefs changed
//! (checked via file metadata), or once a minute.
use crate::i18n::{tr, trf};
use crate::paths::Paths;
use std::path::PathBuf;
use std::time::{Duration, Instant, SystemTime};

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
    pub live: Vec<LiveTask>,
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
                    Some(LiveTask {
                        title: obj
                            .get("title")
                            .and_then(|s| s.as_str())
                            .unwrap_or("")
                            .to_string(),
                        agent: obj
                            .get("agent")
                            .and_then(|s| s.as_str())
                            .unwrap_or("")
                            .to_string(),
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

    Some(Status {
        known: true,
        active: count("active"),
        paused: count("paused"),
        done_today: count("done_today"),
        live,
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
    if s.active > 0 {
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

/// Tooltip lines describing live agents and today's completed count.
pub fn status_lines(s: &Status) -> Vec<String> {
    if !s.known {
        return vec![tr("AI Monitor is not available")];
    }
    let mut lines = vec![];
    match s.active {
        0 => {}
        1 => lines.push(tr("1 agent active")),
        n => lines.push(trf("{0} agents active", &[&n.to_string()])),
    }
    for task in s.live.iter().filter(|t| t.status != "paused").take(3) {
        if !task.title.is_empty() {
            let line = if task.agent.is_empty() {
                format!("• {}", task.title)
            } else {
                format!("• {} ({})", task.title, task.agent)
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
        lines.push(tr("No agent active right now"));
    }
    lines
}

/// Decides when to query `--bar-status` again: when a watched file changed, or every 60 s.
pub struct Poller {
    paths: Paths,
    seen: Vec<Option<(SystemTime, u64)>>,
    asked: Option<Instant>,
    pub every: Duration,
}

impl Poller {
    pub fn new(paths: Paths) -> Self {
        Poller {
            paths,
            seen: vec![],
            asked: None,
            every: Duration::from_secs(60),
        }
    }

    fn stamps(&self) -> Vec<Option<(SystemTime, u64)>> {
        self.paths
            .watched()
            .iter()
            .map(|p: &PathBuf| {
                std::fs::symlink_metadata(p)
                    .ok()
                    .and_then(|m| Some((m.modified().ok()?, m.len())))
            })
            .collect()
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

/// Runs `maprisma-ai-monitor-mcp --bar-status` (timeout 5 s) and parses its JSON line.
pub async fn read_status(programs: &crate::programs::Programs) -> Option<Status> {
    let c = programs.bar_status();
    let run = tokio::process::Command::new(&c.program)
        .args(&c.args)
        .stdin(std::process::Stdio::null())
        .kill_on_drop(true)
        .output();
    let out = tokio::time::timeout(Duration::from_secs(5), run)
        .await
        .ok()?
        .ok()?;
    parse_status(&String::from_utf8_lossy(&out.stdout))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parsing() {
        let s = parse_status(
            r#"{"ok":true,"active":2,"paused":1,"done_today":4,"live":[{"title":"Write brief","agent":"Claude Code","status":"active"}]}"#,
        )
        .unwrap();
        assert!(s.known);
        assert_eq!(s.active, 2);
        assert_eq!(s.paused, 1);
        assert_eq!(s.done_today, 4);
        assert_eq!(s.live.len(), 1);
        assert_eq!(s.live[0].title, "Write brief");
        assert!(parse_status(r#"{"ok":false}"#).is_none());
        assert!(parse_status("not json").is_none());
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
            ["No agent active right now"]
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
                "1 agent active",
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
