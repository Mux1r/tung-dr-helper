// 導師名單存在擴充功能裡（chrome.storage.local，只在這台電腦的這個 Chrome 設定檔），不用開童童醫師助手
// EIP 頁面下載後存進來；CDP 的導師輔導紀錄表用姓名查。頁面透過 bridge.js 轉送訊息到這裡。
function info(r) { return { count: r ? r.rows.length : 0, updated: r ? r.updated : '' }; }
function load() { return chrome.storage.local.get('roster').then(function (o) { return o.roster || null; }); }
function pad(n) { return (n < 10 ? '0' : '') + n; }

chrome.runtime.onMessage.addListener(function (req, sender, reply) {
  var url = (sender && sender.url) || '';
  var job;
  if (req && req.type === 'rosterSave') {
    job = Promise.resolve().then(function () {
      if (!/^https:\/\/eip\.sltung\.com\.tw\//.test(url)) throw new Error('名單只能從 EIP 更新');
      var rows = (req.rows || []).filter(function (p) { return p && p.name; }).map(function (p) {
        return { name: String(p.name), id: String(p.id || ''), ext: String(p.ext || ''), mobile: String(p.mobile || ''), deptId: String(p.deptId || ''), dept: String(p.dept || ''), title: String(p.title || '') };
      });
      if (rows.length < 50) throw new Error('只抓到 ' + rows.length + ' 筆，不像全院名單，沒有存（舊名單保留）');
      var d = new Date(), r = { updated: d.getFullYear() + '-' + pad(d.getMonth() + 1) + '-' + pad(d.getDate()) + ' ' + pad(d.getHours()) + ':' + pad(d.getMinutes()), rows: rows };
      return chrome.storage.local.set({ roster: r }).then(function () { return info(r); });
    });
  } else if (req && req.type === 'rosterFind') {
    job = Promise.resolve().then(function () {
      if (!/^https:\/\/cdp\.sltung\.com\.tw\//.test(url)) throw new Error('只能從職涯作業系統查詢');
      return load().then(function (r) {
        var q = String(req.q || '').replace(/\s/g, ''), rows = r ? r.rows : [], hit = [];
        if (q) {
          hit = rows.filter(function (p) { return p.name === q; });
          if (!hit.length) hit = rows.filter(function (p) { return p.name.indexOf(q) >= 0 || p.id === q; });
        }
        return { info: info(r), rows: hit.slice(0, 12) };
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