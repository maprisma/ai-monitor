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
use std::{collections::HashMap, path::Path, sync::Arc, time::Duration};
use tokio::sync::{Mutex, mpsc};
use zbus::{
    Connection,
    object_server::SignalEmitter,
    zvariant::{OwnedObjectPath, OwnedValue, Value as Variant},
};

type Props = HashMap<String, OwnedValue>;
type Layout = (i32, Props, Vec<OwnedValue>);
type Pixmaps = Vec<(i32, i32, Vec<u8>)>;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Action {
    Toggle,
    Open,
    Quit,
}

#[derive(Clone, Debug, PartialEq)]
struct Item {
    id: i32,
    label: String,
    enabled: bool,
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

    fn collect_all<'a>(&'a self, out: &mut Vec<&'a Item>) {
        out.push(self);
        for child in &self.children {
            child.collect_all(out);
        }
    }
}

fn menu() -> Item {
    let item = |id, label: String, action| Item {
        id,
        label,
        enabled: true,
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

struct State {
    status: Status,
    menu: Item,
    revision: u32,
    language: &'static str,
}
type Shared = Arc<Mutex<State>>;

fn owned<T: Into<Variant<'static>>>(value: T) -> OwnedValue {
    OwnedValue::try_from(value.into()).unwrap()
}

fn properties(item: &Item, names: &[String]) -> Props {
    let mut props = Props::new();
    props.insert("label".into(), owned(item.label.clone()));
    props.insert("enabled".into(), owned(item.enabled));
    props.insert("visible".into(), owned(true));
    if item.separator {
        props.insert("type".into(), owned("separator"));
    }
    if !names.is_empty() {
        props.retain(|key, _| names.contains(key));
    }
    props
}

fn layout(item: &Item, depth: i32, names: &[String]) -> Layout {
    let children = if depth == 0 {
        vec![]
    } else {
        item.children
            .iter()
            .map(|c| {
                OwnedValue::try_from(Variant::new(layout(
                    c,
                    if depth < 0 { -1 } else { depth - 1 },
                    names,
                )))
                .unwrap()
            })
            .collect()
    };
    (item.id, properties(item, names), children)
}

#[derive(Clone)]
struct Menu {
    state: Shared,
    tx: mpsc::UnboundedSender<Action>,
}

impl Menu {
    async fn dispatch(&self, id: i32, event: &str) -> bool {
        let s = self.state.lock().await;
        let Some(item) = s.menu.find(id) else {
            return false;
        };
        if event == "clicked" && item.enabled {
            if let Some(action) = item.action {
                let _ = self.tx.send(action);
            }
        }
        true
    }
}

#[zbus::interface(name = "com.canonical.dbusmenu")]
impl Menu {
    #[zbus(property)]
    fn version(&self) -> u32 {
        3
    }
    #[zbus(property)]
    fn text_direction(&self) -> &str {
        "ltr"
    }
    #[zbus(property)]
    fn status(&self) -> &str {
        "normal"
    }
    #[zbus(property)]
    fn icon_theme_path(&self) -> Vec<String> {
        vec![]
    }
    async fn get_layout(
        &self,
        parent_id: i32,
        recursion_depth: i32,
        property_names: Vec<String>,
    ) -> zbus::fdo::Result<(u32, Layout)> {
        let s = self.state.lock().await;
        let item = s
            .menu
            .find(parent_id)
            .ok_or_else(|| zbus::fdo::Error::InvalidArgs("unknown menu id".into()))?;
        Ok((s.revision, layout(item, recursion_depth, &property_names)))
    }
    async fn get_group_properties(
        &self,
        ids: Vec<i32>,
        property_names: Vec<String>,
    ) -> Vec<(i32, Props)> {
        let s = self.state.lock().await;
        if ids.is_empty() {
            let mut all = Vec::new();
            s.menu.collect_all(&mut all);
            return all
                .into_iter()
                .map(|i| (i.id, properties(i, &property_names)))
                .collect();
        }
        ids.iter()
            .filter_map(|id| s.menu.find(*id).map(|i| (*id, properties(i, &property_names))))
            .collect()
    }
    async fn get_property(&self, id: i32, name: String) -> zbus::fdo::Result<OwnedValue> {
        let s = self.state.lock().await;
        s.menu
            .find(id)
            .and_then(|i| properties(i, &[]).remove(&name))
            .ok_or_else(|| zbus::fdo::Error::InvalidArgs("unknown menu property".into()))
    }
    async fn event(&self, id: i32, event_id: String, _data: OwnedValue, _timestamp: u32) {
        self.dispatch(id, &event_id).await;
    }
    async fn event_group(&self, events: Vec<(i32, String, OwnedValue, u32)>) -> Vec<i32> {
        let mut errors = vec![];
        for (id, event, _, _) in events {
            if !self.dispatch(id, &event).await {
                errors.push(id);
            }
        }
        errors
    }
    async fn about_to_show(&self, _id: i32) -> bool {
        false
    }
    async fn about_to_show_group(&self, ids: Vec<i32>) -> (Vec<i32>, Vec<i32>) {
        let s = self.state.lock().await;
        (
            vec![],
            ids.into_iter()
                .filter(|id| s.menu.find(*id).is_none())
                .collect(),
        )
    }
    #[zbus(signal)]
    async fn layout_updated(
        emitter: &SignalEmitter<'_>,
        revision: u32,
        parent: i32,
    ) -> zbus::Result<()>;
}

struct Tray {
    state: Shared,
    tx: mpsc::UnboundedSender<Action>,
}

fn has_idle_icon(icons_root: &Path) -> bool {
    icons_root
        .join(format!("hicolor/scalable/apps/{}.svg", state::icon(Look::Idle)))
        .is_file()
}

/// Icon search path for AppImage (`$APPDIR/usr/share/icons`), prefix installs,
/// and extracted tarball bundles (`app/bin/` -> `../../share/icons`).
fn find_icon_theme_path(appdir: Option<&str>, exe: Option<&Path>) -> String {
    if let Some(dir) = appdir.filter(|d| !d.is_empty()) {
        let appimage_icons = Path::new(dir).join("usr/share/icons");
        if has_idle_icon(&appimage_icons) {
            return appimage_icons.to_string_lossy().into_owned();
        }
    }
    let Some(mut cur) = exe.and_then(Path::parent) else {
        return String::new();
    };
    for _ in 0..4 {
        for sub in ["share/icons", "usr/share/icons"] {
            let icons = cur.join(sub);
            if has_idle_icon(&icons) {
                return icons.to_string_lossy().into_owned();
            }
        }
        let Some(parent) = cur.parent() else { break };
        cur = parent;
    }
    String::new()
}

fn icon_theme_path() -> String {
    let appdir = std::env::var("APPDIR").ok();
    let exe = std::env::current_exe().ok();
    find_icon_theme_path(appdir.as_deref(), exe.as_deref())
}

#[zbus::interface(name = "org.kde.StatusNotifierItem")]
impl Tray {
    #[zbus(property)]
    fn category(&self) -> &str {
        "ApplicationStatus"
    }
    #[zbus(property)]
    fn id(&self) -> &str {
        SNI_ID
    }
    /// Starts with "Maprisma" in every language so KDE's "Maprisma Icons" widget picks it up.
    #[zbus(property)]
    fn title(&self) -> &str {
        "Maprisma AI Monitor"
    }
    #[zbus(property)]
    async fn status(&self) -> &str {
        "Active"
    }
    #[zbus(property)]
    fn window_id(&self) -> u32 {
        0
    }
    #[zbus(property)]
    async fn icon_name(&self) -> &str {
        state::icon(state::look(&self.state.lock().await.status))
    }
    #[zbus(property)]
    fn icon_pixmap(&self) -> Pixmaps {
        vec![]
    }
    #[zbus(property)]
    fn icon_theme_path(&self) -> String {
        icon_theme_path()
    }
    #[zbus(property)]
    fn overlay_icon_name(&self) -> &str {
        ""
    }
    #[zbus(property)]
    fn overlay_icon_pixmap(&self) -> Pixmaps {
        vec![]
    }
    #[zbus(property)]
    fn attention_icon_name(&self) -> &str {
        state::icon(Look::Running)
    }
    #[zbus(property)]
    fn attention_icon_pixmap(&self) -> Pixmaps {
        vec![]
    }
    #[zbus(property)]
    fn attention_movie_name(&self) -> &str {
        ""
    }
    #[zbus(property)]
    async fn tool_tip(&self) -> (String, Pixmaps, String, String) {
        let s = self.state.lock().await;
        (
            state::icon(state::look(&s.status)).into(),
            vec![],
            "Maprisma AI Monitor".into(),
            state::status_lines_escaped(&s.status).join("\n"),
        )
    }
    #[zbus(property)]
    fn item_is_menu(&self) -> bool {
        false
    }
    #[zbus(property)]
    fn menu(&self) -> OwnedObjectPath {
        OwnedObjectPath::try_from("/MenuBar").unwrap()
    }
    fn activate(&self, _x: i32, _y: i32) {
        let _ = self.tx.send(Action::Toggle);
    }
    fn secondary_activate(&self, _x: i32, _y: i32) {
        let _ = self.tx.send(Action::Toggle);
    }
    fn context_menu(&self, _x: i32, _y: i32) {}
    fn scroll(&self, _delta: i32, _orientation: String) {}
    #[zbus(signal)]
    async fn new_status(emitter: &SignalEmitter<'_>, status: &str) -> zbus::Result<()>;
    #[zbus(signal)]
    async fn new_tool_tip(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;
    #[zbus(signal)]
    async fn new_icon(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;
}

async fn refresh(state: &Shared, connection: &Connection, status: Status) -> zbus::Result<()> {
    let mut s = state.lock().await;
    let lang = i18n::current();
    let lang_changed = s.language != lang;
    s.language = lang;
    let next_menu = menu();
    if s.menu != next_menu {
        s.menu = next_menu;
        s.revision += 1;
        Menu::layout_updated(&SignalEmitter::new(connection, "/MenuBar")?, s.revision, 0).await?;
    }
    let before = state::look(&s.status);
    let after = state::look(&status);
    let changed = s.status != status || lang_changed;
    s.status = status;
    drop(s);

    let emitter = SignalEmitter::new(connection, "/StatusNotifierItem")?;
    if before != after {
        Tray::new_icon(&emitter).await?;
    }
    if changed {
        Tray::new_tool_tip(&emitter).await?;
    }
    Ok(())
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let paths = Paths::session();
    i18n::set_language(&paths.language());
    let programs = Programs::session();
    let state = Arc::new(Mutex::new(State {
        status: Status::default(),
        menu: menu(),
        revision: 1,
        language: i18n::current(),
    }));
    let (tx, mut rx) = mpsc::unbounded_channel();
    let (status_tx, mut status_rx) = mpsc::unbounded_channel::<Status>();
    let connection = zbus::connection::Builder::session()?
        .serve_at("/StatusNotifierItem", Tray { state: state.clone(), tx: tx.clone() })?
        .serve_at("/MenuBar", Menu { state: state.clone(), tx })?
        .build()
        .await?;

    // One tray per session.
    match connection
        .request_name_with_flags(TRAY_NAME, zbus::fdo::RequestNameFlags::DoNotQueue.into())
        .await
    {
        Ok(_) => (),
        Err(zbus::Error::NameTaken) => return Ok(()),
        Err(error) => return Err(error.into()),
    }

    // Register with StatusNotifierWatcher, and re-register if Plasma or the bar restarts.
    let watcher_connection = connection.clone();
    tokio::spawn(async move {
        let mut registered = String::new();
        loop {
            let owner = match zbus::fdo::DBusProxy::new(&watcher_connection).await {
                Ok(p) => p
                    .get_name_owner("org.kde.StatusNotifierWatcher".try_into().unwrap())
                    .await
                    .map(|s| s.to_string())
                    .unwrap_or_default(),
                Err(_) => String::new(),
            };
            if owner.is_empty() {
                registered.clear();
            } else if owner != registered {
                if let Ok(proxy) = zbus::Proxy::new(
                    &watcher_connection,
                    owner.as_str(),
                    "/StatusNotifierWatcher",
                    "org.kde.StatusNotifierWatcher",
                )
                .await
                {
                    if proxy
                        .call::<_, _, ()>("RegisterStatusNotifierItem", &(TRAY_NAME,))
                        .await
                        .is_ok()
                    {
                        registered = owner;
                    }
                }
            }
            tokio::time::sleep(Duration::from_secs(2)).await;
        }
    });

    let mut poller = Poller::new(paths.clone());
    let mut tick = tokio::time::interval(Duration::from_secs(2));
    let mut known = Status::default();
    let mut reading = false;
    loop {
        tokio::select! {
            _ = tick.tick() => {
                if poller.prefs_changed() {
                    i18n::set_language(&paths.language());
                    refresh(&state, &connection, known.clone()).await?;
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
                refresh(&state, &connection, known.clone()).await?;
            }
            Some(action) = rx.recv() => {
                let command = match action {
                    Action::Toggle => programs.toggle(),
                    Action::Open => programs.open(),
                    Action::Quit => return Ok(()),
                };
                if let Some(cmd) = command {
                    programs::spawn_logged(cmd);
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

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
    fn dbus_layout() {
        let m = menu();
        assert_eq!(
            Variant::new(layout(&m, -1, &[])).value_signature().to_string(),
            "(ia{sv}av)"
        );
        assert!(layout(&m, 0, &[]).2.is_empty());
        assert_eq!(layout(&m, 1, &[]).2.len(), 3);
        assert_eq!(properties(m.find(1).unwrap(), &["label".into()]).len(), 1);
    }

    #[test]
    fn appimage_icon_theme_path_found() {
        let root = std::env::temp_dir().join(format!("aim-tray-icon-{}", std::process::id()));
        let exe = root.join("usr/lib/maprisma-ai-monitor/bin/maprisma-ai-monitor-tray");
        let icon = root.join(format!(
            "usr/share/icons/hicolor/scalable/apps/{}.svg",
            state::icon(Look::Idle)
        ));
        std::fs::create_dir_all(exe.parent().unwrap()).unwrap();
        std::fs::create_dir_all(icon.parent().unwrap()).unwrap();
        std::fs::write(&exe, "").unwrap();
        std::fs::write(&icon, "<svg/>").unwrap();

        let expected = root.join("usr/share/icons").to_string_lossy().into_owned();
        assert_eq!(find_icon_theme_path(Some(root.to_str().unwrap()), Some(&exe)), expected);
        assert_eq!(find_icon_theme_path(None, Some(&exe)), expected);
        std::fs::remove_dir_all(&root).unwrap();
    }

    #[tokio::test]
    async fn menu_events_and_group_properties() {
        let state = Arc::new(Mutex::new(State {
            status: Status::default(),
            menu: menu(),
            revision: 1,
            language: "en",
        }));
        let (tx, mut rx) = mpsc::unbounded_channel();
        let m = Menu { state, tx };
        // Empty id list returns all items per dbusmenu spec.
        assert_eq!(m.get_group_properties(vec![], vec![]).await.len(), 4);
        m.event(1, "clicked".into(), owned(0i32), 0).await;
        assert_eq!(rx.try_recv().unwrap(), Action::Open);
        m.event(1, "hovered".into(), owned(0i32), 0).await;
        assert!(rx.try_recv().is_err());
        assert_eq!(
            m.event_group(vec![
                (99, "clicked".into(), owned(0i32), 0),
                (3, "clicked".into(), owned(0i32), 0),
            ])
            .await,
            vec![99]
        );
        assert_eq!(rx.try_recv().unwrap(), Action::Quit);
    }
}
