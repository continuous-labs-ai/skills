# Continuous agent skills

Give your agent its own cloud. Break it. Bring it all back.

Nothing to install. Nothing to keep running. Press Allow.

It speaks your cloud's own API, so the tools you already use just work. AWS today. Google Cloud and Azure are coming soon.

These skills teach coding agents to use Continuous products. Each skill follows the [Agent Skills](https://agentskills.io/specification) format: a folder under `skills/` with a `SKILL.md`.

| Skill | What it does |
| --- | --- |
| [cloud-box](skills/cloud-box/SKILL.md) | Gives an agent its own cloud to deploy to, break, and bring back from a Snapshot, without touching a real cloud account. |

## Install

Add the skill to your agent. The first time it needs a Cloud Box, it shows you a link and a code: sign up or sign in, check the code and press **Allow**. Signing up needs no card and comes with [free credit](https://docs.continuouslabs.ai/plans). The skill calls Continuous with `curl` and `jq`.

In CI, set `CONTINUOUS_API_KEY` to a key from [the Continuous app](https://app.continuouslabs.ai), under **Settings**, then **API keys**. The [Continuous docs](https://docs.continuouslabs.ai) cover the API in full.

| Agent | Install |
| --- | --- |
| Any agent that reads Agent Skills (Claude Code, Codex, Cursor, Copilot, Gemini CLI, OpenCode, and others) | `npx skills add continuous-labs-ai/skills --skill cloud-box` ([skills CLI](https://github.com/vercel-labs/skills); add `-a <agent>` to pick the agent, `-g` for every project) |
| Claude Code | `claude plugin marketplace add continuous-labs-ai/skills`, then `claude plugin install continuous@continuous-labs` |
| Codex | `codex plugin marketplace add continuous-labs-ai/skills`, then `codex plugin add continuous@continuous-labs` |
| VS Code (GitHub Copilot) | Turn on `chat.plugins.enabled`, run **Chat: Install Plugin From Source**, and enter `https://github.com/continuous-labs-ai/skills` |
| Gemini CLI | `gemini extensions install https://github.com/continuous-labs-ai/skills` |
| By hand | Copy `skills/cloud-box` into your agent's skills folder, for example `~/.claude/skills/` or `~/.agents/skills/` |

To change a skill or add one, see [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[Apache License 2.0](LICENSE).
