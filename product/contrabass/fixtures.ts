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
import {
  basename,
  dirname,
} from 'node:path';

import { saveScenarioStepsXlsx } from '../../common/report/save-scenario-steps';
import {
  contrabassLogContextFromTestFile,
  end_log,
  init_log,
} from '../../common/log/log';
import {
  reportArtifactPath,
  saveScenarioVideo,
  takeScreenshot,
} from '../../common/utils/screenshot';
import { CONTRABASS_AUTH_STATE_PATH, openStoredContrabassSession } from './support/auth';
import { TEST_ENV } from './support/env';
import { disableCloudViewAutoPopup, switchProject } from './utils';

type ContrabassFixtures = {
  artifactPath: (name: string) => string;
  allowStartScreenReset: boolean;
  contrabassLog: Awaited<ReturnType<typeof init_log>> | undefined;
  scenarioLifecycle: void;
};

type BrowserCloseState = {
  active: boolean;
  reason?: string;
};

const browserCloseStates = new WeakMap<Page, BrowserCloseState>();

function beginBrowserCloseMonitoring(page: Page): void {
  const state: BrowserCloseState = { active: true };
  const recordClose = (source: 'page' | 'context') => {
    if (state.active && !state.reason) {
      state.reason = source;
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

export const test = base.extend<ContrabassFixtures>({
  allowStartScreenReset: [true, { option: true }],

  /*
   * run.mjs 실행 시에는 PW_LOG_FILE로 중복을 막고,
   * npx playwright test 직접 실행 시 Contrabass 로그 fallback을 제공합니다.
   */
  contrabassLog: [
    async ({}, use, testInfo) => {
      const context = contrabassLogContextFromTestFile(
        testInfo.file,
      );

      if (!context) {
        await use(undefined);
        return;
      }

      const handle = await init_log(context);

      await use(handle);
      await end_log(handle);
    },
    {
      auto: true,
    },
  ],

  page: [
    async ({ page, allowStartScreenReset }, use, testInfo) => {
      beginBrowserCloseMonitoring(page);
      try {
        await openStoredContrabassSession(page, {
          allowStartScreenReset,
        });
        // 알람 자동 팝업 패널이 생성·삭제 화면의 표·폼 탐색을 방해하지 않도록 매 TC 끈다.
        // 끄지 못하면 시나리오는 계속하되, 결과가 패널 때문에 틀어질 수 있어 경고를 남긴다.
        await disableCloudViewAutoPopup(page).catch(error => {
          console.warn(`[Contrabass] Cloud View 자동 팝업 설정을 확인하지 못했습니다: ${error instanceof Error ? error.message : String(error)}`);
        });
        if (scenarioId(testInfo) !== 'INT_CON_001') {
          await switchProject(page, TEST_ENV.projectName);
        }
        await use(page);
      } catch (error) {
        if (endBrowserCloseMonitoring(page)) {
          throw new Error('[Contrabass] 브라우저 창 또는 탭이 닫혀 현재 시나리오를 중단했습니다.');
        }
        throw error;
      } finally {
        browserCloseStates.delete(page);
      }
    },
    // 이미지 PUT 업로드(최대 30분), ACTIVE 대기(최대 30분)와 인증·리포트 teardown 시간을 함께 확보한다.
    { scope: 'test', timeout: 70 * 60 * 1000 },
  ],

  scenarioLifecycle: [
    async ({ page }, use, testInfo) => {
      let executionError: unknown;
      try {
        await use();
      } catch (error) {
        executionError = error;
      }

      const browserCloseReason = endBrowserCloseMonitoring(page);

      if (
        !executionError
        && testInfo.errors.length === 0
        && !page.isClosed()
      ) {
        try {
          await page.context().storageState({
            path: CONTRABASS_AUTH_STATE_PATH,
          });
        } catch (error) {
          executionError = new Error(
            '[Contrabass] 인증 및 프로젝트 선택 상태를 저장하지 못했습니다.',
            { cause: error },
          );
        }
      }

      try {
        if (!page.isClosed() && (testInfo.errors.length > 0 || executionError)) {
          await takeScreenshot(
            page,
            testInfo,
            `${scenarioId(testInfo)}-failure`,
          );
        }
      } catch (error) {
        console.error('[Contrabass] 실패 스크린샷 저장 실패:', error);
      }

      try {
        await saveScenarioVideo(page, testInfo.file);
      } catch (error) {
        console.error('[Contrabass] 영상 저장 실패:', error);
      }

      await saveScenarioStepsXlsx(testInfo);

      if (browserCloseReason) {
        throw new Error('[Contrabass] 브라우저 창 또는 탭이 닫혀 현재 시나리오를 중단했습니다.');
      }
      if (executionError) throw executionError;
    },
    { auto: true },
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
