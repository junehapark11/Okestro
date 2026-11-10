// 증적 이미지 삽입 자체 점검 (외부 서버·브라우저 불필요)
// 실행: node common/reporting/integration/evidence.selftest.mjs
import assert from 'node:assert/strict';
import {
  mkdirSync,
  mkdtempSync,
  rmSync,
  utimesSync,
  writeFileSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

import ExcelJS from 'exceljs';

import {
  latestImageUploadRunDir,
} from './contrabass-image-upload-evidence.mjs';
import {
  tcIdFromFileName,
} from './evidence-naming.mjs';
import {
  compareEvidenceImages,
  groupImagesByTc,
  isFinalShot,
} from './evidence-images.mjs';
import {
  fitImageBox,
  insertEvidenceIntoSheet,
  prepareEvidenceSheets,
} from './image_xlsx/patch-sheet.mjs';
import {
  decodePngToRgb,
  encodeRgbToPng,
  readImageSize,
  shrinkEvidenceImage,
} from './image_xlsx/resize.mjs';

function gradientPng(width, height) {
  const data = Buffer.alloc(width * height * 3);

  for (let y = 0; y < height; y += 1) {
    for (let x = 0; x < width; x += 1) {
      const p = (y * width + x) * 3;
      data[p] = x % 256;
      data[p + 1] = y % 256;
      data[p + 2] = (x + y) % 256;
    }
  }

  return encodeRgbToPng({ width, height, data });
}

function img(name, stamp, mtimeMs) {
  return {
    path: `/run/${stamp}/${name}`,
    name,
    stamp,
    mtimeMs,
    tcId: tcIdFromFileName(name),
  };
}

test('파일명에서 TC ID 추출', () => {
  assert.equal(tcIdFromFileName('INT-CON-021-before-resize.png'), 'INT-CON-021');
  assert.equal(tcIdFromFileName('INT-CON-064-01-listener-form.png'), 'INT-CON-064');
  assert.equal(tcIdFromFileName('INT_CON_016-failure.png'), 'INT-CON-016');
  assert.equal(tcIdFromFileName('int-vio-003.png'), 'INT-VIO-003');
  assert.equal(tcIdFromFileName('keypair_filled_form.png'), '');
  assert.equal(tcIdFromFileName('scale_web_console-failure.png'), '');
  assert.equal(tcIdFromFileName('INT-CON-0211x.png'), '');
});

test('정렬: run 순 → 촬영(mtime) 순, success/failure 는 맨 뒤', () => {
  assert.ok(isFinalShot('INT-CON-039-delete-success.png'));
  assert.ok(isFinalShot('INT-CON-016-failure.png'));
  assert.ok(!isFinalShot('INT-CON-021-resize-selected.png'));

  const images = [
    img('INT-CON-018-success.png', '261030144736', 300),
    img('INT-CON-018-volume-snapshot.png', '261030144736', 400),
    img('INT-CON-018-instance-snapshot-tab.png', '261030144736', 100),
    img('INT-CON-018-failure.png', '261030130925', 900),
    img('INT-CON-018-step.png', '261030130925', 950),
    img('keypair_filled_form.png', '261030144736', 50),
  ];
  const { byTc, unmatched } = groupImagesByTc([...images, images[0]]);

  assert.deepEqual(
    byTc.get('INT-CON-018').map(i => `${i.stamp}/${i.name}`),
    [
      '261030130925/INT-CON-018-step.png',
      '261030130925/INT-CON-018-failure.png',
      '261030144736/INT-CON-018-instance-snapshot-tab.png',
      '261030144736/INT-CON-018-volume-snapshot.png',
      '261030144736/INT-CON-018-success.png',
    ],
  );
  assert.equal(unmatched.length, 1);
  assert.equal([...images].sort(compareEvidenceImages).length, images.length);
});

test('PNG 축소: 비율 유지·무손실 왕복', () => {
  const png = gradientPng(1920, 1080);
  const decoded = decodePngToRgb(png);
  assert.ok(decodePngToRgb(encodeRgbToPng(decoded)).data.equals(decoded.data));

  const out = shrinkEvidenceImage(png, { maxWidth: 960 });
  assert.equal(out.resized, true);
  assert.equal(out.width, 960);
  assert.equal(out.height, 540);
  assert.deepEqual(readImageSize(out.buffer), { width: 960, height: 540, extension: 'png' });
  assert.ok(out.buffer.length < png.length);
});

test('PNG 축소 실패 시 원본 사용 (예외 없음)', () => {
  const png = gradientPng(1600, 40);
  const broken = Buffer.from(png);
  broken.fill(0x41, 41, broken.length - 12);

  const out = shrinkEvidenceImage(broken, { maxWidth: 960 });
  assert.equal(out.resized, false);
  assert.equal(out.buffer, broken);
  assert.match(out.warning, /원본 사용/);

  const unknown = shrinkEvidenceImage(Buffer.from('not an image'), { maxWidth: 960 });
  assert.equal(unknown.resized, false);
  assert.ok(unknown.warning);

  const small = gradientPng(800, 300);
  assert.equal(shrinkEvidenceImage(small, { maxWidth: 960 }).buffer, small);
});

test('표시 크기: 셀 너비에 맞추고 비율 유지', () => {
  const box = fitImageBox(960, 540, 448);
  assert.equal(box.width, 440);
  assert.equal(box.height, 248);
  const tall = fitImageBox(400, 2000, 448);
  assert.equal(tall.height, 320);
  assert.equal(tall.width, 64);
});

test('증적 시트 삽입: TC 행·가로 확장·망별 시트·깨진 이미지 경고', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'evidence-selftest-'));

  try {
    const files = {
      a: join(dir, 'INT-CON-002-step.png'),
      b: join(dir, 'INT-CON-002-success.png'),
      c: join(dir, 'INT-CON-005-failure.png'),
      d: join(dir, 'INT-CON-002-broken.png'),
      e: join(dir, 'INT-CON-999-success.png'),
    };
    writeFileSync(files.a, gradientPng(1920, 1080));
    writeFileSync(files.b, gradientPng(1920, 1080));
    writeFileSync(files.c, gradientPng(1280, 720));
    writeFileSync(files.d, Buffer.from('broken'));
    writeFileSync(files.e, gradientPng(100, 50));
    utimesSync(files.a, 1, 1);

    const wb = new ExcelJS.Workbook();
    const sheet = wb.addWorksheet('3-1. CONTRABASS_증적');
    sheet.columns = [{ width: 4.7 }, { width: 12.8 }, { width: 91.8 }, { width: 63.27 }];
    sheet.getRow(3).values = ['NO', 'TC ID', '시나리오 명', '증적'];
    sheet.getRow(4).values = ['NO', 'TC ID', '시나리오 명', '증적'];
    sheet.mergeCells('D3:D4');
    ['INT-CON-001', 'INT-CON-002', 'INT-CON-003', 'INT-CON-004', 'INT-CON-005'].forEach((tc, i) => {
      sheet.getRow(5 + i).values = [i + 1, tc, `시나리오 ${i + 1}`];
    });

    const targets = prepareEvidenceSheets(wb, 'contrabass', ['운영망', '검증망']);
    assert.deepEqual(
      wb.worksheets.map(s => s.name),
      ['3-1. CONTRABASS_증적(운영망)', '3-1. CONTRABASS_증적(검증망)'],
    );

    const list = [
      { path: files.a, name: 'INT-CON-002-step.png', stamp: 's', mtimeMs: 1 },
      { path: files.d, name: 'INT-CON-002-broken.png', stamp: 's', mtimeMs: 2 },
      { path: files.b, name: 'INT-CON-002-success.png', stamp: 's', mtimeMs: 3 },
      { path: files.c, name: 'INT-CON-005-failure.png', stamp: 's', mtimeMs: 4 },
      { path: files.e, name: 'INT-CON-999-success.png', stamp: 's', mtimeMs: 5 },
    ].map(i => ({ ...i, tcId: tcIdFromFileName(i.name) }));
    const { byTc } = groupImagesByTc(list);
    const st = await insertEvidenceIntoSheet(wb, targets[0].sheet, byTc);

    // 형식을 알 수 없는 파일은 넣지 않고 경고만 (결과서 생성은 계속)
    assert.equal(st.images, 3);
    assert.equal(st.tcWithImages, 2);
    assert.equal(st.notInSheet.length, 1);
    assert.ok(st.warnings.some(w => w.includes('INT-CON-002-broken.png')));

    const anchors = targets[0].sheet.getImages()
      .map(i => `${i.range.tl.nativeRow + 1}:${i.range.tl.nativeCol + 1}`);
    assert.deepEqual(anchors, ['6:4', '6:5', '9:4']);
    assert.equal(targets[0].sheet.getCell('D6').value, 'INT-CON-002-step.png');
    assert.equal(targets[0].sheet.getCell('E6').value, 'INT-CON-002-success.png');
    assert.equal(targets[0].sheet.getColumn(6).width, 63.27);
    assert.ok(targets[0].sheet.model.merges.includes('D3:F4'));
    assert.equal(targets[1].sheet.getImages().length, 0);
    assert.equal(targets[1].sheet.getCell('A1').value, '증적 (검증망)');

    const out = join(dir, 'out.xlsx');
    await wb.xlsx.writeFile(out);
    const back = new ExcelJS.Workbook();
    await back.xlsx.readFile(out);
    assert.equal(back.worksheets[0].getImages().length, 3);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('01_preconditions: 이미지 업로드 run 폴더는 stamp 최신으로 고른다', () => {
  const dir = mkdtempSync(join(tmpdir(), 'upload-evidence-'));

  try {
    const older = join(dir, '261101120000');
    const newer = join(dir, '261102120000-내부망');
    mkdirSync(older, { recursive: true });
    mkdirSync(newer, { recursive: true });
    writeFileSync(join(older, 'INT-CON-001-success.png'), '');
    writeFileSync(join(older, 'INT-CON-004-success.png'), 'a');
    writeFileSync(join(newer, 'INT-CON-004-success.png'), 'b');

    assert.equal(latestImageUploadRunDir(dir), newer);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
