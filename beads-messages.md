# t144: Beads/bd wording in user-visible messages (base cd56b39)

Path: native = prints on a native project, beads = only on a Beads project, both = either.
Result of the audit: the lines the inventory named (views.sh:387/:395, inbox.sh:1600/:1603,
doctor.sh:516, store.sh:1883) are ALREADY chosen by store_kind() in this base, so they are KEEP.

## CHANGE (wrong on native)

| file:line | old text | new text | path |
|---|---|---|---|
| lib/finish.sh:261, :274, :278, :362 | `cannot ask Beads (...)` | `cannot ask $(store_label) (...)` ("the native store" on native) | both (native reads fail too) |
| lib/reclaim.sh:346, :393 | `cannot ask Beads (...)` | same, store_label | both |
| lib/reclaim.sh:506 | `Beads was not asked about $who` | `$(store_label) was not asked...` | both |
| lib/views.sh:543 | `ask that lead by Beads` | `ask that lead by message` | both |
| lib/agents.sh:1671 | `with a handover in Beads` | `with a handover in the task store` | both |
| lib/memory.sh:104 (+ tests/memory.sh:230) | `into Beads, Jira, Slack` | `into the store, Jira, Slack` (lead's extra item m816) | both |
| bin/teamctl:389, help/commands.spec:109, config/wolfmux/config:166 | `closed in Beads` | `closed in the task store` | both |
| lib/store.sh (new) | - | `store_label()` helper: text only, picks "the native store" or "Beads" | - |

## KEEP

| file:line | reason |
|---|---|
| views.sh:387, :395; inbox.sh:1600, :1603; agents.sh:1113, :2677/:2679; inbox.sh:1015; restore.sh:433; guard.sh:197; policy.sh:1066 | already inside a store_kind() branch; the Beads text only prints on Beads |
| doctor.sh:516 (header "second backend; native is the default") | already neutral |
| doctor.sh:523, :524 | print only when bd is installed; informational about an installed tool (t148 handles bd noise) |
| doctor.sh:526, :529, :534, :546; agents.sh:529-530 | already say the store is native / Beads only when beads |
| doctor.sh:170 (Codex rule lets Astra run teamctl and bd) | describes a rule file; true on both |
| doctor.sh:477-511 | Beads-slow checks, run only on a Beads project |
| store.sh:105-106, :1740-1778, :1823-1893, :1912, :1929, :1952-1958; beads.sh:47-102 | `teamctl store` / migrate / beads.sh commands: Beads is the subject, or run only on the Beads path |
| finish.sh:292-325, :298; reclaim.sh:401-454, :426 | after the native early return: Beads path only |
| inbox.sh:1983, :2471 | bd close/show path, after the native branch returns |
| cto-ledger.sh:100, :182; cto-address.sh:70; cto-human.sh:191; cto-registry.sh:724; authority.sh:52; stopgate.sh:245; metrics.sh:241; preset.sh:40; policy.sh:1862 | refusals printed only when the project IS on Beads |
| bin/teamctl:201, :247-249, :261, :465, :506; store.sh:1958 | usage text; each says "on a Beads project" or names both backends |
| guard.sh:262, inbox.sh:991, agents.sh:984 | the env var name BEADS_ACTOR, not prose |
| memory.sh text elsewhere, agents.sh:1671 etc. | covered above |

Counts: CHANGE 7 message groups (13 text lines + 3 spec/config copies + helper), KEEP about 70 lines.
