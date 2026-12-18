// 導師名單存在擴充功能裡（chrome.storage.local，只在這台電腦的這個 Chrome 設定檔），不用開童童醫師助手
// 可直接於背景向 EIP（TEMS0001）抓取全院名單，也相容於 EIP 頁面手動下載。頁面透過 bridge.js 轉送訊息到這裡。
var EIP_START = 'https://eip.sltung.com.tw/EIP/pmenu.php?gofunc=TEMS0001';
var EIP_MAIN  = 'https://eip.sltung.com.tw/EIP/main.php?gofunc=TEMS0001';
function info(r) { return { count: r ? r.rows.length : 0, updated: r ? r.updated : '' }; }
function load() { return chrome.storage.local.get('roster').then(function (o) { return o.roster || null; }); }
function pad(n) { return (n < 10 ? '0' : '') + n; }

function decodeEntities(s) {
  var named = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ' };
  return String(s || '').replace(/&(#x[0-9a-fA-F]+|#\d+|amp|lt|gt|quot|apos|nbsp);/g, function (m, c) {
    return c[0] === '#' ? String.fromCharCode(c[1] === 'x' ? parseInt(c.slice(2), 16) : parseInt(c.slice(1), 10)) : (named[c] || m);
  });
}
function stripTags(html) { return decodeEntities(String(html || '').replace(/<[^>]+>/g, '')).replace(/\s+/g, ' ').trim(); }

function parseEipTable(html) {
  var idx = html.indexOf('手機全碼');
  if (idx < 0) throw new Error('EIP 回應中找不到名單表格（請確認位於院內網路）');
  var lower = html.toLowerCase();
  var tStart = lower.lastIndexOf('<table', idx);
  var tEnd = lower.indexOf('</table>', idx);
  if (tStart < 0 || tEnd < 0) throw new Error('無法解析 EIP 名單表格');
  var tbl = html.slice(tStart, tEnd + 8);
  var trMatches = tbl.match(/<tr\b[\s\S]*?<\/tr>/gi) || [];
  if (trMatches.length < 2) throw new Error('EIP 名單表格無資料列');
  var headCells = (trMatches[0].match(/<t[hd]\b[\s\S]*?<\/t[hd]>/gi) || []).map(stripTags);
  var col = { name: '員工姓名', id: '員工代號', ext: '手機簡碼', mobile: '手機全碼', deptId: '部門代號', dept: '部門名稱', title: '職稱' };
  var colIdx = {};
  Object.keys(col).forEach(function (k) { colIdx[k] = headCells.indexOf(col[k]); });
  var rows = [];
  for (var i = 1; i < trMatches.length; i++) {
    var cells = (trMatches[i].match(/<t[hd]\b[\s\S]*?<\/t[hd]>/gi) || []).map(stripTags);
    var o = {};
    Object.keys(colIdx).forEach(function (k) { var ci = colIdx[k]; o[k] = ci >= 0 && cells[ci] !== undefined ? cells[ci] : ''; });
    if (o.name) rows.push(o);
  }
  return rows;
}

function saveRosterRows(rawRows) {
  var rows = (rawRows || []).filter(function (p) { return p && p.name; }).map(function (p) {
    return { name: String(p.name), id: String(p.id || ''), ext: String(p.ext || ''), mobile: String(p.mobile || ''), deptId: String(p.deptId || ''), dept: String(p.dept || ''), title: String(p.title || '') };
  });
  if (rows.length < 50) throw new Error('只抓到 ' + rows.length + ' 筆，不像全院名單，沒有存（舊名單保留）');
  var d = new Date(), r = { updated: d.getFullYear() + '-' + pad(d.getMonth() + 1) + '-' + pad(d.getDate()) + ' ' + pad(d.getHours()) + ':' + pad(d.getMinutes()), rows: rows };
  return chrome.storage.local.set({ roster: r }).then(function () { return info(r); });
}

