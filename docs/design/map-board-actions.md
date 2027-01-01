# Task actions from the Map

The Mac app uses the shared signed action sheet for three task changes. Reassign
keeps the current status and sends both agents a message. Tasks in review keep
their assignee, and closed tasks keep their assignment history. Reopen moves a
closed task to In progress and uses one round. Close records who closed the task
and that checks were not run.

The native store checks the signed task state again in the same transaction
that changes the task and saves the notices. An open question prevents a close.
Approval requests are files attached to an agent. A pending request prevents a
close when the sheet is prepared or checked again under the team lock. A request
filed after that check stays pending and still needs its own decision.

Keep the actions disabled until the shared flow and these callbacks have been
reviewed together.
