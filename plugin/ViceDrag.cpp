// ViceDrag.asi: the native half of the ViceDrag mod for GTA VI, for ViceHook 0.24.0 or newer.
//
// The Lua mod (scripts\vicedrag\main.lua) does the wheelies by itself. This plugin does the one thing a Lua mod can't:
// the wheelie camera. It is the game's own third-person camera, placed by this plugin on every frame the game draws,
// from the car's place on that very frame, so there is no second camera, no cut and no blend. Nothing of it is in the
// game until the mod first asks for it, on the first launch.
//
// Messages on ViceHook's event bus:
//   Lua -> plugin  "vicedrag:hello"   {} : asks for the next message.
//   plugin -> Lua  "vicedrag:plugin"  {"version": 1, "build": "1.0.0", what it can do, "pad": 0 none yet, 1 Xbox,
//                                     2 PlayStation, 3 another, "gradient", "styled": what this ViceHook can draw},
//                                     asked for, and as another pad is taken up.
//   Lua -> plugin  "vicedrag:chase"   {"on": 1 = the camera is wanted, and where the view is to be}, on every frame.
//   plugin -> Lua  "vicedrag:chased"  {"ok": true, "frames": placed since the last word, ...} twice a second while
//                                     wanted, or {"ok": false, "why": "..."} when it can't.
//
// The facts about the game (the camera's last step, its fields, the view's component) are fp-drivecam's
// (github.com/reqlay/fp-drivecam), FirstPersonRealism's (github.com/watafoki/FirstPersonRealism) and ViceHook's own
// (camview.cpp), all MIT; the code here is our own, from ViceUnleashed (github.com/Claus-GS/ViceUnleashed, MIT).
#include <windows.h>
#ifdef _WIN32
#include <psapi.h>  // (for the shape of PSAPI_WORKING_SET_EX_INFORMATION alone: nothing of psapi.dll is used)
#endif

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdarg>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <initializer_list>

#include "chasefx.h"
#include "roomfx.h"
#include "version.h"

