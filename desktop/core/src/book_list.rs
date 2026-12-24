//! The library as a list for other programs (B17.9, B17.10): a CSV for spreadsheets, and the
//! same as JSON.

use serde_json::{Value, json};

use crate::api::{Core, Response};
use crate::browse::{Filters, Row, sort_rows};
use crate::personal_api::csv_text;
use crate::personal_api::day_of;

const COLUMNS: [&str; 16] = [
    "title",
    "authors",
    "series",
    "number",
    "year",
    "language",
    "publisher",
    "format",
    "pages",
    "status",
    "read",
    "tags",
    "collections",
    "added",
    "opened",
    "file",
];

impl Core {
    /// A listing's books, by the filters and order of `/api/books`.
    fn rows_of(&self, query: &str) -> Result<Vec<Row>, Response> {
        let filters = Filters::read(query)?;
        let mut rows = self.listing(&filters)?;
        sort_rows(&mut rows, filters.get("sort"));
        Ok(rows)
    }

    fn list_rows(&self, rows: &[Row]) -> Vec<Value> {
        let overlays = self.store.overlays();
        let collections = self.store.collections();
        let day =
            |ms: Option<i64>| ms.filter(|ms| *ms > 0).and_then(day_of).map(|day| day.to_string()).unwrap_or_default();
        rows.iter()
            .map(|(b, st)| {
                let tags = overlays.get(&b.local_id).and_then(|o| o.value.as_ref()).map(|o| o.tags.clone());
                let within: Vec<&String> =
                    collections.iter().filter(|(_, books)| books.contains_key(&b.id)).map(|(name, _)| name).collect();
                let read = st.progress.as_ref().map_or(0.0, |p| p.total_progression);
                json!({
                    "title": b.title, "authors": b.authors, "series": b.series, "number": b.series_index, "year": b.year,
                    "language": b.language, "publisher": b.publisher, "format": b.kind.format(), "pages": b.page_count,
                    "status": st.status, "read": (read * 100.0).round(), "tags": tags.unwrap_or_default(),
                    "collections": within, "added": day(Some(b.added_at)), "opened": day(st.last_opened_at),
                    // A book on the server only has no file here.
                    "file": if b.remote { String::new() } else { b.path.display().to_string() },
                })
            })
            .collect()
    }

    /// The books of a listing as CSV. A list within a row is joined with semicolons.
    pub fn list_csv(&self, query: &str) -> Result<Vec<u8>, String> {
        let rows = self.rows_of(query).map_err(|_| "These books can’t be listed. Clear the filters and try again.")?;
        let mut out = csv::Writer::from_writer(Vec::new());
        out.write_record(COLUMNS).map_err(|e| e.to_string())?;
        for row in self.list_rows(&rows) {
            let text = |value: &Value| match value {
                Value::Null => String::new(),
                Value::String(text) => csv_text(text),
                Value::Array(list) => csv_text(&list.iter().filter_map(Value::as_str).collect::<Vec<_>>().join("; ")),
                Value::Number(n) => n.as_f64().map(|n| n.to_string()).unwrap_or_default(),
                other => other.to_string(),
            };
            out.write_record(COLUMNS.map(|column| text(&row[column]))).map_err(|e| e.to_string())?;
        }
        out.into_inner().map_err(|e| e.to_string())
    }

    pub fn list_json(&self, query: &str) -> Result<Vec<u8>, String> {
        let rows = self.rows_of(query).map_err(|_| "These books can’t be listed.")?;
        let mut out = serde_json::to_vec_pretty(&self.list_rows(&rows)).map_err(|e| e.to_string())?;
        out.push(b'\n');
        Ok(out)
    }

    /// How many books private shelves keep out of lists while they're locked.
    pub fn hidden_count(&self) -> usize {
        self.hidden_ids().len()
    }
}
