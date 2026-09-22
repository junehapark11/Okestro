import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { createInstanceSnapshot } from './08_INT_CON_023';

const TC_TITLE = 'INT_CON_023 | 인스턴스 스냅샷 생성 및 스냅샷 인스턴스 복원 검증';

test(TC_TITLE, async ({ page, context }, testInfo) => {
  test.setTimeout(30 * 60_000);
  await runStep(TC_TITLE, async () => {
    await createInstanceSnapshot(page, context, testInfo);
  });
});
