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
  const stdinData = await text(process.stdin);
  const hookData = JSON.parse(stdinData);

  nameHerdrTab(hookData.session_id);

  const { cwd, last_assistant_message } = hookData;

  const projectName = cwd?.split('/').pop() || 'Unknown Project';
  const body = last_assistant_message
    ? last_assistant_message.slice(0, 200)
    : 'Done';

  await fetch('https://api.day.app/push', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json; charset=utf-8' },
    body: JSON.stringify({
      device_key: process.env.BARK_KEY,
      title: projectName,
      body,
      group: 'Codex',
      icon: 'https://openai.com/favicon.ico',
    }),
  });
}

main();
