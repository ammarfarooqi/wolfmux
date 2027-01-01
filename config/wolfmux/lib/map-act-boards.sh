# Callbacks for the shared signed Map act. The core owns the proof and team
# lock. This file exposes no command or route of its own.

_map_board_refuse() { printf '%s\n' "$1" >&2; return 64; }

# This projection is shared by the sheet and the mutation. A rowid catches
# changes that share the task's second-resolution updated_at timestamp.
_map_board_task_sql() {
  printf '%s' "
    SELECT json_object(
      'id','t'||task.id, 'title',task.title, 'assignee',task.assignee,
      'status',task.status, 'updated_at',task.updated_at, 'status_since',task.status_since,
      'rounds',task.rounds, 'rounds_max',task.rounds_max,
      'security',COALESCE(${_STORE_TASK_ROUTE}->>'class'='security',0),
      'independent_review',${_STORE_OPUS_REVIEW_REQUIRED},
      'open_questions',(SELECT COUNT(*) FROM ask
         WHERE task_id=task.id AND state='open' AND answer_msg_id IS NULL),
      'change',(SELECT COALESCE(MAX(rowid),0) FROM event WHERE ref='t'||task.id
         AND kind IN ('status','task_create','task_claim','task_status','task_reassign',
           'task_note','task_review','task_accept','task_reopen','task_close','task_contract',
           'opus_review_required'))
    ) FROM task, p WHERE task.id=CAST(substr(j->>'task',2) AS INTEGER)"
}

# Approval files identify an agent rather than a task. Closing conservatively
# refuses when its assignee has a pending approval. Files published after
# this read remain open and still need a separate decision.
_map_board_pending_approvals() {
  local dir file approval id role="$1" ids='[]'
  dir="$(approvals_dir)"
  [ ! -L "$dir" ] || return 1
  if [ -e "$dir" ]; then
    [ -d "$dir" ] && [ -r "$dir" ] && [ -x "$dir" ] || return 1
  fi
  for file in "$dir"/A*.json; do
    id="${file##*/}"
    id="${id%.json}"
    valid_approval_id "$id" || continue
    [ ! -L "$file" ] || return 1
    [ -e "$file" ] || continue
    [ -f "$file" ] && [ -r "$file" ] || return 1
    approval="$("$JQ_BIN" -ce --arg role "$role" '
      if type != "object" or (.role | type != "string") or (.status | type != "string")
      then error("bad approval")
      else {pending: (.role == $role and .status == "pending")}
      end
    ' <"$file" 2>/dev/null)" || return 1
    if [ "$approval" = '{"pending":true}' ]; then
      ids="$(printf '%s' "$ids" | "$JQ_BIN" -ce --arg id "$id" '. + [$id]')" || return 1
    fi
  done
  printf '%s\n' "$ids"
}

