import {
  existsSync,
  mkdirSync,
  readFileSync,
  unlinkSync,
  writeFileSync,
} from 'node:fs';
import {
  basename,
  dirname,
  join,
  relative,
  sep,
} from 'node:path';

import { scenarioReportDir } from '../reporting/paths';
import { formatResourceLog, useEvidencePath } from './test-log';

export type RunKind = 'create' | 'delete';
export type RunStatus = 'PASS' | 'FAIL' | 'BLOCK';
export type ResourceAction = 'CREATED' | 'DELETED' | 'SKIPPED' | 'LEFTOVER';

/*
 * Create는 spec 하나가 TC 하나이므로 실행 폴더명으로 묶어야
 * 최종 FAIL·BLOCK 요약 아래에 TC가 한 번씩만 표시됩니다.
 */
export function contrabassCreateSummaryTitle(
  file: string,
): string | undefined {
  const normalized = file.replaceAll('\\', '/');
  if (!normalized.includes('/product/contrabass/create/')) {
    return undefined;
  }

  return basename(dirname(file));
}

export type DetectedItem = {
  name: string;
  id?: string;
  included: boolean;
};

export type ResourceRecord = {
  action: ResourceAction;
  type: string;
  name: string;
  id?: string;
  tcId: string;
  at: string;
};

type ArtifactRecord = {
  type: string;
  path: string;
};

type ActiveTest = {
  id: string;
  title: string;
  kind: RunKind;
  resources: ResourceRecord[];
  artifacts: ArtifactRecord[];
};

type SessionFile = {
  suiteDir: string;
  logFile: string;
  startedAt: number;
  scope: string;
};

const SECRET_KEY = /password|passwd|token|secret|authorization|cookie|bearer|accessToken|bf_at/i;

const CREATED_BY_ENV_KEY: Record<string, string> = {
  PW_KEYPAIR_NAME: 'keypair',
  PW_IMPORTED_KEYPAIR_NAME: 'keypair',
  PW_FLAVOR_NAME: 'flavor',
  PW_MIG_FLAVOR_NAME: 'flavor',
  PW_RESIZE_FLAVOR_NAME: 'flavor',
  PW_NONSTOP_FLAVOR_NAME: 'flavor',
  PW_DHCP_NETWORK_NAME: 'segment',
  PW_STATIC_NETWORK_NAME: 'segment',
  PW_DHCP_SUBNET_NAME: 'subnet',
  PW_STATIC_SUBNET_NAME: 'subnet',
  PW_SG_NAME: 'security_group',
  PW_ROUTER_NAME: 'router',
  PW_STATIC_PORT_NAME: 'port',
  PW_ADDITIONAL_PORT_NAME: 'port',
  PW_VOLUME_TYPE_NAME: 'volume_type',
  PW_QA_VOLUME_TYPE_NAME: 'volume_type',
  PW_VOLUME_GROUP_TYPE_NAME: 'volume_group_type',
  PW_VOLUME_GROUP_NAME: 'volume_group',
};

let session: SessionFile | undefined;
let activeTest: ActiveTest | undefined;
let stepDepth = 0;
let lastLineBlank = true;
const stepDetails: string[] = [];

const WIDE_CHAR = /[\u1100-\u115F\u2329\u232A\u2E80-\uA4CF\uAC00-\uD7A3\uF900-\uFAFF\uFE10-\uFE19\uFE30-\uFE6F\uFF00-\uFF60\uFFE0-\uFFE6]/;

function displayWidth(text: string): number {
  let width = 0;
  for (const char of text) {
    width += WIDE_CHAR.test(char) ? 2 : 1;
  }
  return width;
}

function useColor(): boolean {
  return Boolean(
    process.stdout.isTTY
    && !process.env.NO_COLOR
    && process.env.TERM !== 'dumb',
  );
}

function paint(
  text: string,
  code: number,
): string {
  if (!useColor()) return text;
  return `\x1b[${code}m${text}\x1b[0m`;
}

