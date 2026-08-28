import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { createVolumeType } from './02_INT_CON_007';

test('INT_CON_007: 볼륨 타입 생성 및 백엔드 연동 정보 검증', async ({ page }, testInfo) => {
  test.setTimeout(240_000);
  await runStep('INT_CON_007 | 볼륨 타입 생성 및 백엔드 연동 정보 검증', async () => {
    await createVolumeType(page, testInfo);
  });
});
