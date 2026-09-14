import {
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
  const header = buildLogHeader(options.scenario);

  await mkdir(directory, {
    recursive: true,
  });
  await writeFile(
    filePath,
    `${header}\n`,
    'utf8',
  );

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
  stdout.write(
    `\n콘솔 로그 저장: ${handle.filePath}\n\n`,
  );

  return handle.filePath;
}
