// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Braden Bowdish
// Fallout 3 on Recomp-Framework (win32). Settings for the runtime, then the game.
#include <stdio.h>
#include <time.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>
#include <limits.h>
#include <sys/stat.h>
#include <libgen.h>
#include <mach-o/dyld.h>
#include "rt32.h"
#include "cpu32.h"

void rt_init(const char *image_path);
void mtlr_init(void);   // Direct3D 9 on Metal: the guest window becomes one MTLBuffer (before rt_init)
void rt_run(void);
int fo3_launcher(void);          // launcher.m: the startup settings window (0: quit)
void fo3_fastload_start(void);   // fastload.c: archives and plugins read ahead in parallel

// The game folder: FO3_GAME_DIR, else the folder the Makefile was built against (dev builds), else next to the app.
// The game folder (the one with Fallout3.exe and Data), from the first of these that has the game in it:
// FO3_GAME_DIR; the folder chosen before (game_dir.txt in the port's settings folder); the folder the app or binary
// is in, or one of its parents; the folder a dev build's Makefile pointed at; and failing all of those the player is
// asked for it (launcher.m), once.
int fo3_ask_game_dir(char *out, size_t n);   // launcher.m: a folder panel; 0 when cancelled
static void mkdirs(const char *path);
static int has_game(const char *dir) {
    char p[PATH_MAX + 32];
    snprintf(p, sizeof p, "%s/Fallout3.exe", dir);
    return access(p, R_OK) == 0;
}
static void find_game_dir(void) {
    const char *env = getenv("FO3_GAME_DIR");
    char p[PATH_MAX], saved[PATH_MAX + 32];
    if (env && realpath(env, p)) {
        snprintf(rt_game_dir, sizeof rt_game_dir, "%s", p);
        return;
    }
    snprintf(saved, sizeof saved, "%s/game_dir.txt", rt_data_dir);
    FILE *f = fopen(saved, "r");
    if (f) {
        char line[PATH_MAX] = "";
        if (fgets(line, sizeof line, f)) line[strcspn(line, "\r\n")] = 0;
        fclose(f);
        if (line[0] && has_game(line)) {
            snprintf(rt_game_dir, sizeof rt_game_dir, "%s", line);
            return;
        }
    }
    char exe[PATH_MAX], q[PATH_MAX * 2];
    uint32_t n = sizeof exe;
    if (_NSGetExecutablePath(exe, &n) == 0 && realpath(exe, p)) {
        char up[PATH_MAX];
        snprintf(up, sizeof up, "%s", p);
        for (int i = 0; i < 6; i++) {   // build/Fallout3, or X.app/Contents/MacOS/Fallout3 inside the game folder
            char *slash = strrchr(up, '/');
            if (!slash || slash == up) break;
            *slash = 0;
            if (has_game(up)) {
                snprintf(rt_game_dir, sizeof rt_game_dir, "%s", up);
                return;
            }
        }
#ifdef FO3_DEV_GAME_DIR
        snprintf(q, sizeof q, "%s/../%s", dirname(exe), FO3_DEV_GAME_DIR);   // GAME_DIR relative to build/..
        if (realpath(q, p) && has_game(p)) {
            snprintf(rt_game_dir, sizeof rt_game_dir, "%s", p);
            return;
        }
#endif
    }
    (void)q;
    if (fo3_ask_game_dir(p, sizeof p) && has_game(p)) {
        snprintf(rt_game_dir, sizeof rt_game_dir, "%s", p);
        mkdirs(rt_data_dir);
        if ((f = fopen(saved, "w"))) {
            fprintf(f, "%s\n", p);
            fclose(f);
        }
        return;
    }
    exit(0);   // the panel was cancelled: nothing to run
}

// called by rt_fatal before it aborts
void rt_game_on_fatal(void) {
    fflush(stderr);
}

