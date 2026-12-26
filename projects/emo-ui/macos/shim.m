// shim.m — the AppKit vocabulary `ui_macos.emo` declares.
//
// Every verb is one C symbol. Emo cannot name an Objective-C selector,
// a struct parameter, or a method chain (E4200: Foreign, Int64,
// Float64, Bool, String, Void), so this file is the whole of what the
// application cannot write itself; the layout, the tree walk, and the
// event loop are Emo side.
//
// The sink arrives through the callback contract: `ui_run` takes the
// `ui.Events` interface as a foreign parameter, which the compiler
// expands to a function pointer plus its userdata (`CHECK.md`). A click
// calls the pair with the button's tag and an empty text; a field's
// edited text calls it with the tag and what was typed.
//
// Frames are placed from the window's top-left, the same origin the box
// model in `box.emo` measures from; AppKit's content view is
// bottom-left, so `ui_place` flips y.
//
// A frame keeps the widgets the diff continues — `ui_place` moves a view
// as readily as it places a new one — and `ui_set_text` and `ui_remove`
// are the two verbs a kept frame needs beside it. A kept field's text is
// written back only where it differs from the model's; a programmatic
// `stringValue` write fires no `controlTextDidChange`, so the write can
// never read as typing.
//
//   EMO_GUI_AUTOTEST=1 ./app    runs the script's steps in order, a
//                               tag clicked and `tag=text` typed into
//                               the field carrying the tag, then
//                               terminates — the corpus gate runs with
//                               no one at the keyboard

#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>

#include <stdlib.h>
#include <string.h>

// The compiler's own declarations for every foreign def above. A
// signature that drifts on either side now fails at cc time.
#include "emo_defs.h"

// Emo handles are pointer-sized Int64s; ARC requires the __bridge hop
// through void * in both directions.
static inline id handle_to_id(int64_t h) {
  return (__bridge id)(void *)(uintptr_t)h;
}
static inline int64_t id_to_handle(id o) {
  return (int64_t)(uintptr_t)(__bridge void *)o;
}

static NSWindow *g_window = nil;
static double g_height = 0.0;

// The widgets this process made. A frame keeps the widgets the diff
// continues, and the number is how a gate sees it: EMO_GUI_COUNT names a
// file the autotest writes it to as the run leaves — never one of the
// program's own streams, whose bytes are the program's.
static int g_made = 0;

typedef void (*emo_sink_fn)(int64_t tag, const char *text, int64_t key,
                            void *userdata);
static emo_sink_fn g_sink = NULL;
static void *g_sink_data = NULL;

// The pointer sink (step 97): the second single-method interface, its
// own function pointer and userdata.
// The pointer sink: the kind and the modifier bits ride one integer
// (kind in the low byte) — the metal's dynamic call caps at eight
// arguments including the receiver.
typedef void (*emo_point_fn)(int64_t tag, int64_t code, double x, double y,
                             double dx, double dy, void *userdata);
static emo_point_fn g_point = NULL;
static void *g_point_data = NULL;

// Every button is wired to this one action, and every editable field
// takes this one object as its delegate: the tag is the whole message,
// so no per-control selector or target is needed. The object exists
// before `ui_run` because a frame's controls are made during `mount`,
// which is painted before the run loop starts.
@interface EmoSink : NSObject <NSApplicationDelegate, NSTextFieldDelegate>
@end
static EmoSink *g_delegate = nil;

// ---- The ten verbs -----------------------------------------------------

int64_t ui_window_make(const char *title_utf8, double w, double h) {
  // The count's file is emptied with the window, so a run that never
  // reaches its end leaves none of a run before's.
  const char *count_path = getenv("EMO_GUI_COUNT");
  if (count_path != NULL) {
    FILE *count = fopen(count_path, "w");
    if (count != NULL) {
      fclose(count);
    }
  }
  @autoreleasepool {
    NSWindow *win = [[NSWindow alloc]
        initWithContentRect:NSMakeRect(0, 0, w, h)
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                            NSWindowStyleMaskMiniaturizable
                    backing:NSBackingStoreBuffered
                      defer:NO];
    win.title = [NSString stringWithUTF8String:title_utf8];
    // The canvas views read the pointer as it moves, not only on a
    // drag (step 97).
    win.acceptsMouseMovedEvents = YES;
    g_window = win;
    g_height = h;
    return id_to_handle(win);
  }
}

int64_t ui_label_make(const char *text_utf8) {
  g_made++;
  @autoreleasepool {
    NSTextField *label = [[NSTextField alloc] initWithFrame:NSZeroRect];
    label.stringValue = [NSString stringWithUTF8String:text_utf8];
    label.editable = NO;
    label.selectable = NO;
    label.bordered = NO;
    label.drawsBackground = NO;
    label.font = [NSFont systemFontOfSize:13.0];
    [g_window.contentView addSubview:label];
    return id_to_handle(label);
  }
}

