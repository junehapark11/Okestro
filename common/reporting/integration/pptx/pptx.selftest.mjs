// PPT 증적 결과서 자체 점검 (외부 서버·브라우저·PowerPoint 불필요)
// 실행: node common/reporting/integration/pptx/pptx.selftest.mjs
import assert from 'node:assert/strict';
import {
  mkdtempSync,
  rmSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import {
  dirname,
  join,
  resolve,
} from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

import { readFile } from 'node:fs/promises';

import {
  combineResultsAcrossEnvs,
  countResults,
  pptProducts,
  toPptResult,
} from './build-ppt.mjs';
import {
  isFailureShot,
  layoutEvidencePages,
  pickRepresentative,
} from './evidence-layout.mjs';
import {
  PptxPackage,
} from './package.mjs';
import {
  ZipArchive,
  crc32,
} from './zip.mjs';
import {
  cellAfterLabel,
  findShape,
  setBodyText,
  setCellAfterLabel,
} from './slide-xml.mjs';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '../../../..');
const CB_TEMPLATE = join(ROOT, 'report/tc_template/QA_Contrabass_Test_Capture_Template.pptx');

const GEOMETRY = {
  cell: { x: 0, y: 0, w: 6553200, h: 4038600 },
  body: { x: 0, y: 0, w: 11049000, h: 4038600 },
};

function images(names) {
  return names.map(name => ({ name, width: 1920, height: 1080 }));
}

test('결과 변환: N/A는 BLOCK, 망이 여러 개면 FAIL > PASS > BLOCK', () => {
  assert.equal(toPptResult('PASS'), 'PASS');
  assert.equal(toPptResult('FAIL'), 'FAIL');
  assert.equal(toPptResult('N/A'), 'BLOCK');

  const combined = combineResultsAcrossEnvs({
    envs: [
      { env: '운영망', rows: { A: { result: 'PASS' }, B: { result: 'N/A' }, C: { result: 'PASS' } } },
      { env: '외부망', rows: { A: { result: 'FAIL' }, B: { result: 'PASS' } } },
    ],
  });

  assert.deepEqual(Object.fromEntries(combined), { A: 'FAIL', B: 'PASS', C: 'PASS' });
  assert.deepEqual(countResults(combined), { PASS: 2, FAIL: 1, BLOCK: 0 });
  assert.deepEqual(pptProducts('both'), ['contrabass', 'viola']);
  assert.deepEqual(pptProducts('viola'), ['viola']);
  assert.deepEqual(pptProducts('both', [{ product: 'contrabass' }]), ['contrabass']);
});

test('증적 배치: 첫 페이지는 최종 캡처 1장, 나머지는 2장씩', () => {
  const list = images(['T-1.png', 'T-2.png', 'T-success.png', 'T-3.png', 'T-4.png']);
  assert.equal(pickRepresentative(list), 2);

  const pages = layoutEvidencePages(list, GEOMETRY);
  assert.deepEqual(pages.map(p => p.kind), ['template', 'evidence', 'evidence']);
  assert.deepEqual(pages.map(p => p.items.length), [1, 2, 2]);
  assert.equal(pages[0].items[0].image.name, 'T-success.png');
  assert.deepEqual(pages.slice(1).flatMap(p => p.items.map(i => i.image.name)), ['T-1.png', 'T-2.png', 'T-3.png', 'T-4.png']);

  for (const page of pages) {
    const box = page.kind === 'template' ? GEOMETRY.cell : GEOMETRY.body;

    for (const item of page.items) {
      assert.ok(item.x >= box.x && item.x + item.cx <= box.x + box.w + 1, 'x within box');
      assert.ok(item.y >= box.y && item.caption.y + item.caption.cy <= box.y + box.h + 1, 'y within box');
      assert.ok(Math.abs(item.cx / item.cy - 1920 / 1080) < 0.01, 'aspect kept');
    }
  }

  // 같은 페이지 이미지끼리 겹치지 않음
  const [a, b] = pages[1].items;
  assert.ok(a.x + a.cx <= b.x);
});

test('대표 이미지: FAIL은 실패 캡처, 그 외는 성공 캡처 우선', () => {
  const list = images(['T-1.png', 'T-failure.png', 'T-2.png', 'T-success.png', 'T-3.png']);

  assert.equal(pickRepresentative(list, 'FAIL'), 1);
  assert.equal(pickRepresentative(list, 'PASS'), 3);
  assert.equal(pickRepresentative(images(['T-1.png', 'T-failure.png']), 'PASS'), 1);
  assert.equal(pickRepresentative(images(['T-1.png', 'T-2.png']), 'FAIL'), 1);
  assert.equal(layoutEvidencePages(list, GEOMETRY, 'FAIL')[0].items[0].image.name, 'T-failure.png');
  assert.ok(isFailureShot('INT-CON-026-failure.png'));
  assert.ok(!isFailureShot('INT-CON-026-success.png'));
});

