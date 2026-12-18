#!/bin/sh
set -eu
grep -Fq 'afCheckServiceStop:value' PortEntry.m
grep -Fq 'return originalTransformResponseData ? originalTransformResponseData(self, _cmd, value) : value;' PortEntry.m
m=antforest/AntForestManager.m
p=PortEntry.m
# Step simulation is restored from upstream; keep all unrelated safety checks.
if grep -En 'runBackgroundEcoLife|handleEcoLifeRpcResponse|alipay\.ecolife\.|__unsafe_unretained id weakController' "$m" "$p"; then exit 1; fi
for token in 'setBool:YES forKey:@"afSafetyStop.v1"' 'afSessionStopped = YES;' 'dispatch_source_cancel(sBackgroundPulseTimer)' '[self.scheduledCollectTimer invalidate]' '[self.scheduledWaterTimer invalidate]' 'takeLookRunning = NO;' ; do grep -Fq "$token" "$m"; done
test "$(grep -Fc '[self afStopForSafety:' "$m")" -ge 2
grep -Fq '[AntForestManager afConfirmRestart]' "$p"
awk '/ _doFlushMessageQueue:|objc_msgSend\)\(target, evalSel,|dataTaskWithRequest:|runJavaScript\(|objc_msgSend\)\([[:alnum:]_]+, evalSel,/ && !/if \(!\[AntForestManager afSafetyPaused\]\)/ { print FILENAME,FNR; bad=1 } END { exit bad }' "$m" "$p"
if grep -F -e 'self.oceanBridge ?: self.jsBridge' -e 'targetBridge = self.jsBridge' -e 'invokeTaobaoH5MtopApi' -e 'h5api.m.taobao.com' -e 'AliApp(TB/' "$m"; then exit 1; fi
grep -Fq 'bridge != [self oceanOnlyBridge]' "$m"
grep -Fq 'boolForKey:@"enableAutoGoldenBean"] : NO;' "$p"
test "$(grep -Fc '[self afCanMonitorOcean]' "$m")" -ge 3
for key in afOceanMonitor afV2Scratch; do
    grep -Fq "boolForKey:@\"$key\"" "$m"
    grep -Fq "setBool:sender.on forKey:@\"$key\"" "$p"
done
echo 'Safety source checks passed'

python3 - <<'PY'
from pathlib import Path
m=Path('antforest/AntForestManager.m').read_text()
assert 'afStopEvidence(outer,item,key,msg,hit)' in m
assert 'afSafetyStop.awaitRestart' in m and 'afWaterMatched=YES' in m
assert 'if (afSessionStopped ||' in m
for name in ['checkAndRunManorAutomations','executeManorScriptOnWebView','runManorTasks','signManorDaily','runManorDailyQuizBackground','executeNextVitalityTask']:
    body=m.split('- (void)'+name,1)[1].split('{',1)[1]
    assert 'afSafetyPaused' in body[:140], name
for line in m.splitlines():
    if ' _doFlushMessageQueue:' in line:
        assert 'afSafetyPaused' in line
        assert 'afTraceSend(' in line or 'waterBridge ' in line or 'targetBridge ' in line
assert '庄园小课堂答题已提交' not in m
assert '已拦截' in Path('antforest/AFJournal.m').read_text()
p=Path('PortEntry.m').read_text()
assert p.count('@interface AntForestStepSimulatorPanel :') == 1
assert p.count('@implementation AntForestStepSimulatorPanel') == 1
assert p.count('installAvailableHooks]') == 5
assert 'action:@selector(showStepSimulator)' in p and 'step.enabled = NO' not in p
assert 'antforest/StepSimulator.m' in Path('Makefile').read_text().split('SOURCES :=',1)[1].splitlines()[0]
s=Path('antforest/StepSimulator.m').read_text()
for api in ['APStepInfo','CMPedometerData','HKStatistics']:
    assert 'NSClassFromString(@"'+api+'")' in s
assert 'if (!self.enabled ||' in s and 'AFStepSimulatorModeRandomOnRead' in s
print('PASS safety evidence, restart, queued work, bridge instrumentation and upstream step integration')
PY
