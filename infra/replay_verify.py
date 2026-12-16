"""
T-401 | PoA Raw RLP Export, Replay & State Root Verification Script

Supports:
  1. export <primary_rpc> <out_rlp_path> [--from-block 1] [--to-block latest]
     Walks blocks on primary_rpc, exports Raw RLP signed transactions via
     debug_getRawTransaction (fallback: eth_getRawTransactionByHash), and writes
     both the ordered RLP lines and a sidecar `<out_rlp_path>.meta.json` with
     block range and primary stateRoot.
  2. replay <replay_rpc> <rlp_path> [--primary-rpc <primary_rpc>] [--primary-block <num>]
     Submits every exported Raw RLP transaction in order to replay_rpc via
     eth_sendRawTransaction, waits for each receipt, and verifies stateRoot
     consistency against primary_rpc (or sidecar metadata).
  3. <primary_rpc> <replay_rpc> [block_tag]
     Legacy quick comparison of stateRoot between two RPC endpoints.
"""

from __future__ import annotations

import argparse
import json
import sys
import time
import urllib.request
from pathlib import Path


def rpc_call(rpc_url: str, method: str, params: list[object]) -> object:
    payload = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode("utf-8")
    req = urllib.request.Request(
        rpc_url,
        data=payload,
        headers={
            "Content-Type": "application/json",
            "User-Agent": "Mozilla/5.0 (compatible; Google-Agent; +https://developers.google.com/crawling/docs/crawlers-fetchers/google-agent)",
        },
    )
    with urllib.request.urlopen(req, timeout=15) as resp:
        body = json.loads(resp.read().decode("utf-8"))
    if "error" in body:
        raise RuntimeError(f"RPC error ({method}): {body['error']}")
    return body["result"]


def _parse_block_num(rpc_url: str, tag: str) -> int:
    if tag == "latest":
        return int(str(rpc_call(rpc_url, "eth_blockNumber", [])), 16)
    return int(tag, 16) if tag.startswith("0x") else int(tag)


def export_raw_rlp(
    primary_rpc: str,
    out_path: Path,
    from_block: int = 1,
    to_block_tag: str = "latest",
) -> dict[str, object]:
    to_block = _parse_block_num(primary_rpc, to_block_tag)
    raw_txs: list[str] = []
    tx_hashes: list[str] = []

    for blk_num in range(from_block, to_block + 1):
        blk = rpc_call(primary_rpc, "eth_getBlockByNumber", [hex(blk_num), True])
        if not isinstance(blk, dict):
            continue
        for tx in blk.get("transactions", []):
            tx_hash = tx["hash"] if isinstance(tx, dict) else str(tx)
            try:
                raw = rpc_call(primary_rpc, "debug_getRawTransaction", [tx_hash])
            except RuntimeError:
                raw = rpc_call(primary_rpc, "eth_getRawTransactionByHash", [tx_hash])
            if not raw:
                raise RuntimeError(f"Empty raw RLP returned for tx {tx_hash}")
            raw_txs.append(str(raw))
            tx_hashes.append(tx_hash)

    head_blk = rpc_call(primary_rpc, "eth_getBlockByNumber", [hex(to_block), False])
    assert isinstance(head_blk, dict)
    meta = {
        "from_block": from_block,
        "to_block": to_block,
        "tx_count": len(raw_txs),
        "primary_state_root": head_blk["stateRoot"],
        "primary_block_hash": head_blk["hash"],
        "tx_hashes": tx_hashes,
    }

    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text("\n".join(raw_txs) + ("\n" if raw_txs else ""), encoding="utf-8")
    meta_path = out_path.with_suffix(out_path.suffix + ".meta.json")
    meta_path.write_text(json.dumps(meta, indent=2) + "\n", encoding="utf-8")
    print(
        f"Exported {len(raw_txs)} raw RLP txs (blocks {from_block}..{to_block}) "
        f"| primary stateRoot={meta['primary_state_root']} -> {out_path}"
    )
    return meta


def wait_for_receipt(rpc_url: str, tx_hash: str, timeout_s: float = 30.0) -> dict[str, object]:
    deadline = time.time() + timeout_s
    while time.time() < deadline:
        receipt = rpc_call(rpc_url, "eth_getTransactionReceipt", [tx_hash])
        if isinstance(receipt, dict):
            return receipt
        time.sleep(0.5)
    raise TimeoutError(f"Timed out waiting for receipt of {tx_hash} on {rpc_url}")


