#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
grep -Fq '[AFJournal append:cleanMessage]' antforest/AntForestManager.m
grep -Fq 'afWaterCallback isEqual:' antforest/AntForestManager.m
grep -Fq 'AFJournal reserve:' antforest/AntForestManager.m
grep -Fq 'AFJournal finish:' antforest/AntForestManager.m
grep -Fq 'AFJournal viewerWithHeader:' PortEntry.m
test "$(grep -c -- '-lsqlite3' Makefile)" -eq 4
if grep -E 'waterTransferRetryCount|setObject:data forKey:@"logRecord"' antforest/AntForestManager.m; then exit 1; fi
# Verify the production decision functions, not a reimplementation.
python3 - <<'PY'
from pathlib import Path
import subprocess,tempfile
m=Path('antforest/AntForestManager.m').read_text()
j=Path('antforest/AFJournal.m').read_text()
assert '森林寻宝：当前所有任务奖励已全部领取完毕' not in m
assert '森林寻宝：【排队】' in m and '森林寻宝：【执行中】' in m and '森林寻宝：【汇总】' in m
assert 'NSString *detail=[original stringByTrimming' in j and 'detail=match(message' not in j
assert 'afObservedProgress(self.myUserId' in m and 'afTaskHint(t,baseInfo' in m
source=m[m.index('static int afDrawListState'):m.index('static BOOL afDrawScene')]
with tempfile.TemporaryDirectory() as tmp:
    exe=tmp+'/audit'
    subprocess.run(['cc','-x','c','-','-o',exe],input=source+"""
#include <assert.h>
int main(void) {
 assert(afDrawListState(0,1,1,0,0)==2);
 assert(afDrawListState(0,0,1,1,0)==2);
 assert(afDrawListState(1,0,0,0,0)==1);
 assert(afDrawListState(0,0,0,1,0)==3);
 assert(afDrawListState(0,0,0,0,0)==0);
 assert(afDrawListState(0,1,0,1,1)==0);
 for(int i=0;i<8;i++) assert(afDrawRewardConfirmed(i&1,i&2,i&4)==(i==3));
 return 0;
}
""",text=True,check=True)
    subprocess.run([exe],check=True)
print('PASS journal detail and 14 draw status/award cases')
PY
if command -v node >/dev/null && node -e 'require("node:sqlite")' 2>/dev/null; then
node <<'JS'
const fs=require('fs'),assert=require('assert/strict'),{DatabaseSync}=require('node:sqlite');
const src=fs.readFileSync('antforest/AFJournal.m','utf8');
const sql=prefix=>{const line=src.split('sql(@"').find(t=>t.startsWith(prefix));assert(line,prefix);return line.split('"')[0]};
const db=new DatabaseSync(':memory:');
for (const term of ['CREATE TABLE IF NOT EXISTS events','CREATE INDEX','CREATE TABLE IF NOT EXISTS guard']) db.exec(sql(term));
const write=db.prepare(sql('INSERT INTO events'));
for (let i=0;i<1205;i++) write.run('2026-12-15','12:30:01',i%2?'a':'b','ok',String(i));
for (const d of ['08','09']) write.run('2026-12-'+d,'12:30:01','a','ok','old');
assert.equal(db.prepare(sql('DELETE FROM events WHERE')).run('2026-12-09').changes,1);
const count=q=>db.prepare('SELECT count(*) AS n FROM events '+q).get().n;
assert.equal(count(''),1206);assert.equal(count("WHERE day='2026-12-15' AND topic='a' AND status='ok'"),602);
const max=db.prepare(sql('SELECT IFNULL')).get();write.run('2026-12-15','13:00:00','c','ok','late');
let ids=[];for(let i=0;i<13;i++)ids.push(...db.prepare('SELECT id FROM events WHERE day=? AND id<=CAST(? AS INTEGER) ORDER BY id DESC LIMIT 100 OFFSET ?').all('2026-12-15',String(Object.values(max)[0]),i*100).map(r=>r.id));
assert.equal(new Set(ids).size,1205);assert.equal(ids.length,1205);
const claim=db.prepare(sql('INSERT INTO guard')),finish=db.prepare(sql('UPDATE guard'));
const k=['2026-12-15','a','1'];
for(let i=0;i<4;i++){assert.equal(claim.run(...k).changes,1);assert.equal(claim.run(...k).changes,0);assert.equal(finish.run('failed',...k).changes,1)}
assert.equal(claim.run(...k).changes,0);
for(const args of [['2026-12-16','a','1'],['2026-12-15','a','2'],['2026-12-15','b','1']])assert.equal(claim.run(...args).changes,1);
assert.equal(finish.run('done','2026-12-15','a','2').changes,1);
assert.equal(finish.run('blocked','2026-12-15','b','1').changes,1);
assert.deepEqual(Object.values(db.prepare(sql('SELECT coalesce(sum(tries)')).get('2026-12-15')),[6,3,1,0,1,1]);
const line='去森林市集逛一逛 · 浏览市集15s · 上次次数 0/2 → 本次次数 1/2';
write.run('2026-12-16','15:02:00','森林寻宝','未完成',line);
assert.equal(db.prepare('SELECT detail FROM events WHERE topic=? AND status=?').get('森林寻宝','未完成').detail,line);
db.exec(sql('DELETE FROM events"'));assert.equal(count(''),0);
for(const args of [k,['2026-12-16','a','1'],['2026-12-15','a','2'],['2026-12-15','b','1']])assert.equal(claim.run(...args).changes,0);
db.close();console.log('PASS SQL retention, snapshot paging, isolation, locks and daily retry ceiling');
JS
else
  echo 'SQL runtime tests skipped (node:sqlite unavailable); journal source checks passed'
