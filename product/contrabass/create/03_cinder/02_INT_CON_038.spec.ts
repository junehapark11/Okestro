import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { createMultiAttachResources } from './02_INT_CON_038';

const TC_TITLE = 'INT_CON_038 | 인스턴스 2대 Cinder 볼륨 다중 연결 검증';
const TEST_TIMEOUT_MS = 40 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await createMultiAttachResources(page, testInfo);
  });
});