export function stripAnsi(text: string): string {
  return text.replace(/\x1b\[[0-9;]*m/g, '');
}

function clock(date = new Date()): string {
  const hour = String(date.getHours()).padStart(2, '0');
  const minute = String(date.getMinutes()).padStart(2, '0');
  const second = String(date.getSeconds()).padStart(2, '0');
  return `${hour}:${minute}:${second}`;
}

export function formatDuration(ms: number): string {
  const seconds = Math.max(0, ms) / 1000;
  if (seconds < 60) return `${seconds.toFixed(1)}s`;
  const minutes = Math.floor(seconds / 60);
  const rest = Math.round(seconds - minutes * 60);
  return `${minutes}m ${String(rest).padStart(2, '0')}s`;
}

function oneLine(text: string): string {
  return text
    .split(/\r?\n/)
    .map(line => line.trim())
    .find(Boolean)
    ?? '원인을 확인하지 못했습니다';
}

export function maskSecrets(text: string): string {
  let masked = text
    .replace(/(Bearer\s+)\S+/gi, '$1***')
    .replace(
      /((?:password|passwd|token|secret|authorization|cookie|accessToken|BF_AT)["']?\s*[:=]\s*["']?)[^"',\s}&]+/gi,
      '$1***',
    );
  for (const key of ['PASSWORD', 'VM_TEST_PW', 'BF_EMAIL_CODE']) {
    const value = process.env[key];
    if (value && value.length >= 4) {
      masked = masked.split(value).join('***');
    }
  }
  return masked;
}

function maskPayload(value: unknown): unknown {
  if (Array.isArray(value)) return value.map(maskPayload);
  if (value && typeof value === 'object') {
    return Object.fromEntries(
      Object.entries(value as Record<string, unknown>).map(([key, item]) => [
        key,
        SECRET_KEY.test(key) ? '***' : maskPayload(item),
      ]),
    );
  }
  return value;
}

function writeLine(line: string): void {
  const text = maskSecrets(line);
  if (text === '') {
    if (lastLineBlank) return;
    lastLineBlank = true;
  } else {
    lastLineBlank = false;
  }
  process.stdout.write(`${text}\n`);
}

function blankLine(): void {
  writeLine('');
}

function withLock(
  directory: string,
  body: () => void,
): void {
  const lock = `${directory}/resources.lock`;
  for (let attempt = 0; attempt < 50; attempt += 1) {
    try {
      writeFileSync(lock, String(process.pid), { flag: 'wx' });
      try {
        body();
      } finally {
        unlinkSync(lock);
      }
      return;
    } catch (error) {
      const code = (error as NodeJS.ErrnoException).code;
      if (code !== 'EEXIST') throw error;
      Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 20);
    }
  }
  body();
}

function resourcesPath(): string | undefined {
  return session ? `${session.suiteDir}/resources.json` : undefined;
}

function readResources(): ResourceRecord[] {
  const file = resourcesPath();
  if (!file) return [];
  try {
    const parsed = JSON.parse(readFileSync(file, 'utf8')) as { resources?: ResourceRecord[] };
    return parsed.resources ?? [];
  } catch {
    return [];
  }
}

function appendResource(record: ResourceRecord): void {
  const file = resourcesPath();
  if (!file || !session) return;
  withLock(session.suiteDir, () => {
    const resources = readResources();
    resources.push(record);
    writeFileSync(file, `${JSON.stringify({ resources }, null, 2)}\n`, 'utf8');
  });
}

function suiteRelative(filePath: string): string {
  if (!session) return filePath;
  const rel = relative(session.suiteDir, filePath);
  if (!rel || rel.startsWith('..')) return filePath;
  return rel.split(sep).join('/');
}

useEvidencePath((filePath) => {
  const relativePath = suiteRelative(filePath);
  if (!relativePath || relativePath === filePath) return undefined;
  return relativePath;
});

export function isRunLogActive(): boolean {
  return Boolean(session && activeTest);
}

export function hasRunSession(): boolean {
  return Boolean(session);
}