namespace {

struct Vec {
    float x = 0, y = 0, z = 0;
    Vec operator+(Vec o) const { return {x + o.x, y + o.y, z + o.z}; }
    Vec operator*(float k) const { return {x * k, y * k, z * k}; }
};
inline float dot(Vec a, Vec b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
inline Vec cross(Vec a, Vec b) { return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}; }
inline Vec unit(Vec a) {
    const float n = std::sqrt(dot(a, a));
    return n > 1e-9f ? a * (1.f / n) : a;
}

#pragma pack(push, 1)
struct Ent {  // a script entity: two 8-byte cells in GTA VI
    uint64_t a, b;
    bool valid() const { return a || b; }
    bool operator==(const Ent& o) const { return a == o.a && b == o.b; }
    bool operator!=(const Ent& o) const { return !(*this == o); }
};
#pragma pack(pop)
static_assert(sizeof(Ent) == 16, "a script entity is 16 bytes");

using ScriptRegisterFn = void (*)(HMODULE, void (*)());
using ScriptUnregisterFn = void (*)(HMODULE);
using ScriptWaitFn = void (*)(DWORD);
using NativeInitFn = void (*)(uint64_t);
using NativePushFn = void (*)(uint64_t);
using NativeCallFn = uint64_t* (*)();
using EventHandler = void (*)(const char*, const char*, void*);
using EventSubscribeFn = int (*)(HMODULE, const char*, EventHandler, void*);
using EventEmitFn = BOOL (*)(const char*, const char*);
using LogLineFn = void (*)(const char*);
using UnloadHandlerRegisterFn = void (*)(HMODULE, void (*)());
using HookVersionFn = uint32_t (*)();
using PadKindFn = int (*)();  // (ViceHook 0.12)
using GameBaseFn = void* (*)();
using MemReadFn = BOOL (*)(const void*, void*, size_t);
using GameVersionFn = uint32_t (*)();
using GameBuildNameFn = int (*)(char*, int);
struct Vector3 { float x, y, z, w; };
struct RayHit { Vector3 pos, normal; Ent entity; };  // ViceHook's VhRayHit
static_assert(sizeof(RayHit) == 48, "as ViceHook has it");
using RaycastFn = int (*)(const Vector3*, const Vector3*, int, Ent, int, RayHit*);

ScriptRegisterFn pScriptRegister;
ScriptUnregisterFn pScriptUnregister;
ScriptWaitFn pWait;
NativeInitFn pInit;
NativePushFn pPush;
NativeCallFn pCall;
EventSubscribeFn pSubscribe;
EventEmitFn pEmit;
LogLineFn pLog;
UnloadHandlerRegisterFn pUnloadHandlerRegister;
PadKindFn pPadKind;
HookVersionFn pHookVersion;
GameBaseFn pGameBase;
MemReadFn pMemRead;
GameVersionFn pGameVersion;
GameBuildNameFn pGameBuildName;
RaycastFn pRaycast;  // (since ViceHook 0.32.0; null: the wheelie camera doesn't look for walls)

HMODULE g_module;
constexpr int kProtocol = 1;  // the version in "vicedrag:plugin"

void log(const char* fmt, ...) {
    if (!pLog) return;
    char line[512] = "ViceDrag.asi: ";
    const size_t n = strlen(line);
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(line + n, sizeof(line) - n, fmt, ap);
    va_end(ap);
    pLog(line);
}

// ---- the game's memory, read on every frame -------------------------------------------------------------------------
// ViceHook's guarded read (memRead) asks Windows about the pages on every call, which can take up to a millisecond. So
// a place in this code that reads the same block on every frame asks Windows itself, the quick way: are these one or two
// pages in the working set and readable (K32QueryWorkingSetEx, under a microsecond). Yes: the block is copied as it
// is. No, or not known: ViceHook's guarded read, the long way, and its yes stands for that place and those pages for
// kPeekMs. Memory that isn't there is never read. The car is the one thing the camera reads that the game can take away
// while the script thread is held: see carVouched().
constexpr ULONGLONG kPeekMs = 2000, kPeekApart = 170;
struct Peek {  // one place in this code that reads; one thread at a time
    uintptr_t first = 0, last = 0;  // the pages found readable
    ULONGLONG at = 0;               // and when
};

// Windows' quick question about pages, from kernel32 by name (Windows 7 on); without it everything goes the long way.
using PagesFn = BOOL (WINAPI*)(HANDLE, PVOID, DWORD);
PagesFn pPages;
constexpr DWORD kReadable = PAGE_READONLY | PAGE_READWRITE | PAGE_WRITECOPY | PAGE_EXECUTE_READ | PAGE_EXECUTE_READWRITE |
                            PAGE_EXECUTE_WRITECOPY;
// Pages FIRST to LAST are in the working set and readable, as far as Windows says now. A guard, no-access, free or
// never touched page is never in the working set; a large page is left to the long way, as ViceHook leaves it.
bool pagesThere(uintptr_t first, uintptr_t last) {
    if (!pPages || last - first > 1) return false;  // (what is read here is well under a page: one page or two)
    PSAPI_WORKING_SET_EX_INFORMATION ws[2];
    memset(ws, 0, sizeof(ws));
    const DWORD count = static_cast<DWORD>(last - first + 1);
    for (DWORD i = 0; i < count; i++) ws[i].VirtualAddress = reinterpret_cast<void*>((first + i) << 12);
    if (!pPages(GetCurrentProcess(), ws, count * static_cast<DWORD>(sizeof(ws[0])))) return false;
    for (DWORD i = 0; i < count; i++) {
        const auto& v = ws[i].VirtualAttributes;
        const DWORD protection = static_cast<DWORD>(v.Win32Protection);
        if (!v.Valid || v.LargePage || v.Bad || !(protection & kReadable) || (protection & (PAGE_GUARD | PAGE_NOACCESS)))
            return false;
    }
    return true;
}

bool peek(Peek& k, const void* from, void* out, size_t n) {
    const auto a = reinterpret_cast<uintptr_t>(from);
    if (a < 0x10000 || !n || a + n < a) return false;
    const uintptr_t first = a >> 12, last = (a + n - 1) >> 12;
    const ULONGLONG now = GetTickCount64();
    const ULONGLONG every = kPeekMs + kPeekApart * ((reinterpret_cast<uintptr_t>(&k) / sizeof(Peek)) % 8);
    if ((first == k.first && last == k.last && now - k.at < every) || pagesThere(first, last)) {
        memcpy(out, from, n);
        return true;
    }
    const bool ok = pMemRead(from, out, n);
    if (ok) k.first = first, k.last = last, k.at = now;
    else k = Peek{};
    return ok;
}

// ---- natives, by the ids in ViceHook's natives.h. Script thread only.

Ent playerPed() {
    pInit(0x6471F11FF69D8A77ull);  // PLAYER::PLAYER_PED_ID
    const uint64_t* r = pCall();
    return Ent{r[0], r[1]};
}
Ent vehicleOf(Ent ped) {
    pInit(0xE5D157829F6B52FEull);  // PED::GET_VEHICLE_PED_IS_USING
    pPush(ped.a), pPush(ped.b), pPush(0);
    const uint64_t* r = pCall();
    return Ent{r[0], r[1]};
}
Ent driverOf(Ent car) {
    pInit(0x8F49AC9944BF22DDull);  // VEHICLE::GET_PED_IN_VEHICLE_SEAT, seat -1
    pPush(car.a), pPush(car.b), pPush(0xFFFFFFFFull);
    const uint64_t* r = pCall();
    return Ent{r[0], r[1]};
}

// ---- changing the game's code ---------------------------------------------------------------------------------------

// Can a 5-byte jump or call at FROM go to P?
bool inReach(const uint8_t* from, const uint8_t* p) {
    const intptr_t d = reinterpret_cast<intptr_t>(p) - reinterpret_cast<intptr_t>(from + 5);
    return d < INT32_MAX - 64 && d > INT32_MIN + 64;
}

// A page of its own within 2 GB of TARGET with the N bytes of CODE in it, ready to run. Null when there is none free.
uint8_t* codeNear(const uint8_t* target, const uint8_t* code, size_t n) {
    SYSTEM_INFO si;
    GetSystemInfo(&si);
    const uintptr_t gran = si.dwAllocationGranularity;
    const uintptr_t base = reinterpret_cast<uintptr_t>(target) & ~(gran - 1);
    for (uintptr_t i = 1; i < 0x7000; i++) {
        for (int side = 0; side < 2; side++) {
            const uintptr_t at = side ? base + i * gran : base - i * gran;
            if (side == 0 && at > base) continue;  // wrapped below zero
            auto* p = static_cast<uint8_t*>(
                VirtualAlloc(reinterpret_cast<void*>(at), n, MEM_RESERVE | MEM_COMMIT, PAGE_EXECUTE_READWRITE));
            if (!p) continue;
            if (!inReach(target, p)) {
                VirtualFree(p, 0, MEM_RELEASE);
                continue;
            }
            memcpy(p, code, n);
            DWORD was;
            VirtualProtect(p, n, PAGE_EXECUTE_READ, &was);
            FlushInstructionCache(GetCurrentProcess(), p, n);
            return p;
        }
    }
    return nullptr;
}

bool swapHead(uint8_t* fn, uint64_t want, uint64_t have) {
    DWORD was;
    if (!VirtualProtect(fn, 8, PAGE_EXECUTE_READWRITE, &was)) return false;
    const LONG64 seen = InterlockedCompareExchange64(reinterpret_cast<volatile LONG64*>(fn), static_cast<LONG64>(want),
                                                     static_cast<LONG64>(have));
    DWORD tmp;
    VirtualProtect(fn, 8, was, &tmp);
    FlushInstructionCache(GetCurrentProcess(), fn, 8);
    return static_cast<uint64_t>(seen) == have;
}

constexpr uint32_t kBuildStamp = 1794606036u;  // the executable's PE timestamp: 1.0.2.1 (ViceHook's main.h)
constexpr uintptr_t kGuidToVehicle = 0x4372D0;
using GuidToVehicleFn = void* (*)(const Ent*);

// Is this the game executable the addresses belong to? SAID gets what ViceHook calls it, for the log.
bool knownBuild(char* said, size_t cap) {
    const uint32_t stamp = pGameVersion ? pGameVersion() : 0;
    char name[64] = "";
    if (pGameBuildName) pGameBuildName(name, static_cast<int>(sizeof(name)) - 1);
    name[sizeof(name) - 1] = 0;
    snprintf(said, cap, "%s, timestamp %u", name[0] ? name : "a build ViceHook has no name for",
             static_cast<unsigned>(stamp));
    return stamp == kBuildStamp || strstr(name, "1.0.2.1") != nullptr;
}

// ---- the game's things ----------------------------------------------------------------------------------------------

constexpr uintptr_t kFinalize = 0x00FBCF70;  // the last step of the game's cameras: the function our calls go on to
constexpr uintptr_t kViewState = 0x05047900, kViewStateVtable = 0x065B7D70;
constexpr uintptr_t kGameMs = 0x0ABBEF40, kGameStep = 0x0ABBEF4C;  // the game's timer, and this frame's length on it (s)
constexpr size_t kViewMode = 0x98;  // int32: 0 third person, 2 first person
constexpr int32_t kThird = 0, kFirstPerson = 2;

#define VS_MS_ABI __attribute__((ms_abi))  // (the game's calling convention; the tests run this on Linux)

struct Packed {  // a place as the game keeps it: metres inside a 32 m square, and which square
    float x, y, z;
    int16_t sx, sy;
};
struct Axis {
    float x, y, z, pad;
    Vec vec() const { return {x, y, z}; }
    void set(Vec v) { x = v.x, y = v.y, z = v.z; }
};
struct Pose {  // the same in a camera (+0x20) and in a car (+0x40)
    Axis right, forward, up;
    Packed at;
};
static_assert(sizeof(Pose) == 0x40, "three axes and a packed place");

// When the script thread last handed a car to the camera's thread (GetTickCount64): the game was running then and the
// car was there. The camera reads the car as it is only while that is no older than kVouchMs; with the script thread
// held up (a loading screen, the pause menu) it asks first.
constexpr ULONGLONG kVouchMs = 150;
std::atomic<ULONGLONG> g_carVouchedAt{0};
inline bool carVouched() { return GetTickCount64() - g_carVouchedAt.load(std::memory_order_relaxed) < kVouchMs; }

bool sound(const Pose& p) {
    for (const Axis* a : {&p.right, &p.forward, &p.up}) {
        const float n = dot(a->vec(), a->vec());
        if (!(n > 0.8f && n < 1.2f)) return false;  // (not a number fails too)
    }
    return std::fabs(dot(p.right.vec(), p.forward.vec())) < 0.05f && std::isfinite(p.at.x) &&
           std::isfinite(p.at.y) && std::isfinite(p.at.z);
}

// Moves a place by D metres. The square changes only when the place leaves it.
Packed moved(Packed p, Vec d) {
    const auto along = [](float& v, int16_t& square, float by) {
        const bool inside = v >= 0;
        v += by;
        if (v >= 32) v -= 32, square++;
        else if (v < (inside ? 0 : -32)) v += 32, square--;
    };
    along(p.x, p.sx, d.x), along(p.y, p.sy, d.y);
    p.z += d.z;
    return p;
}

// Our thunk's code: keeps every register the call's target may read, hands the camera (in rsi there) to CALLBACK,
// and jumps on to the game's function with the call's own return address still on the stack.
size_t cameraThunk(uint8_t* out, const void* target, const void* callback) {
    uint8_t* p = out;
    const auto put = [&](std::initializer_list<uint8_t> bytes) { for (uint8_t b : bytes) *p++ = b; };
    const auto address = [&](const void* a) { memcpy(p, &a, 8), p += 8; };
    put({0x9C, 0x50, 0x51, 0x52, 0x41, 0x50, 0x41, 0x51, 0x41, 0x52, 0x41, 0x53});  // pushfq; push rax rcx rdx r8-r11
    put({0x48, 0x81, 0xEC, 0x88, 0, 0, 0});                                         // sub rsp, 88h: the stack aligned
    for (int x = 0; x < 6; x++) put({0xF3, 0x0F, 0x7F, uint8_t(0x44 | x << 3), 0x24, uint8_t(0x20 + 16 * x)});
    put({0x48, 0x89, 0xF1, 0x48, 0xB8}), address(callback);  // mov rcx, rsi; mov rax, callback
    put({0xFF, 0xD0});                                                              // call rax
    for (int x = 0; x < 6; x++) put({0xF3, 0x0F, 0x6F, uint8_t(0x44 | x << 3), 0x24, uint8_t(0x20 + 16 * x)});
    put({0x48, 0x81, 0xC4, 0x88, 0, 0, 0});
    put({0x41, 0x5B, 0x41, 0x5A, 0x41, 0x59, 0x41, 0x58, 0x5A, 0x59, 0x58, 0x9D});
    put({0xFF, 0x25, 0, 0, 0, 0}), address(target);                                 // jmp [rip+0]
    return size_t(p - out);
}

// The component that holds the view (third or first person). Null when it isn't there, as while the game loads.
uint8_t* viewState() {
    auto* base = static_cast<uint8_t*>(pGameBase());
    auto* v = reinterpret_cast<uint8_t* (*)()>(base + kViewState)();
    uint64_t vtable = 0;
    static Peek at;
    return v && peek(at, v, &vtable, 8) && vtable == reinterpret_cast<uint64_t>(base + kViewStateVtable) ? v : nullptr;
}

// ---- the camera -----------------------------------------------------------------------------------------------------
// The mod says where the view looks from on each of its frames ("vicedrag:chase"); here the camera is put there from
// the car's place on this very frame: DIST behind the view's direction in the world's axes, HEIGHT up (plus the road's
// rise), looking at the car's middle AIM up, with no roll. The view's direction is worked out here too, on every frame
// drawn ("rule": 1; chasefx.h, ruleHere below), so nothing has to be carried over the frames the mod isn't run on.
// The two follow cameras finish through one function, called from two places (found in FirstPersonRealism by watafoki,
// MIT, for game build 1.0.2.1); the bytes there are checked before anything is changed. Only the camera the game's
// director shows is touched, in third person, while the player drives and the mod asks; coming and going is eased over
// kChaseEase seconds between the game's own place for the camera and ours, so there is no cut either way.
constexpr uintptr_t kFollowCallA = 0x00FBCEB5, kFollowCallB = 0x03223153;  // the follow cameras' calls to kFinalize
const uint8_t kFollowBytesA[5] = {0xE8, 0xB6, 0x00, 0x00, 0x00}, kFollowBytesB[5] = {0xE8, 0x18, 0x9E, 0xD9, 0xFD};
constexpr uintptr_t kDirector = 0x099FECE8;  // a pointer to the gameplay director; the camera that shows at +0x238
constexpr size_t kDirectorActive = 0x238;
constexpr uintptr_t kLensStore = 0x053AFAC5;  // vmovss [rcx+50h], xmm0: the frame's field of view, degrees
const uint8_t kLensBytes[5] = {0xC5, 0xFA, 0x11, 0x41, 0x50};
constexpr uint32_t kChaseStaleMs = 400;  // of the game's time: the mod's word older than this is no longer followed
constexpr uint32_t kChaseBreakMs = 250;  // not placed for this long (another camera showed): eased in anew
constexpr float kChaseEase = 0.35f;      // seconds from the game's own camera to ours, and back
constexpr float kChaseAhead = 0.1f;      // the yaw is carried on at its turning speed for this long at most
constexpr float kChaseFar = 60.f;        // metres: further than this from the game's own camera, something is wrong
constexpr float kChaseGrade = 0.6f;      // (the mod's GRADE_MAX)

struct ChaseView {  // the mod's word
    bool on = false;
    float yaw = 0, rate = 0, dist = 5.5f, height = 1.6f, aim = 0.7f, gx = 0, gy = 0, lens = 0;
    // The rule worked out here (ruleHere below): its numbers as the mod has them, the player's own look (behind, to
    // a side) on top, the car's travel as the mod has it, and a count that changes when the mod began its own swing
    // anew (a respawn): the rule begins anew from the mod's yaw then.
    bool rule = false;
    chasefx::Settings set;
    float look = 0, looks = 0, tvx = 0, tvy = 0;  // (looks: seconds the view takes to swing round to a look; 0: a cut)
    bool soft = false;  // ... and it takes hold bit by bit: the look behind, and back from there (chasefx::Look)
    float glide = 0;  // seconds the distance and the height take to get to what is asked for (0: there at once)
    int anew = 0;
    bool walls = false;  // the camera keeps out of the world (roomfx.h)
    float top = 0;       // and how high the car's top is over its middle, metres (0: not known)
    uint32_t ms = 0;  // the game's time when it came
};
ChaseView g_chaseView;
std::atomic_flag g_chaseLock = ATOMIC_FLAG_INIT, g_chaseBusy = ATOMIC_FLAG_INIT;
std::atomic<ULONGLONG> g_chaseAt{0}, g_chaseWroteAt{0};  // when the mod last spoke, and when the camera was last placed
std::atomic<uint8_t*> g_chaseCar{nullptr};               // the player's CVehicle while he drives in third person
std::atomic<uint32_t> g_chaseFrames{0}, g_chaseCalls{0}, g_chaseFarOff{0};
std::atomic<float> g_chaseWeight{0.f}, g_chaseLens{0.f}, g_gameLens{0.f};
std::atomic<bool> g_chaseRule{false};  // (for the log: the view is worked out here)
struct CallSite {
    uintptr_t rva;
    const uint8_t* bytes;  // as the game has them
    uint8_t now[5];        // with our thunk
    bool in;
    uint8_t was[5];        // as they were before ours: the game's, or ViceDriftCam's
    const void* whose;     // (its code that they lead to; null: the game's)
    uint8_t* thunk;        // made once and kept for the life of the process: a thread may be on its way through
};
CallSite g_follow[2] = {{kFollowCallA, kFollowBytesA, {}, false, {}, nullptr, nullptr},
                        {kFollowCallB, kFollowBytesB, {}, false, {}, nullptr, nullptr}};
CallSite g_lensSite = {kLensStore, kLensBytes, {}, false, {}, nullptr, nullptr};
constexpr size_t kCameraCallback = 60, kLensCallback = 56;  // where in the thunks the address of the code they call is
constexpr ULONGLONG kYieldMs = 500;  // ViceDriftCam's camera heard of so lately: this one keeps away
ULONGLONG g_yieldAt;                 // (0: never)
bool g_chaseIn, g_lensIn;
const char* g_chaseWhy;
struct Chaser {  // (the thread the game works its camera out on)
    float w = 0;
    uint32_t ms = 0;
    bool has = false;
    Pose wrote;
    // the rule worked out here (ruleHere): its state, the game's time and the car's place on the frame before, and
    // the mod's count of new beginnings
    chasefx::Rule rule;
    chasefx::Look look;  // the player's look on top of it, as far round as it has swung
    chasefx::Place dist, height;  // and how far off and how high the camera is, on its way to the mod's
    uint32_t ruleMs = 0;
    Packed was{};
    int anew = -1;
    float nose = 0;
    roomfx::Fit fit;     // the camera brought in for what is in its way
    uint32_t rigs = 0;   // arms said to the script's thread so far
} g_chaser;

// The camera keeps out of the world (roomfx.h, the same file as in my other mods). Two threads work on it: the script's,
// the only one that may ask the game for a ray, looks along the camera's arm on each of its ticks (roomTick) and says
// what is free (g_room); the camera's brings the camera in by that on every frame drawn (placeCamera).
constexpr float kOverRoof = 0.3f;   // metres over the car's top the arm begins
constexpr float kRoofGuess = 0.5f;  // metres over the point looked at the top is taken to be, when the mod doesn't say
constexpr float kRootLeast = 0.3f;  // metres over the car's middle the mast begins at the least (a car on its roof)
constexpr float kLookPast = 2.f;    // metres past the car's middle the view looks on to, as the camera comes in
constexpr roomfx::Sizes kRoom{0.35f, 0.45f, 0.6f, 0.12f};
roomfx::Rig g_rig;
roomfx::Room g_room;
std::atomic_flag g_rigLock = ATOMIC_FLAG_INIT, g_roomLock = ATOMIC_FLAG_INIT;
std::atomic<uint32_t> g_roomIn{0};  // for the log: frames with the camera in
roomfx::Room room() {
    while (g_roomLock.test_and_set(std::memory_order_acquire)) {}
    const roomfx::Room r = g_room;
    g_roomLock.clear(std::memory_order_release);
    return r;
}

ChaseView chaseView() {
    while (g_chaseLock.test_and_set(std::memory_order_acquire)) {}
    const ChaseView v = g_chaseView;
    g_chaseLock.clear(std::memory_order_release);
    return v;
}

// From one place to another, metres.
Vec between(const Packed& from, const Packed& to) {
    return {to.x - from.x + 32.f * float(to.sx - from.sx), to.y - from.y + 32.f * float(to.sy - from.sy), to.z - from.z};
}

// The view's direction in the world for this frame (radians), by the mod's rule worked out here from the car's place
// now (chasefx.h). It begins where the mod's own swing is (its yaw, less a held look), with the car's travel as the
// mod has it: on the first frame, after a break (another camera showed), and when the mod began its swing anew.
// From then on nothing of the mod's frames is in it but the rule's numbers. The player's look is not in it: that is
// put on top (placeCamera). TOOK: how long the frame was for the rule, 0 when it didn't step (begun, or paused).
constexpr uint32_t kRuleFreshMs = 150;  // the mod's word no older than this is of this moment
float ruleHere(Chaser& k, const ChaseView& v, const Pose& car, uint32_t ms, float step, float* took) {
    const Vec f = car.forward.vec();
    if (f.x * f.x + f.y * f.y > 0.01f) k.nose = std::atan2(f.y, f.x);  // (not of a car on its nose or its tail)
    const uint32_t gap = ms - k.ruleMs;
    *took = 0;
    if (!k.rule.begun() || gap > 350 || v.anew != k.anew) {
        k.anew = v.anew, k.ruleMs = ms, k.was = car.at;
        if (v.on && ms - v.ms <= kRuleFreshMs) k.rule.start(v.yaw - v.look, true, v.tvx, v.tvy);
        else k.rule.start(k.nose);
        return k.rule.yaw();
    }
    if (gap == 0) return k.rule.yaw();  // the same frame again, or the game is paused: as it is
    // the time since the last frame: the game's own step, or its timer when a frame was missed in between
    float dt = std::isfinite(step) && step >= 0.0005f && step <= 0.25f ? step : float(gap) * 0.001f;
    if (float(gap) > dt * 1500.f + 1.5f) dt = float(gap) * 0.001f;
    k.ruleMs = ms;
    const Vec m = between(k.was, car.at);
    k.was = car.at;
    *took = dt;
    return k.rule.step(k.nose, m.x, m.y, dt, v.set);
}

// The player's look on top of the rule's direction RULE (behind, to a side; the view behind while backing up): how
// far round it is on this frame. It is no cut: swung round to on every drawn frame (chasefx::Look), in about the
// seconds the mod says ("looks"; none: at once). While the view is whole it goes to the look
// asked for. Coming from the game's own view it starts where that view looks (behind the car, or behind as well:
// the game's own look behind) and waits there until the view is whole; going back to the game's own view (the mod
// stands aside, or is silent) it swings to where that view looks first.
float lookHere(Chaser& k, const ChaseView& v, const Pose& game, float rule, float dt, bool wanted, bool begins) {
    const Vec g = game.forward.vec();
    const auto along = [&g](float yaw) { return g.x * std::cos(yaw) + g.y * std::sin(yaw); };
    const bool gameLooks = v.look != 0 && along(rule + v.look) > along(rule);  // (the game's own view looks that way too)
    float to = v.look;
    if (!wanted) {
        to = gameLooks ? v.look : 0.f;
    } else if (!(k.w >= 1)) {
        if (begins) k.look.set(gameLooks ? v.look : 0.f);
        to = k.look.at();
    }
    if (!(v.looks > 0)) return k.look.set(to), k.look.at();
    // (straight across with nothing else to go by, the look goes on round the side the view already leans to)
    return dt > 0 ? k.look.step(to, v.looks, dt, chasefx::wrap(rule - k.nose), v.soft) : k.look.at();
}

void placeCamera(uint8_t* cam) {
    auto* base = static_cast<uint8_t*>(pGameBase());
    Chaser& k = g_chaser;
    g_chaseCalls.fetch_add(1, std::memory_order_relaxed);
    const ChaseView v = chaseView();
    uint8_t* car = g_chaseCar.load(std::memory_order_acquire);
    uint32_t ms;
    float step;
    memcpy(&ms, base + kGameMs, 4), memcpy(&step, base + kGameStep, 4);
    const bool wanted = v.on && car && ms - v.ms <= kChaseStaleMs;
    const auto none = [&k] {
        k.w = 0, k.has = false, k.look.set(0);  // (a look begins from the game's own view, behind the car)
        g_chaseWeight.store(0.f, std::memory_order_relaxed);
    };
    if (!car || (!wanted && !(k.w > 0))) return none();
    // only the camera the game shows (not in a cutscene, not the other follow camera)
    uint64_t director = 0, active = 0;
    static Peek atActive, atCamera, atCar;  // (one thread at a time: onFollow's guard)
    if (!carVouched()) atCar = Peek{};
    memcpy(&director, base + kDirector, 8);  // (a cell of the game's own image, read when the hooks went in)
    if (director < 0x10000 || !peek(atActive, reinterpret_cast<uint8_t*>(director) + kDirectorActive, &active, 8) ||
        active != reinterpret_cast<uint64_t>(cam))
        return;
    Pose game, p;
    if (!peek(atCamera, cam + 0x20, &game, sizeof(game)) || !sound(game)) return;
    if (k.has && memcmp(&game, &k.wrote, sizeof(Pose)) == 0) return;  // ours already: the second call of a frame
    if (ms - k.ms > kChaseBreakMs) k.w = 0, k.rule.reset(), k.look.set(0);
    k.ms = ms;
    const bool begins = !(k.w > 0);
    const float dt = step > 0 ? std::min(step, 0.1f) : 0.f;
    k.w = std::clamp(k.w + (wanted ? dt : -dt) / kChaseEase, 0.f, 1.f);
    if (!(k.w > 0) || !peek(atCar, car + 0x40, &p, sizeof(p)) || !sound(p)) return none();
    // where the mod's rule has the camera: behind the view's direction, in the world's axes, from the car's place now
    const float age = std::min(float(ms - v.ms) / 1000.f, kChaseAhead);
    float yaw = v.yaw + v.rate * age, took = 0;
    if (v.rule) {
        yaw = ruleHere(k, v, p, ms, step, &took);
        yaw += lookHere(k, v, game, yaw, took, wanted, begins);
    } else {
        k.rule.reset(), k.look.set(0);
    }
    g_chaseRule.store(v.rule, std::memory_order_relaxed);
    const float glide = v.rule && !begins ? v.glide : 0.f;
    const float d = k.dist.step(v.dist, glide, took), height = k.height.step(v.height, glide, took);
    Vec off{-d * std::cos(yaw), -d * std::sin(yaw), 0};
    off.z = height + std::clamp(v.gx * off.x + v.gy * off.y, -kChaseGrade * d, kChaseGrade * d);
    Vec f = unit(p.up.vec() * v.aim + off * -1.f);  // at the car's middle, AIM up
    // The world in the way (roomfx.h). With nothing in it, nothing below changes OFF or F.
    const roomfx::Room found = room();
    if (begins) k.fit.reset(found.count);  // (what was found for the launch before isn't this one's)
    k.fit.step(found, dt, v.walls && wanted);
    if (v.walls || !k.fit.whole()) {
        const Vec aim = p.up.vec() * v.aim;
        roomfx::Rig g;
        g.root = {aim.x, aim.y, std::max(aim.z, kRootLeast)};
        g.top = {0, 0, std::max({height, (v.top > 0 ? v.top : v.aim + kRoofGuess) + kOverRoof, g.root.z})};
        g.place = {off.x, off.y, off.z};
        const Vec side = unit(cross(f, Vec{0, 0, 1}));
        g.right = {side.x, side.y, side.z};
        g.mast = k.fit.mast(), g.arm = k.fit.arm(), g.count = ++k.rigs;
        if (v.walls) {
            while (g_rigLock.test_and_set(std::memory_order_acquire)) {}
            g_rig = g;
            g_rigLock.clear(std::memory_order_release);
        }
        if (!k.fit.whole()) {
            const roomfx::Vec c = k.fit.place(g);
            off = {c.x, c.y, c.z};
            // (the view looks on past the car's middle: it doesn't turn straight down as the camera comes over the roof)
            f = unit(aim + off * -1.f + f * kLookPast);
            g_roomIn.fetch_add(1, std::memory_order_relaxed);
        }
    }
    const Packed ours = moved(p.at, off);
    const Vec gap = between(game.at, ours);
    if (!(dot(gap, gap) < kChaseFar * kChaseFar)) {
        g_chaseFarOff.fetch_add(1, std::memory_order_relaxed);
        return none();
    }
    // Coming and going is eased between the game's own view and ours. Not while the two look opposite ways (a look
    // behind): there is nothing to ease between them, so ours stays whole until the look has swung back.
    float e = k.w * k.w * (3 - 2 * k.w);
    if (dot(game.forward.vec(), f) < -0.5f) e = 1, k.w = 1;
    if (e < 1) f = unit(game.forward.vec() * (1 - e) + f * e);
    const Vec right = unit(cross(f, Vec{0, 0, 1}));
    Pose out = game;
    out.right.set(right), out.forward.set(f), out.up.set(cross(right, f));
    out.at = e < 1 ? moved(game.at, gap * e) : ours;
    if (!sound(out)) return none();
    memcpy(cam + 0x20, &out, sizeof(Pose));  // (the camera the game is working on: alive and its own)
    k.wrote = out, k.has = true;
    g_chaseLens.store(v.lens, std::memory_order_relaxed), g_chaseWeight.store(e, std::memory_order_relaxed);
    g_chaseWroteAt.store(GetTickCount64(), std::memory_order_relaxed);
    g_chaseFrames.fetch_add(1, std::memory_order_relaxed);
}

VS_MS_ABI void onFollow(uint8_t* cam) {
    if (!cam || g_chaseBusy.test_and_set(std::memory_order_acquire)) return;
    placeCamera(cam);
    g_chaseBusy.clear(std::memory_order_release);
}

// The lens: the game's own field of view for the frame, on its way into the frame. While the camera is placed here
// it is the mod's, eased with the camera's place; otherwise it goes through as it comes.
VS_MS_ABI float onLens(float fov) {
    const float e = g_chaseWeight.load(std::memory_order_relaxed);
    if (!(e > 0) || !(fov > 1 && fov < 170)) return fov;
    if (GetTickCount64() - g_chaseWroteAt.load(std::memory_order_relaxed) > 150) return fov;
    const float want = g_chaseLens.load(std::memory_order_relaxed);
    if (!(want >= 20 && want <= 120)) return fov;
    g_gameLens.store(fov, std::memory_order_relaxed);
    return fov + (want - fov) * e;
}

// The lens's thunk, jumped to from the store itself: every register kept but xmm0, which onLens answers in; then the
// store as the game has it, and back to what follows it. (The stack is lined up here: a jump in the middle of a
// function comes with it anyhow.)
size_t lensThunk(uint8_t* out, const void* back, const void* callback) {
    uint8_t* p = out;
    const auto put = [&](std::initializer_list<uint8_t> bytes) { for (uint8_t b : bytes) *p++ = b; };
    const auto address = [&](const void* a) { memcpy(p, &a, 8), p += 8; };
    put({0x9C, 0x50, 0x51, 0x52, 0x41, 0x50, 0x41, 0x51, 0x41, 0x52, 0x41, 0x53});  // pushfq; push rax rcx rdx r8-r11
    put({0x55, 0x48, 0x89, 0xE5, 0x48, 0x83, 0xE4, 0xF0, 0x48, 0x83, 0xEC, 0x70});  // push rbp; mov rbp, rsp; and rsp, -16; sub rsp, 70h
    for (int x = 1; x < 6; x++) put({0xF3, 0x0F, 0x7F, uint8_t(0x44 | x << 3), 0x24, uint8_t(0x10 + 16 * x)});
    put({0x48, 0xB8}), address(callback);              // mov rax, onLens
    put({0xFF, 0xD0});                                                              // call rax
    for (int x = 1; x < 6; x++) put({0xF3, 0x0F, 0x6F, uint8_t(0x44 | x << 3), 0x24, uint8_t(0x10 + 16 * x)});
    put({0x48, 0x89, 0xEC, 0x5D});                                                  // mov rsp, rbp; pop rbp
    put({0x41, 0x5B, 0x41, 0x5A, 0x41, 0x59, 0x41, 0x58, 0x5A, 0x59, 0x58, 0x9D});
    for (uint8_t b : kLensBytes) *p++ = b;                                          // vmovss [rcx+50h], xmm0
    put({0xFF, 0x25, 0, 0, 0, 0}), address(back);                                   // jmp [rip+0]
    return size_t(p - out);
}

// Five bytes of the game's code changed from HAVE to WANT while the game's threads may be running them. In one
// 8-byte cell it is one atomic write. Across two, a thread could come by between the two writes and run half of each:
// so the first two bytes become a jump to itself first (a thread that comes by waits there), then the far cell is
// written, then the near one, which lets the waiting thread go on into the whole new five bytes.
bool swapFive(uint8_t* at, const uint8_t* have, const uint8_t* want) {
    const size_t off = reinterpret_cast<uintptr_t>(at) & 7;
    uint8_t* const cell = at - off;
    const auto with = [](uint64_t v, size_t from, const uint8_t* bytes, size_t n) {
        memcpy(reinterpret_cast<uint8_t*>(&v) + from, bytes, n);
        return v;
    };
    if (memcmp(at, have, 5) != 0) return false;
    uint64_t a, b;
    memcpy(&a, cell, 8);
    if (off <= 3) return swapHead(cell, with(a, off, want, 5), a);
    if (off == 7) return false;  // (one byte in the near cell: no room for the wait. None of ours is so)
    memcpy(&b, cell + 8, 8);
    const size_t head = 8 - off;
    const uint8_t wait[2] = {0xEB, 0xFE};
    const uint64_t held = with(a, off, wait, 2);
    if (!swapHead(cell, held, a)) return false;
    if (!swapHead(cell + 8, with(b, 0, want + head, 5 - head), b)) return swapHead(cell, a, held), false;
    return swapHead(cell, with(a, off, want, head), held);
}

// ViceDriftCam changes the same three places and leaves them so once its drift camera has shown, and it gives up for
// good if it finds them changed. So ours are in only while the wheelie camera shows, over the drift camera's if they are
// there, and what was there comes back after. While ours are in, the drift camera's code isn't run: the two never show
// at once (g_yieldAt), and the way on is straight to the game's own.
bool driftCams(const void* code) {
    HMODULE its = GetModuleHandleW(L"ViceDriftCam.asi"), m = nullptr;
    return its && GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                                     static_cast<const wchar_t*>(code), &m) && m == its;
}
// The code of ViceDriftCam's that the changed five bytes B at AT lead to, or null. Its thunk has to be, byte for byte,
// the one MAKE gives for that code (CALLBACK: where in it the code's address is): then it is known what it does.
template <class Make> const void* driftCamThere(const uint8_t* at, const uint8_t* b, uint8_t op, size_t callback, Make make) {
    if (b[0] != op) return nullptr;
    int32_t rel;
    memcpy(&rel, b + 1, 4);
    uint8_t have[192], want[192];
    const void* code = nullptr;
    const size_t n = make(want, nullptr);
    if (!pMemRead(at + 5 + rel, have, n)) return nullptr;
    memcpy(&code, have + callback, 8);
    make(want, code);
    return code && memcmp(have, want, n) == 0 && driftCams(code) ? code : nullptr;
}

