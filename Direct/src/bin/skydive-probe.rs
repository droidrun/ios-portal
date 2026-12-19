//! Development check from a Mac: connects to a phone over the network with a RemotePairing file, saves the
//! screen stream as raw HEVC, and optionally runs input steps. usage: skydive-probe <ip> <pairing file> <out.h265> [seconds] [steps...]

use skydive_direct::link::{FrameSink, Link};
use std::io::Write;
use std::sync::{Arc, Mutex};
use std::time::Duration;

#[tokio::main]
async fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.len() < 4 {
        eprintln!("usage: skydive-probe <ip> <pairing file> <out.h265> [seconds] [steps...]");
        std::process::exit(2);
    }
    let seconds: u64 = args.get(4).and_then(|s| s.parse().ok()).unwrap_or(3);
    let file = Arc::new(Mutex::new((std::fs::File::create(&args[3]).expect("output file"), 0usize, 0usize)));
    let out = file.clone();
    let sink: FrameSink = Arc::new(move |picture: &[u8]| {
        let mut f = out.lock().unwrap();
        let _ = f.0.write_all(picture);
        f.1 += 1;
        f.2 += picture.len();
    });
    let mut link = match Link::open(args[1].parse().expect("ip"), &args[2], sink).await {
        Ok(l) => l,
        Err(e) => {
            eprintln!("failed: {e}");
            std::process::exit(1);
        }
    };
    // Steps: home | sleep:<ms> | tap:<x>,<y> | swipe:<x1>,<y1>,<x2>,<y2> | down:<hex usage> | up:<hex usage> | press:<hex usage>
    for step in args.iter().skip(5) {
        let (name, rest) = step.split_once(':').unwrap_or((step, ""));
        let n: Vec<u32> = rest.split(',').filter_map(|v| if name == "down" || name == "up" || name == "press" { u32::from_str_radix(v, 16).ok() } else { v.parse().ok() }).collect();
        let result = match (name, n.as_slice()) {
            ("home", _) => link.button(0x0C, 0x40).await,
            ("sleep", [ms]) => { tokio::time::sleep(Duration::from_millis(*ms as u64)).await; Ok(()) }
            ("tap", [x, y]) => link.stroke(&[(*x as u16, *y as u16, 0), (*x as u16, *y as u16, 60)]).await,
            ("swipe", [x1, y1, x2, y2]) => link.stroke(&[(*x1 as u16, *y1 as u16, 0), (((x1 + x2) / 2) as u16, ((y1 + y2) / 2) as u16, 150), (*x2 as u16, *y2 as u16, 300)]).await,
            ("down", [u]) => link.key(*u as u16, true).await,
            ("up", [u]) => link.key(*u as u16, false).await,
            ("press", [u]) => { let r = link.key(*u as u16, true).await; tokio::time::sleep(Duration::from_millis(20)).await; r.and(link.key(*u as u16, false).await) }
            _ => Err("unknown step".into()),
        };
        if let Err(e) = result { eprintln!("{step}: {e}") }
    }
    tokio::time::sleep(Duration::from_secs(seconds)).await;
    link.close().await;
    if std::env::var("PROBE_REOPEN").is_ok() {
        eprintln!("{} pictures before reopening", file.lock().unwrap().1);
        let out = file.clone();
        let sink: FrameSink = Arc::new(move |picture: &[u8]| {
            let mut f = out.lock().unwrap();
            f.1 += 1;
            f.2 += picture.len();
        });
        match Link::open(args[1].parse().expect("ip"), &args[2], sink).await {
            Ok(l) => {
                tokio::time::sleep(Duration::from_secs(seconds)).await;
                l.close().await;
            }
            Err(e) => eprintln!("reopen failed: {e}"),
        }
    }
    let f = file.lock().unwrap();
    eprintln!("{} pictures, {} bytes in {seconds} s", f.1, f.2);
}