int64_t ui_button_make(const char *text_utf8) {
  g_made++;
  @autoreleasepool {
    NSButton *btn = [[NSButton alloc] initWithFrame:NSZeroRect];
    btn.title = [NSString stringWithUTF8String:text_utf8];
    btn.bezelStyle = NSBezelStyleRounded;
    [g_window.contentView addSubview:btn];
    return id_to_handle(btn);
  }
}

// An editable field. The initial text is set before `ui_run` stores the
// sink, so even if a programmatic write did deliver, it would reach no
// one; from then on `ui_set_text`'s compare-and-skip keeps the writes
// honest.
int64_t ui_entry_make(const char *text_utf8) {
  g_made++;
  @autoreleasepool {
    NSTextField *entry = [[NSTextField alloc] initWithFrame:NSZeroRect];
    entry.stringValue = [NSString stringWithUTF8String:text_utf8];
    entry.editable = YES;
    entry.selectable = YES;
    entry.bordered = YES;
    entry.font = [NSFont systemFontOfSize:13.0];
    if (g_delegate == nil) {
      g_delegate = [EmoSink new];
    }
    entry.delegate = g_delegate;
    [g_window.contentView addSubview:entry];
    return id_to_handle(entry);
  }
}

// ---- The canvas (step 96) ---------------------------------------------
//
// A canvas node is an image view over a bitmap the scene is drawn into.
// The bitmap is created once, at the node's size; a frame clears it and
// replays the scene, and `ui_canvas_flush` hands the view the image. The
// context is flipped once so the scene's top-left origin is the window's,
// the same origin `box.emo` measures from.

@interface EmoCanvas : NSImageView
@property(nonatomic) CGContextRef ctx;
@property(nonatomic) NSBitmapImageRep *rep;
@property(nonatomic) NSInteger cw;
@property(nonatomic) NSInteger ch;
// The tag this canvas delivers its pointer events on (step 97); -1 is
// no tag. `emoTag` rather than `tag`, which NSView already owns.
@property(nonatomic) int64_t emoTag;
@end

@implementation EmoCanvas
- (void)dealloc {
  if (_ctx != NULL) {
    CGContextRelease(_ctx);
  }
}

// AppKit's view origin is bottom-left; the scene's is top-left, and the
// canvas's local point is the one the application maps. `convertPoint`
// gives the window point in the view, so the flip is one subtraction.
- (void)emit:(NSEvent *)event kind:(int64_t)kind {
  if (g_point == NULL || self.emoTag < 0) {
    return;
  }
  NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
  double y = self.bounds.size.height - p.y;
  double dx = 0.0;
  double dy = 0.0;
  if (kind == 4) {
    dx = event.scrollingDeltaX;
    dy = event.scrollingDeltaY;
  }
  int64_t mods = 0;
  NSEventModifierFlags flags = event.modifierFlags;
  if (flags & NSEventModifierFlagShift) mods |= 1;
  if (flags & NSEventModifierFlagControl) mods |= 2;
  if (flags & NSEventModifierFlagOption) mods |= 4;
  if (flags & NSEventModifierFlagCommand) mods |= 8;
  g_point(self.emoTag, (mods << 8) | kind, p.x, y, dx, dy, g_point_data);
}

- (void)mouseMoved:(NSEvent *)event {
  [self emit:event kind:1];
}

- (void)mouseDown:(NSEvent *)event {
  [self emit:event kind:2];
}

- (void)mouseUp:(NSEvent *)event {
  [self emit:event kind:3];
}

- (void)scrollWheel:(NSEvent *)event {
  [self emit:event kind:4];
}

- (void)mouseEntered:(NSEvent *)event {
  [self emit:event kind:5];
}

- (void)mouseExited:(NSEvent *)event {
  [self emit:event kind:6];
}

- (BOOL)acceptsFirstMouse:(NSEvent *)event {
  return YES;
}
@end

static CGFloat ch8(int64_t v) { return (CGFloat)(v & 255) / 255.0; }