// The Windows launcher writes My Games\Fallout3\Fallout.ini with the display settings picked; the game itself only copies
// Fallout_default.ini, which has no [Display] iSize W/H, and then asks for a mode the adapter doesn't list ("Your
// display doesn't support the selected resolution"). The port skips the launcher, so this does its part: Fallout.ini
// (from Fallout_default.ini when missing) and FalloutPrefs.ini, the launcher's file the display settings are read
// from, get iSize W/H if they have none, windowed 1280x720 to start (FO3_WIDTH /
// FO3_HEIGHT / FO3_FULLSCREEN=1), and sD3DDevice (below). Settings already there are kept.
// The adapter the game compares with sD3DDevice (TESRenderer's ProcessCustomINI, 0x4da570): a different name means
// "new hardware" to the game, which then starts FalloutLauncher.exe and quits. Keep in step with the Metal renderer's
// GetAdapterIdentifier (Recomp-Framework win32/runtime/d3d9_metal.cpp).
#define FO3_D3D_DEVICE "AMD Radeon RX 6700 XT"
static void mkdirs(const char *path) {
    char p[PATH_MAX];
    snprintf(p, sizeof p, "%s", path);
    for (char *s = p + 1; *s; s++)
        if (*s == '/') {
            *s = 0;
            mkdir(p, 0755);
            *s = '/';
        }
    mkdir(p, 0755);
}
static char *slurp(const char *path, long *n) {
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    fseek(f, 0, SEEK_END);
    *n = ftell(f);
    fseek(f, 0, SEEK_SET);
    char *b = malloc(*n + 1);
    if (fread(b, 1, *n, f) != (size_t)*n) *n = 0;
    b[*n] = 0;
    fclose(f);
    return b;
}
static void ensure_display(const char *name, const char *def) {
    char dir[PATH_MAX], ini[PATH_MAX + 32];
    snprintf(dir, sizeof dir, "%s/My Games/Fallout3", rt_data_dir);
    snprintf(ini, sizeof ini, "%s/%s", dir, name);
    long n = 0;
    char *src = slurp(ini, &n);
    int existed = src != NULL;
    if (!src && def) src = slurp(def, &n);
    if (!src) {
        src = strdup("[Display]\r\n");
        n = (long)strlen(src);
    }
    int has_size = strstr(src, "iSize W=") && strstr(src, "iSize H="), has_dev = strstr(src, "sD3DDevice=") != NULL;
    if (has_size && has_dev) {
        free(src);
        return;
    }
    char *disp = strstr(src, "[Display]");
    if (!disp) {
        rt_log("[fo3] %s has no [Display] section: left as is", ini);
        free(src);
        return;
    }
    int w = getenv("FO3_WIDTH") ? atoi(getenv("FO3_WIDTH")) : 1280,
        h = getenv("FO3_HEIGHT") ? atoi(getenv("FO3_HEIGHT")) : 720;
    int full = getenv("FO3_FULLSCREEN") && atoi(getenv("FO3_FULLSCREEN"));
    char *eol = strchr(disp, '\n');
    size_t head = eol ? (size_t)(eol + 1 - src) : (size_t)n;
    mkdirs(dir);
    char tmp[PATH_MAX + 40];
    snprintf(tmp, sizeof tmp, "%s.new", ini);
    FILE *out = fopen(tmp, "wb");
    if (!out) {
        rt_log("[fo3] can't write %s", tmp);
        free(src);
        return;
    }
    fwrite(src, 1, head, out);
    if (!has_size) fprintf(out, "iSize W=%d\r\niSize H=%d\r\n", w, h);
    if (!has_dev) fprintf(out, "sD3DDevice=\"%s\"\r\n", FO3_D3D_DEVICE);
    for (char *p = src + head; *p;) {   // the rest, with bFull Screen set
        char *e = strchr(p, '\n');
        size_t len = e ? (size_t)(e + 1 - p) : strlen(p);
        if (!has_size && !strncmp(p, "bFull Screen=", 13))
            fprintf(out, "bFull Screen=%d\r\n", full);
        else
            fwrite(p, 1, len, out);
        p += len;
    }
    fclose(out);
    free(src);
    rename(tmp, ini);
    rt_log("[fo3] %s %s:%s%s", existed ? "updated" : "wrote", ini, has_size ? "" : " iSize",
           has_dev ? "" : " sD3DDevice");
}
// the display settings the game uses are FalloutPrefs.ini's (the launcher's file); Fallout.ini gets them too
void fo3_display_ini(void);   // also launcher.m, after the settings folder changes
void fo3_display_ini(void) {
    char def[PATH_MAX + 32];
    snprintf(def, sizeof def, "%s/Fallout_default.ini", rt_game_dir);
    ensure_display("Fallout.ini", def);
    ensure_display("FalloutPrefs.ini", NULL);
}

