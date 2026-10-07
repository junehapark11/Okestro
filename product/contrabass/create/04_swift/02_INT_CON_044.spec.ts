import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { createIncrementalVolumeBackup } from './02_INT_CON_044';

const TC_TITLE = 'INT-CON-044 | 추가 볼륨 연결 후 증분 백업 스케줄 생성';
const TEST_TIMEOUT_MS = 60 * 60_000;

test(TC_TITLE, async ({ page, context }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await createIncrementalVolumeBackup(page, context, testInfo);
  });
});
