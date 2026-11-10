import {
  type Page,
  type TestInfo,
} from '@playwright/test';

import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import {
  getIdsEnv,
  IDS_KEYS,
  TEST_ENV,
} from '../../support/env';
import {
  openOctaviaWebConsole,
  waitLoadBalancerReady,
} from './octavia-ui';

export async function openScaleInstanceWebConsole(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const projectName = TEST_ENV.projectName;
  const instanceName = getIdsEnv(IDS_KEYS.OCTAVIA_INSTANCE3_NAME);
  if (!instanceName) {
    throw new Error(
      '[ids.env] scale 인스턴스 이름(PW_OCTAVIA_INSTANCE3_NAME)이 없습니다. INT-CON-036으로 인스턴스를 먼저 만드세요.',
    );
  }

  // 생성 직후에는 기다리지 않으므로, 웹콘솔 진입 전에 임계치 로드밸런서(lbt) 프로비저닝 ACTIVE를 확인한다.
  const thresholdLbName = getIdsEnv(IDS_KEYS.OCTAVIA_THRESHOLD_LB_NAME);
  await step(1, 2, '임계치 로드밸런서 ACTIVE 확인', async () => {
    detail({ loadBalancer: thresholdLbName || '(ids.env 없음 — 건너뜀)', instance: instanceName, project: projectName });
    if (thresholdLbName) {
      await waitLoadBalancerReady(page, thresholdLbName, projectName);
    }
  });
  await step(2, 2, 'scale 웹콘솔 부하 발생', async () => {
    const consolePage = await openOctaviaWebConsole(page, instanceName, projectName);
    detail({ console: 'main.sh 실행' });
    await captureStep(consolePage, testInfo, 'INT-CON-036-scale-web-console');
  });
}
