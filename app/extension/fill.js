// 童童醫師助手：作業填寫（CDP 教學表單、導師輔導紀錄表）＋導師名單（EIP 員工手機查詢）
// Chrome 擴充功能的 content script（world: MAIN）：表單頁自動打開面板、EIP 自動下載名單。
// 模式：'auto' 頁面載入時、'show' 自動打開面板、'toggle' 從擴充功能選單打開／關閉。
(function (root) {
function cdpFill(mode) {
  'use strict';
  var auto = mode === 'auto';   // 擴充功能自動跑：只在認得的頁面出現，不做「再點一次 = 關閉」
  var KEY = 'cdpFill.v1';
  var TEACHER_RANK = '主治醫師'; // 他指定：教師職級一律主治醫師

  // ---------- 純函式（test.js 會測） ----------
  // 記住的病人內容：最後一次修改超過 2 小時就不再帶入（夠填完同一位病人的紀錄表和 mini-CEX）
  function liveSes(ses, now) {
    var age = ses && ses.t ? now - ses.t : -1;
    return age >= 0 && age < 2 * 3600 * 1000 ? ses : null;
  }
  // 換了登入帳號：「已填過」和預覽裡的修改是上一個人的，不沿用；病人資訊和 JSON 留著
  function switchOwner(ses, who) {
    var out = {}; Object.keys(ses).forEach(function (k) { out[k] = ses[k]; });
    if (ses.who && ses.who !== who) { out.filled = {}; out.edits = {}; }
    out.who = who;
    return out;
  }
  function norm(s) { return String(s == null ? '' : s).replace(/\s+/g, '').toLowerCase(); }

  // 從一組選項文字中找出要的那個：先完全相同，再開頭相同，再包含
  function pickOption(labels, want) {
    var w = norm(want); if (!w) return -1;
    var n = labels.map(norm), i;
    if ((i = n.indexOf(w)) >= 0) return i;
    for (i = 0; i < n.length; i++) if (n[i].indexOf(w) === 0) return i;
    for (i = 0; i < n.length; i++) if (n[i].indexOf(w) >= 0) return i;
    return -1;
  }

  // 移除 GMR 偶爾附加在文末或欄位內的引用標籤，例如 [PIL:xxx]、[LAB:123]、[EXM:45]
  function stripGmrTags(s) {
    return String(s == null ? '' : s).replace(/\s*\[[A-Z0-9_]{2,12}:[^\]]*\]/g, '').trim();
  }
  function cleanJsonValues(v) {
    if (typeof v === 'string') return stripGmrTags(v);
    if (Array.isArray(v)) return v.map(cleanJsonValues);
    if (v && typeof v === 'object') {
      var out = {};
      Object.keys(v).forEach(function (k) { out[k] = cleanJsonValues(v[k]); });
      return out;
    }
    return v;
  }

  // AI 回覆可能夾著 ```json、說明文字或結尾 [PIL:xxx] 標籤，抓出第一個 {...} 並清掉標籤
  function parseJson(text) {
    var s = stripGmrTags(text || ''), a = s.indexOf('{'), b = s.lastIndexOf('}');
    if (a < 0 || b <= a) throw new Error('找不到 JSON（要有 { }）');
    var o = JSON.parse(s.slice(a, b + 1));
    if (!o || typeof o !== 'object' || Array.isArray(o)) throw new Error('JSON 要是一個物件');
    return cleanJsonValues(o);
  }

  // 直接從使用者貼上的病人原文抽取事實欄位（病歷號、病床號、年齡、性別），用來覆寫與核對 GMR 輸出
  function extractPatientFacts(input) {
    var s = String(input || ''), facts = {};
    if (!s.trim()) return facts;
    var m;
    // 病歷號：優先認明確標籤，次要認獨立 6–8 位數字（排除手機 09 開頭與民國 7 碼日期）
    m = s.match(/(?:病歷號(?:碼)?|Chart\s*(?:No\.?|#)?|MRN)\s*[：:=#]?\s*0*(\d{5,10})\b/i);
    if (m) facts['病歷號'] = m[1];
    else {
      var cands = s.match(/(?<![\d\-\/])\d{6,8}(?![\d\-\/])/g) || [];
      for (var i = 0; i < cands.length; i++) {
        var c = cands[i];
        if (/^09\d{6,}$/.test(c)) continue;
        if (/^1[01]\d(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])$/.test(c)) continue;
        facts['病歷號'] = c.replace(/^0+/, '') || c;
        break;
      }
    }
    // 病床號：明確標籤或標準院內床號格式（如 1701-1、9A05-2）
    //  Bed 要是完整的字（bedridden 不算），床號裡一定有數字（bed rest 不算）
    m = s.match(/(?:病床號?|床號|\bBed\b(?:\s*No\.?)?)\s*[：:=#]?\s*((?=[A-Za-z0-9-]*\d)[A-Za-z0-9]{2,6}(?:-[A-Za-z0-9]{1,3})?)(?![A-Za-z0-9])/i);
    if (m) facts['病床號'] = m[1].toUpperCase();
    else {
      m = s.match(/(?<![\d\-\/])\b(\d{1,2}[A-Z]\d{2}-\d{1,2}|(?!(?:19|20)\d{2}-(?:0?[1-9]|1[0-2])\b)\d{4}-\d{1,2})\b(?!-\d)/i);   // 2026-12 這種年月不是床號
      if (m) facts['病床號'] = m[1].toUpperCase();
    }
    // 年齡與性別：支援明確標籤與常見臨床簡寫（如 58M、62F、58歲男）
    m = s.match(/(?:年齡|\bAge\b)\s*[：:=]?\s*(\d{1,3})\b/i) || s.match(/\b(\d{1,3})\s*(?:歲|(?:y\/?o|yo)\b)/i) || s.match(/\b(\d{1,3})\s*([MF])\b/);
    if (m) facts['年齡'] = m[1];
    var mSex = s.match(/(?:性別|Sex|Gender)\s*[：:=]?\s*(男性?|女性?|Male|Female|M|F)\b/i);
    if (mSex) {
      facts['性別'] = /^(?:男|male|m)/i.test(mSex[1]) ? '男' : '女';
    } else if (m && m[2]) {
      facts['性別'] = m[2] === 'M' ? '男' : '女';
    } else {
      var mShortSex = s.match(/\b\d{1,3}\s*歲?\s*(男性?|女性?)/);
      if (mShortSex) facts['性別'] = mShortSex[1][0];
    }
    return facts;
  }

  function normFact(key, val) {
    var v = String(val == null ? '' : val).trim();
    if (!v) return '';
    if (key === '病歷號') return v.replace(/\D+/g, '').replace(/^0+/, '');
    if (key === '病床號') return v.replace(/\s+/g, '').toUpperCase();
    if (key === '年齡') return (v.match(/\d{1,3}/) || [''])[0];
    if (key === '性別') return /^(?:男|male|m)/i.test(v) ? '男' : (/^(?:女|female|f)/i.test(v) ? '女' : v);
    return v;
  }

  // 這份 JSON 是不是現在這位病人的。input＝現在的病人資訊，src＝產生這份 JSON 時用的病人資訊（不知道就空字串）
  // 回傳空字串＝沒有疑問；否則回傳原因。病歷號不同時絕對不能自動改成一樣，那會把別人的內容掛到這位病人名下
  function patientDoubt(data, input, src) {
    input = String(input || '').trim(); src = String(src || '').trim();
    if (!input) return '';
    var now = normFact('病歷號', extractPatientFacts(input)['病歷號']), ai = normFact('病歷號', (data || {})['病歷號']);
    if (now && ai && now !== ai) return '內容的病歷號是 ' + ai + '，病人資訊是 ' + now;
    if (!src || src === input) return '';
    var was = normFact('病歷號', extractPatientFacts(src)['病歷號']);
    if (now && was) return now === was ? '' : '內容是用病歷號 ' + was + ' 的資料產生的，現在的病人資訊是 ' + now;
    if (input.indexOf(src) === 0 || src.indexOf(input) === 0) return '';   // 只是在後面補字或刪字
    return '產生內容之後病人資訊改過，無法確認是同一位病人';
  }

  // 以原文事實覆寫並比對 GMR JSON：缺的自動補、AI 抄錯的自動更正並回報差異清單
  function reconcileWithSource(data, input) {
    var out = {};
    Object.keys(data || {}).forEach(function (k) { out[k] = data[k]; });
    var facts = extractPatientFacts(input), mismatches = [];
    ['病歷號', '病床號', '年齡', '性別'].forEach(function (k) {
      if (!facts[k]) return;
      var aiVal = out[k];
      var nSrc = normFact(k, facts[k]), nAi = normFact(k, aiVal);
      if (nAi && nAi !== nSrc) {
        mismatches.push({ field: k, ai: String(aiVal), src: facts[k] });
      }
      out[k] = facts[k];
    });
    return { data: out, mismatches: mismatches };
  }

  function today() {
    var d = new Date(), p = function (x) { return (x < 10 ? '0' : '') + x; };
    return d.getFullYear() + '-' + p(d.getMonth() + 1) + '-' + p(d.getDate());
  }

  // 表單規格：用「題目文字」和「選項文字」對應，不用 form_id 和選項代碼，換科換版都還能用
  // json=AI 回的鍵（陣列＝第一個是新名字，後面是舊版的鍵也認）、cfg=我的設定、fixed=固定值、dflt today=預設今天、
  // combine=把幾個鍵接起來、derive=從別的資料推出來、opts=這頁沒有這題時給 AI 看的選項（ENT 表單讀來的）
  // 住診／門診紀錄和 mini-CEX 共用同一份 JSON：同一位病人問一次 AI，兩張都能填
  var REPLY = '回饋回覆';
  function forms(kind) {
    var rec = [
      { q: '教學日期', type: 'date', json: ['日期', '教學日期'], dflt: 'today' },
      { q: '病歷號', type: 'text', json: '病歷號' },
      { q: '類別', type: 'radio', fixed: kind === 'opd' ? '教學門診' : '住診教學', extra: kind === 'opd' ? '個案數與診間' : '病床號' },
      { q: '學員類別', type: 'radio', cfg: 'rank' },
      { q: '教學病例之疾病診斷、處置、手術、主訴', type: 'rich', json: ['主訴', '診斷主訴'], hint: '1–3 句：診斷、處置／手術、主訴' },
      { q: '教學目標與計畫', type: 'rich', json: '教學目標與計畫', hint: '學員第一人稱，2–4 句：本次學習目標與執行計畫' },
      { q: '生理層面教學重點', type: 'check', min1: true, json: '生理', opts: ['理學檢查', '相關檢驗', '鑑別診斷', '新知'] },
      { q: '心理層面教學重點', type: 'check', min1: true, json: '心理', opts: ['病患或家屬參與治療決策', '心理支持', '壓力調適', '哀傷輔導'] },
      { q: '社會層面教學重點', type: 'check', min1: true, json: '社會', opts: ['醫法倫', '社會醫療資源(周全性、整合性)', '家庭會議'] },
      { q: '靈性層面教學重點', type: 'check', min1: true, json: '靈性', opts: ['病患或家屬參與治療決策', '宗教支持(靈性照護)', '安寧照護', '生命教育'] },
      { q: '學員心得', type: 'rich', json: '學員心得', hint: '學員第一人稱，2–4 句：本次學習收穫與反思' },
      { q: '是否瞭解教師給予的回饋意見', type: 'radio', fixed: '是' },
      { q: '對於教師給予的回饋想表達的內容', type: 'rich', json: REPLY, hint: '學員第一人稱，1–3 句：回應教師指導，含所學與後續作法' },
      { q: '簽核日期', type: 'date', dflt: 'today', optional: true, loose: true }
    ];
    var cex = [
      { q: '學員姓名', type: 'text' },   // 頁面會帶入
      { q: '學員ID No', type: 'text' },
      { q: '實施日期', type: 'date', json: ['日期', '實施日期'], dflt: 'today' },
      { q: '學員類別', type: 'radio', cfg: 'rank' },
      { q: '教師姓名', type: 'text', json: '教師姓名', hint: '頁面多已帶入；未提及則省略' },
      { q: '教師職級', type: 'radio', fixed: TEACHER_RANK },
      { q: '病人主要問題/診斷', type: 'rich', json: '病人主要問題', combine: [['主訴', '診斷主訴']] },
      { q: '病歷號', type: 'text', json: '病歷號' },
      { q: '年齡', type: 'text', json: '年齡' },
      { q: '性別', type: 'text', json: '性別' },
      { q: '科別', type: 'text', cfg: 'dept' },
      { q: '病人狀態', type: 'radio', derive: 'status' },
      { q: '病情複雜度', type: 'radio', json: '病情複雜度', opts: ['低度', '中度', '高度'] },
      { q: '演練與評估重點', type: 'radio', json: '演練與評估重點', opts: ['醫療面談', '身體檢查', '其他臨床技能', '臨床判讀', '治療決定', '諮商衛教', '其他'] },
      { q: '學員意見', type: 'rich', json: REPLY },
      { q: '對此次學習評估的滿意度', type: 'radio', fixed: '≧90' },
      { q: '簽核日期', type: 'date', dflt: 'today', optional: true, loose: true }
    ];
    return {
      ipd: { label: '住診紀錄', title: /臨床教學指導/, fields: rec },
      opd: { label: '門診紀錄', title: /臨床教學指導/, fields: rec },
      cex: { label: 'mini-CEX', title: /mini-?CEX/i, fields: cex }
    }[kind];
  }

  // 從 JSON 拿值：keys 可以是一個鍵或幾個別名，拿第一個有值的
  function pick(data, keys) {
    keys = [].concat(keys);
    for (var i = 0; i < keys.length; i++) { var v = data[keys[i]]; if (v !== undefined && v !== null && v !== '') return v; }
  }
  // 住診還是門診：看 JSON 的「類別」（AI 依病人資訊判斷），沒寫就當住診
  function recKind(data) {
    var c = norm(data && data['類別']);
    return c.indexOf('門診') >= 0 ? 'opd' : 'ipd';
  }
  function valueFor(f, data, cfg) {
    if (f.fixed) return f.fixed;
    if (f.cfg) return cfg[f.cfg];
    if (f.derive === 'status') return recKind(data) === 'opd' ? '門診' : '病房';
    var v = f.json ? pick(data, f.json) : undefined;
    if (v === undefined && f.combine) {
      var parts = f.combine.map(function (k) { return pick(data, k); }).filter(function (x) { return x !== undefined; });
      if (parts.length) v = parts.join('\n');
    }
    return v === undefined && f.dflt === 'today' ? today() : v;
  }

  if (window.__CDP_FILL_TEST__) { window.__CDP_FILL_TEST__ = { pickOption: pickOption, parseJson: parseJson, stripGmrTags: stripGmrTags, extractPatientFacts: extractPatientFacts, reconcileWithSource: reconcileWithSource, patientDoubt: patientDoubt, liveSes: liveSes, switchOwner: switchOwner, forms: forms, today: today, valueFor: valueFor }; return; }

  // 過期的病人內容：打開網站任何一頁就刪掉，不用等到打開表單
  try { if (localStorage.getItem('cdpFill.session') && !liveSes(JSON.parse(localStorage.getItem('cdpFill.session')), Date.now())) localStorage.removeItem('cdpFill.session'); } catch (e) { /* 讀不到就算了 */ }

  // ---------- 導師名單：存在擴充功能裡（bridge.js → background.js） ----------
  var EIP_URL = 'https://eip.sltung.com.tw/EIP/pmenu.php?gofunc=TEMS0001';
  function hasExt() { return document.documentElement.getAttribute('data-tung-ext') === '1'; }
  function extReq(req) {
    return new Promise(function (ok, bad) {
      var id = Math.random(), done = false;
      var on = function (e) {
        if (e.source !== window || !e.data || e.data.tungRes !== id) return;
        window.removeEventListener('message', on); done = true;
        if (e.data.res.ok) ok(e.data.res.value); else bad(new Error(e.data.res.error));
      };
      window.addEventListener('message', on);
      window.postMessage({ tungReq: id, req: req }, location.origin);
      setTimeout(function () { if (!done) { window.removeEventListener('message', on); bad(new Error('擴充功能沒有回應，請到 chrome://extensions 重新整理它')); } }, 15000);
    });
  }
  function rosterSave(rows) { return extReq({ type: 'rosterSave', rows: rows }); }
  function rosterFind(q) { return extReq({ type: 'rosterFind', q: q }); }
  function rosterFetch() { return extReq({ type: 'rosterFetch' }); }

  // ---------- 院內 AI（GenLab）：頁面直接呼叫後台 API（允許任何網站呼叫，通行碼在公開的 config.json），不用開童童醫師助手 ----------
  // 每次呼叫直接透過 /upload_his_data 建立全新的 his_data_id（不共用固定網址、不互相覆寫、也不需清空）
  var GENLAB = 'https://gmr.sltung.com.tw/genlab', genlabKey = null;
  function gl(path, body, ms) {
    var key = genlabKey ? Promise.resolve(genlabKey) : fetch(GENLAB + '/config.json', { cache: 'no-store' }).then(function (r) { return r.json(); }).then(function (c) { return (genlabKey = c.X_API_KEY); });
    return key.then(function (k) {
      var ac = new AbortController(), t = setTimeout(function () { ac.abort(); }, ms || 30000);
      return fetch(GENLAB + '/api' + path, { method: 'POST', headers: { 'Content-Type': 'application/json; charset=utf-8', 'x-api-key': k }, body: JSON.stringify(body), signal: ac.signal })
        .then(function (r) { return r.json(); })
        .then(function (j) { clearTimeout(t); if (j.status !== 'success') throw new Error('院內 AI 回應錯誤：' + (j.message || path)); return j.value; },
              function (e) { clearTimeout(t); throw new Error(e.name === 'AbortError' ? '院內 AI 逾時' : '連不到院內 AI（' + e.message + '）'); });
    });
  }
  function genlabRun(promptText, input, specialty) {
    var uid = '', spec = (specialty || '').trim() || 'ENT', preset = 'Progress Note', id = '';
    var docs = [{ title: 'User Input', text: input }];
    return gl('/upload_his_data', {
      user_id: uid, medical_specialty: spec, generation_preset: preset, output: '', reference_documents: docs
    }).then(function (newId) {
      id = String(newId || '');
      if (!id) throw new Error('院內 AI 未回傳 his_data_id');
      return gl('/get_available_prompts', { user_id: uid, medical_specialty: spec, generation_preset: preset })
        .catch(function () { return []; })
        .then(function (prompts) {
          if (prompts && prompts.length) return prompts;
          if (spec !== 'ENT') return gl('/get_available_prompts', { user_id: uid, medical_specialty: 'ENT', generation_preset: preset });
          return [];
        });
    }).then(function (prompts) {
      var pr = (prompts || [])[0];   // 後台照送去的提示詞全文執行，prompt_id 只要有效就好
      if (!pr) throw new Error('院內 AI 查無可用的提示詞。');
      return gl('/update_his_data', { his_data_id: id, reference_documents: docs, prompt_text: promptText, prompt_id: pr._id });
    }).then(function () {
      return gl('/get_generative_result', { his_data_id: id, citation_enable: 0, citation_override: 0, use_default_prompt: 0, pii_annotation: 0 }, 300000)
        .then(function (out) { return decodeHtml(String(out || '')); });
    });
  }
  // 輸出層做了 HTML 轉義（' → &#x27;），還原成原本的字
  function decodeHtml(t) {
    var named = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ' };
    return t.replace(/&(#x[0-9a-fA-F]+|#\d+|amp|lt|gt|quot|apos|nbsp);/g, function (m, c) {
      return c[0] === '#' ? String.fromCharCode(c[1] === 'x' ? parseInt(c.slice(2), 16) : parseInt(c.slice(1), 10)) : named[c];
    });
  }

  // EIP：用「員工手機查詢」查全院（%），整份存進擴充功能
  //   網址帶 #tung-roster（輔導紀錄表找不到導師、或選單「更新導師名單」打開的）就自動下載、完成後關掉這頁；
  //   自己打開查詢頁則在上方放一顆「下載導師名單」；從選單按「打開／關閉填寫面板」＝立刻下載
  if (location.hostname === 'eip.sltung.com.tw') {
    if (!auto) eipRoster(false);
    else if (/TEMS0001/i.test(location.search)) { if (/tung-roster/.test(location.hash)) eipRoster(true); else eipOffer(); }
    return;
  }
  var isEvalForm = /\/form\/write\/12366\b/i.test(location.pathname);
  // 填表頁：擴充功能只在認得的表單、而且有能填的欄位時（不是唯讀檢視）自動打開面板；表單是慢慢載入的，等最多 15 秒
  if (auto) {
    if (!isEvalForm && !/臨床教學指導|mini-?CEX|導師輔導紀錄/i.test(document.title)) return;
    var tries = 0, wait = function () {
      var ok = Array.prototype.some.call(document.querySelectorAll('tr[class^="question_"] [name^="form_question"]'), function (e) { return !e.disabled && !e.readOnly; });
      if (ok) cdpFill('show'); else if (++tries < 30) setTimeout(wait, 500);
    };
    wait();
    return;
  }
  function findEipDoc(w) {
    try { if (w.document.forms[0] && w.document.forms[0].searchTyp) return w.document; } catch (e) { /* 別的網站的框 */ }
    for (var i = 0; i < w.frames.length; i++) { var d = findEipDoc(w.frames[i]); if (d) return d; }
    return null;
  }
  function eipOffer() {
    if (document.getElementById('cdp-roster')) return;
    var b = document.createElement('button');
    b.id = 'cdp-roster'; b.type = 'button'; b.textContent = '下載導師名單';
    b.style.cssText = 'position:fixed;top:12px;right:16px;z-index:2147483647;padding:10px 18px;border-radius:999px;border:0;background:#D9467E;color:#fff;font:600 15px "Microsoft JhengHei UI","Microsoft JhengHei",sans-serif;cursor:pointer;box-shadow:0 8px 24px -8px rgba(20,30,60,.4)';
    b.addEventListener('click', function () { b.remove(); eipRoster(false); });
    document.body.appendChild(b);
  }
  function eipRoster(closeAfter, tries) {
    var doc = findEipDoc(window);
    if (!doc && closeAfter && (tries || 0) < 30) { setTimeout(function () { eipRoster(true, (tries || 0) + 1); }, 500); return; }   // 查詢頁的框還在載入
    if (!doc) {
      if (confirm('這頁不是 EIP 的「員工手機查詢」。要打開它嗎？會自動下載。')) location.href = EIP_URL + '#tung-roster';
      return;
    }
    var note = document.getElementById('cdp-roster') || document.createElement('div');
    note.id = 'cdp-roster';
    note.style.cssText = 'position:fixed;top:16px;left:50%;transform:translateX(-50%);z-index:2147483647;max-width:520px;padding:14px 20px;border-radius:14px;background:#fff;color:#1B2230;border:2px solid #D9467E;box-shadow:0 18px 44px -12px rgba(20,30,60,.35);font:16px/1.6 "Microsoft JhengHei UI","Microsoft JhengHei",sans-serif';
    var say = function (t, err) { note.style.borderColor = err ? '#D6453D' : '#D9467E'; note.textContent = t; };
    (document.body.tagName === 'BODY' ? document.body : doc.body).appendChild(note);
    say('正在下載全院名單…');
    var f = doc.forms[0], fd = new URLSearchParams();
    Array.prototype.forEach.call(f.elements, function (e) { if (e.name) fd.append(e.name, e.value); });
    ['searchA', 'searchB', 'searchC', 'searchD'].forEach(function (k) { fd.set(k, ''); });
    fd.set('searchTyp', 'E'); fd.set('searchE', '%');
    if (f.search) { fd.set('search', f.search.value); fd.set('dc_hidden_frm', f.search.name); }
    fetch(doc.location.href, { method: 'POST', body: fd, credentials: 'include' }).then(function (r) { return r.text(); }).then(function (html) {
      var d = new DOMParser().parseFromString(html, 'text/html');
      var t = Array.prototype.filter.call(d.querySelectorAll('table'), function (x) { return /手機全碼/.test(x.rows[0] ? x.rows[0].textContent : ''); })[0];
      if (!t) throw new Error('查詢結果裡找不到名單表格（EIP 可能登出了，重新登入再試）');
      var head = Array.prototype.map.call(t.rows[0].cells, function (c) { return c.textContent.trim(); });
      var col = { name: '員工姓名', id: '員工代號', ext: '手機簡碼', mobile: '手機全碼', deptId: '部門代號', dept: '部門名稱', title: '職稱' };
      var rows = Array.prototype.slice.call(t.rows, 1).map(function (tr) {
        var o = {};
        Object.keys(col).forEach(function (k) { var i = head.indexOf(col[k]); o[k] = i >= 0 && tr.cells[i] ? tr.cells[i].textContent.trim() : ''; });
        return o;
      }).filter(function (o) { return o.name; });
      return rosterSave(rows);
    }).then(function (info) {
      if (closeAfter) { say('已更新導師名單：' + info.count + ' 人，這頁馬上關掉，回到輔導紀錄表會自動重查。'); setTimeout(function () { window.close(); }, 1500); }
      else say('已更新導師名單：' + info.count + ' 人。可以關掉這頁，回 CDP 的輔導紀錄表。');
    }, function (e) { say('沒有更新：' + e.message, true); });
  }

  // 導師輔導紀錄表：用頁面上的導師姓名查名單，填導師代號、聯絡分機、科別；找不到就打開 EIP 更新名單
  function tutorPanel() {
    box.setAttribute('aria-label', '導師資料');
    box.innerHTML = CSS +
      '<div class="hd"><span class="lg">導</span><b>導師資料</b><button type="button" class="ib" data-x aria-label="關閉">✕</button></div>' +
      '<div class="card cur" data-s="1"><h4><span class="n">1</span>導師姓名</h4><div class="row"><input data-q placeholder="輸入導師姓名" style="flex:1;width:auto;margin:0"><button type="button" data-find>查詢</button></div><div class="msg" data-info></div></div>' +
      '<div class="card" data-s="2"><h4><span class="n">2</span>選導師</h4><div data-list></div><div class="row"><button type="button" data-eip>立即更新名單</button></div></div>' +
      '<div class="card" data-s="3"><h4><span class="n">3</span><span data-th>預覽：會填什麼</span></h4><table data-r></table>' +
      '<div class="row"><button type="button" class="go" data-f disabled>填入導師資料</button></div><div class="msg" data-m role="status"></div></div>';
    document.body.appendChild(box);
    var $ = function (s) { return box.querySelector(s); }, list = [], cur = null, opened = false;
    var step = function (n, hot) {
      Array.prototype.forEach.call(box.querySelectorAll('[data-s]'), function (c) { c.classList.toggle('cur', +c.dataset.s === n); });
      Array.prototype.forEach.call(box.querySelectorAll('.hot'), function (b) { b.classList.remove('hot'); });
      if (hot) $(hot).classList.add('hot');
    };
    var msg = function (sel, t, err) { var m = $(sel); m.textContent = t || ''; m.className = 'msg' + (err ? ' err' : ''); };
    var fields = function (p) {
      var deptVal = [p.dept, p.deptId].filter(function (v, idx, arr) {
        return v && (idx === 0 || String(arr[0] || '').indexOf(v) < 0);
      }).join(' / ');
      return [
        // [顯示名稱, 值, 部分比對清單, 精確比對清單(去星號冒號)]；不對「代號」做模糊比對，避免誤中「導師科別/代號」或「學員代號」
        ['導師姓名', p.name, ['導師姓名'], []],
        ['導師代號', p.id, ['導師員工代號', '導師代號'], ['代號', '員工代號']],
        ['導師科別代號', deptVal, ['導師科別/代號', '導師科別代號', '導師科別', '科別/代號', '科別代號'], ['科別']],
        ['聯絡分機', p.ext, ['聯絡分機'], ['分機']]
      ];
    };
    var manualReminders = [
      ['訪談日期', '', ['訪談日期', '輔導日期'], ['日期']],
      ['訪談地點', '', ['訪談地點', '輔導地點'], ['地點']]
    ];
    function findTutorRow(all, f) {
      var i, j, tr, want, clean;
      for (i = 0; i < f[2].length; i++) {
        tr = findRow(all, f[2][i]);
        if (tr) return tr;
      }
      for (i = 0; i < f[3].length; i++) {
        want = norm(f[3][i]);
        for (j = 0; j < all.length; j++) {
          clean = norm(all[j].title).replace(/^[*＊]+|[*＊:：]+$/g, '');
          if (clean === want) return all[j].tr;
        }
      }
      return null;
    }
    function checkManualReminders(all) {
      return manualReminders.map(function (m) {
        var tr = findTutorRow(all, m), val = '';
        if (tr) {
          var el = tr.querySelector('input[type=text], textarea, select');
          if (el && el.value && el.value.trim()) val = el.value.trim();
          else {
            var chk = tr.querySelector('input[type=radio]:checked, input[type=checkbox]:checked');
            if (chk) val = '已勾選';
          }
        }
        return { label: m[0], filled: !!val, val: val, tr: tr };
      });
    }
    function reminderHint(rems) {
      var miss = rems.filter(function (x) { return !x.filled; }).map(function (x) { return x.label; });
      return miss.length ? '⚠ 提醒：請記得手動填寫「' + miss.join('」、「') + '」。' : '';
    }
    function show(done, res) {
      $('[data-th]').textContent = done ? '填入結果' : '預覽：會填什麼';
      if (!cur) { $('[data-r]').innerHTML = ''; $('[data-f]').disabled = true; return; }
      var all = rows();
      var rems = checkManualReminders(all);
      res = res || fields(cur).map(function (x) { return [x[0]].concat(fillField({ type: 'text' }, findTutorRow(all, x), x[1], {}, true)).concat([x[1]]); });
      var name = { '✅': done ? '已填入' : '會填入', '☑': '已有', '⏭': '鎖著', '❗': '缺資料', '❌': '填不了', '⚠': '請自填' }, cls = { '✅': 's-ok', '☑': 's-ok', '⏭': 's-skip', '❗': 's-bad', '❌': 's-bad', '⚠': 's-bad' };
      var rowsHtml = res.map(function (r) {
        return '<tr><td>' + esc(r[0]) + '</td><td class="' + cls[r[1]] + '">' + name[r[1]] + '</td><td class="cp" title="點一下複製" data-v="' + esc(r[3] || '') + '">' + esc(r[1] === '❌' ? (r[3] || '') + '（' + r[2] + '）' : r[2]) + '</td></tr>';
      }).join('');
      var remHtml = rems.map(function (m) {
        var st = m.filled ? '☑' : '⚠';
        var txt = m.filled ? m.val : '請記得手動填寫';
        return '<tr><td>' + esc(m.label) + '</td><td class="' + cls[st] + '">' + name[st] + '</td><td>' + esc(txt) + '</td></tr>';
      }).join('');
      $('[data-r]').innerHTML = rowsHtml + remHtml;
      $('[data-f]').disabled = !!done || !res.some(function (r) { return r[1] === '✅'; });
      if (!done) {
        step(3, $('[data-f]').disabled ? null : '[data-f]');
        var hint = reminderHint(rems);
        msg('[data-m]', (hint ? hint + ' ' : '') + '手機：' + (cur.mobile || '（沒有）') + '　填不了的欄位，點右邊的值可以複製。', !!hint);
      }
      return rems;
    }
    function pick(i) {
      cur = list[i];
      Array.prototype.forEach.call(box.querySelectorAll('.pick'), function (b, j) { b.setAttribute('aria-pressed', String(j === i)); });
      show(false);
    }
    function find() {
      var q = $('[data-q]').value.trim();
      cur = null; show(false); $('[data-list]').innerHTML = ''; msg('[data-m]', '');
      if (!q) { msg('[data-info]', '輸入導師姓名再查詢。'); step(1, '[data-find]'); return; }
      msg('[data-info]', '查詢中…');
      rosterFind(q).then(function (r) {
        list = r.rows || [];
        msg('[data-info]', r.info.count ? '名單 ' + r.info.count + ' 人（' + r.info.updated + ' 更新）' : '名單還是空的，先到 EIP 下載一次。');
        if (!list.length) {
          if (!opened) {
            opened = true;
            msg('[data-info]', '名單找不到「' + q + '」，正在直接從 EIP 更新名單…');
            rosterFetch().then(function (info) {
              msg('[data-info]', '已從 EIP 更新 ' + info.count + ' 人，重新查詢中…');
              find();
            }, function (e) {
              $('[data-list]').innerHTML = '<div class="msg" style="margin:0 0 8px">名單找不到「' + esc(q) + '」，自動更新失敗（' + esc(e.message) + '）。</div>';
              step(2, '[data-eip]');
            });
            return;
          }
          $('[data-list]').innerHTML = '<div class="msg" style="margin:0 0 8px">最新名單裡找不到「' + esc(q) + '」，請確認姓名或再按一次更新。</div>';
          step(2, '[data-eip]');
          return;
        }
        $('[data-list]').innerHTML = list.map(function (p, i) {
          return '<button type="button" class="pick" data-i="' + i + '"><b>' + esc(p.name) + '</b>　' + esc(p.title || '') + '<small>' + esc(p.dept || '') + '・代號 ' + esc(p.id || '') + '・分機 ' + esc(p.ext || '') + '</small></button>';
        }).join('');
        Array.prototype.forEach.call(box.querySelectorAll('.pick'), function (b) { b.addEventListener('click', function () { pick(+b.dataset.i); }); });
        if (list.length === 1) pick(0); else step(2);
      }, function (e) { msg('[data-info]', e.message, true); step(1, '[data-find]'); });
    }
    var pageName = findRow(rows(), '導師姓名'), input = pageName && pageName.querySelector('input[type=text]');
    $('[data-q]').value = input ? input.value.trim() : '';
    $('[data-q]').addEventListener('keydown', function (e) { if (e.key === 'Enter') find(); });
    $('[data-find]').addEventListener('click', find);
    $('[data-eip]').addEventListener('click', function () {
      var b = $('[data-eip]'); b.disabled = true; opened = true;
      msg('[data-info]', '直接從 EIP 更新全院名單中…');
      rosterFetch().then(function (info) {
        b.disabled = false;
        msg('[data-info]', '已更新名單：' + info.count + ' 人（' + info.updated + '）');
        if ($('[data-q]').value.trim()) find();
      }, function (e) {
        b.disabled = false;
        msg('[data-info]', '更新失敗：' + e.message, true);
      });
    });
    window.addEventListener('focus', function () { if (box.isConnected && !cur && $('[data-q]').value.trim()) find(); });   // 從 EIP 回來自動重查
    $('[data-r]').addEventListener('click', function (e) {
      var td = e.target.closest('td.cp'); if (!td || !td.dataset.v || !navigator.clipboard) return;
      navigator.clipboard.writeText(td.dataset.v).then(function () { msg('[data-m]', '已複製「' + td.dataset.v + '」'); });
    });
    $('[data-f]').addEventListener('click', function () {
      if (!cur) return;
      var all = rows();
      var res = fields(cur).map(function (x) { var r; try { r = fillField({ type: 'text' }, findTutorRow(all, x), x[1], {}, false); } catch (e) { r = ['❌', e.message]; } return [x[0]].concat(r).concat([x[1]]); });
      var rems = show(true, res) || []; step(0);
      var hasErr = res.some(function (r) { return r[1] === '❌'; });
      var hint = reminderHint(rems);
      var baseMsg = hasErr ? '有欄位填不了，點右邊的值複製後自己貼上。' : '填好了，檢查後自己按暫存或送出。';
      msg('[data-m]', (hint ? hint + ' ' : '') + baseMsg, hasErr || !!hint);
    });
    $('[data-x]').addEventListener('click', function () { box.remove(); });
    find();
  }

  // ---------- 頁面操作 ----------
  function ownText(el) {
    return Array.prototype.filter.call(el.childNodes, function (n) { return n.nodeType === 3; })
      .map(function (n) { return n.textContent; }).join('').trim();
  }
  function rows() {
    return Array.prototype.map.call(document.querySelectorAll('tr[class^="question_"]'), function (tr) {
      var t = tr.querySelector('td > div');
      return { tr: tr, title: t ? ownText(t) : '' };
    });
  }
  function findRow(all, q) {
    var w = norm(q), i;
    for (i = 0; i < all.length; i++) if (norm(all[i].title) === w) return all[i].tr;
    for (i = 0; i < all.length; i++) if (norm(all[i].title).indexOf(w) >= 0) return all[i].tr;
    return null;
  }
  function options(tr) {
    var rs = tr.querySelectorAll('.option_row');
    if (rs.length) return Array.prototype.map.call(rs, function (r) {
      var lab = r.querySelector('label');
      return { input: r.querySelector('input[type=radio],input[type=checkbox]'), text: r.querySelector('input[type=text]'), label: lab ? lab.textContent.trim() : '' };
    }).filter(function (o) { return o.input; });
    // 分數表那種（例如滿意度 50…≧90）沒有 .option_row：直接找圈圈，用它的 label 當選項文字
    return Array.prototype.map.call(tr.querySelectorAll('input[type=radio],input[type=checkbox]'), function (i) {
      var lab = (i.labels && i.labels[0]) || i.closest('label') || i.parentNode;
      return { input: i, text: null, label: lab ? lab.textContent.replace(/\s+/g, ' ').trim() : '' };
    });
  }
  function fire(el) {
    ['input', 'change'].forEach(function (t) { el.dispatchEvent(new Event(t, { bubbles: true })); });
    if (window.jQuery) window.jQuery(el).trigger('change');
  }
  function setText(el, v) { el.value = v; fire(el); }
  function editorOf(tr) {
    var ta = tr.querySelector('textarea');
    return ta && window.tinymce ? window.tinymce.get(ta.id) : null;
  }
  function esc(s) { return String(s).replace(/[&<>]/g, function (c) { return { '&': '&amp;', '<': '&lt;', '>': '&gt;' }[c]; }); }
  function toHtml(v) { return String(v).split(/\n+/).map(function (p) { return '<p>' + esc(p) + '</p>'; }).join(''); }

  // 頁面上這題目前的內容（已經有就不覆蓋，預覽直接顯示它）
  function currentText(f, tr) {
    if (f.type === 'text' || f.type === 'date') { var el = tr.querySelector('input[type=text]'); return el ? el.value.trim() : ''; }
    if (f.type === 'rich') {
      var ed = editorOf(tr);
      if (ed) return ed.getContent({ format: 'text' }).trim();
      var b = tr.querySelector('textarea, input[type=text]'); return b ? b.value.trim() : '';
    }
    return options(tr).filter(function (o) { return o.input.checked; }).map(function (o) {
      return o.label.replace(/\(.*$/, '') + (o.text && o.text.value.trim() ? '（' + o.text.value.trim() + '）' : '');
    }).join('、');
  }
  // 不在題目列裡的欄位（例如簽核日期）：找寫著題目文字、同一列有輸入框的那一列
  // 同名欄位可能有好幾個（簽核日期：老師的鎖著、學員的可填），取第一個能填的
  function findLoose(all, q) {
    var w = norm(q), els = document.querySelectorAll('td, th, label, span, div'), i, tr, list = [];
    all.forEach(function (r) { if (norm(r.title).indexOf(w) >= 0) list.push(r.tr); });
    for (i = 0; i < els.length; i++) {
      if (els[i].closest && els[i].closest('#cdp-fill')) continue;
      if (norm(ownText(els[i])).indexOf(w) < 0) continue;
      tr = els[i].closest('tr');
      if (tr && tr.querySelector('input[type=text]') && list.indexOf(tr) < 0) list.push(tr);
    }
    var open = list.filter(function (t) { var el = t.querySelector('input[type=text]'); return el && !el.disabled && !el.readOnly; });
    return open[0] || list[0] || null;
  }
  function isEmpty(v) { return v === undefined || v === null || v === '' || (Array.isArray(v) && !v.length); }

  // 回傳 [狀態, 說明]：✅ 會填入／已填入、☑ 頁面已有（顯示內容，不覆蓋）、❗ 缺資料、❌ 填不了、⚠ 部分對不到、⏭ 鎖著
  // dry = 只預覽：判斷完全一樣，但不寫進頁面
  function fillField(f, tr, value, data, dry) {
    if (!tr) return ['❗', '頁面上找不到這題'];
    var first = tr.querySelector('[name^="form_question"]'), now = currentText(f, tr);
    if (now) return ['☑', now];
    if (first && first.disabled) return ['⏭', '這題現在鎖著（老師填的，或還沒輪到學員）'];
    if (isEmpty(value)) return ['❗', '沒有資料'];

    if (f.type === 'text' || f.type === 'date') {
      var el = tr.querySelector('input[type=text]');
      if (!el) return ['❌', '找不到輸入框'];
      if (!dry) setText(el, String(value));
      return ['✅', String(value)];
    }
    if (f.type === 'rich') {
      var ed = editorOf(tr), t = String(value);
      if (!ed) {   // 沒有編輯器的文字題：直接填框框
        var box2 = tr.querySelector('textarea, input[type=text]');
        if (!box2) return ['❌', '找不到編輯器'];
        if (!dry) setText(box2, t);
        return ['✅', t];
      }
      if (!dry) { ed.setContent(toHtml(value)); ed.save(); }
      return ['✅', t];
    }
    var opts = options(tr), labels = opts.map(function (o) { return o.label; });
    var wants = Array.isArray(value) ? value : [value], done = [], bad = [];
    if (f.type === 'radio') wants = wants.slice(0, 1); // 單選只取第一個
    wants.forEach(function (w) {
      var i = pickOption(labels, w);
      if (i < 0) { bad.push(w); return; }
      if (!dry) { opts[i].input.checked = true; fire(opts[i].input); }
      done.push(labels[i].replace(/\(.*$/, ''));
      if (f.extra && opts[i].text && data[f.extra] && !opts[i].text.value.trim()) { if (!dry) setText(opts[i].text, String(data[f.extra])); done.push(data[f.extra]); }
    });
    if (bad.length) return [done.length ? '⚠' : '❌', (done.length ? done.join('、') + '；' : '') + '對不到選項：' + bad.join('、') + '（可選：' + labels.join('／') + '）'];
    return ['✅', done.join('、')];
  }

  // edits：預覽裡手動改過的值（題目 → 值），優先於 JSON
  // 回傳 [題目, 狀態, 說明, 欄位規格, 頁面那一列, 要填的值]
  function fill(kind, data, cfg, dry, edits) {
    if (kind !== 'cex') kind = recKind(data); // 紀錄表：住診／門診照 JSON 的「類別」
    var spec = forms(kind);
    if (!spec.title.test(document.title)) throw new Error('這頁看起來不是「' + spec.label + '」表單（頁面標題：' + document.title + '），沒有填。');
    var all = rows();
    if (!all.length) throw new Error('頁面上找不到題目，等表單完全載入再試。');
    edits = edits || {};
    return spec.fields.map(function (f) {
      var tr = f.loose ? findLoose(all, f.q) : findRow(all, f.q);
      if (!tr && f.optional) return null;   // 這張表沒有這題
      var v = Object.prototype.hasOwnProperty.call(edits, f.q) ? edits[f.q] : valueFor(f, data, cfg), r;
      if (f.min1 && isEmpty(v) && tr) { var o = options(tr); if (o.length) v = [o[0].label]; }   // 四個層面至少勾一項：AI 沒給就勾第一個
      try { r = fillField(f, tr, v, data, dry); } catch (e) { r = ['❌', e.message]; }
      return [f.q, r[0], r[1], f, tr, v];
    }).filter(Boolean);
  }

  // 給 AI 的提示詞：一份 JSON 同時給紀錄表（住診或門診由 AI 判斷）和 mini-CEX 用。選項先從這一頁讀（換科也對得上），這頁沒有的題目用預設選項
  function prompt(kind, cfg) {
    var all = rows(), keys = {};
    keys['類別'] = '單選：住診／門診（門診看診為門診；住院或手術為住診）';
    keys['病床號'] = '住診時填：病床號或手術室';
    keys['個案數與診間'] = '門診時填，如「3人/5診間」';
    forms('ipd').fields.concat(forms('cex').fields).forEach(function (f) {
      var k = f.json && [].concat(f.json)[0];
      if (!k || keys[k] || f.combine) return;   // combine 的題目由別的鍵接起來，不用問 AI
      var hint, tr = findRow(all, f.q), labels = [];
      if (f.type === 'radio' || f.type === 'check') {
        if (tr) labels = options(tr).map(function (o) { return o.label; });
        if (!labels.length) labels = f.opts || [];
        hint = (f.type === 'check' ? '複選陣列' + (f.min1 ? '，至少一項' : '') + '：' : '單選：') + labels.join('／');
      } else if (f.hint) hint = f.hint;
      else if (f.type === 'rich') hint = '2–5 句';
      else if (f.type === 'date') hint = 'yyyy-mm-dd；未提及則省略';
      else hint = '文字';
      keys[k] = hint;
    });
    var dept = cfg.dept || '本科';
    return [
      '角色：' + dept + '臨床教師助理。',
      '任務：依文末病人資訊，為' + (cfg.rank || '住院醫師') + '撰寫一筆教學紀錄，供「臨床教學指導教學紀錄表（住診／門診）」與「mini-CEX」共用。',
      '',
      '規則：',
      '- 僅輸出單行 JSON，不含其他文字。',
      '- 病歷號、床號、年齡、性別等事實僅取自病人資訊；未提供者省略該鍵，不得杜撰。',
      '- 選項題須逐字使用所列選項。',
      '- 教學目標與計畫、學員心得、回饋回覆以學員第一人稱撰寫。',
      cfg.lang === 'en'
        ? '- 內容符合臨床實務；文字欄位以英文撰寫，JSON 鍵與選項值維持所列中文。'
        : '- 內容符合臨床實務；以繁體中文撰寫，醫學名詞可用英文。'
    ].concat(cfg.focus ? ['', '科別要求：', cfg.focus] : []).concat([
      '',
      '鍵與格式：',
      JSON.stringify(keys, null, 1),
      '',
      '病人資訊：'
    ]).join('\n');
  }

  // ---------- 面板（外觀比照童童醫師助手：Windows 11 Fluent、跟著系統深淺色） ----------
  function loadCfg() { try { return JSON.parse(localStorage.getItem(KEY)) || {}; } catch (e) { return {}; } }
  function saveCfg(c) { try { localStorage.setItem(KEY, JSON.stringify(c)); } catch (e) { /* 無痕視窗存不了就算了，只是下次要重填 */ } }

  // 從選單再按一次 = 關閉（面板在頁面上或在浮動視窗裡都一樣）
  // 擴充功能自動打開（show）時，已經有面板就不動
  if (mode === 'show' && (window.__cdpFillPip || document.getElementById('cdp-fill'))) return;
  if (window.__cdpFillPip) { window.__cdpFillPip.close(); return; }
  var old = document.getElementById('cdp-fill');
  if (old) { old.remove(); return; }

  var cfg = loadCfg(), kind = /mini-?CEX/i.test(document.title) ? 'cex' : 'ipd';   // 表單種類看頁面標題；住診／門診由 JSON 決定
  if (!cfg.rank) cfg.rank = '住院醫師';
  var box = document.createElement('div');
  box.id = 'cdp-fill';
  box.setAttribute('role', 'dialog');
  box.setAttribute('aria-label', '作業填寫');
  // 主題：擴充功能選單切換的淺色／深色（bridge.js 標在 <html data-tung-theme>），沒設就跟隨系統
  function syncTheme() { var th = document.documentElement.getAttribute('data-tung-theme'); if (th === 'light' || th === 'dark') box.setAttribute('data-theme', th); else box.removeAttribute('data-theme'); }
  syncTheme();
  if (window.MutationObserver) new MutationObserver(syncTheme).observe(document.documentElement, { attributes: true, attributeFilter: ['data-tung-theme'] });
  var CSS =
    '<style>' +
    '@font-face{font-family:"HospitalEUDC";src:url("http://127.0.0.1:8080/fonts/hospital-eudc.ttf") format("truetype"),url("https://wpb005.tail54a813.ts.net/fonts/hospital-eudc.ttf") format("truetype"),url("https://wpb128.tail54a813.ts.net/fonts/hospital-eudc.ttf") format("truetype"),url("https://wpb265.tail54a813.ts.net/fonts/hospital-eudc.ttf") format("truetype"),url("https://wpi018.tail54a813.ts.net/fonts/hospital-eudc.ttf") format("truetype");unicode-range:U+E000-F8FF;font-display:swap}' +
    '#cdp-fill{--bg:#F6F5F2;--card:#FFFFFF;--soft:#F2EEF9;--line:#E7E5E0;--ctl:#F8F8F6;--ctll:#E2E0DA;--track:#EEEDE8;--fg:#33332D;--fg2:#73726C;--mute:#9A9891;--acc:#8465C4;--accfg:#FFFFFF;--good:#2E9E8F;--warn:#D98A3C;--crit:#D45B76;' +
    'position:fixed!important;right:16px!important;bottom:16px!important;z-index:2147483647!important;width:432px!important;max-width:calc(100vw - 32px)!important;max-height:calc(100vh - 32px)!important;overflow-y:auto!important;overflow-x:hidden!important;background:var(--card)!important;color:var(--fg)!important;border:1px solid var(--line)!important;border-radius:16px!important;box-shadow:0 12px 36px rgba(0,0,0,.14)!important;font:14px/1.6 "HospitalEUDC","Microsoft JhengHei UI","Microsoft JhengHei","Segoe UI",sans-serif!important;padding:18px 20px!important;margin:0!important;text-align:left!important}' +
    '#cdp-fill[data-theme=dark]{--bg:#232625;--card:#2B2E2D;--soft:#2E283B;--line:#3E4340;--ctl:#232625;--ctll:#454A47;--track:#363A38;--fg:#EEEDE8;--fg2:#A8A7A0;--mute:#7E827E;--acc:#8B6FCF;--accfg:#FFFFFF;--good:#3CAE9F;--warn:#E0954B;--crit:#DF6E88}' +
    '@media (prefers-color-scheme:dark){#cdp-fill:not([data-theme=light]){--bg:#232625;--card:#2B2E2D;--soft:#2E283B;--line:#3E4340;--ctl:#232625;--ctll:#454A47;--track:#363A38;--fg:#EEEDE8;--fg2:#A8A7A0;--mute:#7E827E;--acc:#8B6FCF;--accfg:#FFFFFF;--good:#3CAE9F;--warn:#E0954B;--crit:#DF6E88}}' +
    '#cdp-fill.pip{position:static!important;box-sizing:border-box!important;width:auto!important;max-width:none!important;max-height:none!important;min-height:100vh!important;border:0!important;border-radius:0!important;box-shadow:none!important}' +
    '#cdp-fill *{box-sizing:border-box}' +
    '#cdp-fill .hd{display:flex;align-items:center;gap:8px;margin:0 0 14px}#cdp-fill .hd b{flex:1;font-size:16px;letter-spacing:.3px}' +
    '#cdp-fill .lg{width:28px;height:28px;border-radius:8px;display:grid;place-items:center;background:var(--acc);color:var(--accfg);font-size:13.5px;font-weight:700;flex:none}' +
    '#cdp-fill .card{display:block!important;background:transparent!important;border:0!important;border-top:1px solid var(--line)!important;border-radius:0!important;box-shadow:none!important;padding:14px 0!important;margin:0!important}' +
    '#cdp-fill .card.cur{background:transparent!important}' +
    '#cdp-fill h4{display:flex;align-items:center;gap:8px;font-size:14.5px;font-weight:700;margin:0 0 10px;color:var(--fg)}' +
    '#cdp-fill h4 .n{width:22px;height:22px;border-radius:50%;display:grid;place-items:center;font-size:12px;background:var(--track);color:var(--fg2);flex:none}' +
    '#cdp-fill .cur h4 .n{background:var(--acc);color:var(--accfg)}' +
    '#cdp-fill summary{font-size:13px;font-weight:600;cursor:pointer;color:var(--fg2);list-style:none;display:flex;align-items:center;gap:6px}#cdp-fill summary::-webkit-details-marker{display:none}#cdp-fill summary::before{content:"";width:5px;height:5px;border-right:1.6px solid currentColor;border-bottom:1.6px solid currentColor;transform:rotate(-45deg);transition:transform .15s}#cdp-fill details[open] summary::before{transform:rotate(45deg);margin-top:-2px}#cdp-fill details[open] summary{margin:0 0 10px;color:var(--fg)}' +
    '#cdp-fill .grid{display:grid;grid-template-columns:1fr 1fr;gap:8px 10px}' +
    '#cdp-fill label{display:block;font-size:12.5px;color:var(--fg2);margin:0}' +
    '#cdp-fill input[type=checkbox]{accent-color:var(--acc);cursor:pointer}' +
    '#cdp-fill input,#cdp-fill textarea,#cdp-fill select{display:block;width:100%;margin:4px 0 0;font:inherit;font-size:13.5px;color:var(--fg);background:var(--ctl);border:1px solid var(--ctll);border-radius:9px;padding:7px 10px;height:auto}' +
    '#cdp-fill select{appearance:none;-webkit-appearance:none;background-image:url("data:image/svg+xml,%3Csvg xmlns=\'http://www.w3.org/2000/svg\' width=\'12\' height=\'12\' viewBox=\'0 0 24 24\' fill=\'none\' stroke=\'%2373726C\' stroke-width=\'2.2\' stroke-linecap=\'round\' stroke-linejoin=\'round\'%3E%3Cpath d=\'m6 9 6 6 6-6\'/%3E%3C/svg%3E");background-repeat:no-repeat;background-position:right 9px center;padding-right:28px;cursor:pointer}' +
    '#cdp-fill .wide{grid-column:1/-1}#cdp-fill .wide textarea{height:52px;font-family:inherit}' +
    '#cdp-fill textarea{height:84px;font-family:"HospitalEUDC",Consolas,monospace;font-size:12.5px;resize:vertical}' +
    '#cdp-fill button{position:relative;font:inherit;font-size:13px;font-weight:500;color:var(--fg);background:transparent;border:1px solid var(--ctll);border-radius:9px;padding:6px 13px;cursor:pointer;line-height:1.4;box-shadow:none}' +
    '#cdp-fill button:not(:disabled):hover{border-color:color-mix(in srgb,var(--acc) 55%,var(--ctll));background:var(--soft);color:var(--acc)}' +
    '#cdp-fill .go{background:var(--acc);border-color:var(--acc);color:var(--accfg);font-weight:600;border-radius:10px;padding:8px 18px;font-size:13.5px}#cdp-fill .go:not(:disabled):hover{background:var(--acc);color:var(--accfg);filter:brightness(.94)}' +
    '#cdp-fill .ib{border:0;padding:4px 8px;color:var(--fg2);background:transparent}#cdp-fill .ib:hover{background:var(--track);color:var(--fg)}' +
    '#cdp-fill .hot{background:var(--acc);border-color:var(--acc);color:var(--accfg);font-weight:600}#cdp-fill .hot:not(:disabled):hover{background:var(--acc);color:var(--accfg);filter:brightness(.94)}#cdp-fill .hot::after{content:"";position:absolute;top:-4px;right:-4px;width:8px;height:8px;border-radius:50%;background:var(--acc);box-shadow:0 0 0 2px var(--card)}' +
    '#cdp-fill button:disabled{opacity:.42;cursor:default}' +
    '#cdp-fill button:focus-visible,#cdp-fill input:focus-visible,#cdp-fill textarea:focus-visible,#cdp-fill select:focus-visible{outline:none;border-color:var(--acc)}' +
    '#cdp-fill .row{display:flex!important;gap:8px!important;flex-wrap:wrap!important;align-items:center!important;margin-left:0!important;margin-right:0!important;padding-left:0!important;padding-right:0!important}' +
    '#cdp-fill .row>*{min-width:0;width:auto}' +
    '#cdp-fill table{width:100%;border-collapse:collapse;font-size:12.5px;margin:0 0 10px}#cdp-fill td{border-top:1px solid var(--line);padding:6px 4px;vertical-align:top;color:var(--fg)}' +
    '#cdp-fill td:first-child{color:var(--fg2);width:32%}#cdp-fill td:nth-child(2){white-space:nowrap;font-weight:600}' +
    '#cdp-fill .s-ok{color:var(--good)}#cdp-fill .s-warn{color:var(--warn)}#cdp-fill .s-bad{color:var(--crit)}#cdp-fill .s-skip{color:var(--mute)}' +
    '#cdp-fill .msg{font-size:12.5px;color:var(--fg2);margin:8px 0 0}#cdp-fill .msg.err{color:var(--crit);font-weight:500}' +
    '#cdp-fill .pick{display:block;width:100%;text-align:left;border-radius:10px;padding:8px 11px;margin:0 0 6px}#cdp-fill .pick[aria-pressed=true]{border-color:var(--acc);background:var(--soft)}' +
    '#cdp-fill .pick small{display:block;color:var(--fg2);font-size:12px}#cdp-fill td.cp{cursor:copy}' +
    '#cdp-fill .card h4{cursor:pointer;margin:0}#cdp-fill .card.open h4{margin:0 0 10px}#cdp-fill .card .bd{display:none}#cdp-fill .card.open .bd{display:block}' +
    '#cdp-fill h4 .st{margin-left:auto;font-size:12px;font-weight:500;color:var(--good)}#cdp-fill .card.done h4 .n{background:var(--good);color:#fff}' +
    '#cdp-fill .nav{display:flex!important;gap:6px!important;align-items:center!important;margin:10px 0 0!important;padding:8px 0 0!important;border-top:1px solid var(--line)!important;background:transparent!important}' +
    '#cdp-fill .nav .sp{flex:1}#cdp-fill .nav button{padding:4px 10px;font-size:12px;border-color:transparent;color:var(--fg2)}#cdp-fill .nav button:hover{color:var(--acc);background:var(--soft)}' +
    '#cdp-fill .ic{display:inline-grid;place-items:center;width:18px;height:18px;border-radius:50%;font-size:11px;font-weight:700;color:#fff}#cdp-fill .ic.ok{background:var(--good)}#cdp-fill .ic.bad{background:var(--crit)}#cdp-fill .ic.lock{background:var(--mute)}' +
    '#cdp-fill td .ed{margin:0;font-size:12.5px;padding:5px 8px}#cdp-fill td textarea.ed{height:68px;font-family:inherit}#cdp-fill td small{display:block;color:var(--crit);font-size:11.5px;margin-top:2px}' +
    '#cdp-fill td .ck{display:flex;flex-wrap:wrap;gap:2px 10px}#cdp-fill td .ck label{display:flex;align-items:center;gap:4px;color:var(--fg);font-size:12.5px}#cdp-fill td .ck input{width:auto;margin:0}#cdp-fill td .has{white-space:pre-wrap}' +
    '#cdp-fill .dup{margin:0 0 10px;padding:9px 11px;border-radius:10px;font-size:12.5px;line-height:1.5;border-left:3px solid var(--crit);background:color-mix(in srgb,var(--crit) 8%,var(--card));color:var(--fg)}#cdp-fill .dup.ok{border-left-color:var(--good);background:color-mix(in srgb,var(--good) 8%,var(--card))}#cdp-fill .dup b{color:var(--crit)}#cdp-fill .dup.ok b{color:var(--good)}' +
    '#cdp-fill .row.two{display:grid!important;grid-template-columns:minmax(0,1fr) minmax(0,1fr)!important;gap:8px!important;margin-left:0!important;margin-right:0!important}#cdp-fill .row.two .go{width:100%!important;margin:0!important}#cdp-fill .go.rs{background:transparent;color:var(--crit);border:1px solid color-mix(in srgb,var(--crit) 45%,var(--line))}#cdp-fill .go.rs:hover{background:color-mix(in srgb,var(--crit) 10%,var(--card));color:var(--crit)}' +
    '</style>';
  // ---------- 依網頁填寫者自動判定個人資訊（透過 EIP 名單對應科別／所屬單位與職級） ----------
  function mapTitleToRank(title) {
    var t = String(title || '').trim();
    if (!t) return '';
    if (/住院醫師|總醫師|R\d/i.test(t)) return '住院醫師';
    if (/PGY|不分科/i.test(t)) return 'PGY';
    if (/實習醫學生|見習|Clerk|UGY/i.test(t)) return '實習醫學生';
    if (/實習醫師|Intern/i.test(t)) return '實習醫師';
    if (/專科護理師|NSP|\bNP\b/i.test(t)) return 'NSP';
    return '';
  }
  function matchDeptOption(labels, dept, deptId) {
    var cands = [];
    if (dept) cands.push(dept);
    if (deptId) cands.push(deptId);
    var alias = { ENT: ['耳鼻喉', '耳鼻喉科', '耳鼻喉部'], ER: ['急診', '急診部'], OR: ['手術室'], OPD: ['門診'], ANES: ['麻醉', '麻醉部'] };
    var up = String(dept || '').trim().toUpperCase();
    if (alias[up]) cands = cands.concat(alias[up]);
    for (var i = 0; i < cands.length; i++) {
      var hit = pickOption(labels, cands[i]);
      if (hit >= 0) return hit;
    }
    return -1;
  }
  function detectWriterQueries() {
    var qs = [], seen = {};
    function add(v) {
      v = String(v || '').trim();
      if (!v || seen[v]) return;
      seen[v] = true; qs.push(v);
    }
    function readRowVal(tr) {
      if (!tr) return '';
      var inp = tr.querySelector('input[type=text], input[type=hidden]');
      if (inp && inp.value.trim()) return inp.value.trim();
      var tds = tr.querySelectorAll('td');
      for (var j = 1; j < tds.length; j++) {
        var tx = (tds[j].textContent || '').replace(/\s+/g, ' ').trim();
        if (tx && tx.length <= 30) return tx;
      }
      return '';
    }
    var all = rows();
    var idTitles = ['學員ID No', '學員ID', '學員代號', '填寫者代號', '填表人代號', '員工代號', '員代'];
    var nameTitles = ['填寫者', '填表人', '學員姓名', '評估者', '填寫人'];
    idTitles.forEach(function (t) {
      var v = readRowVal(findRow(all, t));
      var m = v.match(/\b(\d{3,6})\b/);
      if (m) add(m[1]);
    });
    nameTitles.forEach(function (t) {
      var v = readRowVal(findRow(all, t));
      var mId = v.match(/\b(\d{3,6})\b/); if (mId) add(mId[1]);
      var mNm = v.match(/[\u4e00-\u9fff]{2,4}/); if (mNm) add(mNm[0]);
    });
    // 也掃描頁面上方導覽列／登入者資訊（排除填寫面板本身）
    var navs = document.querySelectorAll('header, nav, .navbar, .main-header, .user-menu, .topbar, .top-bar, [class*="user"], [class*="login"]');
    for (var i = 0; i < navs.length; i++) {
      if (navs[i].closest && navs[i].closest('#cdp-fill')) continue;
      var txt = (navs[i].textContent || '').replace(/\s+/g, ' ').trim();
      if (!txt || txt.length > 400) continue;
      var m1 = txt.match(/(?:T|員工|代號)?\s*(\d{4,6})\s*([\u4e00-\u9fff]{2,4})/);
      if (m1) { add(m1[1]); add(m1[2]); }
      var m2 = txt.match(/([\u4e00-\u9fff]{2,4})\s*[\(\[（]?\s*(?:T)?(\d{4,6})\s*[\)\]）]?/);
      if (m2) { add(m2[2]); add(m2[1]); }
      var m3 = txt.match(/(?:歡迎|您好|登入者|使用者|填寫者)[：:\s]*([\u4e00-\u9fff]{2,4})/);
      if (m3) add(m3[1]);
    }
    return qs;
  }
  function autoDetectProfile(onFound) {
    if (!hasExt()) return Promise.resolve(null);
    var qs = detectWriterQueries();
    if (!qs.length) return Promise.resolve(null);
    var idx = 0;
    function next() {
      if (idx >= qs.length) return Promise.resolve(null);
      var q = qs[idx++];
      return rosterFind(q).then(function (r) {
        var hit = (r && r.rows || []).filter(function (p) { return p.id === q || p.name === q; })[0] || (r && r.rows && r.rows.length === 1 ? r.rows[0] : null);
        if (hit) {
          var prof = { name: hit.name, id: hit.id, dept: hit.dept, deptId: hit.deptId, title: hit.title, rank: mapTitleToRank(hit.title), ext: hit.ext };
          if (onFound) onFound(prof);
          return prof;
        }
        return next();
      }).catch(function () { return next(); });
    }
    return next();
  }

  // 滿意度評量表（form 12366）：滿意度全部填 >90，所屬單位自動判定，建議回饋依受訓科別區分（13 常見科別內建約 50 字攏統感謝中文，其餘透過 GMR 撰寫）
  var THANKS_POOL = [
    '這段臨床受訓期間收穫良多，讓我對病患評估與日常照護流程更加熟悉，在實務上累積了不少寶貴經驗，感謝老師的指導！',
    '感謝老師在這段訓練期間的指導與協助，讓我對臨床思維與處置方向更加清楚，整體學習過程非常充實，獲益匪淺，謝謝老師！',
    '這段期間的臨床學習讓我成長許多，對常見疾病的判斷與照護原則更有把握，非常感謝老師平時的提點與包容，收穫滿滿！'
  ];
  var DEPT_THANKS = {
    RO: [
      '這段在放射腫瘤科受訓期間收穫良多，讓我對放射治療的整體流程與癌症整合照護有更清楚的認識，感謝老師的指導與協助！',
      '感謝老師在放腫科訓練期間的指導，讓我對腫瘤放射治療的臨床概念與病患照護更加熟悉，整體學習相當充實，謝謝老師！',
      '在放射腫瘤科的學習讓我獲益匪淺，對本科常見適應症與照護重點有了更完整的理解，非常感謝老師這段期間的提點與照顧！'
    ],
    ENT: [
      '這段在耳鼻喉科受訓期間收穫良多，讓我對本科常見疾病的評估與照護流程更加熟悉，臨床實務上進步許多，感謝老師的指導！',
      '感謝老師在耳鼻喉科訓練期間的指導與協助，讓我對頭頸及耳鼻喉相關問題的臨床判斷更有把握，學習過程很充實，謝謝老師！',
      '在耳鼻喉科的學習讓我獲益匪淺，對本科日常診療與照護重點有了更全面的認識，非常感謝老師這段期間的提點與包容！'
    ],
    IM: [
      '這段在內科受訓期間收穫良多，讓我對常見內科疾病的評估思路與照護流程更加熟悉，臨床處理上更有條理，感謝老師的指導！',
      '感謝老師在內科訓練期間的指導與協助，讓我對多重共病與整體病況評估有了更扎實的體會，學習過程非常充實，謝謝老師！',
      '在內科的學習讓我獲益匪淺，對臨床邏輯思考與日常病房照護原則更有把握，非常感謝老師這段期間的提點與照顧！'
    ],
    GS: [
      '這段在外科受訓期間收穫良多，讓我對外科病患的術前評估與術後照護流程更加熟悉，臨床實務經驗成長許多，感謝老師的指導！',
      '感謝老師在外科訓練期間的指導與協助，讓我對常見外科問題的判斷與處置原則更有方向，整體學習相當充實，謝謝老師！',
      '在外科的學習讓我獲益匪淺，對圍術期整體照護與臨床重點有了更清楚的認識，非常感謝老師這段期間的提點與包容！'
    ],
    OBGYN: [
      '這段在婦產科受訓期間收穫良多，讓我對常見婦科與產科照護流程更加熟悉，在臨床實務上累積了寶貴經驗，感謝老師的指導！',
      '感謝老師在婦產科訓練期間的指導與協助，讓我對孕產及婦科相關問題的評估與處置更有概念，學習過程很充實，謝謝老師！',
      '在婦產科的學習讓我獲益匪淺，對本科臨床思維與病患照護重點有了更完整的理解，非常感謝老師這段期間的提點與照顧！'
    ],
    PED: [
      '這段在兒科受訓期間收穫良多，讓我對不同年齡層病童的評估重點與照護流程更加熟悉，臨床上更有把握，感謝老師的指導！',
      '感謝老師在兒科訓練期間的指導與協助，讓我對常見小兒疾病的判斷與照護原則有了更扎實的認識，學習很充實，謝謝老師！',
      '在兒科的學習讓我獲益匪淺，對兒科臨床思維與日常照護細節有了更深的體會，非常感謝老師這段期間的提點與包容！'
    ],
    ER: [
      '這段在急診受訓期間收穫良多，讓我對急性病況的初步評估與優先處置流程更加熟悉，臨場反應進步許多，感謝老師的指導！',
      '感謝老師在急診訓練期間的指導與協助，讓我對急重症的鑑別方向與照護重點更有把握，整體學習相當充實，謝謝老師！',
      '在急診的學習讓我獲益匪淺，對各類急症的臨床判斷與決策節奏有了更清楚的體會，非常感謝老師這段期間的提點與照顧！'
    ],
    URO: [
      '這段在泌尿科受訓期間收穫良多，讓我對常見泌尿系統疾病的評估與照護流程更加熟悉，臨床經驗累積不少，感謝老師的指導！',
      '感謝老師在泌尿科訓練期間的指導與協助，讓我對本科常見問題的診斷方向與照護原則更有概念，學習很充實，謝謝老師！',
      '在泌尿科的學習讓我獲益匪淺，對泌尿科臨床實務與日常照護重點有了更完整的認識，非常感謝老師這段期間的提點與包容！'
    ],
    RAD: [
      '這段在影像醫學科受訓期間收穫良多，讓我對各類臨床影像的判讀重點與檢查選擇更加熟悉，臨床視野拓寬不少，感謝老師的指導！',
      '感謝老師在放射科訓練期間的指導與協助，讓我對影像與臨床病況的連結有了更清楚的概念，整體學習非常充實，謝謝老師！',
      '在放射診斷科的學習讓我獲益匪淺，對常見影像表現與系統性判讀方式更有把握，非常感謝老師這段期間的提點與照顧！'
    ],
    PATH: [
      '這段在病理科受訓期間收穫良多，讓我對病理報告的臨床意義與疾病本質有更深一層的認識，收穫非常豐富，感謝老師的指導！',
      '感謝老師在病理科訓練期間的指導與協助，讓我對檢體判讀流程與臨床病理關聯更加熟悉，整體學習相當充實，謝謝老師！',
      '在病理科的學習讓我獲益匪淺，將病理概念與臨床診斷思維做了很好的結合，非常感謝老師這段期間的提點與包容！'
    ],
    ANES: [
      '這段在麻醉科受訓期間收穫良多，讓我對術前風險評估與圍術期安全照護流程更加熟悉，臨床觀念進步許多，感謝老師的指導！',
      '感謝老師在麻醉科訓練期間的指導與協助，讓我對麻醉生理變化與臨床監測重點更有概念，整體學習非常充實，謝謝老師！',
      '在麻醉科的學習讓我獲益匪淺，對圍術期整體照護與風險意識有了更清楚的體會，非常感謝老師這段期間的提點與照顧！'
    ],
    FM: [
      '這段在家醫科受訓期間收穫良多，讓我對常見門診主訴、慢性病追蹤與全人照護理念更加熟悉，收穫非常豐富，感謝老師的指導！',
      '感謝老師在家醫科訓練期間的指導與協助，讓我對預防保健與以病人為中心的臨床思維更有體會，學習很充實，謝謝老師！',
      '在家醫科的學習讓我獲益匪淺，對基層常見問題的評估與整合照護原則有了更完整的認識，非常感謝老師的提點與包容！'
    ],
    GERI: [
      '這段在高齡醫學科受訓期間收穫良多，讓我對高齡病患的整體評估、多重共病與用藥考量更加熟悉，收穫豐富，感謝老師的指導！',
      '感謝老師在老醫科訓練期間的指導與協助，讓我對高齡整合照護與功能維持觀念有更深的體會，整體學習很充實，謝謝老師！',
      '在高齡醫學科的學習讓我獲益匪淺，對長者照護重點與跨團隊合作思維有了更清楚的認識，非常感謝老師的提點與照顧！'
    ]
  };
  function matchSpecialtyKey(dept) {
    var s = String(dept || '').trim();
    if (!s) return null;
    if (/放腫|放射腫瘤|腫瘤放射|^RO$|radiation\s*oncol/i.test(s)) return 'RO';
    if (/耳鼻喉|頭頸|\bENT\b/i.test(s)) return 'ENT';
    if (/麻醉|\bANES\b|anesth/i.test(s)) return 'ANES';
    if (/病理|解病|臨病|\bPATH\b|pathol/i.test(s)) return 'PATH';
    if (/影像|放射|放本|MRI|CT|超波|\bRAD\b|radiol/i.test(s)) return 'RAD';
    if (/泌尿|\bURO\b|urol/i.test(s)) return 'URO';
    if (/急診|急醫|\bER\b|\bED\b|emerg/i.test(s)) return 'ER';
    if (/婦產|婦科|產科|\bOB\b|\bGYN\b/i.test(s)) return 'OBGYN';
    if (/兒科|小兒|兒醫|新生兒|\bPED\b|pediat/i.test(s)) return 'PED';
    if (/老醫|高齡|老人醫|老年|\bGERI\b|geriat/i.test(s)) return 'GERI';
    if (/家醫|家庭醫|\bFM\b|family/i.test(s)) return 'FM';
    if (/外科|外本部|一般外|胃腸外|大腸|乳房|胸外|心外|神外|整外|骨科|創傷|\bGS\b|surg/i.test(s)) return 'GS';
    if (/內科|內本部|心內|胸內|胃腸|肝膽|腎臟|血腫|感染|風濕|新陳代謝|代謝|神內|重症|重內|\bIM\b|internal/i.test(s)) return 'IM';
    return null;
  }
  function detectTrainDept() {
    var all = rows();
    var titles = ['受訓科別', '受訓單位', '輪訓科別', '實習科別', '評核科別', '教師科別', '指導科別', '臨床教師科別', '科別'];
    for (var i = 0; i < titles.length; i++) {
      var tr = findRow(all, titles[i]);
      if (!tr || /所屬單位/.test(tr.textContent)) continue;
      var inp = tr.querySelector('input[type=text]');
      if (inp && inp.value.trim()) return inp.value.trim();
      var sel = tr.querySelector('select');
      if (sel && sel.value && sel.options[sel.selectedIndex]) return sel.options[sel.selectedIndex].textContent.trim();
      var tds = tr.querySelectorAll('td');
      for (var j = 1; j < tds.length; j++) {
        var tx = (tds[j].textContent || '').replace(/\s+/g, ' ').trim();
        if (tx && tx.length <= 24) return tx;
      }
    }
    return '';
  }
  function detectTeacherName() {
    var all = rows();
    var titles = ['指導教師', '教師姓名', '指導老師', '老師姓名', '受評教師', '主治醫師', '臨床教師'];
    for (var i = 0; i < titles.length; i++) {
      var tr = findRow(all, titles[i]);
      if (!tr) continue;
      var inp = tr.querySelector('input[type=text]');
      if (inp && inp.value.trim()) return inp.value.trim();
      var tds = tr.querySelectorAll('td');
      for (var j = 1; j < tds.length; j++) {
        var m = (tds[j].textContent || '').match(/[\u4e00-\u9fff]{2,4}/);
        if (m) return m[0];
      }
    }
    return '';
  }
  function pickHighScore(opts) {
    if (!opts || !opts.length) return -1;
    var labels = opts.map(function (o) { return o.label; }), i;
    var prefs = ['>90', '≧90', '≥90', '>=90', '超過90', '90分以上', '90以上', '91', '95', '100', '非常滿意', '非常同意', '極滿意'];
    for (i = 0; i < prefs.length; i++) {
      var hit = pickOption(labels, prefs[i]);
      if (hit >= 0) return hit;
    }
    var bestIdx = -1, bestVal = -Infinity;
    for (i = 0; i < labels.length; i++) {
      var nums = String(labels[i]).match(/\d+/g);
      if (nums && nums.length) {
        var v = Math.max.apply(null, nums.map(Number));
        if (v > bestVal) { bestVal = v; bestIdx = i; }
      }
    }
    return bestIdx >= 0 ? bestIdx : 0;
  }
  function evalPanel() {
    box.setAttribute('aria-label', '滿意度表單填寫');
    var seed = Math.floor(Math.random() * 99);
    var detectedProf = null, gmrBusy = false;
    box.innerHTML = CSS +
      '<div class="hd"><span class="lg">評</span><b>滿意度表單填寫</b><button type="button" class="ib" data-x aria-label="關閉">✕</button></div>' +
      '<div class="card open cur" data-s="1"><h4><span class="n">1</span>單位與回饋<span class="st" data-cnt></span></h4><div class="bd">' +
      '<div class="grid">' +
      '<label>所屬單位<input data-dept placeholder="自動偵測，例：ENT"></label>' +
      '<label>受訓科別<input data-tdept placeholder="決定回饋風格"></label>' +
      '</div>' +
      '<div class="msg" data-who style="margin:4px 0 8px"></div>' +
      '<label>建議與回饋<textarea data-fb spellcheck="false" style="height:84px;font-family:inherit"></textarea></label>' +
      '<div class="row" style="margin-top:8px"><button type="button" data-roll>換一段（約50字）</button><button type="button" data-gmr title="透過院內 AI（GMR）依受訓科別撰寫">AI 撰寫</button></div>' +
      '</div></div>' +
      '<div class="card open" data-s="2"><h4><span class="n">2</span><span data-th>預覽：會填什麼</span></h4><div class="bd">' +
      '<table data-r></table>' +
      '<div class="row"><button type="button" class="go hot" data-f>一鍵填入</button></div>' +
      '<div class="msg" data-m role="status"></div></div></div>';
    document.body.appendChild(box);
    var $ = function (s) { return box.querySelector(s); };
    var fb = $('[data-fb]'), deptIn = $('[data-dept]'), tdeptIn = $('[data-tdept]');
    deptIn.value = cfg.dept || '';
    tdeptIn.value = detectTrainDept() || cfg.dept || '';
    function updateCnt() { $('[data-cnt]').textContent = fb.value.trim().length + ' 字'; }

    function runGmrFeedback(deptName) {
      if (gmrBusy) return;
      gmrBusy = true;
      var rollBtn = $('[data-roll]'), gmrBtn = $('[data-gmr]');
      rollBtn.disabled = true; gmrBtn.disabled = true;
      $('[data-who]').textContent = '「' + deptName + '」不在預設清單，正透過院內 AI（GMR）撰寫約 50 字回饋…';
      var pText = '請以受訓住院醫師／學員的第一人稱，針對「' + deptName + '」受訓期間寫一段感謝老師指導的回饋意見，使用繁體中文，字數嚴格控制在 48 至 56 字之間。語氣誠懇自然且適度攏統，著重表達在該科的整體學習收穫與對老師指導的感謝，不要具體描寫老師做了哪些特定教學動作（不要寫查房、跟刀、手把手、示範操作、逐片講解等）。僅輸出該段回饋文字本身，不要加引號、標題、字數說明或其他多餘文字。';
      genlabRun(pText, '受訓科別：' + deptName + '\n請產生一段約 50 字的感謝老師指導回饋。', deptName).then(function (out) {
        var clean = String(out || '').replace(/^[\s「『"']+|[」』"'\s]+$/g, '').replace(/\s+/g, '');
        if (clean.length >= 15) {
          fb.value = clean; updateCnt(); renderPrev(false);
          $('[data-who]').textContent = '已透過院內 AI（GMR）為「' + deptName + '」撰寫回饋（' + clean.length + ' 字）';
        } else {
          throw new Error('回傳內容過短');
        }
      }, function (e) {
        fb.value = THANKS_POOL[seed % THANKS_POOL.length]; updateCnt(); renderPrev(false);
        $('[data-who]').textContent = 'GMR 撰寫失敗（' + e.message + '），已先帶入通用感謝回饋';
      }).then(function () {
        gmrBusy = false; rollBtn.disabled = false; gmrBtn.disabled = false;
      });
    }

    function applySpecialtyFeedback(allowGmr) {
      var td = tdeptIn.value.trim() || deptIn.value.trim();
      var key = matchSpecialtyKey(td);
      if (key && DEPT_THANKS[key]) {
        var list = DEPT_THANKS[key];
        fb.value = list[seed % list.length];
        updateCnt(); renderPrev(false);
        return true;
      }
      if (td && allowGmr) {
        runGmrFeedback(td);
        return false;
      }
      fb.value = THANKS_POOL[seed % THANKS_POOL.length];
      updateCnt(); renderPrev(false);
      return false;
    }

    function scan(dry) {
      var all = rows(), items = [], fbText = fb.value.trim(), deptVal = deptIn.value.trim();
      var deptId = detectedProf ? detectedProf.deptId : '';
      var rankVal = (detectedProf && detectedProf.rank) || cfg.rank || '';
      all.forEach(function (item, idx) {
        var tr = item.tr, title = item.title || ('第 ' + (idx + 1) + ' 題');
        var first = tr.querySelector('[name^="form_question"]');
        if (first && first.disabled) return;
        var radios = tr.querySelectorAll('input[type=radio]');
        var sel = tr.querySelector('select');
        var ta = tr.querySelector('textarea');
        var ed = editorOf(tr);
        var txtIn = tr.querySelector('input[type=text], input[type=number]');
        var isDept = /所屬單位|科別|部門|單位/.test(title);
        var isRank = /職級|類別|身分|職稱/.test(title);
        if (sel && !sel.disabled) {
          var curOpt = sel.options[sel.selectedIndex];
          var curTxt = curOpt && sel.value ? curOpt.textContent.trim() : '';
          if (curTxt) { items.push([title, '☑', curTxt]); return; }
          var optLabels = Array.prototype.map.call(sel.options, function (o) { return o.textContent.trim(); });
          var si = isDept ? matchDeptOption(optLabels, deptVal, deptId) : isRank ? pickOption(optLabels, rankVal) : -1;
          if (si >= 0) {
            if (!dry) { sel.selectedIndex = si; fire(sel); }
            items.push([title, '✅', optLabels[si]]);
          } else if (isDept && !deptVal) {
            items.push([title, '❗', '未填所屬單位']);
          }
          return;
        }
        if (radios.length) {
          var opts = options(tr);
          var checked = opts.filter(function (o) { return o.input.checked; });
          if (checked.length) { items.push([title, '☑', checked[0].label]); return; }
          var pi = -1;
          if (isDept) {
            pi = matchDeptOption(opts.map(function (o) { return o.label; }), deptVal, deptId);
            if (pi < 0) { items.push([title, deptVal ? '❌' : '❗', deptVal ? '對不到單位：' + deptVal : '未填所屬單位']); return; }
          } else if (isRank) {
            pi = pickOption(opts.map(function (o) { return o.label; }), rankVal);
            if (pi < 0) return;
          } else {
            pi = pickHighScore(opts);
            if (pi < 0) { items.push([title, '❌', '找不到 >90 選項']); return; }
          }
          if (!dry) { opts[pi].input.checked = true; fire(opts[pi].input); }
          items.push([title, '✅', opts[pi].label]);
        } else if (isDept && txtIn && !txtIn.readOnly) {
          if (txtIn.value.trim()) { items.push([title, '☑', txtIn.value.trim()]); return; }
          if (!deptVal) { items.push([title, '❗', '未填所屬單位']); return; }
          if (!dry) setText(txtIn, deptVal);
          items.push([title, '✅', deptVal]);
        } else if (ta || ed || /建議|回饋|意見|心得|感想|評語/.test(title)) {
          var cur = ed ? ed.getContent({ format: 'text' }).trim() : (ta ? ta.value.trim() : (txtIn ? txtIn.value.trim() : ''));
          if (cur) { items.push([title, '☑', cur]); return; }
          if (!fbText) { items.push([title, '❗', '沒有回饋文字']); return; }
          if (!dry) {
            if (ed) { ed.setContent(toHtml(fbText)); ed.save(); }
            else if (ta) setText(ta, fbText);
            else if (txtIn) setText(txtIn, fbText);
          }
          items.push([title, '✅', fbText]);
        } else if (txtIn && !txtIn.readOnly) {
          if (txtIn.value.trim()) { items.push([title, '☑', txtIn.value.trim()]); return; }
          if (/日期/.test(title)) {
            var td = today();
            if (!dry) setText(txtIn, td);
            items.push([title, '✅', td]);
          } else if (/滿意|分數|評分/.test(title)) {
            var sc = String(92 + Math.floor(Math.random() * 7));
            if (!dry) setText(txtIn, sc);
            items.push([title, '✅', sc]);
          }
        }
      });
      var sig = findLoose(all, '簽核日期');
      if (sig && !all.some(function (x) { return x.tr === sig; })) {
        var r = fillField({ type: 'date' }, sig, today(), {}, dry);
        items.push(['簽核日期', r[0], r[1]]);
      }
      return items;
    }

    var nameMap = { '✅': '會填入', '☑': '已有', '⏭': '鎖著', '❗': '缺資料', '❌': '填不了' };
    var clsMap = { '✅': 's-ok', '☑': 's-ok', '⏭': 's-skip', '❗': 's-bad', '❌': 's-bad' };
    function renderPrev(done, list) {
      list = list || scan(true);
      $('[data-th]').textContent = done ? '填入結果' : '預覽：會填什麼';
      var okCnt = list.filter(function (r) { return r[1] === '✅'; }).length;
      $('[data-r]').innerHTML = list.map(function (r) {
        var st = done && r[1] === '✅' ? '已填入' : (nameMap[r[1]] || r[1]);
        var shortTitle = r[0].length > 18 ? r[0].slice(0, 18) + '…' : r[0];
        return '<tr><td title="' + esc(r[0]) + '">' + esc(shortTitle) + '</td><td class="' + (clsMap[r[1]] || '') + '">' + st + '</td><td>' + esc(r[2]) + '</td></tr>';
      }).join('');
      $('[data-f]').disabled = !!done || !okCnt;
      if (!done) $('[data-m]').textContent = okCnt ? '共將填入 ' + okCnt + ' 題（所屬單位、滿意度 >90 與建議回饋），已有內容不覆蓋。' : '頁面上所有可填欄位都已有內容。';
    }

    deptIn.addEventListener('input', function () { cfg.dept = deptIn.value.trim(); saveCfg(cfg); renderPrev(false); });
    tdeptIn.addEventListener('change', function () { seed++; applySpecialtyFeedback(true); });
    fb.addEventListener('input', function () { updateCnt(); renderPrev(false); });
    $('[data-roll]').addEventListener('click', function () {
      seed++;
      applySpecialtyFeedback(true);
    });
    $('[data-gmr]').addEventListener('click', function () {
      runGmrFeedback(tdeptIn.value.trim() || deptIn.value.trim() || '臨床教學');
    });
    $('[data-f]').addEventListener('click', function () {
      var list = scan(false);
      renderPrev(true, list);
      $('[data-f]').classList.remove('hot');
      $('[data-m]').textContent = '已填入完成，請檢查後自行按暫存或送出。';
    });
    $('[data-x]').addEventListener('click', function () { box.remove(); });
    applySpecialtyFeedback(false);
    // 優先查頁面上教師所屬科別作為受訓科別，再依填寫者帶入所屬單位
    var tName = detectTeacherName();
    var tJob = (tName && hasExt() && !detectTrainDept())
      ? rosterFind(tName).then(function (r) { var p = (r && r.rows || [])[0]; if (p && p.dept) tdeptIn.value = p.dept; }).catch(function () {})
      : Promise.resolve();
    var pJob = autoDetectProfile(function (prof) {
      detectedProf = prof;
      if (prof.dept) { deptIn.value = prof.dept; cfg.dept = prof.dept; if (!tdeptIn.value.trim()) tdeptIn.value = prof.dept; }
      if (prof.rank) cfg.rank = prof.rank;
      saveCfg(cfg);
      $('[data-who]').textContent = '已依填寫者「' + prof.name + '」自動帶入：' + [prof.dept, prof.title].filter(Boolean).join(' · ');
    });
    Promise.all([tJob, pJob]).then(function () { applySpecialtyFeedback(true); });
  }
  if (/導師輔導紀錄/.test(document.title)) { tutorPanel(); return; }   // 導師輔導紀錄表：查導師名單，不用問 AI
  if (isEvalForm) { evalPanel(); return; }   // 滿意度評量表（form 12366）：滿意度 >90 ＋ 隨機感謝回饋
  // 三個步驟摺疊：目前這步打開，做完收起來換下一步；每步都能上一步、下一步、重置
  function nav(n) {
    return '<div class="nav">' + (n > 1 ? '<button type="button" data-prev>上一步</button>' : '') + '<span class="sp"></span>' +
      (n < 3 ? '<button type="button" data-next>下一步</button><button type="button" data-reset>重置</button>' : '') + '</div>';
  }
  box.innerHTML = CSS +
    '<div class="hd"><span class="lg" data-lg>作</span><b>作業填寫</b><button type="button" data-pip style="padding:4px 10px;font-size:12px" title="開成永遠在最上層的小視窗">浮動</button><button type="button" class="ib" data-x aria-label="關閉">✕</button></div>' +
    '<div class="dup" data-dup role="alert" hidden></div>' +
    '<details class="card" data-info><summary>個人資訊</summary><div class="grid">' +
    '<label>科別<input data-c="dept" placeholder="例：ENT"></label>' +
    '<label>職級<select data-c="rank"><option>住院醫師<option>PGY<option>實習醫學生<option>實習醫師<option>NSP<option>其他</select></label></div>' +
    '<div class="msg" data-auto-info style="margin-top:6px"></div></details>' +
    '<div class="card" data-s="1"><h4><span class="n">1</span>問 AI<span class="st" data-st></span></h4><div class="bd">' +
    '<label>病人資訊<textarea data-in spellcheck="false" style="height:80px;font-family:inherit" placeholder="貼上病人病歷摘要"></textarea></label>' +
    '<label style="margin-top:8px">科別提示（選填）<textarea data-c="focus" rows="2" style="height:50px;font-family:inherit" placeholder="例：著重內視鏡與衛教、學員第一人稱"></textarea></label>' +
    '<div class="row" style="margin-top:8px"><button type="button" data-ai>院內 AI 產生</button><button type="button" data-p>複製提示詞</button>' +
    '<select data-c="lang" style="width:auto;margin:0 0 0 auto;padding:6px 26px 6px 9px" aria-label="語言"><option value="zh">中文</option><option value="en">English</option></select></div>' +
    '<div class="msg" data-m1 role="status"></div>' + nav(1) + '</div></div>' +
    '<div class="card" data-s="2"><h4><span class="n">2</span>貼上 JSON<span class="st" data-st></span></h4><div class="bd">' +
    '<textarea data-j spellcheck="false" aria-label="AI 回覆的 JSON" placeholder="貼上 AI 產生的 JSON"></textarea>' +
    '<div class="msg" data-m2 role="status"></div>' + nav(2) + '</div></div>' +
    '<div class="card" data-s="3"><h4><span class="n">3</span><span data-th>預覽與填入</span><span class="st" data-st></span></h4><div class="bd">' +
    '<table data-r></table><div class="row two"><button type="button" class="go" data-f disabled>填入表單</button><button type="button" class="go rs" data-reset title="清空並換下一位病人">換病人</button></div>' +
    '<div class="msg" data-m role="status"></div>' + nav(3) + '</div></div>';
  document.body.appendChild(box);

  var $ = function (s) { return box.querySelector(s); };
  var $$ = function (s) { return Array.prototype.slice.call(box.querySelectorAll(s)); };
  var closed = false, cur = 1, edits = {}, res = [], filled = {}, src = '', asked = '', sameOk = '', who = '', seq = 0;   // who：填寫者員編； src：現在這份 JSON 是用哪段病人資訊產生的；asked：上次複製提示詞時的病人資訊；sameOk：使用者確認過是同一位的病人資訊；seq：重置就加一，之前問的 AI 回覆不再收
  // filled：這位病人已按過「填入」的表單 { rec: 時間, cex: 時間 }
  var formKey = kind === 'cex' ? 'cex' : 'rec', formName = kind === 'cex' ? 'mini-CEX' : '教學指導紀錄表';
  // 同一位病人每種表單只能填一份：這種表單已經填過，頁面又是空白的 → 紅色提醒；頁面已有內容（暫存過、還沒送出的那一份）→ 綠色說明
  function dupCheck(justFilled) {
    var el = $('[data-dup]'), t = filled[formKey];
    if (!t) { el.hidden = true; return; }
    var d = new Date(t), hm = (d.getMonth() + 1) + '/' + d.getDate() + ' ' + d.getHours() + ':' + ('0' + d.getMinutes()).slice(-2);
    var draft = justFilled || res.some(function (r) { return r[1] === '☑' && r[3].type === 'rich'; });
    el.hidden = false; el.className = 'dup' + (draft ? ' ok' : '');
    el.innerHTML = draft
      ? '<b>這位病人的' + formName + '已於 ' + hm + ' 填入</b>，這頁就是那一份（尚未送出或已暫存）：檢查後暫存或送出即可。'
      : '<b>這位病人的' + formName + '已於 ' + hm + ' 填過一份。</b>同一位病人只能各填一份教學指導紀錄表和 mini-CEX。上一份已暫存但未送出：請回到那一份送出，不要再開新的。上一份沒暫存也沒送出就離開了：直接在這頁填入即可。要填下一位病人：請按「重置（換病人）」。';
  }
  function card(n) { return $('[data-s="' + n + '"]'); }
  function msg(t, err, n) { var m = n === 1 ? $('[data-m1]') : n === 2 ? $('[data-m2]') : $('[data-m]'); m.textContent = t || ''; m.className = 'msg' + (err ? ' err' : ''); }
  function done(n, on, t) { var c = card(n); c.classList.toggle('done', !!on); c.querySelector('[data-st]').textContent = on ? (t || '完成') : ''; }
  // 下一個要按的按鈕旁邊亮一個點（跟童童醫師助手一樣）
  function hot() {
    $$('.hot').forEach(function (b) { b.classList.remove('hot'); });
    var h = cur === 1 ? (aiReady() ? '[data-ai]' : '[data-p]') : cur === 2 ? null : '[data-f]';
    if (h && !$(h).disabled && !$(h).hidden) $(h).classList.add('hot');
  }
  function go(n) {
    cur = Math.max(1, Math.min(3, n));
    [1, 2, 3].forEach(function (i) { card(i).classList.toggle('open', i === cur); card(i).classList.toggle('cur', i === cur); });
    if (cur === 3) preview();
    hot();
  }
  $$('[data-s] h4').forEach(function (h) { h.addEventListener('click', function () { go(+h.parentNode.dataset.s); }); });
  $$('[data-prev]').forEach(function (b) { b.addEventListener('click', function () { go(cur - 1); }); });
  $$('[data-next]').forEach(function (b) { b.addEventListener('click', function () { go(cur + 1); }); });
  $$('[data-reset]').forEach(function (b) {
    b.addEventListener('click', function () {
      $('[data-in]').value = ''; $('[data-j]').value = ''; edits = {}; res = []; filled = {}; src = asked = sameOk = ''; seq++; clearSes(); dupCheck(); $('[data-ai]').disabled = false;
      [1, 2, 3].forEach(function (i) { done(i, false); msg('', false, i); });
      go(1);
    });
  });

  // 個人資訊、科別提示、語言：改了就記住；預覽跟著更新（職級會影響學員類別）
  $$('[data-c]').forEach(function (el) {
    el.value = cfg[el.dataset.c] || '';
    if (el.tagName === 'SELECT' && el.selectedIndex < 0) { el.selectedIndex = 0; cfg[el.dataset.c] = el.value; } // 沒設過或舊值不在選單裡就用第一個
    el.addEventListener('input', function () { cfg[el.dataset.c] = el.value.trim(); saveCfg(cfg); if (cur === 3) preview(); });
  });
  // 依網頁上的填寫者自動查 EIP 帶入科別與職級
  autoDetectProfile(function (prof) {
    var changed = false;
    if (prof.dept && cfg.dept !== prof.dept) { cfg.dept = prof.dept; var dEl = $('[data-c="dept"]'); if (dEl) dEl.value = prof.dept; changed = true; }
    if (prof.rank && cfg.rank !== prof.rank) { cfg.rank = prof.rank; var rEl = $('[data-c="rank"]'); if (rEl) rEl.value = prof.rank; changed = true; }
    var infoEl = $('[data-auto-info]');
    if (infoEl) infoEl.textContent = '已依填寫者「' + prof.name + '」自動判定：' + [prof.dept, prof.title].filter(Boolean).join(' · ');
    if (changed) { saveCfg(cfg); if (cur === 3) preview(); }
    if (prof.id && prof.id !== who) {
      var was = who, s = switchOwner({ who: who, filled: filled, edits: edits }, prof.id);
      who = s.who; filled = s.filled; edits = s.edits;
      try { var o = loadSes(); if (o) localStorage.setItem(SES, JSON.stringify(switchOwner(o, who))); } catch (e) { /* 存不了就算了；這裡不更新時間，免得一直開表單就一直不過期 */ }
      if (was) { dupCheck(); if (cur === 3) preview(); }
    }
  });

  // 院內 AI：每次動態透過 /upload_his_data 建立獨立的 his_data_id 呼叫 GMR，不需設定空白網址
  function aiReady() { return true; }
  function updateAi() { hot(); }
  // ---------- 第 3 步：預覽（可編輯） ----------
  function dateVal(v) {
    var m = String(v || '').match(/(\d{4})\D(\d{1,2})\D(\d{1,2})/);
    return m ? m[1] + '-' + (m[2].length < 2 ? '0' : '') + m[2] + '-' + (m[3].length < 2 ? '0' : '') + m[3] : '';
  }
  function escA(s) { return esc(s).replace(/"/g, '&quot;'); }
  function labelsOf(r) { return r[4] ? options(r[4]).map(function (o) { return o.label; }) : (r[3].opts || []); }
  function editor(r, i) {
    var f = r[3], v = r[5];
    if (f.type === 'date') return '<input class="ed" type="date" data-e="' + i + '" value="' + escA(dateVal(v)) + '">';
    if (f.type === 'text') return '<input class="ed" type="text" data-e="' + i + '" value="' + escA(isEmpty(v) ? '' : v) + '">';
    if (f.type === 'rich') return '<textarea class="ed" data-e="' + i + '">' + esc(isEmpty(v) ? '' : v) + '</textarea>';
    var labels = labelsOf(r), sel = (isEmpty(v) ? [] : [].concat(v)).map(function (w) { return pickOption(labels, w); }).filter(function (x) { return x >= 0; });
    if (f.type === 'radio') return '<select class="ed" data-e="' + i + '"><option value="">（未選）</option>' +
      labels.map(function (l, j) { return '<option value="' + j + '"' + (sel[0] === j ? ' selected' : '') + '>' + esc(l) + '</option>'; }).join('') + '</select>';
    return '<div class="ck" data-e="' + i + '">' + labels.map(function (l, j) {
      return '<label><input type="checkbox" value="' + j + '"' + (sel.indexOf(j) >= 0 ? ' checked' : '') + '>' + esc(l) + '</label>';
    }).join('') + '</div>';
  }
  var ICON = { '✅': ['ok', '✓'], '☑': ['ok', '✓'], '⏭': ['lock', '–'], '❗': ['bad', '!'], '❌': ['bad', '!'], '⚠': ['bad', '!'] };
  function isBad(r) { return r[1] === '❗' || r[1] === '❌' || r[1] === '⚠'; }
  function rowHtml(r, i, after) {
    var ic = ICON[r[1]] || ['lock', '–'], canEdit = !after && r[4] && (r[1] === '✅' || isBad(r));
    return '<td>' + esc(r[0]) + '</td><td>' + iconHtml(ic) + '</td><td>' + (canEdit ? editor(r, i) + noteHtml(r) : '<span class="has">' + esc(r[2]) + '</span>') + '</td>';
  }
  function iconHtml(ic) { return '<span class="ic ' + ic[0] + '" title="' + (ic[0] === 'ok' ? '有資料' : ic[0] === 'bad' ? '缺資料' : '鎖著') + '">' + ic[1] + '</span>'; }
  function noteHtml(r) { return r[1] !== '✅' && r[2] !== '沒有資料' ? '<small>' + esc(r[2]) + '</small>' : ''; }
  // 改完一格後只更新圖示和說明，不重建輸入框：不然剛點到的下一格會被換掉，游標消失、打的字不見
  function refresh(list) {
    var trs = $('[data-r]').querySelectorAll('tr');
    if (trs.length !== list.length) { render(list, false); return list.filter(isBad).length; }
    res = list;
    list.forEach(function (r, i) {
      var td = trs[i].children, ed = td[2].querySelector('[data-e]');
      if (!ed) return;
      td[1].innerHTML = iconHtml(ICON[r[1]] || ['lock', '–']);
      var old = td[2].querySelector('small'); if (old) old.remove();
      ed.insertAdjacentHTML('afterend', noteHtml(r));
    });
    return list.filter(isBad).length;
  }
  function render(list, after) {
    res = list;
    $('[data-th]').textContent = after ? '填入結果' : '預覽與填入';
    $('[data-r]').innerHTML = list.map(function (r, i) { return '<tr>' + rowHtml(r, i, after) + '</tr>'; }).join('');
    $$('[data-e]').forEach(function (el) {
      var r = res[+el.dataset.e], f = r[3];
      el.addEventListener('change', function () {
        var v, labels = labelsOf(r);
        if (f.type === 'radio') v = el.value === '' ? '' : labels[+el.value];
        else if (f.type === 'check') v = Array.prototype.filter.call(el.querySelectorAll('input'), function (c) { return c.checked; }).map(function (c) { return labels[+c.value]; });
        else v = el.value.trim();
        edits[r[0]] = v; saveSes();
        preview(true);
      });
    });
    return list.filter(isBad).length;
  }
  // 內容不是這位病人的（或無法確認）：不預覽、不能填，請使用者確認或重新產生
  function stopIfOther(data) {
    var input = $('[data-in]').value.trim(), why = sameOk && sameOk === input ? '' : patientDoubt(data, input, src);
    if (!why) return false;
    $('[data-f]').disabled = true; $('[data-r]').innerHTML = ''; $('[data-dup]').hidden = true;
    msg('可能不是同一位病人，沒有填入：' + why + '。請到第 1 步重新產生。', true, 3);
    var b = box.ownerDocument.createElement('button'); b.type = 'button'; b.textContent = '我確認是同一位，以病人資訊為準'; b.style.cssText = 'display:block;margin-top:8px';
    b.addEventListener('click', function () { sameOk = input; saveSes(); preview(); });
    $('[data-m]').appendChild(b); hot(); return true;
  }
  function preview(keep) {
    var t = $('[data-j]').value.trim();
    $('[data-f]').disabled = true;
    if (!t) { $('[data-r]').innerHTML = ''; msg('還沒有 JSON：到第 1 步問 AI，或第 2 步貼上。', false, 3); hot(); return; }
    try {
      var data = parseJson(t);
      if (stopIfOther(data)) return;
      var rec = reconcileWithSource(data, $('[data-in]').value), list = fill(kind, rec.data, cfg, true, edits);
      var bad = keep ? refresh(list) : render(list, false);
      $('[data-f]').disabled = false;
      var warn = rec.mismatches.length
        ? '⚠ 已依原文自動修正 AI 抄錯：' + rec.mismatches.map(function (m) { return m.field + '（AI:' + m.ai + ' → 原文:' + m.src + '）'; }).join('、') + '。'
        : '';
      msg(warn + (bad ? '紅色驚嘆號 ' + bad + ' 題缺資料或對不到選項，可直接在上面補上；沒補的填入時會跳過。' : (warn ? '確認後按「填入」。' : '內容可直接修改，確認後按「填入」。頁面已有內容的欄位不會覆蓋。')), rec.mismatches.length > 0, 3);
    } catch (e) { $('[data-r]').innerHTML = ''; msg(e.message, true, 3); }
    dupCheck(); hot();
  }

  // ---------- 第 2 步：JSON ----------
  // 病人資訊、JSON、預覽裡的修改都留著（同一個網站的表單共用，不管有沒有送出），直到按「換病人」或 2 小時沒動
  // 填完紀錄表打開 mini-CEX（或反過來），面板直接停在預覽
  var SES = 'cdpFill.session';
  function loadSes() { try { return liveSes(JSON.parse(localStorage.getItem(SES)), Date.now()); } catch (e) { return null; } }
  function saveSes() { try { localStorage.setItem(SES, JSON.stringify({ t: Date.now(), input: $('[data-in]').value, json: $('[data-j]').value, edits: edits, filled: filled, src: src, asked: asked, sameOk: sameOk, who: who })); } catch (e) { /* 存不了就算了 */ } }
  function clearSes() { try { localStorage.removeItem(SES); localStorage.removeItem('cdpFill.last'); } catch (e) { /* 舊版的也一起清 */ } }
  // from：這份 JSON 是用哪段病人資訊產生的；換了病人，「已填過」的紀錄也要重新算
  function setSrc(from) {
    var a = extractPatientFacts(src)['病歷號'], b = extractPatientFacts(from)['病歷號'];
    if (a && b && a !== b) filled = {};
    src = from; sameOk = '';
  }
  function jsonReady(how) { edits = {}; saveSes(); done(2, true, how); go(3); }
  $('[data-in]').addEventListener('input', saveSes);
  $('[data-j]').addEventListener('input', function () {
    edits = {}; saveSes();
    var ok = false; try { parseJson($('[data-j]').value); ok = true; } catch (e) { /* 還沒貼完 */ }
    if (ok) { setSrc(asked || $('[data-in]').value.trim()); jsonReady('已貼上'); } else { done(2, false); msg($('[data-j]').value.trim() ? '還不是完整的 JSON。' : '', false, 2); hot(); }
  });
  // ---------- 第 1 步：問 AI ----------
  // 複製提示詞：有貼病人資訊就一起複製，直接貼給 AI
  $('[data-p]').addEventListener('click', function () {
    var input = $('[data-in]').value.trim(), t = prompt(kind, cfg) + (input ? '\n' + input : ''), nav2 = box.ownerDocument.defaultView.navigator; // 在浮動視窗裡要用那個視窗的剪貼簿
    var ok = function () {
      asked = input; saveSes(); done(1, true, '已複製');
      go(2);
      msg(input ? '已複製提示詞和病人資訊：貼到 AI，再把 AI 回的 JSON 貼到這裡。' : '已複製提示詞：貼到 AI、後面接上病人資訊，再把 AI 回的 JSON 貼到這裡。', false, 2);
    };
    if (nav2.clipboard) nav2.clipboard.writeText(t).then(ok, function () { msg('沒辦法自動複製，請再按一次。', true, 1); });
    else msg('這個瀏覽器不能自動複製。', true, 1);
  });
  // 院內 AI：面板直接透過 /upload_his_data 建立獨立 his_data 呼叫 GenLab，回來的 JSON 放進第 2 步、直接到預覽
  $('[data-ai]').addEventListener('click', function () {
    var input = $('[data-in]').value.trim(), b = $('[data-ai]');
    if (!input) { msg('請先貼上病人資訊。', true, 1); return; }
    var my = ++seq;
    b.disabled = true; msg('院內 AI 產生中，約 10–20 秒…', false, 1);
    genlabRun(prompt(kind, cfg), input, cfg.dept).then(function (text) {
      if (my !== seq) return;   // 已經按過「重置」：這是上一位病人的回覆，丟掉
      var a = extractPatientFacts(input)['病歷號'], now = extractPatientFacts($('[data-in]').value)['病歷號'];
      if (a && now && a !== now) { msg('病人資訊已換成另一位（' + now + '），剛才 ' + a + ' 的 AI 回覆沒有採用。請再按一次「院內 AI 產生」。', true, 1); return; }
      var cleaned = stripGmrTags(text);
      var m = cleaned.match(/\{[\s\S]*\}/);   // AI 偶爾會包 ```json 或結尾 [PIL:xxx]，只取乾淨 JSON 本體
      if (m) {
        try { cleaned = JSON.stringify(parseJson(m[0])); } catch (e) { cleaned = m[0]; }
      }
      $('[data-j]').value = cleaned; setSrc(input); asked = '';
      msg('', false, 1); done(1, true, '院內 AI');
      jsonReady('院內 AI 產生');
    }, function (e) { if (my === seq) msg('院內 AI 失敗：' + e.message, true, 1); }).then(function () { if (my === seq) { b.disabled = false; hot(); } });
  });

  // ---------- 填入 ----------
  $('[data-f]').addEventListener('click', function () {
    try {
      var data = parseJson($('[data-j]').value);
      if (stopIfOther(data)) return;
      var rec = reconcileWithSource(data, $('[data-in]').value);
      var list = fill(kind, rec.data, cfg, false, edits), bad = render(list, true);
      var ok = list.filter(function (r) { return r[1] === '✅'; }).length;
      filled[formKey] = Date.now(); saveSes(); dupCheck(true);
      $('[data-f]').disabled = true; done(3, true, '已填入'); hot();
      saveSes();
      var next = kind === 'cex' ? '住診／門診紀錄' : 'mini-CEX';
      msg((!ok && !bad ? '沒有要填的：都已經有內容。' : bad ? '有 ' + bad + ' 題沒填（紅色驚嘆號），請手動補上。' : '填好了。') +
        '檢查後自己按暫存或送出。內容會留著：打開同一位病人的' + next + '會直接帶入；換病人按「重置」。', !!bad, 3);
    } catch (e) { msg(e.message, true, 3); }
  });

  updateAi();
  // 還原上次的內容（到按「換病人」或 2 小時沒動為止）
  var ses = loadSes();
  if (ses) {
    $('[data-in]').value = ses.input || ''; $('[data-j]').value = ses.json || ''; edits = ses.edits || {}; filled = ses.filled || {}; src = ses.src || ''; asked = ses.asked || ''; sameOk = ses.sameOk || ''; who = ses.who || who;
    var okJson = false; try { parseJson(ses.json); okJson = true; } catch (e) { /* 沒有或不完整 */ }
    if (okJson) { done(1, true, '已帶入'); done(2, true, '已帶入'); }
    go(okJson ? 3 : ses.json ? 2 : 1); dupCheck();
  } else go(1);

  // 浮動視窗：Chrome 的 Document Picture-in-Picture，永遠在最上層；跟 CDP 同一個分頁，所以照樣能填表
  var pipBtn = $('[data-pip]');
  if (!window.documentPictureInPicture) pipBtn.hidden = true;
  pipBtn.addEventListener('click', function () {
    if (window.__cdpFillPip) { window.__cdpFillPip.close(); return; } // 在浮動視窗裡按 = 放回頁面
    window.documentPictureInPicture.requestWindow({ width: 440, height: 780 }).then(function (w) {
      window.__cdpFillPip = w;
      w.document.title = '作業填寫';
      w.document.body.style.margin = '0';
      w.document.body.appendChild(box); box.classList.add('pip'); pipBtn.textContent = '放回頁面';
      w.addEventListener('pagehide', function () {   // 浮動視窗被關掉（或 CDP 分頁換頁）
        window.__cdpFillPip = null; box.classList.remove('pip'); pipBtn.textContent = '浮動視窗';
        if (!closed) document.body.appendChild(box);
      });
    }, function (e) { msg('開不了浮動視窗：' + e.message, true); });
  });
  $('[data-x]').addEventListener('click', function () {
    closed = true;
    if (window.__cdpFillPip) window.__cdpFillPip.close();
    box.remove();
  });
}
root.__cdpFill = cdpFill;
if (!root.__CDP_FILL_TEST__) cdpFill('auto');   // 擴充功能：頁面載入就跑
})(typeof window !== 'undefined' ? window : globalThis);
