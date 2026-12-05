//! Commands started by the bar icon:
//! - `maprisma-ai-monitor` (single-instance Flutter window, supports `--toggle`);
//! - `maprisma-ai-monitor-mcp --bar-status` (read-only status snapshot).
//!
//! Looked up next to the bar executable, then `..` (when the bar binary sits inside `app/bin/`
//! next to `app/maprisma-ai-monitor`), then `~/.local/bin`, then `PATH`.
//! Argv only, never a shell.
use std::path::{Path, PathBuf};

pub const WINDOW: &str = "maprisma-ai-monitor";
pub const CORE: &str = "maprisma-ai-monitor-mcp";

/// Find [name] next to [exe], in its parent directory (for `app/bin/` bundles),
/// in `~/.local/bin`, or else return the bare name for `PATH` lookup.
pub fn program(name: &str, exe: Option<&Path>, home: &Path) -> PathBuf {
    if let Some(dir) = exe.and_then(Path::parent) {
        let sibling = dir.join(name);
        if sibling.is_file() {
            return sibling;
        }
        if let Some(parent) = dir.parent() {
            let up = parent.join(name);
            if up.is_file() {
                return up;
            }
        }
    }
    let local = home.join(".local/bin").join(name);
    if local.is_file() {
        local
    } else {
        PathBuf::from(name)
    }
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
    pub window: PathBuf,
    pub core: PathBuf,
}

impl Programs {
    pub fn find(exe: Option<&Path>, home: &Path) -> Self {
        Programs {
            window: program(WINDOW, exe, home),
            core: program(CORE, exe, home),
        }
    }

    pub fn session() -> Self {
        Self::find(
            std::env::current_exe().ok().as_deref(),
            &crate::paths::Paths::session().home,
        )
    }

    /// Left click: toggle the main window (shown -> hidden, else shown and raised).
    pub fn toggle(&self) -> Command {
        Command {
            program: self.window.clone(),
            args: vec!["--toggle".into()],
        }
    }

    /// Context menu "Open AI Monitor": show and raise the main window.
    pub fn open(&self) -> Command {
        Command {
            program: self.window.clone(),
            args: vec![],
        }
    }

    /// Read-only bar status JSON snapshot from the bundled core binary.
    pub fn bar_status(&self) -> Command {
        Command {
            program: self.core.clone(),
            args: vec!["--bar-status".into()],
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finding_the_programs() {
        let root = std::env::temp_dir().join(format!("aim-programs-{}", std::process::id()));
        let app_dir = root.join("app");
        let bin_dir = app_dir.join("bin");
        let home = root.join("home");
        std::fs::create_dir_all(&bin_dir).unwrap();
        std::fs::create_dir_all(home.join(".local/bin")).unwrap();
        let tray = bin_dir.join("maprisma-ai-monitor-tray");

        assert_eq!(program(WINDOW, Some(&tray), &home), PathBuf::from(WINDOW));
        std::fs::write(home.join(".local/bin").join(WINDOW), "").unwrap();
        assert_eq!(
            program(WINDOW, Some(&tray), &home),
            home.join(".local/bin").join(WINDOW)
        );
        // Bundle layout: app/maprisma-ai-monitor + app/bin/maprisma-ai-monitor-tray
        std::fs::write(app_dir.join(WINDOW), "").unwrap();
        assert_eq!(program(WINDOW, Some(&tray), &home), app_dir.join(WINDOW));
        std::fs::write(bin_dir.join(CORE), "").unwrap();
        assert_eq!(program(CORE, Some(&tray), &home), bin_dir.join(CORE));

        std::fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn commands() {
        let p = Programs {
            window: "w".into(),
            core: "c".into(),
        };
        let args = |c: Command| (c.program.to_string_lossy().into_owned(), c.args.join(" "));
        assert_eq!(args(p.toggle()), ("w".into(), "--toggle".into()));
        assert_eq!(args(p.open()), ("w".into(), String::new()));
        assert_eq!(args(p.bar_status()), ("c".into(), "--bar-status".into()));
    }
}
