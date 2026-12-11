/* 本地凭据加载
   ==========================================================================
   仓库里不写任何内网信息（地址、登录名、密码），真机参数放 .secrets/router.env，
   该目录已被 .gitignore 排除，不会进仓库。
   本文件存在就加载进 process.env；不存在就什么都不做，由各脚本自己的校验给出提示。
   格式：每行 KEY=VALUE，可带 export 前缀，值可带引号。
   ========================================================================== */
const path = require('path');
const fs = require('fs');

function loadRouterEnv() {
  const file = process.env.ROUTER_ENV || path.join(__dirname, '..', '..', '.secrets', 'router.env');
  if (!fs.existsSync(file)) return;
  for (const line of fs.readFileSync(file, 'utf8').split('\n')) {
    const m = line.match(/^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$/);
    if (!m) continue;
    const val = m[2].replace(/^['"]|['"]$/g, '');
    if (!process.env[m[1]]) process.env[m[1]] = val;
  }
}

module.exports = loadRouterEnv;
