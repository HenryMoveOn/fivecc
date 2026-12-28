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
    os_log(TweakLog(), "CC5_PROVIDER widened packing limit to five columns");
}

static void (*CC5OriginalRegenerateRects)(id, SEL, id, id);
static void CC5RegenerateRectsHook(id self, SEL cmd, id identifiers, id sizes) {
    CC5WidenProvider(self);
    CC5OriginalRegenerateRects(self, cmd, identifiers, sizes);
}

static void CC5TraceObject(id object) {
    unsigned int count = 0;
    Class cls = object_getClass(object);
    os_log(TweakLog(), "CC5_PROVIDER class=%{public}s", class_getName(cls));
    Ivar *ivars = class_copyIvarList(cls, &count);
    for (unsigned int i = 0; i < count; i++) {
        Ivar ivar = ivars[i];
        const char *name = ivar_getName(ivar);
        const char *type = ivar_getTypeEncoding(ivar);
        if (type && *type == '@') {
            id value = object_getIvar(object, ivar);
            os_log(TweakLog(), "CC5_PROVIDER %{public}s class=%{public}s", name, value ? object_getClassName(value) : "nil");
            if ([value isKindOfClass:NSArray.class]) {
                Class rule = objc_getClass("CCUIControlCenterPositionProviderPackingRule");
                for (id item in (NSArray *)value) {
                    if (rule && [item isKindOfClass:rule]) CC5TraceObject(item);
                    else break;
                }
            }
        } else if (type && (*type == 'Q' || *type == '{')) {
            NSUInteger length = 0;
            NSGetSizeAndAlignment(type, &length, NULL);
            unsigned long long values[4] = {0};
            if (length <= sizeof(values)) {
                memcpy(values, (const char *)(__bridge const void *)object + ivar_getOffset(ivar), length);
                os_log(TweakLog(), "CC5_PROVIDER %{public}s %{public}s = %llu,%llu,%llu,%llu", name, type, values[0], values[1], values[2], values[3]);
            }
        }
    }
    free(ivars);
}

static void CC5TraceNetwork(UIView *view, NSUInteger depth, BOOL inNetwork, NSUInteger *budget) {
    if (depth > 24 || !*budget) return;
    NSString *name = NSStringFromClass(view.class);
    BOOL network = inNetwork || [name containsString:@"Connectivity"] || [name containsString:@"Network"] || [name containsString:@"Wifi"] || [name containsString:@"WiFi"] || [name containsString:@"Airplane"] || [name containsString:@"Bluetooth"];
    --*budget;
    os_log(TweakLog(), "CC5_VIEW depth=%lu network=%d class=%{public}@ children=%lu frame=%{public}@ bounds=%{public}@", (unsigned long)depth, network, name, (unsigned long)view.subviews.count, NSStringFromCGRect(view.frame), NSStringFromCGRect(view.bounds));
    NSUInteger childCount = view.subviews.count;
    if (network) childCount = MIN(childCount, 10);
    for (NSUInteger index = 0; index < childCount; index++) CC5TraceNetwork(view.subviews[index], depth + 1, network, budget);
}

