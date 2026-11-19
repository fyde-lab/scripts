//! Tells whether a scraper script drives the embedded browser
//! (`fyde.browser`), so `check` can hold each manifest's `uses_browser` to
//! what its `script.lua` actually does.
//!
//! A script drives it either directly (`fyde.browser:open(...)`) or through
//! one of the `fyde.helpers` built on it (`helpers.open_and_wait`, ...),
//! which [`browser_helpers`] finds in the sdk's own `helpers.lua`. Comments
//! and string literals never count: a header comment saying a site was once
//! scraped through `fyde.browser` doesn't make the script use it.

use std::collections::BTreeSet;

/// The names of the `fyde.helpers` functions that drive the browser: every
/// top-level `local function` of `helpers_lua` (the sdk's `helpers.lua`)
/// whose body mentions `fyde.browser`, or calls another such function.
pub fn browser_helpers(helpers_lua: &str) -> BTreeSet<String> {
    let code = strip_comments_and_strings(helpers_lua);
    let functions = local_functions(&code);

    let mut browser: BTreeSet<String> = BTreeSet::new();
    loop {
        let before = browser.len();
        for (name, body) in &functions {
            if !browser.contains(name)
                && (contains_path(body, "fyde.browser")
                    || browser.iter().any(|helper| contains_path(body, helper)))
            {
                browser.insert(name.clone());
            }
        }
        if browser.len() == before {
            return browser;
        }
    }
}

/// Whether `script` drives the browser: it refers to `fyde.browser`, or to
/// one of `browser_helpers` through `helpers.<name>` (how scripts alias
/// them, e.g. `local open_and_wait = helpers.open_and_wait`).
pub fn uses_browser(script: &str, browser_helpers: &BTreeSet<String>) -> bool {
    let code = strip_comments_and_strings(script);
    contains_path(&code, "fyde.browser")
        || browser_helpers
            .iter()
            .any(|helper| contains_path(&code, &format!("helpers.{helper}")))
}

/// Splits `code` (already stripped of comments and strings) into its
/// top-level `local function <name>` definitions (starting a line), each
/// with its body: up to its closing `end` at the start of a line, or the
/// next definition.
fn local_functions(code: &str) -> Vec<(String, &str)> {
    const KEYWORD: &str = "local function ";

    let starts: Vec<usize> = code
        .match_indices(KEYWORD)
        .map(|(start, _)| start)
        .filter(|&start| start == 0 || code.as_bytes()[start - 1] == b'\n')
        .collect();

    starts
        .iter()
        .enumerate()
        .filter_map(|(index, &start)| {
            let next = starts.get(index + 1).copied().unwrap_or(code.len());
            let definition = &code[start + KEYWORD.len()..next];
            let definition =
                match definition
                    .match_indices("\nend")
                    .map(|(end, _)| end)
                    .find(|&end| {
                        definition
                            .as_bytes()
                            .get(end + "\nend".len())
                            .is_none_or(|&byte| !is_identifier_byte(byte))
                    }) {
                    Some(end) => &definition[..end],
                    None => definition,
                };
            let name_len = definition
                .bytes()
                .take_while(|&byte| is_identifier_byte(byte))
                .count();
            (name_len > 0).then(|| (definition[..name_len].to_string(), &definition[name_len..]))
        })
        .collect()
}

/// Whether `code` contains `path` (e.g. `fyde.browser`) as a whole name:
/// not preceded by an identifier character or `.` (so `myfyde.browser` and
/// `x.fyde.browser` don't count), nor followed by an identifier character
/// (so `fyde.browsers` doesn't).
fn contains_path(code: &str, path: &str) -> bool {
    let bytes = code.as_bytes();
    code.match_indices(path).any(|(start, _)| {
        let end = start + path.len();
        let before_ok = start == 0 || {
            let before = bytes[start - 1];
            !is_identifier_byte(before) && before != b'.'
        };
        let after_ok = end == bytes.len() || !is_identifier_byte(bytes[end]);
        before_ok && after_ok
    })
}

fn is_identifier_byte(byte: u8) -> bool {
    byte.is_ascii_alphanumeric() || byte == b'_'
}

/// `source` with every Lua comment removed and every string literal
/// replaced by `""`, keeping line breaks so the result still reads line by
/// line. Handles `--` line comments, `--[[ ]]`/`--[==[ ]==]` long comments,
/// `'`/`"` strings with backslash escapes, and `[[ ]]`/`[==[ ]==]` long
/// strings. An unterminated comment or string runs to the end of `source`
/// (the Lua sandbox `check` loads it in reports that case itself).
fn strip_comments_and_strings(source: &str) -> String {
    let bytes = source.as_bytes();
    let mut code = Vec::with_capacity(bytes.len());
    let mut i = 0;

    while i < bytes.len() {
        match bytes[i] {
            b'-' if bytes.get(i + 1) == Some(&b'-') => {
                i += 2;
                if let Some(level) = long_bracket_level(bytes, i) {
                    i = skip_long_bracket(bytes, i, level, &mut code);
                } else {
                    while i < bytes.len() && bytes[i] != b'\n' {
                        i += 1;
                    }
                }
            }
            b'[' if long_bracket_level(bytes, i).is_some() => {
                let level = long_bracket_level(bytes, i).unwrap_or_default();
                code.extend_from_slice(b"\"\"");
                i = skip_long_bracket(bytes, i, level, &mut code);
            }
            quote @ (b'"' | b'\'') => {
                code.extend_from_slice(b"\"\"");
                i += 1;
                while i < bytes.len() && bytes[i] != quote && bytes[i] != b'\n' {
                    i += if bytes[i] == b'\\' { 2 } else { 1 };
                }
                i += 1;
            }
            byte => {
                code.push(byte);
                i += 1;
            }
        }
    }

    // Only whole ASCII delimiters and what lies between them are dropped,
    // so every multi-byte character left is intact.
    String::from_utf8_lossy(&code).into_owned()
}

