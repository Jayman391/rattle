// Windows support shared by the append-only arena and the two evaluators.
// Each reservation has one owner. Growing commits a prefix of that same reservation.
use std::ffi::c_void;

const MEM_COMMIT: u32 = 0x1000;
const MEM_RESERVE: u32 = 0x2000;
const MEM_RELEASE: u32 = 0x8000;
const PAGE_READWRITE: u32 = 4;

#[link(name = "kernel32")]
unsafe extern "system" {
    fn VirtualAlloc(at: *mut c_void, len: usize, kind: u32, protection: u32) -> *mut c_void;
    fn VirtualFree(at: *mut c_void, len: usize, kind: u32) -> i32;
}

pub fn reserve(at: usize, len: usize) -> Option<*mut u8> {
    // SAFETY: MEM_RESERVE cannot replace an existing allocation.
    let p = unsafe {
        VirtualAlloc(
            std::ptr::without_provenance_mut(at),
            len,
            MEM_RESERVE,
            PAGE_READWRITE,
        )
    };
    (!p.is_null()).then_some(p.cast())
}

/// The caller must own the reserved range and commit only within it.
pub unsafe fn commit(at: *mut u8, len: usize) -> bool {
    // SAFETY: caller guarantees ownership. No page is made executable.
    unsafe { VirtualAlloc(at.cast(), len, MEM_COMMIT, PAGE_READWRITE) == at.cast() }
}

/// The caller must own the entire allocation at its original base and have no users left.
pub unsafe fn free(base: *mut u8) {
    // SAFETY: MEM_RELEASE with zero size releases the original reservation in full.
    let ok = unsafe { VirtualFree(base.cast(), 0, MEM_RELEASE) };
    debug_assert_ne!(ok, 0);
}
