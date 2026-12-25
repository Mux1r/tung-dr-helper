// 假的作業系統（CDP）頁面，載入真的 fill.js。資料都是自編的；院內 AI 的連線換成假的，不會送出任何東西
const http = require('http'), fs = require('fs'), path = require('path');
const FILL = path.join(__dirname, '../../extension/fill.js');
const txt = (n, t, v) => `<tr class="question_${n}"><td><div>${t}</div></td><td><input type="text" name="form_question_${n}" value="${v || ''}"></td></tr>`;
const area = (n, t) => `<tr class="question_${n}"><td><div>${t}</div></td><td><textarea name="form_question_${n}" id="q${n}"></textarea></td></tr>`;
const opt = (n, t, type, list, extra) => `<tr class="question_${n}"><td><div>${t}</div></td><td>` + list.map((l, i) => `<div class="option_row"><input type="${type}" name="form_question_${n}" id="q${n}_${i}" value="${i}"><label for="q${n}_${i}">${l}</label>${extra ? '<input type="text">' : ''}</div>`).join('') + '</td></tr>';
const rec = [
  txt(1, '教學日期'), txt(2, '病歷號'), opt(3, '類別', 'radio', ['住診教學', '教學門診'], true), opt(4, '學員類別', 'radio', ['住院醫師', 'PGY', '實習醫學生']),
  area(5, '教學病例之疾病診斷、處置、手術、主訴'), area(6, '教學目標與計畫'), opt(7, '生理層面教學重點', 'checkbox', ['理學檢查', '相關檢驗', '鑑別診斷', '新知']),
  opt(8, '心理層面教學重點', 'checkbox', ['病患或家屬參與治療決策', '心理支持', '壓力調適', '哀傷輔導']), opt(9, '社會層面教學重點', 'checkbox', ['醫法倫', '家庭會議']),
  opt(10, '靈性層面教學重點', 'checkbox', ['宗教支持', '安寧照護', '生命教育']), area(11, '學員心得'), opt(12, '是否瞭解教師給予的回饋意見', 'radio', ['是', '否']), area(13, '對於教師給予的回饋想表達的內容')
].join('');
// 假的院內 AI：等 ?ai= 毫秒後回覆甲病人的內容
const stub = `<script>
window.__calls=[]; window.AI_DELAY=+new URLSearchParams(location.search).get('ai')||3000;
var A={'日期':'2026-12-25','病歷號':'1234567','類別':'住診','病床號':'1701-1','年齡':'58','性別':'男','主訴':'【甲】右耳突發性聽力下降三天','教學目標與計畫':'【甲】學習突發性聽損處置','生理':['理學檢查'],'心理':['心理支持'],'社會':['醫法倫'],'靈性':['生命教育'],'學員心得':'【甲】了解類固醇治療時機','回饋回覆':'【甲】謝謝老師指導','教師姓名':'王測試','病情複雜度':'中度','演練與評估重點':'醫療面談'};
window.fetch=function(u,o){ __calls.push(String(u)); var v=null, d=20;
  if(/config\\.json/.test(u)) return Promise.resolve({json:function(){return Promise.resolve({X_API_KEY:'fake'});}});
  if(/upload_his_data/.test(u)) v='id1'; else if(/get_available_prompts/.test(u)) v=[{_id:'p1'}]; else if(/update_his_data/.test(u)) v='ok';
  else if(/get_generative_result/.test(u)) { v=JSON.stringify(A); d=AI_DELAY; }
  return new Promise(function(ok){ setTimeout(function(){ ok({json:function(){return Promise.resolve({status:'success',value:v});}}); }, d); }); };
<\/script>`;
const page = (title, body) => `<!doctype html><meta charset="utf-8"><title>${title}</title><style>body{font:15px "Microsoft JhengHei UI",sans-serif;margin:16px;width:640px}td{border:1px solid #ccc;padding:6px;vertical-align:top}textarea{width:320px;height:50px}</style><body><table>${body}</table>${stub}<script src="/fill.js"></script></body>`;
module.exports = () => http.createServer((q, r) => { const u = new URL(q.url, 'http://x'); const s = (b, t) => { r.writeHead(200, { 'Content-Type': t || 'text/html; charset=utf-8', 'Cache-Control': 'no-store' }); r.end(b); };
  if (u.pathname === '/fill.js') return s(fs.readFileSync(FILL), 'application/javascript; charset=utf-8');
  if (u.pathname === '/rec') return s(page('臨床教學指導紀錄表（測試頁）', rec));
  r.writeHead(404); r.end(); });
