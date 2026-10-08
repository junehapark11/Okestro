import {
  createWriteStream,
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
  contrabassSpecLabel,
} from '../../product/contrabass/launcher/config.mjs';
import {
  color,
  line,
} from '../utils/ui.mjs';

export const LOG_BORDER = '═'.repeat(120);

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

export function buildLogHeader(
  scenario,
  date = new Date(),
) {
  const timestamp = formatLogTimestamp(date);

  return [
    LOG_BORDER,
    'New Log Created',
    LOG_BORDER,
    `Timestamp: ${timestamp}`,
    `Scenario: ${scenario}`,
    '',
  ].join('\n');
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
  const header = buildLogHeader(scenario);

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

/*
 * 시나리오 수행 결과를 콘솔과 로그 파일에 기록합니다.
 */
export function writeRunResult(
  session,
  passed,
  {
    successMessage = '시나리오 수행 성공',
    failureMessage = '시나리오 수행 실패',
  } = {},
) {
  session.flush?.();
  session.writeLine('');

  if (passed) {
    session.writeLine(
      `${color.green}${successMessage}${color.reset}`,
    );
    return;
  }

  session.writeLine(
    `${color.red}${failureMessage}${color.reset}`,
  );

  for (const step of session.failedSteps ?? []) {
    session.writeLine(
      `${step.tcId || '단계 ID 없음'} | ${step.error}`,
    );
  }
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

  const flow = flowMatch[1];

  return {
    logDir: `log/contrabass/${flow}`,
    scenario: contrabassSpecLabel(testFile),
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

  if (scenarioLabel) {
    return {
      logDir: `log/contrabass/${flow}`,
      scenario: scenarioLabel,
    };
  }

  if (target.endsWith('.spec.ts')) {
    return {
      logDir: `log/contrabass/${flow}`,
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
      logDir: `log/contrabass/${flow}`,
      scenario: flow === 'create'
        ? '전체 생성'
        : '전체 삭제',
    };
  }

  return {
    logDir: `log/contrabass/${flow}`,
    scenario: rest.split('/')[0],
  };
}
