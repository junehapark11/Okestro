import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { createQosVolumeResources } from './01_INT_CON_041';

const TC_TITLE = 'INT_CON_041 | Cinder QoS Specs 생성 및 인스턴스 2대 생성 검증';
const TEST_TIMEOUT_MS = 60 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await createQosVolumeResources(page, testInfo);
  });
});
