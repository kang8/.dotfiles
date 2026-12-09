"""Hint the links of a Rex pane and open the one picked by its letters.

init.lua checks the pane has links, then runs this in a layer laid over it:
    python3 -I link-hints.py --check BLOCK_ID
    python3 -I link-hints.py BLOCK_ID
The layer redraws the pane from its vt format, colors kept, and writes a
letter label in front of each link, pushing the rest of the line right. The vt format keeps OSC 8, so a
hyperlink's URL is recoverable; plain URLs are matched in the text.
"""

import json
import os
import re
import select
import subprocess
import sys
import termios
import tty
import unicodedata

# The server starts the layer without the login PATH or LANG.
os.environ['PATH'] = '/opt/homebrew/bin:' + os.environ.get('PATH', '')
os.environ.setdefault('LANG', 'en_US.UTF-8')

ESCAPE = re.compile(
    r'\x1b\[([0-?]*)[ -/]*([@-~])'                          # CSI
    r'|\x1b\]8;[^;\x07\x1b]*;([^\x07\x1b]*)(?:\x07|\x1b\\)'  # OSC 8
    r'|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)'                    # other OSC
    r'|\x1b.'
)
SGR = re.compile(r'\x1b\[([0-?]*)m')
# Mirrors kitty/links.py: stops at CJK punctuation and fullwidth forms.
URL = re.compile(
    r'(?:file|ftps?|git|https?|mailto|sftp|ssh)'
    r'://[^\s\x00-\x20\x7f-\x9f"\'<>()\[\]`|　-〿＀-･]+'
)
TRAILING = '.,;:!?\'"'
# Claude Code pads its OSC 8 URIs with U+D7BF U+FFFD, which `open` chokes on.
URI = re.compile(r'[!-~]+')
# Home row first, then the top and bottom rows.
ALPHABET = 'fjdkslaghrueiwovmcn'
HINT_STYLE = '\x1b[0;1;38;2;255;255;255;48;2;210;15;57m'
TYPED_STYLE = '\x1b[0;1;38;2;30;30;46;48;2;249;226;175m'


def width(ch):
    if unicodedata.combining(ch) or unicodedata.category(ch) in ('Mn', 'Me', 'Cf'):
        return 0
    return 2 if unicodedata.east_asian_width(ch) in ('W', 'F') else 1


def scan(row, line):
    """Return [(row, col, offset, url)] for the links that start on this line.

    offset is the index in line where a label can be inserted before the link.
    """
    links, text, cols, offsets, spans = [], [], [], [], []
    col, pos, osc_start = 0, 0, None

    def add_text(start, end):
        nonlocal col
        for i in range(start, end):
            text.append(line[i])
            cols.append(col)
            offsets.append(i)
            col += width(line[i])

    for m in ESCAPE.finditer(line):
        add_text(pos, m.start())
        pos = m.end()
        if m.group(2) == 'C':  # cursor forward, which vt uses for runs of spaces
            n = int(m.group(1) or 1)
            text.extend(' ' * n)
            cols.extend(range(col, col + n))
            offsets.extend([m.start()] * n)
            col += n
        elif m.group(3) is not None:
            if osc_start is not None:
                spans.append((osc_start, col))
                osc_start = None
            url = URI.match(m.group(3))
            if url:
                links.append((row, col, m.start(), url.group()))
                osc_start = col
    add_text(pos, len(line))
    if osc_start is not None:
        spans.append((osc_start, col))

    # Plain URLs, skipping text inside an OSC 8 hyperlink.
    for m in URL.finditer(''.join(text)):
        start = cols[m.start()]
        if not any(a <= start < b for a, b in spans):
            links.append((row, start, offsets[m.start()], m.group().rstrip(TRAILING)))
    return links


def labels(n):
    """Prefix-free labels: one letter each while they suffice, else two."""
    if n <= len(ALPHABET):
        return list(ALPHABET[:n])
    return [a + b for a in ALPHABET for b in ALPHABET][:n]


