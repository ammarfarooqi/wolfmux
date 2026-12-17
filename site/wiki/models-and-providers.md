---
title: Models and providers
description: Which model keys teamctl start and spawn accept, what each one runs and what pays for it, how keys are stored, and how Wolfmux keeps Claude models current.
order: 40
---

Wolfmux can put any model in any seat, as lead or as teammate, and mix them in one team. This page lists the model keys, says what each one runs and what pays for it, and explains where the keys live and how the newest Claude model is picked.

## The model keys

These keys work for `teamctl start` and `teamctl spawn`.

| Key | Runs | Pays with |
|-----|------|-----------|
| `glm53`, `flash` | Claude Code + GLM-5.3 / GLM-5.3 Flash | Z.ai GLM Coding Plan |
| `kimi` | Claude Code + Kimi for Coding | Kimi for Coding subscription (a Kimi Code membership key, starts `sk-kim`) |
| `minimax` | Claude Code + MiniMax M3 | MiniMax Coding Plan |
| `qwen` | Claude Code + Qwen 3.7 Plus | Alibaba Model Studio coding plan (the key starts `sk-sp-`) |
| `moonshot` | Claude Code + Kimi K3 API | Moonshot platform API: metered |
| `deepseek` | Claude Code + DeepSeek V4 | DeepSeek API: metered |
| `byteplus` | Claude Code + GLM 5.4 through BytePlus ModelArk | BytePlus ModelArk API: metered |
| `openrouter` | Claude Code + DeepSeek V4 through OpenRouter (default `deepseek/deepseek-v4-pro`) | OpenRouter prepaid credits: metered |
| `fable`, `opus`, `sonnet`, `haiku` | Claude Code + that Claude model | Claude subscription |
| `astra` | Codex CLI + GPT-6.2 Astra | ChatGPT subscription |
| `sol` | Codex CLI + GPT-6.2 Sol | ChatGPT subscription |

Other forms:

- `claude:<model-id>` and `codex:<model-id>` run any other model of those two subscriptions, on the same subscription.
- `kimi:<id>`, `moonshot:<id>`, `deepseek:<id>`, `byteplus:<id>`, `minimax:<id>`, `qwen:<id>` and `openrouter:<id>` pick another model id of that provider. For OpenRouter, any model works as `openrouter:<vendor/model>`.
- GLM is not pinnable. Its plan covers exactly its two models.

```bash
teamctl start fable
teamctl spawn sam glm53
teamctl spawn kim openrouter:deepseek/deepseek-v4-pro
```

Every one of these keys can lead a team, not only work as a teammate.

## Which model to use for what

Use the cheapest model that can do the job.

- `haiku`: mechanical work.
- `sonnet`: normal implementation and ordinary reviews.
- `opus`: hard code, security, money, auth and adversarial review.
- `fable`: only when you ask for it.

On the ChatGPT plan:

- `sol` for code work and code reviews.
- `codex:gpt-6.1-terra` for writing, visual work and second opinions.
- `codex:gpt-6-luna` for simple, high-volume work.
- `astra` only when you ask.

Metered providers do mechanical work only. They never do security, money or customer data. The full table, with prices and sources, is in the Staff step of `TEAM_PROTOCOL.md` in the repository.

## Subscriptions and metered providers

Inference runs on subscriptions by default: the Claude, ChatGPT and coding-plan keys you already have. Four providers are pay-as-you-go APIs: Moonshot's platform (`moonshot`), DeepSeek (`deepseek`), BytePlus ModelArk (`byteplus`) and OpenRouter (`openrouter`). They refuse to run until you do both of these yourself:

1. Store their key in the Keychain.
2. Put this line in `~/.config/wolfmux/config`:

```bash
WOLFMUX_METERED=on
```

Until then, `teamctl spawn` and `teamctl start` refuse with exit 77 and the launcher refuses with exit 78, each naming the missing switch. Once a metered agent runs, `teamctl status` marks it with `$` after its label.

Metered billing has no local cap. A long run costs what the vendor's per-request prices make it cost, for as long as the balance you loaded lasts. There is no metered proxy in Wolfmux. See [security and billing](/wiki/security-and-billing/) for how the gate works and where it stops.

## Keys live in the Keychain

Each provider has its own Keychain service. Z.ai keeps `zai-coding-plan`. The others use `wolfmux-<provider>`:

