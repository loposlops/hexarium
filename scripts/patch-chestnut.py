#!/usr/bin/env python3
"""Chestnut's firmware preparation, adjusted to run inside Hexarium on an iPhone (CHESTNUT_DIR as the argument).

An iPhone app cannot start processes, and Chestnut runs each of a preparation's boots (the keybag, the seal) in a
process of its own. Here they run in this process instead, each on a fresh copy of the engine library (a copy has
its own QEMU globals, and one QEMU starts only once per copy), one after another, on the app's JIT buffer."""
import sys, pathlib
root = pathlib.Path(sys.argv[1])

def sub(rel, *pairs):
    p = root / rel
    t = p.read_text()
    for a, b in pairs:
        n = t.count(a)
        if n != 1:
            sys.exit(f"{rel}: expected one match, found {n}: {a[:70]!r}")
        t = t.replace(a, b)
    p.write_text(t)
    print("patched", rel)

sub("crates/lighttouch-firmware/src/oneshot.rs",
    ("    pub fn machines(&self) -> Result<Vec<DeviceInfo>> {\n",
     "    pub fn machines(&self) -> Result<Vec<DeviceInfo>> {\n"
     "        if let Some(m) = inprocess_machines() {\n            return m;\n        }\n"),
    ("    let mut command = helper.command(argv);\n",
     "    if !INPROCESS_ENGINES.lock().map(|e| e.is_empty()).unwrap_or(true) {\n"
     "        return run_inprocess(argv, serial, stop, stop_pattern, timeout, powerdown, log, during);\n    }\n"
     "    let mut command = helper.command(argv);\n"),
    ("// ---- `firmwarekit oneshot`: the engine in this process\n", r'''// ---- Hexarium: each boot on a fresh copy of the engine library, in this process

/// The engine copies still unused, taken in order; while any are left, every boot runs here.
pub static INPROCESS_ENGINES: std::sync::Mutex<Vec<PathBuf>> = std::sync::Mutex::new(Vec::new());
/// The app's JIT buffer (rw, rx, bytes), handed to each copy before it starts.
pub static INPROCESS_JIT: std::sync::Mutex<Option<(usize, usize, usize)>> = std::sync::Mutex::new(None);

fn inprocess_machines() -> Option<Result<Vec<DeviceInfo>>> {
    let path = INPROCESS_ENGINES.lock().ok()?.first().cloned()?;
    let lib = match load(&path) {
        Ok(l) => l,
        Err(e) => return Some(Err(crate::internal!("{e}"))),
    };
    let Ok(info_at) = (unsafe { lib.get::<unsafe extern "C" fn(i32) -> *const QemuIosDeviceInfo>(b"qemu_ios_device_info_at") })
    else {
        return Some(Err(crate::internal!("the engine has no machine listing")));
    };
    let mut machines = Vec::new();
    for i in 0.. {
        let d = unsafe { info_at(i) };
        if d.is_null() {
            break;
        }
        let d = unsafe { &*d };
        machines.push(serde_json::json!({
            "machine": c_str(d.machine), "board": c_str(d.board), "screenWidth": d.screen_width,
            "screenHeight": d.screen_height, "screenScale": d.screen_scale,
            "defaultOrientation": d.default_orientation, "hasCellular": d.has_cellular,
            "hasUSBHost": d.has_usb_host, "hasCompass": d.has_compass, "panelMin": d.panel_min,
            "panelMaxWidth": d.panel_max_width, "panelMaxHeight": d.panel_max_height,
            "panelWidthStep": d.panel_width_step, "panelMaxPixels": d.panel_max_pixels,
        }));
    }
    std::mem::forget(lib); // listing only: this copy stays unused for a boot
    Some(serde_json::from_value(serde_json::Value::Array(machines)).map_err(|e| crate::internal!("the machine listing: {e}")))
}

#[allow(clippy::too_many_arguments)]
fn run_inprocess(
    argv: &[String],
    serial: &Path,
    stop: Option<&str>,
    stop_pattern: Option<&str>,
    timeout: f64,
    powerdown: Option<Duration>,
    log: &dyn Fn(&str),
    during: Option<Box<dyn FnOnce() -> Result<()> + Send>>,
) -> Result<(OneShot, String)> {
    let failed = |m: String| Error { code: Code::OneshotFailed, message: m, piece: None };
    let path = {
        let mut e = INPROCESS_ENGINES.lock().map_err(|_| failed("engine list".into()))?;
        if e.is_empty() {
            return Err(failed("no unused engine copy is left for another boot".into()));
        }
        e.remove(0)
    };
    log(&format!("one-shot in this process on {}", path.display()));
    let lib = load(&path).map_err(failed)?;
    unsafe {
        let jit = *INPROCESS_JIT.lock().map_err(|_| failed("jit".into()))?;
        if let (Some((rw, rx, n)), Ok(adopt)) = (jit, lib.get::<unsafe extern "C" fn(usize, usize, usize)>(b"hexarium_jit_adopt")) {
            adopt(rw, rx, n);
        }
    }
    let (qemu_main, attach, quit, shutdown) = unsafe {
        (
            *lib.get::<unsafe extern "C" fn(i32, *mut *mut std::ffi::c_char) -> i32>(b"qemu_ios_main").map_err(|e| failed(e.to_string()))?,
            *lib.get::<unsafe extern "C" fn(*const std::ffi::c_void, *const std::ffi::c_void)>(b"qemu_ios_ui_attach").map_err(|e| failed(e.to_string()))?,
            *lib.get::<unsafe extern "C" fn()>(b"qemu_ios_ui_quit").map_err(|e| failed(e.to_string()))?,
            lib.get::<unsafe extern "C" fn() -> i32>(b"qemu_ios_ui_shutdown").ok().map(|f| *f),
        )
    };
    std::mem::forget(lib); // QEMU's threads outlive its main
    let mut args: Vec<String> = argv.to_vec();
    if !args.iter().any(|a| a == "-accel") {
        args.extend(["-accel".to_string(), "tcg,split-wx=on,tb-size=256".to_string()]);
    }
    let (tx, rx) = std::sync::mpsc::channel::<i32>();
    unsafe { attach(std::ptr::null(), std::ptr::null()) };
    std::thread::Builder::new()
        .stack_size(8 << 20)
        .spawn(move || {
            let owned: Vec<CString> = args.iter().map(|a| CString::new(a.as_str()).unwrap_or_default()).collect();
            let mut v: Vec<*mut std::ffi::c_char> = owned.iter().map(|a| a.as_ptr() as *mut _).collect();
            v.push(std::ptr::null_mut());
            let status = unsafe { qemu_main(owned.len() as i32, v.as_mut_ptr()) };
            let _ = tx.send(status);
        })
        .map_err(|e| failed(e.to_string()))?;
    let (failed_tx, failed_rx) = std::sync::mpsc::channel::<Error>();
    let worker = during.map(|f| std::thread::spawn(move || if let Err(e) = f() { let _ = failed_tx.send(e); }));
    let start = Instant::now();
    let (mut marker, mut stopping) = (false, false);
    let (mut asked, mut marker_at): (Option<Instant>, Option<Instant>) = (None, None);
    let status = loop {
        if let Ok(s) = rx.recv_timeout(Duration::from_millis(500)) {
            break s;
        }
        if let Ok(e) = failed_rx.try_recv() {
            unsafe { quit() };
            let _ = rx.recv_timeout(Duration::from_secs(60));
            return Err(e);
        }
        if !marker && (stop.is_some() || stop_pattern.is_some()) {
            let text = read_latin1(serial);
            marker = stop.is_some_and(|s| text.contains(s)) || stop_pattern.is_some_and(|p| pattern_matches(&text.replace('\n', ""), p));
            if marker {
                marker_at = Some(Instant::now());
            }
        }
        if let (Some(delay), Some(at)) = (powerdown, marker_at)
            && at.elapsed() >= delay
            && asked.is_none_or(|t| t.elapsed() >= Duration::from_secs(60))
        {
            asked = Some(Instant::now());
            if let Some(f) = shutdown {
                unsafe { f() };
            }
            log("one-shot: asked the guest to shut down");
        }
        if !stopping && ((marker && powerdown.is_none()) || start.elapsed().as_secs_f64() > timeout) {
            stopping = true;
            unsafe { quit() };
        }
    };
    if let Some(w) = worker {
        let _ = w.join();
    }
    if let Ok(e) = failed_rx.try_recv() {
        return Err(e);
    }
    let r = OneShot { exited: !stopping, exit_code: status, marker, seconds: start.elapsed().as_secs_f64() };
    log(&format!("one-shot: {} after {:.0} s (exit {})", if r.marker { "marker" } else if r.exited { "halted" } else { "timed out" }, r.seconds, r.exit_code));
    Ok((r, read_latin1(serial)))
}

// ---- `firmwarekit oneshot`: the engine in this process
'''))