function attachSession(scope: string): boolean {
  if (session?.scope === scope) return true;
  return false;
}

export function openRunSession(next: SessionFile): void {
  session = next;
  activeTest = undefined;
}

export function bindRunSession(
  scope: string,
  sessionFile: string,
): boolean {
  if (attachSession(scope) && session) return true;
  try {
    const parsed = JSON.parse(readFileSync(sessionFile, 'utf8')) as SessionFile;
    if (parsed.scope !== scope) return false;
    session = parsed;
    return true;
  } catch {
    return false;
  }
}

export function testStart(
  id: string,
  title: string,
  kind: RunKind,
): void {
  if (!session) return;
  activeTest = {
    id,
    title,
    kind,
    resources: [],
    artifacts: [],
  };
}

function formatStepLine(
  position: string,
  desc: string,
  ok: boolean,
  elapsedMs: number,
): string {
  const label = `[STEP ${position}] ${desc}`;
  const dots = Math.max(2, 42 - displayWidth(label));
  const mark = ok ? '✅' : '❌';
  return `${clock()}  ${label} ${'.'.repeat(dots)} ${mark} ${formatDuration(elapsedMs)}`;
}

export async function step<T>(
  index: number,
  total: number,
  desc: string,
  fn: () => Promise<T>,
): Promise<T> {
  if (!activeTest) return fn();
  const started = Date.now();
  const position = total > 0 ? `${index}/${total}` : String(index);
  stepDepth += 1;
  const detailStart = stepDetails.length;
  let errorMessage: string | undefined;
  try {
    return await fn();
  } catch (error) {
    errorMessage = maskSecrets(oneLine(error instanceof Error ? error.message : String(error))).slice(0, 180);
    throw error;
  } finally {
    stepDepth -= 1;
    const details = stepDetails.splice(detailStart);
    writeLine(formatStepLine(position, desc, errorMessage === undefined, Date.now() - started));
    for (const line of details) writeLine(line);
    if (errorMessage) writeLine(`             └ ${errorMessage}`);
  }
}

export function detail(fields: Record<string, string | number | undefined>): void {
  if (!activeTest || stepDepth === 0) return;
  const pairs = Object.entries(fields)
    .filter((entry): entry is [string, string | number] => entry[1] !== undefined && entry[1] !== '')
    .map(([key, value]) => `${key}=${maskSecrets(String(value))}`);
  for (const pair of pairs) {
    stepDetails.push(`             └ ${pair}`);
  }
}

/** 대기 중 상태 변화를 STEP 종료까지 미루지 않고 공통 형식으로 출력한다. */
export function progress(message: string, lines: readonly string[] = []): void {
  writeLine(`${clock()}  [진행] ${oneLine(message)}`);
  for (const line of lines.flatMap(value => value.split(/\r?\n/)).map(value => value.trim()).filter(Boolean)) {
    writeLine(`             └ ${line}`);
  }
}

export function detected(
  filter: string,
  items: DetectedItem[],
): void {
  if (!activeTest) return;
  blankLine();
  const found = items.length;
  const targets = items.filter(item => item.included);
  const excluded = found - targets.length;
  writeLine(`🔍 탐지 ${maskSecrets(filter)} → ${found}건 발견 / 대상 ${targets.length}건 / 제외 ${excluded}건`);
  for (const item of items) {
    const mark = item.included ? '대상' : '제외';
    const id = item.id ? `  (${shortId(item.id)})` : '';
    writeLine(`   - ${mark}  ${item.name}${id}`);
  }
}

export function resource(
  action: ResourceAction,
  type: string,
  name: string,
  id?: string,
): void {
  if (!activeTest || !name) return;
  const record: ResourceRecord = {
    action,
    type,
    name: maskSecrets(name),
    id: id ? maskSecrets(id) : undefined,
    tcId: activeTest.id,
    at: new Date().toISOString(),
  };
  activeTest.resources.push(record);
  appendResource(record);
}

export function createdResource(
  envKey: string,
  name: string,
  id?: string,
): void {
  const type = CREATED_BY_ENV_KEY[envKey];
  if (!type) return;
  resource('CREATED', type, name, id);
}

