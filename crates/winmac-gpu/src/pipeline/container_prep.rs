//! Coordination between interning, shader spill and translation. The producer
//! registers a shared shader before spill; another worker can translate it first.
use std::io::{ErrorKind, Read, Seek, SeekFrom};
use std::path::Path;
use std::sync::{Mutex, OnceLock};

/// Avoid open-only hits: writers used to publish empty files and a
/// truncated or oversized record cannot stand in for the original. Seek to
/// the expected last byte and require EOF immediately after it instead of
/// querying filesystem metadata (Wine's mount manager).
pub(super) fn has_spilled_bytes(path: &Path, size: usize) -> bool {
    let Some(last) = size.checked_sub(1).and_then(|n| u64::try_from(n).ok()) else {
        return false;
    };
    let Ok(mut file) = std::fs::File::open(path) else {
        return false;
    };
    file.seek(SeekFrom::Start(last)).is_ok()
        && file.read_exact(&mut [0]).is_ok()
        && at_eof(&mut file)
}

fn at_eof(input: &mut impl Read) -> bool {
    matches!(input.read_exact(&mut [0]), Err(error) if error.kind() == ErrorKind::UnexpectedEof)
}

/// Bound both allocation and bytes read by the known original size (plus a
/// one-byte EOF probe). The file could have changed since publication.
pub(super) fn read_spilled(path: &Path, size: usize) -> Option<Vec<u8>> {
    read_bytes(std::fs::File::open(path).ok()?, size)
}

fn read_bytes(mut input: impl Read, size: usize) -> Option<Vec<u8>> {
    if size == 0 {
        return None;
    }
    let mut bytes = Vec::new();
    bytes.try_reserve_exact(size).ok()?;
    bytes.resize(size, 0);
    input.read_exact(&mut bytes).ok()?;
    at_eof(&mut input).then_some(bytes)
}

/// Atomically exchange the original bytes for a usable spill key, under the
/// same lock the translator takes before choosing memory or disk.
pub(super) fn spill_live(
    container: &Mutex<Vec<u8>>,
    spilled: &OnceLock<[u8; 32]>,
    id: [u8; 32],
    persist: impl FnOnce(&[u8]) -> bool,
) {
    let mut live = container.lock().unwrap_or_else(|e| e.into_inner());
    if live.is_empty() || !persist(&live) {
        // Translation already consumed these bytes, or the write failed.
        // In particular, never publish an empty file over a future real miss.
        return;
    }
    let _ = spilled.set(id);
    *live = Vec::new();
}

/// The linked translator is called on a cache miss, after ordinary
/// translation can have retained its inputs. A concurrent spill can still
/// move them to disk; read under the same lock as the publisher. Do not refill
/// the resident cache just to prepare a linked entry.
pub(super) fn original_for_link(
    container: &Mutex<Vec<u8>>,
    spilled: &OnceLock<[u8; 32]>,
    read_spill: impl FnOnce(&[u8; 32]) -> Option<Vec<u8>>,
) -> Vec<u8> {
    let live = container.lock().unwrap_or_else(|e| e.into_inner());
    if live.is_empty() {
        spilled.get().and_then(read_spill).unwrap_or_default()
    } else {
        live.clone()
    }
}

