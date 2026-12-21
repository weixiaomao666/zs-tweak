// ============================================================
//  MeituanZSTweak.m  —  美团众包抢单助手（TrollFools 注入版 · 小白版）
// ============================================================
//  无 substrate 依赖，纯 Objective-C runtime。
//  注入后 App 右上角出现“⚙”悬浮按钮：
//    - 点一下：打开设置面板（排序 / 自动抢单 / 最低单价 / 最远距离）
//    - 面板里点“扫描类名”：把美团众包真实类名显示出来并自动复制，
//      截图发我，我帮你把下面的占位符换成真实值。
//
//  编译：./build.sh  （或 GitHub Actions，见 .github/workflows/build.yml）

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>

// ============ 占位符号（拿到真实值后替换这里） ============
#define CLS_ORDER_VC   @"MTOrderListViewController"  // 抢单大厅 VC 类名
#define SEL_ORDERS     @"orders"                     // 返回订单数组的方法名
#define SEL_PRICE      @"price"                      // 单价属性名
#define SEL_DIST       @"distance"                   // 距离属性名

// ============ 配置键 ============
#define kEnabled  @"zs_enabled"
#define kSort     @"zs_sort"
#define kMinPrice @"zs_min_price"
#define kMaxDist  @"zs_max_dist"

// ============ 配置读写 ============
static NSUserDefaults *UD(void) { return [NSUserDefaults standardUserDefaults]; }
static BOOL cfgBool(NSString *k, BOOL d) { id v=[UD() objectForKey:k]; return v?[v boolValue]:d; }
static NSInteger cfgInt(NSString *k, NSInteger d) { id v=[UD() objectForKey:k]; return v?[v integerValue]:d; }
static double cfgDbl(NSString *k, double d) { id v=[UD() objectForKey:k]; return v?[v doubleValue]:d; }

// ============ 工具 ============
static double numVal(id obj, NSString *key) {
    if (!obj || !key) return 0;
    @try {
        SEL sel = NSSelectorFromString(key);
        if ([obj respondsToSelector:sel]) {
            id v = [obj valueForKey:key];
            if (v) return [v doubleValue];
        }
    } @catch (NSException *e) {}
    return 0;
}

// ============ 全局状态 ============
static Class g_vcClass = NULL;
static IMP   orig_orders = NULL;
static id    g_orderVC = nil;
static NSMutableSet *tried = nil;

// ============ 排序：单价从高到低 ============
static NSArray *sortedOrders(NSArray *orig) {
    if (!orig) return nil;
    if (!cfgBool(kSort, YES)) return orig;
    return [orig sortedArrayUsingComparator:^NSComparisonResult(id a, id b) {
        double pa = numVal(a, SEL_PRICE);
        double pb = numVal(b, SEL_PRICE);
        if (pa > pb) return NSOrderedAscending;
        if (pa < pb) return NSOrderedDescending;
        return NSOrderedSame;
    }];
}

// ============ 抢单触发（多候选 selector） ============
static void tryGrabOnOrder(id order) {
    NSArray *sels = @[@"grab", @"grabOrder", @"grabOrder:", @"receiveOrder:",
                      @"acceptOrder:", @"rushOrder:", @"takeOrder:", @"grab:"];
    for (NSString *s in sels) {
        SEL sel = NSSelectorFromString(s);
        if ([order respondsToSelector:sel]) {
            if ([s hasSuffix:@":"]) ((void(*)(id,SEL,id))objc_msgSend)(order, sel, nil);
            else                    ((void(*)(id,SEL))objc_msgSend)(order, sel);
            return;
        }
    }
}
static void tryGrabOnVC(id vc, id order) {
    NSArray *sels = @[@"grabOrder:", @"receiveOrder:", @"acceptOrder:",
                      @"grab:", @"rushOrder:", @"takeOrder:"];
    for (NSString *s in sels) {
        SEL sel = NSSelectorFromString(s);
        if ([vc respondsToSelector:sel]) {
            ((void(*)(id,SEL,id))objc_msgSend)(vc, sel, order);
            return;
        }
    }
}

// ============ 自动抢单扫描 ============
static void autoGrabScan(void) {
    if (!g_orderVC || !cfgBool(kEnabled, YES) || !orig_orders) return;
    id orders = ((id(*)(id,SEL))orig_orders)(g_orderVC, NSSelectorFromString(SEL_ORDERS));
    if (![orders isKindOfClass:[NSArray class]]) return;
    NSInteger minP = cfgInt(kMinPrice, 8);
    double maxD = cfgDbl(kMaxDist, 5.0);
    for (id o in orders) {
        NSString *key = [NSString stringWithFormat:@"%p", o];
        if ([tried containsObject:key]) continue;
        double price = numVal(o, SEL_PRICE);
        double dist  = numVal(o, SEL_DIST);
        if (price >= minP && dist <= maxD) {
            [tried addObject:key];
            tryGrabOnOrder(o);
            tryGrabOnVC(g_orderVC, o);
        }
    }
}

