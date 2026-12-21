// ============================================================
//  MeituanZSTweak.m — 美团众包抢单助手（TrollFools 注入版 · 正式版）
// ============================================================
//  功能：
//   1) 抢单大厅订单按「单价(fee)」从高到低排序
//   2) 自动抢单：单价>=设定值 且 距离<=设定值 时自动抢
//  无 substrate 依赖，纯 Objective-C runtime。
//  注入后右上角出现 ⚙ 悬浮按钮，点开设置。

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>

#define kSort     @"zs_sort"
#define kEnabled  @"zs_enabled"
#define kMinPrice @"zs_min_price"
#define kMaxDist  @"zs_max_dist"

static NSUserDefaults *UD(void) { return [NSUserDefaults standardUserDefaults]; }
static BOOL cfgBool(NSString *k, BOOL d) { id v=[UD() objectForKey:k]; return v?[v boolValue]:d; }
static NSInteger cfgInt(NSString *k, NSInteger d) { id v=[UD() objectForKey:k]; return v?[v integerValue]:d; }
static double cfgDbl(NSString *k, double d) { id v=[UD() objectForKey:k]; return v?[v doubleValue]:d; }

// ============ 数值读取（多候选字段） ============
static double numVal(id obj, NSString *key) {
    if (!obj || !key) return 0;
    @try {
        if ([obj respondsToSelector:NSSelectorFromString(key)]) {
            id v = [obj valueForKey:key];
            if (v) return [v doubleValue];
        }
    } @catch (NSException *e) {}
    return 0;
}

// 单价（配送费/收入）
static double zs_priceOf(id item) {
    if (!item) return 0;
    NSArray *keys = @[@"fee", @"rewardIncomeStr", @"activityIncomeTotal",
                      @"actualPayAmount", @"actualChargeAmount", @"price",
                      @"deliveryFee", @"amount", @"orderIncomeInfo"];
    for (NSString *k in keys) { double d = numVal(item, k); if (d > 0) return d; }
    return 0;
}

// 距离（公里）
static double zs_distanceOf(id item) {
    if (!item) return 0;
    NSArray *keys = @[@"deliverDistance", @"deliveryDistance", @"businessDistance",
                      @"customDistance", @"distance"];
    for (NSString *k in keys) { double d = numVal(item, k); if (d > 0) return d; }
    return 0;
}

static NSComparisonResult zs_priceSort(id a, id b) {
    double pa = zs_priceOf(a), pb = zs_priceOf(b);
    if (pa > pb) return NSOrderedAscending;   // 高价在前
    if (pa < pb) return NSOrderedDescending;
    return NSOrderedSame;
}

// ============ 自动抢单触发 ============
static void zs_tryGrab(id item) {
    Class c = NSClassFromString(@"BMPWaybillParticipantGrabOperation");
    if (!c) return;
    id op = [[c alloc] init];
    if (!op) return;
    SEL sel = NSSelectorFromString(@"participantGrabWaybill:sourceType:succeed:failed:");
    if (![op respondsToSelector:sel]) return;
    @try {
        ((void(*)(id, SEL, id, long, id, id))objc_msgSend)(op, sel, item, 0, nil, nil);
    } @catch (NSException *e) {}
}

static NSMutableSet *tried = nil;
static id g_adapter = nil;

// ============ 排序 Hook（手动 runtime swizzling） ============
static IMP orig_dispatchOrderList = NULL;
static IMP orig_buildSections = NULL;

static id new_dispatchOrderList(id self, SEL _cmd) {
    id arr = orig_dispatchOrderList ? ((id(*)(id,SEL))orig_dispatchOrderList)(self, _cmd) : nil;
    if (self) g_adapter = self;
    if (arr && [arr isKindOfClass:[NSMutableArray class]] && cfgBool(kSort, YES)) {
        [(NSMutableArray *)arr sortUsingComparator:^NSComparisonResult(id a, id b){ return zs_priceSort(a, b); }];
    }
    return arr;
}

static void new_buildSections(id self, SEL _cmd, id list) {
    if (list && [list isKindOfClass:[NSMutableArray class]] && cfgBool(kSort, YES)) {
        [(NSMutableArray *)list sortUsingComparator:^NSComparisonResult(id a, id b){ return zs_priceSort(a, b); }];
    }
    if (orig_buildSections) ((void(*)(id,SEL,id))orig_buildSections)(self, _cmd, list);
}

static IMP orig_cellCount = NULL;
static NSInteger new_cellCount(id self, SEL _cmd, NSInteger section) {
    if (self) g_adapter = self;
    if (orig_cellCount) return ((NSInteger(*)(id,SEL,NSInteger))orig_cellCount)(self, _cmd, section);
    return 0;
}

