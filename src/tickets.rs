//! The ticket files, as check_pr_queue_tickets.py reads and rewrites them: read, drop the ones
//! of dead owners, and make #1475's tickets read as positional ones.

use std::fs::{File, OpenOptions, TryLockError};
use std::io::Write;
use std::os::unix::fs::FileExt;
use std::path::{Path, PathBuf};
use std::time::UNIX_EPOCH;

use crate::json::{self, Object, Value};

#[derive(Clone, Debug, PartialEq)]
pub struct TicketFile {
    pub name: String,
    pub pid: i64,
    pub worktree: String,
    pub enqueued: f64,
    pub exclusive: bool,
    pub requested: Option<i64>,
    /// Written by a copy from before the limit was written: judged by position.
    pub legacy: bool,
    pub started: bool,
    pub repo: Option<String>,
    /// `--kind`: one ticket of a kind runs at a time.
    pub kind: Option<String>,
    pub began: Option<f64>,
    pub priority: Option<String>,
    pub ages: bool,
    /// The owner waits for the decider to start it and never judges itself.
    pub decider: bool,
    /// The owner writes the running marker once its command runs, so a start it never confirms
    /// can be taken back.
    pub confirms: bool,
}

/// The file a waiting run of the decider's client creates, under the start lock, once its command runs.
pub fn running_marker(ticket: &Path) -> PathBuf {
    let mut name = ticket.file_name().unwrap_or_default().to_os_string();
    name.push(".running");
    ticket.with_file_name(name)
}

pub fn started_marker(ticket: &Path) -> PathBuf {
    let mut name = ticket.file_name().unwrap_or_default().to_os_string();
    name.push(".started");
    ticket.with_file_name(name)
}

fn truthy(value: Option<&Value>) -> bool {
    match value {
        None | Some(Value::Null) => false,
        Some(Value::Bool(b)) => *b,
        Some(Value::Number { value, .. }) => *value != 0.0,
        Some(Value::Str(s)) => !s.is_empty(),
        Some(Value::Other(text)) => !matches!(text.trim(), "[]" | "{}"),
    }
}

fn number(value: Option<&Value>) -> Option<f64> {
    match value? {
        Value::Number { value, .. } => Some(*value),
        Value::Bool(b) => Some(f64::from(u8::from(*b))),
        Value::Str(s) => s.trim().parse().ok(),
        _ => None,
    }
}

/// `int(...)` of Python: a number truncates, and a string must hold an integer.
fn integer(value: Option<&Value>) -> Option<i64> {
    match value? {
        Value::Number { value, .. } => value.is_finite().then(|| value.trunc() as i64),
        Value::Bool(b) => Some(i64::from(*b)),
        Value::Str(s) => s.trim().parse().ok(),
        _ => None,
    }
}

fn text(value: Option<&Value>) -> Option<String> {
    match value? {
        Value::Str(s) => Some(s.clone()),
        _ => None,
    }
}

/// `isinstance(x, int)`: an integer number, or a bool.
fn int_only(value: Option<&Value>) -> Option<i64> {
    match value? {
        Value::Number {
            value,
            integer: true,
            ..
        } => Some(*value as i64),
        Value::Bool(b) => Some(i64::from(*b)),
        _ => None,
    }
}

pub fn from_object(
    name: &str,
    object: &Object,
    started: bool,
    began: Option<f64>,
) -> Option<TicketFile> {
    // `data.get("requested", data.get("slots", data.get("limit")))`: a key that is present wins
    // even when it holds null.
    let kind = text(json::get(object, "kind")).filter(|k| !k.is_empty());
    let requested = ["requested", "slots", "limit"]
        .iter()
        .find_map(|key| json::get(object, key).map(Some))
        .flatten();
    Some(TicketFile {
        name: name.into(),
        pid: integer(json::get(object, "pid"))?,
        worktree: match json::get(object, "worktree")? {
            Value::Str(s) => s.clone(),
            other => format!("{other:?}"),
        },
        enqueued: number(json::get(object, "enqueued"))?,
        exclusive: truthy(json::get(object, "exclusive")),
        requested: int_only(requested),
        legacy: json::get(object, "requested").is_none() && json::get(object, "slots").is_none(),
        started,
        repo: text(json::get(object, "repo")),
        kind: kind.clone(),
        began,
        // A kind ticket is never a priority one: a stream of priority tickets of one kind would
        // keep a ticket of that kind that waited over an hour from starting.
        priority: if kind.is_some() {
            None
        } else {
            text(json::get(object, "priority"))
        },
        ages: json::get(object, "ages") == Some(&Value::Bool(true)),
        decider: json::get(object, "decider") == Some(&Value::Bool(true)),
        confirms: json::get(object, "confirms") == Some(&Value::Bool(true)),
    })
}

pub fn read_ticket(path: &Path) -> Option<TicketFile> {
    let text = std::fs::read_to_string(path).ok()?;
    let object = json::parse_object(&text)?;
    let marker = started_marker(path);
    let began = marker_time(&marker);
    let name = path.file_name()?.to_str()?;
    from_object(name, &object, marker.exists(), began)
}

fn marker_time(marker: &Path) -> Option<f64> {
    let modified = std::fs::metadata(marker).ok()?.modified().ok()?;
    Some(modified.duration_since(UNIX_EPOCH).ok()?.as_secs_f64())
}