// ============ 定时器 ============
@interface ZSTimer : NSObject @end
@implementation ZSTimer
- (void)tick { autoGrabScan(); }
@end

// ============ orders getter 新实现 ============
static id new_orders(id self, SEL _cmd) {
    id orig = orig_orders ? ((id(*)(id,SEL))orig_orders)(self, _cmd) : nil;
    if (self) g_orderVC = self;
    return sortedOrders(orig);
}

// ============ 安装 Hook ============
static void hookAll(void) {
    if (!g_vcClass) g_vcClass = NSClassFromString(CLS_ORDER_VC);
    if (g_vcClass && !orig_orders) {
        Method m = class_getInstanceMethod(g_vcClass, NSSelectorFromString(SEL_ORDERS));
        if (m) {
            orig_orders = method_getImplementation(m);
            method_setImplementation(m, (IMP)new_orders);
        }
    }
}

// ============ 类名扫描（小白找符号用） ============
static BOOL zs_relevant(NSString *s) {
    NSString *l = [s lowercaseString];
    NSArray *kw = @[@"order",@"task",@"grab",@"hall",@"list",@"price",@"distance",
                    @"waybill",@"deliver",@"take",@"receive",@"accept",@"dispatch",
                    @"bill",@"package",@"rush",@"fee",@"item",@"cell",@"data",@"model",
                    @"source",@"load",@"refresh",@"info",@"viewmodel",@"vo",@"amount",
                    @"money",@"reward",@"km",@"pickup",@"dropoff",@"address",@"rob"];
    for (NSString *k in kw) if ([l containsString:k]) return YES;
    return NO;
}

static NSString *dumpMethods(Class cls) {
    NSMutableString *s = [NSMutableString string];
    unsigned int n = 0;
    Method *ms = class_copyMethodList(cls, &n);
    int cnt = 0;
    for (unsigned int i = 0; i < n && cnt < 80; i++) {
        NSString *sel = NSStringFromSelector(method_getName(ms[i]));
        if (zs_relevant(sel)) { [s appendFormat:@"  %@\n", sel]; cnt++; }
    }
    free(ms);
    return s.length ? s : @"  (无相关)\n";
}

static NSString *dumpProps(Class cls) {
    NSMutableString *s = [NSMutableString string];
    unsigned int n = 0;
    objc_property_t *ps = class_copyPropertyList(cls, &n);
    int cnt = 0;
    for (unsigned int i = 0; i < n && cnt < 80; i++) {
        NSString *name = [NSString stringWithUTF8String:property_getName(ps[i])];
        if (zs_relevant(name)) { [s appendFormat:@"  %@ : %s\n", name, property_getAttributes(ps[i])]; cnt++; }
    }
    free(ps);
    return s.length ? s : @"  (无相关)\n";
}

static NSString *dumpIvars(Class cls) {
    NSMutableString *s = [NSMutableString string];
    unsigned int n = 0;
    Ivar *iv = class_copyIvarList(cls, &n);
    int cnt = 0;
    for (unsigned int i = 0; i < n && cnt < 80; i++) {
        NSString *name = [NSString stringWithUTF8String:ivar_getName(iv[i])];
        if (zs_relevant(name)) { [s appendFormat:@"  %s %s\n", ivar_getTypeEncoding(iv[i]), ivar_getName(iv[i])]; cnt++; }
    }
    free(iv);
    return s.length ? s : @"  (无相关)\n";
}

static UIViewController *drillDown(UIViewController *v) {
    while (v) {
        if ([v isKindOfClass:[UINavigationController class]]) {
            v = [(UINavigationController *)v visibleViewController];
        } else if ([v isKindOfClass:[UITabBarController class]]) {
            v = [(UITabBarController *)v selectedViewController];
        } else {
            break;
        }
    }
    return v;
}

static void collectListViews(UIView *v, NSMutableArray *out) {
    if (!v || out.count > 30) return;
    if ([v isKindOfClass:[UITableView class]] || [v isKindOfClass:[UICollectionView class]]) [out addObject:v];
    for (UIView *sub in v.subviews) collectListViews(sub, out);
}

static void dumpSubviews(UIView *v, NSMutableString *out, int depth) {
    if (!v || depth > 5) return;
    [out appendFormat:@"  [%d] %@", depth, NSStringFromClass([v class])];
    if ([v isKindOfClass:[UILabel class]]) [out appendFormat:@"  text=\"%@\"", [(UILabel *)v text]];
    else if ([v isKindOfClass:[UIButton class]]) [out appendFormat:@"  title=\"%@\"", [[(UIButton *)v titleLabel] text]];
    [out appendString:@"\n"];
    for (UIView *sub in v.subviews) dumpSubviews(sub, out, depth + 1);
}