void unhookChase() {
    g_chaseCar.store(nullptr, std::memory_order_release);
    if (!pGameBase) return;
    auto* base = static_cast<uint8_t*>(pGameBase());
    const auto back = [&](CallSite& s) {  // only if it's still ours; and not to code that has gone meanwhile
        if (s.in) swapFive(base + s.rva, s.now, !s.whose || driftCams(s.whose) ? s.was : s.bytes);
        s.in = false;
    };
    for (CallSite& s : g_follow) back(s);
    back(g_lensSite);
    g_lensIn = g_chaseIn = false;
}

// The hooks, once a load. NULL when they are in, else why not (plain words, no quotes: it goes into a JSON string).
const char* hookChase() {
    if (g_chaseIn) return nullptr;
    if (g_chaseWhy) return g_chaseWhy;
    if (!pGameBase || !pMemRead || !(pGameVersion || pGameBuildName))
        return g_chaseWhy = "ViceHook is too old for the wheelie camera";
    char said[128];
    if (!knownBuild(said, sizeof(said))) {
        log("the wheelie camera is known in game build 1.0.2.1 only; ViceHook says this one is %s", said);
        return g_chaseWhy = "this game build isn't 1.0.2.1, the one the wheelie camera is known in";
    }
    auto* base = static_cast<uint8_t*>(pGameBase());
    if (!base) return g_chaseWhy = "the game's third-person camera can't be read";
    for (CallSite& s : g_follow) {
        uint8_t b[5];
        if (!pMemRead(base + s.rva, b, 5)) return g_chaseWhy = "the game's third-person camera can't be read";
        const void* target = base + kFinalize;
        s.whose = driftCamThere(base + s.rva, b, 0xE8, kCameraCallback,
                                [&](uint8_t* out, const void* code) { return cameraThunk(out, target, code); });
        memcpy(s.was, b, 5);
        if (!s.whose && memcmp(b, s.bytes, 5) != 0) {
            const bool taken = b[0] == 0xE8 || b[0] == 0xE9;
            log("the wheelie camera can't be used: %s (+0x%llX: %02X %02X %02X %02X %02X)",
                taken ? "another mod works the game's third-person camera already (FirstPersonRealism?)"
                      : "the third-person camera isn't where game build 1.0.2.1 has it",
                static_cast<unsigned long long>(s.rva), b[0], b[1], b[2], b[3], b[4]);
            return g_chaseWhy = taken ? "another mod already works the game's third-person camera"
                                      : "the game's third-person camera isn't where build 1.0.2.1 has it";
        }
    }
    for (const uintptr_t rva : {kFinalize, kViewState, kGuidToVehicle}) {
        uint8_t first = 0;
        if (!pMemRead(base + rva, &first, 1) || first == 0xCC || first == 0x00) {
            log("the wheelie camera can't be used: no function at +0x%llX", static_cast<unsigned long long>(rva));
            return g_chaseWhy = "a function the wheelie camera needs isn't where build 1.0.2.1 has it";
        }
    }
    uint64_t director = 0;
    if (!pMemRead(base + kDirector, &director, 8)) return g_chaseWhy = "the game's camera director can't be read";
    for (CallSite& s : g_follow) {
        uint8_t* const call = base + s.rva;
        if (!s.thunk) {
            uint8_t code[192];
            const size_t n = cameraThunk(code, base + kFinalize, reinterpret_cast<const void*>(&onFollow));
            s.thunk = codeNear(call, code, n);
        }
        uint8_t* const thunk = s.thunk;
        memcpy(s.now, s.bytes, 5);
        const int32_t rel = thunk ? static_cast<int32_t>(thunk - (call + 5)) : 0;
        memcpy(s.now + 1, &rel, 4);
        if (!thunk || !swapFive(call, s.was, s.now)) {
            unhookChase();
            return g_chaseWhy = thunk ? "the game's code can't be changed" : "no memory near the game for the wheelie camera";
        }
        s.in = true;
    }
    g_chaseIn = true;
    // the lens, if it is where it is known to be; without it the camera is placed all the same, with the game's own
    uint8_t* const store = base + kLensStore;
    uint8_t b[5] = {};
    CallSite& s = g_lensSite;
    if (pMemRead(store, b, 5)) {
        memcpy(s.was, b, 5);
        s.whose = driftCamThere(store, b, 0xE9, kLensCallback,
                                [&](uint8_t* out, const void* code) { return lensThunk(out, store + 5, code); });
        if ((s.whose || memcmp(b, kLensBytes, 5) == 0) && !s.thunk) {
            uint8_t code[160];
            const size_t n = lensThunk(code, store + 5, reinterpret_cast<const void*>(&onLens));
            s.thunk = codeNear(store, code, n);
        }
        if ((s.whose || memcmp(b, kLensBytes, 5) == 0) && s.thunk) {
            const int32_t rel = static_cast<int32_t>(s.thunk - (store + 5));
            s.now[0] = 0xE9, memcpy(s.now + 1, &rel, 4);
            g_lensIn = s.in = swapFive(store, s.was, s.now);
        }
    }
    static bool saidReady, saidOver;  // (the hooks come and go with the camera: said once)
    if (g_follow[0].whose && !saidOver) {
        saidOver = true;
        log("ViceDriftCam has the same camera calls: ours go over its while the wheelie camera shows, and its come back after");
    }
    if (saidReady) return nullptr;
    saidReady = true;
    if (!g_lensIn)
        log("the wheelie camera keeps the game's own field of view: its place isn't as game build 1.0.2.1 has it "
            "(%02X %02X %02X %02X %02X)", b[0], b[1], b[2], b[3], b[4]);
    log("the wheelie camera is ready (the game's third-person camera, %s%s)", said, g_lensIn ? ", with its lens" : "");
    return nullptr;
}

