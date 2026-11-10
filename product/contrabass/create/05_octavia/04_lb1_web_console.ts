import {
  type Page,
  type TestInfo,
} from '@playwright/test';

import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import {
  getIdsEnv,
  IDS_KEYS,
  saveIdsEnv,
  TEST_ENV,
} from '../../support/env';
import { waitForGuestConsoleText } from '../../support/console';
import {
  openOctaviaWebConsole,
  readLoadBalancerVip,
  waitLoadBalancerReady,
} from './octavia-ui';

// 두 응답 문구가 한 화면에 모두 있어야 한다. OCR이 W를 H로 읽거나(Helcome) 공백을 넣는 경우가 있어
// nginx 기본 페이지는 본문 문구(nginx web server, using nginx)로도 인정한다.
const ROUND_ROBIN_RESPONSES = new RegExp(
  '^(?=[\\s\\S]*Round\\s*robin\\s*LB\\s*test)'
  + '(?=[\\s\\S]*(?:[WH]e[l1I]come\\s*to\\s*nginx|nginx\\s*web\\s*server|using\\s*nginx))',
  'i',
);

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
    // 백엔드 두 대가 서로 다른 페이지를 응답한다. 두 응답이 화면에 모두 보이면 분산된 것으로 본다.
    await waitForGuestConsoleText(consolePage, ROUND_ROBIN_RESPONSES, {
      timeoutMs: 30_000,
      message: 'VIP curl 결과에 "Round robin LB test"와 "Welcome to nginx" 응답이 모두 보이지 않습니다(분산 안 됨).',
      evidenceLabel: 'octavia-round-robin-unconfirmed',
    });
    detail({ result: 'Round robin LB test·Welcome to nginx 응답 모두 확인' });
  });
}
