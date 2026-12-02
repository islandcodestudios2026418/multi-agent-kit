# control/: the loop that keeps a multi-agent team on task

`generate.py` creates the agents. These PowerShell scripts decide **when an agent's task is done, when to retry it, when to stop it, and when a human or coordinator needs to step in**. I wrote them in June–July 2026 to run a team of coding agents (Kiro CLI) across about a dozen projects, and moved them here from my machine on 2026-12-02.

```mermaid
flowchart TD
    J["jarvis-loop.ps1<br/>supervisor, scans every 5 min"] -->|assigns next task from backlog| T["~/tasks/&lt;agent&gt;/current.yaml"]
    T --> S["smart-loop.ps1<br/>one task, many sessions"]
    S -->|runs a session| A["coding agent<br/>(kiro-cli / claude / codex)"]
    A -->|submits work| P["review-queue/pending/"]
    P --> R["reviewer agent"]
    R -->|verdict| AP["approved/"]
    R -->|verdict + reasons| RJ["rejected/"]
    RJ -->|next iteration reads the reasons| S
    S -->|after each session| D{"done-check.ps1<br/>all done_criteria true?"}
    D -->|yes| DONE["status: done"]
    D -->|no| B{"circuit breaker"}
    B -->|under limits| S
    B -->|max iterations / consecutive rejects / timeout| E["~/tasks/escalations/*.md"]
    E --> J
    J -->|stalled agents, daily summary| H["human"]
```

## Pieces

| Script | What it does |
|---|---|
| `smart-loop.ps1` | Runs one task to completion. Builds the prompt from the task YAML plus `progress.md`, runs an agent session, then calls `done-check.ps1`. If the task is not done, it checks the circuit breaker (defaults: **8 iterations, 3 consecutive rejects, 120 min**) and either restarts with exponential backoff or writes an escalation and stops. |
| `done-check.ps1` | Evaluates `done_criteria`: `file_exists`, `file_contains`, `tests_pass` (runs a command), `reviewer_approved` (a file in the approved queue), `command` (exit code 0), `git_diff` (changes exist). Exit 0 means done. The agent never decides on its own that it is finished. |
| `jarvis-loop.ps1` | Supervisor. Every `scan_interval_seconds` (300) it reads each agent's state, flags stalls (no progress for `no_progress_minutes`), handles escalations, promotes the next `pending` backlog item to `current.yaml`, and writes a daily summary. |
| `agent-loop.ps1` | Simpler always-on worker/reviewer loop: restarts the agent session whenever it exits, with backoff capped at 120 s. |
| `plan-to-yaml.ps1` | Turns a markdown plan into backlog task YAMLs. |
| `examples/` | `task-spec.yaml` (annotated task format) and `jarvis-config.example.json`. |

## Try it

```powershell
# 1. Copy examples/jarvis-config.example.json to ~/tasks/jarvis-config.json and edit the agent list
# 2. Write ~/tasks/my-project/current.yaml (see examples/task-spec.yaml)
powershell -File control/smart-loop.ps1 -agent my-project -dryRun   # shows what it would run
powershell -File control/jarvis-loop.ps1 -once                       # one supervisor scan
```

## What it was used for, and what went wrong

- A game-dev team of 55 agent roles used the same worker/reviewer pattern from April to September 2026: 6,546 agent-tagged commits, and across 1,623 reviewer commits, 747 approvals vs 74 rejections. Treat a rejection rate that low as a question, not as proof of quality: LLM reviewers may be too lenient. Pairing `reviewer_approved` with a mechanical check such as `tests_pass` limits the damage.
- A commit-sync script stored the literal regex backreference `\1` as the author of about 2,700 shared-memory rows. It is fixed now, and the rows were repaired with `kiro-graph/backfill_agents.py`.
- These loops originally launched agents with `--trust-all-tools`. Run them in a sandbox or a dedicated user account, not on a machine with credentials you care about.
