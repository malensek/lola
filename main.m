// lola: run apps fast

#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#include <wctype.h>

#define MAX_NAME 128
#define MAX_QUERY 64

static const CGFloat kWidth = 512, kFieldH = 56, kRowH = 40, kPad = 6;
static const NSUInteger kMaxRows = 5;

#pragma mark - Index

@interface App : NSObject {
@public
    unichar orig[MAX_NAME], lower[MAX_NAME];
    int len, score;
}
@property (copy) NSString *name, *path;
@property NSImage *icon; // rasterized off-thread, published and read on the main thread
@property BOOL iconLoading; // main-thread-only request deduplication
@end

@implementation App
+ (instancetype)appWithPath:(NSString *)path {
    App *a = [App new];
    a.path = path;
    a.name = path.lastPathComponent.stringByDeletingPathExtension;
    a->len = (int)MIN(a.name.length, MAX_NAME);
    [a.name getCharacters:a->orig range:NSMakeRange(0, a->len)];
    for (int i = 0; i < a->len; i++) a->lower[i] = towlower(a->orig[i]);
    return a;
}
@end

static NSImage *loadIcon(NSString *path) {
    NSImage *source = [NSWorkspace.sharedWorkspace iconForFile:path];
    NSImage *icon = [[NSImage alloc] initWithSize:NSMakeSize(32, 32)];
    for (NSInteger scale = 1; scale <= 2; scale++) {
        NSInteger pixels = 32 * scale;
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
            initWithBitmapDataPlanes:NULL pixelsWide:pixels pixelsHigh:pixels
            bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
            colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        if (!rep) return nil;
        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
        [source drawInRect:NSMakeRect(0, 0, pixels, pixels) fromRect:NSZeroRect
                operation:NSCompositingOperationCopy fraction:1];
        [NSGraphicsContext restoreGraphicsState];
        rep.size = NSMakeSize(32, 32);
        [icon addRepresentation:rep];
    }
    return icon;
}

static NSArray<NSString *> *searchRoots(void) {
    return @[@"/Applications", @"/System/Applications",
             [NSHomeDirectory() stringByAppendingPathComponent:@"Applications"],
             @"/System/Library/CoreServices/Applications"];
}

static NSArray<App *> *discoverApps(void) {
    NSMutableArray *apps = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    void (^add)(NSString *) = ^(NSString *p) {
        if ([seen containsObject:p]) return;
        [seen addObject:p];
        [apps addObject:[App appWithPath:p]];
    };
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *root in searchRoots()) {
        NSDirectoryEnumerator *e = [fm enumeratorAtURL:[NSURL fileURLWithPath:root]
                            includingPropertiesForKeys:nil
                                               options:NSDirectoryEnumerationSkipsPackageDescendants
                                          errorHandler:nil];
        for (NSURL *u in e) {
            if ([u.lastPathComponent hasPrefix:@"."]) [e skipDescendants];
            else if ([u.pathExtension isEqualToString:@"app"]) add(u.path);
            else if (e.level >= 3) [e skipDescendants];
        }
    }
    add(@"/System/Library/CoreServices/Finder.app");
    return apps;
}

#pragma mark - Fuzzy matching

static int boundaryBonus(const unichar *s, int j) {
    if (j == 0) return 10;
    unichar p = s[j - 1], c = s[j];
    if (p == ' ' || p == '-' || p == '_' || p == '.' || p == '(') return 8;
    if (iswlower(p) && iswupper(c)) return 7;
    if (!iswdigit(p) && iswdigit(c)) return 4;
    return 0;
}

static int fuzzyScore(const unichar *q, int n, App *a) {
    int m = a->len, i = 0;
    if (n == 0 || n > m) return INT_MIN;
    for (int j = 0; j < m && i < n; j++)
        if (a->lower[j] == q[i]) i++;
    if (i < n) return INT_MIN;

    const int NEG = INT_MIN / 2;
    int prev[MAX_NAME], cur[MAX_NAME];
    for (i = 0; i < n; i++) {
        int gap = NEG; // best prev[k] - (j - k - 1) over k <= j - 2
        for (int j = 0; j < m; j++) {
            if (i > 0 && j >= 2) gap = MAX(gap, prev[j - 2]) - 1;
            int s = NEG;
            if (a->lower[j] == q[i]) {
                int bonus = 16 + boundaryBonus(a->orig, j);
                if (i == 0) {
                    s = bonus - MIN(j, 8);
                } else {
                    int best = MAX(gap, j > 0 ? prev[j - 1] + 12 : NEG);
                    if (best > NEG / 2) s = best + bonus;
                }
            }
            cur[j] = s;
        }
        memcpy(prev, cur, m * sizeof(int));
    }
    int best = NEG;
    for (int j = 0; j < m; j++) best = MAX(best, prev[j]);
    return best > NEG / 2 ? best - m / 3 : INT_MIN;
}

