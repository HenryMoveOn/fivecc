// SPDX-License-Identifier: MIT
// Copyright (c) 2026 OwnGoal Studio
#import <UIKit/UIKit.h>
#import <os/log.h>
#import <substrate.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <math.h>
#import <stdio.h>
#import <string.h>
#import <errno.h>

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
static char CC5NaturalCenterKey;
static char CC5CenteringScheduledKey;
static char CC5ApplyingCenteringKey;
static void CC5ScheduleParentCentering(UIView *button);
static void CC5ScheduleSettledCentering(id controller);
static void CC5WriteNetworkSnapshot(UIView *container, NSArray<UIView *> *buttons, const char *phase) {
    const char *path = "/private/var/tmp/cc5-network-hierarchy.txt";
    FILE *file = fopen(path, "a");
    if (!file) {
        os_log_error(TweakLog(), "CC5_SNAPSHOT open failed errno=%d", errno);
        return;
    }
    if (fseek(file, 0, SEEK_END) != 0 || ftell(file) > 128 * 1024) {
        fclose(file);
        return;
    }
    fprintf(file, "phase=%s time=%.3f class=%s bounds={{%.2f,%.2f},{%.2f,%.2f}} frame={{%.2f,%.2f},{%.2f,%.2f}} offset={{%.2f,%.2f}} content={{%.2f,%.2f}} count=%lu\n",
            phase, NSProcessInfo.processInfo.systemUptime, class_getName(container.class),
            container.bounds.origin.x, container.bounds.origin.y, container.bounds.size.width, container.bounds.size.height,
            container.frame.origin.x, container.frame.origin.y, container.frame.size.width, container.frame.size.height,
            [container isKindOfClass:UIScrollView.class] ? ((UIScrollView *)container).contentOffset.x : 0.0,
            [container isKindOfClass:UIScrollView.class] ? ((UIScrollView *)container).contentOffset.y : 0.0,
            [container isKindOfClass:UIScrollView.class] ? ((UIScrollView *)container).contentSize.width : 0.0,
            [container isKindOfClass:UIScrollView.class] ? ((UIScrollView *)container).contentSize.height : 0.0,
            (unsigned long)buttons.count);
    for (NSUInteger i = 0; i < buttons.count; i++) {
        UIView *button = buttons[i];
        fprintf(file, "  button[%lu] center={{%.2f,%.2f}} frame={{%.2f,%.2f},{%.2f,%.2f}} bounds={{%.2f,%.2f}} scale={{%.3f,%.3f}} hidden=%d alpha=%.2f\n",
                (unsigned long)i, button.center.x, button.center.y, button.frame.origin.x, button.frame.origin.y,
                button.frame.size.width, button.frame.size.height, button.bounds.size.width, button.bounds.size.height,
                button.transform.a, button.transform.d, button.hidden, button.alpha);
        UIView *node = button;
        NSUInteger level = 0;
        while (node && level < 12) {
            CGRect inWindow = node.window ? [node convertRect:node.bounds toView:node.window] : CGRectZero;
            fprintf(file, "    ancestor[%lu] class=%s frame={{%.2f,%.2f},{%.2f,%.2f}} bounds={{%.2f,%.2f},{%.2f,%.2f}} clip=%d hidden=%d windowRect={{%.2f,%.2f},{%.2f,%.2f}}\n",
                    (unsigned long)level, class_getName(node.class), node.frame.origin.x, node.frame.origin.y,
                    node.frame.size.width, node.frame.size.height, node.bounds.origin.x, node.bounds.origin.y,
                    node.bounds.size.width, node.bounds.size.height, node.clipsToBounds, node.hidden,
                    inWindow.origin.x, inWindow.origin.y, inWindow.size.width, inWindow.size.height);
            node = node.superview;
            level++;
        }
    }
    fflush(file);
    fclose(file);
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
            // 2. 将系统最近一次布局中心作为自然锚点；补偿只由当前几何计算，不累加旧结果。
            NSMutableArray<UIView *> *anchors = [NSMutableArray arrayWithArray:buttons];
            [anchors sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
                NSValue *av = objc_getAssociatedObject(a, &CC5NaturalCenterKey);
                NSValue *bv = objc_getAssociatedObject(b, &CC5NaturalCenterKey);
                CGPoint ac = av ? av.CGPointValue : a.center;
                CGPoint bc = bv ? bv.CGPointValue : b.center;
                if (fabs(ac.y - bc.y) > 1.0) return ac.y < bc.y ? NSOrderedAscending : NSOrderedDescending;
                return ac.x < bc.x ? NSOrderedAscending : NSOrderedDescending;
            }];
            if (anchors.count > 4) [anchors removeObjectsInRange:NSMakeRange(4, anchors.count - 4)];
            if (anchors.count == 4) {
                CGFloat minX = CGFLOAT_MAX, maxX = -CGFLOAT_MAX;
                CGFloat minY = CGFLOAT_MAX, maxY = -CGFLOAT_MAX;
                for (UIView *child in anchors) {
                    NSValue *saved = objc_getAssociatedObject(child, &CC5NaturalCenterKey);
                    CGPoint center = saved ? saved.CGPointValue : child.center;
                    CGRect frame = (CGRect){CGPointZero, child.bounds.size};
                    frame = CGRectApplyAffineTransform(frame, child.transform);
                    minX = MIN(minX, center.x - frame.size.width * 0.5); maxX = MAX(maxX, center.x + frame.size.width * 0.5);
                    minY = MIN(minY, center.y - frame.size.height * 0.5); maxY = MAX(maxY, center.y + frame.size.height * 0.5);
                }
                CGFloat dx = CGRectGetMidX(view.bounds) - (minX + maxX) * 0.5;
                CGFloat dy = CGRectGetMidY(view.bounds) - (minY + maxY) * 0.5;
                objc_setAssociatedObject(view, &CC5ApplyingCenteringKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                for (UIView *child in buttons) {
                    NSValue *saved = objc_getAssociatedObject(child, &CC5NaturalCenterKey);
                    CGPoint natural = saved ? saved.CGPointValue : child.center;
                    CGPoint target = CGPointMake(natural.x + dx, natural.y + dy);
                    if (!CGPointEqualToPoint(child.center, target)) child.center = target;
                }
                objc_setAssociatedObject(view, &CC5ApplyingCenteringKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            CC5WriteNetworkSnapshot(view, buttons, "after-center");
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
    CC5ScheduleSettledCentering(self);
    for (UIView *child in root.subviews) {
        if (![child isKindOfClass:UIScrollView.class]) continue;
        UIScrollView *scroll = (UIScrollView *)child;
        // 不以展开状态猜 inset：按当前可视 2×2 按钮边界计算居中所需的滚动区域补偿。
        NSMutableArray<UIView *> *buttons = [NSMutableArray array];
        Class labeledButtonClass = objc_getClass("CCUILabeledRoundButton");
        for (UIView *item in scroll.subviews) if (labeledButtonClass && [item isKindOfClass:labeledButtonClass]) {
            NSValue *saved = objc_getAssociatedObject(item, &CC5NaturalCenterKey);
            CGPoint center = saved ? saved.CGPointValue : item.center;
            if (center.x >= 0 && center.x <= scroll.bounds.size.width && center.y >= 0 && center.y <= scroll.bounds.size.height) [buttons addObject:item];
        }
        if (buttons.count != 4) continue;
        CGFloat minX = CGFLOAT_MAX, maxX = -CGFLOAT_MAX, minY = CGFLOAT_MAX, maxY = -CGFLOAT_MAX;
        for (UIView *item in buttons) {
            NSValue *saved = objc_getAssociatedObject(item, &CC5NaturalCenterKey);
            CGPoint center = saved ? saved.CGPointValue : item.center;
            CGRect box = CGRectApplyAffineTransform((CGRect){CGPointZero, item.bounds.size}, item.transform);
            minX = MIN(minX, center.x - box.size.width * 0.5); maxX = MAX(maxX, center.x + box.size.width * 0.5);
            minY = MIN(minY, center.y - box.size.height * 0.5); maxY = MAX(maxY, center.y + box.size.height * 0.5);
        }
        CGFloat dx = CGRectGetMidX(scroll.bounds) - (minX + maxX) * 0.5;
        CGFloat dy = CGRectGetMidY(scroll.bounds) - (minY + maxY) * 0.5;
        UIEdgeInsets inset = UIEdgeInsetsMake(dy, dx, -dy, -dx);
        if (!UIEdgeInsetsEqualToEdgeInsets(scroll.contentInset, inset)) scroll.contentInset = inset;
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
            objc_setAssociatedObject(button, &CC5NaturalCenterKey, [NSValue valueWithCGPoint:center], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            CC5ScheduleParentCentering(button);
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

static void (*CC5OriginalUpdateModules)(id, SEL);
static void CC5UpdateModulesHook(id self, SEL cmd) {
    CC5OriginalUpdateModules(self, cmd);
    CC5ScheduleSettledCentering(self);
}

static void (*CC5OriginalCollectionLayout)(id, SEL);
static void CC5CollectionLayoutHook(id self, SEL cmd) {
    CC5OriginalCollectionLayout(self, cmd);
    UIView *root = [self viewIfLoaded];
    if (root) {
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
