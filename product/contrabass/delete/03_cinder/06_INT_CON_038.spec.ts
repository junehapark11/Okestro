import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { deleteMultiAttachResources } from './06_INT_CON_038';

const TC_TITLE = 'INT_CON_038 | 다중 연결 Cinder 볼륨 및 인스턴스 삭제';
const TEST_TIMEOUT_MS = 30 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await deleteMultiAttachResources(page, testInfo);
  });
});
