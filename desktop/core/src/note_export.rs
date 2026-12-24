//! Every note as Markdown, for `monterrey --export-notes` (B17.9): the same text as the Notes
//! page's export (web/src/reader/notes.ts), against the same cases in design/notes.json.

use chrono::{DateTime, Local};
use serde_json::{Value, json};

use crate::api::Core;

fn text(value: &Value) -> &str {
    value.as_str().unwrap_or_default()
}

fn list(value: &Value) -> &[Value] {
    value.as_array().map(Vec::as_slice).unwrap_or_default()
}

fn day(ms: &Value) -> String {
    let at = DateTime::from_timestamp_millis(ms.as_i64().unwrap_or(0)).unwrap_or_default();
    at.with_timezone(&Local).format("%Y-%m-%d").to_string()
}

/// The title of the last chapter that starts at or before a position.
fn chapter(contents: &Value, position: i64) -> &str {
    let holds =
        |c: &&Value| c["pages"].as_i64() > Some(0) && c["startPosition"].as_i64().is_some_and(|s| s <= position);
    list(contents).iter().rfind(holds).map(|c| text(&c["title"])).unwrap_or_default()
}

fn hashtags(tags: &Value) -> String {
    let tags: Vec<String> =
        list(tags).iter().map(|t| format!("#{}", text(t).split_whitespace().collect::<Vec<_>>().join("-"))).collect();
    if tags.is_empty() { String::new() } else { format!(" · {}", tags.join(" ")) }
}

/// The page a highlight is on: its own, or else the start of its file.
fn page_of(locator: &Value, book: &Value) -> i64 {
    let at = &locator["locations"];
    if let Some(position) = at["position"].as_i64() {
        return position;
    }
    if let Some(progression) = at["totalProgression"].as_f64() {
        return (progression * book["pageCount"].as_f64().unwrap_or(0.0)).round() as i64;
    }
    let file = |href: &Value| text(href).split('#').next().unwrap_or_default().to_owned();
    let own = file(&locator["href"]);
    let first = |c: &&Value| !own.is_empty() && c["pages"].as_i64() > Some(0) && file(&c["href"]) == own;
    list(&book["contents"]).iter().find(first).and_then(|c| c["startPosition"].as_i64()).unwrap_or(0)
}

/// One book of `GET /api/notes` as Markdown, or None when nothing in it can be shown.
/// `colors` has the reader's own names for highlight colours.
fn markdown(book: &Value, colors: &Value) -> Option<String> {
    let live = |list: &'_ Value| -> Vec<Value> {
        list.as_array().into_iter().flatten().filter(|r| r["value"]["deleted"] != true).cloned().collect()
    };
    let mut highlights: Vec<(i64, Value)> =
        live(&book["highlights"]).into_iter().map(|r| (page_of(&r["value"]["locator"], book), r)).collect();
    highlights.sort_by_key(|(page, _)| *page);
    let mut notes: Vec<Value> = live(&book["marks"])
        .into_iter()
        .filter(|r| r["value"]["kind"] == "pageNote" && !text(&r["value"]["locator"]["href"]).is_empty())
        .collect();
    // The newest first, and then the other way round, as the page does it.
    let made = |r: &Value| r["value"]["createdAt"].as_i64().or(r["updatedAt"].as_i64()).unwrap_or(0);
    notes.sort_by_key(|r| std::cmp::Reverse(made(r)));
    notes.sort_by_key(made);
    if highlights.is_empty() && notes.is_empty() {
        return None;
    }
    let mut out = format!("# {}\n", text(&book["title"]));
    let authors: Vec<&str> = list(&book["authors"]).iter().map(text).collect();
    if !authors.is_empty() {
        out += &format!("\n*{}*\n", authors.join(", "));
    }
    let mut last = None;
    for (page, record) in &highlights {
        let value = &record["value"];
        let title = chapter(&book["contents"], *page);
        if last != Some(title) {
            out += &format!("\n## {}\n", if title.is_empty() { "Notes" } else { title });
            last = Some(title);
        }
        out.push('\n');
        for line in text(&value["locator"]["text"]["highlight"]).trim().split('\n') {
            out += &format!("> {line}\n");
        }
        let note = text(&value["note"]).trim();
        if !note.is_empty() {
            out += &format!("\n{note}\n");
        }
        let color = value["color"].as_str().unwrap_or("paper");
        let color = colors[color].as_str().unwrap_or(color);
        out += &format!(
            "\n<sub>Page {page} · {color} · {}{}</sub>\n",
            day(&record["updatedAt"]),
            hashtags(&value["tags"])
        );
    }
    if !notes.is_empty() {
        out += "\n## Page notes\n";
    }
    for record in &notes {
        let value = &record["value"];
        let own = text(&value["locator"]["title"]).trim();
        let place = match value["locator"]["locations"]["position"].as_i64().filter(|p| *p > 0) {
            None => (if own.is_empty() { "Saved position" } else { own }).to_owned(),
            Some(position) => {
                let label = book["pageLabels"][position as usize - 1].as_str().map(str::to_owned);
                let title = Some(chapter(&book["contents"], position)).filter(|t| !t.is_empty()).unwrap_or(own);
                let page = format!("Page {}", label.unwrap_or_else(|| position.to_string()));
                if title.is_empty() { page } else { format!("{page} · {title}") }
            }
        };
        out += &format!(
            "\n{}\n\n<sub>{place} · {}{}</sub>\n",
            text(&value["note"]),
            day(&record["updatedAt"]),
            hashtags(&value["tags"])
        );
    }
    Some(out)
}

impl Core {
    /// Every book's notes in one Markdown text, and how many books have any.
    pub fn notes_markdown(&self) -> Result<(String, usize), String> {
        let notes = self.notes_of_all()?;
        let mut colors = json!({"paper": "Paper", "rose": "Rose", "sage": "Sage", "lavender": "Lavender"});
        let given = self.store.items().into_iter().find(|item| item.kind == "colors" && !item.deleted());
        if let (Some(all), Some(given)) =
            (colors.as_object_mut(), given.and_then(|g| g.value["names"].as_object().cloned()))
        {
            all.extend(given);
        }
        let books: Vec<String> = notes.iter().filter_map(|book| markdown(book, &colors)).collect();
        Ok((books.join("\n"), books.len()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn notes_are_written_as_the_page_writes_them() {
        let spec: Value = serde_json::from_str(include_str!("../../../design/notes.json")).unwrap();
        let books = spec["books"].as_array().unwrap();
        for (book, file) in books.iter().zip(spec["files"].as_array().unwrap()) {
            assert_eq!(markdown(book, &spec["colorNames"]).as_deref(), file["text"].as_str());
        }
        assert_eq!(markdown(&json!({"title": "Empty"}), &Value::Null), None);
    }
}
