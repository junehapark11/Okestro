import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { deleteNovaResources } from './01_DELETE_NOVA';

const TC_TITLE = 'INT_CON_057 | Nova 생성 자원 UI 삭제 및 사전조건 보존';

test(TC_TITLE, async ({ page }) => {
  test.setTimeout(30 * 60_000);
  await runStep(TC_TITLE, async () => {
    await deleteNovaResources(page);
  });
});
