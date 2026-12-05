//! Commands started by the bar icon:
//! - `maprisma-ai-monitor` (single-instance Flutter window, supports `--toggle`);
//! - `maprisma-ai-monitor-mcp --bar-status` (read-only status snapshot).
//!
//! Looked up next to the bar executable, in its parent directory (for `app/bin/`
//! bundles), in `~/.local/bin`, `~/.local/opt/maprisma-ai-monitor`, or absolute
//! `PATH` entries only (never relative `PATH` entries and never a shell).
use std::path::{Path, PathBuf};

pub const WINDOW: &str = "maprisma-ai-monitor";
pub const CORE: &str = "maprisma-ai-monitor-mcp";

/// Resolve an absolute path to [name] without consulting relative `PATH` entries.
pub fn find_program(
    name: &str,
    exe: Option<&Path>,
    home: &Path,
    path_env: Option<&str>,
) -> Option<PathBuf> {
    if let Some(dir) = exe.and_then(Path::parent) {
        let sibling = dir.join(name);
        if sibling.is_file() {
            return Some(sibling);
        }
        if let Some(parent) = dir.parent() {
            let up = parent.join(name);
            if up.is_file() {
                return Some(up);
            }
        }
    }
    let local_bin = home.join(".local/bin").join(name);
    if local_bin.is_file() {
        return Some(local_bin);
    }
    for rel in [
        ".local/opt/maprisma-ai-monitor",
        ".local/opt/maprisma-ai-monitor/bin",
    ] {
        let candidate = home.join(rel).join(name);
        if candidate.is_file() {
            return Some(candidate);
        }
    }
    if let Some(raw_path) = path_env {
        for entry in std::env::split_paths(raw_path) {
            if !entry.is_absolute() {
                continue;
            }
            let candidate = entry.join(name);
            if candidate.is_file() {
                return Some(candidate);
            }
        }
    }
    None
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Command {
    pub program: PathBuf,
    pub args: Vec<String>,
}

impl Command {
    /// Starts the command in the background (stdin closed) and reaps it on a thread.
    pub fn spawn(&self) -> std::io::Result<()> {
        let mut child = std::process::Command::new(&self.program)
            .args(&self.args)
            .stdin(std::process::Stdio::null())
            .spawn()?;
        std::thread::spawn(move || {
            let _ = child.wait();
        });
        Ok(())
    }
}

/// Spawns [command] and writes any spawn error to stderr.
pub fn spawn_logged(command: Command) {
    if let Err(err) = command.spawn() {
        eprintln!(
            "maprisma-ai-monitor bar: could not run {}: {err}",
            command.program.display()
        );
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Programs {
    pub window: Option<PathBuf>,
    pub core: Option<PathBuf>,
}

impl Programs {
    pub fn find(exe: Option<&Path>, home: &Path, path_env: Option<&str>) -> Self {
        Programs {
            window: find_program(WINDOW, exe, home, path_env),
            core: find_program(CORE, exe, home, path_env),
        }
    }

    pub fn session() -> Self {
        let path_env = std::env::var("PATH").ok();
        Self::find(
            std::env::current_exe().ok().as_deref(),
            &crate::paths::Paths::session().home,
            path_env.as_deref(),
        )
    }

    /// Left click: toggle the main window (shown -> hidden, else shown and raised).
    pub fn toggle(&self) -> Option<Command> {
        Some(Command {
            program: self.window.clone()?,
            args: vec!["--toggle".into()],
        })
    }

    /// Context menu "Open AI Monitor": show and raise the main window.
    pub fn open(&self) -> Option<Command> {
        Some(Command {
            program: self.window.clone()?,
            args: vec![],
        })
    }

    /// Read-only bar status JSON snapshot from the bundled core binary.
    pub fn bar_status(&self) -> Option<Command> {
        Some(Command {
            program: self.core.clone()?,
            args: vec!["--bar-status".into()],
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finding_the_programs_skips_relative_path() {
        let root = std::env::temp_dir().join(format!("aim-programs-{}", std::process::id()));
        let app_dir = root.join("app");
        let bin_dir = app_dir.join("bin");
        let home = root.join("home");
        std::fs::create_dir_all(&bin_dir).unwrap();
        std::fs::create_dir_all(home.join(".local/bin")).unwrap();
        let tray = bin_dir.join("maprisma-ai-monitor-tray");

        // Relative PATH entries must never be trusted.
        assert_eq!(find_program(WINDOW, Some(&tray), &home, Some(".:relative")), None);
        std::fs::write(home.join(".local/bin").join(WINDOW), "").unwrap();
        assert_eq!(
            find_program(WINDOW, Some(&tray), &home, None),
            Some(home.join(".local/bin").join(WINDOW))
        );
        // Bundle layout: app/maprisma-ai-monitor + app/bin/maprisma-ai-monitor-tray
        std::fs::write(app_dir.join(WINDOW), "").unwrap();
        assert_eq!(
            find_program(WINDOW, Some(&tray), &home, None),
            Some(app_dir.join(WINDOW))
        );
        std::fs::write(bin_dir.join(CORE), "").unwrap();
        assert_eq!(
            find_program(CORE, Some(&tray), &home, None),
            Some(bin_dir.join(CORE))
        );

        std::fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn commands() {
        let p = Programs {
            window: Some("/opt/w".into()),
            core: Some("/opt/c".into()),
        };
        let args = |c: Command| (c.program.to_string_lossy().into_owned(), c.args.join(" "));
        assert_eq!(args(p.toggle().unwrap()), ("/opt/w".into(), "--toggle".into()));
        assert_eq!(args(p.open().unwrap()), ("/opt/w".into(), String::new()));
        assert_eq!(
            args(p.bar_status().unwrap()),
            ("/opt/c".into(), "--bar-status".into())
        );
        let empty = Programs {
            window: None,
            core: None,
        };
        assert!(empty.toggle().is_none());
        assert!(empty.bar_status().is_none());
    }
}
