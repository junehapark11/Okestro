import * as fs from 'fs';
import * as path from 'path';

const pad2 = (value: number) => String(value).padStart(2, '0');

/** YYMMDDHHMMSS — 리포트 RUN_STAMP와 동일 형식 */
export function formatResourceRunStamp(date = new Date()): string {
  const d = date;
  return [
    String(d.getFullYear()).slice(-2),
    pad2(d.getMonth() + 1),
    pad2(d.getDate()),
    pad2(d.getHours()),
    pad2(d.getMinutes()),
    pad2(d.getSeconds()),
  ].join('');
}

/** @deprecated generateResourceName은 resourceNameTimestampSuffix를 사용합니다 */
export const getTimestampString = () => formatResourceRunStamp().slice(0, 10);

let resourceNameStamp: string | undefined;

/**
 * 한 번의 Playwright 실행(또는 run.mjs 시나리오) 안에서 자원 이름 접미사를 고정합니다.
 * RUN_STAMP(ensureRunStamp / run.mjs)가 있으면 그 값을 쓰고, 없으면 최초 1회만 현재 시각을 고정합니다.
 */
export function resourceNameTimestampSuffix(): string {
  if (resourceNameStamp) return resourceNameStamp;

  const fromEnv = process.env.RUN_STAMP?.trim();
  if (fromEnv && /^\d{10,12}$/.test(fromEnv)) {
    resourceNameStamp = fromEnv;
    return resourceNameStamp;
  }

  resourceNameStamp = formatResourceRunStamp();
  return resourceNameStamp;
}

// 필수 환경 변수가 지정되지 않았을 경우 명시적 오류 발생
const getRequiredEnv = (key: string): string => {
  const val = process.env[key];
  if (!val) {
    throw new Error(`[환경 변수 오류] 필수 환경 변수 "${key}"가 .env 또는 시스템에 설정되지 않았습니다.`);
  }
  return val;
};

const getRequiredTrimmedEnv = (key: string): string => {
  const value = getRequiredEnv(key).trim();
  if (!value) throw new Error(`[환경 변수 오류] 필수 환경 변수 "${key}"는 공백일 수 없습니다.`);
  return value;
};

export const TEST_ENV = {
  providerName: process.env.PROVIDER_NAME?.trim() || undefined,
  resourcePrefix: process.env.RESOURCE_PREFIX || 'QA-',
  projectName: getRequiredTrimmedEnv('PROJECT_NAME'),
  imageName: getRequiredEnv('IMAGE_NAME'),
  volumeTypeName: process.env.VOLUME_TYPE_NAME?.trim() || undefined,
  // 게스트 VM 웹콘솔 계정은 테스트 이미지 기준 root/cloud1234로 고정한다(런처 설정 없음).
  guestUsername: 'root',
  guestPassword: 'cloud1234',
  storageBackendName: process.env.STORAGE_BACKEND_NAME?.trim() || undefined,
  // INT-CON-028·047 블록 마이그레이션. 런처 02_nova > 마이그레이션 관련 설정에서 저장하고, 없으면 공유 스토리지 기준 false.
  blockMigration: process.env.BLOCK_MIGRATION?.trim().toLowerCase() || 'false',
  // 06_barbican SSL 인증서 경로. 런처 06_barbican > SSL 관련 설정에서 이번 실행용 또는 .env 저장.
  sslCertPath: process.env.SSL_CERT_PATH?.trim() || undefined,
};

/** 자원명 생성 헬퍼 (prefix + type + YYMMDDHHMMSS, 실행 시작 시각 고정) */
export function generateResourceName(type: string): string {
  const prefix = TEST_ENV.resourcePrefix.endsWith('-') ? TEST_ENV.resourcePrefix : `${TEST_ENV.resourcePrefix}-`;
  return `${prefix}${type}-${resourceNameTimestampSuffix()}`;
}

