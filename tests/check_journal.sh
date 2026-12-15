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
db.exec(sql('DELETE FROM events"'));assert.equal(count(''),0);
for(const args of [k,['2026-12-16','a','1'],['2026-12-15','a','2'],['2026-12-15','b','1']])assert.equal(claim.run(...args).changes,0);
db.close();console.log('PASS SQL retention, snapshot paging, isolation, locks and daily retry ceiling');
JS
else
  echo 'SQL runtime tests skipped (node:sqlite unavailable); journal source checks passed'
fi
