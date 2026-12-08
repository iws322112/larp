// Adapted from ACDevkit/Kerosene src/metaped.cpp at 2e42fa0f (MIT).
// See Kerosene-LICENSE. The helpers act on a loaded persistent story ped.
// Nothing here changes the inventory, saved wardrobe, or game files.
#include <windows.h>
#include <cstdint>
#include <cstring>
#include "draft.h"

namespace {
struct alignas(16) Cells { uint64_t v[8]; };
struct Context { uint64_t* args; uint64_t* result; int32_t count; uint32_t rest[23]; };
struct Entity { uint64_t a, b; };
struct Slice { const uint32_t* list; uint32_t count, pad; };
struct Delegate { const void* context; uintptr_t invoke, copy, destroy; };
struct Built { uint32_t ped, inventory; uint8_t flag, padding[3]; uint32_t item[2]; };
static_assert(sizeof(Slice) == 16 && sizeof(Delegate) == 32 && sizeof(Built) == 20);

constexpr uint32_t lucia = 0xD058819F;
constexpr uintptr_t persistent = 0x4BD3B00, entity = 0x4BCE040, ready = 0x4BD14F0;
constexpr uintptr_t resolve = 0x526E340, meta = 0xFE83B0, remove = 0x27AB720;
constexpr uintptr_t look = 0x1AD8D40, attach = 0x1AD8A60, fill = 0x2772770, build = 0x27993D0;
constexpr uintptr_t built = 0x384FD20, copy20 = 0x2FA9450, failed = 0x2799220, copy4 = 0x13B41F0;
constexpr uintptr_t destroy = 0x4380, pool = 0xABB6918;

using Native = void(__fastcall*)(Context*);
using Resolve = uintptr_t(__fastcall*)(const Entity*);
using Meta = uintptr_t(__fastcall*)(uint32_t);
using Remove = void(__fastcall*)(uintptr_t, const Slice*, void*, uint8_t);
using Create = void(__fastcall*)(uint32_t*, uint8_t*, uint8_t);
using Attach = uint8_t(__fastcall*)(uintptr_t, uint32_t);
using Fill = void(__fastcall*)(uint32_t, uintptr_t, const uint32_t*, uint64_t, uint64_t, uint32_t);
using Build = uint8_t(__fastcall*)(uint32_t, uint8_t, const Delegate*, const Delegate*);
using Fail = void(__fastcall*)(const uint32_t*);

template<class T> T get(uintptr_t at) {
    return *reinterpret_cast<const T*>(at);
}

bool sig(uintptr_t at, const unsigned char* data, size_t n) {
    return std::memcmp(reinterpret_cast<const void*>(at), data, n) == 0;
}

bool native_sig(uintptr_t at, size_t offset, uint64_t hash) {
    return get<uint8_t>(at) == 0x56 && get<uint8_t>(at+1) == 0x57
        && get<uint8_t>(at+offset) == 0x48 && get<uint8_t>(at+offset+1) == 0xB9
        && std::memcmp(reinterpret_cast<const void*>(at+offset+2), &hash, sizeof(hash)) == 0;
}

Entity call(uintptr_t at, Entity args, int count) {
    Cells in{{args.a, args.b}}, out{};
    Context ctx{in.v, out.v, count, {}};
    reinterpret_cast<Native>(at)(&ctx);
    return {out.v[0], out.v[1]};
}

uintptr_t ped_of(uintptr_t base, Entity ref) {
    alignas(16) const Entity aligned = ref;
    return reinterpret_cast<Resolve>(base+resolve)(&aligned);
}

Entity current_lucia(uintptr_t base) {
    const auto character = call(base+persistent,{lucia,0},1);
    if (!(character.a || character.b)) return {};
    const auto ped = call(base+entity,character,2);
    if (!(ped.a || ped.b) || (call(base+ready,ped,2).a & 0xFF)==0) return {};
    return ped;
}

uintptr_t checked_ped(uintptr_t base, const uint64_t* id) {
    const auto ref = current_lucia(base);
    if (!(ref.a || ref.b) || ref.a != id[0] || ref.b != id[1]) return 0;
    return ped_of(base,ref);
}

int collect(uintptr_t base, uintptr_t ped, uint32_t* out) {
    const auto id = get<uint32_t>(ped+0x9C);
    if (!id) return -2;
    const auto object = reinterpret_cast<Meta>(base+meta)(id);
    if (!object) return -2;
    const auto count = get<uint32_t>(object+0x160);
    if (count > 512) return -1;
    int n = 0;
    for (uint32_t i=0; i<count; ++i) {
        const auto block = get<uintptr_t>(object+0x168+(i/3)*8);
        if (!block) return -1;
        const auto definition = get<uintptr_t>(block+(i%3)*0x28);
        if (!definition) return -1;
        const auto category = get<uint32_t>(definition+0x54);
        if (!is_clothing(category)) continue;
        int j = 0;
        while (j<n && out[j]!=category) ++j;
        if (j==n) out[n++] = category;
    }
    return n;
}
}