/** 사전조건 시나리오가 생성·재사용하는 ids.env 변수명 */
export const IDS_KEYS = {
  KEYPAIR_NAME: 'PW_KEYPAIR_NAME',
  IMPORTED_KEYPAIR_NAME: 'PW_IMPORTED_KEYPAIR_NAME',
  FLAVOR_NAME: 'PW_FLAVOR_NAME',
  MIG_FLAVOR_NAME: 'PW_MIG_FLAVOR_NAME',
  NONSTOP_FLAVOR_NAME: 'PW_NONSTOP_FLAVOR_NAME',
  RESIZE_FLAVOR_NAME: 'PW_RESIZE_FLAVOR_NAME',

  DHCP_NETWORK_NAME: 'PW_DHCP_NETWORK_NAME',
  STATIC_NETWORK_NAME: 'PW_STATIC_NETWORK_NAME',
  DHCP_SUBNET_NAME: 'PW_DHCP_SUBNET_NAME',
  STATIC_SUBNET_NAME: 'PW_STATIC_SUBNET_NAME',
  SEGMENT_NAME: 'PW_SEGMENT_NAME',
  SUBNET_NAME: 'PW_SUBNET_NAME',
  SUBNET_CIDR: 'PW_SUBNET_CIDR',

  SG_NAME: 'PW_SG_NAME',
  ROUTER_NAME: 'PW_ROUTER_NAME',
  STATIC_PORT_NAME: 'PW_STATIC_PORT_NAME',
  ADDITIONAL_PORT_NAME: 'PW_ADDITIONAL_PORT_NAME',

  VOLUME_TYPE_NAME: 'PW_VOLUME_TYPE_NAME',
  QA_VOLUME_TYPE_NAME: 'PW_QA_VOLUME_TYPE_NAME',
  VOLUME_GROUP_TYPE_NAME: 'PW_VOLUME_GROUP_TYPE_NAME',
  VOLUME_GROUP_NAME: 'PW_VOLUME_GROUP_NAME',
  UPLOADED_IMAGE_NAME: 'PW_UPLOADED_IMAGE_NAME',
  /** INT-CON-004가 ACTIVE·목록 검증까지 통과한 이미지 이름. 런처가 검증 이미지(IMAGE_NAME) 등록을 물을 때 쓴다. */
  UPLOADED_IMAGE_ACTIVE_NAME: 'PW_UPLOADED_IMAGE_ACTIVE_NAME',
  /** INT-CON-010 대용량 ISO 업로드 이미지 이름. 후속 테스트 이미지(IMAGE_NAME) 후보에는 쓰지 않는다. */
  UPLOADED_ISO_IMAGE_NAME: 'PW_UPLOADED_ISO_IMAGE_NAME',
  ACTIVE_IMAGE_NAME: 'PW_ACTIVE_IMAGE_NAME',

  DHCP_INSTANCE_NAME: 'PW_DHCP_INSTANCE_NAME',
  /** INT-CON-014 DHCP 인스턴스 생성이 실패한 실행의 RUN_STAMP. 같은 실행의 DHCP 의존 TC는 바로 FAIL 처리한다(create/02_nova/dhcp-dependency.ts). */
  DHCP_INSTANCE_FAILED_RUN: 'PW_DHCP_INSTANCE_FAILED_RUN',
  /** INT-CON-024 복제 인스턴스 이름({prefix}vm-clone-{시각}). delete nova가 정리한다. */
  CLONE_INSTANCE_NAME: 'PW_CLONE_INSTANCE_NAME',
  MANUAL_INSTANCE_NAME: 'PW_MANUAL_INSTANCE_NAME',
  MANUAL_INSTANCE_IP: 'PW_MANUAL_INSTANCE_IP',
  /** INT-CON-033 수신 VM(정적 경로 다음 경로 .20). 이번 015 VM이거나, .20을 이미 쓰던 이전 회차 VM. 삭제 대상 아님(이름 기록용). */
  STATIC_ROUTE_INSTANCE_NAME: 'PW_STATIC_ROUTE_INSTANCE_NAME',
  NONSTOP_INSTANCE_NAME: 'PW_NONSTOP_INSTANCE_NAME',
  INSTANCE_SNAPSHOT_NAME: 'PW_INSTANCE_SNAPSHOT_NAME',
  SNAPSHOT_INSTANCE_NAME: 'PW_SNAPSHOT_INSTANCE_NAME',
  INSTANCE_VOLUME_SNAPSHOT_NAME: 'PW_INSTANCE_VOLUME_SNAPSHOT_NAME',
  SCHEDULED_INSTANCE_SNAPSHOT_NAME: 'PW_SCHEDULED_INSTANCE_SNAPSHOT_NAME',
  SCHEDULED_VOLUME_SNAPSHOT_NAME: 'PW_SCHEDULED_VOLUME_SNAPSHOT_NAME',
  SERVER_GROUP_NAME: 'PW_SERVER_GROUP_NAME',
  BATCH_INSTANCE_NAMES: 'PW_BATCH_INSTANCE_NAMES',
  /** INT-CON-047 다중 마이그레이션용 인스턴스 이름(쉼표 구분). delete management가 정리한다. */
  MIGRATION_INSTANCE_NAMES: 'PW_MIGRATION_INSTANCE_NAMES',

  CINDER_VOLUME_TYPE_NAME: 'PW_CINDER_VOLUME_TYPE_NAME',
  CINDER_QOS_NAME: 'PW_CINDER_QOS_NAME',
  /** 041 개별 실행에서 만든 인스턴스·볼륨. delete 041이 정리한다. */
  CINDER_041_INSTANCE_NAME: 'PW_CINDER_041_INSTANCE_NAME',
  CINDER_041_VOLUME_NAME: 'PW_CINDER_041_VOLUME_NAME',
  CINDER_041_OWNED_RESOURCES: 'PW_CINDER_041_OWNED_RESOURCES',
  CINDER_MULTI_INSTANCE_1_NAME: 'PW_CINDER_MULTI_INSTANCE_1_NAME',
  CINDER_MULTI_INSTANCE_2_NAME: 'PW_CINDER_MULTI_INSTANCE_2_NAME',
  CINDER_MULTI_VOLUME_TYPE_NAME: 'PW_CINDER_MULTI_VOLUME_TYPE_NAME',
  CINDER_MULTI_VOLUME_NAME: 'PW_CINDER_MULTI_VOLUME_NAME',
  CINDER_SINGLE_INSTANCE_NAME: 'PW_CINDER_SINGLE_INSTANCE_NAME',
  CINDER_DATA_VOLUME_1_NAME: 'PW_CINDER_DATA_VOLUME_1_NAME',
  CINDER_DATA_VOLUME_2_NAME: 'PW_CINDER_DATA_VOLUME_2_NAME',
  CINDER_ROOT_SNAPSHOT_NAME: 'PW_CINDER_ROOT_SNAPSHOT_NAME',
  CINDER_RESTORED_INSTANCE_NAME: 'PW_CINDER_RESTORED_INSTANCE_NAME',
  /** 040 개별 실행에서 소스 인스턴스를 직접 만들었으면 1. delete 040이 소스까지 정리한다. */
  CINDER_040_OWNED_SOURCE: 'PW_CINDER_040_OWNED_SOURCE',
  CINDER_058_SOURCE_VOLUME_NAME: 'PW_CINDER_058_SOURCE_VOLUME_NAME',
  CINDER_058_SNAPSHOT_NAME: 'PW_CINDER_058_SNAPSHOT_NAME',
  CINDER_058_RESTORED_VOLUME_NAME: 'PW_CINDER_058_RESTORED_VOLUME_NAME',
  CINDER_059_SOURCE_VOLUME_NAME: 'PW_CINDER_059_SOURCE_VOLUME_NAME',
  CINDER_059_IMAGE_NAME: 'PW_CINDER_059_IMAGE_NAME',
  CINDER_059_INSTANCE_NAME: 'PW_CINDER_059_INSTANCE_NAME',
  CINDER_017_VOLUME_NAME: 'PW_CINDER_017_VOLUME_NAME',
  CINDER_017_INSTANCE_NAME: 'PW_CINDER_017_INSTANCE_NAME',

  SWIFT_INSTANCE_NAME: 'PW_SWIFT_INSTANCE_NAME',
  SWIFT_VOLUME_NAME: 'PW_SWIFT_VOLUME_NAME',
  SWIFT_BACKUP_SCHEDULE_NAME: 'PW_SWIFT_BACKUP_SCHEDULE_NAME',
  SWIFT_RESTORED_VOLUME_NAME: 'PW_SWIFT_RESTORED_VOLUME_NAME',
  SWIFT_RESTORE_INSTANCE_NAME: 'PW_SWIFT_RESTORE_INSTANCE_NAME',
  SWIFT_INCR_INSTANCE_NAME: 'PW_SWIFT_INCR_INSTANCE_NAME',
  SWIFT_INCR_VOLUME_NAME: 'PW_SWIFT_INCR_VOLUME_NAME',
  SWIFT_INCR_BACKUP_SCHEDULE_NAME: 'PW_SWIFT_INCR_BACKUP_SCHEDULE_NAME',
  SWIFT_INCR_RESTORED_VOLUME_NAME: 'PW_SWIFT_INCR_RESTORED_VOLUME_NAME',

  THRESHOLD_ALARM_NAME: 'PW_THRESHOLD_ALARM_NAME',
  THRESHOLD_ALARM_INSTANCE_NAME: 'PW_THRESHOLD_ALARM_INSTANCE_NAME',
  /** 이번 런에서 새로 만든 임계치 알람이면 true. 기존 정책 재사용이면 false. */
  THRESHOLD_ALARM_CREATED: 'PW_THRESHOLD_ALARM_CREATED',

  OCTAVIA_INSTANCE1_NAME: 'PW_OCTAVIA_INSTANCE1_NAME',
  OCTAVIA_INSTANCE2_NAME: 'PW_OCTAVIA_INSTANCE2_NAME',
  OCTAVIA_INSTANCE3_NAME: 'PW_OCTAVIA_INSTANCE3_NAME',
  OCTAVIA_LB_NAME: 'PW_OCTAVIA_LB_NAME',
  OCTAVIA_LB_VIP: 'PW_OCTAVIA_LB_VIP',
  OCTAVIA_THRESHOLD_LB_NAME: 'PW_OCTAVIA_THRESHOLD_LB_NAME',

  /** INT-CON-051 SSL 통신 검증 전용 자원. delete 06_barbican이 정리한다. */
  BARBICAN_CERTIFICATE_NAME: 'PW_BARBICAN_CERTIFICATE_NAME',
  BARBICAN_INSTANCE1_NAME: 'PW_BARBICAN_INSTANCE1_NAME',
  BARBICAN_INSTANCE2_NAME: 'PW_BARBICAN_INSTANCE2_NAME',
  BARBICAN_LB_NAME: 'PW_BARBICAN_LB_NAME',
  BARBICAN_LB_VIP: 'PW_BARBICAN_LB_VIP',

  /** INT-CON-046 쿼터 테스트 전용 프로젝트·인스턴스. delete keystone이 정리한다. */
  QUOTA_PROJECT_NAME: 'PW_QUOTA_PROJECT_NAME',
  QUOTA_INSTANCE_NAMES: 'PW_QUOTA_INSTANCE_NAMES',
} as const;

