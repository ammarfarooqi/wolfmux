# DRAFT: not posted. For review only.

Wed 16 Dec, launch week. Do not post without Ammar's OK.

## X

Your Claude Code worker says "done".
Did anything actually check it?

Wolfmux: a lead agent that won't let your Claude Code workers ship unverified code.

[screenshot: failed teamctl verify]

## LinkedIn

"Done" is not the same as "verified".

If you run several Claude Code workers at once, you have seen this. A worker reports success. The tests were never run, or they ran on files that were never committed. You find out later.

Wolfmux puts a lead agent in front of that. Turn on its review gate and give a task its checks. The lead then runs `teamctl verify`, which runs those checks again on a clean copy of the worker's commit. If they fail, the task cannot be accepted without an override, and the lead sends it back.

It is for people who run more than one coding agent and do not want to take "done" on trust.

[screenshot: failed teamctl verify]
