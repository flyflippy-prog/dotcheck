"""Count literal output tokens in synthetic benchmark streams."""
import argparse
import hashlib
import importlib.metadata
import json
from pathlib import Path

from importlib import import_module

protocol = import_module("benchmark-summary")


def count_samples(payload, encoding):
    repetitions = protocol.integer(payload["repetitions"])
    protocol.diagnostic_index(payload, repetitions)
    protocol.version_index(payload, repetitions)
    versions = [
        dict(sample, scenario=group["workload"], variant=group["variant"], inspectionBytes=0)
        for group in payload["results"] for sample in group["samples"]
    ]
    rows = []
    for sample in versions + payload["agent"]["samples"] + payload["saved"]:
        inputs = [sample["tokenInputs"], *sample.get("followupTokenInputs", [])]
        protocol.require(len(inputs) == len(sample.get("stepStdoutBytes", [None])), "Incomplete token inputs")
        totals = dict(stdout=0, stderr=0, inspection=0)
        counts = []
        for i, streams in enumerate(inputs):
            row = {}
            for key in totals:
                value = streams.get(key, "") if i else streams[key]
                byte_count = len(value.encode("utf-8"))
                if key != "inspection" and "stepStdoutBytes" in sample:
                    protocol.require(byte_count == sample["step" + key.title() + "Bytes"][i], "Step encoding mismatch")
                totals[key] += byte_count
                row[key] = len(encoding.encode_ordinary(value))
            counts.append(row)
        protocol.require(all(totals[k] == sample[k + "Bytes"] for k in totals), "Byte accounting mismatch")
        rows.append(dict(scenario=sample["scenario"], variant=sample["variant"],
                         repetition=sample["repetition"], tokens=sum(sum(s.values()) for s in counts),
                         streams=counts))
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("results", type=Path)
    parser.add_argument("--encoding", choices=protocol.ENCODINGS, required=True)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    import tiktoken
    version = importlib.metadata.version("tiktoken")
    protocol.require(version == protocol.TIKTOKEN, "Unexpected tiktoken version")
    raw = args.results.read_bytes()
    encoding = tiktoken.get_encoding(args.encoding)
    rows = count_samples(protocol.parse(raw), encoding)
    output = dict(encoding=args.encoding, tiktokenVersion=version, samples=rows,
                  resultsSha256=hashlib.sha256(raw).hexdigest())
    with args.output.open("x", encoding="utf-8") as file:
        file.write(json.dumps(output, indent=2) + "\n")


if __name__ == "__main__":
    main()
