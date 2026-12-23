// SRB2 LEGACY
//-----------------------------------------------------------------------------
// Copyright (C) 2026 by SRB2 Preservation.
//
// This program is free software distributed under the
// terms of the GNU General Public License, version 2.
// See the 'LICENSE' file for more details.
//-----------------------------------------------------------------------------
/// \file  mac_touchbar.m
/// \brief Touch Bar support
///
/// The HUD, a skin and color picker for netgames,
/// and a retry button for record attack and NiGHTS mode.

#import <Cocoa/Cocoa.h>
#include <sys/sysctl.h>

// FixMath.h macros that clash with m_fixed.h
#undef FixedToFloat
#undef FloatToFixed
#undef FixedRound

#include "../../doomdef.h"
#include "../../doomstat.h"
#include "../../command.h"
#include "../../d_event.h"
#include "../../d_main.h"
#include "../../g_game.h"
#include "../../i_system.h"
#include "../../keys.h"
#include "../../lua_hud.h"
#include "../../m_cheat.h"
#include "../../m_menu.h"
#include "../../p_setup.h"
#include "../../p_tick.h"
#include "../../r_draw.h"
#include "../../r_things.h"
#include "../../v_video.h"
#include "../../w_wad.h"
#include "../../y_inter.h"
#include "mac_touchbar.h"

#define BARHEIGHT 30.0
#define HUDSCALE 1.5 // points per HUD pixel, 3 physical pixels
#define FACESIZE 28.0
#define SLIDERWIDTH 290.0
#define SCRUBBERWIDTH 270.0
#define MINSWATCHWIDTH 10.0 // the slider scrolls if there are too many colors for this
#define DRAGDISTANCE 4.0 // how far a touch moves before it's a drag, not a tap
#define SCROLLFRICTION 0.93 // speed kept every tic after letting go
#define NAMETICS TICRATE // how long to show the name of a tapped color
#define COLORCHECKTICS 10 // how often to look for colors changed by addons
#define SYNCDELAY 1.5 // seconds a pick has to come back from the server
#define SLEEPTIME 60.0 // seconds without input before the Touch Bar dims

static void TouchBar_OnChange(void);

consvar_t cv_touchbar = CVAR_INIT ("touchbar", "Off", "Move the HUD to the Touch Bar, on a compatible MacBook Pro", CV_SAVE|CV_CALL, CV_OnOff, TouchBar_OnChange);

static boolean hudvisible = false;

// What the intermission would draw
static struct
{
	boolean ready;
	UINT32 score;
	tic_t tics;
} tally;

typedef struct
{
	boolean score, time, rings, lives; // which parts to show
	boolean ringflash, super;
	boolean ticsonly, centiseconds;
	UINT32 scorenum;
	tic_t tics;
	INT32 ringnum, livesnum, skin;
	UINT16 color;
	UINT16 numwads; // graphics may be replaced by addons
	UINT32 colorversion; // and so may colors, at any time

	// NiGHTS
	boolean nights, special, drilling, capsule, enoughrings, recordtime;
	INT32 iconframe, arrowframe;
	INT32 capsulefill, drillfill; // width in pixels
	boolean drill;
	tic_t maretics;
} hudstate_t;

// ==========================================================================
// GRAPHICS
// ==========================================================================

@interface HUDPatch : NSObject
@property (nonatomic) NSImage *image;
@property (nonatomic) NSPoint offset;
@end

@implementation HUDPatch
@end

static HUDPatch *DecodePatch(lumpnum_t lump, const UINT8 *colormap)
{
	const size_t headersize = 4*sizeof (INT16);
	size_t length = W_LumpLength(lump);
	HUDPatch *result;
	NSBitmapImageRep *rep;
	NSMutableData *data;
	const UINT8 *raw;
	INT16 header[4], width, height;
	UINT8 *pixels;
	NSInteger pitch;

	if (length < headersize || !pLocalPalette)
		return nil;

	// Not W_CacheLumpNum: that could change the tag of a patch the HUD still uses.
	data = [NSMutableData dataWithLength:length];
	W_ReadLump(lump, data.mutableBytes);
	raw = data.bytes;

	memcpy(header, raw, sizeof header);
	width = SHORT(header[0]);
	height = SHORT(header[1]);
	if (width <= 0 || height <= 0 || length < headersize + width*sizeof (INT32))
		return nil;

	rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:width pixelsHigh:height
		bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
		colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:32];
	if (!rep)
		return nil;
	pixels = rep.bitmapData;
	pitch = rep.bytesPerRow;
	memset(pixels, 0, pitch*height);

	for (INT32 x = 0; x < width; x++)
	{
		INT32 column, top = -1;
		size_t ofs;

		memcpy(&column, raw + headersize + x*sizeof column, sizeof column);
		ofs = (UINT32)LONG(column);

		while (ofs + 3 < length && raw[ofs] != 0xFF)
		{
			const INT32 delta = raw[ofs], count = raw[ofs + 1];

			// tall patches: deltas that don't increase are relative
			top = (delta <= top) ? top + delta : delta;
			if (ofs + 3 + count > length)
				break;

			for (INT32 y = 0; y < count && top + y < height; y++)
			{
				const UINT8 index = raw[ofs + 3 + y];
				const RGBA_t color = V_GetColor(colormap ? colormap[index] : index);
				UINT8 *dest = pixels + (top + y)*pitch + x*4;
				dest[0] = color.s.red;
				dest[1] = color.s.green;
				dest[2] = color.s.blue;
				dest[3] = 0xFF;
			}
			ofs += count + 4;
		}
	}

	result = [HUDPatch new];
	result.image = [[NSImage alloc] initWithSize:NSMakeSize(width, height)];
	[result.image addRepresentation:rep];
	result.offset = NSMakePoint(SHORT(header[2]), SHORT(header[3]));
	return result;
}

