/**
 * Lastmoor v2.3.5 — Combat Formation Commit-Reveal & Deterministic Battle Simulator
 * Hardened per Goldfish M1 + MUSE v2.3.5 review:
 *  - BigInt-exact math + empty/zero durability guards matching CombatEngine.sol
 *  - MIN_COMBAT_DEPOSIT_FUEL = 200n floor + Ruling 2C dynamic escape window 60 + (N-1)*20s
 *  - LocalSaltStore NEVER writes plaintext combat salt JSON to browser localStorage
 */

export const SHIP_SPECS = {
  0: { name: "Pioneer (開拓者)", maxDur: 500n, maxShd: 100n, atk: 20n, cargo: 400n, depositFuel: 50n, soulbound: true },
  101: { name: "101 Assault (突擊)", maxDur: 1000n, maxShd: 200n, atk: 180n, cargo: 600n, depositFuel: 200n, soulbound: false },
  201: { name: "201 Shield (護盾)", maxDur: 1400n, maxShd: 500n, atk: 120n, cargo: 1600n, depositFuel: 200n, soulbound: false },
  301: { name: "301 Disruptor (干擾)", maxDur: 1100n, maxShd: 300n, atk: 150n, cargo: 800n, depositFuel: 200n, soulbound: false },
};

export const COUNTER_BPS = 14000n;
export const MAX_LOOT_BPS = 5000n;
export const MIN_COMBAT_DEPOSIT_FUEL = 200n;

/** Ruling 2C: Dynamic escape window = 60s + (attackerShipCount - 1) * 20s */
export function computeEscapeWindowSec(attackerShipCount) {
  const n = Math.max(1, Number(attackerShipCount || 1));
  return 60 + (n - 1) * 20;
}

export function isCounter(attType, defType) {
  const a = Number(attType);
  const d = Number(defType);
  return (
    (a === 101 && d === 201) ||
    (a === 201 && d === 301) ||
    (a === 301 && d === 101) ||
    (a !== 0 && d === 0)
  );
}

export function isDisabledShip(durability, maxDurability) {
  return BigInt(durability) * 100n <= BigInt(maxDurability) * 20n;
}

export function computeRawAttack(attType, baseAtk, defType, attDur, attMaxDur) {
  if (isDisabledShip(attDur, attMaxDur)) return 0n;
  const atk = BigInt(baseAtk);
  return isCounter(attType, defType) ? (atk * COUNTER_BPS) / 10000n : atk;
}

export function applyRawDamage(durability, shield, rawDmg) {
  const dur = BigInt(durability);
  const shd = BigInt(shield);
  const dmg = BigInt(rawDmg);
  if (dmg === 0n || dur === 0n) {
    return { newDur: dur, newShd: shd, shieldUsed: 0n, durDmg: 0n };
  }
  const maxAbsorb = shd * 2n;
  if (dmg <= maxAbsorb) {
    const used = dmg / 2n; // Floor division matching Solidity
    return { newDur: dur, newShd: shd - used, shieldUsed: used, durDmg: 0n };
  }
  const overflow = dmg - maxAbsorb;
  const newDur = overflow >= dur ? 0n : dur - overflow;
  return { newDur, newShd: 0n, shieldUsed: shd, durDmg: dur - newDur };
}

export function computeDepositFuel(ships) {
  const raw = ships.reduce((acc, s) => acc + (SHIP_SPECS[Number(s.shipType)]?.depositFuel ?? 200n), 0n);
  return raw < MIN_COMBAT_DEPOSIT_FUEL ? MIN_COMBAT_DEPOSIT_FUEL : raw;
}

export function buildFormationCommit(orderedShipIds, saltHex) {
  if (!Array.isArray(orderedShipIds) || orderedShipIds.length === 0) {
    throw new Error("EMPTY_FORMATION");
  }
  const nums = orderedShipIds.map((x) => BigInt(x));
  const sorted = [...nums].sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  for (let i = 1; i < sorted.length; i++) {
    if (sorted[i] === sorted[i - 1]) throw new Error("DUPLICATE_SHIP_ID");
  }
  const idxMap = new Map(sorted.map((id, i) => [id.toString(), i]));
  const permIndices = nums.map((id) => idxMap.get(id.toString()));
  return {
    sortedShipIds: sorted.map((x) => x.toString()),
    orderedShipIds: nums.map((x) => x.toString()),
    permIndices,
    saltHex,
  };
}

