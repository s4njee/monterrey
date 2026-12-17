//! The server's device token in the OS keychain: Secret Service on Linux (GNOME
//! Keyring, KWallet), Keychain on macOS, Credential Manager on Windows.

use std::collections::HashMap;

use keyring_core::Entry;
use monterrey_core::Secrets;

/// Names every saved sign-in: changing it signs every computer out on update
/// (backlog-v1.md L7.7). The entry inside it is "username@address".
const SERVICE: &str = "dev.monterrey.desktop";

pub struct Keychain {
    /// Why the keychain can't be used, if it can't (the sign-in then lasts one session).
    unavailable: Option<String>,
}

impl Keychain {
    pub fn open() -> Self {
        match default_store() {
            Ok(store) => {
                keyring_core::set_default_store(store);
                Self { unavailable: None }
            }
            Err(e) => {
                eprintln!("monterrey: no system keychain: {e}");
                Self { unavailable: Some(e) }
            }
        }
    }

    pub fn available(&self) -> bool {
        self.unavailable.is_none()
    }

    fn entry(&self, key: &str) -> Result<Entry, String> {
        if let Some(e) = &self.unavailable {
            return Err(e.clone());
        }
        Entry::new(SERVICE, key).map_err(|e| e.to_string())
    }
}

impl Secrets for Keychain {
    fn get(&self, key: &str) -> Option<String> {
        self.entry(key).ok()?.get_password().ok()
    }
    fn set(&self, key: &str, secret: &str) -> Result<(), String> {
        self.entry(key)?.set_password(secret).map_err(|e| e.to_string())
    }
    fn delete(&self, key: &str) {
        if let Ok(e) = self.entry(key) {
            let _ = e.delete_credential();
        }
    }
}

#[cfg(target_os = "linux")]
fn default_store() -> Result<std::sync::Arc<keyring_core::CredentialStore>, String> {
    // Don't hang on a session bus that accepts connections but never answers.
    let config = HashMap::from([("connect-timeout", "5")]);
    Ok(dbus_secret_service_keyring_store::Store::new_with_configuration(&config).map_err(|e| e.to_string())?)
}

#[cfg(target_os = "macos")]
fn default_store() -> Result<std::sync::Arc<keyring_core::CredentialStore>, String> {
    let _ = HashMap::<&str, &str>::new();
    Ok(apple_native_keyring_store::keychain::Store::new().map_err(|e| e.to_string())?)
}

#[cfg(target_os = "windows")]
fn default_store() -> Result<std::sync::Arc<keyring_core::CredentialStore>, String> {
    let _ = HashMap::<&str, &str>::new();
    Ok(windows_native_keyring_store::Store::new().map_err(|e| e.to_string())?)
}

#[cfg(test)]
mod tests {
    #[test]
    fn the_service_name_never_changes() {
        assert_eq!(super::SERVICE, "dev.monterrey.desktop");
    }
}
