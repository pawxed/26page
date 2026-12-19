#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>

static BOOL NeedTweak(void) {
    static BOOL need = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSOperatingSystemVersion v = [[NSProcessInfo processInfo] operatingSystemVersion];
        need = (v.majorVersion < 26);
    });
    return need;
}

static UIView *SafeView(id obj) {
    if (!obj) return nil;
    if (![obj isKindOfClass:[UIViewController class]]) return nil;
    return [(UIViewController *)obj view];
}

static BOOL IsOnHomeScreen(UIView *pageView) {
    if (!pageView) return NO;
    UIView *node = pageView;
    int i = 0;
    while (node && i < 20) {
        NSString *cls = NSStringFromClass(node.class);
        if ([cls containsString:@"HomeScreenWindow"]) return YES;
        if ([cls containsString:@"CoverSheet"]) return NO;
        if ([cls containsString:@"LockScreen"]) return NO;
        node = node.superview;
        i++;
    }
    return NO;
}

static BOOL IsBlurCls(NSString *c) {
    if (c.length == 0) return NO;
    if ([c isEqualToString:@"MTMaterialView"]) return YES;
    if ([c isEqualToString:@"_UIBackdropView"]) return YES;
    return NO;
}

static BOOL ShouldRun(id obj, NSTimeInterval interval) {
    static NSMapTable<id, NSNumber *> *last;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ last = [NSMapTable weakToStrongObjectsMapTable]; });
    NSTimeInterval now = CACurrentMediaTime();
    NSNumber *prev = [last objectForKey:obj];
    if (prev && now - prev.doubleValue < interval) return NO;
    [last setObject:@(now) forKey:obj];
    return YES;
}

static void CleanBlurNearPage(UIView *pv) {
    if (!pv) return;
    if (!IsOnHomeScreen(pv)) return;
    UIView *node = pv;
    int level = 0;
    while (node && level < 6) {
        UIView *parent = node.superview;
        if (parent) {
            NSString *pCls = NSStringFromClass(parent.class);
            if (![pCls containsString:@"HomeScreen"]) {
                for (UIView *sib in parent.subviews) {
                    if (sib == node) continue;
                    NSString *cls = NSStringFromClass(sib.class);
                    if (!IsBlurCls(cls)) continue;
                    if (!sib.hidden) sib.hidden = YES;
                    if (sib.alpha != 0.0f) sib.alpha = 0.0f;
                }
            }
        }
        node = parent;
        level++;
    }
}

static UIView *FindHomeContainer(UIView *pageView) {
    if (!pageView) return nil;
    UIView *iconContent = nil;
    UIView *node = pageView;
    int i = 0;
    while (node && i < 10) {
        if ([NSStringFromClass(node.class) isEqualToString:@"SBIconContentView"]) {
            iconContent = node;
            break;
        }
        node = node.superview;
        i++;
    }
    if (!iconContent) return nil;
    for (UIView *sib in iconContent.subviews) {
        if ([NSStringFromClass(sib.class) isEqualToString:@"SBFolderContainerView"]) return sib;
    }
    return nil;
}

static UIViewController *FindInnerOverlayVC(UIViewController *vc) {
    if (!vc) return nil;
    Class todayCls = NSClassFromString(@"SBTodayViewController");
    Class libCls = NSClassFromString(@"SBHLibraryViewController");
    if (todayCls && [vc isKindOfClass:todayCls]) return vc;
    if (libCls && [vc isKindOfClass:libCls]) return vc;
    for (UIViewController *child in vc.childViewControllers) {
        UIViewController *r = FindInnerOverlayVC(child);
        if (r) return r;
    }
    return nil;
}

@interface _PageCache : NSObject
@property (nonatomic, weak) UIView *home;
@property (nonatomic, weak) UIView *page;
@property (nonatomic) BOOL isToday;
@property (nonatomic) BOOL hasLeading;
@property (nonatomic) BOOL leading;
@property (nonatomic) NSTimeInterval lastAttempt;
@end
@implementation _PageCache
@end

static _PageCache *CacheFor(id ctrl) {
    static NSMapTable<id, _PageCache *> *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ map = [NSMapTable weakToStrongObjectsMapTable]; });
    _PageCache *c = [map objectForKey:ctrl];
    if (!c) {
        c = [_PageCache new];
        [map setObject:c forKey:ctrl];
    }
    return c;
}

static BOOL ResolveHome(id ctrl, _PageCache *c) {
    if (c.home && c.home.window) return YES;
    NSTimeInterval now = CACurrentMediaTime();
    if (now - c.lastAttempt < 0.5) return NO;
    c.lastAttempt = now;

    Ivar iv = class_getInstanceVariable(object_getClass(ctrl), "_overlayViewController");
    if (!iv) return NO;
    id overlayVC = object_getIvar(ctrl, iv);
    if (![overlayVC isKindOfClass:[UIViewController class]]) return NO;
    UIViewController *inner = FindInnerOverlayVC((UIViewController *)overlayVC);
    if (!inner) return NO;
    UIView *pageView = inner.view;
    if (!pageView || !IsOnHomeScreen(pageView)) return NO;
    UIView *home = FindHomeContainer(pageView);
    if (!home) return NO;

    c.page = pageView;
    c.home = home;
    c.isToday = [inner isKindOfClass:NSClassFromString(@"SBTodayViewController")];
    return YES;
}