const IDS_FILE = (process.env.PW_CONTRABASS_IDS_FILE?.trim()
  || path.resolve(process.cwd(), 'product/contrabass/ids.env'));
const LEGACY_JSON_FILE = path.join(__dirname, 'created_resources.json');

const IDS_FILE_HEADER = [
  '# Playwright E2E created resource names',
  '# Auto-managed — do not edit manually during suite runs',
  '',
].join('\n');
const SECTION_SEPARATOR = '# ----------------------------------------------------------------------';
const SECTION_TITLE_PREFIX = '# Playwright resources ';

/** 이 Playwright 프로세스에서 열어 둔 기록 회차 지문. 없으면 아직 새 회차를 만들지 않음. */
let activeWriteSectionFingerprint: string | undefined;
/**
 * 사전조건 삭제 실행에서 최신 회차만 보도록 고정한 섹션 지문.
 * 회차가 비워져 제거되면 gone=true 로 두어 같은 프로세스에서 이전 회차가 보이지 않게 한다.
 */
let pinnedSectionFingerprint: string | undefined;
let pinnedSectionGone = false;
/** 같은 초에도 회차 제목이 겹치지 않도록 단조 증가 */
let sectionSequence = 0;

function ensureIdsFile(): void {
  fs.mkdirSync(path.dirname(IDS_FILE), { recursive: true });
  if (fs.existsSync(IDS_FILE)) return;
  const temporary = `${IDS_FILE}.${process.pid}.${Math.random().toString(36).slice(2)}.tmp`;
  fs.writeFileSync(temporary, [
    '# Playwright E2E resource names',
    '# Auto-generated — do not edit during suite runs',
    '',
  ].join('\n'), { encoding: 'utf8', mode: 0o600, flag: 'wx' });
  try {
    if (!fs.existsSync(IDS_FILE)) fs.renameSync(temporary, IDS_FILE);
  } finally {
    if (fs.existsSync(temporary)) fs.unlinkSync(temporary);
  }
}