// Havok above 60 fps (the same fix as the Fallout: New Vegas port's). bhkWorld::SetDeltaTime steps the physics
// world in steps of fMaxTime:HAVOK (1/60 s) times the
// time multiplier, up to 3 a frame; a shorter frame is simulated as one step of its own length, or (under half a
// step) carried over to the next frame. Above 60 fps that stutters between frames with and without a step, and the
// short, uneven steps upset ragdolls, doors, ropes and anything else Havok moves. The fix the PC mods ship (New Vegas
// Tick Fix and others): fMaxTime follows the frame time, so each frame is one step of that frame's length; below
// 60 fps it stays 1/60. Called on entry (hooks.txt): [esp] the return address, [esp+4] afDeltaTime.
#define FO3_HAVOK_MAX_TIME 0x010f2be8   // SettingFloat fMaxTime:HAVOK (0x010f2be4), its value
#define FO3_TIME_MULT 0x00f7544c        // BSTimer: the time multiplier (slow motion, VATS)
void fo3_havok_frame(CPU *c) {
    static int on = -1;
    if (on < 0) {
        const char *e = getenv("FO3_FPS_FIX");
        on = !e || *e != '0';
    }
    if (!on) return;
    float dt = rdf(c->esp + 4), mult = rdf(FO3_TIME_MULT);
    if (!(dt > 0.0f) || !(mult > 0.0f)) return;
    float frame = dt / mult;                            // real seconds this frame
    if (frame > 1.0f / 60.0f) frame = 1.0f / 60.0f;     // 60 fps or slower: the game's own 1/60
    if (frame < 1.0f / 500.0f) frame = 1.0f / 500.0f;   // no vanishingly small steps
    wrf(FO3_HAVOK_MAX_TIME, frame);
    static unsigned n;
    static double game_s, t0;
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    double now = ts.tv_sec + ts.tv_nsec / 1e9;
    if (!t0) t0 = now;
    game_s += dt / mult;
    if (++n % 600 == 0) {
        rt_log(
            "[fo3] havok step %.2f ms; last 600 frames: game time %.2f s, real %.2f s (%.0f fps), time multiplier %.2f",
            frame * 1000, game_s, now - t0, 600 / (now - t0), rdf(FO3_TIME_MULT));
        game_s = 0;
        t0 = now;
    }
}

