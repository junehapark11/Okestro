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
  return function run(target, values, options = {}) {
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
          },
          stdio: 'inherit',
        },
      );

      testProcess.on('exit', code => {
        done(code ?? 1);
      });
      testProcess.on('error', error => {
        console.error(
          `❌ Playwright를 실행하지 못했습니다: ${error.message}`,
        );
        done(1);
      });
    });
  };
}