static void zs_hookAll(void) {
    Class c = NSClassFromString(@"BMCSTaskMapAdapter");
    if (!c) return;
    if (!orig_dispatchOrderList) {
        Method m = class_getInstanceMethod(c, NSSelectorFromString(@"dispatchOrderList"));
        if (m) { orig_dispatchOrderList = method_getImplementation(m);
                 method_setImplementation(m, (IMP)new_dispatchOrderList); }
    }
    if (!orig_buildSections) {
        Method m = class_getInstanceMethod(c, NSSelectorFromString(@"buildDispatchWaybillSectionsWithWaybillList:"));
        if (m) { orig_buildSections = method_getImplementation(m);
                 method_setImplementation(m, (IMP)new_buildSections); }
    }
    if (!orig_cellCount) {
        Method m = class_getInstanceMethod(c, NSSelectorFromString(@"dispatchWaybillCellCountInSection:"));
        if (m) { orig_cellCount = method_getImplementation(m);
                 method_setImplementation(m, (IMP)new_cellCount); }
    }
}

// ============ 自动抢单定时器 ============
@interface ZSTimer : NSObject @end
@implementation ZSTimer
- (void)tick {
    zs_hookAll();
    if (!g_adapter || !cfgBool(kEnabled, YES)) return;
    NSInteger minP = cfgInt(kMinPrice, 8);
    double maxD = cfgDbl(kMaxDist, 5.0);
    NSArray *list = nil;
    @try { list = [g_adapter valueForKey:@"dispatchOrderList"]; } @catch (NSException *e) {}
    if (![list isKindOfClass:[NSArray class]]) return;
    for (id o in list) {
        NSString *key = [NSString stringWithFormat:@"%p", o];
        if ([tried containsObject:key]) continue;
        double p = zs_priceOf(o), d = zs_distanceOf(o);
        if (p >= minP && d <= maxD) {
            [tried addObject:key];
            zs_tryGrab(o);
        }
    }
}
@end

// ============ 当前订单 dump（验证排序用） ============
static NSString *zs_dumpOrders(void) {
    NSMutableString *s = [NSMutableString string];
    if (!g_adapter) { return @"暂无订单数据（请先进入抢单大厅）"; }
    NSArray *list = nil;
    @try { list = [g_adapter valueForKey:@"dispatchOrderList"]; } @catch (NSException *e) {}
    if (![list isKindOfClass:[NSArray class]]) return @"拿不到 dispatchOrderList";
    [s appendFormat:@"共 %lu 单（按显示顺序）:\n\n", (unsigned long)list.count];
    int i = 0;
    for (id o in list) {
        double p = zs_priceOf(o), d = zs_distanceOf(o);
        [s appendFormat:@"%d. 单价 %.2f 元  距离 %.2f km\n", ++i, p, d];
    }
    return s;
}

// ============ 展示页 ============
@interface ZSReportVC : UIViewController
@property (nonatomic, copy) NSString *text;
@end
@implementation ZSReportVC
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"当前订单";
    UITextView *tv = [[UITextView alloc] initWithFrame:self.view.bounds];
    tv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    tv.text = self.text;
    tv.font = [UIFont systemFontOfSize:14];
    tv.editable = NO;
    [self.view addSubview:tv];
}
@end

// ============ 设置面板 ============
@interface ZSConfigVC : UITableViewController @end
@implementation ZSConfigVC {
    UISwitch *_swEnabled, *_swSort;
    UITextField *_tfPrice, *_tfDist;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"抢单助手设置";
    self.navigationItem.leftBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"查看订单" style:UIBarButtonItemStylePlain
                                        target:self action:@selector(showOrders)];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemSave
                                                      target:self action:@selector(save)];
}

