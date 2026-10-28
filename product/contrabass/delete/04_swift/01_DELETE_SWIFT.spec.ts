import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { deleteSwiftResources } from './01_DELETE_SWIFT';

const TC_TITLE = 'INT-CON-057 | Swift 생성 자원 삭제';

test(TC_TITLE, async ({ page }) => {
  test.setTimeout(90 * 60_000);
  await runStep(TC_TITLE, async () => {
    await deleteSwiftResources(page);
  });
});