```bash
security add-generic-password -U -s zai-coding-plan -a "$USER" -l "Z.ai Coding Plan API key" -w
security add-generic-password -U -s wolfmux-kimi     -a "$USER" -l "Kimi for Coding API key"      -w
security add-generic-password -U -s wolfmux-moonshot -a "$USER" -l "Moonshot platform API key"    -w
security add-generic-password -U -s wolfmux-deepseek -a "$USER" -l "DeepSeek API key"             -w
security add-generic-password -U -s wolfmux-byteplus -a "$USER" -l "BytePlus ModelArk API key"     -w
security add-generic-password -U -s wolfmux-openrouter -a "$USER" -l "OpenRouter key"            -w
security add-generic-password -U -s wolfmux-minimax  -a "$USER" -l "MiniMax Coding Plan API key"  -w
security add-generic-password -U -s wolfmux-qwen     -a "$USER" -l "Alibaba Model Studio API key" -w
```

A provider worker needs its key stored first. `teamctl doctor` says which keys are set up. OpenRouter keys come from openrouter.ai/settings/keys and start with `sk-or-`.

### The two Kimi keys

Both say "Kimi" and start with `sk-`, but they are not interchangeable.

- A Kimi Code membership key (from the Kimi Code console, starts `sk-kim`) belongs to `kimi`.
- A key created at platform.kimi.ai belongs to `moonshot`.

Put one in the other's slot and the endpoint answers 401 while everything on your side looks right. Run this to find it:

```bash
teamctl doctor --probe
```

It sends one incomplete request per stored key. Nothing is generated and nothing is billed. It shows only the HTTP status, and says `the key in 'wolfmux-kimi' is rejected by <endpoint>` when that is the case. It also warns when a `kimi` key does not start with `sk-kim` or a `qwen` key does not start with `sk-sp-`. Plain `teamctl doctor` stays offline and never reads a key.

## Auth modes

A provider worker gets its key one of two ways. Set `WOLFMUX_<PROVIDER>_AUTH_MODE` in `~/.config/wolfmux/config`.

- `helper` (the default): Claude Code is given a command that reads the Keychain on demand, so the key is never in an environment. Claude Code prints `Both CLAUDE_CODE_OAUTH_TOKEN and apiKeyHelper set: auth may not work as expected`. That warning is expected and harmless. It is not the cause of a 401 next to it.
- `env`: the vendor's own variable (`ANTHROPIC_API_KEY` for Kimi Code, `ANTHROPIC_AUTH_TOKEN` for the others). It is a last resort, for an endpoint that refuses helper-mode headers. It cannot fix a wrong key. With `ANTHROPIC_API_KEY` set, Claude Code asks "Do you want to use this API key?" (default No), so an unattended worker waits at that prompt until a human answers in the pane. Wolfmux does not edit your `~/.claude.json` to answer for you.

A 401 means the key first. Run `teamctl doctor --probe` before you change the mode.

## Always the newest model

`fable`, `opus`, `sonnet` and `haiku` follow Claude Code's own aliases, which Claude Code documents as "an alias for the latest model". With `WOLFMUX_MODEL_POLICY=latest` (the default), teamctl asks Claude Code what an alias means for your account the first time an agent starts on it each day. That is one small print-mode call, cached in `~/.wolfmux/models/`. `status`, the status bar and `doctor` never make it.

A new release reaches new agents by itself. The id an agent starts on is written to its record, so its label is right. `teamctl doctor` and the status bar say when a running agent is on an older model, with the `teamctl restart <role> --continue` that moves it. Nothing restarts by itself. If the call fails, the built-in id is used and every spawn warns.

A pin wins. `WOLFMUX_OPUS_MODEL=<id>` in `~/.config/wolfmux/config` means that id until you delete the line. `WOLFMUX_MODEL_POLICY=pinned` keeps the built-in ids of the release.

```bash
teamctl models                 # alias, id, label and where it came from; agents and newer models
teamctl models --refresh       # ask Claude Code again now
teamctl models --json
```

Which model an agent runs is worked out in one place, and `status`, `teams`, the dashboard, `models` and `doctor` all show that answer. A `*` in a table marks an answer taken from the agent's transcript because its record has no id. If nobody can name the model, you see tokens and no percentage.

## Related pages

- [Commands](/wiki/commands/)
- [Security and billing isolation](/wiki/security-and-billing/)
- [Spend fewer tokens](/wiki/saving-tokens/)
- [Teams and worktrees](/wiki/teams-and-worktrees/)
- [Troubleshooting](/wiki/troubleshooting/)
- [Usage reference](/docs/usage/)
- [ADR-0020: providers beyond the three subscriptions](/docs/adr/0020-providers-beyond-the-three-subscriptions/)
- [ADR-0024: doctor probe and key sources](/docs/adr/0024-doctor-probe-and-key-sources/)
