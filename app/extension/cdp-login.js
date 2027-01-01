// 從 EIP 免帳密進職涯作業系統：跟 PMENU 右下角綠色「LEARNING」按鈕開的是同一個入口（UCLA/?apiSID=）。
// 網址帶 #synaphis-cdp 才動作。EIP 依這台電腦的 PMENU 自動登入，首頁上方連結帶有這次登入的 sid，拿它轉到新入口。
// sid 只用在這一次轉址，不存檔、不寫紀錄。
(function (root) {
  var ENTRY = 'https://tias.sltung.com.tw/VUE/UCLA/', KEY = 'synaphisCdp', WAIT = 20000;
  // 只認院內網域的連結，避免拿到別的網站的參數
  function findSid(hrefs) {
    for (var i = 0; i < hrefs.length; i++) {
      var u; try { u = new URL(hrefs[i]); } catch (e) { continue; }
      if (u.hostname !== 'drive.sltung.com.tw' || !/\/nclogin\.php$/.test(u.pathname)) continue;
      var s = u.searchParams.get('sid') || '';
      if (/^[A-Za-z0-9]{16,}$/.test(s)) return s;
    }
    return '';
  }
  function entryUrl(sid) { return sid ? ENTRY + '?apiSID=' + encodeURIComponent(sid) : ENTRY; }
  if (root.__CDP_LOGIN_TEST__) { root.__CDP_LOGIN_TEST__ = { findSid: findSid, entryUrl: entryUrl }; return; }
  if (window.top !== window) return;

  // EIP 第一次進來會自己重新整理一次，網址上的標記會不見，所以先記在這個分頁
  var now = Date.now(), until = 0;
  try {
    if (location.hash === '#synaphis-cdp') sessionStorage.setItem(KEY, String(now + WAIT));
    until = Number(sessionStorage.getItem(KEY)) || 0;
  } catch (e) { return; }
  if (until <= now) { sessionStorage.removeItem(KEY); return; }
  // 剛開 Chrome 的第一次，EIP 頁面載完時還沒有那條連結，重新載入一次才有
  var done = 0;
  (function look() {
    var sid = findSid(Array.prototype.map.call(document.querySelectorAll('a[href*="nclogin.php"]'), function (a) { return a.href; }));
    if (!sid && Date.now() < until) {
      if (document.readyState === 'complete') done = done || Date.now();
      if (done && Date.now() - done > 1500) location.replace('https://eip.sltung.com.tw/EIP/'); else setTimeout(look, 200);
      return;
    }
    sessionStorage.removeItem(KEY);
    location.replace(entryUrl(sid));   // 等不到（EIP 沒有自動登入）：到新入口自己輸入帳密
  })();
})(typeof window === 'undefined' ? globalThis : window);
