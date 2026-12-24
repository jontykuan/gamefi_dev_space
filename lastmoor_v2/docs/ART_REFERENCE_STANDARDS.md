# Lastmoor v2.2 美術參考標準與 Nano Banana 3 / AetherAI 提示詞手冊

- **版本**：v2.2.1-art-ref
- **日期**：2026-12-24
- **配套主檔**：`lastmoor_v2_2_art_ui_prd.md`（SSOT）

---

## 1. 全域視覺錨點（Style Anchor — 所有原案圖必加）

為確保 Nano Banana 3 產出的所有原案圖在 2.5D 星圖與戰鬥介面中風格完全一致，每張圖必須套用同一組基底約束：

- **Style Anchor（加在每條 Prompt 開頭）**：
  > `Cold dark industrial hard sci-fi tactical game asset, Homeworld and EVE Online inspired, matte gunmetal hull plating with subtle panel lines and crisp geometric silhouette, 45-degree top-down isometric view, studio rim lighting from top-left 315 degrees with faint cyan bounce light, isolated centered object on solid pure black #000000 background, clean edges for background removal, high readability at small icon scale, no text, no watermark`
- **Negative Prompt（若模型支援）**：
  > `blurry, photorealistic lens flare, busy space nebula background, stars behind object, text, UI frame, watermark, cartoon, anime, low contrast, messy cables, cropped edges`

> **為何用純黑 `#000000`（或高對比純色底）出原案圖？**
> 讓 AetherAI `remove-background` 邊緣切割最乾淨，避免星雲雜訊殘留白邊或灰邊；且物件四周須留白至少 `12%` 安全邊距，不可裁切到機翼或光環。

---

## 2. P0 核心 12 項原案圖 Prompt 模板（對齊 `assetManifest.mjs`）

### 2.1 四大艦型（目標輸出：`256×256` 透明 PNG）

1. **`ship_0` — 開拓者（Pioneer，民用工程採礦艦，主色 `#7DD3FC`）**
   - **剪影檢查點**：寬鈍船首＋雙側外掛貨艙，不可有顯眼主砲，避免與戰艦混淆。
   - **Prompt**：`[Style Anchor], civilian deep-space pioneer utility mining vessel, broad industrial hull with twin side cargo pods and front survey sensor dish, muted slate-grey armor with soft ice-blue (#7DD3FC) navigation strips, unarmed civilian silhouette`

2. **`ship_101` — 101 突擊艦（Assault，主色 `#F87171`）**
   - **剪影檢查點**：銳利箭矢／前掠翼楔形，一眼看出高速進攻感。
   - **Prompt**：`[Style Anchor], sleek aggressive sci-fi assault frigate, sharp delta arrow-wedge hull with twin forward railgun barrels and swept wings, dark charcoal titanium armor with glowing crimson-red (#F87171) engine vents and tactical stripes`

3. **`ship_201` — 201 護盾艦（Shield，主色 `#38BDF8`）**
   - **剪影檢查點**：寬厚圓盾／弧形前裝甲板，體量感最厚重。
   - **Prompt**：`[Style Anchor], heavy armored sci-fi shield bastion cruiser, wide curved front bulwark armor plates with central energy shield emitter core, reinforced steel-grey plating with bright cyan (#38BDF8) hexagonal energy glow`

4. **`ship_301` — 301 干擾艦（Disruptor，主色 `#C084FC`）**
   - **剪影檢查點**：菱形／X 型張開式電子戰天線，輪廓與突擊／護盾截然不同。
   - **Prompt**：`[Style Anchor], asymmetric sci-fi electronic warfare disruptor corvette, diamond-shaped chassis with extended sensor fins and central jammer ring coil, obsidian-grey plating with electric violet (#C084FC) pulse conduits`

### 2.2 五項資源與消耗品 Icon（目標輸出：`128×128` 透明 PNG）

5. **`res_0` — FUEL 燃料（`#FBBF24`）**
   - **Prompt**：`[Style Anchor], isometric sci-fi pressurized fusion fuel canister, heavy ribbed industrial steel cylinder with glowing amber-gold (#FBBF24) liquid core window, bold readable game inventory icon`
6. **`res_1` — 矽鐵 Silicon-Iron（`#94A3B8`）**
   - **Prompt**：`[Style Anchor], raw industrial silicon-iron metallic ore chunk, faceted hexagonal dark silver-grey (#94A3B8) mineral veins with subtle metallic sheen, bold readable game inventory icon`
