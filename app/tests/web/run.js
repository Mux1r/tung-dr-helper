// 網頁和作業填寫擴充功能的操作測試：node app\\tests\\web\\run.js（需要 Chrome 和 Node.js 22 以上）
// 用獨立的無介面 Chrome（暫存設定檔）連到假的小幫手和假的作業頁，不會碰真的系統；有失敗結束碼就是 1
const { spawn } = require('child_process'), fs = require('fs'), os = require('os'), path = require('path');
const CHROME = [process.env.ProgramFiles, process.env['ProgramFiles(x86)'], process.env.LOCALAPPDATA].map(d => path.join(d || '', 'Google/Chrome/Application/chrome.exe')).find(f => fs.existsSync(f));
const sleep = ms => new Promise(r => setTimeout(r, ms));
const listen = srv => new Promise(ok => srv.listen(0, '127.0.0.1', () => ok('http://127.0.0.1:' + srv.address().port)));
const A = { chart: '1111111', name: '測試甲', label: '1111111 測試甲' }, B = { chart: '2222222', name: '測試乙', label: '2222222 測試乙' };

// 開一個 Chrome，跑完就關掉並刪除設定檔
async function withChrome(work) {
  const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'tdh-web-'));
  const cp = spawn(CHROME, ['--headless=new', '--user-data-dir=' + profile, '--remote-debugging-port=0', '--no-first-run', '--no-default-browser-check', '--disable-extensions', '--disable-sync', '--disable-component-update', '--disable-background-networking', '--disable-gpu', '--disable-features=CalculateNativeWinOcclusion', '--window-size=1120,780', 'about:blank'], { stdio: 'ignore' });
  const gone = new Promise(ok => cp.on('exit', ok));
  let browser;
  try {
    let port; for (let i = 0; i < 80 && !port; i++) { await sleep(250); try { port = fs.readFileSync(path.join(profile, 'DevToolsActivePort'), 'utf8').split('\n')[0].trim(); } catch (e) {} }
    if (!port) throw new Error('Chrome 沒有啟動');
    const at = p => fetch('http://127.0.0.1:' + port + p).then(r => r.json());
    const connect = url => new Promise((ok, no) => {
      const ws = new WebSocket(url), wait = new Map(); let id = 0;
      ws.onopen = () => ok({ send: (m, p) => new Promise((a, b) => { wait.set(++id, [a, b]); ws.send(JSON.stringify({ id, method: m, params: p || {} })); }) });
      ws.onerror = no;
      ws.onmessage = e => { const d = JSON.parse(e.data), w = wait.get(d.id); if (!w) return; wait.delete(d.id); d.error ? w[1](new Error(d.error.message)) : w[0](d.result); };
    });
    browser = await connect((await at('/json/version')).webSocketDebuggerUrl);
    const pg = await connect((await at('/json')).find(t => t.type === 'page').webSocketDebuggerUrl);
    await pg.send('Page.enable');
    const ev = async x => { const r = await pg.send('Runtime.evaluate', { expression: '(async()=>{' + x + '})()', awaitPromise: true, returnByValue: true }); if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception && r.exceptionDetails.exception.description || '網頁執行錯誤'); return r.result.value; };
    const until = async (x, ms) => { const t = Date.now(); while (Date.now() - t < (ms || 15000)) { try { if (await ev('return ' + x)) return true; } catch (e) {} await sleep(80); } return false; };
    const click = async sel => { const r = await ev(`const e=${sel};e.scrollIntoView({block:'center'});const b=e.getBoundingClientRect();return{x:b.left+b.width/2,y:b.top+Math.min(b.height/2,12)}`); for (const type of ['mousePressed', 'mouseReleased']) await pg.send('Input.dispatchMouseEvent', { type, x: r.x, y: r.y, button: 'left', clickCount: 1 }); await sleep(150); };
    return await work({ pg, ev, until, click, type: text => pg.send('Input.insertText', { text }) });
  } finally {
    try { if (browser) await Promise.race([browser.send('Browser.close'), sleep(1500)]); } catch (e) {}
    await Promise.race([gone, sleep(3000)]); try { cp.kill(); } catch (e) {}
    try { fs.rmSync(profile, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 }); } catch (e) {}
  }
}