int64_t ui_canvas_make(double w, double h) {
  g_made++;
  @autoreleasepool {
    NSInteger pw = (NSInteger)w;
    NSInteger ph = (NSInteger)h;
    if (pw < 1) pw = 1;
    if (ph < 1) ph = 1;
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL
                     pixelsWide:pw
                     pixelsHigh:ph
                  bitsPerSample:8
                samplesPerPixel:4
                       hasAlpha:YES
                       isPlanar:NO
                 colorSpaceName:NSCalibratedRGBColorSpace
                    bytesPerRow:0
                   bitsPerPixel:0];
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef cg = CGBitmapContextCreate(
        rep.bitmapData, pw, ph, 8, rep.bytesPerRow, cs,
        (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    CGContextTranslateCTM(cg, 0, ph);
    CGContextScaleCTM(cg, 1, -1);
    EmoCanvas *view = [[EmoCanvas alloc] initWithFrame:NSZeroRect];
    view.ctx = cg;
    view.rep = rep;
    view.cw = pw;
    view.ch = ph;
    view.emoTag = -1;
    view.imageScaling = NSImageScaleAxesIndependently;
    NSTrackingArea *area = [[NSTrackingArea alloc]
        initWithRect:NSZeroRect
             options:NSTrackingMouseMoved |
                     NSTrackingMouseEnteredAndExited |
                     NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect
               owner:view
            userInfo:nil];
    [view addTrackingArea:area];
    [g_window.contentView addSubview:view];
    return id_to_handle(view);
  }
}

void ui_canvas_clear(int64_t child) {
  @autoreleasepool {
    EmoCanvas *v = (EmoCanvas *)handle_to_id(child);
    CGContextClearRect(v.ctx, CGRectMake(0, 0, v.cw, v.ch));
  }
}

void ui_canvas_rect(int64_t child, double x, double y, double w, double h,
                    int64_t r, int64_t g, int64_t b, int64_t a) {
  @autoreleasepool {
    EmoCanvas *v = (EmoCanvas *)handle_to_id(child);
    CGContextSaveGState(v.ctx);
    CGContextSetRGBFillColor(v.ctx, ch8(r), ch8(g), ch8(b), ch8(a));
    CGContextFillRect(v.ctx, CGRectMake(x, y, w, h));
    CGContextRestoreGState(v.ctx);
  }
}

void ui_canvas_line(int64_t child, double x1, double y1, double x2,
                    double y2, double width, int64_t r, int64_t g,
                    int64_t b, int64_t a) {
  @autoreleasepool {
    EmoCanvas *v = (EmoCanvas *)handle_to_id(child);
    CGContextSaveGState(v.ctx);
    CGContextSetRGBStrokeColor(v.ctx, ch8(r), ch8(g), ch8(b), ch8(a));
    CGContextSetLineWidth(v.ctx, width);
    CGContextMoveToPoint(v.ctx, x1, y1);
    CGContextAddLineToPoint(v.ctx, x2, y2);
    CGContextStrokePath(v.ctx);
    CGContextRestoreGState(v.ctx);
  }
}

// The pen is the baseline. `drawAtPoint:` puts the text's top-left there
// in a flipped context, so the baseline moves up by the font's ascender;
// the anchor moves it sideways by the measured width.
void ui_canvas_text(int64_t child, double x, double y, const char *body,
                    double size, int64_t anchor, int64_t weight, int64_t r,
                    int64_t g, int64_t b, int64_t a) {
  @autoreleasepool {
    EmoCanvas *v = (EmoCanvas *)handle_to_id(child);
    NSGraphicsContext *gctx =
        [NSGraphicsContext graphicsContextWithCGContext:v.ctx flipped:YES];
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:gctx];
    NSFont *font = weight == 1 ? [NSFont boldSystemFontOfSize:size]
                               : [NSFont systemFontOfSize:size];
    NSColor *color = [NSColor colorWithSRGBRed:ch8(r)
                                         green:ch8(g)
                                          blue:ch8(b)
                                         alpha:ch8(a)];
    NSDictionary *attrs = @{
      NSFontAttributeName : font,
      NSForegroundColorAttributeName : color
    };
    NSString *text = [NSString stringWithUTF8String:body];
    NSSize sz = [text sizeWithAttributes:attrs];
    double ox = x;
    if (anchor == 1) ox -= sz.width / 2.0;
    if (anchor == 2) ox -= sz.width;
    [text drawAtPoint:NSMakePoint(ox, y - font.ascender)
       withAttributes:attrs];
    [NSGraphicsContext restoreGraphicsState];
  }
}

// The tag the canvas delivers its pointer events on (step 97). A kept
// canvas re-registers it every frame, so a changed tag is a wiring
// change rather than a new widget.
void ui_canvas_tag(int64_t child, int64_t tag) {
  ((EmoCanvas *)handle_to_id(child)).emoTag = tag;
}

void ui_canvas_flush(int64_t child) {
  @autoreleasepool {
    EmoCanvas *v = (EmoCanvas *)handle_to_id(child);
    NSImage *image = [[NSImage alloc] initWithSize:NSMakeSize(v.cw, v.ch)];
    [image addRepresentation:v.rep];
    v.image = image;
    [v setNeedsDisplay:YES];
  }
}

void ui_place(int64_t child, double x, double y, double w, double h) {
  @autoreleasepool {
    NSView *view = handle_to_id(child);
    view.frame = NSMakeRect(x, g_height - y - h, w, h);
  }
}

// A kept widget shows the frame's text: a button's title, a label's or
// a field's string — the field's only where it differs from the
// model's, so the keystrokes typed since the last frame stay.
void ui_set_text(int64_t child, const char *text_utf8) {
  @autoreleasepool {
    id view = handle_to_id(child);
    NSString *text = [NSString stringWithUTF8String:text_utf8];
    if ([view isKindOfClass:[NSButton class]]) {
      ((NSButton *)view).title = text;
    } else {
      NSTextField *field = (NSTextField *)view;
      if ([field.stringValue isEqualToString:text]) {
        return;
      }
      field.stringValue = text;
    }
  }
}

