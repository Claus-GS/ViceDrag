// Tests ViceDrag.cpp's camera on Linux, on real machine code: a stand-in game image with the calls that finish the game's
// third-person camera at the places they have in game build 1.0.2.1, made for real through the plugin's thunks, and a car
// driven past them frame by frame.
//   g++ -std=c++17 -I plugin/test plugin/test/hook_test.cpp -o build/hook_test && build/hook_test
#include <vector>
#include <cstddef>
#include <cstdio>
#include <cwchar>
#include "../ViceDrag.cpp"

HMODULE g_testSdl;
void* g_testButtonFn;
const wchar_t* g_testPlugin;
const void* g_testCode;
const wchar_t* g_testCodeName = L"";
ULONGLONG g_testNow = 1000000;

static int g_failed;
#define CHECK(c, what)                                                    \
    do {                                                                  \
        if (c) printf("pass %s\n", what);                                 \
        else printf("FAIL %s (line %d)\n", what, __LINE__), g_failed++;  \
    } while (0)
static const char* words(const char* format, double a = 0, double b = 0) {  // for a CHECK's text with numbers in it
    static char text[400];
    return snprintf(text, sizeof(text), format, a, b), text;
}

static int32_t i32(const uint8_t* p, size_t at) {
    int32_t v;
    memcpy(&v, p + at, 4);
    return v;
}
static void setI32(uint8_t* p, size_t at, int32_t v) { memcpy(p + at, &v, 4); }
constexpr size_t kViewRequest = 0xA8;
constexpr int32_t kNoRequest = -1;

static uint8_t* g_image;          // the stand-in game image
constexpr size_t kImageSize = 0x0B06D000;
static uint8_t g_vehicle[0x100];  // a CVehicle
static void* guidToVehicle(const Ent* e) { return e->a == 77 ? g_vehicle : nullptr; }
static void absJump(uint8_t* at, void* to) {  // mov rax, to; jmp rax
    at[0] = 0x48, at[1] = 0xB8;
    memcpy(at + 2, &to, 8);
    at[10] = 0xFF, at[11] = 0xE0;
}
static int g_asks;         // ViceHook's guarded reads so far
static bool g_refuseRead;  // the memory asked about isn't there
static BOOL fakeMemRead(const void* at, void* out, size_t n) {
    g_asks++;
    if (!at || g_refuseRead) return FALSE;
    memcpy(out, at, n);
    return TRUE;
}
// Windows' quick question about pages (K32QueryWorkingSetEx), as the test has it answer
enum Quick { QUICK_YES, QUICK_LARGE, QUICK_AWAY, QUICK_NOACCESS, QUICK_GUARD, QUICK_BAD, QUICK_FAILS };
static Quick g_quick;
static int g_quickCalls, g_quickPages, g_quickBad = -1;  // calls so far; pages in the last; which page of it isn't there
static BOOL fakePages(HANDLE, PVOID info, DWORD bytes) {
    auto* ws = static_cast<PSAPI_WORKING_SET_EX_INFORMATION*>(info);
    const DWORD count = bytes / sizeof(*ws);
    g_quickCalls++, g_quickPages = static_cast<int>(count);
    if (g_quick == QUICK_FAILS) return FALSE;
    for (DWORD i = 0; i < count; i++) {
        if (reinterpret_cast<uintptr_t>(ws[i].VirtualAddress) & 4095) g_quickPages = -1;  // (not asked by the page)
        auto& v = ws[i].VirtualAttributes;
        v.Valid = g_quick != QUICK_AWAY && static_cast<int>(i) != g_quickBad;
        v.LargePage = g_quick == QUICK_LARGE, v.Bad = g_quick == QUICK_BAD;
        v.Win32Protection = g_quick == QUICK_NOACCESS ? PAGE_NOACCESS
                            : g_quick == QUICK_GUARD ? PAGE_READWRITE | PAGE_GUARD : PAGE_READWRITE;
    }
    return TRUE;
}
static void* fakeGameBase() { return g_image; }
static uint32_t g_stamp = 1794606036u;
static const char* g_buildName = "Xbox Series 1.0.2.1";
static uint32_t fakeGameVersion() { return g_stamp; }
static int fakeBuildName(char* out, int cap) {
    snprintf(out, cap, "%s", g_buildName);
    return static_cast<int>(strlen(g_buildName));
}
static char g_chasedJson[256], g_helloJson[384], g_logged[4096];
static int g_chasedSaid;
static BOOL fakeEmit(const char* name, const char* json) {
    if (strcmp(name, "vicedrag:chased") == 0) snprintf(g_chasedJson, sizeof(g_chasedJson), "%s", json), g_chasedSaid++;
    if (strcmp(name, "vicedrag:plugin") == 0) snprintf(g_helloJson, sizeof(g_helloJson), "%s", json);
    return TRUE;
}
static void fakeLog(const char* line) {
    if (strlen(g_logged) > sizeof(g_logged) / 2) g_logged[0] = 0;
    const size_t n = strlen(g_logged);
    snprintf(g_logged + n, sizeof(g_logged) - n, "%s\n", line);
}
static bool has(const char* text, const char* part) { return text && strstr(text, part) != nullptr; }

// ---- the in-car view

// The game's code round the call: go(regs, call) loads every register the call's target may read, with the camera in
// rsi, and jumps to the call. The target (seenByGame) notes what it was given, and changes it all as a real one may.
struct Regs {
    uint64_t rax, rcx, rdx, r8, r9, r10, r11, rsi, rsp, back, flags;
    alignas(16) uint8_t xmm[6][16];
};
extern "C" {
Regs g_seen;       // what the game's function was called with
uint64_t g_goRsp;  // the stack at the call
void go(const Regs* regs, const void* call);
void seenByGame();
void goBack();
}
__asm__(R"(
.text
.globl go, seenByGame, goBack
go:
    pushq %rbx; pushq %rbp; pushq %r12; pushq %r13; pushq %r14; pushq %r15; subq $8, %rsp
    movq %rsi, %rbx
    movq %rdi, %rbp
    movdqu 0x60(%rbp), %xmm0; movdqu 0x70(%rbp), %xmm1; movdqu 0x80(%rbp), %xmm2
    movdqu 0x90(%rbp), %xmm3; movdqu 0xA0(%rbp), %xmm4; movdqu 0xB0(%rbp), %xmm5
    movq 0x00(%rbp), %rax; movq 0x08(%rbp), %rcx; movq 0x10(%rbp), %rdx; movq 0x18(%rbp), %r8
    movq 0x20(%rbp), %r9; movq 0x28(%rbp), %r10; movq 0x30(%rbp), %r11; movq 0x38(%rbp), %rsi
    movq %rsp, g_goRsp(%rip)
    stc
    jmpq *%rbx
goBack:
    addq $8, %rsp; popq %r15; popq %r14; popq %r13; popq %r12; popq %rbp; popq %rbx
    ret
seenByGame:
    movq %rax, 0x00+g_seen(%rip); movq %rcx, 0x08+g_seen(%rip); movq %rdx, 0x10+g_seen(%rip)
    movq %r8, 0x18+g_seen(%rip); movq %r9, 0x20+g_seen(%rip); movq %r10, 0x28+g_seen(%rip)
    movq %r11, 0x30+g_seen(%rip); movq %rsi, 0x38+g_seen(%rip); movq %rsp, 0x40+g_seen(%rip)
    pushfq; popq %rax; movq %rax, 0x50+g_seen(%rip)
    movq (%rsp), %rax; movq %rax, 0x48+g_seen(%rip)
    movdqu %xmm0, 0x60+g_seen(%rip); movdqu %xmm1, 0x70+g_seen(%rip); movdqu %xmm2, 0x80+g_seen(%rip)
    movdqu %xmm3, 0x90+g_seen(%rip); movdqu %xmm4, 0xA0+g_seen(%rip); movdqu %xmm5, 0xB0+g_seen(%rip)
    xorl %ecx, %ecx; xorl %edx, %edx; pxor %xmm0, %xmm0
    ret
)");
static_assert(offsetof(Regs, xmm) == 0x60 && offsetof(Regs, back) == 0x48 && offsetof(Regs, flags) == 0x50, "as the code has it");

static void farJump(uint8_t* at, void* to) {  // jmp [rip+0]: no register changed
    at[0] = 0xFF, at[1] = 0x25, memset(at + 2, 0, 4);
    memcpy(at + 6, &to, 8);
}

static uint8_t g_cam[0x1C00];   // the game's first-person camera
static uint8_t g_view[0x100];   // the component that holds the view
static void* fakeViewState() { return g_view; }
template <class T> static void put(uintptr_t rva, T v) { memcpy(g_image + rva, &v, sizeof(v)); }

// A car driven on a flat road: heading, place (kept as the game keeps it) and speed.
struct Drive {
    double x = 5, y = 5, z = 20, head = 0;
    uint32_t ms = 500000;
    // one frame: V m/s, sliding SLIDE degrees (+ = to the right of the nose), turning TURN degrees a second (+ = right)
    void frame(double v, double slide, double turn, double dt = 1 / 60.0) {
        head += turn * dt / 57.29577951;
        const double way = head + slide / 57.29577951;
        x += v * std::sin(way) * dt, y += v * std::cos(way) * dt;
        carry += dt * 1000;
        const auto whole = uint32_t(carry);
        carry -= whole, ms += whole;
        put(kGameMs, ms), put(kGameStep, float(dt));
        place(g_vehicle + 0x40, 0, 0);
        camera();
    }
    void camera() { place(g_cam + 0x20, 0.4, 1.1); }  // the game works its camera out: the seat's view
    double carry = 0;

private:
    void place(uint8_t* out, double side, double up) const {
        Pose p{};
        const float s = float(std::sin(head)), c = float(std::cos(head));
        p.right = {c, -s, 0, 0}, p.forward = {s, c, 0, 0}, p.up = {0, 0, 1, 0};
        const double px = x + side * c, py = y - side * s;
        const int sx = int(std::floor(px / 32)), sy = int(std::floor(py / 32));
        p.at = {float(px - 32.0 * sx), float(py - 32.0 * sy), float(z + up), int16_t(sx), int16_t(sy)};
        memcpy(out, &p, sizeof(p));
    }
};
static Pose camPose() {
    Pose p;
    memcpy(&p, g_cam + 0x20, sizeof(p));
    return p;
}
static Pose carPose() {
    Pose p;
    memcpy(&p, g_vehicle + 0x40, sizeof(p));
    return p;
}
static float turned() {  // how far the view looks to the right of the car's nose, degrees
    const Pose a = camPose(), b = carPose();
    return 57.29578f * std::atan2(dot(a.forward.vec(), b.right.vec()), dot(a.forward.vec(), b.forward.vec()));
}
static Regs g_regs;
static bool same(const Pose& a, const Pose& b) { return memcmp(&a, &b, sizeof(Pose)) == 0; }

