# 童童醫師助手（ENT 住院醫師娘）— 完整角色設計聖經 & 換機接續指南

> 本文件整理了完整的角色設計定案、每一項服裝／髮型／眼妝／ENT 專屬飾品規格、所有母版檔案索引，以及在另一台電腦接續生成（Nano Banana / Antigravity）的避坑原則與即用交接 Prompt。

---

## 一、檔案索引（同資料夾內）

| 檔名 | 用途與說明 | 狀態 |
|---|---|---|
| `01_臉部特寫母版_1x1.jpg` | 1:1 超高清臉部＆眼妝定妝母版（含守岸人眼型、珊瑚粉橘眼影、鏤空暖金醫療十字瞳、對稱雙金肩鏈、D3 定案版耳蝸胸針） | 已定案母版 |
| `02_7頭身三視圖_無損拼接超高清.png` | `2130×1227` 無損拼接真 4K 級 7 頭身正／側／背三視圖 | 已定案母版 |
| `03_7頭身正面_超高清.jpg` | 3:4 獨立超高清正面全身圖（`864×1152`） | 已定案母版 |
| `04_7頭身側面_超高清.jpg` | 3:4 獨立超高清左向側面全身圖（`864×1152`） | 已定案母版 |
| `05_7頭身背面_超高清.jpg` | 3:4 獨立超高清背面全身圖（`864×1152`） | 已定案母版 |
| `06_Q版三視圖_最終精修版.jpg` | 16:9 Q 版正／側／背三視圖（已補齊正面雙層長飄帶、髮夾金邊、側面波浪長髮） | 已定案母版 |
| `07_飾品拆解表A_頭飾胸飾白袍.jpg` | 16:9 飾品結構藍圖 A（翠綠十字髮夾正背面、金黃流蘇蝴蝶結＆D3 定案版耳蝸胸針、丸子雙層飄帶＆金線微珍珠、捲袖五金＆心跳線刺繡帶） | 已定案母版 |
| `08_飾品拆解表B_腰包腿環後蝴蝶結靴子.jpg` | 16:9 飾品結構藍圖 B（ENT 醫療掛包＆耳鏡／筆燈／U 形金色音叉、雙帶交叉腿環、後腰大蝴蝶結雙金鏈、厚底側蝴蝶結靴） | 已定案母版 |
| `09_Q版純頭糰子頭_原圖.jpg` | 1:1 擺正正平視圖 Q 版純頭糰子頭（純白底） | 已定案母版 |
| `10_Q版純頭糰子頭_透明去背_512px.png` | 512×512 精準去背透明 PNG（無白邊，深淺底皆適用） | 已定案母版 |
| `11_耳蝸胸針霧面縮小三方案對照.jpg` | 16:9 縮小 20% 霧面極簡耳蝸胸針三方案對照（歷史方案留存） | 歷史對照 |
| `12_耳蝸胸針去亮點調色三方案對照.jpg` | 16:9 保留向上尖端＆中心寶石、去小亮點調色三方案 A/B/C 對照（選定 C 延伸） | 歷史對照 |
| `13_耳蝸胸針C123精修三方案對照.jpg` | 16:9 C 案藍綠改霧面平填琺瑯之 C1/C2/C3 精修對照 | 歷史對照 |
| `14_耳蝸胸針D123微距三方案對照.jpg` | 16:9 純領結＆胸針微距三方案對照（**最終選定右 D3**，已同步至 `01` 與 `07`） | D3 定案參考 |
| `15_正常版表情差分表_6格.jpg` | 16:9 2×3 正常版無口系微表情差分表（上排：平靜／淡笑／專注；下排：值班睏倦／微驚訝／害羞臉紅，含 D3 定案版耳蝸胸針） | 已定案母版 |
| `expressions/01_平靜.png`～`06_害羞臉紅.png`（含 `*_去背.png`） | 從 `15` 無損裁切之 6 組獨立 `432×432` 正方形頭像（原底 PNG ＋ 精準去背無白邊透明 PNG，共 12 檔） | 已定案素材 |

---

## 二、角色核心定案規格（Character Spec）

