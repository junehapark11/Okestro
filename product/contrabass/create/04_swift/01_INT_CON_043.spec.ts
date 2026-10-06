import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { mountAdditionalVolumeOnConsole } from './01_INT_CON_043';

const TC_TITLE = 'INT-CON-043 | 추가 볼륨 연결 및 마운트 검증';
const TEST_TIMEOUT_MS = 60 * 60_000;

test(TC_TITLE, async ({ page, context }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await mountAdditionalVolumeOnConsole(page, context, testInfo);
  });
});
