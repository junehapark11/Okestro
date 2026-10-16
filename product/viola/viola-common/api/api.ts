import {
  type APIRequestContext,
  type Page,
} from '@playwright/test';

import {
  getClusterName,
} from '../utils';

const API_TIMEOUT = 30_000;
const CLUSTERS_PATH = '/v1/viola/admin/v2/k8s/management/clusters';
const STORAGE_CLASS_PATH = '/v1/viola/admin/v1/k8s/multi-cluster/storage-class';

type JsonRecord = Record<string, unknown>;

export type ViolaStorageClass = {
  name: string;
  provisioner: string;
  reclaimPolicy: string;
  volumeBindingMode: string;
};

function asRecord(value: unknown): JsonRecord | undefined {
  return value !== null && typeof value === 'object' && !Array.isArray(value)
    ? value as JsonRecord
    : undefined;
}

function textValue(value: unknown) {
  return typeof value === 'string' && value.trim() !== ''
    ? value.trim()
    : '';
}

function field(record: JsonRecord | undefined, keys: string[]) {
  for (const key of keys) {
    const value = textValue(record?.[key]);
    if (value) {
      return value;
    }
  }

  return '';
}

function headerValue(value: string) {
  return /[^\u0000-\u00ff]/.test(value)
    ? encodeURIComponent(value)
    : value;
}

function asList(payload: unknown): unknown[] {
  const root = asRecord(payload);
  const data = root?.data ?? payload;

  if (Array.isArray(data)) {
    return data;
  }

  const record = asRecord(data);
  if (!record) {
    return [];
  }

  if (Array.isArray(record.list)) {
    return record.list;
  }

  if (Array.isArray(record.content)) {
    return record.content;
  }

  if (Array.isArray(record.data)) {
    return record.data;
  }

  if (Array.isArray(record.items)) {
    return record.items;
  }

  return Object.values(record);
}

async function findAccessToken(page: Page) {
  const localStorageToken = await page.evaluate(() => (
    window.localStorage.getItem('BF_AT')
  )).catch(() => null);

  if (localStorageToken) {
    return localStorageToken;
  }

  const cookies = await page.context().cookies();
  return cookies.find(cookie => cookie.name === 'accessToken')?.value;
}

async function violaGet(
  request: APIRequestContext,
  path: string,
  token: string,
  headers: Record<string, string> = {},
) {
  const response = await request.get(path, {
    headers: {
      Accept: 'application/json, text/plain, */*',
      Authorization: `Bearer ${token}`,
      ...headers,
    },
    timeout: API_TIMEOUT,
  });
  const body = await response.text();
  let payload: unknown = {};

  try {
    payload = body ? JSON.parse(body) : {};
  } catch {
    throw new Error(
      `Viola API JSON 응답을 읽지 못했습니다: GET ${path} (HTTP ${response.status()})`,
    );
  }

  const message = textValue(asRecord(payload)?.message);
  if (!response.ok() || asRecord(payload)?.success === false) {
    throw new Error(
      `Viola API 요청 실패: GET ${path} (HTTP ${response.status()})${message ? `: ${message}` : ''}`,
    );
  }

  return payload;
}

async function resolveClusterProvider(
  page: Page,
  token: string,
  clusterName = getClusterName(),
) {
  const payload = await violaGet(
    page.request,
    CLUSTERS_PATH,
    token,
  );

  for (const item of asList(payload)) {
    const record = asRecord(item);
    const name = field(record, ['clusterName', 'name']);
    const id = field(record, ['providerId', 'id', 'clusterId']);

    if (name === clusterName && id) {
      return {
        id,
        name,
      };
    }
  }

  throw new Error(
    `Viola API에서 클러스터 "${clusterName}"를 찾지 못했습니다`,
  );
}

function parseStorageClass(item: unknown): ViolaStorageClass | undefined {
  const record = asRecord(item);
  if (!record) {
    return undefined;
  }

  const nested = asRecord(record.value) ?? asRecord(record.data) ?? record;
  const name = field(nested, ['name'])
    || field(asRecord(nested.metadata), ['name']);

  if (!name) {
    return undefined;
  }

  return {
    name,
    provisioner: field(nested, ['provisioner']),
    reclaimPolicy: field(nested, ['reclaimPolicy']),
    volumeBindingMode: field(nested, ['volumeBindingMode']),
  };
}

function scoreStorageClass(item: ViolaStorageClass) {
  const provisioner = item.provisioner.toLowerCase();

  if (provisioner.includes('nfs.csi') || provisioner.includes('csi.nfs')) {
    return 300;
  }

  if (provisioner.includes('csi')) {
    return 200;
  }

  if (provisioner.includes('nfs')) {
    return 100;
  }

  return 0;
}

/* BootFactory 세션으로 StorageClass 목록을 조회합니다. */
export async function listStorageClasses(
  page: Page,
): Promise<ViolaStorageClass[]> {
  const token = await findAccessToken(page);

  if (!token) {
    throw new Error(
      'StorageClass API 조회에 필요한 ACCESS_TOKEN을 찾지 못했습니다',
    );
  }

  const cluster = await resolveClusterProvider(page, token);
  const payload = await violaGet(
    page.request,
    STORAGE_CLASS_PATH,
    token,
    {
      'X-Provider-Id': cluster.id,
      'X-Provider-Name': headerValue(cluster.name),
    },
  );

  const classes = asList(payload)
    .map(parseStorageClass)
    .filter((item): item is ViolaStorageClass => Boolean(item));

  const unique = new Map<string, ViolaStorageClass>();
  for (const item of classes) {
    unique.set(item.name, item);
  }

  return [...unique.values()].sort((left, right) => (
    scoreStorageClass(right) - scoreStorageClass(left)
    || left.name.localeCompare(right.name)
  ));
}
