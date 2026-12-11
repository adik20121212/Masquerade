//! CPU-only source-linked tests for the production Metal render packet certifier.
#![allow(dead_code)] // Include the real Stream encoder without the rest of the GPU crate.
mod pages {
    pub fn pair_index_of(a: u32, b: Option<u32>) -> u32 { a + 2 * b.filter(|&id| id < 1 << 18).unwrap_or(1 << 18) }
}
#[path = "../../../crates/winmac-gpu/src/metal/stream.rs"]
mod stream;
use stream::{Attachment, Indirect, Kind, RenderStage, Stream};
use stream::{ClearLoadTexture, certify_clear_load_seams};

fn packets(a: Attachment, b: Attachment, layers: u32, separator: impl FnOnce(&mut Stream), second: impl FnOnce(&mut Stream)) -> Vec<u64> {
    let mut s = Stream::default();
    s.pass(&[(a, [1., 0., 0., 1.])], None, None, (1920, 1080), 1, layers);
    s.end_pass();
    separator(&mut s);
    s.pass(&[(b, [0.; 4])], None, None, (1920, 1080), 1, layers);
    second(&mut s);
    s.end_pass();
    s.words().to_vec()
}

fn a() -> Attachment { Attachment { texture: 41, load: 1, ..Default::default() } }
fn b() -> Attachment { Attachment { texture: 41, ..Default::default() } }
fn texture(handle: u64) -> Option<ClearLoadTexture> {
    (handle == 41).then_some(ClearLoadTexture { resource_id: 98, extent: [1920, 1080] })
}

#[test]
fn exact_encoder_packets_name_one_retained_color_subresource() {
    let words = packets(a(), b(), 1, |_| {}, |_| {});
    let s = certify_clear_load_seams(&words, texture).unwrap();
    assert_eq!(s.same_color_store_load, 1);
    assert_eq!(s.attachment_only, 1);
    let proof = s.first.unwrap();
    assert_eq!((proof.first_pass, proof.first_end, proof.second_pass, proof.second_end), (0, 53, 54, 107));
    assert_eq!(proof.resource_id, 98);
    assert_eq!(proof.extent, [1920, 1080]);
}

#[test]
fn draw_state_and_even_zero_dispatches_are_separate_scopes() {
    let work: [fn(&mut Stream); 7] = [
        |s| s.render_pipeline(72, 0),
        |s| s.args(RenderStage::Fragment, (3, 4), &[0, 0, 0, 0]),
        |s| s.draw(3, 0, 3, 1, 0),
        |s| s.draw_indexed(3, 3, false, (73, 0), 1, 0, 0),
        |s| s.indirect(Indirect::Draw { primitive: 3 }, (2, 0), 16, 1, None, 0),
        |s| s.expand_rects_indirect(0, 73, 0, 16, 3, 1, None, &[]),
        |s| s.dispatch(74, [8, 8, 1], (0, 0), &[], [0, 0, 0]),
    ];
    for operation in work {
        let words = packets(a(), b(), 1, |_| {}, operation);
        let s = certify_clear_load_seams(&words, texture).unwrap();
        assert_eq!(s.same_color_store_load, 1);
        assert_eq!(s.attachment_only, 0);
        assert!(s.first.is_none());
    }
}

#[test]
fn barrier_and_drain_never_cross_the_seam() {
    let separators: [fn(&mut Stream); 4] = [
        |s| s.barrier(),
        |s| s.drain(true),
        |s| s.spatial_upscale(42, 43, [1280, 720], [1920, 1080]),
        |s| s.copy_texture((43, 0, 0), [0; 3], [1920, 1080, 1], (42, 0, 0), [0; 3]),
    ];
    for separate in separators {
        let words = packets(a(), b(), 1, separate, |_| {});
        let s = certify_clear_load_seams(&words, texture).unwrap();
        assert_eq!(s.same_color_store_load, 0);
        assert!(s.first.is_none());
    }
}

#[test]
fn resource_packet_or_provenance_mismatch_blocks() {
    let cases = [
        packets(a(), Attachment { texture: 42, ..b() }, 1, |_| {}, |_| {}),
        packets(a(), Attachment { level: 1, ..b() }, 1, |_| {}, |_| {}),
        packets(a(), Attachment { slice: 1, ..b() }, 1, |_| {}, |_| {}),
        packets(a(), Attachment { load: 1, ..b() }, 1, |_| {}, |_| {}),
        packets(Attachment { store: 1, ..a() }, b(), 1, |_| {}, |_| {}),
        packets(a(), Attachment { store: 1, ..b() }, 1, |_| {}, |_| {}),
        packets(a(), b(), 2, |_| {}, |_| {}),
    ];
    for words in cases { assert!(certify_clear_load_seams(&words, texture).unwrap().first.is_none()); }
    let words = packets(a(), b(), 1, |_| {}, |_| {});
    assert!(certify_clear_load_seams(&words, |_| None).unwrap().first.is_none());
    assert!(certify_clear_load_seams(&words, |_| Some(ClearLoadTexture { resource_id: 0, extent: [1920, 1080] })).unwrap().first.is_none());
    assert!(certify_clear_load_seams(&words, |_| Some(ClearLoadTexture { resource_id: 98, extent: [1280, 720] })).unwrap().first.is_none());
}

#[test]
fn reserved_and_malformed_packets_revoke_everything() {
    let words = packets(a(), b(), 1, |_| {}, |_| {});
    for suffix in [0, 53 << 16 | Kind::Pass as u64, (1 << 32) | (1 << 16) | Kind::EndPass as u64, (1 << 16) | Kind::EndPass as u64] {
        let mut malformed = words.clone();
        malformed.push(suffix);
        assert!(certify_clear_load_seams(&malformed, texture).is_none());
    }
    let mut future = words.clone();
    future.push(1 << 16 | 0xffff);
    assert!(certify_clear_load_seams(&future, texture).is_none());
    let mut malformed = words;
    malformed[106] = 2; // Native array length, not an interchangeable ordinary 2D attachment.
    assert!(certify_clear_load_seams(&malformed, texture).unwrap().first.is_none());
}

#[test]
fn read_only_planning_leaves_barriers_and_packets_bit_exact() {
    let words = packets(a(), b(), 1, |_| {}, |_| {});
    let mut combined = words.clone();
    let mut drain = Stream::default();
    drain.drain(true);
    combined.extend_from_slice(drain.words());
    combined.extend_from_slice(&words);
    let before = combined.clone();
    let plan = certify_clear_load_seams(&combined, texture).unwrap();
    assert_eq!((plan.same_color_store_load, plan.attachment_only), (2, 2));
    assert_eq!(combined, before);
    assert_eq!(plan.first.unwrap().first_pass, 0);
}
