import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { extendInstanceBootVolume } from './05_INT_CON_017';

const TC_TITLE = 'INT-CON-017 | Cinder 부팅 볼륨 기반 인스턴스 생성 및 볼륨 확장 검증';
const TEST_TIMEOUT_MS = 45 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await extendInstanceBootVolume(page, testInfo);
  });
});
