"""Plot successful route hop counts and delivery versus owner correctness."""
import argparse
import csv
from pathlib import Path
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

ROOT = Path(__file__).resolve().parents[1]


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--historical", action="store_true")
    args = p.parse_args()
    source = ROOT / ("data/historical" if args.historical else "results")
    with (source / "routing_summary.csv").open() as f:
        rows = list(csv.DictReader(f))
    output = ROOT / "docs/figures" if args.historical else source
    prefix = "historical_" if args.historical else ""
    fig, ax = plt.subplots(figsize=(8,4.5))
    for phase, label in [("normal", "Normal workload"), ("validation", "Arbitrary keys"),
                         ("crash", "Node crash"), ("restored", "Restored link")]:
        group = [r for r in rows if r["phase"] == phase and r["median_mean_hops"]]
        ax.plot([int(r["nodes"]) for r in group], [float(r["median_mean_hops"]) for r in group],
                marker="o", label=label)
    ax.set(xlabel="Initial peers", ylabel="Mean hops (median across runs)",
           title="Routing hops by workload")
    ax.grid(alpha=.25)
    ax.legend()
    fig.tight_layout()
    fig.savefig(output / (prefix+"routing.png"), dpi=150)
    plt.close(fig)
    group = [r for r in rows if r["phase"] in ("crash","temporary","restored","permanent") and r["requests"] and int(r["requests"])]
    fig, ax = plt.subplots(figsize=(10,4.8))
    x = list(range(len(group)))
    ax.bar([v-.19 for v in x], [int(r["delivered"])/int(r["requests"])*100 for r in group],
           width=.38, label="Delivered", color="#2765bd")
    ax.bar([v+.19 for v in x], [int(r["correct_destinations"])/int(r["requests"])*100 for r in group],
           width=.38, label="Correct global owner", color="#df832c")
    ax.set_xticks(x, [f'{r["nodes"]}\n{r["phase"]}' for r in group], rotation=35, ha="right")
    ax.set(ylabel="Share of requests (%)", title="Failure experiments: delivery vs. ownership", ylim=(0,110))
    ax.grid(axis="y", alpha=.25)
    ax.legend(loc="upper center", ncol=2)
    fig.tight_layout()
    fig.savefig(output / (prefix+"failures.png"), dpi=150)
    plt.close(fig)


if __name__ == "__main__":
    main()
