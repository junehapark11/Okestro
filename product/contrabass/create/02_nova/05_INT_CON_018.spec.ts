import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { verifySnapshotSchedule } from './05_INT_CON_018';

const TC_TITLE = 'INT_CON_018 | 인스턴스 스냅샷 스케줄 및 자동 생성 검증';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(15 * 60_000);
  await runStep(TC_TITLE, async () => {
    await verifySnapshotSchedule(page, testInfo);
  });
});
