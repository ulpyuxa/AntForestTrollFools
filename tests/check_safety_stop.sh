#!/bin/sh
set -eu
m=antforest/AntForestManager.m
p=PortEntry.m
# Keep unrelated custom protections and verify upstream module cooldowns below.
if grep -En 'runBackgroundEcoLife|handleEcoLifeRpcResponse|alipay\.ecolife\.|__unsafe_unretained id weakController' "$m" "$p"; then exit 1; fi
if grep -F -e 'self.oceanBridge ?: self.jsBridge' -e 'targetBridge = self.jsBridge' -e 'invokeTaobaoH5MtopApi' -e 'h5api.m.taobao.com' -e 'AliApp(TB/' "$m"; then exit 1; fi
grep -Fq 'bridge != [self oceanOnlyBridge]' "$m"
grep -Fq 'boolForKey:@"enableAutoGoldenBean"] : NO;' "$p"
test "$(grep -Fc '[self afCanMonitorOcean]' "$m")" -ge 3
for key in afOceanMonitor afV2Scratch; do
    grep -Fq "boolForKey:@\"$key\"" "$m"
    grep -Fq "setBool:sender.on forKey:@\"$key\"" "$p"
done

python3 - <<'PY'
from pathlib import Path
import hashlib,re
m=Path('antforest/AntForestManager.m').read_text()
p=Path('PortEntry.m').read_text()
h=Path('antforest/AntForestManager.h').read_text()
for token in ['afSafetyPaused','afSessionStopped','afConfirmRestart','afCheckServiceStop','afStopForSafety','afStopEvidence','afBlocked(','自动任务已暂停','平台曾提示操作异常或访问受限']:
    assert token not in m+p+h, token
assert 'boolForKey:@"afSafetyStop.' not in m+p
assert 'forKey:@"afSafetyStop.' not in m+p
assert 'if (isExplicitForestRisk) return;' in m
assert 'isForestFriendRestricted() || isManorRiskRestricted()' in m
# Whitespace-insensitive hashes of the official v3.3.3 methods. No Git history
# dependency: these checks also work in Actions shallow checkouts.
expected={
'- (void)handleForestRiskSignalWithReason:':'535afe4c2df419ca8946360ec13dd023e991ecdeffefeafcf3a4bbf37ed9336f',
'- (NSString *)forestRiskCooldownStatusText':'743158e5a95bceaba8cb4126a5cdfd73b718fedf11e7d1dc1fe366c0e443df0f',
'- (void)clearForestRiskCooldownManually':'d2568e39dd2dcb34d23ea6aabfea98220dde74206a19e7d0bbc7b4457782da04',
'- (void)triggerManorRiskCooldownWithReason:':'46de53d7467311513a9c732b5c505648111d69d6885efdce1ef97e84dada636b',
'- (BOOL)isForestRiskCooldownActive':'28c3839a27a3f7cfc9de06e200e8ec1a0f1f251399bc2b9756ecf1b1d21af758',
'- (NSTimeInterval)forestRiskCooldownUntil':'5ff4e8ce1c35c0bbcbe7d6e8ac2bd21be97ac52e82665956a6705ff3a0f82e75',
'- (void)triggerForestRiskCooldownWithReason:':'ec1aa63a4a69ef813b5b77c654abbacf9f24a17fc6e30ec8d82252312188c8ea',
}
for name,want in expected.items():
    start=m.index(name)
    body=m[start:m.index('\n}',start)+2]
    assert hashlib.sha256(re.sub(r'\s+','',body).encode()).hexdigest()==want,name
for line in m.splitlines():
    if ' _doFlushMessageQueue:' in line:
        assert 'afTraceSend(' in line or 'waterBridge ' in line or 'targetBridge ' in line
assert 'afWaterMatched=YES' in m and '庄园小课堂答题已提交' not in m
assert 'action:@selector(handleRiskCooldownTap)' in p
assert '[AntForestManager.sharedInstance clearForestRiskCooldownManually]' in p
assert p.count('@interface AntForestStepSimulatorPanel :') == 1
assert p.count('@implementation AntForestStepSimulatorPanel') == 1
assert p.count('installAvailableHooks]') == 5
assert 'action:@selector(showStepSimulator)' in p and 'step.enabled = NO' not in p
assert 'antforest/StepSimulator.m' in Path('Makefile').read_text().split('SOURCES :=',1)[1].splitlines()[0]
s=Path('antforest/StepSimulator.m').read_text()
for api in ['APStepInfo','CMPedometerData','HKStatistics']:
    assert 'NSClassFromString(@"'+api+'")' in s
assert 'if (!self.enabled ||' in s and 'AFStepSimulatorModeRandomOnRead' in s
# v3.3.3 merge regressions: retain upstream decoupling and delayed draw lists
# together with custom identity checks, batch diagnostics and background range.
start=m.index('- (void)afQueryLotteryFrom:')
draw=m[start:m.index('\n-(void)queryMonopolyTaskList',start)]
assert 'BOOL force = [source isEqualToString:@"主动刷新"] || [source isEqualToString:@"页面进入"]' in draw
assert 'if (force && !vitalityTaskRunning && !sSerialRoutineRunning)' in draw
assert 'dispatch_block_t sendLotteryLists' in draw and 'if (needEnterFirst)' in draw
assert 'dispatch_get_main_queue(), sendLotteryLists)' in draw
assert draw.count('afBatchFor([packets') == 2
assert m.count('static NSString *sNormalDrawActivityId = nil;') == 1
assert m.count('static NSString *sActivityDrawActivityId = nil;') == 1
assert 'if (afWaitingIdentity) return;' in m
assert 'return self.enableAutoCollect || self.enableSelfCollect || [self hasAnyTaskModuleEnabled];' in m
assert 'if ([manager hasAnyAutomationEnabled] && manager.enableBackgroundLoop)' in p
assert 'manager.enableBackgroundLoopTimeRange = rangeSwitch.on;' in p
assert 'if (![self isWithinBackgroundLoopTimeRange])' in m
assert 'if (!isNonForestSubmodule && (isExplicitForestRisk || isTransientBusy))' in m
assert 'sManorLastChickenSleeping = isSleeping;' in m
assert 'sManorFeedBackoffUntil = nowRej + 900.0;' in m
print('PASS no custom global latch; 7 upstream cooldown methods unchanged; journal, isolation and steps retained')
print('PASS v3.3.3 draw delay/batches, scoped refresh, automation decoupling, range and manor backoff')
PY
