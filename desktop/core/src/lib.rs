//! Monterrey Desktop's core: the local library (EPUB, PDF, CBZ, CBR), and the local
//! API that lets the web reader (`web/`) run against it as if it were the server.

pub mod api;
mod archive;
mod browse;
mod browser_sign_in;
mod cache;
mod calibre;
mod catalog;
pub mod comic;
mod comic_dates;
pub mod comic_names;
mod comic_sources;
mod convert;
pub mod dictionary;
pub mod discovery;
pub mod epub;
pub mod free_comics;
pub mod google_fonts;
mod gutenberg;
mod gutenberg_cover;
pub mod images;
mod koreader;
pub mod manga;
pub mod model;
mod mounts;
mod notes;
mod opds;
pub mod open;
pub mod pdf;
mod personal_api;
mod private;
pub mod profile;
pub mod quotes;
mod rar;
pub mod remote;
mod series;
pub mod server;
mod storage;
pub mod store;
mod textbook;
pub mod upscale;
pub mod util;
mod words;

pub use api::{Core, Request, Response};
pub use server::{MemorySecrets, Secrets};
pub use store::Store;
