import {
  type Page,
  type TestInfo,
} from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import {
  getIdsEnv,
  IDS_KEYS,
  requireIdsEnv,
  saveIdsEnv,
} from '../../support/env';
import { switchProject } from '../../utils';
import {
  openInstanceWebConsole,
  readLoadBalancerVip,
  waitLoadBalancerReady,
} from './octavia-ui';

export async function openLb1InstanceWebConsole(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const projectName = requireIdsEnv(IDS_KEYS.PROJECT_NAME);
  const instanceName = getIdsEnv(IDS_KEYS.OCTAVIA_INSTANCE1_NAME);
  const lbName = getIdsEnv(IDS_KEYS.OCTAVIA_LB_NAME);
  if (!instanceName) {
    throw new Error(
      '[ids.env] lb1 인스턴스 이름(PW_OCTAVIA_INSTANCE1_NAME)이 없습니다. INT_CON_035를 먼저 실행하세요.',
    );
  }
  if (!lbName) {
    throw new Error(
      '[ids.env] LBD 로드밸런서 이름(PW_OCTAVIA_LB_NAME)이 없습니다. INT_CON_035를 먼저 실행하세요.',
    );
  }

  await switchProject(page, projectName);
  // 생성 직후에는 기다리지 않으므로, 웹콘솔에서 VIP로 접속하기 전에 로드밸런서 프로비저닝 ACTIVE를 확인한다.
  await waitLoadBalancerReady(page, lbName, projectName);
  const vip = await readLoadBalancerVip(page, lbName, projectName);
  saveIdsEnv(IDS_KEYS.OCTAVIA_LB_VIP, vip);

  const consolePage = await openInstanceWebConsole(page, instanceName, projectName, [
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
  await captureStep(consolePage, testInfo, 'lb1-web-console-after-main');
}
