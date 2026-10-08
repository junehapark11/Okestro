import {
  test,
} from '../../../../common/fixtures';

import {
  deleteBqaResources,
} from './delete';

import {
  ensureViolaCluster,
} from '../utils';

test.use({
  ignoreHTTPSErrors: true,
});

test(
  'Viola 리소스 삭제',
  async ({ page }) => {
    test.setTimeout(1_200_000);
    await ensureViolaCluster(page);
    await deleteBqaResources(page);
  },
);