export function simulateBattlePreview(attInput, defInput) {
  if (!Array.isArray(attInput) || attInput.length === 0 || !Array.isArray(defInput) || defInput.length === 0) {
    throw new Error("EMPTY_BATTLE_SIDE");
  }
  const att = attInput.map((s) => ({
    ...s,
    durability: BigInt(s.durability),
    maxDurability: BigInt(s.maxDurability),
    shield: BigInt(s.shield),
    attack: BigInt(s.attack),
  }));
  const def = defInput.map((s) => ({
    ...s,
    durability: BigInt(s.durability),
    maxDurability: BigInt(s.maxDurability),
    shield: BigInt(s.shield),
    attack: BigInt(s.attack),
  }));

  const attMax = att.reduce((a, s) => a + s.maxDurability, 0n);
  const defMax = def.reduce((a, s) => a + s.maxDurability, 0n);
  if (attMax === 0n || defMax === 0n) throw new Error("ZERO_MAX_DURABILITY");

  const pairCount = Math.min(att.length, def.length);
  const pairLogs = [];
  const tailLogs = [];

  for (let i = 0; i < pairCount; i++) {
    const sa = att[i];
    const sd = def[i];
    const dmgA = computeRawAttack(sa.shipType, sa.attack, sd.shipType, sa.durability, sa.maxDurability);
    const dmgD = computeRawAttack(sd.shipType, sd.attack, sa.shipType, sd.durability, sd.maxDurability);

    const resD = applyRawDamage(sd.durability, sd.shield, dmgA);
    const resA = applyRawDamage(sa.durability, sa.shield, dmgD);

    sa.durability = resA.newDur;
    sa.shield = resA.newShd;
    sd.durability = resD.newDur;
    sd.shield = resD.newShd;

    pairLogs.push({
      pairIndex: i,
      attShipId: sa.shipId,
      defShipId: sd.shipId,
      attCounter: isCounter(sa.shipType, sd.shipType),
      defCounter: isCounter(sd.shipType, sa.shipType),
      dmgA: Number(dmgA),
      dmgD: Number(dmgD),
      attAfter: { dur: Number(sa.durability), shd: Number(sa.shield) },
      defAfter: { dur: Number(sd.durability), shd: Number(sd.shield) },
    });
  }

  const attLarger = att.length > def.length;
  const larger = attLarger ? att : def;
  const smaller = attLarger ? def : att;
  const tail = smaller[pairCount - 1];

  for (let i = pairCount; i < larger.length; i++) {
    if (tail.durability === 0n) {
      tailLogs.push({ strikerId: larger[i].shipId, tailId: tail.shipId, skipped: true, reason: "TAIL_STOP_AT_ZERO" });
      break;
    }
    const st = larger[i];
    const dmg = computeRawAttack(st.shipType, st.attack, tail.shipType, st.durability, st.maxDurability);
    const res = applyRawDamage(tail.durability, tail.shield, dmg);
    tail.durability = res.newDur;
    tail.shield = res.newShd;
    tailLogs.push({
      strikerId: st.shipId,
      tailId: tail.shipId,
      side: attLarger ? "ATTACKER" : "DEFENDER",
      counter: isCounter(st.shipType, tail.shipType),
      dmg: Number(dmg),
      tailAfter: { dur: Number(tail.durability), shd: Number(tail.shield) },
    });
  }

  const attRem = att.reduce((a, s) => a + s.durability, 0n);
  const defRem = def.reduce((a, s) => a + s.durability, 0n);
  const attackerWon = attRem * defMax > defRem * attMax;
  let lootBps = 0;
  if (attackerWon) {
    const attRatioBps = (attRem * 10000n) / attMax;
    const defRatioBps = (defRem * 10000n) / defMax;
    const diff = attRatioBps > defRatioBps ? attRatioBps - defRatioBps : 0n;
    lootBps = Number(diff > MAX_LOOT_BPS ? MAX_LOOT_BPS : diff);
  }

  return {
    pairLogs,
    tailLogs,
    attRem: Number(attRem),
    attMax: Number(attMax),
    defRem: Number(defRem),
    defMax: Number(defMax),
    attackerWon,
    lootBps,
    depositFuel: Number(computeDepositFuel(att)),
  };
}

/**
 * In-memory ephemeral combat salt store (zero plaintext localStorage writes).
 * Persistent WAL storage MUST go through AES-256-GCM encrypted MandatoryBackupGate / Tauri Vault.
 */
export class LocalSaltStore {
  constructor() {
    this.mem = new Map();
  }
  _key(chainId, combatEngine, challengeId, sideOwner) {
    return `lastmoor:v2_3:salt:${chainId}:${combatEngine.toLowerCase()}:${challengeId}:${sideOwner.toLowerCase()}`;
  }
  save(chainId, combatEngine, challengeId, sideOwner, bundle) {
    const k = this._key(chainId, combatEngine, challengeId, sideOwner);
    this.mem.set(k, JSON.stringify({ ...bundle, savedAt: Date.now() }));
  }
  load(chainId, combatEngine, challengeId, sideOwner) {
    const k = this._key(chainId, combatEngine, challengeId, sideOwner);
    const raw = this.mem.get(k);
    if (!raw) return null;
    try {
      return JSON.parse(raw);
    } catch {
      return null;
    }
  }
  clearAll() {
    this.mem.clear();
  }
}
