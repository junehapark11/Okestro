import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { restoreInstanceFromRootSnapshot } from './04_INT_CON_040';

const TC_TITLE = 'INT_CON_040 | Cinder 루트 볼륨 스냅샷 인스턴스 복원 검증';
const TEST_TIMEOUT_MS = 60 * 60_000;

test(TC_TITLE, async ({ page, context }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await restoreInstanceFromRootSnapshot(page, context, testInfo);
  });
});
