"""
T-303 | Python Monte Carlo Simulator (Governance Tyranny + SignalLost Game Theory)
Pure Python 3.11+ with strict type hinting, zero on-chain contract dependency.
1. Simulates 500 cycles of linear governance to recommend PlanetWeight.
2. Compares 4 SignalLost evasion penalty schemes across attacker/defender EV.
"""

from __future__ import annotations

import json
from dataclasses import dataclass
from pathlib import Path
import numpy as np
import matplotlib.pyplot as plt


@dataclass(frozen=True)
class GovernanceConfig:
    cycles: int = 500
    n_players: int = 100
    whale_share: float = 0.05
    planet_weights: tuple[float, ...] = (0.5, 1.0, 2.0, 3.5, 5.0)
    seed: int = 42


@dataclass(frozen=True)
class SignalLostScheme:
    name: str
    evasion_tax_rate: float
    cargo_slash_rate: float
    immunity_hours: float
    recovery_fuel_cost: float


def simulate_governance(cfg: GovernanceConfig) -> dict[float, dict[str, float]]:
    rng = np.random.default_rng(cfg.seed)
    results: dict[float, dict[str, float]] = {}

    n_whales = max(1, int(cfg.n_players * cfg.whale_share))
    n_minnows = cfg.n_players - n_whales

    for pw in cfg.planet_weights:
        whale_power_hist: list[float] = []
        gini_hist: list[float] = []

        # Initial token holdings & planet ownership
        tokens = np.concatenate([
            rng.lognormal(mean=4.5, sigma=0.4, size=n_whales),
            rng.lognormal(mean=1.5, sigma=0.5, size=n_minnows),
        ])
        planets = np.concatenate([
            rng.integers(2, 6, size=n_whales).astype(float),
            rng.integers(0, 2, size=n_minnows).astype(float),
        ])

        for _ in range(cfg.cycles):
            # Linear governance power = tokens + pw * planets
            power = tokens + pw * planets
            total_power = float(np.sum(power))
            whale_ratio = float(np.sum(power[:n_whales]) / total_power)
            whale_power_hist.append(whale_ratio)

            # Voting outcome: whales push self-serving tax if whale_ratio > 0.5
            tyranny_bias = 1.02 if whale_ratio > 0.5 else 0.995
            tokens[:n_whales] *= tyranny_bias
            # Minnows occasionally discover new planets via exploration
            new_finds = rng.binomial(1, 0.08, size=n_minnows)
            planets[n_whales:] += new_finds * 0.2
            tokens += rng.normal(0.5, 0.2, size=cfg.n_players).clip(min=0.0)

            sorted_p = np.sort(power)
            n = len(sorted_p)
            idx = np.arange(1, n + 1)
            gini = float((2.0 * np.sum(idx * sorted_p)) / (n * np.sum(sorted_p)) - (n + 1) / n)
            gini_hist.append(gini)

        results[pw] = {
            "final_whale_share": whale_power_hist[-1],
            "mean_whale_share": float(np.mean(whale_power_hist)),
            "final_gini": gini_hist[-1],
            "tyranny_triggered_pct": float(np.mean(np.array(whale_power_hist) > 0.5) * 100.0),
        }
    return results


