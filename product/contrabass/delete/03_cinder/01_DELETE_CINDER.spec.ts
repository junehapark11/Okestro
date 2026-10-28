import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { deleteCinderResources } from './01_DELETE_CINDER';

const TC_TITLE = 'INT-CON-057 | Cinder 생성 자원 삭제';

test(TC_TITLE, async ({ page }) => {
  test.setTimeout(90 * 60_000);
  await runStep(TC_TITLE, async () => {
    await deleteCinderResources(page);
  });
});
