/* macOS: the app bundle, its folders and the menu bar (see macos.h). */
#import <Cocoa/Cocoa.h>
#import <QuartzCore/CAMetalLayer.h>

#include "macos.h"
#include "emu.h"
#include "library.h"
#include "paths.h"
#include "ui.h"

#include <SDL.h>
#include <SDL_syswm.h>
#if __has_include("../deps/SDL2/src/events/scancodes_darwin.h")
#include "../deps/SDL2/src/events/scancodes_darwin.h" /* (the Mac key code -> SDL scancode table: Settings › Controls) */
#define HAVE_DARWIN_TABLE 1
#endif
#include <math.h>
#include <string.h>

static Config* mcfg;

/* ------------------------------------------------------------- folders */

void macos_resource_dir(char* out, size_t n) {
	@autoreleasepool {
		NSBundle* b = [NSBundle mainBundle];
		NSString* dir = [b.bundlePath hasSuffix:@".app"] ? b.resourcePath : b.executablePath.stringByDeletingLastPathComponent;
		snprintf(out, n, "%s", dir ? dir.fileSystemRepresentation : ".");
	}
}

/* config.ini's value for key (GB App Builder's game apps write it: mGBA's
 * key = value lines), or nil */
static NSString* ini_value(NSString* path, NSString* key) {
	NSString* text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
	NSString* found = nil;
	for (NSString* line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
		NSRange eq = [line rangeOfString:@"="];
		if (eq.location == NSNotFound) continue;
		NSString* k = [[line substringToIndex:eq.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
		if ([k isEqualToString:key]) {
			found = [[line substringFromIndex:eq.location + 1] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
		}
	}
	return found.length ? found : nil;
}

void macos_setup(Config* cfg, const char* resDir, char* dataDir, size_t n) {
	mcfg = cfg;
	@autoreleasepool {
		NSString* res = @(resDir);
		NSFileManager* fm = NSFileManager.defaultManager;
		NSString* support = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
		if (!support) support = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support"];

		/* a game's app (GB App Builder): Game/game.json names the ROM and the data folder */
		NSData* json = [NSData dataWithContentsOfFile:[res stringByAppendingPathComponent:@"Game/game.json"]];
		NSDictionary* game = json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:nil] : nil;
		if (![game isKindOfClass:NSDictionary.class]) game = nil;
		NSString* romFile = [game[@"romFile"] isKindOfClass:NSString.class] ? game[@"romFile"] : nil;
		NSString* folder = [game[@"dataFolder"] isKindOfClass:NSString.class] ? game[@"dataFolder"] : nil;
		/* the builder's folder in Application Support: GB App Builder's "mGBA Games", or game.json's
		   dataRoot (Yoshi writes "Yoshi") */
		NSString* root = [game[@"dataRoot"] isKindOfClass:NSString.class] && [game[@"dataRoot"] length] && ![game[@"dataRoot"] containsString:@"/"] ? game[@"dataRoot"] : @"mGBA Games";

		NSString* base;  /* the app's own folder */
		NSString* data;  /* GBA DS's data folder */
		if (romFile && folder.length) {
			base = [[support stringByAppendingPathComponent:root] stringByAppendingPathComponent:folder];
			data = [base stringByAppendingPathComponent:@"GBA DS"];
			if (!cfg->rom[0]) snprintf(cfg->rom, sizeof(cfg->rom), "%s", [[res stringByAppendingPathComponent:@"Game"] stringByAppendingPathComponent:romFile].fileSystemRepresentation);
			/* battery saves: where the game's GB Player app keeps them (the same file) */
			if (!cfg->saveDir[0]) {
				/* (as GB Player: the player's config.ini, over the app's defaults.ini, over saves/) */
				NSString* saves = ini_value([base stringByAppendingPathComponent:@"config.ini"], @"savegamePath");
				if (!saves) saves = ini_value([res stringByAppendingPathComponent:@"Game/defaults.ini"], @"savegamePath");
				if (!saves) saves = [base stringByAppendingPathComponent:@"saves"];
				snprintf(cfg->saveDir, sizeof(cfg->saveDir), "%s", saves.fileSystemRepresentation);
			}
		} else {
			base = data = [support stringByAppendingPathComponent:@"GBA DS"];
			if (!strcmp(cfg->romDir, "/storage/roms/gba")) {
				NSString* roms = [data stringByAppendingPathComponent:@"roms"];
				[fm createDirectoryAtPath:roms withIntermediateDirectories:YES attributes:nil error:nil];
				snprintf(cfg->romDir, sizeof(cfg->romDir), "%s", roms.fileSystemRepresentation);
			}
		}
		/* a relative ROM (on the command line): from the resource folder */
		if (cfg->rom[0] && cfg->rom[0] != '/' && ![fm fileExistsAtPath:@(cfg->rom)]) {
			NSString* p = [res stringByAppendingPathComponent:@(cfg->rom)];
			snprintf(cfg->rom, sizeof(cfg->rom), "%s", p.fileSystemRepresentation);
		}
		if (cfg->dataDir[0]) data = [@(cfg->dataDir) stringByExpandingTildeInPath];
		if (!cfg->screenshotDir[0] || !strncmp(cfg->screenshotDir, "/storage/", 9)) {
			snprintf(cfg->screenshotDir, sizeof(cfg->screenshotDir), "%s", [base stringByAppendingPathComponent:@"screenshots"].fileSystemRepresentation);
		}
		[fm createDirectoryAtPath:data withIntermediateDirectories:YES attributes:nil error:nil];
		if (cfg->saveDir[0]) [fm createDirectoryAtPath:@(cfg->saveDir) withIntermediateDirectories:YES attributes:nil error:nil];
		snprintf(dataDir, n, "%s", data.fileSystemRepresentation);
		/* a game's app with a GBA BIOS (GB App Builder puts the user's in Resources/BIOS): GBA DS's own
		   data folder gets a copy (bios/gba_bios.bin, where it looks), and on a first run it is used */
		NSString* bios = [res stringByAppendingPathComponent:@"BIOS/gba_bios.bin"];
		if (romFile && [fm fileExistsAtPath:bios]) {
			NSString* dir = [data stringByAppendingPathComponent:@"bios"];
			NSString* dest = [dir stringByAppendingPathComponent:@"gba_bios.bin"];
			BOOL firstRun = ![fm fileExistsAtPath:[data stringByAppendingPathComponent:@"states"]];
			if (![fm fileExistsAtPath:dest]) {
				[fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
				[fm copyItemAtPath:bios toPath:dest error:nil];
			}
			/* (only on a first run: states saved without a BIOS don't load with one) kept in library.cfg, where
			   Settings › Emulation changes it */
			if (firstRun) {
				cfg->gbaBios = true;
				NSString* states = [data stringByAppendingPathComponent:@"states"];
				[fm createDirectoryAtPath:states withIntermediateDirectories:YES attributes:nil error:nil];
				const char* kv[1][2] = { { "gba_bios", "1" } };
				config_kv_update([states stringByAppendingPathComponent:@"library.cfg"].fileSystemRepresentation, "# written by the game list", 1, kv);
			}
		}
		/* no updates (the app is replaced as a whole) */
		cfg->updateCheck = false;
		macos_settle_layout(cfg);
	}
}

void macos_settle_layout(Config* cfg) {
	/* the dual layout on a Mac: one window, the screens stacked or side by side */
	if (strcmp(cfg->layout, "single") && strcmp(cfg->layout, "span-v") && strcmp(cfg->layout, "span-h")) snprintf(cfg->layout, sizeof(cfg->layout), "span-v");
}

bool macos_window_fullscreen(SDL_Window* win) {
	SDL_SysWMinfo wm;
	SDL_VERSION(&wm.version);
	if (!win || !SDL_GetWindowWMInfo(win, &wm) || wm.subsystem != SDL_SYSWM_COCOA) return false;
	return (wm.info.cocoa.window.styleMask & NSWindowStyleMaskFullScreen) != 0;
}

void macos_renderer_opaque(SDL_Renderer* ren) {
	CAMetalLayer* layer = (__bridge CAMetalLayer*) SDL_RenderGetMetalLayer(ren);
	if (layer) {
		layer.opaque = YES;
		return;
	}
	/* (OpenGL: the window's content view is opaque) */
	SDL_Window* win = SDL_RenderGetWindow(ren);
	SDL_SysWMinfo wm;
	SDL_VERSION(&wm.version);
	if (win && SDL_GetWindowWMInfo(win, &wm) && wm.subsystem == SDL_SYSWM_COCOA) {
		wm.info.cocoa.window.opaque = YES;
	}
}

/* ------------------------------------------------------------- window */

static NSWindow* gameWindow;
static bool manualPause, gamePaused;

void macos_pref_save(const char* key, const char* value) {
	if (!mcfg || !mcfg->stateDir[0]) return;
	char path[1100];
	snprintf(path, sizeof(path), "%s/prefs.cfg", mcfg->stateDir);
	const char* kv[1][2] = { { key, value } };
	config_kv_update(path, "# written by gba-ds's menus; overrides gba-ds.cfg", 1, kv);
}

bool macos_hold(void) {
	return manualPause || (mcfg && mcfg->macPauseInactive && !NSApp.active);
}

static void window_tick(void);

void macos_game_paused(bool paused) {
	gamePaused = paused;
	window_tick();
}

/* the window's shape for the layout (the picture's, at any scale) */
static NSSize layout_shape(void) {
	int w, h;
	ui_layout_window_size(mcfg ? mcfg->layout : "single", 1, &w, &h);
	return NSMakeSize(w, h);
}

static const NSWindowStyleMask titledMask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                                            NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView;

@interface GBADSWindowKeeper : NSObject
- (void)tick:(NSTimer*)t;
- (void)showTitle:(BOOL)on;
- (void)toggleFullScreen;
@end

@implementation GBADSWindowKeeper {
	CFAbsoluteTime topSince, mouseMovedAt;
	NSPoint lastMouse;
	BOOL titleShown, pointerHidden;
	int borderless; /* -1: not applied yet */
	int aspectLocked;
	char aspectLayout[16];
	id<NSObject> awake, fullScreenActivity;
	NSRect beforeFullScreen; /* the window's frame, put back after full screen */
	int restoreTicks;
	BOOL wasFullScreen;
	NSSize shapeBefore; /* the layout's shape when full screen began */
}

- (instancetype)init {
	if ((self = [super init])) {
		borderless = aspectLocked = -1;
	}
	return self;
}

- (BOOL)fullScreen {
	return (gameWindow.styleMask & NSWindowStyleMaskFullScreen) != 0;
}

- (BOOL)isBorderless {
	return (gameWindow.styleMask & NSWindowStyleMaskTitled) == 0;
}


/* the title bar over the picture: its title and buttons shown or not */
- (void)showTitle:(BOOL)on {
	titleShown = on;
	gameWindow.titleVisibility = on ? NSWindowTitleVisible : NSWindowTitleHidden;
	for (NSNumber* b in @[ @(NSWindowCloseButton), @(NSWindowMiniaturizeButton), @(NSWindowZoomButton) ])
		[gameWindow standardWindowButton:b.integerValue].hidden = !on;
}

/* a new style mask, the picture (the content) kept where it is and as big */
- (void)setMask:(NSWindowStyleMask)mask {
	NSRect content = [gameWindow contentRectForFrameRect:gameWindow.frame];
	gameWindow.styleMask = mask;
	[gameWindow setFrame:[gameWindow frameRectForContentRect:content] display:YES];
}

- (void)applyBorderless:(BOOL)on {
	if (self.fullScreen) return;
	borderless = on;
	if (on) {
		[self setMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskResizable];
		gameWindow.level = NSFloatingWindowLevel;
		gameWindow.hasShadow = YES;
		gameWindow.movableByWindowBackground = YES;
	} else {
		[self setMask:titledMask];
		gameWindow.level = NSNormalWindowLevel;
		gameWindow.movableByWindowBackground = NO;
		gameWindow.titlebarAppearsTransparent = YES;
		[self showTitle:NO];
	}
	[gameWindow makeKeyAndOrderFront:nil];
	aspectLocked = -1;
}

- (void)applyAspect {
	bool lock = mcfg && mcfg->macLockAspect;
	const char* lay = mcfg ? mcfg->layout : "single";
	if (lock == aspectLocked && !strcmp(lay, aspectLayout)) return;
	aspectLocked = lock;
	snprintf(aspectLayout, sizeof(aspectLayout), "%s", lay);
	if (lock) gameWindow.contentAspectRatio = layout_shape();
	else gameWindow.contentResizeIncrements = NSMakeSize(1, 1); /* (cancels the aspect ratio) */
}

- (void)tick:(NSTimer*)t {
	if (!gameWindow || !mcfg) return;
	if (mcfg->macBorderless != borderless && !self.fullScreen) [self applyBorderless:mcfg->macBorderless];
	if (!self.fullScreen && !self.isBorderless && gameWindow.styleMask != titledMask) {
		/* (SDL puts its own style back after full screen: the title bar over the picture again; the frame
		   macOS gave back is the window's from before full screen, so it is kept) */
		gameWindow.styleMask = titledMask;
		if (!NSIsEmptyRect(beforeFullScreen)) [gameWindow setFrame:beforeFullScreen display:YES];
		gameWindow.titlebarAppearsTransparent = YES;
		[self showTitle:NO];
		aspectLocked = -1;
	}
	/* full screen in and out (seen here: SDL is the window's delegate) */
	BOOL fs = self.fullScreen;
	if (fs != wasFullScreen) {
		wasFullScreen = fs;
		if (fs) [self enteredFullScreen];
		else [self exitedFullScreen];
	}
	if (!fs && restoreTicks == 0 && !self.isBorderless && gameWindow.styleMask == titledMask) beforeFullScreen = gameWindow.frame;
	if (restoreTicks > 0 && !fs) {
		if (--restoreTicks == 0) beforeFullScreen = NSZeroRect;
		else if (!NSEqualRects(gameWindow.frame, beforeFullScreen)) [gameWindow setFrame:beforeFullScreen display:YES];
	}
	[self applyAspect];
	CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
	NSPoint m = NSEvent.mouseLocation;
	BOOL moved = !NSEqualPoints(m, lastMouse);
	lastMouse = m;
	if (moved) mouseMovedAt = now, pointerHidden = NO;
	if (self.fullScreen) {
		/* the pointer hides 2 s after the mouse stops, until it moves */
		if (!pointerHidden && now - mouseMovedAt > 2 && NSApp.active) {
			[NSCursor setHiddenUntilMouseMoves:YES];
			pointerHidden = YES;
		}
	} else if (!self.isBorderless) {
		/* the title bar: shown while the mouse is in the window's top strip, hidden 2 s after it leaves */
		NSRect f = gameWindow.frame;
		BOOL inTop = NSApp.active && NSPointInRect(m, f) && m.y > NSMaxY(f) - 28;
		if (inTop) {
			topSince = now;
			if (!titleShown) [self showTitle:YES];
		} else if (titleShown && now - topSince > 2) {
			[self showTitle:NO];
		}
	}
	/* the display kept awake while a game runs in a visible window */
	BOOL playing = mcfg->macKeepAwake && !gamePaused && !macos_hold() && gameWindow.visible && !gameWindow.miniaturized && !NSApp.hidden;
	if (playing && !awake) {
		awake = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityIdleDisplaySleepDisabled | NSActivityIdleSystemSleepDisabled
		                                                     reason:@"Playing a game"];
	} else if (!playing && awake) {
		[NSProcessInfo.processInfo endActivity:awake];
		awake = nil;
	}
}

- (void)toggleFullScreen {
	if (self.isBorderless) {
		/* full screen needs a titled window: borderless goes off, as in GB Player */
		mcfg->macBorderless = false;
		macos_pref_save("mac_borderless", "0");
		[self applyBorderless:NO];
	}
	[gameWindow toggleFullScreen:nil];
}

- (void)enteredFullScreen {
	shapeBefore = layout_shape();
	[self showTitle:YES]; /* (full screen shows the title bar with the menu bar) */
	if (!fullScreenActivity)
		fullScreenActivity = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiated | NSActivityLatencyCritical
		                                                                  reason:@"Playing a game in full screen"];
}

- (void)exitedFullScreen {
	if (fullScreenActivity) [NSProcessInfo.processInfo endActivity:fullScreenActivity];
	fullScreenActivity = nil;
	[self showTitle:NO];
	aspectLocked = -1;
	restoreTicks = 10; /* (about a second: SDL sets its own size as it leaves full screen) */
	NSSize shape = layout_shape();
	if (!NSIsEmptyRect(beforeFullScreen) && !NSEqualSizes(shape, shapeBefore) && shapeBefore.height > 0) {
		/* the layout changed in full screen: the window at its old scale, in the new shape, its top left kept */
		CGFloat scale = beforeFullScreen.size.height / shapeBefore.height;
		NSRect r = beforeFullScreen;
		r.size = NSMakeSize(round(shape.width * scale), round(shape.height * scale));
		r.origin.y = NSMaxY(beforeFullScreen) - r.size.height;
		beforeFullScreen = r;
	}
}
@end

static GBADSWindowKeeper* keeper;

/* (from the game loop, each frame: SDL's event pump gives a timer no turn) */
static void window_tick(void) {
	static CFAbsoluteTime last;
	CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
	if (!keeper || now - last < 0.1) return;
	last = now;
	@autoreleasepool {
		[keeper tick:nil];
	}
}

void macos_window_setup(SDL_Window* win) {
	SDL_SysWMinfo wm;
	SDL_VERSION(&wm.version);
	if (!win || !SDL_GetWindowWMInfo(win, &wm) || wm.subsystem != SDL_SYSWM_COCOA) return;
	@autoreleasepool {
		gameWindow = wm.info.cocoa.window;
		gameWindow.backgroundColor = NSColor.blackColor;
		gameWindow.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
		gameWindow.collectionBehavior |= NSWindowCollectionBehaviorFullScreenPrimary;
		gameWindow.titlebarAppearsTransparent = YES;
		keeper = [GBADSWindowKeeper new];
		if (!(mcfg && mcfg->macBorderless)) {
			/* the title bar over the picture, hidden until the mouse comes to it */
			NSRect content = [gameWindow contentRectForFrameRect:gameWindow.frame];
			gameWindow.styleMask = titledMask;
			[gameWindow setFrame:[gameWindow frameRectForContentRect:content] display:YES];
			[keeper showTitle:NO];
		}
		[keeper tick:nil];
	}
}

/* ------------------------------------------------------------- music filter */

/* (GB App Builder's mgba_bridge.c, the same filter) */
#define FILTER_STAGES 4
typedef struct {
	double b0, b1, b2, a1, a2;
	double z1[2], z2[2];
} Biquad;
static struct {
	unsigned mixRate, deviceRate;
	bool lowPass;
	Biquad stages[FILTER_STAGES];
	double dcIn[2], dcOut[2];
} flt;

void macos_audio_filter_reset(void) {
	memset(&flt, 0, sizeof(flt));
}

/* Butterworth: the poles of an 8th-order low-pass as four biquads (RBJ cookbook form), Q = 1 / (2 sin((2k+1)pi/16)) */
static void filter_tune(unsigned mixRate, unsigned deviceRate) {
	flt.mixRate = mixRate;
	flt.deviceRate = deviceRate;
	double cutoff = mixRate * 0.45;
	flt.lowPass = cutoff < 20000.0 && cutoff < deviceRate * 0.45; /* (above that the resampler has done it) */
	fprintf(stderr, "music filter: mix rate %u Hz, %s\n", mixRate, flt.lowPass ? "low-pass on" : "DC blocker only");
	if (!flt.lowPass) return;
	double w0 = 2.0 * M_PI * cutoff / deviceRate, cosw = cos(w0);
	for (int i = 0; i < FILTER_STAGES; ++i) {
		double q = 1.0 / (2.0 * sin((2 * i + 1) * M_PI / (4 * FILTER_STAGES)));
		double alpha = sin(w0) / (2.0 * q), a0 = 1.0 + alpha;
		Biquad* s = &flt.stages[i];
		s->b0 = (1.0 - cosw) / 2.0 / a0;
		s->b1 = (1.0 - cosw) / a0;
		s->b2 = s->b0;
		s->a1 = -2.0 * cosw / a0;
		s->a2 = (1.0 - alpha) / a0;
		/* (the state carries over: a retune mid-song changes the cutoff without a click) */
	}
}

void macos_audio_filter(int16_t* samples, size_t frames, unsigned deviceRate, unsigned mixRate) {
	if (!deviceRate) return;
	if (mixRate && (mixRate != flt.mixRate || deviceRate != flt.deviceRate)) filter_tune(mixRate, deviceRate);
	if (!flt.mixRate) return;
	const double dcR = 1.0 - 2.0 * M_PI * 10.0 / deviceRate;
	for (size_t i = 0; i < frames; ++i) {
		for (int ch = 0; ch < 2; ++ch) {
			double x = samples[i * 2 + ch];
			double y = x - flt.dcIn[ch] + dcR * flt.dcOut[ch]; /* DC blocker: y = x - x[-1] + R y[-1] */
			flt.dcIn[ch] = x;
			flt.dcOut[ch] = y;
			if (flt.lowPass) {
				for (int k = 0; k < FILTER_STAGES; ++k) {
					Biquad* s = &flt.stages[k];
					double out = s->b0 * y + s->z1[ch]; /* transposed direct form II */
					s->z1[ch] = s->b1 * y - s->a1 * out + s->z2[ch];
					s->z2[ch] = s->b2 * y - s->a2 * out;
					y = out;
				}
			}
			samples[i * 2 + ch] = (int16_t) lrint(y > 32767.0 ? 32767.0 : y < -32768.0 ? -32768.0 : y);
		}
	}
}

/* ------------------------------------------------------------- commands */

static int queue[16];
static int qHead, qTail;
static bool inGame;

static void push(int c) {
	if (!inGame) return;
	int next = (qTail + 1) % 16;
	if (next == qHead) return;
	queue[qTail] = c;
	qTail = next;
}

static char cmdPath[1024];
static const MacGameHooks* hooks;

const char* macos_command_path(void) {
	return cmdPath;
}

void macos_game_hooks(const MacGameHooks* h) {
	hooks = h;
}

static void push_path(int c, NSURL* url) {
	snprintf(cmdPath, sizeof(cmdPath), "%s", url.fileSystemRepresentation);
	push(c);
}

int macos_command(void) {
	if (qHead == qTail) return MC_NONE;
	int c = queue[qHead];
	qHead = (qHead + 1) % 16;
	return c;
}

void macos_in_game(bool on) {
	inGame = on;
	qHead = qTail = 0;
}


/* ------------------------------------------------------------- settings window */

/* a setting of GBA DS's settings table changed here: through the game (as the pause menu's
   "All games"), or straight into the settings between games */
static void set_table(const char* key, int value) {
	if (hooks && hooks->setting) {
		hooks->setting(key, value);
		return;
	}
	const Setting* st = config_setting(key);
	if (!st || !mcfg) return;
	if (st->nChoices) {
		for (int i = 0; i <= st->nChoices && config_setting_index(mcfg, st) != value; ++i) config_setting_step(mcfg, st, 1);
	} else {
		*(int*) ((char*) mcfg + st->off) = value;
	}
	char lines[2][2][24];
	int n = config_setting_lines(mcfg, st, lines);
	char path[1100];
	snprintf(path, sizeof(path), "%s/prefs.cfg", mcfg->stateDir);
	const char* kv[2][2];
	for (int i = 0; i < n; ++i) kv[i][0] = lines[i][0], kv[i][1] = lines[i][1];
	config_kv_update(path, "# written by gba-ds's menus; overrides gba-ds.cfg", n, kv);
}

static NSString* key_name(int sc) {
	const char* n = SDL_GetScancodeName((SDL_Scancode) sc);
	return n && n[0] ? @(n) : @"—";
}

typedef enum { ROW_TABLE, ROW_MAC, ROW_VOLUME, ROW_BIOS, ROW_KEY, ROW_FOLDER, ROW_NOTE } RowKind;

@interface GBADSRow : NSObject
@property RowKind kind;
@property (copy) NSString* key;   /* the table's key, or mac_*, or a folder's name */
@property bool* flag;             /* ROW_MAC */
@property int index;              /* ROW_KEY: MK_* */
@property (strong) NSControl* control;
@end
@implementation GBADSRow
@end

@interface GBADSSettings : NSObject <NSWindowDelegate>
@property (strong) NSWindow* window;
@property (strong) NSMutableArray<GBADSRow*>* rows;
@property (strong) id keyMonitor;
@property (strong) NSButton* capturing;
@end

@implementation GBADSSettings

- (NSGridView*)grid {
	NSGridView* g = [NSGridView gridViewWithViews:@[]];
	g.rowSpacing = 8;
	g.columnSpacing = 10;
	return g;
}

- (void)addRow:(NSGridView*)g label:(NSString*)label control:(NSView*)c {
	NSTextField* l = [NSTextField labelWithString:label ?: @""];
	l.alignment = NSTextAlignmentRight;
	[g addRowWithViews:@[ l, c ]];
}

- (GBADSRow*)row:(RowKind)kind key:(NSString*)key control:(NSControl*)c {
	GBADSRow* r = [GBADSRow new];
	r.kind = kind;
	r.key = key;
	r.control = c;
	c.target = self;
	c.action = @selector(changed:);
	c.tag = (NSInteger) self.rows.count;
	[self.rows addObject:r];
	return r;
}

/* a row of GBA DS's settings table: a checkbox for on/off, a pop-up for a list, a slider for a number */
- (void)table:(NSGridView*)g key:(const char*)key label:(NSString*)label {
	const Setting* st = config_setting(key);
	if (!st) return;
	NSString* title = label ?: @(st->label);
	bool onOff = st->nChoices == 2 && !strcmp(st->choices[0].value, "0") && !strcmp(st->choices[1].value, "1") && st->field == SF_BOOL;
	if (onOff && !strcmp(st->choices[1].label, "On")) {
		NSButton* b = [NSButton checkboxWithTitle:title target:nil action:nil];
		[self row:ROW_TABLE key:@(key) control:b];
		[self addRow:g label:@"" control:b];
	} else if (st->nChoices) {
		NSPopUpButton* p = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
		for (int i = 0; i < st->nChoices; ++i) [p addItemWithTitle:@(st->choices[i].label)];
		[self row:ROW_TABLE key:@(key) control:p];
		[self addRow:g label:[title stringByAppendingString:@":"] control:p];
	} else {
		NSSlider* sl = [NSSlider sliderWithValue:st->min minValue:st->min maxValue:st->max target:nil action:nil];
		sl.continuous = NO;
		[sl.widthAnchor constraintEqualToConstant:200].active = YES;
		[self row:ROW_TABLE key:@(key) control:sl];
		[self addRow:g label:[title stringByAppendingString:@":"] control:sl];
	}
	if (st->note) {
		NSTextField* n = [NSTextField wrappingLabelWithString:@(st->note)];
		n.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
		n.textColor = NSColor.secondaryLabelColor;
		[n.widthAnchor constraintLessThanOrEqualToConstant:340].active = YES;
		[self addRow:g label:@"" control:n];
	}
}

- (void)mac:(NSGridView*)g flag:(bool*)flag key:(NSString*)key title:(NSString*)title {
	NSButton* b = [NSButton checkboxWithTitle:title target:nil action:nil];
	GBADSRow* r = [self row:ROW_MAC key:key control:b];
	r.flag = flag;
	[self addRow:g label:@"" control:b];
}

- (void)note:(NSGridView*)g text:(NSString*)text {
	NSTextField* n = [NSTextField wrappingLabelWithString:text];
	n.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
	n.textColor = NSColor.secondaryLabelColor;
	[n.widthAnchor constraintLessThanOrEqualToConstant:340].active = YES;
	[self addRow:g label:@"" control:n];
}

- (void)folder:(NSGridView*)g title:(NSString*)title which:(NSString*)which {
	NSButton* b = [NSButton buttonWithTitle:@"Show in Finder" target:nil action:nil];
	[self row:ROW_FOLDER key:which control:b];
	[self addRow:g label:[title stringByAppendingString:@":"] control:b];
}

- (NSTabViewItem*)tab:(NSString*)name grid:(NSGridView*)g {
	[g columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing;
	NSTabViewItem* t = [NSTabViewItem tabViewItemWithViewController:[NSViewController new]];
	t.label = name;
	NSView* v = [NSView new];
	g.translatesAutoresizingMaskIntoConstraints = NO;
	[v addSubview:g];
	[NSLayoutConstraint activateConstraints:@[
		[g.topAnchor constraintEqualToAnchor:v.topAnchor constant:20],
		[g.leadingAnchor constraintEqualToAnchor:v.leadingAnchor constant:20],
		[g.trailingAnchor constraintLessThanOrEqualToAnchor:v.trailingAnchor constant:-20],
		[g.bottomAnchor constraintLessThanOrEqualToAnchor:v.bottomAnchor constant:-20],
	]];
	t.viewController.view = v;
	t.viewController.title = @"Settings";
	NSSize fit = g.fittingSize;
	t.viewController.preferredContentSize = NSMakeSize(MAX(fit.width + 40, 520), fit.height + 40);
	return t;
}

- (instancetype)init {
	if (!(self = [super init])) return nil;
	self.rows = [NSMutableArray array];
	NSTabViewController* tabs = [NSTabViewController new];
	tabs.tabStyle = NSTabViewControllerTabStyleToolbar;

	NSGridView* g = [self grid];
	[self table:g key:"save_on_quit" label:@"Save where you are when you quit"];
	[self table:g key:"auto_load" label:@"Pick up there at the next start"];
	[self mac:g flag:&mcfg->macPauseInactive key:@"mac_pause_inactive" title:@"Pause when the app is in the background"];
	[self mac:g flag:&mcfg->macKeepAwake key:@"mac_keep_awake" title:@"Keep the display awake while playing"];
	[self folder:g title:@"Battery saves" which:@"saves"];
	[self folder:g title:@"Save states and settings" which:@"states"];
	[self folder:g title:@"Screenshots" which:@"screenshots"];
	[self note:g text:@"The battery save is the same file as the game's GB Player app; its folder is set in that app's Settings."];
	NSTabViewItem* general = [self tab:@"General" grid:g];
	general.image = [NSImage imageWithSystemSymbolName:@"gearshape" accessibilityDescription:nil];

	g = [self grid];
	NSSlider* vol = [NSSlider sliderWithValue:100 minValue:0 maxValue:100 target:nil action:nil];
	[vol.widthAnchor constraintEqualToConstant:200].active = YES;
	[self row:ROW_VOLUME key:@"mac_volume" control:vol];
	[self addRow:g label:@"Volume:" control:vol];
	[self mac:g flag:&mcfg->macMute key:@"mac_mute" title:@"Mute"];
	[self mac:g flag:&mcfg->macAudioFilter key:@"mac_audio_filter" title:@"Clean up GBA music"];
	[self note:g text:@"Takes out the hiss above a game's music mixing rate, tuned to each game (as GB Player does)."];
	[self table:g key:"ff_mute" label:nil];
	[self table:g key:"audio_latency" label:nil];
	NSTabViewItem* audio = [self tab:@"Audio" grid:g];
	audio.image = [NSImage imageWithSystemSymbolName:@"speaker.wave.2" accessibilityDescription:nil];

	g = [self grid];
	[self mac:g flag:&mcfg->macLockAspect key:@"mac_lock_aspect" title:@"Lock aspect ratio"];
	[self mac:g flag:&mcfg->macBorderless key:@"mac_borderless" title:@"Borderless window (floats above other windows)"];
	[self table:g key:"scale" label:nil];
	[self table:g key:"map_scale" label:nil];
	[self table:g key:"smooth" label:nil];
	[self table:g key:"shader" label:nil];
	[self table:g key:"lcd_strength" label:nil];
	[self table:g key:"color_correction" label:nil];
	[self table:g key:"lcd_ghosting" label:@"LCD ghosting (interframe blending)"];
	[self table:g key:"overlays" label:nil];
	[self table:g key:"show_fps" label:nil];
	NSTabViewItem* video = [self tab:@"Video" grid:g];
	video.image = [NSImage imageWithSystemSymbolName:@"display" accessibilityDescription:nil];

	g = [self grid];
	NSButton* bios = [NSButton checkboxWithTitle:@"Use the GBA BIOS" target:nil action:nil];
	[self row:ROW_BIOS key:@"gba_bios" control:bios];
	[self addRow:g label:@"" control:bios];
	[self mac:g flag:&mcfg->macBiosIntro key:@"mac_bios_intro" title:@"Show the BIOS boot animation"];
	[self note:g text:@"With the BIOS (in the bios folder of the data folder: gba_bios.bin), a new start shows its boot animation. A state saved with the other BIOS setting may not load."];
	[self table:g key:"fast_forward" label:nil];
	[self table:g key:"rewind" label:nil];
	[self table:g key:"rewind_seconds" label:nil];
	[self table:g key:"frame_buffer" label:nil];
	[self table:g key:"match_display" label:nil];
	NSTabViewItem* emulation = [self tab:@"Emulation" grid:g];
	emulation.image = [NSImage imageWithSystemSymbolName:@"cpu" accessibilityDescription:nil];

	g = [self grid];
	[self table:g key:"map" label:nil];
	[self table:g key:"map_interval" label:nil];
	[self table:g key:"swap" label:nil];
	[self table:g key:"toggle" label:nil];
	[self table:g key:"toggle_button" label:nil];
	[self table:g key:"custom_logos" label:nil];
	NSTabViewItem* second = [self tab:@"Second Screen" grid:g];
	second.image = [NSImage imageWithSystemSymbolName:@"rectangle.split.1x2" accessibilityDescription:nil];

	g = [self grid];
	static NSString* const keyTitles[MK_COUNT] = { @"A", @"B", @"L", @"R", @"Start", @"Select", @"Up", @"Down", @"Left", @"Right",
		@"Rewind (hold)", @"Fast-forward (hold)", @"Quick bar", @"Pause menu" };
	for (int i = 0; i < MK_COUNT; ++i) {
		NSButton* b = [NSButton buttonWithTitle:@"" target:nil action:nil];
		[b.widthAnchor constraintEqualToConstant:140].active = YES;
		GBADSRow* r = [self row:ROW_KEY key:@(macKeyNames[i]) control:b];
		r.index = i;
		[self addRow:g label:[keyTitles[i] stringByAppendingString:@":"] control:b];
	}
	NSButton* reset = [NSButton buttonWithTitle:@"Restore Default Keys" target:self action:@selector(defaultKeys:)];
	[self addRow:g label:@"" control:reset];
	[self note:g text:@"Click a key's button, then press the key. Right Shift is also Select, F1 also the pause menu."];
	[self table:g key:"ab_swap" label:@"Controller A and B"];
	[self table:g key:"left_stick_dpad" label:nil];
	[self table:g key:"rumble_strength" label:nil];
	[self note:g text:@"A controller's buttons are mapped in the pause menu: Controls › Map Buttons."];
	NSTabViewItem* controls = [self tab:@"Controls" grid:g];
	controls.image = [NSImage imageWithSystemSymbolName:@"gamecontroller" accessibilityDescription:nil];

	for (NSTabViewItem* t in @[ general, audio, video, emulation, second, controls ]) [tabs addTabViewItem:t];
	self.window = [NSWindow windowWithContentViewController:tabs];
	self.window.title = @"Settings";
	self.window.styleMask &= ~(NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable);
	self.window.delegate = self;
	self.window.releasedWhenClosed = NO;
	[self refresh];
	return self;
}

/* every control from the settings as they are now */
- (void)refresh {
	if (!mcfg) return;
	for (GBADSRow* r in self.rows) {
		switch (r.kind) {
		case ROW_TABLE: {
			const Setting* st = config_setting(r.key.UTF8String);
			if (!st) break;
			if ([r.control isKindOfClass:NSPopUpButton.class]) {
				int i = config_setting_index(mcfg, st);
				[(NSPopUpButton*) r.control selectItemAtIndex:i < 0 ? 0 : i];
			} else if ([r.control isKindOfClass:NSSlider.class]) {
				r.control.intValue = *(const int*) ((const char*) mcfg + st->off);
			} else {
				((NSButton*) r.control).state = config_setting_index(mcfg, st) == 1 ? NSControlStateValueOn : NSControlStateValueOff;
			}
			break;
		}
		case ROW_MAC: ((NSButton*) r.control).state = *r.flag ? NSControlStateValueOn : NSControlStateValueOff; break;
		case ROW_VOLUME: r.control.intValue = mcfg->macVolume; break;
		case ROW_BIOS: ((NSButton*) r.control).state = mcfg->gbaBios ? NSControlStateValueOn : NSControlStateValueOff; break;
		case ROW_KEY:
			if (r.control != self.capturing) ((NSButton*) r.control).title = key_name(mcfg->macKey[r.index]);
			break;
		default: break;
		}
	}
}

- (void)windowDidBecomeKey:(NSNotification*)n {
	[self refresh];
}

- (void)windowWillClose:(NSNotification*)n {
	[self stopCapture];
}

- (void)changed:(NSControl*)c {
	if (!mcfg || c.tag < 0 || c.tag >= (NSInteger) self.rows.count) return;
	GBADSRow* r = self.rows[(NSUInteger) c.tag];
	switch (r.kind) {
	case ROW_TABLE:
		if ([c isKindOfClass:NSPopUpButton.class]) set_table(r.key.UTF8String, (int) ((NSPopUpButton*) c).indexOfSelectedItem);
		else if ([c isKindOfClass:NSSlider.class]) set_table(r.key.UTF8String, c.intValue);
		else set_table(r.key.UTF8String, ((NSButton*) c).state == NSControlStateValueOn ? 1 : 0);
		break;
	case ROW_MAC:
		*r.flag = ((NSButton*) c).state == NSControlStateValueOn;
		macos_pref_save(r.key.UTF8String, *r.flag ? "1" : "0");
		break;
	case ROW_VOLUME: {
		mcfg->macVolume = c.intValue;
		char v[8];
		snprintf(v, sizeof(v), "%d", mcfg->macVolume);
		macos_pref_save("mac_volume", v);
		break;
	}
	case ROW_BIOS: {
		bool on = ((NSButton*) c).state == NSControlStateValueOn;
		char file[1100];
		snprintf(file, sizeof(file), "%s/bios/gba_bios.bin", mcfg->assetDir);
		if (on && emu_bios_check(file) != BIOS_FILE_OK) {
			NSAlert* a = [NSAlert new];
			a.messageText = @"No GBA BIOS";
			a.informativeText = [NSString stringWithFormat:@"Put a GBA BIOS named gba_bios.bin in %@, then turn this on.", [@(file) stringByDeletingLastPathComponent]];
			[a beginSheetModalForWindow:self.window completionHandler:nil];
			((NSButton*) c).state = NSControlStateValueOff;
			break;
		}
		mcfg->gbaBios = on;
		library_bios_apply(mcfg);
		char path[1100];
		snprintf(path, sizeof(path), "%s/library.cfg", mcfg->stateDir);
		const char* kv[1][2] = { { "gba_bios", on ? "1" : "0" } };
		config_kv_update(path, "# written by the game list", 1, kv);
		NSAlert* a = [NSAlert new];
		a.messageText = on ? @"The GBA BIOS is used from the next start" : @"The built-in BIOS is used from the next start";
		a.informativeText = @"Game › Restart starts the game again with it now.";
		[a beginSheetModalForWindow:self.window completionHandler:nil];
		break;
	}
	case ROW_KEY: [self startCapture:(NSButton*) c row:r]; break;
	case ROW_FOLDER: {
		NSString* dir = [r.key isEqualToString:@"saves"] ? @(mcfg->saveDir)
		              : [r.key isEqualToString:@"screenshots"] ? @(mcfg->screenshotDir) : @(mcfg->stateDir);
		[NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
		[NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:dir isDirectory:YES]];
		break;
	}
	default: break;
	}
	[self refresh];
}

- (void)stopCapture {
	if (self.keyMonitor) [NSEvent removeMonitor:self.keyMonitor];
	self.keyMonitor = nil;
	self.capturing = nil;
}

/* the next key pressed is the button's */
- (void)startCapture:(NSButton*)b row:(GBADSRow*)r {
	[self stopCapture];
	self.capturing = b;
	b.title = @"Press a key…";
	__weak GBADSSettings* weakSelf = self;
	int index = r.index;
	self.keyMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent*(NSEvent* e) {
		GBADSSettings* me = weakSelf;
		if (!me || e.window != me.window) return e;
		int sc = 0;
#ifdef HAVE_DARWIN_TABLE
		if (e.keyCode < SDL_arraysize(darwin_scancode_table)) sc = (int) darwin_scancode_table[e.keyCode];
#endif
		if (sc > 0) {
			mcfg->macKey[index] = sc;
			char key[32], v[8];
			snprintf(key, sizeof(key), "mac_key_%s", macKeyNames[index]);
			snprintf(v, sizeof(v), "%d", sc);
			macos_pref_save(key, v);
		}
		[me stopCapture];
		[me refresh];
		return nil;
	}];
}

- (void)defaultKeys:(id)sender {
	Config d;
	config_defaults(&d);
	for (int i = 0; i < MK_COUNT; ++i) {
		mcfg->macKey[i] = d.macKey[i];
		char key[32], v[8];
		snprintf(key, sizeof(key), "mac_key_%s", macKeyNames[i]);
		snprintf(v, sizeof(v), "%d", d.macKey[i]);
		macos_pref_save(key, v);
	}
	[self refresh];
}
@end

static GBADSSettings* settingsWindow;

/* ------------------------------------------------------------- cheats window */

/* (a scroll view's content from the top) */
@interface GBADSFlipped : NSView
@end
@implementation GBADSFlipped
- (BOOL)isFlipped {
	return YES;
}
@end

@interface GBADSCheats : NSObject <NSWindowDelegate>
@property (strong) NSWindow* window;
@property (strong) NSStackView* list;
@end

@implementation GBADSCheats
- (instancetype)init {
	if (!(self = [super init])) return nil;
	self.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 420, 460)
	                                          styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
	                                            backing:NSBackingStoreBuffered defer:NO];
	self.window.title = @"Cheats";
	self.window.releasedWhenClosed = NO;
	self.window.delegate = self;
	self.list = [NSStackView stackViewWithViews:@[]];
	self.list.orientation = NSUserInterfaceLayoutOrientationVertical;
	self.list.alignment = NSLayoutAttributeLeading;
	self.list.spacing = 6;
	self.list.edgeInsets = NSEdgeInsetsMake(12, 14, 12, 14);
	NSScrollView* scroll = [NSScrollView new];
	scroll.hasVerticalScroller = YES;
	scroll.drawsBackground = NO;
	NSClipView* clip = scroll.contentView;
	GBADSFlipped* doc = [GBADSFlipped new];
	doc.translatesAutoresizingMaskIntoConstraints = NO;
	self.list.translatesAutoresizingMaskIntoConstraints = NO;
	[doc addSubview:self.list];
	scroll.documentView = doc;
	[NSLayoutConstraint activateConstraints:@[
		[doc.topAnchor constraintEqualToAnchor:clip.topAnchor],
		[doc.leadingAnchor constraintEqualToAnchor:clip.leadingAnchor],
		[doc.trailingAnchor constraintEqualToAnchor:clip.trailingAnchor],
		[doc.widthAnchor constraintEqualToAnchor:clip.widthAnchor],
		[self.list.topAnchor constraintEqualToAnchor:doc.topAnchor],
		[self.list.leadingAnchor constraintEqualToAnchor:doc.leadingAnchor],
		[self.list.trailingAnchor constraintLessThanOrEqualToAnchor:doc.trailingAnchor],
		[self.list.bottomAnchor constraintEqualToAnchor:doc.bottomAnchor],
	]];
	NSButton* folder = [NSButton buttonWithTitle:@"Show Cheats Folder" target:self action:@selector(folder:)];
	NSTextField* note = [NSTextField wrappingLabelWithString:@"Cheats are RetroArch .cht files, found by the game's name: in the cheats folder of the data folder."];
	note.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
	note.textColor = NSColor.secondaryLabelColor;
	NSStackView* bottom = [NSStackView stackViewWithViews:@[ note, folder ]];
	bottom.edgeInsets = NSEdgeInsetsMake(8, 14, 12, 14);
	NSStackView* all = [NSStackView stackViewWithViews:@[ scroll, bottom ]];
	all.orientation = NSUserInterfaceLayoutOrientationVertical;
	all.spacing = 0;
	[scroll.heightAnchor constraintGreaterThanOrEqualToConstant:200].active = YES;
	self.window.contentView = all;
	return self;
}