// ---- the camera: the game's third-person camera placed on every frame drawn

static uint8_t g_fcam[0x100];      // the game's follow camera (the pose at +0x20)
static uint8_t g_director[0x300];  // the gameplay director: the camera that shows at +0x238
static uint8_t g_frame[0x80];      // what the lens is stored in (+0x50)
static const double kRad = 57.29577951;

// The game's own place for its follow camera: BACK metres behind the nose turned ROUND degrees, UP metres up, level.
static void gameFollow(const Drive& d, double back = 6.5, double up = 1.9, double round = 0) {
    Pose p{};
    const double h = d.head + round / kRad;
    const float s = float(std::sin(h)), c = float(std::cos(h));
    p.right = {c, -s, 0, 0.25f}, p.forward = {s, c, 0, 0.5f}, p.up = {0, 0, 1, 0.75f};
    const double px = d.x - back * s, py = d.y - back * c;
    const int sx = int(std::floor(px / 32)), sy = int(std::floor(py / 32));
    p.at = {float(px - 32.0 * sx), float(py - 32.0 * sy), float(d.z + up), int16_t(sx), int16_t(sy)};
    memcpy(g_fcam + 0x20, &p, sizeof(p));
}
static Pose followPose() {
    Pose p;
    memcpy(&p, g_fcam + 0x20, sizeof(p));
    return p;
}
static Vec fromCar() { return between(carPose().at, followPose().at); }  // the camera from the car, metres
static void chase(const char* json) { onChase("vicedrag:chase", json, nullptr); }
// the mod's word: the view's yaw in the mod's own measure (the world's x axis is 0, counter-clockwise), radians
static void chaseYaw(double yaw, double rate = 0, const char* more = "") {
    char json[256];
    snprintf(json, sizeof(json), "{\"on\":1,\"yaw\":%.9g,\"rate\":%.9g,\"dist\":5.5,\"height\":1.6,\"aim\":0.7,\"gx\":0,\"gy\":0,"
             "\"fov\":62%s}", yaw, rate, more);
    chase(json);
}
static double noseYaw(const Drive& d) { return 1.5707963267948966 - d.head; }  // the nose, in the mod's measure
static void finalizeAt(uintptr_t site) {
    memset(&g_seen, 0, sizeof(g_seen));
    go(&g_regs, g_image + site);
}
static bool passedOnAt(uintptr_t site) {
    return memcmp(&g_seen, &g_regs, offsetof(Regs, rsp)) == 0 && memcmp(g_seen.xmm, g_regs.xmm, sizeof(g_regs.xmm)) == 0 &&
           g_seen.rsp == g_goRsp - 8 && g_seen.back == reinterpret_cast<uint64_t>(g_image + site + 5) && (g_seen.flags & 1);
}
static float lensOf(float fov) {  // the game stores a field of view: what ends up in the frame
    Regs r = g_regs;
    r.rcx = reinterpret_cast<uint64_t>(g_frame);
    memcpy(r.xmm[0], &fov, 4);
    memset(g_frame, 0, sizeof(g_frame));
    go(&r, g_image + kLensStore);
    float got;
    memcpy(&got, g_frame + 0x50, 4);
    return got;
}

// ---- the world for the camera that keeps out of it: boxes along the axes, ViceHook's raycast over them, and the two
// natives that say what an entity is (500: a vehicle, 600: a person, anything else: a thing)
struct Solid {
    float lo[3], hi[3];
    Ent who;
    bool there;
    bool plant = false;  // met only by a ray that asks for the game's bit 256 as well
};
static std::vector<Solid> g_solids;
static int g_rays, g_rayAnswer = 1;  // rays so far; -1: the game doesn't run them
static int g_rayKinds, g_raysOfAll, g_raysOfSome;  // the kinds the last ray asked for; rays that asked for all, for fewer
static Ent g_rayIgnored;
static int fakeRaycast(const Vector3* from, const Vector3* to, int flags, Ent ignore, int options, RayHit* hit) {
    g_rays++, g_rayIgnored = ignore, g_rayKinds = flags;
    (flags == -1 ? g_raysOfAll : g_raysOfSome)++;
    if (g_rayAnswer < 0 || options != 4) return -1;
    const float f[3] = {from->x, from->y, from->z}, v[3] = {to->x - from->x, to->y - from->y, to->z - from->z};
    float nearest = 2;
    const Solid* met = nullptr;
    for (const Solid& b : g_solids) {
        if (!b.there || (b.plant && !(flags & 0x100))) continue;
        float t0 = 0, t1 = 1;
        bool inside = true, miss = false;
        for (int i = 0; i < 3; i++) {
            if (f[i] < b.lo[i] || f[i] > b.hi[i]) inside = false;
            if (std::fabs(v[i]) < 1e-9f) {
                if (f[i] < b.lo[i] || f[i] > b.hi[i]) miss = true;
                continue;
            }
            float x = (b.lo[i] - f[i]) / v[i], y = (b.hi[i] - f[i]) / v[i];
            if (x > y) std::swap(x, y);
            t0 = std::max(t0, x), t1 = std::min(t1, y);
        }
        if (inside || miss || t0 > t1 || t0 >= nearest) continue;
        nearest = t0, met = &b;
    }
    if (!met) return 0;
    hit->pos = {f[0] + v[0] * nearest, f[1] + v[1] * nearest, f[2] + v[2] * nearest, 0};
    hit->entity = met->who;
    return 1;
}
static uint64_t g_nativeId, g_nativeArgs[8], g_nativeOut[4];
static int g_nativeArgc, g_nativeCalls;
static void fakeInit(uint64_t id) { g_nativeId = id, g_nativeArgc = 0; }
static void fakePush(uint64_t v) {
    if (g_nativeArgc < 8) g_nativeArgs[g_nativeArgc++] = v;
}
static uint64_t* fakeCall() {
    g_nativeCalls++;
    g_nativeOut[0] = 0xAAAAAAAA00000000ull;  // (a BOOL is the low half; the rest is what was there)
    if (g_nativeId == 0xA03313B33C26950Bull && g_nativeArgs[0] == 500) g_nativeOut[0] |= 1;
    if (g_nativeId == 0xD225B15A307E896Eull && g_nativeArgs[0] == 600) g_nativeOut[0] |= 1;
    return g_nativeOut;
}