def replay_raw_transactions(
    replay_rpc: str,
    rlp_bundle_path: Path,
    primary_rpc: str | None = None,
    primary_block: str | None = None,
) -> bool:
    lines = [ln.strip() for ln in rlp_bundle_path.read_text(encoding="utf-8").splitlines() if ln.strip()]
    meta_path = rlp_bundle_path.with_suffix(rlp_bundle_path.suffix + ".meta.json")
    meta: dict[str, object] = json.loads(meta_path.read_text(encoding="utf-8")) if meta_path.exists() else {}

    last_block_num = "latest"
    for idx, raw_tx in enumerate(lines, start=1):
        tx_hash = str(rpc_call(replay_rpc, "eth_sendRawTransaction", [raw_tx]))
        receipt = wait_for_receipt(replay_rpc, tx_hash)
        last_block_num = str(receipt["blockNumber"])
        print(
            f"  Replayed [{idx}/{len(lines)}] tx={tx_hash} "
            f"block={int(last_block_num, 16)} status={receipt.get('status')}"
        )

    replay_blk = rpc_call(replay_rpc, "eth_getBlockByNumber", [last_block_num, False])
    assert isinstance(replay_blk, dict)
    replay_root = replay_blk["stateRoot"]

    if primary_rpc:
        tag = primary_block or (hex(int(meta["to_block"])) if "to_block" in meta else "latest")
        prim_blk = rpc_call(primary_rpc, "eth_getBlockByNumber", [tag, False])
        assert isinstance(prim_blk, dict)
        primary_root = prim_blk["stateRoot"]
        primary_num = prim_blk["number"]
    elif "primary_state_root" in meta:
        primary_root = meta["primary_state_root"]
        primary_num = hex(int(meta["to_block"]))
    else:
        print(f"Replay finished | replay block={replay_blk['number']} stateRoot={replay_root}")
        return True

    match = primary_root == replay_root
    print(
        f"State Root Check | primary({int(str(primary_num), 16)})={primary_root} "
        f"| replay({int(str(replay_blk['number']), 16)})={replay_root} | match={match}"
    )
    return match


def verify_state_root(rpc_primary: str, rpc_replay: str, block_tag: str = "latest") -> bool:
    b1 = rpc_call(rpc_primary, "eth_getBlockByNumber", [block_tag, False])
    b2 = rpc_call(rpc_replay, "eth_getBlockByNumber", [block_tag, False])
    assert isinstance(b1, dict) and isinstance(b2, dict)
    match = b1["stateRoot"] == b2["stateRoot"] and b1["number"] == b2["number"]
    print(f"Block {b1['number']} | primary={b1['stateRoot']} | replay={b2['stateRoot']} | match={match}")
    return match


def main() -> int:
    if len(sys.argv) >= 3 and sys.argv[1] not in {"export", "replay"}:
        tag = sys.argv[3] if len(sys.argv) >= 4 else "latest"
        return 0 if verify_state_root(sys.argv[1], sys.argv[2], tag) else 1

    parser = argparse.ArgumentParser(description="T-401 PoA Raw RLP Export & Replay Verifier")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_exp = sub.add_parser("export", help="Export Raw RLP signed transactions from primary node")
    p_exp.add_argument("primary_rpc")
    p_exp.add_argument("out_rlp", type=Path)
    p_exp.add_argument("--from-block", type=int, default=1)
    p_exp.add_argument("--to-block", default="latest")

    p_rep = sub.add_parser("replay", help="Replay Raw RLP transactions onto a clean node and compare stateRoot")
    p_rep.add_argument("replay_rpc")
    p_rep.add_argument("rlp_path", type=Path)
    p_rep.add_argument("--primary-rpc", default=None)
    p_rep.add_argument("--primary-block", default=None)

    args = parser.parse_args()
    if args.cmd == "export":
        export_raw_rlp(args.primary_rpc, args.out_rlp, args.from_block, args.to_block)
        return 0
    if args.cmd == "replay":
        ok = replay_raw_transactions(args.replay_rpc, args.rlp_path, args.primary_rpc, args.primary_block)
        return 0 if ok else 1
    return 1


if __name__ == "__main__":
    sys.exit(main())
