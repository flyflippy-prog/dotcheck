#!/usr/bin/env python3
"""Static checks for the portable skill, without third-party dependencies."""

import json
from pathlib import Path
import re
import shlex
import unittest

ROOT = Path(__file__).resolve().parents[1]
SKILL = ROOT / "skills" / "dotnet-build-test-diagnostics"
MANIFEST = SKILL / "SKILL.md"


class AgentSkillTests(unittest.TestCase):
    def test_manifest(self):
        text = MANIFEST.read_text(encoding="utf-8")
        header, body = text.removeprefix("---\n").split("\n---\n", 1)
        self.assertTrue(text.startswith("---\n"))
        # This repository intentionally uses simple single-line YAML scalars.
        fields = {}
        for line in header.splitlines():
            key, value = line.split(": ", 1)
            self.assertNotIn(key, fields)
            fields[key] = value
        self.assertEqual(set(fields), {"name", "description"})
        name = fields["name"]
        self.assertEqual(name, SKILL.name)
        self.assertRegex(name, r"^[a-z0-9]+(?:-[a-z0-9]+)*$")
        self.assertLessEqual(len(name), 64)
        self.assertTrue(0 < len(fields["description"]) <= 1024)
        self.assertTrue(body.strip())
        self.assertLessEqual(len(body.splitlines()), 500)

    def test_portable_resources(self):
        paths = {p.relative_to(SKILL).as_posix()
                 for p in SKILL.rglob("*") if p.is_file()}
        self.assertEqual(paths, {
            "SKILL.md",
            "LICENSE",
            "NOTICE",
            "references/execution-and-recovery.md",
            "references/interpreting-evidence.md",
        })
        text = MANIFEST.read_text(encoding="utf-8")
        for name in ("LICENSE", "NOTICE"):
            self.assertEqual((SKILL / name).read_bytes(), (ROOT / name).read_bytes())
        for path in sorted(paths - {"SKILL.md", "LICENSE", "NOTICE"}):
            self.assertIn(f"]({path})", text)
        for file in SKILL.rglob("*.md"):
            for target in re.findall(r"\]\(([^)]+)\)", file.read_text(encoding="utf-8")):
                if target.startswith(("https://", "#")):
                    continue
                destination = (file.parent / target.split("#", 1)[0]).resolve()
                self.assertTrue(destination.is_relative_to(SKILL.resolve()), target)
                self.assertTrue(destination.is_file(), target)

    def test_documented_cli_examples(self):
        contract = (ROOT / "docs" / "compatibility.md").read_text(encoding="utf-8")
        inventory = contract.split("## Complete CLI inventory", 1)[1].split(
            "## JSON and outcomes", 1)[0]
        names = set()
        for row in re.findall(r"^\| ([^|]+) \|", inventory, re.M):
            for name in row.split(","):
                normalized = re.sub(r"[^a-z]", "", name.strip().split()[0].lower())
                names.add(normalized)
        count = 0
        for file in SKILL.rglob("*.md"):
            for block in re.findall(r"```bash\n(.*?)\n```", file.read_text(encoding="utf-8"), re.S):
                for line in block.splitlines():
                    if not line.startswith("dotcheck "):
                        continue
                    args = shlex.split(line)
                    options = {arg for arg in args[1:] if arg.startswith("--")}
                    for option in options:
                        normalized = option[2:].replace("-", "").lower()
                        self.assertIn(normalized, names, f"{file.name}: {option}")
                    if "--compact" in options:
                        self.assertTrue({"--run", "--json"} <= options, line)
                        if "--mode" in options:
                            self.assertEqual(args[args.index("--mode") + 1], "Summary", line)
                    if "--mode" in options and args[args.index("--mode") + 1] == "Detail":
                        self.assertIn("--test", options, line)
                    actions = options & {"--build", "--run", "--run-id", "--last-run", "--path", "--version"}
                    self.assertEqual(len(actions), 1, line)
                    if "--build" in options:
                        self.assertFalse({"--results-directory", "--no-build"} & options, line)
                    if {"--build", "--run"} & options:
                        self.assertTrue({"--journal-path", "--reason", "--json", "--max-output-bytes"} <= options, line)
                    if "--run" in options:
                        self.assertIn("--results-directory", options, line)
                    if {"--last-run", "--run-id"} & options:
                        self.assertIn("--journal-path", options, line)
                    if "--stack-lines" in options:
                        self.assertEqual(args[args.index("--mode") + 1], "Detail")
                    if "--journal-path" in options and ({"--run", "--build"} & options):
                        self.assertIn("--reason", options, line)
                    self.assertFalse({"--install", "--uninstall", "--clean"} & options, line)
                    count += 1
        self.assertGreaterEqual(count, 11)

    def test_discovery_and_evaluation_catalog(self):
        readme = (ROOT / "README.md").read_text(encoding="utf-8")
        self.assertIn("](docs/agent-skill.md)", readme)
        guide = (ROOT / "docs" / "agent-skill.md").read_text(encoding="utf-8")
        self.assertIn("../skills/dotnet-build-test-diagnostics/SKILL.md", guide)
        spec = json.loads((ROOT / "tests" / "agent-skill-evals.json").read_text(encoding="utf-8"))
        self.assertEqual(spec["skill"], SKILL.name)
        cases = spec["cases"]
        self.assertGreaterEqual(len(cases), 10)
        self.assertEqual(len({case["id"] for case in cases}), len(cases))
        self.assertEqual({case["activation"] for case in cases}, {"activate", "skip"})
        self.assertTrue({"compact-success-no-id", "reader-without-sdk"} <= {case["id"] for case in cases})
        self.assertEqual(spec["status"], "planned; not executed")
        for case in cases:
            self.assertTrue(case["prompt"] and case["setup"] and case["expect"] and case["avoid"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
