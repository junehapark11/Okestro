import {
  createWriteStream,
  readdirSync,
  readFileSync,
  statSync,
} from 'node:fs';
import {
  mkdir,
} from 'node:fs/promises';
import {
  resolve,
} from 'node:path';
import {
  stderr,
  stdout,
} from 'node:process';

import {
  TEST_EXECUTION_LABEL,
} from '../env/execution-network.mjs';
import {
  contrabassSpecLabel,
} from '../../product/contrabass/launcher/config.mjs';
import {
  color,
  line,
  LINE_WIDTH,
} from '../utils/ui.mjs';
import { formatLogOs } from './format-log-os.mjs';

export const LOG_BORDER = '═'.repeat(LINE_WIDTH);

const ANSI_PATTERN = /\x1b\[[0-9;]*m/g;

export function stripAnsi(
  text,
) {
  return text.replace(
    ANSI_PATTERN,
    '',
  );
}

export function formatLogTimestamp(
  date = new Date(),
) {
  const year = date.getFullYear();
  const month = String(date.getMonth() + 1).padStart(2, '0');
  const day = String(date.getDate()).padStart(2, '0');
  const hour = String(date.getHours()).padStart(2, '0');
  const minute = String(date.getMinutes()).padStart(2, '0');
  const second = String(date.getSeconds()).padStart(2, '0');

  return `${year}-${month}-${day} ${hour}:${minute}:${second}`;
}

function formatLogFileTimestamp(
  date = new Date(),
) {
  return formatLogTimestamp(date)
    .replace(' ', '_')
    .replace(/:/g, '-');
}

/*
 * 시나리오명을 파일명에 쓸 수 있는 형태로 바꿉니다.
 */
export function sanitizeLogFileSlug(
  scenario,
) {
  return scenario
    .trim()
    .replace(/[<>:"/\\|?*]/g, '-')
    .replace(/\s+/g, '-')
    .replace(/\.+/g, '-')
    .replace(/-+/g, '-')
    .replace(/^-|-$/g, '');
}

function extractViolaLogSlug(
  scenario,
) {
  const match = scenario.match(
    /^(S\d+)\b/i,
  );

  if (match) {
    return match[1].toUpperCase();
  }

  if (scenario === '전체 시나리오') {
    return 'ALL';
  }

  if (scenario === '리소스 삭제') {
    return 'DELETE';
  }

  return sanitizeLogFileSlug(scenario);
}

function extractContrabassLogSlug(
  scenario,
) {
  const match = scenario.match(
    /INT[-_\s]*CON[-_\s]*(\d+)/i,
  );

  if (match) {
    return `INT-CON-${match[1]}`;
  }

  return sanitizeLogFileSlug(scenario);
}

function resolveLogFileSlug(
  scenario,
  logDir = '',
) {
  const normalizedLogDir = logDir.replaceAll(
    '\\',
    '/',
  );

  if (normalizedLogDir.includes('/viola/')) {
    return extractViolaLogSlug(scenario);
  }

  if (normalizedLogDir.includes('/contrabass/')) {
    return extractContrabassLogSlug(scenario);
  }

  return sanitizeLogFileSlug(scenario);
}

/*
 * 시나리오명과 실행 시각이 드러나는 로그 파일명을 만듭니다.
 * viola  → S04_2026-09-14_15-12-28.log
 * contra → INT-CON-059_2026-09-14_15-12-28.log
 */
export function buildLogFileName(
  scenario,
  date = new Date(),
  logDir = '',
) {
  const slug = resolveLogFileSlug(
    scenario,
    logDir,
  );
  const timestamp = formatLogFileTimestamp(date);

  return `${slug}_${timestamp}.log`;
}

export function productFromLogDir(
  logDir = '',
) {
  const normalized = logDir.replaceAll(
    '\\',
    '/',
  );

  if (normalized.includes('/contrabass/')) {
    return 'CONTRABASS';
  }

  if (normalized.includes('/viola/')) {
    return 'VIOLA';
  }

  return '';
}

export function browserModeLabel() {
  const mode = process.env.PW_HEADLESS === '1'
    ? 'Headless'
    : 'Headed';

  return `Chromium · ${mode}`;
}

function listSpecFiles(
  absolutePath,
) {
  let stat;

  try {
    stat = statSync(absolutePath);
  } catch {
    return [];
  }

  if (stat.isFile()) {
    return absolutePath.endsWith('.spec.ts')
      ? [absolutePath]
      : [];
  }

  const files = [];
  const normalized = absolutePath.replaceAll(
    '\\',
    '/',
  );
  const skipCommon = normalized.endsWith('/product/viola');

  for (const entry of readdirSync(absolutePath, {
    withFileTypes: true,
  })) {
    if (entry.name === 'node_modules') {
      continue;
    }

    if (
      skipCommon
      && (entry.name === 'viola-common' || entry.name === 'all')
    ) {
      continue;
    }

    const child = resolve(
      absolutePath,
      entry.name,
    );

    if (entry.isDirectory()) {
      files.push(...listSpecFiles(child));
      continue;
    }

    if (entry.name.endsWith('.spec.ts')) {
      files.push(child);
    }
  }

  return files;
}

function countReportableRunSteps(
  source,
) {
  const constants = new Map();

  for (const match of source.matchAll(
    /const\s+([A-Z_][A-Z0-9_]*)\s*=\s*(['"`])([^'"`]+)\2/g,
  )) {
    constants.set(match[1], match[3]);
  }

  const seen = new Set();
  let count = 0;

  for (const match of source.matchAll(
    /runStep\(\s*(?:\/\/[^\n]*\n\s*)*(?:([A-Z_][A-Z0-9_]*)|(['"`])([^'"`]+)\2)/g,
  )) {
    const title = match[1]
      ? constants.get(match[1])
      : match[3];

    if (!title) {
      continue;
    }

    const separator = title.indexOf('|');

    if (separator === -1) {
      continue;
    }

    const tcId = title.slice(0, separator).trim();
    const tcName = title.slice(separator + 1).trim();

    if (
      !tcId
      || !tcName
      || !/^(?:INT[-_](?:VLA|CON)[-_]\d+|DEL-\d+)$/i.test(tcId)
    ) {
      continue;
    }

    const normalizedId = tcId.toUpperCase().replace(/_/g, '-');

    if (seen.has(normalizedId)) {
      continue;
    }

    seen.add(normalizedId);
    count += 1;
  }

  return count;
}

/*
 * 헤더의 Tests 는 실행 전 스펙에 적힌 TC 수입니다.
 * Viola·Contrabass 모두 reportable runStep 수를 쓰고,
 * runStep이 없는 Contrabass spec 은 TC 1건으로 셉니다.
 */
export function countLogTests(
  rootDir,
  target = '',
  logDir = '',
) {
  if (!target) {
    return 0;
  }

  const absoluteTarget = resolve(
    rootDir,
    target,
  );
  const files = listSpecFiles(absoluteTarget);

  return files.reduce((total, file) => {
    try {
      const steps = countReportableRunSteps(
        readFileSync(file, 'utf8'),
      );

      return total + (steps > 0 ? steps : 1);
    } catch {
      return total + 1;
    }
  }, 0);
}

export function buildLogHeader(
  scenario,
  date = new Date(),
  meta = {},
) {
  const timestamp = formatLogTimestamp(date);
  const product = meta.product
    || productFromLogDir(meta.logDir);
  const browser = meta.browser || browserModeLabel();
  const tests = meta.tests ?? countLogTests(
    meta.rootDir || process.cwd(),
    meta.target,
    meta.logDir,
  );
  const lines = [
    LOG_BORDER,
    'New Log Created',
    LOG_BORDER,
  ];

  if (product) {
    lines.push(`${product}  /  UI Automation`);
  }

  lines.push(`OS: ${formatLogOs()}`);
  lines.push(`Timestamp: ${timestamp}`);

  const executionNetwork = meta.executionNetwork
    ?? process.env.TEST_EXECUTION?.trim()
    ?? '';

  if (executionNetwork) {
    lines.push(`${TEST_EXECUTION_LABEL} : ${executionNetwork}`);
  }

  lines.push(
    `Scenario: ${scenario}`,
    `Browser  : ${browser}`,
    `Tests    : ${tests}`,
    '',
  );

  return lines.join('\n');
}

function createSessionWriter(
  stream,
) {
  const failedSteps = [];
  let pendingOutput = '';
  let pendingError = '';

  const writeText = (
    text,
    isError,
  ) => {
    stream.write(stripAnsi(text));

    if (isError) {
      stderr.write(text);
      return;
    }

    stdout.write(text);
  };

  const takeLine = (
    lineText,
    isError,
  ) => {
    const plain = stripAnsi(lineText);

    if (plain.startsWith('LOG_FILE_ONLY\t')) {
      stream.write(`${plain.slice('LOG_FILE_ONLY\t'.length)}\n`);
      return;
    }

    if (plain.startsWith('FAILED_STEP\t')) {
      const [
        ,
        tcId = '',
        tcName = '',
        ...errorParts
      ] = plain.split('\t');

      failedSteps.push({
        tcId,
        tcName,
        error: errorParts.join('\t'),
      });
      return;
    }

    writeText(`${lineText}\n`, isError);
  };

  const writeChunk = (
    chunk,
    isError = false,
  ) => {
    const pending = isError
      ? pendingError
      : pendingOutput;
    const lines = `${pending}${chunk.toString()}`.split(/\r?\n/);
    const rest = lines.pop() ?? '';

    if (isError) {
      pendingError = rest;
    } else {
      pendingOutput = rest;
    }

    for (const lineText of lines) {
      takeLine(lineText, isError);
    }
  };

  const writeLine = (lineText) => {
    writeChunk(`${lineText}\n`);
  };

  const flush = () => {
    if (pendingOutput) {
      takeLine(pendingOutput, false);
      pendingOutput = '';
    }

    if (pendingError) {
      takeLine(pendingError, true);
      pendingError = '';
    }
  };

  return {
    writeChunk,
    writeLine,
    flush,
    failedSteps,
  };
}

/*
 * 시나리오 로그 파일을 만들고 헤더를 파일에만 기록합니다.
 */
export async function init_log({
  rootDir = process.cwd(),
  logDir,
  scenario,
  target = '',
  tests,
  executionNetwork,
}) {
  const directory = resolve(
    rootDir,
    logDir,
  );
  const filePath = resolve(
    directory,
    buildLogFileName(
      scenario,
      new Date(),
      logDir,
    ),
  );
  const header = buildLogHeader(
    scenario,
    new Date(),
    {
      logDir,
      rootDir,
      target,
      ...(tests === undefined
        ? {}
        : { tests }),
      ...(executionNetwork
        ? { executionNetwork }
        : {}),
    },
  );

  await mkdir(directory, {
    recursive: true,
  });

  const stream = createWriteStream(filePath, {
    flags: 'w',
  });
  stream.write(`${header}\n`);

  const {
    writeChunk,
    writeLine,
    flush,
    failedSteps,
  } = createSessionWriter(stream);

  const close = () => new Promise((resolveClose, reject) => {
    stream.end(() => {
      resolveClose(filePath);
    });
    stream.on('error', reject);
  });

  return {
    filePath,
    writeChunk,
    writeLine,
    flush,
    failedSteps,
    close,
  };
}

/*
 * init_log로 연 세션을 종료합니다.
 */
export async function end_log(
  session,
) {
  if (!session) {
    return undefined;
  }

  session.flush?.();
  return session.close();
}

/*
 * 실행 직전 구분선과 대상 경로를 로그에 남깁니다.
 */
export function writeRunPreamble(
  session,
  target,
) {
  session.writeLine(
    stripAnsi(line.double),
  );
  session.writeLine('');
  session.writeLine(
    `▶ 실행: ${target}`,
  );
  session.writeLine('');
}

export function violaScenarioFromTestFile(
  testFile,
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

export function resolveViolaLogContext(
  scenario,
) {
  const scenarioLabel = scenario === '전체'
    ? '전체 시나리오'
    : scenario;

  return {
    logDir: scenario === '전체'
      ? 'log/viola/전체'
      : `log/viola/${scenario}`,
    scenario: scenarioLabel,
  };
}

/*
 * product/contrabass/create/02_nova/... → log/contrabass/create/02_nova
 * product/contrabass/create 만 있으면 log/contrabass/create
 */
export function contrabassLogDirForContrabassPath(
  pathLike = '',
) {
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

export function contrabassLogContextFromTestFile(
  testFile,
) {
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

  const logDir = contrabassLogDirForContrabassPath(normalized)
    ?? `log/contrabass/${flowMatch[1]}`;
  const suiteFromLogDir = logDir.replaceAll(
    '\\',
    '/',
  ).match(
    /\/contrabass\/(?:create|delete)\/([^/]+)$/,
  )?.[1];

  return {
    logDir,
    scenario: suiteFromLogDir ?? contrabassSpecLabel(testFile),
  };
}

export function resolveContrabassLogContext(
  rootDir,
  target,
  scenarioLabel,
) {
  const flowMatch = target.match(
    /product\/contrabass\/(create|delete)/,
  );
  const flow = flowMatch?.[1] ?? 'create';
  const normalizedTarget = target.replaceAll(
    '\\',
    '/',
  );
  const logDir = contrabassLogDirForContrabassPath(normalizedTarget)
    ?? contrabassLogDirForContrabassPath(
      resolve(rootDir, target).replaceAll('\\', '/'),
    )
    ?? `log/contrabass/${flow}`;

  if (scenarioLabel) {
    return {
      logDir,
      scenario: scenarioLabel,
    };
  }

  if (target.endsWith('.spec.ts')) {
    return {
      logDir,
      scenario: contrabassSpecLabel(
        resolve(rootDir, target),
      ),
    };
  }

  const rest = target.replace(
    `product/contrabass/${flow}`,
    '',
  ).replace(/^\//, '');

  if (!rest) {
    return {
      logDir,
      scenario: flow === 'create'
        ? '전체 생성'
        : '전체 삭제',
    };
  }

  return {
    logDir,
    scenario: rest.split('/')[0],
  };
}
