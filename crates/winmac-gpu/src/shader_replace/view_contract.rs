//! Offline evidence for a LARP `.compute.views` (root slot, table dword) pair.
//!
//! This helper is not registered in a production module. The original
//! `NativeProgram` is already decoded in `pipeline::with_resources` before
//! replacement and PSO creation; inspect it there if diagnostics are wired up
//! later, not the replacement's augmented host root words.
//!
//! The original layout gives the root parameter kind and the UsedResource
//! list reports descriptor kind and offset, but not descriptor dimension or
//! the bound descriptor. Even an exact table SRV match doesn't prove it is
//! the intended top-level acceleration structure. That needs the live
//! descriptor (`descriptor::host::structure_location`) and an appropriate
//! completed/bound TLAS. Conversely, unrecorded offsets may be accessed
//! through computed addressing. Do not use this evidence as a rejection gate.

use winmac_shader::{HwStage, NativeProgram, ResourceType, RootType};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum ViewEvidence {
    NoOriginalProgram,
    WrongStage,
    UnalignedDword,
    SlotNotRecorded,
    SlotNotTable,
    ConflictingSlotMetadata,
    OffsetNotRecorded,
    NonSrvRecorded,
    TableSrvRecorded,
}

/// A declaration's static evidence at the descriptor start, not a pass/fail
/// result for the replacement. The metadata and declaration both use dwords
/// relative to the start of the table at the original root parameter.
pub(crate) fn audit_view(original: Option<&NativeProgram>, slot: u8, dword: u32) -> ViewEvidence {
    let Some(original) = original else {
        return ViewEvidence::NoOriginalProgram;
    };
    if original.stage != HwStage::Cs {
        return ViewEvidence::WrongStage;
    }
    // The loader requires a multiple of 8 dwords (one 32-byte title descriptor).
    if dword % 8 != 0 {
        return ViewEvidence::UnalignedDword;
    }
    let mut table_seen = false;
    let mut other_seen = false;
    for param in original.layout.iter().filter(|param| param.slot == slot) {
        table_seen |= param.root == RootType::Table;
        other_seen |= param.root != RootType::Table;
    }
    match (table_seen, other_seen) {
        (false, false) => return ViewEvidence::SlotNotRecorded,
        (false, true) => return ViewEvidence::SlotNotTable,
        (true, true) => return ViewEvidence::ConflictingSlotMetadata,
        (true, false) => {}
    }
    let mut non_srv = false;
    for used in original.used.iter().filter(|used| {
        used.slot == slot && used.root == RootType::Table && used.table_offset_dwords == dword
    }) {
        if used.kind == ResourceType::Srv {
            return ViewEvidence::TableSrvRecorded;
        }
        non_srv = true;
    }
    if non_srv {
        ViewEvidence::NonSrvRecorded
    } else {
        ViewEvidence::OffsetNotRecorded
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use winmac_shader::{RootParam, UsedResource, native::StageIo};

    fn original() -> NativeProgram {
        let resource = |kind, root, slot, table_offset_dwords, dwords| UsedResource {
            kind,
            root,
            slot,
            table_offset_dwords,
            dwords,
            lower_bound: 0,
            stride: 0,
            user_data: slot,
        };
        let param = |slot, root, sgprs| RootParam {
            root,
            table_offset_dwords: 0,
            sgprs,
            base_register: 0,
            user_data: slot,
            slot,
        };
        NativeProgram {
            stage: HwStage::Cs,
            wave64: true,
            vgprs: 32,
            layout: vec![
                param(0, RootType::Descriptor, 2),
                param(1, RootType::Table, 1),
                param(2, RootType::Table, 1),
            ],
            used: vec![
                resource(ResourceType::Srv, RootType::Table, 1, 8, 8),
                resource(ResourceType::Uav, RootType::Table, 1, 16, 8),
                resource(ResourceType::Srv, RootType::Table, 2, 32, 8),
            ],
            io: StageIo::None,
            code: Vec::new(),
        }
    }

    #[test]
    fn matching_location_is_an_srv_not_a_proven_acceleration_structure() {
        assert_eq!(
            audit_view(Some(&original()), 1, 8),
            ViewEvidence::TableSrvRecorded
        );
    }

    #[test]
    fn root_descriptor_is_not_a_table_at_the_same_offset() {
        assert_eq!(
            audit_view(Some(&original()), 0, 8),
            ViewEvidence::SlotNotTable
        );
    }

    #[test]
    fn a_valid_dword_in_another_table_does_not_match() {
        assert_eq!(
            audit_view(Some(&original()), 2, 8),
            ViewEvidence::OffsetNotRecorded
        );
        assert_eq!(
            audit_view(Some(&original()), 1, 32),
            ViewEvidence::OffsetNotRecorded
        );
    }

    #[test]
    fn uav_is_not_an_srv_even_at_the_right_offset() {
        assert_eq!(
            audit_view(Some(&original()), 1, 16),
            ViewEvidence::NonSrvRecorded
        );
    }

    #[test]
    fn absent_slot_is_not_a_valid_match() {
        assert_eq!(
            audit_view(Some(&original()), 9, 8),
            ViewEvidence::SlotNotRecorded
        );
    }

    #[test]
    fn missing_program_and_other_stage_are_not_matches() {
        assert_eq!(audit_view(None, 1, 8), ViewEvidence::NoOriginalProgram);
        let mut original = original();
        original.stage = HwStage::Ps;
        assert_eq!(audit_view(Some(&original), 1, 8), ViewEvidence::WrongStage);
    }

    #[test]
    fn offset_inside_an_entry_is_not_the_start_of_a_view() {
        assert_eq!(
            audit_view(Some(&original()), 1, 9),
            ViewEvidence::UnalignedDword
        );
    }
}
