#!/usr/bin/env node
// Builds a Codex model catalog (model_catalog_json) from the Boundless model list,
// so `/model` and `-m` in `codex --profile boundless` show Boundless models.
//
// Usage: node boundless-models.mjs --out <file> [--default <model-id>] [--include-restricted]
// Re-run any time to refresh the list (alias: codex-boundless-models).
//
// Sources:
//   https://inference.boundless.network/api/catalog   public, no key needed
//   https://api.inference.boundless.network/v1/models  optional, with BOUNDLESS_API_KEY or boundless.key,
//                                                      adds the exact reasoning_effort values

import { writeFileSync, mkdirSync, readFileSync, existsSync } from 'node:fs';
import { dirname, resolve } from 'node:path';

const CATALOG_URL = 'https://inference.boundless.network/api/catalog';
const MODELS_URL = 'https://api.inference.boundless.network/v1/models';

const args = process.argv.slice(2);
const opt = (name, def) => {
  const i = args.indexOf(name);
  return i >= 0 && args[i + 1] ? args[i + 1] : def;
};
const out = resolve(opt('--out', 'boundless-models.json'));
// Default model: --default, else the profile's `model = "..."`, else Kimi K3.1 Pro.
function profileModel() {
  const file = resolve(dirname(out), 'boundless.config.toml');
  if (!existsSync(file)) return null;
  const m = readFileSync(file, 'utf8').match(/^model\s*=\s*"([^"]+)"/m);
  return m ? m[1] : null;
}
const defaultModel = opt('--default', null) || profileModel() || 'moonshotai/kimi-k3.1-pro';
const includeRestricted = args.includes('--include-restricted');

const EFFORT_TEXT = {
  none: 'No reasoning, fastest replies',
  minimal: 'Minimal reasoning',
  low: 'Fast responses with lighter reasoning',
  medium: 'Balances speed and reasoning depth for everyday tasks',
  high: 'Greater reasoning depth for complex problems',
  xhigh: 'Extra high reasoning depth for complex problems',
  max: 'Maximum reasoning depth for the hardest problems',
};

// Model-neutral system prompt. Codex's bundled prompts target GPT-only tool formats,
// so Boundless models (Kimi, GLM, DeepSeek, Claude, ...) get this one instead.
const baseInstructions = (name) => `You are Codex, a coding agent running in the user's terminal, powered by ${name} served by Boundless. You and the user share one workspace; your job is to complete their software engineering task end to end.

# How you work
- Read the relevant code before changing it. Prefer \`rg\` for searching text and files.
- Make focused changes that solve the task; match the existing style, naming and structure of the codebase.
- Edit files with the apply_patch tool when it is available; otherwise use the command tool carefully.
- Run commands with the command/shell tool. Use the workspace's own build, lint and test commands to verify your work when they exist.
- Do not run destructive commands (deleting data, force-pushing, resetting history) unless the user asked for that.
- Do not add licence headers, unrelated refactors or speculative features.
- If a command needs approval or fails because of the sandbox, explain what you need and why.

# Communicating
- Before a batch of tool calls, give a one-line note of what you are about to do.
- Keep the final answer short: what changed, where (file paths), and how it was verified. Say plainly if something is unverified or failed.
- Follow any AGENTS.md instructions in scope, including response-style rules.
`;

async function getJson(url, headers = {}) {
  const res = await fetch(url, { headers: { accept: 'application/json', ...headers } });
  if (!res.ok) throw new Error(`${url}: HTTP ${res.status}`);
  return res.json();
}

// Effort values per model from /v1/models (needs a key). Missing on failure.
function apiKey() {
  if (process.env.BOUNDLESS_API_KEY) return process.env.BOUNDLESS_API_KEY.trim();
  const file = resolve(dirname(out), 'boundless.key'); // written by setup
  return existsSync(file) ? readFileSync(file, 'utf8').trim() : '';
}

async function reasoningEfforts() {
  const key = apiKey();
  if (!key) return {};
  try {
    const body = await getJson(MODELS_URL, { authorization: `Bearer ${key}` });
    const map = {};
    for (const m of body.data || []) {
      const r = m.reasoning ?? m.reasoning_effort ?? m.supported_reasoning_efforts;
      const list = Array.isArray(r) ? r : Array.isArray(r?.values) ? r.values : Array.isArray(r?.efforts) ? r.efforts : null;
      if (list) {
        map[m.id] = list.map(String);
        map[m.id.split('/').pop()] = map[m.id]; // some ids come without the vendor prefix
      }
    }
    return map;
  } catch (e) {
    console.error(`  note: could not read reasoning efforts (${e.message}); using defaults`);
    return {};
  }
}

function entry(m, priority, efforts) {
  const supports = m.supports || [];
  const reasoning = supports.includes('reasoning');
  let levels = efforts[m.id] || efforts[m.id.split('/').pop()] || (reasoning ? ['low', 'medium', 'high'] : []);
  levels = levels.filter((e) => e !== 'none' || !reasoning);
  if (levels.length === 0) levels = ['medium'];
  const def = levels.includes('medium') ? 'medium' : levels[Math.floor(levels.length / 2)];
  const vision = supports.includes('image input') || supports.includes('vision');
  return {
    slug: m.id,
    display_name: m.name || m.id,
    description: m.bestFor || `${m.name || m.id} on Boundless`,
    default_reasoning_level: def,
    supported_reasoning_levels: levels.map((effort) => ({ effort, description: EFFORT_TEXT[effort] || effort })),
    shell_type: 'default',
    visibility: 'list',
    supported_in_api: true,
    priority,
    context_window: m.contextTokens || 128000,
    effective_context_window_percent: 90,
    input_modalities: vision ? ['text', 'image'] : ['text'],
    supports_parallel_tool_calls: true,
    support_verbosity: false,
    truncation_policy: { mode: 'tokens', limit: 10000 },
    experimental_supported_tools: [],
    base_instructions: baseInstructions(m.name || m.id),
  };
}

async function main() {
  let models = [];
  try {
    const cat = await getJson(CATALOG_URL);
    models = (cat.data || []).filter(
      (m) =>
        m.serving !== false &&
        (m.supports || []).includes('tool-use') && // Codex needs tool calling
        (includeRestricted || m.access !== 'apply'), // abliterated models need approval
    );
  } catch (e) {
    console.error(`  note: Boundless catalog unavailable (${e.message}); writing default model only`);
  }
  if (!models.some((m) => m.id === defaultModel)) {
    models.unshift({ id: defaultModel, name: defaultModel, supports: ['reasoning', 'tool-use'], contextTokens: 128000 });
  }
  // Default model first, the rest keep Boundless' order.
  models.sort((a, b) => (b.id === defaultModel) - (a.id === defaultModel));

  const efforts = await reasoningEfforts();
  const catalog = { models: models.map((m, i) => entry(m, i + 1, efforts)) };
  mkdirSync(dirname(out), { recursive: true });
  writeFileSync(out, JSON.stringify(catalog, null, 2) + '\n');
  console.log(`  wrote ${catalog.models.length} Boundless models to ${out}`);
}

main().catch((e) => {
  console.error(`  error: ${e.message}`);
  process.exit(1);
});
