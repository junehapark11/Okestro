import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { checkEngineConnectionFailure } from './09_INT-CON-065';

const TC_TITLE = 'INT-CON-065 | CONTRABASS 엔진 Mole 잘못된 IP 연결 확인 실패 시 연결 버튼 활성 확인';
const TEST_TIMEOUT_MS = 5 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await checkEngineConnectionFailure(page, testInfo);
  });
});
