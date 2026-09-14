import {
  spawn,
} from 'node:child_process';
import {
  resolve,
} from 'node:path';

export function createRunner({
  rootDir,
  envPath,
}) {
  return function run(
    target,
    values,
    options = {},
  ) {
    const logSession = options.logSession;

    return new Promise(done => {
      const args = [
        resolve(rootDir, 'node_modules', '@playwright', 'test', 'cli.js'),
        'test',
        target,
        ...(options.args ?? []),
      ];

      const testProcess = spawn(
        process.execPath,
        args,
        {
          cwd: rootDir,
          env: {
            ...process.env,
            ...values,
            DOTENV_CONFIG_PATH: envPath,
            PW_SKIP_GLOBAL_AUTH: '',
            PW_AUTH_PRODUCT: options.authProduct ?? '',
            PW_LOG_FILE: logSession?.filePath ?? '',
            PW_RUN_STARTED_AT: options.runStartedAt
              ? String(options.runStartedAt)
              : '',
            PW_CONTRABASS_MERGE_TARGET: options.mergeTarget ?? '',
          },
          stdio: logSession
            ? ['inherit', 'pipe', 'pipe']
            : 'inherit',
        },
      );

      if (logSession) {
        testProcess.stdout.on(
          'data',
          chunk => {
            logSession.writeChunk(chunk);
          },
        );
        testProcess.stderr.on(
          'data',
          chunk => {
            logSession.writeChunk(
              chunk,
              true,
            );
          },
        );
      }

      const finish = (code) => {
        done(code ?? 1);
      };

      testProcess.on('exit', finish);
      testProcess.on('error', (error) => {
        if (logSession) {
          logSession.writeLine(
            `❌ Playwright를 실행하지 못했습니다: ${error.message}`,
          );
        } else {
          console.error(
            `❌ Playwright를 실행하지 못했습니다: ${error.message}`,
          );
        }

        finish(1);
      });
    });
  };
}
