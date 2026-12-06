// node test.js — 測書籤裡的純函式（選項比對、JSON 解析、表單規格）
const fs = require('fs'), assert = require('assert');
const html = fs.readFileSync(__dirname + '/install.html', 'utf8');
const src = html.match(/<script type="text\/plain" id="src">([\s\S]*?)<\/script>/)[1];
global.window = { __CDP_FILL_TEST__: true };
new Function(src)();
const { pickOption, parseJson, forms, today, valueFor } = window.__CDP_FILL_TEST__;

const kind = ['教學門診(請填寫: 病例個案數___人/教學地點:____診間)', '住診教學(請填寫: 病床號____/手術室:____)', '專科教學(請填寫: ______會議室)'];
assert.strictEqual(pickOption(kind, '住診教學'), 1);
assert.strictEqual(pickOption(kind, '教學門診'), 0);
assert.strictEqual(pickOption(['實習醫學生', 'PGY', '住院醫師', '實習醫師'], '實習醫師'), 3, '完全相同優先於包含');
assert.strictEqual(pickOption(['主治醫師', '總醫師', '住院醫師'], '主治醫師'), 0);
assert.strictEqual(pickOption(['低度', '中度'], '高度'), -1);
assert.strictEqual(pickOption(['低度'], ''), -1);

assert.deepStrictEqual(parseJson('```json\n{"病歷號":"123"}\n```'), { 病歷號: '123' });
assert.throws(() => parseJson('沒有東西'));
assert.throws(() => parseJson('[1,2]'));

assert.match(today(), /^\d{4}-\d{2}-\d{2}$/);
assert.strictEqual(forms('opd').fields.find(f => f.q === '類別').fixed, '教學門診');
assert.strictEqual(forms('ipd').fields.find(f => f.q === '類別').fixed, '住診教學');
assert.strictEqual(forms('cex').fields.find(f => f.q === '教師職級').fixed, '主治醫師');
// 一份 JSON 兩張共用
const data = { 類別: '門診', 日期: '2026-12-01', 主訴: 'A', 教學目標與計畫: 'B', 回饋回覆: 'C' };
const cex = forms('cex').fields, f = q => cex.find(x => x.q === q);
assert.strictEqual(valueFor(f('病人主要問題/診斷'), data, {}), 'A\nB');
assert.strictEqual(valueFor(f('病人狀態'), data, {}), '門診');
assert.strictEqual(valueFor(f('病人狀態'), {}, {}), '病房');
assert.strictEqual(valueFor(f('實施日期'), data, {}), '2026-12-01');
assert.strictEqual(valueFor(f('學員意見'), data, {}), 'C');
assert.strictEqual(valueFor(f('對此次學習評估的滿意度'), data, {}), '≧90');
assert.strictEqual(pickOption(['50 1', '60 2', '70 3', '80 4', '≧90 5'], '≧90'), 4);
const rec = forms('ipd').fields, g = q => rec.find(x => x.q === q);
assert.strictEqual(valueFor(g('教學病例之疾病診斷、處置、手術、主訴'), { 診斷主訴: '舊' }, {}), '舊', '舊版的鍵也認');
assert.strictEqual(valueFor(g('對於教師給予的回饋想表達的內容'), data, {}), 'C');
assert.strictEqual(valueFor(g('是否瞭解教師給予的回饋意見'), data, {}), '是');

console.log('ok');
