import {
  expect,
  test as base,
  type Page,
  type TestInfo,
} from '@playwright/test';
import {
  existsSync,
  mkdirSync,
  statSync,
} from 'node:fs';
import { mkdir } from 'node:fs/promises';
import {
  basename,
  dirname,
  join,
} from 'node:path';

import { CONTRABASS_SUITE_VIDEO_DIR } from '../../common/reporting/paths';
import {
  resetScenarioSteps,
  saveScenarioStepsXlsx,
} from '../../common/reporting/scenario-steps';
import {
  bindRunSession,
  contrabassRunLogSuite,
  prepareContrabassRunSession,
  testEnd,
  testStart,
  type RunStatus,
} from '../../common/logging/contrabass-run-log';
import {
  acquireContrabassSuiteLog,
  contrabassLogContextFromTestFile,
  releaseContrabassSuiteLog,
} from '../../common/logging/test-log';
import {
  flushScenarioVideos,
  queueSharedScenarioVideo,
  reportArtifactPath,
  takeScreenshot,
} from '../../common/utils/screenshot';
import {
  hasStepFailureCapture,
  registerFailureCapturePage,
  releaseFailureCapturePage,
} from '../../common/utils/failure-capture';
import { performLogin } from './support/auth';
import {
  CONTRABASS_SESSION_KEEPALIVE_INTERVAL_MS,
  maintainContrabassSessionDuringTest,
  prepareContrabassSessionBeforeTest,
} from './support/session-lifecycle';
import {
  disableCloudViewAutoPopup,
  installCloudViewDismissHandler,
  presetCloudViewAutoPopupOff,
} from './ui/screen';

type ContrabassFixtures = {
  artifactPath: (name: string) => string;
  contrabassLog: Awaited<ReturnType<typeof acquireContrabassSuiteLog>> | undefined;
  scenarioLifecycle: void;
};

type ContrabassWorkerFixtures = {
  contrabassSuiteLogCleanup: void;
  suitePage: Page;
  flushVideos: void;
};

type BrowserCloseState = {
  active: boolean;
  reason?: string;
};

const browserCloseStates = new WeakMap<Page, BrowserCloseState>();

function beginBrowserCloseMonitoring(page: Page): void {
  const existing = browserCloseStates.get(page);
  if (existing) {
    existing.active = true;
    existing.reason = undefined;
    return;
  }

  const state: BrowserCloseState = { active: true };
  const recordClose = (source: 'page' | 'context') => {
    const current = browserCloseStates.get(page);
    if (current?.active && !current.reason) {
      current.reason = source;
    }
  };

  browserCloseStates.set(page, state);
  page.once('close', () => recordClose('page'));
  page.context().once('close', () => recordClose('context'));
}

function endBrowserCloseMonitoring(page: Page): string | undefined {
  const state = browserCloseStates.get(page);
  if (!state) return undefined;
  state.active = false;
  return state.reason;
}

function scenarioId(testInfo: TestInfo): string {
  return basename(testInfo.file, '.spec.ts')
    .replace(/^\d+_/, '');
}

function runStatus(testInfo: TestInfo): RunStatus {
  if (testInfo.status === 'skipped') return 'BLOCK';
  if (
    testInfo.errors.length > 0
    || testInfo.status === 'failed'
    || testInfo.status === 'timedOut'
    || testInfo.status === 'interrupted'
  ) {
    return 'FAIL';
  }
  return 'PASS';
}

