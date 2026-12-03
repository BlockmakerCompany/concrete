// Zero-copy Concrete SHM consumer (Rust reference implementation).
//
// Opens /dev/shm/concrete.data with O_RDONLY (std::fs, O_CLOEXEC by
// default), memory-maps the 4 KB slab (PROT_READ, MAP_SHARED) through
// direct libc bindings, and prints every 64-byte block whose payload
// changes. No locks, no writes, no network, zero external crates.
//
// Usage:
//   cargo run --manifest-path examples/consumers/rust/Cargo.toml -- --once
use std::env;
use std::fs::File;
use std::os::fd::AsRawFd;
use std::ptr;
use std::thread;
use std::time::Duration;

const SLAB_PATH: &str = "/dev/shm/concrete.data";
const SLAB_SIZE: usize = 4096;
const BLOCK_SIZE: usize = 64;
const BLOCK_COUNT: usize = SLAB_SIZE / BLOCK_SIZE;

const PROT_READ: i32 = 0x1;
const MAP_SHARED: i32 = 0x01;

extern "C" {
    fn mmap(
        addr: *mut u8,
        len: usize,
        prot: i32,
        flags: i32,
        fd: i32,
        offset: isize,
    ) -> *mut u8;
    fn munmap(addr: *mut u8, len: usize) -> i32;
}

fn main() {
    let once = env::args().any(|a| a == "--once");
    let interval_ms: u64 = env::args()
        .skip_while(|a| a != "--interval-ms")
        .nth(1)
        .and_then(|v| v.parse().ok())
        .unwrap_or(20);

    let file = File::open(SLAB_PATH)
        .unwrap_or_else(|e| panic!("open({SLAB_PATH}) failed: {e} (is the Concrete engine running?)"));

    // Wait until the engine has created the 4 KB slab.
    loop {
        if file.metadata().expect("fstat").len() > 0 {
            break;
        }
        thread::sleep(Duration::from_millis(10));
    }

    let fd = file.as_raw_fd();
    let base = unsafe { mmap(ptr::null_mut(), SLAB_SIZE, PROT_READ, MAP_SHARED, fd, 0) };
    if base as isize == -1 {
        panic!(
            "mmap failed (errno {})",
            std::io::Error::last_os_error().raw_os_error().unwrap_or(0)
        );
    }
    let slab = unsafe { std::slice::from_raw_parts(base, SLAB_SIZE) };

    println!("reader: mapped {SLAB_PATH} ({SLAB_SIZE} bytes, PROT_READ)");

    let block_text = |i: usize| -> &[u8] {
        let b = &slab[i * BLOCK_SIZE..(i + 1) * BLOCK_SIZE];
        let end = b.iter().rposition(|&c| c != 0).map_or(0, |p| p + 1);
        &b[..end]
    };

    let mut snapshot: Vec<Vec<u8>> = (0..BLOCK_COUNT)
        .map(|i| block_text(i).to_vec())
        .collect();
    for (i, payload) in snapshot.iter().enumerate() {
        if !payload.is_empty() {
            println!("BLOCK {i} = {}", String::from_utf8_lossy(payload));
        }
    }
    if once {
        unsafe {
            munmap(base, SLAB_SIZE);
        }
        return;
    }

    loop {
        thread::sleep(Duration::from_millis(interval_ms));
        for i in 0..BLOCK_COUNT {
            let payload = block_text(i);
            if payload != snapshot[i] {
                snapshot[i] = payload.to_vec();
                println!("BLOCK {i} = {}", String::from_utf8_lossy(payload));
            }
        }
    }
}