// Changes when any skincolor does. Scripts can do so in the middle of a game.
static UINT32 colorversion = 1;

static void CheckColors(void)
{
	static skincolor_t known[MAXSKINCOLORS];
	static UINT16 numknown;

	if (numknown == numskincolors && !memcmp(known, skincolors, numskincolors*sizeof (*known)))
		return;
	numknown = numskincolors;
	memcpy(known, skincolors, numskincolors*sizeof (*known));
	colorversion++;
}

// Skin and color are only for faces, 0 as the color means no translation.
static HUDPatch *GetPatch(const char *name, INT32 skin, UINT16 color)
{
	static NSCache<NSString *, HUDPatch *> *cache;
	static UINT32 cacheversion;
	lumpnum_t lump = W_CheckNumForName(name);
	NSString *key;
	HUDPatch *patch;

	if (lump == LUMPERROR)
		return nil;
	if (!cache)
	{
		cache = [NSCache new];
		cache.countLimit = 512;
	}
	if (cacheversion != colorversion)
	{
		[cache removeAllObjects];
		cacheversion = colorversion;
	}

	key = [NSString stringWithFormat:@"%u/%d/%d", (unsigned)lump, color ? skin : 0, color];
	patch = [cache objectForKey:key];
	if (!patch)
	{
		patch = DecodePatch(lump, color ? R_GetTranslationColormap(skin, color, GTC_CACHE) : NULL);
		if (patch)
			[cache setObject:patch forKey:key];
	}
	return patch;
}

static NSImage *GetFace(INT32 skin, UINT16 color, boolean super)
{
	HUDPatch *face, *back;

	if (skin < 0 || skin >= numskins)
		return nil;

	face = GetPatch(super ? skins[skin].superface : skins[skin].face, skin, color);
	if (!face)
		face = GetPatch("MISSING", 0, 0);
	back = GetPatch("STLIVEBK", 0, 0);

	return [NSImage imageWithSize:NSMakeSize(FACESIZE, FACESIZE) flipped:YES drawingHandler:^BOOL(NSRect rect) {
		NSDictionary *hints = @{NSImageHintInterpolation: @(NSImageInterpolationHigh)};
		[back.image drawInRect:rect fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
			fraction:1 respectFlipped:YES hints:hints];
		if (face)
		{
			// Custom faces aren't always square.
			const NSSize size = face.image.size;
			const CGFloat scale = FACESIZE/MAX(size.width, size.height);
			const NSRect fit = NSMakeRect((FACESIZE - size.width*scale)/2, (FACESIZE - size.height*scale)/2, size.width*scale, size.height*scale);
			[face.image drawInRect:fit fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
				fraction:1 respectFlipped:YES hints:hints];
		}
		return YES;
	}];
}

static NSColor *PaletteColor(UINT8 index)
{
	const RGBA_t color = V_GetColor(index);
	return [NSColor colorWithDeviceRed:color.s.red/255.0 green:color.s.green/255.0 blue:color.s.blue/255.0 alpha:1];
}

// ==========================================================================
// VIEWS
// ==========================================================================

// A row of HUD patches
API_AVAILABLE(macos(10.12.2))
@interface HUDRowView : NSView
@end

@implementation HUDRowView
{
	NSMutableArray<NSImage *> *images;
	NSMutableArray<NSValue *> *rects;
	CGFloat cursor;
}

- (BOOL)isFlipped
{
	return YES;
}

- (NSSize)intrinsicContentSize
{
	return NSMakeSize(cursor, BARHEIGHT);
}

- (void)begin
{
	images = [NSMutableArray new];
	rects = [NSMutableArray new];
	cursor = 0;
}

- (void)end
{
	[self invalidateIntrinsicContentSize];
	self.needsDisplay = YES;
}

- (void)addSpace:(CGFloat)pixels
{
	cursor += pixels*HUDSCALE;
}

- (void)addImage:(NSImage *)image rect:(NSRect)rect
{
	if (!image)
		return;
	[images addObject:image];
	[rects addObject:[NSValue valueWithRect:rect]];
}

// For what isn't on the row's usual line. X is relative to the cursor, and a width of 0 means the patch's own.
- (void)placePatch:(const char *)name color:(UINT16)color x:(CGFloat)x y:(CGFloat)y width:(CGFloat)width scale:(CGFloat)scale
{
	HUDPatch *patch = GetPatch(name, TC_DEFAULT, color);
	NSSize size = patch.image.size;

	[self addImage:patch.image rect:NSMakeRect(cursor + (x - patch.offset.x)*scale, y - patch.offset.y*scale,
		(width > 0 ? width : size.width)*scale, size.height*scale)];
}