- (void)reload {
	for (NSView* v in self.list.arrangedSubviews.copy) [v removeFromSuperview];
	int n = hooks && hooks->cheatCount ? hooks->cheatCount() : 0;
	if (!n) [self.list addArrangedSubview:[NSTextField labelWithString:@"No cheats found for this game."]];
	for (int i = 0; i < n; ++i) {
		NSButton* b = [NSButton checkboxWithTitle:@(hooks->cheatDesc(i)) target:self action:@selector(toggle:)];
		b.tag = i;
		b.state = hooks->cheatOn(i) ? NSControlStateValueOn : NSControlStateValueOff;
		[self.list addArrangedSubview:b];
	}
}

- (void)windowDidBecomeKey:(NSNotification*)n {
	[self reload];
}

- (void)toggle:(NSButton*)b {
	if (hooks && hooks->cheatToggle) hooks->cheatToggle((int) b.tag);
	b.state = hooks && hooks->cheatOn((int) b.tag) ? NSControlStateValueOn : NSControlStateValueOff;
}

- (void)folder:(id)sender {
	if (!mcfg) return;
	NSString* dir = [@(mcfg->assetDir) stringByAppendingPathComponent:@"cheats"];
	[NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
	[NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:dir isDirectory:YES]];
}
@end

static GBADSCheats* cheatsWindow;

