import {
  appendFileSync,
  createWriteStream,
} from 'node:fs';
import {
  mkdir,
  writeFile,
} from 'node:fs/promises';
import {
  resolve,
} from 'node:path';
import { stdout } from 'node:process';

import { hasRunSession } from '../utils/logger';
import {
  buildLogFileName,
  buildLogHeader,
  contrabassLogContextFromTestFile,
  stripAnsi,
  violaScenarioFromTestFile,
} from './log-shared';

export {
  buildLogFileName,
  buildLogHeader,
  contrabassLogContextFromTestFile,
  formatLogTimestamp,
  LOG_BORDER,
  sanitizeLogFileSlug,
  stripAnsi,
  violaScenarioFromTestFile,
} from './log-shared';

export type { LogContext } from './log-shared';

type LogHandle = {
  external: boolean;
  filePath: string;
  restore?: () => void;
};

let fallbackLogPath: string | undefined;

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

    if (scenario === '전체 생성' || scenario === '전체 삭제') {
      return `product/contrabass/${flow}`;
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
  },
) {
  const externalFile = process.env.PW_LOG_FILE;

  if (externalFile) {
    return {
      external: true,
      filePath: externalFile,
    } satisfies LogHandle;
  }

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
  if (!hasRunSession()) {
    stdout.write(
      `\n콘솔 로그 저장: ${handle.filePath}\n\n`,
    );
  }

  return handle.filePath;
}