// 作業填寫：換病人、連續輸入、浮動視窗
async function testFill({ pg, ev, until, click, type }, ck) {
  const srv = require('./mock-cdp')(), base = await listen(srv);
  const Q = s => `document.querySelector('#cdp-fill ${s}')`;
  const setIn = v => ev(`const e=${Q('[data-in]')};e.value=${JSON.stringify(v)};e.dispatchEvent(new Event('input',{bubbles:true}))`);
  const PA = '病歷號：1234567 床號 1701-1 58M 右耳突發性聽力下降', PB = '病歷號：7654321 床號 1802-2 62F 鼻塞';
  await pg.send('Page.navigate', { url: base + '/rec?ai=1200' }); ck('面板會打開', await until("!!document.querySelector('#cdp-fill [data-in]')"));
  await setIn(PA); await ev(`${Q('[data-ai]')}.click()`); await sleep(400);
  await ev(`${Q('[data-reset]')}.click()`); await setIn(PB); await sleep(1800);
  ck('按重置後才到的 AI 回覆不採用', await ev(`return ${Q('[data-j]')}.value===''`), await ev(`return ${Q('[data-j]')}.value`));
  ck('重置後可以再按 AI', await ev(`return !${Q('[data-ai]')}.disabled`));
  await ev(`${Q('[data-reset]')}.click()`); await setIn(PA); await ev(`${Q('[data-ai]')}.click()`); await sleep(400); await setIn(PB); await sleep(1800);
  ck('AI 執行中換病人，結果不採用', await ev(`return ${Q('[data-j]')}.value===''&&/沒有採用/.test(${Q('[data-m1]')}.textContent)`), await ev(`return ${Q('[data-m1]')}.textContent`));
  await setIn(PA); await ev(`${Q('[data-ai]')}.click()`); await sleep(2000);
  ck('同一位病人才有預覽', await ev(`return !${Q('[data-f]')}.disabled&&${Q('[data-r]')}.rows.length>5`));
  // 22 typing in two cells in a row
  const cells = `[...document.querySelectorAll('#cdp-fill textarea.ed')]`;
  await click(cells + '[0]'); await type('AAA'); await click(cells + '[1]'); await type('BBB'); await sleep(200);
  const two = await ev(`const c=${cells};return [c[0].value,c[1].value]`); ck('改完一格可以直接打下一格', /AAA/.test(two[0]) && /BBB/.test(two[1]), two);
  await ev(`const c=${cells}[0];c.value='';c.dispatchEvent(new Event('change'))`);
  ck('空白的格子馬上標記', await ev(`return ${cells}[0].closest('tr').querySelector('.ic').classList.contains('bad')`));
  await ev(`const c=${cells}[0];c.value='x';c.dispatchEvent(new Event('change'))`);
  await setIn(PB); await ev(`${Q('[data-s="3"] h4')}.click()`); await sleep(200);
  ck('換病人後不能填入', await ev(`return ${Q('[data-f]')}.disabled&&/可能不是同一位病人/.test(${Q('[data-m]')}.textContent)`), await ev(`return ${Q('[data-m]')}.textContent`));
  
  await setIn(PA); await ev(`${Q('[data-s="3"] h4')}.click()`); await ev(`${Q('[data-f]')}.click()`); await sleep(300);
  ck('填入正確的病歷號', await ev(`return document.querySelector('[name=form_question_2]').value==='1234567'`), await ev(`return document.querySelector('[name=form_question_2]').value`));
  // 23 floating layout
  await pg.send('Emulation.setDeviceMetricsOverride', { width: 440, height: 780, deviceScaleFactor: 1, mobile: false });
  const pip = await ev(`const b=document.getElementById('cdp-fill');document.body.innerHTML='';document.body.style.cssText='margin:0;width:auto';document.body.appendChild(b);b.classList.add('pip');const r=b.getBoundingClientRect(),h=b.querySelector('.hd').getBoundingClientRect(),x=b.querySelector('[data-x]').getBoundingClientRect();return{l:r.left,t:r.top,w:r.width,hd:h.top,xr:x.right,sw:document.documentElement.scrollWidth}`);
  ck('浮動視窗沒有超出畫面', pip.l === 0 && pip.t === 0 && pip.w <= 440 && pip.hd >= 0 && pip.xr <= 440 && pip.sw <= 440, pip);
  await pg.send('Emulation.clearDeviceMetricsOverride');
  srv.close(); srv.closeAllConnections();
}