### 1. 畫風、頭身比與配色
- **畫風標竿**：《鳴潮》（守岸人清冷半垂眼＆空氣羽毛髮絲）×《崩壞：星穹鐵道》（遐蝶寶石十字瞳與細膩妝感）× 二遊 SSR / AI 娘高密度微裝飾與可變粗細有色線稿。
- **比例**：
  - **正常版**：真 **7 頭身**（小巧精緻微 V 鵝蛋臉、高顱頂顯臉小、纖細頸部與修長雙腿）。
  - **Q 版**：約 2.5 頭身可愛比例＋招牌 **Grokbot 迷因呆萌臉**（兩顆垂直黑橢圓豆豆眼、無鼻、無嘴、柔和粉橘橢圓腮紅）。
- **核心四色（取色自童綜合行動憑證 App 並莫蘭迪化微調）**：
  - 主色：**莫蘭迪天藍／冰藍**（長髮、白袍陰影）
  - 輔色：**莫蘭迪藍綠／淡薄荷綠**（髮尾內層挑染、緞帶、醫療腰包、腿環、後腰大蝴蝶結）
  - 深色壓重：**深藏青／炭藍灰**（高腰馬甲束腰、百褶短裙、靴底＆側蝴蝶結）
  - 亮點金屬：**輕奢香檳金／暖金黃（約 10–15%）**（領結、五金扣件、細金鏈、肩鏈、心跳線刺繡、音叉、下眼虹膜金光）＋ **翠綠**（僅保留給額頭醫療十字髮夾作視覺主焦點）

### 2. 臉部、眼妝與眼神（正常版）
- **氣質與嘴型**：冷靜、慵懶、無口系（Kuudere），微微張開的淡然小嘴（不刻意大笑）。
- **眼型與睫毛**：守岸人同款**半垂慵懶微挑杏眼**，強調銳利上眼瞼轉折面與雙眼皮褶線；**淺冰藍白束狀羽狀上睫毛＋極細深藍灰外描邊**（非純黑、非老式密針睫毛，眼尾克制挑出 2～3 撮）。
- **眼影**：上下眼尾明顯暈染**微醺珊瑚粉橘／桃粉**＋上眼窩極細淡香檳金珠光。
- **虹膜與瞳孔**：上緣深邃**寶石海藍**壓暗 → 中下大面積**高飽和發光琥珀金黃**漸層；正中央為**幾何微粗醫療十字瞳孔（深藏青外框＋內部鏤空透出暖金光）**。

### 3. 髮型與頭飾（正／側／背嚴格一致）
- **長度與質感**：肩胛骨～中背長度的**雙層波浪長髮**（上層莫蘭迪天藍、下層淡薄荷綠內層挑染與微捲髮尾）；**高顱頂立體髮片轉折**、半透明空氣感交叉碎瀏海、頭頂細長翹起呆毛。
- **額頭髮夾（解剖學右側／正面畫面左上）**：**香檳金框・翠綠四格分割醫療十字髮夾**（保留與 App Icon 的視覺血脈，全身上半身唯一翠綠方十字）。
- **丸子頭與背面分髮（解剖學左側／正面畫面右下／背面畫面左側）**：
  - 背面採**雙股交錯細麻花編髮**，編髮縫隙纏入**香檳金細線與 2～3 顆極小白色珍珠**，匯聚收進左側低編髮丸子。
  - 丸子綁著**雙層長飄帶（莫蘭迪藍綠金邊絲緞＋半透明微光白薄紗，尾端掛迷你香檳金尾墜）**。
  - 丸子下方與右側的波浪長髮在背部中央採 **「倒 V 自然分流」** 向左右外側敞開，完整露出背部服裝設計。

### 4. 服裝與 ENT 專屬細節（無聽診器、無重複筆）
- **內搭與領結**：細摺白學院襯衫（領角細金紋）＋**暖金黃雙層絲緞蝴蝶結（雙金流蘇）**＋中央 **D3 定案版 ENT 耳蝸螺線胸針**（保留耳蝸向上尖端突起輪廓與中心切面冰藍寶石、無小亮點／珍珠珠點、無大面積亮銀；主體採**冷調霧面象牙白瓷金**螺旋＋**完全平整無鼓起反光的霧面平填莫蘭迪藍綠琺瑯**螺溝＋外圈**俐落深藏青細邊框**與柔和投影，與暖金黃蝴蝶結清晰分層）。
- **輕機能白袍**：
  - 正面：領片金紋刺繡、**兩側對稱肩章金扣與雙層垂墜香檳金鏈**、左胸金框空白伸縮識別證、左口袋微露貼標籤米白查房小本（右口袋乾淨無筆）、反摺藍綠袖口（金扣帶＋**白色蕾絲荷葉內袖露出**＋垂墜冰藍菱形小吊飾）、腰側左右向外飄出的藍綠金紋長飄帶。
  - 背面：**雙層尖角學院／水手小披肩領**（金線幾何滾邊刺繡）、**後腰大型藍綠金邊蝴蝶結**（中央香檳金菱形扣＋兩條垂墜細金鏈與冰藍淚滴水晶墜）、俐落後中開衩。
  - 下擺：正／側／背連續的**香檳金心跳波形（ECG）＋莫蘭迪綠醫療十字＋幾何金框滾邊刺繡**。
