//! Development check from a Mac: connects to a phone over the network with a RemotePairing file and runs steps.
//! usage: skydive-probe <ip> <pairing file> [steps...]
//! Steps: services | copy:<text> | home | switcher | sleep:<ms> | tap:<x>,<y> | swipe:<x1>,<y1>,<x2>,<y2>
//!        | touch:<x>,<y> (finger down or moved, left down) | lift:<x>,<y> (finger up) | stroke:<x>,<y>,<ms>,<x>,<y>,<ms>...
//!        | press:<hex usage> | down:<hex> | up:<hex> | button:<hex page>,<hex usage>
//!        | shot:<file.png> | shots:<count>
//! Coordinates are 0-65535.

use skydive_direct::link::Link;
use std::time::{Duration, Instant};

#[tokio::main]
async fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.len() < 3 {
        eprintln!("usage: skydive-probe <ip> <pairing file> [steps...]");
        std::process::exit(2);
    }
    let started = Instant::now();
    let mut link = match Link::open(args[1].parse().expect("ip"), &args[2]).await {
        Ok(l) => l,
        Err(e) => {
            eprintln!("failed: {e}");
            std::process::exit(1);
        }
    };
    eprintln!("connected in {} ms", started.elapsed().as_millis());
    for step in args.iter().skip(3) {
        let (name, rest) = step.split_once(':').unwrap_or((step, ""));
        let hex = matches!(name, "down" | "up" | "press" | "button");
        let n: Vec<u32> = rest.split(',').filter_map(|v| if hex { u32::from_str_radix(v, 16).ok() } else { v.parse().ok() }).collect();
        let result = match (name, n.as_slice()) {
            ("services", _) => {
                for name in link.services() {
                    println!("{name}");
                }
                Ok(())
            }
            ("copy", _) => link.copy(rest).await,
            ("home", _) => link.button(0x0C, 0x40, 1).await,
            ("switcher", _) => link.button(0x0C, 0x40, 2).await,
            ("sleep", [ms]) => {
                tokio::time::sleep(Duration::from_millis(*ms as u64)).await;
                Ok(())
            }
            ("touch", [x, y]) => link.touch(true, *x as u16, *y as u16).await,
            ("lift", [x, y]) => link.touch(false, *x as u16, *y as u16).await,
            ("tap", [x, y]) => link.stroke(&[(*x as u16, *y as u16, 0), (*x as u16, *y as u16, 60)]).await,
            ("swipe", [x1, y1, x2, y2]) => {
                let mid = (((x1 + x2) / 2) as u16, ((y1 + y2) / 2) as u16, 150);
                link.stroke(&[(*x1 as u16, *y1 as u16, 0), mid, (*x2 as u16, *y2 as u16, 300)]).await
            }
            ("stroke", points) if !points.is_empty() && points.len() % 3 == 0 => {
                let points: Vec<(u16, u16, u32)> = points.chunks(3).map(|p| (p[0] as u16, p[1] as u16, p[2])).collect();
                link.stroke(&points).await
            }
            ("button", [page, usage]) => link.button(*page as u16, *usage as u16, 1).await,
            ("down", [u]) => link.key(*u as u16, true).await,
            ("up", [u]) => link.key(*u as u16, false).await,
            ("press", [u]) => {
                let down = link.key(*u as u16, true).await;
                tokio::time::sleep(Duration::from_millis(20)).await;
                down.and(link.key(*u as u16, false).await)
            }
            ("shot", _) => {
                // The phone takes one screenshot at a time, and a running session takes them all the time.
                let mut shot = link.screenshot().await;
                for _ in 0..40 {
                    if !matches!(&shot, Err(e) if e.contains("already in progress")) {
                        break;
                    }
                    tokio::time::sleep(Duration::from_millis(60)).await;
                    shot = link.screenshot().await;
                }
                shot.and_then(|png| std::fs::write(rest, png).map_err(|e| e.to_string()))
            }
            ("shots", [count]) => {
                let t = Instant::now();
                let mut bytes = 0;
                let mut result = Ok(());
                for _ in 0..*count {
                    match link.screenshot().await {
                        Ok(jpeg) => bytes += jpeg.len(),
                        Err(e) => {
                            result = Err(e);
                            break;
                        }
                    }
                }
                eprintln!("{count} screenshots in {} ms, {} bytes each", t.elapsed().as_millis(), bytes / (*count).max(1) as usize);
                result
            }
            _ => Err("unknown step".into()),
        };
        if let Err(e) = result {
            eprintln!("{step}: {e}");
        }
    }
}
