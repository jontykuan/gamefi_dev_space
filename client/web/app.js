import { encodeFunctionData, decodeFunctionResult, parseAbi } from "viem";

const RADAR_ABI = parseAbi([
  "function pings(uint256 pingId) external view returns (address pinger, uint32 sectorId, uint256 targetFleetId, uint64 deadline, bool resolved)",
  "function respondToPing(uint256 pingId, bytes calldata zkProof, bytes32 newCoordHash) external",
]);

const FSM_ABI = parseAbi([
  "function getFleetInfo(uint256 fleetId) external view returns ((address owner, uint8 state, uint64 lastActionAt, uint64 moveNonce, uint32 sectorId, bytes32 coordHash, uint256 dockedPlanetId, uint64 immuneUntil))",
]);

export const PRESETS = {
  baseSepolia: {
    rpc: "https://sepolia.base.org",
    radar: "0x1aA0558d85a0D734fd051e17eD0d29c6e01ac09c",
    fsm: "0x78a70e1ca4Bf68284bc616ebCf34a6A06fA8274e",
  },
  anvilOsaka: {
    rpc: "http://127.0.0.1:8545",
    radar: "",
    fsm: "",
  },
};

let activeAccount = null;
let activeChainId = null;
let srsReady = false;
let srsLoading = false;

const worker = new Worker("./dist/worker.js", { type: "module" });
const pendingProofs = new Map();
let proofReqCounter = 0;

function el(id) {
  return document.getElementById(id);
}

function setSrsStatus(ready, loading, text) {
  srsReady = ready;
  srsLoading = loading;
  el("srsStatus").textContent = text;
  const btn = el("btnProve");
  btn.disabled = !ready;
  btn.title = ready ? "" : "SRS 預載未完成前無法產生真實 ZK proof";
}

function storageKey(chainId, fsmAddr, fleetId) {
  return `aether:fleet:${chainId}:${fsmAddr.toLowerCase()}:${fleetId}`;
}

export function loadLocalFleetSecret(chainId, fsmAddr, fleetId) {
  try {
    const raw = localStorage.getItem(storageKey(chainId, fsmAddr, fleetId));
    return raw ? JSON.parse(raw) : null;
  } catch {
    return null;
  }
}

export function saveLocalFleetSecret(chainId, fsmAddr, fleetId, data) {
  localStorage.setItem(storageKey(chainId, fsmAddr, fleetId), JSON.stringify(data));
}

export function generateRandomSalt() {
  const bytes = new Uint8Array(16);
  crypto.getRandomValues(bytes);
  let hex = "0x";
  for (const b of bytes) hex += b.toString(16).padStart(2, "0");
  return BigInt(hex).toString();
}

async function rpc(method, params = []) {
  const url = el("rpc").value.trim();
  const res = await fetch(url, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: Date.now(), method, params }),
  });
  const json = await res.json();
  if (json.error) throw new Error(json.error.message || JSON.stringify(json.error));
  return json.result;
}

async function ethCall(to, data) {
  return rpc("eth_call", [{ to, data }, "latest"]);
}

async function getLatestBlock() {
  const b = await rpc("eth_getBlockByNumber", ["latest", false]);
  return {
    number: BigInt(b.number),
    timestamp: BigInt(b.timestamp),
  };
}

async function sendTx(to, data, gasLimit = "0x186a00") {
  if (window.ethereum) {
    const accounts = await window.ethereum.request({ method: "eth_requestAccounts" });
    activeAccount = accounts[0];
    return window.ethereum.request({
      method: "eth_sendTransaction",
      params: [{ from: activeAccount, to, data, gas: gasLimit }],
    });
  }
  if (!activeAccount) {
    const accs = await rpc("eth_accounts");
    activeAccount = accs[0];
  }
  if (!activeAccount) {
    throw new Error("無可用簽名帳戶（請連接 MetaMask 或使用已解鎖帳戶的本地 RPC）");
  }
  return rpc("eth_sendTransaction", [{ from: activeAccount, to, data, gas: gasLimit }]);
}

