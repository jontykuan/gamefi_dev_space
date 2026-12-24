// Lastmoor v2.2 Combat UI Core Module (Browser + Node ESM)
// Mirrors CombatEngine.sol & ShipRegistry.sol rules deterministically.

export const SHIP_SPECS = Object.freeze({
  0: { id: 0, name: "Pioneer", cn: "開拓者", maxDur: 500, maxShd: 100, atk: 20, cap: 400, depositFuel: 50n * 10n ** 18n, soulbound: true },
  101: { id: 101, name: "Assault", cn: "101 突擊艦", maxDur: 1000, maxShd: 200, atk: 180, cap: 600, depositFuel: 200n * 10n ** 18n, soulbound: false },
  201: { id: 201, name: "Shield", cn: "201 護盾艦", maxDur: 1400, maxShd: 500, atk: 120, cap: 1600, depositFuel: 200n * 10n ** 18n, soulbound: false },
  301: { id: 301, name: "Disruptor", cn: "301 干擾艦", maxDur: 1100, maxShd: 300, atk: 150, cap: 800, depositFuel: 200n * 10n ** 18n, soulbound: false },
});

export const COUNTER_BPS = 14000;
export const MAX_LOOT_BPS = 5000;

export function isDisabled(dur, maxDur) {
  return maxDur > 0 && dur * 100 <= maxDur * 20;
}

/** Counter triangle: 101 > 201 > 301 > 101 (1.4x); all warships > 0 Pioneer (1.4x). */
export function isCounter(atkType, defType) {
  return (
    (atkType === 101 && defType === 201) ||
    (atkType === 201 && defType === 301) ||
    (atkType === 301 && defType === 101) ||
    (atkType !== 0 && defType === 0)
  );
}

export function effectiveAtk(atkType, defType, baseAtk) {
  return isCounter(atkType, defType) ? Math.floor((baseAtk * COUNTER_BPS) / 10000) : baseAtk;
}

/** Raw-damage 2:1 shield pool: 1 shield absorbs 2 raw damage (floor); excess hits durability. */
export function applyDamage(dur, shd, rawDmg) {
  if (rawDmg === 0) return { dur, shd };
  const maxAbsorb = shd * 2;
  if (rawDmg <= maxAbsorb) {
    return { dur, shd: shd - Math.floor(rawDmg / 2) };
  }
  const overflow = rawDmg - maxAbsorb;
  return { dur: overflow >= dur ? 0 : dur - overflow, shd: 0 };
}

export function calcDepositFuel(shipList) {
  return shipList.reduce((acc, s) => acc + (SHIP_SPECS[s.shipType]?.depositFuel ?? 0n), 0n);
}

/**
 * Given a player's chosen orderedShipIds (battle order), returns:
 * - sortedShipIds: strictly ascending BigInt/Number array for on-chain staking (hides order)
 * - permIndices: uint16[] such that sortedShipIds[permIndices[i]] === orderedShipIds[i]
 */
export function buildFormationCommit(orderedShipIds, saltHex) {
  if (!Array.isArray(orderedShipIds) || orderedShipIds.length === 0) {
    throw new Error("EMPTY_FORMATION");
  }
  const nums = orderedShipIds.map((id) => BigInt(id));
  const seen = new Set(nums.map((x) => x.toString()));
  if (seen.size !== nums.length) {
    throw new Error("DUPLICATE_SHIP_ID");
  }
  const sorted = [...nums].sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  const idxMap = new Map(sorted.map((id, idx) => [id.toString(), idx]));
  const permIndices = nums.map((id) => idxMap.get(id.toString()));
  return {
    orderedShipIds: nums,
    sortedShipIds: sorted,
    permIndices,
    saltHex,
  };
}

/**
 * Exact deterministic client-side mirror of CombatEngine.sol settlement.
 * Returns step-by-step pairwise log, tail focus-fire log, final ship states, winner & lootBps.
 */