static void chaseTests() {
    if (g_image == MAP_FAILED) return;
    const Ent car{77, 0};
    // five bytes changed while the game may run them: every place in an 8-byte cell
    {
        alignas(8) uint8_t code[24];
        const uint8_t have[5] = {0xE8, 1, 2, 3, 4}, want[5] = {0xE9, 9, 8, 7, 6}, other[5] = {0xE8, 1, 2, 3, 5};
        bool good = true;
        for (size_t off = 0; off < 7; off++) {
            for (size_t i = 0; i < sizeof(code); i++) code[i] = uint8_t(0xA0 + i);
            uint8_t clean[24];
            memcpy(code + off, have, 5), memcpy(clean, code, 24);
            good = good && !swapFive(code + off, other, want) && memcmp(code, clean, 24) == 0;
            good = good && swapFive(code + off, have, want) && memcmp(code + off, want, 5) == 0;
            memcpy(code + off, have, 5);
            good = good && memcmp(code, clean, 24) == 0;  // (nothing round the five bytes was touched)
        }
        CHECK(good, "five bytes are changed at any place in a cell, only where they are as expected, nothing round them");
        memcpy(code + 7, have, 5);
        CHECK(!swapFive(code + 7, have, want) && memcmp(code + 7, have, 5) == 0, "(the one place it can't: left as it is)");
    }
    uint8_t* const a = g_image + kFollowCallA;
    uint8_t* const b = g_image + kFollowCallB;
    uint8_t* const lens = g_image + kLensStore;
    memcpy(a, kFollowBytesA, 5), memcpy(b, kFollowBytesB, 5), memcpy(lens, kLensBytes, 5);
    farJump(a + 5, reinterpret_cast<void*>(&goBack)), farJump(b + 5, reinterpret_cast<void*>(&goBack));
    farJump(lens + 5, reinterpret_cast<void*>(&goBack));
    farJump(g_image + kFinalize, reinterpret_cast<void*>(&seenByGame));
    absJump(g_image + kViewState, reinterpret_cast<void*>(&fakeViewState));
    CHECK(i32(a, 1) + int64_t(kFollowCallA) + 5 == int64_t(kFinalize) && i32(b, 1) + int64_t(kFollowCallB) + 5 == int64_t(kFinalize),
          "(both calls go to the function that finishes a camera, as the game has them)");
    put(kDirector, reinterpret_cast<uint64_t>(g_director));
    const auto shows = [](uint8_t* cam) {
        const auto p = reinterpret_cast<uint64_t>(cam);
        memcpy(g_director + kDirectorActive, &p, 8);
    };
    shows(g_fcam);
    setI32(g_view, kViewMode, kThird), setI32(g_view, kViewRequest, kNoRequest);
    g_regs.rsi = reinterpret_cast<uint64_t>(g_fcam);
    uint8_t cleanA[16], cleanB[16], cleanL[16], now[16];
    memcpy(cleanA, a - 3, 16), memcpy(cleanB, b - 3, 16), memcpy(cleanL, lens - 3, 16);
    const auto untouched = [&] {
        return memcmp(cleanA, a - 3, 16) == 0 && memcmp(cleanB, b - 3, 16) == 0 && memcmp(cleanL, lens - 3, 16) == 0;
    };
    Drive d;
    d.x = 100, d.y = 200;
    const auto tick = [&](bool driving = true) { g_testNow += 16, chaseTick(car, driving, g_testNow); };
    // one frame of the game: the car moves, the game works out its own follow camera, the mod may speak, and the
    // camera is finished through the first call
    const auto frame = [&](double v = 0, double slide = 0, double turn = 0) {
        d.frame(v, slide, turn);
        gameFollow(d);
        tick();
        finalizeAt(kFollowCallA);
    };
    g_chasedSaid = 0;
    for (int i = 0; i < 40; i++) frame(10);
    Pose game = followPose();
    gameFollow(d);
    CHECK(untouched() && !g_chaseIn && !g_chasedSaid && same(game, followPose()),
          "not asked for: the game's code and camera untouched, nothing said");
    sayHello();
    CHECK(has(g_helloJson, "\"chase\":true"), "the plugin's hello says it has the camera");

    // what keeps the hooks out
    g_stamp = 123, g_buildName = "Xbox Series 1.0.3.0";
    chaseYaw(noseYaw(d));
    tick();
    CHECK(untouched() && has(g_chasedJson, "\"ok\":false") && has(g_chasedJson, "isn't 1.0.2.1"),
          "another game build: nothing changed, and the mod is told why");
    CHECK(!strchr(g_chasedJson, '\\') && strlen(g_chasedJson) < 199, "the reason fits, as plain text inside the JSON");
    g_stamp = 1794606036u, g_buildName = "";
    const auto fresh = [] { return g_chaseWhy = nullptr, hookChase(); };
    b[1] = 0x77;
    CHECK(has(fresh(), "another mod") && b[1] == 0x77 && memcmp(cleanA, a - 3, 16) == 0 && !g_chaseIn,
          "another mod has one of the calls: both left alone");
    memcpy(b, kFollowBytesB, 5);
    a[0] = 0x90;
    CHECK(has(fresh(), "isn't where") && !g_chaseIn, "other code there: not hooked");
    memcpy(a, kFollowBytesA, 5);
    CHECK(hookChase() != nullptr && untouched(), "asked once a load: the answer stays");

    // asked for: both calls go through the thunk, and the lens's store too
    g_chaseWhy = nullptr, g_chasedJson[0] = 0, g_testNow += 600;
    chaseYaw(noseYaw(d));
    tick();
    CHECK(g_chaseIn && g_lensIn && a[0] == 0xE8 && b[0] == 0xE8 && lens[0] == 0xE9, "hooked: still two calls, and a jump at the lens");
    memcpy(now, a - 3, 16);
    CHECK(memcmp(now, cleanA, 4) == 0 && memcmp(now + 8, cleanA + 8, 8) == 0 && memcmp(now + 4, cleanA + 4, 4) != 0,
          "only the 4 bytes of where the first call goes changed");
    memcpy(now, b - 3, 16);
    CHECK(memcmp(now, cleanB, 4) == 0 && memcmp(now + 8, cleanB + 8, 8) == 0, "and of the second");
    memcpy(now, lens - 3, 16);
    CHECK(memcmp(now, cleanL, 3) == 0 && memcmp(now + 8, cleanL + 8, 8) == 0, "and the lens's five bytes");
    CHECK(g_chaseCar.load() == g_vehicle && has(g_chasedJson, "\"ok\":true"), "the player's car is known, the mod is told");
    d.frame(0, 0, 0), gameFollow(d);
    finalizeAt(kFollowCallA);
    CHECK(passedOnAt(kFollowCallA), "the first call: every register, the flags and the stack reach the game's function");
    finalizeAt(kFollowCallB);
    CHECK(passedOnAt(kFollowCallB), "the second call too");

    // eased in from the game's own camera, then exactly where the mod's rule has it
    const auto ours = [&](double yaw, double dist = 5.5, double height = 1.6) {
        const Vec c = fromCar();
        return std::fabs(c.x + dist * std::cos(yaw)) < 2e-3 && std::fabs(c.y + dist * std::sin(yaw)) < 2e-3 &&
               std::fabs(c.z - height) < 2e-3;
    };
    const auto looksAtCar = [&](double aim = 0.7) {  // down its forward axis: the car's middle, AIM up
        const Pose p = followPose();
        const Vec c = fromCar();
        const Vec to = unit(Vec{-c.x, -c.y, float(aim) - c.z});
        return dot(to, p.forward.vec()) > 0.999999f && std::fabs(p.right.z) < 1e-5f && p.up.z > 0.5f && sound(p);
    };
    {
        g_chaser = Chaser();
        g_testNow += 16;
        const double yaw = noseYaw(d) + 40 / kRad;  // the view 40 degrees round from behind the car
        float step = 0, most = 0;
        Vec was{};
        bool level = true;
        for (int i = 0; i < 30; i++) {
            chaseYaw(yaw);
            frame(15);
            const Vec c = fromCar();
            if (i == 0) {
                const Vec g{float(-6.5 * std::sin(d.head)), float(-6.5 * std::cos(d.head)), 1.9f};
                step = std::sqrt(dot(c + g * -1.f, c + g * -1.f));
            } else {
                most = std::max(most, std::sqrt(dot(c + was * -1.f, c + was * -1.f)));
            }
            was = c;
            level = level && std::fabs(followPose().right.z) < 1e-5f && sound(followPose());
        }
        CHECK(step < 0.1f, "the first frame: hardly off the game's own camera (no cut)");
        CHECK(most < 0.5f && most > 0.05f, "then eased over, no more than half a metre a frame");
        CHECK(level, "level and square all the way");
        CHECK(ours(yaw) && looksAtCar(), "after a third of a second: 5.5 m behind the view's direction, 1.6 m up, looking at the car");
        CHECK(std::fabs(followPose().right.pad - 0.25f) < 1e-6f, "(what else the game keeps in the camera's axes is left)");
    }
    // every frame from the car's place on that frame, the mod's word or not
    {
        const double yaw = noseYaw(d) + 40 / kRad;
        bool good = true;
        for (int i = 0; i < 40; i++) {
            if (i % 3 == 0) chaseYaw(yaw);  // (the mod isn't run on two frames of three)
            frame(30, 10, 25);
            good = good && ours(yaw) && looksAtCar();
        }
        CHECK(good, "at 108 km/h in a bend, the mod run on one frame in three: on the car every frame, to the millimetre");
        // the yaw carried on at its turning speed between the mod's words, for a tenth of a second at most
        const uint32_t at = d.ms;  // (the game's time when the mod's word comes)
        chaseYaw(yaw, 1.0);
        frame(30);
        for (int i = 0; i < 3; i++) frame(30);
        const double carried = double(d.ms - at) / 1000;
        CHECK(ours(yaw + carried) && carried > 0.04, "three frames with no word: the view turned on at its speed");
        for (int i = 0; i < 12; i++) frame(30);
        CHECK(ours(yaw + 0.1), "but no further than a tenth of a second's turn");
        // twice in a frame (both calls for the same camera): the second changes nothing
        chaseYaw(yaw);
        frame(30);
        const Pose once = followPose();
        const uint32_t frames = g_chaseFrames.load();
        finalizeAt(kFollowCallB);
        CHECK(same(once, followPose()) && g_chaseFrames.load() == frames, "the second call in a frame changes nothing");
        // the road's slope, as the mod's cameras had it: the camera rises with the road behind the car
        chaseYaw(yaw, 0, ",\"gx\":0.1,\"gy\":0");
        chase("{\"on\":1,\"yaw\":0,\"rate\":0,\"dist\":5.5,\"height\":1.6,\"aim\":0.7,\"gx\":0.1,\"gy\":0.05,\"fov\":62}");
        frame(30);
        CHECK(std::fabs(fromCar().z - (1.6 - 0.55)) < 2e-3, "a road falling away behind: the camera 0.55 m lower");
        chase("{\"on\":1,\"yaw\":0,\"rate\":0,\"dist\":5.5,\"height\":1.6,\"aim\":0.7,\"gx\":-0.9,\"gy\":0,\"fov\":62}");
        frame(30);
        CHECK(std::fabs(fromCar().z - (1.6 + 0.6 * 5.5)) < 2e-3, "and no steeper than the mod's own limit");
        // across the line between two of the game's 32 m squares
        d.x = 129.0, d.y = 191.0;
        chaseYaw(0.3);
        frame(0);
        const Pose c = followPose(), v = carPose();
        CHECK(ours(0.3) && (c.at.sx != v.at.sx || c.at.sy != v.at.sy) && c.at.x >= 0 && c.at.x < 32 && c.at.y >= 0 && c.at.y < 32,
              "the camera in the next square from the car's: placed right, kept as the game keeps a place");
    }
    // the lens
    {
        chaseYaw(0.3);
        frame(0);
        CHECK(std::fabs(lensOf(50) - 62) < 1e-4f, "the game's field of view of 50 is stored as the mod's 62");
        CHECK(std::fabs(lensOf(0.5f) - 0.5f) < 1e-6f && lensOf(300) == 300, "what is no field of view goes through as it is");
        g_testNow += 200;
        CHECK(lensOf(50) == 50, "not placed for a moment (another camera's frame): the game's own");
        chase("{\"on\":1,\"yaw\":0.3,\"rate\":0,\"dist\":5.5,\"height\":1.6,\"aim\":0.7,\"fov\":0}");
        frame(0);
        CHECK(lensOf(50) == 50, "no field of view asked for: the game's own");
        Regs r = g_regs;
        r.rcx = reinterpret_cast<uint64_t>(g_frame);
        memset(&g_seen, 0, sizeof(g_seen));
        go(&r, g_image + kLensStore);
        CHECK(true, "(the store's thunk comes back)");
    }
    // the mod stops: eased back to the game's own camera, then nothing is written
    {
        chaseYaw(noseYaw(d) + 1.0);
        for (int i = 0; i < 30; i++) chaseYaw(noseYaw(d) + 1.0), frame(20);
        CHECK(ours(noseYaw(d) + 1.0), "(placed)");
        chase("{\"on\":0}");
        frame(20);
        const Vec first = fromCar();
        CHECK(std::fabs(first.x + 5.5 * std::cos(noseYaw(d) + 1.0)) < 0.2 && std::fabs(first.z - 1.6) < 0.05,
              "switched off: the first frame hardly off where it was (no cut)");
        const float mid = lensOf(50);
        for (int i = 0; i < 6; i++) frame(20);
        CHECK(mid > 60 && lensOf(50) < mid && lensOf(50) > 50, "the lens eases back with it");
        for (int i = 0; i < 30; i++) frame(20);
        d.frame(20, 0, 0), gameFollow(d);
        game = followPose();
        tick();
        finalizeAt(kFollowCallA);
        CHECK(same(game, followPose()) && lensOf(50) == 50, "after a third of a second: the game's own camera and lens, untouched");
        // the mod's word stays away (the phone, a menu): the same, after 0.4 s of the game's time
        for (int i = 0; i < 30; i++) chaseYaw(noseYaw(d) + 1.0), frame(20);
        CHECK(ours(noseYaw(d) + 1.0), "(placed again)");
        for (int i = 0; i < 20; i++) g_chaseAt.store(g_testNow), frame(20);
        CHECK(ours(noseYaw(d) + 1.0), "a third of a second without a word: still placed");
        for (int i = 0; i < 40; i++) g_chaseAt.store(g_testNow), frame(20);
        d.frame(20, 0, 0), gameFollow(d);
        game = followPose();
        finalizeAt(kFollowCallA);
        CHECK(same(game, followPose()), "no word for longer: back to the game's own camera");
        // the game paused (its clock stands still, the frames go on): the camera stays where it is
        for (int i = 0; i < 30; i++) chaseYaw(0.5), frame(20);
        const Pose held = followPose();
        bool stays = true;
        for (int i = 0; i < 90; i++) {
            put(kGameStep, 0.f);
            gameFollow(d);
            g_testNow += 16;
            finalizeAt(kFollowCallA);
            stays = stays && same(held, followPose());
        }
        CHECK(stays, "paused for a second and a half: the camera stays put");
    }
    // only the camera that shows, only in third person, only while driving
    {
        for (int i = 0; i < 30; i++) chaseYaw(0.5), frame(20);
        static uint8_t cutscene[0x100];
        shows(cutscene);
        chaseYaw(0.5);
        d.frame(20, 0, 0), gameFollow(d);
        game = followPose();
        tick();
        finalizeAt(kFollowCallA);
        CHECK(same(game, followPose()), "another camera shows (a cutscene): the follow camera is left alone");
        for (int i = 0; i < 30; i++) chaseYaw(0.5), frame(20);
        shows(g_fcam);
        chaseYaw(0.5);
        frame(20);
        const Vec back = fromCar();
        CHECK(std::fabs(back.x + 6.5 * std::sin(d.head)) < 0.2 && std::fabs(back.y + 6.5 * std::cos(d.head)) < 0.2,
              "it shows again: eased in anew from the game's own place");
        for (int i = 0; i < 30; i++) chaseYaw(0.5), frame(20);
        CHECK(ours(0.5), "(and placed)");
        setI32(g_view, kViewMode, kFirstPerson);
        g_chasedJson[0] = 0;
        for (int i = 0; i < 40; i++) chaseYaw(0.5), frame(20);
        d.frame(20, 0, 0), gameFollow(d);
        game = followPose();
        finalizeAt(kFollowCallA);
        CHECK(same(game, followPose()) && has(g_chasedJson, "\"first\":true"), "the game in first person: left alone, and the mod is told");
        setI32(g_view, kViewMode, kThird);
        for (int i = 0; i < 30; i++) chaseYaw(0.5), frame(20);
        CHECK(ours(0.5), "(third person again: placed)");
        chaseYaw(0.5);
        d.frame(20, 0, 0), gameFollow(d);
        game = followPose();
        tick(false);
        finalizeAt(kFollowCallA);
        CHECK(same(game, followPose()) && g_chaseCar.load() == nullptr, "out of the driver's seat: left alone at once");
        // a place that can't be right (the game's own camera 100 m from ours): nothing is written
        for (int i = 0; i < 30; i++) chaseYaw(0.5), frame(20);
        chaseYaw(0.5);
        d.frame(20, 0, 0), gameFollow(d, 100);
        game = followPose();
        tick();
        finalizeAt(kFollowCallA);
        CHECK(same(game, followPose()) && g_chaseFarOff.load() == 1, "100 m from the game's own camera: nothing written");
        // a look behind as it starts: no easing through the car
        g_chaser = Chaser();
        chaseYaw(noseYaw(d) + 3.14159265);
        frame(20);
        CHECK(ours(noseYaw(d) + 3.14159265) && looksAtCar(), "a look behind held as it starts: there at once");
        // what the mod is told, twice a second
        g_chasedSaid = 0;
        g_chasedJson[0] = 0;
        for (int i = 0; i < 125; i++) chaseYaw(0.5), frame(20);  // two seconds
        CHECK(g_chasedSaid >= 3 && g_chasedSaid <= 5 && has(g_chasedJson, "\"ok\":true,\"frames\":3") && has(g_chasedJson, "\"lens\":true"),
              "the mod is told twice a second how many frames were placed");
        CHECK(has(g_logged, "the wheelie camera places the view"), "and the log says once that it works");
        // nonsense from the mod
        chase("{\"on\":1,\"yaw\":\"x\"}");
        CHECK(!g_chaseView.on, "no yaw: not on");
        chase("{\"on\":1,\"yaw\":1e30,\"dist\":-4,\"height\":900,\"fov\":999}");
        CHECK(!g_chaseView.on, "a yaw that is no angle: not on");
        chase("{\"on\":1,\"yaw\":1,\"dist\":-4,\"height\":900,\"fov\":999,\"rate\":1e9}");
        CHECK(g_chaseView.on && g_chaseView.dist == 1 && g_chaseView.height == 15 && g_chaseView.lens == 120 && g_chaseView.rate == 20,
              "values out of range are held to it");
        chase("garbage");
        CHECK(!g_chaseView.on, "not JSON: off");
    }
    // The rule worked out here on every drawn frame ("rule"): main.lua's own, from the car's place on each frame. The
    // mod's word brings the rule's numbers, a held look, and where its own swing is, to begin from.
    {
        int anew = 1;
        double modYaw = 0;  // the mod's own swing, from the nose (radians): where the rule begins
        const auto rule = [&](double look = 0, double v = 0, const char* more = "") {
            const double nose = noseYaw(d);
            char json[640];
            snprintf(json, sizeof(json), "{\"on\":1,\"yaw\":%.9g,\"dist\":5.5,\"height\":1.6,\"aim\":0.7,\"gx\":0,\"gy\":0,"
                     "\"fov\":62,\"rule\":1,\"swing\":0.9,\"lag\":5,\"ease\":8,\"dead\":0.13962634,\"din\":0.8,\"still\":0.7,"
                     "\"quiet\":0.04363323,\"turn\":0.13962634,\"dslide\":0.10471976,\"straight\":0.01745329,"
                     "\"doff\":0.01745329,\"far\":2.0943951,\"look\":%.9g,\"tvx\":%.9g,\"tvy\":%.9g,\"anew\":%d%s}",
                     nose + modYaw + look, look, v * std::cos(nose), v * std::sin(nose), anew, more);
            chase(json);
        };
        // where the view looks along, in the mod's measure, and how far that is round from behind the nose (degrees,
        // + = towards the car's right)
        const auto viewYaw = [&] {
            const Vec c = fromCar();
            return std::atan2(-c.y, -c.x);
        };
        const auto turned = [&] { return std::remainder(noseYaw(d) - viewYaw(), 6.283185307179586) * kRad; };
        const auto settle = [&](double v) {
            g_chaser = Chaser();
            modYaw = 0;
            for (int i = 0; i < 40; i++) rule(0, v), frame(v);
        };
        settle(20);
        CHECK(ours(noseYaw(d)) && looksAtCar(), "rule: straight on, behind the nose, 5.5 m back and 1.6 m up as ever");

        // a slow tight turn: the view trails the nose by the spring's lag (twice the turning speed over cam_lag), the
        // same on every frame whether the mod is run on it or not
        const Drive from = d;
        const uint64_t nowWas = g_testNow;
        std::vector<double> every, third;
        for (int pass = 0; pass < 2; pass++) {
            d = from, g_testNow = nowWas;
            settle(3);
            for (int i = 0; i < 300; i++) {
                if (pass == 0 || i % 3 == 0) rule(0, 3);
                frame(3, 0, 40);
                (pass == 0 ? every : third).push_back(turned());
            }
        }
        double apart = 0, jerk = 0;
        for (size_t i = 0; i < every.size(); i++) apart = std::max(apart, std::fabs(every[i] - third[i]));
        for (size_t i = 2; i < every.size(); i++)
            jerk = std::max(jerk, std::fabs(every[i] - 2 * every[i - 1] + every[i - 2]));
        // (twice the turning speed over cam_lag is 16 degrees; a third of a degree less at 60 frames a second, where
        // each frame sees the nose where it was at the frame's start)
        CHECK(std::fabs(every.back() + 15.67) < 0.2, "a slow tight turn: the view trails the nose by 16 degrees, as the mod's spring has it");
        CHECK(apart < 1e-3, "the same view on every frame with the mod run on one frame in three as on all of them");
        CHECK(jerk < 0.05, "and no step in it: its turning changes by under a twentieth of a degree from frame to frame");

        // the dead point: the car swivels a few degrees and back, the view rests
        settle(20);
        const double rest = viewYaw();
        double moved = 0;
        for (int i = 0; i < 120; i++) {
            rule(0, 20), frame(20, 0, i < 30 ? 10 : (i < 90 ? -10 : 10));  // 5 degrees right, 5 left of straight, back
            moved = std::max(moved, std::fabs(std::remainder(viewYaw() - rest, 6.283185307179586)) * kRad);
        }
        CHECK(moved < 0.01, "the car swivels 5 degrees each way: the view rests (the dead point)");

        // a slide of 30 degrees to the right, held: the view goes 27 of them (cam_swing 0.9), eased, never jumping
        settle(20);
        double was = 0, most = 0, early = 0;
        bool onward = true, good = true;
        for (int i = 0; i < 420; i++) {
            rule(0, 20), frame(20, 30, 0);
            const double t = turned();
            most = std::max(most, std::fabs(t - was));
            onward = onward && t >= was - 1e-3;
            was = t;
            if (i == 5) early = t;
            good = good && looksAtCar();
        }
        CHECK(std::fabs(was - 27) < 0.3, "a held slide of 30 degrees: the view is 27 degrees round towards where the car goes");
        CHECK(early < 1 && most < 1.0 && most > 0.1 && onward && good,
              "eased there: at rest for the first tenth of a second, never a degree a frame, never back");
        // the same slide at 30 and at 120 frames a second: the same view, a second in (while it turns at its fastest,
        // 40 degrees a second: within what a frame of 30 a second makes of that) and once it is there
        double at30 = 0, at120 = 0, end30 = 0, end120 = 0;
        for (int rate : {30, 120}) {
            settle(20);
            for (int i = 0; i < rate * 3; i++) {
                rule(0, 20);
                d.frame(20, 30, 0, 1.0 / rate), gameFollow(d), tick(), finalizeAt(kFollowCallA);
                if (i == rate - 1) (rate == 30 ? at30 : at120) = turned();
            }
            (rate == 30 ? end30 : end120) = turned();
        }
        CHECK(at30 > 8 && std::fabs(at30 - at120) < 2.5 && std::fabs(end30 - end120) < 0.3 && std::fabs(end120 - 27) < 1.5,
              "the same view at 30 and at 120 frames a second: a second into the slide, and at its end");
        // let go: back behind the nose
        for (int i = 0; i < 360; i++) rule(0, 20), frame(20);
        CHECK(std::fabs(turned()) < 0.2, "the slide over: behind the nose again");
        // backing up: the car goes the other way from its nose, and the view stays behind the nose
        settle(0);
        for (int i = 0; i < 180; i++) rule(0, 0), frame(8, 180, 0);
        CHECK(std::fabs(turned()) < 0.2, "backing up: no swing");
        // the player's look, on top
        settle(20);
        rule(3.14159265, 20);
        frame(20);
        CHECK(ours(noseYaw(d) + 3.14159265) && looksAtCar(), "a look behind: there at once");
        rule(0, 20);
        frame(20);
        CHECK(ours(noseYaw(d)), "and back at once");
        // His word (Dec 23, 3:35 AM): "make sure there is no more camera switches ... the reverse camera is still a
        // switch ... make sure they aren't switches, and it is using the new frame by frame method". With "looks"
        // (seconds) in the mod's word, a look is swung round the car on every drawn frame, and back.
        {
            const double kPi = 3.14159265358979;
            const char* quick = ",\"looks\":0.3";
            // how far the view has gone round the car since MARK (degrees, + = counter-clockwise), frame by frame
            double round = 0, before = 0, mostStep = 0, least = 0;
            bool good = true;
            const auto mark = [&] { round = mostStep = least = 0, good = true, before = viewYaw() - noseYaw(d); };
            const auto look = [&](double to, const char* more, int frames, double v = 20, double slide = 0) {
                for (int i = 0; i < frames; i++) {
                    rule(to, v, more), frame(v, slide);
                    const double now = viewYaw() - noseYaw(d), step = std::remainder(now - before, 2 * kPi) * kRad;
                    before = now, round += step;
                    mostStep = std::max(mostStep, std::fabs(step)), least = std::min(least, step);
                    good = good && looksAtCar();
                }
            };
            settle(20);
            mark();
            look(kPi, quick, 1);
            const double first = round;
            look(kPi, quick, 17);
            CHECK(first > 0.5 && first < 8 && round > 169 && round < 180 && mostStep < 18 && least > -1e-3 && good,
                  "a look behind is swung round the car: begun softly, under 18 degrees in any frame, never back, on the car "
                  "on every frame, and all but there in 0.3 s");
            look(kPi, quick, 60);
            CHECK(std::fabs(round - 180) < 0.02 && ours(noseYaw(d) + kPi) && looksAtCar(), "then exactly behind, and at rest there");
            mark();
            look(0, quick, 18);
            const double back = round;
            look(0, quick, 60);
            CHECK(back < -169 && mostStep < 18 && std::fabs(round + 180) < 0.02 && ours(noseYaw(d)) && good,
                  "let go: swung back the way it came, to exactly behind the nose");
            // to a side and on: the short way round each time
            mark();
            look(kPi / 2, quick, 80);
            const double side = round;
            look(kPi, quick, 80);
            const double behind = round;
            look(-kPi / 2, quick, 80);
            const double other = round;
            look(0, quick, 80);
            CHECK(std::fabs(side - 90) < 0.05 && std::fabs(behind - 180) < 0.05 && std::fabs(other - 270) < 0.05 &&
                  std::fabs(round - 360) < 0.05 && mostStep < 9 && good && ours(noseYaw(d)),
                  "to a side, on to behind, on to the other side, let go: a quarter turn each, the short way, never 9 degrees a frame");
            // one side straight to the other (the stick thrown across): back past the view behind the car
            mark();
            look(kPi / 2, quick, 80);
            look(-kPi / 2, quick, 80);
            const double across = round;
            look(0, quick, 80);
            CHECK(std::fabs(across + 90) < 0.05 && std::fabs(round) < 0.05, "from one side to the other: through the view behind the car");
            // let go of a tenth of a second in: it turns back from where it has got to
            mark();
            look(kPi, quick, 6);
            const double part = round;
            look(0, quick, 4);
            const double on = round;
            look(0, quick, 80);
            CHECK(part > 60 && part < 110 && on > part - 30 && on < part + 15 && mostStep < 18 && std::fabs(round) < 0.05 && good,
                  "let go of a tenth of a second in: no jump back, the view turns round from where it has got to");
            // pressed again as it comes back: on round to behind from there
            mark();
            look(kPi, quick, 80);
            look(0, quick, 6);
            look(kPi, quick, 80);
            CHECK(std::fabs(round - 180) < 0.05 && mostStep < 18, "pressed again on its way back: round to behind again from there");
            look(0, quick, 80);
            // the same swing at 30 and at 120 frames a second
            double at[2] = {0, 0};
            int n = 0;
            for (int rate : {30, 120}) {
                settle(20);
                for (int i = 0; i < rate / 5; i++) {
                    rule(kPi, 20, quick);
                    d.frame(20, 0, 0, 1.0 / rate), gameFollow(d), tick(), finalizeAt(kFollowCallA);
                }
                at[n++] = std::remainder(viewYaw() - noseYaw(d), 2 * kPi) * kRad;
            }
            CHECK(at[0] > 140 && at[0] < 155 && std::fabs(at[0] - at[1]) < 0.3, "the same swing at 30 and at 120 frames a second");
            // the reversing view's own pace
            settle(20);
            mark();
            look(kPi, ",\"looks\":0.5", 30);
            const double half = round;
            look(kPi, ",\"looks\":0.5", 90);
            CHECK(half > 169 && half < 180 && mostStep < 11 && std::fabs(round - 180) < 0.02 && good,
                  "at half a second (the view behind when backing up): all but there in half a second, under 11 degrees a frame");
            // His word (Jan 1, 2:41 PM): "the reverse camera is too aggressive of a switch. It needs to be smoother. And then
            // once you're done holding R3, it should instantly come back and recenter smoothly." With "soft" the pull itself
            // comes up bit by bit: nearly twice as long as the quick one above, and a quarter of its jerk.
            {
                const char* const there = ",\"looks\":0.9625,\"soft\":1";
                const char* const ahead = ",\"looks\":0.818,\"soft\":1";
                struct Turn { double most = 0, change = 0, first = 0, at[4] = {0, 0, 0, 0}; };
                const auto turn = [&](double to, const char* more, int frames) {  // how evenly it goes, degrees a second
                    Turn t;
                    double rate = 0, was = round;
                    for (int i = 0; i < frames; i++) {
                        look(to, more, 1);
                        const double now = std::fabs(round - was) * 60;
                        t.most = std::max(t.most, now), t.change = std::max(t.change, std::fabs(now - rate));
                        if (!i) t.first = now;
                        if (i == 11) t.at[0] = round;
                        if (i == 29) t.at[1] = round;
                        if (i == 57) t.at[2] = round;
                        rate = now, was = round;
                    }
                    return t;
                };
                settle(20), mark();
                const Turn in = turn(kPi, there, 150);
                CHECK(in.most < 340 && in.change < 45 && in.first < 45 && in.at[0] > 10 && in.at[0] < 30 && in.at[1] > 95 && in.at[1] < 125 && in.at[2] > 168 &&
                          least > -1e-3 && good && std::fabs(round - 180) < 0.02 && ours(noseYaw(d) + kPi),
                      words("soft, the look behind takes hold bit by bit: %.0f degrees a second at the most, changing by %.0f a frame, and exactly behind", in.most, in.change));
                mark();
                const Turn out = turn(0, ahead, 150);
                CHECK(out.most < 400 && out.change < 60 && out.at[0] < -12 && out.at[1] < -115 && out.at[2] < -172 && std::fabs(round + 180) < 0.02 && ours(noseYaw(d)) && good,
                      words("let go of: back from that very frame on, %.0f degrees a second at the most, changing by %.0f a frame, and exactly ahead", out.most, out.change));
                // the quick one, for the difference
                settle(20), mark();
                const Turn was = turn(kPi, ",\"looks\":0.5", 150);
                CHECK(was.most > 1.7 * in.most && was.change > 3 * in.change, words("(before: %.0f, changing by %.0f)", was.most, was.change));
                look(0, quick, 120);
                // let go of at any time on the way: it turns about without a jerk, and never goes past the middle
                double past = 0, most = 0, change = 0, on = 0;
                int about = 0;
                for (int held = 1; held <= 70; held += 3) {
                    settle(20), mark();
                    turn(kPi, there, held);
                    double top = round;  // (how far it still goes on round, and for how long)
                    for (int i = 0; i < 130; i++) {
                        const double from = round;
                        const Turn t = turn(0, ahead, 1);
                        if (round > top) on = std::max(on, round - from), about = std::max(about, i + 1), top = round;
                        most = std::max(most, t.most);
                    }
                    past = std::min(past, round);
                    change = std::max(change, top);
                }
                CHECK(past > -0.05 && most < 400 && change < 180 && std::fabs(round) < 0.05 && good && ours(noseYaw(d)),
                      words("let go of on the way there: it turns about and is ahead again, never past it (%.0f degrees a second at the most)", most));
                CHECK(about <= 12, words("and is on its way back within a fifth of a second (%.0f frames at 60 a second)", about));
                // "soft" and no time for it: there at once, as ever
                settle(20);
                rule(kPi, 20, ",\"soft\":1"), frame(20);
                CHECK(ours(noseYaw(d) + kPi), "soft, and no time for it: there at once");
                rule(0, 20), frame(20);
            }
            // which way round: on round the side the view already leans to (in a slide), else counter-clockwise
            double way[2] = {0, 0};
            n = 0;
            for (double slide : {30.0, -30.0}) {
                settle(20);
                for (int i = 0; i < 300; i++) rule(0, 20), frame(20, slide, 0);
                mark();
                look(kPi, quick, 5, 20, slide);
                way[n++] = round;
            }
            CHECK(way[0] < -20 && way[1] > 20, "in a slide the look goes on round the side the view leans to");
            // The mod stands aside (the phone, the game's wheel) or falls silent with the view behind: the look swings
            // back first, then the view is eased to the game's own. Never a cut, and it doesn't stay behind.
            for (int silent = 0; silent < 2; silent++) {
                settle(20);
                look(kPi, quick, 80);
                mark();
                if (!silent) chase("{\"on\":0}");
                bool whole = true;
                for (int i = 0; i < 150; i++) {
                    frame(20);
                    const double now = viewYaw() - noseYaw(d), step = std::remainder(now - before, 2 * kPi) * kRad;
                    before = now, mostStep = std::max(mostStep, std::fabs(step));
                    whole = whole && sound(followPose());
                }
                d.frame(20, 0, 0), gameFollow(d);
                const Pose game = followPose();
                tick();
                finalizeAt(kFollowCallA);
                CHECK(mostStep < 18 && whole && same(game, followPose()),
                      silent ? "the mod silent with the view behind: swung back, then the game's own camera, no cut"
                             : "switched off with the view behind: swung back, then the game's own camera, no cut");
            }
            // a look held as the camera comes, the game's own view behind the car: the view comes first (a third of
            // a second), then the look is swung round from there
            g_chaser = Chaser();
            for (int i = 0; i < 40; i++) frame(20);
            mark();
            look(kPi, quick, 20);
            const double start = round;
            look(kPi, quick, 100);
            CHECK(std::fabs(start) < 1 && mostStep < 18 && ours(noseYaw(d) + kPi) && looksAtCar(),
                  "a look held as the camera comes: no cut to it, swung round once the view is whole");
            look(0, quick, 80);
            // the game's own view looks behind as well (its own look behind): ours comes looking that way, no swing
            const auto gameBehind = [&](bool word) {
                if (word) rule(kPi, 20, quick);
                d.frame(20, 0, 0), gameFollow(d, 6.5, 1.9, 180), tick(), finalizeAt(kFollowCallA);
            };
            for (int i = 0; i < 40; i++) frame(20);  // (the mod's word of before has gone stale)
            g_chaser = Chaser();
            for (int i = 0; i < 10; i++) gameBehind(false);
            double jump = 0;
            for (int i = 0; i < 60; i++) {
                const Vec was = fromCar();
                gameBehind(true);
                const Vec now = fromCar(), moved = now + was * -1.f;
                jump = std::max(jump, double(std::sqrt(dot(moved, moved))));
            }
            CHECK(jump < 0.2 && ours(noseYaw(d) + kPi) && looksAtCar(),
                  "the game's own view behind as well: ours comes looking that way, eased from it, no swing");
            for (int i = 0; i < 40; i++) rule(0, 20, quick), frame(20);
            CHECK(has(g_helloJson, "\"looks\":true"), "the hello says the plugin swings the looks");
            chase("{\"on\":1,\"yaw\":0,\"rule\":1,\"looks\":99}");
            CHECK(g_chaseView.looks == 3, "a swing of 99 seconds is held to 3");
            chase("{\"on\":1,\"yaw\":0,\"rule\":1,\"looks\":-1}");
            CHECK(g_chaseView.looks == 0, "and one under nothing is none");
        }
        // over to the wheelie camera's place, the mod run on two frames of three: lower, further off and to the side.
        // How uneven the camera's way is: the most its step changes from one frame to the next, millimetres
        {
            const auto over = [&](bool glides) {
                settle(10);
                Vec c0 = fromCar(), step0{};
                double worst = 0, t = 0, height = 1.6, dist = 5.5;
                for (int i = 0; i < 210; i++, t += 1.0 / 60) {
                    if (i % 3 != 1) {  // (as it was: the mod works the way over out, on its own frames)
                        const double u = std::min(t / 0.9, 1.0), e = glides ? 1 : u * u * (3 - 2 * u);
                        height = 1.6 - 1.1 * e, dist = 5.5 + 0.5 * e;
                        char json[640];
                        const double nose = noseYaw(d), look = 30 / kRad;
                        snprintf(json, sizeof(json), "{\"on\":1,\"yaw\":%.9g,\"dist\":%.6g,\"height\":%.6g,\"aim\":0.7,"
                                 "\"fov\":62,\"rule\":1,\"look\":%.9g,\"looks\":%g%s,\"tvx\":%.9g,\"tvy\":%.9g,\"anew\":%d}",
                                 nose + look, dist, height, look, glides ? 1.3 : 0.9, glides ? ",\"glide\":1.3" : "",
                                 10 * std::cos(nose), 10 * std::sin(nose), anew);
                        chase(json);
                    }
                    frame(10);
                    const Vec c = fromCar(), step = c + c0 * -1.f, change = step + step0 * -1.f;
                    if (i > 1) worst = std::max(worst, 1000 * double(std::sqrt(dot(change, change))));
                    c0 = c, step0 = step;
                }
                return worst;
            };
            const double before = over(false), after = over(true);
            printf("     over to the wheelie camera, unevenness: %.1f mm a frame in the mod's steps, %.1f glided\n", before, after);
            CHECK(after < before / 3 && after < 12, "the wheelie camera's place is glided to: no steps on the way");
            CHECK(ours(noseYaw(d) + 30 / kRad, 6.0, 0.5) && looksAtCar(), "and there: 6 m off, half a metre up, 30 degrees round");
            CHECK(has(g_helloJson, "\"glides\":true"), "the hello says the plugin does that");
            settle(20);
            CHECK(ours(noseYaw(d)), "with no glide asked for a place is there at once, as ever");
        }
        // the game paused: its clock stands, the view stays
        for (int i = 0; i < 120; i++) rule(0, 20), frame(20, 30, 0);
        const double held = turned();
        for (int i = 0; i < 30; i++) rule(0, 20), gameFollow(d), tick(), finalizeAt(kFollowCallA);
        CHECK(held > 3 && std::fabs(turned() - held) < 1e-3, "paused in a slide: the view as it was");
        // it begins where the mod's own swing is
        g_chaser = Chaser();
        modYaw = 20 / kRad;
        rule(0, 20), frame(20);
        CHECK(std::fabs(std::remainder(g_chaser.rule.yaw() - (noseYaw(d) + modYaw), 6.283185307179586)) < 1e-4,
              "the first frame: the rule begins where the mod's own swing is");
        // the mod began its swing anew (the car put back on the road): at once behind where the mod has it
        modYaw = 0;
        for (int i = 0; i < 240; i++) rule(0, 20), frame(20, 30, 0);
        CHECK(turned() > 20, "(swung into a slide)");
        anew++;
        rule(0, 20), frame(20);
        CHECK(ours(noseYaw(d)), "the mod's swing begun anew: the view is where the mod has it, at once");
        // the mod silent while the view is eased back to the game's camera: the rule goes on by itself
        for (int i = 0; i < 12; i++) frame(20, 30, 0);
        CHECK(g_chaser.rule.begun() && std::isfinite(g_chaser.rule.yaw()), "(the mod silent for a fifth of a second: the rule goes on)");
        // not asked for: the mod's own yaw, as the first one camera had it
        chaseYaw(noseYaw(d) + 40 / kRad);
        frame(20);
        CHECK(ours(noseYaw(d) + 40 / kRad) && !g_chaser.rule.begun(), "no \"rule\" in the mod's word: the mod's own yaw");
        chase("{\"on\":1,\"yaw\":0,\"rule\":1,\"lag\":999,\"swing\":7,\"dead\":-1,\"din\":0,\"far\":9,\"tvx\":1e9,\"anew\":-5}");
        CHECK(g_chaseView.rule && g_chaseView.set.lag == 40 && g_chaseView.set.swing == 1.5f && g_chaseView.set.dead == 0 &&
              g_chaseView.set.deadIn == 0.05f && std::fabs(g_chaseView.set.farthest - 3.1416f) < 1e-6f && g_chaseView.tvx == 200 &&
              g_chaseView.anew == 0, "its values out of range are held to it");
        // a word with "part" changes what moves and nothing else
        chase("{\"on\":1,\"yaw\":0.5,\"rule\":1,\"dist\":7,\"height\":2,\"fov\":70,\"looks\":0.3,\"lag\":6}");
        chase("{\"on\":1,\"part\":1,\"yaw\":0.25,\"rate\":1,\"look\":0.1,\"anew\":3,\"gx\":0,\"gy\":0,\"tvx\":4,\"tvy\":5}");
        CHECK(g_chaseView.on && g_chaseView.rule && g_chaseView.dist == 7 && g_chaseView.height == 2 &&
              g_chaseView.lens == 70 && g_chaseView.looks == 0.3f && g_chaseView.set.lag == 6 &&
              g_chaseView.yaw == 0.25f && g_chaseView.rate == 1 && g_chaseView.look == 0.1f && g_chaseView.anew == 3 &&
              g_chaseView.tvx == 4 && g_chaseView.tvy == 5, "a word with part: what moves is new, the rest is kept");
        chase("{\"on\":1,\"part\":1,\"yaw\":nan}");
        CHECK(!g_chaseView.on, "a part whose yaw is no number: off for that word");
        chase("{\"on\":1,\"part\":1,\"yaw\":0.5}");
        CHECK(g_chaseView.on && g_chaseView.yaw == 0.5f && g_chaseView.dist == 7, "and on again with the next");
        chase("{\"on\":0}");
        chase("{\"on\":1,\"part\":1,\"yaw\":0.25}");
        CHECK(!g_chaseView.on, "part of a word with no whole one before it: left alone");
        chase("{\"on\":1,\"yaw\":0,\"rule\":1}");
        const chasefx::Settings built;
        CHECK(g_chaseView.set.swing == built.swing && g_chaseView.set.lag == built.lag && g_chaseView.set.dead == built.dead &&
              g_chaseView.set.farthest == built.farthest, "and the ones not said are main.lua's as built");
        CHECK(has(g_helloJson, "\"rule\":true"), "the hello says the plugin can");
    }
    // the look by itself (chasefx.h)
    {
        chasefx::Look l;
        const float dt = 1 / 60.f, pi = chasefx::kPi;
        CHECK(l.at() == 0 && l.step(pi, 0, dt) == chasefx::wrap(pi) && l.step(0.5f, 0.01f, dt) == 0.5f,
              "no time for the swing (0, or under a fiftieth of a second): there at once");
        l.set(0);
        const float one = l.step(pi, 0.3f, dt);
        CHECK(one > 0.01f && one < 0.15f && l.step(pi, 0.3f, 0) == one && l.step(pi, 0.3f, 5) == one && l.step(pi, 0.3f, NAN) == one,
              "a frame of no length, of five seconds or of no number: the look as it was");
        CHECK(std::isfinite(l.step(NAN, 0.3f, dt)) && std::isfinite(l.step(pi, NAN, dt)), "no number for the look or its time: still a number");
        // straight on with no lean: counter-clockwise; with a lean the other way: clockwise
        l.set(0);
        const float ccw = l.step(pi, 0.3f, dt, 0);
        l.set(0);
        const float cw = l.step(pi, 0.3f, dt, -0.2f);
        CHECK(ccw > 0 && cw < 0 && std::fabs(ccw + cw) < 1e-6f, "straight across with nothing else to go by: by the lean");
        // a second of a quarter-second swing at 240 frames a second: never past the look, and there in the end
        l.set(0);
        bool within = true;
        for (int i = 0; i < 240; i++) within = within && l.step(pi / 2, 0.25f, 1 / 240.f) <= pi / 2 + 1e-5f;
        CHECK(within && l.at() == pi / 2, "from rest it never swings past the look, and ends exactly on it");
        // the soft one (the look behind): the same, and as far at any number of frames a second; its turning sets off from
        // nothing, and so does how that changes
        {
            bool never = true, ends = true, alike = true, gentle = true;
            for (const float seconds : {0.05f, 0.3f, 0.5f, 0.9625f, 1.6f, 3.f}) {
                float half[3] = {};
                int n = 0;
                for (const int fps : {24, 60, 240}) {
                    l.set(0);
                    const float d = 1 / float(fps);
                    float was = 0, rate = 0, most = 0;
                    const int frames = int(std::lround(seconds * float(fps) * 4));
                    for (int i = 0; i < std::max(frames, 24); i++) {
                        const float at = l.step(2.5f, seconds, d, 0, true), now = (at - was) / d;
                        never = never && at <= 2.5f + 1e-5f && at >= was - 1e-5f;
                        if (at < 2.499f) most = std::max(most, std::fabs(now - rate));  // (the last thousandth is no matter)
                        was = at, rate = now;
                        if (std::fabs(float(i + 1) * d - seconds / 2) < 1e-4f) half[n] = at;
                    }
                    ends = ends && l.at() == 2.5f;
                    // (its pace goes up to 1.7 times the way over the time; a frame's share of that, and no more)
                    gentle = gentle && (fps != 240 || seconds < 0.3f || most < 2.5f * 30 / (seconds * seconds) * d);
                    n++;
                }
                if (seconds == 0.5f || seconds == 3.f) alike = alike && std::fabs(half[0] - half[1]) < 2e-3f && std::fabs(half[2] - half[1]) < 2e-3f && half[1] > 1;
            }
            CHECK(never && ends, "soft: from rest it never goes back nor past the look, at any pace and any number of frames a second, and ends exactly on it");
            CHECK(alike, "and is as far after the same time at 24, 60 and 240 frames a second");
            CHECK(gentle, "its turning never changes at a stroke");
            l.set(0);
            const float longOne = l.step(2.5f, 0.5f, 0.25f, 0, true);
            CHECK(longOne > 0.8f && longOne < 2.5f && l.step(2.5f, 0.5f, 0, 0, true) == longOne && l.step(2.5f, 0.5f, 7, 0, true) == longOne,
                  "one long frame: on the way, not past it; one of no length or of seven seconds: as it was");
            // from the quick one into the soft one and back in the middle of a swing: no jump
            l.set(0);
            float was = 0, rate = 0, jerk = 0;
            for (int i = 0; i < 200; i++) {
                const float at = l.step(2.5f, 0.6f, dt, 0, i / 7 % 2), now = (at - was) / dt;
                if (i) jerk = std::max(jerk, std::fabs(now - rate));
                never = never && at <= 2.7f, was = at, rate = now;
            }
            CHECK(never && jerk < 4 && l.at() == 2.5f, words("soft and not in turns, seven frames each: its pace never changes by more than %.1f radians a second a frame", double(jerk)));
        }
        // one long frame (a quarter of a second) can't overshoot either
        l.set(0);
        const float lump = l.step(pi / 2, 0.3f, 0.25f);
        CHECK(lump > 1.2f && lump <= pi / 2, "one long frame: most of the way, not past it");
        // round and round: the look stays within half a turn each way
        l.set(0);
        bool held = true;
        const float asks[] = {pi / 2, pi, -pi / 2, 0, -pi / 2, -pi, pi / 2, pi, 0};
        for (float to : asks)
            for (int i = 0; i < 90; i++) held = held && std::fabs(l.step(to, 0.3f, dt)) <= pi + 2e-3f;
        CHECK(held && l.at() == 0, "looks round and round: the angle stays within half a turn, and ends on none");
    }
    // the rule by itself (chasefx.h): the car's travel
    {
        const chasefx::Settings set;
        const float dt = 1 / 30.f;
        // begun with no travel known, the car already at 250 km/h: the swing is there within a few frames
        chasefx::Rule r;
        r.start(0);
        float yaw = 0;
        for (int i = 0; i < 90; i++) yaw = r.step(0, 70 * dt * std::cos(0.5f), 70 * dt * std::sin(0.5f), dt, set);
        CHECK(std::fabs(yaw - 0.45f) < 0.01f, "begun at 250 km/h with no travel known: the view swings into the slide all the same");
        // the travel known as none (a respawn), the car rolling fast: the same
        r.start(0, true, 0, 0);
        for (int i = 0; i < 90; i++) yaw = r.step(0, 70 * dt * std::cos(0.5f), 70 * dt * std::sin(0.5f), dt, set);
        CHECK(std::fabs(yaw - 0.45f) < 0.01f, "nor does a travel of nothing at 250 km/h keep the swing away");
        // one frame's jump (the car put somewhere else: further than a quarter of a second's travel, as main.lua has
        // it) is no travel: the view stays
        bool still = true;
        for (float jump : {6.4f, 30.f, 500.f}) {
            r.start(0, true, 20, 0);
            for (int i = 0; i < 60; i++) yaw = r.step(0, 20 * dt, 0, dt, set);
            still = still && std::fabs(yaw) < 1e-4f;
            yaw = r.step(0, 20 * dt, jump, dt, set);
            for (int i = 0; i < 30; i++) yaw = r.step(0, 20 * dt, 0, dt, set), still = still && std::fabs(yaw) < 1e-4f;
        }
        CHECK(still, "the car put 6, 30 or 500 m aside in one frame: nothing swings");
        // a frame of no length, or of nonsense: the view as it was
        const float was = r.yaw();
        CHECK(r.step(0.3f, 1, 1, 0, set) == was && r.step(NAN, 1, 1, dt, set) == was && r.step(0.3f, 1, 1, 5, set) == was &&
              std::isfinite(r.step(0, NAN, 0, dt, set)), "a frame of no length, or with no number in it, changes nothing");
    }
    // His report (Dec 23, 2:49 AM): "with the frame by frame chase cam, I lose about 20 FPS". ViceHook's guarded read
    // asks Windows about the pages on every call; six of them on every frame were the loss. A place that reads asks
    // once, then reads what is there.
    {
        static uint8_t pages[3 * 4096];
        uint64_t cell = 0x1122334455667788ull, got = 0;
        Peek k;
        g_asks = 0;
        CHECK(peek(k, &cell, &got, 8) && got == cell && g_asks == 1, "the first read at a place asks ViceHook");
        cell = 7;
        bool read = true;
        for (int i = 0; i < 100; i++) g_testNow += 16, read = read && peek(k, &cell, &got, 8);
        CHECK(read && got == 7 && g_asks == 1, "the next ones, 1.6 s of frames, read what is there now and ask nothing");
        g_testNow += kPeekMs + 8 * kPeekApart;
        CHECK(peek(k, &cell, &got, 8) && g_asks == 2, "asked again once two seconds or so have gone");
        CHECK(peek(k, &cell, &got, 8) && g_asks == 2, "and then not again");
        memset(pages, 0x5A, sizeof(pages));
        CHECK(peek(k, pages + 100, &got, 8) && g_asks == 3 && got == 0x5A5A5A5A5A5A5A5Aull, "the block on another page: asked");
        CHECK(peek(k, pages + 200, &got, 8) && g_asks == 3, "elsewhere on the same page: not asked");
        const size_t edge = 4096 - (reinterpret_cast<uintptr_t>(pages) & 4095);  // the first byte of the buffer's next page
        CHECK(peek(k, pages + edge - 4, &got, 8) && g_asks == 4, "a block that ends on the next page: asked");
        CHECK(peek(k, pages + edge - 2, &got, 8) && g_asks == 4, "(the same two pages: not asked)");
        CHECK(peek(k, pages + edge, &got, 8) && g_asks == 5, "(the second of them alone: asked)");
        g_refuseRead = true;
        g_testNow += kPeekMs + 8 * kPeekApart;
        got = 1;
        CHECK(!peek(k, pages + edge, &got, 8) && got == 1 && g_asks == 6, "memory that has gone: found when asked again, nothing read");
        g_refuseRead = false;
        CHECK(peek(k, pages + edge, &got, 8) && g_asks == 7 && peek(k, pages + edge, &got, 8) && g_asks == 7,
              "and what was known about the place is forgotten: asked anew, once");
        CHECK(!peek(k, nullptr, &got, 8) && !peek(k, reinterpret_cast<void*>(0x4000), &got, 8) && !peek(k, &cell, &got, 0) &&
              !peek(k, reinterpret_cast<void*>(~uintptr_t(3)), &got, 8) && g_asks == 7,
              "no address, a small one, no length, or one past the end of memory: no, and nothing read");

        // Windows' quick question about the pages says yes: read, and ViceHook isn't asked at all
        pPages = fakePages;
        {
            Peek q;
            g_quick = QUICK_YES, g_quickCalls = 0, g_asks = 0;
            cell = 9, read = true;
            for (int i = 0; i < 100; i++) g_testNow += 16, read = read && peek(q, &cell, &got, 8);
            CHECK(read && got == 9 && g_asks == 0 && g_quickCalls == 100 && g_quickPages == 1,
                  "Windows says the page is there: read on each of 100 frames, its one page asked about, ViceHook never");
            CHECK(peek(q, pages + edge - 4, &got, 8) && g_quickPages == 2 && g_asks == 0, "a block over two pages: both asked about");
            g_quickBad = 1;
            CHECK(peek(q, pages + edge - 4, &got, 8) && g_asks == 1, "the second of them not there for Windows: ViceHook is asked");
            g_quickBad = -1;
            bool longWay = true;
            for (Quick how : {QUICK_LARGE, QUICK_AWAY, QUICK_NOACCESS, QUICK_GUARD, QUICK_BAD, QUICK_FAILS}) {
                Peek z;
                g_quick = how, g_asks = 0;
                longWay = longWay && peek(z, &cell, &got, 8) && g_asks == 1 && peek(z, &cell, &got, 8) && g_asks == 1;
            }
            CHECK(longWay, "a large page, a page not touched, no access, a guard page, a bad page, the question failing: "
                           "ViceHook is asked, once, and its yes stands");
            Peek z;
            g_quick = QUICK_AWAY, g_refuseRead = true, got = 3;
            CHECK(!peek(z, &cell, &got, 8) && got == 3, "neither says yes: nothing is read");
            g_refuseRead = false, g_quick = QUICK_YES;
        }
        pPages = nullptr;

        // the camera's own frames, the long way (a Windows without the quick question)
        int placed = 0, askedIn = 0;  // frames the camera placed, and frames with a guarded read in them
        const auto drive = [&](int frames) {
            for (int i = 0; i < frames; i++) {
                const int before = g_asks;
                chaseYaw(noseYaw(d)), frame(10);
                placed += g_chaseWroteAt.load() == g_testNow, askedIn += g_asks > before;
            }
        };
        drive(40);
        placed = 0, g_asks = 0;
        drive(60);
        CHECK(placed == 60, "(the camera places every frame)");
        CHECK(g_asks == 0, "a second of the camera's frames: the game's memory isn't asked about once");
        g_asks = 0;
        drive(600);  // 9.6 s
        CHECK(g_asks >= 15 && g_asks <= 30, "ten seconds of them: each of its five places asks every two seconds or so");
        // the same frames by the guarded read alone would have asked six times on each
        // the script thread holds (the pause menu, the map): nobody says that the car is still there
        drive(2);
        g_asks = 0;
        g_testNow += kVouchMs + 1;
        int asked = 0;
        for (int i = 0; i < 8; i++) {
            const int before = g_asks;
            d.frame(10, 0, 0), gameFollow(d), finalizeAt(kFollowCallA);
            asked += g_asks > before;
        }
        CHECK(asked == 8, "the script thread silent: the car is asked about on every frame of the camera, as before");
        drive(3);
        askedIn = 0;
        drive(30);
        CHECK(askedIn <= 5, "it runs again: read as it is again (at most each place's own asking in half a second)");

        // and the quick way, as on his PC: ViceHook isn't asked on any frame, whatever the script thread does
        pPages = fakePages;
        g_testNow += 2 * kPeekMs + 16 * kPeekApart;  // (the long way's answers have run out)
        drive(5);
        g_asks = 0, g_quickCalls = 0, placed = 0;
        drive(600);
        CHECK(placed == 600 && g_asks == 0, "ten seconds of the camera's frames with Windows' quick answer: ViceHook not asked once");
        CHECK(g_quickCalls >= 600 * 3 && g_quickCalls <= 600 * 7, "(a few quick questions a frame: the camera's three places, the script's two)");
        g_testNow += kVouchMs + 1;
        for (int i = 0; i < 8; i++) d.frame(10, 0, 0), gameFollow(d), finalizeAt(kFollowCallA);
        CHECK(g_asks == 0, "the script thread silent: the car's page is asked of Windows on every frame all the same");
        g_quick = QUICK_LARGE;  // the game's memory on large pages: the long way, and its answers stand
        drive(40);
        g_asks = 0;
        drive(60);
        CHECK(g_asks == 0, "large pages: asked of ViceHook once at each place, then a second of frames without it");
        g_quick = QUICK_YES;
        drive(3);
    }
    // nobody asks any more: the game's code is its own again a second later, for whoever else wants it
    {
        chaseYaw(noseYaw(d)), frame(10);
        CHECK(g_chaseIn && !untouched(), "(in)");
        uint8_t* const thunk = g_follow[0].thunk;
        for (int i = 0; i < 80; i++) frame(10);
        CHECK(!g_chaseIn && untouched(), "a second after the last word the game's code is as it was");
        chaseYaw(noseYaw(d)), frame(10);
        CHECK(g_chaseIn && g_follow[0].thunk == thunk, "asked again: in again, through the same thunk");
    }
    // ViceDriftCam's camera comes on: out at once, and kept out for half a second
    {
        onDriftCam("vicedriftcam:neck", "{\"in\":0,\"look\":0}", nullptr);
        CHECK(g_chaseIn, "its in-car view off: nothing to make way for");
        onDriftCam("vicedriftcam:chase", "{\"on\":1,\"yaw\":0}", nullptr);
        CHECK(!g_chaseIn && untouched(), "its drift camera: the game's code is as it was before any other plugin's frame");
        for (int i = 0; i < 25; i++) chaseYaw(noseYaw(d)), frame(10);
        CHECK(!g_chaseIn && untouched(), "asked for all the same: not for half a second");
        for (int i = 0; i < 10; i++) chaseYaw(noseYaw(d)), frame(10);
        CHECK(g_chaseIn, "then in again");
        for (int i = 0; i < 80; i++) frame(10);
    }
    // ViceDriftCam was first: ours over its, and its back after
    {
        static uint8_t itsCode[16];
        const auto thunkOf = [](uint8_t* at, size_t op, const uint8_t* code, size_t n) {
            uint8_t* t = codeNear(at, code, n);
            const int32_t rel = int32_t(t - (at + 5));
            at[0] = uint8_t(op), memcpy(at + 1, &rel, 4);
        };
        uint8_t code[192];
        thunkOf(a, 0xE8, code, cameraThunk(code, g_image + kFinalize, itsCode));
        thunkOf(b, 0xE8, code, cameraThunk(code, g_image + kFinalize, itsCode));
        thunkOf(lens, 0xE9, code, lensThunk(code, lens + 5, itsCode));
        uint8_t itsA[5], itsB[5], itsL[5];
        memcpy(itsA, a, 5), memcpy(itsB, b, 5), memcpy(itsL, lens, 5);
        const auto its = [&] { return !memcmp(itsA, a, 5) && !memcmp(itsB, b, 5) && !memcmp(itsL, lens, 5); };
        CHECK(has(fresh(), "another mod") && its(), "the same code of a mod that isn't ViceDriftCam: left alone");
        g_testPlugin = L"ViceDriftCam.asi", g_testCode = itsCode;
        CHECK(fresh() == nullptr && g_chaseIn && g_lensIn && memcmp(itsA, a, 5) != 0, "ViceDriftCam's: ours go over them");
        d.frame(0, 0, 0), gameFollow(d);
        finalizeAt(kFollowCallA);
        CHECK(passedOnAt(kFollowCallA), "and lead straight on to the game's function, its code not run");
        for (int i = 0; i < 40; i++) chaseYaw(noseYaw(d)), frame(10);
        CHECK(ours(noseYaw(d)), "the wheelie camera is placed");
        CHECK(lensOf(50) > 60, "with its lens");
        unhookChase();
        CHECK(its(), "its calls are back after");
        CHECK(fresh() == nullptr && g_chaseIn, "(in again)");
        g_testCode = nullptr;  // (unloaded meanwhile)
        unhookChase();
        CHECK(untouched(), "it has gone meanwhile: the game's own come back, not a way into code that isn't there");
        g_testPlugin = nullptr;
        chaseYaw(noseYaw(d)), g_chaseWhy = nullptr, frame(10);
    }
    // a wall in the camera's way
    {
        pRaycast = fakeRaycast, pInit = fakeInit, pPush = fakePush, pCall = fakeCall;
        sayHello();
        CHECK(has(g_helloJson, "\"walls\":true"), "the plugin says that it looks for walls");
        d = Drive{};  // (at 5, 5)
        const auto stand = [&](int frames, const char* more) {
            for (int i = 0; i < frames; i++) chaseYaw(noseYaw(d), 0, more), frame(0);
        };
        const char* const kWalls = ",\"walls\":1,\"top\":0.9";
        g_solids.clear(), g_rays = 0;
        stand(200, "");
        const Pose open = followPose();
        CHECK(g_rays == 0, "not asked for: no ray");
        stand(200, kWalls);
        CHECK(g_rays > 0 && same(open, followPose()), "asked for with nothing in the way: the same view to the last bit");
        g_solids.push_back({{-50, -60, -5}, {50, 2, 60}, {}, true});
        stand(120, kWalls);
        CHECK(std::fabs(fromCar().y + 2.65f) < 0.03f, "a wall 3 m behind the car: the camera is in front of it");
        g_solids.clear();
        stand(240, kWalls);
        CHECK(same(open, followPose()), "the wall gone: out again, to the last bit");
        g_solids.push_back({{4.9f, 1.9f, -5}, {5.1f, 2, 60}, {}, true});
        stand(200, kWalls);
        CHECK(same(open, followPose()), "a lamp post doesn't move it");
        g_solids.clear(), g_solids.push_back({{-50, -60, -5}, {50, 2, 60}, {}, true});
        stand(120, kWalls);
        g_logged[0] = 0;
        for (int i = 0; i < 80; i++) g_testNow += 16, chaseTick(car, true, g_testNow);
        CHECK(untouched() && has(g_logged, "the wheelie camera and the world"), "as it goes the log says what was in its way");
        g_solids.clear();
        d.ms += 1300;
        stand(1, kWalls);
        CHECK(g_chaser.fit.whole(), "the next launch begins with nothing in the way");
        g_rayAnswer = -1;
        stand(100, kWalls);
        CHECK(g_chaser.fit.whole(), "a game that runs no rays: the camera stays at its place");
        g_rayAnswer = 1, pRaycast = nullptr;
        sayHello();
        CHECK(has(g_helloJson, "\"walls\":false"), "an older ViceHook: the plugin says it can't");
        stand(100, kWalls);
        CHECK(g_chaser.fit.whole(), "and the camera works as it did");
    }
    // a reload: everything as the game had it
    onUnload();
    CHECK(untouched() && !g_chaseIn && !g_lensIn && g_chaseCar.load() == nullptr, "unload: both calls and the lens as the game has them");
    finalizeAt(kFollowCallA);
    CHECK(passedOnAt(kFollowCallA) && lensOf(50) == 50, "and they go straight to the game's own code");
    CHECK(fresh() == nullptr && g_chaseIn, "hooked again after a reload");
    const int32_t later = 0x4321;
    memcpy(a + 1, &later, 4);  // another mod took one after us
    unhookChase();
    CHECK(memcmp(a + 1, &later, 4) == 0 && memcmp(cleanB, b - 3, 16) == 0 && memcmp(cleanL, lens - 3, 16) == 0,
          "someone else's call is left as it is, ours are put back");
    unhookChase();
    CHECK(true, "a second unhook is harmless");
}