def carried_style(hidden):
    """Return the SGR still in effect after the given text."""
    style = []
    for m in SGR.finditer('\n'.join(hidden)):
        if m.group(1) in ('', '0'):
            style = []
        else:
            style.append(m.group())
    return ''.join(style)


def draw(out, hidden, lines, hints, typed):
    # The layer can be shorter than the pane; show its bottom rows.
    top = max(0, len(lines) - os.get_terminal_size().lines)
    inserts = {}
    for label, places in hints.items():
        if label.startswith(typed):
            for row, offset in places:
                inserts.setdefault(row, []).append((offset, label))
    above = carried_style(hidden)
    buf = ['\x1b[0m\x1b[2J\x1b[H', carried_style([above] + lines[:top])]
    for row in range(top, len(lines)):
        line = lines[row]
        # Splice from the right so earlier offsets stay valid.
        for offset, label in sorted(inserts.get(row, []), reverse=True):
            # Restore the pane's style after the label.
            style = carried_style([above] + lines[:row] + [line[:offset]])
            line = (f'{line[:offset]}{TYPED_STYLE}{typed}{HINT_STYLE}{label[len(typed):]}'
                    f'\x1b[0m{style}{line[offset:]}')
        buf.append(f'\x1b[{row - top + 1};1H{line}')
    buf.append('\x1b[0m')
    out.write(''.join(buf))
    out.flush()


def pick(hidden, lines, links):
    # Same URL, same label; the bottom-most link gets the first letter.
    order = []
    for _, _, _, url in sorted(links, reverse=True):
        if url not in order:
            order.append(url)
    label_of = dict(zip(order, labels(len(order))))
    hints, url_of = {}, {}
    for row, _, offset, url in links:
        hints.setdefault(label_of[url], []).append((row, offset))
        url_of[label_of[url]] = url

    out, fd = sys.stdout, sys.stdin.fileno()
    saved = termios.tcgetattr(fd)
    typed, size = '', None
    out.write('\x1b[?25l\x1b[?7l')  # hide the cursor; cut long lines instead of wrapping
    try:
        tty.setraw(fd)
        while True:
            # The layer starts at 80x24 and is resized after; redraw on each size change.
            if os.get_terminal_size() != size:
                size = os.get_terminal_size()
                draw(out, hidden, lines, hints, typed)
            if not select.select([fd], [], [], 0.05)[0]:
                continue
            key = os.read(fd, 64).decode(errors='ignore')
            if key in ('\x1b', '\x03', 'q'):
                return None
            if key in ('\x7f', '\x08'):
                typed = typed[:-1]
            elif len(key) == 1 and key in ALPHABET:
                typed += key
                if typed in url_of:
                    return url_of[typed]
                if not any(label.startswith(typed) for label in hints):
                    typed = ''
            draw(out, hidden, lines, hints, typed)
    finally:
        termios.tcsetattr(fd, termios.TCSADRAIN, saved)
        out.write('\x1b[0m\x1b[?7h\x1b[?25h')
        out.flush()


def read_screen(block):
    """Return the scrollback lines, the pane's visible lines, and their links."""
    size = subprocess.run(['rex', 'block', 'call', '-b', block, 'size'],
                          check=True, capture_output=True, text=True).stdout
    rows = json.loads(size)['rows']
    content = subprocess.run(['rex', 'capture', '-b', block, '--format=vt'],
                             check=True, capture_output=True, text=True).stdout
    lines = content.replace('\r', '').removesuffix('\n').split('\n')
    hidden, lines = lines[:-rows], lines[-rows:]
    links = [link for row, line in enumerate(lines) for link in scan(row, line)]
    return hidden, lines, links


def main(block):
    hidden, lines, links = read_screen(block)
    if links:
        url = pick(hidden, lines, links)
        if url:
            # `rex open` needs Remote Control turned on in Rex.app; macOS open does not.
            subprocess.run(['/usr/bin/open', url])


if __name__ == '__main__':
    if sys.argv[1] == '--check':
        # init.lua opens the layer only when this exits 0.
        sys.exit(0 if read_screen(sys.argv[2])[2] else 1)
    main(sys.argv[1])
