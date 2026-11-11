import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { deleteSslResources } from './01_INT-CON-057';

const TC_TITLE = 'INT-CON-057 | SSL 로드밸런서·인증서 및 전용 인스턴스 UI 삭제';

test(TC_TITLE, async ({ page }) => {
  test.setTimeout(15 * 60_000);
  await runStep(TC_TITLE, async () => {
    await deleteSslResources(page);
  });
});