static NSString *scanReport(UIViewController *hallVC) {
    NSMutableString *out = [NSMutableString string];
    hallVC = drillDown(hallVC);
    if (!hallVC) {
        [out appendString:@"!! 没找到抢单大厅 VC。\n请先【进入抢单大厅页面】，再点 ⚙ → 扫描类名。\n"];
        return out;
    }
    [out appendFormat:@"==== 抢单大厅 VC ====\n%@  (父类: %@)\n",
        NSStringFromClass([hallVC class]), NSStringFromClass([hallVC superclass])];
    [out appendString:@"\n--- 相关方法 ---\n"];
    [out appendString:dumpMethods([hallVC class])];
    [out appendString:@"\n--- 相关属性 ---\n"];
    [out appendString:dumpProps([hallVC class])];
    [out appendString:@"\n--- 相关成员变量 ---\n"];
    [out appendString:dumpIvars([hallVC class])];

    NSMutableArray *lists = [NSMutableArray array];
    collectListViews(hallVC.view, lists);
    [out appendFormat:@"\n==== 列表视图 %lu 个 ====\n", (unsigned long)lists.count];
    for (UIView *lv in lists) {
        [out appendFormat:@"\n>>> %@\n", NSStringFromClass([lv class])];
        id ds = nil;
        @try { ds = [lv valueForKey:@"dataSource"]; } @catch (NSException *e) {}
        if (ds) {
            [out appendFormat:@"dataSource 类: %@\n", NSStringFromClass([ds class])];
            [out appendString:dumpMethods([ds class])];
        }
        if ([lv isKindOfClass:[UITableView class]]) {
            UITableView *tv = (UITableView *)lv;
            [out appendFormat:@"第0组行数: %ld\n", (long)[tv numberOfRowsInSection:0]];
            UITableViewCell *cell = [tv cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0]];
            if (cell) {
                [out appendFormat:@"cell 类: %@\n", NSStringFromClass([cell class])];
                [out appendString:@"cell 结构(类+文字):\n"];
                dumpSubviews(cell.contentView, out, 0);
            }
            break;
        }
    }
    return out;
}

// ============ 扫描结果展示页 ============
@interface ZSReportVC : UIViewController
@property (nonatomic, copy) NSString *text;
@end
@implementation ZSReportVC
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"扫描结果（已自动复制）";
    UITextView *tv = [[UITextView alloc] initWithFrame:self.view.bounds];
    tv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    tv.text = self.text;
    tv.font = [UIFont systemFontOfSize:12];
    tv.editable = NO;
    [self.view addSubview:tv];
    [UIPasteboard generalPasteboard].string = self.text;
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
        [[UIBarButtonItem alloc] initWithTitle:@"扫描类名" style:UIBarButtonItemStylePlain
                                        target:self action:@selector(scan)];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemSave
                                                      target:self action:@selector(save)];
}

- (void)scan {
    UIViewController *hall = self.navigationController.presentingViewController;
    ZSReportVC *r = [ZSReportVC new];
    r.text = scanReport(hall);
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
            c.textLabel.text = @"开启自动抢单";
            if (!_swEnabled) { _swEnabled = [UISwitch new]; _swEnabled.on = cfgBool(kEnabled, YES); }
            c.accessoryView = _swEnabled; break;
        case 1:
            c.textLabel.text = @"按单价从高到低排序";
            if (!_swSort) { _swSort = [UISwitch new]; _swSort.on = cfgBool(kSort, YES); }
            c.accessoryView = _swSort; break;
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
    [UD() setBool:_swEnabled.on forKey:kEnabled];
    [UD() setBool:_swSort.on forKey:kSort];
    [UD() setInteger:[[_tfPrice text] integerValue] forKey:kMinPrice];
    [UD() setDouble:[[_tfDist text] doubleValue] forKey:kMaxDist];
    [UD() synchronize];
    [self dismissViewControllerAnimated:YES completion:nil];
}
@end

// ============ 悬浮按钮 ============
@interface ZSOverlay : NSObject @end
static UIWindow *g_win = nil;

@implementation ZSOverlay
+ (UIViewController *)topVC {
    @try {
        UIViewController *top = [UIApplication sharedApplication].keyWindow.rootViewController;
        while (top.presentedViewController) top = top.presentedViewController;
        if ([top isKindOfClass:[UINavigationController class]]) top = [(UINavigationController *)top visibleViewController];
        return top;
    } @catch (NSException *e) { return nil; }
}

+ (void)install {
    dispatch_async(dispatch_get_main_queue(), ^{
        CGRect sb = [UIScreen mainScreen].bounds;
        g_win = [[UIWindow alloc] initWithFrame:sb];
        g_win.windowLevel = UIWindowLevelAlert + 100;
        g_win.backgroundColor = [UIColor clearColor];
        g_win.rootViewController = [[UIViewController alloc] init];
        g_win.rootViewController.view.backgroundColor = [UIColor clearColor];
        g_win.hidden = NO;

        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.frame = CGRectMake(sb.size.width - 58, 140, 46, 46);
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
            hookAll();
            [ZSOverlay install];
        });
        static ZSTimer *timer = nil;
        timer = [ZSTimer new];
        [NSTimer scheduledTimerWithTimeInterval:0.5 target:timer
                                       selector:@selector(tick) userInfo:nil repeats:YES];
    }
}
