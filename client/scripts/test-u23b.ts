import { webcrypto } from "node:crypto";
if (!globalThis.crypto) (globalThis as any).crypto = webcrypto;
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import {
  isAllowedBaseSepoliaRpcUrl,
  verifyOnChainContractIdentity,
  verifyReleaseGate,
} from "./release-gate.mjs";
import { EncryptedIndexedDbWal } from "../src/u01/pending-wal.ts";

const ROOT = fs.existsSync("client/web/app.js") ? process.cwd() : path.resolve(process.cwd(), "..");
const APP_JS_PATH = path.join(ROOT, "client/web/app.js");
const INDEX_HTML_PATH = path.join(ROOT, "client/web/index.html");
const DEPLOYMENTS_PATH = path.join(ROOT, "client/web/deployments.json");

async function testReleaseGateWhitelistAndCrossWiring() {
  // 1a. RPC URL whitelist
  assert.equal(isAllowedBaseSepoliaRpcUrl("https://sepolia.base.org"), true);
  assert.equal(isAllowedBaseSepoliaRpcUrl("https://base-sepolia.g.alchemy.com/v2/abc"), true);
  assert.equal(isAllowedBaseSepoliaRpcUrl("http://sepolia.base.org"), false, "Must reject non-HTTPS");
  assert.equal(isAllowedBaseSepoliaRpcUrl("http://127.0.0.1:8545"), false, "Must reject localhost bypass");
  assert.equal(isAllowedBaseSepoliaRpcUrl("https://127.0.0.1:8545"), false, "Must reject 127.0.0.1 even over HTTPS");
  assert.equal(isAllowedBaseSepoliaRpcUrl("https://fake-rpc.evil.example"), false, "Must reject unwhitelisted host");

  // 1b. PRODUCTION 84532 gate rejects arbitrary local/fake RPC URL
  const tmpDeploy = path.join(ROOT, "client/dist/tmp-u23b-deployments.json");
  const realManifest = JSON.parse(fs.readFileSync(DEPLOYMENTS_PATH, "utf8"));
  const localNet = realManifest.networks["31337"];
  const real84532 = realManifest.networks["84532"];
  const fake84532Manifest = {
    defaultChainId: 84532,
    networks: {
      "84532": {
        ...localNet,
        chainId: 84532,
        rpc: "http://127.0.0.1:8545",
        fromBlock: real84532.fromBlock,
        coreAddressAnchors: { ...real84532.coreAddressAnchors },
        contracts: { ...localNet.contracts, ...real84532.coreAddressAnchors },
      },
    },
  };
  fs.writeFileSync(tmpDeploy, JSON.stringify(fake84532Manifest, null, 2));
  await assert.rejects(
    () =>
      verifyReleaseGate({
        deploymentsPath: tmpDeploy,
        env: { BASE_SEPOLIA_RPC_URL: "http://127.0.0.1:8545" },
        stage: "test-u23b",
      }),
    /Base Sepolia HTTPS allowlist/
  );
  fs.unlinkSync(tmpDeploy);

  // 1c. Live Anvil 31337 cross-wiring verification PASS + tampered dummy contract FAIL
  const proof = await verifyOnChainContractIdentity(31337, "http://127.0.0.1:8545", localNet.contracts);
  assert.equal(proof.crossWiringVerified, 10, "All 10 cross-wiring checks must pass on real local deployment");

  // Tamper: swap docking with combat (both have valid bytecode on Anvil, but cross-wiring MUST catch it!)
  const tamperedContracts = {
    ...localNet.contracts,
    docking: localNet.contracts.combat,
    combat: localNet.contracts.docking,
  };
  await assert.rejects(
    () => verifyOnChainContractIdentity(31337, "http://127.0.0.1:8545", tamperedContracts),
    /cross-wiring mismatch/
  );
  console.log("[U-23b] 1. 84532 RPC whitelist + 10-point cross-wiring identity verification PASS");
}

async function testRestoreAndCliExportStrictFilters() {
  const appSrc = fs.readFileSync(APP_JS_PATH, "utf8");

  // Extract restoreInMemoryFleetSecrets & extractChainIdFromFleetSecretKey
  const rStart = appSrc.indexOf("function extractChainIdFromFleetSecretKey(");
  const rEnd = appSrc.indexOf("// --- S-09 / U-13c2 UX:");
  assert.ok(rStart >= 0 && rEnd > rStart, "Could not locate restoreInMemoryFleetSecrets in app.js");
  const slice = appSrc.slice(rStart, rEnd);

  const accA = "0x1111111111111111111111111111111111111111";
  const accB = "0x2222222222222222222222222222222222222222";
  const fsm = "0x3333333333333333333333333333333333333333";

  const mem = new Map<string, any>();
  const ctx: Record<string, any> = {
    activeAccount: accA,
    activeChainId: 84532,
    activeDeployment: { chainId: 84532 },
    inMemoryFleetSecrets: mem,
    getContract: () => fsm,
    storageKey: (cid: number, addr: string, fid: string) => `aether:fleet:${accA}:${cid}:${addr}:${fid}`,
    Number,
    String,
    Object,
    Error,
  };
  vm.createContext(ctx);
  vm.runInContext(slice + "\nthis.__exports = { restoreInMemoryFleetSecrets, extractChainIdFromFleetSecretKey };", ctx);
  const { restoreInMemoryFleetSecrets } = ctx.__exports;

  // Reject missing inner account (never re-bind to activeAccount)
  assert.throws(
    () =>
      restoreInMemoryFleetSecrets(
        { [`aether:fleet:${accA}:84532:${fsm}:1`]: { x: "1", y: "2", z: "3", salt: "0xaa" } },
        accA
      ),
    /內層帳號缺失或與目前連線錢包帳號不符/
  );

  // Reject mismatched inner account (even if key has accA!)
  assert.throws(
    () =>
      restoreInMemoryFleetSecrets(
        { [`aether:fleet:${accA}:84532:${fsm}:1`]: { x: "1", y: "2", z: "3", salt: "0xaa", account: accB } },
        accA
      ),
    /內層帳號缺失或與目前連線錢包帳號不符/
  );
  assert.equal(mem.size, 0, "Rejected restore must leave inMemoryFleetSecrets completely clean");

  // Accept matching inner account
  const restored = restoreInMemoryFleetSecrets(
    { [`aether:fleet:${accA}:84532:${fsm}:1`]: { x: "1", y: "2", z: "3", salt: "0xaa", account: accA } },
    accA
  );
  assert.equal(restored, 1);
  assert.equal(mem.get(`aether:fleet:${accA}:84532:${fsm}:1`).account, accA);

  // Verify CLI export enforces BOTH account === activeAccount AND chainId === activeChainId
  assert.ok(appSrc.includes("if (!recCid || recCid !== activeCid) continue;"), "CLI export must strictly filter chainId === activeChainId");
  console.log("[U-23b] 2. Backup restore strict inner account check + CLI chainId filter PASS");
}

