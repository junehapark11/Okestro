import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { deleteQosVolumeTypeResources } from './03_INT_CON_041';

const TC_TITLE = 'INT_CON_041 | Cinder QoS 연결 해제 및 볼륨 타입·QoS Specs 삭제';
const TEST_TIMEOUT_MS = 30 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await deleteQosVolumeTypeResources(page, testInfo);
  });
});
