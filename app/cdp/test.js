// node test.js — 測書籤／擴充功能共用的純函式（選項比對、JSON 解析、表單規格）
const fs = require('fs'), assert = require('assert');
const src = fs.readFileSync(__dirname + '/../extension/fill.js', 'utf8');
global.window = { __CDP_FILL_TEST__: true };
new Function(src)();
window.__cdpFill();
const { pickOption, parseJson, stripGmrTags, extractPatientFacts, reconcileWithSource, patientDoubt, liveSes, switchOwner, forms, today, valueFor } = window.__CDP_FILL_TEST__;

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
assert.strictEqual(valueFor(f('病人主要問題/診斷'), data, {}), 'A');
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

// GMR 結尾／欄位內 [PIL:xxx] 標籤清除
assert.strictEqual(stripGmrTags('主訴內容 [PIL:12345]'), '主訴內容');
assert.deepStrictEqual(
  parseJson('{"病歷號":"123456","主訴":"咽喉痛 [PIL:abc]","學員心得":"收穫很多 [LAB:99]"} [PIL:end]'),
  { 病歷號: '123456', 主訴: '咽喉痛', 學員心得: '收穫很多' }
);

// 原文病人事實抽取 + 與 GMR JSON 比對覆寫
const facts1 = extractPatientFacts('病歷號：00123456 床號 9A05-2 58M 診斷：Lt tongue SCC');
assert.deepStrictEqual(facts1, { 病歷號: '123456', 病床號: '9A05-2', 年齡: '58', 性別: '男' });

const facts2 = extractPatientFacts('1151220 1701-1 62歲女 7654321 手機 0912345678');
assert.deepStrictEqual(facts2, { 病歷號: '7654321', 病床號: '1701-1', 年齡: '62', 性別: '女' });

// 關鍵字要完整比對：stage 3 不是 3 歲、bedridden 不是床號、年月不是床號
const facts3 = extractPatientFacts('58歲男性，CKD stage 3，bed rest 2 days，2026-12 入院');
assert.strictEqual(facts3['年齡'], '58'); assert.strictEqual(facts3['病床號'], undefined);
assert.strictEqual(extractPatientFacts('78歲女性，中風後 bedridden，1701-1')['病床號'], '1701-1');
assert.strictEqual(extractPatientFacts('Age: 45, Bed 1802-2')['病床號'], '1802-2');
// 換了病人：不能把別人的內容改成現在的病歷號
const ptA = '病歷號：1234567 58M 右耳聽力下降', ptB = '病歷號：7654321 62F 鼻塞';
assert.strictEqual(patientDoubt({ '病歷號': '1234567' }, ptA, ptA), '');
assert.strictEqual(patientDoubt({ '病歷號': '1234567' }, ptA + '\n補充：糖尿病', ptA), '');
assert.ok(patientDoubt({ '病歷號': '1234567' }, ptB, ptA));
assert.ok(patientDoubt({}, ptB, ptA));                                   // JSON 沒寫病歷號，靠來源判斷
assert.ok(patientDoubt({}, '62歲女 鼻塞', '58歲男 右耳聽力下降'));         // 都沒有病歷號：無法確認
assert.strictEqual(patientDoubt({ '病歷號': '1234567' }, '', ptA), '');
const rec1 = reconcileWithSource(
  { 病歷號: '123459', 病床號: '9A05-2', 年齡: '58', 性別: '女', 主訴: '喉痛' },
  '病歷號: 123456 9A05-2 58M'
);
assert.strictEqual(rec1.data['病歷號'], '123456');
assert.strictEqual(rec1.data['性別'], '男');
assert.strictEqual(rec1.mismatches.length, 2);
assert.strictEqual(rec1.mismatches[0].field, '病歷號');
assert.strictEqual(rec1.mismatches[1].field, '性別');

// 記住的病人內容：2 小時沒動就不再帶入
const H = 3600e3, now = 100 * H;
assert.strictEqual(liveSes({ t: now - 1.9 * H, json: 'x' }, now).json, 'x');
assert.strictEqual(liveSes({ t: now - 2.1 * H }, now), null);
assert.strictEqual(liveSes({ json: 'x' }, now), null, '沒有時間的舊資料不帶入');
assert.strictEqual(liveSes({ t: now + 5 * H }, now), null, '電腦時間往回調過');
assert.strictEqual(liveSes(null, now), null);
// 換帳號填同一位病人：「已填過」和預覽裡的修改不沿用，病人資訊和 JSON 留著
const sA = { who: '10001', input: 'i', json: 'j', filled: { rec: 1 }, edits: { a: 1 } };
assert.deepStrictEqual(switchOwner(sA, '10002'), { who: '10002', input: 'i', json: 'j', filled: {}, edits: {} });
assert.deepStrictEqual(switchOwner(sA, '10001'), sA);
assert.deepStrictEqual(switchOwner({ filled: { rec: 1 }, edits: {} }, '10001'), { who: '10001', filled: { rec: 1 }, edits: {} }, '還不知道是誰的：只補上帳號');

console.log('ok');
