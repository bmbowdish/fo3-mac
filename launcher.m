// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Braden Bowdish
// The startup settings window: the Mac's counterpart of FalloutLauncher.exe's Options. It writes the same
// settings the Windows launcher does, to the same files (My Games/Fallout3/FalloutPrefs.ini, display settings to
// Fallout.ini too), so the game reads them as it would on Windows. Quality presets merge the game folder's own
// low/medium/high/VeryHigh.ini into FalloutPrefs.ini, as the Windows launcher does.
// Shown at every start unless "Show at startup" is off; then hold Option while launching. FO3_LAUNCHER=0 skips it,
// FO3_LAUNCHER=1 always shows it.
#import <AppKit/AppKit.h>
#include "rt32.h"

void rt_cocoa_screen_pixels(int *w, int *h);

typedef NSMutableArray<NSString *> Lines;

// Where settings and saves go (game.c's pick_data_dir), kept in the port's preferences domain so the game and a build
// run from Terminal read the same choice.
#define DATA_DOMAIN CFSTR("com.bmbowdish.fo3-recomp")
const char *fo3_port_userdata(void), *fo3_app_support_dir(void);
void fo3_display_ini(void);
int fo3_data_choice(void) {
    CFPropertyListRef v = CFPreferencesCopyAppValue(CFSTR("FO3DataLocation"), DATA_DOMAIN);
    int r = 0;
    if (v) {
        if (CFGetTypeID(v) == CFStringGetTypeID())
            r = CFStringCompare((CFStringRef)v, CFSTR("appsupport"), 0) == kCFCompareEqualTo ? 2 : 1;
        CFRelease(v);
    }
    return r;
}
static void set_data_choice(BOOL appsupport) {
    CFPreferencesSetAppValue(CFSTR("FO3DataLocation"), appsupport ? CFSTR("appsupport") : CFSTR("userdata"), DATA_DOMAIN);
    CFPreferencesAppSynchronize(DATA_DOMAIN);
}

