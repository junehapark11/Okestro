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
  providerName: process.env.TEST_PROVIDER_NAME?.trim() || undefined,
  resourcePrefix: process.env.TEST_RESOURCE_PREFIX || 'QA-',
  projectName: getRequiredTrimmedEnv('TEST_PROJECT_NAME'),
  imageName: getRequiredEnv('TEST_IMAGE_NAME'),
  volumeTypeName: process.env.TEST_VOLUME_TYPE_NAME?.trim() || undefined,
  // 게스트 VM 웹콘솔 계정은 테스트 이미지 기준 root/cloud1234로 고정한다(런처 설정 없음).
  guestUsername: 'root',
  guestPassword: 'cloud1234',
  storageBackendName: process.env.TEST_STORAGE_BACKEND_NAME?.trim() || undefined,
  // INT-CON-028 Live 블록 마이그레이션. 런처 02_nova > 마이그레이션 관련 설정에서 저장하고, 없으면 공유 스토리지 기준 false.
  liveBlockMigration: process.env.TEST_LIVE_BLOCK_MIGRATION?.trim().toLowerCase() || 'false',
  // 06_barbican SSL 인증서 경로. 런처 06_barbican > SSL 관련 설정에서 이번 실행용 또는 .env 저장.
  sslCertPath: process.env.TEST_SSL_CERT_PATH?.trim() || undefined,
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
  ACTIVE_IMAGE_NAME: 'PW_ACTIVE_IMAGE_NAME',

  DHCP_INSTANCE_NAME: 'PW_DHCP_INSTANCE_NAME',
  MANUAL_INSTANCE_NAME: 'PW_MANUAL_INSTANCE_NAME',
  MANUAL_INSTANCE_IP: 'PW_MANUAL_INSTANCE_IP',
  NONSTOP_INSTANCE_NAME: 'PW_NONSTOP_INSTANCE_NAME',
  INSTANCE_SNAPSHOT_NAME: 'PW_INSTANCE_SNAPSHOT_NAME',
  SNAPSHOT_INSTANCE_NAME: 'PW_SNAPSHOT_INSTANCE_NAME',
  INSTANCE_VOLUME_SNAPSHOT_NAME: 'PW_INSTANCE_VOLUME_SNAPSHOT_NAME',
  SCHEDULED_INSTANCE_SNAPSHOT_NAME: 'PW_SCHEDULED_INSTANCE_SNAPSHOT_NAME',
  SCHEDULED_VOLUME_SNAPSHOT_NAME: 'PW_SCHEDULED_VOLUME_SNAPSHOT_NAME',
  SERVER_GROUP_NAME: 'PW_SERVER_GROUP_NAME',
  BATCH_INSTANCE_NAMES: 'PW_BATCH_INSTANCE_NAMES',
  /** INT-CON-047 다중 마이그레이션용 인스턴스 이름(쉼표 구분). delete nova가 정리한다. */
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

const IDS_FILE = path.resolve(process.cwd(), '.playwright/contrabass/ids.env');
const LEGACY_JSON_FILE = path.join(__dirname, 'created_resources.json');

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

function parseIdsEnv(content: string): Record<string, string> {
  const result: Record<string, string> = {};
  for (const line of content.split('\n')) {
    const match = line.match(/^\s*export\s+([A-Za-z_][A-Za-z0-9_]*)=(.*)$/);
    if (!match) continue;
    let value = match[2].trim();
    if (
      (value.startsWith('"') && value.endsWith('"')) ||
      (value.startsWith("'") && value.endsWith("'"))
    ) {
      value = value.slice(1, -1);
    }
    result[match[1]] = value;
  }
  return result;
}

function readIdsEnvData(): Record<string, string> {
  ensureIdsFile();
  migrateFromJsonIfNeeded();
  if (!fs.existsSync(IDS_FILE)) {
    return {};
  }
  return parseIdsEnv(fs.readFileSync(IDS_FILE, 'utf8'));
}

function writeIdsEnvData(data: Record<string, string>): void {
  ensureIdsFile();
  const header = [
    '# Playwright E2E created resource names',
    '# Auto-managed — do not edit manually during suite runs',
    '',
  ].join('\n');
  const lines = Object.entries(data)
    .sort(([a], [b]) => a.localeCompare(b))
    .map(([key, value]) => `export ${key}=${shellQuote(value)}`);
  const temporary = `${IDS_FILE}.${process.pid}.${Math.random().toString(36).slice(2)}.tmp`;
  fs.writeFileSync(temporary, `${header}${lines.join('\n')}\n`, { encoding: 'utf8', mode: 0o600 });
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

/** 특정 리소스 삭제 시 ids.env에서 해당 키 제거 */
export function removeIdsEnv(key: string): void {
  const envKey = resolveEnvKey(key);
  const data = readIdsEnvData();
  if (envKey in data) {
    delete data[envKey];
    writeIdsEnvData(data);
  }
}

export function saveIdsEnv(key: string, value: string): void {
  const envKey = resolveEnvKey(key);
  const data = readIdsEnvData();
  data[envKey] = String(value);
  writeIdsEnvData(data);
}

export function getIdsEnv(key: string): string | undefined {
  const envKey = resolveEnvKey(key);
  const data = readIdsEnvData();
  return data[envKey];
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
 * 테스트 이미지는 .env TEST_IMAGE_NAME 하나로 관리한다.
 * 업로드 후 "업로드한 이미지 사용"을 고르면 런처가 TEST_IMAGE_NAME을 업로드 이미지로 바꾼다(launcher/resource-info.mjs).
 */
export function selectedImageName(): string {
  return TEST_ENV.imageName;
}

/** 옥타비아 인스턴스가 쓸 이미지(TEST_IMAGE_NAME). */
export function requireMetadataImageName(): string {
  const name = selectedImageName().trim();
  if (!name) {
    throw new Error(
      '인스턴스에 쓸 이미지가 없습니다. 런처 검증 환경 설정에서 TEST_IMAGE_NAME을 설정하세요.',
    );
  }
  return name;
}