// A widget no frame keeps leaves the content view, and nothing else is
// touched: that is what lets the others keep their state.
void ui_remove(int64_t child) {
  @autoreleasepool {
    [handle_to_id(child) removeFromSuperview];
  }
}

// A control's tag is whatever the frame gave it last: the verb runs
// again for a kept control whose event changed, and the target and
// action are the same ones every time. A field's action is the Enter
// delivery — AppKit fires it when the person presses Return in the
// field — and its delegate was set at `ui_entry_make`.
void ui_connect(int64_t child, int64_t tag) {
  @autoreleasepool {
    id view = handle_to_id(child);
    if (g_delegate == nil) {
      g_delegate = [EmoSink new];
    }
    if ([view isKindOfClass:[NSButton class]]) {
      NSButton *btn = (NSButton *)view;
      btn.tag = tag;
      btn.target = g_delegate;
      btn.action = @selector(clicked:);
    } else if ([view isKindOfClass:[NSTextField class]]) {
      NSTextField *field = (NSTextField *)view;
      field.tag = tag;
      field.target = g_delegate;
      field.action = @selector(submitted:);
    }
  }
}

// The application's focus decision (step 98): the field becomes the
// first responder, and its caret is placed after the focus so the field
// editor exists.
void ui_focus(int64_t child) {
  @autoreleasepool {
    NSView *view = handle_to_id(child);
    [g_window makeFirstResponder:view];
  }
}

void ui_set_selection(int64_t child, int64_t caret) {
  @autoreleasepool {
    id view = handle_to_id(child);
    if (![view isKindOfClass:[NSTextField class]]) {
      return;
    }
    NSTextField *field = (NSTextField *)view;
    NSInteger len = (NSInteger)field.stringValue.length;
    NSInteger at = caret < 0 ? 0 : (NSInteger)caret;
    if (at > len) {
      at = len;
    }
    NSText *editor = [field currentEditor];
    if (editor != nil) {
      [editor setSelectedRange:NSMakeRange(at, 0)];
    }
  }
}

int64_t ui_root(void) { return id_to_handle(g_window.contentView); }

// A label's wrap mode (step 105): 0 clips one line, 1 wraps between
// words, 2 truncates the tail on one line. A button's title is a single
// line by nature, so only a text field is touched.
void ui_set_wrap(int64_t child, int64_t mode) {
  id w = handle_to_id(child);
  if (![w isKindOfClass:[NSTextField class]]) {
    return;
  }
  NSTextField *f = (NSTextField *)w;
  if (mode == 2) {
    [f setLineBreakMode:NSLineBreakByTruncatingTail];
    [f setMaximumNumberOfLines:1];
  } else if (mode == 1) {
    [f setLineBreakMode:NSLineBreakByWordWrapping];
    [f setMaximumNumberOfLines:0];
    [f setUsesSingleLineMode:NO];
  } else {
    [f setLineBreakMode:NSLineBreakByClipping];
    [f setMaximumNumberOfLines:1];
  }
}

// The window's live size (step 104): the content view's bounds, so a
// frame laid out after a resize uses the size the person sees.
double ui_window_width(void) {
  return g_window != nil ? g_window.contentView.bounds.size.width : 0.0;
}

double ui_window_height(void) {
  return g_window != nil ? g_window.contentView.bounds.size.height : 0.0;
}

// ---- The look (step 100) ------------------------------------------------
//
// A widget's ink, fill, type and border. The colour crosses as four
// channels in the packed word's order (alpha in the top byte), the same
// the canvas verbs take, so one word means one colour on both paths. The
// family is a real font name ("" the system's), a size of 0.0 leaves the
// widget's own, and a weight of bold sets it as a bold trait on the font
// the widget already has, so a bold label keeps its family.

static NSColor *emo_color(int64_t r, int64_t g, int64_t b, int64_t a) {
  return [NSColor colorWithSRGBRed:(CGFloat)(r & 255) / 255.0
                             green:(CGFloat)(g & 255) / 255.0
                              blue:(CGFloat)(b & 255) / 255.0
                             alpha:(CGFloat)(a & 255) / 255.0];
}

// The rich look's gradient sublayer sits beneath the widget's own drawing
// and leaves when a flat fill replaces the ramp.
static void emo_drop_gradient(NSView *v) {
  if (v == nil || v.layer == nil) {
    return;
  }
  for (CALayer *layer in [v.layer.sublayers copy]) {
    if ([layer.name isEqualToString:@"emo-gradient"]) {
      [layer removeFromSuperlayer];
    }
  }
}

