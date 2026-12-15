// Bark push notifications for Pi, modeled after claude-hook-handler.mjs.
// Sends a normal chime when a run settles, and a critical alert when Pi blocks
// on a user-facing UI prompt (confirm/select/input/editor/custom).

import type {
  ExtensionAPI,
  ExtensionContext,
} from '@earendil-works/pi-coding-agent';
import { execFileSync } from 'node:child_process';
import path from 'node:path';

const BARK_ENDPOINT = 'https://api.day.app/push';
const BARK_ICON =
  'https://raw.githubusercontent.com/earendil-works/pi/main/apps/p2/public/icons/icon-512.png';
const BARK_TIMEOUT_MS = 8000;

// Bark relays through APNs, which rejects payloads over 4 KB. One CJK
// character costs three UTF-8 bytes, so budget in bytes, not characters.
function truncateBytes(text: string, maxBytes: number): string {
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

function summarize(text: string, maxBytes = 3000): string {
  if (!text) {
    return '';
  }

  const cleaned = text
    .replace(/```[\s\S]*?```/g, '[code]')
    .replace(/[─━—]{3,}/g, '')
    .replace(/^[ \t]*[-*=_]{3,}[ \t]*$/gm, '')
    .replace(/^[ \t]*[#>]+[ \t]*/gm, '')
    .replace(/[*_`]/g, '')
    .replace(/[ \t]+$/gm, '')
    .replace(/\n{2,}/g, '\n')
    .trim();

  return truncateBytes(cleaned, maxBytes);
}

// Extract plain text from the latest assistant message in the current branch.
function lastAssistantText(ctx: ExtensionContext): string {
  try {
    const branch = ctx.sessionManager.getBranch();
    for (let i = branch.length - 1; i >= 0; i--) {
      const entry = branch[i];
      if (entry.type !== 'message') continue;
      const msg = entry.message as { role?: string; content?: unknown; };
      if (msg?.role !== 'assistant') continue;
      const { content } = msg;
      if (typeof content === 'string') {
        if (content.trim()) return content;
        continue;
      }
      if (Array.isArray(content)) {
        const text = content
          .filter((b): b is { type: string; text: string; } =>
            b?.type === 'text' && typeof b?.text === 'string'
          )
          .map((b) => b.text)
          .join('\n')
          .trim();
        if (text) return text;
      }
    }
  } catch {
    // Best-effort; fall back to "Done".
  }
  return '';
}

// Read the multiplexer pane title (Rex or herdr), mirroring claude-hook-handler.mjs.
function paneTitle(): string {
  const run = (cmd: string, args: string[]) =>
    JSON.parse(
      execFileSync(cmd, args, {
        timeout: 1500,
        encoding: 'utf8',
        stdio: ['ignore', 'pipe', 'ignore'],
      }),
    );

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
  } catch {
    // Ignore multiplexer lookup errors.
  }

  title = (title || '').replace(/^[^\p{L}\p{N}]+/u, '').trim();
  return /^pi(\b|$)/i.test(title) ? '' : title;
}

interface BarkPayload {
  title: string;
  subtitle?: string;
  body: string;
  group: string;
  sound?: string;
  level?: string;
  volume?: string;
  call?: string;
  isArchive?: string;
}

async function pushBark(payload: BarkPayload): Promise<void> {
  const deviceKey = process.env.BARK_KEY;
  if (!deviceKey) return;

  try {
    await fetch(BARK_ENDPOINT, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json; charset=utf-8',
      },
      body: JSON.stringify({
        device_key: deviceKey,
        icon: BARK_ICON,
        ...payload,
      }),
      signal: AbortSignal.timeout(BARK_TIMEOUT_MS),
    });
  } catch {
    // Bark push is best-effort; never disrupt the Pi session.
  }
}

export default function (pi: ExtensionAPI) {
  let lastNotifiedLeafId = '';

  const buildHeader = (ctx: ExtensionContext, extraSubtitle?: string) => {
    const projectName = path.basename(ctx.cwd || '') || 'Unknown Project';
    const sessionTitle = ctx.sessionManager.getSessionName?.()?.trim() || '';
    const title = paneTitle() || sessionTitle;
    const subtitle = [projectName, extraSubtitle].filter(Boolean).join(' · ');
    return {
      title: title || projectName,
      subtitle: title ? subtitle : extraSubtitle,
    };
  };

  pi.on('agent_settled', async (event, ctx) => {
    // Only notify interactive TUI sessions; skip print/json/rpc runs and Escape aborts.
    if (ctx.mode !== 'tui' || event.aborted) return;

    const leafId = ctx.sessionManager.getLeafId?.() || '';
    if (leafId && leafId === lastNotifiedLeafId) return;
    lastNotifiedLeafId = leafId;

    const body = summarize(lastAssistantText(ctx)) || 'Done';
    const { title, subtitle } = buildHeader(ctx);

    await pushBark({
      title,
      subtitle,
      body,
      group: 'Pi',
      sound: 'chime',
      isArchive: '1',
    });
  });

  pi.on('ui_prompt_start', async (event, ctx) => {
    if (ctx.mode !== 'tui') return;

    const kindLabel: Record<string, string> = {
      confirm: 'Confirm',
      select: 'Select',
      input: 'Input',
      editor: 'Editor',
      custom: 'Action Needed',
    };
    const promptKind = kindLabel[event.kind] || 'Action Needed';
    const body = summarize(event.title || '') || 'Awaiting your input';
    const { title, subtitle } = buildHeader(ctx, promptKind);

    await pushBark({
      title,
      subtitle,
      body,
      group: 'Pi · Action Needed',
      level: 'critical',
      volume: '5',
      sound: 'alarm',
      call: '1',
      isArchive: '1',
    });
  });
}
