# Runaway check

The page starts with running agents. **Show stopped** includes parked agents and agents whose running state could not be read. The page requests its own readings while open. Coverage is across registered agents.

- Ten completions of the same command with the same result within three minutes cross the command threshold. The check needs the recorded result of each call.
- Six identical Claude tool errors in ten minutes cross the error threshold. The total is shown for context. Codex does not provide a verified general tool error count.
- New tokens count fresh input, including cache creation, plus output in one session. Cache reads are shown separately. The team limit is a default per agent session. An agent limit overrides it, and zero turns that limit off. Both token limits start off.
- The reader advances from the last saved offset and keeps a running token total with a bounded set of recent Claude message IDs. **Not known** means a source is absent or its initial scan is catching up. **Partly known** means the reader skipped data, such as an oversized record. The counters continue updating from later records. Raw commands and errors stay in the transcript.

Lead warnings start off for every team. In native Wolfmux Settings, select the team and use Touch ID to turn on **Runaway warnings to the lead**. The signature is verified when the setting is written. Each background check trusts the stored setting and its enable marker. Claude checks on its existing tool and turn hooks and Codex on completed-turn notifications. A busy team lock skips the check. A Map reading can precede a lead warning.

The mail attempt is recorded before handing the warning to the store. A check that stops before that point can retry after 30 and 60 seconds, for at most three attempts per incident. The Map reports delivery as unconfirmed if the hand-off result is uncertain. The check allows one mail attempt per agent and rule in a rolling hour, even if the signal clears or the agent restarts.

An incident can be cleared through the shared signed reset when it is available. It can recur after a reading below its threshold or a new session or worker process. Runaway check sends warnings. Automatic pause and stop are unavailable in 1.34.0.

Agents write the transcripts and can affect the counters. Touch ID governs changes made through Wolfmux's settings and Map flows.

- A failed or unconfirmed send uses the rule's warning slot for the hour.
- **Partly known** stays visible for that conversation.
- A slower pattern than ten identical completions in three minutes stays below the command threshold.
- Any program running as the same Mac user can write the stored setting and its enable marker.
