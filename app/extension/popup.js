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

// 新版檢查：比對 GitHub 上的 manifest.json 版本；有新版就出現「有新版」，按了下載壓縮檔（解壓縮覆蓋同一個資料夾，再按選單的「重新載入」）
var REPO = 'Mux1r/tung-dr-helper', ZIP = 'https://github.com/' + REPO + '/releases/download/extension/tung-cdp-extension.zip';
var mine = chrome.runtime.getManifest().version;
document.getElementById('ver').textContent = 'v' + mine;
function newer(a, b) {
  a = a.split('.').map(Number); b = b.split('.').map(Number);
  for (var i = 0; i < 3; i++) { if ((a[i] || 0) !== (b[i] || 0)) return (a[i] || 0) > (b[i] || 0); }
  return false;
}
fetch('https://raw.githubusercontent.com/' + REPO + '/main/app/extension/manifest.json', { cache: 'no-store' })
  .then(function (r) { return r.json(); })
  .then(function (m) {
    if (!m.version || !newer(m.version, mine)) return;
    var b = document.getElementById('upd');
    document.getElementById('updText').textContent = '有新版 v' + m.version + '：下載';
    b.hidden = false;
    b.addEventListener('click', function () { chrome.storage.local.set({ updPending: m.version }); chrome.tabs.create({ url: ZIP }); window.close(); });
  }, function () { /* 連不上 GitHub 就不檢查 */ });

// 更新：按「有新版」下載後，選單出現「重新載入」；解壓縮覆蓋同一個資料夾後按它就套用新版（不用再到 chrome://extensions 按 ↻）
chrome.storage.local.get('updPending').then(function (o) {
  var want = o.updPending;
  if (!want) return;
  if (!newer(want, mine)) { chrome.storage.local.remove('updPending'); return; }   // 已經是新版了
  document.getElementById('reloadText').firstChild.textContent = '重新載入（套用 v' + want + '）';
  var r = document.getElementById('reload'); r.hidden = false;
  r.addEventListener('click', function () { chrome.runtime.reload(); });   // 從資料夾重新讀檔；檔案還沒覆蓋的話版本不變，按鈕會留著
});