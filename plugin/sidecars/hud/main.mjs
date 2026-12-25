import { createServer } from 'node:http';
import { randomBytes } from 'node:crypto';
import { execFile, spawn } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = dirname(fileURLToPath(import.meta.url));
const BRIDGE_TOKEN = randomBytes(18).toString('hex');

const STATIC_FILES = {
  '/styles.css': ['styles.css', 'text/css; charset=utf-8'],
  '/app.js': ['app.js', 'application/javascript; charset=utf-8'],
};

const FOCUS_TTL_MS = 4000;
let latestConversations = [];
let activeConversationId = '';
let pendingFocusConvId = null;
let pendingFocusAtMs = 0;
let pendingFocusSeq = 0;
let hudChild = null;
let shuttingDown = false;

// Cache projectId / convId -> human-readable workspace folder name from read-only summaries db
const projectMapCache = new Map(); // convId -> projectName
const projectIdNameCache = new Map(); // projectId -> projectName
let lastDbSyncMs = 0;

function readAsset(name) {
  return readFileSync(join(__dirname, name), 'utf8');
}

function parseWorkspaceName(wsJson, projectId) {
  if (wsJson) {
    try {
      const arr = JSON.parse(wsJson);
      if (Array.isArray(arr) && arr.length > 0 && typeof arr[0] === 'string') {
        const raw = arr[0].replace(/\/+$/, '');
        const seg = raw.split('/').pop() || '';
        const decoded = decodeURIComponent(seg);
        if (decoded) return decoded;
      }
    } catch {}
  }
  if (projectId === 'default-cli-project') return 'CLI';
  return '';
}

function refreshProjectNamesReadOnly() {
  const now = Date.now();
  if (now - lastDbSyncMs < 8000) return;
  lastDbSyncMs = now;

  const dbPath = join(homedir(), '.gemini', 'antigravity', 'conversation_summaries.db');
  if (!existsSync(dbPath)) return;

  const sql =
    "SELECT conversation_id, project_id, workspace_uris FROM conversation_summaries WHERE parent_conversation_id = '' ORDER BY last_modified_time DESC LIMIT 80;";
  execFile(
    'sqlite3',
    ['-readonly', '-json', dbPath, sql],
    { timeout: 1500, maxBuffer: 1024 * 1024 },
    (err, stdout) => {
      if (err || !stdout) return;
      try {
        const rows = JSON.parse(stdout);
        if (!Array.isArray(rows)) return;
        for (const row of rows) {
          const cid = String(row.conversation_id || '');
          const pid = String(row.project_id || '');
          const name = parseWorkspaceName(row.workspace_uris, pid);
          if (cid && name) projectMapCache.set(cid, name);
          if (pid && name) projectIdNameCache.set(pid, name);
        }
      } catch {}
    }
  );
}

function cleanFallbackTitle(summary) {
  const clean = String(summary || '')
    .replace(/\s+/g, ' ')
    .trim();
  if (!clean) return '新对话';
  return clean.length > 38 ? `${clean.slice(0, 37)}…` : clean;
}

async function pollOfficialConversationService() {
  refreshProjectNamesReadOnly();

  const lsAddr = process.env.ANTIGRAVITY_LS_ADDRESS || '';
  const csrf = process.env.ANTIGRAVITY_CSRF_TOKEN || '';
  if (!lsAddr || !csrf) return;

  try {
    const res = await fetch(
      `http://${lsAddr}/product.v1.ConversationService/ListConversations`,
      {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'Connect-Protocol-Version': '1',
          'x-antigravity-csrf-token': csrf,
        },
        body: JSON.stringify({
          pageSize: 40,
          parentConversationId: '',
          includeArchived: false,
        }),
        signal: AbortSignal.timeout(1800),
      }
    );
    if (!res.ok) return;
    const data = await res.json();
    const list = Array.isArray(data?.conversations) ? data.conversations : [];

    latestConversations = list
      .filter((c) => c && c.id && !c?.metadata?.parentConversationId)
      .map((c) => {
        const id = String(c.id);
        const projectId = String(c?.metadata?.projectId || '');
        const customTitle = String(c?.annotations?.title || '').trim();
        const title = customTitle || cleanFallbackTitle(c?.state?.summary);
        const projectName =
          projectMapCache.get(id) ||
          projectIdNameCache.get(projectId) ||
          (projectId === 'default-cli-project' ? 'CLI' : 'Workspace');
        const runState = String(c?.state?.runState || 'RUN_STATE_IDLE');
        const createTimeMs = Date.parse(c?.metadata?.createTime || '') || Date.now();
        const updateTimeMs = Date.parse(c?.state?.updateTime || '') || Date.now();

        return {
          id,
          title,
          projectName,
          projectId,
          runState,
          createTimeMs,
          updateTimeMs,
          isCurrentInSidecar: Boolean(activeConversationId && activeConversationId === id),
        };
      });
  } catch {
    // Transient LS reconnect; HUD automatically retains last state or uses read-only DB fallback
  }
}

