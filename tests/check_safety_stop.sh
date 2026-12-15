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
echo 'Safety source checks passed'