/** created_resources.json 키 → ids.env 변수명 */
const LEGACY_KEY_MAP: Record<string, string> = {
  flavorName: IDS_KEYS.FLAVOR_NAME,
  segmentName: IDS_KEYS.SEGMENT_NAME,
  subnetName: IDS_KEYS.SUBNET_NAME,
  subnetCidr: IDS_KEYS.SUBNET_CIDR,
  sgName: IDS_KEYS.SG_NAME,
  resizeFlavorName: IDS_KEYS.RESIZE_FLAVOR_NAME,
};

function resolveEnvKey(key: string): string {
  return LEGACY_KEY_MAP[key] ?? key;
}

function shellQuote(value: string): string {
  if (/^[a-zA-Z0-9_./:-]+$/.test(value)) {
    return value;
  }
  return `'${value.replace(/'/g, `'\\''`)}'`;
}

function isSectionSeparator(line: string): boolean {
  return /^#\s*-{20,}\s*$/.test(line);
}

function formatSectionTimestamp(date = new Date()): string {
  const pad = (value: number) => String(value).padStart(2, '0');
  return [
    date.getFullYear(),
    pad(date.getMonth() + 1),
    pad(date.getDate()),
  ].join('-') + ' ' + [
    pad(date.getHours()),
    pad(date.getMinutes()),
    pad(date.getSeconds()),
  ].join(':');
}

function unquoteEnvValue(raw: string): string {
  let value = raw.trim();
  if (
    (value.startsWith('"') && value.endsWith('"')) ||
    (value.startsWith("'") && value.endsWith("'"))
  ) {
    value = value.slice(1, -1);
  }
  return value;
}

function parseExportLine(line: string): { key: string; value: string } | undefined {
  const match = line.match(/^\s*export\s+([A-Za-z_][A-Za-z0-9_]*)=(.*)$/);
  if (!match) return undefined;
  return { key: match[1], value: unquoteEnvValue(match[2]) };
}

function parseIdsEnv(content: string): Record<string, string> {
  const result: Record<string, string> = {};
  for (const line of content.split('\n')) {
    const parsed = parseExportLine(line);
    if (parsed) result[parsed.key] = parsed.value;
  }
  return result;
}

type IdsSection = {
  /** 구분선·제목·export 를 포함한 섹션 본문 줄 */
  lines: string[];
  /** 구분선 없는 구형(평탄) 블록 */
  flat: boolean;
};

type IdsFileParts = {
  preamble: string[];
  sections: IdsSection[];
};

function sectionFingerprint(section: IdsSection): string {
  // 구분선은 회차마다 동일하므로 제목(또는 첫 export)으로 식별한다.
  return section.lines.find(line => line.startsWith(SECTION_TITLE_PREFIX))
    ?? section.lines.find(line => parseExportLine(line))
    ?? section.lines.find(line => isSectionSeparator(line))
    ?? section.lines[0]
    ?? '';
}

function parseIdsFileParts(content: string): IdsFileParts {
  const lines = content.split('\n');
  // 파일 끝의 단일 트레일링 개행으로 생긴 빈 줄은 파싱에서 제외
  if (lines.length > 0 && lines[lines.length - 1] === '') {
    lines.pop();
  }

  const separatorIndexes = lines
    .map((line, index) => (isSectionSeparator(line) ? index : -1))
    .filter(index => index >= 0);

  if (separatorIndexes.length === 0) {
    return {
      preamble: [],
      sections: [{ lines, flat: true }],
    };
  }

  const preamble = lines.slice(0, separatorIndexes[0]);
  const sections: IdsSection[] = [];
  for (let i = 0; i < separatorIndexes.length; i += 1) {
    const start = separatorIndexes[i];
    const end = i + 1 < separatorIndexes.length ? separatorIndexes[i + 1] : lines.length;
    sections.push({ lines: lines.slice(start, end), flat: false });
  }
  return { preamble, sections };
}

function sectionExportMap(section: IdsSection): Record<string, string> {
  return parseIdsEnv(section.lines.join('\n'));
}

function sectionHasExports(section: IdsSection): boolean {
  return section.lines.some(line => parseExportLine(line));
}

function rewriteSectionExports(section: IdsSection, data: Record<string, string>): IdsSection {
  const headerLines: string[] = [];
  for (const line of section.lines) {
    if (parseExportLine(line)) break;
    headerLines.push(line);
  }
  while (headerLines.length > 0 && headerLines[headerLines.length - 1] === '') {
    headerLines.pop();
  }

  const exportLines = Object.entries(data)
    .sort(([a], [b]) => a.localeCompare(b))
    .map(([key, value]) => `export ${key}=${shellQuote(value)}`);

  if (section.flat) {
    const commentLines = headerLines.filter(line => line.trim() === '' || line.trim().startsWith('#'));
    const body = [...commentLines];
    if (body.length > 0 && body[body.length - 1] !== '') body.push('');
    body.push(...exportLines);
    return { lines: body, flat: true };
  }

  const body = [...headerLines, ...exportLines];
  return { lines: body, flat: false };
}

function createMarkedSection(data: Record<string, string>, date = new Date(), title?: string): IdsSection {
  sectionSequence += 1;
  const exportLines = Object.entries(data)
    .sort(([a], [b]) => a.localeCompare(b))
    .map(([key, value]) => `export ${key}=${shellQuote(value)}`);
  return {
    flat: false,
    lines: [
      SECTION_SEPARATOR,
      title ?? `${SECTION_TITLE_PREFIX}${formatSectionTimestamp(date)} #${sectionSequence}`,
      ...exportLines,
    ],
  };
}

