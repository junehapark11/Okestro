import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { createQosVolumeResources } from './05_INT-CON-041';

const TC_TITLE = 'INT-CON-041 | Cinder QoS Specs 생성 및 볼륨 타입 연결 검증';
const TEST_TIMEOUT_MS = 90 * 60_000;

test(TC_TITLE, async ({ page, context }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await createQosVolumeResources(page, context, testInfo);
  });
});
