// U-07: VisualAssetRegistry, Low-Angle Sprite Stacking Canvas (pauses rAF in Terminal mode / document.hidden),
//       T_ping Latency Benchmark, and CLI Daemon Config Exporter.

import type { Hex } from "viem";
import type { DesktopCenterMode } from "../u02/shell-controller.ts";

export interface SpriteLayerDef {
  zOffsetPx: number;
  width: number;
  height: number;
  fillStyle: string;
  strokeStyle?: string;
}

export interface SpriteStackAsset {
  id: string;
  label: string;
  category: "ship" | "planet" | "facility";
  layers: SpriteLayerDef[];
}

export class VisualAssetRegistry {
  private readonly assets = new Map<string, SpriteStackAsset>();

  constructor() {
    this.registerDefaults();
  }

  private registerDefaults(): void {
    const defaults: SpriteStackAsset[] = [
      {
        id: "ship:pioneer",
        label: "開拓者艦",
        category: "ship",
        layers: [
          { zOffsetPx: 0, width: 22, height: 14, fillStyle: "#38bdf8", strokeStyle: "#0c4a6e" },
          { zOffsetPx: 3, width: 18, height: 10, fillStyle: "#7dd3fc" },
          { zOffsetPx: 6, width: 10, height: 6, fillStyle: "#e0f2fe" },
        ],
      },
      {
        id: "ship:frigate",
        label: "量產護衛艦",
        category: "ship",
        layers: [
          { zOffsetPx: 0, width: 28, height: 18, fillStyle: "#6366f1", strokeStyle: "#1e1b4b" },
          { zOffsetPx: 3, width: 22, height: 13, fillStyle: "#818cf8" },
          { zOffsetPx: 6, width: 14, height: 8, fillStyle: "#c7d2fe" },
          { zOffsetPx: 9, width: 8, height: 4, fillStyle: "#f8fafc" },
        ],
      },
      {
        id: "planet:main",
        label: "主星",
        category: "planet",
        layers: [
          { zOffsetPx: 0, width: 44, height: 44, fillStyle: "#0284c7" },
          { zOffsetPx: 4, width: 40, height: 40, fillStyle: "#0ea5e9" },
          { zOffsetPx: 8, width: 32, height: 32, fillStyle: "#38bdf8" },
        ],
      },
      {
        id: "planet:public_port",
        label: "公開商港星球",
        category: "planet",
        layers: [
          { zOffsetPx: 0, width: 34, height: 34, fillStyle: "#059669" },
          { zOffsetPx: 4, width: 28, height: 28, fillStyle: "#10b981" },
          { zOffsetPx: 8, width: 20, height: 20, fillStyle: "#6ee7b7" },
        ],
      },
      {
        id: "facility:shipyard_lv3",
        label: "高級專業船廠 Lv.3",
        category: "facility",
        layers: [
          { zOffsetPx: 0, width: 26, height: 20, fillStyle: "#d97706" },
          { zOffsetPx: 4, width: 20, height: 14, fillStyle: "#f59e0b" },
          { zOffsetPx: 8, width: 12, height: 8, fillStyle: "#fde68a" },
        ],
      },
    ];
    for (const a of defaults) this.assets.set(a.id, a);
  }

  register(asset: SpriteStackAsset): void {
    this.assets.set(asset.id, asset);
  }

  get(id: string): SpriteStackAsset | undefined {
    return this.assets.get(id);
  }

  list(): SpriteStackAsset[] {
    return Array.from(this.assets.values());
  }
}

export interface SpriteEntityInstance {
  id: string;
  assetId: string;
  x: number;
  y: number;
  angleRad: number;
}

export interface RafHostLike {
  requestAnimationFrame: (cb: (ts: number) => void) => number;
  cancelAnimationFrame: (handle: number) => void;
  isDocumentHidden: () => boolean;
}

export interface Canvas2DContextLike {
  clearRect(x: number, y: number, w: number, h: number): void;
  save(): void;
  restore(): void;
  translate(x: number, y: number): void;
  rotate(angle: number): void;
  fillStyle: string;
  strokeStyle: string;
  fillRect(x: number, y: number, w: number, h: number): void;
  strokeRect?(x: number, y: number, w: number, h: number): void;
}

export type PauseReason = "terminal_mode" | "document_hidden" | "manual" | null;

/**
 * Low-angle Sprite Stacking Canvas renderer.
 * Automatically cancels rAF when switching to Terminal mode or when document.hidden is true.
 */
export class LowAngleSpriteStackRenderer {
  private readonly registry: VisualAssetRegistry;
  private readonly rafHost: RafHostLike;
  private readonly ctx: Canvas2DContextLike | null;
  private readonly width: number;
  private readonly height: number;
  private readonly pitchScale: number; // sin(tiltAngleDeg) for low-angle stacking

  private entities: SpriteEntityInstance[] = [];
  private mode: DesktopCenterMode = "tactical";
  private manualPaused = false;
  private rafHandle: number | null = null;
  private rafTicks = 0;

