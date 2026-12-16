#!/bin/sh
set -eu
grep -Fq 'afCheckServiceStop:value' PortEntry.m
grep -Fq 'return originalTransformResponseData ? originalTransformResponseData(self, _cmd, value) : value;' PortEntry.m
m=antforest/AntForestManager.m
p=PortEntry.m
if grep -En 'AFStepSimulator|installAvailableHooks|runBackgroundEcoLife|handleEcoLifeRpcResponse|alipay\.ecolife\.|__unsafe_unretained id weakController' "$m" "$p" || grep -E '^SOURCES .*StepSimulator' Makefile; then exit 1; fi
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