async function testWalAccountSwitchZombieRace() {
  // Simulate slow IDB read on Account A -> switch to Account B -> switch back to Account A
  // Ensure old reloadFromIdb from sessionGen 1 CANNOT resurrect zombies into sessionGen 3!
  const storeMap = new Map<string, any>();
  let releaseFirstGetAll!: () => void;
  let getAllCalls = 0;

  (globalThis as any).indexedDB = {
    open() {
      const req: any = {};
      queueMicrotask(() => {
        req.result = {
          objectStoreNames: { contains: () => true },
          transaction() {
            const tx: any = {};
            tx.objectStore = () => ({
              put(rec: any) {
                storeMap.set(rec.id, rec);
                queueMicrotask(() => tx.oncomplete?.());
              },
              index: () => ({
                getAll(acc: string) {
                  const r: any = {};
                  const callNum = ++getAllCalls;
                  const finish = () => {
                    r.result = Array.from(storeMap.values()).filter((x) => x.account === acc);
                    r.onsuccess?.();
                  };
                  if (callNum === 1) {
                    new Promise<void>((res) => { releaseFirstGetAll = res; }).then(finish);
                  } else {
                    queueMicrotask(finish);
                  }
                  return r;
                },
              }),
            });
            return tx;
          },
          close() {},
        };
        req.onsuccess?.();
      });
      return req;
    },
  };

  const accA = "0x1111111111111111111111111111111111111111";
  const accB = "0x2222222222222222222222222222222222222222";
  const keyA = await globalThis.crypto.subtle.importKey("raw", new Uint8Array(32).fill(1), { name: "AES-GCM" }, false, ["encrypt", "decrypt"]);
  const keyB = await globalThis.crypto.subtle.importKey("raw", new Uint8Array(32).fill(2), { name: "AES-GCM" }, false, ["encrypt", "decrypt"]);

  const wal = new EncryptedIndexedDbWal();
  wal.setSessionKey(accA, keyA, 31337);
  await wal.appendAsync({
    fleetId: "1",
    action: "move",
    fromX: "0", fromY: "0", fromZ: "0",
    toX: "9", toY: "9", toZ: "9",
    salt: "0xdead",
    targetCoordHash: "0xbeef",
  });

  // Start slow reload on session A (gen 1) and yield until IDB getAll is in-flight
  const staleReloadPromise = wal.reloadFromIdb();
  await new Promise((r) => setTimeout(r, 10));
  // Immediately switch A -> B -> A while first reload is paused mid-flight
  wal.setSessionKey(accB, keyB, 31337);
  assert.equal(wal.getAll().length, 0, "Memory cache must clear immediately on switch to B");
  wal.setSessionKey(accA, keyA, 31337);
  assert.equal(wal.getAll().length, 0, "Memory cache must stay empty immediately on switch back to A");

  // Now release the stale gen-1 reload: it MUST NOT populate wal.entries!
  releaseFirstGetAll();
  await staleReloadPromise;
  assert.equal(wal.getAll().length, 0, "Stale gen-1 reload MUST NOT resurrect zombie entries after A->B->A switch");
  console.log("[U-23b] 3. WAL A->B->A account-switch zombie resurrection race prevented PASS");
}

async function testGate6ExplicitRpcError() {
  const htmlSrc = fs.readFileSync(INDEX_HTML_PATH, "utf8");
  const appSrc = fs.readFileSync(APP_JS_PATH, "utf8");
  assert.ok(htmlSrc.includes('id="btnRetryExploreRefundQuery"'), "index.html must include btnRetryExploreRefundQuery");
  assert.ok(htmlSrc.includes("重試查詢"), "index.html must label retry button 重試查詢");
  assert.ok(appSrc.includes("查詢過期退款失敗"), "app.js must show explicit error 查詢過期退款失敗 on RPC failure");
  assert.ok(appSrc.includes('if (el("btnRetryExploreRefundQuery"))'), "app.js must wire btnRetryExploreRefundQuery onclick");
  assert.ok(appSrc.includes("throwOnError: true"), "checkPendingExploreStatus must pass throwOnError: true to fetchLogsChunked");
  console.log("[U-23b] 4. Gate 6 explicit RPC error + retry button PASS");
}

async function main() {
  await testReleaseGateWhitelistAndCrossWiring();
  await testRestoreAndCliExportStrictFilters();
  await testWalAccountSwitchZombieRace();
  await testGate6ExplicitRpcError();
  console.log("ALL U-23b TESTS PASSED");
  process.exit(0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
