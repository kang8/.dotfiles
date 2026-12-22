#!/usr/bin/env node

import { spawn } from 'node:child_process';
import { open } from 'node:fs/promises';
import { homedir } from 'node:os';
import { basename, join } from 'node:path';
import { text } from 'stream/consumers';

function nameHerdrTab(sessionId) {
  if (process.env.HERDR_ENV !== '1') return;
  if (typeof sessionId !== 'string' || !sessionId) return;

  try {
    const hook = `${homedir()}/.claude/hooks/herdr-tab-namer.py`;
    const worker = spawn(
      'python3',
      ['-I', hook, '--codex-session', sessionId],
      {
        detached: true,
        stdio: 'ignore',
      },
    );
    worker.on('error', () => {});
    worker.unref();
  } catch {
    // Keep Bark independent of the optional tab update.
  }
}

// The shared app server can inherit another pane's HERDR_PANE_ID.
async function sessionTitle(sessionId) {
  if (typeof sessionId !== 'string' || !sessionId) return '';
  const home = process.env.CODEX_HOME || join(homedir(), '.codex');
  try {
    const index = await open(join(home, 'session_index.jsonl'));
    let title = '';
    for await (const line of index.readLines()) {
      try {
        const row = JSON.parse(line);
        if (row?.id === sessionId && typeof row.thread_name === 'string') {
          // Renames append a new row, including when a title is cleared.
          title = row.thread_name.replace(/\s+/g, ' ').trim();
        }
      } catch {
        // A partial row can appear while Codex is appending to the index.
      }
    }
    return title;
  } catch {
    return '';
  }
}

function summarize(value) {
  if (typeof value !== 'string') return '';
  return value
    .replace(/(`{3,}|~{3,})[\s\S]*?(?:\1|$)/g, '[code]')
    .replace(/[─━—]{3,}/g, '')
    .replace(/^[ \t]*[-*=_]{3,}[ \t]*$/gm, '')
    .replace(/^[ \t]*[#>]+[ \t]*/gm, '')
    .replace(/(?<!\S)(_{1,2})([^_\n]+)\1(?=\s|$|[，。！？,!?])/g, '$2')
    .replace(/[*`]/g, '')
    .split(/\r?\n/)
    .map((line) => line.trimEnd())
    .filter(Boolean)
    .join('\n')
    .trim();
}

function describeQuestions(questions) {
  const headers = [];
  const blocks = [];
  for (const q of Array.isArray(questions) ? questions : []) {
    const prompt = summarize(q?.question ?? q?.title);
    if (!prompt) continue;
    if (typeof q.header === 'string' && q.header.trim()) {
      headers.push(q.header.trim());
    }
    const lines = [prompt];
    if (Array.isArray(q.options)) {
      for (const option of q.options) {
        const label = typeof option === 'string' ? option : option?.label;
        if (typeof label === 'string' && label.trim()) {
          lines.push(`${lines.length}. ${label.trim()}`);
        }
      }
    }
    blocks.push(lines.join('\n'));
  }
  return {
    subtitle: headers.join(' / ') || 'Question',
    body: blocks.join('\n\n') || 'Codex 有问题等你回答，请查看终端。',
  };
}

// Bark's Go JSON encoder turns each of these characters into six ASCII bytes.
function jsonBytes(value) {
  const json = JSON.stringify(value).replace(/[<>&\u2028\u2029]/g, '\\u0000');
  return Buffer.byteLength(json);
}

const graphemes = new Intl.Segmenter();

function fit(value, budget) {
  let cut = 0;
  for (const { index, segment } of graphemes.segment(value)) {
    budget -= jsonBytes(segment) - 2; // The enclosing quotes are already counted.
    if (budget < 0) return value.slice(0, cut) + '…';
    if (budget >= 3) cut = index + segment.length; // Leave room for the ellipsis.
  }
  return value;
}

async function main() {
  const data = JSON.parse(await text(process.stdin));
  const { hook_event_name, tool_name, cwd } = data;
  let notification;
  if (hook_event_name === 'Stop') {
    nameHerdrTab(data.session_id);
    notification = {
      body: summarize(data.last_assistant_message) || 'Done',
      group: 'Codex',
      sound: 'chime',
    };
  } else if (
    hook_event_name === 'PreToolUse' &&
    ['request_user_input', 'request_user_input_async'].includes(tool_name)
  ) {
    notification = {
      ...describeQuestions(data.tool_input?.questions),
      group: 'Codex · Action Needed',
      level: 'critical',
      volume: '5',
      sound: 'alarm',
      call: '1',
    };
  } else {
    return;
  }

  const project = basename(typeof cwd === 'string' ? cwd : '') ||
    'Unknown Project';
  const session = await sessionTitle(data.session_id);
  const { body, subtitle, ...settings } = notification;
  const sub = session
    ? [project, subtitle].filter(Boolean).join(' · ')
    : subtitle;
  const payload = {
    icon: 'https://openai.com/favicon.ico',
    ...settings,
    isArchive: '1',
    title: fit(session || project, 256),
    subtitle: sub ? fit(sub, 384) : undefined,
    body: '',
  };
  // Bark drops device_key and adds APNs metadata before delivery.
  payload.body = fit(body, 4096 - 128 - jsonBytes(payload));

  await fetch('https://api.day.app/push', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json; charset=utf-8' },
    body: JSON.stringify({ device_key: process.env.BARK_KEY, ...payload }),
    signal: AbortSignal.timeout(8000),
  });
}

// A failed notification must never interrupt a question or a completed turn.
main().catch(() => {});