/**
 * 실행(RUN_STAMP) 기준 회차 제목. 런처는 실행마다 RUN_STAMP(YYMMDDHHMMSS)를 넘기고 워커가 재시작돼도 같은 값이다.
 * 없으면(npx 직접 실행 등) undefined → 기존처럼 프로세스 기준 제목을 쓴다.
 */
function runSectionTitle(): string | undefined {
  const stamp = process.env.RUN_STAMP?.trim();
  const match = stamp?.match(/^(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})?$/);
  if (!match) return undefined;
  const [, yy, mm, dd, hh, mi, ss = '00'] = match;
  return `${SECTION_TITLE_PREFIX}20${yy}-${mm}-${dd} ${hh}:${mi}:${ss} #1`;
}

function serializeIdsFile(parts: IdsFileParts): string {
  const chunks: string[] = [];
  const preamble = [...parts.preamble];
  while (preamble.length > 0 && preamble[preamble.length - 1] === '') preamble.pop();
  if (preamble.length > 0) {
    chunks.push(preamble.join('\n'));
  } else if (parts.sections.some(section => !section.flat)) {
    chunks.push(IDS_FILE_HEADER.trimEnd());
  }

  for (const section of parts.sections) {
    const lines = [...section.lines];
    while (lines.length > 0 && lines[lines.length - 1] === '') lines.pop();
    if (lines.length === 0) continue;
    if (chunks.length > 0) chunks.push('');
    chunks.push(lines.join('\n'));
  }

  return `${chunks.join('\n').replace(/\n+$/g, '')}\n`;
}

function writeIdsFileParts(parts: IdsFileParts): void {
  ensureIdsFile();
  const temporary = `${IDS_FILE}.${process.pid}.${Math.random().toString(36).slice(2)}.tmp`;
  fs.writeFileSync(temporary, serializeIdsFile(parts), { encoding: 'utf8', mode: 0o600 });
  fs.renameSync(temporary, IDS_FILE);
}

function readIdsFileParts(): IdsFileParts {
  ensureIdsFile();
  migrateFromJsonIfNeeded();
  if (!fs.existsSync(IDS_FILE)) {
    return { preamble: [], sections: [] };
  }
  return parseIdsFileParts(fs.readFileSync(IDS_FILE, 'utf8'));
}

/** 평탄 파일을 한 섹션으로, 구분선 블록은 회차로 나열한다. */
function listedSections(parts: IdsFileParts): IdsSection[] {
  const sections: IdsSection[] = [];
  if (parts.preamble.some(line => parseExportLine(line))) {
    sections.push({ lines: parts.preamble, flat: true });
  } else if (parts.sections.length === 0 && parts.preamble.length > 0) {
    sections.push({ lines: parts.preamble, flat: true });
  }
  sections.push(...parts.sections);
  return sections;
}

function isPreconditionsDeleteProcess(): boolean {
  return /delete[/\\]01_preconditions/.test(process.argv.join(' '));
}

/*
 * 런처 삭제 회차 선택(launcher/ids-sections.mjs).
 * PW_IDS_SECTION: 고른 회차 제목("2026-11-10 16:28:18 #1"), PW_IDS_SECTION_KEYS: 그 모듈이 지우는 키(쉼표 구분).
 * 이 키들은 고른 회차에서만 읽고 지운다. 나머지 키(사전조건 값 등)는 지금처럼 최신 회차에서 읽는다.
 */
const LAUNCHER_SECTION_TITLE = process.env.PW_IDS_SECTION?.trim()
  ? `${SECTION_TITLE_PREFIX}${process.env.PW_IDS_SECTION.trim()}`
  : undefined;
const LAUNCHER_SECTION_KEYS = new Set(
  (process.env.PW_IDS_SECTION_KEYS ?? '').split(',').map(key => key.trim()).filter(Boolean),
);

function isLauncherSectionKey(envKey: string): boolean {
  return LAUNCHER_SECTION_TITLE !== undefined && LAUNCHER_SECTION_KEYS.has(envKey);
}

function findLauncherSectionIndex(sections: IdsSection[]): number {
  return sections.findIndex(section => sectionFingerprint(section) === LAUNCHER_SECTION_TITLE);
}