/* ------------------------------------------------------------- menu bar */

static NSString* app_name(void) {
	NSDictionary* info = NSBundle.mainBundle.infoDictionary;
	NSString* name = info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"];
	return name.length ? name : @"GBA DS";
}

@interface GBADSMenu : NSObject <NSMenuItemValidation>
@end

@implementation GBADSMenu
- (void)command:(NSMenuItem*)item {
	push((int) item.tag);
}

- (void)settings:(id)sender {
	if (!settingsWindow) settingsWindow = [GBADSSettings new];
	[settingsWindow refresh];
	[settingsWindow.window center];
	[settingsWindow.window makeKeyAndOrderFront:nil];
}

- (void)cheats:(id)sender {
	if (!cheatsWindow) {
		cheatsWindow = [GBADSCheats new];
		[cheatsWindow.window center];
	}
	[cheatsWindow reload];
	[cheatsWindow.window makeKeyAndOrderFront:nil];
}

- (void)toggleMute:(id)sender {
	if (!mcfg) return;
	mcfg->macMute = !mcfg->macMute;
	macos_pref_save("mac_mute", mcfg->macMute ? "1" : "0");
}

- (void)saveStateFile:(id)sender {
	NSSavePanel* p = [NSSavePanel savePanel];
	p.nameFieldStringValue = [app_name() stringByAppendingPathExtension:@"ss0"];
	if ([p runModal] == NSModalResponseOK && p.URL) push_path(MC_STATE_SAVE_FILE, p.URL);
}