// ---- the camera keeps out of the world: the script thread's half

// What a ray met: the map (ViceHook gives no entity for it), another vehicle, a person, or a thing standing about.
// (The game is asked which once for each one, and that is kept for two seconds.)
roomfx::Kind kindOf(Ent e, ULONGLONG now) {
    if (!e.valid()) return roomfx::MAP;
    static Ent known[4];
    static roomfx::Kind kinds[4];
    static int next;
    static ULONGLONG since;
    if (now - since > 2000) {
        since = now;
        for (Ent& k : known) k = Ent{};
    }
    for (int i = 0; i < 4; i++)
        if (known[i] == e) return kinds[i];
    roomfx::Kind kind = roomfx::OBJECT;
    pInit(0xA03313B33C26950Bull);  // ENTITY::IS_ENTITY_A_VEHICLE
    pPush(e.a), pPush(e.b);
    if ((pCall()[0] & 0xFFFFFFFFull) != 0) {
        kind = roomfx::VEHICLE;
    } else {
        pInit(0xD225B15A307E896Eull);  // ENTITY::IS_ENTITY_A_PED
        pPush(e.a), pPush(e.b);
        if ((pCall()[0] & 0xFFFFFFFFull) != 0) kind = roomfx::PED;
    }
    known[next] = e, kinds[next] = kind, next = (next + 1) % 4;
    return kind;
}