function ensurePinnedLatestSection(parts: IdsFileParts): void {
  // 런처가 회차를 골라 넘긴 실행은 런처 선택을 따른다.
  if (LAUNCHER_SECTION_TITLE !== undefined) return;
  if (!isPreconditionsDeleteProcess() || pinnedSectionGone || pinnedSectionFingerprint !== undefined) {
    return;
  }
  const sections = listedSections(parts);
  if (sections.length === 0) {
    pinnedSectionGone = true;
    return;
  }
  pinnedSectionFingerprint = sectionFingerprint(sections[sections.length - 1]);
}

function findPinnedSectionIndex(sections: IdsSection[]): number {
  if (pinnedSectionFingerprint === undefined) return -1;
  return sections.findIndex(section => sectionFingerprint(section) === pinnedSectionFingerprint);
}

function lookupKeyInSections(sections: IdsSection[], envKey: string): string | undefined {
  for (let i = sections.length - 1; i >= 0; i -= 1) {
    const data = sectionExportMap(sections[i]);
    if (envKey in data) return data[envKey];
  }
  return undefined;
}

function writeIdsEnvData(data: Record<string, string>): void {
  // 레거시 JSON 마이그레이션·빈 덮어쓰기용. 구분선 없는 평탄 한 회차로 기록한다.
  const exportLines = Object.entries(data)
    .sort(([a], [b]) => a.localeCompare(b))
    .map(([key, value]) => `export ${key}=${shellQuote(value)}`);
  const temporary = `${IDS_FILE}.${process.pid}.${Math.random().toString(36).slice(2)}.tmp`;
  fs.mkdirSync(path.dirname(IDS_FILE), { recursive: true });
  fs.writeFileSync(
    temporary,
    `${IDS_FILE_HEADER}${exportLines.join('\n')}${exportLines.length > 0 ? '\n' : ''}`,
    { encoding: 'utf8', mode: 0o600 },
  );
  fs.renameSync(temporary, IDS_FILE);
}

function migrateFromJsonIfNeeded(): void {
  if (fs.existsSync(IDS_FILE) || !fs.existsSync(LEGACY_JSON_FILE)) {
    return;
  }
  try {
    const json = JSON.parse(fs.readFileSync(LEGACY_JSON_FILE, 'utf8')) as Record<string, unknown>;
    const data: Record<string, string> = {};
    for (const [key, value] of Object.entries(json)) {
      data[resolveEnvKey(key)] = String(value);
    }
    if (Object.keys(data).length > 0) {
      writeIdsEnvData(data);
    }
  } catch {
    // ignore corrupt legacy file
  }
}

/**
 * 단위테스트에서 프로세스 단위 회차·핀 상태를 초기화한다.
 * 공개 시나리오 코드에서는 호출하지 않는다.
 */
export function resetIdsEnvProcessStateForTests(): void {
  activeWriteSectionFingerprint = undefined;
  pinnedSectionFingerprint = undefined;
  pinnedSectionGone = false;
  // sectionSequence 는 파일에 기록된 회차 번호와 겹치지 않게 유지한다.
}

/** 특정 리소스 삭제 시 ids.env에서 해당 키 제거(가장 최근 회차만). */
export function removeIdsEnv(key: string): void {
  const envKey = resolveEnvKey(key);
  const parts = readIdsFileParts();
  ensurePinnedLatestSection(parts);
  const sections = listedSections(parts);
  if (sections.length === 0) return;

  let targetIndex = -1;
  if (isLauncherSectionKey(envKey)) {
    targetIndex = findLauncherSectionIndex(sections);
  } else if (pinnedSectionFingerprint !== undefined) {
    if (pinnedSectionGone) return;
    targetIndex = findPinnedSectionIndex(sections);
    if (targetIndex < 0) {
      pinnedSectionGone = true;
      return;
    }
  } else {
    for (let i = sections.length - 1; i >= 0; i -= 1) {
      if (envKey in sectionExportMap(sections[i])) {
        targetIndex = i;
        break;
      }
    }
  }
  if (targetIndex < 0) return;

  const target = sections[targetIndex];
  const targetFingerprint = sectionFingerprint(target);
  const data = sectionExportMap(target);
  if (!(envKey in data)) return;
  delete data[envKey];

  const preambleHasExports = parts.preamble.some(line => parseExportLine(line));
  const flatOffset = preambleHasExports || (parts.sections.length === 0 && parts.preamble.length > 0) ? 1 : 0;

  if (Object.keys(data).length === 0) {
    // 회차가 비면 구분선·제목까지 제거해 다음 삭제가 이전 회차를 보게 한다.
    if (target.flat && flatOffset === 1 && targetIndex === 0) {
      parts.preamble = parts.preamble.filter(line => !parseExportLine(line));
    } else {
      const markedIndex = targetIndex - flatOffset;
      if (markedIndex >= 0) parts.sections.splice(markedIndex, 1);
    }
    if (pinnedSectionFingerprint !== undefined) {
      pinnedSectionGone = true;
    }
    if (activeWriteSectionFingerprint === targetFingerprint) {
      activeWriteSectionFingerprint = undefined;
    }
    writeIdsFileParts(parts);
    return;
  }

  const rewritten = rewriteSectionExports(target, data);
  if (target.flat && flatOffset === 1 && targetIndex === 0) {
    parts.preamble = rewritten.lines;
  } else {
    const markedIndex = targetIndex - flatOffset;
    parts.sections[markedIndex] = rewritten;
  }
  if (activeWriteSectionFingerprint === targetFingerprint) {
    activeWriteSectionFingerprint = sectionFingerprint(rewritten);
  }
  if (pinnedSectionFingerprint === targetFingerprint) {
    pinnedSectionFingerprint = sectionFingerprint(rewritten);
  }
  writeIdsFileParts(parts);
}

