import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { createMultipleAttachedVolumes } from './03_INT_CON_039';

const TC_TITLE = 'INT_CON_039 | 단일 인스턴스 Cinder 볼륨 2개 연결 검증';
const TEST_TIMEOUT_MS = 45 * 60_000;

test(TC_TITLE, async ({ page, context }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await createMultipleAttachedVolumes(page, context, testInfo);
  });
});
