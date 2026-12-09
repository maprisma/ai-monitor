//! maprisma-ai-monitor-tray: Maprisma AI Monitor's icon in the KDE Plasma system tray
//! and on Hyprland (COSMIC has `maprisma-ai-monitor-applet`).
//!
//! Left-click toggles the main window (`maprisma-ai-monitor --toggle`).
//! Context menu: Open AI Monitor, Quit tray.
use ai_monitor_bar::i18n::{self, tr};
use ai_monitor_bar::paths::Paths;
use ai_monitor_bar::programs::{self, Programs};
use ai_monitor_bar::state::{self, Look, Poller, Status};
use ai_monitor_bar::{SNI_ID, TRAY_NAME};
use maprisma_kit_tray::{Event, MenuItem, Tray};
use std::{error::Error, time::Duration};
use tokio::sync::mpsc;

/// Starts with "Maprisma" in every language so KDE's "Maprisma Icons" widget picks it up.
const TITLE: &str = "Maprisma AI Monitor";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Action {
    Toggle,
    Open,
    Quit,
}

/// The app's menu entry, with what it does.
#[derive(Clone, Debug, PartialEq)]
struct Item {
    id: i32,
    label: String,
    separator: bool,
    children: Vec<Item>,
    action: Option<Action>,
}

impl Item {
    fn find(&self, id: i32) -> Option<&Self> {
        if self.id == id {
            Some(self)
        } else {
            self.children.iter().find_map(|c| c.find(id))
        }
    }

    /// What clicking the entry [id] does.
    fn activate(&self, id: i32) -> Option<Action> {
        self.find(id).and_then(|i| i.action)
    }
}

fn menu() -> Item {
    let item = |id, label: String, action| Item {
        id,
        label,
        separator: false,
        children: vec![],
        action,
    };
    let mut separator = item(2, String::new(), None);
    separator.separator = true;
    let mut root = item(0, String::new(), None);
    root.children = vec![
        item(1, tr("Open AI Monitor"), Some(Action::Open)),
        separator,
        item(3, tr("Quit tray"), Some(Action::Quit)),
    ];
    root
}

/// The app's menu as the shared tray shows it.
fn menu_of(item: &Item) -> MenuItem {
    let entry = if item.separator {
        MenuItem::separator(item.id)
    } else {
        MenuItem::item(item.id, item.label.clone())
    };
    entry.children(item.children.iter().map(menu_of).collect())
}

fn tooltip(status: &Status) -> String {
    state::status_lines_escaped(status).join("\n")
}

/// Everything the tray shows for [status] (in the current language).
fn look(status: &Status) -> maprisma_kit_tray::Look {
    maprisma_kit_tray::Look {
        id: SNI_ID.into(),
        title: TITLE.into(),
        icon_name: state::icon(state::look(status)).into(),
        attention_icon_name: state::icon(Look::Running).into(),
        tooltip_title: TITLE.into(),
        tooltip_body: tooltip(status),
        icon_theme_path: maprisma_kit_tray::bundled_icons(state::icon(Look::Idle)),
        menu: menu_of(&menu()),
        ..Default::default()
    }
}

/// Icon, tooltip and menu for [status] (after a status or language change).
async fn refresh(tray: &Tray, status: &Status) -> Result<(), Box<dyn Error>> {
    let (icon, body, menu) = (state::icon(state::look(status)), tooltip(status), menu_of(&menu()));
    tray.update(|l| {
        l.icon_name = icon.into();
        l.tooltip_body = body;
        l.menu = menu;
    })
    .await?;
    Ok(())
}

/// Starts a command in the background (stdin closed); a task on the tray's one thread reaps it.
fn start(command: programs::Command) {
    match tokio::process::Command::new(&command.program).args(&command.args).stdin(std::process::Stdio::null()).spawn() {
        Ok(mut child) => {
            tokio::spawn(async move {
                let _ = child.wait().await;
            });
        }
        Err(err) => eprintln!("maprisma-ai-monitor bar: could not run {}: {err}", command.program.display()),
    }
}

