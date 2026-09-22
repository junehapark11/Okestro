import {
  type Page,
  type TestInfo,
} from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import {
  getIdsEnv,
  IDS_KEYS,
  requireIdsEnv,
} from '../../support/env';
import { switchProject } from '../../utils';
import {
  openInstanceWebConsole,
} from './octavia-ui';

export async function openScaleInstanceWebConsole(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const projectName = requireIdsEnv(IDS_KEYS.PROJECT_NAME);
  const instanceName = getIdsEnv(IDS_KEYS.OCTAVIA_INSTANCE3_NAME);
  if (!instanceName) {
    throw new Error(
      '[ids.env] scale 인스턴스 이름(PW_OCTAVIA_INSTANCE3_NAME)이 없습니다. INT_CON_036으로 인스턴스를 먼저 만드세요.',
    );
  }

  await switchProject(page, projectName);
  const consolePage = await openInstanceWebConsole(page, instanceName, projectName);
  await captureStep(consolePage, testInfo, 'scale-web-console-after-main');
}