export function simulateBattlePreview(attInput, defInput) {
  const att = attInput.map((s) => ({ ...s }));
  const def = defInput.map((s) => ({ ...s }));
  const pairCount = Math.min(att.length, def.length);
  const pairs = [];

  for (let i = 0; i < pairCount; i++) {
    const a = att[i];
    const d = def[i];
    const aRaw = isDisabled(a.durability, a.maxDurability) ? 0 : effectiveAtk(a.shipType, d.shipType, a.attack);
    const dRaw = isDisabled(d.durability, d.maxDurability) ? 0 : effectiveAtk(d.shipType, a.shipType, d.attack);
    const aAfter = applyDamage(a.durability, a.shield, dRaw);
    const dAfter = applyDamage(d.durability, d.shield, aRaw);
    a.durability = aAfter.dur;
    a.shield = aAfter.shd;
    d.durability = dAfter.dur;
    d.shield = dAfter.shd;
    pairs.push({
      index: i,
      attShipId: a.shipId,
      defShipId: d.shipId,
      attCounter: isCounter(a.shipType, d.shipType),
      defCounter: isCounter(d.shipType, a.shipType),
      attRawDmg: aRaw,
      defRawDmg: dRaw,
      attAfter: { durability: a.durability, shield: a.shield },
      defAfter: { durability: d.durability, shield: d.shield },
    });
  }

  const tailHits = [];
  let tailStopped = false;
  if (att.length !== def.length) {
    const attLarger = att.length > def.length;
    const larger = attLarger ? att : def;
    const smaller = attLarger ? def : att;
    const tail = smaller[pairCount - 1];

    for (let e = 0; e < larger.length - pairCount; e++) {
      if (tail.durability === 0) {
        tailStopped = true;
        break;
      }
      const striker = larger[pairCount + e];
      const raw = isDisabled(striker.durability, striker.maxDurability)
        ? 0
        : effectiveAtk(striker.shipType, tail.shipType, striker.attack);
      const after = applyDamage(tail.durability, tail.shield, raw);
      tail.durability = after.dur;
      tail.shield = after.shd;
      tailHits.push({
        extraIndex: e,
        side: attLarger ? "attacker" : "defender",
        strikerId: striker.shipId,
        tailId: tail.shipId,
        counter: isCounter(striker.shipType, tail.shipType),
        rawDmg: raw,
        tailAfter: { durability: tail.durability, shield: tail.shield },
      });
    }
  }

  const attMax = BigInt(att.reduce((acc, s) => acc + s.maxDurability, 0));
  const defMax = BigInt(def.reduce((acc, s) => acc + s.maxDurability, 0));
  const attRem = BigInt(att.reduce((acc, s) => acc + s.durability, 0));
  const defRem = BigInt(def.reduce((acc, s) => acc + s.durability, 0));

  const attackerWon = attRem * defMax > defRem * attMax;
  let lootBps = 0;
  if (attackerWon) {
    const attRatio = Number((attRem * 10000n) / attMax);
    const defRatio = Number((defRem * 10000n) / defMax);
    const diff = Math.max(0, attRatio - defRatio);
    lootBps = Math.min(MAX_LOOT_BPS, diff);
  }

  return {
    pairs,
    tailHits,
    tailStopped,
    attFinal: att,
    defFinal: def,
    attMax,
    defMax,
    attRem,
    defRem,
    attackerWon,
    lootBps,
  };
}

export class LocalSaltStore {
  constructor(storage = null) {
    this._mem = new Map();
    this._storage = storage;
  }
  _key(chainId, engineAddr, challengeId, sideOwner) {
    return `lastmoor:v2.2:salt:${chainId}:${engineAddr.toLowerCase()}:${challengeId}:${sideOwner.toLowerCase()}`;
  }
  save(chainId, engineAddr, challengeId, sideOwner, bundle) {
    const k = this._key(chainId, engineAddr, challengeId, sideOwner);
    const serialized = JSON.stringify({
      ...bundle,
      orderedShipIds: bundle.orderedShipIds.map(String),
      sortedShipIds: bundle.sortedShipIds.map(String),
    });
    this._mem.set(k, serialized);
    if (this._storage) this._storage.setItem(k, serialized);
  }
  load(chainId, engineAddr, challengeId, sideOwner) {
    const k = this._key(chainId, engineAddr, challengeId, sideOwner);
    const raw = this._mem.get(k) ?? (this._storage ? this._storage.getItem(k) : null);
    return raw ? JSON.parse(raw) : null;
  }
}