// The game clock above 100 fps. BSTimer::Update (0x86c280) measures frames in whole milliseconds and never lets one
// be shorter than 10 ms: it sleeps the rest and counts 10. Those sleeps don't hold the frame rate at 100, so game time
// runs ahead of real time (in New Vegas, lips ahead of the voice). The replacement measures each timer's frame with a
// precise clock and counts it as it was (2 ms to 166 ms; faster than 500 fps it sleeps the difference).
// FO3_FPS_FIX=0: the game's own code. thiscall: ecx the timer, [esp+4] aiTime (ms), ret 4.
// Fallout 3's BSTimer: +0x00 disabled, +0x04 fixed step (ms, 0: none), +0x08 the fixed step's fraction carried over,
// +0x0c fDelta, +0x10 the last time (ms), +0x14 the start time, +0x19 "no time passed" (New Vegas added an unscaled
// delta, moving the fields after +0x0c by 4).
#define FO3_TIMER_MAX 16
void N_fo3_timer_update(CPU *c) {
    static int on = -1;
    if (on < 0) {
        const char *e = getenv("FO3_FPS_FIX");
        on = !e || *e != '0';
    }
    static struct {
        uint32_t self;
        double last;
    } seen[FO3_TIMER_MAX];
    uint32_t t = c->ecx, ai = rd32(c->esp + 4);
    wr32(c->esp + 4, rd32(c->esp));
    c->esp += 4;   // ret 4: the return address over the argument
    uint32_t scale_time = ai - rd32(t + 0x14), last_ms = rd32(t + 0x10);
    if (rd8(t + 0x00)) {
        wrf(t + 0x0c, 0.0f);
        return;
    }   // disabled
    float delta, clamp = rdf(t + 0x04);
    if (clamp != 0.0f) {   // fixed step (the game's own, as in the original)
        float rem = rdf(t + 0x08) + clamp;
        uint32_t ticks = (uint32_t)rem;
        wrf(t + 0x08, rem - (float)ticks);
        scale_time = last_ms + ticks;
        delta = clamp * 0.001f;
    } else if (!on) {   // the original: whole milliseconds, at least 10
        uint32_t d = scale_time - last_ms;
        wr8(t + 0x19, d == 0);
        if (!d)
            d = 1;
        else if (d > 166)
            d = 166;
        if (d < 10) {
            usleep((10 - d) * 1000);
            d = 10;
        }
        delta = d * 0.001f;
    } else {
        struct timespec ts;
        clock_gettime(CLOCK_MONOTONIC, &ts);
        double now = ts.tv_sec + ts.tv_nsec / 1e9, *last = NULL;
        for (int i = 0; i < FO3_TIMER_MAX; i++)
            if (seen[i].self == t || !seen[i].self) {
                if (!seen[i].self) {
                    seen[i].self = t;
                    seen[i].last = 0;
                }
                last = &seen[i].last;
                break;
            }
        double d = last && *last ? now - *last : (scale_time - last_ms) * 0.001;
        wr8(t + 0x19, scale_time == last_ms);
        if (d < 0.002) {   // over 500 fps: wait out the rest, and count the time that really passed (a sleep runs
                           // over: counting 2 ms lost the excess, 2% of game time at the main menu)
            usleep((useconds_t)((0.002 - d) * 1e6));
            clock_gettime(CLOCK_MONOTONIC, &ts);
            double was = now;
            now = ts.tv_sec + ts.tv_nsec / 1e9;
            d += now - was;
        }
        if (d > 0.166) d = 0.166;
        if (last) *last = now;
        delta = (float)d;
    }
    wr32(t + 0x10, scale_time);
    wrf(t + 0x0c, delta * rdf(FO3_TIME_MULT));   // fDelta, scaled by the global time multiplier
}

// The camera for temporal upscaling (Recomp-Framework d3d9_metal.cpp, rt_game_view_proj): the scene camera the
// image-space effects read too (0x01177d00, New Vegas's DAT_011f9684 as the decompilation binds it), its
// m_aafWorldToCam (NiCamera +0x9c, after the 0x9c-byte NiAVObject): world to clip, row-major, D3D's depth range, as
// NiCamera's world-to-camera update (0x83af80, the same code as New Vegas's 0xa70ba0) builds it from the camera's
// frame and frustum (+0xdc; orthographic +0xf4).
#define FO3_SCENE_CAMERA 0x01177d00
int rt_game_view_proj(float m[16]) {
    uint32_t cam = rd32(FO3_SCENE_CAMERA);
    if (!cam || rd8(cam + 0xdc + 0x18)) return 0;   // none, or orthographic
    for (int i = 0; i < 16; i++)
        m[i] = rdf(cam + 0x9c + 4 * i);
    return m[15] != 0.0f || m[12] != 0.0f || m[13] != 0.0f || m[14] != 0.0f;
}

// The size the game renders its 3D scene at (Recomp-Framework d3d9_metal.cpp, rt_game_scene_size), asked when the
// device is made or reset: the game's resolution, iSize W and iSize H in [Display] (INISettings at 0x106f900 and
// 0x106f6b4, made at 0xc8c550 and 0xc8c570; the value at +4). Fullscreen on a display of another shape the back buffer
// takes the display's shape and the scene is letterboxed inside it; render scale then scales the scene's targets too
// (the runtime ignores a size that is the back buffer's).
#define FO3_ISIZE_W 0x0106f900
#define FO3_ISIZE_H 0x0106f6b4
int rt_game_scene_size(uint32_t *w, uint32_t *h) {
    *w = rd32(FO3_ISIZE_W + 4);
    *h = rd32(FO3_ISIZE_H + 4);
    return *w && *h;
}