// A label and a button are both NSTextField subclasses (a button through
// its cell), so the text colour and the font are set through whichever
// the handle is; a field edits its own string the same way.
void ui_set_color(int64_t child, int64_t r, int64_t g, int64_t b, int64_t a) {
  @autoreleasepool {
    id view = handle_to_id(child);
    NSColor *c = emo_color(r, g, b, a);
    if ([view isKindOfClass:[NSButton class]]) {
      NSButton *btn = (NSButton *)view;
      NSMutableAttributedString *title =
          [[NSMutableAttributedString alloc] initWithAttributedString:btn.attributedTitle];
      [title addAttribute:NSForegroundColorAttributeName
                    value:c
                    range:NSMakeRange(0, title.length)];
      btn.attributedTitle = title;
    } else if ([view isKindOfClass:[NSTextField class]]) {
      ((NSTextField *)view).textColor = c;
    }
  }
}

void ui_set_fill(int64_t child, int64_t r, int64_t g, int64_t b, int64_t a) {
  @autoreleasepool {
    id view = handle_to_id(child);
    NSColor *c = emo_color(r, g, b, a);
    emo_drop_gradient((NSView *)view);
    if ([view isKindOfClass:[NSButton class]]) {
      ((NSButton *)view).wantsLayer = YES;
      ((NSButton *)view).layer.backgroundColor = c.CGColor;
    } else if ([view isKindOfClass:[NSTextField class]]) {
      NSTextField *field = (NSTextField *)view;
      field.drawsBackground = YES;
      field.backgroundColor = c;
    } else {
      NSView *v = (NSView *)view;
      v.wantsLayer = YES;
      v.layer.backgroundColor = c.CGColor;
    }
  }
}

// A family and a size; a size of 0.0 keeps the widget's own, which is what
// a style that sets only a family asks for.
void ui_set_font(int64_t child, const char *family_utf8, double size,
                 bool bold) {
  @autoreleasepool {
    id view = handle_to_id(child);
    NSControl *control = [view isKindOfClass:[NSControl class]]
                             ? (NSControl *)view
                             : nil;
    if (control == nil) {
      return;
    }
    NSFont *current = control.font ?: [NSFont systemFontOfSize:0.0];
    CGFloat px = (CGFloat)size > 0.0 ? (CGFloat)size : current.pointSize;
    NSString *family = [NSString stringWithUTF8String:family_utf8];
    NSFont *font = nil;
    if (family.length > 0) {
      font = [NSFont fontWithName:family size:px];
    }
    if (font == nil) {
      font = bold ? [NSFont boldSystemFontOfSize:px]
                  : [NSFont systemFontOfSize:px];
    }
    control.font = font;
  }
}

// The border is a layer inset rect, drawn on the widget's own layer; a
// colour of all-zero alpha is AppKit's own (a clear, so no border), and a
// zero width removes it.
void ui_set_border(int64_t child, double width, int64_t r, int64_t g,
                   int64_t b, int64_t a) {
  @autoreleasepool {
    id view = handle_to_id(child);
    NSView *v = (NSView *)view;
    v.wantsLayer = YES;
    if (width <= 0.0) {
      v.layer.borderWidth = 0.0;
      return;
    }
    v.layer.borderWidth = (CGFloat)width;
    v.layer.borderColor = emo_color(r, g, b, a).CGColor;
  }
}

// ---- The rich look (step 108) ------------------------------------------
//
// The gradient is a CAGradientLayer under the widget, replacing the flat
// fill; the shadow is the layer's own shadow; the italic face converts
// the widget's font; the run's seat is the control's alignment.

void ui_set_gradient(int64_t child, int64_t r0, int64_t g0, int64_t b0,
                     int64_t a0, int64_t r1, int64_t g1, int64_t b1,
                     int64_t a1, bool vertical) {
  @autoreleasepool {
    id view = handle_to_id(child);
    if (![view isKindOfClass:[NSView class]]) {
      return;
    }
    NSView *v = (NSView *)view;
    v.wantsLayer = YES;
    if ([view isKindOfClass:[NSButton class]]) {
      ((NSButton *)view).layer.backgroundColor = NSColor.clearColor.CGColor;
    } else if ([view isKindOfClass:[NSTextField class]]) {
      NSTextField *field = (NSTextField *)view;
      field.drawsBackground = YES;
      field.backgroundColor = NSColor.clearColor;
    } else {
      v.layer.backgroundColor = NSColor.clearColor.CGColor;
    }
    CAGradientLayer *g = nil;
    for (CALayer *layer in v.layer.sublayers) {
      if ([layer isKindOfClass:[CAGradientLayer class]] &&
          [layer.name isEqualToString:@"emo-gradient"]) {
        g = (CAGradientLayer *)layer;
      }
    }
    if (g == nil) {
      g = [CAGradientLayer layer];
      g.name = @"emo-gradient";
      [v.layer insertSublayer:g atIndex:0];
    }
    g.frame = v.bounds;
    g.colors = @[
      (id)emo_color(r0, g0, b0, a0).CGColor,
      (id)emo_color(r1, g1, b1, a1).CGColor
    ];
    if (vertical) {
      g.startPoint = CGPointMake(0.5, 1.0);
      g.endPoint = CGPointMake(0.5, 0.0);
    } else {
      g.startPoint = CGPointMake(0.0, 0.5);
      g.endPoint = CGPointMake(1.0, 0.5);
    }
  }
}

