"""Regression tests for the benchmark evidence admission and statistics."""
import copy
import importlib
import unittest

summary = importlib.import_module("benchmark-summary")
tokens = importlib.import_module("benchmark-tokens")


def fixture():
    sizes = dict(stdoutBytes=1, stderrBytes=0, inspectionBytes=0)
    data = {"repetitions": 3, "agent": {"samples": []}, "saved": [], "results": []}
    env = dict(protocolVersion=2, repetitions=3, benchmarkRevision="a" * 40,
               architecture="X64", powerLine="Online", powerScheme="0" * 8 + "-0000" * 3 + "-" + "0" * 12,
               os="Microsoft Windows NT 10.0.1.0", sdk="11.0.100", powershell="7.5.0",
               fileSystem="NTFS", cpuLoadBeforePercent=[5], cpuLoadAfterPercent=[None],
               cpu=dict(Name="Synthetic CPU", NumberOfCores=2, NumberOfLogicalProcessors=4, host="private"),
               ramBytes=1, runtimes=["Microsoft.NETCore.App 10.0.15"], packages=[],
               candidateIdentity=dict(toolVersion="1.1.0", buildId=summary.RELEASES["1.1.0"][2],
                                      runtimeId="win-x64", buildMode="managed", privatePath="private"))
    for (version, (zip_hash, exe_hash, build_id)), side in zip(summary.RELEASES.items(), ("reference", "candidate")):
        name = f"dotcheck-{version}-win-x64"
        url = f"https://github.com/flyflippy-prog/dotcheck/releases/download/v{version}/{name}.zip"
        env["packages"].append(dict(version=version, buildId=build_id, zipSha256=zip_hash,
                                    exeSha256=exe_hash, url=url, privatePath="private"))
        data[side] = dict(sha256=exe_hash)
        for workload in summary.WORKLOADS:
            samples = [dict(repetition=r, orderPosition=summary.position(r, side, ("reference", "candidate")),
                            milliseconds=12, peakRootBytes=None, stdoutBytes=2, stderrBytes=0,
                            tokenInputs=dict(stdout="xy", stderr="", inspection=""))
                       for r in range(1, 4)]
            data["results"].append(dict(workload=workload, variant=side, samples=samples))
    for case in (*summary.CASES, *summary.SAVED):
        for side in ("baseline", "wrapper"):
            for rep in range(1, 4):
                row = dict(scenario=case, variant=side, repetition=rep,
                           orderPosition=summary.position(rep, side, ("baseline", "wrapper")),
                           totalMs=5, repeatedTestRuns=0, actions=1, **sizes,
                           diagnosticAssertionPassed=True, privatePath="private",
                           tokenInputs=dict(stdout="x", stderr="", inspection=""))
                if case in summary.CASES:
                    outcome, code = summary.CASES[case]
                    native = int(case in ("failing-stack", "compile-error"))
                    row.update(expectedOutcome=outcome, nativeExit=native, exit=native)
                    if side == "wrapper":
                        row.update(exit=code, outcome=outcome, warningDiagnostics=1,
                                   processTreeCompleted=True, journalRecorded=True)
                    else:
                        row["externallyTerminated"] = case == "timeout"
                        if case in ("green", "warnings", "skipped", "counter-conflict"):
                            row.update(actions=2, inspectionBytes=1)
                            row["tokenInputs"]["inspection"] = "y"
                    target = data["agent"]["samples"]
                else:
                    row.update(exit=summary.SAVED[case], hiddenRecords=0,
                               stepStdoutBytes=[1], stepStderrBytes=[0], stepMs=[2])
                    if case == "saved-investigation":
                        row.update(actions=2, stdoutBytes=2, stepStdoutBytes=[1, 1],
                                   stepStderrBytes=[0, 0], stepMs=[2, 2],
                                   followupTokenInputs=[dict(stdout="z", stderr="")])
                    if case.startswith("budget-"):
                        if side == "wrapper":
                            row["hiddenRecords"] = 100
                        else:
                            row.update(stdoutBytes=20000, stepStdoutBytes=[20000])
                            row["tokenInputs"]["stdout"] = "x" * 20000
                    target = data["saved"]
                row["bytes"] = sum(row[k] for k in sizes)
                target.append(row)
    return env, data


class FakeEncoding:
    def encode_ordinary(self, text):
        return [1] if text else []


