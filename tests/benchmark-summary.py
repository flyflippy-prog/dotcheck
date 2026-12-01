"""Validate private benchmark evidence and export allowlisted measurements."""
import argparse
import hashlib
import json
import math
import re
import statistics
from pathlib import Path

CASES = {
    "green": ("passed", 0), "failing-stack": ("tests_failed", 1),
    "warnings": ("diagnostics_exceeded", 1), "skipped": ("skipped_disallowed", 1),
    "counter-conflict": ("report_invalid", 2), "timeout": ("timeout", 124),
    "compile-error": ("build_failed", 1),
}
SAVED = {
    "saved-reread": 1, "journal-replay": 1, "saved-investigation": 1,
    "missing-trx": 2, "empty-trx": 2, "empty-file": 2, "corrupt-trx": 2,
    "stale-trx": 2, "contradictory-trx": 2,
    "budget-1024": 1, "budget-4096": 1, "budget-16384": 1,
}
WORKLOADS = ("startup", "reader10000", "journal1000")
RELEASES = {
    "1.0.0": (
        "6f3f10f67dad5d22abb2aead15081b3cd0019d126598a6793e3f16e098a30991",
        "391c7b5e202baa1ec96405fbd70191d78b7bffb5aadd7436821d1a7f0b605fee",
        "f8cf5b16d1ad80a5667f10a825bcc5e75951e2a7",
    ),
    "1.1.0": (
        "1c7966c09a6f8e6cd0d43d9bb030f84a586e1e7bff6f8552634eeb1759a08655",
        "0ba1cad7c290a6c7f5e8b8dd9b0866b6963782d2c7f60f420f3aab842cc7f338",
        "1650d0e6bd22f79ef818b7b1f6f7aeebb0f38022",
    ),
}
ENCODINGS = ("o200k_base", "cl100k_base")
TIKTOKEN = "0.12.0"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def parse(raw):
    def unique(pairs):
        result = dict(pairs)
        require(len(result) == len(pairs), "Duplicate JSON property")
        return result

    return json.loads(raw.decode("utf-8-sig"), object_pairs_hook=unique)


def number(value):
    require(type(value) in (int, float) and math.isfinite(value) and value >= 0,
            "Invalid nonnegative measurement")
    return value


def integer(value, *, signed=False):
    require(type(value) is int and (signed or value >= 0), "Invalid integer measurement")
    return value


def label(value, pattern):
    require(isinstance(value, str) and re.fullmatch(pattern, value), "Invalid public metadata")
    return value


def stats(values):
    valid = [x for x in values if x is not None]
    quartiles = statistics.quantiles(valid, n=4, method="inclusive") if len(valid) >= 2 else None
    return {"n": len(valid), "missing": len(values) - len(valid),
            "median": statistics.median(valid) if valid else None,
            "q1": quartiles[0] if quartiles else None, "q3": quartiles[2] if quartiles else None}


def comparison(reference, candidate):
    require(len(reference) == len(candidate), "Unpaired samples")
    deltas = [c-r if r is not None and c is not None else None for r, c in zip(reference, candidate)]
    ratios = [c/r if r is not None and c is not None and r > 0 else None for r, c in zip(reference, candidate)]
    return {"reference": stats(reference), "candidate": stats(candidate),
            "candidateMinusReference": stats(deltas), "candidateOverReference": stats(ratios),
            "pairedCount": sum(x is not None for x in deltas)}