_map_board_task_ask() {
  local action="$1" wish="$2" row assignee assignee_role ID_TEAM ID_ROLE role target='null'
  local row_status flags approvals='[]' db version
  # jq regexes use Unicode categories, including bidi controls and line and
  # paragraph separators. Both the title and reason are single-line fields.
  wish="$(printf '%s' "$wish" | "$JQ_BIN" -cse --arg act "$action" '
    def plain: type == "string" and length <= 4000
      and test("[^[:space:]]") and (test("[\\p{Cc}\\p{Cf}\\p{Cs}\\p{Zl}\\p{Zp}]") | not);
    if length != 1 then empty else .[0] end
    | select(type == "object" and (.task | type == "string" and test("\\At[1-9][0-9]{0,17}\\z")))
    | if $act == "reassign" then select(keys == ["role","task"] and
        (.role | type == "string" and test("\\A[A-Za-z0-9][A-Za-z0-9-]{0,63}\\z")))
      else select(keys == ["reason","task"] and (.reason | plain)
        and ($act != "reopen" or (.reason | utf8bytelength <= 2000)))
      end
  ' 2>/dev/null)" || { _map_board_refuse 'Use one task and a valid role or a plain one-line reason.'; return $?; }
  db="$(store_db)"
  if [ "$(store_kind)" != native ] || [ ! -f "$db" ] || [ -L "$db" ]; then
    _map_board_refuse 'The native task store is unavailable.'; return $?
  fi
  # _sq can upgrade an old store. The sheet is a read, so only use it after
  # checking the schema through a read-only connection.
  version="$("$SQLITE_BIN" -batch -readonly "$db" 'SELECT schema_version FROM meta;' 2>/dev/null)" || version=""
  if [ "$version" != 3 ]; then
    _map_board_refuse 'The native task store needs an update.'; return $?
  fi
  row="$(_sq "$(_map_board_task_sql)" "$wish")" || row=""
  if [ -z "$row" ]; then _map_board_refuse 'That task is unavailable.'; return $?; fi
  assignee="$(printf '%s' "$row" | "$JQ_BIN" -er '.assignee | select(type == "string")')" || return 64
  identity_split "$assignee"
  if [ "$ID_TEAM" != "$TEAM" ] || ! known_role_name "$ID_ROLE"; then
    _map_board_refuse 'That task is not assigned in this team.'; return $?
  fi
  assignee_role="$ID_ROLE"
  if ! printf '%s' "$row" | "$JQ_BIN" -e '
    .title | type == "string" and length <= 4000
      and (test("[\\p{Cc}\\p{Cf}\\p{Cs}\\p{Zl}\\p{Zp}]") | not)
  ' >/dev/null; then
    _map_board_refuse 'The task title cannot be shown in the sheet.'; return $?
  fi
  row_status="$(printf '%s' "$row" | "$JQ_BIN" -r .status)"
  case "$action:$row_status" in
    reassign:open | reassign:in_progress | reassign:blocked)
      role="$(printf '%s' "$wish" | "$JQ_BIN" -r .role)"
      if ! known_role_name "$role" || human_name_is "$role" ||
          [ "$(team_identity "$TEAM" "$role")" = "$(identity_norm "$assignee")" ] ||
          [ -L "$STATE_DIR/agents" ] || [ -L "$STATE_DIR/agents/$role.json" ] ||
          [ ! -f "$STATE_DIR/agents/$role.json" ]; then
        _map_board_refuse 'Choose a different agent on record in this team.'; return $?
      fi
      target="$("$JQ_BIN" -ce --arg role "$role" --arg identity "$(team_identity "$TEAM" "$role")" '
        select(.role == $role) | {role, identity:$identity,
          created_at:(.created_at | strings | select(test("^[0-9T:Z-]{20}$")) // null)}
      ' <"$STATE_DIR/agents/$role.json" 2>/dev/null)" || {
        _map_board_refuse 'The destination agent record is unavailable.'; return $?;
      }
      ;;
    reopen:closed)
      if ! printf '%s' "$row" | "$JQ_BIN" -e '.rounds < .rounds_max' >/dev/null; then
        _map_board_refuse 'This task has reached its round limit.'; return $?
      fi
      ;;
    close:open | close:in_progress | close:blocked)
      flags="$(printf '%s' "$row" | "$JQ_BIN" -r '
        if .independent_review != 0 or .security != 0 then "review"
        elif .open_questions != 0 then "question" else "clear" end
      ')"
      case "$flags" in
        review) _map_board_refuse 'This task requires review and cannot be closed from the Map.'; return $? ;;
        question) _map_board_refuse 'This task has a question waiting for an answer.'; return $? ;;
      esac
      approvals="$(_map_board_pending_approvals "$assignee_role")" || {
        _map_board_refuse 'Pending approvals could not be read.'; return $?;
      }
      if [ "$approvals" != '[]' ]; then
        _map_board_refuse 'The assignee has a pending approval.'; return $?
      fi
      ;;
    *) _map_board_refuse 'This task state does not allow that action.'; return $? ;;
  esac
  printf '%s\n%s\n' "$wish" "$row" |
    "$JQ_BIN" -cs --arg action "$action" --arg team "$TEAM" --arg actor "${WOLFMUX_HUMAN:-human}" \
      --argjson target "$target" --argjson approvals "$approvals" '
      .[0] as $wish | .[1] as $task |
      ($task.status | gsub("_"; " ")) as $status |
      {
        state: {task: $task, target: $target, pending_approvals: $approvals, actor: $actor},
        text: (
          (if $action == "reassign" then
            "Reassign \($task.id) in \($team) from \($task.assignee) to \($target.identity). The status stays \($status)."
          elif $action == "reopen" then
            "Reopen \($task.id) in \($team) for \($task.assignee). It moves to In progress and uses one round."
          else
            "Close \($task.id) in \($team) for \($task.assignee). Checks will not run."
          end) + "\n\nTask title from the store:\n" + $task.title +
          (if $wish.reason then "\n\nYour reason:\n" + $wish.reason else "" end)
        ),
        typed: ([$task.title] + (if $wish.reason then [$wish.reason] else [] end)),
        alone: false
      }
    '
}

