import { webcrypto } from "node:crypto";
if (!globalThis.crypto) { (globalThis as unknown as { crypto: Crypto }).crypto = webcrypto as unknown as Crypto; }
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { encodeFunctionData, encodeFunctionResult, decodeFunctionResult, parseEther, type Abi } from "viem";
import {
  GAME_LENS_S09_ABI,
  DEED_MARKET_ABI,
  PAYMENT_ESCROW_ABI,
  FSM_HOVER_ABI,
  parseIdList,
  formatDeedValuation,
  formatPendingYieldEstimates,
  formatFacilityMaintenanceViews,
  formatFleetDurabilityOverviews,
  formatEscrowStatus,
  computeTutorialStepStates,
  getSaltBackupStatus,
  markSaltBackupCompleted,
  buildSaltBackupFilename,
} from "../src/s09-lens.ts";
import {
  exportEncryptedSaltVault,
  importEncryptedSaltVault,
  collectAetherSecretsFromStorage,
  type KeyValueStorageLike,
} from "../src/salt-vault.ts";

class MemoryStorage implements KeyValueStorageLike {
  private map = new Map<string, string>();
  get length(): number {
    return this.map.size;
  }
  key(index: number): string | null {
    return Array.from(this.map.keys())[index] ?? null;
  }
  getItem(k: string): string | null {
    return this.map.get(k) ?? null;
  }
  setItem(k: string, v: string): void {
    this.map.set(k, v);
  }
  removeItem(k: string): void {
    this.map.delete(k);
  }
}

function loadFoundryAbi(relPath: string): Abi {
  const full = path.resolve(process.cwd(), relPath);
  const json = JSON.parse(fs.readFileSync(full, "utf8"));
  assert.ok(Array.isArray(json.abi), `Missing ABI array in ${relPath}`);
  return json.abi as Abi;
}