static NSString *prefs_dir(void) {
    return [NSString stringWithFormat:@"%s/My Games/Fallout3", rt_data_dir];
}
static Lines *ini_load(NSString *path) {
    NSString *s = [NSString stringWithContentsOfFile:path encoding:NSWindowsCP1252StringEncoding error:nil];
    if (!s) return nil;
    Lines *l = [[[s stringByReplacingOccurrencesOfString:@"\r"
                                              withString:@""] componentsSeparatedByString:@"\n"] mutableCopy];
    while (l.count && l.lastObject.length == 0)
        [l removeLastObject];
    return l;
}
static void ini_save(Lines *l, NSString *path) {
    NSString *s = [[l componentsJoinedByString:@"\r\n"] stringByAppendingString:@"\r\n"];
    NSError *e = nil;
    if (![s writeToFile:path atomically:YES encoding:NSWindowsCP1252StringEncoding error:&e])
        rt_log("[launcher] can't write %s: %s", path.UTF8String, e.localizedDescription.UTF8String);
}
static NSString *section_of(NSString *line) {   // "[Display]" -> "Display", else nil
    NSString *t = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    return t.length > 2 && [t hasPrefix:@"["] && [t hasSuffix:@"]"]
               ? [t substringWithRange:NSMakeRange(1, t.length - 2)]
               : nil;
}
static BOOL is_key(NSString *line, NSString *key) {
    NSRange eq = [line rangeOfString:@"="];
    if (eq.location == NSNotFound) return NO;
    NSString *k =
        [[line substringToIndex:eq.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    return [k caseInsensitiveCompare:key] == NSOrderedSame;
}
static NSString *ini_get(Lines *l, NSString *sec, NSString *key) {
    NSString *cur = nil;
    for (NSString *line in l) {
        NSString *s = section_of(line);
        if (s) {
            cur = s;
            continue;
        }
        if (cur && [cur caseInsensitiveCompare:sec] == NSOrderedSame && is_key(line, key))
            return [line substringFromIndex:[line rangeOfString:@"="].location + 1];
    }
    return nil;
}
static void ini_set(Lines *l, NSString *sec, NSString *key, NSString *val) {
    NSString *entry = [NSString stringWithFormat:@"%@=%@", key, val];
    NSInteger start = -1, last = -1;   // the section's header line, its last non-empty line
    for (NSInteger i = 0; i < (NSInteger)l.count; i++) {
        NSString *s = section_of(l[i]);
        if (s) {
            if (start >= 0) break;
            if ([s caseInsensitiveCompare:sec] == NSOrderedSame) start = last = i;
            continue;
        }
        if (start < 0) continue;
        if (is_key(l[i], key)) {
            l[i] = entry;
            return;
        }
        if ([l[i] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length) last = i;
    }
    if (start < 0) {
        if (l.count) [l addObject:@""];
        [l addObject:[NSString stringWithFormat:@"[%@]", sec]];
        [l addObject:entry];
        return;
    }
    [l insertObject:entry atIndex:last + 1];
}
// every key of a preset file into l
static void ini_merge(Lines *l, Lines *preset) {
    NSString *cur = nil;
    for (NSString *line in preset) {
        NSString *s = section_of(line);
        if (s) {
            cur = s;
            continue;
        }
        NSRange eq = [line rangeOfString:@"="];
        if (!cur || eq.location == NSNotFound) continue;
        NSString *k =
            [[line substringToIndex:eq.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (k.length) ini_set(l, cur, k, [line substringFromIndex:eq.location + 1]);
    }
}

static NSArray<NSString *> *presets(void) {
    return @[ @"Low", @"Medium", @"High", @"Ultra" ];
}
static NSString *preset_file(NSString *p) {   // the game folder's preset ini (Ultra is VeryHigh.ini)
    NSString *name = [p isEqual:@"Ultra"] ? @"VeryHigh.ini" : [p.lowercaseString stringByAppendingString:@".ini"];
    NSString *dir = @(rt_game_dir);
    for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil])
        if ([f caseInsensitiveCompare:name] == NSOrderedSame) return [dir stringByAppendingPathComponent:f];
    return nil;
}

// a settings folder the player has used: saves, or a load order
static BOOL has_player_data(NSString *dir) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *saves = [dir stringByAppendingPathComponent:@"My Games/Fallout3/Saves"];
    return [fm contentsOfDirectoryAtPath:saves error:nil].count > 0 ||
           [fm fileExistsAtPath:[dir stringByAppendingPathComponent:@"Fallout3/plugins.txt"]];
}
// everything in from, over what the game made in to on its own (a default Fallout.ini, caches): to has no saves or
// load order of its own
static void copy_player_data(NSString *from, NSString *to) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSDirectoryEnumerator *e = [fm enumeratorAtPath:from];
    int files = 0, failed = 0;
    for (NSString *rel in e) {
        NSString *src = [from stringByAppendingPathComponent:rel], *dst = [to stringByAppendingPathComponent:rel];
        if ([e.fileAttributes[NSFileType] isEqual:NSFileTypeDirectory]) {
            [fm createDirectoryAtPath:dst withIntermediateDirectories:YES attributes:nil error:nil];
            continue;
        }
        [fm removeItemAtPath:dst error:nil];
        if ([fm copyItemAtPath:src toPath:dst error:nil]) files++;
        else failed++;
    }
    rt_log("[launcher] copied %d files from %s to %s (%d failed)", files, from.UTF8String, to.UTF8String, failed);
}
// At startup: the port's folder is in use but holds no saves or load order, and Application Support does (where they
// were kept before the port's folder could be used). Asked once; the answer is remembered.
static void offer_copy_at_start(void) {
    if (getenv("FO3_DATA_DIR") || !fo3_port_userdata()[0] || strcmp(rt_data_dir, fo3_port_userdata())) return;
    NSString *to = @(rt_data_dir), *from = @(fo3_app_support_dir());
    if (has_player_data(to) || !has_player_data(from)) return;
    CFPropertyListRef asked = CFPreferencesCopyAppValue(CFSTR("FO3DataCopyAsked"), DATA_DOMAIN);
    if (asked) {
        CFRelease(asked);
        return;
    }
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    [NSApp activateIgnoringOtherApps:YES];
    NSAlert *a = [NSAlert new];
    a.messageText = @"Copy your settings and saves?";
    a.informativeText = [NSString
        stringWithFormat:@"Settings and saves are now kept in %@, which is empty. Your earlier ones are in %@. Copy them "
                         @"over? The originals stay where they are. (Settings and saves, in the launcher, switches "
                         @"between the two.)",
                         to, from];
    [a addButtonWithTitle:@"Copy"];
    [a addButtonWithTitle:@"Start Fresh"];
    NSModalResponse r = [a runModal];
    CFPreferencesSetAppValue(CFSTR("FO3DataCopyAsked"), kCFBooleanTrue, DATA_DOMAIN);
    CFPreferencesAppSynchronize(DATA_DOMAIN);
    if (r == NSAlertFirstButtonReturn) {
        copy_player_data(from, to);
        fo3_display_ini();
    }
}

// The Saves tab: save folders on the left (the port's userdata, Application Support, and folders the player adds,
// kept in the port's preferences as FO3SaveFolders), the saves in the chosen one on the right, newest first, with what
// each one's header says (a .fos:
// "FO3SAVEGAME", header size, version, then fields between '|': screenshot width, height (New Vegas has a 64-byte
// language field before them),
// save number, player name, karma title, level, location, play time, each string a 16-bit length then the text; the
// screenshot, RGB, starts 15 + header size bytes in). Copy or move saves to another folder, show them in Finder or
// move them to the Trash, each save with its co-saves (.fose, a .bak).
@interface FO3Save : NSObject
@property NSString *path, *stem, *name, *karma, *location, *played;
@property int level, shotW, shotH;
@property NSUInteger shotAt;
@property NSDate *date;
@end
@interface FO3Saves : NSObject <NSTableViewDataSource, NSTableViewDelegate>
@property NSTableView *places, *table;
@property NSImageView *preview;
@property NSTextField *info;
@property NSPopUpButton *sendCopy, *sendMove;
@property NSButton *removePlace;
@property NSArray<NSDictionary<NSString *, NSString *> *> *placeList;   // title, path, added (user folders)
@property NSArray<FO3Save *> *rows;
- (void)reload;
@end

@interface FO3Launcher : NSObject
@property NSWindow *window;
@property NSPopUpButton *quality, *resolution, *mode, *upscale, *scale, *data;
@property NSButton *vsync, *gamemode, *havok, *show;
@property Lines *prefs, *ini;
@property NSString *prefsPath, *iniPath;
@property BOOL fresh;   // settings moved to an empty folder: the quality preset is applied again
@property FO3Saves *saves;
@end
@implementation FO3Launcher
// "Settings and saves" changed: the folder is switched now , copying what the old
// one holds when the new one has nothing yet and the player agrees; the originals stay.
- (void)dataChanged:(NSPopUpButton *)p {
    BOOL as = p.indexOfSelectedItem == 1;
    NSString *to = @(as ? fo3_app_support_dir() : fo3_port_userdata()), *from = @(rt_data_dir);
    if (!to.length || [to isEqual:from]) return;
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:to withIntermediateDirectories:YES attributes:nil error:nil];
    if (!has_player_data(to) && has_player_data(from)) {
        NSAlert *a = [NSAlert new];
        a.messageText = @"Copy your settings and saves?";
        a.informativeText = [NSString
            stringWithFormat:@"%@ has no settings or saves yet. Copy them from %@? The originals stay where they are.", to, from];
        [a addButtonWithTitle:@"Copy"];
        [a addButtonWithTitle:@"Start Fresh"];
        [a addButtonWithTitle:@"Cancel"];
        NSModalResponse r = [a runModal];
        if (r == NSAlertThirdButtonReturn) {
            [p selectItemAtIndex:as ? 0 : 1];
            return;
        }
        if (r == NSAlertFirstButtonReturn) {
            copy_player_data(from, to);
        } else
            self.fresh = YES;
    }
    NSString *gd = [to stringByAppendingPathComponent:@"game_dir.txt"];   // the game folder is kept either way
    if (![fm fileExistsAtPath:gd])
        [[NSString stringWithFormat:@"%s\n", rt_game_dir] writeToFile:gd
                                                          atomically:YES
                                                            encoding:NSUTF8StringEncoding
                                                               error:nil];
    set_data_choice(as);
    snprintf(rt_data_dir, sizeof rt_data_dir, "%s", to.fileSystemRepresentation);
    fo3_display_ini();
    self.prefsPath = [prefs_dir() stringByAppendingPathComponent:@"FalloutPrefs.ini"];
    self.iniPath = [prefs_dir() stringByAppendingPathComponent:@"Fallout.ini"];
    self.prefs = ini_load(self.prefsPath) ?: [@[ @"[Display]" ] mutableCopy];
    self.ini = ini_load(self.iniPath);
    rt_log("[launcher] settings and saves: %s", rt_data_dir);
    [self.saves reload];
}
- (void)play:(id)sender {
    (void)sender;
    [NSApp stopModalWithCode:NSModalResponseOK];
}
- (void)quit:(id)sender {
    (void)sender;
    [NSApp stopModalWithCode:NSModalResponseCancel];
}
- (BOOL)windowShouldClose:(NSWindow *)w {
    (void)w;
    [NSApp stopModalWithCode:NSModalResponseCancel];
    return YES;
}
@end

static NSTextField *label(NSString *s) {
    NSTextField *t = [NSTextField labelWithString:s];
    t.alignment = NSTextAlignmentRight;
    return t;
}
static NSButton *check(NSString *title, BOOL on) {
    NSButton *b = [NSButton checkboxWithTitle:title target:nil action:nil];
    b.state = on ? NSControlStateValueOn : NSControlStateValueOff;
    return b;
}

