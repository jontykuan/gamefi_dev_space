import zhTW from "../../web/strings/zh-TW.json" with { type: "json" };

export type StringKey = keyof typeof zhTW;
export type StringTable = Record<string, string>;

const STRINGS: StringTable = zhTW as StringTable;

export function getStrings(): StringTable {
  return STRINGS;
}

export function t(key: StringKey | string, vars?: Record<string, string | number>): string {
  const raw = STRINGS[key] ?? key;
  if (!vars) return raw;
  return raw.replace(/\{([a-zA-Z0-9_]+)\}/g, (_, name: string) =>
    vars[name] !== undefined ? String(vars[name]) : `{${name}}`
  );
}

export function formatCopilotNotice(key: StringKey, vars?: Record<string, string | number>): string {
  const text = t(key, vars);
  const prefix = STRINGS["prefix.copilot"] ?? "[輔助駕駛]";
  return text.startsWith(prefix) ? text : `${prefix} ${text}`;
}

export function formatSystemNotice(key: StringKey, vars?: Record<string, string | number>): string {
  const text = t(key, vars);
  const prefix = STRINGS["prefix.system"] ?? "[系統]";
  return text.startsWith(prefix) ? text : `${prefix} ${text}`;
}

export type PlaintextExposureCode = "A" | "B" | "C" | "D" | "E" | "F" | "G" | "H";

export function formatPlaintextExposureNotice(actionKey: PlaintextExposureCode): string {
  const actionLabel = t(`exposure.actions.${actionKey}`);
  return formatCopilotNotice("copilot.plaintextExposure", { action: actionLabel });
}

export function formatDerelictStatus(remainingPercent: number): string {
  const clamped = Math.max(0, Math.min(100, Math.floor(remainingPercent)));
  return formatCopilotNotice("copilot.derelictStatus", { percent: clamped });
}

export function computeNewbieOrbitRemainingHours(remainingSeconds: number): number {
  if (!Number.isFinite(remainingSeconds) || remainingSeconds <= 0) return 0;
  return Math.ceil(remainingSeconds / 3600);
}

export function formatTutorialStep3(remainingSeconds: number): string {
  const hours = computeNewbieOrbitRemainingHours(remainingSeconds);
  return t("tutorial.step3.system", { hours });
}

export function formatTutorialStep4(): { system: string; copilot: string; plainEffect: string } {
  return {
    system: t("tutorial.step4.system"),
    copilot: t("tutorial.step4.copilot", { actions: t("exposure.actions.list") }),
    plainEffect: t("tutorial.step4.plainEffect"),
  };
}

export function formatRollingWindowNotice(time: string): string {
  return formatCopilotNotice("copilot.rollingWindowReset", { time });
}

export function formatResourceName(resourceId: number | bigint | string): string {
  const key = `resource.${Number(resourceId)}`;
  return STRINGS[key] ?? t("resource.1");
}
