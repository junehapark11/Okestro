import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { createIncrementalVolumeBackup } from './02_INT-CON-044';

const TC_TITLE = 'INT-CON-044 | 증분 백업 및 스토리지 마이그레이션 확인 (증분 백업까지)';
const TEST_TIMEOUT_MS = 60 * 60_000;

test(TC_TITLE, async ({ page, context }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await createIncrementalVolumeBackup(page, context, testInfo);
  });
});