@interface FO3Ini : NSObject <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate>
@property NSArray<NSMutableDictionary *> *all, *shown;   // file, section, key, value, edited
@property NSTableView *table;
@end
@implementation FO3Ini
- (instancetype)initWithPrefs:(Lines *)prefs ini:(Lines *)ini {
    if (!(self = [super init])) return nil;
    NSMutableArray *a = [NSMutableArray new];
    NSArray *files = ini ? @[ @"FalloutPrefs.ini", @"Fallout.ini" ] : @[ @"FalloutPrefs.ini" ];
    NSArray *contents = ini ? @[ prefs, ini ] : @[ prefs ];
    for (NSUInteger f = 0; f < files.count; f++) {
        NSString *cur = nil;
        for (NSString *line in contents[f]) {
            NSString *sec = section_of(line);
            if (sec) {
                cur = sec;
                continue;
            }
            NSRange eq = [line rangeOfString:@"="];
            if (!cur || eq.location == NSNotFound || [line hasPrefix:@";"]) continue;
            NSString *k = [[line substringToIndex:eq.location]
                stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            if (!k.length) continue;
            [a addObject:[@{
                   @"file" : files[f],
                   @"section" : cur,
                   @"key" : k,
                   @"value" : [line substringFromIndex:eq.location + 1],
                   @"edited" : @NO
               } mutableCopy]];
        }
    }
    _all = a;
    _shown = a;
    return self;
}
- (void)controlTextDidChange:(NSNotification *)n {
    NSString *q = [(NSSearchField *)n.object stringValue];
    _shown =
        q.length
            ? [_all
                  filteredArrayUsingPredicate:[NSPredicate
                                                  predicateWithFormat:@"key CONTAINS[cd] %@ OR section CONTAINS[cd] %@",
                                                                      q, q]]
            : _all;
    [_table reloadData];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t {
    (void)t;
    return (NSInteger)_shown.count;
}
- (id)tableView:(NSTableView *)t objectValueForTableColumn:(NSTableColumn *)c row:(NSInteger)r {
    (void)t;
    return _shown[(NSUInteger)r][c.identifier];
}
- (void)tableView:(NSTableView *)t setObjectValue:(id)v forTableColumn:(NSTableColumn *)c row:(NSInteger)r {
    (void)t;
    if (![c.identifier isEqual:@"value"]) return;
    NSMutableDictionary *m = _shown[(NSUInteger)r];
    if ([m[@"value"] isEqual:v]) return;
    m[@"value"] = [v description];
    m[@"edited"] = @YES;
}
- (BOOL)tableView:(NSTableView *)t shouldEditTableColumn:(NSTableColumn *)c row:(NSInteger)r {
    (void)t;
    (void)r;
    return [c.identifier isEqual:@"value"];
}
- (NSUInteger)applyToPrefs:(Lines *)prefs ini:(Lines *)ini {
    NSUInteger n = 0;
    for (NSDictionary *m in _all) {
        if (![m[@"edited"] boolValue]) continue;
        Lines *l = [m[@"file"] isEqual:@"Fallout.ini"] ? ini : prefs;
        if (l) {
            ini_set(l, m[@"section"], m[@"key"], m[@"value"]);
            n++;
        }
    }
    return n;
}
@end

static NSScrollView *scrolled(NSTableView *t, CGFloat h) {
    NSScrollView *s = [NSScrollView new];
    s.documentView = t;
    s.hasVerticalScroller = YES;
    s.borderType = NSBezelBorder;
    s.translatesAutoresizingMaskIntoConstraints = NO;
    [s.heightAnchor constraintGreaterThanOrEqualToConstant:h].active = YES;   // at least h; more as the window grows
    [s.widthAnchor constraintGreaterThanOrEqualToConstant:520].active = YES;
    return s;
}
// The window is resizable: v fills its stack view's width (inside the stack's insets), and, with grow, the height the
// other views leave (the stack then fills its height, the views without a size of their own taking the rest)
static void fill(NSView *v, NSStackView *in, BOOL grow) {
    v.translatesAutoresizingMaskIntoConstraints = NO;
    [v.trailingAnchor constraintEqualToAnchor:in.trailingAnchor constant:-in.edgeInsets.right].active = YES;
    if (grow) {
        in.distribution = NSStackViewDistributionFill;
        [v setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
        [v setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                    forOrientation:NSLayoutConstraintOrientationVertical];
    }
}
static NSTableColumn *column(NSString *ident, NSString *title, CGFloat w, BOOL editable) {
    NSTableColumn *c = [[NSTableColumn alloc] initWithIdentifier:ident];
    c.title = title;
    c.width = w;
    c.editable = editable;
    return c;
}

// returns 0 to quit, 1 to play
// The game folder isn't known yet: the player is asked for it (game.c remembers the answer).
@implementation FO3Save
@end
typedef struct {
    const uint8_t *b;
    NSUInteger n, p;
    BOOL bad;
} SaveCur;
static void save_bar(SaveCur *c) {
    if (c->p < c->n && c->b[c->p] == '|') c->p++;
    else c->bad = YES;
}
static uint32_t save_u32(SaveCur *c) {
    uint32_t v = 0;
    if (c->p + 4 <= c->n) memcpy(&v, c->b + c->p, 4);
    else c->bad = YES;
    c->p += 4;
    save_bar(c);
    return v;
}
static NSString *save_str(SaveCur *c) {
    uint16_t l = 0;
    if (c->p + 2 <= c->n) memcpy(&l, c->b + c->p, 2);
    else c->bad = YES;
    c->p += 2;
    save_bar(c);
    NSString *s = nil;
    if (!c->bad && c->p + l <= c->n)
        s = [[NSString alloc] initWithBytes:c->b + c->p length:l encoding:NSWindowsCP1252StringEncoding];
    else c->bad = YES;
    c->p += l;
    save_bar(c);
    return s ?: @"";
}
static FO3Save *read_save_as(NSString *path, BOOL lang);
static FO3Save *read_save(NSString *path) {
    FO3Save *s = read_save_as(path, NO);   // Fallout 3's header
    return s.name ? s : read_save_as(path, YES);   // with New Vegas's language field
}
static FO3Save *read_save_as(NSString *path, BOOL lang) {
    FO3Save *s = [FO3Save new];
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:path];
    NSData *d = [fh readDataOfLength:2048];
    [fh closeFile];
    SaveCur c = {d.bytes, d.length, 11, NO};
    if (d.length < 100 || memcmp(d.bytes, "FO3SAVEGAME", 11)) return s;
    uint32_t hsize;
    memcpy(&hsize, c.b + 11, 4);
    c.p = 19;
    save_bar(&c);
    if (lang) {
        c.p += 64;   // the language (New Vegas only)
        save_bar(&c);
    }
    int w = (int)save_u32(&c), h = (int)save_u32(&c);
    save_u32(&c);   // save number
    NSString *name = save_str(&c), *karma = save_str(&c);
    int level = (int)save_u32(&c);
    NSString *loc = save_str(&c), *played = save_str(&c);
    if (c.bad) return s;
    s.name = name, s.karma = karma, s.level = level, s.location = loc;
    NSArray<NSString *> *hms = [played componentsSeparatedByString:@"."];   // "001.24.58"
    s.played = hms.count == 3 ? [NSString stringWithFormat:@"%d:%@:%@", hms[0].intValue, hms[1], hms[2]] : played;
    if (w > 0 && h > 0 && w <= 4096 && h <= 4096) s.shotW = w, s.shotH = h, s.shotAt = 15 + hsize;
    return s;
}
static NSImage *save_picture(FO3Save *s) {
    if (!s.shotW) return nil;
    NSUInteger len = (NSUInteger)s.shotW * s.shotH * 3;
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:s.path];
    [fh seekToFileOffset:s.shotAt];
    NSData *d = [fh readDataOfLength:len];
    [fh closeFile];
    if (d.length != len) return nil;
    NSBitmapImageRep *r = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                                  pixelsWide:s.shotW
                                                                  pixelsHigh:s.shotH
                                                               bitsPerSample:8
                                                             samplesPerPixel:3
                                                                    hasAlpha:NO
                                                                    isPlanar:NO
                                                              colorSpaceName:NSDeviceRGBColorSpace
                                                                 bytesPerRow:(NSInteger)s.shotW * 3
                                                                bitsPerPixel:24];
    memcpy(r.bitmapData, d.bytes, len);
    NSImage *im = [[NSImage alloc] initWithSize:NSMakeSize(s.shotW, s.shotH)];
    [im addRepresentation:r];
    return im;
}
static NSString *const kSavesSub = @"My Games/Fallout3/Saves";
// a save's files: <stem>.fos and every <stem>.<anything> beside it (co-saves, backups)
static NSArray<NSString *> *save_files(FO3Save *s) {
    NSString *dir = s.path.stringByDeletingLastPathComponent, *pre = [s.stem stringByAppendingString:@"."];
    NSMutableArray<NSString *> *out = [NSMutableArray new];
    for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil])
        if ([f hasPrefix:pre]) [out addObject:[dir stringByAppendingPathComponent:f]];
    return out;
}
static NSArray<NSString *> *added_folders(void) {
    CFPropertyListRef v = CFPreferencesCopyAppValue(CFSTR("FO3SaveFolders"), DATA_DOMAIN);
    NSArray *a = v ? (__bridge_transfer NSArray *)v : nil;
    return [a isKindOfClass:NSArray.class] ? a : @[];
}
static void set_added_folders(NSArray<NSString *> *a) {
    CFPreferencesSetAppValue(CFSTR("FO3SaveFolders"), (__bridge CFArrayRef)a, DATA_DOMAIN);
    CFPreferencesAppSynchronize(DATA_DOMAIN);
}
@implementation FO3Saves
- (NSString *)dir {
    NSInteger i = self.places.selectedRow;
    return i >= 0 && (NSUInteger)i < self.placeList.count ? self.placeList[(NSUInteger)i][@"path"] : nil;
}
// the folders; the one the game uses now is marked, and chosen when nothing else was
- (void)reload {
    NSString *keep = [self dir], *game = [@(rt_data_dir) stringByAppendingPathComponent:kSavesSub];
    NSMutableArray *l = [NSMutableArray new];
    if (fo3_port_userdata()[0])
        [l addObject:@{@"title" : @"userdata", @"path" : [@(fo3_port_userdata()) stringByAppendingPathComponent:kSavesSub]}];
    [l addObject:@{@"title" : @"Application Support", @"path" : [@(fo3_app_support_dir()) stringByAppendingPathComponent:kSavesSub]}];
    if (getenv("FO3_DATA_DIR")) [l addObject:@{@"title" : @"FO3_DATA_DIR", @"path" : game}];
    for (NSString *f in added_folders()) [l addObject:@{@"title" : f.lastPathComponent, @"path" : f, @"added" : @"1"}];
    self.placeList = l;
    [self.places reloadData];
    NSUInteger pick = 0;
    for (NSUInteger i = 0; i < l.count; i++)
        if ([l[i][@"path"] isEqual:keep ?: game]) pick = i;
    [self.places selectRowIndexes:[NSIndexSet indexSetWithIndex:pick] byExtendingSelection:NO];
    [self reloadSaves];
}
- (void)reloadSaves {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dir = [self dir];
    NSMutableArray<FO3Save *> *r = [NSMutableArray new];
    for (NSString *f in dir ? [fm contentsOfDirectoryAtPath:dir error:nil] : @[]) {
        if ([f.pathExtension caseInsensitiveCompare:@"fos"] != NSOrderedSame) continue;
        NSString *p = [dir stringByAppendingPathComponent:f];
        FO3Save *s = read_save(p);
        s.path = p, s.stem = f.stringByDeletingPathExtension;
        s.date = [fm attributesOfItemAtPath:p error:nil].fileModificationDate ?: NSDate.distantPast;
        [r addObject:s];
    }
    [r sortUsingComparator:^NSComparisonResult(FO3Save *a, FO3Save *b) { return [b.date compare:a.date]; }];
    self.rows = r;
    [self.table reloadData];
    // Copy To / Move To: the other folders
    for (NSPopUpButton *b in @[ self.sendCopy, self.sendMove ]) {
        while (b.numberOfItems > 1) [b removeItemAtIndex:1];
        for (NSDictionary *pl in self.placeList) {
            if ([pl[@"path"] isEqual:dir]) continue;
            [b addItemWithTitle:pl[@"title"]];
            b.lastItem.representedObject = pl[@"path"];
            b.lastItem.toolTip = pl[@"path"];
        }
    }
    NSInteger i = self.places.selectedRow;
    self.removePlace.enabled = i >= 0 && (NSUInteger)i < self.placeList.count && self.placeList[(NSUInteger)i][@"added"];
    [self showSelection];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t {
    return (NSInteger)(t == self.places ? self.placeList.count : self.rows.count);
}
- (id)tableView:(NSTableView *)t objectValueForTableColumn:(NSTableColumn *)c row:(NSInteger)row {
    if (t == self.places) {
        NSDictionary *pl = self.placeList[(NSUInteger)row];
        BOOL game = [pl[@"path"] isEqual:[@(rt_data_dir) stringByAppendingPathComponent:kSavesSub]];
        return game ? [pl[@"title"] stringByAppendingString:@" (game)"] : pl[@"title"];
    }
    FO3Save *s = self.rows[(NSUInteger)row];
    NSString *k = c.identifier;
    if ([k isEqual:@"name"]) return s.name ?: s.stem;
    if ([k isEqual:@"level"]) return s.level ? @(s.level).stringValue : @"";
    if ([k isEqual:@"location"]) return s.location ?: @"";
    if ([k isEqual:@"played"]) return s.played ?: @"";
    return [NSDateFormatter localizedStringFromDate:s.date
                                          dateStyle:NSDateFormatterShortStyle
                                          timeStyle:NSDateFormatterShortStyle];
}
- (NSString *)tableView:(NSTableView *)t toolTipForCell:(NSCell *)cell rect:(NSRectPointer)rect
            tableColumn:(NSTableColumn *)c row:(NSInteger)row mouseLocation:(NSPoint)m {
    (void)cell, (void)rect, (void)c, (void)m;
    return t == self.places ? self.placeList[(NSUInteger)row][@"path"] : self.rows[(NSUInteger)row].stem;
}
- (NSArray<FO3Save *> *)selected {
    NSMutableArray<FO3Save *> *out = [NSMutableArray new];
    [self.table.selectedRowIndexes enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) {
        (void)stop;
        if (i < self.rows.count) [out addObject:self.rows[i]];
    }];
    return out;
}
- (void)tableViewSelectionDidChange:(NSNotification *)n {
    if (n.object == self.places) [self reloadSaves];
    else [self showSelection];
}
- (void)showSelection {
    NSArray<FO3Save *> *sel = [self selected];
    FO3Save *s = sel.count == 1 ? sel[0] : nil;
    self.preview.image = s ? save_picture(s) : nil;
    if (s && s.name)
        self.info.stringValue = [NSString stringWithFormat:@"%@, level %d, %@\n%@, played %@\n%@", s.name, s.level,
                                                           s.karma, s.location, s.played, s.stem];
    else if (s)
        self.info.stringValue = [NSString stringWithFormat:@"%@\n(the header could not be read)", s.stem];
    else
        self.info.stringValue = sel.count ? [NSString stringWithFormat:@"%lu saves selected", (unsigned long)sel.count]
                                          : [NSString stringWithFormat:@"%lu saves", (unsigned long)self.rows.count];
    self.sendCopy.enabled = self.sendMove.enabled = sel.count > 0;
}
- (void)addPlace:(id)sender {
    (void)sender;
    NSOpenPanel *op = [NSOpenPanel openPanel];
    op.canChooseDirectories = YES, op.canChooseFiles = NO, op.canCreateDirectories = YES;
    op.prompt = @"Add";
    op.message = @"A folder to keep saves in. It appears in the list, and saves can be copied or moved to and from it.";
    if ([op runModal] != NSModalResponseOK) return;
    NSString *p = op.URL.path;
    NSMutableArray *a = [added_folders() mutableCopy];
    if (![a containsObject:p]) [a addObject:p];
    set_added_folders(a);
    [self reload];
    for (NSUInteger i = 0; i < self.placeList.count; i++)
        if ([self.placeList[i][@"path"] isEqual:p])
            [self.places selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO];
}
- (void)removePlace:(id)sender {
    (void)sender;
    NSInteger i = self.places.selectedRow;
    if (i < 0 || (NSUInteger)i >= self.placeList.count || !self.placeList[(NSUInteger)i][@"added"]) return;
    NSMutableArray *a = [added_folders() mutableCopy];
    [a removeObject:self.placeList[(NSUInteger)i][@"path"]];   // only from the list: the folder and its saves stay
    set_added_folders(a);
    [self.places selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    [self reload];
}
// copy or move the selected saves, each with its co-saves; a save already in the folder (same .fos name) is left alone
- (void)transfer:(NSPopUpButton *)b move:(BOOL)move {
    NSString *dst = b.selectedItem.representedObject;
    [b selectItemAtIndex:0];
    NSArray<FO3Save *> *sel = [self selected];
    if (!dst || !sel.count) return;
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:dst withIntermediateDirectories:YES attributes:nil error:nil];
    int done = 0, there = 0, failed = 0;
    for (FO3Save *s in sel) {
        if ([fm fileExistsAtPath:[dst stringByAppendingPathComponent:s.path.lastPathComponent]]) {
            there++;
            continue;
        }
        BOOL ok = YES;
        for (NSString *f in save_files(s)) {
            NSString *to = [dst stringByAppendingPathComponent:f.lastPathComponent];
            ok &= move ? [fm moveItemAtPath:f toPath:to error:nil] : [fm copyItemAtPath:f toPath:to error:nil];
        }
        if (ok) done++;
        else failed++;
    }
    rt_log("[launcher] %s %d saves to %s (%d already there, %d failed)", move ? "moved" : "copied", done, dst.UTF8String,
           there, failed);
    if (there || failed) {
        NSAlert *a = [NSAlert new];
        a.messageText = [NSString stringWithFormat:@"%@ %d of %lu save%@.", move ? @"Moved" : @"Copied", done,
                                                   (unsigned long)sel.count, sel.count == 1 ? @"" : @"s"];
        NSMutableArray *why = [NSMutableArray new];
        if (there) [why addObject:[NSString stringWithFormat:@"%d already had a save of the same name there and %@ left as %@.",
                                                             there, there == 1 ? @"was" : @"were", there == 1 ? @"it was" : @"they were"]];
        if (failed) [why addObject:[NSString stringWithFormat:@"%d could not be %@ completely.", failed, move ? @"moved" : @"copied"]];
        a.informativeText = [why componentsJoinedByString:@" "];
        [a runModal];
    }
    [self reloadSaves];
}
- (void)doCopy:(NSPopUpButton *)b { [self transfer:b move:NO]; }
- (void)doMove:(NSPopUpButton *)b { [self transfer:b move:YES]; }
- (void)showInFinder:(id)sender {
    (void)sender;
    NSMutableArray<NSURL *> *urls = [NSMutableArray new];
    for (FO3Save *s in [self selected]) [urls addObject:[NSURL fileURLWithPath:s.path]];
    if (urls.count) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:urls];
    else if ([self dir]) {
        [NSFileManager.defaultManager createDirectoryAtPath:[self dir] withIntermediateDirectories:YES attributes:nil error:nil];
        [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:[self dir]]];
    }
}
- (void)trash:(id)sender {
    (void)sender;
    NSArray<FO3Save *> *sel = [self selected];
    if (!sel.count) return;
    NSAlert *a = [NSAlert new];
    a.messageText = sel.count == 1 ? [NSString stringWithFormat:@"Move “%@” to the Trash?", sel[0].stem]
                                   : [NSString stringWithFormat:@"Move %lu saves to the Trash?", (unsigned long)sel.count];
    a.informativeText = @"Their co-saves go with them. You can put them back from the Trash.";
    [a addButtonWithTitle:@"Move to Trash"];
    [a addButtonWithTitle:@"Cancel"];
    if ([a runModal] != NSAlertFirstButtonReturn) return;
    for (FO3Save *s in sel)
        for (NSString *f in save_files(s))
            [NSFileManager.defaultManager trashItemAtURL:[NSURL fileURLWithPath:f] resultingItemURL:nil error:nil];
    [self reloadSaves];
}
@end

