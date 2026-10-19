import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { deleteMultipleVolumeResources } from './05_INT-CON-039';

const TC_TITLE = 'INT-CON-039 | 단일 인스턴스 Cinder 연결 볼륨 삭제';
const TEST_TIMEOUT_MS = 30 * 60_000;

test(TC_TITLE, async ({ page }, testInfo) => {
  test.setTimeout(TEST_TIMEOUT_MS);
  await runStep(TC_TITLE, async () => {
    await deleteMultipleVolumeResources(page, testInfo);
  });
});
