import type {
  APIRequestContext,
  Page,
} from 'playwright-core';

import {
  normalizePortalBaseUrl,
  resolvePortalApiUrl,
} from '../../../common/env/env-config.mjs';

const PAGE_SIZE = 2_000;

type JsonRecord = Record<string, unknown>;

export type ContrabassResourceOption = {
  id: string;
  name: string;
};

export function isSuccessfulReturnCode(value: unknown): boolean {
  if (value === undefined) return true;

  const normalized = typeof value === 'string' && value.trim() !== ''
    ? Number(value)
    : value;

  return typeof normalized === 'number'
    && Number.isInteger(normalized)
    && (normalized === 0 || (normalized >= 200 && normalized < 300));
}

function asRecord(value: unknown): JsonRecord | undefined {
  return value !== null && typeof value === 'object' && !Array.isArray(value)
    ? value as JsonRecord
    : undefined;
}

function asArray(value: unknown): unknown[] {
  return Array.isArray(value) ? value : [];
}

function isDefined<T>(value: T | undefined): value is T {
  return value !== undefined;
}

function activeJsonRecord(item: unknown): JsonRecord | undefined {
  const record = asRecord(item);
  if (!record || record.deleted === true) return undefined;
  return record;
}

function jsonRecords(items: unknown[]): JsonRecord[] {
  return items.flatMap(item => {
    const record = asRecord(item);
    return record ? [record] : [];
  });
}

function stringArray(value: unknown): string[] {
  return asArray(value).flatMap(item => (typeof item === 'string' ? [item] : []));
}

function firstNonEmptyString(...values: unknown[]): string | undefined {
  return values.find((value): value is string => (
    typeof value === 'string' && value.trim() !== ''
  ));
}

function uniqueResources<T extends ContrabassResourceOption>(
  resources: T[],
): T[] {
  const seen = new Set<string>();

  return resources.filter(resource => {
    if (seen.has(resource.id)) return false;
    seen.add(resource.id);
    return true;
  });
}

function normalizeResource(
  item: unknown,
  idKeys: string[],
  nameKeys: string[],
): ContrabassResourceOption | undefined {
  const record = asRecord(item);
  if (!record) return undefined;

  const id = firstNonEmptyString(
    ...idKeys.map(key => record[key]),
  );
  if (!id) return undefined;

  return {
    id,
    name: firstNonEmptyString(
      ...nameKeys.map(key => record[key]),
    ) ?? id,
  };
}

export function parseProviders(payload: unknown): ContrabassResourceOption[] {
  const payloadRecord = asRecord(payload);
  const data = payloadRecord?.data;
  let source: unknown[];

  if (Array.isArray(data)) {
    source = data;
  } else if (Array.isArray(payload)) {
    source = payload;
  } else {
    source = [data ?? payload];
  }

  return uniqueResources(
    source
      .map(item => normalizeResource(
        item,
        ['id', 'providerId', 'uuid'],
        ['name', 'providerName', 'title'],
      ))
      .filter(isDefined),
  );
}

export function parseProjects(
  payload: unknown,
  providerId: string,
): ContrabassResourceOption[] {
  const payloadRecord = asRecord(payload);
  const data = payloadRecord?.data;
  const firstDataRecord = asRecord(asArray(data)[0]);
  const dataRecord = asRecord(data);
  const providerBranches = [
    ...asArray(firstDataRecord?.providers),
    ...asArray(dataRecord?.providers),
    ...asArray(payloadRecord?.providers),
  ];
  const selectedBranch = providerBranches.find(branch => {
    const branchRecord = asRecord(branch);
    return firstNonEmptyString(
      branchRecord?.id,
      branchRecord?.providerId,
      branchRecord?.uuid,
    ) === providerId;
  });
  const selectedBranchRecord = asRecord(selectedBranch);
  const projects = selectedBranchRecord
    ? [
      ...asArray(selectedBranchRecord.children),
      ...asArray(selectedBranchRecord.projects),
    ]
    : [];

  return uniqueResources(
    projects
      .filter(item => asRecord(item)?.isProject !== false)
      .map(item => normalizeResource(
        item,
        ['id', 'projectId', 'uuid'],
        ['name', 'projectName', 'title'],
      ))
      .filter(isDefined),
  );
}