// The big NiGHTS numbers, which are 16x21
- (void)addNightsNumber:(UINT32)number digits:(int)digits reserve:(int)reserve color:(UINT16)color
{
	char text[24];

	snprintf(text, sizeof text, "%0*u", digits, number);
	for (const char *c = text; *c; c++)
	{
		[self placePatch:va("NGTNUM%c", *c) color:color x:0 y:4 width:0 scale:1];
		cursor += 16;
	}
	cursor += 16*max(reserve - (int)strlen(text), 0);
}

// An advance of 0 means the patch's own width.
- (void)addPatch:(const char *)name advance:(CGFloat)advance
{
	HUDPatch *patch = GetPatch(name, 0, 0);
	NSSize size = patch.image.size;
	const CGFloat top = floor((BARHEIGHT - 11*HUDSCALE)/2);

	[self addImage:patch.image rect:NSMakeRect(cursor - patch.offset.x*HUDSCALE, top - patch.offset.y*HUDSCALE,
		size.width*HUDSCALE, size.height*HUDSCALE)];
	[self addSpace:(advance > 0) ? advance : size.width];
}

// Pads with zeroes up to digits, and with empty space up to reserve digits.
- (void)addNumber:(INT64)number digits:(int)digits reserve:(int)reserve
{
	char text[24];

	snprintf(text, sizeof text, "%0*lld", digits, (long long)number);
	for (const char *c = text; *c; c++)
		[self addPatch:(*c == '-') ? "STTMINUS" : va("STTNUM%c", *c) advance:8];
	if ((int)strlen(text) < reserve)
		[self addSpace:8*(reserve - (int)strlen(text))];
}

- (void)addFace:(NSImage *)face
{
	[self addImage:face rect:NSMakeRect(cursor, (BARHEIGHT - FACESIZE)/2, FACESIZE, FACESIZE)];
	cursor += FACESIZE;
}

- (void)drawRect:(NSRect)dirty
{
	(void)dirty;
	for (NSUInteger i = 0; i < images.count; i++)
		[images[i] drawInRect:rects[i].rectValue fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
			fraction:1 respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
}

@end

// A strip of every skincolor. NSSlider can't show those.
// If they all fit, dragging picks a color. If not, dragging scrolls and tapping picks.
API_AVAILABLE(macos(10.12.2))
@interface ColorSliderView : NSView
@property (nonatomic) UINT16 color;
@property (nonatomic) BOOL enabled;
@property (nonatomic, readonly) BOOL tracking;
@property (nonatomic, copy) void (^onChange)(UINT16 color, BOOL done);
- (void)reloadColors;
- (void)tick;
@end

@implementation ColorSliderView
{
	UINT16 colors[MAXSKINCOLORS];
	NSUInteger numcolors;
	UINT16 oldcolor;
	CGFloat scroll, touchx;
	CGFloat startx, startscroll, lastscroll, speed;
	BOOL dragged;
	INT32 nametics;
}

- (instancetype)initWithFrame:(NSRect)frame
{
	self = [super initWithFrame:frame];
	if (self)
	{
		self.allowedTouchTypes = NSTouchTypeMaskDirect;
		_enabled = YES;
	}
	return self;
}

- (NSSize)intrinsicContentSize
{
	return NSMakeSize(SLIDERWIDTH, BARHEIGHT);
}

- (NSRect)strip
{
	return NSInsetRect(self.bounds, 6, 4);
}

- (CGFloat)swatchWidth
{
	return numcolors ? MAX(NSWidth(self.strip)/numcolors, MINSWATCHWIDTH) : MINSWATCHWIDTH;
}

- (CGFloat)scrollLimit
{
	return MAX(numcolors*self.swatchWidth - NSWidth(self.strip), 0);
}

- (BOOL)scrolls
{
	return self.scrollLimit > 0.5;
}

- (void)setScroll:(CGFloat)position
{
	position = MAX(0, MIN(position, self.scrollLimit));
	if (fabs(scroll - position) < 0.01)
		return;
	scroll = position;
	self.needsDisplay = YES;
}

- (void)showSelection
{
	const CGFloat width = self.swatchWidth, visible = NSWidth(self.strip);

	if (visible <= 0)
		return;
	for (NSUInteger i = 0; i < numcolors; i++)
		if (colors[i] == _color && (i*width < scroll || (i + 1)*width > scroll + visible))
			[self setScroll:(i + 0.5)*width - visible/2];
}

- (void)layout
{
	[super layout];
	if (!_tracking)
		[self showSelection];
}

- (void)reloadColors
{
	numcolors = 0;
	for (UINT16 i = 1; i < numskincolors; i++)
		if (skincolors[i].accessible)
			colors[numcolors++] = i;
	[self setScroll:scroll]; // there may be less now
	if (!self.window) // don't move it while in use
		[self showSelection];
	self.needsDisplay = YES;
}

- (void)setColor:(UINT16)color
{
	if (_color == color)
		return;
	_color = color;
	if (!_tracking)
		[self showSelection];
	self.needsDisplay = YES;
}

- (void)setEnabled:(BOOL)enabled
{
	if (_enabled == enabled)
		return;
	_enabled = enabled;
	self.alphaValue = enabled ? 1 : 0.35;
}

- (void)drawRect:(NSRect)dirty
{
	const NSRect strip = self.strip;
	const CGFloat width = self.swatchWidth;
	CGFloat selected = -1;

	(void)dirty;

	[NSGraphicsContext saveGraphicsState];
	[[NSBezierPath bezierPathWithRoundedRect:strip xRadius:5 yRadius:5] addClip];
	for (NSUInteger i = 0; i < numcolors; i++)
	{
		const CGFloat x = NSMinX(strip) + i*width - scroll;

		if (colors[i] == _color)
			selected = x + width/2;
		if (x + width >= NSMinX(strip) && x <= NSMaxX(strip))
			[[self gradientForColor:colors[i]] drawInRect:NSMakeRect(x, NSMinY(strip), width + 0.5, NSHeight(strip)) angle:-90];
	}
	[NSGraphicsContext restoreGraphicsState];

	if (selected >= NSMinX(strip) && selected <= NSMaxX(strip))
	{
		NSBezierPath *thumb = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(selected - 7, 1.5, 14, BARHEIGHT - 3) xRadius:5 yRadius:5];

		[[self gradientForColor:_color] drawInBezierPath:thumb angle:-90];
		[NSColor.whiteColor setStroke];
		thumb.lineWidth = 2;
		[thumb stroke];
	}

	if (nametics > 0 || (_tracking && !self.scrolls))
		[self drawName];
}

