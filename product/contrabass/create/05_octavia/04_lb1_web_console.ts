import {
  type Page,
  type TestInfo,
} from '@playwright/test';

import { detail, step } from '../../../../common/log/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import {
  getIdsEnv,
  IDS_KEYS,
  saveIdsEnv,
  TEST_ENV,
} from '../../support/env';
import {
  openOctaviaWebConsole,
  readLoadBalancerVip,
  waitLoadBalancerReady,
} from './octavia-ui';

export async function openLb1InstanceWebConsole(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const projectName = TEST_ENV.projectName;
  const instanceName = getIdsEnv(IDS_KEYS.OCTAVIA_INSTANCE1_NAME);
  const lbName = getIdsEnv(IDS_KEYS.OCTAVIA_LB_NAME);
  if (!instanceName) {
    throw new Error(
      '[ids.env] lb1 인스턴스 이름(PW_OCTAVIA_INSTANCE1_NAME)이 없습니다. INT-CON-035를 먼저 실행하세요.',
    );
  }
  if (!lbName) {
    throw new Error(
      '[ids.env] LBD 로드밸런서 이름(PW_OCTAVIA_LB_NAME)이 없습니다. INT-CON-035를 먼저 실행하세요.',
    );
  }

  // 생성 직후에는 기다리지 않으므로, 웹콘솔에서 VIP로 접속하기 전에 로드밸런서 프로비저닝 ACTIVE를 확인한다.
  const vip = await step(1, 2, '로드밸런서 ACTIVE·VIP 확인', async () => {
    await waitLoadBalancerReady(page, lbName, projectName);
    const lbVip = await readLoadBalancerVip(page, lbName, projectName);
    saveIdsEnv(IDS_KEYS.OCTAVIA_LB_VIP, lbVip);
    detail({ loadBalancer: lbName, vip: lbVip, instance: instanceName, project: projectName });
    return lbVip;
  });

  await step(2, 2, 'lb1 웹콘솔에서 VIP 분산 확인', async () => {
    const consolePage = await openOctaviaWebConsole(page, instanceName, projectName, [
      { keys: '5', enter: true },
      { keys: '1', enter: true },
      { keys: '', enter: true },
      { keys: '5', enter: true },
      { keys: '4', enter: true },
      { keys: vip, enter: false },
      { keys: '', enter: true },
      { keys: '', enter: true },
      { keys: '', enter: true },
      { keys: '', enter: true },
      { keys: '', enter: true },
    ]);
    detail({ console: `main.sh → ${vip}` });
    await captureStep(consolePage, testInfo, 'INT-CON-035-lb1-web-console');
  });
}