function imageArray(payload: unknown): unknown[] {
  const payloadRecord = asRecord(payload);
  const data = payloadRecord?.data;
  const dataRecord = asRecord(data);

  if (Array.isArray(data)) return data;
  if (Array.isArray(dataRecord?.images)) return dataRecord.images;
  if (Array.isArray(payloadRecord?.content)) return payloadRecord.content;
  return asArray(payload);
}

export function parseImages(payload: unknown): ContrabassResourceOption[] {
  return uniqueResources(
    imageArray(payload)
      .map(item => normalizeResource(
        item,
        ['id', 'uuid', 'imageId', 'image_id'],
        ['name', 'displayName', 'imageName'],
      ))
      .filter(isDefined),
  );
}

function volumeTypeArray(payload: unknown): unknown[] {
  const payloadRecord = asRecord(payload);
  const data = payloadRecord?.data;
  const dataRecord = asRecord(data);

  if (Array.isArray(data)) return data;
  if (Array.isArray(dataRecord?.volumeTypes)) return dataRecord.volumeTypes;
  if (Array.isArray(dataRecord?.list)) return dataRecord.list;
  if (dataRecord?.volumeType !== undefined) return [dataRecord.volumeType];
  if (Array.isArray(payloadRecord?.volumeTypes)) return payloadRecord.volumeTypes;
  if (Array.isArray(payloadRecord?.content)) return payloadRecord.content;
  return asArray(payload);
}

export function parseVolumeTypes(payload: unknown): ContrabassResourceOption[] {
  return uniqueResources(
    volumeTypeArray(payload)
      .map(item => {
        const record = asRecord(item);
        const nested = asRecord(record?.volumeType);
        const nestedAgain = asRecord(nested?.volumeType);
        const id = firstNonEmptyString(
          record?.id,
          record?.volumeTypeId,
          nested?.id,
          nested?.volumeTypeId,
          nestedAgain?.id,
        );
        if (!id) return undefined;

        return {
          id,
          name: firstNonEmptyString(
            record?.name,
            record?.displayName,
            record?.label,
            record?.volumeTypeLabel,
            record?.typeName,
            record?.volumeTypeName,
            nested?.name,
            nested?.displayName,
            nestedAgain?.name,
          ) ?? id,
        };
      })
      .filter(isDefined),
  ).sort((left, right) => {
    const normalizeName = (name: string) => (
      name.replaceAll('*', '').replaceAll('_', '').trim().toLowerCase()
    );
    const leftIsDefault = normalizeName(left.name) === 'default';
    const rightIsDefault = normalizeName(right.name) === 'default';
    if (leftIsDefault !== rightIsDefault) return leftIsDefault ? -1 : 1;
    return left.name.localeCompare(right.name, 'ko');
  });
}

function storageBackendItems(payload: unknown): unknown[] {
  const data = asRecord(payload)?.data;

  if (Array.isArray(data)) return data;
  if (asRecord(data)) return [data];
  return asArray(payload);
}

export function parseStorageBackends(
  payload: unknown,
): ContrabassResourceOption[] {
  return storageBackendItems(payload).flatMap(item => {
    const itemRecord = asRecord(item);
    if (!itemRecord) return [];

    const capabilities = asRecord(itemRecord.capabilities);
    const protocol = firstNonEmptyString(
      capabilities?.storageProtocol,
      itemRecord.storageProtocol,
    );
    if (!protocol) return [];

    const volumeBackendName = firstNonEmptyString(
      capabilities?.volumeBackendName,
      itemRecord.volumeBackendName,
    );
    return [{
      id: volumeBackendName ?? protocol,
      name: volumeBackendName
        ? `${protocol} : ${volumeBackendName}`
        : protocol,
    }];
  });
}

export type ComputeHostOption = ContrabassResourceOption & {
  /** 호스트에서 실행 중인 VM 수(runningVms). */
  runningVms?: number;
};

function computeHostFromRecord(record: JsonRecord): ComputeHostOption | undefined {
  const name = firstNonEmptyString(asRecord(record.service)?.host, record.hypervisorHostName);
  if (!name) return undefined;

  const runningVms = Number(record.runningVms);
  return Number.isFinite(runningVms)
    ? { id: name, name, runningVms }
    : { id: name, name };
}

/** 컴퓨트 호스트 목록에서 사용 가능한(up·enabled) 호스트 이름과 실행 중 VM 수를 읽는다. */
export function parseComputeHosts(payload: unknown): ComputeHostOption[] {
  const data = asRecord(payload)?.data;
  return uniqueResources(
    jsonRecords(asArray(Array.isArray(data) ? data : payload))
      .filter(record => (
        String(record.state ?? '').toLowerCase() === 'up'
        && String(record.status ?? '').toLowerCase() === 'enabled'
      ))
      .flatMap(record => {
        const host = computeHostFromRecord(record);
        return host ? [host] : [];
      }),
  ).sort((left, right) => left.name.localeCompare(right.name));
}

