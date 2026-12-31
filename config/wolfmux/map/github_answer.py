"""Check what GitHub answered and make the Map's facts of it. Asks nothing, reads no file."""

from __future__ import annotations

from datetime import datetime, timezone
import json
import re
from unicodedata import category

TITLE_LIMIT = 200

_OID = re.compile(r"[0-9a-f]{40}(?:[0-9a-f]{24})?")
_FAILED = {"FAILURE", "ERROR", "TIMED_OUT", "STARTUP_FAILURE"}
_QUIET = {"NEUTRAL", "SKIPPED", "STALE"}
_CONFLICT = {"CONFLICTING": "yes", "MERGEABLE": "no", "UNKNOWN": "unknown"}


def _iso(seconds) -> str:
    return datetime.fromtimestamp(seconds, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _seconds(text) -> float:
    return datetime.strptime(text, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc).timestamp()


def clean_title(text, number) -> str:
    """One line without control, format and direction characters."""
    shown = "".join(" " if category(mark) in ("Cc", "Zl", "Zp") else mark for mark in text
                    if category(mark) not in ("Cf", "Cs", "Co", "Cn"))
    return " ".join(shown.split())[:TITLE_LIMIT] or f"Pull request #{number}"


def _whole(value) -> int:
    """A count, or ValueError: anything else could reach the page as no valid JSON."""
    if type(value) is not int or value < 0:
        raise ValueError
    return value


def _no_constant(name):
    raise ValueError(name)  # json.loads takes NaN and Infinity, a browser does not.


def checks_of(rollup) -> dict:
    counts = {}
    total = 0
    if rollup is not None:
        contexts = rollup["contexts"]
        total = _whole(contexts["totalCount"])
        for row in (*(contexts["checkRunCountsByState"] or ()), *(contexts["statusContextCountsByState"] or ())):
            counts[row["state"]] = counts.get(row["state"], 0) + _whole(row["count"])

    def count(states):
        return sum(counts.get(state, 0) for state in states)

    failed, passed = count(_FAILED), count({"SUCCESS"})
    waiting, cancelled = count({"ACTION_REQUIRED"}), count({"CANCELLED"})
    # Every other word, and a check without one, is not finished: it must never read as passed.
    running = max(total, sum(counts.values())) - failed - passed - waiting - cancelled - count(_QUIET)
    state = next((name for name, number in (
        ("failed", failed), ("running", running), ("waiting", waiting),
        ("cancelled", cancelled), ("passed", passed)) if number > 0), "none")
    return {"state": state, "failed": failed, "running": running, "passed": passed}


def review_of(node) -> str:
    decision = node["reviewDecision"]
    if decision is None:
        states = {review["state"] for review in node["latestOpinionatedReviews"]["nodes"]}
        decision = next((state for state in ("CHANGES_REQUESTED", "APPROVED") if state in states), None)
    if decision == "CHANGES_REQUESTED":
        return "changes"
    if decision == "APPROVED":
        return "approved"
    return "requested" if node["reviewRequests"]["totalCount"] > 0 else "none"


def _fact(node, state) -> dict | None:
    number, title, oid, branch = node["number"], node["title"], node["headRefOid"], node["headRefName"]
    if type(number) is not int or not 0 < number < 2**31 or not isinstance(title, str) \
            or not isinstance(branch, str) or not isinstance(oid, str) or not _OID.fullmatch(oid):
        raise ValueError
    if node["isCrossRepository"] is not False:
        return None
    fact = {"number": number, "title": clean_title(title, number), "draft": node["isDraft"] is True,
            "branch": branch, "oid": oid, "state": state, "created": _seconds(node["createdAt"]),
            "merged": None, "checks": None, "review": None, "requests": 0, "conflict": None, "quiet": False}
    if state == "merged":
        return {**fact, "merged": _seconds(node["mergedAt"])}
    commits = node["commits"]["nodes"]
    return {**fact, "checks": checks_of(commits[0]["commit"]["statusCheckRollup"] if commits else None),
            "review": review_of(node), "requests": _whole(node["reviewRequests"]["totalCount"]),
            "conflict": _CONFLICT.get(node["mergeable"], "unknown")}


class _Unread(Exception):
    """GitHub gave no facts. `state` is what the page is told."""

    def __init__(self, state):
        super().__init__(state)
        self.state = state


def read_answer(code, output) -> tuple[dict, bool, dict]:
    """({number: fact}, capped, rate limit), or _Unread. An answer with any error in it is no answer:
    GitHub leaves out what a login may not see, and a missing check must not read as a good one."""
    try:
        answer = json.loads(output, parse_constant=_no_constant)
        errors = answer.get("errors") or []
        said = " ".join([str(answer.get("message", "")), *(str(row.get("message", "")) for row in errors)]).lower()
        kinds = {row.get("type") for row in errors}
        status = str(answer.get("status", ""))
        if "RATE_LIMITED" in kinds or "RATE_LIMIT" in kinds or "rate limit" in said:
            raise _Unread("limited")
        if status == "401":  # The token is expired or revoked: that says nothing about the repository.
            raise _Unread("unreachable")
        if status in ("403", "404") or kinds & {"NOT_FOUND", "FORBIDDEN", "INSUFFICIENT_SCOPES"}:
            raise _Unread("no_access")
        if code or errors:
            raise _Unread("unreachable")
        repository = answer["data"]["repository"]
        if repository is None:
            raise _Unread("no_access")
        facts = {}
        for state in ("merged", "open"):
            for node in repository[state]["nodes"]:
                fact = _fact(node, state)
                if fact is not None:
                    facts[fact["number"]] = fact
        rate = answer["data"]["rateLimit"]
        limit = {"remaining": _whole(rate["remaining"]), "reset": _seconds(rate["resetAt"])}
        return facts, _whole(repository["open"]["totalCount"]) > len(repository["open"]["nodes"]), limit
    except (ValueError, TypeError, KeyError, AttributeError, IndexError, OverflowError, RecursionError):
        raise _Unread("unreachable") from None