export const test = base.extend<ContrabassFixtures, ContrabassWorkerFixtures>({
  /*
   * flushVideos는 워커 시작 시 먼저 준비되고, suitePage는 첫 TC에서 나중에 준비된다.
   * 종료는 역순이라 suitePage가 탭을 닫은 뒤에 영상 저장을 기다린다.
   */
  flushVideos: [async ({}, use) => {
    await use();
    await flushScenarioVideos();
  }, { scope: 'worker', auto: true }],

  suitePage: [async ({ browser }, use, workerInfo) => {
    const projectUse = workerInfo.project.use;
    const videoDir = join(workerInfo.project.outputDir, CONTRABASS_SUITE_VIDEO_DIR);
    await mkdir(videoDir, { recursive: true });
    const videoOption = projectUse.video;
    const videoSize = videoOption
      && typeof videoOption === 'object'
      && 'size' in videoOption
      && videoOption.size
      ? videoOption.size
      : { width: 1920, height: 1080 };
    const context = await browser.newContext({
      baseURL: projectUse.baseURL,
      ignoreHTTPSErrors: projectUse.ignoreHTTPSErrors,
      viewport: projectUse.viewport ?? { width: 1920, height: 1080 },
      locale: projectUse.locale,
      recordVideo: {
        dir: videoDir,
        size: videoSize,
      },
    });
    await presetCloudViewAutoPopupOff(context);
    const page = await context.newPage();
    if (projectUse.actionTimeout) {
      page.setDefaultTimeout(projectUse.actionTimeout);
    }
    if (projectUse.navigationTimeout) {
      page.setDefaultNavigationTimeout(projectUse.navigationTimeout);
    }
    await installCloudViewDismissHandler(page);
    await performLogin(page, { allowStartScreenReset: true });
    await disableCloudViewAutoPopup(page);
    try {
      await use(page);
    } finally {
      await context.close();
    }
  }, { scope: 'worker', timeout: 0 }],

  /*
   * run.mjs 실행 시에는 PW_LOG_FILE로 중복을 막고,
   * npx playwright test 직접 실행 시 Contrabass 로그 fallback을 제공합니다.
   */
  contrabassLog: [
    async ({}, use, testInfo) => {
      prepareContrabassRunSession(testInfo.file);
      const context = contrabassLogContextFromTestFile(
        testInfo.file,
      );

      if (!context) {
        await use(undefined);
        return;
      }

      const handle = await acquireContrabassSuiteLog({
        ...context,
        target: testInfo.file,
      });

      await use(handle);
    },
    {
      auto: true,
    },
  ],

  contrabassSuiteLogCleanup: [
    async ({}, use) => {
      await use();
      await releaseContrabassSuiteLog();
    },
    {
      scope: 'worker',
      auto: true,
    },
  ],

  page: [
    async ({ suitePage }, use) => {
      beginBrowserCloseMonitoring(suitePage);
      try {
        await use(suitePage);
      } catch (error) {
        if (endBrowserCloseMonitoring(suitePage)) {
          throw new Error('[Contrabass] 브라우저 창 또는 탭이 닫혀 현재 시나리오를 중단했습니다.');
        }
        throw error;
      }
    },
    // 이미지 PUT 업로드(최대 30분), ACTIVE 대기(최대 30분)와 인증·리포트 teardown 시간을 함께 확보한다.
    { scope: 'test', timeout: 70 * 60 * 1000 },
  ],

  scenarioLifecycle: [
    async ({ page }, use, testInfo) => {
      const runLog = contrabassRunLogSuite(testInfo.file);
      const logging = Boolean(
        runLog
        && bindRunSession(runLog.scope, join(runLog.suiteDir, 'run-session.json')),
      );
      if (logging && runLog) {
        const [id, ...titleParts] = testInfo.title.split('|');
        testStart(id.trim(), titleParts.join('|').trim() || testInfo.title, runLog.kind);
      }
      const startedAt = Date.now();
      let executionError: unknown;
      resetScenarioSteps(testInfo);
      registerFailureCapturePage(testInfo, page);
      await prepareContrabassSessionBeforeTest(page).catch(error => {
        console.warn('[Contrabass] TC 시작 전 세션 준비 실패:', error);
      });

      const sessionKeepalive = setInterval(() => {
        void maintainContrabassSessionDuringTest(page).catch(error => {
          console.warn('[Contrabass] TC 실행 중 세션 [연장] 처리 실패:', error);
        });
      }, CONTRABASS_SESSION_KEEPALIVE_INTERVAL_MS);

      try {
        await use();
      } catch (error) {
        executionError = error;
      } finally {
        clearInterval(sessionKeepalive);
      }

      const browserCloseReason = endBrowserCloseMonitoring(page);

      try {
        // runStep 실패는 실패 순간 해당 TC 이름으로 이미 캡처함 — runStep 밖 에러만 여기서 캡처
        const needsTeardownCapture = executionError
          || (testInfo.errors.length > 0 && !hasStepFailureCapture(testInfo));

        if (!page.isClosed() && needsTeardownCapture) {
          await takeScreenshot(
            page,
            testInfo,
            `${scenarioId(testInfo)}-failure`,
          );
        }
      } catch (error) {
        console.error('[Contrabass] 실패 스크린샷 저장 실패:', error);
      } finally {
        releaseFailureCapturePage(testInfo);
      }

      queueSharedScenarioVideo(page, testInfo.file);

      await saveScenarioStepsXlsx(testInfo);
      if (logging) {
        testEnd(runStatus(testInfo), testInfo.duration || Date.now() - startedAt);
      }

      if (browserCloseReason) {
        throw new Error('[Contrabass] 브라우저 창 또는 탭이 닫혀 현재 시나리오를 중단했습니다.');
      }
      if (executionError) throw executionError;
    },
    // 세션 갱신·Cloud View 처리·teardown(XLSX/영상)은 page fixture와 같은 시간 예산이 필요하다.
    { auto: true, timeout: 70 * 60 * 1000 },
  ],

  artifactPath: async ({}, use, testInfo) => {
    const paths = new Set<string>();

    await use(name => {
      const artifact = reportArtifactPath(testInfo.file, name);
      mkdirSync(dirname(artifact), { recursive: true });
      paths.add(artifact);
      return artifact;
    });

    for (const artifact of paths) {
      if (!existsSync(artifact) || !statSync(artifact).isFile()) {
        continue;
      }

      await testInfo.attach(`evidence-${basename(artifact)}`, {
        path: artifact,
        contentType: artifact.endsWith('.png')
          ? 'image/png'
          : 'application/octet-stream',
      });
    }
  },
});

export { expect };