async function waitForReceipt(txHash, timeoutMs = 45000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    const receipt = await rpc("eth_getTransactionReceipt", [txHash]);
    if (receipt) return receipt;
    await new Promise((r) => setTimeout(r, 400));
  }
  throw new Error(`等待交易回執逾時: ${txHash}`);
}

function proveInWorker(payload) {
  return new Promise((resolve, reject) => {
    const reqId = ++proofReqCounter;
    pendingProofs.set(reqId, { resolve, reject });
    worker.postMessage({ type: "prove", reqId, payload });
  });
}

worker.onmessage = (e) => {
  const msg = e.data || {};
  if (msg.type === "ready") {
    setSrsStatus(true, false, `SRS 狀態：已就緒（冷啟動初始化 ${msg.initMs} ms）`);
    return;
  }
  if (msg.type === "proof") {
    // Resolve latest pending proof (sequential UI flow)
    const firstKey = pendingProofs.keys().next().value;
    if (firstKey !== undefined) {
      const { resolve } = pendingProofs.get(firstKey);
      pendingProofs.delete(firstKey);
      resolve(msg);
    }
    return;
  }
  if (msg.type === "error") {
    if (msg.stage === "init") {
      setSrsStatus(false, false, `SRS 狀態：預載失敗（${msg.message}）`);
      return;
    }
    const firstKey = pendingProofs.keys().next().value;
    if (firstKey !== undefined) {
      const { reject } = pendingProofs.get(firstKey);
      pendingProofs.delete(firstKey);
      reject(new Error(msg.message));
    }
  }
};

function startSrsPreload() {
  if (srsReady || srsLoading) return;
  setSrsStatus(false, true, "SRS 狀態：載入中（正在初始化 Noir / Barretenberg WASM 與 CRS）...");
  worker.postMessage({ type: "init", circuitUrl: "../artifacts/move_circuit.json" });
}

async function fetchChainFleetAndPing(radarAddr, fsmAddr, fleetId, pingId) {
  const fleetCalldata = encodeFunctionData({
    abi: FSM_ABI,
    functionName: "getFleetInfo",
    args: [fleetId],
  });
  const fleetRaw = await ethCall(fsmAddr, fleetCalldata);
  const fleetInfo = decodeFunctionResult({
    abi: FSM_ABI,
    functionName: "getFleetInfo",
    data: fleetRaw,
  });

  const pingCalldata = encodeFunctionData({
    abi: RADAR_ABI,
    functionName: "pings",
    args: [pingId],
  });
  const pingRaw = await ethCall(radarAddr, pingCalldata);
  const [pinger, pingSectorId, targetFleetId, deadline, resolved] = decodeFunctionResult({
    abi: RADAR_ABI,
    functionName: "pings",
    data: pingRaw,
  });

  return { fleetInfo, ping: { pinger, sectorId: pingSectorId, targetFleetId, deadline, resolved } };
}

function hydrateLocalFleetFields() {
  const fsmAddr = el("fsmContract").value.trim();
  const fleetId = el("fleetId").value.trim();
  if (!activeChainId || !fsmAddr || !fleetId) return;
  const saved = loadLocalFleetSecret(activeChainId, fsmAddr, fleetId);
  if (saved) {
    el("ox").value = saved.x;
    el("oy").value = saved.y;
    el("oz").value = saved.z;
    el("osalt").value = saved.salt;
  }
}

el("btnPresetBase").onclick = () => {
  el("rpc").value = PRESETS.baseSepolia.rpc;
  el("radarContract").value = PRESETS.baseSepolia.radar;
  el("fsmContract").value = PRESETS.baseSepolia.fsm;
};

el("btnPresetAnvil").onclick = () => {
  el("rpc").value = PRESETS.anvilOsaka.rpc;
};

