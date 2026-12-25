// 假的小幫手伺服器，只給介面測試用。資料都是自編的；POST /__ctl 可以改變它的回應
const http = require('http'), fs = require('fs'), path = require('path');
const APP = path.join(__dirname, '../..');
const FIELDS = { CC: '主訴', PI: '現病史', PH: '過去病史', PSH: '個人歷史', ROS: 'ROS', PE: 'PE', LAB: '檢查／檢驗報告', DX: '疾病診斷', PLAN: '住院診療計畫' };
const DEF = { CC: '', PI: '', PH: '', PSH: '(1) Allergy: denied\n(2) Travel: denied', ROS: 'General: no fever', PE: 'Vital signs: Body Temperature: 36.5 ℃', LAB: '', DX: '', PLAN: '' };
function state(ctl) {
  return {
    version: { app: '0.0.0', sha: 'x', label: 'v0.0.0', canRollback: false, auto: true, log: '' },
    settings: { EmpNo: '', KindIndex: 0, Reason: '值班', DayStart: '1730', DayEnd: '2400', NextStart: '0000', NextEnd: '0800' },
    kinds: ['一般加班', '值班'], shifts: { 9076: '全天班 07:30–17:30', 908: '值班隔天，中午下班 08:00–11:30', 906: '值班隔天，早上下班' },
    user: { empNo: '99999', name: '王小明', surname: '王', dept: '耳鼻喉部', title: '住院醫師', source: 'mock' },
    ocr: { available: true, enabled: false, running: false, pid: 0, targets: 'ORCLIENT,MOCLIENT' },
    pmenu: { running: true, pid: 1, empNo: '99999', exeAvailable: true, overlayEnabled: true },
    bootAuto: true, trayMode: true, task: ctl.task ? { name: ctl.task.name, running: true } : null,
    adm: { fields: FIELDS, defaults: DEF, childDefaults: DEF },
    extGuideUrl: '', extInstalled: false,
    schedule: { month: '115 年 12 月', rows: [] }
  };
}
const residents = ['甲醫師', '乙醫師', '丙醫師', '丁醫師'].map((n, i) => ({ name: n, enabled: true, code: 'R' + i }));
const mo00 = { ok: true, config: { keepExisting: true, residents, vsGroups: ['主治一', '主治二', '主治三', '主治四', '主治五'].map((n, i) => ({ label: n, names: [n], assignedR: residents[i % 4].name })) }, allocation: { rows: [], summary: [] } };
const send = (res, code, body, type) => { res.writeHead(code, { 'Content-Type': type || 'application/json; charset=utf-8', 'Cache-Control': 'no-store' }); res.end(type ? body : JSON.stringify(body)); };
// 每次呼叫都是獨立的伺服器和狀態，幾個測試可以同時跑
module.exports = () => {
  const ctl = { stateDelay: 0, codeDelay: {}, token: '', failTask: false, task: null, patients: null };
  return http.createServer((req, res) => {
    const u = new URL(req.url, 'http://x'), p = u.pathname, key = req.method + ' ' + p;
    let raw = ''; req.on('data', d => raw += d); req.on('end', () => {
      if (p === '/__ctl') { try { Object.assign(ctl, JSON.parse(raw || '{}')); } catch (e) {} return send(res, 200, { lastTask: ctl.lastTask }); }
      if (p === '/' ) return send(res, 200, fs.readFileSync(path.join(APP, 'web/index.html')), 'text/html; charset=utf-8');
      if (p.startsWith('/vendor/')) return send(res, 200, fs.readFileSync(path.join(APP, 'web/vendor', path.basename(p))), 'application/javascript; charset=utf-8');
      if (p.startsWith('/avatars/')) { const f = path.join(APP, 'web/avatars', path.basename(p)); return fs.existsSync(f) ? send(res, 200, fs.readFileSync(f), 'image/png') : send(res, 404, '', 'text/plain'); }
      if (p === '/api/bye') return send(res, 200, { ok: true });
      if (ctl.token && req.headers['x-token'] !== ctl.token) return send(res, 403, { error: '通關碼不對' });
      if (key === 'GET /api/state') return setTimeout(() => send(res, 200, state(ctl)), ctl.stateDelay);
      if (key === 'GET /api/adm/patients') return send(res, 200, ctl.patients || []);
      if (key === 'GET /api/mo00/state' || key === 'POST /api/mo00/config') return send(res, 200, mo00);
      if (key === 'GET /api/update/peek') return send(res, 200, { ok: true, latest: true, list: [] });
      if (key === 'POST /api/surgery/read') return send(res, 200, ctl.sx);
      if (key === 'GET /api/surgery/catalog') return send(res, 200, { items: [], synced: '' });
      if (key === 'GET /api/his/codes') {
        const q = u.searchParams.get('q') || '';
        const items = Array.from({ length: q === 'none' ? 0 : 80 }, (_, i) => ({ code: (q || 'A').toUpperCase() + String(1000 + i), name: '測試品項 ' + q + ' ' + i, category: '手術', price: 100 + i, selfPay: i % 3 === 0 }));
        return setTimeout(() => send(res, 200, { items, matched: items.length, total: 20000, cachedAt: '2026-12-25 08:00:00' }), ctl.codeDelay[q] || 0);
      }
      if (key === 'GET /api/task') {
        if (ctl.failTask) { if (ctl.failTask > 0) ctl.failTask--; else ctl.failTask = false; return send(res, 500, { error: '讀取工作進度失敗（模擬一次）' }); }
        const t = ctl.task; if (!t) return send(res, 200, { pos: 0, name: '', running: false, ctl: '', lines: [] });
        const pos = +u.searchParams.get('pos') || 0;
        const r = { pt: t.pt || null, pos: t.lines.length, name: t.name, running: t.running, ctl: '', lines: t.lines.slice(pos) };
        if (!t.running) ctl.task = null;
        return send(res, 200, r);
      }
      if (key === 'POST /api/adm/import') { const b = JSON.parse(raw || '{}'); return send(res, 200, b.source ? (ctl.ai || { found: { CC: 'AI主訴', PI: 'AI現病史' } }) : { CC: 'CLIP主訴' }); }
      if (key === 'GET /api/user') return send(res, 200, { empNo: '99999', name: '王小明', surname: '王', syncing: false });
      if (key === 'POST /api/task/control') { ctl.lastCtl = JSON.parse(raw).value; if (ctl.lastCtl === 'stop' && ctl.task) { ctl.task.lines.push(['STATE', 'stopped']); ctl.task.running = false; } return send(res, 200, { ok: true }); }
      if (key === 'POST /api/task') { const b = JSON.parse(raw || '{}'); ctl.lastTask = b; if (ctl.next) { ctl.task = ctl.next; ctl.task.pt = { chart: b.chart, label: b.label }; ctl.next = null; } return send(res, 200, { ok: true }); }
      return send(res, 200, { ok: true });
    });
  });
};
