//! Private offline test. The F10 thread only changes a request. Native
//! wardrobe calls and all instance tracking run on the title's update thread.
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::time::{Duration, Instant};

use larp_hle::lucia_wardrobe::{self as menu, Action, Control, Ped, Status};

unsafe extern "C" {
    fn cnf_lucia_verify(base: usize) -> i32;
    fn cnf_lucia_find(base: usize, id: *mut u64) -> i32;
    fn cnf_lucia_clothes_listed(base: usize, id: *const u64) -> i32;
    fn cnf_lucia_change(base: usize, id: *const u64, restore: i32) -> i32;
    fn cnf_lucia_exists(base: usize, id: *const u64) -> i32;
    fn cnf_lucia_trace_ped(base: usize, id: *const u64) -> usize;
    fn cnf_lucia_commit_draft(
        base: usize,
        source: usize,
        key: u32,
        context: usize,
        ped: usize,
        original: usize,
    ) -> i32;
    fn cnf_lucia_trace_stack(frames: *mut usize, limit: u32) -> u16;
}

struct Session {
    control: Control,
    last: Option<Instant>,
    observed: Option<&'static str>,
    last_target: Option<(usize, Ped)>,
    restore_check: Option<(Ped, Instant)>,
    replay_stop: Option<Instant>,
}

static IMAGE: AtomicUsize = AtomicUsize::new(0);
static SESSION: Mutex<Session> = Mutex::new(Session {
    control: Control { changed: None },
    last: None,
    observed: None,
    last_target: None,
    restore_check: None,
    replay_stop: None,
});

// Diagnostic, not a wardrobe override. Both hooks pass all arguments through
// and observe only requests for the persistent Lucia instance sampled by tick.
static TRACE_PED: AtomicUsize = AtomicUsize::new(0);
static TRACE_APPLY: AtomicUsize = AtomicUsize::new(0);
static TRACE_DELTA: AtomicUsize = AtomicUsize::new(0);

fn trace_event(kind: &str, ped: usize) {
    if ped == 0 || TRACE_PED.load(Ordering::Acquire) != ped {
        return;
    }
    let base = IMAGE.load(Ordering::Acquire);
    let mut frames = [0usize; 16];
    let count = unsafe { cnf_lucia_trace_stack(frames.as_mut_ptr(), frames.len() as u32) } as usize;
    let callers = frames[..count.min(frames.len())]
        .iter()
        .filter_map(|pc| pc.checked_sub(base).filter(|rva| *rva < 0x5f41000))
        .collect::<Vec<_>>();
    tracing::info!(kind, callers = ?callers, "wardrobe trace: game requested an appearance update");
}

extern "system" fn trace_apply(ped: usize, inv: u32, success: usize, fail: usize) -> u32 {
    trace_event("apply inventory", ped);
    let original: extern "system" fn(usize, u32, usize, usize) -> u32 =
        unsafe { std::mem::transmute(TRACE_APPLY.load(Ordering::Acquire)) };
    original(ped, inv, success, fail)
}

extern "system" fn trace_delta(ped: usize, changes: usize) -> usize {
    trace_event("rebuild delta", ped);
    let original: extern "system" fn(usize, usize) -> usize =
        unsafe { std::mem::transmute(TRACE_DELTA.load(Ordering::Acquire)) };
    original(ped, changes)
}

static COMMIT_LOOK: AtomicUsize = AtomicUsize::new(0);
static FILTERED_PED: AtomicUsize = AtomicUsize::new(0);
static LOG_COMMITS: AtomicBool = AtomicBool::new(false);

extern "system" fn trace_commit(source: usize, key: u32, context: usize) {
    let entry = COMMIT_LOOK.load(Ordering::Acquire);
    let original: extern "system" fn(usize, u32, usize) = unsafe { std::mem::transmute(entry) };
    let base = IMAGE.load(Ordering::Acquire);
    let ped = TRACE_PED.load(Ordering::Acquire);
    if base != 0 && ped != 0 && menu::wanted() {
        let hidden = unsafe { cnf_lucia_commit_draft(base, source, key, context, ped, entry) };
        if hidden > 0 {
            FILTERED_PED.store(ped, Ordering::Release);
            if LOG_COMMITS.load(Ordering::Relaxed) {
                tracing::info!(hidden, "wardrobe trace: filtered cooked appearance draft");
            }
        }
    } else {
        original(source, key, context);
    }
}