test('이미지가 없거나 1장이면 템플릿 페이지 하나', () => {
  assert.deepEqual(layoutEvidencePages([], GEOMETRY).map(p => p.items.length), [0]);
  assert.deepEqual(layoutEvidencePages(images(['a.png']), GEOMETRY).map(p => p.kind), ['template']);
  assert.deepEqual(layoutEvidencePages(images(['a.png', 'b.png']), GEOMETRY).map(p => p.items.length), [1, 1]);
});

test('setBodyText: 문단 네임스페이스·서식 유지, 특수문자 이스케이프', () => {
  const cell = '<a:tc><a:txBody><a:bodyPr /><a:p xmlns:a="NS"><a:r><a:rPr sz="1000" /><a:t>old</a:t></a:r></a:p></a:txBody></a:tc>';
  const out = setBodyText(cell, 'x < y & $& z', { color: 'D93025' });

  assert.match(out, /<a:p xmlns:a="NS">/);
  assert.match(out, /<a:t>x &lt; y &amp; \$&amp; z<\/a:t>/);
  assert.match(out, /<a:rPr sz="1000"><a:solidFill><a:srgbClr val="D93025" \/>/);
});

test('템플릿: TC 슬라이드 도형·라벨 인식, 복제·삭제 후 저장된 패키지 정합성', async () => {
  const pkg = await PptxPackage.open(CB_TEMPLATE);
  const tcSlides = pkg.slides.filter(s => findShape(s.xml, 'evidence-and-steps'));

  assert.ok(tcSlides.length > 0);
  assert.equal(cellAfterLabel(tcSlides[0].xml, 'TC_ID'), 'INT-CON-001');

  const first = tcSlides[0];
  first.xml = setCellAfterLabel(first.xml, '결과', 'FAIL');
  const clone = pkg.cloneSlide(first);
  pkg.addImage(clone, Buffer.from('89504e470d0a1a0a', 'hex'), 'png');

  for (const slide of tcSlides.slice(1)) {
    pkg.removeSlide(slide);
  }

  const dir = mkdtempSync(join(tmpdir(), 'pptx-selftest-'));

  try {
    const out = join(dir, 'out.pptx');
    await pkg.save(out);

    const zip = ZipArchive.read(await readFile(out));
    const pres = zip.text('ppt/presentation.xml');
    const rels = zip.text('ppt/_rels/presentation.xml.rels');
    const types = zip.text('[Content_Types].xml');
    const sldIds = [...pres.matchAll(/<p:sldId\s[^>]*r:id="([^"]+)"/g)].map(m => m[1]);

    assert.equal(sldIds.length, pkg.slides.length);

    for (const rid of sldIds) {
      const target = rels.match(new RegExp(`Target="/([^"]+)" Id="${rid}"`))?.[1];
      assert.ok(target && zip.has(target), `slide part for ${rid}`);
      assert.ok(types.includes(`PartName="/${target}"`), `content type for ${target}`);
    }

    // 지운 슬라이드 파트·노트는 남지 않음
    for (const slide of tcSlides.slice(1)) {
      assert.equal(zip.has(slide.path), false);
    }

    const cloneRels = zip.text(`ppt/slides/_rels/${clone.path.split('/').pop()}.rels`);
    assert.doesNotMatch(cloneRels, /notesSlide/);
    assert.match(cloneRels, /evidence_1\.png/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('내장 zip: 읽기·쓰기 왕복, 원본 항목 보존, CRC', async () => {
  assert.equal(crc32(Buffer.from('123456789')), 0xcbf43926);

  const src = await readFile(CB_TEMPLATE);
  const zip = ZipArchive.read(src);
  const names = zip.names();
  const before = Object.fromEntries(names.map(n => [n, zip.buffer(n)]));

  zip.set('ppt/한글 경로.txt', '내용 $& <x>');
  zip.set('ppt/blob.bin', Buffer.alloc(3000, 7));
  zip.remove(names[names.length - 1]);

  const again = ZipArchive.read(zip.toBuffer());

  assert.deepEqual(again.names(), [...names.slice(0, -1), 'ppt/한글 경로.txt', 'ppt/blob.bin']);
  assert.equal(again.text('ppt/한글 경로.txt'), '내용 $& <x>');
  assert.deepEqual(again.buffer('ppt/blob.bin'), Buffer.alloc(3000, 7));

  for (const name of names.slice(0, -1)) {
    assert.deepEqual(again.buffer(name), before[name], name);
  }
});
