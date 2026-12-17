#import "AFJournal.h"
#import "AntForestManager.h"
#import <sqlite3.h>
#import <CommonCrypto/CommonDigest.h>

// The queue owns this connection. Never dispatch synchronously back to UIKit.
static sqlite3 *db;
static NSString *lastClean;
static BOOL lostEvents;
static dispatch_queue_t journalQueue(void) {
    static dispatch_queue_t q; static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("local.af.journal.v1", DISPATCH_QUEUE_SERIAL); });
    return q;
}
static NSString *stamp(NSDate *date, NSString *pattern) {
    NSDateFormatter *f = [NSDateFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.timeZone = NSTimeZone.localTimeZone; f.dateFormat = pattern;
    return [f stringFromDate:date];
}
static NSArray *sql(NSString *text, NSArray *params) {
    sqlite3_stmt *st = NULL;
    if (!db || sqlite3_prepare_v2(db,text.UTF8String,-1,&st,NULL)!=SQLITE_OK) return nil;
    int pos = 1;
    for (NSString *v in params) {
        if (sqlite3_bind_text(st,pos++,v.UTF8String,-1,SQLITE_TRANSIENT)!=SQLITE_OK) { sqlite3_finalize(st); return nil; }
    }
    NSMutableArray *rows = [NSMutableArray array]; int rc;
    while ((rc=sqlite3_step(st))==SQLITE_ROW) {
        NSMutableArray *row = [NSMutableArray array];
        for (int i=0;i<sqlite3_column_count(st);i++) {
            const unsigned char *s=sqlite3_column_text(st,i);
            [row addObject:s ? [NSString stringWithUTF8String:(const char *)s] : @""];
        }
        [rows addObject:row];
    }
    sqlite3_finalize(st); return rc==SQLITE_DONE ? rows : nil;
}
static BOOL afTaskColumn;
static BOOL ready(void) {
    if (!db) {
        NSFileManager *fm=NSFileManager.defaultManager;
        NSURL *dir=[[[fm URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask] firstObject] URLByAppendingPathComponent:@"AFLocalJournal" isDirectory:YES];
        if (!dir || ![fm createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:@{NSFileProtectionKey:NSFileProtectionCompleteUntilFirstUserAuthentication} error:nil]) return NO;
        [dir setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
        NSString *path=[dir URLByAppendingPathComponent:@"events.sqlite"].path;
        if (sqlite3_open(path.fileSystemRepresentation,&db)!=SQLITE_OK ||
            !sql(@"CREATE TABLE IF NOT EXISTS events(id INTEGER PRIMARY KEY AUTOINCREMENT,day TEXT,clock TEXT,topic TEXT,status TEXT,detail TEXT)",@[]) ||
            !sql(@"CREATE INDEX IF NOT EXISTS byday ON events(day,id)",@[]) ||
            !sql(@"CREATE TABLE IF NOT EXISTS guard(day TEXT,k TEXT,slot INTEGER,state TEXT,tries INTEGER,PRIMARY KEY(day,k,slot))",@[])) {
            sqlite3_close(db); db=NULL; return NO;
        }
        sqlite3_busy_timeout(db,300);
        NSArray *columns=sql(@"PRAGMA table_info(events)",@[]);
        BOOL hasTask=NO;
        for (NSArray *col in columns) if ([col[1] isEqual:@"task_key"]) hasTask=YES;
        if (columns && !hasTask) sql(@"ALTER TABLE events ADD COLUMN task_key TEXT /* 账号与任务的组合摘要 */",@[]);
        // Never disable the independent watering guard if the optional migration fails.
        sqlite3_stmt *probe=NULL;
        afTaskColumn=sqlite3_prepare_v2(db,"SELECT task_key FROM events LIMIT 0",-1,&probe,NULL)==SQLITE_OK;
        sqlite3_finalize(probe);
    }
    NSString *today=[AFJournal day:0];
    if (![lastClean isEqual:today]) {
        NSString *cut=[AFJournal day:-6];
        if (!sql(@"DELETE FROM events WHERE day < ?",@[cut]) || !sql(@"DELETE FROM guard WHERE day < ?",@[cut])) return NO;
        lastClean=today;
    }
    return YES;
}
static NSArray *topics(void) { return @[@"全部功能",@"森林寻宝",@"金豆夺宝",@"AI摸鱼",@"绿洲乐园",@"浇水",@"海洋",@"庄园",@"农场",@"物种",@"能量雨",@"安全暂停",@"后台",@"复活",@"奖励",@"巡护",@"收取",@"其他"]; }
static NSArray *states(void) { return @[@"全部状态",@"已拦截",@"已完成",@"已提交",@"停止",@"汇总",@"排队",@"执行中",@"待领取",@"未完成",@"需手动",@"成功",@"失败",@"跳过",@"待确认",@"暂停",@"记录"]; }
// Only fixed labels and an optional gram count are archived, never raw response text.
static NSString *match(NSString *s, NSArray *labels, NSString *fallback) {
    for (NSString *label in labels) if ([s containsString:label]) return label;
    return fallback;
}
@interface AFJournalPanel : UITableViewController
@property(nonatomic,copy) NSString *reportHeader;
@end
@implementation AFJournal
+ (NSString *)day:(NSInteger)offset {
    NSCalendar *cal=[[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    return stamp([cal dateByAddingUnit:NSCalendarUnitDay value:offset toDate:NSDate.date options:0],@"yyyy-MM-dd");
}
+ (UIViewController *)viewerWithHeader:(NSString *)header {
    AFJournalPanel *panel=[AFJournalPanel new]; panel.reportHeader=header;
    return [[UINavigationController alloc] initWithRootViewController:panel];
}
+ (void)append:(NSString *)message { [self append:message task:nil account:nil]; }
+ (void)append:(NSString *)message task:(NSString *)task account:(NSString *)account {
    NSString *taskKey=task.length ? [self keyForAccount:account target:[@"journal:" stringByAppendingString:task]] : nil;
    NSString *original=[message copy];
    if (!original.length) return;
    NSDate *when=NSDate.date;
    dispatch_async(journalQueue(), ^{ @autoreleasepool {
        // Store the business text, not a bag of keywords. Time is already in its own column.
        NSString *detail=[original stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSRange date=[detail rangeOfString:@"^(?:[0-9]{4}[-/][0-9]{2}[-/][0-9]{2} )?[0-9]{2}:[0-9]{2}:[0-9]{2}\\s*\\n" options:NSRegularExpressionSearch];
        if (date.location==0 && NSMaxRange(date)<detail.length) detail=[detail substringFromIndex:NSMaxRange(date)];
        if (!detail.length) return;
        NSString *prefix=[detail componentsSeparatedByString:@"："].firstObject;
        NSArray *categories=[topics() subarrayWithRange:NSMakeRange(1,topics().count-1)];
        NSString *topic=match(prefix,categories,nil) ?: match(detail,categories,@"其他");
        if ([topic isEqual:@"其他"] && ([detail containsString:@"气泡"] || [detail containsString:@"好友扫描"] || [detail containsString:@"本轮扫描"])) topic=@"收取";
        NSString *state=nil;
        for (NSString *label in states()) {
            if (prefix.length<16 && [detail hasPrefix:[NSString stringWithFormat:@"%@：【%@】",prefix,label]]) { state=label; break; }
        }
        if (!state) {
            for (NSArray *rule in @[@[@"停止",@"已停止"],@[@"暂停",@"安全暂停",@"访问受限"],@[@"需手动",@"手动交互",@"手动完成"],@[@"跳过",@"已达上限"],@[@"待确认",@"超时",@"未确认",@"结果未知",@"已提交",@"正在提交"],@[@"失败",@"未成功",@"异常",@"拒绝",@"错误"],@[@"未完成"],@[@"执行中",@"正在"],@[@"成功",@"领取完成",@"已领取",@"已完成"]]) {
                if (match(detail,rule,nil)) { state=rule.firstObject; break; }
            }
        }
        if (!state) state=@"记录";
        NSArray *values=@[stamp(when,@"yyyy-MM-dd"),stamp(when,@"HH:mm:ss"),topic,state,detail];
        if (!ready()) { lostEvents=YES; return; }
        if (taskKey.length && afTaskColumn) {
            if (!sql(@"INSERT OR ABORT INTO events(day,clock,topic,status,detail,task_key) VALUES(?,?,?,?,?,?)",[values arrayByAddingObject:taskKey])) lostEvents=YES;
        } else if (!sql(@"INSERT INTO events(day,clock,topic,status,detail) VALUES(?,?,?,?,?)",values)) lostEvents=YES;
    }});
}
+ (void)clear {
    dispatch_async(journalQueue(), ^{
        BOOL ok=ready() && sql(@"DELETE FROM events",@[])!=nil;
        lostEvents=!ok;
        if (!ok) dispatch_async(dispatch_get_main_queue(), ^{ [[NSNotificationCenter defaultCenter] postNotificationName:@"AFJournalClearFailed" object:nil]; });
    });
}
+ (NSString *)keyForAccount:(NSString *)account target:(NSString *)target {
    if (!account.length || !target.length) return nil;
    NSData *data=[[NSString stringWithFormat:@"water:%@:%@",account,target] dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH]; CC_SHA256(data.bytes,(CC_LONG)data.length,digest);
    return [[NSData dataWithBytes:digest length:sizeof digest] base64EncodedStringWithOptions:0];
}
// One atomic claim per daily slot; unresolved claims stay locked across restarts.
+ (NSString *)reserve:(NSString *)key day:(NSString *)day slot:(NSInteger)slot {
    if (!key.length || slot<1 || slot>3 || ![day isEqual:[self day:0]]) return @"未确认身份或日期";
    __block NSString *reason=@"记录不可用";
    dispatch_sync(journalQueue(), ^{
        if (!ready()) return;
        NSArray *args=@[day,key,@(slot).stringValue];
        if (!sql(@"INSERT INTO guard(day,k,slot,state,tries) VALUES(?,?,?,'pending',1) ON CONFLICT(day,k,slot) DO UPDATE SET state='pending',tries=tries+1 WHERE state='failed' AND tries<4",args)) return;
        if (sqlite3_changes(db)==1) { reason=nil; return; }
        NSString *state=[sql(@"SELECT state FROM guard WHERE day=? AND k=? AND slot=?",args).firstObject firstObject];
        reason=[state isEqual:@"done"] ? @"已完成" : [state isEqual:@"failed"] ? @"重试已达上限" : [state isEqual:@"pending"] ? @"待确认，原请求未核实，不补发" : @"已停止";
    });
    return reason;
}
+ (BOOL)finish:(NSString *)key day:(NSString *)day slot:(NSInteger)slot state:(NSString *)state {
    if (!key.length || !day.length || ![@[@"done",@"blocked",@"failed"] containsObject:state]) return NO;
    __block BOOL ok=NO;
    dispatch_sync(journalQueue(), ^{
        ok=ready() && sql(@"UPDATE guard SET state=? WHERE day=? AND k=? AND slot=? AND state='pending'",@[state,day,key,@(slot).stringValue]) && sqlite3_changes(db)==1;
    });
    return ok;
}
@end

@interface AFCacheReview : UITableViewController
@property(nonatomic,copy) void (^lookup)(NSString *);
@property(nonatomic,copy) NSArray *items;
@end
@implementation AFCacheReview
- (void)viewDidLoad {
    [super viewDidLoad]; self.title=@"任务缓存";
    self.navigationItem.rightBarButtonItem=[[UIBarButtonItem alloc] initWithTitle:@"核对" style:UIBarButtonItemStylePlain target:self action:@selector(recheck)];
    self.tableView.rowHeight=UITableViewAutomaticDimension; self.tableView.estimatedRowHeight=84;
    [self recheck];
}
- (void)recheck {
    self.items=[AntForestManager.sharedInstance afCacheRows]; [self.tableView reloadData];
    [AFJournal append:[NSString stringWithFormat:@"缓存管理：核对本机当日缓存 %lu 项，未发送请求",(unsigned long)self.items.count]];
}
- (NSString *)tableView:(UITableView *)t titleForHeaderInSection:(NSInteger)section {
    return [NSString stringWithFormat:@"今天 · 本机共享索引 %lu 项（旧记录不区分账号）。核对只读取最近收到的清单，需更新请先返回原活动页面。浇水锁、消耗保护及全局暂停不可清理。",(unsigned long)self.items.count];
}
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)section { return self.items.count; }
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)p {
    UITableViewCell *c=[t dequeueReusableCellWithIdentifier:@"review"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"review"];
    NSDictionary *r=self.items[p.row]; c.textLabel.text=r[@"title"]; c.textLabel.numberOfLines=0; c.detailTextLabel.numberOfLines=0;
    c.detailTextLabel.text=[NSString stringWithFormat:@"%@ · %@ · %@",r[@"module"],r[@"state"],[r[@"permit"] intValue] ? @"可核对清理" : @"只读"];
    c.accessoryType=UITableViewCellAccessoryDisclosureIndicator; return c;
}
- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)p {
    [t deselectRowAtIndexPath:p animated:YES]; NSDictionary *r=self.items[p.row];
    UIAlertController *a=[UIAlertController alertControllerWithTitle:r[@"title"] message:r[@"detail"] preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"查看相关日志" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){ self.lookup(r[@"key"]); }]];
    if ([r[@"permit"] intValue]) [a addAction:[UIAlertAction actionWithTitle:[r[@"permit"] intValue]==1 ? @"清理残留失败标记" : @"清除临时提示" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x){
        BOOL ok=[AntForestManager.sharedInstance afClearReview:r]; [self recheck];
        UIAlertController *b=[UIAlertController alertControllerWithTitle:ok ? @"已清理，未重试" : @"状态已变化，未清理" message:nil preferredStyle:UIAlertControllerStyleAlert];
        [b addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleDefault handler:nil]]; [self presentViewController:b animated:YES completion:nil];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"返回" style:UIAlertActionStyleCancel handler:nil]]; [self presentViewController:a animated:YES completion:nil];
}
@end
@implementation AFJournalPanel {
    NSArray *_rows;
    UIStackView *_bar;
    UILabel *_summary;
    NSInteger _dayIndex, _topic, _state, _page, _generation;
    NSString *_keyword;
    long long _snapshot;
}
- (void)viewDidLoad {
    [super viewDidLoad]; self.title=@"七天日志";
    self.tableView.rowHeight=UITableViewAutomaticDimension; self.tableView.estimatedRowHeight=90;
    self.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(closePanel)];
    self.navigationItem.rightBarButtonItem=[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAction target:self action:@selector(share)];
    self.navigationItem.rightBarButtonItems=@[self.navigationItem.rightBarButtonItem,[[UIBarButtonItem alloc] initWithTitle:@"缓存" style:UIBarButtonItemStylePlain target:self action:@selector(openCache)]];
    _bar=[UIStackView new]; _bar.distribution=UIStackViewDistributionFillEqually;
    for (NSInteger i=0;i<3;i++) {
        UIButton *button=[UIButton buttonWithType:UIButtonTypeSystem]; button.tag=i;
        button.titleLabel.adjustsFontSizeToFitWidth=YES;
        [button addTarget:self action:@selector(choose:) forControlEvents:UIControlEventTouchUpInside]; [_bar addArrangedSubview:button];
    }
    _summary=[UILabel new]; _summary.numberOfLines=0; _summary.font=[UIFont systemFontOfSize:13]; _summary.textAlignment=NSTextAlignmentCenter;
    UIStackView *top=[[UIStackView alloc] initWithArrangedSubviews:@[_bar,_summary]]; top.axis=UILayoutConstraintAxisVertical;
    top.frame=CGRectMake(0,0,self.view.bounds.size.width,255); top.distribution=UIStackViewDistributionFill; [_bar.heightAnchor constraintEqualToConstant:50].active=YES;
    self.tableView.tableHeaderView=top;
    UIStackView *bottom=[UIStackView new]; bottom.distribution=UIStackViewDistributionFillEqually; bottom.frame=CGRectMake(0,0,self.view.bounds.size.width,52);
    for (NSString *text in @[@"上一页",@"刷新",@"下一页",@"搜索"]) {
        UIButton *b=[UIButton buttonWithType:UIButtonTypeSystem]; b.tag=bottom.arrangedSubviews.count;
        [b setTitle:text forState:UIControlStateNormal]; [b addTarget:self action:@selector(page:) forControlEvents:UIControlEventTouchUpInside]; [bottom addArrangedSubview:b];
    }
    self.tableView.tableFooterView=bottom;
    [self fetch:0];
}
- (void)openCache {
    AFCacheReview *v=[AFCacheReview new]; __weak AFJournalPanel *weakPanel=self;
    v.lookup=^(NSString *key){
        AFJournalPanel *panel=weakPanel; if (!panel) return;
        panel->_keyword=[key copy]; panel->_dayIndex=panel->_topic=panel->_state=panel->_page=0; panel->_snapshot=0;
        [panel.navigationController popViewControllerAnimated:YES]; [panel fetch:0];
    };
    [self.navigationController pushViewController:v animated:YES];
}
- (void)closePanel { [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)page:(UIButton *)b {
    if (b.tag==3) {
        UIAlertController *a=[UIAlertController alertControllerWithTitle:@"按任务、原因或错误码搜索" message:@"留空清除搜索" preferredStyle:UIAlertControllerStyleAlert];
        [a addTextFieldWithConfigurationHandler:^(UITextField *t){ t.text=self->_keyword; }];
        __weak UIAlertController *weakAlert=a;
        [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
        [a addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *x){
            self->_keyword=[weakAlert.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            self->_page=0; self->_snapshot=0; [self fetch:0];
        }]];
        [self presentViewController:a animated:YES completion:nil]; return;
    }
    if (b.tag==1) { _page=0; _snapshot=0; }
    else if (b.tag==0 && _page>0) _page--;
    else if (b.tag==2 && _rows.count>100) _page++;
    else return;
    [self fetch:0];
}
- (void)choose:(UIButton *)b {
    NSMutableArray *days=[NSMutableArray array]; for (NSInteger i=0;i<7;i++) [days addObject:[AFJournal day:-i]];
    NSInteger field=b.tag;
    NSArray *choices=field==0 ? days : field==1 ? topics() : states();
    UIAlertController *a=[UIAlertController alertControllerWithTitle:@"选择筛选条件" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSString *choice in choices) [a addAction:[UIAlertAction actionWithTitle:choice style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action){
        NSInteger idx=[choices indexOfObject:choice];
        if (field==0) self->_dayIndex=idx; else if (field==1) self->_topic=idx; else self->_state=idx;
        self->_page=0; self->_snapshot=0; [self fetch:0];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    a.popoverPresentationController.sourceView=b; a.popoverPresentationController.sourceRect=b.bounds;
    [self presentViewController:a animated:YES completion:nil];
}
- (void)share {
    UIAlertController *a=[UIAlertController alertControllerWithTitle:@"导出当前日期与筛选结果（全部页）" message:@"包含原始业务文字、姓名或任务信息，分享前请检查。历史摘要无法补全。状态为事件分类，不等于任务数。" preferredStyle:UIAlertControllerStyleActionSheet];
    [a addAction:[UIAlertAction actionWithTitle:@"复制" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *x){ [self fetch:1]; }]];
    [a addAction:[UIAlertAction actionWithTitle:@"导出 TXT" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *x){ [self fetch:2]; }]];
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    a.popoverPresentationController.barButtonItem=self.navigationItem.rightBarButtonItem;
    [self presentViewController:a animated:YES completion:nil];
}
- (void)fetch:(NSInteger)mode {
    NSInteger gen=++_generation, page=_page;
    NSString *report=self.reportHeader;
    long long snapshot=_snapshot;
    NSArray *filters=@[[AFJournal day:-_dayIndex],topics()[_topic],states()[_state]];
    for (UIButton *button in _bar.arrangedSubviews) [button setTitle:[filters[button.tag] stringByAppendingString:@" ▾"] forState:UIControlStateNormal];
    NSMutableString *where=[@" FROM events WHERE day=?" mutableCopy]; NSMutableArray *params=[NSMutableArray arrayWithObject:filters[0]];
    if (_topic) { [where appendString:@" AND topic=?"]; [params addObject:filters[1]]; }
    if (_state) { [where appendString:@" AND status=?"]; [params addObject:filters[2]]; }
    NSString *keyword=[_keyword copy] ?: @"";
    if (keyword.length) { [where appendString:@" AND instr(detail,?)>0"]; [params addObject:keyword]; }
    _summary.text=@"读取中…";
    dispatch_async(journalQueue(), ^{ @autoreleasepool {
        BOOL ok=ready(); long long maxID=snapshot;
        if (ok && !maxID) {
            NSArray *r=sql(@"SELECT IFNULL(MAX(id),0) FROM events",@[]); ok=r!=nil;
            maxID=[[r.firstObject firstObject] longLongValue];
        }
        [where appendString:@" AND id<=CAST(? AS INTEGER)"]; [params addObject:@(maxID).stringValue];
        NSString *query=[@"SELECT clock,topic,status,detail" stringByAppendingString:where];
        NSArray *counts=ok ? sql([NSString stringWithFormat:@"SELECT status,count(*)%@ GROUP BY status",where],params) : nil;
        NSArray *taskCounts=ok && afTaskColumn ? sql(@"SELECT status,count(*) FROM events WHERE id IN (SELECT max(id) FROM events WHERE day=? AND id<=CAST(? AS INTEGER) AND task_key IS NOT NULL GROUP BY task_key) GROUP BY status ORDER BY status",@[filters[0],@(maxID).stringValue]) : nil;
        NSMutableArray *totals=[NSMutableArray array];
        for (NSArray *pair in taskCounts) [totals addObject:[pair componentsJoinedByString:@" "]];
        NSString *tasks=totals.count ? [@"全日已关联任务（每项最新状态）：" stringByAppendingString:[totals componentsJoinedByString:@" · "]] : @"";
        NSArray *water=ok ? sql(@"SELECT coalesce(sum(tries),0),coalesce(sum(tries-1),0),coalesce(sum(state='done'),0),coalesce(sum(state='pending'),0),coalesce(sum(state='failed'),0),coalesce(sum(state='blocked'),0) FROM guard WHERE day=?",@[filters[0]]).firstObject : nil;
        NSString *stats=water ? [NSString stringWithFormat:@"全日浇水（本机）尝试%@ · 重试%@ · 成功%@ · 待确认%@ · 失败%@ · 停止%@",water[0],water[1],water[2],water[3],water[4],water[5]] : @"浇水统计不可用";
        NSMutableArray *labels=[NSMutableArray array]; NSInteger total=0;
        for (NSArray *pair in counts) { total+=[pair[1] integerValue]; [labels addObject:[pair componentsJoinedByString:@" "]]; }
        NSString *summary=[NSString stringWithFormat:@"%@%ld 条 · 第 %ld/%ld 页\n%@",lostEvents?@"有写入失败 · ":@"",(long)total,(long)page+1,(long)MAX(1,(total+99)/100),[labels componentsJoinedByString:@"  "]];
        summary=[NSString stringWithFormat:@"按事件统计（非任务去重）%@\n%@",keyword.length ? [@" · 搜索：" stringByAppendingString:keyword] : @"",summary];
        if ([filters[1] isEqual:@"全部功能"] || [filters[1] isEqual:@"浇水"]) summary=[summary stringByAppendingFormat:@"\n%@",stats];
        if (tasks.length) summary=[summary stringByAppendingFormat:@"\n%@",tasks];
        NSArray *rows=counts ? sql([query stringByAppendingFormat:@" ORDER BY id DESC LIMIT 101 OFFSET %ld",(long)(100*page)],params) : nil;
        NSMutableString *text=nil;
        if (mode && rows) {
            text=[NSMutableString stringWithFormat:@"%@ · 业务明细（旧记录为摘要） · %ld 条%@\n",[filters componentsJoinedByString:@" · "],(long)total,lostEvents?@"（有写入失败）":@""];
            if (keyword.length) [text appendFormat:@"搜索：%@\n",keyword];
            if ([filters[1] isEqual:@"全部功能"] || [filters[1] isEqual:@"浇水"]) [text appendFormat:@"%@\n",stats];
            if (tasks.length) [text appendFormat:@"%@\n",tasks];
            [text insertString:report atIndex:0];
            for (NSInteger offset=0;offset<total;offset+=500) { @autoreleasepool {
                NSArray *batch=sql([query stringByAppendingFormat:@" ORDER BY id LIMIT 500 OFFSET %ld",(long)offset],params);
                if (!batch) { text=nil; break; }
                for (NSArray *row in batch) [text appendFormat:@"%@\n",[row componentsJoinedByString:@" | "]];
            }}
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gen!=self->_generation) return;
            self->_snapshot=maxID; self->_rows=rows; self->_summary.text=rows ? summary : @"日志数据库不可用";
            [self.tableView reloadData]; self.tableView.contentOffset=CGPointMake(0,-self.tableView.adjustedContentInset.top);
            if (!mode || !self.view.window) return;
            if (!text) { self->_summary.text=@"读取失败，未导出"; return; }
            if (mode==1) {
                [UIPasteboard.generalPasteboard setItems:@[@{@"public.utf8-plain-text":text}] options:@{UIPasteboardOptionLocalOnly:@YES,UIPasteboardOptionExpirationDate:[NSDate dateWithTimeIntervalSinceNow:300]}];
                self->_summary.text=@"已复制本次筛选的全部页，5 分钟后过期"; return;
            }
            NSURL *url=[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"AF-%@-%@.txt",filters.firstObject,NSUUID.UUID.UUIDString]]];
            if (![text writeToURL:url atomically:YES encoding:NSUTF8StringEncoding error:nil]) { self->_summary.text=@"TXT 写入失败"; return; }
            UIActivityViewController *share=[[UIActivityViewController alloc] initWithActivityItems:@[url] applicationActivities:nil];
            share.popoverPresentationController.barButtonItem=self.navigationItem.rightBarButtonItem;
            share.completionWithItemsHandler=^(__unused UIActivityType t,__unused BOOL done,__unused NSArray *items,__unused NSError *err){ [NSFileManager.defaultManager removeItemAtURL:url error:nil]; };
            [self presentViewController:share animated:YES completion:nil];
        });
    }});
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return MIN(100,_rows.count); }
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell=[tableView dequeueReusableCellWithIdentifier:@"event"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"event"];
    NSArray *r=_rows[path.row]; cell.textLabel.text=[NSString stringWithFormat:@"%@   %@ · %@",r[0],r[1],r[2]]; cell.detailTextLabel.font=[UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline]; cell.detailTextLabel.text=r[3]; cell.detailTextLabel.numberOfLines=0; return cell;
}
@end