export function deletedResource(
  envKey: string,
  name: string,
  id?: string,
): void {
  const type = CREATED_BY_ENV_KEY[envKey];
  if (!type) return;
  resource('DELETED', type, name, id);
}

/** UI 삭제에 실패해 ids.env 에 이름이 남은 자원 */
export function failedDeleteResource(
  envKey: string | undefined,
  name: string,
): void {
  if (!name) return;
  if (envKey) {
    const type = CREATED_BY_ENV_KEY[envKey];
    if (type) {
      resource('LEFTOVER', type, name);
      return;
    }
  }
  resource('LEFTOVER', 'delete_failed', name);
}

export function artifact(
  type: string,
  filePath: string,
): boolean {
  if (!activeTest) return false;
  activeTest.artifacts.push({ type, path: filePath });
  if (type === 'screenshot' && filePath.includes('-failure')) {
    writeLine(`             └ screenshot  ${suiteRelative(filePath)}`);
  }
  return true;
}

export function debug(message: string): void {
  if (process.env.LOG_LEVEL !== 'debug' || !activeTest) return;
  writeLine(`             └ ${maskSecrets(oneLine(message)).slice(0, 240)}`);
}

export function debugApi(
  method: string,
  url: string,
  status: number,
  payload: unknown,
): void {
  if (process.env.LOG_LEVEL !== 'debug' || !activeTest) return;
  let path = url;
  try {
    path = new URL(url).pathname;
  } catch {
    path = url.split('?')[0] ?? url;
  }
  const body = JSON.stringify(maskPayload(payload) ?? {});
  debug(`${method} ${path} status=${status} body=${body.slice(0, 180)}`);
}

export function warn(message: string): void {
  writeLine(paint(`⚠ ${maskSecrets(oneLine(message))}`, 33));
}

function shortId(id: string): string {
  if (id.length <= 12) return id;
  return `${id.slice(0, 4)}…${id.slice(-3)}`;
}

export function testEnd(
  _status: RunStatus,
  _durationMs: number,
): void {
  if (!activeTest) return;
  const current = activeTest;
  for (const line of formatResourceLog(current.resources)) {
    writeLine(line);
  }
  activeTest = undefined;
}

const contrabassSuitePattern = /\/product\/contrabass\/(create|delete)\/(\d+_[^/]+)\//;

export type ContrabassRunLogSuite = {
  scope: string;
  kind: RunKind;
  suiteDir: string;
};

export function contrabassRunLogSuite(file: string): ContrabassRunLogSuite | undefined {
  const normalized = file.replaceAll('\\', '/');
  const match = normalized.match(contrabassSuitePattern);
  if (!match) return undefined;
  const kind = match[1] === 'delete' ? 'delete' : 'create';
  return {
    scope: `/product/contrabass/${kind}/${match[2]}/`,
    kind,
    suiteDir: scenarioReportDir(file),
  };
}

export function prepareContrabassRunSession(file: string): void {
  const target = contrabassRunLogSuite(file);
  if (!target) return;

  const { suiteDir, scope } = target;
  const resourcesFile = join(suiteDir, 'resources.json');
  const sessionFile = join(suiteDir, 'run-session.json');

  mkdirSync(suiteDir, { recursive: true });
  withLock(suiteDir, () => {
    // 재시도나 새 워커가 같은 실행 폴더를 사용해도 기존 기록을 보존합니다.
    if (!existsSync(resourcesFile)) {
      writeFileSync(resourcesFile, `${JSON.stringify({ resources: [] }, null, 2)}\n`, 'utf8');
    }
    if (!existsSync(sessionFile)) {
      const next: SessionFile = {
        suiteDir,
        logFile: join(suiteDir, `run-${basename(suiteDir)}.log`),
        startedAt: Date.now(),
        scope,
      };
      writeFileSync(sessionFile, `${JSON.stringify(next, null, 2)}\n`, 'utf8');
    }
  });
}
