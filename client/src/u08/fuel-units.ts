import { t } from "../s16/strings.js";
// U-08b: Strict FUEL formatting & parsing via viem formatUnits / parseUnits (18 decimals).
// Prohibits raw wei display or input across the entire frontend.

import { formatUnits, parseUnits } from "viem";

export const FUEL_DECIMALS = 18;

/**
 * Formats a smallest-unit bigint into human-readable "FUEL" string using viem formatUnits.
 * Example: 100000000000000000000n -> "100 FUEL"
 */
export function formatFuel(amountRaw: bigint | string | number, maxDecimals = 4): string {
  const val = typeof amountRaw === "bigint" ? amountRaw : BigInt(amountRaw);
  const raw = formatUnits(val, FUEL_DECIMALS);
  const [intPart, fracPart] = raw.split(".");
  const intFormatted = intPart.replace(/\B(?=(\d{3})+(?!\d))/g, ",");
  if (!fracPart || maxDecimals <= 0) return `${intFormatted} FUEL`;
  const trimmedFrac = fracPart.slice(0, maxDecimals).replace(/0+$/, "");
  return trimmedFrac ? `${intFormatted}.${trimmedFrac} FUEL` : `${intFormatted} FUEL`;
}

/**
 * Parses a human-readable FUEL input string (e.g. "25", "12.5", "100 FUEL") into 18-decimal bigint
 * using viem parseUnits. Rejects negative numbers, NaN, and accidental raw 18-digit pastes.
 */
export function parseFuel(input: string | number): bigint {
  const cleaned = String(input)
    .trim()
    .replace(/\$?FUEL/gi, "")
    .replace(/,/g, "")
    .trim();
  if (!cleaned) {
    throw new Error(t("error.inputFuelEmpty"));
  }
  if (!/^\d+(\.\d+)?$/.test(cleaned)) {
    throw new Error(t("error.inputFuelInvalid", { input: String(input) }));
  }
  const intPart = cleaned.split(".")[0];
  if (intPart.length >= 15) {
    throw new Error(t("error.inputRawUnitForbidden"));
  }
  return parseUnits(cleaned, FUEL_DECIMALS);
}
