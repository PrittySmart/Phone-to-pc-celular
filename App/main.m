#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "ftp.h"
#include <stdatomic.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdint.h>

@class DropController;
@interface TransferJob : NSObject {
@public
    atomic_bool cancelled;
}
@property(nonatomic,weak) DropController *owner;
@property(nonatomic) NSTimeInterval startTime;
@end
@implementation TransferJob
- (instancetype)init { if((self=[super init]))atomic_init(&cancelled,false);return self; }
@end

@interface DropController : UIViewController <UIDocumentPickerDelegate,UITextFieldDelegate>
@property(nonatomic,strong) UITextField *host,*port,*folder,*username,*password;
@property(nonatomic,strong) UILabel *fileLabel,*statusLabel,*percentLabel,*speedLabel;
@property(nonatomic,strong) UIProgressView *progress;
@property(nonatomic,strong) UIButton *chooseButton,*alternateButton,*testButton,*uploadButton,*cancelButton;
@property(nonatomic,strong) NSURL *selected,*selectedScope;
@property(nonatomic) BOOL choosingFolder;
@property(nonatomic,strong) TransferJob *job;
- (void)showProgress:(TransferJob *)job done:(uint64_t)done total:(uint64_t)total stage:(NSString *)stage;
@end

static int is_cancelled(void *context) {
    TransferJob *job=(__bridge TransferJob *)context;
    return atomic_load(&job->cancelled);
}
static void report_progress(void *context,uint64_t done,uint64_t total,const char *stage) {
    TransferJob *job=(__bridge TransferJob *)context;
    NSString *text=[NSString stringWithUTF8String:stage] ?: @"Working";
    dispatch_async(dispatch_get_main_queue(),^{[job.owner showProgress:job done:done total:total stage:text];});
}
static NSString *pretty_bytes(uint64_t n) {
    return [NSByteCountFormatter stringFromByteCount:(int64_t)MIN(n,(uint64_t)INT64_MAX)
                                         countStyle:NSByteCountFormatterCountStyleFile];
}
static NSString *safe_remote_name(NSString *name) {
    NSString *stem=name.stringByDeletingPathExtension;
    NSMutableString *clean=[NSMutableString string];
    NSCharacterSet *allowed=[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"];
    for(NSUInteger i=0;i<stem.length && clean.length<45;i++) {
        unichar c=[stem characterAtIndex:i];
        if([allowed characterIsMember:c])[clean appendFormat:@"%C",c];
        else [clean appendString:@"_"];
    }
    if(!clean.length)[clean appendString:@"Package"];
    NSString *uuid=[NSUUID.UUID.UUIDString substringToIndex:8];
    return [NSString stringWithFormat:@"pkg-%@-%@.pkg",clean,uuid];
}

@implementation DropController
- (UILabel *)label:(NSString *)text size:(CGFloat)size weight:(UIFontWeight)weight color:(UIColor *)color {
    UILabel *l=[UILabel new];l.text=text;l.font=[UIFont systemFontOfSize:size weight:weight];l.textColor=color;
    l.numberOfLines=0;return l;
}
- (UIButton *)button:(NSString *)title color:(UIColor *)color icon:(NSString *)icon action:(SEL)action {
    UIButtonConfiguration *conf=[UIButtonConfiguration filledButtonConfiguration];
    conf.title=title;conf.baseBackgroundColor=color;conf.baseForegroundColor=UIColor.whiteColor;
    conf.cornerStyle=UIButtonConfigurationCornerStyleLarge;
    conf.image=[UIImage systemImageNamed:icon];conf.imagePadding=8;
    conf.contentInsets=NSDirectionalEdgeInsetsMake(14,12,14,12);
    UIButton *b=[UIButton buttonWithConfiguration:conf primaryAction:nil];
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];return b;
}
- (UITextField *)field:(NSString *)value placeholder:(NSString *)placeholder keyboard:(UIKeyboardType)keyboard {
    UITextField *t=[UITextField new];t.text=value;t.placeholder=placeholder;
    t.borderStyle=UITextBorderStyleRoundedRect;t.backgroundColor=UIColor.systemBackgroundColor;
    t.textColor=UIColor.labelColor;t.keyboardType=keyboard;t.autocapitalizationType=UITextAutocapitalizationTypeNone;
    t.autocorrectionType=UITextAutocorrectionTypeNo;t.spellCheckingType=UITextSpellCheckingTypeNo;
    t.clearButtonMode=UITextFieldViewModeWhileEditing;t.delegate=self;
    [t.heightAnchor constraintGreaterThanOrEqualToConstant:44].active=YES;return t;
}
- (UIStackView *)vertical:(NSArray<UIView *> *)views spacing:(CGFloat)spacing {
    UIStackView *s=[[UIStackView alloc]initWithArrangedSubviews:views];s.axis=UILayoutConstraintAxisVertical;s.spacing=spacing;return s;
}
- (UIView *)panel:(NSArray<UIView *> *)views {
    UIView *p=[UIView new];p.backgroundColor=UIColor.secondarySystemBackgroundColor;p.layer.cornerRadius=16;
    UIStackView *s=[self vertical:views spacing:10];s.translatesAutoresizingMaskIntoConstraints=NO;[p addSubview:s];
    [NSLayoutConstraint activateConstraints:@[
        [s.leadingAnchor constraintEqualToAnchor:p.leadingAnchor constant:16],
        [s.trailingAnchor constraintEqualToAnchor:p.trailingAnchor constant:-16],
        [s.topAnchor constraintEqualToAnchor:p.topAnchor constant:16],
        [s.bottomAnchor constraintEqualToAnchor:p.bottomAnchor constant:-16]]];return p;
}
- (UILabel *)fieldLabel:(NSString *)text {return [self label:text size:13 weight:UIFontWeightSemibold color:UIColor.secondaryLabelColor];}
- (void)viewDidLoad {
    [super viewDidLoad];self.view.backgroundColor=UIColor.systemBackgroundColor;
    UIScrollView *scroll=[UIScrollView new];scroll.translatesAutoresizingMaskIntoConstraints=NO;
    scroll.keyboardDismissMode=UIScrollViewKeyboardDismissModeInteractive;[self.view addSubview:scroll];
    UILayoutGuide *safe=self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor]]];
    NSUserDefaults *ud=NSUserDefaults.standardUserDefaults;
    self.host=[self field:[ud stringForKey:@"PS4Host"] ?: @"" placeholder:@"192.168.1.50" keyboard:UIKeyboardTypeNumbersAndPunctuation];
    self.port=[self field:[ud stringForKey:@"PS4Port"] ?: @"2121" placeholder:@"2121" keyboard:UIKeyboardTypeNumberPad];
    self.folder=[self field:[ud stringForKey:@"PS4Folder"] ?: @"/data/pkg" placeholder:@"/data/pkg" keyboard:UIKeyboardTypeASCIICapable];
    self.username=[self field:@"anonymous" placeholder:@"anonymous" keyboard:UIKeyboardTypeASCIICapable];
    self.password=[self field:@"" placeholder:@"Optional" keyboard:UIKeyboardTypeASCIICapable];self.password.secureTextEntry=YES;
    self.testButton=[self button:@"Test connection" color:UIColor.systemIndigoColor icon:@"wifi" action:@selector(testPressed)];
    UIStackView *hostPort=[[UIStackView alloc]initWithArrangedSubviews:@[
        [self vertical:@[[self fieldLabel:@"PS4 IP address"],self.host] spacing:4],
        [self vertical:@[[self fieldLabel:@"FTP port"],self.port] spacing:4]]];
    hostPort.axis=UILayoutConstraintAxisHorizontal;hostPort.spacing=10;
    [hostPort.arrangedSubviews[1].widthAnchor constraintEqualToConstant:92].active=YES;
    UIStackView *auth=[[UIStackView alloc]initWithArrangedSubviews:@[
        [self vertical:@[[self fieldLabel:@"Username"],self.username] spacing:4],
        [self vertical:@[[self fieldLabel:@"Password"],self.password] spacing:4]]];
    auth.axis=UILayoutConstraintAxisHorizontal;auth.spacing=10;auth.distribution=UIStackViewDistributionFillEqually;
    UIView *connection=[self panel:@[[self label:@"Connect to PS4" size:20 weight:UIFontWeightSemibold color:UIColor.labelColor],
        hostPort,[self fieldLabel:@"Destination folder"],self.folder,auth,self.testButton]];
    self.fileLabel=[self label:@"No package selected" size:15 weight:UIFontWeightMedium color:UIColor.secondaryLabelColor];
    self.chooseButton=[self button:@"Choose PKG from Files" color:UIColor.systemIndigoColor icon:@"folder" action:@selector(choosePressed)];
    self.alternateButton=[self button:@"Other ways to select" color:UIColor.systemGrayColor icon:@"folder.badge.plus" action:@selector(alternatePressed)];
    self.uploadButton=[self button:@"Upload to PS4" color:UIColor.systemBlueColor icon:@"arrow.up.circle" action:@selector(uploadPressed)];
    self.cancelButton=[self button:@"Cancel transfer" color:UIColor.systemRedColor icon:@"xmark.circle" action:@selector(cancelPressed)];
    self.statusLabel=[self label:@"Ready. Enable GoldHEN's FTP server on your PS4 and join the same local network." size:15 weight:UIFontWeightRegular color:UIColor.secondaryLabelColor];
    self.percentLabel=[self label:@"0%" size:28 weight:UIFontWeightSemibold color:UIColor.labelColor];
    self.percentLabel.font=[UIFont monospacedDigitSystemFontOfSize:28 weight:UIFontWeightSemibold];
    self.speedLabel=[self label:@"Choose a package to begin." size:13 weight:UIFontWeightRegular color:UIColor.secondaryLabelColor];
    self.progress=[UIProgressView new];self.progress.progressTintColor=UIColor.systemBlueColor;
    UIView *transfer=[self panel:@[[self label:@"Transfer" size:20 weight:UIFontWeightSemibold color:UIColor.labelColor],
        self.fileLabel,self.chooseButton,self.alternateButton,self.uploadButton,self.percentLabel,self.progress,self.speedLabel,self.statusLabel,self.cancelButton]];
    UILabel *help=[self label:@"When the upload finishes, use GoldHEN → Package Installer on the PS4. Use only files you are authorized to install. FTP is unencrypted; use a trusted local network. Keep this app visible while uploading." size:13 weight:UIFontWeightRegular color:UIColor.secondaryLabelColor];
    UIStackView *stack=[self vertical:@[[self label:@"PKG Drop" size:34 weight:UIFontWeightBold color:UIColor.labelColor],
        [self label:@"iPhone → PS4" size:15 weight:UIFontWeightMedium color:UIColor.secondaryLabelColor],connection,transfer,help] spacing:14];
    stack.translatesAutoresizingMaskIntoConstraints=NO;[scroll addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:20],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-24],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:18],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-18],
        [stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-36]]];
    NSURL *documents=[NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *helpFile=[documents URLByAppendingPathComponent:@"Move PKG files here.txt"];
    if(helpFile && ![NSFileManager.defaultManager fileExistsAtPath:helpFile.path]) {
        [@"Move your PS4 .pkg files into this folder, then use Other ways to select > Browse PKG Drop app folder." writeToURL:helpFile atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    }
    [self refreshControls];
}
- (BOOL)textFieldShouldReturn:(UITextField *)textField {[textField resignFirstResponder];return YES;}
- (NSArray<UTType *> *)packageTypes {
    NSMutableArray<UTType *> *types=[NSMutableArray arrayWithArray:@[UTTypeItem,UTTypeData,UTTypeArchive,UTTypePackage]];
    for(NSString *identifier in @[@"com.pkgdrop.ps4-package",@"com.apple.installer-package-archive",@"com.apple.installer-package"]) {
        UTType *t=[UTType typeWithIdentifier:identifier];if(t && ![types containsObject:t])[types addObject:t];
    }
    UTType *extension=[UTType typeWithFilenameExtension:@"pkg" conformingToType:UTTypeData];
    if(extension && ![types containsObject:extension])[types addObject:extension];
    return types;
}
- (void)presentPicker:(BOOL)folder copy:(BOOL)copyFile {
    [self.view endEditing:YES];
    self.choosingFolder=folder;
    NSArray<UTType *> *types=folder?@[UTTypeFolder]:[self packageTypes];
    UIDocumentPickerViewController *picker=[[UIDocumentPickerViewController alloc]initForOpeningContentTypes:types asCopy:copyFile];
    picker.delegate=self;picker.allowsMultipleSelection=NO;[self presentViewController:picker animated:YES completion:nil];
}
- (void)choosePressed { [self presentPicker:NO copy:NO]; }
- (void)alternatePressed {
    [self.view endEditing:YES];
    UIAlertController *menu=[UIAlertController alertControllerWithTitle:@"Choose a package" message:@"If Files grays out the PKG, select the folder containing it instead." preferredStyle:UIAlertControllerStyleActionSheet];
    [menu addAction:[UIAlertAction actionWithTitle:@"Select containing folder" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){(void)a;[self presentPicker:YES copy:NO];}]];
    [menu addAction:[UIAlertAction actionWithTitle:@"Import a copy (uses extra storage)" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){(void)a;[self presentPicker:NO copy:YES];}]];
    [menu addAction:[UIAlertAction actionWithTitle:@"Browse PKG Drop app folder" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        (void)a;NSURL *folder=[NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
        [self browseFolder:folder];
    }]];
    [menu addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    menu.popoverPresentationController.sourceView=self.alternateButton;
    menu.popoverPresentationController.sourceRect=self.alternateButton.bounds;
    [self presentViewController:menu animated:YES completion:nil];
}
- (void)selectFile:(NSURL *)url scope:(NSURL *)scope {
    if(![url.pathExtension.lowercaseString isEqualToString:@"pkg"]) {
        self.statusLabel.text=@"Choose a file ending in .pkg. Extract ZIP/RAR archives first.";return;
    }
    NSURL *permissionURL=scope ?: url;
    BOOL scoped=[permissionURL startAccessingSecurityScopedResource];
    NSNumber *bytes=nil,*directory=nil;
    [url getResourceValue:&directory forKey:NSURLIsDirectoryKey error:NULL];
    [url getResourceValue:&bytes forKey:NSURLFileSizeKey error:NULL];
    if(scoped)[permissionURL stopAccessingSecurityScopedResource];
    if(directory.boolValue) {
        self.statusLabel.text=@"This .pkg is a folder, not a flat package file. Select the actual PS4 PKG.";return;
    }
    self.selected=url;self.selectedScope=scope;
    self.fileLabel.text=bytes?[NSString stringWithFormat:@"%@\n%@",url.lastPathComponent,pretty_bytes(bytes.unsignedLongLongValue)]:url.lastPathComponent;
    self.fileLabel.textColor=UIColor.labelColor;self.statusLabel.textColor=UIColor.secondaryLabelColor;
    self.statusLabel.text=@"Package selected. Ready to upload.";
    self.percentLabel.text=@"0%";self.progress.progress=0;self.speedLabel.text=@"The file is streamed directly from Files.";
    [self refreshControls];
}
- (void)browseFolder:(NSURL *)folder {
    if(!folder)return;
    self.statusLabel.text=@"Reading the folder…";
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        BOOL scoped=[folder startAccessingSecurityScopedResource];
        NSError *error=nil;
        NSArray<NSURL *> *contents=[NSFileManager.defaultManager contentsOfDirectoryAtURL:folder includingPropertiesForKeys:@[NSURLIsDirectoryKey,NSURLFileSizeKey] options:NSDirectoryEnumerationSkipsHiddenFiles error:&error];
        NSMutableArray<NSURL *> *packages=[NSMutableArray array];
        for(NSURL *u in contents) {
            if(![u.pathExtension.lowercaseString isEqualToString:@"pkg"])continue;
            NSNumber *isDir=nil;[u getResourceValue:&isDir forKey:NSURLIsDirectoryKey error:NULL];
            if(!isDir.boolValue)[packages addObject:u];
        }
        [packages sortUsingComparator:^NSComparisonResult(NSURL *a,NSURL *b){return [a.lastPathComponent localizedStandardCompare:b.lastPathComponent];}];
        if(scoped)[folder stopAccessingSecurityScopedResource];
        dispatch_async(dispatch_get_main_queue(),^{
            if(error){self.statusLabel.text=@"Can't open that folder. Move your PKG to On My iPhone → PKG Drop and try the app folder option.";return;}
            if(!packages.count){self.statusLabel.text=@"No flat .pkg files found in that folder. Select the exact containing folder or extract the archive first.";return;}
            if(packages.count==1){[self selectFile:packages.firstObject scope:folder];return;}
            UIAlertController *pick=[UIAlertController alertControllerWithTitle:@"Select a PKG" message:@"Packages in this folder" preferredStyle:UIAlertControllerStyleActionSheet];
            for(NSURL *url in packages) {
                [pick addAction:[UIAlertAction actionWithTitle:url.lastPathComponent style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){(void)a;[self selectFile:url scope:folder];}]];
            }
            [pick addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
            pick.popoverPresentationController.sourceView=self.alternateButton;pick.popoverPresentationController.sourceRect=self.alternateButton.bounds;
            [self presentViewController:pick animated:YES completion:nil];
        });
    });
}
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)controller;NSURL *url=urls.firstObject;if(!url)return;
    if(self.choosingFolder){
        self.choosingFolder=NO;
        dispatch_async(dispatch_get_main_queue(),^{[self browseFolder:url];});
    } else [self selectFile:url scope:nil];
}
- (void)refreshControls {
    BOOL busy=self.job!=nil;
    for(UITextField *field in @[self.host,self.port,self.folder,self.username,self.password])field.enabled=!busy;
    self.chooseButton.enabled=!busy;self.alternateButton.enabled=!busy;self.testButton.enabled=!busy;self.uploadButton.enabled=!busy && self.selected!=nil;
    self.cancelButton.hidden=!busy;
}
- (void)testPressed {[self performTransfer:NO];}
- (void)uploadPressed {[self performTransfer:YES];}
- (void)cancelPressed {
    if(self.job){atomic_store(&self.job->cancelled,true);self.cancelButton.enabled=NO;self.statusLabel.text=@"Cancelling…";}
}
- (void)performTransfer:(BOOL)upload {
    if(self.job)return;[self.view endEditing:YES];
    NSCharacterSet *ws=NSCharacterSet.whitespaceAndNewlineCharacterSet;
    NSString *host=[self.host.text stringByTrimmingCharactersInSet:ws] ?: @"";
    NSString *portText=[self.port.text stringByTrimmingCharactersInSet:ws] ?: @"";
    NSScanner *scanner=[NSScanner scannerWithString:portText];NSInteger port=0;
    NSString *directory=[self.folder.text stringByTrimmingCharactersInSet:ws] ?: @"";
    if(!host.length || ![scanner scanInteger:&port] || !scanner.isAtEnd || port<1 || port>65535 || ![directory hasPrefix:@"/"]) {
        self.statusLabel.text=@"Enter the PS4 IP, a valid port, and an absolute destination folder.";return;
    }
    if(upload && !self.selected)return;
    NSUserDefaults *ud=NSUserDefaults.standardUserDefaults;
    [ud setObject:host forKey:@"PS4Host"];[ud setObject:portText forKey:@"PS4Port"];[ud setObject:directory forKey:@"PS4Folder"];
    NSString *username=self.username.text.length?[self.username.text copy]:@"anonymous";
    NSString *password=[self.password.text copy] ?: @"";
    NSURL *url=self.selected;
    NSURL *scopeURL=self.selectedScope ?: url;
    NSString *remote=upload?safe_remote_name(url.lastPathComponent):nil;
    TransferJob *job=[TransferJob new];job.owner=self;job.startTime=NSProcessInfo.processInfo.systemUptime;self.job=job;
    self.cancelButton.enabled=YES;
    self.statusLabel.text=upload?@"Preparing package…":@"Checking FTP connection…";
    if(upload){self.progress.progress=0;self.percentLabel.text=@"0%";self.speedLabel.text=@"Waiting for connection…";}
    UIApplication.sharedApplication.idleTimerDisabled=YES;[self refreshControls];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        ftp_options opts={.host=host.UTF8String,.port=(int)port,.username=username.UTF8String,.password=password.UTF8String,
            .directory=directory.UTF8String,.cancel=is_cancelled,.progress=report_progress,.context=(__bridge void *)job};
        __block int result=-1;
        char msg[2048]={0};
        if(upload) {
            BOOL scoped=[scopeURL startAccessingSecurityScopedResource];
            NSError *err=nil;NSFileCoordinator *coordinator=[[NSFileCoordinator alloc]initWithFilePresenter:nil];
            char *message=msg;
            [coordinator coordinateReadingItemAtURL:url options:0 error:&err byAccessor:^(NSURL *readURL){
                result=ftp_upload(&opts,readURL.fileSystemRepresentation,remote.UTF8String,message,2048);
            }];
            if(scoped)[scopeURL stopAccessingSecurityScopedResource];
            if(err && !msg[0])snprintf(msg,sizeof(msg),"Unable to read file. Download it in Files first.");
        } else result=ftp_test(&opts,msg,sizeof(msg));
        NSString *message=[NSString stringWithUTF8String:msg] ?: @"FTP failed.";
        dispatch_async(dispatch_get_main_queue(),^{
            if(self.job!=job)return;
            UIApplication.sharedApplication.idleTimerDisabled=NO;self.job=nil;
            self.statusLabel.textColor=result==0?UIColor.systemGreenColor:UIColor.systemOrangeColor;
            self.statusLabel.text=message;
            if(upload && result==0){self.progress.progress=1;self.percentLabel.text=@"100%";self.speedLabel.text=@"Open the PS4 Package Installer.";}
            else if(upload)self.speedLabel.text=@"Transfer incomplete.";
            [self refreshControls];
        });
    });
}
- (void)showProgress:(TransferJob *)job done:(uint64_t)done total:(uint64_t)total stage:(NSString *)stage {
    if(self.job!=job || atomic_load(&job->cancelled))return;
    double p=total?MIN(1.0,(double)done/(double)total):0;
    NSTimeInterval elapsed=MAX(0.01,NSProcessInfo.processInfo.systemUptime-job.startTime);
    double rate=done/elapsed;
    self.progress.progress=(float)p;self.percentLabel.text=[NSString stringWithFormat:@"%.1f%%",p*100];
    if(rate>0 && done<total) {
        NSInteger left=(NSInteger)((total-done)/rate);
        self.speedLabel.text=[NSString stringWithFormat:@"%@ / %@  ·  %.2f MB/s  ·  %ld min %02ld s left",pretty_bytes(done),pretty_bytes(total),rate/1000000.0,(long)(left/60),(long)(left%60)];
    } else self.speedLabel.text=[NSString stringWithFormat:@"%@ / %@",pretty_bytes(done),pretty_bytes(total)];
    self.statusLabel.textColor=UIColor.secondaryLabelColor;self.statusLabel.text=stage;
}
@end

@interface SceneDelegate : UIResponder <UIWindowSceneDelegate>
@property(nonatomic,strong) UIWindow *window;
@end
@implementation SceneDelegate
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
    (void)session;(void)options;if(![scene isKindOfClass:UIWindowScene.class])return;
    self.window=[[UIWindow alloc]initWithWindowScene:(UIWindowScene *)scene];
    self.window.rootViewController=[DropController new];[self.window makeKeyAndVisible];
}
@end
@interface AppDelegate : UIResponder <UIApplicationDelegate>
@end
@implementation AppDelegate
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options {(void)app;(void)options;return YES;}
@end
int main(int argc,char *argv[]) {
    @autoreleasepool {return UIApplicationMain(argc,argv,nil,NSStringFromClass(AppDelegate.class));}
}