el("btnConnect").onclick = async () => {
  try {
    const chainHex = await rpc("eth_chainId");
    activeChainId = parseInt(chainHex, 16);
    const blockNum = await rpc("eth_blockNumber");
    if (window.ethereum) {
      const accs = await window.ethereum.request({ method: "eth_requestAccounts" });
      activeAccount = accs[0] || null;
    } else {
      const accs = await rpc("eth_accounts");
      activeAccount = accs[0] || null;
    }
    el("connLog").textContent = `已連線 | ChainId=${activeChainId} | Block=${parseInt(blockNum, 16)} | Account=${activeAccount ?? "(唯讀)"}`;
    hydrateLocalFleetFields();
    startSrsPreload();
  } catch (err) {
    el("connLog").textContent = "連線失敗: " + err.message;
  }
};

el("btnSyncFleet").onclick = async () => {
  const log = el("proveLog");
  try {
    const radarAddr = el("radarContract").value.trim();
    const fsmAddr = el("fsmContract").value.trim();
    const fleetId = BigInt(el("fleetId").value.trim());
    const pingId = BigInt(el("pingId").value.trim());
    const { fleetInfo, ping } = await fetchChainFleetAndPing(radarAddr, fsmAddr, fleetId, pingId);
    hydrateLocalFleetFields();
    log.textContent = JSON.stringify(
      {
        fleetId: fleetId.toString(),
        owner: fleetInfo.owner,
        state: Number(fleetInfo.state),
        sectorId: Number(fleetInfo.sectorId),
        moveNonce: fleetInfo.moveNonce.toString(),
        lastActionAt: fleetInfo.lastActionAt.toString(),
        coordHash: fleetInfo.coordHash,
        ping: {
          pingId: pingId.toString(),
          targetFleetId: ping.targetFleetId.toString(),
          deadline: ping.deadline.toString(),
          resolved: ping.resolved,
        },
      },
      null,
      2
    );
  } catch (err) {
    log.textContent = "讀取鏈上狀態失敗: " + err.message;
  }
};