// 小幫手的頁面共用：假伺服器、讀畫面文字、確認框
async function openHelper({ pg, ev, until }, ck) {
  const srv = require('./mock-helper')(), BASE = await listen(srv);
  const ctl = o => fetch(BASE + '/__ctl', { method: 'POST', body: JSON.stringify(o) }).then(r => r.json());
  const txt = s => ev(`return document.querySelector('${s}').textContent`);
  const pop = () => ev("const p=document.querySelector('.pop');return p?p.innerText.replace(/\\s+/g,' '):null");
  const no = () => ev("const p=document.querySelector('.pop-no');if(p)p.click()"), yes = () => ev("document.querySelector('.pop-ok').click()");
  await ctl({ stateDelay: 2500, patients: [A], task: null, lastTask: null }); await pg.send('Page.navigate', { url: BASE + '/?t=mock' }); await until("document.readyState!=='loading'&&typeof showPage==='function'"); await sleep(300);
  ck('伺服器還沒回應也先顯示首頁', await ev(`return !!document.querySelector('.page.on')&&document.querySelector('.page.on').offsetHeight>50&&!S`));
  await until('!!S&&!document.querySelector(".page.busy")'); ck('狀態讀到後更新首頁', await ev(`return !!S&&!document.querySelector('.page.busy')&&/王醫師/.test(document.querySelector('#homeSub').parentElement.textContent+document.querySelector('#h-home').dataset.fullText)`), await txt('#homeSub'));
  // 狀態在招呼語打字打到一半才到（平常就是這樣）：看畫面上真正的字，結束後要有姓氏
  await ctl({ stateDelay: 350 }); await pg.send('Page.navigate', { url: BASE + '/?t=mock#home' }); await pg.send('Page.reload'); await sleep(400); await until("typeof S!=='undefined'&&!!S");
  for (let i = 0; i < 40 && await ev(`return document.querySelector('#h-home').classList.contains('typing')`); i++) await sleep(200);
  ck('招呼語看得到醫師姓氏', /^王醫師，/.test(await txt('#h-home')), await txt('#h-home'));
  const need = await ev(`const r={};document.querySelectorAll('.page[data-page]').forEach(p=>{const n=p.querySelector('.need');r[p.dataset.page]=n?n.textContent.replace(/\\s+/g,' ').trim():''});return r`);
  const want = { work: /OF00/, adm: /MO00 入院記錄/, surgery: /OS99 手術通知/, cert: /一般診斷證明書/, mo00: /MO00 住院醫師照顧記錄/, cdp: /CDP/, codes: /不用開/ };
  for (const k in want) ck('前置畫面提示：' + k, want[k].test(need[k] || ''), need[k]);
  ck('畫面上不出現 OSCLIENT', await ev(`const b=document.body.cloneNode(true);b.querySelectorAll('script').forEach(s=>s.remove());return !/OSCLIENT/.test(b.textContent)`));
  await ctl({ stateDelay: 0 });
  return { ctl, txt, pop, no, yes, close: () => { srv.close(); srv.closeAllConnections(); } };
}

