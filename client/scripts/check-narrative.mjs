#!/usr/bin/env node
/**
 * Zero-dependency pure Node narrative & terminology CI linter.
 * Scans client/web/strings/zh-TW.json, client/web/app.js, and client/web/index.html
 * (plus u08 player-facing modules) with zero external packages.
 */
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

export const FORBIDDEN_RULES = [
  { id: "placeholder-story", pattern: /STORY_PLACEHOLDER/g, reason: "禁止殘留 STORY_PLACEHOLDER 佔位詞" },
  { id: "placeholder-todo", pattern: /TODO_TERM/g, reason: "禁止殘留 TODO_TERM 佔位詞" },
  { id: "unit-wei", pattern: /\bwei\b/gi, reason: "玩家可見文案禁止露出 wei 單位" },
  { id: "unit-dollar-fuel", pattern: /\$FUEL\b/g, reason: "禁用 $FUEL，請改用 FUEL" },
  { id: "alias-project-aether", pattern: /Project Aether/gi, reason: "禁用舊專案名 Project Aether，請改用 Lastmoor / 最後錨點" },
  { id: "alias-aether-zh", pattern: /以太計畫/g, reason: "禁用舊專案名「以太計畫」，請改用「最後錨點」" },
  { id: "alias-xingbo", pattern: /星泊/g, reason: "禁用舊譯名「星泊」，請改用「最後錨點」" },
  { id: "alias-main-port", pattern: /主星母港/g, reason: "禁用「主星母港」，請改用「寂靜港」" },
  { id: "alias-main-planet", pattern: /主星/g, reason: "禁用「主星」，請改用「寂靜港」" },
  { id: "alias-anchor-01", pattern: /Anchor-01/gi, reason: "禁用「Anchor-01」，請改用「寂靜港」" },
  { id: "alias-scuttle-old", pattern: /棄航帶/g, reason: "禁用「棄航帶」，請改用「遺棄地」" },
  { id: "alias-newbie-zone", pattern: /新手區/g, reason: "禁用「新手區」，請改用「遺棄地」" },
  { id: "alias-public-port", pattern: /公開商港/g, reason: "禁用「公開商港」，請改用「公開星球」" },
  { id: "alias-hidden-base", pattern: /隱密基地/g, reason: "禁用「隱密基地」，請改用「隱藏星球」" },
  { id: "alias-hidden-planet", pattern: /隱密星球/g, reason: "禁用「隱密星球」，請改用「隱藏星球」" },
  { id: "alias-stealth-old", pattern: /隱匿/g, reason: "禁用「隱匿」，請改用「靜默模式」" },
  { id: "alias-mothball-verb", pattern: /封存艦隊/g, reason: "禁用「封存艦隊」，請改用「停機封存」" },
  { id: "alias-mothball-old", pattern: /封存船庫/g, reason: "禁用「封存船庫」，請改用「停機封存」" },
  { id: "alias-deed-zh1", pattern: /地契/g, reason: "禁用「地契」，請改用「星球開發特許狀」" },
  { id: "alias-deed-zh2", pattern: /星球券/g, reason: "禁用「星球券」，請改用「星球開發特許狀」" },
  { id: "alias-bound-parens", pattern: /配給[（(]綁定[）)]/g, reason: "禁用「配給（綁定）」，請直接寫「配給」" },
  { id: "alias-bound-en", pattern: /\bBound\b/g, reason: "玩家文案禁用英文 Bound，請改用「配給」" },
  { id: "alias-orderbook-en", pattern: /\bOrderbook\b/g, reason: "玩家文案禁用 Orderbook，請改用「物資市場」" },
  { id: "alias-planetmarket-en", pattern: /\bPlanetMarket\b/g, reason: "玩家文案禁用 PlanetMarket，請改用「星球市場」" },
  { id: "alias-unitid-en", pattern: /\bunitId\b/g, reason: "玩家文案禁用 unitId，請改用「艦船編號」" },
  { id: "alias-fuel-zh", pattern: /光能/g, reason: "禁用「光能」，請改用「FUEL」" },
  { id: "alias-deut", pattern: /\bDEUT\b/g, reason: "禁用「DEUT」，請改用「FUEL」" },
  { id: "alias-fatigue", pattern: /結構疲勞/g, reason: "禁用「結構疲勞」，請改用「結構折損」" },
  { id: "alias-escrow-old1", pattern: /委託結算單/g, reason: "禁用「委託結算單」，請改用「遠程結算」" },
  { id: "alias-escrow-old2", pattern: /通訊結算/g, reason: "禁用「通訊結算」，請改用「遠程結算」" },
  { id: "tech-coordhash", pattern: /\bcoordHash\b/g, reason: "玩家文案禁止露出 coordHash，請移至除錯區" },
  { id: "tech-ultrahonk", pattern: /\bUltraHonk\b/g, reason: "玩家文案禁止露出 UltraHonk，請移至除錯區" },
  { id: "ui-fn-name-parens", pattern: /（[a-z][A-Za-z0-9]*(?:\s*(?:→|->)\s*[a-z][A-Za-z0-9]*)*）/g, reason: "玩家介面禁止露出括號英文合約函式名稱" },
];