- **腰封、ENT 醫療腰包＆裙襪靴**：
  - 高腰深藏青立體馬甲骨條束腰（雙金扣＋菱形金釘）、右腰藍綠金流蘇蝴蝶結長飄帶、垂墜細金鏈。
  - 左腰側**莫蘭迪藍綠車縫迷你醫療腰包**（金框十字扣），內裝**金銀雙色 ENT 迷你耳鏡＋金屬檢查筆燈**，下方金鏈垂墜一枚 **U 形雙叉香檳金色 ENT 音叉（Tuning Fork）吊飾**。
  - 深藏青百褶 JK 短裙（不對稱金紋斜覆裙片＋金幾何下擺＋淡薄荷白荷葉內襯）。
  - **白色幾何蕾絲邊過膝長白襪**＋左大腿**雙帶交叉莫蘭迪藍綠機能腿環（金銀十字扣＋冰藍菱形水晶墜）**。
  - **厚底科技醫療靴**（白／莫蘭迪藍綠／深藏青多層厚底、雙金扣綁帶、外踝**深藏青側蝴蝶結＋垂墜菱形水晶墜**）。

---

## 三、Nano Banana 生圖關鍵避坑經驗（換電腦必讀）

1. **防「舊圖身份鎖死」**：若想大改頭身比或髮絲精細度，**不要**把舊的全身圖傳進參考圖；只傳目標畫風參考圖＋精準文字。若已鎖定比例、只想微調局部（如換胸針、補側面長髮），才只傳最新母版做局部編輯（Surgical Edit）。
2. **`generate_image` 單次最多 3 張參考圖**，不要塞超過 3 張。
3. **三視圖防模糊 SOP**：單張 16:9 塞三個人像有物理像素上限，若要超高清三視圖，請**分別生成 3 張 3:4 單人高清圖（正／側／背），再用程式等高對齊無損拼接**，並搭配 16:9 飾品微距拆解表定死幾何結構。
4. **目前進度與下一步**：
   - **全部基礎母版 100% 定案收官！** 耳蝸胸針最終選定 **D3（冷調霧面象牙白瓷金＋平整霧面莫蘭迪藍綠琺瑯＋細深藏青外框＋向上尖端＋中心冰藍寶石）**，並已精準同步更新至 `01_臉部特寫母版_1x1.jpg` 與 `07_飾品拆解表A_頭飾胸飾白袍.jpg`。
   - 後續可自由延伸：表情差分表、互動立繪／CG、Q 版 LINE／介面貼圖、或 App Icon／UI 視覺整合。

---

## 四、換到新電腦的「一鍵接續 Prompt」（直接複製貼給另一台電腦的 Antigravity）

```text
請先閱讀本資料夾的 CHARACTER_BIBLE.md 並檢視 01~10 的定案角色母版圖片。
這是「童童醫師助手（ENT 住院醫師娘）」的角色設計專案，所有基礎母版均已 100% 定案（含 D3 定案版耳蝸胸針之 1:1 臉部特寫母版 `01` 與飾品拆解表 A `07`、7 頭身超高清正/側/背單圖與無損拼接三視圖、Q 版三視圖、Q 版純頭糰子頭含透明去背、飾品拆解表 B）。

請嚴格依照 CHARACTER_BIBLE.md 的角色規格與避坑原則，陪我繼續延伸後續立繪、表情差分、Q 版貼圖或 App 介面視覺！
```

---

## 五、後續延伸設計規格書與即用 Prompt（配額恢復／換機即可一鍵生成）

> 以下三組延伸方向皆已鎖定本角色視覺血脈與 Nano Banana 參考圖上限（單次 ≤ 3 張），可直接貼給生圖工具或 Antigravity 執行。