// The game's own ray from A to B, through everything of IGNORE's (the player's car); glass stops it.
roomfx::Hit rayIn(roomfx::Vec a, roomfx::Vec b, Ent ignore, ULONGLONG now) {
    const Vector3 from{a.x, a.y, a.z, 0}, to{b.x, b.y, b.z, 0};
    RayHit hit{};
    const int got = pRaycast(&from, &to, -1, ignore, 4, &hit);
    if (got == 0) return {};
    if (got != 1) return {roomfx::FAILED, 0, 0};
    const roomfx::Vec at{hit.pos.x, hit.pos.y, hit.pos.z};
    return {kindOf(hit.entity, now), roomfx::length(at - a), hit.entity.a ^ (hit.entity.b * 0x9E3779B97F4A7C15ull)};
}

struct Roomer {  // (script thread)
    roomfx::Scout scout;
    uint32_t had = 0;  // the camera's thread's last arm looked along
    ULONGLONG hadAt = 0;
    Peek atBody;
    uint8_t* body = nullptr;
} g_roomer;

// For the log, as the camera goes: what was in its way, if anything was.
void roomSum() {
    const roomfx::Tally t = g_roomer.scout.tally();
    const uint32_t in = g_roomIn.exchange(0, std::memory_order_relaxed);
    g_roomer.scout.counted();
    if (!t.looks || !(in || t.failed)) return;
    log("the wheelie camera and the world: %u looks of %.1f rays each (%u couldn't run); in its way: the map %u, a vehicle "
        "%u, a thing %u, a post that was looked past %u; the camera was in on %u frames", t.looks,
        double(t.rays) / t.looks, t.failed, t.map, t.vehicles, t.objects, t.posts, in);
}

