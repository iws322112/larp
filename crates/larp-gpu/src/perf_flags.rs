//! Environment-variable feature flags for GPU CPU-overhead optimizations.
//! Every optimization defaults to ON; set `<FLAG>=0` or `<FLAG>=off` to
//! disable it for A/B testing without rebuilding.

use std::sync::OnceLock;

#[inline]
pub(crate) fn env_bool(cell: &OnceLock<bool>, var: &str, label: &str) -> bool {
    *cell.get_or_init(|| {
        let on = std::env::var_os(var)
            .is_none_or(|v| v != "0" && !v.eq_ignore_ascii_case("off"));
        tracing::info!(on, "perf: {label} ({var})");
        on
    })
}

#[inline]
pub(crate) fn fast_heap_tables() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    env_bool(&ON, "LARP_FAST_HEAP_TABLES", "fast heap table cache")
}

#[inline]
pub(crate) fn opt_copy_batch() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    env_bool(&ON, "LARP_OPT_COPY_BATCH", "copy-upload batching & coalescing")
}

#[inline]
pub(crate) fn opt_view_mirror() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    env_bool(&ON, "LARP_OPT_VIEW_MIRROR", "descriptor view mirror fast path")
}

#[inline]
pub(crate) fn opt_list_reuse() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    env_bool(&ON, "LARP_OPT_LIST_REUSE", "command-list reset/recycle fast path")
}

#[inline]
pub(crate) fn opt_release_held() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    env_bool(
        &ON,
        "LARP_OPT_RELEASE_HELD",
        "non-blocking release_held + bounded COM reaper",
    )
}

/// Generation counter for live-toggled flags (constant `0` for env-var flags).
#[inline]
pub(crate) fn toggle_gen() -> u64 {
    0
}

#[inline]
pub(crate) fn opt_async_world_psos() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    env_bool(
        &ON,
        "LARP_OPT_ASYNC_WORLD_PSOS",
        "async non-lasting graphics PSOs in steady open world",
    )
}

#[inline]
pub(crate) fn opt_async_copy() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    env_bool(
        &ON,
        "LARP_OPT_ASYNC_COPY",
        "async larp-copy worker + upload coalescing",
    )
}

#[inline]
pub(crate) fn opt_fast_bind() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    env_bool(
        &ON,
        "LARP_OPT_FAST_BIND",
        "heap_buffers cache + stand/stage_lists + dirty-root fast bind",
    )
}

#[inline]
pub(crate) fn opt_async_reset() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    env_bool(
        &ON,
        "LARP_OPT_ASYNC_RESET",
        "non-settling coalescing peek + async allocator reset + COM reaper",
    )
}

#[inline]
pub(crate) fn opt_tex_pool() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    env_bool(
        &ON,
        "LARP_OPT_TEX_POOL",
        "normal-priority reaper + texevents 32 MiB arena pool + lock fixes",
    )
}

#[inline]
pub(crate) fn opt_fast_stand() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    env_bool(
        &ON,
        "LARP_OPT_FAST_STAND",
        "4B TableScratch bump + memcmp stand + single-read decode + Memo::find_ref",
    )
}

#[inline]
pub(crate) fn opt_fast_views() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    env_bool(
        &ON,
        "LARP_OPT_FAST_VIEWS",
        "lock-free note_buffer bitmap + mirror_written + fast ExecuteIndirect/copy",
    )
}
