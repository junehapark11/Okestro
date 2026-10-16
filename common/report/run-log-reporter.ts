import { join } from 'node:path';
import type {
  FullConfig,
  Reporter,
  Suite,
} from '@playwright/test/reporter';

import {
  prepareSuiteFiles,
  runStamp,
} from '../utils/logger';

const SCOPE = '/product/contrabass/create/01_preconditions/';

function suiteDir(): string {
  return join(process.cwd(), 'report', 'contrabass', 'create', '01_preconditions');
}

function includesScope(file: string): boolean {
  return file.replaceAll('\\', '/').includes(SCOPE);
}

export default class RunLogReporter implements Reporter {
  onBegin(_config: FullConfig, suite: Suite): void {
    const matched = suite.allTests().some(test => includesScope(test.location.file));
    if (!matched) return;
    const directory = suiteDir();
    prepareSuiteFiles({
      suiteDir: directory,
      logFile: join(directory, `run-${runStamp()}.log`),
      startedAt: Date.now(),
      scope: SCOPE,
    });
  }
}