static NSArray<App *> *rank(NSString *query, NSArray<App *> *apps) {
    query = [query stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].lowercaseString;
    int n = (int)MIN(query.length, MAX_QUERY);
    if (!n) return @[];
    unichar q[MAX_QUERY];
    [query getCharacters:q range:NSMakeRange(0, n)];

    NSMutableArray<App *> *hits = [NSMutableArray array];
    for (App *a in apps) {
        int s = fuzzyScore(q, n, a);
        if (s == INT_MIN) continue;
        a->score = s;
        [hits addObject:a];
    }
    [hits sortUsingComparator:^NSComparisonResult(App *x, App *y) {
        if (x->score != y->score) return x->score > y->score ? NSOrderedAscending : NSOrderedDescending;
        return [x.name localizedCaseInsensitiveCompare:y.name];
    }];
    return [hits subarrayWithRange:NSMakeRange(0, MIN(hits.count, kMaxRows))];
}

#pragma mark - UI

@interface Panel : NSPanel
@end

@implementation Panel
- (BOOL)canBecomeKeyWindow { return YES; }

// Manually route editing shortcuts
- (BOOL)performKeyEquivalent:(NSEvent *)e {
    NSEventModifierFlags mods = e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagShift |
                                                   NSEventModifierFlagOption | NSEventModifierFlagControl);
    if (mods == NSEventModifierFlagCommand) {
        NSDictionary *map = @{@"a": @"selectAll:", @"c": @"copy:", @"v": @"paste:",
                              @"x": @"cut:", @"z": @"undo:"};
        NSString *sel = map[e.charactersIgnoringModifiers];
        if (sel && [NSApp sendAction:NSSelectorFromString(sel) to:nil from:self]) return YES;
    }
    return [super performKeyEquivalent:e];
}
@end

@interface ResultsView : NSView
@property NSArray<App *> *results;
@property NSInteger selected;
@property (copy) void (^onClick)(NSInteger row);
@end

@implementation ResultsView
- (BOOL)isFlipped { return YES; }

- (void)drawRect:(NSRect)dirty {
    NSFont *font = [NSFont systemFontOfSize:15];
    NSDictionary *normal = @{NSFontAttributeName: font, NSForegroundColorAttributeName: NSColor.labelColor};
    NSDictionary *hilite = @{NSFontAttributeName: font, NSForegroundColorAttributeName: NSColor.alternateSelectedControlTextColor};
    for (NSInteger i = 0; i < (NSInteger)self.results.count; i++) {
        App *a = self.results[i];
        NSRect row = NSMakeRect(kPad, i * kRowH, self.bounds.size.width - 2 * kPad, kRowH);
        BOOL sel = i == self.selected;
        if (sel) {
            [NSColor.selectedContentBackgroundColor setFill];
            [[NSBezierPath bezierPathWithRoundedRect:row xRadius:10 yRadius:10] fill];
        }
        [a.icon drawInRect:NSMakeRect(NSMinX(row) + 8, NSMinY(row) + 4, 32, 32) fromRect:NSZeroRect
                 operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
        NSDictionary *attrs = sel ? hilite : normal;
        CGFloat h = [a.name sizeWithAttributes:attrs].height;
        [a.name drawAtPoint:NSMakePoint(NSMinX(row) + 50, NSMidY(row) - h / 2) withAttributes:attrs];
    }
}

- (void)mouseDown:(NSEvent *)e {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    NSInteger row = (NSInteger)(p.y / kRowH);
    if (row >= 0 && row < (NSInteger)self.results.count && self.onClick) self.onClick(row);
}
@end

#pragma mark - Launcher

@interface Launcher : NSObject <NSApplicationDelegate, NSTextFieldDelegate, NSWindowDelegate>
- (void)toggle;
@end

static OSStatus hotKeyHandler(EventHandlerCallRef next, EventRef e, void *ctx) {
    (void)next;
    (void)e;
    [(__bridge Launcher *)ctx toggle];
    return noErr;
}

@implementation Launcher {
    Panel *panel;
    NSTextField *field;
    NSBox *separator;
    ResultsView *list;
    NSArray<App *> *apps;
    dispatch_queue_t iconQueue;
}

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    apps = discoverApps();
    iconQueue = dispatch_queue_create("lola.icons", DISPATCH_QUEUE_SERIAL);
    [self buildUI];
    [self registerHotKey];
}

- (void)buildUI {
    panel = [[Panel alloc] initWithContentRect:NSMakeRect(0, 0, kWidth, kFieldH)
                                     styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                       backing:NSBackingStoreBuffered defer:NO];
    panel.level = NSStatusWindowLevel;
    panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                               NSWindowCollectionBehaviorFullScreenAuxiliary;
    panel.backgroundColor = NSColor.clearColor;
    panel.hasShadow = YES;
    panel.hidesOnDeactivate = NO;
    panel.releasedWhenClosed = NO;
    panel.delegate = self;

    NSVisualEffectView *fx = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, kWidth, kFieldH)];
    fx.material = NSVisualEffectMaterialHUDWindow;
    fx.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    fx.state = NSVisualEffectStateActive;
    panel.contentView = fx;

    field = [NSTextField new];
    field.font = [NSFont systemFontOfSize:24 weight:NSFontWeightLight];
    field.bezeled = NO;
    field.bordered = NO;
    field.drawsBackground = NO;
    field.focusRingType = NSFocusRingTypeNone;
    field.cell.scrollable = YES;
    field.cell.usesSingleLineMode = YES;
    field.delegate = self;

    separator = [NSBox new];
    separator.boxType = NSBoxSeparator;

    list = [ResultsView new];
    __weak Launcher *weak = self;
    list.onClick = ^(NSInteger row) { [weak launch:row]; };

    [panel.contentView addSubview:field];
    [panel.contentView addSubview:separator];
    [panel.contentView addSubview:list];
}

