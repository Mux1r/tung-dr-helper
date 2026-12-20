// 轉送：fill.js 跑在頁面裡（world: MAIN）碰不到 chrome.runtime，透過這支（擴充功能自己的環境）把導師名單的請求送到 background.js
// 在 <html> 標上 data-tung-ext，fill.js 看到就改用擴充功能，不連童童醫師助手
document.documentElement.setAttribute('data-tung-ext', '1');
// 主題（擴充功能選單切換）：標在 <html data-tung-theme>，面板跟著換
function tungTheme(t) {
  if (t === 'light' || t === 'dark') document.documentElement.setAttribute('data-tung-theme', t);
  else document.documentElement.removeAttribute('data-tung-theme');
}
try {
  chrome.storage.local.get('theme').then(function (o) { tungTheme(o.theme); }).catch(function () {});
  chrome.storage.onChanged.addListener(function (c, area) { if (area === 'local' && c.theme) tungTheme(c.theme.newValue); });
} catch (e) {}
window.addEventListener('message', function (e) {
  if (e.source !== window || !e.data || typeof e.data.tungReq !== 'number') return;
  var id = e.data.tungReq;
  if (!chrome.runtime || !chrome.runtime.id) {
    window.postMessage({ tungRes: id, res: { ok: false, error: '擴充功能已更新，請按 F5 重新整理此頁面' } }, location.origin);
    return;
  }
  try {
    chrome.runtime.sendMessage(e.data.req, function (res) {
      if (chrome.runtime.lastError || !res) res = { ok: false, error: '擴充功能沒有回應，請按 F5 重新整理此頁面' };
      window.postMessage({ tungRes: id, res: res }, location.origin);
    });
  } catch (err) {
    window.postMessage({ tungRes: id, res: { ok: false, error: '擴充功能已更新，請按 F5 重新整理此頁面' } }, location.origin);
  }
});
