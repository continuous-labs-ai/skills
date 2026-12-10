# Contributing

## Layout

- `skills/<name>/SKILL.md`: the skills. This is the only content; everything else is packaging.
- `plugin.json`: the [Agent Plugins](https://agent-plugins.org) manifest, read by VS Code and other clients that follow it.
- `.claude-plugin/`, `.codex-plugin/`, `.cursor-plugin/`, `.agents/plugins/`: plugin and marketplace manifests for Claude Code, Codex, and Cursor.
- `gemini-extension.json`: the Gemini CLI extension manifest.

Keep `name`, `version`, and `description` the same in every manifest, and raise `version` in all of them for each release.

## Check a change

```bash
uvx --from skills-ref==0.1.1 agentskills validate skills/cloud-box
claude plugin validate .
```

