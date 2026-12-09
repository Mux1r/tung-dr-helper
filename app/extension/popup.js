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
    func: function () { if (window.__cdpFill) window.__cdpFill('bookmark'); }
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