fn ticket_paths(directory: &Path) -> Vec<PathBuf> {
    let mut paths: Vec<PathBuf> = std::fs::read_dir(directory)
        .into_iter()
        .flatten()
        .flatten()
        .map(|entry| entry.path())
        .filter(|path| path.extension().is_some_and(|e| e == "ticket") && !is_hidden(path))
        .collect();
    paths.sort();
    paths
}

fn is_hidden(path: &Path) -> bool {
    path.file_name()
        .and_then(|n| n.to_str())
        .is_some_and(|n| n.starts_with('.'))
}

/// The live tickets in queue order. A ticket whose lock can be taken belongs to a dead owner:
/// it and its marker are removed.
pub fn live_tickets(directory: &Path) -> Vec<TicketFile> {
    let mut live = Vec::new();
    for path in ticket_paths(directory) {
        let Ok(handle) = File::open(&path) else {
            continue;
        };
        match handle.try_lock() {
            Err(TryLockError::WouldBlock) => live.extend(read_ticket(&path)),
            Err(TryLockError::Error(_)) => {}
            Ok(()) => {
                let _removed = std::fs::remove_file(&path);
                let _marker = std::fs::remove_file(started_marker(&path));
                let _running = std::fs::remove_file(running_marker(&path));
            }
        }
    }
    live
}

/// Make tickets that write a limit but no repository (#1475) read as positional ones, as
/// `mark_positional` does: rename the limit key to "limit", in place, padded with spaces.
pub fn mark_positional(directory: &Path) {
    for path in ticket_paths(directory) {
        let Ok(old) = std::fs::read(&path) else {
            continue;
        };
        let Some(object) = std::str::from_utf8(&old).ok().and_then(json::parse_object) else {
            continue;
        };
        let has_limit =
            json::get(&object, "requested").is_some() || json::get(&object, "slots").is_some();
        if json::get(&object, "repo").is_some() || !has_limit {
            continue;
        }
        let limit = json::get(&object, "requested")
            .or_else(|| json::get(&object, "slots"))
            .cloned()
            .unwrap_or(Value::Null);
        let mut renamed: Object = object
            .into_iter()
            .filter(|(k, _)| k != "requested" && k != "slots")
            .collect();
        renamed.retain(|(k, _)| k != "limit");
        renamed.push(("limit".into(), limit));
        let mut new = json::dump(&renamed).into_bytes();
        if new.len() < old.len() {
            new.resize(old.len(), b' ');
        }
        if let Ok(file) = OpenOptions::new().write(true).open(&path) {
            let _written = file.write_all_at(&new, 0);
        }
    }
}

/// Create the started marker: the decider's word that the ticket may start.
pub fn grant(directory: &Path, name: &str) -> std::io::Result<()> {
    let marker = started_marker(&directory.join(name));
    File::create(&marker)?.flush()
}

/// Take back a start: remove the started marker of a ticket whose command never began.
pub fn revoke(directory: &Path, name: &str) -> std::io::Result<()> {
    std::fs::remove_file(started_marker(&directory.join(name)))
}

/// Remove markers whose ticket is gone: a run that ended just as the decider started it.
pub fn drop_orphan_markers(directory: &Path) {
    for entry in std::fs::read_dir(directory).into_iter().flatten().flatten() {
        let path = entry.path();
        let name = path
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or_default()
            .to_string();
        let ticket = name
            .strip_suffix(".started")
            .or_else(|| name.strip_suffix(".running"));
        if let Some(ticket) = ticket.filter(|t| t.ends_with(".ticket")) {
            if !directory.join(ticket).exists() {
                let _removed = std::fs::remove_file(&path);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn read(text: &str) -> Option<TicketFile> {
        from_object("1.ticket", &json::parse_object(text)?, false, None)
    }

    #[test]
    fn keys_read_as_python_reads_them() {
        let t = read(r#"{"pid": 5, "worktree": "/w", "enqueued": 1.5, "requested": null, "slots": 2, "repo": "o/r", "ages": true}"#).unwrap();
        assert_eq!(
            (t.requested, t.legacy, t.ages, t.decider),
            (None, false, true, false)
        );
        let t = read(r#"{"pid": 5, "worktree": "/w", "enqueued": 1.5, "limit": 2}"#).unwrap();
        assert_eq!((t.requested, t.legacy, t.repo), (Some(2), true, None));
        let t = read(
            r#"{"pid": "5", "worktree": "/w", "enqueued": 1, "exclusive": 1, "decider": true}"#,
        )
        .unwrap();
        assert!(t.exclusive && t.decider);
        assert_eq!(read(r#"{"worktree": "/w", "enqueued": 1}"#), None);
        let t =
            read(r#"{"pid": 5, "worktree": "/w", "enqueued": 1, "repo": "o/r", "kind": "lean"}"#)
                .unwrap();
        assert_eq!((t.kind.as_deref(), t.priority), (Some("lean"), None));
        let t = read(r#"{"pid": 5, "worktree": "/w", "enqueued": 1, "repo": "o/r", "kind": "", "priority": "bug:#1"}"#).unwrap();
        assert_eq!((t.kind, t.priority.as_deref()), (None, Some("bug:#1")));
    }

    #[test]
    fn a_kind_ticket_drops_its_priority() {
        let t = read(r#"{"pid": 5, "worktree": "/w", "enqueued": 1, "repo": "o/r", "kind": "lean", "priority": "bug:#1"}"#).unwrap();
        assert_eq!((t.kind.as_deref(), t.priority), (Some("lean"), None));
    }
}
