import { type APIRequestContext, type Page } from '@playwright/test';
import { isSuccessfulReturnCode } from './api-response';

type JsonRecord = Record<string, unknown>;

export class ContrabassApi {
  private constructor(
    private readonly request: APIRequestContext,
    private readonly baseUrl: string,
    private readonly headers: Record<string, string>,
  ) {}

  static async fromPage(page: Page): Promise<ContrabassApi> {
    const apiRequest = page.waitForRequest(
      request => /\/v1\/contrabass\/(?:api|admin)\//.test(request.url()),
      { timeout: 30_000 },
    );
    await page.reload({ waitUntil: 'domcontentloaded' });
    const observed = await apiRequest;
    const markerMatch = observed.url().match(/\/v1\/contrabass\/(?:api|admin)/);
    if (!markerMatch || markerMatch.index === undefined) {
      throw new Error(`Contrabass API base URL을 확인할 수 없습니다: ${observed.url()}`);
    }

    const observedHeaders = await observed.allHeaders();
    const headers: Record<string, string> = {};
    for (const name of ['authorization', 'x-project-id', 'x-provider-id']) {
      if (observedHeaders[name]) headers[name] = observedHeaders[name];
    }
    if (!headers.authorization) throw new Error('브라우저 요청에서 Authorization 헤더를 찾을 수 없습니다.');
    return new ContrabassApi(page.request, observed.url().slice(0, markerMatch.index + markerMatch[0].length), headers);
  }

  get projectId(): string {
    const value = this.headers['x-project-id'];
    if (!value) throw new Error('브라우저 요청에서 X-Project-Id 헤더를 찾을 수 없습니다.');
    return value;
  }

  get providerId(): string {
    const value = this.headers['x-provider-id'];
    if (!value) throw new Error('브라우저 요청에서 X-Provider-Id 헤더를 찾을 수 없습니다.');
    return value;
  }

  async get(path: string, params?: Record<string, string | number | boolean>): Promise<JsonRecord> {
    const response = await this.request.get(`${this.baseUrl}${path}`, { headers: this.headers, params });
    return this.readResponse(response.status(), response.text());
  }

  async findByName(path: string, name: string): Promise<JsonRecord> {
    const payload = await this.get(path, { page: 0, size: 200, search: name });
    const matches: JsonRecord[] = [];
    const visit = (value: unknown): void => {
      if (Array.isArray(value)) return value.forEach(visit);
      if (!value || typeof value !== 'object') return;
      const record = value as JsonRecord;
      if (record.name === name) matches.push(record);
      Object.values(record).forEach(visit);
    };
    visit(payload);
    if (matches.length !== 1) {
      throw new Error(`${path}에서 이름이 "${name}"인 자원을 하나로 식별하지 못했습니다 (검색 결과 ${matches.length}건).`);
    }
    return matches[0];
  }

  async findAllByField(path: string, keys: string[], expected: string): Promise<JsonRecord[]> {
    const payload = await this.get(path, { page: 0, size: 200 });
    const matches: JsonRecord[] = [];
    const ids = new Set<string>();
    const visit = (value: unknown): void => {
      if (Array.isArray(value)) return value.forEach(visit);
      if (!value || typeof value !== 'object') return;
      const record = value as JsonRecord;
      if (keys.some(key => String(record[key] ?? '') === expected)) {
        const id = String(record.id ?? record.uuid ?? '');
        if (id && !ids.has(id)) {
          ids.add(id);
          matches.push(record);
        }
      }
      Object.values(record).forEach(visit);
    };
    visit(payload);
    return matches;
  }

  private async readResponse(status: number, textPromise: Promise<string>): Promise<JsonRecord> {
    const text = await textPromise;
    let payload: JsonRecord;
    try {
      payload = JSON.parse(text) as JsonRecord;
    } catch {
      throw new Error(`Contrabass API가 JSON이 아닌 응답을 반환했습니다 (HTTP ${status}): ${text.slice(0, 500)}`);
    }
    if (status < 200 || status >= 300) {
      throw new Error(`Contrabass API 요청 실패 (HTTP ${status}): ${JSON.stringify(payload)}`);
    }
    const returnCode = payload.returnCode;
    if (!isSuccessfulReturnCode(returnCode)) {
      throw new Error(`Contrabass API returnCode 오류: ${JSON.stringify(payload)}`);
    }
    return payload;
  }
}

export function extractId(payload: JsonRecord, label: string): string {
  const queue: unknown[] = [payload];
  while (queue.length) {
    const value = queue.shift();
    if (Array.isArray(value)) {
      queue.push(...value);
    } else if (value && typeof value === 'object') {
      const record = value as JsonRecord;
      if (typeof record.id === 'string' && record.id) return record.id;
      queue.push(...Object.values(record));
    }
  }
  throw new Error(`${label} 응답에서 ID를 찾을 수 없습니다: ${JSON.stringify(payload)}`);
}