/**
 * 모든 회차에서 key의 값을 모은다(중복 제거, 오래된 회차부터).
 * 회차 고정·런처 회차 선택을 따르지 않는다. 업로드 이미지처럼 회차와 상관없이 쌓였다가 한꺼번에 지우는 값에 쓴다.
 */
export function listIdsEnvAllSections(key: string): string[] {
  const envKey = resolveEnvKey(key);
  const values = listedSections(readIdsFileParts())
    .map(section => sectionExportMap(section)[envKey])
    .filter((value): value is string => Boolean(value));
  return [...new Set(values)];
}

/**
 * 모든 회차에서 값이 value인 key 줄을 지운다. 그 때문에 비는 회차는 구분선·제목까지 지운다.
 * listIdsEnvAllSections의 짝으로, 회차 고정·런처 회차 선택을 따르지 않는다.
 */
export function removeIdsEnvValueAllSections(key: string, value: string): void {
  const envKey = resolveEnvKey(key);
  const parts = readIdsFileParts();
  const sections = listedSections(parts);
  let changed = false;
  // 뒤 회차부터 지워야 앞 회차의 위치가 바뀌지 않는다.
  for (let index = sections.length - 1; index >= 0; index -= 1) {
    const data = sectionExportMap(sections[index]);
    if (data[envKey] !== value) continue;
    delete data[envKey];
    changed = true;
    if (Object.keys(data).length > 0) {
      replaceListedSection(parts, index, rewriteSectionExports(sections[index], data));
      continue;
    }
    const preambleHasExports = parts.preamble.some(line => parseExportLine(line));
    const flatOffset = preambleHasExports || (parts.sections.length === 0 && parts.preamble.length > 0) ? 1 : 0;
    if (sections[index].flat && flatOffset === 1 && index === 0) {
      parts.preamble = parts.preamble.filter(line => !parseExportLine(line));
    } else if (index - flatOffset >= 0) {
      parts.sections.splice(index - flatOffset, 1);
    }
  }
  if (changed) writeIdsFileParts(parts);
}

function replaceListedSection(parts: IdsFileParts, listedIndex: number, rewritten: IdsSection): void {
  const preambleHasExports = parts.preamble.some(line => parseExportLine(line));
  const flatOffset = preambleHasExports || (parts.sections.length === 0 && parts.preamble.length > 0) ? 1 : 0;
  const target = listedSections(parts)[listedIndex];
  if (target.flat && flatOffset === 1 && listedIndex === 0) {
    parts.preamble = rewritten.lines;
    return;
  }
  const markedIndex = listedIndex - flatOffset;
  parts.sections[markedIndex] = rewritten;
}

export function saveIdsEnv(key: string, value: string): void {
  const envKey = resolveEnvKey(key);
  const parts = readIdsFileParts();
  const sections = listedSections(parts);

  // 회차를 골라 삭제하는 중 일부만 지워 남은 이름을 다시 쓸 때는 새 회차가 아니라 고른 회차를 고친다.
  if (isLauncherSectionKey(envKey)) {
    const launcherIndex = findLauncherSectionIndex(sections);
    if (launcherIndex >= 0) {
      const data = sectionExportMap(sections[launcherIndex]);
      data[envKey] = String(value);
      replaceListedSection(parts, launcherIndex, rewriteSectionExports(sections[launcherIndex], data));
      writeIdsFileParts(parts);
      return;
    }
  }

  if (activeWriteSectionFingerprint === undefined) {
    // 같은 실행(RUN_STAMP)의 회차가 이미 있으면 이어서 쓴다.
    // 실패하면 Playwright가 워커 프로세스를 새로 띄워, 프로세스 기준이면 한 실행이 회차 여러 개로 쪼개졌다(2026-11-11).
    const runTitle = runSectionTitle();
    if (runTitle && sections.some(section => sectionFingerprint(section) === runTitle)) {
      activeWriteSectionFingerprint = runTitle;
      saveIdsEnv(key, value);
      return;
    }
    // 이 프로세스의 첫 저장 → 새 회차 섹션을 append (unified incremental header 와 동일 역할)
    const section = createMarkedSection({ [envKey]: String(value) }, new Date(), runTitle);
    const onlyEmptyFlat = parts.sections.length === 1
      && parts.sections[0].flat
      && !sectionHasExports(parts.sections[0])
      && !parts.preamble.some(line => parseExportLine(line));
    if (onlyEmptyFlat) {
      // 템플릿만 있는 빈 파일은 평탄 껍데기를 유지하지 않고 첫 회차 섹션으로 대체한다.
      const comments = parts.sections[0].lines.filter(line => line.trim() === '' || line.trim().startsWith('#'));
      parts.preamble = comments.length > 0 ? comments : IDS_FILE_HEADER.trimEnd().split('\n');
      parts.sections = [section];
    } else {
      parts.sections.push(section);
    }
    activeWriteSectionFingerprint = sectionFingerprint(section);
    writeIdsFileParts(parts);
    return;
  }

  let targetIndex = sections.findIndex(
    section => sectionFingerprint(section) === activeWriteSectionFingerprint,
  );
  if (targetIndex < 0) {
    const section = createMarkedSection({ [envKey]: String(value) });
    parts.sections.push(section);
    activeWriteSectionFingerprint = sectionFingerprint(section);
    writeIdsFileParts(parts);
    return;
  }

  const target = sections[targetIndex];
  const data = sectionExportMap(target);
  data[envKey] = String(value);
  const rewritten = rewriteSectionExports(target, data);
  replaceListedSection(parts, targetIndex, rewritten);
  activeWriteSectionFingerprint = sectionFingerprint(rewritten);
  writeIdsFileParts(parts);
}