// 入院記錄：院內 AI、貼上前核對病人
async function testAdmission(c, ck) {
  const { ev } = c, { ctl, txt, pop, no, yes, close } = await openHelper(c, ck);
  // AI for A, then B open
  await ev(`showPage('adm')`); await sleep(500);
  await ctl({ next: { name: '院內 AI 產生', running: true, lines: [['PLAN', '["a","b"]'], ['STATE', 'running']] } });
  await ev(`$('#admAi').click()`); await sleep(1500);
  ck('AI 執行時有停止按鈕', await ev(`return !$('#admStop').hidden`));
  await ev(`$('#admStop').click()`); await sleep(900); ck('AI 可以停止', /已停止/.test(await txt('#admMsg')), await txt('#admMsg'));
  await ctl({ next: { name: '院內 AI 產生', running: false, lines: [['PLAN', '["a","b"]'], ['STATE', 'running'], ['STATE', 'done']] }, lastTask: null });
  await ev(`$('#admAi').click()`); await sleep(1500);
  ck('AI 結果記得是哪位病人', await ev(`return adm.CC==='AI主訴'&&admOwner&&admOwner.chart==='1111111'`), await ev(`return [adm.CC,admOwner]`));
  await ctl({ patients: [B], lastTask: null }); await ev(`$('#admRun').click()`); await sleep(700);
  ck('換病人後不能貼上', !/貼到/.test(await pop() || '') && /沒有貼/.test(await txt('#admMsg')), [await pop(), await txt('#admMsg')]);
  ck('沒有送出任何工作', !(await ctl({})).lastTask);
  await ev(`$('#admAi').click()`); await sleep(700); ck('換掉別的病人的內容前先問', /1111111/.test(await pop() || ''), await pop()); await no();
  await ctl({ patients: [A] }); await ev(`$('#admRun').click()`); await sleep(700); ck('同一位病人可以貼', /貼到 1111111/.test(await pop() || '') && !/注意/.test(await pop()), await pop()); await no();
  // abnormal end of paste
  await ctl({ next: { name: '入院記錄', running: false, lines: [['PLAN', '["主訴","現病史"]'], ['STATE', 'running'], ['ITEM', '0\tok\tx'], ['ITEM', '1\trunning\t']] } });
  await ev(`$('#admRun').click()`); await sleep(600); await yes(); await sleep(1200); ck('貼到一半中斷會說停在哪裡', /意外結束.*現病史/.test(await txt('#admMsg')), await txt('#admMsg'));
  // typed text then other patient -> warning confirm
  await ev(`$('#admNext').click()`); await sleep(400); await ev(`const t=$('#admText');t.value='手打主訴';t.dispatchEvent(new Event('input',{bubbles:true}))`); await ctl({ patients: [B] }); await ev(`$('#admRun').click()`); await sleep(700);
  ck('手打的內容換病人時會警告', /注意.*1111111/.test(await pop() || ''), await pop()); await no();
  close();
}

