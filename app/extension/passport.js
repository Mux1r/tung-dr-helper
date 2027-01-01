// 進到院內「快速連結」頁（UCLA）後，自動按「學習護照」進職涯作業系統。
// 只在網址帶 #tdh-passport 時動作（童童醫師助手的按鈕、擴充功能選單會帶）；自己開這一頁不受影響。
// 按鈕原本是先開新分頁再送出登入表單；不是使用者親手按的會被 Chrome 擋掉新分頁，所以改成在這一頁送出。
// world: MAIN，才能換掉這一頁的 window.open。還沒登入時會等使用者自己登入完再按。
(function () {
  if (location.hash !== '#tdh-passport') return;
  var tries = 0, until = Date.now() + 10 * 60 * 1000;
  var timer = setInterval(function () {
    if (Date.now() > until) { clearInterval(timer); return; }
    var b = document.querySelector('button[aria-label*="學習護照"]');
    if (!b) return;
    var open = window.open, used = false;
    window.open = function () { used = true; return { document: document, opener: null, closed: false, close: function () {} }; };
    try { b.click(); } finally { window.open = open; }
    if (used || ++tries >= 10) {   // 按了沒反應（頁面還沒準備好）就再試，最多 10 次
      clearInterval(timer);
      history.replaceState(history.state, '', location.pathname + location.search);   // 按「上一頁」回來不再自動跳
    }
  }, 300);
})();
