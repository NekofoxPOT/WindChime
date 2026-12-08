//! Cross-platform deterministic natural + Chinese Pinyin `sort_key` generator (doc/05 §3.3).
//!
//! Compiles any display string into a UTF-8 key that SQLite `ORDER BY` can sort directly
//! via B-Tree indexes with identical results on Android, Windows, and Linux (zero OS locale dependency):
//!
//! 4-tier category ordering:
//! - Tier `'0'`: punctuation / symbols
//! - Tier `'1'`: natural numeric chunks (`"Track 2" < "Track 10" < "Track 100"`)
//! - Tier `'2'`: ASCII Latin letters (case-insensitive)
//! - Tier `'3'`: CJK ideographs (mapped via pure-Rust toneless Pinyin + codepoint tiebreaker)
//!   and other non-ASCII scripts

use pinyin::ToPinyin;

/// Generates a deterministic, SQLite B-Tree-sortable key for natural + Pinyin ordering.
pub fn compute_sort_key(input: &str) -> String {
    let trimmed = input.trim();
    if trimmed.is_empty() {
        return String::new();
    }

    let mut out = String::with_capacity(trimmed.len() * 2);
    let chars: Vec<char> = trimmed.chars().collect();
    let mut i = 0;

    while i < chars.len() {
        let ch = chars[i];

        if ch.is_whitespace() {
            // Collapse whitespace into a mild separator inside tier 0
            out.push('0');
            out.push(' ');
            while i < chars.len() && chars[i].is_whitespace() {
                i += 1;
            }
            continue;
        }

        if ch.is_ascii_digit() {
            let start = i;
            while i < chars.len() && chars[i].is_ascii_digit() {
                i += 1;
            }
            let raw_digits: String = chars[start..i].iter().collect();
            let stripped = raw_digits.trim_start_matches('0');
            let canonical = if stripped.is_empty() { "0" } else { stripped };
            // Natural number ruler: tier '1' + 4-digit length prefix + canonical digits
            // Guarantees "2" ("100012") < "10" ("1000210") < "100" ("10003100") without u64 overflow.
            let len = canonical.len().min(9999);
            use std::fmt::Write;
            let _ = write!(&mut out, "1{len:04}{canonical}");
            continue;
        }

        if ch.is_ascii_alphabetic() {
            out.push('2');
            out.push(ch.to_ascii_lowercase());
            i += 1;
            continue;
        }

        if ch.is_ascii_punctuation() || ch.is_ascii() {
            out.push('0');
            out.push(ch);
            i += 1;
            continue;
        }

        // Non-ASCII characters (CJK Hanzi via Pinyin, Kana, Hangul, accented Latin, etc.)
        if let Some(py) = ch.to_pinyin() {
            out.push('3');
            out.push_str(py.plain());
            // Tiebreaker on Unicode scalar so homophones still have stable deterministic order
            use std::fmt::Write;
            let _ = write!(&mut out, "\x1f{:06x}", ch as u32);
        } else {
            out.push('3');
            for lower in ch.to_lowercase() {
                out.push(lower);
            }
        }
        i += 1;
    }

    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn natural_numbers_sort_numerically_not_lexicographically() {
        let mut titles = ["Track 100", "Track 2", "Track 10", "Track 01", "Track 1"];
        titles.sort_by_key(|t| compute_sort_key(t));
        assert!(titles[0..2].contains(&"Track 1"));
        assert_eq!(titles[2], "Track 2");
        assert_eq!(titles[3], "Track 10");
        assert_eq!(titles[4], "Track 100");
    }

    #[test]
    fn four_tier_ordering_places_symbols_digits_latin_then_chinese_pinyin() {
        let mut items = ["周杰伦", "啊", "beta", "Alpha", "10首歌", "2首歌", "#Intro"];
        items.sort_by_key(|s| compute_sort_key(s));
        assert_eq!(
            items,
            ["#Intro", "2首歌", "10首歌", "Alpha", "beta", "啊", "周杰伦"]
        );
    }

    #[test]
    fn chinese_pinyin_order_is_consistent_and_case_insensitive_for_english() {
        assert!(compute_sort_key("安和桥") < compute_sort_key("晴天"));
        assert!(compute_sort_key("晴天") < compute_sort_key("夜曲"));
        assert_eq!(compute_sort_key("Sakura"), compute_sort_key("sakura"));
    }
}