fn install_filter(base: usize) -> bool {
    // All displaced instructions are whole pushes, with no branches or
    // RIP-relative operands. The title has not run yet.
    let bytes = [
        0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54, 0x56, 0x57, 0x55, 0x53,
    ];
    match unsafe {
        larp_loader::detour(
            base + 0x27a7450,
            &bytes,
            &[],
            trace_commit as *const () as usize,
            &COMMIT_LOOK,
        )
    } {
        Ok(()) => {
            tracing::info!("wardrobe: verified appearance filter installed");
            true
        }
        Err(error) => {
            tracing::warn!(%error, "wardrobe: appearance filter unavailable");
            false
        }
    }
}

fn install_trace(base: usize) {
    for (rva, bytes, hook, original) in [
        (
            0x27782f0,
            &[
                0x41, 0x56, 0x56, 0x57, 0x55, 0x53, 0x48, 0x81, 0xec, 0x80, 0, 0, 0,
            ][..],
            trace_apply as *const () as usize,
            &TRACE_APPLY,
        ),
        (
            0x2798b60,
            &[
                0x55, 0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54, 0x56, 0x57, 0x53,
            ][..],
            trace_delta as *const () as usize,
            &TRACE_DELTA,
        ),
    ] {
        match unsafe { larp_loader::detour(base + rva, bytes, &[], hook, original) } {
            Ok(()) => tracing::info!(rva, "wardrobe trace: verified observer installed"),
            Err(error) => tracing::warn!(rva, %error, "wardrobe trace: observer unavailable"),
        }
    }
}

fn observed(session: &mut Session, text: &'static str) {
    if session.observed.replace(text) != Some(text) {
        tracing::info!(state = text, "wardrobe: update state");
    }
}

pub fn verified(hash: &str, base: usize) -> bool {
    if std::env::var("CNF_LUCIA_WARDROBE").as_deref() != Ok("1")
        || hash != "b99f876b74d4a77f03af5f878223b27bd647b5c35a79d5decd9f716504239e93"
    {
        return false;
    }
    // SAFETY: the title image at base has exactly the verified hash.
    // The shim does not call any game routine during verification.
    unsafe { cnf_lucia_verify(base) == 1 }
}

pub fn install(hash: &str, base: usize) {
    if !verified(hash, base) || !crate::hooks::ingame_tick_hooked() {
        tracing::warn!("wardrobe: build or update hook not verified, F10 switch unavailable");
        return;
    }
    if !install_filter(base) {
        return;
    }
    IMAGE.store(base, Ordering::Release);
    menu::enable();
    if std::env::var("CNF_LUCIA_TRACE").as_deref() == Ok("1") {
        install_trace(base);
        LOG_COMMITS.store(true, Ordering::Relaxed);
    }
    // Only the copied-profile replay launcher supplies this test input.
    if let Some(seconds) = std::env::var("CNF_LUCIA_REPLAY_SECONDS")
        .ok()
        .and_then(|s| s.parse::<u64>().ok())
        .filter(|s| (1..=120).contains(s))
        && let Ok(mut session) = SESSION.lock()
    {
        session.replay_stop = Some(Instant::now() + Duration::from_secs(seconds));
        LOG_COMMITS.store(true, Ordering::Relaxed);
        menu::ask(true);
        tracing::info!(seconds, "wardrobe replay: switch enabled");
    } else {
        tracing::info!("wardrobe: verified the private F10 switch (off at startup)");
    }
}

fn fault() {
    TRACE_PED.store(0, Ordering::Release);
    IMAGE.store(0, Ordering::Relaxed);
    menu::status(Status::Fault);
    tracing::warn!("wardrobe: title call faulted, disabled for this session");
}

