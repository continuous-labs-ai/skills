# Continuous agent skills

Agent skills that teach coding agents to use Continuous products. Each skill follows the [Agent Skills](https://agentskills.io/specification) format: a folder under `skills/` with a `SKILL.md`.

| Skill | What it does |
| --- | --- |
| [cloud-box](skills/cloud-box/SKILL.md) | Create, use, and delete Cloud Boxes and their Snapshots through the Continuous REST API. |

## Install

Every skill needs a Continuous API key in `CONTINUOUS_API_KEY`.

| Agent | Install |
| --- | --- |
| Any agent that reads Agent Skills (Claude Code, Codex, Cursor, Copilot, Gemini CLI, OpenCode, and others) | `npx skills add continuous-labs-ai/skills --skill cloud-box` ([skills CLI](https://github.com/vercel-labs/skills); add `-a <agent>` to pick the agent, `-g` for every project) |
| Claude Code | `claude plugin marketplace add continuous-labs-ai/skills`, then `claude plugin install continuous@continuous-labs` |
| Codex | `codex plugin marketplace add continuous-labs-ai/skills`, then `codex plugin add continuous@continuous-labs` |
| VS Code (GitHub Copilot) | Turn on `chat.plugins.enabled`, run **Chat: Install Plugin From Source**, and enter `https://github.com/continuous-labs-ai/skills` |
| Gemini CLI | `gemini extensions install https://github.com/continuous-labs-ai/skills` |
| By hand | Copy `skills/cloud-box` into your agent's skills folder, for example `~/.claude/skills/` or `~/.agents/skills/` |

While this repository is private, these commands use your own GitHub access: GitHub CLI, SSH, or Git credentials.

## Layout

- `skills/<name>/SKILL.md`: the skills. This is the only content; everything else is packaging.
- `plugin.json`: the [Agent Plugins](https://agent-plugins.org) manifest, read by VS Code and other clients that follow it.
- `.claude-plugin/`, `.codex-plugin/`, `.cursor-plugin/`, `.agents/plugins/`: plugin and marketplace manifests for Claude Code, Codex, and Cursor.
- `gemini-extension.json`: the Gemini CLI extension manifest.

Keep `name`, `version`, and `description` the same in every manifest, and raise `version` in all of them for each release.

## Check a change

```bash
uvx --from skills-ref skills-ref validate skills/cloud-box
claude plugin validate .
```