void ui_set_italic(int64_t child, bool italic) {
  @autoreleasepool {
    id view = handle_to_id(child);
    if (![view isKindOfClass:[NSControl class]]) {
      return;
    }
    NSControl *control = (NSControl *)view;
    NSFont *font = control.font ?: [NSFont systemFontOfSize:0.0];
    NSFontManager *manager = [NSFontManager sharedFontManager];
    NSFont *converted =
        italic ? [manager convertFont:font toHaveTrait:NSItalicFontMask]
               : [manager convertFont:font toNotHaveTrait:NSItalicFontMask];
    if (converted != nil) {
      control.font = converted;
    }
  }
}

void ui_set_shadow(int64_t child, int64_t r, int64_t g, int64_t b, int64_t a,
                   double radius, double dx, double dy) {
  @autoreleasepool {
    id view = handle_to_id(child);
    if (![view isKindOfClass:[NSView class]]) {
      return;
    }
    NSView *v = (NSView *)view;
    v.wantsLayer = YES;
    v.layer.shadowColor = emo_color(r, g, b, a).CGColor;
    v.layer.shadowOpacity = 1.0f;
    v.layer.shadowRadius = (CGFloat)radius;
    // The style's dy points down; a view's layer coordinates point up.
    v.layer.shadowOffset = CGSizeMake((CGFloat)dx, (CGFloat)(0.0 - dy));
    v.layer.masksToBounds = NO;
  }
}

void ui_set_text_align(int64_t child, int64_t mode) {
  @autoreleasepool {
    id view = handle_to_id(child);
    if (![view isKindOfClass:[NSControl class]]) {
      return;
    }
    NSControl *control = (NSControl *)view;
    if (mode == 1) {
      control.alignment = NSTextAlignmentCenter;
    } else if (mode == 2) {
      control.alignment = NSTextAlignmentRight;
    } else {
      control.alignment = NSTextAlignmentLeft;
    }
  }
}

// ---- The clock (step 99) ------------------------------------------------
//
// The loop hands its subscription set to `ui_clock_clear` plus one verb
// per subscription. Each verb schedules an NSTimer on the main run loop
// in the common modes, so a tick keeps firing while a menu or a tracking
// loop is up. A delivery is the same sink pairing a click uses: the tag
// a frame registered, an empty text and no key — which is why the loop's
// `update` sees a tick exactly as it sees a click.
//
// `schedule` replaces the set whole, so a timer the model no longer
// names is invalidated by the next `ui_clock_clear`; a repeating timer
// re-arms itself while a one-shot does not.

static NSMutableArray *g_clock_timers = nil;

static void emo_clock_deliver(int64_t tag) {
  if (g_sink != NULL) {
    g_sink(tag, "", 0, g_sink_data);
  }
}

// The window's resize (step 104): the tag the model's `on_resize` named,
// or -1 when it names none. The observer is installed once, on the window
// `ui_window_make` made, and delivers through the same sink a click uses.
static int64_t g_resize_tag = -1;

void ui_watch_resize(int64_t tag) {
  g_resize_tag = tag;
  static BOOL installed = NO;
  if (installed || g_window == nil) {
    return;
  }
  installed = YES;
  NSWindow *w = g_window;
  [[NSNotificationCenter defaultCenter]
      addObserverForName:NSWindowDidResizeNotification
                  object:w
                   queue:[NSOperationQueue mainQueue]
              usingBlock:^(NSNotification *note) {
                g_height = w.contentView.bounds.size.height;
                if (g_resize_tag >= 0) {
                  emo_clock_deliver(g_resize_tag);
                }
              }];
}

// The window's wheel (step 104): a local monitor sees every scroll event
// with the window point, flipped to the box model's top-left origin. The
// backend hit-tests its viewport regions and delivers the pointer itself.
typedef void (*emo_scroll_fn)(double x, double y, double dx, double dy,
                              void *userdata);
static emo_scroll_fn g_scroll = NULL;
static void *g_scroll_data = NULL;

void ui_watch_scroll(emo_scroll_fn cb, void *data) {
  g_scroll = cb;
  g_scroll_data = data;
  static BOOL installed = NO;
  if (installed) {
    return;
  }
  installed = YES;
  [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskScrollWheel
                                        handler:^NSEvent *(NSEvent *event) {
                                          if (g_scroll != NULL && g_window != nil) {
                                            NSPoint p = [event locationInWindow];
                                            double h = g_window.contentView.bounds.size.height;
                                            g_scroll(p.x, h - p.y,
                                                     event.scrollingDeltaX,
                                                     event.scrollingDeltaY,
                                                     g_scroll_data);
                                          }
                                          return event;
                                        }];
}

