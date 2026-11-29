//! Counterpart of fieldAdmin/NoteSchema on the vault boundary.
use super::*;
use regex::{Regex, RegexSet};
use std::sync::LazyLock;

static IDENTITY: LazyLock<RegexSet> = LazyLock::new(|| {
    RegexSet::new([
        r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+",
        r"[A-Za-z][A-Za-z0-9+.\-]*://",
        r"(?i)\b[A-Za-z0-9-]+\.(?:com|net|org|edu|gov|io|co|us|uk|info|biz)\b",
        r"(?:\+[0-9]{1,3}[\s.-]?)?(?:\([0-9]{3}\)|\b[0-9]{3})[\s.-]?[0-9]{3}[\s.-]?[0-9]{4}\b",
        r"[0-9]{5,}",
        r"[[\p{L}\p{M}]&&[^\x00-\x7f]]",
    ])
    .expect("known note patterns")
});
static LETTERS_AND_DOTS: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"[A-Za-z.]+").expect("literal token rules"));
static INITIALS: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?:[A-Za-z]\.){2,}").expect("literal initials rule"));

pub(super) fn validate(text: &str) -> Result<()> {
    label(text, 200)?;
    if IDENTITY.is_match(text)
        || LETTERS_AND_DOTS.find_iter(text).any(|m| {
            let token = m.as_str();
            INITIALS.is_match(token)
                && !["a.m.", "p.m.", "e.g.", "i.e.", "etc.", "u.s.", "no."]
                    .iter()
                    .any(|common| token.eq_ignore_ascii_case(common))
        })
    {
        return Err(invalid("The blackout note contains identifying text. Use a facility description without personal details."));
    }
    Ok(())
}
