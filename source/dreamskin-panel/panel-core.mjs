// Shared read model for the Dream Skin panel. The MCP app and the standalone
// web page both read the same state through this module.
import { readFile, readdir, access } from 'node:fs/promises'
import { execFile } from 'node:child_process'
import { join, dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
export const panelDirectory = join(here, 'ui')
const actionsScript = join(here, 'DreamSkinActions.ps1')

export async function readJson(file) {
  try { return JSON.parse((await readFile(file, 'utf8')).replace(/^\uFEFF/, '')) } catch { return null }
}

async function fileExists(file) {
  try { await access(file); return true } catch { return false }
}

// The native watcher is hosted by a scheduled task (so no CLI/terminal can reap it).
// The legacy Startup shortcut only counts as leftover state to be cleaned up.
export const watcherTaskName = 'CodexDreamSkinNativeWatcher'

function scheduledTaskExists() {
  return new Promise((resolve) => {
    execFile('schtasks.exe', ['/Query', '/TN', watcherTaskName], { windowsHide: true }, (error) => resolve(!error))
  })
}

export const actions = [
  ['apply', '应用主题', '把已保存主题设为当前主题并验证原生 Codex 显示。', { themeDirectory: { type: 'string' } }, ['themeDirectory'], true],
  ['import', '导入主题 ZIP', '用引擎的严格导入器把 ZIP 收进主题库，不自动应用。', { archivePath: { type: 'string' } }, ['archivePath'], true],
  ['image', '更换壁纸', '替换当前主题的壁纸。', { imagePath: { type: 'string' } }, ['imagePath'], true],
  ['community', '应用社区主题', '按 ver_ 版本号拉取并应用社区主题。', { version: { type: 'string' } }, ['version'], true],
  ['pause', '暂停皮肤', '暂停两个桌面的皮肤显示。', {}, [], true],
  ['resume', '继续显示', '恢复两个桌面的皮肤显示。', {}, [], true],
  ['transparency', '调节透明度', '按主题写入透明度 0-100，注入器约一秒内刷新。',
    { themeId: { type: 'string' }, value: { type: 'integer', minimum: 0, maximum: 100 } }, ['themeId', 'value'], true],
  ['delete', '删除主题', '从主题库删除一个未在使用的主题。', { themeDirectory: { type: 'string' } }, ['themeDirectory'], true],
  ['save', '保存当前主题', '把当前外观保存成主题库里的新主题。', { name: { type: 'string' } }, ['name'], true],
  ['openThemes', '打开主题文件夹', '在资源管理器里打开主题库目录。', {}, [], false],
  ['openImages', '打开图片文件夹', '在资源管理器里打开图片目录。', {}, [], false],
  ['checkUpdate', '检查更新', '检查引擎是否有新版本。', {}, [], false],
  ['autostart', '登录时启动', '开启或关闭登录时启动后台监视器。', { enabled: { type: 'string', enum: ['true', 'false'] } }, ['enabled'], true],
  ['language', '界面语言', '切换托盘与面板的界面语言。',
    { language: { type: 'string', enum: ['system', 'zh-CN', 'en-US'] } }, ['language'], true],
  ['links', '社区入口', '返回主题库、Studio 与官网地址。', {}, [], false],
  ['close', '关闭桌面', '关闭该端口上的桌面窗口与后台进程，释放调试端口。',
    { port: { type: 'integer' } }, ['port'], true],
]

// Every write goes through the engine's own validated entry points. The panel
// never edits theme files or the active directory by itself.
export function runAction(action, args = {}, productRoot) {
  const entry = actions.find(item => item[0].toLowerCase() === action.toLowerCase())
  if (!entry) return Promise.resolve({ ok: false, message: 'Unknown action.' })
  const allowed = Object.keys(entry[3])

  return new Promise((resolvePromise) => {
    const parameters = ['-NoProfile', '-STA', '-ExecutionPolicy', 'RemoteSigned', '-File', actionsScript, '-Action', action]
    for (const [key, value] of Object.entries(args)) {
      const name = allowed.find(candidate => candidate.toLowerCase() === key.toLowerCase())
      if (!name || !['string', 'number', 'boolean'].includes(typeof value)) {
        resolvePromise({ ok: false, action, message: 'Invalid action parameter.' })
        return
      }
      parameters.push('-' + name, String(value))
    }
    execFile('powershell.exe', parameters, { windowsHide: true, timeout: 180000, env: { ...process.env, DREAMSKIN_PRODUCT_ROOT: productRoot } }, (error, stdout, stderr) => {
      const text = String(stdout || '').trim().split('\n').filter(Boolean).pop() || ''
      let parsed = null
      try { parsed = JSON.parse(text) } catch { parsed = null }
      if (parsed) { resolvePromise(parsed); return }
      resolvePromise({
        ok: false,
        action,
        message: parsed ? '' : (error ? String(error.message) : (String(stderr || '').trim() || 'The action failed.')),
      })
    })
  })
}

export async function listDirectory(directory) {
  try { return await readdir(directory, { withFileTypes: true }) } catch { return [] }
}

// Saved themes. Only the theme library is read; nothing is written here.
export async function readThemeLibrary(stateRoot, preferences = null) {
  const themesRoot = join(stateRoot, 'themes')
  const entries = await listDirectory(themesRoot)
  const themes = []
  for (const entry of entries) {
    if (!entry.isDirectory()) continue
    const directory = join(themesRoot, entry.name)
    const manifest = await readJson(join(directory, 'theme.json'))
    if (!manifest || !manifest.id) continue
    const files = (await listDirectory(directory)).filter((item) => item.isFile()).map((item) => item.name)
    const hasImage = Boolean(manifest.image) && files.includes(String(manifest.image))
    const preference = preferences && preferences.themes ? preferences.themes[String(manifest.id)] : null
    themes.push({
      id: String(manifest.id),
      name: String(manifest.name || manifest.id),
      tagline: manifest.tagline ? String(manifest.tagline) : null,
      appearance: manifest.appearance ? String(manifest.appearance) : null,
      image: manifest.image ? String(manifest.image) : null,
      directory: entry.name,
      path: directory,
      files: files.sort(),
      // A wallpaper-only theme is valid: the engine fills the stylesheet in.
      complete: files.includes('theme.json') && hasImage,
      styleSheet: files.includes('theme.css'),
      transparency: preference && Number.isInteger(preference.transparency) ? preference.transparency : null,
    })
  }
  return themes.sort((a, b) => a.name.localeCompare(b.name, 'zh-Hans-CN'))
}

function processAlive(pid) {
  if (!pid || pid <= 0) return false
  try { process.kill(pid, 0); return true } catch (error) { return error.code === 'EPERM' }
}

// The native supervisor publishes its last verified session. Both the window
// and its watcher must still exist. Mutating actions revalidate the endpoint.
export async function readDesktops(workRoot) {
  const native = await readJson(join(workRoot, 'native-codex', 'session.json'))
  const running = Boolean(native && processAlive(native.OwnerPid) && processAlive(native.WatcherPid))
  const magpieRoot = join(workRoot, 'parallel-desktops', 'Magpie')
  const magpie = await readJson(join(magpieRoot, 'launch.json'))
  const magpieRunning = Boolean(magpie && processAlive(Number(magpie.processId)))
  let lastError = null
  if (!magpieRunning) {
    try { lastError = (await readFile(join(magpieRoot, 'launch-error.log'), 'utf8')).trim() || null } catch { }
  }
  return [
    { mode: 'Native', label: '原生 Codex', port: running ? native.Port : null, running },
    { mode: 'Magpie', label: 'Magpie 备用桌面', port: magpie ? Number(magpie.port) : null,
      processId: magpie?.processId ?? null, profile: magpie?.profile ?? null,
      taskbarId: magpie?.taskbarId ?? null, running: magpieRunning, lastError },
  ]
}

export async function readStatus({ stateRoot, workRoot }) {
  const active = await readJson(join(stateRoot, 'active-theme', 'theme.json'))
  const preferences = await readJson(join(stateRoot, 'theme-preferences.json'))
  const state = await readJson(join(stateRoot, 'state.json'))
  const paused = await fileExists(join(stateRoot, 'paused'))
  let language = 'system'
  try {
    const saved = (await readFile(join(stateRoot, 'language.txt'), 'utf8')).trim()
    if (saved === 'zh-CN' || saved === 'en-US') language = saved
  } catch { }
  const startupShortcut = process.env.APPDATA
    ? join(process.env.APPDATA, 'Microsoft', 'Windows', 'Start Menu', 'Programs', 'Startup', 'Codex Dream Skin.lnk')
    : null
  let engineVersion = null
  try { engineVersion = (await readFile(join(stateRoot, 'engine', 'VERSION'), 'utf8')).trim() || null } catch { }
  const themes = await readThemeLibrary(stateRoot, preferences)
  const activeId = active ? String(active.id || '') : null
  const activePreference = preferences && activeId && preferences.themes ? preferences.themes[activeId] : null
  for (const theme of themes) theme.active = theme.id === activeId
  return {
    stateRoot,
    engineVersion,
    paused,
    language,
    autostart: (startupShortcut ? await fileExists(startupShortcut) : false) || await scheduledTaskExists(),
    activeTheme: active ? {
      id: activeId,
      name: String(active.name || active.id || ''),
      appearance: active.appearance ? String(active.appearance) : null,
      image: active.image ? String(active.image) : null,
      transparency: activePreference && Number.isInteger(activePreference.transparency)
        ? activePreference.transparency
        : null,
      // Themes without a saved preference use the renderer's 0.70 panel alpha,
      // which is the slider's 30% position; the slider stays editable anyway.
      transparencyConfigured: Boolean(activePreference && Number.isInteger(activePreference.transparency)),
    } : null,
    transparencyDefault: 30,
    preferences: preferences && typeof preferences === 'object' ? preferences : {},
    appliedState: state ? { schemaVersion: state.schemaVersion ?? null } : null,
    themes,
    desktops: await readDesktops(workRoot),
    links: {
      gallery: 'https://dreamskin.cc/gallery',
      studio: 'https://dreamskin.cc/studio',
      site: 'https://dreamskin.cc',
    },
    capabilities: {
      // The write actions are wired to the engine's validated entry points.
      applyTheme: true,
      importZip: true,
      communityTheme: true,
      syncBothDesktops: true,
      transparency: true,
      deleteTheme: true,
    },
  }
}

// The panel markup is shared by the in-chat app and the standalone page. Only
// the transport differs: postMessage inside a chat, fetch on a plain page.
export async function panelHtml(transportFile, bodyClass) {
  const read = (file) => readFile(join(panelDirectory, file), 'utf8')
  const [html, css, transport, app] = await Promise.all(['index.html', 'app.css', transportFile, 'app.js'].map(read))
  return html.replace('<body>', `<body class="${bodyClass}">`)
    .replace('<link rel="stylesheet" href="./app.css">', () => '<style>' + css + '</style>')
    .replace('<script src="./app.js" defer></script>', '')
    .replace('</body>', () => '<script>' + transport + '\n' + app + '</script></body>')
}
