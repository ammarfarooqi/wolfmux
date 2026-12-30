"""Validate sender-supplied cards before the native store writes a human request."""

import json
from datetime import datetime, timezone
import re
import sys


# First and last code point of every range that text for the human, and an answer, may not have: the
# categories Cc, Cf, Cs and Co of Unicode 17, and UNSEEN without the emoji presentation selector U+FE0F.
# A fixed table: the Unicode tables of Python and of a browser differ by version. The page gets this one.
# A newline is in it, and is allowed only where text may have more than one line, as in an answer.
REFUSED_IN_TEXT = (
    (0x0000, 0x001F), (0x007F, 0x009F), (0x00AD, 0x00AD), (0x034F, 0x034F), (0x0600, 0x0605),
    (0x061C, 0x061C), (0x06DD, 0x06DD), (0x070F, 0x070F), (0x0890, 0x0891), (0x08E2, 0x08E2),
    (0x115F, 0x1160), (0x17B4, 0x17B5), (0x180B, 0x180F), (0x200B, 0x200F), (0x202A, 0x202E),
    (0x2060, 0x2064), (0x2066, 0x206F), (0x3164, 0x3164), (0xD800, 0xF8FF), (0xFE00, 0xFE0E),
    (0xFEFF, 0xFEFF), (0xFFA0, 0xFFA0), (0xFFF9, 0xFFFB), (0x110BD, 0x110BD), (0x110CD, 0x110CD),
    (0x13430, 0x1343F), (0x1BCA0, 0x1BCA3), (0x1D173, 0x1D17A), (0xE0001, 0xE0001), (0xE0020, 0xE007F),
    (0xE0100, 0xE01EF), (0xF0000, 0xFFFFD), (0x100000, 0x10FFFD),
)
_REFUSED = re.compile("[" + "".join(f"{chr(first)}-{chr(last)}" for first, last in REFUSED_IN_TEXT) + "]")
# Otherwise-invisible letters and marks.
UNSEEN = re.compile("[\u034f\u115f\u1160\u17b4\u17b5\u180b-\u180d\u180f\u3164\ufe00-\ufe0f\uffa0"
                    "\U000e0100-\U000e01ef]")
ACTION_VERBS = frozenset("""
    accept add allow amend answer apply appoint approve archive assign authorize authorise
    cancel change check choose clarify close compare complete confirm consider create decide
    decline define delete designate dismiss elect enable endorse establish evaluate explain extend
    file grant identify indicate inspect invite keep launch limit make merge move name nominate
    open pause pick plan prioritize prioritise proceed provide publish read recommend reduce
    reject release remove rename reply request resolve respond restore resume retain return review
    revoke schedule select send set share sign specify start stop submit suggest support switch
    tell test transfer unblock update use verify vote waive withdraw write
""".split())
ACTION_FIX = "Start action with a verb, for example ‘Approve a test email’."
FIELDS = frozenset((
    "kind", "action", "why", "context", "deadline_at", "fallback", "default_option_index",
    "options", "reply_label", "reply_hint", "body",
))
DEADLINE_LIMIT = 35
FRACTION_WIDTH = DEADLINE_LIMIT - len("YYYY-MM-DDTHH:MM:SS.Z")
TIMESTAMP = re.compile(r"([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})"
                       r"(?:\.([0-9]+))?(Z|[+-](?:[01][0-9]|2[0-3]):[0-5][0-9])")
SENTENCE_BREAK = re.compile(r"[.!?]\s+\S")


def unshowable_character(text, *, multiline=True):
    """The first refused character, or None. U+FE0F is allowed, but shown explicitly on review."""
    found = _REFUSED.search(text.replace("\n", "") if multiline else text)
    return found and found[0]


def fail(field, limit, fix):
    raise ValueError(f"{field}: {limit}. {fix}")


def field_text(field, value, limit, *, verbatim=False, fix=None):
    rule = f"1 to {limit:,} characters" + ("" if verbatim else " on one line")
    fix = fix or ("Use plain text for the original note." if verbatim else "Use plain text on one line.")
    if (not isinstance(value, str) or not 1 <= len(value.strip()) <= limit
            or unshowable_character(value, multiline=verbatim)
            or (not verbatim and len(value.splitlines()) != 1)):
        fail(field, rule, fix)
    return value if verbatim else value.strip()


def option_list(card):
    options = card.get("options")
    if not isinstance(options, list) or not 2 <= len(options) <= 4:
        fail("options", "2 to 4 alternatives", "List the recommended alternative first.")
    cleaned = []
    for index, option in enumerate(options):
        prefix = f"options[{index}]"
        if not isinstance(option, dict) or set(option) != {"label", "effect"}:
            fail(prefix, "one label and one effect", "Supply only the two text fields.")
        cleaned.append({
            "label": field_text(f"{prefix}.label", option["label"], 28),
            "effect": field_text(f"{prefix}.effect", option["effect"], 60),
        })
    if len({option["label"].casefold() for option in cleaned}) != len(cleaned):
        fail("options[].label", "distinct replies up to 28 characters each", "Give each option a unique label.")
    return cleaned