// ---- the pause menu and the map: their buttons held back until the mod's picture is off the screen

int main() {
    CHECK(!DllMain(nullptr, DLL_PROCESS_ATTACH, nullptr), "before ViceHook.dll is there: refused, so that ViceHook loads it");
    CHECK(DllMain(nullptr, DLL_PROCESS_DETACH, nullptr), "and let go of right after, as Windows does then: nothing to undo");
    g_image = static_cast<uint8_t*>(mmap(nullptr, kImageSize, PROT_READ | PROT_WRITE | PROT_EXEC,
                                         MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0));
    if (g_image == MAP_FAILED) return printf("FAIL no memory for the stand-in game image\n"), 1;
    absJump(g_image + kGuidToVehicle, reinterpret_cast<void*>(&guidToVehicle));
    pMemRead = fakeMemRead, pGameBase = fakeGameBase;
    pGameVersion = fakeGameVersion, pGameBuildName = fakeBuildName, pEmit = fakeEmit, pLog = fakeLog;
    const uint64_t vtable = reinterpret_cast<uint64_t>(g_image + kViewStateVtable);
    memcpy(g_view, &vtable, 8);
    for (size_t i = 0; i < sizeof(g_regs); i++) reinterpret_cast<uint8_t*>(&g_regs)[i] = uint8_t(i * 37 + 11);
    chaseTests();
    printf("%s: %d failed\n", g_failed ? "FAIL" : "PASS", g_failed);
    return g_failed ? 1 : 0;
}