fi

python3 - <<'PY'
from pathlib import Path
import sqlite3,subprocess,tempfile,re
m=Path('antforest/AntForestManager.m').read_text();j=Path('antforest/AFJournal.m').read_text();p=Path('PortEntry.m').read_text()
assert 'afQueryLotteryFrom:@"页面进入"' in p and '@[@400, @1200, @2500]' not in p
assert 'now-lastQueryLotteryTime<2.0' in m and 'if (!folded)' in m
assert m.count('[gDailyFailedTasks addObject:')==1 and 'afWaterMismatch(self.myUserId)' in m
assert 'BOOL shouldStartLoop = NO;\n        BOOL afDidEnqueue=NO;' in m
assert 'afTaskDecision(afBound,manual,capped,busy,uncertain)' in m and 'if (afBound && resolvedKey.length' in m
src=m[m.index('static int afLateConfirmed'):m.index('static NSMutableDictionary *afLateWater')]
with tempfile.TemporaryDirectory() as tmp:
 exe=tmp+'/late';subprocess.run(['cc','-x','c','-','-o',exe],input=src+'int main(void){for(int n=0;n<16;n++)if(afLateConfirmed(n&1,n&2,n&4,n&8)!=(n==7))return 1;return 0;}',text=True,check=True);subprocess.run([exe],check=True)
policy=m[m.index('static int afTaskDecision'):m.index('static void afHold')]
with tempfile.TemporaryDirectory() as tmp:
 exe=tmp+'/policy'
 subprocess.run(['cc','-x','c','-','-o',exe],input=policy+'int main(void){for(int n=0;n<32;n++){int expected=!(n&1)?0:(n&4)?2:(n&2)?1:(n&8)?3:(n&16)?4:0;if(afTaskDecision(n&1,n&2,n&4,n&8,n&16)!=expected)return 1;}return 0;}',text=True,check=True);subprocess.run([exe],check=True)
print('PASS 32 task binding and failure policy cases')
permit=m[m.index('static int afReviewPermit'):m.index('static NSString *afReviewScope')]
with tempfile.TemporaryDirectory() as tmp:
 exe=tmp+'/review'
 subprocess.run(['cc','-x','c','-','-o',exe],input=permit+'int main(void){for(int n=0;n<128;n++){int expected=(n&81)!=1?0:(n&14)==14?1:(n&38)==32?2:0;if(afReviewPermit(n&1,n&2,n&4,n&8,n&16,n&32,n&64)!=expected)return 1;}return 0;}',text=True,check=True);subprocess.run([exe],check=True)
review=m[m.index('- (BOOL)afClearReview:'):m.index('static BOOL isSafeRewardTask(',m.index('- (BOOL)afClearReview:'))]
assert 'containsObject:row' in review and 'afReviewScope(self)' in review
assert not any(x in review for x in ['saveDailyTaskCache','gVitalityTaskRetryCounts','gDailyTaskExecCounts','gDailyCompletedTasks','afConfirmRestart','safeFlushBridge','AFJournal finish:'])
assert 'panel->_keyword=[key copy]' in j and 'age<=120' in m
print('PASS 128 review policy combinations and protected-state checks')
db=sqlite3.connect(':memory:')
def sql(prefix):return next(x.split(chr(34))[0] for x in j.split('sql(@"') if x.startswith(prefix))
db.execute(sql('CREATE TABLE IF NOT EXISTS events'));db.execute(sql('INSERT INTO events'),('d','0','其他','旧','旧日志'));db.execute(sql('ALTER TABLE events'))
for i,(t,v) in enumerate([('a','失败'),('b','待确认'),('a','已完成'),('a','已完成'),('c','需手动')]):db.execute(sql('INSERT OR ABORT INTO events'),('d',str(i),'森林寻宝',v,'市集100%',t))
q=sql('SELECT status,count(*) FROM events WHERE id IN');assert dict(db.execute(q,('d',6)))=={'已完成':1,'待确认':1,'需手动':1};assert dict(db.execute(q,('d',3)))=={'失败':1,'待确认':1}
assert db.execute('SELECT count(*) FROM events WHERE instr(detail,?)>0',('100%',)).fetchone()[0]==5
assert db.execute('SELECT detail FROM events WHERE id=1').fetchone()[0]=='旧日志'
print('PASS late callback 16 cases, migration, snapshots, task dedup and literal search')
PY
