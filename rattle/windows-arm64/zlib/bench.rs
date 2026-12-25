//! Native zlib-format comparison. Each invocation does a single warm repeat.
use std::{env, fs, path::Path, time::Instant};

unsafe extern "C" {
    fn prepare(level: i32) -> i32;
    fn finish();
    fn baseline(
        fast: i32,
        level: i32,
        src: *const u8,
        len: usize,
        dst: *mut u8,
        room: usize,
    ) -> usize;
}

#[derive(Clone, Copy, Debug)]
enum Codec {
    Faster,
    LeanZip,
    Zlib,
    Libdeflate,
}
use Codec::*;
const ALL: [Codec; 4] = [Faster, LeanZip, Zlib, Libdeflate];
const ROOM: usize = 64 << 20;

impl Codec {
    fn run(self, level: Option<u8>, input: &[u8], out: &mut [u8]) -> Option<usize> {
        match (self, level) {
            (Faster, Some(l)) => Some(zip::compress(input, l, out)),
            (LeanZip, Some(l)) => Some(lean_zip::compress(input, l, out)),
            (Faster, None) => zip::decompress(input, out).ok(),
            (LeanZip, None) => lean_zip::decompress(input, out).ok(),
            (Zlib | Libdeflate, _) => {
                // Both libraries have been initialized for this level. The two
                // slices are disjoint and the driver never runs concurrently.
                let n = unsafe {
                    baseline(
                        matches!(self, Libdeflate) as i32,
                        level.unwrap_or(0).into(),
                        input.as_ptr(),
                        input.len(),
                        out.as_mut_ptr(),
                        out.len(),
                    )
                };
                (n <= out.len()).then_some(n)
            }
        }
    }
}

fn check(data: &[u8], level: u8, encoded: &mut [u8], decoded: &mut [u8]) {
    for encoder in ALL {
        let n = encoder.run(Some(level), data, encoded).unwrap();
        let stream = &mut encoded[..n];
        for decoder in ALL {
            decoded[..data.len()].fill(0xa5);
            let len = decoder.run(None, stream, decoded).unwrap();
            assert!(decoded[..len] == *data, "{encoder:?} -> {decoder:?}");
            stream[n - 1] ^= 1;
            assert_eq!(
                decoder.run(None, stream, decoded),
                None,
                "{decoder:?} checksum"
            );
            stream[n - 1] ^= 1;
        }
    }
}

fn main() {
    let args: Vec<_> = env::args().collect();
    let mut files: Vec<_> = fs::read_to_string(&args[1])
        .unwrap()
        .lines()
        .map(String::from)
        .collect();
    let trial: usize = args[2].parse().unwrap();
    let level: u8 = args[3].parse().unwrap();
    assert!(matches!(level, 1..=9));
    assert_ne!(unsafe { prepare(level.into()) }, 0);
    let mut encoded = vec![1; ROOM];
    let mut decoded = vec![1; ROOM];

    // Warm up on separate inputs, exercising multi-block and incompressible data.
    let mut state = 1234567u32;
    let noise: Vec<_> = (0..131073)
        .map(|_| {
            state = state.wrapping_mul(1664525).wrapping_add(1013904223);
            (state >> 24) as u8
        })
        .collect();
    for size in [0, 1, 15, 32, 32768, 65535, 65536, noise.len()] {
        check(&noise[..size], level, &mut encoded, &mut decoded);
    }
    check(&b"abc123".repeat(30000), level, &mut encoded, &mut decoded);

    let offset = trial % files.len();
    files.rotate_left(offset);
    for (index, path) in files.iter().enumerate() {
        let name = Path::new(path).file_name().unwrap().to_str().unwrap();
        let data = fs::read(path).unwrap();
        let size = data.len();
        assert!(size > 0 && zip::compress_bound(size) <= ROOM);
        let mut order = ALL;
        order.rotate_left((trial + index) % ALL.len());
        for encoder in order {
            let start = Instant::now();
            let n = encoder.run(Some(level), &data, &mut encoded).unwrap();
            let ns = start.elapsed().as_nanos();
            println!("{trial},{name},{size},{n},{level},{encoder:?},encode,{encoder:?},{ns}");
            let stream = &encoded[..n];
            let mut readers = ALL;
            readers.rotate_left((trial + index + encoder as usize) % ALL.len());
            for decoder in readers {
                decoded[..size].fill(0xa5);
                let start = Instant::now();
                let len = decoder.run(None, stream, &mut decoded).unwrap();
                let ns = start.elapsed().as_nanos();
                assert!(decoded[..len] == data, "{name}: {encoder:?} -> {decoder:?}");
                println!("{trial},{name},{size},{n},{level},{encoder:?},decode,{decoder:?},{ns}");
            }
        }
    }
    unsafe { finish() };
}
