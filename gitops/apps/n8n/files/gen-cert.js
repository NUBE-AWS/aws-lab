// 자체 서명 TLS 인증서 만들기(#245) — n8n 이미지에는 openssl 명령도 X.509 라이브러리도 없어서 Node 내장 crypto 로 만든다.
// - 키: EC P-256, PKCS#8 PEM. 서명: ECDSA-SHA256(Node 안의 OpenSSL 이 함). 이 스크립트는 인증서 구조(DER)만 조립한다.
// - 이름: CN = 첫 번째 DNS 이름, subjectAltName = 인자로 받은 DNS 이름 전부. 유효 30일(매일 새 클러스터라 갱신 없음).
// - 쓰임: node gen-cert.js <출력 폴더> <DNS 이름>... → <폴더>/tls.key(0400) · <폴더>/tls.crt
// - 끝에서 Node 의 X509Certificate 로 다시 읽어 서명 · 키 짝 · 이름을 확인하고, 하나라도 틀리면 실패(파드 기동 중단)한다.
'use strict';
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');

const [dir, ...names] = process.argv.slice(2);
if (!dir || names.length === 0) {
  console.error('usage: node gen-cert.js <dir> <dns-name>...');
  process.exit(2);
}

// DER 조각: 태그 + 길이 + 내용
const len = (n) => {
  if (n < 0x80) return Buffer.from([n]);
  const b = [];
  for (let x = n; x > 0; x >>= 8) b.unshift(x & 0xff);
  return Buffer.from([0x80 | b.length, ...b]);
};
const tlv = (tag, body) => Buffer.concat([Buffer.from([tag]), len(body.length), body]);
const seq = (...xs) => tlv(0x30, Buffer.concat(xs));
const set = (...xs) => tlv(0x31, Buffer.concat(xs));
const oid = (s) => {
  const p = s.split('.').map(Number);
  const out = [40 * p[0] + p[1]];
  for (const v of p.slice(2)) {
    const b = [v & 0x7f];
    for (let x = v >> 7; x > 0; x >>= 7) b.unshift(0x80 | (x & 0x7f));
    out.push(...b);
  }
  return tlv(0x06, Buffer.from(out));
};
const int = (buf) => tlv(0x02, buf[0] & 0x80 ? Buffer.concat([Buffer.from([0]), buf]) : buf);
const utf8 = (s) => tlv(0x0c, Buffer.from(s, 'utf8'));
const utcTime = (d) => tlv(0x17, Buffer.from(d.toISOString().replace(/[-:T]/g, '').slice(2, 14) + 'Z'));
const octets = (buf) => tlv(0x04, buf);
const bits = (buf) => tlv(0x03, Buffer.concat([Buffer.from([0]), buf]));

const ECDSA_SHA256 = seq(oid('1.2.840.10045.4.3.2'));
const name = seq(set(seq(oid('2.5.4.3'), utf8(names[0]))));
const now = new Date(Date.now() - 5 * 60 * 1000); // 노드 시계 차이 여유 5분
const until = new Date(now.getTime() + 30 * 24 * 3600 * 1000);
const serial = crypto.randomBytes(16);
serial[0] &= 0x7f;

const { privateKey, publicKey } = crypto.generateKeyPairSync('ec', { namedCurve: 'prime256v1' });
const spki = publicKey.export({ type: 'spki', format: 'der' });

const san = seq(...names.map((n) => tlv(0x82, Buffer.from(n, 'ascii')))); // dNSName [2]
const extensions = tlv(0xa3, seq(
  seq(oid('2.5.29.17'), octets(san)),                                   // subjectAltName
  seq(oid('2.5.29.19'), tlv(0x01, Buffer.from([0xff])), octets(seq())), // basicConstraints critical, CA 아님
));

const tbs = seq(
  tlv(0xa0, int(Buffer.from([2]))), // v3
  int(serial),
  ECDSA_SHA256,
  name,
  seq(utcTime(now), utcTime(until)),
  name,
  spki,
  extensions,
);
const sig = crypto.sign('sha256', tbs, { key: privateKey, dsaEncoding: 'der' });
const der = seq(tbs, ECDSA_SHA256, bits(sig));
const pem = `-----BEGIN CERTIFICATE-----\n${der.toString('base64').match(/.{1,64}/g).join('\n')}\n-----END CERTIFICATE-----\n`;

// 확인: 다시 읽어 자기 서명 · 키 짝 · 이름이 맞는지
const x = new crypto.X509Certificate(pem);
if (!x.verify(publicKey) || !x.checkPrivateKey(privateKey) || !names.every((n) => x.checkHost(n) === n)) {
  console.error('generated certificate failed self-check');
  process.exit(1);
}

const keyPath = path.join(dir, 'tls.key');
fs.writeFileSync(keyPath, privateKey.export({ type: 'pkcs8', format: 'pem' }), { mode: 0o400 });
fs.writeFileSync(path.join(dir, 'tls.crt'), pem, { mode: 0o444 });
console.log(`subject=${x.subject.replace(/\n/g, ', ')} san=${x.subjectAltName} notAfter=${x.validTo}`);
