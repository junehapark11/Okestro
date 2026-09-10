import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { createInstanceSnapshot } from './08_INT_CON_023';

const TC_TITLE = 'INT_CON_023 | 인스턴스 스냅샷 생성 및 ACTIVE 검증';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(10 * 60_000);
  await runStep(TC_TITLE, async () => {
    await createInstanceSnapshot(page, testInfo);
  });
});