int fo3_ask_game_dir(char *out, size_t n) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        [NSApp activateIgnoringOtherApps:YES];
        for (;;) {
            NSOpenPanel *p = [NSOpenPanel openPanel];
            p.canChooseDirectories = YES;
            p.canChooseFiles = NO;
            p.allowsMultipleSelection = NO;
            p.message = @"Choose your Fallout 3 folder (the one with Fallout3.exe and Data).";
            p.prompt = @"Choose";
            if ([p runModal] != NSModalResponseOK || !p.URL) return 0;
            NSString *dir = p.URL.path;
            if ([NSFileManager.defaultManager fileExistsAtPath:[dir stringByAppendingPathComponent:@"Fallout3.exe"]]) {
                snprintf(out, n, "%s", dir.fileSystemRepresentation);
                return 1;
            }
            NSAlert *a = [NSAlert new];
            a.messageText = @"That folder has no Fallout3.exe";
            a.informativeText =
                @"Choose the folder the game is installed in: the one that holds Fallout3.exe and the Data folder.";
            [a runModal];
        }
    }
}
int fo3_launcher(void) {
    @autoreleasepool {
        NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
        [d registerDefaults:@{
            @"FO3ShowLauncher" : @YES,
            @"FO3HavokFix" : @YES,
            @"FO3Upscaling" : @"Temporal",
            @"FO3RenderScale" : @"Quality (67%)"
        }];
        offer_copy_at_start();
        const char *env = getenv("FO3_LAUNCHER");
        BOOL show = env ? atoi(env) != 0
                        : [d boolForKey:@"FO3ShowLauncher"] || (NSEvent.modifierFlags & NSEventModifierFlagOption);
        NSString *prefsPath = [prefs_dir() stringByAppendingPathComponent:@"FalloutPrefs.ini"];
        NSString *iniPath = [prefs_dir() stringByAppendingPathComponent:@"Fallout.ini"];
        Lines *prefs = ini_load(prefsPath) ?: [@[ @"[Display]" ] mutableCopy];
        Lines *ini = ini_load(iniPath);
        NSString *applied = [d stringForKey:@"FO3Preset"];

        if (show) {
            [NSApplication sharedApplication];
            [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
            FO3Launcher *L = [FO3Launcher new];
            L.prefs = prefs, L.ini = ini, L.prefsPath = prefsPath, L.iniPath = iniPath;

            L.data = [NSPopUpButton new];
            [L.data addItemsWithTitles:@[ @"In the port's folder (userdata)", @"Application Support" ]];
            [L.data selectItemAtIndex:fo3_port_userdata()[0] && !strcmp(rt_data_dir, fo3_port_userdata()) ? 0 : 1];
            [L.data itemAtIndex:0].enabled = fo3_port_userdata()[0] != 0;
            L.data.autoenablesItems = NO;
            L.data.toolTip = [NSString stringWithFormat:@"Where Fallout.ini, saves and the mod load order are kept.\n%s\n%s",
                                                        fo3_port_userdata()[0] ? fo3_port_userdata() : "(no port folder)",
                                                        fo3_app_support_dir()];
            L.data.target = L;
            L.data.action = @selector(dataChanged:);
            L.data.enabled = getenv("FO3_DATA_DIR") == NULL;

            L.quality = [NSPopUpButton new];
            [L.quality addItemsWithTitles:presets()];
            [L.quality selectItemWithTitle:applied ?: @"High"];

            int sw = 1920, sh = 1080;
            rt_cocoa_screen_pixels(&sw, &sh);   // real pixels: a Retina display's full resolution
            int cw = [ini_get(prefs, @"Display", @"iSize W") intValue] ?: 1280,
                ch = [ini_get(prefs, @"Display", @"iSize H") intValue] ?: 720;
            static const int list[][2] = {{1280, 720},  {1280, 800},  {1366, 768},  {1440, 900},
                                          {1600, 900},  {1680, 1050}, {1920, 1080}, {1920, 1200},
                                          {2560, 1440}, {2560, 1600}, {3840, 2160}};
            NSMutableArray<NSString *> *res = [NSMutableArray new];
            for (size_t i = 0; i < sizeof list / sizeof *list; i++)
                if (list[i][0] <= sw && list[i][1] <= sh)
                    [res addObject:[NSString stringWithFormat:@"%d × %d", list[i][0], list[i][1]]];
            NSString *native = [NSString stringWithFormat:@"%d × %d", sw, sh],
                     *curr = [NSString stringWithFormat:@"%d × %d", cw, ch];
            if (![res containsObject:native]) [res addObject:native];
            L.resolution = [NSPopUpButton new];
            [L.resolution addItemsWithTitles:res];
            [L.resolution selectItemWithTitle:[res containsObject:curr] ? curr : native];

            // upscaling: the 3D scene rendered at a fraction of the resolution and enlarged with MetalFX; the HUD and
            // menus stay at full resolution
            L.upscale = [NSPopUpButton new];
            [L.upscale addItemsWithTitles:@[ @"Off", @"MetalFX Spatial", @"MetalFX Temporal" ]];
            NSString *up = [d stringForKey:@"FO3Upscaling"];
            [L.upscale selectItemAtIndex:[up isEqual:@"Off"] ? 0 : [up isEqual:@"Spatial"] ? 1 : 2];
            L.scale = [NSPopUpButton new];
            [L.scale addItemsWithTitles:@[
                @"Ultra Quality (77%)", @"Quality (67%)", @"Balanced (58%)", @"Performance (50%)"
            ]];
            [L.scale selectItemWithTitle:[d stringForKey:@"FO3RenderScale"]];
            if (!L.scale.selectedItem) [L.scale selectItemAtIndex:1];
            L.mode = [NSPopUpButton new];
            [L.mode addItemsWithTitles:@[ @"Windowed", @"Fullscreen" ]];
            [L.mode selectItemAtIndex:[ini_get(prefs, @"Display", @"bFull Screen") intValue] ? 1 : 0];

            NSString *pi = ini_get(prefs, @"Display", @"iPresentInterval")
                               ?: (ini ? ini_get(ini, @"Display", @"iPresentInterval") : nil);
            L.vsync = check(@"VSync (frame rate capped at the display's refresh rate)", pi ? [pi intValue] != 0 : YES);
            L.gamemode =
                check(@"Game Mode (macOS full screen; macOS then holds the frame rate at the display's refresh rate)",
                      [d boolForKey:@"FO3GameMode"]);
            L.havok = check(@"High frame rate fixes (game clock and Havok physics above 60 fps)",
                            [d boolForKey:@"FO3HavokFix"]);
            L.show = check(@"Show this window at startup (otherwise hold Option while launching)",
                           [d boolForKey:@"FO3ShowLauncher"]);

            NSGridView *grid = [NSGridView gridViewWithViews:@[
                @[ label(@"Quality:"), L.quality ],
                @[ label(@"Resolution:"), L.resolution ],
                @[ label(@"Display:"), L.mode ],
                @[ label(@"Upscaling:"), L.upscale ],
                @[ label(@"Render scale:"), L.scale ],
                @[ label(@"Settings and saves:"), L.data ],
                @[ NSGridCell.emptyContentView, L.vsync ],
                @[ NSGridCell.emptyContentView, L.gamemode ],
                @[ NSGridCell.emptyContentView, L.havok ],
                @[ NSGridCell.emptyContentView, L.show ],
            ]];
            grid.rowSpacing = 10;
            grid.columnSpacing = 8;
            [grid columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing;
            [grid rowAtIndex:6].topPadding = 6;

            NSButton *quit = [NSButton buttonWithTitle:@"Quit" target:L action:@selector(quit:)];
            quit.keyEquivalent = @"\033";
            NSButton *play = [NSButton buttonWithTitle:@"Play" target:L action:@selector(play:)];
            play.keyEquivalent = @"\r";
            NSStackView *buttons = [NSStackView stackViewWithViews:@[ quit, play ]];
            NSTextField *title = [NSTextField labelWithString:@"Fallout 3"];
            title.font = [NSFont boldSystemFontOfSize:18];
            NSTextField *note = [NSTextField
                labelWithString:
                    @"Quality presets replace your graphics settings with the game's own Low to Ultra (VeryHigh.ini) values."];
            note.font = [NSFont systemFontOfSize:11];
            note.textColor = NSColor.secondaryLabelColor;
            // the settings keep their size at the top of the tab; a larger window adds empty space below them
            for (int o = 0; o < 2; o++)
                [grid setContentHuggingPriority:NSLayoutPriorityRequired - 1 forOrientation:(NSLayoutConstraintOrientation)o];
            NSView *spacer = [NSView new];
            NSStackView *settings = [NSStackView stackViewWithViews:@[ grid, note, spacer ]];
            settings.orientation = NSUserInterfaceLayoutOrientationVertical;
            settings.alignment = NSLayoutAttributeLeading;
            settings.spacing = 14;
            settings.edgeInsets = NSEdgeInsetsMake(14, 12, 12, 12);
            fill(spacer, settings, YES);

            // INI
            FO3Ini *inis = [[FO3Ini alloc] initWithPrefs:prefs ini:ini];
            NSTableView *it = [NSTableView new];
            [it addTableColumn:column(@"file", @"File", 110, NO)];
            [it addTableColumn:column(@"section", @"Section", 100, NO)];
            [it addTableColumn:column(@"key", @"Setting", 190, NO)];
            [it addTableColumn:column(@"value", @"Value", 120, YES)];
            it.dataSource = inis;
            it.delegate = inis;
            it.usesAlternatingRowBackgroundColors = YES;
            inis.table = it;
            NSSearchField *search = [NSSearchField new];
            search.placeholderString = @"Filter settings";
            search.delegate = inis;
            NSTextField *inote = [NSTextField
                labelWithString:@"Double-click a value to change it. Saved to My Games/Fallout3 when you press Play."];
            inote.font = [NSFont systemFontOfSize:11];
            inote.textColor = NSColor.secondaryLabelColor;
            NSScrollView *its = scrolled(it, 260);
            NSStackView *iniView = [NSStackView stackViewWithViews:@[ search, its, inote ]];
            iniView.orientation = NSUserInterfaceLayoutOrientationVertical;
            iniView.alignment = NSLayoutAttributeLeading;
            iniView.edgeInsets = NSEdgeInsetsMake(12, 12, 12, 12);
            fill(search, iniView, NO);
            fill(its, iniView, YES);

            // Saves
            FO3Saves *saves = [FO3Saves new];
            L.saves = saves;
            NSTableView *pt = [NSTableView new];
            [pt addTableColumn:column(@"place", @"Save folders", 150, NO)];
            pt.dataSource = saves;
            pt.delegate = saves;
            saves.places = pt;
            NSScrollView *ps = scrolled(pt, 170);
            for (NSLayoutConstraint *k in ps.constraints)
                if (k.firstAttribute == NSLayoutAttributeWidth) k.active = NO;
            [ps.widthAnchor constraintEqualToConstant:160].active = YES;
            NSButton *addp = [NSButton buttonWithTitle:@"+" target:saves action:@selector(addPlace:)];
            NSButton *remp = [NSButton buttonWithTitle:@"−" target:saves action:@selector(removePlace:)];
            addp.toolTip = @"Add a folder to keep saves in";
            remp.toolTip = @"Remove the folder from this list (its saves stay where they are)";
            saves.removePlace = remp;
            NSStackView *pbuttons = [NSStackView stackViewWithViews:@[ addp, remp ]];
            NSStackView *pside = [NSStackView stackViewWithViews:@[ ps, pbuttons ]];
            pside.orientation = NSUserInterfaceLayoutOrientationVertical;
            pside.alignment = NSLayoutAttributeLeading;
            pside.distribution = NSStackViewDistributionFill;
            [ps setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];

            NSTableView *st = [NSTableView new];
            [st addTableColumn:column(@"name", @"Character", 80, NO)];
            [st addTableColumn:column(@"level", @"Level", 38, NO)];
            [st addTableColumn:column(@"location", @"Location", 120, NO)];
            [st addTableColumn:column(@"played", @"Played", 56, NO)];
            [st addTableColumn:column(@"date", @"Saved", 120, NO)];
            st.allowsMultipleSelection = YES;
            st.usesAlternatingRowBackgroundColors = YES;
            st.dataSource = saves;
            st.delegate = saves;
            saves.table = st;
            NSScrollView *ss = scrolled(st, 170);
            for (NSLayoutConstraint *k in ss.constraints)
                if (k.firstAttribute == NSLayoutAttributeWidth) k.active = NO;
            [ss.widthAnchor constraintGreaterThanOrEqualToConstant:420].active = YES;
            NSStackView *top = [NSStackView stackViewWithViews:@[ pside, ss ]];
            top.alignment = NSLayoutAttributeTop;
            top.distribution = NSStackViewDistributionFill;
            [ss setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
            [pside.bottomAnchor constraintEqualToAnchor:top.bottomAnchor].active = YES;
            [ss.bottomAnchor constraintEqualToAnchor:top.bottomAnchor].active = YES;

            saves.preview = [NSImageView new];
            saves.preview.imageScaling = NSImageScaleProportionallyUpOrDown;
            saves.preview.translatesAutoresizingMaskIntoConstraints = NO;
            [saves.preview.widthAnchor constraintEqualToConstant:224].active = YES;
            [saves.preview.heightAnchor constraintEqualToConstant:126].active = YES;
            saves.info = [NSTextField wrappingLabelWithString:@""];
            saves.info.font = [NSFont systemFontOfSize:12];
            saves.info.textColor = NSColor.secondaryLabelColor;
            saves.sendCopy = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:YES];
            [saves.sendCopy addItemWithTitle:@"Copy To"];
            saves.sendCopy.target = saves, saves.sendCopy.action = @selector(doCopy:);
            saves.sendMove = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:YES];
            [saves.sendMove addItemWithTitle:@"Move To"];
            saves.sendMove.target = saves, saves.sendMove.action = @selector(doMove:);
            NSStackView *sbuttons = [NSStackView stackViewWithViews:@[
                saves.sendCopy, saves.sendMove,
                [NSButton buttonWithTitle:@"Show in Finder" target:saves action:@selector(showInFinder:)],
                [NSButton buttonWithTitle:@"Move to Trash…" target:saves action:@selector(trash:)],
            ]];
            NSStackView *sside = [NSStackView stackViewWithViews:@[ saves.info, sbuttons ]];
            sside.orientation = NSUserInterfaceLayoutOrientationVertical;
            sside.alignment = NSLayoutAttributeLeading;
            NSStackView *sbottom = [NSStackView stackViewWithViews:@[ saves.preview, sside ]];
            sbottom.alignment = NSLayoutAttributeTop;
            NSTextField *snote = [NSTextField
                labelWithString:@"The game loads saves from the folder marked (game). Copy or move saves there to play them."];
            snote.font = [NSFont systemFontOfSize:11];
            snote.textColor = NSColor.secondaryLabelColor;
            NSStackView *savesView = [NSStackView stackViewWithViews:@[ top, sbottom, snote ]];
            savesView.orientation = NSUserInterfaceLayoutOrientationVertical;
            savesView.alignment = NSLayoutAttributeLeading;
            savesView.edgeInsets = NSEdgeInsetsMake(12, 12, 12, 12);
            fill(top, savesView, YES);
            [saves reload];

            NSTabView *tabs = [NSTabView new];
            NSArray *tabViews = @[ settings, savesView, iniView ], *tabNames = @[ @"Settings", @"Saves", @"INI" ];
            // Each tab's view sits in a container the tab view sizes, pinned to all its edges, so it follows the window
            // (the tab view sizes only the view it holds, by its frame); the tab view is never smaller than the largest
            // tab's contents
            CGFloat minw = 580, minh = 0;
            for (NSUInteger i = 0; i < tabViews.count; i++) {
                NSStackView *v = tabViews[i];
                NSSize fit = v.fittingSize;
                minw = MAX(minw, fit.width), minh = MAX(minh, fit.height);
                NSView *box = [NSView new];
                box.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
                v.translatesAutoresizingMaskIntoConstraints = NO;
                [box addSubview:v];
                [NSLayoutConstraint activateConstraints:@[
                    [v.leadingAnchor constraintEqualToAnchor:box.leadingAnchor],
                    [v.trailingAnchor constraintEqualToAnchor:box.trailingAnchor],
                    [v.topAnchor constraintEqualToAnchor:box.topAnchor],
                    [v.bottomAnchor constraintEqualToAnchor:box.bottomAnchor],
                ]];
                NSTabViewItem *ti = [NSTabViewItem tabViewItemWithViewController:[NSViewController new]];
                ti.viewController.view = box;
                ti.label = tabNames[i];
                [tabs addTabViewItem:ti];
            }
            tabs.translatesAutoresizingMaskIntoConstraints = NO;
            [tabs.widthAnchor constraintGreaterThanOrEqualToConstant:minw + 20].active = YES;
            [tabs.heightAnchor constraintGreaterThanOrEqualToConstant:minh + 40].active = YES;   // with the tab strip

            NSStackView *stack = [NSStackView stackViewWithViews:@[ title, tabs, buttons ]];
            stack.orientation = NSUserInterfaceLayoutOrientationVertical;
            stack.alignment = NSLayoutAttributeLeading;
            stack.spacing = 14;
            stack.edgeInsets = NSEdgeInsetsMake(20, 24, 20, 24);
            buttons.translatesAutoresizingMaskIntoConstraints = NO;
            [buttons.trailingAnchor constraintEqualToAnchor:stack.trailingAnchor constant:-24].active = YES;
            fill(tabs, stack, YES);

            L.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 640, 480)
                                                   styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                             NSWindowStyleMaskResizable
                                                     backing:NSBackingStoreBuffered
                                                       defer:NO];
            L.window.title = @"Fallout 3";
            L.window.contentView = stack;
            L.window.delegate = (id<NSWindowDelegate>)L;
            [stack layoutSubtreeIfNeeded];
            L.window.contentMinSize = stack.fittingSize;   // no smaller than everything at its smallest
            [L.window center];
            L.window.frameAutosaveName = @"FO3Launcher";   // the size and place it was left at, next time
            [L.window makeKeyAndOrderFront:nil];
            [NSApp activateIgnoringOtherApps:YES];
            NSModalResponse r = [NSApp runModalForWindow:L.window];
            [L.window orderOut:nil];
            if (r != NSModalResponseOK) return 0;

            NSString *preset = L.quality.titleOfSelectedItem;
            if (![preset isEqual:applied] || L.fresh) {
                NSString *pf = preset_file(preset);
                Lines *pl = pf ? ini_load(pf) : nil;
                if (pl) {
                    ini_merge(L.prefs, pl);
                    [d setObject:preset forKey:@"FO3Preset"];
                    rt_log("[launcher] quality %s (%s)", preset.UTF8String, pf.lastPathComponent.UTF8String);
                } else
                    rt_log("[launcher] no preset file for %s in the game folder", preset.UTF8String);
            }
            NSUInteger edits = [inis applyToPrefs:L.prefs ini:L.ini];
            if (edits) rt_log("[launcher] %lu INI settings changed", (unsigned long)edits);
            NSArray<NSString *> *wh = [L.resolution.titleOfSelectedItem componentsSeparatedByString:@" × "];
            NSDictionary<NSString *, NSString *> *disp = @{
                @"iSize W" : wh[0],
                @"iSize H" : wh[1],
                @"bFull Screen" : L.mode.indexOfSelectedItem == 1 ? @"1" : @"0",
                @"iPresentInterval" : L.vsync.state == NSControlStateValueOn ? @"1" : @"0",
            };
            for (NSString *k in disp) {
                ini_set(L.prefs, @"Display", k, disp[k]);
                if (L.ini) ini_set(L.ini, @"Display", k, disp[k]);
            }
            ini_save(L.prefs, L.prefsPath);
            if (L.ini) ini_save(L.ini, L.iniPath);
            [d setBool:L.havok.state == NSControlStateValueOn forKey:@"FO3HavokFix"];
            [d setBool:L.gamemode.state == NSControlStateValueOn forKey:@"FO3GameMode"];
            [d setObject:@[ @"Off", @"Spatial", @"Temporal" ][(NSUInteger)L.upscale.indexOfSelectedItem]
                  forKey:@"FO3Upscaling"];
            [d setObject:L.scale.titleOfSelectedItem forKey:@"FO3RenderScale"];
            [d setBool:L.show.state == NSControlStateValueOn forKey:@"FO3ShowLauncher"];
            rt_log("[launcher] %s x %s, %s, vsync %s", wh[0].UTF8String, wh[1].UTF8String,
                   L.mode.titleOfSelectedItem.UTF8String, disp[@"iPresentInterval"].UTF8String);
        }
        if (![d boolForKey:@"FO3HavokFix"] && !getenv("FO3_FPS_FIX")) setenv("FO3_FPS_FIX", "0", 1);
        // Game Mode off (the default): fullscreen is a window covering the screen, which macOS does not count as a game in
        // full screen, so Game Mode stays off and the frame rate is not held at the display's refresh rate
        if (![d boolForKey:@"FO3GameMode"] && !getenv("RT_BORDERLESS_FULLSCREEN"))
            setenv("RT_BORDERLESS_FULLSCREEN", "1", 1);
        // upscaling -> the renderer's settings (variables already set win: testing)
        if (!getenv("RT_RENDER_SCALE")) {
            NSString *up = [d stringForKey:@"FO3Upscaling"], *sc = [d stringForKey:@"FO3RenderScale"];
            float k = [sc hasPrefix:@"Ultra"]         ? 0.77f
                      : [sc hasPrefix:@"Balanced"]    ? 0.58f
                      : [sc hasPrefix:@"Performance"] ? 0.5f
                                                      : 0.67f;
            char v[16];
            snprintf(v, sizeof v, "%.2f", [up isEqual:@"Off"] ? 1.0f : k);
            setenv("RT_RENDER_SCALE", v, 1);
            if ([up isEqual:@"Spatial"] && !getenv("RT_TAA")) setenv("RT_TAA", "0", 1);
            rt_log("[launcher] upscaling %s, render scale %s", up.UTF8String, v);
        }
        return 1;
    }
}
