import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { captureMasakariScreens } from './01_INT-CON-054';

const TC_TITLE = 'INT-CON-054 | HA 클러스터 구성 및 호스트 장애 시 자동 복구(Evacuation) 동작 확인 (구성 화면 확인까지)';
const TEST_TIMEOUT_MS = 10 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await captureMasakariScreens(page, testInfo);
  });
});
