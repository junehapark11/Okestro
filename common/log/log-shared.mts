import {
  readFileSync,
} from 'node:fs';

import {
  TEST_EXECUTION_LABEL,
} from '../env/execution-network.mjs';
import {
  browserModeLabel,
  countLogTests,
  formatLogOs,
  productFromLogDir,
} from './scenario-log.mjs';

/** CLI·로그 구분선 너비 — common/utils/ui.mjs LINE_WIDTH 와 동일 값 유지. */
export const LINE_WIDTH = 110;

export const LOG_BORDER = '═'.repeat(LINE_WIDTH);

const ANSI_PATTERN = /\x1b\[[0-9;]*m/g;

export function stripAnsi(
  text: string,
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

export function sanitizeLogFileSlug(
  scenario: string,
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
  scenario: string,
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
  scenario: string,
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
  scenario: string,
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

export function buildLogFileName(
  scenario: string,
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

export function buildLogHeader(
  scenario: string,
  date = new Date(),
  meta: {
    logDir?: string;
    rootDir?: string;
    target?: string;
    product?: string;
    browser?: string;
    tests?: number;
    executionNetwork?: string;
  } = {},
) {
  const timestamp = formatLogTimestamp(date);
  const product = meta.product
    || productFromLogDir(meta.logDir ?? '');
  const browser = meta.browser || browserModeLabel();
  const tests = meta.tests ?? countLogTests(
    meta.rootDir || process.cwd(),
    meta.target ?? '',
    meta.logDir ?? '',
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

export type LogContext = {
  logDir: string;
  scenario: string;
};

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

  const suiteFromLogDir = logDir.replaceAll(
    '\\',
    '/',
  ).match(
    /\/contrabass\/(?:create|delete)\/([^/]+)$/,
  )?.[1];

  return {
    logDir,
    scenario: suiteFromLogDir ?? contrabassSpecLabelFromFile(testFile),
  };
}
