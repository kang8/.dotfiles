import os
import re

from kittens.tui.handler import result_handler
from kitty.clipboard import get_clipboard_string

SESSIONS = os.path.expanduser('~/.claude/sessions')


def main(args):
    pass


def is_agent(process):
    cmdline = process.get('cmdline')
    if cmdline and os.path.basename(cmdline[0]) == 'codex':
        return True
    # Claude Code registers its PID for each running session.
    return os.path.isfile(f'{SESSIONS}/{process["pid"]}.json')


def quote_lines(lines):
    # A partial table selection can start with a synthetic empty Markdown header.
    if (len(lines) < 2
            or not re.fullmatch(r'\s*(\|\s*){2,}', lines[0])
            or not re.fullmatch(r'\s*\|(\s*:?-+:?\s*\|)+\s*', lines[1])):
        return lines

    result = []
    for i, line in enumerate(lines[2:], 2):
        row = re.fullmatch(r'\s*\| ?(.*?) ?\|\s*', line)
        if not row:
            return result + lines[i:]
        if row[1].strip(' |\t'):
            result.append(row[1])
    return result


@result_handler(no_ui=True)
def handle_result(args, result, target_window_id, boss):
    window = boss.window_id_map.get(target_window_id)
    if window is None or not window.screen.in_bracketed_paste_mode:
        return

    if not any(map(is_agent, window.child.foreground_processes)):
        return

    lines = quote_lines(get_clipboard_string().splitlines())
    if lines:
        window.paste_with_actions(''.join(f'> {line}\n' for line in lines) + '\n')