// 加班、連線中斷、手術表單、窄視窗
async function testWork(c, ck) {
  const { pg, ev, click } = c, { ctl, txt, pop, yes, close } = await openHelper(c, ck);
  // overtime
  await ev(`showPage('work')`); await sleep(400); const plan = n => ['PLAN', JSON.stringify(Array.from({ length: n }, (_, i) => ({ Date: '115/12/0' + (i + 1), Time: '17:30~24:00', Round: 1 })).concat([{ Date: '115/12/31', Time: '17:30~24:00', Round: 1, Manual: true }]))];
  await ctl({ next: { name: '值班加班申請', running: false, lines: [['STATE', 'running'], plan(2), ['ITEM', '2\tmanual\t請自行申請'], ['LOG', '10:00:00  值班 2 天，要申請 2 筆。⚠ 115/12/31 讀不到'], ['STATE', 'done']] } });
  await ev(`$('#otPreview').click()`); await sleep(1200); ck('月底值班顯示需手動申請', /需手動申請/.test(await txt('#otRows')) && await ev(`return !$('#otRun').hidden`), await txt('#otRows'));
  await ev(`$('#otNextM').click()`); await sleep(200); ck('換月份要重新讀班表', await ev(`return $('#otRun').hidden&&otRows.length===0`), await txt('#otMsg')); await ev(`$('#otPrevM').click()`);
  await ctl({ next: { name: '值班加班申請', running: false, lines: [['STATE', 'running'], plan(3), ['ITEM', '0\tok\t已送出'], ['ITEM', '1\trunning\t']] } });
  await ev(`startOt('Apply')`); await sleep(1200); ck('中斷不顯示成功', await ev(`return otState==='error'&&$('#otMsg').classList.contains('bad')&&/意外結束/.test($('#otMsg').textContent)`), await txt('#otMsg'));
  await ctl({ next: { name: '值班加班申請', running: false, lines: [['STATE', 'running'], plan(1), ['LOG', '10:00:00  完成：送出 0 筆，待核對 0 筆，失敗 4 筆。'], ['STATE', 'done']] } });
  await ev(`startOt('Apply')`); await sleep(1200); ck('有失敗不顯示成功', await ev(`return $('#otMsg').classList.contains('bad')`), await ev(`return $('#otMsg').className`));
  await ctl({ next: { name: '值班加班申請', running: false, lines: [['STATE', 'running'], plan(1), ['LOG', '10:00:00  完成：送出 4 筆，待核對 0 筆，失敗 0 筆。'], ['STATE', 'done']] } });
  await ev(`startOt('Apply')`); await sleep(1200); ck('全部成功才顯示成功', await ev(`return $('#otMsg').classList.contains('ok')`), await ev(`return $('#otMsg').className`));
  // poll failure keeps going
  await ctl({ next: { name: '值班加班申請', running: true, lines: [['STATE', 'running'], plan(1)] } }); await ev(`startOt('Apply')`); await sleep(900); await ctl({ failTask: 2 }); await sleep(600);
  ck('暫時讀不到進度，停止按鈕還在', await ev(`return !$('#otStop').hidden&&!$('#otStop').disabled`)); await sleep(1800); ck('讀得到後自動恢復', await ev(`return polling&&pollFail===0`)); await ev(`$('#otStop').click()`); await sleep(1500);
  await ctl({ token: 'zzz' }); await sleep(5500); ck('連線失效會提示', await ev(`const o=document.getElementById('offline');return !o.hidden&&/重新啟動/.test(o.textContent)`)); await ctl({ token: '' }); await sleep(5500); ck('連回來後提示消失', await ev(`return document.getElementById('offline').hidden`));
  // 手術表單：判斷不出來的不可以帶預設值
  const sx = { os99: { chart: '1111111', diagnosis: 'NPC s/p RT', procedure: 'biopsy', remark: '', anesthesiaKey: '' }, zhDiagnosis: '鼻咽癌', zhProcedure: '切片', reason: '診斷', site: '', selfPayItems: [], unmatchedRaw: [], gmrUsed: true };
  await ctl({ sx, lastTask: null }); await ev(`showPage('surgery');$('#sxRead').click()`); await sleep(900);
  ck('判斷不出來會請使用者選', /手術部位、麻醉方式/.test(await txt('#sxMsg')), await txt('#sxMsg'));
  await ev(`$('#sxSteps').querySelectorAll('input').forEach(c=>c.checked=true);$('#sxRun').click()`); await sleep(300); ck('沒選手術部位不能開始', /請先選擇手術部位/.test(await pop() || ''), await pop()); await yes(); await sleep(200);
  await ev(`sxSeg('site','左側');sxSeg('anes','GA');$('#sxRun').click()`); await sleep(600); const j = (await ctl({})).lastTask; ck('送出時帶著原始診斷與術式', j && j.job.srcDiagnosis === 'NPC s/p RT' && j.job.srcProcedure === 'biopsy', j);
  // 窄視窗
  await pg.send('Emulation.setDeviceMetricsOverride', { width: 940, height: 780, deviceScaleFactor: 1, mobile: false }); await ev(`showNewDot();showPage('home')`); await sleep(500);
  const v = `s=>{const e=document.querySelector(s);return !!e&&e.offsetWidth>0}`;
  ck('窄視窗有設定和深淺色', await ev(`const v=${v};return v('.mbar [data-go=about]')&&v('.mbar .dot-new')&&[...document.querySelectorAll('.mbar [data-theme-set]')].filter(e=>e.offsetWidth).length===1&&document.documentElement.scrollWidth<=940`));
  await click(`document.querySelector('.mbar [data-theme-set=dark]')`); await sleep(300); ck('窄視窗可以換深淺色', await ev(`return document.documentElement.dataset.theme==='dark'`)); await click(`document.querySelector('.mbar [data-go=about]')`); ck('窄視窗可以開設定', await ev(`return page==='about'`));
  close();
}

(async () => {
  if (!CHROME || typeof WebSocket === 'undefined') { console.log('略過：需要 Chrome 和 Node.js 22 以上'); return; }
  let total = 0, bad = 0;
  await Promise.all([testFill, testAdmission, testWork].map(t => withChrome(c => t(c, (name, ok, got) => { total++; if (!ok) { bad++; console.log(`✗ ${name}：${JSON.stringify(got)}`); } }))
    .catch(e => { total++; bad++; console.log(`✗ ${t.name} 中斷：${e.message}`); })));
  console.log(bad ? `${bad} / ${total} 個不對` : `ok（${total} 個）`);
  process.exit(bad ? 1 : 0);
})();
