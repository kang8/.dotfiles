#!/usr/bin/env node

import { spawn } from 'node:child_process';
import { homedir } from 'node:os';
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

async function main() {
  const data = JSON.parse(await text(process.stdin));
  const { hook_event_name, tool_name } = data;
  let notification;
  if (hook_event_name === 'Stop') {
    nameHerdrTab(data.session_id);
    notification = {
      title: data.cwd?.split('/').pop() || 'Unknown Project',
      body: data.last_assistant_message?.slice(0, 200) || 'Done',
      group: 'Codex',
    };
  } else if (
    hook_event_name === 'PreToolUse' &&
    ['request_user_input', 'request_user_input_async'].includes(tool_name)
  ) {
    notification = {
      title: 'Codex',
      body: 'Codex 有问题等你回答，请查看终端。',
      group: 'Codex · Action Needed',
      level: 'critical',
      volume: '5',
      sound: 'alarm',
      call: '1',
      isArchive: '1',
    };
  } else {
    return;
  }

  await fetch('https://api.day.app/push', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json; charset=utf-8' },
    body: JSON.stringify({
      device_key: process.env.BARK_KEY,
      icon: 'https://openai.com/favicon.ico',
      ...notification,
    }),
    signal: AbortSignal.timeout(8000),
  });
}

// A failed notification must never interrupt a question or a completed turn.
main().catch(() => {});
