//! fs-scale: format and check an ext4 filesystem of a given size on a sparse
//! in-memory device, and report time, RAM and the bytes actually written
//! (stormcos#91). The device keeps only blocks that were written with
//! something other than zeroes, so a 1 PiB filesystem costs what its
//! metadata costs, and no host filesystem's size limit applies.
//!
//!   fs-scale <size> [--inode-ratio N] [--no-journal] [--journal-blocks N]
//!   size: 16T, 64T, 256T, 1P (binary units)
//!
//! Prints one JSON object. Run each size in its own process: peak RSS
//! (VmHWM) is per process.

use std::collections::HashMap;
use std::sync::Mutex;
use std::time::Instant;

use mkfs_ext4::device::BlockDevice;
use mkfs_ext4::error::Result;
use mkfs_ext4::format::format;
use mkfs_ext4::fsck::{self, FsckOptions};
use mkfs_ext4::params::{JournalSize, Params, Profile};

const BS: u64 = 4096;
const SHARDS: usize = 256;

struct Sparse {
    size: u64,
    shards: Vec<Mutex<HashMap<u64, Box<[u8]>>>>,
}

impl Sparse {
    fn new(size: u64) -> Self {
        Self { size, shards: (0..SHARDS).map(|_| Mutex::new(HashMap::new())).collect() }
    }
    fn shard(&self, blk: u64) -> &Mutex<HashMap<u64, Box<[u8]>>> {
        &self.shards[(blk as usize) % SHARDS]
    }
    fn stored_blocks(&self) -> u64 {
        self.shards.iter().map(|s| s.lock().unwrap().len() as u64).sum()
    }
}

#[async_trait::async_trait]
impl BlockDevice for Sparse {
    fn size(&self) -> u64 {
        self.size
    }
    fn logical_sector_size(&self) -> u32 {
        4096
    }
    async fn read_at(&self, offset: u64, buf: &mut [u8]) -> Result<()> {
        let mut done = 0usize;
        while done < buf.len() {
            let pos = offset + done as u64;
            let (blk, off) = (pos / BS, (pos % BS) as usize);
            let n = (BS as usize - off).min(buf.len() - done);
            match self.shard(blk).lock().unwrap().get(&blk) {
                Some(b) => buf[done..done + n].copy_from_slice(&b[off..off + n]),
                None => buf[done..done + n].fill(0),
            }
            done += n;
        }
        Ok(())
    }
    async fn write_at(&self, offset: u64, buf: &[u8]) -> Result<()> {
        let mut done = 0usize;
        while done < buf.len() {
            let pos = offset + done as u64;
            let (blk, off) = (pos / BS, (pos % BS) as usize);
            let n = (BS as usize - off).min(buf.len() - done);
            let src = &buf[done..done + n];
            let mut m = self.shard(blk).lock().unwrap();
            if let Some(b) = m.get_mut(&blk) {
                b[off..off + n].copy_from_slice(src);
            } else if src.iter().any(|&x| x != 0) {
                let mut b = vec![0u8; BS as usize].into_boxed_slice();
                b[off..off + n].copy_from_slice(src);
                m.insert(blk, b);
            }
            done += n;
        }
        Ok(())
    }
    async fn flush(&self) -> Result<()> {
        Ok(())
    }
    async fn write_zeroes(&self, offset: u64, len: u64) -> Result<()> {
        // Sparse: zeroing forgets whole blocks and zeroes partial ends.
        let (first, last) = (offset / BS, (offset + len).div_ceil(BS));
        for blk in first..last {
            let (s, e) = ((blk * BS).max(offset), ((blk + 1) * BS).min(offset + len));
            let mut m = self.shard(blk).lock().unwrap();
            if e - s == BS {
                m.remove(&blk);
            } else if let Some(b) = m.get_mut(&blk) {
                b[(s - blk * BS) as usize..(e - blk * BS) as usize].fill(0);
            }
        }
        Ok(())
    }
}

