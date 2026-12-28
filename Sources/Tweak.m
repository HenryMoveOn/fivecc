// SPDX-License-Identifier: MIT
// Copyright (c) 2026 OwnGoal Studio
#import <UIKit/UIKit.h>
#import <os/log.h>
#import <substrate.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <math.h>
#import <string.h>

static os_log_t TweakLog(void) {
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ log = os_log_create(APELIN_PACKAGE_ID, "tweak"); });
    return log;
}

static void (*CC5OriginalDidFinishLaunching)(id, SEL, id);
static void CC5DidFinishLaunching(id self, SEL cmd, id application) {
    if (CC5OriginalDidFinishLaunching) CC5OriginalDidFinishLaunching(self, cmd, application);
    os_log(TweakLog(), "ApelinHooked %{public}s -[SpringBoard applicationDidFinishLaunching:]", APELIN_BUILD_ID);
}

typedef struct { unsigned long long width, height; } CC5ModuleLayoutSize;
typedef struct { unsigned long long x, y; } CC5ModuleLayoutPoint;
typedef struct { CC5ModuleLayoutPoint origin; CC5ModuleLayoutSize size; } CC5ModuleLayoutRect;

static void CC5WidenProvider(id provider) {
    Ivar rulesIvar = class_getInstanceVariable(object_getClass(provider), "_packingRules");
    if (!rulesIvar) return;
    id rules = object_getIvar(provider, rulesIvar);
    if (![rules isKindOfClass:NSArray.class] || [rules count] != 1) return;
    id rule = [rules firstObject];
    if (object_getClass(rule) != objc_getClass("CCUIControlCenterPositionProviderPackingRule")) return;
    Ivar limitIvar = class_getInstanceVariable(object_getClass(rule), "_sizeLimit");
    const char *type = limitIvar ? ivar_getTypeEncoding(limitIvar) : NULL;
    if (!type || strcmp(type, "{CCUILayoutSize=\"width\"Q\"height\"Q}") != 0) return;
    void *field = (char *)(__bridge void *)rule + ivar_getOffset(limitIvar);
    CC5ModuleLayoutSize limit;
    memcpy(&limit, field, sizeof(limit));
    if (limit.height != ULLONG_MAX) return;
    if (limit.width == 5) return;
    if (limit.width != 4) return;
    limit.width = 5;
    memcpy(field, &limit, sizeof(limit));
}

static void (*CC5OriginalRegenerateRects)(id, SEL, id, id);
static void CC5RegenerateRectsHook(id self, SEL cmd, id identifiers, id sizes) {
    CC5WidenProvider(self);
    CC5OriginalRegenerateRects(self, cmd, identifiers, sizes);
}

static os_log_t CC5RotationLog(void) {
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ log = os_log_create(APELIN_PACKAGE_ID ".network-rotation", "geometry"); });
    return log;
}

static char CC5OriginalSubviewTransformKey;
static char CC5CenteringScheduledKey;
static char CC5ApplyingCenteringKey;
static char CC5SnapshotSamplesKey;
static char CC5SnapshotFollowupKey;
static char CC5CollapsedStateKey;
static void CC5ScheduleParentCentering(UIView *button);
static BOOL CC5HasActiveAncestorAnimation(UIView *view);

// Return the ancestor-clipped visible area expressed in the view's own coordinate space.
static CGRect CC5VisibleRectInView(UIView *view) {
    UIWindow *window = view.window;
    if (!window) return view.bounds;
    CGRect visible = [window convertRect:window.bounds toView:view];
    for (UIView *node = view; node && node != window; node = node.superview) {
        if (node != view && !node.clipsToBounds && !node.layer.masksToBounds) continue;
        visible = CGRectIntersection(visible, [node convertRect:node.bounds toView:view]);
        if (CGRectIsNull(visible) || CGRectIsEmpty(visible)) return CGRectZero;
    }
    return visible;
}

