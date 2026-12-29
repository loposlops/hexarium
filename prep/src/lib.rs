//! Hexarium's C entry to Chestnut's `firmwarekit create`: an IPSW in, a device folder out (kboot.bin, nand,
//! device.lock.json), with the preparation's boots on copies of the engine library in this process.
use lighttouch_firmware::create::{self, Options};
use lighttouch_firmware::entry::Entry;
use lighttouch_firmware::oneshot::{Helper, INPROCESS_ENGINES, INPROCESS_JIT};
use lighttouch_firmware::progress::{Emit, Event};
use std::ffi::{CStr, CString, c_char, c_void};
use std::path::PathBuf;
use std::sync::Arc;

/// The catalog this build of Chestnut ships, for the app to read the entries it offers.
#[unsafe(no_mangle)]
pub extern "C" fn hexprep_catalog() -> *const c_char {
    static C: std::sync::OnceLock<CString> = std::sync::OnceLock::new();
    C.get_or_init(|| CString::new(lighttouch_catalog::catalog::CATALOG_JSON).unwrap_or_default()).as_ptr()
}

fn s(p: *const c_char) -> Option<String> {
    if p.is_null() { None } else { Some(unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()).filter(|v| !v.is_empty()) }
}

/// Prepares entry `id` (e.g. n90ap-10B329) from `ipsw` into `out`. `engines`: the engine copies for the boots,
/// NUL-separated, ending in an empty string. `jit`: the app's JIT buffer. Each event is one line of JSON, as
/// `firmwarekit create` prints them; the last is "done" or "error". Blocking: call from a thread of its own.
#[unsafe(no_mangle)]
pub extern "C" fn hexprep_create(
    id: *const c_char,
    ipsw: *const c_char,
    out: *const c_char,
    cache: *const c_char,
    guest_tools: *const c_char,
    engines: *const c_char,
    jit_rw: usize,
    jit_rx: usize,
    jit_size: usize,
    jailbreak: bool,
    language: *const c_char,
    event: extern "C" fn(*const c_char, *mut c_void),
    ctx: *mut c_void,
) -> i32 {
    let ctx = ctx as usize;
    let emit: Emit = Arc::new(move |e: Event| {
        let line = CString::new(e.json()).unwrap_or_default();
        event(line.as_ptr(), ctx as *mut c_void);
    });
    let mut list = Vec::new();
    let mut p = engines;
    while !p.is_null() {
        let one = unsafe { CStr::from_ptr(p) };
        if one.to_bytes().is_empty() {
            break;
        }
        list.push(PathBuf::from(one.to_string_lossy().into_owned()));
        p = unsafe { p.add(one.to_bytes().len() + 1) };
    }
    if let Ok(mut e) = INPROCESS_ENGINES.lock() {
        *e = list;
    }
    if let Ok(mut j) = INPROCESS_JIT.lock() {
        *j = (jit_size > 0).then_some((jit_rw, jit_rx, jit_size));
    }
    let setup = || -> lighttouch_firmware::error::Result<Options> {
        let out = PathBuf::from(s(out).unwrap_or_default());
        std::fs::create_dir_all(&out)?;
        let catalog = out.join(".catalog.json");
        std::fs::write(&catalog, lighttouch_catalog::catalog::CATALOG_JSON)?;
        let mut entry = Entry::load_from_catalog(&catalog, &s(id).unwrap_or_default())?;
        let _ = std::fs::remove_file(&catalog);
        if jailbreak && let Some(r) = entry.recipe.as_mut() {
            r.options.insert("jailbreak".into(), true);
        }
        Ok(Options {
            entry,
            ipsw: PathBuf::from(s(ipsw).unwrap_or_default()),
            out,
            seed: None,
            helper: Helper::new(Some(std::path::Path::new("hexarium-inprocess")))?,
            helper_path: PathBuf::from("Hexarium"),
            cache: s(cache).map(PathBuf::from),
            guest_tools: PathBuf::from(s(guest_tools).unwrap_or_default()),
            sibling: None,
            stop_after_volumes: false,
            built_listing: false,
            language: s(language),
            keyboards: None,
            bootrom: None,
            apps: Vec::new(),
            no_game_center: false,
            unchecked_ipsw: false,
        })
    };
    let options = match setup() {
        Ok(o) => o,
        Err(e) => {
            emit(Event::error(&e));
            return 1;
        }
    };
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| create::create(options, emit.clone()))) {
        Ok(Ok(())) => 0,
        Ok(Err(e)) => {
            emit(Event::error(&e));
            1
        }
        Err(panic) => {
            let why = panic.downcast_ref::<String>().cloned().or_else(|| panic.downcast_ref::<&str>().map(|s| s.to_string()));
            emit(Event::error(&lighttouch_firmware::internal!("{}", why.unwrap_or_else(|| "a preparation step failed".into()))));
            1
        }
    }
}
