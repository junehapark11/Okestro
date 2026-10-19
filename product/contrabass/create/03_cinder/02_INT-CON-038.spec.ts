import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { createMultiAttachResources } from './02_INT-CON-038';

const TC_TITLE = 'INT-CON-038 | 인스턴스 2대 생성 및 Cinder 볼륨 다중 연결 검증';
const TEST_TIMEOUT_MS = 60 * 60_000;

test(TC_TITLE, async ({ page, context }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await createMultiAttachResources(page, context, testInfo);
  });
});
