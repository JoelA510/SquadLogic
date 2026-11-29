//! Recheck the two registration records before a reviewed roster changes enrollment.
//! Match the default mutual rule in packages/core/src/buddyLinking.js, including the
//! registration-ID precedence, namesake reciprocity and exact two-person code group.
use super::{registrations, Result};
use icu_normalizer::DecomposingNormalizer;
use rusqlite::Connection;
use serde_json::Value;
use std::collections::{HashMap, HashSet};

fn name_part(text: &str) -> String {
    DecomposingNormalizer::new_nfd()
        .normalize(text)
        .to_lowercase()
        .chars()
        .filter(char::is_ascii_lowercase)
        .collect()
}

fn name_keys(request: &str) -> Vec<String> {
    if request
        .chars()
        .any(|c| c.is_ascii_digit() || "&;/+\n".contains(c))
        || request
            .split(|c: char| !c.is_ascii_alphanumeric() && c != '_')
            .any(|s| s.eq_ignore_ascii_case("and"))
    {
        return Vec::new();
    }
    if let Some((last, first)) = request.split_once(',') {
        let (last, first) = (name_part(last), name_part(first));
        return if !last.is_empty() && !first.is_empty() && request.matches(',').count() == 1 {
            vec![format!("{first}|{last}")]
        } else {
            Vec::new()
        };
    }
    let words: Vec<_> = request
        .split_whitespace()
        .map(name_part)
        .filter(|w| !w.is_empty())
        .collect();
    (1..words.len())
        .map(|i| format!("{}|{}", words[..i].concat(), words[i..].concat()))
        .collect()
}

fn field<'a>(row: &'a Value, name: &str) -> &'a str {
    row[name].as_str().unwrap_or("").trim()
}

pub(super) struct Pairs {
    direct: HashMap<String, String>,
    code: HashMap<String, String>,
}

impl Pairs {
    pub(super) fn read(db: &Connection, season: &str) -> Result<Self> {
        let rows = registrations::read(db, season)?;
        let mut seats=db.prepare("SELECT m.player_id FROM local_team_members m JOIN local_players p ON p.id=m.player_id WHERE p.season_id=?")?;
        let held: HashSet<String> = seats
            .query_map([season], |r| r.get(0))?
            .collect::<rusqlite::Result<_>>()?;
        let mut by_key: HashMap<String, Vec<&Value>> = HashMap::new();
        let mut by_name: HashMap<String, Vec<&Value>> = HashMap::new();
        let mut by_code: HashMap<String, Vec<&Value>> = HashMap::new();
        for row in &rows {
            let key = field(row, "external_registration_id").to_lowercase();
            if !key.is_empty() {
                by_key.entry(key).or_default().push(row);
            }
            let code = field(row, "mutual_buddy_code").to_lowercase();
            if !code.is_empty() {
                by_code.entry(code).or_default().push(row);
            }
            let last = name_part(field(row, "last_name"));
            for first in [
                name_part(field(row, "first_name")),
                name_part(field(row, "preferred_name")),
            ]
            .into_iter()
            .collect::<HashSet<_>>()
            {
                if !first.is_empty() && !last.is_empty() {
                    by_name
                        .entry(format!("{first}|{last}"))
                        .or_default()
                        .push(row);
                }
            }
        }
        let in_program = |r: &Value| {
            !r["division_id"].is_null()
                && (!matches!(field(r, "status"), "pending" | "inactive")
                    || held.contains(field(r, "id")))
        };
        let mut matches = HashMap::<&str, HashSet<&str>>::new();
        for row in rows.iter().filter(|r| in_program(r)) {
            let text = field(row, "buddy_request");
            if text.is_empty() {
                continue;
            }
            let candidates = if let Some(records) = by_key.get(&text.to_lowercase()) {
                records.clone()
            } else {
                name_keys(text)
                    .iter()
                    .filter_map(|k| by_name.get(k))
                    .flatten()
                    .copied()
                    .collect()
            };
            matches.insert(
                field(row, "id"),
                candidates
                    .into_iter()
                    .filter(|p| in_program(p) && p["division_id"] == row["division_id"])
                    .map(|p| field(p, "id"))
                    .collect(),
            );
        }
        let mut direct = HashMap::new();
        for (from, candidates) in &matches {
            let mut named = candidates.iter().copied().filter(|id| {
                id != from
                    && (candidates.len() == 1
                        || matches.get(id).is_some_and(|back| {
                            let mut others =
                                back.iter().copied().filter(|candidate| candidate != id);
                            others.next() == Some(*from) && others.next().is_none()
                        }))
            });
            if let Some(target) = named.next().filter(|_| named.next().is_none()) {
                direct.insert(from.to_string(), target.to_string());
            }
        }
        let mut code = HashMap::new();
        for group in by_code.values() {
            if let [a, b] = group.as_slice() {
                if in_program(a) && in_program(b) && a["division_id"] == b["division_id"] {
                    code.insert(field(a, "id").to_owned(), field(b, "id").to_owned());
                    code.insert(field(b, "id").to_owned(), field(a, "id").to_owned());
                }
            }
        }
        Ok(Self { direct, code })
    }

    fn buddy(&self, id: &str) -> Option<&str> {
        self.direct
            .get(id)
            .filter(|p| self.direct.get(*p).is_some_and(|other| other == id))
            .or_else(|| self.code.get(id))
            .map(String::as_str)
    }
    pub(super) fn mutual(&self, a: &str, b: &str) -> bool {
        self.buddy(a) == Some(b) && self.buddy(b) == Some(a)
    }
}
