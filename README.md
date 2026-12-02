# 🤖 Multi-Agent Kit

**One config file → a fully customizable multi-agent team.**

Define your teams, pick your CLI tool, run `python generate.py`, and get a ready-to-launch multi-agent setup with workers, reviewers, file-based communication, and auto-restart loops.

## Supported CLI Tools

| CLI | Command | Agent Config Format |
|-----|---------|-------------------|
| **Kiro** | `kiro-cli chat --agent NAME` | `~/.kiro/agents/*.json` |
| **Claude Code** | `claude --agent NAME -p "prompt"` | `.claude/agents/*/AGENT.md` |
| **Codex** | `codex --full-auto -m MODEL "prompt"` | `AGENTS.md` + `config.toml` |
| **Copilot** | `copilot --agent=NAME -p "prompt"` | `.github/agents/*.agent.md` |
| **Aider** | `aider --message "prompt" --model MODEL` | `.aider.conf.yml` |
| **Gemini** | `gemini "prompt"` | `GEMINI.md` |

## Quick Start

```bash
# 1. Clone
git clone https://github.com/islandcodestudios2026418/multi-agent-kit.git
cd multi-agent-kit

# 2. Run setup wizard (asks you questions → generates everything)
python setup.py

# 3. Launch
#    Windows:
powershell -File output/start-all.ps1

#    macOS/Linux:
bash output/start-all.sh
```

### Advanced: manual config

```bash
# Edit config.yaml directly, then:
python generate.py
```

## Control layer (`control/`)

`generate.py` builds the team; `control/` keeps it on task: a supervisor loop, per-task loops with machine-checked done-criteria, a circuit breaker, and escalation to a human. See [control/README.md](control/README.md) for the diagram and details.

## How It Works

```
config.yaml          →  generate.py  →  output/
  (your teams)                           ├── agents/          (agent configs for your CLI)
                                         ├── scripts/         (startup + loop scripts)
                                         ├── review-queue/    (file-based comms)
                                         │   ├── pending/
                                         │   ├── approved/
                                         │   └── rejected/
                                         ├── backlogs/        (task lists per agent)
                                         ├── journals/        (cross-session memory)
                                         ├── company-board.md (cross-team awareness)
                                         ├── start-all.ps1    (Windows launcher)
                                         └── start-all.sh     (macOS/Linux launcher)
```

## Config Structure

```yaml
cli: kiro                    # kiro | claude | codex | copilot | aider | gemini
model: claude-sonnet-4-6     # default model for all agents
poll_interval: 60            # review queue polling (seconds)

teams:
  my-team:
    description: "What this team does"
    workers:
      - name: my-worker
        description: "What this agent does"
        model: claude-opus-4-6    # optional override
        prompt: |
          Your agent's system prompt here.
        resources:
          - backlogs/my-backlog.md
    reviewers:                     # optional — omit for no review
      - name: my-reviewer
        prompt: |
          Your reviewer's prompt here.

shared_resources:              # files every agent reads
  - company-board.md

coordinator:                   # your main session
  name: director
  prompt: |
    You coordinate all teams.
```

## Features

- **Any team size** — 1 worker, 10 workers, 0 or 5 reviewers, your call
- **6 CLI tools** — switch with one line in config
- **Windows + macOS** — generates both PowerShell and bash scripts
- **File-based comms** — agents communicate via review-queue/ (no external deps)
- **Auto-restart** — agent-loop scripts restart crashed agents automatically
- **Cross-session memory** — journals persist between sessions
- **Company board** — shared awareness file all agents read

## Examples

See `examples/` for ready-to-use configs:
- `game-studio.yaml` — Game dev studio with art + engineering teams

## Requirements

- Python 3.8+
- PyYAML (`pip install pyyaml`)
- Your chosen CLI tool installed

## License

MIT
