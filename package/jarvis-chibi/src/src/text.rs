// SPDX-License-Identifier: Apache-2.0 (br2-jarvis; see NOTICE)
//! What is read aloud: Markdown marks and pictographs dropped, sentences, and pieces short enough that the first
//! sound comes soon. A port of the text code (ChibiText) of an Android voice assistant based on Jarvis; see NOTICE.
use unicode_normalization::UnicodeNormalization;

use crate::frontend::{finished, sentences as split};

pub fn nfkc(s: &str) -> String {
    s.nfkc().collect::<String>().trim().to_string()
}

fn pictograph(c: char) -> bool {
    let c = c as u32;
    c >= 0x1F000 && !(0x20000..0x40000).contains(&c) // CJK extensions are letters
        || (0x2600..=0x27BF).contains(&c)
        || (0x2B00..=0x2BFF).contains(&c)
        || (0xFE00..=0xFE0F).contains(&c)
        || c == 0x200D
}

/// A list mark at the start of a line ("- ", "+ ", "1. ") is not read.
fn without_list_mark(line: &str) -> &str {
    let t = line.trim_start();
    let digits = t.trim_start_matches(|c: char| c.is_ascii_digit());
    let rest = if digits.len() < t.len() { digits.strip_prefix('.') } else { t.strip_prefix(['-', '+', '*']) };
    match rest {
        Some(r) if r.starts_with(char::is_whitespace) => r.trim_start(),
        _ => line,
    }
}

fn clean(text: &str) -> String {
    let lines: Vec<String> = text
        .lines()
        .map(|l| without_list_mark(l).chars().filter(|c| !"*_`#>|~".contains(*c) && !pictograph(*c)).collect())
        .collect();
    lines.join("\n")
}

pub fn sentences(text: &str) -> Vec<String> {
    let t = nfkc(&clean(text));
    if t.is_empty() { Vec::new() } else { split(&finished(&t)) }
}

/// Kana with nonkiTTS's accent marks (a wake word's し]んくれっと), which Jarvis may send as text.
fn accent_kana(s: &str) -> bool {
    s.contains(['[', ']', '#'])
        && s.chars().all(|c| ('\u{3041}'..='\u{30FF}').contains(&c) || "[]#°_?!.~、。 \u{3000}".contains(c))
}

/// Accent kana -> chibi-yomi's reading (' after the mora where the pitch falls, / between phrases, _ a pause).
pub fn reading(text: &str) -> Option<String> {
    let t = text.trim();
    accent_kana(t).then(|| {
        let r: String = t
            .chars()
            .filter_map(|c| match c {
                ']' => Some('\''),
                '#' => Some('/'),
                '_' | '、' => Some('_'),
                '[' | '°' | '~' | '?' | '!' | '.' | '。' | ' ' | '\u{3000}' => None,
                c => Some(c),
            })
            .collect();
        r.trim_matches(['_', '/']).to_string()
    })
}

const SPLIT_FROM: usize = 16;
const MIN_HEAD: usize = 4;
/// A later piece may be this many times as long as the one before it, which plays while it is made.
const GROWTH: usize = 2;

/// A sentence cut at its commas: a short first piece, then longer ones. Short sentences stay whole.
pub fn first_pieces(sentence: &str) -> Vec<String> {
    let len = |s: &str| s.chars().count();
    let raw: Vec<&str> = sentence.split_inclusive(['、', ',']).collect();
    if len(sentence) < SPLIT_FROM || raw.len() < 2 {
        return vec![sentence.to_string()];
    }
    let mut out: Vec<String> = Vec::new();
    let mut cur = String::new();
    let mut before = '\0';
    for p in raw {
        // 1,000 is one number.
        let number = before == ',' && p.starts_with(|c: char| c.is_ascii_digit());
        let joins = match out.last() {
            None => len(&cur) < MIN_HEAD,
            Some(last) => len(&cur) + len(p) <= len(last) * GROWTH,
        };
        if !(cur.is_empty() || number || joins) {
            out.push(std::mem::take(&mut cur));
        }
        cur.push_str(p);
        before = p.chars().last().unwrap_or('\0');
    }
    out.push(cur);
    out.into_iter().map(|s| s.trim().to_string()).filter(|s| !s.is_empty()).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cleans() {
        assert_eq!(sentences("**重要**: 今日は晴れ☀️です。\n- 一つ目\n1. 二つ目"), vec!["重要: 今日は晴れです。", "一つ目", "二つ目。"]);
        assert_eq!(sentences("1.5倍です"), vec!["1.5倍です。"]);
        assert!(sentences(" 😀 ").is_empty());
        assert_eq!(sentences("𠮷野家"), vec!["𠮷野家。"]);
        assert_eq!(sentences("ﾃｽﾄ１２"), vec!["テスト12。"]);
    }

    #[test]
    fn accents() {
        assert_eq!(reading("し]んくれっと").as_deref(), Some("し'んくれっと"));
        assert_eq!(reading("しんくれっと"), None);
        assert_eq!(reading("[1]です"), None);
    }

    #[test]
    fn pieces() {
        assert_eq!(first_pieces("はい、そうです。"), vec!["はい、そうです。"]);
        let s = "明日の天気は、午前中は晴れますが、午後からは雲が広がり、夜には雨が降るでしょう。";
        let p = first_pieces(s);
        assert_eq!(p[0], "明日の天気は、");
        assert_eq!(p.concat(), s);
        let n = "この商品の値段は全部で1,234,567円になります。";
        assert_eq!(first_pieces(n), vec![n]);
    }
}