const UI_DEED_ENGLISH_RULE = {
  id: "alias-deed-en",
  pattern: /\bDeed\b/g,
  reason: "UI 文案不露英文 Deed，請改用「星球開發特許狀」",
};

export function lintTextForForbiddenTerms(text, fileLabel, options = {}) {
  const rules = options.checkDeedEnglish
    ? [...FORBIDDEN_RULES, UI_DEED_ENGLISH_RULE]
    : FORBIDDEN_RULES;
  const violations = [];
  const lines = text.split(/\r?\n/);

  for (let i = 0; i < lines.length; i++) {
    const lineText = lines[i];
    for (const rule of rules) {
      rule.pattern.lastIndex = 0;
      let match;
      while ((match = rule.pattern.exec(lineText)) !== null) {
        violations.push({
          file: fileLabel,
          line: i + 1,
          ruleId: rule.id,
          match: match[0],
          reason: rule.reason,
          excerpt: lineText.trim().slice(0, 140),
        });
      }
    }
  }
  return violations;
}

/** Extract visible text & user-facing attribute values from HTML while skipping tags/scripts/styles & system debug tab. */
export function extractHtmlPlayerText(html) {
  const lines = html.split(/\r?\n/);
  let inScriptOrStyle = false;
  let inSystemTab = false;
  return lines
    .map((line) => {
      if (/<(script|style)\b/i.test(line)) inScriptOrStyle = true;
      if (inScriptOrStyle) {
        if (/<\/(script|style)>/i.test(line)) inScriptOrStyle = false;
        return "";
      }
      if (line.includes('id="tab-system"')) inSystemTab = true;
      if (inSystemTab) {
        if (line.includes("</section>")) inSystemTab = false;
        return "";
      }
      const attrTexts = [];
      const attrRegex = /\b(?:placeholder|title|aria-label)\s*=\s*"([^"]*)"/gi;
      let m;
      while ((m = attrRegex.exec(line)) !== null) {
        attrTexts.push(m[1]);
      }
      const stripped = line.replace(/<!--[\s\S]*?-->/g, "").replace(/<[^>]+>/g, " ");
      return [stripped, ...attrTexts].join(" ");
    })
    .join("\n");
}

/**
 * Extract player-facing string literals from JS/TS source.
 * Skips comments, imports, parseAbi([...]) blocks, debugLog/console.debug lines,
 * and technical Solidity signatures/functionName/eventName literals.
 */
