//! Persistent device key, saved computers, and claimed self-hosted relays on Android.

use std::{
    fs::{self, File},
    io::{ErrorKind, Write},
    net::SocketAddr,
    path::{Path, PathBuf},
};

use anyhow::{Context, Result};
use iroh::{EndpointId, RelayUrl, SecretKey};
use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct SavedDevice {
    pub id: String,
    pub name: String,
    #[serde(default)]
    pub addrs: Vec<String>,
    #[serde(default)]
    pub home_relays: Vec<String>,
    #[serde(default)]
    pub remembered: bool,
    #[serde(default)]
    pub tell_remember: bool,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct StoreData {
    #[serde(default)]
    pub devices: Vec<SavedDevice>,
    /// Each entry is one self-hosted relay (1..=4 URLs: IPv4 / IPv6 / domain).
    #[serde(default)]
    pub own_relays: Vec<Vec<String>>,
    /// The primary relay (its first URL, one of `own_relays`), or none: then
    /// every connection takes the best relay.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub primary_relay: Option<String>,
    #[serde(default)]
    pub forgotten: Vec<String>,
}

pub struct Store {
    dir: PathBuf,
    pub data: StoreData,
}

impl Store {
    pub fn load(dir: &Path, notice: impl FnOnce(&str)) -> Result<(SecretKey, Self)> {
        std::fs::create_dir_all(dir)
            .with_context(|| format!("create files dir {}", dir.display()))?;
        let key_path = dir.join("device.key");
        let key = if let Ok(bytes) = std::fs::read(&key_path) {
            let arr: [u8; 32] = bytes
                .as_slice()
                .try_into()
                .context("device.key must be 32 bytes")?;
            SecretKey::from_bytes(&arr)
        } else {
            let k = SecretKey::generate();
            std::fs::write(&key_path, k.to_bytes())
                .with_context(|| format!("write {}", key_path.display()))?;
            k
        };

        let store_path = dir.join("store.json");
        let data = match fs::read(&store_path) {
            Ok(bytes) => match serde_json::from_slice(&bytes) {
                Ok(data) => data,
                Err(err) => {
                    let mut backup = dir.join("store.json.bad");
                    let mut suffix = 1;
                    while backup.try_exists()? {
                        backup = dir.join(format!("store.json.bad.{suffix}"));
                        suffix += 1;
                    }
                    fs::rename(&store_path, &backup)
                        .with_context(|| format!("preserve unreadable store as {}", backup.display()))?;
                    notice(&format!("Could not read saved devices and relays ({err}). The original file is at {}.", backup.display()));
                    StoreData::default()
                }
            },
            Err(err) if err.kind() == ErrorKind::NotFound => StoreData::default(),
            Err(err) => return Err(err).with_context(|| format!("read {}", store_path.display())),
        };

        Ok((
            key,
            Self {
                dir: dir.to_path_buf(),
                data,
            },
        ))
    }

    fn save(&mut self) {
        if let Err(err) = self.write_atomic() {
            tracing::error!("Could not save {}: {err:#}", self.dir.join("store.json").display());
        }
    }

    // The engine holds its store mutex through the write and rename.
    fn write_atomic(&self) -> Result<()> {
        let tmp = self.dir.join("store.json.tmp");
        let bytes = serde_json::to_vec_pretty(&self.data)?;
        let mut file = File::create(&tmp)?;
        file.write_all(&bytes)?;
        file.sync_all()?;
        drop(file);
        fs::rename(tmp, self.dir.join("store.json"))?;
        #[cfg(unix)]
        File::open(&self.dir)?.sync_all()?;
        Ok(())
    }

    pub fn own_relay_urls(&self) -> Vec<RelayUrl> {
        self.data
            .own_relays
            .iter()
            .flat_map(|g| g.iter())
            .filter_map(|s| s.parse::<RelayUrl>().ok())
            .collect()
    }

    /// One URL per self-hosted relay group (its first/preferred URL), matching
    /// Windows `own_map`, so iroh never opens duplicate connections with the
    /// same device key to a multi-URL relay.
    pub fn own_relay_map_urls(&self) -> Vec<RelayUrl> {
        self.data
            .own_relays
            .iter()
            .filter_map(|g| g.iter().find_map(|s| s.parse::<RelayUrl>().ok()))
            .collect()
    }

    pub fn own_relay_groups(&self) -> Vec<Vec<RelayUrl>> {
        self.data
            .own_relays
            .iter()
            .map(|g| {
                g.iter()
                    .filter_map(|s| s.parse::<RelayUrl>().ok())
                    .collect::<Vec<_>>()
            })
            .filter(|g| !g.is_empty())
            .collect()
    }

    fn group_matches(group: &[String], target: &str) -> bool {
        if group.iter().any(|s| s == target) {
            return true;
        }
        let Ok(t) = target.parse::<RelayUrl>() else {
            return false;
        };
        group.iter().any(|s| {
            s.parse::<RelayUrl>()
                .is_ok_and(|u| crate::net_util::same_relay(&u, &t))
        })
    }

    /// The primary relay's addresses, if one is set and still listed.
    pub fn primary_group(&self) -> Option<Vec<RelayUrl>> {
        let p = self.data.primary_relay.as_ref()?;
        let g = self
            .data
            .own_relays
            .iter()
            .find(|g| Self::group_matches(g, p))?;
        Some(g.iter().filter_map(|s| s.parse::<RelayUrl>().ok()).collect())
    }

    /// Whether `group` is the current primary relay.
    pub fn is_primary_group(&self, group: &[String]) -> bool {
        self.data
            .primary_relay
            .as_deref()
            .is_some_and(|p| Self::group_matches(group, p))
    }

    /// Sets the primary relay to the own relay `url` belongs to, or clears it.
    /// Returns whether the setting changed.
    pub fn set_primary(&mut self, url: Option<&str>) -> bool {
        let next = url.and_then(|u| {
            self.data
                .own_relays
                .iter()
                .find(|g| Self::group_matches(g, u))
                .and_then(|g| g.first().cloned())
        });
        if next == self.data.primary_relay {
            return false;
        }
        self.data.primary_relay = next;
        self.save();
        true
    }

    pub fn add_own_relay(&mut self, urls: &[RelayUrl]) {
        if urls.is_empty() {
            return;
        }
        let strings: Vec<String> = urls.iter().map(ToString::to_string).collect();
        let was_primary = self
            .data
            .own_relays
            .iter()
            .any(|g| self.is_primary_group(g) && strings.iter().any(|s| Self::group_matches(g, s)));
        self.data
            .own_relays
            .retain(|g| !strings.iter().any(|s| Self::group_matches(g, s)));
        if was_primary {
            self.data.primary_relay = strings.first().cloned();
        }
        self.data.own_relays.insert(0, strings);
        self.save();
    }

    /// Removes the self-hosted relay group matching `url`, clearing `primary_relay` if it matched.
    /// Returns whether any relay was removed.
    pub fn remove_own_relay(&mut self, url: &str) -> bool {
        let before = self.data.own_relays.len();
        let removed_primary = self
            .data
            .own_relays
            .iter()
            .any(|g| Self::group_matches(g, url) && self.is_primary_group(g));
        self.data
            .own_relays
            .retain(|g| !Self::group_matches(g, url));
        if self.data.own_relays.len() == before {
            return false;
        }
        if removed_primary {
            self.data.primary_relay = None;
        }
        self.save();
        true
    }

    pub fn upsert_device(
        &mut self,
        id: &EndpointId,
        name: Option<&str>,
        direct: Option<SocketAddr>,
        home: &[RelayUrl],
        remembered: Option<bool>,
    ) {
        let id_str = id.to_string();
        let entry = match self.data.devices.iter_mut().find(|d| d.id == id_str) {
            Some(d) => d,
            None => {
                self.data.devices.push(SavedDevice {
                    id: id_str,
                    name: String::new(),
                    addrs: Vec::new(),
                    home_relays: Vec::new(),
                    remembered: false,
                    tell_remember: false,
                });
                self.data.devices.last_mut().unwrap()
            }
        };
        if let Some(n) = name
            && !n.is_empty()
        {
            entry.name = n.to_string();
        }
        if let Some(a) = direct {
            let s = a.to_string();
            entry.addrs.retain(|x| x != &s);
            entry.addrs.insert(0, s);
            entry.addrs.truncate(4);
        }
        if !home.is_empty() {
            entry.home_relays = home.iter().map(ToString::to_string).collect();
        }
        if let Some(r) = remembered {
            entry.remembered = r;
            if !r {
                entry.tell_remember = false;
            }
        }
        let id_check = id.to_string();
        self.data.forgotten.retain(|x| x != &id_check);
        self.save();
    }

    pub fn is_remembered(&self, id: &EndpointId) -> bool {
        let id_str = id.to_string();
        self.data
            .devices
            .iter()
            .any(|d| d.id == id_str && d.remembered)
    }

    pub fn set_tell_remember(&mut self, id: &EndpointId, tell: bool) {
        let id_str = id.to_string();
        if let Some(d) = self.data.devices.iter_mut().find(|d| d.id == id_str)
            && d.tell_remember != tell
        {
            d.tell_remember = tell;
            self.save();
        }
    }

    pub fn is_forgotten(&self, id: &EndpointId) -> bool {
        let id_str = id.to_string();
        self.data.forgotten.iter().any(|x| x == &id_str)
    }

    pub fn mark_forgotten(&mut self, id: &EndpointId) {
        let id_str = id.to_string();
        self.data.devices.retain(|d| d.id != id_str);
        if !self.data.forgotten.iter().any(|x| x == &id_str) {
            self.data.forgotten.push(id_str);
        }
        self.save();
    }

    pub fn clear_forgotten(&mut self, id: &EndpointId) {
        let id_str = id.to_string();
        let before = self.data.forgotten.len();
        self.data.forgotten.retain(|x| x != &id_str);
        if self.data.forgotten.len() != before {
            self.save();
        }
    }

    pub fn remove_device(&mut self, id: &EndpointId) {
        let id_str = id.to_string();
        self.data.devices.retain(|d| d.id != id_str);
        self.data.forgotten.retain(|x| x != &id_str);
        self.save();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn corrupt_store_is_preserved_and_a_failed_save_leaves_the_last_good_file() {
        let dir = std::env::temp_dir().join(format!("rc-store-{}", SecretKey::generate().public()));
        fs::create_dir(&dir).unwrap();
        let path = dir.join("store.json");
        let tmp = dir.join("store.json.tmp");
        let bad = dir.join("store.json.bad");
        fs::write(&path, [0xff]).unwrap();
        let mut notice = String::new();
        let (_, mut store) = Store::load(&dir, |msg| notice = msg.to_owned()).unwrap();
        assert!(notice.contains("store.json.bad"));
        assert_eq!(fs::read(&bad).unwrap(), [0xff]);
        assert!(!path.exists());
        fs::write(&tmp, b"interrupted write").unwrap();
        store.data.forgotten.push("one".into());
        store.write_atomic().unwrap();
        assert!(!tmp.exists());
        fs::create_dir(&tmp).unwrap();
        store.data.forgotten.push("two".into());
        assert!(store.write_atomic().is_err());
        let (_, saved) = Store::load(&dir, |_| panic!("unexpected recovery")).unwrap();
        assert_eq!(saved.data.forgotten, ["one"]);
        assert_eq!(fs::read(&bad).unwrap(), [0xff]);
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn remove_own_relay_deletes_matching_group_and_clears_primary() {
        let dir = std::env::temp_dir().join(format!("rc-store-relay-{}", SecretKey::generate().public()));
        fs::create_dir(&dir).unwrap();
        let (_, mut store) = Store::load(&dir, |_| panic!("unexpected recovery")).unwrap();
        let a: RelayUrl = "https://relay-a.example.com:7843/".parse().unwrap();
        let a_alt: RelayUrl = "https://198.51.100.10:7843/".parse().unwrap();
        let b: RelayUrl = "https://relay-b.example.com:7843/".parse().unwrap();
        store.add_own_relay(&[a.clone(), a_alt.clone()]);
        store.add_own_relay(&[b.clone()]);
        assert!(store.set_primary(Some(a.as_str())));
        assert!(store.primary_group().is_some());

        // Non-existent relay is a no-op.
        assert!(!store.remove_own_relay("https://missing.example.com:7843/"));
        assert_eq!(store.data.own_relays.len(), 2);

        // Removing via an alternate URL in the primary group deletes the group and clears primary.
        assert!(store.remove_own_relay(a_alt.as_str()));
        assert_eq!(store.data.own_relays.len(), 1);
        assert!(store.data.primary_relay.is_none());
        assert!(store.primary_group().is_none());

        // Persisted to disk.
        let (_, reloaded) = Store::load(&dir, |_| panic!("unexpected recovery")).unwrap();
        assert_eq!(reloaded.data.own_relays.len(), 1);
        assert_eq!(reloaded.data.own_relays[0], vec![b.to_string()]);
        assert!(reloaded.data.primary_relay.is_none());

        // Removing the remaining relay leaves the list empty.
        assert!(store.remove_own_relay(b.as_str()));
        assert!(store.data.own_relays.is_empty());
        fs::remove_dir_all(&dir).unwrap();
    }
}