def simulate_signal_lost_schemes(n_trials: int = 10_000, seed: int = 42) -> list[dict[str, float | str]]:
    rng = np.random.default_rng(seed)
    schemes = [
        SignalLostScheme("A_Lenient_FeeOnly", evasion_tax_rate=0.05, cargo_slash_rate=0.00, immunity_hours=0.0, recovery_fuel_cost=10.0),
        SignalLostScheme("B_Moderate_15PctSlash", evasion_tax_rate=0.10, cargo_slash_rate=0.15, immunity_hours=0.0, recovery_fuel_cost=25.0),
        SignalLostScheme("C_Strict_30PctSlash_NoImmunity", evasion_tax_rate=0.15, cargo_slash_rate=0.30, immunity_hours=0.0, recovery_fuel_cost=40.0),
        SignalLostScheme("D_Draconian_50PctSlash", evasion_tax_rate=0.25, cargo_slash_rate=0.50, immunity_hours=0.0, recovery_fuel_cost=75.0),
    ]

    cargo_values = rng.uniform(100.0, 2000.0, size=n_trials)
    p_def_win = rng.uniform(0.25, 0.70, size=n_trials)
    ping_cost = 30.0
    battle_loot_ratio = 0.35

    rows: list[dict[str, float | str]] = []
    for s in schemes:
        # Defender EV if responding (fights with p_def_win; gets 8h immunity)
        ev_def_respond = p_def_win * (cargo_values * 0.15) - (1.0 - p_def_win) * (cargo_values * battle_loot_ratio)
        # Defender EV if evading (enters SignalLost, no immunity, pays recovery + slash)
        ev_def_evade = -(cargo_values * (s.evasion_tax_rate + s.cargo_slash_rate) + s.recovery_fuel_cost)
        evade_rate = float(np.mean(ev_def_evade > ev_def_respond) * 100.0)

        # Attacker EV accounting for defender evasion choice
        ev_att_when_respond = (1.0 - p_def_win) * (cargo_values * battle_loot_ratio) - ping_cost
        ev_att_when_evade = cargo_values * s.evasion_tax_rate - ping_cost
        att_ev = float(np.mean(np.where(ev_def_evade > ev_def_respond, ev_att_when_evade, ev_att_when_respond)))
        def_ev = float(np.mean(np.maximum(ev_def_respond, ev_def_evade)))

        rows.append({
            "scheme": s.name,
            "defender_ev": round(def_ev, 2),
            "attacker_ev": round(att_ev, 2),
            "evade_rationality_pct": round(evade_rate, 2),
        })
    return rows


def main() -> None:
    out_dir = Path(__file__).resolve().parent / "output"
    out_dir.mkdir(parents=True, exist_ok=True)

    gov = simulate_governance(GovernanceConfig())
    sl = simulate_signal_lost_schemes()

    # Plot 1: Governance PlanetWeight vs Whale Share & Gini
    weights = list(gov.keys())
    whale_shares = [gov[w]["final_whale_share"] * 100 for w in weights]
    ginis = [gov[w]["final_gini"] for w in weights]

    fig, (ax1, ax2) = plt.subplots(1, 2, figsize=(11, 4.5))
    ax1.plot(weights, whale_shares, marker="o", linewidth=2, color="#2563eb")
    ax1.axhline(50.0, color="#dc2626", linestyle="--", label="50% Tyranny Threshold")
    ax1.set_title("500-Cycle Governance: PlanetWeight vs Whale Power (%)")
    ax1.set_xlabel("PlanetWeight")
    ax1.set_ylabel("Final Whale Power Share (%)")
    ax1.legend()
    ax1.grid(alpha=0.3)

    names = [r["scheme"] for r in sl]
    evades = [r["evade_rationality_pct"] for r in sl]
    att_evs = [r["attacker_ev"] for r in sl]
    x = np.arange(len(names))
    ax2.bar(x - 0.18, evades, width=0.36, label="Rational Evasion (%)", color="#f59e0b")
    ax2.bar(x + 0.18, att_evs, width=0.36, label="Attacker EV ($FUEL)", color="#10b981")
    ax2.set_xticks(x)
    ax2.set_xticklabels(["A", "B", "C", "D"])
    ax2.set_title("SignalLost Penalty Schemes (10,000 Trials)")
    ax2.legend()
    ax2.grid(alpha=0.3)

    plt.tight_layout()
    chart_path = out_dir / "montecarlo_results.png"
    plt.savefig(chart_path, dpi=150)

    summary = {"governance": gov, "signal_lost": sl}
    with open(out_dir / "results.json", "w", encoding="utf-8") as f:
        json.dump(summary, f, indent=2)
    print(json.dumps(summary, indent=2))


if __name__ == "__main__":
    main()