- (void)showOrders {
    ZSReportVC *r = [ZSReportVC new];
    r.text = zs_dumpOrders();
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:r];
    [self presentViewController:nav animated:YES completion:nil];
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return 4; }

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    static NSString *rid = @"c";
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:rid];
    if (!c) {
        c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:rid];
        c.selectionStyle = UITableViewCellSelectionStyleNone;
    }
    c.accessoryView = nil; c.textLabel.text = nil; c.detailTextLabel.text = nil;
    switch (ip.row) {
        case 0:
            c.textLabel.text = @"按单价从高到低排序";
            if (!_swSort) { _swSort = [UISwitch new]; _swSort.on = cfgBool(kSort, YES); }
            c.accessoryView = _swSort; break;
        case 1:
            c.textLabel.text = @"开启自动抢单";
            if (!_swEnabled) { _swEnabled = [UISwitch new]; _swEnabled.on = cfgBool(kEnabled, YES); }
            c.accessoryView = _swEnabled; break;
        case 2:
            c.textLabel.text = @"最低单价（元）";
            if (!_tfPrice) {
                _tfPrice = [[UITextField alloc] initWithFrame:CGRectMake(0,0,120,30)];
                _tfPrice.borderStyle = UITextBorderStyleRoundedRect;
                _tfPrice.keyboardType = UIKeyboardTypeDecimalPad;
                _tfPrice.textAlignment = NSTextAlignmentRight;
                _tfPrice.text = [NSString stringWithFormat:@"%ld", (long)cfgInt(kMinPrice, 8)];
            }
            c.accessoryView = _tfPrice; break;
        case 3:
            c.textLabel.text = @"最远距离（公里）";
            if (!_tfDist) {
                _tfDist = [[UITextField alloc] initWithFrame:CGRectMake(0,0,120,30)];
                _tfDist.borderStyle = UITextBorderStyleRoundedRect;
                _tfDist.keyboardType = UIKeyboardTypeDecimalPad;
                _tfDist.textAlignment = NSTextAlignmentRight;
                _tfDist.text = [NSString stringWithFormat:@"%.1f", cfgDbl(kMaxDist, 5.0)];
            }
            c.accessoryView = _tfDist; break;
        default: break;
    }
    return c;
}

- (void)save {
    [UD() setBool:_swSort.on    forKey:kSort];
    [UD() setBool:_swEnabled.on forKey:kEnabled];
    [UD() setInteger:[[_tfPrice text] integerValue] forKey:kMinPrice];
    [UD() setDouble:[[_tfDist text] doubleValue]     forKey:kMaxDist];
    [UD() synchronize];
    [self dismissViewControllerAnimated:YES completion:nil];
}
@end

// ============ 悬浮按钮 ============
@interface ZSPassthroughView : UIView @end
@implementation ZSPassthroughView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == self) return nil;   // 空白区域穿透，不挡 App
    return hit;
}
@end

@interface ZSOverlay : NSObject @end
static UIWindow *g_win = nil;

@implementation ZSOverlay
+ (UIWindow *)appWindow {
    for (UIWindow *w in [UIApplication sharedApplication].windows) {
        if (w != g_win && !w.hidden && w.windowLevel == UIWindowLevelNormal) {
            return w;
        }
    }
    return [UIApplication sharedApplication].keyWindow;
}

+ (UIViewController *)topVC {
    @try {
        UIWindow *win = [self appWindow];
        UIViewController *top = win.rootViewController;
        while (top.presentedViewController) top = top.presentedViewController;
        if ([top isKindOfClass:[UINavigationController class]]) top = [(UINavigationController *)top visibleViewController];
        if ([top isKindOfClass:[UITabBarController class]]) top = [(UITabBarController *)top selectedViewController];
        return top;
    } @catch (NSException *e) { return nil; }
}

+ (void)install {
    dispatch_async(dispatch_get_main_queue(), ^{
        CGRect sb = [UIScreen mainScreen].bounds;
        CGRect btnFrame = CGRectMake(sb.size.width - 58, 140, 46, 46);
        g_win = [[UIWindow alloc] initWithFrame:btnFrame];
        g_win.windowLevel = UIWindowLevelAlert + 100;
        g_win.backgroundColor = [UIColor clearColor];
        g_win.rootViewController = [[UIViewController alloc] init];
        g_win.rootViewController.view.backgroundColor = [UIColor clearColor];
        g_win.hidden = NO;

        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.frame = g_win.bounds;
        b.layer.cornerRadius = 23;
        b.backgroundColor = [UIColor colorWithRed:1.0 green:0.72 blue:0.0 alpha:0.92];
        [b setTitle:@"⚙" forState:UIControlStateNormal];
        [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont systemFontOfSize:22];
        [b addTarget:self action:@selector(open) forControlEvents:UIControlEventTouchUpInside];
        [g_win.rootViewController.view addSubview:b];
    });
}

+ (void)open {
    UIViewController *top = [self topVC];
    if (!top) return;
    ZSConfigVC *vc = [[ZSConfigVC alloc] initWithStyle:UITableViewStyleGrouped];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    [top presentViewController:nav animated:YES completion:nil];
}
@end

// ============ 入口 ============
__attribute__((constructor))
static void zs_init(void) {
    @autoreleasepool {
        tried = [NSMutableSet set];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            zs_hookAll();
            [ZSOverlay install];
        });
        static ZSTimer *timer = nil;
        timer = [ZSTimer new];
        [NSTimer scheduledTimerWithTimeInterval:0.8 target:timer
                                       selector:@selector(tick) userInfo:nil repeats:YES];
    }
}
