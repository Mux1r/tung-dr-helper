// 童童醫師助手：作業填寫（CDP 教學表單、導師輔導紀錄表）＋導師名單（EIP 員工手機查詢）
// 兩種用法共用這一個檔：
//   1. Chrome 擴充功能（app\extension）：當 content script 跑在頁面上（world: MAIN），表單頁自動打開面板、EIP 自動下載名單
//   2. 書籤（app\cdp\install.html）：把 cdpFill 整個函式轉成 javascript: 網址，點書籤時用 'bookmark' 模式跑
// 所以 cdpFill 裡面不能用到外面的變數。
(function (root) {
function cdpFill(mode) {
  'use strict';
  var auto = mode === 'auto';   // 擴充功能自動跑：只在認得的頁面出現，不做「再點一次 = 關閉」
  var KEY = 'cdpFill.v1';
  var TEACHER_RANK = '主治醫師'; // 他指定：教師職級一律主治醫師

  // ---------- 純函式（test.js 會測） ----------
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

  // AI 回覆可能夾著 ```json 或說明文字，抓出第一個 {...}
  function parseJson(text) {
    var s = String(text || ''), a = s.indexOf('{'), b = s.lastIndexOf('}');
    if (a < 0 || b <= a) throw new Error('找不到 JSON（要有 { }）');
    var o = JSON.parse(s.slice(a, b + 1));
    if (!o || typeof o !== 'object' || Array.isArray(o)) throw new Error('JSON 要是一個物件');
    return o;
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
      { q: '教學病例之疾病診斷、處置、手術、主訴', type: 'rich', json: ['主訴', '診斷主訴'], hint: '文字，1–3 句：診斷、處置／手術、主訴' },
      { q: '教學目標與計畫', type: 'rich', json: '教學目標與計畫' },
      { q: '生理層面教學重點', type: 'check', json: '生理', opts: ['理學檢查', '相關檢驗', '鑑別診斷', '新知'] },
      { q: '心理層面教學重點', type: 'check', json: '心理', opts: ['病患或家屬參與治療決策', '心理支持', '壓力調適', '哀傷輔導'] },
      { q: '社會層面教學重點', type: 'check', json: '社會', opts: ['醫法倫', '社會醫療資源(周全性、整合性)', '家庭會議'] },
      { q: '靈性層面教學重點', type: 'check', json: '靈性', opts: ['病患或家屬參與治療決策', '宗教支持(靈性照護)', '安寧照護', '生命教育'] },
      { q: '學員心得', type: 'rich', json: '學員心得' },
      { q: '是否瞭解教師給予的回饋意見', type: 'radio', fixed: '是' },
      { q: '對於教師給予的回饋想表達的內容', type: 'rich', json: REPLY, hint: '文字，1–3 句，學員第一人稱回應老師的指導（學到什麼、之後怎麼做）；會填到紀錄表最後的回覆和 mini-CEX 的學員意見' }
    ];
    var cex = [
      { q: '學員姓名', type: 'text', cfg: 'name' },
      { q: '學員ID No', type: 'text', cfg: 'empId' },
      { q: '實施日期', type: 'date', json: ['日期', '實施日期'], dflt: 'today' },
      { q: '學員類別', type: 'radio', cfg: 'rank' },
      { q: '教師姓名', type: 'text', json: '教師姓名', hint: '文字，頁面通常已帶入，沒講就省略' },
      { q: '教師職級', type: 'radio', fixed: TEACHER_RANK },
      { q: '病人主要問題/診斷', type: 'rich', json: '病人主要問題', combine: [['主訴', '診斷主訴'], '教學目標與計畫'] },
      { q: '病歷號', type: 'text', json: '病歷號' },
      { q: '年齡', type: 'text', json: '年齡' },
      { q: '性別', type: 'text', json: '性別' },
      { q: '科別', type: 'text', cfg: 'dept' },
      { q: '病人狀態', type: 'radio', derive: 'status' },
      { q: '病情複雜度', type: 'radio', json: '病情複雜度', opts: ['低度', '中度', '高度'] },
      { q: '演練與評估重點', type: 'radio', json: '演練與評估重點', opts: ['醫療面談', '身體檢查', '其他臨床技能', '臨床判讀', '治療決定', '諮商衛教', '其他'] },
      { q: '學員意見', type: 'rich', json: REPLY },
      { q: '對此次學習評估的滿意度', type: 'radio', fixed: '≧90' }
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

  if (window.__CDP_FILL_TEST__) { window.__CDP_FILL_TEST__ = { pickOption: pickOption, parseJson: parseJson, forms: forms, today: today, valueFor: valueFor }; return; }

  // ---------- 導師名單：有擴充功能就存在擴充功能裡（bridge.js → background.js）；書籤沒有地方跨網站存，改由童童醫師助手（本機固定 port）保管 ----------
  var ROSTER = 'http://127.0.0.1:47615/roster';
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
  function rosterSave(rows) { return hasExt() ? extReq({ type: 'rosterSave', rows: rows }) : rosterReq('', { rows: rows }); }
  function rosterFind(q) { return hasExt() ? extReq({ type: 'rosterFind', q: q }) : rosterReq('/find?q=' + encodeURIComponent(q)); }
  function rosterReq(path, body) {
    var opt = { method: body ? 'POST' : 'GET', headers: { 'X-Roster': '1' } };
    if (body) { opt.headers['Content-Type'] = 'application/json'; opt.body = JSON.stringify(body); }
    return fetch(ROSTER + path, opt).then(function (r) {
      return r.json().then(function (j) { if (!r.ok) throw new Error(j.error || 'HTTP ' + r.status); return j; });
    }, function () {
      throw new Error('使用書籤時導師名單存在童童醫師助手，請先打開它再試（安裝擴充功能就不用）。第一次 Chrome 可能會問「要不要允許存取區域網路上的裝置」，請按允許。');
    });
  }

  // ---------- 院內 AI（GenLab）：頁面直接呼叫後台 API（允許任何網站呼叫，通行碼在公開的 config.json），書籤和擴充功能都不用開童童醫師助手 ----------
  // 用一筆「空白資料」（沒有匯入任何病人資料的 his_data）：每次先確認真的是空的（免得混進別人的資料），用完把 User Input 清回空白
  var GENLAB = 'https://gmr.sltung.com.tw/genlab', genlabKey = null;
  function genlabId(text) { var m = String(text || '').match(/(^|[^0-9a-f])([0-9a-f]{24})(?![0-9a-f])/); return m ? m[2] : ''; }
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
  function genlabBlank(v) {
    var full = (v.reference_documents || []).filter(function (d) { return d.title !== 'User Input' && String(d.text || '').trim().length > 50; });
    if (full.length) throw new Error('這筆院內 AI 資料不是空白的（含 ' + full.map(function (d) { return d.title; }).join('、') + '），會混進那位病人的資料。請改用沒有匯入任何資料的網址。');
    return v;
  }
  function genlabCheck(id) { return gl('/get_his_data', { his_data_id: id }).then(genlabBlank); }
  function genlabRun(id, promptText, input) {
    var docs, ui;
    return genlabCheck(id).then(function (v) {
      docs = (v.reference_documents || []).slice();
      ui = docs.filter(function (d) { return d.title === 'User Input'; })[0];
      if (!ui) { ui = { title: 'User Input', text: '' }; docs.unshift(ui); }
      return gl('/get_available_prompts', { user_id: v.user_id, medical_specialty: v.medical_specialty, generation_preset: v.generation_preset });
    }).then(function (prompts) {
      var pr = (prompts || [])[0];   // 後台照送去的提示詞全文執行，prompt_id 只要有效就好
      if (!pr) throw new Error('院內 AI 這筆資料沒有可用的提示詞。');
      ui.text = input;
      return gl('/update_his_data', { his_data_id: id, reference_documents: docs, prompt_text: promptText, prompt_id: pr._id });
    }).then(function () {
      var clear = function () { ui.text = ''; return gl('/update_his_data', { his_data_id: id, reference_documents: docs, prompt_text: '', prompt_id: '' }).then(null, function () {}); };
      return gl('/get_generative_result', { his_data_id: id, citation_enable: 0, citation_override: 0, use_default_prompt: 0, pii_annotation: 1 }, 300000)
        .then(function (out) { return clear().then(function () { return decodeHtml(String(out || '')); }); },
              function (e) { return clear().then(function () { throw e; }); });
    });
  }
  // 輸出層做了 HTML 轉義（' → &#x27;），還原成原本的字
  function decodeHtml(t) {
    var named = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ' };
    return t.replace(/&(#x[0-9a-fA-F]+|#\d+|amp|lt|gt|quot|apos|nbsp);/g, function (m, c) {
      return c[0] === '#' ? String.fromCharCode(c[1] === 'x' ? parseInt(c.slice(2), 16) : parseInt(c.slice(1), 10)) : named[c];
    });
  }

  // EIP：用「員工手機查詢」查全院（%），整份交給童童醫師助手存起來
  //   書籤：點了就下載；擴充功能：網址帶 #tung-roster（輔導紀錄表找不到導師時打開的）就自動下載、完成後關掉這頁，
  //   自己打開查詢頁則在上方放一顆「下載導師名單」
  if (location.hostname === 'eip.sltung.com.tw') {
    if (!auto) eipRoster(false);
    else if (/TEMS0001/i.test(location.search)) { if (/tung-roster/.test(location.hash)) eipRoster(true); else eipOffer(); }
    return;
  }
  // 填表頁：擴充功能只在認得的表單、而且有能填的欄位時（不是唯讀檢視）自動打開面板；表單是慢慢載入的，等最多 15 秒
  if (auto) {
    if (!/臨床教學指導|mini-?CEX|導師輔導紀錄/i.test(document.title)) return;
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
      if (confirm('這頁不是 EIP 的「員工手機查詢」。要打開它嗎？打開後再點一次書籤。')) location.href = EIP_URL;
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
      '<div class="card" data-s="2"><h4><span class="n">2</span>選導師</h4><div data-list></div><div class="row"><button type="button" data-eip>到 EIP 更新名單</button></div></div>' +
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
      return [
        ['導師姓名', p.name], ['導師代號', p.id], ['聯絡分機', p.ext]   // 對過填好的表：代號＝員工代號、分機＝手機簡碼；「導師科別/代號」是 CDP 的科別（例如 ENT），不是 EIP 的部門，不填
      ];
    };
    function show(done, res) {
      $('[data-th]').textContent = done ? '填入結果' : '預覽：會填什麼';
      if (!cur) { $('[data-r]').innerHTML = ''; $('[data-f]').disabled = true; return; }
      var all = rows();
      res = res || fields(cur).map(function (x) { return [x[0]].concat(fillField({ type: 'text' }, findRow(all, x[0]), x[1], {}, true)).concat([x[1]]); });
      var name = { '✅': done ? '已填入' : '會填入', '⏭': '略過', '❌': '填不了', '⚠': '注意' }, cls = { '✅': 's-ok', '⏭': 's-skip', '❌': 's-bad', '⚠': 's-warn' };
      $('[data-r]').innerHTML = res.map(function (r) {
        return '<tr><td>' + esc(r[0]) + '</td><td class="' + cls[r[1]] + '">' + name[r[1]] + '</td><td class="cp" title="點一下複製" data-v="' + esc(r[3] || '') + '">' + esc(r[1] === '❌' ? (r[3] || '') + '（' + r[2] + '）' : r[2]) + '</td></tr>';
      }).join('');
      $('[data-f]').disabled = !!done || !res.some(function (r) { return r[1] === '✅'; });
      if (!done) { step(3, $('[data-f]').disabled ? null : '[data-f]'); msg('[data-m]', '手機：' + (cur.mobile || '（沒有）') + '　填不了的欄位，點右邊的值可以複製。'); }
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
          $('[data-list]').innerHTML = '<div class="msg" style="margin:0 0 8px">名單裡找不到「' + esc(q) + '」。按「到 EIP 更新名單」，在那頁點書籤，回來這裡會自動重查。</div>';
          step(2, '[data-eip]');
          if (!opened) { opened = true; window.open(EIP_URL + '#tung-roster', '_blank'); }   // 找不到就直接打開 EIP（被擋就按按鈕）；有擴充功能會自動下載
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
    $('[data-eip]').addEventListener('click', function () { opened = true; window.open(EIP_URL + '#tung-roster', '_blank'); });
    window.addEventListener('focus', function () { if (box.isConnected && !cur && $('[data-q]').value.trim()) find(); });   // 從 EIP 回來自動重查
    $('[data-r]').addEventListener('click', function (e) {
      var td = e.target.closest('td.cp'); if (!td || !td.dataset.v || !navigator.clipboard) return;
      navigator.clipboard.writeText(td.dataset.v).then(function () { msg('[data-m]', '已複製「' + td.dataset.v + '」'); });
    });
    $('[data-f]').addEventListener('click', function () {
      if (!cur) return;
      var all = rows();
      var res = fields(cur).map(function (x) { var r; try { r = fillField({ type: 'text' }, findRow(all, x[0]), x[1], {}, false); } catch (e) { r = ['❌', e.message]; } return [x[0]].concat(r).concat([x[1]]); });
      show(true, res); step(0);
      msg('[data-m]', res.some(function (r) { return r[1] === '❌'; }) ? '有欄位填不了，點右邊的值複製後自己貼上。' : '填好了，檢查後自己按暫存或送出。', res.some(function (r) { return r[1] === '❌'; }));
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

  // dry = 只預覽：判斷完全一樣，但不寫進頁面
  function fillField(f, tr, value, data, dry) {
    if (!tr) return ['⚠', '找不到這題'];
    var first = tr.querySelector('[name^="form_question"]');
    if (first && first.disabled) return ['⏭', '這題現在鎖著（老師填的，或還沒輪到學員），略過'];
    if (value === undefined || value === null || value === '' || (Array.isArray(value) && !value.length)) return ['⏭', '沒有資料'];

    if (f.type === 'text' || f.type === 'date') {
      var el = tr.querySelector('input[type=text]');
      if (!el) return ['❌', '找不到輸入框'];
      if (el.value.trim()) return ['⏭', '已有內容「' + el.value.trim() + '」，不覆蓋'];
      if (!dry) setText(el, String(value));
      return ['✅', String(value)];
    }
    if (f.type === 'rich') {
      var ed = editorOf(tr), t = String(value).replace(/\s+/g, ' ');
      if (!ed) {   // 沒有編輯器的文字題：直接填框框
        var box2 = tr.querySelector('textarea, input[type=text]');
        if (!box2) return ['❌', '找不到編輯器'];
        if (box2.value.trim()) return ['⏭', '已有內容，不覆蓋'];
        if (!dry) setText(box2, String(value));
        return ['✅', t.length > 60 ? t.slice(0, 60) + '…' : t];
      }
      if (ed.getContent({ format: 'text' }).trim()) return ['⏭', '已有內容，不覆蓋'];
      if (!dry) { ed.setContent(toHtml(value)); ed.save(); }
      return ['✅', t.length > 60 ? t.slice(0, 60) + '…' : t];
    }
    var opts = options(tr), labels = opts.map(function (o) { return o.label; });
    if (opts.some(function (o) { return o.input.checked; })) return ['⏭', '已經勾過，不覆蓋'];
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

  function fill(kind, data, cfg, dry) {
    if (kind !== 'cex') kind = recKind(data); // 紀錄表：住診／門診照 JSON 的「類別」
    var spec = forms(kind);
    if (!spec.title.test(document.title)) throw new Error('這頁看起來不是「' + spec.label + '」表單（頁面標題：' + document.title + '），沒有填。');
    var all = rows();
    if (!all.length) throw new Error('頁面上找不到題目，等表單完全載入再試。');
    return spec.fields.map(function (f) {
      var r;
      try { r = fillField(f, findRow(all, f.q), valueFor(f, data, cfg), data, dry); } catch (e) { r = ['❌', e.message]; }
      return [f.q].concat(r);
    });
  }

  // 給 AI 的提示詞：一份 JSON 同時給紀錄表（住診或門診由 AI 判斷）和 mini-CEX 用。選項先從這一頁讀（換科也對得上），這頁沒有的題目用預設選項
  function prompt(kind, cfg) {
    var all = rows(), keys = {};
    keys['類別'] = '單選，擇一：住診／門診（依病人資訊判斷：門診看診的寫門診，住院或手術的寫住診）';
    keys['病床號'] = '文字，住診才寫：病床號或手術室';
    keys['個案數與診間'] = '文字，門診才寫，例如「3人/5診間」';
    forms('ipd').fields.concat(forms('cex').fields).forEach(function (f) {
      var k = f.json && [].concat(f.json)[0];
      if (!k || keys[k] || f.combine) return;   // combine 的題目由別的鍵接起來，不用問 AI
      var hint, tr = findRow(all, f.q), labels = [];
      if (f.type === 'radio' || f.type === 'check') {
        if (tr) labels = options(tr).map(function (o) { return o.label; });
        if (!labels.length) labels = f.opts || [];
        hint = (f.type === 'check' ? '陣列，可複選：' : '單選，擇一：') + labels.join('／');
      } else if (f.hint) hint = f.hint;
      else if (f.type === 'rich') hint = '文字，2–5 句';
      else if (f.type === 'date') hint = 'yyyy-mm-dd，沒講就省略（自動帶今天）';
      else hint = '文字';
      keys[k] = hint;
    });
    var dept = cfg.dept || '本科', form = '臨床教學指導教學紀錄表（住診或門診）」和搭配的「小型臨床演練與評量 mini-CEX';
    return [
      '你是' + dept + '的臨床教師助理，要幫一位' + (cfg.rank || '住院醫師') + '填醫院的兩張教學表單「' + form + '」，同一位病人，兩張共用同一份 JSON。',
      '請根據我在最後提供的病人資訊，從' + dept + '的臨床角度寫出一筆具體的教學紀錄。'
    ].concat(cfg.focus ? ['', '本科的寫法與教學重點（請遵守）：', cfg.focus] : []).concat([
      '',
      '規則：',
      '- 只輸出一行 JSON，不要其他文字。',
      '- 病歷號、床號、年齡、性別這類事實只能用我給的，沒給就省略那個鍵，絕對不要編。',
      '- 選項題的值必須逐字使用下面列出的選項文字。',
      cfg.lang === 'en'
        ? '- 內容符合臨床實際。文字欄位的內容一律用英文撰寫；JSON 的鍵和選項題的值仍逐字使用下面列出的中文原文。'
        : '- 內容符合臨床實際、繁體中文（醫學名詞可保留英文）。',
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

  // 再點一次書籤 = 關閉（面板在頁面上或在浮動視窗裡都一樣）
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
  var CSS =
    '<style>' +
    '#cdp-fill{--bg:#F5F6F8;--card:#fff;--line:rgba(27,34,48,.10);--ctl:#F5F6F8;--ctll:rgba(27,34,48,.14);--track:#E8ECF2;--fg:#1B2230;--fg2:#64708A;--mute:#8A94A8;--acc:#D9467E;--accfg:#fff;--good:#1E9E6A;--warn:#B57A08;--crit:#D6453D;' +
    'position:fixed;right:16px;bottom:16px;z-index:2147483647;width:440px;max-width:calc(100vw - 32px);max-height:calc(100vh - 32px);overflow:auto;background:var(--bg);color:var(--fg);border:1px solid var(--line);border-radius:18px;box-shadow:0 1px 2px rgba(20,30,60,.06),0 18px 44px -12px rgba(20,30,60,.30);font:15px/1.6 "Microsoft JhengHei UI","Microsoft JhengHei","Segoe UI",sans-serif;padding:14px;text-align:left}' +
    '@media (prefers-color-scheme:dark){#cdp-fill{--bg:#0B0C10;--card:#16181D;--line:rgba(255,255,255,.10);--ctl:#0B0C10;--ctll:rgba(255,255,255,.16);--track:rgba(255,255,255,.07);--fg:#EEF1F6;--fg2:#9AA3B5;--mute:#7C8597;--acc:#F483B2;--accfg:#0B0C10;--good:#4CC38A;--warn:#F2B544;--crit:#FF7468}}' +
    '#cdp-fill.pip{position:static;width:auto;max-width:none;max-height:none;min-height:100vh;border:0;border-radius:0;box-shadow:none}' +
    '#cdp-fill *{box-sizing:border-box}' +
    '#cdp-fill .hd{display:flex;align-items:center;gap:8px;margin:0 2px 12px}#cdp-fill .hd b{flex:1;font-size:19px;letter-spacing:.5px}' +
    '#cdp-fill .lg{width:32px;height:32px;border-radius:10px;display:grid;place-items:center;background:var(--acc);color:var(--accfg);font-size:15px;font-weight:700;flex:none}' +
    '#cdp-fill .card{background:var(--card);border:1px solid var(--line);border-radius:14px;padding:12px 14px;margin:0 0 10px;transition:border-color .15s,background-color .15s}' +
    '#cdp-fill .card.cur{border-color:color-mix(in srgb,var(--acc) 55%,transparent);background:color-mix(in srgb,var(--acc) 6%,var(--card))}' +
    '#cdp-fill h4{display:flex;align-items:center;gap:8px;font-size:16px;font-weight:700;margin:0 0 10px;color:var(--fg)}' +
    '#cdp-fill h4 .n{width:26px;height:26px;border-radius:50%;display:grid;place-items:center;font-size:14px;background:var(--track);color:var(--fg2);flex:none}' +
    '#cdp-fill .cur h4 .n{background:var(--acc);color:var(--accfg)}' +
    '#cdp-fill summary{font-size:15px;font-weight:700;cursor:pointer;color:var(--fg2)}#cdp-fill details[open] summary{margin:0 0 10px;color:var(--fg)}' +
    '#cdp-fill .grid{display:grid;grid-template-columns:1fr 1fr;gap:8px 10px}' +
    '#cdp-fill label{display:block;font-size:13px;color:var(--fg2);margin:0}' +
    '#cdp-fill input,#cdp-fill textarea,#cdp-fill select{display:block;width:100%;margin:3px 0 0;font:inherit;font-size:14px;color:var(--fg);background:var(--ctl);border:1px solid var(--ctll);border-radius:10px;padding:7px 10px;height:auto}' +
    '#cdp-fill .wide{grid-column:1/-1}#cdp-fill .wide textarea{height:56px;font-family:inherit}' +
    '#cdp-fill textarea{height:90px;font-family:Consolas,monospace;font-size:13px;resize:vertical}' +
    '#cdp-fill button{position:relative;font:inherit;font-size:14px;font-weight:500;color:var(--fg);background:transparent;border:1px solid var(--ctll);border-radius:999px;padding:7px 16px;cursor:pointer;line-height:1.4}' +
    '#cdp-fill button:not(:disabled):hover{border-color:var(--acc);color:var(--acc)}' +
    '#cdp-fill .go{background:var(--acc);border-color:var(--acc);color:var(--accfg);font-weight:700;border-radius:12px;padding:9px 22px;font-size:15px}#cdp-fill .go:not(:disabled):hover{color:var(--accfg);filter:brightness(1.06)}' +
    '#cdp-fill .ib{border:0;padding:6px 10px;color:var(--fg2)}' +
    '#cdp-fill .hot{box-shadow:0 0 0 3px color-mix(in srgb,var(--acc) 28%,transparent)}#cdp-fill .hot::after{content:"";position:absolute;top:-5px;right:-5px;width:10px;height:10px;border-radius:50%;background:var(--acc);box-shadow:0 0 0 3px var(--card)}' +
    '#cdp-fill button:disabled{opacity:.45;cursor:default}' +
    '#cdp-fill button:focus-visible,#cdp-fill input:focus-visible,#cdp-fill textarea:focus-visible,#cdp-fill select:focus-visible{outline:2px solid var(--acc);outline-offset:1px}' +
    '#cdp-fill .row{display:flex;gap:8px;flex-wrap:wrap;align-items:center}' +
    '#cdp-fill table{width:100%;border-collapse:collapse;font-size:13px;margin:0 0 10px}#cdp-fill td{border-top:1px solid var(--line);padding:6px 4px;vertical-align:top;color:var(--fg)}' +
    '#cdp-fill td:first-child{color:var(--fg2);width:32%}#cdp-fill td:nth-child(2){white-space:nowrap;font-weight:700}' +
    '#cdp-fill .s-ok{color:var(--good)}#cdp-fill .s-warn{color:var(--warn)}#cdp-fill .s-bad{color:var(--crit)}#cdp-fill .s-skip{color:var(--mute)}' +
    '#cdp-fill .msg{font-size:14px;color:var(--fg2);margin:8px 0 0}#cdp-fill .msg.err{color:var(--crit);font-weight:500}' +
    '#cdp-fill .pick{display:block;width:100%;text-align:left;border-radius:12px;padding:8px 12px;margin:0 0 6px}#cdp-fill .pick[aria-pressed=true]{border-color:var(--acc);background:color-mix(in srgb,var(--acc) 8%,var(--card))}' +
    '#cdp-fill .pick small{display:block;color:var(--fg2);font-size:13px}#cdp-fill td.cp{cursor:copy}' +
    '</style>';
  if (/導師輔導紀錄/.test(document.title)) { tutorPanel(); return; }   // 導師輔導紀錄表：查導師名單，不用問 AI
  box.innerHTML = CSS +
    '<div class="hd"><span class="lg">作</span><b>作業填寫</b><button type="button" data-pip title="開成永遠在最上層的小視窗">浮動視窗</button><button type="button" class="ib" data-x aria-label="關閉">✕</button></div>' +
    '<details class="card" data-info><summary>個人資訊（會記住）</summary><div class="grid">' +
    '<label>科室（mini-CEX 科別）<input data-c="dept" placeholder="例如 ENT"></label>' +
    '<label>職級（學員類別）<select data-c="rank"><option>住院醫師<option>PGY<option>實習醫學生<option>實習醫師<option>NSP<option>其他</select></label>' +
    '<label>姓名（頁面沒帶入才用）<input data-c="name"></label>' +
    '<label>工號（頁面沒帶入才用）<input data-c="empId"></label>' +
    '<label class="wide">科別提示（會加進提示詞，可不填）<textarea data-c="focus" rows="2" placeholder="例：教學重點放在內視鏡與理學檢查、術前術後衛教；心得用學員第一人稱寫"></textarea></label>' +
    '<label class="wide">院內 AI 空白資料網址（沒有匯入任何病人資料的 GenLab 網址）<input data-c="genlab" spellcheck="false" placeholder="https://gmr.sltung.com.tw/genlab/?his_data_id=…"></label><div class="msg wide" data-gmsg style="margin:0"></div></div>' +
    '</details>' +
    '<div class="card" data-s="1"><h4><span class="n">1</span>問 AI</h4>' +
    '<label>病人資訊（院內 AI 用）<textarea data-in spellcheck="false" style="height:70px;font-family:inherit" placeholder="貼上病人資訊，按「院內 AI 產生」直接產生 JSON"></textarea></label>' +
    '<div class="row" style="margin-top:8px"><button type="button" data-ai>院內 AI 產生</button><button type="button" data-p>複製 AI 提示詞</button>' +
    '<select data-c="lang" style="width:auto;margin:0 0 0 auto;padding:6px 8px" aria-label="AI 產生內容的語言" title="AI 產生內容的語言"><option value="zh">中文</option><option value="en">English</option></select></div></div>' +
    '<div class="card" data-s="2"><h4><span class="n">2</span>貼上 AI 回的 JSON</h4><textarea data-j spellcheck="false" aria-label="AI 回的 JSON"></textarea>' +
    '<div class="row" data-lastrow hidden style="margin-top:8px"><button type="button" data-last>貼上剛才的 JSON</button><span class="msg" style="margin:0" data-lastinfo></span></div></div>' +
    '<div class="card" data-s="3"><h4><span class="n">3</span><span data-th>預覽：每一題會填什麼</span></h4><table data-r></table>' +
    '<div class="row"><button type="button" class="go" data-f disabled>確認無誤，填入</button><button type="button" data-clr>清空</button></div>' +
    '<div class="msg" data-m role="status"></div></div>';
  document.body.appendChild(box);

  var $ = function (s) { return box.querySelector(s); };
  var closed = false, copied = false;
  $('[data-info]').open = !cfg.dept || !cfg.genlab;   // 第一次用才展開個人資訊
  // 空白資料網址：改完就確認一次是不是空白的
  function checkGenlab() {
    var g = $('[data-gmsg]'), id = genlabId(cfg.genlab);
    var say = function (t, err) { g.textContent = t; g.className = 'msg wide' + (err ? ' err' : ''); };
    if (!cfg.genlab) { say('「院內 AI 產生」需要這個網址；不填仍可用「複製 AI 提示詞」。'); return; }
    if (!id) { say('網址裡找不到 his_data_id。', true); return; }
    say('確認中…');
    genlabCheck(id).then(function () { say('可以使用：這筆資料是空白的。'); }, function (e) { say(e.message, true); });
  }
  // 目前這一步的卡片亮起來，下一個要按的按鈕旁邊亮一個點（跟童童醫師助手一樣）
  function stepUi(n, hot) {
    Array.prototype.forEach.call(box.querySelectorAll('[data-s]'), function (c) { c.classList.toggle('cur', +c.dataset.s === n); });
    Array.prototype.forEach.call(box.querySelectorAll('.hot'), function (b) { b.classList.remove('hot'); });
    if (hot && !$(hot).disabled) $(hot).classList.add('hot');
  }
  function msg(t, err) { var m = $('[data-m]'); m.textContent = t || ''; m.className = 'msg' + (err ? ' err' : ''); }

  Array.prototype.forEach.call(box.querySelectorAll('[data-c]'), function (el) {
    el.value = cfg[el.dataset.c] || '';
    if (el.tagName === 'SELECT' && el.selectedIndex < 0) { el.selectedIndex = 0; cfg[el.dataset.c] = el.value; } // 沒設過或舊值不在選單裡就用第一個
    el.addEventListener('input', function () { cfg[el.dataset.c] = el.value.trim(); saveCfg(cfg); preview(); });
  });
  $('[data-c="genlab"]').addEventListener('change', checkGenlab);
  checkGenlab();

  var STATE = { '✅': ['s-ok', '會填入', '已填入'], '⏭': ['s-skip', '略過', '略過'], '⚠': ['s-warn', '注意', '注意'], '❌': ['s-bad', '填不了', '填不了'] };
  function render(res, done) {
    $('[data-th]').textContent = done ? '填入結果' : '預覽：每一題會填什麼';
    $('[data-r]').innerHTML = res.map(function (r) {
      var s = STATE[r[1]] || ['', r[1], r[1]];
      return '<tr><td>' + esc(r[0]) + '</td><td class="' + s[0] + '">' + (done ? s[2] : s[1]) + '</td><td>' + esc(r[2]) + '</td></tr>';
    }).join('');
    return res.filter(function (r) { return r[1] === '❌' || r[1] === '⚠'; }).length;
  }
  // 預覽：用頁面上真正的題目和選項比對，但不寫進去；確認後才按「填入」
  // 剛才在另一張表填過的 JSON（同一個網站共用 localStorage），3 小時內可以一鍵貼上，填搭配的那張
  var LAST = 'cdpFill.last';
  function loadLast() {
    try { var o = JSON.parse(localStorage.getItem(LAST)); return o && o.json && Date.now() - o.t < 3 * 3600e3 ? o : null; } catch (e) { return null; }
  }
  function preview() {
    var t = $('[data-j]').value, last = loadLast();
    $('[data-lastrow]').hidden = !(last && !t.trim());
    if (last) $('[data-lastinfo]').textContent = Math.max(1, Math.round((Date.now() - last.t) / 60000)) + ' 分鐘前填過' + (last.kind ? '「' + forms(last.kind).label + '」' : '');
    $('[data-f]').disabled = true; $('[data-r]').innerHTML = ''; $('[data-th]').textContent = '預覽：每一題會填什麼';
    if (!t.trim()) {
      msg(last ? '要填同一位病人的搭配表單，按「貼上剛才的 JSON」；新病人就重新問 AI。' : '貼上 JSON 後，這裡會先列出每一題要填的內容。');
      if (last) stepUi(2, '[data-last]'); else stepUi(copied ? 2 : 1, copied ? null : '[data-ai]');
      return;
    }
    try {
      var bad = render(fill(kind, parseJson(t), cfg, true), false);
      $('[data-f]').disabled = false; stepUi(3, '[data-f]');
      msg(bad ? '有 ' + bad + ' 題要注意，填入時對不到的部分會跳過。' : '確認沒問題再按「填入」。已經有內容的欄位不會覆蓋。');
    } catch (e) { msg(e.message, true); stepUi(2); }
  }
  preview();

  $('[data-j]').addEventListener('input', preview);
  $('[data-clr]').addEventListener('click', function () { $('[data-j]').value = ''; preview(); });
  $('[data-last]').addEventListener('click', function () { var o = loadLast(); if (o) { $('[data-j]').value = o.json; preview(); } });
  $('[data-p]').addEventListener('click', function () {
    var t = prompt(kind, cfg), nav = box.ownerDocument.defaultView.navigator; // 在浮動視窗裡要用那個視窗的剪貼簿
    var manual = function () { $('[data-j]').value = t; preview(); msg('沒辦法自動複製，提示詞放在上面框裡，請手動複製。', true); };
    if (nav.clipboard) nav.clipboard.writeText(t).then(function () { copied = true; if (!$('[data-j]').value.trim()) stepUi(2); msg('已複製提示詞，貼到 AI 後面接上病人資訊，再把 AI 回的 JSON 貼到第 2 步。'); }, manual);
    else manual();
  });
  // 院內 AI：提示詞 + 病人資訊交給童童醫師助手，由它呼叫 GenLab（用設定的空白資料），回來的 JSON 直接放進第 2 步
  $('[data-ai]').addEventListener('click', function () {
    var input = $('[data-in]').value.trim(), b = $('[data-ai]'), id = genlabId(cfg.genlab);
    if (!id) { $('[data-info]').open = true; $('[data-c="genlab"]').focus(); msg('請先在「個人資訊」填院內 AI 空白資料網址。', true); return; }
    if (!input) { msg('請先貼上病人資訊。', true); return; }
    b.disabled = true; msg('院內 AI 產生中，約 10–20 秒…');
    genlabRun(id, prompt(kind, cfg), input).then(function (text) {
      var m = text.match(/\{[\s\S]*\}/);   // AI 偶爾會包 ```json，只取 JSON 本體
      $('[data-j]').value = m ? m[0] : text; preview();
    }, function (e) { msg('院內 AI 失敗：' + e.message, true); }).then(function () { b.disabled = false; });
  });
  $('[data-f]').addEventListener('click', function () {
    try {
      var text = $('[data-j]').value, res = fill(kind, parseJson(text), cfg, false), bad = render(res, true);
      var ok = res.filter(function (r) { return r[1] === '✅'; }).length;
      $('[data-f]').disabled = true; stepUi(0); // 改了 JSON 才能再填，避免連按
      try { localStorage.setItem(LAST, JSON.stringify({ t: Date.now(), kind: kind === 'cex' ? 'cex' : recKind(parseJson(text)), json: text })); } catch (e) { /* 存不了就算了 */ }
      var next = kind === 'cex' ? '住診／門診紀錄' : 'mini-CEX';
      msg((!ok && !bad ? '一題都沒填：都已經有內容或沒有資料。' : bad ? '有 ' + bad + ' 題要手動看一下。暫存／送出請自己按。' : '填好了，檢查後自己按暫存或送出。') +
        '同一位病人的' + next + '：打開那張表點書籤，按「貼上剛才的 JSON」。', !!bad);
    } catch (e) { msg(e.message, true); }
  });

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
if (!root.__CDP_FILL_DEFINE_ONLY && !root.__CDP_FILL_TEST__) cdpFill('auto');   // 擴充功能：頁面載入就跑
})(typeof window !== 'undefined' ? window : globalThis);