void roomTick(Ent car, uint8_t* body, ULONGLONG now) {
    Roomer& r = g_roomer;
    if (body != r.body) r.body = body, r.atBody = Peek{}, r.scout.reset();
    while (g_rigLock.test_and_set(std::memory_order_acquire)) {}
    const roomfx::Rig g = g_rig;
    g_rigLock.clear(std::memory_order_release);
    if (g.count == r.had) {  // (the camera's thread placed no frame since: there is no arm to look along)
        if (r.hadAt && now - r.hadAt > 1000) r.scout.reset(), r.hadAt = 0;
        return;
    }
    r.had = g.count, r.hadAt = now;
    Pose p;
    if (!peek(r.atBody, body + 0x40, &p, sizeof(p)) || !sound(p)) return;
    const roomfx::Vec at{p.at.x + 32.f * float(p.at.sx), p.at.y + 32.f * float(p.at.sy), p.at.z};
    if (!r.scout.due(g, at, static_cast<uint32_t>(now))) return;
    const roomfx::Room found = r.scout.look(g, at, static_cast<uint32_t>(now), kRoom, [car, now](roomfx::Vec a, roomfx::Vec b) {
        return rayIn(a, b, car, now);
    });
    while (g_roomLock.test_and_set(std::memory_order_acquire)) {}
    g_room = found;
    g_roomLock.clear(std::memory_order_release);
}

