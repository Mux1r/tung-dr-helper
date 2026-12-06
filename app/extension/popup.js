// 擴充功能圖示的選單：打開／關閉面板（目前分頁是 CDP 或 EIP 才能按）、開啟常用網站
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