// fsck::check takes the device by value.
struct Shared<'a>(&'a Sparse);
#[async_trait::async_trait]
impl BlockDevice for Shared<'_> {
    fn size(&self) -> u64 { self.0.size() }
    fn logical_sector_size(&self) -> u32 { self.0.logical_sector_size() }
    async fn read_at(&self, o: u64, b: &mut [u8]) -> Result<()> { self.0.read_at(o, b).await }
    async fn write_at(&self, o: u64, b: &[u8]) -> Result<()> { self.0.write_at(o, b).await }
    async fn flush(&self) -> Result<()> { self.0.flush().await }
    async fn write_zeroes(&self, o: u64, l: u64) -> Result<()> { self.0.write_zeroes(o, l).await }
}

fn parse_size(s: &str) -> u64 {
    let (n, m) = s.split_at(s.len() - 1);
    let mul: u64 = match m {
        "G" => 1 << 30,
        "T" => 1 << 40,
        "P" => 1 << 50,
        _ => panic!("size like 16T or 1P"),
    };
    n.parse::<u64>().expect("size") * mul
}

fn vm_hwm_kib() -> u64 {
    std::fs::read_to_string("/proc/self/status")
        .ok()
        .and_then(|s| s.lines().find(|l| l.starts_with("VmHWM:")).map(String::from))
        .and_then(|l| l.split_whitespace().nth(1).and_then(|v| v.parse().ok()))
        .unwrap_or(0)
}

#[tokio::main]
async fn main() {
    let args: Vec<String> = std::env::args().collect();
    let label = args.get(1).expect("usage: fs-scale <size> [--inode-ratio N] [--no-journal] [--journal-blocks N]");
    let size = parse_size(label);
    let mut params = Params::new(Profile::Ext4);
    params.block_size = Some(BS as u32);
    params.sector_size = Some(4096);
    params.zeroed_medium = true;
    params.lazy_itable_init = true;
    let mut i = 2;
    while i < args.len() {
        match args[i].as_str() {
            "--inode-ratio" => { params.inode_ratio = Some(args[i + 1].parse().unwrap()); i += 1; }
            "--no-journal" => params.journal = JournalSize::None,
            "--journal-blocks" => { params.journal = JournalSize::Blocks(args[i + 1].parse().unwrap()); i += 1; }
            a => panic!("unknown argument {a}"),
        }
        i += 1;
    }
    let dev = Sparse::new(size);

    let t = Instant::now();
    let fmt = format(&dev, &params).await;
    let mkfs_s = t.elapsed().as_secs_f64();
    let mkfs_rss = vm_hwm_kib();
    let written = dev.stored_blocks() * BS;
    let fmt = match fmt {
        Ok(r) => r,
        Err(e) => {
            println!("{{\"size\":\"{label}\",\"mkfs_error\":{:?},\"mkfs_s\":{mkfs_s:.2}}}", e.to_string());
            return;
        }
    };

    // The format's own line first, flushed, so a checker that dies at this size
    // (1 PiB: fsck's one-bit-per-block map, mkfs.ext4.rs#11) still leaves what
    // the format took.
    println!(
        "{{\"stage\":\"mkfs\",\"size\":\"{label}\",\"groups\":{},\"inodes\":{},\"mkfs_s\":{mkfs_s:.2},\
         \"metadata_written\":{written},\"mkfs_rss_kib\":{mkfs_rss}}}",
        fmt.group_count, fmt.inodes_count
    );
    use std::io::Write;
    let _ = std::io::stdout().flush();

    let t = Instant::now();
    let ck = fsck::check(Shared(&dev), &FsckOptions { repair: false, force: true, preen: false }).await;
    let fsck_s = t.elapsed().as_secs_f64();
    let (fsck_ok, fsck_err) = match &ck {
        Ok(r) => (r.is_clean(), String::new()),
        Err(e) => (false, e.to_string()),
    };
    println!(
        "{{\"size\":\"{label}\",\"bytes\":{size},\"blocks\":{},\"groups\":{},\"inodes\":{},\"journal_blocks\":{},\
         \"mkfs_s\":{mkfs_s:.2},\"metadata_written\":{written},\"mkfs_rss_kib\":{mkfs_rss},\
         \"fsck_s\":{fsck_s:.2},\"fsck_clean\":{fsck_ok},\"fsck_error\":{:?},\"peak_rss_kib\":{}}}",
        fmt.blocks_count, fmt.group_count, fmt.inodes_count, fmt.journal_blocks, fsck_err, vm_hwm_kib()
    );
}
