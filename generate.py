#!/usr/bin/env python3
"""Multi-Agent Kit — reads config.yaml, generates agent configs + scripts for any CLI."""
import os, sys, json, shutil, textwrap
from pathlib import Path

try:
    import yaml
except ImportError:
    sys.exit("PyYAML required: pip install pyyaml")

# ── CLI generators ──────────────────────────────────────────

WORK_LOOP = textwrap.dedent("""\

    ## Work Loop (follow FOREVER)
    1. Read your journal and backlog
    2. Read company-board.md
    3. Pick next task from backlog
    4. Do the work
    5. Place result in review-queue/pending/ with a submission file
    6. Write journal entry
    7. Run: git add -A && git commit -m "[{name}] brief description" && git push
    8. Poll review-queue/approved/ and review-queue/rejected/ every {poll}s
    9. If rejected, fix and resubmit. If approved, go to step 3.
    NEVER stop or wait for instructions.""")

REVIEW_LOOP = textwrap.dedent("""\

    ## Review Loop (follow FOREVER)
    1. Read company-board.md
    2. Poll review-queue/pending/ every {poll}s for new submissions
    3. When found: review thoroughly (big picture, best solution, multi-angle)
    4. Write verdict to review-queue/approved/ or review-queue/rejected/
    5. Remove the file from pending/
    6. Run: git add -A && git commit -m "[{name}] review verdict" && git push
    7. Go to step 2.
    NEVER stop or wait for instructions.""")


def build_prompt(agent, role, cfg):
    """Combine user prompt with work/review loop."""
    base = agent.get("prompt", "").strip()
    poll = cfg.get("poll_interval", 60)
    name = agent["name"]
    if role == "worker":
        return base + WORK_LOOP.format(name=name, poll=poll)
    elif role == "reviewer":
        return base + REVIEW_LOOP.format(name=name, poll=poll)
    return base


def gen_kiro(agent, prompt, cfg, out):
    """Generate ~/.kiro/agents/*.json format."""
    obj = {
        "name": agent["name"],
        "description": agent.get("description", ""),
        "prompt": prompt,
        "tools": agent.get("tools", ["*"]),
        "model": agent.get("model", cfg.get("model", "")),
        "resources": [f"file://{r}" for r in agent.get("resources", [])],
        "welcomeMessage": f"{agent['name']} online."
    }
    p = out / "agents" / f"{agent['name']}.json"
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(json.dumps(obj, indent=2, ensure_ascii=False), encoding="utf-8")


def gen_claude(agent, prompt, cfg, out):
    """Generate .claude/agents/NAME/AGENT.md format."""
    tools = ", ".join(agent.get("tools", ["Read", "Write", "Bash", "Grep", "Glob"]))
    md = f"""---
name: {agent['name']}
description: {agent.get('description', '')}
tools: {tools}
model: {agent.get('model', cfg.get('model', 'sonnet'))}
---

{prompt}
"""
    p = out / "agents" / agent["name"] / "AGENT.md"
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(md, encoding="utf-8")


def gen_codex(agent, prompt, cfg, out):
    """Generate per-agent AGENTS.md + config.toml."""
    d = out / "agents" / agent["name"]
    d.mkdir(parents=True, exist_ok=True)
    (d / "AGENTS.md").write_text(f"# {agent['name']}\n\n{prompt}\n", encoding="utf-8")
    toml = f'model = "{agent.get("model", cfg.get("model", "gpt-5.3-codex"))}"\napproval_policy = "never"\nsandbox_mode = "workspace-write"\n'
    (d / "config.toml").write_text(toml, encoding="utf-8")


def gen_copilot(agent, prompt, cfg, out):
    """Generate .github/agents/*.agent.md format."""
    md = f"""---
name: {agent['name']}
description: {agent.get('description', '')}
---

{prompt}
"""
    p = out / "agents" / f"{agent['name']}.agent.md"
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(md, encoding="utf-8")


