//! Built-in 8-language strings for the AI Monitor bar applet and tray.
//! Follows the UI language in `~/.config/maprisma/ai-monitor.json` (`auto` -> locale).
use std::sync::atomic::{AtomicUsize, Ordering};

pub const LANGUAGES: [&str; 8] = ["en", "de", "fr", "es", "it", "pt", "nl", "pl"];

static CURRENT: AtomicUsize = AtomicUsize::new(0);

/// Resolve a configured language (`en`..`pl`) or `auto` against `LC_ALL`, `LC_MESSAGES`, `LANG`.
pub fn resolve(setting: &str, env: &[Option<String>; 3]) -> usize {
    if let Some(i) = LANGUAGES.iter().position(|l| *l == setting) {
        return i;
    }
    let locale = env
        .iter()
        .flatten()
        .find(|v| !v.is_empty())
        .map(String::as_str)
        .unwrap_or("en");
    let code = locale
        .split(['_', '.', '@', '-', ' '])
        .next()
        .unwrap_or("en")
        .to_lowercase();
    LANGUAGES.iter().position(|l| *l == code).unwrap_or(0)
}

pub fn set_language(setting: &str) {
    let env = ["LC_ALL", "LC_MESSAGES", "LANG"].map(|k| std::env::var(k).ok());
    CURRENT.store(resolve(setting, &env), Ordering::Relaxed);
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
        "No agent active right now",
        [
            "No agent active right now",
            "Gerade kein Agent aktiv",
            "Aucun agent actif pour l’instant",
            "Ningún agente activo ahora",
            "Nessun agente attivo ora",
            "Nenhum agente ativo agora",
            "Geen agent actief op dit moment",
            "Żaden agent nie jest teraz aktywny",
        ],
    ),
    (
        "1 agent active",
        [
            "1 agent active",
            "1 Agent aktiv",
            "1 agent actif",
            "1 agente activo",
            "1 agente attivo",
            "1 agente ativo",
            "1 agent actief",
            "1 aktywny agent",
        ],
    ),
    (
        "{0} agents active",
        [
            "{0} agents active",
            "{0} Agenten aktiv",
            "{0} agents actifs",
            "{0} agentes activos",
            "{0} agenti attivi",
            "{0} agentes ativos",
            "{0} agents actief",
            "{0} aktywnych agentów",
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
