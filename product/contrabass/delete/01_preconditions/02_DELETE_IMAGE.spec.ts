import { test } from '../../fixtures';
import { deleteUploadedImages } from './02_DELETE_IMAGE';

// 런처 이미지 메뉴에서만 실행한다. 제목은 launcher/config.mjs의 --grep-invert 값과 맞춘다.
test.describe('업로드 이미지 UI 삭제', () => {
  test('업로드 이미지 삭제', async ({ page }) => {
    test.setTimeout(30 * 60_000);
    await deleteUploadedImages(page);
  });
});