// Heap replacement, as New Vegas Heap Replacer does on Windows (Fallout 3's MemoryManager is the same design): the
// game's MemoryManager (fixed-size pools and heaps
// reserved at startup, one lock, out-of-memory crashes when a pool fills) is bypassed for the runtime's guest heap
// (mimalloc, per-thread heaps: Recomp-Framework win32/runtime/gheap.c). Every allocation and free goes through these
// five entry points (MemoryPool and MemoryHeap are called only from them), so all of them are replaced together
// (native.txt). The scrap heaps (ScrapHeap::Allocate, per-thread bump allocators) stay the game's own.
// thiscall: ecx the MemoryManager, the arguments, ret n.
static uint32_t heap_args(CPU *c, int n, uint32_t *a) {   // the arguments, popped (the return address moved over them)
    for (int i = 0; i < n; i++)
        a[i] = rd32(c->esp + 4 + 4 * i);
    uint32_t ret = rd32(c->esp);
    c->esp += 4 * n;
    wr32(c->esp, ret);
    return n;
}
void N_fo3_mem_alloc(CPU *c) {   // MemoryManager::Allocate(size) 0x86b930
    uint32_t a[1];
    heap_args(c, 1, a);
    c->eax = gmalloc(a[0] ? a[0] : 1);
    if (!c->eax) rt_log("[fo3] out of memory allocating %u bytes", a[0]);
}
void N_fo3_mem_free(CPU *c) {   // MemoryManager::Deallocate(ptr) 0x86ba60
    uint32_t a[1];
    heap_args(c, 1, a);
    gfree(a[0]);
}
void N_fo3_mem_realloc(CPU *c) {   // MemoryManager::Reallocate(ptr, size) 0x86bae0
    uint32_t a[2];
    heap_args(c, 2, a);
    c->eax = grealloc(a[0], a[1]);
}
void N_fo3_mem_realloc_dbg(CPU *c) {   // MemoryManager::Reallocate(ptr, size, file, line, function) 0x86bb50
    uint32_t a[5];
    heap_args(c, 5, a);
    c->eax = grealloc(a[0], a[1]);
}
void N_fo3_mem_size(CPU *c) {   // MemoryManager::Size(ptr) 0x86b8c0
    uint32_t a[1];
    heap_args(c, 1, a);
    c->eax = gmsize(a[0]);
}

// The scene camera as a frame (rt_game_camera): NiAVObject::m_kWorld at +0x68 (NiMatrix3 rotate, row-major: column 0
// the view direction, 1 up, 2 right, as NiCamera::WorldToCameraMatrix reads them; translate +0x8c) and the NiFrustum
// at +0xdc (left, right, top, bottom, near, far).
int rt_game_camera(double pos[3], float cam[15]) {
    uint32_t c = rd32(FO3_SCENE_CAMERA);
    if (!c || rd8(c + 0xdc + 0x18)) return 0;
    for (int i = 0; i < 3; i++) {
        cam[i] = rdf(c + 0x68 + 4 * (3 * i + 0));       // column 0: dir
        cam[3 + i] = rdf(c + 0x68 + 4 * (3 * i + 1));   // column 1: up
        cam[6 + i] = rdf(c + 0x68 + 4 * (3 * i + 2));   // column 2: right
        pos[i] = rdf(c + 0x8c + 4 * i);
    }
    for (int i = 0; i < 6; i++)
        cam[9 + i] = rdf(c + 0xdc + 4 * i);
    return cam[13] > 0.0f && cam[14] > cam[13];
}