async function main() {
  console.log("=== S-09 Frontend Verification Suite ===");

  // 1. Frozen ABI Parity Check against compiled Foundry artifacts
  const gameLensFoundryAbi = loadFoundryAbi("../contracts/out/GameLens.sol/GameLens.json");
  const deedMarketFoundryAbi = loadFoundryAbi("../contracts/out/PlanetDeedMarket.sol/PlanetDeedMarket.json");
  const escrowFoundryAbi = loadFoundryAbi("../contracts/out/PaymentEscrow.sol/PaymentEscrow.json");
  const fsmFoundryAbi = loadFoundryAbi("../contracts/out/FleetStateMachine.sol/FleetStateMachine.json");

  // 1a. GameLens.getDeedValuation
  {
    const feCall = encodeFunctionData({ abi: GAME_LENS_S09_ABI, functionName: "getDeedValuation" });
    const solCall = encodeFunctionData({ abi: gameLensFoundryAbi, functionName: "getDeedValuation" });
    assert.equal(feCall, solCall, "getDeedValuation selector mismatch");

    const encodedRes = encodeFunctionResult({
      abi: gameLensFoundryAbi,
      functionName: "getDeedValuation",
      result: {
        totalSalesCount: 5n,
        lastSalePrice: parseEther("250"),
        averageSalePrice: parseEther("210"),
        tradeTaxBps: 200n,
      },
    });
    const decoded = decodeFunctionResult({
      abi: GAME_LENS_S09_ABI,
      functionName: "getDeedValuation",
      data: encodedRes,
    });
    assert.equal(decoded.totalSalesCount, 5n);
    assert.equal(decoded.lastSalePrice, parseEther("250"));
    assert.equal(decoded.averageSalePrice, parseEther("210"));
    assert.equal(decoded.tradeTaxBps, 200n);
  }

  // 1b. GameLens.getPendingYieldEstimates
  {
    const feCall = encodeFunctionData({
      abi: GAME_LENS_S09_ABI,
      functionName: "getPendingYieldEstimates",
      args: [[1n, 2n]],
    });
    const solCall = encodeFunctionData({
      abi: gameLensFoundryAbi,
      functionName: "getPendingYieldEstimates",
      args: [[1n, 2n]],
    });
    assert.equal(feCall, solCall, "getPendingYieldEstimates selector/args mismatch");

    const encodedRes = encodeFunctionResult({
      abi: gameLensFoundryAbi,
      functionName: "getPendingYieldEstimates",
      result: [
        {
          fleetId: 1n,
          pendingOuterHarvest: 420n,
          outerResourceId: 2,
          pendingMainFuel: parseEther("12"),
          pendingMainSilicon: 16n,
          pendingMainCrystal: 8n,
          pendingHoverFuel: parseEther("3.5"),
        },
      ],
    });
    const decoded = decodeFunctionResult({
      abi: GAME_LENS_S09_ABI,
      functionName: "getPendingYieldEstimates",
      data: encodedRes,
    });
    assert.equal(decoded.length, 1);
    assert.equal(decoded[0].fleetId, 1n);
    assert.equal(decoded[0].pendingHoverFuel, parseEther("3.5"));
  }

  // 1c. GameLens.getFacilityMaintenanceViews
  {
    const feCall = encodeFunctionData({
      abi: GAME_LENS_S09_ABI,
      functionName: "getFacilityMaintenanceViews",
      args: [[11n]],
    });
    const solCall = encodeFunctionData({
      abi: gameLensFoundryAbi,
      functionName: "getFacilityMaintenanceViews",
      args: [[11n]],
    });
    assert.equal(feCall, solCall, "getFacilityMaintenanceViews selector/args mismatch");

    const encodedRes = encodeFunctionResult({
      abi: gameLensFoundryAbi,
      functionName: "getFacilityMaintenanceViews",
      result: [
        {
          instanceId: 11n,
          planetId: 777n,
          resourceId: 7,
          active: true,
          delinquent: true,
          paidUntil: 1730000000n,
          pendingOutput: 120n,
          claimSiliconFee: 3n,
          claimFuelFee: parseEther("1"),
        },
      ],
    });
    const decoded = decodeFunctionResult({
      abi: GAME_LENS_S09_ABI,
      functionName: "getFacilityMaintenanceViews",
      data: encodedRes,
    });
    assert.equal(decoded[0].instanceId, 11n);
    assert.equal(decoded[0].delinquent, true);
    assert.equal(decoded[0].claimSiliconFee, 3n);
  }

  // 1d. GameLens.getFleetDurabilityOverviews
  {
    const feCall = encodeFunctionData({
      abi: GAME_LENS_S09_ABI,
      functionName: "getFleetDurabilityOverviews",
      args: [[1n]],
    });
    const solCall = encodeFunctionData({
      abi: gameLensFoundryAbi,
      functionName: "getFleetDurabilityOverviews",
      args: [[1n]],
    });
    assert.equal(feCall, solCall, "getFleetDurabilityOverviews selector/args mismatch");

    const encodedRes = encodeFunctionResult({
      abi: gameLensFoundryAbi,
      functionName: "getFleetDurabilityOverviews",
      result: [
        {
          fleetId: 1n,
          totalDurability: 240n,
          totalMaxDurability: 500n,
          crippledCount: 1n,
          ships: [
            { hullModelId: 1, durability: 200n, maxDurability: 200n, crippled: false, pioneerExempt: true },
            { hullModelId: 101, durability: 40n, maxDurability: 300n, crippled: true, pioneerExempt: false },
          ],
        },
      ],
    });
    const decoded = decodeFunctionResult({
      abi: GAME_LENS_S09_ABI,
      functionName: "getFleetDurabilityOverviews",
      data: encodedRes,
    });
    assert.equal(decoded[0].totalDurability, 240n);
    assert.equal(decoded[0].crippledCount, 1n);
    assert.equal(decoded[0].ships[0].pioneerExempt, true);
    assert.equal(decoded[0].ships[1].crippled, true);
  }

  // 1e. PlanetDeedMarket, PaymentEscrow, FleetStateMachine hover selectors
  assert.equal(
    encodeFunctionData({ abi: DEED_MARKET_ABI, functionName: "listDeed", args: [10n, parseEther("100")] }),
    encodeFunctionData({ abi: deedMarketFoundryAbi, functionName: "listDeed", args: [10n, parseEther("100")] })
  );
  assert.equal(
    encodeFunctionData({ abi: DEED_MARKET_ABI, functionName: "buyDeed", args: [1n] }),
    encodeFunctionData({ abi: deedMarketFoundryAbi, functionName: "buyDeed", args: [1n] })
  );
  assert.equal(
    encodeFunctionData({ abi: DEED_MARKET_ABI, functionName: "cancelListing", args: [1n] }),
    encodeFunctionData({ abi: deedMarketFoundryAbi, functionName: "cancelListing", args: [1n] })
  );
  assert.equal(
    encodeFunctionData({ abi: DEED_MARKET_ABI, functionName: "getListing", args: [1n] }),
    encodeFunctionData({ abi: deedMarketFoundryAbi, functionName: "getListing", args: [1n] })
  );

  const dummyPayee = "0x1111111111111111111111111111111111111111" as const;
  assert.equal(
    encodeFunctionData({
      abi: PAYMENT_ESCROW_ABI,
      functionName: "createEscrow",
      args: [dummyPayee, 99n, parseEther("50"), 1800000000n],
    }),
    encodeFunctionData({
      abi: escrowFoundryAbi,
      functionName: "createEscrow",
      args: [dummyPayee, 99n, parseEther("50"), 1800000000n],
    })
  );
  assert.equal(
    encodeFunctionData({ abi: PAYMENT_ESCROW_ABI, functionName: "releaseEscrow", args: [1n, 2n] }),
    encodeFunctionData({ abi: escrowFoundryAbi, functionName: "releaseEscrow", args: [1n, 2n] })
  );
  assert.equal(
    encodeFunctionData({ abi: PAYMENT_ESCROW_ABI, functionName: "refundEscrow", args: [1n] }),
    encodeFunctionData({ abi: escrowFoundryAbi, functionName: "refundEscrow", args: [1n] })
  );
  assert.equal(
    encodeFunctionData({ abi: PAYMENT_ESCROW_ABI, functionName: "getEscrow", args: [1n] }),
    encodeFunctionData({ abi: escrowFoundryAbi, functionName: "getEscrow", args: [1n] })
  );
  assert.equal(
    encodeFunctionData({ abi: FSM_HOVER_ABI, functionName: "pendingHoverFuel", args: [1n] }),
    encodeFunctionData({ abi: fsmFoundryAbi, functionName: "pendingHoverFuel", args: [1n] })
  );
  assert.equal(
    encodeFunctionData({ abi: FSM_HOVER_ABI, functionName: "settleHoverFuel", args: [1n] }),
    encodeFunctionData({ abi: fsmFoundryAbi, functionName: "settleHoverFuel", args: [1n] })
  );
  console.log("[PASS] 1. Frozen S-09 ABI parity verified against Foundry artifacts (GameLens, DeedMarket, PaymentEscrow, FleetStateMachine).");

  // 2. Formatters & Durability Display (Zero HP)
  assert.deepEqual(parseIdList("1, 2, 3  4"), [1n, 2n, 3n, 4n]);
  const deedTxt = formatDeedValuation({
    totalSalesCount: 5n,
    lastSalePrice: parseEther("250"),
    averageSalePrice: parseEther("210"),
    tradeTaxBps: 200n,
  });
  assert.ok(deedTxt.includes("2.00%") && deedTxt.includes("250.0000 FUEL"));

  const yieldTxt = formatPendingYieldEstimates([
    {
      fleetId: 1n,
      pendingOuterHarvest: 420n,
      outerResourceId: 2,
      pendingMainFuel: parseEther("12"),
      pendingMainSilicon: 16n,
      pendingMainCrystal: 8n,
      pendingHoverFuel: parseEther("3.5"),
    },
  ]);
  assert.ok(yieldTxt.includes("懸停燃燒中") && yieldTxt.includes("3.5000 FUEL"));

  const maintTxt = formatFacilityMaintenanceViews([
    {
      instanceId: 11n,
      planetId: 777n,
      resourceId: 7,
      active: true,
      delinquent: true,
      paidUntil: 1730000000n,
      pendingOutput: 120n,
      claimSiliconFee: 3n,
      claimFuelFee: parseEther("1"),
    },
  ]);
  assert.ok(maintTxt.includes("欠費停產") && maintTxt.includes("3 矽鐵"));

  const durTxt = formatFleetDurabilityOverviews([
    {
      fleetId: 1n,
      totalDurability: 240n,
      totalMaxDurability: 500n,
      crippledCount: 1n,
      ships: [
        { hullModelId: 1, durability: 200n, maxDurability: 200n, crippled: false, pioneerExempt: true },
        { hullModelId: 101, durability: 40n, maxDurability: 300n, crippled: true, pioneerExempt: false },
      ],
    },
  ]);
  assert.ok(durTxt.includes("總耐久：240 / 500 (48.0%)"));
  assert.ok(durTxt.includes("開拓者豁免") && durTxt.includes("癱瘓 <=20%"));
  assert.equal(formatEscrowStatus(0), "待履約（Pending）");
  assert.equal(formatEscrowStatus(1), "已釋放（Released）");
  assert.equal(formatEscrowStatus(2), "已逾期退款（Refunded）");
  console.log("[PASS] 2. All S-09 formatters (DeedValuation, PendingYield/HoverFuel, FacilityMaintenance, FleetDurability, EscrowStatus) verified.");

  // 3. Strict Zero-HP Audit across frontend files & formatted outputs
  const hpRegex = /\bhp\b/i;
  for (const txt of [deedTxt, yieldTxt, maintTxt, durTxt]) {
    assert.equal(hpRegex.test(txt), false, `Found forbidden HP token in formatter output: ${txt}`);
  }
  const filesToAudit = ["src/s09-lens.ts", "web/index.html", "web/app.js"];
  for (const rel of filesToAudit) {
    const content = fs.readFileSync(path.resolve(process.cwd(), rel), "utf8");
    assert.equal(hpRegex.test(content), false, `Found forbidden HP token in ${rel}`);
  }
  console.log("[PASS] 3. Strict zero-HP audit passed across s09-lens.ts, web/index.html, web/app.js, and outputs.");

  // 4. Four-Step Tutorial State Machine
  const t0 = computeTutorialStepStates({ starterClaimed: false, pioneerFleetId: 0n, firstExploreDone: false, stealthOrResponded: false });
  assert.equal(t0.completedCount, 0);
  assert.equal(t0.activeStep, 1);
  assert.equal(t0.steps.step1, "active");
  assert.equal(t0.steps.step2, "locked");

  const t1 = computeTutorialStepStates({ starterClaimed: true, pioneerFleetId: 0n, firstExploreDone: false, stealthOrResponded: false });
  assert.equal(t1.completedCount, 1);
  assert.equal(t1.percent, 25);
  assert.equal(t1.activeStep, 2);

  const t2 = computeTutorialStepStates({ starterClaimed: true, pioneerFleetId: 1n, firstExploreDone: false, stealthOrResponded: false });
  assert.equal(t2.completedCount, 2);
  assert.equal(t2.percent, 50);
  assert.equal(t2.activeStep, 3);
  assert.equal(t2.steps.step3, "active");
  assert.equal(t2.steps.step4, "locked");

  const t4 = computeTutorialStepStates({ starterClaimed: true, pioneerFleetId: 1n, firstExploreDone: true, stealthOrResponded: true });
  assert.equal(t4.completedCount, 4);
  assert.equal(t4.percent, 100);
  assert.equal(t4.activeStep, 0);
  console.log("[PASS] 4. Four-step tutorial progression state machine verified (0/4 -> 4/4).");

  // 5. Salt Backup UX Lifecycle (Status Badge + Encrypted Export/Import + Filename)
  const store = new MemoryStorage();
  assert.equal(getSaltBackupStatus(store).needsBackup, false);

  store.setItem("aether:fleet:0x1111111111111111111111111111111111111111:84532:0x0000000000000000000000000000000000000001:1", JSON.stringify({ x: "0", y: "0", z: "0", salt: "987654321" }));
  const beforeBackup = getSaltBackupStatus(store);
  assert.equal(beforeBackup.secretCount, 1);
  assert.equal(beforeBackup.needsBackup, true);

  const secrets = collectAetherSecretsFromStorage(store);
  const encrypted = await exportEncryptedSaltVault(secrets, "aether-s09-pass", "0x1111111111111111111111111111111111111111");
  markSaltBackupCompleted(store, Object.keys(secrets).length);
  assert.equal(getSaltBackupStatus(store).needsBackup, false);
  assert.equal(buildSaltBackupFilename(84532), "aether-salt-backup-chain84532.json");

  // Simulate cache clear + restore
  store.removeItem("aether:fleet:0x1111111111111111111111111111111111111111:84532:0x0000000000000000000000000000000000000001:1");
  assert.equal(getSaltBackupStatus(store).secretCount, 0);
  const restored = await importEncryptedSaltVault(encrypted, "aether-s09-pass");
  assert.equal(restored["aether:fleet:0x1111111111111111111111111111111111111111:84532:0x0000000000000000000000000000000000000001:1"].salt, "987654321");
  console.log("[PASS] 5. Salt backup UX lifecycle (needsBackup alert, encrypted export, markBackedUp, restore) verified.");

  console.log("=== ALL S-09 FRONTEND TESTS PASSED ===");
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
