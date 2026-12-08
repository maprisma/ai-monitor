//! maprisma-ai-monitor-applet: Maprisma AI Monitor's icon in the COSMIC panel
//! (KDE Plasma and Hyprland use `maprisma-ai-monitor-tray`).
//!
//! Shows live agent state (accent icon + active count when agents are working,
//! symbolic icon when paused or idle) and toggles `maprisma-ai-monitor --toggle` on click.
use ai_monitor_bar::APP_ID;
use ai_monitor_bar::paths::Paths;
use ai_monitor_bar::programs::{self, Programs};
use ai_monitor_bar::state::{self, Look, Poller, Status};
use std::sync::LazyLock;
use std::time::Duration;

use cosmic::app::{Core, Task};
use cosmic::applet::cosmic_panel_config::PanelAnchor;
use cosmic::iced::widget::svg as iced_svg;
use cosmic::iced::{Alignment, Subscription};
use cosmic::widget::{Id, autosize, button, icon, row, text};
use cosmic::{Element, theme};

static AUTOSIZE_ID: LazyLock<Id> = LazyLock::new(|| Id::new("ai-monitor-autosize"));

fn main() -> cosmic::iced::Result {
    cosmic::applet::run::<Applet>(())
}

#[derive(Default)]
struct Applet {
    core: Core,
    status: Status,
}

#[derive(Debug, Clone)]
enum Message {
    Toggle,
    Status(Status),
}

fn watch() -> Subscription<Message> {
    Subscription::run(|| {
        cosmic::iced::stream::channel(
            8,
            |mut output: cosmic::iced::futures::channel::mpsc::Sender<Message>| async move {
                let paths = Paths::session();
                let programs = Programs::session();
                let mut poller = Poller::new(paths.clone());
                let mut known = Status::default();
                let mut sent: Option<Status> = None;
                loop {
                    let language_changed = poller.prefs_changed();
                    if language_changed {
                        ai_monitor_bar::i18n::set_language(&paths.language());
                    }
                    if poller.due(std::time::Instant::now()) {
                        known = state::read_status(&programs).await.unwrap_or_default();
                    }
                    // sent on only when it changed (or the language did)
                    if (language_changed || sent.as_ref() != Some(&known)) && output.try_send(Message::Status(known.clone())).is_ok() {
                        sent = Some(known.clone());
                    }
                    tokio::time::sleep(Duration::from_secs(2)).await;
                }
            },
        )
    })
}

impl cosmic::Application for Applet {
    type Executor = cosmic::SingleThreadExecutor;
    type Flags = ();
    type Message = Message;
    const APP_ID: &'static str = APP_ID;

    fn core(&self) -> &Core {
        &self.core
    }

    fn core_mut(&mut self) -> &mut Core {
        &mut self.core
    }

    fn init(core: Core, _flags: ()) -> (Self, Task<Message>) {
        (
            Self {
                core,
                ..Default::default()
            },
            Task::none(),
        )
    }

    fn subscription(&self) -> Subscription<Message> {
        watch()
    }

    fn update(&mut self, message: Message) -> Task<Message> {
        match message {
            Message::Toggle => {
                if let Some(cmd) = Programs::session().toggle() {
                    programs::spawn_logged(cmd);
                }
            }
            Message::Status(status) => self.status = status,
        }
        Task::none()
    }

    fn view(&self) -> Element<'_, Message> {
        let horizontal = matches!(
            self.core.applet.anchor,
            PanelAnchor::Top | PanelAnchor::Bottom
        );
        let padding = self.core.applet.suggested_padding(true).0;
        let size = self.core.applet.suggested_size(true).0;
        let look = state::look(&self.status);
        let mut bar_icon = icon::from_name(state::icon(look))
            .size(size)
            .symbolic(true)
            .icon();
        if look == Look::Running {
            bar_icon = bar_icon.class(theme::Svg::custom(|theme: &cosmic::Theme| {
                iced_svg::Style {
                    color: Some(theme.cosmic().accent_color().into()),
                }
            }));
        }
        let content: Element<Message> = if look == Look::Running {
            row![bar_icon, text::caption(self.status.active.to_string())]
                .spacing(2)
                .align_y(Alignment::Center)
                .into()
        } else {
            bar_icon.into()
        };
        let button = button::custom(content)
            .padding(if horizontal { [0, padding] } else { [padding, 0] })
            .on_press_down(Message::Toggle)
            .class(theme::Button::AppletIcon);
        autosize::autosize(
            cosmic::widget::tooltip(
                button,
                text::body(state::status_lines(&self.status).join("\n")),
                cosmic::widget::tooltip::Position::Bottom,
            ),
            AUTOSIZE_ID.clone(),
        )
        .into()
    }

    fn style(&self) -> Option<cosmic::iced::theme::Style> {
        Some(cosmic::applet::style())
    }
}
