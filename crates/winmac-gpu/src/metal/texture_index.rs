//! Secondary texture lookup is mutated inside the same primary-map transaction as the removal.
use std::collections::HashMap;
use std::hash::Hash;
use std::sync::Mutex;

pub(super) fn unlink<K: Copy + Eq + Hash, V>(primary: &HashMap<K, V>, index: &Mutex<Option<HashMap<usize, Vec<K>>>>,
        removed: impl Iterator<Item = (usize, K)>) {
    let mut removed = removed.peekable();
    if removed.peek().is_none() { return; }
    let mut by = index.lock().unwrap_or_else(|e| e.into_inner());
    let Some(by) = by.as_mut() else { return };
    for (address, key) in removed {
        if primary.contains_key(&key) { continue; }
        if let Some(keys) = by.get_mut(&address) {
            keys.retain(|k| *k != key);
            if keys.is_empty() { by.remove(&address); }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{Barrier, RwLock};
    #[test]
    fn same_key_recreated_during_eviction_keeps_index() {
        let primary = RwLock::new(HashMap::from([(3_u8, 1_u8)]));
        let by = Mutex::new(Some(HashMap::from([(17, vec![3_u8])])));
        let gate = Barrier::new(2);
        std::thread::scope(|s| {
            let mut writer = primary.write().unwrap();
            writer.remove(&3);
            s.spawn(|| {
                // Recreate is waiting in the middle of a primary removal.
                assert!(primary.try_write().is_err());
                gate.wait();
                let mut writer = primary.write().unwrap();
                writer.insert(3, 2);
                by.lock().unwrap().as_mut().unwrap().entry(17).or_default().push(3);
            });
            gate.wait();
            unlink(&writer, &by, [(17, 3)].into_iter());
            drop(writer);
        });
        let writer = primary.write().unwrap();
        assert_eq!(writer.get(&3), Some(&2));
        // Repeated stale cleanup also cannot erase a live replacement.
        unlink(&writer, &by, [(17, 3)].into_iter());
        assert_eq!(by.lock().unwrap().as_ref().unwrap()[&17], vec![3]);
    }
}
