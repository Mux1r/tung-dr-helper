// 擴充功能圖示的選單：打開／關閉面板（目前分頁是 CDP 或 EIP 才能按）、開啟常用網站、切換主題
var panel = document.getElementById('panel'), tabId = null;
panel.disabled = true;
chrome.tabs.query({ active: true, currentWindow: true }, function (tabs) {
  var t = tabs && tabs[0];
  if (t && t.id && /^https:\/\/(cdp|eip)\.sltung\.com\.tw\//.test(t.url || '')) {
    tabId = t.id; panel.disabled = false;
    document.getElementById('panelHint').textContent = /^https:\/\/eip\./.test(t.url) ? '在 EIP：下載導師名單' : '在目前的 CDP 頁面';
  }
});
panel.addEventListener('click', function () {
  if (tabId === null) return;
  chrome.scripting.executeScript({
    target: { tabId: tabId },
    world: 'MAIN',
    func: function () { if (window.__cdpFill) window.__cdpFill('toggle'); }
  }, function () { window.close(); });
});
Array.prototype.forEach.call(document.querySelectorAll('[data-url]'), function (b) {
  b.addEventListener('click', function () { chrome.tabs.create({ url: b.dataset.url }); window.close(); });
});
// 職涯系統：院內從 EIP 免帳密進去；院外連不到 EIP（3 秒）就開職涯作業系統自己登入
document.getElementById('cdpSite').addEventListener('click', function () {
  this.disabled = true;
  var open = function (url) { chrome.tabs.create({ url: url }); window.close(); };
  fetch('https://eip.sltung.com.tw/EIP/', { method: 'HEAD', cache: 'no-store', signal: AbortSignal.timeout(3000) })
    .then(function (r) { if (!r.ok) throw new Error(r.status); open('https://eip.sltung.com.tw/EIP/#synaphis-cdp'); })
    .catch(function () { open('https://cdp.sltung.com.tw/'); });
});

var syncBtn = document.getElementById('syncRoster'), syncTxt = document.getElementById('syncRosterText');
if (syncBtn) {
  syncBtn.addEventListener('click', function () {
    syncBtn.disabled = true; syncTxt.textContent = '更新中…';
    chrome.runtime.sendMessage({ type: 'rosterFetch' }, function (res) {
      syncBtn.disabled = false;
      if (chrome.runtime.lastError || !res || !res.ok) {
        syncTxt.textContent = '更新失敗';
        syncBtn.title = (chrome.runtime.lastError && chrome.runtime.lastError.message) || (res && res.error) || '無法連線 EIP';
      } else {
        syncTxt.textContent = '已更新 ' + res.value.count + ' 人';
        syncBtn.title = '最後更新：' + res.value.updated;
      }
    });
  });
}

// 主題：跟隨系統 → 淺色 → 深色；存在擴充功能裡，填寫面板也跟著換（bridge.js 轉給頁面）
var THEMES = ['system', 'light', 'dark'], NAMES = { system: '系統', light: '淺色', dark: '深色' };
function applyTheme(t) {
  if (t === 'system') document.documentElement.removeAttribute('data-theme'); else document.documentElement.setAttribute('data-theme', t);
  document.getElementById('themeText').textContent = '主題：' + NAMES[t];
}
chrome.storage.local.get('theme').then(function (o) {
  var cur = THEMES.indexOf(o.theme) >= 0 ? o.theme : 'system';
  applyTheme(cur);
  document.getElementById('theme').addEventListener('click', function () {
    cur = THEMES[(THEMES.indexOf(cur) + 1) % THEMES.length];
    applyTheme(cur);
    chrome.storage.local.set({ theme: cur });
  });
});

// 更新有兩種來源：
//   1. 資料夾的檔案已經換新（童童醫師助手自動更新 app\extension，或自己解壓縮覆蓋）→ 背景會自己重新載入；選單也直接出現「重新載入」
//   2. 用壓縮檔裝的（資料夾裡有 GitHub Actions 打包時放的 release.json）→ GitHub 上有新版時出現「有新版：下載」
//      童童醫師助手的資料夾沒有 release.json，不顯示下載（檔案由童童醫師助手更新）
var REPO = 'Mux1r/tung-dr-helper', ZIP = 'https://github.com/' + REPO + '/releases/download/extension/tung-cdp-extension.zip';
var mine = chrome.runtime.getManifest().version;
document.getElementById('ver').textContent = 'v' + mine;
function newer(a, b) {
  a = a.split('.').map(Number); b = b.split('.').map(Number);
  for (var i = 0; i < 3; i++) { if ((a[i] || 0) !== (b[i] || 0)) return (a[i] || 0) > (b[i] || 0); }
  return false;
}
function getJson(url) { return fetch(url, { cache: 'no-store' }).then(function (r) { if (!r.ok) throw new Error(r.status); return r.json(); }); }
getJson(chrome.runtime.getURL('manifest.json')).then(function (disk) {
  if (newer(disk.version, mine)) {   // 檔案已換新、還沒套用
    document.getElementById('reloadText').firstChild.textContent = '重新載入（套用 v' + disk.version + '）';
    var r = document.getElementById('reload'); r.hidden = false;
    r.addEventListener('click', function () { chrome.runtime.reload(); });
    return;
  }
  return getJson(chrome.runtime.getURL('release.json')).then(function () {
    return getJson('https://raw.githubusercontent.com/' + REPO + '/main/app/extension/manifest.json').then(function (m) {
      if (!m.version || !newer(m.version, mine)) return;
      var b = document.getElementById('upd');
      document.getElementById('updText').textContent = '有新版 v' + m.version + '：下載';
      b.hidden = false;
      b.addEventListener('click', function () { chrome.tabs.create({ url: ZIP }); window.close(); });
    });
  });
}).catch(function () { /* 沒有 release.json（童童醫師助手的資料夾）或連不上 GitHub：不顯示下載 */ });