// The name of the color, on the half of the slider without the finger
- (void)drawName
{
	NSString *name = [NSString stringWithCString:skincolors[_color].name encoding:NSISOLatin1StringEncoding];
	NSDictionary *attributes = @{NSFontAttributeName: [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold],
		NSForegroundColorAttributeName: NSColor.whiteColor};
	const NSSize size = [name sizeWithAttributes:attributes];
	const CGFloat x = (touchx < NSMidX(self.bounds)) ? NSMaxX(self.bounds) - size.width - 18 : 18;
	const CGFloat y = (BARHEIGHT - size.height)/2;

	if (!name.length)
		return;
	[[NSColor colorWithWhite:0 alpha:0.75] setFill];
	[[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x - 7, y - 1, size.width + 14, size.height + 2) xRadius:6 yRadius:6] fill];
	[name drawAtPoint:NSMakePoint(x, y) withAttributes:attributes];
}

- (NSGradient *)gradientForColor:(UINT16)color
{
	const UINT8 *ramp = skincolors[color].ramp;
	return [[NSGradient alloc] initWithColors:@[PaletteColor(ramp[2]), PaletteColor(ramp[6]), PaletteColor(ramp[11])]];
}

- (void)pickAtTouch
{
	NSInteger i;

	if (!numcolors || !_tracking)
		return;
	i = (NSInteger)floor((touchx - NSMinX(self.strip) + scroll)/self.swatchWidth);
	i = MAX(0, MIN(i, (NSInteger)numcolors - 1));
	if (colors[i] == _color)
		return;
	self.color = colors[i];
	self.onChange(_color, NO);
}

// Called every tic, for what goes on without the finger moving
- (void)tick
{
	if (nametics > 0 && --nametics == 0)
		self.needsDisplay = YES;

	if (_tracking)
		speed = speed*0.5 + (scroll - lastscroll)*0.5;
	else if (fabs(speed) > 0.2)
	{
		[self setScroll:scroll + speed];
		speed = (scroll == lastscroll) ? 0 : speed*SCROLLFRICTION; // stop at the ends
	}
	else
		speed = 0;
	lastscroll = scroll;
}

- (void)trackTouches:(NSEvent *)event
{
	NSTouch *touch = [event touchesMatchingPhase:NSTouchPhaseAny inView:self].anyObject;

	if (touch && _tracking)
		[self touchMovedTo:[touch locationInView:self].x];
}

- (void)touchMovedTo:(CGFloat)x
{
	touchx = x;
	if (!self.scrolls)
		[self pickAtTouch];
	else
	{
		if (!dragged && fabs(x - startx) >= DRAGDISTANCE)
		{
			dragged = YES;
			startx = x; // don't jump
		}
		if (dragged)
			[self setScroll:startscroll + startx - x];
	}
	self.needsDisplay = YES;
}

- (void)touchBeganAt:(CGFloat)x
{
	_tracking = YES;
	oldcolor = _color;
	dragged = (fabs(speed) > 1); // only stops the scrolling
	speed = 0;
	nametics = 0;
	startx = x;
	startscroll = lastscroll = scroll;
	[self touchMovedTo:x];
}

- (void)touchEnded
{
	const BOOL scrolled = (self.scrolls && dragged);

	if (!scrolled)
	{
		[self pickAtTouch];
		nametics = NAMETICS;
	}
	_tracking = NO;
	self.needsDisplay = YES;
	if (!scrolled)
		self.onChange(_color, YES);
}

- (void)touchesBeganWithEvent:(NSEvent *)event
{
	NSTouch *touch = [event touchesMatchingPhase:NSTouchPhaseBegan inView:self].anyObject;

	if (_enabled && !_tracking && touch)
		[self touchBeganAt:[touch locationInView:self].x];
}

- (void)touchesMovedWithEvent:(NSEvent *)event
{
	[self trackTouches:event];
}

- (void)touchesEndedWithEvent:(NSEvent *)event
{
	if (!_tracking)
		return;
	[self trackTouches:event];
	[self touchEnded];
}

- (void)touchesCancelledWithEvent:(NSEvent *)event
{
	(void)event;
	if (!_tracking)
		return;
	_tracking = NO;
	speed = 0;
	self.color = oldcolor;
	self.needsDisplay = YES;
	self.onChange(_color, NO);
}

@end

