// Windows accounts for committed memory immediately. Use the existing small-arena
// growth path and a conservative sizing budget, even on a 64-bit machine.
#[path = "memory.rs"]
mod memory;

pub fn address_space() -> usize {
    1 << 30
}

pub fn map(at: usize, bytes: usize) -> Option<*mut u8> {
    // roomy() chooses a 32 GiB slot for each growable array. The first call
    // starts at its base. Later calls extend only the owned, contiguous prefix.
    const SLOT: u64 = 1 << 35;
    let offset = at as u64 % SLOT;
    if offset != 0 {
        if bytes as u64 > SLOT - offset {
            return None;
        }
        let p = std::ptr::with_exposed_provenance_mut(at);
        // SAFETY: only Words::reach and Cells::wider pass interior addresses.
        return unsafe { memory::commit(p, bytes) }.then_some(p);
    }
    let size = if at == 0 {
        bytes
    } else {
        usize::try_from(SLOT).ok()?
    };
    if bytes == 0 || bytes > size {
        return None;
    }
    let p = memory::reserve(at, size)?;
    // SAFETY: this is a fresh reservation with room for the initial prefix.
    if unsafe { memory::commit(p, bytes) } {
        p.expose_provenance();
        Some(p)
    } else {
        // SAFETY: no reference escaped.
        unsafe { memory::free(p) };
        None
    }
}

pub unsafe fn munmap(p: *mut u8, _bytes: usize) {
    // SAFETY: called by the sole owner when dropping the entire array.
    unsafe { memory::free(p) };
}
