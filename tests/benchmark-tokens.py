"""Count literal synthetic output tokens, not model billing or whole prompts.

Run with an explicitly installed/pinned tiktoken version and cached encoding data.
The input/results stay local. The script makes no model API calls.
"""
import argparse
import importlib.metadata
import json
from pathlib import Path
import statistics

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("results", type=Path)
    parser.add_argument("--encoding", required=True, help="Explicit tiktoken encoding")
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    import tiktoken
    encoding = tiktoken.get_encoding(args.encoding)
    payload = json.loads(args.results.read_text(encoding="utf-8-sig"))
    samples = payload["agent"]["samples"]
    if not samples:
        raise ValueError("No agent samples")
    rows = []
    for sample in samples:
        inputs = sample["tokenInputs"]
        counts = {}
        for key in ("stdout", "stderr", "inspection"):
            value = inputs[key]
            if len(value.encode("utf-8")) != sample[key + "Bytes"]:
                raise ValueError("Byte accounting mismatch")
            counts[key] = len(encoding.encode_ordinary(value))
        if sum(sample[k + "Bytes"] for k in counts) != sample["bytes"]:
            raise ValueError("Total byte accounting mismatch")
        rows.append({
            "scenario": sample["scenario"], "variant": sample["variant"],
            "repetition": sample["repetition"], "tokens": sum(counts.values()),
            "streams": counts
        })
    groups = []
    for scenario, variant in sorted({(x["scenario"], x["variant"]) for x in rows}):
        values = [x["tokens"] for x in rows if x["scenario"] == scenario and x["variant"] == variant]
        groups.append({"scenario": scenario, "variant": variant, "n": len(values),
                       "medianOutputTokens": statistics.median(values)})
    with args.output.open("x", encoding="utf-8") as f:
        json.dump({"encoding": args.encoding, "tiktokenVersion": importlib.metadata.version("tiktoken"),
                   "method": "Sum of literal tokens in separate LF-normalized stdout, stderr and inspection streams; no message framing or tool-call overhead.",
                   "samples": rows, "groups": groups}, f, indent=2)
        f.write("\n")

if __name__ == "__main__":
    main()