extern "C" int cnf_lucia_verify(uintptr_t base) {
    __try {
        static constexpr unsigned char resolve_sig[] = {0x56,0x48,0x83,0xEC,0x20,0xE8};
        static constexpr unsigned char meta_sig[] = {0x89,0xC8,0x25,0x00,0x00,0x3E,0x00,0x3D,0x00,0x00,0x06,0x00};
        static constexpr unsigned char remove_sig[] = {0x41,0x56,0x56,0x57,0x55,0x53,0x48,0x83,0xEC,0x30,0x48,0x85,0xC9};
        static constexpr unsigned char create_sig[] = {0x56,0x57,0x53,0x48,0x83,0xEC,0x20,0x48,0x89,0xCE};
        static constexpr unsigned char attach_sig[] = {0x41,0xB0,0x02,0xE9,0xA8,0x03,0x00,0x00};
        static constexpr unsigned char fill_sig[] = {0x55,0x41,0x57,0x41,0x56,0x41,0x55,0x41,0x54,0x56,0x57,0x53};
        static constexpr unsigned char build_sig[] = {0x41,0x56,0x56,0x57,0x53,0x48,0x81,0xEC,0x98,0,0,0,0x89,0xCE};
        static constexpr unsigned char built_sig[] = {0x56,0x57,0x48,0x83,0xEC,0x78,0x44,0x8B,0x01};
        static constexpr unsigned char copy20_sig[] = {0x48,0x85,0xC9,0x74,0x0E,0x8B,0x02,0x89,0x01};
        static constexpr unsigned char failed_sig[] = {0x8B,0x09,0xE9,0x99,0x92,0xFD,0xFF};
        static constexpr unsigned char copy4_sig[] = {0x48,0x85,0xC9,0x74,0x04,0x8B,0x02,0x89,0x01,0xC3};
        return native_sig(base+persistent,0x4F,0xCFF4391AEED220A9ull)
            && native_sig(base+entity,0x5A,0x9351E011CE38F58Eull)
            && native_sig(base+ready,0x4E,0x273014C35F437051ull)
            && sig(base+resolve,resolve_sig,sizeof(resolve_sig)) && sig(base+meta,meta_sig,sizeof(meta_sig))
            && sig(base+remove,remove_sig,sizeof(remove_sig)) && sig(base+look,create_sig,sizeof(create_sig))
            && sig(base+attach,attach_sig,sizeof(attach_sig)) && sig(base+fill,fill_sig,sizeof(fill_sig))
            && sig(base+build,build_sig,sizeof(build_sig)) && sig(base+built,built_sig,sizeof(built_sig))
            && sig(base+copy20,copy20_sig,sizeof(copy20_sig)) && sig(base+failed,failed_sig,sizeof(failed_sig))
            && sig(base+copy4,copy4_sig,sizeof(copy4_sig)) && get<uint8_t>(base+destroy)==0xC3;
    } __except (EXCEPTION_EXECUTE_HANDLER) { return 0; }
}

extern "C" int cnf_lucia_find(uintptr_t base, uint64_t* result) {
    __try {
        const auto ped = current_lucia(base);
        if (!(ped.a || ped.b)) return 0;
        result[0]=ped.a;
        result[1]=ped.b;
        return 1;
    } __except (EXCEPTION_EXECUTE_HANDLER) { return -1; }
}

// Observe the loaded outfit without invoking a wardrobe mutation.
extern "C" int cnf_lucia_clothes_listed(uintptr_t base, const uint64_t* id) {
    __try {
        const auto ped = checked_ped(base,id);
        if (!ped) return 2;
        uint32_t cat[512];
        const int n = collect(base,ped,cat);
        return (n==-2) ? 2 : (n<0) ? -1 : (n!=0);
    } __except (EXCEPTION_EXECUTE_HANDLER) { return -1; }
}

