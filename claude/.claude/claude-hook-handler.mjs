#!/usr/bin/env node

import { execFileSync } from 'child_process';
import fs from 'fs';
import path from 'path';
import { text } from 'stream/consumers';
import { fileURLToPath } from 'url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);

function debug(data) {
  if (process.env.CLAUDE_DEBUG === '0') {
    return;
  }

  try {
    fs.appendFileSync(
      path.join(__dirname, 'debug.log'),
      JSON.stringify(data) + '\n',
    );
  } catch (err) {
    // If writing fails, handle silently.
  }
}

// Bark relays through APNs, which rejects payloads over 4 KB. One CJK
// character costs three UTF-8 bytes, so budget in bytes, not characters.
function truncateBytes(text, maxBytes) {
  const buf = Buffer.from(text);
  if (buf.length <= maxBytes) {
    return text;
  }

  // Back off to a character boundary: UTF-8 continuation bytes start with 10.
  let end = maxBytes - 3;
  while (end > 0 && (buf[end] & 0xc0) === 0x80) {
    end--;
  }

  return buf.subarray(0, end).toString().trimEnd() + '…';
}

// Notification bodies are plain text: drop the decorations that only make
// sense in a terminal. The watch truncates what it shows, but the full text
// still reaches the Bark app, so keep as much of it as the payload allows.
function summarize(text, maxBytes = 3000) {
  if (!text) {
    return '';
  }

  const cleaned = text
    .replace(/```[\s\S]*?```/g, '[code]') // fenced blocks -> placeholder
    .replace(/[─━—]{3,}/g, '') // ★ Insight rules
    .replace(/^[ \t]*[-*=_]{3,}[ \t]*$/gm, '') // markdown horizontal rules
    .replace(/^[ \t]*[#>]+[ \t]*/gm, '') // headings / blockquote markers
    .replace(/[*_`]/g, '') // inline emphasis + code ticks
    .replace(/[ \t]+$/gm, '')
    .replace(/\n{2,}/g, '\n')
    .trim();

  return truncateBytes(cleaned, maxBytes);
}

// The Notification payload only says "Claude needs your permission"; the
// pending call it waits on is the first unanswered tool_use in the transcript.
function findPendingToolUse(transcriptPath) {
  if (!transcriptPath) {
    return null;
  }

  let tail;
  try {
    const fd = fs.openSync(transcriptPath, 'r');
    const size = fs.fstatSync(fd).size;
    const length = Math.min(size, 1024 * 1024);
    const buf = Buffer.alloc(length);
    fs.readSync(fd, buf, 0, length, size - length);
    fs.closeSync(fd);
    tail = buf.toString();
  } catch {
    return null;
  }

  const uses = new Map();
  const answered = new Set();
  for (const line of tail.split('\n')) {
    let entry;
    try {
      entry = JSON.parse(line);
    } catch {
      continue; // the first line is usually cut mid-record
    }
    const content = entry.message?.content;
    if (!Array.isArray(content)) {
      continue;
    }
    for (const block of content) {
      if (block.type === 'tool_use') {
        uses.set(block.id, block);
      } else if (block.type === 'tool_result') {
        answered.add(block.tool_use_id);
      }
    }
  }

  for (const [id, block] of uses) {
    if (!answered.has(id)) {
      return block;
    }
  }
  return null;
}

// Turn the pending call into a subtitle and body a phone screen can act on.
function describeToolUse(toolUse, cwd) {
  const { name, input = {} } = toolUse;
  const relative = (file) =>
    cwd && file?.startsWith(cwd + '/') ? file.slice(cwd.length + 1) : file;

  switch (name) {
    case 'AskUserQuestion':
      return {
        subtitle: input.questions?.map((q) => q.header).join(' / ') ||
          'Question',
        body: (input.questions || [])
          .map((q) =>
            [
              summarize(q.question),
              ...(q.options || []).map((o, i) => `${i + 1}. ${o.label}`),
            ].join('\n')
          )
          .join('\n\n'),
      };
    case 'ExitPlanMode':
      return { subtitle: 'Plan approval', body: summarize(input.plan) };
    case 'Bash':
      return {
        subtitle: 'Bash',
        body: [input.description, `$ ${input.command}`]
          .filter(Boolean)
          .join('\n'),
      };
    case 'Edit':
    case 'MultiEdit':
    case 'Write':
    case 'Read':
    case 'NotebookEdit':
      return {
        subtitle: name,
        body: relative(input.file_path || input.notebook_path),
      };
    case 'WebFetch':
      return { subtitle: name, body: input.url };
    case 'WebSearch':
      return { subtitle: name, body: input.query };
    case 'Agent':
    case 'Task':
      return { subtitle: name, body: input.description || input.prompt };
    case 'Skill':
      return {
        subtitle: name,
        body: [input.skill, input.args].filter(Boolean).join(' '),
      };
    default:
      return { subtitle: name, body: JSON.stringify(input, null, 1) };
  }
}

async function describeNotification(message, transcriptPath, cwd) {
  const fallback = {
    body: message?.replace('Claude needs your permission to use ', '') ||
      'Awaiting your input',
  };

  let toolUse = findPendingToolUse(transcriptPath);
  if (!toolUse && transcriptPath) {
    // The transcript write may trail the notification; read once more.
    await new Promise((resolve) => setTimeout(resolve, 500));
    toolUse = findPendingToolUse(transcriptPath);
  }
  if (!toolUse) {
    return fallback;
  }

  const { subtitle, body } = describeToolUse(toolUse, cwd);
  // Keep messages other than the generic one, e.g. sandbox network requests.
  const extra = message && message !== 'Claude needs your permission'
    ? message + '\n'
    : '';
  return {
    subtitle,
    body: truncateBytes(extra + (body || fallback.body), 3000),
  };
}

// The pane title Claude Code sets (e.g. "✳ Bark 通知信息内容"), read from
// whichever multiplexer hosts this session; empty when neither answers.
function paneTitle() {
  const run = (cmd, args) =>
    JSON.parse(execFileSync(cmd, args, {
      timeout: 1500,
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'ignore'],
    }));

  let title = '';
  try {
    if (process.env.REX_BLOCK) {
      title =
        run('rex', ['block', 'call', '-b', process.env.REX_BLOCK, 'title'])
          .title;
    } else if (process.env.HERDR_PANE_ID) {
      title = run(process.env.HERDR_BIN_PATH || 'herdr', [
        'pane',
        'get',
        process.env.HERDR_PANE_ID,
      ]).result.pane.terminal_title_stripped;
    }
  } catch (err) {
    debug({ paneTitleError: String(err) });
  }

  // Drop the spinner/status glyph and Claude Code's default title.
  title = (title || '').replace(/^[^\p{L}\p{N}]+/u, '').trim();
  return /^claude( code)?$/i.test(title) ? '' : title;
}

async function main() {
  const stdinData = await text(process.stdin);
  const hookData = JSON.parse(stdinData);

  debug(hookData);

  const {
    cwd,
    hook_event_name,
    message,
    last_assistant_message,
    transcript_path,
  } = hookData;

  const projectName = cwd?.split('/').pop() || 'Unknown Project';

  // Two classes of push: one blocks on an answer, the other just reports.
  // Only the blocking one is a critical alert, which rings through silent mode
  // and Do Not Disturb. Bark reads `volume` as a string on a 0-10 scale.
  const events = {
    'Notification': {
      ...(hook_event_name === 'Notification'
        ? await describeNotification(message, transcript_path, cwd)
        : {}),
      group: 'Claude Code · Action Needed',
      level: 'critical',
      volume: '5',
      sound: 'alarm',
      call: '1',
      isArchive: '1',
    },
    // Stop carries no `message`; the reply text lives in last_assistant_message.
    // Archive it so a reply the watch truncates is still readable in the app.
    'Stop': {
      body: summarize(last_assistant_message) || 'Done',
      group: 'Claude Code',
      sound: 'chime',
      isArchive: '1',
    },
  };

  const event = events[hook_event_name];
  if (!event) {
    return;
  }

  // Pane title leads; the project name moves into the subtitle.
  const title = paneTitle();
  const subtitle = [projectName, event.subtitle].filter(Boolean).join(' · ');

  try {
    await fetch('https://api.day.app/push', {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json; charset=utf-8',
      },
      body: JSON.stringify({
        device_key: process.env.BARK_KEY,
        icon: 'https://wpforms.com/wp-content/uploads/2024/08/claude-logo.png',
        ...event,
        title: title || projectName,
        subtitle: title ? subtitle : event.subtitle,
      }),
      signal: AbortSignal.timeout(8000),
    });
  } catch (err) {
    // Bark push is best-effort; never let a network failure crash the hook.
    debug({ pushError: String(err) });
  }
}

// Catch-all so an unexpected error never produces an uncaught rejection.
main().catch((err) => debug({ mainError: String(err) }));
