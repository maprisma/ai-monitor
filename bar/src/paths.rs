//! XDG paths watched by the AI Monitor bar icon:
//! - `$XDG_DATA_HOME/ai-monitor/ai-monitor.sqlite3` (+ `-wal`) for mtime-gated polling;
//! - `$XDG_CONFIG_HOME/maprisma/ai-monitor.json` for the chosen UI language.
//!
//! Never reads any agent configuration files (`~/.claude.json`, etc.).
use maprisma_kit_applet::files::{Xdg, language_in};
use std::path::PathBuf;

const MAX_PREFS_BYTES: u64 = 64 * 1024;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Paths {
    pub home: PathBuf,
    pub data: PathBuf,
    pub ui_prefs: PathBuf,
}

impl Paths {
    /// From an environment lookup (`XDG_*_HOME` when absolute, else defaults under `HOME`).
    pub fn from(env: impl Fn(&str) -> Option<String>) -> Self {
        let xdg = Xdg::from(env);
        Paths {
            data: xdg.data.join("ai-monitor"),
            ui_prefs: xdg.config.join("maprisma").join("ai-monitor.json"),
            home: xdg.home,
        }
    }

    pub fn session() -> Self {
        Self::from(|k| std::env::var(k).ok())
    }

    pub fn database(&self) -> PathBuf {
        self.data.join("ai-monitor.sqlite3")
    }

    pub fn database_wal(&self) -> PathBuf {
        self.data.join("ai-monitor.sqlite3-wal")
    }

    /// Files whose metadata change triggers a fresh `--bar-status` read.
    pub fn watched(&self) -> [PathBuf; 3] {
        [self.database(), self.database_wal(), self.ui_prefs.clone()]
    }

    /// Read the language setting from `ai-monitor.json` safely (`O_NOFOLLOW | O_NONBLOCK`,
    /// regular file check on the opened descriptor, bounded to 64 KiB).
    /// Returns `"auto"` when missing, unsafe, oversized, or damaged.
    pub fn language(&self) -> String {
        language_in(&self.ui_prefs, MAX_PREFS_BYTES)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn xdg_and_defaults() {
        let p = Paths::from(|k| match k {
            "HOME" => Some("/home/u".into()),
            "XDG_DATA_HOME" => Some("relative".into()),
            "XDG_CONFIG_HOME" => Some("/cfg".into()),
            _ => None,
        });
        assert_eq!(p.data, PathBuf::from("/home/u/.local/share/ai-monitor"));
        assert_eq!(
            p.database(),
            PathBuf::from("/home/u/.local/share/ai-monitor/ai-monitor.sqlite3")
        );
        assert_eq!(
            p.database_wal(),
            PathBuf::from("/home/u/.local/share/ai-monitor/ai-monitor.sqlite3-wal")
        );
        assert_eq!(p.ui_prefs, PathBuf::from("/cfg/maprisma/ai-monitor.json"));
    }

    #[test]
    fn language_setting_and_symlink_refusal() {
        let dir = std::env::temp_dir().join(format!("aim-paths-{}", std::process::id()));
        let prefs = dir.join("ai-monitor.json");
        let p = Paths {
            home: dir.clone(),
            data: dir.clone(),
            ui_prefs: prefs.clone(),
        };
        assert_eq!(p.language(), "auto");
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(&prefs, r#"{"language": "de"}"#).unwrap();
        assert_eq!(p.language(), "de");
        std::fs::write(&prefs, "{broken").unwrap();
        assert_eq!(p.language(), "auto");

        // Symlinked prefs file is refused via O_NOFOLLOW.
        let target = dir.join("target.json");
        std::fs::write(&target, r#"{"language": "fr"}"#).unwrap();
        std::fs::remove_file(&prefs).unwrap();
        std::os::unix::fs::symlink(&target, &prefs).unwrap();
        assert_eq!(p.language(), "auto");

        std::fs::remove_dir_all(&dir).unwrap();
    }
}