def packages(env, data):
    require(len(env["packages"]) == 2, "Expected two release packages")
    by_version = {p["version"]: p for p in env["packages"]}
    require(by_version.keys() == RELEASES.keys(), "Unexpected release packages")
    output = []
    for version, side in zip(RELEASES, ("reference", "candidate")):
        zip_hash, exe_hash, build_id = RELEASES[version]
        package = by_version[version]
        require((package["zipSha256"].lower(), package["exeSha256"].lower(), package["buildId"])
                == (zip_hash, exe_hash, build_id), "Release hash or build identity mismatch")
        require(data[side]["sha256"].lower() == exe_hash, "Measured executable hash mismatch")
        name = f"dotcheck-{version}-win-x64"
        url = f"https://github.com/flyflippy-prog/dotcheck/releases/download/v{version}/{name}.zip"
        require(package["url"] == url, "Release URL mismatch")
        output.append(dict(version=version, buildId=build_id, zipSha256=zip_hash, exeSha256=exe_hash, url=url))
    identity = env["candidateIdentity"]
    require(tuple(identity[k] for k in ("toolVersion", "buildId", "runtimeId", "buildMode"))
            == ("1.1.0", RELEASES["1.1.0"][2], "win-x64", "managed"), "Candidate identity mismatch")
    return output


def metadata(env, data):
    cpu = env["cpu"]
    require(env["architecture"] == "X64" and env["powerLine"] in ("Online", "Offline", "Unknown"),
            "Unexpected architecture or power source")
    loads = {}
    for label_key in ("cpuLoadBeforePercent", "cpuLoadAfterPercent"):
        loads[label_key] = [integer(x) if x is not None else None for x in env[label_key]]
        require(bool(loads[label_key]) and all(x is None or x <= 100 for x in loads[label_key]), "Invalid CPU load")
    return dict(
        benchmarkRevision=label(env["benchmarkRevision"], r"[a-f0-9]{40}"),
        architecture="X64", powerLine=env["powerLine"], **loads,
        fileSystem=label(env["fileSystem"], r"[a-zA-Z0-9]{1,16}"),
        powerScheme=label(env["powerScheme"], r"[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}"),
        os=label(env["os"], r"Microsoft Windows(?: NT)? [0-9.]+"),
        sdk=label(env["sdk"], r"[0-9]+\.[0-9]+\.[0-9]+(?:-[a-zA-Z0-9.-]+)?"),
        powershell=label(env["powershell"], r"[0-9]+\.[0-9]+\.[0-9]+(?:-[a-zA-Z0-9.-]+)?"),
        cpu=dict(name=label(cpu["Name"].strip(), r"[a-zA-Z0-9 ()@+.,-]{1,120}"),
                 cores=integer(cpu["NumberOfCores"]), logicalProcessors=integer(cpu["NumberOfLogicalProcessors"])),
        ramBytes=integer(env["ramBytes"]),
        runtimes=[label(x, r"Microsoft\.(?:NETCore|AspNetCore|WindowsDesktop)\.App [0-9]+\.[0-9]+\.[0-9]+(?:-[a-zA-Z0-9.-]+)?")
                  for x in env["runtimes"]],
        packages=packages(env, data),
    )


def position(rep, side, sides):
    return 1 if (side == sides[0]) == (rep % 2 == 1) else 2


def version_index(data, n):
    groups = {(r["workload"], r["variant"]): r for r in data["results"]}
    sides = ("reference", "candidate")
    require(len(data["results"]) == 6 and groups.keys() == {(w, v) for w in WORKLOADS for v in sides},
            "Incomplete version comparison")
    index = {}
    for workload in WORKLOADS:
        for side in sides:
            group = groups[workload, side]["samples"]
            require(len(group) == n, "Incomplete version samples")
            for rep, source in enumerate(group, 1):
                order = position(rep, side, sides)
                require(integer(source["repetition"]) == rep and integer(source["orderPosition"]) == order,
                        "Unexpected version trial order")
                peak = source["peakRootBytes"]
                stdout = integer(source["stdoutBytes"])
                stderr = integer(source["stderrBytes"])
                index[workload, side, rep] = dict(
                    repetition=rep, orderPosition=order, milliseconds=number(source["milliseconds"]),
                    peakRootBytes=integer(peak) if peak is not None else None, stdoutBytes=stdout,
                    stderrBytes=stderr, inspectionBytes=0, bytes=stdout + stderr,
                )
    return index


