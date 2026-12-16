//! Monterrey Desktop's core: the local library (EPUB, PDF, CBZ, CBR), and the local
//! API that lets the web reader (`web/`) run against it as if it were the server.

pub mod api;
mod archive;
mod cache;
mod catalog;
pub mod comic;
mod comic_dates;
pub mod comic_names;
mod comic_sources;
pub mod discovery;
pub mod epub;
pub mod google_fonts;
mod gutenberg;
mod gutenberg_cover;
pub mod images;
pub mod manga;
pub mod model;
mod mounts;
mod notes;
mod opds;
pub mod open;
pub mod pdf;
pub mod profile;
pub mod quotes;
mod rar;
pub mod remote;
pub mod server;
pub mod store;
pub mod upscale;
pub mod util;

pub use api::{Core, Request, Response};
pub use server::{MemorySecrets, Secrets};
pub use store::Store;
