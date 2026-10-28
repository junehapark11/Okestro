import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { mountAdditionalVolumeOnConsole } from './01_INT-CON-043';

const TC_TITLE = 'INT-CON-043 | 볼륨 백업 스케줄링을 통한 볼륨 백업 동작 확인';
const TEST_TIMEOUT_MS = 60 * 60_000;

test(TC_TITLE, async ({ page, context }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await mountAdditionalVolumeOnConsole(page, context, testInfo);
  });
});