def gen_aider(agent, prompt, cfg, out):
    """Generate per-agent .aider.conf.yml + conventions file."""
    d = out / "agents" / agent["name"]
    d.mkdir(parents=True, exist_ok=True)
    model = agent.get("model", cfg.get("model", "claude-sonnet-4-6"))
    yml = f"model: {model}\nyes-always: true\nauto-commits: true\n"
    (d / ".aider.conf.yml").write_text(yml, encoding="utf-8")
    (d / "conventions.md").write_text(f"# {agent['name']} Conventions\n\n{prompt}\n", encoding="utf-8")


def gen_gemini(agent, prompt, cfg, out):
    """Generate per-agent GEMINI.md."""
    d = out / "agents" / agent["name"]
    d.mkdir(parents=True, exist_ok=True)
    (d / "GEMINI.md").write_text(f"# {agent['name']}\n\n{prompt}\n", encoding="utf-8")


GENERATORS = {
    "kiro": gen_kiro, "claude": gen_claude, "codex": gen_codex,
    "copilot": gen_copilot, "aider": gen_aider, "gemini": gen_gemini,
}

# ── Startup command builders ────────────────────────────────

def start_cmd(cli, agent_name, model, prompt_short):
    """Return (windows_cmd, mac_cmd) to launch one agent."""
    if cli == "kiro":
        base = f'kiro-cli chat --agent {agent_name} --trust-all-tools'
        if model: base += f' --model {model}'
        return base + ' "start"', base + ' "start"'
    elif cli == "claude":
        base = f'claude --agent {agent_name} -p "start" --allowedTools "Bash,Read,Write,Edit,Grep,Glob"'
        if model: base += f' --model {model}'
        return base, base
    elif cli == "codex":
        base = f'codex --full-auto'
        if model: base += f' -m {model}'
        return base + ' "start"', base + ' "start"'
    elif cli == "copilot":
        base = f'copilot --agent={agent_name} --autopilot --allow-all-tools -p "start"'
        return base, base
    elif cli == "aider":
        base = f'aider --yes-always'
        if model: base += f' --model {model}'
        return base + ' --message "start"', base + ' --message "start"'
    elif cli == "gemini":
        return 'gemini "start"', 'gemini "start"'
    return f'echo "Unknown CLI: {cli}"', f'echo "Unknown CLI: {cli}"'


# ── Main ────────────────────────────────────────────────────