var inflightFetch = null;
function fetchEipRoster() {
  if (inflightFetch) return inflightFetch;
  inflightFetch = (function () {
    // 1. 走完 pmenu.php 的 META REFRESH 建立 EIP session cookie
    var step = function (url, hops) {
      return fetch(url, { credentials: 'include', cache: 'no-store' }).then(function (r) { return r.text(); }).then(function (html) {
        var m = html.match(/HTTP-EQUIV=['"]?REFRESH['"]?[^>]+URL=([^'">\s]+)/i);
        if (m && hops < 6) {
          var next = new URL(m[1], url).href;
          return step(next, hops + 1);
        }
        return html;
      });
    };
    return step(EIP_START, 0).then(function () {
      // 2. 取得員工手機查詢表單欄位
      return fetch(EIP_MAIN, { credentials: 'include', cache: 'no-store' }).then(function (r) { return r.text(); });
    }).then(function (formHtml) {
      var fd = new URLSearchParams();
      var tags = formHtml.match(/<input\b[^>]*>/gi) || [];
      tags.forEach(function (tag) {
        var nm = tag.match(/\bname=['"]?([^'">\s]+)/i);
        if (!nm) return;
        var vm = tag.match(/\bvalue=['"]([^'"]*)['"]/i);
        fd.set(nm[1], vm ? decodeEntities(vm[1]) : '');
      });
      ['searchA', 'searchB', 'searchC', 'searchD'].forEach(function (k) { fd.set(k, ''); });
      fd.set('searchTyp', 'E'); fd.set('searchE', '%');
      if (fd.has('search')) fd.set('dc_hidden_frm', 'search');
      // 3. POST 查全院名單
      return fetch(EIP_MAIN, { method: 'POST', body: fd, credentials: 'include', cache: 'no-store' }).then(function (r) { return r.text(); });
    }).then(function (resultHtml) {
      return saveRosterRows(parseEipTable(resultHtml));
    });
  })().finally(function () { inflightFetch = null; });
  return inflightFetch;
}

chrome.runtime.onMessage.addListener(function (req, sender, reply) {
  var url = (sender && sender.url) || '';
  var job;
  if (req && req.type === 'rosterSave') {
    job = Promise.resolve().then(function () {
      if (!/^https:\/\/eip\.sltung\.com\.tw\//.test(url)) throw new Error('名單只能從 EIP 更新');
      return saveRosterRows(req.rows);
    });
  } else if (req && req.type === 'rosterFetch') {
    job = Promise.resolve().then(function () {
      if (!/^(https:\/\/(cdp|eip)\.sltung\.com\.tw\/|chrome-extension:\/\/)/.test(url)) throw new Error('不允許的來源');
      return fetchEipRoster();
    });
  } else if (req && req.type === 'rosterFind') {
    job = Promise.resolve().then(function () {
      if (!/^https:\/\/cdp\.sltung\.com\.tw\//.test(url)) throw new Error('只能從職涯作業系統查詢');
      return load().then(function (r) {
        var ensure = (r && r.rows && r.rows.length) ? Promise.resolve(r) : fetchEipRoster().then(function () { return load(); }).catch(function () { return r; });
        return ensure.then(function (cur) {
          var q = String(req.q || '').replace(/\s/g, ''), rows = cur ? cur.rows : [], hit = [];
          if (q) {
            hit = rows.filter(function (p) { return p.name === q; });
            if (!hit.length) hit = rows.filter(function (p) { return p.name.indexOf(q) >= 0 || p.id === q; });
          }
          return { info: info(cur), rows: hit.slice(0, 12) };
        });
      });
    });
  } else return false;
  job.then(function (v) { reply({ ok: true, value: v }); }, function (e) { reply({ ok: false, error: e.message }); });
  return true;   // 非同步回覆
});

// 自動套用更新：資料夾裡的檔案被換新（童童醫師助手更新 app\extension，或解壓縮覆蓋）就自己重新載入，不用到 chrome://extensions 按 ↻。
// 每 5 分鐘看一次資料夾裡 manifest.json 的版本（Chrome 直接讀磁碟上的檔案）；發現較新的先等 1 分鐘（檔案可能還在複製）再確認。
// 開著職涯作業系統或 EIP 的分頁時先不重新載入（會讓頁面上的面板斷線），等分頁關掉再套用。
function newerVer(a, b) {
  a = String(a).split('.').map(Number); b = String(b).split('.').map(Number);
  for (var i = 0; i < 3; i++) { if ((a[i] || 0) !== (b[i] || 0)) return (a[i] || 0) > (b[i] || 0); }
  return false;
}
function diskVersion() { return fetch(chrome.runtime.getURL('manifest.json'), { cache: 'no-store' }).then(function (r) { return r.json(); }).then(function (m) { return m.version; }); }
function checkDisk() {
  diskVersion().then(function (v) {
    if (!newerVer(v, chrome.runtime.getManifest().version)) return;
    chrome.storage.local.get('diskSeen').then(function (o) {
      if (o.diskSeen !== v) { chrome.storage.local.set({ diskSeen: v }); chrome.alarms.create('diskReload', { delayInMinutes: 1 }); return; }
      chrome.tabs.query({ url: ['https://cdp.sltung.com.tw/*', 'https://eip.sltung.com.tw/*'] }).then(function (tabs) {
        if (!tabs.length) chrome.runtime.reload();   // 有分頁開著就等下一次檢查
      });
    });
  }).catch(function () {});
}
chrome.alarms.create('diskCheck', { periodInMinutes: 5 });
chrome.alarms.onAlarm.addListener(function (a) { if (a.name === 'diskCheck' || a.name === 'diskReload') checkDisk(); });
chrome.runtime.onStartup.addListener(checkDisk);
checkDisk();