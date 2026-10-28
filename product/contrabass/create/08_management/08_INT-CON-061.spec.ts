import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { captureControllerHostBackup } from './08_INT-CON-061';

const TC_TITLE = 'INT-CON-061 | [3.0.6] 호스트 설정 백업 실행 및 이력 내 백업 실패 사유 출력 정합성 검증 (백업 설정 화면 확인까지)';
const TEST_TIMEOUT_MS = 5 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await captureControllerHostBackup(page, testInfo);
  });
});