def metrics_for(rows, sides, metrics):
    return {k: comparison(*[[s[k] for s in rows[side]] for side in sides]) for k in metrics}


def paired_results(index, cases, sides, n, metrics, field):
    for case in cases:
        rows = {side: [index[case, side, rep] for rep in range(1, n + 1)] for side in sides}
        result = {field: case, "samples": rows, "metrics": metrics_for(rows, sides, metrics)}
        if case in SAVED:
            step_keys = ("stepStdoutBytes", "stepStderrBytes")
            step_keys += tuple("stepTokens_" + k.removeprefix("tokens_") for k in metrics if k.startswith("tokens_"))
            steps = 2 if case == "saved-investigation" else 1
            result["stepMetrics"] = [
                {key: comparison(*[[row[key][step] for row in rows[side]] for side in sides]) for key in step_keys}
                for step in range(steps)
            ]
        yield result


def diagnostic_index(data, n):
    index = {}
    sides = ("baseline", "wrapper")
    for source in data["agent"]["samples"] + data["saved"]:
        case = source["scenario"]
        side = source["variant"]
        rep = integer(source["repetition"])
        key = case, side, rep
        require(side in sides and 1 <= rep <= n and key not in index, "Invalid or duplicate diagnostic sample")
        order = position(rep, side, sides)
        require(integer(source["orderPosition"]) == order, "Unexpected diagnostic order")
        exit_code = integer(source["exit"], signed=True)
        row = dict(repetition=rep, orderPosition=order, exit=exit_code, totalMs=number(source["totalMs"]))
        for k in ("bytes", "stdoutBytes", "stderrBytes", "inspectionBytes", "actions", "repeatedTestRuns"):
            row[k] = integer(source[k])
        require(row["bytes"] == sum(row[k] for k in ("stdoutBytes", "stderrBytes", "inspectionBytes"))
                and row["repeatedTestRuns"] == 0, "Inconsistent diagnostic accounting")
        if case in CASES:
            outcome, wrapper_exit = CASES[case]
            require(source["expectedOutcome"] == outcome, "Unexpected diagnostic outcome")
            native = source["nativeExit"]
            row["nativeExit"] = integer(native, signed=True) if native is not None else None
            if side == "wrapper":
                require(exit_code == wrapper_exit and source["outcome"] == outcome
                        and source["processTreeCompleted"] is True and source["journalRecorded"] is True
                        and row["actions"] == 1 and row["inspectionBytes"] == 0, "Unconfirmed wrapper sample")
                row["warningDiagnostics"] = integer(source["warningDiagnostics"])
                if case == "warnings":
                    require(row["warningDiagnostics"] > 0, "Missing wrapper warnings")
            else:
                timeout = case == "timeout"
                expected_exit = 1 if case in ("failing-stack", "compile-error") else 0
                expected_actions = 2 if case in ("green", "warnings", "skipped", "counter-conflict") else 1
                require(source["diagnosticAssertionPassed"] is True and source["externallyTerminated"] is timeout
                        and exit_code == native and (timeout or exit_code == expected_exit)
                        and row["actions"] == expected_actions
                        and (row["inspectionBytes"] > 0) == (expected_actions == 2), "Unconfirmed baseline sample")
        else:
            require(case in SAVED and exit_code == SAVED[case] and source["diagnosticAssertionPassed"] is True
                    and row["inspectionBytes"] == 0, "Unconfirmed saved sample")
            steps = 2 if case == "saved-investigation" else 1
            require(row["actions"] == steps, "Wrong number of saved-evidence steps")
            for step_key, metric, check in (
                ("stepStdoutBytes", "stdoutBytes", integer), ("stepStderrBytes", "stderrBytes", integer),
                ("stepMs", "totalMs", number),
            ):
                values = [check(x) for x in source[step_key]]
                consistent = sum(values) <= row[metric] if step_key == "stepMs" else sum(values) == row[metric]
                require(len(values) == steps and consistent, "Inconsistent steps")
                row[step_key] = values
            hidden = integer(source["hiddenRecords"])
            if case.startswith("budget-"):
                cap = int(case.removeprefix("budget-"))
                require((hidden >= 100 and row["stdoutBytes"] <= cap) if side == "wrapper"
                        else (hidden == 0 and row["stdoutBytes"] > cap), "Inconsistent output budget")
            else:
                require(hidden == 0, "Unexpected omitted records")
            row["hiddenRecords"] = hidden
        index[key] = row
    expected = {(c, v, r) for c in CASES.keys() | SAVED.keys() for v in sides for r in range(1, n+1)}
    require(index.keys() == expected, "Incomplete paired diagnostic samples")
    return index


