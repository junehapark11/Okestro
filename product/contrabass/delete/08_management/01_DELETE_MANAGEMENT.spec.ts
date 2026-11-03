import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { deleteManagementResources } from './01_DELETE_MANAGEMENT';

const TC_TITLE = 'INT-CON-057 | Management 생성 자원 삭제';

test(TC_TITLE, async ({ page }) => {
  test.setTimeout(15 * 60_000);
  await runStep(TC_TITLE, async () => {
    await deleteManagementResources(page);
  });
});