function buildBridgePayload() {
  if (pendingFocusConvId && Date.now() - pendingFocusAtMs > FOCUS_TTL_MS) {
    pendingFocusConvId = null;
    pendingFocusAtMs = 0;
  }
  return {
    generatedAtMs: Date.now(),
    activeConversationId: activeConversationId || null,
    pendingFocus: pendingFocusConvId
      ? { seq: pendingFocusSeq, conversationId: pendingFocusConvId }
      : null,
    conversations: latestConversations,
  };
}

function spawnNativeHud(bridgePort, launchDemo = false) {
  if (shuttingDown) return;
  const appBinary = join(
    __dirname,
    'bin',
    'AgyStatusMarkHUD.app',
    'Contents',
    'MacOS',
    'AgyStatusMarkHUD'
  );
  const flatBinary = join(__dirname, 'bin', 'AgyStatusMarkHUD');
  const executable = existsSync(appBinary)
    ? appBinary
    : existsSync(flatBinary)
      ? flatBinary
      : null;

  if (!executable) {
    console.error('[agy-status-mark] Native HUD binary not found at:', appBinary);
    return;
  }

  const args = ['--bridge-port', String(bridgePort), '--bridge-token', BRIDGE_TOKEN];
  if (launchDemo) args.push('--demo');

  hudChild = spawn(executable, args, {
    stdio: 'ignore',
    detached: false,
  });

  hudChild.on('exit', () => {
    hudChild = null;
    if (!shuttingDown) {
      setTimeout(() => spawnNativeHud(bridgePort, false), 2000);
    }
  });
}

function cleanupAndExit() {
  if (shuttingDown) return;
  shuttingDown = true;
  if (hudChild) {
    try {
      hudChild.kill('SIGTERM');
    } catch {}
    hudChild = null;
  }
  process.exit(0);
}

process.on('SIGTERM', cleanupAndExit);
process.on('SIGINT', cleanupAndExit);
process.on('exit', () => {
  if (hudChild) {
    try {
      hudChild.kill('SIGTERM');
    } catch {}
  }
});

async function startLocalBridgeServer() {
  const bridge = createServer((req, res) => {
    const token = req.headers['x-bridge-token'];
    if (token !== BRIDGE_TOKEN) {
      res.writeHead(403, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ error: 'Forbidden' }));
      return;
    }

    const url = new URL(req.url || '/', 'http://127.0.0.1');
    if (req.method === 'GET' && url.pathname === '/api/state') {
      res.writeHead(200, { 'Content-Type': 'application/json; charset=utf-8' });
      res.end(JSON.stringify(buildBridgePayload()));
      return;
    }

    if (req.method === 'POST' && url.pathname === '/api/focus') {
      const convId = String(url.searchParams.get('conversationId') || '').trim();
      if (convId) {
        pendingFocusConvId = convId;
        pendingFocusAtMs = Date.now();
        pendingFocusSeq += 1;
      }
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ ok: true, seq: pendingFocusSeq }));
      return;
    }

    res.writeHead(404);
    res.end();
  });

  await new Promise((resolve) => bridge.listen(0, '127.0.0.1', resolve));
  const addr = bridge.address();
  return typeof addr === 'object' && addr ? addr.port : 0;
}

async function main() {
  const launchDemo = process.argv.includes('--demo');
  const bridgePort = await startLocalBridgeServer();

  await pollOfficialConversationService();
  setInterval(pollOfficialConversationService, 1000);

  spawnNativeHud(bridgePort, launchDemo);

  const hasSidecarEnv = Boolean(
    process.env.ANTIGRAVITY_SIDECAR_WEB_PORT &&
      process.env.ANTIGRAVITY_LS_ADDRESS &&
      process.env.ANTIGRAVITY_CSRF_TOKEN
  );

  if (hasSidecarEnv) {
    const { SidecarApp, Response } = await import('sidecar_sdk');
    const app = new SidecarApp();
    if (app.config?.conversationId) {
      activeConversationId = app.config.conversationId;
    }

    app.page('/', () => readAsset('index.html'));
    for (const [route, [file, contentType]] of Object.entries(STATIC_FILES)) {
      app.api(route, () => new Response(readAsset(file), { contentType }), 'GET');
    }

    app.api(
      '/api/panel-state',
      (data) => {
        if (data?.activeConversationId) {
          activeConversationId = String(data.activeConversationId);
        }
        return buildBridgePayload();
      },
      'GET'
    );

    app.api(
      '/api/ack-focus',
      (data) => {
        const ackSeq = Number(data?.seq || 0);
        if (ackSeq >= pendingFocusSeq) {
          pendingFocusConvId = null;
        }
        return { ok: true };
      },
      'GET'
    );

    app.api(
      '/api/trigger-demo',
      () => {
        const appBin = join(
          __dirname,
          'bin',
          'AgyStatusMarkHUD.app',
          'Contents',
          'MacOS',
          'AgyStatusMarkHUD'
        );
        if (hudChild && existsSync(appBin)) {
          execFile(appBin, ['--trigger-demo'], { timeout: 1500 }, () => {});
        } else {
          spawnNativeHud(bridgePort, true);
        }
        return { ok: true };
      },
      'GET'
    );

    await app.run();
  }
}

main().catch((err) => {
  console.error('[agy-status-mark] sidecar error:', err);
  process.exit(1);
});