/// If a long bracket (`[[`, `[=[`, `[==[`, ...) opens at `start`, its level
/// (how many `=`).
fn long_bracket_level(bytes: &[u8], start: usize) -> Option<usize> {
    if bytes.get(start) != Some(&b'[') {
        return None;
    }
    let level = bytes[start + 1..]
        .iter()
        .take_while(|&&byte| byte == b'=')
        .count();
    (bytes.get(start + 1 + level) == Some(&b'[')).then_some(level)
}

/// Skips the long bracket of `level` opening at `start`, up to and
/// including its matching close (`]]`, `]=]`, ...), pushing the line breaks
/// it spans onto `code`. Returns where the skipped text ends.
fn skip_long_bracket(bytes: &[u8], start: usize, level: usize, code: &mut Vec<u8>) -> usize {
    let mut close = Vec::with_capacity(level + 2);
    close.push(b']');
    close.extend(std::iter::repeat_n(b'=', level));
    close.push(b']');

    let mut i = start + level + 2;
    while i < bytes.len() {
        if bytes[i..].starts_with(&close) {
            return i + close.len();
        }
        if bytes[i] == b'\n' {
            code.push(b'\n');
        }
        i += 1;
    }
    i
}

#[cfg(test)]
mod tests {
    use super::*;

    fn helpers(names: &[&str]) -> BTreeSet<String> {
        names.iter().map(|name| name.to_string()).collect()
    }

    #[test]
    fn a_direct_call_uses_the_browser() {
        let script = "return { run = function() fyde.browser:open(\"https://a.fr\") end }";

        assert!(uses_browser(script, &helpers(&[])));
    }

    #[test]
    fn a_browser_helper_alias_uses_the_browser() {
        let script = "local open_and_wait = helpers.open_and_wait\nreturn {}";

        assert!(uses_browser(script, &helpers(&["open_and_wait"])));
    }

    #[test]
    fn other_helpers_dont_use_the_browser() {
        let script = "local save_pdf = helpers.save_pdf\nlocal presents = helpers.presents\n";

        assert!(!uses_browser(script, &helpers(&["present"])));
    }

    #[test]
    fn comments_dont_use_the_browser() {
        let script = "-- replacing an earlier `fyde.browser`-driven revision\n\
                      --[[ fyde.browser:open(url) ]]\n\
                      --[==[ helpers.open_and_wait ]] still a comment ]==]\n\
                      local x = 1 -- fyde.browser:click(\"#a\")\n\
                      return {}";

        assert!(!uses_browser(script, &helpers(&["open_and_wait"])));
    }

    #[test]
    fn strings_dont_use_the_browser() {
        let script = "local a = \"fyde.browser\"\n\
                      local b = 'it\\'s fyde.browser'\n\
                      local c = [[helpers.open_and_wait]]\n\
                      local d = [=[ ]] fyde.browser ]=]\n\
                      return {}";

        assert!(!uses_browser(script, &helpers(&["open_and_wait"])));
    }

    #[test]
    fn code_after_a_comment_or_string_still_counts() {
        let script = "--[[ a comment ]] local s = \"--\" fyde.browser:open(s)";

        assert!(uses_browser(script, &helpers(&[])));
    }

    #[test]
    fn only_whole_names_count() {
        let script = "local x = myfyde.browser\nlocal y = fyde.browsers\nlocal z = a.fyde.browser";

        assert!(!uses_browser(script, &helpers(&[])));
    }

    #[test]
    fn finds_the_helpers_driving_the_browser_directly_or_through_another() {
        let helpers_lua = "-- fyde.browser in a comment\n\
                           local function trim(s)\n  return s\nend\n\
                           local function sleep(ms)\n  fyde.browser:wait_for(\"#x\", ms)\nend\n\
                           local function wait(ms)\n  sleep(ms)\nend\n\
                           local function asleep(ms)\n  return ms\nend\n\
                           return { trim = trim, sleep = sleep, wait = wait, asleep = asleep }";

        assert_eq!(browser_helpers(helpers_lua), helpers(&["sleep", "wait"]));
    }

    /// Pins the helpers found in the sdk this crate is built against, so a
    /// new browser helper (or a change in how they're written) shows up
    /// here rather than as a manifest silently passing `check`.
    #[test]
    fn finds_the_sdks_browser_helpers() {
        assert_eq!(
            browser_helpers(fyde_sdk::SCRAPER_HELPERS_LUA),
            helpers(&[
                "browser_save",
                "click_first",
                "fill_first",
                "open_and_wait",
                "page_html",
                "page_text",
                "present",
                "sleep",
                "wait_state",
            ])
        );
    }
}
