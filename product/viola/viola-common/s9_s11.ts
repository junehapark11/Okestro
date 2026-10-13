/* HARBOR_URL 호스트를 뽑아 process.env.IMAGE_REGISTRY에 넣습니다. */
export function setImageRegistryFromHarborUrl() {
  const harborUrl = process.env.HARBOR_URL?.trim() ?? '';
  const withoutScheme = harborUrl
    .replace(/\/+$/, '')
    .replace(/^https?:\/\//i, '');
  const registry = withoutScheme.split('/')[0] ?? '';

  if (!registry) {
    throw new Error(
      'IMAGE_REGISTRY를 만들 수 없습니다. .env의 HARBOR_URL을 확인해주세요',
    );
  }

  process.env.IMAGE_REGISTRY = registry;
  console.log(`[S9/S11] IMAGE_REGISTRY(HARBOR_URL): ${registry}`);

  return registry;
}

/* 환경설정에서 선택한 STORAGE_CLASS_NAME을 반환합니다. */
export function getStorageClassName() {
  const storageClassName = process.env.STORAGE_CLASS_NAME?.trim();

  if (!storageClassName) {
    throw new Error(
      '.env에 STORAGE_CLASS_NAME이 없습니다. VIOLA 환경설정에서 StorageClass를 선택해주세요',
    );
  }

  return storageClassName;
}
