#import <UIKit/UIKit.h>
#import <BackgroundTasks/BackgroundTasks.h>
#import "relay.h"
#include <string.h>
#include <math.h>

@interface BridgeController : UIViewController
@property(nonatomic,strong) UILabel *stateLabel, *detailLabel, *statsLabel, *clockLabel;
@property(nonatomic,strong) UISegmentedControl *durationControl, *portControl;
@property(nonatomic,strong) UIButton *testButton, *foregroundButton, *stopButton;
@property(nonatomic,strong) NSTimer *timer;
@property(nonatomic,strong) BGContinuedProcessingTask *backgroundTask;
@property(nonatomic,copy) NSString *taskID, *notice;
@property(nonatomic,strong) NSDate *startedAt, *backgroundStartedAt, *taskRequestedAt;
@property(nonatomic) NSTimeInterval duration;
@property(nonatomic) BOOL session;
@property(nonatomic) uint64_t baseTCP, baseSent, baseReceived;
@property(nonatomic) NSUInteger port;
@end

@implementation BridgeController
- (UILabel *)label:(NSString *)text size:(CGFloat)size weight:(UIFontWeight)weight color:(UIColor *)color {
    UILabel *label=[UILabel new];
    label.text=text;
    label.font=[UIFont systemFontOfSize:size weight:weight];
    label.textColor=color;
    label.numberOfLines=0;
    label.adjustsFontForContentSizeCategory=YES;
    return label;
}

