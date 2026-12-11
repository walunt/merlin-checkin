/* 探测 smzdm App 端签到接口是否可用（绕过网页版验证码） */
const crypto = require('crypto');
const fs = require('fs');

const SIGN_KEY = '967d6d9a2e5b4c3f8a1b7c6d5e4f3a2b'; // 占位，稍后从源码取真实值
const APP_VERSION = '11.1.98';
const APP_VERSION_REV = '1198';

const cookieRaw = fs.readFileSync('<家目录>/smzdm_cookie_header.txt', 'utf8')
  .replace(/[\r\n]+/g, ' ').trim();

function getCookieValue(cookie, name) {
  const m = cookie.match(new RegExp('(?:^|;)\\s*' + name + '=([^;]*)', 'i'));
  return m ? m[1] : '';
}

function setCookie(cookie, name, value) {
  const re = new RegExp('(^|;)\\s*' + name + '=[^;]*;?', 'i');
  if (re.test(cookie)) return cookie.replace(re, '$1' + name + '=' + value + ';');
  return cookie.replace(/;?\s*$/, ';') + ' ' + name + '=' + value + ';';
}

// 转成 App 端 cookie
function toAppCookie(cookie) {
  let c = cookie.replace(/iphone/gi, 'android').replace(/iPhone/g, 'Android');
  c = setCookie(c, 'v', APP_VERSION);
  c = setCookie(c, 'device_smzdm_version_code', APP_VERSION_REV);
  c = setCookie(c, 'device_system_version', '10.0');
  c = setCookie(c, 'apk_partner_name', 'smzdm_download');
  c = setCookie(c, 'partner_name', 'smzdm_download');
  c = setCookie(c, 'device_smzdm', 'android');
  c = setCookie(c, 'f', 'android');
  c = setCookie(c, 'basic_v', '0');
  return c;
}

async function getServerTime() {
  try {
    const r = await fetch('https://app-api.smzdm.com/get_server_time');
    const dateHeader = r.headers.get('date');
    if (dateHeader) return new Date(dateHeader).getTime();
  } catch (e) {}
  return Date.now();
}

async function signFormData(data, signKey) {
  const serverTime = await getServerTime();
  const newData = {
    weixin: 1, basic_v: 0, f: 'android', v: APP_VERSION,
    time: String(Math.round(serverTime / 1000)) + '000',
    zhuanzai_ab: '',
    ...data,
  };
  const keys = Object.keys(newData).filter(k => newData[k] !== '').sort();
  const signData = keys.map(k => k + '=' + newData[k]).join('&');
  const sign = crypto.createHash('md5')
    .update(signData.replace(/ /g, '') + '&key=' + signKey)
    .digest('hex').toUpperCase();
  return { ...newData, sign };
}

function requestKey() {
  return String(Math.floor(Math.random() * 90000000) + 10000000) + Math.floor(Date.now() / 1000);
}

(async () => {
  const signKey = process.env.SIGN_KEY;
  if (!signKey) { console.error('需要 SIGN_KEY 环境变量'); process.exit(2); }

  const appCookie = toAppCookie(cookieRaw);
  const token = getCookieValue(cookieRaw, 'sess');
  console.log('token 长度:', token.length);
  console.log('smzdm_id:', getCookieValue(cookieRaw, 'smzdm_id'));

  const UA = 'smzdm_android_V' + APP_VERSION + ' rv:' + APP_VERSION_REV + ' (Redmi Note 3;Android10.0;zh)smzdmapp';
  const headers = {
    'Accept-Encoding': 'gzip',
    'request_key': requestKey(),
    'User-Agent': UA,
    'Cookie': appCookie,
  };

  // 1. 先测 /vip 看 App 端鉴权是否通过
  console.log('\n=== 1. 测试 /vip（App 鉴权）===');
  const vipData = await signFormData({ token }, signKey);
  const vipBody = new URLSearchParams(vipData).toString();
  const vipResp = await fetch('https://user-api.smzdm.com/vip', {
    method: 'POST',
    headers: { ...headers, 'Content-Type': 'application/x-www-form-urlencoded' },
    body: vipBody,
  });
  const vipText = await vipResp.text();
  console.log('HTTP', vipResp.status);
  console.log(vipText.slice(0, 400));

  // 2. 测签到
  console.log('\n=== 2. 测试 /checkin（App 签到）===');
  const ckData = await signFormData({ touchstone_event: '', sk: '1', token, captcha: '' }, signKey);
  const ckBody = new URLSearchParams(ckData).toString();
  const ckResp = await fetch('https://user-api.smzdm.com/checkin', {
    method: 'POST',
    headers: { ...headers, 'Content-Type': 'application/x-www-form-urlencoded' },
    body: ckBody,
  });
  const ckText = await ckResp.text();
  console.log('HTTP', ckResp.status);
  console.log(ckText.slice(0, 500));
})().catch(e => console.error('ERR', e.message));
