// pptx 패키지(zip) 조작 — 슬라이드 순서·복제·삭제·이미지 추가
// 템플릿 XML을 그대로 두고 필요한 부분만 바꾸기 위해 zip 파트를 직접 다룹니다(내장 zip.mjs, 외부 모듈 없음).
import {
  readFile,
  writeFile,
} from 'node:fs/promises';
import {
  posix,
} from 'node:path';

import {
  ZipArchive,
} from './zip.mjs';

const REL_NS_SLIDE = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide';
const REL_NS_IMAGE = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships/image';
const REL_NS_NOTES = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships/notesSlide';
const SLIDE_CONTENT_TYPE = 'application/vnd.openxmlformats-officedocument.presentationml.slide+xml';
const IMAGE_CONTENT_TYPES = {
  png: 'image/png',
  jpeg: 'image/jpeg',
  jpg: 'image/jpeg',
};

export function escapeXml(text) {
  return String(text ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

export function unescapeXml(text) {
  return String(text ?? '')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&apos;/g, '\'')
    .replace(/&amp;/g, '&');
}

function attr(tag, name) {
  return tag.match(new RegExp(`\\s${name}="([^"]*)"`))?.[1];
}

/** rels Target(절대 `/ppt/...` 또는 상대 `slides/...`) → zip 경로(`ppt/...`) */
function resolveTarget(baseDir, target) {
  if (target.startsWith('/')) {
    return target.slice(1);
  }

  return posix.normalize(posix.join(baseDir, target));
}

function relsPathOf(partPath) {
  return posix.join(posix.dirname(partPath), '_rels', `${posix.basename(partPath)}.rels`);
}

function parseRels(xml) {
  return [...String(xml ?? '').matchAll(/<Relationship\s[^>]*?\/?>/g)].map(m => ({
    tag: m[0],
    id: attr(m[0], 'Id'),
    type: attr(m[0], 'Type'),
    target: attr(m[0], 'Target'),
  }));
}

export class PptxPackage {
  /** @param {ZipArchive} zip */
  constructor(zip) {
    this.zip = zip;
    this.slides = [];
    this.seq = 0;
  }

  static async open(filePath) {
    const zip = ZipArchive.read(await readFile(filePath));
    const pkg = new PptxPackage(zip);
    await pkg.#loadSlides();
    return pkg;
  }

  async #text(path) {
    return this.zip.text(path);
  }

  async #loadSlides() {
    this.presentationXml = await this.#text('ppt/presentation.xml');
    this.presentationRelsXml = await this.#text('ppt/_rels/presentation.xml.rels');
    this.contentTypesXml = await this.#text('[Content_Types].xml');

    const rels = parseRels(this.presentationRelsXml);
    const sldIds = [...this.presentationXml.matchAll(/<p:sldId\s[^>]*?\/>/g)].map(m => m[0]);

    for (const tag of sldIds) {
      const rid = attr(tag, 'r:id');
      const rel = rels.find(r => r.id === rid);

      if (!rel) {
        continue;
      }

      const path = resolveTarget('ppt', rel.target);
      const relsPath = relsPathOf(path);

      this.slides.push({
        key: path,
        path,
        xml: await this.#text(path),
        relsXml: await this.#text(relsPath) ?? '',
        // 원본 슬라이드에서 가져온 파트(노트 등)는 저장 시 그대로 유지
        original: true,
      });
    }

    const nums = this.zip.names()
      .map(name => name.match(/^ppt\/slides\/slide(\d+)\.xml$/)?.[1])
      .filter(Boolean)
      .map(Number);

    this.seq = Math.max(0, ...nums);
    this.mediaSeq = 0;
  }

  /** 슬라이드를 복제해 `afterSlide` 바로 뒤에 넣고 복제본을 돌려줍니다. 노트는 복사하지 않습니다. */
  cloneSlide(slide, afterSlide = slide) {
    this.seq += 1;
    const path = `ppt/slides/slide${this.seq}.xml`;
    const relsXml = slide.relsXml.replace(
      /<Relationship\s[^>]*?\/?>/g,
      tag => (attr(tag, 'Type') === REL_NS_NOTES ? '' : tag),
    );
    const clone = {
      key: path,
      path,
      xml: slide.xml,
      relsXml,
      original: false,
    };
    const index = this.slides.indexOf(afterSlide);
    this.slides.splice(index + 1, 0, clone);
    return clone;
  }

  removeSlide(slide) {
    const index = this.slides.indexOf(slide);

    if (index !== -1) {
      this.slides.splice(index, 1);
    }

    slide.removed = true;
  }

  /** 이미지 파트를 추가하고 슬라이드 rels에 관계를 만든 뒤 rId를 돌려줍니다. */
  addImage(slide, buffer, extension) {
    const ext = extension === 'jpeg' ? 'jpeg' : extension;
    this.mediaSeq += 1;
    const mediaPath = `ppt/media/evidence_${this.mediaSeq}.${ext}`;
    this.zip.set(mediaPath, buffer);
    this.#ensureDefaultContentType(ext);

    const existingIds = new Set(parseRels(slide.relsXml).map(r => r.id));
    let n = existingIds.size + 1;
    let rid = `rIdEv${n}`;

    while (existingIds.has(rid)) {
      n += 1;
      rid = `rIdEv${n}`;
    }

    const rel = `<Relationship Type="${REL_NS_IMAGE}" Target="/${mediaPath}" Id="${rid}" />`;
    slide.relsXml = slide.relsXml.replace('</Relationships>', `${rel}</Relationships>`);
    return rid;
  }

  #ensureDefaultContentType(ext) {
    if (new RegExp(`<Default\\s[^>]*Extension="${ext}"`, 'i').test(this.contentTypesXml)) {
      return;
    }

    this.contentTypesXml = this.contentTypesXml.replace(
      '</Types>',
      `<Default Extension="${ext}" ContentType="${IMAGE_CONTENT_TYPES[ext]}" /></Types>`,
    );
  }

  async #removePart(path) {
    const relsPath = relsPathOf(path);
    const relsXml = await this.#text(relsPath);

    this.zip.remove(path);
    this.zip.remove(relsPath);
    this.contentTypesXml = this.contentTypesXml.replace(
      new RegExp(`<Override\\s[^>]*PartName="/${path.replace(/[.]/g, '\\.')}"[^>]*/>`),
      '',
    );

    return relsXml;
  }

  async #removeOriginalSlide(path) {
    const relsXml = await this.#removePart(path);

    for (const rel of parseRels(relsXml)) {
      if (rel.type === REL_NS_NOTES) {
        await this.#removePart(resolveTarget(posix.dirname(path), rel.target));
      }
    }
  }

  async save(filePath) {
    const presRels = parseRels(this.presentationRelsXml);
    const slideRels = presRels.filter(r => r.type === REL_NS_SLIDE);
    const keptPaths = new Set(this.slides.map(s => s.path));

    // 1) 빠진 원본 슬라이드 파트 제거
    for (const rel of slideRels) {
      const path = resolveTarget('ppt', rel.target);

      if (!keptPaths.has(path)) {
        await this.#removeOriginalSlide(path);
      }
    }

    // 2) 슬라이드 파트 쓰기 + content type
    for (const slide of this.slides) {
      this.zip.set(slide.path, slide.xml);
      this.zip.set(relsPathOf(slide.path), slide.relsXml);

      if (!this.contentTypesXml.includes(`PartName="/${slide.path}"`)) {
        this.contentTypesXml = this.contentTypesXml.replace(
          '</Types>',
          `<Override PartName="/${slide.path}" ContentType="${SLIDE_CONTENT_TYPE}" /></Types>`,
        );
      }
    }

    // 3) presentation rels: 슬라이드 관계를 현재 순서대로 다시 작성
    const otherRels = presRels.filter(r => r.type !== REL_NS_SLIDE).map(r => r.tag);
    const newSlideRels = this.slides.map((slide, i) => (
      `<Relationship Type="${REL_NS_SLIDE}" Target="/${slide.path}" Id="rIdSld${i + 1}" />`
    ));

    this.presentationRelsXml = this.presentationRelsXml.replace(
      /(<Relationships[^>]*>)[\s\S]*(<\/Relationships>)/,
      (_, open, close) => `${open}${[...otherRels, ...newSlideRels].join('')}${close}`,
    );

    const sldIdXml = this.slides.map((_, i) => (
      `<p:sldId id="${256 + i}" r:id="rIdSld${i + 1}" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" />`
    )).join('');

    this.presentationXml = this.presentationXml.replace(
      /<p:sldIdLst>[\s\S]*?<\/p:sldIdLst>/,
      `<p:sldIdLst>${sldIdXml}</p:sldIdLst>`,
    );

    this.zip.set('ppt/presentation.xml', this.presentationXml);
    this.zip.set('ppt/_rels/presentation.xml.rels', this.presentationRelsXml);
    this.zip.set('[Content_Types].xml', this.contentTypesXml);

    const appXml = await this.#text('docProps/app.xml');

    if (appXml) {
      this.zip.set(
        'docProps/app.xml',
        appXml.replace(/<ap:Slides>\d+<\/ap:Slides>/, `<ap:Slides>${this.slides.length}</ap:Slides>`),
      );
    }

    const buffer = this.zip.toBuffer({ level: 6 });

    await writeFile(filePath, buffer);
    return buffer.length;
  }
}