### 延伸 A：Q 版（糰子臉）住院醫師值班情境貼圖組（2×3 六格）
- **參考圖（只傳 2 張）**：`06_Q版三視圖_最終精修版.jpg` ＋ `10_Q版純頭糰子頭_透明去背_512px.png`
- **風格鎖定**：約 2.5 頭身 Q 版比例＋招牌 **Grokbot 迷因呆萌臉**（兩顆垂直黑橢圓豆豆眼、無鼻、柔和粉橘橢圓腮紅；僅依情境加極簡小符號或微嘴型）、保留翠綠金框十字髮夾、右側編髮丸子雙層飄帶、輕機能白袍與 D3 耳蝸胸針簡化版。
- **6 格住院醫師日常情境**：
  1. **OK／已核對**：單手比 OK 或舉著打綠勾的查房小本（附小星星）。
  2. **值班中／咖啡續命**：雙手抱著溫熱馬克杯、頭上冒小蒸氣、微睏呆萌感。
  3. **病歷寫完／任務完成**：雙手高舉小剪貼板、周圍飄柔和薄荷綠＆香檳金光點。
  4. **問號／系統又當機**：微歪頭、頭旁浮現一個莫蘭迪藍綠問號。
  5. **耳鏡出動／ENT 專精**：元氣拿著迷你金銀 ENT 耳鏡與金色 U 形音叉。
  6. **下班衝刺／準時打卡**：披風般飄起的白袍、開心小碎步奔跑（附小速度線）。
- **即用 Prompt**：
```text
Create a 16:9 2x3 chibi sticker sheet (6 distinct poses with generous clean white spacing between each sticker, NO text labels, pure white background) for the exact chibi character in `06_Q版三視圖_最終精修版.jpg` and `10_Q版純頭糰子頭_透明去背_512px.png`.
Keep 100% consistent design: 2.5-head chibi proportions, Morandi ice-blue wavy hair with mint inner tips, ahoge, emerald-green gold-rimmed 4-segment medical cross hairpin (top-left), braided side bun with teal & sheer-white double ribbon (right), iconic Grokbot-style vertical black oval dot eyes, no nose, soft peach-pink oval blush, white coat with teal cuffs, golden-yellow bow with pale-gold/teal cochlea brooch, dark navy corset/skirt, and ENT waist pouch.
6 stickers (2 rows x 3 cols):
- Top-Left: Holding a small cream ward notebook with a green checkmark, giving a cute thumbs-up/OK gesture.
- Top-Center: Hugging a warm ceramic coffee mug with both hands, tiny gentle steam wisps, cozy night-shift vibe.
- Top-Right: Happily holding up a completed clipboard with tiny pastel mint & champagne-gold sparkles around her.
- Bottom-Left: Tilting head slightly in cute confusion with a single clean Morandi teal question mark floating beside her head.
- Bottom-Center: Confidently holding her mini silver-gold ENT otoscope in one hand and tiny golden tuning fork in the other.
- Bottom-Right: Cheerfully dashing off-duty with her white lab coat fluttering behind her and subtle cute motion lines.
Clean bold-yet-delicate colored anime lineart, crisp sticker-ready silhouettes.
```

---

### 延伸 B：第二套服裝 — ENT 手術室刷手服（Scrubs）造型規格
- **參考圖（只傳 2 張）**：`01_臉部特寫母版_1x1.jpg`（鎖定臉蛋、眼妝、醫療十字瞳、髮色）＋ `03_7頭身正面_超高清.jpg`（鎖定真 7 頭身比例）
- **核心設計語言（承襲莫蘭迪四色，不偏離角色識別）**：
  - **刷手服上衣＆長褲**：柔和**莫蘭迪深藍綠（偏手術室霧青綠）**修身機能 V 領刷手服，領口與袖口綴極細**香檳金車縫滾邊**；左胸口掛一張金框空白院內識別證，口袋微露**金屬檢查筆燈**（不畫聽診器）。
  - **外搭刷手服薄外套／或單穿**：可選單穿俐落短袖刷手服（搭白色長袖吸濕排汗內搭袖，呼應本體白袍清爽感），腰側保留**迷你莫蘭迪藍綠 ENT 機能腰包＆垂墜 U 形金色音叉吊飾**。
  - **髮型與頭飾調整**：保留招牌高顱頂冰藍碎瀏海、呆毛與**額頭翠綠金框十字髮夾**；長髮紮成更俐落的低馬尾或加戴可拆式**莫蘭迪天藍／白金線刺繡手術帽（可畫手持手術帽或別在腰間，保留完整髮型辨識度）**。
  - **鞋款**：白色×莫蘭迪藍綠厚底止滑手術室洞洞鞋／醫療機能運動鞋（配白色短襪）。