7. **`res_2` — 共鳴晶體 Resonance Crystal（`#22D3EE`）**
   - **Prompt**：`[Style Anchor], cluster of sharp glowing cyan (#22D3EE) resonance energy crystals embedded in dark basalt rock, crisp geometric facets, bold readable game inventory icon`
8. **`res_3` — 六角鋼 Hex-Steel（`#E2E8F0`）**
   - **Prompt**：`[Style Anchor], stack of refined sci-fi hexagonal composite steel alloy plates, brushed light titanium (#E2E8F0) with precision chamfered edges and subtle honeycomb etchings, bold readable game inventory icon`
9. **`res_10` — 拖船信標 Tow Beacon（`#FB923C`）**
   - **Prompt**：`[Style Anchor], emergency deep-space warp tow beacon pod, compact cylindrical rescue transponder with glowing safety-orange (#FB923C) signal dome and folded anchor fins, bold readable game inventory icon`

### 2.3 三類星球地標（目標輸出：`256×256` 透明 PNG）

10. **`planet_silentport` — 靜默港（`#38BDF8`）**
    - **Prompt**：`[Style Anchor], massive sci-fi sanctuary orbital ring station around a calm ice-blue planet, bright cyan (#38BDF8) docking beacon lights and clean symmetrical berth arms, safe-zone hub landmark`
11. **`planet_public` — 公開星球（`#34D399`）**
    - **Prompt**：`[Style Anchor], colonized frontier rocky planet with thin emerald-green (#34D399) holographic orbital trade ring and small surface outpost lights, clean spherical tactical map landmark`
12. **`planet_private` — 私有暗星（`#A78BFA`）**
    - **Prompt**：`[Style Anchor], mysterious dark uncharted deep-space planetoid shrouded in faint violet (#A78BFA) sensor-jamming mist, shadowy craters and subtle purple rim glow, stealth tactical map landmark`

---

## 3. AetherAI Public API 處理標準（`https://api.aetherforgeai.com/`）

- **驗證方式**：Header `Authorization: Bearer $AETHERAI_API_KEY`（本機 `.env` 管理，嚴禁外洩）。
- **非同步作業流**：提交生成／修圖請求取得 `job_id` → 輪詢 `GET /public/v1/job/{job_id}` 至 `completed` → 下載 PNG 至 `client_tauri/web/public/assets/aetherai/<slot>.png`。

| 處理階段 | API 端點 | 適用資產 | 檢核重點 |
| :--- | :--- | :--- | :--- |
| **自動去背** | `POST /public/v1/image-tune/remove-background` | 全部 12 項 P0 原案圖 | Alpha 通道乾淨、無黑／白鋸齒邊緣、物件居中。 |
| **精靈圖衍生（選配）** | `POST /public/v1/sprite/lite` | `ship_0` / `101` / `201` / `301` | 統一 4 方向旋轉、影格尺寸一致無位移抖動。 |
| **戰鬥／雷達 VFX** | `POST /public/v1/generate/effect/v3` | `vfx_radar_ping`、`vfx_counter_hit`、`vfx_shield_break` | 透明底序列幀、色碼對齊 Design Tokens。 |
| **局部修補／放大** | `POST /public/v1/image-tune/inpaint/v3` / `upscale` | 過審微調用 | 僅修補不對稱天線或過暗細節，不改變整體受光。 |

> **備註**：AetherAI 的 `Pixelate` / `Generate pixel sprites` 目前僅限網頁端操作；若本案採用冷暗硬科幻 45° 俯斜風（非像素風），則全程 100% 可由 REST API 自動化，無需手動進網頁點選。

---

## 4. 過審與匯入檢核標準（QA Gate）

1. **命名規範**：過審原案圖一律以 `<slot_id>.png` 命名（例：`ship_101.png`），放入本地暫存夾後交由批次腳本處理。
2. **縮圖盲測**：將 4 艘艦船縮放至 `28×28px` 並排檢視，若任兩艘無法在 1 秒內分辨，退回修改剪影或主色燈帶。
3. **自動匯入驗證**：執行 `node scripts/import-aetherai-assets.mjs`，確認輸出 `12/12 PNGs mapped` 且無 PNG Header 錯誤。