static char CC5OriginalSubviewTransformKey;
static char CC5CenteringScheduledKey;
static char CC5ApplyingCenteringKey;
static char CC5SnapshotSamplesKey;
static char CC5SnapshotFollowupKey;
static void CC5ScheduleParentCentering(UIView *button);
static void CC5LogNetworkSnapshot(UIView *container, NSArray<UIView *> *buttons, const char *phase) {
    if (!container) return;
    UIInterfaceOrientation orientation = container.window.windowScene.interfaceOrientation;
    int expanded = -1; // No responder exposed isExpanded.
    UIResponder *responder = container;
    for (NSUInteger level = 0; responder && level < 16; level++, responder = responder.nextResponder) {
        SEL expandedSEL = NSSelectorFromString(@"isExpanded");
        if ([responder isKindOfClass:UIViewController.class] && [responder respondsToSelector:expandedSEL]) {
            BOOL (*sendBool)(id, SEL) = (BOOL (*)(id, SEL))objc_msgSend;
            expanded = sendBool(responder, expandedSEL) ? 1 : 0;
            break;
        }
    }
    BOOL animating = NO;
    UIView *ancestor = container;
    for (NSUInteger level = 0; ancestor && level < 12; level++, ancestor = ancestor.superview) {
        if (ancestor.layer.animationKeys.count) { animating = YES; break; }
    }
    CFTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    NSString *phaseKey = @(phase);
    NSMutableDictionary *samples = objc_getAssociatedObject(container, &CC5SnapshotSamplesKey);
    if (!samples) {
        samples = [NSMutableDictionary dictionary];
        objc_setAssociatedObject(container, &CC5SnapshotSamplesKey, samples, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSArray<NSNumber *> *previous = samples[phaseKey];
    BOOL sameState = previous && previous[1].integerValue == orientation && previous[2].intValue == expanded &&
                     previous[3].boolValue == animating && previous[4].unsignedIntegerValue == buttons.count;
    if (previous && now - previous[0].doubleValue < (sameState ? 0.12 : 0.025)) return;
    samples[phaseKey] = @[@(now), @(orientation), @(expanded), @(animating), @(buttons.count)];

    NSMutableString *geometry = [NSMutableString stringWithFormat:@"frame=%@ bounds=%@", NSStringFromCGRect(container.frame), NSStringFromCGRect(container.bounds)];
    if ([container isKindOfClass:UIScrollView.class]) {
        UIScrollView *scroll = (UIScrollView *)container;
        [geometry appendFormat:@" content=%@ offset=%@ inset=%@ adjustedInset=%@", NSStringFromCGSize(scroll.contentSize),
            NSStringFromCGPoint(scroll.contentOffset), NSStringFromUIEdgeInsets(scroll.contentInset), NSStringFromUIEdgeInsets(scroll.adjustedContentInset)];
    }
    os_log(TweakLog(), "CC5_SNAPSHOT build=%{public}s phase=%{public}s t=%.6f container=%{public}p class=%{public}s orientation=%ld expanded=%d animating=%d count=%lu %{public}@",
           APELIN_BUILD_ID, phase, now, (__bridge void *)container, class_getName(container.class), (long)orientation, expanded, animating, (unsigned long)buttons.count, geometry);
    for (NSUInteger i = 0; i < buttons.count; i++) {
        UIView *button = buttons[i];
        CALayer *presentation = button.layer.presentationLayer;
        os_log(TweakLog(), "CC5_BUTTON phase=%{public}s t=%.6f container=%{public}p index=%lu button=%{public}p center=%{public}@ frame=%{public}@ transform=%{public}@ presentationPosition=%{public}@ alpha=%.2f hidden=%d",
               phase, now, (__bridge void *)container, (unsigned long)i, (__bridge void *)button, NSStringFromCGPoint(button.center), NSStringFromCGRect(button.frame),
               NSStringFromCGAffineTransform(button.transform), presentation ? NSStringFromCGPoint(presentation.position) : @"none", button.alpha, button.hidden);
    }
}

static void CC5ScheduleSnapshotFollowup(UIScrollView *scroll) {
    if (objc_getAssociatedObject(scroll, &CC5SnapshotFollowupKey)) return;
    objc_setAssociatedObject(scroll, &CC5SnapshotFollowupKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIScrollView *weakScroll = scroll;
    const NSTimeInterval delays[] = {0.06, 0.24, 0.55, 1.0};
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
    if (CC5HasActiveAncestorAnimation(view)) return;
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
            // 2. 保持系统布局给出的按钮中心，不再二次压缩按钮间距。
            //    80% 只作用于按钮自身；contentInset 由模块展开状态钩子处理。
            NSMutableArray<UIView *> *anchors = [NSMutableArray arrayWithArray:buttons];
            [anchors sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
                if (fabs(a.center.y - b.center.y) > 1.0) return a.center.y < b.center.y ? NSOrderedAscending : NSOrderedDescending;
                return a.center.x < b.center.x ? NSOrderedAscending : NSOrderedDescending;
            }];
            if (anchors.count > 4) [anchors removeObjectsInRange:NSMakeRange(4, anchors.count - 4)];
            if (anchors.count == 4) {
                CGFloat minX = CGFLOAT_MAX, maxX = -CGFLOAT_MAX;
                CGFloat minY = CGFLOAT_MAX, maxY = -CGFLOAT_MAX;
                for (UIView *child in anchors) {
                    CGRect frame = child.frame;
                    minX = MIN(minX, CGRectGetMinX(frame)); maxX = MAX(maxX, CGRectGetMaxX(frame));
                    minY = MIN(minY, CGRectGetMinY(frame)); maxY = MAX(maxY, CGRectGetMaxY(frame));
                }
                CGFloat dx = CGRectGetMidX(view.bounds) - (minX + maxX) * 0.5;
                CGFloat dy = CGRectGetMidY(view.bounds) - (minY + maxY) * 0.5;
                objc_setAssociatedObject(view, &CC5ApplyingCenteringKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                for (UIView *child in buttons) {
                    CGPoint center = child.center;
                    child.center = CGPointMake(center.x + dx, center.y + dy);
                }
                objc_setAssociatedObject(view, &CC5ApplyingCenteringKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            CC5LogNetworkSnapshot(view, buttons, "after-center");
            // 仅复核中心确有变化时安排一次，避免稳定布局下无限自调度。
            if (buttons.count == 4) {
                BOOL needsCentering = NO;
                NSMutableArray<UIView *> *visible = [NSMutableArray array];
                for (UIView *child in buttons) {
                    CGPoint center = child.center;
                    if (center.x >= CGRectGetMinX(view.bounds) && center.x <= CGRectGetMaxX(view.bounds) &&
                        center.y >= CGRectGetMinY(view.bounds) && center.y <= CGRectGetMaxY(view.bounds)) {
                        [visible addObject:child];
                    }
                }
                if (visible.count == 4) {
                    CGFloat minX = CGFLOAT_MAX, maxX = -CGFLOAT_MAX;
                    CGFloat minY = CGFLOAT_MAX, maxY = -CGFLOAT_MAX;
                    for (UIView *child in visible) {
                        minX = MIN(minX, CGRectGetMinX(child.frame));
                        maxX = MAX(maxX, CGRectGetMaxX(child.frame));
                        minY = MIN(minY, CGRectGetMinY(child.frame));
                        maxY = MAX(maxY, CGRectGetMaxY(child.frame));
                    }
                    needsCentering = fabs(CGRectGetMidX(view.bounds) - (minX + maxX) * 0.5) > 0.5 ||
                                          fabs(CGRectGetMidY(view.bounds) - (minY + maxY) * 0.5) > 0.5;
                }
                if (needsCentering) for (UIView *child in buttons) CC5ScheduleParentCentering(child);
            }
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

static void (*CC5OriginalRefreshProviders)(id, SEL);

static void CC5RefreshProvidersHook(id self, SEL cmd) {
    os_log(TweakLog(), "CC5_DIAG refreshPositionProviders");
    CC5OriginalRefreshProviders(self, cmd);
}
static id (*CC5OriginalProviderForOrientation)(id, SEL, long);
static id CC5ProviderForOrientationHook(id self, SEL cmd, long orientation) {
    id provider = CC5OriginalProviderForOrientation(self, cmd, orientation);
    static CFTimeInterval lastTrace;
    CFTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (provider && orientation == UIInterfaceOrientationPortrait && now - lastTrace > 3) {
        lastTrace = now;
        CC5TraceObject(provider);
        __weak UIViewController *controller = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{
            NSUInteger budget = 40;
            UIView *root = controller.viewIfLoaded.window ?: controller.viewIfLoaded;
            if (root) CC5TraceNetwork(root, 0, NO, &budget);
        });
    }
    return provider;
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
        if (!UIEdgeInsetsEqualToEdgeInsets(scroll.contentInset, inset)) scroll.contentInset = inset;
        CC5ScheduleSnapshotFollowup(scroll);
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
            if (siblings.count >= 4) CC5LogNetworkSnapshot(parent, siblings, "setCenter");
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
        static CFTimeInterval lastTrace;
        CFTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        if (now - lastTrace > 1.0) {
            lastTrace = now;
            NSUInteger budget = 500;
            os_log(TweakLog(), "CC5_VIEWTRACE controller=%{public}s root=%{public}@", object_getClassName(self), NSStringFromClass(root.class));
            CC5TraceNetwork(root, 0, NO, &budget);
        }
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
        SEL refresh = NSSelectorFromString(@"_refreshPositionProviders");
        if (class_getInstanceMethod(collection, refresh) && !CC5OriginalRefreshProviders) {
            MSHookMessageEx(collection, refresh, (IMP)CC5RefreshProvidersHook, (IMP *)&CC5OriginalRefreshProviders);
            os_log(TweakLog(), "CC5_DIAG refreshMethod=yes");
        }
        SEL providerSEL = NSSelectorFromString(@"_positionProviderForInterfaceOrientation:");
        if (class_getInstanceMethod(collection, providerSEL) && !CC5OriginalProviderForOrientation) {
            MSHookMessageEx(collection, providerSEL, (IMP)CC5ProviderForOrientationHook, (IMP *)&CC5OriginalProviderForOrientation);
            os_log(TweakLog(), "CC5_DIAG orientationMethod=yes");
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
