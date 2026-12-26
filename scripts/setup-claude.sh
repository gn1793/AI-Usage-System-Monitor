#!/usr/bin/env bash
# Explicit opt-in. Never execute the user's statusLine command during setup.
set -euo pipefail
exec python3 -I - "$@" <<'PY'
import argparse
import json
import os
from pathlib import Path
import stat
import tempfile

parser = argparse.ArgumentParser(prog='setup-claude.sh', allow_abbrev=False)
parser.add_argument('--remove', action='store_true', help='restore the previous statusLine')
remove = parser.parse_args().remove
directory = Path(os.environ.get('CLAUDE_CONFIG_DIR') or '~/.claude').expanduser()
path = directory / 'settings.json'
app = '"$HOME/Applications/AIUsageSystemMonitor.app/Contents/MacOS/AIUsageSystemMonitor"'
start = f'if [ -x {app} ]; then {app} --claude-statusline'
silent = {'type': 'command', 'command': start + '; fi'}
# Group the whole previous command, including multi-line pipelines and comments.
prefix = start + ' --passthrough; else /bin/cat; fi | (\n'
suffix = '\n)'


def version():
    if directory.is_symlink():
        raise SystemExit('Refusing to change a symlinked Claude configuration directory.')
    try:
        info = path.lstat()
    except FileNotFoundError:
        return None
    if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
        raise SystemExit('Refusing to change a link or non-regular Claude settings.json.')
    return info.st_dev, info.st_ino, info.st_ctime_ns


def unique_object(pairs):
    result = dict(pairs)
    if len(pairs) != len(result):
        raise ValueError
    return result


def update(settings):
    if 'statusLine' not in settings:
        if remove:
            return False
        settings['statusLine'] = silent
        return True
    line = settings['statusLine']
    if line == silent:
        if not remove:
            return False
        del settings['statusLine']
        return True
    if not isinstance(line, dict) or line.get('type') != 'command':
        raise SystemExit('Unsupported statusLine type. No changes made.')
    command = line.get('command')
    if not isinstance(command, str) or not command.strip():
        raise SystemExit('Invalid statusLine command. No changes made.')
    wrapped = command.startswith(prefix) and command.endswith(suffix)
    if not wrapped and '--claude-statusline' in command:
        raise SystemExit('Modified monitor command detected. No changes made.')
    if remove:
        if not wrapped:
            return False
        line['command'] = command[len(prefix):-len(suffix)]
    else:
        if wrapped:
            return False
        line['command'] = prefix + command + suffix
    return True


before = version()
try:
    settings = json.loads(path.read_bytes(), object_pairs_hook=unique_object) if before else {}
    if not isinstance(settings, dict):
        raise ValueError
    if not update(settings):
        print('Claude Code statusLine is already configured as requested.')
        raise SystemExit(0)
    data = json.dumps(settings, ensure_ascii=False, allow_nan=False, indent=2).encode() + b'\n'
except ValueError:
    raise SystemExit('Invalid or ambiguous Claude settings.json. No changes made.')

directory.mkdir(mode=0o700, parents=True, exist_ok=True)
temp = tempfile.NamedTemporaryFile(dir=directory, delete=False)
try:
    with temp:
        temp.write(data)
    if version() != before:
        raise SystemExit('Claude settings changed during setup. Please retry.')
    os.replace(temp.name, path)
finally:
    Path(temp.name).unlink(missing_ok=True)
print('Claude Code statusLine integration ' + ('removed.' if remove else 'enabled.'))
PY
