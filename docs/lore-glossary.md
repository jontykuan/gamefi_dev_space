# Lastmoor《最後錨點》Lore & Terminology Glossary

本文件為全專案唯一名詞來源（Single Source of Truth）。所有 UI 文字、錯誤翻譯、事件日誌與多語系檔（`zh-TW.json` / `en.json`）皆須嚴格遵守。

## 一、專案與空間地名

| 代號 / 合約概念 | zh-TW 唯一譯名 | en 唯一譯名 | 說明與禁用別名 |
|---|---|---|---|
| Project Name | **最後錨點** | **Lastmoor** | 禁用：Project Aether、以太計畫、星泊 |
| Main Planet (`planetId = 1`) | **寂靜港** | **Silentport** | 禁用：主星母港（純功能說明可簡稱主星）、Anchor-01 |
| Surrounding Sector | **遺棄地** | **The Scuttle** | 主星周圍的廢棄航道帶；禁用：棄航帶、新手區 |
| Deep Space | **深空** | **Deep Space** | 脫離寂靜港通訊範圍後的暗黑森林區域 |
| Public Planet | **公開星球** | **Public Planet** | 座標明文公開、可供收租與交易的星球；禁用：公開商港 |
| Hidden Planet | **隱藏星球** | **Hidden Planet** | 座標加密未公開的星球；禁用：隱密基地、隱密星球 |

## 二、核心資產與產權名詞

| 合約概念 | zh-TW 唯一譯名 | en 唯一譯名 | 說明與禁用別名 |
|---|---|---|---|
| `PlanetDeedNFT` | **星球開發特許狀** | **Development Charter** | 天使輪未兌換憑證（自選座標）；禁用：地契、星球券、Deed（UI 不露英文） |
| `PlanetNFT` | **星球** | **Planet** | 實體已落地星球，座標鎖死；禁與星球開發特許狀混用 |
| `bound` 資產 | **配給** | **Bound** | 不可轉售，例：`配給 FUEL`、`配給矽鐵`。禁用：括號寫法「配給（綁定）」 |
| `$FUEL` | **FUEL** | **FUEL** | 通用燃料與硬通貨；禁用：光能、DEUT |
| Axis Tokens (`X/Y/Z`) | **FOLD-X / FOLD-Y / FOLD-Z** | **FOLD-X / FOLD-Y / FOLD-Z** | 三軸空間摺疊移動代幣 |
| Resources | **矽鐵 / 振晶 / 海克斯鋼** | **Siliron / Crystal / Hexsteel** | 工業基礎與高階材料 |

## 三、艦船與狀態機制名詞

| 合約概念 | zh-TW 唯一譯名 | en 唯一譯名 | 說明與禁用別名 |
|---|---|---|---|
| Pioneer Ship | **開拓者號** | **Pioneer** | 豁免結構折損的保底舊船，跑慢、耗油、小貨艙 |
| Stealth Mode | **靜默模式** | **Stealth Mode** | 航行及懸停預設開啟，座標加密隱匿 |
| `maxHp` 不可逆下降 | **結構折損** | **Structural Degradation** | 報廢前永久上限折舊；禁用：結構疲勞 |
| `Mothballed` | **停機封存** | **Mothballed** | 停泊自有星免算活躍艦隊累進維護費；禁用：封存船庫 |
| `PaymentEscrow` | **遠程結算** | **Remote Escrow** | 僅驗到港，不驗履約；禁用：委託結算單、通訊結算 |
| 玩家行為角色 | *(系統不定義)* | *(Community-defined)* | 劫掠者、海盜、傭兵、護航等留給社群，系統內僅用「開戰方 / 防守方」 |

## 四、S-16 命名定案（2026-12-18）
| 概念 | zh-TW 唯一譯名 | 說明 |
|---|---|---|
| Planet blacklist | **封鎖名單** | 星主自設，不代表系統認定 |
| Tow beacon share | **緊急停泊稅** | 星主自訂費率 |
| Zombie listing cleanup | **廢棄單退回** | 不留復活路徑 |
| Docking eviction | **停泊期限** | 預付停泊到期 |
| Derelict decay | **廢棄飛船（尚餘 X%）** | 殘骸衰變顯示 |
| Tri-split settlement | **分潤結算** | ceil 進位 |
