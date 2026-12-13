//! The boundary: turns tickets as the files hold them into `decide::Ticket`, and reads the
//! line format of the parity check (parity/parity.py).

use crate::decide::{self, TICKS_PER_SECOND};

/// A ticket as check_pr_queue_tickets.read_ticket gives it.
#[derive(Clone, Debug, PartialEq)]
pub struct Record {
    pub exclusive: bool,
    pub started: bool,
    pub repo: Option<String>,
    pub kind: Option<String>,
    pub requested: Option<i64>,
    pub priority: Option<String>,
    pub ages: bool,
    pub enqueued: f64,
    /// Passed over as `skip` of the Python rule: never chosen. Only a ticket that writes a
    /// repository can be chosen, so only such a ticket is changed.
    pub skipped: bool,
}

/// Seconds to ticks, rounding down. Exact for every time at or after 2^30 seconds, where a double
/// is a multiple of 2^-22; the difference of two such times near AGED_SECONDS is exact in Python
/// too (Sterbenz), so the aging test gives the same answer.
pub fn ticks(seconds: f64) -> u64 {
    (seconds * TICKS_PER_SECOND as f64).floor() as u64
}

/// A limit below zero compares as zero does in every test the rule makes.
fn slots(raw: i64) -> usize {
    usize::try_from(raw).unwrap_or(0)
}

pub fn tickets(records: &[Record]) -> Vec<decide::Ticket> {
    let mut names: Vec<&str> = Vec::new();
    let mut kinds: Vec<&str> = Vec::new();
    records
        .iter()
        .map(|record| decide::Ticket {
            exclusive: record.exclusive,
            started: record.started,
            repo: record.repo.as_deref().map(|name| number(&mut names, name)),
            kind: record.kind.as_deref().map(|name| number(&mut kinds, name)),
            // A limit of zero keeps the ticket out of the candidates and changes nothing else.
            requested: if record.skipped && record.repo.is_some() {
                Some(0)
            } else {
                record.requested.map(slots)
            },
            priority: record
                .priority
                .as_deref()
                .is_some_and(|reason| !reason.is_empty()),
            ages: record.ages,
            enqueued: ticks(record.enqueued),
        })
        .collect()
}

fn number<'a>(known: &mut Vec<&'a str>, name: &'a str) -> usize {
    known.iter().position(|k| *k == name).unwrap_or_else(|| {
        known.push(name);
        known.len() - 1
    })
}

/// `may_start` for every ticket of the queue; `last_priority` is the class of the last start.
pub fn decide_all(
    records: &[Record],
    machine: i64,
    now: Option<f64>,
    last_priority: bool,
) -> Vec<bool> {
    let tickets = tickets(records);
    let now = now.map(ticks);
    (0..tickets.len())
        .map(|index| decide::may_start(&tickets, index, slots(machine), now, last_priority))
        .collect()
}

/// One case per line: `machine now last_priority count` and then nine fields per ticket, `exclusive started
/// repo kind requested priority ages enqueued skipped`. `-` is None, and a string is `x` and its UTF-8 in hex.
pub fn parse_case(line: &str) -> Result<(Vec<Record>, i64, Option<f64>, bool), String> {
    let mut fields = line.split_whitespace();
    let mut next = || fields.next().ok_or_else(|| format!("short line: {line}"));
    let machine = int(next()?)?;
    let now = optional(next()?, float)?;
    let last_priority = flag(next()?)?;
    let count = usize::try_from(int(next()?)?).map_err(|e| e.to_string())?;
    let mut records = Vec::with_capacity(count);
    for _ in 0..count {
        records.push(Record {
            exclusive: flag(next()?)?,
            started: flag(next()?)?,
            repo: optional(next()?, text)?,
            kind: optional(next()?, text)?,
            requested: optional(next()?, int)?,
            priority: optional(next()?, text)?,
            ages: flag(next()?)?,
            enqueued: float(next()?)?,
            skipped: flag(next()?)?,
        });
    }
    Ok((records, machine, now, last_priority))
}

fn optional<T>(raw: &str, parse: fn(&str) -> Result<T, String>) -> Result<Option<T>, String> {
    if raw == "-" {
        Ok(None)
    } else {
        parse(raw).map(Some)
    }
}

fn int(raw: &str) -> Result<i64, String> {
    raw.parse().map_err(|_| format!("not an integer: {raw}"))
}

fn float(raw: &str) -> Result<f64, String> {
    raw.parse().map_err(|_| format!("not a number: {raw}"))
}

fn flag(raw: &str) -> Result<bool, String> {
    match raw {
        "0" => Ok(false),
        "1" => Ok(true),
        _ => Err(format!("not 0 or 1: {raw}")),
    }
}

fn text(raw: &str) -> Result<String, String> {
    let hex = raw
        .strip_prefix('x')
        .ok_or_else(|| format!("not a string: {raw}"))?;
    let bytes = (0..hex.len())
        .step_by(2)
        .map(|at| {
            hex.get(at..at + 2)
                .and_then(|pair| u8::from_str_radix(pair, 16).ok())
        })
        .collect::<Option<Vec<u8>>>()
        .ok_or_else(|| format!("bad hex: {raw}"))?;
    String::from_utf8(bytes).map_err(|e| e.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ticks_are_exact_for_present_times() {
        let enqueued = 1_796_559_621.586_587_f64;
        let now = enqueued + 3600.0;
        assert_eq!(ticks(now) - ticks(enqueued), decide::AGED_TICKS);
        assert_eq!(ticks(now) as f64 / TICKS_PER_SECOND as f64, now);
    }

    #[test]
    fn a_case_line_reads_back() {
        let (records, machine, now, last) =
            parse_case("3 - 1 1 0 1 x6f2f61 x6c65616e -2 x 1 1796559621.5 0").unwrap();
        assert_eq!((machine, now, last), (3, None, true));
        assert_eq!(records[0].repo.as_deref(), Some("o/a"));
        assert_eq!(records[0].kind.as_deref(), Some("lean"));
        assert_eq!(tickets(&records)[0].kind, Some(0));
        assert_eq!(records[0].priority.as_deref(), Some(""));
        assert_eq!(tickets(&records)[0].requested, Some(0));
        assert!(!tickets(&records)[0].priority);
    }
}