def attach_tokens(index, tokens, digest):
    encoding = tokens["encoding"]
    require(encoding in ENCODINGS and tokens["tiktokenVersion"] == TIKTOKEN
            and tokens["resultsSha256"] == digest, "Token provenance mismatch")
    seen = set()
    for source in tokens["samples"]:
        key = source["scenario"], source["variant"], integer(source["repetition"])
        require(key in index and key not in seen, "Unmatched or duplicate token sample")
        seen.add(key)
        row = index[key]
        steps = source["streams"]
        require(len(steps) == row["actions"] if key[0] in SAVED else len(steps) == 1, "Incomplete token steps")
        counts = []
        for i, step in enumerate(steps):
            require(step.keys() == {"stdout", "stderr", "inspection"}, "Unexpected token stream")
            for stream, count in step.items():
                length = (row["step" + stream.title() + "Bytes"][i] if key[0] in SAVED and stream != "inspection"
                          else row[stream + "Bytes"])
                require(integer(count) <= length and (count == 0) == (length == 0), "Impossible token count")
            counts.append(sum(step.values()))
        row["tokens_" + encoding] = integer(source["tokens"])
        require(row["tokens_" + encoding] == sum(counts), "Inconsistent token total")
        row["stepTokens_" + encoding] = counts
    require(seen == index.keys(), "Incomplete token coverage")
    return encoding


def summarize(env, data, tokens, digest):
    n = integer(env["repetitions"])
    require(integer(env["protocolVersion"]) == 2 and n == integer(data["repetitions"]) and n in range(3, 32, 2),
            "Unexpected protocol or repetitions")
    output = metadata(env, data)
    index = diagnostic_index(data, n)
    versions = version_index(data, n)
    encodings = [attach_tokens(index | versions, t, digest) for t in tokens]
    require(len(set(encodings)) == len(encodings), "Duplicate token encoding")
    metrics = ("bytes", "stdoutBytes", "stderrBytes", "inspectionBytes", "actions")
    token_keys = tuple("tokens_" + e for e in encodings)
    version_metrics = ("peakRootBytes", "bytes", "stdoutBytes", "stderrBytes") + token_keys
    for row in versions.values():
        del row["milliseconds"]
    for row in index.values():
        del row["totalMs"]
        row.pop("stepMs", None)
    output.update(protocolVersion=2, repetitions=n,
                  versionComparison=list(paired_results(versions, WORKLOADS, ("reference", "candidate"), n, version_metrics, "workload")),
                  diagnosticComparisons=list(paired_results(index, (*CASES, *SAVED), ("baseline", "wrapper"), n,
                                                            metrics + token_keys, "scenario")),
                  tokenization=[dict(encoding=e, tiktokenVersion=TIKTOKEN) for e in encodings])
    return output


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("evidence", type=Path)
    parser.add_argument("--tokens", action="append", type=Path, default=[])
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    env = parse((args.evidence / "environment.json").read_bytes())
    raw = (args.evidence / "results.json").read_bytes()
    output = summarize(env, parse(raw), [parse(t.read_bytes()) for t in args.tokens], hashlib.sha256(raw).hexdigest())
    serialized = json.dumps(output, indent=2, allow_nan=False)
    with args.output.open("x", encoding="utf-8") as file:
        file.write(serialized + "\n")


if __name__ == "__main__":
    main()