/// Ordinary containers were hashed at interning and are immutable. Spilled
/// bytes need the actual content hash, not an assumption about the file.
pub(super) fn with_layout_id(known: Option<&str>, bytes: &[u8], f: impl FnOnce(&str)) {
    if let Some(id) = known {
        f(id);
    } else {
        f(&blake3::hash(bytes).to_hex()[..16]);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn already_translated_does_not_publish_a_zero_length_spill() {
        let spilled = OnceLock::new();
        spill_live(&Mutex::new(vec![]), &spilled, [7; 32], |_| {
            panic!("empty write")
        });
        assert!(spilled.get().is_none());
    }

    #[test]
    fn failed_spill_keeps_original_bytes_and_no_key() {
        let live = Mutex::new(vec![1, 2, 3]);
        let spilled = OnceLock::new();
        spill_live(&live, &spilled, [7; 32], |bytes| {
            assert_eq!(bytes, [1, 2, 3]);
            false
        });
        assert_eq!(*live.lock().unwrap(), [1, 2, 3]);
        assert!(spilled.get().is_none());
    }

    #[test]
    fn reader_sees_either_bytes_or_a_published_key() {
        let live = Mutex::new(vec![1, 2, 3]);
        let spilled = OnceLock::new();
        let gate = std::sync::Barrier::new(2);
        std::thread::scope(|s| {
            let reader = s.spawn(|| {
                gate.wait();
                let original = live.lock().unwrap();
                assert!(original.is_empty());
                assert_eq!(spilled.get(), Some(&[7; 32]));
            });
            spill_live(&live, &spilled, [7; 32], |bytes| {
                gate.wait();
                assert_eq!(bytes, [1, 2, 3]);
                true
            });
            reader.join().unwrap();
        });
    }

    #[test]
    fn exact_prior_files_are_reused_and_empty_short_or_oversized_files_are_repaired() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("shader.bin");
        let original = [1, 2, 3];
        let corrupt: &[&[u8]] = &[&[], &[1], &[1, 2, 3, 4]];
        for bad in corrupt {
            std::fs::write(&path, bad).unwrap();
            assert!(!has_spilled_bytes(&path, original.len()));
            assert!(read_spilled(&path, original.len()).is_none());
            let live = Mutex::new(original.to_vec());
            let spilled = OnceLock::new();
            spill_live(&live, &spilled, [7; 32], |bytes| {
                assert!(!has_spilled_bytes(&path, bytes.len()));
                let tmp = path.with_extension("tmp");
                std::fs::write(&tmp, bytes).unwrap();
                std::fs::rename(tmp, &path).unwrap();
                true
            });
            assert!(has_spilled_bytes(&path, original.len()));
            assert_eq!(
                read_spilled(&path, original.len()).as_deref(),
                Some(original.as_slice())
            );
            assert_eq!(spilled.get(), Some(&[7; 32]));
        }
    }

    #[test]
    fn oversized_reload_never_reads_past_expected_plus_one() {
        let mut file = std::io::Cursor::new([42; 4096]);
        assert!(read_bytes(&mut file, 16).is_none());
        assert_eq!(file.position(), 17);
        let mut file = std::io::Cursor::new([42; 1]);
        assert!(read_bytes(&mut file, 16).is_none());
        assert_eq!(file.position(), 1);
        assert_eq!(
            read_bytes(std::io::Cursor::new([42; 16]), 16),
            Some(vec![42; 16])
        );
    }

    #[test]
    fn linking_sees_original_bytes_before_and_after_spill() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("pixel.bin");
        let live = Mutex::new(vec![7, 11, 19]);
        let spilled = OnceLock::new();
        assert_eq!(
            original_for_link(&live, &spilled, |_| panic!("unexpected disk read")),
            [7, 11, 19]
        );
        spill_live(&live, &spilled, [3; 32], |bytes| {
            std::fs::write(&path, bytes).is_ok()
        });
        assert_eq!(
            original_for_link(&live, &spilled, |id| {
                assert_eq!(id, &[3; 32]);
                std::fs::read(&path).ok()
            }),
            [7, 11, 19]
        );
        assert!(
            live.lock().unwrap().is_empty(),
            "linking must not repopulate resident bytes"
        );
    }

    #[test]
    fn original_identity_reused_and_spill_identity_stays_content_based() {
        let bytes = [42; 1024];
        let orig = blake3::hash(&bytes).to_hex();
        with_layout_id(Some(&orig[..16]), &bytes, |id| assert_eq!(id, &orig[..16]));
        let disk = [7; 1024];
        with_layout_id(None, &disk, |id| {
            assert_eq!(id, &blake3::hash(&disk).to_hex()[..16]);
            assert_ne!(id, &orig[..16]);
        });
    }
}