- (UIButton *)button:(NSString *)title color:(UIColor *)color action:(SEL)action {
    UIButtonConfiguration *conf=[UIButtonConfiguration filledButtonConfiguration];
    conf.title=title;
    conf.baseBackgroundColor=color;
    conf.baseForegroundColor=UIColor.whiteColor;
    conf.cornerStyle=UIButtonConfigurationCornerStyleLarge;
    conf.contentInsets=NSDirectionalEdgeInsetsMake(15,12,15,12);
    UIButton *b=[UIButton buttonWithConfiguration:conf primaryAction:nil];
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor=UIColor.systemBackgroundColor;
    UIScrollView *scroll=[UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints=NO;
    [self.view addSubview:scroll];
    UIStackView *stack=[UIStackView new];
    stack.axis=UILayoutConstraintAxisVertical;
    stack.spacing=13;
    stack.translatesAutoresizingMaskIntoConstraints=NO;
    [scroll addSubview:stack];
    UILayoutGuide *safe=self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:24],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-24],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:22],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-22],
        [stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-44]
    ]];
    [stack addArrangedSubview:[self label:@"USB Gaming Bridge" size:29 weight:UIFontWeightBold color:UIColor.labelColor]];
    [stack addArrangedSubview:[self label:@"iPhone → Windows • v0.2" size:14 weight:UIFontWeightMedium color:UIColor.secondaryLabelColor]];
    self.stateLabel=[self label:@"Stopped" size:25 weight:UIFontWeightSemibold color:UIColor.secondaryLabelColor];
    self.detailLabel=[self label:@"Connect the USB cable. Stop a-Shell and any other proxy first." size:15 weight:UIFontWeightRegular color:UIColor.secondaryLabelColor];
    self.clockLabel=[self label:@"00:00" size:38 weight:UIFontWeightMedium color:UIColor.labelColor];
    self.clockLabel.font=[UIFont monospacedDigitSystemFontOfSize:38 weight:UIFontWeightMedium];
    self.statsLabel=[self label:@"" size:15 weight:UIFontWeightRegular color:UIColor.labelColor];
    UIView *panel=[UIView new];
    panel.backgroundColor=UIColor.secondarySystemBackgroundColor;
    panel.layer.cornerRadius=16;
    UIStackView *panelStack=[[UIStackView alloc] initWithArrangedSubviews:@[self.stateLabel,self.clockLabel,self.detailLabel,self.statsLabel]];
    panelStack.axis=UILayoutConstraintAxisVertical;
    panelStack.spacing=8;
    panelStack.translatesAutoresizingMaskIntoConstraints=NO;
    [panel addSubview:panelStack];
    [NSLayoutConstraint activateConstraints:@[
        [panelStack.topAnchor constraintEqualToAnchor:panel.topAnchor constant:16],
        [panelStack.bottomAnchor constraintEqualToAnchor:panel.bottomAnchor constant:-16],
        [panelStack.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor constant:16],
        [panelStack.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor constant:-16]
    ]];
    [stack addArrangedSubview:panel];
    [stack addArrangedSubview:[self label:@"Background test duration" size:15 weight:UIFontWeightSemibold color:UIColor.labelColor]];
    self.durationControl=[[UISegmentedControl alloc] initWithItems:@[@"15 min",@"1 hr",@"4 hr",@"8 hr"]];
    self.durationControl.selectedSegmentIndex=3;
    [stack addArrangedSubview:self.durationControl];
    [stack addArrangedSubview:[self label:@"USB port" size:15 weight:UIFontWeightSemibold color:UIColor.labelColor]];
    self.portControl=[[UISegmentedControl alloc] initWithItems:@[@"1082 (default)",@"1083"]];
    self.portControl.selectedSegmentIndex=0;
    [stack addArrangedSubview:self.portControl];
    self.testButton=[self button:@"Start with background test" color:UIColor.systemBlueColor action:@selector(startTest)];
    self.foregroundButton=[self button:@"Start until stopped" color:UIColor.systemIndigoColor action:@selector(startForeground)];
    self.stopButton=[self button:@"Stop session" color:UIColor.systemRedColor action:@selector(stopPressed)];
    [stack addArrangedSubview:self.testButton];
    [stack addArrangedSubview:self.foregroundButton];
    [stack addArrangedSubview:self.stopButton];
    [stack addArrangedSubview:[self label:@"The relay has no automatic stop timer. Background testing is finite and iOS can end it early. Wait for the system task to become active before locking the phone. You can renew the background request manually when you return." size:13 weight:UIFontWeightRegular color:UIColor.secondaryLabelColor]];
    [stack addArrangedSubview:[self label:@"No VPN profile is installed. Only the phone's loopback port is opened." size:13 weight:UIFontWeightRegular color:UIColor.secondaryLabelColor]];
    self.notice=self.detailLabel.text;
    self.timer=[NSTimer timerWithTimeInterval:1 target:self selector:@selector(tick) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:self.timer forMode:NSRunLoopCommonModes];
    [self tick];
}
- (void)startTest {
    if(!self.session) {
        [self startRelay];
        if(!self.session) return;
    }
    [self requestBackground];
}
- (void)startForeground { [self startRelay]; }
- (void)startRelay {
    if(self.session) return;
    self.port=self.portControl.selectedSegmentIndex==1?1083:1082;
    int error=bridge_start((uint16_t)self.port);
    if(error) {
        self.notice=[NSString stringWithFormat:@"Could not open port %lu: %s. Close other proxies or select the matching alternate port.",(unsigned long)self.port,strerror(error)];
        [self tick];
        return;
    }
    self.session=YES;
    self.startedAt=[NSDate date];
    self.baseTCP=bridge_tcp_bytes();
    self.baseSent=bridge_udp_sent();
    self.baseReceived=bridge_udp_received();
    UIApplication.sharedApplication.idleTimerDisabled=YES;
    self.notice=@"Relay has no stop timer. Keep the app visible, or request experimental background time.";
    [self tick];
}
- (void)requestBackground {
    if(!self.session || self.taskID || self.backgroundTask) return;
    const NSTimeInterval durations[]={900,3600,14400,28800};
    NSInteger index=self.durationControl.selectedSegmentIndex;
    self.duration=durations[index>=0 && index<4?index:3];
    NSString *bundle=NSBundle.mainBundle.bundleIdentifier;
    NSString *prefix=[bundle stringByAppendingString:@".session."];
    NSString *wildcard=[prefix stringByAppendingString:@"*"];
    NSArray *permitted=[NSBundle.mainBundle objectForInfoDictionaryKey:@"BGTaskSchedulerPermittedIdentifiers"];
    if(!bundle || ![permitted containsObject:wildcard]) {
        self.notice=@"Background unavailable: signing changed the bundle ID or task identifier. Foreground relay is still active.";
        [self tick];
        return;
    }
    NSString *identifier=[prefix stringByAppendingString:NSUUID.UUID.UUIDString];
    self.taskID=identifier;
    self.taskRequestedAt=[NSDate date];
    self.notice=@"Background request pending. Do not lock the phone yet.";
    __weak typeof(self) weakSelf=self;
    BOOL registered=[[BGTaskScheduler sharedScheduler] registerForTaskWithIdentifier:identifier usingQueue:dispatch_get_main_queue() launchHandler:^(BGTask *task) {
        BridgeController *owner=weakSelf;
        if(!owner || !owner.session || ![owner.taskID isEqualToString:identifier] ||
           ![task isKindOfClass:BGContinuedProcessingTask.class]) {
            [task setTaskCompletedWithSuccess:NO];
            return;
        }
        BGContinuedProcessingTask *continued=(BGContinuedProcessingTask *)task;
        owner.backgroundTask=continued;
        owner.backgroundStartedAt=[NSDate date];
        owner.taskRequestedAt=nil;
        continued.progress.totalUnitCount=(int64_t)owner.duration;
        continued.expirationHandler=^{
            dispatch_async(dispatch_get_main_queue(),^{
                BridgeController *strongSelf=weakSelf;
                if([strongSelf.taskID isEqualToString:identifier])
                    [strongSelf endBackground:NO message:@"iOS ended background time. Relay has no timer, but keep the app open or request background time again."];
            });
        };
        owner.notice=@"System task active. Lock the screen to test. iOS can suspend the relay even before the requested time is over.";
        [owner tick];
    }];
    if(!registered) {
        self.taskID=nil;
        self.taskRequestedAt=nil;
        self.notice=@"iOS refused background registration. Keep the app open; relay is still running.";
    } else {
        BGContinuedProcessingTaskRequest *request=[[BGContinuedProcessingTaskRequest alloc]
            initWithIdentifier:identifier title:@"USB relay session" subtitle:@"Forwarding TCP and UDP for your selected test period"];
        request.strategy=BGContinuedProcessingTaskRequestSubmissionStrategyFail;
        NSError *submitError=nil;
        if(![[BGTaskScheduler sharedScheduler] submitTaskRequest:request error:&submitError]) {
            self.taskID=nil;
            self.taskRequestedAt=nil;
            self.notice=[NSString stringWithFormat:@"Background denied (%@). Relay is foreground only.",submitError.localizedDescription ?: @"unknown error"];
        }
    }
    [self tick];
}
- (void)stopPressed { [self finish:NO message:@"Stopped by you."]; }
- (void)endBackground:(BOOL)success message:(NSString *)message {
    BGContinuedProcessingTask *task=self.backgroundTask;
    NSString *identifier=self.taskID;
    self.backgroundTask=nil;
    self.taskID=nil;
    self.backgroundStartedAt=nil;
    self.taskRequestedAt=nil;
    if(task) {
        task.expirationHandler=nil;
        if(success) task.progress.completedUnitCount=task.progress.totalUnitCount;
        [task setTaskCompletedWithSuccess:success];
    } else if(identifier) {
        [[BGTaskScheduler sharedScheduler] cancelTaskRequestWithIdentifier:identifier];
    }
    self.notice=message;
    // Ending background authorization does not stop the relay itself.
    // The operating system may still suspend the application.
    [self tick];
}
- (void)finish:(BOOL)success message:(NSString *)message {
    if(!self.session) return;
    self.session=NO;
    bridge_stop();
    UIApplication.sharedApplication.idleTimerDisabled=NO;
    [self endBackground:success message:message];
}
- (void)tick {
    NSTimeInterval elapsed=self.startedAt?MAX(0,[[NSDate date] timeIntervalSinceDate:self.startedAt]):0;
    if(self.session && !bridge_running()) {
        [self finish:NO message:@"The local USB listener stopped unexpectedly. Restart the test."];
        return;
    }
    if(self.session && self.taskID && !self.backgroundTask && self.taskRequestedAt &&
       [[NSDate date] timeIntervalSinceDate:self.taskRequestedAt]>20) {
        [self endBackground:NO message:@"Background request did not start. Relay is still active in foreground; try again."];
        return;
    }
    NSTimeInterval backgroundElapsed=self.backgroundStartedAt?MAX(0,[[NSDate date] timeIntervalSinceDate:self.backgroundStartedAt]):0;
    if(self.session && self.backgroundTask && backgroundElapsed>=self.duration) {
        [self endBackground:YES message:@"Background test period finished. Relay remains active in foreground; request more background time if needed."];
        return;
    }
    if(self.session && self.backgroundTask) {
        self.backgroundTask.progress.completedUnitCount=(int64_t)MIN(self.duration,backgroundElapsed);
    }
    NSInteger seconds=self.session?(NSInteger)elapsed:0;
    self.clockLabel.text=[NSString stringWithFormat:@"%02ld:%02ld:%02ld",(long)(seconds/3600),(long)((seconds/60)%60),(long)(seconds%60)];
    self.stateLabel.text=self.session?(self.backgroundTask?@"Background task active":@"Relay running"):@"Stopped";
    self.stateLabel.textColor=self.session?UIColor.systemGreenColor:UIColor.secondaryLabelColor;
    if(self.session && self.backgroundTask) {
        NSInteger remaining=(NSInteger)ceil(MAX(0,self.duration-backgroundElapsed));
        self.detailLabel.text=[NSString stringWithFormat:@"%@\nRequested background time left: %ldh %02ldm",self.notice,(long)(remaining/3600),(long)((remaining%3600)/60)];
    } else {
        self.detailLabel.text=self.notice;
    }
    uint64_t tcp=bridge_tcp_bytes()-self.baseTCP;
    uint64_t sent=bridge_udp_sent()-self.baseSent;
    uint64_t received=bridge_udp_received()-self.baseReceived;
    self.statsLabel.text=[NSString stringWithFormat:@"Port: %lu • Clients: %u\nTCP transferred: %.2f MB\nUDP sent: %llu • UDP replies: %llu",
        (unsigned long)(self.port?:1082),bridge_clients(),(double)tcp/1000000.0,(unsigned long long)sent,(unsigned long long)received];
    self.durationControl.enabled=!self.taskID && !self.backgroundTask;
    self.portControl.enabled=!self.session;
    self.testButton.enabled=!self.taskID && !self.backgroundTask;
    UIButtonConfiguration *testConf=self.testButton.configuration;
    testConf.title=self.session?@"Request background time":@"Start with background test";
    self.testButton.configuration=testConf;
    self.foregroundButton.enabled=!self.session;
    self.stopButton.enabled=self.session;
}
@end

@interface SceneDelegate : UIResponder <UIWindowSceneDelegate>
@property(nonatomic,strong) UIWindow *window;
@end
@implementation SceneDelegate
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
    (void)session;(void)options;
    if(![scene isKindOfClass:UIWindowScene.class]) return;
    self.window=[[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    self.window.rootViewController=[BridgeController new];
    [self.window makeKeyAndVisible];
}
@end

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@end
@implementation AppDelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
    (void)application;(void)options;
    return YES;
}
@end

int main(int argc,char *argv[]) {
    @autoreleasepool {return UIApplicationMain(argc,argv,nil,NSStringFromClass(AppDelegate.class));}
}