export type HostServerOption = ContrabassResourceOption & {
  status?: string;
  tenantName?: string;
};

function hostServerFromRecord(record: JsonRecord): HostServerOption | undefined {
  const resource = normalizeResource(record, ['id'], ['name']);
  if (!resource) return undefined;

  const status = firstNonEmptyString(record.status);
  const tenantName = firstNonEmptyString(record.tenantName);
  return {
    ...resource,
    ...(status !== undefined ? { status } : {}),
    ...(tenantName !== undefined ? { tenantName } : {}),
  };
}

/** 인스턴스 목록에서 지정한 호스트(osExtSrvAttrHost)에 있는 인스턴스의 이름·상태·프로젝트를 읽는다. */
export function parseServersOnHost(payload: unknown, hostName: string): HostServerOption[] {
  const data = asRecord(payload)?.data;
  return uniqueResources(
    jsonRecords(asArray(Array.isArray(data) ? data : payload))
      .filter(record => firstNonEmptyString(record.osExtSrvAttrHost, record.osExtSrvAttrHypervisorHostname) === hostName)
      .flatMap(record => {
        const server = hostServerFromRecord(record);
        return server ? [server] : [];
      }),
  ).sort((left, right) => left.name.localeCompare(right.name));
}

export type HostGroupOption = ContrabassResourceOption & {
  hosts: string[];
};

/** 호스트 그룹 목록에서 삭제되지 않은 그룹의 이름과 소속 호스트를 읽는다. */
export function parseHostGroups(payload: unknown): HostGroupOption[] {
  const data = asRecord(payload)?.data;
  return asArray(Array.isArray(data) ? data : payload)
    .flatMap(item => {
      const record = activeJsonRecord(item);
      if (!record) return [];

      const resource = normalizeResource(record, ['uuid', 'id'], ['name']);
      if (!resource) return [];

      const group: HostGroupOption = {
        ...resource,
        hosts: stringArray(record.hosts),
      };
      return [group];
    });
}

/** HA 설정(Masakari 세그먼트) 목록에서 삭제되지 않은 항목의 이름을 읽는다. */
export function parseMasakariSegments(payload: unknown): ContrabassResourceOption[] {
  const data = asRecord(payload)?.data;
  return uniqueResources(
    asArray(Array.isArray(data) ? data : payload)
      .flatMap(item => {
        const record = activeJsonRecord(item);
        if (!record) return [];

        const resource = normalizeResource(record, ['uuid', 'id'], ['name']);
        return resource ? [resource] : [];
      }),
  );
}

function responseMessage(payload: unknown): string | undefined {
  const payloadRecord = asRecord(payload);
  if (!payloadRecord) return undefined;

  return firstNonEmptyString(
    payloadRecord.returnMessage,
    payloadRecord.message,
    payloadRecord.error,
  );
}

function encodeHeaderValue(value: string): string {
  return encodeURIComponent(value);
}

export class ContrabassResourceClient {
  readonly #requestContext: APIRequestContext;

  readonly #portalBaseUrl: string;

  readonly #baseHeaders: Record<string, string>;

