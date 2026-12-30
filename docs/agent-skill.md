# Agent Skill for .NET diagnostics

dotcheck's portable [Agent Skill](https://agentskills.io/specification),
[`dotnet-build-test-diagnostics`](../skills/dotnet-build-test-diagnostics/SKILL.md),
teaches coding agents to run a check once, investigate retained evidence, and
verify fixes without mistaking incomplete results for success.

The skill is instruction-only: no bundled executable scripts, tool installation,
network calls or MCP server are required by the skill itself. It complements
repository-specific build/test instructions and other .NET skills. Its
examples target dotcheck v1.4.0; see [installation](installation.md) for the
separate CLI. Without a supported installation the skill describes a native
fallback rather than installing software automatically.

For a quick start, copy the [AGENTS.md block](../README.md#complete-section-to-copy-into-agentsmd) or install the skill below. Use the recorded run ID when several agents share a journal.

The skill uses POSIX long options in Bash and PowerShell. Both shells also accept PowerShell-style aliases. See the [complete CLI inventory](compatibility.md#complete-cli-inventory).

## Install into an agent workspace

Review and obtain the complete
[`skills/dotnet-build-test-diagnostics/`](../skills/dotnet-build-test-diagnostics)
directory from a trusted dotcheck checkout or a release tag that includes it.
Copy the entire directory, including `references/`, `LICENSE` and `NOTICE`,
into your selected agent's skill location. Do not overwrite an existing skill without reviewing
the differences.

| Agent | Project scope | User scope |
|---|---|---|
| Codex | `.agents/skills/` | `~/.agents/skills/` |
| Claude Code | `.claude/skills/` | `~/.claude/skills/` |

For other clients use their Agent Skills import/discovery mechanism. See
[Codex skills](https://developers.openai.com/codex/skills) and
[Claude Code skills](https://code.claude.com/docs/en/skills) for version-specific
discovery. Skill discovery and invocation depend on the client and version.
Use the client's skill selector or explicitly request the skill if automatic
selection does not occur.

The skill can be used independently of the dotcheck source repository. The
existing [AGENTS.md instructions](../README.md#complete-section-to-copy-into-agentsmd)
remain available for environments without skill support.

## Try it

In a .NET project with the skill installed, ask your agent:

> Diagnose the failing tests using dotnet-build-test-diagnostics. Reuse an
> existing current TRX if available. Otherwise run the appropriate test scope
> once and show the result, failure details and retained evidence.

After a fix, ask for fresh verification of the affected scope. Do not share
private TRX, journals or logs in public issues.

## Validate changes

Run the repository's static skill checks with Python 3.9+ (standard library only):

```bash
python3 tests/validate-agent-skill.py
```

The same static checks run in the CLI verification workflow. The [evaluation cases](../tests/agent-skill-evals.json) define prompts and
observable success criteria for later agent testing. They are not executed
by the static validator and are not benchmark results.