// Compact one-decimal geometry keeps each unified log payload small.
static NSString *CC5Rect(CGRect rect) {
    if (CGRectIsNull(rect)) return @"empty";
    return [NSString stringWithFormat:@"%.1f,%.1f,%.1f,%.1f", rect.origin.x, rect.origin.y, rect.size.width, rect.size.height];
}

static void CC5LogNetworkSnapshot(UIView *container, NSArray<UIView *> *buttons, const char *phase) {
    if (!NSThread.isMainThread || buttons.count < 4 || ![container isKindOfClass:UIScrollView.class]) return;
    UIScrollView *scroll = (UIScrollView *)container;
    UIWindow *window = scroll.window;
    if (!window) return;
    Class connectivity = objc_getClass("CCUIConnectivityModuleViewController");
    UIResponder *owner = scroll.nextResponder;
    for (NSUInteger level = 0; owner && level < 16; level++, owner = owner.nextResponder) {
        if ([owner isKindOfClass:connectivity]) break;
    }
    if (![owner isKindOfClass:connectivity]) return;

    UIInterfaceOrientation orientation = window.windowScene.interfaceOrientation;
    SEL expandedSEL = NSSelectorFromString(@"isExpanded");
    int expanded = [owner respondsToSelector:expandedSEL] ? ((BOOL (*)(id, SEL))objc_msgSend)(owner, expandedSEL) : -1;
    BOOL transformBusy = CC5HasActiveAncestorAnimation(scroll);
    BOOL hasAnimationKeys = NO;
    for (UIView *node = scroll; node; node = node.superview) {
        if (node.layer.animationKeys.count) { hasAnimationKeys = YES; break; }
    }
    CFTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    NSString *phaseKey = @(phase);
    NSMutableDictionary *samples = objc_getAssociatedObject(scroll, &CC5SnapshotSamplesKey);
    NSArray<NSNumber *> *previous = samples[phaseKey];
    BOOL sameState = previous && previous[1].integerValue == orientation && previous[2].intValue == expanded &&
                     previous[3].boolValue == transformBusy && previous[4].boolValue == hasAnimationKeys;
    if (sameState && now - previous[0].doubleValue < 0.40) return;

    // Bound total output across all phases and container replacements: burst of six, then four samples/sec.
    static CFTimeInterval refillTime;
    static double credits = 6;
    credits = MIN(6.0, credits + (now - refillTime) * 4.0);
    refillTime = now;
    if (credits < 1.0) return;
    credits -= 1.0;
    if (!samples) {
        samples = [NSMutableDictionary dictionary];
        objc_setAssociatedObject(scroll, &CC5SnapshotSamplesKey, samples, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    samples[phaseKey] = @[@(now), @(orientation), @(expanded), @(transformBusy), @(hasAnimationKeys)];

    CGRect visible = CC5VisibleRectInView(scroll);
    UIView *clipper = nil;
    for (UIView *node = scroll; node && node != window; node = node.superview) {
        if (node != scroll && !node.clipsToBounds && !node.layer.masksToBounds) continue;
        CGRect nodeRect = [node convertRect:node.bounds toView:scroll];
        if (!CGRectEqualToRect(CGRectIntersection(visible, nodeRect), visible)) clipper = node;
    }
    UIView *parent = scroll.superview;
    CALayer *live = scroll.layer.presentationLayer;
    CALayer *parentLive = parent.layer.presentationLayer;
    CGPoint offset = scroll.contentOffset;
    UIEdgeInsets inset = scroll.contentInset, adjusted = scroll.adjustedContentInset;
    os_log(CC5RotationLog(), "CC5_ROT t=%.4f phase=%{public}s scroll=%{public}p orientation=%ld expanded=%d keys=%d transformBusy=%d bounds=%{public}@ frame=%{public}@ offset=(%.1f,%.1f) inset=(%.1f,%.1f,%.1f,%.1f) adjusted=(%.1f,%.1f,%.1f,%.1f) visible=%{public}@ clip=%{public}s parent=%{public}s/%{public}p parentBounds=%{public}@ parentFrame=%{public}@ liveBounds=%{public}@ liveFrame=%{public}@ liveParentFrame=%{public}@",
           now, phase, (__bridge void *)scroll, (long)orientation, expanded, hasAnimationKeys, transformBusy,
           CC5Rect(scroll.bounds), CC5Rect(scroll.frame), offset.x, offset.y, inset.top, inset.left, inset.bottom, inset.right,
           adjusted.top, adjusted.left, adjusted.bottom, adjusted.right, CC5Rect(visible), clipper ? object_getClassName(clipper) : "window",
           parent ? object_getClassName(parent) : "none", (__bridge void *)parent, CC5Rect(parent.bounds), CC5Rect(parent.frame),
           live ? CC5Rect(live.bounds) : @"-", live ? CC5Rect(live.frame) : @"-", parentLive ? CC5Rect(parentLive.frame) : @"-");

    NSArray<UIView *> *ordered = [buttons sortedArrayUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
        if (a.center.y != b.center.y) return a.center.y < b.center.y ? NSOrderedAscending : NSOrderedDescending;
        if (a.center.x != b.center.x) return a.center.x < b.center.x ? NSOrderedAscending : NSOrderedDescending;
        return NSOrderedSame;
    }];
    NSMutableString *grid = [NSMutableString string];
    for (NSUInteger i = 0; i < 4; i++) {
        UIView *button = ordered[i];
        CGRect frame = button.frame;
        CALayer *presentation = button.layer.presentationLayer;
        [grid appendFormat:@" %p:[%@|%.1f,%.1f|%@|%@|%d/%.2f]", (__bridge void *)button, CC5Rect(frame),
            button.center.x, button.center.y, CC5Rect(CGRectIntersection(visible, frame)),
            presentation ? CC5Rect(presentation.frame) : @"-", button.hidden, button.alpha];
    }
    os_log(CC5RotationLog(), "CC5_GRID t=%.4f scroll=%{public}p total=%lu top4=[frame|center|visible|liveFrame|hidden/alpha]%{public}@",
           now, (__bridge void *)scroll, (unsigned long)buttons.count, grid);
}

static void CC5ScheduleSnapshotFollowup(UIScrollView *scroll) {
    if (objc_getAssociatedObject(scroll, &CC5SnapshotFollowupKey)) return;
    objc_setAssociatedObject(scroll, &CC5SnapshotFollowupKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIScrollView *weakScroll = scroll;
    const NSTimeInterval delays[] = {0.12, 0.55, 1.6};
    for (NSUInteger i = 0; i < sizeof(delays) / sizeof(delays[0]); i++) {
        BOOL last = i == sizeof(delays) / sizeof(delays[0]) - 1;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delays[i] * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIScrollView *target = weakScroll;
            if (last && target) objc_setAssociatedObject(target, &CC5SnapshotFollowupKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if (!target.window) return;
            Class buttonClass = objc_getClass("CCUILabeledRoundButton");
            NSMutableArray<UIView *> *buttons = [NSMutableArray array];
            for (UIView *child in target.subviews) if ([child isKindOfClass:buttonClass]) [buttons addObject:child];
            CC5LogNetworkSnapshot(target, buttons, "connectivity-followup");
        });
    }
}


// 网络模块的按钮（CCUILabeledRoundButton）的直接父视图是一个普通 UIScrollView，常驻 6 个
// 按钮（第三行裁剪在可视区外），类名不含 Connectivity/Network 等字样；按容器内按钮数量与
// 一致尺寸识别。缩放用 transform（只缩放），居中直接改 center：只统计中心真正落在容器可视区
// 内的按钮（第三行中心始终在可视区下方，不会被算入），且要求恰好 4 个构成规则 2×2 网格才居中，
// 动画中间态跳过，避免展开/收起时误平移。
static BOOL CC5HasActiveAncestorAnimation(UIView *view) {
    UIView *node = view;
    for (NSUInteger level = 0; node && level < 12; level++, node = node.superview) {
        CALayer *presentation = node.layer.presentationLayer;
        if (presentation) {
            CATransform3D presentationTransform = presentation.transform;
            CATransform3D modelTransform = node.layer.transform;
            if (memcmp(&presentationTransform, &modelTransform, sizeof(CATransform3D)) != 0) return YES;
        }
    }
    return NO;
}

static void CC5CenterNetworkSubviews(UIView *view, NSUInteger depth) {
    if (depth > 30) return;
    UIResponder *responder = view;
    BOOL expanded = YES;
    NSNumber *collapsedState = objc_getAssociatedObject(view, &CC5CollapsedStateKey);
    if (collapsedState) {
        expanded = !collapsedState.boolValue;
    } else for (NSUInteger level = 0; responder && level < 16; level++, responder = responder.nextResponder) {
        if ([responder isKindOfClass:objc_getClass("CCUIConnectivityModuleViewController")]) {
            SEL expandedSEL = NSSelectorFromString(@"isExpanded");
            if ([responder respondsToSelector:expandedSEL])
                expanded = ((BOOL (*)(id, SEL))objc_msgSend)(responder, expandedSEL);
            break;
        }
    }
    if (CC5HasActiveAncestorAnimation(view) && expanded) return;
    Class labeledButtonClass = objc_getClass("CCUILabeledRoundButton");
    if (labeledButtonClass) {
        NSMutableArray<UIView *> *buttons = [NSMutableArray array];
        CGFloat minWidth = CGFLOAT_MAX, maxWidth = 0.0;
        CGFloat minHeight = CGFLOAT_MAX, maxHeight = 0.0;
        for (UIView *child in view.subviews) {
            if (![child isKindOfClass:labeledButtonClass]) continue;
            CGFloat width = child.bounds.size.width, height = child.bounds.size.height;
            if (width <= 0.0 || height <= 0.0) continue;
            minWidth = MIN(minWidth, width);
            maxWidth = MAX(maxWidth, width);
            minHeight = MIN(minHeight, height);
            maxHeight = MAX(maxHeight, height);
            [buttons addObject:child];
        }
        BOOL uniform = buttons.count >= 4 && minWidth > 0.0 && maxWidth / minWidth < 1.25 && maxHeight / minHeight < 1.25;
        if (uniform && view.bounds.size.width > 0.0 && view.bounds.size.height > 0.0) {
            // 1. 缩放：只缩放（幂等，基于保存的原始 transform）。
            for (UIView *child in buttons) {
                NSValue *saved = objc_getAssociatedObject(child, &CC5OriginalSubviewTransformKey);
                if (!saved) {
                    saved = [NSValue valueWithCGAffineTransform:child.transform];
                    objc_setAssociatedObject(child, &CC5OriginalSubviewTransformKey, saved, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                CGAffineTransform scaled = CGAffineTransformScale(saved.CGAffineTransformValue, 0.8, 0.8);
                if (!CGAffineTransformEqualToTransform(child.transform, scaled)) child.transform = scaled;
            }
            NSMutableArray<UIView *> *anchors = [NSMutableArray arrayWithArray:buttons];
            [anchors sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
                if (fabs(a.center.y - b.center.y) > 1.0) return a.center.y < b.center.y ? NSOrderedAscending : NSOrderedDescending;
                return a.center.x < b.center.x ? NSOrderedAscending : NSOrderedDescending;
            }];
            // The captured collapsed 2x2 state uses these four scroll-local frame origins.
            // Expanded layouts retain the system's coordinates.
            UIResponder *responder = view;
            BOOL expanded = YES;
            for (NSUInteger level = 0; responder && level < 16; level++, responder = responder.nextResponder) {
                if ([responder isKindOfClass:objc_getClass("CCUIConnectivityModuleViewController")]) {
                    SEL expandedSEL = NSSelectorFromString(@"isExpanded");
                    if ([responder respondsToSelector:expandedSEL])
                        expanded = ((BOOL (*)(id, SEL))objc_msgSend)(responder, expandedSEL);
                    break;
                }
            }
            if (!expanded) {
                NSMutableArray<UIView *> *visibleButtons = [NSMutableArray array];
                for (UIView *child in buttons) {
                    if (!child.hidden && child.alpha > 0.01) [visibleButtons addObject:child];
                }
                [anchors removeAllObjects];
                [anchors addObjectsFromArray:visibleButtons];
                [anchors sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
                    if (fabs(a.center.y - b.center.y) > 1.0) return a.center.y < b.center.y ? NSOrderedAscending : NSOrderedDescending;
                    return a.center.x < b.center.x ? NSOrderedAscending : NSOrderedDescending;
                }];
                if (anchors.count > 4) [anchors removeObjectsInRange:NSMakeRange(4, anchors.count - 4)];
            }
            if (anchors.count == 4 && !expanded) {
                objc_setAssociatedObject(view, &CC5ApplyingCenteringKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                for (NSUInteger i = 0; i < 4; i++) {
                    UIView *child = anchors[i];
                    CGRect frame = child.frame;
                    CGFloat targetX = (i & 1) ? 77.0 : 17.0;
                    CGFloat targetY = (i & 2) ? 77.0 : 17.0;
                    if (fabs(CGRectGetMinX(frame) - targetX) > 0.5 || fabs(CGRectGetMinY(frame) - targetY) > 0.5) {
                        child.center = CGPointMake(targetX + CGRectGetWidth(frame) * 0.5,
                                                   targetY + CGRectGetHeight(frame) * 0.5);
                    }
                }
                objc_setAssociatedObject(view, &CC5ApplyingCenteringKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            CC5LogNetworkSnapshot(view, buttons, "after-center");
        }
    }
    for (UIView *child in view.subviews) CC5CenterNetworkSubviews(child, depth + 1);
}

static id (*CC5OriginalProviderInitRules)(id, SEL, id);
static id CC5ProviderInitRulesHook(id self, SEL cmd, id rules) {
    id result = CC5OriginalProviderInitRules(self, cmd, rules);
    if (result) CC5WidenProvider(result);
    return result;
}

static CGFloat (*CC5OriginalItemEdgeSize)(id, SEL);
static CGFloat CC5ItemEdgeSizeHook(id self, SEL cmd) {
    CGFloat value = CC5OriginalItemEdgeSize(self, cmd);
    return value * 0.8;
}
static CGFloat (*CC5OriginalItemSpacing)(id, SEL);
static CGFloat CC5ItemSpacingHook(id self, SEL cmd) {
    CGFloat value = CC5OriginalItemSpacing(self, cmd);
    return value * 0.8;
}

static void (*CC5OriginalConnectivityLayout)(id, SEL);
static void CC5ConnectivityLayoutHook(id self, SEL cmd) {
    CC5OriginalConnectivityLayout(self, cmd);
    UIView *root = [self viewIfLoaded];
    if (!root) return;
    BOOL expanded = NO;
    SEL expandedSEL = NSSelectorFromString(@"isExpanded");
    if ([self respondsToSelector:expandedSEL]) {
        BOOL (*sendBool)(id, SEL) = (BOOL (*)(id, SEL))objc_msgSend;
        expanded = sendBool(self, expandedSEL);
    }
    for (UIView *child in root.subviews) {
        if (![child isKindOfClass:UIScrollView.class]) continue;
        UIScrollView *scroll = (UIScrollView *)child;
        NSMutableArray<UIView *> *buttons = [NSMutableArray array];
        Class labeledButtonClass = objc_getClass("CCUILabeledRoundButton");
        if (labeledButtonClass) for (UIView *item in scroll.subviews) if ([item isKindOfClass:labeledButtonClass]) [buttons addObject:item];
        CC5LogNetworkSnapshot(scroll, buttons, "connectivity-viewWillLayoutSubviews");
        UIEdgeInsets inset = expanded ? UIEdgeInsetsZero : UIEdgeInsetsMake(-4.0, -9.0, 0.0, 0.0);
        BOOL insetChanged = !UIEdgeInsetsEqualToEdgeInsets(scroll.contentInset, inset);
        if (insetChanged) scroll.contentInset = inset;
        if (!expanded && !CGPointEqualToPoint(scroll.contentOffset, CGPointZero))
            scroll.contentOffset = CGPointZero;
        objc_setAssociatedObject(scroll, &CC5CollapsedStateKey, @(!expanded), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        CC5ScheduleSnapshotFollowup(scroll);
        if (!expanded) {
            __weak UIScrollView *weakScroll = scroll;
            const NSTimeInterval delays[] = {0.03, 0.12, 0.30, 0.60};
            for (NSUInteger i = 0; i < sizeof(delays) / sizeof(delays[0]); i++) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delays[i] * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    UIScrollView *target = weakScroll;
                    if (target.window) CC5CenterNetworkSubviews(target, 0);
                });
            }
        }
    }
}

static void CC5InstallLayoutDiagnostics(void);
static id (*CC5OriginalControlCenterWindowInit)(id, SEL, id, id, id, long, id);
static id CC5ControlCenterWindowInitHook(id self, SEL cmd, id scene, id root, id strategy, long role, id debugName) {
    CC5InstallLayoutDiagnostics();
    id result = CC5OriginalControlCenterWindowInit(self, cmd, scene, root, strategy, role, debugName);
    os_log(TweakLog(), "CC5_DIAG controlCenterWindowInit");
    return result;
}

static void (*CC5OriginalButtonSetCenter)(id, SEL, CGPoint);
static void CC5ButtonSetCenterHook(id self, SEL cmd, CGPoint center) {
    CC5OriginalButtonSetCenter(self, cmd, center);
    UIView *button = (UIView *)self;
    UIView *parent = button.superview;
    if (parent && !objc_getAssociatedObject(parent, &CC5ApplyingCenteringKey)) {
        Class labeledButtonClass = objc_getClass("CCUILabeledRoundButton");
        if (labeledButtonClass && [button isKindOfClass:labeledButtonClass]) {
            NSMutableArray<UIView *> *siblings = [NSMutableArray array];
            for (UIView *child in parent.subviews) if ([child isKindOfClass:labeledButtonClass]) [siblings addObject:child];
            if (siblings.count >= 4) {
                CC5LogNetworkSnapshot(parent, siblings, "setCenter");
                if (objc_getAssociatedObject(parent, &CC5CollapsedStateKey)) CC5ScheduleParentCentering(button);
            }
        }
    }
}

static void CC5ScheduleParentCentering(UIView *button) {
    UIView *parent = button.superview;
    if (!parent || objc_getAssociatedObject(parent, &CC5CenteringScheduledKey)) return;
    objc_setAssociatedObject(parent, &CC5CenteringScheduledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIView *weakParent = parent;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *container = weakParent;
        if (!container) return;
        objc_setAssociatedObject(container, &CC5CenteringScheduledKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        CC5CenterNetworkSubviews(container, 0);
    });
}

static char CC5LayoutGenerationKey;
static void CC5ScheduleSettledCentering(id controller) {
    UIView *root = [controller viewIfLoaded];
    if (!root) return;
    CC5CenterNetworkSubviews(root, 0);
    NSUInteger generation = [objc_getAssociatedObject(controller, &CC5LayoutGenerationKey) unsignedIntegerValue] + 1;
    objc_setAssociatedObject(controller, &CC5LayoutGenerationKey, @(generation), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak id weakController = controller;
    const NSTimeInterval delays[] = {0.08, 0.22, 0.45, 0.72, 0.95};
    for (NSUInteger index = 0; index < sizeof(delays) / sizeof(delays[0]); index++) {
        NSTimeInterval delay = delays[index];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            id target = weakController;
            if (!target || [objc_getAssociatedObject(target, &CC5LayoutGenerationKey) unsignedIntegerValue] != generation) return;
            UIView *settledRoot = [target viewIfLoaded];
            if (settledRoot) CC5CenterNetworkSubviews(settledRoot, 0);
        });
    }
}

static void CC5SnapshotNetworkViews(UIView *view, NSUInteger depth, const char *phase) {
    if (!view || depth > 24) return;
    Class labeledButtonClass = objc_getClass("CCUILabeledRoundButton");
    if ([view isKindOfClass:UIScrollView.class] && labeledButtonClass) {
        NSMutableArray<UIView *> *buttons = [NSMutableArray array];
        for (UIView *child in view.subviews) if ([child isKindOfClass:labeledButtonClass]) [buttons addObject:child];
        if (buttons.count >= 4) CC5LogNetworkSnapshot(view, buttons, phase);
    }
    for (UIView *child in view.subviews) CC5SnapshotNetworkViews(child, depth + 1, phase);
}

static void (*CC5OriginalUpdateModules)(id, SEL);
static void CC5UpdateModulesHook(id self, SEL cmd) {
    CC5OriginalUpdateModules(self, cmd);
    UIView *root = [self viewIfLoaded];
    if (root) CC5SnapshotNetworkViews(root, 0, "_updateModuleLayout");
    CC5ScheduleSettledCentering(self);
}

static void (*CC5OriginalCollectionLayout)(id, SEL);
static void CC5CollectionLayoutHook(id self, SEL cmd) {
    CC5OriginalCollectionLayout(self, cmd);
    UIView *root = [self viewIfLoaded];
    if (root) {
        CC5SnapshotNetworkViews(root, 0, "collection-viewDidLayoutSubviews");
        CC5ScheduleSettledCentering(self);
    }
}
static void CC5InstallLayoutDiagnostics(void) {
    Class options = objc_getClass("CCUILayoutOptions");
    if (options) {
        SEL edge = @selector(itemEdgeSize);
        SEL spacing = @selector(itemSpacing);
        if (class_getInstanceMethod(options, edge) && !CC5OriginalItemEdgeSize) {
            MSHookMessageEx(options, edge, (IMP)CC5ItemEdgeSizeHook, (IMP *)&CC5OriginalItemEdgeSize);
            os_log(TweakLog(), "CC5_DIAG itemEdgeSizeHook=yes");
        }
        if (class_getInstanceMethod(options, spacing) && !CC5OriginalItemSpacing) {
            MSHookMessageEx(options, spacing, (IMP)CC5ItemSpacingHook, (IMP *)&CC5OriginalItemSpacing);
            os_log(TweakLog(), "CC5_DIAG itemSpacingHook=yes");
        }
    }
    Class connectivity = objc_getClass("CCUIConnectivityModuleViewController");
    SEL connectivityLayout = @selector(viewWillLayoutSubviews);
    if (connectivity && class_getInstanceMethod(connectivity, connectivityLayout) && !CC5OriginalConnectivityLayout) {
        MSHookMessageEx(connectivity, connectivityLayout, (IMP)CC5ConnectivityLayoutHook, (IMP *)&CC5OriginalConnectivityLayout);
        os_log(TweakLog(), "CC5_DIAG connectivityLayoutHook=yes");
    }
    Class modular = objc_getClass("CCUIModularControlCenterOverlayViewController");
    if (modular) {
        SEL update = NSSelectorFromString(@"_updateModuleLayout");
        if (class_getInstanceMethod(modular, update) && !CC5OriginalUpdateModules) {
            MSHookMessageEx(modular, update, (IMP)CC5UpdateModulesHook, (IMP *)&CC5OriginalUpdateModules);
            os_log(TweakLog(), "CC5_DIAG modularUpdateMethod=yes");
        }
        Class labeledButton = objc_getClass("CCUILabeledRoundButton");
        SEL setCenter = @selector(setCenter:);
        if (labeledButton && class_getInstanceMethod(labeledButton, setCenter) && !CC5OriginalButtonSetCenter) {
            MSHookMessageEx(labeledButton, setCenter, (IMP)CC5ButtonSetCenterHook, (IMP *)&CC5OriginalButtonSetCenter);
            os_log(TweakLog(), "CC5_DIAG buttonSetCenterHook=yes");
        }
    }
    Class collection = objc_getClass("CCUIModuleCollectionViewController");
    if (collection) {
        SEL layout = @selector(viewDidLayoutSubviews);
        if (class_getInstanceMethod(collection, layout) && !CC5OriginalCollectionLayout) {
            MSHookMessageEx(collection, layout, (IMP)CC5CollectionLayoutHook, (IMP *)&CC5OriginalCollectionLayout);
            os_log(TweakLog(), "CC5_DIAG collectionLayoutHook=yes");
        }
    }
    Class provider = objc_getClass("CCUIControlCenterPositionProvider");
    Class rule = objc_getClass("CCUIControlCenterPositionProviderPackingRule");
    os_log(TweakLog(), "CC5_DIAG classes provider=%{public}s rule=%{public}s", provider ? "yes" : "no", rule ? "yes" : "no");
    if (provider && !CC5OriginalProviderInitRules) {
        SEL initRules = NSSelectorFromString(@"initWithPackingRules:");
        Method method = class_getInstanceMethod(provider, initRules);
        os_log(TweakLog(), "CC5_DIAG providerInitRulesMethod=%{public}s", method ? "yes" : "no");
        if (method) MSHookMessageEx(provider, initRules, (IMP)CC5ProviderInitRulesHook, (IMP *)&CC5OriginalProviderInitRules);
    }
    if (provider && !CC5OriginalRegenerateRects) {
        Method method = class_getInstanceMethod(provider, @selector(regenerateRectsWithOrderedIdentifiers:orderedSizes:));
        os_log(TweakLog(), "CC5_DIAG providerMethod=%{public}s", method ? "yes" : "no");
        if (method) MSHookMessageEx(provider, @selector(regenerateRectsWithOrderedIdentifiers:orderedSizes:), (IMP)CC5RegenerateRectsHook, (IMP *)&CC5OriginalRegenerateRects);
    }
}

__attribute__((constructor)) static void CC5Initialize(void) {
    os_log(TweakLog(), "ApelinLoaded %{public}s in %{public}s", APELIN_BUILD_ID, getprogname());
    Class springBoard = objc_getClass("SpringBoard");
    Class window = objc_getClass("SBControlCenterWindow");
    if (window) {
        SEL initSEL = NSSelectorFromString(@"initWithWindowScene:rootViewController:layoutStrategy:role:debugName:");
        if (class_getInstanceMethod(window, initSEL)) {
            MSHookMessageEx(window, initSEL, (IMP)CC5ControlCenterWindowInitHook, (IMP *)&CC5OriginalControlCenterWindowInit);
            os_log(TweakLog(), "CC5_DIAG windowInitMethod=yes");
        }
    }
    if (!springBoard) return;
    MSHookMessageEx(springBoard, @selector(applicationDidFinishLaunching:), (IMP)CC5DidFinishLaunching, (IMP *)&CC5OriginalDidFinishLaunching);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        CC5InstallLayoutDiagnostics();
    });
}
