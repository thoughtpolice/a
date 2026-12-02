// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Values that can be overwritten, kept until they expire or are written.
//!
//! A cache of values that writes can replace has to drop an entry on every
//! write, which works only while the process holding the cache is the
//! store's only writer. Dropping is not enough on its own: a read that
//! began before a write could put back what it read after the write
//! dropped it. Each write therefore also bumps a counter (one per stripe of
//! the key space), and a read keeps what it read only if its stripe's
//! counter has not moved since before the read.
//!
//! A stripe's lock makes that check and the entry going in one step, as it
//! does a write's bump and drop. Without it a write could land between the
//! two, and the entry would go in after the write's drop: the read would
//! notice and take it out again, but until then another read was served
//! the replaced value, after the write that replaced it had returned.

use std::hash::{BuildHasher, Hash};
use std::sync::{Mutex, MutexGuard, PoisonError};

use crate::expiring::{ExpiringCache, Policy, Weigh};

/// Write counters: enough that unrelated writes rarely keep a read from
/// being kept.
const STRIPES: usize = 4096;

/// Where a read of an entry began, to tell whether a write came in since.
#[derive(Clone, Copy, Debug)]
pub struct ReadStart(u64);

/// An [`ExpiringCache`] whose entries writes drop, along with whatever reads
/// under way at the time would keep.
pub struct InvalidatingCache<K, V, S = std::hash::RandomState> {
    entries: ExpiringCache<K, V, S>,
    /// The writes each stripe has seen. A stripe's lock is held while an
    /// entry of it goes in or is dropped, and never by a read served from
    /// the cache.
    writes: Box<[Mutex<u64>]>,
}

impl<K, V, S> InvalidatingCache<K, V, S>
where
    K: Eq + Hash + Clone,
    V: Weigh + Clone,
    S: BuildHasher + Clone + Default,
{
    /// A cache holding up to `capacity_bytes` of values in shards of at
    /// least `min_shard_bytes`, or none for 0.
    pub fn new(capacity_bytes: u64, min_shard_bytes: u64, policy: Policy) -> Option<Self> {
        Self::with_hasher(capacity_bytes, min_shard_bytes, policy, S::default())
    }
}

impl<K, V, S> InvalidatingCache<K, V, S>
where
    K: Eq + Hash + Clone,
    V: Weigh + Clone,
    S: BuildHasher + Clone,
{
    /// [`new`](Self::new), hashing keys with `hasher`, which also picks
    /// each key's stripe.
    pub fn with_hasher(
        capacity_bytes: u64,
        min_shard_bytes: u64,
        policy: Policy,
        hasher: S,
    ) -> Option<Self> {
        Some(Self {
            entries: ExpiringCache::with_hasher(capacity_bytes, min_shard_bytes, policy, hasher)?,
            writes: (0..STRIPES).map(|_| Mutex::new(0)).collect(),
        })
    }

    /// `key`'s stripe, locked. A count is valid whatever a thread that
    /// panicked holding the lock was doing, so poisoning is ignored.
    fn stripe(&self, key: &K) -> MutexGuard<'_, u64> {
        let hash = self.entries.hasher().hash_one(key);
        self.writes[(hash % STRIPES as u64) as usize]
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
    }

    /// `key`'s value, if it is here and not past its expiry or its
    /// revalidation time at `now_ms`.
    pub fn get(&self, key: &K, now_ms: i64) -> Option<V> {
        self.entries.get(key, now_ms).map(|(value, _)| value)
    }

    /// Note that a read of `key` from the store begins, for
    /// [`insert`](Self::insert) to check against.
    pub fn read_start(&self, key: &K) -> ReadStart {
        ReadStart(*self.stripe(key))
    }

    /// Keep `value`, read at `now_ms` as `key`'s (expiring at `expires_at`)
    /// by a read that began at `start`, unless a write to the same stripe
    /// has come in since.
    pub fn insert(&self, key: K, start: ReadStart, value: V, expires_at: Option<i64>, now_ms: i64) {
        // Held until the entry is in: a write to the stripe either came
        // before the check, and the value is not kept, or comes after the
        // entry went in, and drops it.
        let writes = self.stripe(&key);
        if *writes != start.0 {
            return;
        }
        self.entries.insert(key, value, expires_at, now_ms);
    }

    /// Drop `key`'s entry, just written (or perhaps written: a write that
    /// failed may still have landed): what is kept of it, and what reads
    /// already under way would keep.
    pub fn invalidate(&self, key: &K) {
        let mut writes = self.stripe(key);
        *writes += 1;
        self.entries.remove(key);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use bytes::Bytes;

    type Cache = InvalidatingCache<u64, Bytes>;

    fn cache() -> Cache {
        Cache::new(1 << 20, 1 << 20, Policy::DEFAULT).unwrap()
    }

    fn data(s: &'static str) -> Bytes {
        Bytes::from_static(s.as_bytes())
    }

    #[test]
    fn serves_until_expiry() {
        let cache = cache();
        let now = 1_000_000;
        assert_eq!(cache.get(&1, now), None);

        let start = cache.read_start(&1);
        cache.insert(1, start, data("one"), Some(now + 5_000), now);
        assert_eq!(cache.get(&1, now + 4_999), Some(data("one")));
        assert_eq!(cache.get(&1, now + 5_000), None, "expired");
    }

    #[test]
    fn a_write_drops_the_entry() {
        let cache = cache();
        let start = cache.read_start(&1);
        cache.insert(1, start, data("old"), None, 0);
        cache.invalidate(&1);
        assert_eq!(cache.get(&1, 0), None);
    }

    #[test]
    fn a_read_that_raced_a_write_is_not_kept() {
        let cache = cache();
        // The read saw the entry from before the write.
        let start = cache.read_start(&1);
        cache.invalidate(&1);
        cache.insert(1, start, data("old"), None, 0);
        assert_eq!(cache.get(&1, 0), None);

        // A read that began after the write is kept.
        let start = cache.read_start(&1);
        cache.insert(1, start, data("new"), None, 0);
        assert_eq!(cache.get(&1, 0), Some(data("new")));
    }

    /// Reads race a writer, each keeping whatever version it read. Once a
    /// write has dropped the entry, nothing older than it is ever served,
    /// not even for the moment a racing read takes to notice the write.
    #[test]
    fn a_replaced_value_is_never_served_after_its_write() {
        use std::sync::Arc;
        use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};

        fn version_bytes(version: u64) -> Bytes {
            Bytes::copy_from_slice(&version.to_be_bytes())
        }

        let cache = Arc::new(cache());
        let store = Arc::new(AtomicU64::new(0));
        let done = Arc::new(AtomicBool::new(false));
        let readers: Vec<_> = (0..4)
            .map(|_| {
                let (cache, store, done) = (cache.clone(), store.clone(), done.clone());
                std::thread::spawn(move || {
                    while !done.load(Ordering::Relaxed) {
                        let start = cache.read_start(&1);
                        let version = store.load(Ordering::SeqCst);
                        cache.insert(1, start, version_bytes(version), None, 0);
                    }
                })
            })
            .collect();

        let mut stale = None;
        for version in 1..=200_000u64 {
            store.store(version, Ordering::SeqCst);
            cache.invalidate(&1);
            if let Some(kept) = cache.get(&1, 0) {
                if kept != version_bytes(version) {
                    stale = Some((version, kept));
                    break;
                }
            }
        }
        done.store(true, Ordering::Relaxed);
        for reader in readers {
            reader.join().unwrap();
        }
        assert_eq!(
            stale, None,
            "a read after the write of a version was served an older one"
        );
    }
}
