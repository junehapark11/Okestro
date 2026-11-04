import {
  type BrowserContext,
  type Page,
  type TestInfo,
} from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import {
  generateResourceName,
  IDS_KEYS,
  requireIdsEnv,
  saveIdsEnv,
  TEST_ENV,
} from '../../support/env';
import {
  ManagementPage,
  THRESHOLD_ALARM_SETTINGS,
} from '../../support/management';
import { createNovaInstance } from '../../support/nova-instance';
import {
  loginGuestConsole,
  openInstanceWebConsole,
  runGuestConsoleCommands,
} from '../../support/console';
import { withCloudViewHandlerSuspended } from '../../ui/screen';

const STRESS_WAIT_MS = (THRESHOLD_ALARM_SETTINGS.durationMinutes + 1) * 60_000;
const STRESS_TIMEOUT_SEC = (THRESHOLD_ALARM_SETTINGS.durationMinutes + 1) * 60;

export async function createThresholdAlarmAndWatchCloudView(
  page: Page,
  context: BrowserContext,
  testInfo: TestInfo,
): Promise<void> {
  if (!TEST_ENV.guestUsername || !TEST_ENV.guestPassword) {
    throw new Error('INT-CON-062 실행에는 VM_TEST_USERNAME과 VM_TEST_PW가 필요합니다.');
  }

  const management = new ManagementPage(page);
  const alarm = await management.createThresholdAlarm(generateResourceName('alarm'));
  saveIdsEnv(IDS_KEYS.THRESHOLD_ALARM_NAME, alarm.name);
  saveIdsEnv(IDS_KEYS.THRESHOLD_ALARM_CREATED, alarm.created ? 'true' : 'false');
  await captureStep(page, testInfo, 'INT-CON-062-01-알람생성');

  const instanceName = generateResourceName('vm-alarm');
  const instanceRow = await createNovaInstance(page, {
    role: 'DHCP',
    name: instanceName,
    description: 'BQA Test Threshold Alarm Instance',
    idsKey: IDS_KEYS.THRESHOLD_ALARM_INSTANCE_NAME,
    flavorName: requireIdsEnv(IDS_KEYS.FLAVOR_NAME),
    networkName: requireIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME),
    toggleKeypairName: requireIdsEnv(IDS_KEYS.KEYPAIR_NAME),
  });
  await captureStep(page, testInfo, 'INT-CON-062-02-인스턴스생성');
  const consolePage = await openInstanceWebConsole(
    page,
    context,
    instanceName,
    instanceRow,
  );
  try {
    await loginGuestConsole(
      consolePage,
      TEST_ENV.guestUsername,
      TEST_ENV.guestPassword,
    );
    await runGuestConsoleCommands(consolePage, [
      `nohup stress-ng --cpu 4 --timeout ${STRESS_TIMEOUT_SEC} >/tmp/pw-stress-ng.log 2>&1 &`,
    ]);
    await captureStep(consolePage, testInfo, 'INT-CON-062-03-웹콘솔부하');
  } finally {
    await consolePage.close().catch(() => undefined);
  }

  await page.waitForTimeout(STRESS_WAIT_MS);
  // 자동 닫기가 켜져 있으면 패널을 연 직후 첫 확인에서 닫혀 버리므로, 패널을 쓰는 동안만 끈다.
  const alarmCenterPage = await withCloudViewHandlerSuspended(page, async () => {
    await management.ensureCloudViewPanel();
    await captureStep(page, testInfo, 'INT-CON-062-04-CloudView');
    return management.openAlarmCenterFromCloudView(context);
  });
  try {
    await withCloudViewHandlerSuspended(page, async () => {
      await management.closeCloudViewPanel(alarmCenterPage);
      if (alarmCenterPage !== page) {
        await management.closeCloudViewPanel(page);
      }
    });
    await management.searchAlarmCenterByPolicy(alarmCenterPage, alarm.name);
    await captureStep(alarmCenterPage, testInfo, 'INT-CON-062-05-알림센터');
  } finally {
    if (alarmCenterPage !== page) {
      await alarmCenterPage.close().catch(() => undefined);
    }
  }
}