@interface EmoClock : NSObject
- (void)fire:(NSTimer *)timer;
@end

@implementation EmoClock

- (void)fire:(NSTimer *)timer {
  // A timer the set no longer names was invalidated by `ui_clock_clear`,
  // so this runs only for an active one; the tag rides the user info
  // because a timer callback takes the timer, not the tag.
  if (!timer.isValid) {
    return;
  }
  emo_clock_deliver((int64_t)[(NSNumber *)timer.userInfo longLongValue]);
}

@end

static EmoClock *g_clock_target = nil;

static void emo_clock_add(int64_t tag, NSTimeInterval interval, BOOL repeats) {
  if (g_clock_target == nil) {
    g_clock_target = [EmoClock new];
  }
  if (g_clock_timers == nil) {
    g_clock_timers = [NSMutableArray array];
  }
  NSTimer *timer = [NSTimer timerWithTimeInterval:interval
                                           target:g_clock_target
                                         selector:@selector(fire:)
                                         userInfo:@(tag)
                                          repeats:repeats];
  [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
  [g_clock_timers addObject:timer];
}

void ui_clock_clear(void) {
  if (g_clock_timers == nil) {
    return;
  }
  for (NSTimer *timer in g_clock_timers) {
    [timer invalidate];
  }
  [g_clock_timers removeAllObjects];
}

// A recurring timer. A zero period is AppKit's own "every run-loop
// pass", which is what a zero-period subscription means.
void ui_clock_timer(int64_t tag, int64_t ms) {
  emo_clock_add(tag, (NSTimeInterval)ms / 1000.0, YES);
}

// A one-shot: fired once, then left invalid.
void ui_clock_after(int64_t tag, int64_t ms) {
  emo_clock_add(tag, (NSTimeInterval)ms / 1000.0, NO);
}

// A frame is the display's cadence: AppKit has no
// `requestAnimationFrame`, and a 60 Hz main-loop timer is what an
// animation schedules between turns.
void ui_clock_frame(int64_t tag) { emo_clock_add(tag, 1.0 / 60.0, YES); }

// ---- The event loop -----------------------------------------------------

@implementation EmoSink

- (void)clicked:(NSButton *)sender {
  if (g_sink != NULL) {
    // The tag is read as the click lands, so a kept button can take a
    // new one between frames. A click carries no text and no key.
    g_sink((int64_t)sender.tag, "", 0, g_sink_data);
  }
}

// A field's Enter: AppKit fires the control's action when the person
// presses Return in the field, and the field carries the frame's tag.
- (void)submitted:(NSTextField *)sender {
  if (g_sink != NULL) {
    g_sink((int64_t)sender.tag, "", 10, g_sink_data);
  }
}

// Tab and Shift-Tab are the application's focus move (step 98): the
// toolkit's own traversal is consumed, and the key rides the field's tag
// like Enter's.
- (BOOL)control:(NSControl *)control
       textView:(NSTextView *)textView
    doCommandBySelector:(SEL)selector {
  (void)textView;
  if (selector == @selector(insertTab:)) {
    if (g_sink != NULL) {
      g_sink((int64_t)control.tag, "", 9, g_sink_data);
    }
    return YES;
  }
  if (selector == @selector(insertBacktab:)) {
    if (g_sink != NULL) {
      g_sink((int64_t)control.tag, "", 1017, g_sink_data);
    }
    return YES;
  }
  return NO;
}

// A field's typed text: the tag is whatever the frame gave the field
// last, and the text is the field's own. A programmatic `stringValue`
// write fires no `controlTextDidChange`, so the delegate method sees
// only what a person typed.
- (void)controlTextDidChange:(NSNotification *)obj {
  if (g_sink != NULL) {
    NSTextField *field = (NSTextField *)obj.object;
    g_sink((int64_t)field.tag, field.stringValue.UTF8String, 0, g_sink_data);
  }
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app {
  return YES;
}

@end

// ---- The self-driving script --------------------------------------------
//
// Steps run one per tick: a bare tag is a click on the control carrying
// it, `tag=text` types into the field carrying the tag — the text goes
// into the field and the delivery is made by hand, because a
// programmatic write fires no `controlTextDidChange` and the simulation
// stands in for a person — and `tag^key` presses a key on the field,
// delivered by hand the same way. The gate sets EMO_GUI_AUTOTEST and compares
// the application's stdout; a real run leaves the variable unset and
// `ui_autotest_arm` does nothing.

typedef struct {
  int64_t tag;
  char *text;
  int64_t key;
} emo_step;

static emo_step g_script[64];
static int g_script_len = 0;
static int g_script_pos = 0;
static int g_timer_requested = 0;
static NSTimer *g_timer = nil;

void ui_autotest_arm(const char *script) {
  if (getenv("EMO_GUI_AUTOTEST") == NULL) {
    return;
  }
  g_timer_requested = 1;
  const char *p = script;
  while (*p != '\0' && g_script_len < 64) {
    char *end = NULL;
    long v = strtol(p, &end, 10);
    if (end == p) {
      break;
    }
    g_script[g_script_len].tag = (int64_t)v;
    g_script[g_script_len].text = NULL;
    g_script[g_script_len].key = 0;
    p = end;
    if (*p == '^') {
      p++;
      char *key_end = NULL;
      long long k = strtol(p, &key_end, 10);
      if (key_end == p) {
        break;
      }
      g_script[g_script_len].key = (int64_t)k;
      p = key_end;
    } else if (*p == '=') {
      p++;
      const char *start = p;
      while (*p != '\0' && *p != ',') {
        p++;
      }
      size_t n = (size_t)(p - start);
      g_script[g_script_len].text = calloc(n + 1, 1);
      memcpy(g_script[g_script_len].text, start, n);
    }
    g_script_len++;
    if (*p == ',') {
      p++;
    }
  }
}

// The tag table is the tree itself: the button for a tag is whichever
// subview button carries it now. Only the controls `ui_connect` tags
// carry a set tag — a label's is the NSControl default 0 — so a click
// for tag 0 must not resolve to one.
static NSButton *emo_button_with_tag(int64_t tag) {
  for (NSView *view in g_window.contentView.subviews) {
    if ([view isKindOfClass:[NSButton class]] && ((NSButton *)view).tag == tag) {
      return (NSButton *)view;
    }
  }
  return nil;
}

// The field carrying a tag, for the script's typed steps: whichever
// editable subview field carries it now — editable is exactly what
// `ui_entry_make` made, and a label (an NSTextField of its own) never
// carries a set tag.
static NSTextField *emo_field_with_tag(int64_t tag) {
  for (NSView *view in g_window.contentView.subviews) {
    if ([view isKindOfClass:[NSTextField class]] &&
        ((NSTextField *)view).editable && ((NSTextField *)view).tag == tag) {
      return (NSTextField *)view;
    }
  }
  return nil;
}

@interface EmoAutotest : NSObject
@end

@implementation EmoAutotest

- (void)tick:(NSTimer *)timer {
  if (g_script_pos < g_script_len) {
    emo_step step = g_script[g_script_pos++];
    if (step.text != NULL) {
      NSTextField *field = emo_field_with_tag(step.tag);
      if (field != nil) {
        field.stringValue = [NSString stringWithUTF8String:step.text];
        if (g_sink != NULL) {
          g_sink((int64_t)field.tag, step.text, 0, g_sink_data);
        }
      }
    } else if (step.key != 0) {
      // The same delivery AppKit's action makes for Return in the
      // field: the tag the frame gave it, the key as the number.
      NSTextField *field = emo_field_with_tag(step.tag);
      if (field != nil && g_sink != NULL) {
        g_sink((int64_t)field.tag, "", step.key, g_sink_data);
      }
    } else {
      NSButton *btn = emo_button_with_tag(step.tag);
      if (btn != nil) {
        [btn performClick:nil];
      }
    }
    return;
  }
  [timer invalidate];
  g_timer = nil;
  const char *count_path = getenv("EMO_GUI_COUNT");
  if (count_path != NULL) {
    FILE *count = fopen(count_path, "w");
    if (count != NULL) {
      fprintf(count, "ui: made %d widgets\n", g_made);
      fclose(count);
    }
  }
  fflush(stdout);
  [NSApp terminate:nil];
}

@end

static EmoAutotest *g_autotest = nil;

static void emo_autotest_schedule(void) {
  g_autotest = [EmoAutotest new];
  g_timer = [NSTimer scheduledTimerWithTimeInterval:0.4
                                             target:g_autotest
                                           selector:@selector(tick:)
                                           userInfo:nil
                                            repeats:YES];
}

void ui_run(void (*events_cb)(int64_t __p0, const char *__p1, int64_t __p2,
                              void *userdata),
            void *events_data,
            void (*pointer_cb)(int64_t __p0, int64_t __p1, double __p2,
                               double __p3, double __p4, double __p5,
                               void *userdata),
            void *pointer_data) {
  @autoreleasepool {
    g_sink = events_cb;
    g_sink_data = events_data;
    g_point = pointer_cb;
    g_point_data = pointer_data;
    if (g_delegate == nil) {
      g_delegate = [EmoSink new];
    }
    NSApplication *app = [NSApplication sharedApplication];
    app.delegate = g_delegate;
    if (g_timer_requested) {
      emo_autotest_schedule();
    }
    [app setActivationPolicy:NSApplicationActivationPolicyRegular];
    [g_window makeKeyAndOrderFront:nil];
    [app activateIgnoringOtherApps:YES];
    [app run];
  }
}