- (void)loadStateFile:(id)sender {
	NSOpenPanel* p = [NSOpenPanel openPanel];
	if ([p runModal] == NSModalResponseOK && p.URL) push_path(MC_STATE_LOAD_FILE, p.URL);
}

- (void)importSave:(id)sender {
	NSOpenPanel* p = [NSOpenPanel openPanel];
	p.message = @"Choose a battery save (.sav, .srm). The game starts again with it; the one it replaces is kept beside it as .bak.";
	if ([p runModal] == NSModalResponseOK && p.URL) push_path(MC_SAVE_IMPORT, p.URL);
}

- (void)exportSave:(id)sender {
	const char* sav = hooks && hooks->savePath ? hooks->savePath() : NULL;
	if (!sav || ![NSFileManager.defaultManager fileExistsAtPath:@(sav)]) {
		NSAlert* a = [NSAlert new];
		a.messageText = @"No battery save yet";
		a.informativeText = @"The game hasn't saved to its cartridge yet.";
		[a runModal];
		return;
	}
	NSSavePanel* p = [NSSavePanel savePanel];
	p.nameFieldStringValue = @(sav).lastPathComponent;
	if ([p runModal] == NSModalResponseOK && p.URL) {
		[NSFileManager.defaultManager removeItemAtURL:p.URL error:nil];
		[NSFileManager.defaultManager copyItemAtURL:[NSURL fileURLWithPath:@(sav)] toURL:p.URL error:nil];
	}
}

