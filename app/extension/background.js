// 按工具列上的擴充功能圖示 = 跟點書籤一樣：打開／關閉面板（在 EIP 就是下載導師名單）
chrome.action.onClicked.addListener(function (tab) {
  if (!tab.id || !/^https:\/\/(cdp|eip)\.sltung\.com\.tw\//.test(tab.url || '')) return;
  chrome.scripting.executeScript({
    target: { tabId: tab.id },
    world: 'MAIN',
    func: function () { if (window.__cdpFill) window.__cdpFill('bookmark'); }
  });
});