// On the script thread: is it wanted, which car, and the mod is told twice a second how it goes.
void chaseTick(Ent car, bool driving, ULONGLONG now) {
    static ULONGLONG sentAt;
    static bool saidPlaced;
    // (nothing asked, or not for a second; or ViceDriftCam has its own camera on)
    if (!driving || now - g_chaseAt.load(std::memory_order_relaxed) >= 1000 || (g_yieldAt && now - g_yieldAt < kYieldMs)) {
        g_chaseCar.store(nullptr, std::memory_order_release);
        if (g_chaseIn) unhookChase(), roomSum();
        sentAt = 0;
        return;
    }
    const char* why = hookChase();
    uint8_t* body = nullptr;
    bool first = false;
    if (!why) {
        body = static_cast<uint8_t*>(reinterpret_cast<GuidToVehicleFn>(static_cast<uint8_t*>(pGameBase()) +
                                                                       kGuidToVehicle)(&car));
        int32_t mode = kThird;
        static Peek atMode;
        if (uint8_t* view = viewState())
            if (peek(atMode, view + kViewMode, &mode, 4) && mode == kFirstPerson) first = true, body = nullptr;
    }
    if (body) g_carVouchedAt.store(now, std::memory_order_relaxed);
    g_chaseCar.store(body, std::memory_order_release);
    if (body && pRaycast && chaseView().walls) roomTick(car, body, now);
    if (sentAt && now - sentAt < 500) return;
    sentAt = now;
    const uint32_t frames = g_chaseFrames.exchange(0, std::memory_order_relaxed);
    const uint32_t calls = g_chaseCalls.exchange(0, std::memory_order_relaxed);
    if (frames && !saidPlaced) {
        saidPlaced = true;
        log("the wheelie camera places the view (%u of the game's last %u camera frames; the game's own field of view "
            "%.1f, the mod's %.1f; the view is %s)", frames, calls, g_gameLens.load(), g_chaseLens.load(),
            g_chaseRule.load() ? "worked out here on every frame" : "the mod's, carried on between its frames");
    }
    char json[200];
    if (why) snprintf(json, sizeof(json), "{\"ok\":false,\"why\":\"%s\"}", why);
    else snprintf(json, sizeof(json), "{\"ok\":true,\"frames\":%u,\"calls\":%u,\"first\":%s,\"lens\":%s,\"far\":%u}",
                  frames, calls, first ? "true" : "false", g_lensIn ? "true" : "false",
                  g_chaseFarOff.load(std::memory_order_relaxed));
    if (pEmit) pEmit("vicedrag:chased", json);
}

// ---- events ---------------------------------------------------------------------------------------------------------

int g_padKind;           // the pad used last, as last told the Lua mod: 1 Xbox, 2 PlayStation, 3 another, 0 none yet
bool g_gradient = true;  // has this ViceHook drawGradient and drawTextStyled? (a stand-in may not, and Lua's vh.has
bool g_styled = true;    // can't tell)

void sayHello() {
    char json[256];
    snprintf(json, sizeof(json),
             "{\"version\":%d,\"build\":\"%s\",\"chase\":true,\"rule\":true,\"looks\":true,\"brief\":true,"
             "\"glides\":true,\"walls\":%s,\"pad\":%d,\"gradient\":%s,\"styled\":%s}",
             kProtocol, MG_VERSION_STR, pRaycast ? "true" : "false", g_padKind, g_gradient ? "true" : "false", g_styled ? "true" : "false");
    if (pEmit) pEmit("vicedrag:plugin", json);
}

double field(const char* json, const char* key, double fallback) {
    char k[32];
    snprintf(k, sizeof(k), "\"%s\":", key);
    const char* p = strstr(json, k);
    if (!p) return fallback;
    char* end = nullptr;
    const double v = strtod(p + strlen(k), &end);
    return end != p + strlen(k) ? v : fallback;
}