- (void)showSave:(id)sender {
	const char* sav = hooks && hooks->savePath ? hooks->savePath() : NULL;
	if (sav && [NSFileManager.defaultManager fileExistsAtPath:@(sav)]) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[ [NSURL fileURLWithPath:@(sav)] ]];
	else if (mcfg) [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:@(mcfg->saveDir) isDirectory:YES]];
}

- (void)togglePause:(id)sender {
	manualPause = !manualPause;
}

- (void)toggleBorderless:(id)sender {
	if (!mcfg || !gameWindow || (gameWindow.styleMask & NSWindowStyleMaskFullScreen)) return;
	mcfg->macBorderless = !mcfg->macBorderless;
	macos_pref_save("mac_borderless", mcfg->macBorderless ? "1" : "0");
	[keeper tick:nil];
}

- (void)toggleAspect:(id)sender {
	if (!mcfg) return;
	mcfg->macLockAspect = !mcfg->macLockAspect;
	macos_pref_save("mac_lock_aspect", mcfg->macLockAspect ? "1" : "0");
	[keeper tick:nil];
}

- (void)fullScreen:(id)sender {
	[keeper toggleFullScreen];
}

- (void)closeWindow:(id)sender {
	SDL_Event ev = { .type = SDL_QUIT };
	SDL_PushEvent(&ev);
}

