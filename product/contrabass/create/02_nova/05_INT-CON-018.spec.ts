import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { verifySnapshotSchedule } from './05_INT-CON-018';

const TC_TITLE = 'INT-CON-018 | 인스턴스 스냅샷 스케줄 및 자동 생성 검증';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(25 * 60_000);
  await runStep(TC_TITLE, async () => {
    await verifySnapshotSchedule(page, testInfo);
  });
});