el("btnProve").onclick = async () => {
  const log = el("proveLog");
  if (!srsReady) {
    log.textContent = "無法產證：SRS 尚未預載完成，請先連線錢包/RPC 並等待 SRS 就緒。";
    return;
  }

  try {
    const radarAddr = el("radarContract").value.trim();
    const fsmAddr = el("fsmContract").value.trim();
    const fleetId = BigInt(el("fleetId").value.trim());
    const pingId = BigInt(el("pingId").value.trim());
    const oldX = BigInt(el("ox").value.trim());
    const oldY = BigInt(el("oy").value.trim());
    const oldZ = BigInt(el("oz").value.trim());
    const oldSalt = el("osalt").value.trim();
    const newX = BigInt(el("nx").value.trim());
    const newY = BigInt(el("ny").value.trim());
    const newZ = BigInt(el("nz").value.trim());
    const newSalt = (el("nsalt").value.trim() || generateRandomSalt());
    el("nsalt").value = newSalt;

    const { fleetInfo, ping } = await fetchChainFleetAndPing(radarAddr, fsmAddr, fleetId, pingId);
    if (ping.resolved) {
      throw new Error(`Ping #${pingId} 已結算 (resolved=true)`);
    }
    if (ping.targetFleetId !== fleetId) {
      throw new Error(`Ping #${pingId} 目標艦隊為 #${ping.targetFleetId}，非 #${fleetId}`);
    }

    const lastActionAt = BigInt(fleetInfo.lastActionAt);
    const sectorId = BigInt(fleetInfo.sectorId);
    const oldNonce = BigInt(fleetInfo.moveNonce);

    async function proveAndSend(attempt) {
      const latestBefore = await getLatestBlock();
      let targetTs = latestBefore.timestamp + 1n;
      let elapsedSec = targetTs - lastActionAt;
      if (elapsedSec <= 0n) elapsedSec = 1n;

      log.textContent = `[Attempt ${attempt}] 正在計算真實 UltraHonk Proof (targetTs=${targetTs}, elapsedSec=${elapsedSec})...`;
      let proofRes = await proveInWorker({
        expectedOldCoordHash: fleetInfo.coordHash,
        sectorId: sectorId.toString(),
        oldNonce: oldNonce.toString(),
        elapsedSec: elapsedSec.toString(),
        oldX: oldX.toString(),
        oldY: oldY.toString(),
        oldZ: oldZ.toString(),
        oldSalt,
        newX: newX.toString(),
        newY: newY.toString(),
        newZ: newZ.toString(),
        newSalt,
      });

      // 送出前再查一次最新區塊，若預測已過期就立即重產
      const latestCheck = await getLatestBlock();
      if (latestCheck.timestamp > targetTs) {
        targetTs = latestCheck.timestamp + 1n;
        elapsedSec = targetTs - lastActionAt;
        log.textContent = `[Attempt ${attempt}] 預測時間戳已過期，重新產證 (targetTs=${targetTs}, elapsedSec=${elapsedSec})...`;
        proofRes = await proveInWorker({
          expectedOldCoordHash: fleetInfo.coordHash,
          sectorId: sectorId.toString(),
          oldNonce: oldNonce.toString(),
          elapsedSec: elapsedSec.toString(),
          oldX: oldX.toString(),
          oldY: oldY.toString(),
          oldZ: oldZ.toString(),
          oldSalt,
          newX: newX.toString(),
          newY: newY.toString(),
          newZ: newZ.toString(),
          newSalt,
        });
      }

      const calldata = encodeFunctionData({
        abi: RADAR_ABI,
        functionName: "respondToPing",
        args: [pingId, proofRes.proofHex, proofRes.newCoordHash],
      });

      const txHash = await sendTx(radarAddr, calldata);
      const receipt = await waitForReceipt(txHash);
      const txBlock = await rpc("eth_getBlockByNumber", [receipt.blockNumber, false]);
      const actualTs = BigInt(txBlock.timestamp);

      return { receipt, txHash, actualTs, targetTs, elapsedSec, proofRes };
    }

    let outcome = await proveAndSend(1);
    let retried = false;
    if (outcome.receipt.status === "0x0" && outcome.actualTs !== outcome.targetTs) {
      retried = true;
      outcome = await proveAndSend(2);
    }

    if (outcome.receipt.status === "0x1") {
      const chainId = activeChainId ?? parseInt(await rpc("eth_chainId"), 16);
      saveLocalFleetSecret(chainId, fsmAddr, fleetId.toString(), {
        x: newX.toString(),
        y: newY.toString(),
        z: newZ.toString(),
        salt: newSalt,
      });
    }

    log.textContent = JSON.stringify(
      {
        status: outcome.receipt.status,
        txHash: outcome.txHash,
        blockNumber: parseInt(outcome.receipt.blockNumber, 16),
        gasUsed: parseInt(outcome.receipt.gasUsed, 16),
        retriedOnDrift: retried,
        targetTs: outcome.targetTs.toString(),
        actualTs: outcome.actualTs.toString(),
        elapsedSec: outcome.elapsedSec.toString(),
        witnessMs: outcome.proofRes.witnessMs,
        proveMs: outcome.proofRes.proveMs,
        totalMs: outcome.proofRes.totalMs,
        newCoordHash: outcome.proofRes.newCoordHash,
      },
      null,
      2
    );
  } catch (err) {
    log.textContent = "產證或送鏈失敗: " + err.message;
  }
};

// Raw calldata helper preserved for manual market / combat debugging
el("btnSendRaw").onclick = async () => {
  const to = el("radarContract").value.trim();
  const data = el("rawData").value.trim() || "0x";
  try {
    const txHash = await sendTx(to, data);
    const receipt = await waitForReceipt(txHash);
    el("marketLog").textContent = JSON.stringify(
      { txHash, status: receipt?.status, gasUsed: receipt?.gasUsed ? parseInt(receipt.gasUsed, 16) : null },
      null,
      2
    );
  } catch (err) {
    el("marketLog").textContent = "交易失敗: " + err.message;
  }
};