// ==========================================================================
// THE TOUCH BAR ITSELF
// ==========================================================================

static NSString *const itemHUD = @"org.stjr.srb2legacy.touchbar.hud";
static NSString *const itemLives = @"org.stjr.srb2legacy.touchbar.lives";
static NSString *const itemRetry = @"org.stjr.srb2legacy.touchbar.retry";
static NSString *const itemPlayer = @"org.stjr.srb2legacy.touchbar.player";
static NSString *const itemSkins = @"org.stjr.srb2legacy.touchbar.skins";
static NSString *const itemColors = @"org.stjr.srb2legacy.touchbar.colors";
static NSString *const itemMenu = @"org.stjr.srb2legacy.touchbar.menu";
static NSString *const scrubberFace = @"face";

static NSString *HardwareModel(void)
{
	char model[64] = "";
	size_t size = sizeof model;

	if (sysctlbyname("hw.model", model, &size, NULL, 0) != 0)
		return @"";
	model[sizeof model - 1] = '\0';
	return @(model);
}

// These have Esc on the Touch Bar, later ones have a real key.
static boolean HasTouchBarEscape(void)
{
	return [@[@"MacBookPro13,2", @"MacBookPro13,3", @"MacBookPro14,2", @"MacBookPro14,3",
		@"MacBookPro15,1", @"MacBookPro15,2", @"MacBookPro15,3", @"MacBookPro15,4"] containsObject:HardwareModel()];
}

API_AVAILABLE(macos(10.12.2))
@interface TouchBarController : NSObject <NSTouchBarDelegate, NSScrubberDataSource, NSScrubberDelegate, NSScrubberFlowLayoutDelegate>
- (void)start;
- (void)stop;
@end

@implementation TouchBarController
{
	NSTimer *timer;
	NSTouchBar *bar, *playerbar;
	HUDRowView *hudview, *livesview;
	NSPopoverTouchBarItem *playeritem;
	NSScrubber *scrubber;
	ColorSliderView *slider;
	hudstate_t state;
	INT32 shownskins, shownskin;
	UINT16 showncolor, shownwads;
	UINT32 shownversion;
	INT32 colorcheck;
	NSTimeInterval syncafter;
}