// 1 requested, 0 no listed clothing (or restore not accepted), 2 not ready, -1 fault.
extern "C" int cnf_lucia_change(uintptr_t base, const uint64_t* id, int restore) {
    __try {
        // The F10 request can outlive an entity. Reacquire the persistent
        // character's loaded instance before touching the outfit.
        const auto ped = checked_ped(base,id);
        if (!ped) return 2;
        if (!restore) {
            uint32_t cat[512];
            // The persistent story body need not appear as separate layers
            // in the current outfit. Only allowlisted clothing is removed.
            const int n = collect(base,ped,cat);
            if (n==-2) return 2;
            if (n<0) return -1;
            if (!n) return 0;
            const Slice parts{cat,static_cast<uint32_t>(n),0};
            reinterpret_cast<Remove>(base+remove)(ped,&parts,nullptr,0x1D);
            return 1;
        }
        // Ask the game to restore from its wardrobe. Its own async callbacks
        // put the resulting outfit on and dispose of the look inventory.
        const auto ped_pool = get<uintptr_t>(base+pool);
        if (!ped_pool) return 0;
        const auto start = get<uintptr_t>(ped_pool);
        const auto stride = get<uint32_t>(ped_pool+8);
        const auto flags = get<uintptr_t>(ped_pool+0x28);
        if (!start || !stride || !flags || ped<start || (ped-start)%stride) return 0;
        const auto index = (ped-start)/stride;
        if (index >= 0x1FFFF) return 0;
        const auto handle = (get<uint32_t>(flags+index*4)&0xFFFE0000u)|static_cast<uint32_t>(index);
        uint32_t inv = 0xFFFFFFFFu;
        uint8_t made = 0;
        reinterpret_cast<Create>(base+look)(&inv,&made,2);
        if ((inv&0xFFFFu)==0xFFFFu) return 0;
        if (!reinterpret_cast<Attach>(base+attach)(ped,inv)) {
            reinterpret_cast<Fail>(base+failed)(&inv);
            return 0;
        }
        reinterpret_cast<Fill>(base+fill)(inv,ped,nullptr,0,0,0);
        const Built built_context{handle,inv,0,{0,0,0},{0,0}};
        const Delegate success{&built_context,base+built,base+copy20,base+destroy};
        const Delegate failure{&inv,base+failed,base+copy4,base+destroy};
        // Once called, the game's build routine owns the delegates' cleanup.
        return reinterpret_cast<Build>(base+build)(inv,1,&success,&failure)!=0 ? 1 : 0;
    } __except (EXCEPTION_EXECUTE_HANDLER) { return -1; }
}

extern "C" int cnf_lucia_exists(uintptr_t base, const uint64_t* id) {
    __try {
        return ped_of(base,{id[0],id[1]}) != 0;
    } __except (EXCEPTION_EXECUTE_HANDLER) { return -1; }
}

extern "C" uintptr_t cnf_lucia_trace_ped(uintptr_t base, const uint64_t* id) {
    __try { return checked_ped(base,id); }
    __except (EXCEPTION_EXECUTE_HANDLER) { return 0; }
}

extern "C" uint16_t cnf_lucia_trace_stack(uintptr_t* frames, uint32_t limit) {
    __try { return RtlCaptureStackBackTrace(0,limit,reinterpret_cast<void**>(frames),nullptr); }
    __except (EXCEPTION_EXECUTE_HANDLER) { return 0; }
}

// Copy only the incoming, cooked render commands. The engine's merge
// reads the source synchronously and copies each 8-byte command to its
// per-ped list; it does not retain this input pointer or its blocks.
namespace {
struct DraftList {
    uint32_t count, capacity;
    const DraftCommand* blocks[32];
};

bool prepare_draft(uintptr_t base, uintptr_t source, uintptr_t context, uintptr_t ped,
                   DraftList* draft, DraftCommand (*blocks)[16], uint32_t* hidden) {
    __try {
        if (!context || !ped || source < 0x10000) return false;
        const auto id = get<uint32_t>(ped+0x9C);
        if (!id) return false;
        const auto object = reinterpret_cast<Meta>(base+meta)(id);
        if (!object || context != object+0xC8 || (get<uintptr_t>(object+8)&~uintptr_t(15)) != ped)
            return false;
        // Both callers pass &look->commands (look+0x350). The cooked
        // definition array in that same look has count+0x274 and ptr+0x278.
        const auto look = source-0x350;
        const auto definitions = get<uintptr_t>(look+0x278);
        const auto definitions_count = get<uint32_t>(look+0x274);
        const auto count = get<uint32_t>(source);
        const auto capacity = get<uint32_t>(source+4);
        if (!definitions || !definitions_count || definitions_count > 256
            || !count || count > 512 || capacity < count) return false;
        draft->count = count;
        draft->capacity = (count+15)&~uint32_t(15);
        for (uint32_t i=0; i<count; ++i) {
            const auto group = i/16;
            if (!(i%16)) {
                if (!get<uintptr_t>(source+8+group*8)) return false;
                draft->blocks[group] = blocks[group];
            }
            const auto block = get<uintptr_t>(source+8+group*8);
            auto& command = blocks[group][i%16];
            command = get<DraftCommand>(block+(i%16)*8);
            if (command.opcode != 4 || command.definition >= definitions_count) continue;
            const auto category = get<uint32_t>(definitions+command.definition*0x80+0x54);
            if (draft_can_hide(command,category)) {
                command.flags |= 1; // game's own inactive-command bit
                ++*hidden;
            }
        }
        return true;
    } __except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}
}

extern "C" int cnf_lucia_commit_draft(uintptr_t base, uintptr_t source, uint32_t key,
    uintptr_t context, uintptr_t ped, uintptr_t original) {
    using Commit = void(__fastcall*)(uintptr_t, uint32_t, uintptr_t);
    const auto commit = reinterpret_cast<Commit>(original);
    DraftList draft{};
    alignas(16) DraftCommand blocks[32][16]{};
    uint32_t hidden = 0;
    const bool ready = prepare_draft(base,source,context,ped,&draft,blocks,&hidden);
    commit(ready && hidden ? reinterpret_cast<uintptr_t>(&draft) : source,key,context);
    return ready ? static_cast<int>(hidden) : -1;
}