_map_board_task_do() {
  local action="$1" wish="$2" state="$3" request="$4" params result rc=0 receipt mid actor
  actor="$(printf '%s' "$state" | "$JQ_BIN" -er '.actor | select(type == "string" and length > 0)')" || return 1
  params="$(printf '%s\n%s\n' "$wish" "$state" |
    "$JQ_BIN" -cs --arg action "$action" --arg now "$(now_iso)" --arg actor "$actor" --arg request "$request" '
      .[0] as $wish | .[1] as $state |
      {action:$action, now:$now, actor:$actor, request:$request, task:$wish.task, state:$state.task,
        destination:$state.target.identity,
        reason:(if $action == "close" then "Closed by the human from the Map, checks not run. " + $wish.reason
          else $wish.reason end),
        subject:(if $action == "reassign" then "Task reassigned" elif $action == "reopen" then "Task reopened"
          else "Task closed by the human from the Map" end)}
    ')" || return 1
  # The same state is compared inside BEGIN IMMEDIATE. A regular teamctl
  # writer can update the SQLite store even while the Map holds the team lock.
  # Task and mail events roll back together if any insert fails.
  result="$(_s3 "
    CREATE TEMP TABLE current AS SELECT ($(_map_board_task_sql)) AS task_state FROM p;
    CREATE TEMP TABLE r AS SELECT CASE
      WHEN task_state IS NULL OR EXISTS (
        SELECT key,type,atom FROM json_each(task_state)
        EXCEPT SELECT key,type,atom FROM json_each(j,'\$.state')
      ) THEN 64 ELSE 0 END AS c FROM p,current;
    CREATE TEMP TABLE recipients AS
      SELECT j->>'\$.state.assignee' AS name FROM p
      UNION SELECT j->>'destination' FROM p WHERE j->>'action'='reassign';
    UPDATE task SET
      assignee=CASE WHEN j->>'action'='reassign' THEN j->>'destination' ELSE assignee END,
      status=CASE j->>'action' WHEN 'reopen' THEN 'in_progress' WHEN 'close' THEN 'closed' ELSE status END,
      rounds=rounds+(j->>'action'='reopen'),
      close_reason=CASE j->>'action' WHEN 'reopen' THEN '' WHEN 'close' THEN j->>'reason' ELSE close_reason END,
      accepted_by=CASE WHEN j->>'action'='reassign' THEN accepted_by ELSE '' END,
      accepted_at=CASE WHEN j->>'action'='reassign' THEN accepted_at ELSE '' END,
      accept_override=CASE WHEN j->>'action'='reassign' THEN accept_override ELSE '' END,
      failed=CASE WHEN j->>'action'='reassign' THEN failed ELSE 0 END,
      notes=CASE WHEN notes='' THEN '' ELSE notes||char(10) END||(j->>'actor')||' '||(j->>'now')||': '||
        CASE j->>'action' WHEN 'reassign' THEN 'Reassigned from '||(j->>'\$.state.assignee')||' to '||(j->>'destination')||'.'
          WHEN 'reopen' THEN 'Reopened from the Map: '||(j->>'reason') ELSE j->>'reason' END,
      updated_at=j->>'now'
    FROM p WHERE task.id=CAST(substr(j->>'task',2) AS INTEGER) AND (SELECT c FROM r)=0;
    INSERT INTO event(at,actor,kind,ref,detail)
      SELECT j->>'now',j->>'actor','task_'||(j->>'action'),j->>'task',
        json_object('via','map','request',j->>'request','from',j->>'\$.state.assignee',
          'to',j->>'destination','round',task.rounds)
      FROM p JOIN task ON task.id=CAST(substr(j->>'task',2) AS INTEGER) WHERE (SELECT c FROM r)=0;
    CREATE TEMP TABLE before_mail AS SELECT COALESCE(MAX(id),0) AS id FROM msg;
    INSERT INTO msg(sender,recipient,subject,body,status,created_at,updated_at,task_id)
      SELECT j->>'actor',name,(j->>'subject')||': '||title,
        CASE WHEN j->>'reason' IS NOT NULL THEN j->>'reason'
          ELSE 'Reassigned from '||(j->>'\$.state.assignee')||' to '||(j->>'destination')||'.' END,
        'open',j->>'now',j->>'now',task.id FROM p,recipients
        JOIN task ON task.id=CAST(substr(j->>'task',2) AS INTEGER)
      WHERE (SELECT c FROM r)=0 AND name<>j->>'actor'
      ORDER BY name=j->>'destination', name;
    INSERT INTO event(at,actor,kind,ref,detail)
      SELECT created_at,sender,'msg_create','m'||id,'' FROM msg WHERE id>(SELECT id FROM before_mail) ORDER BY id;
    SELECT CASE j->>'action'
      WHEN 'reassign' THEN status=j->>'\$.state.status' AND assignee=j->>'destination'
      WHEN 'reopen' THEN status='in_progress' AND rounds=1+CAST(j->>'\$.state.rounds' AS INTEGER)
      WHEN 'close' THEN status='closed' AND accepted_by='' AND close_reason=j->>'reason'
      END AS verified
      FROM p JOIN task ON task.id=CAST(substr(j->>'task',2) AS INTEGER) WHERE (SELECT c FROM r)=0;
    SELECT 'm'||id FROM msg WHERE id>(SELECT id FROM before_mail) ORDER BY id;
  " "$params")" || rc=$?
  case "$rc" in
    64) printf '%s\n' 'The task changed. Look at it again.' >&2; return 64 ;;
    0) ;;
    *) printf '%s\n' 'The task change could not be made.' >&2; return 1 ;;
  esac
  receipt="${result%%$'\n'*}"
  if [ "$receipt" != 1 ]; then
    printf '%s\n' 'The task change was recorded, but its new state could not be confirmed.'
    return 3
  fi
  if [ "$result" != "$receipt" ]; then
    while IFS= read -r mid; do
      (mail_announce create "$(store_item_json "$mid")" "$actor") >/dev/null 2>&1 || true
    done <<<"${result#*$'\n'}"
  fi
  case "$action" in
    reassign) printf '%s\n' 'Task reassigned.' ;;
    reopen) printf '%s\n' 'Task reopened.' ;;
    close) printf '%s\n' 'Task closed. Checks were not run.' ;;
  esac
}

map_act_task_reassign_ask() { _map_board_task_ask reassign "$1"; }
map_act_task_reopen_ask() { _map_board_task_ask reopen "$1"; }
map_act_task_close_ask() { _map_board_task_ask close "$1"; }
map_act_task_reassign_do() { _map_board_task_do reassign "$@"; }
map_act_task_reopen_do() { _map_board_task_do reopen "$@"; }
map_act_task_close_do() { _map_board_task_do close "$@"; }
