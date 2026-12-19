//! Built-in 8-language strings for the AI Monitor bar applet and tray.
//! Follows the UI language in `~/.config/maprisma/ai-monitor.json` (`auto` -> locale).
use std::sync::atomic::{AtomicUsize, Ordering};

pub use maprisma_kit_applet::i18n::LANGUAGES;

static CURRENT: AtomicUsize = AtomicUsize::new(0);

/// Resolve a configured language (`en`..`pl`) or `auto` against `LC_ALL`, `LC_MESSAGES`, `LANG`
/// (maprisma-kit-applet's).
pub use maprisma_kit_applet::i18n::resolve;

pub fn set_language(setting: &str) {
    CURRENT.store(maprisma_kit_applet::i18n::resolve_session(setting), Ordering::Relaxed);
}

pub fn current() -> &'static str {
    LANGUAGES[CURRENT.load(Ordering::Relaxed)]
}

/// Every translatable bar string across all 8 languages `[en, de, fr, es, it, pt, nl, pl]`.
const TABLE: &[(&str, [&str; 8])] = &[
    (
        "Open AI Monitor",
        [
            "Open AI Monitor",
            "AI Monitor öffnen",
            "Ouvrir AI Monitor",
            "Abrir AI Monitor",
            "Apri AI Monitor",
            "Abrir AI Monitor",
            "AI Monitor openen",
            "Otwórz AI Monitor",
        ],
    ),
    (
        "Quit tray",
        [
            "Quit tray",
            "Symbol beenden",
            "Quitter l’icône",
            "Cerrar bandeja",
            "Chiudi icona",
            "Fechar bandeja",
            "Systeemvak sluiten",
            "Zamknij zasobnik",
        ],
    ),
    (
        "No active tasks right now",
        [
            "No active tasks right now",
            "Gerade keine aktiven Aufgaben",
            "Aucune tâche active pour l’instant",
            "Ninguna tarea activa ahora",
            "Nessuna attività attiva ora",
            "Nenhuma tarefa ativa agora",
            "Geen actieve taken op dit moment",
            "Brak aktywnych zadań",
        ],
    ),
    (
        "1 task active",
        [
            "1 task active",
            "1 Aufgabe aktiv",
            "1 tâche active",
            "1 tarea activa",
            "1 attività attiva",
            "1 tarefa ativa",
            "1 taak actief",
            "1 aktywne zadanie",
        ],
    ),
    (
        "{0} tasks active",
        [
            "{0} tasks active",
            "{0} Aufgaben aktiv",
            "{0} tâches actives",
            "{0} tareas activas",
            "{0} attività attive",
            "{0} tarefas ativas",
            "{0} taken actief",
            "{0} aktywnych zadań",
        ],
    ),
    (
        "1 paused",
        [
            "1 paused",
            "1 pausiert",
            "1 en pause",
            "1 en pausa",
            "1 in pausa",
            "1 em pausa",
            "1 gepauzeerd",
            "1 wstrzymany",
        ],
    ),
    (
        "{0} paused",
        [
            "{0} paused",
            "{0} pausiert",
            "{0} en pause",
            "{0} en pausa",
            "{0} in pausa",
            "{0} em pausa",
            "{0} gepauzeerd",
            "{0} wstrzymanych",
        ],
    ),
    (
        "1 finished today",
        [
            "1 finished today",
            "1 heute erledigt",
            "1 terminé aujourd’hui",
            "1 terminado hoy",
            "1 completato oggi",
            "1 concluído hoje",
            "1 vandaag afgerond",
            "1 ukończone dziś",
        ],
    ),
    (
        "{0} finished today",
        [
            "{0} finished today",
            "{0} heute erledigt",
            "{0} terminés aujourd’hui",
            "{0} terminados hoy",
            "{0} completati oggi",
            "{0} concluídos hoje",
            "{0} vandaag afgerond",
            "{0} ukończonych dziś",
        ],
    ),
    (
        "AI Monitor is not available",
        [
            "AI Monitor is not available",
            "AI Monitor ist nicht verfügbar",
            "AI Monitor n’est pas disponible",
            "AI Monitor no está disponible",
            "AI Monitor non è disponibile",
            "AI Monitor não está disponível",
            "AI Monitor is niet beschikbaar",
            "AI Monitor nie jest dostępny",
        ],
    ),
    (
        "Receiving data",
        [
            "Receiving data",
            "Empfängt Daten",
            "Réception de données",
            "Recibiendo datos",
            "Ricezione dati",
            "A receber dados",
            "Ontvangt gegevens",
            "Odbieranie danych",
        ],
    ),
];

pub fn tr_in(lang_index: usize, english: &str) -> String {
    TABLE
        .iter()
        .find(|(k, _)| *k == english)
        .and_then(|(_, vals)| vals.get(lang_index))
        .copied()
        .unwrap_or(english)
        .to_string()
}

pub fn tr(english: &str) -> String {
    tr_in(CURRENT.load(Ordering::Relaxed), english)
}

pub fn trf(english: &str, values: &[&str]) -> String {
    let mut out = tr(english);
    for (i, v) in values.iter().enumerate() {
        out = out.replace(&format!("{{{i}}}"), v);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn languages() {
        let none = [None, None, None];
        assert_eq!(resolve("de", &none), 1);
        assert_eq!(resolve("auto", &[None, None, Some("fr_FR.UTF-8".into())]), 2);
        assert_eq!(
            resolve("auto", &[Some(String::new()), Some("pl_PL".into()), Some("de_DE".into())]),
            7
        );
        assert_eq!(resolve("auto", &[None, None, Some("ja_JP.UTF-8".into())]), 0);
        assert_eq!(resolve("auto", &none), 0);
    }

    #[test]
    fn all_bar_strings_are_translated() {
        for (key, _) in TABLE {
            for (i, code) in LANGUAGES.iter().enumerate().skip(1) {
                assert_ne!(tr_in(i, key), *key, "{code}: {key}");
            }
        }
    }
}