- (void)about:(id)sender {
	NSString* text = @"Game Boy Advance with a second screen: the game's own map beside it, as in the DS Castlevanias.\n\n"
	                 @"GBA DS by kyannon and contributors (github.com/kyannon/gba-ds), macOS port by Harald Striepe. "
	                 @"Free software under the GNU General Public License, version 3.\n\n"
	                 @"Emulation by mGBA (mgba.io), © Jeffrey Pfau, Mozilla Public License 2.0.";
	NSDictionary* attrs = @{ NSFontAttributeName: [NSFont systemFontOfSize:NSFont.smallSystemFontSize],
		                     NSForegroundColorAttributeName: NSColor.labelColor };
	NSAttributedString* credits = [[NSAttributedString alloc] initWithString:text attributes:attrs];
	[NSApp orderFrontStandardAboutPanelWithOptions:@{ NSAboutPanelOptionCredits: credits }];
}

- (void)help:(id)sender {
	NSString* page = [NSBundle.mainBundle pathForResource:@"GBA DS Help" ofType:@"html"];
	if (page) [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:page]];
	else [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"https://github.com/kyannon/gba-ds/wiki/Playing"]];
}

- (void)manual:(id)sender {
	NSString* pdf = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Game/Manual.pdf"];
	[NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:pdf]];
}