def utc_timestamp(value):
    """An exact, sortable UTC timestamp, or None for an invalid or absent date."""
    if not isinstance(value, str) or len(value) > DEADLINE_LIMIT or not (match := TIMESTAMP.fullmatch(value)):
        return None
    date, fraction, offset = match.groups()
    offset = "+00:00" if offset == "Z" else offset
    try:
        instant = datetime.fromisoformat(date + offset).astimezone(timezone.utc)
    except (ValueError, OverflowError):
        return None
    # Offsets only change whole minutes. Keep the decimal digits outside datetime's precision.
    seconds = instant.isoformat(timespec="seconds").split("+", 1)[0]
    return f"{seconds}.{(fraction or '').ljust(FRACTION_WIDTH, '0')}Z"


def deadline_text(value):
    fix = "Use a future timestamp such as 2026-12-30T15:00:00+05:00."
    value = field_text("deadline_at", value, DEADLINE_LIMIT, fix=fix)
    if utc_timestamp(value) is None:
        fail("deadline_at", f"one RFC 3339 timestamp with an offset, up to {DEADLINE_LIMIT} characters", fix)
    return value


def validate(card):
    if not isinstance(card, dict):
        fail("card", "one JSON object", "File the sender fields with --card-file.")
    action = field_text("action", card.get("action"), 70, fix=ACTION_FIX)
    verb = re.match(r"[A-Za-z]+\b", action)
    if verb is None or verb[0].lower() not in ACTION_VERBS or SENTENCE_BREAK.search(action):
        fail("action", "one verb-led sentence, up to 70 characters", ACTION_FIX)
    if card.keys() - FIELDS:
        fail("card", "sender fields only", "Remove extra fields and any service fields such as status.")
    kind = card.get("kind")
    if kind not in ("decision", "approval", "question"):
        fail("kind", "one of decision, approval, question", "Choose the kind of reply you need.")
    why = field_text("why", card.get("why"), 110)
    if SENTENCE_BREAK.search(why):
        fail("why", "one sentence, up to 110 characters", "Explain why this reader is needed in one sentence.")
    context = card.get("context")
    if not isinstance(context, list) or not 2 <= len(context) <= 3:
        fail("context", "2 or 3 facts, up to 110 characters each", "Provide the facts as a JSON array.")
    body = field_text("body", card.get("body"), 8000, verbatim=True)
    if len(body.encode("utf-8")) > 65536:
        fail("body", "8,000 trimmed characters and 65,536 bytes", "Remove surrounding padding from the note.")
    checked = {
        "kind": kind, "action": action, "why": why, "body": body,
        "context": [field_text(f"context[{index}]", fact, 110) for index, fact in enumerate(context)],
    }
    if kind == "question":
        if "options" in card:
            fail("options", "decisions and approvals only", "Omit options for a written question.")
        checked["reply_label"] = field_text("reply_label", card.get("reply_label"), 24)
    else:
        checked["options"] = option_list(card)
        if "reply_label" in card:
            fail("reply_label", "written questions only, up to 24 characters", "Omit it to use ‘Your reply’.")
    if "reply_hint" in card:
        checked["reply_hint"] = field_text("reply_hint", card["reply_hint"], 36)
    if ("deadline_at" in card) != ("fallback" in card):
        fail("deadline_at and fallback", "a timestamp up to 35 characters and an outcome up to 90 characters",
             "Supply both fields for a timed default or omit both to wait indefinitely.")
    if "deadline_at" in card:
        checked["deadline_at"] = deadline_text(card["deadline_at"])
        checked["fallback"] = field_text("fallback", card["fallback"], 90)
    if "default_option_index" in card:
        index = card["default_option_index"]
        choices = checked.get("options", [])
        rule = "a zero-based integer from 0 to 3 within options"
        if type(index) is not int or not 0 <= index < len(choices):
            fail("default_option_index", rule, "Use an index of a supplied option or omit the field.")
        if checked.get("fallback") != choices[index]["effect"]:
            fail("default_option_index", rule, "Provide deadline_at and set fallback to the selected option’s effect.")
        checked["default_option_index"] = index
    return checked


def unique_object(pairs):
    result = {}
    for field, value in pairs:
        if field in result:
            fail("card", "one value per field", "Remove duplicate JSON keys.")
        result[field] = value
    return result


if __name__ == "__main__":
    try:
        with open(sys.argv[1], encoding="utf-8") as source:
            card = json.load(source, object_pairs_hook=unique_object)
        print(json.dumps(validate(card), ensure_ascii=False, separators=(",", ":")))
    except (OSError, UnicodeError, json.JSONDecodeError, RecursionError):
        sys.exit("teamctl: card: one valid UTF-8 JSON object. Check the path and contents of --card-file.")
    except ValueError as error:
        sys.exit(f"teamctl: {error}")