/// What a tray event does.
fn action_of(event: Event) -> Option<Action> {
    match event {
        Event::Activate { .. } | Event::SecondaryActivate { .. } => Some(Action::Toggle),
        Event::Menu(id) => menu().activate(id),
        _ => None, // wheel, menu opened or closed: nothing
    }
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<(), Box<dyn Error>> {
    let paths = Paths::session();
    i18n::set_language(&paths.language());
    let programs = Programs::session();
    // One tray per session: a second one ends here. Registers with the StatusNotifierWatcher
    // now and whenever one (re)appears (Plasma or the bar restarted).
    let Some((tray, mut events)) = maprisma_kit_tray::start(TRAY_NAME, look(&Status::default())).await? else {
        return Ok(());
    };
    let (status_tx, mut status_rx) = mpsc::unbounded_channel::<Status>();

    let mut poller = Poller::new(paths.clone());
    let mut tick = tokio::time::interval(Duration::from_secs(2));
    let mut known = Status::default();
    let mut reading = false;
    loop {
        tokio::select! {
            _ = tick.tick() => {
                if poller.prefs_changed() {
                    i18n::set_language(&paths.language());
                    refresh(&tray, &known).await?;
                }
                if !reading && poller.due(std::time::Instant::now()) {
                    reading = true;
                    let progs = programs.clone();
                    let out = status_tx.clone();
                    tokio::spawn(async move {
                        let next = state::read_status(&progs).await.unwrap_or_default();
                        let _ = out.send(next);
                    });
                }
            }
            Some(next) = status_rx.recv() => {
                reading = false;
                known = next;
                refresh(&tray, &known).await?;
            }
            Some(event) = events.recv() => {
                let command = match action_of(event) {
                    Some(Action::Toggle) => programs.toggle(),
                    Some(Action::Open) => programs.open(),
                    Some(Action::Quit) => return Ok(()),
                    None => None,
                };
                if let Some(cmd) = command {
                    start(cmd);
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use maprisma_kit_tray::Kind;

    #[test]
    fn menu_entries() {
        i18n::set_language("en");
        let m = menu();
        let labels: Vec<&str> = m.children.iter().map(|c| c.label.as_str()).collect();
        assert_eq!(labels, ["Open AI Monitor", "", "Quit tray"]);
        assert_eq!(m.find(1).unwrap().action, Some(Action::Open));
        assert!(m.find(2).unwrap().separator);
        assert_eq!(m.find(3).unwrap().action, Some(Action::Quit));
        assert!(m.find(99).is_none());
    }

    #[test]
    fn the_shared_menu_mirrors_the_apps() {
        i18n::set_language("en");
        let shown = menu_of(&menu());
        assert_eq!(shown.id, 0);
        let entries: Vec<(i32, &str, bool, &Kind)> =
            shown.children.iter().map(|c| (c.id, c.label.as_str(), c.enabled, &c.kind)).collect();
        assert_eq!(
            entries,
            [(1, "Open AI Monitor", true, &Kind::Normal), (2, "", true, &Kind::Separator), (3, "Quit tray", true, &Kind::Normal)]
        );
    }

    #[test]
    fn clicks_map_to_the_same_actions() {
        assert_eq!(action_of(Event::Activate { x: 0, y: 0 }), Some(Action::Toggle));
        assert_eq!(action_of(Event::SecondaryActivate { x: 0, y: 0 }), Some(Action::Toggle));
        assert_eq!(action_of(Event::Menu(1)), Some(Action::Open));
        assert_eq!(action_of(Event::Menu(3)), Some(Action::Quit));
        assert_eq!(action_of(Event::Menu(2)), None);
        assert_eq!(action_of(Event::Menu(99)), None);
        assert_eq!(action_of(Event::Scroll { delta: 1, orientation: "vertical".into() }), None);
        assert_eq!(action_of(Event::MenuOpened(0)), None);
    }

    #[test]
    fn the_initial_look() {
        i18n::set_language("en");
        let l = look(&Status::default());
        assert_eq!(l.id, "maprisma-ai-monitor");
        assert_eq!((l.title.as_str(), l.tooltip_title.as_str()), (TITLE, TITLE));
        assert_eq!(l.icon_name, state::icon(Look::Idle));
        assert_eq!(l.attention_icon_name, state::icon(Look::Running));
        // The tooltip shows the item's icon.
        assert!(l.tooltip_icon.is_empty());
        assert_eq!(l.tooltip_body, tooltip(&Status::default()));
        assert_eq!(l.status, maprisma_kit_tray::Status::Active);
        assert!(l.icon_pixmap.is_empty() && l.attention_icon_pixmap.is_empty());
    }
}
