import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { deleteOctaviaResources } from './01_DELETE_OCTAVIA';

const TC_TITLE = 'INT-CON-057 | Octavia 생성 자원 삭제';

test(TC_TITLE, async ({ page }) => {
  test.setTimeout(30 * 60_000);
  await runStep(TC_TITLE, async () => {
    await deleteOctaviaResources(page);
  });
});