export function extractPlayerFacingCodeStrings(source) {
  const lines = source.split(/\r?\n/);
  let inAbiBlock = false;
  return lines
    .map((line) => {
      const trimmed = line.trim();
      if (trimmed.includes("parseAbi([")) inAbiBlock = true;
      if (inAbiBlock) {
        if (trimmed.includes("]);")) inAbiBlock = false;
        return "";
      }
      if (
        trimmed.startsWith("//") ||
        trimmed.startsWith("*") ||
        trimmed.startsWith("import ") ||
        trimmed.startsWith("debugLog(") ||
        trimmed.startsWith("console.debug(") ||
        trimmed.includes("functionName:") ||
        trimmed.includes("eventName ===") ||
        trimmed.includes("sig: ")
      ) {
        // Still inspect msg: "..." on ERROR_TRANSLATIONS lines!
        if (trimmed.includes("sig: ") && trimmed.includes("msg: ")) {
          const msgMatch = trimmed.match(/msg:\s*"((?:[^"\\]|\\.)*)"/);
          return msgMatch ? msgMatch[1] : "";
        }
        return "";
      }

      const literals = [];
      const regex = /"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'|`(?:[^`\\]|\\.)*`/g;
      let m;
      while ((m = regex.exec(line)) !== null) {
        const inner = m[0].slice(1, -1);
        // Skip pure ASCII identifiers/keys/selectors/hex/DOM IDs (no CJK & no spaces & no $FUEL)
        if (/^[a-zA-Z0-9_.:/#-]+$/.test(inner) && !/\$FUEL|Orderbook|PlanetMarket|UltraHonk/i.test(inner)) {
          continue;
        }
        literals.push(inner);
      }
      return literals.join(" ");
    })
    .join("\n");
}

export function runNarrativeCiCheck(clientRootDir) {
  const violations = [];

  // 1. zh-TW.json: strict check on all string values
  const zhPath = path.join(clientRootDir, "web/strings/zh-TW.json");
  const zhObj = JSON.parse(fs.readFileSync(zhPath, "utf8"));
  const zhLines = Object.entries(zhObj)
    .map(([k, v]) => `${k}: ${v}`)
    .join("\n");
  violations.push(
    ...lintTextForForbiddenTerms(zhLines, "client/web/strings/zh-TW.json", { checkDeedEnglish: true })
  );

  // 2. app.js: player-facing string literals
  const appPath = path.join(clientRootDir, "web/app.js");
  const appStrings = extractPlayerFacingCodeStrings(fs.readFileSync(appPath, "utf8"));
  violations.push(...lintTextForForbiddenTerms(appStrings, "client/web/app.js"));

  // 3. index.html: visible DOM text (Tabs 1-5)
  const htmlPath = path.join(clientRootDir, "web/index.html");
  const htmlPlayerText = extractHtmlPlayerText(fs.readFileSync(htmlPath, "utf8"));
  violations.push(
    ...lintTextForForbiddenTerms(htmlPlayerText, "client/web/index.html", { checkDeedEnglish: true })
  );

  // 4. u08 player-facing TS modules
  for (const rel of ["src/u08/action-guards.ts", "src/u08/fuel-units.ts", "src/u08/deployments-config.ts"]) {
    const abs = path.join(clientRootDir, rel);
    if (!fs.existsSync(abs)) continue;
    const literals = extractPlayerFacingCodeStrings(fs.readFileSync(abs, "utf8"));
    violations.push(...lintTextForForbiddenTerms(literals, `client/${rel}`));
  }

  return violations;
}

const isMain =
  process.argv[1] &&
  path.resolve(process.argv[1]) === path.resolve(fileURLToPath(import.meta.url));

if (isMain) {
  const scriptDir = path.dirname(fileURLToPath(import.meta.url));
  const clientRoot = path.resolve(scriptDir, "..");
  const violations = runNarrativeCiCheck(clientRoot);
  if (violations.length > 0) {
    console.error(`[narrative-ci] 發現 ${violations.length} 項禁用詞違規：`);
    for (const v of violations) {
      console.error(`  - ${v.file}:${v.line} [${v.ruleId}] "${v.match}" → ${v.reason}`);
      console.error(`    ${v.excerpt}`);
    }
    process.exit(1);
  }
  console.log("[narrative-ci] PASS: 0 forbidden words / placeholders / tech leaks found (zero-dep pure Node).");
}