class EvidenceTests(unittest.TestCase):
    def setUp(self):
        self.env, self.data = fixture()

    def summarize(self, token_files=()):
        return summary.summarize(self.env, self.data, token_files, "digest")

    def test_exact_inclusive_quartiles_and_matched_statistics(self):
        results = summary.comparison([2, None, 4, 8, 0], [4, 1, 2, None, 10])
        self.assertEqual(results["reference"], dict(n=4, missing=1, median=3, q1=1.5, q3=5))
        self.assertEqual(results["pairedCount"], 3)
        self.assertEqual(results["candidateMinusReference"]["median"], 2)
        self.assertEqual(results["candidateOverReference"]["median"], 1.25)
        self.assertEqual(results["candidateOverReference"]["missing"], 3)

    def test_valid_export_excludes_private_data(self):
        report = self.summarize()
        self.assertNotIn("private", str(report))
        self.assertNotIn("tokenInputs", str(report))
        for field in ("milliseconds", "totalMs", "stepMs"):
            self.assertNotIn(field, str(report))
        self.assertEqual(len(report["diagnosticComparisons"]), 19)
        self.assertIsNone(report["versionComparison"][0]["metrics"]["peakRootBytes"]["candidate"]["median"])

    def test_release_identity_and_hashes(self):
        for target, key in [(self.env["packages"][0], "zipSha256"),
                            (self.env["packages"][1], "exeSha256"),
                            (self.env["packages"][0], "buildId"),
                            (self.env["candidateIdentity"], "runtimeId"),
                            (self.data["candidate"], "sha256")]:
            with self.subTest(key=key):
                original = target[key]
                target[key] = "incorrect"
                with self.assertRaises(ValueError):
                    self.summarize()
                target[key] = original

    def test_bad_rows_are_rejected(self):
        for key, value in [("orderPosition", 2), ("repetition", 0), ("stdoutBytes", -1),
                           ("inspectionBytes", None), ("actions", True), ("totalMs", float("nan")),
                           ("diagnosticAssertionPassed", False), ("bytes", 100), ("exit", 1)]:
            with self.subTest(key=key):
                self.env, self.data = fixture()
                self.data["agent"]["samples"][0][key] = value
                with self.assertRaises(ValueError):
                    self.summarize()

    def test_incomplete_and_duplicate_rows(self):
        rows = self.data["saved"]
        row = rows.pop()
        with self.assertRaises(ValueError):
            self.summarize()
        rows.extend([row, row])
        with self.assertRaises(ValueError):
            self.summarize()

    def test_budget_and_step_conflicts(self):
        rows = self.data["saved"]
        capped = next(r for r in rows if r["scenario"] == "budget-1024" and r["variant"] == "wrapper")
        capped.update(bytes=1025, stdoutBytes=1025, stepStdoutBytes=[1025])
        with self.assertRaisesRegex(ValueError, "budget"):
            self.summarize()
        capped["stepStdoutBytes"] = [512]
        with self.assertRaisesRegex(ValueError, "steps"):
            self.summarize()

    def test_version_warmup_and_bad_order_rejected(self):
        row = self.data["results"][0]["samples"][0]
        row["repetition"] = 0
        with self.assertRaisesRegex(ValueError, "trial order"):
            self.summarize()

    def test_tokens_validate_literal_inputs_and_provenance(self):
        rows = tokens.count_samples(self.data, FakeEncoding())
        token_input = dict(samples=rows, encoding="o200k_base", tiktokenVersion="0.12.0", resultsSha256="digest")
        report = self.summarize([token_input])
        self.assertEqual(report["diagnosticComparisons"][0]["metrics"]["tokens_o200k_base"]["reference"]["median"], 2)
        for key, value in [("resultsSha256", "different"), ("tiktokenVersion", "0.11.0"),
                           ("samples", rows[:-1]), ("encoding", "private")]:
            bad = copy.copy(token_input)
            bad[key] = value
            with self.assertRaises(ValueError):
                self.summarize([bad])
        self.data["agent"]["samples"][0]["tokenInputs"]["stdout"] = "é"
        with self.assertRaisesRegex(ValueError, "Byte accounting"):
            tokens.count_samples(self.data, FakeEncoding())

    def test_duplicate_json_property(self):
        with self.assertRaisesRegex(ValueError, "Duplicate"):
            summary.parse(b'{"bytes": 1, "bytes": 2}')


if __name__ == "__main__":
    unittest.main()