export function getIdsEnv(key: string): string | undefined {
  const envKey = resolveEnvKey(key);
  const parts = readIdsFileParts();
  ensurePinnedLatestSection(parts);
  const sections = listedSections(parts);
  if (sections.length === 0) return undefined;

  if (isLauncherSectionKey(envKey)) {
    // 고른 회차에 없는 키는 다른 회차 값을 읽지 않는다(엉뚱한 회차 자원을 지우지 않게).
    const index = findLauncherSectionIndex(sections);
    return index < 0 ? undefined : sectionExportMap(sections[index])[envKey];
  }

  if (pinnedSectionFingerprint !== undefined) {
    if (pinnedSectionGone) return undefined;
    const pinnedIndex = findPinnedSectionIndex(sections);
    if (pinnedIndex < 0) {
      pinnedSectionGone = true;
      return undefined;
    }
    const data = sectionExportMap(sections[pinnedIndex]);
    return data[envKey];
  }

  // 최신 회차 우선. 시나리오가 쓰지 않은 키는 이전 회차 값을 읽는다.
  return lookupKeyInSections(sections, envKey);
}

const IDS_ENV_MISSING_REASON: Record<string, string> = {
  PW_DHCP_NETWORK_NAME: 'INT-CON-006이 DHCP 세그먼트 이름을 저장하지 않았습니다',
  PW_STATIC_NETWORK_NAME: 'INT-CON-006이 STATIC 세그먼트 이름을 저장하지 않았습니다',
  PW_DHCP_SUBNET_NAME: 'INT-CON-006이 DHCP 서브넷 이름을 저장하지 않았습니다',
  PW_STATIC_SUBNET_NAME: 'INT-CON-006이 STATIC 서브넷 이름을 저장하지 않았습니다',
  PW_SEGMENT_NAME: 'INT-CON-006이 세그먼트 이름을 저장하지 않았습니다',
  PW_SUBNET_NAME: 'INT-CON-006이 서브넷 이름을 저장하지 않았습니다',
  PW_SUBNET_CIDR: 'INT-CON-006이 STATIC 서브넷 CIDR을 저장하지 않았습니다',
  PW_STATIC_PORT_NAME: 'INT-CON-006이 STATIC 포트 이름을 저장하지 않았습니다',
  PW_ADDITIONAL_PORT_NAME: 'INT-CON-006이 추가 포트 이름을 저장하지 않았습니다',
  PW_VOLUME_TYPE_NAME: 'INT-CON-007이 볼륨 타입 이름을 저장하지 않았습니다',
  PW_KEYPAIR_NAME: 'INT-CON-011이 키페어 이름을 저장하지 않았습니다',
  PW_IMPORTED_KEYPAIR_NAME: 'INT-CON-012가 불러온 키페어 이름을 저장하지 않았습니다',
  PW_FLAVOR_NAME: 'INT-CON-005가 인스턴스 유형 이름을 저장하지 않았습니다',
  PW_SG_NAME: 'INT-CON-013이 보안 그룹 이름을 저장하지 않았습니다',
  PW_ROUTER_NAME: 'INT-CON-032가 라우터 이름을 저장하지 않았습니다',
  PW_VOLUME_GROUP_TYPE_NAME: 'INT-CON-037이 볼륨 그룹 타입 이름을 저장하지 않았습니다',
  PW_VOLUME_GROUP_NAME: 'INT-CON-037이 볼륨 그룹 이름을 저장하지 않았습니다',
};

export function requireIdsEnv(key: string): string {
  const envKey = resolveEnvKey(key);
  const value = getIdsEnv(key);
  if (!value) {
    const savedBy = IDS_ENV_MISSING_REASON[envKey]
      ?? '이 값을 저장하는 앞 시나리오가 실패했거나 실행되지 않았습니다';
    throw new Error(`${envKey}이 없습니다. ${savedBy}.`);
  }
  return value;
}

/**
 * 테스트 이미지는 .env IMAGE_NAME 하나로 관리한다.
 * 업로드 후 "업로드한 이미지 사용"을 고르면 런처가 IMAGE_NAME을 업로드 이미지로 바꾼다(launcher/resource-info.mjs).
 */
export function selectedImageName(): string {
  return TEST_ENV.imageName;
}

/** 인스턴스에 쓸 이미지(IMAGE_NAME). 비어 있으면 생성 화면에 들어가기 전에 실패한다. */
export function requireImageName(): string {
  const name = selectedImageName().trim();
  if (!name) {
    throw new Error(
      '인스턴스에 쓸 이미지가 없습니다. 런처 검증 환경 설정에서 IMAGE_NAME을 설정하세요.',
    );
  }
  return name;
}
