import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { deleteKeystoneResources } from './01_DELETE_KEYSTONE';

const TC_TITLE = 'INT-CON-057 | Keystone 쿼터 테스트 자원 삭제';

test(TC_TITLE, async ({ page }) => {
  test.setTimeout(20 * 60_000);
  await runStep(TC_TITLE, async () => {
    await deleteKeystoneResources(page);
  });
});
