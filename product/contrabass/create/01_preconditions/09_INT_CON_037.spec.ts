import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { createVolumeGroupResources } from './09_INT_CON_037';

const TC_TITLE = 'INT_CON_037 | 볼륨 그룹 타입 및 볼륨 그룹 생성 검증';

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(5 * 60_000);
  await runStep(TC_TITLE, async () => {
    await createVolumeGroupResources(page, testInfo);
  });
});
