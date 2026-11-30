//! Persistent device key, saved computers, and claimed self-hosted relays on Android.

use std::{
    collections::BTreeMap,
    net::SocketAddr,
    path::{Path, PathBuf},
};

use anyhow::{Context, Result};
use iroh::{EndpointId, RelayUrl, SecretKey};
use rc_proto::proto::HOST_VOL_UNCHANGED;
use serde::{Deserialize, Serialize};

fn default_true() -> bool {
    true
}
fn default_vdisp_w() -> u16 {
    1920
}
fn default_vdisp_h() -> u16 {
    1080
}
fn default_vdisp_hz() -> u16 {
    60
}
fn default_audio_vol() -> u8 {
    100
}
fn default_audio_ch() -> u8 {
    2
}
fn default_host_volume() -> u8 {
    HOST_VOL_UNCHANGED
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct AudioPref {
    #[serde(default = "default_true")]
    pub enabled: bool,
    #[serde(default = "default_audio_vol")]
    pub volume: u8,
    #[serde(default = "default_audio_ch")]
    pub channels: u8,
    #[serde(default)]
    pub mute_host: bool,
    #[serde(default)]
    pub lossless: bool,
    #[serde(default = "default_host_volume")]
    pub host_volume: u8,
}

impl Default for AudioPref {
    fn default() -> Self {
        Self {
            enabled: true,
            volume: 100,
            channels: 2,
            mute_host: false,
            lossless: false,
            host_volume: HOST_VOL_UNCHANGED,
        }
    }
}

impl AudioPref {
    pub fn normalized(mut self) -> Self {
        self.volume = if self.volume == 0 {
            100
        } else {
            self.volume.min(100)
        };
        self.channels = self.channels.clamp(1, 2);
        if self.host_volume <= 100 {
            self.mute_host = self.host_volume == 0;
        } else if self.mute_host {
            self.host_volume = 0;
            self.mute_host = true;
        } else {
            self.host_volume = HOST_VOL_UNCHANGED;
            self.mute_host = false;
        }
        self
    }

    pub fn to_cfg(&self, max_rate_hz: u32) -> rc_proto::proto::AudioCfg {
        let host_volume = if self.host_volume <= 100 {
            self.host_volume
        } else {
            HOST_VOL_UNCHANGED
        };
        rc_proto::proto::AudioCfg {
            enabled: self.enabled,
            channels: self.channels.clamp(1, 2),
            mute_host: host_volume == 0,
            lossless: self.lossless,
            max_rate_hz,
            host_volume,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct VdisplayPref {
    #[serde(default)]
    pub last_display_id: String,
    #[serde(default)]
    pub has_auto: bool,
    #[serde(default = "default_true")]
    pub auto_mode: bool,
    #[serde(default = "default_vdisp_w")]
    pub custom_w: u16,
    #[serde(default = "default_vdisp_h")]
    pub custom_h: u16,
    #[serde(default = "default_vdisp_hz")]
    pub custom_hz: u16,
}

impl Default for VdisplayPref {
    fn default() -> Self {
        Self {
            last_display_id: String::new(),
            has_auto: false,
            auto_mode: true,
            custom_w: 1920,
            custom_h: 1080,
            custom_hz: 60,
        }
    }
}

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
    #[serde(default)]
    pub vdisplay_prefs: BTreeMap<String, VdisplayPref>,
    #[serde(default)]
    pub audio_prefs: BTreeMap<String, AudioPref>,
}

pub struct Store {
    dir: PathBuf,
    pub data: StoreData,
}

impl Store {
    pub fn load(dir: &Path) -> Result<(SecretKey, Self)> {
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
        let data = match std::fs::read_to_string(&store_path) {
            Ok(s) => serde_json::from_str(&s).unwrap_or_default(),
            Err(_) => StoreData::default(),
        };

        Ok((
            key,
            Self {
                dir: dir.to_path_buf(),
                data,
            },
        ))
    }

    pub fn save(&self) {
        let store_path = self.dir.join("store.json");
        if let Ok(json) = serde_json::to_string_pretty(&self.data) {
            let _ = std::fs::write(store_path, json);
        }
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

    pub fn vdisplay_pref(&self, device_id: &str) -> VdisplayPref {
        self.data
            .vdisplay_prefs
            .get(device_id)
            .cloned()
            .unwrap_or_default()
    }

    pub fn save_vdisplay_pref(
        &mut self,
        device_id: &str,
        f: impl FnOnce(&mut VdisplayPref),
    ) -> VdisplayPref {
        let mut p = self.vdisplay_pref(device_id);
        let before = p.clone();
        f(&mut p);
        if p != before {
            self.data.vdisplay_prefs.insert(device_id.to_string(), p.clone());
            self.save();
        }
        p
    }

    pub fn audio_pref(&self, id: &str) -> AudioPref {
        self.data
            .audio_prefs
            .get(id)
            .cloned()
            .unwrap_or_default()
            .normalized()
    }

    pub fn save_audio_pref(
        &mut self,
        id: &str,
        f: impl FnOnce(&mut AudioPref),
    ) -> AudioPref {
        let mut p = self.audio_pref(id);
        let before = p.clone();
        f(&mut p);
        p = p.normalized();
        if p != before {
            self.data.audio_prefs.insert(id.to_string(), p.clone());
            self.save();
        }
        p
    }
}
