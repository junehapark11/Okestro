import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { createVolumeGroupResources } from './09_INT_CON_037';

test('INT_CON_037: 볼륨 그룹 타입 및 볼륨 그룹 생성 검증', async ({ page }, testInfo) => {
  test.setTimeout(5 * 60_000);
  await runStep('INT_CON_037 | 볼륨 그룹 타입 및 볼륨 그룹 생성 검증', async () => {
    await createVolumeGroupResources(page, testInfo);
  });
});