static CGFloat TargetTx(_PageCache *c, UIView *home, double p) {
    BOOL leading = c.hasLeading ? c.leading : c.isToday;
    CGFloat mag = (CGFloat)fabs(p) * home.bounds.size.width;
    return leading ? mag : -mag;
}

static void ApplyHomeTransform(id overlayCtrl, double p) {
    if (!overlayCtrl) return;
    _PageCache *c = CacheFor(overlayCtrl);
    if (!ResolveHome(overlayCtrl, c)) return;
    UIView *home = c.home;
    if (home.bounds.size.width <= 0) return;
    CGFloat tx = TargetTx(c, home, p);

    CGAffineTransform t = home.transform;
    if (fabs(t.tx - tx) < 0.05 && fabs(t.a - 1.0) < 0.001 && fabs(t.d - 1.0) < 0.001 &&
        fabs(t.ty) < 0.05 && fabs(t.b) < 0.001 && fabs(t.c) < 0.001) return;

    home.transform = CGAffineTransformMakeTranslation(tx, 0);
}

static BOOL gSettling = NO;
static NSTimeInterval gSettleStart = 0;
static NSTimeInterval gLastCallback = 0;
static NSTimeInterval gLearnedDuration = 0;
static NSUInteger gSettleToken = 0;

static void LearnSettleDuration(UIView *page) {
    CALayer *l = page.layer;
    double best = 0;
    for (int depth = 0; l && depth < 7; depth++, l = l.superlayer) {
        for (NSString *k in l.animationKeys) {
            CAAnimation *a = [l animationForKey:k];
            double d = [a isKindOfClass:[CASpringAnimation class]]
                           ? ((CASpringAnimation *)a).settlingDuration : a.duration;
            if (d > 0.05 && d < 2.0 && d > best) best = d;
        }
    }
    if (best > 0) gLearnedDuration = best;
}

static void FreezeHome(UIView *home) {
    if (!home) return;
    CALayer *pl = home.layer.presentationLayer;
    CGAffineTransform cur = pl ? CATransform3DGetAffineTransform(pl.transform) : home.transform;
    [UIView animateWithDuration:0.001 delay:0
                        options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ home.transform = cur; }
                     completion:nil];
}

static void HandleProgress(id c, double to, BOOL fromLeading) {
    _PageCache *pc = CacheFor(c);
    pc.leading = fromLeading;
    pc.hasLeading = YES;

    NSTimeInterval now = CACurrentMediaTime();
    BOOL newTransition = (now - gLastCallback) > 0.3;
    gLastCallback = now;

    if (gSettling) {
        if (now - gSettleStart < 0.03) return;
        gSettling = NO;
        gSettleToken++;
        FreezeHome(pc.home);
    }

    if (newTransition && ResolveHome(c, pc) && pc.page) CleanBlurNearPage(pc.page);
    ApplyHomeTransform(c, to);
}

%hook SBTodayViewController

- (void)viewDidAppear:(BOOL)animated {
    %orig(animated);
    if (!NeedTweak()) return;
    CleanBlurNearPage(SafeView(self));
}

- (void)viewDidLayoutSubviews {
    %orig;
    if (!NeedTweak()) return;
    if (ShouldRun(self, 0.5)) CleanBlurNearPage(SafeView(self));
}

- (void)overlayController:(id)c
    didChangePresentationProgress:(double)from
        newPresentationProgress:(double)to
                  fromLeading:(BOOL)fromLeading {
    %orig;
    if (!NeedTweak()) return;
    HandleProgress(c, to, fromLeading);
}

%end

%hook SBHLibraryViewController

- (void)viewDidAppear:(BOOL)animated {
    %orig(animated);
    if (!NeedTweak()) return;
    CleanBlurNearPage(SafeView(self));
}

- (void)viewDidLayoutSubviews {
    %orig;
    if (!NeedTweak()) return;
    if (ShouldRun(self, 0.5)) CleanBlurNearPage(SafeView(self));
}

- (void)overlayController:(id)c
    didChangePresentationProgress:(double)from
        newPresentationProgress:(double)to
                  fromLeading:(BOOL)fromLeading {
    %orig;
    if (!NeedTweak()) return;
    HandleProgress(c, to, fromLeading);
}

%end

%hook SBHomeScreenOverlayController

- (void)animatePresentationProgress:(double)p
          withGestureLiftOffVelocity:(double)v
                  completionHandler:(id)c {
    BOOL need = NeedTweak();
    if (need) {
        gSettling = YES;
        gSettleStart = CACurrentMediaTime();
    }
    %orig(p, v, c);
    if (!need) return;

    _PageCache *pc = CacheFor(self);
    if (!ResolveHome(self, pc)) { gSettling = NO; return; }
    UIView *home = pc.home;
    CGFloat tx = TargetTx(pc, home, p);

    LearnSettleDuration(pc.page);
    NSTimeInterval d = gLearnedDuration > 0 ? gLearnedDuration : 0.4;
    NSUInteger token = ++gSettleToken;

    [UIView animateWithDuration:d delay:0
         usingSpringWithDamping:1.0 initialSpringVelocity:0
                        options:UIViewAnimationOptionBeginFromCurrentState |
                                UIViewAnimationOptionAllowUserInteraction
                     animations:^{ home.transform = CGAffineTransformMakeTranslation(tx, 0); }
                     completion:^(BOOL finished) { if (token == gSettleToken) gSettling = NO; }];

    __weak UIView *weakPage = pc.page;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *pg = weakPage;
        if (pg) LearnSettleDuration(pg);
    });
}

%end
