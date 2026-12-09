//! Monterrey Desktop's core: the local library (EPUB, PDF, CBZ, CBR), and the local
//! API that lets the web reader (`web/`) run against it as if it were the server.

pub mod api;
mod archive;
mod cache;
mod catalog;
pub mod comic;
pub mod comic_names;
mod comic_dates;
mod comic_sources;
pub mod discovery;
pub mod epub;
pub mod google_fonts;
mod gutenberg;
mod gutenberg_cover;
pub mod manga;
pub mod images;
pub mod model;
mod notes;
mod mounts;
pub mod open;
mod opds;
pub mod pdf;
pub mod profile;
pub mod quotes;
mod rar;
pub mod remote;
pub mod server;
pub mod store;
pub mod util;
pub mod upscale;

pub use api::{Core, Request, Response};
pub use server::{MemorySecrets, Secrets};
pub use store::Store;
