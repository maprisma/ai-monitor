//! XDG paths watched by the AI Monitor bar icon:
//! - `$XDG_DATA_HOME/ai-monitor/ai-monitor.sqlite3` (+ `-wal`) for mtime-gated polling;
//! - `$XDG_CONFIG_HOME/maprisma/ai-monitor.json` for the chosen UI language.
//!
//! Never reads any agent configuration files (`~/.claude.json`, etc.).
use std::io::Read;
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};

const MAX_PREFS_BYTES: u64 = 64 * 1024;
#[cfg(target_arch = "aarch64")]
const O_NOFOLLOW: i32 = 0x10000;
#[cfg(not(target_arch = "aarch64"))]
const O_NOFOLLOW: i32 = 0x20000;
const O_NONBLOCK: i32 = 0x800;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Paths {
    pub home: PathBuf,
    pub data: PathBuf,
    pub ui_prefs: PathBuf,
}

impl Paths {
    /// From an environment lookup (`XDG_*_HOME` when absolute, else defaults under `HOME`).
    pub fn from(env: impl Fn(&str) -> Option<String>) -> Self {
        let home = PathBuf::from(env("HOME").unwrap_or_else(|| "/".into()));
        let root = |key: &str, fallback: &str| match env(key) {
            Some(v) if Path::new(&v).is_absolute() => PathBuf::from(v),
            _ => home.join(fallback),
        };
        Paths {
            data: root("XDG_DATA_HOME", ".local/share").join("ai-monitor"),
            ui_prefs: root("XDG_CONFIG_HOME", ".config")
                .join("maprisma")
                .join("ai-monitor.json"),
            home,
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
        let Ok(file) = std::fs::OpenOptions::new()
            .read(true)
            .custom_flags(O_NOFOLLOW | O_NONBLOCK)
            .open(&self.ui_prefs)
        else {
            return "auto".into();
        };
        let Ok(meta) = file.metadata() else {
            return "auto".into();
        };
        if !meta.file_type().is_file() || meta.len() > MAX_PREFS_BYTES {
            return "auto".into();
        }
        let mut buf = String::new();
        if file.take(MAX_PREFS_BYTES + 1).read_to_string(&mut buf).is_err() {
            return "auto".into();
        }
        if buf.len() as u64 > MAX_PREFS_BYTES {
            return "auto".into();
        }
        serde_json::from_str::<serde_json::Value>(&buf)
            .ok()
            .and_then(|v| v.get("language").and_then(|l| l.as_str()).map(str::to_string))
            .unwrap_or_else(|| "auto".into())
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
