#!/usr/bin/env python3
"""
Multi-Agent Kit — Interactive Setup Wizard
Clone → run setup.py → answer questions → everything generated.
"""
import os, sys, subprocess
from pathlib import Path

try:
    import yaml
except ImportError:
    subprocess.check_call([sys.executable, "-m", "pip", "install", "pyyaml", "-q"])
    import yaml


def ask(prompt, default=None):
    """Ask a question with optional default."""
    suffix = f" [{default}]" if default else ""
    ans = input(f"  {prompt}{suffix}: ").strip()
    return ans or default


def ask_int(prompt, default=1):
    while True:
        ans = ask(prompt, str(default))
        try:
            return int(ans)
        except ValueError:
            print("    ⚠ Please enter a number.")


def ask_choice(prompt, options, default=None):
    """Ask user to pick from options."""
    print(f"  {prompt}")
    for i, opt in enumerate(options, 1):
        marker = " ←" if opt == default else ""
        print(f"    {i}. {opt}{marker}")
    while True:
        ans = input(f"  Choice [{'1' if not default else options.index(default)+1}]: ").strip()
        if not ans:
            return default or options[0]
        try:
            idx = int(ans) - 1
            if 0 <= idx < len(options):
                return options[idx]
        except ValueError:
            pass
        print("    ⚠ Invalid choice.")


def ask_yn(prompt, default=True):
    d = "Y/n" if default else "y/N"
    ans = input(f"  {prompt} [{d}]: ").strip().lower()
    if not ans:
        return default
    return ans in ("y", "yes")


def banner():
    print("""
╔══════════════════════════════════════════════╗
║   🤖 Multi-Agent Kit — Setup Wizard         ║
║   Answer a few questions → team generated   ║
╚══════════════════════════════════════════════╝
""")


def main():
    banner()

    # 1. Project info
    print("─── Project ───")
    project_name = ask("Project name", "my-project")
    project_desc = ask("Brief description (what are you building?)", "")

    # 2. CLI tool
    print("\n─── CLI Tool ───")
    cli_options = ["kiro", "claude", "codex", "copilot", "aider", "gemini"]
    cli = ask_choice("Which AI CLI do you use?", cli_options, "kiro")

    # 3. Model
    print("\n─── Model ───")
    model_defaults = {
        "kiro": "claude-sonnet-4-6",
        "claude": "claude-sonnet-4-6",
        "codex": "gpt-5.3-codex",
        "copilot": "gpt-5.3",
        "aider": "claude-sonnet-4-6",
        "gemini": "gemini-3.1-pro",
    }
    model = ask("Default model", model_defaults.get(cli, "claude-sonnet-4-6"))

    # 4. Teams
    print("\n─── Teams ───")
    print("  Each team has workers (do the work) and optional reviewers (check quality).")
    num_teams = ask_int("How many teams?", 2)

    teams = {}
    for i in range(num_teams):
        print(f"\n  ── Team {i+1} ──")
        team_name = ask("Team name (e.g. frontend, backend, design)", f"team-{i+1}")
        team_desc = ask("What does this team do?", "")

        num_workers = ask_int("How many workers?", 1)
        workers = []
        for w in range(num_workers):
            if num_workers == 1:
                wname = ask("Worker name", f"{team_name}-worker")
            else:
                wname = ask(f"Worker {w+1} name", f"{team_name}-worker-{w+1}")
            wdesc = ask(f"What does {wname} do?", "")
            workers.append({"name": wname, "description": wdesc, "prompt": wdesc})

        has_reviewer = ask_yn("Add a reviewer for this team?", True)
        reviewers = []
        if has_reviewer:
            rname = ask("Reviewer name", f"{team_name}-reviewer")
            rdesc = ask(f"What does {rname} check for?", "Quality, best practices, correctness")
            reviewers.append({"name": rname, "description": rdesc, "prompt": rdesc})

        teams[team_name] = {
            "description": team_desc,
            "workers": workers,
            "reviewers": reviewers,
        }

    # 5. Coordinator
    print("\n─── Coordinator ───")
    has_coord = ask_yn("Add a coordinator (the main agent you talk to)?", True)
    coordinator = None
    if has_coord:
        coord_name = ask("Coordinator name", "director")
        coordinator = {
            "name": coord_name,
            "description": f"Project coordinator for {project_name}",
            "prompt": f"You coordinate all teams for {project_name}. {project_desc}",
        }

    # 6. Build config
    config = {
        "cli": cli,
        "model": model,
        "project_dir": ".",
        "comms": "file-based",
        "poll_interval": 60,
        "teams": {},
        "shared_resources": ["company-board.md", "REVIEWER-MINDSET.md"],
    }

    for tname, tdata in teams.items():
        team_cfg = {"description": tdata["description"], "workers": [], "reviewers": []}
        for w in tdata["workers"]:
            team_cfg["workers"].append({
                "name": w["name"],
                "description": w["description"],
                "prompt": f"You are {w['name']}. {w['prompt']}\nProject: {project_name} — {project_desc}",
                "tools": ["*"],
                "resources": [f"backlogs/{w['name']}-backlog.md", f"journals/{w['name']}.md"],
            })
        for r in tdata["reviewers"]:
            team_cfg["reviewers"].append({
                "name": r["name"],
                "description": r["description"],
                "prompt": f"You are {r['name']}, a senior reviewer. {r['prompt']}\nProject: {project_name} — {project_desc}",
                "resources": ["REVIEWER-MINDSET.md"],
            })
        config["teams"][tname] = team_cfg

    if coordinator:
        config["coordinator"] = {
            "name": coordinator["name"],
            "description": coordinator["description"],
            "prompt": coordinator["prompt"],
            "resources": ["company-board.md"],
        }

    # 7. Write config.yaml
    config_path = Path("config.yaml")
    with open(config_path, "w", encoding="utf-8") as f:
        yaml.dump(config, f, default_flow_style=False, allow_unicode=True, sort_keys=False)

    print(f"\n  ✅ config.yaml generated")

    # 8. Run generate.py
    print("\n─── Generating ───")
    subprocess.run([sys.executable, "generate.py"], check=True)

    # 9. Summary
    total_agents = sum(len(t["workers"]) + len(t["reviewers"]) for t in teams.values())
    print(f"""
╔══════════════════════════════════════════════╗
║   ✅ Setup Complete!                         ║
╠══════════════════════════════════════════════╣
║   Project: {project_name:<33}║
║   Teams: {len(teams):<35}║
║   Agents: {total_agents:<34}║
║   CLI: {cli:<37}║
╠══════════════════════════════════════════════╣
║   To start:                                  ║
║     Windows: powershell -File output/start-all.ps1  ║
║     macOS:   bash output/start-all.sh        ║
╚══════════════════════════════════════════════╝
""")


if __name__ == "__main__":
    main()