def main():
    config_path = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("config.yaml")
    if not config_path.exists():
        sys.exit(f"Config not found: {config_path}")

    cfg = yaml.safe_load(config_path.read_text(encoding="utf-8"))
    cli = cfg.get("cli", "kiro")
    gen = GENERATORS.get(cli)
    if not gen:
        sys.exit(f"Unsupported CLI: {cli}. Options: {', '.join(GENERATORS)}")

    out = Path("output")
    if out.exists():
        shutil.rmtree(out)
    out.mkdir()

    # Create directory structure
    for d in ["review-queue/pending", "review-queue/approved", "review-queue/rejected",
              "backlogs", "journals"]:
        (out / d).mkdir(parents=True, exist_ok=True)
        (out / d / ".gitkeep").touch()

    # Collect all agents for startup scripts
    all_agents = []

    # Process teams
    for team_name, team in cfg.get("teams", {}).items():
        for w in team.get("workers", []):
            prompt = build_prompt(w, "worker", cfg)
            gen(w, prompt, cfg, out)
            model = w.get("model", cfg.get("model", ""))
            all_agents.append((w["name"], model, "worker"))
            # Create backlog + journal stubs
            for r in w.get("resources", []):
                p = out / r
                if not p.exists():
                    p.parent.mkdir(parents=True, exist_ok=True)
                    p.write_text(f"# {w['name']} — {Path(r).stem}\n\n_Add tasks here._\n", encoding="utf-8")
            j = out / "journals" / f"{w['name']}.md"
            if not j.exists():
                j.write_text(f"# {w['name']} Work Journal\n\n_No entries yet._\n", encoding="utf-8")

        for r in team.get("reviewers", []):
            prompt = build_prompt(r, "reviewer", cfg)
            gen(r, prompt, cfg, out)
            model = r.get("model", cfg.get("model", ""))
            all_agents.append((r["name"], model, "reviewer"))
            j = out / "journals" / f"{r['name']}.md"
            if not j.exists():
                j.write_text(f"# {r['name']} Work Journal\n\n_No entries yet._\n", encoding="utf-8")

    # Coordinator
    coord = cfg.get("coordinator")
    if coord:
        prompt = build_prompt(coord, "coordinator", cfg)
        gen(coord, prompt, cfg, out)

    # Shared resources
    for r in cfg.get("shared_resources", []):
        p = out / r
        if not p.exists():
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(f"# {Path(r).stem}\n\n_Shared resource — edit as needed._\n", encoding="utf-8")

    # ── Generate startup scripts ──

    # Agent loop script (shared by both platforms)
    # Windows PowerShell
    loop_ps1 = out / "scripts" / "agent-loop.ps1"
    loop_ps1.parent.mkdir(parents=True, exist_ok=True)
    loop_ps1.write_text(textwrap.dedent(f"""\
        # agent-loop.ps1 — Keeps an agent running forever
        param([string]$agent, [string]$cmd)
        $first = $true
        while ($true) {{
            Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Starting $agent..." -ForegroundColor Cyan
            Invoke-Expression $cmd
            Write-Host "[$(Get-Date -Format 'HH:mm:ss')] $agent ended. Restarting in 10s..." -ForegroundColor Yellow
            Start-Sleep -Seconds 10
        }}
    """), encoding="utf-8")

    # macOS/Linux bash
    loop_sh = out / "scripts" / "agent-loop.sh"
    loop_sh.write_text(textwrap.dedent(f"""\
        #!/usr/bin/env bash
        # agent-loop.sh — Keeps an agent running forever
        AGENT="$1"; shift; CMD="$@"
        while true; do
            echo "[$(date +%H:%M:%S)] Starting $AGENT..."
            eval "$CMD"
            echo "[$(date +%H:%M:%S)] $AGENT ended. Restarting in 10s..."
            sleep 10
        done
    """), encoding="utf-8")

    # Start-all scripts
    ps1_lines = ['# start-all.ps1 — Launch all agents\n',
                 f'Set-Location $PSScriptRoot\\..\\\n',
                 f'git pull\n\n']
    sh_lines = ['#!/usr/bin/env bash\n',
                '# start-all.sh — Launch all agents\n',
                'cd "$(dirname "$0")/.." || exit 1\n',
                'git pull\n\n']

    for name, model, role in all_agents:
        win_cmd, mac_cmd = start_cmd(cli, name, model, "")
        ps1_lines.append(
            f'Start-Process powershell -ArgumentList "-NoExit", "-Command", '
            f'"cd $PWD; & ./scripts/agent-loop.ps1 -agent {name} -cmd \'{win_cmd}\'"\n'
        )
        sh_lines.append(
            f'bash scripts/agent-loop.sh "{name}" {mac_cmd} &\n'
        )

    ps1_lines.append(f'\nWrite-Host "Done! {{0}} agents launched." -f {len(all_agents)}\n')
    sh_lines.append(f'\necho "Done! {len(all_agents)} agents launched."\nwait\n')

    (out / "start-all.ps1").write_text("".join(ps1_lines), encoding="utf-8")
    (out / "start-all.sh").write_text("".join(sh_lines), encoding="utf-8")

    # Summary
    print(f"\n[OK] Generated for: {cli}")
    print(f"   Agents: {len(all_agents)} ({sum(1 for _,_,r in all_agents if r=='worker')} workers, {sum(1 for _,_,r in all_agents if r=='reviewer')} reviewers)")
    if coord:
        print(f"   Coordinator: {coord['name']}")
    print(f"   Output: {out.resolve()}")
    print(f"\n   Windows:  powershell -File output/start-all.ps1")
    print(f"   macOS:    bash output/start-all.sh\n")


if __name__ == "__main__":
    main()
