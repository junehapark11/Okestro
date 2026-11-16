import {
  appendFileSync,
  createWriteStream,
  readFileSync,
} from 'node:fs';
import {
  mkdir,
  writeFile,
} from 'node:fs/promises';
import {
  resolve,
} from 'node:path';
import { stdout } from 'node:process';

export type LogContext = {
  logDir: string;
  scenario: string;
};

function stripAnsi(
  text: string,
) {
  return text.replace(
    /\x1b\[[0-9;]*m/g,
    '',
  );
}

export function violaScenarioFromTestFile(
  testFile: string,
) {
  const normalized = testFile.replaceAll(
    '\\',
    '/',
  );

  if (normalized.includes('/product/viola/viola-common/delete/')) {
    return '리소스 삭제';
  }

  const match = normalized.match(
    /\/product\/viola\/([^/]+)\//,
  );

  return match?.[1];
}

function contrabassLogDirFromPath(
  pathLike: string,
): string | undefined {
  const normalized = pathLike.replaceAll(
    '\\',
    '/',
  );
  const withSuite = normalized.match(
    /(?:^|\/)product\/contrabass\/(create|delete)\/([^/?#]+)/,
  );

  if (withSuite) {
    const [, flow, suite] = withSuite;
    return `log/contrabass/${flow}/${suite}`;
  }

  const flowOnly = normalized.match(
    /(?:^|\/)product\/contrabass\/(create|delete)\/?$/,
  );

  if (flowOnly) {
    return `log/contrabass/${flowOnly[1]}`;
  }

  return undefined;
}

function contrabassSpecLabelFromFile(
  testFile: string,
) {
  const content = readFileSync(testFile, 'utf8');
  const titleMatch = content.match(
    /const\s+TC_TITLE\s*=\s*(['"`])([^'"`]+)\1/,
  );

  return titleMatch?.[2]
    ?? testFile.replaceAll('\\', '/').split('/').pop()?.replace('.spec.ts', '')
    ?? 'contrabass';
}

function contrabassScenarioNameFromLogDir(
  logDir: string,
): string | undefined {
  return logDir.replaceAll('\\', '/').match(
    /\/contrabass\/(?:create|delete)\/([^/]+)$/,
  )?.[1];
}

function contrabassLogScenarioName(
  logDir: string,
  testFile: string,
): string {
  return contrabassScenarioNameFromLogDir(logDir)
    ?? contrabassSpecLabelFromFile(testFile);
}

export function contrabassLogContextFromTestFile(
  testFile: string,
): LogContext | undefined {
  const normalized = testFile.replaceAll(
    '\\',
    '/',
  );
  const flowMatch = normalized.match(
    /\/product\/contrabass\/(create|delete)\//,
  );

  if (!flowMatch) {
    return undefined;
  }

  const logDir = contrabassLogDirFromPath(normalized)
    ?? `log/contrabass/${flowMatch[1]}`;

  return {
    logDir,
    scenario: contrabassLogScenarioName(
      logDir,
      testFile,
    ),
  };
}

type LogHandle = {
  external: boolean;
  filePath: string;
  restore?: () => void;
};

let fallbackLogPath: string | undefined;
let directRunSuiteLogDir: string | undefined;
let directRunSuiteLogHandle: LogHandle | undefined;

function inferredLogTarget(
  logDir: string,
  scenario: string,
) {
  const normalized = logDir.replaceAll(
    '\\',
    '/',
  );

  if (normalized.includes('/viola/')) {
    if (scenario === '리소스 삭제') {
      return 'product/viola/viola-common/delete/delete.spec.ts';
    }

    if (scenario === '전체 시나리오') {
      return 'product/viola';
    }

    return `product/viola/${scenario}`;
  }

  if (normalized.includes('/contrabass/')) {
    const flow = normalized.includes('/delete')
      ? 'delete'
      : 'create';
    const suiteMatch = normalized.match(
      /\/contrabass\/(?:create|delete)\/([^/]+)$/,
    );
    const suiteFromLogDir = suiteMatch?.[1];

    if (scenario === '전체 생성' || scenario === '전체 삭제') {
      return `product/contrabass/${flow}`;
    }

    if (suiteFromLogDir) {
      return `product/contrabass/${flow}/${suiteFromLogDir}`;
    }

    if (!scenario.includes('|') && !/INT[-_ ]?CON/i.test(scenario)) {
      return `product/contrabass/${flow}/${scenario}`;
    }
  }

  return '';
}

/*
 * 터미널에만 찍힌 사전 확인 같은 줄을 로그 파일에 남깁니다.
 * run.mjs는 화면에는 다시 찍지 않고 파일에만 기록합니다.
 */
export function writeScenarioLogLine(line: string) {
  if (process.env.PW_LOG_FILE) {
    process.stdout.write(`LOG_FILE_ONLY\t${line}\n`);
    return;
  }

  if (!fallbackLogPath) {
    return;
  }

  appendFileSync(
    fallbackLogPath,
    `${stripAnsi(line)}\n`,
  );
}

const TYPE_COLUMN = 12;

type EvidenceShortener = (
  filePath: string,
) => string | undefined;

let evidenceShortener: EvidenceShortener | undefined;

/*
 * Contrabass 스위트 폴더 기준 상대 경로가 있으면 그 경로를 우선합니다.
 */
export function useEvidencePath(
  shortener: EvidenceShortener,
): void {
  evidenceShortener = shortener;
}

export function evidencePath(
  filePath: string,
): string {
  const shortened = evidenceShortener?.(filePath);

  if (shortened) {
    return shortened;
  }

  const normalized = filePath.replaceAll('\\', '/');
  const stamped = normalized.match(/\/(\d{12})\/(.+)$/);

  if (stamped) {
    const rest = stamped[2];

    if (rest.includes('/')) {
      return rest;
    }

    return `${stamped[1]}/${rest}`;
  }

  const marker = '/report/';
  const at = normalized.lastIndexOf(marker);

  if (at >= 0) {
    return normalized.slice(at + marker.length);
  }

  return normalized;
}

/*
 * 스크린샷·영상처럼 파일이 저장된 직후 시나리오 로그에 남깁니다.
 * 증적: 📎 증적 / screenshot
 * 영상: 📎 영상 / video
 * 로그: 📎 로그 / log
 */
export function writeSavedArtifact(
  heading: '증적' | '영상' | '로그',
  type: string,
  filePath: string,
): void {
  const path = evidencePath(filePath);
  const pad = Math.max(1, TYPE_COLUMN - type.length);

  process.stdout.write(
    `\n📎 ${heading}\n   ${type}${' '.repeat(pad)}${path}\n\n`,
  );
}

function installProcessLogHooks(
  filePath: string,
) {
  const stream = createWriteStream(filePath, {
    flags: 'a',
  });
  const originalStdoutWrite = process.stdout.write.bind(process.stdout);
  const originalStderrWrite = process.stderr.write.bind(process.stderr);

  const tee = (
    original: typeof originalStdoutWrite,
    chunk: string | Uint8Array,
    encoding?: BufferEncoding | ((error?: Error | null) => void),
    callback?: (error?: Error | null) => void,
  ) => {
    const text = typeof chunk === 'string'
      ? chunk
      : chunk.toString();
    stream.write(stripAnsi(text));
    return original(
      chunk,
      encoding as BufferEncoding,
      callback,
    );
  };

  process.stdout.write = ((
    chunk,
    encoding,
    callback,
  ) => tee(
    originalStdoutWrite,
    chunk,
    encoding,
    callback,
  )) as typeof process.stdout.write;

  process.stderr.write = ((
    chunk,
    encoding,
    callback,
  ) => tee(
    originalStderrWrite,
    chunk,
    encoding,
    callback,
  )) as typeof process.stderr.write;

  return () => {
    process.stdout.write = originalStdoutWrite;
    process.stderr.write = originalStderrWrite;
    stream.end();
  };
}

/*
 * 시나리오 로깅을 시작합니다.
 * run.mjs에서 이미 로깅 중(PW_LOG_FILE)이면 중복 생성하지 않습니다.
 */
export async function init_log(
  options: {
    rootDir?: string;
    logDir: string;
    scenario: string;
    target?: string;
    executionNetwork?: string;
  },
) {
  const externalFile = process.env.PW_LOG_FILE;

  if (externalFile) {
    return {
      external: true,
      filePath: externalFile,
    } satisfies LogHandle;
  }

  const {
    buildLogFileName,
    buildLogHeader,
  } = await import('./scenario-log.mjs');
  const rootDir = options.rootDir ?? process.cwd();
  const directory = resolve(
    rootDir,
    options.logDir,
  );
  const filePath = resolve(
    directory,
    buildLogFileName(
      options.scenario,
      new Date(),
      options.logDir,
    ),
  );
  const header = buildLogHeader(
    options.scenario,
    new Date(),
    {
      logDir: options.logDir,
      rootDir,
      target: options.target || inferredLogTarget(
        options.logDir,
        options.scenario,
      ),
      executionNetwork: options.executionNetwork
        ?? process.env.TEST_EXECUTION?.trim(),
    },
  );

  await mkdir(directory, {
    recursive: true,
  });
  await writeFile(
    filePath,
    `${header}\n`,
    'utf8',
  );
  fallbackLogPath = filePath;

  const restore = installProcessLogHooks(filePath);

  return {
    external: false,
    filePath,
    restore,
  } satisfies LogHandle;
}

/*
 * init_log로 연 세션을 종료합니다.
 */
export async function end_log(
  handle?: LogHandle,
) {
  if (!handle || handle.external) {
    return handle?.filePath;
  }

  handle.restore?.();
  fallbackLogPath = undefined;
  const { hasRunSession } = await import('./contrabass-run-log.js');
  if (!hasRunSession()) {
    stdout.write(
      `\n콘솔 로그 저장: ${handle.filePath}\n\n`,
    );
  }

  return handle.filePath;
}

/*
 * npx playwright test로 create/delete 전체·모듈을 돌릴 때 스위트(logDir)마다
 * 로그 파일 하나를 유지하고, 스위트가 바뀔 때만 end_log/init_log 합니다.
 * run.mjs(PW_LOG_FILE) 경로에서는 init_log가 external만 반환합니다.
 */
export async function acquireContrabassSuiteLog(
  options: {
    rootDir?: string;
    logDir: string;
    scenario: string;
    target?: string;
  },
): Promise<LogHandle | undefined> {
  if (process.env.PW_LOG_FILE) {
    return init_log(options);
  }

  if (
    directRunSuiteLogDir === options.logDir
    && directRunSuiteLogHandle
  ) {
    return directRunSuiteLogHandle;
  }

  if (directRunSuiteLogHandle) {
    await end_log(directRunSuiteLogHandle);
    directRunSuiteLogHandle = undefined;
    directRunSuiteLogDir = undefined;
  }

  directRunSuiteLogHandle = await init_log(options);
  directRunSuiteLogDir = options.logDir;

  return directRunSuiteLogHandle;
}

export async function releaseContrabassSuiteLog(): Promise<void> {
  if (!directRunSuiteLogHandle) {
    return;
  }

  await end_log(directRunSuiteLogHandle);
  directRunSuiteLogHandle = undefined;
  directRunSuiteLogDir = undefined;
}

export type ResourceLogEntry = {
  action: 'CREATED' | 'DELETED' | 'SKIPPED' | 'LEFTOVER';
  type: string;
  name: string;
  id?: string;
};

const pendingResources: ResourceLogEntry[] = [];

function shortResourceId(id: string) {
  if (id.length <= 12) {
    return id;
  }

  return `${id.slice(0, 4)}…${id.slice(-3)}`;
}

function resourceActionMark(action: ResourceLogEntry['action']) {
  if (action === 'CREATED') {
    return '+';
  }

  if (action === 'DELETED') {
    return '-';
  }

  if (action === 'LEFTOVER') {
    return '!';
  }

  return '·';
}

/** Contrabass·Viola가 같이 쓰는 리소스 블록입니다. 항목이 없으면 빈 배열입니다. */
export function formatResourceLog(items: readonly ResourceLogEntry[]) {
  if (items.length === 0) {
    return [];
  }

  const lines = [
    '',
    '📦 리소스',
  ];

  for (const item of items) {
    const id = item.id
      ? `  (id: ${shortResourceId(item.id)})`
      : '';

    lines.push(
      `   ${resourceActionMark(item.action)} ${item.action}  ${item.type}  ${item.name}${id}`,
    );
  }

  return lines;
}

export function noteCreatedResource(type: string, name: string) {
  if (!type || !name) {
    return;
  }

  pendingResources.push({
    action: 'CREATED',
    type,
    name,
  });
}

/*
 * 치환이 끝난 매니페스트의 최상위 kind, metadata.name만 기록합니다.
 * 더 깊게 들여쓴 파드 템플릿 이름은 제외합니다.
 */
export function noteCreatedYaml(text: string) {
  let kind = '';
  let inRootMetadata = false;

  for (const line of text.split(/\r?\n/)) {
    if (/^metadata:\s*$/.test(line)) {
      inRootMetadata = true;
      continue;
    }

    if (inRootMetadata) {
      const name = /^ {2}name:\s*(.+?)\s*$/.exec(line)?.[1];

      if (name && kind) {
        noteCreatedResource(
          kind,
          name.replace(/^['"]|['"]$/g, ''),
        );
        return;
      }

      if (line.trim() !== '' && !line.startsWith(' ')) {
        inRootMetadata = false;
      }

      continue;
    }

    const foundKind = /^kind:\s*(\S+)\s*$/.exec(line)?.[1];

    if (foundKind) {
      kind = foundKind;
    }
  }
}

export function drainResourceLog() {
  const lines = formatResourceLog(pendingResources);

  pendingResources.length = 0;
  return lines;
}