- (void)dataFolder:(id)sender {
	if (!mcfg) return;
	NSString* states = @(mcfg->stateDir);
	[NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:states.stringByDeletingLastPathComponent isDirectory:YES]];
}

- (BOOL)validateMenuItem:(NSMenuItem*)item {
	if (item.action == @selector(manual:)) {
		NSString* pdf = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Game/Manual.pdf"];
		return [NSFileManager.defaultManager fileExistsAtPath:pdf];
	}
	if (item.action == @selector(toggleMute:)) {
		item.state = mcfg && mcfg->macMute ? NSControlStateValueOn : NSControlStateValueOff;
		return YES;
	}
	if (item.action == @selector(cheats:) || item.action == @selector(saveStateFile:) || item.action == @selector(loadStateFile:) ||
	    item.action == @selector(importSave:) || item.action == @selector(exportSave:) || item.action == @selector(showSave:)) {
		return inGame && hooks;
	}
	if (item.action == @selector(togglePause:)) {
		item.state = manualPause ? NSControlStateValueOn : NSControlStateValueOff;
		return inGame;
	}
	if (item.action == @selector(toggleBorderless:)) {
		item.state = mcfg && mcfg->macBorderless ? NSControlStateValueOn : NSControlStateValueOff;
		return gameWindow && !(gameWindow.styleMask & NSWindowStyleMaskFullScreen);
	}
	if (item.action == @selector(toggleAspect:)) {
		item.state = mcfg && mcfg->macLockAspect ? NSControlStateValueOn : NSControlStateValueOff;
		return YES;
	}
	if (item.action == @selector(fullScreen:)) {
		item.title = gameWindow && (gameWindow.styleMask & NSWindowStyleMaskFullScreen) ? @"Exit Full Screen" : @"Enter Full Screen";
		return gameWindow != nil;
	}
	if (item.action != @selector(command:)) return YES;
	const char* lay = mcfg ? mcfg->layout : "single";
	switch (item.tag) {
	case MC_STACKED: item.state = !strcmp(lay, "span-v") ? NSControlStateValueOn : NSControlStateValueOff; break;
	case MC_SIDE_BY_SIDE: item.state = !strcmp(lay, "span-h") ? NSControlStateValueOn : NSControlStateValueOff; break;
	case MC_SHADER: item.state = mcfg && mcfg->shader != SH_OFF ? NSControlStateValueOn : NSControlStateValueOff; break;
	}
	return inGame;
}
@end

