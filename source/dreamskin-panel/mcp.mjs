import { createInterface } from 'node:readline'
import { readFile } from 'node:fs/promises'
import { resolve, join, dirname } from 'node:path'
import { fileURLToPath } from 'node:url'
import { readStatus, panelHtml, runAction, actions } from './panel-core.mjs'

// The plugin lives in <product>/App/<plugin>/. The state root follows the
// product layout and can be overridden for tests.
const here = dirname(fileURLToPath(import.meta.url))
const productRoot = process.env.DREAMSKIN_PRODUCT_ROOT
  || (process.argv[2] ? resolve(process.argv[2]) : resolve(here, '..', '..'))
const stateRoot = process.env.DREAMSKIN_STATE_ROOT || join(productRoot, 'Data')
const workRoot = process.env.DREAMSKIN_WORK_ROOT || join(productRoot, 'work')
const panelPort = Number(process.env.DREAMSKIN_PANEL_PORT || 9339)

const uri = 'ui://dreamskin/skin-panel.html'
const mimeType = 'text/html;profile=mcp-app'
const object = (properties = {}, required = []) => ({
  type: 'object', properties, required, additionalProperties: false,
})

const tools = [
  {
    name: 'open_skin_panel', title: '打开换肤面板',
    description: '在当前聊天右侧打开 Dream Skin 换肤面板，浏览本机主题库和两个桌面的状态。',
    inputSchema: object(), annotations: { readOnlyHint: true },
    _meta: { ui: { resourceUri: uri, visibility: ['app'] }, 'openai/ui': { entrypoints: [{ type: 'thread' }] } },
  },
  {
    name: 'dreamskin_status', title: '换肤状态',
    description: '只读返回当前外观、已保存主题库、偏好设置和 OpenAI/Magpie 两个桌面的运行状态。',
    inputSchema: object(),
    annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false },
    _meta: { ui: { visibility: ['app'] } },
  },
]

// One tool per panel action. The in-chat panel calls dreamskin_<action>, the
// web panel posts to /api/<action>; both reach the same bridge script.
for (const [name, title, description, properties, required, write] of actions) {
  tools.push({
    name: 'dreamskin_' + name,
    title,
    description,
    inputSchema: object(properties, required),
    annotations: {
      readOnlyHint: !write,
      destructiveHint: name === 'delete',
      openWorldHint: name === 'community',
    },
    _meta: { ui: { visibility: ['app'] } },
  })
}

function result(data) {
  return { content: [{ type: 'text', text: JSON.stringify(data) }], structuredContent: data }
}

async function route({ method, params = {} }) {
  switch (method) {
    case 'initialize':
      return {
        protocolVersion: params.protocolVersion || '2025-11-25',
        capabilities: { tools: {}, resources: {} },
        serverInfo: { name: 'dreamskin-panel', title: 'Dream Skin 换肤', version: '0.1.0' },
      }
    case 'ping': return {}
    case 'tools/list': return { tools }
    case 'resources/list': return { resources: [{ uri, name: 'Dream Skin 换肤', mimeType }] }
    case 'resources/templates/list': return { resourceTemplates: [] }
    case 'resources/read':
      if (params.uri !== uri) throw new Error('Unknown resource')
      return { contents: [{ uri, mimeType, text: await panelHtml('mcp-client.js', 'thread-panel'), _meta: { ui: { csp: {} } } }] }
    case 'tools/call': {
      if (params.name === 'open_skin_panel') return result({ ok: true, uri })
      if (params.name === 'dreamskin_status') return result(await readStatus({ stateRoot, workRoot }))
      if (params.name && params.name.startsWith('dreamskin_')) {
        const action = params.name.slice('dreamskin_'.length)
        if (!actions.some((entry) => entry[0] === action)) throw new Error('Unknown tool')
        return result(await runAction(action, params.arguments || {}, productRoot))
      }
      throw new Error('Unknown tool')
    }
    default: throw new Error('Unknown MCP method')
  }
}


const input = createInterface({ input: process.stdin })
input.on('line', async (line) => {
  let call
  try { call = JSON.parse(line) } catch { return }
  if (call.id === undefined) return
  const reply = { jsonrpc: '2.0', id: call.id }
  try { reply.result = await route(call) }
  catch (error) { reply.error = { code: -32602, message: error.message } }
  process.stdout.write(JSON.stringify(reply) + '\n')
})
