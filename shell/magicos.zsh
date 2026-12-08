# magicos shell hook — logs every command (time, tty, dir, git branch) to a local SQLite DB,
# so the magicos launcher can find terminal tabs by the commands that ran (or run) in them.
#
# Installed by scripts/install-hook.sh (sourced from ~/.zshrc). Data never leaves this Mac.
# Commands starting with a space are not logged (like HIST_IGNORE_SPACE).

[[ -o interactive ]] || return 0
(( $+commands[sqlite3] )) || return 0
zmodload zsh/datetime 2>/dev/null

typeset -g _magicos_db="$HOME/Library/Application Support/magicos/shell.db"
typeset -g _magicos_started=""
typeset -g _magicos_cmd=""

# SQL string literal: 'it''s'
_magicos_q() { local sq="'"; print -rn -- "'${1//$sq/$sq$sq}'" }

_magicos_sql() {
  /usr/bin/sqlite3 -cmd ".timeout 2000" "$_magicos_db" "$1" >/dev/null 2>&1
}

_magicos_init() {
  mkdir -p "${_magicos_db:h}"
  _magicos_sql "
    PRAGMA journal_mode=WAL;
    CREATE TABLE IF NOT EXISTS commands(
      id INTEGER PRIMARY KEY, tty TEXT NOT NULL, pid INTEGER, started REAL NOT NULL, finished REAL,
      exit INTEGER, cwd TEXT, branch TEXT, cmd TEXT, UNIQUE(tty, started));
    CREATE INDEX IF NOT EXISTS commands_tty ON commands(tty, pid, started);
    CREATE TABLE IF NOT EXISTS shells(
      tty TEXT PRIMARY KEY, pid INTEGER, cwd TEXT, branch TEXT, updated REAL);"
}

_magicos_branch() { git symbolic-ref --short -q HEAD 2>/dev/null || git rev-parse --short HEAD 2>/dev/null }

# Before a command runs. Writes happen in a background job so the prompt never waits.
_magicos_preexec() {
  _magicos_cmd="$1"
  _magicos_started="$EPOCHREALTIME"
  # Not logged: commands starting with a space (private), and exit/logout (the shell ends, the row would stay "running").
  [[ "$1" == " "* || "$1" == exit || "$1" == logout ]] && { _magicos_cmd=""; return }
  local tty="$TTY" pid=$$ started="$_magicos_started" cmd="$1"
  {
    local b="$(_magicos_branch)"
    # Insert-or-ignore: precmd may have written the complete row first (background jobs race).
    _magicos_sql "INSERT INTO commands(tty,pid,started,cwd,branch,cmd)
      VALUES($(_magicos_q $tty),$pid,$started,$(_magicos_q $PWD),$(_magicos_q $b),$(_magicos_q $cmd))
      ON CONFLICT(tty,started) DO NOTHING;"
  } &!
}

# After a command finished (and at every prompt): exit code, duration, current dir of this tab.
_magicos_precmd() {
  local exit=$? tty="$TTY" pid=$$ now="$EPOCHREALTIME" started="$_magicos_started" cmd="$_magicos_cmd"
  _magicos_started=""; _magicos_cmd=""
  {
    local b="$(_magicos_branch)" sql=""
    if [[ -n "$started" && -n "$cmd" ]]; then
      sql="INSERT INTO commands(tty,pid,started,finished,exit,cwd,branch,cmd)
        VALUES($(_magicos_q $tty),$pid,$started,$now,$exit,$(_magicos_q $PWD),$(_magicos_q $b),$(_magicos_q $cmd))
        ON CONFLICT(tty,started) DO UPDATE SET finished=excluded.finished, exit=excluded.exit;"
    fi
    _magicos_sql "$sql
      INSERT INTO shells(tty,pid,cwd,branch,updated)
        VALUES($(_magicos_q $tty),$pid,$(_magicos_q $PWD),$(_magicos_q $b),$now)
        ON CONFLICT(tty) DO UPDATE SET pid=excluded.pid, cwd=excluded.cwd, branch=excluded.branch, updated=excluded.updated;"
  } &!
}

[[ -f "$_magicos_db" ]] || _magicos_init
autoload -Uz add-zsh-hook
add-zsh-hook preexec _magicos_preexec
add-zsh-hook precmd _magicos_precmd