static GBADSMenu* target;

static NSMenuItem* add(NSMenu* m, NSString* title, SEL action, NSString* key, NSEventModifierFlags mods, int tag) {
	NSMenuItem* it = [m addItemWithTitle:title action:action keyEquivalent:key ?: @""];
	if (key) it.keyEquivalentModifierMask = mods;
	it.tag = tag;
	if (action && [target respondsToSelector:action]) it.target = target;
	return it;
}

static NSMenu* submenu(NSMenu* bar, NSString* title) {
	NSMenuItem* top = [bar addItemWithTitle:title action:nil keyEquivalent:@""];
	NSMenu* m = [[NSMenu alloc] initWithTitle:title];
	top.submenu = m;
	return m;
}

void macos_menu_install(Config* cfg) {
	mcfg = cfg;
	@autoreleasepool {
		target = [GBADSMenu new];
		NSString* name = app_name();
		const NSEventModifierFlags cmd = NSEventModifierFlagCommand;
		NSMenu* bar = [[NSMenu alloc] initWithTitle:@""];

		NSMenu* app = submenu(bar, name);
		add(app, [NSString stringWithFormat:@"About %@", name], @selector(about:), nil, 0, 0);
		[app addItem:NSMenuItem.separatorItem];
		add(app, @"Settings…", @selector(settings:), @",", cmd, 0);
		[app addItem:NSMenuItem.separatorItem];
		NSMenuItem* services = add(app, @"Services", nil, nil, 0, 0);
		services.submenu = [[NSMenu alloc] initWithTitle:@"Services"];
		NSApp.servicesMenu = services.submenu;
		[app addItem:NSMenuItem.separatorItem];
		add(app, [NSString stringWithFormat:@"Hide %@", name], @selector(hide:), @"h", cmd, 0);
		add(app, @"Hide Others", @selector(hideOtherApplications:), @"h", cmd | NSEventModifierFlagOption, 0);
		add(app, @"Show All", @selector(unhideAllApplications:), nil, 0, 0);
		[app addItem:NSMenuItem.separatorItem];
		add(app, [NSString stringWithFormat:@"Quit %@", name], @selector(terminate:), @"q", cmd, 0);

		NSMenu* game = submenu(bar, @"Game");
		add(game, @"Pause Menu", @selector(command:), @"p", cmd, MC_MENU);
		add(game, @"Pause", @selector(togglePause:), @"p", cmd | NSEventModifierFlagShift, 0);
		[game addItem:NSMenuItem.separatorItem];
		add(game, @"Quick Save", @selector(command:), @"s", cmd, MC_QUICK_SAVE);
		add(game, @"Quick Load", @selector(command:), @"l", cmd, MC_QUICK_LOAD);
		NSMenuItem* saveTo = add(game, @"Save State", nil, nil, 0, 0);
		NSMenuItem* loadFrom = add(game, @"Load State", nil, nil, 0, 0);
		saveTo.submenu = [[NSMenu alloc] initWithTitle:@"Save State"];
		loadFrom.submenu = [[NSMenu alloc] initWithTitle:@"Load State"];
		for (int i = 0; i < 10; ++i) {
			NSString* k = [NSString stringWithFormat:@"%d", i];
			add(saveTo.submenu, [NSString stringWithFormat:@"Slot %d", i], @selector(command:), i ? k : nil, cmd | NSEventModifierFlagShift, MC_SLOT_SAVE + i);
			add(loadFrom.submenu, [NSString stringWithFormat:@"Slot %d", i], @selector(command:), i ? k : nil, cmd | NSEventModifierFlagOption, MC_SLOT_LOAD + i);
		}
		add(game, @"Save State to File…", @selector(saveStateFile:), @"s", cmd | NSEventModifierFlagShift, 0);
		add(game, @"Load State from File…", @selector(loadStateFile:), @"o", cmd, 0);
		[game addItem:NSMenuItem.separatorItem];
		add(game, @"Import Battery Save…", @selector(importSave:), nil, 0, 0);
		add(game, @"Export Battery Save…", @selector(exportSave:), nil, 0, 0);
		add(game, @"Show Save in Finder", @selector(showSave:), nil, 0, 0);
		[game addItem:NSMenuItem.separatorItem];
		add(game, @"Fast Forward", @selector(command:), @"f", cmd | NSEventModifierFlagShift, MC_FF_TOGGLE);
		add(game, @"Mute", @selector(toggleMute:), @"m", cmd | NSEventModifierFlagOption, 0);
		add(game, @"Cheats…", @selector(cheats:), @"c", cmd | NSEventModifierFlagOption, 0);
		add(game, @"Take Screenshot", @selector(command:), @"t", cmd, MC_SCREENSHOT);
		[game addItem:NSMenuItem.separatorItem];
		add(game, @"Restart", @selector(command:), @"r", cmd, MC_RESET);
		[game addItem:NSMenuItem.separatorItem];
		add(game, @"Show Data Folder", @selector(dataFolder:), nil, 0, 0);

		NSMenu* view = submenu(bar, @"View");
		/* (two toggles: the second screen stacked under the game or beside it; off, one screen) */
		add(view, @"Stacked", @selector(command:), @"d", cmd, MC_STACKED);
		add(view, @"Side by Side", @selector(command:), @"d", cmd | NSEventModifierFlagShift, MC_SIDE_BY_SIDE);
		add(view, @"Swap Screens", @selector(command:), @"x", cmd | NSEventModifierFlagShift, MC_SWAP);
		[view addItem:NSMenuItem.separatorItem];
		add(view, @"LCD Shader", @selector(command:), @"g", cmd | NSEventModifierFlagShift, MC_SHADER);
		[view addItem:NSMenuItem.separatorItem];
		add(view, @"Size 2×", @selector(command:), @"2", cmd, MC_SIZE_2);
		add(view, @"Size 3×", @selector(command:), @"3", cmd, MC_SIZE_3);
		add(view, @"Size 4×", @selector(command:), @"4", cmd, MC_SIZE_4);
		add(view, @"Size 5×", @selector(command:), @"5", cmd, MC_SIZE_5);
		[view addItem:NSMenuItem.separatorItem];
		add(view, @"Lock Aspect Ratio", @selector(toggleAspect:), nil, 0, 0);
		add(view, @"Borderless Window", @selector(toggleBorderless:), @"b", cmd, 0);
		add(view, @"Enter Full Screen", @selector(fullScreen:), @"f", cmd | NSEventModifierFlagControl, 0);

		NSMenu* win = submenu(bar, @"Window");
		add(win, @"Minimize", @selector(performMiniaturize:), @"m", cmd, 0);
		add(win, @"Zoom", @selector(performZoom:), nil, 0, 0);
		[win addItem:NSMenuItem.separatorItem];
		add(win, @"Close", @selector(closeWindow:), @"w", cmd, 0);
		NSApp.windowsMenu = win;

		NSMenu* help = submenu(bar, @"Help");
		add(help, [NSString stringWithFormat:@"%@ Help", name], @selector(help:), @"?", cmd, 0);
		add(help, @"Game Manual", @selector(manual:), nil, 0, 0);
		NSApp.helpMenu = help;

		NSApp.mainMenu = bar;
		/* the window has the app's name (a game's app: the game's) */
		for (NSWindow* w in NSApp.windows) w.title = name;
	}
}