- (void)start
{
	if (timer)
		return;
	// SDL runs the main run loop whenever the game polls events, so this needs no hook there.
	timer = [NSTimer timerWithTimeInterval:1.0/TICRATE target:self selector:@selector(update) userInfo:nil repeats:YES];
	[NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
}

- (void)stop
{
	[timer invalidate];
	timer = nil;
	hudvisible = false;
	if (bar && NSApp.touchBar == bar)
		NSApp.touchBar = nil;
	bar = nil;
}

- (void)createBar
{
	hudview = [HUDRowView new];
	livesview = [HUDRowView new];
	slider = [ColorSliderView new];
	memset(&state, 0, sizeof state);
	shownskins = shownskin = -1;
	showncolor = shownwads = 0;
	shownversion = 0;

	scrubber = [[NSScrubber alloc] initWithFrame:NSMakeRect(0, 0, SCRUBBERWIDTH, BARHEIGHT)];
	[scrubber registerClass:[NSScrubberImageItemView class] forItemIdentifier:scrubberFace];
	scrubber.scrubberLayout = [NSScrubberFlowLayout new];
	scrubber.mode = NSScrubberModeFree;
	scrubber.selectionOverlayStyle = NSScrubberSelectionStyle.outlineOverlayStyle;
	scrubber.showsAdditionalContentIndicators = YES;
	scrubber.dataSource = self;
	scrubber.delegate = self;
	[scrubber.widthAnchor constraintEqualToConstant:SCRUBBERWIDTH].active = YES;

	__weak TouchBarController *weakself = self;
	slider.onChange = ^(UINT16 color, BOOL done) {
		[weakself pickColor:color done:done];
	};

	playerbar = [NSTouchBar new];
	playerbar.delegate = self;
	playerbar.defaultItemIdentifiers = @[itemSkins, itemColors];

	playeritem = [[NSPopoverTouchBarItem alloc] initWithIdentifier:itemPlayer];
	playeritem.collapsedRepresentationLabel = @"Skin";
	playeritem.popoverTouchBar = playerbar;

	bar = [NSTouchBar new];
	bar.delegate = self;
	if (HasTouchBarEscape())
		bar.escapeKeyReplacementItemIdentifier = itemMenu;
	NSApp.touchBar = bar;
}

- (NSTouchBarItem *)touchBar:(NSTouchBar *)touchbar makeItemForIdentifier:(NSTouchBarItemIdentifier)identifier
{
	NSCustomTouchBarItem *item;
	NSView *view = nil;

	(void)touchbar;
	if ([identifier isEqualToString:itemPlayer])
		return playeritem;
	else if ([identifier isEqualToString:itemHUD])
		view = hudview;
	else if ([identifier isEqualToString:itemLives])
		view = livesview;
	else if ([identifier isEqualToString:itemSkins])
		view = scrubber;
	else if ([identifier isEqualToString:itemColors])
		view = slider;
	else if ([identifier isEqualToString:itemRetry])
		view = [NSButton buttonWithTitle:@"Retry" image:[NSImage imageNamed:NSImageNameTouchBarRefreshTemplate]
			target:self action:@selector(retry)];
	else if ([identifier isEqualToString:itemMenu])
		view = [NSButton buttonWithTitle:@"menu" target:self action:@selector(openMenu)];

	if (!view)
		return nil;
	item = [[NSCustomTouchBarItem alloc] initWithIdentifier:identifier];
	item.view = view;
	if (view == hudview || view == livesview)
		item.visibilityPriority = NSTouchBarItemPriorityHigh;
	return item;
}

// ----- Actions. These run while events are polled, so leave the work to the game's own queues. -----

- (void)openMenu
{
	event_t event = {0};

	event.data1 = KEY_ESCAPE;
	event.type = ev_keydown;
	D_PostEvent(&event);
	event.type = ev_keyup;
	D_PostEvent(&event);
}

- (void)retry
{
	COM_BufAddText("touchbar_retry\n");
}

- (void)pickColor:(UINT16)color done:(BOOL)done
{
	[self showSkin:shownskin color:color];
	if (!done)
		return;
	COM_BufAddText(va("%s %d\n", cv_playercolor.name, color));
	syncafter = NSProcessInfo.processInfo.systemUptime + SYNCDELAY;
}

- (void)scrubber:(NSScrubber *)view didSelectItemAtIndex:(NSInteger)index
{
	(void)view;
	if (index < 0 || index >= numskins)
		return;
	[self showSkin:(INT32)index color:showncolor];
	COM_BufAddText(va("%s \"%s\"\n", cv_skin.name, skins[index].name));
	syncafter = NSProcessInfo.processInfo.systemUptime + SYNCDELAY;
}

// ----- Skins -----

- (NSInteger)numberOfItemsForScrubber:(NSScrubber *)view
{
	(void)view;
	return MAX(shownskins, 0);
}

- (NSScrubberItemView *)scrubber:(NSScrubber *)view viewForItemAtIndex:(NSInteger)index
{
	NSScrubberImageItemView *item = [view makeItemWithIdentifier:scrubberFace owner:nil];
	NSImage *face = GetFace((INT32)index, showncolor, false);

	if (face)
		item.image = face;
	return item;
}

- (NSSize)scrubber:(NSScrubber *)view layout:(NSScrubberFlowLayout *)layout sizeForItemAtIndex:(NSInteger)index
{
	(void)view;
	(void)layout;
	(void)index;
	return NSMakeSize(FACESIZE + 10, BARHEIGHT);
}

- (void)showSkin:(INT32)skin color:(UINT16)color
{
	const boolean newskins = (shownskins != numskins || shownwads != numwadfiles);
	const boolean newcolors = (newskins || shownversion != colorversion);
	const boolean recolor = (newcolors || showncolor != color);

	if (recolor || shownskin != skin)
		playeritem.collapsedRepresentationImage = GetFace(skin, color, false);

	shownskins = numskins;
	shownskin = skin;
	showncolor = color;
	shownwads = numwadfiles;
	shownversion = colorversion;

	if (newskins)
		[scrubber reloadData];
	else if (recolor) // without interrupting any scrolling
	{
		for (INT32 i = 0; i < numskins; i++)
		{
			NSScrubberItemView *item = [scrubber itemViewForItemAtIndex:i];

			if ([item isKindOfClass:[NSScrubberImageItemView class]])
				((NSScrubberImageItemView *)item).image = GetFace(i, color, false);
		}
	}
	if (scrubber.selectedIndex != skin)
	{
		scrubber.selectedIndex = skin;
		[scrubber scrollItemAtIndex:skin toAlignment:NSScrubberAlignmentNone];
	}
	slider.color = color;
	if (newcolors)
		[slider reloadColors];
}

// ----- HUD -----

- (hudstate_t)currentState
{
	const player_t *player = &players[displayplayer];
	const boolean racing = (gametype == GT_RACE || gametype == GT_COMPETITION);
	hudstate_t new;

	memset(&new, 0, sizeof new); // compared with memcmp
	new.numwads = numwadfiles;
	new.colorversion = colorversion;
	new.skin = player->skin;
	new.color = player->skincolor;

	if ((maptol & TOL_NIGHTS) && !racing)
	{
		const mobj_t *capsule = player->capsule;

		new.nights = true;
		new.special = G_IsSpecialStage(gamemap);
		new.score = !player->exiting && LUA_HudEnabled(hud_nightsscore);
		new.scorenum = player->marescore;
		new.time = !player->exiting && player->nightstime > 0 && LUA_HudEnabled(hud_nightstime);
		new.tics = player->nightstime;
		if (new.special) // the lowest time counts
			for (INT32 i = 0; i < MAXPLAYERS; i++)
				if (playeringame[i] && (players[i].pflags & PF_NIGHTSMODE) && players[i].nightstime < new.tics)
					new.tics = players[i].nightstime;
		new.tics -= new.tics % TICRATE; // always whole seconds, cv_timetic is only for the record timer
		new.ticsonly = (cv_timetic.value == 3);

		if (new.score && modeattacking == ATTACKING_NIGHTS)
		{
			new.recordtime = true;
			new.maretics = (player->realtime > player->marebegunat) ? player->realtime - player->marebegunat : 0;
		}

		new.rings = LUA_HudEnabled(hud_nightsrings);
		new.iconframe = new.special ? 0 : (leveltime/2) % 12;
		if (capsule && capsule->spawnpoint && capsule->spawnpoint->angle > 0)
		{
			const INT32 total = capsule->spawnpoint->angle;

			new.capsule = true;
			new.capsulefill = max(0, min((total - capsule->health)*88/total, 88));
			new.arrowframe = (leveltime/2) % 8;
		}
	}
	else
	{
		new.score = LUA_HudEnabled(hud_score);
		new.scorenum = player->score;
		new.time = LUA_HudEnabled(hud_time);
		new.tics = player->realtime;
		new.ticsonly = (cv_timetic.value == 3);
		new.centiseconds = (cv_timetic.value == 1 || cv_timetic.value == 2 || modeattacking || marathonmode);
		if (!new.ticsonly && !new.centiseconds)
			new.tics -= new.tics % TICRATE; // no need to redraw every tic
		new.rings = LUA_HudEnabled(hud_rings) && !(maptol & TOL_NIGHTS);
		new.ringflash = (player->health <= 1 && (leveltime/5 & 1));
		new.lives = G_GametypeUsesLives() && LUA_HudEnabled(hud_lives) && !(maptol & TOL_NIGHTS) && player->skincolor;
		new.livesnum = player->lives;
		new.super = (player->powers[pw_super] || (player->pflags & PF_NIGHTSMODE));
	}

	if ((maptol & TOL_NIGHTS) && (player->pflags & PF_NIGHTSMODE) && LUA_HudEnabled(hud_nightsdrill))
	{
		new.drill = true;
		new.drillfill = min(player->drillmeter/20, 96);
		new.drilling = !!(player->pflags & PF_DRILLING);
	}

	new.ringnum = max(player->health - 1, 0);
	if (G_IsSpecialStage(gamemap)) // everyone's rings count
	{
		new.ringnum = 0;
		for (INT32 i = 0; i < MAXPLAYERS; i++)
			if (playeringame[i] && players[i].health > 1)
				new.ringnum += players[i].health - 1;
	}
	if (new.capsule)
		new.enoughrings = (new.ringnum >= player->capsule->health);

	return new;
}

- (hudstate_t)tallyState
{
	hudstate_t new;

	memset(&new, 0, sizeof new); // compared with memcmp
	new.numwads = numwadfiles;
	new.colorversion = colorversion;
	new.score = new.time = true;
	new.scorenum = tally.score;
	new.tics = tally.tics;
	new.ticsonly = (cv_timetic.value == 3);
	new.centiseconds = (cv_timetic.value == 1 || cv_timetic.value == 2 || modeattacking);
	return new;
}

// Capsule progress above the drill meter
- (void)drawBars
{
	if (state.capsule)
	{
		[hudview placePatch:"CAPSBAR" color:0 x:5 y:6 width:0 scale:1];
		if (state.capsulefill)
			[hudview placePatch:"CAPSFILL" color:0 x:6 y:7 width:state.capsulefill scale:1];
	}
	if (state.drill)
	{
		[hudview placePatch:"DRILLBAR" color:0 x:0 y:16 width:0 scale:1];
		if (state.drillfill)
			[hudview placePatch:state.drilling ? "DRILLFI2" : "DRILLFI1" color:0 x:2 y:19 width:state.drillfill scale:1];
	}
	[hudview addSpace:112/HUDSCALE];
}

// The same layout as ST_drawNiGHTSHUD, but in a row
- (void)drawNightsState
{
	if (state.rings)
	{
		const char *arrow;
		CGFloat right;

		if (!state.capsule)
			arrow = "NARROW9";
		else
			arrow = va(state.enoughrings ? "NREDAR%d" : "NARROW%d", state.arrowframe + 1);

		[hudview placePatch:"NBRACKET" color:0 x:0 y:-1 width:0 scale:1];
		if (state.capsule)
		{
			[hudview placePatch:"NBRACKET" color:0 x:56 y:-1 width:0 scale:1];
			[hudview placePatch:"MINICAPS" color:0 x:58 y:3 width:0 scale:1];
		}
		[hudview placePatch:arrow color:0 x:24 y:4 width:0 scale:1];
		[hudview placePatch:state.special ? "NSSHUD" : va("NHUD%d", state.iconframe + 1) color:0 x:8 y:7 width:0 scale:1];

		right = (state.ringnum >= 1000) ? 60 : (state.ringnum >= 100) ? 56 : 52;
		for (INT32 num = state.ringnum;; num /= 10)
		{
			right -= 8;
			[hudview placePatch:va("STTNUM%d", num % 10) color:0 x:right y:10 width:0 scale:1];
			if (num < 10)
				break;
		}
		[hudview addSpace:(state.capsule ? 96 : 72)/HUDSCALE];
	}
	if (state.capsule || state.drill)
		[self drawBars];
	if (state.score)
	{
		[hudview addNightsNumber:state.scorenum digits:1 reserve:5 color:SKINCOLOR_STEELBLUE];
		[hudview addSpace:6];
	}
	if (state.time)
	{
		const UINT16 color = (state.tics < 10*TICRATE) ? SKINCOLOR_RED : SKINCOLOR_SUPER4;

		[hudview addNightsNumber:state.tics/TICRATE digits:1 reserve:3 color:color];
		[hudview addSpace:8];
	}
	if (state.recordtime)
	{
		[hudview placePatch:"NGRTIMER" color:0 x:0 y:6 width:0 scale:HUDSCALE];
		[hudview addSpace:16];
		[self drawTime:state.maretics ticsonly:state.ticsonly centiseconds:true];
	}
}

- (void)drawTime:(tic_t)tics ticsonly:(boolean)ticsonly centiseconds:(boolean)centiseconds
{
	if (ticsonly)
	{
		[hudview addNumber:tics digits:1 reserve:5];
		return;
	}
	[hudview addNumber:G_TicsToMinutes(tics, true) digits:1 reserve:1];
	[hudview addPatch:"SBOCOLON" advance:8];
	[hudview addNumber:G_TicsToSeconds(tics) digits:2 reserve:2];
	if (centiseconds)
	{
		[hudview addPatch:"SBOPERIO" advance:8];
		[hudview addNumber:G_TicsToCentiseconds(tics) digits:2 reserve:2];
	}
}

- (void)drawNormalState
{
	if (state.score)
	{
		[hudview addPatch:"SBOSCORE" advance:0];
		[hudview addSpace:5];
		[hudview addNumber:state.scorenum digits:1 reserve:6];
		[hudview addSpace:8];
	}
	if (state.time)
	{
		[hudview addPatch:"SBOTIME" advance:0];
		[hudview addSpace:5];
		[self drawTime:state.tics ticsonly:state.ticsonly centiseconds:state.centiseconds];
		[hudview addSpace:12];
	}
	if (state.rings)
	{
		[hudview addPatch:state.ringflash ? "RRINGS" : "SBORINGS" advance:0];
		[hudview addSpace:5];
		[hudview addNumber:state.ringnum digits:1 reserve:3];
	}
	if (state.drill) // NiGHTS stages in race
		[self drawBars];
}

- (void)drawState
{
	[hudview begin];
	if (state.nights)
		[self drawNightsState];
	else
		[self drawNormalState];
	[hudview end];

	[livesview begin];
	if (state.lives)
	{
		[livesview addFace:GetFace(state.skin, state.color, state.super)];
		[livesview addSpace:4];
		[livesview addPatch:"STLIVEX" advance:0];
		[livesview addSpace:4];
		[livesview addNumber:state.livesnum digits:1 reserve:2];
	}
	[livesview end];
}

// ----- Update -----

- (void)update
{
	const boolean ingame = (gamestate == GS_LEVEL && playeringame[displayplayer]);
	const boolean showtally = (gamestate == GS_INTERMISSION && intertype == int_coop && tally.ready);
	const boolean showhud = (showtally || (ingame && !splitscreen && !objectplacing)); // splitscreen has two HUDs
	const boolean showplayer = (netgame && !demoplayback && gamestate == GS_LEVEL && playeringame[consoleplayer]);
	NSMutableArray<NSTouchBarItemIdentifier> *items;

	if (!NSApp || !graphics_started || levelloading || !numwadfiles)
		return;
	if (!bar)
		[self createBar];
	if (--colorcheck <= 0)
	{
		CheckColors();
		colorcheck = COLORCHECKTICS;
	}
	[slider tick];
	if (gamestate != GS_INTERMISSION)
		tally.ready = false;

	items = [NSMutableArray new];
	if (showhud)
	{
		hudstate_t new = showtally ? [self tallyState] : [self currentState];

		if (memcmp(&new, &state, sizeof new))
		{
			state = new;
			[self drawState];
		}
		[items addObject:itemHUD];
	}
	[items addObject:NSTouchBarItemIdentifierFlexibleSpace];
	if (modeattacking && !demoplayback && ingame)
		[items addObject:itemRetry];
	if (showplayer)
	{
		const player_t *player = &players[consoleplayer];

		slider.enabled = !(G_GametypeHasTeams() && player->ctfteam); // teams have their own colors
		// Leave a pick alone until the server had time to answer.
		if (!slider.tracking && NSProcessInfo.processInfo.systemUptime >= syncafter)
			[self showSkin:player->skin color:player->skincolor];
		[items addObject:itemPlayer];
	}
	else if (playerbar.visible)
		[playeritem dismissPopover:nil];
	if (showhud && state.lives)
		[items addObject:itemLives];

	if (![bar.defaultItemIdentifiers isEqualToArray:items])
		bar.defaultItemIdentifiers = items;

	// The Touch Bar turns off without keyboard or trackpad input, for example when using a gamepad.
	hudvisible = (showhud && bar.visible && !playerbar.visible
		&& CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateHIDSystemState, kCGAnyInputEventType) < SLEEPTIME);
}

@end

// ==========================================================================
// INTERFACE
// ==========================================================================

static void Command_TouchBarRetry_f(void)
{
	if (modeattacking && !demoplayback && gamestate == GS_LEVEL)
		M_ModeAttackRetry(0);
}

static void TouchBar_OnChange(void)
{
	if (@available(macOS 10.12.2, *))
	{
		static TouchBarController *controller;

		if (!controller)
			controller = [TouchBarController new];
		if (cv_touchbar.value)
			[controller start];
		else
			[controller stop];
	}
}

boolean OSX_TouchBarShowsHUD(void)
{
	return hudvisible;
}

boolean OSX_TouchBarShowsTally(UINT32 score, tic_t tics)
{
	tally.score = score;
	tally.tics = tics;
	tally.ready = true;
	return hudvisible;
}

void OSX_InitTouchBar(void)
{
	CV_RegisterVar(&cv_touchbar);
	COM_AddCommand("touchbar_retry", NULL, Command_TouchBarRetry_f);
}
