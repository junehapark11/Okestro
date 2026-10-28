import {
  copyFileSync,
  existsSync,
  readFileSync,
  writeFileSync,
} from 'node:fs';
import {
  dirname,
  resolve,
} from 'node:path';
import {
  fileURLToPath,
} from 'node:url';
import {
  stdout,
} from 'node:process';

import dotenv from 'dotenv';

import {
  BACK,
  QUIT,
  select,
} from '../utils/menu.mjs';
import {
  color,
  envPromptQuestion,
  printContrabassEnvSetupGuide,
  printEnvPromptGuide,
  printEnvPromptItem,
} from '../utils/ui.mjs';

export function createEnvironmentManager(rootDir) {
  const playwrightConfigPath = resolve(rootDir, 'playwright.config.ts');
  const envPath = resolve(dirname(playwrightConfigPath), '.env');
  const envTemplatePath = resolve(rootDir, 'common', 'env', '.env.template');
  const excludedConfigKeys = new Set([
    'SCRIPT_VERSION',
    'TEST_VOLUME_TYPE_MODE',
    'TEST_VOLUME_TYPE_ID',
    'BIZ_SSH_HOST',
    'BIZ_SSH_USER',
    'BIZ_SSH_PORT',
    'BIZ_TOOL_ROOT',
    'PIPELINE_LOCAL_TOOL_SRC',
  ]);
  const harborImageSuffix = '/library/nginx-golden:v1.2';
  const keepEnvConfigLabel = '기존 설정 유지';
  const continueTestConfigLabel = '현재 설정으로 테스트 계속';
  const verificationEnvConfigLabel = '검증 환경 설정';
  const testEnvConfigLabel = '테스트 환경 설정';
  const apiEnvConfigLabel = 'API 목록에서 설정';
  const testMigrationApiEnvConfigLabel = 'API 목록에서 마이그레이션 설정';
  const manualEnvConfigLabel = '직접 입력';
  const contrabassMigrationApiConfigPath = resolve(
    dirname(fileURLToPath(import.meta.url)),
    '../../product/contrabass/launcher/api-config.mjs',
  );
  const contrabassVerificationEnvKeys = [
    'TEST_PROVIDER_NAME',
    'TEST_PROJECT_NAME',
    'TEST_IMAGE_NAME',
    'TEST_VOLUME_TYPE_NAME',
    'TEST_STORAGE_BACKEND_NAME',
  ];
  const contrabassTestEnvKeys = [
    'VM_TEST_USERNAME',
    'VM_TEST_PW',
    'TEST_RESOURCE_PREFIX',
    'PW_MIGRATION_TARGET_HOST',
    'PW_MIGRATION_BLOCK',
    'TEST_LIVE_BLOCK_MIGRATION',
    'TEST_SSL_CERT_PATH',
  ];
  const contrabassTestEnvMigrationApiKeys = [
    'PW_MIGRATION_TARGET_HOST',
    'PW_MIGRATION_BLOCK',
  ];
  const contrabassTestEnvPromptKeys = contrabassTestEnvKeys.filter(
    key => !contrabassTestEnvMigrationApiKeys.includes(key),
  );
  const CONTRABASS_TEST_MIGRATION_API_STEP_COUNT = 2;
  const contrabassTestEnvApiSettingStepTotal = (
    CONTRABASS_TEST_MIGRATION_API_STEP_COUNT + contrabassTestEnvPromptKeys.length
  );
  const contrabassEnvGroups = [
    {
      label: '🔐검증 환경',
      keys: contrabassVerificationEnvKeys,
    },
    {
      label: '⚙️테스트 환경',
      keys: contrabassTestEnvKeys,
    },
  ];

  function isContrabassSection(sectionNames) {
    return sectionNames.some(
      name => name.toLowerCase() === 'contrabass',
    );
  }

  function isViolaSection(sectionNames) {
    return sectionNames.some(
      name => name.toLowerCase() === 'viola',
    );
  }

  const violaBackupEnvKeys = [
    'BACKUP_REPO_URL',
    'BACKUP_REPO_ID',
    'BACKUP_REPO_PW',
  ];

  async function ensureEnvFile() {
    if (!existsSync(playwrightConfigPath)) {
      throw new Error(
        `❌ playwright.config.ts 파일을 찾을 수 없습니다: ${playwrightConfigPath}`,
      );
    }

    if (existsSync(envPath)) {
      return;
    }

    if (!existsSync(envTemplatePath)) {
      throw new Error(
        `❌ .env 템플릿을 찾을 수 없습니다: ${envTemplatePath}`,
      );
    }

    copyFileSync(envTemplatePath, envPath);
    stdout.write(
      `✅ .env 파일이 없어 템플릿을 복사했습니다: ${envPath}\n`,
    );
    await sleep(2500);
  }
  function parseEnvSections(content) {
    const sections = new Map([
      ['root', {}],
    ]);
    let current = 'root';

    for (const rawLine of content.split(/\r?\n/)) {
      const lineText = rawLine.trim();

      if (!lineText) {
        continue;
      }

      const sectionMatch = lineText.match(
        /^#\s*([A-Za-z0-9_-]+)\s*$/,
      );

      if (sectionMatch) {
        current = sectionMatch[1].toLowerCase();

        if (!sections.has(current)) {
          sections.set(current, {});
        }

        continue;
      }

      if (lineText.startsWith('#')) {
        continue;
      }

      Object.assign(
        sections.get(current),
        dotenv.parse(lineText),
      );
    }

    return sections;
  }

  function loadEnvSections(path) {
    if (!existsSync(path)) {
      throw new Error(
        `❌ .env 파일을 찾을 수 없습니다: ${path}`,
      );
    }

    const content = readFileSync(path, 'utf8');

    return {
      content,
      sections: parseEnvSections(content),
      values: dotenv.parse(content),
    };
  }

  function collectSectionValues(
    sections,
    sectionNames,
  ) {
    const values = {};

    for (const name of sectionNames) {
      Object.assign(
        values,
        sections.get(name.toLowerCase()) ?? {},
      );
    }

    for (const key of excludedConfigKeys) {
      delete values[key];
    }

    return values;
  }

  function displayContrabassEnvValues(
    values,
    changedKeys = new Set(),
  ) {
    const keyWidth = Math.max(
      ...contrabassEnvGroups
        .flatMap(group => group.keys)
        .map(key => key.length),
      8,
    );

    for (const [groupIndex, group] of contrabassEnvGroups.entries()) {
      if (groupIndex > 0) {
        stdout.write('\n');
      }

      stdout.write(` ${group.label}\n`);

      for (const key of group.keys) {
        const value = values[key] ?? '';
        const valueColor = changedKeys.has(key)
          ? color.green
          : color.magenta;
        let displayValue = value;
        if (key === 'TEST_VOLUME_TYPE_NAME' && value === '') {
          displayValue = '(사전조건에서 생성한 볼륨 타입 사용)';
        } else if (key === 'PW_MIGRATION_TARGET_HOST' && value === '') {
          displayValue = '(CPU·메모리 사용량이 가장 낮은 호스트 자동)';
        } else if (key === 'PW_MIGRATION_BLOCK') {
          displayValue = value === '1' ? '사용 (로컬 디스크)' : '사용 안 함 (공유 스토리지)';
        }

        stdout.write(
          `   • ${key.padEnd(keyWidth)} : ${valueColor}${displayValue}${color.reset}\n`,
        );
      }
    }
  }

  function displayEnvSection(
    contextLabel,
    values,
    changedKeys = new Set(),
    sectionNames = [],
  ) {
    stdout.write(`\n▶ ${contextLabel}\n`);
    stdout.write(
      `📌 현재 설정된 환경변수\n\n`,
    );

    if (isContrabassSection(sectionNames)) {
      displayContrabassEnvValues(values, changedKeys);
      return;
    }

    displayEnvValues(values, changedKeys);
  }

  function getTemplateDefaults(sectionNames) {
    if (!existsSync(envTemplatePath)) {
      return {};
    }

    const template = loadEnvSections(envTemplatePath);

    return collectSectionValues(
      template.sections,
      sectionNames,
    );
  }

  function hasConfiguredValues(
    values,
    defaultValues = {},
  ) {
    return Object.entries(values).some(([key, value]) => {
      const trimmed = String(value ?? '').trim();

      if (trimmed === '') {
        return false;
      }

      return trimmed !== String(defaultValues[key] ?? '').trim();
    });
  }

  function displayEnvValues(
    values,
    changedKeys = new Set(),
  ) {
    const entries = Object.entries(values);

    if (entries.length === 0) {
      stdout.write(
        `  ${color.dim}(설정된 값 없음)${color.reset}\n`,
      );
      return;
    }

    const keyWidth = Math.max(
      ...entries.map(([key]) => key.length),
      8,
    );

    for (const [key, value] of entries) {
      if (key === 'BACKUP_REPO_URL') {
        stdout.write('\n');
      }

      const valueColor = changedKeys.has(key)
        ? color.green
        : color.magenta;
      const displayValue = key === 'TEST_VOLUME_TYPE_NAME' && value === ''
        ? '(사전조건에서 생성한 볼륨 타입 사용)'
        : value;

      stdout.write(
        `  • ${key.padEnd(keyWidth)} : ${valueColor}${displayValue}${color.reset}\n`,
      );
    }
  }

  function harborImageValue(value) {
    const withoutScheme = String(value)
      .trim()
      .replace(/\/+$/, '')
      .replace(/^https?:\/\//i, '');

    if (!withoutScheme) {
      return '';
    }

    if (withoutScheme.toLowerCase().endsWith(harborImageSuffix)) {
      return withoutScheme;
    }

    return `${withoutScheme}${harborImageSuffix}`;
  }

  function formatEnvValue(value) {
    if (/[\s#"']/.test(value) || value === '') {
      return `"${value
        .replaceAll('\\', '\\\\')
        .replaceAll('"', '\\"')}"`;
    }

    return value;
  }

  function insertSectionAssignments(
    lines,
    sectionName,
    assignments,
  ) {
    if (assignments.length === 0) return;

    const normalizedSectionName = sectionName.toLowerCase();
    const sectionHeaderIndex = normalizedSectionName === 'root'
      ? -1
      : lines.findIndex(rawLine => {
        const match = rawLine.trim().match(
          /^#\s*([A-Za-z0-9_-]+)\s*$/,
        );
        return match?.[1].toLowerCase() === normalizedSectionName;
      });

    if (normalizedSectionName !== 'root' && sectionHeaderIndex < 0) {
      if (lines.at(-1)?.trim()) lines.push('');
      lines.push(`#${sectionName}`, ...assignments);
      return;
    }

    const sectionStart = sectionHeaderIndex + 1;
    const nextSectionOffset = lines
      .slice(sectionStart)
      .findIndex(rawLine => /^#\s*[A-Za-z0-9_-]+\s*$/.test(rawLine.trim()));
    let insertIndex = nextSectionOffset < 0
      ? lines.length
      : sectionStart + nextSectionOffset;

    while (insertIndex > sectionStart && !lines[insertIndex - 1].trim()) {
      insertIndex -= 1;
    }

    lines.splice(insertIndex, 0, ...assignments);
  }

  function updateEnvFile(path, updates, sectionNames) {
    const content = readFileSync(path, 'utf8');
    const newline = content.includes('\r\n')
      ? '\r\n'
      : '\n';
    const lines = content.split(/\r?\n/);

    const updatedKeys = new Set();
    const nextLines = lines.map(rawLine => {
      const trimmed = rawLine.trim();

      if (!trimmed || trimmed.startsWith('#')) {
        return rawLine;
      }

      const match = trimmed.match(
        /^([A-Za-z_][A-Za-z0-9_]*)\s*=/,
      );

      if (!match) {
        return rawLine;
      }

      const key = match[1];

      if (!(key in updates)) {
        return rawLine;
      }

      updatedKeys.add(key);
      return `${key}=${formatEnvValue(updates[key])}`;
    });

    const missingKeys = Object.keys(updates)
      .filter(key => !updatedKeys.has(key));

    if (missingKeys.length > 0) {
      const templateSections = loadEnvSections(envTemplatePath).sections;

      for (const sectionName of sectionNames) {
        const templateValues = templateSections.get(
          sectionName.toLowerCase(),
        ) ?? {};
        const sectionKeys = missingKeys.filter(key => key in templateValues);

        insertSectionAssignments(
          nextLines,
          sectionName,
          sectionKeys.map(key => (
            `${key}=${formatEnvValue(updates[key])}`
          )),
        );
        sectionKeys.forEach(key => updatedKeys.add(key));
      }

      const unmatchedKeys = missingKeys
        .filter(key => !updatedKeys.has(key));
      insertSectionAssignments(
        nextLines,
        sectionNames.at(-1) ?? 'root',
        unmatchedKeys.map(key => (
          `${key}=${formatEnvValue(updates[key])}`
        )),
      );
    }

    writeFileSync(
      path,
      nextLines.join(newline),
    );
  }

  async function promptEnvUpdates(
    input,
    values,
    promptLabel,
    redraw,
    {
      indexOffset = 0,
      total,
    } = {},
  ) {
    const entries = Object.entries(values);

    if (entries.length === 0) {
      stdout.write(
        `\n${color.dim}수정할 환경변수가 없습니다.${color.reset}\n`,
      );
      return {};
    }

    const updates = {};
    let index = 0;

    while (index < entries.length) {
      const [key, current] = entries[index];
      const value = updates[key] ?? current;

      redraw?.(
        {
          ...values,
          ...updates,
        },
        new Set(
          Object.keys(updates)
            .filter(name => updates[name] !== values[name]),
        ),
      );
      printEnvPromptGuide(promptLabel, {
        quitAction: '취소',
      });
      printEnvPromptItem({
        index: indexOffset + index + 1,
        total: total ?? entries.length,
        key,
        value,
      });

      const answer = (await input.question(
        envPromptQuestion(key, current),
      )).trim();
      const command = answer.toLowerCase();

      if (command === 'q') {
        return QUIT;
      }

      if (command === 'b') {
        if (index === 0) {
          return BACK;
        }

        index -= 1;
        continue;
      }

      if (
        key === 'TEST_LIVE_BLOCK_MIGRATION'
        && answer !== ''
        && !/^(true|false)$/i.test(answer)
      ) {
        stdout.write(
          `\n${color.red}❌ TEST_LIVE_BLOCK_MIGRATION은 true 또는 false만 입력할 수 있습니다.${color.reset}\n\n`,
        );
        await input.question('[Enter] 계속 진행');
        continue;
      }

      if (
        key === 'PW_MIGRATION_BLOCK'
        && answer !== ''
        && !/^[01]$/.test(answer)
      ) {
        stdout.write(
          `\n${color.red}❌ PW_MIGRATION_BLOCK은 0 또는 1만 입력할 수 있습니다.${color.reset}\n\n`,
        );
        await input.question('[Enter] 계속 진행');
        continue;
      }

      const nextValue = answer === ''
        ? value
        : key === 'TEST_LIVE_BLOCK_MIGRATION'
          ? command
          : answer;

      if (key === 'HARBOR_URL' && answer !== '') {
        const harborImage = harborImageValue(answer);

        if (!harborImage) {
          stdout.write(
            `\n${color.red}❌ HARBOR_URL에 Harbor 주소를 입력해주세요.${color.reset}\n`,
          );
          stdout.write(
            `   예: 306tst.harbor.bf.okestro.cloud\n\n`,
          );
          await input.question('[Enter] 계속 진행');
          continue;
        }

        updates[key] = harborImage;
        index += 1;
        continue;
      }

      if (
        key === 'BACKUP_REPO_URL'
        && String(nextValue).trim() !== ''
        && !/^https?:\/\//i.test(String(nextValue).trim())
      ) {
        stdout.write(
          `\n${color.red}❌ BACKUP_REPO_URL에는 http:// 또는 https://를 포함해 작성해주세요.${color.reset}\n`,
        );
        stdout.write(
          `   예: http://10.255.57.72:9001 or http://10.255.12.231:8888/\n\n`,
        );
        await input.question('[Enter] 계속 진행');
        continue;
      }

      updates[key] = nextValue;
      index += 1;
    }

    return updates;
  }

  async function confirmEnvSection(
    input,
    contextLabel,
    sectionNames,
    promptLabel,
    selectOptions = {},
    redraw,
    configureFromApi,
  ) {
    let showSelectionMenu = false;
    let emptyConfigNotice = '';

    while (true) {
      let env = loadEnvSections(envPath);
      const template = loadEnvSections(envTemplatePath);
      const sectionValues = {
        ...collectSectionValues(template.sections, sectionNames),
        ...collectSectionValues(env.sections, sectionNames),
      };

      const contrabassApiMenu = Boolean(configureFromApi)
        && isContrabassSection(sectionNames);
      const keepLabel = contrabassApiMenu
        ? continueTestConfigLabel
        : keepEnvConfigLabel;
      const actions = contrabassApiMenu
        ? [
          verificationEnvConfigLabel,
          testEnvConfigLabel,
          keepLabel,
        ]
        : [
          '새로운 설정 적용',
          keepLabel,
        ];
      const templateDefaults = getTemplateDefaults(sectionNames);
      const hasConfig = hasConfiguredValues(
        sectionValues,
        templateDefaults,
      );

      if (hasConfig) {
        emptyConfigNotice = '';
      }

      let action;

      if (hasConfig || contrabassApiMenu || showSelectionMenu) {
        action = await select(
          input,
          actions,
          {
            ...selectOptions,
            menuGuide: contrabassApiMenu
              ? printContrabassEnvSetupGuide
              : undefined,
            spacerAfterIndexes: contrabassApiMenu
              ? [1]
              : [],
            spacerBeforeBackLabel: Boolean(contrabassApiMenu),
            redraw: () => {
              redraw?.();
              displayEnvSection(
                contextLabel,
                sectionValues,
                new Set(),
                sectionNames,
              );

              if (emptyConfigNotice) {
                stdout.write(
                  `\n${color.red}❌ ${emptyConfigNotice}${color.reset}\n`,
                );
              }
            },
          },
        );

        if (action === BACK) {
          return BACK;
        }
      } else {
        redraw?.();
        displayEnvSection(
          contextLabel,
          sectionValues,
          new Set(),
          sectionNames,
        );
        action = '새로운 설정 적용';
      }

      if (action === keepLabel) {
        if (!hasConfig) {
          emptyConfigNotice = isContrabassSection(sectionNames)
            ? '설정된 환경변수가 없습니다. 검증 환경 설정 또는 테스트 환경 설정을 진행해 주세요.'
            : '설정된 환경변수가 없습니다. 새로운 설정 적용을 진행해 주세요.';
          showSelectionMenu = true;
          continue;
        }

        return env;
      }

      const displayEnvState = (
        pendingValues = {},
        changedKeys = new Set(),
      ) => {
        redraw?.();
        displayEnvSection(
          contextLabel,
          {
            ...sectionValues,
            ...pendingValues,
          },
          changedKeys,
          sectionNames,
        );
      };

      let updates;
      if (action === verificationEnvConfigLabel) {
        const verificationAction = await select(
          input,
          [
            apiEnvConfigLabel,
            manualEnvConfigLabel,
            keepEnvConfigLabel,
          ],
          {
            backLabel: '이전 메뉴로 돌아가기',
            heading: `▶ ${verificationEnvConfigLabel}`,
            redraw: () => {
              displayEnvState();
            },
          },
        );

        if (
          verificationAction === BACK
          || verificationAction === keepEnvConfigLabel
        ) {
          showSelectionMenu = true;
          redraw?.();
          continue;
        }

        if (verificationAction === apiEnvConfigLabel) {
          try {
            updates = await configureFromApi(
              input,
              env,
              displayEnvState,
            );
          } catch (error) {
            redraw?.();
            stdout.write(
              `\n${color.red}❌ ${error instanceof Error ? error.message : String(error)}${color.reset}\n\n`,
            );
            await input.question('[Enter] 계속 진행');
            continue;
          }
        } else {
          const verificationValues = Object.fromEntries(
            contrabassVerificationEnvKeys.map(key => [
              key,
              sectionValues[key] ?? '',
            ]),
          );
          updates = await promptEnvUpdates(
            input,
            verificationValues,
            `${promptLabel} 검증`,
            (currentValues, changedKeys) => {
              redraw?.();
              displayEnvSection(
                contextLabel,
                {
                  ...sectionValues,
                  ...currentValues,
                },
                changedKeys,
                sectionNames,
              );
            },
          );
        }
      } else if (
        isViolaSection(sectionNames)
        && action === '새로운 설정 적용'
        && configureFromApi
      ) {
        const backupValues = Object.fromEntries(
          violaBackupEnvKeys.map(key => [
            key,
            sectionValues[key] ?? '',
          ]),
        );
        const promptBackup = async apiUpdates => {
          const apiChanged = new Set(
            Object.keys(apiUpdates).filter(
              name => apiUpdates[name] !== sectionValues[name],
            ),
          );
          const backupUpdates = await promptEnvUpdates(
            input,
            backupValues,
            promptLabel,
            (currentValues, changedKeys) => {
              redraw?.();
              displayEnvSection(
                contextLabel,
                {
                  ...sectionValues,
                  ...apiUpdates,
                  ...currentValues,
                },
                new Set([
                  ...apiChanged,
                  ...changedKeys,
                ]),
                sectionNames,
              );
            },
            {
              indexOffset: Object.keys(apiUpdates).length,
              total: Object.keys(apiUpdates).length + violaBackupEnvKeys.length,
            },
          );

          if (backupUpdates === QUIT || backupUpdates === BACK) {
            return backupUpdates;
          }

          return {
            ...apiUpdates,
            ...backupUpdates,
          };
        };

        try {
          updates = await configureFromApi(
            input,
            {
              values: {
                ...env.values,
                ...sectionValues,
              },
            },
            displayEnvState,
            {
              total: 4 + violaBackupEnvKeys.length,
              onComplete: promptBackup,
            },
          );
        } catch (error) {
          redraw?.();
          stdout.write(
            `\n${color.red}❌ ${error instanceof Error ? error.message : String(error)}${color.reset}\n\n`,
          );
          await input.question('[Enter] 계속 진행');
          showSelectionMenu = true;
          continue;
        }
      } else if (
        action === testEnvConfigLabel
        && configureFromApi
        && isContrabassSection(sectionNames)
      ) {
        const testAction = await select(
          input,
          [
            testMigrationApiEnvConfigLabel,
            manualEnvConfigLabel,
            keepEnvConfigLabel,
          ],
          {
            backLabel: '이전 메뉴로 돌아가기',
            heading: `▶ ${testEnvConfigLabel}`,
            redraw: () => {
              displayEnvState();
            },
          },
        );

        if (
          testAction === BACK
          || testAction === keepEnvConfigLabel
        ) {
          showSelectionMenu = true;
          redraw?.();
          continue;
        }

        if (testAction === testMigrationApiEnvConfigLabel) {
          let migrationUpdates;
          try {
            const { configureContrabassMigrationFromApi } = await import(
              contrabassMigrationApiConfigPath
            );
            migrationUpdates = await configureContrabassMigrationFromApi(
              input,
              {
                values: {
                  ...env.values,
                  ...sectionValues,
                },
              },
              displayEnvState,
              {
                stepTotal: contrabassTestEnvApiSettingStepTotal,
              },
            );
          } catch (error) {
            redraw?.();
            stdout.write(
              `\n${color.red}❌ ${error instanceof Error ? error.message : String(error)}${color.reset}\n\n`,
            );
            await input.question('[Enter] 계속 진행');
            continue;
          }

          if (
            migrationUpdates === QUIT
            || migrationUpdates === BACK
          ) {
            updates = migrationUpdates;
          } else {
            const valuesAfterMigration = {
              ...sectionValues,
              ...migrationUpdates,
            };
            const manualUpdates = await promptEnvUpdates(
              input,
              Object.fromEntries(
                contrabassTestEnvPromptKeys.map(key => [
                  key,
                  valuesAfterMigration[key] ?? '',
                ]),
              ),
              `${promptLabel} 테스트`,
              (currentValues, changedKeys) => {
                redraw?.();
                displayEnvSection(
                  contextLabel,
                  {
                    ...valuesAfterMigration,
                    ...currentValues,
                  },
                  changedKeys,
                  sectionNames,
                );
              },
              {
                indexOffset: CONTRABASS_TEST_MIGRATION_API_STEP_COUNT,
                total: contrabassTestEnvApiSettingStepTotal,
              },
            );

            if (
              manualUpdates === QUIT
              || manualUpdates === BACK
            ) {
              updates = manualUpdates;
            } else {
              updates = {
                ...migrationUpdates,
                ...manualUpdates,
              };
            }
          }
        } else {
          updates = await promptEnvUpdates(
            input,
            Object.fromEntries(
              contrabassTestEnvKeys.map(key => [
                key,
                sectionValues[key] ?? '',
              ]),
            ),
            `${promptLabel} 테스트`,
            (currentValues, changedKeys) => {
              redraw?.();
              displayEnvSection(
                contextLabel,
                {
                  ...sectionValues,
                  ...currentValues,
                },
                changedKeys,
                sectionNames,
              );
            },
          );
        }
      } else {
        const valuesToPrompt = (
          action === testEnvConfigLabel && configureFromApi
        )
          ? Object.fromEntries(
            contrabassTestEnvKeys.map(key => [
              key,
              sectionValues[key] ?? '',
            ]),
          )
          : sectionValues;

        updates = await promptEnvUpdates(
          input,
          valuesToPrompt,
          promptLabel,
          (currentValues, changedKeys) => {
            redraw?.();
            displayEnvSection(
              contextLabel,
              {
                ...sectionValues,
                ...currentValues,
              },
              changedKeys,
              sectionNames,
            );
          },
        );
      }

      if (updates === QUIT || updates === BACK) {
        showSelectionMenu = true;
        redraw?.();
        continue;
      }

      if (Object.keys(updates).length > 0) {
        updateEnvFile(envPath, updates, sectionNames);
      }

      env = loadEnvSections(envPath);
      const savedValues = collectSectionValues(
        env.sections,
        sectionNames,
      );
      const savedChangedKeys = new Set(
        Object.keys(updates)
          .filter(name => updates[name] !== sectionValues[name]),
      );

      stdout.write('\n');
      if (isContrabassSection(sectionNames)) {
        displayContrabassEnvValues(savedValues, savedChangedKeys);
      } else {
        displayEnvValues(savedValues, savedChangedKeys);
      }
      await sleep(3000);

      if (
        configureFromApi
        && (
          action === verificationEnvConfigLabel
          || action === testEnvConfigLabel
        )
      ) {
        showSelectionMenu = true;
        continue;
      }

      return env;
    }
  }
  function sleep(ms) {
    return new Promise(done => {
      setTimeout(done, ms);
    });
  }

  return {
    envPath,
    ensureEnvFile,
    loadEnv: () => loadEnvSections(envPath),
    updateEnv(updates, sectionNames = ['viola']) {
      updateEnvFile(envPath, updates, sectionNames);
      return loadEnvSections(envPath);
    },
    confirmEnvSection,
  };
}