void onChase(const char*, const char* json, void*) {
    if (!json) return;
    const auto number = [json](const char* name, double usual, float low, float high) {
        const double v = field(json, name, usual);
        return std::isfinite(v) ? std::clamp(static_cast<float>(v), low, high) : static_cast<float>(usual);
    };
    // A word with "part" (the mod sends those between, while none of the settings has changed) has only what moves: the
    // rest is as the last whole one had it. With none to go by it is left alone: a whole one comes twice a second.
    static ChaseView whole;  // (script thread only, as every subscriber)
    // (A yaw that is no number is the camera off for that word, part or whole, as it always was: below.)
    const bool part = field(json, "part", 0) > 0;
    if (part && !whole.on) return;
    const double yaw = field(json, "yaw", NAN);
    const bool sound = std::isfinite(yaw) && std::fabs(yaw) < 1000;
    if (part && sound) {
        ChaseView v = whole;
        v.yaw = static_cast<float>(yaw), v.rate = number("rate", 0, -20.f, 20.f);
        v.gx = number("gx", 0, -kChaseGrade, kChaseGrade), v.gy = number("gy", 0, -kChaseGrade, kChaseGrade);
        v.look = number("look", 0, -3.2f, 3.2f);
        v.tvx = number("tvx", 0, -200.f, 200.f), v.tvy = number("tvy", 0, -200.f, 200.f);
        v.anew = static_cast<int>(number("anew", 0, 0.f, 1e6f));
        if (pGameBase) memcpy(&v.ms, static_cast<uint8_t*>(pGameBase()) + kGameMs, 4);
        while (g_chaseLock.test_and_set(std::memory_order_acquire)) {}
        g_chaseView = v;
        g_chaseLock.clear(std::memory_order_release);
        g_chaseAt.store(GetTickCount64(), std::memory_order_relaxed);
        return;
    }
    ChaseView v;
    v.on = field(json, "on", 0) > 0 && sound;
    v.yaw = v.on ? static_cast<float>(yaw) : 0.f;
    v.rate = number("rate", 0, -20.f, 20.f);
    v.dist = number("dist", 5.5, 1.f, 30.f), v.height = number("height", 1.6, -2.f, 15.f);
    v.aim = number("aim", 0.7, -2.f, 5.f);
    v.gx = number("gx", 0, -kChaseGrade, kChaseGrade), v.gy = number("gy", 0, -kChaseGrade, kChaseGrade);
    v.lens = number("fov", 0, 0.f, 120.f);
    // the rule worked out here: its numbers as the mod has them (each held to what makes sense)
    v.rule = field(json, "rule", 0) > 0;
    const chasefx::Settings built;
    v.set.swing = number("swing", built.swing, 0.f, 1.5f), v.set.lag = number("lag", built.lag, 0.5f, 40.f);
    v.set.easeAim = number("ease", built.easeAim, 0.5f, 60.f), v.set.dead = number("dead", built.dead, 0.f, 1.f);
    v.set.deadIn = number("din", built.deadIn, 0.05f, 5.f), v.set.deadStill = number("still", built.deadStill, 0.f, 5.f);
    v.set.deadQuiet = number("quiet", built.deadQuiet, 0.f, 1.f), v.set.deadTurn = number("turn", built.deadTurn, 0.f, 6.f);
    v.set.deadSlide = number("dslide", built.deadSlide, 0.f, 3.2f);
    v.set.deadStraight = number("straight", built.deadStraight, 0.f, 1.f);
    v.set.deadOff = number("doff", built.deadOff, 0.f, 1.f);
    v.set.farthest = number("far", built.farthest, 0.5f, 3.1416f);
    v.look = number("look", 0, -3.2f, 3.2f), v.looks = number("looks", 0, 0.f, 3.f), v.soft = field(json, "soft", 0) > 0;
    v.glide = number("glide", 0, 0.f, 3.f);
    v.walls = field(json, "walls", 0) > 0, v.top = number("top", 0, 0.f, 25.f);
    v.tvx = number("tvx", 0, -200.f, 200.f), v.tvy = number("tvy", 0, -200.f, 200.f);
    v.anew = static_cast<int>(number("anew", 0, 0.f, 1e6f));
    if (!part) whole = v, whole.on = field(json, "on", 0) > 0;
    if (pGameBase) memcpy(&v.ms, static_cast<uint8_t*>(pGameBase()) + kGameMs, 4);
    while (g_chaseLock.test_and_set(std::memory_order_acquire)) {}
    if (!v.on) {  // (off: the view it had is kept for the way out)
        const ChaseView was = g_chaseView;
        v.yaw = was.yaw, v.rate = 0, v.dist = was.dist, v.height = was.height, v.aim = was.aim;
        v.gx = was.gx, v.gy = was.gy, v.lens = was.lens;
        v.rule = was.rule, v.set = was.set, v.look = was.look, v.looks = was.looks, v.soft = was.soft, v.glide = was.glide;
        v.tvx = was.tvx, v.tvy = was.tvy, v.anew = was.anew, v.walls = was.walls, v.top = was.top;
    }
    g_chaseView = v;
    g_chaseLock.clear(std::memory_order_release);
    g_chaseAt.store(GetTickCount64(), std::memory_order_relaxed);
}
void onHello(const char*, const char*, void*) { sayHello(); }
// ViceDriftCam works a camera of its own. ViceHook hands an event to everyone who hears it before any plugin's next
// frame: so the game's code is as it should be by the time ViceDriftCam looks at it.
void onDriftCam(const char* name, const char* json, void*) {
    if (json && strstr(name, "neck") && !(field(json, "in", 0) > 0)) return;
    g_yieldAt = GetTickCount64();
    if (g_chaseIn) unhookChase();
}

// Runs on the script thread just before a plugin reload unloads this module: the game's code as it was, and a moment for
// a camera thread still on its way through to leave.
void onUnload() {
    const bool wait = g_follow[0].thunk != nullptr;
    unhookChase();
    if (wait) Sleep(30);
}

void scriptMain() {
    if (pSubscribe) {
        pSubscribe(g_module, "vicedrag:hello", onHello, nullptr);
        pSubscribe(g_module, "vicedrag:chase", onChase, nullptr);
        pSubscribe(g_module, "vicedriftcam:chase", onDriftCam, nullptr);
        pSubscribe(g_module, "vicedriftcam:neck", onDriftCam, nullptr);
    }
    if (pUnloadHandlerRegister) pUnloadHandlerRegister(g_module, onUnload);
    const uint32_t hv = pHookVersion ? pHookVersion() : 0;
    log("%s loaded, under ViceHook %u.%u.%u", MG_VERSION_STR, (hv >> 16) & 0xFF, (hv >> 8) & 0xFF, hv & 0xFF);
    sayHello();
    ULONGLONG nextPad = 0;
    for (;;) {
        const ULONGLONG now = GetTickCount64();
        if (pPadKind && now >= nextPad) {
            nextPad = now + 1000;
            const int kind = pPadKind();
            if (kind != g_padKind) g_padKind = kind, sayHello();
        }
        // (the natives only while the camera is asked for: at any other time a frame costs next to nothing)
        if (now - g_chaseAt.load(std::memory_order_relaxed) < 1000) {
            const Ent me = playerPed();
            const Ent car = me.valid() ? vehicleOf(me) : Ent{};
            chaseTick(car, car.valid() && driverOf(car) == me, now);
        } else {
            chaseTick(Ent{}, false, now);
        }
        pWait(0);
    }
}

bool resolve() {
    HMODULE vh = GetModuleHandleW(L"ViceHook.dll");
    if (!vh) return false;
    auto get = [&](const char* n) { return reinterpret_cast<void*>(GetProcAddress(vh, n)); };
    pLog = reinterpret_cast<LogLineFn>(get("logLine"));
    pScriptRegister = reinterpret_cast<ScriptRegisterFn>(get("scriptRegister"));
    pScriptUnregister = reinterpret_cast<ScriptUnregisterFn>(get("scriptUnregister"));
    pWait = reinterpret_cast<ScriptWaitFn>(get("scriptWait"));
    pInit = reinterpret_cast<NativeInitFn>(get("nativeInit"));
    pPush = reinterpret_cast<NativePushFn>(get("nativePush64"));
    pCall = reinterpret_cast<NativeCallFn>(get("nativeCall"));
    pSubscribe = reinterpret_cast<EventSubscribeFn>(get("eventSubscribe"));
    pEmit = reinterpret_cast<EventEmitFn>(get("eventEmit"));
    pUnloadHandlerRegister = reinterpret_cast<UnloadHandlerRegisterFn>(get("unloadHandlerRegister"));
    pHookVersion = reinterpret_cast<HookVersionFn>(get("getHookVersion"));
    pPadKind = reinterpret_cast<PadKindFn>(get("getPadKind"));
    g_gradient = get("drawGradient") != nullptr;
    g_styled = get("drawTextStyled") != nullptr;
    pGameBase = reinterpret_cast<GameBaseFn>(get("getGameBase"));
    pMemRead = reinterpret_cast<MemReadFn>(get("memRead"));
    if (HMODULE k32 = GetModuleHandleW(L"kernel32.dll"))
        pPages = reinterpret_cast<PagesFn>(reinterpret_cast<void*>(GetProcAddress(k32, "K32QueryWorkingSetEx")));
    pGameVersion = reinterpret_cast<GameVersionFn>(get("getGameVersion"));
    pGameBuildName = reinterpret_cast<GameBuildNameFn>(get("getGameBuildName"));
    pRaycast = reinterpret_cast<RaycastFn>(get("raycast"));
    if (!pScriptRegister || !pWait || !pInit || !pPush || !pCall || !pSubscribe || !pEmit) {
        log("this ViceHook.dll lacks what the plugin needs (0.24.0 or newer): not started");
        return false;
    }
    return true;
}

}  // namespace

BOOL APIENTRY DllMain(HMODULE module, DWORD reason, LPVOID) {
    if (reason == DLL_PROCESS_ATTACH) {
        // A launcher that loads the mods folder by name (Larp More Better does) gets here before ViceHook.dll. Refused
        // then, as nothing can be started yet: ViceHook loads this plugin itself once it is there. Kept in memory
        // instead, it would stay asleep for good, as ViceHook doesn't load again what is loaded already.
        if (!GetModuleHandleW(L"ViceHook.dll")) return FALSE;
        g_module = module;
        DisableThreadLibraryCalls(module);
        if (resolve()) pScriptRegister(module, scriptMain);
    } else if (reason == DLL_PROCESS_DETACH) {
        unhookChase();  // in case the unload handler didn't run (an older ViceHook)
        if (pScriptUnregister) pScriptUnregister(module);
    }
    return TRUE;
}