- (void)registerHotKey {
    EventTypeSpec spec = {kEventClassKeyboard, kEventHotKeyPressed};
    OSStatus status = InstallApplicationEventHandler(&hotKeyHandler, 1, &spec, (__bridge void *)self, NULL);
    if (status != noErr) {
        NSLog(@"Could not install hotkey handler (status %d)", (int)status);
        exit(EXIT_FAILURE);
    }
    EventHotKeyID hid = {'lola', 1};
    EventHotKeyRef ref;
    status = RegisterEventHotKey(kVK_Space, optionKey, hid, GetApplicationEventTarget(), 0, &ref);
    if (status != noErr) {
        NSLog(@"Failed to register shortcut (status %d); is it already taken?", (int)status);
        exit(EXIT_FAILURE);
    }
}

- (void)toggle {
    if (panel.isVisible) [self hide];
    else [self show];
}

- (void)show {
    NSPoint mouse = NSEvent.mouseLocation;
    NSScreen *screen = NSScreen.mainScreen;
    for (NSScreen *s in NSScreen.screens)
        if (NSMouseInRect(mouse, s.frame, NO)) screen = s;
    NSRect v = screen.visibleFrame;
    CGFloat top = NSMaxY(v) - v.size.height * 0.22;
    [panel setFrameTopLeftPoint:NSMakePoint(NSMidX(v) - kWidth / 2, top)];
    field.stringValue = @"";
    [self search];
    [panel makeKeyAndOrderFront:nil];
    [panel makeFirstResponder:field];
}

- (void)hide {
    [panel orderOut:nil];
}

- (void)search {
    list.results = rank(field.stringValue, apps);
    list.selected = 0;
    [self layout];
    [self loadResultIcons];
}

- (void)loadResultIcons {
    for (App *a in list.results) {
        if (a.icon || a.iconLoading) continue;
        a.iconLoading = YES;
        dispatch_async(iconQueue, ^{
            @autoreleasepool {
                NSImage *icon = loadIcon(a.path);
                dispatch_async(dispatch_get_main_queue(), ^{
                    a.icon = icon;
                    a.iconLoading = NO;
                    if ([self->list.results containsObject:a]) self->list.needsDisplay = YES;
                });
            }
        });
    }
}

- (void)layout {
    NSUInteger rows = list.results.count;
    CGFloat listH = rows * kRowH, h = kFieldH + (rows ? listH + 2 * kPad : 0);
    NSRect frame = panel.frame;
    [panel setFrame:NSMakeRect(NSMinX(frame), NSMaxY(frame) - h, kWidth, h) display:NO];
    CGFloat fh = field.intrinsicContentSize.height;
    field.frame = NSMakeRect(20, h - kFieldH + (kFieldH - fh) / 2, kWidth - 40, fh);
    separator.frame = NSMakeRect(0, h - kFieldH, kWidth, 1);
    separator.hidden = !rows;
    list.frame = NSMakeRect(0, kPad, kWidth, listH);
    list.needsDisplay = YES;
}

- (void)move:(NSInteger)delta {
    NSInteger n = list.results.count;
    if (!n) return;
    list.selected = (list.selected + delta + n) % n;
    list.needsDisplay = YES;
}

- (void)launch:(NSInteger)row {
    if (row < 0 || row >= (NSInteger)list.results.count) return;
    App *a = list.results[row];
    [self hide];
    [NSWorkspace.sharedWorkspace openApplicationAtURL:[NSURL fileURLWithPath:a.path]
                                        configuration:[NSWorkspaceOpenConfiguration configuration]
                                    completionHandler:^(NSRunningApplication *app, NSError *error) {
        (void)app;
        if (error) NSLog(@"Open failed: %@", error.localizedDescription);
    }];
}

- (void)controlTextDidChange:(NSNotification *)n {
    [self search];
}

- (BOOL)control:(NSControl *)c textView:(NSTextView *)tv doCommandBySelector:(SEL)sel {
    if (sel == @selector(moveUp:) || sel == @selector(insertBacktab:)) [self move:-1];
    else if (sel == @selector(moveDown:) || sel == @selector(insertTab:)) [self move:1];
    else if (sel == @selector(insertNewline:)) [self launch:list.selected];
    else if (sel == @selector(cancelOperation:)) [self hide];
    else return NO;
    return YES;
}

- (void)windowDidResignKey:(NSNotification *)n {
    [self hide];
}
@end

int main(void) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        Launcher *launcher = [Launcher new];
        app.delegate = launcher;
        app.activationPolicy = NSApplicationActivationPolicyAccessory;
        [app run];
    }
    return 0;
}