  constructor(
    requestContext: APIRequestContext,
    accessToken: string,
    portalBaseUrl: string,
  ) {
    if (!requestContext) {
      throw new Error('[Contrabass API] API 요청 컨텍스트가 없습니다.');
    }
    if (accessToken.trim() === '') {
      throw new Error('[Contrabass API] BootFactory ACCESS_TOKEN을 찾지 못했습니다.');
    }

    this.#requestContext = requestContext;
    this.#portalBaseUrl = normalizePortalBaseUrl(portalBaseUrl);
    this.#baseHeaders = {
      Accept: 'application/json, text/plain, */*',
      'Content-Type': 'application/json',
      Authorization: `Bearer ${accessToken}`,
    };
  }

  async #get(
    path: string,
    headers: Record<string, string> = {},
    timeout = 30_000,
  ): Promise<unknown> {
    return this.#exchange('GET', path, { headers, timeout });
  }

  async #exchange(
    method: 'GET' | 'PUT' | 'DELETE',
    path: string,
    {
      headers = {},
      data,
      timeout = 30_000,
    }: {
      headers?: Record<string, string>;
      data?: unknown;
      timeout?: number;
    } = {},
  ): Promise<unknown> {
    const url = resolvePortalApiUrl(this.#portalBaseUrl, path);
    const response = await this.#requestContext[method.toLowerCase() as 'get' | 'put' | 'delete'](url, {
      headers: {
        ...this.#baseHeaders,
        ...headers,
      },
      ...(data === undefined ? {} : { data }),
      timeout,
    });
    let payload: unknown;

    try {
      payload = await response.json() as unknown;
    } catch {
      throw new Error(
        `[Contrabass API] JSON 응답을 읽지 못했습니다: ${method} ${path} (HTTP ${response.status()})`,
      );
    }

    const message = responseMessage(payload);
    if (!response.ok()) {
      throw new Error(
        `[Contrabass API] ${method} ${path} 요청 실패 (HTTP ${response.status()})${message ? `: ${message}` : ''}`,
      );
    }

    const returnCode = asRecord(payload)?.returnCode;
    if (!isSuccessfulReturnCode(returnCode)) {
      throw new Error(
        `[Contrabass API] ${method} ${path} returnCode 실패: ${String(returnCode)}${message ? ` (${message})` : ''}`,
      );
    }

    return payload;
  }

  /** 공급자·프로젝트 헤더를 붙여 /v1/contrabass/admin API를 호출한다. 잔여 자원 삭제에서 쓴다. */
  async projectRequest(
    method: 'GET' | 'PUT' | 'DELETE',
    path: string,
    provider: ContrabassResourceOption,
    project: ContrabassResourceOption,
    data?: unknown,
  ): Promise<unknown> {
    return this.#exchange(method, `/v1/contrabass/admin${path}`, {
      headers: {
        'X-Provider-Id': provider.id,
        'X-Provider-Name': encodeHeaderValue(provider.name),
        'X-Project-Id': project.id,
        'X-Project-Name': encodeHeaderValue(project.name),
      },
      data,
      timeout: 60_000,
    });
  }

  /** 로그인한 사용자의 시작 화면을 선택한 공급자·프로젝트로 저장한다. */
  async setFirstPage(
    provider: ContrabassResourceOption,
    project: ContrabassResourceOption,
  ): Promise<void> {
    await this.#exchange('PUT', '/v1/bootfactory/api/user/first-page', {
      data: {
        solutionType: 'CONTRABASS',
        firstProviderId: provider.id,
        firstProviderName: provider.name,
        firstProviderType: 'resource.contrabass.provider',
        firstTenantId: project.id,
        firstTenantName: project.name,
        firstTenantType: 'resource.contrabass.project',
      },
    });
  }

  async listProviders(): Promise<ContrabassResourceOption[]> {
    const payload = await this.#get(
      '/v1/contrabass/admin/infra/provider',
    );
    return parseProviders(payload);
  }

  async listProjects(
    provider: ContrabassResourceOption,
  ): Promise<ContrabassResourceOption[]> {
    const payload = await this.#get(
      `/v1/contrabass/admin/provider/projects?page=0&size=${PAGE_SIZE}`,
      {
        'X-Provider-Id': provider.id,
        'X-Provider-Name': encodeHeaderValue(provider.name),
      },
    );
    return parseProjects(payload, provider.id);
  }

  async listImages(
    provider: ContrabassResourceOption,
    project: ContrabassResourceOption,
  ): Promise<ContrabassResourceOption[]> {
    const payload = await this.#get(
      `/v1/contrabass/admin/compute/images?size=${PAGE_SIZE}&page=0`,
      {
        'X-Provider-Id': provider.id,
        'X-Provider-Name': encodeHeaderValue(provider.name),
        'X-Project-Id': project.id,
        'X-Project-Name': encodeHeaderValue(project.name),
      },
    );
    return parseImages(payload);
  }

  async listVolumeTypes(
    provider: ContrabassResourceOption,
    project: ContrabassResourceOption,
  ): Promise<ContrabassResourceOption[]> {
    const payload = await this.#get(
      `/v1/contrabass/admin/block-storage/volumes/volume-type?size=${PAGE_SIZE}&page=0`,
      {
        'X-Provider-Id': provider.id,
        'X-Provider-Name': encodeHeaderValue(provider.name),
        'X-Project-Id': project.id,
        'X-Project-Name': encodeHeaderValue(project.name),
      },
    );
    return parseVolumeTypes(payload);
  }

  async listComputeHosts(
    provider: ContrabassResourceOption,
    project: ContrabassResourceOption,
  ): Promise<ComputeHostOption[]> {
    // 콘솔과 같이 공급자·프로젝트 헤더를 모두 보내야 400 없이 응답한다.
    const payload = await this.#get(
      `/v1/contrabass/admin/compute/hypervisors/host?providerId=${encodeURIComponent(provider.id)}&page=0&size=${PAGE_SIZE}`,
      {
        'X-Provider-Id': provider.id,
        'X-Provider-Name': encodeHeaderValue(provider.name),
        'X-Project-Id': project.id,
        'X-Project-Name': encodeHeaderValue(project.name),
      },
    );
    return parseComputeHosts(payload);
  }

  /**
   * 지정한 프로젝트에서 호스트에 있는 인스턴스를 조회한다.
   * 프로젝트 헤더를 비우면 0개, 빼면 400이 나므로 프로젝트는 반드시 지정한다.
   */
  async listServersOnHost(
    provider: ContrabassResourceOption,
    hostName: string,
    project: ContrabassResourceOption,
  ): Promise<HostServerOption[]> {
    const payload = await this.#get(
      `/v1/contrabass/admin/compute/servers?size=${PAGE_SIZE}&page=0`,
      {
        'X-Provider-Id': provider.id,
        'X-Provider-Name': encodeHeaderValue(provider.name),
        'X-Project-Id': project.id,
        'X-Project-Name': encodeHeaderValue(project.name),
      },
    );
    return parseServersOnHost(payload, hostName);
  }

  /** 호스트 그룹 목록. 콘솔 관리 > 호스트 그룹 화면이 쓰는 GET /compute/hosts 응답이다. */
  async listHostGroups(
    provider: ContrabassResourceOption,
    project: ContrabassResourceOption,
  ): Promise<HostGroupOption[]> {
    const payload = await this.#get(
      `/v1/contrabass/admin/compute/hosts?size=${PAGE_SIZE}&page=0`,
      {
        'X-Provider-Id': provider.id,
        'X-Provider-Name': encodeHeaderValue(provider.name),
        'X-Project-Id': project.id,
        'X-Project-Name': encodeHeaderValue(project.name),
      },
    );
    return parseHostGroups(payload);
  }

  async listMasakariSegments(
    provider: ContrabassResourceOption,
    project: ContrabassResourceOption,
  ): Promise<ContrabassResourceOption[]> {
    const payload = await this.#get(
      `/v1/contrabass/admin/masakari/segments?size=${PAGE_SIZE}&page=0`,
      {
        'X-Provider-Id': provider.id,
        'X-Provider-Name': encodeHeaderValue(provider.name),
        'X-Project-Id': project.id,
        'X-Project-Name': encodeHeaderValue(project.name),
      },
    );
    return parseMasakariSegments(payload);
  }

  async listStorageBackends(
    project: ContrabassResourceOption,
  ): Promise<ContrabassResourceOption[]> {
    const payload = await this.#get(
      `/v1/contrabass/admin/block-storage/storage-back-end?size=${PAGE_SIZE}&page=0`,
      {
        'X-Project-Id': project.id,
      },
    );
    return parseStorageBackends(payload);
  }
}

async function findBootFactoryAccessToken(page: Page): Promise<string | undefined> {
  const localStorageToken = await page.evaluate(() => (
    window.localStorage.getItem('BF_AT')
  )).catch(() => null);
  if (localStorageToken) return localStorageToken;

  const cookies = await page.context().cookies();
  return cookies.find(cookie => cookie.name === 'accessToken')?.value;
}

export async function waitForBootFactoryAccessToken(
  page: Page,
  timeout: number,
): Promise<void> {
  const deadline = Date.now() + timeout;

  while (Date.now() < deadline) {
    if (await findBootFactoryAccessToken(page)) return;
    await page.waitForTimeout(250);
  }

  throw new Error(
    `[Contrabass API] 로그인 후 ${timeout}ms 안에 BootFactory ACCESS_TOKEN을 찾지 못했습니다.`,
  );
}

export async function readBootFactoryAccessToken(page: Page): Promise<string> {
  const token = await findBootFactoryAccessToken(page);

  if (!token) {
    throw new Error(
      '[Contrabass API] 로그인 후 BootFactory ACCESS_TOKEN을 찾지 못했습니다.',
    );
  }

  return token;
}