  constructor(params: {
    registry: VisualAssetRegistry;
    rafHost: RafHostLike;
    ctx: Canvas2DContextLike | null;
    width?: number;
    height?: number;
    tiltAngleDeg?: number;
  }) {
    this.registry = params.registry;
    this.rafHost = params.rafHost;
    this.ctx = params.ctx;
    this.width = params.width ?? 640;
    this.height = params.height ?? 360;
    const tiltDeg = params.tiltAngleDeg ?? 22;
    this.pitchScale = Math.sin((tiltDeg * Math.PI) / 180);
  }

  setEntities(entities: SpriteEntityInstance[]): void {
    this.entities = entities;
  }

  getPauseReason(): PauseReason {
    if (this.manualPaused) return "manual";
    if (this.mode === "terminal") return "terminal_mode";
    if (this.rafHost.isDocumentHidden()) return "document_hidden";
    return null;
  }

  isRunning(): boolean {
    return this.rafHandle !== null;
  }

  getRafTicks(): number {
    return this.rafTicks;
  }

  setBridgeMode(mode: DesktopCenterMode): void {
    this.mode = mode;
    this.syncLifecycle();
  }

  onVisibilityChange(): void {
    this.syncLifecycle();
  }

  start(): void {
    this.manualPaused = false;
    this.syncLifecycle();
  }

  stop(): void {
    this.manualPaused = true;
    this.cancelLoop();
  }

  private cancelLoop(): void {
    if (this.rafHandle !== null) {
      this.rafHost.cancelAnimationFrame(this.rafHandle);
      this.rafHandle = null;
    }
  }

  private syncLifecycle(): void {
    if (this.getPauseReason() !== null) {
      this.cancelLoop();
      return;
    }
    if (this.rafHandle === null) {
      this.scheduleNextFrame();
    }
  }

  private scheduleNextFrame(): void {
    this.rafHandle = this.rafHost.requestAnimationFrame(() => {
      if (this.getPauseReason() !== null) {
        this.rafHandle = null;
        return;
      }
      this.rafTicks += 1;
      this.renderFrame();
      this.scheduleNextFrame();
    });
  }

  renderFrame(): void {
    if (!this.ctx) return;
    this.ctx.clearRect(0, 0, this.width, this.height);
    for (const ent of this.entities) {
      const asset = this.registry.get(ent.assetId);
      if (!asset) continue;
      for (const layer of asset.layers) {
        this.ctx.save();
        const yLift = layer.zOffsetPx * this.pitchScale;
        this.ctx.translate(ent.x, ent.y - yLift);
        this.ctx.rotate(ent.angleRad);
        this.ctx.fillStyle = layer.fillStyle;
        this.ctx.fillRect(-layer.width / 2, -layer.height / 2, layer.width, layer.height);
        if (layer.strokeStyle && this.ctx.strokeRect) {
          this.ctx.strokeStyle = layer.strokeStyle;
          this.ctx.strokeRect(-layer.width / 2, -layer.height / 2, layer.width, layer.height);
        }
        this.ctx.restore();
      }
    }
  }
}

export interface TPingResult {
  samplesMs: number[];
  medianMs: number;
  p95Ms: number;
  maxMs: number;
  withinSla: boolean;
  slaTargetMs: number;
}

export async function runTPingBenchmark(
  pingFn: () => Promise<void>,
  iterations = 5,
  slaTargetMs = 1500
): Promise<TPingResult> {
  const samplesMs: number[] = [];
  for (let i = 0; i < iterations; i++) {
    const t0 = performance.now();
    await pingFn();
    samplesMs.push(Math.round((performance.now() - t0) * 100) / 100);
  }
  const sorted = [...samplesMs].sort((a, b) => a - b);
  const medianMs = sorted[Math.floor(sorted.length / 2)] ?? 0;
  const p95Ms = sorted[Math.min(sorted.length - 1, Math.floor(sorted.length * 0.95))] ?? 0;
  const maxMs = sorted[sorted.length - 1] ?? 0;
  return {
    samplesMs,
    medianMs,
    p95Ms,
    maxMs,
    withinSla: p95Ms <= slaTargetMs,
    slaTargetMs,
  };
}

export interface CliDaemonExportPayload {
  schema: "aether-cli-daemon-v1";
  exportedAtIso: string;
  chainId: number;
  rpcUrls: string[];
  account: Hex;
  playerAddress: Hex;
  watchedFleetIds: string[];
  encryptedCoordSnapshotB64: string;
  securityNote: string;
}

export function buildCliDaemonExport(params: {
  chainId: number;
  rpcUrls: string[];
  account?: Hex;
  playerAddress: Hex;
  watchedFleetIds: bigint[];
  encryptedCoordSnapshotB64: string;
}): CliDaemonExportPayload {
  const acct = params.account || params.playerAddress;
  return {
    schema: "aether-cli-daemon-v1",
    exportedAtIso: new Date().toISOString(),
    chainId: params.chainId,
    rpcUrls: params.rpcUrls,
    account: acct,
    playerAddress: params.playerAddress,
    watchedFleetIds: params.watchedFleetIds.map((id) => id.toString()),
    encryptedCoordSnapshotB64: params.encryptedCoordSnapshotB64,
    securityNote:
      "本匯出檔不含錢包私鑰，僅包含多 RPC 清單與加密座標快照 Base64；換機前請優先停泊公開星球或寂靜港。",
  };
}
