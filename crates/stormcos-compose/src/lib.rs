//! stormcos-compose as a library — the edition/image-store/artifact pipeline,
//! reusable by stormcos_builder and other tooling. The `stormcos-compose`
//! binary is a thin CLI over these modules.

pub mod compose;
pub mod edition;
pub mod erofs;
pub mod imagestore;
pub mod imagevol;
pub mod packstore;
pub mod provision;
