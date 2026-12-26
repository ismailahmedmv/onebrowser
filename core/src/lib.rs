//! Shared core for the privacy browser: request blocking, tracking-link
//! cleaning, and the in-app local proxy (country profiles, private DNS, Tor).

/// Version of the shared core, shown in the apps' About screens.
pub fn core_version() -> &'static str {
    env!("CARGO_PKG_VERSION")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn version_is_set() {
        assert!(!core_version().is_empty());
    }
}