- **即用 Prompt（3:4 單人正面超高清）**：
```text
Create a 3:4 ultra-high-resolution full-body front-view character design sheet (pure off-white background, Wuthering Waves / Honkai: Star Rail SSR anime game illustration style) of the exact 7-head-tall ENT resident character from `01_臉部特寫母版_1x1.jpg` and `03_7頭身正面_超高清.jpg`, wearing her alternate Operating Room ENT Scrubs outfit.
Keep her face, calm kuudere half-lidded eyes with ice-blue-white feathered eyelashes, coral-peach eyeshadow, deep sea-blue to glowing amber-gold irises with hollow warm-gold medical cross pupils, Morandi ice-blue wavy hair with pale mint tips, ahoge, emerald-green 4-segment medical cross hairpin, and braided side bun 100% identical.
Outfit: Sleek tailored matte Morandi deep surgical teal V-neck medical scrubs top and tapered jogger scrub pants with subtle thin champagne-gold trim along the V-neck and cuffs, worn over a clean fitted white athletic long-sleeve underlayer. Blank gold-framed hospital ID badge clipped to left chest, metallic ENT penlight tucked in chest pocket (NO stethoscope). Compact Morandi teal ENT utility pouch with gold cross clasp and dangling miniature U-shaped golden tuning fork clipped at her left hip. In one hand she casually holds a folded pale ice-blue surgical cap with tiny gold ECG embroidery. Clean white & Morandi teal ergonomic medical sneakers.
```

---

### 延伸 C：正式半身／全身互動立繪（SSR Splash Art / 診間查房情境）
- **參考圖（只傳 3 張上限）**：`01_臉部特寫母版_1x1.jpg` ＋ `03_7頭身正面_超高清.jpg` ＋ `08_飾品拆解表B_腰包腿環後蝴蝶結靴子.jpg`
- **構圖與氛圍**：明亮莫蘭迪風格的現代耳鼻喉科診間／窗邊護理站柔光（淺暖石白＋淡淡冰藍天光，呼應 `DESIGN.md` 的 Bright Morandi Minimalist），角色 3/4 側面微回眸，一手輕握查房平板或 ENT 迷你耳鏡、另一手輕扶白袍領口或飄起的藍綠緞帶，髮絲與白袍下擺金線心跳刺繡自然微揚，呈現二遊 SSR 角色抽卡立繪級光影質感。
- **即用 Prompt（3:4 互動立繪）**：
```text
Create a 3:4 SSR anime gacha-game quality character illustration (Wuthering Waves / Honkai: Star Rail lighting and rendering polish) of the exact ENT resident character from `01_臉部特寫母版_1x1.jpg`, `03_7頭身正面_超高清.jpg`, and `08_飾品拆解表B_腰包腿環後蝴蝶結靴子.jpg`.
Pose & Expression: Graceful three-quarter standing pose, turning slightly toward the viewer with her signature calm kuudere half-lidded gaze and a very faint reassuring smile. One hand delicately holds a sleek thin medical tablet displaying clean minimalist Morandi UI charts, while the other hand rests near her ENT waist pouch where her silver-gold otoscope and dangling golden U-shaped tuning fork catch soft rim light.
Strict costume fidelity: Exact D3 cochlea brooch (pale ivory-white-gold spiral with upward tip, flat matte Morandi teal enamel, thin deep-navy outline, ice-blue center gem) on the warm golden-yellow bow, emerald-green cross hairpin, braided side bun with double teal/sheer-white ribbons, white coat with double gold shoulder chains, lace inner cuffs, gold ECG hem embroidery, dark navy corset & pleated skirt, white lace over-knee socks with left-thigh teal cross garter.
Background & Lighting: Soft bright minimalist modern clinic window light in warm stone-white and pale sky-blue tones (Bright Morandi aesthetic), subtle floating bokeh dust motes, soft translucent lighting on her flowing Morandi ice-blue hair.
```
