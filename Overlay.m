#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <math.h>
#import "samel.h"

#define BTN      58.0
#define MARGIN   14.0
#define TOPINSET 54.0

static UIWindow *gWin;
static UIView   *gBtn;
static UIView   *gDot;
static UILabel  *gLbl;
static CAShapeLayer *gRing;
static bool gBuilt = false, gLocked = false;

@interface SamelRoot : UIView @end
@implementation SamelRoot
- (UIView *)hitTest:(CGPoint)p withEvent:(UIEvent *)e {
    UIView *v = [super hitTest:p withEvent:e];
    return (v == self) ? nil : v;
}
@end

static UIWindowScene *activeScene(void) {
    for (UIScene *s in [UIApplication sharedApplication].connectedScenes)
        if ([s isKindOfClass:[UIWindowScene class]] &&
            s.activationState == UISceneActivationStateForegroundActive)
            return (UIWindowScene *)s;
    return nil;
}

static CGPoint corner(int i) {
    CGRect b = gWin.bounds;
    CGFloat x = (i % 2 == 0) ? MARGIN + BTN / 2 : CGRectGetMaxX(b) - MARGIN - BTN / 2;
    CGFloat y = (i < 2) ? TOPINSET + BTN / 2 : CGRectGetMaxY(b) - MARGIN - BTN / 2;
    return CGPointMake(x, y);
}

static void paint(void) {
    BOOL on = samel_aim_on();
    BOOL always = (samel_mode() == 1);
    UIColor *c = always ? UIColor.systemOrangeColor : UIColor.systemRedColor;
    gRing.strokeColor = (on ? c : UIColor.whiteColor).CGColor;
    gRing.lineWidth = on ? 3.0 : 2.0;
    gDot.backgroundColor = on ? c : UIColor.whiteColor;
    gLbl.text = always ? @"ALL" : @"ADS";
    gLbl.textColor = on ? c : UIColor.whiteColor;
    gBtn.layer.borderColor = (gLocked ? UIColor.systemYellowColor
                                      : [UIColor colorWithWhite:1 alpha:0.85]).CGColor;
    gBtn.alpha = on ? 1.0 : 0.85;
}

static void snapToNearest(void) {
    CGPoint c = gBtn.center;
    int best = 0;
    CGFloat bd = CGFLOAT_MAX;
    for (int i = 0; i < 4; i++) {
        CGPoint p = corner(i);
        CGFloat d = hypot(p.x - c.x, p.y - c.y);
        if (d < bd) { bd = d; best = i; }
    }
    [UIView animateWithDuration:0.22 delay:0 usingSpringWithDamping:0.8
         initialSpringVelocity:0.4 options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ gBtn.center = corner(best); }
                     completion:^(BOOL f) {
        [[NSUserDefaults standardUserDefaults] setObject:NSStringFromCGPoint(gBtn.center)
                                                  forKey:@"samel.pos"];
    }];
}

@interface SamelTarget : NSObject
@end

@implementation SamelTarget
- (void)pan:(UIPanGestureRecognizer *)g {
    if (gLocked) return;
    CGPoint d = [g translationInView:gBtn.superview];
    gBtn.center = CGPointMake(gBtn.center.x + d.x, gBtn.center.y + d.y);
    [g setTranslation:CGPointZero inView:gBtn.superview];
    if (g.state == UIGestureRecognizerStateEnded) snapToNearest();
}
- (void)tap:(UITapGestureRecognizer *)g {
    (void)g;
    samel_set_aim(!samel_aim_on());
    paint();
}
- (void)dbl:(UITapGestureRecognizer *)g {
    (void)g;
    samel_cycle_mode();
    paint();
}
- (void)hold:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    gLocked = !gLocked;
    paint();
    UIImpactFeedbackGenerator *h =
        [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [h impactOccurred];
}
- (void)rotate:(NSNotification *)n {
    (void)n;
    UIWindowScene *sc = activeScene();
    if (!sc) return;
    gWin.frame = sc.coordinateSpace.bounds;
    snapToNearest();
}
@end

static SamelTarget *gT;

void samel_overlay_start(void) {
    if (gBuilt) return;
    UIWindowScene *sc = activeScene();
    if (!sc) return;
    gT = [SamelTarget new];

    gWin = [[UIWindow alloc] initWithWindowScene:sc];
    gWin.frame = sc.coordinateSpace.bounds;
    gWin.backgroundColor = UIColor.clearColor;
    gWin.windowLevel = UIWindowLevelAlert + 1;

    SamelRoot *root = [[SamelRoot alloc] initWithFrame:gWin.bounds];
    root.backgroundColor = UIColor.clearColor;
    root.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    gWin.rootViewController = [UIViewController new];
    gWin.rootViewController.view = root;
    gWin.hidden = NO;

    gBtn = [[UIView alloc] initWithFrame:CGRectMake(0, 0, BTN, BTN)];
    gBtn.layer.cornerRadius = BTN / 2;
    gBtn.layer.borderWidth = 2;
    gBtn.backgroundColor = [UIColor colorWithWhite:0 alpha:0.22];
    gBtn.userInteractionEnabled = YES;

    gRing = [CAShapeLayer layer];
    gRing.frame = gBtn.bounds;
    gRing.fillColor = UIColor.clearColor.CGColor;
    gRing.strokeColor = UIColor.whiteColor.CGColor;
    gRing.lineWidth = 2;
    gRing.path = [UIBezierPath bezierPathWithOvalInRect:CGRectInset(gBtn.bounds, 7, 7)].CGPath;
    [gBtn.layer addSublayer:gRing];

    gDot = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 6, 6)];
    gDot.center = CGPointMake(BTN / 2, BTN / 2);
    gDot.layer.cornerRadius = 3;
    gDot.backgroundColor = UIColor.whiteColor;
    gDot.userInteractionEnabled = NO;
    [gBtn addSubview:gDot];

    gLbl = [[UILabel alloc] initWithFrame:CGRectMake(0, BTN - 15, BTN, 9)];
    gLbl.textAlignment = NSTextAlignmentCenter;
    gLbl.font = [UIFont systemFontOfSize:7 weight:UIFontWeightBold];
    gLbl.userInteractionEnabled = NO;
    [gBtn addSubview:gLbl];

    NSString *saved = [[NSUserDefaults standardUserDefaults] objectForKey:@"samel.pos"];
    gBtn.center = saved ? CGPointFromString(saved) : corner(1);

    UIPanGestureRecognizer *pan =
        [[UIPanGestureRecognizer alloc] initWithTarget:gT action:@selector(pan:)];
    UITapGestureRecognizer *tap =
        [[UITapGestureRecognizer alloc] initWithTarget:gT action:@selector(tap:)];
    UITapGestureRecognizer *dbl =
        [[UITapGestureRecognizer alloc] initWithTarget:gT action:@selector(dbl:)];
    dbl.numberOfTapsRequired = 2;
    [tap requireGestureRecognizerToFail:dbl];
    UILongPressGestureRecognizer *hold =
        [[UILongPressGestureRecognizer alloc] initWithTarget:gT action:@selector(hold:)];
    hold.minimumPressDuration = 0.5;

    [gBtn addGestureRecognizer:pan];
    [gBtn addGestureRecognizer:tap];
    [gBtn addGestureRecognizer:dbl];
    [gBtn addGestureRecognizer:hold];

    [root addSubview:gBtn];
    gBuilt = true;
    paint();

    [[NSNotificationCenter defaultCenter] addObserver:gT
                                             selector:@selector(rotate:)
                                                 name:UIDeviceOrientationDidChangeNotification
                                               object:nil];
}
