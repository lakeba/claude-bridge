//! The engine of Claude Bridge for Linux and Windows. It reads and writes the same files as the
//! Mac app (Sources/BridgeCore) and speaks the same messages; see docs/GUIDE.md.

pub mod bridge;
pub mod config;
pub mod files;
pub mod message;
pub mod package;
pub mod pairing;
pub mod platform;
pub mod plugins;
pub mod profiles;
pub mod registry;
pub mod relay;
pub mod router;
pub mod sessions;
pub mod usage;
pub mod wire;

/// The product's name, in one place.
pub const NAME: &str = "Claude Bridge";
