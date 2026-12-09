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