// Settings, saves and caches. FO3_DATA_DIR when set; otherwise where the launcher's "Settings and saves" choice says
// (fo3_data_choice, launcher.m): "userdata" in the port's own folder (the first folder above the program holding a
// userdata folder or the port's sources), which is also the choice before one is made, or
// ~/Library/Application Support/fo3-recomp. A program outside the port's folder (an app copied to Applications) has
// only the latter.
int fo3_data_choice(void);   // launcher.m: 1 the port's folder, 2 Application Support, 0 not chosen yet
static char port_userdata[PATH_MAX + 32], app_support[PATH_MAX + 64];
const char *fo3_port_userdata(void) { return port_userdata; }   // "" when the program isn't in the port's folder
const char *fo3_app_support_dir(void) { return app_support; }
static void find_port_userdata(void) {
    char exe[PATH_MAX], real[PATH_MAX];
    uint32_t n = sizeof exe;
    if (_NSGetExecutablePath(exe, &n) || !realpath(exe, real)) return;
    char *slash = strrchr(real, '/');
    for (int up = 0; slash && slash != real && up < 6; up++) {
        *slash = 0;   // real is now the folder up levels above the program's
        char t[PATH_MAX + 32], a[PATH_MAX + 32], b[PATH_MAX + 32];
        struct stat st;
        snprintf(t, sizeof t, "%s/userdata", real);
        snprintf(a, sizeof a, "%s/game.c", real);
        snprintf(b, sizeof b, "%s/hooks.txt", real);
        if ((!stat(t, &st) && S_ISDIR(st.st_mode)) || (!access(a, F_OK) && !access(b, F_OK))) {
            snprintf(port_userdata, sizeof port_userdata, "%s", t);
            return;
        }
        slash = strrchr(real, '/');
    }
}
static void pick_data_dir(void) {
    const char *home = getenv("HOME");
    snprintf(app_support, sizeof app_support, "%s/Library/Application Support/fo3-recomp", home ? home : "/tmp");
    find_port_userdata();
    const char *env = getenv("FO3_DATA_DIR");
    if (env && *env)
        snprintf(rt_data_dir, sizeof rt_data_dir, "%s", env);
    else if (port_userdata[0] && fo3_data_choice() != 2) {
        snprintf(rt_data_dir, sizeof rt_data_dir, "%s", port_userdata);
        mkdir(rt_data_dir, 0755);
    } else
        snprintf(rt_data_dir, sizeof rt_data_dir, "%s", app_support);
}

int main(int argc, char **argv) {
    (void)argc;
    (void)argv;
    rt_log_to_file("Fallout3-recomp");
    rt_game.name = "Fallout 3";
    rt_game.exe = "Fallout3.exe";
    rt_game.win_dir = "C:\\Games\\Fallout 3";
    rt_game.docs_dir = "C:\\Users\\Player\\Documents";   // My Games\Fallout3: Fallout.ini, saves
    rt_game.image = "orig.exe";
    rt_game.steam_app_id = 0;   // GOG build: no Steam
    // the framework's win32 behaviours that are opt-in (framework/win32/runtime/rt32.h): this port was made and tested
    // with every one of them on (as the New Vegas port takes them), so it takes them all
    rt_game.features = RT_F_THREAD_MSGQ | RT_F_KEEP_CAPTURE | RT_F_MOUSE_GRAB | RT_F_MOUSE_PIXEL_DELTAS |
                       RT_F_WHEEL_NOTCHES | RT_F_NO_DEACTIVATE | RT_F_BRING_FORWARD | RT_F_NO_APP_NAP | RT_F_METAL_HUD |
                       RT_F_SRGB_LAYER | RT_F_METALFX_PRESENT | RT_F_METAL_2_FRAMES | RT_F_METAL_PIPELINE_ARCHIVE |
                       RT_F_METAL_STATE_CACHE | RT_F_DXVK_DRAWABLE_SIZE | RT_F_PP_FULL | RT_F_COM_DSOUND_DSHOW |
                       RT_F_STEAM_AUTH_TICKET | RT_F_NETWORK | RT_F_CXX_EH | RT_F_WM_CHAR | RT_F_GUEST_MIMALLOC |
                       RT_F_CHDIR_GAME_DIR | RT_F_GUARD_FILE_MODIFY | RT_F_PATH_ABOVE_WINDIR | RT_F_SYSTEM_DLL_HANDLES |
                       RT_F_STRICT_RESERVE | RT_F_INI_UNQUOTE | RT_F_THREAD_QOS;
    pick_data_dir();
    rt_log("[fo3] settings and saves: %s", rt_data_dir);
    find_game_dir();
    fo3_display_ini();
    if (!fo3_launcher()) return 0;
    mtlr_init();
    rt_init(NULL);
    fo3_fastload_start();
    rt_run();
    return 0;
}