/// Called only from the title's in-game update hook.
pub fn tick() {
    let base = IMAGE.load(Ordering::Acquire);
    if base == 0 {
        return;
    }
    let Ok(mut session) = SESSION.try_lock() else {
        return;
    };
    let now = Instant::now();
    if session.replay_stop.is_some_and(|stop| now >= stop) {
        session.replay_stop = None;
        menu::ask(false);
        tracing::info!("wardrobe replay: switch disabled");
    }
    let on = menu::wanted();
    let filtered = FILTERED_PED.swap(0, Ordering::AcqRel);
    if session.control.changed.is_none()
        && let Some((ped, id)) = session.last_target
        && filtered == ped
    {
        // The game can hand us an incoming outfit before a manual removal
        // was needed. Still restore the exact same instance on switch-off.
        session.control.changed = Some(id);
    }
    if !on && session.control.changed.is_none() && session.restore_check.is_none() {
        TRACE_PED.store(0, Ordering::Release);
        session.last = None;
        session.observed = None;
        return;
    }
    if session
        .last
        .is_some_and(|last| now.duration_since(last) < Duration::from_millis(500))
    {
        return;
    }
    session.last = Some(now);

    // SAFETY: base was published only after verifying this exact build and
    // the functions' bytes. The local buffers have the shim's expected size.
    let mut id = [0; 2];
    let found = unsafe { cnf_lucia_find(base, id.as_mut_ptr()) };
    if found < 0 {
        fault();
        return;
    }
    let current = (found == 1).then_some(id);
    let ped = if on && found == 1 {
        unsafe { cnf_lucia_trace_ped(base, id.as_ptr()) }
    } else {
        0
    };
    if ped != 0 {
        session.last_target = Some((ped, id));
    }
    TRACE_PED.store(ped, Ordering::Release);

    if let Some((restoring, deadline)) = session.restore_check {
        if on || now >= deadline || current != Some(restoring) {
            session.restore_check = None;
        } else if unsafe { cnf_lucia_clothes_listed(base, id.as_ptr()) } == 1 {
            session.restore_check = None;
            tracing::info!("wardrobe: normal outfit confirmed on Lucia");
        }
    }

    if current.is_none() {
        observed(&mut session, "persistent ped not ready");
    }
    if let Some(old) = session.control.changed
        && current != Some(old)
    {
        // A retired handle needs no restoration. Never apply the old
        // change to a replacement instance or to another NPC.
        match unsafe { cnf_lucia_exists(base, old.as_ptr()) } {
            0 => session.control.changed = None,
            -1 => {
                fault();
                return;
            }
            _ => {}
        }
    }

    match session.control.action(on, current) {
        Action::Wait => menu::status(Status::Waiting),
        Action::Idle => menu::status(Status::Ready),
        Action::Remove => match unsafe { cnf_lucia_change(base, id.as_ptr(), 0) } {
            1 => {
                if session.control.changed.is_none() {
                    tracing::info!("wardrobe: live outfit update requested for Lucia");
                }
                session.control.changed = Some(id);
                observed(&mut session, "removal requested");
                menu::status(Status::RemovalRequested);
            }
            2 => {
                observed(&mut session, "persistent ped or outfit not ready");
                menu::status(Status::Waiting);
            }
            n if n < 0 => fault(),
            _ => {
                observed(&mut session, "no listed clothing");
                menu::status(Status::NoMatchingClothes);
            }
        },
        // A pending or overridden outfit request must never enqueue another
        // removal for this same ped. The title still owns scripted wardrobes.
        Action::Observe => match unsafe { cnf_lucia_clothes_listed(base, id.as_ptr()) } {
            0 => {
                observed(&mut session, "no listed clothing after removal");
                menu::status(Status::Applied);
            }
            1 => {
                observed(&mut session, "clothing listed after removal request");
                menu::status(Status::ClothesListed);
            }
            2 => menu::status(Status::Waiting),
            _ => fault(),
        },
        Action::Restore => match unsafe { cnf_lucia_change(base, id.as_ptr(), 1) } {
            1 => {
                session.control.changed = None;
                session.restore_check = Some((id, now + Duration::from_secs(8)));
                menu::status(Status::RestoreRequested);
                tracing::info!("wardrobe: normal outfit restore requested for Lucia");
            }
            n if n < 0 => fault(),
            _ => menu::status(Status::Waiting),
        },
    }
}
