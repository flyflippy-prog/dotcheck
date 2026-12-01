"""Produce a numeric-only benchmark report from reviewed local synthetic evidence."""
import argparse
import json
import math
import statistics
from pathlib import Path

CASES = {
    "green": ("passed", 0), "failing-stack": ("tests_failed", 1),
    "warnings": ("diagnostics_exceeded", 1), "skipped": ("skipped_disallowed", 1),
    "counter-conflict": ("report_invalid", 2), "timeout": ("timeout", 124)
}
WORKLOADS = ("startup", "reader10000", "journal1000")
HASHES = {
    "1.0.0": "6f3f10f67dad5d22abb2aead15081b3cd0019d126598a6793e3f16e098a30991",
    "1.1.0": "1c7966c09a6f8e6cd0d43d9bb030f84a586e1e7bff6f8552634eeb1759a08655"
}

def load(path):
    return json.loads(path.read_text(encoding="utf-8-sig"))

def number(value):
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value) or value < 0:
        raise ValueError(f"Invalid numeric measurement: {value!r}")
    return value

def stats(values):
    valid = [number(x) for x in values if x is not None]
    quartiles = statistics.quantiles(valid, n=4, method="inclusive") if len(valid) >= 2 else None
    return {"n": len(valid), "missing": len(values) - len(valid),
            "median": statistics.median(valid) if valid else None,
            "q1": quartiles[0] if quartiles else None,
            "q3": quartiles[2] if quartiles else None,
            "min": min(valid) if valid else None, "max": max(valid) if valid else None}

def comparison(reference, candidate):
    if len(reference) != len(candidate):
        raise ValueError("Unpaired samples")
    pairs = [(r, c) for r, c in zip(reference, candidate) if r is not None and c is not None]
    deltas = [c-r for r,c in pairs]
    ratios = [c/r for r,c in pairs if r > 0]
    return {"reference": stats(reference), "candidate": stats(candidate),
            "pairedCount": len(pairs),
            "medianCandidateMinusReference": statistics.median(deltas) if deltas else None,
            "medianCandidateOverReference": statistics.median(ratios) if ratios else None,
            "ratioCount": len(ratios)}

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("evidence", type=Path)
    parser.add_argument("--tokens", type=Path)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    env = load(args.evidence / "environment.json")
    data = load(args.evidence / "results.json")
    n = env["repetitions"]
    if env["protocolVersion"] != 1 or n != data["repetitions"] or n not in range(3, 32, 2):
        raise ValueError("Unexpected protocol or repetitions")
    if {p["version"]: p["zipSha256"].lower() for p in env["packages"]} != HASHES:
        raise ValueError("Release hash metadata mismatch")
    for p, k in zip(sorted(env["packages"], key=lambda p:p["version"]), ("reference","candidate")):
        if p["exeSha256"].lower() != data[k]["sha256"].lower():
            raise ValueError("Measured executable hash mismatch")

    version_results = []
    version_groups = {(r["workload"],r["variant"]): r for r in data["results"]}
    if len(data["results"]) != 6 or set(version_groups) != {(w,v) for w in WORKLOADS for v in ("reference","candidate")}:
        raise ValueError("Incomplete version comparison")
    for w in WORKLOADS:
        ref, cand = [version_groups[w,v]["samples"] for v in ("reference","candidate")]
        if len(ref) != n or len(cand) != n:
            raise ValueError("Incomplete version samples")
        rows = {v: [{k: number(s[k]) if s[k] is not None else None
                     for k in ("milliseconds","peakRootBytes")} for s in group]
                for v,group in (("reference",ref),("candidate",cand))}
        version_results.append({"workload":w,"samples":rows,
            "metrics": {k: comparison([s[k] for s in rows["reference"]],[s[k] for s in rows["candidate"]])
                        for k in ("milliseconds","peakRootBytes")}})

    index = {}
    metrics = ("bytes","stdoutBytes","stderrBytes","inspectionBytes","actions","repeatedTestRuns",
               "firstUsefulMs","totalMs","childIntervalMs","outsideChildIntervalMs")
    for s in data["agent"]["samples"]:
        case, variant, rep = s["scenario"], s["variant"], s["repetition"]
        key = case,variant,rep
        if key in index or case not in CASES or variant not in ("baseline","wrapper") or rep not in range(1,n+1):
            raise ValueError("Unexpected or duplicate agent sample")
        expected, exit_code = CASES[case]
        if s["expectedOutcome"] != expected:
            raise ValueError("Unexpected diagnostic")
        if variant == "wrapper" and (s["exit"] != exit_code or s["outcome"] != expected or
                s["processTreeCompleted"] is not True or s["journalRecorded"] is not True):
            raise ValueError("Unconfirmed wrapper sample")
        if variant == "baseline" and s["diagnosticAssertionPassed"] is not True:
            raise ValueError("Unconfirmed baseline sample")
        row = {k: number(s[k]) if s[k] is not None else None for k in metrics}
        if row["bytes"] != sum(row[k] for k in ("stdoutBytes","stderrBytes","inspectionBytes")):
            raise ValueError("Byte accounting mismatch")
        if row["repeatedTestRuns"] != 0:
            raise ValueError("Unexpected repeated execution")
        row.update(repetition=rep, orderPosition=number(s["orderPosition"]), exit=s["exit"], nativeExit=s["nativeExit"])
        if variant == "wrapper":
            row["warningDiagnostics"] = number(s["warningDiagnostics"])
        index[key] = row
    if len(index) != len(CASES)*2*n:
        raise ValueError("Incomplete paired agent samples")
    token_metadata = None
    if args.tokens:
        t = load(args.tokens)
        seen = set()
        for row in t["samples"]:
            key = row["scenario"],row["variant"],row["repetition"]
            if key not in index or key in seen:
                raise ValueError("Unmatched/duplicate token sample")
            seen.add(key)
            index[key]["outputTokens"] = number(row["tokens"])
        if seen != set(index):
            raise ValueError("Incomplete token coverage")
        token_metadata = {"encoding":t["encoding"],"tiktokenVersion":t["tiktokenVersion"],
                          "scope":"literal LF-normalized streams only"}
        metrics += ("outputTokens",)
    agent_results = []
    for case in CASES:
        rows = {v: [index[case,v,r] for r in range(1,n+1)] for v in ("baseline","wrapper")}
        for i,(r,c) in enumerate(zip(rows["baseline"],rows["wrapper"]),1):
            if (r["orderPosition"],c["orderPosition"]) != ((1,2) if i%2 else (2,1)):
                raise ValueError("Unexpected trial order")
        agent_results.append({"scenario":case,"expectedOutcome":CASES[case][0],"samples":rows,
            "metrics":{k:comparison([s[k] for s in rows["baseline"]],[s[k] for s in rows["wrapper"]]) for k in metrics}})
    output = {"protocolVersion":1,"benchmarkRevision":env["benchmarkRevision"],
        "repetitions":n,"sdk":env["sdk"],"powershell":env["powershell"],"os":env["os"],
        "architecture":env["architecture"],"cpu":env["cpu"],"ramBytes":env["ramBytes"],
        "packages":env["packages"],"tokenization":token_metadata,
        "versionComparison":version_results,"scriptedDiagnosticComparison":agent_results,
        "limitations":"Synthetic tasks, warm caches, literal output tokens, root-only memory, non-equivalent child timing boundaries. See methodology. Review metadata before publishing."}
    with args.output.open("x", encoding="utf-8") as f:
        json.dump(output,f,indent=2,allow_nan=False)
        f.write("\n")

if __name__ == "__main__":
    main()
